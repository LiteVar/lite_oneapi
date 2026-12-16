import 'dart:async';
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:shelf_web_socket/shelf_web_socket.dart';

import '../config.dart';
import '../model.dart';
import 'route.dart';
import 'session.dart';

final configuredRealtimeGateway = RealtimeGateway(
  mapping: modelMapping,
  environment: config.mode?.transparent == true ? null : env,
);

class RealtimeGateway {
  final ModelMapping mapping;
  final Env? environment;

  // Long-lived sockets share credentials, independently of the HTTP key pool.
  final _active = <ApiKey, int>{};

  RealtimeGateway({required this.mapping, this.environment});

  FutureOr<Response> handle(Request request) {
    try {
      if (request.method != 'GET' ||
          request.headers['upgrade']?.toLowerCase() != 'websocket' ||
          !request.canHijack) {
        throw const RealtimeError(
          426,
          'upgrade_required',
          'Connect to this endpoint using WebSocket.',
        );
      }
      final clientKey = _authenticate(request);
      final route = RealtimeRoute.resolve(request, mapping);
      final managedKey = _selectKey(route);
      final rawKey =
          managedKey?.apiKey ??
          (route.customBase ? request.headers['x-upstream-api-key'] : null) ??
          clientKey;
      final headers = route.provider == RealtimeProvider.doubao
          ? {'X-Api-Key': rawKey}
          : {'Authorization': 'Bearer $rawKey'};

      return webSocketHandler(
        (channel, _) async {
          if (managedKey != null) {
            _active[managedKey] = (_active[managedKey] ?? 0) + 1;
          }
          try {
            await RealtimeSession(route, channel).run(headers);
          } finally {
            if (managedKey != null) {
              _active[managedKey] = _active[managedKey]! - 1;
            }
          }
        },
        protocols: const ['realtime'],
        pingInterval: const Duration(seconds: 30),
      )(request);
    } on RealtimeError catch (e) {
      return Response(
        e.status,
        headers: {
          'content-type': 'application/json',
          if (e.status == 426) 'upgrade': 'websocket',
        },
        body: jsonEncode({
          'error': {
            'type': e.status == 401
                ? 'authentication_error'
                : e.status >= 500
                ? 'server_error'
                : 'invalid_request_error',
            'code': e.code,
            'message': e.message,
          },
        }),
      );
    }
  }

  String _authenticate(Request request) {
    final bearer = RegExp(r'^Bearer\s+(\S+)$', caseSensitive: false);
    final authorization = request.headers['authorization']?.trim() ?? '';
    final apiKey = request.headers['x-api-key']?.trim() ?? '';
    final key =
        bearer.firstMatch(authorization)?.group(1) ??
        bearer.firstMatch(apiKey)?.group(1) ??
        apiKey;
    final allowed = environment?.apiKeys ?? const [];
    if (key.isEmpty || (allowed.isNotEmpty && !allowed.contains(key))) {
      throw const RealtimeError(
        401,
        'invalid_api_key',
        'Invalid or missing authorization token.',
      );
    }
    return key;
  }

  ApiKey? _selectKey(RealtimeRoute route) {
    final keys = environment?.adapterKeys;
    if (keys == null || route.customBase) return null;
    final name = route.provider.name;
    final candidates =
        keys['$name-realtime'] ??
        (route.provider == RealtimeProvider.doubao ? null : keys[name]);
    ApiKey? selected;
    for (final key in candidates ?? const <ApiKey>[]) {
      if (key.type != ApiKeyType.bearer || key.apiKey.isEmpty) continue;
      if (selected == null || (_active[key] ?? 0) < (_active[selected] ?? 0)) {
        selected = key;
      }
    }
    if (selected == null) {
      throw RealtimeError(
        503,
        'missing_upstream_key',
        'No $name-realtime API key configured.',
      );
    }
    return selected;
  }
}
