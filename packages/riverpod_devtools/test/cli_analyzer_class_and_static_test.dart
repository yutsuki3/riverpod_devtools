import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/src/cli/analyzer.dart';

void main() {
  late Directory tempDir;
  late Directory previousCwd;

  setUp(() async {
    previousCwd = Directory.current;
    tempDir = await Directory.systemTemp.createTemp('riverpod_analyze_test');
    Directory.current = tempDir;
  });

  tearDown(() async {
    Directory.current = previousCwd;
    await tempDir.delete(recursive: true);
  });

  /// Analyzes [files] and returns provider name → its dependency names.
  Future<Map<String, List<String>>> analyze(Map<String, String> files) async {
    for (final entry in files.entries) {
      File('${tempDir.path}/lib/${entry.key}')
        ..createSync(recursive: true)
        ..writeAsStringSync(entry.value);
    }
    final result = await RiverpodAnalyzer().analyze();
    expect(result.success, isTrue, reason: result.error ?? '');
    final json = jsonDecode(File(result.outputPath).readAsStringSync()) as Map;
    return {
      for (final p in json['providers'] as List)
        (p as Map)['name'] as String: [
          for (final d in p['dependencies'] as List)
            (d as Map)['providerName'] as String,
        ]..sort(),
    };
  }

  test('a notifier class gives its provider the dependencies (#141)', () async {
    final found = await analyze({
      'providers.dart': '''
final d = NotifierProvider<MyNotifier, int>(MyNotifier.new);
final inferred = AsyncNotifierProvider.autoDispose(Other.new);
final family = NotifierProvider.family<ById, int, int>(ById.new);
final controller = StateNotifierProvider((ref) => Controller(ref));
''',
      'notifiers.dart': '''
class MyNotifier extends Notifier<int> {
  @override
  int build() => ref.watch(a);
  void bump() => this.ref.read(b.notifier).state++;
}

abstract class Base extends AsyncNotifier<int> {
  void log() => ref.read(fromBase);
}

mixin Syncing {
  void sync() => ref.read(fromMixin);
}

class Other extends Base with Syncing {
  Future<int> build() async => ref.watch(c.future);
}

class ById extends FamilyNotifier<int, int> {
  int build(int arg) => ref.watch(a);
}

class Controller extends StateNotifier<int> {
  Controller(this._ref) : super(0);
  final Ref _ref;
  void load() => _ref.read(e);
}
''',
    });

    expect(found['d'], ['a', 'b']);
    expect(found['inferred'], ['c', 'fromBase', 'fromMixin']);
    expect(found['family'], ['a']);
    expect(found['controller'], ['e']);
  });

  test('a private notifier name resolves within its own file', () async {
    final found = await analyze({
      'one.dart': '''
final one = NotifierProvider<_N, int>(_N.new);
class _N extends Notifier<int> { int build() => ref.watch(a); }
''',
      'two.dart': '''
final two = NotifierProvider<_N, int>(_N.new);
class _N extends Notifier<int> { int build() => ref.watch(b); }
''',
    });

    expect(found['one'], ['a']);
    expect(found['two'], ['b']);
  });

  test('a class that is not the notifier adds nothing', () async {
    final found = await analyze({
      'providers.dart': '''
final repo = Provider((ref) => Repository(ref));
final n = NotifierProvider<N, int>(N.new);
class Repository { void f() => ref.read(a); }
class N extends Notifier<int> { int build() => Repository(ref).hashCode; }
''',
    });

    expect(found['repo'], isEmpty);
    expect(found['n'], isEmpty);
  });

  test('static fields are detected and can be referred to (#141)', () async {
    final found = await analyze({
      'repo.dart': '''
class Repo {
  static final inside = Provider((ref) => ref.watch(counterProvider));
  static final doubled = Provider((ref) => ref.watch(inside) * 2);
  final notStatic = Provider((ref) => 0);
}
''',
      'outside.dart': '''
final outside = Provider((ref) => ref.watch(Repo.inside));
final prefixed = Provider((ref) => ref.watch(r.Repo.doubled.select((v) => v)));
''',
    });

    expect(found['inside'], ['counterProvider']);
    expect(found['doubled'], ['inside']);
    expect(found['outside'], ['inside']);
    expect(found['prefixed'], ['doubled']);
    expect(found.keys, isNot(contains('notStatic')));
  });

  test('static fields that would collide are told apart', () async {
    final found = await analyze({
      'a.dart': '''
class Cart {
  static final provider = Provider((ref) => ref.watch(a));
}
class User {
  static final provider = Provider((ref) => ref.watch(b));
}
class Named {
  static final provider = Provider((ref) => 0, name: 'Named.provider');
}
final all = Provider((ref) => [
  ref.watch(Cart.provider),
  ref.watch(User.provider),
  ref.watch(Named.provider),
]);
''',
    });

    expect(found['Cart.provider'], ['a']);
    expect(found['User.provider'], ['b']);
    expect(found['Named.provider'], isEmpty);
    expect(found['all'], ['Cart.provider', 'Named.provider', 'User.provider']);
  });

  test('only Riverpod constructors count as providers (#141)', () async {
    final found = await analyze({
      'providers.dart': '''
final notAProvider = DataProviderClient();
final container = ProviderContainer();
final list = [Provider((ref) => 0)];
final factory = createProvider();
final scope = ProviderScope(child: App());
final a = Provider<int>((ref) => 0);
final b = Provider.autoDispose.family<int, int>((ref, id) => 0);
final c = rp.StateProvider.autoDispose((ref) => 0);
final d = rp.FutureProvider<int>((ref) async => 0);
final e = StreamNotifierProvider<S, int>(S.new);
final f = ChangeNotifierProvider((ref) => Model());
''',
    });

    expect(found.keys.toSet(), {'a', 'b', 'c', 'd', 'e', 'f'});
  });
}
