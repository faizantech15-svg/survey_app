import 'dart:math';

class SurveyUnits {
  static String formatAcc(double? meters) {
    if (meters == null) return '-';
    final feet = meters * 3.280839895;
    final inches = feet * 12.0;
    return '${meters.toStringAsFixed(3)} m | ${feet.toStringAsFixed(2)} ft | ${inches.toStringAsFixed(1)} in';
  }

  static double haversineMeters(
      double lat1, double lon1, double lat2, double lon2) {
    const r = 6371000.0;
    final dLat = (lat2 - lat1) * pi / 180.0;
    final dLon = (lon2 - lon1) * pi / 180.0;
    final a = sin(dLat / 2) * sin(dLat / 2) +
        cos(lat1 * pi / 180.0) *
            cos(lat2 * pi / 180.0) *
            sin(dLon / 2) *
            sin(dLon / 2);
    return 2 * r * atan2(sqrt(a), sqrt(1 - a));
  }

  static String formatArea(double sqMeters, {double laggiHath = 5.5}) {
    final sqFeet = sqMeters * 10.7639104167;
    final decimal = sqFeet / 435.6;
    final kattha = decimal / 4.366;
    final dhur = kattha * 20.0;
    final dhurki = dhur * 20.0;
    final acre = decimal / 100.0;
    return '${sqFeet.toStringAsFixed(1)} sq.ft | ${decimal.toStringAsFixed(3)} डिसमिल | '
        '${kattha.toStringAsFixed(3)} कट्ठा | ${dhur.toStringAsFixed(2)} धुर | '
        '${dhurki.toStringAsFixed(1)} धुरकी | ${acre.toStringAsFixed(4)} एकड़';
  }
}
