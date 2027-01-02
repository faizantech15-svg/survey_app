// Rule-based survey warnings for the map bulb (no AI, nothing leaves the phone).
import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import 'survey_ai.dart';
import 'survey_settings.dart';
import 'units.dart';

/// Live snapshot of the active project. Coordinates never leave the phone.
class CopilotData {
  CopilotData({
    required this.points,
    required this.names,
    required this.rover,
    required this.status,
    required this.fixQuality,
    required this.sats,
    required this.hdop,
    required this.pdop,
    required this.hrms,
    required this.diffAge,
    required this.ntrip,
    required this.calOn,
    required this.dE,
    required this.dN,
    this.projectId = '',
    this.boundaryPoints,
    this.boundaryNames,
    this.boundaryGroupName,
  });

  final List<LatLng> points;
  final List<String> names;
  final bool rover, ntrip, calOn;
  final String projectId;
  final String status;
  final int fixQuality, sats;
  final double hdop, pdop, dE, dN;
  final double? hrms, diffAge;
  final List<LatLng>? boundaryPoints;
  final List<String>? boundaryNames;
  final String? boundaryGroupName;

  List<LatLng> get activeBoundaryPoints =>
      (boundaryPoints != null && boundaryPoints!.isNotEmpty)
          ? boundaryPoints!
          : points;

  List<String> get activeBoundaryNames {
    if (boundaryPoints != null && boundaryPoints!.isNotEmpty) {
      if (boundaryNames != null &&
          boundaryNames!.length == boundaryPoints!.length) {
        return boundaryNames!;
      }
      return [for (var i = 0; i < boundaryPoints!.length; i++) 'B${i + 1}'];
    }
    return names;
  }

  CopilotData withBoundary({
    required List<LatLng> pts,
    required List<String> nms,
    required String groupName,
  }) =>
      CopilotData(
        points: points,
        names: names,
        rover: rover,
        status: status,
        fixQuality: fixQuality,
        sats: sats,
        hdop: hdop,
        pdop: pdop,
        hrms: hrms,
        diffAge: diffAge,
        ntrip: ntrip,
        calOn: calOn,
        dE: dE,
        dN: dN,
        projectId: projectId,
        boundaryPoints: pts,
        boundaryNames: nms,
        boundaryGroupName: groupName,
      );
}

class BoundaryGroup {
  const BoundaryGroup({
    required this.name,
    required this.points,
    required this.names,
  });
  final String name;
  final List<LatLng> points;
  final List<String> names;
}

/// Extracts logical boundary groups by point-name prefix (ignoring standalone
/// topo/COGO clutter when a proper boundary group exists).
List<BoundaryGroup> extractBoundaryGroups(CopilotData d) {
  if (d.boundaryPoints != null && d.boundaryPoints!.isNotEmpty) {
    return [
      BoundaryGroup(
        name: d.boundaryGroupName ?? 'Selected Boundary',
        points: d.activeBoundaryPoints,
        names: d.activeBoundaryNames,
      ),
    ];
  }
  final grouped = <String, List<int>>{};
  final prefixRe = RegExp(r'^([A-Za-z_\-]+?)\d+$');
  for (var i = 0; i < d.points.length; i++) {
    final nm = i < d.names.length ? d.names[i].trim() : 'P${i + 1}';
    final m = prefixRe.firstMatch(nm);
    final key = m != null ? m.group(1)! : 'Other';
    (grouped[key] ??= <int>[]).add(i);
  }
  final out = <BoundaryGroup>[];
  for (final e in grouped.entries) {
    if (e.value.length >= 3) {
      out.add(BoundaryGroup(
        name: '${e.key} (${e.value.length} pts)',
        points: [for (final idx in e.value) d.points[idx]],
        names: [
          for (final idx in e.value)
            idx < d.names.length ? d.names[idx] : 'P${idx + 1}'
        ],
      ));
    }
  }
  if (out.isEmpty && d.points.isNotEmpty) {
    out.add(BoundaryGroup(
      name: 'All (${d.points.length} pts)',
      points: d.points,
      names: d.names,
    ));
  }
  return out;
}

CopilotData scopeToSelectedBoundary(CopilotData d, [String? query]) {
  if (d.boundaryPoints != null && d.boundaryPoints!.isNotEmpty) return d;
  final groups = extractBoundaryGroups(d);
  if (groups.isEmpty) return d;
  if (query != null && query.trim().isNotEmpty) {
    final ql = query.toLowerCase();
    for (final g in groups) {
      final tag = g.name.split(' ').first.toLowerCase();
      if (tag.isNotEmpty &&
          RegExp(r'(^|[^a-z0-9])${RegExp.escape(tag)}([^a-z0-9]|\d|$)')
              .hasMatch(ql)) {
        return d.withBoundary(pts: g.points, nms: g.names, groupName: g.name);
      }
    }
  }
  final primary = groups.firstWhere(
    (g) => g.name.startsWith('P '),
    orElse: () => groups.firstWhere(
      (g) => !g.name.startsWith('T ') && !g.name.startsWith('COGO'),
      orElse: () => groups.first,
    ),
  );
  return d.withBoundary(
      pts: primary.points, nms: primary.names, groupName: primary.name);
}

class Geometry {
  Geometry(CopilotData d) {
    final pts = List<LatLng>.of(d.activeBoundaryPoints);
    final nms = List<String>.of(d.activeBoundaryNames);
    final p = [
      for (final x in pts) SurveyUnits.latLonToUtm(x.latitude, x.longitude)
    ];
    double dist(List<double> a, List<double> b) =>
        math.sqrt(math.pow(a[0] - b[0], 2) + math.pow(a[1] - b[1], 2));
    if (p.length > 3 && dist(p.first, p.last) <= 1.0) {
      closure = dist(p.first, p.last);
      p.removeLast();
      pts.removeLast();
      if (nms.length > p.length) nms.removeLast();
    }
    final n = p.length;
    const dupCell = 0.04;
    final buckets = <int, List<int>>{};
    int packKey(int cx, int cy) =>
        ((cx & 0x7FFFFFFF) << 31) ^ (cy & 0x7FFFFFFF);
    for (var i = 0; i < n; i++) {
      final cx = (p[i][1] / dupCell).floor();
      final cy = (p[i][0] / dupCell).floor();
      (buckets[packKey(cx, cy)] ??= <int>[]).add(i);
    }
    for (var i = 0; i < n; i++) {
      final cx = (p[i][1] / dupCell).floor();
      final cy = (p[i][0] / dupCell).floor();
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          final cell = buckets[packKey(cx + dx, cy + dy)];
          if (cell == null) continue;
          for (final j in cell) {
            if (j <= i) continue;
            if (dist(p[i], p[j]) <= 0.02) {
              duplicates.add('${nms[i]}/${nms[j]}');
            }
          }
        }
      }
    }
    if (n < 3) return;
    for (var i = 0; i < n; i++) {
      final j = (i + 1) % n;
      sides.add(SurveyUnits.utmDistanceMeters(
        pts[i].latitude,
        pts[i].longitude,
        pts[j].latitude,
        pts[j].longitude,
      ));
    }
    areaM2 = SurveySettings.polygonAreaSqM(pts);
    crosses = SurveyAI.hasSelfIntersection(pts);
  }
  double areaM2 = 0;
  double? closure;
  bool crosses = false;
  final List<double> sides = [];
  final List<String> duplicates = [];

  double get sqft => areaM2 * 10.7639104167;
  double get dismil => sqft / 435.6;
  double get kattha => SurveySettings.kathaSqFt > 0
      ? (sqft / SurveySettings.kathaSqFt)
      : (dismil / 4.366);
  double get acre => sqft / 43560;

  String get areaText {
    final whole = kattha.floor();
    return '${kattha.toStringAsFixed(3)} Kattha (${whole ~/ 20} Bigha ${whole % 20} Kattha '
        '${((kattha - whole) * 20).toStringAsFixed(2)} Dhur)\n'
        '${dismil.toStringAsFixed(2)} Dismil, ${acre.toStringAsFixed(4)} Acre, ${sqft.toStringAsFixed(1)} sq.ft';
  }
}

class CopilotAlert {
  const CopilotAlert(this.text, [this.action, this.isSignal = false]);
  final String text;
  final String? action;

  /// Transient signal warnings are kept off the persistent map button.
  final bool isSignal;
}

List<CopilotAlert> alerts(CopilotData d, [Geometry? geometry]) {
  final scoped = scopeToSelectedBoundary(d);
  final g = geometry ?? Geometry(scoped);
  int at(String name) => math.max(0, scoped.names.indexOf(name));
  return [
    if (g.crosses)
      const CopilotAlert(
          'Boundary crosses itself - check point order', 'zoom:0'),
    if (g.closure != null && g.closure! > 0.05)
      CopilotAlert(
          'Closure error ${g.closure!.toStringAsFixed(2)} m - inspect corner',
          'zoom:${d.points.length - 1}'),
    if (g.duplicates.isNotEmpty)
      CopilotAlert('Duplicate points ${g.duplicates.first}',
          'zoom:${at(g.duplicates.first.split('/').first)}'),
    if (d.rover && d.fixQuality != 4)
      CopilotAlert(
          'RTK not Fixed (${d.status})', d.ntrip ? null : 'ntrip', true),
    if (d.rover && d.pdop > 3 && d.pdop < 99)
      CopilotAlert('High PDOP ${d.pdop.toStringAsFixed(1)} - move to open sky',
          null, true),
  ];
}

