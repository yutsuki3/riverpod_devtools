import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools/src/http_server_io.dart';

String? check({
  String method = 'GET',
  String path = '/providers',
  String? host = 'localhost:8788',
  String? origin,
  String? contentType,
}) =>
    requestRejection(
      method: method,
      path: path,
      host: host,
      origin: origin,
      contentType: contentType,
    );

void main() {
  test('accepts loopback hosts on any port (forwarded ports included)', () {
    for (final host in [
      'localhost:8788',
      '127.0.0.1:8790',
      '[::1]:8788',
      'LOCALHOST',
      '127.0.0.1',
    ]) {
      expect(check(host: host), isNull, reason: host);
    }
  });

  test('rejects a foreign or missing Host, on every endpoint', () {
    for (final path in ['/ping', '/logs', '/providers', '/graph', '/stats']) {
      expect(check(path: path, host: 'evil.example:8788'), isNotNull);
      expect(check(path: path, host: 'localhost.evil.example'), isNotNull);
      expect(check(path: path, host: null), isNotNull);
    }
    expect(check(method: 'DELETE', path: '/logs', host: '192.168.0.2:8788'),
        isNotNull);
  });

  test('rejects any Origin, even a local one', () {
    expect(check(path: '/ping', origin: 'https://other.example'), isNotNull);
    expect(check(origin: 'http://localhost:3000'), isNotNull);
    expect(check(origin: 'null'), isNotNull);
  });

  test('POST /commands requires a JSON content type', () {
    String? post(String? type) =>
        check(method: 'POST', path: '/commands', contentType: type);
    expect(post('application/json'), isNull);
    expect(post('application/json; charset=utf-8'), isNull);
    expect(post('text/plain'), isNotNull);
    expect(post(null), isNotNull);
  });
}
