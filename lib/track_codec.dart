import 'dart:convert';

import 'package:latlong2/latlong.dart';

/// Saved track rows are `[lat, lon, alt]`, alt null when unknown. Rows from
/// older builds are `[lat, lon]`.
List<List<double?>> trackRows(List<LatLng> points, List<double?> alts) => [
      for (var i = 0; i < points.length; i++)
        [
          points[i].latitude,
          points[i].longitude,
          i < alts.length && (alts[i]?.isFinite ?? false) ? alts[i] : null,
        ],
    ];

/// [points] and [alts] always have the same length. [bad] is true when a row
/// had to be skipped or the text is not a list.
({List<LatLng> points, List<double?> alts, bool bad}) decodeTrack(String json) {
  final points = <LatLng>[];
  final alts = <double?>[];
  var bad = false;
  try {
    final rows = jsonDecode(json);
    if (rows is! List) throw const FormatException('Not a list');
    for (final row in rows) {
      try {
        final values = row as List;
        final lat = (values[0] as num).toDouble();
        final lon = (values[1] as num).toDouble();
        if (!(lat.abs() <= 90 && lon.abs() <= 180)) {
          bad = true;
          continue;
        }
        final alt = values.length > 2 && values[2] is num
            ? (values[2] as num).toDouble()
            : null;
        points.add(LatLng(lat, lon));
        alts.add(alt != null && alt.isFinite ? alt : null);
      } on Object {
        bad = true;
      }
    }
  } on Object {
    bad = true;
  }
  return (points: points, alts: alts, bad: bad);
}
