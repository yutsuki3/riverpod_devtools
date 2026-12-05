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

  // The serializer sends only the first 100 elements of a bigger collection
  // and puts the real size in `totalItems`.
  Map<String, dynamic> truncated(String key, int total) => {
        'type': 'Collection',
        key: List<Object?>.filled(100, const {'type': 'int', 'value': 0}),
        'truncated': true,
        'totalItems': total,
        'lossy': true,
      };

  for (final (key, expected) in [
    ('items', '[10,000 items]'),
    ('entries', '{10,000 entries}'),
  ]) {
    test('a truncated collection ($key) is summarized with its true size', () {
      final value = truncated(key, 10000);
      final event = ProviderEvent(
        type: EventType.updated,
        providerId: 'p',
        providerName: 'largeProvider',
        previousValue: value,
        value: value,
        timestamp: DateTime(2026),
      );
      final info = ProviderInfo(
        id: 'p',
        name: 'largeProvider',
        value: value,
        status: ProviderStatus.active,
      );
      expect(event.getPreviousValueString(), expected);
      expect(event.getValueString(), expected);
      expect(info.getValueString(), expected);
    });
  }
}
