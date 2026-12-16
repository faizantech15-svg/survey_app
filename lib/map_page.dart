import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'nmea.dart';
import 'units.dart';

class MapPage extends StatefulWidget {
  final GnssFix fix;
  final List<LatLng> savedPoints;
  final double laggiHath;
  const MapPage({
    super.key,
    required this.fix,
    required this.savedPoints,
    required this.laggiHath,
  });

  @override
  State<MapPage> createState() => _MapPageState();
}

class _MapPageState extends State<MapPage> {
  final _mapController = MapController();
  int _mapMode = 0; // 0 = Google Hybrid, 1 = Google Satellite Pure, 2 = Street Map
  bool _centeredOnce = false;

  double _shiftEastFeet = 0.0;
  double _shiftNorthFeet = 0.0;

  final List<LatLng> _rubberAnchors = [];
  static const List<Color> _lineColors = [
    Colors.yellow,
    Colors.cyanAccent,
    Colors.orangeAccent,
    Colors.greenAccent,
    Colors.pinkAccent,
  ];

  LatLng? get _currentPos {
    if (widget.fix.lat == null || widget.fix.lon == null) return null;
    return LatLng(widget.fix.lat!, widget.fix.lon!);
  }

  @override
  void didUpdateWidget(covariant MapPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final pos = _currentPos;
    if (pos != null && !_centeredOnce) {
      _centeredOnce = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _mapController.move(pos, 18.5);
      });
    }
  }

  LatLng _applyShift(LatLng p) {
    final dLat = (_shiftNorthFeet * 0.3048) / 111320.0;
    final dLon = (_shiftEastFeet * 0.3048) / (111320.0 * cos(p.latitude * pi / 180.0));
    return LatLng(p.latitude - dLat, p.longitude - dLon);
  }

  double _polygonAreaSqM(List<LatLng> pts) {
    if (pts.length < 3) return 0;
    double area = 0;
    const r = 6371000.0;
    for (int i = 0; i < pts.length; i++) {
      final p1 = pts[i];
      final p2 = pts[(i + 1) % pts.length];
      final x1 = p1.longitude * pi / 180.0 * r * cos(p1.latitude * pi / 180.0);
      final y1 = p1.latitude * pi / 180.0 * r;
      final x2 = p2.longitude * pi / 180.0 * r * cos(p2.latitude * pi / 180.0);
      final y2 = p2.latitude * pi / 180.0 * r;
      area += (x1 * y2 - x2 * y1);
    }
    return area.abs() / 2.0;
  }

  String get _tileUrl {
    if (_mapMode == 0) {
      return 'https://google.com{x}&y={y}&z={z}';
    } else if (_mapMode == 1) {
      return 'https://google.com{x}&y={y}&z={z}';
    } else {
      return 'https://openstreetmap.org{z}/{x}/{y}.png';
    }
  }

  void _openShiftDialog() {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) => Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Satellite Map Shift Fix (Offset)',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
              const SizedBox(height: 8),
              Text(
                  'East/West: ${_shiftEastFeet.toStringAsFixed(1)} ft  |  North/South: ${_shiftNorthFeet.toStringAsFixed(1)} ft'),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  ElevatedButton(
                      onPressed: () {
                        setState(() => _shiftEastFeet -= 1.0);
                        setModal(() {});
                      },
                      child: const Text('West -1 ft')),
                  ElevatedButton(
                      onPressed: () {
                        setState(() => _shiftEastFeet += 1.0);
                        setModal(() {});
                      },
                      child: const Text('East +1 ft')),
                ],
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  ElevatedButton(
                      onPressed: () {
                        setState(() => _shiftNorthFeet -= 1.0);
                        setModal(() {});
                      },
                      child: const Text('South -1 ft')),
                  ElevatedButton(
                      onPressed: () {
                        setState(() => _shiftNorthFeet += 1.0);
                        setModal(() {});
                      },
                      child: const Text('North +1 ft')),
                ],
              ),
              TextButton(
                  onPressed: () {
                    setState(() {
                      _shiftEastFeet = 0;
                      _shiftNorthFeet = 0;
                    });
                    setModal(() {});
                  },
                  child: const Text('Reset Shift (0 ft)')),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rawPos = _currentPos;
    final pos = rawPos != null ? _applyShift(rawPos) : null;
    final center = pos ?? const LatLng(25.9997, 86.4651);
    final areaSqM = _polygonAreaSqM(_rubberAnchors);

    return Stack(
      children: [
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: center,
            initialZoom: 18,
            maxZoom: 22,
            onTap: (tapPos, latlng) {
              setState(() {
                if (_rubberAnchors.length >= 5) {
                  _rubberAnchors.removeAt(0);
                }
                _rubberAnchors.add(latlng);
              });
            },
          ),
          children: [
            TileLayer(
              urlTemplate: _tileUrl,
              maxNativeZoom: 19,
              maxZoom: 22,
              userAgentPackageName: 'com.mfplus.survey',
            ),
            if (_rubberAnchors.length >= 3)
              PolygonLayer(
                polygons: [
                  Polygon(
                    points: _rubberAnchors,
                    color: Colors.amber.withOpacity(0.25),
                    borderColor: Colors.amber,
                    borderStrokeWidth: 2,
                  ),
                ],
              ),
            if (pos != null && _rubberAnchors.isNotEmpty)
              PolylineLayer(
                polylines: List.generate(_rubberAnchors.length, (i) {
                  return Polyline(
                    points: [_rubberAnchors[i], pos],
                    color: _lineColors[i % _lineColors.length],
                    strokeWidth: 3.0,
                  );
                }),
              ),
            MarkerLayer(
              markers: [
                ...List.generate(_rubberAnchors.length, (i) {
                  return Marker(
                    point: _rubberAnchors[i],
                    width: 32,
                    height: 32,
                    child: CircleAvatar(
                      backgroundColor: _lineColors[i % _lineColors.length],
                      child: Text('C${i + 1}',
                          style: const TextStyle(
                              fontSize: 11, fontWeight: FontWeight.bold, color: Colors.black)),
                    ),
                  );
                }),
                ...widget.savedPoints.map((pt) => Marker(
                      point: _applyShift(pt),
                      width: 14,
                      height: 14,
                      child: const Icon(Icons.circle, color: Colors.red, size: 14),
                    )),
                if (pos != null)
                  Marker(
                    point: pos,
                    width: 38,
                    height: 38,
                    child: const Icon(Icons.my_location, color: Colors.cyanAccent, size: 34),
                  ),
              ],
            ),
          ],
        ),
        Positioned(
          top: 8,
          left: 8,
          right: 8,
          child: Card(
            color: Colors.black.withOpacity(0.78),
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        '${widget.fix.qualityName}  |  H: ${SurveyUnits.formatAcc(widget.fix.effectiveHAcc)}',
                        style: const TextStyle(
                            color: Colors.greenAccent, fontWeight: FontWeight.bold, fontSize: 12),
                      ),
                      const Spacer(),
                      if (_rubberAnchors.isNotEmpty)
                        GestureDetector(
                          onTap: () => setState(() => _rubberAnchors.clear()),
                          child: const Text('Clear Lines',
                              style: TextStyle(color: Colors.redAccent, fontSize: 12)),
                        ),
                    ],
                  ),
                  if (_rubberAnchors.isEmpty)
                    const Text(
                      'नक्शे पर किसी भी 5 कोनों (Corners) पर टैप करें — लाइव दूरी दिखेगी',
                      style: TextStyle(color: Colors.white70, fontSize: 11),
                    ),
                  if (pos != null)
                    ...List.generate(_rubberAnchors.length, (i) {
                      final d = SurveyUnits.haversineMeters(
                          _rubberAnchors[i].latitude,
                          _rubberAnchors[i].longitude,
                          pos.latitude,
                          pos.longitude);
                      return Text(
                        'C${i + 1} → Live: ${SurveyUnits.formatDistance(d)}',
                        style: TextStyle(
                            color: _lineColors[i % _lineColors.length],
                            fontWeight: FontWeight.bold,
                            fontSize: 12),
                      );
                    }),
                  if (_rubberAnchors.length >= 3) ...[
                    const Divider(color: Colors.white24, height: 8),
                    Text(
                      SurveyUnits.formatArea(areaSqM, widget.laggiHath),
                      style: const TextStyle(
                          color: Colors.amberAccent, fontWeight: FontWeight.bold, fontSize: 11),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        Positioned(
          right: 10,
          bottom: 16,
          child: Column(
            children: [
              FloatingActionButton.small(
                heroTag: 'sat',
                onPressed: () => setState(() => _mapMode = (_mapMode + 1) % 3),
                child: Icon(_mapMode == 2 ? Icons.map : Icons.satellite_alt),
              ),
              const SizedBox(height: 8),
              FloatingActionButton.small(
                heroTag: 'shift',
                onPressed: _openShiftDialog,
                child: const Icon(Icons.open_with),
              ),
              const SizedBox(height: 8),
              FloatingActionButton.small(
                heroTag: 'loc',
                onPressed: () {
                  if (pos != null) {
                    _mapController.move(pos, 19);
                  }
                },
                child: const Icon(Icons.gps_fixed),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
