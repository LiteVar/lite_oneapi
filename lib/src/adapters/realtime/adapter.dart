import '../../realtime/route.dart';

typedef Event = Map<String, dynamic>;
typedef SendEvent = void Function(Event event);

Event errorEvent(
  String code,
  String message, {
  String? id,
  bool server = false,
}) => {
  'type': 'error',
  'event_id': 'evt_${DateTime.now().microsecondsSinceEpoch}',
  'error': {
    'type': server ? 'server_error' : 'invalid_request_error',
    'code': code,
    'message': message,
    'event_id': ?id,
  },
};

Event object(dynamic value) {
  if (value == null) return {};
  if (value is! Event) throw const FormatException('Expected a JSON object.');
  return Map.of(value);
}

const pcm = {'type': 'audio/pcm', 'rate': 24000};

String providerVoice(Object? voice) {
  final id = voice is Map ? voice['id'] : voice;
  if (id is! String || id.trim().isEmpty) {
    throw const FormatException('Expected a voice name or a custom voice ID.');
  }
  return id;
}

void checkPcm(Event audio) {
  for (final direction in ['input', 'output']) {
    final format = object(object(audio[direction])['format']);
    if ((format['type'] ?? 'audio/pcm') != 'audio/pcm' ||
        (format['rate'] ?? 24000) != 24000) {
      throw const FormatException('This adapter requires 24 kHz audio/pcm.');
    }
  }
}

abstract class RealtimeAdapter {
  final RealtimeRoute route;
  final SendEvent upstream;
  final SendEvent downstream;

  RealtimeAdapter(this.route, this.upstream, this.downstream);

  void start() {}
  void dispose() {}
  bool prepareInput(Event event) => true;
  void fromClient(Event event);
  void fromServer(Event event);

  void sendError(Event event) {
    final error = object(event['error'] is Event ? event['error'] : null);
    downstream({
      ...event,
      'type': 'error',
      'error': {
        'type': 'server_error',
        'message': event['message'] ?? event['error'] ?? 'Upstream error.',
        ...error,
        'code':
            (error['code'] ??
                    event['status_code'] ??
                    event['code'] ??
                    'upstream_error')
                .toString(),
      },
    });
  }
}
