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
