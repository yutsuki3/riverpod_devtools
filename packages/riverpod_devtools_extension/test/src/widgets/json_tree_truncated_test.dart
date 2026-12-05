import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools_extension/src/widgets/common/json_tree_view.dart';

void main() {
  final cut = <String, dynamic>{
    'type': 'List<int>',
    'items': List<Object?>.filled(100, const {'type': 'int', 'value': 0}),
    'truncated': true,
    'totalItems': 10000,
    'lossy': true,
  };

  Future<void> pumpTree(WidgetTester tester, Map<String, dynamic> data) =>
      tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
              body: SingleChildScrollView(child: JsonTreeView(data: data))),
        ),
      );

  testWidgets('a nested truncated collection shows its true size',
      (tester) async {
    await pumpTree(tester, <String, dynamic>{'ids': cut});
    expect(find.textContaining('[10,000 items]', findRichText: true),
        findsOneWidget);
  });

  testWidgets('a truncated collection inside a list shows its true size',
      (tester) async {
    await pumpTree(tester, <String, dynamic>{
      'groups': <dynamic>[cut],
    });
    // The row's text is selectable and takes taps, so use the arrow.
    await tester.tap(find.byIcon(Icons.arrow_right));
    await tester.pump();
    expect(find.textContaining('[10,000 items]', findRichText: true),
        findsOneWidget);
  });

  testWidgets('a nested truncated map shows its true size', (tester) async {
    await pumpTree(tester, <String, dynamic>{
      'byId': <String, dynamic>{
        'type': 'Map<String, int>',
        'entries': <dynamic>[
          for (var i = 0; i < 100; i++)
            <String, dynamic>{'key': '$i', 'value': i},
        ],
        'truncated': true,
        'totalItems': 5000,
        'lossy': true,
      },
    });
    expect(
        find.textContaining('{5,000 keys}', findRichText: true), findsOneWidget);
  });

  testWidgets('nested app data with a type field keeps it as a field',
      (tester) async {
    await pumpTree(tester, <String, dynamic>{
      'account': <String, dynamic>{'type': 'admin', 'name': 'Ann'},
    });
    await tester.tap(find.byIcon(Icons.arrow_right));
    await tester.pump();
    expect(find.textContaining('type: ', findRichText: true), findsOneWidget);
    expect(find.textContaining('"admin"', findRichText: true), findsOneWidget);
    expect(find.textContaining('name: ', findRichText: true), findsOneWidget);
  });

  testWidgets('app data with value and string keys reads as a map',
      (tester) async {
    await pumpTree(tester, <String, dynamic>{
      'weight': <String, dynamic>{'value': 5, 'unit': 'kg', 'string': 7},
    });
    expect(find.textContaining('{3 keys}', findRichText: true), findsOneWidget);
  });
}

