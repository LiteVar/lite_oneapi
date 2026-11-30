import '../../../media/model.dart';
import '../../../media/transport.dart';
import '../../media/adapter.dart';
import '../../media/dashscope.dart';

class QwenImageAdapter extends ImageAdapter {
  const QwenImageAdapter();

  @override
  Set<String> get parameters => {
    'size',
    'resolution',
    'aspect_ratio',
    'n',
    'input_references',
  };

  @override
  Future<MediaImages> generateImage(
    MediaContext context,
    MediaInput input,
  ) async {
    final hasSize =
        input.size != null ||
        input.resolution != null ||
        input.aspectRatio != null;
    final dimensions = hasSize ? imageDimensions(input) : null;
    final asyncImages = context.model.settings['asyncImages'] == true;
    final result = await context.post(
      '/api/v1/services/aigc/multimodal-generation/generation',
      {
        'model': context.model.upstreamModel,
        'input': {
          'messages': [
            {
              'role': 'user',
              'content': [
                for (final reference in input.references)
                  {'image': reference.url},
                {'text': input.prompt},
              ],
            },
          ],
        },
        'parameters': {
          'n': input.n,
          'response_format': asyncImages ? 'url' : input.responseFormat,
          if (dimensions != null)
            'size': '${dimensions.width}*${dimensions.height}',
        },
      },
      headers: asyncImages ? dashScopeAsyncHeaders : const {},
      timeout: asyncImages ? mediaQueryTimeout : mediaImageTimeout,
    );
    final output = dashScopeOutput(result);
    if (output['task_id'] != null) {
      return waitForImages(
        context,
        submittedTask(output['task_id'], output['task_status']),
        (id) async {
          final result = await queryDashScopeTask(context, id);
          return MediaTask(
            id,
            mediaStatus(result['task_status']),
            assets: _images(result),
            error: mediaError(result),
          );
        },
      );
    }
    return MediaImages(_images(output));
  }

  List<MediaAsset> _images(Json output) {
    final contents = <dynamic>[];
    for (final choice in array(output['choices'])) {
      contents.addAll(array(object(object(choice)['message'])['content']));
    }
    return assetsFrom(contents, urlKey: 'image', defaultMediaType: 'image/png');
  }
}
