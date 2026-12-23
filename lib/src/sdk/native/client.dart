import '../chat/chat.dart';
import '../config/client_config.dart';
import '../registry.dart';
import '../streaming/sse_event.dart';
import 'cancel_token.dart';
import 'diagnostics.dart';
import 'gateway.dart';
import 'messages.dart';
import 'responses.dart';

/// Direct, in-process generation for independently configured upstreams.
class LiteOneApiNativeClient {
  final NativeGatewayService _gateway;

  LiteOneApiNativeClient({
    required LiteOneApiClientConfig config,
    Duration? timeout,
    LiteOneApiLogHandler? onLog,
  }) : this._(NativeGatewayService(config, timeout: timeout, onLog: onLog));

  LiteOneApiNativeClient._(this._gateway);

  LiteOneApiClientConfig get config => _gateway.config;
  late final chat = LiteOneApiNativeChat(_gateway);
  late final responses = LiteOneApiNativeResponses(_gateway);
  late final messages = LiteOneApiNativeMessages(_gateway);

  /// Returns a view sharing the client's request and close lifecycle.
  /// Use a separate token for each independently cancellable generation.
  LiteOneApiNativeClient withRequestOptions({
    LiteOneApiCancelToken? cancelToken,
    Duration? timeout,
  }) => LiteOneApiNativeClient._(
    _gateway.withRequestOptions(cancelToken: cancelToken, timeout: timeout),
  );

  /// Aborts all current requests and prevents new requests from starting.
  void close() => _gateway.close();
}

class LiteOneApiNativeChat extends LiteOneApiChat {
  final NativeGatewayService _gateway;

  LiteOneApiNativeChat(this._gateway)
    : super(config: _gateway.config, gatewayService: _gateway);

  Future<Map<String, dynamic>> createRaw(Map<String, dynamic> request) =>
      _gateway.readJson(
        LiteOneApiProtocol.chatCompletions,
        () => request,
        (json) => json,
      );

  Stream<LiteOneApiSseEvent> createRawStream(Map<String, dynamic> request) =>
      _gateway.readEvents(
        LiteOneApiProtocol.chatCompletions,
        () => request,
        (event, _) => event,
      );
}
