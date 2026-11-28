import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools_extension/src/models/provider_info.dart';
import 'package:riverpod_devtools_extension/src/providers/inspector_notifier.dart';
import 'package:riverpod_devtools_extension/src/utils/provider_brief.dart';
import 'package:riverpod_devtools_extension/src/utils/session_io.dart';

void main() {
  late InspectorNotifier notifier;
  var seq = 0;

  setUp(() => notifier = InspectorNotifier());
  tearDown(() => notifier.dispose());

  void send(String kind, String name, String instanceId,
      [Map<String, dynamic> extra = const {}]) {
    seq++;
    notifier.handleExtensionEvent('riverpod:provider_$kind', {
      'seq': seq,
      'provider': name,
      'instanceId': instanceId,
      'providerId': instanceId,
      'value': {'type': 'int', 'value': seq},
      'newValue': {'type': 'int', 'value': seq},
      ...extra,
    });
  }

  test('providers sharing a name are separate entries (#145)', () {
    send('added', 'count', 'p0');
    send('added', 'count', 'p1');
    send('updated', 'count', 'p1');
    send('disposed', 'count', 'p0');

    final providers = notifier.state.providers;
    expect(providers.keys, ['count', 'count #2']);
    expect(providers['count']!.status, ProviderStatus.disposed);
    expect(providers['count #2']!.status, ProviderStatus.active);
    expect(providers['count #2']!.instanceId, 'p1');
    expect(providers['count #2']!.appName, 'count');
    expect(providers['count #2']!.definition, 'count');
    expect(notifier.eventsFor('count'), hasLength(2));
    expect(notifier.eventsFor('count #2'), hasLength(2));
    expect(
      {
        for (final s in notifier.providerStats)
          s.providerName: s.totalUpdateCount,
      },
      {'count': 0, 'count #2': 1},
    );
    expect(notifier.instancesOf('count'), ['count', 'count #2']);
  });

  test('a re-created instance keeps its label', () {
    send('added', 'count', 'p0');
    send('added', 'count', 'p1');
    send('disposed', 'count', 'p1');
    send('added', 'count', 'p1');

    expect(notifier.state.providers.keys, ['count', 'count #2']);
  });

  test('triggeredBy points at the instance that changed', () {
    send('added', 'count', 'p0');
    send('added', 'count', 'p1');
    send('added', 'double', 'p2');
    send('updated', 'double', 'p2', {
      'triggeredBy': [
        {'provider': 'count', 'seq': 2, 'instanceId': 'p1'},
      ],
    });

    expect(notifier.eventsFor('double').first.triggeredBy.single.provider,
        'count #2');
  });

  test('a hot restart numbers instances from the start again', () {
    send('added', 'count', 'p0');
    send('added', 'count', 'p1');
    notifier.resetForNewIsolate();
    send('added', 'count', 'p0');

    expect(notifier.state.providers.keys, ['count']);
  });

  test('an exported session keeps which instance is which', () {
    send('added', 'count', 'p0');
    send('added', 'count', 'p1');

    final decoded = decodeSession(notifier.exportSession());
    final second = decoded.providers['count #2']!;
    expect(second.instanceId, 'p1');
    expect(second.appName, 'count');
  });

  test('the AI brief names what MCP tools understand', () {
    send('added', 'count', 'p0');
    send('added', 'count', 'p1');

    final brief = buildProviderBrief(notifier.state.providers['count #2']!,
        usedBy: const [], events: const []);
    expect(brief, contains('instanceId `p1`'));
    expect(brief, contains('name `count`'));
  });
}
