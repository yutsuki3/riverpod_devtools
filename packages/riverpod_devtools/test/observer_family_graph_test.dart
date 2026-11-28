// #142: static data is per definition (`fam`), runtime events per instance
// (`fam(1)`); the two have to be matched.
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/riverpod_devtools.dart';

void main() {
  setUp(() {
    RiverpodDevToolsRegistry.instance
      ..clear()
      ..loadFromJson(jsonEncode({
        'providers': [
          {'name': 'fam', 'dependencies': []},
          {
            'name': 'dep',
            'dependencies': [
              {
                'providerName': 'fam',
                'type': 'watch',
                'location': {'file': 'x', 'line': 1, 'column': 1},
              },
            ],
          },
        ],
      }));
  });
  tearDown(() => RiverpodDevToolsRegistry.instance.clear());

  testWidgets('a family update triggers, and the graph has one family node',
      (tester) async {
    final observer = RiverpodDevToolsObserver();
    final container = ProviderContainer(observers: [observer]);
    addTearDown(container.dispose);
    final source = Provider.family<int, int>((ref, id) => id, name: 'fam');
    final dep = Provider<int>(
        (ref) => ref.watch(source(1)) + ref.watch(source(2)), name: 'dep');
    container.listen(dep, (_, __) {});
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      observer.graphForTesting()['nodes'],
      [
        {'name': 'dep', 'status': 'active', 'hasStaticMetadata': true},
        {
          'name': 'fam',
          'status': 'active',
          'hasStaticMetadata': true,
          'instances': 2,
        },
      ],
    );
    // Focusing an instance finds its definition's sub-graph.
    final focused = observer.graphForTesting(focus: 'fam(1)');
    expect((focused['nodes']! as List).map((n) => (n as Map)['name']),
        ['dep', 'fam']);
    expect(focused['edges'], hasLength(1));
  });
}
