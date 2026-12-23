import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:survey_app/survey_settings.dart';
import 'package:survey_app/units.dart';

void main() {
  // 100 m x 60 m rectangle defined in UTM 45N grid coordinates (Bihar).
  const n0 = 2875000.0;
  const e0 = 640000.0;
  late List<LatLng> rect;

  setUp(() {
    final corners = [
      [n0, e0],
      [n0, e0 + 100],
      [n0 + 60, e0 + 100],
      [n0 + 60, e0],
    ];
    rect = [
      for (final c in corners)
        () {
          final ll = SurveySettings.utmToLatLon(c[0], c[1]);
          return LatLng(ll[0], ll[1]);
        }(),
    ];
  });

  double side(int i, int j, {bool? ground}) => SurveySettings.utmDistanceMeters(
        rect[i].latitude,
        rect[i].longitude,
        rect[j].latitude,
        rect[j].longitude,
        groundCorrected: ground,
      );

  test('planar UTM grid distance is exact Euclidean grid distance', () {
    expect(side(0, 1, ground: false), closeTo(100.0, 1e-6));
    expect(side(1, 2, ground: false), closeTo(60.0, 1e-6));
  });

  test('side lengths multiply to the UTM polygon area (same ground basis)', () {
    final area = SurveySettings.polygonAreaSqM(rect);
    expect(side(0, 1) * side(1, 2), closeTo(area, 0.01));
  });

  test('Haversine is NOT used for survey sides any more', () {
    final utm = SurveyUnits.utmDistanceMeters(rect[0].latitude,
        rect[0].longitude, rect[1].latitude, rect[1].longitude);
    final hav = SurveyUnits.haversineMeters(rect[0].latitude,
        rect[0].longitude, rect[1].latitude, rect[1].longitude);
    expect((utm - hav).abs(), greaterThan(0.05)); // spherical error ~16 cm
  });

  test('closed polyline length equals perimeter and bad input is safe', () {
    expect(SurveySettings.utmPolylineLengthMeters(rect, closed: true),
        closeTo(2 * side(0, 1) + 2 * side(1, 2), 0.01));
    expect(SurveySettings.utmDistanceMeters(double.nan, 0, 1, 1), 0.0);
  });
}
