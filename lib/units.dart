import 'dart:math';
import 'survey_settings.dart';

class SurveyUnits {
  static String formatAcc(double? meters) {
    if (meters == null || !meters.isFinite || meters < 0) return '-';
    final feet = meters * 3.280839895;
    final inches = feet * 12.0;
    if (!feet.isFinite || !inches.isFinite) return '-';
    return '${meters.toStringAsFixed(3)} m | ${feet.toStringAsFixed(2)} ft | ${inches.toStringAsFixed(1)} in';
  }

  /// 1 Jarib = 66 ft = 100 Kadi. Rounded in tenths of a Kadi so it carries.
  static String jaribKadi(double meters) {
    if (!meters.isFinite) return '-';
    final scaled = meters.abs() * 3.280839895 / 66 * 1000;
    if (!scaled.isFinite) return '-';
    final t = scaled.round();
    return '${t ~/ 1000} Jarib ${((t % 1000) / 10).toStringAsFixed(1)} Kadi';
  }

  /// Planar UTM Zone 45N distance (metres). USE THIS for every survey side,
  /// segment, stakeout and track distance so it agrees with the UTM polygon
  /// area. See [SurveySettings.utmDistanceMeters].
  static double utmDistanceMeters(
          double lat1, double lon1, double lat2, double lon2) =>
      SurveySettings.utmDistanceMeters(lat1, lon1, lat2, lon2);

  /// Spherical great-circle distance. Kept ONLY for long-range, non-survey
  /// readouts (e.g. distance to a far CORS base that may lie outside the
  /// UTM zone). Do not use it for plot sides.
  static double haversineMeters(
      double lat1, double lon1, double lat2, double lon2) {
    if (!_validLatLon(lat1, lon1) || !_validLatLon(lat2, lon2)) return 0.0;
    const r = 6371000.0;
    final dLat = (lat2 - lat1) * pi / 180.0;
    final dLon = (lon2 - lon1) * pi / 180.0;
    final rawA = sin(dLat / 2) * sin(dLat / 2) +
        cos(lat1 * pi / 180.0) *
            cos(lat2 * pi / 180.0) *
            sin(dLon / 2) *
            sin(dLon / 2);
    final a = rawA.clamp(0.0, 1.0).toDouble();
    return 2 * r * atan2(sqrt(a), sqrt(1 - a));
  }

  static double bearingDeg(double lat1, double lon1, double lat2, double lon2) {
    if (!_validLatLon(lat1, lon1) || !_validLatLon(lat2, lon2)) return 0.0;
    if (lat1 == lat2 && lon1 == lon2) return 0.0;
    final p1 = lat1 * pi / 180.0;
    final p2 = lat2 * pi / 180.0;
    final dl = (lon2 - lon1) * pi / 180.0;
    final y = sin(dl) * cos(p2);
    final x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl);
    return (atan2(y, x) * 180.0 / pi + 360.0) % 360.0;
  }

  /// lat/lon -> [northing, easting] in the app zone (SurveySettings.zone/north).
  static bool _validLatLon(double lat, double lon) =>
      lat.isFinite &&
      lon.isFinite &&
      lat >= -90 &&
      lat <= 90 &&
      lon >= -180 &&
      lon <= 180;

  static List<double> latLonToUtm(double lat, double lon) =>
      SurveySettings.latLonToUtm(lat, lon);

  /// [northing], [easting] in the app zone -> [lat, lon].
  static List<double> utmToLatLon(double northing, double easting) =>
      SurveySettings.utmToLatLon(northing, easting);

  // Legacy names kept so nothing else breaks; they follow the app zone too.
  static List<double> latLonToUtm45N(double lat, double lon) =>
      SurveySettings.latLonToUtm(lat, lon);

  static List<double> utm45NToLatLon(double northing, double easting) =>
      SurveySettings.utmToLatLon(northing, easting);

  static String formatArea(double sqMeters) =>
      sqMeters.isFinite && sqMeters >= 0
          ? SurveySettings.formatArea(sqMeters)
          : '-';
}
