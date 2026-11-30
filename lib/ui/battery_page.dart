import 'package:material_ui/material_ui.dart';

import '../protocol/pylontech.dart';
import '../services/device_service.dart';
import 'widgets.dart';

class BatteryPage extends StatelessWidget {
  const BatteryPage({super.key, required this.onOpenSettings});
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final bms = app.battery;
    final a = bms.analog;
    final view = app.batteryView;
    final t = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Marvel ML200‑25.6'),
        actions: [
          if (app.usesBms)
            IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: bms.refresh),
        ],
      ),
      body: view == null
          ? EmptyState(
              icon: Icons.battery_unknown_outlined,
              title: 'No battery data',
              message: app.usesBms
                  ? (bms.lastError ?? 'Connecting to the BMS…')
                  : 'Connect the inverter, or connect the battery\'s RS485 port for cell‑level data.',
              action: OutlinedButton(onPressed: onOpenSettings, child: const Text('Connection settings')),
            )
          : ListView(padding: const EdgeInsets.only(top: 8, bottom: 32), children: [
              if (app.usesBms && bms.state == LinkState.error)
                Card(
                  margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  color: EnergyColors.danger.withValues(alpha: 0.12),
                  child: ListTile(
                    leading: const Icon(Icons.link_off, color: EnergyColors.danger),
                    title: const Text('BMS communication problem'),
                    subtitle: Text(bms.lastError ?? ''),
                    trailing: TextButton(onPressed: app.connectBattery, child: const Text('Retry')),
                  ),
                ),
              if (bms.alarmMessages.isNotEmpty)
                Card(
                  margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  color: EnergyColors.solar.withValues(alpha: 0.14),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('BMS alarms', style: TextStyle(fontWeight: FontWeight.w600)),
                      for (final m in bms.alarmMessages) Text('• $m'),
                    ]),
                  ),
                ),
              SectionCard(
                title: 'State of charge',
                icon: Icons.battery_charging_full,
                trailing: Text(view.fromBms ? 'BMS' : 'estimated by inverter', style: t.textTheme.labelSmall),
                child: Row(children: [
                  SocRing(
                    soc: view.soc,
                    size: 130,
                    subtitle: view.current > 0.5
                        ? 'charging'
                        : view.current < -0.5
                            ? 'discharging'
                            : 'idle',
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: MetricGrid(columns: 2, [
                      Metric('Voltage', view.voltage.toStringAsFixed(2), unit: 'V'),
                      Metric('Current', view.current.toStringAsFixed(1), unit: 'A',
                          color: view.current >= 0 ? EnergyColors.battery : EnergyColors.solar),
                      Metric('Power', fmtW(view.power)),
                      if (view.remainingAh != null)
                        Metric('Remaining', view.remainingAh!.toStringAsFixed(0), unit: 'Ah'),
                      if (app.batteryHours != null)
                        Metric(view.current < 0 ? 'To empty' : 'To full', fmtHours(app.batteryHours!)),
                      if (view.remainingAh != null)
                        Metric('Energy left',
                            (view.remainingAh! * app.config.batteryNominalVoltage / 1000).toStringAsFixed(2),
                            unit: 'kWh'),
                    ]),
                  ),
                ]),
              ),
              if (a != null) ...[
                SectionCard(
                  title: 'Cells (${a.cellVoltages.length}S)',
                  icon: Icons.grid_view,
                  trailing: Text('Δ ${(a.cellDelta * 1000).round()} mV',
                      style: t.textTheme.labelMedium?.copyWith(
                          color: a.cellDelta > 0.05 ? EnergyColors.danger : EnergyColors.battery,
                          fontWeight: FontWeight.w700)),
                  child: _CellGrid(analog: a, isAlarm: bms.cellAlarm),
                ),
                SectionCard(
                  title: 'Pack',
                  icon: Icons.info_outline,
                  child: MetricGrid([
                    Metric('Capacity', a.totalAh.toStringAsFixed(0), unit: 'Ah'),
                    Metric('Cycles', '${a.cycles}'),
                    Metric('Max cell', a.maxCell.toStringAsFixed(3), unit: 'V'),
                    Metric('Min cell', a.minCell.toStringAsFixed(3), unit: 'V'),
                    for (var i = 0; i < a.temperatures.length; i++)
                      Metric(
                          a.temperatureNames != null && i < a.temperatureNames!.length
                              ? a.temperatureNames![i]
                              : (i == 0 ? 'BMS temp' : 'Temp $i'),
                          a.temperatures[i].toStringAsFixed(1),
                          unit: '°C'),
                    if (bms.info != null) ...[
                      Metric('Model', bms.info!.deviceName.isEmpty ? '—' : bms.info!.deviceName),
                      Metric('BMS version', bms.info!.softwareVersion.isEmpty ? '—' : bms.info!.softwareVersion),
                    ],
                  ]),
                ),
                if (a.chargeMos != null || a.modeLabel != null || a.soh != null)
                  SectionCard(
                    title: 'BMS state',
                    icon: Icons.toggle_on_outlined,
                    child: MetricGrid([
                      if (a.modeLabel != null) Metric('Mode', a.modeLabel!),
                      if (a.chargeMos != null)
                        Metric('Charge MOSFET', a.chargeMos! ? 'On' : 'Off',
                            color: a.chargeMos! ? EnergyColors.battery : EnergyColors.danger),
                      if (a.dischargeMos != null)
                        Metric('Discharge MOSFET', a.dischargeMos! ? 'On' : 'Off',
                            color: a.dischargeMos! ? EnergyColors.battery : EnergyColors.danger),
                      if (a.soh != null) Metric('State of health', '${a.soh}', unit: '%'),
                      if (a.designAh != null) Metric('Design capacity', a.designAh!.toStringAsFixed(0), unit: 'Ah'),
                    ]),
                  ),
                if (bms.limits != null)
                  SectionCard(
                    title: 'BMS limits (sent to inverter)',
                    icon: Icons.rule,
                    child: MetricGrid([
                      Metric('Charge voltage', bms.limits!.chargeVoltage.toStringAsFixed(2), unit: 'V'),
                      Metric('Discharge voltage', bms.limits!.dischargeVoltage.toStringAsFixed(2), unit: 'V'),
                      Metric('Charge current', bms.limits!.chargeCurrent.toStringAsFixed(0), unit: 'A'),
                      Metric('Discharge current', bms.limits!.dischargeCurrent.toStringAsFixed(0), unit: 'A'),
                      Metric('Charging', bms.limits!.chargeEnabled ? 'Allowed' : 'Blocked',
                          color: bms.limits!.chargeEnabled ? EnergyColors.battery : EnergyColors.danger),
                      Metric('Discharging', bms.limits!.dischargeEnabled ? 'Allowed' : 'Blocked',
                          color: bms.limits!.dischargeEnabled ? EnergyColors.battery : EnergyColors.danger),
                    ]),
                  ),
                SectionCard(
                  title: 'History',
                  icon: Icons.show_chart,
                  child: Column(children: [
                    LineChart(unit: '%', zeroLine: false, height: 110, series: [
                      ChartSeries('SOC %', EnergyColors.battery, [for (final h in bms.history) h.values['soc']!]),
                    ]),
                    const SizedBox(height: 16),
                    LineChart(height: 110, series: [
                      ChartSeries('Power W', EnergyColors.load, [for (final h in bms.history) h.values['power']!]),
                    ]),
                  ]),
                ),
              ] else
                SectionCard(
                  title: 'Cell‑level data',
                  icon: Icons.cable,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text(
                      'Connect the battery directly to see every cell voltage, temperatures and cycles: over Bluetooth '
                      '(protocol "BMS Meta"), or through its RS485 port with a USB‑RS485 adapter or RS485‑WiFi bridge.',
                    ),
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton(onPressed: onOpenSettings, child: const Text('Set up BMS link')),
                    ),
                  ]),
                ),
            ]),
    );
  }
}

class _CellGrid extends StatelessWidget {
  const _CellGrid({required this.analog, required this.isAlarm});
  final BmsAnalog analog;
  final bool Function(int cell) isAlarm;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final cells = analog.cellVoltages;
    return LayoutBuilder(builder: (context, c) {
      final cols = c.maxWidth > 420 ? 4 : (cells.length % 4 == 0 ? 4 : 3);
      final w = (c.maxWidth - (cols - 1) * 8) / cols;
      return Wrap(spacing: 8, runSpacing: 8, children: [
        for (var i = 0; i < cells.length; i++)
          Builder(builder: (_) {
            final v = cells[i];
            final isMax = v == analog.maxCell && analog.cellDelta > 0;
            final isMin = v == analog.minCell && analog.cellDelta > 0;
            final alarm = isAlarm(i);
            final color = alarm
                ? EnergyColors.danger
                : isMax
                    ? EnergyColors.solar
                    : isMin
                        ? EnergyColors.grid
                        : t.colorScheme.surfaceContainerHighest;
            // 2.5 V .. 3.65 V fill level
            final level = ((v - 2.5) / (3.65 - 2.5)).clamp(0.0, 1.0);
            return Container(
              width: w,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: color, width: isMax || isMin || alarm ? 2 : 1),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Cell ${i + 1}', style: t.textTheme.labelSmall),
                Text(v.toStringAsFixed(3),
                    style: t.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700, fontFeatures: const [FontFeature.tabularFigures()])),
                const SizedBox(height: 4),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: level,
                    minHeight: 5,
                    color: EnergyColors.battery,
                    backgroundColor: t.colorScheme.surfaceContainerHighest,
                  ),
                ),
              ]),
            );
          }),
      ]);
    });
  }
}
