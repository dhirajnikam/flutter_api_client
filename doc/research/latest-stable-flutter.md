# What breaks on the latest stable Flutter?

Research for issue #32 (part of the 2.0.0 map, #25). Checked 2026-12-01.

Tags: **[verified: source]** = read from a primary source or seen in a command run;
**[inferred]** = reasoned from published constraints, not run.

## Answer

Nothing breaks. On Flutter 3.50.0 / Dart 3.14.0, every CI check passes at both the
`pub upgrade` and `pub downgrade` ends, for the package and the example. Nothing
forces a minimum above 3.44.5. The one real 2.0 topic is that Flutter 3.50
deprecates in-framework `material.dart` in favour of `package:material_ui`. The
example still analyzes clean on 3.50.0.

## Current stable

- **Flutter 3.50.1 / Dart 3.14.0, released 2026-11-20.** 3.50.0 (same Dart) came out
  2026-11-11. The previous line was 3.47.x (Dart 3.13), and 3.47.9 shipped 2026-10-29.
  CI's 3.44.5 (Dart 3.12.2) is from 2026-07-06.
  [verified: `storage.googleapis.com/flutter_infra_release/releases/releases_macos.json`,
  `current_release.stable` and the `releases[]` stable entries]
- Local toolchain: the global `flutter` is **3.50.0** (Dart 3.14.0, DevTools 2.61.0).
  fvm also has 3.32.5, 3.41.9, 3.47.6 and 3.50.0. 3.44.5 is not installed locally.
  [verified: `flutter --version`, `ls ~/fvm/versions`] The runs below used 3.50.0, not
  3.50.1. Both ship Dart 3.14.0, so the dependency resolution is the same, and a patch
  release should not break the framework API. [inferred]

## The CI checks on 3.50.0, at both ends

I ran AGENTS.md's check list (`format`, `analyze`, `test`, `lakos`, then in the example
`build_runner build`, a gen-drift diff, `analyze` and `test`). Each run used a clean
copy of `HEAD` (88502d4), one after `flutter pub upgrade` and one after
`flutter pub downgrade`, with the same `upgrade`/`downgrade` run in `example/`.

| Step | upgrade | downgrade |
|---|---|---|
| pub resolve (root + example) | ok | ok |
| `dart format --set-exit-if-changed` | ok | ok |
| `flutter analyze` (root) | No issues | No issues |
| `flutter test` (root) | pass | pass |
| `dart run lakos` | ok | ok |
| example `build_runner build` | ok, 3 outputs | ok, 3 outputs |
| example `*.g.dart` drift | none | none |
| example `flutter analyze` | No issues | No issues |
| example `flutter test` | 6 pass | 6 pass |

[verified: local runs, exit code 0 at every step]

### Resolved versions

| Package | Range in pubspec | upgrade | downgrade |
|---|---|---|---|
| build | `>=4.0.6 <6.0.0` | 5.0.0 | 4.0.6 |
| build_config | `^1.3.0` | 1.4.0 | 1.3.0 |
| build_runner (dev) | `^2.15.0` | 2.17.1 | 2.15.0 |
| source_gen | `^4.2.3` | 4.3.1 | 4.2.3 |
| analyzer (transitive) | n/a | 14.7.0 | 8.1.1 |
| glob | `^2.1.1` | 2.2.0 | 2.1.3 at the root, 2.1.1 in the example |
| file (transitive) | n/a | 7.0.1 | 6.1.3 |
| hive | `^2.2.3` | 2.2.3 | 2.2.3 |
| http | `^1.6.0` | 1.6.0 | 1.6.0 |
| web_socket_channel | `>=2.4.0 <4.0.0` | 3.0.3 | 2.4.0 |
| workmanager (example) | `^0.10.10` | 0.10.10 | 0.10.10 |
| connectivity_plus (example) | `^7.3.2` | 7.3.2 | 7.3.2 |
| path_provider (example) | `^2.1.6` | 2.1.6 | 2.1.6 |

[verified: the `pubspec.lock` files from the runs above]

### Warnings seen (none of them fail)

- At both ends, `build_runner` prints
  `W These options have been removed and were ignored: --delete-conflicting-outputs`.
  CI and AGENTS.md still pass the flag. The build_runner changelog says 2.3.0 made the
  `-d` behaviour the default ("always delete files as if `-d` was passed"). 2.16.0 also
  added `--only-check`, which fails the build if the generated output would change.
  [verified: run log; pub.dev/packages/build_runner/changelog]
- At the downgrade end only:
  `W SDK language version 3.14.0 is newer than analyzer language version 3.10.0`.
  analyzer 8.1.1 still parses the example. Its floor is old, not broken.
  [verified: run log]

## Published constraints that matter (pub.dev API)

| Package@version | environment | Note |
|---|---|---|
| build 4.0.6 | sdk ^3.7.0 | analyzer `>=8.0.0 <14.0.0` |
| build 4.0.8 to 4.0.11, 4.1.0 | sdk ^3.11.0 | |
| build 5.0.0 (2026-10-14) | sdk ^3.11.0 | analyzer `>=13.3.0 <15.0.0` |
| build_runner 2.17.1 (2026-10-14) | sdk ^3.11.0 | requires build 5.0.0 ("the retracted 4.1.0 republished as a major") |
| source_gen 4.2.3 | sdk ^3.9.0 | build `<5.0.0` |
| source_gen 4.3.1 | sdk ^3.11.0 | latest |
| analyzer 14.7.0 | sdk ^3.13.0 | needs Flutter 3.47 or later, so 3.44.5 resolves an older analyzer [inferred] |
| hive 2.2.3 (2022-06-30) | sdk `>=2.12.0 <3.0.0` | latest; not discontinued; tagged `is:dart3-compatible` |
| web_socket_channel 3.0.3 | sdk ^3.3.0 | latest |
| http 1.6.0 | sdk ^3.4.0 | latest |
| workmanager 0.10.10 | sdk >=3.5.0, flutter >=3.38.0 | latest; 0.10.0 raised the minimum Flutter to 3.38 |
| path_provider 2.1.6 | sdk ^3.10.0, flutter >=3.38.0 | latest |
| material_ui 1.0.0 to 1.3.0 | sdk ^3.12.0, flutter >=3.44.0 | |
| material_ui 1.4.0 to 1.12.0 | sdk ^3.13.0, flutter >=3.47.0 | |

[verified: `https://pub.dev/api/packages/<name>` and `/versions/<v>`]

From these: build 5 needs Dart 3.11, and 3.44.5 has Dart 3.12.2, so the upper end of
the `build` range still resolves on CI's SDK. Nothing in the current ranges needs a
Dart above 3.12.2. [inferred from the constraints; CI on 3.44.5 is the run that checks
this]

## Deprecations and breaking changes since 3.44

**Flutter 3.47** breaking changes: OpenGL ES render-to-texture orientation, the iOS and
Android semantics header and headingLevel, and the removal of `describeEnum`. None of
these touch this package. `grep describeEnum` finds nothing.
[verified: docs.flutter.dev/release/breaking-changes; grep of lib, test, bin and example]

**Flutter 3.50** breaking changes: `DropdownButtonFormField` `enabled`, the move to
standalone `material_ui` and `cupertino_ui`, Android engine flags in release builds,
soft hyphens, Android `Intent` verification, web `viewport-fit=cover` `SafeArea`, and
`WidgetSpan` RTL order. Only the material change touches us, and only in the example.
[verified: docs.flutter.dev/release/breaking-changes]

### Material decoupling (example only)

- "Contributions to Material and Cupertino packages inside the core SDK were frozen
  starting in Flutter 3.44." "The in-framework design libraries are formally deprecated
  in Flutter 3.50." The page gives no removal date. The migration is
  `dart fix --apply --code=migrate_design_widgets`, or switching the import to
  `package:material_ui/material_ui.dart`. Importing both gives `ambiguous_import`.
  Package authors should "Treat this migration as a major version bump for your package."
  [verified: docs.flutter.dev/release/breaking-changes/material-ui-and-cupertino-ui]
- The library (`lib/`) imports no Flutter UI. Only `example/lib/main.dart` imports
  `package:flutter/material.dart`. [verified: grep]
- On 3.50.0, `flutter analyze` on the example reports **No issues**, so the deprecation
  does not show up as a diagnostic yet. [verified: run above]
- `material_ui` 1.0.0 to 1.3.0 accept Flutter >=3.44.0, so the example could migrate
  without raising the 3.44.5 floor. The resolver would cap it at 1.3.0 there.
  [verified: pub.dev constraints. Not run on 3.44.5, and not checked whether 1.3.0 works
  alongside 3.44's in-framework material: inferred]

### Dart 3.13 and 3.14

- Dart 3.14: `dart:isolate` sync APIs unshipped, `dart:typed_data` SIMD `toString`,
  macOS `posix_spawn` PATH resolution, `dart:mirrors` deprecated, a `@JS` constructor
  error, and dart2wasm `dart.library.isolate` now false. Dart 3.13: primary constructors
  (language 3.13), a type-promotion soundness fix, `NetworkInterface.addresses` type,
  `InternetAddress.lookup` stricter, and microsecond file timestamps.
  [verified: dart.dev/changelog]
- None of these are used here. There is no `dart:mirrors`, `runSync`, `NetworkInterface`,
  `dart:html` or `dart:js`. The 3.13 language changes only apply to code that opts into
  language 3.13, and `pubspec.yaml` is at `sdk: ^3.0.0`.
  [verified: grep; inferred for the language-version part]
- dart.dev lists nothing for `dart:io` `WebSocket` or `HttpClient` in 3.13 or 3.14, and
  the Flutter 3.47 and 3.50 notes list no networking deprecations.
  [verified: dart.dev/changelog, docs.flutter.dev/release/breaking-changes]

## Per-dependency notes

- **build / build_config / build_runner / source_gen.** Both ends work on 3.50. Upgrade
  lands on the build 5 line, and downgrade still lands on build 4.0.6 with analyzer 8.1.1.
  The two-major `build` range from AGENTS.md is still needed and still works. build 4.1.0
  is retracted, and build_runner 2.17.1 now requires build 5.0.0.
- **glob.** The `^2.1.1` floor is fine. The root downgrade picked 2.1.3 rather than
  2.1.1. The cause is not investigated [inferred: a transitive constraint]. Either way it
  compiles, using file 6.1.3.
- **hive 2.2.3.** It still resolves and its tests pass on Dart 3.14. Its last release was
  2022-06-30, and its SDK bound `<3.0.0` is only accepted because Dart 3 still takes
  2.12+ lower bounds. That is a maintenance risk rather than a breakage. `hive_ce` 2.24.0
  (2026-11-19, sdk ^3.4.0) is the maintained fork. [verified: pub.dev API; replacing it
  is an open question]
- **web_socket_channel.** 2.4.0 and 3.0.3 both pass. 3.0.3 (2025-04) is still the latest.
- **http.** 1.6.0 is the latest, so both ends resolve the same version.
- **workmanager 0.10.10.** This is the latest. Its 0.10.x changelog has only Android 16
  and AGP 9 fixes, with no new Flutter minimum after 0.10.0 (Flutter 3.38).
  [verified: pub.dev/packages/workmanager/changelog]

## Anything forcing a minimum above 3.44.5?

No. Every range resolves on Dart 3.12.2, because the highest dependency floor is Dart
^3.11 (build 5, build_runner 2.17, source_gen 4.3) and Flutter >=3.38 (workmanager,
path_provider). [inferred from the constraints above; CI on 3.44.5 is the check]

Two things would raise the minimum to 3.47 / Dart 3.13 if 2.0 chose them:

- `material_ui` >=1.4.0 in the example
- language-3.13 features such as primary constructors

## Loose ends for the 2.0 spec

1. Migrate the example to `material_ui` in 2.0, or keep `material.dart` until Flutter
   removes it? Migrating costs nothing today, since `material_ui` 1.0 to 1.3 still allow
   3.44.
2. The root `environment: sdk: ^3.0.0` is lower than what the dependencies need. The
   effective floor is Dart 3.9 at the downgrade end (source_gen 4.2.3). Should 2.0 state
   the real floor (`^3.9.0`, or `^3.12.0` to match CI)?
3. Remove `--delete-conflicting-outputs` from CI and AGENTS.md, since it now prints a
   warning? Should CI use `build_runner build --only-check` instead of `git diff`?
4. Keep `hive` 2.2.3, which has had no release since 2022, or move to `hive_ce`? Moving
   would be breaking for users who pass their own `Box`.
5. Should CI move off 3.44.5? It is now two stable lines behind. A second job on latest
   stable would cover this question automatically.
