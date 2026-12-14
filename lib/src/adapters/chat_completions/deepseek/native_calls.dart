part of 'response.dart';

/// One pending native delta per choice. Store the envelope once and append
/// only argument text to the corresponding call, even for interleaved tools.
final class _NativeChoice {
  final int index;
  final Map<String, dynamic> header;
  final bool legacy;
  final _calls = <int, _NativeCall>{};
  final _ids = <String>{};

  _NativeChoice(this.index, this.header, this.legacy);

  int get count => _calls.length;

  Map<String, dynamic> _chunk(Map<String, dynamic> delta) =>
      DeepSeekChatResponse._deltaChunk(header, index, delta);

  DsmlFailure? add({
    required Object? tools,
    required Object? function,
    required Set<String> names,
    required bool Function(int) reserve,
    required StringBuffer? progress,
  }) {
    if (legacy != (function != null) ||
        (function != null &&
            tools != null &&
            !(tools is List && tools.isEmpty))) {
      return DsmlFailure.mixedToolCalls;
    }
    if (_calls.isEmpty) {
      final envelope = _chunk(
        legacy ? {'function_call': null} : {'tool_calls': []},
      );
      if (!reserve(jsonEncode(envelope).length)) return DsmlFailure.bufferLimit;
    }
    if (!legacy && tools is! List) return DsmlFailure.invalidParameter;
    final entries = legacy
        ? [
            {'index': 0, 'function': function},
          ]
        : tools as List;
    for (final entry in entries) {
      if (entry is! Map<String, dynamic>) return DsmlFailure.invalidParameter;
      final slot = entry['index'];
      final id = entry['id'];
      final fn = entry['function'];
      if (slot is! int ||
          slot < 0 ||
          (entry['type'] != null && entry['type'] != 'function') ||
          (id != null && (id is! String || id.trim().isEmpty)) ||
          (fn != null && fn is! Map<String, dynamic>)) {
        return DsmlFailure.invalidParameter;
      }
      final name = fn?['name'];
      final args = fn?['arguments'];
      if (name != null && (name is! String || !names.contains(name))) {
        return DsmlFailure.unknownTool;
      }
      if (args != null && args is! String) return DsmlFailure.invalidParameter;

      var call = _calls[slot];
      if (call == null) {
        call = _NativeCall(slot);
        // Account even for a candidate that never supplies arguments.
        if (!reserve(jsonEncode(call.toDelta(legacy)).length + 1)) {
          return DsmlFailure.bufferLimit;
        }
        _calls[slot] = call;
      }
      if (id is String && call.id != id) {
        if (call.id != null || !_ids.add(id)) {
          return DsmlFailure.invalidParameter;
        }
        if (!reserve(jsonEncode(id).length)) return DsmlFailure.bufferLimit;
        call.id = id;
      }
      if (name is String && call.name != name) {
        if (call.name != null) return DsmlFailure.invalidParameter;
        if (!reserve(jsonEncode(name).length)) return DsmlFailure.bufferLimit;
        call.name = name;
      }
      if (args is String && args.isNotEmpty) {
        // Charge escaped content, excluding the per-fragment JSON quotes.
        if (!reserve(jsonEncode(args).length - 2)) {
          return DsmlFailure.bufferLimit;
        }
        call.arguments.write(args);
        if (call.name != null && args.trim().isNotEmpty) progress?.write(args);
      }
    }
    return null;
  }

  DsmlFailure? validate(Object? finish) {
    if (finish == null || finish == 'length') return DsmlFailure.truncated;
    if (finish != 'stop' &&
        finish != (legacy ? 'function_call' : 'tool_calls')) {
      return DsmlFailure.unexpectedFinish;
    }
    for (final call in _calls.values) {
      if (call.name == null || (!legacy && call.id == null)) {
        return DsmlFailure.invalidParameter;
      }
      // Validate without rewriting whitespace, escapes or numeric literals.
      try {
        if (jsonDecode(call.arguments.toString()) is! Map) {
          return DsmlFailure.invalidParameter;
        }
      } on FormatException {
        return DsmlFailure.invalidParameter;
      }
    }
    return null;
  }

  Map<String, dynamic> complete() {
    if (legacy) return _chunk({'function_call': _calls[0]!.toDelta(true)});
    final indices = _calls.keys.toList()..sort();
    return _chunk({
      'tool_calls': [for (final slot in indices) _calls[slot]!.toDelta(false)],
    });
  }
}

final class _NativeCall {
  _NativeCall(this.index);
  final int index;
  String? id;
  String? name;
  final arguments = StringBuffer();

  Map<String, dynamic> toDelta(bool legacy) {
    final function = {'name': name, 'arguments': arguments.toString()};
    if (legacy) return function;
    return {'index': index, 'id': id, 'type': 'function', 'function': function};
  }
}
