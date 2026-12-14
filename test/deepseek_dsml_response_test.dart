import 'dart:async';
import 'dart:convert';

import 'package:dart_openai_sdk/dart_openai_sdk.dart'
    show OpenAIClient, RequestFailedException;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lite_oneapi/lite_oneapi.dart';
import 'package:lite_oneapi/src/api/meta.dart';
import 'package:lite_oneapi/src/define.dart';
import 'package:lite_oneapi/src/sdk/mapper/chat_stream_response.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

const _model = 'deepseek-v4-flash';
const _tool = 'lookup_weather';
const _otherTool = 'read_clock';
const _tag = '｜DSML｜';
const _open = '<${_tag}tool_calls>';
const _close = '</${_tag}tool_calls>';
const _invoke = '<${_tag}invoke name="$_tool">';
const _endInvoke = '</${_tag}invoke>';
const _emptyCall = '$_open$_invoke$_endInvoke$_close';
const _usage = {
  'prompt_tokens': 4,
  'completion_tokens': 10,
  'total_tokens': 14,
};
const _header = {
  'id': 'chatcmpl-synthetic',
  'object': 'chat.completion.chunk',
  'created': 1710000000,
  'model': _model,
};

void main() {
  test('standard client reads each DSML invoke once, across text and byte splits', () async {
    const literal = '  新加坡 &amp; </${_tag}tool_calls>\n';
    final content =
        '开始 $_open\n$_invoke\n'
        '${_param('city', literal, string: true)}\n'
        '${_param('options', '{"count":2,"metric":true,"extras":[null,1.5]}')}'
        '$_endInvoke\n<${_tag}invoke name="$_otherTool">$_endInvoke\n$_close 完成';
    final response = await _stream([
      _chunk({'role': 'assistant', 'reasoning_content': '思考'}, index: 3),
      for (final char in content.split('')) _chunk({'content': char}, index: 3),
      _chunk({}, index: 3, finish: 'stop'),
      {..._header, 'choices': [], 'usage': _usage},
    ]);
    final wire = await response.readAsString(utf8);
    final chunks = await _standardClient(_response(wire)).toList();
    final choices = chunks.expand((chunk) => chunk.choices).toList();
    final calls = choices
        .expand((choice) => choice.delta.toolCalls ?? [])
        .toList();

    expect(choices.map((choice) => choice.index).toSet(), {3});
    expect(calls.map((call) => call.function.name), [_tool, _otherTool]);
    expect(calls.map((call) => call.id).toSet(), hasLength(2));
    expect(calls.map((call) => call.index), [0, 1]);
    expect(jsonDecode(calls.first.function.arguments), {
      'city': literal,
      'options': {
        'count': 2,
        'metric': true,
        'extras': [null, 1.5],
      },
    });
    expect(jsonDecode(calls.last.function.arguments), {});
    expect(choices.map((choice) => choice.finishReason).nonNulls, [
      'tool_calls',
    ]);
    expect(choices.map((choice) => choice.delta.reasoningContent).nonNulls, [
      '思考',
    ]);
    expect(
      choices
          .expand((choice) => choice.delta.content ?? [])
          .map((part) => part!.text)
          .join(),
      '开始  完成',
    );
    expect(chunks.last.usage!.totalTokens, 14);
    expect(wire, endsWith('data: [DONE]\n\n'));
  });

  test(
    'interleaved choices keep independent DSML parsers and tool indexes',
    () async {
      final response = await _stream([
        _chunk({'content': _open}, index: 3),
        _chunk({'content': _emptyCall}, index: 1, finish: 'stop'),
        _chunk(
          {'content': '$_invoke$_endInvoke$_close'},
          index: 3,
          finish: 'stop',
        ),
      ]);
      final choices = (await _standardClient(
        response,
      ).toList()).expand((chunk) => chunk.choices);
      final withTools = choices.where(
        (choice) => choice.delta.toolCalls != null,
      );
      expect(withTools.map((choice) => choice.index), unorderedEquals([1, 3]));
      for (final choice in withTools) {
        final call =
            choice.delta.toolCalls!.single as OpenAIStreamResponseToolCall;
        expect(call.index, 0);
        expect(call.function.name, _tool);
      }
    },
  );

  test(
    'native tool deltas reach standard client once with original arguments',
    () async {
      final first = _chunk({
        'tool_calls': [_native(arguments: '{"city"')],
      });
      final second = _chunk({
        'tool_calls': [
          {
            'index': 0,
            'id': '',
            'function': {'name': '', 'arguments': ':"Hong Kong"}'},
          },
        ],
      });
      final response = await _stream([
        first,
        second,
        _chunk({}, finish: 'tool_calls'),
      ]);
      final chunks = await _standardClient(response).toList();
      final choices = chunks.expand((chunk) => chunk.choices);
      final calls = choices
          .expand((choice) => choice.delta.toolCalls ?? [])
          .toList();
      expect(calls.map((call) => call.id).nonNulls, ['call_native']);
      expect(calls.map((call) => call.function.name).nonNulls, [_tool]);
      expect(jsonDecode(calls.map((call) => call.function.arguments).join()), {
        'city': 'Hong Kong',
      });
      expect(choices.map((choice) => choice.finishReason).nonNulls, [
        'tool_calls',
      ]);
    },
  );

  for (final (label, content, reason) in [
    ('empty wrapper', '$_open\n$_close', 'empty_block'),
    ('truncated invoke', '$_open$_invoke', 'truncated'),
    ('truncated marker', '<｜DSM', 'truncated'),
    ('missing wrapper', '$_invoke$_endInvoke', 'unexpected_tag'),
    ('bare DSML marker', '${_tag}tool_calls>$_invoke', 'unexpected_tag'),
    (
      'invalid JSON',
      '$_open$_invoke${_param('x', 'synthetic-private-value')}$_endInvoke$_close',
      'invalid_parameter',
    ),
    (
      'duplicate parameter',
      '$_open$_invoke${_param('x', '1')}${_param('x', '2')}$_endInvoke$_close',
      'invalid_parameter',
    ),
    (
      'unknown tool',
      '$_open<${_tag}invoke name="undeclared">$_endInvoke$_close',
      'unknown_tool',
    ),
    (
      'a valid block followed by a truncation',
      '$_emptyCall$_open$_invoke',
      'truncated',
    ),
  ]) {
    test('$label emits a redacted error and zero SDK tool calls', () async {
      final response = await _stream([
        _chunk({'content': 'Visible before tools. '}),
        _chunk({'content': content}),
        _chunk({}, finish: 'stop'),
        {..._header, 'choices': [], 'usage': _usage},
      ]);
      await _expectStreamError(response, reason);
    });
  }

  for (final nativeFirst in [true, false]) {
    test(
      'mixed response in either order with nativeFirst=$nativeFirst dispatches zero calls',
      () async {
        final native = _chunk({
          'tool_calls': [_native()],
        });
        final dsml = _chunk({'content': _emptyCall});
        final response = await _stream([
          if (nativeFirst) native,
          dsml,
          if (!nativeFirst) native,
          _chunk({}, finish: 'stop'),
          {..._header, 'choices': [], 'usage': _usage},
        ]);
        await _expectStreamError(response, 'mixed_tool_calls');
      },
    );
  }

  test('length reaches the SDK before the terminal error', () async {
    final response = await _stream([
      _chunk({'content': '$_open$_invoke'}),
      _chunk({}, finish: 'length'),
      {..._header, 'choices': [], 'usage': _usage},
    ]);
    await _expectStreamError(response, 'truncated', finish: 'length');
  });

  test(
    'complete block without a finish reason cannot be dispatched at EOF',
    () async {
      final response = await _stream([
        _chunk({'content': _emptyCall}),
        {..._header, 'choices': [], 'usage': _usage},
      ], done: false);
      await _expectStreamError(response, 'truncated', done: false);
    },
  );

  test(
    'buffers are bounded while preserving length and usage on overflow',
    () async {
      final response = await _stream([
        _chunk({
          'content': '$_open$_invoke<${_tag}parameter name="x" string="true">',
        }),
        for (var i = 0; i < 17; i++) _chunk({'content': 'x' * 65536}),
        _chunk({}, finish: 'length'),
        {..._header, 'choices': [], 'usage': _usage},
      ], transportFrameSize: 4096);
      await _expectStreamError(response, 'buffer_limit', finish: 'length');
    },
  );

  test(
    'flushes ordinary text during streaming, including disambiguated prefixes',
    () async {
      final upstream = StreamController<List<int>>();
      final response = await _adapt(Response.ok(upstream.stream));
      final output = StreamIterator(response.read());
      addTearDown(() async {
        await output.cancel();
        await upstream.close();
      });
      upstream.add(utf8.encode(_sse(_chunk({'content': 'Visible <'}))));
      expect(
        await output.moveNext().timeout(const Duration(seconds: 2)),
        isTrue,
      );
      final wire = StringBuffer(utf8.decode(output.current));
      expect(wire.toString(), contains('Visible '));

      upstream.add(utf8.encode(_sse(_chunk({'content': 'b>text</'}))));
      upstream.add(utf8.encode(_sse(_chunk({}, finish: 'stop'))));
      upstream.add(utf8.encode('data: [DONE]\n\n'));
      unawaited(upstream.close());
      while (await output.moveNext()) {
        wire.write(utf8.decode(output.current));
      }
      final choices = (await _standardClient(
        _response(wire.toString()),
      ).toList()).expand((chunk) => chunk.choices);
      expect(
        choices
            .expand((choice) => choice.delta.content ?? [])
            .map((part) => part!.text)
            .join(),
        'Visible <b>text</',
      );
      expect(choices.map((choice) => choice.finishReason).nonNulls, ['stop']);
    },
  );

  for (final (adapter, tools) in [
    ('openai', true),
    ('qwen', true),
    ('deepseek', false),
  ]) {
    test(
      '$adapter preserves response content with function definitions=$tools',
      () async {
        final response = await _stream(
          [
            _chunk({'content': _emptyCall}),
            _chunk({}, finish: 'stop'),
          ],
          adapter: adapter,
          tools: tools,
        );
        final chunks = await _standardClient(response).toList();
        expect(
          chunks.first.choices.single.delta.content!.single!.text,
          _emptyCall,
        );
      },
    );
  }

  test(
    'SDK facade observes a stream error after already delivered assistant text',
    () async {
      final client = LiteOneApiClient(
        config: const LiteOneApiClientConfig(
          adapter: 'deepseek',
          baseUrl: 'https://example.test/v1',
        ),
      );
      final observed = <OpenAIStreamChatCompletionModel>[];
      await http.runWithClient(
        () => expectLater(
          client.chat
              .createStream(
                model: _model,
                messages: _messages,
                extraBody: {'tools': _tools},
              )
              .map((chunk) {
                observed.add(chunk);
                return chunk;
              })
              .drain<void>(),
          throwsA(
            isA<RequestFailedException>().having(
              (error) => error.message,
              'message',
              'deepseek_dsml_format_error: empty_block',
            ),
          ),
        ),
        () => MockClient.streaming(
          (_, _) async => http.StreamedResponse(
            Stream.value(
              utf8.encode(
                '${_sse(_chunk({'content': 'Visible'}))}'
                '${_sse(_chunk({'content': '$_open$_close'}, finish: 'stop'))}'
                'data: [DONE]\n\n',
              ),
            ),
            200,
            headers: {'content-type': 'text/event-stream'},
          ),
        ),
      );
      expect(
        observed.single.choices.single.delta.content!.single!.text,
        'Visible',
      );
      expect(observed.single.choices.single.delta.toolCalls, isNull);
    },
  );

  group('non-streaming', () {
    test('standard client reads converted calls and preserves content and reasoning', () async {
      final content =
          '<${_tag}function_calls>$_invoke${_param('city', '新加坡', string: true)}'
          '$_endInvoke</${_tag}function_calls>';
      final response = await _json({
        'content': '正文$content',
        'reasoning_content': '思考',
      });
      final result = await _client.chat.create(
        model: _model,
        messages: _messages,
        client: MockClient(
          (_) async => http.Response.bytes(
            await response.read().expand((chunk) => chunk).toList(),
            response.statusCode,
            headers: response.headers,
          ),
        ),
      );
      final choice = result.choices.single;
      final call = choice.message.toolCalls!.single;
      expect(choice.index, 2);
      expect(choice.finishReason, 'tool_calls');
      expect(choice.message.content!.single.text, '正文');
      expect(choice.message.reasoningContent, '思考');
      expect(call.function.name, _tool);
      expect(jsonDecode(call.function.arguments), {'city': '新加坡'});
      expect(result.usage.totalTokens, 14);
    });

    test('preserves a native call and its finish reason', () async {
      final call = _native()..remove('index');
      final response = await _json({
        'content': null,
        'tool_calls': [call],
      }, finish: 'tool_calls');
      final body = jsonDecode(await response.readAsString(utf8));
      expect(response.statusCode, 200);
      expect(body['choices'].single['message']['tool_calls'], [call]);
      expect(body['choices'].single['finish_reason'], 'tool_calls');
    });

    for (final (message, finish, reason) in [
      ({'content': '$_open$_close'}, 'stop', 'empty_block'),
      ({'content': '$_open$_invoke'}, 'length', 'truncated'),
      (
        {
          'content': _emptyCall,
          'tool_calls': [_native()],
        },
        'stop',
        'mixed_tool_calls',
      ),
    ]) {
      test(
        'returns a format error for $reason without executable fields',
        () async {
          final response = await _json(message, finish: finish);
          final body = jsonDecode(await response.readAsString(utf8));
          expect(response.statusCode, 502);
          expect(body['error']['code'], 'deepseek_dsml_format_error');
          expect(body['error']['message'], endsWith(reason));
          expect(body['choices'].single['finish_reason'], finish);
          expect(body['choices'].single['message']['tool_calls'], isNull);
          expect(body['usage'], _usage);
        },
      );
    }
  });
}

const _tools = [
  {
    'type': 'function',
    'function': {'name': _tool},
  },
  {
    'type': 'function',
    'function': {'name': _otherTool},
  },
];

final _messages = [
  OpenAIChatCompletionChoiceMessageModel(
    role: OpenAIChatMessageRole.user,
    content: [
      OpenAIChatCompletionChoiceMessageContentItemModel.text('Weather?'),
    ],
  ),
];

final _client = OpenAIClient(
  apiKey: 'synthetic',
  baseUrl: 'https://gateway.example/v1',
  showLogs: false,
);

Stream<OpenAIStreamChatCompletionModel> _standardClient(Response response) =>
    _client.chat.createStream(
      model: _model,
      messages: _messages,
      client: MockClient.streaming(
        (_, _) async => http.StreamedResponse(
          response.read(),
          response.statusCode,
          headers: response.headers,
        ),
      ),
    );

String _param(String name, String value, {bool string = false}) =>
    '<${_tag}parameter name="$name" string="$string">$value</${_tag}parameter>';

Map<String, dynamic> _native({String arguments = '{}'}) => {
  'index': 0,
  'id': 'call_native',
  'type': 'function',
  'function': {'name': _tool, 'arguments': arguments},
};

Map<String, dynamic> _chunk(
  Map<String, dynamic> delta, {
  int index = 0,
  String? finish,
}) => {
  ..._header,
  'choices': [
    {'index': index, 'delta': delta, 'finish_reason': finish},
  ],
};

String _sse(Map<String, dynamic> chunk) => 'data: ${jsonEncode(chunk)}\r\n\r\n';

Response _response(String wire) =>
    Response.ok(wire, headers: {'content-type': 'text/event-stream'});

Future<Response> _stream(
  List<Map<String, dynamic>> chunks, {
  bool done = true,
  String adapter = 'deepseek',
  bool tools = true,
  int transportFrameSize = 7,
}) {
  final bytes = utf8.encode(
    '${chunks.map(_sse).join()}${done ? 'data: [DONE]\r\n\r\n' : ''}',
  );
  return _adapt(
    Response.ok(
      Stream.fromIterable([
        for (var i = 0; i < bytes.length; i += transportFrameSize)
          bytes.sublist(i, (i + transportFrameSize).clamp(0, bytes.length)),
      ]),
    ),
    adapter: adapter,
    tools: tools,
  );
}

Future<Response> _json(
  Map<String, dynamic> message, {
  String finish = 'stop',
}) => _adapt(
  Response.ok(
    jsonEncode({
      ..._header,
      'object': 'chat.completion',
      'choices': [
        {
          'index': 2,
          'finish_reason': finish,
          'message': {'role': 'assistant', ...message},
        },
      ],
      'usage': _usage,
    }),
    headers: {'content-type': 'application/json'},
  ),
  stream: false,
);

Future<Response> _adapt(
  Response response, {
  String adapter = 'deepseek',
  bool stream = true,
  bool tools = true,
}) => channelAdapterMapper[adapter]!.doResponse(
  response,
  Meta(
    model: _model,
    isStream: stream,
    requestBody: jsonEncode({if (tools) 'tools': _tools}),
  )..mode = RelayMode.ChatCompletions,
);

Future<void> _expectStreamError(
  Response response,
  String reason, {
  String? finish,
  bool done = true,
}) async {
  final wire = await response.readAsString(utf8);
  expect(wire, isNot(contains(_tag)));
  expect(wire, isNot(contains('synthetic-private-value')));
  expect(wire, isNot(contains('"tool_calls"')));
  expect(wire, contains('"code":"deepseek_dsml_format_error"'));
  if (done) expect(wire, endsWith('data: [DONE]\n\n'));

  final choices = <OpenAIStreamChatCompletionChoiceModel>[];
  final usage = <int>[];
  final bytes = Stream.value(utf8.encode(wire));
  await expectLater(
    LiteOneApiChatStreamResponseMapper.fromSseByteStream(bytes).map((chunk) {
      choices.addAll(chunk.choices);
      if (chunk.usage != null) usage.add(chunk.usage!.totalTokens);
    }).drain<void>(),
    throwsA(
      isA<RequestFailedException>().having(
        (error) => error.message,
        'message',
        'deepseek_dsml_format_error: $reason',
      ),
    ),
  );
  expect(choices.expand((choice) => choice.delta.toolCalls ?? []), isEmpty);
  expect(choices.map((choice) => choice.finishReason).nonNulls, [?finish]);
  expect(usage, [14]);

  final standardChunks = await _standardClient(_response(wire)).toList();
  expect(
    standardChunks
        .expand((chunk) => chunk.choices)
        .expand((choice) => choice.delta.toolCalls ?? []),
    isEmpty,
  );
}
