import 'dart:async';

import 'package:dart_mcp/client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/src/mcp/compact.dart';
import 'package:riverpod_devtools/src/mcp/riverpod_devtools_mcp_server.dart';
import 'package:stream_channel/stream_channel.dart';

void main() {
  group('normalizeEventType', () {
    test('maps both forms of every kind to the full form', () {
      for (final type in eventTypes) {
        final short = type.substring('provider_'.length);
        expect(normalizeEventType(type), type);
        expect(normalizeEventType(short), type);
      }
    });

    test('tolerates case and surrounding spaces', () {
      expect(normalizeEventType(' Failed '), 'provider_failed');
      expect(normalizeEventType('PROVIDER_UPDATED'), 'provider_updated');
    });

    test('rejects anything else', () {
      for (final type in ['', 'error', 'provider_', 'provider_error', 'x']) {
        expect(normalizeEventType(type), isNull, reason: type);
      }
    });

    test('the short form is what compact output shows', () {
      for (final type in eventTypes) {
        final shown = compactEvent({'type': type, 'provider': 'p'})['type'];
        expect(normalizeEventType(shown! as String), type);
      }
    });

    test('the error names the value and every accepted kind', () {
      final message = unknownEventTypeMessage('error');
      expect(message, contains('"error"'));
      for (final short in ['added', 'updated', 'failed', 'disposed']) {
        expect(message, contains(short));
      }
      expect(message, contains('provider_failed'));
    });
  });

  group('get_riverpod_logs', () {
    late ServerConnection connection;

    setUpAll(() async {
      final clientToServer = StreamController<String>();
      final serverToClient = StreamController<String>();
      RiverpodDevToolsMcpServer(
        StreamChannel.withGuarantees(
          clientToServer.stream,
          serverToClient.sink,
        ),
      );
      final client = MCPClient(
        Implementation(name: 'test-client', version: '0.0.0'),
      );
      connection = client.connectServer(
        StreamChannel.withGuarantees(
          serverToClient.stream,
          clientToServer.sink,
        ),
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

    test('an unknown type is an error listing the accepted values', () async {
      // Rejected before any app is contacted, so no app is needed.
      final result = await connection.callTool(
        CallToolRequest(
          name: 'get_riverpod_logs',
          arguments: {'type': 'error'},
        ),
      );
      expect(result.isError, isTrue);
      final text = (result.content.single as TextContent).text;
      expect(text, unknownEventTypeMessage('error'));
    });
  });
}
