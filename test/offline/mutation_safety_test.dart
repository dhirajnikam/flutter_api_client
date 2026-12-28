import 'package:flutter_api_client/flutter_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

class _FullStore extends InMemoryOfflineQueueStore {
  late QueuedRequest rejected;
  @override
  Future<void> enqueue(QueuedRequest request) async {
    rejected = request;
    throw StateError('disk full');
  }
}

ApiClient _offline({String? session}) => ApiClient(ApiClientConfig(
      baseUrl: 'https://example.test',
      sessionId: () => session,
      adapter: MockAdapter()
        ..onRequest('PUT', RegExp('.*'), (_) async {
          throw const NetworkError('offline');
        }),
    ));

void main() {
  test('failed persistence compensates once and unregisters rollback',
      () async {
    final store = _FullStore();
    final mutations = OfflineMutations(client: _offline(), store: store);
    var count = 0;
    await expectLater(
        mutations.mutate<dynamic>('PUT', 'todos/1', {'done': true},
            apply: () async => count++, rollback: () async => count--),
        throwsStateError);
    expect(count, 0);
    await mutations.handleOutcome(store.rejected, ReplayOutcome.deadLettered);
    expect(count, 0);
  });

  test('a per-request credential cannot create unbound work', () async {
    final store = InMemoryOfflineQueueStore();
    final mutations = OfflineMutations(client: _offline(), store: store);
    await mutations.mutate<dynamic>('PUT', 'todos/1', null,
        options: const RequestOptions(headers: {'Cookie': 'secret'}));
    expect(await store.length, 0);
  });

  test('credential headers are omitted and secret payloads never queued',
      () async {
    final store = InMemoryOfflineQueueStore();
    final mutations =
        OfflineMutations(client: _offline(session: 'one'), store: store);
    await mutations.mutate<dynamic>('PUT', 'todos/1', {'done': true},
        options: const RequestOptions(headers: {
          'Cookie': 'secret',
          'Proxy-Authorization': 'secret',
          'X-API-Key': 'secret',
          'X-Tenant': 'a',
        }));
    expect((await store.drain()).single.headers, {'X-Tenant': 'a'});
    await mutations.mutate<dynamic>('PUT', 'todos/1', {
      'a': [
        {'refreshToken': 'secret'}
      ]
    });
    await mutations.mutate<dynamic>('PUT', 'todos/1?api_key=secret', null);
    await mutations.mutate<dynamic>('PUT', 'todos/1', null,
        options:
            const RequestOptions(queryParameters: {'access-token': 'secret'}));
    expect(await store.length, 0);
  });

  test('transaction callback owns persistence and survives manager restart',
      () async {
    final adapter = MockAdapter()
      ..on('PUT', RegExp('.*'), statusCode: 200, body: {});
    final client = ApiClient(ApiClientConfig(
      baseUrl: 'https://example.test',
      adapter: adapter,
      sessionId: () => 'generation-A',
    ));
    final store = InMemoryOfflineQueueStore();
    final mutations = OfflineMutations(client: client, store: store);
    late Map<String, Object?> persisted;
    final record = await mutations.enqueueAtomically(
        'PUT', 'todos/1', {'done': true}, commit: (request) async {
      persisted = request.toJson();
    });
    expect(record.sessionId, 'generation-A');
    expect(record.baseUrlOverride, client.baseUrl);
    expect(await store.length, 0);
    expect(adapter.received, isEmpty);
    final reopened = InMemoryOfflineQueueStore();
    await reopened.enqueue(QueuedRequest.fromJson(persisted));
    final report = await OfflineMutations(client: client, store: reopened)
        .buildReplayer()
        .replay();
    expect(report.succeeded, 1);
    expect(adapter.received, hasLength(1));
  });

  test('unsafe records never reach transaction and failed commit never sends',
      () async {
    final store = InMemoryOfflineQueueStore();
    final mutations = OfflineMutations(client: _offline(), store: store);
    var calls = 0;
    Future<void> commit(QueuedRequest request) async {
      calls++;
      throw StateError('transaction aborted');
    }

    await expectLater(
        mutations.enqueueAtomically('PUT', 'todos/1', {'password': 'secret'},
            commit: commit),
        throwsStateError);
    expect(calls, 0);
    await expectLater(
        mutations.enqueueAtomically('PUT', 'todos/1', {'done': true},
            commit: commit),
        throwsStateError);
    expect(calls, 1);
    expect(await store.length, 0);
  });

  test('account switch during apply compensates before transport', () async {
    var generation = 'A';
    final adapter = MockAdapter();
    final client = ApiClient(ApiClientConfig(
        baseUrl: 'https://example.test',
        adapter: adapter,
        sessionId: () => generation));
    final store = InMemoryOfflineQueueStore();
    final mutations = OfflineMutations(client: client, store: store);
    var undone = false;
    final result = await mutations.mutate<dynamic>('PUT', 'todos/1', {},
        apply: () async => generation = 'B',
        rollback: () async => undone = true);
    expect(result.error, isA<CancelError>());
    expect(undone, isTrue);
    expect(adapter.received, isEmpty);
    expect(await store.length, 0);
  });

  test('POST after response loss needs a stable key to queue by default',
      () async {
    final adapter = MockAdapter()
      ..onRequest('POST', RegExp('.*'), (_) async {
        throw const TimeoutError('response lost');
      });
    final client = ApiClient(
        ApiClientConfig(baseUrl: 'https://example.test', adapter: adapter));
    final store = InMemoryOfflineQueueStore();
    final mutations = OfflineMutations(client: client, store: store);
    var undone = 0;
    await mutations.mutate<dynamic>('POST', 'todos', {},
        rollback: () async => undone++);
    expect(undone, 1);
    expect(await store.length, 0);
    await mutations.mutate<dynamic>('POST', 'todos', {},
        options:
            const RequestOptions(headers: {'idempotency-key': 'operation-A'}),
        rollback: () async => undone++);
    expect(undone, 1);
    expect((await store.peekAll()).single.headers['idempotency-key'],
        'operation-A');
    expect(adapter.received, hasLength(2));
  });

  test(
      'auth without session cannot enqueue and configured credentials are stripped',
      () async {
    String? generation;
    final adapter = MockAdapter()
      ..onRequest('PUT', RegExp('.*'), (_) async {
        throw const NetworkError('offline');
      });
    final client = ApiClient(ApiClientConfig(
        baseUrl: 'https://example.test',
        adapter: adapter,
        tokenStorage: MemoryTokenStorage(accessToken: 'token'),
        sessionId: () => generation,
        authHeaderName: 'X-Private'));
    final store = InMemoryOfflineQueueStore();
    final mutations = OfflineMutations(client: client, store: store);
    await mutations.mutate<dynamic>('PUT', 'todos/1', {});
    expect(await store.length, 0);
    generation = 'A';
    await mutations.mutate<dynamic>('PUT', 'todos/1', {},
        options: const RequestOptions(headers: {'x-private': 'secret'}));
    expect((await store.peekAll()).single.headers, isEmpty);
  });
}
