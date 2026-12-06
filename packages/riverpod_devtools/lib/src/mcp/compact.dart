// Token-efficient reshaping of the raw HTTP payloads for the MCP (AI-facing)
// layer. The app's HTTP endpoints return a verbose, GUI-oriented structure
// (every event repeats static-dependency metadata, and each value is a
// nested `{type, string, items/entries, ...}` tree). Relaying that verbatim
// floods an AI's context with low-signal tokens, so these pure functions
// collapse it to the essentials while keeping a `view: 'full'` escape hatch
// for the complete data.
//
// All functions here are pure (JSON in, JSON out) so they are cheap to unit
// test exhaustively.
library;

import 'dart:convert';

import '../utils/stack_trace_utils.dart' show truncatedErrorSuffix;

/// Values longer than this (as their compact string form) are truncated, and
/// structured `value` payloads larger than this (JSON-encoded) are summarized
/// instead of inlined.
const int _maxValueChars = 200;

/// Collapses one serialized value — the `{type, string, items/entries,
/// value, asyncState}` tree produced by `serializeValue` — to a concise form:
/// a scalar or short string where possible, a small inline structure when it
/// stays under [_maxValueChars], or a `Type(n)` / `{…n}` summary otherwise.
/// Numbers and booleans come back as JSON numbers / booleans, not their
/// string form, so `4` and `"4"` stay distinguishable.
/// An `asyncState` (loading/data/error) is preserved as a wrapper, with
/// `isLoading: true` when a data / error state is being refreshed; its
/// `value`, `error` and `progress` sit directly in that wrapper (the stack
/// trace is dropped, as in compact failure events).
Object? compactValue(Object? value) {
  if (value is! Map) return value;

  final asyncState = value['asyncState'];
  final reloading = value['isLoading'] == true;
  final lossy = value['lossy'] == true;
  if (asyncState is String) {
    return {
      'asyncState': asyncState,
      if (reloading) 'isLoading': true,
      if (lossy) 'lossy': true,
      ..._compactAsyncFields(value),
    };
  }
  final core = _compactCore(value);
  if (lossy) return {'lossy': true, 'value': core};
  return core;
}

/// The parts of an `AsyncValue`'s parsed toString() worth keeping: its
/// `value`, `error` and `progress`. Riverpod prints them as
/// `AsyncData<T>(value: …)`, `AsyncError<T>(error: …, stackTrace: …)` or
/// `AsyncLoading<T>()`, which the serializer parses into a map. The stack
/// trace, `isLoading` (already a flag) and anything else are dropped. When
/// there is no parsed map (e.g. the toString() was too long to parse), the
/// compacted form is kept under `value`.
Map<String, Object?> _compactAsyncFields(Map<Object?, Object?> value) {
  final parsed = value['value'];
  if (parsed is! Map) return {'value': _compactCore(value)};
  return {
    for (final key in const ['value', 'error', 'progress'])
      if (parsed.containsKey(key)) key: _capStructured(parsed[key]),
  };
}

Object? _compactCore(Map<Object?, Object?> value) {
  // toJson()/parsed/null path: a direct (already-sanitized) value.
  if (value.containsKey('value')) {
    return _capStructured(value['value']);
  }
  // Collections keep both a `string` (toString) and structured items/entries.
  // A small one is returned as JSON built from its items, so a list of
  // classes has the same shape as one class and its numbers stay numbers;
  // when that is too long the toString may still fit, and past that a count
  // summary is all that is worth the tokens.
  final string = value['string'];
  if (string is String) {
    final scalar = _scalar(value['type'], string);
    if (scalar != null) return scalar;
    final structured = _structuredCollection(value);
    if (structured != null && _estimateLength(structured) <= _maxValueChars) {
      return structured;
    }
    if (string.length <= _maxValueChars) return string;
    final type = value['type'];
    if (value['items'] is List) {
      return '$type(${_collectionCount(value, 'items')} items)';
    }
    if (value['entries'] is List) {
      return '$type(${_collectionCount(value, 'entries')} entries)';
    }
    return '${string.substring(0, _maxValueChars - 1)}…';
  }
  // No string: summarize whatever structure is present.
  if (value['items'] is List) {
    return '${value['type']}(${_collectionCount(value, 'items')} items)';
  }
  if (value['entries'] is List) {
    return '${value['type']}(${_collectionCount(value, 'entries')} entries)';
  }
  return value['type'];
}

/// A collection as JSON: its `items` as a list, or its `entries` as a map
/// keyed by each key's toString(), every element compacted. Null when it is
/// not a collection, was truncated, has too many elements to fit
/// [_maxValueChars] anyway, or has two keys with the same text.
Object? _structuredCollection(Map<Object?, Object?> value) {
  if (value['truncated'] == true) return null;
  // Each element costs at least two characters (itself and a separator).
  bool tooMany(List list) => list.length * 2 > _maxValueChars;
  if (value['items'] case final List items) {
    if (tooMany(items)) return null;
    return [for (final item in items) compactValue(item)];
  }
  if (value['entries'] case final List entries) {
    if (tooMany(entries)) return null;
    final map = <String, Object?>{
      for (final entry in entries)
        if (entry is Map) '${entry['key']}': compactValue(entry['value']),
    };
    return map.length == entries.length ? map : null;
  }
  return null;
}

/// An `int` / `double` / `bool` back from the string form the serializer
/// records it in, or null for any other type. A non-finite double (`NaN`,
/// `Infinity`) has no JSON number, so it stays a string.
Object? _scalar(Object? type, String string) => switch (type) {
      'int' => int.tryParse(string),
      'double' => switch (double.tryParse(string)) {
          final double d when d.isFinite => d,
          _ => null,
        },
      'bool' => switch (string) {
          'true' => true,
          'false' => false,
          _ => null,
        },
      _ => null,
    };

/// The count to report for a collection summary. Prefers `totalItems` (the true
/// size before the serializer capped it), falling back to the serialized
/// element count when the collection was not truncated.
int _collectionCount(Map<Object?, Object?> value, String key) {
  final total = value['totalItems'];
  if (total is int) return total;
  return (value[key] as List).length;
}

/// Inlines a primitive/small structure as-is, or summarizes it when its
/// JSON form would be large.
Object? _capStructured(Object? value) {
  if (value == null || value is num || value is bool) return value;
  if (value is String) {
    return value.length <= _maxValueChars
        ? value
        : '${value.substring(0, _maxValueChars - 1)}…';
  }
  final measured = _estimateLength(value);
  if (measured <= _maxValueChars) return value;
  if (value is List) return '[…${value.length} items]';
  if (value is Map) return '{…${value.length} keys}';
  return value.toString();
}

/// Cheap size estimate of a JSON-ish value without allocating its full
/// encoding (stops counting once the cap is exceeded).
int _estimateLength(Object? value, [int budget = _maxValueChars + 1]) {
  if (budget <= 0) return _maxValueChars + 1;
  if (value == null) return 4;
  if (value is String) return value.length + 2;
  if (value is num || value is bool) return value.toString().length;
  if (value is List) {
    var total = 2;
    for (final item in value) {
      total += _estimateLength(item, budget - total) + 1;
      if (total > budget) return total;
    }
    return total;
  }
  if (value is Map) {
    var total = 2;
    for (final entry in value.entries) {
      total += '${entry.key}'.length + 3;
      total += _estimateLength(entry.value, budget - total) + 1;
      if (total > budget) return total;
    }
    return total;
  }
  return value.toString().length;
}

/// The event kinds, in the full form the app records.
const List<String> eventTypes = [
  'provider_added',
  'provider_updated',
  'provider_failed',
  'provider_disposed',
];

/// The full form of an event kind given in either form (`failed` or
/// `provider_failed`, as compact output and raw events spell it), or null
/// when [type] is not an event kind.
String? normalizeEventType(String type) {
  final t = type.trim().toLowerCase();
  final full = t.startsWith('provider_') ? t : 'provider_$t';
  return eventTypes.contains(full) ? full : null;
}

/// The error for a `type` filter that [normalizeEventType] rejects: names
/// the value and the accepted ones.
String unknownEventTypeMessage(String type) =>
    'Unknown "type" ${jsonEncode(type)}. Use one of: '
    '${eventTypes.map(_shortType).join(', ')} (or the same with a '
    'provider_ prefix, e.g. provider_failed).';

/// The short event kind, dropping the `provider_` prefix (e.g.
/// `provider_updated` → `updated`).
String _shortType(Object? type) {
  final s = type?.toString() ?? '';
  return s.startsWith('provider_') ? s.substring('provider_'.length) : s;
}

/// Slims one raw event to the fields that carry signal per token: seq, short
/// type, provider, timestamp, the compacted value(s), inferred triggers, and
/// (only when the name is ambiguous) the instanceId needed to target it.
/// Drops the repeated static-dependency metadata, providerId, family/argument
/// (derivable from the name), and — for failures — the stack trace.
Map<String, Object?> compactEvent(Map<Object?, Object?> event) {
  final type = _shortType(event['type']);
  final out = <String, Object?>{
    if (event['seq'] != null) 'seq': event['seq'],
    'type': type,
    'provider': event['provider'],
    if (event['nameIsUnique'] == false && event['instanceId'] != null)
      'instanceId': event['instanceId'],
    if (event['timestamp'] != null) 'ts': event['timestamp'],
  };

  switch (type) {
    case 'added':
      out['value'] = compactValue(event['value']);
    case 'updated':
      out['prev'] = compactValue(event['previousValue']);
      out['value'] = compactValue(event['newValue']);
      final triggers = _compactTriggers(event['triggeredBy']);
      if (triggers.isNotEmpty) out['triggeredBy'] = triggers;
    case 'failed':
      out['error'] = _compactError(event['error']);
    case 'disposed':
      // Without this a recompute reads as the provider going away.
      if (event['stateReset'] == true) out['stateReset'] = true;
    default:
      // Unknown kind: keep whatever value-ish fields exist, compacted.
      if (event.containsKey('value')) {
        out['value'] = compactValue(event['value']);
      }
  }
  return out;
}

/// Trigger references collapsed to just the provider names (the full
/// `{provider, seq}` form is available in the `full` view).
List<Object?> _compactTriggers(Object? triggeredBy) {
  if (triggeredBy is! List) return const [];
  return [
    for (final t in triggeredBy)
      if (t is Map && t['provider'] != null) t['provider'],
  ];
}

/// Error reduced to type + message; the (potentially long) stack trace is
/// dropped in the compact view.
Map<String, Object?>? _compactError(Object? error) {
  if (error is! Map) return null;
  return {
    if (error['type'] != null) 'type': error['type'],
    if (error['message'] != null) 'message': error['message'],
  };
}

/// Maps a raw event list to compact events.
///
/// An async provider that throws is recorded twice: an `updated` event to
/// its AsyncError, then a `failed` event for the same error. Read alone,
/// that looks like two failures, so such a `failed` event carries
/// `sameFailureAs`: the seq of the update it repeats.
List<Map<String, Object?>> compactEvents(List<Object?> events) {
  final out = <Map<String, Object?>>[];
  // The previous raw event of each instance, in list (arrival) order.
  final previous = <(Object?, Object?), Map<Object?, Object?>>{};
  for (final e in events) {
    if (e is! Map) continue;
    final event = e.cast<Object?, Object?>();
    final compact = compactEvent(event);
    final key = (event['provider'], event['instanceId']);
    final before = previous[key];
    if (compact['type'] == 'failed' && before != null) {
      final seq = _sameFailureSeq(before, event);
      if (seq != null) compact['sameFailureAs'] = seq;
    }
    previous[key] = event;
    out.add(compact);
  }
  return out;
}

/// The seq of [before] when it is an update to an AsyncError with the same
/// message as the failure [failed], else null.
Object? _sameFailureSeq(
  Map<Object?, Object?> before,
  Map<Object?, Object?> failed,
) {
  if (_shortType(before['type']) != 'updated') return null;
  final value = before['newValue'];
  if (value is! Map || value['asyncState'] != 'error') return null;
  final fields = value['value'];
  final error = failed['error'];
  if (fields is! Map || error is! Map) return null;
  final message = error['message'];
  if (message is! String || !_sameErrorText(fields['error'], message)) {
    return null;
  }
  return before['seq'];
}

/// Whether [recorded] (an AsyncError's error text, capped by the
/// serializer) is the error a failure event's [message] describes. A long
/// message is cut shorter there, with its own marker, so the part kept must
/// start the error text.
bool _sameErrorText(Object? recorded, String message) {
  if (recorded == message) return true;
  if (recorded is! String || !message.endsWith(truncatedErrorSuffix)) {
    return false;
  }
  return recorded.startsWith(
    message.substring(0, message.length - truncatedErrorSuffix.length),
  );
}

/// Aggregates a raw event list into a per-provider summary — counts by kind,
/// plus each provider's most recent value — so an AI can grasp "what
/// happened" without reading the whole stream. Providers are ordered by
/// total activity (most active first), then by name.
Map<String, Object?> summarizeEvents(List<Object?> events) {
  // Per instance, so providers sharing a name are not mixed.
  final byProvider = <(String, Object?), _ProviderTally>{};
  final instancesPerName = <String, int>{};
  var counted = 0;
  for (final raw in events) {
    if (raw is! Map) continue;
    counted++;
    final name = raw['provider']?.toString() ?? 'Unknown';
    final instanceId = raw['instanceId'];
    final tally = byProvider.putIfAbsent((name, instanceId), () {
      instancesPerName.update(name, (n) => n + 1, ifAbsent: () => 1);
      return _ProviderTally(name, instanceId);
    });
    tally.record(raw);
  }

  final providers = byProvider.values.toList()
    ..sort((a, b) {
      final byTotal = b.total.compareTo(a.total);
      return byTotal != 0 ? byTotal : a.name.compareTo(b.name);
    });

  return {
    'eventCount': counted,
    'providerCount': providers.length,
    'providers': [
      for (final p in providers)
        p.toJson(shared: instancesPerName[p.name]! > 1),
    ],
  };
}

class _ProviderTally {
  _ProviderTally(this.name, this.instanceId);
  final String name;
  final Object? instanceId;
  int added = 0, updated = 0, failed = 0, disposed = 0;
  int _lastSeq = -1;
  Object? _lastValue;

  /// Where the provider stands after its last event in the list: `active`,
  /// `failed`, or `disposed` (removed; a disposal with `stateReset` is a
  /// recompute, so it stays active). List order, not seq: seqs of
  /// different observers do not compare.
  String? _status;

  int get total => added + updated + failed + disposed;

  void record(Map<Object?, Object?> event) {
    switch (_shortType(event['type'])) {
      case 'added':
        added++;
        _status = 'active';
        _maybeValue(event, event['value']);
      case 'updated':
        updated++;
        _status = 'active';
        _maybeValue(event, event['newValue']);
      case 'failed':
        failed++;
        _status = 'failed';
      case 'disposed':
        disposed++;
        _status = event['stateReset'] == true ? 'active' : 'disposed';
    }
  }

  void _maybeValue(Map<Object?, Object?> event, Object? value) {
    final seq = event['seq'];
    // Prefer the highest seq; fall back to last-seen when seq is absent.
    if (seq is int) {
      if (seq >= _lastSeq) {
        _lastSeq = seq;
        _lastValue = compactValue(value);
      }
    } else {
      _lastValue = compactValue(value);
    }
  }

  Map<String, Object?> toJson({required bool shared}) => {
        'provider': name,
        if (shared && instanceId != null) 'instanceId': instanceId,
        if (_status != null) 'status': _status,
        if (added > 0) 'added': added,
        if (updated > 0) 'updated': updated,
        if (failed > 0) 'failed': failed,
        if (disposed > 0) 'disposed': disposed,
        if (_lastValue != null) 'lastValue': _lastValue,
      };
}

/// Slims one `/providers` snapshot entry: name, status, compact value, and
/// (only when ambiguous) the instanceId. Drops providerId, the static
/// dependency list, and the internal seq. With [now] (the app's clock, epoch
/// ms) an `ago` says how long before it `lastUpdated` was, e.g. `12s`.
Map<String, Object?> compactStateEntry(
  Map<Object?, Object?> entry, {
  int? now,
}) {
  final lastUpdated = entry['lastUpdated'];
  return {
    'provider': entry['provider'],
    if (entry['nameIsUnique'] == false && entry['instanceId'] != null)
      'instanceId': entry['instanceId'],
    'status': entry['status'],
    'value': compactValue(entry['value']),
    if (entry['error'] != null) 'error': _compactError(entry['error']),
    if (lastUpdated != null) 'lastUpdated': lastUpdated,
    if (now != null && lastUpdated is int) 'ago': formatAge(now - lastUpdated),
  };
}

/// Maps a raw `/providers` snapshot list to compact entries.
List<Map<String, Object?>> compactState(List<Object?> entries, {int? now}) => [
      for (final e in entries)
        if (e is Map) compactStateEntry(e.cast<Object?, Object?>(), now: now),
    ];

/// A duration in milliseconds as one rounded-down unit an AI reads at a
/// glance: `0s`, `12s`, `4m`, `3h`, `2d`. A negative age (clocks that
/// disagree) reads `0s`.
String formatAge(int ms) {
  final seconds = ms < 0 ? 0 : ms ~/ 1000;
  if (seconds < 60) return '${seconds}s';
  if (seconds < 3600) return '${seconds ~/ 60}m';
  if (seconds < 86400) return '${seconds ~/ 3600}h';
  return '${seconds ~/ 86400}d';
}

/// The note that anchors event timestamps: the app's current time, which
/// `ts`, `since` and `until` share, and how long ago the oldest and newest
/// of [events] were. Null without a `ts` to anchor.
String? logsTimeNote(List<Object?> events, int now) {
  int? oldest, newest;
  for (final event in events) {
    if (event is! Map) continue;
    final ts = event['ts'] ?? event['timestamp'];
    if (ts is! int) continue;
    if (oldest == null || ts < oldest) oldest = ts;
    if (newest == null || ts > newest) newest = ts;
  }
  if (oldest == null || newest == null) return null;
  final from = formatAge(now - oldest);
  final to = formatAge(now - newest);
  final span = oldest == newest
      ? 'the event was $to ago'
      : from == to
          ? 'these events were all $to ago'
          : 'these events range from $from ago to $to ago';
  return 'Now: $now (epoch ms on the app\'s clock, the same clock as "ts", '
      '"since" and "until"); $span.';
}

/// Slims the `/graph` payload to the topology an AI reasons over: node
/// names with their status (dropped when `unknown`), and edges as
/// dependent → dependency + kind. The per-edge source location
/// (file/line/column) and the `hasStaticMetadata`/`generatedAt` bookkeeping
/// are dropped — they are available in the `full` view.
Map<String, Object?> compactGraph(Map<Object?, Object?> graph) {
  final rawNodes = graph['nodes'];
  final rawEdges = graph['edges'];
  return {
    'nodes': [
      if (rawNodes is List)
        for (final n in rawNodes)
          if (n is Map)
            {
              'name': n['name'],
              if (n['status'] != null && n['status'] != 'unknown')
                'status': n['status'],
              if (n['instances'] != null) 'instances': n['instances'],
            },
    ],
    'edges': [
      if (rawEdges is List)
        for (final e in rawEdges)
          if (e is Map)
            {
              'from': e['from'],
              'to': e['to'],
              if (e['type'] != null) 'type': e['type'],
            },
    ],
    // Keep the setup hint (why `edges` is empty) — it's the whole point of
    // surfacing it, and it must survive the compact view.
    if (graph['edgesNote'] != null) 'edgesNote': graph['edgesNote'],
  };
}

/// Rounds an updates-per-second rate to 2 decimals, as a plain number.
num _round2(Object? rate) {
  final value = rate is num ? rate : 0;
  return num.parse(value.toStringAsFixed(2));
}

/// Slims the `/stats` payload: drops the 24-bucket sparkline array (a GUI
/// concern) and the redundant/near-zero fields, keeping the health signals
/// (update volume + rate, churn, load min/avg/max, and the warning flags).
/// Providers are ordered most-interesting-first: flagged, then by rate,
/// then by name — so "which provider is misbehaving?" is answered from the
/// top of the list.
Map<String, Object?> compactStats(Map<Object?, Object?> stats) {
  final rawProviders = stats['providers'];
  final providers = <Map<String, Object?>>[
    if (rawProviders is List)
      for (final p in rawProviders)
        if (p is Map) _compactStatEntry(p.cast<Object?, Object?>()),
  ]..sort(_compareStatInterest);
  return {'providers': providers};
}

Map<String, Object?> _compactStatEntry(Map<Object?, Object?> p) {
  final highFrequency = p['isHighFrequency'] == true;
  final slowLoading = p['isSlowLoading'] == true;
  final total = p['totalUpdateCount'];
  final churn = p['churnCount'];
  final loadSamples = p['loadSampleCount'];
  return {
    'provider': p['provider'],
    if (p['instanceId'] != null) 'instanceId': p['instanceId'],
    if (total is int && total > 0) 'updates': total,
    if (p['updatesPerSecond'] is num && (p['updatesPerSecond'] as num) > 0)
      'rate': _round2(p['updatesPerSecond']),
    if (churn is int && churn > 0) 'churn': churn,
    if (loadSamples is int && loadSamples > 0)
      'load': {
        'minMs': p['minLoadMs'],
        'avgMs': p['avgLoadMs'],
        'maxMs': p['maxLoadMs'],
        'n': loadSamples,
      },
    if (highFrequency) 'highFrequency': true,
    if (slowLoading) 'slowLoading': true,
  };
}

/// Orders compact stat entries most-interesting-first: any warning flag,
/// then higher rate, then name.
int _compareStatInterest(Map<String, Object?> a, Map<String, Object?> b) {
  int warnRank(Map<String, Object?> e) =>
      (e['highFrequency'] == true || e['slowLoading'] == true) ? 0 : 1;
  final byWarn = warnRank(a).compareTo(warnRank(b));
  if (byWarn != 0) return byWarn;
  final byRate =
      ((b['rate'] as num?) ?? 0).compareTo((a['rate'] as num?) ?? 0);
  if (byRate != 0) return byRate;
  return '${a['provider']}'.compareTo('${b['provider']}');
}

/// Warning for a `sinceSeq` poll that missed events, or null when none were
/// lost. [oldestSeq] is the oldest `seq` still buffered by the app. Events
/// with `seq` in `(sinceSeq, oldestSeq)` are gone — evicted by the buffer cap
/// or dropped by `clear_riverpod_logs` — so the caller's picture of "what
/// happened since" has a hole.
String? logsGapNote(int? sinceSeq, int? oldestSeq) {
  if (sinceSeq == null || oldestSeq == null) return null;
  final missed = oldestSeq - sinceSeq - 1;
  if (missed <= 0) return null;
  return 'Note: $missed event(s) after seq $sinceSeq are no longer buffered '
      '(evicted by the event buffer cap, 1000 by default, or cleared); the '
      'oldest available is '
      'seq $oldestSeq. State derived from these logs may be incomplete — use '
      'get_provider_state for current values.';
}

/// Warning for a log response that left older events out to stay small, or
/// null when none were. [oldestReturnedTs] is the timestamp of the first event
/// that was sent; `until` with it reaches what came before.
String? logsSizeNote(int? omitted, int? oldestReturnedTs, int? sinceSeq) {
  if (omitted == null || omitted <= 0) return null;
  final older = oldestReturnedTs == null
      ? 'narrow with "provider", "type" or "limit"'
      : 'call again with "until": $oldestReturnedTs, or narrow with '
          '"provider" or "type"';
  final poll = sinceSeq == null
      ? ''
      : ' Advancing "sinceSeq" past this result skips them.';
  return 'Note: $omitted older event(s) were left out to keep the response '
      'small, so only the newest are shown. To read them, '
      '$older.$poll';
}

/// Warning for a `sinceSeq` poll whose `limit` cut off older events, or null
/// when nothing was cut. [omitted] is the app's count of matching events that
/// `limit` left out; they sit between `sinceSeq` and the first returned event,
/// so a caller advancing `sinceSeq` to the highest seq it saw would skip them.
String? logsOmittedNote(int? sinceSeq, int? omitted) {
  if (sinceSeq == null || omitted == null || omitted <= 0) return null;
  return 'Note: $omitted older event(s) after seq $sinceSeq were left out by '
      '"limit" (it keeps the most recent). Raise "limit" or poll more often to '
      'see them; advancing "sinceSeq" past this result skips them.';
}

/// Up to [max] names in [known] that look like a misspelling of [query]:
/// the same ignoring case, one containing the other, or a few edits apart.
/// Closest first.
List<String> similarProviderNames(
  String query,
  Iterable<String> known, {
  int max = 3,
}) {
  final q = query.toLowerCase();
  final scored = <(int, String)>[];
  for (final name in {...known}) {
    final n = name.toLowerCase();
    final distance = _editDistance(q, n);
    final close = distance <= (q.length ~/ 6).clamp(1, 3);
    if (close || n.contains(q) || q.contains(n)) {
      scored.add((distance, name));
    }
  }
  scored.sort((a, b) {
    final byDistance = a.$1.compareTo(b.$1);
    return byDistance != 0 ? byDistance : a.$2.compareTo(b.$2);
  });
  return [for (final (_, name) in scored.take(max)) name];
}

int _editDistance(String a, String b) {
  var previous = List<int>.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final current = List<int>.filled(b.length + 1, 0)..[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      current[j] = [
        previous[j] + 1,
        current[j - 1] + 1,
        previous[j - 1] + cost,
      ].reduce((x, y) => x < y ? x : y);
    }
    previous = current;
  }
  return previous[b.length];
}

/// The note for a `provider` filter that matches no provider the app has
/// observed, so an empty result is not read as "no events" (#176).
String unknownProviderNote(String provider, List<String> suggestions) =>
    'Note: no provider named or with instanceId "$provider" has been '
    'observed in this app, so the result is empty.'
    '${suggestions.isEmpty ? '' : ' Did you mean: ${suggestions.join(', ')}?'}'
    ' get_provider_state without "provider" lists every name; a provider '
    'that was never created does not appear until it is.';

/// Upper bound on the main JSON block of a list-shaped MCP tool result
/// (about 10k tokens). AI clients cap a tool result (Claude Code at 25k
/// tokens by default) and an app with thousands of providers produced
/// hundreds of thousands of characters, so the result was cut or refused.
const int maxToolOutputChars = 40000;

/// The items of [items] kept within [budget] encoded characters, and how
/// many were left out. Items are taken in [order] (indices into [items],
/// most important first; default: as given) and returned in their original
/// order. The first item in [order] is always kept, so a narrow query for one
/// large value still answers.
({List<T> kept, List<T> omitted}) fitWithinBudget<T>(
  List<T> items, {
  int budget = maxToolOutputChars,
  Iterable<int>? order,
}) {
  final keep = <int>{};
  var size = 2; // the enclosing brackets
  for (final i in order ?? Iterable<int>.generate(items.length)) {
    final length = jsonEncode(items[i], toEncodable: (o) => o.toString())
            .length +
        1;
    if (size + length > budget && keep.isNotEmpty) break;
    size += length;
    keep.add(i);
  }
  return (
    kept: [for (var i = 0; i < items.length; i++) if (keep.contains(i)) items[i]],
    omitted: [
      for (var i = 0; i < items.length; i++)
        if (!keep.contains(i)) items[i],
    ],
  );
}

/// `get_provider_state` entries (raw or compact) within [budget]: failed
/// providers first, then the most recently updated. The kept entries stay in
/// their original (name) order. The note is null when nothing was left out.
({List<Object?> entries, String? note}) budgetState(
  List<Object?> entries, {
  int budget = maxToolOutputChars,
}) {
  int rank(Object? e) => e is Map && e['status'] == 'failed' ? 0 : 1;
  int updated(Object? e) =>
      e is Map && e['lastUpdated'] is int ? e['lastUpdated'] as int : 0;
  final order = List<int>.generate(entries.length, (i) => i)
    ..sort((a, b) {
      final byRank = rank(entries[a]).compareTo(rank(entries[b]));
      if (byRank != 0) return byRank;
      return updated(entries[b]).compareTo(updated(entries[a]));
    });
  final fit = fitWithinBudget(entries, budget: budget, order: order);
  return (
    entries: fit.kept,
    note: _budgetNote(
      fit.omitted,
      total: entries.length,
      what: 'provider(s)',
      kept: 'failed ones first, then the most recently updated',
      narrow: 'pass "provider" (a name such as "itemProvider(3)" or an '
          'instanceId)',
    ),
  );
}

/// `get_provider_stats` (compact or full) within [budget], keeping the
/// head of its `providers` list (compact orders it most interesting first).
({Map<String, Object?> stats, String? note}) budgetStats(
  Map<Object?, Object?> stats, {
  int budget = maxToolOutputChars,
}) {
  final providers = stats['providers'];
  if (providers is! List) return (stats: stats.cast(), note: null);
  final fit = fitWithinBudget(providers, budget: budget);
  return (
    stats: {...stats.cast<String, Object?>(), 'providers': fit.kept},
    note: _budgetNote(
      fit.omitted,
      total: providers.length,
      what: 'provider(s)',
      kept: 'flagged and busiest first',
      narrow: 'pass "provider" (a name or an instanceId)',
    ),
  );
}

/// A `get_riverpod_logs` summary within [budget], keeping the providers
/// with the most events (the summary's own order).
({Map<String, Object?> summary, String? note}) budgetSummary(
  Map<Object?, Object?> summary, {
  int budget = maxToolOutputChars,
}) {
  final providers = summary['providers'];
  if (providers is! List) return (summary: summary.cast(), note: null);
  final fit = fitWithinBudget(providers, budget: budget);
  return (
    summary: {...summary.cast<String, Object?>(), 'providers': fit.kept},
    note: _budgetNote(
      fit.omitted,
      total: providers.length,
      what: 'provider(s)',
      kept: 'those with the most events first',
      narrow: 'narrow the log with "provider" or "type"',
    ),
  );
}

/// `get_riverpod_logs` events (oldest first, compact or full) within
/// [budget], keeping the newest. Returns how many older events were left out
/// and the timestamp of the oldest kept one, for [logsSizeNote].
({List<Object?> events, int omitted, int? oldestTs}) budgetEvents(
  List<Object?> events, {
  int budget = maxToolOutputChars,
}) {
  final fit = fitWithinBudget(
    events,
    budget: budget,
    order: Iterable<int>.generate(events.length, (i) => events.length - 1 - i),
  );
  final first = fit.kept.isEmpty ? null : fit.kept.first;
  final ts = first is Map ? first['ts'] ?? first['timestamp'] : null;
  return (
    events: fit.kept,
    omitted: fit.omitted.length,
    oldestTs: ts is int ? ts : null,
  );
}

/// Says how many entries a budgeted result left out, which ones by name
/// (families grouped), and how to read them.
String? _budgetNote(
  List<Object?> omitted, {
  required int total,
  required String what,
  required String kept,
  required String narrow,
}) {
  if (omitted.isEmpty) return null;
  final groups = <String, int>{};
  for (final e in omitted) {
    final name = e is Map ? '${e['provider']}' : '$e';
    final family = RegExp(r'^(.+?)\(.*\)$').firstMatch(name)?.group(1) ?? name;
    groups.update(family, (n) => n + 1, ifAbsent: () => 1);
  }
  final sorted = groups.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final listed = [
    for (final g in sorted.take(10)) g.value > 1 ? '${g.key} ×${g.value}' : g.key,
  ].join(', ');
  final more = sorted.length > 10 ? ', …' : '';
  return 'Note: ${omitted.length} of $total $what were left out to keep the '
      'response small ($kept are shown). Left out: $listed$more. To read '
      'them, $narrow.';
}
