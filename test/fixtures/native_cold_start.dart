import 'dart:convert';
import 'dart:io';

import 'package:lite_oneapi/lite_oneapi_anthropic.dart';
import 'package:lite_oneapi/lite_oneapi_client.dart';
import 'package:logging/logging.dart';

import 'native_upstream.dart';

Future<void> main() async {
  final root = Logger.root;
  root.level = Level.FINEST;
  final records = <String>[];
  final listener = root.onRecord.listen(
    (record) => records.add(record.message),
  );
  Logger('host-test').fine('before');
  final protocols = LiteOneApiRegistry.listProtocols();
  final providers = [
    for (final protocol in protocols)
      LiteOneApiRegistry.listProviders(protocol: protocol).length,
  ];
  final requests = <String>[];
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    final protocol = protocols.singleWhere((p) => p.path == request.uri.path);
    requests.add(request.uri.path);
    final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
    await writeNativeReply(
      request.response,
      protocol,
      stream: body['stream'] == true,
    );
  });

  final client = LiteOneApiClient.native(
    config: LiteOneApiClientConfig(
      baseUrl: 'http://127.0.0.1:${server.port}',
      apiKey: 'dummy-cold-start',
    ),
    timeout: const Duration(seconds: 5),
  );
  final message = MessageCreateRequest(
    model: nativeModel,
    maxTokens: 32,
    messages: [InputMessage.user('Hello')],
  );
  try {
    final chat = await client.chat.create(
      model: nativeModel,
      messages: nativeChatMessages,
    );
    final chatStream = await client.chat
        .createStream(model: nativeModel, messages: nativeChatMessages)
        .toList();
    final response = await client.responses.create(
      model: nativeModel,
      input: 'Hello',
    );
    final responseStream = await client.responses
        .createStream(model: nativeModel, input: 'Hello')
        .toList();
    final anthropic = await client.messages.create(message);
    final anthropicStream = await client.messages
        .createStream(message)
        .toList();
    Logger('host-test').fine('after');
    print(
      jsonEncode({
        'json': [
          chat.choices.single.message.content?.single.text,
          response.outputText,
          anthropic.text,
        ],
        'streams': [
          chatStream.single.choices.single.delta.content?.single?.text,
          responseStream.first['delta'],
          ((anthropicStream.first as ContentBlockDeltaEvent).delta as TextDelta)
              .text,
        ],
        'requests': requests,
        'providers': providers,
        'rootLevel': root.level.name,
        'records': records,
        'cwdFiles': Directory.current
            .listSync()
            .map((entry) => entry.path)
            .toList(),
      }),
    );
  } finally {
    client.close();
    await server.close(force: true);
    await listener.cancel();
  }
}
