// An app with more providers than the command-target cap must not lose
// track of the ones that are still alive.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/riverpod_devtools.dart';

class Counter extends Notifier<int> {
  @override
  int build() => 0;

  void set(int value) => state = value;
}

final counter = NotifierProvider<Counter, int>(Counter.new, name: 'counter');

final item = Provider.family<int, int>((ref, i) => i, name: 'item');

final churn = Provider.autoDispose.family<int, int>(
  (ref, i) => i,
  name: 'churn',
);

void main() {
  late RiverpodDevToolsObserver observer;
  late ProviderContainer container;

  setUp(() {
    RiverpodDevToolsObserver.resetSnapshotSourcesForTesting();
    observer = RiverpodDevToolsObserver();
    container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);
  });

  List<Map<String, Object?>> entriesNamed(String name) => [
    for (final e in observer.providerSnapshotForTesting)
      if (e['provider'] == name) e,
  ];

  testWidgets('a live provider keeps its id and stays a command target '
      'after thousands of newer providers', (tester) async {
    container.listen(counter, (_, __) {});
    final id = entriesNamed('counter').single['instanceId'];

    for (var i = 0; i < 3000; i++) {
      container.read(item(i));
    }
    container.read(counter.notifier).set(1);
    await tester.pump();

    final entries = entriesNamed('counter');
    expect(entries, hasLength(1), reason: 'no second entry for one provider');
    expect(entries.single['instanceId'], id);
    expect((entries.single['value']! as Map)['string'], '1');
    expect(entries.single['nameIsUnique'], isNot(false));

    expect(observer.executeCommand('set', 'counter', 5)['status'], 'ok');
    expect(
      observer.executeCommand('refresh', 'item(0)')['status'],
      'ok',
      reason: 'the oldest live family instance is still a target',
    );
    expect(container.read(counter), 5);
    // Let Riverpod 2.x run the refresh it scheduled.
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('disposed providers are still forgotten, so memory stays '
      'bounded', (tester) async {
    for (var i = 0; i < 3000; i++) {
      container.listen(churn(i), (_, __) {}).close();
      // Riverpod disposes an unused autoDispose provider on a zero timer.
      await tester.pump(const Duration(milliseconds: 1));
    }
    expect(
      observer.executeCommand('refresh', 'churn(0)')['status'],
      'error',
      reason: 'the oldest disposed instance was evicted',
    );
    expect(
      observer.executeCommand('refresh', 'churn(2999)')['status'],
      'ok',
      reason:
          'a recently disposed one is kept, so a second invalidate '
          'still works',
    );
    // Let the refreshed autoDispose instance go again.
    await tester.pump(const Duration(milliseconds: 50));
  });
}
