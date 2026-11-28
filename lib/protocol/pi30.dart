// Voltronic / Axpert "PI30" serial protocol (used by Marvel Axpert VMIII,
// VMIII Twin, KS, MKS, ...). The same command set is spoken over the RS232
// port (2400 8N1), the USB port (HID) and the WiFi dongle's serial side.
//
// Frame:  <ASCII command><CRC hi><CRC lo>\r
// Reply:  (<ASCII payload><CRC hi><CRC lo>\r     e.g. "(ACK" / "(NAK"

import 'dart:convert';
import 'dart:typed_data';

/// CRC-16/XMODEM as used by Voltronic, with the quirk that the resulting
/// bytes must never be '(' (0x28), CR (0x0D) or LF (0x0A) – those are
/// incremented by one.
int pi30Crc(List<int> data) {
  var crc = 0;
  for (final b in data) {
    crc ^= (b & 0xFF) << 8;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 0x8000) != 0 ? ((crc << 1) ^ 0x1021) : (crc << 1);
      crc &= 0xFFFF;
    }
  }
  var hi = (crc >> 8) & 0xFF;
  var lo = crc & 0xFF;
  if (hi == 0x28 || hi == 0x0D || hi == 0x0A) hi++;
  if (lo == 0x28 || lo == 0x0D || lo == 0x0A) lo++;
  return (hi << 8) | lo;
}

Uint8List buildPi30Frame(String command) {
  final body = ascii.encode(command);
  final crc = pi30Crc(body);
  return Uint8List.fromList([...body, (crc >> 8) & 0xFF, crc & 0xFF, 0x0D]);
}

class Pi30Exception implements Exception {
  Pi30Exception(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Decodes a raw reply (including trailing CR) into the payload text without
/// the leading '(' and the CRC. Throws [Pi30Exception] on a bad frame.
String decodePi30Reply(List<int> raw, {bool verifyCrc = true}) {
  var bytes = List<int>.from(raw);
  // Strip HID padding / stray nulls and the terminator.
  bytes.removeWhere((b) => b == 0x00);
  while (bytes.isNotEmpty && (bytes.last == 0x0D || bytes.last == 0x0A)) {
    bytes.removeLast();
  }
  final start = bytes.indexOf(0x28); // '('
  if (start < 0) {
    throw Pi30Exception('Reply has no start marker');
  }
  bytes = bytes.sublist(start);
  if (bytes.length < 3) throw Pi30Exception('Reply too short');

  final payloadWithParen = bytes.sublist(0, bytes.length - 2);
  final crcRx = (bytes[bytes.length - 2] << 8) | bytes[bytes.length - 1];
  final crcOk = pi30Crc(payloadWithParen) == crcRx;

  String text;
  if (crcOk) {
    text = latin1.decode(payloadWithParen.sublist(1));
  } else {
    // Some firmwares (and some WiFi bridges) send no CRC at all.
    final all = latin1.decode(bytes.sublist(1));
    if (verifyCrc && !_looksLikePlainText(all)) {
      throw Pi30Exception('CRC mismatch');
    }
    text = _looksLikePlainText(all)
        ? all
        : latin1.decode(payloadWithParen.sublist(1));
  }
  if (text.startsWith('NAK')) throw Pi30Exception('Inverter replied NAK');
  return text.trim();
}

bool _looksLikePlainText(String s) =>
    s.codeUnits.every((c) => c >= 0x20 && c < 0x7F);

double _d(List<String> f, int i) =>
    i < f.length ? (double.tryParse(f[i]) ?? 0) : 0;
int _i(List<String> f, int i) => i < f.length ? (int.tryParse(f[i]) ?? 0) : 0;
String _s(List<String> f, int i) => i < f.length ? f[i] : '';

/// QPIGS – general status.
class InverterStatus {
  InverterStatus({
    required this.gridVoltage,
    required this.gridFrequency,
    required this.outputVoltage,
    required this.outputFrequency,
    required this.outputApparentPower,
    required this.outputActivePower,
    required this.loadPercent,
    required this.busVoltage,
    required this.batteryVoltage,
    required this.batteryChargeCurrent,
    required this.batteryCapacity,
    required this.heatSinkTemp,
    required this.pv1Current,
    required this.pv1Voltage,
    required this.sccBatteryVoltage,
    required this.batteryDischargeCurrent,
    required this.statusBits,
    required this.pv1Power,
    required this.statusBits2,
    this.pv2Current = 0,
    this.pv2Voltage = 0,
    this.pv2Power = 0,
    this.hasPv2 = false,
  });

  final double gridVoltage;
  final double gridFrequency;
  final double outputVoltage;
  final double outputFrequency;
  final int outputApparentPower;
  final int outputActivePower;
  final int loadPercent;
  final int busVoltage;
  final double batteryVoltage;
  final int batteryChargeCurrent;
  final int batteryCapacity;
  final int heatSinkTemp;
  final double pv1Current;
  final double pv1Voltage;
  final double sccBatteryVoltage;
  final int batteryDischargeCurrent;
  final String statusBits;
  final int pv1Power;
  final String statusBits2;
  final double pv2Current;
  final double pv2Voltage;
  final int pv2Power;
  final bool hasPv2;

  factory InverterStatus.parse(String payload) {
    final f = payload.trim().split(RegExp(r'\s+'));
    if (f.length < 17) {
      throw Pi30Exception('QPIGS: expected ≥17 fields, got ${f.length}');
    }
    final pv1I = _d(f, 12);
    final pv1V = _d(f, 13);
    var pvPower = _i(f, 19);
    if (f.length <= 19) pvPower = (pv1I * pv1V).round();
    return InverterStatus(
      gridVoltage: _d(f, 0),
      gridFrequency: _d(f, 1),
      outputVoltage: _d(f, 2),
      outputFrequency: _d(f, 3),
      outputApparentPower: _i(f, 4),
      outputActivePower: _i(f, 5),
      loadPercent: _i(f, 6),
      busVoltage: _i(f, 7),
      batteryVoltage: _d(f, 8),
      batteryChargeCurrent: _i(f, 9),
      batteryCapacity: _i(f, 10),
      heatSinkTemp: _i(f, 11),
      pv1Current: pv1I,
      pv1Voltage: pv1V,
      sccBatteryVoltage: _d(f, 14),
      batteryDischargeCurrent: _i(f, 15),
      statusBits: _s(f, 16),
      pv1Power: pvPower,
      statusBits2: _s(f, 20),
    );
  }

  /// Merges a QPIGS2 reply (PV2 on dual‑MPPT models such as the Twin / MAX).
  InverterStatus withPv2(String payload) {
    final f = payload.trim().split(RegExp(r'\s+'));
    if (f.length < 2) return this;
    final i = _d(f, 0);
    final v = _d(f, 1);
    final p = f.length > 2 ? _i(f, 2) : (i * v).round();
    return InverterStatus(
      gridVoltage: gridVoltage,
      gridFrequency: gridFrequency,
      outputVoltage: outputVoltage,
      outputFrequency: outputFrequency,
      outputApparentPower: outputApparentPower,
      outputActivePower: outputActivePower,
      loadPercent: loadPercent,
      busVoltage: busVoltage,
      batteryVoltage: batteryVoltage,
      batteryChargeCurrent: batteryChargeCurrent,
      batteryCapacity: batteryCapacity,
      heatSinkTemp: heatSinkTemp,
      pv1Current: pv1Current,
      pv1Voltage: pv1Voltage,
      sccBatteryVoltage: sccBatteryVoltage,
      batteryDischargeCurrent: batteryDischargeCurrent,
      statusBits: statusBits,
      pv1Power: pv1Power,
      statusBits2: statusBits2,
      pv2Current: i,
      pv2Voltage: v,
      pv2Power: p,
      hasPv2: true,
    );
  }

  int get pvTotalPower => pv1Power + pv2Power;

  /// Positive = charging, negative = discharging (A).
  int get batteryNetCurrent => batteryChargeCurrent - batteryDischargeCurrent;
  double get batteryPower => batteryVoltage * batteryNetCurrent;

  bool _bit(int indexFromLeft) =>
      statusBits.length > indexFromLeft && statusBits[indexFromLeft] == '1';

  // statusBits = b7 b6 b5 b4 b3 b2 b1 b0
  bool get loadOn => _bit(3);
  bool get charging => _bit(5);
  bool get sccCharging => _bit(6);
  bool get acCharging => _bit(7);
  bool get floatCharging =>
      statusBits2.isNotEmpty && statusBits2[0] == '1';
}

/// QMOD – device mode.
enum InverterMode {
  powerOn('P', 'Power on'),
  standby('S', 'Standby'),
  line('L', 'Line (grid)'),
  battery('B', 'Battery'),
  fault('F', 'Fault'),
  powerSaving('H', 'Power saving'),
  shutdown('D', 'Shutdown'),
  unknown('?', 'Unknown');

  const InverterMode(this.code, this.label);
  final String code;
  final String label;

  static InverterMode parse(String payload) {
    final c = payload.trim();
    return InverterMode.values.firstWhere(
      (m) => c.startsWith(m.code),
      orElse: () => InverterMode.unknown,
    );
  }
}

/// Settings option lists (index = value sent to the inverter).
const outputPriorityLabels = ['Utility first (USB)', 'Solar first (SUB)', 'SBU (Solar‑Battery‑Utility)'];
const chargerPriorityLabels = ['Utility first', 'Solar first', 'Solar + Utility', 'Only solar'];
const inputRangeLabels = ['Appliance (90‑280 V)', 'UPS (170‑280 V)'];
const batteryTypeLabels = {
  0: 'AGM',
  1: 'Flooded',
  2: 'User',
  3: 'Pylontech',
  4: 'Shinheung',
  5: 'WECO',
  6: 'Soltaro',
  8: 'Lithium (LIb)',
  9: 'LIC',
};

/// QPIRI – rated information / current settings.
class InverterSettings {
  InverterSettings(this.fields);
  final List<String> fields;

  factory InverterSettings.parse(String payload) {
    final f = payload.trim().split(RegExp(r'\s+'));
    if (f.length < 18) {
      throw Pi30Exception('QPIRI: expected ≥18 fields, got ${f.length}');
    }
    return InverterSettings(f);
  }

  double get gridRatingVoltage => _d(fields, 0);
  double get outputRatingVoltage => _d(fields, 2);
  double get outputRatingFrequency => _d(fields, 3);
  int get outputRatingApparentPower => _i(fields, 5);
  int get outputRatingActivePower => _i(fields, 6);
  double get batteryRatingVoltage => _d(fields, 7);
  double get batteryRechargeVoltage => _d(fields, 8); // back to grid
  double get batteryUnderVoltage => _d(fields, 9); // cut-off
  double get batteryBulkVoltage => _d(fields, 10); // CV
  double get batteryFloatVoltage => _d(fields, 11);
  int get batteryType => _i(fields, 12);
  int get maxAcChargeCurrent => _i(fields, 13);
  int get maxChargeCurrent => _i(fields, 14);
  int get inputVoltageRange => _i(fields, 15);
  int get outputSourcePriority => _i(fields, 16);
  int get chargerSourcePriority => _i(fields, 17);
  int get parallelMax => _i(fields, 18);
  String get machineType => _s(fields, 19);
  double get batteryRedischargeVoltage => _d(fields, 22); // back to battery
  bool get hasRedischarge => fields.length > 22;
}

/// QPIWS – warning / fault bits.
const _warningNames = <int, String>{
  1: 'Inverter fault',
  2: 'Bus over voltage',
  3: 'Bus under voltage',
  4: 'Bus soft start fail',
  5: 'Line fail',
  6: 'Output short circuit',
  7: 'Inverter voltage too low',
  8: 'Inverter voltage too high',
  9: 'Over temperature',
  10: 'Fan locked',
  11: 'Battery voltage high',
  12: 'Battery low alarm',
  14: 'Battery under shutdown',
  16: 'Overload',
  17: 'EEPROM fault',
  18: 'Inverter over current',
  19: 'Inverter soft start fail',
  20: 'Self test fail',
  21: 'Output DC voltage over',
  22: 'Battery open',
  23: 'Current sensor fail',
  24: 'Battery short',
  25: 'Power limit',
  26: 'PV voltage high',
  27: 'MPPT overload fault',
  28: 'MPPT overload warning',
  29: 'Battery too low to charge',
};

/// Bits that are always faults.
const _faultBits = {1, 2, 3, 4, 6, 7, 8, 17, 18, 19, 20, 21, 23, 24};

/// Bits that are faults only while the inverter-fault bit (1) is set,
/// otherwise they are warnings.
const _faultIfInverterFault = {9, 10, 11, 16};

class InverterWarning {
  InverterWarning(this.bit, this.name, this.isFault);
  final int bit;
  final String name;
  final bool isFault;
}

List<InverterWarning> parseWarnings(String payload) {
  final bits = payload.trim();
  final inverterFault = bits.length > 1 && bits[1] == '1';
  final out = <InverterWarning>[];
  for (var i = 0; i < bits.length; i++) {
    if (bits[i] != '1') continue;
    final name = _warningNames[i];
    if (name == null) continue;
    final fault = _faultBits.contains(i) ||
        (inverterFault && _faultIfInverterFault.contains(i));
    out.add(InverterWarning(i, name, fault));
  }
  return out;
}

/// QFLAG – enable/disable flags.
const flagLabels = <String, String>{
  'a': 'Buzzer',
  'b': 'Overload bypass',
  'j': 'Power saving',
  'k': 'LCD returns to default page',
  'u': 'Overload auto restart',
  'v': 'Over‑temperature auto restart',
  'x': 'LCD backlight',
  'y': 'Beep on primary source interrupt',
  'z': 'Fault code record',
};

Map<String, bool> parseFlags(String payload) {
  final out = <String, bool>{};
  var enabled = true;
  for (final ch in payload.trim().split('')) {
    if (ch == 'E') {
      enabled = true;
    } else if (ch == 'D') {
      enabled = false;
    } else if (flagLabels.containsKey(ch)) {
      out[ch] = enabled;
    }
  }
  return out;
}

/// Parses QMCHGCR / QMUCHGCR replies ("010 020 030 ...").
List<int> parseCurrentOptions(String payload) => payload
    .trim()
    .split(RegExp(r'\s+'))
    .map(int.tryParse)
    .whereType<int>()
    .toList();

/// Setting command builders. Every one replies "(ACK" or "(NAK".
class Pi30Commands {
  static String outputPriority(int v) => 'POP${_two(v)}';
  static String chargerPriority(int v) => 'PCP${_two(v)}';
  static String inputRange(int v) => 'PGR${_two(v)}';
  static String batteryType(int v) => 'PBT${_two(v)}';
  static String bulkVoltage(double v) => 'PCVV${_volt(v)}';
  static String floatVoltage(double v) => 'PBFT${_volt(v)}';
  static String cutoffVoltage(double v) => 'PSDV${_volt(v)}';
  static String backToGridVoltage(double v) => 'PBCV${_volt(v)}';
  static String backToBatteryVoltage(double v) => 'PBDV${_volt(v)}';

  /// Max total (solar + utility) charge current.
  /// [threeDigit] uses the newer "MCHGC0100" format (needed above 99 A).
  static String maxChargeCurrent(int a, {int parallel = 0, bool threeDigit = false}) =>
      'MCHGC$parallel${a.toString().padLeft(threeDigit || a > 99 ? 3 : 2, '0')}';
  static String maxUtilityChargeCurrent(int a, {int parallel = 0, bool threeDigit = false}) =>
      'MUCHGC$parallel${a.toString().padLeft(threeDigit || a > 99 ? 3 : 2, '0')}';
  static String flag(String letter, bool enable) =>
      '${enable ? 'PE' : 'PD'}$letter';

  static String _two(int v) => v.toString().padLeft(2, '0');
  static String _volt(double v) => v.toStringAsFixed(1).padLeft(4, '0');
}
