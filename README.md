# flutter_api_client

A type-safe, extensible HTTP client for Flutter/Dart. Ships with retries,
caching, request deduplication, concurrent-safe token refresh, an offline
write queue, structured logging, and a **spec-driven endpoint system** that
turns one `ApiSpec` into a working mock adapter, an OpenAPI 3.1 document,
a Markdown API reference, and a backend implementation guide.

[![pub package](https://img.shields.io/pub/v/flutter_api_client.svg)](https://pub.dev/packages/flutter_api_client)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)
[![Tests](https://img.shields.io/badge/tests-521%20passing-brightgreen)](#test-suite)

---

## Table of contents

1. [Why this package](#why-this-package)
2. [Installation](#installation)
3. [Quick start](#quick-start)
4. [ApiClient configuration](#apiclient-configuration)
5. [Making requests](#making-requests)
6. [Response types](#response-types)
7. [Error handling](#error-handling)
8. [Auth & token storage](#auth--token-storage)
9. [Interceptors](#interceptors)
   - [RetryInterceptor](#retryinterceptor)
   - [CacheInterceptor](#cacheinterceptor)
   - [DedupInterceptor](#dedupinterceptor)
   - [AuthInterceptor](#authinterceptor)
   - [OfflineQueueInterceptor](#offlinequeueinterceptor)
   - [CircuitBreakerInterceptor](#circuitbreakerinterceptor)
   - [CurlLogger](#curllogger)
   - [PrettyLogger](#prettylogger)
10. [Cancel tokens](#cancel-tokens)
11. [Multipart / file upload](#multipart--file-upload)
12. [GraphQL](#graphql)
13. [WebSocket](#websocket)
14. [Spec-driven endpoints](#spec-driven-endpoints)
15. [Testing with MockAdapter](#testing-with-mockadapter)
16. [Pluggable transport](#pluggable-transport)
17. [API reference](#api-reference)
18. [Migration from 0.1.x](#migration-from-01x)
19. [Test suite](#test-suite)
20. [License](#license)

---

## Quick start — 3 steps

**1. Add the dependency**

```yaml
dependencies:
  flutter_api_client: ^1.9.0

dev_dependencies:
  build_runner: ^2.15.0
```

If you use the code generator, opt the builders into your project's
`build.yaml` (they no longer auto-apply to every consumer, so apps that only
use the runtime client don't pay the codegen/analyzer cost):

```yaml
# build.yaml
targets:
  $default:
    builders:
      flutter_api_client|api_spec_builder:
        enabled: true
      flutter_api_client|api_spec_test_builder:
        enabled: true
```

**2. Define your spec and generate files**

```dart
// lib/my_api.dart
import 'package:flutter_api_client/flutter_api_client.dart';
part 'my_api.g.dart';

@ApiSpecEntry()
final myApi = ApiSpec(
  title: 'My API',
  version: '1.0.0',
  baseUrl: 'https://api.example.com',
)..group('Users', (g) {
    g.endpoint('GET /users', responses: [ResponseExample.ok({'users': []})]);
  });
```

```bash
dart run build_runner build
# Generates:
#   lib/my_api.g.dart         — spec accessor
#   lib/my_api.test.g.dart    — runnable test scaffold
```

**3. Generate docs and a full test suite**

```bash
dart run flutter_api_client:gen
# Writes: docs/api/openapi.json, openapi.yaml, api-reference.md, backend-guide.md

dart run flutter_api_client:gen --only tests
# Writes: test/api_spec_test.dart  (complete runnable tests for every endpoint)

flutter test --concurrency=8
```

---

## Why this package

`flutter_api_client` is a production-ready HTTP client that goes beyond basic REST calls. It provides enterprise-grade features out of the box, eliminating the need for multiple third-party packages.

### Feature Comparison

| Feature | `dio` | `http` | `flutter_api_client` |
|---|---|---|---|
| Typed `get<T>` / `post<T>` with decoder | manual | no | ✅ built-in |
| Sealed `ApiResult<T>` (Success / Failure) | no | no | ✅ built-in |
| Multi-request `CancelToken` | yes | no | ✅ yes |
| Exponential backoff + jitter + `Retry-After` | plugin | no | ✅ built-in |
| Concurrent-safe 401 refresh queue | DIY | no | ✅ built-in |
| Cache: `networkFirst`, `cacheFirst`, `staleWhileRevalidate`, `cacheOnly` | plugin | no | ✅ built-in |
| ETag / `If-None-Match` revalidation | plugin | no | ✅ built-in |
| Request dedup / in-flight coalescing | DIY | no | ✅ built-in |
| Offline write queue (pluggable storage) | DIY | no | ✅ built-in |
| Optimistic offline mutations + priority + auto-replay | DIY | no | ✅ built-in |
| Per-request at-least-once / at-most-once replay | DIY | no | ✅ built-in |
| Selective cache invalidation (evict one endpoint) | plugin | no | ✅ built-in |
| cURL + pretty logger with redaction | plugin | no | ✅ built-in |
| Pluggable transport (`HttpAdapter`) | yes | no | ✅ yes |
| Built-in `MockAdapter` for tests | plugin | no | ✅ built-in |
| **Spec → mock + OpenAPI + docs + backend guide** | no | no | ✅ **yes** |
| Upload / download progress callbacks | yes | no | ✅ yes |
| Per-request response mode (JSON / bytes / text / stream) | yes | no | ✅ yes |
| GraphQL query / mutation / APQ | no | no | ✅ built-in |
| Zero native dependencies | yes | yes | ✅ yes |
| Production stability | mature | mature | ✅ stable |

### Key Advantages

1. **All-in-One Solution**: No need for `dio_smart_retry`, `dio_cache_interceptor`, `pretty_dio_logger`, `http_mock_adapter` — everything is integrated
2. **Spec-Driven Development**: Write your API contract once, get tests, docs, and backend guides automatically
3. **Type Safety**: Sealed `ApiResult<T>` ensures exhaustive error handling at compile time
4. **Zero Configuration for Common Patterns**: Sensible defaults for caching, retries, and auth refresh
5. **Testing First**: Built-in mocking without external dependencies
6. **GraphQL Support**: First-class query/mutation support with automatic persisted queries (APQ)

---

## Features at a Glance

### Core HTTP Client
- **Type-safe requests**: Generic methods `get<T>`, `post<T>`, `put<T>`, `patch<T>`, `delete<T>`
- **Sealed result type**: `ApiResult<T>` with exhaustive `Success` / `Failure` matching
- **Response modes**: JSON parsing, raw bytes, plain text, streaming
- **Custom decoders**: Transform responses directly to your model types
- **Multipart uploads**: File upload with progress tracking
- **Query parameters**: Automatic URL encoding with list and nested object support

### Authentication & Security
- **Token storage**: Pluggable `TokenStorage` interface with memory and cached implementations
- **Auto token refresh**: Concurrent-safe 401 handling with refresh queue
- **Header redaction**: Sensitive data protection in logs
- **Bearer token**: Automatic `Authorization` header injection
- **Per-request auth control**: Disable auth for public endpoints

### Resilience & Performance
- **Smart retries**: Exponential backoff with jitter and `Retry-After` header support
- **HTTP caching**: Four cache modes (`networkFirst`, `cacheFirst`, `staleWhileRevalidate`, `cacheOnly`)
- **ETag validation**: Automatic `If-None-Match` for bandwidth optimization
- **Request deduplication**: Collapse identical in-flight requests
- **Offline queue**: Persist failed writes for replay when online, with
  per-request at-least-once / at-most-once delivery (`ReplaySafety`)
- **Optimistic offline mutations**: Update local data now, sync later, with
  priority, custom ordering, and auto-replay on reconnect (`OfflineMutations`,
  `OfflineSyncManager`)
- **Selective cache invalidation**: Drop one stale endpoint without clearing
  the store (`evictEndpoint` / `evictWhere`)
- **Cancel tokens**: Cancel multiple related requests simultaneously
- **Payload size guards**: Optional request / response byte limits in the default adapter

### Developer Experience
- **Logging interceptors**: cURL commands and pretty-printed request/response logs
- **Custom interceptors**: Extensible request/response/error pipeline
- **Type-safe errors**: Seven typed exception classes for exhaustive error handling
- **Progress callbacks**: Track upload and download progress
- **Timeout control**: Per-request timeout overrides

### Testing & Mocking
- **MockAdapter**: Route-based mocking with request capture
- **SpecMockAdapter**: Schema-validating mock from API spec
- **Built-in test suite**: passing tests covering all features
- **No external mock libs**: Everything needed for testing included

### Spec-Driven Development (Unique Feature)
- **API specification DSL**: Define contracts with `ApiSpec`
- **OpenAPI generator**: Automatic OpenAPI 3.1 YAML/JSON output
- **Documentation generator**: Markdown API reference for developers
- **Backend guide generator**: Implementation guides for Express, FastAPI, Gin
- **Test generator**: Complete runnable test suites from specs
- **GraphQL support**: Query, mutation, subscription specs with SDL generation

### GraphQL Client
- **Query & mutation**: Full GraphQL-over-HTTP protocol support
- **Error handling**: Typed `GraphQLError` with location and path
- **Partial responses**: Handle mixed data and errors
- **Auto persisted queries (APQ)**: Bandwidth optimization with query hashing
- **Variable validation**: Schema-based variable checking in specs
- **Framework snippets**: backend skeletons for Express/Apollo, FastAPI/Strawberry, and Gin/gqlgen

### Extensibility
- **Pluggable transport**: Swap HTTP implementation (`cupertino_http`, `cronet_http`)
- **Custom adapters**: WebSocket, gRPC, or any custom transport
- **Interceptor chain**: Ordered execution with request/response/error hooks
- **Custom cache stores**: Implement persistent caching (SQLite, Hive, etc.)
- **Response handlers**: Custom error message extraction

---

## Installation

```yaml
# pubspec.yaml
dependencies:
  flutter_api_client: ^1.9.0
```

```bash
flutter pub get
```

**Runtime dependencies:** see `pubspec.yaml` — [`http`](https://pub.dev/packages/http),
[`hive`](https://pub.dev/packages/hive) and [`crypto`](https://pub.dev/packages/crypto)
for the client, plus `build`, `source_gen` and `args` for the spec generator.

**Permissions:** this package does not add Android, iOS, macOS, or web
permissions of its own. Outbound networking policy (for example Android
internet access or iOS/macOS App Transport Security exceptions) remains an
application-level concern.

---

## Quick start

```dart
import 'package:flutter_api_client/flutter_api_client.dart';

final client = ApiClient(
  ApiClientConfig(
    baseUrl: 'https://api.example.com/api/v1',
    tokenStorage: MemoryTokenStorage(accessToken: 'my-jwt'),
    interceptors: [
      PrettyLogger(),
      DedupInterceptor(),
      CacheInterceptor(
        store: MemoryCacheStore(),
        defaultPolicy: CachePolicy.staleWhileRevalidate(Duration(minutes: 5)),
      ),
      RetryInterceptor(
        policy: RetryPolicy.exponential(maxAttempts: 3),
      ),
    ],
  ),
);

// Simple typed GET
final res = await client.get<Map<String, dynamic>>('users/me');
if (res.isSuccess) {
  print(res.data);           // Map<String, dynamic>
} else {
  print(res.errorMessage);   // human-readable string
}

// Typed result pattern (recommended for new code)
final result = await client.get<User>(
  'users/me',
  decoder: (json) => User.fromJson(json as Map<String, dynamic>),
);
result.when(
  success: (user) => print('Hello ${user.name}'),
  failure: (err)  => print('Error: ${err.message}'),
);
```

---

## ApiClient configuration

### `ApiClientConfig`

| Parameter | Type | Default | Description |
|---|---|---|---|
| `baseUrl` | `String` | required | Base URL prepended to every endpoint |
| `tokenStorage` | `TokenStorage?` | — | Persistent token source (preferred) |
| `getAccessToken` | `Future<String?> Function()?` | — | Callback token source (alternative to `tokenStorage`) |
| `sessionId` | `String? Function()?` | — | Non-secret login generation for account isolation and offline replay |
| `refreshToken` | `Future<bool> Function()?` | — | Called once on 401 before retry |
| `extraHeaders` | `Map<String, String>` | `{}` | Headers added to every request |
| `connectTimeout` | `Duration` | 30 s | Default request timeout |
| `authScheme` | `String` | `'Bearer'` | Prefix for `Authorization`; use `''` for a bare token |
| `maxRequestBodyBytes` | `int?` | `null` | Optional encoded request body limit for `DefaultHttpAdapter` |
| `maxResponseBodyBytes` | `int?` | `null` | Optional buffered response body limit for `DefaultHttpAdapter` |
| `responseHandler` | `ResponseHandlerInterface?` | built-in | Custom error-message extractor |
| `interceptors` | `List<Interceptor>` | `[]` | Applied in declaration order |
| `adapter` | `HttpAdapter?` | `DefaultHttpAdapter()` | Swap transport for tests or custom HTTP stacks |
| `defaultHeaders` | `Map<String, String>?` | `null` | Replaces the entire built-in default-header block when set |
| `defaultAccept` | `String` | `'application/json'` | Default `Accept` header |
| `defaultAcceptLanguage` | `String` | `'en'` | Default `Accept-Language` (locale) |
| `defaultContentType` | `String` | `'application/json'` | Default `Content-Type` for non-multipart requests |
| `authHeaderName` | `String` | `'Authorization'` | Header the auth token is written to |
| `bodySerializer` | `RequestBodySerializer` | JSON | Encodes request bodies before transport |
| `responseJsonCodec` | `ResponseJsonCodec` | `jsonDecode` | Parses JSON response bodies |
| `charset` | `Charset` | UTF-8 | Charset for decoding responses (request bodies use `bodySerializer`'s charset) |
| `queryEncoder` | `QueryEncoder` | repeated-key | Serializes URL query parameters |
| `isSuccessStatus` | `bool Function(int)` | `2xx` | Decides which status codes are `Success` |

**Convenience constructors:**

```dart
// Token via callback
ApiClientConfig.withToken(
  baseUrl: 'https://api.example.com',
  getAccessToken: () async => await SecureStorage.read('token'),
  refreshToken:   () async => await authService.refresh(),
);

// Token via TokenStorage implementation
ApiClientConfig.withStorage(
  baseUrl:      'https://api.example.com',
  tokenStorage: CachedTokenStorage(MySecureStorage()),
  refreshToken: () async => await authService.refresh(),
);

// Swap transport in tests (no auth wired)
ApiClientConfig.test(
  baseUrl: 'https://api.example.com',
  adapter: MockAdapter(),
);

// Optional payload size limits (null = unlimited)
ApiClientConfig(
  baseUrl: 'https://api.example.com',
  maxRequestBodyBytes: 512 * 1024,
  maxResponseBodyBytes: 10 * 1024 * 1024,
);
```

### Deep customization

Every default is overridable, and every override is optional — leaving a knob
unset preserves the exact pre-1.3.0 behaviour.

**Default headers & locale**

```dart
ApiClientConfig(
  baseUrl: 'https://api.example.com',
  defaultAcceptLanguage: 'fr-CA',                 // locale
  defaultAccept: 'application/vnd.api+json',
  defaultContentType: 'application/json; charset=utf-8',
);

// …or replace the built-in Accept / Accept-Language / Content-Type block wholesale:
ApiClientConfig(
  baseUrl: 'https://api.example.com',
  defaultHeaders: {'Accept': 'application/cbor', 'X-App': 'myapp'},
);
```

Per-request `headers` / `extraHeaders` still override these case-insensitively.

**Pluggable serialization** — implement `RequestBodySerializer`,
`ResponseJsonCodec`, and/or `Charset` to send/parse a non-JSON or non-UTF-8
payload. `Charset.decode` and `ResponseJsonCodec.decode` must throw a
`FormatException` on bad input so the client can surface a typed `ParseError`.

```dart
class FormUrlEncodedSerializer implements RequestBodySerializer {
  const FormUrlEncodedSerializer();
  @override
  Object? encode(Object? data) => data is Map
      ? data.entries
          .map((e) => '${Uri.encodeQueryComponent('${e.key}')}='
              '${Uri.encodeQueryComponent('${e.value}')}')
          .join('&')
      : data?.toString();
}

ApiClientConfig(
  baseUrl: 'https://api.example.com',
  bodySerializer: const FormUrlEncodedSerializer(),
);
```

**Query-string encoding** — control how lists, nested maps, and nulls render:

```dart
ApiClientConfig(
  baseUrl: 'https://api.example.com',
  queryEncoder: const QueryEncoder(
    listFormat: QueryListFormat.comma,   // ids=1,2,3  (also: repeated | brackets)
    nested: QueryNestedStyle.dotted,     // filter.name=foo  (or: brackets)
    includeNulls: true,                  // emit q=  instead of dropping nulls
  ),
);
```

**Retry backoff / auth header / success boundary**

```dart
// A custom backoff curve (still capped at maxDelay, jittered when enabled):
RetryInterceptor(
  policy: RetryPolicy(backoff: (attempt) => Duration(seconds: attempt * attempt)),
);

// A non-standard auth header, and a custom success rule (treat 3xx as success):
ApiClientConfig(
  baseUrl: 'https://api.example.com',
  authHeaderName: 'X-Auth-Token',
  isSuccessStatus: (code) => code >= 200 && code < 400,
);
```

> **Note:** a renamed auth header is still redacted by the bundled loggers and
> is never persisted by the offline queue.

> **Deprecated:** the `customization:` parameter of `withToken` /
> `withStorage` / `test` and its `ClientCustomization` bundle are deprecated
> and will be removed in 2.0.0. Pass the same options to the `ApiClientConfig`
> constructor, as shown above.

---

## Making requests

Every verb method accepts an optional `RequestOptions` to override
config-level settings for a single call.

```dart
// GET
final res = await client.get<List<dynamic>>('posts');

// POST with body
final res = await client.post<Map<String, dynamic>>(
  'posts',
  {'title': 'Hello', 'body': 'World'},
);

// PUT / PATCH / DELETE
await client.put('posts/1',   {'title': 'Updated'});
await client.patch('posts/1', {'title': 'Patched'});
await client.delete('posts/1');

// Any other method (HEAD, OPTIONS, a custom verb); the verbs above are
// shorthands for this.
await client.request<dynamic>('HEAD', 'posts/1');

// QUERY — safe, idempotent, cacheable read that carries a request body, so
// complex queries live in the body instead of the URL. Standardized in
// RFC 10008: https://www.rfc-editor.org/rfc/rfc10008.html
final res = await client.query<List<dynamic>>(
  'posts/search',
  {'filter': {'author': 'ada'}, 'sort': 'created_at'},
);

// Per-request options
final res = await client.get<dynamic>(
  'feed',
  options: RequestOptions(
    queryParameters: {'page': 2, 'limit': 20},
    timeout:         Duration(seconds: 10),
    baseUrlOverride: 'https://cdn.example.com',
    includeToken:    false,
    extraHeaders:    {'X-Client-Version': '3.0'},
    responseType:    ResponseType.json,
    cancelToken:     myToken,
    cachePolicy:        CachePolicy.networkFirst(),
    retryPolicy:        RetryPolicy(maxAttempts: 1),
    maxRequestBodyBytes: 64 * 1024,
    maxResponseBodyBytes: 512 * 1024,
    onReceiveProgress:  (received, total) => print('$received/$total'),
  ),
);
```

### Payload size limits

`DefaultHttpAdapter` can enforce optional encoded request and buffered response
body limits. Both limits default to `null`, which preserves the current
unlimited behavior.

If a configured limit is exceeded, the request fails with
`PayloadTooLargeError`.

```dart
final client = ApiClient(
  ApiClientConfig(
    baseUrl: 'https://api.example.com',
    maxRequestBodyBytes: 512 * 1024,
    maxResponseBodyBytes: 10 * 1024 * 1024,
  ),
);

final result = await client.get<dynamic>(
  'feed',
  options: const RequestOptions(maxResponseBodyBytes: 256 * 1024),
);
```

Custom adapters may ignore these limits unless they implement the same policy.

---

### Decoder

A `decoder` maps raw JSON directly to your model type:

```dart
final res = await client.get<User>(
  'users/me',
  decoder: (json) => User.fromJson(json as Map<String, dynamic>),
);
```

---

## Response types

### `ApiResult<T>` — returned by all verb methods

All HTTP verb methods (`get`, `post`, `put`, `patch`, `delete`) return the same
sealed result type:

```dart
final result = await client.get<User>(
  'users/me',
  decoder: (json) => User.fromJson(json as Map<String, dynamic>),
);

result.when(
  success: (user) => print(user.name),
  failure: (err) => print(err.message),
);

// Convenience helpers
result.isSuccess   // bool
result.isFailure   // bool
result.data        // T?
result.error       // ApiException?
result.errorMessage // String?
result.statusCode  // int?
result.headers     // Map<String, String>

// Transform the success value without unwrapping
final nameResult = result.map((user) => user.name); // ApiResult<String>

// Chain, translate, tap, and unwrap without nesting `when`s
final page = result
    .flatMap((user) => validate(user))       // ApiResult-producing step
    .mapError((e) => UnknownError('Profile failed: ${e.message}', cause: e))
    .onSuccess((user) => analytics.log('profile_loaded'))
    .onFailure((e) => log.warning(e.message));
final name = result.map((u) => u.name).getOrElse((_) => 'Guest');
```

`ParseError` is used when a successful `ResponseType.json` response contains
malformed JSON or an obvious text / HTML payload. Empty successful JSON bodies
decode to `null` when the requested `T` can represent `null`.

### Response body modes (`ResponseType`)

| Mode | Returns | Use for |
|---|---|---|
| `json` (default) | parsed `dynamic` / decoded `T` | JSON APIs |
| `bytes` | `Uint8List` | images, binary downloads |
| `plainText` | `String` (UTF-8, no JSON parse) | plain-text health endpoints |
| `stream` | `Uint8List` (buffered) | advanced use |

```dart
// Raw bytes
final res = await client.get<Uint8List>('photo.png',
    options: RequestOptions(responseType: ResponseType.bytes));

// Plain text
final res = await client.get<String>('health',
    options: RequestOptions(responseType: ResponseType.plainText));
```

---

## Error handling

All exceptions from `ApiClient` derive from the sealed `ApiException`:

| Subtype | When raised |
|---|---|
| `NetworkError` | DNS, socket, or connectivity failure. `sent` is `false` when the request was rejected before transmission (e.g. an open circuit breaker) |
| `TimeoutError` | Request exceeded its timeout |
| `CancelError` | Cancelled via `CancelToken.cancel()` |
| `PayloadTooLargeError` | Configured request or response byte limit was exceeded |
| `HttpError` | Non-2xx response (carries `statusCode`, `body`, `headers`) |
| `ParseError` | Response body could not be decoded |
| `UnknownError` | Any other unexpected exception |

`Failure` carries a typed `ApiException`, so exhaustive matching is possible:

```dart
final result = await client.get<dynamic>('users/1');
if (result case Failure(:final error)) {
  switch (error) {
    case NetworkError(:final message):
      showOfflineBanner(message);
    case HttpError(:final statusCode) when statusCode == 401:
      navigateToLogin();
    case TimeoutError():
      showRetryDialog();
    case ParseError():
      showUnexpectedPayloadDialog();
    default:
      logError(error);
  }
}
```

---

## Auth & token storage

### `TokenStorage` interface

Implement this to integrate any persistence layer:

```dart
class SecureTokenStorage implements TokenStorage {
  final _storage = const FlutterSecureStorage();

  @override
  Future<String?> getAccessToken() =>
      _storage.read(key: 'access_token');

  @override
  Future<void> setAccessToken(String? token) =>
      _storage.write(key: 'access_token', value: token);

  @override
  Future<String?> getRefreshToken() =>
      _storage.read(key: 'refresh_token');

  @override
  Future<void> setRefreshToken(String? token) =>
      _storage.write(key: 'refresh_token', value: token);
}
```

`TokenStorage.clear()` is provided by default and calls both setters with `null`.

### `MemoryTokenStorage`

Volatile in-memory storage — good for tests and simple apps:

```dart
MemoryTokenStorage(accessToken: 'jwt', refreshToken: 'refresh-jwt')
```

### `CachedTokenStorage`

Wraps any `TokenStorage` with an in-memory layer so `getAccessToken()`
is synchronously fast after the first read. Writes update the cache
immediately and persist to the delegate in the background:

```dart
final storage = CachedTokenStorage(SecureTokenStorage());

// Force the next read to hit the delegate again (e.g., after logout elsewhere)
storage.clearCache();

// Update memory now and enqueue persistence
await storage.setAccessToken('new-jwt');
await storage.setRefreshToken('new-refresh-jwt');
```

Use `await storage.clear()` to sign out. It hides both tokens immediately and
orders the persistent clear between earlier writes and the next login. If it
fails, retry the clear. The disk may still contain credentials. Calling
`clearCache()` only invalidates memory and can reload those credentials.

### Concurrent-safe 401 refresh

Concurrent 401s for the same login and access token share one in-flight
refresh per auth interceptor. Give each login a unique, non-secret generation,
keep it stable across token renewal and invalidate it on logout or tenant
switch. Return null while signed out. Persist the generation alongside session
state if pending work must survive restart. Never use a bearer token as an ID.

```dart
final storage = CachedTokenStorage(SecureTokenStorage());
final config = ApiClientConfig(
  baseUrl: 'https://api.example.com',
  tokenStorage: storage,
  sessionId: () => authService.loginGeneration,
  refreshToken: () async {
    final login = authService.loginGeneration;
    if (login == null) return false;
    final next = await authService.refresh(); // separate, refresh-free client
    if (next == null || login != authService.loginGeneration) return false;
    await storage.setAccessToken(next);
    return login == authService.loginGeneration;
  },
);
```

The callback owns credential writes. Guard them against a concurrent logout.
Without `sessionId`, external token replacement surfaces the original 401,
and the client must trust successful refresh callbacks to preserve identity.

Use a separate client for each credential-bearing origin. Changing scheme,
host or port with credentials returns a `CancelError`. Automatic redirects are
disabled for recognized credentials. Custom adapters must honor
`AdapterRequest.followRedirects`, including for custom auth headers.

---

## Interceptors

Pass interceptors to `ApiClientConfig.interceptors`. They run in
**list order on request** and **reverse list order on response/error**.

> **Recommended ordering:** place `DedupInterceptor` **before** `RetryInterceptor`
> in the list (e.g. `[DedupInterceptor(), RetryInterceptor(), CacheInterceptor(...)]`
> — auth is prepended automatically). Either order is *correct*, but with dedup
> ahead of retry the dedup window spans the whole retry sequence, so followers
> coalesce onto the retried result (fewer network hits). With retry ahead of
> dedup, followers are released on the pre-retry failure and re-issue
> independently (still correct, just more network hits).
>
> Offline capture runs after ordinary error handlers, regardless of registration
> order. A retry in progress no longer exposes an intermediate queued copy.

Each interceptor overrides one or more of:

```dart
Future<InterceptorResult> onRequest(InterceptedRequest req)  → ProceedResult / ResolveResult / RejectResult
Future<InterceptorResult> onResponse(InterceptedRequest, AdapterResponse) → same
Future<InterceptorResult> onError(InterceptedRequest, ApiException)       → same
```

An interceptor that needs to remember something about a request across a
retry (an attempt counter, "already refreshed") keeps it in
`InterceptedRequest.extra`, keyed by a private object. Unlike a header, it is
never sent, logged, or made part of the cache/dedup key:

```dart
class OnceOnly extends Interceptor {
  static final _seen = Object();

  @override
  Future<InterceptorResult> onResponse(
      InterceptedRequest req, AdapterResponse res) async {
    if (res.statusCode != 409 || req.extra[_seen] == true) {
      return ResolveResult(res);
    }
    return ProceedResult(req.copy()..extra[_seen] = true); // retry once
  }
}
```

---

### `RetryInterceptor`

Retries retryable transport failures and retryable status responses with
exponential backoff, optional jitter, and `Retry-After` header support.

```dart
RetryInterceptor(
  policy: RetryPolicy(
    maxAttempts:     3,                         // total attempts (initial + retries)
    baseDelay:       Duration(milliseconds: 200),
    maxDelay:        Duration(seconds: 30),
    retryOnStatus:   {408, 429, 500, 502, 503, 504},
    safeMethods:     {'GET', 'HEAD', 'OPTIONS'},
    useJitter:       true,   // randomises delay ±30%
    respectRetryAfter: true, // honours Retry-After response header
  ),
)

// Convenience factory
RetryInterceptor(policy: RetryPolicy.exponential(maxAttempts: 4))
```

**Triggers a retry:**
- Status codes in `retryOnStatus` on methods in `safeMethods`
- `NetworkError` or `TimeoutError` on methods in `safeMethods`

**Does not trigger a retry:**
- Non-safe methods unless you explicitly include them in `safeMethods`
- 4xx errors other than 408 / 429
- `HttpError` with any other code
- `CancelError`

**Per-request override:**

```dart
await client.get('resource',
  options: RequestOptions(retryPolicy: RetryPolicy(maxAttempts: 1)));
```

---

### `CacheInterceptor`

Caches GET responses in a `CacheStore`. `MemoryCacheStore` is a bounded
LRU cache (default 256 entries); `HiveCacheStore` persists entries on disk
so cached reads survive app restarts. For other backends (SQLite, etc.)
implement the `CacheStore` interface.

**Cache modes:**

| Mode | Behaviour |
|---|---|
| `cacheFirst` | Serve from cache if fresh. Fall back to network; update cache. |
| `networkFirst` | Always hit network first; update cache on 2xx. Return stale cache only if network fails. |
| `staleWhileRevalidate` | With a positive TTL, buffered GETs return a cached entry immediately. Stale hits trigger one background refresh per identity per interceptor. See below for zero TTL. |
| `cacheOnly` | Only serve from cache. Returns status 504 on a cache miss. |

```dart
CacheInterceptor(
  store: MemoryCacheStore(maxEntries: 500),
  defaultPolicy: CachePolicy.cacheFirst(ttl: Duration(minutes: 10)),
)
```

**ETag / `If-None-Match`:** enabled by default. On subsequent requests the
interceptor adds `If-None-Match` with the stored ETag. A 304 response is
transparently converted to the cached entry.

**Per-request override:**

```dart
// Force fresh data for one call
await client.get('live-price',
    options: RequestOptions(cachePolicy: CachePolicy.networkFirst()));

// Offline read-only
await client.get('config',
    options: RequestOptions(cachePolicy: CachePolicy.cacheOnly()));
```

**Persistent store (offline reads):**

```dart
final box = await Hive.openBox<String>('http_cache');

CacheInterceptor(
  store: HiveCacheStore(box, maxEntries: 512), // oldest savedAt evicted first
  defaultPolicy: CachePolicy.cacheFirst(ttl: Duration(minutes: 10)),
)
```

Cached entries survive restarts, so `cacheFirst`/`cacheOnly` keep working
after the app is relaunched offline. Corrupt or partially-written records
read as cache misses and are deleted, never thrown. For other backends
implement the four-method `CacheStore` interface.

**Invalidating specific entries:** when a write changes what a list endpoint
returns, drop just those entries instead of clearing the whole store:

```dart
final cache = CacheInterceptor(store: HiveCacheStore(box));

await client.post('todos', newTodo);
await cache.evictEndpoint('/todos'); // the list is stale now — refetch next read

// Or match the key text yourself for anything more specific:
await cache.evictWhere((key) => key.startsWith('GET /todos/'));
```

Both return the number of entries removed. Keys expose `METHOD path` for
eviction. The digest covers the resolved URL (including the encoded query),
session and headers. Query and header predicates no longer match.
Clear old persistent caches on upgrade to remove legacy keys. Keep secrets
out of URL paths. A digest does not encrypt response data. Use encrypted
storage for sensitive content and disable caching for credential endpoints.

Cache and dedup skip requests with bodies, including multipart. Put custom
identity-changing interceptors before both. Use deterministic query encoders.
The cache skips responses marked `no-store`, `no-cache`, `private` or
`must-revalidate`, those with `Vary: *` and common credential headers such as
`Set-Cookie`. An explicit `max-age` bounds reuse even offline. This application
cache implements a subset of HTTP caching semantics. Set `Cache-Control:
no-store` on sensitive responses and isolate sessions when using ambient cookies.

Selective eviction needs to enumerate the store, so it requires an
`EnumerableCacheStore` — both built-in stores are. A custom store that
implements only `CacheStore` keeps working unchanged; eviction is simply a
no-op against it (returns `0`). Add a `keys()` method by implementing
`EnumerableCacheStore` to opt in.

**Fallback-only caching:** freshness is `now - savedAt <= ttl`, so
`CachePolicy.staleWhileRevalidate(Duration.zero)` marks every entry stale the
instant it is written. The cache is then never served on the request path and
answers only when the network is unreachable — always-live reads that degrade
to the last-known-good body offline.

---

### `DedupInterceptor`

Coalesces identical in-flight requests so the network is only hit once.
Matching bodyless requests share the buffered response when their URL,
method, session and headers agree.

```dart
DedupInterceptor()                                    // GET + HEAD (default)
DedupInterceptor(methods: {'GET', 'HEAD', 'OPTIONS'}) // custom set
```

Useful when multiple widgets independently trigger the same endpoint on the
same frame (e.g., a user avatar fetched by both the app bar and a profile card).

---

### `AuthInterceptor`

Attaches the `Authorization` header and handles 401 token refresh.
**Normally added automatically** when you set `tokenStorage` or
`getAccessToken` on the config. Add it manually only if you need a custom
`retryStatusCodes` set:

```dart
AuthInterceptor(
  storage:          CachedTokenStorage(SecureTokenStorage()),
  refresh:          () async => await authService.refresh(),
  authScheme:       'Bearer',  // default; '' for bare token
  retryStatusCodes: {401},     // default
)
```

**`includeToken: false`:** no `Authorization` header is attached, and 401
retry is skipped. Use for public endpoints such as login.

**Empty/null token:** no `Authorization` header is added — no crash.

---

### `OfflineQueueInterceptor`

Captures eligible failed writes after recovery handlers finish. See the
[before/after specification](BEFORE_AFTER_SPEC.md) and [migration steps](MIGRATION.md).
Configure `ApiClientConfig(sessionId: () => currentLoginGeneration, ...)`
for authenticated replay. Use a unique non-secret value that survives app
restarts within one login. Rotate it on logout, account or tenant change.
Do not assign a new owner to an old write.

```dart
final box = await Hive.openBox<String>('offline_queue');

OfflineQueueInterceptor(
  store:    HiveOfflineQueueStore(box),
  isOnline: () async => !(await Connectivity().checkConnectivity())
                        .contains(ConnectivityResult.none),
  methods:  {'POST', 'PUT', 'PATCH', 'DELETE'}, // default
  onQueued: (queued) => showSnackBar('Saved offline — will sync'), // optional
)
```

Queued records preserve the request's query parameters and base-URL override,
so replay targets exactly the URL the original request did. The optional
`onQueued` callback fires after a request lands in the queue — use it for
"saved offline" UI or to schedule a replay pass.

**Replaying the queue** when connectivity returns — use the built-in
`OfflineQueueReplayer`:

```dart
final box = await Hive.openBox<String>('offline_queue');
final store = HiveOfflineQueueStore(box);

// ...when online (e.g. from a connectivity listener):
final report = await OfflineQueueReplayer(
  store: store,
  client: client,
  maxAttempts: 3, // dead-letter a request after this many failed replays
  onDeadLetter: (queued, error) => // optional: a queued write was dropped
      log('dropped ${queued.method} ${queued.endpoint}: $error'),
).replay();

print(report); // succeeded / reEnqueued / deadLettered counts
```

The replayer processes eligible records by priority and creation time.
Records from other sessions stay pending. Failed at-least-once sends consume
an attempt on ambiguous network failures, HTTP 429 or 503. A proven pre-send
failure consumes no attempt. Set `neverSentMaxAge` to bound that case.
Schedule subsequent passes in accordance with the service's rate limits.

Hive replaces pending attempts by ID and archives terminal failures. Inspect
`await store.deadLetters()` when idle and reconcile each outcome with the
server before restoring or removing a record. The in-memory store offers
the same interface but loses its contents at process exit. Use one replay
owner across isolates. For custom storage implement `RecoverableOfflineQueueStore`
with atomic keyed updates. Drain-only implementations can still lose work.

Capture strips known credential headers and skips recognized secrets and
opaque payloads. Encrypt sensitive storage and restrict offline capture to
approved endpoints. The package cannot infer every sensitive field.

Pass the *same* client the interceptor is attached to — the replay needs its
auth, base URL, and interceptor chain. A replay that fails while the device is
still offline is not re-queued by that interceptor: the replayer marks its own
sends internally and owns re-enqueueing (with the incremented attempt count),
so the queue holds exactly one record per pending write no matter how many
passes run.

**Never enqueued:**
- GET / HEAD (idempotent reads)
- `HttpError` (4xx/5xx — server-side, not a connectivity issue)
- Requests when `isOnline()` returns `true`
- Multipart uploads (file/stream payloads cannot be persisted and replayed
  faithfully)

If the store itself fails to persist a request (e.g. the body is not
JSON-serialisable, or the disk write throws), the original network error is
still what the caller sees — a queueing failure never masks it.

`HiveOfflineQueueStore` is the built-in persistent option. It stores each
queued request as a JSON string in a user-supplied `Hive` box. Queue bodies
must remain JSON-serialisable to persist cleanly.

#### Replay priority & custom ordering

Each `QueuedRequest` carries a `priority` (default `0`, higher replays first;
ties break on `createdAt` then `id`). Set it per auto-queued request via the
interceptor's `priorityOf` callback:

```dart
OfflineQueueInterceptor(
  store: HiveOfflineQueueStore(box),
  // DELETEs first, then everything else:
  priorityOf: (req) => req.method == 'DELETE' ? 10 : 0,
)
```

For full control, pass a comparator to the replayer — it overrides replay order
entirely:

```dart
OfflineQueueReplayer(
  store: store,
  client: client,
  compare: (a, b) => a.endpoint.compareTo(b.endpoint), // order by endpoint
).replay();
```

#### Replay safety — at-least-once vs at-most-once

Crash-safe replay keeps a request persisted until its send settles, so an
interruption between the send and the removal resends it. That is correct for
an idempotent endpoint (a PUT, a DELETE, anything keyed by a client-supplied
id) — but wrong for a plain create POST, where the resend produces a duplicate
record.

Set the guarantee per request with `replaySafetyOf`, mirroring `priorityOf`:

```dart
OfflineQueueInterceptor(
  store: HiveOfflineQueueStore(box),
  // A create POST must never be duplicated; everything else may be resent.
  replaySafetyOf: (req) => req.endpoint == '/orders'
      ? ReplaySafety.atMostOnce
      : ReplaySafety.atLeastOnce,
)
```

| Mode | Behaviour | Use for |
|------|-----------|---------|
| `atLeastOnce` | Stays persisted until the send settles; an interruption resends it | Idempotent writes — PUT, DELETE, client-supplied ids |
| `atMostOnce` | Reserved in the built-in archive before transport for manual reconciliation | Non-idempotent writes — a plain create POST |

An `atMostOnce` request that fails transiently is **dead-lettered rather than
retried**: a network failure mid-send is ambiguous — the write may already have
reached the server — so retrying risks the duplicate this mode exists to
prevent. The one exception is a failure that never sent the request, such as
an open circuit breaker rejecting it: nothing reached the server, so the
request stays queued without using up an attempt. While a host's circuit keeps
reopening, such a write therefore stays queued until the circuit lets a request
through. The write is not lost silently; a dead-lettered one is reported through
`onDeadLetter` so you can surface it or re-submit deliberately.

Automatic capture defaults to at-least-once for PUT, DELETE and writes with
a nonempty `Idempotency-Key`. Unkeyed POST and PATCH default to at-most-once
and enter the queue only on proven pre-send failure. An ambiguous original
send returns a failure. Reconcile before resubmitting. Supply the same
server-enforced key from the first attempt for operations requiring replay.
Manually constructed `QueuedRequest` objects still default to at-least-once.

### `OfflineMutations` — optimistic local updates

`OfflineMutations` updates your local data *now* and syncs the API call later.
Call `mutate()` with `apply` / `rollback` closures instead of `client.post`:

```dart
final mutations = OfflineMutations(client: client, store: store);

final result = await mutations.mutate<Todo>(
  'POST', 'todos', newTodo.toJson(),
  priority: 5,
  apply:    () async => localDb.put(newTodo),        // optimistic, runs first
  rollback: () async => localDb.delete(newTodo.id),  // undo if it fails for good
);
```

- **Online** → sent normally, `apply` kept.
- **Eligible offline failure** → queued for replay, `apply` kept,
  result is a `Failure` carrying the network error.
- **Server rejects it** (non-transient) → `rollback` runs immediately.
- **Dead-lettered during replay** → `rollback` runs then.

The package never touches your data — it only calls your closures, so it works
with any store (Hive, Isar, Drift, Bloc, Riverpod, a plain map).

Rollback closures live in memory. On failed persistence, `mutate` removes
the closure, compensates the local edit if possible and propagates the error.
Local compensation cannot undo a server commit. For durable edits call
`enqueueAtomically` with a callback that writes both your local change and
the supplied request in one transaction in your queue database. Reconcile
pending IDs on startup and after replay.

### Replay on reconnect

> **Deprecated:** `OfflineAutoReplay` is deprecated and will be removed in
> 2.0.0. `OfflineSyncManager` below does the same job and also retries.
> Pass it `mutations.buildReplayer()` so replays commit or roll back
> optimistic state.

**Hands-free syncing** — `OfflineSyncManager` drives the replayer from a
connectivity signal so you don't wire the listener plumbing yourself:

```dart
final sync = OfflineSyncManager(
  replayer: OfflineQueueReplayer(store: store, client: client),
  onlineStream: Connectivity()                     // any Stream<bool> works
      .onConnectivityChanged
      .map((r) => !r.contains(ConnectivityResult.none)),
  retryDelay: const Duration(seconds: 30),
  replayOnStart: true,   // drain writes queued in a previous session
  onReport: (report) => log('offline sync: $report'),
);
sync.start();
// sync.syncNow();      // e.g. when the app is foregrounded
// await sync.dispose(); // on teardown
```

Every online event triggers a replay pass (overlapping triggers coalesce);
if a pass leaves transient failures re-enqueued, another pass runs after
`retryDelay` until the queue drains, connectivity drops, or the manager is
disposed.

**Upload first, then fetch, in an order you define** — uploads go out in
priority order (`priority` / `compare`, above). Pass `haltOnFailure: true` to
the replayer when later writes depend on earlier ones: the pass then stops at
the first request that has to wait, instead of sending the ones behind it.
`fetchSteps` run after that, in list order, and only once the queue is empty,
so a pull never overwrites local changes that have not been sent yet:

```dart
final sync = OfflineSyncManager(
  replayer: OfflineQueueReplayer(
    store: store,
    client: client,
    haltOnFailure: true,          // never send an item before its order
  ),
  onlineStream: onlineStream,
  fetchSteps: [                   // run in this order, after the uploads
    () async => saveLocally(await client.get('profile')),
    () async => saveLocally(await client.get('orders')),
  ],
);
```

Each step returns `true` on success. A step that returns `false` or throws
stops the sequence, and the whole pass (uploads, then every step again) is
retried after `retryDelay` while `onlineStream` reports online (with no
stream, the next `syncNow()` retries). A request that is dead-lettered does
not halt the pass, so the writes behind it are still sent. The steps also run when there was nothing to
upload, so a plain reconnect still refreshes.

From an OS background task (app in the background or terminated) call
`await sync.runOnce()` instead: one pass of uploads then fetches, no `start()`
or stream needed, returning `true` when nothing is left to do.

**Syncing while the app is closed** — everything above runs inside your
Flutter isolate, so it stops when the OS suspends the process (queued writes
are safe on disk and drain at next launch via `replayOnStart`). If writes must
land while the app *stays* closed, integrate `workmanager` /
`background_fetch` at the app level — see
[BACKGROUND_SYNC.md](BACKGROUND_SYNC.md) for the full recipe, including the
one hazard that can lose data: Hive boxes are not isolate-safe, so a
background task must **delegate to the running app via `IsolateNameServer`**
instead of opening the queue box from a second isolate. The guide also covers
platform setup and permissions (no runtime prompt on either platform, but
`INTERNET` in the main Android manifest, and two `Info.plist` keys plus a
task registration in `AppDelegate.swift` on iOS) and
periodic background pulls into the persistent cache.

---

### `CircuitBreakerInterceptor`

Fails fast when an origin looks down, instead of letting every request wait
out its full timeout. Circuits are tracked per host: after
`failureThreshold` consecutive transport failures (network/timeout errors
and HTTP 5xx) the circuit opens and requests to that host are rejected
immediately with a `NetworkError` for `cooldown` (its `sent` is `false`, so
replay knows nothing reached the server); then a single half-open probe decides
whether to close it again. The probe's own retries go through, so its final
outcome is what counts. Late outcomes of requests admitted before the circuit
opened are ignored, and so are responses the cache served. If a slow probe is
replaced after a `cooldown`, its later success still closes the circuit. A probe whose outcome is never recorded (for example,
cancelled) is replaced by a fresh one after another `cooldown`. Pass `now:` to
supply your own clock in tests.

```dart
ApiClient(ApiClientConfig(
  baseUrl: 'https://api.example.com',
  interceptors: [
    CircuitBreakerInterceptor(
      failureThreshold: 5,
      cooldown: const Duration(seconds: 30),
      onStateChange: (host, state) => log('circuit $host → $state'),
    ),
    RetryInterceptor(policy: RetryPolicy()), // after the breaker: retries of
  ],                                         // a tripped host are cut short
));
```

**Never counted as failures:** 4xx responses (the origin is reachable),
cancellations, and the breaker's own fail-fast rejections. A single
successful response closes the circuit and resets the count. Inspect a
circuit with `stateFor(host)`.

---

### `CurlLogger`

Logs every request as a ready-to-paste `curl` command. Sensitive headers and
common credential keys in JSON request bodies are redacted by default.

```dart
CurlLogger(
  printer:       (s) => debugPrint(s),
  redactHeaders: const {'authorization', 'x-api-key'},
)
```

**Example output:**

```
curl -X POST -H 'Content-Type: application/json' \
  -H 'Authorization: <redacted>' \
  --data '{"email":"a@b.com","password":"<redacted>"}' \
  'https://api.example.com/api/v1/auth/login'
```

---

### `PrettyLogger`

Structured, colour-coded request/response logger. Sensitive response headers
are redacted, and response bodies are capped at 2 000 characters (truncated
with `…`).

```dart
PrettyLogger(
  printer:       (s) => debugPrint(s),
  redactHeaders: const {'authorization', 'cookie', 'set-cookie'},
  requestBody:   true,
  responseBody:  true,
  useColors:     true,  // set false in CI / log files
)
```

**Example output:**

```
┌─── POST auth/login ───
│ Content-Type: application/json
│ Authorization: <redacted>
│ body: {"email":"a@b.com","password":"<redacted>"}
└───────────────
┌─── 200 POST auth/login ───
│ content-type: application/json
│ set-cookie: <redacted>
│ body: {"token":"<redacted>","user":{"id":1}}
└───────────────
```

---

## Cancel tokens

A single `CancelToken` can be bound to multiple requests. `cancel()` causes
every associated request to complete with `CancelError` without disturbing
unrelated ones. The default adapter reuses its HTTP client and aborts
individual requests on supported transports. Call `client.close()` when the
client is no longer needed. For per-request ownership, pass a `clientFactory`
to `DefaultHttpAdapter`. Custom clients must support abort triggers for
cancellation to interrupt I/O.

```dart
final token = CancelToken();

// Bind to multiple requests
final [feed, comments] = await Future.wait([
  client.get('feed',     options: RequestOptions(cancelToken: token)),
  client.get('comments', options: RequestOptions(cancelToken: token)),
]);

// Cancel both when the user navigates away
token.cancel('screen closed');

// State inspection
token.isCancelled          // true
token.error                // CancelError('screen closed')
token.whenCancelled        // Future<CancelError>

// Guard code that runs after async gaps
token.throwIfCancelled();  // throws CancelError if already cancelled

// Listener (returns unregister function)
final unregister = token.addListener((err) {
  print('Cancelled: ${err.message}');
});
unregister(); // stop listening before cancel fires

// A listener registered after cancel fires immediately
final afterToken = CancelToken()..cancel('already done');
afterToken.addListener((err) => print(err.message)); // fires synchronously
```

---

## Multipart / file upload

Upload progress measures bytes consumed by the HTTP transport. A browser or
proxy may buffer them. Wait for the server response before reporting success.
Streaming downloads use the request timeout for inactivity while listening.
Cancel the subscription when you stop consuming a stream.

```dart
import 'package:http/http.dart' as http;

final avatar = await http.MultipartFile.fromPath('avatar', '/path/to/photo.jpg');

final res = await client.post<Map<String, dynamic>>(
  'users/me/avatar',
  FormData.fromMap({
    'avatar':      avatar,
    'description': 'Profile picture',
    'tags':        ['selfie', 'profile'],   // → repeated fields tags[]
  }),
  isMultipart: true,
  options: RequestOptions(
    onSendProgress: (sent, total) =>
        print('${(sent / total! * 100).round()}%'),
  ),
);
```

`FormData.fromMap` type handling:

| Value type | Result |
|---|---|
| `String` / `num` / `bool` | Form field (toString'd) |
| `http.MultipartFile` | File part |
| `List<http.MultipartFile>` | Multiple file parts |
| `List<T>` | Repeated fields as `key[]` |
| `null` | Skipped |

---

## GraphQL

`GraphQLClient` wraps an `ApiClient` and implements the standard
GraphQL-over-HTTP protocol (`{query, variables, operationName}` →
`{data, errors, extensions}`).

```dart
final gql = GraphQLClient(client, endpoint: '/graphql');
```

### Query

```dart
final res = await gql.query<User>(
  r'query Me { me { id name email } }',
  decoder: (data) => User.fromJson((data as Map)['me']),
);

if (res.isSuccess) {
  print(res.data!.name);
} else if (res.hasErrors) {
  for (final e in res.errors) {
    // e.message, e.locations, e.path, e.extensions
    print('[${e.extensions?["code"]}] ${e.message}');
  }
}
```

### Mutation

```dart
final res = await gql.mutation<Map<String, dynamic>>(
  r'''
    mutation Login($email: String!, $password: String!) {
      login(email: $email, password: $password) { token }
    }
  ''',
  variables:    {'email': 'a@b.com', 'password': 'secret123'},
  includeToken: false,
);
```

### `GraphQLResponse<T>` fields

| Field | Type | Description |
|---|---|---|
| `data` | `T?` | Decoded `data` field |
| `errors` | `List<GraphQLError>` | Empty on full success |
| `isSuccess` | `bool` | True only when `errors` is empty and no transport error |
| `isPartial` | `bool` | True when both `data` and `errors` are present |
| `hasErrors` | `bool` | Shorthand for `errors.isNotEmpty` |
| `statusCode` | `int` | Underlying HTTP status |
| `networkError` | `ApiException?` | The typed error (`TimeoutError`, `NetworkError`, …) when transport failed |
| `extensions` | `Map<String, Object?>?` | Server metadata block |

### Automatic Persisted Queries (APQ)

```dart
final gql = GraphQLClient(
  client,
  usePersistedQueries: true,
);
```

On first send the client transmits only the hash. On `PersistedQueryNotFound`
it automatically falls back to the full document. The default hash is the
SHA-256 hex digest the APQ protocol expects, so it matches a server-registered
document out of the box — override `hashQuery` only for a custom registry.

All `ApiClient` interceptors apply to GraphQL calls transparently because
every operation routes through the standard HTTP layer.

---

## WebSocket

`WebSocketClient` is a standalone client for long-lived connections. It
reconnects on its own, keeps the connection alive with a heartbeat, queues
messages sent while disconnected, and speaks JSON by default.

```dart
final ws = WebSocketClient<Object?>(
  url: 'wss://api.example.com/live',
  heartbeat: const WebSocketHeartbeat(interval: Duration(seconds: 30)),
);

ws.messages.listen((message) => print(message)); // decoded JSON
ws.states.listen((state) => print(state));       // connecting, open, reconnecting, ...
ws.errors.listen((error) => print(error));

ws.connect();
ws.send({'type': 'subscribe', 'channel': 'orders'}); // queued until open

// later
await ws.dispose();
```

**Authentication.** `urlProvider` runs before every connection attempt,
including reconnects, so each one can carry a fresh token:

```dart
final ws = WebSocketClient<Object?>(
  urlProvider: () async =>
      'wss://api.example.com/live?token=${await storage.getAccessToken()}',
  reconnect: WebSocketReconnect(
    // Stop instead of hammering the server when it rejects the credentials.
    shouldReconnect: (code, reason) => code != 4401,
  ),
);
```

**Typed messages.** Pass `decode` to turn each frame into your own type. The
frame is a `String` for text and a `Uint8List` for binary:

```dart
final ws = WebSocketClient<OrderEvent>(
  url: 'wss://api.example.com/orders',
  decode: (frame) => OrderEvent.fromJson(
    jsonDecode(frame as String) as Map<String, dynamic>,
  ),
);
```

A frame that fails to decode is reported on `errors`; the connection stays up.

| Option | Default | Meaning |
|---|---|---|
| `reconnect` | `WebSocketReconnect()` | Backoff `baseDelay * 2^attempt` (500 ms) capped at `maxDelay` (30 s), with jitter. `maxAttempts` and `shouldReconnect` stop it. `null` disables reconnecting. |
| `heartbeat` | none | Sends `message` after `interval` without traffic; drops the connection if nothing arrives within `timeout`. Any incoming frame counts as the reply. |
| `connectTimeout` | 15 s | A connection attempt that has not opened by then fails (and is retried). |
| `maxQueue` | 100 | Messages kept while disconnected; the oldest are dropped. `0` disables queueing. |
| `encode` / `decode` | JSON | Outgoing non-string values are JSON-encoded; incoming text is JSON-decoded, falling back to the raw string. |
| `connector` | `web_socket_channel` | Supplies the transport. Return a fake `WebSocketConnection` in tests. |

`close()` is final for that connection (no reconnect, queue dropped);
`connect()` starts over. `dispose()` also closes the event streams.

---

## Spec-driven endpoints

`ApiSpec` is the single source of truth for your API contract. One spec drives:

1. A `SpecMockAdapter` — full integration tests with no real server
2. OpenAPI 3.1 YAML — for tooling and codegen
3. Markdown API reference — for frontend developers
4. A backend implementation guide — for your server team

### Defining a spec

```dart
final spec = ApiSpec(
  title:   'My App API',
  version: '1.0.0',
  baseUrl: 'https://api.example.com/api/v1',
);

spec.group('Auth', (g) {
  g.endpoint(
    'POST /auth/login',
    summary: 'Authenticate with email + password',
    auth: false,
    request: RequestExample(
      body: const {'email': 'a@b.com', 'password': 'secret123'},
      schema: Schema.object({
        'email':    Schema.string(format: 'email', required: true),
        'password': Schema.string(minLength: 8,    required: true),
      }),
    ),
    responses: [
      ResponseExample.ok(const {'token': 'jwt', 'user': {'id': 1}}),
      ResponseExample.error(401, const {'message': 'Invalid credentials'}),
    ],
  );
});

spec.group('Users', (g) {
  g.endpoint(
    'GET /users/{id}',
    summary:    'Fetch a user by ID',
    pathParams: {'id': Schema.integer(required: true)},
    response:   ResponseExample.ok(const {'id': 1, 'name': 'Alice'}),
  );
});
```

### GraphQL in the same spec

```dart
spec.graphql((g) {
  g.query(
    'Me',
    document:        r'query Me { me { id name } }',
    responseExample: const {'me': {'id': 1, 'name': 'Alice'}},
  );
  g.mutation(
    'Login',
    document: r'''
      mutation Login($email: String!, $password: String!) {
        login(email: $email, password: $password) { token }
      }
    ''',
    variables: {
      'email':    Schema.string(required: true, format: 'email'),
      'password': Schema.string(required: true, minLength: 8),
    },
    responseExample: const {'login': {'token': 'jwt'}},
    errors: const [
      GraphQLErrorExample(
        message:    'Invalid credentials',
        extensions: {'code': 'UNAUTHENTICATED'},
      ),
    ],
  );
});
```

### Using the spec as a mock in tests

`SpecMockAdapter` validates request bodies against their declared `Schema`
and returns the declared response example. No real server required.

```dart
final client = ApiClient(
  ApiClientConfig.test(
    baseUrl: spec.baseUrl,
    adapter: SpecMockAdapter(spec),
  ),
);

// Valid request → 200 with declared response body
final ok = await client.post('auth/login',
    const {'email': 'a@b.com', 'password': 'secret123'},
    includeToken: false);
expect(ok.isSuccess, true);
expect(ok.data, contains('token'));

// Invalid body (password too short) → 422 Unprocessable Entity
final bad = await client.post('auth/login',
    const {'email': 'a@b.com', 'password': 'x'},
    includeToken: false);
expect(bad.statusCode, 422);

// Force a specific error in one test
final forcedError = ApiClient(ApiClientConfig.test(
  baseUrl: spec.baseUrl,
  adapter: SpecMockAdapter(spec,
    statusOverrides: {'POST /auth/login': 401}),
));

// Force a GraphQL error
final gqlError = ApiClient(ApiClientConfig.test(
  baseUrl: spec.baseUrl,
  adapter: SpecMockAdapter(spec,
    statusOverrides: {'GQL Login': 401}),
));
```

### Generating OpenAPI, docs, and backend guide

```dart
import 'dart:io';
import 'package:flutter_api_client/flutter_api_client.dart';

void main() {
  final spec = buildSpec();
  Directory('doc').createSync(recursive: true);

  File('doc/openapi.yaml')
      .writeAsStringSync(OpenApiGenerator(spec).toYaml());

  File('doc/API_DOCS.md')
      .writeAsStringSync(MarkdownDocGenerator(spec).generate());

  File('doc/BACKEND_GUIDE.md').writeAsStringSync(
    BackendGuideGenerator(
      spec,
      framework: BackendFramework.express, // .express / .fastapi / .gin
    ).generate(),
  );
}
```

The backend guide contains:
- Architecture diagram and route table
- Auth notes, standard error envelope, status-code matrix
- Per-endpoint validation rules, sample request/response bodies, handler skeletons
- **GraphQL section:** operation table, derived SDL with auto-generated types, resolver skeletons, framework snippets
- Acceptance checklist (REST + GraphQL) for your backend developers

### Schema types

```dart
Schema.string(format: 'email', required: true, minLength: 5, maxLength: 255)
Schema.integer(required: true, minimum: 1, maximum: 9999)
Schema.number(minimum: 0.0)
Schema.boolean()
Schema.array(Schema.string())
Schema.object({
  'name': Schema.string(required: true),
  'age':  Schema.integer(),
})
```

---

## Testing with MockAdapter

`MockAdapter` records all received requests and returns canned responses.

```dart
final mock = MockAdapter();

// Static route
mock.on('GET', RegExp(r'/users/1$'),
    statusCode: 200, body: {'id': 1, 'name': 'Alice'});

// Dynamic route — for stateful / conditional responses
var calls = 0;
mock.onRequest('GET', RegExp(r'/flaky$'), (req) async {
  calls++;
  if (calls < 3) throw const NetworkError('down');
  return AdapterResponse(
    statusCode: 200,
    headers:   const {},
    bodyBytes: Uint8List.fromList('{"ok":true}'.codeUnits),
  );
});

final client = ApiClient(
  ApiClientConfig.test(
    baseUrl: 'https://api.example.com',
    adapter: mock,
  ),
);

// Assert captured requests
expect(mock.received, hasLength(1));
expect(mock.received.first.method, 'GET');
expect(mock.received.first.headers['Authorization'], isNotNull);
```

Returns 404 automatically for any unregistered route. Add a `latency`
parameter to simulate network delay:

```dart
MockAdapter(latency: Duration(milliseconds: 50))
```

---

## Pluggable transport

Swap the underlying HTTP implementation without touching any other code:

```dart
// Default: package:http
ApiClientConfig(baseUrl: '...')

// Custom client factory (e.g. cupertino_http, cronet_http)
ApiClientConfig(
  baseUrl: '...',
  adapter: DefaultHttpAdapter(
    clientFactory: () => CupertinoClient.defaultSessionConfiguration(),
  ),
)

// Fully custom adapter (WebSocket bridge, gRPC, etc.)
class MyAdapter implements HttpAdapter {
  @override
  Future<AdapterResponse> send(AdapterRequest request) async { ... }
  @override
  void close() {}
}
```

**`AdapterRequest` carries:**
`method`, `url`, `headers`, `body`, `formData`, `isMultipart`, `timeout`,
`cancelToken`, `onSendProgress`, `onReceiveProgress`

**`AdapterResponse` carries:**
`statusCode`, `headers`, `bodyBytes`, `reasonPhrase`

---

## API reference

### Core

| Symbol | Description |
|---|---|
| `ApiClient` | Main HTTP client |
| `ApiClientConfig` | Configuration value object |
| `ApiClientInterface` | Deprecated abstract contract for `get/post/put/patch/delete` |
| `ApiResult<T>` | Sealed result returned by all HTTP verb methods |
| `Success<T>` | Successful `ApiResult` (carries `data`, `statusCode`, `headers`) |
| `Failure<T>` | Failed `ApiResult` (carries `error`, optional `statusCode`) |
| `ApiException` | Sealed base class for all errors |
| `NetworkError` | I/O / connectivity failure |
| `TimeoutError` | Request timed out |
| `CancelError` | Cancelled via `CancelToken` |
| `PayloadTooLargeError` | Configured payload byte limit exceeded |
| `HttpError` | Non-2xx HTTP status (carries `statusCode`, `body`, `headers`) |
| `ParseError` | Response body decode failure |
| `UnknownError` | Catch-all |
| `CancelToken` | Cancel one or more in-flight requests |
| `RequestOptions` | Per-request config overrides |
| `ResponseType` | `json` / `bytes` / `plainText` / `stream` |
| `FormData` | Multipart form data builder |
| `buildUri()` | Constructs `Uri` from base URL + endpoint + query params |
| `buildQueryString()` | Encodes a `Map<String, dynamic>` to a query string |

### Auth

| Symbol | Description |
|---|---|
| `TokenStorage` | Abstract interface (implement to plug in any backend) |
| `MemoryTokenStorage` | Volatile in-memory implementation |
| `CachedTokenStorage` | Memory-caching wrapper around any `TokenStorage` |
| `AuthInterceptor` | Attaches Bearer token, handles 401 + concurrent-safe refresh |

### Interceptors

| Symbol | Description |
|---|---|
| `Interceptor` | Base class (`onRequest` / `onResponse` / `onError`) |
| `InterceptorChain` | Executes the ordered list of interceptors |
| `RetryInterceptor` | Retry on configurable status codes and exception types |
| `RetryPolicy` | Controls max attempts, delays, jitter, `Retry-After` |
| `CacheInterceptor` | HTTP response cache with four cache modes |
| `CachePolicy` | Cache mode + TTL + ETag settings |
| `CacheStore` | Abstract cache backend interface |
| `EnumerableCacheStore` | Optional `keys()` capability enabling selective eviction |
| `MemoryCacheStore` | Bounded LRU in-memory cache |
| `HiveCacheStore` | Persistent Hive-backed cache (offline reads survive restarts) |
| `CacheEntry` | Cached response (key, body, headers, ETag, timestamp) |
| `CircuitBreakerInterceptor` | Per-host fail-fast when an origin is down |
| `CircuitState` | Circuit lifecycle: `closed` / `open` / `halfOpen` |
| `DedupInterceptor` | In-flight request deduplication |
| `OfflineQueueInterceptor` | Captures offline writes for later replay |
| `OfflineQueueStore` | Abstract queue backend interface |
| `PeekableOfflineQueueStore` | Non-destructive-read capability for crash-safe replay |
| `ReplaySafety` | Per-request delivery guarantee (`atLeastOnce` / `atMostOnce`) |
| `InMemoryOfflineQueueStore` | Volatile in-memory queue |
| `HiveOfflineQueueStore` | Persistent Hive-backed queue store |
| `OfflineQueueReplayer` | Delivers queued writes through a live client |
| `OfflineSyncManager` | Auto-replays the queue from a connectivity stream |
| `QueuedRequest` | Serialisable pending request (with `toJson()` / `fromJson()`) |
| `CurlLogger` | Logs requests as `curl` commands |
| `PrettyLogger` | Structured colour request/response logger |

### GraphQL

| Symbol | Description |
|---|---|
| `GraphQLClient` | GraphQL over HTTP (query / mutation / APQ) |
| `GraphQLResponse<T>` | Result with `data`, `errors`, `extensions` |
| `GraphQLError` | Single error from the `errors` array |

### Spec

| Symbol | Description |
|---|---|
| `ApiSpec` | API contract definition |
| `EndpointSpec` | Single REST endpoint (method, path, schema, examples) |
| `Schema` | JSON Schema-like type with runtime validation |
| `RequestExample` | Request body + schema |
| `ResponseExample` | Response body + status code |
| `SpecMockAdapter` | Drives `ApiClient` from an `ApiSpec` in tests |
| `OpenApiGenerator` | Generates OpenAPI 3.1 YAML |
| `MarkdownDocGenerator` | Generates Markdown API reference |
| `BackendGuideGenerator` | Generates backend implementation guide |
| `BackendFramework` | `express` / `fastapi` / `gin` |

---

## Migration from 0.1.x

| 0.1.x | 1.0.0 |
|---|---|
| `client.get('users')` | `client.get<dynamic>('users')` |
| `ApiClientConfig(requestInterceptor: x, responseInterceptor: y)` | `ApiClientConfig(interceptors: [x, y])` |
| Untyped response wrapper | `ApiResult<T>` (`T` defaults to `dynamic`) |
| Manual 401 retry logic | Built-in via `AuthInterceptor` + `refreshToken` |
| Manual retry-on-503 | `RetryInterceptor(policy: RetryPolicy.exponential(...))` |
| `lib/core/api_client.dart` | `lib/src/client/api_client.dart` |
| `lib/core/token_storage.dart` | `lib/src/auth/token_storage.dart` |

---

## Test suite

**Root-package and example tests — all passing** (verified with
`flutter test` at the repo root and in `example/`):

```text
$ flutter test
$ (cd example && flutter test)
All tests passed.
```

Tests are filed by the `lib/src` area they cover:

| Directory | Coverage |
|---|---|
| `test/client/` | `ApiClient` requests and typed results, response decoding, streaming, progress callbacks, cancellation, config customization |
| `test/core/` | `ApiResult`, `ApiException`, `CancelToken`, query building / `buildUri`, `FormData`, `RequestOptions`, pluggable serialization |
| `test/auth/` | `AuthInterceptor`, token storages, concurrent-401 refresh round trips |
| `test/http/` | `DefaultHttpAdapter`, `MockAdapter`, streaming transport |
| `test/interceptors/` | One file per interceptor: `chain_test.dart`, `cache_test.dart` (plus `cache_store_test.dart`, `cache_eviction_test.dart`), `retry_test.dart`, `dedup_test.dart`, `circuit_breaker_test.dart`, `logging_test.dart`, `request_identity_test.dart`, `chain_resource_safety_test.dart`, `dedup_cancellation_test.dart` |
| `test/offline/` | Queue and stores, `OfflineQueueInterceptor`, replayer, replay safety, never-sent handling, optimistic mutations, sync manager / auto replay |
| `test/spec/` | `ApiSpec`, `Schema`, `SpecMockAdapter`, OpenAPI / Markdown / backend-guide / test generators |
| `test/gen/` | CLI generator selection, generated spec discovery, builder template |
| `test/graphql/` | `GraphQLClient` flows and APQ |
| `test/integration/` | Multi-interceptor stacks, offline replay end to end, extension-point substitutability |
| `test/support/` | Shared non-test helpers (`liveness.dart`: `within` timeout guard) |

Run with coverage:

```bash
flutter test --coverage
genhtml coverage/lcov.info -o coverage/html
open coverage/html/index.html
```

---

## License

[MIT](LICENSE) — © 2024 Dhiraj Nikam
