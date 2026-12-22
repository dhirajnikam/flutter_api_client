# Example

```yaml
# pubspec.yaml
dependencies:
  flutter_api_client: ^2.0.0-dev.3

dev_dependencies:
  build_runner: ^2.15.0
  flutter_api_client_generator: ^2.0.0-dev.3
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
dart run build_runner build      # writes lib/my_api.g.dart and lib/my_api.test.g.dart
dart run flutter_api_client:gen  # OpenAPI, API reference and backend guide from the spec
```

A full app using it is in the repository's `example/` folder.
