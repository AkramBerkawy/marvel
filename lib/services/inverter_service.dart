import '../protocol/pi30.dart';
import 'device_service.dart';

class CommandResult {
  CommandResult(this.ok, this.message);
  final bool ok;
  final String message;
}

class ConsoleEntry {
  ConsoleEntry(this.command, this.reply, this.ok) : time = DateTime.now();
  final DateTime time;
  final String command;
  final String reply;
  final bool ok;
}

class InverterService extends DeviceService {
  InverterStatus? status;
  InverterMode mode = InverterMode.unknown;
  InverterSettings? settings;
  List<InverterWarning> warnings = const [];
  Map<String, bool> flags = const {};
  String? protocolId;
  String? serialNumber;
  String? firmware;
  String? firmware2;
  List<int> chargeCurrentOptions = const [];
  List<int> utilityChargeCurrentOptions = const [];
  final List<ConsoleEntry> console = [];

  /// null = unknown, false = inverter does not answer QPIGS2 (single MPPT).
  bool? supportsPv2;
  int _pv2Failures = 0;
  bool _settingsDirty = true;

  /// Sends one command and returns the decoded payload.
  Future<String> query(String command, {Duration timeout = const Duration(seconds: 3)}) {
    return exclusive((t) async {
      final raw = await t.transact(buildPi30Frame(command),
          startByte: 0x28, timeout: timeout);
      return decodePi30Reply(raw);
    });
  }

  Future<String?> _tryQuery(String c) async {
    try {
      return await query(c);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> onConnected() async {
    supportsPv2 = null;
    _pv2Failures = 0;
    _settingsDirty = true;
    protocolId = await _tryQuery('QPI');
    serialNumber = await _tryQuery('QID');
    firmware = (await _tryQuery('QVFW'))?.replaceFirst('VERFW:', '');
    firmware2 = (await _tryQuery('QVFW2'))?.replaceFirst('VERFW2:', '');
    final c = await _tryQuery('QMCHGCR');
    if (c != null) chargeCurrentOptions = parseCurrentOptions(c);
    final u = await _tryQuery('QMUCHGCR');
    if (u != null) utilityChargeCurrentOptions = parseCurrentOptions(u);
    notifyListeners();
  }

  @override
  void onDisconnected() {
    status = null;
    mode = InverterMode.unknown;
  }

  @override
  Future<void> poll() async {
    var s = InverterStatus.parse(await query('QPIGS'));
    if (supportsPv2 != false) {
      final p2 = await _tryQuery('QPIGS2');
      if (p2 != null && p2.split(RegExp(r'\s+')).length >= 2) {
        s = s.withPv2(p2);
        supportsPv2 = true;
      } else if (supportsPv2 == null && ++_pv2Failures >= 3) {
        supportsPv2 = false; // single-MPPT model / firmware without QPIGS2
      }
    }
    status = s;
    final m = await _tryQuery('QMOD');
    if (m != null) mode = InverterMode.parse(m);
    final w = await _tryQuery('QPIWS');
    if (w != null) warnings = parseWarnings(w);

    if (_settingsDirty || pollCount % 12 == 0) {
      final r = await _tryQuery('QPIRI');
      if (r != null) {
        try {
          settings = InverterSettings.parse(r);
          _settingsDirty = false;
        } catch (_) {}
      }
      final f = await _tryQuery('QFLAG');
      if (f != null) flags = parseFlags(f);
    }

    addSample({
      'pv': s.pvTotalPower.toDouble(),
      'load': s.outputActivePower.toDouble(),
      'battery': s.batteryPower,
      'soc': s.batteryCapacity.toDouble(),
      'grid': s.gridVoltage,
    });
  }

  /// Sends a setting command; returns ok on "(ACK".
  Future<CommandResult> set(String command) async {
    try {
      final r = await query(command, timeout: const Duration(seconds: 5));
      final ok = r.startsWith('ACK');
      _log(command, r, ok);
      if (ok) {
        _settingsDirty = true;
        await refresh();
      }
      return CommandResult(ok, ok ? 'Accepted by inverter' : 'Inverter replied: $r');
    } catch (e) {
      _log(command, e.toString(), false);
      return CommandResult(false, e.toString());
    }
  }

  /// Raw console command (any PI30 query or setting).
  Future<void> rawCommand(String command) async {
    try {
      final r = await query(command, timeout: const Duration(seconds: 5));
      _log(command, r, true);
    } catch (e) {
      _log(command, e.toString(), false);
    }
  }

  void _log(String c, String r, bool ok) {
    console.add(ConsoleEntry(c, r, ok));
    if (console.length > 200) console.removeAt(0);
    notifyListeners();
  }

  /// Battery voltages in QPIRI are per 12 V block on some 48 V firmwares –
  /// callers use this to scale presets.
  double get batteryNominal => settings?.batteryRatingVoltage ?? 24;
}
