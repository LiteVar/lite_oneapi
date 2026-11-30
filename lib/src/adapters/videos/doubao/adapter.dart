import '../../../media/model.dart';
import '../../../media/transport.dart';
import '../../media/adapter.dart';

class DoubaoVideoAdapter extends VideoAdapter {
  const DoubaoVideoAdapter();

  @override
  Set<String> get parameters => {
    'aspect_ratio',
    'resolution',
    'duration',
    'generate_audio',
    'seed',
    'frame_images',
    'input_references',
  };

  @override
  Future<MediaTask> submitVideo(MediaContext context, MediaInput input) async {
    final result = await context.post('/api/v3/contents/generations/tasks', {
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
      if (input.duration != null) 'duration': input.duration,
      if (input.resolution != null)
        'resolution': input.resolution!.toLowerCase(),
      if (input.aspectRatio != null) 'ratio': input.aspectRatio,
      if (input.generateAudio != null) 'generate_audio': input.generateAudio,
      if (input.seed != null) 'seed': input.seed,
    });
    return submittedTask(result['id'], result['status']);
  }

  @override
  Future<MediaTask> queryVideo(MediaContext context, String id) async {
    final result = await context.get('/api/v3/contents/generations/tasks/$id');
    final url = nonEmptyString(object(result['content'])['video_url']);
    return MediaTask(
      id,
      mediaStatus(result['status']),
      assets: url == null
          ? const []
          : [MediaAsset.fromValue(url, mediaType: 'video/mp4')],
      error: mediaError(result),
    );
  }
}
