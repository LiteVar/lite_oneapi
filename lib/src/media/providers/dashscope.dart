import '../adapter.dart';
import '../model.dart';
import '../route.dart';
import '../transport.dart';

class DashScopeMediaAdapter extends MediaAdapter {
  const DashScopeMediaAdapter();

  static const _async = {'x-dashscope-async': 'enable'};

  @override
  Set<String> parameters(MediaKind kind) => switch (kind) {
    MediaKind.images => {
      'size',
      'resolution',
      'aspect_ratio',
      'n',
      'input_references',
    },
    MediaKind.videos => {
      'resolution',
      'aspect_ratio',
      'duration',
      'generate_audio',
      'seed',
      'frame_images',
      'input_references',
    },
  };

  @override
  Future<MediaImages> generateImage(
    MediaContext context,
    MediaInput input,
  ) async {
    final hasSize =
        input.size != null ||
        input.resolution != null ||
        input.aspectRatio != null;
    final dimensions = hasSize ? imageDimensions(input) : null;
    final asyncImages = context.model.settings['asyncImages'] == true;
    final result = await context.post(
      '/api/v1/services/aigc/multimodal-generation/generation',
      {
        'model': context.model.upstreamModel,
        'input': {
          'messages': [
            {
              'role': 'user',
              'content': [
                for (final reference in input.references)
                  {'image': reference.url},
                {'text': input.prompt},
              ],
            },
          ],
        },
        'parameters': {
          'n': input.n,
          'response_format': asyncImages ? 'url' : input.responseFormat,
          if (dimensions != null)
            'size': '${dimensions.width}*${dimensions.height}',
        },
      },
      headers: asyncImages ? _async : const {},
      timeout: asyncImages ? mediaQueryTimeout : mediaImageTimeout,
    );
    _check(result);
    final output = object(result['output']);
    if (output['task_id'] != null) {
      return waitForImages(
        context,
        submittedTask(output['task_id'], output['task_status']),
        (id) async {
          final result = await _task(context, id);
          return MediaTask(
            id,
            mediaStatus(result['task_status']),
            assets: _images(result),
            error: mediaError(result),
          );
        },
      );
    }
    return MediaImages(_images(output));
  }

  @override
  Future<MediaTask> submitVideo(MediaContext context, MediaInput input) async {
    final media = [
      for (final frame in input.frames.entries)
        {'type': frame.key, 'url': frame.value},
      for (final reference in input.videoReferences)
        {
          'type': 'reference_${reference.type.split('_').first}',
          'url': reference.url,
        },
    ];
    final result = await context.post(
      '/api/v1/services/aigc/video-generation/video-synthesis',
      {
        'model': context.model.upstreamModel,
        'input': {'prompt': input.prompt, if (media.isNotEmpty) 'media': media},
        'parameters': {
          if (input.resolution != null)
            'resolution': input.resolution!.toUpperCase(),
          if (input.aspectRatio != null) 'ratio': input.aspectRatio,
          if (input.duration != null) 'duration': input.duration,
          if (input.generateAudio != null) 'audio': input.generateAudio,
          if (input.seed != null) 'seed': input.seed,
        },
      },
      headers: _async,
    );
    _check(result);
    final output = object(result['output']);
    return submittedTask(output['task_id'], output['task_status']);
  }

  @override
  Future<MediaTask> queryVideo(MediaContext context, String id) async {
    final output = await _task(context, id);
    final url = nonEmptyString(output['video_url']);
    return MediaTask(
      id,
      mediaStatus(output['task_status']),
      assets: url == null
          ? const []
          : [MediaAsset.fromValue(url, mediaType: 'video/mp4')],
      error: mediaError(output),
    );
  }

  Future<Json> _task(MediaContext context, String id) async {
    final result = await context.get('/api/v1/tasks/$id');
    _check(result);
    return object(result['output']);
  }

  void _check(Json result) {
    if (nonEmptyString(result['code']) != null) {
      throw MediaException(
        502,
        mediaError(result) ?? 'DashScope rejected the request.',
      );
    }
  }

  List<MediaAsset> _images(Json output) {
    final contents = <dynamic>[];
    for (final choice in array(output['choices'])) {
      contents.addAll(array(object(object(choice)['message'])['content']));
    }
    return assetsFrom(contents, urlKey: 'image', defaultMediaType: 'image/png');
  }
}
