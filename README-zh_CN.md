# Lite OneAPI

[English](README.md) · 中文

一个轻量级多协议大模型 API 网关与 Dart SDK，可将 Chat Completions、Responses 和 Anthropic Messages 请求适配到不同厂商的 API。

## 安装

通过 pub.dev 安装 `lite_oneapi`：

```bash
dart pub add lite_oneapi
```

或者在 `pubspec.yaml` 中添加：

```yaml
dependencies:
  lite_oneapi: ^0.6.0
```

## 使用

### 当前兼容

详情可见：`/bin/model_mapping.json`

| 官方大模型 / 厂商                                                                                                               | 接口                                   | 兼容情况 |
|----------------------------------------------------------------------------------------------------------------------------|--------------------------------------|------|
| OpenAI `gpt-6.1-sol` `gpt-6-astra` `gpt-5.5` `gpt-5.4` 及此前聊天模型                                                   | /v1/chat/completions                 | ✅    |
| Anthropic Claude `claude-*` 模型                                                                                         | `/v1/chat/completions`（Anthropic OpenAI SDK 兼容端点） | ⚠️ 有限兼容 |
| DeepSeek `deepseek-flash` `deepseek-v4-pro` 及兼容别名 `deepseek-v4-flash`                                              | /v1/chat/completions                 | ✅    |
| 豆包 Seed `doubao-seed-evolving`、Seed 2.1 和 Seed 2.0 模型                                                          | 火山方舟 `/api/v3/chat/completions`  | ✅    |
| 混元 `hy3`、`hy4-preview`（腾讯云 TokenHub）                                                                         | `/v1/chat/completions`               | ✅    |
| Qwen `qwen3.8-max` `qwen3.8-flash` `qwen3.8-omni-flash` 及更早的兼容模型                                                | /compatible-mode/v1/chat/completions | ✅    |
| MiniMax `MiniMax-M3.1-Flash` `MiniMax-M3` 及 M2.x 系列模型                                                              | OpenAI-compatible endpoint           | ✅    |
| GLM `glm-5.3` `glm-5.2` `glm-5.1` 及兼容模型                                                                           | OpenAI-compatible endpoint           | ✅    |
| Kimi `kimi-k3.1-pro` `kimi-k3` `kimi-k2.7-code` `kimi-k2.6` 和 `kimi-k2.5`                                             | OpenAI-compatible endpoint           | ✅    |
| MiMo `mimo-v2.6-pro` `mimo-v2.6-flash` `mimo-v2.6-pro-ultraspeed` 及更早模型                                           | OpenAI-compatible endpoint           | ✅    |

Anthropic 的 OpenAI SDK 兼容端点适合基本 Chat Completions 调用；`response_format`、`reasoning_effort` 和工具 `strict` 会被忽略，OpenAI SDK 响应也不包含 Claude thinking 内容。需要这些原生能力时使用 `/v1/messages`。

### 新增协议接口

三种入口分别校验、构建和转发各自协议的请求，不在协议之间转换。Responses 与 Messages 的请求字段和流式事件分别按 OpenAI、Anthropic 标准处理，厂商扩展字段会原样保留。

适配器目录按协议组织：`lib/src/adapters/chat_completions/<厂商>/`、`lib/src/adapters/responses/<厂商>/`、`lib/src/adapters/messages/<厂商>/`。每个协议自己的 `request.dart` 位于对应协议目录下；`lib/src/adapters/` 根目录保留共用的 HTTP、认证和基础适配设施。

| 入站接口 | 标准端点 | 上游适配厂商 |
|---|---|---|
| OpenAI Responses | `/v1/responses` | OpenAI、DeepSeek、千问、Kimi、豆包、混元（腾讯云 TokenHub） |
| Anthropic Messages | `/v1/messages` | Anthropic、DeepSeek、千问、智谱 GLM、Kimi、MiniMax、豆包、混元（腾讯云 TokenHub） |
| OpenAI Realtime（WebSocket） | `/v1/realtime` | OpenAI、千问 Omni、智谱 GLM、豆包语音（JSON 协议） |

#### 实时语音转发

连接 `ws://127.0.0.1:9517/v1/realtime?model=my-model`，在握手时传入 `Authorization: Bearer <key>` 和 `X-Adapter: qwen` 即可强制使用千问协议。也可用 `?model=my-model&adapter=qwen`。显式选择协议时，模型名可以是未登记的部署名。详见[上游地址、鉴权及语音测试](doc/realtime.md)。

#### 用 `.env` 快速测试

复制 `example/env.example` 为 `example/.env`，填写 `GATEWAY_URL`、`API_KEY`、`MODEL` 和 `ADAPTER`，然后运行 `sh example/protocol_smoke.sh`。`PROTOCOL` 可设为 `chat`、`responses`、`messages` 或 `all`；`BASE_URL` 留空时走 `model_mapping.json`，填写时覆盖上游地址，必要时用对应的 `*_ENDPOINT` 指定厂商路径。默认 `hy3` 示例支持三种协议。

该脚本把 `API_KEY` 作为上游 key 透传。启动服务前请在 `bin/config.json` 启用 `mode.transparent`，或临时不使用 `bin/env.json`。这里的 `.env` 只供测试脚本读取；服务端的 key 池仍配置在 `bin/env.json`，模型默认路由仍配置在 `bin/model_mapping.json`。

协议支持取决于具体模型和上游产品。比如 Responses 的历史关联、内置工具和多模态能力，以及 Messages 的 thinking、内容块和工具能力，应按对应厂商当前文档和模型范围使用。混元 Responses 与 Messages 走 TokenHub；TokenHub 的 Responses 支持列表按模型区分。MiniMax 官方 Anthropic 接口目前列出的模型为 `MiniMax-M3.1-Flash` 和 `MiniMax-M3`。

网关接受 OpenAI 的 `reasoning_effort`，以及兼容别名 `enable_thinking`、`thinking.type`，并根据所选模型转换为其官方 API 参数。在 OpenAI adapter 上，这些别名只是尽力而为的提示：对没有推理开关的模型，开启和关闭思考的别名都会被丢弃而不是让请求失败；对无法关闭推理的模型（`gpt-6.1-sol`、`gpt-6-astra`），关闭思考的别名会被丢弃，但对这两个模型显式传入 `reasoning_effort: none` 仍会被拒绝。豆包的 `encrypted_content` 会随 assistant 消息和流式响应透传；Dart SDK facade 可通过消息的 `encryptedContent` 读取，并会在后续请求中自动回传。豆包的 `max_tokens` 与 `max_completion_tokens` 不能同时传入。混元 Hy3 的档位会映射到 `none`、`low`、`high`，Hy4 Preview 映射到 `none`、`high`。

混元默认映射到 TokenHub 广州站；新加坡站可在请求中指定 `base_url: "https://tokenhub-intl.tencentcloudmaas.com/v1"`，`hunyuan` adapter 会沿用。Responses 和 Messages 的 Kimi 默认映射使用 Moonshot 国际站 `api.moonshot.ai`，Chat Completions 保持原有路由。

### HTTP 网关

#### 生图和生视频

网关提供 OpenRouter 媒体接口 `/api/v1/images` 和 `/api/v1/videos`，视频支持提交、查询及下载。把 `bin/media-example.json` 复制为 `bin/media.json`，填写要使用的上游配置。示例包含火山方舟、阿里百炼、Agnes AI、可灵、Vidu、MiniMax 的新版接口，以及本地 Qwen Image、Bonsai Image、MiniMax H3 和 ComfyUI 工作流。参见[媒体配置和请求示例](doc/media.md)。

#### 音乐生成

网关在 `/v1/music` 提供 OpenMusic 接口，接入 MiniMax、ElevenLabs、Mureka 和 Google Lyria，以及本地 ACE-Step、MiniMax Music 3、YuE2-3B、Stable Audio 3 Small-Music 和 Magenta RealTime 2。接口支持查询模型能力、提交任务、查询状态和下载音轨。将 `bin/music-example.json` 复制为 `bin/music.json` 后配置所需模型。参见[音乐配置与请求示例](doc/music.md)。

#### 使用方法

1. 如果使用`ApiKey`转换，则需要在`/bin/server.dart`同级目录，创建`env.json`，格式如下：

    ```json
    {
      "apiKeys": [
        "<使用 /lib/src/utils/apikey.dart 的main()协助生成apiKey>"
      ],
      "adapterKeys": {
        "openai": [
          {
            "type": "bearer",
            "apiKey": "OpenAI API的ApiKey，sk- 开头"
          }
        ],
        "anthropic": [
          {
            "type": "bearer",
            "apiKey": "Anthropic API Key"
          }
        ],
        "deepseek": [
          {
            "type": "bearer",
            "apiKey": "DeepSeek API的ApiKey，sk- 开头"
          }
        ],
        "doubao": [
          {
            "type": "bearer",
            "apiKey": "火山方舟 API Key"
          }
        ],
        "hunyuan": [
          {
            "type": "bearer",
            "apiKey": "腾讯云 TokenHub API Key"
          }
        ],
        "qwen": [
          {
            "type": "bearer",
            "apiKey": "通义千问API的ApiKey，sk- 开头"
          }
        ],
        "minimax": [
          {
            "type": "bearer",
            "apiKey": "MiniMax API的ApiKey"
          }
        ],
        "glm": [
          {
            "type": "bearer",
            "apiKey": "GLM API的ApiKey"
          }
        ],
        "kimi": [
          {
            "type": "bearer",
            "apiKey": "Kimi API的ApiKey"
          }
        ],
        "mimo": [
          {
            "type": "bearer",
            "apiKey": "MiMo API的ApiKey"
          }
        ]
      }
    }
    ```
   - 每个大模型平台下，支持多个ApiKey，系统会自动选择没有被占用的ApiKey进行请求，请求后立刻释放
   - 如果直接使用透传模式，则不需要创建`env.json`文件，或是config.json中，具有`mode`字段，`transparent`为`true`

2. 运行`server.dart`
3. 客户端按所用协议调用对应接口：`/v1/chat/completions`、`/v1/responses` 或 `/v1/messages`。

#### 自定义 Base URL 和 Adapter

除了按 `model` 自动路由，也可以在单次请求中显式指定上游地址和协议：

```json
{
  "model": "deepseek-v4-pro",
  "base_url": "https://your-gateway.example.com/v1",
  "adapter": "openai",
  "messages": [
    {"role": "user", "content": "hello"}
  ]
}
```

- `base_url` / `baseUrl`：优先使用你传入的上游地址，而不是 `/bin/model_mapping.json` 中的官方地址
- `adapter` / `channel`：强制指定 adapter，例如 `openai`、`deepseek`、`doubao`、`hunyuan`、`qwen`
- `endpoint` / `url_path` / `urlPath`：可选，显式指定转发到上游的路径
- 当传入 `base_url` 且 `model` 不在 `/bin/model_mapping.json` 中时，默认走 `openai` adapter
- 使用自定义 `base_url` 时，默认保留原始 `Authorization` header
- 使用自定义 `base_url` 时，默认保留原始 OpenAI 路径；如果需要厂商路径，可以用 `endpoint` 显式覆盖
- 如果 `base_url` 已经包含路径前缀，系统会自动补齐默认 endpoint：
  - `https://example.com/prefix` -> `https://example.com/prefix/v1/chat/completions`
  - `https://example.com/prefix/v1` -> `https://example.com/prefix/v1/chat/completions`
  - `https://example.com/prefix/v4` -> `https://example.com/prefix/v4/chat/completions`
  - `https://example.com/prefix/v1/chat/completions` -> 不再重复追加

路由优先级：
- 如果传了 `adapter` / `channel`，优先使用你指定的 adapter
- 如果没传 `adapter`，但传了 `base_url`：
  - 当 `model` 能在 `/bin/model_mapping.json` 中命中时，沿用映射里的 adapter
  - 当 `model` 不在映射中时，回退到 `openai` adapter
- 如果 `adapter` 和 `base_url` 都没传，则完全按 `/bin/model_mapping.json` 路由

示例：
- `model=deepseek-v4-pro` + `base_url` + 不传 `adapter`：使用 `deepseek` adapter，但上游地址改成你传入的地址
- `model=deepseek-v4-pro` + `base_url` + `adapter=openai`：即使模型名是 DeepSeek，也强制走 `openai` adapter
- `model=qwen-plus` + `base_url` + `adapter=qwen`：使用 `qwen` adapter，但默认请求你的上游 `/v1/chat/completions`
- `model=qwen-plus` + `base_url` + `adapter=qwen` + `endpoint=/compatible-mode/v1/chat/completions`：使用 `qwen` adapter，并显式请求通义兼容模式路径
- `model=some-aggregated-model` + `base_url` + 不传 `adapter`：默认走 `openai` adapter

适用场景：
- 已经做过接口规整化的聚合厂商
- 想保留厂商原生 adapter 逻辑的自建代理地址

### Dart SDK Facade

除了 HTTP 用法，`lite_oneapi` 还提供 Dart client，可直接调用 core service，不需要经过本地 HTTP 中转。使用 `package:lite_oneapi/lite_oneapi_client.dart` 可只导入这组高层 client API。client 分别提供 `chat`、`responses`、`messages`，各自保留对应协议的请求结构。

```dart
import 'package:lite_oneapi/lite_oneapi_client.dart';

Future<void> main() async {
  final client = LiteOneApiClient(
    config: const LiteOneApiClientConfig(
      apiKey: 'sk-your-api-key',
      baseUrl: 'https://your-openai-compatible-gateway.example.com/v1',
      adapter: 'openai',
    ),
  );

  final completion = await client.chat.create(
    model: 'deepseek-v4-pro',
    messages: [
      OpenAIChatCompletionChoiceMessageModel(
        role: OpenAIChatMessageRole.user,
        content: [
          OpenAIChatCompletionChoiceMessageContentItemModel.text('Say hello.'),
        ],
      ),
    ],
  );

  print(completion.choices.first.message.content?.first.text);

  await for (final chunk in client.chat.createStream(
    model: 'qwen-plus',
    messages: [
      OpenAIChatCompletionChoiceMessageModel(
        role: OpenAIChatMessageRole.user,
        content: [
          OpenAIChatCompletionChoiceMessageContentItemModel.text('Count to three.'),
        ],
      ),
    ],
    streamOptions: const {'include_usage': true},
  )) {
    if (chunk.choices.isEmpty) continue;
    final content = chunk.choices.first.delta.content;
    if (content != null && content.isNotEmpty) {
      print(content.first?.text);
    }
  }
}
```

关键类型：
- `LiteOneApiClient`
- `LiteOneApiClientConfig`
- `client.chat.create(...)`
- `client.chat.createStream(...)`
- `client.responses.create(...)` / `createRaw(...)` / `createStream(...)`
- `client.messages.create(...)` / `createStream(...)`
- `LiteOneApiSseEvent.eventName`、`.data`、`.id` 保留上游 SSE 事件内容

Responses 使用 OpenAI 原生 JSON 请求体，默认返回 `OpenAiResponse`；需要保留厂商扩展响应字段时可用 `createRaw`。Messages 使用 Anthropic 原生 JSON 请求和响应 map。两种流式方法都返回 `LiteOneApiSseEvent`，其中包含上游事件名和数据，不会把一种协议的事件转换成另一种。

```dart
final protocolClient = LiteOneApiClient(
  config: const LiteOneApiClientConfig(
    apiKey: 'sk-your-api-key',
    adapter: 'hunyuan',
  ),
);

final response = await protocolClient.responses.create(request: {
  'model': 'hy3',
  'input': 'Reply with OK.',
});
print(response.id);

final message = await protocolClient.messages.create(request: {
  'model': 'hy3',
  'max_tokens': 128,
  'messages': [{'role': 'user', 'content': 'Reply with OK.'}],
});
print(message['stop_reason']);

await for (final event in protocolClient.messages.createStream(request: {
  'model': 'hy3',
  'max_tokens': 128,
  'messages': [{'role': 'user', 'content': 'Reply with OK.'}],
})) {
  print('${event.eventName}: ${event.data}');
}
```

参考：
- 示例：`/example/sdk_facade_example.dart`、`/example/sdk_protocol_facade_example.dart`
- 测试：`/test/sdk_facade_test.dart`

### Dart Native 客户端

通过 `LiteOneApiClient.native(...)` 在 Dart 进程、Flutter 移动端和桌面端直接连接上游。Base URL、API Key、模型 ID 和可选 Adapter 由宿主提供。Native 模式无需启动 Gateway，也无需配置文件、Flutter Assets 或全局 Key Pool。现有 `LiteOneApiClient()` 仍沿用 Gateway 配置和原有调用签名。

Native 客户端的 Chat Completions 和 Responses 遵循 Dart OpenAI SDK 的调用风格，Messages 直接使用 [anthropic_sdk_dart](https://pub.dev/packages/anthropic_sdk_dart) 的请求、响应和流式事件类型。三种协议各自使用独立的请求和响应格式。

```dart
import 'package:lite_oneapi/lite_oneapi_client.dart';
import 'package:lite_oneapi/lite_oneapi_anthropic.dart' as anthropic;

Future<void> generate({
  required String baseUrl,
  required String apiKey,
  required String model,
  required LiteOneApiProtocol protocol,
  String? adapter,
}) async {
  final client = LiteOneApiClient.native(
    config: LiteOneApiClientConfig(baseUrl: baseUrl, apiKey: apiKey, adapter: adapter),
    timeout: const Duration(minutes: 2),
  );
  try {
    switch (protocol) {
      case LiteOneApiProtocol.chatCompletions:
        final completion = await client.chat.create(
          model: model,
          messages: [
            OpenAIChatCompletionChoiceMessageModel(
              role: OpenAIChatMessageRole.user,
              content: [OpenAIChatCompletionChoiceMessageContentItemModel.text('你好')],
            ),
          ],
        );
        print(completion.choices.first.message.content?.first.text);
      case LiteOneApiProtocol.responses:
        final response = await client.responses.create(model: model, input: '你好');
        print(response.outputText);
      case LiteOneApiProtocol.messages:
        final message = await client.messages.create(
          anthropic.MessageCreateRequest(
            model: model,
            maxTokens: 128,
            messages: [anthropic.InputMessage.user('你好')],
          ),
        );
        print(message.text);
    }
  } finally {
    client.close();
  }
}
```

流式调用使用对应的 `createStream`，参数与非流式生成相同。Chat 返回类型化的增量，Responses 返回事件 Map，Messages 返回类型化的 Anthropic 事件。通过 `createRaw(body)` 可读取适配后的原协议 JSON，通过 `createRawStream(body)` 可读取带 SSE 事件名和 ID 的帧。[可运行示例](example/embedded_example.dart)包含三种流式调用以及 Ctrl+C 停止生成。

#### 供应商查询与上游路径

```dart
final protocols = LiteOneApiRegistry.listProtocols();
final providers = LiteOneApiRegistry.listProviders(protocol: LiteOneApiProtocol.messages);
final supported = LiteOneApiRegistry.supportsProvider(
  protocol: LiteOneApiProtocol.messages,
  adapter: 'deepseek',
);
```

查询结果只读，包含 Adapter 标识、厂商名、可用的默认 Base URL 和 endpoint。创建客户端时由宿主明确传入选中的 Base URL。

- 省略 `adapter` 时使用通用协议路径。Chat 和 Responses 也可指定 `openai_compatible`，Messages 可指定 `anthropic_compatible`。
- 指定 `qwen`、`deepseek` 等厂商时，在配置的上游地址上使用对应厂商的原生路径和认证方式。路径处理会保留反代前缀、处理版本路径，并识别已包含完整协议 endpoint 的 Base URL。
- 显式 `endpoint` 优先。以 `/` 开头表示相对于上游域名的路径。相对路径拼接到 `baseUrl` 的部署路径上。自定义全路径的后缀与协议默认值不同时，请用 `endpoint` 明确指定。
- 在 `LiteOneApiClientConfig.headers` 里传入额外请求头。未显式提供认证头时，Adapter 会用 `apiKey` 生成相应的认证头。Native 请求禁用自动重定向。

#### 请求取消、错误与 Flutter 使用

```dart
final token = LiteOneApiCancelToken();
final request = client.withRequestOptions(
  cancelToken: token,
  timeout: const Duration(seconds: 60),
);
final events = request.responses.createStream(model: model, input: '你好');
// 订阅 events，用户点击停止时调用 token.cancel()。
```

每次独立生成使用一个 token，等待响应头和接收 SSE 时均可取消。超时覆盖整个请求，包括 SSE。HTTP 连接由 Native 客户端管理，请在释放客户端或切换账号时调用 `close()`。从 `withRequestOptions` 返回的请求视图与原客户端共享关闭状态。

捕获 `LiteOneApiException` 后可通过 `kind` 判断错误类型，并读取 `httpStatusCode` 和脱敏后的消息。原始 SSE 中的协议内错误仍按事件返回。Native 如需输出诊断，可传入 `onLog`，宿主的全局日志配置保持原样。

Flutter 项目可添加 `lite_oneapi: ^0.6.1`。Native 使用 Dart IO，支持 iOS、Android、macOS、Windows 和 Linux。生产环境使用 HTTPS 上游。Android 发布版本需声明 `INTERNET` 权限，开启沙箱的 macOS 应用需启用网络客户端 entitlement。API Key 由宿主存储，页面销毁时取消尚未完成的生成。[Flutter 网络配置](https://docs.flutter.dev/data-and-backend/networking)

### 新增大模型

1. 新增Adapter，假设为：`NewLLMAdapter`
   - 在`lib/src/adapters/chat_completions`目录下，新增目录`newllm`
   - 新增`/model`文件夹，文件夹内新增针对新增大模型的model类
   - 新增`adapter.dart`，实现`LLMAdapter`类
      - `init`：可初始化Adapter
      - `getRequestMethod`: 可修改API请求的"GET" "POST"等方法
      - `getRequestURL`: 可转换请求的URL
      - `setupRequestHeaders`: 可转换请求的Headers
      - `convertRequest`: 可转换请求中的requestBody
      - `doRequest`: 在执行请求前，可以增加执行所需代码
      - `doResponse`: 在获得回复后，可增加执行所需代码
   - 如果需要分别转换大模型返回的`application/json`和`text/event-stream`，则可实现`ResponseHandler`
      - `handle`: 可转换`application/json`的返回body的内容
      - `handleStream`: 可转换`text/event-stream`的返回chunk的内容
      - 若有新的ResponseHandler，需要实现LLMAdapter的responseHandler的get：
        ```dart
        @override
        ResponseHandler get responseHandler => NewLLMResponseHandler();
        ```
2. 在`/lib/src/config.dart`中的`channelAdapterMapper`，增加名称和Adapter的匹配，建议全小写：
     ```dart
     Map<String, LLMAdapter> channelAdapterMapper = {
      /// ...
      "newllm": NewLLMAdapter(),
     };
     ```
   - Responses 和 Messages 厂商实现分别放在`responses/<厂商>`和`messages/<厂商>`，并注册到各自的`responsesAdapterMapper`、`messagesAdapterMapper`。
3. 在`/bin/model_mapping.json`中，新增配置，用于对应系统在收到请求的`model-name`时，匹配到对应的Adapter：
   ```json
   {
      "names": ["model-name-1", "model-name-2"],
      "adapter": "步骤2对应的名称，例如：newlllm",
      "baseUrl": "新增大模型对应的官方URL，例如：https://api.newllm.com"
    }
   ```
4. 在`/bin/env.json`中，增加请求官方URL时的ApiKey：
   ```json
   {
     "adapterKeys": {
       "newllm": [
         {
           "type": "bearer",
           "apiKey": "请求官方URL时的ApiKey，一般以 sk- 开头，可增加多个"
         }
       ]
     }
   }
   ```
5. 运行`server.dart`
6. 调试日志，修改`/bin/config.json`，`log`的`level`从`INFO`改为`FINEST`，并重新运行`server.dart`例如：
   ```json
   {
     "log": {
       "level": "FINEST"
     }
   }
   ```
