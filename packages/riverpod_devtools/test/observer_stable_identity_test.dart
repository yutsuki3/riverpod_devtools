import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod/riverpod.dart';
import 'package:riverpod_devtools/riverpod_devtools.dart';
import 'package:riverpod_devtools/src/mcp/compact.dart';
import 'package:riverpod_devtools/src/provider_stats.dart';

void main() {
  test('a re-created autoDispose family instance keeps its instanceId',
      () async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);
    final fam =
        Provider.autoDispose.family<int, int>((ref, i) => i, name: 'fam');

    for (var i = 0; i < 3; i++) {
      container.listen(fam(1), (_, __) {}).close();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    final added = observer.bufferedEventsForTesting
        .where((e) => e['type'] == 'provider_added');
    expect(added, hasLength(3));
    expect(added.map((e) => e['instanceId']).toSet(), hasLength(1));
  });

  test('two observers give one provider in one container the same id', () {
    final first = RiverpodDevToolsObserver();
    final second = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [first, second]);
    addTearDown(container.dispose);
    final counter = Provider<int>((ref) => 1, name: 'twiceObserved');

    container.listen(counter, (_, __) {});

    final id = first.providerSnapshotForTesting.single['instanceId'];
    expect(second.providerSnapshotForTesting.single['instanceId'], id);
    for (final target in ['twiceObserved', id! as String]) {
      expect(
        RiverpodDevToolsObserver.devToolsCommandForTesting(
            'invalidate', target)['status'],
        'ok',
        reason: target,
      );
    }
  });

  group('same-named instances are not mixed', () {
    Map<String, Object?> event(
            String type, String name, String id, int ts, Object value) =>
        {
          'type': type,
          'provider': name,
          'instanceId': id,
          'timestamp': ts,
          'seq': ts,
          'value': value,
          'newValue': value,
        };

    final events = [
      event('provider_added', 'a', 'p1', 1, 1),
      event('provider_added', 'a', 'p2', 2, 2),
      event('provider_updated', 'a', 'p2', 3, 3),
      event('provider_added', 'b', 'p3', 4, 4),
    ];

    List<Map<String, Object?>> byName(Object? providers) => [
          for (final p in providers! as List)
            {
              'provider': (p as Map)['provider'],
              if (p['instanceId'] != null) 'instanceId': p['instanceId'],
            },
        ];

    const expected = [
      {'provider': 'a', 'instanceId': 'p1'},
      {'provider': 'a', 'instanceId': 'p2'},
      {'provider': 'b'},
    ];

    test('in stats', () {
      final stats = buildProviderStats(events);
      expect(byName(stats['providers']), expected);
      expect(
        [for (final p in stats['providers']! as List) (p as Map)['churnCount']],
        [0, 0, 0],
      );
      expect(byName(compactStats(stats)['providers']),
          unorderedEquals(expected));
      expect(
        byName(buildProviderStats(events, provider: 'p2')['providers']),
        [
          {'provider': 'a', 'instanceId': 'p2'}
        ],
      );
    });

    test('in the log summary', () {
      expect(
        byName(summarizeEvents(events)['providers']),
        unorderedEquals(expected),
      );
    });
  });
}
