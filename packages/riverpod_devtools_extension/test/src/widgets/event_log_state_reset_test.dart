import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools_extension/src/models/event_type.dart';
import 'package:riverpod_devtools_extension/src/models/provider_event.dart';
import 'package:riverpod_devtools_extension/src/providers/inspector_notifier.dart';
import 'package:riverpod_devtools_extension/src/widgets/event_log/event_log_panel.dart';

void main() {
  testWidgets('a state-reset disposal reads as a reset, not a removal',
      (tester) async {
    final notifier = InspectorNotifier();
    addTearDown(notifier.dispose);
    ProviderEvent disposed(int seq, {required bool reset}) => ProviderEvent(
          type: EventType.disposed,
          providerId: '$seq',
          providerName: reset ? 'recomputed' : 'removed',
          timestamp: DateTime(2026, 1, 1, 12, 0, seq),
          seq: seq,
          isStateReset: reset,
        );
    notifier.debugSeed(providers: const {}, events: [
      disposed(2, reset: true),
      disposed(1, reset: false),
    ]);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(width: 600, child: EventLogPanel(notifier: notifier)),
      ),
    ));

    expect(find.text('RESET'), findsOneWidget);
    expect(find.text('state reset — still alive'), findsOneWidget);
    expect(find.text('DISPOSED'), findsOneWidget);
    expect(find.text('disposed'), findsOneWidget);
  });
}
