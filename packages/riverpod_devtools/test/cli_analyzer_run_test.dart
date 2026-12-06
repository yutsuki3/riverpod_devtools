import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/src/cli/analyzer.dart';

/// End-to-end coverage for `RiverpodAnalyzer.analyze()` against a real
/// on-disk project layout. This became testable when the analyzer switched
/// from `AnalysisContextCollection` + `getResolvedUnit` (which needs a
/// resolvable SDK, unavailable in some test environments) to a plain
/// syntax-only `parseFile` — the very change that also makes the CLI fast on
/// provider-heavy projects. These tests pin that contract: the parse-only
/// pipeline must keep producing the same metadata the resolved pipeline did.
void main() {
  late Directory tempDir;
  late Directory previousCwd;

  setUp(() async {
    previousCwd = Directory.current;
    tempDir = await Directory.systemTemp.createTemp('riverpod_analyze_test');
    // analyze() reads the project from the current directory, like the CLI.
    Directory.current = tempDir;
  });

  tearDown(() async {
    Directory.current = previousCwd;
    await tempDir.delete(recursive: true);
  });

  File libFile(String name, String contents) {
    final file = File('${tempDir.path}/lib/$name')
      ..createSync(recursive: true)
      ..writeAsStringSync(contents);
    return file;
  }

  test('fails cleanly when lib/ does not exist', () async {
    final result = await RiverpodAnalyzer().analyze();

    expect(result.success, isFalse);
    expect(result.error, contains('lib/ directory not found'));
  });

  test('analyzes hand-written and @riverpod providers end-to-end', () async {
    libFile('providers.dart', '''
final counterProvider = StateProvider<int>((ref) => 0);

final doubledProvider = Provider<int>((ref) {
  return ref.watch(counterProvider) * 2;
});
''');
    libFile('version_manager.dart', '''
@riverpod
class VersionManager extends _\$VersionManager {
  @override
  int build() => ref.watch(counterProvider);
}
''');

    final result = await RiverpodAnalyzer().analyze();

    expect(result.success, isTrue, reason: result.error ?? '');
    expect(result.providerCount, 3);
    // doubledProvider -> counterProvider, VersionManager -> counterProvider
    expect(result.dependencyCount, 2);

    final json = jsonDecode(File(result.outputPath).readAsStringSync())
        as Map<String, dynamic>;
    final providers = (json['providers'] as List).cast<Map<String, dynamic>>();
    expect(
      providers.map((p) => p['name']).toSet(),
      {'counterProvider', 'doubledProvider', 'versionManagerProvider'},
    );
    expect(json['version'], '1.0.0'); // dependency-JSON FORMAT version
  });

  test('writes providers in file path order, whatever the listing order',
      () async {
    // Created out of order and in nested folders: Directory.list order is
    // up to the file system, and the committed JSON must not depend on it.
    libFile('z.dart', 'final zProvider = Provider<int>((ref) => 0);');
    libFile('b/a.dart', 'final baProvider = Provider<int>((ref) => 0);');
    libFile('a.dart', 'final aProvider = Provider<int>((ref) => 0);');
    libFile('b.dart', 'final bProvider = Provider<int>((ref) => 0);');

    final result = await RiverpodAnalyzer().analyze();

    expect(result.success, isTrue, reason: result.error ?? '');
    final json = jsonDecode(File(result.outputPath).readAsStringSync())
        as Map<String, dynamic>;
    expect(
      [for (final p in json['providers'] as List) p['location']['file']],
      ['lib/a.dart', 'lib/b.dart', 'lib/b/a.dart', 'lib/z.dart'],
    );
  });

  test('records locations relative to the project root with / separators',
      () async {
    // Absolute paths made the committed JSON differ per machine/checkout;
    // the output must stay byte-identical wherever it is regenerated.
    libFile('providers.dart',
        'final counterProvider = StateProvider<int>((ref) => 0);');
    libFile('pages/home.dart', '''
final doubledProvider = Provider<int>((ref) {
  return ref.watch(counterProvider) * 2;
});
''');

    final result = await RiverpodAnalyzer().analyze();

    expect(result.success, isTrue, reason: result.error ?? '');

    final json = jsonDecode(File(result.outputPath).readAsStringSync())
        as Map<String, dynamic>;
    final providers = (json['providers'] as List).cast<Map<String, dynamic>>();

    final files = <String>{
      for (final provider in providers)
        (provider['location'] as Map<String, dynamic>)['file'] as String,
      for (final provider in providers)
        for (final dep
            in (provider['dependencies'] as List).cast<Map<String, dynamic>>())
          (dep['location'] as Map<String, dynamic>)['file'] as String,
    };

    expect(files, {'lib/providers.dart', 'lib/pages/home.dart'});
  });

  test('skips generated files and survives a file with syntax errors',
      () async {
    libFile('good.dart', 'final aProvider = Provider<int>((ref) => 1);');
    // Generated files are excluded from analysis entirely.
    libFile('good.g.dart',
        'final generatedProvider = Provider<int>((ref) => 2);');
    libFile('good.freezed.dart',
        'final frozenProvider = Provider<int>((ref) => 3);');
    // A broken file must skip only itself, not abort the run.
    libFile('broken.dart', 'final = ;;; class {');

    final result = await RiverpodAnalyzer().analyze();

    expect(result.success, isTrue, reason: result.error ?? '');
    expect(result.providerCount, 1);

    final json = jsonDecode(File(result.outputPath).readAsStringSync())
        as Map<String, dynamic>;
    final names =
        (json['providers'] as List).map((p) => p['name'] as String).toList();
    expect(names, ['aProvider']);
  });

  group('generated names follow the project setup (#141)', () {
    const notifier = '''
@riverpod
class CounterNotifier extends _\$CounterNotifier {
  @override
  int build() => 0;
}
''';

    Future<List<Object?>> analyzedNames() async {
      final result = await RiverpodAnalyzer().analyze();
      expect(result.success, isTrue, reason: result.error);
      final json = jsonDecode(
        File('${tempDir.path}/lib/riverpod_dependencies.json')
            .readAsStringSync(),
      ) as Map<String, Object?>;
      return [for (final p in json['providers'] as List) (p as Map)['name']];
    }

    void lockGenerator(String version) {
      File('${tempDir.path}/pubspec.lock').writeAsStringSync('''
packages:
  riverpod_generator:
    dependency: "direct dev"
    description:
      name: riverpod_generator
      url: "https://pub.dev"
    source: hosted
    version: "$version"
''');
    }

    test('riverpod_generator 3.x+ in pubspec.lock strips Notifier', () async {
      libFile('a.dart', notifier);
      lockGenerator('4.0.10');
      expect(await analyzedNames(), ['counterProvider']);
    });

    test('riverpod_generator 2.x in pubspec.lock keeps it', () async {
      libFile('a.dart', notifier);
      lockGenerator('2.6.5');
      expect(await analyzedNames(), ['counterNotifierProvider']);
    });

    test('no pubspec.lock assumes the current generator', () async {
      libFile('a.dart', notifier);
      expect(await analyzedNames(), ['counterProvider']);
    });

    test('build.yaml options are honored', () async {
      libFile('a.dart', notifier);
      lockGenerator('4.0.10');
      File('${tempDir.path}/build.yaml').writeAsStringSync('''
targets:
  \$default:
    builders:
      riverpod_generator:
        options:
          provider_name_suffix: "Pod"
''');
      expect(await analyzedNames(), ['counterPod']);
    });
  });
}
