import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/wifi_probe.dart';
import '../transport/wifi.dart';
import 'widgets.dart';

/// What the user picked on the probe page.
class ProbeSelection {
  ProbeSelection(this.host, this.port, {this.bmsAddress, this.protocolVersion, this.xd = false, this.inverter = false});
  final String host;

  /// True when an Axpert inverter (PI30) answered.
  final bool inverter;
  final int port;
  final int? bmsAddress;
  final int? protocolVersion;

  /// True when the BMS answered the BMS Meta ("XD") protocol.
  final bool xd;
}

/// Scans the WiFi the phone is on (e.g. the battery's own hotspot) for a
/// serial bridge / BMS and reports what each open port speaks.
class WifiProbePage extends StatefulWidget {
  const WifiProbePage({super.key});

  @override
  State<WifiProbePage> createState() => _WifiProbePageState();
}

class _WifiProbePageState extends State<WifiProbePage> {
  final _host = TextEditingController();
  final _probe = WifiProbe();
  WifiInfo? _wifi;
  bool _scanning = false;
  String _status = '';
  final List<ProbeResult> _results = [];
  List<(String, String)> _hlk = const [];
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _refreshWifi();
  }

  Future<void> _refreshWifi() async {
    final w = await WifiInfo.bind();
    if (!mounted) return;
    setState(() {
      _wifi = w;
      if (_host.text.isEmpty && w.gateway != null) _host.text = w.gateway!;
    });
  }

  Future<void> _scan() async {
    await _refreshWifi();
    setState(() {
      _scanning = true;
      _done = false;
      _results.clear();
      _hlk = const [];
      _status = 'Looking for Hi‑Link WiFi modules…';
    });
    final hlk = await WifiProbe.discoverHiLink(gateway: _wifi?.gateway);
    if (!mounted) return;
    setState(() => _hlk = hlk);
    final typed = _host.text.trim();
    final hosts = <String>{
      for (final h in hlk) h.$1,
      if (typed.isNotEmpty) typed,
      ...fallbackHosts,
    }.toList();
    await _probe.scan(
      hosts,
      onStatus: (s) => mounted ? setState(() => _status = s) : null,
      onResult: (r) => mounted ? setState(() => _results.add(r)) : null,
    );
    if (mounted) {
      setState(() {
        _scanning = false;
        _done = true;
        _status = '';
      });
    }
  }

  String _report() {
    final w = _wifi;
    final b = StringBuffer('Marvel Manager WiFi probe\n');
    b.writeln('Phone IP: ${w?.ip ?? '?'}, gateway: ${w?.gateway ?? '?'}, internet: ${w?.internet ?? '?'}');
    for (final h in _hlk) {
      b.writeln('Hi-Link module ${h.$1}: ${h.$2}');
    }
    if (_results.isEmpty) b.writeln('No open ports found on ${_host.text} or fallback addresses.');
    for (final r in _results) {
      b.writeln(r.report());
    }
    return b.toString();
  }

  @override
  void dispose() {
    _probe.cancel();
    _host.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final w = _wifi;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Find devices on WiFi'),
        actions: [
          if (_done)
            IconButton(
              tooltip: 'Copy report',
              icon: const Icon(Icons.copy_all),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: _report()));
                toast(context, 'Report copied');
              },
            ),
        ],
      ),
      body: ListView(padding: const EdgeInsets.only(top: 8, bottom: 32), children: [
        SectionCard(
          title: 'How to',
          icon: Icons.help_outline,
          trailing: TextButton.icon(
            onPressed: WifiInfo.openSettings,
            icon: const Icon(Icons.wifi, size: 18),
            label: const Text('WiFi settings'),
          ),
          child: Text(
            'Tip: a network named "E5000…" is the inverter\'s built‑in EyBond WiFi module. It does not '
            'accept connections; it dials back to the phone. For it, go back and choose the connection '
            '"Inverter built‑in WiFi" instead of scanning here.\n\n'
            '1. Open Android WiFi settings and join the device\'s network.\n'
            '2. If Android warns "no internet", choose to stay connected.\n'
            '3. Come back here and tap Scan. The app checks the common ports of WiFi‑serial modules '
            'and tells you what answers.',
            style: t.textTheme.bodyMedium,
          ),
        ),
        SectionCard(
          title: 'WiFi',
          icon: Icons.wifi,
          trailing: IconButton(onPressed: _refreshWifi, icon: const Icon(Icons.refresh), tooltip: 'Refresh'),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            MetricGrid([
              Metric('Phone IP', w?.ip ?? '—'),
              Metric('Gateway', w?.gateway ?? '—'),
              Metric('Internet', w == null ? '—' : (w.internet ? 'Yes' : 'No')),
            ]),
            if (w != null && !w.bound)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('Not connected to any WiFi.', style: TextStyle(color: t.colorScheme.error)),
              ),
            const SizedBox(height: 12),
            TextField(
              controller: _host,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Battery IP (usually the gateway)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _scanning ? _probe.cancel : _scan,
              icon: Icon(_scanning ? Icons.stop : Icons.radar),
              label: Text(_scanning ? 'Stop' : 'Scan'),
            ),
            if (_scanning) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
              const SizedBox(height: 6),
              Text(_status, style: t.textTheme.bodySmall),
            ],
          ]),
        ),
        if (_hlk.isNotEmpty)
          SectionCard(
            title: 'Hi‑Link WiFi module found',
            icon: Icons.router,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (final h in _hlk) Text('${h.$1} – ${h.$2.trim()}'),
            ]),
          ),
        for (final r in _results) _ResultCard(result: r),
        if (_done && _results.isEmpty)
          const SectionCard(
            title: 'Nothing found',
            icon: Icons.search_off,
            child: Text(
              'No open ports answered. Check the phone is joined to the battery\'s WiFi, and that the IP above '
              'is the battery. Some batteries only let their own app connect over the cloud, or only use '
              'the hotspot for setup. In that case use the RS485 port instead.',
            ),
          ),
        if (_done && _results.isNotEmpty && !_results.any((r) => r.usable))
          SectionCard(
            title: 'Next step',
            icon: Icons.forum_outlined,
            child: Text(
              'The battery\'s WiFi module answers, but not with a protocol the app understands yet. '
              'Tap the copy icon at the top and share the report. It shows exactly what the module '
              'speaks, so support for it can be added.',
              style: t.textTheme.bodyMedium,
            ),
          ),
      ]),
    );
  }
}

class _ResultCard extends StatelessWidget {
  const _ResultCard({required this.result});
  final ProbeResult result;

  @override
  Widget build(BuildContext context) {
    final r = result;
    final color = r.usable ? EnergyColors.battery : null;
    return SectionCard(
      title: '${r.host}:${r.port}',
      icon: r.usable ? Icons.check_circle : Icons.lan_outlined,
      trailing: Text(r.kind.name, style: Theme.of(context).textTheme.labelSmall),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(r.title, style: TextStyle(fontWeight: FontWeight.w600, color: color)),
        const SizedBox(height: 4),
        Text(r.summary),
        if (r.raw != null && r.raw!.isNotEmpty && !r.usable) ...[
          const SizedBox(height: 6),
          SelectableText(hexDump(r.raw!, max: 48),
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11)),
        ],
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerRight,
          child: r.usable
              ? FilledButton(
                  onPressed: () => Navigator.pop(
                    context,
                    ProbeSelection(r.host, r.port,
                        bmsAddress: r.bmsAddress,
                        protocolVersion: r.protocolVersion,
                        xd: r.kind == ProbeKind.xd,
                        inverter: r.isInverter),
                  ),
                  child: Text(r.isInverter ? 'Use for inverter' : 'Use for battery'),
                )
              : TextButton(
                  onPressed: () => Navigator.pop(context, ProbeSelection(r.host, r.port)),
                  child: const Text('Use this address anyway'),
                ),
        ),
      ]),
    );
  }
}
