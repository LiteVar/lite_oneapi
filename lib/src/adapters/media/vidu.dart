import '../../media/model.dart';
import '../../media/transport.dart';
import 'adapter.dart';

const viduAuthScheme = 'Token';

Future<MediaTask> queryViduTask(
  MediaContext context,
  String id, {
  String? mediaType,
}) async {
  final result = await context.get(
    '/ent/v2/tasks/$id/creations',
    scheme: viduAuthScheme,
  );
  return MediaTask(
    id,
    mediaStatus(result['state']),
    assets: assetsFrom(result['creations'], defaultMediaType: mediaType),
    error: mediaError(result),
  );
}
