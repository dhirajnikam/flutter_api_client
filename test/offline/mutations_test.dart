import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_api_client/flutter_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/offline.dart';

/// A trivial local "store" the optimistic callbacks mutate, standing in for a
/// real Hive/Isar/Bloc-backed model.
class _FakeLocalDb {
  final Map<String, Object?> rows = {};
}

/// Builds a JSON [AdapterResponse] for dynamic mock responders.
AdapterResponse _json(int statusCode, Object? body) => AdapterResponse(
  statusCode: statusCode,
  headers: const {'content-type': 'application/json'},
  bodyBytes: Uint8List.fromList(utf8.encode(jsonEncode(body))),
);

ApiClient _client(MockAdapter mock, [OfflineQueueStore? store]) => ApiClient(
  ApiClientConfig.test(
    baseUrl: 'https://api.example.com',
    adapter: mock,
    offlineQueue: OfflineQueueInterceptor(
      store: store ?? InMemoryOfflineQueueStore(),
    ),
  ),
);

ApiClient _offline(OfflineQueueStore store) => _client(
  MockAdapter()..onRequest('POST', RegExp(r'/todos$'), (_) async {
    throw const NetworkError('offline');
  }),
  store,
);

/// Peekable store whose [enqueue] always throws.
class _ThrowingStore extends InMemoryOfflineQueueStore {
  @override
  Future<void> enqueue(QueuedRequest request) async =>
      throw StateError('disk full');
}

void main() {
  group('OfflineMutations optimistic apply/rollback', () {
    test('applies locally and returns Success when online', () async {
      final db = _FakeLocalDb();
      final mock = MockAdapter()
        ..on('POST', RegExp(r'/todos$'), statusCode: 201, body: {'id': 't1'});
      final store = InMemoryOfflineQueueStore();
      final mutations = OfflineMutations(client: _client(mock, store));

      final result = await mutations.mutate<dynamic>(
        'POST',
        'todos',
        {'title': 'buy milk'},
        apply: () async => db.rows['t1'] = 'buy milk',
        rollback: () async => db.rows.remove('t1'),
      );

      expect(result.isSuccess, true);
      expect(db.rows['t1'], 'buy milk'); // kept
      expect(await store.length, 0); // nothing queued
    });

    test(
      'queues the request and keeps optimistic state when offline',
      () async {
        final db = _FakeLocalDb();
        final mock = MockAdapter();
        mock.onRequest('POST', RegExp(r'/todos$'), (_) async {
          throw const NetworkError('offline');
        });
        final store = InMemoryOfflineQueueStore();
        final mutations = OfflineMutations(client: _client(mock, store));

        final result = await mutations.mutate<dynamic>(
          'POST',
          'todos',
          {'title': 'buy milk'},
          priority: 5,
          apply: () async => db.rows['t1'] = 'buy milk',
          rollback: () async => db.rows.remove('t1'),
        );

        expect(result.isFailure, true);
        expect(result.error, isA<NetworkError>());
        expect(db.rows['t1'], 'buy milk'); // optimistic state kept
        expect(await store.length, 1);
        final queued = await store.peekAll();
        expect(queued.first.priority, 5);
        expect(queued.first.endpoint, 'todos');
      },
    );

    test(
      'rolls back immediately when the server rejects (non-transient)',
      () async {
        final db = _FakeLocalDb();
        final mock = MockAdapter()
          ..on('POST', RegExp(r'/todos$'), statusCode: 422, body: {'e': 'bad'});
        final store = InMemoryOfflineQueueStore();
        final mutations = OfflineMutations(client: _client(mock, store));

        final result = await mutations.mutate<dynamic>(
          'POST',
          'todos',
          {'title': ''},
          apply: () async => db.rows['t1'] = 'x',
          rollback: () async => db.rows.remove('t1'),
        );

        expect(result.isFailure, true);
        expect(db.rows.containsKey('t1'), false); // rolled back
        expect(await store.length, 0); // not queued
      },
    );

    test('does not persist the Authorization header', () async {
      final mock = MockAdapter();
      mock.onRequest('PUT', RegExp(r'/todos/1$'), (_) async {
        throw const NetworkError('offline');
      });
      final store = InMemoryOfflineQueueStore();
      final client = ApiClient(
        ApiClientConfig(
          baseUrl: 'https://api.example.com',
          adapter: mock,
          tokenStorage: MemoryTokenStorage(accessToken: 'jwt'),
          offlineQueue: OfflineQueueInterceptor(store: store),
        ),
      );
      final mutations = OfflineMutations(client: client);

      await mutations.mutate<dynamic>('PUT', 'todos/1', {
        'done': true,
      }, options: const RequestOptions(headers: {'x-tenant': 'a'}));

      final queued = await store.peekAll();
      expect(queued.first.headers.containsKey('Authorization'), false);
      expect(queued.first.headers['x-tenant'], 'a');
    });

    // mutate() sends through the client's own offline queue: one capture
    // point, so a write is queued once and onQueued sees it.
    test('queues a failed write once, through the interceptor', () async {
      final store = InMemoryOfflineQueueStore();
      final seen = <QueuedRequest>[];
      final mock = MockAdapter()
        ..onRequest('POST', RegExp(r'/todos$'), (_) async {
          throw const NetworkError('offline');
        });
      final client = ApiClient(
        ApiClientConfig.test(
          baseUrl: 'https://api.example.com',
          adapter: mock,
          offlineQueue: OfflineQueueInterceptor(
            store: store,
            onQueued: seen.add,
          ),
        ),
      );

      await OfflineMutations(
        client: client,
      ).mutate<dynamic>('POST', 'todos', const {'t': 1});

      expect(await store.length, 1);
      expect(seen, hasLength(1));
      expect(seen.single.id, (await store.peekAll()).single.id);
    });

    test('never marks the caller\'s own options as outbox-owned', () async {
      final mock = MockAdapter()
        ..onRequest('POST', RegExp(r'/todos$'), (_) async {
          throw const NetworkError('offline');
        });
      final store = InMemoryOfflineQueueStore();
      final seen = <QueuedRequest>[];
      final client = ApiClient(
        ApiClientConfig.test(
          baseUrl: 'https://api.example.com',
          adapter: mock,
          offlineQueue: OfflineQueueInterceptor(
            store: store,
            // Online: only the mutate() write ignores this probe.
            isOnline: () async => true,
            onQueued: seen.add,
          ),
        ),
      );
      // Not const: a const instance would be shared anyway.
      final options = RequestOptions(headers: Map.of({'x-n': '1'}));

      await OfflineMutations(
        client: client,
      ).mutate<dynamic>('POST', 'todos', const {'t': 1}, options: options);
      await client.post<dynamic>('todos', const {'t': 2}, options: options);

      final mutateOnly = [
        {'t': 1},
      ];
      expect(
        seen.map((r) => r.body),
        mutateOnly,
        reason: 'a plain write with the same options is not tagged as mutate',
      );
    });

    test('queues extraHeaders and never an x-fac-* header', () async {
      final mock = MockAdapter()
        ..onRequest('POST', RegExp(r'/todos$'), (_) async {
          throw const NetworkError('offline');
        });
      final store = InMemoryOfflineQueueStore();
      await OfflineMutations(client: _client(mock, store)).mutate<dynamic>(
        'POST',
        'todos',
        const {'t': 1},
        options: const RequestOptions(
          headers: {'x-tenant': 'a', 'X-Fac-Spoof': '1'},
          extraHeaders: {'x-extra': 'b'},
        ),
      );
      final q = (await store.peekAll()).single;
      // The resolved headers: the client's defaults plus the caller's.
      expect(q.headers, {
        'Accept': 'application/json',
        'Accept-Language': 'en',
        'Content-Type': 'application/json',
        'x-extra': 'b',
        'x-tenant': 'a',
      });
    });

    test('rejects an unsupported method before applying', () async {
      var applied = false;
      final mutations = OfflineMutations(client: _client(MockAdapter()));
      await expectLater(
        mutations.mutate<dynamic>(
          'GET',
          'todos',
          null,
          apply: () async => applied = true,
        ),
        throwsArgumentError,
      );
      expect(applied, isFalse);
    });

    test('rejects unsupported methods', () async {
      final mutations = OfflineMutations(client: _client(MockAdapter()));
      expect(
        () => mutations.mutate<dynamic>('GET', 'todos', null),
        throwsArgumentError,
      );
    });
  });

  group('OfflineMutations + sync manager rollback on dead-letter', () {
    test('rollback fires when a queued mutation is dead-lettered', () async {
      final db = _FakeLocalDb()..rows['t1'] = 'pending';
      final store = InMemoryOfflineQueueStore();

      // First send is offline (queues); replay hits a 400 -> dead-letter.
      var call = 0;
      final mock = MockAdapter();
      mock.onRequest('POST', RegExp(r'/todos$'), (_) async {
        call++;
        if (call == 1) throw const NetworkError('offline');
        return _json(400, {'e': 'nope'});
      });
      final mutations = OfflineMutations(client: _client(mock, store));

      await mutations.mutate<dynamic>(
        'POST',
        'todos',
        {'title': 'x'},
        apply: () async => db.rows['t1'] = 'pending',
        rollback: () async => db.rows.remove('t1'),
      );
      expect(db.rows['t1'], 'pending'); // still optimistic

      final report = await OfflineSyncManager(
        client: mutations.client,
      ).replay();
      expect(report.deadLettered, 1);
      expect(db.rows.containsKey('t1'), false); // rolled back on dead-letter
    });

    test('rollback does NOT fire on successful replay', () async {
      final db = _FakeLocalDb()..rows['t1'] = 'pending';
      final store = InMemoryOfflineQueueStore();
      var call = 0;
      final mock = MockAdapter();
      mock.onRequest('POST', RegExp(r'/todos$'), (_) async {
        call++;
        if (call == 1) throw const NetworkError('offline');
        return _json(200, {'id': 't1'});
      });
      final mutations = OfflineMutations(client: _client(mock, store));

      await mutations.mutate<dynamic>(
        'POST',
        'todos',
        {'title': 'x'},
        apply: () async => db.rows['t1'] = 'pending',
        rollback: () async => db.rows.remove('t1'),
      );

      final report = await OfflineSyncManager(
        client: mutations.client,
      ).replay();
      expect(report.succeeded, 1);
      expect(db.rows['t1'], 'pending'); // committed, not rolled back
    });
  });

  group('OfflineMutations 2.0: capture through the client', () {
    test('captures from the resolved request', () async {
      final store = InMemoryOfflineQueueStore();
      final mock = MockAdapter()
        ..onRequest('PUT', RegExp(r'/todos/1$'), (_) async {
          throw const NetworkError('offline');
        });
      final client = ApiClient(
        ApiClientConfig(
          baseUrl: 'https://api.example.com',
          adapter: mock,
          extraHeaders: const {'x-app': 'demo'},
          tokenStorage: MemoryTokenStorage(accessToken: 'secret'),
          authHeaderName: 'X-Api-Key',
          offlineQueue: OfflineQueueInterceptor(store: store),
        ),
      );

      await OfflineMutations(
        client: client,
      ).mutate<dynamic>('PUT', 'todos/1', const {'done': true});

      // The credential really was sent, under the configured name.
      expect(mock.received.single.headers['X-Api-Key'], contains('secret'));
      final q = (await store.peekAll()).single;
      expect(q.baseUrlOverride, 'https://api.example.com');
      expect(q.headers['x-app'], 'demo');
      expect(q.headers['Accept'], isNotNull);
      final names = q.headers.keys.map((k) => k.toLowerCase());
      expect(names, isNot(contains('x-api-key')));
      expect(q.headers.values, isNot(contains(contains('secret'))));
    });

    test('throws StateError without an offlineQueue; apply not run', () async {
      var applied = false;
      final client = ApiClient(
        ApiClientConfig.test(
          baseUrl: 'https://api.example.com',
          adapter: MockAdapter(),
        ),
      );
      await expectLater(
        OfflineMutations(client: client).mutate<dynamic>(
          'POST',
          'todos',
          null,
          apply: () async => applied = true,
        ),
        throwsStateError,
      );
      expect(applied, isFalse);
    });

    test('ignores the isOnline probe and the methods filter', () async {
      final store = InMemoryOfflineQueueStore();
      final mock = MockAdapter()
        ..onRequest('DELETE', RegExp(r'/todos/1$'), (_) async {
          throw const NetworkError('offline');
        });
      final client = ApiClient(
        ApiClientConfig.test(
          baseUrl: 'https://api.example.com',
          adapter: mock,
          offlineQueue: OfflineQueueInterceptor(
            store: store,
            methods: const {'POST'},
            isOnline: () async => true,
          ),
        ),
      );

      await OfflineMutations(
        client: client,
      ).mutate<dynamic>('DELETE', 'todos/1', null);
      await client.delete<dynamic>('todos/1');

      final queued = await store.peekAll();
      expect(queued, hasLength(1), reason: 'only the mutate() write');
      expect(queued.single.method, 'DELETE');
      expect(queued.single.body, isNull);
    });

    test('priority and replaySafety land on the record', () async {
      final store = InMemoryOfflineQueueStore();
      final client = ApiClient(
        ApiClientConfig.test(
          baseUrl: 'https://api.example.com',
          adapter: MockAdapter()
            ..onRequest('POST', RegExp(r'/todos$'), (_) async {
              throw const NetworkError('offline');
            }),
          offlineQueue: OfflineQueueInterceptor(
            store: store,
            priorityOf: (_) => 1,
            replaySafetyOf: (_) => ReplaySafety.atLeastOnce,
          ),
        ),
      );

      await OfflineMutations(client: client).mutate<dynamic>(
        'POST',
        'todos',
        const {'t': 1},
        priority: 9,
        replaySafety: ReplaySafety.atMostOnce,
      );

      final q = (await store.peekAll()).single;
      expect(q.priority, 9);
      expect(q.replaySafety, ReplaySafety.atMostOnce);
    });

    test('a store that fails to persist rolls back at once', () async {
      final store = _ThrowingStore();
      var rolledBack = 0;
      final client = _offline(store);

      final result = await OfflineMutations(client: client).mutate<dynamic>(
        'POST',
        'todos',
        const {'t': 1},
        rollback: () async => rolledBack++,
      );

      expect(result.error, isA<NetworkError>());
      expect(rolledBack, 1);
      expect(await store.length, 0);

      // Nothing was registered: a later replay has no rollback to run.
      final report = await OfflineSyncManager(client: client).replay();
      expect(report.total, 0);
      expect(rolledBack, 1);
    });
  });
}
