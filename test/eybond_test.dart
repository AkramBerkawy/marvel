import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:marvel_manager/services/device_service.dart';
import 'package:marvel_manager/services/inverter_service.dart';
import 'package:marvel_manager/transport/demo_transport.dart';
import 'package:marvel_manager/transport/eybond_transport.dart';

/// Simulated EyBond WiFi module: waits for "set>server=IP:PORT;" on UDP
/// 58899, dials back, answers heartbeats with its PN and relays FC=4
/// payloads to the demo inverter.
Future<RawDatagramSocket> fakeModule({String pn = 'E50000253598707553', int dropAfterHeartbeat = 0}) async {
  final udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, eybondUdpPort);
  var dialed = false;
  var drops = dropAfterHeartbeat;
  udp.listen((ev) async {
    if (ev != RawSocketEvent.read) return;
    final d = udp.receive();
    if (d == null || dialed) return;
    final m = RegExp(r'set>server=([\d.]+):(\d+);').firstMatch(ascii.decode(d.data));
    if (m == null) return;
    udp.send(ascii.encode('rsp>server=2;'), d.address, d.port);
    dialed = true;
    final s = await Socket.connect(m.group(1)!, int.parse(m.group(2)!));
    final inv = DemoTransport(bms: false);
    await inv.open();
    final buf = <int>[];
    s.listen((data) async {
      buf.addAll(data);
      for (final f in takeEybondFrames(buf)) {
        if (f.fc == 1) {
          s.add(eybondFrame(tid: f.tid, devcode: 0x0102, devaddr: 1, fc: 1, payload: ascii.encode(pn)));
          if (drops > 0) {
            // Like the user's unit: hang up right after the heartbeat, dial again later.
            drops--;
            await s.flush();
            s.destroy();
            dialed = false;
          }
        } else if (f.fc == 4) {
          final reply = await inv.transact(f.payload, startByte: 0x28);
          s.add(eybondFrame(tid: f.tid, devcode: 0x0994, devaddr: 0xFF, fc: 4, payload: reply));
        }
      }
    });
  });
  return udp;
}

void main() {
  test('frame header matches the community implementation', () {
    final f = eybondFrame(tid: 1, devcode: 0x0994, devaddr: 0xFF, fc: 4, payload: [1, 2, 3]);
    // total 11 -> wire length 5
    expect(f.sublist(0, 8), [0, 1, 0x09, 0x94, 0, 5, 0xFF, 4]);
    final hb = eybondHeartbeat(7, now: DateTime.utc(2026, 11, 30, 9, 26, 56));
    expect(hb, [0, 7, 0, 0, 0, 10, 1, 1, 26, 11, 30, 9, 26, 56, 0, 60]);
    final buf = [...f, ...hb, 0, 9];
    final frames = takeEybondFrames(buf);
    expect(frames.map((e) => e.fc), [4, 1]);
    expect(buf, [0, 9]); // partial frame kept
  });

  test('inverter service talks PI30 through a simulated EyBond module', () async {
    final udp = await fakeModule();
    final t = EybondTransport(moduleHost: '127.0.0.1', connectTimeout: const Duration(seconds: 10));
    final s = InverterService();
    await s.connect(t);
    expect(s.state, LinkState.connected, reason: s.lastError);
    expect(s.protocolId, 'PI30');
    expect(s.status, isNotNull);
    expect(t.pn, 'E50000253598707553');
    expect((await s.set('POP02')).ok, isTrue);
    await s.disconnect();
    udp.close();
  });

  test('survives the module hanging up after the first heartbeat', () async {
    final udp = await fakeModule(dropAfterHeartbeat: 1);
    final log = <String>[];
    final t = EybondTransport(moduleHost: '127.0.0.1', connectTimeout: const Duration(seconds: 10), log: log.add);
    final s = InverterService();
    await s.connect(t);
    expect(s.state, LinkState.connected, reason: '${s.lastError}\n${log.join('\n')}');
    expect(s.status, isNotNull);
    expect(log.any((l) => l.contains('Connection closed by the module')), isTrue);
    expect(log.any((l) => l.contains('Incoming TCP connection #2')), isTrue);
    expect(t.udpReplies.first, contains('rsp>server=2;'));
    await s.disconnect();
    udp.close();
  });
}
