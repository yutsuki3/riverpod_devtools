import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// A response from the app's debug HTTP server.
typedef AppResponse = ({int statusCode, HttpHeaders headers, String body});

/// How long one request to the app may take, body included. Generous for a
/// local server; it exists so a call cannot hang forever when the app
/// accepts the connection but cannot answer (e.g. paused at a breakpoint).
const appRequestTimeout = Duration(seconds: 10);

/// Sends one request to the app and reads the whole response within
/// [timeout], or throws a [TimeoutException]. [jsonBody] is sent as
/// `application/json`.
Future<AppResponse> requestApp(
  Uri uri, {
  String method = 'GET',
  String? jsonBody,
  Duration timeout = appRequestTimeout,
}) async {
  final client = HttpClient()..connectionTimeout = timeout;
  try {
    return await () async {
      final request = await client.openUrl(method, uri);
      if (jsonBody != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonBody);
      }
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      return (
        statusCode: response.statusCode,
        headers: response.headers,
        body: body,
      );
    }().timeout(timeout);
  } finally {
    // force: a timed-out request still holds its connection open.
    client.close(force: true);
  }
}

/// The host every request to the app goes to. The app binds IPv4 loopback
/// only, so name it exactly: `localhost` may resolve to `::1` first, where a
/// different process could be listening on the same port.
const appHost = '127.0.0.1';

/// What a `/ping` probe of one port found.
sealed class PingResult {
  const PingResult();
}

/// A riverpod_devtools app answered; [app] is its summary for discovery.
final class PingFound extends PingResult {
  const PingFound(this.app);
  final Map<String, Object?> app;
}

/// Nothing usable is listening (closed port, or another service).
final class PingAbsent extends PingResult {
  const PingAbsent();
}

/// Something accepted the connection but did not answer in time — most
/// likely a riverpod_devtools app paused in the debugger.
final class PingUnresponsive extends PingResult {
  const PingUnresponsive();
}

/// Probes `/ping` on [port]. Each step is bounded by [timeout].
Future<PingResult> pingApp(
  int port, {
  Duration timeout = const Duration(seconds: 1),
}) async {
  final client = HttpClient()..connectionTimeout = timeout;
  try {
    final HttpClientRequest request;
    try {
      request = await client
          .getUrl(Uri(scheme: 'http', host: appHost, port: port, path: '/ping'))
          .timeout(timeout);
    } catch (_) {
      return const PingAbsent();
    }
    // Connected: from here on, silence means the app cannot answer.
    try {
      final response = await request.close().timeout(timeout);
      if (response.statusCode != 200) return const PingAbsent();
      final body =
          await response.transform(utf8.decoder).join().timeout(timeout);
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['riverpodDevtools'] == true) {
        return PingFound({
          'port': port,
          // Absent from older apps.
          if (decoded['appName'] != null) 'appName': decoded['appName'],
          if (decoded['platform'] != null) 'platform': decoded['platform'],
          if (decoded['pid'] != null) 'pid': decoded['pid'],
          'providerCount': decoded['providerCount'],
          'eventCount': decoded['eventCount'],
        });
      }
      return const PingAbsent();
    } on TimeoutException {
      return const PingUnresponsive();
    } catch (_) {
      return const PingAbsent();
    }
  } finally {
    client.close(force: true);
  }
}
