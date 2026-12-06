import 'dart:collection';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;

import 'graph_builder.dart';
import 'logs_response.dart';
import 'mcp/compact.dart' show normalizeEventType, similarProviderNames;
import 'mcp_constants.dart';
import 'provider_stats.dart';
import 'utils/coerce_int.dart';

/// Why a request must be refused before any handler runs, or null to serve
/// it. The server is bound to loopback, but a web page open in a browser on
/// the same machine can still reach it: browsers send an `Origin` header,
/// and a DNS-rebinding page arrives under its own host name. The bundled MCP
/// server and `curl` send neither. `adb forward` / `iproxy` keep the host as
/// `localhost` / `127.0.0.1`, so any port is accepted.
String? requestRejection({
  required String method,
  required String path,
  required String? host,
  required String? origin,
  required String? contentType,
}) {
  if (origin != null) return 'Requests from a browser origin are not accepted.';
  if (host == null) return 'Missing Host header.';
  if (!_isLoopbackHost(host)) return 'Host "$host" is not a loopback address.';
  if (method == 'POST' && path == '/commands') {
    final mime = contentType?.split(';').first.trim().toLowerCase();
    if (mime != 'application/json') {
      return 'POST /commands requires Content-Type: application/json.';
    }
  }
  return null;
}

bool _isLoopbackHost(String host) {
  var name = host.trim().toLowerCase();
  if (name.startsWith('[')) {
    final end = name.indexOf(']');
    if (end < 0) return false;
    name = name.substring(1, end);
  } else {
    final colon = name.lastIndexOf(':');
    if (colon >= 0) name = name.substring(0, colon);
  }
  return name == 'localhost' || name == '127.0.0.1' || name == '::1';
}

/// The largest `POST /commands` body the server reads. A command is a few
/// short fields, so anything bigger is refused before it is buffered in
/// memory — otherwise any local process could grow the app's heap at will.
const maxCommandBodyBytes = 64 * 1024;

/// How long an idle keep-alive connection stays open. Bounds the sockets a
/// local client can hold open against the debug app.
const httpIdleTimeout = Duration(seconds: 30);

class RiverpodDevToolsHttpServer {
  RiverpodDevToolsHttpServer({int maxBufferSize = 1000})
    : _maxBufferSize = maxBufferSize;

  final int _maxBufferSize;
  // ListQueue gives O(1) eviction at the front; a plain List would shift
  // every remaining element on each removeAt(0) once the buffer is full,
  // which runs on every provider event in the observed app.
  final ListQueue<Map<String, Object?>> _buffer = ListQueue();

  /// Latest state per live provider, serving `GET /providers`. Entries are
  /// written on add/update/fail events and removed on dispose, so the map
  /// only holds providers that currently exist — unlike the ring buffer it
  /// cannot grow past the number of live providers, and it survives
  /// [clearEvents] (clearing the history does not change current state).
  final Map<String, Map<String, Object?>> _providerSnapshot = {};

  HttpServer? _server;

  /// The port this server actually bound, or null if it isn't running.
  /// May differ from [riverpodDevToolsMcpPort] when an earlier port in the
  /// range was already taken by another debug app.
  int? get boundPort => _server?.port;

  /// Executes state commands (invalidate/refresh) arriving via
  /// `POST /commands` from the MCP server. Wired up by the observer.
  Map<String, Object?> Function(String action, String provider, Object? value)?
      commandHandler;

  /// Set when the app allows read-only MCP access (or none): `POST /commands`
  /// and `DELETE /logs` are then refused, while every read endpoint keeps
  /// working.
  bool commandsDisabled = false;

  /// Shown by `/ping` (and so by `list_riverpod_apps`) to tell running apps
  /// apart; see `RiverpodDevToolsObserver(appName:)`.
  String? appName;

  Future<void> start() async {
    // Avoid binding a real socket during `flutter test` runs — consumers
    // commonly construct RiverpodDevToolsObserver() in their own widget
    // tests, and a lingering HttpServer trips flutter_test's pending-timer
    // check on tear-down.
    if (Platform.environment['FLUTTER_TEST'] == 'true') return;

    // Try each port in the range so a second debug app doesn't silently
    // fail to expose its events — it just takes the next free port, which
    // the MCP server discovers by probing the range.
    for (final port in riverpodDevToolsMcpPorts) {
      try {
        _server = await HttpServer.bind(InternetAddress.loopbackIPv4, port)
          ..idleTimeout = httpIdleTimeout;
        _server!.listen(_handleRequest, onError: (_) {});
        if (port != riverpodDevToolsMcpPort) {
          // debugPrint, not developer.log: this has to reach the
          // `flutter run` console, where a user forwarding a device port
          // (adb forward / iproxy) looks for it.
          debugPrint(
            'riverpod_devtools: port $riverpodDevToolsMcpPort was busy; '
            'this app is exposing its Riverpod events on port $port instead. '
            'MCP tools discover it automatically (on an Android emulator or '
            'a real device, forward this port: adb forward tcp:$port '
            'tcp:$port / iproxy $port $port).',
          );
        }
        return;
      } on SocketException {
        // Port in use (likely another debug app or an unrelated process);
        // try the next one.
        continue;
      } catch (error, stackTrace) {
        developer.log(
          'riverpod_devtools: unexpected error binding port $port.',
          name: 'riverpod_devtools',
          error: error,
          stackTrace: stackTrace,
        );
        return;
      }
    }

    debugPrint(
      'riverpod_devtools: no free port found in '
      '$riverpodDevToolsMcpPort–${riverpodDevToolsMcpPort + riverpodDevToolsMcpPortCount - 1}. '
      'MCP tools will not be able to connect to this app.',
    );
  }

  void stop() {
    _server?.close();
    _server = null;
  }

  /// [isStateReset] only matters for `provider_disposed`: the disposal is a
  /// state reset from an `invalidate` / `refresh` command rather than a
  /// removal. Riverpod sends no update when the rebuild yields an equal value,
  /// so the snapshot entry is kept instead of waiting for an event that never
  /// comes.
  void addEvent(
    Map<String, Object?> event, {
    bool isStateReset = false,
  }) {
    if (_buffer.length >= _maxBufferSize) {
      _buffer.removeFirst();
    }
    _buffer.add(event);
    _updateSnapshot(event, isStateReset: isStateReset);
  }

  void _updateSnapshot(
    Map<String, Object?> event, {
    required bool isStateReset,
  }) {
    final provider = event['provider'];
    if (provider is! String) return;
    // Key the snapshot by the stable, session-unique instanceId — NOT the
    // display name, which can be shared by several providers (unnamed, or a
    // duplicated `name:`). Keying by name silently dropped all but one of
    // them. Fall back to the name only for payloads from older observers
    // that predate instanceId.
    final key = event['instanceId'] is String
        ? event['instanceId'] as String
        : provider;

    Map<String, Object?> entry(String status, Object? value) => {
      'provider': provider,
      if (event['instanceId'] != null) 'instanceId': event['instanceId'],
      if (event['nameIsUnique'] == false) 'nameIsUnique': false,
      if (event['family'] != null) 'family': event['family'],
      'providerId': event['providerId'],
      'status': status,
      'value': value,
      'dependencies': event['dependencies'],
      'lastUpdated': event['timestamp'],
      'seq': event['seq'],
    };

    switch (event['type']) {
      case 'provider_added':
        _providerSnapshot[key] = entry('active', event['value']);
      case 'provider_updated':
        _providerSnapshot[key] = entry('active', event['newValue']);
      case 'provider_failed':
        // The element still exists and holds its previous value; record the
        // failure alongside it.
        _providerSnapshot[key] = entry(
          'failed',
          _providerSnapshot[key]?['value'],
        )..['error'] = event['error'];
      case 'provider_disposed':
        if (!isStateReset) _providerSnapshot.remove(key);
    }
  }

  /// Null when [provider] names (or is the instanceId of) a provider this
  /// server has seen, in its current state or its buffered events; otherwise
  /// the known names that look like it (#176).
  List<String>? unknownProviderSuggestions(String provider) {
    final names = <String>{};
    bool known(Map<String, Object?> entry) {
      if (entry['provider'] == provider || entry['instanceId'] == provider) {
        return true;
      }
      if (entry['provider'] case final String name) names.add(name);
      return false;
    }

    if (_providerSnapshot.values.any(known) || _buffer.any(known)) return null;
    return similarProviderNames(provider, names);
  }

  /// The `x-riverpod-unknown-provider` header for a request filtered by
  /// [provider]: present (a JSON list of similar names) only when no such
  /// provider has been seen.
  Map<String, String> _unknownProviderHeader(String? provider) {
    if (provider == null || provider.isEmpty) return const {};
    final suggestions = unknownProviderSuggestions(provider);
    if (suggestions == null) return const {};
    return {'x-riverpod-unknown-provider': jsonEncode(suggestions)};
  }

  /// Current state of live providers (sorted by name), or just those
  /// matching [provider] when given — [provider] matches either a display
  /// name (may return several entries when the name is shared) or an exact
  /// instanceId. Empty if nothing matches / was disposed.
  List<Map<String, Object?>> providerSnapshot({String? provider}) {
    // Whether a name is shared is a fact about the live providers now, not
    // about what was true when each entry's last event was recorded.
    final sharing = <Object?, int>{};
    for (final entry in _providerSnapshot.values) {
      sharing.update(entry['provider'], (n) => n + 1, ifAbsent: () => 1);
    }
    Iterable<Map<String, Object?>> entries = _providerSnapshot.values.map(
      (entry) => {
        ...entry,
        if (sharing[entry['provider']]! > 1) 'nameIsUnique': false,
      }..removeWhere(
          (key, value) =>
              key == 'nameIsUnique' && sharing[entry['provider']] == 1,
        ),
    );
    if (provider != null && provider.isNotEmpty) {
      entries = entries.where(
        (e) => e['provider'] == provider || e['instanceId'] == provider,
      );
    }
    return entries.toList(growable: false)..sort(
      (a, b) => (a['provider'] as String).compareTo(b['provider'] as String),
    );
  }

  /// Runtime status per live provider (by display name), merged into the
  /// dependency graph — which is keyed on definition names. When several
  /// instances share a name, "active" wins over "failed" so the graph node
  /// isn't marked failed just because one same-named instance failed.
  Map<String, String> get _runtimeStatuses {
    final byName = <String, String>{};
    for (final entry in _providerSnapshot.values) {
      // Graph nodes are definitions: a family instance counts for its family.
      final name = (entry['family'] ?? entry['provider']) as String;
      final status = entry['status'] as String;
      if (byName[name] != 'active') byName[name] = status;
    }
    return byName;
  }

  /// Live family instances' display names, by family.
  Map<String, List<String>> get _familyInstances {
    final byFamily = <String, List<String>>{};
    for (final entry in _providerSnapshot.values) {
      final family = entry['family'];
      if (family is String) {
        (byFamily[family] ??= []).add(entry['provider'] as String);
      }
    }
    return byFamily;
  }

  /// The `GET /graph` payload, optionally focused on [focus].
  Map<String, Object?> graph({String? focus}) => buildDependencyGraph(
        runtimeStatus: _runtimeStatuses,
        familyInstances: _familyInstances,
        focusProvider: focus,
      );

  void clearEvents() {
    _buffer.clear();
  }

  /// `seq` of the oldest event still buffered, or null when the buffer is
  /// empty (or holds no sequenced events). Anything older was evicted by the
  /// size cap or dropped by [clearEvents]; a client that last saw `seq` N can
  /// tell it missed events when this is greater than N + 1.
  int? get oldestSeq {
    if (_buffer.isEmpty) return null;
    final seq = _buffer.first['seq'];
    return seq is int ? seq : null;
  }

  /// Returns buffered events, optionally filtered by provider (name or
  /// instanceId), event [type] (`provider_failed`, or the short `failed`
  /// that compact output shows; anything else matches only itself), and/or
  /// a timestamp window ([since] / [until], inclusive, in milliseconds since
  /// epoch) and/or to events newer than [sinceSeq] (exclusive — pass the
  /// last `seq` already seen to fetch only what came after it), truncated to
  /// the most recent [limit] entries (chronological order is preserved). A negative
  /// [limit] is treated as 0 (empty result).
  List<Map<String, Object?>> eventsFor({
    String? provider,
    String? type,
    int? limit,
    int? since,
    int? until,
    int? sinceSeq,
  }) {
    if (limit != null && limit < 0) limit = 0;
    final hasProvider = provider != null && provider.isNotEmpty;
    final hasType = type != null && type.isNotEmpty;
    if (hasType) type = normalizeEventType(type) ?? type;
    final hasWindow = since != null || until != null;
    final hasSinceSeq = sinceSeq != null;
    if (hasProvider || hasType || hasWindow || hasSinceSeq) {
      bool matches(Map<String, Object?> event) {
        if (hasSinceSeq) {
          final seq = event['seq'];
          if (seq is! int || seq <= sinceSeq) return false;
        }
        if (hasProvider &&
            event['provider'] != provider &&
            event['instanceId'] != provider) {
          return false;
        }
        if (hasType && event['type'] != type) return false;
        if (hasWindow) {
          final ts = event['timestamp'];
          final tsMs = ts is int ? ts : null;
          if (since != null && (tsMs == null || tsMs < since)) return false;
          if (until != null && (tsMs == null || tsMs > until)) return false;
        }
        return true;
      }

      final list = _buffer.where(matches).toList(growable: false);
      if (limit == null || list.length <= limit) return list;
      return list.sublist(list.length - limit);
    }
    // No filter: take the tail directly so only `limit` elements are ever
    // materialized instead of copying the whole buffer first.
    if (limit == null || _buffer.length <= limit) {
      return _buffer.toList(growable: false);
    }
    return _buffer.skip(_buffer.length - limit).toList(growable: false);
  }

  /// How many events matching these filters were left out because of
  /// [limit] (which keeps only the most recent ones). 0 when nothing was cut.
  int omittedByLimit({
    String? provider,
    String? type,
    int? limit,
    int? since,
    int? until,
    int? sinceSeq,
  }) {
    if (limit == null) return 0;
    final matching = eventsFor(
      provider: provider,
      type: type,
      since: since,
      until: until,
      sinceSeq: sinceSeq,
    ).length;
    final omitted = matching - (limit < 0 ? 0 : limit);
    return omitted > 0 ? omitted : 0;
  }

  /// Serves [request] as the bound server would, for tests that bind their
  /// own socket (`start()` does nothing under `flutter test`).
  @visibleForTesting
  Future<void> handleRequestForTesting(HttpRequest request) =>
      _handleRequest(request);

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      final rejection = requestRejection(
        method: request.method,
        path: request.uri.path,
        host: request.headers.value(HttpHeaders.hostHeader),
        origin: request.headers.value('origin'),
        contentType: request.headers.value(HttpHeaders.contentTypeHeader),
      );
      if (rejection != null) {
        request.response
          ..statusCode = HttpStatus.forbidden
          ..write(rejection);
        await request.response.close();
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/ping') {
        // Lightweight discovery endpoint: the MCP server probes every port
        // in the range and uses this to tell instances apart.
        await _writeJson(request, {
          'riverpodDevtools': true,
          'port': _server?.port,
          // Tells apps apart in list_riverpod_apps (#176).
          if (appName != null) 'appName': appName,
          'platform': Platform.operatingSystem,
          'pid': pid,
          'providerCount': _providerSnapshot.length,
          'eventCount': _buffer.length,
        });
      } else if (request.method == 'GET' && request.uri.path == '/logs') {
        final params = request.uri.queryParameters;

        int? limit;
        final rawLimit = params['limit'];
        if (rawLimit != null) {
          // Accept "50" and "50.0" (some clients format integers as
          // doubles); reject anything else explicitly instead of silently
          // returning the full buffer.
          limit = coerceInt(rawLimit);
          if (limit == null || limit < 0) {
            request.response
              ..statusCode = 400
              ..write('Invalid "limit": expected a non-negative integer.');
            await request.response.close();
            return;
          }
        }

        int? since, until, sinceSeq;
        for (final name in const ['since', 'until', 'sinceSeq']) {
          final raw = params[name];
          if (raw == null) continue;
          final parsed = coerceInt(raw);
          if (parsed == null) {
            request.response
              ..statusCode = 400
              ..write(
                name == 'sinceSeq'
                    ? 'Invalid "sinceSeq": expected an integer event seq.'
                    : 'Invalid "$name": expected epoch milliseconds.',
              );
            await request.response.close();
            return;
          }
          switch (name) {
            case 'since':
              since = parsed;
            case 'until':
              until = parsed;
            default:
              sinceSeq = parsed;
          }
        }

        final events = eventsFor(
          provider: params['provider'],
          type: params['type'],
          limit: limit,
          since: since,
          until: until,
          sinceSeq: sinceSeq,
        );
        // A `sinceSeq` poll that `limit` cut short would otherwise skip the
        // older events silently; report how many.
        final omitted = sinceSeq == null
            ? 0
            : omittedByLimit(
                provider: params['provider'],
                type: params['type'],
                limit: limit,
                since: since,
                until: until,
                sinceSeq: sinceSeq,
              );
        final response = logsResponse(events, view: params['view']);
        await _writeBody(
          request,
          response.body,
          // Lets the MCP side flag events lost to eviction/clear (or cut by
          // `limit` or size) without changing the response body's shape.
          headers: {
            'x-riverpod-oldest-seq': '${oldestSeq ?? ''}',
            if (omitted > 0) 'x-riverpod-omitted-by-limit': '$omitted',
            ..._unknownProviderHeader(params['provider']),
            ...response.headers,
          },
        );
      } else if (request.method == 'GET' && request.uri.path == '/providers') {
        final provider = request.uri.queryParameters['provider'];
        await _writeJson(
          request,
          providerSnapshot(provider: provider),
          headers: _unknownProviderHeader(provider),
        );
      } else if (request.method == 'GET' && request.uri.path == '/graph') {
        await _writeJson(
          request,
          graph(focus: request.uri.queryParameters['provider']),
        );
      } else if (request.method == 'GET' && request.uri.path == '/stats') {
        final provider = request.uri.queryParameters['provider'];
        final stats = buildProviderStats(
          _buffer.toList(growable: false),
          provider: provider,
        );
        await _writeJson(
          request,
          stats,
          headers: _unknownProviderHeader(provider),
        );
      } else if (request.method == 'POST' && request.uri.path == '/commands') {
        await _handleCommand(request);
      } else if (request.method == 'DELETE' && request.uri.path == '/logs') {
        if (commandsDisabled) {
          // DevTools replays this same buffer on reconnect, so a read-only
          // client must not be able to empty it.
          request.response
            ..statusCode = HttpStatus.forbidden
            ..write('This app allows read-only MCP access; '
                'clearing the logs is disabled.');
          await request.response.close();
          return;
        }
        clearEvents();
        request.response
          ..statusCode = 204
          ..headers.set('x-riverpod-now', _nowHeader());
        await request.response.close();
      } else {
        request.response.statusCode = 404;
        await request.response.close();
      }
    } catch (_) {
      try {
        request.response.statusCode = 500;
        await request.response.close();
      } catch (_) {}
    }
  }

  /// `POST /commands` with a JSON body of `action` (`invalidate`, `refresh`
  /// or `set`), `provider` (the name) and, for `set`, an optional primitive
  /// `value`. Always answers 200 with a JSON body carrying
  /// `status: ok | error` — the MCP server relays the body as-is.
  Future<void> _handleCommand(HttpRequest request) async {
    if (commandsDisabled) {
      await _writeJson(request, {
        'status': 'error',
        'supported': false,
        'message': 'This app allows read-only MCP access '
            '(RiverpodDevToolsObserver(mcpAccess: McpAccess.readOnly)); '
            'invalidate/refresh/set are disabled.',
      });
      return;
    }
    final handler = commandHandler;
    if (handler == null) {
      await _writeJson(request, {
        'status': 'error',
        'message': 'Command handler not ready (no observer attached).',
      });
      return;
    }

    if (request.contentLength > maxCommandBodyBytes) {
      await _refuseTooLarge(request);
      return;
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in request) {
      bytes.add(chunk);
      if (bytes.length > maxCommandBodyBytes) {
        // A chunked body has no Content-Length: stop reading as soon as it
        // passes the cap instead of buffering the rest.
        await _refuseTooLarge(request);
        return;
      }
    }

    Object? payload;
    try {
      payload = jsonDecode(utf8.decode(bytes.takeBytes()));
    } catch (_) {
      // Falls through to the shape check below.
    }
    if (payload is! Map ||
        payload['action'] is! String ||
        payload['provider'] is! String) {
      await _writeJson(request, {
        'status': 'error',
        'message':
            'Expected JSON body {"action": "invalidate"|"refresh"|"set", '
            '"provider": "<name>", "value"?: <primitive>}.',
      });
      return;
    }

    final action = payload['action'] as String;
    // The "set" action carries the new value; require the key so an omitted
    // value is a clear error rather than a silent set-to-null.
    if (action == 'set' && !payload.containsKey('value')) {
      await _writeJson(request, {
        'status': 'error',
        'message': 'The "set" action requires a "value" field '
            '(a primitive: number, boolean, string, or null).',
      });
      return;
    }

    await _writeJson(
      request,
      handler(action, payload['provider'] as String, payload['value']),
    );
  }

  /// The `x-riverpod-now` header every successful response carries.
  static String _nowHeader() => '${DateTime.now().millisecondsSinceEpoch}';

  Future<void> _refuseTooLarge(HttpRequest request) async {
    request.response
      ..statusCode = HttpStatus.requestEntityTooLarge
      ..headers.set(HttpHeaders.connectionHeader, 'close')
      ..write('POST /commands body exceeds $maxCommandBodyBytes bytes.');
    await request.response.close();
  }

  Future<void> _writeJson(
    HttpRequest request,
    Object payload, {
    Map<String, String> headers = const {},
  }) =>
      _writeBody(
        request,
        jsonEncode(payload, toEncodable: (obj) => obj.toString()),
        headers: headers,
      );

  Future<void> _writeBody(
    HttpRequest request,
    String json, {
    Map<String, String> headers = const {},
  }) async {
    request.response
      ..statusCode = 200
      ..headers.contentType = ContentType.json
      // The app's clock, which every timestamp it sends uses: the MCP
      // process reports ages against it, not against its own clock (a real
      // device's may differ).
      ..headers.set('x-riverpod-now', _nowHeader());
    headers.forEach(request.response.headers.set);
    request.response.write(json);
    await request.response.close();
  }
}
