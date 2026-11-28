import 'package:material_ui/material_ui.dart';

import 'services/app_controller.dart';
import 'services/config.dart';
import 'ui/battery_page.dart';
import 'ui/dashboard_page.dart';
import 'ui/inverter_page.dart';
import 'ui/settings_page.dart';
import 'ui/widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final config = await AppConfig.load();
  final controller = AppController(config);
  runApp(MarvelApp(controller: controller));
  controller.start();
}

class MarvelApp extends StatelessWidget {
  const MarvelApp({super.key, required this.controller});
  final AppController controller;

  ThemeData _theme(Brightness b) => ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1E88E5), brightness: b),
        cardTheme: const CardThemeData(elevation: 0),
      );

  @override
  Widget build(BuildContext context) {
    return AppScope(
      controller: controller,
      child: MaterialApp(
        title: 'Marvel Manager',
        debugShowCheckedModeBanner: false,
        theme: _theme(Brightness.light),
        darkTheme: _theme(Brightness.dark),
        home: const HomeShell(),
      ),
    );
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _tab = 0;

  void _openSettings() => setState(() => _tab = 3);

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final warn = app.inverter.warnings.isNotEmpty;
    final pages = [
      DashboardPage(onOpenSettings: _openSettings),
      const InverterPage(),
      BatteryPage(onOpenSettings: _openSettings),
      const SettingsPage(),
    ];
    return Scaffold(
      body: IndexedStack(index: _tab, children: pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: [
          const NavigationDestination(icon: Icon(Icons.dashboard_outlined), selectedIcon: Icon(Icons.dashboard), label: 'Home'),
          NavigationDestination(
            icon: Badge(isLabelVisible: warn, child: const Icon(Icons.solar_power_outlined)),
            selectedIcon: Badge(isLabelVisible: warn, child: const Icon(Icons.solar_power)),
            label: 'Inverter',
          ),
          const NavigationDestination(
              icon: Icon(Icons.battery_std_outlined), selectedIcon: Icon(Icons.battery_std), label: 'Battery'),
          const NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Settings'),
        ],
      ),
    );
  }
}
