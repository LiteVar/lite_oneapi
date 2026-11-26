import '../adapter.dart';
import '../model.dart';
import '../route.dart';
import '../transport.dart';

class AgnesMediaAdapter extends MediaAdapter {
  const AgnesMediaAdapter();

  @override
  Set<String> parameters(MediaKind kind) => switch (kind) {
    MediaKind.images => {
      'aspect_ratio',
      'resolution',
      'size',
      'input_references',
    },
    MediaKind.videos => {
      'aspect_ratio',
      'resolution',
      'duration',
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
    final references = input.urls('image_url');
    final result = await context.post('/v1/images/generations', {
      'model': context.model.upstreamModel,
      'prompt': input.prompt,
      'size': ?(input.size ?? input.resolution),
      if (input.aspectRatio != null) 'ratio': input.aspectRatio,
      if (references.isEmpty && input.responseFormat == 'b64_json')
        'return_base64': true,
      'extra_body': {
        'response_format': input.responseFormat,
        if (references.isNotEmpty)
          'image': references.length == 1 ? references.first : references,
      },
    }, timeout: mediaImageTimeout);
    return nativeImages(result);
  }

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
