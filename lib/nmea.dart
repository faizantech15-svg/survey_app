class GnssFix {
  double? lat;
  double? lon;
  double? alt;
  int fixQuality;
  int sats;
  double hdop;
  String utcTime;

  GnssFix({
    this.lat,
    this.lon,
    this.alt,
    this.fixQuality = 0,
    this.sats = 0,
    this.hdop = 99.9,
    this.utcTime = '',
  });
}

class NmeaParser {
  final GnssFix _current = GnssFix();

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

      return GnssFix(
        lat: _current.lat,
        lon: _current.lon,
        alt: _current.alt,
        fixQuality: _current.fixQuality,
        sats: _current.sats,
        hdop: _current.hdop,
        utcTime: _current.utcTime,
      );
    } else if (type.endsWith('RMC') && parts.length >= 7) {
      if (parts[2] == 'A') {
        final lat = _parseDegMin(parts[3], parts[4]);
        final lon = _parseDegMin(parts[5], parts[6]);
        if (lat != null && lon != null) {
          _current.lat = lat;
          _current.lon = lon;
          if (_current.fixQuality == 0) _current.fixQuality = 1;
          return GnssFix(
            lat: _current.lat,
            lon: _current.lon,
            alt: _current.alt,
            fixQuality: _current.fixQuality,
            sats: _current.sats,
            hdop: _current.hdop,
            utcTime: _current.utcTime,
          );
        }
      }
    }
    return null;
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
