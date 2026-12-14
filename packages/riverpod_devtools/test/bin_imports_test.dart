import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

/// `dart run riverpod_devtools:analyze` and `:riverpod_devtools_mcp` run on
/// the Dart VM, without `dart:ui`: if anything they import reaches
/// `package:flutter`, they fail to build, and no other test notices because
/// tests run under Flutter.
void main() {
  final lib = path.absolute('lib');

  /// The package's own files [file] imports or exports.
  List<String> ownImports(String file) {
    final directive = RegExp(
      r'''^\s*(?:import|export)\s+['"]([^'"]+)['"]''',
      multiLine: true,
    );
    return [
      for (final match in directive.allMatches(File(file).readAsStringSync()))
        if (match.group(1)! case final uri when !uri.startsWith('dart:'))
          if (uri.startsWith('package:riverpod_devtools/'))
            path.join(lib, uri.substring('package:riverpod_devtools/'.length))
          else if (!uri.startsWith('package:'))
            path.normalize(path.join(path.dirname(file), uri))
          else
            uri,
    ];
  }

  for (final bin in ['bin/analyze.dart', 'bin/riverpod_devtools_mcp.dart']) {
    test('$bin does not import Flutter', () {
      final seen = <String>{};
      final reachesFlutter = <String>[];
      void visit(String file) {
        if (!seen.add(file)) return;
        for (final uri in ownImports(file)) {
          if (uri.startsWith('package:flutter')) {
            reachesFlutter.add('${path.relative(file)} imports $uri');
          } else if (!uri.startsWith('package:')) {
            visit(uri);
          }
        }
      }

      visit(path.absolute(bin));
      expect(seen.length, greaterThan(1), reason: 'imports were followed');
      expect(reachesFlutter, isEmpty);
    });
  }
}
