import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/riverpod_devtools.dart';
import 'package:riverpod_devtools/src/provider_stats.dart';

/// The `value` / `newValue` of each buffered event for [provider].
List<Map<String, Object?>> _valuesOf(
  RiverpodDevToolsObserver observer,
  String provider,
) =>
    [
      for (final event in observer.bufferedEventsForTesting)
        if (event['provider'] == provider)
          for (final key in const ['value', 'newValue'])
            if (event[key] case final Map<String, Object?> v) v,
    ];

/// Loads once, then reloads through `invalidate` (#171).
Future<void> _loadAndReload(RiverpodDevToolsObserver observer) async {
  final container = ProviderContainer(observers: [observer]);
  addTearDown(container.dispose);
  var n = 0;
  final provider = FutureProvider<int>((ref) async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    return ++n;
  }, name: 'feedProvider');
  container.listen(provider, (_, __) {});
  await container.read(provider.future);

  container.invalidate(provider);
  await Future<void>.delayed(const Duration(milliseconds: 10));
  await container.read(provider.future);
}

void main() {
  setUp(() => RiverpodDevToolsRegistry.instance.clear());
  tearDown(() => RiverpodDevToolsRegistry.instance.clear());

  test('a reload that keeps its data is flagged and timed', () async {
    final observer = RiverpodDevToolsObserver();
    await _loadAndReload(observer);

    final values = _valuesOf(observer, 'feedProvider');
    // The previous value stays visible while it reloads.
    final refreshing = values.where((v) => v['isLoading'] == true).toList();
    expect(refreshing, isNotEmpty);
    for (final v in refreshing) {
      expect(v['asyncState'], isNot('loading'));
      expect(v.toString(), contains('1'));
    }
    // Settled data carries no flag.
    expect(values.last['asyncState'], 'data');
    expect(values.last.containsKey('isLoading'), isFalse);

    final stats = buildProviderStats(observer.bufferedEventsForTesting);
    final feed = (stats['providers'] as List)
        .cast<Map<String, Object?>>()
        .singleWhere((p) => p['provider'] == 'feedProvider');
    expect(feed['loadSampleCount'], 2);
  });

  test('the flag survives redaction', () async {
    final observer = RiverpodDevToolsObserver(
      redactValue: (provider, value) => value is int ? 'hidden' : value,
    );
    await _loadAndReload(observer);

    final values = _valuesOf(observer, 'feedProvider');
    expect(values.where((v) => v['isLoading'] == true), isNotEmpty);
    expect(values.toString(), isNot(contains('value: 1')));
    expect(values.toString(), isNot(contains('value: 2')));
  });
}
