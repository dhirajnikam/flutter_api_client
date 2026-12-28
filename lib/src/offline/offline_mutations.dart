import '../client/api_client.dart';
import '../core/api_exception.dart';
import '../core/error_classification.dart';
import '../core/api_result.dart';
import '../core/request_options.dart';
import '../interceptors/internal_headers.dart';
import '../interceptors/retry/retry_policy.dart';
import 'offline_queue.dart';
import 'offline_queue_replayer.dart';
import 'outbox.dart';

/// Optimistic offline mutations with pluggable local-data callbacks.
///
/// This is the front door for "modify local data now, sync the API call later".
/// Call [mutate] instead of `client.post`/`put`/`patch`/`delete` for any write
/// you want to survive being offline:
///
/// [mutate] compensates failures with an in-memory rollback. A process
/// exit can interrupt any await, and a server can commit before a timeout.
/// Use [enqueueAtomically] for restart-durable local edits and reconcile
/// uncertain outcomes against server state using stable operation IDs.
class OfflineMutations {
  OfflineMutations({required this.client, required this.store});

  /// Client each mutation is attempted (and later replayed) through.
  final ApiClient client;

  /// Queue failed mutations are persisted into for later replay.
  final OfflineQueueStore store;

  /// In-memory rollback closures, keyed by [QueuedRequest.id]. See the
  /// class documentation on why these are not persisted.
  final Map<String, Future<void> Function()> _rollbacks = {};

  String _verb(String method) {
    final verb = method.toUpperCase();
    if (!offlineWriteMethods.contains(verb)) {
      throw ArgumentError.value(method, 'method',
          'OfflineMutations supports POST, PUT, PATCH, DELETE');
    }
    return verb;
  }

  QueuedRequest? _prepare(
    String method,
    String endpoint,
    Object? body,
    int priority,
    ReplaySafety? replaySafety,
    RequestOptions? options,
    String? session,
  ) {
    final includeToken = options?.includeToken ?? true;
    if (session != null && session.trim().isEmpty) return null;
    if (client.hasAuthentication && session == null) return null;
    // Match the client’s case-insensitive, last-wins header precedence.
    final headers = <String, String>{};
    for (final entry in [
      ...?options?.extraHeaders.entries,
      ...?options?.headers?.entries
    ]) {
      headers.removeWhere(
          (key, _) => key.toLowerCase() == entry.key.toLowerCase());
      headers[entry.key] = entry.value;
    }
    if (session == null &&
        headers.keys.any((name) =>
            credentialHeaders.contains(name.toLowerCase()) ||
            name.toLowerCase() == client.authHeaderName.toLowerCase())) {
      return null;
    }
    return captureWrite(
      method: method,
      endpoint: endpoint,
      headers: headers,
      isCredential: (name) =>
          name.toLowerCase() == client.authHeaderName.toLowerCase(),
      includeToken: includeToken,
      sessionId: session,
      body: sendableBody(method, body),
      queryParameters: options?.queryParameters,
      baseUrlOverride: options?.baseUrlOverride ?? client.baseUrl,
      priority: priority,
      replaySafety: replaySafety ?? defaultSafety(method, headers),
    );
  }

  /// Prepare a write without sending it. [commit] must apply the local edit
  /// and insert the supplied record into [store] in **one database transaction**.
  /// The caller owns the transaction and must abort both writes on failure.
  /// No extra enqueue or in-memory rollback runs. Replay after commit and
  /// reconcile pending rows by request ID on startup and terminal outcomes.
  ///
  /// Throws [StateError] before calling [commit] if the write is unsafe to queue.
  Future<QueuedRequest> enqueueAtomically(
    String method,
    String endpoint,
    Object? body, {
    required Future<void> Function(QueuedRequest request) commit,
    int priority = 0,
    ReplaySafety? replaySafety,
    RequestOptions? options,
  }) async {
    final record = _prepare(_verb(method), endpoint, body, priority,
        replaySafety, options, client.sessionId);
    if (record == null) throw StateError('Write cannot be safely queued');
    await commit(record);
    return record;
  }

  /// Apply locally, send now and enqueue eligible transient failures.
  /// Unkeyed POST/PATCH default to [ReplaySafety.atMostOnce]. Only opt into
  /// [ReplaySafety.atLeastOnce] for server-idempotent operations.
  ///
  /// A failure alone does not prove the request was queued. [rollback] runs
  /// after unsuccessful delivery without enqueue, including store errors,
  /// or on dead-letter while this manager lives. Make both callbacks
  /// account-specific. [apply] must undo its own partial edits if it throws.
  Future<ApiResult<T>> mutate<T>(
    String method,
    String endpoint,
    Object? body, {
    int priority = 0,
    ReplaySafety? replaySafety,
    Future<void> Function()? apply,
    Future<void> Function()? rollback,
    RequestOptions? options,
    T Function(Object json)? decoder,
  }) async {
    final verb = _verb(method);
    final session = client.sessionId;
    if (apply != null) await apply();
    var keep = false;
    try {
      if (session != client.sessionId) {
        return Failure<T>(const CancelError('Session changed during mutation'));
      }
      final queued = _prepare(
          verb, endpoint, body, priority, replaySafety, options, session);
      final once = (queued?.replaySafety ??
              replaySafety ??
              defaultSafety(verb, const {})) ==
          ReplaySafety.atMostOnce;
      final result = await client.request<T>(
        verb,
        endpoint,
        data: sendableBody(verb, body),
        options: ownedByOutbox(once
            ? (options ?? const RequestOptions())
                .copyWith(retryPolicy: RetryPolicy(maxAttempts: 1))
            : options),
        decoder: decoder,
      );
      if (result.isSuccess) {
        keep = true;
        return result;
      }

      final error = (result as Failure<T>).error;
      if (queued == null || !error.isTransient || (once && !error.neverSent)) {
        return result;
      }
      if (rollback != null) _rollbacks[queued.id] = rollback;
      try {
        await store.enqueue(queued);
        keep = true;
      } catch (_) {
        _rollbacks.remove(queued.id);
        rethrow;
      }
      return result;
    } finally {
      if (!keep && rollback != null) await rollback();
    }
  }

  /// Wire this into an [OfflineQueueReplayer.onOutcome] to commit or roll back
  /// optimistic state as each queued request is replayed. [buildReplayer] does
  /// this for you; use this directly only if you construct the replayer yourself.
  Future<void> handleOutcome(
    QueuedRequest request,
    ReplayOutcome outcome,
  ) async {
    switch (outcome) {
      case ReplayOutcome.succeeded:
        _rollbacks.remove(request.id);
      case ReplayOutcome.deadLettered:
        final rollback = _rollbacks.remove(request.id);
        if (rollback != null) await rollback();
      case ReplayOutcome.reEnqueued:
        // Still pending a future pass — keep the rollback registered.
        break;
    }
  }

  /// Builds an [OfflineQueueReplayer] already wired to this manager's
  /// [handleOutcome], so replaying commits/rolls back optimistic state for you.
  OfflineQueueReplayer buildReplayer({
    int maxAttempts = 3,
    Comparator<QueuedRequest>? compare,
    Duration? neverSentMaxAge,
    bool haltOnFailure = false,
  }) =>
      OfflineQueueReplayer(
        store: store,
        client: client,
        maxAttempts: maxAttempts,
        compare: compare,
        neverSentMaxAge: neverSentMaxAge,
        haltOnFailure: haltOnFailure,
        onOutcome: handleOutcome,
      );
}
