import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart' hide Path;

import 'cogo_tools.dart' show En;
import 'nmea.dart';
import 'units.dart';

String lineStakeoutSide(double offset) => offset > 0 ? "left" : "right";

class LineStakeoutPage extends StatefulWidget {
  const LineStakeoutPage(
      {super.key,
      required this.fixes,
      required this.names,
      required this.points,
      required this.isRtkFixed,
      required this.speak,
      required this.pickOnMap});

  final ValueListenable<GnssFix> fixes;
  final List<String> names;
  final List<LatLng> points;
  final bool Function() isRtkFixed;
  final void Function(String) speak;
  final void Function(void Function(LatLng)) pickOnMap;

  static LatLng? a, b;
  static String project = '';

  static void useProject(String name) {
    if (name == project) return;
    project = name;
    a = b = null;
  }

  @override
  State<LineStakeoutPage> createState() => _LineStakeoutState();
}

class _LineStakeoutState extends State<LineStakeoutPage> {
  Timer? _timer;
  String _key = '';
  DateTime _seen = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _spoke = DateTime.fromMillisecondsSinceEpoch(0);
  String _said = '';

  void _onFix() {
    _seen = DateTime.now();
  }

  @override
  void initState() {
    super.initState();
    widget.fixes.addListener(_onFix);
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) => _tick());
  }

  @override
  void dispose() {
    widget.fixes.removeListener(_onFix);
    _timer?.cancel();
    super.dispose();
  }

  /// Station and offset (positive = rover is LEFT of A to B).
  ({double s, double off, double len})? get _calc {
    final a = LineStakeoutPage.a, b = LineStakeoutPage.b;
    final f = widget.fixes.value;
    if (a == null || b == null || f.lat == null || f.lon == null) return null;
    final pa = En.of(a), ab = En.of(b) - pa;
    if (ab.len < 0.01) return null;
    final u = ab * (1 / ab.len), ap = En.of(LatLng(f.lat!, f.lon!)) - pa;
    // Grid -> ground, same basis as plot sides.
    final ground = SurveyUnits.utmDistanceMeters(
        a.latitude, a.longitude, b.latitude, b.longitude);
    final k = ground / ab.len;
    return (s: ap.dot(u) * k, off: u.cross(ap) * k, len: ground);
  }

  bool get _stale => DateTime.now().difference(_seen).inSeconds >= 4;

  void _tick() {
    if (!mounted) return;
    final f = widget.fixes.value;
    final key = f.utcTime.isNotEmpty ? f.utcTime : '${f.lat},${f.lon}';
    if (key != _key) {
      _key = key;
      _seen = DateTime.now();
    }
    final c = _calc;
    if (c != null &&
        !_stale &&
        DateTime.now().difference(_spoke).inSeconds >= 4) {
      final fixed = widget.isRtkFixed();
      final text = fixed ? _voice(c) : 'Warning. R T K not fixed.';
      final repeat = text == _said &&
          (text == 'On line' ||
              (!fixed && DateTime.now().difference(_spoke).inSeconds < 15));
      if (!repeat) {
        _spoke = DateTime.now();
        _said = text;
        widget.speak(text);
      }
    }
    if (mounted) setState(() {});
  }

  String _voice(({double s, double off, double len}) c) {
    if (c.s < -0.1) return 'Before start point';
    if (c.s > c.len + 0.1) return 'Past end point';
    final d = c.off.abs();
    if (d <= 0.03) return 'On line';
    return 'Move ${lineStakeoutSide(c.off)} ${d.toStringAsFixed(d < 1 ? 2 : 1)} meters';
  }

  Future<void> _choose(bool isA) async {
    final v = await showModalBottomSheet<int>(
      context: context,
      builder: (c) => SafeArea(
        child: ListView(children: [
          ListTile(
              leading: const Icon(Icons.touch_app),
              title: const Text('Tap on map (snaps to plan corners)'),
              onTap: () => Navigator.pop(c, -1)),
          for (var i = 0;
              i < math.min(widget.names.length, widget.points.length);
              i++)
            ListTile(
                title: Text(widget.names[i]), onTap: () => Navigator.pop(c, i)),
        ]),
      ),
    );
    if (v == null || !mounted) return;
    void assign(LatLng p) =>
        isA ? LineStakeoutPage.a = p : LineStakeoutPage.b = p;
    if (v >= 0) {
      setState(() => assign(widget.points[v]));
      return;
    }
    final nav = Navigator.of(context);
    final fixes = widget.fixes;
    final names = widget.names;
    final points = widget.points;
    final isRtkFixed = widget.isRtkFixed;
    final speak = widget.speak;
    final pickOnMap = widget.pickOnMap;
    nav.pop();
    pickOnMap((p) {
      assign(p);
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => LineStakeoutPage(
            fixes: fixes,
            names: names,
            points: points,
            isRtkFixed: isRtkFixed,
            speak: speak,
            pickOnMap: pickOnMap,
          ),
        ),
      );
    });
  }

  Widget _pick(bool isA) {
    final p = isA ? LineStakeoutPage.a : LineStakeoutPage.b;
    return ListTile(
      dense: true,
      leading: CircleAvatar(child: Text(isA ? 'A' : 'B')),
      title: Text(p == null ? 'Select point' : En.of(p).text),
      onTap: () => _choose(isA),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = _calc;
    const big = TextStyle(fontSize: 30, fontWeight: FontWeight.bold);
    return Scaffold(
      appBar: AppBar(title: const Text('Line Stakeout')),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        _pick(true),
        _pick(false),
        if (c == null)
          const Text('Select A and B, and wait for a position.')
        else ...[
          if (_stale)
            const Text('POSITION STALE', style: TextStyle(color: Colors.red)),
          if (!widget.isRtkFixed())
            const Text('NOT RTK FIXED', style: TextStyle(color: Colors.red)),
          Text(
              'Station ${c.s.toStringAsFixed(2)} m    '
              'Remaining ${(c.len - c.s).toStringAsFixed(2)} m',
              textAlign: TextAlign.center),
          if (c.s < 0 || c.s > c.len)
            Text(c.s < 0 ? 'BEFORE A' : 'PAST B', textAlign: TextAlign.center),
          Text(
              c.off.abs() <= 0.03
                  ? 'ON LINE  ${c.off.abs().toStringAsFixed(3)} m'
                  : c.off > 0
                      ? 'MOVE LEFT ${c.off.toStringAsFixed(2)} m  →'
                      : 'MOVE RIGHT ${(-c.off).toStringAsFixed(2)} m  →',
              textAlign: TextAlign.center,
              style: big),
          const Text('Left / right as you face B', textAlign: TextAlign.center),
          if (c.off.abs() <= 3)
            SizedBox(height: 260, child: CustomPaint(painter: _Rings(c.off)))
          else
            const Padding(
                padding: EdgeInsets.all(24),
                child: Text('Bullseye appears within 3 m of the line',
                    textAlign: TextAlign.center)),
        ],
      ]),
    );
  }
}

class _Rings extends CustomPainter {
  _Rings(this.off);
  final double off;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2 - 8;
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = Colors.blueGrey;
    for (var i = 1; i <= 3; i++) {
      canvas.drawCircle(c, r * i / 3, line);
    }
    canvas.drawLine(c.translate(0, -r), c.translate(0, r), line);
    // Ring radii stand for 0.1 m, 1 m and 3 m.
    final d = off.abs();
    final k = d <= 0.1
        ? d / 0.1
        : d <= 1
            ? 1 + (d - 0.1) / 0.9
            : 2 + math.min(d - 1, 2) / 2;
    // The dot is the rover: left of the line is drawn left of centre.
    canvas.drawCircle(c.translate((off > 0 ? -1 : 1) * r * k / 3, 0), 10,
        Paint()..color = d <= 0.1 ? Colors.green : Colors.cyan);
  }

  @override
  bool shouldRepaint(_Rings old) => old.off != off;
}
