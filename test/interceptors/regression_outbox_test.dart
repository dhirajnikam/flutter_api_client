import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_api_client/flutter_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

AdapterResponse res(int status, String body) => AdapterResponse(
  statusCode: status,
  headers: const {},
  bodyBytes: Uint8List.fromList(utf8.encode(body)),
);

ApiClient client(
  MockAdapter mock, {
  DedupInterceptor? dedup,
  CacheInterceptor? cache,
  CircuitBreakerInterceptor? breaker,
  OfflineQueueInterceptor? queue,
  RetryInterceptor? retry,
}) => ApiClient(
  ApiClientConfig.test(
    baseUrl: 'https://a.test',
    adapter: mock,
    dedup: dedup,
    cache: cache,
    circuitBreaker: breaker,
    offlineQueue: queue,
    retry: retry,
  ),
);

void main() {
  test('queued DELETE is replayed with its body', () async {
    var offline = true;
    Object? sent;
    var calls = 0;
    final mock = MockAdapter()
      ..onRequest('DELETE', RegExp('/items'), (r) async {
        sent = r.body;
        calls++;
        if (offline) throw const NetworkError('down');
        return res(200, '{}');
      });
    final c = client(
      mock,
      queue: OfflineQueueInterceptor(store: InMemoryOfflineQueueStore()),
    );
    await c.request(
      'DELETE',
      'items',
      data: {
        'ids': [1],
      },
    );
    expect(sent, isNotNull, reason: 'control: first send has the body');
    sent = null;
    offline = false;
    await OfflineSyncManager(client: c).syncNow();
    expect(calls, 2, reason: 'control: replay ran');
    expect(sent, isNotNull, reason: 'replay body');
  });

  test('replayed 200 "OK" is delivered, not dead-lettered', () async {
    var offline = true;
    var rolledBack = false;
    final mock = MockAdapter()
      ..onRequest('POST', RegExp('/w'), (_) async {
        if (offline) throw const NetworkError('down');
        return res(200, 'OK');
      });
    final c = client(
      mock,
      queue: OfflineQueueInterceptor(store: InMemoryOfflineQueueStore()),
    );
    await OfflineMutations(client: c).mutate(
      'POST',
      'w',
      {},
      rollback: () async => rolledBack = true,
      options: const RequestOptions(responseType: ResponseType.plainText),
    );
    offline = false;
    final report = await OfflineSyncManager(client: c).syncNow();
    expect(rolledBack, false, reason: '$report');
    expect(report!.succeeded, 1);
  });

  for (final dedup in [false, true]) {
    test('${dedup ? "dedup" : "cache"}: QUERY bodies differ', () async {
      final mock = MockAdapter()
        ..onRequest('QUERY', RegExp('/s'), (r) async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          return res(200, jsonEncode(utf8.decode(r.body as List<int>)));
        });
      final c = dedup
          ? client(mock, dedup: DedupInterceptor(methods: {'GET', 'QUERY'}))
          : client(
              mock,
              cache: CacheInterceptor(
                store: MemoryCacheStore(),
                cacheMethods: {'GET', 'QUERY'},
                defaultPolicy: CachePolicy.cacheFirst(),
              ),
            );
      final a = c.query('s', {'q': 'a'});
      if (!dedup) await a;
      final b = c.query('s', {'q': 'b'});
      expect((await a).data, contains('a'));
      expect((await b).data, contains('b'));
    });
  }

  test('dedup followers do not multiply breaker failures', () async {
    var hits = 0;
    final mock = MockAdapter()
      ..onRequest('GET', RegExp('/x'), (_) async {
        hits++;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return res(500, '{}');
      });
    final breaker = CircuitBreakerInterceptor(failureThreshold: 3);
    final c = client(mock, dedup: DedupInterceptor(), breaker: breaker);
    await Future.wait([c.get('x'), c.get('x'), c.get('x')]);
    expect(hits, 1);
    expect(breaker.stateFor('a.test'), CircuitState.closed);
  });

  test('throwing rollback is not an unhandled async error', () async {
    final errors = <Object>[];
    await runZonedGuarded(() async {
      var offline = true;
      final mock = MockAdapter()
        ..onRequest('POST', RegExp('/w'), (_) async {
          if (offline) throw const NetworkError('down');
          return res(400, '{}');
        });
      final c = client(
        mock,
        queue: OfflineQueueInterceptor(store: InMemoryOfflineQueueStore()),
      );
      await OfflineMutations(
        client: c,
      ).mutate('POST', 'w', {}, rollback: () async => throw StateError('boom'));
      offline = false;
      // ignore: close_sinks
      final online = StreamController<bool>();
      final sync = OfflineSyncManager(client: c, onlineStream: online.stream)
        ..start();
      online.add(true);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await sync.dispose();
    }, (e, _) => errors.add(e));
    expect(errors, isEmpty);
  });

  test('an open circuit is not retried with backoff', () async {
    var backoffs = 0;
    final mock = MockAdapter()
      ..onRequest('GET', RegExp('/x'), (_) async => res(500, '{}'));
    final c = ApiClient(
      ApiClientConfig.test(
        baseUrl: 'https://a.test',
        adapter: mock,
        circuitBreaker: CircuitBreakerInterceptor(failureThreshold: 1),
        retry: RetryInterceptor(
          policy: RetryPolicy(
            useJitter: false,
            backoff: (_) {
              backoffs++;
              return Duration.zero;
            },
          ),
        ),
      ),
    );
    await c.get('x');
    backoffs = 0;
    await c.get('x');
    expect(backoffs, 0);
  });

  test(
    'a replayed write answered with an HTML page is dead-lettered',
    () async {
      var offline = true;
      final mock = MockAdapter()
        ..onRequest('POST', RegExp('/w'), (_) async {
          if (offline) throw const NetworkError('down');
          return AdapterResponse(
            statusCode: 200,
            headers: const {'content-type': 'text/html; charset=utf-8'},
            bodyBytes: Uint8List.fromList(utf8.encode('<html></html>')),
          );
        });
      final queue = InMemoryOfflineQueueStore();
      final c = client(mock, queue: OfflineQueueInterceptor(store: queue));
      await c.post('w', {});
      offline = false;
      var dead = 0;
      await OfflineSyncManager(
        client: c,
        onOutcome: (_, o) {
          if (o == ReplayOutcome.deadLettered) dead++;
        },
      ).syncNow();
      expect(dead, 1);
    },
  );

  test('followers do not retry a shared 503 again', () async {
    var hits = 0;
    final mock = MockAdapter()
      ..onRequest('GET', RegExp('/x'), (_) async {
        hits++;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        return res(503, '{}');
      });
    final c = client(
      mock,
      dedup: DedupInterceptor(),
      retry: RetryInterceptor(
        policy: RetryPolicy(useJitter: false, backoff: (_) => Duration.zero),
      ),
    );
    await Future.wait([c.get('x'), c.get('x'), c.get('x')]);
    expect(hits, 3);
  });

  test('mutate answered with an HTML page is rolled back', () async {
    final mock = MockAdapter()
      ..onRequest(
        'POST',
        RegExp('/w'),
        (_) async => AdapterResponse(
          statusCode: 200,
          headers: const {'Content-Type': 'text/html'},
          bodyBytes: Uint8List.fromList(utf8.encode('<html></html>')),
        ),
      );
    var rolledBack = false;
    final c = client(
      mock,
      queue: OfflineQueueInterceptor(store: InMemoryOfflineQueueStore()),
    );
    await OfflineMutations(
      client: c,
    ).mutate('POST', 'w', {}, rollback: () async => rolledBack = true);
    expect(rolledBack, isTrue);
  });

  test('cancel ends a retry backoff', () async {
    final mock = MockAdapter()
      ..onRequest('GET', RegExp('/x'), (_) async => res(500, '{}'));
    final c = client(
      mock,
      retry: RetryInterceptor(
        policy: RetryPolicy(
          useJitter: false,
          backoff: (_) => const Duration(seconds: 30),
        ),
      ),
    );
    final token = CancelToken();
    Timer(const Duration(milliseconds: 50), token.cancel);
    final result = await c
        .get('x', options: RequestOptions(cancelToken: token))
        .timeout(const Duration(seconds: 2));
    expect(result.error, isA<CancelError>());
  });
}
