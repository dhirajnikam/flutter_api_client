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

/// Response header the cache interceptor adds to responses it fabricated
/// itself: `hit` for a body served from the store, `miss` for the synthetic
/// 504 a `cacheOnly` miss resolves with. Informational only, kept because
/// callers read it; nothing in the package decides anything from it, since an
/// origin can send the same header. [isCacheFabricated] is what counts.
const String cacheHitHeader = 'x-fac-cache-hit';

const String cacheHitValue = 'hit';

const String cacheMissValue = 'miss';

/// A response the cache interceptor produced locally instead of the origin.
/// The type is the provenance: an origin response can never be one.
final class CacheFabricatedResponse extends AdapterResponse {
  CacheFabricatedResponse({
    required super.statusCode,
    required super.headers,
    required super.bodyBytes,
    super.reasonPhrase,
  });
}

/// Whether the cache interceptor produced [res] locally (a hit, or the
/// synthetic 504 of a `cacheOnly` miss). Such a response says nothing about
/// the origin, so it must not be retried, re-cached, or counted towards
/// origin health.
bool isCacheFabricated(AdapterResponse res) => res is CacheFabricatedResponse;

/// `InterceptedRequest.extra` key under which the auth interceptor records the
/// name of the header it wrote the token to. Anything that persists or prints
/// request headers uses it to leave the credential out, whatever the header
/// is configured to be called.
final Object credentialHeaderKey = Object();

/// Known credential headers in addition to an application's configured name.
const credentialHeaders = {
  'authorization',
  'cookie',
  'set-cookie',
  'proxy-authorization',
  'x-api-key',
  'api-key',
  'x-auth-token',
  'x-access-token',
};

/// Whether header [name] of [req] carries a credential: `Authorization`, or
/// the header the auth interceptor wrote the token to.
bool isCredentialHeader(InterceptedRequest req, String name) {
  final lower = name.toLowerCase();
  final configured = req.extra[credentialHeaderKey];
  return credentialHeaders.contains(lower) ||
      (configured is String && configured.toLowerCase() == lower);
}

/// Non-secret login generation, captured before any asynchronous work.
final Object sessionIdKey = Object();

/// The client may attach credentials even without explicit request headers.
final Object hasAuthenticationKey = Object();

/// Login generation reader for an explicitly installed auth interceptor.
final Object sessionReaderKey = Object();
