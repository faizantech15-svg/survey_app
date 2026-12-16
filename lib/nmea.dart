import 'dart:math';

class GnssFix {
  double? lat, lon, alt, hdop, hAcc, vAcc;
  int quality = 0, sats = 0;
  String time = '';
  bool isPhoneGps = false;

  String get qualityName => isPhoneGps
      ? 'Phone GPS'
      : const {
          0: 'No Fix',
          1: 'GPS (Single)',
          2: 'DGPS / SBAS',
          4: 'RTK Fixed',
          5: 'RTK Float',
        }[quality] ??
        'Fix ($quality)';

  double? get effectiveHAcc => hAcc ?? (hdop != null ? hdop! * 0.5 : null);
  double? get effectiveVAcc => vAcc ?? (hdop != null ? hdop! * 0.8 : null);
}

class NmeaParser {
  final fix = GnssFix();
  String _buf = '';
  String? lastGga;

  bool feed(String chunk) {
    _buf += chunk;
    bool updated = false;
    int idx;
    while ((idx = _buf.indexOf('\n')) != -1) {
      final line = _buf.substring(0, idx).trim();
      _buf = _buf.substring(idx + 1);
      if (line.startsWith('\$') && _validChecksum(line)) {
        final body = line.substring(1, line.indexOf('*'));
        final parts = body.split(',');
        if (parts[0].endsWith('GGA') && parts.length >= 10) {
          lastGga = line;
          _parseGga(parts);
          updated = true;
        } else if (parts[0].endsWith('GST') && parts.length >= 8) {
          _parseGst(parts);
          updated = true;
        }
      }
    }
    return updated;
  }

  void _parseGga(List<String> p) {
    fix.isPhoneGps = false;
    fix.time = p[1];
    fix.lat = _dmToDd(p[2], p[3]);
    fix.lon = _dmToDd(p[4], p[5]);
    fix.quality = int.tryParse(p[6]) ?? 0;
    fix.sats = int.tryParse(p[7]) ?? 0;
    fix.hdop = double.tryParse(p[8]);
    fix.alt = double.tryParse(p[9]);
  }

  void _parseGst(List<String> p) {
    final sLat = double.tryParse(p[6]);
    final sLon = double.tryParse(p[7]);
    if (sLat != null && sLon != null) {
      fix.hAcc = sqrt(sLat * sLat + sLon * sLon);
    }
    if (p.length >= 9) {
      fix.vAcc = double.tryParse(p[8]);
    }
  }

  double? _dmToDd(String raw, String hemi) {
    if (raw.isEmpty || !raw.contains('.')) return null;
    final dot = raw.indexOf('.');
    final degLen = dot - 2;
    if (degLen < 1) return null;
    final deg = double.tryParse(raw.substring(0, degLen));
    final min = double.tryParse(raw.substring(degLen));
    if (deg == null || min == null) return null;
    var dd = deg + min / 60.0;
    if (hemi == 'S' || hemi == 'W') dd = -dd;
    return dd;
  }

  bool _validChecksum(String line) {
    final star = line.indexOf('*');
    if (star == -1 || star + 3 > line.length) return false;
    int xor = 0;
    for (int i = 1; i < star; i++) {
      xor ^= line.codeUnitAt(i);
    }
    final expected = int.tryParse(line.substring(star + 1, star + 3), radix: 16);
    return xor == expected;
  }
}
