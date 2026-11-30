import '../../media/model.dart';
import '../../media/transport.dart';
import 'adapter.dart';

const dashScopeAsyncHeaders = {'x-dashscope-async': 'enable'};

Json dashScopeOutput(Json result) {
  if (nonEmptyString(result['code']) != null) {
    throw MediaException(
      502,
      mediaError(result) ?? 'DashScope rejected the request.',
    );
  }
  return object(result['output']);
}

Future<Json> queryDashScopeTask(MediaContext context, String id) async =>
    dashScopeOutput(await context.get('/api/v1/tasks/$id'));
