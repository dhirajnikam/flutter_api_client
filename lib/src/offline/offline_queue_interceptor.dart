import '../core/api_exception.dart';
import '../core/error_classification.dart';
import '../http/http_adapter.dart';
import '../interceptors/interceptor.dart';
import '../interceptors/internal_headers.dart';
import 'offline_queue.dart';
import 'outbox.dart';

final Object _queuedIdKey = Object();

/// Detects network errors on mutating requests and stores them for replay.
class OfflineQueueInterceptor extends Interceptor {
  OfflineQueueInterceptor({
    required this.store,
    this.methods = offlineWriteMethods,
    this.isOnline,
    this.onQueued,
    this.priorityOf,
    this.replaySafetyOf,
  });

  final OfflineQueueStore store;

  /// Mutating methods eligible for queuing (compared case-insensitively).
  final Set<String> methods;

  /// Optional connectivity probe. When it reports online, errors are not
  /// queued (they are genuine failures, not offline conditions). When `null`,
  /// the request is always treated as offline on a network/timeout error.
  final Future<bool> Function()? isOnline;

  /// Called after a request has been queued, with the stored record. Use it
  /// to surface "saved offline, will sync" UI or to schedule an
  /// `OfflineQueueReplayer.replay` pass when connectivity returns. Exceptions
  /// it throws are swallowed so a listener bug cannot mask the original
  /// network error.
  final void Function(QueuedRequest request)? onQueued;

  /// Optional per-request replay priority. Returns the [QueuedRequest.priority]
  /// to store for [req]; higher replays first. Defaults to `0` for every
  /// request when `null`. Use it to prioritise, say, DELETEs over POSTs, or
  /// requests to a critical endpoint.
  final int Function(InterceptedRequest req)? priorityOf;

  /// Optional per-request delivery guarantee. Returns the
  /// [QueuedRequest.replaySafety] to store for [req]. Defaults to
  /// [ReplaySafety.atLeastOnce] for every request when `null`. Return
  /// [ReplaySafety.atMostOnce] for non-idempotent endpoints — a plain create
  /// POST — where an interrupted replay pass duplicating the write is worse
  /// than dropping it.
  final ReplaySafety Function(InterceptedRequest req)? replaySafetyOf;

  /// When an earlier attempt of this request was queued and a later attempt
  /// (an outer RetryInterceptor's) got a response, the server has the write:
  /// drop the queued copy so a replay does not send it again.
  ///
  // ponytail: best effort only. A drain-only store may not support remove,
  // a sync pass that already took the record during the retry backoff still
  // sends it, and a cancel during the backoff never reaches this interceptor. Put OfflineQueueInterceptor outside RetryInterceptor
  // to avoid both.
  @override
  Future<InterceptorResult> onResponse(
    InterceptedRequest req,
    AdapterResponse res,
  ) async {
    await _dropQueuedCopy(req);
    return ResolveResult(res);
  }

  Future<void> _dropQueuedCopy(InterceptedRequest req) async {
    final id = req.extra[_queuedIdKey];
    if (id is! String) return;
    req.extra[_queuedIdKey] = null;
    try {
      await store.remove(id);
    } catch (_) {
      // The caller's response or error still goes through.
    }
  }

  @override
  Future<InterceptorResult> onError(
    InterceptedRequest req,
    ApiException error,
  ) async {
    if (!methods.contains(req.method.toUpperCase())) return RejectResult(error);
    if (!error.isTransient) {
      // A later attempt ended for good (e.g. cancelled): the queued copy of an
      // earlier attempt must not be replayed behind the caller's back.
      await _dropQueuedCopy(req);
      return RejectResult(error);
    }
    // A replay or a mutate() send is queued by its caller, never here.
    if (isOwnedByOutbox(req)) return RejectResult(error);
    // An earlier attempt of this request (a retry by an outer
    // RetryInterceptor) is already queued: keep that one record.
    if (req.extra[_queuedIdKey] != null) return RejectResult(error);
    // Never queueable (see captureWrite): skip the probe and callbacks.
    if (req.isMultipart) return RejectResult(error);
    final online = isOnline == null ? false : await isOnline!();
    if (online) return RejectResult(error);
    final queued = captureWrite(
      method: req.method,
      endpoint: req.endpoint,
      headers: req.headers,
      isCredential: (name) => isCredentialHeader(req, name),
      includeToken: req.options.includeToken,
      body: req.data,
      isMultipart: req.isMultipart,
      queryParameters: req.options.queryParameters,
      baseUrlOverride: req.options.baseUrlOverride,
      priority: priorityOf?.call(req) ?? 0,
      replaySafety: replaySafetyOf?.call(req) ?? ReplaySafety.atLeastOnce,
    );
    if (queued == null) return RejectResult(error);
    // Never let a queueing failure mask the network error the caller needs to
    // see: if the store throws (e.g. a persistent store cannot JSON-encode
    // the body, or the disk write fails), the request is simply not queued
    // and the original error still propagates.
    try {
      await store.enqueue(queued);
    } catch (_) {
      return RejectResult(error);
    }
    // Retries copy extra, so a later attempt sees this and the record can be
    // dropped if that attempt reaches the server (see onResponse).
    req.extra[_queuedIdKey] = queued.id;
    if (onQueued != null) {
      try {
        onQueued!(queued);
      } catch (_) {
        // Listener errors must not replace the original network error.
      }
    }
    return RejectResult(error);
  }
}
