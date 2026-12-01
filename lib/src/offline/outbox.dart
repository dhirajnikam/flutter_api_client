import 'dart:async';

import '../core/form_data.dart';
import '../interceptors/internal_headers.dart';
import 'offline_queue.dart';

/// Internal outbox: the one place a failed write becomes a [QueuedRequest].
/// Both `OfflineQueueInterceptor` and `OfflineMutations.mutate` capture
/// through [captureWrite]; each keeps its own gate (when to capture) and its
/// own policy for a store that fails to persist.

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

/// Runs [send] marked as owned by the outbox: `OfflineQueueReplayer`
/// re-enqueues its own failures and `mutate` queues its own write, so an
/// `OfflineQueueInterceptor` on the client must not queue it a second time.
///
/// The mark is a zone value because these callers only have the public
/// `ApiClient` API (which seeds no `InterceptedRequest.extra`), and a request
/// header could be sent by any caller. Every request started inside [send]
/// carries it, e.g. a token refresh the send triggers through the same
/// client; none of those should be queued on the outbox's behalf either.
Future<T> sendOwnedByOutbox<T>(Future<T> Function() send) =>
    runZoned(send, zoneValues: {_outboxOwnedKey: true});

/// Whether the current code runs inside [sendOwnedByOutbox].
bool get isOwnedByOutbox => Zone.current[_outboxOwnedKey] == true;

/// Either store shape, adapted once so its users need not check it again.
///
/// Every record [take] returns counts as still stored until [remove]d. A
/// peekable store really keeps it; a drain-only store has already handed it
/// over, so [remove] is a no-op there and [putBack] restores one that must
/// stay queued after all.
class OutboxStore {
  OutboxStore(this.store) : _peekable = store is PeekableOfflineQueueStore;

  final OfflineQueueStore store;
  final bool _peekable;

  /// Every pending record, in replay order.
  Future<List<QueuedRequest>> take() => _peekable
      ? (store as PeekableOfflineQueueStore).peekAll()
      : store.drain();

  Future<void> remove(String id) async {
    if (_peekable) await store.remove(id);
  }

  /// Restores a record [take] returned that was not settled.
  Future<void> putBack(QueuedRequest request) async {
    if (!_peekable) await store.enqueue(request);
  }

  /// Records a pass could send. A peekable store counts what it can read
  /// back, so an unreadable record cannot hold the count above zero forever.
  Future<int> get pendingCount async =>
      _peekable ? (await take()).length : await store.length;
}
