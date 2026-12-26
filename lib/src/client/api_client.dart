import 'dart:typed_data';

import '../auth/auth_interceptor.dart';
import '../auth/token_storage.dart';
import '../core/api_exception.dart';
import '../core/api_result.dart';
import '../core/form_data.dart';
import '../core/query.dart';
import '../core/request_options.dart';
import '../core/response_type.dart';
import '../http/credential_header.dart';
import '../http/default_http_adapter.dart';
import '../http/http_adapter.dart';
import '../http/http_stream_response.dart';
import '../interceptors/interceptor.dart';
import '../interceptors/interceptor_chain.dart';
import '../interceptors/internal_headers.dart';
import '../interceptors/offline_queue/offline_queue_interceptor.dart';
import '../interceptors/seeded_extra.dart';
import 'error_message_extractor.dart';
import 'api_client_config.dart';
import 'response_decoder.dart';

/// HTTP API client with pluggable transport, interceptors, retries, caching,
/// dedup, refresh-queue auth, and spec-driven mocks.
///
/// Requests run through a fixed chain, outermost first: auth →
/// `interceptors` → dedup → cache → offline queue → circuit breaker → retry →
/// `attemptInterceptors` → transport. See [ApiClientConfig.interceptors].
///
/// Every method returns an [ApiResult]; transport, HTTP, and decode failures
/// are surfaced as a [Failure], never thrown. Pass a `decoder` to turn the
/// JSON body into `T`; without one, `T` must match the raw decoded shape.
class ApiClient {
  ApiClient(ApiClientConfig config)
    : _config = config,
      _adapter = config.adapter ?? DefaultHttpAdapter(),
      // Only the default extractor gets the configured charset; a caller's
      // own extractor is used verbatim.
      _errorMessageExtractor =
          config.errorMessageExtractor ??
          DefaultErrorMessageExtractor(charset: config.charset),
      _chain = InterceptorChain([
        ..._autoAuthInterceptor(config),
        ...config.interceptors,
      ]),
      _slotChain = InterceptorChain([
        ?config.dedup,
        ?config.cache,
        ?config.offlineQueue,
        ?config.circuitBreaker,
        ?config.retry,
      ]),
      _attemptChain = InterceptorChain(config.attemptInterceptors);

  final ApiClientConfig _config;
  final HttpAdapter _adapter;
  final ErrorMessageExtractor _errorMessageExtractor;

  // Three chains, each the next one's transport, so the order is fixed and
  // each part sees what it should:
  //
  // * [_chain]: auth and the once-per-call `interceptors`. A retry restarts
  //   only the chain it is in, so these run once per call.
  // * [_slotChain]: the slots, as one flat chain. A retry passes through the
  //   slots again on the way out (an open breaker can cut it short); on the
  //   way back the slots outside retry see only the final outcome.
  // * [_attemptChain]: `attemptInterceptors`, on a copy of each attempt's
  //   request, so headers they add (a signature, say) never reach the cache
  //   or dedup key or a queued offline write.
  final InterceptorChain _chain;
  final InterceptorChain _slotChain;
  final InterceptorChain _attemptChain;

  late final _decoder = ResponseDecoder(
    charset: _config.charset,
    jsonCodec: _config.responseJsonCodec,
    isSuccessStatus: _config.isSuccessStatus,
    errorMessage: _errorMessageExtractor.extract,
  );

  static List<Interceptor> _autoAuthInterceptor(ApiClientConfig c) {
    final getAccessToken = c.getAccessToken;
    final storage =
        c.tokenStorage ??
        (getAccessToken == null ? null : _CallbackTokenStorage(getAccessToken));
    if (storage == null) return const [];
    return [
      AuthInterceptor(
        storage: storage,
        refresh: c.refreshToken,
        authScheme: c.authScheme,
        headerName: c.authHeaderName,
      ),
    ];
  }

  /// The transport this client sends through.
  HttpAdapter get adapter => _adapter;

  /// The interceptor in the [ApiClientConfig.offlineQueue] slot, or `null`.
  /// `OfflineMutations` and `OfflineSyncManager` reach the queue through it.
  OfflineQueueInterceptor? get offlineQueue => _config.offlineQueue;

  /// Sends a request with an arbitrary HTTP [method]. [get], [post], [put],
  /// [patch], [delete] and [query] are shorthands for this.
  Future<ApiResult<T>> request<T>(
    String method,
    String endpoint, {
    dynamic data,
    bool includeToken = true,
    bool isMultipart = false,
    RequestOptions? options,
    T Function(Object json)? decoder,
  }) => _guard(() async {
    final res = await _run(
      method,
      endpoint,
      data: data,
      includeToken: includeToken,
      isMultipart: isMultipart,
      options: options,
      transport: _transport,
    );
    return _decoder.read<T>(
      res,
      options?.responseType ?? ResponseType.json,
      decoder,
    );
  });

  /// Sends a GET to [endpoint].
  Future<ApiResult<T>> get<T>(
    String endpoint, {
    bool includeToken = true,
    RequestOptions? options,
    T Function(Object json)? decoder,
  }) => request<T>(
    'GET',
    endpoint,
    includeToken: includeToken,
    options: options,
    decoder: decoder,
  );

  /// Sends a POST with [data] as the body, or as multipart when [isMultipart].
  Future<ApiResult<T>> post<T>(
    String endpoint,
    dynamic data, {
    bool includeToken = true,
    bool isMultipart = false,
    RequestOptions? options,
    T Function(Object json)? decoder,
  }) => request<T>(
    'POST',
    endpoint,
    data: data,
    includeToken: includeToken,
    isMultipart: isMultipart,
    options: options,
    decoder: decoder,
  );

  /// Sends a PUT with [data] as the body, or as multipart when [isMultipart].
  Future<ApiResult<T>> put<T>(
    String endpoint,
    dynamic data, {
    bool includeToken = true,
    bool isMultipart = false,
    RequestOptions? options,
    T Function(Object json)? decoder,
  }) => request<T>(
    'PUT',
    endpoint,
    data: data,
    includeToken: includeToken,
    isMultipart: isMultipart,
    options: options,
    decoder: decoder,
  );

  /// Sends a PATCH with [data] as the body, or as multipart when [isMultipart].
  Future<ApiResult<T>> patch<T>(
    String endpoint,
    dynamic data, {
    bool includeToken = true,
    bool isMultipart = false,
    RequestOptions? options,
    T Function(Object json)? decoder,
  }) => request<T>(
    'PATCH',
    endpoint,
    data: data,
    includeToken: includeToken,
    isMultipart: isMultipart,
    options: options,
    decoder: decoder,
  );

  /// Sends a DELETE to [endpoint].
  Future<ApiResult<T>> delete<T>(
    String endpoint, {
    bool includeToken = true,
    RequestOptions? options,
    T Function(Object json)? decoder,
  }) => request<T>(
    'DELETE',
    endpoint,
    includeToken: includeToken,
    options: options,
    decoder: decoder,
  );

  /// Sends a QUERY with [data] as the request body.
  ///
  /// QUERY is a safe, idempotent, cacheable method — like GET, but it carries
  /// a request body so complex queries can be expressed without cramming them
  /// into the URL. Standardized in RFC 10008:
  /// <https://www.rfc-editor.org/rfc/rfc10008.html>.
  Future<ApiResult<T>> query<T>(
    String endpoint,
    dynamic data, {
    bool includeToken = true,
    RequestOptions? options,
    T Function(Object json)? decoder,
  }) => request<T>(
    'QUERY',
    endpoint,
    data: data,
    includeToken: includeToken,
    options: options,
    decoder: decoder,
  );

  /// Sends a request and returns the response body as a live byte stream
  /// instead of buffering it. Use for large downloads or incremental
  /// (SSE/NDJSON) bodies.
  ///
  /// Runs the full interceptor chain (so auth, retries, and headers apply),
  /// but cache and dedup pass streaming responses through untouched since an
  /// unbuffered body cannot be stored or shared.
  Future<ApiResult<HttpStreamResponse>> stream(
    String endpoint, {
    String method = 'GET',
    dynamic data,
    bool includeToken = true,
    RequestOptions? options,
  }) => _guard(() async {
    final res = await _run(
      method,
      endpoint,
      data: data,
      includeToken: includeToken,
      options: options,
      transport: _streamTransport,
    );
    if (_config.isSuccessStatus(res.statusCode)) {
      return Success<HttpStreamResponse>(
        HttpStreamResponse(
          statusCode: res.statusCode,
          headers: res.headers,
          stream: res.bodyStream ?? Stream<List<int>>.value(res.bodyBytes),
        ),
        statusCode: res.statusCode,
        headers: res.headers,
        fromCache: isServedFromCache(res),
      );
    }
    // The caller receives a Failure and never consumes the body, so read it
    // here: the error message is in it, and reading drives the adapter's
    // cleanup.
    return _httpFailure(
      await _buffered(res, options?.timeout ?? _config.connectTimeout),
    );
  });

  /// [res] with its `bodyStream` read into `bodyBytes`, giving up after
  /// [timeout] of silence or 1 MiB. What arrived by then is kept.
  Future<AdapterResponse> _buffered(
    AdapterResponse res,
    Duration timeout,
  ) async {
    final body = res.bodyStream;
    if (body == null) return res;
    final bytes = BytesBuilder();
    try {
      await for (final chunk in body.timeout(timeout)) {
        bytes.add(chunk);
        if (bytes.length > 1 << 20) break;
      }
    } catch (_) {}
    return AdapterResponse(
      statusCode: res.statusCode,
      headers: res.headers,
      bodyBytes: bytes.takeBytes(),
      reasonPhrase: res.reasonPhrase,
    );
  }

  /// Turns anything thrown while sending into a [Failure], so no request
  /// method ever throws.
  Future<ApiResult<T>> _guard<T>(Future<ApiResult<T>> Function() send) async {
    try {
      return await send();
    } on ApiException catch (e) {
      return Failure<T>(e);
    } catch (e, st) {
      return Failure<T>(UnknownError(e.toString(), cause: e, stackTrace: st));
    }
  }

  Failure<T> _httpFailure<T>(AdapterResponse res) => _decoder.failure<T>(res);

  Future<AdapterResponse> _run(
    String method,
    String endpoint, {
    required dynamic data,
    required bool includeToken,
    bool isMultipart = false,
    required RequestOptions? options,
    required Transport transport,
  }) {
    final resolvedOptions = _resolveOptions(options, includeToken);
    return _chain.run(
      request: InterceptedRequest(
        method: method.toUpperCase(),
        endpoint: endpoint,
        headers: _buildHeaders(resolvedOptions, isMultipart: isMultipart),
        options: resolvedOptions,
        data: data,
        isMultipart: isMultipart,
        extra: _seed(options),
      ),
      transport: (req) => _slotChain.run(
        request: req,
        transport: (attempt) =>
            _attemptChain.run(request: attempt.copy(), transport: transport),
      ),
    );
  }

  static Map<Object, Object?>? _seed(RequestOptions? options) {
    final seed = options == null ? null : seededExtra[options];
    return seed == null ? null : Map.of(seed);
  }

  Future<AdapterResponse> _transport(InterceptedRequest req) =>
      _adapter.send(_adapterRequest(req));

  Future<AdapterResponse> _streamTransport(InterceptedRequest req) async {
    final Object adapter = _adapter;
    if (adapter is StreamingHttpAdapter) {
      return adapter.sendStreaming(_adapterRequest(req));
    }
    // Adapter can't stream: buffer once and expose the bytes as a stream so
    // `stream()` still works (just without the memory benefit).
    final res = await _transport(req);
    return AdapterResponse(
      statusCode: res.statusCode,
      headers: res.headers,
      bodyBytes: res.bodyBytes,
      reasonPhrase: res.reasonPhrase,
      bodyStream: Stream<List<int>>.value(res.bodyBytes),
    );
  }

  AdapterRequest _adapterRequest(InterceptedRequest req) {
    final payload = _buildPayload(req.data, isMultipart: req.isMultipart);
    final request = AdapterRequest(
      method: req.method,
      url: buildUri(
        baseUrl: req.options.baseUrlOverride ?? _config.baseUrl,
        endpoint: req.endpoint,
        queryParameters: req.options.queryParameters,
        encoder: _config.queryEncoder,
      ),
      headers: stripInternalHeaders(req.headers),
      body: payload.body,
      formData: payload.formData,
      isMultipart: req.isMultipart,
      timeout: req.options.timeout ?? _config.connectTimeout,
      cancelToken: req.options.cancelToken,
      onSendProgress: req.options.onSendProgress,
      onReceiveProgress: req.options.onReceiveProgress,
      maxRequestBodyBytes: req.options.maxRequestBodyBytes,
      maxResponseBodyBytes: req.options.maxResponseBodyBytes,
    );
    final credential = req.extra[credentialHeaderKey];
    if (credential is String) credentialHeaderOf[request] = credential;
    return request;
  }

  RequestOptions _resolveOptions(RequestOptions? options, bool includeToken) {
    // Fail-safe AND: the token is attached only when BOTH the method argument
    // and the per-request options permit it, so the options default (`true`)
    // can never override an explicit `includeToken: false` and leak the
    // Authorization header onto a request the caller excluded.
    final effectiveIncludeToken =
        includeToken && (options?.includeToken ?? true);
    final effectiveTimeout = options?.timeout ?? _config.connectTimeout;
    final effectiveBaseUrl = options?.baseUrlOverride ?? _config.baseUrl;
    return (options ?? const RequestOptions()).copyWith(
      includeToken: effectiveIncludeToken,
      timeout: effectiveTimeout,
      baseUrlOverride: effectiveBaseUrl,
      maxRequestBodyBytes:
          options?.maxRequestBodyBytes ?? _config.maxRequestBodyBytes,
      maxResponseBodyBytes:
          options?.maxResponseBodyBytes ?? _config.maxResponseBodyBytes,
    );
  }

  Map<String, String> _buildHeaders(
    RequestOptions options, {
    required bool isMultipart,
  }) {
    // Merge case-insensitively: HTTP header names are case-insensitive
    // (RFC 7230 §3.2), so a caller override like `content-type` must REPLACE
    // the default `Content-Type` rather than sit alongside it. Later sources
    // win; the latest casing for a given name is preserved.
    final merged = <String, String>{};
    final canonical = <String, String>{}; // lower-case name -> stored key
    void put(String key, String value) {
      final lower = key.toLowerCase();
      final existing = canonical[lower];
      if (existing != null) merged.remove(existing);
      merged[key] = value;
      canonical[lower] = key;
    }

    final defaults = _config.defaultHeaders;
    if (defaults != null) {
      // A full replacement set: honour it verbatim. On multipart requests the
      // transport (DefaultHttpAdapter) strips Content-Type so it can set the
      // boundary, so a Content-Type here is handled there exactly as for the
      // built-in defaults.
      defaults.forEach(put);
    } else {
      put('Accept', _config.defaultAccept);
      put('Accept-Language', _config.defaultAcceptLanguage);
      if (!isMultipart) put('Content-Type', _config.defaultContentType);
    }
    _config.extraHeaders.forEach(put);
    options.extraHeaders.forEach(put);
    options.headers?.forEach(put);
    return merged;
  }

  ({FormData? formData, Object? body}) _buildPayload(
    dynamic data, {
    required bool isMultipart,
  }) {
    if (isMultipart) {
      if (data is FormData) {
        return (formData: data, body: null);
      }
      if (data is Map) {
        final map = data.map((k, v) => MapEntry('$k', v));
        return (formData: FormData.fromMap(map), body: null);
      }
      return (formData: null, body: null);
    }
    if (data == null) {
      return (formData: null, body: null);
    }
    return (formData: null, body: _config.bodySerializer.encode(data));
  }

  /// Releases the underlying adapter's resources. Call when done with the
  /// client.
  void close() => _adapter.close();
}

class _CallbackTokenStorage extends TokenStorage {
  _CallbackTokenStorage(this._cb);
  final Future<String?> Function() _cb;

  @override
  Future<String?> getAccessToken() => _cb();
  @override
  Future<void> setAccessToken(String? token) async {}
}
