import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:yaml/yaml.dart' as yaml;

/// A package whose `lib/` the analyzer reads.
class SourcePackage {
  const SourcePackage({required this.name, required this.root});

  /// The `name:` in its pubspec, or null when it has none.
  final String? name;

  /// Absolute path of the directory holding its pubspec.yaml.
  final String root;
}

/// The packages to analyze when the analyzer runs in [projectRoot] (#215).
///
/// The project always comes first. When it belongs to a pub workspace, the
/// workspace packages it depends on through `dependencies:`, directly or
/// through each other, follow in name order: an app's providers may watch
/// providers declared there. Packages it does not depend on are left out,
/// so another app in the same workspace adds no providers to this graph.
///
/// [workspaceRoot] is the workspace's root directory, or null outside a
/// workspace.
({List<SourcePackage> packages, String? workspaceRoot}) packagesToAnalyze(
  String projectRoot,
) {
  final projectPubspec = _readPubspec(projectRoot);
  final project = SourcePackage(
    name: _nameOf(projectPubspec),
    root: projectRoot,
  );
  final workspaceRoot = _workspaceRootOf(projectRoot, projectPubspec);
  if (workspaceRoot == null) {
    return (packages: [project], workspaceRoot: null);
  }

  final members = <String, String>{}; // name -> root
  _collectMembers(workspaceRoot, members, <String>{});

  final projectKey = _key(projectRoot);
  final found = <String, String>{};
  final pending = [..._dependencyNames(projectPubspec)];
  while (pending.isNotEmpty) {
    final name = pending.removeLast();
    final root = members[name];
    if (root == null || found.containsKey(name)) continue;
    if (_key(root) == projectKey) continue;
    found[name] = root;
    pending.addAll(_dependencyNames(_readPubspec(root)));
  }

  final names = found.keys.toList()..sort();
  return (
    packages: [
      project,
      for (final name in names) SourcePackage(name: name, root: found[name]!),
    ],
    workspaceRoot: workspaceRoot,
  );
}

/// The workspace [projectRoot] belongs to: the nearest ancestor whose
/// `workspace:` lists it, for a package with `resolution: workspace`, else
/// the project itself when it declares a `workspace:`.
String? _workspaceRootOf(String projectRoot, Map<Object?, Object?>? pubspec) {
  if (pubspec == null) return null;
  if (pubspec['resolution'] != 'workspace') {
    return pubspec['workspace'] is List ? projectRoot : null;
  }
  final projectKey = _key(projectRoot);
  var dir = path.dirname(projectRoot);
  while (true) {
    final candidate = _readPubspec(dir);
    if (candidate != null && candidate['workspace'] is List) {
      final members = <String, String>{};
      final roots = <String>{};
      _collectMembers(dir, members, roots);
      if (roots.contains(projectKey)) {
        // A nested workspace is itself a member of the one above it.
        return candidate['resolution'] == 'workspace'
            ? _workspaceRootOf(dir, candidate) ?? dir
            : dir;
      }
    }
    final parent = path.dirname(dir);
    if (parent == dir) return null;
    dir = parent;
  }
}

/// Adds [workspaceRoot] and every package its `workspace:` lists, nested
/// workspaces included, to [byName] (name -> root) and [roots] (as [_key]s).
void _collectMembers(
  String workspaceRoot,
  Map<String, String> byName,
  Set<String> roots,
) {
  if (!roots.add(_key(workspaceRoot))) return;
  final pubspec = _readPubspec(workspaceRoot);
  if (pubspec == null) return;
  if (_nameOf(pubspec) case final String name) {
    byName.putIfAbsent(name, () => workspaceRoot);
  }
  final entries = pubspec['workspace'];
  if (entries is! List) return;
  for (final entry in entries) {
    if (entry is! String) continue;
    for (final member in _expand(workspaceRoot, entry)) {
      if (File(path.join(member, 'pubspec.yaml')).existsSync()) {
        _collectMembers(member, byName, roots);
      }
    }
  }
}

/// The directories a `workspace:` entry names. Entries may be glob patterns
/// (`packages/*`) since Dart 3.11; `*` and `?` match within one path
/// segment. `**` is read as `*`: walking whole trees is not worth it here.
List<String> _expand(String base, String entry) {
  var dirs = [base];
  for (final segment in path.posix.split(entry)) {
    if (segment == '.' || segment.isEmpty) continue;
    final next = <String>[];
    for (final dir in dirs) {
      if (segment.contains('*') || segment.contains('?')) {
        final pattern = RegExp('^${_globToRegExp(segment)}\$');
        next.addAll(_subdirectories(dir)
            .where((d) => pattern.hasMatch(path.basename(d))));
      } else {
        final child = path.normalize(path.join(dir, segment));
        if (Directory(child).existsSync()) next.add(child);
      }
    }
    dirs = next;
  }
  return dirs..sort();
}

String _globToRegExp(String segment) => [
      for (final char in segment.split(''))
        switch (char) {
          '*' => '[^/]*',
          '?' => '[^/]',
          _ => RegExp.escape(char),
        },
    ].join();

List<String> _subdirectories(String dir) {
  try {
    return [
      for (final entity in Directory(dir).listSync(followLinks: false))
        if (entity is Directory && !path.basename(entity.path).startsWith('.'))
          entity.path,
    ];
  } catch (_) {
    return const [];
  }
}

Iterable<String> _dependencyNames(Map<Object?, Object?>? pubspec) {
  final dependencies = pubspec?['dependencies'];
  return dependencies is Map ? dependencies.keys.whereType<String>() : const [];
}

String? _nameOf(Map<Object?, Object?>? pubspec) {
  final name = pubspec?['name'];
  return name is String ? name : null;
}

Map<Object?, Object?>? _readPubspec(String dir) {
  try {
    final file = File(path.join(dir, 'pubspec.yaml'));
    if (!file.existsSync()) return null;
    final doc = yaml.loadYaml(file.readAsStringSync());
    return doc is Map ? doc : null;
  } catch (_) {
    return null;
  }
}

/// [dir] in a form two spellings of one directory share (symlinks such as
/// macOS's /var -> /private/var resolved).
String _key(String dir) {
  try {
    return Directory(dir).resolveSymbolicLinksSync();
  } catch (_) {
    return path.normalize(path.absolute(dir));
  }
}
