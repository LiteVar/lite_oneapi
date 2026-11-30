import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lite_oneapi/lite_oneapi.dart';
import 'package:lite_oneapi/src/media/access.dart';
import 'package:lite_oneapi/src/media/gateway.dart';
import 'package:lite_oneapi/src/media/jobs.dart';
import 'package:lite_oneapi/src/media/model.dart';
import 'package:lite_oneapi/src/model.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

const _image =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/TmkAAAAASUVORK5CYII=';
const _reference = 'https://assets.example/reference.png';
const _imageUrl = 'https://assets.example/finished.png';
const _videoUrl = 'https://assets.example/finished.mp4';
const _videoBytes = [0, 0, 0, 24, 102, 116, 121, 112, 105, 115, 111, 109, 255];

void main() {
  final example = object(
    jsonDecode(File('bin/media-example.json').readAsStringSync()),
  );
  final entries = {
    for (final raw in array(example['models']))
      object(raw)['id'] as String: object(raw),
  };
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'lite-oneapi-media-test-',
    );
  });
  tearDown(() => directory.delete(recursive: true));

  MediaModel model(String id, {Json settings = const {}}) {
    final configuration = entries[id]!;
    return MediaModel.fromJson({
      ...configuration,
      'baseUrl': 'https://provider.example',
      'settings': {
        ...object(configuration['settings']),
        'pollIntervalMs': 100,
        ...settings,
      },
    });
  }

  Handler handler(
    Iterable<MediaModel> models,
    http.Client client, {
    MediaAccess? access,
  }) {
    final service = LiteOneApiGatewayService(
      mediaGateway: MediaGateway(
        models: models,
        jobs: MediaJobStore(directory),
        access: access ?? MediaAccess(transparent: true),
        httpClient: client,
      ),
    );
    return const Pipeline()
        .addMiddleware(checkAuthorization())
        .addMiddleware(logRequest())
        .addHandler(service.handleHttp);
  }

  group('cloud image generation', () {
    final cases = [
      (id: 'bytedance-seed/seedream-5.5', path: '/api/v3/images/generations'),
      (
        id: 'alibaba/qwen-image-3.0-pro',
        path: '/api/v1/services/aigc/multimodal-generation/generation',
      ),
      (id: 'agnes-ai/agnes-image-2.5-flash', path: '/v1/images/generations'),
      (id: 'kwaivgi/kling-image-4.0', path: '/image-generation/kling-4.0'),
      (id: 'vidu/vidu-q2-image', path: '/ent/v2/reference2image'),
      (id: 'minimax/h3-image', path: '/v1/images/edits'),
    ];

    for (final scenario in cases) {
      test(scenario.id, () async {
        final mediaModel = model(scenario.id);
        var submits = 0;
        final client = MockClient((request) async {
          if (request.url.host == 'assets.example') {
            expect(request.headers['authorization'], isNull);
            return http.Response.bytes(
              base64Decode(_image),
              200,
              headers: {'content-type': 'image/png'},
            );
          }
          expect(
            request.headers['authorization'],
            mediaModel.adapter == 'vidu'
                ? 'Token test-token'
                : 'Bearer test-token',
          );
          if (request.method == 'POST') {
            submits++;
            expect(request.url.path, scenario.path);
            final body = object(jsonDecode(request.body));
            expect(request.body, contains('fox in a forest'));
            expect(request.body, contains(_reference));
            if (mediaModel.adapter != 'kling') {
              expect(body['model'], mediaModel.upstreamModel);
            }
            return switch (mediaModel.adapter) {
              'qwen' => _json({
                'output': {
                  'choices': [
                    {
                      'message': {
                        'content': [
                          {
                            'type': 'image',
                            'image': 'data:image/png;base64,$_image',
                          },
                        ],
                      },
                    },
                  ],
                },
              }),
              'agnes' => _agnesImage(body),
              'kling' => _json({
                'code': 0,
                'data': {'id': 'img-1', 'status': 'submitted'},
              }),
              'vidu' => _json({'task_id': 'img-1', 'state': 'created'}),
              _ => _json({
                'data': [
                  {'b64_json': _image},
                ],
              }),
            };
          }
          if (mediaModel.adapter == 'kling') {
            expect(request.url.path, '/tasks');
            expect(request.url.queryParameters['task_ids'], 'img-1');
            return _json({
              'code': 0,
              'data': [
                {
                  'id': 'img-1',
                  'status': 'succeeded',
                  'outputs': [
                    {'type': 'image', 'url': _imageUrl},
                  ],
                },
              ],
            });
          }
          expect(request.url.path, '/ent/v2/tasks/img-1/creations');
          return _json({
            'state': 'success',
            'creations': [
              {'url': _imageUrl},
            ],
          });
        });
        addTearDown(client.close);
        final response = await handler([mediaModel], client)(
          _request('POST', '/api/v1/images', {
            'model': scenario.id,
            'prompt': 'fox in a forest',
            'input_references': [_input(_reference)],
          }),
        );
        final json = await _body(response);
        expect(response.statusCode, 200, reason: '$json');
        expect(object(array(json['data']).single)['b64_json'], _image);
        expect(submits, 1);
      });
    }

    test('polls the current DashScope image API and keeps upstream URLs when requested', () async {
      final mediaModel = model(
        'alibaba/qwen-image-3.0-pro',
        settings: {'asyncImages': true},
      );
      final client = MockClient((request) async {
        if (request.method == 'POST') {
          expect(request.headers['x-dashscope-async'], 'enable');
          expect(
            object(
              object(jsonDecode(request.body))['parameters'],
            )['response_format'],
            'url',
          );
          return _json({
            'output': {'task_id': 'async-img', 'task_status': 'PENDING'},
          });
        }
        expect(request.url.path, '/api/v1/tasks/async-img');
        return _json({
          'output': {
            'task_status': 'SUCCEEDED',
            'choices': [
              {
                'message': {
                  'content': [
                    {'image': _imageUrl},
                  ],
                },
              },
            ],
          },
        });
      });
      addTearDown(client.close);
      final response = await handler([mediaModel], client)(
        _request('POST', '/v1/images', {
          'model': mediaModel.id,
          'prompt': 'A tree',
          'response_format': 'url',
        }),
      );
      final json = await _body(response);
      expect(response.statusCode, 200, reason: '$json');
      expect(object(array(json['data']).single)['url'], _imageUrl);
    });
  });

  group('cloud video submit, query and download', () {
    final cases = [
      (
        id: 'bytedance-seed/seedance-2.5',
        create: '/api/v3/contents/generations/tasks',
        query: '/api/v3/contents/generations/tasks/job-1',
      ),
      (
        id: 'alibaba/wan-3.0',
        create: '/api/v1/services/aigc/video-generation/video-synthesis',
        query: '/api/v1/tasks/job-1',
      ),
      (
        id: 'agnes-ai/agnes-video-2.5',
        create: '/v1/videos',
        query: '/agnesapi',
      ),
      (
        id: 'kwaivgi/kling-4.0',
        create: '/omni-video/kling-4.0',
        query: '/tasks',
      ),
      (
        id: 'vidu/vidu-q3-pro',
        create: '/ent/v2/img2video',
        query: '/ent/v2/tasks/job-1/creations',
      ),
      (
        id: 'minimax/hailuo-3',
        create: '/v2/video_generation',
        query: '/v2/query/video_generation/job-1',
      ),
    ];
    for (final scenario in cases) {
      test(scenario.id, () async {
        final mediaModel = model(scenario.id);
        var queried = 0;
        final client = MockClient((request) async {
          if (request.url.host == 'assets.example') {
            expect(request.headers['authorization'], isNull);
            expect(request.headers['range'], 'bytes=0-12');
            return http.Response.bytes(
              _videoBytes,
              206,
              headers: {
                'content-type': 'video/mp4',
                'content-range': 'bytes 0-12/13',
              },
            );
          }
          expect(
            request.headers['authorization'],
            mediaModel.adapter == 'vidu'
                ? 'Token test-token'
                : 'Bearer test-token',
          );
          if (request.method == 'POST') {
            expect(request.url.path, scenario.create);
            final body = object(jsonDecode(request.body));
            expect(request.body, contains('fox in a forest'));
            expect(request.body, contains(_reference));
            if (mediaModel.adapter != 'kling') {
              expect(body['model'], mediaModel.upstreamModel);
            }
            if (mediaModel.adapter == 'qwen') {
              expect(request.headers['x-dashscope-async'], 'enable');
              expect(array(object(body['input'])['media']).single, {
                'type': 'first_frame',
                'url': _reference,
              });
            }
            if (mediaModel.adapter == 'agnes') {
              expect(body['mode'], 'keyframe');
              expect(body['seconds'], '5');
            }
            if (mediaModel.adapter == 'minimax') {
              expect(
                object(array(body['content']).last)['role'],
                'first_frame',
              );
              expect(body['resolution'], '768P');
            }
            return _json(_created(mediaModel.adapter));
          }
          queried++;
          expect(request.url.path, scenario.query);
          if (mediaModel.adapter == 'agnes') {
            expect(request.url.queryParameters, {
              'video_id': 'job-1',
              'model_name': mediaModel.upstreamModel,
            });
          }
          if (mediaModel.adapter == 'kling') {
            expect(request.url.queryParameters['task_ids'], 'job-1');
          }
          return _json(_completed(mediaModel.adapter, pending: queried == 1));
        });
        addTearDown(client.close);
        final run = handler([mediaModel], client);
        final submitted = await run(
          _request('POST', '/api/v1/videos', {
            'model': scenario.id,
            'prompt': 'fox in a forest',
            'duration': 5,
            'frame_images': [
              {..._input(_reference), 'frame_type': 'first_frame'},
            ],
          }),
        );
        final job = await _body(submitted);
        expect(submitted.statusCode, 202, reason: '$job');
        expect(job['id'], startsWith('gen-vid-'));
        expect(job['status'], 'pending');
        final polls = Uri.parse(job['polling_url'] as String);
        expect(polls.host, 'gateway.example');
        expect(
          (await _body(await run(_request('GET', polls.path, null))))['status'],
          'in_progress',
        );
        final ready = await _body(await run(_request('GET', polls.path, null)));
        expect(ready['status'], 'completed');
        expect(ready['unsigned_urls'], hasLength(1));
        final url = Uri.parse(array(ready['unsigned_urls']).single as String);
        final downloaded = await run(
          _request(
            'GET',
            url.toString(),
            null,
            headers: {'range': 'bytes=0-12'},
          ),
        );
        expect(downloaded.statusCode, 206);
        expect(downloaded.headers['content-type'], 'video/mp4');
        expect(downloaded.headers['content-range'], 'bytes 0-12/13');
        expect(
          await downloaded.read().expand((bytes) => bytes).toList(),
          _videoBytes,
        );
      });
    }
  });

  test('jobs retain the submitting key and backend after restart and enforce ownership', () async {
    final mediaModel = model('bytedance-seed/seedance-2.5');
    final env = Env(
      apiKeys: ['first', 'second'],
      adapterKeys: {
        'doubao': [
          ApiKey(type: ApiKeyType.bearer, apiKey: 'private-upstream-key'),
        ],
      },
    );
    var queries = 0;
    final client = MockClient((request) async {
      expect(request.headers['authorization'], 'Bearer private-upstream-key');
      if (request.method == 'POST') return _json(_created('doubao'));
      queries++;
      expect(request.url.host, 'provider.example');
      return _json(_completed('doubao'));
    });
    addTearDown(client.close);
    final run = handler(
      [mediaModel],
      client,
      access: MediaAccess(environment: env),
    );
    final submitted = await run(
      _request('POST', '/api/v1/videos', {
        'model': mediaModel.id,
        'prompt': 'a flower',
        'duration': 5,
      }, key: 'first'),
    );
    expect(submitted.statusCode, 202);
    final id = (await _body(submitted))['id'];
    final stored = await File('${directory.path}/$id.json').readAsString();
    expect(stored, isNot(contains('private-upstream-key')));
    expect(stored, isNot(contains('"first"')));
    env.adapterKeys['doubao']!.insert(
      0,
      ApiKey(type: ApiKeyType.bearer, apiKey: 'other-key'),
    );
    final restarted = handler(
      [],
      client,
      access: MediaAccess(environment: env),
    );
    expect(
      (await restarted(
        _request('GET', '/api/v1/videos/$id', null, key: 'second'),
      )).statusCode,
      404,
    );
    expect(
      (await restarted(
        _request(
          'GET',
          '/api/v1/videos/$id/content?index=-1',
          null,
          key: 'first',
        ),
      )).statusCode,
      400,
    );
    expect(queries, 0);
    final result = await restarted(
      _request('GET', '/api/v1/videos/$id', null, key: 'first'),
    );
    expect(result.statusCode, 200);
    expect((await _body(result))['status'], 'completed');
    expect(queries, 1);
  });

  test('discovers configured models and rejects invalid requests before contacting upstream', () async {
    final image = model('bytedance-seed/seedream-5.5');
    final video = model('bytedance-seed/seedance-2.5');
    final client = MockClient(
      (_) async => throw TestFailure('Unexpected upstream call'),
    );
    addTearDown(client.close);
    final run = handler([image, video], client);
    final catalog = await run(
      _request('GET', '/api/v1/images/models', null, key: null),
    );
    final models = array((await _body(catalog))['data']);
    expect(object(models.single)['id'], image.id);
    final endpoints = await run(
      _request('GET', '/api/v1/images/models/${image.id}/endpoints', null),
    );
    expect(
      array(object((await _body(endpoints))['data'])['endpoints']),
      hasLength(1),
    );
    final videos = await run(_request('GET', '/api/v1/videos/models', null));
    final item = object(array((await _body(videos))['data']).single);
    expect(item['supported_durations'], contains(5));
    expect(item['supported_resolutions'], contains('720p'));
    final missingKey = await run(
      _request('POST', '/api/v1/images', {}, key: null),
    );
    expect(missingKey.statusCode, 401);
    final streaming = await run(
      _request('POST', '/api/v1/images', {
        'model': image.id,
        'prompt': 'a tree',
        'stream': true,
      }),
    );
    expect(streaming.statusCode, 400);
    final unknown = await run(
      _request('POST', '/api/v1/videos', {
        'model': 'alibaba/dashscope-legacy',
        'prompt': 'a tree',
      }),
    );
    expect(unknown.statusCode, 404);
  });

  group('local image and video workflows', () {
    final cases = [
      (id: 'local/qwen-image', video: false),
      (id: 'local/minimax-h3', video: true),
      (id: 'comfyui/image', video: false),
      (id: 'comfyui/video', video: true),
    ];
    for (final scenario in cases) {
      test(scenario.id, () async {
        final mediaModel = model(
          scenario.id,
          settings: {
            'workflow': {
              '1': {
                'inputs': {'text': 'default', 'seed': 0},
              },
            },
            'inputs': {'prompt': '1.text', 'seed': '1.seed'},
            'outputNodes': ['9'],
          },
        );
        final client = MockClient((request) async {
          expect(request.headers['authorization'], isNull);
          if (request.method == 'POST') {
            expect(request.url.path, '/prompt');
            final body = object(jsonDecode(request.body));
            final node = object(object(body['prompt'])['1']);
            expect(node['inputs'], {'text': 'fox in a forest', 'seed': 7});
            return _json({'prompt_id': 'comfy-1'});
          }
          if (request.url.path == '/history/comfy-1') {
            final file = scenario.video ? 'asset.mp4' : 'asset.png';
            return _json({
              'comfy-1': {
                'status': {'completed': true, 'status_str': 'success'},
                'outputs': {
                  '9': {
                    scenario.video ? 'gifs' : 'images': [
                      {'filename': file, 'type': 'output', 'subfolder': 'lite'},
                    ],
                  },
                },
              },
            });
          }
          expect(request.url.path, '/view');
          expect(request.url.queryParameters['subfolder'], 'lite');
          return http.Response.bytes(
            scenario.video ? _videoBytes : base64Decode(_image),
            200,
            headers: {
              'content-type': scenario.video ? 'video/mp4' : 'image/png',
            },
          );
        });
        addTearDown(client.close);
        final run = handler([mediaModel], client);
        final response = await run(
          _request(
            'POST',
            scenario.video ? '/api/v1/videos' : '/api/v1/images',
            {
              'model': mediaModel.id,
              'prompt': 'fox in a forest',
              'seed': 7,
              if (!scenario.video) 'response_format': 'url',
            },
          ),
        );
        final json = await _body(response);
        if (scenario.video) {
          expect(response.statusCode, 202, reason: '$json');
          final content = await run(
            _request('GET', '/api/v1/videos/${json['id']}/content', null),
          );
          expect(content.statusCode, 200);
          expect(
            await content.read().expand((bytes) => bytes).toList(),
            _videoBytes,
          );
        } else {
          expect(response.statusCode, 200, reason: '$json');
          final item = object(array(json['data']).single);
          expect(item['b64_json'], _image);
          expect(item['url'], isNull);
        }
      });
    }

    test('Bonsai Image accepts PNG bytes from the PrismML server', () async {
      final mediaModel = model('local/bonsai-image');
      final client = MockClient((request) async {
        expect(request.url.path, '/generate');
        expect(request.headers['authorization'], isNull);
        expect(jsonDecode(request.body), {
          'backend': 'bonsai-ternary-mlx',
          'prompt': 'a tower',
          'width': 768,
          'height': 512,
          'seed': 23,
        });
        return http.Response.bytes(
          base64Decode(_image),
          200,
          headers: {'content-type': 'image/png'},
        );
      });
      addTearDown(client.close);
      final response = await handler([mediaModel], client)(
        _request('POST', '/api/v1/images', {
          'model': mediaModel.id,
          'prompt': 'a tower',
          'size': '768x512',
          'seed': 23,
        }),
      );
      expect(response.statusCode, 200);
      expect(
        object(array((await _body(response))['data']).single)['b64_json'],
        _image,
      );
    });
  });
}

Json _input(String url) => {
  'type': 'image_url',
  'image_url': {'url': url},
};

Request _request(
  String method,
  String path,
  Json? body, {
  String? key = 'test-token',
  Map<String, String> headers = const {},
}) => Request(
  method,
  Uri.parse('https://gateway.example').resolve(path),
  headers: {
    if (key != null) 'authorization': 'Bearer $key',
    if (body != null) 'content-type': 'application/json',
    ...headers,
  },
  body: body == null ? null : jsonEncode(body),
);

http.Response _json(Json data) => http.Response(
  jsonEncode(data),
  200,
  headers: {'content-type': 'application/json'},
);

Future<Json> _body(Response response) async =>
    object(jsonDecode(await response.readAsString()));

http.Response _agnesImage(Json body) {
  expect(body['response_format'], isNull);
  expect(object(body['extra_body'])['response_format'], 'b64_json');
  expect(object(body['extra_body'])['image'], _reference);
  return _json({
    'data': [
      {'b64_json': _image},
    ],
  });
}

Json _created(String adapter) => switch (adapter) {
  'doubao' => {'id': 'job-1'},
  'qwen' => {
    'output': {'task_id': 'job-1', 'task_status': 'PENDING'},
  },
  'agnes' => {'id': 'other-id', 'video_id': 'job-1', 'status': 'pending'},
  'kling' => {
    'code': 0,
    'data': {'id': 'job-1', 'status': 'submitted'},
  },
  'vidu' => {'task_id': 'job-1', 'state': 'created'},
  _ => {'task_id': 'job-1'},
};

Json _completed(String adapter, {bool pending = false}) => switch (adapter) {
  'doubao' => {
    'status': pending ? 'running' : 'succeeded',
    if (!pending) 'content': {'video_url': _videoUrl},
  },
  'qwen' => {
    'output': {
      'task_status': pending ? 'RUNNING' : 'SUCCEEDED',
      if (!pending) 'video_url': _videoUrl,
    },
  },
  'agnes' => {
    'status': pending ? 'processing' : 'completed',
    if (!pending) 'url': _videoUrl,
  },
  'kling' => {
    'code': 0,
    'data': [
      {
        'id': 'job-1',
        'status': pending ? 'processing' : 'succeeded',
        if (!pending)
          'outputs': [
            {'type': 'video', 'url': _videoUrl},
          ],
      },
    ],
  },
  'vidu' => {
    'state': pending ? 'processing' : 'success',
    if (!pending)
      'creations': [
        {'url': _videoUrl},
      ],
  },
  _ => {
    'task': {
      'status': pending ? 'running' : 'succeeded',
      if (!pending) 'content': {'url': _videoUrl},
    },
  },
};
