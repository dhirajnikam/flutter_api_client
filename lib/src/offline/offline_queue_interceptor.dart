import '../core/api_exception.dart';
import '../core/error_classification.dart';
import '../interceptors/terminal_error_interceptor.dart';
import '../interceptors/interceptor.dart';
import '../interceptors/internal_headers.dart';
import 'offline_queue.dart';
import 'outbox.dart';

/// Detects network errors on mutating requests and stores them for replay.
class OfflineQueueInterceptor extends Interceptor
    implements TerminalErrorInterceptor {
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

  /// Unkeyed POST/PATCH default to [ReplaySafety.atMostOnce]. Such writes
  /// are queued only after a failure proven to have happened before send.
  /// Opt into [ReplaySafety.atLeastOnce] only for idempotent endpoints.
  final ReplaySafety Function(InterceptedRequest req)? replaySafetyOf;

  @override
  Future<InterceptorResult> onError(
    InterceptedRequest req,
    ApiException error,
  ) async {
    if (!methods.contains(req.method.toUpperCase())) return RejectResult(error);
    if (!error.isTransient || isOwnedByOutbox(req)) return RejectResult(error);
    final sessionId = req.extra[sessionIdKey] as String?;
    if ((sessionId != null && sessionId.trim().isEmpty) ||
        (sessionId == null &&
            (req.extra[hasAuthenticationKey] == true ||
                req.headers.keys
                    .any((name) => isCredentialHeader(req, name))))) {
      return RejectResult(error);
    }
    // Never queueable (see captureWrite): skip the probe and callbacks.
    if (req.isMultipart) return RejectResult(error);
    final online = isOnline == null ? false : await isOnline!();
    if (online) return RejectResult(error);
    final safety =
        replaySafetyOf?.call(req) ?? defaultSafety(req.method, req.headers);
    if (safety == ReplaySafety.atMostOnce && !error.neverSent) {
      return RejectResult(error);
    }
    final queued = captureWrite(
      sessionId: sessionId,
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
      replaySafety: safety,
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
