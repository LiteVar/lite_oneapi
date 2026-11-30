import '../../../media/model.dart';
import '../../../media/transport.dart';
import '../../media/adapter.dart';
import '../../media/dashscope.dart';

class QwenVideoAdapter extends VideoAdapter {
  const QwenVideoAdapter();

  @override
  Set<String> get parameters => {
    'resolution',
    'aspect_ratio',
    'duration',
    'generate_audio',
    'seed',
    'frame_images',
    'input_references',
  };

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
      headers: dashScopeAsyncHeaders,
    );
    final output = dashScopeOutput(result);
    return submittedTask(output['task_id'], output['task_status']);
  }

  @override
  Future<MediaTask> queryVideo(MediaContext context, String id) async {
    final output = await queryDashScopeTask(context, id);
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
}
