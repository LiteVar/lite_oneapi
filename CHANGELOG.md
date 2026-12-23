## 0.6.1

- Add `LiteOneApiClient.native(...)` for file-free, in-process generation on Dart and Flutter mobile and desktop. Use explicit upstream settings with Chat Completions, OpenAI Responses, and typed Anthropic Messages. Existing Gateway and SDK calls retain their interfaces.
- Add the read-only protocol and provider registry, provider-aware upstream paths, raw JSON and SSE access, request cancellation, deadlines, and structured errors.
- Remove credentials and request payloads from detailed Gateway diagnostics. Native logging is opt-in and leaves application-wide logging untouched.

## 0.6.0

- Upgrade `dart_openai_sdk` to 7.1.0 and implement its public `OpenAIChatBase` interface. Applications using the SDK's removed legacy Completions or Edits types through our exports must migrate to Chat Completions or Responses.
- Preserve Realtime voice names as strings for Qwen, GLM and Doubao. Read the selected voice from `session.voice`.

## 0.5.0

- Add WebSocket forwarding at `/v1/realtime` for OpenAI, Qwen Omni, GLM and Doubao Voice. Select a protocol independently of the deployment name using `adapter` or `X-Adapter`.

## 0.4.4

- Assemble streamed DeepSeek tool calls within a shared buffer limit. Validate the entire batch before forwarding it so malformed or truncated calls never reach the client.
- Let embedded apps opt in to SSE progress comments while DeepSeek buffers native and DSML tool arguments.

## 0.4.3

- Restore double-bar DeepSeek DSML tool calls and legacy self-closing string parameters. Keep partial markers out of assistant content when they span SSE events.
- Count legacy self-closing string values against the parameter buffer budget while retaining the tag length limit for markup.

## 0.4.2

- Preserve DeepSeek DSML format errors in embedded apps without `bin/config.json` by sending diagnostics through the host application's Dart logger.

## 0.4.1

- Convert complete DeepSeek DSML calls for declared functions into standard OpenAI tool calls in streaming and JSON Chat Completions responses.
- Report malformed or mixed DSML responses with `deepseek_dsml_format_error` and suppress their tool calls while preserving the `length` finish reason.

## 0.4.0

- Add OpenRouter-compatible image and video generation endpoints with model discovery, video job polling, and downloads.
- Add an OpenMusic gateway for cloud and local music backends with persistent tasks, idempotent submission, and audio downloads.
- Keep DeepSeek Chat Completions on stable endpoints and return clear errors for beta-only options.
- Ignore thinking aliases for OpenAI models without a reasoning switch while passing through explicit `reasoning_effort`.

## 0.3.3

- Ignore thinking-off controls for OpenAI-compatible models that do not expose a reasoning switch.

## 0.3.2

- Add separate Dart client entry points for Responses and Anthropic Messages, including streaming events that retain their upstream event names.
- Add a focused `lite_oneapi_client.dart` export for SDK consumers.

## 0.3.1

- Update `dart_openai_sdk` to 6.2.0.

## 0.3.0

- Require Dart SDK 3.12 or newer and refresh runtime and development dependencies.
- Add independent OpenAI Responses and Anthropic Messages endpoints with provider-specific adapters.
- Add Anthropic's OpenAI SDK-compatible Chat Completions endpoint.
- Organize adapters by protocol, with provider implementations under each protocol.
- Normalize OpenAI reasoning controls across provider-specific thinking APIs.
- Align provider Chat Completions fields, error handling, and authentication headers.
- Refresh model mappings and support fractional penalties in request schemas and the SDK.
- Add Doubao Ark Seed and Hunyuan TokenHub Chat Completions adapters.
- Preserve Doubao encrypted reasoning fields and normalize provider reasoning levels.

## 0.2.4

- Fix windows permission issues for log file creation

## 0.2.3

- Fix UTF-8 decoding when multibyte characters span streaming response chunks.

## 0.2.2

- fix logging performance issue on windows

## 0.2.1

- fixed adapter url endpoint issue

## 0.2.0

- Add provider adapters for DeepSeek, Qwen, MiniMax, GLM, Kimi, and MiMo.
- Support custom `base_url` and explicit `adapter` routing overrides.
- Extract reusable core gateway service and add Dart SDK facade support.
- Improve reasoning/thinking compatibility for DeepSeek and MiniMax.
- Add request and streaming normalization patches for provider compatibility.

## 0.1.0

- Initial version.
