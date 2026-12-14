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

  static const _token = '｜DSML｜';
  static const _markerPrefixes = ['<$_token', '</$_token', _token];
  static const _wrappers = [
    '<${_token}tool_calls>',
    '<${_token}function_calls>',
  ];
  static final _marker = RegExp(r'(?:</?)?｜DSML｜');
  static final _tag = RegExp(r'^<(?:[^<">]|"[^"]*")*>');
  static final _invoke = RegExp(r'^<｜DSML｜invoke\s+name="([^"]+)">$');
  static final _parameter = RegExp(
    r'^<｜DSML｜parameter\s+name="([^"]*)"\s+string="(true|false)">$',
  );
  static const _endInvoke = '</${_token}invoke>';
  static const _endParameter = '</${_token}parameter>';
  static const _maxTagLength = 4096;

  final Set<String> toolNames;
  final bool Function(int) reserve;
  final bool Function(String, String) onCall;
  bool sawDsml = false;
  DsmlFailure? _fatalFailure;
  bool _emptyBlock = false;

  DsmlFailure? get failure =>
      _fatalFailure ?? (_emptyBlock ? DsmlFailure.emptyBlock : null);

  String _pending = '';
  String? _endWrapper;
  int _callsInBlock = 0;
  Map<String, dynamic>? _arguments;
  Match? _parameterTag;
  StringBuffer _value = StringBuffer();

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
        final wrapper = _wrappers.where(rest.startsWith).firstOrNull;
        if (wrapper == null) {
          if (_wrappers.any((String tag) => tag.startsWith(rest))) {
            _pending = rest;
          } else {
            _fatalFailure = DsmlFailure.unexpectedTag;
          }
          break;
        }
        _endWrapper = '</${wrapper.substring(1)}';
        _callsInBlock = 0;
        rest = rest.substring(wrapper.length);
        continue;
      }

      if (_parameterTag != null) {
        final end = rest.indexOf(_endParameter);
        if (end < 0) {
          final part = StringBuffer();
          _holdSuffix(rest, const [_endParameter], part);
          if (reserve(part.length)) {
            _value.write(part);
          } else {
            _fatalFailure = DsmlFailure.bufferLimit;
          }
          break;
        }
        if (reserve(end)) {
          _value.write(rest.substring(0, end));
          _completeParameter();
        } else {
          _fatalFailure = DsmlFailure.bufferLimit;
        }
        rest = rest.substring(end + _endParameter.length);
        continue;
      }

      rest = rest.trimLeft();
      if (rest.isEmpty) break;
      final tag = _tag
          .matchAsPrefix(
            rest.length > _maxTagLength
                ? rest.substring(0, _maxTagLength)
                : rest,
          )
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
          _pending.startsWith('｜D')) {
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
    if (_arguments == null) {
      if (tag == _endWrapper) {
        _endWrapper = null;
        if (_callsInBlock == 0) _emptyBlock = true;
        return;
      }
      final name = _invoke.matchAsPrefix(tag)?.group(1);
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

    if (tag == _endInvoke) {
      if (onCall(_name, jsonEncode(_arguments))) {
        _callsInBlock++;
        _arguments = null;
      } else {
        _fatalFailure = DsmlFailure.bufferLimit;
      }
    } else {
      _parameterTag = _parameter.matchAsPrefix(tag);
      if (_parameterTag == null ||
          _arguments!.containsKey(_parameterTag!.group(1))) {
        _fatalFailure = DsmlFailure.invalidParameter;
      } else if (!reserve(tag.length)) {
        _fatalFailure = DsmlFailure.bufferLimit;
      }
    }
  }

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
