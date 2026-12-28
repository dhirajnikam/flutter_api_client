import 'dart:convert';

import '../core/headers.dart';
import '../core/form_data.dart';
import '../core/request_options.dart';
import '../interceptors/interceptor.dart';
import '../interceptors/internal_headers.dart';
import '../interceptors/logging/redaction.dart';
import '../interceptors/seeded_extra.dart';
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

/// Unkeyed creates and partial updates must not be replayed after a
/// possibly successful send. The server must enforce any key we rely on.
ReplaySafety defaultSafety(String method, Map<String, String> headers) {
  final keyed =
      headerValue(headers, 'Idempotency-Key')?.trim().isNotEmpty ?? false;
  return keyed || const {'PUT', 'DELETE'}.contains(method.toUpperCase())
      ? ReplaySafety.atLeastOnce
      : ReplaySafety.atMostOnce;
}

final _sensitiveNames = {
  for (final name in {...defaultRedactHeaders, ...defaultRedactBodyKeys})
    normalizeBodyKey(name),
  'idtoken',
  'sessionid',
  'signature',
  'xamzsignature',
  'xaccesstoken',
};

bool _sensitive(String key) => _sensitiveNames.contains(normalizeBodyKey(key));

bool _containsSecret(Object? value) {
  if (value is Map<String, dynamic>) {
    return value.keys.any(_sensitive) || value.values.any(_containsSecret);
  }
  return value is List && value.any(_containsSecret);
}

bool _unsafeUrl(String value) {
  final uri = Uri.parse(value);
  return uri.userInfo.isNotEmpty || uri.queryParameters.keys.any(_sensitive);
}

int _seq = 0;

/// Builds the record persisted for a write that could not be sent, or `null`
/// for known secrets, opaque bodies and payloads that cannot round-trip as JSON.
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
  String? sessionId,
  required Object? body,
  bool isMultipart = false,
  required Map<String, dynamic>? queryParameters,
  required String? baseUrlOverride,
  required int priority,
  required ReplaySafety replaySafety,
}) {
  if (isMultipart || body is FormData || body is List<int>) return null;
  // Snapshot JSON so subsequent caller mutations cannot inject credentials
  // into a checked in-memory record. Never replay a redacted payload.
  try {
    if (_unsafeUrl(endpoint) ||
        (baseUrlOverride != null && _unsafeUrl(baseUrlOverride))) {
      return null;
    }
    if (queryParameters != null) {
      queryParameters =
          jsonDecode(jsonEncode(queryParameters)) as Map<String, dynamic>;
      if (_containsSecret(queryParameters)) return null;
    }
    if (body != null) {
      if (body is String) {
        if (_containsSecret(jsonDecode(body))) return null;
      } else {
        body = jsonDecode(jsonEncode(body));
        if (_containsSecret(body)) return null;
      }
    }
  } catch (_) {
    // Custom toJson implementations may throw arbitrary errors.
    return null;
  }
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
        (name, _) => _sensitive(name) || (isCredential?.call(name) ?? false),
      ),
    body: body,
    createdAt: now,
    queryParameters: queryParameters,
    baseUrlOverride: baseUrlOverride,
    priority: priority,
    replaySafety: replaySafety,
    includeToken: includeToken,
    sessionId: sessionId,
  );
}

final Object _outboxOwnedKey = Object();

/// [options] (or defaults) as a fresh copy marked as owned by the outbox:
/// `OfflineQueueReplayer` re-enqueues its own failures and `mutate` queues
/// its own write, so an `OfflineQueueInterceptor` on the client must not
/// queue a request sent with it a second time. The mark rides in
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
