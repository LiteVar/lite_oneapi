import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dart_openai_sdk/dart_openai_sdk.dart' as sdk;
import 'package:lite_oneapi/src/api/middleware.dart';
import 'package:lite_oneapi/src/config.dart';
import 'package:lite_oneapi/src/core/gateway_service.dart';
import 'package:lite_oneapi/src/model.dart';
import 'package:lite_oneapi/src/realtime/audio.dart';
import 'package:lite_oneapi/src/realtime/gateway.dart';
import 'package:lite_oneapi/src/realtime/route.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf;
import 'package:shelf_router/shelf_router.dart';
import 'package:test/test.dart';

typedef Json = Map<String, dynamic>;

RealtimeRoute resolve(
  Map<String, String> params, [
  Map<String, String>? headers,
]) => RealtimeRoute.resolve(
  Request(
    'GET',
    Uri.http('localhost', '/v1/realtime', params),
    headers: headers,
  ),
  modelMapping,
);

void main() {
  group('Realtime routing', () {
    test('adapter overrides conflicting mapping and header, retaining arbitrary model', () {
      final route = resolve(
        {'model': 'doubao-seeduplex', 'adapter': 'QWEN'},
        {'X-Adapter': 'openai'},
      );
      expect(
        route.uri.toString(),
        'wss://dashscope.aliyuncs.com/api-ws/v1/realtime?model=doubao-seeduplex',
      );
      expect(route.inputRate, 24000);
      expect(
        resolve({'model': 'gpt-realtime', 'channel': 'glm'}).uri.toString(),
        'wss://open.bigmodel.cn/api/paas/v4/realtime',
      );
      expect(
        resolve(
          {'model': 'gpt-realtime'},
          {'X-Adapter': 'doubao'},
        ).upstreamModel,
        'gpt-realtime',
      );
    });
    test('model-only defaults and fallback with custom base', () {
      expect(
        resolve({'model': 'doubao-seed-realtime-1.0'}).upstreamModel,
        '1.3.0.0',
      );
      expect(
        resolve({'model': 'doubao-seed-realtime-1.0'}).uri.path,
        '/api/v3/realtime',
      );
      expect(
        resolve({'model': 'qwen3.8-omni-flash-realtime'}).inputRate,
        16000,
      );
      expect(
        resolve({'model': 'glm-realtime-air'}).provider,
        RealtimeProvider.glm,
      );
      expect(resolve({'model': 'gpt-realtime'}).uri.host, 'api.openai.com');
      expect(
        resolve({'model': 'a/b +?', 'base_url': 'https://demo.test/prefix/v1'})
            .uri
            .toString(),
        'wss://demo.test/prefix/v1/realtime?model=a%2Fb+%2B%3F',
      );
      expect(
        resolve({
          'model': 'qwen-plus',
          'base_url': 'ws://demo.test/api-ws/v1/realtime',
        }).uri.path,
        '/api-ws/v1/realtime',
      );
    });
    test('invalid override never falls back or replaces authority', () {
      for (final params in [
        {'model': 'gpt-realtime', 'adapter': 'unknown'},
        {'model': 'missing'},
        {'adapter': 'openai'},
        {'model': 'gpt-realtime', 'endpoint': '//elsewhere.test/path'},
        {'model': 'gpt-realtime', 'endpoint': 'https://elsewhere.test/path'},
        {'model': 'gpt-realtime', 'base_url': 'file:///example'},
        {'model': 'gpt-realtime', 'base_url': 'ws://user:secret@example.com'},
      ]) {
        expect(() => resolve(params), throwsA(isA<RealtimeError>()));
      }
    });
  });

  test('streaming resampling is independent of audio packet boundaries', () {
    final pcm = Uint8List.fromList(List.generate(4800, (i) => i % 256));
    final continuous = PcmDownsampler().convert(pcm);
    final stream = PcmDownsampler();
    final split = [
      ...stream.convert(pcm.sublist(0, 2)),
      ...stream.convert(pcm.sublist(2, 890)),
      ...stream.convert(pcm.sublist(890)),
    ];
    expect(continuous, hasLength(3200));
    expect(continuous, contains(isNonZero));
    expect(split, continuous);
  });

  test(
    'authenticated OpenAI tunnel keeps frames and does not leak managed key',
    () async {
      final server = await _Server.start(managed: true);
      final link = await server.connect(
        'openai',
        extra: {'X-Upstream-Api-Key': 'external', 'X-Endpoint': '/override'},
      );
      expect(link.request.uri.path, '/override');
      expect(link.request.uri.queryParameters, {'model': 'unlisted'});
      expect(link.request.headers.value('authorization'), 'Bearer external');
      expect(link.request.headers.value('x-adapter'), isNull);
      expect(link.client.ws.protocol, 'realtime');
      const raw = '{ "type": "session.update", "session": {"extra": true} }';
      link.client.ws.add(raw);
      expect(await link.vendor.nextFrame(), raw);
      link.vendor.ws.add(raw);
      expect(await link.client.nextFrame(), raw);
      await link.client.ws.close();
      expect(await link.vendor.events.moveNext(), isFalse);
    },
  );

  for (final (provider, voice) in [
    ('openai', 'marin'),
    ('qwen', 'Tina'),
    ('glm', 'tongtong'),
    ('doubao', 'zh_female_vv_jupiter_bigtts'),
  ]) {
    test(
      'SDK connects, updates voice and streams audio through $provider',
      () async {
        final server = await _Server.start();
        final realtime = sdk.OpenAIClient(
          baseUrl: 'http://127.0.0.1:${server.gateway.port}/v1',
          apiKey: 'client',
          additionalHeaders: {
            'X-Adapter': provider,
            'X-Base-URL': 'ws://127.0.0.1:${server.vendor.port}',
          },
          requestsTimeOut: const Duration(seconds: 3),
          showLogs: false,
        ).realtime;
        addTearDown(realtime.dispose);
        final omni = provider == 'qwen' || provider == 'glm';
        final vendor = server.vendor.first.then((request) async {
          final peer = _Peer(await WebSocketTransformer.upgrade(request));
          addTearDown(() => peer.ws.close());
          if (provider == 'doubao') {
            expect((await peer.next())['type'], 'session.create');
          }
          peer.send({
            'type': 'session.created',
            'session': {
              'id': 'sess_1',
              'model': 'deployment',
              if (omni)
                'voice': voice
              else
                'audio': {
                  'output': {'voice': voice},
                },
            },
          });
          return peer;
        });
        final session = await realtime.connect(model: 'deployment');
        final peer = await vendor;
        expect(session.model, 'deployment');
        expect(session.voice, voice);
        final updatedVoice = provider == 'openai' ? 'cedar' : 'Vendor-Voice';
        final update = realtime.updateSession(
          sessionConfig: session.copyWith(
            instructions: 'hello',
            voice: updatedVoice,
          ),
        );
        final sent = await peer.next();
        expect(sent['type'], 'session.update');
        final config = sent['session'];
        expect(config['instructions'], 'hello');
        if (provider == 'glm') {
          expect(config['max_response_output_tokens'], 1024);
        }
        final outputVoice = omni
            ? config['voice']
            : config['audio']['output']['voice'];
        expect(outputVoice, updatedVoice);
        peer.send({'type': 'session.updated', 'session': config});
        await update;
        expect(realtime.currentSession!.voice, updatedVoice);
        await realtime.sendAudioData(audioData: Uint8List(960));
        final packet = await peer.next();
        expect(packet['type'], 'input_audio_buffer.append');
        expect(
          base64Decode(packet['audio']),
          hasLength(provider == 'doubao' ? 640 : 960),
        );
        final delta = realtime.eventStream.firstWhere(
          (event) =>
              event.type ==
              sdk.OpenAIRealtimeEventTypeModel.responseOutputAudioDelta,
        );
        peer.send({
          'type': omni ? 'response.audio.delta' : 'response.output_audio.delta',
          'delta': 'AAAAAA==',
        });
        expect(
          (await delta.timeout(const Duration(seconds: 3))).toMap()['delta'],
          'AAAAAA==',
        );
        await realtime.disconnect();
        expect(realtime.isConnected, isFalse);
      },
    );
  }

  for (final provider in ['qwen', 'glm']) {
    test(
      '$provider converts both directions for the same unregistered model',
      () async {
        final server = await _Server.start();
        final link = await server.connect(
          provider,
          viaQuery: provider == 'glm',
        );
        final glm = provider == 'glm';
        expect(
          link.request.uri.path,
          glm ? '/api/paas/v4/realtime' : '/api-ws/v1/realtime',
        );
        expect(
          link.request.uri.queryParameters,
          glm ? isEmpty : {'model': 'unlisted'},
        );
        expect(link.request.headers.value('authorization'), 'Bearer client');
        link.vendor.send({
          'type': 'session.created',
          'session': {'id': 'session-id', 'voice': 'abc'},
        });
        final created = (await link.client.next())['session'];
        expect(created['model'], 'unlisted');
        expect(created['audio']['output']['voice'], 'abc');
        expect(created['type'], 'realtime');
        link.client.send({
          'type': 'session.update',
          'event_id': 's1',
          'session': {
            'type': 'realtime',
            'output_modalities': ['audio'],
            'audio': {
              'input': {
                'turn_detection': null,
                'format': {'type': 'audio/pcm', 'rate': 24000},
              },
              'output': {
                'voice': {'id': 'v'},
              },
            },
            'instructions': 'hello',
            'extension': {'flag': true},
          },
        });
        final update = await link.vendor.next();
        expect(update['event_id'], 's1');
        final config = update['session'];
        expect(config['modalities'], ['text', 'audio']);
        expect(config['voice'], 'v');
        expect(config['turn_detection'], isNull);
        expect(config['extension']['flag'], true);
        if (glm) {
          expect(config['model'], 'unlisted');
          expect(config['input_audio_format'], 'pcm24');
          expect(config['beta_fields']['chat_mode'], 'audio');
        } else {
          expect(config['audio']['input']['format'], {
            'type': 'pcm',
            'sample_rate': 24000,
          });
          expect(config.containsKey('turn_detection'), isTrue);
        }
        link.vendor.send({'type': 'session.updated', 'session': config});
        final ack = await link.client.next();
        expect(ack['session']['output_modalities'], ['audio']);
        expect(ack['session']['audio']['input']['format']['rate'], 24000);
        expect(ack['session']['audio']['output']['voice'], 'v');
        for (final type in [
          'input_audio_buffer.append',
          'input_audio_buffer.commit',
          'response.create',
          'response.cancel',
        ]) {
          final event = {
            'type': type,
            if (type.endsWith('append')) 'audio': 'AAAAAA==',
          };
          link.client.send(event);
          expect(await link.vendor.next(), event);
        }
        for (final type in ['audio', 'audio_transcript', 'text']) {
          link.vendor.send({
            'type': 'response.$type.delta',
            'delta': 'abc',
            'response_id': 'r1',
          });
          expect(await link.client.next(), {
            'type': 'response.output_$type.delta',
            'delta': 'abc',
            'response_id': 'r1',
          });
        }
        link.vendor.send({
          'type': 'response.done',
          'response': {
            'usage': {'total_tokens': 15},
            'output': [
              {
                'content': [
                  {'type': 'audio', 'transcript': 'test'},
                ],
              },
            ],
          },
        });
        final done = (await link.client.next())['response'];
        expect(done['usage']['total_tokens'], 15);
        expect(done['output'][0]['content'][0]['type'], 'output_audio');
        await link.vendor.ws.close();
        expect(await link.client.events.moveNext(), isFalse);
      },
    );
  }

  test('Doubao creates a session, paces PCM, flushes before commit, and returns GA audio', () async {
    final server = await _Server.start();
    final link = await server.connect('doubao', viaQuery: true);
    expect(link.request.headers.value('authorization'), isNull);
    expect(link.request.headers.value('x-api-key'), 'client');
    expect(link.request.uri.path, '/api/v3/duplex/realtime/dialogue');
    final create = await link.vendor.next();
    expect(create['type'], 'session.create');
    expect(create['session']['model'], 'unlisted');
    expect(create['session']['audio']['output']['format']['type'], 'pcm_s16le');
    link.vendor.send({
      'type': 'session.created',
      'session': {'id': 'a'},
    });
    expect(
      (await link.client.next())['session']['audio']['input']['format']['rate'],
      24000,
    );
    link.client.send({
      'type': 'session.update',
      'session': {
        'instructions': 'be concise',
        'audio': {
          'output': {
            'voice': {'id': 'z'},
          },
        },
      },
    });
    final config = (await link.vendor.next())['session'];
    expect(config['id'], 'a');
    expect(config['audio']['output']['voice'], 'z');
    link.vendor.send({'type': 'session.updated', 'session': config});
    final updated = await link.client.next();
    expect(updated['type'], 'session.updated');
    expect(updated['session']['audio']['output']['voice'], 'z');
    link.client.send({
      'type': 'input_audio_buffer.append',
      'audio': base64Encode(Uint8List(1230)),
    });
    link.client.send({'type': 'input_audio_buffer.commit'});
    link.client.send({'type': 'response.create'});
    for (var i = 0; i < 2; i++) {
      final packet = await link.vendor.next();
      expect(packet['type'], 'input_audio_buffer.append');
      expect(base64Decode(packet['audio']), hasLength(640));
    }
    expect((await link.vendor.next())['type'], 'input_audio_buffer.commit');
    link.vendor.send({'type': 'response.output_audio.delta', 'delta': 'abcd'});
    expect((await link.client.next())['delta'], 'abcd');
    link.vendor.send({
      'type': 'response.done',
      'usage': {'total_tokens': 2},
    });
    expect((await link.client.next())['response']['usage']['total_tokens'], 2);
    expect((await link.vendor.next())['type'], 'input_audio_mute.commit');
    link.client.send({
      'type': 'input_audio_buffer.append',
      'audio': base64Encode(Uint8List(960)),
    });
    expect((await link.vendor.next())['type'], 'input_audio_unmute.commit');
    expect((await link.vendor.next())['type'], 'input_audio_buffer.append');
  });

  test(
    'early Qwen audio waits for the implicit configuration and resamples',
    () async {
      final server = await _Server.start();
      final link = await server.connect(
        'qwen',
        model: 'qwen3.8-omni-flash-realtime',
      );
      link.client.send({
        'type': 'input_audio_buffer.append',
        'audio': base64Encode(Uint8List(960)),
      });
      link.client.send({'type': 'input_audio_buffer.commit'});
      final config = (await link.vendor.next())['session'];
      expect(config['audio']['input']['format']['sample_rate'], 16000);
      final first = link.vendor.next();
      final waiting = await Future.any([
        first.then((_) => false),
        Future.delayed(const Duration(milliseconds: 50), () => true),
      ]);
      expect(waiting, isTrue);
      link.vendor.send({'type': 'session.updated', 'session': config});
      expect(base64Decode((await first)['audio']), hasLength(640));
      expect((await link.vendor.next())['type'], 'input_audio_buffer.commit');
      link.vendor.send({'type': 'input_audio_buffer.committed'});
      expect(
        (await link.client.next())['type'],
        'input_audio_buffer.committed',
      );
    },
  );

  test(
    'managed sockets balance keys independently and release them on close',
    () async {
      final server = await _Server.start(managed: true);
      final requests = StreamIterator(server.vendor);
      addTearDown(requests.cancel);
      Future<(_Peer, _Peer)> open(String expected) async {
        final client = _Peer(
          await WebSocket.connect(
            '${server.url}?model=managed',
            headers: {'X-Api-Key': 'client'},
          ),
        );
        expect(await requests.moveNext(), isTrue);
        final request = requests.current;
        expect(request.headers.value('authorization'), 'Bearer $expected');
        final upstream = _Peer(await WebSocketTransformer.upgrade(request));
        addTearDown(() async {
          await client.ws.close();
          await upstream.ws.close();
        });
        return (client, upstream);
      }

      await open('private');
      final (second, secondVendor) = await open('alternate');
      await open('private');
      await open('alternate');
      await second.ws.close();
      expect(await secondVendor.events.moveNext(), isFalse);
      await open('alternate');
    },
  );

  test(
    'failed upstream handshake closes with a sanitized error event',
    () async {
      final server = await _Server.start();
      server.vendor.listen((request) {
        request.response.statusCode = 401;
        request.response.write('secret');
        request.response.close();
      });
      final client = _Peer(
        await WebSocket.connect(
          '${server.url}?model=managed',
          headers: {'Authorization': 'Bearer client'},
        ),
      );
      final error = await client.next();
      expect(error['type'], 'error');
      expect(error['error']['code'], 'upstream_connection_failed');
      expect(error.toString(), isNot(contains('secret')));
      expect(await client.events.moveNext(), isFalse);
      expect(client.ws.closeCode, 4502);
    },
  );

  test('invalid input is recoverable and echoes the event id', () async {
    final server = await _Server.start();
    final link = await server.connect('glm');
    link.client.ws.add('not json');
    expect((await link.client.next())['type'], 'error');
    link.client.send({
      'type': 'session.update',
      'event_id': 'e1',
      'session': {
        'audio': {
          'input': {
            'format': {'type': 'audio/pcmu'},
          },
        },
      },
    });
    expect((await link.client.next())['error']['event_id'], 'e1');
    link.client.send({'type': 'session.update', 'session': {}});
    expect((await link.vendor.next())['type'], 'session.update');
  });

  test('rejects missing credentials, invalid routing and absent managed keys before upgrade', () async {
    final server = await _Server.start(managed: true);
    for (final (query, key, status) in [
      ('model=x&adapter=openai', 'wrong', 401),
      ('model=x', 'client', 404),
      ('model=x&adapter=missing', 'client', 400),
      ('model=x&adapter=glm', 'client', 503),
    ]) {
      await expectLater(
        WebSocket.connect(
          '${server.url}?$query',
          headers: {'Authorization': 'Bearer $key'},
        ),
        throwsA(
          isA<WebSocketException>().having(
            (e) => e.httpStatusCode,
            'status',
            status,
          ),
        ),
      );
    }
    final response = await LiteOneApiGatewayService().handleHttp(
      Request('GET', Uri.parse('http://test/v1/realtime')),
    );
    expect(response.statusCode, 426);
  });
}

class _Peer {
  final WebSocket ws;
  late final events = StreamIterator(ws);
  _Peer(this.ws);

  void send(Json value) => ws.add(jsonEncode(value));
  Future<String> nextFrame() async {
    expect(await events.moveNext().timeout(const Duration(seconds: 3)), isTrue);
    return events.current as String;
  }

  Future<Json> next() async => jsonDecode(await nextFrame()) as Json;
}

class _Server {
  final HttpServer gateway;
  final HttpServer vendor;
  _Server(this.gateway, this.vendor);
  String get url => 'ws://127.0.0.1:${gateway.port}/v1/realtime';

  static Future<_Server> start({bool managed = false}) async {
    final vendor = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final service = LiteOneApiGatewayService(
      realtimeGateway: RealtimeGateway(
        mapping: ModelMapping(
          models: modelMapping.models,
          realtime: [
            ...modelMapping.realtime,
            RealtimeModel(
              names: ['managed'],
              adapter: 'openai',
              baseUrl: 'ws://127.0.0.1:${vendor.port}',
            ),
          ],
        ),
        environment: managed
            ? Env(
                apiKeys: ['client'],
                adapterKeys: {
                  'openai': [
                    ApiKey(type: ApiKeyType.bearer, apiKey: 'private'),
                    ApiKey(type: ApiKeyType.bearer, apiKey: 'alternate'),
                  ],
                },
              )
            : null,
      ),
    );
    final router = Router()..all('/<path|.*>', service.handleHttp);
    final handler = const Pipeline()
        .addMiddleware(checkAuthorization())
        .addMiddleware(logRequest())
        .addHandler(router.call);
    final gateway = await shelf.serve(handler, InternetAddress.loopbackIPv4, 0);
    addTearDown(() async {
      await gateway.close(force: true);
      await vendor.close(force: true);
    });
    return _Server(gateway, vendor);
  }

  Future<({_Peer client, _Peer vendor, HttpRequest request})> connect(
    String adapter, {
    bool viaQuery = false,
    String model = 'unlisted',
    Map<String, String> extra = const {},
  }) async {
    final upstream = Completer<({_Peer peer, HttpRequest request})>();
    vendor.listen((request) async {
      final peer = _Peer(await WebSocketTransformer.upgrade(request));
      upstream.complete((peer: peer, request: request));
    });
    final base = 'ws://127.0.0.1:${vendor.port}';
    final uri = Uri.parse(url).replace(
      queryParameters: {
        'model': model,
        if (viaQuery) ...{'channel': adapter, 'base_url': base},
      },
    );
    final client = _Peer(
      await WebSocket.connect(
        uri.toString(),
        protocols: ['realtime'],
        headers: {
          'Authorization': 'Bearer client',
          if (!viaQuery) ...{'X-Adapter': adapter, 'X-Base-URL': base},
          ...extra,
        },
      ),
    );
    final joined = await upstream.future.timeout(const Duration(seconds: 3));
    addTearDown(() async {
      await client.ws.close();
      await joined.peer.ws.close();
      await client.events.cancel();
      await joined.peer.events.cancel();
    });
    return (client: client, vendor: joined.peer, request: joined.request);
  }
}
