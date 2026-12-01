# Can `dart fix` migrate 2.0 automatically?

Research for issue #33 (part of the 2.0.0 spec, #25). Researched 2026-12-01.

Each claim is tagged **[verified: source]** or **[inferred]**.

Sources:

- **SPEC**: the data-driven fixes reference, `docs/contributing/Data-driven-Fixes.md` in flutter/flutter
  (<https://github.com/flutter/flutter/blob/master/docs/contributing/Data-driven-Fixes.md>; `https://dart.dev/go/data-driven-fixes` points here).
- **PARSER**: `pkg/analysis_server/lib/src/services/correction/fix/data_driven/transform_set_parser.dart` in dart-lang/sdk,
  read at tag `3.12.2` (<https://github.com/dart-lang/sdk/blob/3.12.2/pkg/analysis_server/lib/src/services/correction/fix/data_driven/transform_set_parser.dart>), with `3.13.0`, `3.14.0` and `main` for comparison.
- **MANAGER**: `.../data_driven/transform_set_manager.dart`, same directory, tags `3.12.2` and `main`.
- **TRIGGERS**: `pkg/analysis_server/lib/src/services/correction/fix_internal.dart` (main), which lists the diagnostics that run the `DataDriven` fix
  (<https://github.com/dart-lang/sdk/blob/main/pkg/analysis_server/lib/src/services/correction/fix_internal.dart>).
- **DARTDEV**: `pkg/dartdev/lib/src/commands/fix.dart` at `3.12.2` (the `--compare-to-golden` flag).
- **GO_ROUTER**: flutter/packages `packages/go_router/lib/fix_data.yaml` and `packages/go_router/test_fixes/`, plus
  `script/tool/lib/src/test_dart_fixes_command.dart` (their CI).
- **FLUTTER**: flutter/flutter `packages/flutter/lib/fix_data/`, `packages/flutter/test_fixes/README.md`,
  `packages/flutter/analysis_options.yaml`, `dev/bots/suite_runners/run_framework_tests.dart`.
- **RELEASES**: <https://storage.googleapis.com/flutter_infra_release/releases/releases_macos.json>.

## Answer

Yes, mostly, for renames and signature changes. `fix_data.yaml` can rename things, swap one
element for another, and add, remove or rename parameters, including moving an argument's
value into a new parameter. It cannot express deletions that have no replacement, behaviour
changes, return-type changes, or new members that implementers must add. Those go in the
written migration guide. Packages test fix data with `dart fix --compare-to-golden` over a
`test_fixes/` folder of `.dart` and `.dart.expect` pairs.

## How it works (the mechanics that shape everything else)

- The file is `lib/fix_data.yaml`. Since `fix_data` folder support landed, any `*.yaml` under
  `lib/fix_data/` is loaded too (searched recursively). Both work on Dart 3.12.2.
  **[verified: MANAGER at 3.12.2, `dataFileName` / `dataFolderName`]**
- The consumer's analyzer loads fix data from **every package the consumer's code can see**,
  not just Flutter. Note that SPEC says the feature "is not supported for other package
  authors". That is a support statement, not a technical limit: go_router, a pub package,
  ships `lib/fix_data.yaml`. **[verified: MANAGER `forLibrary` → `packagesAvailableTo`; GO_ROUTER]**
- A transform fires only where a **diagnostic** already exists at the reference: undefined
  name/member/class/constructor/named parameter, wrong argument count, missing required
  argument, `invalid_override`, `override_on_non_overriding_member` (method), `uri_does_not_exist`,
  wrong number of type arguments, `argument_type_not_assignable`, and `deprecated_member_use`
  (plus `deprecated_export_use`). **[verified: TRIGGERS]**
  - The deprecated element **does not have to still exist**. Deleting it causes "undefined"
    errors, and those trigger the fix too. Keeping it `@Deprecated` in 1.x lets IDE quick fixes
    work before the upgrade. **[verified: SPEC Overview and Examples]**
  - Corollary: if a change causes no diagnostic at the use site (for example, same signature
    but different behaviour), no fix can run. **[inferred from TRIGGERS]**
- The fix runs under the **consumer's** SDK, against the fix data in the version of our package
  they have resolved. The file format version is `1` on every SDK checked
  (`currentVersion = 1`). **[verified: PARSER]**
- An invalid or unknown transform is dropped on its own: `_translateList` skips entries that
  fail to translate. Only a broken top-level structure (bad YAML, bad `version`, missing
  `transforms`) drops the whole file. **[verified: PARSER `_translateList`, `_translateTransformSet`]**

## What `fix_data.yaml` can express

Element kinds that can be targeted: `class`, `constant` (enum value), `constructor` (`''` = unnamed),
`enum`, `extension`, `extensionType`, `field`, `function`, `getter`, `method`, `mixin`, `setter`,
`typedef`, `variable`. Containers: `inClass`, `inEnum`, `inExtension`, `inExtensionType`, `inMixin`.
**[verified: SPEC "element"; PARSER keys at 3.12.2 (adds `extensionType`/`inExtensionType`)]**

| 2.0 change | Change kind | Notes |
|---|---|---|
| Rename class, method, field, getter, constructor, enum value… | `rename` | Same library, same kind, same container only. Also renames the user's **overrides**. **[verified: SPEC rename / Rename a method]** |
| Rename a named parameter | `renameParameter` | At call sites and in overrides. **[verified: SPEC]** |
| Add a parameter | `addParameter` (`index`, `name`, `style`, `argumentValue`, `defaultValue`) | Adds it to overrides too. `argumentValue` is a code template. `requiredIf` adds an optional named argument only when a condition holds. **[verified: SPEC]** |
| Remove a parameter | `removeParameter` (`index` or `name`) | Removes the argument at call sites and the parameter in overrides. **[verified: SPEC]** |
| Positional → named, wrap a value in a new type (`x` → `Foo(x)`) | `addParameter` + `removeParameter` + `fragment` variable (`arguments[0]`, `arguments[name]`) | Flutter's `textScaleFactor` → `textScaler: TextScaler.linear(...)` does exactly this. **[verified: FLUTTER `fix_painting.yaml`]** |
| Parameter made non-nullable | `changeParameterType` with `nullability: non_null` (+ optional `argumentValue`) | `non_null` is the only supported type change. **[verified: SPEC]** |
| Add a type parameter | `addTypeParameter` | **[verified: SPEC]** |
| Replace an element with a different one | `replacedBy` with `newElement` | Constructor → constructor (even in another class); static method or top-level function → each other; getter/field/variable/constant → each other; setter → setter; getter ↔ zero-arg method. Supports `replaceTarget` and `arguments`, which SPEC does not document. **[verified: SPEC replacedBy; PARSER `compatibleReplacementTypes`, `_translateReplacedByChange`]** |
| Different migrations depending on the call site | `oneOf` with `if` conditions over variables; `bulkApply: false` to keep it IDE-only | **[verified: SPEC transform / conditional change]** |
| Need an import for new code | `import` variable kind (`uris`, `name`) adds the import if missing | **[verified: SPEC import]** |
| Library moved (old import URI → new) | transform with `library:` + `replacedBy` `newLibrary` | **Dart ≥ 3.13.0 only.** It is not in the 3.12.2 parser, so Flutter 3.44.5 users (see below) do not get it. **[verified: PARSER at 3.12.2 has no `newLibrary`; 3.13.0/3.14.0/main do]** |

Workaround used in the wild: go_router uses `rename` with `newName: 'uri.toString()'` to
turn a removed field into an expression. This works because `rename` replaces text, but it
is outside the spec. **[verified: GO_ROUTER fix_data.yaml; "works because" is inferred]**

## What it cannot express (these go in the migration guide)

- **A deletion with no replacement**. There is no "remove member/class" change kind, and no
  kind that deletes a call statement. **[verified: SPEC change kinds list; PARSER kinds]**
- **Behaviour or semantic changes** with an unchanged signature (new defaults, different
  error/retry semantics, ordering). There is no diagnostic, so there is no trigger.
  **[inferred from TRIGGERS]**
- **New members that implementers must add** (an abstract member added to an interface users
  implement or extend). No change kind generates a method body. **[inferred from SPEC change kinds]**
- **A member removed from an interface users implement.** The `@override` on their
  implementation triggers `override_on_non_overriding_member`, which runs DataDriven. So a
  `rename` can move their override to the new name, but nothing can delete it.
  **[verified: TRIGGERS; "cannot delete" inferred from the change kinds]**
- **Return-type changes**, and any parameter type change other than "now non-null".
  **[verified: SPEC changeParameterType "non_null is the only type change"]**
- **Class modifiers** (`final`/`sealed`/`base`/`interface`), mixin ↔ class, or a change of
  element kind through `rename`. **[verified: SPEC rename constraints; modifiers inferred]**
- **Moving a member to another container, or to another library's URIs, with correct imports**.
  `replacedBy` "doesn't allow the list of URIs for the new element to be different… might not
  correctly update the imports". **[verified: SPEC replacedBy limitations]** For this package
  that mostly doesn't matter: `lib/flutter_api_client.dart` is the only public library and
  exports everything, so moving a type between `lib/src` folders is invisible to users.
  **[verified: AGENTS.md; impact inferred]**
- **Instance member ↔ static member, or final ↔ non-final.** The tool can't detect these,
  so specifying them "might produce invalid changes". **[verified: SPEC replacedBy]**
- **`const` constructor → non-`const` constructor** through `replacedBy`. **[verified: SPEC]**
- **Library import moves** for users on Dart < 3.13 (see table). **[verified: PARSER]**
- **Users who imported `package:flutter_api_client/src/...` directly.** Fix data `uris` name
  public libraries. **[inferred from SPEC "uris … public library"]**

## SDK compatibility

- Flutter 3.44.5 (the repo's CI floor, AGENTS.md) ships **Dart 3.12.2**. **[verified: RELEASES]**
- At Dart 3.12.2 every change kind above is supported except library `replacedBy`/`newLibrary`:
  rename, renameParameter, addParameter, removeParameter, addTypeParameter,
  changeParameterType, element replacedBy, plus fragment/import variables, `oneOf`, `bulkApply`
  and the `lib/fix_data/` folder. **[verified: PARSER and MANAGER at 3.12.2]**
- The package pubspec allows `sdk: ^3.0.0`. Before dart-lang/sdk#52233 ("dart fix doesn't
  work on pub dev package", closed 2024-02-07), fixes from pub-cache packages could fail to
  match. go_router's workaround is to list both the short and the full URI in `uris`
  (`['go_router.dart', 'package:go_router/go_router.dart']`). Do the same so that older SDKs
  also work. **[verified: issue state via GitHub, GO_ROUTER; SDK version of the fix inferred ≈ Dart 3.4]**
- Fix data is ignored outright on SDKs too old to understand it. No user code breaks because of it. **[inferred]**

## How packages test it

- Folder `test_fixes/` (by convention) holds `foo.dart` files that use the **old** API and
  `foo.dart.expect` goldens with the migrated code. Running `dart fix --compare-to-golden` in
  that folder applies fixes in memory and diffs the result against the goldens. It fails if a
  `.dart` file has no `.expect`. **[verified: SPEC Testing; DARTDEV at 3.12.2, flag is hidden from `--help`]**
- `test_fixes/` must be a resolvable package that depends on ours.
  - flutter/flutter runs it in place (`packages/flutter/test_fixes` is inside the package).
    **[verified: FLUTTER run_framework_tests.dart `runFixTests`]**
  - flutter/packages copies `test_fixes/` to a temp dir, writes a `pubspec.yaml` with a
    `path:` dependency on the package, runs `pub get`, then `dart fix --compare-to-golden`.
    **[verified: GO_ROUTER test_dart_fixes_command.dart]**
- `test_fixes/` deliberately contains code that doesn't compile, so the package's analysis must
  exclude it (Flutter: `analyzer: exclude: - "test_fixes/**"`). It also ships its own
  near-empty `analysis_options.yaml` so that parent options don't affect it.
  **[verified: FLUTTER packages/flutter/analysis_options.yaml; GO_ROUTER test_fixes/analysis_options.yaml]**
- The dart-lang/sdk CI runs Flutter's `test_fixes` so that format changes don't break Flutter.
  Our package gets no such protection. **[verified: FLUTTER test_fixes/README.md]**

## Implications for this repo (inferred)

- Add `test_fixes/` with its own `analysis_options.yaml`, exclude it in the root
  `analysis_options.yaml`, and add a CI step: `(cd test_fixes && flutter pub get && dart fix --compare-to-golden)`.
  It needs a `pubspec.yaml` with `path: ..`. `test_fixes` is outside `lib`, so `.pubignore`
  should list it (or accept that it ships).
- CI on Flutter 3.44.5 (Dart 3.12.2) exercises the oldest-supported parser. Run the golden test
  there **and** on the latest stable.
- Shipping the data in **1.x** (with the old APIs `@Deprecated`) gives users IDE quick fixes
  before they bump. Shipping it in 2.0.0 makes `dart fix --apply` work after the bump, because
  the "undefined" diagnostics trigger it.
