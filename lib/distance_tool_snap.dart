import 'package:latlong2/latlong.dart';

import 'units.dart';

LatLng? perpendicularFootSnap(
  LatLng point,
  Iterable<(LatLng, LatLng)> segments, {
  required double toleranceMeters,
}) {
  if (!toleranceMeters.isFinite || toleranceMeters <= 0) return null;
  final pointUtm = SurveyUnits.latLonToUtm(point.latitude, point.longitude);
  LatLng? nearest;
  var nearestDistance = toleranceMeters;

  for (final (start, end) in segments) {
    final startUtm = SurveyUnits.latLonToUtm(start.latitude, start.longitude);
    final endUtm = SurveyUnits.latLonToUtm(end.latitude, end.longitude);
    final northDelta = endUtm[0] - startUtm[0];
    final eastDelta = endUtm[1] - startUtm[1];
    final lengthSquared = northDelta * northDelta + eastDelta * eastDelta;
    if (!lengthSquared.isFinite || lengthSquared <= 1e-9) continue;

    final northOffset = pointUtm[0] - startUtm[0];
    final eastOffset = pointUtm[1] - startUtm[1];
    final t =
        (northOffset * northDelta + eastOffset * eastDelta) / lengthSquared;
    if (t <= 0 || t >= 1) continue;

    final footNorth = startUtm[0] + t * northDelta;
    final footEast = startUtm[1] + t * eastDelta;
    final ll = SurveyUnits.utmToLatLon(footNorth, footEast);
    final foot = LatLng(ll[0], ll[1]);
    final distance = SurveyUnits.utmDistanceMeters(
      point.latitude,
      point.longitude,
      foot.latitude,
      foot.longitude,
    );
    if (distance.isFinite && distance < nearestDistance) {
      nearestDistance = distance;
      nearest = foot;
    }
  }
  return nearest;
}
