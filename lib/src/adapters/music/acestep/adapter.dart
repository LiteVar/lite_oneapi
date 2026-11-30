import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

import '../../../media/model.dart';
import '../../../music/model.dart';
import '../adapter.dart';

class AceStepMusicAdapter extends MusicAdapter {
  const AceStepMusicAdapter();

  @override
  bool get requiresKey => false;

  @override
  Map<String, MusicCapability> get parameters => const {
    'prompt': MusicCapability('string', required: true, minLength: 1),
    'lyrics': MusicCapability('string'),
    'instrumental': MusicCapability('boolean'),
    'duration': MusicCapability('number', unit: 'seconds', min: 10, max: 240),
    'bpm': MusicCapability('integer', unit: 'bpm', min: 30, max: 300),
    'key': MusicCapability('string', minLength: 1),
    'time_signature': MusicCapability(
      'string',
      allowedValues: ['2/4', '3/4', '4/4', '6/8'],
    ),
    'language': MusicCapability('string', allowedValues: ['en', 'zh', 'ja']),
    'seed': MusicCapability('integer', min: 0, max: 4294967295),
    'n': MusicCapability('integer', min: 1, max: 2),
    'output_format': MusicCapability(
      'string',
      allowedValues: ['mp3', 'wav', 'flac'],
    ),
    'input_references': MusicCapability(
      'array',
      maxItems: 1,
      roles: ['style'],
      mediaTypes: ['audio/wav', 'audio/mpeg'],
      maxBytes: 8 * 1024 * 1024,
    ),
  };

  @override
  Map<String, MusicCapability> get providerOptions => const {
    'thinking': MusicCapability('boolean'),
    'inference_steps': MusicCapability('integer', min: 1, max: 50),
    'guidance_scale': MusicCapability('number', min: 1, max: 15),
  };

  @override
  Stream<GeneratedMusicTrack> generate(
    MusicContext context,
    MusicRequest input,
  ) async* {
    final seed = input.integer('seed');
    final fields = <String, dynamic>{
      'model': context.model.upstreamModel,
      'task_type': 'text2music',
      'prompt': input.text('prompt'),
      'lyrics': ?(input.flag('instrumental') == true
          ? '[Instrumental]'
          : input.text('lyrics')),
      'audio_duration': ?input.number('duration'),
      'bpm': ?input.integer('bpm'),
      'key_scale': ?input.text('key'),
      'time_signature': ?input.text('time_signature')?.split('/').first,
      'vocal_language': ?input.text('language'),
      'seed': ?seed,
      if (seed != null) 'use_random_seed': false,
      'batch_size': input.integer('n') ?? 1,
      'audio_format': ?input.text('output_format'),
      ...input.options,
    };
    final result = await _submit(context, fields, input.references.firstOrNull);
    final upstreamId = nonEmptyString(object(_data(result))['task_id']);
    if (upstreamId == null) throw const MusicException.badUpstream();

    final timer = Stopwatch()..start();
    while (timer.elapsed < const Duration(hours: 1)) {
      final json = await context.post('query_result', {
        'task_id_list': [upstreamId],
      });
      final row = array(_data(json))
          .map(object)
          .where((job) => job['task_id'] == upstreamId)
          .firstOrNull;
      switch (row?['status']) {
        case 0:
          await Future<void>.delayed(const Duration(seconds: 2));
          continue;
        case 1:
          final raw = row!['result'];
          final tracks = raw is String ? jsonDecode(raw) : raw;
          if (tracks is! List || tracks.isEmpty || tracks.length > 2) {
            throw const MusicException.badUpstream();
          }
          for (final track in tracks) {
            yield await _download(context, object(track));
          }
          return;
        case 2:
          throw const MusicException(
            502,
            'generation_failed',
            'ACE-Step failed to generate music.',
          );
        default:
          throw const MusicException.badUpstream();
      }
    }
    throw const MusicException(
      504,
      'generation_timeout',
      'ACE-Step did not finish in time.',
    );
  }

  Future<Json> _submit(
    MusicContext context,
    Json fields,
    MusicReference? reference,
  ) {
    if (reference == null) return context.post('release_task', fields);
    final format = reference.mediaType == 'audio/wav' ? 'wav' : 'mp3';
    final request =
        http.MultipartRequest('POST', context.model.uri('release_task'))
          ..followRedirects = false
          ..headers.addAll(context.bearer)
          ..fields.addAll(
            fields.map((key, value) => MapEntry(key, value.toString())),
          )
          ..files.add(
            http.MultipartFile.fromBytes(
              'reference_audio',
              reference.bytes,
              filename: 'reference.$format',
              contentType: MediaType.parse(reference.mediaType),
            ),
          );
    return context.transport.sendJson(request);
  }

  Object? _data(Json json) {
    if (json['code'] != 200) throw const MusicException.badUpstream();
    return json['data'];
  }

  Future<GeneratedMusicTrack> _download(
    MusicContext context,
    Json track,
  ) async {
    final link = nonEmptyString(track['url']) ?? nonEmptyString(track['file']);
    final uri = link == null ? null : Uri.tryParse(link);
    final path = uri?.queryParameters['path'];
    if (uri == null ||
        !uri.path.endsWith('/v1/audio') ||
        path == null ||
        path.isEmpty) {
      throw const MusicException.badUpstream();
    }
    final response = await context.transport.download(
      context.model.uri('v1/audio', {'path': path}),
      headers: context.bearer,
      followRedirects: false,
    );
    final format = path.split('.').last.toLowerCase();
    return context.audio(
      response,
      fallbackFormat: const {'mp3', 'wav', 'flac'}.contains(format)
          ? format
          : null,
      metadata: {'lyrics': ?nonEmptyString(track['lyrics'])},
    );
  }
}
