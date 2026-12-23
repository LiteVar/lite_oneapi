# Lite OneAPI

English · [中文](README-zh_CN.md)

A lightweight multi-protocol LLM API gateway and Dart SDK that routes Chat Completions, Responses, and Messages requests to provider-specific APIs.

## Install

Add `lite_oneapi` from pub.dev:

```bash
dart pub add lite_oneapi
```

or:

```yaml
dependencies:
  lite_oneapi: ^0.6.0
```

## Usage

### Current Compatibility

For details, see: `/bin/model_mapping.json`

| Official Model / Provider                                                                                                      | Endpoint                             | Compatibility |
|--------------------------------------------------------------------------------------------------------------------------------|--------------------------------------|---------------|
| OpenAI `gpt-6.1-sol` `gpt-6-astra` `gpt-5.5` `gpt-5.4` and earlier chat models                                              | /v1/chat/completions                 | ✅             |
| Anthropic Claude `claude-*` models                                                                                          | `/v1/chat/completions` (Anthropic OpenAI SDK-compatible endpoint) | ⚠️ Limited |
| DeepSeek `deepseek-flash` `deepseek-v4-pro` and the `deepseek-v4-flash` compatibility alias                               | /v1/chat/completions                 | ✅             |
| Doubao Seed `doubao-seed-evolving`, Seed 2.1, and Seed 2.0 models                                                         | Volcengine Ark `/api/v3/chat/completions` | ✅        |
| Hunyuan `hy3` and `hy4-preview` (Tencent Cloud TokenHub)                                                                   | `/v1/chat/completions`               | ✅             |
| Qwen `qwen3.8-max` `qwen3.8-flash` `qwen3.8-omni-flash` and earlier compatible models                                      | /compatible-mode/v1/chat/completions | ✅             |
| MiniMax `MiniMax-M3.1-Flash` `MiniMax-M3` and M2.x models                                                                   | OpenAI-compatible endpoint           | ✅             |
| GLM `glm-5.3` `glm-5.2` `glm-5.1` and compatible models                                                                     | OpenAI-compatible endpoint           | ✅             |
| Kimi `kimi-k3.1-pro` `kimi-k3` `kimi-k2.7-code` `kimi-k2.6` and `kimi-k2.5`                                               | OpenAI-compatible endpoint           | ✅             |
| MiMo `mimo-v2.6-pro` `mimo-v2.6-flash` `mimo-v2.6-pro-ultraspeed` and earlier models                                      | OpenAI-compatible endpoint           | ✅             |

Anthropic's OpenAI SDK compatibility endpoint supports basic Chat Completions calls. It ignores `response_format`, `reasoning_effort`, and tool `strict`, and the OpenAI SDK response does not include Claude thinking content. Use `/v1/messages` for native Anthropic features.

### Additional Protocol Endpoints

The three entry points validate, build, and forward their own protocol requests independently. Responses and Messages follow the OpenAI and Anthropic schemas respectively, and preserve provider extension fields without converting between protocols.

Adapters are organized by protocol: `lib/src/adapters/chat_completions/<provider>/`, `lib/src/adapters/responses/<provider>/`, and `lib/src/adapters/messages/<provider>/`. Each protocol's `request.dart` stays in its own directory. Shared HTTP, authentication, and base adapter infrastructure stays under `lib/src/adapters/`.

| Inbound API | Standard endpoint | Upstream provider adapters |
|---|---|---|
| OpenAI Responses | `/v1/responses` | OpenAI, DeepSeek, Qwen, Kimi, Doubao, Hunyuan (Tencent Cloud TokenHub) |
| Anthropic Messages | `/v1/messages` | Anthropic, DeepSeek, Qwen, Zhipu GLM, Kimi, MiniMax, Doubao, Hunyuan (Tencent Cloud TokenHub) |
| OpenAI Realtime (WebSocket) | `/v1/realtime` | OpenAI, Qwen Omni, Zhipu GLM, Doubao Voice (JSON protocol) |

#### Realtime voice

Connect to `ws://127.0.0.1:9517/v1/realtime?model=my-model` with `Authorization: Bearer <key>` and `X-Adapter: qwen` to force Qwen conversion for any deployment name. You can also use `?model=my-model&adapter=qwen`. Query parameters take priority over headers. Set `X-Base-URL` and `X-Endpoint` to override the upstream. A custom URL uses the client credential unless you provide `X-Upstream-Api-Key`. See the [Realtime configuration guide](doc/realtime.md) and [Dart smoke test](example/realtime_smoke.dart).

#### Quick `.env` smoke test

Copy `example/env.example` to `example/.env`, set `GATEWAY_URL`, `API_KEY`, `MODEL`, and `ADAPTER`, then run `sh example/protocol_smoke.sh`. Set `PROTOCOL` to `chat`, `responses`, `messages`, or `all`. Leave `BASE_URL` empty to use `model_mapping.json`; set it to override the upstream URL, and use the matching `*_ENDPOINT` value when a provider needs a custom path. The default `hy3` example supports all three protocols.

The script forwards `API_KEY` as the upstream key. Enable `mode.transparent` in `bin/config.json` before starting the server, or temporarily run without `bin/env.json`. This `.env` is read only by the test script; server key pools remain in `bin/env.json`, and default model routes remain in `bin/model_mapping.json`.

Protocol support depends on the specific model and upstream product. Use each provider's current model compatibility documentation for features such as Responses conversation state, built-in tools, and multimodal inputs, or Messages thinking blocks, content blocks, and tool use. Hunyuan Responses and Messages use TokenHub, whose Responses support is model-specific. MiniMax's official Anthropic endpoint currently lists `MiniMax-M3.1-Flash` and `MiniMax-M3`.

The gateway accepts OpenAI `reasoning_effort` and the compatibility aliases `enable_thinking` and `thinking.type`. It maps these controls to each routed model's documented API. On the OpenAI adapter, the aliases are best-effort hints: for models without a reasoning switch both the thinking-on and thinking-off aliases are dropped instead of failing the request, and for models that cannot turn reasoning off (`gpt-6.1-sol`, `gpt-6-astra`) the thinking-off alias is dropped, while an explicit `reasoning_effort: none` is still rejected for those two models. Doubao `encrypted_content` is preserved in assistant messages and streaming responses; the Dart SDK facade exposes it as `encryptedContent` on the message and replays it automatically in later requests. Doubao requests cannot include both `max_tokens` and `max_completion_tokens`. Hunyuan effort levels map to `none` / `low` / `high` for Hy3 and `none` / `high` for Hy4 Preview.

Hunyuan mappings default to Tencent TokenHub's Guangzhou endpoint. For the Singapore endpoint, set `base_url` to `https://tokenhub-intl.tencentcloudmaas.com/v1`; the `hunyuan` adapter is retained. Kimi Responses and Messages use Moonshot's international `api.moonshot.ai` host by default; its existing Chat Completions route is unchanged.

### HTTP Gateway

#### Image and video generation

The gateway serves the OpenRouter media API at `/api/v1/images` and
`/api/v1/videos`. The video API includes job status and content downloads. Copy
`bin/media-example.json` to `bin/media.json` and configure the upstreams you use.
The example covers Ark, Alibaba Model Studio, Agnes AI, Kling, Vidu, MiniMax,
local Qwen Image, local Bonsai Image, local MiniMax H3, and ComfyUI.
See [media configuration and examples](doc/media.md).

#### Music generation

The OpenMusic API at `/v1/music` supports MiniMax, ElevenLabs, Mureka, and
Google Lyria, plus local ACE-Step, MiniMax Music 3, YuE2-3B, Stable Audio 3
Small-Music, and Magenta RealTime 2.
Clients can discover model capabilities, submit tasks, check their status, and
download audio. Copy `bin/music-example.json` to `bin/music.json` to configure
the models you use. See [music setup and request examples](doc/music.md).

#### How to Use

1. If need `ApiKey` converting, in the same directory as `/bin/server.dart`, create an `env.json` file with the following format:

    ```json
    {
      "apiKeys": [
        "<Use the main() function in /lib/src/utils/apikey.dart to generate an API key>"
      ],
      "adapterKeys": {
        "openai": [
          {
            "type": "bearer",
            "apiKey": "OpenAI API Key, starting with sk-"
          }
        ],
        "anthropic": [
          {
            "type": "bearer",
            "apiKey": "Anthropic API key"
          }
        ],
        "deepseek": [
          {
            "type": "bearer",
            "apiKey": "DeepSeek API Key, starting with sk-"
          }
        ],
        "doubao": [
          {
            "type": "bearer",
            "apiKey": "Volcengine Ark API key"
          }
        ],
        "hunyuan": [
          {
            "type": "bearer",
            "apiKey": "Tencent Cloud TokenHub API key"
          }
        ],
        "qwen": [
          {
            "type": "bearer",
            "apiKey": "Qwen API Key, starting with sk-"
          }
        ],
        "minimax": [
          {
            "type": "bearer",
            "apiKey": "MiniMax API key"
          }
        ],
        "glm": [
          {
            "type": "bearer",
            "apiKey": "GLM API key"
          }
        ],
        "kimi": [
          {
            "type": "bearer",
            "apiKey": "Kimi API key"
          }
        ],
        "mimo": [
          {
            "type": "bearer",
            "apiKey": "MiMo API key"
          }
        ]
      }
    }
    ```

    - Each model platform supports multiple API keys. The system automatically selects an available API key for the request and releases it immediately after use.
    - If NOT converting, NOT need `env.json` file. Or in the `config.json` file, add `mode` field, `transparent` to be `true`.

2. Run `server.dart`
3. Send requests to the endpoint for the protocol you use: `/v1/chat/completions`, `/v1/responses`, or `/v1/messages`.

#### Custom Base URL and Adapter Override

The gateway can route by `model`, or you can override routing per request:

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

- `base_url` / `baseUrl`: Use a custom upstream endpoint instead of the mapped official endpoint.
- `adapter` / `channel`: Force a specific adapter such as `openai`, `deepseek`, `doubao`, `hunyuan`, or `qwen`.
- `endpoint` / `url_path` / `urlPath`: Optional upstream path override.
- If `base_url` is provided and the model is not found in `/bin/model_mapping.json`, the request defaults to the `openai` adapter.
- When using a custom `base_url`, the gateway keeps the original `Authorization` header by default.
- When using a custom `base_url`, the gateway keeps the original OpenAI path by default; use `endpoint` when you need a provider-specific path.
- If `base_url` already contains a path prefix, the gateway completes the default endpoint automatically:
  - `https://example.com/prefix` -> `https://example.com/prefix/v1/chat/completions`
  - `https://example.com/prefix/v1` -> `https://example.com/prefix/v1/chat/completions`
  - `https://example.com/prefix/v4` -> `https://example.com/prefix/v4/chat/completions`
  - `https://example.com/prefix/v1/chat/completions` -> no extra suffix is appended

Routing priority:
- If `adapter` / `channel` is provided, use that adapter first.
- If `adapter` is not provided but `base_url` is provided:
  - use the mapped adapter when `model` exists in `/bin/model_mapping.json`
  - otherwise fall back to the `openai` adapter
- If neither `adapter` nor `base_url` is provided, route entirely by `/bin/model_mapping.json`

Examples:
- `model=deepseek-v4-pro` + `base_url` + no `adapter`: use the `deepseek` adapter with your custom upstream
- `model=deepseek-v4-pro` + `base_url` + `adapter=openai`: force the `openai` adapter even though the model name is DeepSeek
- `model=qwen-plus` + `base_url` + `adapter=qwen`: use the `qwen` adapter while calling your upstream `/v1/chat/completions`
- `model=qwen-plus` + `base_url` + `adapter=qwen` + `endpoint=/compatible-mode/v1/chat/completions`: use the `qwen` adapter and explicitly call the Qwen compatible-mode path
- `model=some-aggregated-model` + `base_url` + no `adapter`: default to the `openai` adapter

This is useful for:
- OpenAI-compatible aggregators that already normalize their APIs.
- Provider-specific proxies where you still want to force a native adapter.

### Dart SDK Facade

Besides HTTP, `lite_oneapi` provides a Dart client that calls the core gateway service directly without a local HTTP hop. Import `package:lite_oneapi/lite_oneapi_client.dart` for this focused client API. The client exposes separate `chat`, `responses`, and `messages` members; each keeps its own protocol request shape.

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

Key types:
- `LiteOneApiClient`
- `LiteOneApiClientConfig`
- `client.chat.create(...)`
- `client.chat.createStream(...)`
- `client.responses.create(...)` / `createRaw(...)` / `createStream(...)`
- `client.messages.create(...)` / `createStream(...)`
- `LiteOneApiSseEvent.eventName`, `.data`, and `.id` preserve upstream SSE frames

Responses requests are passed as the native OpenAI JSON body and return an `OpenAiResponse`; use `createRaw` to retain provider-specific response fields. Messages requests and responses use native Anthropic JSON maps. Both protocol stream methods yield `LiteOneApiSseEvent`, which keeps the upstream event name and data available without converting between protocols.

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

See:
- Examples: `/example/sdk_facade_example.dart`, `/example/sdk_protocol_facade_example.dart`
- Tests: `/test/sdk_facade_test.dart`

### Native Dart client

Use `LiteOneApiClient.native(...)` to call providers directly from a Dart process or a Flutter mobile or desktop app. The host supplies the Base URL, credentials, model ID, and optional adapter. Native mode requires no Gateway server, configuration files, assets, or global Key Pool. The existing `LiteOneApiClient()` constructor still uses the Gateway's file-backed routing and keeps its existing SDK signatures.

The Native client exposes OpenAI SDK-style Chat Completions and Responses, and uses the Messages request, response, and stream event types from [anthropic_sdk_dart](https://pub.dev/packages/anthropic_sdk_dart). Each protocol speaks its own wire format. Set the Base URL and model to values supported by the chosen upstream.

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
              content: [OpenAIChatCompletionChoiceMessageContentItemModel.text('Hello')],
            ),
          ],
        );
        print(completion.choices.first.message.content?.first.text);
      case LiteOneApiProtocol.responses:
        final response = await client.responses.create(model: model, input: 'Hello');
        print(response.outputText);
      case LiteOneApiProtocol.messages:
        final message = await client.messages.create(
          anthropic.MessageCreateRequest(
            model: model,
            maxTokens: 128,
            messages: [anthropic.InputMessage.user('Hello')],
          ),
        );
        print(message.text);
    }
  } finally {
    client.close();
  }
}
```

Use `createStream` with the same generation inputs. Chat yields typed completion chunks, Responses yields event maps, and Messages yields typed Anthropic events. Use `createRaw(body)` for the adapted protocol response JSON and `createRawStream(body)` for decoded SSE frames including event names and IDs. See the [runnable example](example/embedded_example.dart) for all three formats and a Ctrl+C cancellation handler.

#### Providers and upstream URLs

```dart
final protocols = LiteOneApiRegistry.listProtocols();
final providers = LiteOneApiRegistry.listProviders(protocol: LiteOneApiProtocol.messages);
final supported = LiteOneApiRegistry.supportsProvider(
  protocol: LiteOneApiProtocol.messages,
  adapter: 'deepseek',
);
```

Registry results are read-only and include the registered adapter IDs, names, and available default Base URLs and endpoints. Use your selected provider's Base URL explicitly in the client.

- Omit `adapter` or use `openai_compatible` for Chat Completions and Responses, or `anthropic_compatible` for Messages. This uses the standard protocol path.
- A named provider such as `qwen` or `deepseek` uses its native route and authentication on the configured origin. Deployment prefixes and version paths are accounted for, and a recognized complete endpoint is used as supplied.
- An explicit `endpoint` takes priority. A leading slash specifies a path from the configured origin. A relative path is joined to the deployment path in `baseUrl`. Use an explicit endpoint for a custom route whose suffix differs from the protocol's usual endpoint.
- Provide additional headers in `LiteOneApiClientConfig.headers`. The adapter supplies its expected credential header from `apiKey` when an explicit value is absent. Native requests do not follow redirects.

#### Cancellation, errors, and Flutter

```dart
final token = LiteOneApiCancelToken();
final request = client.withRequestOptions(
  cancelToken: token,
  timeout: const Duration(seconds: 60),
);
final events = request.responses.createStream(model: model, input: 'Hello');
// Subscribe to events. Call token.cancel() from the Stop button.
```

Use one token per generation. Cancellation works while waiting for headers and while reading SSE. An optional timeout covers the entire request, including the stream. The Native client owns its HTTP connections. Call `close()` when disposing the client or switching accounts. Request views share the owning client's lifecycle.

Catch `LiteOneApiException` to inspect `kind`, `httpStatusCode`, and the sanitized message. In-band protocol errors in raw SSE remain protocol events. Native logging is opt-in via `onLog` and leaves the host logger configuration alone.

Add `lite_oneapi: ^0.6.1` to the Flutter app's dependencies. Native mode uses Dart IO on iOS, Android, macOS, Windows, and Linux. Use an HTTPS Base URL in production. Android release builds need the `INTERNET` manifest permission, and sandboxed macOS builds need the network client entitlement. Store account credentials in the host app's credential storage, and cancel in-flight generation when the screen is disposed. [Flutter networking setup](https://docs.flutter.dev/data-and-backend/networking)

### Adding a New Model

1. Create a new adapter, e.g., `NewLLMAdapter`:
    - In the `lib/src/adapters/chat_completions` directory, create a new folder `newllm`.
    - Inside this folder, create a `/model` subfolder and add model classes specific to the new LLM.
    - Add `adapter.dart` and implement the `LLMAdapter` class:
        - `init`: Initialize the adapter.
        - `getRequestMethod`: Modify the API request method (`GET`, `POST`, etc.).
        - `getRequestURL`: Convert request URLs.
        - `setupRequestHeaders`: Modify request headers.
        - `convertRequest`: Convert the request body.
        - `doRequest`: Add pre-processing logic before sending requests.
        - `doResponse`: Add post-processing logic after receiving responses.
    - If you need to convert the model's `application/json` and `text/event-stream` responses separately, implement `ResponseHandler`:
        - `handle`: Modify the body of `application/json` responses.
        - `handleStream`: Modify the chunks of `text/event-stream` responses.
        - If a new `ResponseHandler` is implemented, ensure `LLMAdapter` provides it:
          ```dart
          @override
          ResponseHandler get responseHandler => NewLLMResponseHandler();
          ```
2. Add the adapter to `channelAdapterMapper` in `/lib/src/config.dart`, using a lowercase name:
     ```dart
     Map<String, LLMAdapter> channelAdapterMapper = {
      /// ...
      "newllm": NewLLMAdapter(),
     };
     ```
    - Put Responses and Messages provider adapters under their matching protocol directories and register them in `responsesAdapterMapper` or `messagesAdapterMapper`.
3. Update `/bin/model_mapping.json` to map request `model-name` values to the adapter:
   ```json
   {
      "names": ["model-name-1", "model-name-2"],
      "adapter": "Name matching Step 2, e.g., newllm",
      "baseUrl": "Official API URL for the new model, e.g., https://api.newllm.com"
    }
      ```
4. Add the API key for the official API in `/bin/env.json`:
   ```json
   {
     "adapterKeys": {
       "newllm": [
         {
           "type": "bearer",
           "apiKey": "API key for the official model service, usually starting with sk-, multiple keys can be added."
         }
       ]
     }
   }
   ```
5. Run`server.dart`
6. For debugging, modify `/bin/config.json` to change the `log` `level` from `INFO` to `FINEST`, then restart `server.dart`:
   ```json
   {
     "log": {
       "level": "FINEST"
     }
   }
   ```
