import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:yaml/yaml.dart' as yaml;

/// How riverpod_generator names the provider generated for a `@riverpod`
/// function or class, so the static data matches the runtime name.
///
/// riverpod_generator 3.0 started stripping a trailing `Notifier` by default
/// (`CounterNotifier` -> `counterProvider`) and changed the family defaults;
/// both versions read the same `build.yaml` options.
class GeneratorNaming {
  const GeneratorNaming({
    required this.prefix,
    required this.familyPrefix,
    required this.suffix,
    required this.familySuffix,
    required this.stripPattern,
  });

  /// riverpod_generator 3.x and later with no `build.yaml` options.
  static const v3 = GeneratorNaming(
    prefix: '',
    familyPrefix: '',
    suffix: 'Provider',
    familySuffix: 'Provider',
    stripPattern: r'Notifier$',
  );

  /// riverpod_generator 2.x with no `build.yaml` options.
  static const v2 = GeneratorNaming(
    prefix: '',
    familyPrefix: '',
    suffix: 'Provider',
    familySuffix: 'Provider',
    stripPattern: null,
  );

  final String prefix;
  final String familyPrefix;
  final String suffix;
  final String familySuffix;

  /// Removed from the source name; null when nothing is stripped.
  final String? stripPattern;

  /// Applies riverpod_generator's defaults for [majorVersion] under the
  /// `riverpod_generator` [options] of `build.yaml`.
  factory GeneratorNaming.fromOptions({
    required int majorVersion,
    Map<Object?, Object?> options = const {},
  }) {
    String? option(String key) {
      final value = options[key];
      return value is String ? value : null;
    }

    final prefix = option('provider_name_prefix') ?? '';
    final suffix = option('provider_name_suffix') ?? 'Provider';
    if (majorVersion < 3) {
      // 2.x: the family options fall back to the plain ones; no stripping.
      return GeneratorNaming(
        prefix: prefix,
        familyPrefix: option('provider_family_name_prefix') ?? prefix,
        suffix: suffix,
        familySuffix: option('provider_family_name_suffix') ?? suffix,
        stripPattern: null,
      );
    }
    return GeneratorNaming(
      prefix: prefix,
      familyPrefix: option('provider_family_name_prefix') ?? '',
      suffix: suffix,
      familySuffix: option('provider_family_name_suffix') ?? 'Provider',
      stripPattern: option('provider_name_strip_pattern') ?? r'Notifier$',
    );
  }

  /// Reads the riverpod_generator version from [projectRoot]'s
  /// `pubspec.lock`, else from [workspaceRoot]'s (a pub workspace keeps one
  /// lock file, at its root), and the current version when neither has it;
  /// its options come from [projectRoot]'s `build.yaml`.
  factory GeneratorNaming.forProject(
    String projectRoot, {
    String? workspaceRoot,
  }) {
    return GeneratorNaming.fromOptions(
      majorVersion: _lockedMajorVersion(projectRoot) ??
          (workspaceRoot == null ? null : _lockedMajorVersion(workspaceRoot)) ??
          3,
      options: _buildYamlOptions(projectRoot),
    );
  }

  /// The provider name generated for [sourceName] (a function or class name).
  String nameFor(
    String sourceName, {
    bool isFamily = false,
    String? explicitName,
  }) {
    if (explicitName != null) return explicitName;
    var base = sourceName;
    final pattern = stripPattern;
    if (pattern != null) {
      try {
        base = base.replaceAll(RegExp(pattern), '');
      } on FormatException {
        // riverpod_generator rejects an invalid pattern; keep the name.
      }
    }
    final p = isFamily ? familyPrefix : prefix;
    final s = isFamily ? familySuffix : suffix;
    if (base.isEmpty) return '$p$s';
    final head = p.isEmpty ? base[0].toLowerCase() : base[0].toUpperCase();
    return '$p$head${base.substring(1)}$s';
  }

  static int? _lockedMajorVersion(String projectRoot) {
    try {
      final file = File(path.join(projectRoot, 'pubspec.lock'));
      if (!file.existsSync()) return null;
      final lock = yaml.loadYaml(file.readAsStringSync());
      final dynamic version =
          // ignore: avoid_dynamic_calls
          lock['packages']?['riverpod_generator']?['version'];
      if (version is! String) return null;
      return int.tryParse(version.split('.').first);
    } catch (_) {
      return null;
    }
  }

  static Map<Object?, Object?> _buildYamlOptions(String projectRoot) {
    try {
      final file = File(path.join(projectRoot, 'build.yaml'));
      if (!file.existsSync()) return const {};
      final dynamic doc = yaml.loadYaml(file.readAsStringSync());
      // ignore: avoid_dynamic_calls
      final dynamic options = doc['targets']?[r'$default']?['builders']
          ?['riverpod_generator']?['options'];
      return options is Map ? options : const {};
    } catch (_) {
      return const {};
    }
  }
}
