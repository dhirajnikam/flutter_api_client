import '../../core/api_exception.dart';
import '../../core/error_classification.dart';
import '../interceptor.dart';
import '../internal_headers.dart';
import 'offline_queue.dart';
import 'outbox.dart';

/// Detects network errors on mutating requests and stores them for replay.
///
/// Goes in the `ApiClientConfig.offlineQueue` slot, which runs it outside the
/// circuit breaker and retry: it sees only a call's final error, so a write is
/// queued at most once per call and never after a retry delivered it.
///
/// It is the only code that builds a [QueuedRequest], from the resolved
/// request: the pinned base URL, the merged default and extra headers, and
/// the configured credential header left out. `OfflineMutations` and
/// `OfflineSyncManager` reach its [store] through `ApiClient.offlineQueue`.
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
  /// `OfflineMutations.mutate` checks its own methods and is not filtered by
  /// this.
  final Set<String> methods;

  /// Optional connectivity probe. When it reports online, errors are not
  /// queued (they are genuine failures, not offline conditions). When `null`,
  /// the request is always treated as offline on a network/timeout error.
  /// Not consulted for an `OfflineMutations.mutate` write, which is queued on
  /// any transient error.
  final Future<bool> Function()? isOnline;

  /// Called after a request has been queued (including an
  /// `OfflineMutations.mutate` write), with the stored record. Use it to
  /// surface "saved offline, will sync" UI or to call
  /// `OfflineSyncManager.syncNow` when connectivity returns. Exceptions
  /// it throws are swallowed so a listener bug cannot mask the original
  /// network error.
  final void Function(QueuedRequest request)? onQueued;

  /// Optional per-request replay priority (a `mutate` write uses its own
  /// `priority` instead). Returns the [QueuedRequest.priority]
  /// to store for [req]; higher replays first. Defaults to `0` for every
  /// request when `null`. Use it to prioritise, say, DELETEs over POSTs, or
  /// requests to a critical endpoint.
  final int Function(InterceptedRequest req)? priorityOf;

  /// Optional per-request delivery guarantee (a `mutate` write uses its own
  /// `replaySafety` instead). Returns the
  /// [QueuedRequest.replaySafety] to store for [req]. Defaults to
  /// [ReplaySafety.atLeastOnce] for every request when `null`. Return
  /// [ReplaySafety.atMostOnce] for non-idempotent endpoints — a plain create
  /// POST — where an interrupted replay pass duplicating the write is worse
  /// than dropping it.
  final ReplaySafety Function(InterceptedRequest req)? replaySafetyOf;

  @override
  Future<InterceptorResult> onError(
    InterceptedRequest req,
    ApiException error,
  ) async {
    // A `mutate` write is queued on any transient error: its own gate
    // replaces [methods] and [isOnline].
    final tag = mutateTagOf(req);
    if (tag == null && !methods.contains(req.method.toUpperCase())) {
      return RejectResult(error);
    }
    if (!error.isTransient) return RejectResult(error);
    // A replay re-enqueues its own failures, never here.
    if (isOwnedByOutbox(req)) return RejectResult(error);
    // Never queueable (see captureWrite): skip the probe and callbacks.
    if (req.isMultipart) return RejectResult(error);
    if (tag == null && isOnline != null && await isOnline!()) {
      return RejectResult(error);
    }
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
      priority: tag?.priority ?? priorityOf?.call(req) ?? 0,
      replaySafety:
          tag?.replaySafety ??
          replaySafetyOf?.call(req) ??
          ReplaySafety.atLeastOnce,
    );
    if (queued == null) return RejectResult(error);
    final rollback = tag?.rollback;
    if (rollback != null) rollbacksOf(this)[queued.id] = rollback;
    // Never let a queueing failure mask the network error the caller needs to
    // see: if the store throws (e.g. a persistent store cannot JSON-encode
    // the body, or the disk write fails), the request is simply not queued
    // and the original error still propagates.
    try {
      await store.enqueue(queued);
    } catch (_) {
      rollbacksOf(this).remove(queued.id);
      return RejectResult(error);
    }
    tag?.queuedId = queued.id;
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
