import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import 'survey_settings.dart';

class BhuCalculations {
  // Single source of truth: SurveySettings.
  static const double squareFeetPerSquareMeter = SurveySettings.sqFtPerSqM;
  static const double squareFeetPerDecimal = SurveySettings.sqFtPerDecimal;

  static double heronAreaSquareMeters(double a, double b, double c) {
    if (!_positiveFinite(a) || !_positiveFinite(b) || !_positiveFinite(c)) {
      throw ArgumentError('Triangle sides must be positive finite values.');
    }
    if (a + b <= c || a + c <= b || b + c <= a) {
      throw ArgumentError('These sides cannot form a triangle.');
    }
    final s = (a + b + c) / 2;
    return math.sqrt(s * (s - a) * (s - b) * (s - c));
  }

  static double parallelPlotAreaSquareMeters(double base, double height) {
    if (!_positiveFinite(base) || !_positiveFinite(height)) {
      throw ArgumentError('Base and perpendicular height must be positive.');
    }
    return base * height;
  }

  static double rightTriangleAreaSquareMeters(double a, double b) {
    if (!_positiveFinite(a) || !_positiveFinite(b)) {
      throw ArgumentError('Both perpendicular sides must be positive.');
    }
    return a * b / 2;
  }

  static double squareAreaSquareMeters(double side) {
    if (!_positiveFinite(side)) {
      throw ArgumentError('Side length must be positive.');
    }
    return side * side;
  }

  static double rectangleAreaSquareMeters(double length, double width) {
    if (!_positiveFinite(length) || !_positiveFinite(width)) {
      throw ArgumentError('Length and width must be positive.');
    }
    return length * width;
  }

  /// Map polygons (lat/lon) always use the ONE app-wide area engine.
  static double polygonAreaSquareMeters(List<LatLng> points) =>
      SurveySettings.polygonAreaSqM(points);

  static double decimalFromSquareMeters(double squareMeters) =>
      SurveySettings.decimal(squareMeters);

  /// [decimalPerKatha] null -> live SurveySettings.decimalPerKatha.
  static double kathaFromSquareMeters(
    double squareMeters, {
    double? decimalPerKatha,
  }) {
    final dpk = decimalPerKatha ?? SurveySettings.decimalPerKatha;
    if (!_positiveFinite(dpk)) {
      throw ArgumentError('Decimal per Katha must be positive.');
    }
    return decimalFromSquareMeters(squareMeters) / dpk;
  }

  static double squareMetersFromDecimal(double decimal) =>
      decimal * SurveySettings.sqFtPerDecimal / SurveySettings.sqFtPerSqM;

  static double squareMetersFromKatha(
    double katha, {
    double? decimalPerKatha,
  }) {
    final dpk = decimalPerKatha ?? SurveySettings.decimalPerKatha;
    if (!_positiveFinite(dpk)) {
      throw ArgumentError('Decimal per Katha must be positive.');
    }
    return squareMetersFromDecimal(katha * dpk);
  }

  static bool _positiveFinite(double value) => value.isFinite && value > 0;
}
