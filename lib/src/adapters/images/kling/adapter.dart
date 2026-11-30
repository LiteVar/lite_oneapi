import '../../../media/model.dart';
import '../../../media/transport.dart';
import '../../media/adapter.dart';
import '../../media/kling.dart';

class KlingImageAdapter extends ImageAdapter {
  const KlingImageAdapter();

  @override
  Set<String> get parameters => {
    'aspect_ratio',
    'resolution',
    'n',
    'input_references',
  };

  @override
  Future<MediaImages> generateImage(
    MediaContext context,
    MediaInput input,
  ) async {
    final model = mediaId(context.model.upstreamModel);
    final result = await context.post('/image-generation/$model', {
      'contents': [
        {'type': 'prompt', 'text': input.prompt},
        for (final (index, reference) in input.references.indexed)
          {
            'type': 'refer_image',
            'url': reference.url,
            'id': 'image_${index + 1}',
          },
      ],
      'settings': {
        'result_type': 'single',
        'n': input.n,
        if (input.resolution != null)
          'resolution': input.resolution!.toLowerCase(),
        if (input.aspectRatio != null) 'aspect_ratio': input.aspectRatio,
      },
    });
    return waitForImages(
      context,
      klingSubmittedTask(result),
      (id) => queryKlingTask(context, id, 'image'),
    );
  }
}
