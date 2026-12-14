#!/usr/bin/env dart

import 'dart:io';
import 'package:riverpod_devtools/src/cli/analyzer.dart';

void main(List<String> arguments) async {
  final watch = arguments.contains('--watch') || arguments.contains('-w');

  // ignore: avoid_print
  print('🔍 Riverpod DevTools - Static Dependency Analyzer');
  // ignore: avoid_print
  print('');

  final analyzer = RiverpodAnalyzer();

  if (watch) {
    // ignore: avoid_print
    print('👀 Watch mode enabled - analyzing on file changes...');
    // The first result is printed in full, setup warnings included.
    final result = await analyzer.analyze();
    if (result.success) {
      // ignore: avoid_print
      print('✅ Found ${result.providerCount} providers, '
          '${result.dependencyCount} dependencies');
      _printSetupWarnings(result);
    } else {
      // ignore: avoid_print
      print('❌ Analysis failed: ${result.error}');
    }
    await analyzer.watch(analyzeFirst: false);
  } else {
    // ignore: avoid_print
    print('📊 Analyzing providers...');
    final result = await analyzer.analyze();

    if (result.success) {
      // ignore: avoid_print
      print('✅ Analysis complete!');
      // ignore: avoid_print
      print('   Found ${result.providerCount} providers');
      // ignore: avoid_print
      print('   Detected ${result.dependencyCount} dependencies');
      // ignore: avoid_print
      print('   Output: ${result.outputPath}');
      if (result.workspacePackages.isNotEmpty) {
        // ignore: avoid_print
        print('   Including workspace packages: '
            '${result.workspacePackages.join(', ')}');
      }
      for (final MapEntry(key: name, value: files)
          in result.duplicateNames.entries) {
        // ignore: avoid_print
        print('⚠️  "$name" is declared more than once: ${files.join(', ')}. '
            'Its dependencies are not shown unless they are the same; give '
            'each provider a unique name.');
      }
      _printSetupWarnings(result);
    } else {
      // ignore: avoid_print
      print('❌ Analysis failed: ${result.error}');
      exit(1);
    }
  }
}

/// What is still missing for the dependency graph, found while analyzing,
/// so it is not discovered later as an empty or mismatched graph.
void _printSetupWarnings(AnalysisResult result) {
  final steps = <String>[
    if (result.assetDeclared == false)
      'Add the file to pubspec.yaml, then restart the app:\n'
          '       flutter:\n'
          '         assets:\n'
          '           - lib/riverpod_dependencies.json',
    if (!result.loadsData)
      'Load it in main() before runApp():\n'
          '       await RiverpodDevToolsRegistry.instance.loadFromAsset();',
  ];
  if (steps.isNotEmpty) {
    // ignore: avoid_print
    print('');
    // ignore: avoid_print
    print('👉 Next steps for the dependency graph:');
    for (final (i, step) in steps.indexed) {
      // ignore: avoid_print
      print('   ${i + 1}. $step');
    }
  }

  final problems = result.namingProblems;
  if (problems.isNotEmpty) {
    // ignore: avoid_print
    print('');
    // ignore: avoid_print
    print('⚠️  ${problems.length} provider(s) will show "Provider Name '
        'Mismatch": at runtime Riverpod knows a provider only by its '
        '`name:`. Only their dependencies are affected (graph edges and '
        '`triggeredBy`); everything else works, so fix them at your own '
        'pace. Pass the name shown:');
    const shown = 10;
    for (final p in problems.take(shown)) {
      final given =
          p.givenName == null ? 'no name:' : "name: '${p.givenName}'";
      // ignore: avoid_print
      print("   ${p.location}  $given  →  name: '${p.name}'");
    }
    if (problems.length > shown) {
      // ignore: avoid_print
      print('   … and ${problems.length - shown} more');
    }
  }
}
