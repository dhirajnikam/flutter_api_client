import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_api_client/flutter_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

/// Records its [name] on every onRequest, and (optionally) adds a header.
class _Rec extends Interceptor {
  _Rec(this.name, this.log, {this.header});
  final String name;
  final List<String> log;
  final MapEntry<String, String> Function()? header;

  @override
  Future<InterceptorResult> onRequest(InterceptedRequest req) async {
    log.add(name);
    final h = header?.call();
    if (h != null) req.headers[h.key] = h.value;
    return ProceedResult(req);
  }
}

class _RecDedup extends DedupInterceptor {
  _RecDedup(this.log);
  final List<String> log;
  @override
  Future<InterceptorResult> onRequest(InterceptedRequest req) {
    log.add('dedup');
    return super.onRequest(req);
  }
}

class _RecCache extends CacheInterceptor {
  _RecCache(this.log) : super(store: MemoryCacheStore());
  final List<String> log;
  @override
  Future<InterceptorResult> onRequest(InterceptedRequest req) {
    log.add('cache');
    return super.onRequest(req);
  }
}

class _RecOffline extends OfflineQueueInterceptor {
  _RecOffline(this.log) : super(store: InMemoryOfflineQueueStore());
  final List<String> log;
  @override
  Future<InterceptorResult> onRequest(InterceptedRequest req) {
    log.add('offlineQueue');
    return super.onRequest(req);
  }
}

class _RecBreaker extends CircuitBreakerInterceptor {
  _RecBreaker(this.log);
  final List<String> log;
  @override
  Future<InterceptorResult> onRequest(InterceptedRequest req) {
    log.add('circuitBreaker');
    return super.onRequest(req);
  }
}

class _RecRetry extends RetryInterceptor {
  _RecRetry(this.log)
    : super(policy: RetryPolicy(baseDelay: Duration.zero, useJitter: false));
  final List<String> log;
  @override
  Future<InterceptorResult> onRequest(InterceptedRequest req) {
    log.add('retry');
    return super.onRequest(req);
  }
}

AdapterResponse _ok(String body) => AdapterResponse(
  statusCode: 200,
  headers: const {'content-type': 'application/json'},
  bodyBytes: Uint8List.fromList(utf8.encode(body)),
);

void main() {
  test(
    'the chain runs in the fixed order, whatever the argument order',
    () async {
      final log = <String>[];
      String? authSeenByFirst;
      final mock = MockAdapter()
        ..onRequest('GET', '/a', (_) async => _ok('{}'));
      final client = ApiClient(
        ApiClientConfig(
          baseUrl: 'https://api.example.com',
          adapter: mock,
          tokenStorage: MemoryTokenStorage(accessToken: 't'),
          attemptInterceptors: [_Rec('attempt1', log), _Rec('attempt2', log)],
          retry: _RecRetry(log),
          circuitBreaker: _RecBreaker(log),
          offlineQueue: _RecOffline(log),
          cache: _RecCache(log),
          dedup: _RecDedup(log),
          interceptors: [
            _RecAuthProbe((h) => authSeenByFirst = h, log),
            _Rec('custom2', log),
          ],
        ),
      );

      await client.get<dynamic>('/a');

      expect(log, [
        'custom1',
        'custom2',
        'dedup',
        'cache',
        'offlineQueue',
        'circuitBreaker',
        'retry',
        'attempt1',
        'attempt2',
      ]);
      expect(authSeenByFirst, 'Bearer t', reason: 'auth runs outermost');
    },
  );

  test('interceptors see the call once; attemptInterceptors see every '
      'retry attempt', () async {
    final once = <String>[];
    final each = <String>[];
    var sends = 0;
    final mock = MockAdapter()
      ..onRequest('GET', '/flaky', (_) async {
        if (++sends < 3) {
          return AdapterResponse(
            statusCode: 503,
            headers: const {},
            bodyBytes: Uint8List(0),
          );
        }
        return _ok('{}');
      });
    final client = ApiClient(
      ApiClientConfig.test(
        baseUrl: 'https://api.example.com',
        adapter: mock,
        interceptors: [_Rec('once', once)],
        retry: RetryInterceptor(
          policy: RetryPolicy(baseDelay: Duration.zero, useJitter: false),
        ),
        attemptInterceptors: [_Rec('each', each)],
      ),
    );

    final res = await client.get<dynamic>('/flaky');

    expect(res.isSuccess, isTrue);
    expect(sends, 3);
    expect(once, hasLength(1));
    expect(each, hasLength(3));
  });

  test(
    'a header added by an interceptors entry is part of the cache key',
    () async {
      var tenant = 'a';
      var hits = 0;
      final mock = MockAdapter()
        ..onRequest('GET', '/me', (_) async => _ok('{"n":${++hits}}'));
      final client = ApiClient(
        ApiClientConfig.test(
          baseUrl: 'https://api.example.com',
          adapter: mock,
          interceptors: [
            _Rec('tenant', [], header: () => MapEntry('X-Tenant', tenant)),
          ],
          cache: CacheInterceptor(
            store: MemoryCacheStore(),
            defaultPolicy: CachePolicy.cacheFirst(),
          ),
        ),
      );

      final a1 = await client.get<dynamic>('/me');
      tenant = 'b';
      final b1 = await client.get<dynamic>('/me');
      tenant = 'a';
      final a2 = await client.get<dynamic>('/me');

      expect(hits, 2, reason: 'tenant b must not be served tenant a\'s entry');
      expect(b1.data, {'n': 2});
      expect(a2.data, a1.data);
      expect((a2 as Success).fromCache, isTrue);
    },
  );

  test('a header added by an attemptInterceptors entry is not in the cache '
      'key', () async {
    var hits = 0;
    final mock = MockAdapter()
      ..onRequest('GET', '/me', (_) async => _ok('{"n":${++hits}}'));
    final client = ApiClient(
      ApiClientConfig.test(
        baseUrl: 'https://api.example.com',
        adapter: mock,
        cache: CacheInterceptor(
          store: MemoryCacheStore(),
          defaultPolicy: CachePolicy.cacheFirst(),
        ),
        attemptInterceptors: [
          _Rec('sign', [], header: () => MapEntry('X-Sig', '${hits + 1}')),
        ],
      ),
    );

    await client.get<dynamic>('/me');
    final second = await client.get<dynamic>('/me');

    expect(hits, 1, reason: 'a per-attempt signature must not defeat caching');
    expect((second as Success).fromCache, isTrue);
  });

  test(
    'a header added by an attemptInterceptors entry is not queued',
    () async {
      final store = InMemoryOfflineQueueStore();
      final mock = MockAdapter()
        ..onRequest(
          'POST',
          '/todos',
          (_) async => throw const NetworkError('x'),
        );
      final client = ApiClient(
        ApiClientConfig.test(
          baseUrl: 'https://api.example.com',
          adapter: mock,
          offlineQueue: OfflineQueueInterceptor(
            store: store,
            isOnline: () async => false,
          ),
          attemptInterceptors: [
            _Rec('sign', [], header: () => const MapEntry('X-Sig', 'old')),
          ],
        ),
      );

      await client.post<dynamic>('/todos', {'t': 1});

      final queued = (await store.peekAll()).single;
      expect(
        queued.headers.keys,
        isNot(contains('X-Sig')),
        reason: 'a replay is signed afresh by the attempt interceptors',
      );
    },
  );

  group('a bundled interceptor in a list is an ArgumentError', () {
    final bundled = <String, Interceptor Function()>{
      'dedup': DedupInterceptor.new,
      'cache': () => CacheInterceptor(store: MemoryCacheStore()),
      'offlineQueue': () =>
          OfflineQueueInterceptor(store: InMemoryOfflineQueueStore()),
      'circuitBreaker': CircuitBreakerInterceptor.new,
      'retry': () => RetryInterceptor(policy: RetryPolicy()),
      // A subclass still belongs in its slot.
      'retry (subclass)': () => _RecRetry([]),
    };
    for (final list in ['interceptors', 'attemptInterceptors']) {
      for (final MapEntry(key: slot, value: make) in bundled.entries) {
        test('$slot in $list', () {
          final interceptor = make();
          final custom = [interceptor];
          final matcher = throwsA(
            isA<ArgumentError>()
                .having((e) => e.name, 'name', list)
                .having(
                  (e) => e.message,
                  'message',
                  contains('`${slot.split(' ').first}:`'),
                ),
          );
          expect(
            () => list == 'interceptors'
                ? ApiClientConfig(baseUrl: 'https://x', interceptors: custom)
                : ApiClientConfig(
                    baseUrl: 'https://x',
                    attemptInterceptors: custom,
                  ),
            matcher,
          );
          expect(
            () => list == 'interceptors'
                ? ApiClientConfig.test(
                    baseUrl: 'https://x',
                    adapter: MockAdapter(),
                    interceptors: custom,
                  )
                : ApiClientConfig.test(
                    baseUrl: 'https://x',
                    adapter: MockAdapter(),
                    attemptInterceptors: custom,
                  ),
            matcher,
          );
        });
      }
    }
  });

  test('every factory forwards the slots and both lists', () {
    final interceptors = [_Rec('a', [])];
    final attemptInterceptors = [_Rec('b', [])];
    final dedup = DedupInterceptor();
    final cache = CacheInterceptor(store: MemoryCacheStore());
    final offlineQueue = OfflineQueueInterceptor(
      store: InMemoryOfflineQueueStore(),
    );
    final circuitBreaker = CircuitBreakerInterceptor();
    final retry = RetryInterceptor(policy: RetryPolicy());
    final configs = [
      ApiClientConfig.withToken(
        baseUrl: 'https://x',
        getAccessToken: () async => null,
        interceptors: interceptors,
        attemptInterceptors: attemptInterceptors,
        dedup: dedup,
        cache: cache,
        offlineQueue: offlineQueue,
        circuitBreaker: circuitBreaker,
        retry: retry,
      ),
      ApiClientConfig.withStorage(
        baseUrl: 'https://x',
        tokenStorage: MemoryTokenStorage(),
        interceptors: interceptors,
        attemptInterceptors: attemptInterceptors,
        dedup: dedup,
        cache: cache,
        offlineQueue: offlineQueue,
        circuitBreaker: circuitBreaker,
        retry: retry,
      ),
      ApiClientConfig.test(
        baseUrl: 'https://x',
        adapter: MockAdapter(),
        interceptors: interceptors,
        attemptInterceptors: attemptInterceptors,
        dedup: dedup,
        cache: cache,
        offlineQueue: offlineQueue,
        circuitBreaker: circuitBreaker,
        retry: retry,
      ),
    ];
    for (final c in configs) {
      expect(c.interceptors, same(interceptors));
      expect(c.attemptInterceptors, same(attemptInterceptors));
      expect(c.dedup, same(dedup));
      expect(c.cache, same(cache));
      expect(c.offlineQueue, same(offlineQueue));
      expect(c.circuitBreaker, same(circuitBreaker));
      expect(c.retry, same(retry));
    }
  });
}

/// The first custom interceptor: records `custom1` and the auth header it
/// sees, which proves the auto auth interceptor ran before it.
class _RecAuthProbe extends Interceptor {
  _RecAuthProbe(this.seen, this.log);
  final void Function(String?) seen;
  final List<String> log;
  @override
  Future<InterceptorResult> onRequest(InterceptedRequest req) async {
    log.add('custom1');
    seen(req.headers['Authorization']);
    return ProceedResult(req);
  }
}
