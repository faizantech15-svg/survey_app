import 'dart:typed_data';

enum RtkStatus { none, single, dgps, float, fixed }

/// RTK status taken straight from the receiver's GGA sentence.
///
/// Quality 4 with a correction age of at most [maxDiffAgeSeconds] is Fixed at
/// once: no hold timer, motion check or satellite/SNR/DOP gate. The status
/// falls to [RtkStatus.none] when no GGA arrives for [ggaTimeout].
class RtkMonitor {
  RtkMonitor({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  static const double maxDiffAgeSeconds = 10.0;
  static const Duration ggaTimeout = Duration(seconds: 3);

  final DateTime Function() _clock;
  RtkStatus _status = RtkStatus.none;
  DateTime? _ggaAt;

  /// [line] is one complete, checksum-verified NMEA sentence.
  void onLine(String line) {
    if (!line.startsWith(r'$') || line.length < 7) return;
    if (line.substring(3, 7) != 'GGA,') return;
    final star = line.indexOf('*');
    final f = line.substring(0, star < 0 ? line.length : star).split(',');
    if (f.length < 7) return;
    _ggaAt = _clock();
    final quality = f[2].isEmpty || f[4].isEmpty ? 0 : int.tryParse(f[6]) ?? 0;
    final age = f.length > 13 ? double.tryParse(f[13]) : null;
    final ageOk =
        age != null && age.isFinite && age >= 0 && age <= maxDiffAgeSeconds;
    _status = switch (quality) {
      4 => ageOk ? RtkStatus.fixed : RtkStatus.float,
      5 => RtkStatus.float,
      2 => RtkStatus.dgps,
      0 => RtkStatus.none,
      _ => RtkStatus.single,
    };
  }

  RtkStatus get status {
    final at = _ggaAt;
    if (at == null || _clock().difference(at) >= ggaTimeout) {
      return RtkStatus.none;
    }
    return _status;
  }

  bool get isFixed => status == RtkStatus.fixed;

  void reset() {
    _status = RtkStatus.none;
    _ggaAt = null;
  }
}

/// Hands NTRIP RTCM3 bytes to the rover as they arrive: no buffering, no timer.
class RtcmPump {
  RtcmPump(this._write);

  final void Function(Uint8List bytes) _write;

  void add(Uint8List bytes) {
    if (bytes.isNotEmpty) _write(bytes);
  }
}
