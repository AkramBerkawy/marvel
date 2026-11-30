import '../protocol/pylontech.dart';
import '../protocol/xdbms.dart';
import '../transport/transport.dart';
import 'device_service.dart';

enum BmsProtocol {
  pylontech('Pylontech / PACE / Seplos (RS485)'),
  xd('BMS Meta (Bluetooth / WiFi module)');

  const BmsProtocol(this.label);
  final String label;
}

class BatteryService extends DeviceService {
  BmsProtocol protocol = BmsProtocol.pylontech;
  int address = 2;
  int protocolVersion = 0x20;
  double capacityHintAh = 200;

  BmsAnalog? analog;
  BmsAlarms? alarms;
  BmsLimits? limits;
  BmsInfo? info;
  XdStatus? xdStatus;

  /// XD generation that answered (0x01 newer, 0x00 older); null = unknown.
  int? xdVersion;

  /// XD frame header that answered (0x7E, or 0x1E on some firmwares).
  int xdHead = 0x7E;

  // ------------------------------------------------------------ Pylontech
  Future<PylonReply> request(int cid2, {String? infoHex, int? adr}) {
    final a = adr ?? address;
    return exclusive((t) async {
      final raw = await t.transact(
        buildPylonFrame(
          version: protocolVersion,
          address: a,
          cid2: cid2,
          info: infoHex ?? a.toRadixString(16).padLeft(2, '0').toUpperCase(),
        ),
        startByte: 0x7E,
        timeout: const Duration(milliseconds: 1500),
      );
      return decodePylonReply(raw);
    });
  }

  // ------------------------------------------------------------------- XD
  Future<XdFrame> xdRead(int register, {int? adr, int? version, int? head}) {
    final a = adr ?? address;
    final v = version ?? xdVersion ?? 1;
    final h = head ?? xdHead;
    return exclusive((t) async {
      final raw = await t.transactWith(
        buildXdRead(version: v, address: a, register: register, head: h),
        extractXdFrame,
        timeout: const Duration(milliseconds: 2500),
      );
      return decodeXdFrame(raw);
    });
  }

  /// Tries the newer then the older protocol generation.
  Future<XdFrame> _xdReadAuto(int register) async {
    if (xdVersion != null) return xdRead(register);
    Object? last;
    for (final (h, v) in const [(0x7E, 1), (0x7E, 0), (0x1E, 1), (0x1E, 0)]) {
      try {
        final f = await xdRead(register, version: v, head: h);
        xdVersion = v;
        xdHead = h;
        return f;
      } catch (e) {
        last = e;
      }
    }
    throw last ?? XdException('No reply');
  }

  @override
  Future<void> onConnected() async {
    xdVersion = null;
    xdHead = 0x7E;
    if (protocol == BmsProtocol.xd) {
      try {
        final i = XdInfo.parse((await _xdReadAuto(XdReg.deviceInfo)).data);
        info = BmsInfo(i.deviceName.isEmpty ? i.serial : i.deviceName, i.softwareVersion, i.serial);
      } catch (_) {
        info = null;
      }
      return;
    }
    try {
      info = BmsInfo.parse((await request(PylonCid2.manufacturer, infoHex: '')).info);
    } catch (_) {
      info = null;
    }
  }

  @override
  void onDisconnected() {
    analog = null;
    alarms = null;
    limits = null;
    xdStatus = null;
  }

  @override
  Future<void> poll() async {
    final a = protocol == BmsProtocol.xd ? await _pollXd() : await _pollPylon();
    analog = a;
    addSample({
      'soc': a.soc,
      'voltage': a.voltage,
      'current': a.current,
      'power': a.power,
      'delta': a.cellDelta * 1000,
    });
  }

  Future<BmsAnalog> _pollPylon() async {
    final a = BmsAnalog.parse((await request(PylonCid2.analog)).info, capacityHintAh: capacityHintAh);
    try {
      alarms = BmsAlarms.parse((await request(PylonCid2.alarm)).info, hasAddress: a.hasAddressByte);
    } catch (_) {}
    try {
      limits = BmsLimits.parse((await request(PylonCid2.chargeDischargeInfo)).info);
    } catch (_) {}
    return a;
  }

  Future<BmsAnalog> _pollXd() async {
    final live = XdLive.parse((await _xdReadAuto(XdReg.live)).data);
    try {
      xdStatus = XdStatus.parse((await xdRead(XdReg.status)).data);
    } catch (_) {}
    final st = xdStatus;
    return BmsAnalog(
      cellVoltages: live.cellVoltages,
      temperatures: live.temperatures,
      current: live.current,
      voltage: live.voltage,
      remainingAh: live.remainingAh,
      totalAh: live.fullAh,
      cycles: live.cycles,
      socOverride: live.soc.toDouble(),
      soh: live.soh,
      designAh: live.designAh,
      chargeMos: st?.chargeMos,
      dischargeMos: st?.dischargeMos,
      modeLabel: st?.mode.label,
      temperatureNames: live.temperatureNames,
    );
  }

  /// Alarm texts for the UI, whatever the protocol.
  List<String> get alarmMessages =>
      protocol == BmsProtocol.xd ? (xdStatus?.messages ?? const []) : (alarms?.messages ?? const []);

  bool cellAlarm(int i) {
    if (protocol == BmsProtocol.xd) {
      final s = xdStatus;
      return s != null && i < s.cellStates.length && s.cellStates[i] != 0;
    }
    final a = alarms;
    return a != null && i < a.cellAlarms.length && a.cellAlarms[i] != AlarmLevel.normal;
  }

  /// Probes addresses and returns the ones that answer.
  Future<List<int>> scan() async {
    final found = <int>[];
    for (var adr = 0; adr <= 16; adr++) {
      try {
        if (protocol == BmsProtocol.xd) {
          await xdRead(XdReg.live, adr: adr);
        } else {
          await request(PylonCid2.analog, adr: adr);
        }
        found.add(adr);
      } on TransportException {
        // no answer at this address
      } catch (_) {
        found.add(adr); // answered, even if with an error code
      }
    }
    return found;
  }
}
