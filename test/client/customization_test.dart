import 'dart:convert';

import 'package:flutter_api_client/flutter_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Default headers & locale', () {
    test(
      'defaults are unchanged (Accept, Accept-Language: en, Content-Type)',
      () async {
        final mock = MockAdapter()
          ..on('POST', RegExp(r'/x$'), statusCode: 200, body: {'ok': true});
        final client = ApiClient(
          ApiClientConfig.test(
            baseUrl: 'https://api.example.com',
            adapter: mock,
          ),
        );
        await client.post<dynamic>('x', {'a': 1});
        final h = mock.received.single.headers;
        expect(h['Accept'], 'application/json');
        expect(h['Accept-Language'], 'en');
        expect(h['Content-Type'], 'application/json');
      },
    );

    test('custom locale + accept + content-type are applied', () async {
      final mock = MockAdapter()
        ..on('POST', RegExp(r'/x$'), statusCode: 200, body: {'ok': true});
      final client = ApiClient(
        ApiClientConfig(
          baseUrl: 'https://api.example.com',
          adapter: mock,
          defaultAccept: 'application/vnd.api+json',
          defaultAcceptLanguage: 'fr-CA',
          defaultContentType: 'application/json; charset=utf-8',
        ),
      );
      await client.post<dynamic>('x', {'a': 1});
      final h = mock.received.single.headers;
      expect(h['Accept'], 'application/vnd.api+json');
      expect(h['Accept-Language'], 'fr-CA');
      expect(h['Content-Type'], 'application/json; charset=utf-8');
    });

    test('defaultHeaders replaces the built-in block entirely', () async {
      final mock = MockAdapter()
        ..on('GET', RegExp(r'/x$'), statusCode: 200, body: {'ok': true});
      final client = ApiClient(
        ApiClientConfig(
          baseUrl: 'https://api.example.com',
          adapter: mock,
          defaultHeaders: const {'Accept': 'text/plain', 'X-App': 'demo'},
        ),
      );
      await client.get<dynamic>('x');
      final h = mock.received.single.headers;
      expect(h['Accept'], 'text/plain');
      expect(h['X-App'], 'demo');
      expect(h.containsKey('Accept-Language'), false);
    });

    test(
      'per-request headers still override defaults (case-insensitive)',
      () async {
        final mock = MockAdapter()
          ..on('GET', RegExp(r'/x$'), statusCode: 200, body: {'ok': true});
        final client = ApiClient(
          ApiClientConfig.test(
            baseUrl: 'https://api.example.com',
            adapter: mock,
          ),
        );
        await client.get<dynamic>(
          'x',
          options: const RequestOptions(headers: {'accept': 'text/csv'}),
        );
        final h = mock.received.single.headers;
        final acceptKeys = h.keys
            .where((k) => k.toLowerCase() == 'accept')
            .toList();
        expect(acceptKeys.length, 1);
        expect(h[acceptKeys.single], 'text/csv');
      },
    );
  });

  group('Success status predicate', () {
    test('default treats 2xx as success, others as failure', () async {
      final mock = MockAdapter()
        ..on('GET', RegExp(r'/x$'), statusCode: 201, body: {'ok': true})
        ..on('GET', RegExp(r'/moved$'), statusCode: 302, body: {'ok': false});
      final client = ApiClient(
        ApiClientConfig.test(baseUrl: 'https://api.example.com', adapter: mock),
      );
      final res = await client.get<Map<String, dynamic>>('x');
      expect(res.isSuccess, true);
      final moved = await client.get<Map<String, dynamic>>('moved');
      expect(moved.isFailure, true);
      expect(moved.statusCode, 302);
    });

    test('custom predicate can treat 3xx as success', () async {
      final mock = MockAdapter()
        ..on('GET', RegExp(r'/x$'), statusCode: 302, body: {'redirect': true});
      final client = ApiClient(
        ApiClientConfig(
          baseUrl: 'https://api.example.com',
          adapter: mock,
          isSuccessStatus: (c) => c >= 200 && c < 400,
        ),
      );
      final res = await client.get<Map<String, dynamic>>('x');
      expect(res.isSuccess, true);
      expect(res.data, {'redirect': true});
    });

    test('custom predicate can treat a 2xx as failure', () async {
      final mock = MockAdapter()
        ..on('GET', RegExp(r'/x$'), statusCode: 204, body: {'ok': true});
      final client = ApiClient(
        ApiClientConfig(
          baseUrl: 'https://api.example.com',
          adapter: mock,
          isSuccessStatus: (c) => c == 200,
        ),
      );
      final res = await client.get<dynamic>('x');
      expect(res.isSuccess, false);
      expect(res.statusCode, 204);
    });

    test('a 2xx treated as failure keeps the body message', () async {
      final mock = MockAdapter()
        ..on(
          'GET',
          RegExp(r'/x$'),
          statusCode: 201,
          body: {'message': 'not yet'},
        );
      final client = ApiClient(
        ApiClientConfig(
          baseUrl: 'https://api.example.com',
          adapter: mock,
          isSuccessStatus: (c) => c == 200,
        ),
      );
      final res = await client.get<dynamic>('x');
      expect(res.error, isA<HttpError>());
      expect(
        res.error!.message,
        'not yet',
        reason: 'was the generic "HTTP 201" before the handler got the rule',
      );
    });

    test(
      'the default handler reads error messages with the configured codec',
      () async {
        final mock = MockAdapter()
          ..on(
            'GET',
            RegExp(r'/x$'),
            statusCode: 400,
            body: {
              'data': {'message': 'bad'},
            },
          );
        final client = ApiClient(
          ApiClientConfig(
            baseUrl: 'https://api.example.com',
            adapter: mock,
            responseJsonCodec: const _EnvelopeCodec(),
          ),
        );
        final res = await client.get<dynamic>('x');
        expect(res.error!.message, 'bad');
        expect((res.error! as HttpError).body, {'message': 'bad'});
      },
    );

    test('a message on the envelope survives an unwrapping codec', () async {
      final mock = MockAdapter()
        ..on(
          'GET',
          RegExp(r'/x$'),
          statusCode: 400,
          body: {
            'message': 'outer',
            'data': {'field': 'x'},
          },
        );
      final client = ApiClient(
        ApiClientConfig(
          baseUrl: 'https://api.example.com',
          adapter: mock,
          responseJsonCodec: const _EnvelopeCodec(),
        ),
      );
      final res = await client.get<dynamic>('x');
      expect(res.error!.message, 'outer');
    });
  });

  group('Factories take the options directly', () {
    test('withToken, withStorage and test forward every option', () {
      const charset = _Latin1();
      const serializer = JsonRequestBodySerializer(charset: charset);
      const codec = _EnvelopeCodec();
      const encoder = QueryEncoder(includeNulls: true);
      bool ok(int c) => c == 299;
      final configs = [
        ApiClientConfig.withToken(
          baseUrl: 'https://a',
          getAccessToken: () async => null,
          defaultHeaders: const {'X': '1'},
          defaultAccept: 'a/b',
          defaultAcceptLanguage: 'fr',
          defaultContentType: 'c/d',
          authHeaderName: 'X-Auth',
          bodySerializer: serializer,
          responseJsonCodec: codec,
          charset: charset,
          queryEncoder: encoder,
          isSuccessStatus: ok,
        ),
        ApiClientConfig.withStorage(
          baseUrl: 'https://a',
          tokenStorage: MemoryTokenStorage(),
          defaultHeaders: const {'X': '1'},
          defaultAccept: 'a/b',
          defaultAcceptLanguage: 'fr',
          defaultContentType: 'c/d',
          authHeaderName: 'X-Auth',
          bodySerializer: serializer,
          responseJsonCodec: codec,
          charset: charset,
          queryEncoder: encoder,
          isSuccessStatus: ok,
        ),
        ApiClientConfig.test(
          baseUrl: 'https://a',
          adapter: MockAdapter(),
          defaultHeaders: const {'X': '1'},
          defaultAccept: 'a/b',
          defaultAcceptLanguage: 'fr',
          defaultContentType: 'c/d',
          authHeaderName: 'X-Auth',
          bodySerializer: serializer,
          responseJsonCodec: codec,
          charset: charset,
          queryEncoder: encoder,
          isSuccessStatus: ok,
        ),
      ];
      for (final c in configs) {
        expect(c.defaultHeaders, {'X': '1'});
        expect(c.defaultAccept, 'a/b');
        expect(c.defaultAcceptLanguage, 'fr');
        expect(c.defaultContentType, 'c/d');
        expect(c.authHeaderName, 'X-Auth');
        expect(c.bodySerializer, same(serializer));
        expect(c.responseJsonCodec, same(codec));
        expect(c.charset, same(charset));
        expect(c.queryEncoder, same(encoder));
        expect(c.isSuccessStatus(299), isTrue);
        expect(c.isSuccessStatus(200), isFalse);
      }
    });

    test('factory defaults match the main constructor', () {
      final f = ApiClientConfig.test(
        baseUrl: 'https://a',
        adapter: MockAdapter(),
      );
      final c = ApiClientConfig(baseUrl: 'https://a');
      expect(f.defaultHeaders, c.defaultHeaders);
      expect(f.defaultAccept, c.defaultAccept);
      expect(f.defaultAcceptLanguage, c.defaultAcceptLanguage);
      expect(f.defaultContentType, c.defaultContentType);
      expect(f.authHeaderName, c.authHeaderName);
      expect(f.isSuccessStatus(204), isTrue);
      expect(f.isSuccessStatus(300), isFalse);
    });
  });
}

/// Unwraps a `{"data": …}` envelope.
class _EnvelopeCodec implements ResponseJsonCodec {
  const _EnvelopeCodec();
  @override
  Object? decode(String source) =>
      (const DefaultResponseJsonCodec().decode(source)
          as Map<String, dynamic>)['data'];
}

class _Latin1 implements Charset {
  const _Latin1();
  @override
  String decode(List<int> bytes) => latin1.decode(bytes);
  @override
  List<int> encode(String text) => latin1.encode(text);
}
