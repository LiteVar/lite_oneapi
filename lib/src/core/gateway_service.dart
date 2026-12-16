import 'dart:convert';

import 'package:lite_oneapi/src/adapters/adapter.dart';
import 'package:lite_oneapi/src/adapters/chat_completions/request.dart';
import 'package:lite_oneapi/src/adapters/exception.dart';
import 'package:lite_oneapi/src/adapters/model.dart';
import 'package:lite_oneapi/src/adapters/messages/request.dart';
import 'package:lite_oneapi/src/adapters/responses/request.dart';
import 'package:lite_oneapi/src/define.dart';
import 'package:lite_oneapi/src/api/meta.dart';
import 'package:lite_oneapi/src/config.dart';
import 'package:lite_oneapi/src/model.dart';
import 'package:lite_oneapi/src/media/gateway.dart';
import 'package:lite_oneapi/src/media/route.dart';
import 'package:lite_oneapi/src/music/gateway.dart';
import 'package:lite_oneapi/src/music/route.dart';
import 'package:lite_oneapi/src/realtime/gateway.dart';
import 'package:lite_oneapi/src/realtime/route.dart';
import 'package:lite_oneapi/src/utils/pool.dart';
import 'package:lite_oneapi/src/utils/logger.dart';
import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';

class PreparedGatewayRequest {
  final LLMAdapter adapter;
  final Meta meta;

  const PreparedGatewayRequest({
    required this.adapter,
    required this.meta,
  });
}

class LiteOneApiGatewayService {
  final MediaGateway? mediaGateway;
  final MusicGateway? musicGateway;
  final RealtimeGateway? realtimeGateway;

  LiteOneApiGatewayService({
    this.mediaGateway,
    this.musicGateway,
    this.realtimeGateway,
  });

  Future<Response> handleHttp(Request request) async {
    if (RealtimeRoute.matches(request)) {
      return (realtimeGateway ?? configuredRealtimeGateway).handle(request);
    }
    final musicRoute = MusicRoute.fromRequest(request);
    if (musicRoute != null) {
      return (musicGateway ?? configuredMusicGateway).handle(request, musicRoute);
    }
    final mediaRoute = MediaRoute.fromRequest(request);
    if (mediaRoute != null) {
      return (mediaGateway ?? configuredMediaGateway).handle(request, mediaRoute);
    }
    final String payload = await request.readAsString();
    logger.log(LogModule.api, "Request handle",
        detail: payload, level: Level.FINEST);

    return handleJsonRequest(
      payload: payload,
      requestPath: request.url.path,
      requestHeaders: request.headers,
      method: request.method,
    );
  }

  Future<Response> handleJsonRequest({
    required String payload,
    required String requestPath,
    required Map<String, String> requestHeaders,
    String method = "POST",
  }) async {
    try {
      final PreparedGatewayRequest prepared = prepareRequest(
        payload: payload,
        requestPath: requestPath,
        requestHeaders: requestHeaders,
      );
      return await prepared.adapter.doRequest(
        _buildLocalRequest(
          payload: payload,
          requestPath: requestPath,
          requestHeaders: requestHeaders,
          method: method,
        ),
        prepared.meta,
      );
    } on AdapterNotFoundException catch (e) {
      return _errorResponse(
        404,
        e.message,
        type: 'invalid_request_error',
        code: 'model_not_found',
        requestPath: requestPath,
      );
    } on UnsupportedRequestException catch (e) {
      return _errorResponse(
        400,
        e.message,
        type: 'invalid_request_error',
        code: 'invalid_request',
        requestPath: requestPath,
      );
    } on FormatException catch (e) {
      return _errorResponse(
        400,
        'Invalid JSON request: ${e.message}',
        type: 'invalid_request_error',
        code: 'invalid_json',
        requestPath: requestPath,
      );
    } on PoolExhaustedException catch (e) {
      return _errorResponse(
        500,
        'Adapter API key pool is exhausted: ${e.toString()}',
        type: 'server_error',
        code: 'api_key_pool_error',
        requestPath: requestPath,
      );
    }
  }

  Response _errorResponse(
    int statusCode,
    String message, {
    required String type,
    required String code,
    required String requestPath,
  }) {
    final bool anthropicMessages = getByPath(
            requestPath.startsWith('/') ? requestPath : '/$requestPath') ==
        RelayMode.Messages;
    final Map<String, dynamic> error = anthropicMessages
        ? {
            'type': 'error',
            'error': {'type': type, 'message': message},
          }
        : {
            'error': {
              'message': message,
              'type': type,
              'code': code,
            },
          };
    return Response(
      statusCode,
      body: jsonEncode(error),
      headers: {'content-type': 'application/json'},
    );
  }

  Request _buildLocalRequest({
    required String payload,
    required String requestPath,
    required Map<String, String> requestHeaders,
    required String method,
  }) {
    final String normalizedPath =
        requestPath.startsWith("/") ? requestPath : "/$requestPath";
    final Uri uri = Uri.parse("http://localhost$normalizedPath");
    return Request(
      method,
      uri,
      body: payload,
      headers: requestHeaders,
    );
  }

  PreparedGatewayRequest prepareRequest({
    required String payload,
    required String requestPath,
    required Map<String, String> requestHeaders,
  }) {
    final dynamic decoded = jsonDecode(payload);
    if (decoded is! Map) {
      throw UnsupportedRequestException(
          'The request body must be a JSON object.');
    }
    final Map<String, dynamic> data = Map<String, dynamic>.from(decoded);
    final String? customBaseUrl = _readString(data, ["base_url", "baseUrl"]);
    final String? customAdapter = _readString(data, ["adapter", "channel"]);
    final String? endpoint =
        _readString(data, ["endpoint", "url_path", "urlPath"]);
    final dynamic rawModel = data['model'];
    if (rawModel == null) {
      throw UnsupportedRequestException('`model` is required.');
    }
    if (rawModel is! String || rawModel.isEmpty) {
      throw UnsupportedRequestException('`model` must be a non-empty string.');
    }
    final String model = rawModel;
    logger.log(LogModule.api, "Request handle", detail: "model: $model");

    final String normalizedRequestPath =
        requestPath.startsWith('/') ? requestPath : '/$requestPath';
    final RelayMode relayMode = getByPath(normalizedRequestPath);
    final Map<String, dynamic> protocolRequest = switch (relayMode) {
      RelayMode.ChatCompletions =>
        ChatCompletionsRequest.fromJson(data).toJson(),
      RelayMode.Responses => ResponsesRequest.fromJson(data).toJson(),
      RelayMode.Messages => MessagesRequest.fromJson(data).toJson(),
      _ => Map<String, dynamic>.from(data),
    };
    final Map<String, dynamic> requestData =
        _sanitizeRequestData(protocolRequest);

    final dynamic rawStream = data['stream'];
    if (rawStream != null && rawStream is! bool) {
      throw UnsupportedRequestException('`stream` must be a boolean.');
    }

    Meta meta = Meta(
      model: model,
      isStream: rawStream ?? false,
      requestBody: jsonEncode(requestData),
    );

    final ModelInfo? mappedModelInfo = _selectModel(model);
    final ModelInfo? modelInfo =
        _resolveModelInfo(model, mappedModelInfo, customBaseUrl, customAdapter);
    if (modelInfo == null) {
      throw AdapterNotFoundException(model);
    }
    meta = initModelInfo(
      meta,
      modelInfo,
      isCustomBaseUrl: customBaseUrl != null,
      endpoint: endpoint,
    );
    meta = initUseOriginalAuthorization(meta, customBaseUrl != null);

    meta = initRelayMode(meta, requestPath);

    final Map<String, LLMAdapter> adapterMapper = switch (meta.mode) {
      RelayMode.Responses => responsesAdapterMapper,
      RelayMode.Messages => messagesAdapterMapper,
      _ => channelAdapterMapper,
    };
    final LLMAdapter? adapter = adapterMapper[modelInfo.adapter];
    if (adapter == null) {
      throw UnsupportedRequestException(
        'Adapter `${modelInfo.adapter}` does not support the requested API endpoint.',
      );
    }

    final String originalApiKeyWithBearer = meta.mode == RelayMode.Messages
        ? _readHeader(requestHeaders, 'x-api-key') ??
            _readHeader(requestHeaders, 'authorization') ??
            ''
        : _readHeader(requestHeaders, 'authorization') ?? '';
    meta = initOriginalApiKeyWithBearer(meta, originalApiKeyWithBearer);
    if (adapterKeyPools != null && meta.useOriginalAuthorization != true) {
      final IndexItem<ApiKey> indexApiKey =
          adapterKeyPools![meta.adapterName]!.fetch();
      meta = initIndexApiKey(meta, indexApiKey);
    }
    adapter.init(meta);

    return PreparedGatewayRequest(
      adapter: adapter,
      meta: meta,
    );
  }

  ModelInfo? _selectModel(String model) {
    final List<LLMModel> models = modelMapping.models;
    for (final LLMModel llmModel in models) {
      for (final String name in llmModel.names) {
        if (name == model) {
          return ModelInfo(
              name: name, adapter: llmModel.adapter, baseUrl: llmModel.baseUrl);
        }
      }
    }
    if (model.toLowerCase().startsWith('claude-')) {
      return ModelInfo(
        name: model,
        adapter: 'anthropic',
        baseUrl: 'https://api.anthropic.com/v1',
      );
    }
    return null;
  }

  String? _readHeader(Map<String, String> headers, String name) {
    for (final MapEntry<String, String> entry in headers.entries) {
      if (entry.key.toLowerCase() == name.toLowerCase()) return entry.value;
    }
    return null;
  }

  ModelInfo? _resolveModelInfo(String model, ModelInfo? mappedModelInfo,
      String? customBaseUrl, String? customAdapter) {
    if (customBaseUrl == null && customAdapter == null) {
      return mappedModelInfo;
    }

    String adapterName;
    if (customAdapter != null) {
      adapterName = customAdapter.toLowerCase();
    } else if (mappedModelInfo != null) {
      adapterName = mappedModelInfo.adapter;
    } else {
      adapterName = "openai";
    }

    if (!channelAdapterMapper.containsKey(adapterName)) {
      throw UnsupportedRequestException(
          "Adapter `$adapterName` is not supported.");
    }

    final String resolvedBaseUrl =
        customBaseUrl ?? mappedModelInfo?.baseUrl ?? "";
    if (resolvedBaseUrl.isEmpty) {
      throw UnsupportedRequestException(
          "A valid `base_url` or mapped provider base URL is required for adapter `$adapterName`.");
    }

    return ModelInfo(
      name: model,
      adapter: adapterName,
      baseUrl: resolvedBaseUrl,
    );
  }

  String? _readString(Map<String, dynamic> data, List<String> keys) {
    for (final String key in keys) {
      final dynamic value = data[key];
      if (value is String && value.isNotEmpty) {
        return value;
      }
    }
    return null;
  }

  Map<String, dynamic> _sanitizeRequestData(Map<String, dynamic> data) {
    final Map<String, dynamic> requestData = Map<String, dynamic>.from(data);
    requestData.remove("base_url");
    requestData.remove("baseUrl");
    requestData.remove("adapter");
    requestData.remove("channel");
    requestData.remove("endpoint");
    requestData.remove("url_path");
    requestData.remove("urlPath");
    return requestData;
  }
}
