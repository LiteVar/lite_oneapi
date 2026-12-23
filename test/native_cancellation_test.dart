import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lite_oneapi/lite_oneapi_anthropic.dart';
import 'package:lite_oneapi/lite_oneapi_client.dart';
import 'package:test/test.dart';

import 'fixtures/native_upstream.dart';

final _message = MessageCreateRequest(
  model: nativeModel,
  maxTokens: 32,
  messages: [InputMessage.user('Hello')],
);

void main() {
  for (final protocol in LiteOneApiProtocol.values) {
    group(protocol.name, () {
      test(
        'cancels a non-streaming request while waiting for headers',
        () async {
          final upstream = await _HangingUpstream.open();
          final client = _client(upstream.port);
          final token = LiteOneApiCancelToken();
          final result = _create(
            client.withRequestOptions(cancelToken: token),
            protocol,
          );
          final failure = expectLater(
            result,
            throwsA(_kind(LiteOneApiErrorKind.cancelled)),
          );
          await upstream.started.future;
          token.cancel();
          await failure;
          await upstream.disconnected.future;
        },
      );

      test(
        'cancels an active stream without interrupting a concurrent request',
        () async {
          final upstream = await _HangingUpstream.open(
            firstEvent: nativeFirstEvent(protocol),
          );
          final client = _client(upstream.port);
          final token = LiteOneApiCancelToken();
          final first = Completer<void>();
          final iterator = _createStream(
            client.withRequestOptions(cancelToken: token),
            protocol,
          );
          final running = iterator.map((event) {
            first.complete();
            return event;
          }).toList();
          final failure = expectLater(
            running,
            throwsA(_kind(LiteOneApiErrorKind.cancelled)),
          );
          await first.future;
          final second = _create(client, protocol);
          final socket = await upstream.secondRequest.future;
          token.cancel();
          await failure;
          await upstream.disconnected.future;
          final bytes = utf8.encode(jsonEncode(nativeReply(protocol)));
          socket.add(
            ascii.encode(
              'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n'
              'Content-Length: ${bytes.length}\r\n\r\n',
            ),
          );
          socket.add(bytes);
          await socket.flush();
          expect(await second, isNotNull);
        },
      );

      test('request deadline aborts HTTP before headers', () async {
        final upstream = await _HangingUpstream.open();
        final client = _client(upstream.port);
        await expectLater(
          _create(
            client.withRequestOptions(
              timeout: const Duration(milliseconds: 250),
            ),
            protocol,
          ),
          throwsA(_kind(LiteOneApiErrorKind.timeout)),
        );
        await upstream.started.future;
        await upstream.disconnected.future;
      });
    });
  }

  test(
    'cancelling a stream subscription ends the connection before headers',
    () async {
      final upstream = await _HangingUpstream.open();
      final client = _client(upstream.port);
      final subscription = client.responses
          .createStream(model: nativeModel, input: 'Hello')
          .listen(
            (_) => fail('Unexpected event'),
            onError: (Object error) => fail('$error'),
          );
      await upstream.started.future;
      await subscription.cancel();
      await upstream.disconnected.future;
    },
  );

  test(
    'requests cancelled before start and calls after close never connect',
    () async {
      final upstream = await _HangingUpstream.open();
      final client = _client(upstream.port);
      final token = LiteOneApiCancelToken()..cancel();
      await expectLater(
        _create(
          client.withRequestOptions(cancelToken: token),
          LiteOneApiProtocol.messages,
        ),
        throwsA(_kind(LiteOneApiErrorKind.cancelled)),
      );
      client.close();
      client.close();
      await expectLater(
        _create(client, LiteOneApiProtocol.responses),
        throwsA(_kind(LiteOneApiErrorKind.closed)),
      );
      expect(upstream.started.isCompleted, isFalse);
    },
  );

  test('closing a client stops active requests and their scopes', () async {
    final upstream = await _HangingUpstream.open();
    final client = _client(upstream.port);
    final view = client.withRequestOptions(
      cancelToken: LiteOneApiCancelToken(),
    );
    final failure = expectLater(
      _createStream(view, LiteOneApiProtocol.chatCompletions).toList(),
      throwsA(_kind(LiteOneApiErrorKind.closed)),
    );
    await upstream.started.future;
    client.close();
    await failure;
    await upstream.disconnected.future;
  });

  test(
    'a stream deadline releases a connection after events have started',
    () async {
      final upstream = await _HangingUpstream.open(
        firstEvent: nativeFirstEvent(LiteOneApiProtocol.messages),
      );
      final client = _client(upstream.port);
      final seen = <MessageStreamEvent>[];
      final stream = client
          .withRequestOptions(timeout: const Duration(milliseconds: 250))
          .messages
          .createStream(_message);
      await expectLater(
        stream.map((event) {
          seen.add(event);
          return event;
        }).toList(),
        throwsA(_kind(LiteOneApiErrorKind.timeout)),
      );
      expect(seen.single, isA<ContentBlockDeltaEvent>());
      await upstream.disconnected.future;
    },
  );

  test(
    'terminal SSE events release an upstream that keeps the connection open',
    () async {
      for (final protocol in LiteOneApiProtocol.values) {
        final upstream = await _HangingUpstream.open(
          firstEvent: nativeFirstEvent(protocol) + nativeEndEvent(protocol),
        );
        final client = _client(upstream.port);
        expect(await _createStream(client, protocol).toList(), isNotEmpty);
        await upstream.disconnected.future;
      }
    },
  );

  test(
    'invalid SSE ends the connection and yields a structured error',
    () async {
      final upstream = await _HangingUpstream.open(
        firstEvent: 'data: invalid-json\n\n',
      );
      await expectLater(
        _client(upstream.port).chat
            .createStream(model: nativeModel, messages: nativeChatMessages)
            .toList(),
        throwsA(_kind(LiteOneApiErrorKind.invalidResponse)),
      );
      await upstream.disconnected.future;
    },
  );

  test(
    'connection errors have a dedicated category without raw socket details',
    () async {
      final upstream = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = upstream.port;
      await upstream.close();
      await expectLater(
        _create(_client(port), LiteOneApiProtocol.responses),
        throwsA(
          _kind(LiteOneApiErrorKind.network)
              .having((e) => e.httpStatusCode, 'status', isNull),
        ),
      );
    },
  );
}

Future<Object> _create(
  LiteOneApiNativeClient client,
  LiteOneApiProtocol protocol,
) => switch (protocol) {
  LiteOneApiProtocol.chatCompletions => client.chat.create(
    model: nativeModel,
    messages: nativeChatMessages,
  ),
  LiteOneApiProtocol.responses => client.responses.create(
    model: nativeModel,
    input: 'Hello',
  ),
  LiteOneApiProtocol.messages => client.messages.create(_message),
};

Stream<Object> _createStream(
  LiteOneApiNativeClient client,
  LiteOneApiProtocol protocol,
) => switch (protocol) {
  LiteOneApiProtocol.chatCompletions => client.chat.createStream(
    model: nativeModel,
    messages: nativeChatMessages,
  ),
  LiteOneApiProtocol.responses => client.responses.createStream(
    model: nativeModel,
    input: 'Hello',
  ),
  LiteOneApiProtocol.messages => client.messages.createStream(_message),
};

LiteOneApiNativeClient _client(int port) {
  final client = LiteOneApiClient.native(
    config: LiteOneApiClientConfig(baseUrl: 'http://127.0.0.1:$port'),
    timeout: const Duration(seconds: 4),
  );
  addTearDown(client.close);
  return client;
}

TypeMatcher<LiteOneApiException> _kind(LiteOneApiErrorKind kind) =>
    isA<LiteOneApiException>().having((e) => e.kind, 'kind', kind);

class _HangingUpstream {
  final ServerSocket server;
  final started = Completer<void>();
  final disconnected = Completer<void>();
  final secondRequest = Completer<Socket>();
  var _connections = 0;

  int get port => server.port;

  _HangingUpstream(this.server, String? firstEvent) {
    server.listen((socket) {
      addTearDown(socket.destroy);
      final firstConnection = _connections++ == 0;
      void onDisconnect() {
        if (firstConnection && !disconnected.isCompleted) {
          disconnected.complete();
        }
        socket.destroy();
      }

      socket.listen(
        (_) {
          if (!firstConnection) {
            if (!secondRequest.isCompleted) secondRequest.complete(socket);
            return;
          }
          if (started.isCompleted) return;
          started.complete();
          if (firstEvent != null) {
            socket.add(
              ascii.encode(
                'HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n'
                'Content-Length: 999999\r\n\r\n',
              ),
            );
            socket.add(utf8.encode(firstEvent));
          }
        },
        onDone: onDisconnect,
        onError: (Object _) => onDisconnect(),
      );
    });
  }

  static Future<_HangingUpstream> open({String? firstEvent}) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    return _HangingUpstream(server, firstEvent);
  }
}
