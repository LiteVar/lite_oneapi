import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'model.dart';

const mediaJsonHeaders = {'content-type': 'application/json'};
const mediaQueryTimeout = Duration(seconds: 30);
const mediaImageTimeout = Duration(minutes: 5);
const mediaMaxBody = 48 * 1024 * 1024;

Future<Uint8List> readMediaBytes(
  Stream<List<int>> stream,
  int limit, {
  int overflowStatus = 502,
}) async {
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in stream) {
    if (bytes.length + chunk.length > limit) {
      throw MediaException(
        overflowStatus,
        'Media body exceeds the size limit.',
      );
    }
    bytes.add(chunk);
  }
  return bytes.takeBytes();
}

class MediaTransport {
  final http.Client client;

  MediaTransport([http.Client? client]) : client = client ?? http.Client();

  Future<Json> json(
    String method,
    Uri uri, {
    Json? body,
    Map<String, String> headers = const {},
    Duration timeout = mediaQueryTimeout,
    int responseLimit = mediaMaxBody,
  }) async {
    final request = http.Request(method, uri)
      ..followRedirects = false
      ..headers.addAll({'accept': 'application/json', ...headers});
    if (body != null) {
      request.headers.addAll(mediaJsonHeaders);
      request.body = jsonEncode(body);
    }
    return sendJson(request, timeout: timeout, responseLimit: responseLimit);
  }

  Future<Json> sendJson(
    http.BaseRequest request, {
    Duration timeout = mediaQueryTimeout,
    int responseLimit = mediaMaxBody,
  }) async {
    final response = await sendBinary(request, timeout: timeout);
    final status = response.statusCode;
    if (status == 204) return const {};
    try {
      final bytes = await readMediaBytes(
        response.stream.timeout(timeout),
        responseLimit,
      );
      final raw = jsonDecode(utf8.decode(bytes));
      if (raw is Json) return raw;
    } on FormatException {
      throw const MediaException(502, 'The upstream returned invalid JSON.');
    } on TimeoutException {
      throw const MediaException(504, 'The upstream response timed out.');
    } on http.ClientException {
      throw const MediaException(502, 'The upstream response was interrupted.');
    } on IOException {
      throw const MediaException(502, 'The upstream response was interrupted.');
    }
    throw const MediaException(
      502,
      'The upstream returned an invalid response.',
    );
  }

  Future<http.StreamedResponse> download(
    Uri uri, {
    Map<String, String> headers = const {},
    bool followRedirects = true,
  }) async {
    for (var attempt = 0; attempt < 5; attempt++) {
      final request = http.Request('GET', uri)
        ..followRedirects = false
        ..headers.addAll(headers);
      final response = await _send(request, mediaQueryTimeout);
      final location = response.headers['location'];
      if (followRedirects &&
          const {301, 302, 303, 307, 308}.contains(response.statusCode) &&
          location != null) {
        await response.stream.listen(null).cancel();
        final next = uri.resolve(location);
        if (!const {'http', 'https'}.contains(next.scheme) ||
            next.host.isEmpty ||
            next.userInfo.isNotEmpty ||
            (uri.scheme == 'https' && next.scheme != 'https')) {
          throw const MediaException(
            502,
            'The upstream returned an invalid redirect.',
          );
        }
        if (next.origin != uri.origin) {
          headers = Map.of(headers)..remove('authorization');
        }
        uri = next;
        continue;
      }
      await _check(response);
      return response;
    }
    throw const MediaException(502, 'The upstream redirected too many times.');
  }

  Future<http.StreamedResponse> generateImage(Uri uri, Json body) async {
    final request = http.Request('POST', uri)
      ..followRedirects = false
      ..headers.addAll({'accept': 'image/png', ...mediaJsonHeaders})
      ..body = jsonEncode(body);
    return sendBinary(request, timeout: mediaImageTimeout);
  }

  Future<http.StreamedResponse> sendBinary(
    http.BaseRequest request, {
    Duration timeout = mediaQueryTimeout,
  }) async {
    final response = await _send(request, timeout);
    await _check(response);
    return response;
  }

  Future<http.StreamedResponse> _send(
    http.BaseRequest request,
    Duration timeout,
  ) async {
    try {
      return await client.send(request).timeout(timeout);
    } on TimeoutException {
      throw const MediaException(504, 'The upstream request timed out.');
    } on http.ClientException {
      throw const MediaException(502, 'The upstream could not be reached.');
    } on IOException {
      throw const MediaException(502, 'The upstream could not be reached.');
    }
  }

  Future<void> _check(http.StreamedResponse response) async {
    final status = response.statusCode;
    if (status >= 200 && status < 300) return;
    await response.stream.listen(null).cancel();
    final code = status >= 400 && status < 500 ? status : 502;
    throw MediaException(
      code,
      'The upstream rejected the request (HTTP $status).',
    );
  }
}

class MediaContext {
  final MediaModel model;
  final MediaTransport transport;
  final String? apiKey;

  const MediaContext(this.model, this.transport, this.apiKey);

  Uri uri(String path, [Map<String, String>? query]) => model.baseUrl.replace(
    pathSegments: [
      ...model.baseUrl.pathSegments.where((segment) => segment.isNotEmpty),
      ...path.split('/').where((segment) => segment.isNotEmpty),
    ],
    queryParameters: query,
  );

  Map<String, String> auth({String scheme = 'Bearer'}) => {
    if (apiKey != null) 'authorization': '$scheme $apiKey',
  };

  Future<Json> get(
    String path, {
    Map<String, String>? query,
    String scheme = 'Bearer',
  }) => transport.json('GET', uri(path, query), headers: auth(scheme: scheme));

  Future<Json> post(
    String path,
    Json body, {
    Map<String, String> headers = const {},
    String scheme = 'Bearer',
    Duration timeout = mediaQueryTimeout,
  }) => transport.json(
    'POST',
    uri(path),
    body: body,
    headers: {
      ...auth(scheme: scheme),
      ...headers,
    },
    timeout: timeout,
  );

  Future<http.StreamedResponse> asset(MediaAsset asset, {String? range}) =>
      transport.download(
        asset.url!,
        headers: {
          if (asset.private && asset.url!.origin == model.baseUrl.origin)
            ...auth(),
          'range': ?range,
        },
      );
}
