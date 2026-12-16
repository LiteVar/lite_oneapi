import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:web_socket_channel/web_socket_channel.dart';

import '../adapters/realtime/adapter.dart';
import '../adapters/realtime/doubao/adapter.dart';
import '../adapters/realtime/omni.dart';
import 'route.dart';

class RealtimeSession {
  final RealtimeRoute route;
  final WebSocketChannel client;
  final _finished = Completer<void>();
  final _pending = Queue<String>();
  int _pendingSize = 0;
  String? _waitingFor;
  Timer? _deadline;
  WebSocket? _upstream;
  RealtimeAdapter? _adapter;

  RealtimeSession(this.route, this.client);

  Future<void> run(Map<String, String> headers) async {
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    unawaited(_finished.future.then((_) => http.close(force: true)));
    final incoming = client.stream.listen(
      _clientFrame,
      onDone: _finish,
      onError: (Object _) => _finish(),
    );
    StreamSubscription? outgoing;
    try {
      final socket = await WebSocket.connect(
        route.uri.toString(),
        headers: headers,
        customClient: http,
        compression: CompressionOptions.compressionOff,
      ).timeout(const Duration(seconds: 15));
      _upstream = socket;
      if (_finished.isCompleted) return;
      socket.pingInterval = const Duration(seconds: 30);
      void send(Event event) {
        if (_finished.isCompleted) return;
        if (event['type'] == 'session.create' ||
            event['type'] == 'session.update') {
          _waitingFor = event['type'] == 'session.create'
              ? 'session.created'
              : 'session.updated';
          _deadline = Timer(
            const Duration(seconds: 15),
            () => _fail('session_timeout'),
          );
        }
        socket.add(jsonEncode(event));
      }

      _adapter = switch (route.provider) {
        RealtimeProvider.openai => null, // Keep the original GA frames intact.
        RealtimeProvider.qwen ||
        RealtimeProvider.glm => OmniAdapter(route, send, _emit),
        RealtimeProvider.doubao => DoubaoAdapter(route, send, _emit),
      };
      outgoing = socket.listen(
        _serverFrame,
        onDone: () => _finish(socket.closeCode),
        onError: (Object _) => _fail('upstream_error'),
      );
      _adapter?.start();
      _drain();
      await _finished.future;
    } catch (_) {
      _fail('upstream_connection_failed');
    } finally {
      _deadline?.cancel();
      _adapter?.dispose();
      await incoming.cancel();
      await outgoing?.cancel();
      await _upstream?.close();
    }
  }

  void _clientFrame(dynamic frame) {
    if (_finished.isCompleted) return;
    if (frame is! String) {
      _emit(errorEvent('invalid_event', 'Expected a JSON text event.'));
      return;
    }
    if ((_upstream == null || _waitingFor != null) &&
        (_pendingSize + frame.length > 1024 * 1024 || _pending.length >= 128)) {
      _fail('connection_buffer_full');
      return;
    }
    _pendingSize += frame.length;
    _pending.add(frame);
    _drain();
  }

  // A client may start streaming before the upstream finishes negotiating
  // its audio format. Preserve event order across both handshake phases.
  void _drain() {
    while (_upstream != null &&
        !_finished.isCompleted &&
        _waitingFor == null &&
        _pending.isNotEmpty) {
      final frame = _pending.first;
      if (!_forward(frame)) return;
      _pending.removeFirst();
      _pendingSize -= frame.length;
    }
  }

  bool _forward(String frame) {
    String? id;
    try {
      if (_adapter == null) {
        _upstream!.add(frame);
        return true;
      }
      final event = _parse(frame);
      if (event['event_id'] is String) id = event['event_id'];
      if (!_adapter!.prepareInput(event)) return false;
      _adapter!.fromClient(event);
    } on FormatException catch (e) {
      _emit(
        errorEvent(
          'invalid_event',
          e.message.isEmpty ? 'Expected a JSON text event.' : e.message,
          id: id,
        ),
      );
    } catch (_) {
      _fail('relay_error');
    }
    return true;
  }

  void _serverFrame(dynamic frame) {
    if (_finished.isCompleted) return;
    try {
      if (_adapter == null) {
        client.sink.add(frame);
      } else {
        final event = _parse(frame);
        _adapter!.fromServer(event);
        final type = event['type'];
        if (type == 'session.closed') {
          _finish();
        } else if (_waitingFor != null &&
            (type == _waitingFor || type == 'error')) {
          _deadline?.cancel();
          if (type == 'error') {
            if (_waitingFor == 'session.created') _finish(4502);
            _pending.clear();
            _pendingSize = 0;
          }
          _waitingFor = null;
          _drain();
        }
      }
    } catch (_) {
      _fail('invalid_upstream_event');
    }
  }

  Event _parse(dynamic frame) {
    if (frame is String) {
      final data = jsonDecode(frame);
      if (data is Event && data['type'] is String) return data;
    }
    throw const FormatException('Expected a JSON event with a type.');
  }

  void _emit(Event event) {
    if (!_finished.isCompleted) client.sink.add(jsonEncode(event));
  }

  void _fail(String code) {
    _emit(errorEvent(code, 'Realtime connection failed.', server: true));
    _finish(4502);
  }

  void _finish([int? code]) {
    if (_finished.isCompleted) return;
    _finished.complete();
    final status = code == null || code == 1000
        ? 1000
        : (code >= 3000 && code < 5000 ? code : 4502);
    unawaited(client.sink.close(status));
  }
}
