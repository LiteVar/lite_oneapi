import 'dart:convert';
import 'dart:io';

import 'package:lite_oneapi/lite_oneapi_client.dart'
    show
        LiteOneApiClient,
        LiteOneApiClientConfig,
        OpenAIChatCompletionChoiceMessageContentItemModel,
        OpenAIChatCompletionChoiceMessageModel,
        OpenAIChatCompletionModel,
        OpenAIChatMessageRole;
import 'package:lite_oneapi/src/adapters/chat_completions/deepseek/adapter.dart';
import 'package:lite_oneapi/src/adapters/exception.dart';
import 'package:lite_oneapi/src/adapters/chat_completions/glm/adapter.dart';
import 'package:lite_oneapi/src/adapters/chat_completions/kimi/adapter.dart';
import 'package:lite_oneapi/src/adapters/chat_completions/mimo/adapter.dart';
import 'package:lite_oneapi/src/adapters/chat_completions/minimax/adapter.dart';
import 'package:lite_oneapi/src/adapters/chat_completions/openai/adapter.dart';
import 'package:lite_oneapi/src/adapters/chat_completions/openai/model/chat_completions_request.dart';
import 'package:lite_oneapi/src/adapters/chat_completions/qwen/adapter.dart';
import 'package:lite_oneapi/src/adapters/reasoning_compatibility.dart';
import 'package:lite_oneapi/src/core/gateway_service.dart';
import 'package:lite_oneapi/src/api/meta.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

void main() {
  group('reasoning controls', () {
    test(
        'Qwen 3.8 maps effort to its supported level and preserves JSON schema',
        () async {
      final Map<String, dynamic> body = await QwenAdapter().convertRequest(
        _request(),
        _meta('qwen3.8-max', {
          'reasoning_effort': 'high',
          'response_format': {
            'type': 'json_schema',
            'json_schema': {
              'name': 'answer',
              'schema': {
                'type': 'object',
                'properties': {
                  'ok': {'type': 'boolean'}
                }
              },
            },
          },
          'messages': [
            {
              'role': 'assistant',
              'content': 'prior',
              'reasoning_content': 'kept'
            },
          ],
        }),
      );

      expect(body['reasoning_effort'], 'xhigh');
      expect(body.containsKey('enable_thinking'), isFalse);
      expect(body['response_format']['type'], 'json_schema');
      expect(body['messages'][0]['reasoning_content'], 'kept');
    });

    test('Qwen maps reasoning_effort none to disabling thinking', () async {
      final Map<String, dynamic> body = await QwenAdapter().convertRequest(
        _request(),
        _meta('qwen3.8-flash', {'reasoning_effort': 'none'}),
      );

      expect(body['enable_thinking'], isFalse);
      expect(body.containsKey('reasoning_effort'), isFalse);
    });

    test('Qwen older models map effort to the boolean switch', () async {
      final Map<String, dynamic> body = await QwenAdapter().convertRequest(
        _request(),
        _meta('qwen3-max', {'reasoning_effort': 'high'}),
      );

      expect(body['enable_thinking'], isTrue);
      expect(body.containsKey('reasoning_effort'), isFalse);
    });

    test('Qwen translates thinking keep into preserve_thinking', () async {
      final Map<String, dynamic> body = await QwenAdapter().convertRequest(
        _request(),
        _meta('qwen3.8-max', {
          'thinking': {'type': 'enabled', 'keep': 'all'},
        }),
      );

      expect(body['enable_thinking'], isTrue);
      expect(body['preserve_thinking'], isTrue);
      expect(body.containsKey('thinking'), isFalse);
    });

    test('conflicting canonical and alias controls return a request error', () {
      expect(
        () => ReasoningCompatibility.apply(
          body: {
            'reasoning_effort': 'high',
            'enable_thinking': false,
          },
          provider: 'qwen',
          model: 'qwen3.8-max',
        ),
        throwsA(isA<UnsupportedRequestException>()),
      );
    });

    test('GLM 5.1 maps effort to a thinking switch', () async {
      final Map<String, dynamic> body = await GLMAdapter().convertRequest(
        _request(),
        _meta('glm-5.1', {'reasoning_effort': 'high'}),
      );
      expect(body.containsKey('reasoning_effort'), isFalse);
      expect(body['thinking']['type'], 'enabled');
    });

    test('GLM 5.3 maps medium to a supported effort level', () async {
      final Map<String, dynamic> body = await GLMAdapter().convertRequest(
        _request(),
        _meta('glm-5.3', {'reasoning_effort': 'medium'}),
      );
      expect(body['reasoning_effort'], 'high');
    });

    test('GLM 5.3 rejects disabling its always-on thinking', () {
      expect(
        () => ReasoningCompatibility.apply(
          body: {'reasoning_effort': 'none'},
          provider: 'glm',
          model: 'glm-5.3-flash',
        ),
        throwsA(isA<UnsupportedRequestException>()),
      );
    });

    test('GLM maps standard token limit, stop, and developer role fields',
        () async {
      final Map<String, dynamic> body = await GLMAdapter().convertRequest(
        _request(),
        _meta('glm-5.3', {
          'max_completion_tokens': 80,
          'stop': 'END',
          'messages': [
            {'role': 'developer', 'content': 'Be concise.'},
          ],
        }),
      );

      expect(body['max_tokens'], 80);
      expect(body.containsKey('max_completion_tokens'), isFalse);
      expect(body['stop'], ['END']);
      expect(body['messages'][0]['role'], 'system');
    });

    test('GLM rejects response schemas its API does not support', () async {
      await expectLater(
        GLMAdapter().convertRequest(
          _request(),
          _meta('glm-5.3', {
            'response_format': {
              'type': 'json_schema',
              'json_schema': {
                'name': 'answer',
                'schema': {'type': 'object'}
              },
            },
          }),
        ),
        throwsA(isA<UnsupportedRequestException>()),
      );
    });

    test('Kimi K2.6 maps effort to its binary switch', () async {
      final Map<String, dynamic> body = await KimiAdapter().convertRequest(
        _request(),
        _meta('kimi-k2.6', {'reasoning_effort': 'low'}),
      );
      expect(body.containsKey('reasoning_effort'), isFalse);
      expect(body['thinking']['type'], 'enabled');
    });

    test('OpenAI maps enable_thinking false to reasoning_effort none',
        () async {
      final Map<String, dynamic> body = await OpenAIAdapter().convertRequest(
        _request(),
        _meta('gpt-5.5', {'enable_thinking': false}),
      );
      expect(body['reasoning_effort'], 'none');
      expect(body.containsKey('enable_thinking'), isFalse);
    });

    test(
        'OpenAI drops a thinking-off control for models without a reasoning switch',
        () async {
      final List<Map<String, dynamic>> controls = <Map<String, dynamic>>[
        {'enable_thinking': false},
        {
          'thinking': {'type': 'disabled'},
        },
      ];
      for (final Map<String, dynamic> control in controls) {
        for (final String model in const ['deepseek-v4-flash', 'gpt-4o']) {
          final Map<String, dynamic> body =
              await OpenAIAdapter().convertRequest(
            _request(),
            _meta(model, control),
          );
          final String reason = '$model $control';
          expect(body.containsKey('enable_thinking'), isFalse, reason: reason);
          expect(body.containsKey('thinking'), isFalse, reason: reason);
          expect(body.containsKey('reasoning_effort'), isFalse, reason: reason);
        }
      }
    });

    test('OpenAI drops a thinking-on alias for models without a reasoning switch',
        () async {
      final List<Map<String, dynamic>> controls = <Map<String, dynamic>>[
        {'enable_thinking': true},
        {
          'thinking': {'type': 'enabled'},
        },
        {
          'thinking': {'type': 'adaptive'},
        },
      ];
      for (final Map<String, dynamic> control in controls) {
        for (final String model in const [
          'deepseek-v4.1-flash',
          'qwen3.8-flash',
          'claude-haiku-5-5',
          'gpt-4o',
        ]) {
          final Map<String, dynamic> body =
              await OpenAIAdapter().convertRequest(
            _request(),
            _meta(model, control),
          );
          final String reason = '$model $control';
          expect(body.containsKey('enable_thinking'), isFalse, reason: reason);
          expect(body.containsKey('thinking'), isFalse, reason: reason);
          expect(body.containsKey('reasoning_effort'), isFalse, reason: reason);
        }
      }
    });

    test('OpenAI keeps an explicit effort next to a thinking-on alias',
        () async {
      final Map<String, dynamic> body = await OpenAIAdapter().convertRequest(
        _request(),
        _meta('deepseek-v4.1-flash', {
          'reasoning_effort': 'high',
          'enable_thinking': true,
        }),
      );
      expect(body['reasoning_effort'], 'high');
      expect(body.containsKey('enable_thinking'), isFalse);
      expect(body.containsKey('thinking'), isFalse);
    });

    test('OpenAI still rejects an effort that conflicts with the alias',
        () async {
      await expectLater(
        OpenAIAdapter().convertRequest(
          _request(),
          _meta('deepseek-v4.1-flash', {
            'reasoning_effort': 'none',
            'enable_thinking': true,
          }),
        ),
        throwsA(isA<UnsupportedRequestException>()),
      );
    });

    test('OpenAI reasoning models do not turn a thinking-on alias into an effort',
        () async {
      for (final String model in const ['gpt-6-luna', 'gpt-5.5']) {
        final Map<String, dynamic> body = await OpenAIAdapter().convertRequest(
          _request(),
          _meta(model, {'enable_thinking': true}),
        );
        expect(body.containsKey('enable_thinking'), isFalse, reason: model);
        expect(body.containsKey('thinking'), isFalse, reason: model);
        expect(body.containsKey('reasoning_effort'), isFalse, reason: model);
      }
    });

    test('OpenAI drops a thinking-off alias for models that always reason',
        () async {
      final List<Map<String, dynamic>> controls = <Map<String, dynamic>>[
        {'enable_thinking': false},
        {
          'thinking': {'type': 'disabled'},
        },
      ];
      for (final Map<String, dynamic> control in controls) {
        for (final String model in const [
          'gpt-6.1-sol',
          'gpt-6-astra',
          'GPT-6.1-SOL',
        ]) {
          final Map<String, dynamic> body =
              await OpenAIAdapter().convertRequest(
            _request(),
            _meta(model, control),
          );
          final String reason = '$model $control';
          expect(body.containsKey('enable_thinking'), isFalse, reason: reason);
          expect(body.containsKey('thinking'), isFalse, reason: reason);
          expect(body.containsKey('reasoning_effort'), isFalse, reason: reason);
        }
      }
    });

    test('OpenAI still rejects an explicit reasoning_effort none on them',
        () async {
      final List<Map<String, dynamic>> controls = <Map<String, dynamic>>[
        {'reasoning_effort': 'none'},
        {'reasoning_effort': 'none', 'enable_thinking': false},
      ];
      for (final Map<String, dynamic> control in controls) {
        for (final String model in const ['gpt-6.1-sol', 'gpt-6-astra']) {
          await expectLater(
            OpenAIAdapter().convertRequest(_request(), _meta(model, control)),
            throwsA(
              isA<UnsupportedRequestException>().having(
                (UnsupportedRequestException e) => e.message,
                'message',
                contains('reasoning_effort: none'),
              ),
            ),
            reason: '$model $control',
          );
        }
      }
    });

    test('OpenAI still rejects reasoning_effort minimal on gpt-6.1-sol',
        () async {
      await expectLater(
        OpenAIAdapter().convertRequest(
          _request(),
          _meta('gpt-6.1-sol', {'reasoning_effort': 'minimal'}),
        ),
        throwsA(isA<UnsupportedRequestException>()),
      );
    });

    test('OpenAI keeps enabled effort on models that always reason', () async {
      final Map<String, dynamic> body = await OpenAIAdapter().convertRequest(
        _request(),
        _meta('gpt-6.1-sol', {'reasoning_effort': 'high'}),
      );
      expect(body['reasoning_effort'], 'high');
    });

    test('OpenAI still maps thinking off to none where none is supported',
        () async {
      for (final String model in const ['gpt-6-luna', 'gpt-5.5']) {
        final Map<String, dynamic> body = await OpenAIAdapter().convertRequest(
          _request(),
          _meta(model, {'enable_thinking': false}),
        );
        expect(body['reasoning_effort'], 'none', reason: model);
        expect(body.containsKey('enable_thinking'), isFalse, reason: model);
      }
    });

    test('MiniMax rejects disabling thinking on M2.x', () {
      expect(
        () => ReasoningCompatibility.apply(
          body: {'enable_thinking': false},
          provider: 'minimax',
          model: 'MiniMax-M2.7',
        ),
        throwsA(isA<UnsupportedRequestException>()),
      );
    });

    test('MiniMax M3.1-Flash sends only its documented effort control',
        () async {
      final Map<String, dynamic> body = await MiniMaxAdapter().convertRequest(
        _request(),
        _meta('MiniMax-M3.1-Flash', {'reasoning_effort': 'high'}),
      );

      expect(body['reasoning_effort'], 'high');
      expect(body.containsKey('thinking'), isFalse);
    });

    test('MiMo uses its documented api-key header and raw key format', () {
      final MimoAdapter adapter = MimoAdapter();
      expect(adapter.apiKeyHeaderName, 'api-key');
      expect(adapter.formatOriginalApiKey('Bearer sk-test'), 'sk-test');
    });
  });

  group('OpenAI request schema', () {
    test('fractional penalties survive decoding and serialization', () {
      final ChatCompletionRequest request = ChatCompletionRequest.fromJson({
        'model': 'gpt-4o-mini',
        'messages': [
          {'role': 'user', 'content': 'hello'},
        ],
        'frequency_penalty': 0.25,
        'presence_penalty': -0.5,
      });

      expect(request.toJson()['frequency_penalty'], 0.25);
      expect(request.toJson()['presence_penalty'], -0.5);
    });

    test('gateway returns a standard error object for invalid JSON', () async {
      final Response response =
          await LiteOneApiGatewayService().handleJsonRequest(
        payload: '{',
        requestPath: '/v1/chat/completions',
        requestHeaders: const <String, String>{},
      );

      expect(response.statusCode, 400);
      expect(response.headers['content-type'], 'application/json');
      expect(
        jsonDecode(await response.readAsString())['error']['code'],
        'invalid_json',
      );
    });

    test('gateway rejects a nonstandard chat message role', () async {
      final Response response =
          await LiteOneApiGatewayService().handleJsonRequest(
        payload: jsonEncode({
          'model': 'gpt-4o-mini',
          'messages': [
            {'role': 'bogus', 'content': 'hello'},
          ],
        }),
        requestPath: '/v1/chat/completions',
        requestHeaders: const <String, String>{},
      );

      expect(response.statusCode, 400);
      expect(
        jsonDecode(await response.readAsString())['error']['type'],
        'invalid_request_error',
      );
    });

    test('DeepSeek preserves named tool choice and null tool-call content',
        () async {
      final Map<String, dynamic> body = await DeepSeekAdapter().convertRequest(
        _request(),
        _meta('deepseek-v4-pro', {
          'frequency_penalty': 0.25,
          'max_completion_tokens': 80,
          'tool_choice': {
            'type': 'function',
            'function': {'name': 'lookup'},
          },
          'messages': [
            {
              'role': 'assistant',
              'content': null,
              'tool_calls': [
                {
                  'id': 'call_1',
                  'type': 'function',
                  'function': {'name': 'lookup', 'arguments': '{}'},
                },
              ],
            },
          ],
        }),
      );

      expect(body['frequency_penalty'], 0.25);
      expect(body['max_tokens'], 80);
      expect(body.containsKey('max_completion_tokens'), isFalse);
      expect(body['tool_choice']['function']['name'], 'lookup');
      expect(body['messages'][0]['content'], isNull);
      expect(body['messages'][0]['reasoning_content'], '');
      expect(body['reasoning_effort'], 'none');
    });
  });

  group('OpenAI adapter through the SDK client', () {
    test('thinking-off request reaches a non-reasoning model without aliases',
        () async {
      final Map<String, dynamic> received =
          await _sendThinkingThroughClient('deepseek-v4-flash',
              enableThinking: false);

      expect(received['model'], 'deepseek-v4-flash');
      expect(received.containsKey('enable_thinking'), isFalse);
      expect(received.containsKey('thinking'), isFalse);
    });

    test('thinking-off request does not fail on models that always reason',
        () async {
      for (final String model in const ['gpt-6.1-sol', 'gpt-6-astra']) {
        final Map<String, dynamic> received =
            await _sendThinkingThroughClient(model, enableThinking: false);

        expect(received['model'], model);
        expect(received.containsKey('enable_thinking'), isFalse, reason: model);
        expect(received.containsKey('thinking'), isFalse, reason: model);
        expect(received.containsKey('reasoning_effort'), isFalse,
            reason: model);
      }
    });

    test('thinking-off request becomes reasoning_effort none where supported',
        () async {
      final Map<String, dynamic> received =
          await _sendThinkingThroughClient('gpt-6-luna', enableThinking: false);

      expect(received['model'], 'gpt-6-luna');
      expect(received['reasoning_effort'], 'none');
      expect(received.containsKey('enable_thinking'), isFalse);
    });

    test('thinking-on request does not fail on models without a switch',
        () async {
      for (final String model in const [
        'deepseek-v4.1-flash',
        'qwen3.6-35b-a3b',
        'claude-haiku-5-5',
      ]) {
        final Map<String, dynamic> received =
            await _sendThinkingThroughClient(model, enableThinking: true);

        expect(received['model'], model);
        expect(received.containsKey('enable_thinking'), isFalse, reason: model);
        expect(received.containsKey('thinking'), isFalse, reason: model);
        expect(received.containsKey('reasoning_effort'), isFalse,
            reason: model);
      }
    });

    test('thinking-on request keeps the default effort on reasoning models',
        () async {
      for (final String model in const ['gpt-6-luna', 'gpt-6.1-sol']) {
        final Map<String, dynamic> received =
            await _sendThinkingThroughClient(model, enableThinking: true);

        expect(received['model'], model);
        expect(received.containsKey('enable_thinking'), isFalse, reason: model);
        expect(received.containsKey('thinking'), isFalse, reason: model);
        expect(received.containsKey('reasoning_effort'), isFalse,
            reason: model);
      }
    });
  });
}

/// Sends `enableThinking: [enableThinking]` for [model] through
/// [LiteOneApiClient]'s OpenAI adapter to a local stub upstream and returns the
/// JSON body the upstream received.
Future<Map<String, dynamic>> _sendThinkingThroughClient(
  String model, {
  required bool enableThinking,
}) async {
  final HttpServer upstream =
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => upstream.close(force: true));
  final List<Map<String, dynamic>> received = <Map<String, dynamic>>[];
  upstream.listen((HttpRequest request) async {
    final String payload = await utf8.decoder.bind(request).join();
    received.add(jsonDecode(payload) as Map<String, dynamic>);
    request.response
      ..statusCode = 200
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'id': 'chatcmpl-thinking-control',
        'created': 1710000000,
        'choices': [
          {
            'index': 0,
            'finish_reason': 'stop',
            'message': {'role': 'assistant', 'content': 'ok'},
          },
        ],
        'usage': {
          'prompt_tokens': 1,
          'completion_tokens': 1,
          'total_tokens': 2,
        },
      }));
    await request.response.close();
  });

  final LiteOneApiClient client = LiteOneApiClient(
    config: LiteOneApiClientConfig(
      apiKey: 'sk-test',
      baseUrl: 'http://127.0.0.1:${upstream.port}/v1',
      adapter: 'openai',
    ),
  );

  final OpenAIChatCompletionModel result = await client.chat.create(
    model: model,
    messages: [
      OpenAIChatCompletionChoiceMessageModel(
        role: OpenAIChatMessageRole.user,
        content: [
          OpenAIChatCompletionChoiceMessageContentItemModel.text('hello'),
        ],
      ),
    ],
    enableThinking: enableThinking,
  );

  expect(result.choices.first.message.content!.first.text, 'ok');
  expect(received, hasLength(1));
  return received.single;
}

Request _request() =>
    Request('POST', Uri.parse('http://localhost/v1/chat/completions'));

Meta _meta(String model, Map<String, dynamic> extra) => initRelayMode(
      Meta(
        model: model,
        isStream: false,
        requestBody: jsonEncode({
          'model': model,
          'messages': [
            {'role': 'user', 'content': 'hello'},
          ],
          ...extra,
        }),
      ),
      'v1/chat/completions',
    );
