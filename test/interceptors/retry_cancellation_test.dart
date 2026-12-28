import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_api_client/flutter_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final response in [true, false]) {
    test(
        'cancel during ${response ? 'response' : 'error'} backoff stops retries and queueing',
        () async {
      final store = InMemoryOfflineQueueStore();
      final token = CancelToken();
      final waiting = Completer<void>();
      var sends = 0;
      var queued = 0;
      final adapter = MockAdapter()
        ..onRequest('PUT', RegExp(r'/write$'), (_) async {
          sends++;
          if (!response) throw const NetworkError('lost');
          return AdapterResponse(
              statusCode: 503, headers: const {}, bodyBytes: Uint8List(0));
        });
      final client = ApiClient(ApiClientConfig.test(
        baseUrl: 'https://example.test',
        adapter: adapter,
        interceptors: [
          RetryInterceptor(
              policy: RetryPolicy(
            safeMethods: const {'PUT'},
            useJitter: false,
            backoff: (_) {
              waiting.complete();
              return const Duration(seconds: 10);
            },
          )),
          OfflineQueueInterceptor(store: store, onQueued: (_) => queued++),
        ],
      ));
      final result = client.put<dynamic>('write', {},
          options: RequestOptions(cancelToken: token));
      await waiting.future.timeout(const Duration(seconds: 2));
      token.cancel('stop');
      final failure = await result.timeout(const Duration(seconds: 2));
      expect(failure.error, same(token.error));
      expect(token.listenerCount, 0);
      expect(sends, 1);
      expect(queued, 0);
      expect(await store.length, 0);
    });
  }

  test('a successful retry removes its cancellation listener', () async {
    final token = CancelToken();
    var sends = 0;
    final adapter = MockAdapter()
      ..onRequest('GET', RegExp(r'/read$'), (_) async {
        if (++sends == 1) throw const NetworkError('lost');
        return AdapterResponse(
            statusCode: 204, headers: const {}, bodyBytes: Uint8List(0));
      });
    final client = ApiClient(ApiClientConfig.test(
      baseUrl: 'https://example.test',
      adapter: adapter,
      interceptors: [
        RetryInterceptor(policy: RetryPolicy(baseDelay: Duration.zero))
      ],
    ));
    final result = await client.get<dynamic>('read',
        options: RequestOptions(cancelToken: token));
    expect(result.isSuccess, isTrue);
    expect(sends, 2);
    expect(token.listenerCount, 0);
  });
}
