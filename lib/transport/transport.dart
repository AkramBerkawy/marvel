import 'dart:async';
import 'dart:typed_data';

class TransportException implements Exception {
  TransportException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// A byte pipe to a device (TCP bridge, USB serial adapter, USB HID, demo).
///
/// Implementations push received bytes into [onBytes]; this base class keeps
/// the receive buffer and implements frame reading.
abstract class Transport {
  final List<int> _rx = [];
  Completer<void>? _rxSignal;

  String get description;
  bool get isOpen;

  Future<void> open();
  Future<void> close();
  Future<void> writeRaw(Uint8List data);

  /// Called by implementations when bytes arrive.
  void onBytes(List<int> data) {
    _rx.addAll(data);
    final s = _rxSignal;
    if (s != null && !s.isCompleted) s.complete();
  }

  void discardInput() => _rx.clear();

  /// Writes [request] and returns the bytes up to and including the first
  /// [terminator] that follows [startByte] (if given).
  Future<Uint8List> transact(
    Uint8List request, {
    int terminator = 0x0D,
    int? startByte,
    Duration timeout = const Duration(seconds: 3),
  }) async {
    if (!isOpen) throw TransportException('Not connected');
    discardInput();
    await writeRaw(request);
    final deadline = DateTime.now().add(timeout);
    while (true) {
      var from = 0;
      if (startByte != null) {
        from = _rx.indexOf(startByte);
        if (from < 0) {
          from = _rx.length; // nothing useful yet
        }
      }
      final end = from < _rx.length ? _rx.indexOf(terminator, from) : -1;
      if (end >= 0) {
        final frame = Uint8List.fromList(_rx.sublist(from, end + 1));
        _rx.removeRange(0, end + 1);
        return frame;
      }
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) {
        throw TransportException(_rx.isEmpty
            ? 'No reply (timeout)'
            : 'Incomplete reply (timeout, ${_rx.length} bytes)');
      }
      _rxSignal = Completer<void>();
      await _rxSignal!.future.timeout(left, onTimeout: () {});
      _rxSignal = null;
    }
  }
}

extension TransportFrames on Transport {
  /// Writes [request] and waits until [extract] finds a complete frame in
  /// the receive buffer (for binary protocols framed by length).
  Future<Uint8List> transactWith(
    Uint8List request,
    ({Uint8List frame, int consumed})? Function(List<int> rx) extract, {
    Duration timeout = const Duration(seconds: 3),
  }) async {
    if (!isOpen) throw TransportException('Not connected');
    discardInput();
    await writeRaw(request);
    final deadline = DateTime.now().add(timeout);
    while (true) {
      final r = extract(_rx);
      if (r != null) {
        _rx.removeRange(0, r.consumed);
        return r.frame;
      }
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) {
        throw TransportException(_rx.isEmpty ? 'No reply (timeout)' : 'Incomplete reply (${_rx.length} bytes)');
      }
      _rxSignal = Completer<void>();
      await _rxSignal!.future.timeout(left, onTimeout: () {});
      _rxSignal = null;
    }
  }
}

/// Serialises access to a transport so polling and user commands never
/// interleave on the wire.
class Mutex {
  Future<void> _last = Future.value();

  Future<T> run<T>(Future<T> Function() action) {
    final prev = _last;
    final done = Completer<void>();
    _last = done.future;
    return prev.then((_) => action()).whenComplete(done.complete);
  }
}
