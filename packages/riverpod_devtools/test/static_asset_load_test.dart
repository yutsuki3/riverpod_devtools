import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/riverpod_devtools.dart';
import 'package:riverpod_devtools/src/graph_builder.dart';

/// `RiverpodDevToolsRegistry.loadFromAsset`: the one-line way to load the
/// analyzer's JSON, which must never throw at app startup.
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final registry = RiverpodDevToolsRegistry.instance;
  final messenger = binding.defaultBinaryMessenger;

  /// Serves [assets] (key -> content) on the asset channel; any other key
  /// is missing, as an asset not listed in pubspec.yaml is.
  void serveAssets(Map<String, String> assets) {
    messenger.setMockMessageHandler('flutter/assets', (message) async {
      final key = utf8.decode(message!.buffer
          .asUint8List(message.offsetInBytes, message.lengthInBytes));
      final content = assets[Uri.decodeFull(key)];
      if (content == null) return null;
      return ByteData.sublistView(Uint8List.fromList(utf8.encode(content)));
    });
  }

  const json = '''
{
  "version": "1.0",
  "generatedAt": "2026-01-01T00:00:00.000Z",
  "providers": [
    {
      "name": "doubledProvider",
      "location": {"file": "lib/main.dart", "line": 3, "column": 1},
      "dependencies": [
        {
          "providerName": "counterProvider",
          "type": "watch",
          "location": {"file": "lib/main.dart", "line": 4, "column": 5}
        }
      ]
    }
  ]
}
''';

  setUp(registry.clear);
  tearDown(() {
    messenger.setMockMessageHandler('flutter/assets', null);
    registry.clear();
  });

  test('loads lib/riverpod_dependencies.json by default', () async {
    serveAssets({'lib/riverpod_dependencies.json': json});

    expect(await registry.loadFromAsset(), isTrue);
    expect(registry.getDependencyNames('doubledProvider'),
        ['counterProvider']);
    expect(registry.assetLoadError, isNull);
    expect(registry.loadError, isNull);
  });

  test('loads another asset when given one', () async {
    serveAssets({'assets/deps.json': json});

    expect(await registry.loadFromAsset('assets/deps.json'), isTrue);
    expect(registry.hasMetadata('doubledProvider'), isTrue);
  });

  test('a missing asset returns false, keeps the reason, and does not throw',
      () async {
    serveAssets({});

    expect(await registry.loadFromAsset(), isFalse);
    expect(registry.hasAnyData, isFalse);
    expect(registry.assetLoadError, isNotNull);
    // Missing is not malformed: the parse error stays unset.
    expect(registry.loadError, isNull);

    final note = buildDependencyGraph(runtimeStatus: {'a': 'active'})
        ['edgesNote'] as String;
    expect(note, contains('flutter: assets:'));
    expect(note, contains(registry.assetLoadError));
  });

  test('a malformed asset is reported as a parse failure', () async {
    serveAssets({'lib/riverpod_dependencies.json': '{ not json'});

    expect(await registry.loadFromAsset(), isFalse);
    expect(registry.loadError, isNotNull);
    expect(registry.assetLoadError, isNull);
  });

  test('a later successful load clears an earlier asset error', () async {
    serveAssets({});
    await registry.loadFromAsset();
    expect(registry.assetLoadError, isNotNull);

    serveAssets({'lib/riverpod_dependencies.json': json});
    expect(await registry.loadFromAsset(), isTrue);
    expect(registry.assetLoadError, isNull);
  });

  test('with nothing loaded, the setup hint points to loadFromAsset', () {
    final note = buildDependencyGraph(runtimeStatus: {'a': 'active'})
        ['edgesNote'] as String;
    expect(note, contains('loadFromAsset'));
    expect(note, contains('riverpod_devtools:analyze'));
  });
}
