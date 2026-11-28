import '../protocol/pylontech.dart';
import 'device_service.dart';

class BatteryService extends DeviceService {
  int address = 2;
  int protocolVersion = 0x20;
  double capacityHintAh = 200;

  BmsAnalog? analog;
  BmsAlarms? alarms;
  BmsLimits? limits;
  BmsInfo? info;

  Future<PylonReply> request(int cid2, {String? infoHex, int? adr}) {
    final a = adr ?? address;
    return exclusive((t) async {
      final raw = await t.transact(
        buildPylonFrame(
          version: protocolVersion,
          address: a,
          cid2: cid2,
          info: infoHex ?? a.toRadixString(16).padLeft(2, '0').toUpperCase(),
        ),
        startByte: 0x7E,
        timeout: const Duration(milliseconds: 1500),
      );
      return decodePylonReply(raw);
    });
  }

  @override
  Future<void> onConnected() async {
    try {
      info = BmsInfo.parse((await request(PylonCid2.manufacturer, infoHex: '')).info);
    } catch (_) {
      info = null;
    }
  }

  @override
  void onDisconnected() {
    analog = null;
    alarms = null;
    limits = null;
  }

  @override
  Future<void> poll() async {
    final a = BmsAnalog.parse((await request(PylonCid2.analog)).info, capacityHintAh: capacityHintAh);
    analog = a;
    try {
      alarms = BmsAlarms.parse((await request(PylonCid2.alarm)).info,
          hasAddress: a.hasAddressByte);
    } catch (_) {}
    try {
      limits = BmsLimits.parse((await request(PylonCid2.chargeDischargeInfo)).info);
    } catch (_) {}
    addSample({
      'soc': a.soc,
      'voltage': a.voltage,
      'current': a.current,
      'power': a.power,
      'delta': a.cellDelta * 1000,
    });
  }

  /// Probes addresses 0..16 and returns the ones that answer.
  Future<List<int>> scan() async {
    final found = <int>[];
    for (var adr = 0; adr <= 16; adr++) {
      try {
        await request(PylonCid2.analog, adr: adr);
        found.add(adr);
      } catch (_) {}
    }
    return found;
  }
}
