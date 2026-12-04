import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/riverpod_devtools.dart';

/// #176: an observer constructed in a build method on every rebuild is never
/// attached after the first, so it must not take one of the 10 ports.
/// (Kept apart from the real-socket tests: the widget binding mocks
/// HttpClient for the whole file.)
void main() {
  testWidgets('observers made in a rebuilt build method take no port',
      (tester) async {
    final observers = <RiverpodDevToolsObserver>[];
    final counter = Provider((ref) => 0, name: 'counter');
    late StateSetter rebuild;
    await tester.pumpWidget(StatefulBuilder(builder: (context, setState) {
      rebuild = setState;
      final observer = RiverpodDevToolsObserver();
      observers.add(observer);
      return ProviderScope(
        observers: [observer],
        child: Consumer(
          builder: (context, ref, _) => Text(
            '${ref.watch(counter)}',
            textDirection: TextDirection.ltr,
          ),
        ),
      );
    }));
    for (var i = 0; i < 12; i++) {
      rebuild(() {});
      await tester.pump();
    }

    expect(observers, hasLength(13));
    expect(
      observers.where((o) => o.httpServerStartedForTesting),
      hasLength(1),
    );
  });
}
