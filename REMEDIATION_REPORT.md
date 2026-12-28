# Remediation and verification

Reviewed upstream `ad888bc822a54283f953845b781028a52dd45ef2`.
The [audit](INDEPENDENT_AUDIT_REPORT.md) records original severity, assessment,
root causes, source locations, reproduction, implementation and residual risk.
The [before/after specification](BEFORE_AFTER_SPEC.md) maps all 15 items to
behavior and regression tests. All listed regressions passed in the final
root run. No dependencies, generated example files or workflow changes.

## Disposition

| IDs | Implemented changes | Boundary |
|---|---|---|
| 001, 004, 005 | Capture login generation, check at dispatch and replay, fence token reads and serialize clear. Block cross-origin credentials. | Applications rotate generations, fence refresh writes and handle failed persistence. |
| 002, 006, 008 | Replace attempts by ID, preserve recoverable failures, reserve before at-most-once sends and budget 429/503. | Hive persists. Memory is volatile. Custom stores, cross-process exclusion, archive retention and backoff schedules belong to integrators. |
| 003, 015 | Defer offline capture until recovery finishes. Avoid ambiguous unkeyed replay. Interrupt backoff. | A server must enforce operation keys. Reconcile uncertain results. |
| 007 | Compensate failed enqueue, release rollback and provide enqueueAtomically. | Application transaction required for atomic local changes and outbox. Existing callbacks cannot provide crash atomicity. |
| 009, 010, 011 | Filter credentials, digest identities, bypass unsafe sharing, honor restrictive directives and refresh eligible stale GETs asynchronously. | Clear old cache, encrypt sensitive data and classify custom fields. No full HTTP cache implementation. |
| 012, 013, 014 | Count consumed bytes, abort discarded bodies, apply idle timeout and reuse the default HTTP client. | Progress does not establish receipt. Adapter support and server behavior matter. |

## Local verification

macOS arm64, Flutter 3.50.0 stable, Dart 3.14.0. CI pins Flutter 3.44.5.
Remote Actions status is tracked on the pull request separately.

| Check | Result |
|---|---|
| flutter pub get | Passed, including example dependencies |
| dart format --output=none --set-exit-if-changed lib test tool | 132 files, no drift |
| flutter analyze | No issues |
| flutter test | 630 passed |
| flutter test --coverage | Same 630 passed, 2,988 of 3,168 LCOV line entries hit (94.32%) |
| dart run lakos -o /dev/null lib | Passed |
| Example build_runner build --delete-conflicting-outputs and git diff --exit-code -- lib | No generated changes. Installed builder warned the flag is obsolete and ignored it. |
| Example flutter test | 6 passed |
| flutter test --platform chrome | 38 passed across session_safety, retry_cancellation, ambiguous_write, cache_security and mutation_safety. Browser logged a lifecycle channel warning. |
| Example flutter build apk --debug | Passed. workmanager_android emits a Kotlin Gradle plugin migration warning. |
| Example flutter build ios --simulator --debug | Passed. Example lacks App Store build name and number. |
| Dart JS compilation and Node smoke | Constructed and closed a client in a JavaScript build. Chrome exercised the final credential changes. |
| dart run tool/replay_restart.dart | Child exited inside POST transport without closing Hive. Parent reopened the store and verified archived POST and pending PUT. |
| dart run tool/jsonplaceholder_smoke.dart | 9 passed against https://jsonplaceholder.typicode.com using synthetic data without credentials |

Counts overlap across platforms and coverage. They are not additive.
The live script checks typed JSON and content type, filtered collections,
nested streaming GET, POST 201 with progress, PUT, PATCH, DELETE, HTTP 404
and a subsequent read confirming simulated writes. The public test service
does not establish durable creation or idempotency.

The four VM loopback tests in `test/integration/loopback_reliability_test.dart`
exercise disconnect after accepting POST, login change during 401, two 503
attempts on one connection and inactivity after a first stream chunk.
Fault-injected tests cover write failure, corrupt Hive keys, cancellation,
coalescing, stale identity, retry exhaustion and concurrent replayers.
Fixtures representing pre-send failures now explicitly use sent=false.
Lost responses have separate tests. The demo opts into duplicate-tolerant
delivery for simulated writes.

## Maintainer review

Review the [migration steps](MIGRATION.md) before release. No signed mobile
build, physical device, app-specific transaction, production backend, power
loss, simultaneous multi-process Hive access or browser network redirect was
validated. Choose a release version appropriate for changed defaults and
concrete implementers. No package publication or merge is part of this change.
