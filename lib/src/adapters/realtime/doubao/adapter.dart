import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import '../../../realtime/audio.dart';
import '../adapter.dart';

/// Doubao Voice's JSON duplex protocol. The older binary protocol uses a
/// different handshake and is not interchangeable with this endpoint.
class DoubaoAdapter extends RealtimeAdapter {
  DoubaoAdapter(super.route, super.upstream, super.downstream);

  String _voice = 'zh_female_vv_jupiter_bigtts';
  String? _sessionId;
  bool _muted = false;
  bool _committed = false;
  Timer? _idle;
  Timer? _timer;
  final _queue = Queue<Event>();
  final _partial = BytesBuilder();
  PcmDownsampler _resampler = PcmDownsampler();
  static const _packetBytes = 640; // 20 ms, 16 kHz, signed 16-bit mono.

  @override
  void start() {
    upstream({'type': 'session.create', 'session': _configure({})});
  }

  Event _configure(Event config) {
    final audio = object(config['audio']);
    checkPcm(audio);
    final output = object(audio['output']);
    if (config['output_modalities'] case final List modes) {
      if (!modes.contains('audio')) {
        throw const FormatException('Doubao duplex requires audio output.');
      }
    }
    if (output.containsKey('voice')) _voice = providerVoice(output['voice']);
    return {
      if (_sessionId != null) 'id': _sessionId,
      'model': route.upstreamModel,
      for (final name in ['instructions', 'tools', 'extension'])
        if (config.containsKey(name)) name: config[name],
      'audio': {
        'input': {
          'format': {'type': 'pcm', 'rate': 16000},
        },
        'output': {
          'format': {'type': 'pcm_s16le', 'rate': 24000},
          'voice': _voice,
          if (output['speed'] is num)
            'speed': ((output['speed'] - 1) * 100).round().clamp(-50, 100),
        },
      },
    };
  }

  @override
  void fromClient(Event event) {
    switch (event['type']) {
      case 'session.update':
        upstream({...event, 'session': _configure(object(event['session']))});
      case 'input_audio_buffer.append':
        _append(decodePcm(event['audio']));
        _committed = false;
      case 'input_audio_buffer.commit':
        if (_queue.length >= 500) {
          throw const FormatException('Audio buffer full.');
        }
        _flushPartial();
        _resampler = PcmDownsampler();
        _queue.add(event);
        _committed = true;
        _pump();
      case 'response.create':
        // A forced end of speech already initiates the response.
        if (!_committed) {
          throw const FormatException(
            'Doubao duplex responds automatically after speech.',
          );
        }
        _committed = false;
      case 'response.cancel':
        upstream(event);
      case 'conversation.item.create':
        throw const FormatException(
          'Doubao duplex requires paired history. Use speech input.',
        );
      default:
        throw const FormatException('Unsupported Doubao duplex event.');
    }
  }

  void _append(Uint8List input) {
    if (_queue.length + (input.length / 960).ceil() > 500) {
      throw const FormatException(
        'Send audio in real time. Audio buffer full.',
      );
    }
    final data = _resampler.convert(input);
    for (var offset = 0; offset < data.length;) {
      final end = (offset + _packetBytes - _partial.length).clamp(
        0,
        data.length,
      );
      _partial.add(Uint8List.sublistView(data, offset, end));
      if (_partial.length == _packetBytes) _flushPartial();
      offset = end;
    }
    _pump();
  }

  void _flushPartial() {
    if (_partial.isEmpty) return;
    final packet = Uint8List(_packetBytes)..setAll(0, _partial.takeBytes());
    _queue.add({
      'type': 'input_audio_buffer.append',
      'audio': base64Encode(packet),
    });
  }

  void _pump() {
    if (_timer != null || _queue.isEmpty) return;
    _idle?.cancel();
    while (_queue.isNotEmpty) {
      final event = _queue.removeFirst();
      if (event['type'] == 'input_audio_buffer.append') {
        if (_muted) upstream({'type': 'input_audio_unmute.commit'});
        _muted = false;
        upstream(event);
        _timer = Timer(const Duration(milliseconds: 20), () {
          _timer = null;
          if (_queue.isEmpty) {
            _scheduleMute();
          } else {
            _pump();
          }
        });
        return;
      }
      upstream(event);
    }
    _scheduleMute();
  }

  void _scheduleMute() {
    _idle?.cancel();
    _idle = Timer(const Duration(milliseconds: 400), () {
      if (!_muted) upstream({'type': 'input_audio_mute.commit'});
      _muted = true;
    });
  }

  @override
  void fromServer(Event event) {
    switch (event['type']) {
      case 'session.created':
      case 'session.updated':
        if (event['type'] == 'session.created') _scheduleMute();
        final session = object(event['session']);
        if (session['id'] is String) _sessionId = session['id'];
        downstream({
          ...event,
          'session': {
            ...session,
            'model': route.model,
            'type': 'realtime',
            'output_modalities': ['audio'],
            'audio': {
              'input': {
                'format': pcm,
                'turn_detection': {'type': 'server_vad'},
              },
              'output': {'format': pcm, 'voice': _voice},
            },
          },
        });
      case 'response.canceled':
      case 'response.done':
        final cancelled = event['type'] == 'response.canceled';
        downstream({
          ...event,
          'type': 'response.done',
          'response': {
            'object': 'realtime.response',
            if (event['response_id'] != null) 'id': event['response_id'],
            'status': cancelled ? 'cancelled' : 'completed',
            'output': [],
            if (event['usage'] != null) 'usage': event['usage'],
            ...object(event['response']),
          },
        });
      case 'response.output_text.delta':
      case 'response.output_text.done':
        downstream({
          ...event,
          'type': event['type'].replaceFirst(
            'output_text',
            'output_audio_transcript',
          ),
          if (event['text'] != null) 'transcript': event['text'],
        });
      case 'conversation.item.input_audio_transcription.started':
        downstream({...event, 'type': 'input_audio_buffer.speech_started'});
      case 'error':
        sendError(event);
      default:
        downstream(event);
    }
  }

  @override
  void dispose() {
    _idle?.cancel();
    _timer?.cancel();
    _queue.clear();
  }
}
