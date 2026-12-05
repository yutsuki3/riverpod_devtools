import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_mcp/client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/src/mcp/riverpod_devtools_mcp_server.dart';
import 'package:stream_channel/stream_channel.dart';

/// The MCP tools state ages against the clock the app sends in
/// `x-riverpod-now`, and none for an app that does not send it.
void main() {
  late ServerConnection connection;

  setUpAll(() async {
    final clientToServer = StreamController<String>();
    final serverToClient = StreamController<String>();
    RiverpodDevToolsMcpServer(
      StreamChannel.withGuarantees(clientToServer.stream, serverToClient.sink),
    );
    final client = MCPClient(
      Implementation(name: 'test-client', version: '0.0.0'),
    );
    connection = client.connectServer(
      StreamChannel.withGuarantees(serverToClient.stream, clientToServer.sink),
    );
    await connection.initialize(
      InitializeRequest(
        protocolVersion: ProtocolVersion.latestSupported,
        capabilities: client.capabilities,
        clientInfo: client.implementation,
      ),
    );
    connection.notifyInitialized();
  });

  /// A fake app whose clock reads [now] (none when null), with one provider
  /// updated at 1000 and events at 1000 and 4000.
  Future<int> fakeApp({required int? now}) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final body = switch (request.uri.path) {
        '/providers' => [
            {'provider': 'a', 'status': 'active', 'lastUpdated': 1000},
          ],
        '/logs' => [
            {'seq': 1, 'type': 'added', 'provider': 'a', 'ts': 1000},
            {'seq': 2, 'type': 'updated', 'provider': 'a', 'ts': 4000},
          ],
        _ => const <Object>[],
      };
      request.response.headers.contentType = ContentType.json;
      if (now != null) request.response.headers.set('x-riverpod-now', '$now');
      if (request.uri.path == '/logs') {
        request.response.headers.set('x-riverpod-view', 'compact');
      }
      request.response.write(jsonEncode(body));
      await request.response.close();
    });
    return server.port;
  }

  Future<List<String>> call(String tool, int port) async {
    final result = await connection.callTool(
      CallToolRequest(name: tool, arguments: {'port': port}),
    );
    expect(result.isError, isNot(isTrue));
    return [for (final c in result.content) (c as TextContent).text];
  }

  test('get_provider_state says how long ago, on the app clock', () async {
    final port = await fakeApp(now: 13000);
    final texts = await call('get_provider_state', port);
    final entry = (jsonDecode(texts.first) as List).single as Map;
    expect(entry['lastUpdated'], 1000);
    expect(entry['ago'], '12s');
  });

  test('get_riverpod_logs adds a Now note on the app clock', () async {
    final port = await fakeApp(now: 64000);
    final texts = await call('get_riverpod_logs', port);
    expect(jsonDecode(texts.first), hasLength(2));
    final note = texts.singleWhere((t) => t.startsWith('Now:'));
    expect(note, startsWith('Now: 64000 '));
    expect(note, contains('these events were all 1m ago'));
  });

  test('an app that does not send its clock gets no ages', () async {
    final port = await fakeApp(now: null);
    final state = await call('get_provider_state', port);
    final entry = (jsonDecode(state.first) as List).single as Map;
    expect(entry['lastUpdated'], 1000);
    expect(entry.containsKey('ago'), isFalse);

    final logs = await call('get_riverpod_logs', port);
    expect(logs.where((t) => t.startsWith('Now:')), isEmpty);
  });
}
