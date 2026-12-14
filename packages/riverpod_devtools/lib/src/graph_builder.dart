import 'static_dependencies.dart';

/// Builds the dependency-graph JSON served by `GET /graph` and the
/// `get_dependency_graph` MCP tool.
///
/// Edges come from static analysis ([RiverpodDevToolsRegistry]); nodes are
/// the union of statically-known providers and providers observed at
/// runtime, annotated with their runtime status ([runtimeStatus], e.g.
/// `active` / `failed`) or `unknown` when the observer has not seen them.
///
/// Nodes are definitions: static analysis cannot know which family instance is
/// watched, so a family is one node. [familyInstances] maps each family with
/// live instances to their display names (`fam` -> `fam(1)`, ...); its node
/// reports how many, and [runtimeStatus] is keyed by the family's name.
///
/// When [focusProvider] is set, the result is restricted to the sub-graph
/// reachable from it: its transitive dependencies plus its transitive
/// dependents. An instance name focuses its family.
Map<String, Object?> buildDependencyGraph({
  RiverpodDevToolsRegistry? registry,
  Map<String, String> runtimeStatus = const {},
  Map<String, List<String>> familyInstances = const {},
  String? focusProvider,
}) {
  registry ??= RiverpodDevToolsRegistry.instance;

  final edges = <Map<String, Object?>>[];
  final nodeNames = <String>{...runtimeStatus.keys};
  for (final name in registry.allProviderNames) {
    nodeNames.add(name);
    final metadata = registry.getMetadata(name);
    if (metadata == null) continue;
    for (final dep in metadata.dependencies) {
      nodeNames.add(dep.providerName);
      edges.add({
        'from': name,
        'to': dep.providerName,
        'type': dep.type.name,
        'file': dep.file,
        'line': dep.line,
        'column': dep.column,
      });
    }
  }

  Set<String>? reachable;
  if (focusProvider != null && focusProvider.isNotEmpty) {
    reachable = _reachableFrom(
      _definitionOf(focusProvider, nodeNames, familyInstances),
      edges,
    );
  }

  final names = nodeNames
      .where((name) => reachable == null || reachable.contains(name))
      .toList()
    ..sort();
  final nodes = [
    for (final name in names)
      {
        'name': name,
        'status': runtimeStatus[name] ?? 'unknown',
        'hasStaticMetadata': registry.hasMetadata(name),
        if (familyInstances[name] case final List<String> instances)
          'instances': instances.length,
      },
  ];

  final filteredEdges = reachable == null
      ? edges
      : [
          for (final edge in edges)
            if (reachable.contains(edge['from']) &&
                reachable.contains(edge['to']))
              edge,
        ];

  // In-band setup hint: an empty `edges` is ambiguous — it can mean "no
  // dependencies" or "static analysis was never loaded". Tell the consumer
  // (typically an AI) which one it is, and how to fix it.
  String? edgesNote;
  if (registry.loadError != null) {
    // A failed load changes nothing, so edges from an earlier load or from
    // code may still be here (#175).
    edgesNote = [
      if (filteredEdges.isEmpty)
        'Loading static dependency data FAILED, so "edges" is empty.'
      else
        'Loading static dependency data FAILED, so "edges" only holds what '
            'was loaded before (or registered in code) and may be stale or '
            'incomplete.',
      'The JSON was found but could not be parsed: ${registry.loadError}. '
          'Re-run `dart run riverpod_devtools:analyze` to regenerate '
          'lib/riverpod_dependencies.json, then hot-restart.',
    ].join(' ');
  } else if (!registry.hasAnyData) {
    edgesNote = switch (registry.assetLoadError) {
      final String error =>
        'No static dependency data is loaded, so "edges" is empty even if '
            'dependencies exist in the code. loadFromAsset() could not read '
            'the JSON from the app\'s assets: $error. In the Flutter app: '
            'run `dart run riverpod_devtools:analyze`, list '
            'lib/riverpod_dependencies.json under `flutter: assets:` in '
            'pubspec.yaml, then restart the app.',
      null =>
        'No static dependency data is loaded, so "edges" is empty even if '
            'dependencies exist in the code. In the Flutter app: run '
            '`dart run riverpod_devtools:analyze`, list '
            'lib/riverpod_dependencies.json under `flutter: assets:` in '
            'pubspec.yaml, call '
            '`await RiverpodDevToolsRegistry.instance.loadFromAsset();` in '
            'main() before runApp(), then restart the app.',
    };
  } else if (runtimeStatus.isNotEmpty &&
      runtimeStatus.keys.every((name) => !registry!.hasMetadata(name))) {
    edgesNote =
        'Static dependency data is loaded, but none of the running providers '
        'match it by name — edges may be missing or stale. Re-run '
        '`dart run riverpod_devtools:analyze` and hot-restart.';
  }

  // Running providers whose name the JSON declares more than once: their
  // edges are left out rather than guessed (#172).
  final ambiguous = [
    for (final name in runtimeStatus.keys)
      if (registry.ambiguousFiles(name) case final List<String> files)
        '$name (${files.join(', ')})',
  ];
  if (ambiguous.isNotEmpty) {
    edgesNote = [
      if (edgesNote != null) edgesNote,
      'These names are declared by more than one provider, so their '
          'dependencies are not shown: ${ambiguous.join('; ')}. Give each '
          'provider a unique name (rename it, or pass `name:`), then re-run '
          '`dart run riverpod_devtools:analyze` and hot-restart.',
    ].join(' ');
  }

  final generatedAt = registry.jsonGeneratedTimestamp;
  return {
    'nodes': nodes,
    'edges': filteredEdges,
    if (edgesNote != null) 'edgesNote': edgesNote,
    if (generatedAt != null) 'generatedAt': generatedAt.toIso8601String(),
  };
}

/// The node a focus request means: itself, or the family of an instance name
/// such as `fam(1)` (also one that is no longer alive).
String _definitionOf(
  String name,
  Set<String> nodeNames,
  Map<String, List<String>> familyInstances,
) {
  if (nodeNames.contains(name)) return name;
  for (final family in familyInstances.entries) {
    if (family.value.contains(name)) return family.key;
  }
  final paren = name.indexOf('(');
  final base = paren > 0 ? name.substring(0, paren) : name;
  return nodeNames.contains(base) ? base : name;
}

/// The focus provider itself, its transitive dependencies (downstream along
/// `from -> to` edges), and its transitive dependents (upstream).
Set<String> _reachableFrom(String start, List<Map<String, Object?>> edges) {
  final dependencies = <String, List<String>>{};
  final dependents = <String, List<String>>{};
  for (final edge in edges) {
    final from = edge['from'] as String;
    final to = edge['to'] as String;
    dependencies.putIfAbsent(from, () => []).add(to);
    dependents.putIfAbsent(to, () => []).add(from);
  }
  return {
    ..._closure(start, dependencies),
    ..._closure(start, dependents),
  };
}

Set<String> _closure(String start, Map<String, List<String>> adjacency) {
  final visited = <String>{start};
  final queue = [start];
  while (queue.isNotEmpty) {
    final node = queue.removeLast();
    for (final next in adjacency[node] ?? const <String>[]) {
      if (visited.add(next)) queue.add(next);
    }
  }
  return visited;
}
