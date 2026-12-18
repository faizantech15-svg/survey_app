import 'dart:math' as math;

class BhuCalculations {
  static const double squareFeetPerSquareMeter = 10.7639104167;
  static const double squareFeetPerDecimal = 435.6;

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

  static double decimalFromSquareMeters(double squareMeters) =>
      squareMeters * squareFeetPerSquareMeter / squareFeetPerDecimal;

  static double kathaFromSquareMeters(
    double squareMeters, {
    double decimalPerKatha = 4.366,
  }) {
    if (!_positiveFinite(decimalPerKatha)) {
      throw ArgumentError('Decimal per Katha must be positive.');
    }
    return decimalFromSquareMeters(squareMeters) / decimalPerKatha;
  }

  static double squareMetersFromDecimal(double decimal) =>
      decimal * squareFeetPerDecimal / squareFeetPerSquareMeter;

  static double squareMetersFromKatha(
    double katha, {
    double decimalPerKatha = 4.366,
  }) {
    if (!_positiveFinite(decimalPerKatha)) {
      throw ArgumentError('Decimal per Katha must be positive.');
    }
    return squareMetersFromDecimal(katha * decimalPerKatha);
  }

  static bool _positiveFinite(double value) => value.isFinite && value > 0;
}
