import 'package:flutter/foundation.dart' show debugPrint, kReleaseMode;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/widgets.dart' show WidgetsFlutterBinding;

import 'static_dependencies.dart';

/// Loading the analyzer's JSON from the app's assets. Kept out of
/// `static_dependencies.dart`, which the analyzer CLI and the MCP process
/// import: they run without Flutter.
extension RiverpodDevToolsAssetLoading on RiverpodDevToolsRegistry {
  /// Loads the analyzer's JSON from the app's assets: the one line `main()`
  /// needs for the dependency graph.
  ///
  /// ```dart
  /// void main() async {
  ///   await RiverpodDevToolsRegistry.instance.loadFromAsset();
  ///   runApp(ProviderScope(
  ///     observers: [RiverpodDevToolsObserver()],
  ///     child: const MyApp(),
  ///   ));
  /// }
  /// ```
  ///
  /// It initializes the Flutter binding itself, and never throws: when the
  /// asset is missing or unreadable it prints how to fix that, keeps the
  /// reason in [RiverpodDevToolsRegistry.assetLoadError] (the dependency
  /// graph's setup hint shows it) and returns false. A file that fails to
  /// parse is reported as [RiverpodDevToolsRegistry.loadFromJson] reports
  /// it. Returns true when the data was loaded.
  ///
  /// Await it before `runApp()`: providers created before it completes
  /// carry no dependencies in their first event.
  ///
  /// Does nothing in release builds, where nothing reads the data.
  Future<bool> loadFromAsset([
    String asset = RiverpodDevToolsRegistry.defaultAsset,
  ]) async {
    if (kReleaseMode) return false;
    WidgetsFlutterBinding.ensureInitialized();
    final String json;
    try {
      json = await rootBundle.loadString(asset, cache: false);
    } catch (e) {
      final reason = e.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
      recordAssetLoadError(reason);
      debugPrint('riverpod_devtools: could not load $asset, so the '
          'dependency graph is empty ($reason). Run '
          '`dart run riverpod_devtools:analyze` and list the file under '
          '`flutter: assets:` in pubspec.yaml, then restart the app.');
      return false;
    }
    loadFromJson(json);
    return loadError == null;
  }
}
