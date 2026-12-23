/// High-level Dart clients for Chat Completions, Responses, and Messages.
///
/// Use [LiteOneApiClient] to call provider APIs without hosting the HTTP
/// gateway. Server and routing internals remain available from
/// `lite_oneapi.dart` for applications that host the gateway themselves.
library;

export 'package:dart_openai_sdk/dart_openai_sdk.dart' hide OpenAIClient;

export 'src/sdk/lite_oneapi_client.dart';
export 'src/sdk/config/client_config.dart';
export 'src/sdk/chat/chat.dart';
export 'src/sdk/responses/lite_oneapi_responses.dart';
export 'src/sdk/messages/lite_oneapi_messages.dart';
export 'src/sdk/streaming/sse_event.dart';
export 'src/sdk/mapper/encrypted_content.dart';
export 'src/sdk/native/cancel_token.dart' show LiteOneApiCancelToken;
export 'src/sdk/native/client.dart';
export 'src/sdk/native/diagnostics.dart' show LiteOneApiLogHandler;
export 'src/sdk/native/exception.dart';
export 'src/sdk/native/messages.dart';
export 'src/sdk/native/responses.dart';
export 'src/sdk/registry.dart'
    show LiteOneApiProtocol, LiteOneApiProvider, LiteOneApiRegistry;
