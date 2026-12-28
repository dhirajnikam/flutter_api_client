import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_api_client/flutter_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

class _DelayedStorage extends MemoryTokenStorage {
  final access = Completer<String?>();
  final refresh = Completer<String?>();
  final clearing = Completer<void>();
  final release = Completer<void>();

  @override
  Future<String?> getAccessToken() => access.future;
  @override
  Future<String?> getRefreshToken() => refresh.future;
  @override
  Future<void> clear() async {
    clearing.complete();
    await release.future;
    await super.clear();
  }

  Future<String?> persisted() => super.getAccessToken();
}

AdapterResponse _unauthorized() => AdapterResponse(
      statusCode: 401,
      headers: const {},
      bodyBytes: Uint8List(0),
    );

class _BeforeTransport extends Interceptor {
  _BeforeTransport(this.change);
  final void Function(InterceptedRequest) change;

  @override
  Future<InterceptorResult> onRequest(InterceptedRequest req) async {
    change(req);
    return ProceedResult(req);
  }
}

class _FailClear extends MemoryTokenStorage {
  _FailClear() : super(accessToken: 'A');
  @override
  Future<void> clear() async => throw StateError('locked');
}

void main() {
  test('a failed clear stays masked and later login can still persist',
      () async {
    final delegate = _FailClear();
    final cached = CachedTokenStorage(delegate);
    expect(await cached.getAccessToken(), 'A');
    await expectLater(cached.clear(), throwsStateError);
    expect(await cached.getAccessToken(), isNull);
    await cached.setAccessToken('B');
    cached.clearCache();
    expect(await cached.getAccessToken(), 'B');
  });

  test('logout prevents both refresh and retry', () async {
    final storage = MemoryTokenStorage(accessToken: 'A');
    var refreshes = 0;
    final mock = MockAdapter()
      ..onRequest('GET', RegExp('/me'), (_) async {
        await storage.clear();
        return _unauthorized();
      });
    final client = ApiClient(ApiClientConfig(
      baseUrl: 'https://a.test',
      tokenStorage: storage,
      adapter: mock,
      refreshToken: () async {
        refreshes++;
        return true;
      },
    ));
    expect((await client.get<dynamic>('me')).statusCode, 401);
    expect(refreshes, 0);
    expect(mock.received, hasLength(1));
  });

  test('changing generation during refresh cannot authorize a retry', () async {
    final storage = MemoryTokenStorage(accessToken: 'A');
    var session = 'first';
    final mock = MockAdapter()
      ..onRequest('GET', RegExp('/me'), (_) async => _unauthorized());
    final client = ApiClient(ApiClientConfig(
      baseUrl: 'https://a.test',
      tokenStorage: storage,
      sessionId: () => session,
      adapter: mock,
      refreshToken: () async {
        session = 'second';
        await storage.setAccessToken('B');
        return true;
      },
    ));
    expect((await client.get<dynamic>('me')).statusCode, 401);
    expect(mock.received, hasLength(1));
  });

  for (final switchLogin in [true, false]) {
    test(
        'final transport checks ${switchLogin ? "login" : "origin"} after interceptors',
        () async {
      var session = 'first';
      final mock = MockAdapter()..on('GET', RegExp('/me'), statusCode: 200);
      final client = ApiClient(ApiClientConfig(
        baseUrl: 'https://a.test',
        getAccessToken: () async => 'A',
        sessionId: () => session,
        adapter: mock,
        interceptors: [
          _BeforeTransport((req) {
            if (switchLogin) {
              session = 'second';
            } else {
              req.options =
                  req.options.copyWith(baseUrlOverride: 'http://a.test');
            }
          }),
        ],
      ));
      expect((await client.get<dynamic>('me')).isSuccess, isFalse);
      expect(mock.received, isEmpty);
    });
  }

  test('same origin permits custom auth and disables redirects', () async {
    final mock = MockAdapter()
      ..on('GET', RegExp('/me'), statusCode: 200, body: {'ok': true});
    final client = ApiClient(ApiClientConfig(
      baseUrl: 'https://a.test',
      getAccessToken: () async => 'A',
      authHeaderName: 'X-Custom',
      adapter: mock,
    ));
    await client.get<dynamic>('me',
        options: const RequestOptions(
            headers: {'x-custom': 'old'},
            baseUrlOverride: 'https://a.test:443/v2'));
    expect(mock.received.single.headers['X-Custom'], 'Bearer A');
    expect(mock.received.single.headers.containsKey('x-custom'), isFalse);
    expect(mock.received.single.followRedirects, isFalse);
  });

  test('a stale cold read cannot replace newer access or refresh tokens',
      () async {
    final inner = _DelayedStorage();
    final cached = CachedTokenStorage(inner);
    final access = cached.getAccessToken();
    final refresh = cached.getRefreshToken();
    await Future<void>.delayed(Duration.zero);
    await cached.setAccessToken('new');
    await cached.setRefreshToken('new-r');
    inner.access.complete('old');
    inner.refresh.complete('old-r');
    expect(await access, 'new');
    expect(await refresh, 'new-r');
    expect(await cached.getAccessToken(), 'new');
    expect(await cached.getRefreshToken(), 'new-r');
  });

  test('clear masks tokens immediately and precedes subsequent login writes',
      () async {
    final inner = _DelayedStorage();
    final cached = CachedTokenStorage(inner);
    await cached.setAccessToken('old');
    final clearing = cached.clear();
    await inner.clearing.future;
    expect(await cached.getAccessToken(), isNull);
    await cached.setAccessToken('new');
    inner.release.complete();
    await clearing;
    await Future<void>.delayed(Duration.zero);
    expect(await inner.persisted(), 'new');
    expect(await cached.getAccessToken(), 'new');
  });

  test('unbound token replacement cannot authorize a 401 retry', () async {
    final storage = MemoryTokenStorage(accessToken: 'A');
    final mock = MockAdapter()
      ..onRequest('GET', RegExp('/me'), (_) async {
        await storage.setAccessToken('B');
        return _unauthorized();
      });
    final client = ApiClient(ApiClientConfig(
      baseUrl: 'https://a.test',
      tokenStorage: storage,
      adapter: mock,
      refreshToken: () async => true,
    ));
    expect((await client.get<dynamic>('me')).statusCode, 401);
    expect(mock.received, hasLength(1));
  });

  test('a cross-origin override cannot receive custom credentials', () async {
    final mock = MockAdapter()..on('GET', RegExp('/me'), statusCode: 200);
    final client = ApiClient(ApiClientConfig(
      baseUrl: 'https://a.test',
      getAccessToken: () async => 'secret',
      authHeaderName: 'X-Custom',
      adapter: mock,
    ));
    final result = await client.get<dynamic>('me',
        options: const RequestOptions(baseUrlOverride: 'https://a.test:444'));
    expect(result.isSuccess, isFalse);
    expect(mock.received, isEmpty);
  });
}
