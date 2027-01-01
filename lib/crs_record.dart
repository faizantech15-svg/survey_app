/// CRS fields of a saved layer record. Records written before these fields
/// existed are read as UTM 45N.
({int zone, bool north, bool smallWgs84}) savedLayerCrs(
    Map<String, dynamic> record) {
  final raw = record['zone'];
  final zone = raw is num ? raw.toInt() : 45;
  final pairs = record['pairs'];
  // Older builds read any small in-range drawing as WGS84. A layer that was
  // saved that way (no zone, never georeferenced) must still open that way.
  final legacy =
      !record.containsKey('zone') && (pairs is! List || pairs.isEmpty);
  return (
    zone: zone >= 1 && zone <= 60 ? zone : 45,
    north: record['hemisphere'] != 'S',
    smallWgs84: record['crs'] == 'WGS84' || legacy,
  );
}
