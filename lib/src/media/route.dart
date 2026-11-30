import 'package:shelf/shelf.dart';

enum MediaKind { images, videos }

class MediaRoute {
  final MediaKind kind;
  final String prefix;
  final List<String> tail;

  const MediaRoute._(this.kind, this.prefix, this.tail);

  static MediaRoute? fromRequest(Request request) {
    final segments = request.url.pathSegments;
    final hasApiPrefix = segments.isNotEmpty && segments.first == 'api';
    final start = hasApiPrefix ? 1 : 0;
    if (segments.length < start + 2 || segments[start] != 'v1') return null;
    final kind = switch (segments[start + 1]) {
      'images' => MediaKind.images,
      'videos' => MediaKind.videos,
      _ => null,
    };
    if (kind == null) return null;
    final tail = segments.sublist(start + 2);
    if (!hasApiPrefix &&
        kind == MediaKind.images &&
        tail.isNotEmpty &&
        tail.first != 'models') {
      return null;
    }
    final requested = request.requestedUri.pathSegments;
    final mount = requested.take(requested.length - segments.length);
    final prefix = '/${[...mount, ...segments.take(start + 1)].join('/')}';
    return MediaRoute._(kind, prefix, tail);
  }

  bool get isModels => tail.isNotEmpty && tail.first == 'models';

  Uri uri(Request request, String path, [Map<String, String>? query]) {
    final origin = request.requestedUri;
    return Uri(
      scheme: origin.scheme,
      host: origin.host,
      port: origin.hasPort ? origin.port : null,
      path: '$prefix/$path',
      queryParameters: query,
    );
  }
}
