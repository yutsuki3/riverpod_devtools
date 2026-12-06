/// Coerces a value that should be an integer but may arrive in a client-quirk
/// form: an `int`, a whole-numbered `double` (some MCP/HTTP clients encode
/// integers as doubles, e.g. `50.0`), or the string form of either
/// (`"50"`, `"50.0"` in query parameters).
///
/// Returns null when the value is absent, not numeric, or not finite
/// (`NaN`, `Infinity`, or a string such as `1e400` that parses to one), which
/// has no integer value. This is the single
/// definition of that leniency — the MCP server (JSON arguments) and the
/// in-app HTTP server (query strings) both route through it so the two layers
/// can't drift apart.
int? coerceInt(Object? value) {
  if (value is int) return value;
  if (value is String) {
    final asInt = int.tryParse(value);
    if (asInt != null) return asInt;
    value = num.tryParse(value);
  }
  // num.toInt() throws on a non-finite double.
  if (value is num && value.isFinite) return value.toInt();
  return null;
}
