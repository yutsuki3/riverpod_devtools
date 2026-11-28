// The DevTools command extension is one per isolate, while an app may run
// several observers. A command must reach the one that holds the provider.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/riverpod_devtools.dart';

class Counter extends Notifier<int> {
  @override
  int build() => 0;

  void increment() => state++;
}

void main() {
  setUp(RiverpodDevToolsObserver.resetSnapshotSourcesForTesting);

  NotifierProvider<Counter, int> counter(String name) =>
      NotifierProvider<Counter, int>(Counter.new, name: name);

  /// A container with its own observer, whose [provider] holds 1.
  ProviderContainer containerWith(NotifierProvider<Counter, int> provider) {
    final container =
        ProviderContainer(observers: [RiverpodDevToolsObserver()]);
    container.listen(provider, (_, __) {});
    container.read(provider.notifier).increment();
    return container;
  }

  Map<String, Object?> invalidate(String name) =>
      RiverpodDevToolsObserver.devToolsCommandForTesting('invalidate', name);

  testWidgets('reaches a provider held by an earlier observer', (tester) async {
    final a = counter('a');
    final b = counter('b');
    final first = containerWith(a);
    final second = containerWith(b);
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    await tester.pump(const Duration(milliseconds: 150));

    expect(invalidate('a')['status'], 'ok');
    expect(invalidate('b')['status'], 'ok');
    await tester.pump(const Duration(milliseconds: 150));

    expect(first.read(a), 0);
    expect(second.read(b), 0);
  });

  testWidgets('a name live in two observers is refused, not guessed',
      (tester) async {
    final shared = counter('shared');
    final first = containerWith(shared);
    final second = containerWith(shared);
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    await tester.pump(const Duration(milliseconds: 150));

    final result = invalidate('shared');
    await tester.pump(const Duration(milliseconds: 150));

    expect(result['status'], 'error');
    expect(result['message'], contains('2 containers'));
    expect(first.read(shared), 1);
    expect(second.read(shared), 1);
  });

  testWidgets('a disposed container does not make a name ambiguous',
      (tester) async {
    // e.g. a ProviderScope recreated on logout.
    final provider = counter('session');
    containerWith(provider).dispose();
    final current = containerWith(provider);
    addTearDown(current.dispose);
    await tester.pump(const Duration(milliseconds: 150));

    expect(invalidate('session')['status'], 'ok');
    await tester.pump(const Duration(milliseconds: 150));

    expect(current.read(provider), 0);
  });

  testWidgets('an unknown name still reports unknown', (tester) async {
    final container = containerWith(counter('a'));
    addTearDown(container.dispose);
    await tester.pump(const Duration(milliseconds: 150));

    final result = invalidate('nope');

    expect(result['status'], 'error');
    expect(result['message'], contains('unknown'));
  });
}
