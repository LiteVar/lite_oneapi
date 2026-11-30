import '../../../media/model.dart';
import '../../../music/model.dart';
import '../adapter.dart';

enum _GenerationMode {
  song('song', 'generate'),
  prompt('song', 'easy-generate'),
  instrumental('instrumental', 'generate');

  final String resource;
  final String operation;

  const _GenerationMode(this.resource, this.operation);

  static _GenerationMode fromInput(MusicRequest input) {
    if (input.flag('instrumental') == true) return instrumental;
    return nonEmptyString(input.text('lyrics')) == null ? prompt : song;
  }
}

class MurekaMusicAdapter extends MusicAdapter {
  const MurekaMusicAdapter();

  @override
  Map<String, MusicCapability> get parameters => const {
    'prompt': MusicCapability('string', maxLength: 2000),
    'lyrics': MusicCapability('string', maxLength: 5000),
    'instrumental': MusicCapability('boolean'),
    'duration': MusicCapability('integer', unit: 'seconds', min: 120, max: 300),
    'n': MusicCapability('integer', min: 1, max: 3),
    'output_format': MusicCapability('string', allowedValues: ['mp3', 'wav']),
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
    final mode = _GenerationMode.fromInput(input);
    final prompt = nonEmptyString(input.text('prompt'));
    if (mode != _GenerationMode.song && prompt == null) {
      throw const MusicException.invalid('prompt', 'Supply a music prompt.');
    }
    if (mode != _GenerationMode.prompt &&
        prompt != null &&
        prompt.runes.length > 1024) {
      throw const MusicException.invalid(
        'prompt',
        'Mureka accepts up to 1024 prompt characters for lyrics or instrumental generation.',
      );
    }
  }

  @override
  Stream<GeneratedMusicTrack> generate(
    MusicContext context,
    MusicRequest input,
  ) async* {
    final mode = _GenerationMode.fromInput(input);
    final format = input.text('output_format') ?? 'mp3';
    var result = await context.post('v1/${mode.resource}/${mode.operation}', {
      'model': context.model.upstreamModel,
      'prompt': ?nonEmptyString(input.text('prompt')),
      if (mode == _GenerationMode.song) 'lyrics': input.text('lyrics'),
      'n': input.integer('n') ?? 1,
      'duration': ?input.integer('duration'),
    });
    final id = result['id'];
    if (id is! String || !_taskId.hasMatch(id)) {
      throw const MusicException.badUpstream();
    }
    final query = context.model.uri('v1/${mode.resource}/query/$id');
    final elapsed = Stopwatch()..start();
    while (true) {
      switch (result['status']) {
        case 'succeeded':
          final choices = array(result['choices']);
          if (choices.isEmpty || choices.length > 3) {
            throw const MusicException.badUpstream();
          }
          for (final choice in choices) {
            yield await _download(context, object(choice), format);
          }
          return;
        case 'failed' || 'cancelled':
          throw const MusicException(
            502,
            'generation_failed',
            'Mureka did not generate a track.',
          );
        case 'timeouted':
          throw _timeout;
        case 'preparing' || 'queued' || 'running' || 'streaming' || 'reviewing':
          if (elapsed.elapsed >= musicGenerationTimeout) throw _timeout;
          await Future<void>.delayed(const Duration(seconds: 3));
          result = await context.transport.json(
            'GET',
            query,
            headers: context.bearer,
          );
        default:
          throw const MusicException.badUpstream();
      }
    }
  }

  Future<GeneratedMusicTrack> _download(
    MusicContext context,
    Json choice,
    String format,
  ) async {
    final url = nonEmptyString(choice[format == 'wav' ? 'wav_url' : 'url']);
    final uri = url == null ? null : Uri.tryParse(url);
    if (uri == null || !_assetOriginAllowed(uri, context.model.baseUrl)) {
      throw const MusicException.badUpstream();
    }
    final response = await context.transport.download(
      uri,
      followRedirects: false,
    );
    final duration = observedMusicDuration(choice['duration']);
    final lines = [
      for (final section in array(choice['lyrics_sections']).whereType<Json>())
        for (final line in array(section['lines']).whereType<Json>())
          ?nonEmptyString(line['text']),
    ];
    final lyrics =
        nonEmptyString(choice['lyrics']) ??
        (lines.isEmpty ? null : lines.join('\n'));
    return context.audio(
      response,
      expectedFormat: format,
      metadata: {
        if (duration != null) 'duration': duration / 1000,
        'title': ?nonEmptyString(choice['title']),
        'lyrics': ?lyrics,
      },
    );
  }

  bool _assetOriginAllowed(Uri uri, Uri baseUrl) {
    if (!const {'https', 'http'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      return false;
    }
    if (uri.origin == baseUrl.origin) return true;
    return uri.scheme == 'https' &&
        uri.port == 443 &&
        (uri.host.endsWith('.mureka.ai') || uri.host.endsWith('.mureka.cn'));
  }

  static final _taskId = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
  static const _timeout = MusicException(
    504,
    'generation_timeout',
    'Mureka did not finish in time.',
  );
}
