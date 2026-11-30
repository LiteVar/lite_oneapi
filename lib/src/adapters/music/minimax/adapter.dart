import 'dart:typed_data';

import '../../../media/model.dart';
import '../../../music/model.dart';
import '../adapter.dart';

class MiniMaxMusicAdapter extends MusicAdapter {
  const MiniMaxMusicAdapter();

  @override
  Map<String, MusicCapability> get parameters => const {
    'prompt': MusicCapability('string', maxLength: 2000),
    'lyrics': MusicCapability('string', maxLength: 3500),
    'instrumental': MusicCapability('boolean'),
    'output_format': MusicCapability(
      'string',
      allowedValues: ['mp3', 'wav', 'pcm'],
    ),
    'sample_rate': MusicCapability(
      'integer',
      unit: 'Hz',
      allowedValues: [16000, 24000, 32000, 44100],
    ),
    'bitrate': MusicCapability(
      'integer',
      unit: 'bits_per_second',
      allowedValues: [32000, 64000, 128000, 256000],
    ),
  };

  @override
  List<Json> get constraints => const [
    {
      'when': [
        {'parameter': 'lyrics', 'operator': 'absent'},
      ],
      'require': ['prompt'],
    },
    {
      'when': [
        {
          'parameter': 'lyrics',
          'operator': 'equals',
          'value': {'string': ''},
        },
      ],
      'require': ['prompt'],
    },
  ];

  @override
  void validate(MusicRequest input) {
    if (nonEmptyString(input.text('prompt')) == null &&
        nonEmptyString(input.text('lyrics')) == null) {
      throw const MusicException.invalid(
        'prompt',
        'Supply a prompt or lyrics.',
      );
    }
  }

  @override
  Stream<GeneratedMusicTrack> generate(
    MusicContext context,
    MusicRequest input,
  ) async* {
    final prompt = nonEmptyString(input.text('prompt'));
    final lyrics = nonEmptyString(input.text('lyrics'));
    final instrumental = input.flag('instrumental');
    final autoLyrics = lyrics == null && instrumental != true;
    final format = input.text('output_format');
    final settings = <String, dynamic>{
      'format': ?format,
      'sample_rate': ?input.integer('sample_rate'),
      'bitrate': ?input.integer('bitrate'),
    };
    final response = await context.post('v1/music_generation', {
      'model': context.model.upstreamModel,
      'prompt': ?prompt,
      'lyrics': ?(autoLyrics ? '' : lyrics),
      'is_instrumental': ?instrumental,
      if (autoLyrics) 'lyrics_optimizer': true,
      'output_format': 'hex',
      'stream': false,
      if (settings.isNotEmpty) 'audio_setting': settings,
    }, timeout: const Duration(minutes: 10));
    final data = object(response['data']);
    final audio = data['audio'];
    if (object(response['base_resp'])['status_code'] != 0 ||
        data['status'] != 2 ||
        audio is! String) {
      throw const MusicException.badUpstream();
    }
    final extra = object(response['extra_info']);
    final duration = observedMusicDuration(extra['music_duration']);
    yield GeneratedMusicTrack(
      Stream.value(_decodeHex(audio)),
      musicMediaType(format ?? 'mp3'),
      {
        'format': format ?? 'mp3',
        if (duration != null) 'duration': duration / 1000,
        'sample_rate': ?observedMusicInteger(extra['music_sample_rate']),
        'bitrate': ?observedMusicInteger(extra['bitrate']),
        'channels': ?observedMusicInteger(extra['music_channel']),
      },
    );
  }

  Uint8List _decodeHex(String value) {
    if (value.isEmpty || value.length.isOdd) {
      throw const MusicException.badUpstream();
    }
    final bytes = Uint8List(value.length ~/ 2);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] =
          _nibble(value.codeUnitAt(i * 2)) * 16 +
          _nibble(value.codeUnitAt(i * 2 + 1));
    }
    return bytes;
  }

  int _nibble(int value) => switch (value) {
    >= 48 && <= 57 => value - 48,
    >= 65 && <= 70 => value - 55,
    >= 97 && <= 102 => value - 87,
    _ => throw const MusicException.badUpstream(),
  };
}
