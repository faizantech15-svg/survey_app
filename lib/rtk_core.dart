import 'dart:typed_data';

import 'nmea.dart';

enum RtkStatus { none, single, dgps, float, fixed }

class RtkMonitor {
  RtkMonitor({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  static const double maxDiffAgeSeconds = 6.0;
  static const int minFixedSats = 12;
  static const int minFixedEpochs = 3;
  static const Duration ggaTimeout = Duration(seconds: 3);

  final DateTime Function() _clock;
  RtkStatus _status = RtkStatus.none;
  DateTime? _ggaAt;
  final GgaEpochGate _epochs = GgaEpochGate();
  int _fixedStreak = 0;

  void onLine(String line) {
    final clean = line.trim();
    if (!clean.startsWith(r'$') || clean.length < 10) return;
    if (clean.length < 7 || clean.substring(3, 7) != 'GGA,') return;
    final star = clean.indexOf('*');
    if (star < 0 || star + 3 > clean.length) return;
    if (!_validChecksum(clean, star)) return;
    final f = clean.substring(0, star).split(',');
    if (f.length < 8) return;
    final hasCoords = f[2].isNotEmpty && f[4].isNotEmpty;
    final quality = hasCoords ? (int.tryParse(f[6]) ?? 0) : 0;
    final sats = int.tryParse(f[7]) ?? 0;
    final age = f.length > 13 ? double.tryParse(f[13]) : null;
    final ageOk =
        age != null && age.isFinite && age >= 0 && age <= maxDiffAgeSeconds;
    // Only a new measurement time is a new epoch. A repeated sentence must not
    // build up the Fixed streak or keep an old fix alive.
    final now = _clock();
    final newEpoch = hasCoords && _epochs.accept(f[1], now);
    if (!newEpoch && _qualifies(quality, sats, ageOk)) return;
    if (newEpoch) {
      final last = _ggaAt;
      if (last != null && now.difference(last) >= ggaTimeout) _fixedStreak = 0;
      _ggaAt = now;
    }
    _status = _resolveStatus(quality, sats, ageOk);
  }

  bool _qualifies(int quality, int sats, bool ageOk) =>
      quality == 4 && ageOk && sats >= minFixedSats;

  RtkStatus _resolveStatus(int quality, int sats, bool ageOk) {
    if (_qualifies(quality, sats, ageOk)) {
      _fixedStreak++;
      return _fixedStreak >= minFixedEpochs ? RtkStatus.fixed : RtkStatus.float;
    }
    _fixedStreak = 0;
    return switch (quality) {
      4 => ageOk ? RtkStatus.float : RtkStatus.single,
      5 => ageOk ? RtkStatus.float : RtkStatus.single,
      2 => ageOk ? RtkStatus.dgps : RtkStatus.single,
      1 => RtkStatus.single,
      _ => RtkStatus.none,
    };
  }

  static bool _validChecksum(String s, int star) {
    var xor = 0;
    for (var i = 1; i < star; i++) {
      xor ^= s.codeUnitAt(i);
    }
    final expected = int.tryParse(s.substring(star + 1, star + 3), radix: 16);
    return expected != null && xor == expected;
  }

  RtkStatus get status {
    final at = _ggaAt;
    if (at == null || _clock().difference(at) >= ggaTimeout) {
      _fixedStreak = 0;
      return RtkStatus.none;
    }
    return _status;
  }

  bool get isFixed => status == RtkStatus.fixed;

  void reset() {
    _status = RtkStatus.none;
    _ggaAt = null;
    _epochs.reset();
    _fixedStreak = 0;
  }
}

class RtcmPump {
  RtcmPump(this._write);

  final void Function(Uint8List bytes) _write;
  final List<int> _buf = <int>[];

  void add(Uint8List bytes) {
    if (bytes.isEmpty) return;
    _buf.addAll(bytes);
    while (_buf.length >= 6) {
      if (_buf[0] != 0xD3) {
        _buf.removeAt(0);
        continue;
      }
      final len = ((_buf[1] & 0x03) << 8) | _buf[2];
      final frameLen = len + 6;
      if (_buf.length < frameLen) break;
      final frame = Uint8List.fromList(_buf.sublist(0, frameLen));
      if (_validCrc(frame, len + 3)) {
        _write(frame);
        _buf.removeRange(0, frameLen);
      } else {
        _buf.removeAt(0);
      }
    }
    if (_buf.length > 8192) _buf.removeRange(0, _buf.length - 4096);
  }

  static bool _validCrc(Uint8List f, int payloadEnd) {
    var crc = 0;
    for (var i = 0; i < payloadEnd; i++) {
      crc ^= f[i] << 16;
      for (var b = 0; b < 8; b++) {
        crc <<= 1;
        if ((crc & 0x1000000) != 0) crc ^= 0x1864CFB;
      }
    }
    final pktCrc =
        (f[payloadEnd] << 16) | (f[payloadEnd + 1] << 8) | f[payloadEnd + 2];
    return (crc & 0xFFFFFF) == pktCrc;
  }
}
