import 'package:dart_openai_sdk/dart_openai_sdk.dart'
    show RequestFailedException;

enum LiteOneApiErrorKind {
  configuration,
  unsupportedProtocol,
  unsupportedProvider,
  authentication,
  invalidRequest,
  rateLimited,
  upstream,
  network,
  invalidResponse,
  timeout,
  cancelled,
  closed,
}

/// A Native request failure that can also be caught as a [RequestFailedException].
class LiteOneApiException extends RequestFailedException {
  final LiteOneApiErrorKind kind;

  /// The upstream HTTP status, when a response was received.
  final int? httpStatusCode;

  LiteOneApiException(this.kind, String message, {this.httpStatusCode})
    : super(message, httpStatusCode ?? 0);

  @override
  String toString() =>
      'LiteOneApiException(${kind.name}, status: $httpStatusCode): $message';
}
