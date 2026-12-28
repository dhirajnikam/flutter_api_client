import 'package:flutter_api_client/flutter_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final method in ['POST', 'PATCH']) {
    for (final failure in const [
      NetworkError('response lost'),
      TimeoutError('late response')
    ]) {
      test(
          'unkeyed $method with ${failure.runtimeType} is never queued after possible delivery',
          () async {
        final store = InMemoryOfflineQueueStore();
        var writes = 0;
        final adapter = MockAdapter()
          ..onRequest(method, RegExp(r'/write$'), (_) async {
            writes++;
            throw failure;
          });
        final client = ApiClient(ApiClientConfig.test(
          baseUrl: 'https://example.test',
          adapter: adapter,
          interceptors: [
            RetryInterceptor(policy: RetryPolicy()),
            OfflineQueueInterceptor(store: store)
          ],
        ));
        final result = method == 'POST'
            ? await client.post<dynamic>('write', {})
            : await client.patch<dynamic>('write', {});
        expect(result.error, same(failure));
        expect(writes, 1);
        expect(await store.length, 0);
      });
    }
  }

  test('atMostOnce replay overrides a client-wide POST retry policy', () async {
    final store = InMemoryOfflineQueueStore();
    await store.enqueue(QueuedRequest(
      id: 'create',
      endpoint: 'write',
      method: 'POST',
      headers: const {},
      body: const {'quantity': 1},
      createdAt: DateTime.now(),
      replaySafety: ReplaySafety.atMostOnce,
    ));
    var sends = 0;
    final adapter = MockAdapter()
      ..onRequest('POST', RegExp(r'/write$'), (_) async {
        sends++;
        throw const NetworkError('response lost');
      });
    final client = ApiClient(ApiClientConfig.test(
      baseUrl: 'https://example.test',
      adapter: adapter,
      interceptors: [
        RetryInterceptor(
            policy: RetryPolicy(
          safeMethods: const {'POST'},
          baseDelay: Duration.zero,
        ))
      ],
    ));
    final report =
        await OfflineQueueReplayer(store: store, client: client).replay();
    expect(report.deadLettered, 1);
    expect(sends, 1);
  });

  test('a nonempty idempotency key survives ambiguous POST capture', () async {
    final store = InMemoryOfflineQueueStore();
    final adapter = MockAdapter()
      ..onRequest('POST', RegExp(r'/write$'),
          (_) async => throw const NetworkError('lost'));
    final client = ApiClient(ApiClientConfig.test(
      baseUrl: 'https://example.test',
      adapter: adapter,
      interceptors: [OfflineQueueInterceptor(store: store)],
    ));
    await client.post<dynamic>('write', {},
        options: const RequestOptions(
          headers: {'idempotency-key': 'order-123'},
        ));
    final item = (await store.peekAll()).single;
    expect(item.replaySafety, ReplaySafety.atLeastOnce);
    expect(item.headers['idempotency-key'], 'order-123');
  });
}
