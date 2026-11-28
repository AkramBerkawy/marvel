import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:marvel_manager/protocol/pi30.dart';
import 'package:marvel_manager/protocol/pylontech.dart';

String hex(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

void main() {
  group('PI30', () {
    test('CRC matches well-known command frames', () {
      expect(hex(buildPi30Frame('QPIGS')), '${hex(ascii.encode('QPIGS'))}b7a90d');
      expect(hex(buildPi30Frame('QMOD')), '${hex(ascii.encode('QMOD'))}49c10d');
      expect(hex(buildPi30Frame('QPIRI')), '${hex(ascii.encode('QPIRI'))}f8540d');
      expect(hex(buildPi30Frame('QPIWS')), '${hex(ascii.encode('QPIWS'))}b4da0d');
    });

    test('decodes reply with CRC and rejects NAK', () {
      final f = buildPi30Frame('(B');
      expect(decodePi30Reply(f), 'B');
      expect(() => decodePi30Reply(buildPi30Frame('(NAK')), throwsA(isA<Pi30Exception>()));
    });

    test('decodes reply with HID zero padding', () {
      final f = [...buildPi30Frame('(ACK'), 0, 0, 0];
      expect(decodePi30Reply(f), 'ACK');
    });

    test('parses QPIGS', () {
      const r = '230.0 49.9 230.0 49.9 0322 0244 006 359 26.20 012 085 0037 02.4 289.1 26.24 00000 00110110 00 01 00695 010';
      final s = InverterStatus.parse(r);
      expect(s.gridVoltage, 230.0);
      expect(s.outputActivePower, 244);
      expect(s.batteryVoltage, 26.20);
      expect(s.batteryChargeCurrent, 12);
      expect(s.batteryCapacity, 85);
      expect(s.pv1Voltage, 289.1);
      expect(s.pv1Power, 695);
      expect(s.sccCharging, isTrue);
      expect(s.charging, isTrue);
      expect(s.acCharging, isFalse);
      final s2 = s.withPv2('03.1 250.2 00780');
      expect(s2.hasPv2, isTrue);
      expect(s2.pvTotalPower, 695 + 780);
    });

    test('parses QPIRI', () {
      const r = '230.0 26.0 230.0 50.0 26.0 6000 6000 24.0 25.0 24.0 28.4 27.2 2 30 120 0 2 1 9 01 0 0 27.0 0 1';
      final st = InverterSettings.parse(r);
      expect(st.batteryRatingVoltage, 24.0);
      expect(st.batteryBulkVoltage, 28.4);
      expect(st.batteryType, 2);
      expect(st.maxChargeCurrent, 120);
      expect(st.outputSourcePriority, 2);
      expect(st.chargerSourcePriority, 1);
      expect(st.batteryRedischargeVoltage, 27.0);
    });

    test('parses warnings and flags', () {
      final w = parseWarnings('00000000000100000000000000000000');
      expect(w.single.name, 'Battery voltage high');
      expect(w.single.isFault, isFalse);
      final f = parseFlags('EakxyzDbjuv');
      expect(f['a'], isTrue);
      expect(f['b'], isFalse);
      expect(f['z'], isTrue);
    });

    test('setting command formats', () {
      expect(Pi30Commands.outputPriority(2), 'POP02');
      expect(Pi30Commands.chargerPriority(3), 'PCP03');
      expect(Pi30Commands.bulkVoltage(28.4), 'PCVV28.4');
      expect(Pi30Commands.backToBatteryVoltage(0), 'PBDV00.0');
      expect(Pi30Commands.maxChargeCurrent(60), 'MCHGC060');
      expect(Pi30Commands.maxChargeCurrent(60, threeDigit: true), 'MCHGC0060');
      expect(Pi30Commands.maxChargeCurrent(120), 'MCHGC0120');
      expect(Pi30Commands.maxUtilityChargeCurrent(30), 'MUCHGC030');
      expect(Pi30Commands.flag('a', false), 'PDa');
    });
  });

  group('Pylontech', () {
    test('builds the reference analog request', () {
      final f = buildPylonFrame(address: 2, cid2: PylonCid2.analog, info: '02');
      expect(ascii.decode(f), '~20024642E00202FD33\r');
    });

    test('length checksum', () {
      expect(pylonLengthField(0), 0x0000);
      expect(pylonLengthField(2), 0xE002);
      expect(pylonLengthField(0x12), 0xD012);
    });

    test('parses analog reply with address byte', () {
      final b = BytesBuilder();
      void u8(int v) => b.addByte(v & 0xFF);
      void u16(int v) {
        u8(v >> 8);
        u8(v);
      }

      u8(0); // dataflag
      u8(2); // address
      u8(8);
      for (final mv in [3301, 3305, 3299, 3310, 3302, 3300, 3304, 3298]) {
        u16(mv);
      }
      u8(2);
      u16(2731 + 251);
      u16(2731 + 243);
      u16((-1250) & 0xFFFF); // -12.5 A in 10 mA units
      u16(26419);
      u16(15000); // 150 Ah in 10 mAh units
      u8(2);
      u16(20000); // 200 Ah in 10 mAh units
      u16(57);
      final info = b.toBytes();
      final reply = buildPylonFrame(
          address: 2,
          cid2: 0,
          info: info.map((e) => e.toRadixString(16).padLeft(2, '0')).join().toUpperCase());
      final r = decodePylonReply(reply);
      final a = BmsAnalog.parse(r.info, capacityHintAh: 200);
      expect(a.hasAddressByte, isTrue);
      expect(a.cellVoltages.length, 8);
      expect(a.maxCell, closeTo(3.310, 1e-9));
      expect(a.cellDelta, closeTo(0.012, 1e-9));
      expect(a.temperatures.first, closeTo(25.1, 1e-9));
      expect(a.current, closeTo(-12.5, 1e-9));
      expect(a.voltage, closeTo(26.419, 1e-9));
      expect(a.soc, closeTo(75, 1e-9));
      expect(a.cycles, 57);
    });

    test('detects genuine Pylontech units (100 mA, mAh)', () {
      final b = BytesBuilder();
      void u16(int v) => b.add([(v >> 8) & 0xFF, v & 0xFF]);
      b.add([0, 2, 4]);
      for (var i = 0; i < 4; i++) {
        u16(3300);
      }
      b.addByte(1);
      u16(2731 + 200);
      u16((-125) & 0xFFFF); // -12.5 A in 100 mA units
      u16(13210); // mV
      u16(37500); // 37.5 Ah in mAh
      b.addByte(2);
      u16(50000); // 50 Ah in mAh
      u16(12);
      final a = BmsAnalog.parse(b.toBytes(), capacityHintAh: 50);
      expect(a.totalAh, closeTo(50, 1e-9));
      expect(a.current, closeTo(-12.5, 1e-9));
      expect(a.voltage, closeTo(13.21, 1e-9));
      expect(a.soc, closeTo(75, 1e-9));
    });

    test('detects 10 mV pack voltage', () {
      final b = BytesBuilder();
      void u16(int v) => b.add([(v >> 8) & 0xFF, v & 0xFF]);
      b.add([0, 1, 8]);
      for (var i = 0; i < 8; i++) {
        u16(3300);
      }
      b.addByte(0);
      u16(500);
      u16(2640); // 26.40 V in 10 mV
      u16(10000);
      b.addByte(2);
      u16(20000);
      u16(1);
      final a = BmsAnalog.parse(b.toBytes(), capacityHintAh: 200);
      expect(a.voltage, closeTo(26.4, 1e-9));
      expect(a.current, closeTo(5, 1e-9));
    });

    test('reports BMS error codes', () {
      final reply = buildPylonFrame(address: 2, cid2: 0x04);
      expect(() => decodePylonReply(reply), throwsA(isA<PylonException>()));
    });
  });
}
