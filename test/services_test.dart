import 'package:flutter_test/flutter_test.dart';
import 'package:marvel_manager/services/battery_service.dart';
import 'package:marvel_manager/services/device_service.dart';
import 'package:marvel_manager/services/inverter_service.dart';
import 'package:marvel_manager/transport/demo_transport.dart';

void main() {
  test('inverter service talks PI30 to the simulator', () async {
    final s = InverterService();
    await s.connect(DemoTransport(bms: false));
    expect(s.state, LinkState.connected);
    expect(s.protocolId, 'PI30');
    expect(s.status, isNotNull);
    expect(s.status!.hasPv2, isTrue);
    expect(s.settings, isNotNull);
    expect(s.chargeCurrentOptions, contains(60));

    final r = await s.set('POP01');
    expect(r.ok, isTrue);
    expect(s.settings!.outputSourcePriority, 1);
    expect((await s.set('XYZ')).ok, isFalse);
    await s.disconnect();
  });

  test('battery service reads the simulated BMS', () async {
    final b = BatteryService();
    await b.connect(DemoTransport(bms: true));
    expect(b.state, LinkState.connected);
    expect(b.analog!.cellVoltages.length, 8);
    expect(b.analog!.totalAh, 200);
    expect(b.limits!.chargeEnabled, isTrue);
    expect(b.alarms!.messages, isEmpty);
    expect(b.info!.deviceName, 'ML200-25.6');
    await b.disconnect();
  });
}
