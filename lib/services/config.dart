import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'battery_service.dart';

import '../transport/ble_transport.dart';
import '../transport/demo_transport.dart';
import '../transport/eybond_transport.dart';
import '../transport/tcp_transport.dart';
import '../transport/transport.dart';
import '../transport/usb_transport.dart';

enum LinkType {
  demo('Demo (simulated)'),
  eybond('Inverter built‑in WiFi (SmartESS / WatchPower)'),
  tcp('WiFi / LAN bridge (TCP)'),
  usbSerial('USB‑serial adapter (OTG)'),
  usbHid('Inverter USB port (OTG)'),
  ble('Bluetooth (BMS Meta battery)');

  const LinkType(this.label);
  final String label;
}

class LinkConfig {
  LinkConfig({
    this.type = LinkType.demo,
    this.host = '192.168.1.100',
    this.port = 8899,
    this.usbDevice = '',
    required this.baudRate,
  });

  LinkType type;
  String host;
  int port;
  String usbDevice;
  int baudRate;

  Transport createTransport({required bool bms}) => switch (type) {
        LinkType.demo => DemoTransport(bms: bms),
        LinkType.tcp => TcpTransport(host, port),
        LinkType.eybond => EybondTransport(moduleHost: eybondHost, devaddr: eybondAddr),
        LinkType.usbSerial =>
          UsbTransport(deviceKey: usbDevice, mode: UsbMode.serial, baudRate: baudRate),
        LinkType.usbHid => UsbTransport(deviceKey: usbDevice, mode: UsbMode.hid),
        LinkType.ble => BleTransport(deviceAddress: usbDevice),
      };

  /// The inverter WiFi module's IP; empty = the WiFi gateway (on its hotspot).
  String eybondHost = '';

  /// RS485 address the module forwards to (0xFF works on most units).
  int eybondAddr = 0xFF;

  Map<String, dynamic> toJson() => {
        'eybondHost': eybondHost,
        'eybondAddr': eybondAddr,
        'type': type.name,
        'host': host,
        'port': port,
        'usbDevice': usbDevice,
        'baudRate': baudRate,
      };

  factory LinkConfig.fromJson(Map<String, dynamic> j, {required int defaultBaud}) => LinkConfig(
        type: LinkType.values.firstWhere((t) => t.name == j['type'], orElse: () => LinkType.demo),
        host: j['host'] as String? ?? '192.168.1.100',
        port: j['port'] as int? ?? 8899,
        usbDevice: j['usbDevice'] as String? ?? '',
        baudRate: j['baudRate'] as int? ?? defaultBaud,
      )
        ..eybondHost = j['eybondHost'] as String? ?? ''
        ..eybondAddr = j['eybondAddr'] as int? ?? 0xFF;
}

enum BatterySource {
  inverter('From inverter only'),
  bms('Battery BMS (direct connection)');

  const BatterySource(this.label);
  final String label;
}

class AppConfig {
  AppConfig({
    required this.inverter,
    required this.battery,
    this.batterySource = BatterySource.inverter,
    this.bmsProtocol = BmsProtocol.pylontech,
    this.bmsAddress = 2,
    this.bmsProtocolVersion = 0x20,
    this.pollSeconds = 5,
    this.batteryCapacityAh = 200,
    this.batteryNominalVoltage = 25.6,
    this.autoConnect = true,
  });

  LinkConfig inverter;
  LinkConfig battery;
  BatterySource batterySource;
  BmsProtocol bmsProtocol;
  int bmsAddress;
  int bmsProtocolVersion;
  int pollSeconds;
  double batteryCapacityAh;
  double batteryNominalVoltage;
  bool autoConnect;

  static const _key = 'app_config_v1';

  static AppConfig defaults() => AppConfig(
        inverter: LinkConfig(baudRate: 2400),
        battery: LinkConfig(baudRate: 9600, port: 8898),
      );

  static Future<AppConfig> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null) return defaults();
      final j = jsonDecode(raw) as Map<String, dynamic>;
      return AppConfig(
        inverter: LinkConfig.fromJson(j['inverter'] as Map<String, dynamic>, defaultBaud: 2400),
        battery: LinkConfig.fromJson(j['battery'] as Map<String, dynamic>, defaultBaud: 9600),
        batterySource: BatterySource.values
            .firstWhere((s) => s.name == j['batterySource'], orElse: () => BatterySource.inverter),
        bmsProtocol: BmsProtocol.values
            .firstWhere((p) => p.name == j['bmsProtocol'], orElse: () => BmsProtocol.pylontech),
        bmsAddress: j['bmsAddress'] as int? ?? 2,
        bmsProtocolVersion: j['bmsProtocolVersion'] as int? ?? 0x20,
        pollSeconds: j['pollSeconds'] as int? ?? 5,
        batteryCapacityAh: (j['batteryCapacityAh'] as num?)?.toDouble() ?? 200,
        batteryNominalVoltage: (j['batteryNominalVoltage'] as num?)?.toDouble() ?? 25.6,
        autoConnect: j['autoConnect'] as bool? ?? true,
      );
    } catch (_) {
      return defaults();
    }
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _key,
      jsonEncode({
        'inverter': inverter.toJson(),
        'battery': battery.toJson(),
        'batterySource': batterySource.name,
        'bmsProtocol': bmsProtocol.name,
        'bmsAddress': bmsAddress,
        'bmsProtocolVersion': bmsProtocolVersion,
        'pollSeconds': pollSeconds,
        'batteryCapacityAh': batteryCapacityAh,
        'batteryNominalVoltage': batteryNominalVoltage,
        'autoConnect': autoConnect,
      }),
    );
  }
}
