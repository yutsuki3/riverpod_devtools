import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/riverpod_devtools.dart';
import 'package:riverpod_devtools/src/cli/analyzer.dart';
import 'package:riverpod_devtools/src/graph_builder.dart';

/// #175: how riverpod_dependencies.json is loaded and regenerated.
Map<String, Object> _dep(String name, [String type = 'watch']) => {
      'providerName': name,
      'type': type,
      'location': {'file': 'x', 'line': 1, 'column': 1},
    };

void main() {
  final registry = RiverpodDevToolsRegistry.instance;
  setUp(registry.clear);
  tearDown(registry.clear);

  test('an invalid entry loads nothing from that file', () {
    registry.loadFromJson(jsonEncode({
      'providers': [
        {'name': 'good', 'dependencies': [_dep('a')]},
        {'name': 'bad', 'dependencies': [_dep('b', 'unknownKind')]},
        {'name': 'later', 'dependencies': [_dep('c')]},
      ],
    }));

    expect(registry.loadError, isNotNull);
    expect(registry.allProviderNames, isEmpty);
  });

  test('a failed reload keeps the previous data, and the note says so', () {
    registry.loadFromJson(jsonEncode({
      'providers': [
        {'name': 'good', 'dependencies': [_dep('a')]},
      ],
    }));
    registry.loadFromJson(jsonEncode({
      'providers': [
        {'name': 'bad', 'dependencies': [_dep('b', 'unknownKind')]},
      ],
    }));

    expect(registry.loadError, isNotNull);
    expect(registry.allProviderNames, ['good']);
    final graph = buildDependencyGraph();
    expect(graph['edges'], hasLength(1));
    expect(graph['edgesNote'], isNot(contains('is empty')));
    expect(graph['edgesNote'], contains('may be stale or incomplete'));
  });

  test('the note still says "empty" when nothing was loaded', () {
    registry.loadFromJson('{ not json');
    expect(buildDependencyGraph()['edgesNote'], contains('"edges" is empty'));
  });

  test('a successful reload drops providers the new file does not list', () {
    registry.register(const StaticProviderMetadata(
      name: 'fromCode',
      dependencies: [],
    ));
    registry.loadFromJson(jsonEncode({
      'providers': [
        {'name': 'old', 'dependencies': [_dep('a')]},
      ],
    }));
    registry.loadFromJson(jsonEncode({
      'providers': [
        {'name': 'new', 'dependencies': <Object>[]},
      ],
    }));

    expect(registry.allProviderNames, unorderedEquals(['fromCode', 'new']));
    expect(registry.getDependencyNames('old'), isEmpty);
  });

  group('analyzer', () {
    late Directory tempDir;
    late Directory previousCwd;

    setUp(() async {
      previousCwd = Directory.current;
      tempDir = await Directory.systemTemp.createTemp('riverpod_regen_test');
      Directory.current = tempDir;
      File('${tempDir.path}/lib/providers.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
import 'package:riverpod/riverpod.dart';
final aProvider = Provider((ref) => 1);
final bProvider = Provider((ref) => ref.watch(aProvider));
''');
    });

    tearDown(() async {
      Directory.current = previousCwd;
      await tempDir.delete(recursive: true);
    });

    test('leaves the file alone when the sources did not change', () async {
      final first = await RiverpodAnalyzer().analyze();
      final output = File(first.outputPath);
      final before = output.readAsStringSync();
      await Future<void>.delayed(const Duration(milliseconds: 5));

      await RiverpodAnalyzer().analyze();
      expect(output.readAsStringSync(), before);
    });

    test('rewrites it when the dependencies changed', () async {
      final first = await RiverpodAnalyzer().analyze();
      final output = File(first.outputPath);
      File('${tempDir.path}/lib/more.dart').writeAsStringSync('''
import 'package:riverpod/riverpod.dart';
final cProvider = Provider((ref) => 3);
''');

      await RiverpodAnalyzer().analyze();
      expect(output.readAsStringSync(), contains('cProvider'));
    });
  });
}
