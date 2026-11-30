import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shelf/shelf.dart';

import '../adapters/images/agnes/adapter.dart';
import '../adapters/images/bonsai/adapter.dart';
import '../adapters/images/comfyui/adapter.dart';
import '../adapters/images/doubao/adapter.dart';
import '../adapters/images/kling/adapter.dart';
import '../adapters/images/minimax/adapter.dart';
import '../adapters/images/qwen/adapter.dart';
import '../adapters/images/vidu/adapter.dart';
import '../adapters/media/adapter.dart';
import '../adapters/videos/agnes/adapter.dart';
import '../adapters/videos/comfyui/adapter.dart';
import '../adapters/videos/doubao/adapter.dart';
import '../adapters/videos/kling/adapter.dart';
import '../adapters/videos/minimax/adapter.dart';
import '../adapters/videos/qwen/adapter.dart';
import '../adapters/videos/vidu/adapter.dart';
import '../config.dart';
import '../utils/dir.dart';
import 'access.dart';
import 'jobs.dart';
import 'model.dart';
import 'route.dart';
import 'transport.dart';

final MediaGateway configuredMediaGateway = MediaGateway.fromEnvironment();

class MediaGateway {
  static const _imageAdapters = <String, ImageAdapter>{
    'doubao': DoubaoImageAdapter(),
    'qwen': QwenImageAdapter(),
    'agnes': AgnesImageAdapter(),
    'kling': KlingImageAdapter(),
    'vidu': ViduImageAdapter(),
    'minimax': MiniMaxImageAdapter(),
    'comfyui': ComfyImageAdapter(),
    'local-qwen-image': ComfyImageAdapter(),
    'local-bonsai-image': BonsaiImageAdapter(),
  };
  static const _videoAdapters = <String, VideoAdapter>{
    'doubao': DoubaoVideoAdapter(),
    'qwen': QwenVideoAdapter(),
    'agnes': AgnesVideoAdapter(),
    'kling': KlingVideoAdapter(),
    'vidu': ViduVideoAdapter(),
    'minimax': MiniMaxVideoAdapter(),
    'comfyui': ComfyVideoAdapter(),
    'local-minimax-h3': ComfyVideoAdapter(),
  };

  final Map<MediaKind, Map<String, MediaModel>> _models = {
    MediaKind.images: {},
    MediaKind.videos: {},
  };
  final MediaJobStore jobs;
  final MediaAccess access;
  final MediaTransport transport;

  MediaGateway({
    required Iterable<MediaModel> models,
    required this.jobs,
    required this.access,
    http.Client? httpClient,
  }) : transport = MediaTransport(httpClient) {
    for (final model in models) {
      final adapter = _adapterFor(model);
      if (adapter == null) {
        throw FormatException('Invalid media adapter for ${model.id}.');
      }
      if (!adapter.parameters.containsAll(model.parameters.keys)) {
        throw FormatException('Invalid supportedParameters for ${model.id}.');
      }
      final catalog = _models[model.kind]!;
      if (catalog.containsKey(model.id)) {
        throw FormatException('Duplicate media model ${model.id}.');
      }
      catalog[model.id] = model;
    }
  }

  static MediaAdapter? _adapterFor(MediaModel model) => switch (model.kind) {
    MediaKind.images => _imageAdapters[model.adapter],
    MediaKind.videos => _videoAdapters[model.adapter],
  };

  factory MediaGateway.fromEnvironment() {
    final path = Platform.environment['LITE_ONEAPI_MEDIA_CONFIG'];
    final file = File(path ?? '${Dir.executableDir()}/media.json').absolute;
    final settings = file.existsSync() || path != null
        ? jsonDecode(file.readAsStringSync())
        : <String, dynamic>{};
    if (settings is! Json) {
      throw const FormatException('Invalid media configuration.');
    }
    final modelConfigs = settings['models'] ?? const [];
    if (modelConfigs is! List) {
      throw const FormatException('Media models must be an array.');
    }
    final models = <MediaModel>[];
    for (final configuration in modelConfigs) {
      if (configuration is! Json) {
        throw const FormatException('Invalid media model.');
      }
      if (configuration['enabled'] == false) continue;
      final modelSettings = Map<String, dynamic>.of(
        object(configuration['settings']),
      );
      if (nonEmptyString(modelSettings['workflowFile']) case final workflow?) {
        modelSettings['workflow'] = jsonDecode(
          File.fromUri(file.uri.resolveUri(Uri.file(workflow)))
              .readAsStringSync(),
        );
      }
      models.add(
        MediaModel.fromJson({...configuration, 'settings': modelSettings}),
      );
    }
    final jobPath = nonEmptyString(settings['jobDirectory']) ?? 'media-jobs';
    return MediaGateway(
      models: models,
      jobs: MediaJobStore(
        Directory.fromUri(file.uri.resolveUri(Uri.file(jobPath))),
      ),
      access: MediaAccess(
        environment: env,
        transparent: config.mode?.transparent == true,
        pools: adapterKeyPools,
      ),
    );
  }

  Future<Response> handle(Request request, MediaRoute route) async {
    try {
      if (route.isModels) {
        if (request.method != 'GET') return _methodNotAllowed('GET');
        return _catalog(route);
      }
      if (route.tail.isEmpty) {
        if (request.method != 'POST') return _methodNotAllowed('POST');
        final clientKey = access.authenticate(request);
        final input = await _input(request, route.kind);
        final model = _findModel(route.kind, input.model);
        final adapter = _adapterFor(model)!;
        input.validate(model, adapter.parameters);
        if (input.stream) {
          throw const MediaException(
            400,
            'This model does not support image streaming.',
          );
        }
        return await access.withKey(clientKey, model, adapter.requiresKey, (
          key,
        ) async {
          final context = MediaContext(model, transport, key);
          try {
            return switch (adapter) {
              ImageAdapter image => await _image(context, image, input),
              VideoAdapter video => await _submitVideo(
                request,
                route,
                clientKey,
                context,
                video,
                input,
              ),
            };
          } on MediaException catch (error) {
            throw MediaException(error.status, _redact(error.message, key));
          }
        });
      }
      if (route.kind == MediaKind.videos &&
          (route.tail.length == 1 ||
              route.tail.length == 2 && route.tail.last == 'content')) {
        if (request.method != 'GET') return _methodNotAllowed('GET');
        return await _video(request, route, access.authenticate(request));
      }
      return _error(404, 'Media endpoint not found.');
    } on MediaException catch (error) {
      return _error(error.status, error.message);
    } on FormatException {
      return _error(502, 'The upstream returned malformed media data.');
    } on TimeoutException {
      return _error(504, 'The media operation timed out.');
    } on http.ClientException {
      return _error(502, 'The media response was interrupted.');
    } on IOException {
      return _error(502, 'The media response was interrupted.');
    }
  }

  Response _catalog(MediaRoute route) {
    final kind = route.kind;
    if (route.tail.length == 1) {
      return _json(200, {
        'data': [
          for (final model in _models[kind]!.values) _modelInfo(route, model),
        ],
      });
    }
    if (route.tail.length >= 4 && route.tail.last == 'endpoints') {
      final model = _findModel(
        kind,
        route.tail.skip(1).take(route.tail.length - 2).join('/'),
      );
      final provider =
          nonEmptyString(model.settings['provider']) ?? model.adapter;
      return _json(200, {
        'data': {
          ..._modelInfo(route, model),
          'endpoints': [
            {
              'name': model.name,
              'provider_name': provider,
              'provider_slug': provider,
              'supported_parameters': model.parameters,
              'supports_streaming': false,
              'allowed_passthrough_parameters': <String>[],
              'pricing': <Json>[],
            },
          ],
        },
      });
    }
    return _error(404, 'Media endpoint not found.');
  }

  Json _modelInfo(MediaRoute route, MediaModel model) => {
    'id': model.id,
    if (model.kind == MediaKind.videos) ..._videoCapabilities(model),
    'name': model.name,
    'description': nonEmptyString(model.settings['description']) ?? '',
    'created': 0,
    'architecture': {
      'input_modalities': [
        'text',
        if (model.parameters.containsKey('frame_images') ||
            model.parameters.containsKey('input_references'))
          'image',
        ...array(model.settings['additionalInputModalities']),
      ],
      'output_modalities': [model.kind == MediaKind.images ? 'image' : 'video'],
    },
    'supported_parameters': model.parameters,
    'supports_streaming': false,
    'endpoints':
        '${route.prefix}/${route.kind.name}/models/${model.id}/endpoints',
  };

  Json _videoCapabilities(MediaModel model) {
    final parameters = model.parameters;
    final duration = object(parameters['duration']);
    List<dynamic>? values(String key) {
      final declared = object(parameters[key])['values'];
      return declared is List ? declared : null;
    }

    List<dynamic>? durations = values('duration');
    if (durations == null && duration['min'] is int && duration['max'] is int) {
      final min = duration['min'] as int;
      final max = duration['max'] as int;
      if (min >= 1 && max >= min && max - min <= 120) {
        durations = List.generate(max - min + 1, (index) => min + index);
      }
    }
    return {
      'canonical_slug': model.id,
      'hugging_face_id': null,
      'supported_durations': durations,
      'supported_resolutions': values('resolution'),
      'supported_aspect_ratios': values('aspect_ratio'),
      'supported_sizes': values('size'),
      'supported_frame_images': parameters.containsKey('frame_images')
          ? ['first_frame', 'last_frame']
          : null,
      'generate_audio': object(parameters['generate_audio'])['default'],
      'seed': parameters.containsKey('seed') ? true : null,
      'pricing_skus': <String, String>{},
      'allowed_passthrough_parameters': <String>[],
    };
  }

  MediaModel _findModel(MediaKind kind, String id) {
    final model = _models[kind]![id];
    if (model == null) {
      throw MediaException(404, 'Unknown ${kind.name} model $id.');
    }
    return model;
  }

  Future<MediaInput> _input(Request request, MediaKind kind) async {
    final bytes = await readMediaBytes(
      request.read(),
      mediaMaxBody,
      overflowStatus: 413,
    );
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is Json) return MediaInput(decoded, kind);
    } on FormatException {
      throw const MediaException(
        400,
        'The request body must be a valid JSON object.',
      );
    }
    throw const MediaException(
      400,
      'The request body must be a valid JSON object.',
    );
  }

  Future<Response> _image(
    MediaContext context,
    ImageAdapter adapter,
    MediaInput input,
  ) async {
    final result = await adapter.generateImage(context, input);
    if (result.assets.isEmpty) {
      throw const MediaException(502, 'The upstream did not return an image.');
    }
    final items = <Json>[];
    var encodedLength = 0;
    for (final asset in result.assets) {
      final item = await _imageData(context, asset, input.responseFormat);
      encodedLength += (item['b64_json'] as String?)?.length ?? 0;
      if (encodedLength > mediaMaxBody) {
        throw const MediaException(
          502,
          'The encoded image response exceeds the size limit.',
        );
      }
      items.add(item);
    }
    final usage = result.usage;
    final standardizedUsage = <String, num>{
      if (usage != null)
        for (final key in [
          'prompt_tokens',
          'completion_tokens',
          'total_tokens',
          'cost',
        ])
          if (usage[key] is num) key: usage[key] as num,
    };
    return _json(200, {
      'created': DateTime.now().millisecondsSinceEpoch ~/ 1000,
      'data': items,
      if (standardizedUsage.isNotEmpty) 'usage': standardizedUsage,
    });
  }

  Future<Json> _imageData(
    MediaContext context,
    MediaAsset asset,
    String format,
  ) async {
    final mime = asset.mediaType;
    if (format == 'url' && asset.url != null && !asset.private) {
      return {'url': asset.url.toString(), 'media_type': ?mime};
    }
    if (asset.base64 case final encoded?) {
      final decoded = base64Decode(encoded);
      if (decoded.isEmpty) {
        throw const MediaException(
          502,
          'The upstream returned an empty image.',
        );
      }
      final type = _imageType(decoded) ?? mime;
      return {'b64_json': base64Encode(decoded), 'media_type': ?type};
    }
    final response = await context.asset(asset);
    final type = response.headers['content-type']?.split(';').first.trim();
    if (type != null &&
        !type.startsWith('image/') &&
        type != 'application/octet-stream') {
      await response.stream.listen(null).cancel();
      throw const MediaException(502, 'The upstream content was not an image.');
    }
    final bytes = await readMediaBytes(
      response.stream.timeout(mediaQueryTimeout),
      mediaMaxBody,
    );
    if (bytes.isEmpty) {
      throw const MediaException(502, 'The upstream returned an empty image.');
    }
    final mediaType = type?.startsWith('image/') == true
        ? type
        : mime ?? _imageType(bytes);
    return {'b64_json': base64Encode(bytes), 'media_type': ?mediaType};
  }

  String? _imageType(List<int> bytes) {
    if (bytes.length < 12) return null;
    if (bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4e &&
        bytes[3] == 0x47) {
      return 'image/png';
    }
    if (bytes[0] == 0xff && bytes[1] == 0xd8 && bytes[2] == 0xff) {
      return 'image/jpeg';
    }
    if (String.fromCharCodes(bytes.sublist(8, 12)) == 'WEBP') {
      return 'image/webp';
    }
    return null;
  }

  Future<Response> _submitVideo(
    Request request,
    MediaRoute route,
    String clientKey,
    MediaContext context,
    VideoAdapter adapter,
    MediaInput input,
  ) async {
    await jobs.checkWritable();
    final id = jobs.createId();
    final task = await adapter.submitVideo(context, input);
    final model = context.model;
    await jobs.save(
      MediaVideoJob(
        id: id,
        owner: access.owner(clientKey),
        model: model.id,
        adapter: model.adapter,
        upstreamModel: model.upstreamModel,
        upstreamBaseUrl: model.baseUrl.toString(),
        upstreamJob: task.id,
        keyName: model.keyName,
        outputNodes: array(model.settings['outputNodes'])
            .whereType<String>()
            .toList(),
        credential: access.credential(context.apiKey),
      ),
    );
    return _json(202, _videoStatus(request, route, id, task));
  }

  Future<Response> _video(
    Request request,
    MediaRoute route,
    String clientKey,
  ) async {
    final id = route.tail.first;
    final job = await jobs.load(id);
    if (job == null || job.owner != access.owner(clientKey)) {
      throw const MediaException(404, 'Video job not found.');
    }
    int? index;
    if (route.tail.length == 2) {
      index = int.tryParse(request.url.queryParameters['index'] ?? '0');
      if (index == null || index < 0) {
        throw const MediaException(
          400,
          'index must be a non-negative integer.',
        );
      }
    }
    final adapter = _videoAdapters[job.adapter];
    if (adapter == null) {
      throw const MediaException(503, 'The video job adapter is unavailable.');
    }
    final model = MediaModel.fromJson({
      'id': job.model,
      'kind': MediaKind.videos.name,
      'adapter': job.adapter,
      'upstreamModel': job.upstreamModel,
      'baseUrl': job.upstreamBaseUrl,
      'keyName': job.keyName,
      'settings': {'outputNodes': job.outputNodes},
    });
    final key = access.jobKey(clientKey, model, job);
    final context = MediaContext(model, transport, key);
    try {
      final task = await adapter.queryVideo(context, job.upstreamJob);
      if (task.status == MediaStatus.completed && task.assets.isEmpty) {
        throw const MediaException(
          502,
          'The upstream did not return video content.',
        );
      }
      if (index == null) {
        return _json(200, _videoStatus(request, route, id, task, key));
      }
      if (task.status != MediaStatus.completed) {
        throw const MediaException(
          400,
          'Video content is available after the job completes.',
        );
      }
      if (index >= task.assets.length) {
        throw const MediaException(404, 'Video output index not found.');
      }
      return await _videoContent(
        context,
        task.assets[index],
        request.headers['range'],
      );
    } on MediaException catch (error) {
      throw MediaException(error.status, _redact(error.message, key));
    }
  }

  Json _videoStatus(
    Request request,
    MediaRoute route,
    String id,
    MediaTask task, [
    String? key,
  ]) => {
    'id': id,
    'polling_url': route.uri(request, 'videos/$id').toString(),
    'status': task.status == MediaStatus.inProgress
        ? 'in_progress'
        : task.status.name,
    if (task.status == MediaStatus.completed && task.assets.isNotEmpty)
      'unsigned_urls': [
        for (var index = 0; index < task.assets.length; index++)
          route.uri(request, 'videos/$id/content', {
            'index': '$index',
          }).toString(),
      ],
    if (task.error != null &&
        (task.status == MediaStatus.failed ||
            task.status == MediaStatus.expired))
      'error': _redact(task.error!, key),
  };

  Future<Response> _videoContent(
    MediaContext context,
    MediaAsset asset,
    String? range,
  ) async {
    final mime = asset.mediaType ?? 'video/mp4';
    if (asset.base64 case final inline?) {
      return Response.ok(base64Decode(inline), headers: {'content-type': mime});
    }
    final response = await context.asset(asset, range: range);
    final type = response.headers['content-type']?.split(';').first.trim();
    if (type != null &&
        !type.startsWith('video/') &&
        type != 'application/octet-stream') {
      await response.stream.listen(null).cancel();
      throw const MediaException(502, 'The upstream content was not a video.');
    }
    return Response(
      response.statusCode,
      body: response.stream.timeout(mediaQueryTimeout),
      headers: {
        'content-type': type?.startsWith('video/') == true ? type! : mime,
        if (!response.headers.containsKey('content-encoding'))
          'content-length': ?response.headers['content-length'],
        'content-range': ?response.headers['content-range'],
        'accept-ranges': ?response.headers['accept-ranges'],
      },
    );
  }

  static String _redact(String message, String? key) =>
      key == null || key.isEmpty
      ? message
      : message.replaceAll(key, '[redacted]');

  static Response _methodNotAllowed(String method) => _json(
    405,
    {
      'error': {'message': 'Method not allowed.', 'code': 405},
    },
    headers: {'allow': method},
  );

  static Response _error(int status, String message) => _json(status, {
    'error': {'message': message, 'code': status},
  });

  static Response _json(
    int status,
    Json data, {
    Map<String, String> headers = const {},
  }) => Response(
    status,
    body: jsonEncode(data),
    headers: {...mediaJsonHeaders, ...headers},
  );
}
