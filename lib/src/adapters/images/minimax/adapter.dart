import '../../../media/model.dart';
import '../../../media/transport.dart';
import '../../media/adapter.dart';

class MiniMaxImageAdapter extends ImageAdapter {
  const MiniMaxImageAdapter();

  @override
  Set<String> get parameters => {
    'aspect_ratio',
    'resolution',
    'size',
    'n',
    'input_references',
    'output_format',
  };

  @override
  Future<MediaImages> generateImage(
    MediaContext context,
    MediaInput input,
  ) async {
    final edit = input.references.isNotEmpty;
    final result = await context.post(
      edit ? '/v1/images/edits' : '/v1/images/generations',
      {
        'model': context.model.upstreamModel,
        'prompt': input.prompt,
        'response_format': input.responseFormat,
        'n': input.n,
        'size': ?input.size,
        'aspect_ratio': ?input.aspectRatio,
        'area': ?input.resolution,
        'output_format': ?input.outputFormat,
        if (edit)
          'images': [
            for (final reference in input.references)
              {'image_url': reference.url},
          ],
      },
      timeout: const Duration(seconds: 610),
    );
    return nativeImages(
      result,
      defaultMediaType: imageMime(
        nonEmptyString(result['output_format']) ?? input.outputFormat ?? 'jpeg',
      ),
    );
  }
}
