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
    final latitude = _parseNmeaCoordinate(f[2], f[3], latitude: true);
    final longitude = _parseNmeaCoordinate(f[4], f[5], latitude: false);
    final hasCoords = isValidGeographicCoordinate(latitude, longitude);
    if (!hasCoords) {
      // An invalid GGA must immediately invalidate the previous fix/streak.
      _status = RtkStatus.none;
      _ggaAt = null;
      _epochs.reset();
      _fixedStreak = 0;
      return;
    }
    final quality = int.tryParse(f[6]) ?? 0;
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

  static bool isValidGeographicCoordinate(
    double? latitude,
    double? longitude,
  ) =>
      latitude != null &&
      longitude != null &&
      latitude.isFinite &&
      longitude.isFinite &&
      latitude >= -90 &&
      latitude <= 90 &&
      longitude >= -180 &&
      longitude <= 180;

  static double? _parseNmeaCoordinate(
    String value,
    String hemisphere, {
    required bool latitude,
  }) {
    final coordinatePattern = latitude
        ? RegExp(r'^\\d{4}(?:\\.\\d+)?$')
        : RegExp(r'^\\d{5}(?:\\.\\d+)?$');
    if (!coordinatePattern.hasMatch(value) ||
        (latitude
            ? hemisphere != 'N' && hemisphere != 'S'
            : hemisphere != 'E' && hemisphere != 'W')) {
      return null;
    }
    final raw = double.tryParse(value);
    if (raw == null || !raw.isFinite || raw < 0) return null;
    final degrees = (raw / 100).floor();
    final minutes = raw - degrees * 100;
    final maxDegrees = latitude ? 90 : 180;
    if (minutes < 0 || minutes >= 60 ||
        degrees > maxDegrees ||
        (degrees == maxDegrees && minutes != 0)) {
      return null;
    }
    var decimal = degrees + minutes / 60;
    if (hemisphere == 'S' || hemisphere == 'W') decimal = -decimal;
    return decimal;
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

  int add(Uint8List bytes) {
    if (bytes.isEmpty) return 0;
    var acceptedFrames = 0;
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
        acceptedFrames++;
        _buf.removeRange(0, frameLen);
      } else {
        _buf.removeAt(0);
      }
    }
    if (_buf.length > 8192) _buf.removeRange(0, _buf.length - 4096);
    return acceptedFrames;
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
