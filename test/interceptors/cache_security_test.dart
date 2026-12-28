import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_api_client/flutter_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

AdapterResponse _response(int n, [Map<String, String> headers = const {}]) =>
    AdapterResponse(
        statusCode: 200,
        headers: headers,
        bodyBytes: Uint8List.fromList(utf8.encode('$n')));

void main() {
  late MemoryCacheStore store;
  late MockAdapter adapter;
  late CacheInterceptor cache;

  setUp(() {
    store = MemoryCacheStore();
    adapter = MockAdapter();
    cache =
        CacheInterceptor(store: store, defaultPolicy: CachePolicy.cacheFirst());
  });

  ApiClient client([QueryEncoder encoder = const QueryEncoder()]) =>
      ApiClient(ApiClientConfig(
          baseUrl: 'https://x.test',
          adapter: adapter,
          queryEncoder: encoder,
          interceptors: [DedupInterceptor(), cache]));

  test('cache key hides userinfo, query and arbitrary header secrets',
      () async {
    await cache.onResponse(
        InterceptedRequest(
            method: 'GET',
            endpoint: 'items?token=secret2',
            options: const RequestOptions(
                baseUrlOverride: 'https://user:secret1@x.test'),
            headers: {'Cookie': 'secret3', 'X-Custom': 'secret4'}),
        _response(1));
    final key = (await store.keys()).single;
    expect(key, isNot(contains('secret')));
    expect(await cache.evictEndpoint('/items'), 1);
  });

  test('custom null encoding separates otherwise identical query keys',
      () async {
    adapter.onRequest('GET', RegExp('items'), (_) async => _response(1));
    final api = client(const QueryEncoder(includeNulls: true));
    await api.get<dynamic>('items');
    await api.get<dynamic>('items',
        options: const RequestOptions(queryParameters: {'x': null}));
    expect(adapter.received, hasLength(2));
  });

  test('body-bearing requests never share a cached or in-flight response',
      () async {
    final dedup = DedupInterceptor(methods: {'POST'});
    final cache = CacheInterceptor(
        store: store,
        cacheMethods: {'POST'},
        defaultPolicy: CachePolicy.cacheFirst());
    InterceptedRequest request(int n) => InterceptedRequest(
        method: 'POST',
        endpoint: 'items',
        headers: {},
        options: const RequestOptions(),
        data: {'n': n});
    await dedup.onRequest(request(1));
    final next = dedup.onRequest(request(2));
    await cache.onResponse(request(1), _response(1));
    expect(await cache.onRequest(request(2)), isA<ProceedResult>());
    expect(
        await next.timeout(const Duration(seconds: 1)), isA<ProceedResult>());
  });

  for (final headers in [
    {'Cache-Control': 'public, No-Store'},
    {'cache-control': 'private'},
    {'Cache-Control': 'no-cache'},
    {'Set-Cookie': 'session=secret'},
    {'X-Auth-Token': 'secret'},
    {'Vary': '*'},
  ]) {
    test('skip unsafe response $headers and evict existing entry', () async {
      var count = 0;
      adapter.onRequest('GET', RegExp('items'),
          (_) async => ++count == 1 ? _response(1) : _response(2, headers));
      final api = client();
      await api.get<dynamic>('items');
      await api.get<dynamic>('items',
          options: RequestOptions(cachePolicy: CachePolicy.networkFirst()));
      expect(await store.keys(), isEmpty);
    });
  }

  test('max-age bounds offline fallback and cache-only reads', () async {
    final req = InterceptedRequest(
        method: 'GET',
        endpoint: 'items',
        headers: {},
        options: const RequestOptions());
    await cache.onResponse(
        req, _response(1, {'Cache-Control': 'max-age=30', 'Age': '30'}));
    expect(await cache.onError(req, const NetworkError('offline')),
        isA<RejectResult>());
    req.options = RequestOptions(cachePolicy: CachePolicy.cacheOnly());
    final result = await cache.onRequest(req) as ResolveResult;
    expect(result.response.statusCode, 504);
  });

  test('positive SWR TTL returns stale immediately and refreshes once',
      () async {
    final gate = Completer<AdapterResponse>();
    final started = Completer<void>();
    var count = 0;
    adapter.onRequest('GET', RegExp('items'), (_) async {
      if (++count == 1) return _response(1);
      if (!started.isCompleted) started.complete();
      return gate.future;
    });
    final api = client();
    await api.get<dynamic>('items');
    final key = (await store.keys()).single;
    await store.write(CacheEntry(
        key: key,
        statusCode: 200,
        headers: {},
        bodyBytes: _response(1).bodyBytes,
        savedAt: DateTime(2000)));
    final options = RequestOptions(
        cachePolicy:
            CachePolicy.staleWhileRevalidate(const Duration(minutes: 1)));
    try {
      final stale = await api
          .get<dynamic>('items', options: options)
          .timeout(const Duration(seconds: 1));
      expect(stale.headers['x-fac-cache-hit'], 'hit');
      await started.future.timeout(const Duration(seconds: 1));
      await api.get<dynamic>('items', options: options);
      expect(count, 2);
    } finally {
      gate.complete(_response(2));
    }
    await Future<void>.delayed(Duration.zero);
    expect((await store.read(key))!.bodyBytes, _response(2).bodyBytes);
  });
}
