import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../protocol/pi30.dart';
import '../services/app_controller.dart';
import '../transport/eybond_transport.dart';
import '../transport/transport.dart';
import 'widgets.dart';

/// Step-by-step test of the inverter's built-in (EyBond) WiFi link, with a
/// copyable log.
class EybondDiagPage extends StatefulWidget {
  const EybondDiagPage({super.key, required this.app, required this.moduleHost});
  final AppController app;
  final String moduleHost;

  @override
  State<EybondDiagPage> createState() => _EybondDiagPageState();
}

class _EybondDiagPageState extends State<EybondDiagPage> {
  final List<String> _log = [];
  bool _running = false;
  bool? _ok;
  EybondTransport? _t;
  final _start = DateTime.now();

  void _add(String m) {
    if (!mounted) return;
    final s = DateTime.now().difference(_start).inMilliseconds / 1000;
    setState(() => _log.add('[${s.toStringAsFixed(1)}s] $m'));
  }

  Future<void> _run() async {
    setState(() {
      _running = true;
      _ok = null;
      _log.clear();
    });
    _add('Stopping the app\'s own inverter connection for the test');
    await widget.app.inverter.disconnect();
    final t = EybondTransport(
      moduleHost: widget.moduleHost,
      connectTimeout: const Duration(seconds: 90),
      log: _add,
    );
    _t = t;
    var ok = false;
    try {
      await t.open();
      _add('Connected. Asking the inverter…');
      for (final (addr, hb) in const [(0xFF, true), (0x01, true), (0xFF, false)]) {
        if (!hb && t.connectionCount < 2) break; // only needed if the module keeps hanging up
        t.devaddr = addr;
        t.heartbeatOnConnect = hb;
        _add('— trying device address 0x${addr.toRadixString(16).toUpperCase()}'
            '${hb ? '' : ', without sending a heartbeat on connect'}');
        for (final cmd in const ['QPI', 'QID', 'QMOD', 'QPIGS']) {
          try {
            final raw = await t.transact(buildPi30Frame(cmd), startByte: 0x28, timeout: const Duration(seconds: 8));
            final text = decodePi30Reply(raw, verifyCrc: false);
            _add('$cmd → $text');
            ok = true;
          } catch (e) {
            _add('$cmd → failed: $e');
          }
        }
        if (ok) {
          if (widget.app.config.inverter.eybondAddr != addr) {
            widget.app.config.inverter.eybondAddr = addr;
            await widget.app.saveConfig(widget.app.config);
            _add('Saved device address 0x${addr.toRadixString(16).toUpperCase()} for the app');
          }
          break;
        }
      }
    } on TransportException catch (e) {
      _add('FAILED: $e');
    } catch (e) {
      _add('FAILED: $e');
    } finally {
      await t.close();
      _t = null;
      _add(ok ? 'Result: the inverter WiFi link works.' : 'Result: no inverter data received.');
      if (mounted) {
        setState(() {
          _running = false;
          _ok = ok;
        });
      }
    }
  }

  @override
  void dispose() {
    _t?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Inverter WiFi test'),
        actions: [
          if (_log.isNotEmpty && !_running)
            IconButton(
              tooltip: 'Copy log',
              icon: const Icon(Icons.copy_all),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: _log.join('\n')));
                toast(context, 'Log copied');
              },
            ),
        ],
      ),
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(
              'Make sure the phone is on the inverter\'s WiFi (E5000…), mobile data is fine to leave on, '
              'and SmartESS / WatchPower are closed. The test announces the phone to the WiFi module and waits '
              'up to 90 s for it to connect back.',
              style: t.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _running ? null : _run,
              icon: _running
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.play_arrow),
              label: Text(_running ? 'Testing…' : (_log.isEmpty ? 'Start test' : 'Run again')),
            ),
            if (_ok == true) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () async {
                  await widget.app.connectInverter();
                  if (context.mounted) Navigator.pop(context);
                },
                icon: const Icon(Icons.link),
                label: const Text('Connect the app now'),
              ),
            ],
          ]),
        ),
        const Divider(height: 1),
        Expanded(
          child: _log.isEmpty
              ? Center(child: Text('No test run yet', style: t.textTheme.bodySmall))
              : ListView.builder(
                  padding: const EdgeInsets.all(16),
                  itemCount: _log.length,
                  itemBuilder: (_, i) => Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: SelectableText(
                      _log[i],
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                        color: _log[i].contains('FAILED') || _log[i].contains('failed')
                            ? t.colorScheme.error
                            : null,
                      ),
                    ),
                  ),
                ),
        ),
      ]),
    );
  }
}
