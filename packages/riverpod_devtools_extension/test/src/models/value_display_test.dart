import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_devtools_extension/src/models/event_type.dart';
import 'package:riverpod_devtools_extension/src/models/provider_event.dart';
import 'package:riverpod_devtools_extension/src/models/provider_info.dart';

void main() {
  const settled = {
    'type': 'AsyncData<int>',
    'asyncState': 'data',
    'value': 1,
  };
  const refreshing = {...settled, 'isLoading': true};

  test('a refresh is marked in the event log summary (#171)', () {
    final event = ProviderEvent(
      type: EventType.updated,
      providerId: 'p',
      providerName: 'feedProvider',
      previousValue: settled,
      value: refreshing,
      timestamp: DateTime(2026),
    );
    expect(event.getPreviousValueString(), '1');
    expect(event.getValueString(), '1 (refreshing)');
  });

  test('a refresh is marked in the current value (#171)', () {
    final info = ProviderInfo(
      id: 'p',
      name: 'feedProvider',
      value: refreshing,
      status: ProviderStatus.active,
    );
    expect(info.getValueString(), '1 (refreshing)');
  });
}
