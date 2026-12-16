import 'dart:math';

class SurveyUnits {
  static String formatDistance(double meters) {
    final totalFeet = meters * 3.280839895;
    final feet = totalFeet.floor();
    final inches = (totalFeet - feet) * 12.0;
    final kadi = totalFeet / 0.66;
    return "${feet}' ${inches.toStringAsFixed(1)}\"  |  ${kadi.toStringAsFixed(2)} कड़ी  |  ${meters.toStringAsFixed(3)} m";
  }

  static String formatShort(double meters) {
    final totalFeet = meters * 3.280839895;
    final feet = totalFeet.floor();
    final inches = (totalFeet - feet) * 12.0;
    final kadi = totalFeet / 0.66;
    return "${feet}'${inches.toStringAsFixed(0)}\" | ${kadi.toStringAsFixed(1)} कड़ी";
  }

  static String formatAcc(double? meters) {
    if (meters == null) return '-';
    final inches = meters * 39.3701;
    return "${meters.toStringAsFixed(3)} m (${inches.toStringAsFixed(1)}\")";
  }

  static String formatArea(double sqMeters, double laggiHath) {
    final sqFeet = sqMeters * 10.7639104;
    final decimal = sqFeet / 435.6;
    final acre = decimal / 100.0;
    final laggiFeet = laggiHath * 1.5;
    final sqFeetPerDhur = laggiFeet * laggiFeet;
    final totalDhur = sqFeet / sqFeetPerDhur;
    final kattha = (totalDhur / 20.0).floor();
    final dhur = totalDhur - (kattha * 20.0);

    return "रकबा: ${decimal.toStringAsFixed(3)} डिसमिल  |  "
        "$kattha कट्ठा ${dhur.toStringAsFixed(2)} धुर (${laggiHath} हाथ लग्गी)\n"
        "एकड़: ${acre.toStringAsFixed(4)}  |  ${sqFeet.toStringAsFixed(1)} sq.ft";
  }

  static double haversineMeters(double lat1, double lon1, double lat2, double lon2) {
    const r = 6371000.0;
    final dLat = (lat2 - lat1) * pi / 180.0;
    final dLon = (lon2 - lon1) * pi / 180.0;
    final a = sin(dLat / 2) * sin(dLat / 2) +
        cos(lat1 * pi / 180.0) * cos(lat2 * pi / 180.0) * sin(dLon / 2) * sin(dLon / 2);
    return r * 2 * atan2(sqrt(a), sqrt(1 - a));
  }
}
