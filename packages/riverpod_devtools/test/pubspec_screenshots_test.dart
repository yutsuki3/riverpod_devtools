import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

/// pub.dev (pana) takes 10 pub points away when a screenshot description is
/// 160 characters or longer, or when a screenshot file is missing.
void main() {
  test('pubspec screenshots pass the pub.dev checks', () {
    final pubspec = loadYaml(File('pubspec.yaml').readAsStringSync()) as Map;
    final screenshots = pubspec['screenshots'] as List;
    expect(screenshots, isNotEmpty);
    for (final entry in screenshots.cast<Map>()) {
      final description = entry['description'] as String;
      final path = entry['path'] as String;
      expect(description.length, lessThan(160), reason: path);
      expect(File(path).existsSync(), isTrue, reason: path);
    }
  });
}
