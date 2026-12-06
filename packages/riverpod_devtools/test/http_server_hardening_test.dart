import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/src/http_server_io.dart';

/// Real-socket checks of the limits that protect the debug app from other
/// local clients. `start()` binds nothing under `flutter test`, so each test
/// binds its own loopback socket and routes it to the server's handler.
void main() {
  /// Status reported when the server closed the connection before a
  /// response could be read.
  const connectionClosed = -1;
  late HttpServer socket;
  late RiverpodDevToolsHttpServer server;
  final calls = <String>[];

  setUp(() async {
    calls.clear();
    server =
        RiverpodDevToolsHttpServer()
          ..commandHandler = (action, provider, value) {
            calls.add('$action $provider');
            return {'status': 'ok'};
          };
    socket = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    socket.listen(server.handleRequestForTesting);
  });

  tearDown(() => socket.close(force: true));

  Future<(int, String)> postCommand(
    List<int> body, {
    bool chunked = false,
  }) async {
    final client = HttpClient();
    try {
      final request = await client.postUrl(
        Uri.parse('http://127.0.0.1:${socket.port}/commands'),
      );
      request.headers.contentType = ContentType.json;
      if (chunked) {
        request.headers.chunkedTransferEncoding = true;
      } else {
        request.contentLength = body.length;
      }
      request.add(body);
      final response = await request.close();
      return (
        response.statusCode,
        await response.transform(utf8.decoder).join(),
      );
    } on HttpException {
      return (connectionClosed, '');
    } on SocketException {
      return (connectionClosed, '');
    } finally {
      client.close(force: true);
    }
  }

  List<int> command() =>
      utf8.encode(jsonEncode({'action': 'invalidate', 'provider': 'p'}));

  test('runs a normal command', () async {
    final (status, body) = await postCommand(command());
    expect(status, 200);
    expect(jsonDecode(body), {'status': 'ok'});
    expect(calls, ['invalidate p']);
  });

  test('refuses a body over the cap by its Content-Length', () async {
    final (status, _) = await postCommand(
      List.filled(maxCommandBodyBytes + 1, 0x20),
    );
    expect(status, HttpStatus.requestEntityTooLarge);
    expect(calls, isEmpty);
  });

  test('refuses a chunked body once it passes the cap', () async {
    final (status, _) = await postCommand(
      List.filled(maxCommandBodyBytes + 1, 0x20),
      chunked: true,
    );
    // The server may close the connection while the rest of the chunked
    // body is still being written; that is a refusal too.
    expect(status, anyOf(HttpStatus.requestEntityTooLarge, connectionClosed));
    expect(calls, isEmpty);
  });

  test('read-only access refuses commands but keeps reads', () async {
    server.commandsDisabled = true;
    final (status, body) = await postCommand(command());
    expect(status, 200);
    final decoded = jsonDecode(body) as Map;
    expect(decoded['status'], 'error');
    expect(decoded['supported'], false);
    expect(calls, isEmpty);

    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final ping =
        await (await client.getUrl(
          Uri.parse('http://127.0.0.1:${socket.port}/ping'),
        )).close();
    expect(ping.statusCode, 200);
  });

  test('read-only access refuses clearing the logs', () async {
    server
      ..commandsDisabled = true
      ..addEvent({'type': 'provider_added', 'provider': 'p', 'seq': 1});
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final response = await (await client
            .deleteUrl(Uri.parse('http://127.0.0.1:${socket.port}/logs')))
        .close();
    expect(response.statusCode, HttpStatus.forbidden);
    expect(server.eventsFor(), hasLength(1));
  });

  test('clearing the logs empties them and states the app clock', () async {
    server.addEvent({'type': 'provider_added', 'provider': 'p', 'seq': 1});
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final response = await (await client
            .deleteUrl(Uri.parse('http://127.0.0.1:${socket.port}/logs')))
        .close();
    expect(response.statusCode, HttpStatus.noContent);
    // Every successful response carries it, like the JSON ones.
    expect(int.tryParse(response.headers.value('x-riverpod-now') ?? ''),
        isNotNull);
    expect(server.eventsFor(), isEmpty);
  });

  test('a non-finite limit is a 400, not a 500', () async {
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    for (final limit in ['NaN', 'Infinity', '1e400']) {
      final response = await (await client.getUrl(Uri.parse(
              'http://127.0.0.1:${socket.port}/logs?limit=$limit')))
          .close();
      await response.drain<void>();
      expect(response.statusCode, HttpStatus.badRequest, reason: limit);
    }
  });
}
