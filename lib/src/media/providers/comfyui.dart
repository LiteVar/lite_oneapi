import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

import '../adapter.dart';
import '../model.dart';
import '../route.dart';
import '../transport.dart';

class ComfyMediaAdapter extends MediaAdapter {
  static final _random = Random.secure();
  final MediaKind? onlyKind;

  const ComfyMediaAdapter([this.onlyKind]);

  @override
  bool get requiresKey => false;

  @override
  Set<String>? parameters(MediaKind kind) {
    if (onlyKind != null && onlyKind != kind) return null;
    return switch (kind) {
      MediaKind.images => {
        'aspect_ratio',
        'resolution',
        'size',
        'n',
        'seed',
        'input_references',
      },
      MediaKind.videos => {
        'aspect_ratio',
        'resolution',
        'duration',
        'seed',
        'generate_audio',
        'frame_images',
        'input_references',
      },
    };
  }

  @override
  Future<MediaImages> generateImage(
    MediaContext context,
    MediaInput input,
  ) async => waitForImages(
    context,
    await _submit(context, input),
    (id) => _query(context, id, MediaKind.images),
  );

  @override
  Future<MediaTask> submitVideo(MediaContext context, MediaInput input) =>
      _submit(context, input);

  @override
  Future<MediaTask> queryVideo(MediaContext context, String id) =>
      _query(context, id, MediaKind.videos);

  Future<MediaTask> _submit(MediaContext context, MediaInput input) async {
    final settings = context.model.settings;
    final workflow = object(jsonDecode(jsonEncode(settings['workflow'])));
    final inputs = object(settings['inputs']);
    if (workflow.isEmpty || nonEmptyString(inputs['prompt']) == null) {
      throw const MediaException(
        503,
        'Configure a ComfyUI workflow and prompt binding.',
      );
    }
    final uploads = {
      ...input.frames,
      for (final (index, reference) in input.videoReferences.indexed)
        'reference_${index + 1}': reference.url,
    };
    if (input.videoReferences.any((item) => item.type != 'image_url')) {
      throw const MediaException(
        400,
        'This ComfyUI workflow accepts image references.',
      );
    }
    _bind(workflow, inputs, 'prompt', input.prompt);
    final dimensionFields = ['size', 'aspect_ratio', 'resolution'];
    final mapsDimensions =
        context.model.kind == MediaKind.images &&
        dimensionFields.any(input.fields.containsKey);
    if (mapsDimensions) {
      final dimensions = imageDimensions(
        input,
        defaultSide: settings['defaultSide'] is int
            ? settings['defaultSide'] as int
            : 1024,
      );
      _bind(workflow, inputs, 'width', dimensions.width);
      _bind(workflow, inputs, 'height', dimensions.height);
    }
    for (final key in [
      'aspect_ratio',
      'resolution',
      'n',
      'seed',
      'duration',
      'generate_audio',
    ]) {
      if (!input.fields.containsKey(key) ||
          mapsDimensions && dimensionFields.contains(key) ||
          key == 'n' && input.n == 1 && !inputs.containsKey(key)) {
        continue;
      }
      _bind(workflow, inputs, key, input.fields[key]);
    }
    for (final upload in uploads.entries) {
      _target(workflow, inputs, upload.key);
      _checkReference(context, upload.value);
    }
    for (final upload in uploads.entries) {
      final name = await _upload(context, upload.value);
      _bind(workflow, inputs, upload.key, name);
    }
    final result = await context.post('/prompt', {'prompt': workflow});
    if (object(result['node_errors']).isNotEmpty) {
      throw const MediaException(502, 'ComfyUI reported workflow node errors.');
    }
    return submittedTask(result['prompt_id']);
  }

  void _bind(Json workflow, Json bindings, String name, Object? value) {
    final (inputs, key) = _target(workflow, bindings, name);
    inputs[key] = value;
  }

  (Json, String) _target(Json workflow, Json bindings, String name) {
    final target = nonEmptyString(bindings[name]);
    if (target == null) {
      throw MediaException(400, 'This workflow has no binding for $name.');
    }
    final separator = target.indexOf('.');
    if (separator < 1 || separator == target.length - 1) {
      throw MediaException(503, 'Invalid ComfyUI binding for $name.');
    }
    final nodeInputs = object(
      workflow[target.substring(0, separator)],
    )['inputs'];
    final key = target.substring(separator + 1);
    if (nodeInputs is! Json || !nodeInputs.containsKey(key)) {
      throw MediaException(
        503,
        'ComfyUI binding for $name points to a missing input.',
      );
    }
    return (nodeInputs, key);
  }

  void _checkReference(MediaContext context, String url) {
    if (url.startsWith('data:')) return;
    final uri = Uri.parse(url);
    if (!array(context.model.settings['referenceHosts']).contains(uri.host)) {
      throw const MediaException(
        400,
        'Send a base64 image or use a configured reference host.',
      );
    }
  }

  Future<String> _upload(MediaContext context, String url) async {
    final uri = Uri.parse(url);
    final List<int> bytes;
    final String? mime;
    if (uri.scheme == 'data') {
      try {
        final data = UriData.parse(url);
        bytes = data.contentAsBytes();
        mime = data.mimeType;
      } on FormatException {
        throw const MediaException(400, 'Invalid base64 reference image.');
      }
    } else {
      final response = await context.transport.download(
        uri,
        followRedirects: false,
      );
      bytes = await readMediaBytes(
        response.stream.timeout(mediaQueryTimeout),
        16 * 1024 * 1024,
        overflowStatus: 413,
      );
      mime = response.headers['content-type']?.split(';').first;
    }
    final extension = switch (mime) {
      'image/png' => 'png',
      'image/jpeg' => 'jpg',
      'image/webp' => 'webp',
      _ => throw const MediaException(
        400,
        'Use a PNG, JPEG or WebP reference image.',
      ),
    };
    if (bytes.isEmpty || bytes.length > 16 * 1024 * 1024) {
      throw const MediaException(413, 'Reference image size is out of range.');
    }
    final request = http.MultipartRequest('POST', context.uri('/upload/image'))
      ..followRedirects = false
      ..fields['type'] = 'input'
      ..files.add(
        http.MultipartFile.fromBytes(
          'image',
          bytes,
          filename:
              'lite-oneapi-${_random.nextInt(1 << 32)}-${DateTime.now().microsecondsSinceEpoch}.$extension',
        ),
      );
    final uploaded = await context.transport.sendJson(request);
    final name = nonEmptyString(uploaded['name']);
    if (name == null) {
      throw const MediaException(502, 'ComfyUI did not accept the image.');
    }
    final subfolder = nonEmptyString(uploaded['subfolder']);
    return subfolder == null ? name : '$subfolder/$name';
  }

  Future<MediaTask> _query(
    MediaContext context,
    String id,
    MediaKind kind,
  ) async {
    final history = await context.get('/history/$id');
    final entry = object(history[id]);
    if (entry.isEmpty) {
      final queue = await context.get('/queue');
      final running = array(queue['queue_running']).any((job) {
        final elements = array(job);
        return elements.length >= 2 && elements[1] == id;
      });
      return MediaTask(
        id,
        running ? MediaStatus.inProgress : MediaStatus.pending,
      );
    }
    final status = object(entry['status']);
    final statusText = status['status_str'];
    if (statusText == 'error' || statusText == 'interrupted') {
      return MediaTask(
        id,
        MediaStatus.failed,
        error: 'The ComfyUI workflow failed.',
      );
    }
    final files = _outputs(context, object(entry['outputs']), kind);
    if (status['completed'] == true || statusText == 'success') {
      return MediaTask(
        id,
        files.isNotEmpty ? MediaStatus.completed : MediaStatus.failed,
        assets: files,
        error: files.isEmpty
            ? 'The workflow did not produce a configured output.'
            : null,
      );
    }
    return MediaTask(id, MediaStatus.inProgress);
  }

  List<MediaAsset> _outputs(
    MediaContext context,
    Json outputs,
    MediaKind kind,
  ) {
    final allowed = array(context.model.settings['outputNodes']);
    final assets = <MediaAsset>[];
    for (final result in outputs.entries) {
      if (allowed.isNotEmpty && !allowed.contains(result.key)) continue;
      final output = object(result.value);
      for (final key
          in kind == MediaKind.images
              ? ['images']
              : ['videos', 'gifs', 'images']) {
        for (final raw in array(output[key])) {
          final file = object(raw);
          final name = nonEmptyString(file['filename']);
          if (name == null) continue;
          final extension = name.split('.').last.toLowerCase();
          final mime = kind == MediaKind.images
              ? switch (extension) {
                  'png' || 'jpg' || 'jpeg' || 'webp' => imageMime(extension),
                  _ => null,
                }
              : switch (extension) {
                  'mp4' => 'video/mp4',
                  'webm' => 'video/webm',
                  'mov' => 'video/quicktime',
                  _ => null,
                };
          if (mime == null) continue;
          final uri = context.uri('/view', {
            'filename': name,
            'subfolder': nonEmptyString(file['subfolder']) ?? '',
            'type': nonEmptyString(file['type']) ?? 'output',
          });
          assets.add(
            MediaAsset.fromValue(
              uri.toString(),
              mediaType: mime,
              private: true,
            ),
          );
        }
      }
    }
    return assets;
  }
}
