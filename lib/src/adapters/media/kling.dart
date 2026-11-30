import '../../media/model.dart';
import '../../media/transport.dart';
import 'adapter.dart';

MediaTask klingSubmittedTask(Json result) {
  _check(result);
  final task = object(result['data']);
  return submittedTask(task['id'], task['status']);
}

Future<MediaTask> queryKlingTask(
  MediaContext context,
  String id,
  String type,
) async {
  final result = await context.get('/tasks', query: {'task_ids': id});
  _check(result);
  final tasks = array(result['data']).map(object);
  final task = tasks.firstWhere(
    (item) => item['id']?.toString() == id,
    orElse: () => const {},
  );
  if (task.isEmpty) return MediaTask(id, MediaStatus.pending);
  final outputs = array(task['outputs']).where((value) {
    final entry = object(value);
    return entry['type'] == null || entry['type'] == type;
  }).toList();
  return MediaTask(
    id,
    mediaStatus(task['status']),
    assets: assetsFrom(
      outputs,
      defaultMediaType: type == 'video' ? 'video/mp4' : null,
    ),
    error: mediaError(task),
  );
}

void _check(Json result) {
  if (result['code'] != 0) {
    throw MediaException(
      502,
      mediaError(result) ?? 'Kling rejected the request.',
    );
  }
}
