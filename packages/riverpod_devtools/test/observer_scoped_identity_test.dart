// #145: one provider overridden in a child container is a separate instance.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/riverpod_devtools.dart';

class Counter extends Notifier<int> {
  Counter([this.initial = 0]);
  final int initial;

  @override
  int build() => initial;

  void set(int value) => state = value;
}

final scoped = NotifierProvider<Counter, int>(
  Counter.new,
  name: 'scoped',
  dependencies: const [],
);

void main() {
  late RiverpodDevToolsObserver observer;
  late ProviderContainer root;

  setUp(() {
    RiverpodDevToolsObserver.resetSnapshotSourcesForTesting();
    observer = RiverpodDevToolsObserver();
    root = ProviderContainer(observers: [observer]);
  });

  ProviderContainer childOf(ProviderContainer parent) => ProviderContainer(
        parent: parent,
        // Riverpod 2.x does not hand the parent's observers to a child.
        observers: [observer],
        overrides: [scoped.overrideWith(() => Counter(100))],
      );

  Map<Object?, Object?> snapshot() => {
        for (final e in observer.providerSnapshotForTesting)
          e['instanceId']: (e['value']! as Map)['string'],
      };

  testWidgets('a child override is its own entry and leaves the parent alone',
      (tester) async {
    addTearDown(root.dispose);
    root.listen(scoped, (_, __) {});
    final child = childOf(root);
    child.listen(scoped, (_, __) {});
    await tester.pump(const Duration(milliseconds: 50));

    expect(snapshot().values, unorderedEquals(['0', '100']));
    expect(observer.providerSnapshotForTesting.map((e) => e['nameIsUnique']),
        everyElement(isFalse),
        reason: 'both entries say the name is shared, including the first');

    child.dispose();
    await tester.pump(const Duration(milliseconds: 50));

    expect(snapshot().values, ['0']);
    expect(observer.providerSnapshotForTesting.single['nameIsUnique'], isNot(isFalse));
  });

  testWidgets('once the child is gone the name targets the parent again',
      (tester) async {
    addTearDown(root.dispose);
    root.listen(scoped, (_, __) {});
    root.read(scoped.notifier).set(7);
    final child = childOf(root);
    child.listen(scoped, (_, __) {});
    await tester.pump(const Duration(milliseconds: 50));

    final both = observer.executeCommand('invalidate', 'scoped');
    expect(both['ambiguous'], isTrue);
    expect(both['candidates'], hasLength(2));

    child.dispose();
    await tester.pump(const Duration(milliseconds: 50));
    final after = observer.executeCommand('invalidate', 'scoped');
    await tester.pump(const Duration(milliseconds: 150));

    expect(after['status'], 'ok');
    expect(root.read(scoped), 0);
  });

  testWidgets('an instanceId targets exactly one of them', (tester) async {
    addTearDown(root.dispose);
    root.listen(scoped, (_, __) {});
    root.read(scoped.notifier).set(7);
    final child = childOf(root);
    addTearDown(child.dispose);
    child.listen(scoped, (_, __) {});
    await tester.pump(const Duration(milliseconds: 50));
    final childId = snapshot().entries.firstWhere((e) => e.value == '100').key!;

    observer.executeCommand('set', childId as String, 5);
    await tester.pump(const Duration(milliseconds: 50));

    expect(child.read(scoped), 5);
    expect(root.read(scoped), 7);
  });

  testWidgets('instanceIds do not repeat across observers', (tester) async {
    addTearDown(root.dispose);
    final other = RiverpodDevToolsObserver();
    final second = ProviderContainer(observers: [other]);
    addTearDown(second.dispose);
    root.listen(scoped, (_, __) {});
    second.listen(scoped, (_, __) {});
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      observer.providerSnapshotForTesting.single['instanceId'],
      isNot(other.providerSnapshotForTesting.single['instanceId']),
    );
  });
}
