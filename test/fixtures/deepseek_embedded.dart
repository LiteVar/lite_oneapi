import 'dart:convert';
import 'dart:io';

import 'package:lite_oneapi/src/adapters/chat_completions/deepseek/adapter.dart';
import 'package:lite_oneapi/src/api/meta.dart';
import 'package:lite_oneapi/src/define.dart';
import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';

Future<void> main(List<String> args) async {
  stdout.encoding = utf8;
  if (File('bin/config.json').existsSync()) {
    throw StateError('The embedded test requires a directory without config.');
  }

  const model = 'deepseek-v4-flash';
  const open = '<｜DSML｜tool_calls>';
  const close = '</｜DSML｜tool_calls>';
  const invoke = '<｜DSML｜invoke name="save">';
  const parameter = '<｜DSML｜parameter name="value" string="true">';
  final streaming = args[0] == 'stream';
  final (content, finish) = switch (args[1]) {
    'empty' => ('$open$close', 'stop'),
    'length' => ('$open$invoke${parameter}private-argument', 'length'),
    'complete' => (
      '$open$invoke$parameter'
          '完成</｜DSML｜parameter></｜DSML｜invoke>$close',
      'stop',
    ),
    _ => throw ArgumentError('Unknown scenario'),
  };
  final upstream = {
    'id': 'private-response-id',
    'object': streaming ? 'chat.completion.chunk' : 'chat.completion',
    'created': 1,
    'model': model,
    'choices': [
      {
        'index': 0,
        if (streaming)
          'delta': {'content': content}
        else
          'message': {'role': 'assistant', 'content': content},
        'finish_reason': finish,
      },
    ],
  };
  final request = Meta(
    model: model,
    isStream: streaming,
    requestBody: jsonEncode({
      'tools': [
        {
          'type': 'function',
          'function': {'name': 'save'},
        },
      ],
    }),
  )..mode = RelayMode.ChatCompletions;
  final diagnostics = <String>[];
  final listener = Logger.root.onRecord.listen(
    (record) => diagnostics.add(record.message),
  );
  try {
    final response = await DeepSeekAdapter().doResponse(
      Response.ok(
        streaming
            ? 'data: ${jsonEncode(upstream)}\n\ndata: [DONE]\n\n'
            : jsonEncode(upstream),
        headers: {
          'content-type': streaming ? 'text/event-stream' : 'application/json',
        },
      ),
      request,
    );
    final body = await response.readAsString(utf8);
    stdout.writeln(
      jsonEncode({
        'status': response.statusCode,
        'body': body,
        'diagnostics': diagnostics,
      }),
    );
  } finally {
    await listener.cancel();
  }
}
