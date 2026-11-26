import 'dart:convert';

import '../../../media/model.dart';
import '../../../music/model.dart';
import '../adapter.dart';

class AudioCppMusicAdapter extends MusicAdapter {
  final bool _yue2;

  const AudioCppMusicAdapter.yue2() : _yue2 = true;
  const AudioCppMusicAdapter.magenta() : _yue2 = false;

  @override
  bool get requiresKey => false;

  static const _commonParameters = {
    'prompt': MusicCapability('string', required: true, minLength: 1),
    'output_format': MusicCapability('string', allowedValues: ['wav']),
  };

  @override
  Map<String, MusicCapability> get parameters => _yue2
      ? const {
          ..._commonParameters,
          'lyrics': MusicCapability('string'),
          'instrumental': MusicCapability('boolean'),
          'seed': MusicCapability('integer', min: 0, max: 9007199254740991),
        }
      : const {
          ..._commonParameters,
          'duration': MusicCapability(
            'number',
            unit: 'seconds',
            min: 0.04,
            max: 360,
          ),
          'seed': MusicCapability('integer', min: 0, max: 4294967295),
          'instrumental': MusicCapability('boolean', allowedValues: [true]),
        };

  @override
  Map<String, MusicCapability> get providerOptions => _yue2
      ? const {
          'cot': MusicCapability(
            'string',
            allowedValues: ['off', 'melody', 'full'],
          ),
        }
      : const {};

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
    final prompt = input.text('prompt')!;
    final seed = input.integer('seed');
    final request = _yue2
        ? {
            'text': input.text('lyrics') ?? '',
            'seed': ?seed,
            'options': {'style': prompt, ...input.options},
          }
        : {
            'text': prompt,
            'options': {
              'duration_sec': ?input.number('duration'),
              'seed': ?seed,
            },
          };
    final result = await context.transport.json(
      'POST',
      context.model.uri('v1/tasks/run'),
      headers: context.bearer,
      body: {'model': context.model.upstreamModel, 'request': request},
      timeout: musicGenerationTimeout,
      // A 6-minute 48 kHz stereo WAV grows to about 88 MiB as base64.
      responseLimit: 100 * 1024 * 1024,
    );
    final encoded = nonEmptyString(result['audio']);
    if (encoded == null) throw const MusicException.badUpstream();
    final List<int> bytes;
    try {
      bytes = base64Decode(encoded);
    } on FormatException {
      throw const MusicException.badUpstream();
    }
    if (bytes.length < 12 ||
        String.fromCharCodes(bytes, 0, 4) != 'RIFF' ||
        String.fromCharCodes(bytes, 8, 12) != 'WAVE') {
      throw const MusicException.badUpstream();
    }
    final duration = observedMusicDuration(
      object(result['timing'])['audio_duration_ms'],
    );
    yield GeneratedMusicTrack(Stream.value(bytes), 'audio/wav', {
      'format': 'wav',
      if (duration != null) 'duration': duration / 1000,
      'sample_rate': ?observedMusicInteger(result['sample_rate']),
      'channels': ?observedMusicInteger(result['channels']),
    });
  }
}
