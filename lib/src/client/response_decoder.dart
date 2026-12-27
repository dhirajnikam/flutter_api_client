import '../core/headers.dart';
import '../core/api_exception.dart';
import '../core/api_result.dart';
import '../core/response_type.dart';
import '../core/serialization.dart';
import '../http/http_adapter.dart';

/// Marks the [ParseError] of a success reply that was an HTML page: a captive
/// portal or an app's fallback route, not the API accepting a request.
final htmlReplies = Expando<bool>();

/// True if [body] looks like HTML / plain text rather than JSON. Shared by the
/// default `ResponseHandler` and [ResponseDecoder], so a custom handler cannot
/// change how decode errors are worded.
bool looksLikeHtmlOrText(String body) {
  final t = body.trim();
  if (t.isEmpty) return false;
  // Case-insensitive prefix match so `<!doctype html>`, `<!DOCTYPE HTML ...>`
  // and `<HTML>` are all classified as HTML. (HTML markup is case-insensitive
  // and real servers emit mixed/lower case.)
  final lower = t.toLowerCase();
  if (lower.startsWith('<!doctype html') ||
      lower.startsWith('<html') ||
      (lower.contains('<head>') && lower.contains('<body>'))) {
    return true;
  }
  if (t.length < 5 && !t.startsWith('{') && !t.startsWith('[')) {
    return true;
  }
  return false;
}

/// Turns a buffered response into the [ApiResult] a caller asked for: applies
/// the success rule, decodes the body with the configured charset and JSON
/// codec, runs the caller's decoder, and casts to `T`.
class ResponseDecoder {
  ResponseDecoder({
    required this.charset,
    required this.jsonCodec,
    required this.isSuccessStatus,
    required this.errorMessage,
  });

  final Charset charset;
  final ResponseJsonCodec jsonCodec;
  final bool Function(int statusCode) isSuccessStatus;

  /// Message for a failed response; `null` falls back to `HTTP <status>`.
  final String? Function(AdapterResponse res) errorMessage;

  /// The result for [res]. Never throws.
  ApiResult<T> read<T>(
    AdapterResponse res,
    ResponseType type,
    T Function(Object json)? decoder,
  ) {
    try {
      if (!isSuccessStatus(res.statusCode)) {
        return failure<T>(res, body: _error<T>(res, type, decoder));
      }
      final parsed = _success<T>(res, type, decoder);
      final T value;
      try {
        value = parsed as T;
      } on TypeError catch (e, st) {
        // No decoder was supplied (or it returned the wrong shape) and the
        // raw JSON does not match the requested type `T`. This is a parse /
        // contract failure, not an "unknown" error.
        throw ParseError(
          'Response body could not be cast to the expected type. '
          'Supply a `decoder` for non-primitive types.',
          cause: e,
          stackTrace: st,
        );
      }
      return Success<T>(
        value,
        statusCode: res.statusCode,
        headers: res.headers,
      );
    } on ApiException catch (e) {
      var error = e;
      final contentType = headerValue(res.headers, 'content-type') ?? '';
      if (e is ParseError && contentType.contains('text/html')) {
        // A fresh instance: the marker must not stick to a const one.
        error = ParseError(e.message, cause: e.cause, stackTrace: e.stackTrace);
        htmlReplies[error] = true;
      }
      return Failure<T>(error, statusCode: res.statusCode);
    }
  }

  /// An [HttpError] failure for [res], carrying the informational [body].
  Failure<T> failure<T>(AdapterResponse res, {Object? body}) => Failure<T>(
    HttpError(
      errorMessage(res) ?? 'HTTP ${res.statusCode}',
      statusCode: res.statusCode,
      body: body,
      headers: res.headers,
    ),
    statusCode: res.statusCode,
  );

  /// Body of a success response. Throws a [ParseError] when it cannot be
  /// decoded, so a decode failure is never reported as an unknown error.
  Object? _success<T>(
    AdapterResponse res,
    ResponseType type,
    T Function(Object json)? decoder,
  ) {
    switch (type) {
      case ResponseType.bytes:
      case ResponseType.stream:
        return res.bodyBytes;
      case ResponseType.plainText:
        return _text(res.bodyBytes);
      case ResponseType.json:
        final parsed = _json(res.bodyBytes);
        if (decoder == null || parsed == null) return parsed;
        try {
          return decoder(parsed);
        } catch (e, st) {
          throw ParseError(
            'Response decoder failed.',
            cause: e,
            stackTrace: st,
          );
        }
    }
  }

  /// Body of an error response. It is only informational (the failure is
  /// already an `HttpError`), so a missing, malformed, or HTML body degrades
  /// to `null`, and a failing [decoder] to the raw JSON.
  Object? _error<T>(
    AdapterResponse res,
    ResponseType type,
    T Function(Object json)? decoder,
  ) {
    switch (type) {
      case ResponseType.bytes:
      case ResponseType.stream:
        return res.bodyBytes;
      case ResponseType.plainText:
        try {
          return _text(res.bodyBytes);
        } on ParseError {
          return null;
        }
      case ResponseType.json:
        final Object? parsed;
        try {
          parsed = _json(res.bodyBytes);
        } on ParseError {
          return null;
        }
        if (decoder == null || parsed == null) return parsed;
        try {
          return decoder(parsed);
        } catch (_) {
          return parsed;
        }
    }
  }

  String _text(List<int> bodyBytes) {
    try {
      return charset.decode(bodyBytes);
    } on FormatException catch (e, st) {
      throw ParseError(
        'Failed to decode response body with the configured charset.',
        cause: e,
        stackTrace: st,
      );
    }
  }

  /// The parsed JSON body, or `null` when the body is empty or blank.
  Object? _json(List<int> bodyBytes) {
    if (bodyBytes.isEmpty) return null;
    final raw = _text(bodyBytes);
    if (raw.trim().isEmpty) return null;
    try {
      return jsonCodec.decode(raw);
    } on FormatException catch (e, st) {
      if (looksLikeHtmlOrText(raw)) {
        throw const ParseError(
          'Expected JSON response body but received text/html.',
        );
      }
      throw ParseError(
        'Failed to parse JSON response.',
        cause: e,
        stackTrace: st,
      );
    }
  }
}
