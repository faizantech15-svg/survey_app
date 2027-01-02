import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:survey_app/distance_tool_snap.dart';
import 'package:survey_app/units.dart';

LatLng _offsetMeters(double north, double east) {
  final origin = SurveyUnits.latLonToUtm(26.0, 86.0);
  final ll = SurveyUnits.utmToLatLon(origin[0] + north, origin[1] + east);
  return LatLng(ll[0], ll[1]);
}

void main() {
  test('snaps to the perpendicular foot on an interior parcel segment', () {
    final segment = (_offsetMeters(0, 0), _offsetMeters(0, 20));
    final tapped = _offsetMeters(3, 10);

    final snapped = perpendicularFootSnap(
      tapped,
      [segment],
      toleranceMeters: 5,
    );

    expect(snapped, isNotNull);
    final expected = _offsetMeters(0, 10);
    expect(
      SurveyUnits.utmDistanceMeters(
        snapped!.latitude,
        snapped.longitude,
        expected.latitude,
        expected.longitude,
      ),
      lessThan(0.02),
    );
    expect(
      SurveyUnits.utmDistanceMeters(
        tapped.latitude,
        tapped.longitude,
        snapped.latitude,
        snapped.longitude,
      ),
      closeTo(3, 0.05),
    );
  });

  test('does not extend perpendicular snapping past segment endpoints', () {
    final segment = (_offsetMeters(0, 0), _offsetMeters(0, 20));

    final snapped = perpendicularFootSnap(
      _offsetMeters(2, -1),
      [segment],
      toleranceMeters: 5,
    );

    expect(snapped, isNull);
  });
}
