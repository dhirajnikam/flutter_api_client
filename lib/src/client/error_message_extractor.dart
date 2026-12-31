import 'dart:convert';

import '../core/adapter_response.dart';
import '../core/serialization.dart';
import 'response_decoder.dart';

/// Turns a failed response into the message of its `HttpError`.
///
/// `ApiClient` calls [extract] only for responses its `isSuccessStatus` treats
/// as failures. [body] is the response body decoded once with the client's
/// `responseJsonCodec`, or `null` when the body is empty or cannot be decoded.
///
/// What to implement:
/// - Return the message to show, or `null` to fall back to the built-in
///   message (`HTTP <status>`).
/// - Do not throw; read `response.bodyBytes` yourself if you need the raw
///   body.
abstract interface class ErrorMessageExtractor {
  /// The error message for the failed [response], or `null` for the
  /// built-in fallback.
  String? extract(AdapterResponse response, Object? body);
}

/// Default [ErrorMessageExtractor]: reads `message` (or `error`) from a JSON
/// error envelope, and words empty, HTML / plain-text and unparseable bodies.
class DefaultErrorMessageExtractor implements ErrorMessageExtractor {
  const DefaultErrorMessageExtractor({this.charset = const Utf8Charset()});

  /// Decodes the raw response bytes for the empty-body, HTML and raw-body
  /// checks. `ApiClient` passes its configured `charset`.
  final Charset charset;

  @override
  String? extract(AdapterResponse response, Object? body) {
    try {
      final text = charset.decode(response.bodyBytes);
      final trimmed = text.trim();
      if (trimmed.isEmpty) return 'Server returned an empty response';
      if (looksLikeHtmlOrText(trimmed)) {
        return 'The server returned an invalid response. Please try again later.';
      }
      if (body is Map<String, dynamic>) {
        final message = body['message'] ?? body['error'];
        if (message != null) return _extractMessage(message);
      }
      // A codec that unwraps an envelope can drop a message that sits on the
      // envelope itself, so look at the raw body too.
      final raw = _rawMessage(text);
      if (raw != null) return _extractMessage(raw);
      if (body is Map<String, dynamic>) return _extractMessage(null);
      if (body != null) return body.toString();
      return 'Failed to parse the response. Please try again later.';
    } catch (_) {
      return 'Failed to process the response.';
    }
  }

  static Object? _rawMessage(String text) {
    try {
      final raw = jsonDecode(text);
      return raw is Map<String, dynamic>
          ? raw['message'] ?? raw['error']
          : null;
    } on FormatException {
      return null;
    }
  }

  static String _extractMessage(Object? error) {
    if (error == null) return 'An unknown error occurred.';
    if (error is String) {
      return error.isNotEmpty ? error : 'An unknown error occurred.';
    }
    if (error is List) return error.join(', ');
    if (error is Map<String, dynamic>) {
      final buf = StringBuffer();
      error.forEach((k, v) {
        if (v is List) {
          buf.writeln('$k: ${v.join(', ')}');
        } else {
          buf.writeln('$v');
        }
      });
      final out = buf.toString().trim();
      return out.isEmpty ? 'An unexpected error occurred.' : out;
    }
    return error.toString();
  }
}
