import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../adapters/music/adapter.dart';
import '../media/model.dart';
import 'model.dart';
import 'route.dart';

enum MusicStatus {
  queued('queued'),
  inProgress('in_progress'),
  completed('completed'),
  failed('failed'),
  cancelled('cancelled'),
  deleted('deleted');

  final String wireName;

  const MusicStatus(this.wireName);

  bool get active => this == queued || this == inProgress;
}

const _maxTrackBytes = 72 * 1024 * 1024;

class MusicTask {
  final String id;
  final String model;
  final int createdMicros;
  final String? requestHash;
  final MusicStatus status;
  final int? completedAt;
  final List<StoredMusicTrack> tracks;
  final Json? error;

  const MusicTask({
    required this.id,
    required this.model,
    required this.createdMicros,
    this.requestHash,
    this.status = MusicStatus.queued,
    this.completedAt,
    this.tracks = const [],
    this.error,
  });

  MusicTask.fromStorage(Json json)
    : id = json['id'] as String,
      model = json['model'] as String? ?? '',
      createdMicros = json['createdMicros'] as int,
      requestHash = json['requestHash'] as String?,
      status = MusicStatus.values.byName(json['status'] as String),
      completedAt = json['completedAt'] as int?,
      tracks = array(json['tracks'])
          .map((raw) => StoredMusicTrack.fromStorage(raw as Json))
          .toList(),
      error = json['error'] as Json?;

  MusicTask update(
    MusicStatus status, {
    int? completedAt,
    List<StoredMusicTrack> tracks = const [],
    Json? error,
  }) => MusicTask(
    id: id,
    model: status == MusicStatus.deleted ? '' : model,
    createdMicros: createdMicros,
    requestHash: requestHash,
    status: status,
    completedAt: completedAt,
    tracks: tracks,
    error: error,
  );

  Json toStorage() => {
    'id': id,
    if (status != MusicStatus.deleted) 'model': model,
    'createdMicros': createdMicros,
    'requestHash': ?requestHash,
    'status': status.name,
    'completedAt': ?completedAt,
    if (tracks.isNotEmpty)
      'tracks': [for (final track in tracks) track.toStorage()],
    'error': ?error,
  };

  Json toJson(MusicRoute route) {
    final durations = tracks
        .map((track) => track.metadata['duration'])
        .whereType<num>();
    return {
      'id': id,
      'object': 'music',
      'model': model,
      'status': status.wireName,
      'created_at': createdMicros ~/ Duration.microsecondsPerSecond,
      if (status == MusicStatus.queued) 'progress': 0,
      if (status == MusicStatus.completed) ...{
        'progress': 100,
        'completed_at': completedAt,
        'data': [for (final track in tracks) track.toJson(route, id)],
        'usage': {
          'generated_tracks': tracks.length,
          if (durations.length == tracks.length)
            'generated_seconds': durations.fold<num>(
              0,
              (total, value) => total + value,
            ),
        },
      },
      'error': ?error,
    };
  }
}

class StoredMusicTrack {
  final String id;
  final String mediaType;
  final Json metadata;

  const StoredMusicTrack(this.id, this.mediaType, this.metadata);

  StoredMusicTrack.fromStorage(Json json)
    : id = json['id'] as String,
      mediaType = json['mediaType'] as String,
      metadata = json['metadata'] as Json;

  Json toStorage() => {'id': id, 'mediaType': mediaType, 'metadata': metadata};

  Json toJson(MusicRoute route, String taskId) => {
    ...metadata,
    'id': id,
    'audio_url': route.trackPath(taskId, id),
  };
}

class MusicTaskStore {
  static final _random = Random.secure();
  static final _taskId = RegExp(r'^music_[A-Za-z0-9_-]{1,64}$');
  static final _trackId = RegExp(r'^track_[1-9][0-9]*$');

  final Directory directory;

  const MusicTaskStore(this.directory);

  static bool validId(String id) => _taskId.hasMatch(id);

  String newId() =>
      'music_${base64UrlEncode(List.generate(18, (_) => _random.nextInt(256)))}';

  Future<List<String>> list(String owner) async {
    final root = _owner(owner);
    return _storage(() async {
      if (!await root.exists()) return [];
      final ids = <String>[];
      await for (final entry in root.list(followLinks: false)) {
        if (entry is! Directory) continue;
        final id = entry.uri.pathSegments.where((part) => part.isNotEmpty).last;
        if (validId(id)) ids.add(id);
      }
      return ids;
    });
  }

  Future<MusicTask?> load(String owner, String id) {
    if (!validId(id)) return Future.value(null);
    final file = _file(owner, id);
    return _storage(() async {
      if (!await file.exists()) return null;
      try {
        final task = MusicTask.fromStorage(
          jsonDecode(await file.readAsString()) as Json,
        );
        if (task.id == id) return task;
      } on FormatException {
        throw _invalidMetadata;
      } on TypeError {
        throw _invalidMetadata;
      } on ArgumentError {
        throw _invalidMetadata;
      }
      throw _invalidMetadata;
    });
  }

  Future<void> save(String owner, MusicTask task) {
    final target = _file(owner, task.id);
    final temporary = File('${target.path}.tmp');
    return _storage(() async {
      await target.parent.create(recursive: true);
      await temporary.writeAsString(jsonEncode(task.toStorage()), flush: true);
      await temporary.rename(target.path);
    });
  }

  Future<StoredMusicTrack> saveTrack(
    String owner,
    String id,
    int index,
    GeneratedMusicTrack track,
  ) => _storage(() async {
    final trackId = 'track_$index';
    final target = _audio(owner, id, trackId);
    await target.parent.create(recursive: true);
    final file = await target.open(mode: FileMode.write);
    var length = 0;
    try {
      await for (final chunk in track.audio) {
        length += chunk.length;
        if (length > _maxTrackBytes) {
          throw const MusicException(
            502,
            'content_too_large',
            'The generated audio exceeds the size limit.',
          );
        }
        await file.writeFrom(chunk);
      }
      if (length == 0) throw const MusicException.badUpstream();
      await file.flush();
    } finally {
      await file.close();
    }
    return StoredMusicTrack(trackId, track.mediaType, track.metadata);
  });

  Future<void> clearAudio(String owner, String id) => _storage(() async {
    final folder = _audioDirectory(owner, id);
    if (await folder.exists()) await folder.delete(recursive: true);
  });

  Future<({Stream<List<int>> body, int length})> download(
    String owner,
    String id,
    String trackId,
  ) => _storage(() async {
    if (!_trackId.hasMatch(trackId)) throw _invalidMetadata;
    final file = _audio(owner, id, trackId);
    if (!await file.exists()) {
      throw const MusicException(
        410,
        'content_expired',
        'The generated audio is unavailable.',
      );
    }
    final handle = await file.open();
    try {
      return (body: _read(handle), length: await handle.length());
    } catch (_) {
      await handle.close();
      rethrow;
    }
  });

  Stream<List<int>> _read(RandomAccessFile file) async* {
    try {
      while (true) {
        final chunk = await file.read(64 * 1024);
        if (chunk.isEmpty) return;
        yield chunk;
      }
    } finally {
      await file.close();
    }
  }

  static const _invalidMetadata = MusicException(
    500,
    'invalid_task_metadata',
    'The music task metadata is invalid.',
  );

  Future<T> _storage<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on FileSystemException {
      throw const MusicException(
        503,
        'storage_unavailable',
        'Music task storage is unavailable.',
      );
    }
  }

  Directory _owner(String owner) =>
      Directory.fromUri(directory.absolute.uri.resolve('$owner/'));
  Directory _audioDirectory(String owner, String id) =>
      Directory.fromUri(_owner(owner).uri.resolve('$id/audio/'));
  File _file(String owner, String id) =>
      File.fromUri(_owner(owner).uri.resolve('$id/task.json'));
  File _audio(String owner, String id, String trackId) =>
      File.fromUri(_audioDirectory(owner, id).uri.resolve('$trackId.audio'));
}
