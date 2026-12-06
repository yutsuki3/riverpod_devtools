import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/riverpod_devtools.dart';

class CounterNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void increment() {
    state++;
  }
}

final counterProvider = NotifierProvider<CounterNotifier, int>(
  CounterNotifier.new,
  name: 'counterProvider',
);

class _ListNotifier extends Notifier<List<int>> {
  @override
  List<int> build() => [1, 2];
}

class DoubleNotifier extends Notifier<double> {
  @override
  double build() => 0;
}

void main() {
  setUp(() => RiverpodDevToolsRegistry.instance.clear());
  tearDown(() => RiverpodDevToolsRegistry.instance.clear());

  testWidgets('invalidate rebuilds a listened provider and resets its state',
      (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    final counterProvider = NotifierProvider<CounterNotifier, int>(
      CounterNotifier.new,
      name: 'counterProvider',
    );

    container.listen(counterProvider, (_, __) {});
    container.read(counterProvider.notifier).increment();
    expect(container.read(counterProvider), 1);

    final result = observer.executeCommand('invalidate', 'counterProvider');
    await tester.pump(const Duration(milliseconds: 150));

    expect(result['status'], 'ok');
    expect(container.read(counterProvider), 0);
  });

  testWidgets('refresh rebuilds immediately even without listeners',
      (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    var buildCount = 0;
    final countingProvider = Provider<int>(
      (ref) => ++buildCount,
      name: 'countingProvider',
    );

    container.read(countingProvider);
    expect(buildCount, 1);

    final result = observer.executeCommand('refresh', 'countingProvider');
    await tester.pump(const Duration(milliseconds: 150));

    expect(result['status'], 'ok');
    expect(buildCount, 2);
  });

  testWidgets('the resulting rebuild is visible in the event log',
      (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    final counterProvider = NotifierProvider<CounterNotifier, int>(
      CounterNotifier.new,
      name: 'counterProvider',
    );
    container.listen(counterProvider, (_, __) {});
    await tester.pump(const Duration(milliseconds: 150));

    final eventsBefore = observer.bufferedEventsForTesting.length;
    observer.executeCommand('refresh', 'counterProvider');
    await tester.pump(const Duration(milliseconds: 150));

    expect(
      observer.bufferedEventsForTesting.length,
      greaterThan(eventsBefore),
    );
  });

  testWidgets('a provider can be invalidated repeatedly in a row',
      (tester) async {
    // Regression: invalidate/refresh disposes the provider, and its rebuild
    // is not always reported back before the next command, so tracking
    // "what is live right now" made a second command report the provider as
    // gone. The command now targets the stable provider definition.
    final observer = RiverpodDevToolsObserver();

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: ProviderContainer(observers: [observer]),
        child: MaterialApp(
          home: Consumer(
            builder: (context, ref, _) => Text(
              '${ref.watch(counterProvider)}',
              textDirection: TextDirection.ltr,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 150));

    for (final action in ['invalidate', 'refresh', 'invalidate']) {
      final result = observer.executeCommand(action, 'counterProvider');
      await tester.pump(const Duration(milliseconds: 150));
      expect(result['status'], 'ok', reason: '$action should keep working');
    }
  });

  testWidgets('unknown provider returns an error result', (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    final result = observer.executeCommand('invalidate', 'nopeProvider');
    expect(result['status'], 'error');
    expect(result['message'], contains('nopeProvider'));
  });

  testWidgets('an unknown name says why and suggests a close name',
      (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    container.listen(counterProvider, (_, __) {});
    await tester.pump(const Duration(milliseconds: 50));

    for (final action in ['invalidate', 'set']) {
      final result = observer.executeCommand(action, 'countProvider', 1);
      expect(result['status'], 'error');
      final message = result['message'] as String;
      expect(message, contains('has not created it yet'), reason: action);
      expect(message, contains('Did you mean: counterProvider?'),
          reason: action);
    }

    final unrelated = observer.executeCommand('set', 'weatherForecast', 1);
    expect(unrelated['message'], isNot(contains('Did you mean')));
  });

  testWidgets('set on an object state points to invalidate instead',
      (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    final list = NotifierProvider<_ListNotifier, List<int>>(
      _ListNotifier.new,
      name: 'listProvider',
    );
    container.listen(list, (_, __) {});
    await tester.pump(const Duration(milliseconds: 50));

    final result = observer.executeCommand('set', 'listProvider', 1);
    expect(result['supported'], false);
    final message = result['message'] as String;
    expect(message, contains('List<int>'));
    expect(message, contains('invalidate_provider'));
    expect(message, isNot(contains('v1')));
  });

  testWidgets('unknown action returns an error result', (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    final result = observer.executeCommand('explode', 'counterProvider');
    expect(result['status'], 'error');
    expect(result['message'], contains('explode'));
  });

  testWidgets(
      'a provider that has been observed stays targetable after it is '
      'disposed (the definition is stable; invalidate/refresh recreate it)',
      (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    final autoProvider = Provider.autoDispose<int>(
      (ref) => 1,
      name: 'autoProvider',
    );

    final subscription = container.listen(autoProvider, (_, __) {});
    expect(observer.executeCommand('invalidate', 'autoProvider')['status'],
        'ok');

    subscription.close();
    // Let the autoDispose cleanup run.
    await tester.pump(const Duration(milliseconds: 150));

    // Still targetable: the command acts on the stable provider definition,
    // so it succeeds rather than reporting the provider as gone.
    expect(
      observer.executeCommand('invalidate', 'autoProvider')['status'],
      'ok',
    );
  });

  testWidgets('set updates a NotifierProvider with primitive state',
      (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    final counter = NotifierProvider(
      CounterNotifier.new,
      name: 'notifierCounter',
    );
    container.listen(counter, (_, __) {});
    await tester.pump(const Duration(milliseconds: 50));

    final result = observer.executeCommand('set', 'notifierCounter', 7);
    await tester.pump(const Duration(milliseconds: 50));

    expect(result['status'], 'ok');
    expect(container.read(counter), 7);
  });

  testWidgets('set widens an int value onto a double-typed provider',
      (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    final doubleCounter = NotifierProvider(
      DoubleNotifier.new,
      name: 'doubleCounter',
    );
    container.listen(doubleCounter, (_, __) {});
    await tester.pump(const Duration(milliseconds: 50));

    final result = observer.executeCommand('set', 'doubleCounter', 5);
    await tester.pump(const Duration(milliseconds: 50));

    expect(result['status'], 'ok');
    expect(result['value'], 5.0);
    expect(container.read(doubleCounter), 5.0);
  });

  testWidgets('set rejects a provider without a writable notifier',
      (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    final plain = Provider((ref) => 1, name: 'plain');
    container.listen(plain, (_, __) {});
    await tester.pump(const Duration(milliseconds: 50));

    final result = observer.executeCommand('set', 'plain', 5);
    expect(result['status'], 'error');
    expect(result['supported'], false);
    expect(container.read(plain), 1); // unchanged
  });

  testWidgets('set rejects a non-primitive value', (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    final counter = NotifierProvider(CounterNotifier.new, name: 'counter');
    container.listen(counter, (_, __) {});
    await tester.pump(const Duration(milliseconds: 50));

    final result = observer.executeCommand('set', 'counter', [1, 2, 3]);
    expect(result['status'], 'error');
    expect(result['supported'], false);
    expect(container.read(counter), 0); // unchanged
  });

  testWidgets('set rejects a value whose type does not match the state',
      (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    final counter = NotifierProvider(CounterNotifier.new, name: 'counter');
    container.listen(counter, (_, __) {});
    await tester.pump(const Duration(milliseconds: 50));

    final result = observer.executeCommand('set', 'counter', 'not-an-int');
    expect(result['status'], 'error');
    expect(container.read(counter), 0); // unchanged
  });

  testWidgets('set on an unknown provider returns an error', (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    final result = observer.executeCommand('set', 'nopeProvider', 1);
    expect(result['status'], 'error');
  });

  testWidgets(
      'a refresh that rebuilds to an equal value keeps the provider in the '
      'snapshot (Riverpod emits no update for it)', (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    final counter = NotifierProvider(CounterNotifier.new, name: 'counter');
    container.listen(counter, (_, __) {});
    await tester.pump(const Duration(milliseconds: 50));

    final result = observer.executeCommand('refresh', 'counter');
    await tester.pump(const Duration(milliseconds: 150));

    expect(result['status'], 'ok');
    final names = observer.providerSnapshotForTesting.map((e) => e['provider']);
    expect(names, contains('counter'));
  });

  testWidgets(
      'an autoDispose provider that loses its listener leaves the snapshot',
      (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    final auto = Provider.autoDispose<int>((ref) => 1, name: 'auto');
    container.listen(auto, (_, __) {}).close();
    await tester.pump(const Duration(milliseconds: 50));

    final names = observer.providerSnapshotForTesting.map((e) => e['provider']);
    expect(names, isNot(contains('auto')));
  });

  testWidgets('disposing the container removes its providers from the snapshot',
      (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);

    final counter = NotifierProvider(CounterNotifier.new, name: 'counter');
    container.listen(counter, (_, __) {});
    await tester.pump(const Duration(milliseconds: 50));
    expect(observer.providerSnapshotForTesting, isNotEmpty);

    container.dispose();
    // Riverpod 2.x classifies the disposal asynchronously.
    await tester.pump();

    expect(observer.providerSnapshotForTesting, isEmpty);
  });

  testWidgets(
      'only a command-driven disposal is posted with stateReset, so DevTools '
      'can keep the provider active', (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);

    final counter = NotifierProvider(CounterNotifier.new, name: 'counter');
    container.listen(counter, (_, __) {});
    await tester.pump(const Duration(milliseconds: 50));
    Iterable<Object?> flags() => observer.bufferedEventsForTesting
        .where((e) => e['type'] == 'provider_disposed')
        .map((e) => e['stateReset']);

    observer.executeCommand('invalidate', 'counter');
    await tester.pump(const Duration(milliseconds: 150));
    expect(flags(), isNotEmpty);
    expect(flags(), everyElement(isTrue));

    container.dispose();
  });

  testWidgets('a real disposal carries no stateReset', (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    final auto = Provider.autoDispose<int>((ref) => 1, name: 'auto');
    container.listen(auto, (_, __) {}).close();
    await tester.pump(const Duration(milliseconds: 50));

    final disposed = observer.bufferedEventsForTesting
        .where((e) => e['type'] == 'provider_disposed');
    expect(disposed, isNotEmpty);
    expect(disposed.where((e) => e.containsKey('stateReset')), isEmpty);
  });
}
