import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'transport.dart';
import 'wifi.dart';

/// Raw TCP socket to a WiFi/Ethernet ↔ serial bridge (Elfin EW11, USR-W610,
/// ESP-Link, ser2net, ...). The bridge must be in transparent "TCP server"
/// mode with the device's serial settings (inverter 2400 8N1, BMS 9600 8N1).
class TcpTransport extends Transport {
  TcpTransport(this.host, this.port);
  final String host;
  final int port;
  Socket? _socket;
  StreamSubscription<Uint8List>? _sub;

  @override
  String get description => 'TCP $host:$port';

  @override
  bool get isOpen => _socket != null;

  @override
  Future<void> open() async {
    // Serial bridges live on WiFi; make sure Android doesn't route the
    // socket over mobile data when the WiFi has no internet.
    await WifiInfo.bind();
    try {
      final s = await Socket.connect(host, port, timeout: const Duration(seconds: 5));
      s.setOption(SocketOption.tcpNoDelay, true);
      _socket = s;
      _sub = s.listen(onBytes, onError: (_) => close(), onDone: close, cancelOnError: true);
    } on SocketException catch (e) {
      throw TransportException('Cannot connect to $host:$port – ${e.osError?.message ?? e.message}');
    }
  }

  @override
  Future<void> close() async {
    final s = _socket;
    _socket = null;
    await _sub?.cancel();
    _sub = null;
    s?.destroy();
  }

  @override
  Future<void> writeRaw(Uint8List data) async {
    final s = _socket;
    if (s == null) throw TransportException('Not connected');
    s.add(data);
    await s.flush();
  }
}
