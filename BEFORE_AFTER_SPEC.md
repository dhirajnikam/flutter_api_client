# HTTP and offline reliability specification

Baseline `ad888bc822a54283f953845b781028a52dd45ef2` (1.12.0).
Scope covers the bundled client, interceptors and stores. See the
[audit](INDEPENDENT_AUDIT_REPORT.md) for reproduction and source references,
[verification](REMEDIATION_REPORT.md) for executed checks and
[migration guide](MIGRATION.md) for application changes.

## Observable behavior

| ID | Before | Now | Application contract | Regression under test/ |
|---|---|---|---|---|
| FAC-001 | A queued request could attach the next user's token. | Capture binds a generation, replay filters by owner, dispatch rechecks it. A mismatch leaves the record pending. | Persist a non-secret, unique login generation across restarts. Rotate it on account, login or tenant change. | offline/recovery_test.dart |
| FAC-002 | Replacing an attempt removed the only copy before insertion. | Recoverable stores replace by ID. On failed replacement the previous attempt remains. | Custom stores must provide atomic replacement and serialize independent workers. | offline/recovery_test.dart |
| FAC-003 | The offline layer could replay an unkeyed POST after a lost acknowledgement. A queue entry could appear during retry. | Capture runs after ordinary recovery. Unkeyed creates and patches require a proven pre-send failure by default. | Supply one stable key before the first attempt, enforce it server-side and reconcile uncertain results. | offline/ambiguous_write_test.dart, integration/loopback_reliability_test.dart |
| FAC-004 | Old reads could overwrite new tokens. Delayed logout could erase the next login. | Cold reads check state after awaiting. Clear masks both tokens immediately and queues delegate work in order. | Share one wrapper. Handle failed clears and background write errors. | auth/session_safety_test.dart |
| FAC-005 | A 401 could retry under another user's newly installed token. | Retry checks session and token. External token rotation requires a matching generation. | Fence refresh writes in the app. Return success only after the replacement is readable. | auth/session_safety_test.dart |
| FAC-006 | Removing a dead letter before notifying a listener could lose all recovery data. | Built-in stores archive by ID. Hive persists across restart. At-most-once work moves there before sending. | Reconcile archive while idle. An archived call may have succeeded remotely. | offline/recovery_test.dart |
| FAC-007 | Failed enqueue left a local optimistic edit and pending closure. | Failed persistence releases registration and invokes supplied rollback. A new queue-first callback supports transactional writes. | Commit local state and request in the same database transaction. Restore pending state by ID. | offline/mutation_safety_test.dart |
| FAC-008 | First 429 or 503 ended replay immediately. | At-least-once replay consumes an attempt and retains work until exhaustion. | Schedule another pass with server rate limits. At-most-once ambiguity requires review. | offline/recovery_test.dart |
| FAC-009 | Raw credential values appeared in cache identities and some offline payloads. | Identity digests URL, generation and headers. Capture strips known credential headers and rejects recognized secret or opaque payloads. | Clear old caches. Paths remain visible. Encrypt stores, restrict endpoints and classify custom secrets. | interceptors/cache_security_test.dart, offline/mutation_safety_test.dart |
| FAC-010 | Default query encoding and omitted bodies allowed different requests to share a result. | Use configured encoder. Body and multipart requests bypass sharing. Cache-only misses stay local. | Use deterministic encoding. Put request transformations before cache and dedup. | interceptors/cache_security_test.dart |
| FAC-011 | Documented foreground revalidation blocked stale reads. | Eligible stale positive-TTL buffered GETs return immediately with one best-effort refresh per identity. | Zero TTL and standalone use remain foreground. Origin expiry overrides offline fallback. | interceptors/cache_security_test.dart |
| FAC-012 | Progress reached completion before a client read the body. | Count transport-consumed bytes, including multipart boundaries. | Wait for the HTTP response to indicate server success. | http/transport_reliability_test.dart |
| FAC-013 | Streams could stall indefinitely after headers. | Active reads have a per-gap timeout. Consumer pauses suspend it. | Set suitable heartbeat and timeout values. Consume or cancel every stream. | http/transport_reliability_test.dart, integration/loopback_reliability_test.dart |
| FAC-014 | Each default request opened its own HTTP client. | A pool lives until close. A factory still selects per-request clients. | Close the client at end of use. Inject transports with abort support. | http/transport_reliability_test.dart, integration/loopback_reliability_test.dart |
| FAC-015 | Cancellation waited for backoff to expire. | Cancellation ends the delay and releases timer and listener. | Cancellation cannot reverse a completed server operation. | interceptors/retry_cancellation_test.dart |

## Delivery state transitions

| Event | Automatic outcome |
|---|---|
| Authenticated client without an owner, multipart, recognized secret or unsupported body | No automatic capture. Treat only a successful enqueue notification as evidence of queueing. |
| PUT, DELETE or nonblank Idempotency-Key with transient failure | Default to at-least-once when otherwise eligible. A caller can explicitly override the policy. |
| Unkeyed POST or PATCH with timeout or unknown delivery on first attempt | Return failure without capturing a second send. A local rollback has no effect on remote state. |
| Eligible pre-send failure | Retain pending without consuming an attempt. Optional neverSentMaxAge limits retention. |
| Owner mismatch or legacy unkeyed POST/PATCH requiring reconciliation | Skip automatically. Inspect the full store separately from eligible pendingCount. |
| Successful replay | Acknowledge by ID. If acknowledgement fails, reconcile using the operation key. |
| At-most-once send interrupted in Hive | Inspect deadLetters after restart. Avoid blind resubmission. |
| Terminal rejection or exhausted replay budget | Archive with recoverable stores. Legacy implementations have weaker recovery. |

## Other changes

- Known credentials on cross-origin overrides are blocked with CancelError. Credential-bearing requests disable automatic redirects on the default adapter. Use a dedicated client per trusted origin.
- Restrictive cache directives, cookies in responses and Vary wildcard prevent reuse. The application cache implements a subset of HTTP caching.
- Loggers mask known query credentials and discard URL fragments. PrettyLogger limits error details when URLs may contain credentials. Arbitrary payloads, paths and custom secrets still need application redaction.
- Discarded streams are cancelled to avoid waiting for an endless body. Automatic sync reports storage and connectivity errors via onError.
- No client-only promise of exactly-once delivery, distributed locking, durable in-memory state or server rollback is made.
