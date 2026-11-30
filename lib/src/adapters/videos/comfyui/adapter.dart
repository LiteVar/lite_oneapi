import '../../../media/model.dart';
import '../../../media/transport.dart';
import '../../media/adapter.dart';
import '../../../media/route.dart';
import '../../media/comfyui.dart';

class ComfyVideoAdapter extends VideoAdapter {
  const ComfyVideoAdapter();

  @override
  bool get requiresKey => false;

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
  Future<MediaTask> submitVideo(MediaContext context, MediaInput input) =>
      submitComfyWorkflow(context, input);

  @override
  Future<MediaTask> queryVideo(MediaContext context, String id) =>
      queryComfyWorkflow(context, id, MediaKind.videos);
}
