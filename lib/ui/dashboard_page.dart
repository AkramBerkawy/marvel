import 'package:material_ui/material_ui.dart';

import '../protocol/pi30.dart';
import '../services/app_controller.dart';
import '../services/device_service.dart';
import 'widgets.dart';

class DashboardPage extends StatelessWidget {
  const DashboardPage({super.key, required this.onOpenSettings});
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final inv = app.inverter;
    final s = inv.status;
    final b = app.batteryView;
    final t = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Marvel Manager'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () {
              inv.refresh();
              if (app.usesBms) app.battery.refresh();
            },
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          await inv.refresh();
          if (app.usesBms) await app.battery.refresh();
        },
        child: ListView(
          padding: const EdgeInsets.only(top: 4, bottom: 24),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Wrap(spacing: 8, runSpacing: 4, children: [
                LinkChip(label: 'Inverter', service: inv, onTap: onOpenSettings),
                if (app.usesBms) LinkChip(label: 'Battery', service: app.battery, onTap: onOpenSettings),
                if (s != null)
                  Chip(
                    avatar: Icon(_modeIcon(inv.mode), size: 16),
                    label: Text('Mode: ${inv.mode.label}'),
                    visualDensity: VisualDensity.compact,
                  ),
              ]),
            ),
            if (inv.state == LinkState.error && inv.lastError != null)
              _ErrorBanner(message: inv.lastError!, onRetry: app.connectInverter),
            if (inv.warnings.isNotEmpty) _WarningsCard(warnings: inv.warnings),
            if (s == null)
              SizedBox(
                height: 420,
                child: EmptyState(
                  icon: Icons.solar_power_outlined,
                  title: inv.state == LinkState.connecting ? 'Connecting to inverter…' : 'No inverter data',
                  message: 'Choose how your phone reaches the Axpert VMIII Twin in Settings: '
                      'WiFi/LAN serial bridge, USB‑RS232 adapter or the inverter\'s USB port. '
                      'Use Demo mode to try the app.',
                  action: FilledButton.icon(
                    onPressed: onOpenSettings,
                    icon: const Icon(Icons.settings_input_component),
                    label: const Text('Connection settings'),
                  ),
                ),
              )
            else ...[
              SectionCard(
                title: 'Power flow',
                icon: Icons.bolt,
                child: _PowerFlow(status: s, battery: b, mode: inv.mode),
              ),
              if (b != null)
                SectionCard(
                  title: 'Battery',
                  icon: Icons.battery_charging_full,
                  trailing: Text(b.fromBms ? 'BMS' : 'via inverter', style: t.textTheme.labelSmall),
                  child: Row(children: [
                    SocRing(soc: b.soc, size: 104),
                    const SizedBox(width: 16),
                    Expanded(
                      child: MetricGrid(columns: 2, [
                        Metric('Voltage', b.voltage.toStringAsFixed(2), unit: 'V'),
                        Metric('Current', b.current.toStringAsFixed(1), unit: 'A',
                            color: b.current >= 0 ? EnergyColors.battery : EnergyColors.solar),
                        Metric('Power', fmtW(b.power)),
                        Metric(
                          b.current < -0.5 ? 'Time to empty' : 'Time to full',
                          app.batteryHours == null ? '—' : fmtHours(app.batteryHours!),
                        ),
                      ]),
                    ),
                  ]),
                ),
              SectionCard(
                title: 'Last 2 hours',
                icon: Icons.show_chart,
                child: LineChart(series: [
                  ChartSeries('Solar', EnergyColors.solar, [for (final h in inv.history) h.values['pv']!]),
                  ChartSeries('Load', EnergyColors.load, [for (final h in inv.history) h.values['load']!]),
                  ChartSeries('Battery', EnergyColors.battery, [for (final h in inv.history) h.values['battery']!]),
                ]),
              ),
              SectionCard(
                title: 'Quick control',
                icon: Icons.tune,
                child: _QuickControl(app: app),
              ),
              if (inv.lastUpdate != null)
                Center(
                  child: Text('Updated ${TimeOfDay.fromDateTime(inv.lastUpdate!).format(context)}',
                      style: t.textTheme.labelSmall),
                ),
            ],
          ],
        ),
      ),
    );
  }

  IconData _modeIcon(InverterMode m) => switch (m) {
        InverterMode.line => Icons.power,
        InverterMode.battery => Icons.battery_std,
        InverterMode.fault => Icons.error,
        InverterMode.standby || InverterMode.powerSaving => Icons.pause_circle,
        _ => Icons.info_outline,
      };
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      color: EnergyColors.danger.withValues(alpha: 0.12),
      child: ListTile(
        leading: const Icon(Icons.link_off, color: EnergyColors.danger),
        title: const Text('Inverter communication problem'),
        subtitle: Text(message),
        trailing: TextButton(onPressed: onRetry, child: const Text('Retry')),
      ),
    );
  }
}

class _WarningsCard extends StatelessWidget {
  const _WarningsCard({required this.warnings});
  final List<InverterWarning> warnings;

  @override
  Widget build(BuildContext context) {
    final fault = warnings.any((w) => w.isFault);
    final c = fault ? EnergyColors.danger : EnergyColors.solar;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      color: c.withValues(alpha: 0.12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(fault ? Icons.error : Icons.warning_amber, color: c),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(fault ? 'Inverter fault' : 'Inverter warning',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              for (final w in warnings) Text('• ${w.name}'),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _PowerFlow extends StatelessWidget {
  const _PowerFlow({required this.status, required this.battery, required this.mode});
  final InverterStatus status;
  final InverterMode mode;
  final BatteryView? battery;

  @override
  Widget build(BuildContext context) {
    final s = status;
    final gridOn = s.gridVoltage > 50;
    final batW = battery?.power ?? s.batteryPower;
    final pvW = s.pvTotalPower;

    Widget node(IconData icon, Color color, String title, String value, String sub, {double width = 104}) {
      final t = Theme.of(context);
      return SizedBox(
        width: width,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          CircleAvatar(
            radius: 24,
            backgroundColor: color.withValues(alpha: 0.15),
            child: Icon(icon, color: color),
          ),
          const SizedBox(height: 4),
          Text(value, style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
          Text(title, style: t.textTheme.labelSmall),
          if (sub.isNotEmpty)
            Text(sub, style: t.textTheme.labelSmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
        ]),
      );
    }

    final pvSub = s.hasPv2
        ? 'PV1 ${s.pv1Power} W · PV2 ${s.pv2Power} W'
        : '${s.pv1Voltage.toStringAsFixed(0)} V';

    return SizedBox(
      height: 330,
      child: Stack(children: [
        Positioned.fill(
          child: CustomPaint(
            painter: _FlowPainter(
              solar: pvW > 10,
              grid: gridOn && (mode == InverterMode.line || s.acCharging),
              load: s.outputActivePower > 5,
              batteryCharging: batW > 10,
              batteryDischarging: batW < -10,
              track: Theme.of(context).colorScheme.outlineVariant,
            ),
          ),
        ),
        Align(
          alignment: Alignment.topCenter,
          child: node(Icons.wb_sunny, EnergyColors.solar, 'Solar', fmtW(pvW), pvSub, width: 220),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: node(Icons.electrical_services, EnergyColors.grid, 'Grid',
              gridOn ? '${s.gridVoltage.toStringAsFixed(0)} V' : 'Off',
              gridOn ? '${s.gridFrequency.toStringAsFixed(1)} Hz' : ''),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: node(Icons.home, EnergyColors.load, 'Load', fmtW(s.outputActivePower), '${s.loadPercent}%'),
        ),
        Align(
          alignment: Alignment.bottomCenter,
          child: node(
            Icons.battery_charging_full,
            EnergyColors.battery,
            batW >= 0 ? 'Charging' : 'Discharging',
            fmtW(batW.abs()),
            '${(battery?.soc ?? s.batteryCapacity.toDouble()).round()}%',
            width: 220,
          ),
        ),
        Center(
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primaryContainer,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.memory, color: Theme.of(context).colorScheme.onPrimaryContainer),
              Text('${s.heatSinkTemp}°C', style: Theme.of(context).textTheme.labelSmall),
            ]),
          ),
        ),
      ]),
    );
  }
}

class _FlowPainter extends CustomPainter {
  _FlowPainter({
    required this.solar,
    required this.grid,
    required this.load,
    required this.batteryCharging,
    required this.batteryDischarging,
    required this.track,
  });
  final bool solar, grid, load, batteryCharging, batteryDischarging;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final top = Offset(c.dx, 52);
    final bottom = Offset(c.dx, size.height - 52);
    final left = Offset(52, c.dy - 22);
    final right = Offset(size.width - 52, c.dy - 22);

    void line(Offset a, Offset b, bool active, Color color, {bool reverse = false}) {
      final p = Paint()
        ..strokeWidth = active ? 3 : 2
        ..color = active ? color : track
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(a, b, p);
      if (active) {
        final from = reverse ? b : a;
        final to = reverse ? a : b;
        final m = Offset.lerp(from, to, 0.55)!;
        final d = (to - from) / (to - from).distance;
        final n = Offset(-d.dy, d.dx);
        final path = Path()
          ..moveTo(m.dx + d.dx * 7, m.dy + d.dy * 7)
          ..lineTo(m.dx - d.dx * 5 + n.dx * 6, m.dy - d.dy * 5 + n.dy * 6)
          ..lineTo(m.dx - d.dx * 5 - n.dx * 6, m.dy - d.dy * 5 - n.dy * 6)
          ..close();
        canvas.drawPath(path, Paint()..color = color);
      }
    }

    line(Offset(c.dx, top.dy + 60), Offset(c.dx, c.dy - 26), solar, EnergyColors.solar);
    line(Offset(left.dx + 50, c.dy), Offset(c.dx - 26, c.dy), grid, EnergyColors.grid);
    line(Offset(c.dx + 26, c.dy), Offset(right.dx - 50, c.dy), load, EnergyColors.load);
    line(Offset(c.dx, c.dy + 26), Offset(c.dx, bottom.dy - 50), batteryCharging || batteryDischarging,
        EnergyColors.battery,
        reverse: batteryDischarging);
  }

  @override
  bool shouldRepaint(_FlowPainter o) =>
      o.solar != solar || o.grid != grid || o.load != load ||
      o.batteryCharging != batteryCharging || o.batteryDischarging != batteryDischarging;
}

class _QuickControl extends StatelessWidget {
  const _QuickControl({required this.app});
  final AppController app;

  @override
  Widget build(BuildContext context) {
    final st = app.inverter.settings;
    if (st == null) return const Text('Reading inverter settings…');
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('Output source priority', style: Theme.of(context).textTheme.labelMedium),
      const SizedBox(height: 6),
      SegmentedButton<int>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: 0, label: Text('Utility'), icon: Icon(Icons.power)),
          ButtonSegment(value: 1, label: Text('Solar'), icon: Icon(Icons.wb_sunny)),
          ButtonSegment(value: 2, label: Text('SBU'), icon: Icon(Icons.battery_std)),
        ],
        selected: {st.outputSourcePriority},
        onSelectionChanged: (v) async {
          final value = v.first;
          if (!await confirm(context, 'Output priority',
              'Set output source priority to "${outputPriorityLabels[value]}"?')) {
            return;
          }
          final r = await app.inverter.set(Pi30Commands.outputPriority(value));
          if (context.mounted) toast(context, r.message, error: !r.ok);
        },
      ),
      const SizedBox(height: 14),
      Text('Charger source priority', style: Theme.of(context).textTheme.labelMedium),
      const SizedBox(height: 6),
      SegmentedButton<int>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: 0, label: Text('Utility')),
          ButtonSegment(value: 1, label: Text('Solar')),
          ButtonSegment(value: 2, label: Text('Sol+Util')),
          ButtonSegment(value: 3, label: Text('Solar only')),
        ],
        selected: {st.chargerSourcePriority.clamp(0, 3)},
        onSelectionChanged: (v) async {
          final value = v.first;
          if (!await confirm(context, 'Charger priority',
              'Set charger source priority to "${chargerPriorityLabels[value]}"?')) {
            return;
          }
          final r = await app.inverter.set(Pi30Commands.chargerPriority(value));
          if (context.mounted) toast(context, r.message, error: !r.ok);
        },
      ),
    ]);
  }
}
