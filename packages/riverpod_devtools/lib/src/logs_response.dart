import 'dart:convert';

import 'mcp/compact.dart';

/// Upper bound on the encoded size of the events in one response (about 4 MB
/// for ASCII text). Responses are built in one go on the app's UI thread, so
/// an app with large state must not send its whole 1000-event buffer: that
/// was tens of megabytes and a visible stall.
const maxResponseChars = 4000000;

/// Encodes the newest of [events] (given oldest first) that fit in
/// [maxResponseChars], keeping their order. With [keepNewest], the newest one
/// is included even if it is larger than the budget on its own.
List<String> encodeNewestWithinBudget(
  List<Object?> events, {
  bool keepNewest = false,
}) {
  final encoded = <String>[];
  var size = 0;
  for (var i = events.length - 1; i >= 0; i--) {
    final json = jsonEncode(events[i], toEncodable: (obj) => obj.toString());
    size += json.length + 1;
    if (size > maxResponseChars && !(keepNewest && encoded.isEmpty)) break;
    encoded.add(json);
  }
  return encoded.reversed.toList(growable: false);
}

/// The body and extra headers of `GET /logs` for [events] (oldest first).
///
/// `view=compact` / `view=summary` are reshaped here rather than in the MCP
/// process, so the app sends only what the AI will see; `x-riverpod-view`
/// says it was done. Other views get the events as they are. Either way only
/// the newest events within [maxResponseChars] are sent, and
/// `x-riverpod-omitted-by-size` / `x-riverpod-oldest-returned-ts` say how
/// many older ones were left out and where the response starts.
({String body, Map<String, String> headers}) logsResponse(
  List<Object?> events, {
  required String? view,
}) {
  if (view == 'summary') {
    // One entry per provider: small however large the log is.
    return (
      body: jsonEncode(
        summarizeEvents(events),
        toEncodable: (obj) => obj.toString(),
      ),
      headers: {'x-riverpod-view': 'summary'},
    );
  }

  final compact = view == 'compact';
  final shaped = compact ? compactEvents(events) : events;
  final encoded = encodeNewestWithinBudget(shaped, keepNewest: true);
  final omitted = shaped.length - encoded.length;
  final oldest = omitted > 0 ? events[events.length - encoded.length] : null;
  final oldestTs = oldest is Map ? oldest['timestamp'] : null;
  return (
    body: '[${encoded.join(',')}]',
    headers: {
      if (compact) 'x-riverpod-view': 'compact',
      if (omitted > 0) 'x-riverpod-omitted-by-size': '$omitted',
      if (oldestTs != null) 'x-riverpod-oldest-returned-ts': '$oldestTs',
    },
  );
}
