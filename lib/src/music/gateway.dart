import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';

import '../adapters/music/acestep/adapter.dart';
import '../adapters/music/adapter.dart';
import '../adapters/music/audio_cpp/adapter.dart';
import '../adapters/music/elevenlabs/adapter.dart';
import '../adapters/music/lyria/adapter.dart';
import '../adapters/music/minimax/adapter.dart';
import '../adapters/music/minimax_local/adapter.dart';
import '../adapters/music/mureka/adapter.dart';
import '../adapters/music/stable_audio_3/adapter.dart';
import '../config.dart';
import '../media/access.dart';
import '../media/jobs.dart';
import '../media/model.dart';
import '../media/transport.dart';
import '../utils/dir.dart';
import '../utils/logger.dart';
import 'model.dart';
import 'route.dart';
import 'tasks.dart';

final MusicGateway configuredMusicGateway = MusicGateway.fromEnvironment();

class MusicGateway {
  static const _adapters = <String, MusicAdapter>{
    'minimax': MiniMaxMusicAdapter(),
    'elevenlabs': ElevenLabsMusicAdapter(),
    'acestep': AceStepMusicAdapter(),
    'mureka': MurekaMusicAdapter(),
    'lyria': LyriaMusicAdapter(),
    'minimax-local': LocalMiniMaxMusicAdapter(),
    'stable-audio-3': StableAudio3Adapter(),
    'yue2': AudioCppMusicAdapter.yue2(),
    'magenta-rt2': AudioCppMusicAdapter.magenta(),
  };
  static const _requestLimit = 12 * 1024 * 1024;

  final Map<String, MusicModel> _models = {};
  final Set<String> _running = {};
  final Map<String, Future<void>> _locks = {};
  final MusicTaskStore tasks;
  final MediaAccess access;
  final MediaTransport transport;
  final int maxConcurrentTasks;

  MusicGateway({
    required Iterable<MusicModel> models,
    required this.tasks,
    required this.access,
    this.maxConcurrentTasks = 8,
    http.Client? httpClient,
  }) : transport = MediaTransport(httpClient) {
    if (maxConcurrentTasks < 1) {
      throw const FormatException(
        'maxConcurrentTasks must be a positive integer.',
      );
    }
    for (final model in models) {
      if (!_adapters.containsKey(model.adapter)) {
        throw FormatException('Invalid music adapter for ${model.id}.');
      }
      if (_models.containsKey(model.id)) {
        throw FormatException('Duplicate music model ${model.id}.');
      }
      _models[model.id] = model;
    }
  }

  factory MusicGateway.fromEnvironment() {
    final path = Platform.environment['LITE_ONEAPI_MUSIC_CONFIG'];
    final file = File(path ?? '${Dir.executableDir()}/music.json').absolute;
    final settings = file.existsSync() || path != null
        ? jsonDecode(file.readAsStringSync())
        : <String, dynamic>{};
    if (settings is! Json ||
        settings['models'] != null && settings['models'] is! List) {
      throw const FormatException('Invalid music configuration.');
    }
    final models = <MusicModel>[];
    for (final model in array(settings['models'])) {
      if (model is! Json) throw const FormatException('Invalid music model.');
      if (model['enabled'] != false) models.add(MusicModel.fromJson(model));
    }
    final directory = nonEmptyString(settings['jobDirectory']) ?? 'music-jobs';
    return MusicGateway(
      models: models,
      tasks: MusicTaskStore(
        Directory.fromUri(file.uri.resolveUri(Uri.file(directory))),
      ),
      access: MediaAccess(
        environment: env,
        transparent: config.mode?.transparent == true,
        pools: adapterKeyPools,
      ),
      maxConcurrentTasks: settings['maxConcurrentTasks'] as int? ?? 8,
    );
  }

  Future<Response> handle(Request request, MusicRoute route) async {
    try {
      final key = access.authenticate(request);
      final owner = access.owner(key);
      switch (route.tail) {
        case ['models']:
          if (request.method != 'GET') return _method('GET');
          return _json(200, {
            'object': 'list',
            'data': [
              for (final model in _models.values.where(_available))
                _modelJson(model),
            ],
          });
        case ['models', final String id]:
          if (request.method != 'GET') return _method('GET');
          return _json(200, _modelJson(_model(id)));
        case []:
          return switch (request.method) {
            'POST' => await _create(request, route, key, owner),
            'GET' => await _list(request, route, owner),
            _ => _method('GET, POST'),
          };
        case [final String id]:
          if (request.method != 'GET' && request.method != 'DELETE') {
            return _method('GET, DELETE');
          }
          return await _locked(id, () async {
            final task = await _current(owner, id);
            if (request.method == 'GET') return _json(200, task.toJson(route));
            if (task.status.active) {
              throw const MusicException(
                409,
                'task_not_terminal',
                'Wait for the task to finish before deleting it.',
              );
            }
            await tasks.clearAudio(owner, id);
            await tasks.save(owner, task.update(MusicStatus.deleted));
            return Response(204);
          });
        case [final String id, 'content']:
          if (request.method != 'GET') return _method('GET');
          return await _locked(id, () => _download(request, owner, id));
        case [final String id, 'cancel']:
          if (request.method != 'POST') return _method('POST');
          return await _locked(id, () async {
            final task = await _current(owner, id);
            if (task.status == MusicStatus.cancelled) {
              return _json(200, task.toJson(route));
            }
            if (!task.status.active) {
              throw const MusicException(
                409,
                'task_not_cancellable',
                'This task has already finished.',
              );
            }
            throw const MusicException(
              409,
              'cancellation_unsupported',
              'This backend does not support cancellation.',
            );
          });
        default:
          throw const MusicException(
            404,
            'not_found',
            'Music endpoint not found.',
          );
      }
    } on MusicException catch (error) {
      return _error(error);
    } on MediaException catch (error) {
      final code = switch (error.status) {
        401 => 'unauthorized',
        413 => 'invalid_request',
        429 => 'rate_limited',
        _ => 'upstream_unavailable',
      };
      return _error(MusicException(error.status, code, error.message));
    }
  }

  bool _available(MusicModel model) =>
      !_requiresKey(model) || access.hasKey(model.keyName);

  bool _requiresKey(MusicModel model) =>
      model.authenticated || _adapters[model.adapter]!.requiresKey;

  MusicModel _model(String id) {
    final model = _models[id];
    if (model == null || !_available(model)) {
      throw const MusicException(
        404,
        'model_not_found',
        'Music model not found.',
        param: 'model',
      );
    }
    return model;
  }

  Json _modelJson(MusicModel model) {
    final adapter = _adapters[model.adapter]!;
    final parameters = adapter.parameters;
    return {
      'id': model.id,
      'object': 'model',
      'name': model.name,
      'type': 'music',
      'supported_parameters': parameters.keys.toList(),
      'capabilities': parameters.map(
        (name, capability) => MapEntry(name, capability.toJson()),
      ),
      if (adapter.constraints.isNotEmpty) 'constraints': adapter.constraints,
      'features': {
        'text_to_music': parameters.containsKey('prompt'),
        'lyrics_to_music': parameters.containsKey('lyrics'),
        'instrumental': parameters.containsKey('instrumental'),
        'reference_audio': parameters.containsKey('input_references'),
        'cancellation': false,
        'webhooks': false,
      },
      if (adapter.providerOptions.isNotEmpty)
        'provider_options': {
          model.adapter: {
            'options': adapter.providerOptions.map(
              (name, capability) => MapEntry(name, capability.toJson()),
            ),
          },
        },
    };
  }

  Future<Response> _create(
    Request request,
    MusicRoute route,
    String key,
    String owner,
  ) async {
    final bytes = await readMediaBytes(
      request.read(),
      _requestLimit,
      overflowStatus: 413,
    );
    final Json fields;
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Json) throw const FormatException();
      fields = decoded;
    } on FormatException {
      throw const MusicException(
        400,
        'invalid_request',
        'The request body must be a JSON object.',
      );
    }
    final idempotencyKey = request.headers['idempotency-key'];
    if (idempotencyKey != null && idempotencyKey.trim().isEmpty) {
      throw const MusicException.invalid(
        'Idempotency-Key',
        'Idempotency-Key must be nonempty.',
      );
    }
    final hash = idempotencyKey == null
        ? null
        : mediaFingerprint(jsonEncode(_canonicalJson(fields)));
    final id = idempotencyKey == null
        ? tasks.newId()
        : 'music_${mediaFingerprint('music:$owner:$idempotencyKey')}';
    return _locked(id, () async {
      final existing = hash == null ? null : await tasks.load(owner, id);
      if (existing != null) {
        if (existing.requestHash != hash) {
          throw const MusicException(
            409,
            'idempotency_conflict',
            'The key was already used with a different request.',
          );
        }
        return _accepted(route, await _current(owner, id, existing));
      }
      final model = _model(MusicRequest.modelId(fields));
      final adapter = _adapters[model.adapter]!;
      final input = MusicRequest.validate(
        fields,
        parameters: adapter.parameters,
        adapter: model.adapter,
        providerOptions: adapter.providerOptions,
      );
      adapter.validate(input);
      if (_running.length >= maxConcurrentTasks) {
        throw const MusicException(
          429,
          'rate_limited',
          'All music generation slots are busy.',
        );
      }
      final lease = access.leaseKey(
        key,
        model.keyName,
        _requiresKey(model),
        adapter: model.adapter,
      );
      final task = MusicTask(
        id: id,
        model: model.id,
        createdMicros: DateTime.now().microsecondsSinceEpoch,
        requestHash: hash,
      );
      _running.add(id);
      try {
        await tasks.save(owner, task);
      } catch (_) {
        _running.remove(id);
        lease.release?.call();
        rethrow;
      }
      final context = MusicContext(model, transport, lease.key);
      unawaited(_generate(owner, task, context, adapter, input, lease.release));
      return _accepted(route, task);
    });
  }

  Future<void> _generate(
    String owner,
    MusicTask task,
    MusicContext context,
    MusicAdapter adapter,
    MusicRequest input,
    void Function()? release,
  ) async {
    try {
      MusicTask result;
      try {
        await tasks.save(owner, task.update(MusicStatus.inProgress));
        final tracks = <StoredMusicTrack>[];
        await for (final track in adapter.generate(context, input)) {
          tracks.add(
            await tasks.saveTrack(owner, task.id, tracks.length + 1, track),
          );
        }
        if (tracks.isEmpty) throw const MusicException.badUpstream();
        result = task.update(
          MusicStatus.completed,
          tracks: tracks,
          completedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        );
      } catch (error) {
        final failure = switch (error) {
          MusicException error => error,
          TimeoutException() ||
          MediaException(status: 504) => const MusicException(
            504,
            'generation_timeout',
            'The music upstream timed out.',
          ),
          MediaException(status: 429) => const MusicException(
            429,
            'rate_limited',
            'The music upstream is busy.',
          ),
          _ => const MusicException(
            502,
            'generation_failed',
            'The music upstream could not generate audio.',
          ),
        };
        result = task.update(MusicStatus.failed, error: failure.toJson());
      }
      await _locked(task.id, () async {
        try {
          await tasks.save(owner, result);
        } finally {
          if (result.status == MusicStatus.failed) {
            await tasks.clearAudio(owner, task.id);
          }
        }
      });
    } on MusicException catch (error) {
      logger.log(
        LogModule.api,
        'Music task storage',
        detail: '${task.id} ${error.message}',
        level: Level.WARNING,
      );
    } finally {
      _running.remove(task.id);
      release?.call();
    }
  }

  Future<MusicTask> _current(
    String owner,
    String id, [
    MusicTask? record,
  ]) async {
    final task = record ?? await tasks.load(owner, id);
    if (task == null || task.status == MusicStatus.deleted) {
      throw const MusicException(
        404,
        'task_not_found',
        'Music task not found.',
      );
    }
    if (!task.status.active || _running.contains(id)) return task;
    const interruption = MusicException(
      503,
      'generation_interrupted',
      'The gateway restarted during music generation.',
    );
    final failed = task.update(
      MusicStatus.failed,
      error: interruption.toJson(),
    );
    await tasks.clearAudio(owner, id);
    await tasks.save(owner, failed);
    return failed;
  }

  Future<Response> _list(
    Request request,
    MusicRoute route,
    String owner,
  ) async {
    final query = request.url.queryParameters;
    final limit = int.tryParse(query['limit'] ?? '20');
    if (limit == null || limit < 1 || limit > 100) {
      throw const MusicException.invalid(
        'limit',
        'limit must be an integer between 1 and 100.',
      );
    }
    final cursor = _cursor(query['cursor']);
    final records = <MusicTask>[];
    for (final id in await tasks.list(owner)) {
      await _locked(id, () async {
        final record = await tasks.load(owner, id);
        if (record == null || record.status == MusicStatus.deleted) return;
        if (cursor != null &&
            _newestFirst(record.createdMicros, id, cursor.time, cursor.id) <=
                0) {
          return;
        }
        records.add(await _current(owner, id, record));
      });
    }
    records.sort(
      (a, b) => _newestFirst(a.createdMicros, a.id, b.createdMicros, b.id),
    );
    final page = records.take(limit).toList();
    return _json(200, {
      'object': 'list',
      'data': page.map((task) => task.toJson(route)).toList(),
      if (records.length > limit)
        'next_cursor': base64UrlEncode(
          utf8.encode('${page.last.createdMicros}:${page.last.id}'),
        ),
    });
  }

  ({int time, String id})? _cursor(String? value) {
    if (value == null) return null;
    try {
      if (value.length <= 160) {
        final parts = utf8.decode(base64Url.decode(value)).split(':');
        if (parts.length == 2 && MusicTaskStore.validId(parts[1])) {
          final time = int.tryParse(parts[0]);
          if (time != null && time >= 0) return (time: time, id: parts[1]);
        }
      }
    } on FormatException {
      // Invalid opaque cursor.
    }
    throw const MusicException.invalid('cursor', 'Invalid music task cursor.');
  }

  int _newestFirst(int time, String id, int otherTime, String otherId) {
    final order = otherTime.compareTo(time);
    return order == 0 ? otherId.compareTo(id) : order;
  }

  Future<Response> _download(Request request, String owner, String id) async {
    final task = await _current(owner, id);
    if (task.status.active) {
      throw const MusicException(
        409,
        'content_not_ready',
        'Music generation has not finished.',
      );
    }
    if (task.status != MusicStatus.completed) {
      throw const MusicException(
        409,
        'content_unavailable',
        'This task has no audio.',
      );
    }
    final trackId = request.url.queryParameters['track_id'];
    if (trackId == null && task.tracks.length > 1) {
      throw const MusicException(
        400,
        'track_id_required',
        'Select a track for this task.',
        param: 'track_id',
      );
    }
    final track = trackId == null
        ? task.tracks.firstOrNull
        : task.tracks.where((track) => track.id == trackId).firstOrNull;
    if (track == null) {
      throw const MusicException(
        404,
        'track_not_found',
        'Music track not found.',
        param: 'track_id',
      );
    }
    final download = await tasks.download(owner, id, track.id);
    return Response.ok(
      download.body,
      headers: {
        'content-type': track.mediaType,
        'content-length': download.length.toString(),
        'cache-control': 'private, no-store',
      },
    );
  }

  Future<T> _locked<T>(String id, Future<T> Function() action) async {
    final previous = _locks[id];
    final current = Completer<void>();
    _locks[id] = current.future;
    try {
      if (previous != null) await previous;
      return await action();
    } finally {
      if (identical(_locks[id], current.future)) _locks.remove(id);
      current.complete();
    }
  }

  Object? _canonicalJson(Object? value) => switch (value) {
    Json object => {
      for (final name in object.keys.toList()..sort())
        name: _canonicalJson(object[name]),
    },
    List values => values.map(_canonicalJson).toList(),
    num number when !number.isFinite => throw const MusicException(
      400,
      'invalid_request',
      'JSON numbers must be finite.',
    ),
    double number when number.abs() <= 9007199254740991 && number % 1 == 0 =>
      number.toInt(),
    _ => value,
  };

  Response _accepted(MusicRoute route, MusicTask task) => _json(
    202,
    task.toJson(route),
    headers: {'location': route.taskPath(task.id)},
  );

  Response _method(String allow) => _json(
    405,
    {
      'error': {'code': 'method_not_allowed', 'message': 'Method not allowed.'},
    },
    headers: {'allow': allow},
  );

  Response _error(MusicException error) => _json(
    error.status,
    {'error': error.toJson()},
    headers: {
      if (error.status == 401) 'www-authenticate': 'Bearer',
      if (error.status == 429) 'retry-after': '1',
    },
  );

  Response _json(
    int status,
    Json json, {
    Map<String, String> headers = const {},
  }) => Response(
    status,
    body: jsonEncode(json),
    headers: {
      ...mediaJsonHeaders,
      'cache-control': 'private, no-store',
      ...headers,
    },
  );
}
