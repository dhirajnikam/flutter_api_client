# flutter_api_client 2.0.0: release spec

This is the destination of the map, issue #25 (Map: flutter_api_client 2.0.0). Every decision below links to the ticket that holds its reasoning. This file only gives each decision in brief.

## Goals

- Finish the deepening started in 1.12.0 (PR #24): the offline outbox, the resilience interceptors and response reading.
- Remove every 1.x deprecation.
- Migration: `dart fix` covers the renames, and `MIGRATION.md` covers the rest.
- Proven on Flutter 3.44.5 (the oldest supported) and on the latest stable (3.50.1), at both the `pub upgrade` and `pub downgrade` ends.

## Out of scope

- **GraphQL, WebSocket and the spec/codegen tooling.** Only their already-deprecated symbols are removed.
- **New capabilities:** server-sent events, resumable uploads, telemetry and retry budgets.
- **Moving the example to `material_ui`.** `material.dart` is only deprecated on 3.50, and `AGENTS.md` keeps the example on it to stay compatible with older SDKs.

## Breaking changes

### B1 The package owns the interceptor order (#26)

- `ApiClientConfig` (and its `.withToken`, `.withStorage` and `.test` factories) gets typed slots:
  - `dedup: DedupInterceptor?`
  - `cache: CacheInterceptor?`
  - `circuitBreaker: CircuitBreakerInterceptor?`
  - `retry: RetryInterceptor?`
  - `offlineQueue: OfflineQueueInterceptor?`
- The chain order is fixed, outermost first:
  **Auth (auto) → `interceptors` (list order) → Dedup → Cache → Offline queue → Circuit breaker → Retry → `attemptInterceptors` (list order) → transport.**
- There are two lists for custom interceptors (this amends #26, see the comment there):
  - **`interceptors:`** run once per call, before dedup and cache. Any headers they add count in the cache and dedup key, as they did when listed first in 1.x.
  - **`attemptInterceptors:`** run on every attempt, next to the transport. Use them for the loggers (`PrettyLogger`, `CurlLogger`) and for request signing.
- An instance of any of the five bundled types in either list throws an `ArgumentError` that names the slot to use.
- Remove 1.12's per-attempt queued-copy tracking in `OfflineQueueInterceptor`: `_queuedIdKey`, its `onResponse` override and `_dropQueuedCopy`. Its remaining tests become order-independent.
- Delete the README's "Recommended ordering" notes.

### B2 `ErrorMessageExtractor` replaces `ResponseHandlerInterface` (#27)

- Remove `ResponseHandlerInterface` and `ResponseHandler`.
- Add:
  ```dart
  abstract interface class ErrorMessageExtractor {
    String? extract(AdapterResponse response, Object? body);
  }
  ```
  - It is called only for responses the client's `isSuccessStatus` calls failures.
  - `body` is decoded once with `responseJsonCodec`. It is `null` if the body is empty or can't be decoded.
  - Returning `null` falls back to the built-in messages.
- `DefaultErrorMessageExtractor` keeps the 1.12 message rules: `message` / `error`, the raw-body fallback, the HTML check, and the empty-body and parse messages.
- `ApiClientConfig.responseHandler` becomes `errorMessageExtractor`.

### B3 Offline capture only in the chain; `mutate` tags its request (#28)

- `OfflineQueueInterceptor` is the only code that builds a `QueuedRequest`. It builds it from the resolved request.
- `ApiClient` gets a public `OfflineQueueInterceptor? get offlineQueue`, the instance in the slot. `OfflineMutations` and `OfflineSyncManager` reach the store through it.
- `OfflineMutations({required ApiClient client})`. The `store:` parameter is removed.
- `mutate` sends with a `seededExtra` tag that means two things:
  1. capture on any transient error (no `isOnline` check);
  2. write the queued id back into the tag, so `mutate` registers the rollback under that id.
  - `ApiClient` copies the seeded map, so the tag value has to be a mutable holder object; a write to the map itself would be lost.
- `mutate` on a client without `offlineQueue` throws a `StateError`.
- `onQueued` now fires for `mutate` writes as well.

### B4 One store shape (#29)

- Delete `PeekableOfflineQueueStore`.
- `OfflineQueueStore` is exactly:
  - `enqueue`
  - `peekAll`
  - `remove(id)`
  - `length`
- `drain()` is removed.
- Delete 1.12's `OutboxStore` adapter.

### B5 `Success.fromCache` (#30)

- `Success` gains `final bool fromCache` (default `false`). It is `true` for a cache hit or a revalidated 304.
- `fromCache` is also `true` for the stale-on-error fallback. Dedup followers sharing a cached response keep the flag. Each case gets a test.
- The `x-fac-cache-hit` response header is removed. The example uses `fromCache`.

### B6 `OfflineQueueReplayer` becomes internal; `OfflineSyncManager` is public (#31)

- Stop exporting `OfflineQueueReplayer`.
- `OfflineSyncManager({required ApiClient client, …})`:
  - it takes `maxAttempts`, `compare`, `haltOnFailure`, `neverSentMaxAge`, `onDeadLetter`, `onOutcome`, `onlineStream`, `retryDelay`, `replayOnStart`, `onReport` and `fetchSteps`;
  - its store comes from the client's `offlineQueue` slot;
  - it exposes `start`, `syncNow`, `runOnce`, `pendingCount`, `isRunning` and `dispose`.
- One guard against overlapping passes, owned by the sync manager.
- `OfflineMutations` rollbacks fire from replay outcomes:
  - The registry is internal (not exported), keyed by the `offlineQueue` instance.
  - The sync manager awaits each registered listener for each outcome, before calling the user's `onOutcome`.
  - Delete `buildReplayer`.
- Remove `OfflineQueueReplayer.pendingCount`, added in 1.12.

### B7 Policies in `core/` (#35)

- Move `AdapterResponse`, `RetryPolicy` and `CachePolicy` into `core/`. They are still exported.
- `http/http_adapter.dart` re-exports `AdapterResponse`, so `spec/`, which may import only `http/`, still reaches it.
- Type `RequestOptions.retryPolicy` as `RetryPolicy?` and `cachePolicy` as `CachePolicy?`.
- Delete `RetryPolicyInterface` and `CachePolicyInterface`.

### B8 Remove the 1.x deprecations (#34)

| Remove | Replacement |
|---|---|
| `ApiResult.dataOrNull` / `errorOrNull` | `data` / `error` |
| `RequestOptions.tag` | none |
| `ResponseType.stream` | `ResponseType.bytes`, or `ApiClient.stream` |
| `CachedTokenStorage.updateAccessToken` / `updateRefreshToken` | `setAccessToken` / `setRefreshToken` |
| `ApiClientInterface` | `ApiClient` |
| `ClientCustomization` + the `customization:` parameter | the constructor parameters directly |
| `OfflineAutoReplay` | `OfflineSyncManager` |
| `GraphQLException` | `GraphQLResponse.errors` |
| `ResponseHandlerInterface.isHtmlOrTextResponse` | gone with B2 |

### B9 SDK floor

- `environment: sdk: ^3.12.0, flutter: ">=3.44.5"`. This is the oldest version CI tests. The 1.x `^3.0.0` floor was never really true (the dependencies need Dart 3.9 or later).
- The bump raises the language version, and `dart format` style changes at 3.7. Bump and reformat in a separate first commit, so the reformatting doesn't hide real changes.

### Persisted data stays readable

- The `QueuedRequest` JSON (Hive offline store) and the cache entry format don't change.
- A test reads a 1.12-format queued record and a 1.12-format cache entry, and replays the record.

## Rule for changes (#37)

- A member whose behaviour changes gets a new name.
- The only silent changes are the fixed interceptor order (B1) and the removed `x-fac-cache-hit` header (B5). Both are listed under "Silent changes" in `MIGRATION.md`.
- Interfaces users implement (`OfflineQueueStore`, `ErrorMessageExtractor`) each get a "what to implement" checklist.

## Migration (#33, #36)

- **`lib/fix_data.yaml`** covers:
  - `dataOrNull` → `data`
  - `errorOrNull` → `error`
  - `updateAccessToken` → `setAccessToken`
  - `updateRefreshToken` → `setRefreshToken`
  - `ApiClientInterface` → `ApiClient`
  - `ResponseType.stream` → `ResponseType.bytes`
  - `responseHandler:` → `errorMessageExtractor:` (the `ApiClientConfig` parameter)
  - `RetryPolicyInterface` → `RetryPolicy`
  - `CachePolicyInterface` → `CachePolicy`
- **`test_fixes/`** is its own package of `.dart` / `.dart.expect` pairs.
  - It has its own `pubspec.yaml` (a path dependency on the root) and `analysis_options.yaml`.
  - It is excluded from the root analysis and listed in `.pubignore`.
  - CI checks it with `dart fix --compare-to-golden`.
- **`MIGRATION.md`** at the repo root (published) has five sections:
  1. Run `dart fix --apply`.
  2. Interceptor list → slots table (B1).
  3. API changes `dart fix` can't make (B2, B3, B6, B8 rows without a fix).
  4. Implementer checklists (B2, B4).
  5. Silent changes (B1 order, B5 header).

## CI (#32)

- The `test` job runs a matrix: a 3.44.5 cell and a floating `channel: stable` cell, each × `deps: [upgrade, downgrade]`. Each cell runs:
  - `flutter pub upgrade` or `flutter pub downgrade`;
  - format, analyze, test and lakos;
  - the example's build_runner diff and tests;
  - the `test_fixes` golden run.
- Keep `--delete-conflicting-outputs` and the `git diff` check: build_runner 2.15 at the downgrade end lacks `--only-check`.
- `AGENTS.md` gets the `test_fixes` step and the two Flutter versions.

## Release sequencing

- **1.x maintenance branch:** cut from `v1.12.0` only when a 1.x fix is needed. It was cut for 1.12.1 (the honest SDK floor).
- `hive` → `hive_ce` was out of scope because it changes public constructor types (`Box<String>`) and nothing needed it. 2.0.0-dev.3 makes the switch: `hive` imports `dart:html`, so the package could not be WASM-ready (10 of pub.dev's 160 points).
- The plan said no pre-release; 2.0.0-dev.1 went out on 2026-12-02 instead, and 2.0.0-dev.2 carries the builder split below.
- Release 2.0.0 when every cell of the CI matrix is green. The release has a CHANGELOG entry that points to `MIGRATION.md`.

## Implementation tickets (ready-for-agent)

Run them in order. They touch overlapping files, so they're sequential, not parallel.

1. **Core moves and removals:** B7, B8, B2, B5, B9.
2. **Interceptor slots and fixed order:** B1.
3. **Offline outbox 2.0:** B3, B4, B6.
4. **Migration and CI:** `fix_data.yaml`, `test_fixes/`, `MIGRATION.md`, CI matrix and `AGENTS.md`. Also sweep README, `ARCHITECTURE.md`, `TESTING.md`, `BACKGROUND_SYNC.md`, `API_SERVICES_GUIDE.md` and CHANGELOG for removed symbols, since they ship in the package.

**Rules for every ticket:**
- Leave the whole `AGENTS.md` check list green, including the example. Fix any example code you break in the same ticket.
- Port tests, don't delete them: when an API changes, keep the test's assertion. List every deleted test and why.

## As built (differences from the plan above)

- **B1:** `ApiClient` runs three nested chains: auth plus `interceptors`, then the five slots, then `attemptInterceptors` on a copy of each attempt. As a result, auth reads the token once per call (a 401 still refreshes and restarts), and attempt interceptors never see cache hits or breaker fail-fasts. The offline capture code moved to `lib/src/interceptors/offline_queue/`.
- **B3:** the rollback is registered by the interceptor when the write is queued, carried in the `mutate` tag, so a concurrent sync pass can't drop the write before its rollback is known. Tagged `mutate` writes also skip the slot's `methods` filter. A store failure gives a `Failure` and runs the rollback.
- **B6:** `OfflineQueueReplayer` is still a file, but the package exports only `OfflineReplayReport` and `ReplayOutcome` from it.
- **Migration:** `dart fix` fixes `ResponseType.stream` only when written as the `.stream` shorthand. The `responseHandler:` rename only renames the argument, so custom handlers are ported by hand. A trial on the 1.12 example left 3 errors, all in the offline sync setup, which `MIGRATION.md` covers. Its bundled interceptors in `interceptors:` compile, but they throw at startup.
- **Builder split (after dev.1):** the build_runner builders moved to a new `flutter_api_client_generator` package, so `build`, `source_gen`, `glob` and `build_config` left the runtime `dependencies` (and `build_runner` the dev ones). It matches `ApiSpecEntry` by name, so it needs no dependency on `flutter_api_client`; it is still published first, so the README's install lines resolve. Its builders use `auto_apply: dependents` (only codegen users depend on it), so no `build.yaml` is needed. `@ApiSpecEntry` and the `gen` CLI stay. The generated files are byte-identical; CI checks the new package at both dependency ends.
- **Open edge case:** with write methods added to `DedupInterceptor.methods`, two identical concurrent `mutate` calls are merged into one. This is documented in the README instead of fixed.
