import '../registry.dart';
import 'exception.dart';

Uri parseNativeBaseUrl(String? value) {
  final url = Uri.tryParse(value?.trim() ?? '');
  if (url == null ||
      !url.isScheme('http') && !url.isScheme('https') ||
      !url.hasAuthority ||
      url.host.isEmpty ||
      url.port < 1 ||
      url.port > 65535 ||
      url.authority.contains('@') ||
      url.hasFragment) {
    throw LiteOneApiException(
      LiteOneApiErrorKind.configuration,
      'Native mode requires a valid HTTP or HTTPS baseUrl without credentials or a fragment.',
    );
  }
  return url;
}

Uri? parseNativeEndpoint(String? value) {
  if (value == null) return null;
  final endpoint = Uri.tryParse(value);
  if (endpoint == null ||
      endpoint.hasScheme ||
      endpoint.hasAuthority ||
      endpoint.hasFragment ||
      endpoint.path.isEmpty) {
    throw LiteOneApiException(
      LiteOneApiErrorKind.configuration,
      'endpoint must be a path on the configured upstream.',
    );
  }
  return endpoint;
}

Uri resolveNativeTarget({
  required Uri base,
  required Uri? endpoint,
  required Uri route,
  required LiteOneApiProtocol protocol,
  List<String> otherProviderRoot = const [],
}) {
  if (endpoint != null && endpoint.path.startsWith('/')) {
    return base.replace(
      path: endpoint.path,
      query: endpoint.hasQuery ? endpoint.query : null,
    );
  }

  final prefix = _segments(base);
  final protocolTail = Uri.parse(protocol.path).pathSegments.skip(1).toList();
  if (_endsWith(prefix, protocolTail)) {
    if (endpoint == null) return base;
    prefix.removeRange(prefix.length - protocolTail.length, prefix.length);
  }
  final path = _segments(endpoint ?? route);
  if (endpoint == null &&
      otherProviderRoot.length > 1 &&
      _endsWith(prefix, otherProviderRoot)) {
    prefix.removeRange(prefix.length - otherProviderRoot.length, prefix.length);
  }

  int overlap = _pathOverlap(prefix, path);
  if (overlap == 0 &&
      endpoint == null &&
      prefix.isNotEmpty &&
      _isVersion(prefix.last)) {
    final version = path.indexWhere(_isVersion);
    if (version > 0 && prefix.last == 'v1' && path[version] == 'v1') {
      // A bare /v1 still needs a vendor prefix such as /compatible-mode/v1.
      prefix.removeLast();
    } else if (version >= 0) {
      // An alternate API version in the Base URL selects its own API root.
      overlap = version + 1;
    }
  }
  return base.replace(
    pathSegments: [...prefix, ...path.skip(overlap)],
    query: endpoint?.hasQuery == true ? endpoint!.query : null,
  );
}

List<String> _segments(Uri uri) =>
    uri.pathSegments.where((part) => part.isNotEmpty).toList();

bool _endsWith(List<String> path, List<String> tail) =>
    path.length >= tail.length &&
    Iterable<int>.generate(
      tail.length,
    ).every((index) => path[path.length - tail.length + index] == tail[index]);

int _pathOverlap(List<String> prefix, List<String> path) {
  for (
    var size = prefix.length < path.length ? prefix.length : path.length;
    size > 0;
    size--
  ) {
    if (Iterable<int>.generate(size).every((index) {
      final left = prefix[prefix.length - size + index];
      final right = path[index];
      return left == right || _isVersion(left) && _isVersion(right);
    })) {
      return size;
    }
  }
  return 0;
}

final _version = RegExp(r'^v[0-9]+$');
bool _isVersion(String value) => _version.hasMatch(value);
