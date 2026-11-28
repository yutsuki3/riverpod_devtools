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
}
