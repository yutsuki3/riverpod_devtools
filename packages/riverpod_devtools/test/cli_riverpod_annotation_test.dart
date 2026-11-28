import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/src/builder/provider_metadata.dart';
import 'package:riverpod_devtools/src/cli/analyzer.dart';

/// [ProviderVisitor] is purely syntactic (same as
/// [SimpleDependencyExtractor]) — `RiverpodAnalyzer.analyze()` itself now
/// drives it off a plain `parseFile` unit — so an unresolved `parseString()`
/// unit is enough to exercise it directly here.
List<ProviderMetadata> _providersFor(
  String source, {
  GeneratorNaming naming = GeneratorNaming.v3,
}) {
  final parsed = parseString(content: source, throwIfDiagnostics: false);
  final visitor = ProviderVisitor('lib/test.dart', naming: naming);
  parsed.unit.visitChildren(visitor);
  return visitor.providers;
}

void main() {
  group('ProviderVisitor - @riverpod function-based providers', () {
    test('names a function-based provider per riverpod_generator convention', () {
      final providers = _providersFor('''
@riverpod
String greeting(GreetingRef ref) => 'hi';
''');

      expect(providers, hasLength(1));
      expect(providers.single.name, 'greetingProvider');
      expect(providers.single.providerType, 'Provider');
    });

    test('recognizes the @Riverpod(...) constructor form', () {
      final providers = _providersFor('''
@Riverpod(keepAlive: true)
String greeting(GreetingRef ref) => 'hi';
''');

      expect(providers, hasLength(1));
      expect(providers.single.name, 'greetingProvider');
    });

    test('infers FutureProvider/StreamProvider from the return type', () {
      final providers = _providersFor('''
@riverpod
Future<String> asyncGreeting(AsyncGreetingRef ref) async => 'hi';

@riverpod
Stream<int> tick(TickRef ref) async* {}
''');

      expect(providers, hasLength(2));
      expect(providers[0].providerType, 'FutureProvider');
      expect(providers[1].providerType, 'StreamProvider');
    });

    test('extracts ref.watch/read/listen calls from the function body', () {
      final providers = _providersFor('''
@riverpod
String greeting(GreetingRef ref) {
  final name = ref.watch(nameProvider);
  ref.listen(loggerProvider, (prev, next) {});
  return name;
}
''');

      expect(providers.single.dependencies.map((d) => d.providerName),
          containsAll(['nameProvider', 'loggerProvider']));
    });

    test('a plain (non-annotated) function is not treated as a provider', () {
      final providers = _providersFor('String greeting() => \'hi\';');
      expect(providers, isEmpty);
    });
  });

  group('ProviderVisitor - @riverpod class-based (notifier) providers', () {
    test('names a class-based provider from the lower-camel class name', () {
      final providers = _providersFor('''
@riverpod
class VersionManager extends _\$VersionManager {
  @override
  int build() => 0;
}
''');

      expect(providers, hasLength(1));
      expect(providers.single.name, 'versionManagerProvider');
      expect(providers.single.providerType, 'NotifierProvider');
    });

    test('infers AsyncNotifierProvider/StreamNotifierProvider from build()', () {
      final providers = _providersFor('''
@riverpod
class Facility extends _\$Facility {
  @override
  Future<int> build() async => 0;
}

@riverpod
class FacilityTicker extends _\$FacilityTicker {
  @override
  Stream<int> build() async* {}
}
''');

      expect(providers, hasLength(2));
      expect(providers[0].providerType, 'AsyncNotifierProvider');
      expect(providers[1].providerType, 'StreamNotifierProvider');
    });

    test('extracts ref.watch calls from anywhere in the class body', () {
      final providers = _providersFor('''
@riverpod
class VersionManager extends _\$VersionManager {
  @override
  int build() {
    return ref.watch(configProvider);
  }
}
''');

      expect(providers.single.dependencies.single.providerName, 'configProvider');
    });

    test('a plain (non-annotated) class is not treated as a provider', () {
      final providers = _providersFor('''
class VersionManager {
  int build() => 0;
}
''');
      expect(providers, isEmpty);
    });
  });

  // #141: riverpod_generator's naming differs between 2.x and 3.x+.
  group('ProviderVisitor - generated names', () {
    const source = '''
@riverpod
class CounterNotifier extends _\$CounterNotifier {
  @override
  int build() => 0;
}

@riverpod
int fetchUserNotifier(Ref ref) => 1;

@riverpod
class TodoList extends _\$TodoList {
  @override
  int build(int id) => id;
}

@riverpod
int user(Ref ref, int id) => id;

@Riverpod(name: 'customName')
int renamed(Ref ref) => 1;
''';

    List<String> names(GeneratorNaming naming) =>
        [for (final p in _providersFor(source, naming: naming)) p.name];

    test('3.x+ strips a trailing Notifier by default', () {
      expect(names(GeneratorNaming.v3), [
        'counterProvider',
        'fetchUserProvider',
        'todoListProvider',
        'userProvider',
        'customName',
      ]);
    });

    test('2.x keeps the full name', () {
      expect(names(GeneratorNaming.v2), [
        'counterNotifierProvider',
        'fetchUserNotifierProvider',
        'todoListProvider',
        'userProvider',
        'customName',
      ]);
    });

    test('build.yaml prefix, suffix and strip pattern are applied', () {
      final naming = GeneratorNaming.fromOptions(
        majorVersion: 3,
        options: {
          'provider_name_prefix': 'my',
          'provider_name_suffix': 'Pod',
          'provider_family_name_suffix': 'Family',
          'provider_name_strip_pattern': r'^fetch',
        },
      );
      expect(names(naming), [
        'myCounterNotifierPod',
        'myUserNotifierPod',
        'todoListFamily',
        'userFamily',
        'customName',
      ]);
    });
  });
}
