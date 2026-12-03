import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/riverpod_devtools.dart';

class _Token extends Notifier<String> {
  @override
  String build() => 'secret-1';
}

final _tokenProvider = NotifierProvider<_Token, String>(
  _Token.new,
  name: 'tokenProvider',
);
final _plainProvider = Provider<int>((ref) => 42, name: 'plainProvider');

class _Secret {
  const _Secret(this.token);
  final String token;
  @override
  String toString() => '_Secret(token: $token)';
}

final _asyncSecretProvider = FutureProvider<_Secret>(
  (ref) async => const _Secret('async-secret'),
  name: 'asyncSecretProvider',
);

Iterable<Object?> _recordedValues(RiverpodDevToolsObserver observer) => [
  for (final event in observer.bufferedEventsForTesting)
    for (final key in const ['value', 'previousValue', 'newValue'])
      // Strings are serialized under `string`, other scalars under `value`.
      if (event[key] case final Map<String, Object?> v)
        v['string'] ?? v['value'],
];

void main() {
  setUp(() => RiverpodDevToolsRegistry.instance.clear());
  tearDown(() => RiverpodDevToolsRegistry.instance.clear());

  test('redactValue replaces added and updated values', () {
    final observer = RiverpodDevToolsObserver(
      redactValue:
          (provider, value) =>
              provider == 'tokenProvider' ? '<redacted>' : value,
    );
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    container.listen(_tokenProvider, (_, __) {});
    container.read(_tokenProvider.notifier).state = 'secret-2';
    container.read(_plainProvider);

    final values = _recordedValues(observer).toList();
    expect(values, isNot(contains('secret-1')));
    expect(values, isNot(contains('secret-2')));
    expect(values, contains('<redacted>'));
    expect(values, contains('42')); // unredacted providers keep their value
    expect(
      observer.providerSnapshotForTesting.toString(),
      isNot(contains('secret')),
    );
  });

  test('a throwing redactor records a placeholder, never the value', () {
    final observer = RiverpodDevToolsObserver(
      redactValue: (_, __) => throw StateError('bug'),
    );
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    container.read(_tokenProvider);

    final values = _recordedValues(observer).toList();
    expect(values, [redactionFailedPlaceholder]);
  });

  test('mcpAccess controls whether MCP commands are accepted', () {
    expect(RiverpodDevToolsObserver().mcpCommandsDisabledForTesting, false);
    expect(
      RiverpodDevToolsObserver(
        mcpAccess: McpAccess.readOnly,
      ).mcpCommandsDisabledForTesting,
      true,
    );
    expect(
      RiverpodDevToolsObserver(
        mcpAccess: McpAccess.disabled,
      ).mcpCommandsDisabledForTesting,
      true,
    );
  });

  test('readOnly leaves DevTools commands working', () {
    final observer = RiverpodDevToolsObserver(mcpAccess: McpAccess.readOnly);
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);
    container.listen(_tokenProvider, (_, __) {});

    expect(observer.executeCommand('refresh', 'tokenProvider')['status'], 'ok');
  });

  test('async providers: the redactor sees the data, async state is kept',
      () async {
    final seen = <Object?>[];
    final observer = RiverpodDevToolsObserver(
      redactValue: (provider, value) {
        seen.add(value);
        return value is _Secret ? '<redacted>' : value;
      },
    );
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);

    container.listen(_asyncSecretProvider, (_, __) {});
    await container.read(_asyncSecretProvider.future);

    expect(seen.whereType<AsyncValue<Object?>>(), isEmpty);
    final recorded = observer.bufferedEventsForTesting.toString();
    expect(recorded, isNot(contains('async-secret')));
    final states = [
      for (final event in observer.bufferedEventsForTesting)
        for (final key in const ['value', 'newValue'])
          if (event[key] case final Map<String, Object?> v) v['asyncState'],
    ];
    expect(states, containsAll(['loading', 'data']));
  });
}
