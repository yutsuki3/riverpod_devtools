import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/riverpod_devtools.dart';
import 'package:riverpod_devtools/src/cli/analyzer.dart';
import 'package:riverpod_devtools/src/graph_builder.dart';

/// Two private providers with the same name in different files (#172).
const _aFile = '''
import 'package:riverpod/riverpod.dart';
final aProvider = Provider((ref) => 1);
final _filter = Provider((ref) => ref.watch(aProvider));
''';
const _bFile = '''
import 'package:riverpod/riverpod.dart';
final bProvider = Provider((ref) => 2);
final _filter = Provider((ref) => ref.watch(bProvider));
''';

Map<String, Object?> _provider(String name, String file, List<String> deps) => {
      'name': name,
      'providerType': 'Provider',
      'location': {'file': file, 'line': 1, 'column': 1},
      'dependencies': [
        for (final dep in deps)
          {
            'providerName': dep,
            'type': 'watch',
            'location': {'file': file, 'line': 1, 'column': 1},
          },
      ],
    };

void main() {
  final registry = RiverpodDevToolsRegistry.instance;
  setUp(registry.clear);
  tearDown(registry.clear);

  group('analyzer', () {
    late Directory tempDir;
    late Directory previousCwd;

    setUp(() async {
      previousCwd = Directory.current;
      tempDir = await Directory.systemTemp.createTemp('riverpod_dup_test');
      Directory.current = tempDir;
    });

    tearDown(() async {
      Directory.current = previousCwd;
      await tempDir.delete(recursive: true);
    });

    test('reports a name declared in two files, with both paths', () async {
      File('${tempDir.path}/lib/a.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync(_aFile);
      File('${tempDir.path}/lib/b.dart').writeAsStringSync(_bFile);

      final result = await RiverpodAnalyzer().analyze();

      expect(result.success, isTrue);
      expect(result.duplicateNames.keys, ['_filter']);
      expect(result.duplicateNames['_filter'],
          unorderedEquals(['lib/a.dart', 'lib/b.dart']));

      // Loading that output never gives one the other's dependencies.
      registry.loadFromJson(File(result.outputPath).readAsStringSync());
      expect(registry.getDependencyNames('_filter'), isEmpty);
      expect(registry.ambiguousFiles('_filter'),
          unorderedEquals(['lib/a.dart', 'lib/b.dart']));
      expect(registry.getDependencyNames('aProvider'), isEmpty);
      expect(registry.hasMetadata('aProvider'), isTrue);
    });
  });

  group('loadFromJson', () {
    test('marks a name with different dependencies ambiguous', () {
      registry.loadFromJson(jsonEncode({
        'providers': [
          _provider('_filter', 'lib/a.dart', ['aProvider']),
          _provider('_filter', 'lib/b.dart', ['bProvider']),
          _provider('other', 'lib/c.dart', ['aProvider']),
        ],
      }));

      expect(registry.hasMetadata('_filter'), isFalse);
      expect(registry.getDependencyNames('_filter'), isEmpty);
      expect(registry.ambiguousFiles('_filter'), ['lib/a.dart', 'lib/b.dart']);
      expect(registry.ambiguousNames.keys, ['_filter']);
      expect(registry.getDependencyNames('other'), ['aProvider']);
      expect(registry.loadError, isNull);
    });

    test('keeps a name whose declarations depend on the same providers', () {
      registry.loadFromJson(jsonEncode({
        'providers': [
          _provider('_filter', 'lib/a.dart', ['aProvider']),
          _provider('_filter', 'lib/b.dart', ['aProvider']),
        ],
      }));

      expect(registry.getDependencyNames('_filter'), ['aProvider']);
      expect(registry.ambiguousFiles('_filter'), isNull);
    });

    test('a later load without the duplicate clears it', () {
      registry.loadFromJson(jsonEncode({
        'providers': [
          _provider('_filter', 'lib/a.dart', ['aProvider']),
          _provider('_filter', 'lib/b.dart', ['bProvider']),
        ],
      }));
      registry.loadFromJson(jsonEncode({
        'providers': [_provider('_filter', 'lib/a.dart', ['aProvider'])],
      }));

      expect(registry.ambiguousFiles('_filter'), isNull);
      expect(registry.getDependencyNames('_filter'), ['aProvider']);
    });
  });

  test('events and the graph say the name is ambiguous', () {
    registry.loadFromJson(jsonEncode({
      'providers': [
        _provider('filterProvider', 'lib/a.dart', ['aProvider']),
        _provider('filterProvider', 'lib/b.dart', ['bProvider']),
      ],
    }));
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);
    container.read(Provider((ref) => 0, name: 'filterProvider'));

    final added = observer.bufferedEventsForTesting
        .firstWhere((e) => e['type'] == 'provider_added');
    expect(added['dependenciesSource'], 'ambiguous');
    expect(added['dependenciesAmbiguousIn'], ['lib/a.dart', 'lib/b.dart']);
    expect(added['dependencies'], isEmpty);

    final graph = buildDependencyGraph(
      runtimeStatus: const {'filterProvider': 'active'},
    );
    expect(graph['edgesNote'], contains('filterProvider'));
    expect(graph['edgesNote'], contains('lib/a.dart, lib/b.dart'));
  });
}
