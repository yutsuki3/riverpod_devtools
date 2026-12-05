// Riverpod fires didDisposeProvider both when a provider is removed and when it
// merely recomputes. When the recomputed value is equal no later event follows,
// so the two must be told apart or the live provider reads as disposed.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/riverpod_devtools.dart';

class CounterNotifier extends Notifier<int> {
  @override
  int build() => 1;

  void set(int value) => state = value;
}

void main() {
  late RiverpodDevToolsObserver observer;
  late ProviderContainer container;

  setUp(() {
    observer = RiverpodDevToolsObserver();
    container = ProviderContainer(observers: [observer]);
  });

  Iterable<Object?> snapshotNames() =>
      observer.providerSnapshotForTesting.map((e) => e['provider']);

  List<Map<String, Object?>> disposals(String name) =>
      observer.bufferedEventsForTesting
          .where((e) =>
              e['type'] == 'provider_disposed' && e['provider'] == name)
          .toList();

  testWidgets('a recompute to an equal value stays alive', (tester) async {
    addTearDown(container.dispose);
    final counter =
        NotifierProvider<CounterNotifier, int>(CounterNotifier.new);
    final positive =
        Provider<bool>((ref) => ref.watch(counter) > 0, name: 'positive');
    container.listen(positive, (_, __) {});
    await tester.pump(const Duration(milliseconds: 50));
    if (observer.cannotDetectRecomputeForTesting) {
      markTestSkipped('Riverpod 3.0-3.2 has no didUnmountProvider');
      return;
    }

    container.read(counter.notifier).set(2);
    await tester.pump(const Duration(milliseconds: 50));

    expect(snapshotNames(), contains('positive'));
    expect(disposals('positive'), isNotEmpty);
    expect(disposals('positive').map((e) => e['stateReset']),
        everyElement(isTrue));
    final seqs = [
      for (final e in observer.bufferedEventsForTesting) e['seq'] as int,
    ];
    expect(seqs, [for (var i = 0; i < seqs.length; i++) seqs.first + i],
        reason: 'seq stays in post order, without holes');
  });

  testWidgets('a dependency change to a provider nothing listens to keeps '
      'it alive', (tester) async {
    addTearDown(container.dispose);
    final counter =
        NotifierProvider<CounterNotifier, int>(CounterNotifier.new);
    final doubled =
        Provider<int>((ref) => ref.watch(counter) * 2, name: 'doubled');
    container.read(doubled);
    await tester.pump(const Duration(milliseconds: 50));
    if (observer.cannotDetectRecomputeForTesting) {
      markTestSkipped('Riverpod 3.0-3.2 has no didUnmountProvider');
      return;
    }

    // Riverpod disposes `doubled`'s state but keeps it until the next read.
    container.read(counter.notifier).set(2);
    await tester.pump(const Duration(milliseconds: 50));

    expect(snapshotNames(), contains('doubled'));
    expect(disposals('doubled').map((e) => e['stateReset']),
        everyElement(isTrue));
    expect(container.read(doubled), 4);
  });

  testWidgets('an unlistened autoDispose provider removed right after a '
      'dependency change is a disposal', (tester) async {
    addTearDown(container.dispose);
    final counter =
        NotifierProvider<CounterNotifier, int>(CounterNotifier.new);
    final other =
        NotifierProvider<CounterNotifier, int>(CounterNotifier.new, name: 'o');
    final auto = Provider.autoDispose<int>((ref) => ref.watch(counter),
        name: 'autoDoubled');
    container.read(other);
    container.read(auto); // nothing listens: Riverpod removes it soon
    container.read(counter.notifier).set(2); // disposes its state first
    container.read(other.notifier).set(5); // any later event
    await tester.pump(const Duration(milliseconds: 50));
    if (observer.cannotDetectRecomputeForTesting) {
      markTestSkipped('Riverpod 3.0-3.2 has no didUnmountProvider');
      return;
    }

    expect(snapshotNames(), isNot(contains('autoDoubled')));
  });

  testWidgets('an autoDispose removal is still a disposal', (tester) async {
    addTearDown(container.dispose);
    final auto = Provider.autoDispose<int>((ref) => 1, name: 'auto');
    container.listen(auto, (_, __) {}).close();
    await tester.pump(const Duration(milliseconds: 50));

    expect(snapshotNames(), isNot(contains('auto')));
    expect(disposals('auto'), hasLength(1));
    expect(disposals('auto').single.containsKey('stateReset'), isFalse);
  });

  testWidgets('disposing the container is still a disposal', (tester) async {
    final a = Provider<int>((ref) => 1, name: 'a');
    final b = Provider<int>((ref) => ref.watch(a), name: 'b');
    container.listen(b, (_, __) {});
    await tester.pump(const Duration(milliseconds: 50));

    container.dispose();
    await tester.pump(const Duration(milliseconds: 50));

    expect(snapshotNames(), isEmpty);
    for (final name in ['a', 'b']) {
      expect(disposals(name), hasLength(1));
      expect(disposals(name).single.containsKey('stateReset'), isFalse);
    }
  });
}
