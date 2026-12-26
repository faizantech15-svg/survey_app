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
  });
  final List<String> names;
  final List<LatLng> points;
  final LatLng? Function() rtk;
  final void Function(void Function(LatLng)) pickOnMap;
  final void Function(List<LatLng>) show;
  final void Function(List<MapEntry<String, LatLng>>) save;
  final void Function(String, LatLng) stakeout;
}

/// Inputs survive closing the page (needed for map picking).
class CogoSession {
  static String project = '';
  static int tool = 0; // 0 divide, 1 intersect, 2 offset
  static final Map<String, LatLng> pts = {};
  static String n = '2', station = '0', offset = '0';
  static final preview =
      ValueNotifier<({List<LatLng> marks, List<List<LatLng>> lines})?>(null);

  static void useProject(String name) {
    if (name == project) return;
    project = name;
    pts.clear();
    preview.value = null;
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
  final _st = TextEditingController(text: CogoSession.station);
  final _off = TextEditingController(text: CogoSession.offset);

  @override
  void dispose() {
    _n.dispose();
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

  /// Returns a result, or a String explaining what is missing.
  Object _compute() {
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
    final prefix = const ['DIV', 'INT', 'OFF'][CogoSession.tool];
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
                constraints:
                    const BoxConstraints(minWidth: 48, minHeight: 48),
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
                  CogoSession.preview.value = null;
                })),
      ]),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 0, label: Text('Divide')),
            ButtonSegment(value: 1, label: Text('Intersect')),
            ButtonSegment(value: 2, label: Text('Offset')),
          ],
          selected: {tool},
          onSelectionChanged: (s) => setState(() => CogoSession.tool = s.first),
        ),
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
