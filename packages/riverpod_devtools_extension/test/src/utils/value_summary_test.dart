import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools_extension/src/utils/value_summary.dart';

void main() {
  test('an AsyncLoading reads as loading, not as its wrapper', () {
    expect(
      summarizeValue(
          {'type': 'AsyncLoading<List<String>>', 'asyncState': 'loading'}),
      'loading',
    );
  });

  test('fields sent without a wrapper drop the wrapper keys', () {
    expect(
      summarizeValue({'type': 'Cart', 'itemCount': 2, 'coupon': null}),
      '{itemCount: 2, coupon: null}',
    );
  });

  test('a value with nothing but a type shows the type', () {
    expect(summarizeValue({'type': 'Session'}), 'Session');
  });

  test('a refreshing value keeps its value and says so', () {
    expect(
      summarizeValue({
        'type': 'AsyncData<int>',
        'asyncState': 'data',
        'isLoading': true,
        'string': 'AsyncData<int>(value: 1)',
      }),
      'AsyncData<int>(value: 1) (refreshing)',
    );
  });

  group('a real AsyncValue (Riverpod 2.4.6 and 3.x shapes)', () {
    test('data shows what it holds', () {
      expect(
        summarizeValue({
          'type': 'AsyncData<int>',
          'value': {'value': 1},
          'asyncState': 'data',
        }),
        '1',
      );
      expect(
        summarizeValue({
          'type': 'AsyncData<User>',
          'value': {
            'value': {
              'type': 'User',
              'value': {'name': 'Ann', 'age': 3},
            },
          },
          'asyncState': 'data',
        }),
        '{name: Ann, age: 3}',
      );
    });

    test('loading reads as loading', () {
      expect(
        summarizeValue({
          'type': 'AsyncLoading<int>',
          'value': <String, dynamic>{},
          'asyncState': 'loading',
        }),
        'loading',
      );
    });

    test('an error shows its message, not the parsed stack trace', () {
      expect(
        summarizeValue({
          'type': 'AsyncError<int>',
          'value': {
            'error': 'Bad state: boom',
            'stackTrace': {'type': '#0      main', 'value': <String, dynamic>{}},
          },
          'asyncState': 'error',
        }),
        'error: Bad state: boom',
      );
    });

    test('a refresh keeps the value and says so', () {
      expect(
        summarizeValue({
          'type': 'AsyncData<int>',
          'value': {'isLoading': true, 'value': 1},
          'asyncState': 'data',
          'isLoading': true,
        }),
        '1 (refreshing)',
      );
    });
  });
}

