import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/src/cli/analyzer.dart';
import 'package:riverpod_devtools/src/cli/setup_check.dart';

/// The analyzer reports the setup steps still missing for the dependency
/// graph, so they are found when the JSON is generated, not later as an
/// empty or mismatched graph.
void main() {
  late Directory tempDir;
  late Directory previousCwd;

  setUp(() async {
    previousCwd = Directory.current;
    tempDir = await Directory.systemTemp.createTemp('riverpod_setup_test');
    Directory.current = tempDir;
  });

  tearDown(() async {
    Directory.current = previousCwd;
    await tempDir.delete(recursive: true);
  });

  void write(String relativePath, String contents) {
    File('${tempDir.path}/$relativePath')
      ..createSync(recursive: true)
      ..writeAsStringSync(contents);
  }

  group('naming problems', () {
    test('a hand-written provider without name: is reported', () async {
      write('lib/a.dart', '''
final counterProvider = StateProvider<int>((ref) => 0);
''');

      final result = await RiverpodAnalyzer().analyze();

      expect(result.namingProblems, hasLength(1));
      final problem = result.namingProblems.single;
      expect(problem.name, 'counterProvider');
      expect(problem.givenName, isNull);
      expect(problem.location, 'lib/a.dart:1');
    });

    test('a name: other than the variable is reported with it', () async {
      write('lib/a.dart', '''
final counterProvider = StateProvider<int>((ref) => 0, name: 'counter');
''');

      final problem = (await RiverpodAnalyzer().analyze()).namingProblems.single;
      expect(problem.name, 'counterProvider');
      expect(problem.givenName, 'counter');
    });

    test('a matching name:, a non-literal name: and @riverpod pass', () async {
      write('lib/a.dart', '''
const kName = 'otherProvider';

final counterProvider =
    StateProvider<int>((ref) => 0, name: 'counterProvider');

final otherProvider = Provider<int>((ref) => 1, name: kName);

final itemProvider = Provider.family<int, int>(
  (ref, id) => id,
  name: 'itemProvider',
);

@riverpod
int doubled(Ref ref) => ref.watch(counterProvider) * 2;
''');

      expect((await RiverpodAnalyzer().analyze()).namingProblems, isEmpty);
    });

    test('a static field is checked against the name the JSON uses',
        () async {
      write('lib/a.dart', '''
class Providers {
  static final counter =
      StateProvider<int>((ref) => 0, name: 'Providers.counter');
  static final other = StateProvider<int>((ref) => 0);
}
''');

      final problems = (await RiverpodAnalyzer().analyze()).namingProblems;
      expect(problems.map((p) => p.name), ['other']);
    });
  });

  group('setup steps', () {
    test('missing asset and no load call are reported', () async {
      write('pubspec.yaml', 'name: app\nflutter:\n  uses-material-design: true\n');
      write('lib/main.dart', 'void main() {}\n');

      final result = await RiverpodAnalyzer().analyze();

      expect(result.assetDeclared, isFalse);
      expect(result.loadsData, isFalse);
    });

    test('a declared asset and a load call pass', () async {
      write('pubspec.yaml', '''
name: app
flutter:
  assets:
    - lib/riverpod_dependencies.json
''');
      write('lib/main.dart', '''
void main() async {
  await RiverpodDevToolsRegistry.instance.loadFromAsset();
}
''');

      final result = await RiverpodAnalyzer().analyze();

      expect(result.assetDeclared, isTrue);
      expect(result.loadsData, isTrue);
    });
  });

  group('declaresAsset', () {
    const asset = 'lib/riverpod_dependencies.json';

    test('accepts the file, its directory, ./ and the map form', () {
      for (final entry in [
        '- lib/riverpod_dependencies.json',
        '- lib/',
        '- ./lib/riverpod_dependencies.json',
        '- path: lib/riverpod_dependencies.json',
      ]) {
        write('pubspec.yaml', 'name: app\nflutter:\n  assets:\n    $entry\n');
        expect(declaresAsset(tempDir.path, asset), isTrue, reason: entry);
      }
    });

    test('rejects another file or a subdirectory entry', () {
      for (final entry in ['- lib/other.json', '- lib/data/', '- assets/']) {
        write('pubspec.yaml', 'name: app\nflutter:\n  assets:\n    $entry\n');
        expect(declaresAsset(tempDir.path, asset), isFalse, reason: entry);
      }
    });

    test('is null without a readable pubspec', () {
      expect(declaresAsset(tempDir.path, asset), isNull);
    });
  });
}
