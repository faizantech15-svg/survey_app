import 'dart:ui';
import 'survey_settings.dart';

/// WGS84 lat/lon (deg) -> UTM Easting/Northing (m) in [zone].
/// Thin wrapper: the maths lives ONLY in SurveySettings.latLonToUtm.
Offset toUtm(double lat, double lon, int zone, {bool north = true}) {
  final r = SurveySettings.latLonToUtm(lat, lon, zone: zone, north: north);
  return Offset(r[1], r[0]);
}
