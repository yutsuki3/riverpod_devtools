import 'dart:async';
import 'package:devtools_extensions/devtools_extensions.dart';
import 'package:flutter/foundation.dart';
import 'package:vm_service/vm_service.dart';
import '../models/event_type.dart';
import '../models/provider_event.dart';
import '../models/provider_info.dart';
import '../utils/provider_stats.dart';
import '../utils/session_io.dart';

class _Unset {
  const _Unset();
}

/// Which top-level view the extension shows.
enum InspectorViewMode { inspector, graph }

class InspectorState {
  final Map<String, ProviderInfo> providers;
  final List<ProviderEvent> events;
  final Set<String> selectedProviderNames;
  final String? activeTabProviderName;
  final String providerSearchQuery;
  final Set<String> expandedEventIds;
  final String? flashingProviderName;
  final double leftSplitRatio;
  final double rightSplitRatio;
  final InspectorViewMode viewMode;

  /// Event IDs picked for the two-event value diff (at most two, and always
  /// for the same provider). Empty when the diff picker is idle.
  final List<String> comparedEventIds;

  /// Older events the app did not send when DevTools connected, because the
  /// log was too large to transfer at once. Shown in the event log.
  final int omittedEventCount;

  InspectorState({
    this.providers = const {},
    this.events = const [],
    this.selectedProviderNames = const {},
    this.activeTabProviderName,
    this.providerSearchQuery = '',
    this.expandedEventIds = const {},
    this.flashingProviderName,
    this.leftSplitRatio = 0.2,
    this.rightSplitRatio = 0.375,
    this.viewMode = InspectorViewMode.inspector,
    this.comparedEventIds = const [],
    this.omittedEventCount = 0,
  });

  InspectorState copyWith({
    Map<String, ProviderInfo>? providers,
    List<ProviderEvent>? events,
    Set<String>? selectedProviderNames,
    Object? activeTabProviderName = const _Unset(),
    String? providerSearchQuery,
    Set<String>? expandedEventIds,
    Object? flashingProviderName = const _Unset(),
    double? leftSplitRatio,
    double? rightSplitRatio,
    InspectorViewMode? viewMode,
    List<String>? comparedEventIds,
    int? omittedEventCount,
  }) {
    return InspectorState(
      providers: providers ?? this.providers,
      events: events ?? this.events,
      selectedProviderNames:
          selectedProviderNames ?? this.selectedProviderNames,
      activeTabProviderName: activeTabProviderName is _Unset
          ? this.activeTabProviderName
          : activeTabProviderName as String?,
      providerSearchQuery: providerSearchQuery ?? this.providerSearchQuery,
      expandedEventIds: expandedEventIds ?? this.expandedEventIds,
      flashingProviderName: flashingProviderName is _Unset
          ? this.flashingProviderName
          : flashingProviderName as String?,
      leftSplitRatio: leftSplitRatio ?? this.leftSplitRatio,
      rightSplitRatio: rightSplitRatio ?? this.rightSplitRatio,
      viewMode: viewMode ?? this.viewMode,
      comparedEventIds: comparedEventIds ?? this.comparedEventIds,
      omittedEventCount: omittedEventCount ?? this.omittedEventCount,
    );
  }
}

class InspectorNotifier extends ChangeNotifier {
  InspectorState _state = InspectorState();

  InspectorState get state => _state;

  // Memoized derived lists. Panels read [filteredProviders]/[filteredEvents]
  // on every rebuild (which happens on every provider event), so recomputing
  // the filter + merge/sort each time is wasted work. All state mutations go
  // through [_setState], which invalidates exactly the caches whose inputs
  // changed — e.g. flash-animation ticks touch neither cache.
  List<ProviderInfo>? _filteredProvidersCache;
  List<ProviderEvent>? _filteredEventsCache;
  Map<String, List<String>>? _usedByIndex;
  Map<String, int>? _eventDepthsCache;

  /// Cached alongside the timestamp it was computed at, since
  /// [ProviderStats.recentUpdateCount] and the sparkline depend on "now" and
  /// not just the event list, so besides recomputing whenever the event list
  /// changes, [_statsAgeTimer] recomputes them every [_statsAgeTick] while
  /// any provider still has updates inside [kSparklineWindow]. Without it a
  /// provider that goes quiet would keep its last rate and its ⚡ badge until
  /// the next event.
  List<ProviderStats>? _providerStatsCache;

  /// Pending re-age of [_providerStatsCache]; null once every provider is
  /// quiet, so an idle app costs nothing.
  Timer? _statsAgeTimer;

  static const Duration _statsAgeTick = Duration(seconds: 1);

  /// When [_providerStatsCache] was last actually invalidated, used to
  /// throttle recomputation — see the event-burst handling in [_setState].
  DateTime? _lastStatsInvalidatedAt;
  Timer? _statsThrottleTimer;

  /// Minimum spacing between [_providerStatsCache] invalidations. Without
  /// this, a burst of events (a high-frequency provider ticking many times
  /// a second) recomputes stats — a full scan + per-provider sort of up to
  /// 1000 events — on every single one of them.
  static const Duration _statsThrottle = Duration(milliseconds: 250);

  void _setState(InspectorState newState) {
    final old = _state;
    _state = newState;
    if (!identical(old.providers, newState.providers)) {
      _filteredProvidersCache = null;
      _usedByIndex = null;
    } else if (old.providerSearchQuery != newState.providerSearchQuery) {
      _filteredProvidersCache = null;
    }
    if (!identical(old.events, newState.events) ||
        !identical(old.selectedProviderNames, newState.selectedProviderNames)) {
      _filteredEventsCache = null;
    }
    if (!identical(old.events, newState.events)) {
      _eventDepthsCache = null;
      _throttleStatsInvalidation();
    }
  }

  /// Invalidates [_providerStatsCache] immediately if it's been at least
  /// [_statsThrottle] since the last invalidation; otherwise defers the
  /// invalidation to a trailing timer so a burst collapses into at most one
  /// recompute per throttle window, plus one final recompute once the burst
  /// settles (so the last few events of a burst are never permanently
  /// stale).
  void _throttleStatsInvalidation() {
    final now = DateTime.now();
    final last = _lastStatsInvalidatedAt;
    if (last == null || now.difference(last) >= _statsThrottle) {
      _providerStatsCache = null;
      _lastStatsInvalidatedAt = now;
      _statsThrottleTimer?.cancel();
      _statsThrottleTimer = null;
      return;
    }
    _statsThrottleTimer?.cancel();
    _statsThrottleTimer = Timer(_statsThrottle - now.difference(last), () {
      _providerStatsCache = null;
      _lastStatsInvalidatedAt = DateTime.now();
      _statsThrottleTimer = null;
      notifyListeners();
    });
  }

  static const int _maxEventCount = 1000;
  static const int _maxDisposedProviders = 100;
  static const int _dedupWindowMs = 100;
  static const int _dedupPruneThreshold = 64;

  final Map<String, DateTime> _disposedProviderTimestamps = {};

  /// Everything here is keyed by a provider's label, which is its name unless
  /// another instance already has it (see [_labelFor]).
  final Map<String, String> _labelByInstanceId = {};
  final Map<String, int> _instanceCountByName = {};

  /// `name` for the first instance seen of a name, then `name #2`, … An
  /// instance keeps its label when it is disposed and re-created.
  String _labelFor(String name, String? instanceId) {
    if (instanceId == null) return name;
    return _labelByInstanceId[instanceId] ??= () {
      final n = _instanceCountByName.update(name, (n) => n + 1,
          ifAbsent: () => 1);
      return n == 1 ? name : '$name #$n';
    }();
  }

  void _forgetLabels() {
    _labelByInstanceId.clear();
    _instanceCountByName.clear();
  }
  final Map<String, List<ProviderEvent>> _eventsByProvider = {};

  /// Recently seen event keys mapped to their dedup-window expiry, in
  /// milliseconds since epoch. Expired entries are pruned in bulk once the
  /// map grows past [_dedupPruneThreshold] — cheaper than the previous
  /// approach of scheduling a 100ms Timer per event.
  final Map<String, int> _processedEventKeys = {};
  StreamSubscription? _extensionSubscription;
  Timer? _flashTimer;

  /// Resync state (#147). The extension stream only carries what happens
  /// after we subscribe, so on connect — and when a hot restart replaces
  /// the main isolate — the app's snapshot is loaded first.
  static const _snapshotExtension = 'ext.riverpod_devtools.snapshot';
  VmService? _service;
  String? _isolateId;

  /// Events already applied from the snapshot, so a live copy is skipped.
  /// Matched exactly rather than by "seq is not newer": each observer numbers
  /// its events from 1, so another observer's events have lower numbers.
  final Set<String> _snapshotEventKeys = {};

  /// When the app left older events out of the snapshot: the time of the
  /// oldest one it kept. A queued live event from before it is already
  /// reflected in the snapshot's current values.
  int? _snapshotCutoffMs;

  /// Live events that arrive while the snapshot is loading.
  bool _loadingSnapshot = false;
  final List<(String, Map<String, dynamic>)> _queuedEvents = [];

  InspectorNotifier();

  void initialize() {
    _subscribeToEvents();
  }

  @override
  void dispose() {
    if (_watchingService) {
      serviceManager.isolateManager.mainIsolate
          .removeListener(_onMainIsolateChanged);
      serviceManager.connectedState.removeListener(_onConnectionChanged);
    }
    _extensionSubscription?.cancel();
    _flashTimer?.cancel();
    _statsThrottleTimer?.cancel();
    _statsAgeTimer?.cancel();
    super.dispose();
  }

  void updateSearchQuery(String query) {
    _setState(_state.copyWith(providerSearchQuery: query));
    notifyListeners();
  }

  void setViewMode(InspectorViewMode mode) {
    _setState(_state.copyWith(viewMode: mode));
    notifyListeners();
  }

  // Selection is a single shared concept ([selectedProviderNames] +
  // [activeTabProviderName]) used by every view, so it persists across tab
  // switches. The graph derives its focus (which sub-graph to highlight)
  // from the selection — see `reachableFromSelection` — instead of keeping a
  // separate focus field that could drift out of sync. All views therefore
  // reuse [selectProvider] / [removeSelectedProvider] / [selectOnly] /
  // [clearSelection] below; there are no graph-specific selection methods.

  void clearEvents() {
    _eventsByProvider.clear();
    _processedEventKeys.clear();
    _setState(_state.copyWith(
      omittedEventCount: 0,
      events: const [],
      expandedEventIds: const {},
      comparedEventIds: const [],
    ));
    notifyListeners();
  }

  void toggleEventExpansion(String eventId) {
    final newExpanded = Set<String>.from(_state.expandedEventIds);
    if (newExpanded.contains(eventId)) {
      newExpanded.remove(eventId);
    } else {
      newExpanded.add(eventId);
    }
    _setState(_state.copyWith(expandedEventIds: newExpanded));
    notifyListeners();
  }

  /// Toggles [eventId] in the two-event diff selection. Picking an event
  /// from a different provider than the current pick starts a fresh pair
  /// (only same-provider events are comparable); a third pick drops the
  /// oldest so at most two are ever selected.
  void toggleEventComparison(String eventId) {
    final current = List<String>.from(_state.comparedEventIds);
    if (current.remove(eventId)) {
      _setState(_state.copyWith(comparedEventIds: current));
      notifyListeners();
      return;
    }
    final event = _eventById(eventId);
    if (event == null) return;
    if (current.isNotEmpty) {
      final first = _eventById(current.first);
      if (first == null || first.providerName != event.providerName) {
        current.clear();
      }
    }
    current.add(eventId);
    if (current.length > 2) current.removeAt(0);
    _setState(_state.copyWith(comparedEventIds: current));
    notifyListeners();
  }

  void clearEventComparison() {
    if (_state.comparedEventIds.isEmpty) return;
    _setState(_state.copyWith(comparedEventIds: const []));
    notifyListeners();
  }

  ProviderEvent? _eventById(String id) {
    for (final event in _state.events) {
      if (event.id == id) return event;
    }
    return null;
  }

  /// The two events chosen for the value diff, oldest first (A → B), or null
  /// when fewer than two are selected (or one has since been evicted).
  (ProviderEvent, ProviderEvent)? get comparedEventPair {
    if (_state.comparedEventIds.length != 2) return null;
    final a = _eventById(_state.comparedEventIds[0]);
    final b = _eventById(_state.comparedEventIds[1]);
    if (a == null || b == null) return null;
    return a.timestamp.isAfter(b.timestamp) ? (b, a) : (a, b);
  }

  void selectProvider(String providerName) {
    final newSelected = Set<String>.from(_state.selectedProviderNames);
    newSelected.add(providerName);
    _setState(_state.copyWith(
      selectedProviderNames: newSelected,
      activeTabProviderName: providerName,
    ));
    notifyListeners();
  }

  void removeSelectedProvider(String providerName) {
    final newSelected = Set<String>.from(_state.selectedProviderNames);
    newSelected.remove(providerName);

    String? newActiveTab = _state.activeTabProviderName;
    if (newActiveTab == providerName) {
      newActiveTab = newSelected.isNotEmpty ? newSelected.first : null;
    }

    _setState(_state.copyWith(
      selectedProviderNames: newSelected,
      activeTabProviderName: newActiveTab,
    ));
    notifyListeners();
  }

  /// Clears the whole selection in one step (one state change, one
  /// notification) — used by "tap empty area" and the header's Clear
  /// button. Removing providers one by one would rebuild the UI once per
  /// selected provider.
  void clearSelection() {
    if (_state.selectedProviderNames.isEmpty &&
        _state.activeTabProviderName == null) {
      return;
    }
    _setState(_state.copyWith(
      selectedProviderNames: const {},
      activeTabProviderName: null,
    ));
    notifyListeners();
  }

  /// Replaces the selection with just [providerName] in one step, or clears
  /// it when the provider was already the only selection (plain-click
  /// toggle semantics).
  void selectOnly(String providerName) {
    final current = _state.selectedProviderNames;
    if (current.length == 1 && current.contains(providerName)) {
      clearSelection();
      return;
    }
    _setState(_state.copyWith(
      selectedProviderNames: {providerName},
      activeTabProviderName: providerName,
    ));
    notifyListeners();
  }

  void setActiveTab(String providerName) {
    _setState(_state.copyWith(activeTabProviderName: providerName));
    notifyListeners();
  }

  void updateLeftSplitRatio(double ratio) {
    _setState(_state.copyWith(leftSplitRatio: ratio));
    notifyListeners();
  }

  void updateRightSplitRatio(double ratio) {
    _setState(_state.copyWith(rightSplitRatio: ratio));
    notifyListeners();
  }

  void flashProvider(String providerName, {int flashCount = 2}) {
    _flashTimer?.cancel();
    _setState(_state.copyWith(flashingProviderName: providerName));
    notifyListeners();

    if (flashCount == 1) {
      _flashTimer = Timer(const Duration(milliseconds: 300), () {
        _setState(_state.copyWith(flashingProviderName: null));
        notifyListeners();
      });
    } else {
      _flashTimer = Timer(const Duration(milliseconds: 200), () {
        _setState(_state.copyWith(flashingProviderName: null));
        notifyListeners();

        _flashTimer = Timer(const Duration(milliseconds: 100), () {
          _setState(_state.copyWith(flashingProviderName: providerName));
          notifyListeners();

          _flashTimer = Timer(const Duration(milliseconds: 200), () {
            _setState(_state.copyWith(flashingProviderName: null));
            notifyListeners();
          });
        });
      });
    }
  }

  List<ProviderInfo> get filteredProviders =>
      _filteredProvidersCache ??= _computeFilteredProviders();

  List<ProviderInfo> _computeFilteredProviders() {
    final providers = _state.providers.values.toList();
    if (_state.providerSearchQuery.isEmpty) return providers;

    final query = _state.providerSearchQuery.toLowerCase();
    return providers
        .where((provider) => provider.name.toLowerCase().contains(query))
        .toList();
  }

  List<ProviderEvent> get filteredEvents =>
      _filteredEventsCache ??= _computeFilteredEvents();

  List<ProviderEvent> _computeFilteredEvents() {
    final selected = _state.selectedProviderNames;
    if (selected.isEmpty) return _state.events;
    // Filtered from the log rather than re-sorted by timestamp: events in
    // the same millisecond keep the order they arrived in (a sort is not
    // stable and could show a provider's data before its loading).
    return [
      for (final event in _state.events)
        if (selected.contains(event.providerName)) event,
    ];
  }

  /// Providers that depend on [providerName], from a reverse-dependency
  /// index that is rebuilt only when the provider map changes (the naive
  /// scan was O(providers × dependencies) on every detail-panel rebuild).
  List<String> getUsedBy(String providerName) =>
      (_usedByIndex ??= _computeUsedByIndex())[definitionOf(providerName)] ??
      const [];

  /// The definition behind a provider (see [ProviderInfo.definition]).
  /// Static dependencies, and so the graph, are per definition.
  String definitionOf(String providerName) =>
      _state.providers[providerName]?.definition ?? providerName;

  /// The providers seen for [definition]: a family's instances, or providers
  /// sharing a name.
  List<String> instancesOf(String definition) => [
        for (final entry in _state.providers.entries)
          if (entry.value.definition == definition) entry.key,
      ];

  /// Selects every instance of [definition], with the same click semantics
  /// as a single provider: a plain click replaces the selection (or clears it
  /// if exactly those are selected), [additive] adds or removes them.
  void selectDefinition(String definition, {bool additive = false}) {
    final instances = instancesOf(definition);
    final names = (instances.isEmpty ? [definition] : instances).toSet();
    final current = _state.selectedProviderNames;
    final Set<String> next;
    if (additive) {
      next = names.every(current.contains)
          ? current.difference(names)
          : {...current, ...names};
    } else if (current.length == names.length && current.containsAll(names)) {
      next = {};
    } else {
      next = names;
    }
    final active = next.contains(_state.activeTabProviderName)
        ? _state.activeTabProviderName
        : (next.isEmpty ? null : next.first);
    _setState(_state.copyWith(
      selectedProviderNames: next,
      activeTabProviderName: active,
    ));
    notifyListeners();
  }

  Map<String, List<String>> _computeUsedByIndex() {
    final index = <String, List<String>>{};
    for (final entry in _state.providers.entries) {
      final dependent = entry.value.definition;
      for (final dependency in entry.value.dependencies) {
        final dependents = index[dependency] ??= [];
        // The same dependency can be listed twice, and instances of one
        // definition all report the same ones.
        if (!dependents.contains(dependent)) dependents.add(dependent);
      }
    }
    return index;
  }

  /// Replaces the event list directly, bypassing the vm_service
  /// subscription. Only for tests (the subscription needs a live service
  /// connection, which unit tests don't have).
  @visibleForTesting
  void debugSetEvents(List<ProviderEvent> events) {
    _setState(_state.copyWith(events: events));
    notifyListeners();
  }

  /// Seeds the whole inspector state — providers, events (newest first),
  /// and the per-provider event index — bypassing the vm_service
  /// subscription. Only for tests and the screenshot harness
  /// (`main_mock.dart`).
  @visibleForTesting
  void debugSeed({
    required Map<String, ProviderInfo> providers,
    required List<ProviderEvent> events,
    int omittedEventCount = 0,
  }) {
    _eventsByProvider.clear();
    for (final event in events) {
      _eventsByProvider.putIfAbsent(event.providerName, () => []).add(event);
    }
    _setState(_state.copyWith(
      providers: providers,
      events: events,
      omittedEventCount: omittedEventCount,
    ));
    notifyListeners();
  }

  /// Serializes the current session (all providers + the full event log)
  /// to a JSON-encodable map for export. See [session_io.encodeSession].
  Map<String, dynamic> exportSession() =>
      encodeSession(providers: _state.providers, events: _state.events);

  /// Replaces the live session with an imported one, rebuilding the
  /// per-provider event index so filtering/selection keep working. The
  /// previous selection is cleared since its providers may be gone.
  void loadSession(DecodedSession session) {
    _eventsByProvider.clear();
    _processedEventKeys.clear();
    _disposedProviderTimestamps.clear();
    _forgetLabels();
    for (final event in session.events) {
      _eventsByProvider.putIfAbsent(event.providerName, () => []).add(event);
    }
    _setState(_state.copyWith(
      omittedEventCount: 0,
      providers: session.providers,
      events: session.events,
      selectedProviderNames: const {},
      activeTabProviderName: null,
      expandedEventIds: const {},
      comparedEventIds: const [],
    ));
    notifyListeners();
  }

  /// Cascade depth per event ID: 0 for root updates, 1+ for updates that
  /// were (transitively) triggered by another update in the log. Used by
  /// the event log to indent cascades. Rebuilt only when the event list
  /// changes.
  Map<String, int> get eventDepths =>
      _eventDepthsCache ??= _computeEventDepths();

  static const int _maxCascadeDepth = 4;

  Map<String, int> _computeEventDepths() {
    // Keyed by provider and seq: each observer numbers its own events, so a
    // seq alone can belong to another container's provider.
    final depthBySeq = <(String, int), int>{};
    final depthById = <String, int>{};
    // Oldest first, so an event's triggers are processed before it.
    for (var i = _state.events.length - 1; i >= 0; i--) {
      final event = _state.events[i];
      var depth = 0;
      for (final trigger in event.triggeredBy) {
        final triggerDepth = trigger.seq != null
            ? depthBySeq[(trigger.provider, trigger.seq!)]
            : null;
        // A trigger that is no longer in the log (evicted) still means
        // this event was caused by something: treat it as depth 1.
        final candidate = (triggerDepth ?? 0) + 1;
        if (candidate > depth) depth = candidate;
      }
      if (depth > _maxCascadeDepth) depth = _maxCascadeDepth;
      if (event.seq != null) depthBySeq[(event.providerName, event.seq!)] = depth;
      if (depth > 0) depthById[event.id] = depth;
    }
    return depthById;
  }

  /// Per-provider activity/health stats (update frequency, async load
  /// duration, dispose/re-create churn) for the Activity section and the
  /// provider-list badges. Recomputed when the event list changes and, while
  /// any provider was active in the last [kSparklineWindow], every second —
  /// see [_providerStatsCache].
  List<ProviderStats> get providerStats {
    final cached = _providerStatsCache;
    if (cached != null) return cached;
    final stats = computeProviderStats(_state.events);
    _providerStatsCache = stats;
    if (_statsAgeTimer == null &&
        stats.any((s) => s.updateBuckets.any((count) => count > 0))) {
      _statsAgeTimer = Timer(_statsAgeTick, () {
        _statsAgeTimer = null;
        _providerStatsCache = null;
        _lastStatsInvalidatedAt = DateTime.now();
        notifyListeners();
      });
    }
    return stats;
  }

  /// Events for [providerName], newest first (empty when none).
  List<ProviderEvent> eventsFor(String providerName) =>
      _eventsByProvider[providerName] ?? const [];

  /// The most recent event for [providerName], if any (O(1) lookup).
  ProviderEvent? latestEventFor(String providerName) {
    final events = _eventsByProvider[providerName];
    return events == null || events.isEmpty ? null : events.first;
  }

  Map<String, dynamic> _normalizeValue(dynamic rawValue) {
    if (rawValue == null) {
      return {'type': 'null', 'value': null};
    }
    if (rawValue is Map<String, dynamic>) {
      // Already the right type (the common case for decoded event JSON):
      // it is treated as read-only downstream, so skip the copy.
      return rawValue;
    }
    if (rawValue is Map) {
      return Map<String, dynamic>.from(rawValue);
    }
    return {
      'type': rawValue.runtimeType.toString(),
      'string': rawValue.toString(),
    };
  }

  bool _watchingService = false;

  Future<void> _subscribeToEvents() async {
    final service = await serviceManager.onServiceAvailable;
    _isolateId = serviceManager.isolateManager.mainIsolate.value?.id;
    serviceManager.isolateManager.mainIsolate
        .addListener(_onMainIsolateChanged);
    serviceManager.connectedState.addListener(_onConnectionChanged);
    _watchingService = true;
    await _listenTo(service);
  }

  Future<void> _listenTo(VmService service) async {
    await _extensionSubscription?.cancel();
    _service = service;
    try {
      await service.streamListen('Extension');
    } catch (_) {
      // Already subscribed on this connection.
    }
    _extensionSubscription = service.onExtensionEvent.listen((Event event) {
      final kind = event.extensionKind;
      if (kind == null || !kind.startsWith('riverpod:')) return;
      // Events of an isolate other than the current main one are either
      // stragglers from before a hot restart or arrive before we noticed the
      // switch; the snapshot loaded on the switch covers the latter.
      final isolateId = event.isolate?.id;
      if (_isolateId != null && isolateId != null && isolateId != _isolateId) {
        return;
      }
      receiveLiveEvent(kind, event.extensionData?.data ?? {});
    });
    await _loadSnapshot();
  }

  /// A hot restart runs the app in a new main isolate: start over from its
  /// snapshot. Its observer may not be registered yet, so retry for a while.
  void _onMainIsolateChanged() {
    final id = serviceManager.isolateManager.mainIsolate.value?.id;
    if (id == null || id == _isolateId) return;
    final hadIsolate = _isolateId != null;
    _isolateId = id;
    if (hadIsolate) resetForNewIsolate();
    unawaited(_loadSnapshot(attempts: 10));
  }

  /// After a reconnect the old subscription is dead: subscribe again.
  void _onConnectionChanged() {
    final service = serviceManager.service;
    if (!serviceManager.connectedState.value.connected ||
        service == null ||
        identical(service, _service)) {
      return;
    }
    resetForNewIsolate();
    _isolateId = serviceManager.isolateManager.mainIsolate.value?.id;
    unawaited(_listenTo(service));
  }

  Future<void> _loadSnapshot({int attempts = 1}) async {
    final service = _service;
    final isolateId = _isolateId;
    if (service == null || isolateId == null) return;
    _loadingSnapshot = true;
    try {
      for (var i = 0; i < attempts; i++) {
        try {
          final response = await service.callServiceExtension(
            _snapshotExtension,
            isolateId: isolateId,
          );
          if (isolateId != _isolateId) return;
          final json = response.json;
          if (json != null) applySnapshot(json);
          return;
        } catch (_) {
          // Not registered (yet): an older observer, a non-debug build, or
          // a freshly restarted isolate that has not created it so far.
          if (isolateId != _isolateId) return;
          if (i + 1 < attempts) {
            await Future<void>.delayed(const Duration(milliseconds: 500));
          }
        }
      }
    } finally {
      if (isolateId == _isolateId) _drainQueuedEvents();
    }
  }

  void _drainQueuedEvents() {
    _loadingSnapshot = false;
    final queued = List.of(_queuedEvents);
    _queuedEvents.clear();
    final cutoff = _snapshotCutoffMs;
    _snapshotCutoffMs = null;
    for (final (kind, data) in queued) {
      final timestamp = data['timestamp'];
      if (cutoff != null && timestamp is int && timestamp < cutoff) continue;
      _applyIfNew(kind, data);
    }
  }

  /// The state [_loadSnapshot] is in while waiting for the app.
  @visibleForTesting
  void beginSnapshotForTesting() => _loadingSnapshot = true;

  @visibleForTesting
  void endSnapshotForTesting() => _drainQueuedEvents();

  /// A live `riverpod:*` event: queued while the snapshot loads, otherwise
  /// applied unless the snapshot already included it.
  @visibleForTesting
  void receiveLiveEvent(String kind, Map<String, dynamic> data) {
    if (_loadingSnapshot) {
      _queuedEvents.add((kind, data));
      return;
    }
    _applyIfNew(kind, data);
  }

  void _applyIfNew(String kind, Map<String, dynamic> data) {
    final key = _eventIdentity(kind, data);
    if (key != null && _snapshotEventKeys.contains(key)) return;
    handleExtensionEvent(kind, data);
  }

  /// Identifies one event across the snapshot and the live stream.
  String? _eventIdentity(String kind, Map<String, dynamic> data) {
    final seq = data['seq'];
    if (seq is! int) return null;
    return '$kind:${data['providerId']}:$seq';
  }

  /// Loads the app's snapshot (`ext.riverpod_devtools.snapshot`): replays
  /// the events it sent in the order given, then sets each live provider to
  /// the app's current state — without inventing log entries. The log alone
  /// can be incomplete (evicted or left out), so it must not have the last
  /// word.
  @visibleForTesting
  void applySnapshot(Map<String, dynamic> snapshot) {
    // Already oldest first: the app merges its observers' logs, whose `seq`
    // numbers are independent and cannot be compared here.
    final events = [
      for (final e in snapshot['events'] as List? ?? const [])
        if (e is Map) Map<String, dynamic>.from(e),
    ];
    for (final event in events) {
      final type = event['type'];
      if (type is! String) continue;
      final kind = 'riverpod:$type';
      _applyIfNew(kind, event);
      final key = _eventIdentity(kind, event);
      if (key != null) _snapshotEventKeys.add(key);
    }

    for (final raw in snapshot['providers'] as List? ?? const []) {
      if (raw is! Map) continue;
      final entry = Map<String, dynamic>.from(raw);
      if (entry['provider'] is! String) continue;
      handleExtensionEvent('riverpod:provider_added', entry, record: false);
      if (entry['status'] == 'failed' && entry['error'] is Map) {
        handleExtensionEvent('riverpod:provider_failed', entry, record: false);
      }
    }

    final omitted = snapshot['omittedEvents'];
    if (omitted is int && omitted > 0) {
      final oldestKept = events.isEmpty ? null : events.first['timestamp'];
      _snapshotCutoffMs = oldestKept is int ? oldestKept : null;
      _setState(_state.copyWith(omittedEventCount: omitted));
      notifyListeners();
    }
  }

  /// Clears everything that belongs to the previous isolate. View settings
  /// (tab, search, split sizes) are kept.
  @visibleForTesting
  void resetForNewIsolate() {
    _eventsByProvider.clear();
    _processedEventKeys.clear();
    _disposedProviderTimestamps.clear();
    _queuedEvents.clear();
    _forgetLabels();
    _snapshotEventKeys.clear();
    _snapshotCutoffMs = null;
    _setState(_state.copyWith(
      omittedEventCount: 0,
      providers: const {},
      events: const [],
      selectedProviderNames: const {},
      activeTabProviderName: null,
      expandedEventIds: const {},
      comparedEventIds: const [],
    ));
    notifyListeners();
  }

  /// Applies one `riverpod:*` extension event to the inspector state. Visible
  /// for tests, which have no live service connection to receive events from.
  @visibleForTesting
  void handleExtensionEvent(
    String kind,
    Map<String, dynamic> data, {
    bool record = true,
  }) {
    final appName = data['provider'] as String? ?? 'Unknown';
    final instanceId = data['instanceId'] as String?;
    final providerName = _labelFor(appName, instanceId);
    final baseName = providerName == appName ? null : appName;
    final providerId = data['providerId'] as String? ?? 'Unknown';
    final rawValue = data['newValue'] ?? data['value'];
    final rawPreviousValue = data['previousValue'];
    final timestamp = data['timestamp'] as int?;
    final seq = data['seq'] is int ? data['seq'] as int : null;
    final family = data['family'] as String?;
    final argument = data['argument'] as String?;

    var dependencyDetails = const <DependencyDetail>[];
    final rawDetails = data['dependencyDetails'];
    if (rawDetails is List) {
      dependencyDetails = [
        for (final detail in rawDetails)
          if (detail is Map && detail['providerName'] != null)
            DependencyDetail(
              providerName: detail['providerName'].toString(),
              type: detail['type']?.toString(),
              file: detail['file']?.toString(),
              line: detail['line'] is int ? detail['line'] as int : null,
            ),
      ];
    }

    var triggeredBy = const <TriggerRef>[];
    final rawTriggers = data['triggeredBy'];
    if (rawTriggers is List) {
      triggeredBy = [
        for (final trigger in rawTriggers)
          if (trigger is Map && trigger['provider'] != null)
            TriggerRef(
              provider: _labelByInstanceId[trigger['instanceId']] ??
                  trigger['provider'].toString(),
              seq: trigger['seq'] is int ? trigger['seq'] as int : null,
            ),
      ];
    }

    List<String> dependencies = [];
    DependencySource dependenciesSource = DependencySource.none;
    DateTime? dependenciesLoadedAt;
    DateTime? dependenciesGeneratedAt;
    String? dependenciesLoadError;
    List<String>? dependenciesAmbiguousIn;
    try {
      final rawDeps = data['dependencies'];
      if (rawDeps is List) {
        dependencies = rawDeps.map((e) => e.toString()).toList();
      }

      final rawSource = data['dependenciesSource'];
      if (rawSource is String) {
        if (rawSource == 'static') {
          dependenciesSource = DependencySource.static;
        } else if (rawSource == 'load_error') {
          dependenciesSource = DependencySource.loadError;
        } else if (rawSource == 'name_mismatch') {
          dependenciesSource = DependencySource.nameMismatch;
        } else if (rawSource == 'ambiguous') {
          dependenciesSource = DependencySource.ambiguous;
        } else if (rawSource == 'none') {
          dependenciesSource = DependencySource.none;
        }
      }

      final rawAmbiguousIn = data['dependenciesAmbiguousIn'];
      if (rawAmbiguousIn is List) {
        dependenciesAmbiguousIn = [
          for (final file in rawAmbiguousIn) file.toString(),
        ];
      }

      final rawLoadError = data['dependenciesLoadError'];
      if (rawLoadError is String && rawLoadError.isNotEmpty) {
        dependenciesLoadError = rawLoadError;
      }

      final rawLoadedAt = data['dependenciesLoadedAt'];
      if (rawLoadedAt is int) {
        dependenciesLoadedAt =
            DateTime.fromMillisecondsSinceEpoch(rawLoadedAt);
      }

      final rawGeneratedAt = data['dependenciesGeneratedAt'];
      if (rawGeneratedAt is int) {
        dependenciesGeneratedAt =
            DateTime.fromMillisecondsSinceEpoch(rawGeneratedAt);
      }
    } catch (e) {
      // Fallback or ignore if dependencies parsing fails
    }

    final value = _normalizeValue(rawValue);
    final previousValue = _normalizeValue(rawPreviousValue);

    // seq uniquely identifies an event, so when present it makes the
    // dedup exact (only true re-deliveries collide). The value-based key
    // remains as a fallback for payloads from older observers.
    final String eventKey;
    if (seq != null) {
      eventKey = '$kind:$providerId:$seq';
    } else {
      final valueString = value.containsKey('string')
          ? value['string']
          : (value.containsKey('value')
              ? value['value'].toString()
              : value.toString());
      eventKey = '$kind:$providerId:$valueString';
    }

    if (record) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final dedupExpiry = _processedEventKeys[eventKey];
      if (dedupExpiry != null && nowMs < dedupExpiry) return;
      if (_processedEventKeys.length >= _dedupPruneThreshold) {
        _processedEventKeys.removeWhere((_, expiry) => expiry <= nowMs);
      }
      _processedEventKeys[eventKey] = nowMs + _dedupWindowMs;
    }

    final eventTimestamp = timestamp != null
        ? DateTime.fromMillisecondsSinceEpoch(timestamp)
        : DateTime.now();

    final newProviders = Map<String, ProviderInfo>.from(_state.providers);
    ProviderEvent? newEvent;

    if (kind == 'riverpod:provider_added') {
      // The provider is alive again; drop it from the disposed list so
      // _cleanupDisposedProviders never evicts an active provider.
      _disposedProviderTimestamps.remove(providerName);
      newProviders[providerName] = ProviderInfo(
        id: providerId,
        name: providerName,
        value: value,
        status: ProviderStatus.active,
        dependencies: dependencies,
        dependenciesSource: dependenciesSource,
        dependenciesLoadedAt: dependenciesLoadedAt,
        dependenciesGeneratedAt: dependenciesGeneratedAt,
        dependenciesLoadError: dependenciesLoadError,
        dependenciesAmbiguousIn: dependenciesAmbiguousIn,
        dependencyDetails: dependencyDetails,
        family: family,
        argument: argument,
        instanceId: instanceId,
        baseName: baseName,
      );
      newEvent = ProviderEvent(
        type: EventType.added,
        providerId: providerId,
        providerName: providerName,
        value: value,
        timestamp: eventTimestamp,
        seq: seq,
      );
    } else if (kind == 'riverpod:provider_updated') {
      _disposedProviderTimestamps.remove(providerName);
      newProviders[providerName] = ProviderInfo(
        id: providerId,
        name: providerName,
        value: value,
        status: ProviderStatus.active,
        dependencies: dependencies,
        dependenciesSource: dependenciesSource,
        dependenciesLoadedAt: dependenciesLoadedAt,
        dependenciesGeneratedAt: dependenciesGeneratedAt,
        dependenciesLoadError: dependenciesLoadError,
        dependenciesAmbiguousIn: dependenciesAmbiguousIn,
        // Updates don't carry details; keep what the added event gave us.
        dependencyDetails:
            _state.providers[providerName]?.dependencyDetails ?? const [],
        family: family,
        argument: argument,
        instanceId: instanceId,
        baseName: baseName,
      );
      newEvent = ProviderEvent(
        type: EventType.updated,
        providerId: providerId,
        providerName: providerName,
        previousValue: previousValue,
        value: value,
        timestamp: eventTimestamp,
        seq: seq,
        triggeredBy: triggeredBy,
      );
    } else if (kind == 'riverpod:provider_failed') {
      Map<String, dynamic>? errorMap;
      final rawError = data['error'];
      if (rawError is Map) {
        errorMap = Map<String, dynamic>.from(rawError);
      }

      // The provider element still exists (it holds the error state), so
      // keep its current value/status and just record the failure.
      final existing = _state.providers[providerName];
      newProviders[providerName] = ProviderInfo(
        id: providerId,
        name: providerName,
        value: existing?.value ?? {'type': 'null', 'value': null},
        status: existing?.status ?? ProviderStatus.active,
        dependencies: existing?.dependencies ?? dependencies,
        dependenciesSource:
            existing?.dependenciesSource ?? dependenciesSource,
        dependenciesLoadedAt:
            existing?.dependenciesLoadedAt ?? dependenciesLoadedAt,
        dependenciesGeneratedAt:
            existing?.dependenciesGeneratedAt ?? dependenciesGeneratedAt,
        dependenciesLoadError:
            existing?.dependenciesLoadError ?? dependenciesLoadError,
        dependenciesAmbiguousIn:
            existing?.dependenciesAmbiguousIn ?? dependenciesAmbiguousIn,
        lastError: errorMap ?? {'message': 'Unknown error'},
        dependencyDetails: existing?.dependencyDetails ?? const [],
        family: family ?? existing?.family,
        argument: argument ?? existing?.argument,
        instanceId: instanceId,
        baseName: baseName,
      );
      newEvent = ProviderEvent(
        type: EventType.failed,
        providerId: providerId,
        providerName: providerName,
        timestamp: eventTimestamp,
        seq: seq,
        error: errorMap,
      );
    } else if (kind == 'riverpod:provider_disposed') {
      // A state reset (any recompute) keeps the provider alive, and an
      // equal rebuilt value sends no update: log it, but leave the status.
      final isStateReset = data['stateReset'] == true;
      if (!isStateReset) {
        final existing = _state.providers[providerName];
        newProviders[providerName] = ProviderInfo(
          id: providerId,
          name: providerName,
          value: existing?.value ?? {'type': 'null', 'value': null},
          status: ProviderStatus.disposed,
          dependencies: existing?.dependencies ?? [],
          dependenciesSource:
              existing?.dependenciesSource ?? DependencySource.none,
          dependenciesLoadedAt: existing?.dependenciesLoadedAt,
          dependenciesGeneratedAt: existing?.dependenciesGeneratedAt,
          dependenciesLoadError: existing?.dependenciesLoadError,
          dependenciesAmbiguousIn: existing?.dependenciesAmbiguousIn,
          dependencyDetails: existing?.dependencyDetails ?? const [],
          family: family ?? existing?.family,
          argument: argument ?? existing?.argument,
          instanceId: instanceId,
          baseName: baseName,
        );
      }
      newEvent = ProviderEvent(
        type: EventType.disposed,
        providerId: providerId,
        providerName: providerName,
        timestamp: eventTimestamp,
        seq: seq,
        isStateReset: isStateReset,
      );
      if (!isStateReset) {
        _disposedProviderTimestamps[providerName] = eventTimestamp;
      }
    }

    if (!record) {
      // Snapshot-only provider: update the list, log nothing.
      _setState(_state.copyWith(providers: newProviders));
      notifyListeners();
      return;
    }

    if (newEvent != null) {
      // Single-pass ring buffer: build the new (newest-first) list at its
      // final size directly instead of copying the old list (List.from)
      // and then shifting every element again via insert(0, …) — the
      // previous approach did two O(n) passes per event.
      final oldEvents = _state.events;
      final trimming = oldEvents.length >= _maxEventCount;
      final newLength =
          trimming ? _maxEventCount : oldEvents.length + 1;
      final newEvents =
          List<ProviderEvent>.filled(newLength, newEvent, growable: false);
      final keepFromOld = newLength - 1;
      for (var i = 0; i < keepFromOld; i++) {
        newEvents[i + 1] = oldEvents[i];
      }

      _eventsByProvider.putIfAbsent(newEvent.providerName, () => []);
      _eventsByProvider[newEvent.providerName]!.insert(0, newEvent);

      Set<String>? newExpanded;
      List<String>? newCompared;
      if (trimming && oldEvents.isNotEmpty) {
        final removed = oldEvents[oldEvents.length - 1];

        final providerEvents = _eventsByProvider[removed.providerName];
        if (providerEvents != null) {
          providerEvents.remove(removed);
          if (providerEvents.isEmpty) {
            _eventsByProvider.remove(removed.providerName);
          }
        }

        if (_state.expandedEventIds.contains(removed.id)) {
          // Passing null to copyWith below means "keep the current set".
          newExpanded = Set<String>.from(_state.expandedEventIds)
            ..remove(removed.id);
        }

        // Drop an evicted event from the diff selection so it can't dangle.
        if (_state.comparedEventIds.contains(removed.id)) {
          newCompared = List<String>.from(_state.comparedEventIds)
            ..remove(removed.id);
        }
      }

      _setState(_state.copyWith(
        providers: newProviders,
        events: newEvents,
        expandedEventIds: newExpanded,
        comparedEventIds: newCompared,
      ));
      _cleanupDisposedProviders();
      notifyListeners();
    }
  }

  void _cleanupDisposedProviders() {
    if (_disposedProviderTimestamps.length <= _maxDisposedProviders) return;

    final sortedDisposed = _disposedProviderTimestamps.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));

    final toRemoveCount = sortedDisposed.length - _maxDisposedProviders;
    final newProviders = Map<String, ProviderInfo>.from(_state.providers);
    final newEvents = List<ProviderEvent>.from(_state.events);
    final newExpanded = Set<String>.from(_state.expandedEventIds);
    final newSelected = Set<String>.from(_state.selectedProviderNames);
    String? newActiveTab = _state.activeTabProviderName;
    final removedIds = <String>{};

    for (var i = 0; i < toRemoveCount; i++) {
      final providerName = sortedDisposed[i].key;
      newProviders.remove(providerName);
      _disposedProviderTimestamps.remove(providerName);

      final events = _eventsByProvider.remove(providerName);
      if (events != null) {
        for (final event in events) {
          newEvents.remove(event);
          newExpanded.remove(event.id);
          removedIds.add(event.id);
        }
      }

      newSelected.remove(providerName);
      if (newActiveTab == providerName) {
        newActiveTab = newSelected.isNotEmpty ? newSelected.first : null;
      }
    }

    _setState(_state.copyWith(
      providers: newProviders,
      events: newEvents,
      expandedEventIds: newExpanded,
      selectedProviderNames: newSelected,
      activeTabProviderName: newActiveTab,
      // A removed event must not stay picked for the diff.
      comparedEventIds: [
        for (final id in _state.comparedEventIds)
          if (!removedIds.contains(id)) id,
      ],
    ));
  }
}
