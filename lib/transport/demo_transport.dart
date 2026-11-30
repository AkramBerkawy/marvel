import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../protocol/pi30.dart';
import '../protocol/pylontech.dart';
import '../protocol/xdbms.dart';
import 'transport.dart';

/// Shared simulated plant so the inverter and battery demos agree.
class _DemoPlant {
  static final _DemoPlant instance = _DemoPlant();
  final _rnd = Random();
  double soc = 72;
  int outputPriority = 2;
  int chargerPriority = 1;
  int batteryType = 2;
  int maxCharge = 60;
  int maxUtilityCharge = 30;
  int inputRange = 0;
  double bulk = 28.4, float = 27.2, cutoff = 24.0, backToGrid = 25.6, backToBattery = 27.0;
  final flags = {'a': true, 'b': false, 'j': false, 'k': true, 'u': true, 'v': true, 'x': true, 'y': true, 'z': true};

  double get _t => DateTime.now().millisecondsSinceEpoch / 1000.0;
  double get pv1 => max(0, 1400 + 500 * sin(_t / 40) + _rnd.nextInt(60));
  double get pv2 => max(0, 1100 + 400 * cos(_t / 55) + _rnd.nextInt(60));
  double get load => 900 + 350 * sin(_t / 23) + _rnd.nextInt(80);
  double get packV => 25.6 + (soc - 50) * 0.02;

  /// Positive = charging (A).
  double batteryCurrent(double pv, double load) {
    final surplus = pv - load;
    final a = surplus / packV;
    soc = (soc + a * 0.0005).clamp(5, 100);
    return a.clamp(-120, maxCharge.toDouble());
  }
}

class DemoTransport extends Transport {
  DemoTransport({required this.bms});
  final bool bms;
  bool _open = false;
  final _p = _DemoPlant.instance;

  @override
  String get description => bms ? 'Demo battery' : 'Demo inverter';

  @override
  bool get isOpen => _open;

  @override
  Future<void> open() async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    _open = true;
  }

  @override
  Future<void> close() async => _open = false;

  @override
  Future<void> writeRaw(Uint8List data) async {
    final reply = bms ? _bms(data) : _inverter(data);
    Timer(const Duration(milliseconds: 60), () => onBytes(reply));
  }

  // ---------------------------------------------------------------- inverter
  Uint8List _inverter(Uint8List frame) {
    final cmd = ascii.decode(frame.sublist(0, max(0, frame.length - 3)), allowInvalid: true);
    String r;
    final p = _p;
    String f(double v, int w, int d) => v.toStringAsFixed(d).padLeft(w, '0');
    if (cmd == 'QPIGS') {
      final pv1 = p.pv1, pv2 = p.pv2, load = p.load;
      final a = p.batteryCurrent(pv1 + pv2, load);
      final chg = a > 0 ? a.round() : 0;
      final dis = a < 0 ? (-a).round() : 0;
      final pv1V = 210 + p._rnd.nextInt(20).toDouble();
      r = '${f(230 + p._rnd.nextDouble() * 4, 5, 1)} 50.0 ${f(230, 5, 1)} 50.0 '
          '${f(load * 1.1, 4, 0)} ${f(load, 4, 0)} ${f(load / 40, 3, 0)} 390 '
          '${f(p.packV, 5, 2)} ${f(chg.toDouble(), 3, 0)} ${f(p.soc, 3, 0)} 0042 '
          '${f(pv1 / pv1V, 4, 1)} ${f(pv1V, 5, 1)} ${f(p.packV, 5, 2)} ${f(dis.toDouble(), 5, 0)} '
          '${chg > 0 ? '00110110' : '00010000'} 00 00 ${f(pv1, 5, 0)} 010';
    } else if (cmd == 'QPIGS2') {
      final pv2 = p.pv2;
      const v = 195.0;
      r = '${f(pv2 / v, 4, 1)} ${f(v, 5, 1)} ${f(pv2, 5, 0)}';
    } else if (cmd == 'QMOD') {
      r = 'B';
    } else if (cmd == 'QPIWS') {
      r = '00000000000000000000000000000000';
    } else if (cmd == 'QPIRI') {
      r = '230.0 26.0 230.0 50.0 26.0 6000 6000 24.0 ${f(p.backToGrid, 4, 1)} ${f(p.cutoff, 4, 1)} '
          '${f(p.bulk, 4, 1)} ${f(p.float, 4, 1)} ${p.batteryType} ${p.maxUtilityCharge.toString().padLeft(3, '0')} '
          '${p.maxCharge.toString().padLeft(3, '0')} ${p.inputRange} ${p.outputPriority} ${p.chargerPriority} 9 01 0 0 '
          '${f(p.backToBattery, 4, 1)} 0 1';
    } else if (cmd == 'QFLAG') {
      final e = p.flags.entries.where((e) => e.value).map((e) => e.key).join();
      final d = p.flags.entries.where((e) => !e.value).map((e) => e.key).join();
      r = 'E${e}D$d';
    } else if (cmd == 'QPI') {
      r = 'PI30';
    } else if (cmd == 'QID') {
      r = '96332109100001';
    } else if (cmd == 'QVFW') {
      r = 'VERFW:00072.70';
    } else if (cmd == 'QVFW2') {
      r = 'VERFW2:00000.00';
    } else if (cmd == 'QMCHGCR') {
      r = '010 020 030 040 050 060 070 080 090 100 110 120';
    } else if (cmd == 'QMUCHGCR') {
      r = '002 010 020 030 040 050 060 070 080';
    } else {
      r = _applySetting(cmd) ? 'ACK' : 'NAK';
    }
    return buildPi30Frame('($r');
  }

  bool _applySetting(String c) {
    final p = _p;
    int? n(String prefix) => c.startsWith(prefix) ? int.tryParse(c.substring(prefix.length)) : null;
    double? v(String prefix) => c.startsWith(prefix) ? double.tryParse(c.substring(prefix.length)) : null;
    if (n('POP') case final x?) return (p.outputPriority = x) >= 0;
    if (n('PCP') case final x?) return (p.chargerPriority = x) >= 0;
    if (n('PGR') case final x?) return (p.inputRange = x) >= 0;
    if (n('PBT') case final x?) return (p.batteryType = x) >= 0;
    if (v('PCVV') case final x?) return (p.bulk = x) > 0;
    if (v('PBFT') case final x?) return (p.float = x) > 0;
    if (v('PSDV') case final x?) return (p.cutoff = x) > 0;
    if (v('PBCV') case final x?) return (p.backToGrid = x) > 0;
    if (v('PBDV') case final x?) return (p.backToBattery = x) >= 0;
    if (c.startsWith('MUCHGC')) return (p.maxUtilityCharge = int.parse(c.substring(7))) >= 0;
    if (c.startsWith('MCHGC')) return (p.maxCharge = int.parse(c.substring(6))) >= 0;
    if ((c.startsWith('PE') || c.startsWith('PD')) && c.length == 3) {
      p.flags[c[2]] = c[1] == 'E';
      return true;
    }
    return false;
  }

  // --------------------------------------------------------------------- BMS
  Uint8List _bms(Uint8List frame) {
    if (frame.length > 8 && frame[0] == 0x7E && frame[1] < 0x10) return _xd(frame);
    final text = ascii.decode(frame);
    final adr = int.parse(text.substring(3, 5), radix: 16);
    final cid2 = int.parse(text.substring(7, 9), radix: 16);
    final b = BytesBuilder();
    void u8(int v) => b.addByte(v & 0xFF);
    void u16(int v) {
      u8(v >> 8);
      u8(v);
    }

    final p = _p;
    switch (cid2) {
      case PylonCid2.analog:
        u8(0x00);
        u8(adr);
        u8(8);
        final base = (p.packV / 8 * 1000).round();
        for (var i = 0; i < 8; i++) {
          u16(base + p._rnd.nextInt(12) - 6 + (i == 3 ? 9 : 0));
        }
        u8(5);
        for (final t in [27.1, 25.4, 25.9, 26.3, 24.8]) {
          u16((t * 10).round() + 2731 + p._rnd.nextInt(3));
        }
        final a = p.batteryCurrent(p.pv1 + p.pv2, p.load);
        u16((a * 100).round() & 0xFFFF); // 10 mA units (PACE/Seplos style)
        u16((p.packV * 1000).round());
        u16((p.soc * 200).round()); // 10 mAh units of 200 Ah
        u8(2);
        u16(20000);
        u16(143);
      case PylonCid2.alarm:
        u8(0x00);
        u8(adr);
        u8(8);
        for (var i = 0; i < 8; i++) {
          u8(0);
        }
        u8(5);
        for (var i = 0; i < 5; i++) {
          u8(0);
        }
        u8(0);
        u8(0);
        u8(0);
        for (var i = 0; i < 5; i++) {
          u8(0);
        }
      case PylonCid2.chargeDischargeInfo:
        u8(adr);
        u16(28400);
        u16(24000);
        u16(1000);
        u16((-1000) & 0xFFFF);
        u8(0xC0);
      case PylonCid2.manufacturer:
        b.add(ascii.encode('ML200-25.6'));
        u8(1);
        u8(2);
        b.add(ascii.encode('MARVEL'.padRight(20)));
      default:
        return _pylonReply(adr, 0x04, Uint8List(0));
    }
    return _pylonReply(adr, 0x00, b.toBytes());
  }

  /// Simulated BMS Meta ("XD") battery.
  Uint8List _xd(Uint8List req) {
    final ver = req[1], adr = req[2], reg = (req[4] << 8) | req[5];
    final p = _p;
    final d = BytesBuilder();
    void u16(int v) => d.add([(v >> 8) & 0xFF, v & 0xFF]);
    switch (reg) {
      case XdReg.live:
        d.addByte(8);
        final base = (p.packV / 8 * 1000).round();
        for (var i = 0; i < 8; i++) {
          u16(base + p._rnd.nextInt(10) - 5 + (i == 2 ? 8 : 0));
        }
        d.addByte(4);
        for (final t in [24.6, 25.1, 26.0, 27.3]) {
          u16((t * 10).round() + 2730);
        }
        final a = p.batteryCurrent(p.pv1 + p.pv2, p.load);
        final mag = (a.abs() * 10).round() & 0x3FFF;
        u16((a < 0 ? 0x8000 : 0) | 0x4000 | mag);
        u16((p.packV * 100).round());
        u16((p.soc * 20).round()); // remaining 0.1 Ah of 200 Ah
        u16(2000);
        u16(87);
        u16(2000);
        u16(p.soc.round());
        if (ver == 1) {
          u16(99); // SOH
          d.add(List.filled(14, 0));
          u16(3); // balance current 0.3 A
          d.add([0, 0]);
        }
      case XdReg.status:
        d.addByte(8);
        d.add(List.filled(8, 0));
        d.addByte(4);
        d.add(List.filled(4, 0));
        d.add([0, 0, 0, 1, 0, 0, 0x06, 0, 0]); // mode charging, both MOSFETs on
      case XdReg.deviceInfo:
        d.add(ascii.encode('V1.2.7'.padRight(20)));
        d.add(ascii.encode('ML200-25.6-W01'.padRight(20)));
        d.add(ascii.encode('XDZN2400123456'.padRight(20)));
      default:
        final body = [0x7E, ver, adr, 0x83, req[4], req[5], 0, 0];
        final c = xdCrc(body);
        return Uint8List.fromList([...body, c >> 8, c & 0xFF, 0x0D]);
    }
    final data = d.toBytes();
    final body = [0x7E, ver, adr, 0x03, req[4], req[5], data.length >> 8, data.length & 0xFF, ...data];
    final c = xdCrc(body);
    return Uint8List.fromList([...body, c >> 8, c & 0xFF, 0x0D]);
  }

  Uint8List _pylonReply(int adr, int rtn, Uint8List info) {
    final hex = info.map((e) => e.toRadixString(16).padLeft(2, '0')).join().toUpperCase();
    // Reuse the request builder: CID2 position carries RTN in replies.
    return buildPylonFrame(address: adr, cid2: rtn, info: hex);
  }
}
