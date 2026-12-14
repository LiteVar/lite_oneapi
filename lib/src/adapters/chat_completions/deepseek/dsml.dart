import 'dart:convert';

enum DsmlFailure {
  emptyBlock('empty_block'),
  truncated('truncated'),
  unexpectedTag('unexpected_tag'),
  invalidParameter('invalid_parameter'),
  unknownTool('unknown_tool'),
  mixedToolCalls('mixed_tool_calls'),
  unexpectedFinish('unexpected_finish'),
  bufferLimit('buffer_limit');

  const DsmlFailure(this.reason);

  final String reason;

  Map<String, dynamic> toError() => {
    'error': {
      'type': 'upstream_format_error',
      'code': 'deepseek_dsml_format_error',
      'message': 'deepseek_dsml_format_error: $reason',
    },
  };
}

/// Scans assistant content only. Between chunks it holds a possible tag prefix,
/// an incomplete tag, or the current parameter value.
class DsmlContent {
  DsmlContent(this.toolNames, this.reserve, this.onCall);

  static const _singleToken = '｜DSML｜';
  static const _doubleToken = '｜｜DSML｜｜';
  static const _tokens = [_singleToken, _doubleToken];
  static final _markerPrefixes = [
    for (final token in _tokens) ...['<$token', '</$token', token],
  ];
  static final _wrappers = {
    for (final token in _tokens)
      for (final name in const ['tool_calls', 'function_calls'])
        '<$token$name>': token,
  };
  // A double marker may still be waiting for its last bar. Start scanning
  // at its first bar and validate the complete tag against the wrappers.
  static final _marker = RegExp(r'(?:</?)?｜{1,2}DSML｜{1,2}');
  static final _tag = RegExp(r'^<(?:[^<">]|"[^"]*")*>');
  static final _invoke = RegExp(r'^invoke\s+name="([^"]+)">$');
  static final _parameter = RegExp(
    r'^parameter\s+name="([^"]*)"\s+string="(true|false)">$',
  );
  static const _legacyQuotedBody = r'(?:\\[\s\S]|[^"\\])*';
  static final _legacyStringStart = RegExp(
    '^<${_doubleToken}invoke'
    r'\s+(?:name\s*=\s*'
    '"$_legacyQuotedBody"'
    r'\s+)?string\s*=\s*"',
  );
  static final _legacyTag = RegExp('^<(?:[^<">]|"$_legacyQuotedBody")*>');
  static final _legacyParameter = RegExp(
    r'^invoke\s+(name|string)\s*=\s*'
    '"($_legacyQuotedBody)"'
    r'\s+(name|string)\s*=\s*'
    '"($_legacyQuotedBody)"'
    r'\s*/\s*>$',
  );
  static final _legacyEscape = RegExp(r'\\(["\\])');
  static const _maxTagLength = 4096;

  final Set<String> toolNames;
  final bool Function(int) reserve;
  final bool Function(String, String) onCall;
  bool sawDsml = false;

  // Count only admitted value fragments, never markup, reserved capacity,
  // pending closing-tag prefixes or the serialized copy of a completed call.
  int parameterUnits = 0;
  void _appendValue(String fragment) {
    _value.write(fragment);
    if (fragment.trim().isNotEmpty) parameterUnits += fragment.length;
  }

  DsmlFailure? _fatalFailure;
  bool _emptyBlock = false;

  DsmlFailure? get failure =>
      _fatalFailure ?? (_emptyBlock ? DsmlFailure.emptyBlock : null);

  String _pending = '';
  String? _endWrapper;
  late String _token;
  int _callsInBlock = 0;
  Map<String, dynamic>? _arguments;
  Match? _parameterTag;
  StringBuffer _value = StringBuffer();
  String? _legacyPrefix;
  bool _legacyEscaped = false;
  String? _legacyString;

  String add(String content) {
    if (_fatalFailure != null) return '';
    final visible = StringBuffer();
    String rest = '$_pending$content';
    _pending = '';

    while (rest.isNotEmpty && _fatalFailure == null) {
      if (_endWrapper == null) {
        final marker = _marker.firstMatch(rest);
        if (marker == null) {
          _holdSuffix(rest, _markerPrefixes, visible);
          break;
        }
        visible.write(rest.substring(0, marker.start));
        rest = rest.substring(marker.start);
        sawDsml = true;
        final wrapper = _wrappers.keys.where(rest.startsWith).firstOrNull;
        if (wrapper == null) {
          if (_wrappers.keys.any((String tag) => tag.startsWith(rest))) {
            _pending = rest;
          } else {
            _fatalFailure = DsmlFailure.unexpectedTag;
          }
          break;
        }
        _token = _wrappers[wrapper]!;
        _endWrapper = '</${wrapper.substring(1)}';
        _callsInBlock = 0;
        rest = rest.substring(wrapper.length);
        continue;
      }

      if (_parameterTag != null) {
        final endParameter = '</${_token}parameter>';
        final end = rest.indexOf(endParameter);
        if (end < 0) {
          final part = StringBuffer();
          _holdSuffix(rest, [endParameter], part);
          if (reserve(part.length)) {
            _appendValue(part.toString());
          } else {
            _fatalFailure = DsmlFailure.bufferLimit;
          }
          break;
        }
        if (reserve(end)) {
          _appendValue(rest.substring(0, end));
          _completeParameter();
        } else {
          _fatalFailure = DsmlFailure.bufferLimit;
        }
        rest = rest.substring(end + endParameter.length);
        continue;
      }

      if (_legacyPrefix case final prefix?) {
        final quote = _legacyClosingQuote(rest);
        final length = quote ?? rest.length;
        if (!reserve(length)) {
          _fatalFailure = DsmlFailure.bufferLimit;
          break;
        }
        _appendValue(quote == null ? rest : rest.substring(0, quote));
        if (quote == null) break;

        // Validate the complete tag with an empty string attribute. The
        // original value has already been charged to the parameter budget.
        _legacyString = _value.toString();
        _value = StringBuffer();
        _legacyPrefix = null;
        rest = '$prefix${rest.substring(quote)}';
      }

      rest = rest.trimLeft();
      if (rest.isEmpty) break;
      final tagInput = rest.length > _maxTagLength
          ? rest.substring(0, _maxTagLength)
          : rest;
      final legacyTag =
          _token == _doubleToken &&
          _arguments != null &&
          rest.startsWith('<${_doubleToken}invoke');
      if (legacyTag && _legacyString == null) {
        final prefix = _legacyStringStart.matchAsPrefix(tagInput)?.group(0);
        if (prefix != null) {
          _legacyPrefix = prefix;
          rest = rest.substring(prefix.length);
          continue;
        }
      }
      final tag = (legacyTag ? _legacyTag : _tag)
          .matchAsPrefix(tagInput)
          ?.group(0);
      if (tag == null) {
        if (rest.length > _maxTagLength) {
          _fatalFailure = DsmlFailure.bufferLimit;
        } else if (!rest.startsWith('<')) {
          _fatalFailure = DsmlFailure.unexpectedTag;
        } else {
          _pending = rest;
        }
        break;
      }
      _acceptTag(tag);
      rest = rest.substring(tag.length);
    }

    if (_fatalFailure != null) _clearPending();
    return visible.toString();
  }

  String finish() {
    if (_fatalFailure == null) {
      if (_endWrapper != null ||
          _pending.startsWith('<｜') ||
          _pending.startsWith('</｜') ||
          _pending.startsWith('｜D') ||
          _pending.startsWith('｜｜D')) {
        sawDsml = true;
        _fatalFailure = DsmlFailure.truncated;
      } else {
        final text = _pending;
        _pending = '';
        return text;
      }
    }
    _clearPending();
    return '';
  }

  void _acceptTag(String tag) {
    final arguments = _arguments;
    if (arguments == null && tag == _endWrapper) {
      _endWrapper = null;
      if (_callsInBlock == 0) _emptyBlock = true;
      return;
    }
    if (arguments != null && tag == '</${_token}invoke>') {
      if (onCall(_name, jsonEncode(arguments))) {
        _callsInBlock++;
        _arguments = null;
      } else {
        _fatalFailure = DsmlFailure.bufferLimit;
      }
      return;
    }

    final prefix = '<$_token';
    final body = tag.startsWith(prefix) ? tag.substring(prefix.length) : '';
    if (arguments == null) {
      final name = _invoke.matchAsPrefix(body)?.group(1);
      if (name == null) {
        _fatalFailure = DsmlFailure.unexpectedTag;
      } else if (!toolNames.contains(name)) {
        _fatalFailure = DsmlFailure.unknownTool;
      } else {
        _arguments = <String, dynamic>{};
        _name = name;
      }
      return;
    }

    if (_legacyString case final value?) {
      _legacyString = null;
      _completeLegacyParameter(body, tag.length, value, arguments);
      return;
    }

    _parameterTag = _parameter.matchAsPrefix(body);
    if (_parameterTag == null || arguments.containsKey(_parameterTag![1])) {
      _fatalFailure = DsmlFailure.invalidParameter;
    } else if (!reserve(tag.length)) {
      _fatalFailure = DsmlFailure.bufferLimit;
    }
  }

  int? _legacyClosingQuote(String text) {
    for (var index = 0; index < text.length; index++) {
      final unit = text.codeUnitAt(index);
      if (_legacyEscaped) {
        _legacyEscaped = false;
      } else if (unit == 0x5c) {
        _legacyEscaped = true;
      } else if (unit == 0x22) {
        return index;
      }
    }
    return null;
  }

  void _completeLegacyParameter(
    String body,
    int tagLength,
    String value,
    Map<String, dynamic> arguments,
  ) {
    final legacy = _legacyParameter.matchAsPrefix(body);
    if (legacy == null || legacy[1] == legacy[3]) {
      _fatalFailure = DsmlFailure.invalidParameter;
      return;
    }
    final name = _decodeLegacyAttribute(legacy[legacy[1] == 'name' ? 2 : 4]!);
    if (name.isEmpty || arguments.containsKey(name)) {
      _fatalFailure = DsmlFailure.invalidParameter;
    } else if (reserve(tagLength)) {
      arguments[name] = _decodeLegacyAttribute(value);
    } else {
      _fatalFailure = DsmlFailure.bufferLimit;
    }
  }

  static String _decodeLegacyAttribute(String value) =>
      value.replaceAllMapped(_legacyEscape, (match) => match[1]!);

  late String _name;

  void _completeParameter() {
    final match = _parameterTag!;
    final value = _value.toString();
    _parameterTag = null;
    _value = StringBuffer();
    try {
      final decoded = match.group(2) == 'true' ? value : jsonDecode(value);
      if (decoded is double && !decoded.isFinite) {
        _fatalFailure = DsmlFailure.invalidParameter;
        return;
      }
      // Encoding checks nested non-finite numbers too. Their JSON cannot be
      // faithfully represented as standard function arguments.
      jsonEncode(decoded);
      _arguments![match.group(1)!] = decoded;
    } on FormatException {
      _fatalFailure = DsmlFailure.invalidParameter;
    } on JsonUnsupportedObjectError {
      _fatalFailure = DsmlFailure.invalidParameter;
    }
  }

  void _clearPending() {
    _pending = '';
    _endWrapper = null;
    _arguments = null;
    _parameterTag = null;
    _value = StringBuffer();
    _legacyPrefix = null;
    _legacyEscaped = false;
    _legacyString = null;
  }

  void _holdSuffix(String text, List<String> markers, StringSink output) {
    final limit =
        markers
            .map((marker) => marker.length)
            .reduce((longest, length) => length > longest ? length : longest) -
        1;
    for (
      int length = text.length < limit ? text.length : limit;
      length > 0;
      length--
    ) {
      final suffix = text.substring(text.length - length);
      if (markers.any((String marker) => marker.startsWith(suffix))) {
        _pending = suffix;
        break;
      }
    }
    output.write(text.substring(0, text.length - _pending.length));
  }
}
