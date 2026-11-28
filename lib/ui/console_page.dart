import 'package:material_ui/material_ui.dart';

import '../services/app_controller.dart';

/// Raw PI30 command console – handy for firmware-specific commands.
class ConsolePage extends StatefulWidget {
  const ConsolePage({super.key, required this.controller});
  final AppController controller;

  @override
  State<ConsolePage> createState() => _ConsolePageState();
}

class _ConsolePageState extends State<ConsolePage> {
  final _text = TextEditingController();
  bool _busy = false;

  static const _quick = ['QPIGS', 'QPIGS2', 'QPIRI', 'QMOD', 'QPIWS', 'QFLAG', 'QPI', 'QID', 'QVFW', 'QMCHGCR', 'QMUCHGCR', 'QBEQI', 'QDI'];

  Future<void> _send(String c) async {
    c = c.trim().toUpperCase();
    if (c.isEmpty) return;
    setState(() => _busy = true);
    await widget.controller.inverter.rawCommand(c);
    if (mounted) setState(() => _busy = false);
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return ListenableBuilder(
      listenable: widget.controller.inverter,
      builder: (context, _) {
        final log = widget.controller.inverter.console.reversed.toList();
        return Scaffold(
          appBar: AppBar(title: const Text('Command console')),
          body: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(
                'Sends raw PI30 commands. Setting commands (P…, M…) change the inverter immediately.',
                style: t.textTheme.bodySmall,
              ),
            ),
            SizedBox(
              height: 52,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                children: [
                  for (final q in _quick)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: ActionChip(label: Text(q), onPressed: _busy ? null : () => _send(q)),
                    ),
                ],
              ),
            ),
            Expanded(
              child: log.isEmpty
                  ? Center(child: Text('No commands sent yet', style: t.textTheme.bodySmall))
                  : ListView.separated(
                      padding: const EdgeInsets.all(16),
                      itemCount: log.length,
                      separatorBuilder: (_, _) => const Divider(height: 20),
                      itemBuilder: (_, i) {
                        final e = log[i];
                        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('> ${e.command}',
                              style: const TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.w700)),
                          const SizedBox(height: 4),
                          SelectableText(e.reply,
                              style: TextStyle(
                                  fontFamily: 'monospace',
                                  color: e.ok ? null : t.colorScheme.error)),
                        ]);
                      },
                    ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 8, 8),
                child: Row(children: [
                  Expanded(
                    child: TextField(
                      controller: _text,
                      textCapitalization: TextCapitalization.characters,
                      decoration: const InputDecoration(hintText: 'e.g. QPIGS', border: OutlineInputBorder()),
                      onSubmitted: _send,
                    ),
                  ),
                  IconButton(
                    onPressed: _busy ? null : () => _send(_text.text),
                    icon: _busy
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.send),
                  ),
                ]),
              ),
            ),
          ]),
        );
      },
    );
  }
}
