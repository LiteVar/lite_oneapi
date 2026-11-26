import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../../media/transport.dart';
import '../../../music/model.dart';
import '../adapter.dart';

class ElevenLabsMusicAdapter extends MusicAdapter {
  const ElevenLabsMusicAdapter();

  @override
  Map<String, MusicCapability> get parameters => const {
    'prompt': MusicCapability(
      'string',
      required: true,
      minLength: 1,
      maxLength: 4100,
    ),
    'duration': MusicCapability('number', unit: 'seconds', min: 3, max: 600),
    'instrumental': MusicCapability('boolean'),
    'output_format': MusicCapability('string', allowedValues: ['mp3']),
  };

  @override
  Stream<GeneratedMusicTrack> generate(
    MusicContext context,
    MusicRequest input,
  ) async* {
    final duration = input.number('duration');
    final format = input.text('output_format');
    final uri = context.model.uri('v1/music', {
      if (format == 'mp3') 'output_format': 'mp3_44100_128',
    });
    final request = http.Request('POST', uri)
      ..followRedirects = false
      ..headers.addAll({
        ...mediaJsonHeaders,
        'accept': 'audio/*',
        'xi-api-key': context.key!,
      })
      ..body = jsonEncode({
        'model_id': context.model.upstreamModel,
        'prompt': input.text('prompt'),
        if (duration != null) 'music_length_ms': (duration * 1000).round(),
        'force_instrumental': ?input.flag('instrumental'),
      });
    final response = await context.transport.sendBinary(
      request,
      timeout: const Duration(minutes: 10),
    );
    yield await context.audio(response, fallbackFormat: 'mp3');
  }
}
