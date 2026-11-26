import 'package:shelf/shelf.dart';

import '../model.dart';
import '../utils/pool.dart';
import 'jobs.dart';
import 'model.dart';

class MediaAccess {
  final Env? environment;
  final bool transparent;
  final Map<String, Pool<ApiKey>> pools;

  MediaAccess({
    this.environment,
    this.transparent = false,
    Map<String, Pool<ApiKey>>? pools,
  }) : pools =
           pools ??
           (environment?.adapterKeys.map(
                 (name, keys) => MapEntry(name, Pool(keys)),
               ) ??
               {});

  bool get managed => !transparent && environment != null;

  String authenticate(Request request) {
    final authorization = request.headers['authorization'] ?? '';
    final match = RegExp(
      r'^Bearer\s+(\S+)$',
      caseSensitive: false,
    ).firstMatch(authorization.trim());
    final key = match?.group(1);
    if (key == null) {
      throw const MediaException(401, 'A Bearer API key is required.');
    }
    if (managed &&
        environment!.apiKeys.isNotEmpty &&
        !environment!.apiKeys.contains(key)) {
      throw const MediaException(401, 'Invalid API key.');
    }
    return key;
  }

  String owner(String key) => mediaFingerprint('client:$key');

  String? credential(String? key) =>
      key == null ? null : mediaFingerprint('upstream:$key');

  Future<T> withKey<T>(
    String clientKey,
    MediaModel model,
    bool requiresKey,
    Future<T> Function(String?) action,
  ) async {
    final lease = leaseKey(
      clientKey,
      model.keyName,
      requiresKey,
      adapter: model.adapter,
    );
    try {
      return await action(lease.key);
    } finally {
      lease.release?.call();
    }
  }

  bool hasKey(String keyName) =>
      !managed || pools[keyName]?.items.isNotEmpty == true;

  ({String? key, void Function()? release}) leaseKey(
    String clientKey,
    String keyName,
    bool requiresKey, {
    required String adapter,
  }) {
    if (!requiresKey) return (key: null, release: null);
    if (!managed) return (key: clientKey, release: null);
    final pool = pools[keyName];
    if (pool == null || pool.items.isEmpty) {
      throw MediaException(
        503,
        'No upstream API key is configured for $adapter.',
      );
    }
    final IndexItem<ApiKey> selected;
    try {
      selected = pool.fetch();
    } on PoolExhaustedException {
      throw const MediaException(429, 'All upstream API keys are busy.');
    }
    try {
      return (
        key: _rawKey(selected.item),
        release: () => pool.release(selected.id),
      );
    } on MediaException {
      pool.release(selected.id);
      rethrow;
    }
  }

  String? jobKey(String clientKey, MediaModel model, MediaVideoJob job) {
    final fingerprint = job.credential;
    if (fingerprint == null) return null;
    if (!managed && credential(clientKey) == fingerprint) return clientKey;
    for (final candidate
        in environment?.adapterKeys[model.keyName] ?? <ApiKey>[]) {
      if (candidate.type == ApiKeyType.bearer &&
          credential(candidate.apiKey) == fingerprint) {
        return candidate.apiKey;
      }
    }
    throw const MediaException(
      503,
      'The upstream key for this video job is unavailable.',
    );
  }

  String _rawKey(ApiKey key) {
    if (key.type != ApiKeyType.bearer || key.apiKey.isEmpty) {
      throw const MediaException(
        503,
        'Media upstreams require an API key of type bearer.',
      );
    }
    return key.apiKey;
  }
}
