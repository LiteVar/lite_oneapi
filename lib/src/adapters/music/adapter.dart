import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../media/model.dart';
import '../../media/transport.dart';
import '../../music/model.dart';

const musicGenerationTimeout = Duration(minutes: 10);

abstract class MusicAdapter {
  const MusicAdapter();

  bool get requiresKey => true;
  Map<String, MusicCapability> get parameters;
  Map<String, MusicCapability> get providerOptions => const {};
  List<Json> get constraints => const [];

  void validate(MusicRequest input) {}

  Stream<GeneratedMusicTrack> generate(
    MusicContext context,
    MusicRequest input,
  );
}

class GeneratedMusicTrack {
  final Stream<List<int>> audio;
  final String mediaType;
  final Json metadata;

  const GeneratedMusicTrack(this.audio, this.mediaType, this.metadata);
}

class MusicContext {
  final MusicModel model;
  final MediaTransport transport;
  final String? key;

  const MusicContext(this.model, this.transport, this.key);

  Map<String, String> get bearer => {
    if (key != null) 'authorization': 'Bearer $key',
  };

  Future<Json> post(
    String path,
    Json body, {
    Duration timeout = mediaQueryTimeout,
  }) => transport.json(
    'POST',
    model.uri(path),
    body: body,
    headers: bearer,
    timeout: timeout,
  );

  Future<http.StreamedResponse> postWav(String path, Json body) {
    final request = http.Request('POST', model.uri(path))
      ..followRedirects = false
      ..headers.addAll({...bearer, ...mediaJsonHeaders, 'accept': 'audio/wav'})
      ..body = jsonEncode(body);
    return transport.sendBinary(request, timeout: musicGenerationTimeout);
  }

  Future<GeneratedMusicTrack> audio(
    http.StreamedResponse response, {
    String? fallbackFormat,
    String? expectedFormat,
    Json metadata = const {},
  }) async {
    final type = response.headers['content-type']
        ?.split(';')
        .first
        .trim()
        .toLowerCase();
    if (type != null &&
        !type.startsWith('audio/') &&
        type != 'application/octet-stream') {
      await response.stream.listen(null).cancel();
      throw const MusicException.badUpstream();
    }
    final format = type == null || type == 'application/octet-stream'
        ? expectedFormat ?? fallbackFormat
        : musicFormat(type);
    if (expectedFormat != null && format != expectedFormat) {
      await response.stream.listen(null).cancel();
      throw const MusicException.badUpstream();
    }
    return GeneratedMusicTrack(
      response.stream.timeout(mediaQueryTimeout),
      type?.startsWith('audio/') == true ? type! : musicMediaType(format),
      {...metadata, 'format': ?format},
    );
  }
}

String? musicFormat(Object? mediaType) => switch (mediaType) {
  'audio/mpeg' || 'audio/mp3' => 'mp3',
  'audio/wav' || 'audio/x-wav' || 'audio/wave' => 'wav',
  'audio/flac' || 'audio/x-flac' => 'flac',
  _ => null,
};

String musicMediaType(String? format) => switch (format) {
  'mp3' => 'audio/mpeg',
  'wav' => 'audio/wav',
  'flac' => 'audio/flac',
  'pcm' => 'audio/pcm',
  _ => 'application/octet-stream',
};

num? observedMusicDuration(Object? value) =>
    value is num && value.isFinite && value >= 0 ? value : null;

int? observedMusicInteger(Object? value) =>
    value is int && value > 0 ? value : null;
