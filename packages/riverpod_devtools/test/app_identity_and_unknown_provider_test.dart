import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/riverpod_devtools.dart';
import 'package:riverpod_devtools/src/http_server_io.dart';
import 'package:riverpod_devtools/src/mcp/app_request.dart';
import 'package:riverpod_devtools/src/mcp/compact.dart';

/// #176: telling apps apart, unknown provider names, and when the observer
/// opens its port.
void main() {
  group('similarProviderNames', () {
    const known = ['counterProvider', 'cartProvider', 'userProvider'];

    test('suggests close names, closest first', () {
      expect(similarProviderNames('countProvider', known), ['counterProvider']);
      expect(similarProviderNames('CounterProvider', known).first,
          'counterProvider');
      expect(similarProviderNames('cart', known), ['cartProvider']);
    });

    test('suggests nothing for an unrelated name', () {
      expect(similarProviderNames('weatherForecast', known), isEmpty);
    });

    test('the note names the provider and the suggestions', () {
      final note = unknownProviderNote('countProvider', ['counterProvider']);
      expect(note, contains('"countProvider"'));
      expect(note, contains('Did you mean: counterProvider?'));
      expect(unknownProviderNote('x', const []), isNot(contains('Did you')));
    });
  });

  group('unknownProviderSuggestions', () {
    test('null for a current, a disposed-only, or an instanceId match', () {
      final server = RiverpodDevToolsHttpServer()
        ..addEvent({
          'type': 'provider_added',
          'provider': 'counterProvider',
          'instanceId': 'i1',
          'seq': 1,
        });
      expect(server.unknownProviderSuggestions('counterProvider'), isNull);
      expect(server.unknownProviderSuggestions('i1'), isNull);
      server.addEvent({
        'type': 'provider_disposed',
        'provider': 'counterProvider',
        'instanceId': 'i1',
        'seq': 2,
      });
      expect(server.unknownProviderSuggestions('counterProvider'), isNull);
      expect(server.unknownProviderSuggestions('countProvider'),
          ['counterProvider']);
    });
  });

  group('over a real socket', () {
    late HttpServer socket;
    late RiverpodDevToolsHttpServer server;

    setUp(() async {
      server = RiverpodDevToolsHttpServer()
        ..appName = 'shop'
        ..addEvent({
          'type': 'provider_added',
          'provider': 'counterProvider',
          'value': {'type': 'int', 'value': 1},
          'seq': 1,
          'timestamp': 1,
        });
      socket = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      socket.listen(server.handleRequestForTesting);
    });

    tearDown(() => socket.close(force: true));

    Future<HttpClientResponse> get(String pathAndQuery) async {
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      return (await client.getUrl(
        Uri.parse('http://127.0.0.1:${socket.port}$pathAndQuery'),
      ))
          .close();
    }

    test('ping tells the app apart', () async {
      final result = await pingApp(socket.port);
      final app = (result as PingFound).app;
      expect(app['appName'], 'shop');
      expect(app['platform'], Platform.operatingSystem);
      expect(app['pid'], pid);
    });

    test('every read endpoint sends the app clock', () async {
      for (final path in ['/logs', '/providers', '/stats', '/graph']) {
        final before = DateTime.now().millisecondsSinceEpoch;
        final response = await get(path);
        final now = int.parse(response.headers.value('x-riverpod-now')!);
        expect(now, greaterThanOrEqualTo(before), reason: path);
        expect(now, lessThanOrEqualTo(DateTime.now().millisecondsSinceEpoch),
            reason: path);
        await response.drain<void>();
      }
    });

    test('a filter by an unknown name is flagged on every endpoint', () async {
      for (final path in ['/logs', '/providers', '/stats']) {
        final unknown = await get('$path?provider=countProvider');
        expect(
          jsonDecode(unknown.headers.value('x-riverpod-unknown-provider')!),
          ['counterProvider'],
          reason: path,
        );
        await unknown.drain<void>();

        final known = await get('$path?provider=counterProvider');
        expect(known.headers.value('x-riverpod-unknown-provider'), isNull,
            reason: path);
        await known.drain<void>();
      }
    });
  });

  group('observer port', () {
    test('an observer that never observes does not ask for a port', () {
      final observer = RiverpodDevToolsObserver();
      expect(observer.httpServerStartedForTesting, isFalse);
    });

    test('it asks once it sees a provider', () {
      final observer = RiverpodDevToolsObserver();
      final container = ProviderContainer(observers: [observer]);
      addTearDown(container.dispose);
      container.read(Provider((ref) => 0, name: 'p'));
      expect(observer.httpServerStartedForTesting, isTrue);
    });

    test('never with McpAccess.disabled', () {
      final observer = RiverpodDevToolsObserver(mcpAccess: McpAccess.disabled);
      final container = ProviderContainer(observers: [observer]);
      addTearDown(container.dispose);
      container.read(Provider((ref) => 0, name: 'p'));
      expect(observer.httpServerStartedForTesting, isFalse);
    });
  });
}
