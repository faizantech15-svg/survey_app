class GnssFix {
  double? lat;
  double? lon;
  double? alt;
  int fixQuality;
  int sats;
  double hdop;
  double hAcc; // Horizontal accuracy in meters
  double vAcc; // Vertical accuracy in meters
  String utcTime;

  GnssFix({
    this.lat,
    this.lon,
    this.alt,
    this.fixQuality = 0,
    this.sats = 0,
    this.hdop = 99.9,
    this.hAcc = 99.9,
    this.vAcc = 99.9,
    this.utcTime = '',
  });
}

class NmeaParser {
  final GnssFix _current = GnssFix();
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

      if (lat != null && lon != null) {
        _current.lat = lat;
        _current.lon = lon;
      }
      _current.fixQuality = q;
      _current.sats = sats;
      _current.hdop = hdop;
      if (alt != null) _current.alt = alt;

      if (!_hasGst) {
        _estimateAccuracyFromQuality();
      }
      return _snapshot();
    } else if (type.endsWith('GST') && parts.length >= 9) {
      // $GPGST / $GNGST: field 6 = sigma_lat, field 7 = sigma_lon, field 8 = sigma_alt
      final sLat = double.tryParse(parts[6]);
      final sLon = double.tryParse(parts[7]);
      final sAlt = double.tryParse(parts[8]);
      if (sLat != null && sLon != null) {
        _hasGst = true;
        final h = _sqrt(sLat * sLat + sLon * sLon);
        _current.hAcc = h;
        _current.vAcc = sAlt ?? (h * 1.5);
        return _snapshot();
      }
    } else if (type.endsWith('RMC') && parts.length >= 7) {
      if (parts[2] == 'A') {
        final lat = _parseDegMin(parts[3], parts[4]);
        final lon = _parseDegMin(parts[5], parts[6]);
        if (lat != null && lon != null) {
          _current.lat = lat;
          _current.lon = lon;
          if (_current.fixQuality == 0) _current.fixQuality = 1;
          if (!_hasGst) _estimateAccuracyFromQuality();
          return _snapshot();
        }
      }
    }
    return null;
  }

  void _estimateAccuracyFromQuality() {
    final hFactor = _current.hdop > 0 && _current.hdop < 50 ? _current.hdop : 1.0;
    if (_current.fixQuality == 4) {
      // RTK Fixed: ~1.0 to 1.8 cm
      _current.hAcc = 0.012 * hFactor;
      _current.vAcc = 0.020 * hFactor;
    } else if (_current.fixQuality == 5) {
      // RTK Float: ~15 to 40 cm
      _current.hAcc = 0.22 * hFactor;
      _current.vAcc = 0.35 * hFactor;
    } else if (_current.fixQuality == 2) {
      // DGPS
      _current.hAcc = 0.60 * hFactor;
      _current.vAcc = 1.00 * hFactor;
    } else if (_current.fixQuality == 1) {
      // Single / Autonomous
      _current.hAcc = 1.80 * hFactor;
      _current.vAcc = 2.80 * hFactor;
    } else {
      _current.hAcc = 99.9;
      _current.vAcc = 99.9;
    }
  }

  double _sqrt(double v) {
    if (v <= 0) return 0;
    double x = v;
    for (int i = 0; i < 12; i++) {
      x = 0.5 * (x + v / x);
    }
    return x;
  }

  GnssFix _snapshot() {
    return GnssFix(
      lat: _current.lat,
      lon: _current.lon,
      alt: _current.alt,
      fixQuality: _current.fixQuality,
      sats: _current.sats,
      hdop: _current.hdop,
      hAcc: _current.hAcc,
      vAcc: _current.vAcc,
      utcTime: _current.utcTime,
    );
  }

  double? _parseDegMin(String val, String hemi) {
    if (val.isEmpty) return null;
    final d = double.tryParse(val);
    if (d == null) return null;
    final deg = (d / 100.0).floor();
    final min = d - (deg * 100.0);
    double dec = deg + (min / 60.0);
    if (hemi == 'S' || hemi == 'W') dec = -dec;
    return dec;
  }
}
