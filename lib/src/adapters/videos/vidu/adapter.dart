import '../../../media/model.dart';
import '../../../media/transport.dart';
import '../../media/adapter.dart';
import '../../media/vidu.dart';

class ViduVideoAdapter extends VideoAdapter {
  const ViduVideoAdapter();

  @override
  Set<String> get parameters => {
    'aspect_ratio',
    'resolution',
    'duration',
    'seed',
    'generate_audio',
    'frame_images',
    'input_references',
  };

  @override
  Future<MediaTask> submitVideo(MediaContext context, MediaInput input) async {
    if (input.videoReferences.any((item) => item.type != 'image_url')) {
      throw const MediaException(
        400,
        'This Vidu model accepts image references.',
      );
    }
    if (input.frames.isNotEmpty && input.aspectRatio != null) {
      throw const MediaException(
        400,
        'Vidu derives the aspect ratio from the first frame.',
      );
    }
    if (input.frames.isNotEmpty && !input.frames.containsKey('first_frame')) {
      throw const MediaException(400, 'Vidu requires a first frame.');
    }
    final path = switch (input.frames.length) {
      2 => 'start-end2video',
      1 => 'img2video',
      _ => input.references.isEmpty ? 'text2video' : 'reference2video',
    };
    final images = [
      ?input.frames['first_frame'],
      ?input.frames['last_frame'],
      for (final reference in input.videoReferences) reference.url,
    ];
    final result = await context.post('/ent/v2/$path', {
      'model': context.model.upstreamModel,
      'prompt': input.prompt,
      if (images.isNotEmpty) 'images': images,
      if (input.duration != null) 'duration': input.duration,
      if (input.resolution != null)
        'resolution': input.resolution!.toLowerCase(),
      if (input.aspectRatio != null) 'aspect_ratio': input.aspectRatio,
      if (input.generateAudio != null) 'audio': input.generateAudio,
      if (input.seed != null) 'seed': input.seed,
    }, scheme: viduAuthScheme);
    return submittedTask(result['task_id'], result['state']);
  }

  @override
  Future<MediaTask> queryVideo(MediaContext context, String id) =>
      queryViduTask(context, id, mediaType: 'video/mp4');
}
