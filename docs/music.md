# OpenMusic 音乐生成

OpenMusic SDK 的服务地址指向网关，例如 `http://localhost:9517`。
所有音乐接口都使用 `Authorization: Bearer <token>`。请求中的 `model`
使用模型列表返回的 ID。查询单个模型时，SDK 会把完整 ID 编码成一个路径段。
[OpenMusic v1 规范与 SDK](https://github.com/LiteVar/openmusic)

## 配置

把 [bin/music-example.json](../bin/music-example.json) 复制为
`bin/music.json`，填写所用模型的 `baseUrl` 和 `upstreamModel`，
可通过 `"enabled": false` 停用某个模型。也可以用
`LITE_ONEAPI_MUSIC_CONFIG` 指向配置文件。容器部署可将配置文件和
`jobDirectory` 挂载到持久化卷。

| `adapter` | 能力与上游 |
| --- | --- |
| `minimax` | 支持提示词生成、指定歌词和纯音乐。音频格式、采样率和码率映射到 `audio_setting`。MiniMax 直连接口需要已有音乐 API 权限的账号。 [MiniMax API](https://platform.minimax.io/docs/api-reference/music-generation) · [权限说明](https://platform.minimax.io/docs/guides/music-generation) |
| `elevenlabs` | 支持提示词、指定时长和纯音乐，通过 `xi-api-key` 认证并接收 MP3。 [ElevenLabs Compose Music API](https://elevenlabs.io/docs/api-reference/music/compose) |
| `mureka` | `mureka/mureka-9.5` 支持提示词成歌、指定歌词成歌和纯音乐，输出 MP3 或 WAV。可指定 120–300 秒，一次 1–3 条音轨，省略 `n` 时网关请求 1 条。 [Mureka API](https://platform.mureka.ai/docs/) · [时长说明](https://platform.mureka.ai/docs/en/changelog.html) |
| `lyria` | `google/lyria-3.5` 通过 Gemini Interactions API 生成整曲，输出 MP3 或 WAV。歌词、纯音乐、时长、节拍和调性通过提示词引导。 [Gemini 音乐生成 API](https://aistudio.google.com/docs/music-generation) |
| `acestep` | 使用 ACE-Step 1.5 原生 REST API，支持歌词、纯音乐、节拍、调性、时长、种子、单次最多两轨，以及一份风格参考音频。请将 `baseUrl` 设为网关可访问的 ACE-Step 地址。 [ACE-Step REST API](https://github.com/ace-step/ACE-Step-1.5/blob/main/docs/en/API.md) |
| `minimax-local` | `local/minimax-music-3` 走 SGLang-Omni 的 `/v1/audio/speech`。传入风格提示词和歌词，或用 `instrumental: true` 引导生成纯音乐。输出 WAV。 [SGLang-Omni MiniMax Music 3](https://sgl-project.github.io/sglang-omni/cookbook/minimax_music3.html) |
| `stable-audio-3` | `local/stable-audio-3-small-music` 用于文本生成配乐，可指定 1–120 秒和种子，默认 30 秒，输出 WAV。Small-Music 可在 CPU 上运行。 [Stable Audio 3](https://github.com/Stability-AI/stable-audio-3) |
| `yue2` | `local/yue2-3b` 通过 audio.cpp 接收风格描述、可选歌词和种子，输出 WAV。可用 `provider.options.yue2.cot` 选择 `off`、`melody` 或 `full`。 [YuE2 接口示例](https://github.com/0xShug0/audio.cpp/blob/main/examples/server/README.md#yue2-main-model-plus-vae) |
| `magenta-rt2` | `local/magenta-realtime-2` 通过 audio.cpp 从提示词生成整段纯音乐，支持时长和种子，输出 WAV。 [Magenta RealTime 2 接口参数](https://github.com/0xShug0/audio.cpp/blob/main/docs/models/magenta_realtime_2.md) |

托管模式在 `bin/env.json` 中用 `apiKeys` 校验客户端 token，通过
`adapterKeys` 读取上游 key，默认键名与 `adapter` 一致，可按模型设置
`keyName`。音乐上游的 key 条目在配置中使用 `type: bearer`。Lyria
适配器会把对应的 Gemini API key 写入 `x-goog-api-key`。透明模式下，
网关用客户端 token 调用需要鉴权的上游。本地服务默认无需上游 key，
需要 Bearer 认证的本地实例可设置 `"authenticated": true`。

YuE2-3B 和 Magenta RealTime 2 使用 audio.cpp 的
`POST /v1/tasks/run` 整段生成接口。把 `baseUrl` 指向已有的
audio.cpp 服务，`upstreamModel` 填上游 `GET /v1/models` 返回的 ID。
OpenMusic 任务完成后可通过 `audio_url` 下载 WAV。
[audio.cpp HTTP API](https://github.com/0xShug0/audio.cpp/blob/main/app/server/api.md)

## 启动本地上游

MiniMax Music 3 使用 SGLang-Omni 提供的服务。启动后默认对应示例配置中的
`http://127.0.0.1:8000`。歌词中的段落标记单独成行。
`provider.options.minimax-local.max_new_tokens` 可以限制音频帧数，
每秒 25 帧，例如 750 帧最多 30 秒，歌曲可提前结束。
[SGLang-Omni 安装指南](https://sgl-project.github.io/sglang-omni/get_started/installation.html) · [模型调用说明](https://sgl-project.github.io/sglang-omni/cookbook/minimax_music3.html)

```sh
sgl-omni serve --model-path MiniMaxAI/MiniMax-Music3 --port 8000
```

Stable Audio 3 使用仓库内的 [HTTP 启动脚本](../example/stable_audio_3_server.py)。
脚本在 Stability AI 的 Python 环境中加载 Small-Music，默认监听
`http://127.0.0.1:8002`，每次运行一条推理任务。权重及依赖由上游环境管理。
[Stable Audio 3 安装与权重](https://github.com/Stability-AI/stable-audio-3)

```sh
# 从 lite_oneapi 根目录启动
LITE_ONEAPI_DIR="$PWD"
cd /path/to/stable-audio-3
uv sync
uv run python "$LITE_ONEAPI_DIR/example/stable_audio_3_server.py" --device cpu
```

## 生成与下载

| 方法 | 路径 | 用途 |
| --- | --- | --- |
| GET | `/v1/music/models` | 列出模型与能力 |
| GET | `/v1/music/models/{model_id}` | 查询指定模型，例如 `local%2Facestep-v15-turbo` |
| POST | `/v1/music` | 提交任务，返回 `202` 和 `Location` |
| GET | `/v1/music` | 查看当前 token 的历史任务，支持 `limit` 和 `cursor` |
| GET | `/v1/music/{id}` | 查询任务状态和音轨 |
| GET | `/v1/music/{id}/content` | 下载原始音频，多音轨时需要 `track_id` |
| POST | `/v1/music/{id}/cancel` | 当前上游对运行中的任务返回 `cancellation_unsupported` |
| DELETE | `/v1/music/{id}` | 删除已结束的任务及网关保存的音频 |

同样支持 `/api/v1/music` 前缀。以模型返回的 `capabilities` 和
`provider_options` 为准。标为 `prompt` 的控制由模型按提示词理解。
Mureka 提示词成歌接受最多 2000 字，指定歌词和纯音乐模式中的提示词最多
1024 字。ACE-Step 的 `input_references` 接受
`role: "style"` 的 WAV 或 MP3 base64 数据 URL（解码后最多 8 MiB）。
ACE-Step 可通过 `provider.options.acestep` 使用列出的推理选项。
当前模型的 `webhooks` 为 `false`，客户端可轮询任务状态。

以本地 ACE-Step 生成一条纯音乐为例。

```sh
BASE=http://localhost:9517
TOKEN=your-gateway-token

curl -sS "$BASE/v1/music/models" -H "Authorization: Bearer $TOKEN"

curl -sS -i "$BASE/v1/music" \
  -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  -H 'Idempotency-Key: piano-demo-001' \
  -d '{"model":"local/acestep-v15-turbo","prompt":"Slow ambient piano with warm strings","instrumental":true,"duration":30,"output_format":"wav"}'

# 用 POST 返回的 Location 替换 TASK。完成后可用音轨的 audio_url 下载。
TASK=/v1/music/music_replace_with_task_id
curl -sS "$BASE$TASK" -H "Authorization: Bearer $TOKEN"
curl --fail -sS "$BASE$TASK/content" -H "Authorization: Bearer $TOKEN" -o track.wav
```

## 任务存储

任务和完成的音轨保存在 `jobDirectory`，默认是配置文件旁的
`music-jobs`。每个目录供一个网关进程使用。活跃任务在网关重启后会标为
`generation_interrupted`，已完成任务仍可查询和下载。每个音轨上限
72 MiB。网关默认同时执行 8 个任务，可通过 `maxConcurrentTasks` 调整，
托管模式下还受上游密钥池容量限制。

`Idempotency-Key` 以客户端 token 为作用域，在任务存储的生命周期内
保留。同一个 key 和 JSON 请求返回原任务及其当前状态。使用同一个 key
提交不同请求返回 `409 idempotency_conflict`。任务删除后，相同请求重放
返回 `404 task_not_found`。
