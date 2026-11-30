# Image and video generation

The HTTP gateway accepts OpenRouter media requests and sends them to the
upstream configured for the requested model. Use the gateway's model IDs from
the catalog in client requests.

| Method and path | Purpose |
| --- | --- |
| `GET /api/v1/images/models` | List configured image models and their parameters |
| `GET /api/v1/images/models/{author}/{slug}/endpoints` | Inspect a model's provider and capabilities |
| `POST /api/v1/images` | Generate images with a buffered response |
| `GET /api/v1/videos/models` | List configured video models and their capabilities |
| `POST /api/v1/videos` | Submit a video generation job |
| `GET /api/v1/videos/{id}` | Query a job using its gateway ID |
| `GET /api/v1/videos/{id}/content?index=0` | Download a completed output as a byte stream |

The media routes also accept the `/v1` prefix. Send a Bearer token for generation,
video status, and video downloads. Use `stream: false` for images and poll video
jobs with `polling_url`. See
[OpenRouter's image guide](https://openrouter.ai/docs/guides/overview/multimodal/image-generation)
and [video guide](https://openrouter.ai/docs/guides/overview/multimodal/video-generation).

## Configure cloud providers

1. Copy [`bin/media-example.json`](../bin/media-example.json) to `bin/media.json`.
   Alternatively, set `LITE_ONEAPI_MEDIA_CONFIG` to the path of your configuration
   file. Each entry maps a client-facing `id` to an `adapter`, `upstreamModel`, and
   `baseUrl`. Set `enabled: false` on entries you want to hide.
2. Replace the example Alibaba workspace host with your Model Studio workspace
   host. Set other hosts or model IDs for your region and account as needed.
   `baseUrl` is the server origin or mounting prefix. Adapters append their
   native API paths.
3. In managed mode, put the client keys in `apiKeys` and the upstream keys in
   `adapterKeys` in `bin/env.json`. Use `type: "bearer"` with the raw key value,
   including for Vidu. The Vidu adapter sends its native `Token` scheme. An
   optional model `keyName` selects a separate key pool. In transparent mode,
   clients send the upstream provider's key.
4. Start the gateway with `dart run bin/server.dart`.

| Adapter key | Image upstream | Video upstream |
| --- | --- | --- |
| `doubao` | [Seedream 5.5](https://docs.volcengine.com/docs/ark/image-generation-tutorial?lang=en) | [Seedance 2.5](https://docs.volcengine.com/docs/ark/create-video-generation-task-api?lang=zh) |
| `qwen` | [Qwen Image 3.0 Pro](https://www.alibabacloud.com/help/en/model-studio/qwen-image-generation-and-editing-api-reference) | [Wan 3.0 Video](https://www.alibabacloud.com/help/en/model-studio/wan3-video-generation-api-reference/) |
| `agnes` | [Agnes Image 2.5 Flash](https://wiki.agnes-ai.com/zh-Hans/docs/agnes-image-25-flash) | [Agnes Video 2.5](https://wiki.agnes-ai.com/zh-Hans/docs/agnes-video-25) |
| `kling` | [Kling Image 4.0](https://kling.ai/document-api/api/image/4-0/image-generation) | [Kling Video 4.0](https://kling.ai/document-api/api/video/4-0) |
| `vidu` | [Vidu Q2 Image](https://platform.vidu.com/docs/api-reference/image-generation) | [Vidu Q3 Pro](https://platform.vidu.com/docs/api-reference/video-models/vidu-q3/text-to-video) |
| `minimax` | [MiniMax H3 Image](https://platform.minimax.io/docs/api-reference/image-generation-h3-generations) | [MiniMax H3, Video V2](https://platform.minimax.io/docs/api-reference/video-generation-v2-create) |

The catalog advertises the parameters each gateway model accepts. Images default
to `data[].b64_json`. Set `response_format: "url"` to use an upstream URL when
available. Private workflow outputs and inline images are returned as Base64.
Image tasks from asynchronous upstreams are polled within the image request.

Provider adapters live in [adapters/images](../lib/src/adapters/images) and
[adapters/videos](../lib/src/adapters/videos). Both protocols use the common
provider clients in [adapters/media](../lib/src/adapters/media).

## Configure local providers

The gateway calls the inference service at the configured `baseUrl`. Start the
appropriate runtime and enable the corresponding example entry.

- **Local Qwen Image and Local MiniMax H3** use local ComfyUI API workflows. Load
  the model and dependencies in ComfyUI and export the runnable graph in API
  format. [Qwen Image](https://github.com/QwenLM/Qwen-Image) ·
  [MiniMax H3](https://github.com/MiniMax-AI/MiniMax-H3)
- **ComfyUI** accepts an image or video workflow per configured model. Set
  `settings.workflowFile` to the API JSON file, relative to the media
  configuration, or set `settings.workflow` to the node map. Bind `prompt` and
  each exposed parameter via `settings.inputs`. A value such as `"6.text"`
  addresses input `text` on node `6`. Replace the example IDs with the real IDs
  in your export. Set `settings.outputNodes` to the save nodes that produce the
  requested media. For image dimensions, bind `width` and `height`. For image
  references, bind `reference_1`, `reference_2`, and so on, or use `first_frame`
  and `last_frame` for video frames. Reference uploads accept image data URLs
  and URLs from hosts listed in `settings.referenceHosts`.
  [ComfyUI server API](https://docs.comfy.org/development/comfyui-server/comms_routes)
- **Local Bonsai Image** uses PrismML Image Studio's `POST /generate` endpoint.
  Point `baseUrl` to the running backend and set `upstreamModel` to its configured
  backend name, such as `bonsai-ternary-mlx`.
  [PrismML Image Studio backend](https://github.com/PrismML-Eng/image-studio/blob/main/docs/backend.md)

Only the inbound gateway token is needed for local calls. The video job store
defaults to `media-jobs` next to the media configuration. Set `jobDirectory` to
a writable persistent directory or mount it as a volume in a container. Use the
same client token for submission, status and download. Completed media remains
available for the lifetime of the upstream artifact.

## Example requests

Set `GATEWAY_KEY` to the Bearer token for your gateway or upstream.

```sh
gateway=http://127.0.0.1:9517

curl -fsS "$gateway/api/v1/images" \
  -H "Authorization: Bearer $GATEWAY_KEY" \
  -H 'Content-Type: application/json' \
  -d '{"model":"bytedance-seed/seedream-5.5","prompt":"A paper boat on a pond","response_format":"url"}'

curl -fsS "$gateway/api/v1/videos" \
  -H "Authorization: Bearer $GATEWAY_KEY" \
  -H 'Content-Type: application/json' \
  -d '{"model":"bytedance-seed/seedance-2.5","prompt":"A paper boat drifts across a pond","duration":5,"resolution":"720p","aspect_ratio":"16:9"}'
```

Use the returned `polling_url` with the same token. When `status` is `completed`,
download the output using `unsigned_urls[0]` or
`GET /api/v1/videos/{id}/content?index=0`.
