import 'dart:async';
import 'dart:math';

import 'model.dart';
import 'route.dart';
import 'transport.dart';

abstract class MediaAdapter {
  const MediaAdapter();

  bool get requiresKey => true;
  Set<String>? parameters(MediaKind kind);

  Future<MediaImages> generateImage(MediaContext context, MediaInput input) =>
      throw const MediaException(
        400,
        'This upstream does not generate images.',
      );

  Future<MediaTask> submitVideo(MediaContext context, MediaInput input) =>
      throw const MediaException(
        400,
        'This upstream does not generate videos.',
      );

  Future<MediaTask> queryVideo(MediaContext context, String id) =>
      throw const MediaException(
        400,
        'This upstream does not generate videos.',
      );
}

String mediaId(Object? value) {
  final id = value is int ? value.toString() : nonEmptyString(value);
  if (id == null ||
      !RegExp(r'^[a-zA-Z0-9_.:-]{1,256}$').hasMatch(id) ||
      id == '.' ||
      id == '..') {
    throw const MediaException(
      502,
      'The upstream returned an invalid task ID.',
    );
  }
  return id;
}

MediaStatus mediaStatus(Object? value) {
  return switch (nonEmptyString(value)?.toLowerCase()) {
    'created' ||
    'submitted' ||
    'queued' ||
    'queueing' ||
    'pending' ||
    'queue' ||
    'waiting' => MediaStatus.pending,
    'in_progress' ||
    'processing' ||
    'running' ||
    'preparing' ||
    'generating' ||
    'inprogress' => MediaStatus.inProgress,
    'success' ||
    'succeeded' ||
    'succeed' ||
    'completed' ||
    'finished' => MediaStatus.completed,
    'failed' || 'fail' || 'error' => MediaStatus.failed,
    'cancelled' || 'canceled' => MediaStatus.cancelled,
    'expired' || 'timeout' => MediaStatus.expired,
    _ => throw const MediaException(
      502,
      'The upstream returned an unknown task status.',
    ),
  };
}

String? mediaError(Json response) {
  final message =
      nonEmptyString(object(response['error'])['message']) ??
      nonEmptyString(response['error']) ??
      nonEmptyString(response['message']) ??
      nonEmptyString(response['status_msg']) ??
      nonEmptyString(response['err_code']);
  if (message == null) return null;
  return message.length > 500 ? message.substring(0, 500) : message;
}

MediaTask submittedTask(Object? id, [Object? status]) => MediaTask(
  mediaId(id),
  status == null ? MediaStatus.pending : mediaStatus(status),
);

List<MediaAsset> assetsFrom(
  Object? results, {
  String urlKey = 'url',
  String? defaultMediaType,
}) {
  final assets = <MediaAsset>[];
  for (final item in array(results)) {
    final entry = object(item);
    final value =
        nonEmptyString(entry['b64_json']) ??
        nonEmptyString(entry[urlKey]) ??
        nonEmptyString(item);
    if (value != null) {
      assets.add(
        MediaAsset.fromValue(
          value,
          mediaType: nonEmptyString(entry['media_type']) ?? defaultMediaType,
        ),
      );
    }
  }
  return assets;
}

MediaImages nativeImages(Json result, {String? defaultMediaType}) =>
    MediaImages(
      assetsFrom(result['data'], defaultMediaType: defaultMediaType),
      usage: result['usage'] is Json ? result['usage'] as Json : null,
    );

Future<MediaImages> waitForImages(
  MediaContext context,
  MediaTask task,
  Future<MediaTask> Function(String) query,
) async {
  final configuredInterval = context.model.settings['pollIntervalMs'];
  final interval = Duration(
    milliseconds: configuredInterval is int && configuredInterval >= 100
        ? configuredInterval
        : 1500,
  );
  final started = Stopwatch()..start();
  try {
    while (task.status == MediaStatus.pending ||
        task.status == MediaStatus.inProgress) {
      if (started.elapsed + interval >= mediaImageTimeout) {
        throw TimeoutException('Image generation deadline');
      }
      await Future<void>.delayed(interval);
      task = await query(task.id).timeout(mediaImageTimeout - started.elapsed);
    }
  } on TimeoutException {
    throw const MediaException(
      504,
      'The upstream image task did not finish in time.',
    );
  }
  if (task.status != MediaStatus.completed) {
    throw MediaException(502, task.error ?? 'The upstream image task failed.');
  }
  return MediaImages(task.assets);
}

({int width, int height}) imageDimensions(
  MediaInput input, {
  int defaultSide = 1024,
  int multiple = 16,
}) {
  if (input.size case final size?) {
    final dimensions = size.split('x').map(int.parse).toList();
    return (width: dimensions[0], height: dimensions[1]);
  }
  final side = switch (input.resolution?.toUpperCase()) {
    null => defaultSide,
    '0.5K' => 512,
    '1K' => 1024,
    '1.5K' => 1536,
    '2K' => 2048,
    '3K' => 3072,
    '4K' => 4096,
    '8K' => 8192,
    _ => throw const MediaException(400, 'Unsupported image resolution.'),
  };
  if (input.aspectRatio == null || input.aspectRatio == '1:1') {
    return (width: side, height: side);
  }
  final ratio = input.aspectRatio!.split(':').map(int.parse).toList();
  final factor = sqrt(ratio[0] / ratio[1]);
  int round(double value) =>
      max(multiple, (value / multiple).round() * multiple);
  return (width: round(side * factor), height: round(side / factor));
}

String imageMime(String? format) => switch (format?.toLowerCase()) {
  'jpg' || 'jpeg' => 'image/jpeg',
  'webp' => 'image/webp',
  'gif' => 'image/gif',
  _ => 'image/png',
};
