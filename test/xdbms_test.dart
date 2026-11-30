import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:marvel_manager/protocol/xdbms.dart';
import 'package:marvel_manager/services/battery_service.dart';
import 'package:marvel_manager/services/device_service.dart';
import 'package:marvel_manager/transport/demo_transport.dart';

Uint8List hex(String s) =>
    Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);

String toHex(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join().toUpperCase();

/// A real 212-byte frame embedded in the BMS Meta app (register 0x32).
const appFrame = '7E040103003200C90207D02E7C00000009006400000C800E1009600D480E100C80001E01F40014001EEA600005C1E3CBB8C03203E805DC01F403C405DC01F440004BB8403203E805DC01F403E805DC01F400000000000000000000000000100018000400001E01F400140D480DAC0B54000000000000168016EE16084064538840320014001E0001000A780ADC0A780B0E0B0E0AAA070AAA0AAA0AAA0AAA0AAA0AAA000AF00C1C08FC00050023000009C40AF0089801F401F401F4009100910091000A000A000000001E0064000A466400B3450D';

void main() {
  test('CRC matches a real frame from the BMS Meta app', () {
    final f = hex(appFrame);
    expect(f.length, 212);
    final r = extractXdFrame(f);
    expect(r, isNotNull);
    final fr = decodeXdFrame(f);
    expect(fr.version, 4);
    expect(fr.address, 1);
    expect(fr.register, 0x32);
    expect(fr.data.length, 201);
  });

  test('read requests are byte-identical to the app', () {
    // CreateCtrDataHelper.getXDReadDataByLocNumber("01", 140, "00")
    final v0 = toHex(buildXdRead(version: 0, address: 1, register: 140));
    expect(v0.startsWith('7E000103008C0000'), isTrue);
    expect(v0.endsWith('0D'), isTrue);
    // getNewXDReadDataByLocNumber("01", 140, "01", "0005" + "01" + "00200020")
    final v1 = toHex(buildXdRead(version: 1, address: 1, register: 140));
    expect(v1.startsWith('7E010103008C00000005010020002'), isTrue);
    final body = hex(v1.substring(0, v1.length - 6));
    final crc = xdCrc(body);
    expect(v1.substring(v1.length - 6, v1.length - 2), crc.toRadixString(16).padLeft(4, '0').toUpperCase());
  });

  test('frame extraction copes with 0x0D inside data and leading garbage', () {
    // Cell voltage 0x0D48 (3400 mV) contains 0x0D.
    final data = [1, 0x0D, 0x48, 0];
    final body = [0x7E, 1, 1, 3, 0, 0x8C, 0, data.length, ...data];
    final c = xdCrc(body);
    final frame = [...body, c >> 8, c & 0xFF, 0x0D];
    expect(extractXdFrame([0x00, 0x0D, ...frame.sublist(0, 6)]), isNull);
    final r = extractXdFrame([0x00, 0x0D, ...frame, 0x55]);
    expect(r!.consumed, 2 + frame.length);
  });

  test('parses live data and status', () {
    final d = BytesBuilder();
    void u16(int v) => d.add([(v >> 8) & 0xFF, v & 0xFF]);
    d.addByte(2);
    u16(3301);
    u16(3312);
    d.addByte(1);
    u16(2730 + 251);
    u16(0x8000 | 0x4000 | 125); // -12.5 A
    u16(2650); // 26.50 V
    u16(1500); // 150.0 Ah
    u16(2000);
    u16(42);
    u16(2000);
    u16(75);
    final live = XdLive.parse(d.toBytes());
    expect(live.cellVoltages, [3.301, 3.312]);
    expect(live.temperatures.single, closeTo(25.1, 1e-9));
    expect(live.current, closeTo(-12.5, 1e-9));
    expect(live.voltage, closeTo(26.5, 1e-9));
    expect(live.remainingAh, 150);
    expect(live.cycles, 42);
    expect(live.soc, 75);

    final st = XdStatus.parse(Uint8List.fromList([2, 0, 1, 1, 0, 0, 0, 0, 2, 0, 0, 0x04]));
    expect(st.mode, XdMode.discharging);
    expect(st.chargeMos, isFalse);
    expect(st.dischargeMos, isTrue);
    expect(st.messages, ['Cell 2 alarm (code 1)']);
  });

  test('current decimal flag and status registers (community spec)', () {
    expect(xdCurrent(0x8000 | 0x4000 | 125), closeTo(-12.5, 1e-9));
    expect(xdCurrent(0x0000 | 12), 12); // no decimal flag: whole amps
    expect(xdCurrent(0x8000 | 7), -7);
    // 1 cell, 2 temps, then: chgCur, volt, disCur, mode, st1, st2, st3, rsv, st5, rsv, rsv, warn1, warn2
    final st = XdStatus.parse(Uint8List.fromList([1, 0, 2, 0, 0, 0, 0, 0, 2, 0x10, 0x01, 0x06, 0, 0x02, 0, 0, 0x01, 0]));
    expect(st.mode, XdMode.discharging);
    expect(st.chargeMos, isTrue);
    expect(st.messages, containsAll([
      'Charge MOSFET fault',
      'Charge over‑current protection',
      'Charge high‑temperature protection',
      'Cell over‑charge (warning)',
    ]));
  });

  test('accepts the alternative 0x1E header', () {
    final req = buildXdRead(version: 0, address: 1, register: 140, head: 0x1E);
    expect(req.first, 0x1E);
    expect(extractXdFrame([0x55, ...req]), isNotNull);
  });

  test('battery service reads the simulated XD battery', () async {
    final b = BatteryService()
      ..protocol = BmsProtocol.xd
      ..address = 1;
    await b.connect(DemoTransport(bms: true));
    expect(b.state, LinkState.connected);
    expect(b.xdVersion, 1);
    final a = b.analog!;
    expect(a.cellVoltages.length, 8);
    expect(a.temperatures.length, 4);
    expect(a.soh, 99);
    expect(a.chargeMos, isTrue);
    expect(a.modeLabel, 'Charging');
    expect(b.info!.deviceName, 'ML200-25.6-W01');
    await b.disconnect();
  });
}
