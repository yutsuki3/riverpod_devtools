import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/riverpod_devtools.dart';

class CounterNotifier extends Notifier<int> {
  @override
  int build() => 1;

  void set(int value) => state = value;
}

void main() {
  // #147: DevTools opened after the app started (or after a hot restart)
  // loads what already exists instead of waiting for new events.
  testWidgets('the DevTools snapshot has live providers and buffered events',
      (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    final counter = NotifierProvider<CounterNotifier, int>(
      CounterNotifier.new,
      name: 'counter',
    );
    final auto = Provider.autoDispose<int>((ref) => 1, name: 'auto');
    container.listen(counter, (_, __) {});
    container.listen(auto, (_, __) {}).close();
    container.read(counter.notifier).set(2);
    await tester.pump(const Duration(milliseconds: 50));

    final snapshot = observer.devToolsSnapshotForTesting();
    // It travels as a service-extension response: plain JSON.
    final decoded =
        jsonDecode(jsonEncode(snapshot)) as Map<String, Object?>;

    expect(decoded['version'], 1);
    final providers = decoded['providers']! as List;
    expect(providers.map((p) => (p as Map)['provider']), ['counter']);
    final counterEntry = providers.single as Map;
    expect(counterEntry['status'], 'active');
    expect((counterEntry['value'] as Map)['string'], '2');
    // Same dependency fields as an added event, for the detail panel.
    expect(counterEntry['dependenciesSource'], isNotNull);
    expect(counterEntry['instanceId'], isNotNull);

    final events = (decoded['events']! as List).cast<Map>();
    expect(events.map((e) => e['type']), containsAllInOrder([
      'provider_added',
      'provider_updated',
    ]));
    final seqs = [for (final e in events) e['seq'] as int];
    expect(seqs, [...seqs]..sort(), reason: 'oldest first, by seq');
    expect(
      events.map((e) => e['provider']).toSet(),
      containsAll(['counter', 'auto']),
    );
  });

  testWidgets('an observer that never observes does not hide the one that does',
      (tester) async {
    RiverpodDevToolsObserver.resetSnapshotSourcesForTesting();
    final used = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [used]);
    addTearDown(container.dispose);
    container.listen(Provider<int>((ref) => 1, name: 'a'), (_, __) {});
    await tester.pump(const Duration(milliseconds: 50));

    // e.g. `observers: [RiverpodDevToolsObserver()]` inside a build method:
    // ProviderScope keeps the first one, later instances are never attached.
    RiverpodDevToolsObserver();

    final providers = RiverpodDevToolsObserver
        .devToolsSnapshotExtensionResultForTesting()['providers']! as List;
    expect(providers.map((p) => (p as Map)['provider']), ['a']);
  });

  testWidgets('the snapshot merges every observer, oldest event first',
      (tester) async {
    RiverpodDevToolsObserver.resetSnapshotSourcesForTesting();
    final first = ProviderContainer(observers: [RiverpodDevToolsObserver()]);
    final second = ProviderContainer(observers: [RiverpodDevToolsObserver()]);
    addTearDown(first.dispose);
    addTearDown(second.dispose);

    first.listen(Provider<int>((ref) => 1, name: 'a'), (_, __) {});
    // Event timestamps come from the real clock.
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)));
    second.listen(Provider<int>((ref) => 2, name: 'b'), (_, __) {});
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)));
    first.listen(Provider<int>((ref) => 3, name: 'c'), (_, __) {});
    await tester.pump();

    final snapshot =
        RiverpodDevToolsObserver.devToolsSnapshotExtensionResultForTesting();
    List<Object?> names(String key) => [
          for (final e in snapshot[key]! as List) (e as Map)['provider'],
        ];
    expect(names('providers'), unorderedEquals(['a', 'b', 'c']));
    expect(names('events'), ['a', 'b', 'c']);
  });

  testWidgets('a large log is cut to the newest events and says how many',
      (tester) async {
    RiverpodDevToolsObserver.resetSnapshotSourcesForTesting();
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);
    // Each value serializes to about 400 KB.
    final big = NotifierProvider<_BigList, List<String>>(
      _BigList.new,
      name: 'big',
    );
    container.listen(big, (_, __) {});
    for (var i = 1; i <= 20; i++) {
      container.read(big.notifier).bump(i);
    }
    await tester.pump(const Duration(milliseconds: 50));

    final snapshot =
        RiverpodDevToolsObserver.devToolsSnapshotExtensionResultForTesting();
    final events = (snapshot['events']! as List).cast<Map>();
    final total = observer.bufferedEventsForTesting.length;

    expect(jsonEncode(events).length, lessThan(4200000));
    expect(events, isNotEmpty);
    expect(events.length, lessThan(total));
    expect(snapshot['omittedEvents'], total - events.length);
    // The newest are kept, and current values come with the providers.
    expect(events.last['seq'], observer.bufferedEventsForTesting.last['seq']);
    expect((snapshot['providers']! as List), hasLength(1));
  });

  testWidgets('a small log is sent whole', (tester) async {
    RiverpodDevToolsObserver.resetSnapshotSourcesForTesting();
    final container =
        ProviderContainer(observers: [RiverpodDevToolsObserver()]);
    addTearDown(container.dispose);
    container.listen(Provider<int>((ref) => 1, name: 'a'), (_, __) {});
    await tester.pump(const Duration(milliseconds: 50));

    final snapshot =
        RiverpodDevToolsObserver.devToolsSnapshotExtensionResultForTesting();
    expect(snapshot['events'], hasLength(1));
    expect(snapshot['omittedEvents'], 0);
  });
}

class _BigList extends Notifier<List<String>> {
  @override
  List<String> build() => _list(0);

  void bump(int v) => state = _list(v);

  List<String> _list(int v) => List.generate(100, (i) => '$v-$i-${'x' * 2000}');
}
