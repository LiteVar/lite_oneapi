import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lite_oneapi/lite_oneapi.dart';
import 'package:shelf/shelf.dart' show Response;
import 'package:test/test.dart';

const _standardUrl = 'https://gateway.example/v1/chat/completions';
const _userMessage = {'role': 'user', 'content': 'What is the weather?'};
const _weatherFunction = {
  'name': 'lookup_weather',
  'parameters': {'type': 'object', 'properties': <String, dynamic>{}},
};

void main() {
  group('DeepSeek chat completions routing', () {
    test('initial tool request uses the standard URL', () async {
      final (:response, :requests) = await _sendChat();

      expect(response.statusCode, 200);
      expect(requests.single.url.toString(), _standardUrl);
    });

    for (final (label, reasoningContent) in const [
      ('non-empty', 'Look up the weather.\n'),
      ('empty', ''),
    ]) {
      test('tool continuation with $label reasoning_content', () async {
        final messages = [
          _userMessage,
          {
            'role': 'assistant',
            'content': null,
            'reasoning_content': reasoningContent,
            'tool_calls': [
              {
                'id': 'call_1',
                'type': 'function',
                'function': {'name': 'lookup_weather', 'arguments': '{}'},
              },
            ],
          },
          {'role': 'tool', 'tool_call_id': 'call_1', 'content': 'Sunny'},
        ];

        final (:response, :requests) = await _sendChat({'messages': messages});
        expect(response.statusCode, 200);
        final request = requests.single;
        final body = jsonDecode(request.body) as Map<String, dynamic>;

        expect(request.url.toString(), _standardUrl);
        expect(body['messages'], messages);
      });
    }

    for (final (label, overrides, option) in const [
      (
        'assistant prefix completion',
        {
          'messages': [
            _userMessage,
            {'role': 'assistant', 'content': 'The weather is', 'prefix': true},
          ],
        },
        'prefix: true',
      ),
      (
        'strict tool',
        {
          'tools': [
            {
              'type': 'function',
              'function': {..._weatherFunction, 'strict': true},
            },
          ],
        },
        'strict: true',
      ),
      (
        'strict legacy function',
        {
          'tools': null,
          'functions': [
            {..._weatherFunction, 'strict': true},
          ],
        },
        'strict: true',
      ),
      (
        'Beta base URL',
        {'base_url': 'https://gateway.example/v1/beta/'},
        '/beta',
      ),
      (
        'Beta endpoint override',
        {'endpoint': '/beta/chat/completions'},
        '/beta',
      ),
    ]) {
      test('$label is rejected before sending upstream', () async {
        final (:response, :requests) = await _sendChat(overrides);

        expect(response.statusCode, 400);
        expect(requests, isEmpty);
        final error = jsonDecode(await response.readAsString())['error'];
        expect(error['code'], 'invalid_request');
        expect(error['message'], contains(option));
      });
    }
  });
}

Future<({Response response, List<http.Request> requests})> _sendChat([
  Map<String, dynamic> overrides = const {},
]) async {
  final requests = <http.Request>[];
  final response = await http.runWithClient(
    () => LiteOneApiGatewayService().handleJsonRequest(
      payload: jsonEncode({
        'model': 'deepseek-v4-flash',
        'adapter': 'deepseek',
        'base_url': 'https://gateway.example/v1',
        'thinking': {'type': 'enabled'},
        'messages': [_userMessage],
        'tools': [
          {'type': 'function', 'function': _weatherFunction},
        ],
        ...overrides,
      }),
      requestPath: '/v1/chat/completions',
      requestHeaders: {'Content-Type': 'application/json'},
    ),
    () => MockClient((request) async {
      requests.add(request);
      return http.Response('{}', 200);
    }),
  );

  return (response: response, requests: requests);
}
