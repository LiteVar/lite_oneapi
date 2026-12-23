import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';

import '../../adapters/exception.dart';
import '../../adapters/text_registry.dart';
import '../../api/meta.dart';
import '../../core/gateway_service.dart';
import '../../core/text_request.dart';
import '../../define.dart';
import '../config/client_config.dart';
import '../mapper/error_mapper.dart';
import '../registry.dart';
import '../streaming/sse_event.dart';
import '../streaming/sse_event_mapper.dart';
import 'cancel_token.dart';
import 'diagnostics.dart';
import 'exception.dart';
import 'request_operation.dart';
import 'target.dart';

/// A Gateway-service bridge for the existing typed Chat API. Native calls use
/// only this service's explicit configuration and request-owned HTTP clients.
class NativeGatewayService extends LiteOneApiGatewayService {
  final _NativeClientState _state;
  final LiteOneApiCancelToken? _cancelToken;
  final Duration? _timeout;

  NativeGatewayService(
    LiteOneApiClientConfig config, {
    Duration? timeout,
    LiteOneApiLogHandler? onLog,
  }) : this._(_NativeClientState(config, onLog), null, timeout);

  NativeGatewayService._(this._state, this._cancelToken, this._timeout) {
    if (_timeout != null && _timeout <= Duration.zero) {
      throw LiteOneApiException(
        LiteOneApiErrorKind.configuration,
        'timeout must be positive.',
      );
    }
  }

  LiteOneApiClientConfig get config => _state.config;

  NativeGatewayService withRequestOptions({
    LiteOneApiCancelToken? cancelToken,
    Duration? timeout,
  }) => NativeGatewayService._(
    _state,
    cancelToken ?? _cancelToken,
    timeout ?? _timeout,
  );

  void close() {
    _state.closed = true;
    for (final request in _state.active.toList()) {
      request.abort(
        LiteOneApiErrorKind.closed,
        'The Native client was closed.',
      );
    }
  }

  Future<T> readJson<T>(
    LiteOneApiProtocol protocol,
    Map<String, dynamic> Function() body,
    T Function(Map<String, dynamic>) decode,
  ) async {
    final operation = _start();
    try {
      final response = await _send(operation, protocol, body(), stream: false);
      final json = jsonDecode(await utf8.decoder.bind(response.read()).join());
      if (json is! Map<String, dynamic>) {
        throw const FormatException('Expected a JSON response object.');
      }
      if (response.statusCode >= 400 ||
          LiteOneApiErrorMapper.hasBusinessError(json)) {
        throw operation.failure(
          _upstreamErrorKind(response.statusCode, json),
          _upstreamMessage(json, operation),
        );
      }
      operation.checkCancellation();
      return decode(json);
    } catch (error) {
      throw _failure(operation, error);
    } finally {
      operation.finish();
    }
  }

  Stream<T> readEvents<T>(
    LiteOneApiProtocol protocol,
    Map<String, dynamic> Function() body,
    T Function(LiteOneApiSseEvent event, int statusCode) decode,
  ) {
    NativeRequestOperation? operation;
    StreamSubscription<T>? subscription;
    var subscriptionCancelled = false;
    late final StreamController<T> output;

    Stream<T> read() async* {
      final request = operation = _start();
      try {
        final response = await _send(request, protocol, body(), stream: true);
        final events = LiteOneApiSseEventMapper.fromByteStream(
          response.read(),
          stopAtDone: true,
        );
        await for (final event in events) {
          request.checkCancellation();
          yield decode(request.diagnostics.sse(event), response.statusCode);
          if (_isTerminal(protocol, event.eventName)) break;
        }
        request.checkCancellation();
      } catch (error) {
        if (!subscriptionCancelled) throw _failure(request, error);
      } finally {
        request.finish();
      }
    }

    output = StreamController<T>(
      onListen: () {
        subscription = read().listen(
          output.add,
          onError: output.addError,
          onDone: output.close,
        );
      },
      onPause: () => subscription?.pause(),
      onResume: () => subscription?.resume(),
      onCancel: () {
        subscriptionCancelled = true;
        operation?.abort(
          LiteOneApiErrorKind.cancelled,
          'The stream was cancelled.',
        );
        return subscription?.cancel();
      },
    );
    return output.stream;
  }

  @override
  Future<Response> handleHttp(Request request) async => handleJsonRequest(
    payload: await request.readAsString(),
    requestPath: request.url.path,
    requestHeaders: request.headers,
    method: request.method,
  );

  @override
  Future<Response> handleJsonRequest({
    required String payload,
    required String requestPath,
    required Map<String, String> requestHeaders,
    String method = 'POST',
  }) async {
    final operation = _start(requestHeaders);
    try {
      final protocol = _protocolFor(requestPath);
      final body = _decodeRequest(payload);
      final response = await _send(
        operation,
        protocol,
        body,
        stream: _readStream(body),
        headers: requestHeaders,
        method: method,
      );
      return response.change(body: _lease(response.read(), operation));
    } catch (error) {
      operation.finish();
      throw _failure(operation, error);
    }
  }

  Stream<List<int>> _lease(
    Stream<List<int>> body,
    NativeRequestOperation operation,
  ) async* {
    try {
      await for (final bytes in body) {
        operation.checkCancellation();
        yield bytes;
      }
      operation.checkCancellation();
    } catch (error) {
      throw _failure(operation, error);
    } finally {
      operation.finish();
    }
  }

  @override
  PreparedGatewayRequest prepareRequest({
    required String payload,
    required String requestPath,
    required Map<String, String> requestHeaders,
  }) {
    final body = _decodeRequest(payload);
    final protocol = _protocolFor(requestPath);
    return _prepare(protocol, body, _readStream(body));
  }

  PreparedGatewayRequest _prepare(
    LiteOneApiProtocol protocol,
    Map<String, dynamic> body,
    bool stream,
  ) {
    final id = _state.adapter ?? protocol.compatibleAdapter;
    final compatible = id == protocol.compatibleAdapter;
    final builtin = builtInTextAdapter(protocol.mode, id);
    final adapter = compatible
        ? protocol.createCompatibleAdapter()
        : builtin?.createAdapter() ?? textAdapters(protocol.mode)[id];
    if (adapter == null) {
      throw LiteOneApiException(
        LiteOneApiErrorKind.unsupportedProvider,
        'The configured adapter does not support ${protocol.path}.',
      );
    }

    final data =
        normalizeTextRequest(protocol.mode, {...body, 'stream': stream})
          ..remove('api_key')
          ..remove('apiKey');
    final meta = Meta(
      model: readTextModel(data),
      isStream: stream,
      requestBody: jsonEncode(data),
    );
    final nativeRoute =
        builtin != null && !compatible && _state.endpoint == null
        ? protocol.nativeRoute(adapter, builtin.defaultBaseUrl)
        : Uri(path: protocol.path);
    final chatBase = builtInTextAdapter(
      RelayMode.ChatCompletions,
      id,
    )?.defaultBaseUrl;
    final useMessagesRoot =
        protocol == LiteOneApiProtocol.messages &&
        builtin != null &&
        builtin.defaultBaseUrl != chatBase &&
        chatBase != null;
    final destination = resolveNativeTarget(
      base: _state.base,
      endpoint: _state.endpoint,
      route: nativeRoute,
      protocol: protocol,
      otherProviderRoot: useMessagesRoot
          ? Uri.parse(chatBase).pathSegments
          : const [],
    );

    meta
      ..adapterName = id
      ..baseUrl = destination.origin
      ..endpoint = destination.path
      ..upstreamUri = destination
      ..mode = protocol.mode
      ..isCustomBaseUrl = true
      ..useOriginalAuthorization = true
      ..originalApiKeyWithBearer = config.apiKey == null
          ? ''
          : 'Bearer ${config.apiKey}'
      ..diagnosticLog = _log;
    adapter.init(meta);
    return PreparedGatewayRequest(adapter: adapter, meta: meta);
  }

  Future<Response> _send(
    NativeRequestOperation operation,
    LiteOneApiProtocol protocol,
    Map<String, dynamic> body, {
    required bool stream,
    Map<String, String> headers = const {},
    String method = 'POST',
  }) async {
    if (method != 'POST') {
      throw operation.failure(
        LiteOneApiErrorKind.unsupportedProtocol,
        'Native mode supports POST generation requests.',
      );
    }
    final prepared = _prepare(protocol, body, stream);
    final adapter = prepared.adapter;
    final meta = prepared.meta;
    final request = Request(
      method,
      Uri.parse('http://localhost${protocol.path}'),
      headers: {
        'content-type': 'application/json',
        'accept': stream ? 'text/event-stream' : 'application/json',
        ..._normalizeHeaders(headers),
        ...config.headers,
      },
      body: meta.requestBody,
    );

    final checked = Uri.tryParse(adapter.getRequestURL(request, meta));
    if (checked == null ||
        !checked.hasAuthority ||
        checked.scheme != _state.base.scheme ||
        checked.host != _state.base.host ||
        checked.port != _state.base.port ||
        checked.authority.contains('@')) {
      throw operation.failure(
        LiteOneApiErrorKind.configuration,
        'The adapter attempted to change the configured upstream.',
      );
    }
    final compatible = meta.adapterName == protocol.compatibleAdapter;
    final outgoing = _normalizeHeaders(
      adapter.setupRequestHeaders(request, meta),
    );
    final authHeader = adapter.apiKeyHeaderName.toLowerCase();
    final key = config.apiKey;
    if (key != null &&
        key.isNotEmpty &&
        !(compatible && outgoing.keys.any(authenticationHeaders.contains))) {
      outgoing.putIfAbsent(
        authHeader,
        () => adapter.formatOriginalApiKey('Bearer $key'),
      );
    }
    operation.diagnostics.addHeaders(outgoing);
    final upstreamBody = compatible
        ? meta.requestBody
        : jsonEncode(await adapter.convertRequest(request, meta));
    _log(Level.FINE, 'Sending Native ${protocol.name} request.');
    final incoming = await operation.send(
      adapter.getRequestMethod(request, meta),
      meta.upstreamUri!,
      outgoing,
      utf8.encode(upstreamBody),
    );
    operation.statusCode = incoming.statusCode;
    _log(
      Level.FINE,
      'Native ${protocol.name} HTTP status ${incoming.statusCode}.',
    );

    if (incoming.statusCode >= 300 && incoming.statusCode < 400) {
      throw operation.failure(
        LiteOneApiErrorKind.upstream,
        'Upstream redirects are disabled in Native mode.',
      );
    }
    if (incoming.statusCode < 200 || incoming.statusCode >= 300) {
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in incoming.stream) {
        if (bytes.length + chunk.length > 64 * 1024) break;
        bytes.add(chunk);
      }
      Object? json;
      try {
        json = jsonDecode(utf8.decode(bytes.takeBytes()));
      } on FormatException {
        // An upstream may return HTML or another unstructured error page.
      }
      throw operation.failure(
        statusErrorKind(incoming.statusCode),
        _upstreamMessage(json, operation),
      );
    }

    final responseHeaders = Map<String, String>.of(incoming.headers)
      ..removeWhere((name, _) => controlledHeaders.contains(name));
    final response = Response(
      incoming.statusCode,
      headers: responseHeaders,
      body: stream ? incoming.stream : await incoming.stream.toBytes(),
      context: const {'lite_oneapi.native': true},
    );
    return adapter.doResponse(response, meta);
  }

  NativeRequestOperation _start([Map<String, String> headers = const {}]) {
    if (_state.closed) {
      throw LiteOneApiException(
        LiteOneApiErrorKind.closed,
        'The Native client is closed.',
      );
    }
    if (_cancelToken?.isCancelled == true) {
      throw LiteOneApiException(
        LiteOneApiErrorKind.cancelled,
        'The request was cancelled.',
      );
    }
    final diagnostics = NativeDiagnostics()
      ..addSecret(config.apiKey ?? '')
      ..addHeaders(config.headers)
      ..addHeaders(_normalizeHeaders(headers));
    for (final uri in [_state.base, ?_state.endpoint]) {
      for (final values in uri.queryParametersAll.values) {
        values.forEach(diagnostics.addSecret);
      }
    }
    final operation = NativeRequestOperation(diagnostics, _state.active.remove);
    _state.active.add(operation);
    operation.start(_cancelToken, _timeout);
    return operation;
  }

  LiteOneApiException _failure(NativeRequestOperation operation, Object error) {
    final failure = operation.translate(error);
    _log(Level.WARNING, 'Native request ended with ${failure.kind.name}.');
    return failure;
  }

  void _log(Level level, String message) {
    try {
      _state.onLog?.call(level, message);
    } catch (_) {
      // Host diagnostics must not interfere with request cleanup.
    }
  }
}

class _NativeClientState {
  _NativeClientState(LiteOneApiClientConfig source, this.onLog)
    : base = parseNativeBaseUrl(source.baseUrl),
      endpoint = parseNativeEndpoint(source.endpoint),
      adapter = source.adapter?.trim().toLowerCase(),
      config = source.copyWith(
        headers: Map.unmodifiable(_normalizeHeaders(source.headers)),
      ) {
    _validateHeaderValue(config.apiKey ?? '');
  }

  final LiteOneApiClientConfig config;
  final Uri base;
  final Uri? endpoint;
  final String? adapter;
  final LiteOneApiLogHandler? onLog;
  final active = <NativeRequestOperation>{};
  var closed = false;
}

LiteOneApiProtocol _protocolFor(String path) {
  for (final protocol in LiteOneApiProtocol.values) {
    if (path == protocol.path || '/$path' == protocol.path) return protocol;
  }
  throw LiteOneApiException(
    LiteOneApiErrorKind.unsupportedProtocol,
    'Native mode supports the three text generation protocols.',
  );
}

Map<String, dynamic> _decodeRequest(String payload) {
  try {
    final decoded = jsonDecode(payload);
    if (decoded is Map<String, dynamic>) return decoded;
  } on FormatException {
    // The JSON error can include request content.
  }
  throw LiteOneApiException(
    LiteOneApiErrorKind.invalidRequest,
    'The request must be a JSON object.',
  );
}

bool _readStream(Map<String, dynamic> body) {
  final stream = body['stream'];
  if (stream is bool?) return stream ?? false;
  throw UnsupportedRequestException('`stream` must be a boolean.');
}

final _headerName = RegExp(r"^[!#$%&'*+.^_`|~0-9A-Za-z-]+$");
final _invalidHeaderValue = RegExp(r'[\x00-\x08\x0a-\x1f\x7f]');

Map<String, String> _normalizeHeaders(Map<String, String> headers) {
  final normalized = <String, String>{};
  for (final MapEntry(:key, :value) in headers.entries) {
    if (!_headerName.hasMatch(key)) {
      throw LiteOneApiException(
        LiteOneApiErrorKind.configuration,
        'A request header name is invalid.',
      );
    }
    _validateHeaderValue(value);
    final name = key.toLowerCase();
    if (!controlledHeaders.contains(name)) normalized[name] = value;
  }
  return normalized;
}

void _validateHeaderValue(String value) {
  if (_invalidHeaderValue.hasMatch(value)) {
    throw LiteOneApiException(
      LiteOneApiErrorKind.configuration,
      'A request header value is invalid.',
    );
  }
}

String _upstreamMessage(Object? json, NativeRequestOperation operation) {
  if (json is Map<String, dynamic>) {
    final error = json['error'];
    final message = error is Map<String, dynamic> ? error['message'] : error;
    final text = message ?? json['message'];
    if (text is String && text.isNotEmpty) {
      return operation.diagnostics.message(text);
    }
  }
  return 'The upstream returned an HTTP error.';
}

LiteOneApiErrorKind _upstreamErrorKind(int status, Map<String, dynamic> json) {
  if (status >= 400) return statusErrorKind(status);
  final error = json['error'];
  if (error is Map<String, dynamic>) {
    for (final value in [error['type'], error['code']]) {
      switch (value) {
        case 'authentication_error' || 'invalid_api_key' || 'permission_error':
          return LiteOneApiErrorKind.authentication;
        case 'rate_limit_error' || 'rate_limit_exceeded':
          return LiteOneApiErrorKind.rateLimited;
        case 'invalid_request_error':
          return LiteOneApiErrorKind.invalidRequest;
      }
    }
  }
  return LiteOneApiErrorKind.upstream;
}

bool _isTerminal(LiteOneApiProtocol protocol, String? eventName) {
  if (eventName == 'error') return true;
  return switch (protocol) {
    LiteOneApiProtocol.chatCompletions => false,
    LiteOneApiProtocol.responses => const {
      'response.completed',
      'response.failed',
      'response.incomplete',
    }.contains(eventName),
    LiteOneApiProtocol.messages => eventName == 'message_stop',
  };
}
