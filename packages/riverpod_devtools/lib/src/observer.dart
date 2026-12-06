import 'dart:async' show scheduleMicrotask, unawaited;
import 'dart:collection' show HashMap;
import 'dart:convert' show jsonEncode;
import 'dart:developer' as developer;
import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;
import 'package:riverpod/riverpod.dart';
import 'http_server_support.dart';
import 'logs_response.dart';
import 'mcp/compact.dart' show similarProviderNames;
import 'static_dependencies.dart';
import 'trigger_tracker.dart';
import 'utils/serialization.dart';
import 'utils/stack_trace_utils.dart';

/// What a state command needs to act on one provider instance.
typedef _CommandTarget = ({
  WeakReference<Object> container,
  Object provider,
  String name,
});

/// A disposal awaiting classification. [key] matches it with a later
/// `didUnmountProvider`; [isAlive] is evaluated when it is posted.
typedef _PendingDisposal = ({
  Map<String, Object?> data,
  Object? key,
  bool Function() isAlive,
  // Riverpod 2.x: whether the container still holds the element. Asked only
  // once Riverpod has run its scheduled work, when a provider it was about
  // to remove is gone.
  bool Function()? isHeld,
});

/// Overrides nothing, to ask which callbacks the base class itself has.
final class _ObserverProbe extends ProviderObserver {}

/// What MCP tools (AI assistants) may do with this app. Only debug builds
/// ever expose anything; DevTools itself is unaffected by this setting.
enum McpAccess {
  /// Read state and run commands (invalidate / refresh / set). The default.
  readWrite,

  /// Read state only. `invalidate_provider`, `set_provider_value` and
  /// `clear_riverpod_logs` are refused, so an AI tool cannot change the
  /// running app or the event history DevTools replays.
  readOnly,

  /// Open no local port at all. Use this when you don't use the MCP server:
  /// nothing else on the machine (or, on Android, on the device) can then
  /// connect to the app through riverpod_devtools.
  disabled,
}

/// Replaces a provider's value before it is recorded. [provider] is the
/// provider's name (for a family instance, the family's name; give secret
/// providers a `name:`, since unnamed ones are known only by their type).
/// For an async provider, [value] is the data inside its `AsyncValue`.
/// Return [value] unchanged to keep it, or anything else to record that
/// instead, e.g. `'<redacted>'` or a copy without its secret fields.
/// Provider names and family arguments are recorded as they are.
typedef RiverpodValueRedactor = Object? Function(
  String provider,
  Object? value,
);

/// Recorded in place of a value when the [RiverpodValueRedactor] throws, so
/// a broken redactor never lets the original value through.
const redactionFailedPlaceholder = '<redaction failed>';

/// A [ProviderObserver] that sends Riverpod events to the Flutter DevTools extension.
///
/// This observer monitors the lifecycle of all providers (add, update, dispose)
/// and posts events to the developer log, which the Riverpod DevTools extension listens to.
/// In debug mode on native platforms, it also starts a local HTTP server
/// (the first free port in 8788–8797) so that MCP tools can read the event log.
///
/// **Important**: This observer requires static dependency analysis via the CLI tool.
/// Run `dart run riverpod_devtools:analyze` to generate dependency metadata.
///
/// Usage:
/// ```dart
/// void main() async {
///   WidgetsFlutterBinding.ensureInitialized();
///
///   // Load static dependencies
///   try {
///     final jsonString = await rootBundle.loadString('lib/riverpod_dependencies.json');
///     RiverpodDevToolsRegistry.instance.loadFromJson(jsonString);
///   } catch (e) {
///     // The asset is missing or unreadable. Log the reason instead of
///     // swallowing it silently — DevTools/MCP will otherwise just show an
///     // empty dependency graph with no hint as to why.
///     debugPrint('riverpod_devtools: could not load dependency data: $e');
///   }
///
///   runApp(
///     ProviderScope(
///       observers: [RiverpodDevToolsObserver()],
///       child: MyApp(),
///     ),
///   );
/// }
/// ```
final class RiverpodDevToolsObserver extends ProviderObserver {
  /// [mcpAccess] limits what MCP tools may do with the app; see [McpAccess].
  ///
  /// [redactValue] rewrites every value before it is recorded, for providers
  /// that hold secrets (auth tokens, personal data). It applies to DevTools
  /// and MCP alike, because both read the same recorded events. Error
  /// messages of failed providers are recorded as thrown.
  ///
  /// [appName] is shown by `list_riverpod_apps`, to tell apart several apps
  /// running at once.
  ///
  /// The local port for MCP is opened when the observer first sees a
  /// provider, so an observer that is never attached to a container (one
  /// created in a `build` method, say) takes no port.
  RiverpodDevToolsObserver({
    int maxBufferSize = 1000,
    McpAccess mcpAccess = McpAccess.readWrite,
    RiverpodValueRedactor? redactValue,
    String? appName,
  })  : _redactValue = redactValue,
        _serveMcp = kDebugMode && mcpAccess != McpAccess.disabled,
        _httpServer = RiverpodDevToolsHttpServer(maxBufferSize: maxBufferSize) {
    if (kDebugMode) {
      _httpServer.appName = appName;
      _httpServer.commandsDisabled = mcpAccess != McpAccess.readWrite;
      _httpServer.commandHandler = executeCommand;
      _commandTarget = this;
      _registerCommandExtension();
      _registerSnapshotExtension();
    }
  }

  /// Service extension DevTools calls on connect (and after a hot restart)
  /// to load the providers that already exist and the buffered events, so a
  /// late-opened DevTools is not empty until something changes (#147).
  static const snapshotExtensionName = 'ext.riverpod_devtools.snapshot';

  static bool _snapshotExtensionRegistered = false;

  /// The observers the snapshot is read from: those that have observed
  /// something (an app can run several containers, each with its own
  /// observer). Not simply every instance — one created inside a build
  /// method is never attached. Bounded, so test suites that make many
  /// observers do not retain them all.
  static final List<RiverpodDevToolsObserver> _snapshotSources = [];
  static const _maxSnapshotSources = 8;
  bool _hasObserved = false;

  /// Whether the HTTP server is to be started on the first event.
  final bool _serveMcp;

  /// Whether this observer has asked its HTTP server to start (#176).
  @visibleForTesting
  bool get httpServerStartedForTesting => _hasObserved && _serveMcp;

  /// All sources' providers, and their events merged oldest first. Each
  /// observer's own events keep their order. Only the newest events within
  /// [maxResponseChars] are included; `omittedEvents` counts the rest.
  /// Current values travel with the providers.
  static Map<String, Object?> _snapshotExtensionResult() {
    final providers = <Object?>[];
    final queues = <List<Map<String, Object?>>>[];
    for (final source in _snapshotSources) {
      final snapshot = source._devToolsSnapshot();
      providers.addAll(snapshot['providers']! as List<Object?>);
      queues.add(snapshot['events']! as List<Map<String, Object?>>);
    }
    final next = List<int>.filled(queues.length, 0);
    final events = <Map<String, Object?>>[];
    while (true) {
      int? oldest;
      for (var i = 0; i < queues.length; i++) {
        if (next[i] >= queues[i].length) continue;
        if (oldest == null ||
            (queues[i][next[i]]['timestamp']! as int) <
                (queues[oldest][next[oldest]]['timestamp']! as int)) {
          oldest = i;
        }
      }
      if (oldest == null) break;
      events.add(queues[oldest][next[oldest]++]);
    }
    final start = events.length - encodeNewestWithinBudget(events).length;
    return {
      'version': 1,
      'providers': providers,
      'events': events.sublist(start),
      'omittedEvents': start,
    };
  }

  @visibleForTesting
  static void resetSnapshotSourcesForTesting() => _snapshotSources.clear();

  @visibleForTesting
  static Map<String, Object?> devToolsSnapshotExtensionResultForTesting() =>
      _snapshotExtensionResult();

  static void _registerSnapshotExtension() {
    if (_snapshotExtensionRegistered) return;
    try {
      developer.registerExtension(snapshotExtensionName,
          (method, parameters) async {
        return developer.ServiceExtensionResponse.result(
            jsonEncode(_snapshotExtensionResult()));
      });
      _snapshotExtensionRegistered = true;
    } catch (error) {
      developer.log(
        'riverpod_devtools: failed to register $snapshotExtensionName; '
        'DevTools opened after the app started will be empty until the next '
        'provider change.',
        name: 'riverpod_devtools',
        error: error,
      );
    }
  }

  /// The current providers (as served to MCP) and the buffered events, oldest
  /// first, each event in the same shape as its `riverpod:*` extension event
  /// plus its `type`.
  Map<String, Object?> _devToolsSnapshot() {
    // Post what can be classified now; a 2.x disposal still awaiting its
    // rebuild stays pending (forcing it would report a live provider removed).
    _flushPendingDisposals();
    return {
      'version': 1,
      'providers': [
        for (final entry in _httpServer.providerSnapshot())
          _devToolsProviderEntry(entry),
      ],
      'events': _httpServer.eventsFor(),
    };
  }

  /// A snapshot entry with the same static-dependency fields an added event
  /// carries, so DevTools shows the right dependency state for a provider
  /// whose own events were already evicted from the buffer.
  Map<String, Object?> _devToolsProviderEntry(Map<String, Object?> entry) {
    final target = _commandTargets[entry['instanceId']];
    if (target == null) return entry;
    final dynamic provider = target.provider;
    final id = _identify(provider);
    return {
      ..._buildProviderEventData(
        provider,
        id,
        entry['instanceId'] as String?,
        numbered: false,
      ),
      'dependencyDetails': RiverpodDevToolsRegistry.instance
          .getDependenciesWithDetails(id.base),
      ...entry,
      'timestamp': entry['lastUpdated'],
    };
  }

  @visibleForTesting
  Map<String, Object?> devToolsSnapshotForTesting() => _devToolsSnapshot();

  /// Service extension DevTools calls to run state commands
  /// (invalidate/refresh) inside the app.
  static const commandExtensionName = 'ext.riverpod_devtools.command';

  /// registerExtension is per-isolate and permanent, so the extension is
  /// registered once and routed to the most recently constructed observer
  /// (a new observer replaces the old one on hot restart).
  static bool _commandExtensionRegistered = false;
  static RiverpodDevToolsObserver? _commandTarget;

  static void _registerCommandExtension() {
    if (_commandExtensionRegistered) return;
    try {
      developer.registerExtension(commandExtensionName,
          (method, parameters) async {
        final result = _routeDevToolsCommand(
          parameters['action'] ?? '',
          parameters['provider'] ?? '',
        );
        return developer.ServiceExtensionResponse.result(jsonEncode(result));
      });
      // Only mark as registered once registration actually succeeds, so a
      // failure can be retried by the next observer instead of being latched
      // off for the rest of the isolate's life.
      _commandExtensionRegistered = true;
    } catch (error) {
      developer.log(
        'riverpod_devtools: failed to register $commandExtensionName; '
        'invalidate/refresh from DevTools will not work.',
        name: 'riverpod_devtools',
        error: error,
      );
    }
  }

  /// Runs a DevTools command on the observer that holds [target]. There is
  /// one command extension per isolate but an app may run several observers,
  /// each knowing only its own container's providers.
  ///
  /// Observers where the provider is live win; a name that means different
  /// instances in several of them is refused rather than guessed (observers of
  /// one container hold the same instance). With none live, the most recent observer
  /// that ever saw it is used (a disposed provider can still be refreshed).
  static Map<String, Object?> _routeDevToolsCommand(
    String action,
    String target,
  ) {
    final live = [
      for (final source in _snapshotSources)
        if (source._httpServer.providerSnapshot(provider: target).isNotEmpty)
          source,
    ];
    final liveIds = {
      for (final source in live)
        for (final entry
            in source._httpServer.providerSnapshot(provider: target))
          entry['instanceId'],
    };
    if (live.length > 1 && liveIds.length > 1) {
      return {
        'status': 'error',
        'message': 'Provider name "$target" is ambiguous — it is live in '
            '${live.length} containers, each with its own observer.',
        'ambiguous': true,
      };
    }
    final owner = live.isNotEmpty
        ? live.last
        : _snapshotSources.reversed
                .where((source) =>
                    source._commandTargets.containsKey(target) ||
                    source._instanceIdsByName.containsKey(target))
                .firstOrNull ??
            _commandTarget;
    return owner?.executeCommand(action, target) ??
        {'status': 'error', 'message': 'No active observer.'};
  }

  @visibleForTesting
  static Map<String, Object?> devToolsCommandForTesting(
    String action,
    String target,
  ) =>
      _routeDevToolsCommand(action, target);

  /// Command targets: the provider *definition* (and its owning container)
  /// keyed by [instanceId] — NOT by display name, which can collide (two
  /// unnamed `Provider<int>`s, two providers sharing a `name:`, or one
  /// provider overridden in a child container).
  ///
  /// A provider definition is stable and can be invalidated / read at any
  /// time, so — unlike a snapshot of "what is live right now" — this is kept
  /// across dispose. That is what makes a second invalidate/refresh work:
  /// invalidate itself disposes the provider, and its rebuild is not always
  /// reported back before the next command. The container is held weakly, so
  /// a discarded child scope is not kept alive. Bounded by
  /// [_maxCommandTargets] with FIFO eviction.
  final Map<String, _CommandTarget> _commandTargets = {};

  /// The [instanceId] of each provider per owning container (state is per
  /// pair: a child scope's override is a different instance). Keyed weakly by
  /// container, then by `==`, as Riverpod finds state: each `family(arg)` call
  /// makes a new object for the same state. Shared by all observers, so two
  /// observing one container agree on the id.
  static final Expando<Map<Object, String>> _instanceIds = Expando();

  /// Stands in for the container when Riverpod does not provide one.
  static final Object _noContainer = Object();

  /// Command targets whose provider is alive (added and not since removed).
  /// They are never evicted: forgetting a live provider would give it a new
  /// instanceId on its next event, so it would show up twice and stop
  /// answering commands by name.
  final Set<String> _liveInstanceIds = {};

  /// Display name → the instanceIds currently sharing it. A name with more
  /// than one live id is ambiguous: a command that targets it by name is
  /// rejected in favor of the exact instanceId.
  final Map<String, Set<String>> _instanceIdsByName = {};

  /// Shared by all observers: ids must not repeat within the app, since
  /// DevTools shows every observer's providers together.
  static int _instanceOrdinal = 0;

  static const int _maxCommandTargets = 2048;

  /// Returns the stable [instanceId] for [provider] in [container], assigning
  /// one (and registering it under [displayName]) the first time the pair is
  /// seen. Null only when [provider] is null.
  String? _instanceIdFor(
    dynamic provider,
    String displayName,
    Object? container,
  ) {
    if (provider == null) return null;
    final ids =
        _instanceIds[container ?? _noContainer] ??= <Object, String>{};
    final id = ids[provider as Object] ??= 'p${_instanceOrdinal++}';
    _instanceIdsByName.putIfAbsent(displayName, () => <String>{}).add(id);
    return id;
  }

  /// Whether [displayName] currently maps to exactly one instance — i.e. the
  /// name alone unambiguously identifies a provider.
  bool _nameIsUnique(String displayName) =>
      (_instanceIdsByName[displayName]?.length ?? 0) <= 1;

  /// Remembers [provider] (and its owning container) as a command target,
  /// keyed by its stable [instanceId]. No-op when the container or provider
  /// can't be resolved.
  void _trackCommandTarget(
    Object context,
    dynamic provider,
    String instanceId,
    String displayName,
    Object? legacyArg,
  ) {
    final container = _getContainer(context, legacyArg);
    if (container == null || provider == null) return;
    // Refresh recency: re-insert so the most recently seen providers are
    // the last to be evicted.
    _commandTargets.remove(instanceId);
    _commandTargets[instanceId] = (
      container: WeakReference<Object>(container),
      provider: provider as Object,
      name: displayName,
    );
    _liveInstanceIds.add(instanceId);
    // The cap bounds the disposed targets kept for repeat commands; live
    // ones are bounded by the app itself.
    if (_commandTargets.length - _liveInstanceIds.length >
        _maxCommandTargets) {
      _evictOldestCommandTarget();
    }
  }

  /// Evicts the oldest disposed target. Live targets passed on the way are
  /// moved to the back, so the next search does not walk them again.
  void _evictOldestCommandTarget() {
    String? oldestId;
    final passed = <String>[];
    for (final id in _commandTargets.keys) {
      if (!_liveInstanceIds.contains(id)) {
        oldestId = id;
        break;
      }
      passed.add(id);
    }
    for (final id in passed) {
      _commandTargets[id] = _commandTargets.remove(id)!;
    }
    if (oldestId == null) return;
    final evicted = _commandTargets.remove(oldestId);
    if (evicted == null) return;
    // Keep the name index and instance-id map consistent with the eviction
    // so ambiguity/uniqueness stays accurate and memory stays bounded.
    final ids = _instanceIdsByName[evicted.name];
    if (ids != null) {
      ids.remove(oldestId);
      if (ids.isEmpty) _instanceIdsByName.remove(evicted.name);
    }
    final container = evicted.container.target;
    if (container != null) _instanceIds[container]?.remove(evicted.provider);
  }

  /// Resolves a command [target] — either an exact instanceId or a provider
  /// display name — to a single command-target entry, or an error map when
  /// it is unknown or the name is ambiguous.
  ({String id, _CommandTarget entry})? _resolveTarget(
    String target,
    List<Map<String, Object?>> errorOut,
  ) {
    // Exact instanceId wins (unambiguous by construction).
    final direct = _commandTargets[target];
    if (direct != null) return (id: target, entry: direct);

    // Instances whose container still exists, oldest seen first.
    final known = [
      for (final entry in _commandTargets.entries)
        if (entry.value.name == target && entry.value.container.target != null)
          entry.key,
    ];
    if (known.isEmpty) {
      final similar = similarProviderNames(
        target,
        [for (final entry in _commandTargets.values) entry.name],
      );
      errorOut.add({
        'status': 'error',
        'message': 'Provider "$target" is unknown: this app has not created '
            'it, or the ProviderScope that held it is gone. A provider can be '
            'targeted once the app has created it (e.g. after opening a '
            'screen that uses it).'
            '${similar.isEmpty ? '' : ' Did you mean: ${similar.join(', ')}?'}',
      });
      return null;
    }
    // A name is ambiguous only among live instances; a disposed child scope
    // must not block the one still running.
    final live = [
      for (final id in known)
        if (_httpServer.providerSnapshot(provider: id).isNotEmpty) id,
    ];
    if (live.length > 1) {
      live.sort();
      errorOut.add({
        'status': 'error',
        'message': 'Provider name "$target" is ambiguous — '
            '${live.length} providers share it. Pass one of these instanceIds '
            'as "provider" instead: ${live.join(', ')}.',
        'ambiguous': true,
        'candidates': live,
      });
      return null;
    }
    final id = live.isNotEmpty ? live.single : known.last;
    return (id: id, entry: _commandTargets[id]!);
  }

  /// Executes a state command coming from DevTools (service extension) or
  /// MCP (`POST /commands`). Supported actions: `invalidate` (mark the
  /// provider for rebuild), `refresh` (invalidate, then re-read
  /// immediately so it rebuilds even without listeners), and `set` (write
  /// [value] into a writable notifier's state). [target] is either
  /// a provider display name or an exact instanceId. Returns a
  /// JSON-encodable result map with `status: ok | error`.
  @visibleForTesting
  Map<String, Object?> executeCommand(String action, String target,
      [Object? value]) {
    if (action != 'invalidate' && action != 'refresh' && action != 'set') {
      return {
        'status': 'error',
        'message':
            'Unknown action "$action". Supported: invalidate, refresh, set.',
      };
    }
    final errorOut = <Map<String, Object?>>[];
    final resolved = _resolveTarget(target, errorOut);
    if (resolved == null) return errorOut.first;
    final entry = resolved.entry;
    if (action == 'set') {
      return _executeSet(entry, resolved.id, value);
    }
    try {
      final dynamic container = entry.container.target;
      if (container == null) {
        return {
          'status': 'error',
          'message': 'The container of "${entry.name}" no longer exists.',
        };
      }
      final dynamic provider = entry.provider;
      _commandResetUntil[resolved.id] =
          DateTime.now().millisecondsSinceEpoch + _commandResetGraceMs;
      // ignore: avoid_dynamic_calls
      container.invalidate(provider);
      if (action == 'refresh') {
        // ignore: avoid_dynamic_calls
        container.read(provider);
      }
      return {
        'status': 'ok',
        'action': action,
        'provider': entry.name,
        'instanceId': resolved.id,
      };
    } catch (error) {
      return {
        'status': 'error',
        'message':
            'Failed to $action "${entry.name}": ${errorMessageOf(error)}',
      };
    }
  }

  /// Sets a provider's state to [value] (an already-decoded JSON scalar).
  /// Supports only providers with a writable notifier whose current state
  /// is a primitive; everything else is rejected with `supported: false`
  /// rather than guessed at. Reuses [_resolveTarget]'s result via [entry].
  Map<String, Object?> _executeSet(
    _CommandTarget entry,
    String instanceId,
    Object? value,
  ) {
    // Only primitives survive the JSON round-trip and can be assigned safely.
    if (!_isPrimitiveValue(value)) {
      return {
        'status': 'error',
        'supported': false,
        'message': 'set only supports primitive values (int, double, bool, '
            'String, null). Got ${value.runtimeType}.',
      };
    }

    final dynamic container = entry.container.target;
    if (container == null) {
      return {
        'status': 'error',
        'message': 'The container of "${entry.name}" no longer exists.',
      };
    }
    final dynamic provider = entry.provider;

    dynamic notifier;
    try {
      // StateProvider / NotifierProvider expose a writable notifier here;
      // plain Provider / FutureProvider / StreamProvider have no `.notifier`
      // and throw, landing us in the catch below.
      // ignore: avoid_dynamic_calls
      notifier = container.read(provider.notifier);
    } catch (_) {
      return {
        'status': 'error',
        'supported': false,
        'message': 'Provider "${entry.name}" does not support set — only '
            'providers with a writable notifier (StateProvider, '
            'NotifierProvider) can be set. Use invalidate/refresh instead.',
      };
    }

    Object? current;
    try {
      // ignore: avoid_dynamic_calls
      current = notifier.state as Object?;
    } catch (_) {
      return {
        'status': 'error',
        'supported': false,
        'message': 'Provider "${entry.name}" has no readable state to set.',
      };
    }

    // A non-primitive *current* state excludes AsyncNotifier (state is an
    // AsyncValue) and any provider holding a custom object — neither can be
    // rebuilt from a JSON scalar.
    if (!_isPrimitiveValue(current)) {
      return {
        'status': 'error',
        'supported': false,
        'message': 'Provider "${entry.name}" holds a ${current.runtimeType} — '
            'only a provider whose state is a primitive (int, double, bool, '
            'String, null) can be set. Use invalidate_provider to reset it '
            'instead.',
      };
    }

    // JSON encodes e.g. `5` as an int even for a double-typed provider; widen
    // so the strongly-typed setter accepts it. Every other type mismatch is
    // left to the setter's own runtime check in the try below.
    var toSet = value;
    if (current is double && value is int) toSet = value.toDouble();

    try {
      // ignore: avoid_dynamic_calls
      notifier.state = toSet;
    } catch (error) {
      return {
        'status': 'error',
        'message': 'Failed to set "${entry.name}" to $toSet: '
            '${errorMessageOf(error)}. The '
            "provider's state type likely differs from the value's type.",
      };
    }

    return {
      'status': 'ok',
      'action': 'set',
      'provider': entry.name,
      'instanceId': instanceId,
      'value': toSet,
    };
  }

  static bool _isPrimitiveValue(Object? v) =>
      v == null || v is num || v is bool || v is String;

  final RiverpodDevToolsHttpServer _httpServer;

  final RiverpodValueRedactor? _redactValue;

  /// [serializeValue] of [value], after [_redactValue] has had its say.
  Map<String, Object?> _serialize(String provider, Object? value) {
    final redact = _redactValue;
    if (redact == null) return serializeValue(value);
    Object? shown;
    try {
      shown = _redacted(redact, provider, value);
    } catch (_) {
      shown = redactionFailedPlaceholder;
    }
    final serialized = serializeValue(shown);
    // The rebuilt AsyncData / AsyncError has lost its loading flag.
    if (isReloadingAsyncValue(value) && serialized['asyncState'] != null) {
      serialized['isLoading'] = true;
    }
    return serialized;
  }

  /// [value] after [redact]. An [AsyncValue] is not passed as is: the
  /// redactor sees the data inside it (a `value is AuthToken` check must
  /// match an async provider's token too), and the async state is kept so
  /// DevTools and stats still see loading / error.
  static Object? _redacted(
    RiverpodValueRedactor redact,
    String provider,
    Object? value,
  ) {
    if (value is! AsyncValue) return redact(provider, value);
    // Without data there is nothing to redact; error text is recorded as
    // thrown, like a failed provider's.
    if (!value.hasValue) return value;
    final inner = value.value;
    final shown = redact(provider, inner);
    if (identical(shown, inner)) return value;
    // A loading / error state would also print its previous data, so it is
    // rebuilt without it.
    return switch (value) {
      AsyncData() => AsyncData<Object?>(shown),
      AsyncError(:final error, :final stackTrace) =>
        AsyncError<Object?>(error, stackTrace),
      _ => const AsyncLoading<Object?>(),
    };
  }

  /// Monotonic per-observer event sequence. Timestamps have millisecond
  /// resolution and collide within a burst of updates, so consumers use
  /// [seq] for unambiguous ordering and for `triggeredBy` references.
  int _eventSeq = 0;

  final UpdateTriggerTracker _triggerTracker = UpdateTriggerTracker();

  /// How long after an `invalidate` / `refresh` command its target's
  /// `provider_disposed` still counts as a state reset, not a removal.
  /// Invalidation of a watched provider disposes it asynchronously.
  static const _commandResetGraceMs = 1000;

  /// instanceId -> epoch ms until which a disposal is a command-driven reset.
  final Map<String, int> _commandResetUntil = {};

  bool _isCommandReset(String instanceId) {
    final until = _commandResetUntil[instanceId];
    if (until == null) return false;
    if (DateTime.now().millisecondsSinceEpoch <= until) return true;
    _commandResetUntil.remove(instanceId);
    return false;
  }

  /// The events buffered for the local MCP endpoint, exposed so tests can
  /// assert on posted payloads (developer.postEvent is not interceptable).
  @visibleForTesting
  List<Map<String, Object?>> get bufferedEventsForTesting =>
      _httpServer.eventsFor();

  /// Whether `POST /commands` is refused (any [McpAccess] but readWrite).
  @visibleForTesting
  bool get mcpCommandsDisabledForTesting => _httpServer.commandsDisabled;

  /// The dependency graph served to MCP, exposed for tests.
  @visibleForTesting
  Map<String, Object?> graphForTesting({String? focus}) =>
      _httpServer.graph(focus: focus);

  /// The current-state snapshot served to MCP, exposed for tests.
  @visibleForTesting
  List<Map<String, Object?>> get providerSnapshotForTesting =>
      _httpServer.providerSnapshot();

  /// Whether any consumer can observe events right now.
  ///
  /// In debug mode the local HTTP buffer (MCP) always needs events. Outside
  /// debug mode, events only matter when a DevTools client is listening on
  /// the Extension stream — otherwise `developer.postEvent` drops them, so
  /// serializing values would be pure overhead on every provider change.
  bool get _hasConsumer =>
      kDebugMode || developer.extensionStreamHasListener;

  @override
  void didAddProvider(
    covariant Object context,
    Object? value, [
    covariant Object? arg3, // Container in Riverpod 2.x, unused in 3.0
  ]) {
    if (!_hasConsumer) return;
    _flushPendingDisposals();
    final provider = _getProvider(context);
    final id = _identify(provider);
    final instanceId = _instanceIdFor(
      provider,
      id.displayName,
      _getContainer(context, arg3),
    );

    if (instanceId != null) {
      _trackCommandTarget(context, provider, instanceId, id.displayName, arg3);
    }

    _postEvent('provider_added', {
      ..._buildProviderEventData(provider, id, instanceId),
      // Full dependency info (kind + source location) is only attached to
      // the rare added events; updates carry just the names.
      'dependencyDetails': RiverpodDevToolsRegistry.instance
          .getDependenciesWithDetails(id.base),
      'value': _serialize(id.base, value),
    });
  }

  @override
  void didUpdateProvider(
    covariant Object context,
    Object? previousValue,
    Object? newValue, [
    covariant Object? arg4, // Container in Riverpod 2.x, unused in 3.0
  ]) {
    if (!_hasConsumer) return;
    _flushPendingDisposals();
    final provider = _getProvider(context);
    final id = _identify(provider);
    final instanceId = _instanceIdFor(
      provider,
      id.displayName,
      _getContainer(context, arg4),
    );

    // Keep the command target's container reference fresh on updates too,
    // not just on the initial add.
    if (instanceId != null) {
      _trackCommandTarget(context, provider, instanceId, id.displayName, arg4);
    }

    final data = _buildProviderEventData(provider, id, instanceId);
    final seq = data['seq'] as int;
    final nowMs = data['timestamp'] as int;
    final triggers = _triggerTracker.triggersFor(
      id.displayName,
      data['dependencies'] as List<String>,
      nowMs,
    );
    if (triggers.isNotEmpty) {
      data['triggeredBy'] = triggers;
      data['triggerConfidence'] = 'inferred';
    }
    _triggerTracker.recordUpdate(
      id.displayName,
      seq,
      nowMs,
      definition: id.base,
      instanceId: instanceId,
    );

    _postEvent('provider_updated', {
      ...data,
      'previousValue': _serialize(id.base, previousValue),
      'newValue': _serialize(id.base, newValue),
    });
  }

  @override
  void providerDidFail(
    covariant Object context,
    Object error,
    StackTrace stackTrace, [
    covariant Object? arg4, // Container in Riverpod 2.x, unused in 3.0
  ]) {
    if (!_hasConsumer) return;
    _flushPendingDisposals();
    final provider = _getProvider(context);
    final id = _identify(provider);
    final instanceId = _instanceIdFor(
      provider,
      id.displayName,
      _getContainer(context, arg4),
    );

    _postEvent('provider_failed', {
      ..._buildProviderEventData(provider, id, instanceId),
      'error': {
        'type': error.runtimeType.toString(),
        'message': errorMessageOf(error),
        'stackTrace': formatStackTrace(stackTrace),
      },
    });
  }

  @override
  void didDisposeProvider(
    covariant Object context, [
    covariant Object? arg2, // Container in Riverpod 2.x, unused in 3.0
  ]) {
    if (!_hasConsumer) return;
    _flushPendingDisposals();
    final provider = _getProvider(context);
    final id = _identify(provider);
    final instanceId = _instanceIdFor(
      provider,
      id.displayName,
      _getContainer(context, arg2),
    );

    // Intentionally NOT removing from _commandTargets: the definition stays
    // a valid invalidate/refresh target (invalidate disposes then rebuilds
    // the very provider being commanded). Disposed state is still conveyed
    // to the extension via the event below, which disables the buttons for
    // genuinely-disposed providers.

    // Riverpod calls this both when a provider is removed and when it merely
    // recomputes, and an equal recomputed value sends no later event. So a
    // consumer needs `stateReset` to know the provider survived.
    final isCommandReset = instanceId != null && _isCommandReset(instanceId);
    final data =
        _buildProviderEventData(provider, id, instanceId, numbered: false);

    // _getProvider (above) has established which Riverpod line this is.
    if (_contextHasProviderProperty == true) {
      if (!_hasUnmountCallback) {
        // Riverpod 3.0-3.2 offers no way to tell: only commands are known.
        _postDisposed(data, isStateReset: isCommandReset);
        return;
      }
      // A removal calls didUnmountProvider right after this; a recompute
      // does not. Decide once the current synchronous work is over.
      _pendingDisposals.add((
        data: data,
        key: _disposalKey(context),
        isAlive: () => true,
        isHeld: null,
      ));
      scheduleMicrotask(_flushPendingDisposals);
      return;
    }

    // Riverpod 2.x: after a recompute the element is mounted again.
    final dynamic container = arg2;
    final dynamic element =
        isCommandReset ? null : _findElement(container, provider);
    if (element == null) {
      _postDisposed(data, isStateReset: isCommandReset);
      return;
    }
    _pendingDisposals.add((
      data: data,
      key: null,
      // ignore: avoid_dynamic_calls
      isAlive: () => element.mounted == true,
      isHeld: () => _stillHeld(container, provider, element),
    ));
    // pump() completes once Riverpod has run its scheduled rebuilds. Riverpod
    // schedules this one only after the observers return, hence the microtask.
    scheduleMicrotask(() {
      // ignore: avoid_dynamic_calls
      (container.pump() as Future<void>)
          .then((_) => _flushPendingDisposals(force: true));
    });
  }

  /// Riverpod 3.3+ only (so no `@override`): the provider was really removed.
  // ignore: annotate_overrides
  void didUnmountProvider(covariant Object context) {
    if (!_hasConsumer) return;
    final key = _disposalKey(context);
    final index = _pendingDisposals.indexWhere((p) => p.key == key);
    if (index < 0) return;
    final removed = _pendingDisposals.removeAt(index);
    _flushPendingDisposals();
    _postDisposed(removed.data, isStateReset: false);
  }

  /// Disposals not yet classified as "removed" or "recomputed", oldest first.
  final List<_PendingDisposal> _pendingDisposals = [];

  /// Posts the deferred disposals that can be classified now. Unless [force],
  /// a Riverpod 2.x element that is not mounted stays pending: it may still be
  /// waiting for its rebuild (a dependency change disposes it before the
  /// dependency's own update is reported). With [force] (Riverpod has run its
  /// scheduled work), one its container still holds is alive too: an
  /// invalidated provider nothing listens to waits there for its next read.
  /// Asking earlier would keep an autoDispose one that is about to be removed
  /// without another callback.
  void _flushPendingDisposals({bool force = false}) {
    for (var i = 0; i < _pendingDisposals.length;) {
      final pending = _pendingDisposals[i];
      var isAlive = pending.isAlive();
      if (!isAlive && !force) {
        i++;
        continue;
      }
      if (!isAlive) isAlive = pending.isHeld?.call() ?? false;
      _pendingDisposals.removeAt(i);
      _postDisposed(pending.data, isStateReset: isAlive);
    }
  }

  void _postDisposed(
    Map<String, Object?> data, {
    required bool isStateReset,
  }) {
    final instanceId = data['instanceId'];
    if (!isStateReset && instanceId is String) {
      _liveInstanceIds.remove(instanceId);
    }
    _postEvent(
      'provider_disposed',
      // Numbered when posted, so a deferred event keeps `seq` in post order.
      {...data, 'seq': ++_eventSeq, if (isStateReset) 'stateReset': true},
      isStateReset: isStateReset,
    );
  }

  Object _disposalKey(Object context) {
    final dynamic c = context;
    // ignore: avoid_dynamic_calls
    return (c.provider as Object, c.container as Object);
  }

  /// True on Riverpod 3.0-3.2, where only command-driven resets are known.
  /// Meaningful once an event has been observed.
  @visibleForTesting
  bool get cannotDetectRecomputeForTesting =>
      _contextHasProviderProperty == true && !_hasUnmountCallback;

  /// Whether this Riverpod version has `didUnmountProvider`.
  late final bool _hasUnmountCallback = () {
    try {
      final dynamic probe = _ObserverProbe();
      // ignore: avoid_dynamic_calls
      probe.didUnmountProvider;
      return true;
    } on NoSuchMethodError {
      return false;
    }
  }();

  /// Cache of Riverpod 2.x elements per container: an element survives
  /// recomputes, so the container is searched once per instance.
  final Expando<Object> _elements = Expando<Object>();

  /// Riverpod 2.x: whether [container] still holds [element] for [provider].
  /// An invalidated provider that nothing listens to is not mounted, yet it
  /// stays in its container until it is read again and rebuilds; only a real
  /// removal takes it out. A disposed container keeps its elements but
  /// refuses reads, which tells the two apart.
  bool _stillHeld(dynamic container, dynamic provider, dynamic element) {
    try {
      // ignore: avoid_dynamic_calls
      if (container.exists(provider) != true) return false;
      // Only reached while the element exists, so this returns it without
      // creating or rebuilding anything.
      // ignore: avoid_dynamic_calls
      return identical(container.readProviderElement(provider), element);
    } catch (_) {
      return false;
    }
  }

  dynamic _findElement(dynamic container, dynamic provider) {
    if (container == null) return null;
    // Assigned, not cast: `as` would promote [container] away from dynamic.
    final Object owner = container;
    final byProvider = (_elements[owner] ??= HashMap<Object, Object>.identity())
        as Map<Object, Object>;
    final dynamic cached = byProvider[provider as Object];
    // ignore: avoid_dynamic_calls
    if (cached != null && cached.mounted == true) return cached;
    // ignore: avoid_dynamic_calls
    for (final dynamic element in container.getAllProviderElements()) {
      // ignore: avoid_dynamic_calls
      if (identical(element.provider, provider)) {
        byProvider[provider] = element as Object;
        return element;
      }
    }
    return null;
  }

  /// Caches the API probe result: true once `context.provider` has succeeded
  /// (Riverpod 3.0), false once it has thrown (Riverpod 2.x). The Riverpod
  /// version cannot change at runtime, so probing (and throwing/catching
  /// NoSuchMethodError) on every single event is wasted work.
  bool? _contextHasProviderProperty;

  /// Extracts the provider from either ProviderObserverContext (3.0) or ProviderBase (2.x)
  dynamic _getProvider(Object arg) {
    // In Riverpod 3.0, arg is ProviderObserverContext which has a 'provider' property.
    // In Riverpod 2.x, arg is directly ProviderBase.
    if (_contextHasProviderProperty == false) return arg;
    try {
      final dynamic context = arg;
      // ignore: avoid_dynamic_calls
      final provider = context.provider;
      _contextHasProviderProperty = true;
      return provider;
    } on NoSuchMethodError {
      // If 'provider' property doesn't exist, it's likely the 2.x API where arg is the provider itself.
      _contextHasProviderProperty = false;
      return arg;
    } catch (_) {
      // Fallback for other errors
      return arg;
    }
  }

  /// Extracts the owning ProviderContainer: `context.container` on
  /// Riverpod 3.0, the trailing container argument on 2.x.
  Object? _getContainer(Object arg, Object? legacyContainer) {
    if (_contextHasProviderProperty != false) {
      try {
        final dynamic context = arg;
        // ignore: avoid_dynamic_calls
        final container = context.container;
        if (container != null) return container as Object;
      } catch (_) {
        // Not a 3.0 ProviderObserverContext; fall through to the 2.x arg.
      }
    }
    return legacyContainer;
  }

  /// Gets the provider's base name safely (the family name for family
  /// instances — shared across a family's instances).
  String _getProviderName(dynamic provider) {
    if (provider == null) return 'Unknown';

    try {
      // ignore: avoid_dynamic_calls
      final name = provider.name;
      if (name != null) return name.toString();
    } catch (_) {
      // Field might not exist on some provider types
    }

    return provider.runtimeType.toString();
  }

  /// Identifies a provider for the DevTools UI, distinguishing family
  /// instances (which share a base [name] but differ by [argument]) so they
  /// no longer collapse into a single entry.
  ///
  /// - [displayName]: unique per instance (`family(argument)` for family
  ///   instances, the base name otherwise) — used as the event/UI identity.
  /// - [base]: the base name — used for static-dependency lookups, which are
  ///   keyed on the provider *definition*, not the instance.
  /// - [family] / [argument]: set only for family instances, letting the UI
  ///   group instances under their family.
  ({String displayName, String base, String? family, String? argument})
      _identify(dynamic provider) {
    final base = _getProviderName(provider);
    try {
      // A non-null `from` marks a `.family` instance on both Riverpod 2.x
      // and 3.x.
      // ignore: avoid_dynamic_calls
      final from = provider.from;
      if (from != null) {
        // ignore: avoid_dynamic_calls
        final argument = provider.argument?.toString() ?? '';
        return (
          displayName: '$base($argument)',
          base: base,
          family: base,
          argument: argument,
        );
      }
    } catch (_) {
      // Not a family (or the API differs); fall through to the plain name.
    }
    return (displayName: base, base: base, family: null, argument: null);
  }

  /// Get dependencies from static analysis only
  List<String> _getDependencies(String providerName) {
    return RiverpodDevToolsRegistry.instance.getDependencyNames(providerName);
  }

  /// Track which source provided the data
  /// Returns:
  /// - 'static' if metadata exists for this provider
  /// - 'load_error' if the dependency JSON was found but failed to parse
  /// - 'ambiguous' if the JSON declares this name more than once with
  ///   different dependencies, so neither is attributed (#172)
  /// - 'name_mismatch' if JSON was loaded but this provider name doesn't match
  /// - 'none' if no JSON data was loaded at all
  String _getDependencySource(String providerName) {
    final registry = RiverpodDevToolsRegistry.instance;
    if (registry.hasMetadata(providerName)) return 'static';
    if (registry.ambiguousFiles(providerName) != null) return 'ambiguous';
    // A failed load is a distinct setup state: telling it apart from 'none'
    // lets the UI say "your JSON is broken" instead of "run the analyzer".
    if (registry.loadError != null) return 'load_error';
    return registry.hasAnyData ? 'name_mismatch' : 'none';
  }

  Map<String, Object?> _buildProviderEventData(
    dynamic provider,
    ({String displayName, String base, String? family, String? argument}) id,
    String? instanceId, {
    bool numbered = true,
  }) {
    return {
      // Deferred events are numbered when posted instead.
      if (numbered) 'seq': ++_eventSeq,
      'providerId': identityHashCode(provider).toString(),
      // Stable, session-unique handle. Unlike the display name it never
      // collides, so it is the reliable target for commands when a name is
      // shared by more than one provider.
      if (instanceId != null) 'instanceId': instanceId,
      'provider': id.displayName,
      // False when another provider currently shares this display name, so
      // consumers know to target by instanceId rather than by name.
      'nameIsUnique': _nameIsUnique(id.displayName),
      if (id.family != null) 'family': id.family,
      if (id.argument != null) 'argument': id.argument,
      // Dependencies are per definition, so look them up by base name.
      'dependencies': _getDependencies(id.base),
      'dependenciesSource': _getDependencySource(id.base),
      // Why loading failed, so the UI can show the actual reason. Only
      // attached while a load error is present.
      if (RiverpodDevToolsRegistry.instance.loadError case final String error)
        'dependenciesLoadError': error,
      // The files that declare this name, while it is ambiguous.
      if (RiverpodDevToolsRegistry.instance.ambiguousFiles(id.base)
          case final List<String> files)
        'dependenciesAmbiguousIn': files,
      'dependenciesLoadedAt': RiverpodDevToolsRegistry
          .instance.lastLoadedTimestamp?.millisecondsSinceEpoch,
      'dependenciesGeneratedAt': RiverpodDevToolsRegistry
          .instance.jsonGeneratedTimestamp?.millisecondsSinceEpoch,
      'timestamp': DateTime.now().millisecondsSinceEpoch,
    };
  }

  void _postEvent(
    String kind,
    Map<String, Object?> data, {
    bool isStateReset = false,
  }) {
    if (!_hasObserved) {
      _hasObserved = true;
      // Lazily, so observers that never observe take no port (#176).
      if (_serveMcp) unawaited(_httpServer.start());
      _snapshotSources.add(this);
      if (_snapshotSources.length > _maxSnapshotSources) {
        _snapshotSources.removeAt(0);
      }
    }
    developer.postEvent('riverpod:$kind', data);
    if (kDebugMode) {
      _httpServer.addEvent(
        {'type': kind, ...data},
        isStateReset: isStateReset,
      );
    }
  }
}
