import 'package:shelf/shelf.dart';

import '../model.dart';

enum RealtimeProvider {
  openai('api.openai.com', '/v1/realtime'),
  qwen('dashscope.aliyuncs.com', '/api-ws/v1/realtime'),
  glm('open.bigmodel.cn', '/api/paas/v4/realtime'),
  doubao('openspeech.bytedance.com', '/api/v3/duplex/realtime/dialogue');

  final String host;
  final String endpoint;
  const RealtimeProvider(this.host, this.endpoint);
}

class RealtimeError implements Exception {
  final int status;
  final String code;
  final String message;

  const RealtimeError(this.status, this.code, this.message);
}

class RealtimeRoute {
  final RealtimeProvider provider;
  final Uri uri;
  final String model;
  final String upstreamModel;
  final bool customBase;
  final int inputRate;

  const RealtimeRoute._(
    this.provider,
    this.uri,
    this.model,
    this.upstreamModel,
    this.customBase,
    this.inputRate,
  );

  static bool matches(Request request) =>
      request.url.path == 'v1/realtime' ||
      request.url.path == 'api/v1/realtime';

  factory RealtimeRoute.resolve(Request request, ModelMapping mapping) {
    final query = request.url.queryParameters;
    String? option(List<String> names, String header) {
      for (final value in [
        for (final name in names) query[name],
        request.headers[header],
      ]) {
        if (value != null && value.trim().isNotEmpty) return value.trim();
      }
      return null;
    }

    final model = query['model']?.trim() ?? '';
    if (model.isEmpty) {
      throw const RealtimeError(400, 'missing_model', 'A model is required.');
    }
    final forced = option(['adapter', 'channel'], 'x-adapter')?.toLowerCase();
    final base = option(['base_url', 'baseUrl'], 'x-base-url');
    final endpoint = option(['endpoint', 'url_path', 'urlPath'], 'x-endpoint');

    // A forced protocol never inherits a different provider's URL or alias.
    final entry = mapping.realtime
        .where(
          (entry) =>
              (forced == null || entry.adapter == forced) &&
              entry.names.contains(model),
        )
        .firstOrNull;
    final name =
        forced ??
        entry?.adapter ??
        mapping.models
            .where((e) => e.names.contains(model))
            .firstOrNull
            ?.adapter ??
        (base != null ? 'openai' : null);
    if (name == null) {
      throw const RealtimeError(
        404,
        'model_not_found',
        'Unknown realtime model. Specify an adapter or base_url.',
      );
    }
    final provider = RealtimeProvider.values
        .where((p) => p.name == name)
        .firstOrNull;
    if (provider == null) {
      throw const RealtimeError(
        400,
        'unsupported_adapter',
        'Supported realtime adapters are openai, qwen, glm and doubao.',
      );
    }
    final upstreamModel = entry?.upstreamModel ?? model;
    final uri = _address(
      base ?? entry?.baseUrl ?? 'wss://${provider.host}',
      endpoint ?? entry?.endpoint ?? provider.endpoint,
      model: switch (provider) {
        RealtimeProvider.openai || RealtimeProvider.qwen => upstreamModel,
        _ => null,
      },
    );
    final inputRate = provider == RealtimeProvider.doubao
        ? 16000
        : entry?.inputRate ?? 24000;
    if (inputRate != 16000 && inputRate != 24000) {
      throw const RealtimeError(
        500,
        'invalid_rate',
        'Invalid realtime input rate.',
      );
    }
    return RealtimeRoute._(
      provider,
      uri,
      model,
      upstreamModel,
      base != null,
      inputRate,
    );
  }

  static Uri _address(String base, String endpoint, {String? model}) {
    final uri = Uri.tryParse(base);
    final path = Uri.tryParse(endpoint);
    if (uri == null ||
        !const {'ws', 'wss', 'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      throw const RealtimeError(
        400,
        'invalid_base_url',
        'Invalid WebSocket base URL.',
      );
    }
    if (path == null ||
        path.hasScheme ||
        path.hasAuthority ||
        path.hasQuery ||
        path.hasFragment ||
        path.pathSegments.isEmpty ||
        endpoint.contains('\\') ||
        endpoint.split('/').contains('..')) {
      throw const RealtimeError(
        400,
        'invalid_endpoint',
        'Endpoint must be a path.',
      );
    }

    // Join by path segments so a version or full endpoint in the base is not repeated.
    final prefix = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    final suffix = path.pathSegments.where((s) => s.isNotEmpty).toList();
    var overlap = suffix.length;
    while (overlap > 0 &&
        (prefix.length < overlap ||
            prefix.skip(prefix.length - overlap).join('/') !=
                suffix.take(overlap).join('/'))) {
      overlap--;
    }
    final parameters = {...uri.queryParameters}..remove('model');
    if (model != null) parameters['model'] = model;
    return Uri(
      scheme: const {'ws', 'http'}.contains(uri.scheme) ? 'ws' : 'wss',
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      pathSegments: [...prefix, ...suffix.skip(overlap)],
      queryParameters: parameters.isEmpty ? null : parameters,
    );
  }
}
