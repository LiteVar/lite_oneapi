import '../adapters/chat_completions/request.dart';
import '../adapters/exception.dart';
import '../adapters/messages/request.dart';
import '../adapters/responses/request.dart';
import '../define.dart';

String readTextModel(Map<String, dynamic> data) {
  final model = data['model'];
  if (model == null) {
    throw UnsupportedRequestException('`model` is required.');
  }
  if (model is! String || model.isEmpty) {
    throw UnsupportedRequestException('`model` must be a non-empty string.');
  }
  return model;
}

Map<String, dynamic> normalizeTextRequest(
  RelayMode mode,
  Map<String, dynamic> data,
) {
  final normalized = switch (mode) {
    RelayMode.ChatCompletions => ChatCompletionsRequest.fromJson(data).toJson(),
    RelayMode.Responses => ResponsesRequest.fromJson(data).toJson(),
    RelayMode.Messages => MessagesRequest.fromJson(data).toJson(),
    _ => Map<String, dynamic>.of(data),
  };
  return normalized..removeWhere(
    (key, _) => const {
      'base_url',
      'baseUrl',
      'adapter',
      'channel',
      'endpoint',
      'url_path',
      'urlPath',
    }.contains(key),
  );
}
