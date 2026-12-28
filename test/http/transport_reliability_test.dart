import 'dart:async';
import 'dart:io';

import 'package:flutter_api_client/flutter_api_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

class _Transport extends http.BaseClient {
  _Transport(this.handle);
  final Future<http.StreamedResponse> Function(http.BaseRequest) handle;
  int closes = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      handle(request);

  @override
  void close() => closes++;
}

void main() {
  final uri = Uri.parse('https://example.org/');
  test('redirect policy reaches transport and immediate cancel frees stream',
      () async {
    final body = StreamController<List<int>>();
    addTearDown(body.close);
    final transport = _Transport((request) async {
      expect(request.followRedirects, isFalse);
      return http.StreamedResponse(body.stream, 302);
    });
    final adapter = DefaultHttpAdapter(clientFactory: () => transport);
    final response = await adapter.sendStreaming(AdapterRequest(
      method: 'GET',
      url: uri,
      headers: const {},
      followRedirects: false,
      timeout: const Duration(seconds: 2),
    ));
    await response.bodyStream!.listen(null).cancel();
    await Future<void>.delayed(Duration.zero);
    expect(transport.closes, 1);
    expect(body.hasListener, isFalse);
  });

  test('cancellation releases late headers without closing shared client',
      () async {
    final pending = Completer<http.StreamedResponse>();
    final body = StreamController<List<int>>();
    addTearDown(body.close);
    final token = CancelToken();
    final transport = _Transport((request) => pending.future);
    final adapter = DefaultHttpAdapter(client: transport);
    addTearDown(adapter.close);
    final response = adapter.send(AdapterRequest(
      method: 'GET',
      url: uri,
      headers: const {},
      cancelToken: token,
      timeout: const Duration(seconds: 10),
    ));
    token.cancel();
    await expectLater(response.timeout(const Duration(seconds: 2)),
        throwsA(isA<CancelError>()));
    final cancelled = Completer<void>();
    body.onCancel = cancelled.complete;
    pending.complete(http.StreamedResponse(body.stream, 200));
    await cancelled.future.timeout(const Duration(seconds: 2));
    expect(transport.closes, 0);
  });

  for (final multipart in [false, true]) {
    test('upload progress follows body consumption (multipart=$multipart)',
        () async {
      final sent = <int>[];
      final sizes = <int>[];
      final transport = _Transport((request) async {
        final stream = request.finalize();
        expect(sent.where((n) => n > 0), isEmpty);
        var bytes = 0;
        await for (final chunk in stream) {
          bytes += chunk.length;
          sizes.add(bytes);
        }
        expect(bytes, request.contentLength);
        return http.StreamedResponse(const Stream.empty(), 200);
      });
      final adapter = DefaultHttpAdapter(client: transport);
      addTearDown(adapter.close);
      await adapter.send(AdapterRequest(
        method: 'POST',
        url: uri,
        headers: const {},
        timeout: const Duration(seconds: 2),
        body: multipart ? null : 'message',
        formData: multipart ? FormData.fromMap({'text': 'message'}) : null,
        isMultipart: multipart,
        onSendProgress: (n, _) => sent.add(n),
      ));
      expect(sent, [0, ...sizes]);
    });
  }

  test('stalled stream times out only while listening and releases transport',
      () async {
    final body = StreamController<List<int>>();
    addTearDown(body.close);
    final transport =
        _Transport((_) async => http.StreamedResponse(body.stream, 200));
    final adapter = DefaultHttpAdapter(clientFactory: () => transport);
    final token = CancelToken();
    final response = await adapter.sendStreaming(AdapterRequest(
      method: 'GET',
      url: uri,
      headers: const {},
      timeout: const Duration(milliseconds: 60),
      cancelToken: token,
    ));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    body.add([1]);
    final iterator = StreamIterator(response.bodyStream!);
    addTearDown(iterator.cancel);
    expect(await iterator.moveNext(), true);
    expect(iterator.current, [1]);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    body.add([2]);
    expect(await iterator.moveNext(), true);
    await expectLater(iterator.moveNext().timeout(const Duration(seconds: 2)),
        throwsA(isA<TimeoutError>()));
    await Future<void>.delayed(Duration.zero);
    expect(transport.closes, 1);
    expect(body.hasListener, isFalse);
    expect(token.listenerCount, 0);
  });

  test('default client reuses a loopback HTTP connection', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final ports = <int>[];
    server.listen((request) async {
      ports.add(request.connectionInfo!.remotePort);
      await request.drain<void>();
      request.response.write('ok');
      await request.response.close();
    });
    final adapter = DefaultHttpAdapter();
    addTearDown(adapter.close);
    for (var i = 0; i < 2; i++) {
      await adapter.send(AdapterRequest(
        method: 'GET',
        url: Uri.http('127.0.0.1:${server.port}', '/'),
        headers: const {},
        timeout: const Duration(seconds: 2),
      ));
    }
    expect(ports, hasLength(2));
    expect(ports.last, ports.first);
  });
}
