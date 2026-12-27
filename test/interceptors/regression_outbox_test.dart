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

late InMemoryOfflineQueueStore store;

ApiClient client(
  MockAdapter mock, {
  DedupInterceptor? dedup,
  CacheInterceptor? cache,
  CircuitBreakerInterceptor? breaker,
  OfflineQueueInterceptor? queue,
}) => ApiClient(
  ApiClientConfig.test(
    baseUrl: 'https://a.test',
    adapter: mock,
    interceptors: [?dedup, ?cache, ?queue, ?breaker],
  ),
);

void main() {
  setUp(() => store = InMemoryOfflineQueueStore());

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
    final c = client(mock, queue: OfflineQueueInterceptor(store: store));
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
    await OfflineQueueReplayer(store: store, client: c).replay();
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
    final c = client(mock, queue: OfflineQueueInterceptor(store: store));
    final m = OfflineMutations(client: c, store: store);
    await m.mutate(
      'POST',
      'w',
      {},
      rollback: () async => rolledBack = true,
      options: const RequestOptions(responseType: ResponseType.plainText),
    );
    offline = false;
    final report = await m.buildReplayer().replay();
    expect(rolledBack, false, reason: '$report');
    expect(report.succeeded, 1);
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
      final c = client(mock, queue: OfflineQueueInterceptor(store: store));
      final m = OfflineMutations(client: c, store: store);
      await m.mutate(
        'POST',
        'w',
        {},
        rollback: () async => throw StateError('boom'),
      );
      offline = false;
      // ignore: close_sinks
      final online = StreamController<bool>();
      final sync = OfflineSyncManager(
        replayer: m.buildReplayer(),
        onlineStream: online.stream,
      )..start();
      online.add(true);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await sync.dispose();
    }, (e, _) => errors.add(e));
    expect(errors, isEmpty);
  });

  test('retry before dedup: followers recover on their own', () async {
    var hits = 0;
    final mock = MockAdapter()
      ..onRequest('GET', RegExp('/x'), (_) async {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        if (hits++ == 0) throw const NetworkError('down');
        return res(200, '{}');
      });
    final c = ApiClient(
      ApiClientConfig.test(
        baseUrl: 'https://a.test',
        adapter: mock,
        interceptors: [
          RetryInterceptor(
            policy: RetryPolicy(
              useJitter: false,
              backoff: (_) => Duration.zero,
            ),
          ),
          DedupInterceptor(),
        ],
      ),
    );
    final all = await Future.wait([c.get('x'), c.get('x'), c.get('x')]);
    expect(all.every((r) => r.isSuccess), isTrue);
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
      await OfflineQueueReplayer(
        store: queue,
        client: c,
        onOutcome: (_, o) {
          if (o == ReplayOutcome.deadLettered) dead++;
        },
      ).replay();
      expect(dead, 1);
    },
  );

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
    await OfflineMutations(
      client: client(mock),
      store: InMemoryOfflineQueueStore(),
    ).mutate('POST', 'w', {}, rollback: () async => rolledBack = true);
    expect(rolledBack, isTrue);
  });

  test('cancel ends a retry backoff', () async {
    final mock = MockAdapter()
      ..onRequest('GET', RegExp('/x'), (_) async => res(500, '{}'));
    final c = ApiClient(
      ApiClientConfig.test(
        baseUrl: 'https://a.test',
        adapter: mock,
        interceptors: [
          RetryInterceptor(
            policy: RetryPolicy(
              useJitter: false,
              backoff: (_) => const Duration(seconds: 30),
            ),
          ),
        ],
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
