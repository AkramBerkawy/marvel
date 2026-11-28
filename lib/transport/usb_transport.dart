import 'dart:async';

import 'package:flutter/services.dart';

import 'transport.dart';

const _channel = MethodChannel('marvel_manager/usb');

enum UsbMode {
  /// USB↔RS232/RS485 adapter (CH340, CP210x, FTDI, PL2303, CDC‑ACM).
  serial,

  /// The inverter's own USB port (Voltronic HID, VID 0665 PID 5161).
  hid,
}

class UsbDeviceInfo {
  UsbDeviceInfo({
    required this.deviceName,
    required this.vendorId,
    required this.productId,
    required this.label,
    required this.isSerial,
    required this.isHid,
  });

  final String deviceName;
  final int vendorId;
  final int productId;
  final String label;
  final bool isSerial;
  final bool isHid;

  /// Stable key (deviceName changes after re-plugging).
  String get key => '${vendorId.toRadixString(16).padLeft(4, '0')}:'
      '${productId.toRadixString(16).padLeft(4, '0')}';

  static Future<List<UsbDeviceInfo>> list() async {
    try {
      final res = await _channel.invokeListMethod<Map>('list') ?? const [];
      return res
          .map((m) => UsbDeviceInfo(
                deviceName: m['deviceName'] as String,
                vendorId: m['vendorId'] as int,
                productId: m['productId'] as int,
                label: (m['label'] as String?) ?? 'USB device',
                isSerial: m['serial'] == true,
                isHid: m['hid'] == true,
              ))
          .toList();
    } on MissingPluginException {
      return const [];
    }
  }
}

/// USB transport implemented natively in MainActivity.kt.
class UsbTransport extends Transport {
  UsbTransport({required this.deviceKey, required this.mode, this.baudRate = 2400});

  /// "vvvv:pppp" or empty for the first matching device.
  final String deviceKey;
  final UsbMode mode;
  final int baudRate;

  int? _handle;
  bool _reading = false;

  @override
  String get description =>
      'USB ${mode == UsbMode.hid ? 'HID' : 'serial @ $baudRate'}'
      '${deviceKey.isEmpty ? '' : ' ($deviceKey)'}';

  @override
  bool get isOpen => _handle != null;

  @override
  Future<void> open() async {
    final devices = await UsbDeviceInfo.list();
    final candidates = devices.where((d) {
      if (deviceKey.isNotEmpty) return d.key == deviceKey;
      return mode == UsbMode.hid ? d.isHid : d.isSerial;
    }).toList();
    if (candidates.isEmpty) {
      throw TransportException(deviceKey.isEmpty
          ? 'No ${mode == UsbMode.hid ? 'inverter USB (HID)' : 'USB serial adapter'} found – check the OTG cable'
          : 'USB device $deviceKey not plugged in');
    }
    try {
      final h = await _channel.invokeMethod<int>('open', {
        'deviceName': candidates.first.deviceName,
        'mode': mode.name,
        'baudRate': baudRate,
      });
      _handle = h;
    } on PlatformException catch (e) {
      throw TransportException(e.message ?? e.code);
    }
    _readLoop();
  }

  Future<void> _readLoop() async {
    if (_reading) return;
    _reading = true;
    try {
      while (_handle != null) {
        final h = _handle!;
        try {
          final data = await _channel.invokeMethod<Uint8List>(
              'read', {'handle': h, 'timeoutMs': 150});
          if (data != null && data.isNotEmpty) onBytes(data);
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
        await _channel.invokeMethod('close', {'handle': h});
      } catch (_) {}
    }
  }

  @override
  Future<void> writeRaw(Uint8List data) async {
    final h = _handle;
    if (h == null) throw TransportException('Not connected');
    try {
      await _channel.invokeMethod('write', {'handle': h, 'data': data});
    } on PlatformException catch (e) {
      throw TransportException('USB write failed: ${e.message}');
    }
  }
}
