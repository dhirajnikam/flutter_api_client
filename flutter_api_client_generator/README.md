# flutter_api_client_generator

build_runner builders for [`flutter_api_client`](https://pub.dev/packages/flutter_api_client)'s
spec tooling. They live here, not in `flutter_api_client`, so an app that only
uses the runtime client gets no `build`, `source_gen` or `analyzer` in its
dependencies.

Both builders apply automatically to the package that depends on this one; no
`build.yaml` is needed.

- `api_spec_builder` writes the `$generatedSpec` accessor next to the variable
  annotated with `@ApiSpecEntry()`. `dart run flutter_api_client:gen` finds
  your spec through it.
- `api_spec_test_builder` writes a `<file>.test.g.dart` smoke test for the spec.

## Use


```yaml
# pubspec.yaml
dependencies:
  flutter_api_client: ^2.0.0-dev.3 # ^2.0.0 once 2.0.0 is out

dev_dependencies:
  build_runner: ^2.15.0
  flutter_api_client_generator: ^2.0.0-dev.3 # ^2.0.0 once 2.0.0 is out
```

Needs `flutter_api_client` 2.0.0-dev.2 or later: next to an older client the
two sets of builders collide and build_runner stops. It needs `source_gen` 4, so
it cannot share an app with `hive_generator` 2.x; `hive_ce_generator` works.

To skip the test scaffold, turn its builder off in `build.yaml`:

```yaml
targets:
  $default:
    builders:
      flutter_api_client_generator|api_spec_test_builder:
        enabled: false
```

```dart
// lib/my_api.dart
import 'package:flutter_api_client/flutter_api_client.dart';
part 'my_api.g.dart';

@ApiSpecEntry()
final myApi =
    ApiSpec(
      title: 'My API',
      version: '1.0.0',
      baseUrl: 'https://api.example.com',
    )..group('Users', (g) {
      g.endpoint(
        'GET /users',
        responses: [
          ResponseExample.ok({'users': []}),
        ],
      );
    });
```

```sh
dart run build_runner build
dart run flutter_api_client:gen
```

See the [`flutter_api_client` README](https://github.com/dhirajnikam/flutter_api_client#spec-driven-endpoints)
for the spec API and the `gen` CLI.

## Maintainers

Publish with `tool/publish_generator.sh` from the repository root, not from
this folder: the root `.pubignore` hides this package when published in place.
See `CONTRIBUTING.md`, "Releasing".
