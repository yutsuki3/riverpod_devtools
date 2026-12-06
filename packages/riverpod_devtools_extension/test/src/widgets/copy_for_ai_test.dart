import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools_extension/src/models/provider_info.dart';
import 'package:riverpod_devtools_extension/src/providers/inspector_notifier.dart';
import 'package:riverpod_devtools_extension/src/utils/clipboard.dart';
import 'package:riverpod_devtools_extension/src/widgets/common/copy_button.dart';
import 'package:riverpod_devtools_extension/src/widgets/common/copy_for_ai_button.dart';
import 'package:riverpod_devtools_extension/src/widgets/detail_panel/detail_panel.dart';

void main() {
  testWidgets('Copy for AI puts the selected provider brief on the clipboard',
      (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));

    final notifier = InspectorNotifier();
    addTearDown(notifier.dispose);
    notifier.debugSeed(
      providers: {
        'counterProvider': ProviderInfo(
          id: '1',
          name: 'counterProvider',
          value: const {'type': 'int', 'value': 42},
          status: ProviderStatus.active,
        ),
      },
      events: const [],
    );
    notifier.selectOnly('counterProvider');

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(width: 420, child: DetailPanel(notifier: notifier)),
      ),
    ));

    await tester.tap(find.text('Copy for AI'));
    await tester.pump();

    expect(copied, contains('## Riverpod provider: counterProvider'));
    expect(copied, contains('42'));
    expect(find.text('Copied'), findsOneWidget);

    await tester.pump(const Duration(seconds: 3)); // revert label timer
    expect(find.text('Copy for AI'), findsOneWidget);
  });

  group('copyText', () {
    tearDown(() => copyText = copyWithPlatformClipboard);

    testWidgets('both buttons copy through copyText (DevTools in the app)',
        (tester) async {
      final copied = <String>[];
      copyText = (text) async => copied.add(text);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Column(children: [
            CopyForAiButton(textBuilder: () => 'brief'),
            const CopyButton(textToCopy: 'value'),
          ]),
        ),
      ));
      await tester.tap(find.text('Copy for AI'));
      await tester.tap(find.byType(CopyButton));
      await tester.pump();

      expect(copied, ['brief', 'value']);
      expect(find.text('Copied'), findsOneWidget);
      expect(find.byIcon(Icons.check), findsNWidgets(2));
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('a failed copy is not shown as copied', (tester) async {
      copyText = (text) async => throw PlatformException(code: 'denied');

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Column(children: [
            CopyForAiButton(textBuilder: () => 'brief'),
            const CopyButton(textToCopy: 'value'),
          ]),
        ),
      ));
      await tester.tap(find.text('Copy for AI'));
      await tester.tap(find.byType(CopyButton));
      await tester.pump();

      expect(find.text('Copied'), findsNothing);
      expect(find.byIcon(Icons.check), findsNothing);
    });
  });
}
