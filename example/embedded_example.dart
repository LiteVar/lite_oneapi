import 'dart:async';
import 'dart:io';

import 'package:lite_oneapi/lite_oneapi_anthropic.dart' as anthropic;
import 'package:lite_oneapi/lite_oneapi_client.dart';

Future<void> main(List<String> args) async {
  if (args.contains('--list')) {
    for (final protocol in LiteOneApiRegistry.listProtocols()) {
      for (final provider in LiteOneApiRegistry.listProviders(
        protocol: protocol,
      )) {
        stdout.writeln(
          '${protocol.name}  ${provider.adapter}  ${provider.defaultEndpoint ?? ''}',
        );
      }
    }
    return;
  }

  final protocol = switch (args.firstOrNull) {
    'responses' => LiteOneApiProtocol.responses,
    'messages' => LiteOneApiProtocol.messages,
    'chat' || null => LiteOneApiProtocol.chatCompletions,
    _ => throw ArgumentError('Choose chat, responses, messages, or --list.'),
  };
  final env = Platform.environment;
  final model = env['LITE_ONEAPI_MODEL'];
  final baseUrl = env['LITE_ONEAPI_BASE_URL'];
  if (model == null || baseUrl == null) {
    throw StateError('Set LITE_ONEAPI_BASE_URL and LITE_ONEAPI_MODEL.');
  }
  final client = LiteOneApiClient.native(
    config: LiteOneApiClientConfig(
      baseUrl: baseUrl,
      apiKey: env['LITE_ONEAPI_API_KEY'],
      adapter: env['LITE_ONEAPI_ADAPTER'],
      endpoint: env['LITE_ONEAPI_ENDPOINT'],
    ),
    timeout: const Duration(minutes: 2),
  );

  final token = LiteOneApiCancelToken();
  final call = client.withRequestOptions(cancelToken: token);
  final signal = Platform.isWindows
      ? null
      : ProcessSignal.sigint.watch().listen((_) => token.cancel());
  try {
    switch (protocol) {
      case LiteOneApiProtocol.chatCompletions:
        final messages = [
          OpenAIChatCompletionChoiceMessageModel(
            role: OpenAIChatMessageRole.user,
            content: [
              OpenAIChatCompletionChoiceMessageContentItemModel.text(
                'Say hello.',
              ),
            ],
          ),
        ];
        if (args.contains('--stream')) {
          await for (final chunk in call.chat.createStream(
            model: model,
            messages: messages,
          )) {
            for (final choice in chunk.choices) {
              for (final part in choice.delta.content ?? const []) {
                stdout.write(part?.text ?? '');
              }
            }
          }
          stdout.writeln();
        } else {
          final reply = await call.chat.create(
            model: model,
            messages: messages,
          );
          stdout.writeln(reply.choices.first.message.content?.first.text);
        }

      case LiteOneApiProtocol.responses:
        if (args.contains('--stream')) {
          await for (final event in call.responses.createStream(
            model: model,
            input: 'Say hello.',
          )) {
            if (event['type'] == 'response.output_text.delta') {
              stdout.write(event['delta']);
            }
          }
          stdout.writeln();
        } else {
          final reply = await call.responses.create(
            model: model,
            input: 'Say hello.',
          );
          stdout.writeln(reply.outputText);
        }

      case LiteOneApiProtocol.messages:
        final request = anthropic.MessageCreateRequest(
          model: model,
          maxTokens: 128,
          messages: [anthropic.InputMessage.user('Say hello.')],
        );
        if (args.contains('--stream')) {
          await for (final event in call.messages.createStream(request)) {
            if (event case anthropic.ContentBlockDeltaEvent(
              delta: anthropic.TextDelta(:final text),
            )) {
              stdout.write(text);
            }
          }
          stdout.writeln();
        } else {
          final reply = await call.messages.create(request);
          stdout.writeln(reply.text);
        }
    }
  } on LiteOneApiException catch (error) {
    stderr.writeln(error);
    if (error.kind != LiteOneApiErrorKind.cancelled) exitCode = 1;
  } finally {
    client.close();
    await signal?.cancel();
  }
}
