import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:lite_oneapi/lite_oneapi_client.dart';
import 'package:lite_oneapi/src/config.dart' show channelAdapterMapper;
import 'package:lite_oneapi/src/core/gateway_service.dart';
import 'package:lite_oneapi/src/sdk/native/diagnostics.dart';
import 'package:lite_oneapi/src/sdk/streaming/sse_event_mapper.dart';
import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'fixtures/native_upstream.dart';

void main() {
  test(
    'the default facade still takes named request maps and returns SSE frames',
    () async {
      final gateway = _LegacyProbeGateway();
      final client = LiteOneApiClient(gatewayService: gateway);
      final responses = client.responses;
      final responseRequest = nativeRequest(LiteOneApiProtocol.responses);
      expect(
        (await responses.create(request: responseRequest)).outputText,
        nativeText,
      );
      expect(
        (await responses.createStream(request: responseRequest).first)
            .eventName,
        'response.output_text.delta',
      );
      final messages = client.messages;
      final messagesRequest = nativeRequest(LiteOneApiProtocol.messages);
      expect(
        (await messages.create(request: messagesRequest))['extension'],
        'kept',
      );
      expect(
        (await messages.createStream(request: messagesRequest).first).eventName,
        'content_block_delta',
      );
      expect(gateway.paths, [
        '/v1/responses',
        '/v1/responses',
        '/v1/messages',
        '/v1/messages',
      ]);
    },
  );

  test(
    'all public Native APIs cold-start without config or logger side effects',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'lite-oneapi-native-test-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final packageConfig = (await Isolate.packageConfig)!.toFilePath();
      final fixture = (await Isolate.resolvePackageUri(
        Uri.parse('package:lite_oneapi/lite_oneapi_client.dart'),
      ))!.resolve('../test/fixtures/native_cold_start.dart').toFilePath();
      final result = await Process.run(
        Platform.resolvedExecutable,
        ['--packages=$packageConfig', fixture],
        workingDirectory: directory.path,
        environment: {'LOG_DIR': '${directory.path}/must-not-exist'},
      );
      expect(result.exitCode, 0, reason: '${result.stderr}\n${result.stdout}');
      final report = jsonDecode(result.stdout as String) as Map;
      expect(report['json'], List.filled(3, nativeText));
      expect(report['streams'], List.filled(3, nativeText));
      expect(report['requests'], [
        for (final protocol in LiteOneApiProtocol.values) ...[
          protocol.path,
          protocol.path,
        ],
      ]);
      expect(report['providers'], [11, 7, 9]);
      expect(report['rootLevel'], 'FINEST');
      expect(report['records'], ['before', 'after']);
      expect(report['cwdFiles'], isEmpty);
    },
  );

  test('registry views are read-only and reflect the existing adapter registrations', () {
    final protocols = LiteOneApiRegistry.listProtocols();
    final providers = LiteOneApiRegistry.listProviders(
      protocol: protocols.first,
    );
    expect(() => protocols.clear(), throwsUnsupportedError);
    expect(() => providers.clear(), throwsUnsupportedError);
    channelAdapterMapper['test-custom'] = channelAdapterMapper['openai']!;
    addTearDown(() => channelAdapterMapper.remove('test-custom'));
    expect(
      LiteOneApiRegistry.supportsProvider(
        protocol: LiteOneApiProtocol.chatCompletions,
        adapter: ' TEST-CUSTOM ',
      ),
      isTrue,
    );
    expect(
      LiteOneApiRegistry.supportsProvider(
        protocol: LiteOneApiProtocol.messages,
        adapter: 'test-custom',
      ),
      isFalse,
    );
    final updated = LiteOneApiRegistry.listProviders(protocol: protocols.first);
    expect(
      updated
          .singleWhere((provider) => provider.adapter == 'test-custom')
          .defaultEndpoint,
      isNull,
    );
    expect(
      providers.any((provider) => provider.adapter == 'test-custom'),
      isFalse,
    );
  });

  // Canonical routes and authentication are checked against the wire, not
  // against another invocation of the adapter.
  const paths = {
    LiteOneApiProtocol.chatCompletions: {
      'openai': '/v1/chat/completions',
      'anthropic': '/v1/chat/completions',
      'deepseek': '/v1/chat/completions',
      'doubao': '/api/v3/chat/completions',
      'glm': '/api/paas/v4/chat/completions',
      'hunyuan': '/v1/chat/completions',
      'kimi': '/v1/chat/completions',
      'mimo': '/v1/chat/completions',
      'minimax': '/v1/chat/completions',
      'qwen': '/compatible-mode/v1/chat/completions',
    },
    LiteOneApiProtocol.responses: {
      'openai': '/v1/responses',
      'deepseek': '/responses',
      'qwen': '/compatible-mode/v1/responses',
      'kimi': '/v1/responses',
      'doubao': '/api/v3/responses',
      'hunyuan': '/v1/responses',
    },
    LiteOneApiProtocol.messages: {
      'anthropic': '/v1/messages',
      'deepseek': '/anthropic/v1/messages',
      'qwen': '/apps/anthropic/v1/messages',
      'glm': '/api/anthropic/v1/messages',
      'kimi': '/anthropic/v1/messages',
      'minimax': '/anthropic/v1/messages',
      'doubao': '/api/compatible/v1/messages',
      'hunyuan': '/v1/messages',
    },
  };
  for (final MapEntry(key: protocol, value: adapters) in paths.entries) {
    group(protocol.name, () {
      for (final MapEntry(key: adapter, value: path) in adapters.entries) {
        test('$adapter builds its native path and authentication', () async {
          final received = <_Inbound>[];
          final server = await _listen((request) async {
            final inbound = await _Inbound.read(request);
            received.add(inbound);
            await writeNativeReply(
              request.response,
              protocol,
              stream: inbound.body['stream'] == true,
            );
          });
          final client = _client(
            server,
            adapter: adapter,
            basePath: '/proxy',
            headers: {'X-Host-Header': 'kept'},
          );
          final reply = await _raw(client, protocol);
          final frames = await _stream(client, protocol).toList();
          expect(reply['extension'], 'kept');
          expect(frames.first.id, 'event-1');
          expect(frames.first.eventName, isNotEmpty);

          final provider = LiteOneApiRegistry.listProviders(protocol: protocol)
              .singleWhere((provider) => provider.adapter == adapter);
          expect(provider.defaultEndpoint, path);
          expect(provider.defaultBaseUrl, isNotEmpty);
          expect(received, hasLength(2));
          for (final request in received) {
            expect(request.uri.path, '/proxy$path');
            expect(request.headers.value('x-host-header'), 'kept');
            expect(request.body['model'], nativeModel);
            if (adapter == 'mimo') {
              expect(request.headers.value('api-key'), 'native-test-key');
              expect(request.headers.value('authorization'), isNull);
            } else if (protocol == LiteOneApiProtocol.messages &&
                adapter != 'kimi') {
              expect(request.headers.value('x-api-key'), 'native-test-key');
              expect(request.headers.value('authorization'), isNull);
            } else {
              expect(
                request.headers.value('authorization'),
                'Bearer native-test-key',
              );
            }
            if (protocol == LiteOneApiProtocol.messages) {
              expect(request.headers.value('anthropic-version'), '2023-06-01');
            }
          }
          if (adapter == 'qwen' && protocol != LiteOneApiProtocol.messages) {
            expect(received.last.headers.value('x-dashscope-sse'), 'enable');
          }
        });
      }
    });
  }

  test('custom Base URLs and endpoints retain versions, prefixes, and query strings', () async {
    final observed = <String>[];
    final server = await _listen((request) async {
      observed.add(request.uri.toString());
      await request.drain<void>();
      await writeNativeReply(
        request.response,
        LiteOneApiProtocol.chatCompletions,
        stream: false,
      );
    });
    const cases = [
      (null, '/tenant/v1', null, '/tenant/v1/chat/completions'),
      ('openai_compatible', '/tenant/v2', null, '/tenant/v2/chat/completions'),
      (
        'openai',
        '/tenant/v5/chat/completions?region=eu',
        null,
        '/tenant/v5/chat/completions?region=eu',
      ),
      (
        'qwen',
        '/tenant/compatible-mode',
        null,
        '/tenant/compatible-mode/v1/chat/completions',
      ),
      (
        'qwen',
        '/tenant/compatible-mode/v2',
        null,
        '/tenant/compatible-mode/v2/chat/completions',
      ),
      (
        'qwen',
        '/tenant/v1',
        null,
        '/tenant/compatible-mode/v1/chat/completions',
      ),
      (
        'glm',
        '/proxy/api/paas/v4',
        null,
        '/proxy/api/paas/v4/chat/completions',
      ),
      ('glm', '/coding/v4', null, '/coding/v4/chat/completions'),
      ('doubao', '/proxy/api/v3', null, '/proxy/api/v3/chat/completions'),
      (
        'qwen',
        '/tenant/v1/chat/completions',
        'relay/chat',
        '/tenant/v1/relay/chat',
      ),
      (
        'qwen',
        '/tenant?region=eu',
        '/custom%20path?region=us',
        '/custom%20path?region=us',
      ),
    ];
    for (final (adapter, base, endpoint, expected) in cases) {
      await _client(
        server,
        adapter: adapter,
        basePath: base,
        endpoint: endpoint,
      ).chat.createRaw(nativeRequest(LiteOneApiProtocol.chatCompletions));
      expect(observed.last, expected);
    }
  });

  test('provider-specific request conversion and instance isolation work concurrently', () async {
    final captured = <String, _Inbound>{};
    Future<HttpServer> upstream(String tag) => _listen((request) async {
      captured[tag] = await _Inbound.read(request);
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode(nativeReply(LiteOneApiProtocol.chatCompletions, text: tag)),
      );
      await request.response.close();
    });
    final left = await upstream('left');
    final right = await upstream('right');
    final headers = {'X-Extra': 'snapshot'};
    final qwen = _client(
      left,
      adapter: 'qwen',
      key: 'left-key',
      headers: headers,
    );
    final mimo = _client(right, adapter: 'mimo', key: 'right-key');
    headers['X-Extra'] = 'changed';
    final outputs = await Future.wait([
      qwen.chat.create(
        model: nativeModel,
        messages: nativeChatMessages,
        maxCompletionTokens: 20,
      ),
      mimo.chat.create(model: nativeModel, messages: nativeChatMessages),
    ]);
    expect(
      outputs.map(
        (result) => result.choices.single.message.content!.single.text,
      ),
      ['left', 'right'],
    );
    expect(captured['left']!.body['max_tokens'], 20);
    expect(captured['left']!.body['max_completion_tokens'], isNull);
    expect(captured['left']!.headers.value('x-extra'), 'snapshot');
    expect(captured['left']!.headers.value('authorization'), 'Bearer left-key');
    expect(captured['right']!.headers.value('api-key'), 'right-key');
    expect(captured['right']!.body['model'], captured['left']!.body['model']);
  });

  test(
    'rejects invalid configuration, unsupported pairs, and invalid input',
    () async {
      expect(
        () => LiteOneApiClient.native(config: const LiteOneApiClientConfig()),
        throwsA(_kind(LiteOneApiErrorKind.configuration)),
      );
      for (final endpoint in [
        'https://other.example/route',
        '//other.example/route',
      ]) {
        expect(
          () => LiteOneApiClient.native(
            config: LiteOneApiClientConfig(
              baseUrl: 'http://127.0.0.1:1',
              endpoint: endpoint,
            ),
          ),
          throwsA(_kind(LiteOneApiErrorKind.configuration)),
        );
      }
      final client = LiteOneApiClient.native(
        config: const LiteOneApiClientConfig(
          baseUrl: 'http://127.0.0.1:1',
          adapter: 'openai',
        ),
      );
      addTearDown(client.close);
      await expectLater(
        _raw(client, LiteOneApiProtocol.messages),
        throwsA(_kind(LiteOneApiErrorKind.unsupportedProvider)),
      );
      await expectLater(
        client.chat.createRaw({'model': nativeModel}),
        throwsA(_kind(LiteOneApiErrorKind.invalidRequest)),
      );
    },
  );

  test('HTTP errors preserve status and redact credentials, even with verbose host logging', () async {
    final root = Logger.root;
    final saved = root.level;
    root.level = Level.FINEST;
    final records = <String>[];
    final logListener = root.onRecord.listen(
      (record) => records.add(record.message),
    );
    addTearDown(() async {
      await logListener.cancel();
      root.level = saved;
    });
    const secret = 'unique-auth-token';
    const headerSecret = 'unique-other-token';
    const querySecret = 'unique-query-token';
    final statusCodes = [400, 401, 429, 503].iterator;
    final server = await _listen((request) async {
      await request.drain<void>();
      statusCodes.moveNext();
      request.response
        ..statusCode = statusCodes.current
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode({
            'error': {
              'message':
                  'Upstream rejected $secret / $headerSecret / $querySecret',
            },
          }),
        );
      await request.response.close();
    });
    final diagnostics = <String>[];
    final client = _client(
      server,
      key: secret,
      basePath: '?token=$querySecret',
      headers: {'X-Proxy-Token': headerSecret},
      onLog: (_, message) => diagnostics.add(message),
    );
    for (final (status, kind) in [
      (400, LiteOneApiErrorKind.invalidRequest),
      (401, LiteOneApiErrorKind.authentication),
      (429, LiteOneApiErrorKind.rateLimited),
      (503, LiteOneApiErrorKind.upstream),
    ]) {
      await expectLater(
        _raw(client, LiteOneApiProtocol.responses),
        throwsA(
          _kind(kind)
              .having((error) => error.httpStatusCode, 'status', status)
              .having(
                (error) => error.message,
                'message',
                contains('Upstream rejected [REDACTED]'),
              )
              .having(
                (error) => error.toString(),
                'secrets',
                isNot(contains(RegExp('$secret|$headerSecret|$querySecret'))),
              ),
        ),
      );
    }
    expect(diagnostics, isNotEmpty);
    expect(
      diagnostics.join(),
      isNot(contains(RegExp('$secret|$headerSecret|$querySecret|Hello'))),
    );
    expect(root.level, Level.FINEST);
    expect(records, isEmpty);
  });

  test('credentials stay on the configured origin when upstream returns a redirect', () async {
    var forwarded = 0;
    final other = await _listen((request) async {
      forwarded++;
      await request.response.close();
    });
    final upstream = await _listen((request) async {
      expect(request.headers.value('x-api-key'), 'native-test-key');
      request.response.statusCode = HttpStatus.temporaryRedirect;
      request.response.headers.set(
        'location',
        'http://127.0.0.1:${other.port}/v1/messages',
      );
      await request.response.close();
    });
    await expectLater(
      _raw(_client(upstream), LiteOneApiProtocol.messages),
      throwsA(
        _kind(LiteOneApiErrorKind.upstream)
            .having((e) => e.httpStatusCode, 'status', 307),
      ),
    );
    expect(forwarded, 0);
  });
  test('raw SSE keeps in-band errors with sensitive fields redacted', () async {
    const secret = 'native-sse-secret';
    final bytes = utf8.encode(
      'event: error\ndata: ${jsonEncode({
        'type': 'error',
        'error': {
          'type': 'authentication_error',
          'message': 'Invalid key $secret',
          'headers': {'x-api-key': secret},
        },
      })}\n\n',
    );
    final diagnostics = NativeDiagnostics()..addSecret(secret);
    final frames = await LiteOneApiSseEventMapper.fromByteStream(
      Stream.value(bytes),
    ).map(diagnostics.sse).toList();
    expect(frames.single.eventName, 'error');
    expect(frames.single.data['error']['type'], 'authentication_error');
    expect(frames.single.data['error']['message'], 'Invalid key [REDACTED]');
    expect(frames.single.data['error']['headers'], '[REDACTED]');
  });
}

Future<HttpServer> _listen(Future<void> Function(HttpRequest) handle) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen(handle);
  return server;
}

LiteOneApiNativeClient _client(
  HttpServer server, {
  String? adapter,
  String basePath = '',
  String? endpoint,
  String key = 'native-test-key',
  Map<String, String> headers = const {},
  LiteOneApiLogHandler? onLog,
}) {
  final client = LiteOneApiClient.native(
    config: LiteOneApiClientConfig(
      baseUrl: 'http://127.0.0.1:${server.port}$basePath',
      apiKey: key,
      adapter: adapter,
      endpoint: endpoint,
      headers: headers,
    ),
    timeout: const Duration(seconds: 5),
    onLog: onLog,
  );
  addTearDown(client.close);
  return client;
}

Future<Map<String, dynamic>> _raw(
  LiteOneApiNativeClient client,
  LiteOneApiProtocol protocol,
) {
  final body = nativeRequest(protocol);
  return switch (protocol) {
    LiteOneApiProtocol.chatCompletions => client.chat.createRaw(body),
    LiteOneApiProtocol.responses => client.responses.createRaw(body),
    LiteOneApiProtocol.messages => client.messages.createRaw(body),
  };
}

Stream<LiteOneApiSseEvent> _stream(
  LiteOneApiNativeClient client,
  LiteOneApiProtocol protocol,
) {
  final body = nativeRequest(protocol);
  return switch (protocol) {
    LiteOneApiProtocol.chatCompletions => client.chat.createRawStream(body),
    LiteOneApiProtocol.responses => client.responses.createRawStream(body),
    LiteOneApiProtocol.messages => client.messages.createRawStream(body),
  };
}

TypeMatcher<LiteOneApiException> _kind(LiteOneApiErrorKind kind) =>
    isA<LiteOneApiException>().having((e) => e.kind, 'kind', kind);

class _Inbound {
  final Uri uri;
  final HttpHeaders headers;
  final Map<String, dynamic> body;
  _Inbound(this.uri, this.headers, this.body);
  static Future<_Inbound> read(HttpRequest request) async => _Inbound(
    request.uri,
    request.headers,
    jsonDecode(await utf8.decoder.bind(request).join()) as Map<String, dynamic>,
  );
}

class _LegacyProbeGateway extends LiteOneApiGatewayService {
  final paths = <String>[];

  @override
  Future<Response> handleJsonRequest({
    required String payload,
    required String requestPath,
    required Map<String, String> requestHeaders,
    String method = 'POST',
  }) async {
    paths.add(requestPath);
    final protocol = LiteOneApiProtocol.values.singleWhere(
      (protocol) => protocol.path == requestPath,
    );
    final body = jsonDecode(payload) as Map;
    return body['stream'] == true
        ? Response.ok(nativeFirstEvent(protocol))
        : Response.ok(
            jsonEncode(nativeReply(protocol)),
            headers: {'content-type': 'application/json'},
          );
  }
}
