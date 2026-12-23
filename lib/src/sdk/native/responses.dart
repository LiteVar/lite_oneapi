import 'package:dart_openai_sdk/dart_openai_sdk.dart' show OpenAiResponse;

import '../registry.dart';
import '../streaming/sse_event.dart';
import 'gateway.dart';

/// OpenAI Responses generation using the Dart OpenAI SDK's argument style.
class LiteOneApiNativeResponses {
  final NativeGatewayService _gateway;
  LiteOneApiNativeResponses(this._gateway);

  Future<OpenAiResponse> create({
    required String model,
    required Object? input,
    bool? background,
    Object? conversation,
    List<String>? include,
    Object? instructions,
    int? maxOutputTokens,
    int? maxToolCalls,
    Map<String, dynamic>? metadata,
    bool? parallelToolCalls,
    String? previousResponseId,
    Object? prompt,
    String? promptCacheKey,
    Object? reasoning,
    String? safetyIdentifier,
    String? serviceTier,
    bool? store,
    num? temperature,
    Object? text,
    Object? toolChoice,
    List<Object?>? tools,
    int? topLogprobs,
    num? topP,
    String? truncation,
    Map<String, dynamic>? extraBody,
  }) => _gateway.readJson(
    LiteOneApiProtocol.responses,
    () => {
      ...?extraBody,
      'model': model,
      'input': input,
      'background': ?background,
      'conversation': ?conversation,
      'include': ?include,
      'instructions': ?instructions,
      'max_output_tokens': ?maxOutputTokens,
      'max_tool_calls': ?maxToolCalls,
      'metadata': ?metadata,
      'parallel_tool_calls': ?parallelToolCalls,
      'previous_response_id': ?previousResponseId,
      'prompt': ?prompt,
      'prompt_cache_key': ?promptCacheKey,
      'reasoning': ?reasoning,
      'safety_identifier': ?safetyIdentifier,
      'service_tier': ?serviceTier,
      'store': ?store,
      'temperature': ?temperature,
      'text': ?text,
      'tool_choice': ?toolChoice,
      'tools': ?tools,
      'top_logprobs': ?topLogprobs,
      'top_p': ?topP,
      'truncation': ?truncation,
    },
    OpenAiResponse.fromMap,
  );

  Stream<Map<String, dynamic>> createStream({
    required String model,
    required Object? input,
    Object? conversation,
    List<String>? include,
    Object? instructions,
    int? maxOutputTokens,
    int? maxToolCalls,
    Map<String, dynamic>? metadata,
    bool? parallelToolCalls,
    String? previousResponseId,
    Object? prompt,
    String? promptCacheKey,
    Object? reasoning,
    String? safetyIdentifier,
    String? serviceTier,
    bool? store,
    num? temperature,
    Object? text,
    Object? toolChoice,
    List<Object?>? tools,
    int? topLogprobs,
    num? topP,
    String? truncation,
    Map<String, dynamic>? extraBody,
  }) => _gateway.readEvents(
    LiteOneApiProtocol.responses,
    () => {
      ...?extraBody,
      'model': model,
      'input': input,
      'conversation': ?conversation,
      'include': ?include,
      'instructions': ?instructions,
      'max_output_tokens': ?maxOutputTokens,
      'max_tool_calls': ?maxToolCalls,
      'metadata': ?metadata,
      'parallel_tool_calls': ?parallelToolCalls,
      'previous_response_id': ?previousResponseId,
      'prompt': ?prompt,
      'prompt_cache_key': ?promptCacheKey,
      'reasoning': ?reasoning,
      'safety_identifier': ?safetyIdentifier,
      'service_tier': ?serviceTier,
      'store': ?store,
      'temperature': ?temperature,
      'text': ?text,
      'tool_choice': ?toolChoice,
      'tools': ?tools,
      'top_logprobs': ?topLogprobs,
      'top_p': ?topP,
      'truncation': ?truncation,
    },
    (event, _) => {'type': ?event.eventName, ...event.data},
  );

  Future<Map<String, dynamic>> createRaw(Map<String, dynamic> request) =>
      _gateway.readJson(
        LiteOneApiProtocol.responses,
        () => request,
        (json) => json,
      );

  Stream<LiteOneApiSseEvent> createRawStream(Map<String, dynamic> request) =>
      _gateway.readEvents(
        LiteOneApiProtocol.responses,
        () => request,
        (event, _) => event,
      );
}
