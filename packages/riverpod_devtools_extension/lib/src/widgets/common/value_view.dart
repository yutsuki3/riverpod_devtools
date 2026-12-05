import 'package:flutter/material.dart';
import 'package:riverpod_devtools_extension/src/utils/color_utils.dart';
import 'package:riverpod_devtools_extension/src/utils/value_summary.dart';
import 'package:riverpod_devtools_extension/src/widgets/common/json_tree_view.dart';

/// Shows one serialized provider value: its type and state on one line, then
/// the value itself.
///
/// The serializer wraps every value in a map (`type`, `value` / `items` /
/// `entries` / `string`, `asyncState`, `truncated`, `totalItems`, `lossy`).
/// [JsonTreeView] unwraps nested values, but handed the root it would list
/// that wrapper as fields. This widget unwraps the root the same way.
///
/// A collection over [previewCount] elements shows only its first ones until
/// "Show all" is pressed, so it does not push the rest of a panel away.
class ValueView extends StatefulWidget {
  const ValueView({super.key, required this.data, this.showErrorText = true});

  final Map<String, dynamic> data;

  /// Whether an error state shows its text. Off where the error is shown
  /// next to the value already.
  final bool showErrorText;

  static const previewCount = 10;

  @override
  State<ValueView> createState() => _ValueViewState();
}

class _ValueViewState extends State<ValueView> {
  bool _showAll = false;

  Map<String, dynamic> get data => widget.data;

  /// Wrapper keys that describe the value rather than hold it.
  static const _metaKeys = {
    'type',
    'string',
    'asyncState',
    'isLoading',
    'truncated',
    'totalItems',
    'lossy',
  };

  /// Types whose name adds nothing next to the value itself.
  static const _plainTypes = {'int', 'double', 'num', 'String', 'bool', 'null'};

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final type = data['type'] as String?;
    final asyncState = data['asyncState'] as String?;
    final refreshing = data['isLoading'] == true;
    final totalItems = data['totalItems'] as int?;
    final truncated = data['truncated'] == true;
    final lossy = data['lossy'] == true;
    final hideText =
        !widget.showErrorText && asyncState == 'error' && !refreshing;
    final body = hideText ? null : _body(theme, data);

    final shown = switch (data['items'] ?? data['entries']) {
      final List list => list.length,
      _ => null,
    };

    final header = <Widget>[
      if (type != null && !_plainTypes.contains(type))
        SelectableText(
          type,
          style: TextStyle(
            fontSize: 10,
            fontFamily: 'monospace',
            fontWeight: FontWeight.w600,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      if (asyncState != null)
        _Chip(
          label: refreshing ? '$asyncState · refreshing' : asyncState,
          color: _asyncStateColor(asyncState, refreshing: refreshing),
        ),
      if (truncated && totalItems != null)
        _Chip(
          label: shown != null
              ? 'first ${formatCount(shown)} of ${formatCount(totalItems)}'
              : '${formatCount(totalItems)} items',
          color: theme.colorScheme.onSurfaceVariant,
          tooltip: 'Only the first items are sent to DevTools, so a large '
              'value stays cheap to send.',
        )
      else if (lossy)
        _Chip(
          label: 'trimmed',
          color: theme.colorScheme.onSurfaceVariant,
          tooltip: 'Part of this value was cut (a long text, a deep nesting '
              'or text its toString() could not break into fields).',
        ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (header.isNotEmpty) ...[
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: header,
          ),
          if (body != null) const SizedBox(height: 6),
        ],
        if (body != null) body,
      ],
    );
  }

  Widget? _body(ThemeData theme, Map<String, dynamic> data) {
    // An AsyncValue: show what it holds, not its parsed toString().
    if (asyncContent(data) case final async?) {
      if (!async.has) return null;
      final content = async.content;
      if (content is Map && isWrappedValue(Map<String, dynamic>.from(content))) {
        return _body(theme, Map<String, dynamic>.from(content));
      }
      // An error's message reads as text, not as a quoted string value.
      if (data['asyncState'] == 'error' && content is String) {
        return _text(theme, content);
      }
      return _content(theme, content);
    }
    if (data.containsKey('value')) return _content(theme, data['value']);
    if (data['items'] case final List items) return _content(theme, items);
    if (data['entries'] case final List entries) {
      return _content(theme, {
        for (final e in entries)
          if (e is Map) e['key'].toString(): e['value'],
      });
    }
    if (data['string'] case final String text) return _text(theme, text);
    // A value that is already plain fields (older payloads, fixtures).
    final rest = {
      for (final e in data.entries)
        if (!_metaKeys.contains(e.key)) e.key: e.value,
    };
    return rest.isEmpty ? null : JsonTreeView(data: rest);
  }

  Widget? _content(ThemeData theme, Object? value) {
    if (value is List) {
      if (value.isEmpty) return _scalar(theme, '[]', null);
      return _collection(theme, value.length, (n) => {
            for (var i = 0; i < n; i++) '[$i]': value[i],
          });
    }
    if (value is Map) {
      if (value.isEmpty) return _scalar(theme, '{}', null);
      final entries = value.entries.toList();
      return _collection(theme, entries.length, (n) => {
            for (final e in entries.take(n)) e.key.toString(): e.value,
          });
    }
    if (value is String) return _scalar(theme, '"$value"', value);
    return _scalar(theme, '$value', value);
  }

  /// A tree of the first [length] elements (all once "Show all" is pressed),
  /// built by [entries] for a given count.
  Widget _collection(
    ThemeData theme,
    int length,
    Map<String, dynamic> Function(int count) entries,
  ) {
    final preview = !_showAll && length > ValueView.previewCount;
    final tree = JsonTreeView(
      key: ValueKey(preview),
      data: entries(preview ? ValueView.previewCount : length),
    );
    if (!preview) return tree;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        tree,
        TextButton(
          onPressed: () => setState(() => _showAll = true),
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          child: Text(
            'Show all ${formatCount(length)}',
            style: const TextStyle(fontSize: 10),
          ),
        ),
      ],
    );
  }

  Widget _scalar(ThemeData theme, String text, Object? value) =>
      SelectableText(
        text,
        style: TextStyle(
          fontSize: 12,
          fontFamily: 'monospace',
          color: getValueColor(value, theme),
        ),
      );

  Widget _text(ThemeData theme, String text) => SelectableText(
        text,
        style: TextStyle(
          fontSize: 10,
          fontFamily: 'monospace',
          height: 1.4,
          color: theme.colorScheme.onSurface,
        ),
      );

  static Color _asyncStateColor(String state, {required bool refreshing}) {
    if (state == 'loading' || refreshing) return Colors.grey;
    if (state == 'data') return const Color(0xFF4CAF50);
    return const Color(0xFFE57373);
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.color, this.tooltip});

  final String label;
  final Color color;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 9,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
    return tooltip == null ? chip : Tooltip(message: tooltip!, child: chip);
  }
}
