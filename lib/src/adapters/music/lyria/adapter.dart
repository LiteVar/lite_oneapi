import 'dart:convert';

import '../../../media/model.dart';
import '../../../music/model.dart';
import '../adapter.dart';

class LyriaMusicAdapter extends MusicAdapter {
  const LyriaMusicAdapter();

  @override
  Map<String, MusicCapability> get parameters => const {
    'prompt': MusicCapability('string', required: true, minLength: 1),
    'lyrics': MusicCapability('string', support: 'prompt'),
    'instrumental': MusicCapability('boolean', support: 'prompt'),
    'duration': MusicCapability(
      'number',
      support: 'prompt',
      unit: 'seconds',
      min: 1,
    ),
    'bpm': MusicCapability('number', support: 'prompt', unit: 'bpm', min: 1),
    'key': MusicCapability('string', support: 'prompt', minLength: 1),
    'output_format': MusicCapability('string', allowedValues: ['mp3', 'wav']),
  };

  @override
  void validate(MusicRequest input) {
    if (nonEmptyString(input.text('prompt')) == null) {
      throw const MusicException.invalid('prompt', 'Supply a music prompt.');
    }
  }

  @override
  Stream<GeneratedMusicTrack> generate(
    MusicContext context,
    MusicRequest input,
  ) async* {
    final lyrics = nonEmptyString(input.text('lyrics'));
    final duration = input.number('duration');
    final bpm = input.number('bpm');
    final key = input.text('key');
    final format = input.text('output_format') ?? 'mp3';
    final prompt = [
      input.text('prompt')!,
      if (input.flag('instrumental') == true) 'Instrumental only, no vocals.',
      if (duration != null) 'Target duration: $duration seconds.',
      if (bpm != null) 'Tempo: $bpm BPM.',
      if (key != null) 'Musical key: $key.',
      if (lyrics != null) 'Sing these lyrics verbatim:\n$lyrics',
    ].join('\n\n');
    final result = await context.transport.json(
      'POST',
      context.model.uri('v1beta/interactions'),
      headers: {'x-goog-api-key': context.key!, 'api-revision': '2026-05-20'},
      body: {
        'model': context.model.upstreamModel,
        'input': prompt,
        'store': false,
        if (format == 'wav')
          'response_format': {'type': 'audio', 'mime_type': 'audio/wav'},
      },
      timeout: musicGenerationTimeout,
    );
    Json? audio;
    for (final step in array(result['steps']).whereType<Json>()) {
      if (step['type'] != 'model_output') continue;
      for (final part in array(step['content']).whereType<Json>()) {
        if (part['type'] == 'audio' && nonEmptyString(part['data']) != null) {
          audio = part;
        }
      }
    }
    if (audio == null) throw const MusicException.badUpstream();
    final mime = audio['mime_type'];
    final type = musicMediaType(format);
    if (mime != null && musicFormat(mime) != format) {
      throw const MusicException.badUpstream();
    }
    try {
      yield GeneratedMusicTrack(
        Stream.value(base64Decode(audio['data'] as String)),
        type,
        {'format': format},
      );
    } on FormatException {
      throw const MusicException.badUpstream();
    }
  }
}
