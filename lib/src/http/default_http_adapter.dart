import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../core/api_exception.dart';
import 'http_adapter.dart';

/// Default adapter built on `package:http`.
///
/// The default client is reused until [close]. Cancellation uses a per-request
/// abort trigger, supported by package:http's IO and browser clients. Inject a
/// [clientFactory] for private clients closed at the end of each request, or
/// [client] to use a particular shared client (also closed by [close]).
class DefaultHttpAdapter implements HttpAdapter, StreamingHttpAdapter {
  DefaultHttpAdapter(
      {http.Client Function()? clientFactory, http.Client? client})
      : _clientFactory = clientFactory ?? (() => http.Client()),
        _sharedClient =
            client ?? (clientFactory == null ? http.Client() : null);

  final http.Client Function() _clientFactory;
  final http.Client? _sharedClient;

  @override
  Future<AdapterResponse> send(AdapterRequest request) async {
    final ownsClient = _sharedClient == null;
    final client = _sharedClient ?? _clientFactory();
    final abortTrigger = Completer<void>();
    var cancelled = false;
    // Close the owned client exactly once: the cancel listener closes it to
    // interrupt an in-flight send/read promptly, and the `finally` closes it on
    // every other exit.
    var closed = false;
    void closeOwned() {
      if (closed || !ownsClient) return;
      closed = true;
      client.close();
    }

    final removeListener = request.cancelToken?.addListener((err) {
      cancelled = true;
      if (!abortTrigger.isCompleted) abortTrigger.complete();
      closeOwned();
    });

    try {
      final streamed = await _sendHeaders(client, request, abortTrigger);
      if (cancelled) {
        await streamed.stream.listen(null, onError: (Object _) {}).cancel();
        throw request.cancelToken?.error ?? const CancelError();
      }

      final total = streamed.contentLength;
      var received = 0;
      final builder = BytesBuilder(copy: false);
      // `.timeout` on client.send only covers the headers; a body that stalls
      // mid-dribble would otherwise hang forever. Re-arm the same timeout per
      // chunk so a stalled body surfaces as a TimeoutError too (the await-for
      // cancels the subscription, and `finally` closes the owned client).
      final body = streamed.stream.timeout(request.timeout);
      await for (final chunk in body) {
        if (cancelled) {
          throw request.cancelToken?.error ?? const CancelError();
        }
        final nextReceived = received + chunk.length;
        final maxResponseBodyBytes = request.maxResponseBodyBytes;
        if (maxResponseBodyBytes != null &&
            nextReceived > maxResponseBodyBytes) {
          // The `finally` block closes the owned client; don't close it here
          // and double-close while the stream is still being torn down.
          throw _payloadTooLarge(
            direction: 'response',
            limitBytes: maxResponseBodyBytes,
            actualBytes: nextReceived,
          );
        }
        received = nextReceived;
        builder.add(chunk);
        request.onReceiveProgress?.call(received, total);
      }
      request.cancelToken?.throwIfCancelled();
      final bytes = builder.takeBytes();

      return AdapterResponse(
        statusCode: streamed.statusCode,
        headers: streamed.headers,
        bodyBytes: bytes,
        reasonPhrase: streamed.reasonPhrase,
      );
    } catch (e, st) {
      Error.throwWithStackTrace(_asApiException(e, st, request), st);
    } finally {
      removeListener?.call();
      closeOwned();
    }
  }

  @override
  Future<AdapterResponse> sendStreaming(AdapterRequest request) async {
    final ownsClient = _sharedClient == null;
    final client = _sharedClient ?? _clientFactory();
    final abortTrigger = Completer<void>();
    var cancelled = false;
    // cleanup() can be reached from several paths (cancel listener, the
    // controller.done callback, and the synchronous catch blocks). Guard it so
    // the owned client is closed exactly once and the listener is removed once.
    var cleanedUp = false;
    void Function()? removeListener;
    void cleanup() {
      if (cleanedUp) return;
      cleanedUp = true;
      removeListener?.call();
      if (ownsClient) client.close();
    }

    // Bound once the controller exists; lets a cancel that arrives while the
    // upstream subscription is paused (consumer not pulling yet) still abort
    // deterministically instead of leaking the client until consumption.
    void Function(Object error)? abortRef;

    removeListener = request.cancelToken?.addListener((err) {
      cancelled = true;
      if (!abortTrigger.isCompleted) abortTrigger.complete();
      abortRef?.call(err);
      cleanup();
    });

    try {
      final streamed = await _sendHeaders(client, request, abortTrigger);
      if (cancelled) {
        await streamed.stream.listen(null, onError: (Object _) {}).cancel();
        throw request.cancelToken?.error ?? const CancelError();
      }

      final total = streamed.contentLength;
      final maxResponseBodyBytes = request.maxResponseBodyBytes;
      var received = 0;

      // Forward bytes through a controller so cancellation, the response-size
      // guard, and per-chunk progress all apply incrementally — without ever
      // buffering the whole body. The owned client is closed only once the
      // stream is fully consumed (or errors), not before.
      final controller = StreamController<List<int>>();
      late StreamSubscription<List<int>> sub;

      // Abort the upstream subscription, surface [error] to the consumer, and
      // close the controller so its `done` future fires and cleanup() runs.
      // Closing is essential: addError alone never completes controller.done,
      // which would leak the owned client and the cancel listener.
      void abort(Object error) {
        // Preserve the original error even if the transport fails to close.
        sub.cancel().ignore();
        if (!controller.isClosed) {
          controller
            ..addError(error)
            ..close();
        }
      }

      // Stream.timeout suspends its timer while the consumer applies backpressure.
      sub = streamed.stream.timeout(request.timeout, onTimeout: (sink) {
        sink.addError(TimeoutError(
          'Response body idle for ${request.timeout.inMilliseconds}ms',
        ));
      }).listen(
        (chunk) {
          if (cancelled) {
            abort(request.cancelToken?.error ?? const CancelError());
            return;
          }
          final next = received + chunk.length;
          if (maxResponseBodyBytes != null && next > maxResponseBodyBytes) {
            abort(
              _payloadTooLarge(
                direction: 'response',
                limitBytes: maxResponseBodyBytes,
                actualBytes: next,
              ),
            );
            return;
          }
          received = next;
          controller.add(chunk);
          try {
            request.onReceiveProgress?.call(received, total);
          } catch (e, st) {
            abort(_asApiException(e, st, request));
          }
        },
        onError: (Object e, StackTrace st) {
          if (!controller.isClosed) {
            controller
              ..addError(e, st)
              ..close();
          }
        },
        onDone: () {
          if (!controller.isClosed) controller.close();
        },
        cancelOnError: true,
      );
      // Propagate back-pressure: pause the upstream HTTP subscription whenever
      // the consumer pauses (or hasn't subscribed yet), so we don't buffer the
      // whole body in `controller` and defeat the point of streaming. Start
      // paused — the listen() above began pulling immediately.
      sub.pause();
      abortRef = abort;
      controller
        ..onListen = sub.resume
        ..onPause = sub.pause
        ..onResume = sub.resume
        // If the consumer cancels its subscription, stop pulling from upstream.
        // controller.done completes on cancel too, so cleanup() still runs.
        ..onCancel = () => sub.cancel();
      unawaited(controller.done.then((_) => cleanup()));

      return AdapterResponse(
        statusCode: streamed.statusCode,
        headers: streamed.headers,
        bodyBytes: Uint8List(0),
        reasonPhrase: streamed.reasonPhrase,
        bodyStream: controller.stream,
      );
    } catch (e, st) {
      cleanup();
      Error.throwWithStackTrace(_asApiException(e, st, request), st);
    }
  }

  /// Sends [request] and waits for the response headers; the body is still
  /// unread.
  Future<http.StreamedResponse> _sendHeaders(
    http.Client client,
    AdapterRequest request,
    Completer<void> abortTrigger,
  ) async {
    request.cancelToken?.throwIfCancelled();
    final httpRequest = _buildHttpRequest(request)
      ..followRedirects = request.followRedirects
      ..abortTrigger = abortTrigger.future
      ..progress = request.onSendProgress;
    _checkRequestSize(httpRequest, request.maxRequestBodyBytes);
    // A client can ignore abortTrigger or return a response after cancellation.
    // Release any late body without closing the shared connection pool.
    final pending = client.send(httpRequest).then((response) async {
      if (abortTrigger.isCompleted) {
        await response.stream.listen(null, onError: (Object _) {}).cancel();
        throw request.cancelToken?.error ?? TimeoutException('Late response');
      }
      return response;
    });
    final headers = request.cancelToken == null
        ? pending
        : Future.any([
            pending,
            abortTrigger.future.then<http.StreamedResponse>(
              (_) => throw request.cancelToken?.error ?? const CancelError(),
            ),
          ]);
    return headers.timeout(request.timeout, onTimeout: () {
      if (!abortTrigger.isCompleted) abortTrigger.complete();
      throw TimeoutException('Response headers timed out', request.timeout);
    });
  }

  ApiException _asApiException(
      Object e, StackTrace st, AdapterRequest request) {
    if (e is ApiException) return e;
    if (e is TimeoutException) {
      return TimeoutError(
        'Request timed out after ${request.timeout.inMilliseconds}ms',
        cause: e,
        stackTrace: st,
      );
    }
    final cancelError = request.cancelToken?.error;
    if (cancelError != null) return cancelError;
    // ponytail: connect-phase failures (DNS, refused) are not told apart from
    // mid-flight ones — package:http fuses connect, write and response.
    // `sent: false` is the extension point if that ever becomes detectable.
    return NetworkError(e.toString(), cause: e, stackTrace: st);
  }

  _Upload _buildHttpRequest(AdapterRequest request) {
    if (request.isMultipart) {
      final mp = _MultipartUpload(request.method, request.url);
      mp.headers.addAll(_strippedHeaders(request.headers));
      final fd = request.formData;
      if (fd != null) {
        mp.fields.addAll(fd.fields);
        mp.files.addAll(fd.files);
      }
      return mp;
    }
    final r = _BufferedUpload(request.method, request.url);
    r.headers.addAll(request.headers);
    final body = request.body;
    if (body is String) {
      r.body = body;
    } else if (body is List<int>) {
      r.bodyBytes = body;
    } else if (body != null) {
      r.body = body.toString();
    }
    return r;
  }

  Map<String, String> _strippedHeaders(Map<String, String> headers) {
    final out = Map<String, String>.from(headers);
    out.removeWhere((k, _) => k.toLowerCase() == 'content-type');
    return out;
  }

  void _checkRequestSize(http.BaseRequest request, int? maxBytes) {
    if (maxBytes == null) return;
    final total = request.contentLength;
    if (total == null || total <= maxBytes) return;
    throw _payloadTooLarge(
      direction: 'request',
      limitBytes: maxBytes,
      actualBytes: total,
    );
  }

  PayloadTooLargeError _payloadTooLarge({
    required String direction,
    required int limitBytes,
    required int actualBytes,
  }) =>
      PayloadTooLargeError(
        '$direction body exceeded configured limit of $limitBytes bytes',
        limitBytes: limitBytes,
        actualBytes: actualBytes,
        direction: direction,
      );

  @override
  void close() {
    _sharedClient?.close();
  }
}

// Observe the stream the transport actually consumes. Calling super.finalize()
// here keeps multipart boundary generation and Content-Type handling intact.
mixin _Upload on http.BaseRequest implements http.Abortable {
  @override
  late final Future<void> abortTrigger;
  void Function(int, int?)? progress;

  @override
  http.ByteStream finalize() {
    final stream = super.finalize();
    final callback = progress;
    if (callback == null) return stream;
    final total = contentLength;
    var sent = 0;
    callback(0, total);
    return http.ByteStream(stream.map((chunk) {
      if (chunk.isNotEmpty) {
        sent += chunk.length;
        callback(sent, total);
      }
      return chunk;
    }));
  }
}

class _BufferedUpload extends http.Request with _Upload {
  _BufferedUpload(super.method, super.url);
}

class _MultipartUpload extends http.MultipartRequest with _Upload {
  _MultipartUpload(super.method, super.url);
}
