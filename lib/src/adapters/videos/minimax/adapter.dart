import '../../../media/model.dart';
import '../../../media/transport.dart';
import '../../media/adapter.dart';

class MiniMaxVideoAdapter extends VideoAdapter {
  const MiniMaxVideoAdapter();

  @override
  Set<String> get parameters => {
    'aspect_ratio',
    'resolution',
    'duration',
    'frame_images',
    'input_references',
  };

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
