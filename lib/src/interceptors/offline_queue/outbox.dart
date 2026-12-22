import '../../core/form_data.dart';
import '../../core/request_options.dart';
import '../interceptor.dart';
import '../internal_headers.dart';
import '../seeded_extra.dart';
import 'offline_queue.dart';

/// Internal outbox helpers. `OfflineQueueInterceptor` is the only caller of
/// [captureWrite]; `OfflineMutations.mutate` reaches it by tagging its request
/// ([taggedForMutate]), and replays are kept out of it ([ownedByOutbox]).

/// The writes the offline queue handles unless told otherwise.
const Set<String> offlineWriteMethods = {'POST', 'PUT', 'PATCH', 'DELETE'};

/// The body to send for a queued [method]. `ApiClient.get` and
/// `ApiClient.delete` take no body, so a queued one is never sent with any.
Object? sendableBody(String method, Object? body) =>
    const {'GET', 'DELETE'}.contains(method.toUpperCase()) ? null : body;

int _seq = 0;

/// Builds the record persisted for a write that could not be sent, or `null`
/// when it cannot be queued: a multipart payload (streams/files) cannot be
/// serialized into the queue or faithfully replayed later.
///
/// The credential header is never persisted (a replay attaches a fresh
/// token), and neither are internal `x-fac-*` headers. [baseUrlOverride]
/// should be the base URL the write was resolved against, so the replay
/// targets the same host even if the client's default changes.
QueuedRequest? captureWrite({
  required String method,
  required String endpoint,
  required Map<String, String> headers,
  bool Function(String name)? isCredential,
  bool includeToken = true,
  required Object? body,
  bool isMultipart = false,
  required Map<String, dynamic>? queryParameters,
  required String? baseUrlOverride,
  required int priority,
  required ReplaySafety replaySafety,
}) {
  if (isMultipart || body is FormData) return null;
  final now = DateTime.now();
  return QueuedRequest(
    // The sequence keeps ids unique when two writes to the same endpoint land
    // in the same microsecond (or their `endpoint.hashCode`s collide); a keyed
    // persistent store would otherwise silently overwrite the first.
    id: '${now.microsecondsSinceEpoch}-${_seq++}-${endpoint.hashCode}',
    method: method,
    endpoint: endpoint,
    headers: stripInternalHeaders(headers)
      ..removeWhere(
        (name, _) =>
            name.toLowerCase() == 'authorization' ||
            (isCredential?.call(name) ?? false),
      ),
    body: body,
    createdAt: now,
    queryParameters: queryParameters,
    baseUrlOverride: baseUrlOverride,
    priority: priority,
    replaySafety: replaySafety,
    includeToken: includeToken,
  );
}

final Object _outboxOwnedKey = Object();

/// [options] (or defaults) as a fresh copy marked as owned by the outbox: a
/// replay re-enqueues its own failures, so the `OfflineQueueInterceptor` on
/// the client must not queue a request sent with it a second time. The mark rides in
/// `InterceptedRequest.extra` (see [seededExtra]) and covers only that
/// request, not others it triggers (e.g. a token refresh).
RequestOptions ownedByOutbox(RequestOptions? options) {
  final fresh = (options ?? const RequestOptions()).copyWith();
  seededExtra[fresh] = {_outboxOwnedKey: true};
  return fresh;
}

/// Whether [req] was sent with options from [ownedByOutbox].
bool isOwnedByOutbox(InterceptedRequest req) =>
    req.extra[_outboxOwnedKey] == true;

/// What `OfflineMutations.mutate` hands the interceptor through its request.
///
/// A mutable holder: `ApiClient` copies the seeded map, so a value written to
/// the map itself would never reach `mutate`.
class MutateTag {
  MutateTag({
    required this.priority,
    required this.replaySafety,
    this.rollback,
  });

  /// Stored on the record in place of the interceptor's `priorityOf`.
  final int priority;

  /// Stored on the record in place of the interceptor's `replaySafetyOf`.
  final ReplaySafety replaySafety;

  /// Registered in [pendingRollbacks] under the queued id, before the record
  /// is stored, so no replay pass can settle it first.
  final Future<void> Function()? rollback;

  /// The id of the record the interceptor stored, or `null` when the write
  /// was not queued.
  String? queuedId;
}

final Object _mutateTagKey = Object();

/// [options] (or defaults) as a fresh copy carrying [tag]. The interceptor
/// queues a write sent with it on any transient error, whatever its
/// `isOnline` probe and `methods` say (`mutate` has its own method check).
RequestOptions taggedForMutate(RequestOptions? options, MutateTag tag) {
  final fresh = (options ?? const RequestOptions()).copyWith();
  seededExtra[fresh] = {_mutateTagKey: tag};
  return fresh;
}

/// The tag [req] was sent with by [taggedForMutate], if any.
MutateTag? mutateTagOf(InterceptedRequest req) {
  final tag = req.extra[_mutateTagKey];
  return tag is MutateTag ? tag : null;
}

/// Rollbacks of queued `mutate` writes, per offline-queue interceptor and
/// keyed by [QueuedRequest.id]. The sync manager on the same client settles
/// them from replay outcomes. In memory only: see `OfflineMutations`.
final Expando<Map<String, Future<void> Function()>> pendingRollbacks = Expando(
  'pendingRollbacks',
);

/// The rollbacks registered for [queue] (an `OfflineQueueInterceptor`).
Map<String, Future<void> Function()> rollbacksOf(Object queue) =>
    pendingRollbacks[queue] ??= {};
