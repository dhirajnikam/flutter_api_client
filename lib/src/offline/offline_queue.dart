/// Persists pending mutations while offline. Pluggable so users wire their
/// own storage backend.
abstract class OfflineQueueStore {
  /// Appends [request] to the queue.
  Future<void> enqueue(QueuedRequest request);

  /// Removes and returns all pending requests in replay order
  /// (see [compareQueuedRequests]: priority first, then oldest first).
  Future<List<QueuedRequest>> drain();

  /// Removes the request with the given [id], if present.
  Future<void> remove(String id);

  /// Number of pending requests.
  Future<int> get length;
}

/// An [OfflineQueueStore] that can also be read non-destructively.
///
/// `OfflineQueueReplayer` prefers this capability when the store provides it:
/// requests stay persisted until each one is individually removed after being
/// resent, so a crash mid-replay cannot lose the not-yet-sent tail the way a
/// destructive [OfflineQueueStore.drain] can. Custom stores that only
/// implement [OfflineQueueStore] are replayed through the drain-based path.
abstract class PeekableOfflineQueueStore implements OfflineQueueStore {
  /// Returns all pending requests in replay order WITHOUT removing them.
  Future<List<QueuedRequest>> peekAll();
}

/// A keyed queue where enqueue replaces the same id in one operation.
/// Failed writes must leave the previous value intact. Archived requests
/// are excluded from peek, length and drain. Remove deletes either state.
abstract class RecoverableOfflineQueueStore
    implements PeekableOfflineQueueStore {
  /// Move to a non-replayable state, including before an at-most-once send.
  Future<void> archive(QueuedRequest request);

  /// Terminal failures and interrupted at-most-once sends. Reconcile with
  /// the server before removing or explicitly re-enqueuing an entry.
  Future<List<QueuedRequest>> deadLetters();

  /// Wrappers over the same backing store must return the same object.
  Object get replayLock;
}

/// Default replay ordering: higher [QueuedRequest.priority] first, then oldest
/// [QueuedRequest.createdAt] first, with [QueuedRequest.id] as a stable final
/// tiebreak. Stores sort by this on [OfflineQueueStore.drain]; the replayer can
/// override it with a custom comparator.
int compareQueuedRequests(QueuedRequest a, QueuedRequest b) {
  final byPriority = b.priority.compareTo(a.priority); // higher first
  if (byPriority != 0) return byPriority;
  final byCreatedAt = a.createdAt.compareTo(b.createdAt); // oldest first
  if (byCreatedAt != 0) return byCreatedAt;
  return a.id.compareTo(b.id);
}

/// Delivery guarantee for a queued request when a replay pass is interrupted.
enum ReplaySafety {
  /// Keep the request persisted until the send settles, so a crash between the
  /// send and the removal resends it on the next pass. Safe for idempotent
  /// endpoints (PUT, DELETE, anything keyed by a client-supplied id).
  atLeastOnce,

  /// Reserve the request before sending. Recoverable stores archive it for
  /// reconciliation after interruption. Legacy stores may lose it. Correct for non-idempotent writes — a plain create
  /// POST — where a duplicate record is worse than a dropped one.
  atMostOnce,
}

/// A request captured while offline, pending replay.
class QueuedRequest {
  QueuedRequest({
    required this.id,
    required this.method,
    required this.endpoint,
    required this.headers,
    this.body,
    required this.createdAt,
    this.attempts = 0,
    this.queryParameters,
    this.baseUrlOverride,
    this.priority = 0,
    this.replaySafety = ReplaySafety.atLeastOnce,
    this.includeToken = true,
    this.sessionId,
    this.requiresReconciliation = false,
  });

  /// Unique id within the queue; also the storage key for keyed stores.
  final String id;

  final String method;

  final String endpoint;

  /// Headers to send (the credential header is intentionally not stored).
  final Map<String, String> headers;

  final Object? body;

  /// When the request was first queued; within a [priority], the oldest
  /// replays first.
  final DateTime createdAt;

  /// Number of replay attempts already made. Used to dead-letter poison
  /// requests that keep failing instead of replaying them forever.
  final int attempts;

  /// URL query parameters the original request carried, replayed alongside
  /// [endpoint]. `null` when the request had none (or was queued by a version
  /// that predates this field — older persisted records parse fine).
  final Map<String, dynamic>? queryParameters;

  /// Base-URL override the original request carried, if any, so the replay
  /// targets the same host the original request did.
  final String? baseUrlOverride;

  /// Replay priority; higher values replay first (default `0`). Ties break on
  /// [createdAt] then [id]. Override ordering wholesale with a comparator on the
  /// replayer if priority alone is not enough.
  final int priority;

  /// Delivery guarantee when a replay pass is interrupted mid-send. Defaults
  /// to [ReplaySafety.atLeastOnce]. Set [ReplaySafety.atMostOnce] per request
  /// for non-idempotent endpoints so an interrupted pass cannot duplicate a
  /// write.
  final ReplaySafety replaySafety;

  /// Whether the replay attaches the auth token, as the original request
  /// did. `false` for a request sent with `includeToken: false`.
  final bool includeToken;

  /// Opaque, non-secret owner identifier. Never use an access token here.
  final String? sessionId;

  /// Unkeyed writes persisted by older clients may have already succeeded.
  /// A new record may be issued only after server reconciliation.
  final bool requiresReconciliation;

  /// Returns a copy with [attempts] incremented by one.
  QueuedRequest withAttempt() => QueuedRequest(
        id: id,
        method: method,
        endpoint: endpoint,
        headers: headers,
        body: body,
        createdAt: createdAt,
        attempts: attempts + 1,
        queryParameters: queryParameters,
        baseUrlOverride: baseUrlOverride,
        priority: priority,
        replaySafety: replaySafety,
        includeToken: includeToken,
        sessionId: sessionId,
        requiresReconciliation: requiresReconciliation,
      );

  /// JSON representation for persistent stores.
  Map<String, Object?> toJson() => {
        if (!requiresReconciliation) 'queueVersion': 2,
        'id': id,
        'method': method,
        'endpoint': endpoint,
        'headers': headers,
        'body': body,
        'createdAt': createdAt.toIso8601String(),
        'attempts': attempts,
        if (queryParameters != null) 'queryParameters': queryParameters,
        if (baseUrlOverride != null) 'baseUrlOverride': baseUrlOverride,
        'priority': priority,
        'replaySafety': replaySafety.name,
        if (sessionId != null) 'sessionId': sessionId,
        if (!includeToken) 'includeToken': false,
      };

  /// Strict parse; throws [FormatException] on a malformed record.
  factory QueuedRequest.fromJson(Map<String, Object?> json) {
    final parsed = tryFromJson(json);
    if (parsed == null) {
      throw FormatException('Malformed QueuedRequest JSON', json);
    }
    return parsed;
  }

  /// Lenient parse that returns `null` instead of throwing when a record is
  /// malformed. Persistent stores use this so one corrupt entry cannot poison
  /// an entire [OfflineQueueStore.drain] (which would silently drop every
  /// other pending mutation).
  static QueuedRequest? tryFromJson(Map<String, Object?> json) {
    final sessionId = json['sessionId'];
    if (json.containsKey('sessionId') &&
        (sessionId is! String || sessionId.trim().isEmpty)) {
      return null;
    }
    if (json.containsKey('includeToken') && json['includeToken'] is! bool) {
      return null;
    }
    final id = json['id'];
    final method = json['method'];
    final endpoint = json['endpoint'];
    final createdAtRaw = json['createdAt'];
    if (id is! String ||
        method is! String ||
        endpoint is! String ||
        createdAtRaw is! String) {
      return null;
    }
    final createdAt = DateTime.tryParse(createdAtRaw);
    if (createdAt == null) return null;

    final headers = <String, String>{};
    final rawHeaders = json['headers'];
    if (rawHeaders is Map) {
      for (final entry in rawHeaders.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is String && value is String) {
          headers[key] = value;
        }
      }
    }

    int intOf(String field) {
      final raw = json[field];
      return raw is num ? raw.toInt() : 0;
    }

    final attempts = intOf('attempts');

    Map<String, dynamic>? queryParameters;
    final rawQuery = json['queryParameters'];
    if (rawQuery is Map) {
      queryParameters = <String, dynamic>{};
      for (final entry in rawQuery.entries) {
        final key = entry.key;
        if (key is String) queryParameters[key] = entry.value;
      }
    }

    final rawBaseUrl = json['baseUrlOverride'];

    // Records written before this field existed parse as atLeastOnce, which is
    // exactly the behaviour they were queued under.
    final safetyRaw = json['replaySafety'];
    if (json.containsKey('replaySafety') &&
        !ReplaySafety.values.any((value) => value.name == safetyRaw)) {
      return null;
    }
    final replaySafety = safetyRaw == ReplaySafety.atMostOnce.name
        ? ReplaySafety.atMostOnce
        : ReplaySafety.atLeastOnce;

    return QueuedRequest(
      id: id,
      method: method,
      endpoint: endpoint,
      headers: headers,
      body: json['body'],
      createdAt: createdAt,
      attempts: attempts < 0 ? 0 : attempts,
      queryParameters: queryParameters,
      baseUrlOverride: rawBaseUrl is String ? rawBaseUrl : null,
      priority: intOf('priority'),
      replaySafety: replaySafety,
      sessionId: sessionId as String?,
      requiresReconciliation: json['queueVersion'] != 2 &&
          const {'POST', 'PATCH'}.contains(method.toUpperCase()) &&
          !headers.entries.any((e) =>
              e.key.toLowerCase() == 'idempotency-key' &&
              e.value.trim().isNotEmpty),
      includeToken: json['includeToken'] != false,
    );
  }
}

/// Default in-memory queue store (volatile). Replace with a persistent
/// implementation for real offline support.
class InMemoryOfflineQueueStore implements RecoverableOfflineQueueStore {
  final _items = <String, QueuedRequest>{};
  final _archived = <String, QueuedRequest>{};

  @override
  Object get replayLock => this;

  @override
  Future<void> archive(QueuedRequest request) async {
    _archived[request.id] = request;
    _items.remove(request.id);
  }

  @override
  Future<List<QueuedRequest>> deadLetters() async =>
      _archived.values.toList()..sort(compareQueuedRequests);

  @override
  Future<void> enqueue(QueuedRequest request) async {
    _items[request.id] = request;
    _archived.remove(request.id);
  }

  @override
  Future<List<QueuedRequest>> drain() async {
    // Honour the OfflineQueueStore.drain contract (priority first, then oldest
    // createdAt), matching HiveOfflineQueueStore. Insertion order usually agrees
    // on createdAt, but priority and re-enqueues require an explicit sort.
    final out = _items.values.toList()..sort(compareQueuedRequests);
    _items.clear();
    return out;
  }

  @override
  Future<List<QueuedRequest>> peekAll() async =>
      _items.values.toList()..sort(compareQueuedRequests);

  @override
  Future<void> remove(String id) async {
    _items.remove(id);
    _archived.remove(id);
  }

  @override
  Future<int> get length async => _items.length;
}
