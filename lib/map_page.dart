import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import 'nmea.dart';
import 'units.dart';

class MapPage extends StatefulWidget {
  final GnssFix fix;
  final List<LatLng> savedPoints;
  final List<String> savedNames;
  final String initialTool;
  final int? initialStakeoutIndex;
  final LatLng? customStakeoutTarget;
  final String? customStakeoutLabel;
  final VoidCallback onRecordPoint;
  final VoidCallback onOpenPointsTab;
  final void Function(String, double, double) onAddManualPoint;
  final void Function(int, double, double) onMovePoint;
  final void Function(int) onDeletePoint;
  final void Function(String) onSpeak;

  const MapPage({
    super.key,
    required this.fix,
    required this.savedPoints,
    required this.savedNames,
    required this.initialTool,
    required this.initialStakeoutIndex,
    required this.customStakeoutTarget,
    required this.customStakeoutLabel,
    required this.onRecordPoint,
    required this.onOpenPointsTab,
    required this.onAddManualPoint,
    required this.onMovePoint,
    required this.onDeletePoint,
    required this.onSpeak,
  });

  @override
  State<MapPage> createState() => _MapPageState();
}

class _MapPageState extends State<MapPage> {
  final MapController _map = MapController();
  bool _ready = false;
  bool _follow = true;
  bool _satellite = true;
  bool _arrived = false;
  late String _tool = widget.initialTool;
  int? _stake;
  int? _moving;

  LatLng? get _here => widget.fix.lat == null || widget.fix.lon == null
      ? null
      : LatLng(widget.fix.lat!, widget.fix.lon!);

  LatLng? get _target {
    if (widget.customStakeoutTarget != null) return widget.customStakeoutTarget;
    final i = _stake;
    return i != null && i < widget.savedPoints.length
        ? widget.savedPoints[i]
        : null;
  }

  // [northing, easting] in UTM 45N
  List<double> _utm(LatLng p) =>
      SurveyUnits.latLonToUtm45N(p.latitude, p.longitude);

  double _meters(LatLng a, LatLng b) {
    final p = _utm(a), q = _utm(b);
    final dn = q[0] - p[0], de = q[1] - p[1];
    return math.sqrt(dn * dn + de * de);
  }

  String _feet(double m) => '${(m * 3.280839895).toStringAsFixed(2)} ft';

  @override
  void initState() {
    super.initState();
    _stake = widget.initialStakeoutIndex;
  }

  @override
  void didUpdateWidget(covariant MapPage old) {
    super.didUpdateWidget(old);
    if (old.initialTool != widget.initialTool) _tool = widget.initialTool;
    if (old.initialStakeoutIndex != widget.initialStakeoutIndex) {
      _stake = widget.initialStakeoutIndex;
    }
    final here = _here;
    if (_ready && _follow && here != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _map.move(here, _map.camera.zoom);
      });
    }
    final t = _target;
    if (_tool == 'stakeout' && t != null && here != null) {
      final d = _meters(here, t);
      if (d < 0.05 && !_arrived) {
        _arrived = true;
        widget.onSpeak('Point reached');
      } else if (d > 0.2) {
        _arrived = false;
      }
    }
  }

  void _onTap(LatLng p) {
    final i = _moving;
    if (i == null) return;
    widget.onMovePoint(i, p.latitude, p.longitude);
    setState(() => _moving = null);
  }

  void _addManual(LatLng p) {
    final ctrl =
        TextEditingController(text: 'M${widget.savedPoints.length + 1}');
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add point here'),
        content: TextField(controller: ctrl),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () {
                widget.onAddManualPoint(
                    ctrl.text.trim(), p.latitude, p.longitude);
                Navigator.pop(ctx);
              },
              child: const Text('Add')),
        ],
      ),
    );
  }

  void _pointMenu(int i) {
    Widget item(IconData icon, String text, VoidCallback action) => ListTile(
          leading: Icon(icon),
          title: Text(text),
          onTap: () {
            Navigator.pop(context);
            action();
          },
        );
    showModalBottomSheet(
      context: context,
      builder: (_) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          item(Icons.flag, 'Stakeout ${widget.savedNames[i]}', () {
            setState(() {
              _tool = 'stakeout';
              _stake = i;
            });
          }),
          item(Icons.open_with, 'Move (then tap new place)',
              () => setState(() => _moving = i)),
          item(Icons.delete, 'Delete', () {
            _stake = null;
            widget.onDeletePoint(i);
          }),
        ]),
      ),
    );
  }

  Marker _label(LatLng a, LatLng b) => Marker(
        point: LatLng(
            (a.latitude + b.latitude) / 2, (a.longitude + b.longitude) / 2),
        width: 90,
        height: 22,
        child: Container(
          alignment: Alignment.center,
          color: Colors.black87,
          child: Text(_feet(_meters(a, b)),
              style: const TextStyle(
                  color: Colors.yellowAccent,
                  fontSize: 12,
                  fontWeight: FontWeight.bold)),
        ),
      );

  Widget _button(IconData icon, VoidCallback onTap,
          {Color color = const Color(0xFF2196F3)}) =>
      Padding(
        padding: const EdgeInsets.only(top: 10),
        child: FloatingActionButton(
          heroTag: null,
          backgroundColor: color,
          foregroundColor: Colors.white,
          onPressed: onTap,
          child: Icon(icon),
        ),
      );

  String _info() {
    final here = _here;
    if (_moving != null) return 'Nayi jagah par tap karein';
    if (_tool == 'area') {
      final pts = widget.savedPoints;
      if (pts.length < 3) return 'Area ke liye 3 point chahiye';
      final u = pts.map(_utm).toList();
      var sum = 0.0;
      for (var i = 0; i < u.length; i++) {
        final j = (i + 1) % u.length;
        sum += (u[i][1] - u[0][1]) * (u[j][0] - u[0][0]) -
            (u[j][1] - u[0][1]) * (u[i][0] - u[0][0]);
      }
      return SurveyUnits.formatArea(sum.abs() / 2);
    }
    if (_tool == 'stakeout') {
      final t = _target;
      if (t == null || here == null) return 'Point par tap karke chunein';
      final a = _utm(here), b = _utm(t);
      final name = widget.customStakeoutTarget != null
          ? widget.customStakeoutLabel ?? 'Target'
          : widget.savedNames[_stake!];
      return '$name: ${_feet(_meters(here, t))}\n'
          'North ${_feet(b[0] - a[0])} | East ${_feet(b[1] - a[1])}';
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final here = _here;
    final pts = widget.savedPoints;
    final target = _tool == 'stakeout' ? _target : null;
    final utm = here == null ? null : _utm(here);
    // Rubber band: aakhri 5 point se current position tak
    final rubber = _tool == 'rubber' && here != null
        ? pts.skip(math.max(0, pts.length - 5)).toList()
        : <LatLng>[];
    final info = _info();

    return Column(children: [
      Expanded(
        child: Stack(children: [
          FlutterMap(
            mapController: _map,
            options: MapOptions(
              initialCenter: here ?? const LatLng(25.99, 86.46),
              initialZoom: 18,
              maxZoom: 25,
              onMapReady: () => _ready = true,
              onTap: (_, p) => _onTap(p),
              onLongPress: (_, p) => _addManual(p),
              onPositionChanged: (_, gesture) {
                if (gesture) _follow = false;
              },
            ),
            children: [
              TileLayer(
                urlTemplate:
                    'https://mt1.google.com/vt/lyrs=${_satellite ? 'y' : 'm'}&x={x}&y={y}&z={z}',
                userAgentPackageName: 'com.mfplus.survey',
                maxNativeZoom: 20,
                maxZoom: 25,
              ),
              if (_tool == 'area' && pts.length >= 3)
                PolygonLayer(polygons: [
                  Polygon(
                      points: List.of(pts),
                      color: Colors.greenAccent.withOpacity(0.25),
                      borderColor: Colors.greenAccent,
                      borderStrokeWidth: 3),
                ]),
              PolylineLayer(polylines: [
                for (final p in rubber)
                  Polyline(
                      points: [p, here!],
                      color: Colors.cyanAccent,
                      strokeWidth: 2),
                if (target != null && here != null)
                  Polyline(
                      points: [here, target],
                      color: Colors.orangeAccent,
                      strokeWidth: 3),
              ]),
              MarkerLayer(markers: [
                for (final p in rubber) _label(p, here!),
                if (_tool == 'area' && pts.length >= 3)
                  for (var i = 0; i < pts.length; i++)
                    _label(pts[i], pts[(i + 1) % pts.length]),
                for (var i = 0; i < pts.length; i++)
                  Marker(
                    point: pts[i],
                    width: 44,
                    height: 44,
                    child: GestureDetector(
                      onTap: () => _pointMenu(i),
                      child: Column(children: [
                        const Icon(Icons.circle,
                            color: Colors.redAccent, size: 14),
                        Text(widget.savedNames[i],
                            maxLines: 1,
                            style: const TextStyle(
                                fontSize: 11,
                                color: Colors.white,
                                backgroundColor: Colors.black54)),
                      ]),
                    ),
                  ),
                if (target != null)
                  Marker(
                      point: target,
                      child: const Icon(Icons.gps_not_fixed,
                          color: Colors.orangeAccent, size: 30)),
                if (here != null)
                  Marker(
                      point: here,
                      child: const Icon(Icons.gps_fixed,
                          color: Colors.lightBlueAccent, size: 28)),
              ]),
            ],
          ),
          if (info.isNotEmpty)
            Positioned(
              top: 8,
              left: 8,
              right: 8,
              child: Container(
                color: Colors.black87,
                padding: const EdgeInsets.all(8),
                child: Text(info,
                    style: const TextStyle(
                        fontSize: 15, fontWeight: FontWeight.bold)),
              ),
            ),
          Positioned(
            right: 10,
            bottom: 10,
            child: Column(children: [
              PopupMenuButton<String>(
                icon: const CircleAvatar(child: Icon(Icons.tune)),
                iconSize: 40,
                onSelected: (v) => setState(() => _tool = v),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'rubber', child: Text('Rubber line')),
                  PopupMenuItem(value: 'area', child: Text('Area रकबा')),
                  PopupMenuItem(value: 'stakeout', child: Text('Stakeout')),
                  PopupMenuItem(value: 'none', child: Text('Off')),
                ],
              ),
              _button(Icons.list_alt, widget.onOpenPointsTab,
                  color: Colors.pink),
              _button(Icons.add_location_alt, widget.onRecordPoint,
                  color: Colors.red),
              _button(Icons.satellite_alt,
                  () => setState(() => _satellite = !_satellite)),
              _button(Icons.my_location, () {
                _follow = true;
                if (here != null) _map.move(here, _map.camera.zoom);
              }),
            ]),
          ),
        ]),
      ),
      Container(
        width: double.infinity,
        color: const Color(0xFF151C28),
        padding: const EdgeInsets.all(6),
        child: Text(
          utm == null
              ? 'Waiting for GPS...'
              : 'N: ${utm[0].toStringAsFixed(3)}  E: ${utm[1].toStringAsFixed(3)}  Elev: ${widget.fix.alt?.toStringAsFixed(2) ?? '-'} m',
          style: const TextStyle(
              color: Colors.lightGreenAccent, fontWeight: FontWeight.bold),
        ),
      ),
    ]);
  }
}
