import 'dart:async';
import 'dart:convert';

import 'package:flutter_api_client/flutter_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

class _Stub implements HttpAdapter {
  _Stub(this.status, this.body);
  final int status;
  final Object body;

  @override
  Future<AdapterResponse> send(AdapterRequest request) async => AdapterResponse(
    statusCode: status,
    headers: const {'content-type': 'application/json'},
    bodyBytes: utf8.encode(jsonEncode(body)),
  );

  @override
  void close() {}
}

GraphQLClient _gql(int status, Object body) => GraphQLClient(
  ApiClient(
    ApiClientConfig.test(
      baseUrl: 'https://api.example.com',
      adapter: _Stub(status, body),
    ),
  ),
);

class _Socket implements WebSocketConnection {
  // ignore: close_sinks
  final incoming = StreamController<dynamic>();
  final opened = Completer<void>();
  bool closed = false;

  @override
  int? closeCode;
  @override
  String? closeReason;
  @override
  Stream<dynamic> get stream => incoming.stream;
  @override
  Future<void> get ready => opened.future;
  @override
  void add(Object frame) {}
  @override
  Future<void> close([int? code, String? reason]) async => closed = true;
}

Future<int?> _hit(String base, String path) async {
  final spec = ApiSpec(title: 't', version: '1', baseUrl: base)
    ..endpoint('GET $path', auth: false, response: ResponseExample.ok({}));
  final client = ApiClient(
    ApiClientConfig.test(baseUrl: base, adapter: SpecMockAdapter(spec)),
  );
  return (await client.get<dynamic>(path.substring(1))).statusCode;
}

void main() {
  for (final status in [401, 500]) {
    test('GraphQL $status without an envelope says why', () async {
      final res = await _gql(status, {
        'message': 'nope',
      }).query<dynamic>('{ a }', includeToken: false);
      expect(res.isSuccess, isFalse);
      expect(res.networkError, isA<HttpError>());
    });
  }

  test('a malformed GraphQL error envelope does not throw', () async {
    for (final body in <Map<String, Object?>>[
      {
        'errors': [
          {'message': 'm', 'extensions': 'x'},
        ],
      },
      {
        'errors': [
          {'message': 'm', 'locations': <String, Object?>{}},
        ],
      },
      {'data': null, 'extensions': <Object>[]},
    ]) {
      await _gql(200, body).query<dynamic>('{ a }', includeToken: false);
    }
  });

  test('the spec mock matches literal path characters', () async {
    const base = 'https://api.example.com';
    for (final path in [r'/odata/$count', '/a+b', '/Products(1)']) {
      expect(await _hit(base, path), 200, reason: path);
    }
    expect(await _hit('$base/v1/', '/users'), 200);
  });

  test('a generated test sends a body that satisfies the schema', () {
    final spec = ApiSpec(title: 't', version: '1', baseUrl: 'u')
      ..endpoint(
        'POST /login',
        request: RequestExample(
          schema: Schema.object({'email': Schema.string(required: true)}),
        ),
        response: ResponseExample.ok({}),
      );
    final source = TestGenerator(spec, specImport: 'spec.dart').generate();
    expect(source, contains("'login', {'email': 'a'}"));
  });

  test('a YAML scalar starting with a comma is quoted', () {
    final yaml = OpenApiGenerator(
      ApiSpec(title: ', and more', version: '1', baseUrl: 'u'),
    ).toYaml();
    expect(yaml, contains('title: ", and more"'));
  });

  test('dispose is not undone by a reconnecting listener', () async {
    final sockets = <_Socket>[];
    final ws = WebSocketClient<Object?>(
      url: 'ws://x',
      connector: (url, protocols) {
        final socket = _Socket();
        sockets.add(socket);
        return socket;
      },
    );
    ws.states.listen((s) {
      if (s == WebSocketState.closed) ws.connect();
    });
    ws.connect();
    await pumpEventQueue();
    sockets.last.opened.complete();
    await pumpEventQueue();
    await ws.dispose();
    await pumpEventQueue();
    expect(sockets.map((s) => s.closed), everyElement(isTrue));
  });
}
