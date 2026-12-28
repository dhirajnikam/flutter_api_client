# Unreleased reliability changes from 1.12.0

1. Add `sessionId: () => currentLoginGeneration` to ApiClientConfig for authenticated replay. Keep the generation stable during token refresh and across restarts of that login. Rotate it before switching credentials. Guard refresh writes against that same generation. Never use a token as an identifier.
2. Stop all replay workers before migration. Inspect legacy pending records and verify owner, destination and server state. Unbound work cannot inherit authenticated credentials. Legacy unkeyed POST/PATCH records need reconciliation. Recreate only verified outstanding operations. Avoid downgrading a shared queue because older clients ignore login binding.
3. Supply a stable server-enforced Idempotency-Key from the first write for safe repeat delivery. Audit explicit replaySafetyOf and RetryPolicy.safeMethods overrides. The example uses explicit at-least-once for simulated writes only.
4. Implement RecoverableOfflineQueueStore for atomic replacement and archives. Coordinate isolates and processes externally. Use OfflineMutations.enqueueAtomically with a transaction over the same outbox and application tables. Have a recovery path for interrupted operations and a retention policy for dead letters.
5. Retire prior cache entries using the application's cache lifecycle. Identity changes cause cold misses. evictWhere sees method and path plus digest, with query values hidden. Review sensitive data in old logs and stores. Separate keys and encrypted storage remain application responsibilities.
6. Check authenticated redirects, cross-origin overrides and long-idle streams. Close pooled clients. Endpoints relying on redirects should use the trusted final URL directly. Positive-TTL stale reads can now return before refresh completes.
7. Existing constructors retain optional defaults. Classes using Dart implements on concrete types must supply new members, including ApiClient session and authentication getters, ApiClientConfig.sessionId, AdapterRequest.followRedirects, QueuedRequest ownership and reconciliation fields, OfflineSyncManager.onError and OfflineMutations.enqueueAtomically. Review concrete built-in store implementers as well. Directly constructed QueuedRequest still defaults to atLeastOnce.

See [behavior by finding](BEFORE_AFTER_SPEC.md). The historical 2.0 planning notes below describe a separate migration.

---

# Migrating from 1.x to 2.0

2.0 removes every 1.x deprecation, lets the package own the interceptor order,
and finishes the offline outbox. The full list is in the
[CHANGELOG](CHANGELOG.md). Work through this guide in order:

1. [Run `dart fix`](#1-run-dart-fix)
2. [Move the bundled interceptors into their slots](#2-interceptor-list--slots)
3. [Make the API changes `dart fix` can't make](#3-api-changes-dart-fix-cant-make)
4. [Check your own implementations](#4-implementer-checklists)
5. [Read the silent changes](#5-silent-changes)

If you use `@ApiSpecEntry` with build_runner, also see
[The builders moved to `flutter_api_client_generator`](#the-builders-moved-to-flutter_api_client_generator).
If you use `HiveCacheStore` or `HiveOfflineQueueStore`, also see
[`hive` → `hive_ce`](#hive--hive_ce).

2.0 needs Dart 3.12 / Flutter 3.44.5 or later (`sdk: ^3.12.0`,
`flutter: ">=3.44.5"`).

## 1. Run `dart fix`

Bump the dependency to `flutter_api_client: ^2.0.0-dev.4` (`^2.0.0` once
2.0.0 is out), run `flutter pub get`, then:

```sh
dart fix --dry-run   # see what it will change
dart fix --apply
```

The package ships `lib/fix_data.yaml`, so `dart fix` (and the IDE quick fix)
makes these changes:

| 1.x | 2.0 |
|---|---|
| `result.dataOrNull` / `result.errorOrNull` | `result.data` / `result.error` |
| `storage.updateAccessToken(t)` / `updateRefreshToken(t)` | `storage.setAccessToken(t)` / `setRefreshToken(t)` |
| `ApiClientInterface` | `ApiClient` |
| `RetryPolicyInterface` / `CachePolicyInterface` | `RetryPolicy` / `CachePolicy` |
| `ApiClientConfig(responseHandler: x)` | `ApiClientConfig(errorMessageExtractor: x)` |
| `responseType: .stream` (dot shorthand) | `responseType: .bytes` |

Some of these need a second look:

- **`ResponseType.stream` written out in full is not fixed.** The analyzer
  reports a removed enum value as `undefined_enum_constant`, and that
  diagnostic does not run data-driven fixes. Replace `ResponseType.stream`
  with `ResponseType.bytes` by hand (it behaved exactly like `bytes` in 1.x),
  or use `ApiClient.stream` for an unbuffered body.
- **`errorMessageExtractor:` only renames the argument.** The value's type
  changed as well, so a 1.x `ResponseHandler` passed there still doesn't
  compile. Port it as shown in [section 3](#errormessageextractor-replaces-responsehandler).
- **`setAccessToken` / `setRefreshToken` return a `Future`**, where
  `updateAccessToken` / `updateRefreshToken` returned `void`. The write still
  happens in the background; with the `unawaited_futures` lint on, wrap the
  call in `unawaited(...)` or `await` it.
- **A class that `implements` a renamed type no longer compiles.** After the
  rename, `implements ApiClientInterface` becomes `implements ApiClient`,
  which asks for every `ApiClient` member, and `implements RetryPolicyInterface`
  / `CachePolicyInterface` asks for every `RetryPolicy` / `CachePolicy`
  member. See [Marker interfaces](#marker-interfaces).

`dart fix` changes only code that no longer compiles. It can't move a
bundled interceptor into its slot, and it can't port a custom handler or store.
The rest of this guide covers those changes.

## 2. Interceptor list → slots

In 1.x every interceptor went in `interceptors:`, and the list order was the
chain order. In 2.0 each bundled interceptor has a typed slot, and the package
fixes the order. A bundled interceptor (or a subclass) in either list throws an
`ArgumentError` that names its slot.

> **This compiles but fails at startup.** 1.x code that lists bundled
> interceptors still compiles after `dart fix`, because `interceptors:` is a
> `List<Interceptor>`. The `ArgumentError` is thrown when the `ApiClientConfig`
> is built, so search your code for `interceptors:` before you run the app.

| 1.x, in `interceptors: [...]` | 2.0 |
|---|---|
| `DedupInterceptor(...)` | `dedup: DedupInterceptor(...)` |
| `CacheInterceptor(...)` | `cache: CacheInterceptor(...)` |
| `OfflineQueueInterceptor(...)` | `offlineQueue: OfflineQueueInterceptor(...)` |
| `CircuitBreakerInterceptor(...)` | `circuitBreaker: CircuitBreakerInterceptor(...)` |
| `RetryInterceptor(...)` | `retry: RetryInterceptor(...)` |
| `PrettyLogger()`, `CurlLogger()`, request signing | `attemptInterceptors: [...]` |
| any other custom interceptor | `interceptors: [...]` |

The chain, outermost first:

**auth (auto) → `interceptors` → dedup → cache → offline queue → circuit
breaker → retry → `attemptInterceptors` → transport.**

```dart
// 1.x
ApiClientConfig(
  baseUrl: 'https://api.example.com',
  interceptors: [
    PrettyLogger(),
    TenantHeader(),
    DedupInterceptor(),
    CacheInterceptor(store: MemoryCacheStore()),
    RetryInterceptor(policy: RetryPolicy()),
  ],
);

// 2.0
ApiClientConfig(
  baseUrl: 'https://api.example.com',
  interceptors: [TenantHeader()],
  dedup: DedupInterceptor(),
  cache: CacheInterceptor(store: MemoryCacheStore()),
  retry: RetryInterceptor(policy: RetryPolicy()),
  attemptInterceptors: [PrettyLogger()],
);
```

The two lists differ in what they see:

| | `interceptors` | `attemptInterceptors` |
|---|---|---|
| Runs | once per call (again only when a 401 refresh restarts the call) | on every retry attempt |
| Headers it adds | count in the cache and dedup key, and are stored with a queued write | are not in the cache or dedup key, and are not stored with a queued write (it runs on a copy of the request) |
| Sees a cache hit or a breaker fail-fast | yes | no: only attempts that reach the transport |
| Use for | tenant / locale headers, anything the cache must key on | loggers (`PrettyLogger`, `CurlLogger`), request signing |

Move your loggers to `attemptInterceptors`, so you see every attempt that goes
over the wire. The same slots and lists are on `ApiClientConfig.withToken`,
`.withStorage` and `.test`.

## 3. API changes `dart fix` can't make

### `ErrorMessageExtractor` replaces `ResponseHandler`

`ResponseHandlerInterface`, `ResponseHandler` and
`isHtmlOrTextResponse` are gone. A custom handler becomes an
`ErrorMessageExtractor`:

```dart
// 1.x
class MyHandler implements ResponseHandlerInterface {
  @override
  String? handleResponse(AdapterResponse response) {
    if (response.statusCode >= 200 && response.statusCode < 300) return null;
    final body = jsonDecode(utf8.decode(response.bodyBytes));
    return body is Map ? body['detail'] as String? : null;
  }

  @override
  bool isHtmlOrTextResponse(String body) => false;
}

ApiClientConfig(baseUrl: url, responseHandler: MyHandler());

// 2.0
class MyExtractor implements ErrorMessageExtractor {
  @override
  String? extract(AdapterResponse response, Object? body) =>
      body is Map ? body['detail'] as String? : null;
}

ApiClientConfig(baseUrl: url, errorMessageExtractor: MyExtractor());
```

- `extract` is called only for responses the client's `isSuccessStatus`
  treats as failures. Drop your own 2xx check.
- `body` is already decoded with the client's `responseJsonCodec`. It is `null`
  when the body is empty or can't be decoded. Read `response.bodyBytes` if you
  need the raw bytes.
- Return `null` to fall back to `HTTP <status>`.
- `DefaultErrorMessageExtractor({charset})` replaces `ResponseHandler` and
  keeps the 1.12 message rules. It takes only `charset`: the client passes
  the decoded body and decides what is a failure.

### `ClientCustomization` → factory parameters

`ClientCustomization` and the `customization:` parameter are gone.
`.withToken`, `.withStorage` and `.test` take its options directly:

```dart
// 1.x
ApiClientConfig.withToken(
  baseUrl: url,
  getAccessToken: readToken,
  customization: ClientCustomization(
    authHeaderName: 'X-Auth-Token',
    isSuccessStatus: (code) => code < 400,
  ),
);

// 2.0
ApiClientConfig.withToken(
  baseUrl: url,
  getAccessToken: readToken,
  authHeaderName: 'X-Auth-Token',
  isSuccessStatus: (code) => code < 400,
);
```

The options are `defaultHeaders`, `defaultAccept`, `defaultAcceptLanguage`,
`defaultContentType`, `authHeaderName`, `bodySerializer`, `responseJsonCodec`,
`charset`, `queryEncoder` and `isSuccessStatus`.

### Other removals

| 1.x | 2.0 |
|---|---|
| `ResponseType.stream` | `ResponseType.bytes`, or `ApiClient.stream` for an unbuffered body |
| `RequestOptions(tag: ...)` | Removed; nothing read it. Delete the argument. |
| `on GraphQLException catch (e)` | `GraphQLClient` never threw it. Read `GraphQLResponse.errors`. |
| `OfflineAutoReplay(replayer: r)..bind(onlineStream)` | `OfflineSyncManager(client: client, onlineStream: onlineStream)..start()` (below) |

### The builders moved to `flutter_api_client_generator`

The build_runner builders (`api_spec_builder`, `api_spec_test_builder`) are now
in their own package, so `flutter_api_client` no longer depends on `build`,
`source_gen`, `glob` or `build_config`. `@ApiSpecEntry` and
`dart run flutter_api_client:gen` stay in `flutter_api_client`, and the
generated files are the same.

Add the generator as a dev dependency. Its builders apply automatically:

```yaml
# pubspec.yaml
dev_dependencies:
  build_runner: ^2.15.0
  flutter_api_client_generator: ^2.0.0-dev.4 # ^2.0.0 once 2.0.0 is out
```

Without it, build_runner writes nothing, the `part '….g.dart'` file goes
missing and the app stops compiling.

Bump `flutter_api_client` first (step 1): next to a 1.x client the two sets of
builders collide and build_runner stops. The generator needs `source_gen` 4, so
it cannot share an app with `hive_generator` 2.x; `hive_ce_generator` works.

Then delete the `flutter_api_client|api_spec_builder` and
`flutter_api_client|api_spec_test_builder` entries from your `build.yaml` (the
whole file, if that was all it held). Left in, they only make build_runner warn
`Ignoring options for unknown builder`. A `source_gen` dev dependency you added
only for these builders can go.

Both builders now apply by default. If you had only `api_spec_builder` on, the
test scaffold `lib/<file>.test.g.dart` appears too. To skip it, turn its
builder off in `build.yaml`:

```yaml
targets:
  $default:
    builders:
      flutter_api_client_generator|api_spec_test_builder:
        enabled: false
```

### `hive` → `hive_ce`

`HiveCacheStore` and `HiveOfflineQueueStore` now take a `Box<String>` from
[`hive_ce`](https://pub.dev/packages/hive_ce), the maintained continuation of
Hive 2. `hive` imports `dart:html`, which kept the whole package from compiling
to WASM. If you use either store, change the dependency and the import:

```yaml
dependencies:
  hive_ce: ^2.20.1 # was hive: ^2.2.3
  # hive_ce_flutter replaces hive_flutter, if you use it
```

```dart
import 'package:hive_ce/hive_ce.dart'; // was package:hive/hive.dart
```

`dart fix` can't do this: the type belongs to another package. The rest of the
API (`Hive.init`, `Hive.openBox`) keeps its names, and a box file written by
`hive` 2.2.3 opens as it is, so queued requests and cached responses survive
the update. Don't open the same box with both packages at once.

### Offline: `OfflineMutations`, `OfflineSyncManager`, `ApiClient.offlineQueue`

The client's `offlineQueue` slot is now the one place offline writes are
captured. `OfflineMutations` and `OfflineSyncManager` reach the store through
`ApiClient.offlineQueue`, so neither takes a store or a replayer any more.

- `OfflineMutations(client: client, store: store)` →
  `OfflineMutations(client: client)`. The client needs an `offlineQueue`, or
  `mutate` throws a `StateError` before running `apply`.
- `OfflineMutations.buildReplayer()` and `handleOutcome` are removed. An
  `OfflineSyncManager` on the same client runs `mutate` rollbacks itself.
- `OfflineQueueReplayer` is no longer exported (with it go `replay()` and
  `pendingCount`). Use `OfflineSyncManager`: `syncNow()` or `runOnce()` runs
  one pass, and `pendingCount` is on the manager. It takes the replay options
  (`maxAttempts`, `compare`, `haltOnFailure`, `neverSentMaxAge`,
  `onDeadLetter`, `onOutcome`) itself.
- `ApiClient.offlineQueue` returns the interceptor in the slot, or `null`.

1.x setup:

```dart
final store = HiveOfflineQueueStore(box);
final client = ApiClient(ApiClientConfig(
  baseUrl: url,
  interceptors: [OfflineQueueInterceptor(store: store)],
));
final mutations = OfflineMutations(client: client, store: store);
final sync = OfflineSyncManager(
  replayer: mutations.buildReplayer(haltOnFailure: true),
  onlineStream: onlineStream,
  replayOnStart: true,
);
sync.start();

// A pass by hand:
await OfflineQueueReplayer(store: store, client: client).replay();
```

2.0 setup:

```dart
final client = ApiClient(ApiClientConfig(
  baseUrl: url,
  offlineQueue: OfflineQueueInterceptor(store: HiveOfflineQueueStore(box)),
));
final mutations = OfflineMutations(client: client);
final sync = OfflineSyncManager(
  client: client,
  haltOnFailure: true,
  onlineStream: onlineStream,
  replayOnStart: true,
);
sync.start();

// A pass by hand:
await sync.syncNow();
```

## 4. Implementer checklists

### `OfflineQueueStore`

The store interface is now exactly four members:

- [ ] `Future<void> enqueue(QueuedRequest request)`
- [ ] `Future<List<QueuedRequest>> peekAll()`: every stored record, without
      removing any, sorted with `compareQueuedRequests` (priority, then
      oldest first). Skip a record that can't be read instead of throwing.
- [ ] `Future<void> remove(String id)`: removes that record, if present.
- [ ] `Future<int> get length`
- [ ] Delete `drain()`. It is no longer on the interface, so the analyzer
      flags its `@override`.
- [ ] Drop `PeekableOfflineQueueStore` from `implements`. It is merged into
      `OfflineQueueStore`.

A record stays stored until a replay settles it. The persisted
`QueuedRequest` JSON is unchanged, so records queued by 1.x replay in 2.0.

### `ErrorMessageExtractor`

- [ ] Implement `String? extract(AdapterResponse response, Object? body)`.
- [ ] Don't check for success: it is called only for failures.
- [ ] Use `body` (decoded once with `responseJsonCodec`, `null` when empty or
      undecodable), or `response.bodyBytes` for the raw bytes.
- [ ] Return `null` to fall back to `HTTP <status>`. Don't throw.

### Marker interfaces

`RetryPolicyInterface` and `CachePolicyInterface` were empty markers.
`RequestOptions.retryPolicy` / `cachePolicy` are now typed `RetryPolicy?` /
`CachePolicy?`.

- [ ] A class that implemented a marker becomes a `RetryPolicy` /
      `CachePolicy`. Build one with their constructors (for example
      `RetryPolicy.exponential(...)`, `CachePolicy.cacheFirst(...)`) instead
      of implementing them.
- [ ] A fake that implemented `ApiClientInterface` now implements `ApiClient`
      (after `dart fix`), so it must cover its whole surface. Usually it is
      simpler to use a real `ApiClient` with a `MockAdapter`.

## 5. Silent changes

These compile unchanged but behave differently.

**Interceptor order**

- **The order is fixed.** See [section 2](#2-interceptor-list--slots). A
  config that listed the bundled interceptors in another order now runs them
  in the fixed order.
- **Auth reads the token once per call.** In 1.x a retry re-ran auth and read
  the token again. Now a retry attempt reuses the call's token. A 401 still
  refreshes the token and restarts the call.
- **Loggers in `attemptInterceptors` don't see cache hits** or circuit-breaker
  fail-fasts, only attempts that reach the transport.
- **A hand-built `InterceptorChain([RetryInterceptor(...),
  OfflineQueueInterceptor(...)])` is no longer protected against double
  sends.** 1.12 tracked the copy it queued on each attempt. 2.0 relies on the
  fixed order, where the offline queue sits outside retry and sees only the
  final error. Use the slots on `ApiClientConfig`.

**Cache**

- **`x-fac-cache-hit` is gone.** Cache-served responses no longer carry the
  header. Read `Success.fromCache`, which is `true` for a hit, a revalidated
  304, the stale-on-error fallback, and dedup followers sharing one of these.
- **A `cacheOnly` miss is still a 504 `Failure`**, but its headers are now
  empty (1.x set `x-fac-cache-hit: miss`).

**`OfflineMutations.mutate`**

- **The interceptor's `methods` filter and `isOnline` probe don't apply to
  `mutate`.** A `mutate` write is queued on any transient error.
- **A store failure returns a `Failure` and runs `rollback`.** In 1.x
  `mutate` threw the store's error.
- **A queued `mutate` DELETE has a `null` body.** It is captured from the sent
  request, and a DELETE is sent without a body. 1.x stored the body you
  passed.
- **`onQueued` now fires for `mutate` writes** too.

**Error messages** (from `DefaultErrorMessageExtractor`)

- **A failed response whose body the `responseJsonCodec` decodes to `null`**
  (for example a codec that unwraps `{"data": null}`) now gets `Failed to
  parse the response. Please try again later.` instead of the text `null`.
- **A `responseJsonCodec` that throws something other than a
  `FormatException`** no longer gives `Failed to process the response.` The
  body counts as undecodable: a `message` / `error` in the raw JSON is used,
  and otherwise the message is `Failed to parse the response. Please try again
  later.`

**SDK floor**

- Dart `^3.12.0` / Flutter `>=3.44.5`.
