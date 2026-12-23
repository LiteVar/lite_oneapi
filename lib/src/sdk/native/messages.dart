import 'package:anthropic_sdk_dart/anthropic_sdk_dart.dart'
    show Message, MessageCreateRequest, MessageStreamEvent;

import '../registry.dart';
import '../streaming/sse_event.dart';
import 'gateway.dart';

/// Anthropic Messages generation using the Anthropic Dart SDK's models.
class LiteOneApiNativeMessages {
  final NativeGatewayService _gateway;
  LiteOneApiNativeMessages(this._gateway);

  Future<Message> create(MessageCreateRequest request) => _gateway.readJson(
    LiteOneApiProtocol.messages,
    request.toJson,
    Message.fromJson,
  );

  Stream<MessageStreamEvent> createStream(MessageCreateRequest request) =>
      _gateway.readEvents(
        LiteOneApiProtocol.messages,
        request.toJson,
        (event, _) => MessageStreamEvent.fromJson({
          if (event.eventName != null && !event.data.containsKey('type'))
            'type': event.eventName,
          ...event.data,
          if (event.eventName == 'error') '_event': 'error',
        }),
      );

  Future<Map<String, dynamic>> createRaw(Map<String, dynamic> request) =>
      _gateway.readJson(
        LiteOneApiProtocol.messages,
        () => request,
        (json) => json,
      );

  Stream<LiteOneApiSseEvent> createRawStream(Map<String, dynamic> request) =>
      _gateway.readEvents(
        LiteOneApiProtocol.messages,
        () => request,
        (event, _) => event,
      );
}
