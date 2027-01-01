import 'dart:math' as math;

/// Single source of truth for M.F PLUS anti-multipath & RTK FIX thresholds.
class GnssThresholds {
  const GnssThresholds._();

  static const double minElevationDeg = 15.0;
  static const double minSnrDbHz = 32.0;
  static const double maxHdop = 1.2;
  static const double maxPdop = 1.8;
  static const double maxGstM = 0.025;
  static const int minCleanSats = 12;
}

class GnssFix {
  double? lat;
  double? lon;
  double? alt;
  int fixQuality;
  int sats;
  double hdop;
  double pdop;
  double vdop;
  double hAcc;
  double vAcc;
  bool usesProvisionalAccuracy;
  double? diffAgeSeconds;
  double? rmsResidual;
  bool hasMeasuredAccuracy;
  double? geoidSeparation;
  double? speedMetersPerSecond;
  double? bearingDegrees;
  String date;
  String utcTime;

  GnssFix({
    this.lat,
    this.lon,
    this.alt,
    this.fixQuality = 0,
    this.sats = 0,
    this.hdop = 99.9,
    this.pdop = 99.9,
    this.vdop = 99.9,
    this.hAcc = 99.9,
    this.vAcc = 99.9,
    this.usesProvisionalAccuracy = false,
    this.diffAgeSeconds,
    this.rmsResidual,
    this.hasMeasuredAccuracy = false,
    this.geoidSeparation,
    this.speedMetersPerSecond,
    this.bearingDegrees,
    this.date = '',
    this.utcTime = '',
  });
}

/// One satellite, merged across all of its signals (L1, L5, B2a ...).
class GsvSatellite {
  const GsvSatellite({
    required this.system,
    required this.id,
    required this.elevation,
    required this.azimuth,
    required this.snr,
  });

  /// G=GPS, R=GLONASS, E=Galileo, B=BeiDou, J=QZSS, I=NavIC, S=SBAS.
  final String system;
  final int id;
  final double? elevation;
  final double? azimuth;
  final double snr; // strongest signal, dB-Hz

  String get key => '$system:$id';

  bool get isClean =>
      (elevation ?? -1) >= GnssThresholds.minElevationDeg &&
      snr >= GnssThresholds.minSnrDbHz;
}

class _GsvGroup {
  _GsvGroup(this.system);
  final String system;
  final Map<int, GsvSatellite> sats = <int, GsvSatellite>{};
  int nextMessage = 2;
  DateTime at = DateTime.fromMillisecondsSinceEpoch(0);
}

class _GsaGroup {
  final Set<int> ids = <int>{};
  DateTime at = DateTime.fromMillisecondsSinceEpoch(0);
}

/// Aggregates GSV (in view) and GSA (used) over every constellation.
///
/// NMEA 4.11 receivers such as the LG290P send one GSV sequence per
/// constellation AND per signal, so sequences are stored per (system, signal)
/// and satellites are counted once by PRN.
class SatelliteTracker {
  static const Duration ttl = Duration(seconds: 5);

  final Map<String, _GsvGroup> _pending = <String, _GsvGroup>{};
  final Map<String, _GsvGroup> _complete = <String, _GsvGroup>{};
  final Map<String, _GsaGroup> _gsa = <String, _GsaGroup>{};
  final Set<String> _gsaThisEpoch = <String>{};

  static String systemFor(String talker, [int? systemId]) {
    if (talker == 'GN' && systemId != null) {
      return switch (systemId) {
        1 => 'G',
        2 => 'R',
        3 => 'E',
        4 => 'B',
        5 => 'J',
        6 => 'I',
        _ => 'S',
      };
    }
    return switch (talker) {
      'GP' || 'GN' => 'G',
      'GL' => 'R',
      'GA' => 'E',
      'GB' || 'BD' => 'B',
      'GQ' || 'QZ' => 'J',
      'GI' || 'IR' => 'I',
      _ => talker,
    };
  }

  void reset() {
    _pending.clear();
    _complete.clear();
    _gsa.clear();
    _gsaThisEpoch.clear();
  }

  /// Called on every GGA: the next GSA of each system replaces its old list.
  void newEpoch() => _gsaThisEpoch.clear();

  /// [fields] is a GSV sentence without '$' and checksum, split on commas.
  void addGsv(List<String> fields, DateTime now) {
    if (fields.length < 4) return;
    final total = int.tryParse(fields[1]);
    final number = int.tryParse(fields[2]);
    if (total == null || number == null) return;
    final talker =
        fields[0].length >= 2 ? fields[0].substring(0, 2) : fields[0];
    final system = systemFor(talker);
    final signal = (fields.length - 4) % 4 == 1 ? fields.last : '';
    final key = '$system/$signal';

    final _GsvGroup group;
    if (number == 1) {
      group = _pending[key] = _GsvGroup(system);
    } else {
      final open = _pending[key];
      if (open == null || open.nextMessage != number) {
        _pending.remove(key); // a message was lost: keep the last good set
        return;
      }
      group = open..nextMessage = number + 1;
    }

    for (var i = 4; i + 3 < fields.length; i += 4) {
      final id = int.tryParse(fields[i]);
      if (id == null) continue;
      final elevation = int.tryParse(fields[i + 1]);
      final azimuth = int.tryParse(fields[i + 2]);
      final snr = int.tryParse(fields[i + 3]) ?? 0;
      group.sats[id] = GsvSatellite(
        system: system,
        id: id,
        elevation: elevation?.clamp(0, 90).toDouble(),
        azimuth: azimuth == null ? null : (azimuth % 360).toDouble(),
        snr: snr.clamp(0, 99).toDouble(),
      );
    }

    if (number >= total) {
      _pending.remove(key);
      _complete[key] = group..at = now;
    }
  }

  void addGsa(String system, Set<int> ids, DateTime now) {
    final group = _gsa.putIfAbsent(system, _GsaGroup.new);
    // Several GSA lines for one system in one epoch add up (12 IDs per line).
    if (_gsaThisEpoch.add(system)) group.ids.clear();
    group
      ..ids.addAll(ids)
      ..at = now;
  }

  void _prune(DateTime now) {
    _complete.removeWhere((_, g) => now.difference(g.at) > ttl);
    _gsa.removeWhere((_, g) => now.difference(g.at) > ttl);
  }

  /// Unique satellites from GSV, strongest signal kept.
  Map<String, GsvSatellite> satellites([DateTime? now]) {
    _prune(now ?? DateTime.now());
    final merged = <String, GsvSatellite>{};
    for (final group in _complete.values) {
      for (final s in group.sats.values) {
        final old = merged[s.key];
        if (old == null) {
          merged[s.key] = s;
        } else {
          merged[s.key] = GsvSatellite(
            system: s.system,
            id: s.id,
            elevation: s.elevation ?? old.elevation,
            azimuth: s.azimuth ?? old.azimuth,
            snr: math.max(s.snr, old.snr),
          );
        }
      }
    }
    return merged;
  }

  /// Unique 'system:prn' keys listed by GSA.
  Set<String> usedKeys([DateTime? now]) {
    _prune(now ?? DateTime.now());
    return <String>{
      for (final e in _gsa.entries)
        for (final id in e.value.ids) '${e.key}:$id',
    };
  }

  /// Everything seen in GSV or used per GSA.
  int inViewCount([DateTime? now]) {
    final at = now ?? DateTime.now();
    return <String>{...satellites(at).keys, ...usedKeys(at)}.length;
  }
}

/// Accepts each GGA measurement time once, and only moving forward.
class GgaEpochGate {
  static const Duration rebaseAfter = Duration(seconds: 10);

  double? _last;
  DateTime? _at;

  bool accept(String time, DateTime now) {
    final t = _seconds(time);
    if (t == null) return false;
    final last = _last;
    if (last != null) {
      // Seconds ahead of the last epoch, wrapping at UTC midnight.
      final ahead = (t - last) % 86400;
      if (ahead == 0) return false;
      if (ahead > 43200) {
        // Older time. After a long silence take it as the new reference, but
        // stay stale until a later epoch follows it.
        if (now.difference(_at!) >= rebaseAfter) {
          _last = t;
          _at = now;
        }
        return false;
      }
    }
    _last = t;
    _at = now;
    return true;
  }

  void reset() {
    _last = null;
    _at = null;
  }

  static double? _seconds(String v) {
    if (!RegExp(r'^\d{6}(\.\d+)?$').hasMatch(v)) return null;
    final h = int.parse(v.substring(0, 2));
    final m = int.parse(v.substring(2, 4));
    final s = double.parse(v.substring(4));
    if (h > 23 || m > 59 || s >= 61) return null;
    return h * 3600 + m * 60 + s;
  }
}

class NmeaParser {
  NmeaParser({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  static const Duration positionTimeout = Duration(seconds: 3);

  final DateTime Function() _clock;
  final GgaEpochGate _epochs = GgaEpochGate();
  DateTime? _ggaAt;

  /// Arrival time of the last accepted GGA (new valid epoch, or No Fix).
  DateTime? get lastGgaAt => _ggaAt;

  bool get hasLivePosition {
    final at = _ggaAt;
    return at != null &&
        _current.lat != null &&
        _current.lon != null &&
        _clock().difference(at) < positionTimeout;
  }

  void _dropStalePosition() {
    if (hasLivePosition) return;
    _current.lat = null;
    _current.lon = null;
    _current.alt = null;
    _current.fixQuality = 0;
  }

  GnssFix _current = GnssFix();
  final SatelliteTracker tracker = SatelliteTracker();
  int _ggaSats = 0;
  bool _hasGst = false;
  DateTime? _gstAt;

  void reset() {
    _hasGst = false;
    _gstAt = null;
    _ggaAt = null;
    _epochs.reset();
    tracker.reset();
    _ggaSats = 0;
    // Replace the complete state object: no field from the previous receiver
    // session can leak into the next one.
    _current = GnssFix();
  }

  static bool _hasValidChecksum(String line, int starIdx) {
    if (starIdx + 3 > line.length) return false;
    final expected =
        int.tryParse(line.substring(starIdx + 1, starIdx + 3), radix: 16);
    if (expected == null) return false;
    var cs = 0;
    for (var i = 1; i < starIdx; i++) {
      cs ^= line.codeUnitAt(i);
    }
    return cs == expected;
  }

  GnssFix? parseLine(String line) {
    if (!line.startsWith('\$')) return null;
    final starIdx = line.indexOf('*');
    if (starIdx < 0 || !_hasValidChecksum(line, starIdx)) return null;
    final body = line.substring(1, starIdx);
    final parts = body.split(',');
    if (parts.isEmpty) return null;
    // GSA / GST / RMC must never republish an expired position.
    _dropStalePosition();

    final type = parts[0];
    if (type.length >= 5 && type.endsWith('GSV')) {
      tracker.addGsv(parts, DateTime.now());
      return null;
    }
    if (type.endsWith('GGA') && parts.length >= 10) {
      final lat = _parseDegMin(parts[2], parts[3]);
      final lon = _parseDegMin(parts[4], parts[5]);
      final q = int.tryParse(parts[6]) ?? 0;
      final sats = int.tryParse(parts[7]) ?? 0;
      final hdopRaw = double.tryParse(parts[8]);
      final hdop =
          hdopRaw != null && hdopRaw.isFinite && hdopRaw >= 0 && hdopRaw <= 99.9
              ? hdopRaw
              : 99.9;
      final altRaw = double.tryParse(parts[9]);
      final alt = altRaw != null && altRaw.isFinite && altRaw.abs() <= 100000
          ? altRaw
          : null;
      final geoidSeparation = parts.length > 11
          ? _finiteNumber(parts[11], min: -100000, max: 100000)
          : null;
      final diffAge = parts.length > 13
          ? _finiteNumber(parts[13], min: 0, max: 86400)
          : null;

      final valid =
          const {1, 2, 4, 5}.contains(q) && lat != null && lon != null;
      // A repeated or older epoch changes nothing. No Fix always applies.
      if (valid && !_epochs.accept(parts[1], _clock())) return null;
      _ggaAt = _clock();
      _current.utcTime = parts[1];
      _current.lat = valid ? lat : null;
      _current.lon = valid ? lon : null;
      final nextFq = valid ? q : 0;
      final qualityChanged = _current.fixQuality != nextFq;
      if (!valid) _current.alt = null;
      _current.fixQuality = nextFq;
      final gst = _gstAt;
      if (qualityChanged ||
          gst == null ||
          _clock().difference(gst).inSeconds >= 3) {
        _hasGst = false;
        _current.hasMeasuredAccuracy = false;
        _current.usesProvisionalAccuracy = false;
        _current.hAcc = 99.9;
        _current.vAcc = 99.9;
        _current.rmsResidual = null;
      }
      // Used = the larger of GGA field 7 and the GSA list, because either one
      // can be capped by the sentence format.
      tracker.newEpoch();
      _ggaSats = sats;
      _current.sats = valid ? math.max(sats, tracker.usedKeys().length) : 0;
      _current.hdop = hdop;
      if (valid) _current.alt = alt;
      if (geoidSeparation != null) {
        _current.geoidSeparation = geoidSeparation;
      }
      _current.diffAgeSeconds =
          diffAge != null && diffAge.isFinite && diffAge >= 0 ? diffAge : null;

      if (!_hasGst) {
        _estimateAccuracyFromQuality();
        if (q == 4) {
          // LG290P fallback: no GST yet.
          _current.hAcc = 99.9;
          _current.vAcc = 99.9;
          _current.hasMeasuredAccuracy = false;
          _current.usesProvisionalAccuracy = false;
        } else {
          _current.usesProvisionalAccuracy = false;
        }
      }
      return _snapshot();
    } else if (type.endsWith('GSA') && parts.length >= 18) {
      final pdop = double.tryParse(parts[15]);
      final hdop = double.tryParse(parts[16]);
      final vdop = double.tryParse(parts[17]);
      final systemId = parts.length > 18 ? int.tryParse(parts[18]) : null;
      final ids = <int>{};
      for (var index = 3; index <= 14 && index < parts.length; index++) {
        final id = int.tryParse(parts[index]);
        if (id != null && id > 0) ids.add(id);
      }
      final now = DateTime.now();
      tracker.addGsa(
        SatelliteTracker.systemFor(type.substring(0, 2), systemId),
        ids,
        now,
      );
      _current.sats = math.max(_ggaSats, tracker.usedKeys(now).length);
      _current.pdop = pdop != null && pdop.isFinite && pdop >= 0 && pdop <= 99.9
          ? pdop
          : 99.9;
      _current.hdop = hdop != null && hdop.isFinite && hdop >= 0 && hdop <= 99.9
          ? hdop
          : 99.9;
      _current.vdop = vdop != null && vdop.isFinite && vdop >= 0 && vdop <= 99.9
          ? vdop
          : 99.9;
      return _snapshot();
    } else if (type.endsWith('GST')) {
      _hasGst = false;
      _gstAt = null;
      _current.hasMeasuredAccuracy = false;
      _current.usesProvisionalAccuracy = false;
      _current.hAcc = 99.9;
      _current.vAcc = 99.9;
      _current.rmsResidual = null;
      if (parts.length < 9) return _snapshot();
      final rmsResid = double.tryParse(parts[2]);
      _current.rmsResidual =
          (rmsResid != null && rmsResid.isFinite && rmsResid >= 0)
              ? rmsResid
              : null;
      final sigmaNorth = double.tryParse(parts[6]);
      final sigmaEast = double.tryParse(parts[7]);
      final sigmaUp = double.tryParse(parts[8]);
      if (sigmaNorth != null &&
          sigmaEast != null &&
          sigmaUp != null &&
          sigmaNorth.isFinite &&
          sigmaEast.isFinite &&
          sigmaUp.isFinite &&
          sigmaNorth >= 0 &&
          sigmaEast >= 0 &&
          sigmaUp >= 0) {
        _hasGst = true;
        _gstAt = _clock();
        _current.hAcc = math.sqrt(
          sigmaNorth * sigmaNorth + sigmaEast * sigmaEast,
        );
        _current.vAcc = sigmaUp;
        _current.hasMeasuredAccuracy = true;
        _current.usesProvisionalAccuracy = false;
      }
      return _snapshot();
    } else if (type.endsWith('VTG') && parts.length >= 8) {
      // FIX70: speed / course over ground (used by the AI diagnostician to
      // ignore multipath alerts while walking). Silent: no fix snapshot.
      final course = double.tryParse(parts[1]);
      final kmh = parts.length > 7 ? double.tryParse(parts[7]) : null;
      if (kmh != null && kmh.isFinite && kmh >= 0) {
        _current.speedMetersPerSecond = kmh / 3.6;
      }
      if (course != null && course.isFinite) {
        _current.bearingDegrees = course;
      }
      return null;
    } else if (type.endsWith('RMC') && parts.length >= 7) {
      if (parts.length > 9) _current.date = parts[9];
      // Position comes only from GGA; RMC adds date, speed and course.
      if (parts[2] == 'A' && hasLivePosition) {
        final speedKnots = parts.length > 7 ? double.tryParse(parts[7]) : null;
        final course = parts.length > 8 ? double.tryParse(parts[8]) : null;
        if (speedKnots != null && speedKnots.isFinite) {
          _current.speedMetersPerSecond = speedKnots * 0.514444;
        }
        if (course != null && course.isFinite) {
          _current.bearingDegrees = course;
        }
        return _snapshot();
      }
    }
    return null;
  }

  // GST is the only source of measured position accuracy. Until a valid,
  // fresh GST arrives, accuracy remains unavailable (99.9 sentinel + flag).
  void _estimateAccuracyFromQuality() {
    _current.hAcc = 99.9;
    _current.vAcc = 99.9;
    _current.hasMeasuredAccuracy = false;
    _current.usesProvisionalAccuracy = false;
  }

  GnssFix _snapshot() => GnssFix(
        lat: _current.lat,
        lon: _current.lon,
        alt: _current.alt,
        fixQuality: _current.fixQuality,
        sats: _current.sats,
        pdop: _current.pdop,
        hdop: _current.hdop,
        vdop: _current.vdop,
        hAcc: _current.hAcc,
        vAcc: _current.vAcc,
        usesProvisionalAccuracy: _current.usesProvisionalAccuracy,
        diffAgeSeconds: _current.diffAgeSeconds,
        rmsResidual: _current.rmsResidual,
        hasMeasuredAccuracy: _current.hasMeasuredAccuracy,
        geoidSeparation: _current.geoidSeparation,
        speedMetersPerSecond: _current.speedMetersPerSecond,
        bearingDegrees: _current.bearingDegrees,
        date: _current.date,
        utcTime: _current.utcTime,
      );

  static double? _finiteNumber(
    String value, {
    required double min,
    required double max,
  }) {
    if (value.isEmpty) return null;
    final parsed = double.tryParse(value);
    if (parsed == null || !parsed.isFinite || parsed < min || parsed > max) {
      return null;
    }
    return parsed;
  }

  double? _parseDegMin(String value, String hemisphere) {
    if (value.isEmpty || value.trim() != value) return null;
    final isLatitude = hemisphere == 'N' || hemisphere == 'S';
    final isLongitude = hemisphere == 'E' || hemisphere == 'W';
    if (!isLatitude && !isLongitude) return null;
    final parsed = double.tryParse(value);
    if (parsed == null || !parsed.isFinite || parsed < 0) return null;

    final degrees = (parsed / 100.0).floor();
    final minutes = parsed - degrees * 100.0;
    final maxDegrees = isLatitude ? 90 : 180;
    if (minutes < 0 || minutes >= 60 || degrees > maxDegrees) return null;
    if (degrees == maxDegrees && minutes != 0) return null;

    var decimal = degrees + minutes / 60.0;
    if (hemisphere == 'S' || hemisphere == 'W') decimal = -decimal;
    if (!decimal.isFinite) return null;
    return decimal;
  }
}
