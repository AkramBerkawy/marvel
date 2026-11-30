import 'package:flutter/foundation.dart';

import '../protocol/pi30.dart';
import 'battery_service.dart';
import 'config.dart';
import 'inverter_service.dart';

/// Combined battery view: BMS data when available, inverter data otherwise.
class BatteryView {
  BatteryView({
    required this.soc,
    required this.voltage,
    required this.current,
    required this.fromBms,
    this.remainingAh,
    this.totalAh,
    this.maxTemp,
  });
  final double soc;
  final double voltage;
  final double current; // + charging
  final bool fromBms;
  final double? remainingAh;
  final double? totalAh;
  final double? maxTemp;

  double get power => voltage * current;
}

class AppController extends ChangeNotifier {
  AppController(this.config) {
    inverter.addListener(notifyListeners);
    battery.addListener(notifyListeners);
    _applyServiceSettings();
  }

  AppConfig config;
  final inverter = InverterService();
  final battery = BatteryService();

  bool get usesBms => config.batterySource == BatterySource.bms;

  void _applyServiceSettings() {
    final d = Duration(seconds: config.pollSeconds.clamp(2, 120));
    inverter.setPollInterval(d);
    battery.setPollInterval(d);
    battery.protocol = config.bmsProtocol;
    battery.address = config.bmsAddress;
    battery.protocolVersion = config.bmsProtocolVersion;
    battery.capacityHintAh = config.batteryCapacityAh;
  }

  Future<void> start() async {
    if (config.autoConnect) await connectAll();
  }

  Future<void> connectAll() async {
    await Future.wait([
      connectInverter(),
      if (usesBms) connectBattery(),
    ]);
  }

  Future<void> connectInverter() =>
      inverter.connect(config.inverter.createTransport(bms: false));

  Future<void> connectBattery() =>
      battery.connect(config.battery.createTransport(bms: true));

  Future<void> disconnectAll() async {
    await inverter.disconnect();
    await battery.disconnect();
  }

  Future<void> saveConfig(AppConfig c) async {
    config = c;
    _applyServiceSettings();
    await c.save();
    if (!usesBms) await battery.disconnect();
    notifyListeners();
  }

  BatteryView? get batteryView {
    final a = battery.analog;
    if (usesBms && a != null && battery.isConnected) {
      return BatteryView(
        soc: a.soc,
        voltage: a.voltage,
        current: a.current,
        fromBms: true,
        remainingAh: a.remainingAh,
        totalAh: a.totalAh,
        maxTemp: a.maxTemp,
      );
    }
    final InverterStatus? s = inverter.status;
    if (s == null) return null;
    final total = config.batteryCapacityAh;
    return BatteryView(
      soc: s.batteryCapacity.toDouble(),
      voltage: s.batteryVoltage,
      current: s.batteryNetCurrent.toDouble(),
      fromBms: false,
      remainingAh: total * s.batteryCapacity / 100,
      totalAh: total,
    );
  }

  /// Hours until empty (discharging) or full (charging), null when idle.
  double? get batteryHours {
    final b = batteryView;
    if (b == null || b.remainingAh == null || b.totalAh == null) return null;
    if (b.current < -0.5) return b.remainingAh! / -b.current;
    if (b.current > 0.5) return (b.totalAh! - b.remainingAh!) / b.current;
    return null;
  }

  @override
  void dispose() {
    inverter.dispose();
    battery.dispose();
    super.dispose();
  }
}
