import '../define.dart';
import 'adapter.dart';
import 'chat_completions/anthropic/adapter.dart';
import 'chat_completions/deepseek/adapter.dart';
import 'chat_completions/doubao/adapter.dart';
import 'chat_completions/glm/adapter.dart';
import 'chat_completions/hunyuan/adapter.dart';
import 'chat_completions/kimi/adapter.dart';
import 'chat_completions/mimo/adapter.dart';
import 'chat_completions/minimax/adapter.dart';
import 'chat_completions/openai/adapter.dart';
import 'chat_completions/qwen/adapter.dart';
import 'messages/anthropic/adapter.dart';
import 'messages/deepseek/adapter.dart';
import 'messages/doubao/adapter.dart';
import 'messages/glm/adapter.dart';
import 'messages/hunyuan/adapter.dart';
import 'messages/kimi/adapter.dart';
import 'messages/minimax/adapter.dart';
import 'messages/qwen/adapter.dart';
import 'responses/deepseek/adapter.dart';
import 'responses/doubao/adapter.dart';
import 'responses/hunyuan/adapter.dart';
import 'responses/kimi/adapter.dart';
import 'responses/openai/adapter.dart';
import 'responses/qwen/adapter.dart';

class TextAdapterRegistration {
  final String name;
  final String defaultBaseUrl;
  final LLMAdapter Function() createAdapter;
  late final LLMAdapter gatewayAdapter = createAdapter();

  TextAdapterRegistration(this.name, this.defaultBaseUrl, this.createAdapter);
}

const _anthropic = 'https://api.anthropic.com';
const _deepseek = 'https://api.deepseek.com';
const _doubao = 'https://ark.cn-beijing.volces.com/api/v3';
const _glm = 'https://open.bigmodel.cn';
const _hunyuan = 'https://tokenhub.tencentcloudmaas.com/v1';
const _kimi = 'https://api.moonshot.ai';
const _minimax = 'https://api.minimax.io';
const _openai = 'https://api.openai.com';
const _qwen = 'https://dashscope.aliyuncs.com';

final _chat = {
  'openai': TextAdapterRegistration('OpenAI', _openai, OpenAIAdapter.new),
  'anthropic': TextAdapterRegistration(
    'Anthropic',
    _anthropic,
    AnthropicChatCompletionsAdapter.new,
  ),
  'deepseek': TextAdapterRegistration(
    'DeepSeek',
    _deepseek,
    DeepSeekAdapter.new,
  ),
  'doubao': TextAdapterRegistration('Doubao', _doubao, DoubaoAdapter.new),
  'glm': TextAdapterRegistration('GLM', '$_glm/api/paas/v4', GLMAdapter.new),
  'hunyuan': TextAdapterRegistration('Hunyuan', _hunyuan, HunyuanAdapter.new),
  'kimi': TextAdapterRegistration(
    'Kimi',
    'https://api.moonshot.cn/v1',
    KimiAdapter.new,
  ),
  'mimo': TextAdapterRegistration(
    'MiMo',
    'https://api.xiaomimimo.com/v1',
    MimoAdapter.new,
  ),
  'minimax': TextAdapterRegistration(
    'MiniMax',
    '$_minimax/v1',
    MiniMaxAdapter.new,
  ),
  'qwen': TextAdapterRegistration('Qwen', _qwen, QwenAdapter.new),
};

final _responses = {
  'openai': TextAdapterRegistration(
    'OpenAI',
    _openai,
    OpenAIResponsesAdapter.new,
  ),
  'deepseek': TextAdapterRegistration(
    'DeepSeek',
    _deepseek,
    DeepSeekResponsesAdapter.new,
  ),
  'qwen': TextAdapterRegistration('Qwen', _qwen, QwenResponsesAdapter.new),
  'kimi': TextAdapterRegistration(
    'Kimi',
    '$_kimi/v1',
    KimiResponsesAdapter.new,
  ),
  'doubao': TextAdapterRegistration(
    'Doubao',
    _doubao,
    DoubaoResponsesAdapter.new,
  ),
  'hunyuan': TextAdapterRegistration(
    'Hunyuan',
    _hunyuan,
    HunyuanResponsesAdapter.new,
  ),
};

final _messages = {
  'anthropic': TextAdapterRegistration(
    'Anthropic',
    _anthropic,
    AnthropicMessagesAdapter.new,
  ),
  'deepseek': TextAdapterRegistration(
    'DeepSeek',
    _deepseek,
    DeepSeekMessagesAdapter.new,
  ),
  'qwen': TextAdapterRegistration('Qwen', _qwen, QwenMessagesAdapter.new),
  'glm': TextAdapterRegistration('GLM', _glm, GLMMessagesAdapter.new),
  'kimi': TextAdapterRegistration('Kimi', _kimi, KimiMessagesAdapter.new),
  'minimax': TextAdapterRegistration(
    'MiniMax',
    _minimax,
    MiniMaxMessagesAdapter.new,
  ),
  'doubao': TextAdapterRegistration(
    'Doubao',
    'https://ark.cn-beijing.volces.com',
    DoubaoMessagesAdapter.new,
  ),
  'hunyuan': TextAdapterRegistration(
    'Hunyuan',
    _hunyuan,
    HunyuanMessagesAdapter.new,
  ),
};

// Preserve the Gateway's mutable maps and their existing iteration order.
Map<String, LLMAdapter> channelAdapterMapper = _chat.map(
  (id, item) => MapEntry(id, item.gatewayAdapter),
);
Map<String, LLMAdapter> responsesAdapterMapper = _responses.map(
  (id, item) => MapEntry(id, item.gatewayAdapter),
);
Map<String, LLMAdapter> messagesAdapterMapper = _messages.map(
  (id, item) => MapEntry(id, item.gatewayAdapter),
);

Map<String, LLMAdapter> textAdapters(RelayMode mode) => switch (mode) {
  RelayMode.Responses => responsesAdapterMapper,
  RelayMode.Messages => messagesAdapterMapper,
  _ => channelAdapterMapper,
};

TextAdapterRegistration? builtInTextAdapter(RelayMode mode, String id) {
  final entries = switch (mode) {
    RelayMode.Responses => _responses,
    RelayMode.Messages => _messages,
    _ => _chat,
  };
  final entry = entries[id];
  return identical(entry?.gatewayAdapter, textAdapters(mode)[id])
      ? entry
      : null;
}
