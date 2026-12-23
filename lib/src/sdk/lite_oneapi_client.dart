import '../core/gateway_service.dart';
import 'chat/chat.dart';
import 'config/client_config.dart';
import 'messages/lite_oneapi_messages.dart';
import 'native/client.dart';
import 'native/diagnostics.dart';
import 'responses/lite_oneapi_responses.dart';

class LiteOneApiClient {
  final LiteOneApiClientConfig config;
  final LiteOneApiGatewayService gatewayService;

  late final LiteOneApiChat _chat;
  late final LiteOneApiResponses _responses;
  late final LiteOneApiMessages _messages;

  LiteOneApiClient({
    this.config = const LiteOneApiClientConfig(),
    LiteOneApiGatewayService? gatewayService,
  }) : gatewayService = gatewayService ?? LiteOneApiGatewayService() {
    _chat = LiteOneApiChat(config: config, gatewayService: this.gatewayService);
    _responses = LiteOneApiResponses(
      config: config,
      gatewayService: this.gatewayService,
    );
    _messages = LiteOneApiMessages(
      config: config,
      gatewayService: this.gatewayService,
    );
  }

  LiteOneApiChat get chat => _chat;
  LiteOneApiResponses get responses => _responses;
  LiteOneApiMessages get messages => _messages;

  /// Creates a direct client for a host-supplied upstream configuration.
  ///
  /// The Native result exposes provider SDK-style generation methods. Use
  /// the unnamed constructor for the existing Gateway-backed facade.
  static LiteOneApiNativeClient native({
    required LiteOneApiClientConfig config,
    Duration? timeout,
    LiteOneApiLogHandler? onLog,
  }) => LiteOneApiNativeClient(config: config, timeout: timeout, onLog: onLog);

  LiteOneApiClient copyWith({
    LiteOneApiClientConfig? config,
    LiteOneApiGatewayService? gatewayService,
  }) {
    return LiteOneApiClient(
      config: config ?? this.config,
      gatewayService: gatewayService ?? this.gatewayService,
    );
  }
}
