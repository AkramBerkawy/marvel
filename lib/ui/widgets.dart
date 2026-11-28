import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../services/app_controller.dart';
import '../services/device_service.dart';

/// Provides the [AppController] to the widget tree and rebuilds dependants
/// whenever it notifies.
class AppScope extends InheritedNotifier<AppController> {
  const AppScope({super.key, required AppController controller, required super.child})
      : super(notifier: controller);

  static AppController of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;
}

class EnergyColors {
  static const solar = Color(0xFFF5A524);
  static const load = Color(0xFF7C6CF2);
  static const battery = Color(0xFF22B573);
  static const grid = Color(0xFF5B8DEF);
  static const danger = Color(0xFFE5484D);
}

String fmtW(num w) {
  final a = w.abs();
  if (a >= 10000) return '${(w / 1000).toStringAsFixed(1)} kW';
  if (a >= 1000) return '${(w / 1000).toStringAsFixed(2)} kW';
  return '${w.round()} W';
}

String fmtHours(double h) {
  if (h > 99) return '>99 h';
  final hh = h.floor();
  final mm = ((h - hh) * 60).round();
  return '${hh}h ${mm.toString().padLeft(2, '0')}m';
}

class SectionCard extends StatelessWidget {
  const SectionCard({super.key, required this.title, required this.child, this.trailing, this.icon});
  final String title;
  final Widget child;
  final Widget? trailing;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              if (icon != null) ...[
                Icon(icon, size: 18, color: t.colorScheme.primary),
                const SizedBox(width: 8),
              ],
              Expanded(child: Text(title, style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600))),
              ?trailing,
            ]),
            const SizedBox(height: 12),
            child,
          ],
        ),
      ),
    );
  }
}

class Metric {
  const Metric(this.label, this.value, {this.unit = '', this.color});
  final String label;
  final String value;
  final String unit;
  final Color? color;
}

/// Responsive grid of small label/value tiles.
class MetricGrid extends StatelessWidget {
  const MetricGrid(this.metrics, {super.key, this.columns = 3});
  final List<Metric> metrics;
  final int columns;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return LayoutBuilder(builder: (context, c) {
      final cols = c.maxWidth < 300 ? 2 : columns;
      final w = (c.maxWidth - (cols - 1) * 8) / cols;
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final m in metrics)
            Container(
              width: w,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: t.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(m.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.textTheme.labelSmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
                  const SizedBox(height: 2),
                  Text.rich(
                    TextSpan(children: [
                      TextSpan(
                          text: m.value,
                          style: t.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: m.color,
                              fontFeatures: const [FontFeature.tabularFigures()])),
                      if (m.unit.isNotEmpty)
                        TextSpan(text: ' ${m.unit}', style: t.textTheme.labelSmall),
                    ]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
        ],
      );
    });
  }
}

class LinkChip extends StatelessWidget {
  const LinkChip({super.key, required this.label, required this.service, this.onTap});
  final String label;
  final DeviceService service;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final (color, text) = switch (service.state) {
      LinkState.connected => (EnergyColors.battery, 'online'),
      LinkState.connecting => (EnergyColors.solar, 'connecting…'),
      LinkState.error => (EnergyColors.danger, 'error'),
      LinkState.disconnected => (Colors.grey, 'offline'),
    };
    return ActionChip(
      onPressed: onTap,
      avatar: Icon(Icons.circle, size: 10, color: color),
      label: Text('$label · $text'),
      visualDensity: VisualDensity.compact,
    );
  }
}

/// Big state-of-charge ring.
class SocRing extends StatelessWidget {
  const SocRing({super.key, required this.soc, this.size = 120, this.subtitle});
  final double soc;
  final double size;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final color = soc < 20
        ? EnergyColors.danger
        : soc < 40
            ? EnergyColors.solar
            : EnergyColors.battery;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _RingPainter(soc / 100, color, t.colorScheme.surfaceContainerHighest),
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('${soc.round()}%',
                style: t.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
            if (subtitle != null) Text(subtitle!, style: t.textTheme.labelSmall),
          ]),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.value, this.color, this.track);
  final double value;
  final Color color;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = size.width * 0.09;
    final rect = Offset(stroke / 2, stroke / 2) & Size(size.width - stroke, size.height - stroke);
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(rect, 0, 2 * pi, false, p..color = track);
    canvas.drawArc(rect, -pi / 2, 2 * pi * value.clamp(0, 1), false, p..color = color);
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.value != value || old.color != color;
}

class ChartSeries {
  ChartSeries(this.label, this.color, this.values);
  final String label;
  final Color color;
  final List<double> values;
}

/// Minimal multi-series line chart for the rolling history.
class LineChart extends StatelessWidget {
  const LineChart({super.key, required this.series, this.height = 140, this.unit = 'W', this.zeroLine = true});
  final List<ChartSeries> series;
  final double height;
  final String unit;
  final bool zeroLine;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final hasData = series.any((s) => s.values.length > 1);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(
        height: height,
        child: hasData
            ? CustomPaint(
                painter: _ChartPainter(series, t.colorScheme.outlineVariant,
                    t.textTheme.labelSmall!.copyWith(color: t.colorScheme.onSurfaceVariant), unit, zeroLine),
              )
            : Center(child: Text('Collecting data…', style: t.textTheme.bodySmall)),
      ),
      const SizedBox(height: 8),
      Wrap(spacing: 14, children: [
        for (final s in series)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 10, height: 3, color: s.color),
            const SizedBox(width: 5),
            Text(s.label, style: t.textTheme.labelSmall),
          ]),
      ]),
    ]);
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter(this.series, this.gridColor, this.labelStyle, this.unit, this.zeroLine);
  final List<ChartSeries> series;
  final Color gridColor;
  final TextStyle labelStyle;
  final String unit;
  final bool zeroLine;

  @override
  void paint(Canvas canvas, Size size) {
    var lo = double.infinity, hi = -double.infinity;
    var n = 0;
    for (final s in series) {
      for (final v in s.values) {
        lo = min(lo, v);
        hi = max(hi, v);
      }
      n = max(n, s.values.length);
    }
    if (zeroLine) lo = min(lo, 0);
    if (hi - lo < 1e-6) hi = lo + 1;
    final pad = (hi - lo) * 0.08;
    hi += pad;
    if (lo < 0 || !zeroLine) lo -= pad;

    const left = 40.0;
    final w = size.width - left;
    double y(double v) => size.height - (v - lo) / (hi - lo) * size.height;

    final grid = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (var i = 0; i <= 3; i++) {
      final v = lo + (hi - lo) * i / 3;
      final yy = y(v);
      canvas.drawLine(Offset(left, yy), Offset(size.width, yy), grid);
      final tp = TextPainter(
        text: TextSpan(text: _label(v, hi - lo), style: labelStyle),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: left - 4);
      tp.paint(canvas, Offset(0, (yy - tp.height / 2).clamp(0, size.height - tp.height)));
    }
    if (zeroLine && lo < 0) {
      canvas.drawLine(Offset(left, y(0)), Offset(size.width, y(0)), grid..strokeWidth = 1.5);
    }

    for (final s in series) {
      if (s.values.length < 2) continue;
      final path = Path();
      final off = n - s.values.length;
      for (var i = 0; i < s.values.length; i++) {
        final x = left + (i + off) / max(1, n - 1) * w;
        final p = Offset(x, y(s.values[i]));
        i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
      }
      canvas.drawPath(
          path,
          Paint()
            ..color = s.color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..strokeJoin = StrokeJoin.round);
    }
  }

  String _label(double v, double range) {
    if (unit == 'W' && v.abs() >= 1000) return '${(v / 1000).toStringAsFixed(1)}k';
    if (range < 3) return v.toStringAsFixed(2);
    if (range < 30) return v.toStringAsFixed(1);
    return v.round().toString();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}

/// Shown when a device has no data yet.
class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.title, required this.message, this.action});
  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 56, color: t.colorScheme.outline),
          const SizedBox(height: 12),
          Text(title, style: t.textTheme.titleMedium, textAlign: TextAlign.center),
          const SizedBox(height: 6),
          Text(message, style: t.textTheme.bodySmall, textAlign: TextAlign.center),
          if (action != null) ...[const SizedBox(height: 16), action!],
        ]),
      ),
    );
  }
}

Future<bool> confirm(BuildContext context, String title, String body) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Apply')),
      ],
    ),
  );
  return r ?? false;
}

void toast(BuildContext context, String msg, {bool error = false}) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? EnergyColors.danger : null,
      behavior: SnackBarBehavior.floating,
    ));
}
