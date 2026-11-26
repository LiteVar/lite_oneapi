import 'dart:async';
import 'dart:convert';

import '../adapter.dart';
import '../model.dart';
import '../route.dart';
import '../transport.dart';

class BonsaiImageAdapter extends MediaAdapter {
  const BonsaiImageAdapter();

  @override
  bool get requiresKey => false;

  @override
  Set<String>? parameters(MediaKind kind) => kind == MediaKind.images
      ? {'aspect_ratio', 'resolution', 'size', 'seed'}
      : null;

  @override
  Future<MediaImages> generateImage(
    MediaContext context,
    MediaInput input,
  ) async {
    final dimensions = imageDimensions(input, defaultSide: 512);
    final response = await context.transport.generateImage(
      context.uri('/generate'),
      {
        'prompt': input.prompt,
        'backend': context.model.upstreamModel,
        'width': dimensions.width,
        'height': dimensions.height,
        if (input.seed != null) 'seed': input.seed,
      },
    );
    final type = response.headers['content-type']?.split(';').first.trim();
    if (type == null || !type.startsWith('image/')) {
      await response.stream.listen(null).cancel();
      throw const MediaException(502, 'Bonsai did not return an image.');
    }
    try {
      final data = await readMediaBytes(
        response.stream.timeout(mediaQueryTimeout),
        mediaMaxBody,
      );
      if (data.isEmpty) {
        throw const MediaException(502, 'Bonsai returned an empty image.');
      }
      return MediaImages([
        MediaAsset.fromValue(base64Encode(data), mediaType: type),
      ]);
    } on TimeoutException {
      throw const MediaException(504, 'The Bonsai image download timed out.');
    }
  }
}
