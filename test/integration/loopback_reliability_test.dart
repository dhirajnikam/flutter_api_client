@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_api_client/flutter_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late HttpServer server;
  late String base;
  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    addTearDown(() => server.close(force: true));
  });

  test('server accepts a POST but disconnects before acknowledging it',
      () async {
    final received = <String>[];
    server.listen((request) async {
      received.add(await utf8.decoder.bind(request).join());
      (await request.response.detachSocket(writeHeaders: false)).destroy();
    });
    final store = InMemoryOfflineQueueStore();
    final client = ApiClient(ApiClientConfig(baseUrl: base, interceptors: [
      RetryInterceptor(policy: RetryPolicy()),
      OfflineQueueInterceptor(store: store),
    ]));
    addTearDown(client.close);
    final result = await client.post<dynamic>('orders', {'quantity': 1});
    expect(result.error, isA<NetworkError>());
    expect(await store.length, 0);
    expect(received.map(jsonDecode), [
      {'quantity': 1}
    ]);
  });

  test('a login change during HTTP 401 prevents sending a new credential',
      () async {
    final tokens = MemoryTokenStorage(accessToken: 'first');
    var login = 'one';
    final received = <String?>[];
    server.listen((request) async {
      received.add(request.headers.value(HttpHeaders.authorizationHeader));
      login = 'two';
      await tokens.setAccessToken('second');
      request.response.statusCode = 401;
      await request.response.close();
    });
    final client = ApiClient(ApiClientConfig(
        baseUrl: base,
        tokenStorage: tokens,
        sessionId: () => login,
        refreshToken: () async => true));
    addTearDown(client.close);
    expect((await client.get<dynamic>('private')).statusCode, 401);
    expect(received, ['Bearer first']);
  });

  test('503 retries reuse a connection and stop at the configured budget',
      () async {
    final peers = <int>[];
    server.listen((request) async {
      peers.add(request.connectionInfo!.remotePort);
      request.response.statusCode = 503;
      request.response.write('{}');
      await request.response.close();
    });
    final client = ApiClient(ApiClientConfig(baseUrl: base, interceptors: [
      RetryInterceptor(
          policy: RetryPolicy(maxAttempts: 2, baseDelay: Duration.zero)),
    ]));
    addTearDown(client.close);
    expect((await client.get<dynamic>('busy')).statusCode, 503);
    expect(peers, hasLength(2));
    expect(peers.toSet(), hasLength(1));
  });

  test('a stalled HTTP response times out after the first chunk', () async {
    server.listen((request) async {
      request.response.bufferOutput = false;
      request.response.write('event');
      await request.response.flush();
    });
    final client = ApiClient(ApiClientConfig(baseUrl: base));
    addTearDown(client.close);
    final result = await client.stream('events',
        options: const RequestOptions(timeout: Duration(seconds: 2)));
    expect(result.isSuccess, isTrue);
    await expectLater(result.data!.stream.transform(utf8.decoder),
        emitsInOrder(['event', emitsError(isA<TimeoutError>()), emitsDone]));
  });
}
