import '../../../media/model.dart';
import '../../../media/transport.dart';
import '../../media/adapter.dart';

class AgnesVideoAdapter extends VideoAdapter {
  const AgnesVideoAdapter();

  @override
  Set<String> get parameters => {
    'aspect_ratio',
    'resolution',
    'duration',
    'seed',
    'frame_images',
    'input_references',
  };

  @override
  Future<MediaTask> submitVideo(MediaContext context, MediaInput input) async {
    final mode = input.frames.isNotEmpty
        ? 'keyframe'
        : input.references.isNotEmpty
        ? 'reference'
        : 'text';
    final result = await context.post('/v1/videos', {
      'model': context.model.upstreamModel,
      'prompt': input.prompt,
      'mode': mode,
      if (input.duration != null) 'seconds': input.duration.toString(),
      if (input.resolution != null) 'size': input.resolution!.toUpperCase(),
      if (input.aspectRatio != null) 'aspect_ratio': input.aspectRatio,
      if (input.seed != null) 'seed': input.seed,
      ...input.frames,
      if (mode == 'reference') ...{
        if (input.urls('image_url') case final images when images.isNotEmpty)
          'images': images,
        if (input.urls('audio_url') case final audio when audio.isNotEmpty)
          'audios': audio,
        if (input.urls('video_url') case final video when video.isNotEmpty)
          'videos': [
            for (final url in video) {'url': url},
          ],
      },
    });
    return submittedTask(result['video_id'] ?? result['id'], result['status']);
  }

  @override
  Future<MediaTask> queryVideo(MediaContext context, String id) async {
    final result = await context.get(
      '/agnesapi',
      query: {'video_id': id, 'model_name': context.model.upstreamModel},
    );
    final url = nonEmptyString(result['url']);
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
