import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools_extension/src/providers/inspector_notifier.dart';
import 'package:riverpod_devtools_extension/src/widgets/event_log/event_log_panel.dart';

void main() {
  testWidgets('the event log says when older events were not loaded',
      (tester) async {
    final notifier = InspectorNotifier();
    addTearDown(notifier.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(width: 600, child: EventLogPanel(notifier: notifier)),
      ),
    ));
    expect(find.textContaining('not loaded'), findsNothing);

    notifier.applySnapshot({
      'omittedEvents': 850,
      'events': const [],
      'providers': const [],
    });
    await tester.pump();

    expect(
      find.text('850 older events were not loaded (large state). '
          'Hot restart to record from the start.'),
      findsOneWidget,
    );
  });
}
