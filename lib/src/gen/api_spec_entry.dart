/// Marks a top-level [ApiSpec] variable for discovery by `dart run flutter_api_client:gen`.
///
/// Needs the `flutter_api_client_generator` dev dependency (with
/// `build_runner`) and a `part '<file>.g.dart';` directive in the file.
///
/// Usage:
/// ```dart
/// import 'package:flutter_api_client/flutter_api_client.dart';
/// part 'my_spec.g.dart';
///
/// @ApiSpecEntry()
/// final mySpec = ApiSpec(
///   title: 'My API',
///   version: '1.0.0',
///   baseUrl: 'https://api.example.com',
/// )..group('Users', (g) {
///   g.endpoint('GET /users', responses: [ResponseExample.ok({'users': []})]);
/// });
/// ```
class ApiSpecEntry {
  const ApiSpecEntry();
}
