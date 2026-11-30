import '../../../media/model.dart';
import '../../../media/transport.dart';
import '../../media/adapter.dart';

class DoubaoImageAdapter extends ImageAdapter {
  const DoubaoImageAdapter();

  @override
  Set<String> get parameters => {
    'aspect_ratio',
    'resolution',
    'size',
    'input_references',
    'output_format',
    'background',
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
}
