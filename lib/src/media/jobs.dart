import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'model.dart';

String mediaFingerprint(String value) =>
    sha256.convert(utf8.encode(value)).toString();

class MediaVideoJob {
  final String id;
  final String owner;
  final String model;
  final String adapter;
  final String upstreamModel;
  final String upstreamBaseUrl;
  final String upstreamJob;
  final String keyName;
  final List<String> outputNodes;
  final String? credential;

  const MediaVideoJob({
    required this.id,
    required this.owner,
    required this.model,
    required this.adapter,
    required this.upstreamModel,
    required this.upstreamBaseUrl,
    required this.upstreamJob,
    required this.keyName,
    required this.outputNodes,
    required this.credential,
  });

  factory MediaVideoJob.fromJson(Json json) => MediaVideoJob(
    id: json['id'] as String,
    owner: json['owner'] as String,
    model: json['model'] as String,
    adapter: json['adapter'] as String,
    upstreamModel: json['upstreamModel'] as String,
    upstreamBaseUrl: json['upstreamBaseUrl'] as String,
    upstreamJob: json['upstreamJob'] as String,
    keyName: json['keyName'] as String,
    outputNodes: array(json['outputNodes']).cast<String>(),
    credential: json['credential'] as String?,
  );

  Json toJson() => {
    'id': id,
    'owner': owner,
    'model': model,
    'adapter': adapter,
    'upstreamModel': upstreamModel,
    'upstreamBaseUrl': upstreamBaseUrl,
    'upstreamJob': upstreamJob,
    'keyName': keyName,
    'outputNodes': outputNodes,
    'credential': credential,
  };
}

class MediaJobStore {
  static final _id = RegExp(r'^gen-vid-\d{1,16}-[a-zA-Z0-9]{20}$');
  static final _random = Random.secure();
  static const _alphabet =
      '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz';

  final Directory directory;

  const MediaJobStore(this.directory);

  String createId() {
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final suffix = String.fromCharCodes(
      List.generate(
        20,
        (_) => _alphabet.codeUnitAt(_random.nextInt(_alphabet.length)),
      ),
    );
    return 'gen-vid-$timestamp-$suffix';
  }

  Future<void> checkWritable() async {
    try {
      await directory.create(recursive: true);
      final probe = await directory.createTemp('.write-');
      await probe.delete();
    } on FileSystemException {
      throw const MediaException(503, 'Video job storage is unavailable.');
    }
  }

  Future<void> save(MediaVideoJob job) async {
    final target = _file(job.id);
    final temporary = File('${target.path}.tmp');
    try {
      await temporary.writeAsString(jsonEncode(job.toJson()), flush: true);
      await temporary.rename(target.path);
    } on FileSystemException {
      if (await temporary.exists()) await temporary.delete();
      throw const MediaException(503, 'Video job storage is unavailable.');
    }
  }

  Future<MediaVideoJob?> load(String id) async {
    if (!_id.hasMatch(id)) return null;
    final file = _file(id);
    try {
      if (!await file.exists()) return null;
      final job = MediaVideoJob.fromJson(
        object(jsonDecode(await file.readAsString())),
      );
      if (job.id == id) return job;
      throw const FormatException('Video job ID mismatch.');
    } on FileSystemException {
      throw const MediaException(503, 'Video job storage is unavailable.');
    } on FormatException {
      throw const MediaException(500, 'Video job metadata is invalid.');
    } on TypeError {
      throw const MediaException(500, 'Video job metadata is invalid.');
    }
  }

  File _file(String id) =>
      File.fromUri(directory.absolute.uri.resolve('$id.json'));
}
