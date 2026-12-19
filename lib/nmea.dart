import 'dart:math' as math;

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
    this.hasMeasuredAccuracy = false,
    this.geoidSeparation,
    this.speedMetersPerSecond,
    this.bearingDegrees,
    this.date = '',
    this.utcTime = '',
  });
}

class NmeaParser {
  final GnssFix _current = GnssFix();
  final Map<String, Set<int>> _gsaInUseByConstellation =
      <String, Set<int>>{};
  bool _hasGst = false;

  GnssFix? parseLine(String line) {
    if (!line.startsWith('\$')) return null;
    final starIdx = line.indexOf('*');
    final body = starIdx > 0 ? line.substring(1, starIdx) : line.substring(1);
    final parts = body.split(',');
    if (parts.isEmpty) return null;

    final type = parts[0];
    if (type.endsWith('GGA') && parts.length >= 10) {
      _current.utcTime = parts[1];
      final lat = _parseDegMin(parts[2], parts[3]);
      final lon = _parseDegMin(parts[4], parts[5]);
      final q = int.tryParse(parts[6]) ?? 0;
      final sats = int.tryParse(parts[7]) ?? 0;
      final hdop = double.tryParse(parts[8]) ?? 99.9;
      final alt = double.tryParse(parts[9]);
      final geoidSeparation =
          parts.length > 11 ? double.tryParse(parts[11]) : null;
      final diffAge =
          parts.length > 13 ? double.tryParse(parts[13]) : null;

      if (lat != null && lon != null) {
        _current.lat = lat;
        _current.lon = lon;
      }
      _current.fixQuality = q;
      final gsaSatIds = <String>{
        for (final system in _gsaInUseByConstellation.entries)
          for (final id in system.value) '${system.key}:$id',
      };
      final gsaSatCount = gsaSatIds.length;
      if (gsaSatCount == 0) {
        _current.sats = sats;
      } else {
        _current.sats = gsaSatCount;
      }
      _current.hdop = hdop;
      if (alt != null) _current.alt = alt;
      if (geoidSeparation != null) {
        _current.geoidSeparation = geoidSeparation;
      }
      _current.diffAgeSeconds =
          diffAge != null && diffAge.isFinite && diffAge >= 0
          ? diffAge
          : null;

      if (!_hasGst) {
        _estimateAccuracyFromQuality();
        if (q == 4) {
          // LG290P fallback: no GST yet.
          final hFactor =
              hdop.isFinite && hdop > 0 && hdop < 50 ? hdop : 1.0;
          _current.hAcc = 0.012 * hFactor;
          _current.vAcc = 0.020 * hFactor;
          _current.hasMeasuredAccuracy = true;
          _current.usesProvisionalAccuracy = true;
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
      final constellation = type.startsWith('GP')
          ? 'GP'
          : type.startsWith('GL')
              ? 'GL'
              : type.startsWith('GA')
                  ? 'GA'
                  : (type.startsWith('GB') || type.startsWith('BD'))
                      ? 'GB'
                      : type.startsWith('GN')
                          ? 'GN'
                          : type.substring(0, 2);
      final resolvedConstellation = constellation == 'GN' &&
              systemId != null
          ? switch (systemId) {
              1 => 'GP',
              2 => 'GL',
              3 => 'GA',
              4 => 'GB',
              5 => 'GQ',
              6 => 'GI',
              7 => 'GS',
              _ => 'GN',
            }
          : constellation;
      final constellationIds = <int>{};
      for (var index = 3; index <= 14 && index < parts.length; index++) {
        final id = int.tryParse(parts[index]);
        if (id != null && id > 0) {
          constellationIds.add(id);
        }
      }
      _gsaInUseByConstellation[resolvedConstellation] = constellationIds;
      _current.sats = <String>{
        for (final system in _gsaInUseByConstellation.entries)
          for (final id in system.value) '${system.key}:$id',
      }.length;
      _current.pdop = pdop != null && pdop.isFinite ? pdop : 99.9;
      _current.hdop = hdop != null && hdop.isFinite ? hdop : 99.9;
      _current.vdop = vdop != null && vdop.isFinite ? vdop : 99.9;
      return _snapshot();
    } else if (type.endsWith('GST')) {
      _hasGst = false;
      _current.hasMeasuredAccuracy = false;
      _current.usesProvisionalAccuracy = false;
      if (parts.length < 9) return _snapshot();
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
        _current.hAcc = math.sqrt(
          sigmaNorth * sigmaNorth + sigmaEast * sigmaEast,
        );
        _current.vAcc = sigmaUp;
        _current.hasMeasuredAccuracy = true;
        _current.usesProvisionalAccuracy = false;
      }
      return _snapshot();
    } else if (type.endsWith('RMC') && parts.length >= 7) {
      if (parts.length > 9) _current.date = parts[9];
      if (parts[2] == 'A') {
        final lat = _parseDegMin(parts[3], parts[4]);
        final lon = _parseDegMin(parts[5], parts[6]);
        if (lat != null && lon != null) {
          _current.lat = lat;
          _current.lon = lon;
          final speedKnots = parts.length > 7
              ? double.tryParse(parts[7])
              : null;
          final course = parts.length > 8 ? double.tryParse(parts[8]) : null;
          if (speedKnots != null && speedKnots.isFinite) {
            _current.speedMetersPerSecond = speedKnots * 0.514444;
          }
          if (course != null && course.isFinite) {
            _current.bearingDegrees = course;
          }
          if (_current.fixQuality == 0) _current.fixQuality = 1;
          if (!_hasGst) _estimateAccuracyFromQuality();
          return _snapshot();
        }
      }
    }
    return null;
  }

  void _estimateAccuracyFromQuality() {
    final hFactor = _current.hdop > 0 && _current.hdop < 50
        ? _current.hdop
        : 1.0;
    if (_current.fixQuality == 4) {
      _current.hAcc = 0.012 * hFactor;
      _current.vAcc = 0.020 * hFactor;
      _current.hasMeasuredAccuracy = true;
      _current.usesProvisionalAccuracy = true;
    } else if (_current.fixQuality == 5) {
      _current.hAcc = 0.22 * hFactor;
      _current.vAcc = 0.35 * hFactor;
      _current.hasMeasuredAccuracy = false;
      _current.usesProvisionalAccuracy = false;
    } else if (_current.fixQuality == 2) {
      _current.hAcc = 0.60 * hFactor;
      _current.vAcc = 1.00 * hFactor;
      _current.hasMeasuredAccuracy = false;
      _current.usesProvisionalAccuracy = false;
    } else if (_current.fixQuality == 1) {
      _current.hAcc = 1.80 * hFactor;
      _current.vAcc = 2.80 * hFactor;
      _current.hasMeasuredAccuracy = false;
      _current.usesProvisionalAccuracy = false;
    } else {
      _current.hAcc = 99.9;
      _current.vAcc = 99.9;
      _current.hasMeasuredAccuracy = false;
      _current.usesProvisionalAccuracy = false;
    }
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
    hasMeasuredAccuracy: _current.hasMeasuredAccuracy,
    geoidSeparation: _current.geoidSeparation,
    speedMetersPerSecond: _current.speedMetersPerSecond,
    bearingDegrees: _current.bearingDegrees,
    date: _current.date,
    utcTime: _current.utcTime,
  );

  double? _parseDegMin(String value, String hemisphere) {
    if (value.isEmpty) return null;
    final parsed = double.tryParse(value);
    if (parsed == null || !parsed.isFinite) return null;
    final degrees = (parsed / 100.0).floor();
    final minutes = parsed - degrees * 100.0;
    var decimal = degrees + minutes / 60.0;
    if (hemisphere == 'S' || hemisphere == 'W') decimal = -decimal;
    return decimal;
  }
}

enum GnssQualityStatus { single, float, fixed }

class GnssQualityEngine {
  GnssQualityStatus _status = GnssQualityStatus.single;
  int _qualifiedEpochs = 0;
  String? _lastEpochId;
  DateTime? _firstQualifiedAt;
  DateTime? _lastQualifiedAt;
  double? _lastQualifiedLat;
  double? _lastQualifiedLon;

  GnssQualityStatus get status => _status;

  void reset() => _reset(GnssQualityStatus.single);

  GnssQualityStatus evaluate({
    required GnssFix fix,
    required DateTime now,
    required bool externalReceiverConnected,
    required bool phoneGps,
    required bool ggaFresh,
    required bool gsaFresh,
    required bool gstFresh,
    required bool corsFresh,
    required double? differentialAgeSeconds,
    bool newGgaEpoch = false,
  }) {
    if (phoneGps || !externalReceiverConnected || fix.fixQuality <= 1) {
      _reset(GnssQualityStatus.single);
      return _status;
    }
    if (fix.fixQuality != 4 && fix.fixQuality != 5 && fix.fixQuality != 2) {
      _reset(GnssQualityStatus.single);
      return _status;
    }

    final age = differentialAgeSeconds;
    final meetsFixedCriteria =
        fix.fixQuality == 4 &&
        fix.sats >= 12 &&
        fix.pdop.isFinite &&
        fix.pdop <= 2.0 &&
        fix.hdop.isFinite &&
        fix.hdop <= 1.5 &&
        fix.hasMeasuredAccuracy &&
        fix.hAcc.isFinite &&
        fix.hAcc >= 0 &&
        fix.hAcc <= 0.05 &&
        fix.vAcc.isFinite &&
        fix.vAcc >= 0 &&
        fix.vAcc <= 0.08 &&
        (age == null ||
            (age.isFinite && age >= 0 && age <= 5.0)) &&
        ggaFresh &&
        gsaFresh &&
        gstFresh &&
        corsFresh;

    if (!meetsFixedCriteria) {
      _qualifiedEpochs = 0;
      _lastEpochId = null;
      _firstQualifiedAt = null;
      _lastQualifiedAt = null;
      _lastQualifiedLat = null;
      _lastQualifiedLon = null;
      _status = GnssQualityStatus.float;
      return _status;
    }

    if (newGgaEpoch && fix.lat != null && fix.lon != null) {
      final epochId = fix.utcTime;
      if (epochId.isEmpty || epochId != _lastEpochId) {
        final previousAt = _lastQualifiedAt;
        final previousLat = _lastQualifiedLat;
        final previousLon = _lastQualifiedLon;
        final elapsedSeconds = previousAt == null
            ? 0.0
            : now.difference(previousAt).inMilliseconds / 1000.0;
        final movedMeters = previousLat == null || previousLon == null
            ? 0.0
            : _distanceMeters(previousLat, previousLon, fix.lat!, fix.lon!);
        final isMultipathJump =
            previousAt != null &&
            elapsedSeconds > 0 &&
            movedMeters > 0.5 + 5.0 * elapsedSeconds;

        if (previousAt == null ||
            isMultipathJump ||
            elapsedSeconds > 2.0) {
          _qualifiedEpochs = 1;
          _firstQualifiedAt = now;
          _lastQualifiedAt = now;
        } else if (elapsedSeconds >= 0.8) {
          _qualifiedEpochs++;
          _lastQualifiedAt = now;
        }
        _lastQualifiedLat = fix.lat;
        _lastQualifiedLon = fix.lon;
        _lastEpochId = epochId;
      }
    }

    final stableDuration = _firstQualifiedAt == null
        ? Duration.zero
        : now.difference(_firstQualifiedAt!);
    _status = _qualifiedEpochs >= 3 &&
            stableDuration >= const Duration(seconds: 3)
        ? GnssQualityStatus.fixed
        : GnssQualityStatus.float;
    return _status;
  }

  void _reset(GnssQualityStatus status) {
    _qualifiedEpochs = 0;
    _lastEpochId = null;
    _firstQualifiedAt = null;
    _lastQualifiedAt = null;
    _lastQualifiedLat = null;
    _lastQualifiedLon = null;
    _status = status;
  }

  double _distanceMeters(double lat1, double lon1, double lat2, double lon2) {
    const radius = 6371000.0;
    const radiansPerDegree = 0.017453292519943295;
    final dLat = (lat2 - lat1) * radiansPerDegree;
    final dLon = (lon2 - lon1) * radiansPerDegree;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1 * radiansPerDegree) *
            math.cos(lat2 * radiansPerDegree) *
            math.sin(dLon / 2) *
            math.sin(dLon / 2);
    return radius * 2 * math.asin(math.sqrt(a.clamp(0.0, 1.0)));
  }
}
