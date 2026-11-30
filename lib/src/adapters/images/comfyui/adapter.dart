import '../../../media/model.dart';
import '../../../media/transport.dart';
import '../../media/adapter.dart';
import '../../../media/route.dart';
import '../../media/comfyui.dart';

class ComfyImageAdapter extends ImageAdapter {
  const ComfyImageAdapter();

  @override
  bool get requiresKey => false;

  @override
  Set<String> get parameters => {
    'aspect_ratio',
    'resolution',
    'size',
    'n',
    'seed',
    'input_references',
  };

  @override
  Future<MediaImages> generateImage(
    MediaContext context,
    MediaInput input,
  ) async => waitForImages(
    context,
    await submitComfyWorkflow(context, input),
    (id) => queryComfyWorkflow(context, id, MediaKind.images),
  );
}
