import '../../../media/model.dart';
import '../../../media/transport.dart';
import '../../media/adapter.dart';
import '../../media/vidu.dart';

class ViduImageAdapter extends ImageAdapter {
  const ViduImageAdapter();

  @override
  Set<String> get parameters => {
    'aspect_ratio',
    'resolution',
    'input_references',
    'seed',
  };

  @override
  Future<MediaImages> generateImage(
    MediaContext context,
    MediaInput input,
  ) async {
    final result = await context.post('/ent/v2/reference2image', {
      'model': context.model.upstreamModel,
      'prompt': input.prompt,
      'images': input.urls('image_url'),
      if (input.seed != null) 'seed': input.seed,
      if (input.aspectRatio != null) 'aspect_ratio': input.aspectRatio,
      if (input.resolution != null)
        'resolution': input.resolution!.toUpperCase(),
    }, scheme: viduAuthScheme);
    return waitForImages(
      context,
      submittedTask(result['task_id'], result['state']),
      (id) => queryViduTask(context, id),
    );
  }
}
