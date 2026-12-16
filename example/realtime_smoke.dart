import 'dart:convert';
import 'dart:io';

/// Run without arguments to check session setup. Optionally supply a short
/// mono 24 kHz PCM16LE recording to exercise speech input and audio output.
Future<void> main(List<String> args) async {
  final env = Platform.environment;
  final key = env['API_KEY'];
  final model = env['MODEL'];
  if (key == null || model == null || args.length > 1) {
    stderr.writeln(
      'Set API_KEY and MODEL, then run dart run example/realtime_smoke.dart [input.pcm]',
    );
    exitCode = 64;
    return;
  }
  final gateway = Uri.parse(env['GATEWAY_URL'] ?? 'ws://127.0.0.1:9517');
  final uri = gateway.replace(
    scheme: {'https', 'wss'}.contains(gateway.scheme) ? 'wss' : 'ws',
    path: '${gateway.path.replaceFirst(RegExp(r'/$'), '')}/v1/realtime',
    queryParameters: {'model': model},
  );
  final socket = await WebSocket.connect(
    uri.toString(),
    headers: {
      'Authorization': 'Bearer $key',
      'X-Adapter': ?env['ADAPTER'],
      'X-Base-URL': ?env['BASE_URL'],
      'X-Endpoint': ?env['REALTIME_ENDPOINT'],
      'X-Upstream-Api-Key': ?env['UPSTREAM_API_KEY'],
    },
  );
  void send(Map<String, dynamic> event) => socket.add(jsonEncode(event));

  var received = 0;
  try {
    await for (final frame in socket.timeout(const Duration(seconds: 30))) {
      final event = jsonDecode(frame as String);
      switch (event['type']) {
        case 'session.created':
          stdout.writeln('session.created');
          send({
            'type': 'session.update',
            'session': {
              'type': 'realtime',
              'output_modalities': ['audio'],
              'instructions': 'Please reply briefly.',
              if (args.isNotEmpty)
                'audio': {
                  'input': {'turn_detection': null},
                },
            },
          });
        case 'session.updated':
          stdout.writeln('session.updated');
          if (args.isEmpty) return;
          final file = await File(args.single).open();
          try {
            while (true) {
              final bytes = await file.read(960);
              if (bytes.isEmpty) break;
              send({
                'type': 'input_audio_buffer.append',
                'audio': base64Encode(bytes),
              });
              await Future<void>.delayed(const Duration(milliseconds: 20));
            }
          } finally {
            await file.close();
          }
          send({'type': 'input_audio_buffer.commit'});
          send({'type': 'response.create'});
        case 'response.output_audio.delta':
          received += base64Decode(event['delta']).length;
        case 'response.done':
          stdout.writeln('response.done ($received audio bytes)');
          if (received == 0 || event['response']?['status'] != 'completed') {
            exitCode = 1;
          }
          return;
        case 'error':
          stderr.writeln(event['error']?['message'] ?? 'Realtime error');
          exitCode = 1;
          return;
      }
    }
    throw StateError('Socket closed before the expected response.');
  } finally {
    await socket.close();
  }
}
