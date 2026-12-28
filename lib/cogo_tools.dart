import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;

import 'units.dart';

/// UTM metres.
class En {
  const En(this.e, this.n);
  final double e, n;
  static En of(LatLng p) {
    final u = SurveyUnits.latLonToUtm(p.latitude, p.longitude); // [N, E]
    return En(u[1], u[0]);
  }

  LatLng get ll {
    final g = SurveyUnits.utmToLatLon(n, e);
    return LatLng(g[0], g[1]);
  }

  En operator +(En o) => En(e + o.e, n + o.n);
  En operator -(En o) => En(e - o.e, n - o.n);
  En operator *(double k) => En(e * k, n * k);
  double get len => math.sqrt(e * e + n * n);
  double cross(En o) => e * o.n - n * o.e;
  double dot(En o) => e * o.e + n * o.n;
  double get azimuth => (math.atan2(e, n) * 180 / math.pi + 360) % 360;
  String get text => 'E ${e.toStringAsFixed(3)}  N ${n.toStringAsFixed(3)}';
}

class CogoHost {
  const CogoHost({
    required this.names,
    required this.points,
    required this.rtk,
    required this.pickOnMap,
    required this.show,
    required this.save,
    required this.stakeout,
    required this.parcelLines,
    required this.findKhesra,
  });
  final List<String> names;
  final List<LatLng> points;
  final LatLng? Function() rtk;
  final void Function(void Function(LatLng)) pickOnMap;
  final void Function(List<LatLng>) show;
  final void Function(List<MapEntry<String, LatLng>>) save;
  final void Function(String, LatLng) stakeout;
  final List<List<LatLng>> Function(LatLng) parcelLines;
  final Future<({LatLng at, String label})?> Function(String) findKhesra;
}

/// Ring of map lines enclosing [at], or null. Lines need not be closed shapes;
/// ends within 0.25 m are joined. Rings under 35 m² (digit outlines) are skipped.
List<LatLng>? traceParcel(LatLng at, List<List<LatLng>> lines) {
  const tol = 0.25, cell = 5.0, mLat = 111320.0;
  final mLon = mLat * math.cos(at.latitude * math.pi / 180);
  final nodes = <math.Point<double>>[];
  final src = <LatLng>[];
  final grid = <math.Point<int>, List<int>>{};
  int node(LatLng ll) {
    final q = math.Point<double>((ll.longitude - at.longitude) * mLon,
        (ll.latitude - at.latitude) * mLat);
    final gx = (q.x / cell).floor(), gy = (q.y / cell).floor();
    for (var i = -1; i <= 1; i++) {
      for (var j = -1; j <= 1; j++) {
        for (final k in grid[math.Point(gx + i, gy + j)] ?? const <int>[]) {
          if (nodes[k].distanceTo(q) <= tol) return k;
        }
      }
    }
    nodes.add(q);
    src.add(ll);
    (grid[math.Point(gx, gy)] ??= []).add(nodes.length - 1);
    return nodes.length - 1;
  }

  final segs = <(int, int)>[];
  for (final line in lines) {
    for (var v = 0; v + 1 < line.length; v++) {
      final i = node(line[v]), j = node(line[v + 1]);
      if (i != j) segs.add((i, j));
    }
  }

  // Split segments where another line ends on them (T-junctions).
  final adj = <int, Set<int>>{};
  final edges = <(int, int)>[];
  for (final (i, j) in segs) {
    final a = nodes[i], d = nodes[j] - a;
    final b = nodes[j];
    final len2 = d.x * d.x + d.y * d.y;
    final cuts = <int, double>{};
    final x1 = ((math.max(a.x, b.x) + tol) / cell).floor();
    final y1 = ((math.max(a.y, b.y) + tol) / cell).floor();
    for (var gx = ((math.min(a.x, b.x) - tol) / cell).floor(); gx <= x1; gx++) {
      for (var gy = ((math.min(a.y, b.y) - tol) / cell).floor();
          gy <= y1;
          gy++) {
        for (final k in grid[math.Point(gx, gy)] ?? const <int>[]) {
          final r = nodes[k] - a;
          final t = (r.x * d.x + r.y * d.y) / len2;
          if (k != i &&
              k != j &&
              t > 0 &&
              t < 1 &&
              (d * t).distanceTo(r) <= tol) {
            cuts[k] = t;
          }
        }
      }
    }
    final chain = [
      i,
      ...(cuts.keys.toList()..sort((x, y) => cuts[x]!.compareTo(cuts[y]!))),
      j,
    ];
    for (var c = 0; c + 1 < chain.length; c++) {
      final u = chain[c], v = chain[c + 1];
      if ((adj[u] ??= {}).add(v)) {
        (adj[v] ??= {}).add(u);
        edges.add((u, v));
      }
    }
  }

  // Edges crossed by a ray going east, nearest first, directed northwards.
  final hits = <(double, int, int)>[];
  for (final (u, v) in edges) {
    final a = nodes[u], b = nodes[v];
    if ((a.y < 0) == (b.y < 0)) continue;
    final x = a.x - a.y * (b.x - a.x) / (b.y - a.y);
    if (x > 0) hits.add(a.y < b.y ? (x, u, v) : (x, v, u));
  }
  hits.sort((p, q) => p.$1.compareTo(q.$1));

  double angle(int f, int t) =>
      math.atan2(nodes[t].y - nodes[f].y, nodes[t].x - nodes[f].x);
  for (final (_, s, t) in hits.take(300)) {
    final ring = <int>[];
    var a = s, b = t;
    var closed = false;
    while (!closed && ring.length < 4000) {
      ring.add(a);
      final back = angle(b, a);
      double turn(int c) =>
          c == a ? 2 * math.pi : (back - angle(b, c)) % (2 * math.pi);
      final next = adj[b]!.reduce((x, y) => turn(x) <= turn(y) ? x : y);
      a = b;
      b = next;
      closed = a == s && b == t;
    }
    if (!closed) continue;

    // Drop dead-end spurs.
    var clean = <int>[];
    for (final k in ring) {
      if (clean.length > 1 && clean[clean.length - 2] == k) {
        clean.removeLast();
      } else {
        clean.add(k);
      }
    }
    while (clean.length > 3 &&
        (clean[1] == clean.last || clean.first == clean[clean.length - 2])) {
      clean = clean[1] == clean.last
          ? clean.sublist(1, clean.length - 1)
          : clean.sublist(0, clean.length - 2);
    }
    final n = clean.length;
    if (n < 3) continue;
    var area = 0.0;
    var inside = false;
    for (var i = 0; i < n; i++) {
      final p = nodes[clean[i]], q = nodes[clean[(i + 1) % n]];
      area += (p.x * q.y - q.x * p.y) / 2;
      if ((p.y > 0) != (q.y > 0) && 0 < p.x - p.y * (q.x - p.x) / (q.y - p.y)) {
        inside = !inside;
      }
    }
    if (area < 35 || !inside) continue;

    // Keep real corners only (drop points within 0.15 m of a straight run).
    final corners = <LatLng>[];
    for (var i = 0; i < n; i++) {
      final p = nodes[clean[(i + n - 1) % n]], q = nodes[clean[i]];
      final r = nodes[clean[(i + 1) % n]];
      final base = p.distanceTo(r);
      final off = base == 0
          ? 1.0
          : ((r.x - p.x) * (q.y - p.y) - (r.y - p.y) * (q.x - p.x)).abs() /
              base;
      if (off > 0.15) corners.add(src[clean[i]]);
    }
    return corners.length >= 3 ? corners : null;
  }
  return null;
}

/// Inputs survive closing the page (needed for map picking).
class CogoSession {
  static String project = '';
  static int tool = 3; // 3 plot, 0 divide, 1 intersect, 2 offset
  static final List<LatLng> polyCorners = [];
  static int polyDirection = 0;
  static String polyParts = '2';
  static final Map<String, LatLng> pts = {};
  static String n = '2', station = '0', offset = '0';
  static final preview =
      ValueNotifier<({List<LatLng> marks, List<List<LatLng>> lines})?>(null);

  static void useProject(String name) {
    if (name == project) return;
    project = name;
    pts.clear();
    polyCorners.clear();
    preview.value = null;
  }

  static void updatePolyCornerPreview() {
    if (polyCorners.isEmpty) {
      preview.value = null;
      return;
    }
    final closed = polyCorners.length >= 3
        ? [...polyCorners, polyCorners.first]
        : List<LatLng>.from(polyCorners);
    preview.value = (
      marks: List<LatLng>.from(polyCorners),
      lines: closed.length >= 2 ? [closed] : const []
    );
  }
}

/// Add as a child of FlutterMap.
class CogoPreviewLayer extends StatelessWidget {
  const CogoPreviewLayer({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: CogoSession.preview,
        builder: (context, v, _) {
          if (v == null) return const SizedBox.shrink();
          return Stack(fit: StackFit.expand, children: [
            PolylineLayer(polylines: [
              for (final l in v.lines)
                Polyline(points: l, strokeWidth: 2, color: Colors.purpleAccent),
            ]),
            MarkerLayer(markers: [
              for (var i = 0; i < v.marks.length; i++)
                Marker(
                  point: v.marks[i],
                  width: 26,
                  height: 26,
                  child: CircleAvatar(
                    backgroundColor: Colors.purple,
                    child: Text('${i + 1}',
                        style:
                            const TextStyle(color: Colors.white, fontSize: 11)),
                  ),
                ),
            ]),
          ]);
        },
      );
}

class CogoPage extends StatefulWidget {
  const CogoPage({super.key, required this.host});
  final CogoHost host;

  static void open(BuildContext context, CogoHost host) {
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => CogoPage(host: host)));
  }

  @override
  State<CogoPage> createState() => _CogoPageState();
}

class _CogoResult {
  _CogoResult(this.info, this.points, this.lines);
  final String info;
  final List<En> points;
  final List<List<En>> lines;
}

class _CogoPageState extends State<CogoPage> {
  final _n = TextEditingController(text: CogoSession.n);
  final _polyN = TextEditingController(text: CogoSession.polyParts);
  final _st = TextEditingController(text: CogoSession.station);
  final _off = TextEditingController(text: CogoSession.offset);

  @override
  void dispose() {
    _n.dispose();
    _polyN.dispose();
    _st.dispose();
    _off.dispose();
    super.dispose();
  }

  void _msg(String s) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));

  En? _p(String k) {
    final p = CogoSession.pts[k];
    return p == null ? null : En.of(p);
  }

  Future<void> _choose(String key) async {
    final h = widget.host;
    final v = await showModalBottomSheet<int>(
      context: context,
      builder: (c) => SafeArea(
        child: ListView(children: [
          ListTile(
              leading: const Icon(Icons.gps_fixed),
              title: const Text('Live RTK position'),
              onTap: () => Navigator.pop(c, -1)),
          ListTile(
              leading: const Icon(Icons.touch_app),
              title: const Text('Tap on map'),
              onTap: () => Navigator.pop(c, -2)),
          for (var i = 0; i < math.min(h.names.length, h.points.length); i++)
            ListTile(
                leading: const Icon(Icons.place),
                title: Text(h.names[i]),
                onTap: () => Navigator.pop(c, i)),
        ]),
      ),
    );
    if (v == null || !mounted) return;
    if (v == -2) {
      final nav = Navigator.of(context);
      nav.pop();
      h.pickOnMap((p) {
        CogoSession.pts[key] = p;
        if (nav.mounted) {
          nav.push(MaterialPageRoute<void>(builder: (_) => CogoPage(host: h)));
        }
      });
      return;
    }
    final p = v == -1 ? h.rtk() : h.points[v];
    if (p == null) {
      _msg('RTK position unavailable (check fix / guard)');
      return;
    }
    setState(() => CogoSession.pts[key] = p);
  }

  void _startTapPolygonCorners() {
    final h = widget.host;
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    CogoSession.updatePolyCornerPreview();
    nav.pop();
    void pickNext() {
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(SnackBar(
        duration: const Duration(minutes: 10),
        content: Text(
            "Corners: ${CogoSession.polyCorners.length} selected - Tap next corner on map"),
        action: SnackBarAction(
            label: "Done",
            onPressed: () {
              messenger.hideCurrentSnackBar();
              if (nav.mounted)
                nav.push(
                    MaterialPageRoute<void>(builder: (_) => CogoPage(host: h)));
            }),
      ));
      h.pickOnMap((pt) {
        CogoSession.polyCorners.add(pt);
        CogoSession.updatePolyCornerPreview();
        pickNext();
      });
    }

    pickNext();
  }

  void _usePlotAt(LatLng at, String label, ScaffoldMessengerState? messenger,
      {VoidCallback? open}) {
    final ring = traceParcel(at, widget.host.parcelLines(at));
    if (ring == null) {
      messenger?.showSnackBar(SnackBar(
          content: Text('$label: closed boundary not found. Tap corners.')));
      return;
    }
    CogoSession.polyCorners
      ..clear()
      ..addAll(ring);
    CogoSession.updatePolyCornerPreview();
    messenger?.showSnackBar(SnackBar(
        content:
            Text('$label: ${ring.length} corners. Check the outline on map.'),
        action: open == null
            ? null
            : SnackBarAction(label: 'Split', onPressed: open)));
    if (mounted) setState(() {});
  }

  void _tapInsidePlot() {
    final h = widget.host;
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    nav.pop();
    h.pickOnMap((p) {
      // Stay on the map so the outline can be checked before splitting.
      _usePlotAt(p, 'Plot', messenger, open: () {
        if (nav.mounted) {
          nav.push(MaterialPageRoute<void>(builder: (_) => CogoPage(host: h)));
        }
      });
    });
  }

  Future<void> _plotByKhesra() async {
    final query = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Khesra number'),
        content:
            TextField(autofocus: true, onSubmitted: (v) => Navigator.pop(c, v)),
      ),
    );
    if (query == null || query.trim().isEmpty || !mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
        ?.showSnackBar(const SnackBar(content: Text('Searching Khesra...')));
    final hit = await widget.host.findKhesra(query.trim());
    if (!mounted) return;
    messenger?.hideCurrentSnackBar();
    if (hit == null) {
      _msg('Khesra $query not found');
      return;
    }
    _usePlotAt(hit.at, hit.label, messenger);
  }

  Future<void> _addCornerSavedOrRtk() async {
    final h = widget.host;
    final v = await showModalBottomSheet<int>(
        context: context,
        builder: (c) => SafeArea(
                child: ListView(children: [
              ListTile(
                  leading: const Icon(Icons.gps_fixed),
                  title: const Text("Live RTK position"),
                  onTap: () => Navigator.pop(c, -1)),
              for (var i = 0;
                  i < math.min(h.names.length, h.points.length);
                  i++)
                ListTile(
                    leading: const Icon(Icons.place),
                    title: Text(h.names[i]),
                    onTap: () => Navigator.pop(c, i)),
            ])));
    if (v == null || !mounted) return;
    final pt = v == -1 ? h.rtk() : h.points[v];
    if (pt == null) {
      _msg("RTK position unavailable");
      return;
    }
    setState(() {
      CogoSession.polyCorners.add(pt);
      CogoSession.updatePolyCornerPreview();
    });
  }

  static double _polyArea(List<En> poly) {
    if (poly.length < 3) return 0;
    double sum = 0;
    for (var i = 0; i < poly.length; i++) {
      final a = poly[i], b = poly[(i + 1) % poly.length];
      sum += a.e * b.n - b.e * a.n;
    }
    return sum.abs() * 0.5;
  }

  static List<En> _clipHalf(List<En> poly, int axis, double cut) {
    final out = <En>[];
    double val(En q) => axis == 0 ? q.e : q.n;
    for (var i = 0; i < poly.length; i++) {
      final cur = poly[i], prev = poly[(i + poly.length - 1) % poly.length];
      final vc = val(cur), vp = val(prev);
      if (vc <= cut) {
        if (vp > cut) out.add(prev + (cur - prev) * ((cut - vp) / (vc - vp)));
        out.add(cur);
      } else if (vp <= cut) {
        out.add(prev + (cur - prev) * ((cut - vp) / (vc - vp)));
      }
    }
    return out;
  }

  static List<(En, En)> _cutSegs(List<En> poly, int axis, double cut) {
    final hits = <En>[];
    double val(En q) => axis == 0 ? q.e : q.n;
    for (var i = 0; i < poly.length; i++) {
      final a = poly[i], b = poly[(i + 1) % poly.length];
      final va = val(a), vb = val(b);
      if ((va < cut && vb >= cut) || (vb < cut && va >= cut)) {
        hits.add(a + (b - a) * ((cut - va) / (vb - va)));
      }
    }
    hits.sort((p, q) => axis == 0 ? p.n.compareTo(q.n) : p.e.compareTo(q.e));
    final segs = <(En, En)>[];
    for (var i = 0; i + 1 < hits.length; i += 2) {
      if ((hits[i + 1] - hits[i]).len > 0.005) segs.add((hits[i], hits[i + 1]));
    }
    return segs;
  }

  Object _computePlot() {
    final raw = CogoSession.polyCorners;
    if (raw.length < 3)
      return "Tap Corners on Map (min 3 corners for Star/Polygon plot)";
    final parts = int.tryParse(_polyN.text.trim());
    if (parts == null || parts < 2 || parts > 50)
      return "Parts must be 2 to 50";
    final poly = [for (final q in raw) En.of(q)];
    final utmArea = _polyArea(poly);
    if (utmArea < 0.05) return "Polygon area too small";
    var utmPerim = 0.0, gPerim = 0.0;
    for (var i = 0; i < poly.length; i++) {
      final j = (i + 1) % poly.length;
      utmPerim += (poly[j] - poly[i]).len;
      gPerim += SurveyUnits.utmDistanceMeters(
          raw[i].latitude, raw[i].longitude, raw[j].latitude, raw[j].longitude);
    }
    final k = utmPerim > 0.001 ? (gPerim / utmPerim) : 1.0;
    final areaM2 = utmArea * k * k;
    final eachM2 = areaM2 / parts;
    final dir = CogoSession.polyDirection;
    var lo = double.infinity, hi = -double.infinity;
    for (final v in poly) {
      final c = dir == 0 ? v.e : v.n;
      if (c < lo) lo = c;
      if (c > hi) hi = c;
    }
    final pegs = <En>[];
    final lines = <List<En>>[
      [...poly, poly.first]
    ];
    for (var idx = 1; idx < parts; idx++) {
      final target = utmArea * (idx / parts);
      var a = lo, b = hi;
      for (var it = 0; it < 55; it++) {
        final mid = (a + b) * 0.5;
        if (_polyArea(_clipHalf(poly, dir, mid)) < target) {
          a = mid;
        } else {
          b = mid;
        }
      }
      for (final seg in _cutSegs(poly, dir, (a + b) * 0.5)) {
        pegs.add(seg.$1);
        pegs.add(seg.$2);
        lines.add([seg.$1, seg.$2]);
      }
    }
    final dLabel = dir == 0 ? "North-South Line (N-S)" : "East-West Line (E-W)";
    final tDis = areaM2 / 40.468564224, eDis = eachM2 / 40.468564224;
    return _CogoResult(
      "Corners: ${raw.length} | Parts: $parts | $dLabel\n"
      "Total: ${areaM2.toStringAsFixed(2)} m² (${tDis.toStringAsFixed(3)} Dismil / ${(tDis / 4.366).toStringAsFixed(3)} Kattha)\n"
      "Each: ${eachM2.toStringAsFixed(2)} m² (${eDis.toStringAsFixed(3)} Dismil / ${(eDis / 4.366).toStringAsFixed(3)} Kattha)\n"
      "New Pegs: ${pegs.length}",
      pegs,
      lines,
    );
  }

  /// Returns a result, or a String explaining what is missing.
  Object _compute() {
    if (CogoSession.tool == 3) return _computePlot();
    final a = _p('A'), b = _p('B');
    if (a == null || b == null) return 'Select points A and B';
    final ab = b - a;
    if (ab.len < 0.001) return 'A and B are the same position';
    final u = ab * (1 / ab.len);
    // k converts UTM grid metres to ground metres, as for plot sides.
    final pA = CogoSession.pts['A']!, pB = CogoSession.pts['B']!;
    final k = SurveyUnits.utmDistanceMeters(
            pA.latitude, pA.longitude, pB.latitude, pB.longitude) /
        ab.len;
    final base = 'A→B: ${(ab.len * k).toStringAsFixed(3)} m\n'
        'Azimuth ${ab.azimuth.toStringAsFixed(4)}°  '
        'Back ${((ab.azimuth + 180) % 360).toStringAsFixed(4)}°';

    if (CogoSession.tool == 0) {
      final n = int.tryParse(_n.text.trim());
      if (n == null || n < 2 || n > 100) return 'N must be 2 to 100';
      return _CogoResult(
          '$base\nEach part: ${(ab.len * k / n).toStringAsFixed(3)} m', [
        for (var i = 1; i < n; i++) a + ab * (i / n)
      ], [
        [a, b]
      ]);
    }

    if (CogoSession.tool == 1) {
      final c = _p('C'), d = _p('D');
      if (c == null || d == null) return 'Select points C and D';
      final cd = d - c;
      if (cd.len < 0.001) return 'C and D are the same position';
      final cross = ab.cross(cd);
      final sine = (cross / (ab.len * cd.len)).abs();
      if (sine < math.sin(0.5 * math.pi / 180)) {
        return 'Lines are parallel or nearly parallel (< 0.5°), '
            'no reliable intersection';
      }
      final t = (c - a).cross(cd) / cross;
      final s = (c - a).cross(ab) / cross;
      final x = a + ab * t;
      final weak = sine < math.sin(5 * math.pi / 180)
          ? '\n⚠ Angle below 5°: small errors move the point a lot'
          : '';
      String where(double k) =>
          k >= 0 && k <= 1 ? 'on segment' : 'on extended line';
      return _CogoResult('${x.text}\nAB: ${where(t)}, CD: ${where(s)}$weak', [
        x
      ], [
        [a, b],
        [c, d],
        [t < 0 ? a : b, x],
        [s < 0 ? c : d, x]
      ]);
    }

    // Offset: + is LEFT of A→B.
    final left = En(-u.n, u.e);
    final p = _p('P');
    if (p != null) {
      final ap = p - a;
      final st = ap.dot(u), off = u.cross(ap);
      final foot = a + u * st;
      return _CogoResult(
          '$base\nStation (A se): ${(st * k).toStringAsFixed(3)} m\n'
          'Offset: ${(off.abs() * k).toStringAsFixed(3)} m '
          '${off >= 0 ? 'LEFT' : 'RIGHT'}',
          [
            foot
          ],
          [
            [a, b],
            [p, foot]
          ]);
    }
    final st = double.tryParse(_st.text.trim());
    final off = double.tryParse(_off.text.trim());
    if (st == null || off == null || !st.isFinite || !off.isFinite) {
      return 'Enter a valid station and offset';
    }
    final foot = a + u * (st / k);
    final q = foot + left * (off / k);
    return _CogoResult('$base\nNew point: ${q.text}', [
      q
    ], [
      [a, b],
      [foot, q]
    ]);
  }

  List<MapEntry<String, LatLng>> _named(List<En> list) {
    final prefix = const ['DIV', 'INT', 'OFF', 'PRT'][CogoSession.tool];
    final used = widget.host.names.toSet();
    final out = <MapEntry<String, LatLng>>[];
    var i = 1;
    for (final q in list) {
      while (used.contains('$prefix$i')) {
        i++;
      }
      used.add('$prefix$i');
      out.add(MapEntry('$prefix$i', q.ll));
    }
    return out;
  }

  Widget _slot(String k, String label) => ListTile(
        dense: true,
        leading: CircleAvatar(child: Text(k)),
        title: Text(_p(k)?.text ?? label),
        trailing: k == 'P' && CogoSession.pts.containsKey('P')
            ? IconButton(
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                padding: const EdgeInsets.all(12),
                icon: const Icon(Icons.clear),
                onPressed: () => setState(() => CogoSession.pts.remove('P')))
            : null,
        onTap: () => _choose(k),
      );

  Widget _field(TextEditingController c, String label) => TextField(
        controller: c,
        keyboardType:
            const TextInputType.numberWithOptions(decimal: true, signed: true),
        decoration: InputDecoration(labelText: label),
        onChanged: (_) => setState(() {
          CogoSession.n = _n.text;
          CogoSession.polyParts = _polyN.text;
          CogoSession.station = _st.text;
          CogoSession.offset = _off.text;
        }),
      );

  @override
  Widget build(BuildContext context) {
    final tool = CogoSession.tool;
    final r = _compute();
    final ok = r is _CogoResult ? r : null;
    return Scaffold(
      appBar: AppBar(title: const Text('COGO Tools'), actions: [
        IconButton(
            tooltip: 'Clear',
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            padding: const EdgeInsets.all(12),
            icon: const Icon(Icons.delete_sweep),
            onPressed: () => setState(() {
                  CogoSession.pts.clear();
                  CogoSession.polyCorners.clear();
                  CogoSession.preview.value = null;
                })),
      ]),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 3, label: Text('Plot')),
            ButtonSegment(value: 0, label: Text('Divide')),
            ButtonSegment(value: 1, label: Text('Intersect')),
            ButtonSegment(value: 2, label: Text('Offset')),
          ],
          selected: {tool},
          onSelectionChanged: (s) => setState(() => CogoSession.tool = s.first),
        ),
        if (tool == 3) ...[
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.icon(
                icon: const Icon(Icons.touch_app),
                label: Text(CogoSession.polyCorners.isEmpty
                    ? "Tap Corners on Map"
                    : "Add Corners (${CogoSession.polyCorners.length})"),
                onPressed: _startTapPolygonCorners),
            OutlinedButton.icon(
                icon: const Icon(Icons.format_shapes),
                label: const Text("Tap Inside Plot"),
                onPressed: _tapInsidePlot),
            OutlinedButton.icon(
                icon: const Icon(Icons.search),
                label: const Text("By Khesra No."),
                onPressed: _plotByKhesra),
            OutlinedButton.icon(
                icon: const Icon(Icons.add_location_alt),
                label: const Text("Saved / RTK"),
                onPressed: _addCornerSavedOrRtk),
            if (CogoSession.polyCorners.isNotEmpty)
              OutlinedButton.icon(
                  icon: const Icon(Icons.undo),
                  label: const Text("Undo"),
                  onPressed: () => setState(() {
                        CogoSession.polyCorners.removeLast();
                        CogoSession.updatePolyCornerPreview();
                      })),
          ]),
          const SizedBox(height: 8),
          _field(_polyN, "Parts (2, 3, 4...)"),
          const SizedBox(height: 8),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(
                  value: 0,
                  icon: Icon(Icons.swap_vert),
                  label: Text("North-South (N-S)")),
              ButtonSegment(
                  value: 1,
                  icon: Icon(Icons.swap_horiz),
                  label: Text("East-West (E-W)")),
            ],
            selected: {CogoSession.polyDirection},
            onSelectionChanged: (s) =>
                setState(() => CogoSession.polyDirection = s.first),
          ),
        ] else ...[
          _slot('A', 'Start point A'),
          _slot('B', 'End point B'),
          if (tool == 0) _field(_n, 'Equal parts (N)'),
          if (tool == 1) ...[_slot('C', 'Point C'), _slot('D', 'Point D')],
          if (tool == 2) ...[
            _slot('P', 'Point P (empty = create new point)'),
            if (!CogoSession.pts.containsKey('P')) ...[
              _field(_st, 'Station: distance from A (m)'),
              _field(_off, 'Offset (m): + Left, − Right'),
            ],
          ],
        ],
        const SizedBox(height: 12),
        SelectableText(ok?.info ?? r as String),
        if (ok != null) ...[
          for (var i = 0; i < ok.points.length; i++)
            ListTile(
              dense: true,
              title: Text('${i + 1}) ${ok.points[i].text}'),
              trailing: IconButton(
                icon: const Icon(Icons.near_me),
                tooltip: 'Stakeout',
                onPressed: () {
                  final e = _named([ok.points[i]]).first;
                  Navigator.pop(context);
                  widget.host.stakeout(e.key, e.value);
                },
              ),
            ),
          Wrap(spacing: 8, children: [
            OutlinedButton.icon(
              icon: const Icon(Icons.map),
              label: const Text('Map preview'),
              onPressed: () {
                final marks = [for (final q in ok.points) q.ll];
                final lines = [
                  for (final l in ok.lines) [for (final q in l) q.ll]
                ];
                CogoSession.preview.value = (marks: marks, lines: lines);
                Navigator.pop(context);
                widget.host.show([...marks, for (final l in lines) ...l]);
              },
            ),
            FilledButton.icon(
              icon: const Icon(Icons.save),
              label: const Text('Save points'),
              onPressed: () {
                final list = _named(ok.points);
                Navigator.pop(context);
                widget.host.save(list);
              },
            ),
          ]),
        ],
      ]),
    );
  }
}
