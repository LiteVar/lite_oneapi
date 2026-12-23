import 'dart:async';
import 'dart:io';

import 'package:dart_openai_sdk/dart_openai_sdk.dart'
    show RequestFailedException;
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../../adapters/exception.dart';
import 'cancel_token.dart';
import 'diagnostics.dart';
import 'exception.dart';

class NativeRequestOperation {
  final NativeDiagnostics diagnostics;
  final void Function(NativeRequestOperation) _onFinish;
  final _aborted = Completer<void>();
  late final IOClient _client;
  Timer? _timer;
  void Function()? _unlisten;
  LiteOneApiException? _abortReason;
  var _finished = false;
  int? statusCode;

  NativeRequestOperation(this.diagnostics, this._onFinish) {
    _client = IOClient(HttpClient()..findProxy = (_) => 'DIRECT');
  }

  void start(LiteOneApiCancelToken? token, Duration? timeout) {
    _unlisten = token?.listen(
      () => abort(LiteOneApiErrorKind.cancelled, 'The request was cancelled.'),
    );
    if (timeout != null && !_finished) {
      _timer = Timer(
        timeout,
        () => abort(LiteOneApiErrorKind.timeout, 'The request timed out.'),
      );
    }
  }

  void abort(LiteOneApiErrorKind kind, String message) {
    if (_finished) return;
    _abortReason = failure(kind, message);
    _aborted.complete();
    finish();
  }

  void checkCancellation() {
    if (_abortReason case final error?) throw error;
  }

  Future<T> untilAbort<T>(Future<T> future) =>
      Future.any([future, _aborted.future.then<T>((_) => throw _abortReason!)]);

  Future<http.StreamedResponse> send(
    String method,
    Uri uri,
    Map<String, String> headers,
    List<int> bytes,
  ) {
    checkCancellation();
    final request =
        http.AbortableRequest(method, uri, abortTrigger: _aborted.future)
          ..followRedirects = false
          ..headers.addAll(headers)
          ..bodyBytes = bytes;
    return untilAbort(_client.send(request));
  }

  LiteOneApiException failure(LiteOneApiErrorKind kind, String message) =>
      LiteOneApiException(kind, message, httpStatusCode: statusCode);

  LiteOneApiException translate(Object error) {
    if (_abortReason case final failure?) return failure;
    if (error is LiteOneApiException) return error;
    if (error is RequestFailedException) {
      return failure(
        statusErrorKind(statusCode ?? error.statusCode),
        diagnostics.message(error.message),
      );
    }
    if (error is UnsupportedRequestException) {
      return failure(
        LiteOneApiErrorKind.invalidRequest,
        diagnostics.message(error.message),
      );
    }
    if (error is http.ClientException || error is IOException) {
      return failure(
        LiteOneApiErrorKind.network,
        'The connection to the upstream failed.',
      );
    }
    if (statusCode == null) {
      return failure(
        LiteOneApiErrorKind.invalidRequest,
        'Unable to build the generation request.',
      );
    }
    return failure(
      LiteOneApiErrorKind.invalidResponse,
      'The upstream returned an invalid response.',
    );
  }

  void finish() {
    if (_finished) return;
    _finished = true;
    _timer?.cancel();
    _unlisten?.call();
    _client.close();
    _onFinish(this);
  }
}

LiteOneApiErrorKind statusErrorKind(int status) => switch (status) {
  401 || 403 => LiteOneApiErrorKind.authentication,
  429 => LiteOneApiErrorKind.rateLimited,
  >= 400 && < 500 => LiteOneApiErrorKind.invalidRequest,
  _ => LiteOneApiErrorKind.upstream,
};
