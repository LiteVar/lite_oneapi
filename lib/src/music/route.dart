import 'package:shelf/shelf.dart';

class MusicRoute {
  final String collection;
  final List<String> tail;

  const MusicRoute._(this.collection, this.tail);

  static MusicRoute? fromRequest(Request request) {
    final segments = request.url.pathSegments;
    final start = segments.firstOrNull == 'api' ? 1 : 0;
    final end = start + 2;
    if (segments.length < end ||
        segments[start] != 'v1' ||
        segments[start + 1] != 'music') {
      return null;
    }
    final original = request.requestedUri;
    final length = original.pathSegments.length - segments.length + end;
    final path = Uri(pathSegments: ['', ...original.pathSegments.take(length)]);
    return MusicRoute._(path.path, segments.sublist(end));
  }

  String taskPath(String id) => '$collection/$id';

  String trackPath(String id, String trackId) =>
      '${taskPath(id)}/content?track_id=$trackId';
}
