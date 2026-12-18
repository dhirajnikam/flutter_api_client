import 'dart:io';
import 'package:flutter_api_client/src/gen/api_spec_builder.dart';
import 'package:flutter_api_client/src/gen/cli_helpers.dart';
import 'package:flutter_api_client/src/gen/package_import.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('parseOnly', () {
    test('returns all three generators when null', () {
      expect(parseOnly(null), containsAll(['openapi', 'reference', 'backend']));
    });

    test('returns filtered list for valid subset', () {
      final result = parseOnly('openapi,reference');
      expect(result, equals(['openapi', 'reference']));
      expect(result, isNot(contains('backend')));
    });

    test('throws ArgumentError for unknown generator name', () {
      expect(() => parseOnly('openapi,unknown'), throwsArgumentError);
    });

    test('single valid name works', () {
      expect(parseOnly('backend'), equals(['backend']));
    });

    test("accepts 'tests' as a valid generator", () {
      expect(parseOnly('tests'), equals(['tests']));
    });

    test("accepts 'tests' mixed with openapi", () {
      expect(parseOnly('openapi,tests'), containsAll(['openapi', 'tests']));
    });
  });

  group('findGeneratedSpecFile', () {
    test('returns null when no .g.dart with \$generatedSpec exists', () async {
      final dir = await Directory.systemTemp.createTemp('gen_test_');
      addTearDown(() => dir.deleteSync(recursive: true));
      expect(findGeneratedSpecFile(dir.path), isNull);
    });

    test('returns path when matching .g.dart exists', () async {
      final dir = await Directory.systemTemp.createTemp('gen_test_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final f = File('${dir.path}/api_spec.g.dart');
      f.writeAsStringSync('ApiSpec get \$generatedSpec => mySpec;');
      // The contract is a forward-slash-normalized path, independent of the
      // platform separator (Directory.listSync yields `\` on Windows).
      final expected = '${dir.path}/api_spec.g.dart'.replaceAll('\\', '/');
      expect(findGeneratedSpecFile(dir.path), equals(expected));
    });

    test('returns null for .g.dart without \$generatedSpec', () async {
      final dir = await Directory.systemTemp.createTemp('gen_test_');
      addTearDown(() => dir.deleteSync(recursive: true));
      File('${dir.path}/other.g.dart').writeAsStringSync('// unrelated');
      expect(findGeneratedSpecFile(dir.path), isNull);
    });
  });

  group('packageImportFor', () {
    test('returns a package import for a file under lib/', () async {
      final dir = await Directory.systemTemp.createTemp('gen_pkg_');
      addTearDown(() => dir.deleteSync(recursive: true));

      File('${dir.path}/pubspec.yaml').writeAsStringSync('name: sample_pkg\n');
      final libDir = Directory('${dir.path}/lib')..createSync(recursive: true);
      final specFile = File('${libDir.path}/my_spec.dart')
        ..writeAsStringSync('');

      expect(
        packageImportFor(dir.path, specFile.path),
        'package:sample_pkg/my_spec.dart',
      );
    });

    test('Windows separators still yield a valid package: import', () {
      expect(
        packageImportFromLibPath(
          'flutter_api_client',
          'lib\\src\\spec\\api_spec.dart',
        ),
        'package:flutter_api_client/src/spec/api_spec.dart',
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
