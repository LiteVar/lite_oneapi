import 'dart:convert';

import 'package:logging/logging.dart';

import '../streaming/sse_event.dart';

typedef LiteOneApiLogHandler = void Function(Level level, String message);

const authenticationHeaders = {'authorization', 'api-key', 'x-api-key'};
const controlledHeaders = {
  'host',
  'content-length',
  'transfer-encoding',
  'connection',
  'proxy-authorization',
  'proxy-connection',
  'keep-alive',
  'upgrade',
  'te',
  'trailer',
  'expect',
};

class NativeDiagnostics {
  final _secrets = <String>{};

  void addSecret(String value) {
    if (value.isEmpty) return;
    _secrets
      ..add(value)
      ..add(Uri.encodeComponent(value))
      ..add(Uri.encodeQueryComponent(value));
    final json = jsonEncode(value);
    _secrets.add(json.substring(1, json.length - 1));
  }

  void addHeaders(Map<String, String> headers) {
    for (final MapEntry(:key, :value) in headers.entries) {
      if (const {'accept', 'content-type', 'anthropic-version'}.contains(key)) {
        continue;
      }
      addSecret(value);
      if (authenticationHeaders.contains(key)) {
        addSecret(
          value.replaceFirst(
            RegExp(r'^(Bearer|Basic)\s+', caseSensitive: false),
            '',
          ),
        );
      }
    }
  }

  String message(String input) {
    final redacted = _redact(input)
        .replaceAll(RegExp(r'[\x00-\x1f\x7f]+'), ' ')
        .trim();
    return redacted.length <= 512 ? redacted : '${redacted.substring(0, 512)}…';
  }

  LiteOneApiSseEvent sse(LiteOneApiSseEvent event) {
    if (event.data['error'] == null &&
        event.eventName != 'error' &&
        event.eventName != 'response.failed') {
      return event;
    }
    return LiteOneApiSseEvent(
      eventName: event.eventName,
      id: event.id == null ? null : message(event.id!),
      data: _eventValue(event.data) as Map<String, dynamic>,
    );
  }

  Object? _eventValue(Object? value) => switch (value) {
    String value => _redact(value),
    Map<String, dynamic> value => {
      for (final MapEntry(:key, :value) in value.entries)
        key: _isSecretField(key) ? '[REDACTED]' : _eventValue(value),
    },
    List value => value.map(_eventValue).toList(),
    _ => value,
  };

  String _redact(String text) {
    final values = _secrets.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    if (values.isNotEmpty) {
      text = text.replaceAll(
        RegExp(values.map(RegExp.escape).join('|')),
        '[REDACTED]',
      );
    }
    return text.replaceAll(_headerDump, '[REDACTED]');
  }

  static bool _isSecretField(String key) => const {
    'authorization',
    'apikey',
    'xapikey',
    'proxyauthorization',
    'cookie',
    'setcookie',
    'headers',
    'requestheaders',
  }.contains(key.toLowerCase().replaceAll(RegExp(r'[-_]'), ''));

  static final _headerDump = RegExp(
    r"""\b(?:request[_ ]?headers|headers)\s*["']?\s*[:=]\s*\{[^}]*\}""",
    caseSensitive: false,
  );
}
