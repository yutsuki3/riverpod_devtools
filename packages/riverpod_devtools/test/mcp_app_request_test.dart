import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/src/mcp/app_request.dart';

void main() {
  test('a server that accepts but never answers times out (#146)', () async {
    final silent = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final held = <Socket>[];
    silent.listen(held.add);
    addTearDown(() async {
      for (final s in held) {
        s.destroy();
      }
      await silent.close();
    });

    final watch = Stopwatch()..start();
    await expectLater(
      requestApp(
        Uri.parse('http://localhost:${silent.port}/providers'),
        timeout: const Duration(milliseconds: 300),
      ),
      throwsA(isA<TimeoutException>()),
    );
    expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
  });

  test('a body that stalls after the headers also times out', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final pending = <HttpRequest>[];
    server.listen((request) {
      request.response
        ..statusCode = 200
        ..bufferOutput = false
        ..write('[');
      unawaited(request.response.flush());
      pending.add(request);
    });
    addTearDown(() => server.close(force: true));

    await expectLater(
      requestApp(
        Uri.parse('http://localhost:${server.port}/logs'),
        timeout: const Duration(milliseconds: 300),
      ),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('returns status, headers and body; sends JSON', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final sent =
          await request
              .cast<List<int>>()
              .transform(const SystemEncoding().decoder)
              .join();
      request.response
        ..headers.set('x-test', request.headers.contentType?.mimeType ?? '')
        ..write('echo:$sent');
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));

    final response = await requestApp(
      Uri.parse('http://localhost:${server.port}/commands'),
      method: 'POST',
      jsonBody: '{"a":1}',
    );
    expect(response.statusCode, 200);
    expect(response.headers.value('x-test'), 'application/json');
    expect(response.body, 'echo:{"a":1}');
  });

  group('pingApp', () {
    test('reports an app that answers /ping', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        request.response.write(
          '{"riverpodDevtools":true,"providerCount":2,"eventCount":5}',
        );
        await request.response.close();
      });
      addTearDown(() => server.close(force: true));

      final result = await pingApp(server.port);
      expect(result, isA<PingFound>());
      expect((result as PingFound).app,
          {'port': server.port, 'providerCount': 2, 'eventCount': 5});
    });

    test('a closed port is absent', () async {
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = socket.port;
      await socket.close();
      expect(await pingApp(port), isA<PingAbsent>());
    });

    test('a port that accepts but never answers is unresponsive', () async {
      final silent = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final held = <Socket>[];
      silent.listen(held.add);
      addTearDown(() async {
        for (final s in held) {
          s.destroy();
        }
        await silent.close();
      });

      final result = await pingApp(
        silent.port,
        timeout: const Duration(milliseconds: 300),
      );
      expect(result, isA<PingUnresponsive>());
    });
  });
}
