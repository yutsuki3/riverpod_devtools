import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/src/cli/analyzer.dart';
import 'package:riverpod_devtools/src/mcp/graph_freshness.dart';

/// The MCP process tells the AI when the dependency data is out of date with
/// the code it was started next to, without a false alarm on every edit.
void main() {
  late Directory tempDir;
  late Directory previousCwd;

  setUp(() async {
    previousCwd = Directory.current;
    tempDir = await Directory.systemTemp.createTemp('riverpod_freshness_test');
    // analyze() writes the JSON for the current directory, like the CLI.
    Directory.current = tempDir;
  });

  tearDown(() async {
    Directory.current = previousCwd;
    await tempDir.delete(recursive: true);
  });

  void libFile(String name, String contents) {
    File('${tempDir.path}/lib/$name')
      ..createSync(recursive: true)
      ..writeAsStringSync(contents);
  }

  const providers = '''
final counterProvider = StateProvider<int>((ref) => 0);

final doubledProvider = Provider<int>((ref) {
  return ref.watch(counterProvider) * 2;
});
''';

  String generatedAtOnDisk() {
    final json = File('${tempDir.path}/lib/riverpod_dependencies.json');
    return (jsonDecode(json.readAsStringSync()) as Map)['generatedAt']
        as String;
  }

  test('no JSON on disk: nothing to compare', () async {
    libFile('providers.dart', providers);

    expect(await GraphFreshness(projectRoot: tempDir.path).check(), isNull);
  });

  test('up to date after analyze, and still after an edit that changes no '
      'dependency', () async {
    libFile('providers.dart', providers);
    await RiverpodAnalyzer().analyze();
    final freshness = GraphFreshness(projectRoot: tempDir.path);

    var disk = await freshness.check();
    expect(disk!.upToDate, isTrue);
    expect(graphFreshnessNote(disk, generatedAtOnDisk()), isNull);

    libFile('providers.dart', '// A comment.\n$providers');
    disk = await freshness.check();
    expect(disk!.upToDate, isTrue);
    expect(graphFreshnessNote(disk, generatedAtOnDisk()), isNull);
  });

  test('a changed dependency makes the JSON out of date', () async {
    libFile('providers.dart', providers);
    await RiverpodAnalyzer().analyze();
    final freshness = GraphFreshness(projectRoot: tempDir.path);
    expect((await freshness.check())!.upToDate, isTrue);

    libFile('extra.dart', '''
final tripledProvider = Provider<int>((ref) => ref.watch(counterProvider) * 3);
''');
    final disk = await freshness.check();
    expect(disk!.upToDate, isFalse);

    final note = graphFreshnessNote(disk, generatedAtOnDisk())!;
    expect(note, contains('no longer matches'));
    expect(note, contains('riverpod_devtools:analyze'));
    expect(note, contains(tempDir.path));
  });

  test('an app that loaded an older file is told to restart', () async {
    libFile('providers.dart', providers);
    await RiverpodAnalyzer().analyze();
    final disk = await GraphFreshness(projectRoot: tempDir.path).check();

    final note = graphFreshnessNote(disk, '2020-01-01T00:00:00.000')!;
    expect(note, contains('restart'));
    expect(note, contains('2020-01-01T00:00:00.000'));
  });

  test('an app with no loaded data gets no freshness note', () async {
    libFile('providers.dart', providers);
    await RiverpodAnalyzer().analyze();
    libFile('extra.dart', 'final aProvider = Provider((ref) => 1);');
    final disk = await GraphFreshness(projectRoot: tempDir.path).check();

    // The graph's own setup hint covers this case.
    expect(graphFreshnessNote(disk, null), isNull);
  });

  test('withFreshnessNote appends to an existing edgesNote', () {
    final disk = DiskGraphState(
      projectRoot: '/app',
      upToDate: false,
      generatedAt: DateTime(2026),
    );
    final graph = withFreshnessNote({
      'nodes': const [],
      'edges': const [],
      'edgesNote': 'Setup hint.',
      'generatedAt': '2026-01-01T00:00:00.000',
    }, disk);

    final note = graph['edgesNote'] as String;
    expect(note, startsWith('Setup hint. '));
    expect(note, contains('no longer matches'));
  });

  test('withFreshnessNote leaves an up-to-date graph unchanged', () {
    final disk = DiskGraphState(
      projectRoot: '/app',
      upToDate: true,
      generatedAt: DateTime.parse('2026-01-01T00:00:00.000'),
    );
    final graph = {'edges': const [], 'generatedAt': '2026-01-01T00:00:00.000'};

    expect(withFreshnessNote(graph, disk), same(graph));
  });
}
