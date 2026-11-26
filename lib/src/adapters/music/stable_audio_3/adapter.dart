import '../../../media/model.dart';
import '../../../music/model.dart';
import '../adapter.dart';

class StableAudio3Adapter extends MusicAdapter {
  const StableAudio3Adapter();

  @override
  bool get requiresKey => false;

  @override
  Map<String, MusicCapability> get parameters => const {
    'prompt': MusicCapability(
      'string',
      required: true,
      minLength: 1,
      maxLength: 4000,
    ),
    'duration': MusicCapability('number', unit: 'seconds', min: 1, max: 120),
    'seed': MusicCapability('integer', min: -1, max: 9007199254740991),
    'instrumental': MusicCapability('boolean', support: 'prompt'),
    'output_format': MusicCapability('string', allowedValues: ['wav']),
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
    final prompt = input.text('prompt')!;
    final response = await context.postWav('generate', {
      'model': context.model.upstreamModel,
      'prompt': prompt,
      'duration': ?input.number('duration'),
      'seed': ?input.integer('seed'),
      'instrumental': ?input.flag('instrumental'),
    });
    final headers = response.headers;
    final duration = num.tryParse(headers['x-audio-duration'] ?? '');
    final sampleRate = int.tryParse(headers['x-audio-sample-rate'] ?? '');
    final channels = int.tryParse(headers['x-audio-channels'] ?? '');
    yield await context.audio(
      response,
      expectedFormat: 'wav',
      metadata: {
        'duration': ?observedMusicDuration(duration),
        'sample_rate': ?observedMusicInteger(sampleRate),
        'channels': ?observedMusicInteger(channels),
      },
    );
  }
}
