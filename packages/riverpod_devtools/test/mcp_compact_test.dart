import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod/riverpod.dart';
import 'package:riverpod_devtools/src/mcp/compact.dart';
import 'package:riverpod_devtools/src/utils/serialization.dart';
import 'package:riverpod_devtools/src/utils/stack_trace_utils.dart';

void main() {
  gapNoteTests();
  group('compactValue', () {
    test('keeps numbers and booleans typed, strings as strings', () {
      expect(compactValue(serializeValue(5)), 5);
      expect(compactValue(serializeValue(-2.5)), -2.5);
      expect(compactValue(serializeValue(true)), true);
      expect(compactValue(serializeValue(false)), false);
      // A string that looks like a number stays a string.
      expect(compactValue(serializeValue('5')), '5');
      expect(compactValue(serializeValue('true')), 'true');
      expect(compactValue(serializeValue('hi')), 'hi');
    });

    test('a non-finite double stays a string (no JSON number for it)', () {
      expect(compactValue(serializeValue(double.nan)), 'NaN');
      expect(compactValue(serializeValue(double.infinity)), 'Infinity');
      expect(jsonEncode(compactValue(serializeValue(double.nan))), '"NaN"');
    });

    test('null serializes to a null core', () {
      expect(compactValue(serializeValue(null)), isNull);
    });

    test('a small list is JSON with typed elements', () {
      expect(compactValue(serializeValue([1, 2, 3])), [1, 2, 3]);
      expect(compactValue(serializeValue(['1', true, null])), ['1', true, null]);
      expect(compactValue(serializeValue(<int>{4, 5})), [4, 5]);
      expect(compactValue(serializeValue(<int>[])), <Object?>[]);
    });

    test('a list of classes has the same shape as one class', () {
      expect(compactValue(serializeValue([_Todo(1, 'a'), _Todo(2, 'b')])), [
        {'id': 1, 'title': 'a'},
        {'id': 2, 'title': 'b'},
      ]);
      expect(compactValue(serializeValue(_Todo(1, 'a'))),
          {'id': 1, 'title': 'a'});
    });

    test('a small map is a JSON object keyed by the key text', () {
      expect(compactValue(serializeValue({'a': 1, 2: [true]})), {
        'a': 1,
        '2': [true],
      });
    });

    test('keys with the same text keep the toString form', () {
      expect(compactValue(serializeValue({1: 'int', '1': 'string'})),
          '{1: int, 1: string}');
    });

    test('a collection too long as JSON falls back to toString, then a count',
        () {
      // Long as JSON (every string quoted), short enough as toString.
      final medium = List.filled(55, 'x');
      final compact = compactValue(serializeValue(medium));
      expect(compact, isA<String>());
      expect(compact as String, startsWith('[x, x'));

      final long = List.generate(40, (i) => _Todo(i, 'title $i'));
      expect(compactValue(serializeValue(long)), 'List<_Todo>(40 items)');
    });

    test('summarizes a large collection instead of inlining it', () {
      // A collection past the serializer's element cap comes through as a
      // lossy wrapper, and the summary reports the true (pre-cap) size.
      final big = List<int>.generate(500, (i) => i);
      final compact = compactValue(serializeValue(big)) as Map;
      expect(compact['lossy'], true);
      final summary = compact['value'] as String;
      expect(summary, contains('500 items'));
      expect(summary.length, lessThan(40));
    });

    test('keeps a toJson() structure inline when small', () {
      final value = serializeValue(_Model());
      // _Model.toJson() => {'a': 1, 'b': 'x'}
      expect(compactValue(value), {'a': 1, 'b': 'x'});
    });

    test('summarizes a large toJson() map', () {
      final value = serializeValue(_BigModel());
      final compact = compactValue(value);
      expect(compact, isA<String>());
      expect(compact as String, matches(RegExp(r'\{…\d+ keys\}')));
    });

    test('preserves asyncState as a wrapper', () {
      final value = serializeValue(const AsyncData<int>(5));
      final compact = compactValue(value) as Map;
      expect(compact['asyncState'], 'data');
      expect(compact.containsKey('value'), isTrue);
    });

    test('an AsyncData carries its value directly, not nested', () {
      expect(compactValue(serializeValue(const AsyncData<int>(23))),
          {'asyncState': 'data', 'value': 23});
      expect(compactValue(serializeValue(const AsyncData<int?>(null))),
          {'asyncState': 'data', 'value': null});
      expect(compactValue(serializeValue(const AsyncData<List<int>>([1, 2]))),
          {'asyncState': 'data', 'value': [1, 2]});
    });

    test('an AsyncLoading has no value', () {
      expect(compactValue(serializeValue(const AsyncLoading<int>())),
          {'asyncState': 'loading'});
    });

    test('an AsyncError carries its error, without the stack trace', () {
      final compact = compactValue(serializeValue(
        AsyncError<int>(StateError('boom'), StackTrace.current),
      )) as Map;
      expect(compact['asyncState'], 'error');
      expect(compact['error'], 'Bad state: boom');
      expect(compact.containsKey('stackTrace'), isFalse);
      expect(jsonEncode(compact), isNot(contains('mcp_compact_test')));
    });

    test('an AsyncError message with a comma reaches the AI whole', () {
      expect(
        compactValue(serializeValue(
          AsyncError<int>(StateError('a, b'), StackTrace.current),
        )),
        {'asyncState': 'error', 'error': 'Bad state: a, b'},
      );
      expect(compactValue(serializeValue(const AsyncData<String>('42'))),
          {'asyncState': 'data', 'value': '42'});
    });

    test('an async value whose toString was not parsed keeps it as value',
        () {
      expect(
        compactValue({
          'type': 'AsyncData<String>',
          'string': 'AsyncData<String>(value: …',
          'asyncState': 'data',
          'lossy': true,
        }),
        {
          'asyncState': 'data',
          'lossy': true,
          'value': 'AsyncData<String>(value: …',
        },
      );
    });

    test('keeps the loading flag of a refresh (#171)', () {
      final compact = compactValue({
        'type': 'AsyncData<int>',
        'asyncState': 'data',
        'isLoading': true,
        'value': {'value': 5},
      }) as Map;
      expect(compact['asyncState'], 'data');
      expect(compact['isLoading'], isTrue);
      expect(compact['value'], 5);
      expect(compactValue(serializeValue(const AsyncData<int>(5))),
          isNot(contains('isLoading')));
    });

    test('passes through a already-primitive value', () {
      expect(compactValue(42), 42);
      expect(compactValue('raw'), 'raw');
    });

    test('preserves the lossy flag as a wrapper', () {
      final compact = compactValue({
        'type': 'Foo',
        'value': '<Cyclic Reference>',
        'lossy': true,
      }) as Map;
      expect(compact['lossy'], true);
      expect(compact['value'], '<Cyclic Reference>');
    });
  });

  group('compactEvent', () {
    Map<Object?, Object?> raw(Map<String, Object?> extra) => {
          'seq': 7,
          'type': 'provider_updated',
          'providerId': '12345',
          'provider': 'counterProvider',
          'nameIsUnique': true,
          'family': null,
          'dependencies': ['a', 'b'],
          'dependenciesSource': 'static',
          'dependenciesLoadedAt': 111,
          'dependenciesGeneratedAt': 222,
          'timestamp': 1000,
          ...extra,
        };

    test('updated: keeps seq/type/provider/ts/prev/value, drops metadata', () {
      final event = compactEvent(raw({
        'previousValue': serializeValue(1),
        'newValue': serializeValue(2),
      }));
      expect(event, {
        'seq': 7,
        'type': 'updated',
        'provider': 'counterProvider',
        'ts': 1000,
        'prev': 1,
        'value': 2,
      });
      // Explicitly gone:
      expect(event.containsKey('providerId'), isFalse);
      expect(event.containsKey('dependencies'), isFalse);
      expect(event.containsKey('dependenciesLoadedAt'), isFalse);
    });

    test('added: carries the value only', () {
      final event = compactEvent(raw({
        'type': 'provider_added',
        'value': serializeValue(0),
      }));
      expect(event['type'], 'added');
      expect(event['value'], 0);
      expect(event.containsKey('prev'), isFalse);
    });

    test('failed: keeps error type + message, drops the stack trace', () {
      final event = compactEvent(raw({
        'type': 'provider_failed',
        'error': {
          'type': 'HttpException',
          'message': '401',
          'stackTrace': '#0 a\n#1 b\n#2 c',
        },
      }));
      expect(event['type'], 'failed');
      expect(event['error'], {'type': 'HttpException', 'message': '401'});
    });

    test('disposed: keeps the stateReset flag', () {
      final event = compactEvent(
          raw({'type': 'provider_disposed', 'stateReset': true}));
      expect(event['stateReset'], isTrue);
    });

    test('disposed: no value fields', () {
      final event = compactEvent(raw({'type': 'provider_disposed'}));
      expect(event, {
        'seq': 7,
        'type': 'disposed',
        'provider': 'counterProvider',
        'ts': 1000,
      });
    });

    test('includes instanceId only when the name is ambiguous', () {
      final unique = compactEvent(raw({
        'type': 'provider_added',
        'instanceId': 'p3',
        'value': serializeValue(0),
      }));
      expect(unique.containsKey('instanceId'), isFalse);

      final ambiguous = compactEvent(raw({
        'type': 'provider_added',
        'nameIsUnique': false,
        'instanceId': 'p3',
        'value': serializeValue(0),
      }));
      expect(ambiguous['instanceId'], 'p3');
    });

    test('reduces triggeredBy to provider names', () {
      final event = compactEvent(raw({
        'previousValue': serializeValue(1),
        'newValue': serializeValue(2),
        'triggeredBy': [
          {'provider': 'authProvider', 'seq': 3},
          {'provider': 'configProvider', 'seq': 4},
        ],
      }));
      expect(event['triggeredBy'], ['authProvider', 'configProvider']);
    });
  });

  group('summarizeEvents', () {
    test('tallies per provider and reports the most recent value', () {
      final events = <Object?>[
        {
          'seq': 1,
          'type': 'provider_added',
          'provider': 'a',
          'value': serializeValue(0),
        },
        {
          'seq': 2,
          'type': 'provider_updated',
          'provider': 'a',
          'newValue': serializeValue(1),
        },
        {
          'seq': 3,
          'type': 'provider_updated',
          'provider': 'a',
          'newValue': serializeValue(2),
        },
        {'seq': 4, 'type': 'provider_failed', 'provider': 'b'},
      ];

      final summary = summarizeEvents(events);
      expect(summary['eventCount'], 4);
      expect(summary['providerCount'], 2);

      final providers = (summary['providers'] as List).cast<Map>();
      // 'a' has more activity, so it sorts first.
      expect(providers.first['provider'], 'a');
      expect(providers.first['added'], 1);
      expect(providers.first['updated'], 2);
      expect(providers.first['lastValue'], 2);
      // 'b' failed once, no lastValue.
      final b = providers.firstWhere((p) => p['provider'] == 'b');
      expect(b['failed'], 1);
      expect(b.containsKey('lastValue'), isFalse);
    });

    test('uses the highest seq for the most recent value regardless of order',
        () {
      final events = <Object?>[
        {
          'seq': 5,
          'type': 'provider_updated',
          'provider': 'a',
          'newValue': serializeValue('newest'),
        },
        {
          'seq': 2,
          'type': 'provider_updated',
          'provider': 'a',
          'newValue': serializeValue('older'),
        },
      ];
      final providers =
          (summarizeEvents(events)['providers'] as List).cast<Map>();
      expect(providers.single['lastValue'], 'newest');
    });

    group('status says where each provider stands after its last event', () {
      String? statusAfter(List<Map<String, Object?>> kinds) {
        final events = [
          for (final kind in kinds) {'provider': 'a', ...kind},
        ];
        final providers =
            (summarizeEvents(events)['providers'] as List).cast<Map>();
        return providers.single['status'] as String?;
      }

      test('active after added / updated', () {
        expect(statusAfter([{'type': 'provider_added'}]), 'active');
        expect(
          statusAfter([
            {'type': 'provider_added'},
            {'type': 'provider_updated'},
          ]),
          'active',
        );
      });

      test('failed after a failure, active again once it recovers', () {
        expect(
          statusAfter([
            {'type': 'provider_added'},
            {'type': 'provider_failed'},
          ]),
          'failed',
        );
        expect(
          statusAfter([
            {'type': 'provider_failed'},
            {'type': 'provider_updated'},
          ]),
          'active',
        );
      });

      test('disposed after a removal, even though lastValue remains', () {
        final events = [
          {
            'type': 'provider_added',
            'provider': 'a',
            'value': serializeValue(1),
          },
          {'type': 'provider_disposed', 'provider': 'a'},
        ];
        final entry =
            (summarizeEvents(events)['providers'] as List).single as Map;
        expect(entry['status'], 'disposed');
        expect(entry['lastValue'], 1);
      });

      test('a recompute (stateReset) keeps it active', () {
        expect(
          statusAfter([
            {'type': 'provider_added'},
            {'type': 'provider_disposed', 'stateReset': true},
          ]),
          'active',
        );
      });

      test('list order decides, not seq (seqs of observers differ)', () {
        expect(
          statusAfter([
            {'type': 'provider_added', 'seq': 9},
            {'type': 'provider_disposed', 'seq': 2},
          ]),
          'disposed',
        );
      });
    });
  });

  group('compactEvents links a failure to its AsyncError update', () {
    Map<String, Object?> update(int seq, Object? value, {String p = 'a'}) => {
          'seq': seq,
          'type': 'provider_updated',
          'provider': p,
          'previousValue': serializeValue(const AsyncLoading<int>()),
          'newValue': serializeValue(value),
        };
    Map<String, Object?> failure(int seq, String message, {String p = 'a'}) =>
        {
          'seq': seq,
          'type': 'provider_failed',
          'provider': p,
          'error': {'type': 'StateError', 'message': message},
        };
    final error = AsyncError<int>(StateError('a, b'), StackTrace.empty);

    test('the failure right after an update to the same error', () {
      final events = compactEvents([
        update(2, error),
        failure(3, 'Bad state: a, b'),
      ]);
      expect(events[1]['sameFailureAs'], 2);
      expect(events[0].containsKey('sameFailureAs'), isFalse);
    });

    test('also when the message is long enough to be truncated', () {
      // The failure event's message is capped shorter, and marked
      // differently, than the AsyncError's error text.
      final long = StateError('x' * 3000);
      final events = compactEvents([
        update(2, AsyncError<int>(long, StackTrace.empty)),
        failure(3, errorMessageOf(long)),
      ]);
      expect(events.last['sameFailureAs'], 2);

      final other = compactEvents([
        update(2, AsyncError<int>(long, StackTrace.empty)),
        failure(3, errorMessageOf(StateError('y' * 3000))),
      ]);
      expect(other.last.containsKey('sameFailureAs'), isFalse);
    });

    test('not for a different message, value or provider', () {
      for (final events in [
        [update(2, error), failure(3, 'Bad state: other')],
        [update(2, const AsyncData<int>(1)), failure(3, 'Bad state: a, b')],
        [update(2, error, p: 'b'), failure(3, 'Bad state: a, b')],
        [failure(3, 'Bad state: a, b')],
      ]) {
        expect(compactEvents(events).last.containsKey('sameFailureAs'),
            isFalse);
      }
    });

    test('only the previous event of that provider counts', () {
      final events = compactEvents([
        update(2, error),
        update(3, const AsyncData<int>(1), p: 'b'),
        failure(4, 'Bad state: a, b'),
      ]);
      expect(events.last['sameFailureAs'], 2);

      final later = compactEvents([
        update(2, error),
        update(3, const AsyncData<int>(1)),
        failure(4, 'Bad state: a, b'),
      ]);
      expect(later.last.containsKey('sameFailureAs'), isFalse);
    });
  });

  group('compactStateEntry', () {
    test('keeps name/status/value/lastUpdated, drops providerId + deps', () {
      final entry = compactStateEntry({
        'provider': 'counterProvider',
        'providerId': '999',
        'nameIsUnique': true,
        'instanceId': 'p0',
        'status': 'active',
        'value': serializeValue(42),
        'dependencies': ['x', 'y'],
        'lastUpdated': 1000,
        'seq': 9,
      });
      expect(entry, {
        'provider': 'counterProvider',
        'status': 'active',
        'value': 42,
        'lastUpdated': 1000,
      });
    });

    test('keeps instanceId + error for an ambiguous failed provider', () {
      final entry = compactStateEntry({
        'provider': 'dupe',
        'nameIsUnique': false,
        'instanceId': 'p1',
        'status': 'failed',
        'value': serializeValue(1),
        'error': {'type': 'E', 'message': 'boom', 'stackTrace': '#0 x'},
        'lastUpdated': 2000,
      });
      expect(entry['instanceId'], 'p1');
      expect(entry['status'], 'failed');
      expect(entry['error'], {'type': 'E', 'message': 'boom'});
    });

    test('with the app clock, says how long ago it was updated', () {
      final entry = compactStateEntry(
        {'provider': 'a', 'status': 'active', 'lastUpdated': 1000},
        now: 13500,
      );
      expect(entry['lastUpdated'], 1000);
      expect(entry['ago'], '12s');
      expect(
        compactState([
          {'provider': 'a', 'status': 'active', 'lastUpdated': 1000},
          {'provider': 'b', 'status': 'active'},
        ], now: 61000).map((e) => e['ago']),
        ['1m', null],
      );
      expect(
        compactStateEntry({'provider': 'a', 'lastUpdated': 1000}),
        isNot(contains('ago')),
      );
    });
  });

  group('formatAge', () {
    test('is one rounded-down unit', () {
      expect(formatAge(0), '0s');
      expect(formatAge(999), '0s');
      expect(formatAge(59999), '59s');
      expect(formatAge(60000), '1m');
      expect(formatAge(3599999), '59m');
      expect(formatAge(3600000), '1h');
      expect(formatAge(86400000 * 3), '3d');
    });

    test('a negative age (clocks that disagree) is 0s', () {
      expect(formatAge(-5000), '0s');
    });
  });

  group('logsTimeNote', () {
    test('gives the app clock and how long ago the events were', () {
      final note = logsTimeNote([
        {'seq': 1, 'ts': 1000},
        {'seq': 2, 'ts': 250000},
      ], 253000);
      expect(note, contains('Now: 253000'));
      expect(note, contains('"since" and "until"'));
      expect(note, contains('from 4m ago to 3s ago'));
    });

    test('one event, raw events, and nothing to anchor', () {
      expect(
        logsTimeNote([{'ts': 1500}, {'ts': 1900}], 6000),
        contains('these events were all 4s ago'),
      );
      expect(logsTimeNote([{'ts': 1000}], 6000), contains('5s ago'));
      expect(logsTimeNote([{'timestamp': 1000}], 6000), contains('5s ago'));
      expect(logsTimeNote([], 6000), isNull);
      expect(logsTimeNote([{'seq': 1}], 6000), isNull);
    });
  });

  group('compactGraph', () {
    test('keeps the instance count of a family node', () {
      final compact = compactGraph({
        'nodes': [
          {'name': 'fam', 'status': 'active', 'instances': 2},
        ],
        'edges': <Object>[],
      });
      expect(compact['nodes'], [
        {'name': 'fam', 'status': 'active', 'instances': 2},
      ]);
    });

    test('preserves the edgesNote setup hint', () {
      final compact = compactGraph({
        'nodes': [],
        'edges': [],
        'edgesNote': 'run analyze',
      });
      expect(compact['edgesNote'], 'run analyze');
    });

    test('keeps topology, drops source locations and bookkeeping', () {
      final raw = {
        'nodes': [
          {'name': 'a', 'status': 'active', 'hasStaticMetadata': true},
          {'name': 'b', 'status': 'unknown', 'hasStaticMetadata': false},
        ],
        'edges': [
          {
            'from': 'a',
            'to': 'b',
            'type': 'watch',
            'file': 'lib/a.dart',
            'line': 12,
            'column': 5,
          },
        ],
        'generatedAt': '2026-01-01T00:00:00.000',
      };
      final compact = compactGraph(raw);
      expect(compact['nodes'], [
        {'name': 'a', 'status': 'active'},
        {'name': 'b'}, // unknown status dropped
      ]);
      expect(compact['edges'], [
        {'from': 'a', 'to': 'b', 'type': 'watch'},
      ]);
      expect(compact.containsKey('generatedAt'), isFalse);
    });
  });

  group('compactStats', () {
    test('drops the sparkline buckets and near-zero fields', () {
      final raw = {
        'providers': [
          {
            'provider': 'a',
            'totalUpdateCount': 5,
            'recentUpdateCount': 3,
            'updatesPerSecond': 0.3333333,
            'minLoadMs': null,
            'avgLoadMs': null,
            'maxLoadMs': null,
            'loadSampleCount': 0,
            'churnCount': 0,
            'updateBuckets': List.filled(24, 0),
            'isHighFrequency': false,
            'isSlowLoading': false,
          },
        ],
      };
      final entry = (compactStats(raw)['providers'] as List).single as Map;
      expect(entry, {'provider': 'a', 'updates': 5, 'rate': 0.33});
      expect(entry.containsKey('updateBuckets'), isFalse);
      expect(entry.containsKey('churn'), isFalse);
      expect(entry.containsKey('load'), isFalse);
    });

    test('keeps load stats and flags when present', () {
      final raw = {
        'providers': [
          {
            'provider': 'slow',
            'totalUpdateCount': 1,
            'updatesPerSecond': 0.1,
            'minLoadMs': 100,
            'avgLoadMs': 2500,
            'maxLoadMs': 3000,
            'loadSampleCount': 2,
            'churnCount': 3,
            'updateBuckets': List.filled(24, 0),
            'isHighFrequency': false,
            'isSlowLoading': true,
          },
        ],
      };
      final entry = (compactStats(raw)['providers'] as List).single as Map;
      expect(entry['load'], {'minMs': 100, 'avgMs': 2500, 'maxMs': 3000, 'n': 2});
      expect(entry['churn'], 3);
      expect(entry['slowLoading'], true);
      expect(entry.containsKey('highFrequency'), isFalse);
    });

    test('orders flagged and high-rate providers first', () {
      final raw = {
        'providers': [
          {'provider': 'quiet', 'totalUpdateCount': 1, 'updatesPerSecond': 0.1},
          {
            'provider': 'busy',
            'totalUpdateCount': 200,
            'updatesPerSecond': 20.0,
            'isHighFrequency': true,
          },
          {'provider': 'medium', 'totalUpdateCount': 5, 'updatesPerSecond': 0.5},
        ],
      };
      final order = (compactStats(raw)['providers'] as List)
          .map((e) => (e as Map)['provider'])
          .toList();
      expect(order, ['busy', 'medium', 'quiet']);
    });
  });

  test('compact output is dramatically smaller than the raw payload', () {
    // A realistic updated event with all the metadata the observer attaches.
    final rawEvent = {
      'seq': 42,
      'type': 'provider_updated',
      'providerId': '558123456',
      'instanceId': 'p7',
      'provider': 'cartProvider',
      'nameIsUnique': true,
      'dependencies': ['authProvider', 'apiClientProvider'],
      'dependenciesSource': 'static',
      'dependenciesLoadedAt': 1727000000000,
      'dependenciesGeneratedAt': 1726999999000,
      'timestamp': 1727000001234,
      'previousValue': serializeValue({'itemCount': 1, 'total': 19.0}),
      'newValue': serializeValue({'itemCount': 2, 'total': 42.5}),
    };
    final rawLen = rawEvent.toString().length;
    final compactLen = compactEvent(rawEvent).toString().length;
    expect(compactLen, lessThan(rawLen ~/ 2),
        reason: 'compact ($compactLen) should be < half of raw ($rawLen)');
  });
}

class _Model {
  Map<String, Object?> toJson() => {'a': 1, 'b': 'x'};
}

class _BigModel {
  Map<String, Object?> toJson() =>
      {for (var i = 0; i < 60; i++) 'field$i': i};
}

void gapNoteTests() {
  group('logsOmittedNote', () {
    test('null unless a sinceSeq poll had events cut by limit', () {
      expect(logsOmittedNote(null, 5), isNull);
      expect(logsOmittedNote(5, null), isNull);
      expect(logsOmittedNote(5, 0), isNull);
    });

    test('counts the cut events and says how to recover them', () {
      final note = logsOmittedNote(5, 3)!;
      expect(note, contains('3 older event(s)'));
      expect(note, contains('after seq 5'));
      expect(note, contains('"limit"'));
    });
  });

  group('logsSizeNote', () {
    test('null when nothing was left out for size', () {
      expect(logsSizeNote(null, 1000, null), isNull);
      expect(logsSizeNote(0, 1000, null), isNull);
    });

    test('counts the cut events and says how to read them', () {
      final note = logsSizeNote(854, 1700000000000, null)!;
      expect(note, contains('854 older event(s)'));
      expect(note, contains('"until": 1700000000000'));
      expect(note, isNot(contains('sinceSeq')));
    });

    test('warns a sinceSeq poller not to advance past them', () {
      expect(logsSizeNote(3, 5000, 10), contains('"sinceSeq"'));
    });
  });

  group('output budget', () {
    Map<String, Object?> state(String name, {int updated = 0, String? status}) =>
        {
          'provider': name,
          'status': status ?? 'active',
          'value': 'x' * 50,
          'lastUpdated': updated,
        };

    test('fitWithinBudget keeps everything that fits', () {
      final fit = fitWithinBudget([1, 2, 3], budget: 100);
      expect(fit.kept, [1, 2, 3]);
      expect(fit.omitted, isEmpty);
    });

    test('fitWithinBudget keeps the first in order even when too large', () {
      final fit = fitWithinBudget(['x' * 50, 'y'], budget: 10, order: [0, 1]);
      expect(fit.kept, ['x' * 50]);
      expect(fit.omitted, ['y']);
    });

    test('budgetState keeps failed, then recent, in name order', () {
      final entries = [
        for (var i = 0; i < 100; i++) state('item($i)', updated: i),
        state('auth', status: 'failed'),
      ];
      final fit = budgetState(entries, budget: 1000);
      final names = [for (final e in fit.entries) (e! as Map)['provider']];
      expect(names, contains('auth'));
      expect(names, contains('item(99)'), reason: 'most recent kept');
      expect(names, isNot(contains('item(0)')), reason: 'oldest left out');
      expect(jsonEncode(fit.entries).length, lessThanOrEqualTo(1000));
      final kept = [for (final e in entries) if (names.contains(e['provider'])) e['provider']];
      expect(names, kept, reason: 'original order is kept');
      expect(fit.note, contains('of 101 provider(s)'));
      expect(fit.note, contains('item ×'), reason: 'families are grouped');
      expect(fit.note, contains('"provider"'));
    });

    test('budgetState is a no-op on a small app', () {
      final entries = [state('a'), state('b')];
      final fit = budgetState(entries);
      expect(fit.entries, entries);
      expect(fit.note, isNull);
    });

    test('budgetEvents keeps the newest and reports the oldest kept ts', () {
      final events = [
        for (var i = 0; i < 100; i++)
          {'seq': i, 'type': 'updated', 'provider': 'p', 'ts': 1000 + i},
      ];
      final fit = budgetEvents(events, budget: 1000);
      expect((fit.events.last! as Map)['seq'], 99);
      expect(fit.omitted, 100 - fit.events.length);
      expect(fit.omitted, greaterThan(0));
      expect(fit.oldestTs, (fit.events.first! as Map)['ts']);
      expect(logsSizeNote(fit.omitted, fit.oldestTs, null),
          contains('"until": ${fit.oldestTs}'));
    });

    test('budgetStats and budgetSummary keep the head of the list', () {
      final providers = [
        for (var i = 0; i < 100; i++) {'provider': 'p$i', 'updates': i},
      ];
      final stats = budgetStats({'providers': providers}, budget: 500);
      final kept = stats.stats['providers']! as List;
      expect((kept.first as Map)['provider'], 'p0');
      expect(kept.length, lessThan(100));
      expect(stats.note, contains('of 100 provider(s)'));

      final summary = budgetSummary(
          {'eventCount': 5, 'providerCount': 100, 'providers': providers},
          budget: 500);
      expect(summary.summary['eventCount'], 5);
      expect((summary.summary['providers']! as List).length, lessThan(100));
      expect(summary.note, isNotNull);
    });
  });

  group('logsGapNote', () {
    test('null when not polling with sinceSeq or oldest is unknown', () {
      expect(logsGapNote(null, 10), isNull);
      expect(logsGapNote(5, null), isNull);
    });

    test('null when nothing between sinceSeq and the oldest was lost', () {
      expect(logsGapNote(9, 10), isNull, reason: 'contiguous');
      expect(logsGapNote(10, 10), isNull);
      expect(logsGapNote(20, 10), isNull, reason: 'caller is ahead');
    });

    test('counts the lost events and names the oldest available seq', () {
      final note = logsGapNote(5, 10)!;
      expect(note, contains('4 event(s)'));
      expect(note, contains('after seq 5'));
      expect(note, contains('seq 10'));
    });
  });
}

class _Todo {
  _Todo(this.id, this.title);

  final int id;
  final String title;

  @override
  String toString() => 'Todo(id: $id, title: $title)';
}
