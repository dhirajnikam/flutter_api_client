import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_api_client/flutter_api_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive_ce.dart';

import '../support/offline.dart';

Uint8List _b(String s) => Uint8List.fromList(utf8.encode(s));

ApiClient _client(MockAdapter mock, OfflineQueueStore store) => ApiClient(
  ApiClientConfig.test(
    baseUrl: 'https://api.example.com',
    adapter: mock,
    offlineQueue: OfflineQueueInterceptor(store: store),
  ),
);

/// Runs an async test [body] in fake time. The retry tests wait on timers of
/// tens of milliseconds, which in real time race the event loop and fail at
/// random (`pumpEventQueue` alone can take longer than the retry delay).
void _fakeTimeTest(String name, Future<void> Function() body) {
  test(name, () {
    fakeAsync((clock) {
      var done = false;
      Object? error;
      StackTrace? stack;
      body().then(
        (_) => done = true,
        onError: (Object e, StackTrace s) {
          error = e;
          stack = s;
          done = true;
        },
      );
      for (var ms = 0; !done && ms < 60000; ms++) {
        clock.elapse(const Duration(milliseconds: 1));
      }
      if (error != null) Error.throwWithStackTrace(error!, stack!);
      expect(done, isTrue, reason: 'test body never finished');
    });
  });
}

void main() {
  group('OfflineSyncManager', () {
    test('replays automatically when connectivity returns', () async {
      final store = InMemoryOfflineQueueStore();
      await store.enqueue(
        QueuedRequest(
          id: '1',
          method: 'POST',
          endpoint: 'save',
          headers: const {},
          body: {'v': 1},
          createdAt: DateTime(2024),
        ),
      );

      final mock = MockAdapter();
      mock.on('POST', RegExp(r'/save$'), statusCode: 200, body: {'ok': true});
      final client = _client(mock, store);

      final connectivity = StreamController<bool>();
      final reports = <OfflineReplayReport>[];
      final sync = OfflineSyncManager(
        client: client,
        onlineStream: connectivity.stream,
        onReport: reports.add,
      );
      addTearDown(() async {
        await sync.dispose();
        await connectivity.close();
      });

      sync.start();
      connectivity.add(true);
      await pumpEventQueue();

      expect(reports, hasLength(1));
      expect(reports.single.succeeded, 1);
      expect(await store.length, 0);
    });

    _fakeTimeTest(
      'schedules another pass while transient failures remain',
      () async {
        final store = InMemoryOfflineQueueStore();
        await store.enqueue(
          QueuedRequest(
            id: 'flaky',
            method: 'POST',
            endpoint: 'flaky',
            headers: const {},
            createdAt: DateTime(2024),
          ),
        );

        var sends = 0;
        final mock = MockAdapter();
        mock.onRequest('POST', RegExp(r'/flaky$'), (_) async {
          sends++;
          if (sends == 1) throw const NetworkError('still offline-ish');
          return AdapterResponse(
            statusCode: 200,
            headers: const {'content-type': 'application/json'},
            bodyBytes: _b('{}'),
          );
        });
        final client = _client(mock, store);

        final connectivity = StreamController<bool>();
        final reports = <OfflineReplayReport>[];
        final sync = OfflineSyncManager(
          client: client,
          onlineStream: connectivity.stream,
          retryDelay: const Duration(milliseconds: 50),
          onReport: reports.add,
        );
        addTearDown(() async {
          await sync.dispose();
          await connectivity.close();
        });

        sync.start();
        connectivity.add(true);
        await pumpEventQueue();
        expect(reports, hasLength(1));
        expect(reports.first.reEnqueued, 1);

        // The retry timer fires and the second pass delivers the request.
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(reports, hasLength(2));
        expect(reports.last.succeeded, 1);
        expect(await store.length, 0);
      },
    );

    _fakeTimeTest('going offline cancels the scheduled retry pass', () async {
      final store = InMemoryOfflineQueueStore();
      await store.enqueue(
        QueuedRequest(
          id: 'x',
          method: 'POST',
          endpoint: 'x',
          headers: const {},
          createdAt: DateTime(2024),
        ),
      );

      var sends = 0;
      final mock = MockAdapter();
      mock.onRequest('POST', RegExp(r'/x$'), (_) async {
        sends++;
        throw const NetworkError('offline');
      });
      final client = _client(mock, store);

      final connectivity = StreamController<bool>();
      final sync = OfflineSyncManager(
        client: client,
        onlineStream: connectivity.stream,
        retryDelay: const Duration(milliseconds: 50),
      );
      addTearDown(() async {
        await sync.dispose();
        await connectivity.close();
      });

      sync.start();
      connectivity.add(true);
      await pumpEventQueue();
      expect(sends, 1);

      connectivity.add(false); // cancels the pending retry
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(sends, 1, reason: 'no retry pass while offline');
      expect(await store.length, 1, reason: 'request stays queued');
    });

    test('replayOnStart drains writes queued in a previous session', () async {
      final store = InMemoryOfflineQueueStore();
      await store.enqueue(
        QueuedRequest(
          id: 'boot',
          method: 'POST',
          endpoint: 'boot',
          headers: const {},
          createdAt: DateTime(2024),
        ),
      );

      final mock = MockAdapter();
      mock.on('POST', RegExp(r'/boot$'), statusCode: 200, body: {'ok': true});
      final client = _client(mock, store);

      final sync = OfflineSyncManager(client: client, replayOnStart: true);
      addTearDown(sync.dispose);

      sync.start();
      await pumpEventQueue();
      expect(await store.length, 0);
    });
  });

  group('OfflineSyncManager fetchSteps', () {
    QueuedRequest queued(String id) => QueuedRequest(
      id: id,
      method: 'POST',
      endpoint: id,
      headers: const {},
      createdAt: DateTime(2024),
    );

    test(
      'run in order after the uploads, once per overlapping trigger',
      () async {
        final store = InMemoryOfflineQueueStore();
        await store.enqueue(queued('save'));
        final log = <String>[];
        final mock = MockAdapter();
        mock.onRequest('POST', RegExp(r'/save$'), (_) async {
          log.add('upload');
          return AdapterResponse(
            statusCode: 200,
            headers: const {'content-type': 'application/json'},
            bodyBytes: _b('{}'),
          );
        });

        final connectivity = StreamController<bool>();
        final reports = <OfflineReplayReport>[];
        final sync = OfflineSyncManager(
          client: _client(mock, store),
          onlineStream: connectivity.stream,
          onReport: reports.add,
          fetchSteps: [
            () async {
              log.add('fetch a');
              return true;
            },
            () async {
              log.add('fetch b');
              return true;
            },
          ],
        );
        addTearDown(() async {
          await sync.dispose();
          await connectivity.close();
        });

        sync.start();
        connectivity
          ..add(true)
          ..add(true);
        await sync.syncNow();
        await pumpEventQueue();

        expect(log, ['upload', 'fetch a', 'fetch b']);
        expect(reports, hasLength(1));
      },
    );

    _fakeTimeTest(
      'are skipped while uploads are still queued, then run on the retry',
      () async {
        final store = InMemoryOfflineQueueStore();
        await store.enqueue(queued('flaky'));
        var sends = 0;
        final mock = MockAdapter();
        mock.onRequest('POST', RegExp(r'/flaky$'), (_) async {
          if (++sends == 1) throw const NetworkError('dropped');
          return AdapterResponse(
            statusCode: 200,
            headers: const {'content-type': 'application/json'},
            bodyBytes: _b('{}'),
          );
        });

        var fetches = 0;
        final connectivity = StreamController<bool>();
        final sync = OfflineSyncManager(
          client: _client(mock, store),
          onlineStream: connectivity.stream,
          retryDelay: const Duration(milliseconds: 50),
          fetchSteps: [() async => ++fetches > 0],
        );
        addTearDown(() async {
          await sync.dispose();
          await connectivity.close();
        });

        sync.start();
        connectivity.add(true);
        await pumpEventQueue();
        expect(fetches, 0, reason: 'a write is still queued');

        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(fetches, 1);
      },
    );

    _fakeTimeTest(
      'a failing or throwing step stops the sequence and is retried',
      () async {
        final log = <String>[];
        var calls = 0;
        final connectivity = StreamController<bool>();
        final sync = OfflineSyncManager(
          client: _client(MockAdapter(), InMemoryOfflineQueueStore()),
          onlineStream: connectivity.stream,
          retryDelay: const Duration(milliseconds: 50),
          fetchSteps: [
            () async {
              log.add('a');
              switch (++calls) {
                case 1:
                  return false;
                case 2:
                  throw StateError('boom');
              }
              return true;
            },
            () async {
              log.add('b');
              return true;
            },
          ],
        );
        addTearDown(() async {
          await sync.dispose();
          await connectivity.close();
        });

        sync.start();
        connectivity.add(true);
        await pumpEventQueue();
        expect(log, ['a']);

        await Future<void>.delayed(const Duration(milliseconds: 400));
        expect(log, ['a', 'a', 'a', 'b']);
      },
    );
  });

  group('OfflineSyncManager.runOnce (background task, no start/stream)', () {
    test('uploads, fetches, and reports whether work is left', () async {
      final store = InMemoryOfflineQueueStore();
      await store.enqueue(
        QueuedRequest(
          id: 'save',
          method: 'POST',
          endpoint: 'save',
          headers: const {},
          createdAt: DateTime(2024),
        ),
      );
      var online = false;
      final log = <String>[];
      final mock = MockAdapter();
      mock.onRequest('POST', RegExp(r'/save$'), (_) async {
        if (!online) throw const NetworkError('dropped');
        log.add('upload');
        return AdapterResponse(
          statusCode: 200,
          headers: const {'content-type': 'application/json'},
          bodyBytes: _b('{}'),
        );
      });
      final sync = OfflineSyncManager(
        client: _client(mock, store),
        fetchSteps: [
          () async {
            log.add('fetch');
            return true;
          },
        ],
      );
      addTearDown(sync.dispose);

      expect(await sync.runOnce(), isFalse, reason: 'upload still queued');
      expect(log, isEmpty);

      online = true;
      expect(await sync.runOnce(), isTrue);
      expect(log, ['upload', 'fetch']);

      await sync.dispose();
      expect(await sync.runOnce(), isFalse);
    });
  });

  group('terminated app: a cold start drains what an earlier run queued', () {
    test(
      'runOnce on a reopened Hive box uploads in order, then fetches',
      () async {
        final dir = await Directory.systemTemp.createTemp('offline_cold');
        Hive.init(dir.path);
        addTearDown(() async {
          await Hive.close();
          await dir.delete(recursive: true);
        });

        // Session 1: the app queues two writes while offline, then is killed.
        var box = await Hive.openBox<String>('cold_queue');
        final offline = MockAdapter()
          ..onRequest(
            'POST',
            RegExp(r'.*'),
            (_) async => throw const NetworkError('offline'),
          );
        final first = ApiClient(
          ApiClientConfig.test(
            baseUrl: 'https://api.example.com',
            adapter: offline,
            offlineQueue: OfflineQueueInterceptor(
              store: HiveOfflineQueueStore(box),
              priorityOf: (req) => req.endpoint == 'order' ? 10 : 0,
            ),
          ),
        );
        await first.post<dynamic>('item', {'n': 1});
        await first.post<dynamic>('order', {'n': 2});
        await box.close();

        // Session 2: a background task with nothing but the persisted box.
        box = await Hive.openBox<String>('cold_queue');
        final log = <String>[];
        final online = MockAdapter()
          ..onRequest('POST', RegExp(r'.*'), (req) async {
            log.add('upload ${req.url.pathSegments.last}');
            return AdapterResponse(
              statusCode: 200,
              headers: const {'content-type': 'application/json'},
              bodyBytes: _b('{}'),
            );
          });
        final store = HiveOfflineQueueStore(box);
        final sync = OfflineSyncManager(
          client: _client(online, store),
          haltOnFailure: true,
          fetchSteps: [
            () async {
              log.add('fetch');
              return true;
            },
          ],
        );

        expect(await sync.runOnce(), isTrue);
        expect(log, ['upload order', 'upload item', 'fetch']);
        expect(await store.length, 0);
        await sync.dispose();
      },
    );
  });

  group('OfflineSyncManager haltOnFailure', () {
    test('stops at the first re-enqueued request', () async {
      final store = InMemoryOfflineQueueStore();
      for (final (i, id) in ['parent', 'child', 'grandchild'].indexed) {
        await store.enqueue(
          QueuedRequest(
            id: id,
            method: 'POST',
            endpoint: id,
            headers: const {},
            createdAt: DateTime(2024, 1, 1 + i),
          ),
        );
      }
      final sent = <String>[];
      var online = false;
      final mock = MockAdapter();
      mock.onRequest('POST', RegExp(r'.*'), (req) async {
        sent.add(req.url.pathSegments.last);
        if (!online) throw const NetworkError('dropped');
        return AdapterResponse(
          statusCode: 200,
          headers: const {'content-type': 'application/json'},
          bodyBytes: _b('{}'),
        );
      });
      final replayer = OfflineSyncManager(
        client: _client(mock, store),
        haltOnFailure: true,
      );

      final first = await replayer.replay();
      expect(sent, ['parent'], reason: 'nothing jumps ahead of parent');
      expect(first.reEnqueued, 1);
      expect(await store.length, 3, reason: 'the tail stays queued');

      online = true;
      sent.clear();
      final second = await replayer.replay();
      expect(sent, ['parent', 'child', 'grandchild']);
      expect(second.succeeded, 3);
    });
  });

  // Ported from the removed OfflineAutoReplay to its replacement.
  group('OfflineSyncManager connectivity', () {
    test('replays when connectivity emits online', () async {
      final store = InMemoryOfflineQueueStore();
      await store.enqueue(
        QueuedRequest(
          id: 'q1',
          method: 'POST',
          endpoint: '/save',
          headers: const {},
          createdAt: DateTime(2024),
        ),
      );
      final mock = MockAdapter()
        ..on('POST', RegExp(r'/save$'), statusCode: 200, body: {'ok': true});

      final reports = <OfflineReplayReport>[];
      final conn = StreamController<bool>();
      final auto = OfflineSyncManager(
        client: _client(mock, store),
        onlineStream: conn.stream,
        onReport: reports.add,
      );
      auto.start();

      conn.add(false); // offline: no replay
      await Future<void>.delayed(Duration.zero);
      expect(reports, isEmpty);

      conn.add(true); // online: replay
      // Let the async trigger complete.
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(reports, hasLength(1));
      expect(reports.first.succeeded, 1);
      expect(await store.length, 0);

      await auto.dispose();
      await conn.close();
    });
  });

  group('OfflineSyncManager 2.0 wiring', () {
    test('throws a StateError on a client without an offlineQueue', () {
      final client = ApiClient(
        ApiClientConfig.test(
          baseUrl: 'https://api.example.com',
          adapter: MockAdapter(),
        ),
      );
      expect(
        () => OfflineSyncManager(client: client),
        throwsA(isA<StateError>()),
      );
    });

    test(
      'a dead-lettered mutate write is rolled back before onOutcome',
      () async {
        final store = InMemoryOfflineQueueStore();
        var reachable = false;
        final mock = MockAdapter();
        mock.onRequest('POST', RegExp(r'/todos$'), (_) async {
          if (!reachable) throw const NetworkError('offline');
          return AdapterResponse(
            statusCode: 422,
            headers: const {'content-type': 'application/json'},
            bodyBytes: _b('{"message":"invalid"}'),
          );
        });
        final client = _client(mock, store);
        final log = <String>[];
        final mutations = OfflineMutations(client: client);
        await mutations.mutate<dynamic>(
          'POST',
          'todos',
          {'title': 'x'},
          apply: () async => log.add('apply'),
          rollback: () async => log.add('rollback'),
        );
        expect(await store.length, 1);

        reachable = true;
        final sync = OfflineSyncManager(
          client: client,
          onOutcome: (request, outcome) => log.add('onOutcome ${outcome.name}'),
        );
        addTearDown(sync.dispose);
        final report = await sync.replay();

        expect(report.deadLettered, 1);
        expect(log, ['apply', 'rollback', 'onOutcome deadLettered']);
        expect(await store.length, 0);
      },
    );

    test('a replayed mutate write that succeeds is not rolled back', () async {
      final store = InMemoryOfflineQueueStore();
      var online = false;
      final mock = MockAdapter();
      mock.onRequest('POST', RegExp(r'/todos$'), (_) async {
        if (!online) throw const NetworkError('offline');
        return AdapterResponse(
          statusCode: 201,
          headers: const {'content-type': 'application/json'},
          bodyBytes: _b('{}'),
        );
      });
      final client = _client(mock, store);
      var rolledBack = 0;
      await OfflineMutations(client: client).mutate<dynamic>('POST', 'todos', {
        'title': 'x',
      }, rollback: () async => rolledBack++);

      online = true;
      final sync = OfflineSyncManager(client: client);
      addTearDown(sync.dispose);
      expect((await sync.replay()).succeeded, 1);
      expect(rolledBack, 0);
    });

    test('concurrent syncNow calls share one pass', () async {
      final store = InMemoryOfflineQueueStore();
      await store.enqueue(
        QueuedRequest(
          id: 'once',
          method: 'POST',
          endpoint: 'once',
          headers: const {},
          createdAt: DateTime(2024),
        ),
      );
      var sends = 0;
      final gate = Completer<void>();
      final mock = MockAdapter();
      mock.onRequest('POST', RegExp(r'/once$'), (_) async {
        sends++;
        await gate.future;
        return AdapterResponse(
          statusCode: 200,
          headers: const {'content-type': 'application/json'},
          bodyBytes: _b('{}'),
        );
      });
      final reports = <OfflineReplayReport>[];
      final sync = OfflineSyncManager(
        client: _client(mock, store),
        onReport: reports.add,
      );
      addTearDown(sync.dispose);

      final a = sync.syncNow();
      final b = sync.syncNow();
      final c = sync.runOnce();
      gate.complete();
      final ra = await a;
      final rb = await b;

      expect(identical(ra, rb), isTrue, reason: 'one pass, one report');
      expect(await c, isTrue);
      expect(sends, 1);
      expect(reports, hasLength(1));
      expect(ra!.succeeded, 1);
    });
  });
}
