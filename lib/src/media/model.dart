import 'dart:convert';

import 'route.dart';

typedef Json = Map<String, dynamic>;

Json object(Object? value) => value is Json ? value : const {};

List<dynamic> array(Object? value) => value is List ? value : const [];

String? nonEmptyString(Object? value) =>
    value is String && value.trim().isNotEmpty ? value : null;

class MediaException implements Exception {
  final int status;
  final String message;

  const MediaException(this.status, this.message);

  @override
  String toString() => message;
}

class MediaModel {
  final String id;
  final String name;
  final MediaKind kind;
  final String adapter;
  final String upstreamModel;
  final Uri baseUrl;
  final String keyName;
  final Json parameters;
  final Json settings;

  MediaModel.fromJson(Json json)
    : id = _requiredString(json, 'id'),
      name = nonEmptyString(json['name']) ?? _requiredString(json, 'id'),
      kind = MediaKind.values.byName(_requiredString(json, 'kind')),
      adapter = _requiredString(json, 'adapter'),
      upstreamModel =
          nonEmptyString(json['upstreamModel']) ?? _requiredString(json, 'id'),
      baseUrl = Uri.parse(_requiredString(json, 'baseUrl')),
      keyName =
          nonEmptyString(json['keyName']) ?? _requiredString(json, 'adapter'),
      parameters = object(json['supportedParameters']),
      settings = object(json['settings']) {
    if (!RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_.-]*(/[a-zA-Z0-9][a-zA-Z0-9_.:-]*)+$')
        .hasMatch(id)) {
      throw FormatException('Invalid media model ID: $id');
    }
    if (!const {'https', 'http'}.contains(baseUrl.scheme) ||
        !baseUrl.hasAuthority ||
        baseUrl.host.isEmpty ||
        baseUrl.userInfo.isNotEmpty ||
        baseUrl.hasFragment ||
        baseUrl.hasQuery) {
      throw FormatException('Invalid baseUrl for media model $id.');
    }
    if (json.containsKey('supportedParameters') &&
        json['supportedParameters'] is! Json) {
      throw FormatException('supportedParameters for $id must be an object.');
    }
  }

  static String _requiredString(Json json, String field) {
    final value = nonEmptyString(json[field]);
    if (value == null) throw FormatException('Media models require $field.');
    return value;
  }
}

class MediaReference {
  final String type;
  final String url;

  const MediaReference(this.type, this.url);

  factory MediaReference.fromJson(Object? raw) {
    final json = object(raw);
    final type = json['type'];
    if (type is! String ||
        !const {'image_url', 'video_url', 'audio_url'}.contains(type)) {
      throw const MediaException(400, 'Invalid media reference type.');
    }
    final url = nonEmptyString(object(json[type])['url']);
    final parsed = url == null ? null : Uri.tryParse(url);
    if (parsed == null ||
        !(const {'https', 'http'}.contains(parsed.scheme) &&
                parsed.host.isNotEmpty &&
                parsed.userInfo.isEmpty ||
            parsed.scheme == 'data' &&
                url!.startsWith('data:${type.split('_').first}/') &&
                url.contains(';base64,'))) {
      throw MediaException(
        400,
        '$type requires an HTTP(S) or base64 data URL.',
      );
    }
    return MediaReference(type, url!);
  }
}

class MediaInput {
  final Json fields;
  final String model;
  final String prompt;
  final List<MediaReference> references;
  final Map<String, String> frames;

  MediaInput(Json fields, MediaKind kind)
    : fields = fields,
      model = _string(fields, 'model'),
      prompt = _string(fields, 'prompt'),
      references = _list(
        fields,
        'input_references',
      ).map(MediaReference.fromJson).toList(),
      frames = _frames(fields) {
    final referenceTypes = references
        .map((reference) => reference.type)
        .toSet();
    if (kind == MediaKind.images &&
        (frames.isNotEmpty ||
            referenceTypes.difference({'image_url'}).isNotEmpty)) {
      throw const MediaException(400, 'Only image references are accepted.');
    }
    for (final key in [
      'aspect_ratio',
      'resolution',
      'size',
      'output_format',
      'quality',
      'background',
      'response_format',
      'user',
    ]) {
      if (fields.containsKey(key)) _string(fields, key);
    }
    if (aspectRatio != null &&
        !RegExp(r'^[1-9]\d{0,2}:[1-9]\d{0,2}$').hasMatch(aspectRatio!)) {
      throw const MediaException(400, 'aspect_ratio must be WIDTH:HEIGHT.');
    }
    if (size != null &&
        !RegExp(
          r'^[1-9]\d{0,3}x[1-9]\d{0,3}$',
          caseSensitive: false,
        ).hasMatch(size!)) {
      throw const MediaException(400, 'size must be WIDTHxHEIGHT in pixels.');
    }
    if (size != null && (aspectRatio != null || resolution != null)) {
      throw const MediaException(
        400,
        'Use size or resolution and aspect_ratio.',
      );
    }
    if (fields.containsKey('n') && (fields['n'] is! int || n < 1 || n > 10)) {
      throw const MediaException(400, 'n must be an integer between 1 and 10.');
    }
    if (fields.containsKey('duration') &&
        (fields['duration'] is! int || duration != -1 && duration! < 1)) {
      throw const MediaException(
        400,
        'duration must be -1 or a positive integer.',
      );
    }
    if (fields.containsKey('seed') && fields['seed'] is! int) {
      throw const MediaException(400, 'seed must be an integer.');
    }
    for (final key in ['stream', 'generate_audio']) {
      if (fields.containsKey(key) && fields[key] is! bool) {
        throw MediaException(400, '$key must be a boolean.');
      }
    }
    if (!const {'b64_json', 'url'}.contains(responseFormat)) {
      throw const MediaException(
        400,
        'response_format must be b64_json or url.',
      );
    }
    if (references.length > 16) {
      throw const MediaException(
        400,
        'At most 16 input references are allowed.',
      );
    }
  }

  String? get aspectRatio => fields['aspect_ratio'] as String?;
  String? get resolution => fields['resolution'] as String?;
  String? get size => (fields['size'] as String?)?.toLowerCase();
  int get n => fields['n'] is int ? fields['n'] as int : 1;
  int? get duration => fields['duration'] as int?;
  int? get seed => fields['seed'] as int?;
  bool? get generateAudio => fields['generate_audio'] as bool?;
  bool get stream => fields['stream'] == true;
  String get responseFormat =>
      fields['response_format'] as String? ?? 'b64_json';
  String? get outputFormat => fields['output_format'] as String?;
  List<MediaReference> get videoReferences =>
      frames.isEmpty ? references : const [];
  List<String> urls(String type) => references
      .where((reference) => reference.type == type)
      .map((reference) => reference.url)
      .toList();

  void validate(MediaModel model, Set<String> adapterParameters) {
    final common = {
      'model',
      'prompt',
      'provider',
      'user',
      if (model.kind == MediaKind.images) ...['response_format', 'stream'],
    };
    for (final key in fields.keys) {
      if (common.contains(key) ||
          key == 'n' && model.kind == MediaKind.images && n == 1 ||
          (key == 'input_references' || key == 'frame_images') &&
              (fields[key] as List).isEmpty) {
        continue;
      }
      if (!adapterParameters.contains(key) ||
          model.parameters.isNotEmpty && !model.parameters.containsKey(key)) {
        throw MediaException(400, '${model.id} does not support $key.');
      }
      final descriptor = object(model.parameters[key]);
      final values = array(descriptor['values']);
      final value = fields[key];
      if (values.isNotEmpty && !values.contains(value)) {
        throw MediaException(400, 'Unsupported $key for ${model.id}.');
      }
      final count = value is List ? value.length : value;
      if (count is num &&
          (descriptor['min'] is num && count < (descriptor['min'] as num) ||
              descriptor['max'] is num && count > (descriptor['max'] as num))) {
        throw MediaException(400, '$key is outside the range for ${model.id}.');
      }
    }
    if (fields.containsKey('provider')) {
      if (fields['provider'] is! Json) {
        throw const MediaException(400, 'provider must be an object.');
      }
      final provider = object(fields['provider']);
      final slug = nonEmptyString(model.settings['provider']) ?? model.adapter;
      if (provider.keys.any(
        (key) => !const {'order', 'only', 'ignore'}.contains(key),
      )) {
        throw const MediaException(400, 'Unsupported provider options.');
      }
      for (final field in provider.keys) {
        if (provider[field] is! List ||
            array(provider[field]).any((item) => item is! String)) {
          throw MediaException(
            400,
            'provider.$field must be a list of strings.',
          );
        }
      }
      final only = array(provider['only']);
      final ignored = array(provider['ignore']);
      if (only.isNotEmpty && !only.contains(slug) || ignored.contains(slug)) {
        throw const MediaException(
          404,
          'No configured provider matches the request.',
        );
      }
    }
  }

  static String _string(Json fields, String key) {
    final value = nonEmptyString(fields[key]);
    if (value == null) {
      throw MediaException(400, '$key must be a non-empty string.');
    }
    return value;
  }

  static List<dynamic> _list(Json fields, String key) {
    final value = fields[key];
    if (!fields.containsKey(key)) return const [];
    if (value is List) return value;
    throw MediaException(400, '$key must be an array.');
  }

  static Map<String, String> _frames(Json fields) {
    final frames = <String, String>{};
    for (final value in _list(fields, 'frame_images')) {
      final role = object(value)['frame_type'];
      final frame = MediaReference.fromJson(value);
      if (role is! String ||
          !const {'first_frame', 'last_frame'}.contains(role) ||
          frames.containsKey(role) ||
          frame.type != 'image_url') {
        throw const MediaException(400, 'Invalid or repeated frame_type.');
      }
      frames[role] = frame.url;
    }
    return frames;
  }
}

class MediaAsset {
  final Uri? url;
  final String? base64;
  final String? mediaType;
  final bool private;

  const MediaAsset._(this.url, this.base64, this.mediaType, this.private);

  factory MediaAsset.fromValue(
    String value, {
    String? mediaType,
    bool private = false,
  }) {
    if (value.startsWith('data:')) {
      final uri = UriData.parse(value);
      return MediaAsset._(
        null,
        base64Encode(uri.contentAsBytes()),
        uri.mimeType,
        false,
      );
    }
    final uri = Uri.tryParse(value);
    if (uri != null &&
        const {'http', 'https'}.contains(uri.scheme) &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty) {
      return MediaAsset._(uri, null, mediaType, private);
    }
    if (uri?.hasScheme == true) {
      throw const MediaException(
        502,
        'The upstream returned an invalid media URL.',
      );
    }
    return MediaAsset._(null, value, mediaType, false);
  }
}

enum MediaStatus { pending, inProgress, completed, failed, cancelled, expired }

class MediaTask {
  final String id;
  final MediaStatus status;
  final List<MediaAsset> assets;
  final String? error;

  const MediaTask(this.id, this.status, {this.assets = const [], this.error});
}

class MediaImages {
  final List<MediaAsset> assets;
  final Json? usage;

  const MediaImages(this.assets, {this.usage});
}
