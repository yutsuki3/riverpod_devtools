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
    await analyzer.watch();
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
    } else {
      // ignore: avoid_print
      print('❌ Analysis failed: ${result.error}');
      exit(1);
    }
  }
}
