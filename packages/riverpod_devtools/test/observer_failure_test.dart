import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/riverpod_devtools.dart';
import 'package:riverpod_devtools/src/mcp/compact.dart';

void main() {
  setUp(() => RiverpodDevToolsRegistry.instance.clear());
  tearDown(() => RiverpodDevToolsRegistry.instance.clear());

  testWidgets('a throwing FutureProvider produces a provider_failed event',
      (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    final failingProvider = FutureProvider<int>(
      (ref) async => throw StateError('boom'),
      name: 'failingProvider',
    );

    container.listen(failingProvider, (_, __) {});
    await tester.pump(const Duration(milliseconds: 150));

    final failed = observer.bufferedEventsForTesting.firstWhere(
      (e) => e['type'] == 'provider_failed',
    );
    expect(failed['provider'], 'failingProvider');
    expect(failed['seq'], isA<int>());

    final error = failed['error'] as Map;
    expect(error['type'], 'StateError');
    expect(error['message'], contains('boom'));
    expect(error['stackTrace'], isA<String>());
    expect((error['stackTrace'] as String), isNotEmpty);
  });

  testWidgets('the compact log links the failure to its AsyncError update',
      (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    final failingProvider = FutureProvider<int>(
      (ref) async => throw StateError('fetch failed, retry later: code 503'),
      name: 'failingProvider',
    );

    container.listen(failingProvider, (_, __) {});
    await tester.pump(const Duration(milliseconds: 150));

    final events = compactEvents(observer.bufferedEventsForTesting);
    final failed = events.singleWhere((e) => e['type'] == 'failed');
    final update = events.lastWhere(
      (e) =>
          e['type'] == 'updated' &&
          (e['value'] as Map?)?['asyncState'] == 'error',
    );
    expect(failed['sameFailureAs'], update['seq']);
    expect((update['value'] as Map)['error'],
        'Bad state: fetch failed, retry later: code 503');
  });

  testWidgets('a synchronously throwing provider produces a failed event',
      (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    final syncFailingProvider = Provider<int>(
      (ref) => throw ArgumentError('bad'),
      name: 'syncFailingProvider',
    );

    // Riverpod 3.x wraps sync init errors in a ProviderException; either
    // way reading the failed provider throws.
    expect(() => container.read(syncFailingProvider), throwsA(anything));
    await tester.pump(const Duration(milliseconds: 150));

    final failed = observer.bufferedEventsForTesting.firstWhere(
      (e) => e['type'] == 'provider_failed',
    );
    expect(failed['provider'], 'syncFailingProvider');
    expect((failed['error'] as Map)['message'], contains('bad'));
  });

  testWidgets('an error whose toString() throws is still recorded',
      (tester) async {
    final errors = <Object>[];
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);

    final badProvider = Provider<int>(
      (ref) => throw _ThrowingToString(),
      name: 'badProvider',
    );

    await runZonedGuarded(() async {
      try {
        container.read(badProvider);
      } catch (_) {}
    }, (error, _) => errors.add(error));
    await tester.pump(const Duration(milliseconds: 150));

    // The observer must not add an error of its own.
    expect(errors, isEmpty);
    final failed = observer.bufferedEventsForTesting.firstWhere(
      (e) => e['type'] == 'provider_failed',
    );
    expect(failed['provider'], 'badProvider');
    final error = failed['error'] as Map;
    expect(error['message'], '<toString() threw StateError>');
    expect(error['stackTrace'], isA<String>());

    // Riverpod 3 retries a provider that threw a non-Error. Disposing here,
    // not in a tear-down, cancels that timer before flutter_test checks for it.
    container.dispose();
  });
}

class _ThrowingToString {
  @override
  String toString() => throw StateError('toString boom');
}
