import 'dart:async';
import 'dart:io';

import 'package:flutter_api_client/flutter_api_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

Future<HttpServer> serve(Future<void> Function(HttpRequest) handler) async {
  final server = await HttpServer.bind('127.0.0.1', 0);
  server.listen((r) => handler(r).catchError((_) {}));
  addTearDown(() => server.close(force: true));
  return server;
}

String url(HttpServer s) => 'http://127.0.0.1:${s.port}';

class _SlowStorage extends TokenStorage {
  _SlowStorage(this.value);
  String? value;
  final release = Completer<void>();

  @override
  Future<String?> getAccessToken() async {
    final read = value;
    await release.future;
    return read;
  }

  @override
  Future<void> setAccessToken(String? token) async => value = token;
}

ApiClient customHeaderClient(HttpServer s) => ApiClient(
  ApiClientConfig(
    baseUrl: url(s),
    tokenStorage: MemoryTokenStorage(accessToken: 'secret'),
    authHeaderName: 'X-Auth-Token',
  ),
);

void main() {
  test('a custom auth header does not follow a cross-host redirect', () async {
    String? token = 'not called';
    final other = await serve((r) async {
      token = r.headers.value('x-auth-token');
      r.response.write('{}');
      await r.response.close();
    });
    final s = await serve((r) async {
      await r.response.redirect(Uri.parse('http://localhost:${other.port}/x'));
    });
    final res = await customHeaderClient(s).get<Object?>('a');
    expect(res.isSuccess, isTrue, reason: '${res.error}');
    expect(token, isNull);
  });

  test('a custom auth header follows a same-origin redirect', () async {
    String? token;
    final s = await serve((r) async {
      if (r.uri.path == '/a') {
        await r.response.redirect(Uri.parse('/b'));
        return;
      }
      token = r.headers.value('x-auth-token');
      r.response.write('{}');
      await r.response.close();
    });
    final res = await customHeaderClient(s).get<Object?>('a');
    expect(res.isSuccess, isTrue, reason: '${res.error}');
    expect(token, 'Bearer secret');
  });

  test('a redirect loop with a custom auth header ends', () async {
    final s = await serve((r) async {
      await r.response.redirect(Uri.parse('/a'));
    });
    final res = await customHeaderClient(s).get<Object?>('a');
    expect(res.error, isA<NetworkError>());
  });

  test('an upload answered 401 returns the 401 after refreshing', () async {
    var calls = 0;
    var refreshed = 0;
    final s = await serve((r) async {
      calls++;
      await r.drain<void>();
      r.response.statusCode = 401;
      r.response.write('{}');
      await r.response.close();
    });
    final client = ApiClient(
      ApiClientConfig(
        baseUrl: url(s),
        tokenStorage: MemoryTokenStorage(accessToken: 'old'),
        refreshToken: () async {
          refreshed++;
          return true;
        },
      ),
    );
    final res = await client.post<Object?>(
      'up',
      FormData.fromMap({'f': http.MultipartFile.fromString('f', 'hello')}),
      isMultipart: true,
    );
    expect(res.statusCode, 401);
    expect(res.error, isA<HttpError>());
    expect((calls, refreshed), (1, 1));
  });

  test('multipart accepts a Map that is not Map<String, dynamic>', () async {
    var body = '';
    final s = await serve((r) async {
      body = String.fromCharCodes(await r.expand((c) => c).toList());
      r.response.write('{}');
      await r.response.close();
    });
    final client = ApiClient(ApiClientConfig(baseUrl: url(s)));
    final data = <Object, Object>{'name': 'ada'};
    await client.post<Object?>('up', data, isMultipart: true);
    expect(body, contains('ada'));
  });

  test('CachedTokenStorage: logout during the first read sticks', () async {
    final slow = _SlowStorage('old');
    final cached = CachedTokenStorage(slow);
    final read = cached.getAccessToken();
    await cached.setAccessToken(null);
    slow.release.complete();
    expect(await read, isNull);
    expect(await cached.getAccessToken(), isNull);
  });

  test('a failed stream() keeps the server error body', () async {
    final s = await serve((r) async {
      r.response.statusCode = 404;
      r.response.write('{"message":"no such file"}');
      await r.response.close();
    });
    final client = ApiClient(ApiClientConfig(baseUrl: url(s)));
    final res = await client.stream('f');
    expect(res.errorMessage, 'no such file');
  });

  test('cancel completes stream() before the headers arrive', () async {
    final s = await serve((r) async {
      await Future<void>.delayed(const Duration(seconds: 5));
      await r.response.close();
    });
    final client = ApiClient(ApiClientConfig(baseUrl: url(s)));
    final token = CancelToken();
    Timer(const Duration(milliseconds: 100), token.cancel);
    final res = await client
        .stream('f', options: RequestOptions(cancelToken: token))
        .timeout(const Duration(seconds: 2));
    expect(res.error, isA<CancelError>());
  });

  test('a refresh that gets a 401 on the same client does not hang', () async {
    final s = await serve((r) async {
      r.response.statusCode = 401;
      r.response.write('{}');
      await r.response.close();
    });
    late ApiClient client;
    client = ApiClient(
      ApiClientConfig(
        baseUrl: url(s),
        tokenStorage: MemoryTokenStorage(accessToken: 'old'),
        refreshToken: () async =>
            (await client.post<Object?>('auth/refresh', {})).isSuccess,
      ),
    );
    final res = await client
        .get<Object?>('me')
        .timeout(const Duration(seconds: 3));
    expect(res.statusCode, 401);
  });
}
