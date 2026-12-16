class GnssFix {
  double? lat, lon, alt, hdop;
  int quality = 0, sats = 0;
  String time = '';
  String get qualityName => const {
        0: 'No fix', 1: 'Single', 2: 'DGPS', 4: 'RTK Fixed', 5: 'RTK Float'
      }[quality] ?? 'Q$quality';
}

class NmeaParser {
  final GnssFix fix = GnssFix();
  String _buf = '';
  String? lastGga;

  /// Feed raw bytes; returns true if fix updated.
  bool feed(String chunk) {
    _buf += chunk;
    var updated = false;
    int i;
    while ((i = _buf.indexOf('\n')) >= 0) {
      final line = _buf.substring(0, i).trim();
      _buf = _buf.substring(i + 1);
      if (line.startsWith(r'$') && line.contains('GGA,') && _checksumOk(line)) {
        lastGga = line;
        _parseGga(line);
        updated = true;
      }
    }
    if (_buf.length > 2000) _buf = '';
    return updated;
  }

  bool _checksumOk(String s) {
    final star = s.indexOf('*');
    if (star < 0 || star + 3 > s.length) return false;
    var c = 0;
    for (var k = 1; k < star; k++) c ^= s.codeUnitAt(k);
    return c.toRadixString(16).toUpperCase().padLeft(2, '0') ==
        s.substring(star + 1, star + 3).toUpperCase();
  }

  double? _deg(String v, String h) {
    if (v.isEmpty) return null;
    final d = v.indexOf('.') - 2;
    final deg = double.parse(v.substring(0, d));
    final min = double.parse(v.substring(d));
    var r = deg + min / 60;
    if (h == 'S' || h == 'W') r = -r;
    return r;
  }

  void _parseGga(String line) {
    final f = line.split('*').first.split(',');
    if (f.length < 10) return;
    fix.time = f[1];
    fix.lat = _deg(f[2], f[3]);
    fix.lon = _deg(f[4], f[5]);
    fix.quality = int.tryParse(f[6]) ?? 0;
    fix.sats = int.tryParse(f[7]) ?? 0;
    fix.hdop = double.tryParse(f[8]);
    fix.alt = double.tryParse(f[9]);
  }
}
