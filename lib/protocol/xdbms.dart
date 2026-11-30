// "XD" BMS protocol used by batteries managed with the BMS Meta app
// (package com.inuker.bluetooth.xundian). Derived from the app's
// CreateCtrDataHelper / PackDataFragment for interoperability.
//
// Binary frame (both directions):
//   7E | ver | addr | func | reg(2) | len(2) | data(len) | CRC16(2) | 0D
//   ver  : protocol generation, 0x00 (older) or 0x01 (newer)
//   func : 0x03 read, 0x06 write, 0x83/0x86 error replies
//   CRC  : Modbus CRC‑16 (init 0xFFFF, poly 0xA001) over 7E..data,
//          transmitted high byte first.
//
// Requests sent by the app (no data, or a generation‑specific tail):
//   v00 read : 7E 00 addr 03 reg 0000 CRC 0D
//   v01 read : 7E 01 addr 03 reg 0000 <tail> CRC 0D
//
// Independently documented (MIT) by the community from the Wattcycle app,
// same OEM "XDZN" (小电智能): https://github.com/qume/wattcycle_ble
//
// Transport: BLE service FFF0 (notify FFF1, write FFF2; write "HiLink" to
// FFFA first), the same frames through the vendor cloud for WiFi, and
// possibly the Hi‑Link WiFi module's transparent TCP port.

import 'dart:convert';
import 'dart:typed_data';

class XdException implements Exception {
  XdException(this.message);
  final String message;
  @override
  String toString() => message;
}

class XdReg {
  static const live = 140; // 0x8C cells, temps, current, voltage, SOC …
  static const status = 141; // 0x8D cell/temp alarm states, mode, MOSFETs
  static const deviceInfo = 146; // 0x92 version, name, serial (ASCII)
}

int xdCrc(List<int> data) {
  var crc = 0xFFFF;
  for (final b in data) {
    crc ^= b & 0xFF;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xA001 : crc >> 1;
    }
  }
  return crc;
}

Uint8List _hex(String s) {
  final out = Uint8List(s.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(s.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

String _h(int v, int bytes) => v.toRadixString(16).toUpperCase().padLeft(bytes * 2, '0');

/// Builds a read request exactly as BMS Meta does.
Uint8List buildXdRead({required int version, required int address, required int register, int head = 0x7E}) {
  final adr = _h(address, 1);
  final tail = version == 0
      ? ''
      : switch (register) {
          XdReg.live || XdReg.status => '0005${adr}00200020',
          XdReg.deviceInfo => '0000',
          _ => '0000',
        };
  final body = _hex('${_h(head, 1)}${_h(version, 1)}${adr}03${_h(register, 2)}0000$tail');
  final crc = xdCrc(body);
  return Uint8List.fromList([...body, crc >> 8, crc & 0xFF, 0x0D]);
}

/// Builds a write request (func 06) with [data].
Uint8List buildXdWrite({required int version, required int address, required int register, required List<int> data}) {
  final head = _hex('7E${_h(version, 1)}${_h(address, 1)}06${_h(register, 2)}${_h(data.length, 2)}');
  final body = [...head, ...data];
  final crc = xdCrc(body);
  return Uint8List.fromList([...body, crc >> 8, crc & 0xFF, 0x0D]);
}

class XdFrame {
  XdFrame(this.version, this.address, this.function, this.register, this.data);
  final int version;
  final int address;
  final int function;
  final int register;
  final Uint8List data;

  bool get isError => function & 0x80 != 0;
}

/// Finds one complete frame in [rx]; returns it (and how many bytes to drop)
/// or null if more data is needed. Garbage before the header (0x7E, or the
/// alternative 0x1E some firmwares use) is skipped.
({Uint8List frame, int consumed})? extractXdFrame(List<int> rx) {
  var i = 0;
  while (true) {
    while (i < rx.length && rx[i] != 0x7E && rx[i] != 0x1E) {
      i++;
    }
    if (i >= rx.length || rx.length - i < 11) return null;
    final len = (rx[i + 6] << 8) | rx[i + 7];
    final total = 11 + len;
    if (len > 4096) {
      i++;
      continue;
    }
    if (rx.length - i < total) return null;
    final f = rx.sublist(i, i + total);
    if (f.last == 0x0D && xdCrc(f.sublist(0, total - 3)) == ((f[total - 3] << 8) | f[total - 2])) {
      return (frame: Uint8List.fromList(f), consumed: i + total);
    }
    i++; // false start – keep scanning
  }
}

XdFrame decodeXdFrame(List<int> raw) {
  final r = extractXdFrame(raw);
  if (r == null) throw XdException('Incomplete or corrupt XD frame');
  final f = r.frame;
  final len = (f[6] << 8) | f[7];
  final fr = XdFrame(f[1], f[2], f[3], (f[4] << 8) | f[5], Uint8List.fromList(f.sublist(8, 8 + len)));
  if (fr.isError) {
    throw XdException('BMS rejected the request (function 0x${fr.function.toRadixString(16)})');
  }
  return fr;
}

int _u16(List<int> d, int o) => (d[o] << 8) | d[o + 1];
int _i32(List<int> d, int o) {
  final v = (d[o] << 24) | (d[o + 1] << 16) | (d[o + 2] << 8) | d[o + 3];
  return v >= 0x80000000 ? v - 0x100000000 : v;
}

/// Sign‑magnitude current: bit15 = negative, bit14 = "has one decimal"
/// (value in 0.1 A), otherwise whole amps; bits 13..0 = magnitude.
double xdCurrent(int w) {
  final mag = (w & 0x3FFF).toDouble();
  final v = (w & 0x4000) != 0 ? mag / 10.0 : mag;
  return (w & 0x8000) != 0 ? -v : v;
}

/// Register 140 – live pack data.
class XdLive {
  XdLive({
    required this.cellVoltages,
    required this.temperatures,
    required this.current,
    required this.voltage,
    required this.remainingAh,
    required this.fullAh,
    required this.cycles,
    required this.designAh,
    required this.soc,
    this.soh,
    this.balanceCurrent,
    this.remainingMinutes,
  });

  final List<double> cellVoltages; // V
  final List<double> temperatures; // °C
  final double current; // A, + charge
  final double voltage; // V
  final double remainingAh;
  final double fullAh;
  final int cycles;
  final double designAh;
  final int soc; // %
  final int? soh; // %
  final double? balanceCurrent; // A
  final int? remainingMinutes;

  /// Sensor names: the first two are MOSFET and PCB, the rest are cells.
  List<String> get temperatureNames => [
        for (var i = 0; i < temperatures.length; i++)
          i == 0 ? 'MOSFET' : (i == 1 ? 'PCB' : 'Cell temp ${i - 1}'),
      ];

  factory XdLive.parse(Uint8List d) {
    var p = 0;
    final n = d[p++];
    final cells = <double>[];
    for (var i = 0; i < n; i++, p += 2) {
      cells.add(_u16(d, p) / 1000.0);
    }
    final t = d[p++];
    final temps = <double>[];
    for (var i = 0; i < t; i++, p += 2) {
      temps.add((_u16(d, p) - 2730) / 10.0);
    }
    if (d.length < p + 14) throw XdException('Register 140 too short');
    final live = XdLive(
      cellVoltages: cells,
      temperatures: temps,
      current: xdCurrent(_u16(d, p)),
      voltage: _u16(d, p + 2) / 100.0,
      remainingAh: _u16(d, p + 4) / 10.0,
      fullAh: _u16(d, p + 6) / 10.0,
      cycles: _u16(d, p + 8),
      designAh: _u16(d, p + 10) / 10.0,
      soc: _u16(d, p + 12),
      soh: d.length >= p + 16 ? _u16(d, p + 14) : null,
      balanceCurrent: d.length >= p + 14 + 18 ? xdCurrent(_u16(d, p + 14 + 16)) : null,
      remainingMinutes: d.length >= p + 14 + 10 ? _i32(d, p + 14 + 6) : null,
    );
    return live;
  }
}

enum XdMode {
  idle('Idle'),
  charging('Charging'),
  discharging('Discharging'),
  precharge('Pre‑charge'),
  unknown('—');

  const XdMode(this.label);
  final String label;
}

/// Register 141 – alarm states, mode and MOSFETs.
class XdStatus {
  XdStatus({
    required this.cellStates,
    required this.tempStates,
    required this.mode,
    required this.chargeMos,
    required this.dischargeMos,
    required this.raw,
    this.protect1 = 0,
    this.protect2 = 0,
    this.faults = 0,
    this.warn1 = 0,
    this.warn2 = 0,
  });

  /// Status register 1 / 2 (protections), 5 (faults), warning registers.
  final int protect1, protect2, faults, warn1, warn2;

  static const _protect1 = [
    'Cell over‑charge protection',
    'Cell over‑discharge protection',
    'Pack over‑charge protection',
    'Pack over‑discharge protection',
    'Charge over‑current protection',
    'Discharge over‑current protection',
    'Hardware protection',
    'Charge voltage high',
  ];
  static const _protect2 = [
    'Charge high‑temperature protection',
    'Discharge high‑temperature protection',
    'Charge low‑temperature protection',
    'Discharge low‑temperature protection',
    'MOSFET high‑temperature protection',
    'Ambient high‑temperature protection',
    'Ambient low‑temperature protection',
  ];
  static const _faults = ['Cell fault', 'Charge MOSFET fault', 'Discharge MOSFET fault', 'Temperature sensor fault'];

  static List<String> _bits(int v, List<String> names, [String suffix = '']) =>
      [for (var b = 0; b < names.length; b++) if (v & (1 << b) != 0) '${names[b]}$suffix'];

  final List<int> cellStates; // 0 = normal
  final List<int> tempStates;
  final XdMode mode;
  final bool? chargeMos;
  final bool? dischargeMos;
  final Uint8List raw;

  List<String> get messages => [
        ..._bits(faults, _faults),
        ..._bits(protect1, _protect1),
        ..._bits(protect2, _protect2),
        ..._bits(warn1, _protect1.map((e) => e.replaceAll(' protection', '')).toList(), ' (warning)'),
        ..._bits(warn2, _protect2.map((e) => e.replaceAll(' protection', '')).toList(), ' (warning)'),
        for (var i = 0; i < cellStates.length; i++)
          if (cellStates[i] != 0) 'Cell ${i + 1} alarm (code ${cellStates[i]})',
        for (var i = 0; i < tempStates.length; i++)
          if (tempStates[i] != 0) 'Temperature ${i + 1} alarm (code ${tempStates[i]})',
      ];

  factory XdStatus.parse(Uint8List d) {
    var p = 0;
    final n = d[p++];
    final cells = d.sublist(p, p + n).toList();
    p += n;
    final t = d[p++];
    final temps = d.sublist(p, p + t).toList();
    p += t;
    XdMode mode = XdMode.unknown;
    bool? chg, dis;
    if (d.length > p + 3) {
      mode = switch (d[p + 3]) {
        0 => XdMode.idle,
        1 => XdMode.charging,
        2 => XdMode.discharging,
        3 => XdMode.precharge,
        _ => XdMode.unknown,
      };
    }
    if (d.length > p + 6) {
      // BMS Meta reads the MOSFET state from status register 3.
      final mos = d[p + 6] & 0x0F;
      chg = mos & 0x02 != 0;
      dis = mos & 0x04 != 0;
    }
    int at(int o) => d.length > p + o ? d[p + o] : 0;
    return XdStatus(
      cellStates: cells,
      tempStates: temps,
      mode: mode,
      chargeMos: chg,
      dischargeMos: dis,
      raw: d,
      protect1: at(4),
      protect2: at(5),
      faults: at(8),
      warn1: at(11),
      warn2: at(12),
    );
  }
}

/// Register 146 – identification strings.
class XdInfo {
  XdInfo(this.softwareVersion, this.deviceName, this.serial);
  final String softwareVersion;

  /// Manufacturer / device name field.
  final String deviceName;
  final String serial;

  factory XdInfo.parse(Uint8List d) {
    String s(int a, int b) => b > d.length || a >= d.length
        ? ''
        : latin1.decode(d.sublist(a, b < d.length ? b : d.length).where((c) => c >= 0x20 && c < 0x7F).toList()).trim();
    return XdInfo(s(0, 20), s(20, 40), s(40, 60));
  }
}
