import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;

import '../cli/analyzer.dart';
import '../cli/workspace.dart';

/// What the dependency JSON on disk says about the code next to it: whether
/// it still matches, and when it was generated.
class DiskGraphState {
  const DiskGraphState({
    required this.projectRoot,
    required this.upToDate,
    required this.generatedAt,
  });

  /// The directory whose `lib/riverpod_dependencies.json` was checked.
  final String projectRoot;

  /// Whether the file holds the providers and dependencies (name and kind)
  /// that `dart run riverpod_devtools:analyze` would write now. Source
  /// locations are not compared: code that only moved changes no edge.
  final bool upToDate;

  /// The file's `generatedAt`. The analyzer leaves the file alone when only
  /// that would change, so this is when its content last changed.
  final DateTime? generatedAt;
}

/// Checks, from the MCP process, whether the dependency data an app runs
/// with is out of date: the MCP process is started in the Flutter package,
/// so it can read the code that a device-side app cannot.
///
/// The check is the analyzer's own (a syntax-only parse, no file written),
/// so it reports a change only when providers or their dependencies
/// changed, not on every edit. Its result is cached until a source file or
/// the JSON changes.
class GraphFreshness {
  GraphFreshness({String? projectRoot})
      : projectRoot = projectRoot ?? Directory.current.path;

  final String projectRoot;

  String? _fingerprint;
  DiskGraphState? _cached;

  /// The state of `lib/riverpod_dependencies.json` under [projectRoot], or
  /// null when there is none (or it cannot be checked): then there is
  /// nothing to compare, and the graph's own setup hint applies.
  Future<DiskGraphState?> check() async {
    try {
      final json = File(
        path.join(projectRoot, 'lib', RiverpodAnalyzer.outputFileName),
      );
      if (!json.existsSync()) return null;
      final fingerprint = _fingerprintOf(json);
      if (fingerprint == _fingerprint) return _cached;

      final text = json.readAsStringSync();
      final (:metadata, packages: _, namingProblems: _) =
          await RiverpodAnalyzer().collect(projectRoot);
      final state = DiskGraphState(
        projectRoot: projectRoot,
        upToDate: _sameEdges(text, [for (final m in metadata) m.toJson()]),
        generatedAt: _generatedAtOf(text),
      );
      _fingerprint = fingerprint;
      _cached = state;
      return state;
    } catch (_) {
      return null;
    }
  }

  /// Path, modification time and size of the JSON and of every `.dart` file
  /// the analyzer reads: any change to them changes this.
  String _fingerprintOf(File json) {
    final parts = <String>[_stamp(json)];
    for (final package in packagesToAnalyze(projectRoot).packages) {
      final lib = Directory(path.join(package.root, 'lib'));
      if (!lib.existsSync()) continue;
      for (final entity in lib.listSync(recursive: true)) {
        if (entity is File && entity.path.endsWith('.dart')) {
          parts.add(_stamp(entity));
        }
      }
    }
    parts.sort();
    return parts.join('\n');
  }

  static String _stamp(File file) {
    final stat = file.statSync();
    return '${file.path}|${stat.modified.microsecondsSinceEpoch}|${stat.size}';
  }

  /// Whether [json]'s providers and [providers] (analyzer output) name the
  /// same providers with the same dependencies, locations aside.
  static bool _sameEdges(String json, List<Map<String, dynamic>> providers) {
    final decoded = jsonDecode(json);
    if (decoded is! Map || decoded['providers'] is! List) return false;
    return _edgeSet(decoded['providers'] as List).join('\n') ==
        _edgeSet(providers).join('\n');
  }

  /// One line per provider: its name and its dependencies with their kind,
  /// sorted so declaration order does not matter.
  static List<String> _edgeSet(List<Object?> providers) {
    final lines = [
      for (final provider in providers)
        if (provider is Map)
          jsonEncode([
            provider['name'],
            [
              for (final dependency
                  in provider['dependencies'] as List? ?? const [])
                if (dependency is Map)
                  '${dependency['providerName']}:${dependency['type']}',
            ]..sort(),
          ]),
    ];
    return lines..sort();
  }

  static DateTime? _generatedAtOf(String json) {
    try {
      final decoded = jsonDecode(json);
      final at = decoded is Map ? decoded['generatedAt'] : null;
      return at is String ? DateTime.tryParse(at) : null;
    } catch (_) {
      return null;
    }
  }
}

/// A note for the dependency graph when the app's dependency data is out of
/// date, or null. [appGeneratedAt] is the graph's `generatedAt`: when the
/// JSON the app loaded was generated. Both notes are hedged on the app being
/// built from [DiskGraphState.projectRoot], which this process cannot know.
String? graphFreshnessNote(DiskGraphState? disk, Object? appGeneratedAt) {
  // An app with no loaded data already gets the graph's setup hint.
  if (disk == null || appGeneratedAt is! String) return null;
  final root = disk.projectRoot;
  if (!disk.upToDate) {
    return 'lib/riverpod_dependencies.json in $root no longer matches the '
        'code there: providers or their dependencies changed after it was '
        'generated. If the app is built from $root, "edges" (and the '
        '"triggeredBy" of logged updates) may be missing or wrong: run '
        '`dart run riverpod_devtools:analyze` there (or keep it running with '
        '--watch), then restart the app.';
  }
  final loaded = DateTime.tryParse(appGeneratedAt);
  final onDisk = disk.generatedAt;
  if (loaded == null || onDisk == null || loaded == onDisk) return null;
  return 'The app loaded dependency data generated at $appGeneratedAt, but '
      'lib/riverpod_dependencies.json in $root was regenerated at '
      '${onDisk.toIso8601String()}. If the app is built from $root, restart '
      'it to load the current file: a hot reload does not reload it.';
}

/// [graph] with [graphFreshnessNote] added to its `edgesNote`, after any
/// setup hint already there.
Map<Object?, Object?> withFreshnessNote(
  Map<Object?, Object?> graph,
  DiskGraphState? disk,
) {
  final note = graphFreshnessNote(disk, graph['generatedAt']);
  if (note == null) return graph;
  final existing = graph['edgesNote'];
  return {
    ...graph,
    'edgesNote': existing is String ? '$existing $note' : note,
  };
}
