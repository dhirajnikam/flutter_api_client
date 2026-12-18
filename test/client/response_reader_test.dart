import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_api_client/flutter_api_client.dart';
import 'package:flutter_api_client/src/client/response_decoder.dart';
import 'package:flutter_test/flutter_test.dart';

bool _is2xx(int c) => c >= 200 && c < 300;
bool _only200(int c) => c == 200;
bool _below500(int c) => c < 500;

/// Codec that unwraps a `{"data": …}` envelope, to prove the configured codec
/// (not `jsonDecode`) reads both success and error bodies.
class _EnvelopeCodec implements ResponseJsonCodec {
  const _EnvelopeCodec();
  @override
  Object? decode(String source) =>
      (jsonDecode(source) as Map<String, dynamic>)['data'];
}

/// Custom handler with its own (different) HTML rule and no message logic.
class _NullHandler implements ResponseHandlerInterface {
  @override
  String? handleResponse(AdapterResponse response) => null;
  @override
  bool isHtmlOrTextResponse(String responseBody) => false;
}

class _Row {
  const _Row(
    this.name, {
    required this.status,
    required this.body,
    this.contentType = 'application/json',
    this.type = ResponseType.json,
    this.decoder,
    this.rule = _is2xx,
    this.codec = const DefaultResponseJsonCodec(),
    this.handler,
    this.cast = _Cast.dynamic_,
    required this.expect,
  });

  final String name;
  final int status;
  final Object body; // String (UTF-8 encoded) or List<int>
  final String contentType;
  final ResponseType type;
  final Object Function(Object json)? decoder;
  final bool Function(int) rule;
  final ResponseJsonCodec codec;
  final ResponseHandlerInterface? handler;
  final _Cast cast;
  final void Function(ApiResult<Object?> r) expect;
}

enum _Cast { dynamic_, string }

void Function(ApiResult<Object?>) _ok(Object? data) => (r) {
  expect(r.isSuccess, true, reason: '${r.error}');
  expect(r.data, data);
};

void Function(ApiResult<Object?>) _http(String message, {Object? body}) => (r) {
  expect(r.error, isA<HttpError>());
  expect(r.error!.message, message);
  expect((r.error! as HttpError).body, body);
};

void Function(ApiResult<Object?>) _parse(String message) => (r) {
  expect(r.error, isA<ParseError>());
  expect(r.error!.message, message);
};

final _rows = <_Row>[
  // --- success rule -------------------------------------------------------
  _Row(
    '2xx JSON is a Success',
    status: 200,
    body: '{"a":1}',
    expect: _ok({'a': 1}),
  ),
  _Row(
    'empty 204 is a Success with null data',
    status: 204,
    body: '',
    expect: _ok(null),
  ),
  _Row(
    '5xx JSON envelope message',
    status: 500,
    body: '{"message":"boom"}',
    expect: _http('boom', body: {'message': 'boom'}),
  ),
  _Row(
    'custom rule: 2xx treated as failure keeps the body message',
    status: 201,
    body: '{"message":"not yet"}',
    rule: _only200,
    expect: _http('not yet', body: {'message': 'not yet'}),
  ),
  _Row(
    'custom rule: empty 2xx treated as failure',
    status: 204,
    body: '',
    rule: _only200,
    expect: _http('Server returned an empty response'),
  ),
  _Row(
    'custom rule: 4xx treated as success',
    status: 404,
    body: '{"missing":true}',
    rule: _below500,
    expect: _ok({'missing': true}),
  ),
  _Row(
    'custom handler returning null falls back to HTTP n',
    status: 503,
    body: '{"message":"x"}',
    handler: _NullHandler(),
    expect: _http('HTTP 503', body: {'message': 'x'}),
  ),

  // --- codec --------------------------------------------------------------
  _Row(
    'configured codec reads a success body',
    status: 200,
    body: '{"data":[1,2]}',
    codec: const _EnvelopeCodec(),
    expect: _ok([1, 2]),
  ),
  _Row(
    'configured codec reads an error body and its message',
    status: 400,
    body: '{"data":{"message":"bad"}}',
    codec: const _EnvelopeCodec(),
    expect: _http('bad', body: {'message': 'bad'}),
  ),

  // --- HTML / malformed ---------------------------------------------------
  _Row(
    'HTML on 2xx is a ParseError naming text/html',
    status: 200,
    body: '<!doctype html><html></html>',
    contentType: 'text/html',
    expect: _parse('Expected JSON response body but received text/html.'),
  ),
  _Row(
    'HTML wording does not depend on the handler',
    status: 200,
    body: '<!doctype html><html></html>',
    contentType: 'text/html',
    handler: _NullHandler(),
    expect: _parse('Expected JSON response body but received text/html.'),
  ),
  _Row(
    'malformed JSON on 2xx is a ParseError',
    status: 200,
    body: '{"a":',
    expect: _parse('Failed to parse JSON response.'),
  ),
  _Row(
    'HTML on 5xx is an HttpError with a null body',
    status: 502,
    body: '<html><body>gateway</body></html>',
    contentType: 'text/html',
    expect: _http(
      'The server returned an invalid response. Please try again later.',
    ),
  ),

  // --- decoder / cast -----------------------------------------------------
  _Row(
    'decoder maps a success body',
    status: 200,
    body: '{"n":3}',
    decoder: _readN,
    expect: _ok(3),
  ),
  _Row(
    'throwing decoder on 2xx is a ParseError',
    status: 200,
    body: '{"a":1}',
    decoder: _throws,
    expect: _parse('Response decoder failed.'),
  ),
  _Row(
    'throwing decoder on 4xx keeps the raw JSON body',
    status: 422,
    body: '{"message":"invalid"}',
    decoder: _throws,
    expect: _http('invalid', body: {'message': 'invalid'}),
  ),
  _Row(
    'wrong-shape body cast to T is a ParseError',
    status: 200,
    body: '{"a":1}',
    cast: _Cast.string,
    expect: _parse(
      'Response body could not be cast to the expected type. '
      'Supply a `decoder` for non-primitive types.',
    ),
  ),

  // --- other response types -----------------------------------------------
  _Row(
    'plainText returns the string',
    status: 200,
    body: 'hello',
    contentType: 'text/plain',
    type: ResponseType.plainText,
    cast: _Cast.string,
    expect: _ok('hello'),
  ),
  _Row(
    'bytes returns raw bytes without decoding',
    status: 200,
    body: [0x00, 0xFF, 0xC3, 0x28],
    contentType: 'application/octet-stream',
    type: ResponseType.bytes,
    expect: _ok([0x00, 0xFF, 0xC3, 0x28]),
  ),
  _Row(
    'malformed UTF-8 in plainText on 2xx is a ParseError',
    status: 200,
    body: [0xC3, 0x28],
    contentType: 'text/plain',
    type: ResponseType.plainText,
    expect: _parse(
      'Failed to decode response body with the configured charset.',
    ),
  ),
];

Object _readN(Object json) => (json as Map<String, dynamic>)['n'] as Object;
Object _throws(Object json) => throw StateError('decoder boom');

void main() {
  group('ResponseDecoder.read', () {
    for (final row in _rows) {
      test(row.name, () {
        final handler =
            row.handler ??
            ResponseHandler(jsonCodec: row.codec, isSuccessStatus: row.rule);
        final reader = ResponseDecoder(
          charset: const Utf8Charset(),
          jsonCodec: row.codec,
          isSuccessStatus: row.rule,
          errorMessage: handler.handleResponse,
        );
        final body = row.body;
        final res = AdapterResponse(
          statusCode: row.status,
          headers: {'content-type': row.contentType},
          bodyBytes: Uint8List.fromList(
            body is String ? utf8.encode(body) : body as List<int>,
          ),
        );
        final ApiResult<Object?> result = switch (row.cast) {
          _Cast.dynamic_ => reader.read<dynamic>(res, row.type, row.decoder),
          _Cast.string => reader.read<String>(
            res,
            row.type,
            row.decoder as String Function(Object)?,
          ),
        };
        expect(result.statusCode, row.status);
        row.expect(result);
      });
    }
  });
}
