import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import 'units.dart';

class SurveyMapPage extends StatefulWidget {
  final GnssFix currentFix;
  final List<SurveyPoint> savedPoints;
  final List<LatLngPoint> trackPoints;
  final String surveyName;
  final Future<void> Function(SurveyPoint) onPointAdded;
  final Future<void> Function(List<SurveyPoint>) onPointsUpdated;

  const SurveyMapPage({
    super.key,
    required this.currentFix,
    required this.savedPoints,
    required this.trackPoints,
    required this.surveyName,
    required this.onPointAdded,
    required this.onPointsUpdated,
  });

  @override
  State<SurveyMapPage> createState() => _SurveyMapPageState();
}

class _SurveyMapPageState extends State<SurveyMapPage> {
  final MapController _mapController = MapController();

  double _currentZoom = 18.0;
  double _mapRotation = 0.0;
  bool _followGps = true;
  bool _hybridMap = true;

  String _activeTool = 'NONE';
  final List<LatLng> _measurePoints = [];
  SurveyPoint? _stakeoutTarget;

  File? _overlayImageFile;
  LatLngBounds? _overlayBounds;
  double _overlayOpacity = 0.75;
  bool _lockOverlay = false;

  final List<List<LatLng>> _vectorPolylines = [];
  final List<LatLng> _vectorPoints = [];

  LatLng get _currentLatLng {
    if (widget.currentFix.lat != 0 && widget.currentFix.lon != 0) {
      return LatLng(widget.currentFix.lat, widget.currentFix.lon);
    }
    return const LatLng(25.5941, 85.1376);
  }

  @override
  void didUpdateWidget(covariant SurveyMapPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_followGps &&
        widget.currentFix.lat != 0 &&
        widget.currentFix.lon != 0 &&
        (oldWidget.currentFix.lat != widget.currentFix.lat ||
            oldWidget.currentFix.lon != widget.currentFix.lon)) {
      _mapController.move(_currentLatLng, _currentZoom);
    }
  }

  String _getZoomResolutionCm() {
    final latRad = _currentLatLng.latitude * math.pi / 180.0;
    final metersPerPx =
        156543.03392 * math.cos(latRad) / math.pow(2, _currentZoom);
    final cmPerPx = metersPerPx * 100.0;
    if (cmPerPx < 100) {
      return '${cmPerPx.toStringAsFixed(1)} cm/px';
    }
    return '${metersPerPx.toStringAsFixed(2)} m/px';
  }

  double _distanceFeet(LatLng a, LatLng b) {
    const Distance dist = Distance();
    final meters = dist.as(LengthUnit.Meter, a, b);
    return meters * 3.280839895;
  }

  double _calculateAreaSqFt(List<LatLng> pts) {
    if (pts.length < 3) return 0.0;
    final utmPts = pts
        .map((p) => SurveyUnits.latLonToUtm45N(p.latitude, p.longitude))
        .toList();
    double sum = 0.0;
    for (int i = 0; i < utmPts.length; i++) {
      final j = (i + 1) % utmPts.length;
      sum += (utmPts[i].easting * utmPts[j].northing) -
          (utmPts[j].easting * utmPts[i].northing);
    }
    final sqMeters = sum.abs() / 2.0;
    return sqMeters * 10.7639104167;
  }

  LatLng _applySnap15Ft(LatLng tapped) {
    LatLng best = tapped;
    double minFt = 15.0;
    for (final sp in widget.savedPoints) {
      final candidate = LatLng(sp.lat, sp.lon);
      final d = _distanceFeet(tapped, candidate);
      if (d <= minFt) {
        minFt = d;
        best = candidate;
      }
    }
    return best;
  }

  void _onMapTap(TapPosition tapPos, LatLng rawLatLng) {
    if (_activeTool == 'LINE' || _activeTool == 'AREA') {
      final snapped = _applySnap15Ft(rawLatLng);
      setState(() {
        _measurePoints.add(snapped);
      });
    }
  }

  Future<void> _recordCurrentPoint() async {
    if (widget.currentFix.lat == 0 || widget.currentFix.lon == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('अभी लाइव GPS/RTK लोकेशन उपलब्ध नहीं है।')),
      );
      return;
    }

    final defaultName = 'P${widget.savedPoints.length + 1}';
    final nameCtrl = TextEditingController(text: defaultName);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF161B22),
        title: const Text('Save Survey Point'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: nameCtrl,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Point Name / Code',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              'N: ${widget.currentFix.northing.toStringAsFixed(3)} m\n'
              'E: ${widget.currentFix.easting.toStringAsFixed(3)} m\n'
              'H: ${widget.currentFix.hAcc.toStringAsFixed(3)} m | V: ${widget.currentFix.vAcc.toStringAsFixed(3)} m',
              style: const TextStyle(fontSize: 12, color: Color(0xFF00E5FF)),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF00E676),
              foregroundColor: Colors.black,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('SAVE',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      final fixLabel = widget.currentFix.source == 'GPS'
          ? 'GPS'
          : (widget.currentFix.fixQuality == 4
              ? 'RTK_FIXED'
              : (widget.currentFix.fixQuality == 5 ? 'RTK_FLOAT' : 'SINGLE'));

      final pt = SurveyPoint(
        name: nameCtrl.text.trim().isEmpty ? defaultName : nameCtrl.text.trim(),
        lat: widget.currentFix.lat,
        lon: widget.currentFix.lon,
        easting: widget.currentFix.easting,
        northing: widget.currentFix.northing,
        elevation: widget.currentFix.alt,
        fixStatus: fixLabel,
        timestamp: DateTime.now().toIso8601String(),
      );
      await widget.onPointAdded(pt);
    }
  }
    void _showCogoDialog() {
    if (widget.savedPoints.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('COGO के लिए कम से कम 2 सेव पॉइंट्स होने चाहिए।')),
      );
      return;
    }

    SurveyPoint p1 = widget.savedPoints[0];
    SurveyPoint p2 = widget.savedPoints[1];
    final d1Ctrl = TextEditingController();
    final d2Ctrl = TextEditingController();
    final nameCtrl =
        TextEditingController(text: 'C4_${widget.savedPoints.length + 1}');

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          backgroundColor: const Color(0xFF161B22),
          title: const Text('COGO: 2-Dist Intersection (4th Corner)',
              style: TextStyle(fontSize: 16)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<SurveyPoint>(
                  value: p1,
                  decoration: const InputDecoration(labelText: 'Point A'),
                  items: widget.savedPoints
                      .map((p) => DropdownMenuItem(value: p, child: Text(p.name)))
                      .toList(),
                  onChanged: (v) => setDlgState(() => p1 = v!),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: d1Ctrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Distance from Point A (Feet)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<SurveyPoint>(
                  value: p2,
                  decoration: const InputDecoration(labelText: 'Point B'),
                  items: widget.savedPoints
                      .map((p) => DropdownMenuItem(value: p, child: Text(p.name)))
                      .toList(),
                  onChanged: (v) => setDlgState(() => p2 = v!),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: d2Ctrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Distance from Point B (Feet)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'New Corner Name',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF00E676),
                foregroundColor: Colors.black,
              ),
              onPressed: () async {
                final r1Ft = double.tryParse(d1Ctrl.text.trim()) ?? 0;
                final r2Ft = double.tryParse(d2Ctrl.text.trim()) ?? 0;
                if (r1Ft <= 0 || r2Ft <= 0) return;

                final r1 = r1Ft / 3.280839895;
                final r2 = r2Ft / 3.280839895;

                final dx = p2.easting - p1.easting;
                final dy = p2.northing - p1.northing;
                final d = math.hypot(dx, dy);

                if (d > r1 + r2 || d < (r1 - r2).abs() || d == 0) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                        content: Text(
                            'दी गई दूरियों से दोनों वृत्त आपस में नहीं कट रहे हैं।')),
                  );
                  return;
                }

                final a = (r1 * r1 - r2 * r2 + d * d) / (2 * d);
                final h = math.sqrt(math.max(0, r1 * r1 - a * a));
                final x2 = p1.easting + a * dx / d;
                final y2 = p1.northing + a * dy / d;

                final sol1E = x2 + h * dy / d;
                final sol1N = y2 - h * dx / d;
                final sol2E = x2 - h * dy / d;
                final sol2N = y2 + h * dx / d;

                final ll1 = SurveyUnits.utm45NToLatLon(sol1E, sol1N);
                final ll2 = SurveyUnits.utm45NToLatLon(sol2E, sol2N);

                Navigator.pop(ctx);
                _pickCogoSolution(nameCtrl.text.trim(), sol1E, sol1N, ll1,
                    sol2E, sol2N, ll2);
              },
              child: const Text('Calculate',
                  style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }

  void _pickCogoSolution(
    String name,
    double e1,
    double n1,
    LatLng ll1,
    double e2,
    double n2,
    LatLng ll2,
  ) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF161B22),
        title: const Text('Select Intersection Corner'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: const Text('Option 1 (Right Side)'),
              subtitle: Text(
                  'N: ${n1.toStringAsFixed(3)} | E: ${e1.toStringAsFixed(3)}'),
              onTap: () async {
                await widget.onPointAdded(SurveyPoint(
                  name: name,
                  lat: ll1.latitude,
                  lon: ll1.longitude,
                  easting: e1,
                  northing: n1,
                  elevation: 0,
                  fixStatus: 'COGO',
                  timestamp: DateTime.now().toIso8601String(),
                ));
                if (mounted) Navigator.pop(ctx);
              },
            ),
            ListTile(
              title: const Text('Option 2 (Left Side)'),
              subtitle: Text(
                  'N: ${n2.toStringAsFixed(3)} | E: ${e2.toStringAsFixed(3)}'),
              onTap: () async {
                await widget.onPointAdded(SurveyPoint(
                  name: name,
                  lat: ll2.latitude,
                  lon: ll2.longitude,
                  easting: e2,
                  northing: n2,
                  elevation: 0,
                  fixStatus: 'COGO',
                  timestamp: DateTime.now().toIso8601String(),
                ));
                if (mounted) Navigator.pop(ctx);
              },
            ),
          ],
        ),
      ),
    );
  }
  
