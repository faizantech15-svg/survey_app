import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:file_picker/file_picker.dart';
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
  final void Function(String name, double lat, double lon) onAddManualPoint;
  final void Function(int index, double lat, double lon) onMovePoint;
  final void Function(int index) onDeletePoint;
  final void Function(String text)? onSpeak;

  const MapPage({
    super.key,
    required this.fix,
    required this.savedPoints,
    required this.savedNames,
    this.initialTool = 'rubber',
    this.initialStakeoutIndex,
    this.customStakeoutTarget,
    this.customStakeoutLabel,
    required this.onRecordPoint,
    required this.onOpenPointsTab,
    required this.onAddManualPoint,
    required this.onMovePoint,
    required this.onDeletePoint,
    this.onSpeak,
  });

  @override
  State<MapPage> createState() => _MapPageState();
}

class _MapPageState extends State<MapPage> {
  final _mapController = MapController();
  int _mapMode = 0;
  bool _centeredOnce = false;
  late String _activeTool;
  bool _snapEnabled = true;
  int? _selectedPointIndex;
  int? _stakeoutIndex;
  LatLng? _customTarget;
  String? _customTargetName;
  double _mapRotation = 0.0;

  final List<LatLng> _rubberAnchors = [];
  final List<LatLng> _areaPoints = [];
  final List<List<LatLng>> _vectorLines = [];

  File? _overlayImageFile;
  LatLngBounds? _overlayBounds;
  double _overlayOpacity = 0.65;
  int _geoStep = 0;
  LatLng? _geoCorner1;

  @override
  void initState() {
    super.initState();
    _activeTool = widget.initialTool;
    _stakeoutIndex = widget.initialStakeoutIndex;
    _customTarget = widget.customStakeoutTarget;
    _customTargetName = widget.customStakeoutLabel;
  }

  LatLng? get _currentPos {
    if (widget.fix.lat == null || widget.fix.lon == null) return null;
    return LatLng(widget.fix.lat!, widget.fix.lon!);
  }

  LatLng? get _activeStakeTarget {
    if (_customTarget != null) return _customTarget;
    if (_stakeoutIndex != null &&
        _stakeoutIndex! >= 0 &&
        _stakeoutIndex! < widget.savedPoints.length) {
      return widget.savedPoints[_stakeoutIndex!];
    }
    return null;
  }

  String get _activeStakeName {
    if (_customTarget != null) return _customTargetName ?? 'Target';
    if (_stakeoutIndex != null &&
        _stakeoutIndex! >= 0 &&
        _stakeoutIndex! < widget.savedNames.length) {
      return widget.savedNames[_stakeoutIndex!];
    }
    return 'Point';
  }

  @override
  void didUpdateWidget(covariant MapPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialTool != oldWidget.initialTool) {
      _activeTool = widget.initialTool;
    }
    if (widget.initialStakeoutIndex != oldWidget.initialStakeoutIndex) {
      _stakeoutIndex = widget.initialStakeoutIndex;
      _customTarget = null;
    }
    if (widget.customStakeoutTarget != oldWidget.customStakeoutTarget &&
        widget.customStakeoutTarget != null) {
      _customTarget = widget.customStakeoutTarget;
      _customTargetName = widget.customStakeoutLabel;
      _activeTool = 'stakeout';
    }
    final pos = _currentPos;
    if (pos != null && !_centeredOnce) {
      _centeredOnce = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _mapController.move(pos, 18.5);
      });
    }
  }

  LatLng _snapIfNeeded(LatLng tap) {
    if (!_snapEnabled || widget.savedPoints.isEmpty) return tap;
    LatLng best = tap;
    double minMeters = 4.5;
    for (final p in widget.savedPoints) {
      final d = SurveyUnits.haversineMeters(
          tap.latitude, tap.longitude, p.latitude, p.longitude);
      if (d < minMeters) {
        minMeters = d;
        best = p;
      }
    }
    return best;
  }

  int? _findNearestPointIndex(LatLng tap) {
    int? bestIdx;
    double minMeters = 10.0;
    for (int i = 0; i < widget.savedPoints.length; i++) {
      final p = widget.savedPoints[i];
      final d = SurveyUnits.haversineMeters(
          tap.latitude, tap.longitude, p.latitude, p.longitude);
      if (d < minMeters) {
        minMeters = d;
        bestIdx = i;
      }
    }
    return bestIdx;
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
    const h = 'https://';
    final g = ['mt1', 'google', 'com'].join('.');
    if (_mapMode == 0) return '$h$g/vt/lyrs=y&x={x}&y={y}&z={z}';
    if (_mapMode == 1) return '$h$g/vt/lyrs=s&x={x}&y={y}&z={z}';
    return '${h}tile.openstreetmap.org/{z}/{x}/{y}.png';
  }

  void _undoLastVertex() {
    setState(() {
      if (_activeTool == 'area' && _areaPoints.isNotEmpty) {
        _areaPoints.removeLast();
      } else if (_rubberAnchors.isNotEmpty) {
        _rubberAnchors.removeLast();
      }
    });
  }

  Future<void> _importMapOrVectorFile() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.any);
    if (res == null || res.files.single.path == null) return;
    final path = res.files.single.path!;
    final lower = path.toLowerCase();

    if (lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png')) {
      setState(() {
        _overlayImageFile = File(path);
        _geoStep = 1;
        _geoCorner1 = null;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content:
                  Text('Step 1: नक्शे के Top-Left कोने की जगह मैप पर टैप करें')),
        );
      }
      return;
    }

    try {
      final content = await File(path).readAsString();
      final lines = <List<LatLng>>[];
      if (lower.endsWith('.kml')) {
        final reg = RegExp(r'<coordinates>([\s\S]*?)</coordinates>');
        for (final m in reg.allMatches(content)) {
          final pts = <LatLng>[];
          for (final token in m.group(1)!.trim().split(RegExp(r'\s+'))) {
            final parts = token.split(',');
            if (parts.length >= 2) {
              final lon = double.tryParse(parts[0]);
              final lat = double.tryParse(parts[1]);
              if (lat != null && lon != null) pts.add(LatLng(lat, lon));
            }
          }
          if (pts.isNotEmpty) lines.add(pts);
        }
      } else if (lower.endsWith('.geojson') || lower.endsWith('.json')) {
        final data = jsonDecode(content);
        void extractCoords(dynamic node) {
          if (node is List) {
            final pts = <LatLng>[];
            for (final item in node) {
              if (item is List &&
                  item.length >= 2 &&
                  item[0] is num &&
                  item[1] is num) {
                pts.add(LatLng(
                    (item[1] as num).toDouble(), (item[0] as num).toDouble()));
              } else {
                extractCoords(item);
              }
            }
            if (pts.isNotEmpty) lines.add(pts);
          } else if (node is Map) {
            node.values.forEach(extractCoords);
          }
        }
        extractCoords(data);
      }
      if (lines.isNotEmpty) {
        setState(() {
          _vectorLines.clear();
          _vectorLines.addAll(lines);
        });
        _mapController.move(lines.first.first, 18);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('File error: $e')));
      }
    }
  }

  void _openAddCoordinateDialog() {
    final nameCtrl =
        TextEditingController(text: 'M${widget.savedPoints.length + 1}');
    final latCtrl = TextEditingController(
        text: _currentPos?.latitude.toStringAsFixed(8) ?? '');
    final lonCtrl = TextEditingController(
        text: _currentPos?.longitude.toStringAsFixed(8) ?? '');
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add Coordinate'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: 'Name')),
            TextField(
                controller: latCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                    decimal: true, signed: true),
                decoration: const InputDecoration(labelText: 'Latitude')),
            TextField(
                controller: lonCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                    decimal: true, signed: true),
                decoration: const InputDecoration(labelText: 'Longitude')),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () {
              final lat = double.tryParse(latCtrl.text.trim());
              final lon = double.tryParse(lonCtrl.text.trim());
              if (lat != null && lon != null) {
                widget.onAddManualPoint(nameCtrl.text.trim(), lat, lon);
                _mapController.move(LatLng(lat, lon), 19);
                Navigator.pop(ctx);
              }
            },
            child: const Text('Add'),
          ),
        ],
      ),
    );
  }

  void _openStakeoutSelector() {
    if (widget.savedPoints.isEmpty && _customTarget == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('पहले कोई पॉइंट सेव करें या COGO से निकालें')),
      );
      return;
    }
    showModalBottomSheet(
      context: context,
      builder: (ctx) => ListView(
        shrinkWrap: true,
        children: [
          const ListTile(
            title: Text('Point Stakeout चुनें',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          ...List.generate(widget.savedPoints.length, (i) {
            final name = i < widget.savedNames.length
                ? widget.savedNames[i]
                : 'P${i + 1}';
            return ListTile(
              leading: const Icon(Icons.flag, color: Colors.orange),
              title: Text(name),
              subtitle: Text(
                  '${widget.savedPoints[i].latitude.toStringAsFixed(7)}, ${widget.savedPoints[i].longitude.toStringAsFixed(7)}'),
              onTap: () {
                setState(() {
                  _activeTool = 'stakeout';
                  _stakeoutIndex = i;
                  _customTarget = null;
                });
                Navigator.pop(ctx);
              },
            );
          }),
        ],
      ),
    );
  }

  void _openSwToolsSheet() {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) => Padding(
          padding: const EdgeInsets.all(14),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Survey & Georeference Tools',
                    style:
                        TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                const Divider(),
                SwitchListTile(
                  title: const Text('Snap On/Off (15 ft)'),
                  value: _snapEnabled,
                  onChanged: (v) {
                    setState(() => _snapEnabled = v);
                    setModal(() {});
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.straighten, color: Colors.blue),
                  title: const Text('Rubber-Band Line (5 Live Lines - Feet)'),
                  selected: _activeTool == 'rubber',
                  onTap: () {
                    setState(() => _activeTool = 'rubber');
                    Navigator.pop(ctx);
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.flag, color: Colors.deepOrange),
                  title: const Text('Point Stakeout (Target पर पहुँचें)'),
                  selected: _activeTool == 'stakeout',
                  onTap: () {
                    Navigator.pop(ctx);
                    _openStakeoutSelector();
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.square_foot, color: Colors.green),
                  title: const Text('Area रकबा (4.366 डिसमिल = 1 कट्ठा)'),
                  selected: _activeTool == 'area',
                  onTap: () {
                    setState(() => _activeTool = 'area');
                    Navigator.pop(ctx);
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.add_location, color: Colors.orange),
                  title: const Text('Add Point (Tap on Map)'),
                  selected: _activeTool == 'add_pt',
                  onTap: () {
                    setState(() => _activeTool = 'add_pt');
                    Navigator.pop(ctx);
                  },
                ),
                ListTile(
                  leading:
                      const Icon(Icons.edit_location_alt, color: Colors.purple),
                  title: const Text('Add Coordinate (Lat/Lon)'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _openAddCoordinateDialog();
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.open_with, color: Colors.teal),
                  title: const Text('Move Point'),
                  selected: _activeTool == 'move_pt',
                  onTap: () {
                    setState(() {
                      _activeTool = 'move_pt';
                      _selectedPointIndex = null;
                    });
                    Navigator.pop(ctx);
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.delete_forever, color: Colors.red),
                  title: const Text('Delete Point'),
                  selected: _activeTool == 'del_pt',
                  onTap: () {
                    setState(() => _activeTool = 'del_pt');
                    Navigator.pop(ctx);
                  },
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.layers, color: Colors.indigo),
                  title: const Text(
                      'Open Map / Georeference (JPG, PNG, KML, GeoJSON)'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _importMapOrVectorFile();
                  },
                ),
                if (_overlayImageFile != null) ...[
                  Text('Opacity: ${(_overlayOpacity * 100).round()}%'),
                  Slider(
                    value: _overlayOpacity,
                    min: 0.1,
                    max: 1.0,
                    onChanged: (v) {
                      setState(() => _overlayOpacity = v);
                      setModal(() {});
                    },
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _handleMapTap(LatLng rawTap) {
    final tap = _snapIfNeeded(rawTap);

    if (_geoStep == 1) {
      setState(() {
        _geoCorner1 = tap;
        _geoStep = 2;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content:
                Text('Step 2: अब Bottom-Right कोने की जगह मैप पर टैप करें')),
      );
      return;
    } else if (_geoStep == 2 && _geoCorner1 != null) {
      setState(() {
        _overlayBounds = LatLngBounds(
          LatLng(min(_geoCorner1!.latitude, tap.latitude),
              min(_geoCorner1!.longitude, tap.longitude)),
          LatLng(max(_geoCorner1!.latitude, tap.latitude),
              max(_geoCorner1!.longitude, tap.longitude)),
        );
        _geoStep = 0;
      });
      return;
    }

    if (_activeTool == 'add_pt') {
      widget.onAddManualPoint(
          'T${widget.savedPoints.length + 1}', tap.latitude, tap.longitude);
      return;
    }
    if (_activeTool == 'del_pt') {
      final idx = _findNearestPointIndex(rawTap);
      if (idx != null) widget.onDeletePoint(idx);
      return;
    }
    if (_activeTool == 'move_pt') {
      if (_selectedPointIndex == null) {
        final idx = _findNearestPointIndex(rawTap);
        if (idx != null) {
          setState(() => _selectedPointIndex = idx);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
                content: Text(
                    'Point ${widget.savedNames[idx]} चुना गया — अब नई जगह टैप करें')),
          );
        }
      } else {
        widget.onMovePoint(_selectedPointIndex!, tap.latitude, tap.longitude);
        setState(() => _selectedPointIndex = null);
      }
      return;
    }

    setState(() {
      if (_activeTool == 'area') {
        _areaPoints.add(tap);
      } else {
        if (_rubberAnchors.length >= 5) _rubberAnchors.removeAt(0);
        _rubberAnchors.add(tap);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final pos = _currentPos;
    final center = pos ?? const LatLng(25.9997, 86.4651);
    final areaSqM = _polygonAreaSqM(_areaPoints);
    final stakeTarget = _activeStakeTarget;
    final utm = pos != null
        ? SurveyUnits.latLonToUtm45N(pos.latitude, pos.longitude)
        : null;

    double? stakeDistFt;
    String stakeDir = '';
    if (_activeTool == 'stakeout' && pos != null && stakeTarget != null) {
      final dM = SurveyUnits.haversineMeters(pos.latitude, pos.longitude,
          stakeTarget.latitude, stakeTarget.longitude);
      stakeDistFt = dM * 3.280839895;
      final dN =
          (stakeTarget.latitude - pos.latitude) * 111132.0 * 3.280839895;
      final dE = (stakeTarget.longitude - pos.longitude) *
          111320.0 *
          cos(pos.latitude * pi / 180.0) *
          3.280839895;
      final ns = dN >= 0
          ? 'North ${dN.abs().toStringAsFixed(1)} ft'
          : 'South ${dN.abs().toStringAsFixed(1)} ft';
      final ew = dE >= 0
          ? 'East ${dE.abs().toStringAsFixed(1)} ft'
          : 'West ${dE.abs().toStringAsFixed(1)} ft';
      stakeDir = '$ns  |  $ew';
    }

    return Column(
      children: [
        Expanded(
          child: Stack(
            children: [
              FlutterMap(
                mapController: _mapController,
                options: MapOptions(
                  initialCenter: center,
                  initialZoom: 18.5,
                  maxZoom: 22,
                  onPositionChanged: (cam, hasGesture) {
                    if ((cam.rotation - _mapRotation).abs() > 0.5) {
                      setState(() => _mapRotation = cam.rotation);
                    }
                  },
                  onTap: (tapPos, latlng) => _handleMapTap(latlng),
                ),
                children: [
                  TileLayer(
                    urlTemplate: _tileUrl,
                    maxNativeZoom: 20,
                    maxZoom: 22,
                    userAgentPackageName: 'com.mfplus.survey',
                  ),
                  if (_overlayImageFile != null && _overlayBounds != null)
                    OverlayImageLayer(
                      overlayImages: [
                        OverlayImage(
                          bounds: _overlayBounds!,
                          opacity: _overlayOpacity,
                          imageProvider: FileImage(_overlayImageFile!),
                        ),
                      ],
                    ),
                  if (_vectorLines.isNotEmpty)
                    PolylineLayer(
                      polylines: _vectorLines
                          .map((pts) => Polyline(
                              points: pts,
                              color: Colors.cyanAccent,
                              strokeWidth: 2.5))
                          .toList(),
                    ),
                  if (_activeTool == 'area' && _areaPoints.length >= 3)
                    PolygonLayer(
                      polygons: [
                        Polygon(
                          points: _areaPoints,
                          color: Colors.greenAccent.withOpacity(0.25),
                          borderColor: Colors.greenAccent,
                          borderStrokeWidth: 2.5,
                        ),
                      ],
                    ),
                  if (_activeTool == 'rubber' &&
                      pos != null &&
                      _rubberAnchors.isNotEmpty)
                    PolylineLayer(
                      polylines: List.generate(
                        _rubberAnchors.length,
                        (i) => Polyline(
                            points: [_rubberAnchors[i], pos],
                            color: Colors.white,
                            strokeWidth: 2.5),
                      ),
                    ),
                  if (_activeTool == 'stakeout' &&
                      pos != null &&
                      stakeTarget != null)
                    PolylineLayer(
                      polylines: [
                        Polyline(
                          points: [pos, stakeTarget],
                          color: Colors.orangeAccent,
                          strokeWidth: 3.5,
                        ),
                      ],
                    ),
                  MarkerLayer(
                    markers: [
                      if (_activeTool == 'rubber')
                        ...List.generate(
                          _rubberAnchors.length,
                          (i) => Marker(
                            point: _rubberAnchors[i],
                            width: 34,
                            height: 34,
                            alignment: Alignment.topCenter,
                            child: const Icon(Icons.location_on,
                                color: Colors.yellow, size: 34),
                          ),
                        ),
                      if (_activeTool == 'rubber' && pos != null)
                        ...List.generate(_rubberAnchors.length, (i) {
                          final a = _rubberAnchors[i];
                          final mid = LatLng((a.latitude + pos.latitude) / 2.0,
                              (a.longitude + pos.longitude) / 2.0);
                          final dFeet = SurveyUnits.haversineMeters(a.latitude,
                                  a.longitude, pos.latitude, pos.longitude) *
                              3.280839895;
                          return Marker(
                            point: mid,
                            width: 115,
                            height: 24,
                            child: Container(
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.black.withOpacity(0.82),
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(
                                '${dFeet.toStringAsFixed(2)} feet',
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold),
                              ),
                            ),
                          );
                        }),
                      if (_activeTool == 'stakeout' && stakeTarget != null)
                        Marker(
                          point: stakeTarget,
                          width: 70,
                          height: 44,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 5, vertical: 2),
                                decoration: BoxDecoration(
                                    color: Colors.deepOrange,
                                    borderRadius: BorderRadius.circular(4)),
                                child: Text(_activeStakeName,
                                    style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 10,
                                        fontWeight: FontWeight.bold)),
                              ),
                              const Icon(Icons.flag,
                                  color: Colors.orangeAccent, size: 22),
                            ],
                          ),
                        ),
                      if (_activeTool == 'area')
                        ...List.generate(
                          _areaPoints.length,
                          (i) => Marker(
                            point: _areaPoints[i],
                            width: 26,
                            height: 26,
                            child: CircleAvatar(
                              backgroundColor: Colors.greenAccent,
                              child: Text('${i + 1}',
                                  style: const TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.black)),
                            ),
                          ),
                        ),
                      ...List.generate(widget.savedPoints.length, (i) {
                        final label = i < widget.savedNames.length
                            ? widget.savedNames[i]
                            : 'P${i + 1}';
                        final isSelected = _selectedPointIndex == i;
                        return Marker(
                          point: widget.savedPoints[i],
                          width: 60,
                          height: 36,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 4, vertical: 1),
                                decoration: BoxDecoration(
                                  color: isSelected
                                      ? Colors.orange
                                      : Colors.red.shade800,
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(label,
                                    style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.bold)),
                              ),
                              Icon(Icons.circle,
                                  color: isSelected
                                      ? Colors.orangeAccent
                                      : Colors.redAccent,
                                  size: 12),
                            ],
                          ),
                        );
                      }),
                      if (pos != null)
                        Marker(
                          point: pos,
                          width: 36,
                          height: 36,
                          child: const Icon(Icons.my_location,
                              color: Colors.lightBlueAccent, size: 32),
                        ),
                    ],
                  ),
                ],
              ),
              Positioned(
                top: 10,
                left: 10,
                child: Column(
                  children: [
                    FloatingActionButton.small(
                      heroTag: 'north_up',
                      backgroundColor: Colors.black87,
                      tooltip: 'North Up',
                      onPressed: () {
                        _mapController.rotate(0);
                        setState(() => _mapRotation = 0);
                      },
                      child: Transform.rotate(
                        angle: _mapRotation * pi / 180.0,
                        child: const Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text('N',
                                style: TextStyle(
                                    color: Colors.redAccent,
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold)),
                            Icon(Icons.navigation,
                                color: Colors.white, size: 16),
                          ],
                        ),
                      ),
                    ),
                    if ((_activeTool == 'rubber' &&
                            _rubberAnchors.isNotEmpty) ||
                        (_activeTool == 'area' && _areaPoints.isNotEmpty)) ...[
                      const SizedBox(height: 8),
                      FloatingActionButton.small(
                        heroTag: 'undo_btn',
                        backgroundColor: Colors.amber.shade800,
                        tooltip: 'Undo',
                        onPressed: _undoLastVertex,
                        child: const Icon(Icons.undo, color: Colors.white),
                      ),
                    ],
                  ],
                ),
              ),
              if (_activeTool == 'stakeout' && stakeTarget != null)
                Positioned(
                  top: 10,
                  left: 65,
                  right: 10,
                  child: Card(
                    color: Colors.black.withOpacity(0.88),
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Stakeout -> $_activeStakeName : ${stakeDistFt != null ? "${stakeDistFt.toStringAsFixed(2)} feet" : "No GPS"}',
                                  style: const TextStyle(
                                      color: Colors.orangeAccent,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13),
                                ),
                                if (stakeDir.isNotEmpty)
                                  Text(stakeDir,
                                      style: const TextStyle(
                                          color: Colors.white, fontSize: 11.5)),
                              ],
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close,
                                color: Colors.redAccent),
                            onPressed: () =>
                                setState(() => _activeTool = 'rubber'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              if (_activeTool == 'area' && _areaPoints.length >= 3)
                Positioned(
                  top: 10,
                  left: 65,
                  right: 10,
                  child: Card(
                    color: Colors.black.withOpacity(0.85),
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              SurveyUnits.formatArea(areaSqM),
                              style: const TextStyle(
                                  color: Colors.amberAccent,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close,
                                color: Colors.redAccent),
                            onPressed: () =>
                                setState(() => _areaPoints.clear()),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              Positioned(
                right: 10,
                bottom: 14,
                child: Column(
                  children: [
                    FloatingActionButton.small(
                        heroTag: 'sw_tools',
                        onPressed: _openSwToolsSheet,
                        child: const Icon(Icons.tune)),
                    const SizedBox(height: 8),
                    FloatingActionButton.small(
                      heroTag: 'pink_pts',
                      backgroundColor: Colors.pink.shade600,
                      onPressed: widget.onOpenPointsTab,
                      child: Badge(
                          label: Text('${widget.savedPoints.length}'),
                          child:
                              const Icon(Icons.list_alt, color: Colors.white)),
                    ),
                    const SizedBox(height: 8),
                    FloatingActionButton(
                      heroTag: 'red_rec',
                      backgroundColor: Colors.red.shade700,
                      onPressed: pos == null ? null : widget.onRecordPoint,
                      child: const Icon(Icons.add_location_alt,
                          color: Colors.white, size: 28),
                    ),
                    const SizedBox(height: 8),
                    FloatingActionButton.small(
                      heroTag: 'sat',
                      onPressed: () =>
                          setState(() => _mapMode = (_mapMode + 1) % 3),
                      child: Icon(
                          _mapMode == 2 ? Icons.map : Icons.satellite_alt),
                    ),
                    const SizedBox(height: 8),
                    FloatingActionButton.small(
                      heroTag: 'loc',
                      onPressed: () {
                        if (pos != null) _mapController.move(pos, 19);
                      },
                      child: const Icon(Icons.gps_fixed),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Container(
          color: const Color(0xFF151922),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  utm != null
                      ? 'N: ${utm[0].toStringAsFixed(3)} m   E: ${utm[1].toStringAsFixed(3)} m'
                      : 'N: -   E: - (UTM 45N)',
                  style: const TextStyle(
                      color: Colors.lightGreenAccent,
                      fontSize: 11.5,
                      fontWeight: FontWeight.bold),
                ),
              ),
              Text(
                'Elev: ${widget.fix.alt?.toStringAsFixed(2) ?? "-"}m',
                style: const TextStyle(
                    color: Colors.cyanAccent,
                    fontSize: 11.5,
                    fontWeight: FontWeight.bold),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
