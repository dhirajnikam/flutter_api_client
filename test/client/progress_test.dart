// Upload/download progress callbacks (`onSendProgress` / `onReceiveProgress`)
// driven end-to-end: the real DefaultHttpAdapter behind the public ApiClient,
// with an injected fake http.Client.

import 'dart:async';
import 'package:flutter_api_client/flutter_api_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

/// Streams a body in discrete chunks with a known Content-Length, so the
/// adapter's receive loop reports incremental download progress.
class _ChunkedClient extends http.BaseClient {
  _ChunkedClient(this.chunks);
  final List<List<int>> chunks;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    // Consume the upload as a real HTTP client would.
    await request.finalize().drain<void>();
    final total = chunks.fold<int>(0, (s, c) => s + c.length);
    final controller = StreamController<List<int>>();
    () async {
      for (final c in chunks) {
        controller.add(c);
        await Future<void>.delayed(Duration.zero);
      }
      await controller.close();
    }();
    return http.StreamedResponse(
      controller.stream,
      200,
      contentLength: total,
      headers: const {'content-type': 'application/json'},
    );
  }

  @override
  void close() {}
}

ApiClient _clientWith(http.Client inner) => ApiClient(
      ApiClientConfig(
        baseUrl: 'https://api.example.com',
        adapter: DefaultHttpAdapter(client: inner),
      ),
    );

void main() {
  group('Feature: download progress (onReceiveProgress)', () {
    test('fires incrementally and reaches the full content length', () async {
      // '{"ok":true}' split across three chunks (11 bytes total).
      final chunks = <List<int>>[
        '{"ok'.codeUnits,
        '":tr'.codeUnits,
        'ue}'.codeUnits,
      ];
      final total = chunks.fold<int>(0, (s, c) => s + c.length);

      final received = <int>[];
      int? reportedTotal;
      final client = _clientWith(_ChunkedClient(chunks));

      final res = await client.get<Map<String, dynamic>>(
        'thing',
        options: RequestOptions(
          onReceiveProgress: (r, t) {
            received.add(r);
            reportedTotal = t;
          },
        ),
      );

      expect(res.isSuccess, true);
      expect(res.data, {'ok': true});
      expect(received, [4, 8, 11],
          reason: 'one cumulative callback per chunk, ending at the body size');
      expect(reportedTotal, total, reason: 'total is the Content-Length');
    });
  });

  group('Feature: upload progress (onSendProgress)', () {
    test('reports sent bytes reaching the request body size', () async {
      final sent = <int>[];
      int? reportedTotal;
      final client = _clientWith(_ChunkedClient(['{}'.codeUnits]));

      final res = await client.post<Map<String, dynamic>>(
        'thing',
        {'hello': 'world'},
        options: RequestOptions(
          onSendProgress: (s, t) {
            sent.add(s);
            reportedTotal = t;
          },
        ),
      );

      expect(res.isSuccess, true);
      expect(sent, isNotEmpty, reason: 'send progress must be reported');
      expect(reportedTotal, isNotNull);
      expect(reportedTotal! > 0, true, reason: 'encoded body has a length');
      expect(sent.last, reportedTotal,
          reason: 'final sent equals the total body size');
    });
  });
}
