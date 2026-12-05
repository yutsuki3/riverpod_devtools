import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools_extension/src/widgets/common/value_view.dart';

void main() {
  Future<void> pump(WidgetTester tester, Map<String, dynamic> data) =>
      tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: ValueView(data: data)),
          ),
        ),
      );

  Finder text(String s) => find.textContaining(s, findRichText: true);

  testWidgets('a cut list shows its type, true size and items, not the '
      'wrapper keys', (tester) async {
    await pump(tester, {
      'type': 'List<int>',
      'string': 'List<int>(10000 items)',
      'items': [
        for (var i = 0; i < 3; i++) {'type': 'int', 'value': i},
      ],
      'truncated': true,
      'totalItems': 10000,
      'lossy': true,
    });
    expect(text('List<int>'), findsOneWidget);
    expect(text('first 3 of 10,000'), findsOneWidget);
    expect(text('[2]: '), findsOneWidget);
    for (final key in ['items:', 'truncated:', 'totalItems:', 'lossy:']) {
      expect(text(key), findsNothing, reason: key);
    }
  });

  testWidgets('a map shows its keys', (tester) async {
    await pump(tester, {
      'type': '_Map<String, int>',
      'entries': [
        {
          'key': 'a',
          'value': {'type': 'int', 'value': 1},
        },
      ],
    });
    expect(text('a: '), findsOneWidget);
    expect(text('entries'), findsNothing);
  });

  testWidgets('a primitive is shown without its type', (tester) async {
    await pump(tester, {'type': 'int', 'value': 42});
    expect(find.text('42'), findsOneWidget);
    expect(text('int'), findsNothing);
  });

  testWidgets('an async value shows its state, refreshing included',
      (tester) async {
    await pump(tester, {
      'type': 'AsyncData<int>',
      'asyncState': 'data',
      'isLoading': true,
      'string': 'AsyncData<int>(value: 1)',
    });
    expect(text('data · refreshing'), findsOneWidget);
    expect(text('AsyncData<int>(value: 1)'), findsOneWidget);
    expect(text('asyncState'), findsNothing);
  });

  testWidgets('a value trimmed for another reason says so', (tester) async {
    await pump(tester, {
      'type': 'Report',
      'string': 'x' * 10,
      'lossy': true,
    });
    expect(text('trimmed'), findsOneWidget);
  });

  testWidgets('a parsed custom class shows its fields', (tester) async {
    await pump(tester, {
      'type': 'User',
      'value': {'name': 'Ann', 'age': 3},
    });
    expect(text('User'), findsOneWidget);
    expect(text('name: '), findsOneWidget);
    expect(text('age: '), findsOneWidget);
  });

  testWidgets('a long collection shows a preview until Show all',
      (tester) async {
    await pump(tester, {
      'type': 'List<int>',
      'items': [
        for (var i = 0; i < 30; i++) {'type': 'int', 'value': i},
      ],
    });
    expect(text('[9]: '), findsOneWidget);
    expect(text('[10]: '), findsNothing);
    await tester.tap(find.text('Show all 30'));
    await tester.pump();
    expect(text('[29]: '), findsOneWidget);
    expect(find.text('Show all 30'), findsNothing);
  });

  testWidgets('sizes have thousands separators', (tester) async {
    await pump(tester, {
      'type': 'List<int>',
      'items': [
        {'type': 'int', 'value': 0},
      ],
      'truncated': true,
      'totalItems': 12345,
      'lossy': true,
    });
    expect(text('first 1 of 12,345'), findsOneWidget);
  });

  testWidgets('an error state can leave its text to the Error section',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: ValueView(
          showErrorText: false,
          data: {
            'type': 'AsyncError<int>',
            'asyncState': 'error',
            'string': 'AsyncError<int>(boom)',
          },
        ),
      ),
    ));
    expect(text('AsyncError<int>'), findsOneWidget);
    expect(text('error'), findsWidgets);
    expect(text('boom'), findsNothing);
  });

  group('a real AsyncValue', () {
    testWidgets('data shows the fields it holds, one level up',
        (tester) async {
      await pump(tester, {
        'type': 'AsyncData<User>',
        'value': {
          'value': {
            'type': 'User',
            'value': {'name': 'Ann', 'age': 3},
          },
        },
        'asyncState': 'data',
      });
      expect(text('AsyncData<User>'), findsOneWidget);
      expect(text('name: '), findsOneWidget);
      expect(text('value: '), findsNothing);
    });

    testWidgets('loading shows only its type and state', (tester) async {
      await pump(tester, {
        'type': 'AsyncLoading<int>',
        'value': <String, dynamic>{},
        'asyncState': 'loading',
      });
      expect(text('loading'), findsOneWidget);
      expect(find.text('{}'), findsNothing);
    });

    testWidgets('an error shows its message, not the parsed stack trace',
        (tester) async {
      await pump(tester, {
        'type': 'AsyncError<int>',
        'value': {
          'error': 'Bad state: boom',
          'stackTrace': {'type': '#0      main', 'value': <String, dynamic>{}},
        },
        'asyncState': 'error',
      });
      expect(text('Bad state: boom'), findsOneWidget);
      expect(text('stackTrace'), findsNothing);
    });
  });
}

