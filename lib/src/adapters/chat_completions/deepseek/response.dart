import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';

import '../../streaming_response_normalizer.dart';
import 'dsml.dart';

part 'native_calls.dart';

class DeepSeekChatResponse {
  DeepSeekChatResponse(this._toolNames, {void Function(Level, String)? log})
    : _log = log ?? _logToHost;

  static const _maxBufferedUnits = 1024 * 1024;
  static const _maxChoices = 128;
  static final _random = Random.secure();
  // Use the host logging hierarchy without initializing the standalone server.
  static final _logger = Logger('lite_oneapi.deepseek');
  static void _logToHost(Level level, String message) =>
      _logger.log(level, message);

  final Set<String> _toolNames;
  final void Function(Level, String) _log;
  final _choices = <int, _ChoiceContent>{};
  int _bufferedUnits = 0;
  bool _sawDsml = false;
  bool _sawNative = false;
  DsmlFailure? _failure;

  static Set<String> toolNames(String requestBody) {
    final body = jsonDecode(requestBody) as Map<String, dynamic>;
    final tools = body['tools'];
    if (tools is List) {
      return {
        for (final tool in tools)
          if (tool case {
            'type': 'function',
            'function': {'name': final String name},
          })
            name,
      };
    }
    final functions = body['functions'];
    return {
      if (tools == null && functions is List)
        for (final function in functions)
          if (function case {'name': final String name}) name,
    };
  }

  Future<Response> normalizeJson(Response response) async {
    final body = await response.read().fold(
      BytesBuilder(copy: false),
      (buffer, chunk) => buffer..add(chunk),
    );
    final bytes = body.takeBytes();
    final dynamic decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      return response.change(body: bytes);
    }
    if (decoded is! Map<String, dynamic> ||
        decoded['error'] != null ||
        decoded['choices'] is! List) {
      return response.change(body: bytes);
    }

    final choices = (decoded['choices'] as List)
        .whereType<Map<String, dynamic>>();
    for (final choice in choices) {
      final message = choice['message'];
      if (message is! Map<String, dynamic>) continue;
      _checkNative(message);
      final content = message['content'];
      if (content is! String || choice['index'] is! int) continue;
      final state = _choice(choice['index'] as int);
      final visible = state.parser.add(content) + state.parser.finish();
      _observe(state, choice['finish_reason']);
      if (state.parser.sawDsml) {
        message['content'] = visible.isEmpty ? null : visible;
        if (state.finishReason == null) _failure ??= DsmlFailure.truncated;
      }
    }

    if (!_sawDsml && _failure == null) return response.change(body: bytes);
    for (final choice in choices) {
      final message = choice['message'];
      if (message is! Map<String, dynamic>) continue;
      if (_failure != null) {
        message.remove('tool_calls');
        message.remove('function_call');
        continue;
      }
      final calls = _choices[choice['index']]?.calls;
      if (calls != null && calls.isNotEmpty) {
        message['tool_calls'] = calls;
        choice['finish_reason'] = 'tool_calls';
      }
    }

    if (_failure case final failure?) {
      _logFailure();
      return Response(
        502,
        body: jsonEncode({...decoded, ...failure.toError()}),
        headers: {'content-type': 'application/json'},
        context: response.context,
      );
    }
    return response.change(
      body: utf8.encode(jsonEncode(decoded)),
      headers: {'content-type': 'application/json', 'content-length': null},
    );
  }

  // The shared OpenAI handler has already framed the stream, normalized native
  // deltas, and decoded transport-level fragmentation.
  // Only the embedding host can opt in via Shelf context. No provider header,
  // JSON field or request-body option can select the per-request nonce.
  Stream<List<int>> normalizeStream(
    Stream<List<int>> frames, {
    Object? progress,
  }) async* {
    final tracker = _StagedProgress.fromContext(progress);
    try {
      yield* _normalize(frames, tracker);
    } finally {
      tracker?.finish(
        _log,
        _bufferedUnits,
        _choices.values.fold<int>(
          0,
          (total, state) => total + (state.native?.count ?? 0),
        ),
      );
    }
  }

  Stream<List<int>> _normalize(
    Stream<List<int>> frames,
    _StagedProgress? tracker,
  ) async* {
    bool? legacyNative;
    final terminalFrames = <Map<String, dynamic>>[];
    int pendingUsageUnits = 0;
    Map<String, dynamic> header = {};
    List<int>? done;
    bool upstreamError = false;

    await for (final frame in frames) {
      final raw = utf8.decode(frame);
      final data = StreamingResponseNormalizer.sseFrameData(raw);
      // Do not relay provider comments in our reserved namespace.
      if (data == null && raw.contains(_StagedProgress.prefix)) continue;
      if (data == '[DONE]') {
        done = frame;
        break;
      }
      if (data == null) {
        yield frame;
        continue;
      }
      final decoded = jsonDecode(data);
      if (decoded is! Map<String, dynamic>) {
        yield frame;
        continue;
      }
      final choices = decoded['choices'];
      if (upstreamError) {
        if (choices is List && choices.isEmpty) yield frame;
        continue;
      }
      if (decoded['error'] != null) {
        // The upstream error terminates the completion and aborts staged calls.
        upstreamError = true;
        for (final state in _choices.values) {
          state.native = null;
        }
        for (final chunk in terminalFrames) {
          final safeTerminal = _withoutToolFinish(chunk);
          if (safeTerminal != null) yield _event(safeTerminal);
        }
        yield frame;
        continue;
      }
      if (choices is! List) {
        yield frame;
        continue;
      }

      final receivedMs = tracker?.elapsedMs;
      int staged = 0;
      int? fragment;
      final live = <dynamic>[];
      final finishing = <Map<String, dynamic>>[];

      if (choices.isNotEmpty) header = _chunkHeader(decoded);

      for (final choice in choices) {
        if (choice is! Map<String, dynamic> ||
            choice['index'] is! int ||
            choice['delta'] is! Map<String, dynamic>) {
          if (choice is Map &&
              choice['delta'] is Map &&
              _checkNative(choice['delta'])) {
            _failure ??= DsmlFailure.invalidParameter;
          } else {
            live.add(choice);
          }
          continue;
        }

        final index = choice['index'] as int;
        final delta = choice['delta'] as Map<String, dynamic>;
        final reason = choice['finish_reason'];
        final state = _choice(index);
        final content = delta['content'];
        final ended = state.finishReason != null;
        final previous = state.parser.parameterUnits;
        String visible = content is String ? state.parser.add(content) : '';
        // Chat consumers use choice zero. Other choices cannot extend its lease.
        if (tracker != null && index == 0 && state.finishReason == null) {
          final added = state.parser.parameterUnits - previous;
          if (added > 0) {
            staged += added;
            fragment = content.hashCode;
          }
          if ([
            content,
            delta['reasoning_content'],
            delta['reasoning_tokens'],
          ].any((v) => v is String && v.trim().isNotEmpty)) {
            tracker.lastUpstreamMs = receivedMs;
          }
        }
        if (reason != null) visible += state.parser.finish();
        if (ended && (state.parser.sawDsml || state.native != null)) {
          _failure ??= DsmlFailure.unexpectedFinish;
        }
        _observe(state, reason);
        final sanitized = visible != (content is String ? content : '');
        if (sanitized) {
          if (visible.isEmpty) {
            delta.remove('content');
          } else {
            delta['content'] = visible;
          }
        }

        final hasNative = _checkNative(delta);
        if (hasNative) {
          final tools = delta.remove('tool_calls');
          final function = delta.remove('function_call');
          legacyNative ??= function != null;
          if (ended || index < 0) _failure ??= DsmlFailure.unexpectedFinish;
          if (_failure == null) {
            final buffer = state.native ??= _NativeChoice(
              index,
              header,
              legacyNative,
            );
            final progress = tracker != null && index == 0
                ? StringBuffer()
                : null;
            _failure = buffer.add(
              tools: tools,
              function: function,
              names: _toolNames,
              reserve: _reserve,
              progress: progress,
            );
            if (_failure != null) state.native = null;
            if (progress != null && progress.isNotEmpty) {
              tracker!.lastUpstreamMs = receivedMs;
              staged += progress.length;
              fragment = progress.toString().hashCode;
            }
          }
        }
        if (reason != null) {
          finishing.add(choice);
        } else if (delta.isNotEmpty || (!hasNative && !sanitized)) {
          live.add(choice);
        }
      }

      // Finish and usage are deferred alongside tool data so downstream never
      // sees a tool finish before the corresponding deltas.
      if (!_sawNative && !_sawDsml && _failure == null) {
        yield _event(decoded);
        continue;
      }

      if (_failure == null && tracker != null && staged > 0) {
        final signal = tracker.admit(staged, fragment!);
        if (signal != null) yield signal;
      }

      for (final choice in finishing) {
        final delta = choice['delta'] as Map<String, dynamic>;
        if (delta.isNotEmpty) {
          live.add({...choice, 'finish_reason': null});
        }
      }
      if (live.isNotEmpty) {
        yield _event({
          ...decoded,
          'choices': live,
          if (decoded.containsKey('usage')) 'usage': null,
        });
      }
      if (finishing.isNotEmpty || decoded['usage'] != null) {
        final terminal = {
          ...decoded,
          'choices': [
            for (final choice in finishing)
              {...choice, 'delta': <String, dynamic>{}},
          ],
        };
        // Some providers attach cumulative usage to every native delta.
        // A newer snapshot supersedes the last usage-only frame. Never
        // replace a choice finish or charge all the repeated envelopes.
        if (pendingUsageUnits > 0 && decoded['usage'] != null) {
          terminalFrames.removeLast();
          _bufferedUnits -= pendingUsageUnits;
        }
        pendingUsageUnits = 0;
        final units = jsonEncode(terminal).length;
        if (_reserve(units)) {
          terminalFrames.add(terminal);
          if (_sawNative && finishing.isEmpty) pendingUsageUnits = units;
        } else {
          _failure ??= DsmlFailure.bufferLimit;
          final safeTerminal = _withoutToolFinish(terminal);
          if (safeTerminal != null) yield _event(safeTerminal);
        }
      } else if (choices.isEmpty) {
        yield frame;
      }
    }

    if (upstreamError) {
      if (done != null) yield done;
      return;
    }
    for (final entry in _choices.entries) {
      final state = entry.value;
      final visible = state.parser.finish();
      _observe(state, null);
      if (visible.isNotEmpty) {
        yield _event(_deltaChunk(header, entry.key, {'content': visible}));
      }
      if (state.parser.sawDsml && state.finishReason == null) {
        _failure ??= DsmlFailure.truncated;
      }
      final native = state.native;
      if (native != null) {
        _failure ??= done == null
            ? DsmlFailure.truncated
            : native.validate(state.finishReason);
      }
    }

    if (_failure == null) {
      for (final entry in _choices.entries) {
        final native = entry.value.native;
        if (native != null) yield _event(native.complete());
        final calls = entry.value.calls;
        if (calls.isEmpty) continue;
        yield _event(
          _deltaChunk(header, entry.key, {
            'tool_calls': [
              for (final (index, call) in calls.indexed)
                {...call, 'index': index},
            ],
          }),
        );
      }
    }
    for (final chunk in terminalFrames) {
      if (_failure != null) {
        final safeTerminal = _withoutToolFinish(chunk);
        if (safeTerminal != null) yield _event(safeTerminal);
        continue;
      }
      for (final choice
          in (chunk['choices'] as List).cast<Map<String, dynamic>>()) {
        if (_choices[choice['index']]?.calls.isNotEmpty == true) {
          choice['finish_reason'] = 'tool_calls';
        }
      }
      yield _event(chunk);
    }
    if (_failure case final failure?) {
      _logFailure();
      yield _event(failure.toError());
    }
    if (done != null) yield done;
  }

  _ChoiceContent _choice(int index) {
    final previous = _choices[index];
    if (previous != null) return previous;
    final calls = <Map<String, dynamic>>[];
    final state = _ChoiceContent(
      DsmlContent(_toolNames, _reserve, (name, arguments) {
        if (_failure != null ||
            !_reserve(name.length + arguments.length + 96)) {
          return false;
        }
        final id = List.generate(
          16,
          (_) => _random.nextInt(256),
        ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
        calls.add({
          'id': 'call_dsml_$id',
          'type': 'function',
          'function': {'name': name, 'arguments': arguments},
        });
        return true;
      }),
      calls,
    );
    if (_choices.length < _maxChoices) {
      _choices[index] = state;
    } else {
      _failure ??= DsmlFailure.bufferLimit;
    }
    return state;
  }

  bool _checkNative(Map<String, dynamic> message) {
    final tools = message['tool_calls'];
    final native =
        (tools is List ? tools.isNotEmpty : tools != null) ||
        message['function_call'] != null;
    if (native) {
      _sawNative = true;
      if (_sawDsml) _failure = DsmlFailure.mixedToolCalls;
    }
    return native;
  }

  void _observe(_ChoiceContent state, Object? finishReason) {
    state.finishReason = finishReason ?? state.finishReason;
    if (!state.parser.sawDsml) return;
    _sawDsml = true;
    if (_sawNative) {
      _failure = DsmlFailure.mixedToolCalls;
    } else if (state.finishReason == 'length') {
      _failure ??= DsmlFailure.truncated;
    } else if (state.parser.failure case final failure?) {
      _failure ??= failure;
    } else if (state.finishReason != null &&
        state.finishReason != 'stop' &&
        state.finishReason != 'tool_calls') {
      _failure ??= DsmlFailure.unexpectedFinish;
    }
  }

  bool _reserve(int units) {
    if (_bufferedUnits + units > _maxBufferedUnits) return false;
    _bufferedUnits += units;
    return true;
  }

  void _logFailure() {
    final ends = _choices.values
        .map(
          (state) => switch (state.finishReason) {
            'stop' ||
            'length' ||
            'tool_calls' ||
            'content_filter' => state.finishReason,
            null => 'missing',
            _ => 'other',
          },
        )
        .toSet();
    _log(
      Level.WARNING,
      '[ADAPTER] DeepSeek response format - category=${_failure!.reason}, '
      'choices=${_choices.length}, finish=${ends.join(",")}',
    );
  }

  static Map<String, dynamic> _chunkHeader(Map<String, dynamic> chunk) => {
    for (final key in const [
      'id',
      'object',
      'created',
      'model',
      'system_fingerprint',
      'service_tier',
    ])
      if (chunk.containsKey(key)) key: chunk[key],
  };

  static Map<String, dynamic> _deltaChunk(
    Map<String, dynamic> header,
    int index,
    Map<String, dynamic> delta,
  ) => {
    ...header,
    'choices': [
      {'index': index, 'delta': delta, 'finish_reason': null},
    ],
  };

  static Map<String, dynamic>? _withoutToolFinish(Map<String, dynamic> chunk) {
    final choices = (chunk['choices'] as List)
        .where((choice) => choice['finish_reason'] == 'length')
        .toList();
    return choices.isEmpty && chunk['usage'] == null
        ? null
        : {...chunk, 'choices': choices};
  }

  static List<int> _event(Map<String, dynamic> chunk) =>
      utf8.encode('data: ${jsonEncode(chunk)}\n\n');
}

class _ChoiceContent {
  _ChoiceContent(this.parser, this.calls);

  final DsmlContent parser;
  _NativeChoice? native;
  final List<Map<String, dynamic>> calls;
  Object? finishReason;
}

/// Request-local telemetry. The nonce is never included in logs.
final class _StagedProgress {
  static const prefix = ': lite-oneapi-staged-v1 ';
  static final _identifier = RegExp(r'^[A-Za-z0-9_-]{22,48}$');
  static _StagedProgress? fromContext(Object? value) {
    if (value case (final String id, final String nonce)) {
      if (_identifier.hasMatch(id) && _identifier.hasMatch(nonce)) {
        return _StagedProgress(id, nonce);
      }
    }
    return null;
  }

  _StagedProgress(this.id, this.nonce);
  final String id;
  final String nonce;
  final _clock = Stopwatch()..start();
  int get elapsedMs => _clock.elapsedMilliseconds;
  int? lastUpstreamMs;
  int? _lastStagedMs;
  int _units = 0;
  int? _lastFragment;
  int _repeats = 0;
  int _suppressed = 0;

  List<int>? admit(int units, int fragment) {
    _lastStagedMs = elapsedMs;
    _units += units;
    // Equal adjacent deltas may be legitimate repeated string contents.
    // Bound how long they can claim progress without altering the payload.
    _repeats = fragment == _lastFragment ? _repeats + 1 : 1;
    _lastFragment = fragment;
    if (_repeats > 16) {
      _suppressed++;
      return null;
    }
    return utf8.encode(
      '$prefix$nonce $_units $lastUpstreamMs $_lastStagedMs\n\n',
    );
  }

  void finish(
    void Function(Level, String) log,
    int bufferedUnits,
    int nativeCalls,
  ) {
    log(
      Level.INFO,
      '[ADAPTER] DeepSeek stream attempt=$id elapsedMs=$elapsedMs '
      'lastUpstreamMs=$lastUpstreamMs lastStagedMs=$_lastStagedMs '
      'stagedUnits=$_units suppressedRepeats=$_suppressed '
      'bufferedUnits=$bufferedUnits nativeCalls=$nativeCalls',
    );
  }
}
