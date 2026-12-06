// Not a `show` list: `isLoading` is an extension member in Riverpod 3.
import 'package:riverpod/riverpod.dart';

/// Serializes a value to a structured JSON format for DevTools
Map<String, Object?> serializeValue(
  Object? value, {
  int depth = 0,
  Set<Object>? visited,
}) {
  const maxDepth = 10;
  // Breadth/size caps. Depth alone doesn't bound the work per event: a single
  // huge List/Map/Set, or an object with a very long toString(), is otherwise
  // fully serialized on *every* provider add/update (for both previous and new
  // value). These caps keep per-event cost and payload size bounded; anything
  // trimmed is flagged with `lossy: true` (plus `totalItems` for collections)
  // so both the UI and the AI know truncation happened.
  const maxItems = 100;
  const maxStringChars = 4000;

  if (value == null) {
    return {
      'type': 'null',
      'value': null,
    };
  }

  // A string is data, not a toString() form: never parse it into structure
  // or guess an asyncState from its text.
  if (value is String) {
    final tooLong = value.length > maxStringChars;
    return {
      'type': 'String',
      'string': tooLong ? '${value.substring(0, maxStringChars)}…' : value,
      if (tooLong) 'lossy': true,
    };
  }

  // Depth limit. Checked before cycle tracking so the early return can't
  // leave `value` in `visited` — a leak that would make a later,
  // non-cyclic occurrence of the same object be misreported as a cycle.
  // A depth-exceeded value is not recursed into, so it needs no tracking.
  if (depth > maxDepth) {
    return {
      'type': value.runtimeType.toString(),
      'value': '<Max Depth Exceeded>',
      'lossy': true,
    };
  }

  // Cycle detection. Identity-based on purpose: cycles are a property of the
  // object graph, and identity checks avoid invoking potentially deep (or
  // even cyclic) user-defined ==/hashCode implementations on every event.
  visited ??= Set<Object>.identity();
  // Primitives and strings are safe, no need to track
  if (value is! num && value is! bool && value is! String) {
    if (visited.contains(value)) {
      return {
        'type': value.runtimeType.toString(),
        'value': '<Cyclic Reference>',
        'lossy': true,
      };
    }
    visited.add(value);
  }

  // Helper to continue serialization
  Map<String, Object?> recurse(Object? val) {
    return serializeValue(val, depth: depth + 1, visited: visited);
  }

  try {
    // Check if the object has a toJson() method first (most specific).
    // Do this before computing toString() so objects that serialize via
    // toJson() never pay for building their (possibly large) string form.
    try {
      final dynamic obj = value;
      // ignore: avoid_dynamic_calls
      final json = obj.toJson();
      // If toJson returns a primitive or simple Map/List, use it directly
      // Avoid re-encoding unless we need to ensure it's pure JSON safe,
      // but typically we can trust toJson or handle the result recursively.
      if (json is Map || json is List) {
        // Sanitize the result: toJson() implementations may nest values that
        // json.encode can't handle (DateTime, enums, custom objects), and
        // developer.postEvent encodes the event without a toEncodable
        // fallback — an unencodable leaf would make the whole event throw.
        // The same size caps as for plain values apply (#144).
        final trim = _JsonTrim(maxItems, maxStringChars);
        final safe = trim.copy(json, 0);
        return {
          'type': value.runtimeType.toString(),
          'value': safe,
          if (trim.lossy) 'lossy': true,
        };
      }
    } catch (_) {
      // toJson() doesn't exist or failed
    }

    // Riverpod's AsyncValue, by type: a class whose toString() merely starts
    // with "AsyncData" is not one (#143).
    if (value is AsyncValue) return _serializeAsyncValue(value, maxStringChars);

    // A large collection is summarized from its items below; building its
    // full toString() only to cut it would cost O(size) per event.
    final int? collectionSize = switch (value) {
      List() => value.length,
      Map() => value.length,
      Set() => value.length,
      _ => null,
    };
    String rawString;
    var toStringFailed = false;
    if (collectionSize != null && collectionSize > maxItems) {
      rawString = '${value.runtimeType}($collectionSize items)';
    } else {
      try {
        rawString = value.toString();
      } catch (error) {
        // A throwing toString() must not take the observer callback down.
        rawString = '<toString() threw ${error.runtimeType}>';
        toStringFailed = true;
      }
    }
    // Cap the stored string form. A long toString() is both a large payload
    // and (below) expensive to re-parse character-by-character.
    final stringTooLong = rawString.length > maxStringChars;
    final stringValue =
        stringTooLong ? '${rawString.substring(0, maxStringChars)}…' : rawString;

    // Try to extract useful information based on type
    final Map<String, Object?> result = {
      'type': value.runtimeType.toString(),
      'string': stringValue,
    };
    if (stringTooLong || toStringFailed) result['lossy'] = true;
    if (toStringFailed) return result;

    // For collections. Only the first `maxItems` elements are recursed; the
    // rest are summarized with `truncated`/`totalItems` so the payload (and the
    // work to build it) stays bounded regardless of collection size.
    if (value is List) {
      _addItems(result, value, value.length, maxItems, recurse);
      return result;
    } else if (value is Map) {
      final total = value.length;
      result['entries'] = value.entries.take(maxItems).map((entry) {
        String key;
        try {
          key = entry.key.toString();
        } catch (error) {
          // Reached when the map's own toString() was skipped for its size.
          key = '<toString() threw ${error.runtimeType}>';
          result['lossy'] = true;
        }
        return {
          'key': key,
          'value': recurse(entry.value),
        };
      }).toList();
      _markTruncated(result, total, maxItems);
      return result;
    } else if (value is Set) {
      _addItems(result, value, value.length, maxItems, recurse);
      return result;
    }

    // Try to parse the toString() representation for custom classes. Skip the
    // (character-by-character) parse when the string was truncated: parsing a
    // cut-off "ClassName(...)" would produce misleading structure.
    if (!stringTooLong) {
      final parsed = _parseToString(rawString);
      if (parsed != null) {
        return {
          'type': value.runtimeType.toString(),
          'value': parsed,
          // Text outside "Name(...)" or a part without "key:" was dropped.
          if (_parseDropsText(rawString)) 'lossy': true,
        };
      }
    }

    return result;
  } finally {
    if (value is! num && value is! bool && value is! String) {
      visited.remove(value);
    }
  }
}

/// Whether [value] is an [AsyncData] or [AsyncError] that is loading: a
/// refresh that keeps the previous state. Serialized as `isLoading: true`
/// next to `asyncState`. An [AsyncLoading] is `asyncState: loading` already.
bool isReloadingAsyncValue(Object? value) =>
    value is AsyncValue && value is! AsyncLoading && value.isLoading;

/// An [AsyncValue], read from the object rather than parsed from its
/// toString(), in the shape the UI and MCP decode: `asyncState`, `isLoading:
/// true` while a data / error state refreshes (#171), and `value` holding
/// `{value: …}` when it has one, `{error: …, stackTrace: …}` when it has an
/// error (both when an error kept the previous value), `{}` while loading.
///
/// Parsing the toString() cut an error message at its first comma and turned
/// a String value that looks like a number into one; reading the fields
/// keeps both whole. The error and stack trace are their toString(), and the
/// value is parsed like any other toString() (a String is kept as is).
Map<String, Object?> _serializeAsyncValue(
  AsyncValue<Object?> value,
  int maxStringChars,
) {
  var lossy = false;
  String text(Object? object) {
    String string;
    try {
      string = '$object';
    } catch (error) {
      lossy = true;
      return '<toString() threw ${error.runtimeType}>';
    }
    if (string.length <= maxStringChars) return string;
    lossy = true;
    return '${string.substring(0, maxStringChars)}…';
  }

  Object? content(Object? data) {
    if (data == null || data is bool) return data;
    if (data is num) return data.isFinite ? data : '$data';
    if (data is String) return text(data);
    final wasLossy = lossy;
    final string = text(data);
    // A cut or failed toString() is kept as text: parsing it would invent
    // structure.
    if (lossy && !wasLossy) return string;
    final parsed = _parseValue(string);
    if (parsed is Map && _parseDropsText(string)) lossy = true;
    return parsed;
  }

  final reloading = isReloadingAsyncValue(value);
  final progress = value.isLoading ? _progressOf(value) : null;
  final fields = <String, Object?>{
    if (reloading) 'isLoading': true,
    if (progress != null) 'progress': progress,
    // `value` only when there is one: Riverpod 2.x throws reading it from an
    // error without a previous value.
    if (value.hasValue) 'value': content(value.value),
    if (value.error != null) ...{
      'error': text(value.error),
      'stackTrace': text(value.stackTrace),
    },
  };
  return {
    'type': value.runtimeType.toString(),
    'value': fields,
    'asyncState': switch (value) {
      AsyncData() => 'data',
      AsyncError() => 'error',
      _ => 'loading',
    },
    if (reloading) 'isLoading': true,
    if (lossy) 'lossy': true,
  };
}

/// An [AsyncValue]'s loading `progress` (Riverpod 3 only; 2.x has none), or
/// null.
num? _progressOf(AsyncValue<Object?> value) {
  try {
    // ignore: avoid_dynamic_calls
    final progress = (value as dynamic).progress;
    return progress is num && progress.isFinite ? progress : null;
  } catch (_) {
    return null;
  }
}

/// Serializes the first [maxItems] elements of [iterable] into `result['items']`
/// and flags truncation when the collection is larger.
void _addItems(
  Map<String, Object?> result,
  Iterable<Object?> iterable,
  int total,
  int maxItems,
  Map<String, Object?> Function(Object?) recurse,
) {
  result['items'] = iterable.take(maxItems).map(recurse).toList();
  _markTruncated(result, total, maxItems);
}

/// Adds `truncated`/`totalItems`/`lossy` markers when [total] exceeds [maxItems].
void _markTruncated(Map<String, Object?> result, int total, int maxItems) {
  if (total > maxItems) {
    result['truncated'] = true;
    result['totalItems'] = total;
    result['lossy'] = true;
  }
}

/// Deep-copies a toJson() result, converting any leaf that json.encode
/// cannot handle (DateTime, enums, custom objects, non-finite doubles) to its
/// string form, and applying the serializer's size caps. Cut collections end
/// with a marker naming how much was left out; [lossy] records any cut.
class _JsonTrim {
  _JsonTrim(this.maxItems, this.maxStringChars);

  static const maxDepth = 10;
  final int maxItems;
  final int maxStringChars;
  bool lossy = false;

  String _string(String s) {
    if (s.length <= maxStringChars) return s;
    lossy = true;
    return '${s.substring(0, maxStringChars)}…';
  }

  Object? copy(Object? value, int depth) {
    if (value is num) {
      // Non-finite doubles (Infinity/-Infinity/NaN) are valid `num`s but
      // json.encode — used by developer.postEvent with no toEncodable
      // fallback — throws on them, taking the whole event down. Stringify
      // them ("Infinity"/"NaN"/…) so the event still encodes. `int`s are
      // always finite, so this only rewrites the pathological doubles.
      return value.isFinite ? value : value.toString();
    }
    if (value == null || value is bool) return value;
    if (value is String) return _string(value);
    if (depth > maxDepth) {
      lossy = true;
      return '<Max Depth Exceeded>';
    }
    if (value is Map) {
      final out = <String, Object?>{};
      for (final entry in value.entries.take(maxItems)) {
        out[_string(entry.key.toString())] = copy(entry.value, depth + 1);
      }
      if (value.length > maxItems) {
        lossy = true;
        out['…'] = '${value.length - maxItems} more entries';
      }
      return out;
    }
    if (value is List) {
      final out = [for (final item in value.take(maxItems)) copy(item, depth + 1)];
      if (value.length > maxItems) {
        lossy = true;
        out.add('… ${value.length - maxItems} more items');
      }
      return out;
    }
    String text;
    try {
      text = value.toString();
    } catch (error) {
      lossy = true;
      return '<toString() threw ${error.runtimeType}>';
    }
    return _string(text);
  }
}

/// Whether [_parseToString] would leave out part of [s]: text after the
/// closing parenthesis, or a top-level part that is not `key: value`.
bool _parseDropsText(String s) {
  s = s.trim();
  if (!s.endsWith(')')) return true;
  final content = s.substring(s.indexOf('(') + 1, s.length - 1).trim();
  if (content.isEmpty) return false;
  return _splitRecursive(content, ',').any((part) => !part.contains(':'));
}

/// Parses a string representation of an object (e.g., from toString())
/// into a structured Map if it follows the "ClassName(prop: val, ...)" pattern.
Map<String, Object?>? _parseToString(String s) {
  s = s.trim();
  if (s.isEmpty) return null;

  // Guard: actual lists or maps output by toString() should not be parsed as custom classes
  if (s.startsWith('[') || s.startsWith('{')) return null;

  final openParen = s.indexOf('(');
  final closeParen = s.lastIndexOf(')');

  if (openParen == -1 || closeParen == -1 || closeParen <= openParen) {
    return null;
  }

  // Basic check for "ClassName(...)"
  final content = s.substring(openParen + 1, closeParen).trim();
  if (content.isEmpty) return {};

  final result = <String, Object?>{};
  final parts = _splitRecursive(content, ',');

  for (final part in parts) {
    final colonIndex = part.indexOf(':');
    if (colonIndex != -1) {
      final key = part.substring(0, colonIndex).trim();
      final valStr = part.substring(colonIndex + 1).trim();
      result[key] = _parseValue(valStr);
    }
  }

  return result.isNotEmpty ? result : null;
}

/// Helper to split by separator while respecting parentheses/brackets
List<String> _splitRecursive(String s, String separator) {
  final result = <String>[];
  var current = StringBuffer();
  var depth = 0;

  for (var i = 0; i < s.length; i++) {
    final char = s[i];
    if (char == '(' || char == '[' || char == '{') {
      depth++;
    } else if (char == ')' || char == ']' || char == '}') {
      depth--;
    }

    if (depth == 0 && char == separator) {
      result.add(current.toString().trim());
      current = StringBuffer();
    } else {
      current.write(char);
    }
  }
  if (current.isNotEmpty) {
    result.add(current.toString().trim());
  }
  return result;
}

/// Minimal value wrapper for parsed strings
Object? _parseValue(String s) {
  s = s.trim();
  if (s == 'null') return null;
  if (s == 'true') return true;
  if (s == 'false') return false;

  // Try numeric. `num.tryParse` accepts 'Infinity'/'-Infinity'/'NaN' and
  // returns a non-finite double; those can't be json.encode'd (and
  // developer.postEvent has no toEncodable fallback), so keep the original
  // string form for them rather than emitting a live non-finite number.
  final numVal = num.tryParse(s);
  if (numVal != null) return numVal.isFinite ? numVal : s;

  // Try ClassName(...) recursive parse
  final nestedObject = _parseToString(s);
  if (nestedObject != null) {
    return {
      'type': s.substring(0, s.indexOf('(')).trim(),
      'value': nestedObject,
    };
  }

  // Try List [...] parse
  if (s.startsWith('[') && s.endsWith(']')) {
    final content = s.substring(1, s.length - 1).trim();
    if (content.isEmpty) return [];

    final parts = _splitRecursive(content, ',');
    return parts.map(_parseValue).toList();
  }

  // Fallback to string (strip quotes if present)
  if (s.startsWith('"') && s.endsWith('"') && s.length >= 2) {
    return s.substring(1, s.length - 1);
  }
  if (s.startsWith("'") && s.endsWith("'") && s.length >= 2) {
    return s.substring(1, s.length - 1);
  }

  return s;
}
