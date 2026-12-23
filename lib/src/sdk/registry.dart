import 'package:shelf/shelf.dart';

import '../adapters/adapter.dart';
import '../adapters/chat_completions/openai/adapter.dart';
import '../adapters/messages/anthropic/adapter.dart';
import '../adapters/responses/openai/adapter.dart';
import '../adapters/text_registry.dart';
import '../api/meta.dart';
import '../define.dart';

enum LiteOneApiProtocol {
  chatCompletions('/v1/chat/completions', RelayMode.ChatCompletions),
  responses('/v1/responses', RelayMode.Responses),
  messages('/v1/messages', RelayMode.Messages);

  const LiteOneApiProtocol(this.path, this._mode);
  final String path;
  final RelayMode _mode;
}

class LiteOneApiProvider {
  final String adapter;
  final String name;
  final LiteOneApiProtocol protocol;
  final String? defaultBaseUrl;

  /// The default request path relative to the provider's origin.
  final String? defaultEndpoint;

  const LiteOneApiProvider({
    required this.adapter,
    required this.name,
    required this.protocol,
    this.defaultBaseUrl,
    this.defaultEndpoint,
  });
}

abstract final class LiteOneApiRegistry {
  static List<LiteOneApiProtocol> listProtocols() => LiteOneApiProtocol.values;

  static List<LiteOneApiProvider> listProviders({
    required LiteOneApiProtocol protocol,
  }) {
    return List.unmodifiable([
      _compatibleProvider(protocol),
      for (final id in textAdapters(protocol._mode).keys)
        if (id != protocol.compatibleAdapter) _provider(protocol, id),
    ]);
  }

  static bool supportsProvider({
    required LiteOneApiProtocol protocol,
    required String adapter,
  }) {
    final id = adapter.trim().toLowerCase();
    return id == protocol.compatibleAdapter ||
        textAdapters(protocol._mode).containsKey(id);
  }

  static LiteOneApiProvider _provider(LiteOneApiProtocol protocol, String id) {
    final registration = builtInTextAdapter(protocol._mode, id);
    final base = registration?.defaultBaseUrl;
    return LiteOneApiProvider(
      adapter: id,
      name: registration?.name ?? id,
      protocol: protocol,
      defaultBaseUrl: base,
      defaultEndpoint: registration == null
          ? null
          : protocol.nativeRoute(registration.createAdapter(), base!).path,
    );
  }

  static LiteOneApiProvider _compatibleProvider(LiteOneApiProtocol protocol) {
    return LiteOneApiProvider(
      adapter: protocol.compatibleAdapter,
      name: protocol == LiteOneApiProtocol.messages
          ? 'Anthropic-compatible'
          : 'OpenAI-compatible',
      protocol: protocol,
      defaultEndpoint: protocol.path,
    );
  }
}

extension ProtocolAdapters on LiteOneApiProtocol {
  RelayMode get mode => _mode;

  String get compatibleAdapter => this == LiteOneApiProtocol.messages
      ? 'anthropic_compatible'
      : 'openai_compatible';

  LLMAdapter createCompatibleAdapter() => switch (this) {
    LiteOneApiProtocol.chatCompletions => OpenAIAdapter(),
    LiteOneApiProtocol.responses => OpenAIResponsesAdapter(),
    LiteOneApiProtocol.messages => AnthropicMessagesAdapter(),
  };

  Uri nativeRoute(LLMAdapter adapter, String baseUrl) {
    final request = Request('POST', Uri.parse('http://localhost$path'));
    final meta = Meta(model: '', isStream: false, requestBody: '{}')
      ..baseUrl = baseUrl
      ..mode = mode;
    return Uri.parse(adapter.getRequestURL(request, meta));
  }
}
