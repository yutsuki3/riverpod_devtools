import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/src/logs_response.dart';
import 'package:riverpod_devtools/src/mcp/compact.dart';

/// An update whose value serializes to about [chars] characters.
Map<String, Object?> _update(int seq, {int chars = 100}) => {
      'type': 'provider_updated',
      'seq': seq,
      'provider': 'p',
      'timestamp': 1000 + seq,
      'previousValue': {'type': 'String', 'string': 'a' * chars},
      'newValue': {'type': 'String', 'string': 'b' * chars},
    };

List<Object?> _decode(String body) => jsonDecode(body) as List<Object?>;

void main() {
  final big = [for (var i = 1; i <= 100; i++) _update(i, chars: 100000)];

  test('a full response keeps the newest events within the budget', () {
    final response = logsResponse(big, view: null);
    final events = _decode(response.body);
    final omitted = 100 - events.length;

    expect(response.body.length, lessThan(maxResponseChars + 1000));
    expect(omitted, greaterThan(0));
    expect((events.last! as Map)['seq'], 100);
    expect((events.first! as Map)['seq'], omitted + 1);
    expect(response.headers['x-riverpod-omitted-by-size'], '$omitted');
    expect(response.headers['x-riverpod-oldest-returned-ts'],
        '${1000 + omitted + 1}');
    expect(response.headers.containsKey('x-riverpod-view'), isFalse);
  });

  test('a compact response is reshaped in the app and loses nothing', () {
    final response = logsResponse(big, view: 'compact');

    expect(_decode(response.body), jsonDecode(jsonEncode(compactEvents(big))));
    expect(response.body.length, lessThan(100000));
    expect(response.headers['x-riverpod-view'], 'compact');
    expect(response.headers.containsKey('x-riverpod-omitted-by-size'), isFalse);
  });

  test('a summary counts every event', () {
    final response = logsResponse(big, view: 'summary');
    final summary = jsonDecode(response.body) as Map;

    expect(summary['eventCount'], 100);
    expect(response.headers['x-riverpod-view'], 'summary');
  });

  test('a small full log is sent whole, as before', () {
    final events = [_update(1), _update(2)];
    final response = logsResponse(events, view: null);

    expect(response.body, jsonEncode(events));
    expect(response.headers, isEmpty);
  });

  test('the newest event is returned even if it alone exceeds the budget', () {
    final response = logsResponse(
      [_update(1), _update(2, chars: maxResponseChars)],
      view: 'full',
    );

    expect((_decode(response.body).single! as Map)['seq'], 2);
    expect(response.headers['x-riverpod-omitted-by-size'], '1');
  });

  test('a value JSON cannot encode is sent as text', () {
    final response = logsResponse([
      {'seq': 1, 'extra': const Duration(seconds: 1)},
    ], view: null);

    expect(response.body, contains('0:00:01'));
  });
}
