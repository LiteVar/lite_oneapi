import '../adapter.dart';
import '../model.dart';
import '../route.dart';
import '../transport.dart';

class MiniMaxMediaAdapter extends MediaAdapter {
  const MiniMaxMediaAdapter();

  @override
  Set<String> parameters(MediaKind kind) => switch (kind) {
    MediaKind.images => {
      'aspect_ratio',
      'resolution',
      'size',
      'n',
      'input_references',
      'output_format',
    },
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
    final edit = input.references.isNotEmpty;
    final result = await context.post(
      edit ? '/v1/images/edits' : '/v1/images/generations',
      {
        'model': context.model.upstreamModel,
        'prompt': input.prompt,
        'response_format': input.responseFormat,
        'n': input.n,
        'size': ?input.size,
        'aspect_ratio': ?input.aspectRatio,
        'area': ?input.resolution,
        'output_format': ?input.outputFormat,
        if (edit)
          'images': [
            for (final reference in input.references)
              {'image_url': reference.url},
          ],
      },
      timeout: const Duration(seconds: 610),
    );
    return nativeImages(
      result,
      defaultMediaType: imageMime(
        nonEmptyString(result['output_format']) ?? input.outputFormat ?? 'jpeg',
      ),
    );
  }

  @override
  Future<MediaTask> submitVideo(MediaContext context, MediaInput input) async {
    final result = await context.post('/v2/video_generation', {
      'model': context.model.upstreamModel,
      'content': [
        {'type': 'text', 'text': input.prompt},
        for (final frame in input.frames.entries)
          {
            'type': 'image_url',
            'image_url': {'url': frame.value},
            'role': frame.key,
          },
        for (final reference in input.videoReferences)
          {
            'type': reference.type,
            reference.type: {'url': reference.url},
            'role': 'reference_${reference.type.split('_').first}',
          },
      ],
      'resolution': input.resolution?.toUpperCase() ?? '768P',
      'duration': input.duration ?? 5,
      'ratio':
          input.aspectRatio ??
          (input.frames.isEmpty && input.references.isEmpty
              ? '16:9'
              : 'adaptive'),
    });
    return submittedTask(result['task_id'], result['status']);
  }

  @override
  Future<MediaTask> queryVideo(MediaContext context, String id) async {
    final result = await context.get('/v2/query/video_generation/$id');
    final task = object(result['task']);
    final url = nonEmptyString(object(task['content'])['url']);
    return MediaTask(
      id,
      mediaStatus(task['status']),
      assets: url == null
          ? const []
          : [MediaAsset.fromValue(url, mediaType: 'video/mp4')],
      error: mediaError(task),
    );
  }
}
