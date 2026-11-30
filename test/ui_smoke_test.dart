import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:marvel_manager/main.dart';
import 'package:marvel_manager/services/app_controller.dart';
import 'package:marvel_manager/services/config.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('all tabs render with demo devices on a phone screen', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    // Futures used by the services must live in the real-async zone.
    final app = (await tester.runAsync(() async {
      final cfg = AppConfig.defaults()..batterySource = BatterySource.bms;
      final c = AppController(cfg);
      await c.connectAll();
      return c;
    }))!;
    await tester.pumpWidget(MarvelApp(controller: app));
    await tester.pump();

    expect(find.text('Power flow'), findsOneWidget);
    for (final tab in ['Inverter', 'Battery', 'Settings', 'Home']) {
      await tester.tap(find.text(tab).last);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('Battery').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Cells (8S)'), findsOneWidget);

    // Regression: the inverter must offer the built-in WiFi (EyBond) link.
    await tester.tap(find.text('Settings').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Demo (simulated)').first);
    await tester.pumpAndSettle();
    expect(find.text('Inverter built‑in WiFi (SmartESS / WatchPower)'), findsWidgets);
    await tester.tap(find.text('Inverter built‑in WiFi (SmartESS / WatchPower)').last);
    await tester.pumpAndSettle();
    expect(find.text('Test inverter WiFi'), findsOneWidget);

    await tester.runAsync(app.disconnectAll);
    app.dispose();
  });
}
