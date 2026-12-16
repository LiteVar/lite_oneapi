# OpenAI Realtime 语音转发

网关接受 [OpenAI Realtime 正式版 WebSocket 事件](https://developers.openai.com/api/docs/guides/realtime-conversations)。服务默认监听 9517 端口。服务器端客户端可以在握手中指定上游协议，未登记的模型名也可以使用。

## 用同一个模型名切换协议

下面的请求使用千问 Omni 协议访问自定义部署。模型名由上游服务决定。WebSocket 库负责补齐 Upgrade 等握手字段。

```http
GET /v1/realtime?model=my-voice-deployment HTTP/1.1
Host: 127.0.0.1:9517
Authorization: Bearer <key>
X-Adapter: qwen
X-Base-URL: wss://voice.example.com
X-Endpoint: /api-ws/v1/realtime
```

也可以通过 Query 选择协议。例如下面的连接都使用模型名 `my-voice-deployment`，省略自定义地址时使用对应厂商的默认地址。

```text
ws://127.0.0.1:9517/v1/realtime?model=my-voice-deployment&adapter=openai
ws://127.0.0.1:9517/v1/realtime?model=my-voice-deployment&adapter=qwen
ws://127.0.0.1:9517/v1/realtime?model=my-voice-deployment&adapter=glm
ws://127.0.0.1:9517/v1/realtime?model=my-voice-deployment&adapter=doubao
```

| Query | Header | 用途 |
|---|---|---|
| `model` | — | 必填。上游模型名或已配置的别名 |
| `adapter` 或 `channel` | `X-Adapter` | 指定协议，优先级高于模型映射 |
| `base_url` 或 `baseUrl` | `X-Base-URL` | 指定上游地址，支持 `ws`、`wss` 及对应的 HTTP(S) 地址 |
| `endpoint`、`url_path` 或 `urlPath` | `X-Endpoint` | 指定路径，拼接到地址前缀后，避免重复相同路径段 |
| — | `X-Upstream-Api-Key` | 使用自定义地址时单独传入上游原始密钥 |

同一项按表中 Query 从左到右、Header 的顺序选择首个非空值。Query 中的 URL 应进行百分号编码。握手时确定协议和模型，后续事件不能切换连接目标。

未指定协议时，网关先查 [model_mapping.json](../bin/model_mapping.json) 中的 `realtime`，再查 `models` 中的适配器名称。两个分区都没有命中时，提供了自定义地址就走 OpenAI，否则返回 HTTP 404。不支持的协议返回 HTTP 400。显式指定其他协议时，原厂商的别名、地址和音频配置均不会沿用。

## 上游配置与鉴权

| Adapter | 默认上游 | 模型参数 |
|---|---|---|
| [openai](https://developers.openai.com/api/reference/python/resources/realtime/methods/connect) | `wss://api.openai.com/v1/realtime` | Query 中的 `model` |
| [qwen](https://help.aliyun.com/zh/model-studio/omni-realtime-websocket-access) | `wss://dashscope.aliyuncs.com/api-ws/v1/realtime` | Query 中的 `model` |
| [glm](https://docs.bigmodel.cn/cn/guide/models/sound-and-video/glm-realtime) | `wss://open.bigmodel.cn/api/paas/v4/realtime` | `session.update` 中的 `session.model` |
| [doubao](https://docs.volcengine.com/docs/doubao-voice/end-to-end-real-time-voice-full-duplex-version?lang=zh) | `wss://openspeech.bytedance.com/api/v3/duplex/realtime/dialogue` | `session.create` 中的 `session.model` |

- **透传模式**下，`mode.transparent` 为 `true` 或未配置 `bin/env.json`，使用客户端传入的 Bearer 密钥。也支持 `X-Api-Key`。
- **托管模式**下，使用 `bin/env.json` 的 `apiKeys` 校验客户端，按当前活跃连接数从 `adapterKeys` 中选取密钥。OpenAI、千问和 GLM 优先使用 `openai-realtime`、`qwen-realtime`、`glm-realtime`，未设置时复用同名普通厂商配置。豆包语音需要单独配置 `doubao-realtime`，见 [env-example.json](../bin/env-example.json)。密钥类型填写 `bearer`，网关将豆包的密钥写入上游 `X-Api-Key`。
- **请求自定义地址**时，网关仍校验客户端身份，转发凭证优先取 `X-Upstream-Api-Key`，省略时会把客户端密钥发给目标服务器。请只使用可信地址。在托管模式下，建议用独立的上游密钥，或直接把可信上游写入服务端映射。不要在 URL 中传递密钥。

千问 3.8 需要使用业务空间专属域名。以下示例可替换 `realtime` 中该模型的配置，将 `WORKSPACE_ID` 换成实际业务空间 ID。可使用 `names` 设置本地别名，`upstreamModel` 指定上游实际名称。省略 `upstreamModel` 时保留客户端模型名。

```json
{
  "names": ["qwen3.8-omni-flash-realtime", "my-voice-deployment"],
  "adapter": "qwen",
  "baseUrl": "wss://WORKSPACE_ID.cn-beijing.maas.aliyuncs.com",
  "endpoint": "/api-ws/v1/realtime",
  "upstreamModel": "qwen3.8-omni-flash-realtime",
  "inputRate": 16000
}
```

## 会话与音频

1. 客户端等待 `session.created`，发送 `session.update`。例如 `{"type":"session.update","session":{"type":"realtime","output_modalities":["audio"]}}`。如需指定音色，使用对应厂商支持的 `session.audio.output.voice`。
2. 收到 `session.updated` 后，以 `input_audio_buffer.append` 发送 Base64 音频。转换模式下使用单声道、小端序、24 kHz PCM16，每 20 ms 有 960 字节。网关根据配置对输入做流式重采样。
3. 开启服务端 VAD 时连续发送音频。手动模式下将 `session.audio.input.turn_detection` 设为 `null`，说完后发送 `input_audio_buffer.commit` 和 `response.create`。
4. 从 `response.output_audio.delta` 的 `delta` 读取音频，从 `response.output_audio_transcript.delta` 读取字幕。发送 `response.cancel` 可请求中断。收到 `response.done` 后检查 `response.status` 及上游提供的用量。错误通过 `error` 事件返回。

OpenAI 直接透传文本帧。千问与 GLM 适配会话、音频、文本、转录与常用响应事件，支持程度取决于上游模型。[豆包全双工 JSON 协议](https://docs.volcengine.com/docs/doubao-voice/access-must-read?lang=zh) 使用自动判停，`commit` 可提前判停，紧随其后的 `response.create` 不会再次触发回答。网关会按 20 ms 分包、空闲时静音并在音频恢复时取消静音。`doubao-seeduplex` 映射到 `1.2.6.1`，[doubao-seed-realtime-1.0](https://docs.volcengine.com/docs/doubao-voice/seedrealtime?lang=zh) 映射到 `1.3.0.0` 和 `/api/v3/realtime`。

本版本面向 WebSocket 语音会话。豆包适配器暂不支持旧版二进制协议、单条文本提问或单独发起 `response.create`。跨厂商工具调用、视频、WebRTC、SIP 和独立转录会话未做统一转换。

## 使用 dart_openai_sdk 7.1

通过 [dart_openai_sdk 7.1.0](https://pub.dev/packages/dart_openai_sdk/versions/7.1.0) 的 `OpenAIClient.realtime` 连接已启动的网关。`baseUrl` 填写包含 `/v1` 的网关地址，SDK 会追加 `/realtime`。使用 `X-Adapter` 强制指定转换协议，使用 `X-Base-URL` 覆盖厂商地址。

```dart
import 'dart:io';
import 'package:dart_openai_sdk/dart_openai_sdk.dart';

Future<void> main() async {
  final realtime = OpenAIClient(
    baseUrl: 'http://127.0.0.1:9517/v1',
    apiKey: Platform.environment['API_KEY']!,
    additionalHeaders: const {'X-Adapter': 'qwen'},
  ).realtime;
  try {
    final session = await realtime.connect(model: 'qwen3.5-omni-flash-realtime');
    await realtime.updateSession(
      sessionConfig: session.copyWith(
        instructions: '请用中文简短回答。',
        voice: 'Tina',
      ),
    );
    print(realtime.currentSession?.voice);
  } finally {
    await realtime.disconnect();
    realtime.dispose();
  }
}
```

千问、GLM 和豆包会在 `session.created` 和 `session.updated` 的 `session.audio.output.voice` 中返回原始音色字符串。SDK 通过 `session.voice` 读取音色，通过 `copyWith(voice: ...)` 更新音色。OpenAI 连接继续原样转发。GLM 适配器将超过 1024 的输出上限及 `inf` 转为 1024，包含 SDK 默认的 4096。

## 快速验证

先运行 `dart run bin/server.dart`。在另一个终端设置 `API_KEY`，再运行[示例](../example/realtime_smoke.dart)。示例读取进程环境变量。默认仅验证会话创建与更新，可选传入一段短语音文件，验证上行音频和下行字节数。

```sh
export MODEL=qwen3.5-omni-flash-realtime
export ADAPTER=qwen
dart run example/realtime_smoke.dart
dart run example/realtime_smoke.dart input.pcm
```

自定义部署可设置 `GATEWAY_URL`、`BASE_URL`、`REALTIME_ENDPOINT`、`UPSTREAM_API_KEY`。测试使用本地模拟上游，执行 `dart test test/realtime_gateway_test.dart` 无需厂商密钥。
