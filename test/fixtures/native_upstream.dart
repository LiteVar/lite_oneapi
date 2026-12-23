import 'dart:convert';
import 'dart:io';

import 'package:lite_oneapi/lite_oneapi_client.dart';

const nativeModel = 'shared-model';
const nativeText = '你好，Dart';
final nativeChatMessages = [
  OpenAIChatCompletionChoiceMessageModel(
    role: OpenAIChatMessageRole.user,
    content: [OpenAIChatCompletionChoiceMessageContentItemModel.text('Hello')],
  ),
];

Map<String, dynamic> nativeRequest(LiteOneApiProtocol protocol) => {
  'model': nativeModel,
  if (protocol == LiteOneApiProtocol.responses)
    'input': 'Hello'
  else
    'messages': [
      {'role': 'user', 'content': 'Hello'},
    ],
  if (protocol == LiteOneApiProtocol.messages) 'max_tokens': 32,
};

Map<String, dynamic> nativeReply(
  LiteOneApiProtocol protocol, {
  String text = nativeText,
}) => switch (protocol) {
  LiteOneApiProtocol.chatCompletions => {
    'id': 'chat-1',
    'object': 'chat.completion',
    'created': 1,
    'model': nativeModel,
    'choices': [
      {
        'index': 0,
        'message': {'role': 'assistant', 'content': text},
        'finish_reason': 'stop',
      },
    ],
    'extension': 'kept',
  },
  LiteOneApiProtocol.responses => {
    'id': 'resp-1',
    'object': 'response',
    'created_at': 1,
    'model': nativeModel,
    'status': 'completed',
    'output': [
      {
        'id': 'msg-1',
        'type': 'message',
        'role': 'assistant',
        'status': 'completed',
        'content': [
          {'type': 'output_text', 'text': text, 'annotations': []},
        ],
      },
    ],
    'extension': 'kept',
  },
  LiteOneApiProtocol.messages => {
    'id': 'msg-1',
    'type': 'message',
    'role': 'assistant',
    'model': nativeModel,
    'content': [
      {'type': 'text', 'text': text},
    ],
    'stop_reason': 'end_turn',
    'stop_sequence': null,
    'usage': {'input_tokens': 4, 'output_tokens': 3},
    'extension': 'kept',
  },
};

String nativeFirstEvent(LiteOneApiProtocol protocol) {
  final (type, data) = switch (protocol) {
    LiteOneApiProtocol.chatCompletions => (
      'custom_chat_event',
      {
        'id': 'chat-1',
        'object': 'chat.completion.chunk',
        'created': 1,
        'model': nativeModel,
        'choices': [
          {
            'index': 0,
            'delta': {'content': nativeText},
            'finish_reason': null,
          },
        ],
      },
    ),
    LiteOneApiProtocol.responses => (
      'response.output_text.delta',
      {'type': 'response.output_text.delta', 'delta': nativeText},
    ),
    LiteOneApiProtocol.messages => (
      'content_block_delta',
      {
        'type': 'content_block_delta',
        'index': 0,
        'delta': {'type': 'text_delta', 'text': nativeText},
      },
    ),
  };
  return 'id: event-1\r\nevent: $type\r\ndata: ${jsonEncode(data)}\r\n\r\n';
}

String nativeEndEvent(LiteOneApiProtocol protocol) => switch (protocol) {
  LiteOneApiProtocol.chatCompletions => 'data: [DONE]\n\n',
  LiteOneApiProtocol.responses =>
    'event: response.completed\ndata: {"type":"response.completed"}\n\n',
  LiteOneApiProtocol.messages =>
    'event: message_stop\ndata: {"type":"message_stop"}\n\n',
};

Future<void> writeNativeReply(
  HttpResponse response,
  LiteOneApiProtocol protocol, {
  required bool stream,
}) async {
  response.headers.contentType = stream
      ? ContentType('text', 'event-stream')
      : ContentType.json;
  if (stream) {
    final bytes = utf8.encode(nativeFirstEvent(protocol));
    final split = bytes.indexOf(0xe4) + 1;
    response.add(bytes.sublist(0, split));
    await response.flush();
    response.add(bytes.sublist(split));
    response.write(nativeEndEvent(protocol));
  } else {
    response.write(jsonEncode(nativeReply(protocol)));
  }
  await response.close();
}
