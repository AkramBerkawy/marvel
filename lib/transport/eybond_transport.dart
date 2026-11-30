import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'transport.dart';
import 'wifi.dart';

// Local link to the inverter's built-in EyBond WiFi module (SmartESS /
// WatchPower; its hotspot is named after the module PN, e.g. "E5000025…").
//
// The module never listens; it dials OUT to whatever server it is told:
//   1. we listen on TCP 8899
//   2. we announce  "set>server=<our ip>:8899;"  on UDP 58899 (unicast to
//      the module and broadcast), as the SmartESS app does in local mode
//   3. the module connects; we send a heartbeat (FC=1) and every 60 s after
//   4. PI30 commands travel inside FC=4 "forward to device" frames
//
// Frame: [tid:2][devcode:2][len:2 = total-6][devaddr:1][fc:1][payload], big-endian.
// Based on the community implementation arasuludag/tommatech-local-pi30.

const eybondTcpPort = 8899;
const eybondUdpPort = 58899;

Uint8List eybondFrame({required int tid, required int devcode, required int devaddr, required int fc, required List<int> payload}) {
  final total = 8 + payload.length;
  return Uint8List.fromList([
    tid >> 8 & 0xFF, tid & 0xFF,
    devcode >> 8 & 0xFF, devcode & 0xFF,
    (total - 6) >> 8 & 0xFF, (total - 6) & 0xFF,
    devaddr & 0xFF, fc & 0xFF,
    ...payload,
  ]);
}

Uint8List eybondHeartbeat(int tid, {int interval = 60, DateTime? now}) {
  final t = (now ?? DateTime.now()).toUtc();
  return eybondFrame(tid: tid, devcode: 0, devaddr: 1, fc: 1, payload: [
    (t.year - 2000) & 0xFF, t.month, t.day, t.hour, t.minute, t.second,
    interval >> 8 & 0xFF, interval & 0xFF,
  ]);
}

/// Splits complete EyBond frames off the front of [buf].
List<({int tid, int fc, Uint8List payload})> takeEybondFrames(List<int> buf) {
  final out = <({int tid, int fc, Uint8List payload})>[];
  while (buf.length >= 8) {
    final total = ((buf[4] << 8) | buf[5]) + 6;
    if (total < 8 || total > 4096) {
      buf.removeAt(0); // resync on garbage
      continue;
    }
    if (buf.length < total) break;
    out.add((
      tid: (buf[0] << 8) | buf[1],
      fc: buf[7],
      payload: Uint8List.fromList(buf.sublist(8, total)),
    ));
    buf.removeRange(0, total);
  }
  return out;
}

class EybondTransport extends Transport {
  /// [moduleHost] empty = the WiFi gateway (phone joined the module's hotspot).
  EybondTransport({
    this.moduleHost = '',
    this.devaddr = 0xFF,
    this.connectTimeout = const Duration(seconds: 75),
    this.log,
  });

  /// Optional step-by-step diagnostics.
  final void Function(String message)? log;

  /// UDP replies from the module (expected "rsp>server=1;").
  final List<String> udpReplies = [];
  void _log(String m) => log?.call(m);

  final String moduleHost;
  final int devaddr;
  final Duration connectTimeout;

  ServerSocket? _server;
  Socket? _socket;
  Timer? _heartbeat;
  int _tid = 0;
  final List<int> _buf = [];

  /// Module serial (PN) reported in the heartbeat reply.
  String? pn;

  @override
  String get description => 'Inverter WiFi module${moduleHost.isEmpty ? '' : ' $moduleHost'}';

  @override
  bool get isOpen => _socket != null;

  int _nextTid() => _tid = (_tid + 1) & 0xFFFF;

  @override
  Future<void> open() async {
    final wifi = await WifiInfo.bind();
    _log('WiFi: bound=${wifi.bound}, phone IP=${wifi.ip ?? '?'}, gateway=${wifi.gateway ?? '?'}, internet=${wifi.internet}');
    final host = moduleHost.isNotEmpty ? moduleHost : (wifi.gateway ?? '');
    final myIp = wifi.ip ?? await _guessLocalIp(host);
    _log('Module address: ${host.isEmpty ? '(unknown)' : host}, announcing phone IP: ${myIp ?? '(unknown)'}');
    if (host.isEmpty || myIp == null) {
      throw TransportException('Join the inverter\'s WiFi (E5000…) first');
    }
    try {
      _server = await ServerSocket.bind(InternetAddress.anyIPv4, eybondTcpPort, shared: true);
      _log('Listening on TCP $eybondTcpPort');
    } on SocketException catch (e) {
      _log('Cannot listen on TCP $eybondTcpPort: ${e.message}');
      throw TransportException('Cannot listen on port $eybondTcpPort: ${e.message}');
    }

    final connected = Completer<Socket>();
    final sub = _server!.listen((s) {
      _log('Incoming TCP connection from ${s.remoteAddress.address}:${s.remotePort}');
      if (!connected.isCompleted) {
        connected.complete(s);
      } else {
        s.destroy();
      }
    });

    // Keep announcing until the module dials in.
    final msg = ascii.encode('set>server=$myIp:$eybondTcpPort;');
    final parts = myIp.split('.');
    final targets = {host, if (parts.length == 4) '${parts[0]}.${parts[1]}.${parts[2]}.255', '255.255.255.255'};
    RawDatagramSocket? udp;
    Timer? announcer;
    try {
      udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      udp.broadcastEnabled = true;
      udp.listen((ev) {
        if (ev != RawSocketEvent.read) return;
        final d = udp!.receive();
        if (d == null) return;
        final text = latin1.decode(d.data, allowInvalid: true).trim();
        udpReplies.add('${d.address.address}: $text');
        _log('UDP reply from ${d.address.address}: "$text"');
      });
      var rounds = 0;
      void announce() {
        rounds++;
        for (final t in targets) {
          try {
            final n = udp!.send(msg, InternetAddress(t), eybondUdpPort);
            if (rounds <= 1) _log('Sent "${ascii.decode(msg)}" to $t:$eybondUdpPort (${n > 0 ? 'ok' : 'not sent'})');
          } catch (e) {
            if (rounds <= 1) _log('Send to $t failed: $e');
          }
        }
        if (rounds % 5 == 0) _log('Still waiting for the module to connect (${rounds * 3}s)…');
      }

      announce();
      announcer = Timer.periodic(const Duration(seconds: 3), (_) => announce());
      final s = await connected.future.timeout(connectTimeout);
      s.setOption(SocketOption.tcpNoDelay, true);
      _socket = s;
    } on TimeoutException {
      _log(udpReplies.isEmpty
          ? 'No UDP reply and no connection: the module did not hear or ignored the announcement.'
          : 'Module replied over UDP but never connected over TCP.');
      await sub.cancel();
      await _server?.close();
      _server = null;
      throw TransportException(
          'The inverter WiFi module did not connect back (announced $myIp:$eybondTcpPort to $host). '
          'Stay on its WiFi and keep the app open; it can take up to a minute.');
    } finally {
      announcer?.cancel();
      udp?.close();
    }

    _socket!.listen(_onData, onError: (_) => close(), onDone: close, cancelOnError: true);
    _send(eybondHeartbeat(_nextTid()));
    _heartbeat = Timer.periodic(const Duration(seconds: 60), (_) => _send(eybondHeartbeat(_nextTid())));
    // Give the heartbeat a moment to round-trip before the first command.
    await Future<void>.delayed(const Duration(milliseconds: 800));
  }

  void _send(Uint8List data) {
    try {
      _socket?.add(data);
    } catch (_) {}
  }

  void _onData(Uint8List data) {
    _buf.addAll(data);
    for (final f in takeEybondFrames(_buf)) {
      _log('Received frame fc=${f.fc}, ${f.payload.length} bytes');
      if (f.fc == 1) {
        // PN = leading printable run (14–18 chars depending on module).
        final s = latin1.decode(f.payload.take(20).takeWhile((c) => c >= 0x20 && c < 0x7F).toList()).trim();
        if (s.isNotEmpty) pn = s;
        _log('Heartbeat reply, module PN: ${s.isEmpty ? '?' : s}');
      } else if (f.fc == 4 && f.payload.isNotEmpty) {
        // Forwarded inverter reply "(....<crc>[CR]" – make sure it ends in CR
        // so the PI30 reader sees a complete frame.
        onBytes(f.payload);
        if (f.payload.last != 0x0D) onBytes(const [0x0D]);
      }
    }
  }

  @override
  Future<void> writeRaw(Uint8List data) async {
    if (_socket == null) throw TransportException('Not connected');
    _send(eybondFrame(tid: _nextTid(), devcode: 0x0994, devaddr: devaddr, fc: 4, payload: data));
    await _socket!.flush();
  }

  @override
  Future<void> close() async {
    _heartbeat?.cancel();
    _heartbeat = null;
    final s = _socket;
    _socket = null;
    s?.destroy();
    await _server?.close();
    _server = null;
  }

  static Future<String?> _guessLocalIp(String host) async {
    try {
      for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
        for (final a in i.addresses) {
          if (!a.isLoopback) return a.address;
        }
      }
    } catch (_) {}
    return null;
  }
}
