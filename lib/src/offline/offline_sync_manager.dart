import 'dart:async';

import '../client/api_client.dart';
import '../core/api_exception.dart';
import '../interceptors/offline_queue/offline_queue.dart';
import '../interceptors/offline_queue/offline_queue_interceptor.dart';
import '../interceptors/offline_queue/outbox.dart';
import 'offline_queue_replayer.dart';

/// Delivers the writes the client's [OfflineQueueInterceptor] queued.
///
/// The offline pipeline has two public parts: the interceptor in the
/// `ApiClientConfig.offlineQueue` slot captures failed writes, and this
/// manager replays them through the same [client] and decides *when*. Feed
/// it any `Stream<bool>` that emits `true` when the device comes online (e.g.
/// mapped from a `connectivity_plus` stream — this package stays
/// dependency-light and does not bundle one), or call [syncNow] yourself:
///
/// ```dart
/// final sync = OfflineSyncManager(
///   client: client, // configured with an `offlineQueue`
///   onlineStream: Connectivity()
///       .onConnectivityChanged
///       .map((r) => !r.contains(ConnectivityResult.none)),
///   onReport: (report) => log('offline sync: $report'),
/// );
/// sync.start();
/// // ...on logout / teardown:
/// await sync.dispose();
/// ```
///
/// Each pass replays every queued request once, in priority-then-oldest order
/// (or [compare]'s), through [client], so a fresh auth token is attached and
/// the persisted query parameters and base URL are restored:
/// - A success removes the request.
/// - A transient failure (network/timeout) puts it back with one more attempt;
///   at [maxAttempts] it is dead-lettered. A failure that provably never sent
///   it (`NetworkError.sent == false`, e.g. an open circuit) uses no attempt;
///   [neverSentMaxAge] caps how long such a request is kept.
/// - Any other failure (the server rejected it) dead-letters it.
/// - Requests stay stored until each one settles, so a crash mid-pass loses
///   nothing; a [ReplaySafety.atMostOnce] request is removed before its send
///   and dead-lettered on an ambiguous failure instead of being resent.
/// - An `OfflineMutations` rollback runs when its request is dead-lettered,
///   before [onOutcome] is called.
///
/// Scheduling:
/// - Every `true` event triggers a pass. Only one pass runs at a time:
///   overlapping triggers ([syncNow], [runOnce], the stream) share it.
/// - If a pass re-enqueues transient failures, another pass is scheduled
///   after [retryDelay] — so a flaky reconnect still drains the queue —
///   until a pass ends with nothing re-enqueued, the device goes offline,
///   or the manager is disposed.
/// - A `false` event cancels any scheduled retry pass.
/// - [syncNow] runs a pass on demand (e.g. app foregrounded, or from an OS
///   background task you schedule yourself).
/// - After the uploads, [fetchSteps] run in order — but only once the queue is
///   empty, so a pull never overwrites local changes that are still waiting to
///   be sent. A step that returns `false` or throws stops the sequence; the
///   whole pass is retried after [retryDelay] while [onlineStream] says the
///   device is online.
///
/// All failure handling is per request; this class never throws from stream
/// events.
class OfflineSyncManager {
  /// Throws a [StateError] when [client] has no `offlineQueue`.
  OfflineSyncManager({
    required this.client,
    this.maxAttempts = 3,
    this.compare,
    this.haltOnFailure = false,
    this.neverSentMaxAge,
    this.onDeadLetter,
    this.onOutcome,
    this.onlineStream,
    this.retryDelay = const Duration(seconds: 30),
    this.replayOnStart = false,
    this.onReport,
    this.fetchSteps = const [],
  }) : _queue = _requireQueue(client) {
    _replayer = OfflineQueueReplayer(
      store: _queue.store,
      client: client,
      maxAttempts: maxAttempts,
      compare: compare,
      haltOnFailure: haltOnFailure,
      neverSentMaxAge: neverSentMaxAge,
      onDeadLetter: onDeadLetter,
      onOutcome: _settle,
    );
  }

  static OfflineQueueInterceptor _requireQueue(ApiClient client) =>
      client.offlineQueue ??
      (throw StateError(
        'OfflineSyncManager needs a client configured with an offlineQueue '
        '(ApiClientConfig.offlineQueue).',
      ));

  /// Client the queued requests are replayed through. Its `offlineQueue`
  /// holds the store.
  final ApiClient client;

  final OfflineQueueInterceptor _queue;
  late final OfflineQueueReplayer _replayer;

  /// Maximum total replay attempts before a request is dead-lettered.
  final int maxAttempts;

  /// Optional replay-order override. When `null`, the store's own read order
  /// is used (priority-desc, then oldest first — see `compareQueuedRequests`).
  final Comparator<QueuedRequest>? compare;

  /// When `true`, a pass stops at the first request that is put back for a
  /// later pass, so nothing ordered after it is sent ahead of it — use it when
  /// later writes depend on earlier ones (create the order, then its items).
  /// The requests after it stay queued untouched and are not counted in the
  /// report. A dead-lettered request does not stop the pass.
  final bool haltOnFailure;

  /// How long (since [QueuedRequest.createdAt]) a request that keeps failing
  /// without being sent (`NetworkError.sent == false`) stays queued before it
  /// is dead-lettered. Such failures do not consume [maxAttempts]. `null` (the
  /// default) keeps it until a request gets through; [Duration.zero]
  /// dead-letters it on its first never-sent failure.
  final Duration? neverSentMaxAge;

  /// Called when a request is dropped without success, with the request and
  /// the error from its final attempt (`null` when the failure produced no
  /// [ApiException], e.g. re-persisting the request threw). Exceptions it
  /// throws are swallowed so a listener bug cannot abort the rest of the pass.
  final void Function(QueuedRequest request, ApiException? error)? onDeadLetter;

  /// Called after each request's outcome in a pass, and awaited before the
  /// next request. An `OfflineMutations` rollback for the request has already
  /// run. A throw aborts the remaining requests in the pass.
  final FutureOr<void> Function(QueuedRequest request, ReplayOutcome outcome)?
  onOutcome;

  /// Emits `true` when connectivity returns, `false` when it drops. Optional:
  /// without it, only [syncNow] and [replayOnStart] trigger passes.
  final Stream<bool>? onlineStream;

  /// Delay before re-running a pass that left transient failures re-enqueued.
  final Duration retryDelay;

  /// Whether [start] immediately runs a first pass (useful at app launch to
  /// drain writes queued in a previous session).
  final bool replayOnStart;

  /// Called with the report of every completed pass.
  final void Function(OfflineReplayReport report)? onReport;

  /// Fetches to run, in list order, after every pass that leaves the queue
  /// empty (including a pass that had nothing to upload). Each step returns
  /// whether it succeeded, e.g.
  /// `() async => (await client.get('todos')).isSuccess`. The first step that
  /// returns `false` or throws stops the sequence, and the pass is retried
  /// after [retryDelay] (as for uploads: only while [onlineStream] reports
  /// online); a retry starts again from the first step.
  final List<Future<bool> Function()> fetchSteps;

  StreamSubscription<bool>? _subscription;
  Future<(OfflineReplayReport, bool)>? _inFlight;
  Timer? _retryTimer;
  bool _online = false;
  bool _disposed = false;
  bool _started = false;

  /// Whether [start] has been called and [dispose] has not.
  bool get isRunning => _started && !_disposed;

  /// Number of queued requests the next pass would try. Unlike the store's
  /// `length`, a record the store cannot read back is not counted, since no
  /// pass can send it.
  Future<int> get pendingCount async => (await _queue.store.peekAll()).length;

  // Settles an `OfflineMutations` rollback, then tells the caller.
  Future<void> _settle(QueuedRequest request, ReplayOutcome outcome) async {
    final rollbacks = pendingRollbacks[_queue];
    if (rollbacks != null && outcome != ReplayOutcome.reEnqueued) {
      final rollback = rollbacks.remove(request.id);
      if (outcome == ReplayOutcome.deadLettered && rollback != null) {
        await rollback();
      }
    }
    await onOutcome?.call(request, outcome);
  }

  /// Begins listening to [onlineStream]. Safe to call once; subsequent calls
  /// are no-ops. Returns synchronously; passes run in the background.
  void start() {
    if (_started || _disposed) return;
    _started = true;
    final stream = onlineStream;
    if (stream != null) {
      _subscription = stream.listen((online) {
        if (_disposed) return;
        _online = online;
        if (online) {
          _runInBackground();
        } else {
          _retryTimer?.cancel();
          _retryTimer = null;
        }
      });
    }
    if (replayOnStart) {
      _online = true;
      _runInBackground();
    }
  }

  /// Runs one replay pass immediately and returns its report. Coalesces with
  /// any pass already in flight. Returns `null` after [dispose].
  Future<OfflineReplayReport?> syncNow() async => (await _runPass())?.$1;

  /// Runs one full pass — the uploads, then [fetchSteps] — and returns whether
  /// everything finished: nothing was put back in the queue and every fetch
  /// step succeeded. Needs neither [start] nor [onlineStream] and schedules no
  /// retry of its own without them, which makes it the call for an OS
  /// background task (`workmanager`, `background_fetch`) running while the app
  /// is in the background or terminated: return its result so the OS retries
  /// only when work is left. Returns `false` after [dispose].
  Future<bool> runOnce() async => (await _runPass())?.$2 ?? false;

  // One pass at a time: overlapping triggers share it, so the report and the
  // fetch steps run once rather than once per trigger. The bool is whether
  // the pass finished everything.
  Future<(OfflineReplayReport, bool)?> _runPass() {
    if (_disposed) return Future.value();
    return _inFlight ??= _pass().whenComplete(() => _inFlight = null);
  }

  Future<(OfflineReplayReport, bool)> _pass() async {
    final report = await _replayer.replay();
    if (_disposed) return (report, false);
    _notify(report);
    final fetched = await _fetch();
    if (_disposed) return (report, false);
    // Uploads went back into the queue, or the fetch sequence did not finish:
    // try again later, as long as we still believe we're online.
    if (report.reEnqueued > 0 || !fetched) _scheduleRetry();
    return (report, fetched && report.reEnqueued == 0);
  }

  // A pass nobody awaits: a throwing rollback, `onOutcome` or store must not
  // become an unhandled error. `syncNow` and `runOnce` still throw it.
  void _runInBackground() {
    _runPass().then((_) {}, onError: (Object _) => _scheduleRetry());
  }

  void _scheduleRetry() {
    if (_disposed || !_online) return;
    _retryTimer?.cancel();
    _retryTimer = Timer(retryDelay, () {
      _retryTimer = null;
      if (!_disposed && _online) _runInBackground();
    });
  }

  /// Runs [fetchSteps] in order. Returns `false` when the sequence did not
  /// complete: writes are still queued, or a step failed.
  Future<bool> _fetch() async {
    if (fetchSteps.isEmpty) return true;
    try {
      // Count what a pass can actually send: a store's raw length may include
      // an unreadable record that would otherwise block fetching forever.
      if (await pendingCount > 0) return false;
      for (final step in fetchSteps) {
        if (_disposed) return false;
        if (!await step()) return false;
      }
      return true;
    } catch (_) {
      // A step bug must not surface as an unhandled error; retry later.
      return false;
    }
  }

  void _notify(OfflineReplayReport report) {
    final cb = onReport;
    if (cb == null) return;
    try {
      cb(report);
    } catch (_) {
      // A listener bug must not break the sync loop.
    }
  }

  /// Stops listening and cancels any scheduled pass. Idempotent. A pass that
  /// is already in flight finishes but schedules nothing further.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _retryTimer?.cancel();
    _retryTimer = null;
    await _subscription?.cancel();
    _subscription = null;
  }
}
