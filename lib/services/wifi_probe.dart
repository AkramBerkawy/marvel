import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../protocol/pylontech.dart';
import '../protocol/pi30.dart';
import '../protocol/xdbms.dart';

/// Ports used by common WiFi↔serial modules and battery data loggers.
const probePorts = [
  8899, // HF/USR/Elfin modules, Solarman sticks
  502, // Modbus TCP
  23, // telnet-style bridges (ESP-Link, ser2net)
  4196, 26, 6000, 8000, 8001, 8888, 9000, 9999, 10000, 1234, 4001, 5000, 7777, 20108,
  80, 8080, // web UI
];

/// Default AP addresses of common modules, used when no gateway is known.
/// 192.168.16.254 is the Hi‑Link (HLK) module default used by BMS Meta batteries.
const fallbackHosts = ['192.168.16.254', '10.10.100.254', '192.168.4.1', '192.168.10.1', '11.11.11.254'];

enum ProbeKind { inverter, xd, pylontech, solarman, modbusTcp, web, unknownData, silent }

class ProbeResult {
  ProbeResult(this.host, this.port, this.kind, this.summary, {this.raw, this.bmsAddress, this.protocolVersion});
  final String host;
  final int port;
  final ProbeKind kind;
  final String summary;
  final List<int>? raw;
  final int? bmsAddress;
  final int? protocolVersion;

  bool get usable => isInverter || kind == ProbeKind.pylontech || kind == ProbeKind.xd;
  bool get isInverter => kind == ProbeKind.inverter;

  String get title => switch (kind) {
        ProbeKind.inverter => 'Inverter found (Axpert PI30 protocol)',
        ProbeKind.xd => 'Battery BMS found (BMS Meta protocol)',
        ProbeKind.pylontech => 'Battery BMS found (Pylontech protocol)',
        ProbeKind.solarman => 'Solarman‑type data logger',
        ProbeKind.modbusTcp => 'Modbus TCP device',
        ProbeKind.web => 'Web page',
        ProbeKind.unknownData => 'Answers with unknown data',
        ProbeKind.silent => 'Port open, no answer',
      };

  String report() {
    final b = StringBuffer('$host:$port  ${kind.name}  $summary');
    if (raw != null && raw!.isNotEmpty) b.write('\n    hex: ${hexDump(raw!, max: 96)}');
    return b.toString();
  }
}

String hexDump(List<int> b, {int max = 64}) {
  final s = b.take(max).map((e) => e.toRadixString(16).padLeft(2, '0')).join(' ');
  return b.length > max ? '$s … (${b.length} bytes)' : s;
}

String printable(List<int> b) =>
    String.fromCharCodes(b.map((c) => c >= 0x20 && c < 0x7F ? c : 0x2E));

class _Conn {
  _Conn(this.socket) {
    socket.listen((d) {
      rx.addAll(d);
      _sig?.complete();
      _sig = null;
    }, onError: (_) => closed = true, onDone: () => closed = true);
  }
  final Socket socket;
  final List<int> rx = [];
  bool closed = false;
  Completer<void>? _sig;

  /// Waits until [done] is satisfied or [t] elapses, returns received bytes.
  Future<List<int>> collect(Duration t, {bool Function(List<int>)? done}) async {
    final end = DateTime.now().add(t);
    while (!closed && !(done?.call(rx) ?? false)) {
      final left = end.difference(DateTime.now());
      if (left <= Duration.zero) break;
      _sig = Completer<void>();
      await _sig!.future.timeout(left, onTimeout: () {});
    }
    final out = List<int>.from(rx);
    rx.clear();
    return out;
  }

  void send(List<int> d) => socket.add(d);
  void close() => socket.destroy();
}

class WifiProbe {
  WifiProbe({this.connectTimeout = const Duration(milliseconds: 900), this.capacityHintAh = 200});
  final Duration connectTimeout;
  final double capacityHintAh;
  bool _cancel = false;

  void cancel() => _cancel = true;

  Future<List<ProbeResult>> scan(
    List<String> hosts, {
    List<int> ports = probePorts,
    void Function(String status)? onStatus,
    void Function(ProbeResult r)? onResult,
  }) async {
    _cancel = false;
    final results = <ProbeResult>[];
    for (final h in hosts) {
      for (final p in ports) {
        if (_cancel) return results;
        onStatus?.call('Trying $h:$p…');
        final r = await probe(h, p);
        if (r != null) {
          results.add(r);
          onResult?.call(r);
        }
      }
      // A host that answered on any port is the device – don't scan fallbacks.
      if (results.isNotEmpty) break;
    }
    return results;
  }

  Future<_Conn?> _connect(String host, int port) async {
    try {
      final s = await Socket.connect(host, port, timeout: connectTimeout);
      s.setOption(SocketOption.tcpNoDelay, true);
      return _Conn(s);
    } catch (_) {
      return null;
    }
  }

  /// Returns null when the port is closed.
  Future<ProbeResult?> probe(String host, int port) async {
    var c = await _connect(host, port);
    if (c == null) return null;
    try {
      // 1) Does it push data by itself?
      final unsolicited = await c.collect(const Duration(milliseconds: 700));
      if (_isSolarman(unsolicited)) {
        return ProbeResult(host, port, ProbeKind.solarman,
            'Sends Solarman V5 frames – needs the logger serial number.', raw: unsolicited);
      }

      if (port == 80) {
        return await _http(c, host, port);
      }

      List<int> lastReply = unsolicited;

      // 2) Axpert inverter (PI30): "QPI" -> "(PI30".
      for (final cmd in const ['QPI', 'QPIGS']) {
        if (c == null || c.closed) {
          c = await _connect(host, port);
          if (c == null) break;
        }
        c.send(buildPi30Frame(cmd));
        final reply = await c.collect(const Duration(milliseconds: 1500),
            done: (b) => b.contains(0x28) && b.lastIndexOf(0x0D) > b.indexOf(0x28));
        if (reply.isEmpty) continue;
        lastReply = reply;
        try {
          final text = decodePi30Reply(reply, verifyCrc: false);
          return ProbeResult(host, port, ProbeKind.inverter,
              cmd == 'QPI' ? 'Protocol $text' : 'Live data: ${text.length > 60 ? '${text.substring(0, 60)}…' : text}',
              raw: reply);
        } on Object catch (_) {
          if (printable(reply).contains('NAK')) {
            return ProbeResult(host, port, ProbeKind.inverter, 'Answers PI30 commands (NAK to $cmd)', raw: reply);
          }
        }
      }

      // 3) BMS Meta "XD" protocol (binary, CRC-checked).
      for (final (ver, adr) in const [(1, 1), (0, 1), (1, 0), (0, 0)]) {
        if (c == null || c.closed) {
          c = await _connect(host, port);
          if (c == null) break;
        }
        c.send(buildXdRead(version: ver, address: adr, register: XdReg.live));
        final reply = await c.collect(const Duration(milliseconds: 1300), done: (b) => extractXdFrame(b) != null);
        if (reply.isEmpty) continue;
        lastReply = reply;
        try {
          final f = decodeXdFrame(reply);
          final live = XdLive.parse(f.data);
          return ProbeResult(
            host, port, ProbeKind.xd,
            'Address $adr, generation $ver: ${live.voltage.toStringAsFixed(2)} V, '
            '${live.current.toStringAsFixed(1)} A, SOC ${live.soc} %, ${live.cellVoltages.length} cells',
            raw: reply, bmsAddress: adr, protocolVersion: ver,
          );
        } on Object catch (e) {
          if (extractXdFrame(reply) != null) {
            return ProbeResult(host, port, ProbeKind.unknownData,
                'BMS Meta‑style reply that could not be decoded ($e)', raw: reply);
          }
        }
      }

      // 4) Pylontech request (common addresses / versions).
      for (final (ver, adr) in const [(0x20, 2), (0x20, 1), (0x25, 2), (0x20, 0), (0x25, 1)]) {
        if (c == null || c.closed) {
          c = await _connect(host, port);
          if (c == null) break;
        }
        c.send(buildPylonFrame(
            version: ver, address: adr, cid2: PylonCid2.analog,
            info: adr.toRadixString(16).padLeft(2, '0').toUpperCase()));
        final reply = await c.collect(const Duration(milliseconds: 1300),
            done: (b) => b.contains(0x7E) && b.lastIndexOf(0x0D) > b.indexOf(0x7E));
        if (reply.isEmpty) continue;
        lastReply = reply;
        if (_isSolarman(reply)) {
          return ProbeResult(host, port, ProbeKind.solarman,
              'Answers with Solarman V5 frames – needs the logger serial number.', raw: reply);
        }
        try {
          final r = decodePylonReply(reply);
          final a = BmsAnalog.parse(r.info, capacityHintAh: capacityHintAh);
          return ProbeResult(
            host, port, ProbeKind.pylontech,
            'Address $adr, protocol v${ver == 0x25 ? '3.5' : '2.0'}: '
            '${a.voltage.toStringAsFixed(2)} V, ${a.current.toStringAsFixed(1)} A, '
            'SOC ${a.soc.round()} %, ${a.cellVoltages.length} cells',
            raw: reply, bmsAddress: adr, protocolVersion: ver,
          );
        } on Object catch (e) {
          if (reply.contains(0x7E)) {
            // Pylontech-shaped but not decodable (error code, other layout).
            return ProbeResult(host, port, ProbeKind.unknownData,
                'Pylontech‑style reply that could not be decoded ($e): ${printable(reply)}', raw: reply);
          }
        }
      }

      // 5) Modbus TCP: read 10 holding registers from unit 1.
      if (c == null || c.closed) c = await _connect(host, port);
      if (c != null) {
        c.send(const [0x00, 0x01, 0x00, 0x00, 0x00, 0x06, 0x01, 0x03, 0x00, 0x00, 0x00, 0x0A]);
        final m = await c.collect(const Duration(milliseconds: 1300), done: (b) => b.length >= 9);
        if (m.length >= 9 && m[2] == 0 && m[3] == 0 && (m[7] == 0x03 || m[7] == 0x83)) {
          return ProbeResult(host, port, ProbeKind.modbusTcp,
              m[7] == 0x83 ? 'Modbus TCP (exception ${m[8]})' : 'Modbus TCP – registers 0..9 readable',
              raw: m);
        }
        if (m.isNotEmpty) lastReply = m;
      }

      if (lastReply.isNotEmpty) {
        if (port == 8080 && printable(lastReply).contains('HTTP/')) {
          return ProbeResult(host, port, ProbeKind.web,
              'Web interface (open http://$host:$port in a browser)', raw: lastReply);
        }
        return ProbeResult(host, port, ProbeKind.unknownData, printable(lastReply), raw: lastReply);
      }
      return ProbeResult(host, port, ProbeKind.silent,
          'Accepts connections but stays silent (wrong protocol or baud rate on the bridge).');
    } finally {
      c?.close();
    }
  }

  Future<ProbeResult> _http(_Conn c, String host, int port) async {
    c.send(ascii.encode('GET / HTTP/1.0\r\nHost: $host\r\n\r\n'));
    final r = await c.collect(const Duration(milliseconds: 2000));
    final text = latin1.decode(r, allowInvalid: true);
    final title = RegExp(r'<title>(.*?)</title>', caseSensitive: false, dotAll: true)
        .firstMatch(text)
        ?.group(1)
        ?.trim();
    final server = RegExp(r'^Server:\s*(.*)$', multiLine: true, caseSensitive: false)
        .firstMatch(text)
        ?.group(1)
        ?.trim();
    final realm = RegExp(r'realm="([^"]*)"', caseSensitive: false).firstMatch(text)?.group(1);
    final parts = [
      if (title != null && title.isNotEmpty) 'title "$title"',
      if (server != null) 'server "$server"',
      if (realm != null) 'login "$realm"',
    ];
    return ProbeResult(host, port, ProbeKind.web,
        parts.isEmpty ? 'Web interface (open http://$host${port == 80 ? '' : ':$port'} in a browser)' : parts.join(', '),
        raw: Uint8List.fromList(r.take(160).toList()));
  }

  /// Hi‑Link module discovery used by BMS Meta: broadcast "hlk_dd" to UDP
  /// port 988; modules answer with a text containing their IP. Returns
  /// (ip, reply text) pairs.
  static Future<List<(String, String)>> discoverHiLink({String? gateway, Duration wait = const Duration(seconds: 2)}) async {
    final out = <(String, String)>[];
    RawDatagramSocket? sock;
    try {
      sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      sock.broadcastEnabled = true;
      final msg = ascii.encode('hlk_dd');
      for (final t in {'255.255.255.255', ?gateway}) {
        try {
          sock.send(msg, InternetAddress(t), 988);
        } catch (_) {}
      }
      final end = DateTime.now().add(wait);
      await for (final ev in sock.timeout(wait, onTimeout: (s) => s.close())) {
        if (ev == RawSocketEvent.read) {
          final d = sock.receive();
          if (d != null) {
            final text = latin1.decode(d.data, allowInvalid: true);
            if (!out.any((e) => e.$1 == d.address.address)) out.add((d.address.address, text));
          }
        }
        if (DateTime.now().isAfter(end)) break;
      }
    } catch (_) {
      // no network / broadcast not allowed
    } finally {
      sock?.close();
    }
    return out;
  }

  static bool _isSolarman(List<int> b) => b.length >= 11 && b[0] == 0xA5 && b.last == 0x15;
}
