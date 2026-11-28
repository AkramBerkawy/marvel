import 'dart:async';

import 'package:flutter/foundation.dart';

import '../transport/transport.dart';

enum LinkState { disconnected, connecting, connected, error }

class Sample {
  Sample(this.time, this.values);
  final DateTime time;
  final Map<String, double> values;
}

/// Common connection + polling machinery for the inverter and the BMS.
abstract class DeviceService extends ChangeNotifier {
  Transport? _transport;
  final Mutex _mutex = Mutex();
  Timer? _timer;
  bool _polling = false;
  int _consecutiveErrors = 0;
  int pollCount = 0;
  Duration pollInterval = const Duration(seconds: 5);

  LinkState state = LinkState.disconnected;
  String? lastError;
  DateTime? lastUpdate;

  /// Rolling history (~2 h at 5 s).
  final List<Sample> history = [];
  static const maxHistory = 1440;

  Transport? get transport => _transport;
  bool get isConnected => state == LinkState.connected;

  Future<void> onConnected() async {}
  Future<void> poll();
  void onDisconnected() {}

  Future<void> connect(Transport t) async {
    await disconnect();
    _transport = t;
    state = LinkState.connecting;
    lastError = null;
    notifyListeners();
    try {
      await t.open();
      state = LinkState.connected;
      _consecutiveErrors = 0;
      pollCount = 0;
      notifyListeners();
      try {
        await onConnected();
      } catch (_) {
        // Identification queries are optional.
      }
      await _tick();
      _timer = Timer.periodic(pollInterval, (_) => _tick());
    } catch (e) {
      state = LinkState.error;
      lastError = e.toString();
      await t.close();
      _transport = null;
      notifyListeners();
    }
  }

  Future<void> disconnect() async {
    _timer?.cancel();
    _timer = null;
    final t = _transport;
    _transport = null;
    if (t != null) await t.close();
    if (state != LinkState.disconnected) {
      state = LinkState.disconnected;
      onDisconnected();
      notifyListeners();
    }
  }

  void setPollInterval(Duration d) {
    pollInterval = d;
    if (_timer != null) {
      _timer!.cancel();
      _timer = Timer.periodic(pollInterval, (_) => _tick());
    }
  }

  Future<void> refresh() => _tick();

  Future<T> _mutexed<T>(Future<T> Function() f) => _mutex.run(f);

  /// Runs [f] with exclusive access to the transport.
  @protected
  Future<T> exclusive<T>(Future<T> Function(Transport t) f) {
    return _mutexed(() async {
      final t = _transport;
      if (t == null || !t.isOpen) throw TransportException('Not connected');
      return f(t);
    });
  }

  Future<void> _tick() async {
    if (_polling || _transport == null) return;
    _polling = true;
    try {
      await poll();
      pollCount++;
      _consecutiveErrors = 0;
      lastError = null;
      lastUpdate = DateTime.now();
      if (state != LinkState.connected) state = LinkState.connected;
    } catch (e) {
      _consecutiveErrors++;
      lastError = e.toString();
      if (_transport?.isOpen != true) {
        state = LinkState.error;
        _timer?.cancel();
        _timer = null;
      } else if (_consecutiveErrors >= 3) {
        state = LinkState.error;
      }
    } finally {
      _polling = false;
      notifyListeners();
    }
  }

  @protected
  void addSample(Map<String, double> values) {
    history.add(Sample(DateTime.now(), values));
    if (history.length > maxHistory) history.removeRange(0, history.length - maxHistory);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _transport?.close();
    super.dispose();
  }
}
