# Agent notes

## Checks (the same ones CI runs)

```bash
flutter pub get                      # CI: `flutter pub upgrade` and `downgrade`
dart format --output=none --set-exit-if-changed bin lib test
flutter analyze
flutter test
dart run lakos -o /dev/null lib      # non-zero exit on an import cycle
(cd flutter_api_client_generator && flutter pub get \
  && dart format --output=none --set-exit-if-changed lib test \
  && flutter analyze && flutter test)
(cd example && flutter pub get && rm lib/*.g.dart \
  && dart run build_runner build \
  && git diff --exit-code -- lib && flutter test)
(cd test_fixes && flutter pub get && dart fix --compare-to-golden)
```

- CI runs this list on Flutter 3.44.5 (Dart 3.12) and on the latest stable,
  each at both the `flutter pub upgrade` and `flutter pub downgrade` ends.
- Both formatters must accept the code: the Dart 3.12 one (Flutter 3.44.5) and
  the current one. Where they disagree, change the code so both agree. The
  usual case is a call with a positional collection literal followed by a
  named argument: hoist the literal into a local variable.
- `test_fixes/` holds `.dart` / `.dart.expect` pairs for `lib/fix_data.yaml`.
  When you rename or remove a public symbol, add a transform and a pair, or
  say in `MIGRATION.md` why `dart fix` can't do it. The folder is excluded
  from the root analysis and from the published package.
- Upgrade/downgrade rewrite `example/pubspec.lock`; restore it before
  committing unless the change is on purpose. On macOS the example's
  `pub get` also edits `example/ios/Flutter/{Debug,Release}.xcconfig` and
  creates `example/ios/Podfile`: restore and delete those too, or the publish
  dry-run reports modified files.
- The example step deletes `lib/*.g.dart` before build_runner, so a builder
  that never loads fails the `git diff` instead of passing on the old files.

## Import direction under `lib/src`

A folder may import only folders to its left:

```
core ← http ← interceptors (and its sub-folders) ← auth ← client ← graphql, offline
spec → http only        gen → nothing        websocket → nothing
```

- `lib/flutter_api_client.dart` is the only public library. It exports from every
  folder; nothing under `lib/src` may import it.
- Shared types go in the lowest folder all their users can reach (usually `core/`).

## Things that are not obvious

- Both pubspecs must keep working on old and new dependencies: `build` spans two
  majors (`>=4.0.6 <6.0.0`) in `flutter_api_client_generator/pubspec.yaml`. After touching dependencies, run the checks under
  both `flutter pub upgrade` and `flutter pub downgrade`.
- The Flutter 3.44.5 CI cells are the older-SDK check. Do not use APIs or
  packages that need a newer Flutter (the example keeps `material.dart` for this).
- `example/lib/*.g.dart` are generated and checked in; CI fails if they drift.
- `doc/` is excluded from the published package (`.pubignore`).
- `flutter_api_client_generator/` is a second package (the build_runner
  builders), excluded from the root analysis and archive. It must not depend on
  `flutter_api_client`: it matches `ApiSpecEntry` by name, and its
  `generatedSpecGetter` must equal the one in `lib/src/gen/package_import.dart`.
  Publish it with `tool/publish_generator.sh`, not from its folder (the root
  `.pubignore` hides it there). Its builders auto-apply to dependents; the
  example has no `build.yaml` on purpose, so CI proves that path.

## Agent skills

### Issue tracker

Issues live in this repo's GitHub Issues, managed with the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

The five default labels: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.
