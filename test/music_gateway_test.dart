import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lite_oneapi/lite_oneapi.dart';
import 'package:lite_oneapi/src/media/access.dart';
import 'package:lite_oneapi/src/media/model.dart';
import 'package:lite_oneapi/src/model.dart';
import 'package:lite_oneapi/src/music/gateway.dart';
import 'package:lite_oneapi/src/music/model.dart';
import 'package:lite_oneapi/src/music/tasks.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

const _miniMax = 'minimax/music-3.0';
const _elevenLabs = 'elevenlabs/music-v2';
const _aceStep = 'local/acestep-v15-turbo';
const _mureka = 'mureka/mureka-9.5';
const _lyria = 'google/lyria-3.5';
const _localMiniMax = 'local/minimax-music-3';
const _stableAudio = 'local/stable-audio-3-small-music';
const _yue2 = 'local/yue2-3b';
const _magenta = 'local/magenta-realtime-2';
const _caller = 'gateway-test-token';
const _otherCaller = 'gateway-other-token';
const _wavBase64 =
    'UklGRigAAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YQQAAAAA/4B/';
const _mp3 = [0x49, 0x44, 0x33, 0x04, 0x00, 0x00];

void main() {
  final example =
      jsonDecode(File('bin/music-example.json').readAsStringSync()) as Json;
  final models = (example['models'] as List)
      .cast<Json>()
      .map(MusicModel.fromJson)
      .toList();
  late MusicTaskStore store;

  setUp(() async {
    final directory = await Directory.systemTemp.createTemp(
      'lite-oneapi-music-',
    );
    store = MusicTaskStore(directory);
    addTearDown(() => directory.delete(recursive: true));
  });

  Handler gateway(http.Client client, {MediaAccess? access}) {
    final service = LiteOneApiGatewayService(
      musicGateway: MusicGateway(
        models: models,
        tasks: store,
        access: access ?? MediaAccess(transparent: true),
        httpClient: client,
      ),
    );
    return const Pipeline()
        .addMiddleware(checkAuthorization())
        .addMiddleware(logRequest())
        .addHandler(service.handleHttp);
  }

  test(
    'OpenMusic discovery requires Bearer and decodes the model ID once',
    () async {
      final client = MockClient(
        (_) async => throw StateError('Unexpected upstream request'),
      );
      final handler = gateway(
        client,
        access: MediaAccess(environment: Env(apiKeys: [_caller])),
      );

      await _expectError(
        await _request(handler, 'GET', '/v1/music/models', token: null),
        401,
        'unauthorized',
      );
      await _expectError(
        await _request(handler, 'GET', '/v1/music/models', token: _otherCaller),
        401,
        'unauthorized',
      );

      final catalog = await _json(
        await _request(handler, 'GET', '/v1/music/models'),
      );
      expect(catalog['object'], 'list');
      expect(array(catalog['data']).map((model) => model['id']), [
        _aceStep,
        _localMiniMax,
        _stableAudio,
        _yue2,
        _magenta,
      ]);
      final response = await _request(
        handler,
        'GET',
        '/api/v1/music/models/local%2Facestep-v15-turbo',
      );
      expect(response.statusCode, 200);
      final model = await _json(response);
      expect(model['object'], 'model');
      expect(model['type'], 'music');
      expect(model['id'], _aceStep);
      expect(model['features'], containsPair('reference_audio', true));
      expect(
        array(model['capabilities']['time_signature']['allowed_values'])
            .map((value) => value['string']),
        contains('6/8'),
      );
      await _expectError(
        await _request(
          handler,
          'GET',
          '/v1/music/models/local%252Facestep-v15-turbo',
        ),
        404,
        'model_not_found',
      );
    },
  );

  test('unsupported fields and invalid combinations are rejected before generation', () async {
    var calls = 0;
    final handler = gateway(
      MockClient((_) async {
        calls++;
        return http.Response('', 500);
      }),
    );
    final cases = <(Json, String, String)>[
      (
        {'model': _elevenLabs, 'prompt': 'piano', 'bpm': 90},
        'unsupported_parameter',
        'bpm',
      ),
      (
        {'model': _elevenLabs, 'prompt': 'piano', 'duration': 2},
        'invalid_request',
        'duration',
      ),
      (
        {'model': _miniMax, 'lyrics': 'Sing this', 'instrumental': true},
        'parameter_conflict',
        'lyrics',
      ),
      (
        {'model': _mureka, 'prompt': 'piano', 'duration': 119},
        'invalid_request',
        'duration',
      ),
      (
        {'model': _localMiniMax, 'prompt': 'piano'},
        'invalid_request',
        'lyrics',
      ),
      (
        {'model': _stableAudio, 'prompt': 'piano', 'duration': 121},
        'invalid_request',
        'duration',
      ),
      (
        {
          'model': _aceStep,
          'prompt': 'piano',
          'provider': {
            'options': {
              'acestep': {'src_audio_path': '/etc/example'},
            },
          },
        },
        'unsupported_parameter',
        'provider.options.acestep.src_audio_path',
      ),
      (
        {
          'model': _aceStep,
          'prompt': 'piano',
          'webhook_url': 'https://example.invalid/hooks',
        },
        'unsupported_parameter',
        'webhook_url',
      ),
      (
        {
          'model': _aceStep,
          'prompt': 'piano',
          'input_references': [_reference('https://example.invalid/sound.wav')],
        },
        'invalid_request',
        'input_references',
      ),
    ];
    for (final (body, code, param) in cases) {
      await _expectError(
        await _request(handler, 'POST', '/v1/music', body: body),
        400,
        code,
        param: param,
      );
    }
    expect(calls, 0);
  });

  test('MiniMax tasks accept concurrent replay, isolate owners, and persist audio until deletion', () async {
    final release = Completer<void>();
    final wav = base64Decode(_wavBase64);
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      expect(
        request.url.toString(),
        'https://api.minimax.io/v1/music_generation',
      );
      expect(request.headers['authorization'], 'Bearer provider-minimax-key');
      expect(jsonDecode(request.body), {
        'model': 'music-3.0',
        'lyrics': 'Under the moon',
        'output_format': 'hex',
        'stream': false,
        'audio_setting': {'format': 'wav', 'sample_rate': 44100},
      });
      await release.future;
      return _upstreamJson({
        'data': {
          'status': 2,
          'audio': wav
              .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
              .join(),
        },
        'extra_info': {
          'music_duration': 25364,
          'music_sample_rate': 44100,
          'music_channel': 2,
        },
        'base_resp': {'status_code': 0},
      });
    });
    final access = MediaAccess(
      environment: Env(
        apiKeys: [_caller, _otherCaller],
        adapterKeys: {
          'minimax': [
            ApiKey(type: ApiKeyType.bearer, apiKey: 'provider-minimax-key'),
          ],
        },
      ),
    );
    final handler = gateway(client, access: access);
    final body = {
      'model': _miniMax,
      'lyrics': 'Under the moon',
      'sample_rate': 44100,
      'output_format': 'wav',
    };
    Future<Response> submit(Json input) => _request(
      handler,
      'POST',
      '/v1/music',
      body: input,
      idempotencyKey: 'song-1',
    );
    final responses = await Future.wait([
      submit(body),
      submit({
        'output_format': 'wav',
        'sample_rate': 44100.0,
        'lyrics': 'Under the moon',
        'model': _miniMax,
      }),
    ]);
    expect(responses.map((response) => response.statusCode), [202, 202]);
    final path = responses.first.headers['location']!;
    final accepted = await _json(responses.first);
    expect(path, '/v1/music/${accepted['id']}');
    expect((await _json(responses.last))['id'], accepted['id']);
    await _expectError(
      await submit({...body, 'lyrics': 'New lyrics'}),
      409,
      'idempotency_conflict',
    );
    await _expectError(
      await _request(handler, 'GET', path, token: _otherCaller),
      404,
      'task_not_found',
    );
    await _expectError(
      await _request(handler, 'GET', '$path/content'),
      409,
      'content_not_ready',
    );
    await _expectError(
      await _request(handler, 'POST', '$path/cancel'),
      409,
      'cancellation_unsupported',
    );
    await _expectError(
      await _request(handler, 'DELETE', path),
      409,
      'task_not_terminal',
    );

    release.complete();
    final completed = await _completed(handler, path);
    expect(completed['usage'], {
      'generated_tracks': 1,
      'generated_seconds': 25.364,
    });
    final track = object(array(completed['data']).single);
    expect(track, containsPair('sample_rate', 44100));
    expect(track, containsPair('channels', 2));
    expect(calls, 1);

    final restartedHandler = gateway(client, access: access);
    final download = await _request(
      restartedHandler,
      'GET',
      track['audio_url'] as String,
    );
    expect(download.statusCode, 200);
    expect(download.headers['content-type'], 'audio/wav');
    expect(await download.read().expand((chunk) => chunk).toList(), wav);
    await _expectError(
      await _request(handler, 'POST', '$path/cancel'),
      409,
      'task_not_cancellable',
    );
    expect((await _request(restartedHandler, 'DELETE', path)).statusCode, 204);
    await _expectError(await submit(body), 404, 'task_not_found');
    await _expectError(
      await _request(restartedHandler, 'GET', '$path/content'),
      404,
      'task_not_found',
    );
    expect(
      await store.directory
          .list(recursive: true)
          .where((entry) => entry.path.endsWith('.audio'))
          .toList(),
      isEmpty,
    );
  });

  test('ElevenLabs uses its API key and publishes binary tracks; history pages are owner-scoped', () async {
    final client = MockClient((request) async {
      expect(request.url.path, '/v1/music');
      expect(request.url.queryParameters, {'output_format': 'mp3_44100_128'});
      expect(request.headers['xi-api-key'], _caller);
      expect(request.headers['authorization'], isNull);
      expect(jsonDecode(request.body), {
        'model_id': 'music_v2',
        'prompt': 'Quiet piano',
        'music_length_ms': 14500,
        'force_instrumental': true,
      });
      return http.Response.bytes(
        _mp3,
        200,
        headers: {'content-type': 'audio/mpeg'},
      );
    });
    final handler = gateway(client);
    const body = {
      'model': _elevenLabs,
      'prompt': 'Quiet piano',
      'duration': 14.5,
      'instrumental': true,
      'output_format': 'mp3',
    };
    final paths = <String>[];
    for (var i = 0; i < 2; i++) {
      final response = await _request(
        handler,
        'POST',
        '/api/v1/music',
        body: body,
      );
      expect(response.statusCode, 202);
      final path = response.headers['location']!;
      expect(path, startsWith('/api/v1/music/music_'));
      paths.add(path);
      final done = await _completed(handler, path);
      expect(done['data'][0]['audio_url'], '$path/content?track_id=track_1');
    }
    final audio = await _request(handler, 'GET', '${paths.last}/content');
    expect(audio.headers['content-type'], 'audio/mpeg');
    expect(await audio.read().expand((chunk) => chunk).toList(), _mp3);

    final first = await _json(
      await _request(handler, 'GET', '/v1/music?limit=1'),
    );
    expect(first['data'][0]['id'], paths.last.split('/').last);
    final cursor = Uri.encodeQueryComponent(first['next_cursor'] as String);
    expect((await _request(handler, 'DELETE', paths.last)).statusCode, 204);
    final second = await _json(
      await _request(handler, 'GET', '/v1/music?limit=1&cursor=$cursor'),
    );
    expect(second['data'][0]['id'], paths.first.split('/').last);
    expect(second.containsKey('next_cursor'), isFalse);
    final other = await _json(
      await _request(handler, 'GET', '/v1/music', token: _otherCaller),
    );
    expect(other['data'], isEmpty);
  });

  test('ACE-Step uploads a style reference and normalizes multiple asynchronous tracks', () async {
    final wav = base64Decode(_wavBase64);
    var polls = 0;
    final client = MockClient((request) async {
      expect(request.url.origin, 'http://127.0.0.1:8001');
      expect(request.headers['authorization'], isNull);
      switch (request.url.path) {
        case '/release_task':
          expect(request.method, 'POST');
          expect(
            request.headers['content-type'],
            startsWith('multipart/form-data;'),
          );
          final multipart = latin1.decode(request.bodyBytes);
          expect(
            multipart,
            contains('name="reference_audio"; filename="reference.wav"'),
          );
          expect(multipart, contains('name="time_signature"\r\n\r\n6'));
          expect(multipart, contains('name="batch_size"\r\n\r\n2'));
          expect(multipart, contains('name="lyrics"\r\n\r\n[Instrumental]'));
          expect(multipart, contains('name="thinking"\r\n\r\ntrue'));
          return _upstreamJson({
            'code': 200,
            'data': {'task_id': 'ace-id', 'status': 'queued'},
          });
        case '/query_result':
          expect(jsonDecode(request.body), {
            'task_id_list': ['ace-id'],
          });
          polls++;
          return _upstreamJson({
            'code': 200,
            'data': [
              {
                'task_id': 'ace-id',
                'status': polls == 1 ? 0 : 1,
                'result': jsonEncode([
                  {'file': '/v1/audio?path=%2Fresult%2Fone.wav'},
                  {
                    'url': 'https://different.example/v1/audio?path=%2Fresult%2Ftwo.wav',
                  },
                ]),
              },
            ],
          });
        case '/v1/audio':
          final path = request.url.queryParameters['path'];
          expect(path, anyOf('/result/one.wav', '/result/two.wav'));
          final body = path == '/result/one.wav'
              ? wav
              : [...wav.take(wav.length - 1), 0x01];
          return http.Response.bytes(
            body,
            200,
            headers: {'content-type': 'audio/wav'},
          );
        default:
          throw StateError('Unexpected upstream request');
      }
    });
    final handler = gateway(client);
    final response = await _request(
      handler,
      'POST',
      '/v1/music',
      body: {
        'model': _aceStep,
        'prompt': 'Quiet strings',
        'time_signature': '6/8',
        'instrumental': true,
        'n': 2,
        'input_references': [_reference('data:audio/wav;base64,$_wavBase64')],
        'provider': {
          'options': {
            'acestep': {'thinking': true},
          },
        },
      },
    );
    expect(response.statusCode, 202);
    final path = response.headers['location']!;
    final completed = await _completed(handler, path);
    expect(completed['usage'], {'generated_tracks': 2});
    expect(polls, 2);
    await _expectError(
      await _request(handler, 'GET', '$path/content'),
      400,
      'track_id_required',
    );
    await _expectError(
      await _request(handler, 'GET', '$path/content?track_id=track_9'),
      404,
      'track_not_found',
    );
    final audio = await _request(
      handler,
      'GET',
      '$path/content?track_id=track_2',
    );
    expect(await audio.read().expand((chunk) => chunk).last, 0x01);
  });

  group('Mureka generation modes', () {
    final wav = base64Decode(_wavBase64);
    final cases =
        <
          ({
            String operation,
            String query,
            Json fields,
            Json body,
            String format,
            int n,
          })
        >[
          (
            operation: '/v1/song/generate',
            query: '/v1/song/query/mureka-task',
            fields: {'lyrics': '[Verse]\nQuiet tide', 'duration': 180, 'n': 2},
            body: {'lyrics': '[Verse]\nQuiet tide', 'duration': 180, 'n': 2},
            format: 'mp3',
            n: 2,
          ),
          (
            operation: '/v1/song/easy-generate',
            query: '/v1/song/query/mureka-task',
            fields: {
              'prompt': 'Folk song about a quiet tide',
              'output_format': 'wav',
            },
            body: {'prompt': 'Folk song about a quiet tide', 'n': 1},
            format: 'wav',
            n: 1,
          ),
          (
            operation: '/v1/instrumental/generate',
            query: '/v1/instrumental/query/mureka-task',
            fields: {'prompt': 'Piano', 'instrumental': true},
            body: {'prompt': 'Piano', 'n': 1},
            format: 'mp3',
            n: 1,
          ),
        ];
    for (final scenario in cases) {
      test(scenario.operation, () async {
        final requests = <String>[];
        final completedUpstream = {
          'id': 'mureka-task',
          'status': 'succeeded',
          'choices': [
            for (var index = 1; index <= scenario.n; index++)
              {
                'url': 'https://cdn.mureka.ai/output-$index.mp3',
                'wav_url': 'https://cdn.mureka.ai/output-$index.wav',
                'duration': 125000,
                'title': 'Quiet tide',
                'lyrics_sections': [
                  {
                    'lines': [
                      {'text': 'Quiet tide'},
                    ],
                  },
                ],
              },
          ],
        };
        final handler = gateway(
          MockClient((request) async {
            requests.add(request.url.path);
            if (request.url.host == 'cdn.mureka.ai') {
              expect(request.headers['authorization'], isNull);
              expect(request.followRedirects, isFalse);
              expect(request.url.path, endsWith('.${scenario.format}'));
              return http.Response.bytes(
                scenario.format == 'wav' ? wav : _mp3,
                200,
                headers: {
                  'content-type': scenario.format == 'wav'
                      ? 'audio/wav'
                      : 'audio/mpeg',
                },
              );
            }
            expect(request.url.host, 'api.mureka.ai');
            expect(request.headers['authorization'], 'Bearer $_caller');
            if (request.method == 'POST') {
              expect(request.url.path, scenario.operation);
              expect(jsonDecode(request.body), {
                'model': 'mureka-9.5',
                ...scenario.body,
              });
              if (scenario.format == 'wav') {
                return _upstreamJson(completedUpstream);
              }
              return _upstreamJson({'id': 'mureka-task', 'status': 'queued'});
            }
            expect(request.method, 'GET');
            expect(request.url.path, scenario.query);
            return _upstreamJson(completedUpstream);
          }),
        );
        final accepted = await _request(
          handler,
          'POST',
          '/v1/music',
          body: {'model': _mureka, ...scenario.fields},
        );
        expect(accepted.statusCode, 202);
        final done = await _completed(handler, accepted.headers['location']!);
        expect(requests.first, scenario.operation);
        if (scenario.format != 'wav') expect(requests[1], scenario.query);
        expect(done['usage'], {
          'generated_tracks': scenario.n,
          'generated_seconds': 125 * scenario.n,
        });
        final track = object(array(done['data']).last);
        expect(track, containsPair('lyrics', 'Quiet tide'));
        final audio = await _request(
          handler,
          'GET',
          track['audio_url'] as String,
        );
        expect(
          await audio.read().expand((chunk) => chunk).toList(),
          scenario.format == 'wav' ? wav : _mp3,
        );
      });
    }
  });

  test(
    'Mureka rejects a result URL outside its configured and CDN origins',
    () async {
      var upstreamCalls = 0;
      final handler = gateway(
        MockClient((request) async {
          upstreamCalls++;
          expect(request.method, 'POST');
          return _upstreamJson({
            'id': 'mureka-task',
            'status': 'succeeded',
            'choices': [
              {'url': 'https://cdn.mureka.ai.invalid/output.mp3'},
            ],
          });
        }),
      );
      final accepted = await _request(
        handler,
        'POST',
        '/v1/music',
        body: {'model': _mureka, 'prompt': 'song about a quiet tide'},
      );
      expect(accepted.statusCode, 202);
      final failed = await _finished(handler, accepted.headers['location']!);
      expect(failed['status'], 'failed');
      expect(failed['error']['code'], 'upstream_error');
      expect(upstreamCalls, 1);
    },
  );

  test('Lyria uses the Interactions revision, prompt controls and inline WAV output', () async {
    final wav = base64Decode(_wavBase64);
    final handler = gateway(
      MockClient((request) async {
        expect(
          request.url.toString(),
          'https://generativelanguage.googleapis.com/v1beta/interactions',
        );
        expect(request.headers['x-goog-api-key'], _caller);
        expect(request.headers['authorization'], isNull);
        expect(request.headers['api-revision'], '2026-05-20');
        final body = object(jsonDecode(request.body));
        expect(body['model'], 'lyria-3.5');
        expect(body['store'], false);
        expect(body['response_format'], {
          'type': 'audio',
          'mime_type': 'audio/wav',
        });
        expect(body['input'], contains('Target duration: 120 seconds.'));
        expect(body['input'], contains('[Verse]\nQuiet tide'));
        return _upstreamJson({
          'status': 'completed',
          'steps': [
            {
              'type': 'model_output',
              'content': [
                {'type': 'text', 'text': 'Quiet tide'},
                {'type': 'audio', 'mime_type': 'audio/wav', 'data': _wavBase64},
              ],
            },
          ],
        });
      }),
    );
    final info = await _json(
      await _request(handler, 'GET', '/v1/music/models/google%2Flyria-3.5'),
    );
    expect(info['capabilities']['duration']['support'], 'prompt');
    expect(info['capabilities']['output_format']['support'], 'native');
    final accepted = await _request(
      handler,
      'POST',
      '/v1/music',
      body: {
        'model': _lyria,
        'prompt': 'Quiet piano',
        'lyrics': '[Verse]\nQuiet tide',
        'duration': 120,
        'output_format': 'wav',
      },
    );
    expect(accepted.statusCode, 202);
    final path = accepted.headers['location']!;
    await _completed(handler, path);
    final audio = await _request(handler, 'GET', '$path/content');
    expect(audio.headers['content-type'], 'audio/wav');
    expect(await audio.read().expand((chunk) => chunk).toList(), wav);
  });

  test('local MiniMax sends lyrics and caption to SGLang without a client credential', () async {
    final wav = base64Decode(_wavBase64);
    final handler = gateway(
      MockClient((request) async {
        expect(request.url.toString(), 'http://127.0.0.1:8000/v1/audio/speech');
        expect(request.headers['authorization'], isNull);
        expect(jsonDecode(request.body), {
          'model': 'MiniMaxAI/MiniMax-Music3',
          'input': '[Verse]\nQuiet tide',
          'instructions': 'Quiet piano',
          'response_format': 'wav',
          'stream': false,
          'seed': 7,
          'max_new_tokens': 750,
        });
        return http.Response.bytes(
          wav,
          200,
          headers: {'content-type': 'audio/wav'},
        );
      }),
    );
    final accepted = await _request(
      handler,
      'POST',
      '/v1/music',
      body: {
        'model': _localMiniMax,
        'prompt': 'Quiet piano',
        'lyrics': '[Verse]\nQuiet tide',
        'seed': 7,
        'provider': {
          'options': {
            'minimax-local': {'max_new_tokens': 750},
          },
        },
      },
    );
    expect(accepted.statusCode, 202);
    final path = accepted.headers['location']!;
    await _completed(handler, path);
    final response = await _request(handler, 'GET', '$path/content');
    expect(await response.read().expand((chunk) => chunk).toList(), wav);
  });

  test(
    'Stable Audio 3 uses the local endpoint and measured track metadata',
    () async {
      final wav = base64Decode(_wavBase64);
      final handler = gateway(
        MockClient((request) async {
          expect(request.url.toString(), 'http://127.0.0.1:8002/generate');
          expect(request.headers['authorization'], isNull);
          expect(jsonDecode(request.body), {
            'model': 'small-music',
            'prompt': 'Quiet piano',
            'duration': 20.5,
            'seed': 8,
            'instrumental': true,
          });
          return http.Response.bytes(
            wav,
            200,
            headers: {
              'content-type': 'audio/wav',
              'x-audio-duration': '20.25',
              'x-audio-sample-rate': '44100',
              'x-audio-channels': '2',
            },
          );
        }),
      );
      final accepted = await _request(
        handler,
        'POST',
        '/v1/music',
        body: {
          'model': _stableAudio,
          'prompt': 'Quiet piano',
          'duration': 20.5,
          'seed': 8,
          'instrumental': true,
        },
      );
      expect(accepted.statusCode, 202);
      final path = accepted.headers['location']!;
      final done = await _completed(handler, path);
      final track = object(array(done['data']).single);
      expect(track['duration'], 20.25);
      expect(track['sample_rate'], 44100);
      expect(track['channels'], 2);
      final response = await _request(handler, 'GET', '$path/content');
      expect(await response.read().expand((chunk) => chunk).toList(), wav);
    },
  );

  group('audio.cpp local music', () {
    final cases = [
      (
        model: _yue2,
        upstream: 'yue2',
        body: <String, dynamic>{
          'prompt': 'Acoustic pop',
          'lyrics': '[Verse]\nHarbor lights',
          'seed': 42,
          'provider': {
            'options': {
              'yue2': {'cot': 'off'},
            },
          },
        },
        request: <String, dynamic>{
          'text': '[Verse]\nHarbor lights',
          'seed': 42,
          'options': {'style': 'Acoustic pop', 'cot': 'off'},
        },
      ),
      (
        model: _magenta,
        upstream: 'magenta-rt2',
        body: <String, dynamic>{
          'prompt': 'Disco funk',
          'duration': 12.5,
          'instrumental': true,
          'seed': 17,
          'output_format': 'wav',
        },
        request: <String, dynamic>{
          'text': 'Disco funk',
          'options': {'duration_sec': 12.5, 'seed': 17},
        },
      ),
    ];
    for (final scenario in cases) {
      test('${scenario.model} generates a downloadable WAV', () async {
        final handler = gateway(
          MockClient((request) async {
            expect(request.method, 'POST');
            expect(
              request.url.toString(),
              'http://127.0.0.1:8080/v1/tasks/run',
            );
            expect(request.headers['authorization'], isNull);
            expect(jsonDecode(request.body), {
              'model': scenario.upstream,
              'request': scenario.request,
            });
            return _upstreamJson({
              'audio': _wavBase64,
              'sample_rate': 8000,
              'channels': 1,
              'timing': {'audio_duration_ms': 0.5},
            });
          }),
        );
        final accepted = await _request(
          handler,
          'POST',
          '/v1/music',
          body: {'model': scenario.model, ...scenario.body},
        );
        expect(accepted.statusCode, 202);
        final task = await _completed(handler, accepted.headers['location']!);
        final track = object(array(task['data']).single);
        expect(track['duration'], 0.0005);
        expect(track['sample_rate'], 8000);
        expect(track['channels'], 1);
        final audio = await _request(
          handler,
          'GET',
          track['audio_url'] as String,
        );
        expect(audio.statusCode, 200);
        expect(audio.headers['content-type'], 'audio/wav');
        expect(
          await audio.read().expand((chunk) => chunk).toList(),
          base64Decode(_wavBase64),
        );
      });
    }

    test('non-WAV bytes fail the task without publishing audio', () async {
      final handler = gateway(
        MockClient((_) async {
          return _upstreamJson({'audio': base64Encode(_mp3)});
        }),
      );
      final accepted = await _request(
        handler,
        'POST',
        '/v1/music',
        body: {'model': _magenta, 'prompt': 'Disco funk'},
      );
      expect(accepted.statusCode, 202);
      final path = accepted.headers['location']!;
      final task = await _finished(handler, path);
      expect(task['status'], 'failed');
      expect(task['error']['code'], 'upstream_error');
      await _expectError(
        await _request(handler, 'GET', '$path/content'),
        409,
        'content_unavailable',
      );
    });
  });

  test(
    'a persisted active task becomes failed after gateway restart',
    () async {
      final access = MediaAccess(transparent: true);
      const id = 'music_interrupted';
      await store.save(
        access.owner(_caller),
        const MusicTask(
          id: id,
          model: _aceStep,
          createdMicros: 1,
          status: MusicStatus.inProgress,
        ),
      );
      final handler = gateway(
        MockClient(
          (_) async => throw StateError('Unexpected upstream request'),
        ),
      );
      final path = '/v1/music/$id';
      final result = await _json(await _request(handler, 'GET', path));
      expect(result['status'], 'failed');
      expect(result['error']['code'], 'generation_interrupted');
      await _expectError(
        await _request(handler, 'GET', '$path/content'),
        409,
        'content_unavailable',
      );
    },
  );
}

Json _reference(String url) => {
  'type': 'audio_url',
  'role': 'style',
  'audio_url': {'url': url},
};

Future<Response> _request(
  Handler handler,
  String method,
  String path, {
  String? token = _caller,
  Json? body,
  String? idempotencyKey,
}) async => handler(
  Request(
    method,
    Uri.parse('http://gateway.example$path'),
    headers: {
      if (token != null) 'authorization': 'Bearer $token',
      'idempotency-key': ?idempotencyKey,
      if (body != null) 'content-type': 'application/json',
    },
    body: body == null ? null : jsonEncode(body),
  ),
);

Future<Json> _json(Response response) async =>
    jsonDecode(await response.readAsString()) as Json;

http.Response _upstreamJson(Json body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

Future<void> _expectError(
  Response response,
  int status,
  String code, {
  String? param,
}) async {
  final body = await _json(response);
  expect(response.statusCode, status, reason: '$body');
  expect(body['error']['code'], code);
  if (param != null) expect(body['error']['param'], param);
}

Future<Json> _completed(Handler handler, String path) async {
  final body = await _finished(handler, path);
  expect(body['status'], 'completed', reason: '$body');
  return body;
}

Future<Json> _finished(Handler handler, String path) async {
  final timeout = Stopwatch()..start();
  while (timeout.elapsed < const Duration(seconds: 8)) {
    final response = await _request(handler, 'GET', path);
    final body = await _json(response);
    expect(response.statusCode, 200, reason: '$body');
    if (const {'completed', 'failed', 'cancelled'}.contains(body['status'])) {
      return body;
    }
    expect(body['status'], anyOf('queued', 'in_progress'), reason: '$body');
    await Future<void>.delayed(const Duration(milliseconds: 15));
  }
  throw StateError('Music task did not complete: $path');
}
