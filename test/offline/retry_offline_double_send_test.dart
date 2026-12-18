import 'dart:typed_data';

import 'package:flutter_api_client/flutter_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

/// A PUT that fails once (network) and then succeeds, through the interceptors
/// [build] returns. Returns the result and what was left in the offline queue.
Future<(ApiResult<dynamic>, List<QueuedRequest>)> _putFailingOnce(
  List<Interceptor> Function(OfflineQueueStore) build, {
  int thenStatus = 200,
}) async {
  var sends = 0;
  final mock = MockAdapter();
  mock.onRequest('PUT', RegExp(r'/item$'), (_) async {
    if (++sends == 1) throw const NetworkError('flaky');
    return AdapterResponse(
      statusCode: thenStatus,
      headers: const {},
      bodyBytes: Uint8List(0),
    );
  });
  final store = InMemoryOfflineQueueStore();
  final client = ApiClient(
    ApiClientConfig.test(
      baseUrl: 'https://api.example.com',
      adapter: mock,
      interceptors: build(store),
    ),
  );
  final res = await client.put<dynamic>('item', {'v': 1});
  expect(sends, 2);
  return (res, await store.drain());
}

void main() {
  // Default safeMethods are GET/HEAD/OPTIONS; an app opting PUT into retries
  // is what exposes the double send.
  RetryInterceptor retry() => RetryInterceptor(
    policy: RetryPolicy(
      baseDelay: Duration.zero,
      useJitter: false,
      safeMethods: const {'PUT'},
    ),
  );
  var queuedCalls = 0;
  setUp(() => queuedCalls = 0);
  OfflineQueueInterceptor offline(OfflineQueueStore s) =>
      OfflineQueueInterceptor(
        store: s,
        isOnline: () async => false,
        onQueued: (_) => queuedCalls++,
      );

  test(
    '[Retry, Offline]: a write the retry delivered is not also queued',
    () async {
      final (res, queued) = await _putFailingOnce((s) => [retry(), offline(s)]);
      expect(res.isSuccess, isTrue);
      expect(
        queued,
        isEmpty,
        reason: 'the PUT already succeeded; replaying it sends it twice',
      );
    },
  );

  test(
    '[Retry, Offline]: a write that fails every attempt is queued once',
    () async {
      final mock = MockAdapter();
      mock.onRequest('PUT', RegExp(r'/item$'), (_) async {
        throw const NetworkError('down');
      });
      final store = InMemoryOfflineQueueStore();
      await ApiClient(
        ApiClientConfig.test(
          baseUrl: 'https://api.example.com',
          adapter: mock,
          interceptors: [retry(), offline(store)],
        ),
      ).put<dynamic>('item', {'v': 1});
      expect(await store.length, 1, reason: 'one call, one queued write');
      expect(queuedCalls, 1);
    },
  );

  test(
    '[Retry, Offline]: a write the server rejected on retry is not queued',
    () async {
      final (res, queued) = await _putFailingOnce(
        (s) => [retry(), offline(s)],
        thenStatus: 400,
      );
      expect(res.isSuccess, isFalse);
      expect(queued, isEmpty, reason: 'the server answered; nothing to replay');
    },
  );

  test('[Retry, Offline]: a write whose retry is cancelled in flight is '
      'not queued', () async {
    var sends = 0;
    final mock = MockAdapter();
    mock.onRequest('PUT', RegExp(r'/item$'), (_) async {
      if (++sends == 1) throw const NetworkError('flaky');
      throw const CancelError('cancelled');
    });
    final store = InMemoryOfflineQueueStore();
    final res = await ApiClient(
      ApiClientConfig.test(
        baseUrl: 'https://api.example.com',
        adapter: mock,
        interceptors: [retry(), offline(store)],
      ),
    ).put<dynamic>('item', {'v': 1});
    expect(sends, 2);
    expect(res.isSuccess, isFalse);
    expect(
      await store.length,
      0,
      reason: 'the caller cancelled; replaying behind their back is wrong',
    );
  });

  test('[Offline, Retry]: a write the retry delivered is not queued', () async {
    final (res, queued) = await _putFailingOnce((s) => [offline(s), retry()]);
    expect(res.isSuccess, isTrue);
    expect(queued, isEmpty);
  });
}
