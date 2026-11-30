import '../../../media/model.dart';
import '../../../media/transport.dart';
import '../../media/adapter.dart';
import '../../media/kling.dart';

class KlingVideoAdapter extends VideoAdapter {
  const KlingVideoAdapter();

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
    return klingSubmittedTask(result);
  }

  @override
  Future<MediaTask> queryVideo(MediaContext context, String id) =>
      queryKlingTask(context, id, 'video');
}
