import '../media/model.dart';

class MusicException implements Exception {
  final int status;
  final String code;
  final String message;
  final String? param;

  const MusicException(this.status, this.code, this.message, {this.param});

  const MusicException.invalid(String param, String message)
    : this(400, 'invalid_request', message, param: param);

  const MusicException.unsupported(String param)
    : this(
        400,
        'unsupported_parameter',
        'This model does not support $param.',
        param: param,
      );

  const MusicException.conflict(String param, String message)
    : this(400, 'parameter_conflict', message, param: param);

  const MusicException.badUpstream()
    : this(502, 'upstream_error', 'The music upstream returned invalid data.');

  Json toJson() => {'code': code, 'message': message, 'param': ?param};
}

class MusicModel {
  final String id;
  final String name;
  final String adapter;
  final String upstreamModel;
  final Uri baseUrl;
  final String keyName;
  final bool authenticated;

  MusicModel.fromJson(Json config)
    : id = _required(config, 'id'),
      name = nonEmptyString(config['name']) ?? _required(config, 'id'),
      adapter = _required(config, 'adapter'),
      upstreamModel = _required(config, 'upstreamModel'),
      baseUrl = Uri.parse(_required(config, 'baseUrl')),
      keyName =
          nonEmptyString(config['keyName']) ?? _required(config, 'adapter'),
      authenticated = config['authenticated'] as bool? ?? false {
    if (!const {'http', 'https'}.contains(baseUrl.scheme) ||
        baseUrl.host.isEmpty ||
        baseUrl.userInfo.isNotEmpty ||
        baseUrl.hasQuery ||
        baseUrl.hasFragment) {
      throw FormatException('Invalid baseUrl for music model $id.');
    }
  }

  Uri uri(String path, [Map<String, String>? query]) => baseUrl.replace(
    pathSegments: [
      ...baseUrl.pathSegments.where((segment) => segment.isNotEmpty),
      ...path.split('/').where((segment) => segment.isNotEmpty),
    ],
    queryParameters: query,
  );

  static String _required(Json config, String field) {
    final value = nonEmptyString(config[field]);
    if (value != null) return value;
    throw FormatException('Music models require $field.');
  }
}

class MusicCapability {
  final String type;
  final String support;
  final bool required;
  final num? min;
  final num? max;
  final int? minLength;
  final int? maxLength;
  final List<Object>? allowedValues;
  final String? unit;
  final int? maxItems;
  final List<String>? roles;
  final List<String>? mediaTypes;
  final int? maxBytes;

  const MusicCapability(
    this.type, {
    this.support = 'native',
    this.required = false,
    this.min,
    this.max,
    this.minLength,
    this.maxLength,
    this.allowedValues,
    this.unit,
    this.maxItems,
    this.roles,
    this.mediaTypes,
    this.maxBytes,
  });

  Json toJson() => {
    'type': type,
    'support': support,
    if (required) 'required': true,
    'min': ?min,
    'max': ?max,
    'min_length': ?minLength,
    'max_length': ?maxLength,
    if (allowedValues != null)
      'allowed_values': [for (final value in allowedValues!) musicValue(value)],
    'unit': ?unit,
    'max_items': ?maxItems,
    'roles': ?roles,
    'media_types': ?mediaTypes,
    'max_bytes': ?maxBytes,
  };

  void validate(String name, Object? value) {
    final invalidType = switch (type) {
      'string' => value is! String,
      'number' => value is! num || !value.isFinite,
      'integer' => value is! num || !value.isFinite || value % 1 != 0,
      'boolean' => value is! bool,
      'array' => value is! List,
      'object' => value is! Json,
      _ => true,
    };
    if (invalidType) {
      throw MusicException.invalid(name, '$name must be of type $type.');
    }
    if (value is num &&
        (min != null && value < min! || max != null && value > max!)) {
      throw MusicException.invalid(
        name,
        '$name is outside the supported range.',
      );
    }
    if (value is String && (minLength != null || maxLength != null)) {
      final length = value.runes.length;
      if (minLength != null && length < minLength! ||
          maxLength != null && length > maxLength!) {
        throw MusicException.invalid(name, '$name has an unsupported length.');
      }
    }
    if (allowedValues != null && !allowedValues!.contains(value)) {
      throw MusicException.invalid(name, '$name has an unsupported value.');
    }
    if (value is List && maxItems != null && value.length > maxItems!) {
      throw MusicException.invalid(name, '$name contains too many items.');
    }
  }
}

Json musicValue(Object value) => switch (value) {
  num value => {'number': value},
  bool value => {'boolean': value},
  String value => {'string': value},
  _ => throw ArgumentError.value(value),
};

class MusicRequest {
  final Json fields;
  final Json options;
  final List<MusicReference> references;

  MusicRequest._(this.fields, this.options, this.references);

  static String modelId(Json fields) {
    final id = fields['model'];
    if (id is! String || id.isEmpty) {
      throw const MusicException.invalid(
        'model',
        'model must be a nonempty string.',
      );
    }
    return id;
  }

  factory MusicRequest.validate(
    Json fields, {
    required Map<String, MusicCapability> parameters,
    required String adapter,
    required Map<String, MusicCapability> providerOptions,
  }) {
    if (fields case {'instrumental': true, 'lyrics': String lyrics}
        when lyrics.isNotEmpty) {
      throw const MusicException.conflict(
        'lyrics',
        'Lyrics cannot be provided for an instrumental track.',
      );
    }
    for (final MapEntry(:key, :value) in fields.entries) {
      if (key == 'model' || key == 'provider') continue;
      final capability = parameters[key];
      if (capability == null) throw MusicException.unsupported(key);
      capability.validate(key, value);
    }
    for (final MapEntry(:key, :value) in parameters.entries) {
      if (value.required && !fields.containsKey(key)) {
        throw MusicException.invalid(key, '$key is required for this model.');
      }
    }
    final options = <String, dynamic>{};
    if (fields.containsKey('provider')) {
      final provider = fields['provider'];
      if (provider is! Json || provider.keys.any((key) => key != 'options')) {
        throw const MusicException.invalid(
          'provider',
          'Invalid provider options.',
        );
      }
      if (provider.containsKey('options')) {
        final groups = provider['options'];
        if (groups is! Json) {
          throw const MusicException.invalid(
            'provider.options',
            'Expected an object.',
          );
        }
        for (final MapEntry(:key, :value) in groups.entries) {
          final path = 'provider.options.$key';
          if (key != adapter || providerOptions.isEmpty) {
            throw MusicException.unsupported(path);
          }
          if (value is! Json) {
            throw MusicException.invalid(path, 'Expected an object.');
          }
          for (final option in value.entries) {
            final field = '$path.${option.key}';
            final capability = providerOptions[option.key];
            if (capability == null) throw MusicException.unsupported(field);
            capability.validate(field, option.value);
            options[option.key] = option.value;
          }
        }
      }
    }
    final referenceCapability = parameters['input_references'];
    return MusicRequest._(fields, options, [
      for (final raw in array(fields['input_references']))
        MusicReference.parse(raw, referenceCapability!),
    ]);
  }

  String? text(String field) => fields[field] as String?;
  bool? flag(String field) => fields[field] as bool?;
  num? number(String field) => fields[field] as num?;
  int? integer(String field) => number(field)?.toInt();
}

class MusicReference {
  final String mediaType;
  final List<int> bytes;

  const MusicReference(this.mediaType, this.bytes);

  factory MusicReference.parse(Object? input, MusicCapability capability) {
    const parameter = 'input_references';
    final reference = object(input);
    final uri = object(reference['audio_url']);
    final source = nonEmptyString(uri['url']);
    if (reference.length != 3 ||
        reference['type'] != 'audio_url' ||
        uri.length != 1 ||
        source == null) {
      throw const MusicException.invalid(parameter, 'Invalid audio reference.');
    }
    if (capability.roles?.contains(reference['role']) != true) {
      throw const MusicException.invalid(
        parameter,
        'Unsupported audio reference role.',
      );
    }
    try {
      final data = UriData.parse(source);
      if (!data.isBase64 ||
          capability.mediaTypes?.contains(data.mimeType) != true) {
        throw const FormatException();
      }
      final bytes = data.contentAsBytes();
      if (bytes.isNotEmpty && bytes.length <= capability.maxBytes!) {
        return MusicReference(data.mimeType, bytes);
      }
    } on FormatException {
      throw const MusicException.invalid(
        parameter,
        'Use a base64 data URL with a supported audio media type.',
      );
    }
    throw const MusicException.invalid(
      parameter,
      'Invalid audio reference size.',
    );
  }
}
