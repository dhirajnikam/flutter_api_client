## 2.0.0-dev.4

**Release Date**: 2026-12-27  
**Type**: Pre-release of the 2.0.0 major. Opt in with `flutter_api_client: ^2.0.0-dev.4`.  
**Breaking Changes**: None since 2.0.0-dev.3.

### Security

* A custom `authHeaderName` header is no longer sent along a redirect to
  another host, port or scheme. `Authorization` already was not. This includes
  `http` to `https` on the same host, so use an `https` base URL. On web the
  browser follows redirects itself and this does not apply.

### Fixed

* A multipart upload answered 401 returns that 401 after refreshing the token,
  instead of failing as a `NetworkError` while trying to reread the file.
* A refresh callback that calls the same client and gets a 401 no longer hangs.
* `CachedTokenStorage` no longer brings back a token when a logout lands during
  the first read.
* A failed `stream()` call reports the server's error message, and cancelling
  works while it waits for the headers.
* `isMultipart: true` with a `Map` that is not `Map<String, dynamic>` sends its
  fields.
* A replayed write answered with a non-JSON 2xx counts as delivered instead of
  being dead-lettered and rolled back. An HTML page is still dead-lettered.
* A queued `client.request('DELETE', data: ...)` is replayed with its body.
* The cache and dedup key includes the request body, so two `QUERY` requests no
  longer share a response. Cached entries of requests with a body are fetched
  again once.
* Requests joined by dedup count once for the circuit breaker, and an open
  circuit is no longer retried with backoff.
* A request that joined another through dedup no longer retries the shared 5xx
  response again.
* Cancelling ends a retry backoff at once.
* A throwing rollback, `onOutcome` or store during a background sync pass is no
  longer an unhandled error; the pass is retried.
* A GraphQL 4xx/5xx without `errors` sets `networkError`, and a malformed error
  envelope no longer throws.
* `SpecMockAdapter` matches paths containing `$`, `+` or brackets, and a
  `baseUrl` ending in `/`.
* Generated tests send a body that satisfies the request schema, and
  `openapi.yaml` quotes strings that start with a comma.
* `WebSocketClient.dispose()` cannot leave a connection reopened by a `states`
  listener.

## 2.0.0-dev.3

**Release Date**: 2026-12-22  
**Type**: Pre-release of the 2.0.0 major. Opt in with `flutter_api_client: ^2.0.0-dev.3`.  
**Breaking Changes**: Yes, for users of the Hive stores. See [MIGRATION.md](MIGRATION.md#hive--hive_ce).

### Breaking

* `HiveCacheStore` and `HiveOfflineQueueStore` take a `Box<String>` from
  `hive_ce` instead of `hive`. Replace the `hive` dependency with `hive_ce` and
  import `package:hive_ce/hive_ce.dart`. Box files written by `hive` 2.2.3
  still open, so queued requests and cached responses are kept.

### Added

* The package is WASM-ready. `hive` was the only dependency importing
  `dart:html`.

## 2.0.0-dev.2

**Release Date**: 2026-12-19  
**Type**: Pre-release of the 2.0.0 major. Opt in with `flutter_api_client: ^2.0.0-dev.2`.  
**Breaking Changes**: Yes, for build_runner users. See [MIGRATION.md](MIGRATION.md#the-builders-moved-to-flutter_api_client_generator).

### Breaking

* The build_runner builders moved to a new package,
  `flutter_api_client_generator`, so apps that only use the runtime client no
  longer depend on `build`, `source_gen` (and through it `analyzer`), `glob`
  or `build_config`. Code generation users add the
  `flutter_api_client_generator` dev dependency; its builders apply
  automatically, so the `flutter_api_client|…` entries in `build.yaml` can be
  deleted (left in, build_runner only warns). Without the new dependency
  build_runner writes nothing. The generated files are unchanged.
  `@ApiSpecEntry` and `dart run flutter_api_client:gen` stay in this package.

## 2.0.0-dev.1

**Release Date**: 2026-12-02  
**Type**: Pre-release of the 2.0.0 major. Opt in with `flutter_api_client: ^2.0.0-dev.1`.  
**Contents**: Major Release (fixed interceptor order, offline outbox, ErrorMessageExtractor)  
**Breaking Changes**: Yes. See [MIGRATION.md](MIGRATION.md).

Upgrading from 1.x: see [MIGRATION.md](MIGRATION.md). `dart fix --apply`
makes the renames (the package ships `lib/fix_data.yaml`); the guide covers
the rest, including the silent changes.

### Breaking

* The SDK floor is Dart 3.12 / Flutter 3.44.5 (`sdk: ^3.12.0`,
  `flutter: ">=3.44.5"`).
* `OfflineQueueInterceptor`, `OfflineQueueStore`, `QueuedRequest` and the
  rest of `offline_queue.dart` moved from `lib/src/offline/` to
  `lib/src/interceptors/offline_queue/`. They are still exported from
  `package:flutter_api_client/flutter_api_client.dart`; only deep `src/`
  imports need updating.
* `AdapterResponse`, `RetryPolicy` and `CachePolicy` (with `CacheMode`) moved
  to `lib/src/core/`. They are still exported from
  `package:flutter_api_client/flutter_api_client.dart`; only deep `src/`
  imports need updating.
* `RequestOptions.retryPolicy` is typed `RetryPolicy?` and
  `RequestOptions.cachePolicy` is typed `CachePolicy?`.
* `RetryPolicyInterface` and `CachePolicyInterface` are removed. Use
  `RetryPolicy` and `CachePolicy`.
* Removed the 1.x deprecations:
  * `ApiResult.dataOrNull` / `errorOrNull`: use `data` / `error`.
  * `RequestOptions.tag` (and its constructor and `copyWith` parameter).
  * `ResponseType.stream`: use `ResponseType.bytes`, or `ApiClient.stream`
    for an unbuffered body.
  * `CachedTokenStorage.updateAccessToken` / `updateRefreshToken`: use
    `setAccessToken` / `setRefreshToken`.
  * `ApiClientInterface`: depend on `ApiClient`.
  * `ClientCustomization` and the `customization:` parameter of
    `ApiClientConfig.withToken` / `.withStorage` / `.test`. The factories now
    take `defaultHeaders`, `defaultAccept`, `defaultAcceptLanguage`,
    `defaultContentType`, `authHeaderName`, `bodySerializer`,
    `responseJsonCodec`, `charset`, `queryEncoder` and `isSuccessStatus`
    directly, with the main constructor's defaults.
  * `OfflineAutoReplay`: use `OfflineSyncManager` with `onlineStream`.
  * `GraphQLException`: read `GraphQLResponse.errors`.
* `ErrorMessageExtractor` replaces `ResponseHandlerInterface` and
  `ResponseHandler`, and `ApiClientConfig.responseHandler` becomes
  `errorMessageExtractor`. `extract(AdapterResponse response, Object? body)`
  is called only for responses `isSuccessStatus` treats as failures; `body` is
  decoded once with `responseJsonCodec` (`null` when empty or undecodable),
  and returning `null` falls back to `HTTP <status>`.
  `DefaultErrorMessageExtractor({charset})` keeps the 1.12 message rules.
  `ResponseHandlerInterface.isHtmlOrTextResponse` is gone.
* `Success` gains `fromCache` (default `false`): `true` for a cache hit, a
  304 the cache revalidated, and the cached body served when the network
  failed, including for dedup followers that share such a response. The
  `x-fac-cache-hit` response header is no longer added (silent change); read
  `fromCache` instead. A `cacheOnly` miss is still a 504 `Failure`.
* The package owns the interceptor order. `ApiClientConfig` (and
  `.withToken` / `.withStorage` / `.test`) takes the bundled interceptors in
  typed slots: `dedup:`, `cache:`, `offlineQueue:`, `circuitBreaker:` and
  `retry:`. The chain is fixed, outermost first: auth → `interceptors` →
  dedup → cache → offline queue → circuit breaker → retry →
  `attemptInterceptors` → transport (silent change for apps that listed the
  bundled interceptors in another order).
* `interceptors:` takes only custom interceptors, and they run once per call
  (again only when an auth refresh restarts the call), before dedup and cache,
  so headers they add count in the cache and dedup key. The new
  `attemptInterceptors:` run on every retry attempt, next to the transport,
  on a copy of the request: headers they add are not in the cache or dedup
  key and are not stored with a queued write, and a cache hit never reaches
  them. Put `PrettyLogger`, `CurlLogger` and request signing there.
* A `DedupInterceptor`, `CacheInterceptor`, `OfflineQueueInterceptor`,
  `CircuitBreakerInterceptor` or `RetryInterceptor` (or a subclass) in
  `interceptors:` or `attemptInterceptors:` throws an `ArgumentError` naming
  the slot to use, when the `ApiClientConfig` is built.
* `OfflineQueueInterceptor` no longer tracks the copy it queued per retry
  attempt (1.12's `onResponse` override is gone). In its slot it sees only a
  call's final error, so a write is queued at most once per call and never
  after a retry delivered it, a cancel ended it, or the server answered.
* Offline writes are captured only by the `OfflineQueueInterceptor` in the
  `offlineQueue` slot, from the resolved request: the pinned base URL, the
  merged default and extra headers, and the configured credential header left
  out. `ApiClient.offlineQueue` returns that interceptor.
* `OfflineMutations({required ApiClient client})`: the `store:` parameter is
  removed; the client must have an `offlineQueue`, and `mutate` throws a
  `StateError` (before `apply`) without one. `mutate` sends its write tagged
  for the interceptor, which queues it on any transient error (its `isOnline`
  probe and `methods` filter do not apply) with `mutate`'s `priority` and
  `replaySafety`. The interceptor's `onQueued` now fires for `mutate` writes.
  A write that cannot be queued (a `FormData` body, or the store failed) is
  rolled back.
* `OfflineMutations.buildReplayer` and `OfflineMutations.handleOutcome` are
  removed. An `OfflineSyncManager` on the same client runs a `mutate`
  rollback when its write is dead-lettered, before calling `onOutcome`.
* `OfflineQueueReplayer` is no longer exported (with it go `replay()` and
  1.12's `pendingCount`). `OfflineSyncManager({required ApiClient client,
  ...})` replaces `OfflineSyncManager(replayer: ...)` and takes the replay
  options itself: `maxAttempts`, `compare`, `haltOnFailure`,
  `neverSentMaxAge`, `onDeadLetter` and `onOutcome`, next to `onlineStream`,
  `retryDelay`, `replayOnStart`, `onReport` and `fetchSteps`. Its store is the
  client's `offlineQueue` store (a `StateError` without one). It adds
  `pendingCount`; run a pass with `syncNow()` or `runOnce()`. It is the one
  guard against overlapping passes. `ReplayOutcome` and `OfflineReplayReport`
  are still exported.
* `OfflineQueueStore` is exactly `enqueue`, `peekAll`, `remove(id)` and
  `length`: `drain()` is removed and `PeekableOfflineQueueStore` is merged
  into it. A custom store must implement `peekAll` and `remove`. Records stay
  stored until each one settles, so a replay pass can no longer drop a
  drain-only store's tail. The persisted `QueuedRequest` JSON is unchanged.

## 1.12.0

**Release Date**: 2026-12-01  
**Type**: Minor Release (offline outbox, typed cache provenance, one response reader)  
**Breaking Changes**: None. `OfflineQueueReplayer.pendingCount` is a new
member, so a class that `implements OfflineQueueReplayer` must add it.

### Added

* `OfflineQueueReplayer.pendingCount`: how many queued requests the next pass
  would try.
* `ResponseHandler` takes optional `jsonCodec` and `isSuccessStatus`;
  `ApiClient` passes its config values to the default handler.

### Changed

* Replays and `mutate` sends are no longer marked with the internal
  `x-fac-offline-replay` request header. Caller-supplied `x-fac-*` headers are
  still never sent or persisted.
* `x-fac-cache-hit` is still added to cache-produced responses, but is
  informational only; no interceptor reads it any more.
* `CircuitBreakerInterceptor` recognises its own fail-fast rejection by an
  internal per-attempt send state instead of tracking the error object, so it
  no longer depends on how `RetryInterceptor` re-wraps it. No behaviour change.

### Deprecated

* `ResponseHandlerInterface.isHtmlOrTextResponse`: no longer called by
  `ApiClient`. To be removed from the interface in 2.0.0.

### Fixed

* `OfflineMutations.mutate` through a client that also has
  `OfflineQueueInterceptor` queued a failed write twice (once per layer); the
  write is now queued once, by `mutate`, into its own store. The interceptor's
  `onQueued` does not fire for it.
* `mutate` rejects an unsupported method before running `apply`, and a queued
  mutation keeps the request's `extraHeaders`, like an intercepted write.
* With a custom `isSuccessStatus` that treats a 2xx as a failure, the default
  `ResponseHandler` now applies its usual failure messages (the body's
  `message` / `error`, "Server returned an empty response", "An unknown error
  occurred.", …) instead of a generic `HTTP <status>`.
* The default `ResponseHandler` reads error bodies with the configured
  `responseJsonCodec` instead of `jsonDecode`, so a non-JSON codec gets real
  error messages. If an unwrapping codec drops the message, the handler falls
  back to the `message` / `error` on the raw body.
* The "received text/html" parse-error wording no longer depends on a custom
  handler's `isHtmlOrTextResponse`.
* With `OfflineQueueInterceptor` below a `RetryInterceptor` that retries
  writes, every failed attempt queued its own copy, and a write the retry
  delivered stayed queued and was replayed. The write is now queued once
  (`onQueued` fires once), and the copy is removed when a later attempt gets a
  response from the server or fails for good (e.g. is cancelled in flight).
  A copy can still be sent with a drain-only store, after a sync pass during
  the retry backoff, or when the request is cancelled during the backoff; put
  `OfflineQueueInterceptor` before `RetryInterceptor` to avoid all three.
* An origin response that happens to carry an `x-fac-cache-hit` header is no
  longer mistaken for a cache-served one: `RetryInterceptor` retries it,
  `CacheInterceptor` caches it, and `CircuitBreakerInterceptor` counts it. The
  bundled interceptors now recognise cache-produced responses by an internal
  type instead of the header.

## 1.11.0

**Release Date**: 2026-11-23  
**Type**: Minor Release (WebSocket client)  
**Breaking Changes**: None.

### Added

* `WebSocketClient`: a WebSocket client with auto-reconnect (exponential
  backoff with jitter, `maxAttempts`, `shouldReconnect`), a heartbeat that
  drops a silent connection, a bounded queue for messages sent while
  disconnected, a connect timeout, and JSON framing by default with pluggable
  `encode` / `decode`. Events are broadcast streams: `messages`, `states`,
  `errors`, `closes`.
* `WebSocketConnection` / `WebSocketConnector`: the transport interface, for
  custom transports and for tests without a network.

### Dependencies

* Adds `web_socket_channel` (`>=2.4.0 <4.0.0`).

## 1.10.1

**Release Date**: 2026-11-18  
**Type**: Patch Release (iOS background sync recipe)  
**Breaking Changes**: None. No change under `lib/`.

### Fixed

* `BACKGROUND_SYNC.md` and the example: a background task that finds the app
  alive now waits for the app's sync and returns its result. It used to report
  success at once, and iOS suspends the app the moment a task completes, so
  the sync was cut off before anything was sent.
* The app registers its hand-off port before it opens the queue box, so a task
  that fires during startup cannot open the box from a second isolate.

### Documentation

* `BACKGROUND_SYNC.md`: on iOS the Dart `frequency` and `constraints` are
  ignored for the periodic task; a one-off task runs at once rather than
  crashing (it stays Android-only); the `AppDelegate` snippet uses
  `earliestBeginInSeconds:` in place of the deprecated `frequency:`.

## 1.10.0

**Release Date**: 2026-11-17  
**Type**: Minor Release (offline sync sequencing)  
**Breaking Changes**: None. Both options are off by default.

### Added

* `OfflineSyncManager.fetchSteps` — fetches that run in list order after the
  queued uploads, and only once the queue is empty. A step that returns
  `false` or throws stops the sequence and the pass is retried after
  `retryDelay` while the device is online.
* `OfflineSyncManager.runOnce()` — one pass of uploads then fetches that
  returns whether everything finished, for an OS background task running
  while the app is backgrounded or terminated. `BACKGROUND_SYNC.md` now uses
  it, with one shared sync definition for the app and the task.
* `OfflineQueueReplayer.haltOnFailure` (also on
  `OfflineMutations.buildReplayer`) — stop a pass at the first request that is
  put back for later, so a dependent write is never sent ahead of it.

### Example

* New **Offline sync** tab, with Android and iOS platform folders, running the
  `BACKGROUND_SYNC.md` recipe: sync in the app, from a background task, and
  after the app is killed.

### Documentation

* `BACKGROUND_SYNC.md` platform setup rewritten for `workmanager` 0.10: a
  permissions table, the iOS `Info.plist` keys and plugin registrant callback,
  and the cases no permission covers (force-quit, battery optimisation). It
  now also registers the iOS task at launch (the app crashes without it) and
  asks Android for a run as soon as the network returns.
* Connectivity snippets use the list that `connectivity_plus` 6+ returns.

### Fixed

* `OfflineSyncManager` now runs one pass at a time. Overlapping triggers
  already shared one replay, but each one called `onReport` and scheduled its
  own retry.

## 1.9.3

**Release Date**: 2026-11-17  
**Type**: Patch Release (dependency declaration and project tooling only)  
**Breaking Changes**: None. No library code changed.

### Changed

* `build_config: ^1.3.0` is now a declared dependency, as its documentation
  asks of any package published with a `build.yaml`. It was already resolved
  transitively through `build_runner`.
* The example app now has a `build.yaml` that opts into the builders, so
  `dart run build_runner build` there regenerates its checked-in files.

### Internal

* CI fails on an import cycle between files under `lib/` (`lakos`), and
  regenerates and tests the example app so a break in the builder path is caught.
* Added `AGENTS.md` with the check commands and the folder import direction.

## 1.9.2

**Release Date**: 2026-11-16  
**Type**: Patch Release (dependency constraints only)  
**Breaking Changes**: None.

### Changed

* `build` constraint widened from `^4.0.6` to `>=4.0.6 <6.0.0`, so the package
  resolves with `build` 5.0.0 while still accepting 4.x. The builders were run
  against both majors and produce identical output.
* Added a `glob: ^2.1.1` floor. Older `glob` releases pull in a `file` version
  that no longer compiles on current Dart, which broke builds and tests when
  resolving to the lowest allowed dependency versions.

## 1.9.1

**Release Date**: 2026-11-14  
**Type**: Patch Release (internal restructuring only)  
**Breaking Changes**: None. No exported name was added, removed or changed.

### Changed

* `response_handler.dart` moved from `lib/src/response/` to `lib/src/client/`,
  next to the client code that is its only user. `ResponseHandler` and
  `ResponseHandlerInterface` are still exported from
  `package:flutter_api_client/flutter_api_client.dart`; only code that imported
  the file from `lib/src` directly (which Dart's package rules advise against)
  needs to update its path.

## 1.9.0

**Release Date**: 2026-11-13  
**Type**: Minor Release (additive API, deprecations, bug fixes, internal restructuring)  
**Breaking Changes**: None (backward compatible with 1.8.0). No exported name
was removed or changed. Note that `ApiClient` gained a method, so a test fake
written as `implements ApiClient` must add `request`.

### Added

* **`ApiClient.request<T>(method, endpoint, ...)`** — send with an arbitrary
  HTTP method. `get`/`post`/`put`/`patch`/`delete`/`query` are shorthands for
  it.
* **`InterceptedRequest.extra`** — per-request scratch space for interceptors.
  State that must survive a chain restart (attempt counters, "already
  refreshed") lives here instead of in request headers, so it can never reach
  the origin, a log line, or a cache/dedup key.

### Deprecated

All of these keep working and will be removed in 2.0.0:

* `ClientCustomization` (and the `customization:` parameter of the
  `ApiClientConfig` factories) — pass the options to the `ApiClientConfig`
  constructor.
* `OfflineAutoReplay` — use `OfflineSyncManager`.
* `RetryPolicyInterface` / `CachePolicyInterface` — `RequestOptions.retryPolicy`
  and `cachePolicy` will be typed as `RetryPolicy` and `CachePolicy`.
* `RequestOptions.tag`, `ResponseType.stream` (same as `bytes`),
  `GraphQLException` (never thrown).
* `ApiResult.dataOrNull` / `errorOrNull` — use `data` / `error`.
* `CachedTokenStorage.updateAccessToken` / `updateRefreshToken` — use
  `setAccessToken` / `setRefreshToken`.

### Fixed

* A custom `authHeaderName` no longer leaks the token: the offline queue never
  persists that header and the bundled loggers redact it, without it having to
  be added to `redactHeaders`.
* A request sent with `includeToken: false` is replayed without the token
  (new `QueuedRequest.includeToken`, default `true`; older persisted records
  behave as before).
* Cache and dedup keys carry a SHA-256 digest of the credential instead of the
  token itself, so durable cache stores no longer write the bearer token to
  disk. `HiveCacheStore` files records under a digest of the key, lifting
  Hive's 255-character key limit. Existing persisted cache entries are not
  matched after upgrading; clear the box once to drop them.
* `GraphQLResponse.networkError` keeps the original error type
  (`TimeoutError`, `CancelError`, …) instead of always being a `NetworkError`.
* `PrettyLogger` redacts a response body before truncating it, so secrets in
  bodies longer than the preview are no longer printed.

### Changed

* Every request header starting with `x-fac-` is reserved and stripped before
  transport (previously a fixed list of names).
* The bundled interceptors no longer write `x-fac-*` request headers; loggers
  therefore no longer print them. The `x-fac-cache-hit` response header is
  unchanged.
* `OfflineMutations.mutate` now persists the request's query parameters and
  base-URL override, so a queued mutation replays against the same URL as the
  original send (it previously dropped both).
* `OfflineQueueReplayer` sends each record with its stored method as-is (an
  unknown method used to be sent as `POST`), and a throwing `onOutcome` on a
  re-enqueued request aborts the pass as documented instead of being counted
  as a dead letter.
* `GraphQLClient`'s hash-only persisted-query request lists `variables` before
  `operationName` in its JSON body (same content, different key order).
* `CurlLogger` with an empty `redactBodyKeys` prints a JSON string body as
  given instead of re-encoding it.
* `RetryInterceptor` never retries a response the cache produced locally
  (any response carrying `x-fac-cache-hit`); it used to skip only the
  synthetic `cacheOnly` 504.
* `DedupInterceptor` no longer leaks its in-flight entry (stalling later
  identical requests for `waitTimeout`) when an interceptor placed after it
  changes a header between a request and its retry.
* A request retried by an interceptor placed before `DedupInterceptor` is
  deduplicated again, and no longer releases another in-flight request's
  entry when it completes.
* Removed the unused `collection` dependency.

## 1.8.0

**Release Date**: 2026-11-05  
**Type**: Minor Release (additive field and parameters, replay and breaker behaviour fixes)  
**Breaking Changes**: None (backward compatible with 1.7.0)

### Added

* **`NetworkError.sent`** — `bool`, default `true`. `false` means the request
  was definitely not transmitted, so retrying cannot duplicate it.
  `CircuitBreakerInterceptor`'s fail-fast rejections set it to `false`. The
  default `DefaultHttpAdapter` cannot yet tell connect-phase failures apart, so
  its errors stay `true`; a custom adapter may throw `sent: false`.
* **`OfflineQueueReplayer(neverSentMaxAge:)`** (also on
  `OfflineMutations.buildReplayer`) — optional. A request that keeps failing
  with `sent: false` is dead-lettered (and its optimistic rollback runs) once it
  has been queued this long. Default `null` keeps it until a request gets
  through.
* **`CircuitBreakerInterceptor(now:)`** — optional clock (default: monotonic),
  so cooldowns can be tested without sleeping.

### Changed

* **Never-sent failures no longer dead-letter `atMostOnce` writes.** A replay
  that failed with `sent: false` re-enqueues the request in either mode without
  consuming an attempt. Previously an `atMostOnce` write rejected by an open
  circuit was dead-lettered and its `OfflineMutations` rollback ran; it now
  stays queued. The cost is that a write to a host whose circuit keeps reopening
  stays queued until a request gets through, unless `neverSentMaxAge` is set.
* **Retries keep the ambiguity.** If an earlier attempt may have reached the
  server and a later one is rejected before sending (for example, the breaker
  opens between attempts), `RetryInterceptor` reports the final error with
  `sent: true`.

### Fixed

* **`CircuitBreakerInterceptor` no longer counts its own re-wrapped rejection
  as an origin failure.** With the documented `[breaker, retry]` order, a
  fail-fast rejection that `RetryInterceptor` re-wrapped as `sent: true` was
  recorded as a failure, which could reopen a half-open circuit while its probe
  was still in flight. Its fabricated rejections are also now tracked weakly,
  so ones that are retried no longer pile up in memory while the circuit is open.
* **A half-open circuit can no longer get stuck.** With `[breaker, retry]`, a
  failed probe was retried, each retry was held back as "probe in flight", and
  the probe's outcome was never recorded — the host stayed rejected forever,
  even after it recovered. A probe whose outcome is not recorded within
  `cooldown` (for example, cancelled) is now replaced by a fresh one.
* **A failed half-open probe now reopens the circuit.** With `[breaker, retry]`
  the probe's own retries were rejected by the breaker, so a probe that failed
  left the circuit reported as `halfOpen` and `onStateChange` never emitted
  `open`. The probe now carries an internal token: its retries reach the
  origin, and its final failure reopens the circuit for another `cooldown`.
  The token is random, so a caller-supplied header cannot guess past the
  hold-back.
* **Only the probe's outcome moves an open or half-open circuit.** A request
  admitted while the circuit was closed that answered late could close an open
  circuit (a late 200) or reopen a half-open one (a late failure) without any
  probe. Late outcomes from those requests are now ignored, as in resilience4j
  and Polly. A probe that was replaced after its lease ran out still counts if
  it finishes, so a slow but healthy origin can close the circuit.
* **Cache-served responses no longer move the breaker.** A response the cache
  served locally (a hit, or the synthetic 504 of a `cacheOnly` miss) could
  close an open circuit or reopen it without contacting the origin; it is now
  ignored.
* **Cooldowns use a monotonic clock by default**, so a system clock change no
  longer stretches or skips one.
* **Strict internal retry-attempt parsing.** A malformed `x-fac-retry-attempt`
  value (for example `1s1` or `-3`) could inflate or extend the retry count; it
  now reads as a first, unsent attempt.
* **A re-wrapped retry error keeps its transport cause one hop away.** When
  `RetryInterceptor` marks a final never-sent error as `sent: true`,
  `error.cause` is now the original cause (for example a socket exception)
  rather than the inner `NetworkError`.

## 1.7.0

**Release Date**: 2026-08-18  
**Type**: Minor Release (additive)  
**Breaking Changes**: None (fully backward compatible with 1.6.0)

Adds a per-request opt-out from at-least-once replay, selective cache
invalidation, and documents the fallback-only cache configuration.

### Added

* **Per-request replay safety** — `QueuedRequest.replaySafety`
  (`ReplaySafety.atLeastOnce` / `atMostOnce`, default `atLeastOnce`). Peekable
  replay keeps a request persisted until its send settles, so an interruption
  resends it — correct for idempotent endpoints, wrong for a plain create POST,
  which would produce a duplicate record. Previously the only escape was
  putting the whole queue back on the lossy drain path, so one non-idempotent
  endpoint degraded every other request's guarantee. An `atMostOnce` request is
  now removed *before* its send, and a transient failure dead-letters it rather
  than retrying an ambiguous write. `OfflineQueueInterceptor` gains a
  `replaySafetyOf` callback to set the mode per auto-queued request, mirroring
  `priorityOf`, and `OfflineMutations.mutate` takes a matching `replaySafety`
  argument so an optimistic create can opt out too.
* **Selective cache invalidation** — `CacheInterceptor.evictWhere(test)` and
  `evictEndpoint(endpoint)`. When a write changes what a list endpoint returns,
  one entry can be dropped without clearing the whole store. Cache keys are
  `requestIdentityKey` values (`METHOD url` plus sorted headers, including
  `Authorization`), so they cannot be reconstructed by hand and `delete(key)`
  was unusable from application code; these match on key text instead.
  `evictEndpoint` matches only the `METHOD url` line, so a header value cannot
  trigger an eviction.
* **`EnumerableCacheStore`** — an optional capability interface adding
  `keys()`, implemented by `MemoryCacheStore` and `HiveCacheStore`. It is a
  separate interface rather than a method on `CacheStore` because Dart's
  `implements` requires every member even when a default body is supplied —
  adding `keys()` to `CacheStore` would break every existing
  `implements CacheStore`. Stores without it make selective eviction a no-op.
  Same shape as `PeekableOfflineQueueStore` on the queue side.

### Fixed

* **Replaying through the same client no longer duplicates the queue.**
  `OfflineQueueReplayer` re-issues each request through the supplied
  `ApiClient` — which is normally the same client the `OfflineQueueInterceptor`
  is attached to, since the replay needs that client's auth and base URL. A
  replay that failed while the device was still offline was caught by that
  interceptor and queued *again*, on top of the replayer's own re-enqueue: the
  queue doubled on every pass (1 → 2 → 4 → …) while offline, and because each
  duplicate carried a reset `attempts` count, `maxAttempts` could never
  dead-letter them — every copy was then delivered as a separate write on
  reconnect. The replayer now marks its sends with an internal
  `x-fac-offline-replay` header and the interceptor declines to re-queue them,
  so the queue stays at one record per pending write and attempt counts
  accumulate as intended. The header is stripped before the request reaches the
  origin, like every other `x-fac-*` coordination header.

* **A zero cache TTL is now reliably stale.** `CacheEntry.isFresh` was
  `elapsed <= ttl`, so an entry with `ttl: Duration.zero` read as *fresh*
  whenever `DateTime.now()` returned the same instant the entry was written
  (`0 <= 0`). `CachePolicy.staleWhileRevalidate(Duration.zero)` — the
  fallback-only configuration documented below — therefore served the cache on
  the request path intermittently, depending on clock resolution and machine
  load, instead of never. A zero or negative TTL is now never fresh; non-zero
  TTLs keep the inclusive bound they always had.

### Documentation

* **`BACKGROUND_SYNC.md`** — a full guide to running the offline queue when
  the app is not foregrounded: what the built-in pipeline already covers
  (deferred delivery, `replayOnStart`, `syncNow` on resume), the
  `workmanager` / BGTaskScheduler integration for true sync-while-closed, and
  the Hive isolate hazard — background task isolates must delegate to a live
  app via `IsolateNameServer` rather than open the queue box from a second
  isolate. Includes periodic background-pull recipes into the persistent
  cache. No runtime permissions are required on either platform.
* `CachePolicy.staleWhileRevalidate` now documents `Duration.zero`: freshness
  is `now - savedAt <= ttl`, so a zero TTL means the cache is never served on
  the request path and only answers through the `onError` fallback. That is a
  deliberate fallback-only configuration — always fetch live, degrade to the
  last-known-good body offline — which previously took reading the source to
  establish.

## 1.6.0

**Release Date**: 2026-08-06  
**Type**: Minor Release (additive)  
**Breaking Changes**: None (fully backward compatible with 1.5.0)

This release adds optimistic offline mutations and full control over replay
ordering: local data can be updated optimistically, the resulting API call is
queued while offline, and the queue replays with customizable priority and
ordering.

### Added

* **Optimistic offline mutations** — `OfflineMutations`. Call `mutate()` instead
  of `client.post/put/patch/delete` with `apply` / `rollback` callbacks: `apply`
  updates your local store immediately, the request is sent, and if the device
  is offline it is queued for replay while the optimistic state is kept. If the
  server is reached and rejects the write (non-transient), `rollback` runs at
  once; if a queued write is later dead-lettered during replay, `rollback` runs
  then. The package stays model-agnostic — it calls your closures, so it works
  with Hive, Isar, Drift, Bloc, Riverpod, or a plain map.
* **Replay priority** — `QueuedRequest.priority` (default `0`, higher replays
  first; ties break on `createdAt` then `id`). Both queue stores replay in this
  order. `OfflineQueueInterceptor` gains a `priorityOf` callback to set a
  priority per auto-queued request.
* **Custom replay ordering** — `OfflineQueueReplayer.compare`, an optional
  `Comparator<QueuedRequest>` that overrides replay order entirely (order by
  endpoint, method, custom metadata, anything). Falls back to priority + oldest
  when null.
* **Replay outcome hook** — `OfflineQueueReplayer.onOutcome` +
  `ReplayOutcome { succeeded, reEnqueued, deadLettered }`, awaited per request
  (this is how `OfflineMutations` commits/rolls back).
* **Auto-replay on reconnect** — `OfflineAutoReplay`. Feed it a `Stream<bool>`
  (true = online) from any connectivity source (`connectivity_plus`, a ping,
  a test controller — no dependency bundled) and it replays on reconnect,
  coalescing overlapping triggers so the queue is never drained concurrently.
  `trigger()` is public for a manual "retry now". (For scheduled retries and
  replay-on-start, see `OfflineSyncManager` from 1.5.0 — both are exported.)

### Notes

* `rollback` closures are held in memory keyed by request id. A write queued in
  one app run, then dead-lettered after a restart, has no rollback to call — the
  queued request is dropped but local state is not reverted. Use an `apply` that
  writes a "pending" marker your startup reconciles if you need restart-durable
  rollback (Dart cannot serialize closures).

## 1.5.0

**Release Date**: 2026-08-01  
**Type**: Minor Release (additive)  
**Breaking Changes**: None (fully backward compatible with 1.4.0)

This release fills in the remaining blanks around offline and resilience:
persistent caching, hands-free offline sync, a circuit breaker, and
functional `ApiResult` helpers. Everything is new API surface — nothing
existing changed.

### Added

* **`HiveCacheStore`** — a persistent, Hive-backed `CacheStore` (mirroring
  `HiveOfflineQueueStore` on the write side). Cached responses now survive
  app restarts, so `CachePolicy.cacheFirst`/`cacheOnly` deliver real offline
  reads. Optional `maxEntries` cap evicts oldest-`savedAt` first; corrupt
  records read as misses and are deleted rather than thrown.
* **`OfflineSyncManager`** — closes the loop on the offline pipeline. Feed
  it any `Stream<bool>` connectivity signal (e.g. mapped from
  `connectivity_plus`) and it replays the offline queue automatically when
  the device comes online, re-schedules a pass (after `retryDelay`) while
  transient failures remain, cancels the schedule when connectivity drops,
  and reports every pass through `onReport`. `replayOnStart` drains writes
  queued in a previous session at app launch; `syncNow()` runs a pass on
  demand.
* **`CircuitBreakerInterceptor`** — fails fast when an origin looks down
  instead of letting every request wait out its timeout. Per-host circuits:
  `closed` → `open` after `failureThreshold` consecutive transport failures
  (network/timeout errors and HTTP 5xx) → one `halfOpen` probe after
  `cooldown` → closed on success. Rejections surface as `NetworkError` (no
  new exception type, so exhaustive `ApiException` switches keep compiling);
  4xx responses and cancellations never trip the circuit. `onStateChange`
  exposes transitions; `stateFor(host)` reads current state.
* **`ApiResult` functional helpers** — `flatMap` (chain result-producing
  steps), `mapError` (translate errors at a boundary), `getOrElse`
  (fallback value), and chainable `onSuccess`/`onFailure` taps.

## 1.4.0

**Release Date**: 2026-07-30  
**Type**: Minor Release (additive)  
**Breaking Changes**: None (fully backward compatible with 1.3.x)

This release makes the offline story smooth end-to-end — queued writes now
replay against exactly the URL they originally targeted, the built-in stores
survive a crash mid-replay, and both ends of the pipeline gained observability
hooks — and ships a full-codebase reliability sweep (caching, retries, dedup,
auth storage, transport, and the spec generators). Every change is additive;
existing code and previously persisted queue records keep working unchanged.

### Added

* **`PeekableOfflineQueueStore`** — an optional capability interface for
  offline stores (`peekAll()` reads pending requests without removing them).
  Both built-in stores (`InMemoryOfflineQueueStore`, `HiveOfflineQueueStore`)
  implement it. When the store is peekable, `OfflineQueueReplayer` keeps every
  request persisted until it is individually settled, so a crash mid-replay no
  longer loses the not-yet-sent tail (delivery is at-least-once). Custom
  stores that only implement `OfflineQueueStore` keep the legacy drain-based
  path unchanged.
* **`QueuedRequest.queryParameters` / `QueuedRequest.baseUrlOverride`** —
  queued writes now persist the query string and base-URL override they were
  issued with, and the replayer restores them, so a replayed
  `POST /items?draft=true` no longer silently becomes `POST /items`. Records
  persisted by older versions parse fine (the new fields are optional).
* **`OfflineQueueInterceptor.onQueued`** — optional callback fired with the
  stored record after a request is queued. Use it for "saved offline, will
  sync" UI or to schedule a replay pass.
* **`OfflineQueueReplayer.onDeadLetter`** — optional callback fired with the
  request (and final error) whenever a queued write is dropped, either because
  the server rejected it or it exhausted `maxAttempts`.
* **QUERY replay** — `OfflineQueueReplayer` now replays queued `QUERY`
  requests through `ApiClient.query` instead of falling back to POST.

### Fixed

* **Replay no longer double-sends on overlapping calls.** Concurrent
  `OfflineQueueReplayer.replay()` invocations (e.g. from a chatty connectivity
  listener) now share a single in-flight pass and return the same report.
* **A queueing failure no longer masks the network error.** If the store
  throws while persisting (unserialisable body, disk full), the caller still
  receives the original `NetworkError`/`TimeoutError` instead of an
  `UnknownError` from the store.
* **Multipart requests are no longer queued.** File/stream payloads cannot be
  persisted and replayed faithfully; previously they could poison a persistent
  store's JSON encoding at enqueue time.

### Added (reliability sweep)

* **`CachedTokenStorage.onWriteError`** — background delegate writes are now
  chained in order and their failures reported through this optional callback
  instead of surfacing as unhandled zone errors; `clear()` flushes pending
  writes first so an in-flight token write can no longer land *after* logout
  and resurrect the credential.
* **`ResponseHandler(charset: …)` / `PrettyLogger(charset: …)`** — both now
  honour a configurable charset (still UTF-8 by default), and `ApiClient`
  passes its configured `charset` into the default handler, so error messages
  from non-UTF-8 APIs decode correctly.

### Fixed (core client)

* **Cache TTL no longer slides on every hit.** Serving an entry from the cache
  re-wrote it with a fresh `savedAt`, so a steadily re-read entry never
  expired and the origin was never re-contacted. Freshness is now measured
  from when the body was actually fetched.
* **A 304 whose cache entry was evicted mid-flight re-fetches** the full body
  (dropping the stale `If-None-Match`) instead of surfacing an empty
  `HttpError 304` to the caller.
* **`cacheOnly` misses fail fast** — the synthetic 504 is no longer routed
  through retry backoff.
* **Streamed responses discarded by a chain restart are drained**, releasing
  the adapter's owned HTTP client (previously leaked once per retry/refresh
  on the streaming path).
* **The request timeout now covers the response body read** in the buffered
  path — a server that sends headers then stalls the body surfaces a
  `TimeoutError` instead of hanging forever.
* **Dedup cancellation isolation.** A cancelled leader no longer fails
  coalesced followers (they fall back to their own request), and a follower
  whose own token fires stops waiting immediately instead of blocking on the
  leader.
* **Interceptor cleanup on retry-depth exhaustion.** The depth-limit error now
  runs interceptors' `onError` (without allowing restarts), so dedup releases
  its in-flight entry instead of stalling every future identical request for
  the full `waitTimeout`.
* **`ETag` and `Retry-After` response headers are read case-insensitively.**
* Documented that the request identity key deliberately includes
  `Authorization` (credential isolation for cache/dedup).

### Fixed (spec tooling & GraphQL)

* **Generated YAML is now always parseable and type-faithful**: backslashes,
  newlines, tabs, and control characters are properly escaped; numeric-looking
  and YAML-keyword strings (including map keys like `'200'`) are quoted.
* **OpenAPI documents are valid for response-less endpoints** — a default
  `204 No Content` entry is emitted instead of an empty (invalid) `responses`
  object, matching `SpecMockAdapter`'s behavior.
* **`ApiSpec.servers` is additive again**: `baseUrl` is always emitted first,
  as documented, instead of being replaced.
* **`SpecMockAdapter`**: `statusOverrides` no longer throws for endpoints with
  no declared responses; GraphQL `statusOverrides` apply even when the
  operation declares no `errors`; bodyless requests are validated against the
  declared schema; literal path segments now beat `{param}` placeholders when
  routes are ambiguous.
* **`TestGenerator`**: generated files compile for GET/DELETE endpoints with
  request schemas; the 422 validation test is only emitted when the schema
  actually has required members; `QUERY` endpoints generate real tests via
  `client.query`; all interpolated strings (titles, paths, base URLs) are
  escaped.
* **`BackendGuideGenerator`** renders FastAPI routes with `{param}` templates
  instead of Express-style `:param`.
* **`GraphQLClient`** surfaces the underlying transport error via
  `networkError` when the response has no GraphQL envelope (e.g. an HTML
  captive-portal page), instead of returning an empty response.
* **`Schema.enumValues` are enforced for integer/number/boolean** fields, not
  just strings.
* Doc corrections: real `--only` generator names, current dependency version
  in API_SERVICES_GUIDE, de-versioned README comparison table.

## 1.3.1

**Release Date**: 2026-07-18  
**Type**: Patch Release (bug fixes)  
**Breaking Changes**: None

Fixes divergence between the generated OpenAPI JSON and YAML documents, and
makes the generated test file `dart format`-clean out of the box.

### Fixed

* **OpenAPI YAML no longer drops empty collections.** The YAML serializer
  silently omitted any key whose value was an empty list or map, so the YAML
  document diverged from the JSON one: example payloads lost empty arrays
  (`{"users": [], "total": 0}` rendered as just `total: 0`), and — more
  seriously — `security: []` (OpenAPI's marker for a public endpoint) vanished
  from the YAML, changing the described contract. Empty collections and nulls
  now render inline so both formats stay faithful.
* **OpenAPI JSON no longer emits `"summary": null` / `"description": null`.**
  These fields are now omitted when absent, matching the OpenAPI schema (they
  must be strings, not null).
* **Generated YAML uses canonical block-sequence indentation.** List items no
  longer hang their mapping on an over-indented following line; the first key
  now sits on the `-` line with aligned continuations.
* **Generated test file is `dart format`-clean.** The `TestGenerator` no longer
  leaves stray blank lines before closing braces, and `dart run
  flutter_api_client:gen --tests` now runs the SDK formatter over the emitted
  `test/api_spec_test.dart` so long inline body literals are wrapped correctly.

## 1.3.0

**Release Date**: 2026-07-17  
**Type**: Minor Release (additive)  
**Breaking Changes**: None (fully backward compatible with 1.2.0)

This release opens up the client's customization surface. Everything that was
previously hard-coded is now configurable, and every new option is optional with
a default that reproduces the pre-1.3.0 behaviour exactly — existing code is
unaffected.

### Added

* **Configurable default headers & locale** on `ApiClientConfig`: `defaultAccept`
  (`application/json`), `defaultAcceptLanguage` (`en`), `defaultContentType`
  (`application/json`), and `defaultHeaders` (replaces the whole built-in
  default-header block when set). Per-request `headers`/`extraHeaders` still
  override these case-insensitively.
* **Pluggable serialization**: `RequestBodySerializer` (default
  `JsonRequestBodySerializer`), `ResponseJsonCodec` (default
  `DefaultResponseJsonCodec`), and `Charset` (default `Utf8Charset`), wired
  through `ApiClientConfig.bodySerializer` / `responseJsonCodec` / `charset`.
  Send/parse form-urlencoded, non-UTF-8, or custom JSON without swapping the
  transport.
* **Configurable query-string encoding** via `QueryEncoder` (list format
  `repeated`/`brackets`/`comma`, nested style `brackets`/`dotted`, and
  null-inclusion), exposed as `ApiClientConfig.queryEncoder`. `buildUri` /
  `buildQueryString` gain an optional `encoder` argument; their existing
  signatures are unchanged.
* **Custom retry backoff**: `RetryPolicy.backoff` — a `Duration Function(int
  attempt)` that replaces the built-in exponential formula. The result is still
  capped at `maxDelay`, jittered when `useJitter` is on, and yields to a server
  `Retry-After`.
* **Configurable auth header name**: `AuthInterceptor.headerName` /
  `ApiClientConfig.authHeaderName` (default `Authorization`).
* **Configurable success boundary**: `ApiClientConfig.isSuccessStatus`
  (default `200 <= code < 300`) decides which responses become `Success`.
* **`ClientCustomization`** bundle so the `withToken` / `withStorage` / `test`
  factories expose all of the above through a single `customization` parameter.

### Notes

* If you rename the auth header via `authHeaderName`, the bundled `PrettyLogger`
  / `CurlLogger` will not redact it by default (they key on `authorization`).
  Add your header name to their `redactHeaders` set to keep the token out of
  logs.
* The `comma` query list format emits a literal comma separator
  (`ids=1,2,3`), encoding each element individually.

## 1.2.0

**Release Date**: 2026-07-07  
**Type**: Minor Release (additive)  
**Breaking Changes**: None (fully backward compatible with 1.1.0)

### Added
* **HTTP `QUERY` method**: new `ApiClient.query<T>(endpoint, data, …)` convenience
  method for the safe, idempotent, cacheable QUERY method, which carries a request
  body so complex queries live in the body instead of the URL. Standardized in
  RFC 10008: <https://www.rfc-editor.org/rfc/rfc10008.html>.

### Changed
* **Wider install compatibility**: the codegen builders no longer `auto_apply` to
  every dependent (`auto_apply: none`). Apps that only use the runtime HTTP client
  no longer trigger the analyzer-backed build step. If you use the generator,
  opt the builders in via your project's `build.yaml` — see the README quick-start.

## 1.1.0

**Release Date**: 2026-06-23  
**Type**: Minor Release (streaming, offline-queue replay, resilience + auth hardening, audit fixes)  
**Breaking Changes**: None (additive; `RequestOptions.retryPolicy`/`cachePolicy` are now statically typed)

This release adds a true streaming download path and an offline-queue replay
engine, hardens retries / caching / dedup / GraphQL APQ and the concurrent-401
auth refresh flow, and fixes a set of codegen and documentation issues found in
a full audit. Fully backward compatible with 1.0.3.

### Security
* **`AuthInterceptor`**: the token-change fingerprint used by the concurrent-401
  staleness guard now uses SHA-256 instead of `String.hashCode`, removing the
  collision risk that could mask a real token rotation (and fire a redundant
  refresh) and making the "non-reversible" guarantee actually hold. The
  fingerprint remains internal and is stripped before the wire. The `refresh`
  contract is now documented explicitly: it must persist the new token before
  completing; wrap slow backends in `CachedTokenStorage`.

### Added
* **Offline queue replay engine**: `OfflineQueueReplayer` drains the queue in
  `createdAt` order and re-issues each request through the client (re-attaching
  a fresh auth token). Transient failures are re-enqueued with an attempt
  count; requests are dead-lettered after `maxAttempts` to prevent poison-message
  loops. `QueuedRequest` now carries an `attempts` field (defaults to 0 for
  existing persisted records).
* **Real streaming responses**: `ApiClient.stream()` returns an
  `HttpStreamResponse` whose body is delivered as a live byte stream instead of
  being buffered. `DefaultHttpAdapter` implements the new optional
  `StreamingHttpAdapter` capability; adapters that don't support it fall back to
  buffering transparently.
* **`MemoryCacheStore` byte bound**: optional `maxBytes` cap so the cache evicts
  by total body size, not just entry count.

### Fixed
* **Response body copied three times**: the receive path now uses a
  `BytesBuilder`, coalescing the body in a single pass instead of
  `expand().toList()` + `Uint8List.fromList`.
* **`Retry-After` could wedge a request**: the header is now clamped to
  `maxDelay`, negative values are rejected, and the HTTP-date form is parsed.
* **Correlated retry jitter**: retries now use a shared RNG and full jitter
  (uniform in `[0, capped]`) so concurrent clients decorrelate under load.
* **Dedup deadlock on retry**: a retried deduped request no longer awaits its
  own in-flight completer; followers also time out (`waitTimeout`) instead of
  hanging if a leader never completes.
* **GraphQL APQ hash**: the default `hashQuery` now produces a real SHA-256 hex
  digest, so the persisted-query fast path can match a server-registered
  document (the old placeholder guaranteed a miss + full-document fallback). The
  fallback request after a `PersistedQueryNotFound` miss now carries the full
  document **and** the `sha256Hash` together, so the server can register the
  query and later calls hit the fast path (previously the hash was dropped on
  fallback, so APQ could never engage).
* **Auth token could leak past an explicit `includeToken: false`**: when a
  request supplied both a method-level `includeToken: false` and a non-null
  `RequestOptions`, the options default (`true`) silently won and the
  `Authorization` header was attached anyway. Token attachment is now fail-safe:
  it requires *both* sources to permit it.
* **Duplicate `Content-Type` headers**: a caller header override spelled with
  different casing (e.g. `content-type`) no longer emits a second, conflicting
  `Content-Type`; header merging is now case-insensitive (latest value wins).
* **`stream()` leaked the transport client on error responses**: a non-2xx
  streaming response now drains the unbuffered body so the streaming adapter's
  owned `http.Client` is closed exactly once instead of leaking.
* **`TestGenerator`**: generated test source now escapes `'`, `$`, `\`, and
  newlines in example bodies (previously emitted non-compiling Dart), and skips
  endpoints whose HTTP method the client has no verb for (e.g. `HEAD`) instead
  of emitting an uncompilable `client.head(...)` call.
* **`CurlLogger`**: uses the portable `'\''` POSIX idiom to embed single quotes,
  so emitted cURL commands stay paste-able when a header or body contains a quote.
* **`bin/gen.dart`**: relative-import computation normalises path separators, so
  `dart run flutter_api_client:gen` works on Windows.
* **`Schema.validate`**: an unknown schema `type` now fails validation instead
  of silently passing.
* **`InMemoryOfflineQueueStore.drain`**: returns requests in `createdAt` order,
  matching the `OfflineQueueStore` contract and `HiveOfflineQueueStore`.
* **`CachedTokenStorage.clear`**: awaits the delegate before dropping the cache,
  so a failed delegate clear no longer resurrects a "cleared" token on next read.

### Changed
* **`RequestOptions.retryPolicy` / `cachePolicy`** are now typed
  `RetryPolicyInterface?` / `CachePolicyInterface?` (declared in `core`) instead
  of `Object?`, giving compile-time safety. Existing code passing `RetryPolicy`
  / `CachePolicy` instances is unaffected.
* **`CachePolicy.staleWhileRevalidate`** docs now describe the actual behaviour
  (serve-fresh, revalidate-on-stale); removed a dead internal revalidate header.

### Deprecated
* `ApiClientInterface` — single-implementation interface with no injection
  point. Depend on `ApiClient` directly (Dart can fake concrete classes).
  Scheduled for removal in 2.0.0.

### Dependencies
* Promoted `crypto` to a direct dependency (used for APQ hashing).

---

## 1.0.3

**Release Date**: 2026-05-31  
**Type**: Patch Release (Security hardening + Dependency refresh)  
**Breaking Changes**: None

This release hardens request handling and logging, refreshes direct dependencies to current compatible versions, and aligns the package documentation with the shipped runtime behavior. Fully backward compatible with 1.0.2.

### Fixed
* **Internal Header Leakage**: Client-only `x-fac-*` control headers are now stripped before requests reach the transport layer
* **Retry Safety**: Response-based retries now respect `safeMethods`, preventing automatic retries of mutating methods unless explicitly configured
* **Offline Queue Credentials**: `OfflineQueueInterceptor` no longer persists `Authorization` headers, preventing stale-token replay from on-disk queues
* **Logger Redaction**: cURL and pretty loggers now redact sensitive JSON body keys and sensitive response headers more consistently
* **Builder Compatibility**: Updated generated-spec builder logic for current `source_gen` / analyzer APIs

### Documentation
* **README.md**: Added explicit permission guidance, corrected retry/cache/offline-queue semantics, refreshed logger examples, and updated test commands
* **TESTING.md**: Switched package test instructions to `flutter test` and aligned filters/examples with the current workflow
* **ARCHITECTURE.md**: Updated retry and cache behavior descriptions to match the runtime implementation
* **Library Dartdoc**: Refreshed release notes in `lib/flutter_api_client.dart`

### Quality Improvements
* **Dependency Freshness**: Bumped direct runtime/tooling constraints to current compatible versions and removed the unused direct `meta` dependency
* **Regression Coverage**: Added tests for internal header stripping, non-safe retry behavior, offline queue auth stripping, and logger redaction of sensitive payloads
* **Verification**: `dart analyze`, `flutter test`, `flutter test` in `example/`, `dart pub outdated --json --up-to-date --no-dev-dependencies --no-dependency-overrides`, and `dart pub downgrade --no-example && dart analyze`

### Upgrade Guide
```yaml
dependencies:
  flutter_api_client: ^1.0.3
```

No code changes required for existing callers.

## 1.0.2

**Release Date**: 2026-05-31  
**Type**: Patch Release (Core correctness + Documentation)  
**Breaking Changes**: None

This release tightens HTTP response parsing, improves maintainability in the core request path, and aligns the package documentation with the shipped API surface. Fully backward compatible with 1.0.1.

### Fixed
* **HTTP Parse Classification**: Successful `ResponseType.json` responses that contain malformed JSON now return `Failure(ParseError)` instead of degrading into nullable/unknown behavior
* **Text/HTML Payload Handling**: Successful JSON-mode responses with obvious text or HTML payloads now return `Failure(ParseError)`
* **No-Content Success Semantics**: Empty successful JSON responses are handled explicitly and continue to decode to `null`

### Internal Improvements
* **ApiClient Decomposition**: Split request option resolution, header construction, payload building, and response decoding into smaller private helpers
* **Error Mapping**: Kept non-2xx malformed payloads classified as `HttpError` so HTTP status remains the primary failure signal

### Documentation
* **README.md**: Removed stale `CustomApiResponse` / `client.request()` documentation and aligned all HTTP result examples with `ApiResult<T>`
* **ARCHITECTURE.md**: Updated the architecture narrative to reflect the shipped result type and parse behavior
* **Library Dartdoc**: Refreshed release notes in `lib/flutter_api_client.dart`

### Quality Improvements
* **Regression Coverage**: Added tests for malformed successful JSON, successful HTML/text payloads in JSON mode, explicit empty-body success handling, and malformed non-2xx payload preservation
* **Verification**: `flutter test` passes with 138 tests

### Upgrade Guide
```yaml
dependencies:
  flutter_api_client: ^1.0.2
```

No code changes required for existing callers.

## 1.0.1

**Release Date**: 2026-05-12  
**Type**: Patch Release (Bug fixes + Documentation)  
**Breaking Changes**: None

This release focuses on improving documentation, fixing generated code issues, and ensuring the package follows all industry standards. Fully backward compatible with 1.0.0.

### Fixed
* **Test Generation**: Fixed undefined `spec` reference in generated test files (`test_generator.dart`)
  - Generated tests now correctly import and reference the actual spec variable
  - `spec` placeholder replaced with actual spec variable name (e.g., `mySpec`)
  - All generated tests pass without manual modifications
* **Import Cleanup**: Fixed unused import warnings in generated test scaffolds
* **Example Tests**: Improved example test structure with proper package imports
* **Code Formatting**: Formatted 64 Dart files across the entire codebase for consistency

### Documentation
* **README.md**: Major enhancement with 1000+ lines of comprehensive documentation
  - Added "Features at a Glance" section documenting 55+ features across 6 categories
  - Enhanced feature comparison table (dio vs http vs flutter_api_client)
  - Added "Key Advantages" section highlighting unique benefits
  - Updated all version references from 2.0.0 to 1.0.1
  - Improved quick start guide with clearer examples
  - Better table of contents organization
* **CONTRIBUTING.md** (NEW): Complete contribution guidelines
  - Code style conventions following Effective Dart
  - Commit message format using Conventional Commits
  - Pull request process and templates
  - Testing requirements and examples
  - Project structure overview
  - 256 lines of guidance for contributors
* **ARCHITECTURE.md** (NEW): Internal architecture documentation
  - High-level system architecture diagrams
  - Component interaction flows and data flow
  - Detailed interceptor chain explanation
  - Design decisions and rationale for key features
  - Performance considerations and optimizations
  - Token storage architecture
  - Future roadmap and planned enhancements
  - 467 lines of technical documentation
* **example/README.md**: Completely rewritten
  - Tab-by-tab feature demonstrations
  - Real API usage examples (DummyJSON, JSONPlaceholder, Dog CEO, Open Trivia)
  - Running instructions for all platforms (iOS, Android, Web, Desktop)
  - Code structure overview
  - Key takeaways and learning objectives
  - 140 lines of practical guidance
* **docs/RELEASE_NOTES_1.0.1.md** (NEW): Comprehensive release documentation
  - Detailed bug fixes and improvements
  - Feature highlights and statistics
  - Migration guide (no migration needed)
  - Industry standards compliance checklist
  - Future roadmap for 1.1.0
* **docs/PACKAGE_REVIEW_SUMMARY.md** (NEW): Complete quality assessment
  - Production readiness checklist
  - Code quality metrics (134 tests, 0 errors)
  - Security review
  - Performance review
  - Compatibility matrix
* **API_SERVICES_GUIDE.md**: Updated all version references to 1.0.1
* **TESTING.md**: Enhanced with additional test patterns
* **lib/flutter_api_client.dart**: Expanded library-level documentation
  - Comprehensive feature overview in dartdoc
  - Quick start code example
  - Version 1.0.1 release notes

### Quality Improvements
* **Test Suite**: All 134 tests passing (100% pass rate)
  - Zero test failures
  - Improved test coverage for edge cases
  - Fixed flaky tests in example project
* **Code Analysis**: 
  - Zero errors
  - 2 acceptable warnings (generated files)
  - 65 info messages (style suggestions, SDK deprecations)
  - All critical issues resolved
* **Industry Standards Compliance**:
  - ✅ Semantic Versioning (SemVer 2.0.0)
  - ✅ Conventional Commits documentation
  - ✅ Keep a Changelog format
  - ✅ Effective Dart style guide
  - ✅ MIT License
  - ✅ Comprehensive examples
  - ✅ API documentation (dartdoc)
  - ✅ Architecture documentation
  - ✅ Contributing guidelines

### Statistics
* **Documentation**: 10 comprehensive markdown files (5 new, 5 updated)
* **Tests**: 134 passing (previously 107, more edge cases discovered and tested)
* **Code Quality**: 64 files formatted, 0 errors, >90% coverage maintained
* **Package Size**: No significant change from 1.0.0

### Notes
* This release maintains 100% backward compatibility with 1.0.0
* No dependency updates required
* All features from 1.0.0 work identically
* Recommended for all users to upgrade for better documentation and fixed test generation

### Upgrade Guide
```yaml
dependencies:
  flutter_api_client: ^1.0.1
```

Then run:
```bash
flutter pub upgrade flutter_api_client
```

No code changes required. Regenerate tests if using spec system:
```bash
dart run flutter_api_client:gen --only tests
```

## 1.0.0

Major redesign. Bumps the package above feature parity with `dio` while
keeping the surface focused. **Breaking changes** — see the migration
section in the README.

### Added (GraphQL)
* **`GraphQLClient`** wrapper around `ApiClient` with `query`, `mutation`,
  typed `GraphQLResponse<T>`, optional decoder for the `data` field,
  GraphQL error parsing, and automatic-persisted-queries (APQ) support.
* **`GraphQLException` + `GraphQLError`** types for typed error handling.
* **`ApiSpec.graphql(...)`** section + `GraphQLOperation` /
  `GraphQLErrorExample`. Declare queries, mutations, and subscriptions
  alongside REST endpoints.
* **`SpecMockAdapter`** now routes `POST /graphql` (or your chosen
  endpoint) to declared operations, validates variables against their
  `Schema`, and supports `statusOverrides: {'GQL OperationName': code}`.
* **`MarkdownDocGenerator`** renders a GraphQL section per operation.
* **`BackendGuideGenerator`** renders a GraphQL section: operation table,
  derived SDL (`Query` / `Mutation` / `Subscription`), variable tables,
  example `data`, resolver skeletons, and optional framework snippets
  (Express + Apollo, FastAPI + Strawberry, Go + gqlgen). The acceptance
  checklist now covers GraphQL operations too.

### Added
* **Pluggable `HttpAdapter`** — swap `package:http` for `cupertino_http`,
  `cronet_http`, or a `MockAdapter` for tests.
* **`MockAdapter`** — route-based mock transport with request capture.
* **Spec-driven endpoints** — author one `ApiSpec` and get:
  * a fully working `SpecMockAdapter` for tests (schema-validates request bodies),
  * an OpenAPI 3.1 document (`OpenApiGenerator.toJsonString()` / `toYaml()`),
  * a Markdown API reference (`MarkdownDocGenerator`),
  * a backend-implementation guide (`BackendGuideGenerator`) with route table,
    validation rules, status-code matrix, handler skeletons, and optional
    Express/FastAPI/Gin code snippets.
* **Real multi-request `CancelToken`** — one token cancels many requests
  without disturbing unrelated traffic.
* **`RetryInterceptor` + `RetryPolicy`** — exponential backoff, jitter,
  per-request override, and `Retry-After` header support.
* **Concurrent-safe `AuthInterceptor`** — 401 triggers exactly one refresh
  call; every concurrent request waits and is replayed.
* **`CacheInterceptor`** — `networkFirst`, `cacheFirst`, `staleWhileRevalidate`,
  `cacheOnly` modes with TTL and ETag/`If-None-Match` revalidation. Pluggable
  `CacheStore` with a built-in `MemoryCacheStore`.
* **`DedupInterceptor`** — coalesces in-flight identical GETs.
* **Logging interceptors** — `CurlLogger` (ready-to-paste cURL) and
  `PrettyLogger` (ANSI, header redaction).
* **`OfflineQueueInterceptor`** — persists failed mutations via a pluggable
  `OfflineQueueStore` for later replay.
* **Sealed `ApiResult<T>`** with `Success` / `Failure` and exhaustive `when`.
* **Generic `CustomApiResponse<T>`** with a `decoder` parameter on every verb.
* **Typed exceptions**: `NetworkError`, `TimeoutError`, `CancelError`,
  `HttpError`, `ParseError`, `UnknownError`.
* **`RequestOptions` upgraded** with `queryParameters`, `responseType`,
  `cancelToken`, `onSendProgress`, `onReceiveProgress`, and per-request
  retry/cache overrides.
* **Upload/download progress callbacks** via streamed requests/responses.
* **`FormData.fromMap`** helper for multipart uploads.
* **`buildQueryString` / `buildUri`** helpers with list & nested-map support.

### Fixed
* Cancelling a request no longer closes the shared global HTTP client and
  break unrelated in-flight requests. Each request now uses its own
  `http.Client`.
* Treats any `2xx` (not only 200/201/204) as success.

### Changed
* `ApiClient` verbs are now generic (`get<T>`, `post<T>`, …) with optional
  `decoder` and `T Function(Object json)?`.
* Interceptors are configured as a single ordered list
  (`ApiClientConfig(interceptors: [...])`). The legacy
  `requestInterceptor` / `responseInterceptor` fields were removed.

### Migration
* `await client.get('users')` ⇒ `await client.get<dynamic>('users')`.
* `final res = await client.get(...); if (res.isSuccess) ...` still works.
* For new code prefer `client.get<User>('users/me', decoder: (json) => User.fromJson(json as Map<String, dynamic>))`
  which returns `ApiResult<User>`.
* Replace single-interceptor config with the `interceptors:` list.

## 0.1.0

* Initial release with API client implementation.
* Support for GET, POST, PUT, PATCH, DELETE.
* Custom token storage and CachedTokenStorage for fast token access.
* Request/response interceptors.
* Per-request options (headers, timeout, base URL override).

## 0.0.1

* Initial scaffolding.
