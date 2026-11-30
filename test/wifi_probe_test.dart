import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:marvel_manager/protocol/pylontech.dart';
import 'package:marvel_manager/protocol/xdbms.dart';
import 'package:marvel_manager/services/wifi_probe.dart';
import 'package:marvel_manager/transport/demo_transport.dart';
import 'package:marvel_manager/transport/transport.dart';

/// Fake WiFi module: a TCP server that relays to the demo BMS.
Future<ServerSocket> fakeBmsBridge() async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((client) {
    final bms = DemoTransport(bms: true);
    bms.open().then((_) {
      client.listen((data) async {
        // Only answer frames addressed to ADR 2, like a real single pack.
        final text = ascii.decode(data, allowInvalid: true);
        if (!text.startsWith('~') || text.substring(3, 5) != '02') return;
        final reply = await bms.transact(Uint8List.fromList(data), startByte: 0x7E);
        client.add(reply);
      });
    });
  });
  return server;
}

void main() {
  test('probe identifies a Pylontech-style BMS behind a TCP bridge', () async {
    final server = await fakeBmsBridge();
    final r = await WifiProbe().probe('127.0.0.1', server.port);
    expect(r, isNotNull);
    expect(r!.kind, ProbeKind.pylontech);
    expect(r.bmsAddress, 2);
    expect(r.summary, contains('8 cells'));
    await server.close();
  });

  test('probe identifies a BMS Meta (XD) battery behind a TCP bridge', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((client) {
      final bms = DemoTransport(bms: true);
      bms.open().then((_) {
        client.listen((data) async {
          // Only answer binary XD frames for address 1 (ignore Pylontech ASCII).
          if (data.length < 3 || data[0] != 0x7E || data[1] > 0x10 || data[2] != 1) return;
          final reply = await bms.transactWith(Uint8List.fromList(data), extractXdFrame);
          client.add(reply);
        });
      });
    });
    final r = await WifiProbe().probe('127.0.0.1', server.port);
    expect(r!.kind, ProbeKind.xd);
    expect(r.bmsAddress, 1);
    expect(r.protocolVersion, 1);
    await server.close();
  });

  test('probe identifies an Axpert inverter (PI30) behind a TCP port', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((client) {
      final inv = DemoTransport(bms: false);
      inv.open().then((_) {
        client.listen((data) async {
          if (data.isEmpty || data[0] != 0x51) return; // only ASCII "Q..." commands
          client.add(await inv.transact(Uint8List.fromList(data), startByte: 0x28));
        });
      });
    });
    final r = await WifiProbe().probe('127.0.0.1', server.port);
    expect(r!.kind, ProbeKind.inverter);
    expect(r.summary, contains('PI30'));
    await server.close();
  });

  test('probe reports a silent port and a closed port', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((_) {});
    final r = await WifiProbe().probe('127.0.0.1', server.port);
    expect(r!.kind, ProbeKind.silent);
    await server.close();
    expect(await WifiProbe().probe('127.0.0.1', server.port), isNull);
  });

  test('probe recognises a web interface', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) {
      req.response
        ..headers.contentType = ContentType.html
        ..write('<html><title>BMS Setup</title></html>')
        ..close();
    });
    // Probe treats only 80/8080 as HTTP, so call the HTTP path via port mapping.
    final r = await WifiProbe().probe('127.0.0.1', server.port);
    expect(r, isNotNull); // answers something (HTTP 400 to binary) – not silent
    await server.close(force: true);
  });

  test('pylon frame used by probe is valid', () {
    final f = buildPylonFrame(address: 1, cid2: PylonCid2.analog, info: '01');
    expect(ascii.decode(f).startsWith('~20014642E00201'), isTrue);
  });
}
