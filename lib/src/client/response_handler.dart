import 'dart:convert';

import '../core/serialization.dart';
import '../http/http_adapter.dart';
import 'response_decoder.dart';

/// Pluggable response error message extractor.
abstract class ResponseHandlerInterface {
  /// Returns an error message for non-2xx responses, null otherwise.
  String? handleResponse(AdapterResponse response);

  /// True if the body looks like HTML/plain text instead of JSON.
  ///
  /// No longer consulted by `ApiClient`: decode errors use the built-in check,
  /// so a custom handler cannot change their wording.
  @Deprecated(
    'No longer called by ApiClient; implement handleResponse only. '
    'To be removed from the interface in 2.0.0.',
  )
  bool isHtmlOrTextResponse(String responseBody);
}

/// Default response handler that extracts a human-readable message from a
/// JSON error envelope and detects HTML / plain-text bodies.
class ResponseHandler implements ResponseHandlerInterface {
  const ResponseHandler({
    this.charset = const Utf8Charset(),
    this.jsonCodec = const DefaultResponseJsonCodec(),
    this.isSuccessStatus,
  });

  /// Decodes response bytes before message extraction. Malformed bytes
  /// degrade to a generic message rather than throwing.
  final Charset charset;

  /// Parses the error body. `ApiClient` passes its `responseJsonCodec`.
  final ResponseJsonCodec jsonCodec;

  /// Which statuses count as success (no message). Defaults to
  /// `200 <= code < 300`; `ApiClient` passes its `isSuccessStatus`.
  final bool Function(int statusCode)? isSuccessStatus;

  @override
  String? handleResponse(AdapterResponse res) {
    final isSuccess =
        isSuccessStatus?.call(res.statusCode) ??
        (res.statusCode >= 200 && res.statusCode < 300);
    try {
      final body = charset.decode(res.bodyBytes);

      final trimmed = body.trim();
      if (trimmed.isEmpty) {
        return isSuccess ? null : 'Server returned an empty response';
      }
      if (isHtmlOrTextResponse(trimmed)) {
        return 'The server returned an invalid response. Please try again later.';
      }
      try {
        final decoded = jsonCodec.decode(body);
        if (isSuccess) return null;
        if (decoded is Map<String, dynamic>) {
          final message = decoded['message'] ?? decoded['error'];
          if (message != null) return _extractMessage(message);
        }
        // A codec that unwraps an envelope can drop a message that sits on
        // the envelope itself (1.11 read the raw body), so look there too.
        final raw = _rawMessage(body);
        if (raw != null) return _extractMessage(raw);
        return decoded is Map<String, dynamic>
            ? _extractMessage(null)
            : decoded.toString();
      } on FormatException {
        return isSuccess
            ? null
            : 'Failed to parse the response. Please try again later.';
      }
    } catch (_) {
      return 'Failed to process the response.';
    }
  }

  static Object? _rawMessage(String body) {
    try {
      final raw = jsonDecode(body);
      return raw is Map<String, dynamic>
          ? raw['message'] ?? raw['error']
          : null;
    } on FormatException {
      return null;
    }
  }

  String _extractMessage(dynamic error) {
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

  @override
  bool isHtmlOrTextResponse(String body) => looksLikeHtmlOrText(body);
}
