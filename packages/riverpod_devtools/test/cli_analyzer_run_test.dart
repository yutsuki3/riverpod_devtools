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

  group('pub workspaces (#215)', () {
    void write(String relative, String contents) {
      File('${tempDir.path}/$relative')
        ..createSync(recursive: true)
        ..writeAsStringSync(contents);
    }

    void member(String dir, {List<String> dependsOn = const []}) {
      write('$dir/pubspec.yaml', '''
name: ${dir.split('/').last}
resolution: workspace
dependencies:
  riverpod: any
${[for (final d in dependsOn) '  $d:'].join('\n')}
''');
    }

    Future<Map<String, Map<String, dynamic>>> analyzeIn(String dir) async {
      Directory.current = Directory('${tempDir.path}/$dir');
      final result = await RiverpodAnalyzer().analyze();
      expect(result.success, isTrue, reason: result.error ?? '');
      final json = jsonDecode(File(result.outputPath).readAsStringSync())
          as Map<String, dynamic>;
      return {
        for (final p in (json['providers'] as List).cast<Map<String, dynamic>>())
          p['name'] as String: p,
      };
    }

    List<String> depsOf(Map<String, dynamic> provider) => [
          for (final d in provider['dependencies'] as List)
            (d as Map)['providerName'] as String,
        ];

    setUp(() {
      write('pubspec.yaml', '''
name: ws
workspace:
  - packages/app
  - packages/core
  - packages/data
  - packages/other_app
''');
      member('packages/app', dependsOn: ['data']);
      member('packages/data', dependsOn: ['core']);
      member('packages/core');
      member('packages/other_app');
      write('packages/app/lib/main.dart',
          'final homeProvider = Provider((ref) => ref.watch(repoProvider));');
      write('packages/data/lib/repo.dart',
          'final repoProvider = Provider((ref) => ref.watch(configProvider));');
      write('packages/core/lib/config.dart',
          "final configProvider = Provider((ref) => 'x');");
      write('packages/other_app/lib/main.dart',
          'final homeProvider = Provider((ref) => 0);');
    });

    test('includes the workspace packages the app depends on, transitively',
        () async {
      final providers = await analyzeIn('packages/app');

      expect(providers.keys.toSet(),
          {'homeProvider', 'repoProvider', 'configProvider'});
      expect(depsOf(providers['repoProvider']!), ['configProvider']);
      // Relative to the app, so the committed JSON is the same everywhere.
      expect((providers['configProvider']!['location'] as Map)['file'],
          '../core/lib/config.dart');
      expect((providers['homeProvider']!['location'] as Map)['file'],
          'lib/main.dart');

      final result = await RiverpodAnalyzer().analyze();
      expect(result.workspacePackages, ['core', 'data']);
      // other_app is not a dependency: its homeProvider must not clash.
      expect(result.duplicateNames, isEmpty);
    });

    test('a member that depends on nothing analyzes only itself', () async {
      final providers = await analyzeIn('packages/core');
      expect(providers.keys, ['configProvider']);
    });

    test('glob entries in workspace: are expanded', () async {
      write('pubspec.yaml', '''
name: ws
workspace:
  - packages/*
''');
      final providers = await analyzeIn('packages/app');
      expect(providers.keys.toSet(),
          {'homeProvider', 'repoProvider', 'configProvider'});
    });

    test('generated names use the workspace root pubspec.lock', () async {
      write('pubspec.lock', '''
packages:
  riverpod_generator:
    version: "2.6.5"
''');
      write('packages/core/lib/counter.dart', '''
@riverpod
class CounterNotifier extends _\$CounterNotifier {
  @override
  int build() => 0;
}
''');
      final providers = await analyzeIn('packages/app');
      // 2.x keeps the Notifier suffix that 3.x strips.
      expect(providers.keys, contains('counterNotifierProvider'));
    });
  });
}
