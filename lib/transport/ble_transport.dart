import 'dart:async';

import 'package:flutter/services.dart';

import 'transport.dart';

const _ble = MethodChannel('marvel_manager/ble');

class BleDeviceInfo {
  BleDeviceInfo(this.address, this.name, this.rssi, this.likelyBms);
  final String address;
  final String name;
  final int rssi;
  final bool likelyBms;

  /// Scans for nearby BLE devices; BMS Meta batteries (name "XDZN…" or
  /// service FFF0) are listed first.
  static Future<List<BleDeviceInfo>> scan({Duration timeout = const Duration(seconds: 6)}) async {
    try {
      final r = await _ble.invokeListMethod<Map>('scan', {'timeoutMs': timeout.inMilliseconds}) ?? const [];
      return [
        for (final m in r)
          BleDeviceInfo(m['address'] as String, (m['name'] as String?) ?? '', (m['rssi'] as int?) ?? 0,
              m['likelyBms'] == true),
      ];
    } on MissingPluginException {
      return const [];
    } on PlatformException catch (e) {
      throw TransportException(e.message ?? e.code);
    }
  }
}

/// Bluetooth LE link to a BMS Meta ("XD") battery, implemented natively in
/// BleBridge.kt (service FFF0, notify FFF1, write FFF2).
class BleTransport extends Transport {
  BleTransport({required this.deviceAddress});

  /// MAC address; empty = first device that looks like a BMS Meta battery.
  final String deviceAddress;
  int? _handle;
  bool _reading = false;

  @override
  String get description => 'Bluetooth ${deviceAddress.isEmpty ? '(auto)' : deviceAddress}';

  @override
  bool get isOpen => _handle != null;

  @override
  Future<void> open() async {
    var address = deviceAddress;
    if (address.isEmpty) {
      final found = (await BleDeviceInfo.scan()).where((d) => d.likelyBms).toList();
      if (found.isEmpty) {
        throw TransportException('No BMS Meta battery found over Bluetooth (looking for "XDZN…")');
      }
      address = found.first.address;
    }
    try {
      _handle = await _ble.invokeMethod<int>('connect', {'address': address});
    } on PlatformException catch (e) {
      throw TransportException(e.message ?? e.code);
    } on MissingPluginException {
      throw TransportException('Bluetooth not available');
    }
    _readLoop();
  }

  Future<void> _readLoop() async {
    if (_reading) return;
    _reading = true;
    try {
      while (_handle != null) {
        try {
          final d = await _ble.invokeMethod<Uint8List>('read', {'handle': _handle, 'timeoutMs': 200});
          if (d != null && d.isNotEmpty) onBytes(d);
        } on PlatformException {
          await close();
        }
      }
    } finally {
      _reading = false;
    }
  }

  @override
  Future<void> close() async {
    final h = _handle;
    _handle = null;
    if (h != null) {
      try {
        await _ble.invokeMethod('disconnect', {'handle': h});
      } catch (_) {}
    }
  }

  @override
  Future<void> writeRaw(Uint8List data) async {
    final h = _handle;
    if (h == null) throw TransportException('Not connected');
    try {
      await _ble.invokeMethod('write', {'handle': h, 'data': data});
    } on PlatformException catch (e) {
      throw TransportException('Bluetooth write failed: ${e.message}');
    }
  }
}
