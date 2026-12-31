import '../client/api_client.dart';
import '../core/error_classification.dart';
import '../client/response_decoder.dart';
import '../core/api_exception.dart';
import '../core/api_result.dart';
import '../core/request_options.dart';
import '../interceptors/offline_queue/offline_queue.dart';
import '../interceptors/offline_queue/outbox.dart';

/// Optimistic offline mutations with pluggable local-data callbacks.
///
/// This is the front door for "modify local data now, sync the API call later".
/// Call [mutate] instead of `client.post`/`put`/`patch`/`delete` for any write
/// you want to survive being offline. [client] must be configured with an
/// `offlineQueue` (`ApiClientConfig.offlineQueue`):
///
/// 1. `apply` runs immediately, so your local store (and UI) update at once.
/// 2. The request is sent through [client]. On success, done.
/// 3. If it fails transiently (a `NetworkError`/`TimeoutError`), the client's
///    offline queue stores it for later replay (whatever its `isOnline` probe
///    says) and the optimistic state is kept. Its `onQueued` fires.
/// 4. If the server was reached and rejected the write (any non-transient
///    error), `rollback` runs and the optimistic state is undone.
///
/// When connectivity returns, an `OfflineSyncManager` on the same [client]
/// replays the queue. On a queued request's terminal outcome it commits (drops
/// the rollback) on success or runs `rollback` on dead-letter.
///
/// The package stays model-agnostic: it never touches your data directly, it
/// just calls the `apply`/`rollback` closures you supply, so it works with Hive,
/// Isar, Drift, a Bloc, a Riverpod notifier, or a plain in-memory map.
///
/// ponytail: `rollback` closures live in memory, keyed by request id. A request
/// that is queued, then the app restarts, then dead-letters on the next run has
/// no rollback to call (the closure is gone) — the queued write is dropped but
/// local state is not reverted. Persisting rollbacks would mean serialising
/// closures, which Dart can't do; if you need restart-durable rollback, make
/// `apply` write a "pending" marker your own code reconciles on startup.
class OfflineMutations {
  OfflineMutations({required this.client});

  /// Client each mutation is attempted through. Its `offlineQueue` queues the
  /// mutations that fail transiently.
  final ApiClient client;

  /// Applies [apply] optimistically, sends the mutation, and queues it for
  /// replay if it fails transiently.
  ///
  /// Throws a [StateError] when [client] has no `offlineQueue`, and an
  /// [ArgumentError] for any [method] but `POST`/`PUT`/`PATCH`/`DELETE`
  /// (case-insensitive); [apply] has not run in either case.
  /// [priority] sets the replay [QueuedRequest.priority] (higher replays first).
  /// [replaySafety] sets the delivery guarantee: the default
  /// [ReplaySafety.atLeastOnce] may resend a request whose send was interrupted,
  /// so pass [ReplaySafety.atMostOnce] for a non-idempotent create where a
  /// duplicate record is worse than a dropped one. An `atMostOnce` mutation
  /// whose transient failure is ambiguous is dead-lettered, which runs
  /// [rollback]; one rejected before it was sent (open circuit) stays queued.
  /// [rollback] is run if the write is rejected by the server now, if it
  /// cannot be queued (a `FormData` body, or the store failed), or if it is
  /// dead-lettered during replay later.
  ///
  /// Returns the underlying [ApiResult]: `Success` when it went through, or a
  /// `Failure` carrying `NetworkError`/`TimeoutError` when it was queued.
  Future<ApiResult<T>> mutate<T>(
    String method,
    String endpoint,
    Object? body, {
    int priority = 0,
    ReplaySafety replaySafety = ReplaySafety.atLeastOnce,
    Future<void> Function()? apply,
    Future<void> Function()? rollback,
    RequestOptions? options,
    T Function(Object json)? decoder,
  }) async {
    if (client.offlineQueue == null) {
      throw StateError(
        'OfflineMutations.mutate needs a client configured with an '
        'offlineQueue (ApiClientConfig.offlineQueue).',
      );
    }
    final verb = method.toUpperCase();
    if (!offlineWriteMethods.contains(verb)) {
      throw ArgumentError.value(
        method,
        'method',
        'OfflineMutations supports POST, PUT, PATCH, DELETE',
      );
    }
    if (apply != null) await apply();

    // The client's offline queue captures the write from the resolved request
    // and registers [rollback] under its id before storing it.
    final tag = MutateTag(
      priority: priority,
      replaySafety: replaySafety,
      rollback: rollback,
    );
    final result = await client.request<T>(
      verb,
      endpoint,
      data: sendableBody(verb, body),
      options: taggedForMutate(options, tag),
      decoder: decoder,
    );
    if (result.isSuccess) return result;

    // Rejected by the server (replaying would not help), or not queued
    // (multipart, or the store failed) so it will never sync: undo it now.
    final error = (result as Failure<T>).error;
    // The server accepted the write and only its reply was unreadable.
    if (error is ParseError && htmlReplies[error] == null) return result;
    if ((!error.isTransient || tag.queuedId == null) && rollback != null) {
      await rollback();
    }
    return result;
  }
}
