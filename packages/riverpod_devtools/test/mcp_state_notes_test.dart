import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_mcp/client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/src/mcp/riverpod_devtools_mcp_server.dart';
import 'package:stream_channel/stream_channel.dart';

/// get_provider_state explains an empty result for a provider filter.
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

  /// A fake app with no live providers; it flags [unknown] names as never
  /// seen, as the real app does with `x-riverpod-unknown-provider`.
  Future<int> fakeApp({String? unknown}) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final provider = request.uri.queryParameters['provider'];
      request.response.headers.contentType = ContentType.json;
      if (provider != null && provider == unknown) {
        request.response.headers
            .set('x-riverpod-unknown-provider', jsonEncode(['todoProvider']));
      }
      request.response.write('[]');
      await request.response.close();
    });
    return server.port;
  }

  Future<List<String>> state(int port, {String? provider}) async {
    final result = await connection.callTool(CallToolRequest(
      name: 'get_provider_state',
      arguments: {'port': port, if (provider != null) 'provider': provider},
    ));
    expect(result.isError, isNot(isTrue));
    return [for (final c in result.content) (c as TextContent).text];
  }

  test('a known but disposed provider points to its history', () async {
    final port = await fakeApp();
    final texts = await state(port, provider: 'todoProvider');
    expect(texts.first, '[]');
    final note = texts.singleWhere((t) => t.startsWith('Note:'));
    expect(note, contains('no live provider matches "todoProvider"'));
    expect(note, contains('get_riverpod_logs'));
  });

  test('an unknown name keeps its own note, not this one', () async {
    final port = await fakeApp(unknown: 'todo');
    final texts = await state(port, provider: 'todo');
    final notes = texts.where((t) => t.startsWith('Note:')).toList();
    expect(notes, hasLength(1));
    expect(notes.single, contains('Did you mean: todoProvider?'));
  });

  test('no note without a provider filter', () async {
    final port = await fakeApp();
    final texts = await state(port);
    expect(texts, ['[]']);
  });
}
