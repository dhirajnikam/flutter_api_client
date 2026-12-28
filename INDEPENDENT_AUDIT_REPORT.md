# Independent audit of flutter_api_client

Reviewed upstream main at **ad888bc822a54283f953845b781028a52dd45ef2**.
Source references describing original behavior use that revision. Regression
and remediation references use this branch. Ranges identify the relevant
function or test group. Original severity appears first.

**14 confirmed, 1 partially confirmed, 0 false positives, 0 already fixed,
0 not applicable.** FAC-009 is split between offline and cache storage. FAC-011
was a documented behavioral limitation. FAC-014 is rated low for performance.
FAC-003 concerns offline capture and explicit opt-ins. The upstream network
retry policy already excluded writes by default.

Review covered interceptor order, credentials, queue persistence, Hive
serialization, failure handling, cache identity, HTTP lifecycle and compatibility.
Tests include deterministic adapters, real loopback HTTP, a separate Dart
process and synthetic public API calls. See [verification](REMEDIATION_REPORT.md)
for final counts and [the spec](BEFORE_AFTER_SPEC.md) for application contracts.

## Evidence by finding

### FAC-001 — Confirmed · Critical → Critical

At baseline `lib/src/offline/offline_queue_interceptor.dart:102–114` persisted the token preference without a principal. `lib/src/offline/offline_queue_replayer.dart:317–329` then resolved credentials through the live client. Fail a PUT as Alice, change accounts before the response settles, and replay the same store as Bob.

Capture now uses the non-secret login generation from the original request. The replayer checks eligibility per item, repeats it after asynchronous reservation, and seeds the expected session into transport. Unbound records cannot inherit credentials on an authenticated client. Queued writes for another generation remain pending. Configure a unique, stable `sessionId` per login/tenant and rotate it with credentials. Custom authentication must participate in this contract. Existing records have no verifiable owner and require manual review.

Regression coverage in `test/offline/recovery_test.dart:84–159` exercises a mid-request switch, persisted binding, return to the original session, refusal without a binding, and isolation of legacy unkeyed writes.

### FAC-002 — Confirmed · Critical → Critical

At baseline `lib/src/offline/offline_queue_replayer.dart:261–277` deleted the old record before writing the new attempt. A disk failure or termination between the operations lost the only copy. The built-in stores now implement `RecoverableOfflineQueueStore`. A keyed replacement updates a pending attempt. Failed replacement surfaces an error while preserving the original. A separate replayer on the same store or Hive box in one isolate skips a busy pass. Hive rejects mismatched record IDs so a corrupted copy cannot acknowledge another key.

Regression coverage in `test/offline/recovery_test.dart:31–82` includes two concurrent replayers, a failed replacement, and a mismatched Hive key. These cases failed against upstream. Legacy custom stores must implement the new capability for equivalent protection. Applications must serialize writers across isolates/processes. Storage-engine crash durability, power loss and device failure are outside these tests.

### FAC-003 — Confirmed · Critical → Critical

**Baseline.** `lib/src/offline/offline_queue_interceptor.dart:56-59,87-121` captured ambiguous network failures and defaulted every method to at-least-once. `lib/src/offline/offline_mutations.dart:71,99-117` had a similar default. A server can commit an unkeyed POST or PATCH and lose the response. Reconnecting would then resend the transaction. The default HTTP retry policy already limited retries to GET, HEAD and OPTIONS (`lib/src/interceptors/retry/retry_policy.dart:23-24,87-92`). A separate race exposed a queued copy while an outer interceptor was still retrying.

**Change.** Default unkeyed POST/PATCH to at-most-once. Capture those writes only when transport establishes non-delivery. Keep a nonblank Idempotency-Key for keyed replay. Prevent built-in retries during at-most-once replay. Run the queue's terminal error hook after recovery and retry handlers regardless of registration order (`lib/src/interceptors/interceptor_chain.dart`).

**Verification.** In `test/offline/ambiguous_write_test.dart:10`, all four simulated lost responses and timeouts produced one unwanted queue entry each on the baseline. All four now pass, along with tests for overriding client-wide POST retries during replay and retaining a key (lines 38 and 72). The cancellation tests also assert zero queue notifications during retry backoff.

**Residual risk.** Delivery remains unknown after an ambiguous failure. Reconcile with the service before manually retrying. The service must enforce key uniqueness and retention across retries. App-configured safe methods, custom interceptors and explicit at-least-once overrides require matching server guarantees. The package cannot provide exactly-once execution.

### FAC-004 — Confirmed (High → High)

- **Evidence and reproduction.** In `lib/src/auth/cached_token_storage.dart:42–46,57–61,93–107`, suspend a cold read, set newer credentials and resume the old read. The old values win. A delayed delegate clear also exposes the old login and can erase a newer write.
- **Remediation.** Guard read completions against cache invalidation and newer writes. Mask both tokens synchronously and serialize the delegate clear with writes while propagating clear failures to its caller.
- **Verification.** Both races failed before the change. `test/auth/session_safety_test.dart:51–61,150–181` passes for delayed loads, writes during clear and failed clear followed by login.
- **Residual risk.** Ordering is per wrapper. A failed clear can leave credentials on disk. Retry the clear before invalidating the cache or trusting storage on restart. Background setters provide no durable commit acknowledgement.

### FAC-005 — Confirmed (High → High)

- **Evidence and reproduction.** `lib/src/auth/auth_interceptor.dart:49–59,73–96,99–111` treated any changed token as a successful refresh. Replace A with B before A receives a 401. The original client sent a second request with B's credentials.
- **Remediation.** Bind attempts and refresh waiters to a token and optional login generation. Recheck after awaits and at dispatch. Reject unbound external token replacement, logout and stale retries. Accept external rotation only with an unchanged nonempty generation.
- **Verification.** The unbound switch failed before the fix. `test/auth/session_safety_test.dart:63–130,183–198` passes for logout, account changes during refresh, pre-dispatch changes and unbound rotation. `test/auth/auth_interceptor_test.dart` and `test/auth/auth_refresh_roundtrip_test.dart` verify coalescing and same-session rotation.
- **Residual risk.** Multi-account apps must supply a non-secret, unique login generation via `sessionId` and conditionally commit credentials in their own refresh callback. Without this signal, the client cannot distinguish a switch during a successful callback from an intentional refresh. Use a separate client for refresh to prevent recursion.

### FAC-006 — Confirmed · High → High

At baseline `lib/src/offline/offline_queue_replayer.dart:191–205,305–313` removed a terminal write before calling a best-effort observer. A throwing observer or interrupted at-most-once send left no recoverable intent. Built-in stores now archive terminal failures by ID. At-most-once writes move to the archive before transport, bypass configured retry policies, and are removed on success or restored to pending on a proven pre-send failure. Hive uses one keyed envelope, excluded from pending reads and drain.

Regression coverage in `test/offline/recovery_test.dart:161–200` observes reservation during transport, fails the response and listener, closes and reopens Hive, and checks retrieval and deletion. Inspect `deadLetters()` only when replay is idle. A reserved write may already have succeeded. Check ownership and server outcome before restoring with `enqueue` or discarding with `remove`. Enforce retention and encryption in the application. In-memory storage remains volatile. Restart behavior is exercised by reopening a box, without a physical process kill.

### FAC-007 — Optimistic edits and outbox persistence

**Confirmed. High → High.** At baseline, `lib/src/offline/offline_mutations.dart:85–95,106–126` applied a local edit, attempted HTTP delivery, retained a rollback closure and then awaited enqueue. A full disk left the edit and closure behind. A process exit between separate commits also lost the association. The original documentation at lines 31–36 already acknowledged volatile closures.

**Reproduction and evidence.** Apply an edit to a counter, force a transport failure and throw from enqueue. The pre-fix counter remained 1 instead of 0. `test/offline/mutation_safety_test.dart:23,70,99,122,141` checks compensation exactly once, reconstruction from a serialized record with a new manager, commit failure, account switching and ambiguous POST outcomes. The restart test simulates reopening and does not kill a real process.

**Remediation.** `lib/src/offline/offline_mutations.dart:92–110,128–176` adds a queue-first transaction callback and compensates unsuccessful live mutations. On enqueue failure the manager releases the rollback registration, calls the supplied rollback and propagates the failure. An unkeyed POST or PATCH that may have reached the server defaults to no replay. A local rollback never confirms remote cancellation.

**Residual risk.** The application must implement the transaction over both its local tables and the outbox read by the queue store, then reconcile operation IDs and terminal outcomes. Independent writes and in-memory callbacks cannot survive all interruption points. A custom store throwing after commit, failed rollback, partial apply or ambiguous remote commit requires application recovery. No transaction spanning a specific application database and server has been tested.

### FAC-008 — Confirmed · High → High

At baseline `lib/src/core/error_classification.dart:7` and `lib/src/offline/offline_queue_replayer.dart:217–220,237–240` treated HTTP failures as terminal. Replaying a pending PUT against a temporary 429 or 503 discarded it immediately. Both codes now consume the normal replay attempt budget for at-least-once requests. Exhaustion archives the record. At-most-once failures remain ambiguous and go to reconciliation. Applications schedule subsequent passes and must observe server rate limits.

Both status cases in `test/offline/recovery_test.dart:44–56` failed on upstream and passed after remediation. They check the retained attempt count and exhaustion on the next pass.

**Related async failure handling.** Baseline `lib/src/offline/offline_sync_manager.dart:100,109,146` discarded replay futures. A failed storage operation during an automatic pass could escape as an uncaught asynchronous error. Automatic passes and connectivity stream errors now notify the optional `onError` observer. Explicit sync calls continue to propagate store exceptions. See `test/offline/recovery_test.dart`, “automatic replay reports storage failures without dropping the write”.

### FAC-009 — Offline records

**Confirmed. High → High.** Baseline `lib/src/offline/outbox.dart:44–65` dropped Authorization and marked credentials, yet copied other headers, query and body. `lib/src/offline/offline_mutations.dart:106–118` also omitted the configured credential predicate. Reproduce with an offline PUT carrying Cookie, Proxy-Authorization and X-API-Key. All three persisted before the fix.

**Remediation and evidence.** `lib/src/offline/outbox.dart:35–57,68–126` filters common credential headers, snapshots JSON and refuses recognized secret-bearing payloads, URL credentials, opaque bodies and binary or multipart data. `lib/src/offline/offline_mutations.dart:43–78` considers the configured credential header and pins session and base URL. `test/offline/mutation_safety_test.dart:37,45,166` covers header filtering, nested secret fields, query strings, configured header names and unbound credentials.

**Residual risk.** Name matching cannot detect arbitrary secrets, path segments or personal information. Use non-secret login generations, encrypted application storage with separately protected keys, endpoint allowlists and explicit review of pre-existing records. No automatic migration of historical secrets occurs. Custom serializers must preserve the meaning of JSON snapshots.

**Verification for FAC-007 and the offline portion of FAC-009.** Both initial regression cases failed before remediation. The two mutation test files passed all 19 tests after remediation. Targeted Dart analysis found no issues.

### FAC-009 — cache portion • Confirmed • High → High

At baseline, `lib/src/interceptors/request_identity.dart:24–55` hashed the designated authorization value but concatenated URL userinfo, query, cookies and arbitrary header values. `lib/src/interceptors/cache/hive_cache_store.dart:75` serialized that key inside each record even though the box index was hashed. Cache a URL containing a token and inspect the decoded record or enumerate the store. The new identity retains method and path for eviction and digests URL, session and headers together. Hive rejects a record filed under the wrong identity. See `test/interceptors/cache_security_test.dart:33` and `test/interceptors/cache_store_test.dart:166`. Clear legacy caches during migration. Paths remain visible and digests provide no encryption. Keep credentials out of paths and response bodies, use encrypted storage and exclude sensitive endpoints.

**Additional finding — High, confirmed.** At `lib/src/interceptors/cache/cache_interceptor.dart:86–124,141–142` an origin could return a 200 with `no-store`, cookies or other restrictive directives and still have its representation stored and replayed. The interceptor now evicts restricted responses, skips request-side restrictive directives, honors max-age with Age on reuse including fallback, and merges revalidation metadata. Regression cases at `test/interceptors/cache_security_test.dart:79–111`. This is a conservative application cache with partial HTTP directive support. It does not compute corrected age from Date or infer ambient browser cookies or arbitrary confidential payloads.

### FAC-010 • Confirmed • High → High

Compare `lib/src/client/api_client.dart:356–365` with `lib/src/interceptors/request_identity.dart:23–45` and `lib/src/interceptors/dedup/dedup_interceptor.dart:28–36`. The network used the configured encoder while the shared identity omitted it and ignored data. With includeNulls enabled a null parameter collided with an absent parameter. Opting POST into caching or deduplication could reuse another body's result. The client now seeds the configured encoder, dedup distinguishes conditional headers and both consumers bypass bodies and multipart. Cache-only misses remain local. See `test/interceptors/cache_security_test.dart:48–77`. Use deterministic encoders and put identity-changing interceptors before cache and dedup. Body-bearing calls lose these optimizations.

### FAC-011 • Partially Confirmed • Medium → Medium

`lib/src/interceptors/cache/cache_interceptor.dart:58–68` blocked stale reads on transport, matching the explicit limitation at `lib/src/interceptors/cache/cache_policy.dart:35–44`. Hold the second GET response open after aging the first entry. Positive-TTL buffered ApiClient GETs now return the stale value immediately and run one best-effort conditional refresh per key per interceptor through a fresh chain with an identity guard. See `test/interceptors/cache_security_test.dart:114`. Origin expiry takes precedence. Zero TTL still uses foreground network with offline fallback. Standalone interceptors without client context revalidate inline. Background work is local to the live client and can be interrupted by shutdown.

**Verification for FAC-009 cache, FAC-010, FAC-011 and cache directives.** Nine initial regression cases failed before these fixes. After implementation, the credential-key case exercises the interceptor directly because ApiClient now rejects credential-bearing URL userinfo. All 63 tests in `flutter test test/interceptors/cache*test.dart test/interceptors/dedup*test.dart` passed, including additional age and Hive identity tests. Targeted Dart analysis reported no issues.

### FAC-012 — Premature upload completion

**Confirmed · Medium → Medium.** In `lib/src/http/default_http_adapter.dart:215–221,273–286` at the reviewed commit, the adapter reports the entire encoded length before calling `client.send`. A transport that finalizes a request and inspects progress before consuming the first byte already sees 100% for both buffered and multipart payloads.

The revised adapter observes each finalized body chunk in `_Upload.finalize` and preserves multipart boundary generation. The existing progress test fake now drains the request like an HTTP client. Both upload cases at `test/http/transport_reliability_test.dart:72` failed on the original adapter and passed after the change. Progress measures consumption by the transport. A browser or native client may buffer bytes before sending, and completion does not establish server acknowledgement.

### FAC-013 — Streaming inactivity timeout

**Confirmed · Medium → Medium.** The buffered path uses a per-chunk timeout at `lib/src/http/default_http_adapter.dart:51–56`, but the streaming listener at lines 149–181 has no deadline after headers. Emit two chunks with consumer pauses and then stall the upstream. The baseline reached the external test deadline.

The streaming listener now emits a typed `TimeoutError` after inactivity while actively reading. The timeout pauses with the subscription. Cancellation releases owned transports even before subscription, and exceptions thrown by a receive callback terminate the stream. The regression at `test/http/transport_reliability_test.dart:103` passed, including upstream and listener cleanup. This is an inactivity limit. For intentionally quiet event streams configure a suitable timeout or heartbeat. Callers must consume or cancel each stream.

### FAC-014 — Default connection reuse

**Confirmed · Medium → Low.** The private client lifecycle at `lib/src/http/default_http_adapter.dart:17–38,87–108` isolates cancellation but closes the connection pool after each request. Two sequential loopback HTTP requests used different remote ports on the baseline. This is a performance cost for repeated requests.

The default adapter now shares one client until `close()`, uses per-request `http.Abortable` triggers, and cancels late response bodies. Explicit `clientFactory` retains per-request ownership. At `test/http/transport_reliability_test.dart:135` the same two requests reused a TCP connection after remediation. Lines 23 and 45 also verify redirect policy propagation, immediate stream cancellation and cleanup after late headers. Actual reuse depends on the client, server and connection state. Custom clients may ignore abort triggers, and retries cannot assume that cancellation stopped remote processing.

### FAC-015 — Confirmed · Medium → Medium

**Baseline.** `lib/src/interceptors/retry/retry_interceptor.dart:26-28,40-42` awaited an unconditional delay on both response and transport failures. Cancel during a ten-second retry delay and the caller still waits.

**Change.** The shared wait helper in `lib/src/interceptors/retry/retry_interceptor.dart:66-82` checks cancellation, wakes on the token listener, propagates the original CancelError and releases both timer and listener in a finally block.

**Verification.** Both response and error cases exceeded the two-second test deadline before remediation. All three tests in `test/interceptors/retry_cancellation_test.dart:9,53` pass, including successful retry cleanup. Tests verify a single send, no queue publication and no retained token listeners on cancellation.

**Residual risk.** Backoff cancellation cannot reverse an already accepted request. Interruption of active network I/O depends on the adapter.

### Additional finding — Cross-origin credentials, Confirmed (unrated → High)

- **Evidence and reproduction.** In `lib/src/client/api_client.dart:356–368,379–395` a different port in `baseUrlOverride` changed the destination while `lib/src/auth/auth_interceptor.dart:49–59` still attached the custom credential. `lib/src/http/default_http_adapter.dart:216–220` left redirects to transport defaults.
- **Remediation.** Check scheme, host and effective port before credential attachment and again after interception. Disable automatic redirects for recognized credential-bearing requests.
- **Verification.** Cross-port reproduction failed before the fix. `test/auth/session_safety_test.dart:106–148,200–214` passes for port and scheme changes, interceptor rewrites, same-origin credential handling and redirect policy.
- **Residual risk.** Custom adapters must honor `followRedirects`. Use a dedicated client per trusted origin. Do not put secrets into arbitrary headers, URLs or bodies and assume automatic recognition.

### Additional finding — URL logging, High

Baseline `lib/src/interceptors/logging/curl_logger.dart:43–48` and
`pretty_logger.dart:59,80,108` printed URL query values and transport errors.
Log a request with an encoded access_token key and inspect the sink.
Known secret parameters, userinfo and fragments are now hidden. Errors that
may carry URLs have reduced detail. The red-to-green test is
`test/interceptors/logging_test.dart:22–35`. Custom secrets, path data,
non-JSON content and free-form error messages remain application concerns.

### Additional finding — stalled cleanup, Medium

Baseline `lib/src/interceptors/interceptor_chain.dart:193` and
`lib/src/client/api_client.dart:289` waited for discarded bodies to finish.
An endless 503 stream stalled a retry. The shared discard helper cancels
the subscription immediately and tolerates cleanup errors. The regression
at `test/interceptors/chain_resource_safety_test.dart:52–72` reached its
deadline on upstream and passes after the change. Custom stream cancellation
must itself complete.

### Follow-up verification

Two further regression cases caught a cookie on an unbound mutation and an
X-Auth-Token response header during review. Both failed before the common
credential-header checks were applied and passed afterward. See
`test/offline/mutation_safety_test.dart:37` and
`test/interceptors/cache_security_test.dart:79–96`.
The process-exit check in `tool/replay_restart.dart` supplements the Hive
reopen and simulated mutation restart cases. It does not test power loss.
