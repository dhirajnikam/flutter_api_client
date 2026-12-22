import 'dart:typed_data';

/// Low-level response returned by an `HttpAdapter`.
class AdapterResponse {
  AdapterResponse({
    required this.statusCode,
    required this.headers,
    required this.bodyBytes,
    this.reasonPhrase,
    this.bodyStream,
  });

  final int statusCode;

  final Map<String, String> headers;

  /// Buffered response body. Empty when [bodyStream] carries the body instead.
  final Uint8List bodyBytes;

  /// HTTP reason phrase, if the transport reported one.
  final String? reasonPhrase;

  /// When non-null, the body has not been buffered into [bodyBytes] and is
  /// instead available as a live byte stream. Produced by
  /// `StreamingHttpAdapter.sendStreaming`.
  final Stream<List<int>>? bodyStream;
}
