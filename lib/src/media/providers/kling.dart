import '../adapter.dart';
import '../model.dart';
import '../route.dart';
import '../transport.dart';

class KlingMediaAdapter extends MediaAdapter {
  const KlingMediaAdapter();

  @override
  Set<String> parameters(MediaKind kind) => switch (kind) {
    MediaKind.images => {'aspect_ratio', 'resolution', 'n', 'input_references'},
    MediaKind.videos => {
      'aspect_ratio',
      'resolution',
      'duration',
      'frame_images',
      'input_references',
    },
  };

  @override
  Future<MediaImages> generateImage(
    MediaContext context,
    MediaInput input,
  ) async {
    final model = mediaId(context.model.upstreamModel);
    final result = await context.post('/image-generation/$model', {
      'contents': [
        {'type': 'prompt', 'text': input.prompt},
        for (final (index, reference) in input.references.indexed)
          {
            'type': 'refer_image',
            'url': reference.url,
            'id': 'image_${index + 1}',
          },
      ],
      'settings': {
        'result_type': 'single',
        'n': input.n,
        if (input.resolution != null)
          'resolution': input.resolution!.toLowerCase(),
        if (input.aspectRatio != null) 'aspect_ratio': input.aspectRatio,
      },
    });
    final task = _check(result);
    return waitForImages(
      context,
      submittedTask(task['id'], task['status']),
      (id) => _query(context, id, 'image'),
    );
  }

  @override
  Future<MediaTask> submitVideo(MediaContext context, MediaInput input) async {
    final model = mediaId(context.model.upstreamModel);
    if (input.videoReferences.any(
      (reference) => reference.type == 'audio_url',
    )) {
      throw const MediaException(
        400,
        'Kling requires a voice ID for audio references.',
      );
    }
    final mode = input.frames.isEmpty && input.references.isEmpty
        ? 'text-to-video'
        : 'omni-video';
    final result = await context.post('/$mode/$model', {
      'contents': [
        {'type': 'prompt', 'text': input.prompt},
        for (final frame in input.frames.entries)
          {'type': frame.key, 'url': frame.value, 'id': frame.key},
        for (final (index, reference) in input.videoReferences.indexed)
          {
            'type': reference.type == 'image_url'
                ? 'refer_image'
                : 'feature_video',
            'url': reference.url,
            'id': 'ref_${index + 1}',
          },
      ],
      'settings': {
        if (input.aspectRatio != null) 'aspect_ratio': input.aspectRatio,
        if (input.resolution != null)
          'resolution': input.resolution!.toLowerCase(),
        if (input.duration != null) 'duration': input.duration,
      },
    });
    final task = _check(result);
    return submittedTask(task['id'], task['status']);
  }

  @override
  Future<MediaTask> queryVideo(MediaContext context, String id) =>
      _query(context, id, 'video');

  Future<MediaTask> _query(MediaContext context, String id, String type) async {
    final result = await context.get('/tasks', query: {'task_ids': id});
    _check(result);
    final tasks = array(result['data']).map(object);
    final task = tasks.firstWhere(
      (item) => item['id']?.toString() == id,
      orElse: () => const {},
    );
    if (task.isEmpty) return MediaTask(id, MediaStatus.pending);
    final outputs = array(task['outputs']).where((value) {
      final entry = object(value);
      return entry['type'] == null || entry['type'] == type;
    }).toList();
    return MediaTask(
      id,
      mediaStatus(task['status']),
      assets: assetsFrom(
        outputs,
        defaultMediaType: type == 'video' ? 'video/mp4' : null,
      ),
      error: mediaError(task),
    );
  }

  Json _check(Json result) {
    if (result['code'] != 0) {
      throw MediaException(
        502,
        mediaError(result) ?? 'Kling rejected the request.',
      );
    }
    return object(result['data']);
  }
}
