import '../adapter.dart';
import '../model.dart';
import '../route.dart';
import '../transport.dart';

class ArkMediaAdapter extends MediaAdapter {
  const ArkMediaAdapter();

  @override
  Set<String> parameters(MediaKind kind) => switch (kind) {
    MediaKind.images => {
      'aspect_ratio',
      'resolution',
      'size',
      'input_references',
      'output_format',
      'background',
    },
    MediaKind.videos => {
      'aspect_ratio',
      'resolution',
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
    String? size = input.size ?? input.resolution;
    if (input.aspectRatio != null) {
      final dimensions = imageDimensions(input, defaultSide: 2048);
      size = '${dimensions.width}x${dimensions.height}';
    }
    final references = input.urls('image_url');
    final result = await context.post('/api/v3/images/generations', {
      'model': context.model.upstreamModel,
      'prompt': input.prompt,
      'response_format': input.responseFormat,
      'size': ?size,
      if (input.outputFormat != null) 'output_format': input.outputFormat,
      if (input.fields.containsKey('background'))
        'background': input.fields['background'],
      if (references.isNotEmpty)
        'image': references.length == 1 ? references.first : references,
    }, timeout: mediaImageTimeout);
    return nativeImages(
      result,
      defaultMediaType: imageMime(input.outputFormat),
    );
  }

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
