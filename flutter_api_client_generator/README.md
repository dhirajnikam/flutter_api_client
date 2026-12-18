# flutter_api_client_generator

build_runner builders for [`flutter_api_client`](https://pub.dev/packages/flutter_api_client)'s
spec tooling. They live here, not in `flutter_api_client`, so an app that only
uses the runtime client gets no `build`, `source_gen` or `analyzer` in its
dependencies.

- `api_spec_builder` writes the `$generatedSpec` accessor next to the variable
  annotated with `@ApiSpecEntry()`. `dart run flutter_api_client:gen` finds
  your spec through it.
- `api_spec_test_builder` writes a `<file>.test.g.dart` smoke test for the spec.

## Use

Until 2.0.0 is out, use `^2.0.0-dev.2` for both packages.

```yaml
# pubspec.yaml
dependencies:
  flutter_api_client: ^2.0.0

dev_dependencies:
  build_runner: ^2.15.0
  flutter_api_client_generator: ^2.0.0
```

The builders do not auto-apply. Enable them in `build.yaml`:

```yaml
targets:
  $default:
    builders:
      flutter_api_client_generator|api_spec_builder:
        enabled: true
      flutter_api_client_generator|api_spec_test_builder:
        enabled: true
```

```dart
// lib/my_api.dart
import 'package:flutter_api_client/flutter_api_client.dart';
part 'my_api.g.dart';

@ApiSpecEntry()
final myApi = ApiSpec(
  title: 'My API',
  version: '1.0.0',
  baseUrl: 'https://api.example.com',
)..group('Users', (g) {
    g.endpoint('GET /users', responses: [ResponseExample.ok({'users': []})]);
  });
```

```sh
dart run build_runner build
dart run flutter_api_client:gen
```

See the [`flutter_api_client` README](https://github.com/dhirajnikam/flutter_api_client#spec-driven-endpoints)
for the spec API and the `gen` CLI.
