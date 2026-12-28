// Run manually with dart run tool/jsonplaceholder_smoke.dart.
// No credentials. Writes go only to JSONPlaceholder's simulated resources.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_api_client/flutter_api_client.dart';

Future<void> main() async {
  final client = ApiClient(ApiClientConfig(
    baseUrl: 'https://jsonplaceholder.typicode.com',
    connectTimeout: const Duration(seconds: 12),
  ));
  var failures = 0;
  Future<void> check(String label, Future<bool> Function() run) async {
    try {
      if (!await run()) throw StateError('unexpected response');
      stdout.writeln('PASS $label');
    } catch (error) {
      failures++;
      stderr.writeln('FAIL $label $error');
    }
  }

  dynamic expectStatus(ApiResult<dynamic> result, int code) {
    if (result.statusCode != code || !result.isSuccess) {
      throw StateError(
          'expected $code, got ${result.statusCode} ${result.error}');
    }
    return result.data;
  }

  const post = {'title': 'fac smoke', 'body': 'synthetic', 'userId': 1};
  try {
    await check('GET typed JSON and content type', () async {
      final result = await client.get<int>('posts/1',
          decoder: (value) => (value as Map)['id'] as int);
      return expectStatus(result, 200) == 1 &&
          result.headers['content-type']!.contains('application/json');
    });
    await check('GET filtered collection', () async {
      final result = await client.get<dynamic>('comments',
          options: const RequestOptions(queryParameters: {'postId': 1}));
      final rows = expectStatus(result, 200) as List;
      return rows.isNotEmpty && rows.every((item) => item['postId'] == 1);
    });
    await check('GET nested resource stream', () async {
      final result = await client.stream('posts/1/comments');
      final stream = expectStatus(result, 200) as HttpStreamResponse;
      final rows = jsonDecode(await stream.toText()) as List;
      return rows.isNotEmpty && rows.every((item) => item['postId'] == 1);
    });
    await check('POST 201 and upload progress', () async {
      var complete = false;
      final result = await client.post<dynamic>('posts', post,
          options: RequestOptions(
              onSendProgress: (n, total) => complete = n > 0 && n == total));
      final data = expectStatus(result, 201);
      return complete && data['id'] == 101 && data['title'] == post['title'];
    });
    await check('PUT 200', () async {
      final data =
          expectStatus(await client.put<dynamic>('posts/1', post), 200);
      return data['id'] == 1 && data['body'] == post['body'];
    });
    await check('PATCH 200', () async {
      final data = expectStatus(
          await client.patch<dynamic>('posts/1', {'title': post['title']}),
          200);
      return data['id'] == 1 &&
          data['title'] == post['title'] &&
          data['body'] != null;
    });
    await check(
        'DELETE 200',
        () async =>
            (expectStatus(await client.delete<dynamic>('posts/1'), 200) as Map)
                .isEmpty);
    await check('GET missing resource', () async {
      final result = await client.get<dynamic>('posts/999999');
      return result.error is HttpError && result.statusCode == 404;
    });
    await check('GET after simulated writes', () async {
      final data = expectStatus(await client.get<dynamic>('posts/1'), 200);
      return data['id'] == 1 && data['title'] != post['title'];
    });
  } finally {
    client.close();
  }
  if (failures != 0) exitCode = 1;
}
