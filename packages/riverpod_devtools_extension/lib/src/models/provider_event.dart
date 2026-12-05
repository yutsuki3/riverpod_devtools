import 'event_type.dart';
import '../utils/value_summary.dart';

/// Reference to the event that likely triggered a dependent update,
/// inferred by the observer from static dependencies + temporal proximity.
class TriggerRef {
  final String provider;

  /// Observer-side sequence number of the triggering event, used to locate
  /// it in the event log. Null if the payload predates seq support.
  final int? seq;

  const TriggerRef({required this.provider, this.seq});
}

class ProviderEvent {
  final EventType type;
  final String providerId;
  final String providerName;
  final Map<String, dynamic>? previousValue;
  final Map<String, dynamic>? value;
  final DateTime timestamp;

  /// Observer-side monotonic sequence number (unambiguous ordering even
  /// within the same millisecond). Null for payloads from older observers.
  final int? seq;

  /// The dependency update(s) that likely caused this update (inferred).
  /// Empty for non-update events and updates with no recent dependency
  /// changes.
  final List<TriggerRef> triggeredBy;

  /// Error details for [EventType.failed] events: `type` (runtime type),
  /// `message`, and `stackTrace` strings. Null for other event types.
  final Map<String, dynamic>? error;

  /// True for an [EventType.disposed] caused by a recompute (a dependency
  /// change, invalidate or refresh): the state was reset, but the provider
  /// itself stays alive.
  final bool isStateReset;

  /// Unique ID for this event (used for expansion state tracking and
  /// list item keys)
  late final String id;

  /// Monotonic counter so that two events for the same provider within the
  /// same timestamp still get distinct IDs (duplicate ValueKeys would crash
  /// the event list).
  static int _sequence = 0;

  ProviderEvent({
    required this.type,
    required this.providerId,
    required this.providerName,
    this.previousValue,
    this.value,
    required this.timestamp,
    this.seq,
    this.triggeredBy = const [],
    this.error,
    this.isStateReset = false,
  }) {
    id = '${timestamp.microsecondsSinceEpoch}_${providerId}_${_sequence++}';
  }

  String? _valueStringCache;
  String? _previousValueStringCache;

  /// Get string representation for display
  String getValueString() {
    if (value == null) return 'null';
    return _valueStringCache ??= summarizeValue(value!);
  }

  String getPreviousValueString() {
    if (previousValue == null) return 'null';
    return _previousValueStringCache ??= summarizeValue(previousValue!);
  }
}
