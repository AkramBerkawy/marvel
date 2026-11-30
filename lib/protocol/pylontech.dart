// Pylontech-compatible RS485 BMS protocol (ASCII hex frames).
// Most LiFePO4 wall/rack batteries sold under the Marvel brand (ML series)
// expose this protocol on their RS485 port (9600 8N1), which is also what the
// inverter uses when "battery type = Pylontech / PYL" is selected.
//
// Frame:  ~ VER ADR CID1 CID2 LENGTH INFO CHKSUM \r
//         every field is ASCII-hex; LENGTH = LCHKSUM(4bit) + LENID(12bit)

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

class PylonException implements Exception {
  PylonException(this.message);
  final String message;
  @override
  String toString() => message;
}

String _hex(int v, int digits) =>
    v.toRadixString(16).toUpperCase().padLeft(digits, '0');

int pylonLengthField(int infoAsciiLen) {
  final lenId = infoAsciiLen & 0x0FFF;
  final sum = (lenId & 0xF) + ((lenId >> 4) & 0xF) + ((lenId >> 8) & 0xF);
  final lchk = ((~sum) + 1) & 0xF;
  return (lchk << 12) | lenId;
}

int pylonChecksum(String body) {
  var sum = 0;
  for (final c in ascii.encode(body)) {
    sum += c;
  }
  return ((~sum) + 1) & 0xFFFF;
}

class PylonCid2 {
  static const analog = 0x42;
  static const alarm = 0x44;
  static const systemParameter = 0x47;
  static const protocolVersion = 0x4F;
  static const manufacturer = 0x51;
  static const chargeDischargeInfo = 0x92;
  static const serialNumber = 0x93;
}

Uint8List buildPylonFrame({
  int version = 0x20,
  required int address,
  int cid1 = 0x46,
  required int cid2,
  String info = '',
}) {
  final body =
      '${_hex(version, 2)}${_hex(address, 2)}${_hex(cid1, 2)}${_hex(cid2, 2)}'
      '${_hex(pylonLengthField(info.length), 4)}$info';
  final frame = '~$body${_hex(pylonChecksum(body), 4)}\r';
  return Uint8List.fromList(ascii.encode(frame));
}

class PylonReply {
  PylonReply(this.version, this.address, this.cid1, this.rtn, this.info);
  final int version;
  final int address;
  final int cid1;
  final int rtn;
  final Uint8List info;
}

const _rtnNames = {
  0x01: 'VER error',
  0x02: 'CHKSUM error',
  0x03: 'LCHKSUM error',
  0x04: 'CID2 invalid',
  0x05: 'Command format error',
  0x06: 'Invalid data',
  0x90: 'ADR error',
  0x91: 'Communication error',
};

PylonReply decodePylonReply(List<int> raw, {bool verify = true}) {
  final text = latin1.decode(raw.where((b) => b != 0).toList());
  final start = text.indexOf('~');
  if (start < 0) throw PylonException('No start of frame');
  var end = text.indexOf('\r', start);
  if (end < 0) end = text.length;
  final frame = text.substring(start + 1, end).trim();
  if (frame.length < 16) throw PylonException('Frame too short');

  final body = frame.substring(0, frame.length - 4);
  final chk = int.parse(frame.substring(frame.length - 4), radix: 16);
  if (verify && pylonChecksum(body) != chk) {
    throw PylonException('Checksum mismatch');
  }
  final ver = int.parse(body.substring(0, 2), radix: 16);
  final adr = int.parse(body.substring(2, 4), radix: 16);
  final cid1 = int.parse(body.substring(4, 6), radix: 16);
  final rtn = int.parse(body.substring(6, 8), radix: 16);
  final len = int.parse(body.substring(8, 12), radix: 16) & 0x0FFF;
  final infoHex = body.substring(12);
  if (rtn != 0) {
    throw PylonException('BMS error: ${_rtnNames[rtn] ?? 'code 0x${_hex(rtn, 2)}'}');
  }
  final usable = infoHex.length < len ? infoHex.length : len;
  final info = Uint8List(usable ~/ 2);
  for (var i = 0; i < info.length; i++) {
    info[i] = int.parse(infoHex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return PylonReply(ver, adr, cid1, rtn, info);
}

class _Reader {
  _Reader(this.data);
  final Uint8List data;
  int pos = 0;
  bool get hasMore => pos < data.length;
  int remaining() => data.length - pos;
  int u8() {
    if (pos >= data.length) throw PylonException('Unexpected end of data');
    return data[pos++];
  }

  int u16() => (u8() << 8) | u8();
  int s16() {
    final v = u16();
    return v >= 0x8000 ? v - 0x10000 : v;
  }

  int u24() => (u8() << 16) | (u8() << 8) | u8();
}

/// Reply to CID2 0x42 (analog values) for one pack.
class BmsAnalog {
  BmsAnalog({
    required this.cellVoltages,
    required this.temperatures,
    required this.current,
    required this.voltage,
    required this.remainingAh,
    required this.totalAh,
    required this.cycles,
    this.hasAddressByte = true,
    this.socOverride,
    this.soh,
    this.designAh,
    this.chargeMos,
    this.dischargeMos,
    this.modeLabel,
    this.temperatureNames,
  });

  final List<double> cellVoltages; // V
  final List<double> temperatures; // °C (first is usually BMS board)
  final double current; // A, + charging, - discharging
  final double voltage; // V
  final double remainingAh;
  final double totalAh;
  final int cycles;
  final bool hasAddressByte;

  /// Values some BMS report directly (XD protocol).
  final double? socOverride;
  final int? soh;
  final double? designAh;
  final bool? chargeMos;
  final bool? dischargeMos;
  final String? modeLabel;
  final List<String>? temperatureNames;

  double get soc => socOverride ?? (totalAh <= 0 ? 0 : (remainingAh / totalAh * 100).clamp(0, 100));
  double get power => voltage * current;
  double get maxCell => cellVoltages.isEmpty ? 0 : cellVoltages.reduce((a, b) => a > b ? a : b);
  double get minCell => cellVoltages.isEmpty ? 0 : cellVoltages.reduce((a, b) => a < b ? a : b);
  double get cellDelta => maxCell - minCell;
  double get maxTemp => temperatures.isEmpty ? 0 : temperatures.reduce((a, b) => a > b ? a : b);

  /// [capacityHintAh] (nominal pack capacity) disambiguates capacity units.
  factory BmsAnalog.parse(Uint8List info, {double? capacityHintAh}) {
    final r = _Reader(info);
    r.u8(); // DATAFLAG
    // Pylontech v2 includes a pack address byte before the cell count; some
    // clones omit it. Detect by checking whether the next byte is a plausible
    // cell count followed by plausible cell voltages.
    var cells = r.u8();
    final hasAddr = _looksLikeAddress(info, r.pos - 1);
    if (hasAddr) cells = r.u8();
    final cv = <double>[];
    for (var i = 0; i < cells; i++) {
      cv.add(r.u16() / 1000.0);
    }
    final tCount = r.u8();
    final temps = <double>[];
    for (var i = 0; i < tCount; i++) {
      temps.add((r.u16() - 2731) / 10.0);
    }
    // Units differ between BMS families that share this frame format:
    //   genuine Pylontech : current 100 mA, voltage mV,  capacity mAh
    //   PACE / Seplos etc.: current  10 mA, voltage mV or 10 mV, capacity 10 mAh
    final currentRaw = r.s16();
    final voltageRaw = r.u16();
    final remainRaw = r.u16();
    final userDefined = r.u8();
    final totalRaw = r.u16();
    final cycles = r.remaining() >= 2 ? r.u16() : 0;

    // Pack voltage: whichever scale matches the sum of the cells.
    final cellSum = cv.fold<double>(0, (a, b) => a + b);
    var voltage = voltageRaw / 1000.0;
    if (cellSum > 0 && (voltageRaw / 100.0 - cellSum).abs() < (voltage - cellSum).abs()) {
      voltage = voltageRaw / 100.0;
    }

    double remain, total;
    bool mAhUnits;
    if (userDefined == 4 && r.remaining() >= 6) {
      remain = r.u24() / 1000.0;
      total = r.u24() / 1000.0;
      mAhUnits = true;
    } else {
      // Pick the capacity scale closest to the known pack size.
      final hint = capacityHintAh ?? 0;
      final asMah = totalRaw / 1000.0;
      final as10mAh = totalRaw / 100.0;
      if (hint > 0) {
        mAhUnits = (log(asMah / hint)).abs() < (log(as10mAh / hint)).abs();
      } else {
        mAhUnits = asMah >= 20; // e.g. 50000 -> 50 Ah rather than 500 Ah
      }
      remain = remainRaw / (mAhUnits ? 1000.0 : 100.0);
      total = mAhUnits ? asMah : as10mAh;
    }
    final current = currentRaw / (mAhUnits ? 10.0 : 100.0);
    return BmsAnalog(
      cellVoltages: cv,
      temperatures: temps,
      current: current,
      voltage: voltage,
      remainingAh: remain,
      totalAh: total,
      cycles: cycles,
      hasAddressByte: hasAddr,
    );
  }

  /// True when the byte at [i] is a pack address (i.e. byte i+1 is the cell count).
  static bool _looksLikeAddress(Uint8List d, int i) {
    if (i + 4 >= d.length) return false;
    final a = d[i];
    final b = d[i + 1];
    final asCountMv = (d[i + 1] << 8) | d[i + 2]; // first cell if [i] were count
    final asAddrMv = (d[i + 2] << 8) | d[i + 3]; // first cell if [i] were address
    final countPlausible = a >= 4 && a <= 32 && asCountMv >= 1500 && asCountMv <= 4500;
    final addrPlausible = b >= 4 && b <= 32 && asAddrMv >= 1500 && asAddrMv <= 4500;
    if (addrPlausible && !countPlausible) return true;
    if (countPlausible && !addrPlausible) return false;
    return a <= 0x10 && b >= 4; // ambiguous: Pylontech v2 default has address
  }
}

enum AlarmLevel { normal, low, high, other }

AlarmLevel _alarm(int v) => switch (v) {
      0x00 => AlarmLevel.normal,
      0x01 => AlarmLevel.low,
      0x02 => AlarmLevel.high,
      _ => AlarmLevel.other,
    };

/// Reply to CID2 0x44 (alarm info).
class BmsAlarms {
  BmsAlarms(this.cellAlarms, this.tempAlarms, this.chargeCurrent, this.packVoltage,
      this.dischargeCurrent, this.statusBytes);

  final List<AlarmLevel> cellAlarms;
  final List<AlarmLevel> tempAlarms;
  final AlarmLevel chargeCurrent;
  final AlarmLevel packVoltage;
  final AlarmLevel dischargeCurrent;
  final List<int> statusBytes;

  List<String> get messages {
    final m = <String>[];
    for (var i = 0; i < cellAlarms.length; i++) {
      if (cellAlarms[i] == AlarmLevel.low) m.add('Cell ${i + 1} under voltage');
      if (cellAlarms[i] == AlarmLevel.high) m.add('Cell ${i + 1} over voltage');
    }
    for (var i = 0; i < tempAlarms.length; i++) {
      if (tempAlarms[i] == AlarmLevel.low) m.add('Temperature ${i + 1} too low');
      if (tempAlarms[i] == AlarmLevel.high) m.add('Temperature ${i + 1} too high');
    }
    if (chargeCurrent == AlarmLevel.high) m.add('Charge over current');
    if (dischargeCurrent == AlarmLevel.high) m.add('Discharge over current');
    if (packVoltage == AlarmLevel.low) m.add('Pack under voltage');
    if (packVoltage == AlarmLevel.high) m.add('Pack over voltage');
    if (statusBytes.isNotEmpty) {
      final s1 = statusBytes[0];
      if (s1 & 0x80 != 0) m.add('Module under voltage protection');
      if (s1 & 0x40 != 0) m.add('Charge over temperature protection');
      if (s1 & 0x20 != 0) m.add('Discharge over temperature protection');
      if (s1 & 0x10 != 0) m.add('Discharge over current protection');
      if (s1 & 0x04 != 0) m.add('Charge over current protection');
      if (s1 & 0x02 != 0) m.add('Cell under voltage protection');
      if (s1 & 0x01 != 0) m.add('Module over voltage protection');
    }
    return m;
  }

  /// [hasAddress] should match [BmsAnalog.hasAddressByte] of the same BMS.
  factory BmsAlarms.parse(Uint8List info, {bool hasAddress = true}) {
    final r = _Reader(info);
    r.u8(); // DATAFLAG
    if (hasAddress) r.u8(); // pack address
    final cells = r.u8();
    final ca = [for (var i = 0; i < cells; i++) _alarm(r.u8())];
    final tc = r.u8();
    final ta = [for (var i = 0; i < tc; i++) _alarm(r.u8())];
    final chg = _alarm(r.u8());
    final volt = _alarm(r.u8());
    final dis = _alarm(r.u8());
    final status = <int>[];
    while (r.hasMore) {
      status.add(r.u8());
    }
    return BmsAlarms(ca, ta, chg, volt, dis, status);
  }
}

/// Reply to CID2 0x92 (charge / discharge management).
class BmsLimits {
  BmsLimits(this.chargeVoltage, this.dischargeVoltage, this.chargeCurrent,
      this.dischargeCurrent, this.status);
  final double chargeVoltage;
  final double dischargeVoltage;
  final double chargeCurrent;
  final double dischargeCurrent;
  final int status;

  bool get chargeEnabled => status & 0x80 != 0;
  bool get dischargeEnabled => status & 0x40 != 0;
  bool get chargeImmediately => status & 0x30 != 0;
  bool get fullChargeRequest => status & 0x08 != 0;

  factory BmsLimits.parse(Uint8List info) {
    final r = _Reader(info);
    r.u8(); // command value / address
    return BmsLimits(
      r.u16() / 1000.0,
      r.u16() / 1000.0,
      r.s16() / 10.0,
      r.s16().abs() / 10.0,
      r.hasMore ? r.u8() : 0,
    );
  }
}

/// Reply to CID2 0x51 (manufacturer info).
class BmsInfo {
  BmsInfo(this.deviceName, this.softwareVersion, this.manufacturer);
  final String deviceName;
  final String softwareVersion;
  final String manufacturer;

  factory BmsInfo.parse(Uint8List info) {
    String clean(List<int> b) =>
        latin1.decode(b.where((c) => c >= 0x20 && c < 0x7F).toList()).trim();
    final name = clean(info.sublist(0, info.length.clamp(0, 10)));
    final ver = info.length >= 12 ? '${info[10]}.${info[11]}' : '';
    final man = info.length > 12 ? clean(info.sublist(12)) : '';
    return BmsInfo(name, ver, man);
  }
}
