import '../../../media/model.dart';
import '../../../music/model.dart';
import '../adapter.dart';

class LocalMiniMaxMusicAdapter extends MusicAdapter {
  const LocalMiniMaxMusicAdapter();

  @override
  bool get requiresKey => false;

  @override
  Map<String, MusicCapability> get parameters => const {
    'prompt': MusicCapability('string', required: true, minLength: 1),
    'lyrics': MusicCapability('string', minLength: 1),
    'instrumental': MusicCapability('boolean', support: 'prompt'),
    'seed': MusicCapability('integer', min: 0, max: 9007199254740991),
    'output_format': MusicCapability('string', allowedValues: ['wav']),
  };

  @override
  Map<String, MusicCapability> get providerOptions => const {
    'max_new_tokens': MusicCapability('integer', min: 1, max: 9000),
  };

  @override
  List<Json> get constraints => const [
    {
      'when': [
        {'parameter': 'instrumental', 'operator': 'absent'},
      ],
      'require': ['lyrics'],
    },
    {
      'when': [
        {
          'parameter': 'instrumental',
          'operator': 'equals',
          'value': {'boolean': false},
        },
      ],
      'require': ['lyrics'],
    },
  ];

  @override
  void validate(MusicRequest input) {
    if (nonEmptyString(input.text('prompt')) == null) {
      throw const MusicException.invalid('prompt', 'Supply a music prompt.');
    }
    if (input.flag('instrumental') != true &&
        nonEmptyString(input.text('lyrics')) == null) {
      throw const MusicException.invalid(
        'lyrics',
        'Supply lyrics or set instrumental to true.',
      );
    }
  }

  @override
  Stream<GeneratedMusicTrack> generate(
    MusicContext context,
    MusicRequest input,
  ) async* {
    final instrumental = input.flag('instrumental') == true;
    final prompt = input.text('prompt')!;
    final maxFrames = (input.options['max_new_tokens'] as num?)?.toInt();
    final response = await context.postWav('v1/audio/speech', {
      'model': context.model.upstreamModel,
      'input': instrumental ? '[Intro]\n(instrumental)' : input.text('lyrics'),
      'instructions': instrumental
          ? '$prompt\nInstrumental only, no vocals.'
          : prompt,
      'response_format': 'wav',
      'stream': false,
      'seed': ?input.integer('seed'),
      'max_new_tokens': ?maxFrames,
    });
    yield await context.audio(response, expectedFormat: 'wav');
  }
}
