import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools_extension/src/models/event_type.dart';
import 'package:riverpod_devtools_extension/src/models/provider_event.dart';
import 'package:riverpod_devtools_extension/src/models/provider_info.dart';
import 'package:riverpod_devtools_extension/src/providers/inspector_notifier.dart';

ProviderEvent _updateEvent(
  String provider,
  int seq, {
  List<TriggerRef> triggeredBy = const [],
}) {
  return ProviderEvent(
    type: EventType.updated,
    providerId: provider,
    providerName: provider,
    timestamp: DateTime.fromMillisecondsSinceEpoch(1000 + seq),
    seq: seq,
    triggeredBy: triggeredBy,
  );
}

void main() {
  group('InspectorNotifier', () {
    late InspectorNotifier notifier;

    setUp(() {
      notifier = InspectorNotifier();
    });

    tearDown(() {
      notifier.dispose();
    });

    test('decodes an ambiguous dependency source with its files (#172)', () {
      notifier.handleExtensionEvent('riverpod:provider_added', {
        'provider': '_filter',
        'providerId': 'p1',
        'seq': 1,
        'value': {'type': 'int', 'value': 1},
        'dependencies': const <String>[],
        'dependenciesSource': 'ambiguous',
        'dependenciesAmbiguousIn': const ['lib/a.dart', 'lib/b.dart'],
      });

      final provider = notifier.state.providers['_filter']!;
      expect(provider.dependenciesSource, DependencySource.ambiguous);
      expect(provider.dependenciesAmbiguousIn, ['lib/a.dart', 'lib/b.dart']);
    });

    test('a state-reset disposal is logged but keeps the provider active', () {
      Map<String, dynamic> data(int seq, [Map<String, dynamic>? extra]) => {
            'provider': 'doubled',
            'providerId': 'p1',
            'seq': seq,
            ...?extra,
          };
      notifier.handleExtensionEvent(
          'riverpod:provider_added', data(1, {'value': 6}));

      notifier.handleExtensionEvent(
          'riverpod:provider_disposed', data(2, {'stateReset': true}));

      // Riverpod sends no update when the rebuild yields an equal value, so
      // nothing later would revive a provider marked disposed here.
      expect(notifier.state.providers['doubled']!.status, ProviderStatus.active);
      expect(notifier.state.events.first.type, EventType.disposed);
      expect(notifier.state.events.first.isStateReset, isTrue);

      notifier.handleExtensionEvent('riverpod:provider_disposed', data(3));
      expect(
          notifier.state.providers['doubled']!.status, ProviderStatus.disposed);
    });

    group('resync (#147)', () {
      Map<String, dynamic> event(
        String type,
        int seq,
        String provider, [
        Map<String, dynamic> extra = const {},
      ]) =>
          {
            'type': type,
            'seq': seq,
            'provider': provider,
            'providerId': provider,
            ...extra,
          };
      Map<String, dynamic> intValue(int v) => {'type': 'int', 'string': '$v'};

      Map<String, dynamic> snapshot() => {
            'version': 1,
            'events': [
              event('provider_added', 1, 'a', {'value': intValue(1)}),
              event('provider_updated', 2, 'a', {
                'previousValue': intValue(1),
                'newValue': intValue(2),
              }),
            ],
            'providers': [
              {
                'provider': 'a',
                'providerId': 'a',
                'status': 'active',
                'value': intValue(2),
                'seq': 2,
              },
              // Its events were evicted from the app's buffer.
              {
                'provider': 'old',
                'providerId': 'old',
                'status': 'failed',
                'value': intValue(9),
                'error': {'type': 'StateError', 'message': 'boom'},
                'dependencies': ['a'],
                'dependenciesSource': 'static',
                'seq': 0,
              },
            ],
          };

      test('a snapshot restores providers and the event log', () {
        notifier.applySnapshot(snapshot());

        final providers = notifier.state.providers;
        expect(providers.keys, unorderedEquals(['a', 'old']));
        expect(providers['a']!.value['string'], '2');
        expect(notifier.state.events.map((e) => e.seq), [2, 1]);

        // A provider known only from the snapshot gets no invented event.
        final old = providers['old']!;
        expect(old.status, ProviderStatus.active);
        expect(old.lastError?['message'], 'boom');
        expect(old.dependencies, ['a']);
        expect(old.dependenciesSource, DependencySource.static);
        expect(notifier.state.events.where((e) => e.providerName == 'old'),
            isEmpty);
      });

      test('live events already covered by the snapshot are skipped', () {
        notifier.applySnapshot(snapshot());

        notifier.receiveLiveEvent('riverpod:provider_updated', event(
          'provider_updated', 2, 'a',
          {'previousValue': intValue(1), 'newValue': intValue(2)},
        ));
        expect(notifier.state.events, hasLength(2));

        notifier.receiveLiveEvent('riverpod:provider_updated', event(
          'provider_updated', 3, 'a',
          {'previousValue': intValue(2), 'newValue': intValue(3)},
        ));
        expect(notifier.state.events, hasLength(3));
        expect(notifier.state.providers['a']!.value['string'], '3');
      });

      test('observers that number their events independently are all shown',
          () {
        // e.g. two ProviderScopes, each with its own observer.
        for (var seq = 1; seq <= 3; seq++) {
          notifier.receiveLiveEvent(
            'riverpod:provider_added',
            event('provider_added', seq, 'first$seq', {'value': intValue(1)}),
          );
        }
        notifier.receiveLiveEvent(
          'riverpod:provider_added',
          event('provider_added', 1, 'second', {'value': intValue(1)}),
        );

        expect(notifier.state.providers.keys, contains('second'));
      });

      test('another provider reusing a snapshot seq is not skipped', () {
        notifier.applySnapshot(snapshot());

        notifier.receiveLiveEvent(
          'riverpod:provider_added',
          event('provider_added', 1, 'second', {'value': intValue(1)}),
        );

        expect(notifier.state.providers.keys, contains('second'));
      });

      test('current state from the app wins over what the log implies', () {
        // The provider's added/updated events were evicted: only a failure
        // is left, which carries no value.
        notifier.applySnapshot({
          'events': [
            event('provider_failed', 1500, 'p', {
              'error': {'type': 'E', 'message': 'boom'},
            }),
          ],
          'providers': [
            {
              'provider': 'p',
              'providerId': 'p',
              'status': 'failed',
              'value': intValue(42),
              'error': {'type': 'E', 'message': 'boom'},
              'dependencies': ['a'],
              'dependenciesSource': 'static',
            },
          ],
        });

        final p = notifier.state.providers['p']!;
        expect(p.value['string'], '42');
        expect(p.lastError?['message'], 'boom');
        expect(p.dependencies, ['a']);
        expect(notifier.state.events, hasLength(1));
      });

      test('remembers how many older events the app left out', () {
        notifier.applySnapshot({...snapshot(), 'omittedEvents': 850});
        expect(notifier.state.omittedEventCount, 850);

        notifier.clearEvents();
        expect(notifier.state.omittedEventCount, 0);

        notifier.applySnapshot({...snapshot(), 'omittedEvents': 3});
        notifier.resetForNewIsolate();
        expect(notifier.state.omittedEventCount, 0);
      });

      test('a live event older than an omitted-from cut is not replayed', () {
        // It happened before everything the snapshot kept, so applying it
        // after the snapshot would put back an old value.
        notifier.beginSnapshotForTesting();
        notifier.receiveLiveEvent(
          'riverpod:provider_updated',
          event('provider_updated', 1, 'a',
              {'newValue': intValue(-1), 'timestamp': 10}),
        );
        notifier.applySnapshot({
          'omittedEvents': 5,
          'events': [
            event('provider_updated', 9, 'a',
                {'newValue': intValue(9), 'timestamp': 90}),
          ],
          'providers': const [],
        });
        notifier.endSnapshotForTesting();

        expect(notifier.state.providers['a']!.value['string'], '9');
        expect(notifier.state.events, hasLength(1));
      });

      test('a new isolate starts from an empty inspector', () {
        notifier.applySnapshot(snapshot());
        notifier.selectProvider('a');

        notifier.resetForNewIsolate();

        expect(notifier.state.providers, isEmpty);
        expect(notifier.state.events, isEmpty);
        expect(notifier.state.selectedProviderNames, isEmpty);

        // seq restarts in the new isolate; its events must not be skipped.
        notifier.receiveLiveEvent(
          'riverpod:provider_added',
          event('provider_added', 1, 'fresh', {'value': intValue(5)}),
        );
        expect(notifier.state.providers.keys, ['fresh']);
      });
    });

    test('initial state is empty', () {
      expect(notifier.state.providers, isEmpty);
      expect(notifier.state.events, isEmpty);
      expect(notifier.state.selectedProviderNames, isEmpty);
      expect(notifier.state.providerSearchQuery, isEmpty);
    });

    test('updateSearchQuery updates state', () {
      notifier.updateSearchQuery('test');
      expect(notifier.state.providerSearchQuery, 'test');
    });

    test('selectProvider updates selection and active tab', () {
      const providerId = 'provider1';
      notifier.selectProvider(providerId);

      expect(notifier.state.selectedProviderNames, contains(providerId));
      expect(notifier.state.activeTabProviderName, providerId);
    });

    test('removeSelectedProvider updates selection and active tab', () {
      const p1 = 'provider1';
      const p2 = 'provider2';

      notifier.selectProvider(p1);
      notifier.selectProvider(p2);

      // Select p2, so p2 is active
      expect(notifier.state.selectedProviderNames, containsAll([p1, p2]));
      expect(notifier.state.activeTabProviderName, p2);

      // Remove p2
      notifier.removeSelectedProvider(p2);

      expect(notifier.state.selectedProviderNames, contains(p1));
      expect(notifier.state.selectedProviderNames, isNot(contains(p2)));
      // Active tab should switch to remaining provider (p1)
      expect(notifier.state.activeTabProviderName, p1);

      // Remove p1
      notifier.removeSelectedProvider(p1);
      expect(notifier.state.selectedProviderNames, isEmpty);
      expect(notifier.state.activeTabProviderName, null);
    });

    test('setActiveTab updates active tab', () {
      const p1 = 'provider1';
      notifier.selectProvider(p1);
      notifier.setActiveTab(p1);
      expect(notifier.state.activeTabProviderName, p1);
    });

    test('toggleEventExpansion updates expanded events', () {
      const eventId = 'event1';

      notifier.toggleEventExpansion(eventId);
      expect(notifier.state.expandedEventIds, contains(eventId));

      notifier.toggleEventExpansion(eventId);
      expect(notifier.state.expandedEventIds, isNot(contains(eventId)));
    });

    test('updateSplitRatios updates layout state', () {
      notifier.updateLeftSplitRatio(0.3);
      expect(notifier.state.leftSplitRatio, 0.3);

      notifier.updateRightSplitRatio(0.6);
      expect(notifier.state.rightSplitRatio, 0.6);
    });

    group('shared selection', () {
      test('selectOnly replaces any prior selection with a single provider',
          () {
        notifier.selectProvider('a');
        notifier.selectProvider('b');
        notifier.selectOnly('c');

        expect(notifier.state.selectedProviderNames, {'c'});
        expect(notifier.state.activeTabProviderName, 'c');
      });

      test('selectOnly on the sole selection deselects it', () {
        notifier.selectOnly('a');
        notifier.selectOnly('a');

        expect(notifier.state.selectedProviderNames, isEmpty);
        expect(notifier.state.activeTabProviderName, isNull);
      });

      test('clearSelection clears selection and active tab', () {
        notifier.selectProvider('a');
        notifier.selectProvider('b');
        notifier.clearSelection();

        expect(notifier.state.selectedProviderNames, isEmpty);
        expect(notifier.state.activeTabProviderName, isNull);
      });

      test('selection survives a view-mode switch (single and multi)', () {
        // Single selection persists Inspector -> Graph -> Inspector.
        notifier.selectOnly('a');
        notifier.setViewMode(InspectorViewMode.graph);
        expect(notifier.state.selectedProviderNames, {'a'});
        notifier.setViewMode(InspectorViewMode.inspector);
        expect(notifier.state.selectedProviderNames, {'a'});

        // Multi-selection persists too.
        notifier.selectProvider('b');
        expect(notifier.state.selectedProviderNames, {'a', 'b'});
        notifier.setViewMode(InspectorViewMode.graph);
        expect(notifier.state.selectedProviderNames, {'a', 'b'});
      });
    });

    test('flashProvider updates flashing state temporarily', () async {
      // Since flashProvider uses Timers, we'd need to use fake async
      // or just verify the initial state change if possible.
      // However, flashProvider logic is internal timer based.
      // We can check if it sets it initially (it might wait for first timer).
      // Actually, looking at implementation:
      // it cancels timer, sets flashingProviderName, notifies.
      // So we can check immediate state.

      const p1 = 'provider1';
      notifier.flashProvider(p1);

      expect(notifier.state.flashingProviderName, p1);
    });

    // Note: Testing actual event subscription requires mocking vm_service,
    // which is complex for this scope.
    // We implicitly trust that the logic extracted from main.dart matches
    // the previous logic, and we've verified the "pure" logic methods above.

    group('eventDepths', () {
      test('root events have no depth entry', () {
        notifier.debugSetEvents([
          _updateEvent('a', 2),
          _updateEvent('a', 1),
        ]);
        expect(notifier.eventDepths, isEmpty);
      });

      test('triggered events nest under their trigger', () {
        // Newest first, like the real event list: a(1) → b(2) → c(3).
        final a = _updateEvent('a', 1);
        final b = _updateEvent('b', 2,
            triggeredBy: [const TriggerRef(provider: 'a', seq: 1)]);
        final c = _updateEvent('c', 3,
            triggeredBy: [const TriggerRef(provider: 'b', seq: 2)]);
        notifier.debugSetEvents([c, b, a]);

        expect(notifier.eventDepths[a.id], isNull);
        expect(notifier.eventDepths[b.id], 1);
        expect(notifier.eventDepths[c.id], 2);
      });

      test('a trigger missing from the log still yields depth 1', () {
        final b = _updateEvent('b', 10,
            triggeredBy: [const TriggerRef(provider: 'a', seq: 9)]);
        notifier.debugSetEvents([b]);
        expect(notifier.eventDepths[b.id], 1);
      });

      test('depth is capped', () {
        final events = <ProviderEvent>[_updateEvent('p0', 1)];
        for (var i = 1; i < 8; i++) {
          events.add(_updateEvent('p$i', i + 1,
              triggeredBy: [TriggerRef(provider: 'p${i - 1}', seq: i)]));
        }
        notifier.debugSetEvents(events.reversed.toList());
        expect(notifier.eventDepths[events.last.id], 4);
      });

      test('a seq reused by another observer does not lend its depth', () {
        // Two containers, each observer numbering from 1. In the first,
        // b (seq 2) nests under a; in the second, n (also seq 2) is a root
        // event logged later. c, triggered by b, still nests two deep.
        final a = _updateEvent('a', 1);
        final b = _updateEvent('b', 2,
            triggeredBy: [const TriggerRef(provider: 'a', seq: 1)]);
        final m = _updateEvent('m', 1);
        final n = _updateEvent('n', 2);
        final c = _updateEvent('c', 3,
            triggeredBy: [const TriggerRef(provider: 'b', seq: 2)]);
        notifier.debugSetEvents([c, n, m, b, a]);

        expect(notifier.eventDepths[b.id], 1);
        expect(notifier.eventDepths[n.id], isNull);
        expect(notifier.eventDepths[c.id], 2);
      });
    });

    test('events of several selected providers keep their log order', () {
      // Same millisecond, newest first: a sort by timestamp alone is free to
      // reorder them.
      final at = DateTime.fromMillisecondsSinceEpoch(1000);
      ProviderEvent event(String provider, int seq) => ProviderEvent(
            type: EventType.updated,
            providerId: provider,
            providerName: provider,
            timestamp: at,
            seq: seq,
          );
      final events = [
        for (var seq = 60; seq >= 1; seq--) event(seq.isEven ? 'a' : 'b', seq),
      ];
      notifier.debugSeed(providers: const {}, events: events);
      notifier.selectProvider('a');
      notifier.selectProvider('b');

      expect(notifier.filteredEvents, events);
    });

    test('evicting a disposed provider drops its events from the diff picks',
        () {
      Map<String, dynamic> data(String provider, int seq) => {
            'provider': provider,
            'providerId': provider,
            'seq': seq,
            'value': {'type': 'int', 'value': seq},
          };
      notifier.handleExtensionEvent('riverpod:provider_added', data('p0', 1));
      notifier.handleExtensionEvent('riverpod:provider_updated', data('p0', 2));
      final picks = [for (final e in notifier.state.events) e.id];
      notifier.toggleEventComparison(picks[0]);
      notifier.toggleEventComparison(picks[1]);
      expect(notifier.state.comparedEventIds, hasLength(2));

      // p0 is the oldest disposed provider once 100 more are disposed.
      var seq = 3;
      for (var i = 0; i <= 100; i++) {
        final name = 'p$i';
        if (i > 0) {
          notifier.handleExtensionEvent(
              'riverpod:provider_added', data(name, seq++));
        }
        notifier.handleExtensionEvent(
            'riverpod:provider_disposed', data(name, seq++));
      }

      expect(notifier.state.providers.containsKey('p0'), isFalse);
      expect(notifier.state.comparedEventIds, isEmpty);
    });

    group('providerStats throttling', () {
      test('first update after construction recomputes immediately', () {
        notifier.debugSetEvents([_updateEvent('a', 1)]);
        expect(notifier.providerStats, hasLength(1));
        expect(notifier.providerStats.single.totalUpdateCount, 1);
      });

      test('a rapid follow-up event is folded in once the throttle '
          'window elapses, not dropped', () async {
        notifier.debugSetEvents([_updateEvent('a', 1)]);
        // Read once so a cache exists to (maybe) go stale.
        expect(notifier.providerStats.single.totalUpdateCount, 1);

        notifier.debugSetEvents([_updateEvent('a', 2), _updateEvent('a', 1)]);
        // Give the trailing throttle timer (250ms) time to fire.
        await Future<void>.delayed(const Duration(milliseconds: 300));

        expect(notifier.providerStats.single.totalUpdateCount, 2);
      });
    });
  });
}
