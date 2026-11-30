import 'package:material_ui/material_ui.dart';

import '../services/battery_service.dart';
import '../services/config.dart';
import '../transport/ble_transport.dart';
import '../services/device_service.dart';
import '../transport/usb_transport.dart';
import 'eybond_diag_page.dart';
import 'widgets.dart';
import 'wifi_probe_page.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late AppConfig _c;
  bool _loaded = false;
  bool _scanning = false;
  int _editorRev = 0;

  Future<void> _findOnWifi() async {
    final sel = await Navigator.push<ProbeSelection>(
      context,
      MaterialPageRoute(builder: (_) => const WifiProbePage()),
    );
    if (sel == null || !mounted) return;
    if (sel.inverter) {
      setState(() {
        _c.inverter
          ..type = LinkType.tcp
          ..host = sel.host
          ..port = sel.port;
        _editorRev++;
      });
      await _saveAndConnect();
      return;
    }
    setState(() {
      _c.batterySource = BatterySource.bms;
      _c.battery
        ..type = LinkType.tcp
        ..host = sel.host
        ..port = sel.port;
      if (sel.bmsAddress != null) _c.bmsAddress = sel.bmsAddress!;
      if (sel.xd) {
        _c.bmsProtocol = BmsProtocol.xd;
      } else if (sel.protocolVersion != null) {
        _c.bmsProtocol = BmsProtocol.pylontech;
        _c.bmsProtocolVersion = sel.protocolVersion!;
      }
      _editorRev++;
    });
    await _saveAndConnect();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      final src = AppScope.of(context).config;
      _c = AppConfig(
        inverter: LinkConfig.fromJson(src.inverter.toJson(), defaultBaud: 2400),
        battery: LinkConfig.fromJson(src.battery.toJson(), defaultBaud: 9600),
        batterySource: src.batterySource,
        bmsProtocol: src.bmsProtocol,
        bmsAddress: src.bmsAddress,
        bmsProtocolVersion: src.bmsProtocolVersion,
        pollSeconds: src.pollSeconds,
        batteryCapacityAh: src.batteryCapacityAh,
        batteryNominalVoltage: src.batteryNominalVoltage,
        autoConnect: src.autoConnect,
      );
      _loaded = true;
    }
  }

  Future<void> _saveAndConnect() async {
    final app = AppScope.of(context);
    await app.saveConfig(_c);
    await app.connectAll();
    if (mounted) {
      final ok =
          app.inverter.isConnected && (!app.usesBms || app.battery.isConnected);
      toast(
        context,
        ok ? 'Connected' : 'Saved – check connection status',
        error: !ok,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final t = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Connections & settings')),
      body: ListView(
        padding: const EdgeInsets.only(top: 8, bottom: 24),
        children: [
          SectionCard(
            title: 'Inverter – Axpert VMIII Twin',
            icon: Icons.solar_power,
            trailing: _StatusDot(app.inverter),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _LinkEditor(
                  key: ValueKey('inv-$_editorRev'),
                  config: _c.inverter,
                  types: const [
                    LinkType.demo,
                    LinkType.eybond,
                    LinkType.tcp,
                    LinkType.usbSerial,
                    LinkType.usbHid,
                  ],
                  help: const {
                    LinkType.eybond:
                        'Join the inverter\'s WiFi first (network "E5000…", password 12345678), then Save & connect '
                        'or "Test inverter WiFi". The module dials back to the phone; this can take up to a minute. '
                        'If the module is on your home WiFi, join that and enter the module\'s IP.',
                    LinkType.tcp:
                        'A WiFi‑RS232 bridge (e.g. Elfin EW11) on the inverter RS232 port at 2400 baud 8N1, TCP server mode.',
                    LinkType.usbSerial: 'USB‑RS232 adapter (CH340/CP2102/FTDI/PL2303) + OTG cable into the inverter RS232 (RJ45) port.',
                    LinkType.usbHid: 'USB OTG cable from the phone directly to the inverter\'s USB‑B port.',
                    LinkType.demo: 'Simulated inverter – no hardware needed.',
                  },
                  onChanged: () => setState(() {}),
                ),
                const SizedBox(height: 8),
                if (_c.inverter.type == LinkType.eybond)
                  OutlinedButton.icon(
                    onPressed: () async {
                      // Use the module IP typed in the form, even if not saved yet.
                      await Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => EybondDiagPage(app: app, moduleHost: _c.inverter.eybondHost),
                        ),
                      );
                    },
                    icon: const Icon(Icons.troubleshoot),
                    label: const Text('Test inverter WiFi'),
                  )
                else
                  OutlinedButton.icon(
                    onPressed: _findOnWifi,
                    icon: const Icon(Icons.wifi_find),
                    label: const Text('Find inverter on WiFi'),
                  ),
              ],
            ),
          ),
          SectionCard(
            title: 'Battery – Marvel ML200‑25.6‑W01',
            icon: Icons.battery_full,
            trailing: app.usesBms ? _StatusDot(app.battery) : null,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                RadioGroup<BatterySource>(
                  groupValue: _c.batterySource,
                  onChanged: (v) => setState(() => _c.batterySource = v!),
                  child: Column(
                    children: [
                      for (final s in BatterySource.values)
                        RadioListTile<BatterySource>(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          value: s,
                          title: Text(s.label),
                        ),
                    ],
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _findOnWifi,
                  icon: const Icon(Icons.wifi_find),
                  label: const Text('Find devices on WiFi'),
                ),
                if (_c.batterySource == BatterySource.bms) ...[
                  const Divider(),
                  DropdownButtonFormField<BmsProtocol>(
                    key: ValueKey('proto-$_editorRev'),
                    initialValue: _c.bmsProtocol,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'BMS protocol',
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      for (final p in BmsProtocol.values)
                        DropdownMenuItem(
                          value: p,
                          child: Text(p.label, overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (v) => setState(() {
                      _c.bmsProtocol = v!;
                      // Sensible defaults per protocol.
                      _c.bmsAddress = v == BmsProtocol.xd ? 1 : 2;
                      if (v == BmsProtocol.xd &&
                          _c.battery.type == LinkType.usbSerial) {
                        _c.battery.type = LinkType.ble;
                      }
                      _editorRev++;
                    }),
                  ),
                  const SizedBox(height: 12),
                  _LinkEditor(
                    key: ValueKey('bms-$_editorRev'),
                    config: _c.battery,
                    types: const [
                      LinkType.demo,
                      LinkType.ble,
                      LinkType.tcp,
                      LinkType.usbSerial,
                    ],
                    help: const {
                      LinkType.ble:
                          'Direct Bluetooth link, the same one the BMS Meta app uses (device name "XDZN…"). '
                          'Choose protocol "BMS Meta".',
                      LinkType.tcp:
                          'An RS485‑WiFi bridge (e.g. Elfin EW11) on the battery RS485 port at 9600 baud. '
                          'The ML200‑25.6‑W01 itself has no WiFi; use "Find devices on WiFi" to test a bridge.',
                      LinkType.usbSerial: 'USB‑RS485 adapter + OTG cable into the battery RS485 port (A/B pins).',
                      LinkType.demo: 'Simulated BMS – no hardware needed.',
                    },
                    onChanged: () => setState(() {}),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: _NumberField(
                          key: ValueKey('adr-$_editorRev'),
                          label: 'BMS address (ADR)',
                          value: _c.bmsAddress,
                          onChanged: (v) => _c.bmsAddress = v,
                        ),
                      ),
                      const SizedBox(width: 12),
                      if (_c.bmsProtocol == BmsProtocol.pylontech)
                        Expanded(
                          child: DropdownButtonFormField<int>(
                            key: ValueKey('ver-$_editorRev'),
                            initialValue: _c.bmsProtocolVersion,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Protocol ver.',
                              border: OutlineInputBorder(),
                            ),
                            items: const [
                              DropdownMenuItem(
                                value: 0x20,
                                child: Text('v2.0'),
                              ),
                              DropdownMenuItem(
                                value: 0x25,
                                child: Text('v3.5'),
                              ),
                              DropdownMenuItem(
                                value: 0x21,
                                child: Text('v2.1'),
                              ),
                            ],
                            onChanged: (v) => _c.bmsProtocolVersion = v ?? 0x20,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: !app.battery.isConnected || _scanning
                          ? null
                          : () async {
                              setState(() => _scanning = true);
                              final found = await app.battery.scan();
                              if (!mounted) return;
                              setState(() {
                                _scanning = false;
                                if (found.isNotEmpty) {
                                  _c.bmsAddress = found.first;
                                }
                              });
                              toast(
                                this.context,
                                found.isEmpty
                                    ? 'No BMS answered (0–16)'
                                    : 'BMS found at address ${found.join(', ')}',
                              );
                            },
                      icon: _scanning
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.search),
                      label: const Text('Scan for BMS address'),
                    ),
                  ),
                ],
                const Divider(),
                Row(
                  children: [
                    Expanded(
                      child: _NumberField(
                        label: 'Capacity (Ah)',
                        value: _c.batteryCapacityAh.round(),
                        onChanged: (v) => _c.batteryCapacityAh = v.toDouble(),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextFormField(
                        initialValue: _c.batteryNominalVoltage.toString(),
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Nominal voltage',
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (s) => _c.batteryNominalVoltage =
                            double.tryParse(s) ?? 25.6,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          SectionCard(
            title: 'App',
            icon: Icons.settings,
            child: Column(
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Refresh every'),
                  trailing: DropdownButton<int>(
                    value: _c.pollSeconds,
                    items: [
                      for (final s in const [2, 5, 10, 30, 60])
                        DropdownMenuItem(value: s, child: Text('$s s')),
                    ],
                    onChanged: (v) => setState(() => _c.pollSeconds = v ?? 5),
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Connect automatically on start'),
                  value: _c.autoConnect,
                  onChanged: (v) => setState(() => _c.autoConnect = v),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              'Tip: the inverter\'s own WiFi stick (SmartESS / WatchPower) talks only to the cloud. '
              'For direct local control use one of the links above.',
              style: t.textTheme.bodySmall,
            ),
          ),
        ],
      ),
      persistentFooterButtons: [
        OutlinedButton.icon(
          onPressed: app.disconnectAll,
          icon: const Icon(Icons.link_off),
          label: const Text('Disconnect'),
        ),
        FilledButton.icon(
          onPressed: _saveAndConnect,
          icon: const Icon(Icons.link),
          label: const Text('Save & connect'),
        ),
      ],
    );
  }
}

class _StatusDot extends StatelessWidget {
  const _StatusDot(this.s);
  final DeviceService s;

  @override
  Widget build(BuildContext context) {
    final (c, txt) = switch (s.state) {
      LinkState.connected => (EnergyColors.battery, 'online'),
      LinkState.connecting => (EnergyColors.solar, 'connecting'),
      LinkState.error => (EnergyColors.danger, 'error'),
      LinkState.disconnected => (Colors.grey, 'offline'),
    };
    return Tooltip(
      message: s.lastError ?? txt,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.circle, size: 10, color: c),
          const SizedBox(width: 4),
          Text(txt, style: Theme.of(context).textTheme.labelSmall),
        ],
      ),
    );
  }
}

class _LinkEditor extends StatefulWidget {
  const _LinkEditor({
    super.key,
    required this.config,
    required this.types,
    required this.help,
    required this.onChanged,
  });
  final LinkConfig config;
  final List<LinkType> types;
  final Map<LinkType, String> help;
  final VoidCallback onChanged;

  @override
  State<_LinkEditor> createState() => _LinkEditorState();
}

class _LinkEditorState extends State<_LinkEditor> {
  List<UsbDeviceInfo> _devices = const [];
  List<BleDeviceInfo> _ble = const [];
  bool _bleScanning = false;

  Future<void> _scanBle() async {
    setState(() => _bleScanning = true);
    try {
      final d = await BleDeviceInfo.scan();
      if (mounted) setState(() => _ble = d);
    } catch (e) {
      if (mounted) toast(context, e.toString(), error: true);
    } finally {
      if (mounted) setState(() => _bleScanning = false);
    }
  }

  LinkConfig get c => widget.config;

  Future<void> _refreshUsb() async {
    final d = await UsbDeviceInfo.list();
    if (mounted) setState(() => _devices = d);
  }

  @override
  void initState() {
    super.initState();
    if (c.type == LinkType.usbHid || c.type == LinkType.usbSerial) {
      _refreshUsb();
    }
  }

  @override
  Widget build(BuildContext context) {
    final types = widget.types;
    if (!types.contains(c.type)) c.type = types.first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<LinkType>(
          initialValue: c.type,
          isExpanded: true,
          decoration: const InputDecoration(
            labelText: 'Connection',
            border: OutlineInputBorder(),
          ),
          items: [
            for (final t in types)
              DropdownMenuItem(value: t, child: Text(t.label)),
          ],
          onChanged: (v) {
            setState(() {
              if (c.type != v) {
                c.usbDevice = ''; // USB key / BLE address belong to one type
              }
              c.type = v!;
            });
            if (v == LinkType.usbHid || v == LinkType.usbSerial) _refreshUsb();
            if (v == LinkType.ble && _ble.isEmpty) _scanBle();
            widget.onChanged();
          },
        ),
        if (widget.help[c.type] != null)
          Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 4),
            child: Text(
              widget.help[c.type]!,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        const SizedBox(height: 8),
        if (c.type == LinkType.eybond)
          TextFormField(
            initialValue: c.eybondHost,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'Module IP (blank = automatic)',
              border: OutlineInputBorder(),
            ),
            onChanged: (s) => c.eybondHost = s.trim(),
          ),
        if (c.type == LinkType.tcp)
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextFormField(
                  initialValue: c.host,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(
                    labelText: 'Bridge IP / host',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (s) => c.host = s.trim(),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: _NumberField(
                  label: 'Port',
                  value: c.port,
                  onChanged: (v) => c.port = v,
                ),
              ),
            ],
          ),
        if (c.type == LinkType.ble)
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  key: ValueKey('ble-${_ble.length}'),
                  initialValue:
                      _ble.any((d) => d.address == c.usbDevice) ||
                          c.usbDevice.isEmpty
                      ? c.usbDevice
                      : null,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Bluetooth device',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    const DropdownMenuItem(
                      value: '',
                      child: Text('First BMS Meta battery found'),
                    ),
                    if (c.usbDevice.isNotEmpty &&
                        !_ble.any((d) => d.address == c.usbDevice))
                      DropdownMenuItem(
                        value: c.usbDevice,
                        child: Text(c.usbDevice),
                      ),
                    for (final d in _ble)
                      DropdownMenuItem(
                        value: d.address,
                        child: Text(
                          '${d.likelyBms ? '🔋 ' : ''}${d.name.isEmpty ? d.address : d.name} (${d.rssi} dBm)',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (v) => c.usbDevice = v ?? '',
                ),
              ),
              IconButton(
                onPressed: _bleScanning ? null : _scanBle,
                tooltip: 'Scan Bluetooth',
                icon: _bleScanning
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.bluetooth_searching),
              ),
            ],
          ),
        if (c.type == LinkType.usbSerial || c.type == LinkType.usbHid) ...[
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  initialValue: _devices.any((d) => d.key == c.usbDevice)
                      ? c.usbDevice
                      : '',
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'USB device',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    const DropdownMenuItem(
                      value: '',
                      child: Text('First matching device'),
                    ),
                    for (final d in _devices)
                      DropdownMenuItem(
                        value: d.key,
                        child: Text(
                          '${d.label} (${d.key})',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (v) => c.usbDevice = v ?? '',
                ),
              ),
              IconButton(
                onPressed: _refreshUsb,
                icon: const Icon(Icons.usb),
                tooltip: 'Rescan USB',
              ),
            ],
          ),
          if (c.type == LinkType.usbSerial) ...[
            const SizedBox(height: 12),
            DropdownButtonFormField<int>(
              initialValue: c.baudRate,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Baud rate',
                border: OutlineInputBorder(),
              ),
              items: [
                for (final b in const [2400, 9600, 19200, 115200])
                  DropdownMenuItem(value: b, child: Text('$b')),
              ],
              onChanged: (v) => c.baudRate = v ?? c.baudRate,
            ),
          ],
        ],
      ],
    );
  }
}

class _NumberField extends StatelessWidget {
  const _NumberField({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
  });
  final String label;
  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      initialValue: '$value',
      keyboardType: TextInputType.number,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
      ),
      onChanged: (s) {
        final v = int.tryParse(s);
        if (v != null) onChanged(v);
      },
    );
  }
}
