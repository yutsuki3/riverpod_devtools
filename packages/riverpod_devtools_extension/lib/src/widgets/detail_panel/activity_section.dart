import 'package:flutter/material.dart';

import '../../utils/provider_stats.dart';

/// Warning accent for a hot or slow provider, adapted per brightness.
Color activityWarnColor(ThemeData theme) => theme.brightness == Brightness.dark
    ? const Color(0xFFFFB74D)
    : const Color(0xFFE65100);

/// How busy one provider is: a sparkline of its recent updates, its update
/// count and rate, how long its async loads take, and how often it was
/// disposed and re-created. Hot and slow values are flagged with the same
/// thresholds the provider list and `get_provider_stats` use.
class ActivitySection extends StatelessWidget {
  const ActivitySection({super.key, required this.stats});

  final ProviderStats stats;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final warn = activityWarnColor(theme);
    final muted = theme.colorScheme.onSurfaceVariant;
    final maxBucket = stats.updateBuckets.fold<int>(0, (a, b) => a > b ? a : b);

    final rows = <Widget>[
      _row(
        theme,
        icon: Icons.bolt,
        flagged: stats.isHighFrequency,
        tooltip: 'Flagged above ${kHighFrequencyThreshold.toInt()} '
            'updates/s over the last ${kRecentUpdateWindow.inSeconds}s.',
        children: [
          SizedBox(
            width: 72,
            height: 18,
            child: CustomPaint(
              painter: SparklinePainter(
                buckets: stats.updateBuckets,
                maxBucket: maxBucket,
                color: stats.isHighFrequency ? warn : theme.colorScheme.primary,
                baseline: theme.colorScheme.outline.withValues(alpha: 0.25),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              '${stats.totalUpdateCount} '
              '${stats.totalUpdateCount == 1 ? 'update' : 'updates'}'
              '${stats.updatesPerSecond > 0 ? ' · ${_formatRate(stats.updatesPerSecond)}/s now' : ''}',
              style: _text(theme, flagged: stats.isHighFrequency, warn: warn),
            ),
          ),
        ],
      ),
      if (stats.loadSampleCount > 0)
        _row(
          theme,
          icon: Icons.hourglass_bottom,
          flagged: stats.isSlowLoading,
          tooltip: 'Time from loading to data or error. Flagged above '
              '${formatActivityDuration(kSlowLoadThreshold)}.',
          children: [
            Flexible(
              child: Text(
                stats.loadSampleCount == 1
                    ? 'load ${formatActivityDuration(stats.avgLoadDuration!)}'
                    : 'load avg ${formatActivityDuration(stats.avgLoadDuration!)}'
                        ' · ${formatActivityDuration(stats.minLoadDuration!)}–'
                        '${formatActivityDuration(stats.maxLoadDuration!)}'
                        ' · ${stats.loadSampleCount} loads',
                style: _text(theme, flagged: stats.isSlowLoading, warn: warn),
              ),
            ),
          ],
        ),
      if (stats.churnCount > 0)
        _row(
          theme,
          icon: Icons.autorenew,
          flagged: false,
          tooltip: 'Disposed and created again. Many re-creations can mean '
              'nothing keeps an autoDispose provider alive.',
          children: [
            Text(
              're-created ${stats.churnCount}×',
              style: _text(theme, flagged: false, warn: warn),
            ),
          ],
        ),
    ];

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: muted.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const SizedBox(height: 4),
            rows[i],
          ],
        ],
      ),
    );
  }

  Widget _row(
    ThemeData theme, {
    required IconData icon,
    required bool flagged,
    required String tooltip,
    required List<Widget> children,
  }) {
    final color = flagged
        ? activityWarnColor(theme)
        : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6);
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 400),
      child: Row(
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 6),
          ...children,
        ],
      ),
    );
  }

  TextStyle _text(ThemeData theme, {required bool flagged, required Color warn}) =>
      TextStyle(
        fontSize: 10.5,
        fontFamily: 'monospace',
        fontWeight: flagged ? FontWeight.w700 : FontWeight.w500,
        color: flagged ? warn : theme.colorScheme.onSurface,
      );
}

String _formatRate(double rate) =>
    rate >= 10 ? rate.toStringAsFixed(0) : rate.toStringAsFixed(1);

/// `850ms`, `1.2s`.
String formatActivityDuration(Duration d) {
  if (d.inMilliseconds < 1000) return '${d.inMilliseconds}ms';
  return '${(d.inMilliseconds / 1000).toStringAsFixed(1)}s';
}

/// Mini bar chart of recent update counts, oldest to newest, with bar
/// heights relative to [maxBucket].
class SparklinePainter extends CustomPainter {
  final List<int> buckets;
  final int maxBucket;
  final Color color;
  final Color baseline;

  SparklinePainter({
    required this.buckets,
    required this.maxBucket,
    required this.color,
    required this.baseline,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // A baseline so an idle provider still shows a flat line.
    canvas.drawLine(
      Offset(0, size.height - 0.5),
      Offset(size.width, size.height - 0.5),
      Paint()
        ..color = baseline
        ..strokeWidth = 1,
    );
    if (buckets.isEmpty || maxBucket <= 0) return;

    final barPaint = Paint()..color = color;
    final slot = size.width / buckets.length;
    final barWidth = slot * 0.7;
    for (var i = 0; i < buckets.length; i++) {
      if (buckets[i] <= 0) continue;
      final h = (buckets[i] / maxBucket).clamp(0.0, 1.0) * (size.height - 1);
      final x = i * slot + (slot - barWidth) / 2;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, size.height - h, barWidth, h),
          const Radius.circular(0.5),
        ),
        barPaint,
      );
    }
  }

  @override
  bool shouldRepaint(SparklinePainter old) =>
      old.maxBucket != maxBucket ||
      old.color != color ||
      !_listEq(old.buckets, buckets);

  static bool _listEq(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
