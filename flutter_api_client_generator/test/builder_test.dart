import 'package:flutter_api_client_generator/flutter_api_client_generator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('generatedSpecGetter matches the name the gen CLI looks for', () {
    // flutter_api_client's lib/src/gen/package_import.dart holds the same
    // constant; the CLI finds the generated file by this text.
    expect(generatedSpecGetter, r'$generatedSpec');
  });

  group('packageImportFromLibPath', () {
    test('maps a lib/ path to a package: import', () {
      expect(
        packageImportFromLibPath('sample_pkg', 'lib/src/my_spec.dart'),
        'package:sample_pkg/src/my_spec.dart',
      );
    });

    test('Windows separators still yield a valid package: import', () {
      expect(
        packageImportFromLibPath('sample_pkg', 'lib\\src\\my_spec.dart'),
        'package:sample_pkg/src/my_spec.dart',
      );
    });

    test('rejects a path outside lib/', () {
      expect(
        () => packageImportFromLibPath('sample_pkg', 'test/my_spec.dart'),
        throwsArgumentError,
      );
    });
  });

  group('buildApiSpecSmokeTestSource', () {
    test('emits analyzer-safe scaffold content', () {
      final source = buildApiSpecSmokeTestSource(
        importPath: 'package:sample_pkg/my_spec.dart',
        specSymbol: 'mySpec',
      );

      expect(
        source,
        contains('ignore_for_file: depend_on_referenced_packages'),
      );
      expect(source, contains("import 'package:sample_pkg/my_spec.dart';"));
      expect(
        source,
        isNot(
          contains(
            "import 'package:flutter_api_client/flutter_api_client.dart';",
          ),
        ),
      );
      expect(source, contains('expect(mySpec.endpoints, isNotEmpty);'));
    });
  });
}
