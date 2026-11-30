import '../../../media/model.dart';
import '../../../media/transport.dart';
import '../../media/adapter.dart';

class AgnesImageAdapter extends ImageAdapter {
  const AgnesImageAdapter();

  @override
  Set<String> get parameters => {
    'aspect_ratio',
    'resolution',
    'size',
    'input_references',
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
}
