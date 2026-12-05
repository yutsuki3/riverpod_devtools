import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools_extension/src/models/event_type.dart';
import 'package:riverpod_devtools_extension/src/models/provider_event.dart';
import 'package:riverpod_devtools_extension/src/models/provider_info.dart';
import 'package:riverpod_devtools_extension/src/providers/inspector_notifier.dart';
import 'package:riverpod_devtools_extension/src/utils/provider_stats.dart';
import 'package:riverpod_devtools_extension/src/widgets/detail_panel/activity_section.dart';
import 'package:riverpod_devtools_extension/src/widgets/detail_panel/detail_panel.dart';

ProviderStats _stats({
  int total = 3,
  double rate = 0.3,
  Duration? maxLoad,
  int churn = 0,
}) =>
    ProviderStats(
      providerName: 'p',
      totalUpdateCount: total,
      recentUpdateCount: (rate * 10).round(),
      updatesPerSecond: rate,
      minLoadDuration: maxLoad == null ? null : const Duration(milliseconds: 500),
      avgLoadDuration: maxLoad == null ? null : const Duration(seconds: 1),
      maxLoadDuration: maxLoad,
      loadSampleCount: maxLoad == null ? 0 : 2,
      churnCount: churn,
      updateBuckets: List.filled(kSparklineBucketCount, 0),
    );

ProviderInfo _info(String name) =>
    ProviderInfo(
      id: name,
      name: name,
      value: const {'type': 'int', 'value': 1},
      status: ProviderStatus.active,
      dependenciesSource: DependencySource.static,
    );

void main() {
  Future<void> pumpSection(WidgetTester tester, ProviderStats stats) =>
      tester.pumpWidget(MaterialApp(
        home: Scaffold(body: ActivitySection(stats: stats)),
      ));

  testWidgets('shows updates, load times and re-creations', (tester) async {
    await pumpSection(
      tester,
      _stats(maxLoad: const Duration(seconds: 3), churn: 2),
    );
    expect(find.text('3 updates · 0.3/s now'), findsOneWidget);
    expect(find.text('load avg 1.0s · 500ms–3.0s · 2 loads'), findsOneWidget);
    expect(find.text('re-created 2×'), findsOneWidget);
  });

  testWidgets('leaves out what never happened', (tester) async {
    await pumpSection(tester, _stats(total: 1, rate: 0));
    expect(find.text('1 update'), findsOneWidget);
    expect(find.textContaining('load'), findsNothing);
    expect(find.textContaining('re-created'), findsNothing);
  });

  test('a provider that goes quiet stops counting as hot', () async {
    final notifier = InspectorNotifier();
    addTearDown(notifier.dispose);
    // A burst dated just inside the recent window, then silence.
    final burstAt = DateTime.now().subtract(const Duration(milliseconds: 9300));
    notifier.debugSeed(providers: {'p': _info('p')}, events: [
      for (var i = 0; i < 150; i++)
        ProviderEvent(
          type: EventType.updated,
          providerId: 'p',
          providerName: 'p',
          value: {'type': 'int', 'value': i},
          timestamp: burstAt,
        ),
    ]);
    expect(notifier.providerStats.single.isHighFrequency, isTrue);

    var notified = false;
    notifier.addListener(() => notified = true);
    // No new event arrives; the age tick alone must recompute the stats.
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(notified, isTrue);
    expect(notifier.providerStats.single.isHighFrequency, isFalse);
  });

  group('detail panel', () {
    late InspectorNotifier notifier;
    var disposed = false;
    setUp(() {
      notifier = InspectorNotifier();
      disposed = false;
    });
    tearDown(() {
      if (!disposed) notifier.dispose();
    });

    Future<void> pumpPanel(WidgetTester tester,
        {List<ProviderEvent> events = const []}) async {
      notifier.debugSeed(providers: {'p': _info('p')}, events: events);
      // selectOnly toggles, so start from no selection on every pump.
      notifier
        ..clearSelection()
        ..selectOnly('p');
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(width: 420, child: DetailPanel(notifier: notifier)),
        ),
      ));
    }

    testWidgets('shows Activity once the provider has events', (tester) async {
      await pumpPanel(tester);
      expect(find.text('Activity'), findsNothing);

      await pumpPanel(tester, events: [
        ProviderEvent(
          type: EventType.updated,
          providerId: 'p',
          providerName: 'p',
          previousValue: const {'type': 'int', 'value': 0},
          value: const {'type': 'int', 'value': 1},
          timestamp: DateTime.now(),
        ),
      ]);
      expect(find.text('Activity'), findsOneWidget);
      expect(find.textContaining('1 update'), findsOneWidget);

      // Recent activity keeps a re-age timer running; widget tests require
      // it gone before tearDown, so unmount and dispose here.
      await tester.pumpWidget(const SizedBox());
      notifier.dispose();
      disposed = true;
    });

    testWidgets('Show in graph opens the graph on this provider',
        (tester) async {
      await pumpPanel(tester);
      await tester.tap(find.text('Show in graph'));
      await tester.pump();
      // Already the only selection: the button must keep it (a plain
      // selectOnly would toggle it off and leave the graph unfocused).
      expect(notifier.state.viewMode, InspectorViewMode.graph);
      expect(notifier.state.selectedProviderNames, {'p'});
    });

    testWidgets('Show in graph is hidden beside the graph', (tester) async {
      notifier.setViewMode(InspectorViewMode.graph);
      await pumpPanel(tester);
      expect(find.text('Dependencies'), findsOneWidget);
      expect(find.text('Show in graph'), findsNothing);
    });
  });
}
