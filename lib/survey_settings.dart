import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// M.F PLUS — SINGLE SOURCE OF TRUTH for:
///   * Locked Bihar CRS / UTM engine (WGS84 / UTM Zone 45N)
///   * Locked Bihar land-area ratio (1 Katha = 4.366 Decimal = 1901.83 sq.ft)
///   * Active `Settings -> Units` category & unit selection
///   * Smart distance formatting (`ft` with auto `km / ft` above 1 km)
class SurveySettings {
  static const int defaultZone = 45;
  static const bool defaultNorth = true;
  static const double defaultDecimalPerKatha = 4.366;
  static const double defaultLaggiHath = 6.5;
  static const double sqFtPerSqM = 10.7639104167;
  static const double sqFtPerDecimal = 435.6;
  static const double sqFtPerAcre = 43560.0;
  static const double feetPerMeter = 3.280839895;
  static const double metersPerMile = 1609.344;
  static const double hathFeet = 1.5;

  /// Locked display string for `Area` in the 2-dropdown Units dialog.
  static const String lockedAreaValueText = 'Bihar standard';

  /// Area & Length unit choices (managed exclusively in `Settings -> Units`).
  static const List<String> areaUnitOptions = [
    'Katha',
    'Sq. Feet',
    'Sq. Meter',
    'Feet',
    'Meter',
  ];
  static const List<String> lengthUnitOptions = [
    'Feet (ft)',
    'Meter (m)',
    'Kilometer (km)',
    'Mile (mi)',
  ];

  // WGS84 / UTM constants
  static const double _a = 6378137.0;
  static const double _f = 1 / 298.257223563;
  static const double _k0 = 0.9996;
  static const double _e2 = _f * (2 - _f);

  /// true : polygon area = UTM grid area / (grid scale factor)^2 -> true ground area.
  static const bool applyGridScaleCorrection = true;

  // Permanently locked Bihar survey standards.
  static int zone = defaultZone;
  static bool north = defaultNorth;
  static double decimalPerKatha = defaultDecimalPerKatha;
  static double laggiHath = defaultLaggiHath;

  // Active user preferences.
  static String unitCategory = 'area'; // 'area' | 'length'
  static String areaUnit = 'Katha'; // one of areaUnitOptions
  static String lengthUnit = 'ft'; // 'ft' | 'm' | 'km' | 'mi'

  // FIX70: AI Co-Pilot preferences (offline by default; cloud is opt-in).
  static bool aiHindiAlerts = true;
  static bool aiVoiceHints = true;
  static bool aiCloudEnabled = false;
  static String aiApiKey = '';
  static const FlutterSecureStorage _secureStorage = FlutterSecureStorage();
  static Future<void> loadSecureSecrets(SharedPreferences prefs) async {
    String? key;
    try {
      key = await _secureStorage.read(key: 'ai_api_key');
    } catch (_) {
      key = null;
    }
    // One-time migration from legacy plaintext preference into Android Keystore.
    final legacy = prefs.getString('ai_api_key') ?? prefs.getString('ai_key');
    if ((key == null || key.isEmpty) && legacy != null && legacy.isNotEmpty) {
      key = legacy;
      try {
        await _secureStorage.write(key: 'ai_api_key', value: legacy);
        await prefs.remove('ai_api_key');
        await prefs.remove('ai_key');
      } catch (_) {}
    } else {
      await prefs.remove('ai_api_key');
      await prefs.remove('ai_key');
    }
    aiApiKey = key ?? '';
  }

  static String aiCloudModel = 'claude-haiku-5-5';

  static String get zoneLabel => '45N';
  static double get centralMeridianDeg => (defaultZone - 1) * 6.0 - 180.0 + 3.0;
  static double get centralMeridianRad => centralMeridianDeg * math.pi / 180.0;
  static double get falseNorthing => 0.0;
  static double get kathaSqFt => defaultDecimalPerKatha * sqFtPerDecimal;
  static double get kathaSqM => kathaSqFt / sqFtPerSqM;

  static String get lengthUnitLabel => switch (lengthUnit) {
        'm' => 'Meter (m)',
        'km' => 'Kilometer (km)',
        'mi' => 'Mile (mi)',
        _ => 'Feet (ft)',
      };

  static void setLengthUnitFromLabel(String label) {
    final l = label.toLowerCase();
    if (l.contains('kilometer') || l == 'km') {
      lengthUnit = 'km';
    } else if (l.contains('mile') || l == 'mi') {
      lengthUnit = 'mi';
    } else if (l.contains('meter') || l == 'm') {
      lengthUnit = 'm';
    } else {
      lengthUnit = 'ft';
    }
  }

  static void resetDefaults() {
    zone = defaultZone;
    north = defaultNorth;
    decimalPerKatha = defaultDecimalPerKatha;
    laggiHath = defaultLaggiHath;
    unitCategory = 'area';
    areaUnit = 'Katha';
    lengthUnit = 'ft';
  }

  // ---- Locked Katha <-> Laggi helpers (kept for compatibility) -----------
  static double decimalPerKathaFromHath(double hath) => defaultDecimalPerKatha;
  static double hathFromDecimalPerKatha(double dec) => defaultLaggiHath;
  static void setDecimalPerKatha(double v) {
    decimalPerKatha = defaultDecimalPerKatha;
    laggiHath = defaultLaggiHath;
  }

  static void setLaggiHath(double hath) {
    decimalPerKatha = defaultDecimalPerKatha;
    laggiHath = defaultLaggiHath;
  }

  static void loadFrom(SharedPreferences p) {
    // Always enforce Bihar lock: UTM 45N & 1 Katha = 4.366 Decimal.
    zone = defaultZone;
    north = defaultNorth;
    decimalPerKatha = defaultDecimalPerKatha;
    laggiHath = defaultLaggiHath;
    final cat = p.getString('sv_unit_category');
    unitCategory = cat == 'length' ? 'length' : 'area';
    final aUnit = p.getString('sv_area_unit');
    areaUnit =
        (aUnit != null && areaUnitOptions.contains(aUnit)) ? aUnit : 'Katha';
    final lUnit = p.getString('sv_length_unit');
    lengthUnit = const {'ft', 'm', 'km', 'mi'}.contains(lUnit) ? lUnit! : 'ft';
    aiHindiAlerts = p.getBool('ai_hindi_alerts') ?? true;
    aiVoiceHints = p.getBool('ai_voice_hints') ?? true;
    aiCloudEnabled = p.getBool('ai_cloud_enabled') ?? false;
    // aiApiKey is populated separately from Keystore-backed secure storage.
    aiCloudModel = p.getString('ai_cloud_model') ?? 'claude-haiku-5-5';
  }

  static Future<void> saveTo(SharedPreferences p) async {
    await p.setInt('sv_utm_zone', defaultZone);
    await p.setBool('sv_utm_north', defaultNorth);
    await p.setDouble('sv_dec_per_katha', defaultDecimalPerKatha);
    await p.setDouble('sv_laggi_hath', defaultLaggiHath);
    await p.setString('sv_unit_category', unitCategory);
    await p.setString('sv_area_unit', areaUnit);
    await p.setString('sv_length_unit', lengthUnit);
    await p.setBool('ai_hindi_alerts', aiHindiAlerts);
    await p.setBool('ai_voice_hints', aiVoiceHints);
    await p.setBool('ai_cloud_enabled', aiCloudEnabled);
    await p.remove(
        'ai_api_key'); // Never persist secrets in plain preferences or project backups.
    try {
      if (aiApiKey.trim().isEmpty) {
        await _secureStorage.delete(key: 'ai_api_key');
      } else {
        await _secureStorage.write(key: 'ai_api_key', value: aiApiKey.trim());
      }
    } catch (_) {}
    await p.setString('ai_cloud_model', aiCloudModel);
  }

  // ---- Smart Distance Formatting (respects Settings -> Units) ------------
  static String formatWithCommas(double value, {int decimals = 2}) {
    final safe = value.isFinite ? value : 0.0;
    final fixed = safe.toStringAsFixed(decimals);
    final parts = fixed.split('.');
    final intPart = parts[0];
    final neg = intPart.startsWith('-');
    final digits = neg ? intPart.substring(1) : intPart;
    final buf = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      final pos = digits.length - i;
      buf.write(digits[i]);
      if (pos > 1 && pos % 3 == 1) buf.write(',');
    }
    final prefix = neg ? '-' : '';
    return parts.length > 1
        ? '$prefix${buf.toString()}.${parts[1]}'
        : '$prefix${buf.toString()}';
  }

  /// Smart length formatter:
  /// - `ft` mode: `< 1 km (3280.84 ft)` -> `319.18 ft`,
  ///              `>= 1 km` -> `228.92 km / 751,041.64 ft`.
  /// - `m` / `km` / `mi` modes follow active `Settings -> Units`.
  static String formatSmartDistance(double meters) {
    final m = meters.isFinite && meters >= 0 ? meters : 0.0;
    switch (lengthUnit) {
      case 'm':
        if (m >= 1000.0) {
          return '${formatWithCommas(m / 1000.0, decimals: 3)} km';
        }
        return '${formatWithCommas(m, decimals: 2)} m';
      case 'km':
        return '${formatWithCommas(m / 1000.0, decimals: 3)} km';
      case 'mi':
        return '${formatWithCommas(m / metersPerMile, decimals: 3)} mi';
      case 'ft':
      default:
        final ft = m * feetPerMeter;
        if (m >= 1000.0 || ft >= 3280.84) {
          final km = m / 1000.0;
          return '${formatWithCommas(km, decimals: 2)} km / ${formatWithCommas(ft, decimals: 2)} ft';
        }
        return '${ft.toStringAsFixed(2)} ft';
    }
  }

  // ---- Area unit conversions (locked 4.366 Dec / Katha) ------------------
  static double sqFeet(double m2) => m2 * sqFtPerSqM;
  static double decimal(double m2) => sqFeet(m2) / sqFtPerDecimal;
  static double katha(double m2) => decimal(m2) / defaultDecimalPerKatha;
  static double dhur(double m2) => katha(m2) * 20.0;
  static double dhurki(double m2) => dhur(m2) * 20.0;
  static double bigha(double m2) => katha(m2) / 20.0;
  static double acre(double m2) => sqFeet(m2) / sqFtPerAcre;

  /// Short on-screen area, e.g. `5 Katha 4 Dhur`.
  static String formatKathaDhur(double m2) {
    final tenths = (dhur(m2) * 10).round(); // round first so 20 Dhur carries
    final k = tenths ~/ 200;
    final rest = (tenths % 200) / 10;
    final d = rest == rest.roundToDouble()
        ? rest.toStringAsFixed(0)
        : rest.toStringAsFixed(1);
    return k > 0 ? '$k Katha $d Dhur' : '$d Dhur';
  }

  static String formatArea(double m2) =>
      '${formatKathaDhur(m2)}  ·  ${decimal(m2).toStringAsFixed(2)} Dismil  ·  '
      '${sqFeet(m2).toStringAsFixed(0)} sq.ft';

  // ---- ONE UTM engine (Zone 45N default) ---------------------------------
  static double zoneCentralMeridianRad(int z) =>
      ((z - 1) * 6 - 180 + 3) * math.pi / 180.0;

  /// WGS84 lat/lon (deg) -> `[northing, easting]` (m).
  static bool _isValidLatLon(double lat, double lon) =>
      lat.isFinite &&
      lon.isFinite &&
      lat >= -80 &&
      lat <= 84 &&
      lon >= -180 &&
      lon <= 180;

  static void _validateLatLon(double lat, double lon) {
    if (!_isValidLatLon(lat, lon)) {
      throw ArgumentError('Invalid WGS84 latitude/longitude');
    }
  }

  static double utmDistanceMeters(
      double lat1, double lon1, double lat2, double lon2,
      {bool? groundCorrected}) {
    // A bad fix must not crash a live readout: report no distance.
    if (!_isValidLatLon(lat1, lon1) || !_isValidLatLon(lat2, lon2)) return 0.0;
    final a = latLonToUtm(lat1, lon1);
    final b = latLonToUtm(lat2, lon2);
    final dn = b[0] - a[0];
    final de = b[1] - a[1];
    final d = math.sqrt(dn * dn + de * de);
    // Same ground basis as polygonAreaSqM.
    if (!(groundCorrected ?? applyGridScaleCorrection)) return d;
    return d / _gridScaleFactor((lat1 + lat2) / 2, (a[1] + b[1]) / 2);
  }

  static double utmPolylineLengthMeters(List<LatLng> pts,
      {bool closed = false}) {
    var total = 0.0;
    final n = closed && pts.length > 2 ? pts.length : pts.length - 1;
    for (var i = 0; i < n; i++) {
      final b = pts[(i + 1) % pts.length];
      total += utmDistanceMeters(
          pts[i].latitude, pts[i].longitude, b.latitude, b.longitude);
    }
    return total;
  }

  static List<double> latLonToUtm(double lat, double lon,
      {int? zone, bool? north}) {
    _validateLatLon(lat, lon);
    final z = zone ?? defaultZone;
    if (z < 1 || z > 60) throw ArgumentError.value(z, 'zone', 'must be 1..60');
    final isNorth = north ?? defaultNorth;
    if ((isNorth && lat < 0) || (!isNorth && lat >= 0)) {
      throw ArgumentError('Latitude is outside the selected UTM hemisphere');
    }
    final lon0 = zoneCentralMeridianRad(z);
    final e2 = _e2;
    final ep2 = e2 / (1 - e2);
    final phi = lat * math.pi / 180.0;
    final lam = lon * math.pi / 180.0;
    final sinP = math.sin(phi);
    final cosP = math.cos(phi);
    final tanP = math.tan(phi);
    final n = _a / math.sqrt(1 - e2 * sinP * sinP);
    final t = tanP * tanP;
    final c = ep2 * cosP * cosP;
    final aa = cosP * (lam - lon0);
    final m = _a *
        ((1 - e2 / 4 - 3 * e2 * e2 / 64 - 5 * e2 * e2 * e2 / 256) * phi -
            (3 * e2 / 8 + 3 * e2 * e2 / 32 + 45 * e2 * e2 * e2 / 1024) *
                math.sin(2 * phi) +
            (15 * e2 * e2 / 256 + 45 * e2 * e2 * e2 / 1024) *
                math.sin(4 * phi) -
            (35 * e2 * e2 * e2 / 3072) * math.sin(6 * phi));
    final aa2 = aa * aa;
    final aa3 = aa2 * aa;
    final aa4 = aa2 * aa2;
    final aa5 = aa4 * aa;
    final aa6 = aa4 * aa2;
    final easting = _k0 *
            n *
            (aa +
                (1 - t + c) * aa3 / 6 +
                (5 - 18 * t + t * t + 72 * c - 58 * ep2) * aa5 / 120) +
        500000.0;
    var northing = _k0 *
        (m +
            n *
                tanP *
                (aa2 / 2 +
                    (5 - t + 9 * c + 4 * c * c) * aa4 / 24 +
                    (61 - 58 * t + t * t + 600 * c - 330 * ep2) * aa6 / 720));
    if (!isNorth) northing += 10000000.0;
    return [northing, easting];
  }

  /// UTM `[northing, easting]` (m) -> `[lat, lon]` (deg).
  static List<double> utmToLatLon(double northing, double easting,
      {int? zone, bool? north}) {
    if (!northing.isFinite ||
        !easting.isFinite ||
        northing < 0 ||
        northing > 10000000 ||
        easting < 100000 ||
        easting > 900000) {
      throw ArgumentError('Invalid UTM northing/easting');
    }
    final z = zone ?? defaultZone;
    if (z < 1 || z > 60) throw ArgumentError.value(z, 'zone', 'must be 1..60');
    final isNorth = north ?? defaultNorth;
    final lon0 = zoneCentralMeridianRad(z);
    final e2 = _e2;
    final e1 = (1 - math.sqrt(1 - e2)) / (1 + math.sqrt(1 - e2));
    final ep2 = e2 / (1 - e2);
    final x = easting - 500000.0;
    final y = isNorth ? northing : northing - 10000000.0;
    final mm = y / _k0;
    final mu =
        mm / (_a * (1 - e2 / 4 - 3 * e2 * e2 / 64 - 5 * e2 * e2 * e2 / 256));
    final phi1 = mu +
        (3 * e1 / 2 - 27 * math.pow(e1, 3) / 32) * math.sin(2 * mu) +
        (21 * e1 * e1 / 16 - 55 * math.pow(e1, 4) / 32) * math.sin(4 * mu) +
        (151 * math.pow(e1, 3) / 96) * math.sin(6 * mu) +
        (1097 * math.pow(e1, 4) / 512) * math.sin(8 * mu);
    final s1 = math.sin(phi1);
    final c1p = math.cos(phi1);
    final c1 = ep2 * c1p * c1p;
    final t1 = (s1 / c1p) * (s1 / c1p);
    final n1 = _a / math.sqrt(1 - e2 * s1 * s1);
    final r1 = _a * (1 - e2) / math.pow(1 - e2 * s1 * s1, 1.5);
    final d = x / (n1 * _k0);
    final latRad = phi1 -
        (n1 * (s1 / c1p) / r1) *
            (d * d / 2 -
                (5 + 3 * t1 + 10 * c1 - 4 * c1 * c1 - 9 * ep2) *
                    math.pow(d, 4) /
                    24 +
                (61 +
                        90 * t1 +
                        298 * c1 +
                        45 * t1 * t1 -
                        252 * ep2 -
                        3 * c1 * c1) *
                    math.pow(d, 6) /
                    720);
    final lonRad = lon0 +
        (d -
                (1 + 2 * t1 + c1) * math.pow(d, 3) / 6 +
                (5 - 2 * c1 + 28 * t1 - 3 * c1 * c1 + 8 * ep2 + 24 * t1 * t1) *
                    math.pow(d, 5) /
                    120) /
            c1p;
    final lat = latRad * 180.0 / math.pi;
    final lon = lonRad * 180.0 / math.pi;
    _validateLatLon(lat, lon);
    return [lat, lon];
  }

  // ---- ONE polygon-area engine -------------------------------------------
  static double polygonAreaSqM(List<LatLng> pts) {
    if (pts.length < 3) return 0.0;
    return _ringAreaSqM(
        pts.length, (i) => pts[i].latitude, (i) => pts[i].longitude);
  }

  static double ringAreaSqMLonLat(Float64List verts, int start, int end) {
    final n = end - start;
    if (n < 3) return 0.0;
    return _ringAreaSqM(
        n, (i) => verts[(start + i) * 2 + 1], (i) => verts[(start + i) * 2]);
  }

  static double _ringAreaSqM(
      int n, double Function(int) latAt, double Function(int) lonAt) {
    final xs = List<double>.filled(n, 0.0);
    final ys = List<double>.filled(n, 0.0);
    var sumLat = 0.0;
    var sumX = 0.0;
    for (var i = 0; i < n; i++) {
      final lat = latAt(i);
      final lon = lonAt(i);
      if (!lat.isFinite || !lon.isFinite) return 0.0;
      final u = latLonToUtm(lat, lon);
      ys[i] = u[0];
      xs[i] = u[1];
      sumLat += lat;
      sumX += u[1];
    }
    final x0 = xs[0];
    final y0 = ys[0];
    var twice = 0.0;
    for (var i = 0, j = n - 1; i < n; j = i++) {
      final xi = xs[i] - x0;
      final yi = ys[i] - y0;
      final xj = xs[j] - x0;
      final yj = ys[j] - y0;
      twice += xj * yi - xi * yj;
    }
    var area = twice.abs() / 2.0;
    if (applyGridScaleCorrection && area > 0) {
      final k = _gridScaleFactor(sumLat / n, sumX / n);
      area /= k * k;
    }
    return area;
  }

  static double _gridScaleFactor(double latDeg, double easting) {
    final phi = latDeg * math.pi / 180.0;
    final s = math.sin(phi);
    final w = 1 - _e2 * s * s;
    final nu = _a / math.sqrt(w);
    final rho = _a * (1 - _e2) / (w * math.sqrt(w));
    final x = (easting - 500000.0) / _k0;
    return _k0 * (1 + x * x / (2 * rho * nu));
  }
}

/// FIX70: Settings -> AI Co-Pilot dialog (language, voice hints, optional
/// cloud API key). Every feature works offline without a key.
Future<void> showSurveyAiSettingsDialog(BuildContext context) async {
  final keyCtrl = TextEditingController(text: SurveySettings.aiApiKey);
  var hindi = SurveySettings.aiHindiAlerts;
  var voice = SurveySettings.aiVoiceHints;
  var cloud = SurveySettings.aiCloudEnabled;
  var obscure = true;
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => AlertDialog(
        title: const Text('AI Co-Pilot'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('हिंदी अलर्ट (Hindi alerts)'),
                value: hindi,
                onChanged: (v) => setS(() => hindi = v),
              ),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('आवाज़ संकेत (Voice hints)'),
                value: voice,
                onChanged: (v) => setS(() => voice = v),
              ),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('Cloud AI (optional)'),
                value: cloud,
                onChanged: (v) => setS(() => cloud = v),
              ),
              TextField(
                controller: keyCtrl,
                enabled: cloud,
                obscureText: obscure,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: 'Cloud AI API key (optional)',
                  isDense: true,
                  suffixIcon: IconButton(
                    icon: Icon(
                      obscure ? Icons.visibility : Icons.visibility_off,
                      size: 18,
                    ),
                    onPressed: () => setS(() => obscure = !obscure),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'सारी सुविधाएँ बिना key और बिना इंटरनेट के चलती हैं। Key सिर्फ़ '
                '"Cloud AI से समझाएँ" बटन के लिए है; केवल alert का टेक्स्ट भेजा '
                'जाता है, लोकेशन नहीं।',
                style: TextStyle(fontSize: 11, color: Colors.white60),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () async {
              SurveySettings.aiHindiAlerts = hindi;
              SurveySettings.aiVoiceHints = voice;
              SurveySettings.aiCloudEnabled = cloud;
              SurveySettings.aiApiKey = keyCtrl.text.trim();
              try {
                final prefs = await SharedPreferences.getInstance();
                await SurveySettings.saveTo(prefs);
              } catch (_) {}
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
  keyCtrl.dispose();
}
