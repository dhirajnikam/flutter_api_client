import 'dart:async';
import 'dart:io';

import 'package:flutter_api_client/flutter_api_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';

QueuedRequest _record({ReplaySafety safety = ReplaySafety.atLeastOnce}) =>
    QueuedRequest(
      id: 'pending',
      method: 'PUT',
      endpoint: '/item',
      headers: const {},
      createdAt: DateTime.utc(2025),
      replaySafety: safety,
    );

ApiClient _client(MockAdapter adapter) => ApiClient(
      ApiClientConfig.test(baseUrl: 'https://test.invalid', adapter: adapter),
    );

class _FullStore extends InMemoryOfflineQueueStore {
  bool full = false;
  @override
  Future<void> enqueue(QueuedRequest request) {
    if (full) throw StateError('disk full');
    return super.enqueue(request);
  }
}

void main() {
  test('separate replayers cannot send the same snapshot twice', () async {
    final store = InMemoryOfflineQueueStore();
    await store.enqueue(_record());
    final mock = MockAdapter()
      ..on('PUT', RegExp('/item'), statusCode: 200, body: {});
    await Future.wait([
      for (var i = 0; i < 2; i++)
        OfflineQueueReplayer(store: store, client: _client(mock)).replay(),
    ]);
    expect(mock.received, hasLength(1));
  });

  for (final status in [429, 503]) {
    test('HTTP $status survives until retry exhaustion', () async {
      final store = InMemoryOfflineQueueStore();
      await store.enqueue(_record());
      final mock = MockAdapter()
        ..on('PUT', RegExp('/item'), statusCode: status, body: {});
      final replay = OfflineQueueReplayer(
          store: store, client: _client(mock), maxAttempts: 2);
      expect((await replay.replay()).reEnqueued, 1);
      expect((await store.peekAll()).single.attempts, 1);
      expect((await replay.replay()).deadLettered, 1);
      expect(await store.length, 0);
    });
  }

  test('failed replacement leaves original record available', () async {
    final store = _FullStore();
    await store.enqueue(_record());
    store.full = true;
    final mock = MockAdapter()
      ..onRequest('PUT', RegExp('/item'),
          (_) async => throw const NetworkError('offline'));
    await expectLater(
        OfflineQueueReplayer(store: store, client: _client(mock)).replay(),
        throwsStateError);
    expect((await store.peekAll()).single.attempts, 0);
  });

  test('a corrupt Hive key cannot remove a different pending write', () async {
    final dir = await Directory.systemTemp.createTemp('queue-recovery');
    final box = await Hive.openBox<String>('recovery', path: dir.path);
    addTearDown(() async {
      await box.close();
      await dir.delete(recursive: true);
    });
    final store = HiveOfflineQueueStore(box);
    await store.enqueue(_record());
    await box.put('corrupt', box.get('pending')!);
    expect(await store.peekAll(), hasLength(1));
  });

  test('a queued request stays with the session captured before transport',
      () async {
    var owner = 'alice';
    final store = InMemoryOfflineQueueStore();
    final mock = MockAdapter()
      ..onRequest('PUT', RegExp('/item'), (_) async {
        owner = 'bob';
        throw const NetworkError('lost');
      });
    final sender = ApiClient(ApiClientConfig(
      baseUrl: 'https://test.invalid',
      adapter: mock,
      sessionId: () => owner,
      tokenStorage: MemoryTokenStorage(accessToken: 'alice-token'),
      interceptors: [OfflineQueueInterceptor(store: store)],
    ));
    await sender.put<dynamic>('/item', {'value': 1});
    final queued = (await store.peekAll()).single;
    expect(QueuedRequest.fromJson(queued.withAttempt().toJson()).sessionId,
        'alice');
    expect(queued.headers.values.join(), isNot(contains('alice-token')));
    final replayMock = MockAdapter()
      ..on('PUT', RegExp('/item'), statusCode: 200, body: {});
    final replayer = OfflineQueueReplayer(
        store: store,
        client: ApiClient(ApiClientConfig(
          baseUrl: 'https://test.invalid',
          adapter: replayMock,
          sessionId: () => owner,
          tokenStorage: MemoryTokenStorage(accessToken: 'fresh'),
        )));
    expect(await replayer.pendingCount, 0);
    expect((await replayer.replay()).total, 0);
    expect(replayMock.received, isEmpty);
    expect(await store.length, 1);
    owner = 'alice';
    expect((await replayer.replay()).succeeded, 1);
  });

  test('sessionless authenticated clients neither capture nor replay',
      () async {
    final store = InMemoryOfflineQueueStore();
    final mock = MockAdapter()
      ..onRequest('PUT', RegExp('/item'),
          (_) async => throw const NetworkError('offline'));
    final client = ApiClient(ApiClientConfig(
      baseUrl: 'https://test.invalid',
      adapter: mock,
      tokenStorage: MemoryTokenStorage(accessToken: 'token'),
      interceptors: [OfflineQueueInterceptor(store: store)],
    ));
    await client.put<dynamic>('/item', {'value': 1});
    expect(await store.length, 0);
    await store.enqueue(_record());
    expect(
        (await OfflineQueueReplayer(store: store, client: client).replay())
            .total,
        0);
    expect(mock.received, hasLength(1));
  });

  test('legacy ambiguous POST waits for manual reconciliation', () async {
    final legacy = _record().toJson()
      ..remove('queueVersion')
      ..['method'] = 'POST';
    final store = InMemoryOfflineQueueStore();
    await store.enqueue(QueuedRequest.fromJson(legacy));
    final mock = MockAdapter();
    expect(
        (await OfflineQueueReplayer(store: store, client: _client(mock))
                .replay())
            .total,
        0);
    expect(mock.received, isEmpty);
    expect((await store.peekAll()).single.requiresReconciliation, isTrue);
  });

  test('at-most-once reservation survives restart and overrides client retry',
      () async {
    final dir = await Directory.systemTemp.createTemp('dead-letters');
    var box = await Hive.openBox<String>('letters', path: dir.path);
    addTearDown(() async {
      await box.close();
      await dir.delete(recursive: true);
    });
    final store = HiveOfflineQueueStore(box);
    await store.enqueue(_record(safety: ReplaySafety.atMostOnce));
    var reserved = false;
    final mock = MockAdapter()
      ..onRequest('PUT', RegExp('/item'), (_) async {
        reserved =
            (await store.deadLetters()).length == 1 && await store.length == 0;
        throw const NetworkError('response lost');
      });
    final client = ApiClient(ApiClientConfig(
      baseUrl: 'https://test.invalid',
      adapter: mock,
      interceptors: [
        RetryInterceptor(
            policy: RetryPolicy(safeMethods: {'PUT'}, baseDelay: Duration.zero))
      ],
    ));
    final report = await OfflineQueueReplayer(
        store: store,
        client: client,
        onDeadLetter: (_, __) => throw StateError('listener failed')).replay();
    expect(reserved, isTrue);
    expect(report.deadLettered, 1);
    expect(mock.received, hasLength(1));
    await box.close();
    box = await Hive.openBox<String>('letters', path: dir.path);
    final reopened = HiveOfflineQueueStore(box);
    expect(await reopened.drain(), isEmpty);
    expect((await reopened.deadLetters()).single.id, 'pending');
    await reopened.remove('pending');
    expect(await reopened.deadLetters(), isEmpty);
  });

  test('automatic replay reports storage failures without dropping the write',
      () async {
    final store = _FullStore();
    await store.enqueue(_record());
    store.full = true;
    final mock = MockAdapter()
      ..onRequest('PUT', RegExp('/item'),
          (_) async => throw const NetworkError('lost'));
    final failure = Completer<Object>();
    final sync = OfflineSyncManager(
      replayOnStart: true,
      replayer: OfflineQueueReplayer(store: store, client: _client(mock)),
      onError: (error, _) => failure.complete(error),
    );
    addTearDown(sync.dispose);
    sync.start();
    expect(await failure.future.timeout(const Duration(seconds: 3)),
        isA<StateError>());
    expect(await store.length, 1);
    await expectLater(sync.syncNow(), throwsStateError);
  });
}
