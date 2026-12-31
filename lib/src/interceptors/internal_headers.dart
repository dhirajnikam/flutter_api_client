import '../http/http_adapter.dart';
import 'interceptor.dart';

/// Every header starting with this prefix is reserved by the client. No
/// bundled interceptor sets one on a request; one a caller supplies is never
/// sent to the origin, persisted, or counted as part of a request's identity.
const String internalHeaderPrefix = 'x-fac-';

/// Whether [name] is a reserved internal header. Matched case-insensitively.
bool isInternalHeader(String name) =>
    name.toLowerCase().startsWith(internalHeaderPrefix);

/// Returns a copy of [headers] with every internal header removed.
Map<String, String> stripInternalHeaders(Map<String, String> headers) => {
  for (final entry in headers.entries)
    if (!isInternalHeader(entry.key)) entry.key: entry.value,
};

/// A response the cache interceptor produced locally instead of the origin.
/// The type is the provenance: an origin response can never be one.
final class CacheFabricatedResponse extends AdapterResponse {
  CacheFabricatedResponse({
    required this.hit,
    required super.statusCode,
    required super.headers,
    required super.bodyBytes,
    super.reasonPhrase,
  });

  /// `true` when the body came from the store (a hit, a revalidated 304, or
  /// the stale-on-error fallback); `false` for the synthetic `cacheOnly` 504.
  final bool hit;
}

/// Whether the cache interceptor produced [res] locally (a hit, or the
/// synthetic 504 of a `cacheOnly` miss). Such a response says nothing about
/// the origin, so it must not be retried, re-cached, or counted towards
/// origin health.
bool isCacheFabricated(AdapterResponse res) => res is CacheFabricatedResponse;

/// Whether [res] carries a body the cache interceptor served from its store.
/// Becomes `Success.fromCache`.
bool isServedFromCache(AdapterResponse res) =>
    res is CacheFabricatedResponse && res.hit;

/// `InterceptedRequest.extra` key under which the auth interceptor records the
/// name of the header it wrote the token to. Anything that persists or prints
/// request headers uses it to leave the credential out, whatever the header
/// is configured to be called.
final Object credentialHeaderKey = Object();

/// Whether header [name] of [req] carries a credential: `Authorization`, or
/// the header the auth interceptor wrote the token to.
bool isCredentialHeader(InterceptedRequest req, String name) {
  final lower = name.toLowerCase();
  final configured = req.extra[credentialHeaderKey];
  return lower == 'authorization' ||
      (configured is String && configured.toLowerCase() == lower);
}
