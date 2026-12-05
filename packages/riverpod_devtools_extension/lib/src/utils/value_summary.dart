/// One-line text for a serialized provider value, as the event log and the
/// provider list show it: the value itself, never the serializer's wrapper
/// (`type`, `asyncState`, `truncated`, ...).
String summarizeValue(Map<String, dynamic> data) {
  // A data / error state being refreshed shows its previous value (#171).
  if (data['isLoading'] == true) {
    final settled = Map<String, dynamic>.of(data)..remove('isLoading');
    return '${summarizeValue(settled)} (refreshing)';
  }
  if (asyncContent(data) case final async?) {
    if (!async.has) return data['asyncState'].toString();
    final content = async.content;
    final text = content is Map && isWrappedValue(Map<String, dynamic>.from(content))
        ? summarizeValue(Map<String, dynamic>.from(content))
        : _brief(content);
    return data['asyncState'] == 'error' ? 'error: $text' : text;
  }
  if (data.containsKey('value')) return _brief(data['value']);
  if (data['items'] case final List items) {
    return '[${formatCount(data['totalItems'] as int? ?? items.length)} items]';
  }
  if (data['entries'] case final List entries) {
    return '{${formatCount(data['totalItems'] as int? ?? entries.length)} entries}';
  }
  if (data['string'] case final String text) return text;
  // Only a description is left: an AsyncLoading, or fields sent unwrapped.
  final fields = {
    for (final e in data.entries)
      if (!_metaKeys.contains(e.key)) e.key: e.value,
  };
  if (fields.isNotEmpty) return _brief(fields);
  if (data['asyncState'] == 'loading') return 'loading';
  return data['type']?.toString() ?? 'null';
}

/// What a serialized AsyncValue holds, or null when [data] is not one.
///
/// The serializer parses an AsyncValue's toString(), so its `value` is the
/// parsed fields: `{value: …}` for data (with `isLoading` while it
/// refreshes), `{error: …, stackTrace: …}` for an error, `{}` for loading.
/// `has` is false when there is nothing to show (loading). An error's
/// content is its message: the parsed stack trace is not readable.
({bool has, Object? content})? asyncContent(Map<String, dynamic> data) {
  // A serializer wrapper always has a type; app data that merely has an
  // `asyncState` key is not an AsyncValue.
  if (data['asyncState'] == null ||
      !data.containsKey('type') ||
      !data.keys.every(_wrapperKeys.contains)) {
    return null;
  }
  final fields = data['value'];
  if (fields is! Map) return null;
  if (fields.containsKey('value')) return (has: true, content: fields['value']);
  if (data['asyncState'] == 'error' && fields.containsKey('error')) {
    return (has: true, content: fields['error']);
  }
  return (has: false, content: null);
}

/// [wire] as the plain data it describes, every level unwrapped: what a
/// diff compares. An AsyncValue becomes what it holds (null while loading,
/// its message for an error); the serializer's markers are dropped.
Object? plainValue(Object? wire) {
  if (wire is List) return [for (final item in wire) plainValue(item)];
  if (wire is! Map) return wire;
  final data = Map<String, dynamic>.from(wire);
  if (asyncContent(data) case final async?) {
    return async.has ? plainValue(async.content) : null;
  }
  if (isWrappedValue(data)) {
    if (data.containsKey('value')) return plainValue(data['value']);
    if (data['items'] case final List items) return plainValue(items);
    if (data['entries'] case final List entries) {
      return {
        for (final e in entries)
          if (e is Map) e['key'].toString(): plainValue(e['value']),
      };
    }
    return data['string'];
  }
  // The app's own data (a toJson() result): keep every key, `type`
  // included, or a change to it would vanish from a diff.
  return {for (final e in data.entries) e.key: plainValue(e.value)};
}

/// Whether [data] is a serializer wrapper (`type` plus the value) rather
/// than the app's own data. Every key must be one the serializer writes, so
/// app data such as `{type: admin, name: Ann}` is never taken for one.
bool isWrappedValue(Map<String, dynamic> data) =>
    data.containsKey('type') &&
    (data.containsKey('value') ||
        data.containsKey('items') ||
        data.containsKey('entries') ||
        data.containsKey('string')) &&
    data.keys.every(_wrapperKeys.contains);

const _wrapperKeys = {..._metaKeys, 'value', 'items', 'entries'};

const _metaKeys = {
  'type',
  'string',
  'asyncState',
  'isLoading',
  'truncated',
  'totalItems',
  'lossy',
};

String _brief(Object? value) {
  if (value == null) return 'null';
  if (value is String) return value;
  if (value is num || value is bool) return value.toString();
  if (value is List) {
    if (value.length > 5) {
      return '[${value.take(5).map(_brief).join(', ')}, ...]';
    }
    return value.toString();
  }
  if (value is Map) {
    if (value.length > 3) {
      final entries = value.entries
          .take(3)
          .map((e) => '${e.key}: ${_brief(e.value)}')
          .join(', ');
      return '{$entries, ...}';
    }
    return value.toString();
  }
  return value.toString();
}

/// [n] with thousands separators: 10000 → "10,000".
String formatCount(int n) {
  final digits = n.abs().toString();
  final out = StringBuffer(n < 0 ? '-' : '');
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) out.write(',');
    out.write(digits[i]);
  }
  return out.toString();
}
