import '../auth/token_storage.dart';
import '../core/query.dart';
import '../core/serialization.dart';
import '../http/http_adapter.dart';
import '../interceptors/cache/cache_interceptor.dart';
import '../interceptors/circuit_breaker/circuit_breaker_interceptor.dart';
import '../interceptors/dedup/dedup_interceptor.dart';
import '../interceptors/interceptor.dart';
import '../interceptors/offline_queue/offline_queue_interceptor.dart';
import '../interceptors/retry/retry_interceptor.dart';
import 'error_message_extractor.dart';

bool _defaultIsSuccessStatus(int statusCode) =>
    statusCode >= 200 && statusCode < 300;

/// Configuration for [ApiClient].
class ApiClientConfig {
  ApiClientConfig({
    required this.baseUrl,
    this.tokenStorage,
    this.getAccessToken,
    this.refreshToken,
    this.extraHeaders = const {},
    this.connectTimeout = const Duration(seconds: 30),
    this.authScheme = 'Bearer',
    this.maxRequestBodyBytes,
    this.maxResponseBodyBytes,
    this.errorMessageExtractor,
    this.interceptors = const [],
    this.attemptInterceptors = const [],
    this.dedup,
    this.cache,
    this.offlineQueue,
    this.circuitBreaker,
    this.retry,
    this.adapter,
    this.defaultHeaders,
    this.defaultAccept = _json,
    this.defaultAcceptLanguage = _language,
    this.defaultContentType = _json,
    this.authHeaderName = _authHeader,
    this.bodySerializer = const JsonRequestBodySerializer(),
    this.responseJsonCodec = const DefaultResponseJsonCodec(),
    this.charset = const Utf8Charset(),
    this.queryEncoder = const QueryEncoder(),
    bool Function(int statusCode)? isSuccessStatus,
  }) : isSuccessStatus = isSuccessStatus ?? _defaultIsSuccessStatus {
    _rejectBundled(interceptors, 'interceptors');
    _rejectBundled(attemptInterceptors, 'attemptInterceptors');
  }

  /// The bundled interceptors have a slot each, which fixes their place in
  /// the chain. Listing one would put it somewhere else, so it is an error.
  static void _rejectBundled(List<Interceptor> list, String name) {
    for (final i in list) {
      final slot = switch (i) {
        DedupInterceptor() => 'dedup',
        CacheInterceptor() => 'cache',
        OfflineQueueInterceptor() => 'offlineQueue',
        CircuitBreakerInterceptor() => 'circuitBreaker',
        RetryInterceptor() => 'retry',
        _ => null,
      };
      if (slot != null) {
        throw ArgumentError.value(
          i,
          name,
          '${i.runtimeType} goes in the `$slot:` slot, not in `$name:`',
        );
      }
    }
  }

  static const _json = 'application/json';
  static const _language = 'en';
  static const _authHeader = 'Authorization';

  /// Base URL every endpoint is resolved against.
  final String baseUrl;

  /// Token store used by the built-in auth interceptor. Mutually exclusive
  /// with [getAccessToken].
  final TokenStorage? tokenStorage;

  /// Supplies the access token on demand. Mutually exclusive with
  /// [tokenStorage].
  final Future<String?> Function()? getAccessToken;

  /// Called on a 401 to refresh credentials; returns true if it succeeded.
  final Future<bool> Function()? refreshToken;

  /// Headers added to every request.
  final Map<String, String> extraHeaders;

  /// Default per-request timeout.
  final Duration connectTimeout;

  /// Authorization scheme prefix (e.g. `Bearer`). Empty sends a bare token.
  final String authScheme;

  /// Rejects requests whose encoded body exceeds this many bytes.
  final int? maxRequestBodyBytes;

  /// Rejects responses whose buffered body exceeds this many bytes.
  final int? maxResponseBodyBytes;

  /// Builds the `HttpError` message for responses [isSuccessStatus] treats as
  /// failures. Defaults to [DefaultErrorMessageExtractor] with [charset].
  final ErrorMessageExtractor? errorMessageExtractor;

  /// Custom interceptors that run once per call, in list order, after the
  /// auto-configured auth interceptor and before [dedup] and [cache].
  ///
  /// Headers they add are part of the request the cache and dedup key on, so
  /// put tenant or locale headers here. They run again only when the whole
  /// call restarts (an auth refresh after a 401), not on a [retry] attempt.
  ///
  /// The chain, outermost first: auth → [interceptors] → [dedup] → [cache] →
  /// [offlineQueue] → [circuitBreaker] → [retry] → [attemptInterceptors] →
  /// transport.
  ///
  /// The five bundled interceptors (and their subclasses) are rejected with
  /// an [ArgumentError]: use their slots.
  final List<Interceptor> interceptors;

  /// Custom interceptors that run on every attempt, in list order, inside
  /// [retry] and next to the transport. Use them for the loggers
  /// (`PrettyLogger`, `CurlLogger`) and for request signing.
  ///
  /// They run on a copy of each attempt's request, so headers they add are
  /// not part of the cache or dedup key and are not stored with a queued
  /// offline write (a replay is signed afresh). They see only attempts that
  /// reach the transport: a cache hit or a circuit-breaker fail-fast never
  /// gets to them. Bundled interceptors are rejected as for [interceptors].
  final List<Interceptor> attemptInterceptors;

  /// Collapses identical in-flight requests. Outside [cache], so followers
  /// share the leader's whole call, retries included.
  final DedupInterceptor? dedup;

  /// Response cache. Outside [offlineQueue] and [retry]: a hit skips the
  /// network, and a stale-on-error fallback runs only after retries are spent.
  final CacheInterceptor? cache;

  /// Queues writes that fail offline. Outside [circuitBreaker] and [retry], so
  /// only a call's final failure is queued, once.
  final OfflineQueueInterceptor? offlineQueue;

  /// Fails fast while a host is down. Outside [retry], so a call that fails
  /// after its retries counts as one failure.
  final CircuitBreakerInterceptor? circuitBreaker;

  /// Retries failed attempts. A retry passes through the slots again on the
  /// way out (so an open [circuitBreaker] can cut it short), but the slots
  /// see only the final outcome on the way back. [interceptors] see the call
  /// once, and [attemptInterceptors] see every attempt.
  final RetryInterceptor? retry;

  /// Transport. Defaults to [DefaultHttpAdapter] when omitted.
  final HttpAdapter? adapter;

  /// When non-null, replaces the entire built-in default-header block
  /// (`Accept`, `Accept-Language`, and — for non-multipart — `Content-Type`).
  /// Per-request `headers`/`extraHeaders` still override these. When null, the
  /// granular [defaultAccept]/[defaultAcceptLanguage]/[defaultContentType]
  /// fields are used.
  final Map<String, String>? defaultHeaders;

  /// Default `Accept` header. Ignored when [defaultHeaders] is set.
  final String defaultAccept;

  /// Default `Accept-Language` header (the client's locale). Ignored when
  /// [defaultHeaders] is set.
  final String defaultAcceptLanguage;

  /// Default `Content-Type` for non-multipart requests. Ignored when
  /// [defaultHeaders] is set.
  final String defaultContentType;

  /// Header the auth token is written to by the built-in auth interceptor.
  /// Defaults to `Authorization`.
  final String authHeaderName;

  /// Encodes request bodies before they reach the transport. Defaults to JSON.
  final RequestBodySerializer bodySerializer;

  /// Parses JSON response bodies. Defaults to `dart:convert`'s `jsonDecode`.
  final ResponseJsonCodec responseJsonCodec;

  /// Charset used to decode response bytes. Defaults to UTF-8. Request bodies
  /// are encoded by [bodySerializer]; pass
  /// `JsonRequestBodySerializer(charset: …)` to match.
  final Charset charset;

  /// Serializes URL query parameters. Defaults to repeated-key lists and
  /// bracketed nested maps.
  final QueryEncoder queryEncoder;

  /// Decides whether a response status code is a success (`Success`) or a
  /// failure (`Failure`). Defaults to `200 <= code < 300`.
  final bool Function(int statusCode) isSuccessStatus;

  /// Config whose auth token comes from a [getAccessToken] callback.
  ///
  /// The remaining options mean the same as on the main constructor.
  factory ApiClientConfig.withToken({
    required String baseUrl,
    required Future<String?> Function() getAccessToken,
    Future<bool> Function()? refreshToken,
    Map<String, String> extraHeaders = const {},
    Duration connectTimeout = const Duration(seconds: 30),
    String authScheme = 'Bearer',
    int? maxRequestBodyBytes,
    int? maxResponseBodyBytes,
    List<Interceptor> interceptors = const [],
    List<Interceptor> attemptInterceptors = const [],
    DedupInterceptor? dedup,
    CacheInterceptor? cache,
    OfflineQueueInterceptor? offlineQueue,
    CircuitBreakerInterceptor? circuitBreaker,
    RetryInterceptor? retry,
    Map<String, String>? defaultHeaders,
    String defaultAccept = _json,
    String defaultAcceptLanguage = _language,
    String defaultContentType = _json,
    String authHeaderName = _authHeader,
    RequestBodySerializer bodySerializer = const JsonRequestBodySerializer(),
    ResponseJsonCodec responseJsonCodec = const DefaultResponseJsonCodec(),
    Charset charset = const Utf8Charset(),
    QueryEncoder queryEncoder = const QueryEncoder(),
    bool Function(int statusCode)? isSuccessStatus,
  }) => ApiClientConfig(
    baseUrl: baseUrl,
    getAccessToken: getAccessToken,
    refreshToken: refreshToken,
    extraHeaders: extraHeaders,
    connectTimeout: connectTimeout,
    authScheme: authScheme,
    maxRequestBodyBytes: maxRequestBodyBytes,
    maxResponseBodyBytes: maxResponseBodyBytes,
    interceptors: interceptors,
    attemptInterceptors: attemptInterceptors,
    dedup: dedup,
    cache: cache,
    offlineQueue: offlineQueue,
    circuitBreaker: circuitBreaker,
    retry: retry,
    defaultHeaders: defaultHeaders,
    defaultAccept: defaultAccept,
    defaultAcceptLanguage: defaultAcceptLanguage,
    defaultContentType: defaultContentType,
    authHeaderName: authHeaderName,
    bodySerializer: bodySerializer,
    responseJsonCodec: responseJsonCodec,
    charset: charset,
    queryEncoder: queryEncoder,
    isSuccessStatus: isSuccessStatus,
  );

  /// Config whose auth token is read from (and refreshed into) [tokenStorage].
  ///
  /// The remaining options mean the same as on the main constructor.
  factory ApiClientConfig.withStorage({
    required String baseUrl,
    required TokenStorage tokenStorage,
    Future<bool> Function()? refreshToken,
    Map<String, String> extraHeaders = const {},
    Duration connectTimeout = const Duration(seconds: 30),
    String authScheme = 'Bearer',
    int? maxRequestBodyBytes,
    int? maxResponseBodyBytes,
    List<Interceptor> interceptors = const [],
    List<Interceptor> attemptInterceptors = const [],
    DedupInterceptor? dedup,
    CacheInterceptor? cache,
    OfflineQueueInterceptor? offlineQueue,
    CircuitBreakerInterceptor? circuitBreaker,
    RetryInterceptor? retry,
    Map<String, String>? defaultHeaders,
    String defaultAccept = _json,
    String defaultAcceptLanguage = _language,
    String defaultContentType = _json,
    String authHeaderName = _authHeader,
    RequestBodySerializer bodySerializer = const JsonRequestBodySerializer(),
    ResponseJsonCodec responseJsonCodec = const DefaultResponseJsonCodec(),
    Charset charset = const Utf8Charset(),
    QueryEncoder queryEncoder = const QueryEncoder(),
    bool Function(int statusCode)? isSuccessStatus,
  }) => ApiClientConfig(
    baseUrl: baseUrl,
    tokenStorage: tokenStorage,
    refreshToken: refreshToken,
    extraHeaders: extraHeaders,
    connectTimeout: connectTimeout,
    authScheme: authScheme,
    maxRequestBodyBytes: maxRequestBodyBytes,
    maxResponseBodyBytes: maxResponseBodyBytes,
    interceptors: interceptors,
    attemptInterceptors: attemptInterceptors,
    dedup: dedup,
    cache: cache,
    offlineQueue: offlineQueue,
    circuitBreaker: circuitBreaker,
    retry: retry,
    defaultHeaders: defaultHeaders,
    defaultAccept: defaultAccept,
    defaultAcceptLanguage: defaultAcceptLanguage,
    defaultContentType: defaultContentType,
    authHeaderName: authHeaderName,
    bodySerializer: bodySerializer,
    responseJsonCodec: responseJsonCodec,
    charset: charset,
    queryEncoder: queryEncoder,
    isSuccessStatus: isSuccessStatus,
  );

  /// Config with no auth, wired to an injected [adapter] (e.g. a mock) for
  /// tests.
  ///
  /// The remaining options mean the same as on the main constructor.
  factory ApiClientConfig.test({
    required String baseUrl,
    required HttpAdapter adapter,
    int? maxRequestBodyBytes,
    int? maxResponseBodyBytes,
    List<Interceptor> interceptors = const [],
    List<Interceptor> attemptInterceptors = const [],
    DedupInterceptor? dedup,
    CacheInterceptor? cache,
    OfflineQueueInterceptor? offlineQueue,
    CircuitBreakerInterceptor? circuitBreaker,
    RetryInterceptor? retry,
    Map<String, String>? defaultHeaders,
    String defaultAccept = _json,
    String defaultAcceptLanguage = _language,
    String defaultContentType = _json,
    String authHeaderName = _authHeader,
    RequestBodySerializer bodySerializer = const JsonRequestBodySerializer(),
    ResponseJsonCodec responseJsonCodec = const DefaultResponseJsonCodec(),
    Charset charset = const Utf8Charset(),
    QueryEncoder queryEncoder = const QueryEncoder(),
    bool Function(int statusCode)? isSuccessStatus,
  }) => ApiClientConfig(
    baseUrl: baseUrl,
    adapter: adapter,
    maxRequestBodyBytes: maxRequestBodyBytes,
    maxResponseBodyBytes: maxResponseBodyBytes,
    interceptors: interceptors,
    attemptInterceptors: attemptInterceptors,
    dedup: dedup,
    cache: cache,
    offlineQueue: offlineQueue,
    circuitBreaker: circuitBreaker,
    retry: retry,
    defaultHeaders: defaultHeaders,
    defaultAccept: defaultAccept,
    defaultAcceptLanguage: defaultAcceptLanguage,
    defaultContentType: defaultContentType,
    authHeaderName: authHeaderName,
    bodySerializer: bodySerializer,
    responseJsonCodec: responseJsonCodec,
    charset: charset,
    queryEncoder: queryEncoder,
    isSuccessStatus: isSuccessStatus,
  );
}
