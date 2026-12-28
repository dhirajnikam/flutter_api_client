# Architecture

This document describes the internal architecture of `flutter_api_client` to help contributors and maintainers understand how the package is structured.

## Design Principles

1. **Composability**: Features are modular and can be combined freely
2. **Type Safety**: Leverage Dart's type system for compile-time safety
3. **Zero Configuration**: Sensible defaults for common use cases
4. **Testability**: All components can be mocked and tested in isolation
5. **Extensibility**: Pluggable architecture for custom behavior

## High-Level Overview

```
┌─────────────────────────────────────────────────────────────┐
│                        ApiClient                             │
│  • Typed HTTP methods (get, post, put, patch, delete)      │
│  • Request orchestration                                     │
│  • Result type conversion (`ApiResult<T>`)                  │
└────────────┬────────────────────────────────────────────────┘
             │
             ▼
┌─────────────────────────────────────────────────────────────┐
│                  InterceptorChain                            │
│  • Sequential request processing                             │
│  • Reverse-order response processing                         │
│  • Error propagation                                         │
└────────────┬────────────────────────────────────────────────┘
             │
             ▼
┌─────────────────────────────────────────────────────────────┐
│                    Interceptors                              │
│  ┌───────────────┐  ┌───────────────┐  ┌────────────────┐  │
│  │     Retry     │  │     Cache     │  │      Auth      │  │
│  │  Interceptor  │  │  Interceptor  │  │  Interceptor   │  │
│  └───────────────┘  └───────────────┘  └────────────────┘  │
│  ┌───────────────┐  ┌───────────────┐  ┌────────────────┐  │
│  │     Dedup     │  │    Offline    │  │    Logging     │  │
│  │  Interceptor  │  │     Queue     │  │  Interceptors  │  │
│  └───────────────┘  └───────────────┘  └────────────────┘  │
└────────────┬────────────────────────────────────────────────┘
             │
             ▼
┌─────────────────────────────────────────────────────────────┐
│                     HttpAdapter                              │
│  • Default: package:http                                     │
│  • Pluggable: cupertino_http, cronet_http                   │
│  • Test: MockAdapter                                         │
│  • Spec: SpecMockAdapter                                     │
└─────────────────────────────────────────────────────────────┘
```

## Core Components

### 1. ApiClient (`lib/src/client/api_client.dart`)

The main entry point for making HTTP requests.

**Responsibilities:**
- Expose typed HTTP methods (`get<T>`, `post<T>`, etc.)
- Build complete URLs from base URL + endpoint
- Convert between `AdapterResponse` and public result types
- Manage global client state (base URL, headers, timeout)

**Key Methods:**

```dart
Future<ApiResult<T>> get<T>(String endpoint, {...})
Future<ApiResult<T>> post<T>(String endpoint, dynamic data, {...})
Future<ApiResult<T>> put<T>(String endpoint, dynamic data, {...})
Future<ApiResult<T>> patch<T>(String endpoint, dynamic data, {...})
Future<ApiResult<T>> delete<T>(String endpoint, {...})
```

**Design Decision**: One result type serves both common call sites and typed
error handling. `Success<T>` carries the decoded body, status code, and
headers. `Failure<T>` carries a typed `ApiException` with the optional HTTP
status code.

### 2. InterceptorChain (`lib/src/interceptors/interceptor_chain.dart`)

Manages the ordered execution of interceptors.

**Request Flow** (forward order):
```
AuthInterceptor → RetryInterceptor → CacheInterceptor → DedupInterceptor → Adapter
```

**Response Flow** (reverse order):
```
Adapter → DedupInterceptor → CacheInterceptor → RetryInterceptor → AuthInterceptor
```

**Control Flow Results:**
- `ProceedResult`: Continue to next interceptor
- `ResolveResult`: Short-circuit with success response
- `RejectResult`: Short-circuit with error

**Design Decision**: Reverse order on response ensures interceptors can handle their own modifications (e.g., cache writes, retry logic).

### 3. Interceptor Base (`lib/src/interceptors/interceptor.dart`)

Abstract base class for all interceptors.

**Hooks:**

```dart
abstract class Interceptor {
  Future<InterceptorResult> onRequest(InterceptedRequest req);
  Future<InterceptorResult> onResponse(InterceptedRequest req, AdapterResponse res);
  Future<InterceptorResult> onError(InterceptedRequest req, ApiException err);
}
```

**Design Decision**: Three separate hooks allow interceptors to act at different stages without complex conditional logic.

## Interceptor Details

### RetryInterceptor

**Location**: `lib/src/interceptors/retry/retry_interceptor.dart`

**Algorithm**: Exponential backoff with optional jitter

```
delay = min(baseDelay * 2^attempt + jitter, maxDelay)
```

**Retry Conditions**:
- Network errors on methods in `safeMethods`
- Timeout errors on methods in `safeMethods`
- Configurable HTTP status codes (default: 408, 429, 500-504) on methods in `safeMethods`

**Respect Retry-After**: Parses both delay-seconds and HTTP-date formats

**Design Decision**: Retries are opt-in for safe methods by default. Mutating requests are not retried unless the caller explicitly broadens `safeMethods`.

### CacheInterceptor

**Location**: `lib/src/interceptors/cache/cache_interceptor.dart`

**Cache Strategies**:

| Strategy | Behavior |
|----------|----------|
| `networkFirst` | Always hit network; cache is fallback |
| `cacheFirst` | Serve from cache if fresh; network on miss |
| `staleWhileRevalidate` | For positive TTL buffered GETs, return cached data immediately and refresh stale hits in the background. Zero TTL keeps network-first fallback. |
| `cacheOnly` | Never hit network; 504 on miss |

**ETag Flow**:
1. Store ETag from response
2. Add `If-None-Match` on next request
3. On 304, return cached entry

**Design Decision**: Responses the cache produces itself (hits, revalidated 304s, the `cacheOnly` 504) are a package-internal `AdapterResponse` subclass; retry, the breaker and the cache itself check that type, never a header, so an origin cannot pass itself off as the cache. The `x-fac-cache-hit` response header is still added for callers but decides nothing.

Cache and dedup bypass bodies because custom serializers and one-shot streams cannot safely be evaluated twice. Keys retain the method and path for eviction and hash the URL from the configured query encoder, session and headers. The cache omits its ETag validator from identity. Dedup includes the validator.

Background refresh starts a fresh chain with original options, checks identity again after authentication and bypasses foreground dedup. A per-interceptor set limits concurrent refreshes for one key. Failures leave the caller's stale result intact. Origin max-age limits offline reuse.

**Design Decision**: The identity key (see `requestIdentityKey`) also includes the request headers — notably `Authorization`. Cached bodies must never leak across credentials, so a token refresh deliberately cold-starts the cache (and stops dedup coalescing) across the refresh boundary. The one-time re-fetch after a refresh is the accepted price of credential isolation.

### DedupInterceptor

**Location**: `lib/src/interceptors/dedup/dedup_interceptor.dart`

**Algorithm**:
1. On request, check if identical request is in-flight
2. If yes, wait for that request's future
3. If no, start new request and store future
4. On response/error, remove from in-flight map

**Key**: method, encoded URL, session and headers including conditional validators

**Design Decision**: Only GET and HEAD are deduplicated by default. Mutations (POST, PUT, etc.) are not safe to deduplicate.

### AuthInterceptor

**Location**: `lib/src/auth/auth_interceptor.dart`

The client captures a non-secret login generation before asynchronous
interception. Authentication checks it after token reads, around refresh and
again before transport. The interceptor shares one refresh future among
requests from the same generation and token. Logout, changed generations
and unbound external token changes stop the retry. The application owns
generation rotation and must fence its refresh writes against logout.

Credential-bearing requests stay on the configured origin. The client checks
the resolved destination again after interception and requests no automatic
redirects from the adapter.

### OfflineQueueInterceptor

**Location**: `lib/src/offline/offline_queue_interceptor.dart`

**Flow**

1. Run ordinary error handlers, including retries, before offline capture.
2. Snapshot an eligible write with its original login generation. Reject
   unsafe payloads and ambiguous unkeyed creates under the default policy.
3. Check ownership before replay and dispatch. Reserve at-most-once writes
   before sending. Atomically replace retryable attempts in built-in stores.
4. Acknowledge success by ID. Keep terminal failures available for manual
   reconciliation via `deadLetters()`. An archive can also contain an
   interrupted operation with an unknown remote outcome.

**Persistence** — Hive provides keyed persistence. Memory is volatile.
Recovery-capable stores coordinate replay inside one isolate. The application
must serialize independent processes and own any local database transaction.

**Design Decision**: Read-only methods (GET, HEAD) are never enqueued because retrying them later may return different data. A store failure while enqueueing never masks the original network error. Overlapping `replay()` calls coalesce into a single pass so a chatty connectivity listener cannot double-send the queue.

### CircuitBreakerInterceptor

**Location**: `lib/src/interceptors/circuit_breaker/circuit_breaker_interceptor.dart`

**Flow**: per-host circuits count consecutive transport failures (network/timeout errors and HTTP 5xx). At `failureThreshold` the circuit opens and requests to that host reject immediately with a `NetworkError` until `cooldown` elapses; then one half-open probe decides between closing (success) and reopening (failure). The admitted probe is tagged in the request's interceptor state (`InterceptedRequest.extra`, never sent), so its own retries from an interceptor below the breaker go through and its final outcome is recorded. While the circuit is open or half-open only that probe's outcome counts; late outcomes from earlier requests (or a replaced probe) are ignored. A probe whose outcome still goes unrecorded (e.g. cancelled) is replaced after another `cooldown`, so the circuit cannot stay half-open forever.

**Design Decision**: rejections reuse `NetworkError` (marked `sent: false`, so replay can re-queue them without counting an attempt) rather than adding a new `ApiException` subtype — `ApiException` is sealed, so a new subtype would break user code that switches exhaustively. The breaker marks the rejected attempt as never sent (a package-internal `SendState` in `InterceptedRequest.extra`, which the chain resets per attempt and sets to "may have been sent" just before transport), so the chain's error pass never counts a fail-fast as another origin failure, however an interceptor below re-wraps the error. 4xx responses and cancellations never trip the circuit (they prove reachability or say nothing about it).

### Offline sync (OfflineSyncManager)

**Location**: `lib/src/offline/offline_sync_manager.dart`

Bridges a user-supplied `Stream<bool>` connectivity signal to `OfflineQueueReplayer`: replay on every online event, re-schedule after `retryDelay` while passes leave transient failures re-enqueued, cancel on offline, coalesce overlapping triggers via the replayer's single-pass guarantee. Dependency-light by design — the package does not bundle a connectivity plugin.

### Logging Interceptors

**CurlLogger** (`lib/src/interceptors/logging/curl_logger.dart`):
- Outputs ready-to-paste `curl` commands
- Useful for debugging with real curl

**PrettyLogger** (`lib/src/interceptors/logging/pretty_logger.dart`):
- Structured console output with box-drawing characters
- Redacts sensitive headers by default

**Design Decision**: Two loggers serve different needs (quick copy-paste vs. readable console).

## Result Types

### ApiResult<T>

**Location**: `lib/src/core/api_result.dart`

Sealed result type returned by all HTTP verb methods:

```dart
sealed class ApiResult<T> {
  bool get isSuccess;
  bool get isFailure;
  T? get data;
  ApiException? get error;
  String? get errorMessage;
  int? get statusCode;
  Map<String, String> get headers;

  R when<R>({
    required R Function(T data) success,
    required R Function(ApiException error) failure,
  });
}
```

**Use Case**: One result model for both convenience checks and exhaustive
error handling.

### Parse behavior

For `ResponseType.json` responses:

- empty successful bodies decode to `null` when the requested `T` can represent `null`
- malformed successful JSON bodies raise `ParseError`
- obvious text / HTML successful bodies raise `ParseError`
- non-2xx responses remain `HttpError`, even if their body is malformed

## Exception Hierarchy

```
ApiException (sealed)
├── NetworkError        — DNS, connection failures
├── TimeoutError        — Request exceeded timeout
├── CancelError         — User cancelled via CancelToken
├── HttpError           — Non-2xx status codes
├── ParseError          — JSON decode failures
├── PayloadTooLargeError — Request/response body exceeds configured byte cap
└── UnknownError        — Catch-all for unexpected errors
```

**Design Decision**: Sealed exception class enables exhaustive `switch` statements for error handling.

## Spec System

The spec system generates multiple outputs from a single `ApiSpec` definition.

### ApiSpec

**Location**: `lib/src/spec/api_spec.dart`

**Components**:
- `EndpointSpec`: REST endpoints with method, path, schema, examples
- `GraphQLOperation`: GraphQL queries, mutations, subscriptions
- `Schema`: JSON Schema-like validation rules
- `ResponseExample`: Example responses with status codes

### Generators

**OpenApiGenerator** (`lib/src/spec/openapi_generator.dart`):
- Produces OpenAPI 3.1 YAML/JSON
- Compatible with Swagger UI, Postman, etc.

**MarkdownDocGenerator** (`lib/src/spec/markdown_doc_generator.dart`):
- Human-readable API reference
- Grouped by endpoint categories
- Includes request/response examples

**BackendGuideGenerator** (`lib/src/spec/backend_guide_generator.dart`):
- Implementation guide for backend developers
- Route tables, validation rules, handler skeletons
- Framework-specific snippets (Express, FastAPI, Gin)

**TestGenerator** (`lib/src/spec/test_generator.dart`):
- Complete runnable test suite
- Happy path, auth checks, error responses, schema validation

### SpecMockAdapter

**Location**: `lib/src/spec/spec_mock_adapter.dart`

**How It Works**:
1. Request arrives
2. Match against spec endpoints by pattern
3. Validate request body against `Schema`
4. Return declared `ResponseExample`
5. Support `statusOverrides` for error testing

**Design Decision**: Schema validation at mock level catches contract violations early in tests.

## GraphQL Support

### GraphQLClient

**Location**: `lib/src/graphql/graphql_client.dart`

Thin wrapper around `ApiClient` that implements GraphQL-over-HTTP protocol.

**Request Format**:
```json
{
  "query": "...",
  "variables": {...},
  "operationName": "..."
}
```

**Response Format**:
```json
{
  "data": {...},
  "errors": [{...}],
  "extensions": {...}
}
```

**APQ (Automatic Persisted Queries)**:
1. Send SHA-256 hash of query
2. On `PersistedQueryNotFound`, send full query
3. Server caches by hash for future requests

**Design Decision**: Reuses all `ApiClient` interceptors automatically (cache, retry, auth, etc.).

## Transport Layer

### HttpAdapter Interface

**Location**: `lib/src/http/http_adapter.dart`

```dart
abstract class HttpAdapter {
  Future<AdapterResponse> send(AdapterRequest request);
  void close();
}
```

**Design Decision**: Thin abstraction allows swapping HTTP implementation without changing any business logic.

### DefaultHttpAdapter

**Location**: `lib/src/http/default_http_adapter.dart`

Uses `package:http`:
- Reuses a client by default, with request-scoped abort triggers
- Supports progress callbacks via streamed requests
- Handles multipart form data

### MockAdapter

**Location**: `lib/src/http/mock_adapter.dart`

Route-based mocking:

```dart
mock.on('GET', RegExp(r'/users$'), statusCode: 200, body: {...});
mock.onRequest('POST', RegExp(r'/login$'), (req) async {
  // Stateful/conditional responses
  return AdapterResponse(...);
});
```

**Design Decision**: Separate from `SpecMockAdapter` for fine-grained test control when you don't have a spec.

## WebSocket

### WebSocketClient

**Location**: `lib/src/websocket/websocket_client.dart`

A standalone client, independent of `ApiClient` and the interceptor chain (a
socket is a long-lived connection, not a request/response pair). It imports
nothing else from the package.

**Flow**:
1. `connect()` resolves the URL (`urlProvider` runs before every attempt, so a
   fresh token can be appended), opens a `WebSocketConnection`, and waits for
   `ready` within `connectTimeout`
2. On open, messages queued while disconnected are flushed in order
3. On a drop, `WebSocketReconnect` schedules the next attempt
   (`baseDelay * 2^attempt`, capped at `maxDelay`, optional jitter) unless
   `maxAttempts` or `shouldReconnect` says stop
4. `WebSocketHeartbeat` pings after `interval` without traffic and drops the
   connection when nothing arrives within `timeout`

**Design Decision**: Every connection attempt gets a generation number. Timers
and stream callbacks capture it and do nothing once it is stale, so an event
from a superseded socket can never touch the current one.

**Design Decision**: The transport is the small `WebSocketConnection`
interface. The default wraps `package:web_socket_channel` (works on every
platform including web); tests fake it without a network.

## Token Storage

### TokenStorage Interface

**Location**: `lib/src/auth/token_storage.dart`

```dart
abstract class TokenStorage {
  Future<String?> getAccessToken();
  Future<void> setAccessToken(String? token);
  Future<String?> getRefreshToken();
  Future<void> setRefreshToken(String? token);
  Future<void> clear();
}
```

**Implementations**:

**MemoryTokenStorage**: Volatile, for tests and simple apps

**CachedTokenStorage**: Wraps any `TokenStorage` with in-memory cache
- First read hits delegate (e.g., FlutterSecureStorage)
- Subsequent reads are synchronous from cache
- Writes update memory immediately and serialize persistence with logout
- A delayed delegate read cannot replace newer credentials or undo logout

**Design Decision**: Cache layer dramatically improves performance when storage backend is slow (e.g., encrypted secure storage).

## Code Generation

### Build System

**ApiSpecBuilder** (`lib/src/gen/api_spec_builder.dart`):
- Scans for `@ApiSpecEntry()` annotations
- Generates `part` file with spec accessor
- Enables static access to spec from tests

### CLI Tool

**gen.dart** (`bin/gen.dart`):
- Discovers specs in project
- Generates OpenAPI, Markdown, backend guide, tests
- Flags: `--only` with any of `openapi`, `reference`, `backend`, `tests` (comma-separated), e.g. `--only tests` or `--only openapi,backend`

**Design Decision**: Separate CLI from build_runner allows on-demand doc generation without full rebuild.

## Testing Strategy

### Unit Tests

Each component has isolated unit tests:
- `test/core/api_result_test.dart`: Result type behavior
- `test/interceptors/cache_test.dart`: All cache strategies
- `test/interceptors/retry_test.dart`: Retry conditions
- `test/http/mock_adapter_test.dart`: Routing and capture

### Integration Tests

Full stack tests with real interceptor chains:
- `test/integration/interceptor_stack_test.dart`: Multi-interceptor scenarios
- `test/spec/spec_mock_adapter_test.dart`: Spec → mock → request flow

### Coverage

Current: **all tests passing** (`flutter test`)

Aim: >90% line coverage

**Design Decision**: Every public API has tests. Edge cases are covered when discovered via issues.

## Performance Considerations

### Memory

- **MemoryCacheStore**: Bounded LRU cache (default 256 entries)
- **DedupInterceptor**: In-flight map cleared on response/error
- **CachedTokenStorage**: Single token cached, not entire storage

### Network

- **Request dedup**: Prevents redundant network calls
- **Caching**: Reduces bandwidth and latency
- **ETag**: Conditional requests save bandwidth
- **APQ**: Reduces query payload size

### Concurrency

- **Auth refresh**: Single refresh call for concurrent 401s
- **Dedup**: Identical requests share one future
- **Http.Client**: Shared until close, or one per request with an explicit factory

## Versioning & Compatibility

**Semantic Versioning**: MAJOR.MINOR.PATCH

- **1.0.0**: Initial stable release
- **1.0.x**: Bug fixes, docs improvements
- **1.1.0**: Real streaming, offline-queue replay, hardened retries/cache/dedup
- **1.x.x**: New features, backwards compatible
- **2.0.0**: Breaking changes

**Dart/Flutter Support**: SDK ≥3.0.0

**Design Decision**: Use stable features only; avoid experimental Dart features for maximum compatibility.

## Future Architecture Considerations

### Planned Enhancements

1. **Metrics**: Built-in telemetry (request counts, latency)

> Note: streaming downloads shipped in 1.1.0 via `ApiClient.stream()` /
> `HttpStreamResponse`; offline-queue replay shipped via `OfflineQueueReplayer`.

### Design Philosophy

- **Opt-in complexity**: Advanced features are optional
- **Interoperability**: Work with existing Flutter/Dart ecosystem
- **Documentation-first**: Every feature must have examples
- **Testing-first**: Tests before implementation

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for:
- Code style guidelines
- PR process
- Testing requirements
- Commit conventions

## Questions?

Open a [GitHub Discussion](https://github.com/dhirajnikam/flutter_api_client/discussions) or issue.
