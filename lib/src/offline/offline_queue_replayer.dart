import 'dart:async';

import '../client/api_client.dart';
import '../core/api_exception.dart';
import '../core/error_classification.dart';
import '../core/api_result.dart';
import '../core/request_options.dart';
import '../interceptors/internal_headers.dart';
import '../interceptors/seeded_extra.dart';
import '../interceptors/retry/retry_policy.dart';
import 'offline_queue.dart';
import 'outbox.dart';

/// What happened to a single request during a replay pass.
enum ReplayOutcome {
  /// Replayed successfully and dropped from the queue.
  succeeded,

  /// Failed transiently and put back for a later pass. A failure that never
  /// sent the request (`NetworkError.sent == false`) does not count against
  /// `maxAttempts`.
  reEnqueued,

  /// Dropped without success — the server rejected it (non-transient), it
  /// exhausted `maxAttempts`, or it is an `atMostOnce` request whose transient
  /// failure was ambiguous (it may have reached the server, so it is not
  /// resent). This is the terminal failure an optimistic layer should roll back
  /// on.
  deadLettered,
}

/// Outcome of an [OfflineQueueReplayer.replay] pass.
class OfflineReplayReport {
  const OfflineReplayReport({
    this.succeeded = 0,
    this.reEnqueued = 0,
    this.deadLettered = 0,
  });

  /// Requests that replayed successfully and were dropped from the queue.
  final int succeeded;

  /// Network/timeout failures and temporary 429/503 responses put back.
  /// Requests rejected before being sent (e.g. by an open circuit) are counted
  /// here too, without using up an attempt.
  final int reEnqueued;

  /// Requests dropped without success: a non-transient failure (the server was
  /// reached and rejected them), requests that exhausted `maxAttempts`, or
  /// `atMostOnce` requests whose transient failure was ambiguous.
  final int deadLettered;

  /// Total requests processed in the pass.
  int get total => succeeded + reEnqueued + deadLettered;

  @override
  String toString() =>
      'OfflineReplayReport(succeeded: $succeeded, reEnqueued: $reEnqueued, '
      'deadLettered: $deadLettered)';
}

/// Re-issues the pending mutations in an [OfflineQueueStore] through a live
/// [ApiClient].
///
/// Without this, [OfflineQueueInterceptor] enqueues failed writes that are
/// never sent. The replayer is the engine that actually delivers them — call
/// [replay] when connectivity returns (e.g. from a `connectivity_plus`
/// listener; this package does not bundle one to stay dependency-light).
///
/// Safety properties:
/// - Requests replay in priority-then-`createdAt` order (the stores sort on
///   read); pass [compare] to override the order entirely.
/// - Each request goes through `client`, so a fresh auth token is attached —
///   queued requests intentionally persist no `Authorization` header.
/// - Persisted query parameters and base-URL overrides are restored, so the
///   replay targets the same URL the original request did.
/// - A request that fails transiently is re-enqueued with an incremented
///   attempt count; once it reaches [maxAttempts] it is dead-lettered instead
///   of looping forever (poison-message protection). A failure that provably
///   never sent the request (`NetworkError.sent == false`, e.g. an open circuit)
///   is re-enqueued without consuming an attempt, in either mode. Set
///   [neverSentMaxAge] to dead-letter such a request once it has been queued
///   that long, so a host that stays down cannot hold it forever.
/// - HTTP 429 and 503 responses consume attempts. Other HTTP failures
///   are terminal. Recoverable stores retain terminal writes in deadLetters.
/// - Overlapping [replay] calls share one pass: a second call while a pass is
///   in flight returns the same future instead of double-sending the queue.
/// - When the store is a [PeekableOfflineQueueStore] (both built-in stores
///   are), requests stay persisted until each one is individually settled, so
///   a crash mid-replay cannot lose the not-yet-sent tail. Replay is
///   at-least-once by default: a crash after a send but before the matching
///   remove means that one request is resent on the next pass. A request
///   marked [ReplaySafety.atMostOnce] leaves the pending set *before* send.
///   Recoverable stores archive it for manual reconciliation until success.
///   Stores that only implement [OfflineQueueStore] use the
///   destructive-drain path (at-most-once for every request).
class OfflineQueueReplayer {
  OfflineQueueReplayer({
    required this.store,
    required this.client,
    this.maxAttempts = 3,
    this.onDeadLetter,
    this.compare,
    this.onOutcome,
    this.neverSentMaxAge,
    this.haltOnFailure = false,
  }) : assert(
          neverSentMaxAge == null || neverSentMaxAge >= Duration.zero,
          'neverSentMaxAge must not be negative',
        );

  final OfflineQueueStore store;

  /// Live client each queued request is re-issued through.
  final ApiClient client;

  /// Maximum total replay attempts before a request is dead-lettered.
  final int maxAttempts;

  /// How long (since [QueuedRequest.createdAt]) a request that keeps failing
  /// without being sent (`NetworkError.sent == false`) stays queued before it
  /// is dead-lettered. Such failures do not consume [maxAttempts], so without
  /// this a write to a host whose circuit keeps reopening is kept forever.
  /// `null` (the default) keeps it until a request gets through;
  /// [Duration.zero] dead-letters it on its first never-sent failure.
  final Duration? neverSentMaxAge;

  /// Called when a request is dropped without success, with the request and
  /// the error from its final attempt (`null` when the failure produced no
  /// [ApiException], e.g. re-persisting the request threw). Use it to tell
  /// the user a queued write was abandoned, or to forward it to your own
  /// dead-letter storage. Exceptions it throws are swallowed so a listener
  /// bug cannot abort the rest of the pass.
  final void Function(QueuedRequest request, ApiException? error)? onDeadLetter;

  /// Optional replay-order override. When `null`, the store's own read order is
  /// used (priority-desc, then oldest first — see `compareQueuedRequests`). When
  /// set, the pending batch is re-sorted with this comparator before replay, so
  /// callers can order by endpoint, method, custom header, or anything else.
  final Comparator<QueuedRequest>? compare;

  /// Optional per-request callback fired after each request's terminal outcome
  /// in a pass; awaited before moving to the next request. An optimistic layer
  /// uses it to commit or roll back local state ([OfflineMutations] wires this
  /// automatically). A throw aborts the remaining requests in the pass.
  final FutureOr<void> Function(QueuedRequest request, ReplayOutcome outcome)?
      onOutcome;

  /// When `true`, a pass stops at the first request that is put back for a
  /// later pass, so nothing ordered after it is sent ahead of it — use it when
  /// later writes depend on earlier ones (create the order, then its items).
  /// The requests after it stay queued untouched and are not counted in the
  /// report (a store without `peekAll` has them put back; one that cannot be
  /// put back is dead-lettered). A dead-lettered request does not stop the pass. Defaults to
  /// `false`: every request is tried each pass.
  final bool haltOnFailure;

  // Store-scoped within an isolate, including multiple Hive wrappers.
  // A different replayer never inherits another client's outcomes.
  static final _busy = Expando<bool>();
  Future<OfflineReplayReport>? _inFlight;

  /// Replays every pending request once, returning a report of how each one
  /// fared. Concurrent calls while a pass is running await that same pass.
  Future<OfflineReplayReport> replay() {
    final running = _inFlight;
    if (running != null) return running;
    final key = _recoverable?.replayLock ?? store;
    if (_busy[key] == true) return Future.value(const OfflineReplayReport());
    _busy[key] = true;
    final pass = _replayPass().whenComplete(() {
      _busy[key] = null;
      _inFlight = null;
    });
    _inFlight = pass;
    return pass;
  }

  RecoverableOfflineQueueStore? get _recoverable {
    final queue = store;
    return queue is RecoverableOfflineQueueStore ? queue : null;
  }

  late final _outbox = OutboxStore(store);

  /// Number of queued requests the next [replay] pass would try. Unlike
  /// `store.length`, a record a peekable store cannot read back is not
  /// counted, since no pass can send it.
  Future<int> get pendingCount async {
    if (store is! PeekableOfflineQueueStore) return _outbox.pendingCount;
    return (await _outbox.take()).where(_eligible).length;
  }

  bool _eligible(QueuedRequest request) =>
      !request.requiresReconciliation &&
      request.sessionId == client.sessionId &&
      (request.sessionId != null
          ? request.sessionId!.trim().isNotEmpty
          : !client.hasAuthentication);

  Future<OfflineReplayReport> _replayPass() async {
    final recovery = _recoverable;
    final pending = await _outbox.take();
    if (compare != null) pending.sort(compare!);
    var succeeded = 0;
    var reEnqueued = 0;
    var deadLettered = 0;

    for (var i = 0; i < pending.length; i++) {
      final request = pending[i];
      // Never attach the current user's token to an unbound legacy write.
      if (!_eligible(request)) {
        await _outbox.putBack(request);
        continue;
      }
      final atMostOnce = request.replaySafety == ReplaySafety.atMostOnce;
      var stored = true;
      Future<void> remove() async {
        if (!stored) return;
        await _outbox.remove(request.id);
        stored = false;
      }

      Future<void> deadLetter(ApiException? error) async {
        deadLettered++;
        if (recovery == null) {
          await remove();
        } else if (!atMostOnce) {
          await recovery.archive(request);
        }
        _notifyDeadLetter(request, error);
        await onOutcome?.call(request, ReplayOutcome.deadLettered);
      }

      // Reserve before transport. Interrupted sends remain available for
      // manual reconciliation but are never automatically sent again.
      if (atMostOnce) {
        try {
          if (recovery == null) {
            await remove();
          } else {
            await recovery.archive(request);
          }
        } catch (_) {
          // Could not remove it up front, so the at-most-once guarantee cannot
          // be honoured for this request. Skipping is the only safe choice:
          // sending now risks the duplicate this mode exists to prevent.
          if (haltOnFailure) break;
          continue;
        }
      }
      if (atMostOnce && !_eligible(request)) {
        // Account changed while reserving. No transport was attempted.
        await store.enqueue(request);
        continue;
      }
      bool isSuccess;
      bool transient;
      ApiException? error;
      try {
        final result = await _send(request);
        isSuccess = result.isSuccess;
        error = result.error;
        transient = (error?.isTransient ?? false) ||
            (error is HttpError &&
                (error.statusCode == 429 || error.statusCode == 503));
      } catch (e) {
        // _send threw outside the ApiResult contract (e.g. an interceptor or
        // the client itself raised). Treat it as transient and keep the
        // request queued so a single unexpected failure cannot silently drop
        // it.
        isSuccess = false;
        transient = true;
        error = e is ApiException ? e : null;
      }

      if (isSuccess) {
        succeeded++;
        await remove();
        await onOutcome?.call(request, ReplayOutcome.succeeded);
        continue;
      }
      if (!transient) {
        await deadLetter(error);
        continue;
      }
      // A failure that definitely never left the device (e.g. an open circuit
      // breaker) is safe to retry in either mode and says nothing about the
      // request itself, so it does not consume an attempt.
      final neverSent = error?.neverSent ?? false;
      final next = neverSent ? request : request.withAttempt();
      final maxAge = neverSentMaxAge;
      final expired = neverSent &&
          maxAge != null &&
          DateTime.now().difference(request.createdAt) >= maxAge;
      // Any other transient failure is ambiguous: the request may have reached
      // the server before the connection dropped. Retrying an atMostOnce
      // request would risk the duplicate the mode exists to prevent, so it is
      // dead-lettered instead — the caller is told the write was abandoned
      // rather than it being silently resent or silently lost.
      if ((atMostOnce && !neverSent) ||
          next.attempts >= maxAttempts ||
          expired) {
        await deadLetter(error);
        continue;
      }
      if (recovery != null && !atMostOnce) {
        // Atomic replacement. Surface a failed write and leave the old
        // record intact, including its original attempt count.
        await recovery.enqueue(next);
      } else {
        try {
          if (recovery == null) await remove();
          await store.enqueue(next);
        } catch (_) {
          await deadLetter(null);
          continue;
        }
      }
      reEnqueued++;
      await onOutcome?.call(request, ReplayOutcome.reEnqueued);
      if (haltOnFailure) {
        // A drain-only store already handed the tail over; put it back.
        for (final rest in pending.skip(i + 1)) {
          try {
            await _outbox.putBack(rest);
          } catch (_) {
            // Could not be put back, so it is lost: report it like any
            // other dropped write and keep restoring the others.
            deadLettered++;
            _notifyDeadLetter(rest, null);
            await onOutcome?.call(rest, ReplayOutcome.deadLettered);
          }
        }
        break;
      }
    }

    return OfflineReplayReport(
      succeeded: succeeded,
      reEnqueued: reEnqueued,
      deadLettered: deadLettered,
    );
  }

  void _notifyDeadLetter(QueuedRequest request, ApiException? error) {
    final cb = onDeadLetter;
    if (cb == null) return;
    try {
      cb(request, error);
    } catch (_) {
      // Listener errors must not abort the replay pass.
    }
  }

  // Owned by the outbox: this replayer re-enqueues a failure itself, so an
  // OfflineQueueInterceptor on [client] must not queue it again.
  Future<ApiResult<dynamic>> _send(QueuedRequest r) {
    final options = ownedByOutbox(
      RequestOptions(
        headers: r.headers,
        queryParameters: r.queryParameters,
        baseUrlOverride: r.baseUrlOverride,
        includeToken: r.includeToken,
        retryPolicy: r.replaySafety == ReplaySafety.atMostOnce
            ? RetryPolicy(maxAttempts: 1)
            : null,
      ),
    );
    seededExtra[options]![sessionIdKey] = r.sessionId;
    return client.request<dynamic>(
      r.method,
      r.endpoint,
      data: sendableBody(r.method, r.body),
      options: options,
    );
  }
}
