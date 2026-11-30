// Renders screenshots of every tab with real fonts (dev tool, skipped unless
// SCREENSHOT_DIR is set).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marvel_manager/main.dart';
import 'package:marvel_manager/services/app_controller.dart';
import 'package:marvel_manager/services/battery_service.dart';
import 'package:marvel_manager/services/config.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _font(String family, List<String> files) async {
  final l = FontLoader(family);
  for (final f in files) {
    l.addFont(Future.value(ByteData.sublistView(File(f).readAsBytesSync())));
  }
  await l.load();
}

void main() {
  final dir = Platform.environment['SCREENSHOT_DIR'];
  testWidgets('screenshots', skip: dir == null, (tester) async {
    const fonts = '/opt/flutter-sdk/flutter/bin/cache/artifacts/material_fonts';
    await tester.runAsync(() async {
      await _font('Roboto', ['$fonts/Roboto-Regular.ttf', '$fonts/Roboto-Medium.ttf', '$fonts/Roboto-Bold.ttf']);
      await _font('MaterialIcons', ['$fonts/MaterialIcons-Regular.otf']);
    });
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final dark = Platform.environment['DARK'] == '1';
    tester.platformDispatcher.platformBrightnessTestValue = dark ? Brightness.dark : Brightness.light;

    final app = (await tester.runAsync(() async {
      final cfg = AppConfig.defaults()..batterySource = BatterySource.bms;
      if (Platform.environment['PROTO'] == 'xd') {
        cfg
          ..bmsProtocol = BmsProtocol.xd
          ..bmsAddress = 1;
      }
      final c = AppController(cfg);
      await c.connectAll();
      for (var i = 0; i < 30; i++) {
        await c.inverter.refresh();
        await c.battery.refresh();
      }
      return c;
    }))!;
    await tester.pumpWidget(MarvelApp(controller: app));
    await tester.pumpAndSettle();

    Future<void> shot(String name) async {
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        final view = tester.binding.renderViews.first;
        final layer = view.debugLayer! as OffsetLayer;
        final img = await layer.toImage(Offset.zero & (view.size * 2.625), pixelRatio: 1);
        final png = await img.toByteData(format: ui.ImageByteFormat.png);
        File('$dir/$name${dark ? '_dark' : ''}.png').writeAsBytesSync(png!.buffer.asUint8List());
      });
    }

    await shot('1_home');
    await tester.dragFrom(const Offset(200, 600), const Offset(0, -900));
    await shot('1b_home_scrolled');
    for (final (i, tab) in ['Inverter', 'Battery', 'Settings'].indexed) {
      await tester.tap(find.text(tab).last);
      await shot('${i + 2}_${tab.toLowerCase()}');
    }
    await tester.tap(find.text('Inverter').last);
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(200, 600), const Offset(0, -1500));
    await shot('2b_inverter_settings');
    await tester.dragFrom(const Offset(200, 600), const Offset(0, -1200));
    await shot('2c_inverter_settings');
    await tester.tap(find.text('Battery').last);
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(200, 600), const Offset(0, -900));
    await shot('3b_battery_scrolled');
    await tester.tap(find.text('Settings').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Find battery on WiFi'));
    await tester.pumpAndSettle();
    await shot('5_wifi_probe');
    await tester.runAsync(app.disconnectAll);
  });
}
