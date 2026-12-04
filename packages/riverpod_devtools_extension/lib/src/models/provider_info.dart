enum ProviderStatus { active, disposed }

/// One dependency of a provider with the detail the static analyzer
/// extracted: how it is consumed (`watch` / `read` / `listen`) and where.
/// Sent by the observer on provider_added events.
class DependencyDetail {
  final String providerName;

  /// `watch`, `read`, or `listen`; null when the payload predates detail
  /// support.
  final String? type;
  final String? file;
  final int? line;

  const DependencyDetail({
    required this.providerName,
    this.type,
    this.file,
    this.line,
  });
}

enum DependencySource {
  /// Dependencies detected from static analysis (CLI tool)
  static,

  /// The dependency JSON was found but failed to parse (see
  /// [ProviderInfo.dependenciesLoadError] for the reason)
  loadError,

  /// JSON was loaded but provider name doesn't match
  nameMismatch,

  /// The JSON declares this name for more than one provider with different
  /// dependencies, so neither is shown (see
  /// [ProviderInfo.dependenciesAmbiguousIn] for the files)
  ambiguous,

  /// No dependency metadata available - CLI tool not used
  none,
}

class ProviderInfo {
  final String id;
  final String name;
  final Map<String, dynamic> value;
  final ProviderStatus status;
  final List<String> dependencies;
  final DependencySource dependenciesSource;
  final DateTime? dependenciesLoadedAt;
  final DateTime? dependenciesGeneratedAt;

  /// Why loading the dependency JSON failed (from the observer's
  /// `dependenciesLoadError` event field). Only set when
  /// [dependenciesSource] is [DependencySource.loadError].
  final String? dependenciesLoadError;

  /// The files that declare this provider's name (from the observer's
  /// `dependenciesAmbiguousIn` event field). Only set when
  /// [dependenciesSource] is [DependencySource.ambiguous].
  final List<String>? dependenciesAmbiguousIn;

  /// Error details (`type`, `message`, `stackTrace`) from the most recent
  /// provider_failed event. Null while the provider is healthy — cleared
  /// when a later add/update event arrives.
  final Map<String, dynamic>? lastError;

  /// Dependency kind + source location per dependency (from
  /// provider_added events). Empty when the observer predates detail
  /// support — fall back to [dependencies].
  final List<DependencyDetail> dependencyDetails;

  /// For a `.family` instance, the base family name shared across
  /// instances (e.g. `userProvider`); null for ordinary providers. Used
  /// to group family instances in the provider list.
  final String? family;

  /// For a `.family` instance, the string form of its argument (e.g.
  /// `1`); null for ordinary providers.
  final String? argument;

  /// The app's handle for this instance (one provider in one container),
  /// which commands target. Null for sessions exported before it was kept.
  final String? instanceId;

  /// The app's name for the provider when [name] had to differ from it:
  /// providers sharing a name are listed as `name`, `name #2`, …
  final String? baseName;

  /// The name the app (and the MCP tools) use.
  String get appName => baseName ?? name;

  /// What static dependencies refer to: shared by a family's instances and
  /// by same-named providers.
  String get definition => family ?? appName;

  /// ` #2` for the second provider of a name, otherwise empty.
  String get instanceSuffix =>
      baseName == null ? '' : name.substring(baseName!.length);

  ProviderInfo({
    required this.id,
    required this.name,
    required this.value,
    required this.status,
    this.dependencies = const [],
    this.dependenciesSource = DependencySource.none,
    this.dependenciesLoadedAt,
    this.dependenciesGeneratedAt,
    this.dependenciesLoadError,
    this.dependenciesAmbiguousIn,
    this.lastError,
    this.dependencyDetails = const [],
    this.family,
    this.argument,
    this.instanceId,
    this.baseName,
  });

  String? _valueStringCache;

  /// Get string representation of value for display
  String getValueString() {
    if (_valueStringCache != null) return _valueStringCache!;

    // If it has 'string', use that
    return _valueStringCache = _formatValueForDisplay(value);
  }

  String _formatValueForDisplay(Map<String, dynamic> data) {
    // A data / error state being refreshed shows its previous value (#171).
    if (data['isLoading'] == true) {
      final settled = Map<String, dynamic>.of(data)..remove('isLoading');
      return '${_formatValueForDisplay(settled)} (refreshing)';
    }
    // Check if the value is a "wrapped" metadata Map
    final bool isWrapped = data.containsKey('type') ||
        data.containsKey('value') ||
        data.containsKey('items') ||
        data.containsKey('entries') ||
        data.containsKey('string');

    if (!isWrapped) {
      return _safeToString(data);
    }

    if (data.containsKey('value')) {
      return _safeToString(data['value']);
    } else if (data.containsKey('items')) {
      final items = data['items'] as List;
      return '[${data['totalItems'] ?? items.length} items]';
    } else if (data.containsKey('entries')) {
      final entries = data['entries'] as List;
      return '{${data['totalItems'] ?? entries.length} entries}';
    } else if (data.containsKey('string')) {
      return data['string'] as String;
    }

    return _safeToString(data);
  }

  String _safeToString(dynamic value) {
    if (value == null) return 'null';
    if (value is String) return value;
    if (value is num || value is bool) return value.toString();

    if (value is List) {
      if (value.length > 5) {
        return '[${value.take(5).map((e) => _safeToString(e)).join(', ')}, ...]';
      }
      return value.toString();
    }
    if (value is Map) {
      if (value.length > 3) {
        final entries = value.entries
            .take(3)
            .map((e) => '${e.key}: ${_safeToString(e.value)}')
            .join(', ');
        return '{$entries, ...}';
      }
      return value.toString();
    }
    return value.toString();
  }
}
