import 'package:flutter/services.dart';

const _net = MethodChannel('marvel_manager/net');

class WifiInfo {
  WifiInfo({required this.bound, this.gateway, this.ip, this.internet = false});
  final bool bound;
  final String? gateway;
  final String? ip;
  final bool internet;

  /// Routes the app's sockets over WiFi (needed when the WiFi has no
  /// internet, e.g. the battery's own hotspot) and returns its gateway.
  static Future<WifiInfo> bind() async {
    try {
      final m = await _net.invokeMapMethod<String, dynamic>('bindWifi') ?? const {};
      return WifiInfo(
        bound: m['bound'] == true,
        gateway: m['gateway'] as String?,
        ip: m['ip'] as String?,
        internet: m['internet'] == true,
      );
    } on MissingPluginException {
      return WifiInfo(bound: false);
    } on PlatformException {
      return WifiInfo(bound: false);
    } catch (_) {
      return WifiInfo(bound: false); // no platform (tests / desktop)
    }
  }

  static Future<void> openSettings() async {
    try {
      await _net.invokeMethod('openWifiSettings');
    } catch (_) {}
  }
}
