import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:yaml/yaml.dart';

/// Checks the analyzer runs on the app's own setup, so a missing step is
/// reported when the JSON is generated instead of as an empty graph later.

/// Whether [projectRoot]'s pubspec.yaml lists [asset] (a path relative to
/// it, `/`-separated) under `flutter: assets:`, by name or through the
/// directory that holds it. Null when the pubspec cannot be read.
bool? declaresAsset(String projectRoot, String asset) {
  final Object? pubspec;
  try {
    pubspec = loadYaml(
      File(path.join(projectRoot, 'pubspec.yaml')).readAsStringSync(),
    );
  } catch (_) {
    return null;
  }
  if (pubspec is! Map) return null;
  final flutter = pubspec['flutter'];
  final assets = flutter is Map ? flutter['assets'] : null;
  if (assets is! List) return false;
  final directory = '${path.posix.dirname(asset)}/';
  for (final entry in assets) {
    // An entry is a path, or (Flutter 3.22+) a map with a `path`.
    final value = entry is Map ? entry['path'] : entry;
    if (value is! String) continue;
    final normalized = value.startsWith('./') ? value.substring(2) : value;
    // A directory entry lists the files directly in it.
    if (normalized == asset || normalized == directory) return true;
  }
  return false;
}

/// Whether any of [sources] loads the dependency data, with
/// `loadFromAsset(` or `loadFromJson(`. A text search: a call the app
/// makes some other way is not seen.
bool loadsDependencyData(Iterable<File> sources) {
  for (final file in sources) {
    try {
      final text = file.readAsStringSync();
      if (text.contains('loadFromAsset(') || text.contains('loadFromJson(')) {
        return true;
      }
    } catch (_) {
      // An unreadable file cannot hold the call.
    }
  }
  return false;
}
