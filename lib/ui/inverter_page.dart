import 'package:material_ui/material_ui.dart';

import '../protocol/pi30.dart';
import '../services/inverter_service.dart';
import 'console_page.dart';
import 'widgets.dart';

class InverterPage extends StatelessWidget {
  const InverterPage({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final inv = app.inverter;
    final s = inv.status;
    final st = inv.settings;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Axpert VMIII Twin'),
        actions: [
          IconButton(
            tooltip: 'Command console',
            icon: const Icon(Icons.terminal),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => ConsolePage(controller: app)),
            ),
          ),
        ],
      ),
      body: s == null
          ? const EmptyState(
              icon: Icons.solar_power_outlined,
              title: 'Inverter not connected',
              message: 'Connect the inverter from the Settings tab.',
            )
          : RefreshIndicator(
              onRefresh: inv.refresh,
              child: ListView(padding: const EdgeInsets.only(top: 8, bottom: 32), children: [
                SectionCard(
                  title: 'Solar input',
                  icon: Icons.wb_sunny_outlined,
                  child: MetricGrid([
                    Metric('PV1 voltage', s.pv1Voltage.toStringAsFixed(1), unit: 'V'),
                    Metric('PV1 current', s.pv1Current.toStringAsFixed(1), unit: 'A'),
                    Metric('PV1 power', '${s.pv1Power}', unit: 'W', color: EnergyColors.solar),
                    if (s.hasPv2) ...[
                      Metric('PV2 voltage', s.pv2Voltage.toStringAsFixed(1), unit: 'V'),
                      Metric('PV2 current', s.pv2Current.toStringAsFixed(1), unit: 'A'),
                      Metric('PV2 power', '${s.pv2Power}', unit: 'W', color: EnergyColors.solar),
                    ],
                    Metric('Total PV', fmtW(s.pvTotalPower), color: EnergyColors.solar),
                    Metric('SCC charging', s.sccCharging ? 'Yes' : 'No'),
                    Metric('Float stage', s.floatCharging ? 'Yes' : 'No'),
                  ]),
                ),
                SectionCard(
                  title: 'Grid & output',
                  icon: Icons.electrical_services,
                  child: MetricGrid([
                    Metric('Grid voltage', s.gridVoltage.toStringAsFixed(1), unit: 'V'),
                    Metric('Grid frequency', s.gridFrequency.toStringAsFixed(1), unit: 'Hz'),
                    Metric('AC charging', s.acCharging ? 'Yes' : 'No'),
                    Metric('Output voltage', s.outputVoltage.toStringAsFixed(1), unit: 'V'),
                    Metric('Output frequency', s.outputFrequency.toStringAsFixed(1), unit: 'Hz'),
                    Metric('Load', '${s.loadPercent}', unit: '%'),
                    Metric('Active power', '${s.outputActivePower}', unit: 'W', color: EnergyColors.load),
                    Metric('Apparent power', '${s.outputApparentPower}', unit: 'VA'),
                    Metric('Mode', inv.mode.label),
                  ]),
                ),
                SectionCard(
                  title: 'Battery (inverter side)',
                  icon: Icons.battery_std,
                  child: MetricGrid([
                    Metric('Voltage', s.batteryVoltage.toStringAsFixed(2), unit: 'V'),
                    Metric('SCC voltage', s.sccBatteryVoltage.toStringAsFixed(2), unit: 'V'),
                    Metric('Capacity', '${s.batteryCapacity}', unit: '%'),
                    Metric('Charge current', '${s.batteryChargeCurrent}', unit: 'A', color: EnergyColors.battery),
                    Metric('Discharge current', '${s.batteryDischargeCurrent}', unit: 'A'),
                    Metric('Power', fmtW(s.batteryPower)),
                  ]),
                ),
                SectionCard(
                  title: 'System',
                  icon: Icons.memory,
                  child: MetricGrid([
                    Metric('Heat sink', '${s.heatSinkTemp}', unit: '°C'),
                    Metric('Bus voltage', '${s.busVoltage}', unit: 'V'),
                    Metric('Protocol', inv.protocolId ?? '—'),
                    Metric('Serial no.', inv.serialNumber ?? '—'),
                    Metric('Firmware', inv.firmware ?? '—'),
                    Metric('Firmware 2', inv.firmware2 ?? '—'),
                    if (st != null) ...[
                      Metric('Rating', fmtW(st.outputRatingActivePower)),
                      Metric('Battery rating', st.batteryRatingVoltage.toStringAsFixed(1), unit: 'V'),
                      Metric('Machine type', switch (st.machineType) {
                        '00' => 'Grid tie',
                        '01' => 'Off grid',
                        '10' => 'Hybrid',
                        _ => st.machineType,
                      }),
                    ],
                  ]),
                ),
                if (st != null) _SettingsSection(inv: inv, st: st),
              ]),
            ),
    );
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({required this.inv, required this.st});
  final InverterService inv;
  final InverterSettings st;

  Future<void> _apply(BuildContext context, String title, String desc, String cmd) async {
    if (!await confirm(context, title, '$desc\n\nCommand: $cmd')) return;
    final r = await inv.set(cmd);
    if (context.mounted) toast(context, r.message, error: !r.ok);
  }

  @override
  Widget build(BuildContext context) {
    final is48 = st.batteryRatingVoltage >= 40;
    final chargeOpts = inv.chargeCurrentOptions.isNotEmpty
        ? inv.chargeCurrentOptions
        : const [10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120];
    final utilOpts = inv.utilityChargeCurrentOptions.isNotEmpty
        ? inv.utilityChargeCurrentOptions
        : const [2, 10, 20, 30, 40, 50, 60];
    final threeDigit = chargeOpts.any((v) => v >= 100);

    return Column(children: [
      SectionCard(
        title: 'Priorities',
        icon: Icons.swap_calls,
        child: Column(children: [
          _ChoiceTile(
            title: 'Output source priority',
            value: st.outputSourcePriority,
            options: {for (var i = 0; i < outputPriorityLabels.length; i++) i: outputPriorityLabels[i]},
            onChanged: (v) => _apply(context, 'Output source priority', outputPriorityLabels[v],
                Pi30Commands.outputPriority(v)),
          ),
          _ChoiceTile(
            title: 'Charger source priority',
            value: st.chargerSourcePriority,
            options: {for (var i = 0; i < chargerPriorityLabels.length; i++) i: chargerPriorityLabels[i]},
            onChanged: (v) => _apply(context, 'Charger source priority', chargerPriorityLabels[v],
                Pi30Commands.chargerPriority(v)),
          ),
          _ChoiceTile(
            title: 'AC input range',
            value: st.inputVoltageRange,
            options: {for (var i = 0; i < inputRangeLabels.length; i++) i: inputRangeLabels[i]},
            onChanged: (v) =>
                _apply(context, 'AC input range', inputRangeLabels[v], Pi30Commands.inputRange(v)),
          ),
        ]),
      ),
      SectionCard(
        title: 'Charging',
        icon: Icons.ev_station,
        child: Column(children: [
          _ChoiceTile(
            title: 'Max charging current (solar + grid)',
            value: st.maxChargeCurrent,
            options: {for (final v in chargeOpts) v: '$v A'},
            onChanged: (v) => _apply(context, 'Max charging current', '$v A',
                Pi30Commands.maxChargeCurrent(v, threeDigit: threeDigit)),
          ),
          _ChoiceTile(
            title: 'Max utility (grid) charging current',
            value: st.maxAcChargeCurrent,
            options: {for (final v in utilOpts) v: '$v A'},
            onChanged: (v) => _apply(context, 'Max utility charging current', '$v A',
                Pi30Commands.maxUtilityChargeCurrent(v, threeDigit: utilOpts.any((x) => x >= 100) || threeDigit)),
          ),
          _ChoiceTile(
            title: 'Battery type',
            value: st.batteryType,
            options: batteryTypeLabels,
            onChanged: (v) =>
                _apply(context, 'Battery type', batteryTypeLabels[v]!, Pi30Commands.batteryType(v)),
          ),
        ]),
      ),
      SectionCard(
        title: 'Battery voltages',
        icon: Icons.battery_alert,
        trailing: TextButton(
          onPressed: () => _applyLfpPreset(context, is48),
          child: const Text('LiFePO4 preset'),
        ),
        child: Column(children: [
          if (st.batteryType != 2)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                'Voltages can only be changed when battery type is "User".',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          _VoltageTile(
            title: 'Bulk / CV charging voltage',
            value: st.batteryBulkVoltage,
            min: is48 ? 48 : 24,
            max: is48 ? 58.4 : 29.2,
            onSet: (v) => _apply(context, 'Bulk voltage', '${v.toStringAsFixed(1)} V', Pi30Commands.bulkVoltage(v)),
          ),
          _VoltageTile(
            title: 'Float charging voltage',
            value: st.batteryFloatVoltage,
            min: is48 ? 48 : 24,
            max: is48 ? 58.4 : 29.2,
            onSet: (v) =>
                _apply(context, 'Float voltage', '${v.toStringAsFixed(1)} V', Pi30Commands.floatVoltage(v)),
          ),
          _VoltageTile(
            title: 'Low DC cut-off voltage',
            value: st.batteryUnderVoltage,
            min: is48 ? 40 : 20,
            max: is48 ? 54 : 27,
            onSet: (v) =>
                _apply(context, 'Cut-off voltage', '${v.toStringAsFixed(1)} V', Pi30Commands.cutoffVoltage(v)),
          ),
          _VoltageTile(
            title: 'Back to grid (re-charge) voltage',
            value: st.batteryRechargeVoltage,
            min: is48 ? 44 : 22,
            max: is48 ? 54 : 27,
            onSet: (v) => _apply(
                context, 'Back to grid voltage', '${v.toStringAsFixed(1)} V', Pi30Commands.backToGridVoltage(v)),
          ),
          if (st.hasRedischarge)
            _VoltageTile(
              title: 'Back to battery (re-discharge) voltage',
              subtitle: '0 = battery fully charged',
              value: st.batteryRedischargeVoltage,
              min: 0,
              max: is48 ? 58 : 29,
              onSet: (v) => _apply(context, 'Back to battery voltage', '${v.toStringAsFixed(1)} V',
                  Pi30Commands.backToBatteryVoltage(v)),
            ),
        ]),
      ),
      if (inv.flags.isNotEmpty)
        SectionCard(
          title: 'Options',
          icon: Icons.toggle_on_outlined,
          child: Column(children: [
            for (final e in inv.flags.entries)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(flagLabels[e.key] ?? e.key),
                value: e.value,
                onChanged: (v) => _apply(context, flagLabels[e.key] ?? e.key, v ? 'Enable' : 'Disable',
                    Pi30Commands.flag(e.key, v)),
              ),
          ]),
        ),
    ]);
  }

  /// 8S (24 V) or 16S (48 V) LiFePO4 defaults – suitable for the Marvel
  /// ML200-25.6 (8S, 25.6 V nominal). Always check your battery manual.
  Future<void> _applyLfpPreset(BuildContext context, bool is48) async {
    final k = is48 ? 2.0 : 1.0;
    final cmds = [
      if (st.batteryType != 2) Pi30Commands.batteryType(2),
      Pi30Commands.bulkVoltage(28.4 * k),
      Pi30Commands.floatVoltage(27.2 * k),
      Pi30Commands.cutoffVoltage(24.0 * k),
      Pi30Commands.backToGridVoltage(25.0 * k),
      Pi30Commands.backToBatteryVoltage(27.0 * k),
    ];
    final ok = await confirm(
      context,
      'Apply LiFePO4 ${is48 ? '16S' : '8S'} preset?',
      'Battery type: User\n'
          'Bulk (CV): ${(28.4 * k).toStringAsFixed(1)} V\n'
          'Float: ${(27.2 * k).toStringAsFixed(1)} V\n'
          'Cut-off: ${(24.0 * k).toStringAsFixed(1)} V\n'
          'Back to grid: ${(25.0 * k).toStringAsFixed(1)} V\n'
          'Back to battery: ${(27.0 * k).toStringAsFixed(1)} V\n\n'
          'Check these against your battery manual before applying.',
    );
    if (!ok) return;
    final failed = <String>[];
    for (final c in cmds) {
      final r = await inv.set(c);
      if (!r.ok) failed.add(c);
    }
    if (context.mounted) {
      toast(context, failed.isEmpty ? 'Preset applied' : 'Rejected: ${failed.join(', ')}',
          error: failed.isNotEmpty);
    }
  }
}

class _ChoiceTile extends StatelessWidget {
  const _ChoiceTile({required this.title, required this.value, required this.options, required this.onChanged});
  final String title;
  final int value;
  final Map<int, String> options;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title),
      subtitle: Text(options[value] ?? 'Value $value'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () async {
        final v = await showModalBottomSheet<int>(
          context: context,
          showDragHandle: true,
          isScrollControlled: true,
          builder: (c) => SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * 0.7),
              child: ListView(shrinkWrap: true, children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                  child: Text(title, style: Theme.of(c).textTheme.titleMedium),
                ),
                RadioGroup<int>(
                  groupValue: value,
                  onChanged: (x) => Navigator.pop(c, x),
                  child: Column(children: [
                    for (final e in options.entries)
                      RadioListTile<int>(value: e.key, title: Text(e.value)),
                  ]),
                ),
              ]),
            ),
          ),
        );
        if (v != null && v != value) onChanged(v);
      },
    );
  }
}

class _VoltageTile extends StatelessWidget {
  const _VoltageTile({
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    required this.onSet,
    this.subtitle,
  });
  final String title;
  final String? subtitle;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onSet;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title),
      subtitle: Text('${value.toStringAsFixed(1)} V${subtitle == null ? '' : ' · $subtitle'}'),
      trailing: const Icon(Icons.edit_outlined),
      onTap: () async {
        var v = value.clamp(min, max).toDouble();
        final r = await showDialog<double>(
          context: context,
          builder: (c) => StatefulBuilder(
            builder: (c, set) => AlertDialog(
              title: Text(title),
              content: Column(mainAxisSize: MainAxisSize.min, children: [
                Text('${v.toStringAsFixed(1)} V', style: Theme.of(c).textTheme.headlineMedium),
                Row(children: [
                  IconButton(
                    onPressed: () => set(() => v = (v - 0.1).clamp(min, max)),
                    icon: const Icon(Icons.remove),
                  ),
                  Expanded(
                    child: Slider(
                      value: v,
                      min: min,
                      max: max,
                      divisions: ((max - min) * 10).round(),
                      onChanged: (x) => set(() => v = x),
                    ),
                  ),
                  IconButton(
                    onPressed: () => set(() => v = (v + 0.1).clamp(min, max)),
                    icon: const Icon(Icons.add),
                  ),
                ]),
              ]),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
                FilledButton(
                    onPressed: () => Navigator.pop(c, double.parse(v.toStringAsFixed(1))),
                    child: const Text('Set')),
              ],
            ),
          ),
        );
        if (r != null) onSet(r);
      },
    );
  }
}
