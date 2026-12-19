import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:printing/printing.dart' show Printing;
import 'package:sqflite/sqflite.dart';

import 'dxf.dart';
import 'nmea.dart';
import 'survey_theme.dart';
import 'units.dart';
import 'utm.dart';
import 'vector_engine.dart';

// ---------------------------------------------------------------------------
// Layer Model & Manager
// ---------------------------------------------------------------------------

enum LayerKind { vector, image, tiles }

class MapTextLabel {
  const MapTextLabel({required this.point, required this.text});

  final LatLng point;
  final String text;
}

class DxfControlPair {
  const DxfControlPair({required this.source, required this.target});

  final Offset source;
  final LatLng target;
}

class MapLayer {
  MapLayer({required this.id, required this.name, required this.kind});

  final int id;
  String name;
  final LayerKind kind;
  bool visible = true;
  double opacity = 1.0;
  bool isRecordedFeature = false;
  String remarks = '';
  String coordSystem = '';

  // Primary high-speed multi-LOD vector store (DXF / KML / KMZ / GeoJSON)
  CompactVectorDataset? compactDataset;

  // Legacy / recorded feature vector lists
  List<Polyline> lines = const [];
  List<Polygon> polygons = const [];
  List<CircleMarker> dots = const [];
  List<MapTextLabel> textLabels = const [];

  // Image / PDF / GeoPDF
  ImageProvider? image;
  LatLngBounds? imageBounds;
  LatLng? imageTopLeft;
  LatLng? imageBottomLeft;
  LatLng? imageBottomRight;
  double imageAspectRatio = 1.0;
  bool isGeoPdf = false;

  // MBTiles offline raster
  MbtilesSource? tiles;
  TileProvider? provider;

  // Zoom-to extent
  LatLngBounds? extent;

  // Local unreferenced CAD state & control pairs
  bool isLocalDxf = false;
  bool dxfGeoreferenced = false;
  List<List<Offset>> dxfSourceLines = const [];
  List<DxfText> dxfSourceTexts = const [];
  List<Offset> dxfSourceVertices = const [];
  final List<DxfControlPair> dxfControlPairs = [];
  LatLng? dxfPreviewCenter;
  double dxfPreviewMetersPerUnit = 1.0;
  Offset dxfSourceCenter = Offset.zero;
  VectorSegmentIndex? dxfSegmentIndex;
  SpatialBoundsIndex? dxfTextIndex;

  VectorSegmentIndex? _fallbackSegmentIndex;
  List<Polyline>? _indexedLinesSrc;
  List<Polygon>? _indexedPolysSrc;

  bool get needsGeoreference =>
      (isLocalDxf && !dxfGeoreferenced) ||
      (kind == LayerKind.image && imageBounds == null && !name.startsWith('Photo_'));

  int get vectorSegmentCount {
    final ds = compactDataset;
    if (ds != null) return ds.lod0.vertexCount;
    var count = 0;
    for (final l in lines) {
      if (l.points.length > 1) count += l.points.length - 1;
    }
    for (final p in polygons) {
      if (p.points.length > 2) count += p.points.length;
    }
    return count;
  }

  String get statsSubtitle {
    final ds = compactDataset;
    if (ds != null) {
      final parts = <String>[
        if (ds.coordSystem.isNotEmpty) ds.coordSystem,
        '${ds.lineCount} lines',
        if (ds.labelCount > 0) '${ds.labelCount} labels',
        if (ds.pointCount > 0) '${ds.pointCount} pts',
      ];
      return parts.join(' • ');
    }
    if (kind == LayerKind.tiles) {
      final zMin = tiles?.minZoom ?? 0;
      final zMax = tiles?.maxZoom ?? 19;
      return 'MBTILES • Z$zMin–Z$zMax';
    }
    if (kind == LayerKind.image) {
      if (name.startsWith('Photo_')) return 'GEOTAGGED PHOTO';
      if (isGeoPdf) return 'GEOPDF • GEOREFERENCED';
      return imageBounds == null ? 'RASTER • NEEDS GEOREF' : 'RASTER • GEOREFERENCED';
    }
    if (isRecordedFeature) {
      return polygons.isNotEmpty ? 'RECORDED POLYGON' : 'RECORDED LINE';
    }
    return 'VECTOR • ${lines.length + polygons.length} features';
  }

  void indexVectorBounds() {
    if (compactDataset != null) return;
    if (identical(_indexedLinesSrc, lines) &&
        identical(_indexedPolysSrc, polygons) &&
        _fallbackSegmentIndex != null) {
      return;
    }
    _indexedLinesSrc = lines;
    _indexedPolysSrc = polygons;
    final paths = <List<Offset>>[];
    for (final l in lines) {
      if (l.points.length > 1) {
        paths.add([for (final p in l.points) Offset(p.longitude, p.latitude)]);
      }
    }
    for (final poly in polygons) {
      if (poly.points.length > 2) {
        final ring = [
          for (final p in poly.points) Offset(p.longitude, p.latitude),
        ];
        ring.add(ring.first);
        paths.add(ring);
      }
    }
    _fallbackSegmentIndex = VectorSegmentIndex.fromPaths(paths);
  }

  VectorSegmentIndex get vectorSegmentIndex {
    indexVectorBounds();
    return _fallbackSegmentIndex ?? VectorSegmentIndex.fromSegments(Float64List(0));
  }
}

class LayerManager extends ChangeNotifier {
  final List<MapLayer> layers = [];
  MapLayer? pendingGeoref;
  LatLngBounds? focus;
  int focusNonce = 0;
  int baseMapMode = 3; // 3 = Google Hybrid, 0 = Satellite (Esri)
  bool showTracks = true;
  bool showPhotos = true;
  Color trackColor = SurveyTheme.fixedGreen;
  int _seq = 0;

  int nextId() => ++_seq;

  int get activeVectorLayerCount =>
      layers.where((l) => l.visible && l.kind == LayerKind.vector).length;

  int get activeVectorSegmentCount => layers
      .where((l) => l.visible && l.kind == LayerKind.vector)
      .fold<int>(0, (sum, l) => sum + l.vectorSegmentCount);

  bool get vectorViewportCullingActive => true;

  bool get lowPowerVectorThrottleActive => activeVectorSegmentCount >= 80000;

  void add(MapLayer l, {bool zoom = true}) {
    layers.add(l);
    if (zoom && l.extent != null) requestFocus(l.extent!);
    notifyListeners();
  }

  void remove(MapLayer l) {
    l.tiles?.close();
    layers.remove(l);
    if (identical(pendingGeoref, l)) pendingGeoref = null;
    notifyListeners();
  }

  void clearAll() {
    for (final l in layers) {
      l.tiles?.close();
    }
    layers.clear();
    pendingGeoref = null;
    notifyListeners();
  }

  void beginGeoref(MapLayer l) {
    pendingGeoref = l;
    notifyListeners();
  }

  void endGeoref() {
    pendingGeoref = null;
    notifyListeners();
  }

  void requestFocus(LatLngBounds b) {
    focus = b;
    focusNonce++;
    notifyListeners();
  }

  void changed() => notifyListeners();
}

// ---------------------------------------------------------------------------
// Offline MBTiles Source (with fallback bounds derived from tile index)
// ---------------------------------------------------------------------------

final Uint8List _blankTile = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

class MbtilesSource {
  MbtilesSource._(this.db, this.minZoom, this.maxZoom, this.bounds);

  final Database db;
  final int minZoom;
  final int maxZoom;
  final LatLngBounds? bounds;

  static double _tileXToLon(int x, int z) => x / (1 << z) * 360.0 - 180.0;

  static double _tileYToLat(int y, int z) {
    final n = math.pi - 2.0 * math.pi * y / (1 << z);
    return 180.0 / math.pi * math.atan(0.5 * (math.exp(n) - math.exp(-n)));
  }

  static Future<MbtilesSource> open(String path) async {
    final db = await openDatabase(path, readOnly: true, singleInstance: false);
    try {
      final meta = <String, String>{};
      try {
        for (final r in await db.rawQuery('SELECT name, value FROM metadata')) {
          meta['${r['name']}'] = '${r['value']}';
        }
      } catch (_) {}
      final format = (meta['format'] ?? 'png').toLowerCase();
      if (format == 'pbf' || format == 'mvt') {
        throw 'Vector MBTiles (.pbf) is not supported. Use a raster MBTiles file.';
      }
      var minZ = int.tryParse(meta['minzoom'] ?? '');
      var maxZ = int.tryParse(meta['maxzoom'] ?? '');
      if (minZ == null || maxZ == null) {
        final r = await db.rawQuery(
          'SELECT MIN(zoom_level) AS mn, MAX(zoom_level) AS mx FROM tiles',
        );
        minZ = (r.first['mn'] as num?)?.toInt();
        maxZ = (r.first['mx'] as num?)?.toInt();
      }
      if (minZ == null || maxZ == null) throw 'MBTiles file has no tiles.';
      minZ = minZ.clamp(0, 22);
      maxZ = maxZ.clamp(minZ, 22);
      LatLngBounds? b;
      final parts = (meta['bounds'] ?? '').split(',');
      if (parts.length == 4) {
        final v = parts.map((e) => double.tryParse(e.trim())).toList();
        if (!v.contains(null) &&
            v[0]!.isFinite &&
            v[1]!.isFinite &&
            v[2]!.isFinite &&
            v[3]!.isFinite &&
            v[1]!.abs() <= 90 &&
            v[3]!.abs() <= 90 &&
            v[0]!.abs() <= 180 &&
            v[2]!.abs() <= 180) {
          b = LatLngBounds(LatLng(v[1]!, v[0]!), LatLng(v[3]!, v[2]!));
        }
      }
      // Compute bounds from actual tile indices if metadata.bounds is absent.
      if (b == null) {
        try {
          final rows = await db.rawQuery(
            'SELECT MIN(tile_column) AS minx, MAX(tile_column) AS maxx, '
            'MIN(tile_row) AS miny, MAX(tile_row) AS maxy '
            'FROM tiles WHERE zoom_level = ?',
            [maxZ],
          );
          if (rows.isNotEmpty) {
            final row = rows.first;
            final minX = (row['minx'] as num?)?.toInt();
            final maxX = (row['maxx'] as num?)?.toInt();
            final minTmsY = (row['miny'] as num?)?.toInt();
            final maxTmsY = (row['maxy'] as num?)?.toInt();
            if (minX != null &&
                maxX != null &&
                minTmsY != null &&
                maxTmsY != null) {
              final maxN = (1 << maxZ) - 1;
              final topY = maxN - maxTmsY;
              final botY = maxN - minTmsY + 1;
              final west = _tileXToLon(minX, maxZ).clamp(-179.9, 179.9).toDouble();
              final east = _tileXToLon(maxX + 1, maxZ).clamp(-179.9, 179.9).toDouble();
              final north = _tileYToLat(topY, maxZ).clamp(-85.0, 85.0).toDouble();
              final south = _tileYToLat(botY, maxZ).clamp(-85.0, 85.0).toDouble();
              if (west < east && south < north) {
                b = LatLngBounds(LatLng(south, west), LatLng(north, east));
              }
            }
          }
        } catch (_) {}
      }
      return MbtilesSource._(db, minZ, maxZ, b);
    } catch (_) {
      await db.close();
      rethrow;
    }
  }

  Future<Uint8List?> tile(int z, int x, int y) async {
    final tmsY = (1 << z) - 1 - y;
    final r = await db.rawQuery(
      'SELECT tile_data FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=? LIMIT 1',
      [z, x, tmsY],
    );
    if (r.isEmpty) return null;
    final d = r.first['tile_data'];
    return d is Uint8List ? d : null;
  }

  Future<void> close() async {
    try {
      await db.close();
    } catch (_) {}
  }
}

class MbtilesTileProvider extends TileProvider {
  MbtilesTileProvider(this.src);
  final MbtilesSource src;

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) =>
      _MbtilesImage(src, coordinates.z, coordinates.x, coordinates.y);
}

class _MbtilesImage extends ImageProvider<_MbtilesImage> {
  const _MbtilesImage(this.src, this.z, this.x, this.y);
  final MbtilesSource src;
  final int z, x, y;

  @override
  Future<_MbtilesImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_MbtilesImage>(this);

  @override
  ImageStreamCompleter loadImage(
    _MbtilesImage key,
    ImageDecoderCallback decode,
  ) =>
      MultiFrameImageStreamCompleter(codec: _load(decode), scale: 1.0);

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    Uint8List bytes = _blankTile;
    try {
      bytes = await src.tile(z, x, y) ?? _blankTile;
    } catch (_) {}
    try {
      return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    } catch (_) {
      return decode(await ui.ImmutableBuffer.fromUint8List(_blankTile));
    }
  }

  @override
  bool operator ==(Object other) =>
      other is _MbtilesImage &&
      other.src == src &&
      other.z == z &&
      other.x == x &&
      other.y == y;

  @override
  int get hashCode => Object.hash(src, z, x, y);
}

// ---------------------------------------------------------------------------
// Coordinate & Similarity Transform Helpers
// ---------------------------------------------------------------------------

LatLng utmToLatLng(double easting, double northing, int zone, bool north) {
  const a = 6378137.0, f = 1 / 298.257223563, k0 = 0.9996;
  final e2 = f * (2 - f), ep2 = e2 / (1 - e2);
  final x = easting - 500000.0;
  final y = north ? northing : northing - 10000000.0;
  final m = y / k0;
  final mu = m / (a * (1 - e2 / 4 - 3 * e2 * e2 / 64 - 5 * e2 * e2 * e2 / 256));
  final e1 = (1 - math.sqrt(1 - e2)) / (1 + math.sqrt(1 - e2));
  final phi1 = mu +
      (3 * e1 / 2 - 27 * math.pow(e1, 3) / 32) * math.sin(2 * mu) +
      (21 * e1 * e1 / 16 - 55 * math.pow(e1, 4) / 32) * math.sin(4 * mu) +
      (151 * math.pow(e1, 3) / 96) * math.sin(6 * mu) +
      (1097 * math.pow(e1, 4) / 512) * math.sin(8 * mu);
  final s = math.sin(phi1), c = math.cos(phi1), t = math.tan(phi1);
  final n1 = a / math.sqrt(1 - e2 * s * s);
  final t1 = t * t, c1 = ep2 * c * c;
  final r1 = a * (1 - e2) / math.pow(1 - e2 * s * s, 1.5);
  final d = x / (n1 * k0);
  final lat = phi1 -
      (n1 * t / r1) *
          (d * d / 2 -
              (5 + 3 * t1 + 10 * c1 - 4 * c1 * c1 - 9 * ep2) *
                  math.pow(d, 4) /
                  24 +
              (61 +
                      90 * t1 +
                      298 * c1 +
                      45 * t1 * t1 -
                      252 * ep2 -
                      3 * c1 * c1) *
                  math.pow(d, 6) /
                  720);
  final lon0 = ((zone - 1) * 6 - 180 + 3) * math.pi / 180;
  final lon = lon0 +
      (d -
              (1 + 2 * t1 + c1) * math.pow(d, 3) / 6 +
              (5 - 2 * c1 + 28 * t1 - 3 * c1 * c1 + 8 * ep2 + 24 * t1 * t1) *
                  math.pow(d, 5) /
                  120) /
          c;
  return LatLng(lat * 180 / math.pi, lon * 180 / math.pi);
}

Offset _latLngToLocalMeters(LatLng point, LatLng origin) {
  const earthRadius = 6371000.0;
  final latRad = origin.latitude * math.pi / 180.0;
  return Offset(
    earthRadius *
        math.cos(latRad) *
        (point.longitude - origin.longitude) *
        math.pi /
        180.0,
    earthRadius * (point.latitude - origin.latitude) * math.pi / 180.0,
  );
}

LatLng _localMetersToLatLng(Offset point, LatLng origin) {
  const earthRadius = 6371000.0;
  final latRad = origin.latitude * math.pi / 180.0;
  final lonScale = earthRadius * math.cos(latRad);
  if (lonScale.abs() < 1) {
    throw StateError('Cannot georeference near the poles.');
  }
  return LatLng(
    origin.latitude + point.dy / earthRadius * 180.0 / math.pi,
    origin.longitude + point.dx / lonScale * 180.0 / math.pi,
  );
}

double? _finiteMean(Iterable<double> values) {
  var total = 0.0;
  var count = 0;
  for (final v in values) {
    if (!v.isFinite) return null;
    total += v;
    count++;
  }
  if (count == 0) return null;
  final m = total / count;
  return m.isFinite ? m : null;
}

class _SimilarityFit {
  const _SimilarityFit({
    required this.sourceOrigin,
    required this.targetOrigin,
    required this.a,
    required this.b,
    required this.scale,
    required this.rmsErrorMeters,
  });

  final Offset sourceOrigin;
  final LatLng targetOrigin;
  final double a;
  final double b;
  final double scale;
  final double rmsErrorMeters;

  LatLng transform(Offset source, {double extraRotationRad = 0.0}) {
    final centered = source - sourceOrigin;
    var dx = a * centered.dx - b * centered.dy;
    var dy = b * centered.dx + a * centered.dy;
    if (extraRotationRad != 0.0) {
      final c = math.cos(extraRotationRad);
      final s = math.sin(extraRotationRad);
      final rx = dx * c - dy * s;
      final ry = dx * s + dy * c;
      dx = rx;
      dy = ry;
    }
    return _localMetersToLatLng(Offset(dx, dy), targetOrigin);
  }
}

_SimilarityFit? _fitSimilarityTransform(List<DxfControlPair> pairs) {
  if (pairs.length < 2) return null;
  final sx = _finiteMean(pairs.map((p) => p.source.dx));
  final sy = _finiteMean(pairs.map((p) => p.source.dy));
  final tLat = _finiteMean(pairs.map((p) => p.target.latitude));
  final tLon = _finiteMean(pairs.map((p) => p.target.longitude));
  if (sx == null || sy == null || tLat == null || tLon == null) return null;

  final sourceOrigin = Offset(sx, sy);
  final targetOrigin = LatLng(tLat, tLon);
  var denom = 0.0;
  var coefA = 0.0;
  var coefB = 0.0;
  for (final pair in pairs) {
    final s = pair.source - sourceOrigin;
    final t = _latLngToLocalMeters(pair.target, targetOrigin);
    denom += s.dx * s.dx + s.dy * s.dy;
    coefA += s.dx * t.dx + s.dy * t.dy;
    coefB += s.dx * t.dy - s.dy * t.dx;
  }
  if (!denom.isFinite || denom <= 1e-12) return null;
  final a = coefA / denom;
  final b = coefB / denom;
  final scale = math.sqrt(a * a + b * b);
  if (!scale.isFinite || scale <= 1e-12) return null;

  var sqErr = 0.0;
  for (final pair in pairs) {
    final s = pair.source - sourceOrigin;
    final t = _latLngToLocalMeters(pair.target, targetOrigin);
    final px = a * s.dx - b * s.dy;
    final py = b * s.dx + a * s.dy;
    sqErr += (px - t.dx) * (px - t.dx) + (py - t.dy) * (py - t.dy);
  }
  final rms = math.sqrt(sqErr / pairs.length);
  return _SimilarityFit(
    sourceOrigin: sourceOrigin,
    targetOrigin: targetOrigin,
    a: a,
    b: b,
    scale: scale,
    rmsErrorMeters: rms,
  );
}

String _errText(Object e) {
  if (e is String) return e;
  if (e is FormatException) return e.message;
  final s = e.toString();
  return s.startsWith('Exception: ') ? s.substring(11) : s;
}

// ---------------------------------------------------------------------------
// File Picker Import Sheet (FileType.any + Dart Extension Validation!)
// ---------------------------------------------------------------------------

Future<void> showImportSheet(
  BuildContext context,
  LayerManager lm, {
  VoidCallback? onLoaded,
  Future<bool> Function(MapLayer layer)? onNeedsGeoreference,
  LatLngBounds? initialImageBounds,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: SurveyTheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (ctx) => _ImportSheet(
      lm: lm,
      host: context,
      onLoaded: onLoaded,
      onNeedsGeoreference: onNeedsGeoreference,
      initialImageBounds: initialImageBounds,
    ),
  );
}

class _ImportSheet extends StatelessWidget {
  const _ImportSheet({
    required this.lm,
    required this.host,
    this.onLoaded,
    this.onNeedsGeoreference,
    this.initialImageBounds,
  });

  final LayerManager lm;
  final BuildContext host;
  final VoidCallback? onLoaded;
  final Future<bool> Function(MapLayer layer)? onNeedsGeoreference;
  final LatLngBounds? initialImageBounds;

  static const _maxPdfBytes = 100 * 1024 * 1024;
  static const _maxImageDimension = 2048;
  static const _maxPdfImageDimension = 4096;
  static const _pdfPageScanDpi = 12.0;
  static const _pdfFallbackDims = [4096, 3000, 2048];

  static const _supportedExts = <String>{
    'pdf',
    'jpg',
    'jpeg',
    'png',
    'dxf',
    'dwg',
    'kml',
    'kmz',
    'geojson',
    'json',
    'mbtiles',
  };

  Future<T> _busy<T>(
    BuildContext ctx,
    String title,
    Future<T> Function() job,
  ) async {
    showDialog<void>(
      context: ctx,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: Center(
          child: Container(
            width: 260,
            padding: const EdgeInsets.all(20),
            decoration: SurveyTheme.glassPanel(
              borderColor: SurveyTheme.cyan.withOpacity(0.5),
              radius: 16,
              color: SurveyTheme.surfaceCard,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 34,
                  height: 34,
                  child: CircularProgressIndicator(
                    strokeWidth: 3,
                    color: SurveyTheme.cyan,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: SurveyTheme.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Optimizing spatial index & LOD...',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 11,
                    color: SurveyTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    try {
      return await job();
    } finally {
      if (ctx.mounted) Navigator.of(ctx).pop();
    }
  }

  String _extractExt(PlatformFile f, String path) {
    String extOf(String v) =>
        v.contains('.') ? v.split('.').last.toLowerCase().trim() : '';
    final nameExt = extOf(f.name);
    if (nameExt.isNotEmpty) return nameExt;
    if (f.extension != null && f.extension!.trim().isNotEmpty) {
      return f.extension!.toLowerCase().trim();
    }
    return extOf(path);
  }

  Future<void> _pickAndImport(
    BuildContext ctx,
    Set<String> allowedExts,
    String categoryLabel,
  ) async {
    final messenger = ScaffoldMessenger.of(host);
    if (ctx.mounted) {
      Navigator.of(ctx).pop();
      await Future<void>.delayed(Duration.zero);
    }
    if (!host.mounted) return;

    // MANDATORY: Always FileType.any with Dart extension validation.
    FilePickerResult? res;
    try {
      res = await FilePicker.platform.pickFiles(
        type: FileType.any,
        withData: false,
      );
    } catch (e) {
      if (host.mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text('File picker failed: ${_errText(e)}')),
        );
      }
      return;
    }
    if (res == null || res.files.isEmpty || !host.mounted) return;

    final file = res.files.single;
    final path = file.path;
    if (path == null) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Selected file has no readable path.')),
      );
      return;
    }
    final name = file.name.isNotEmpty
        ? file.name
        : path.split(RegExp(r'[/\\]')).last;
    final ext = _extractExt(file, path);

    if (!allowedExts.contains(ext) && !_supportedExts.contains(ext)) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Unsupported file ".${ext.isEmpty ? 'unknown' : ext}" for $categoryLabel.',
          ),
        ),
      );
      return;
    }

    MapLayer? layer;
    try {
      if (ext == 'dwg') {
        final raf = await File(path).open();
        final header = await raf.read(32);
        await raf.close();
        final dwgVersion = detectBinaryDwgVersion(header);
        if (dwgVersion != null) {
          if (host.mounted) {
            await showDialog<void>(
              context: host,
              builder: (dctx) => AlertDialog(
                title: const Row(
                  children: [
                    Icon(Icons.info_outline, color: SurveyTheme.floatAmber),
                    SizedBox(width: 8),
                    Expanded(child: Text('Binary AutoCAD DWG Detected')),
                  ],
                ),
                content: Text(
                  '"$name" is a proprietary binary $dwgVersion file.\n\n'
                  'Mobile Dart cannot decode binary DWG directly. '
                  'Save/export it as ASCII DXF (.dxf) in AutoCAD, LibreCAD, '
                  'QGIS, or ODA File Converter — then import here for instant '
                  '60fps rendering & plot labels.',
                  style: const TextStyle(fontSize: 13.5, height: 1.4),
                ),
                actions: [
                  FilledButton(
                    onPressed: () => Navigator.pop(dctx),
                    child: const Text('Got It'),
                  ),
                ],
              ),
            );
          }
          return;
        }
        // Fallback: if someone renamed an ASCII DXF to .dwg, import seamlessly!
        final ds = await _busy(
          host,
          'Parsing CAD file\n$name',
          () => parseVectorPathIsolate(path: path, extension: 'dxf'),
        );
        layer = _buildVectorLayerFromDataset(lm, name, ds);
      } else if (ext == 'dxf' ||
          ext == 'kml' ||
          ext == 'kmz' ||
          ext == 'geojson' ||
          ext == 'json') {
        final ds = await _busy(
          host,
          'Loading ${ext.toUpperCase()}\n$name',
          () => parseVectorPathIsolate(path: path, extension: ext),
        );
        layer = _buildVectorLayerFromDataset(lm, name, ds);
      } else if (ext == 'mbtiles') {
        layer = await _busy(host, 'Opening MBTiles\n$name', () async {
          final src = await MbtilesSource.open(path);
          return MapLayer(id: lm.nextId(), name: name, kind: LayerKind.tiles)
            ..tiles = src
            ..provider = MbtilesTileProvider(src)
            ..coordSystem = 'WGS84'
            ..extent = src.bounds;
        });
      } else if (ext == 'pdf') {
        layer = await _loadPdf(host, path, name, messenger);
        if (layer == null) return;
      } else {
        // Image (.jpg, .jpeg, .png)
        final provider = ResizeImage.resizeIfNeeded(
          _maxImageDimension,
          _maxImageDimension,
          FileImage(File(path)),
        );
        final ratio = await _imageAspectRatio(provider);
        layer = MapLayer(id: lm.nextId(), name: name, kind: LayerKind.image)
          ..image = provider
          ..imageAspectRatio = ratio
          ..opacity = 0.80
          ..extent = null
          ..imageBounds = null;
      }
    } catch (e) {
      if (host.mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text('Import failed: ${_errText(e)}')),
        );
      }
      return;
    }

    if (!host.mounted) return;
    final imported = layer;

    // Smart Auto-Georeference Detection:
    // - Georeferenced (MBTiles, GeoPDF, KML/KMZ, GeoJSON, UTM/WGS84 DXF) ->
    //   render immediately on Satellite Map & zoom to bounds!
    // - Unreferenced (plain PDF, raster image, local DXF/CAD) ->
    //   immediately launch interactive 2-Point Georeferencing tool!
    if (imported.needsGeoreference) {
      final applied = await onNeedsGeoreference?.call(imported) ?? false;
      if (!applied || !host.mounted) return;
    }

    lm.add(imported, zoom: imported.extent != null);
    onLoaded?.call();

    if (host.mounted) {
      final msg = imported.isGeoPdf
          ? 'GeoPDF auto-aligned: ${imported.name}'
          : imported.compactDataset != null
              ? 'Loaded ${imported.name} (${imported.compactDataset!.coordSystem} • ${imported.compactDataset!.lineCount} lines)'
              : 'Loaded layer: ${imported.name}';
      messenger.showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  MapLayer _buildVectorLayerFromDataset(
    LayerManager manager,
    String name,
    CompactVectorDataset ds,
  ) {
    final layer = MapLayer(
      id: manager.nextId(),
      name: name,
      kind: LayerKind.vector,
    )
      ..compactDataset = ds
      ..coordSystem = ds.coordSystem
      ..isLocalDxf = ds.isLocal
      ..dxfGeoreferenced = !ds.isLocal
      ..extent = ds.geoBounds;
    return layer;
  }

  Future<MapLayer?> _loadPdf(
    BuildContext ctx,
    String path,
    String name,
    ScaffoldMessengerState messenger,
  ) async {
    final file = File(path);
    final length = await file.length();
    if (length == 0) throw 'PDF file is empty.';
    if (length > _maxPdfBytes) {
      throw 'PDF is larger than 100 MB. Choose a smaller file.';
    }
    final bytes = await _busy(
      ctx,
      'Reading PDF\n$name',
      () => file.readAsBytes(),
    );
    if (!ctx.mounted) return null;

    // Smart GeoPDF check (runs off main thread so huge PDFs never stutter).
    final geoPdf = await Isolate.run(() => detectGeoPdfBounds(bytes));

    final pageSizes = await _busy<List<({int width, int height})>>(
      ctx,
      'Scanning PDF pages...',
      () async {
        final sizes = <({int width, int height})>[];
        await for (final r in Printing.raster(bytes, dpi: _pdfPageScanDpi)) {
          sizes.add((width: r.width, height: r.height));
        }
        return sizes;
      },
    );
    if (!ctx.mounted) return null;
    if (pageSizes.isEmpty) throw 'PDF has no readable pages.';

    var page = 1;
    if (pageSizes.length > 1) {
      final picked = await _askPdfPage(ctx, pageSizes.length);
      if (picked == null || !ctx.mounted) return null;
      page = picked;
    }

    final sz = pageSizes[page - 1];
    final maxDim = math.max(sz.width, sz.height);
    final targetDpi = (_pdfPageScanDpi * _maxPdfImageDimension / math.max(1, maxDim))
        .toDouble();

    final png = await _busy<Uint8List>(
      ctx,
      'Rendering PDF page $page...',
      () => _renderPdfWithFallback(bytes, page - 1, targetDpi),
    );
    if (!ctx.mounted) return null;

    final transparentPng = await _busy<Uint8List>(
      ctx,
      'Enhancing plan contrast...',
      () => _processPdfTransparency(png),
    );
    final provider = ResizeImage.resizeIfNeeded(
      _maxPdfImageDimension,
      _maxPdfImageDimension,
      MemoryImage(transparentPng),
    );
    final ratio = await _imageAspectRatio(provider);

    final layer = MapLayer(
      id: lm.nextId(),
      name: pageSizes.length > 1 ? '$name (p.$page)' : name,
      kind: LayerKind.image,
    )
      ..image = provider
      ..imageAspectRatio = ratio
      ..opacity = 0.85;

    if (geoPdf != null) {
      layer
        ..isGeoPdf = true
        ..coordSystem = 'GeoPDF'
        ..imageBounds = geoPdf.bounds
        ..imageTopLeft = geoPdf.topLeft
        ..imageBottomLeft = geoPdf.bottomLeft
        ..imageBottomRight = geoPdf.bottomRight
        ..extent = geoPdf.bounds;
    }
    return layer;
  }

  Future<int?> _askPdfPage(BuildContext ctx, int count) {
    final c = TextEditingController(text: '1');
    return showDialog<int>(
      context: ctx,
      builder: (dctx) => AlertDialog(
        title: Text('Select PDF Page (1–$count)'),
        content: TextField(
          controller: c,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Page number'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final p = int.tryParse(c.text.trim());
              if (p == null || p < 1 || p > count) return;
              Navigator.pop(dctx, p);
            },
            child: const Text('Load Page'),
          ),
        ],
      ),
    );
  }

  Future<Uint8List> _renderPdfWithFallback(
    Uint8List bytes,
    int pageIndex,
    double targetDpi,
  ) async {
    Object? lastErr;
    for (final dim in _pdfFallbackDims) {
      try {
        final dpi = targetDpi * dim / _maxPdfImageDimension;
        final raster = await Printing.raster(
          bytes,
          pages: [pageIndex],
          dpi: dpi,
        ).first;
        return await raster.toPng();
      } catch (e) {
        lastErr = e;
      }
    }
    throw StateError('PDF render failed: $lastErr');
  }

  /// Smart PDF transparency: monochrome naksha scans get neon yellow ink on
  /// clear background; color maps keep their original colors on clear paper.
  Future<Uint8List> _processPdfTransparency(Uint8List png) async {
    final codec = await ui.instantiateImageCodec(png);
    final frame = await codec.getNextFrame();
    final source = frame.image;
    try {
      final data = await source.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) return png;
      final raw = Uint8List.fromList(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
      final processed = await Isolate.run(() {
        final pixels = raw;
        var sampled = 0;
        var saturated = 0;
        for (var i = 0; i < pixels.length; i += 4 * 17) {
          final r = pixels[i];
          final g = pixels[i + 1];
          final b = pixels[i + 2];
          final maxC = math.max(r, math.max(g, b));
          final minC = math.min(r, math.min(g, b));
          if (maxC - minC > 45 && maxC < 245) saturated++;
          sampled++;
        }
        final isColorMap = sampled > 0 && (saturated / sampled) > 0.12;
        if (isColorMap) {
          for (var i = 0; i < pixels.length; i += 4) {
            final lum =
                (pixels[i] * 299 + pixels[i + 1] * 587 + pixels[i + 2] * 114) ~/
                    1000;
            if (lum > 240) {
              pixels[i + 3] = 0;
            }
          }
        } else {
          // Classic cadastral B&W scan -> crisp high-contrast neon yellow ink.
          for (var i = 0; i < pixels.length; i += 4) {
            final lum =
                (pixels[i] * 299 + pixels[i + 1] * 587 + pixels[i + 2] * 114) ~/
                    1000;
            final ink = 255 - lum;
            pixels[i] = 255;
            pixels[i + 1] = 238;
            pixels[i + 2] = 60;
            pixels[i + 3] = ink < 20 ? 0 : (pixels[i + 3] * ink ~/ 255);
          }
        }
        return pixels;
      });
      final decoded = Completer<ui.Image>();
      ui.decodeImageFromPixels(
        processed,
        source.width,
        source.height,
        ui.PixelFormat.rgba8888,
        decoded.complete,
        rowBytes: source.width * 4,
      );
      final img = await decoded.future;
      try {
        final enc = await img.toByteData(format: ui.ImageByteFormat.png);
        return enc == null
            ? png
            : enc.buffer.asUint8List(enc.offsetInBytes, enc.lengthInBytes);
      } finally {
        img.dispose();
      }
    } finally {
      source.dispose();
      codec.dispose();
    }
  }

  Future<double> _imageAspectRatio(ImageProvider provider) {
    final c = Completer<double>();
    final stream = provider.resolve(const ImageConfiguration());
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        stream.removeListener(listener);
        final h = info.image.height.toDouble();
        c.complete(h > 0 ? info.image.width.toDouble() / h : 1.0);
      },
      onError: (e, st) {
        stream.removeListener(listener);
        c.completeError(e, st);
      },
    );
    stream.addListener(listener);
    return c.future;
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: SurveyTheme.cyanSoft,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.layers, color: SurveyTheme.cyan, size: 20),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Import Map / CAD Layer',
                        style: TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w800,
                          color: SurveyTheme.textPrimary,
                        ),
                      ),
                      Text(
                        'Smart auto-detect: Georef maps open directly; plans launch 2-Point Align',
                        style: TextStyle(
                          fontSize: 11,
                          color: SurveyTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close, color: SurveyTheme.textSecondary),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const SizedBox(height: 10),
            _tile(
              context,
              icon: Icons.file_open,
              color: SurveyTheme.cyan,
              title: 'Any Supported File (Auto-Detect)',
              subtitle: '.pdf · .dxf · .dwg · .kml · .kmz · .geojson · .mbtiles · .jpg · .png',
              exts: _supportedExts,
              label: 'Map / CAD',
              highlight: true,
            ),
            const SizedBox(height: 4),
            _tile(
              context,
              icon: Icons.architecture,
              color: SurveyTheme.floatAmber,
              title: 'AutoCAD DXF / DWG',
              subtitle: 'UTM 45N, WGS84, or Local (auto 2-Point Georef)',
              exts: const {'dxf', 'dwg'},
              label: 'CAD',
            ),
            _tile(
              context,
              icon: Icons.polyline,
              color: SurveyTheme.fixedGreen,
              title: 'KML / KMZ & GeoJSON',
              subtitle: 'Zero-lag streaming multi-LOD cadastral engine',
              exts: const {'kml', 'kmz', 'geojson', 'json'},
              label: 'Vector',
            ),
            _tile(
              context,
              icon: Icons.picture_as_pdf,
              color: SurveyTheme.alertRed,
              title: 'PDF / Image Plan',
              subtitle: 'Auto GeoPDF or instant 2-Point Georeference',
              exts: const {'pdf', 'jpg', 'jpeg', 'png'},
              label: 'PDF/Image',
            ),
            _tile(
              context,
              icon: Icons.grid_on,
              color: SurveyTheme.blueAccent,
              title: 'Offline MBTiles',
              subtitle: 'SQLite raster map tiles (auto-zoom to bounds)',
              exts: const {'mbtiles'},
              label: 'MBTiles',
            ),
          ],
        ),
      ),
    );
  }

  Widget _tile(
    BuildContext ctx, {
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
    required Set<String> exts,
    required String label,
    bool highlight = false,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 7),
      decoration: BoxDecoration(
        color: highlight ? color.withOpacity(0.10) : SurveyTheme.surfaceCard,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(
          color: highlight ? color.withOpacity(0.50) : SurveyTheme.border,
        ),
      ),
      child: ListTile(
        dense: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
        leading: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: color.withOpacity(0.16),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, color: color, size: 20),
        ),
        title: Text(
          title,
          style: const TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 13.5,
            color: SurveyTheme.textPrimary,
          ),
        ),
        subtitle: Text(
          subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 11, color: SurveyTheme.textSecondary),
        ),
        trailing: Icon(Icons.chevron_right, color: color.withOpacity(0.8)),
        onTap: () => _pickAndImport(ctx, exts, label),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Interactive 2-Point Georeferencing Tool (Opacity Slider + 15 ft Snap)
// ---------------------------------------------------------------------------

class _InteractiveGeorefPage extends StatefulWidget {
  const _InteractiveGeorefPage({
    required this.layer,
    required this.savedPoints,
    required this.savedNames,
    required this.existingLayers,
    required this.initialCenter,
    this.rover,
  });

  final MapLayer layer;
  final List<LatLng> savedPoints;
  final List<String> savedNames;
  final List<MapLayer> existingLayers;
  final LatLng initialCenter;
  final LatLng? rover;

  @override
  State<_InteractiveGeorefPage> createState() => _InteractiveGeorefPageState();
}

class _InteractiveGeorefPageState extends State<_InteractiveGeorefPage> {
  static const double _snapMeters15Ft = 15.0 * 0.3048; // 4.572 m exact

  final TransformationController _sourceCtrl = TransformationController();
  final MapController _mapCtrl = MapController();
  final GlobalKey _sourceKey = GlobalKey();
  final List<DxfControlPair> _pairs = [];

  int _tab = 0; // 0 = Pick on Plan, 1 = Align on Satellite
  Offset? _pendingSource;
  Offset? _sourceSnapNorm;
  bool _snapEnabled = true;
  double _overlayOpacity = 0.72;
  double _extraRotationDeg = 0.0;
  LatLng _center = const LatLng(25.99, 86.46);
  double _zoom = 17.5;
  String? _snapBadge;
  String? _error;

  bool get _isLocalVector => widget.layer.isLocalDxf && widget.layer.compactDataset != null;

  double get _sourceAspect {
    if (_isLocalVector) {
      final b = widget.layer.compactDataset!.localBounds;
      if (b.width > 0 && b.height > 0) {
        final r = b.width / b.height;
        if (r.isFinite && r > 0) return r;
      }
      return 1.0;
    }
    return widget.layer.imageAspectRatio > 0 ? widget.layer.imageAspectRatio : 1.0;
  }

  Rect get _vectorBounds =>
      _isLocalVector ? widget.layer.compactDataset!.localBounds : const Rect.fromLTWH(0, 0, 1, 1);

  @override
  void initState() {
    super.initState();
    _center = widget.rover ?? widget.initialCenter;
    _overlayOpacity = widget.layer.opacity.clamp(0.15, 1.0);
  }

  @override
  void dispose() {
    _sourceCtrl.dispose();
    super.dispose();
  }

  Offset _normToSource(Offset n) {
    if (_isLocalVector) {
      final b = _vectorBounds;
      return Offset(b.left + n.dx * b.width, b.bottom - n.dy * b.height);
    }
    return Offset(n.dx * _sourceAspect, -n.dy);
  }

  Offset _sourceToNorm(Offset s) {
    if (_isLocalVector) {
      final b = _vectorBounds;
      return Offset(
        b.width == 0 ? 0.5 : (s.dx - b.left) / b.width,
        b.height == 0 ? 0.5 : (b.bottom - s.dy) / b.height,
      );
    }
    return Offset(s.dx / _sourceAspect, -s.dy);
  }

  void _handleSourceTap(TapUpDetails details) {
    final rb = _sourceKey.currentContext?.findRenderObject();
    if (rb is! RenderBox || !rb.hasSize) return;
    final boxW = rb.size.width;
    final boxH = rb.size.height;
    var drawW = boxW;
    var drawH = drawW / _sourceAspect;
    if (drawH > boxH) {
      drawH = boxH;
      drawW = drawH * _sourceAspect;
    }
    final ox = (boxW - drawW) * 0.5;
    final oy = (boxH - drawH) * 0.5;
    final local = details.localPosition;
    final nx = ((local.dx - ox) / drawW).clamp(0.0, 1.0);
    final ny = ((local.dy - oy) / drawH).clamp(0.0, 1.0);
    var srcPt = _normToSource(Offset(nx, ny));
    Offset? snapNorm;

    if (_snapEnabled && _isLocalVector) {
      final b = _vectorBounds;
      final scale = _sourceCtrl.value.getMaxScaleOnAxis().clamp(0.1, 10000.0);
      final tolX = 24.0 * b.width / (drawW * scale);
      final tolY = 24.0 * b.height / (drawH * scale);
      final snapped = widget.layer.compactDataset!.findNearestLocalVertex(srcPt, tolX, tolY);
      if (snapped != null) {
        srcPt = snapped;
        snapNorm = _sourceToNorm(snapped);
      }
    }

    setState(() {
      _pendingSource = srcPt;
      _sourceSnapNorm = snapNorm;
      _error = null;
      _tab = 1; // Auto-advance smoothly to Satellite Map to pick matching target!
    });
  }

  ({LatLng point, String? label}) _snapTargetOnSatellite(LatLng raw) {
    if (!_snapEnabled) return (point: raw, label: null);
    var best = raw;
    var bestD = _snapMeters15Ft;
    String? label;

    void consider(LatLng c, String lbl) {
      final d = SurveyUnits.haversineMeters(
        raw.latitude,
        raw.longitude,
        c.latitude,
        c.longitude,
      );
      if (d <= bestD) {
        bestD = d;
        best = c;
        label = lbl;
      }
    }

    for (var i = 0; i < widget.savedPoints.length; i++) {
      final nm = i < widget.savedNames.length ? widget.savedNames[i] : 'P${i + 1}';
      consider(widget.savedPoints[i], nm);
    }
    if (widget.rover != null) {
      consider(widget.rover!, 'ROVER');
    }
    for (final l in widget.existingLayers) {
      if (!l.visible || l.compactDataset == null || l.compactDataset!.isLocal) continue;
      final hits = l.compactDataset!.findNearestVertices(
        raw,
        1,
        maxMeters: _snapMeters15Ft,
      );
      if (hits.isNotEmpty) consider(hits.first, 'CORNER');
    }
    return (point: best, label: label);
  }

  void _handleSatelliteTap(LatLng tapPoint) {
    final pending = _pendingSource;
    if (pending == null) {
      setState(() => _error = 'First pick a corner on the "Plan Source" tab.');
      return;
    }
    if (_pairs.length >= 10) {
      setState(() => _error = 'Maximum 10 control pairs reached.');
      return;
    }
    final snapped = _snapTargetOnSatellite(tapPoint);
    setState(() {
      _pairs.add(DxfControlPair(source: pending, target: snapped.point));
      _pendingSource = null;
      _sourceSnapNorm = null;
      _snapBadge = snapped.label;
      _error = null;
      if (_pairs.length < 2) _tab = 0; // Prompt user straight back for Point #2!
    });
  }

  Future<void> _enterTargetManually() async {
    final pending = _pendingSource;
    if (pending == null) {
      setState(() => _error = 'Pick a corner on "Plan Source" first.');
      return;
    }
    final eCtrl = TextEditingController();
    final nCtrl = TextEditingController();
    final latCtrl = TextEditingController();
    final lonCtrl = TextEditingController();
    var useUtm = true;
    String err = '';

    final chosen = await showDialog<LatLng>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text('Target #${_pairs.length + 1} (UTM 45N / WGS84)'),
          content: SizedBox(
            width: 360,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: true, label: Text('UTM 45N')),
                      ButtonSegment(value: false, label: Text('Lat / Lon')),
                    ],
                    selected: {useUtm},
                    onSelectionChanged: (s) => setDlg(() {
                      useUtm = s.first;
                      err = '';
                    }),
                  ),
                  const SizedBox(height: 12),
                  if (useUtm) ...[
                    TextField(
                      controller: eCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(labelText: 'Easting (m)'),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: nCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(labelText: 'Northing (m)'),
                    ),
                  ] else ...[
                    TextField(
                      controller: latCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                        signed: true,
                      ),
                      decoration: const InputDecoration(labelText: 'Latitude'),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: lonCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                        signed: true,
                      ),
                      decoration: const InputDecoration(labelText: 'Longitude'),
                    ),
                  ],
                  if (widget.savedPoints.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    const Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Saved GNSS Points',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: SurveyTheme.textSecondary,
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    SizedBox(
                      height: 140,
                      child: ListView.builder(
                        itemCount: widget.savedPoints.length,
                        itemBuilder: (_, idx) {
                          final pt = widget.savedPoints[idx];
                          final nm = idx < widget.savedNames.length
                              ? widget.savedNames[idx]
                              : 'P${idx + 1}';
                          return ListTile(
                            dense: true,
                            leading: const Icon(
                              Icons.gps_fixed,
                              size: 16,
                              color: SurveyTheme.cyan,
                            ),
                            title: Text(nm),
                            subtitle: Text(
                              '${pt.latitude.toStringAsFixed(6)}, ${pt.longitude.toStringAsFixed(6)}',
                              style: const TextStyle(fontSize: 11),
                            ),
                            onTap: () => Navigator.pop(ctx, pt),
                          );
                        },
                      ),
                    ),
                  ],
                  if (err.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        err,
                        style: const TextStyle(color: SurveyTheme.alertRed, fontSize: 12),
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (useUtm) {
                  final e = double.tryParse(eCtrl.text.trim());
                  final n = double.tryParse(nCtrl.text.trim());
                  if (e == null ||
                      n == null ||
                      e < 100000 ||
                      e > 900000 ||
                      n < 0 ||
                      n > 10000000) {
                    setDlg(() => err = 'Invalid UTM Zone 45N coordinates.');
                    return;
                  }
                  Navigator.pop(ctx, utmToLatLng(e, n, 45, true));
                } else {
                  final lat = double.tryParse(latCtrl.text.trim());
                  final lon = double.tryParse(lonCtrl.text.trim());
                  if (lat == null ||
                      lon == null ||
                      lat.abs() > 90 ||
                      lon.abs() > 180) {
                    setDlg(() => err = 'Invalid WGS84 Lat/Lon values.');
                    return;
                  }
                  Navigator.pop(ctx, LatLng(lat, lon));
                }
              },
              child: const Text('Use Point'),
            ),
          ],
        ),
      ),
    );
    eCtrl.dispose();
    nCtrl.dispose();
    latCtrl.dispose();
    lonCtrl.dispose();

    if (chosen == null || !mounted) return;
    setState(() {
      _pairs.add(DxfControlPair(source: pending, target: chosen));
      _pendingSource = null;
      _sourceSnapNorm = null;
      _error = null;
      if (_pairs.length < 2) _tab = 0;
    });
  }

  void _apply() {
    final fit = _fitSimilarityTransform(_pairs);
    if (fit == null) {
      setState(() => _error = 'Need at least 2 distinct control pairs.');
      return;
    }
    final extraRad = _extraRotationDeg * math.pi / 180.0;
    LatLng xform(Offset s) => fit.transform(s, extraRotationRad: extraRad);

    try {
      if (_isLocalVector) {
        final ds = widget.layer.compactDataset!.transformToGeographic(xform);
        widget.layer
          ..compactDataset = ds
          ..isLocalDxf = false
          ..dxfGeoreferenced = true
          ..coordSystem = 'GEOREF'
          ..opacity = _overlayOpacity
          ..extent = ds.geoBounds;
      } else {
        final tl = xform(const Offset(0, 0));
        final bl = xform(const Offset(0, -1));
        final br = xform(Offset(_sourceAspect, -1));
        final tr = xform(Offset(_sourceAspect, 0));
        final bounds = LatLngBounds.fromPoints([tl, bl, br, tr]);
        widget.layer
          ..imageTopLeft = tl
          ..imageBottomLeft = bl
          ..imageBottomRight = br
          ..imageBounds = bounds
          ..extent = bounds
          ..opacity = _overlayOpacity;
      }
      widget.layer.dxfControlPairs
        ..clear()
        ..addAll(_pairs);
      Navigator.of(context).pop(true);
    } catch (e) {
      setState(() => _error = 'Could not apply georeference: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final fit = _pairs.length >= 2 ? _fitSimilarityTransform(_pairs) : null;
    final extraRad = _extraRotationDeg * math.pi / 180.0;
    final canApply = fit != null;

    return Scaffold(
      backgroundColor: SurveyTheme.bg,
      appBar: AppBar(
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '2-Point Georeference',
              style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800),
            ),
            Text(
              widget.layer.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11,
                color: SurveyTheme.textSecondary,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: _snapEnabled ? '15 ft Snap ON' : '15 ft Snap OFF',
            icon: Icon(
              Icons.attractions,
              color: _snapEnabled
                  ? SurveyTheme.floatAmber
                  : SurveyTheme.textMuted,
            ),
            onPressed: () => setState(() => _snapEnabled = !_snapEnabled),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          // Mode switcher + pair status bar
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            color: SurveyTheme.bgElevated,
            child: Row(
              children: [
                Expanded(
                  child: SegmentedButton<int>(
                    segments: [
                      ButtonSegment(
                        value: 0,
                        icon: const Icon(Icons.crop_free, size: 16),
                        label: Text(
                          '1. Plan (${_pairs.length})',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                      ButtonSegment(
                        value: 1,
                        icon: const Icon(Icons.satellite_alt, size: 16),
                        label: Text(
                          _pendingSource != null ? '2. Tap Target!' : '2. Satellite',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                    selected: {_tab},
                    onSelectionChanged: (s) => setState(() => _tab = s.first),
                  ),
                ),
              ],
            ),
          ),
          // Instruction banner
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            color: _pendingSource != null
                ? SurveyTheme.cyan.withOpacity(0.14)
                : SurveyTheme.surface,
            child: Row(
              children: [
                Icon(
                  _tab == 0
                      ? Icons.touch_app
                      : (_pendingSource != null ? Icons.gps_fixed : Icons.layers),
                  size: 15,
                  color: _pendingSource != null
                      ? SurveyTheme.cyan
                      : SurveyTheme.floatAmber,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _error ??
                        (_tab == 0
                            ? 'Tap corner #${_pairs.length + 1} on the plan (pinch to zoom)'
                            : _pendingSource != null
                                ? 'Tap matching point #${_pairs.length + 1} on Satellite (15 ft snap ${_snapEnabled ? "ON" : "OFF"})'
                                : canApply
                                    ? 'Preview aligned! Adjust opacity/rotation & Apply'
                                    : 'Add ${2 - _pairs.length} more pair(s) from the Plan tab'),
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: _error != null
                          ? SurveyTheme.alertRed
                          : SurveyTheme.textPrimary,
                    ),
                  ),
                ),
                if (_tab == 1 && _pendingSource != null)
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: _enterTargetManually,
                    icon: const Icon(Icons.edit_location_alt, size: 15),
                    label: const Text('UTM/GPS', style: TextStyle(fontSize: 11)),
                  ),
              ],
            ),
          ),
          // Main viewport
          Expanded(
            child: IndexedStack(
              index: _tab,
              children: [
                _buildSourcePlanView(),
                _buildSatelliteAlignView(fit, extraRad),
              ],
            ),
          ),
          // Bottom control deck (opacity slider + rotation + pairs + apply)
          Container(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
            decoration: const BoxDecoration(
              color: SurveyTheme.bgElevated,
              border: Border(top: BorderSide(color: SurveyTheme.border)),
            ),
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.opacity, size: 16, color: SurveyTheme.cyan),
                      const SizedBox(width: 6),
                      Text(
                        'Opacity ${(_overlayOpacity * 100).round()}%',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Expanded(
                        child: Slider(
                          value: _overlayOpacity,
                          min: 0.10,
                          max: 1.0,
                          onChanged: (v) => setState(() => _overlayOpacity = v),
                        ),
                      ),
                    ],
                  ),
                  if (fit != null)
                    Row(
                      children: [
                        const Icon(
                          Icons.rotate_right,
                          size: 16,
                          color: SurveyTheme.floatAmber,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'Rot ${_extraRotationDeg.toStringAsFixed(1)}°',
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Expanded(
                          child: Slider(
                            value: _extraRotationDeg,
                            min: -45.0,
                            max: 45.0,
                            onChanged: (v) =>
                                setState(() => _extraRotationDeg = v),
                          ),
                        ),
                        if (_extraRotationDeg.abs() > 0.05)
                          TextButton(
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 6),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () =>
                                setState(() => _extraRotationDeg = 0.0),
                            child: const Text('0°', style: TextStyle(fontSize: 11)),
                          ),
                      ],
                    ),
                  if (_pairs.isNotEmpty)
                    SizedBox(
                      height: 30,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: [
                          for (var i = 0; i < _pairs.length; i++)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: InputChip(
                                visualDensity: VisualDensity.compact,
                                label: Text(
                                  'P${i + 1}',
                                  style: const TextStyle(fontSize: 11),
                                ),
                                deleteIcon: const Icon(Icons.close, size: 14),
                                onDeleted: () => setState(() {
                                  _pairs.removeAt(i);
                                  _error = null;
                                }),
                              ),
                            ),
                          if (fit != null)
                            Center(
                              child: Text(
                                '  RMS: ${(fit.rmsErrorMeters * 3.280839895).toStringAsFixed(2)} ft',
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: SurveyTheme.fixedGreen,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      OutlinedButton(
                        onPressed: () => Navigator.of(context).pop(false),
                        child: const Text('Cancel'),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: canApply ? _apply : null,
                          icon: const Icon(Icons.check_circle, size: 18),
                          label: Text(
                            canApply
                                ? 'Apply & View on Map'
                                : 'Pick ${2 - _pairs.length} Point${2 - _pairs.length == 1 ? "" : "s"}',
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSourcePlanView() {
    return Stack(
      children: [
        Container(
          color: const Color(0xFF0A1019),
          child: InteractiveViewer(
            transformationController: _sourceCtrl,
            minScale: 0.5,
            maxScale: 30.0,
            child: GestureDetector(
              onTapUp: _handleSourceTap,
              child: Center(
                child: AspectRatio(
                  key: _sourceKey,
                  aspectRatio: _sourceAspect,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (_isLocalVector)
                        CustomPaint(
                          painter: CompactLocalPreviewPainter(
                            dataset: widget.layer.compactDataset!,
                            highlightSource: _pendingSource,
                            controlPoints: [
                              for (final p in _pairs) p.source,
                            ],
                          ),
                        )
                      else if (widget.layer.image != null)
                        Image(
                          image: widget.layer.image!,
                          fit: BoxFit.fill,
                          filterQuality: FilterQuality.medium,
                        ),
                      if (!_isLocalVector)
                        CustomPaint(
                          painter: _ImageGeorefPinPainter(
                            pins: [
                              for (final p in _pairs) _sourceToNorm(p.source),
                            ],
                            pendingNorm: _pendingSource == null
                                ? null
                                : (_sourceSnapNorm ??
                                    _sourceToNorm(_pendingSource!)),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          right: 12,
          bottom: 12,
          child: Column(
            children: [
              _miniRoundBtn(Icons.add, () => _zoomSource(1.6)),
              const SizedBox(height: 6),
              _miniRoundBtn(Icons.remove, () => _zoomSource(1 / 1.6)),
              const SizedBox(height: 6),
              _miniRoundBtn(
                Icons.refresh,
                () => _sourceCtrl.value = Matrix4.identity(),
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _zoomSource(double factor) {
    final s = _sourceCtrl.value.getMaxScaleOnAxis();
    final target = (s * factor).clamp(0.5, 30.0);
    final rb = _sourceKey.currentContext?.findRenderObject();
    if (rb is! RenderBox || !rb.hasSize) return;
    final c = rb.size.center(Offset.zero);
    final ratio = target / s;
    final m = Matrix4.identity()
      ..translate(c.dx, c.dy)
      ..scale(ratio)
      ..translate(-c.dx, -c.dy);
    _sourceCtrl.value = m..multiply(_sourceCtrl.value);
  }

  Widget _buildSatelliteAlignView(_SimilarityFit? fit, double extraRad) {
    final previewWidgets = <Widget>[];
    if (fit != null) {
      if (_isLocalVector) {
        final ds = widget.layer.compactDataset!;
        final tier = ds.lod1.vertexCount > 4000 ? ds.lod2 : ds.lod1;
        final previewLines = <Polyline>[];
        for (var i = 0; i < tier.lineCount && previewLines.length < 3000; i++) {
          final s = tier.lineStarts[i];
          final e = tier.lineStarts[i + 1];
          if (e - s < 2) continue;
          previewLines.add(
            Polyline(
              points: [
                for (var v = s; v < e; v++)
                  fit.transform(
                    Offset(tier.vertices[v * 2], tier.vertices[v * 2 + 1]),
                    extraRotationRad: extraRad,
                  ),
              ],
              color: SurveyTheme.floatAmber.withOpacity(_overlayOpacity),
              strokeWidth: 1.5,
            ),
          );
        }
        if (previewLines.isNotEmpty) {
          previewWidgets.add(PolylineLayer(polylines: previewLines));
        }
      } else if (widget.layer.image != null) {
        previewWidgets.add(
          OverlayImageLayer(
            overlayImages: [
              RotatedOverlayImage(
                topLeftCorner: fit.transform(
                  const Offset(0, 0),
                  extraRotationRad: extraRad,
                ),
                bottomLeftCorner: fit.transform(
                  const Offset(0, -1),
                  extraRotationRad: extraRad,
                ),
                bottomRightCorner: fit.transform(
                  Offset(_sourceAspect, -1),
                  extraRotationRad: extraRad,
                ),
                imageProvider: widget.layer.image!,
                opacity: _overlayOpacity,
                gaplessPlayback: true,
                filterQuality: FilterQuality.low,
              ),
            ],
          ),
        );
      }
    }

    return Stack(
      children: [
        FlutterMap(
          mapController: _mapCtrl,
          options: MapOptions(
            initialCenter: _center,
            initialZoom: _zoom,
            minZoom: 2,
            maxZoom: 24,
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
            ),
            onPositionChanged: (cam, _) {
              _center = cam.center;
              _zoom = cam.zoom;
            },
            onTap: (_, pt) => _handleSatelliteTap(pt),
          ),
          children: [
            TileLayer(
              urlTemplate: 'https://mt1.google.com/vt/lyrs=y&x={x}&y={y}&z={z}',
              userAgentPackageName: 'com.mfplus.survey',
              maxNativeZoom: 20,
              maxZoom: 24,
            ),
            ...previewWidgets,
            if (widget.savedPoints.isNotEmpty)
              CircleLayer(
                circles: [
                  for (final p in widget.savedPoints)
                    CircleMarker(
                      point: p,
                      radius: 5,
                      color: SurveyTheme.floatAmber,
                      borderColor: Colors.black,
                      borderStrokeWidth: 1.5,
                    ),
                ],
              ),
            if (widget.rover != null)
              CircleLayer(
                circles: [
                  CircleMarker(
                    point: widget.rover!,
                    radius: 6,
                    color: SurveyTheme.fixedGreen,
                    borderColor: Colors.white,
                    borderStrokeWidth: 2,
                  ),
                ],
              ),
            if (_pairs.isNotEmpty)
              MarkerLayer(
                markers: [
                  for (var i = 0; i < _pairs.length; i++)
                    Marker(
                      point: _pairs[i].target,
                      width: 28,
                      height: 28,
                      child: Container(
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: SurveyTheme.cyan,
                          border: Border.all(color: Colors.black, width: 2),
                        ),
                        child: Text(
                          '${i + 1}',
                          style: const TextStyle(
                            color: Colors.black,
                            fontSize: 11,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
          ],
        ),
        const IgnorePointer(
          child: Center(
            child: CustomPaint(
              size: Size(34, 34),
              painter: _ReticlePainter(),
            ),
          ),
        ),
        if (_snapBadge != null)
          Positioned(
            top: 10,
            left: 10,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: SurveyTheme.glassPanel(
                borderColor: SurveyTheme.floatAmber,
                radius: 20,
              ),
              child: Text(
                'Snapped to $_snapBadge (15 ft)',
                style: const TextStyle(
                  fontSize: 11,
                  color: SurveyTheme.floatAmber,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        Positioned(
          right: 12,
          bottom: 12,
          child: Column(
            children: [
              if (widget.rover != null) ...[
                _miniRoundBtn(Icons.my_location, () {
                  _mapCtrl.move(widget.rover!, _zoom);
                }),
                const SizedBox(height: 6),
              ],
              _miniRoundBtn(
                Icons.add,
                () => _mapCtrl.move(_center, (_zoom + 1).clamp(2, 24)),
              ),
              const SizedBox(height: 6),
              _miniRoundBtn(
                Icons.remove,
                () => _mapCtrl.move(_center, (_zoom - 1).clamp(2, 24)),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _miniRoundBtn(IconData icon, VoidCallback onTap) => Material(
        color: SurveyTheme.surfaceGlass,
        shape: const CircleBorder(
          side: BorderSide(color: SurveyTheme.borderStrong),
        ),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Icon(icon, size: 19, color: SurveyTheme.textPrimary),
          ),
        ),
      );
}

class _ImageGeorefPinPainter extends CustomPainter {
  const _ImageGeorefPinPainter({required this.pins, this.pendingNorm});

  final List<Offset> pins;
  final Offset? pendingNorm;

  @override
  void paint(Canvas canvas, Size size) {
    for (var i = 0; i < pins.length; i++) {
      final pt = Offset(pins[i].dx * size.width, pins[i].dy * size.height);
      canvas.drawCircle(pt, 10, Paint()..color = SurveyTheme.cyan);
      canvas.drawCircle(
        pt,
        10,
        Paint()
          ..color = Colors.black
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
      final tp = TextPainter(
        text: TextSpan(
          text: '${i + 1}',
          style: const TextStyle(
            color: Colors.black,
            fontSize: 10.5,
            fontWeight: FontWeight.w900,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(pt.dx - tp.width / 2, pt.dy - tp.height / 2));
    }
    if (pendingNorm != null) {
      final p = Offset(
        pendingNorm!.dx * size.width,
        pendingNorm!.dy * size.height,
      );
      canvas.drawCircle(
        p,
        12,
        Paint()
          ..color = SurveyTheme.floatAmber
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ImageGeorefPinPainter old) =>
      old.pins.length != pins.length || old.pendingNorm != pendingNorm;
}

class _ReticlePainter extends CustomPainter {
  const _ReticlePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final p = Paint()
      ..color = SurveyTheme.cyan.withOpacity(0.85)
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke;
    canvas.drawCircle(c, 8, p);
    canvas.drawLine(Offset(c.dx - 15, c.dy), Offset(c.dx - 4, c.dy), p);
    canvas.drawLine(Offset(c.dx + 4, c.dy), Offset(c.dx + 15, c.dy), p);
    canvas.drawLine(Offset(c.dx, c.dy - 15), Offset(c.dx, c.dy - 4), p);
    canvas.drawLine(Offset(c.dx, c.dy + 4), Offset(c.dx, c.dy + 15), p);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// ---------------------------------------------------------------------------
// Flagship Survey Map Page
// ---------------------------------------------------------------------------

class MapPage extends StatefulWidget {
  const MapPage({
    super.key,
    required this.fix,
    required this.statusColor,
    required this.projectLocked,
    required this.lowPowerMode,
    required this.savedPoints,
    required this.savedNames,
    required this.trackPoints,
    required this.layers,
    required this.initialTool,
    required this.toolNonce,
    required this.initialStakeoutIndex,
    required this.customStakeoutTarget,
    required this.customStakeoutLabel,
    required this.onRecordPoint,
    required this.onOpenBhuMeter,
    required this.onOpenPointsTab,
    required this.onAddManualPoint,
    this.onAddManualPointWithRemarks,
    required this.onMovePoint,
    required this.onDeletePoint,
    required this.onSpeak,
    required this.onGeometrySaved,
  });

  final GnssFix fix;
  final Color statusColor;
  final bool projectLocked;
  final bool lowPowerMode;
  final List<LatLng> savedPoints;
  final List<String> savedNames;
  final List<LatLng> trackPoints;
  final LayerManager layers;
  final String initialTool;
  final int toolNonce;
  final int? initialStakeoutIndex;
  final LatLng? customStakeoutTarget;
  final String? customStakeoutLabel;
  final VoidCallback onRecordPoint;
  final VoidCallback onOpenBhuMeter;
  final VoidCallback onOpenPointsTab;
  final void Function(String name, double lat, double lon) onAddManualPoint;
  final void Function(String name, double lat, double lon, String remarks)?
      onAddManualPointWithRemarks;
  final void Function(int idx, double lat, double lon) onMovePoint;
  final void Function(int idx) onDeletePoint;
  final void Function(String text) onSpeak;
  final void Function(MapLayer layer) onGeometrySaved;

  @override
  State<MapPage> createState() => MapPageState();
}

class MapPageState extends State<MapPage> {
  static const double _maxMapZoom = 24.0;
  static const double _minMapZoom = 2.0;
  static const double _feetPerMeter = 3.280839895;
  static const double _snap15FtMeters = 15.0 * 0.3048;

  final MapController _map = MapController();
  bool _ready = false;

  double _currentZoom = 18.0;
  double _currentRotation = 0.0;
  LatLng _currentCenter = const LatLng(25.99, 86.46);
  late final ValueNotifier<({LatLng center, double zoom, double rotation})>
      _cameraHud;

  bool _followGps = true;
  bool _menuExpanded = false;
  bool _snapEnabled = true;
  bool _showUtmCoord = true;
  bool _addingPoint = false;
  bool _pickingMovePoint = false;
  bool _pickingDeletePoint = false;
  int? _movingPointIdx;

  // Rubber-Band state (strictly live distance lines in feet, max 5, zero fill)
  // mode: 0 = Random, 1 = Recorded Pt 15ft, 2 = File Pt 15ft, 3 = Auto 5 Nearest
  int _rubberMode = 0;
  LatLng? _rubberSnapRing;

  // Plot area (Dismil / Katha)
  List<LatLng> _plotRing = const [];
  double _plotSqM = 0.0;

  // Distance / Area / Feature recording
  final List<LatLng> _measurePts = [];
  String? _drawingFeatureName;
  String _drawingFeatureRemarks = '';
  bool _drawingFeatureIsPolygon = false;

  // Search highlight
  LatLng? _searchHighlight;
  Timer? _searchTimer;

  // Stakeout
  late String _tool; // '', 'rubber', 'dist', 'area', 'plot', 'stakeout'
  int? _stakeIdx;
  LatLng? _cogoTarget;
  String? _cogoLabel;
  DateTime _lastStakeBeep = DateTime.fromMillisecondsSinceEpoch(0);

  int _lastFocusNonce = 0;

  @override
  void initState() {
    super.initState();
    _tool = widget.initialTool;
    _stakeIdx = widget.initialStakeoutIndex;
    _cogoTarget = widget.customStakeoutTarget;
    _cogoLabel = widget.customStakeoutLabel;
    _lastFocusNonce = widget.layers.focusNonce;
    if (widget.fix.lat != null && widget.fix.lon != null) {
      _currentCenter = LatLng(widget.fix.lat!, widget.fix.lon!);
    }
    _cameraHud = ValueNotifier((
      center: _currentCenter,
      zoom: _currentZoom,
      rotation: _currentRotation,
    ));
    widget.layers.addListener(_onLayersUpdated);
  }

  @override
  void didUpdateWidget(covariant MapPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.layers, widget.layers)) {
      oldWidget.layers.removeListener(_onLayersUpdated);
      widget.layers.addListener(_onLayersUpdated);
    }

    if (widget.toolNonce != oldWidget.toolNonce ||
        widget.initialTool != oldWidget.initialTool) {
      final wantRubber =
          widget.initialTool == 'rubber' && widget.toolNonce != oldWidget.toolNonce;
      _tool = wantRubber ? '' : widget.initialTool;
      _stakeIdx = widget.initialStakeoutIndex;
      _cogoTarget = widget.customStakeoutTarget;
      _cogoLabel = widget.customStakeoutLabel;
      _movingPointIdx = null;
      _pickingMovePoint = false;
      _pickingDeletePoint = false;
      _addingPoint = false;
      _rubberSnapRing = null;
      if (_tool == 'area' || _tool == 'dist') _measurePts.clear();
      if (wantRubber) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_chooseRubberBandMode());
        });
      }
    } else if (widget.initialStakeoutIndex != oldWidget.initialStakeoutIndex ||
        widget.customStakeoutTarget != oldWidget.customStakeoutTarget) {
      _stakeIdx = widget.initialStakeoutIndex;
      _cogoTarget = widget.customStakeoutTarget;
      _cogoLabel = widget.customStakeoutLabel;
    }

    if (widget.projectLocked) {
      _movingPointIdx = null;
      _pickingMovePoint = false;
      _pickingDeletePoint = false;
      _addingPoint = false;
    }

    // Stakeout proximity voice alert
    final rover = _roverLatLng;
    final target = _stakeTarget;
    if (_tool == 'stakeout' && rover != null && target != null) {
      final d = SurveyUnits.haversineMeters(
        rover.latitude,
        rover.longitude,
        target.latitude,
        target.longitude,
      );
      if (d <= 0.15) {
        final now = DateTime.now();
        if (now.difference(_lastStakeBeep).inSeconds >= 3) {
          _lastStakeBeep = now;
          widget.onSpeak('Target reached');
        }
      }
    }

    if (_ready &&
        _followGps &&
        widget.fix.lat != null &&
        widget.fix.lon != null &&
        (widget.fix.lat != oldWidget.fix.lat ||
            widget.fix.lon != oldWidget.fix.lon)) {
      final p = LatLng(widget.fix.lat!, widget.fix.lon!);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_ready || !_followGps) return;
        _map.move(p, _currentZoom);
        _currentCenter = p;
        _notifyCameraHud();
      });
    }
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    _cameraHud.dispose();
    widget.layers.removeListener(_onLayersUpdated);
    super.dispose();
  }

  void _notifyCameraHud() {
    _cameraHud.value = (
      center: _currentCenter,
      zoom: _currentZoom,
      rotation: _currentRotation,
    );
  }

  void _safeSetState(VoidCallback fn) {
    if (!mounted) return;
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(fn);
      });
    } else {
      setState(fn);
    }
  }

  void _onLayersUpdated() {
    if (_ready &&
        widget.layers.focus != null &&
        widget.layers.focusNonce != _lastFocusNonce) {
      _lastFocusNonce = widget.layers.focusNonce;
      final b = widget.layers.focus!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_ready) return;
        _fitBoundsSafe(b);
      });
    }
    _safeSetState(() {});
  }

  void _fitBoundsSafe(LatLngBounds b) {
    if (!_ready) return;
    _followGps = false;
    final dLat = (b.north - b.south).abs();
    final dLon = (b.east - b.west).abs();
    if (dLat < 1e-7 && dLon < 1e-7) {
      _map.move(b.center, 19.5);
      _currentCenter = b.center;
      _currentZoom = 19.5;
      _notifyCameraHud();
      _safeSetState(() {});
      return;
    }
    _map.fitCamera(
      CameraFit.bounds(
        bounds: b,
        padding: const EdgeInsets.all(42),
        maxZoom: 22.0,
      ),
    );
  }

  LatLng? get _roverLatLng =>
      (widget.fix.lat != null &&
              widget.fix.lon != null &&
              widget.fix.lat!.isFinite &&
              widget.fix.lon!.isFinite)
          ? LatLng(widget.fix.lat!, widget.fix.lon!)
          : null;

  LatLng? get _stakeTarget {
    if (_tool != 'stakeout') return null;
    if (_stakeIdx != null &&
        _stakeIdx! >= 0 &&
        _stakeIdx! < widget.savedPoints.length) {
      return widget.savedPoints[_stakeIdx!];
    }
    return _cogoTarget;
  }

  String get _stakeLabel {
    if (_stakeIdx != null &&
        _stakeIdx! >= 0 &&
        _stakeIdx! < widget.savedNames.length) {
      return widget.savedNames[_stakeIdx!];
    }
    return _cogoLabel ?? 'TARGET';
  }

  void _showMsg(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  void _showLockedWarning() =>
      _showMsg('Project is locked. Unlock it in Project Manager to edit.');

  // ---- Public API called by main.dart ----

  void openCompactLayersDialog() => _showLayersSheet();

  void openImportMenu() {
    if (widget.projectLocked) {
      _showLockedWarning();
      return;
    }
    showImportSheet(
      context,
      widget.layers,
      onNeedsGeoreference: openGeoreferencingForLayer,
      initialImageBounds: _ready ? _map.camera.visibleBounds : null,
    );
  }

  Future<bool> openGeoreferencingForLayer(MapLayer layer) async {
    if (!mounted) return false;
    if (widget.projectLocked) {
      _showLockedWarning();
      return false;
    }
    final result = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        fullscreenDialog: true,
        builder: (_) => _InteractiveGeorefPage(
          layer: layer,
          savedPoints: widget.savedPoints,
          savedNames: widget.savedNames,
          existingLayers: widget.layers.layers,
          initialCenter: _roverLatLng ?? _currentCenter,
          rover: _roverLatLng,
        ),
      ),
    );
    return result == true;
  }

  void activateTool(String tool) {
    _menuExpanded = false;
    _pickingMovePoint = false;
    _pickingDeletePoint = false;
    _addingPoint = false;
    _movingPointIdx = null;
    if (tool == 'rubber') {
      if (_tool == 'rubber') {
        _stopRubberBand();
      } else {
        unawaited(_chooseRubberBandMode());
      }
      return;
    }
    _safeSetState(() {
      _tool = tool;
      _rubberSnapRing = null;
      _plotRing = const [];
      _plotSqM = 0.0;
      _measurePts.clear();
      _drawingFeatureName = null;
      _drawingFeatureRemarks = '';
    });
  }

  void beginFeatureDrawing({
    required String name,
    required String remarks,
    required bool polygon,
  }) {
    if (widget.projectLocked) {
      _showLockedWarning();
      return;
    }
    _safeSetState(() {
      _drawingFeatureName = name;
      _drawingFeatureRemarks = remarks;
      _drawingFeatureIsPolygon = polygon;
      _measurePts.clear();
      _tool = polygon ? 'area' : 'dist';
      _menuExpanded = false;
    });
  }

  void zoomToExtents() => _zoomToFit();

  void focusCoordinate(LatLng point) {
    if (!_ready) return;
    _followGps = false;
    _map.move(point, 19.5);
    _currentCenter = point;
    _currentZoom = 19.5;
    _notifyCameraHud();
    _safeSetState(() => _searchHighlight = point);
    _searchTimer?.cancel();
    _searchTimer = Timer(const Duration(seconds: 5), () {
      _safeSetState(() => _searchHighlight = null);
    });
  }

  void zoomToPoints(List<LatLng> points) {
    if (!_ready || points.isEmpty) return;
    _fitBoundsSafe(LatLngBounds.fromPoints(points));
  }

  void beginMovingPoint(int index) {
    if (widget.projectLocked ||
        index < 0 ||
        index >= widget.savedPoints.length) {
      return;
    }
    _safeSetState(() {
      _movingPointIdx = index;
      _pickingMovePoint = false;
      _pickingDeletePoint = false;
      _addingPoint = false;
      _tool = '';
    });
    _showMsg('Tap new location on map for ${widget.savedNames[index]}');
  }

  // ---- Snapping & Spatial Helpers ----

  int? _nearestSavedIdx(LatLng pt, double maxMeters) {
    int? best;
    var bestD = maxMeters;
    for (var i = 0; i < widget.savedPoints.length; i++) {
      final s = widget.savedPoints[i];
      final d = SurveyUnits.haversineMeters(
        pt.latitude,
        pt.longitude,
        s.latitude,
        s.longitude,
      );
      if (d <= bestD) {
        bestD = d;
        best = i;
      }
    }
    return best;
  }

  LatLng _snapTapPoint(LatLng raw, {int? excludeIdx}) {
    if (!_snapEnabled) return raw;
    LatLng? best;
    var bestD = _snap15FtMeters;
    for (var i = 0; i < widget.savedPoints.length; i++) {
      if (i == excludeIdx) continue;
      final d = SurveyUnits.haversineMeters(
        raw.latitude,
        raw.longitude,
        widget.savedPoints[i].latitude,
        widget.savedPoints[i].longitude,
      );
      if (d < bestD) {
        bestD = d;
        best = widget.savedPoints[i];
      }
    }
    if (best != null) return best;
    final fileHit = _nearestFileVertices(raw, 1, maxMeters: _snap15FtMeters);
    return fileHit.isNotEmpty ? fileHit.first : raw;
  }

  List<LatLng> _nearestFileVertices(
    LatLng from,
    int count, {
    double? maxMeters,
  }) {
    if (count <= 0) return const [];
    final cosLat =
        math.cos(from.latitude * math.pi / 180.0).abs().clamp(0.1, 1.0);
    final limitSq = maxMeters == null ? double.infinity : maxMeters * maxMeters;
    final bestD = <double>[];
    final bestP = <LatLng>[];
    final seen = <int>{};

    void offer(LatLng pt) {
      final qx = (pt.longitude * 1e7).round();
      final qy = (pt.latitude * 1e7).round();
      if (!seen.add((qx * 73856093) ^ (qy * 19349663))) return;
      final dy = (pt.latitude - from.latitude) * 111320.0;
      final dx = (pt.longitude - from.longitude) * 111320.0 * cosLat;
      final d2 = dx * dx + dy * dy;
      if (d2 > limitSq) return;
      if (bestD.length == count && d2 >= bestD.last) return;
      var i = bestD.length;
      bestD.add(d2);
      bestP.add(pt);
      while (i > 0 && bestD[i - 1] > d2) {
        bestD[i] = bestD[i - 1];
        bestP[i] = bestP[i - 1];
        i--;
      }
      bestD[i] = d2;
      bestP[i] = pt;
      if (bestD.length > count) {
        bestD.removeLast();
        bestP.removeLast();
      }
    }

    for (final l in widget.layers.layers) {
      if (!l.visible || l.kind != LayerKind.vector || l.isRecordedFeature) {
        continue;
      }
      final ds = l.compactDataset;
      if (ds != null && !ds.isLocal) {
        for (final pt in ds.findNearestVertices(from, count, maxMeters: maxMeters)) {
          offer(pt);
        }
        continue;
      }
      for (final d in l.dots) {
        offer(d.point);
      }
      for (final line in l.lines) {
        for (final pt in line.points) {
          offer(pt);
        }
      }
      for (final poly in l.polygons) {
        for (final pt in poly.points) {
          offer(pt);
        }
      }
    }
    return bestP;
  }

  double _screenTolMeters(LatLng at, double px) {
    final mpp = 156543.03392 *
        math.cos(at.latitude * math.pi / 180.0).abs().clamp(0.05, 1.0) /
        math.pow(2.0, _currentZoom);
    return (px * mpp).clamp(1.0, 120.0).toDouble();
  }

  // ---- Tap Handling ----

  void _handleMapTap(LatLng tap) {
    if (_addingPoint) {
      _safeSetState(() => _addingPoint = false);
      if (widget.projectLocked) {
        _showLockedWarning();
        return;
      }
      unawaited(_promptAddPoint(_snapTapPoint(tap)));
      return;
    }

    if (_pickingMovePoint) {
      _safeSetState(() => _pickingMovePoint = false);
      final idx = _nearestSavedIdx(
        tap,
        math.max(_screenTolMeters(tap, 34), _snap15FtMeters),
      );
      if (idx == null) {
        _showMsg('Tap closer to a saved point.');
        return;
      }
      beginMovingPoint(idx);
      return;
    }

    if (_pickingDeletePoint) {
      _safeSetState(() => _pickingDeletePoint = false);
      final idx = _nearestSavedIdx(
        tap,
        math.max(_screenTolMeters(tap, 34), _snap15FtMeters),
      );
      if (idx == null) {
        _showMsg('Tap closer to a saved point.');
        return;
      }
      unawaited(_confirmDeletePoint(idx));
      return;
    }

    if (_movingPointIdx != null) {
      final idx = _movingPointIdx!;
      _safeSetState(() => _movingPointIdx = null);
      final pt = _snapTapPoint(tap, excludeIdx: idx);
      widget.onMovePoint(idx, pt.latitude, pt.longitude);
      _showMsg('Point moved');
      return;
    }

    if (_tool == 'dist' || _tool == 'area') {
      _safeSetState(() => _measurePts.add(_snapTapPoint(tap)));
      return;
    }

    if (_tool == 'plot') {
      _handlePlotTap(tap);
      return;
    }

    if (_tool == 'rubber') {
      if (_rubberMode == 3) {
        _showMsg('Auto 5 Nearest tracks the live Rover automatically.');
        return;
      }
      if (_measurePts.length >= 5) {
        _showMsg('Rubber-Band holds up to 5 lines. Undo or Clear first.');
        return;
      }
      LatLng target = tap;
      LatLng? snapped;
      if (_rubberMode == 1) {
        final idx = _nearestSavedIdx(tap, _snap15FtMeters);
        if (idx == null) {
          _showMsg('Tap within 15 ft of a recorded GNSS point.');
          return;
        }
        target = widget.savedPoints[idx];
        snapped = target;
      } else if (_rubberMode == 2) {
        final hits = _nearestFileVertices(tap, 1, maxMeters: _snap15FtMeters);
        if (hits.isEmpty) {
          _showMsg('Tap within 15 ft of an uploaded map corner/vertex.');
          return;
        }
        target = hits.first;
        snapped = target;
      }
      _safeSetState(() {
        _measurePts.add(target);
        _rubberSnapRing = snapped;
      });
    }
  }

  void _handlePlotTap(LatLng tap) {
    List<LatLng>? chosen;
    var bestArea = double.infinity;

    for (final l in widget.layers.layers) {
      if (!l.visible || l.kind != LayerKind.vector) continue;
      final ds = l.compactDataset;
      if (ds != null && !ds.isLocal) {
        final ring = ds.findClosedPlotRing(tap);
        if (ring != null) {
          final a = _polygonAreaSqM(ring);
          if (a > 0 && a < bestArea) {
            chosen = ring;
            bestArea = a;
          }
        }
        continue;
      }
      for (final poly in l.polygons) {
        if (poly.points.length >= 3 && _pointInRing(tap, poly.points)) {
          final a = _polygonAreaSqM(poly.points);
          if (a > 0 && a < bestArea) {
            chosen = poly.points;
            bestArea = a;
          }
        }
      }
    }

    if (chosen == null) {
      _safeSetState(() {
        _plotRing = const [];
        _plotSqM = 0.0;
      });
      _showMsg('Tap inside a closed plot of the loaded map.');
      return;
    }
    _safeSetState(() {
      _plotRing = chosen!;
      _plotSqM = bestArea;
    });
  }

  bool _pointInRing(LatLng p, List<LatLng> ring) {
    var inside = false;
    for (var i = 0, j = ring.length - 1; i < ring.length; j = i++) {
      final a = ring[i];
      final b = ring[j];
      final cross = (a.latitude > p.latitude) != (b.latitude > p.latitude) &&
          p.longitude <
              (b.longitude - a.longitude) *
                      (p.latitude - a.latitude) /
                      (b.latitude - a.latitude) +
                  a.longitude;
      if (cross) inside = !inside;
    }
    return inside;
  }

  // ---- Rubber-Band Tool ----

  void _stopRubberBand() {
    _safeSetState(() {
      _tool = '';
      _rubberSnapRing = null;
      _measurePts.clear();
    });
  }

  Future<void> _chooseRubberBandMode() async {
    final mode = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.linear_scale, color: SurveyTheme.cyan),
            SizedBox(width: 8),
            Expanded(child: Text('Rubber-Band Mode')),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Up to 5 simultaneous live distance lines from Rover (strictly in Feet).',
              style: TextStyle(fontSize: 12, color: SurveyTheme.textSecondary),
            ),
            const SizedBox(height: 10),
            _rubberOption(
              ctx,
              0,
              Icons.touch_app,
              SurveyTheme.cyan,
              'Random Tap (max 5)',
              'Tap any 5 spots on map',
            ),
            _rubberOption(
              ctx,
              1,
              Icons.gps_fixed,
              SurveyTheme.floatAmber,
              'Recorded Points (15 ft Magnet)',
              'Snap strictly to saved GNSS points',
            ),
            _rubberOption(
              ctx,
              2,
              Icons.polyline,
              SurveyTheme.fixedGreen,
              'Uploaded File Corners (15 ft Snap)',
              'Snap to DXF / KML / GeoJSON vertices',
            ),
            _rubberOption(
              ctx,
              3,
              Icons.radar,
              SurveyTheme.purpleAccent,
              'Auto 5 Nearest File Points (Live)',
              'Tracks 5 closest plot corners dynamically',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (!mounted || mode == null) return;
    _safeSetState(() {
      _tool = 'rubber';
      _rubberMode = mode;
      _rubberSnapRing = null;
      _measurePts.clear();
      _plotRing = const [];
      _plotSqM = 0.0;
    });
  }

  Widget _rubberOption(
    BuildContext ctx,
    int value,
    IconData icon,
    Color color,
    String title,
    String subtitle,
  ) =>
      ListTile(
        dense: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        leading: CircleAvatar(
          radius: 17,
          backgroundColor: color.withOpacity(0.16),
          child: Icon(icon, color: color, size: 18),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
        subtitle: Text(subtitle, style: const TextStyle(fontSize: 11)),
        onTap: () => Navigator.pop(ctx, value),
      );

  // ---- Point Dialogs & Feature Save ----

  Future<void> _promptAddPoint(LatLng point) async {
    final re = RegExp(r'^P(\d+)$');
    var mx = 0;
    for (final nm in widget.savedNames) {
      final m = re.firstMatch(nm.trim());
      if (m != null) {
        final v = int.tryParse(m.group(1) ?? '') ?? 0;
        if (v > mx) mx = v;
      }
    }
    final nameCtrl = TextEditingController(text: 'P${mx + 1}');
    final remCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add Survey Point'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              decoration: const InputDecoration(labelText: 'Point name'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: remCtrl,
              decoration: const InputDecoration(labelText: 'Remarks (optional)'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    final name = nameCtrl.text.trim().isEmpty ? 'P${mx + 1}' : nameCtrl.text.trim();
    final rem = remCtrl.text.trim();
    nameCtrl.dispose();
    remCtrl.dispose();
    if (ok != true || !mounted) return;
    if (widget.onAddManualPointWithRemarks != null) {
      widget.onAddManualPointWithRemarks!(name, point.latitude, point.longitude, rem);
    } else {
      widget.onAddManualPoint(name, point.latitude, point.longitude);
    }
    _showMsg('Saved point $name');
  }

  Future<void> _confirmDeletePoint(int idx) async {
    final nm = idx < widget.savedNames.length ? widget.savedNames[idx] : 'P${idx + 1}';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Point'),
        content: Text('Delete point $nm?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: SurveyTheme.alertRed,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    widget.onDeletePoint(idx);
    _showMsg('Deleted $nm');
  }

  void _openPointActions(int idx) {
    final nm = idx < widget.savedNames.length ? widget.savedNames[idx] : 'P${idx + 1}';
    final pt = widget.savedPoints[idx];
    final utm = toUtm(pt.latitude, pt.longitude, 45);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: SurveyTheme.surface,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                nm,
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 2),
              Text(
                'UTM 45N: E ${utm.dx.toStringAsFixed(3)} m  •  N ${utm.dy.toStringAsFixed(3)} m\n'
                'WGS84: ${pt.latitude.toStringAsFixed(7)}, ${pt.longitude.toStringAsFixed(7)}',
                style: const TextStyle(
                  fontSize: 11.5,
                  color: SurveyTheme.textSecondary,
                ),
              ),
              const SizedBox(height: 10),
              ListTile(
                dense: true,
                leading: const Icon(Icons.flag, color: SurveyTheme.warnOrange),
                title: const Text('Stakeout to this Point'),
                onTap: () {
                  Navigator.pop(ctx);
                  _safeSetState(() {
                    _tool = 'stakeout';
                    _stakeIdx = idx;
                    _cogoTarget = null;
                  });
                  widget.onSpeak('Stakeout $nm');
                },
              ),
              if (!widget.projectLocked) ...[
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.open_with, color: SurveyTheme.cyan),
                  title: const Text('Move Point'),
                  onTap: () {
                    Navigator.pop(ctx);
                    beginMovingPoint(idx);
                  },
                ),
                ListTile(
                  dense: true,
                  leading:
                      const Icon(Icons.delete_outline, color: SurveyTheme.alertRed),
                  title: const Text('Delete Point'),
                  onTap: () {
                    Navigator.pop(ctx);
                    unawaited(_confirmDeletePoint(idx));
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  void _saveMeasurementFeature() {
    final minPts = _drawingFeatureIsPolygon ? 3 : 2;
    if (_drawingFeatureName == null ||
        _measurePts.length < minPts ||
        widget.projectLocked) {
      return;
    }
    final pts = List<LatLng>.unmodifiable(_measurePts);
    final layer = MapLayer(
      id: widget.layers.nextId(),
      name: _drawingFeatureName!,
      kind: LayerKind.vector,
    )
      ..isRecordedFeature = true
      ..remarks = _drawingFeatureRemarks
      ..extent = LatLngBounds.fromPoints(pts);
    if (_drawingFeatureIsPolygon) {
      layer.polygons = [
        Polygon(
          points: pts,
          color: SurveyTheme.fixedGreen.withOpacity(0.22),
          borderColor: SurveyTheme.fixedGreen,
          borderStrokeWidth: 2.2,
        ),
      ];
    } else {
      layer.lines = [
        Polyline(
          points: pts,
          color: SurveyTheme.cyan,
          strokeWidth: 3.0,
        ),
      ];
    }
    widget.layers.add(layer, zoom: false);
    widget.onGeometrySaved(layer);
    _safeSetState(() {
      _measurePts.clear();
      _drawingFeatureName = null;
      _drawingFeatureRemarks = '';
      _tool = '';
    });
    _showMsg('${layer.name} saved');
  }

  // ---- Camera Controls ----

  void _zoomIn() {
    if (!_ready) return;
    final z = (_currentZoom + 1.0).clamp(_minMapZoom, _maxMapZoom);
    _map.move(_currentCenter, z);
  }

  void _zoomOut() {
    if (!_ready) return;
    final z = (_currentZoom - 1.0).clamp(_minMapZoom, _maxMapZoom);
    _map.move(_currentCenter, z);
  }

  void _resetNorth() {
    if (!_ready) return;
    _map.rotate(0.0);
  }

  void _centerOnRover() {
    final r = _roverLatLng;
    if (r == null) {
      _showMsg('Waiting for GNSS / GPS fix...');
      return;
    }
    _followGps = true;
    if (_ready) {
      _map.move(r, math.max(_currentZoom, 18.0));
    }
    _safeSetState(() {});
  }

  void _zoomToFit() {
    final all = <LatLng>[];
    for (final l in widget.layers.layers) {
      if (!l.visible || l.extent == null) continue;
      all.add(l.extent!.southWest);
      all.add(l.extent!.northEast);
    }
    all.addAll(widget.savedPoints);
    if (widget.roverLatLngOrNull(_roverLatLng) != null) {
      all.add(_roverLatLng!);
    }
    if (all.isEmpty) {
      _showMsg('Nothing to fit yet. Import a layer or connect GNSS.');
      return;
    }
    _fitBoundsSafe(LatLngBounds.fromPoints(all));
  }

  // ---- Layers Bottom Sheet (with inline opacity slider & LOD stats!) ----

  void _showLayersSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: SurveyTheme.surface,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final isHybrid = widget.layers.baseMapMode != 0;
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.72,
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 38,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    Row(
                      children: [
                        const Icon(Icons.layers, color: SurveyTheme.cyan),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Map Layers',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                          ),
                          onPressed: () {
                            Navigator.pop(ctx);
                            openImportMenu();
                          },
                          icon: const Icon(Icons.add, size: 17),
                          label: const Text('Import'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    SegmentedButton<int>(
                      segments: const [
                        ButtonSegment(
                          value: 3,
                          icon: Icon(Icons.map, size: 16),
                          label: Text('Google Hybrid'),
                        ),
                        ButtonSegment(
                          value: 0,
                          icon: Icon(Icons.satellite_alt, size: 16),
                          label: Text('Esri Satellite'),
                        ),
                      ],
                      selected: {isHybrid ? 3 : 0},
                      onSelectionChanged: (s) {
                        widget.layers.baseMapMode = s.first;
                        widget.layers.changed();
                        setSheet(() {});
                      },
                    ),
                    const SizedBox(height: 10),
                    Flexible(
                      child: widget.layers.layers.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.symmetric(vertical: 28),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.layers_clear,
                                    size: 38,
                                    color: SurveyTheme.textMuted.withOpacity(0.6),
                                  ),
                                  const SizedBox(height: 8),
                                  const Text(
                                    'No overlay layers loaded',
                                    style: TextStyle(
                                      color: SurveyTheme.textSecondary,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : ListView.builder(
                              shrinkWrap: true,
                              itemCount: widget.layers.layers.length,
                              itemBuilder: (_, i) {
                                final l = widget.layers.layers[i];
                                return Container(
                                  margin: const EdgeInsets.only(bottom: 8),
                                  padding: const EdgeInsets.fromLTRB(10, 6, 6, 4),
                                  decoration: BoxDecoration(
                                    color: SurveyTheme.surfaceCard,
                                    borderRadius: BorderRadius.circular(13),
                                    border: Border.all(
                                      color: l.visible
                                          ? SurveyTheme.cyan.withOpacity(0.35)
                                          : SurveyTheme.border,
                                    ),
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Row(
                                        children: [
                                          Checkbox(
                                            value: l.visible,
                                            activeColor: SurveyTheme.cyan,
                                            onChanged: (v) {
                                              l.visible = v ?? true;
                                              widget.layers.changed();
                                              setSheet(() {});
                                            },
                                          ),
                                          Expanded(
                                            child: InkWell(
                                              onTap: () {
                                                if (l.extent == null) return;
                                                Navigator.pop(ctx);
                                                widget.layers
                                                    .requestFocus(l.extent!);
                                              },
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    l.name,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: const TextStyle(
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      fontSize: 13,
                                                    ),
                                                  ),
                                                  Text(
                                                    l.statsSubtitle,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: const TextStyle(
                                                      fontSize: 10.5,
                                                      color: SurveyTheme
                                                          .textSecondary,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                          if (l.extent != null)
                                            IconButton(
                                              visualDensity:
                                                  VisualDensity.compact,
                                              tooltip: 'Zoom to layer',
                                              icon: const Icon(
                                                Icons.center_focus_strong,
                                                color: SurveyTheme.floatAmber,
                                                size: 19,
                                              ),
                                              onPressed: () {
                                                Navigator.pop(ctx);
                                                widget.layers
                                                    .requestFocus(l.extent!);
                                              },
                                            ),
                                          if (!widget.projectLocked &&
                                              !l.isRecordedFeature &&
                                              l.kind != LayerKind.tiles)
                                            IconButton(
                                              visualDensity:
                                                  VisualDensity.compact,
                                              tooltip: 'Georeference',
                                              icon: const Icon(
                                                Icons.tune,
                                                color: SurveyTheme.cyan,
                                                size: 19,
                                              ),
                                              onPressed: () {
                                                Navigator.pop(ctx);
                                                unawaited(
                                                  openGeoreferencingForLayer(l),
                                                );
                                              },
                                            ),
                                          if (!widget.projectLocked)
                                            IconButton(
                                              visualDensity:
                                                  VisualDensity.compact,
                                              tooltip: 'Remove layer',
                                              icon: const Icon(
                                                Icons.delete_outline,
                                                color: SurveyTheme.alertRed,
                                                size: 19,
                                              ),
                                              onPressed: () {
                                                widget.layers.remove(l);
                                                setSheet(() {});
                                              },
                                            ),
                                        ],
                                      ),
                                      if (l.visible)
                                        Row(
                                          children: [
                                            const SizedBox(width: 12),
                                            Text(
                                              '${(l.opacity * 100).round()}%',
                                              style: const TextStyle(
                                                fontSize: 10.5,
                                                color:
                                                    SurveyTheme.textSecondary,
                                              ),
                                            ),
                                            Expanded(
                                              child: Slider(
                                                value: l.opacity,
                                                min: 0.1,
                                                max: 1.0,
                                                onChanged: (v) {
                                                  l.opacity = v;
                                                  widget.layers.changed();
                                                  setSheet(() {});
                                                },
                                              ),
                                            ),
                                          ],
                                        ),
                                    ],
                                  ),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _openPhotoPreview(MapLayer layer) async {
    if (layer.image == null || !mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      layer.name,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(ctx).size.height * 0.65,
                ),
                child: Image(image: layer.image!, fit: BoxFit.contain),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---- Math Helpers ----

  double _polylineLengthMeters(List<LatLng> pts) {
    var sum = 0.0;
    for (var i = 1; i < pts.length; i++) {
      sum += SurveyUnits.haversineMeters(
        pts[i - 1].latitude,
        pts[i - 1].longitude,
        pts[i].latitude,
        pts[i].longitude,
      );
    }
    return sum;
  }

  double _polygonAreaSqM(List<LatLng> pts) {
    if (pts.length < 3) return 0.0;
    final ref = pts.first;
    final cosLat = math.cos(ref.latitude * math.pi / 180.0);
    const mPerDeg = 111320.0;
    var sum = 0.0;
    for (var i = 0, j = pts.length - 1; i < pts.length; j = i++) {
      final xi = (pts[i].longitude - ref.longitude) * mPerDeg * cosLat;
      final yi = (pts[i].latitude - ref.latitude) * mPerDeg;
      final xj = (pts[j].longitude - ref.longitude) * mPerDeg * cosLat;
      final yj = (pts[j].latitude - ref.latitude) * mPerDeg;
      sum += (xj * yi) - (xi * yj);
    }
    return sum.abs() * 0.5;
  }

  // ---- Map Layers ----

  List<Widget> _buildMapLayers() {
    final rover = _roverLatLng;
    final stakeTarget = _stakeTarget;

    // Live Rubber-Band (up to 5 simultaneous lines strictly in feet, zero fill)
    final rubberPts = (_tool == 'rubber' && rover != null)
        ? (_rubberMode == 3
            ? _nearestFileVertices(rover, 5)
            : _measurePts)
        : const <LatLng>[];

    final rubberLines = <Polyline>[];
    final rubberLabels = <Marker>[];
    if (_tool == 'rubber' && rover != null && rubberPts.isNotEmpty) {
      for (var i = 0; i < rubberPts.length && i < 5; i++) {
        final target = rubberPts[i];
        final c = SurveyTheme.rubberPalette[i % SurveyTheme.rubberPalette.length];
        rubberLines.add(
          Polyline(
            points: [rover, target],
            color: c,
            strokeWidth: 2.8,
            borderColor: Colors.black87,
            borderStrokeWidth: 1.0,
          ),
        );
        rubberLabels.add(_rubberDistanceLabel(rover, target, c, i + 1));
      }
    }

    return [
      // Base Satellite / Hybrid layer
      TileLayer(
        urlTemplate: widget.layers.baseMapMode == 0
            ? 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}'
            : 'https://mt1.google.com/vt/lyrs=y&x={x}&y={y}&z={z}',
        userAgentPackageName: 'com.mfplus.survey',
        maxNativeZoom: 20,
        maxZoom: _maxMapZoom,
        tileProvider: NetworkTileProvider(),
      ),

      // Offline MBTiles
      for (final l in widget.layers.layers)
        if (l.visible && l.kind == LayerKind.tiles && l.provider != null)
          TileLayer(
            tileProvider: l.provider!,
            minNativeZoom: (l.tiles?.minZoom ?? 0).clamp(0, 22),
            maxNativeZoom: (l.tiles?.maxZoom ?? 19)
                .clamp((l.tiles?.minZoom ?? 0).clamp(0, 22), 22),
            maxZoom: _maxMapZoom,
            tileBuilder: l.opacity >= 0.99
                ? null
                : (_, widget, __) => Opacity(opacity: l.opacity, child: widget),
          ),

      // Georeferenced Images / PDFs / GeoPDFs (hardware accelerated)
      for (final l in widget.layers.layers)
        if (l.visible &&
            widget.layers.showPhotos &&
            l.kind == LayerKind.image &&
            l.image != null &&
            l.imageBounds != null)
          RepaintBoundary(
            child: OverlayImageLayer(
              overlayImages: [
                RotatedOverlayImage(
                  topLeftCorner: l.imageTopLeft ?? l.imageBounds!.northWest,
                  bottomLeftCorner: l.imageBottomLeft ?? l.imageBounds!.southWest,
                  bottomRightCorner:
                      l.imageBottomRight ?? l.imageBounds!.southEast,
                  imageProvider: l.image!,
                  opacity: l.opacity,
                  gaplessPlayback: true,
                  filterQuality: FilterQuality.low,
                ),
              ],
            ),
          ),

      // Ultra-fast Multi-LOD Vector Layers (60fps merged ui.Path + Picture cache)
      for (final l in widget.layers.layers)
        if (l.visible &&
            l.kind == LayerKind.vector &&
            l.compactDataset != null &&
            !l.compactDataset!.isLocal)
          CompactVectorMapLayer(
            key: ValueKey<int>(l.id),
            dataset: l.compactDataset!,
            opacity: l.opacity,
            lowPowerMode:
                widget.lowPowerMode || widget.layers.lowPowerVectorThrottleActive,
          ),

      // Recorded features / legacy vector overlays
      for (final l in widget.layers.layers)
        if (l.visible &&
            l.kind == LayerKind.vector &&
            l.compactDataset == null &&
            l.polygons.isNotEmpty)
          PolygonLayer(polygons: l.polygons),
      for (final l in widget.layers.layers)
        if (l.visible &&
            l.kind == LayerKind.vector &&
            l.compactDataset == null &&
            l.lines.isNotEmpty)
          PolylineLayer(polylines: l.lines),

      // Geotagged Photo markers
      if (widget.layers.showPhotos)
        MarkerLayer(
          markers: [
            for (final l in widget.layers.layers)
              if (l.visible &&
                  l.kind == LayerKind.image &&
                  l.name.startsWith('Photo_') &&
                  l.extent != null)
                Marker(
                  point: l.extent!.center,
                  width: 34,
                  height: 34,
                  child: GestureDetector(
                    onTap: () => _openPhotoPreview(l),
                    child: Container(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: SurveyTheme.purpleAccent,
                        border: Border.all(color: Colors.white, width: 1.8),
                      ),
                      child: const Icon(
                        Icons.photo_camera,
                        color: Colors.white,
                        size: 17,
                      ),
                    ),
                  ),
                ),
          ],
        ),

      // Live Track line
      if (widget.layers.showTracks && widget.trackPoints.length > 1)
        PolylineLayer(
          polylines: [
            Polyline(
              points: widget.trackPoints,
              color: widget.layers.trackColor,
              strokeWidth: 3.0,
            ),
          ],
        ),

      // Plot Area highlight (Dismil / Katha mode only — never in Rubber-Band!)
      if (_tool == 'plot' && _plotRing.length >= 3)
        PolygonLayer(
          polygons: [
            Polygon(
              points: _plotRing,
              color: SurveyTheme.fixedGreen.withOpacity(0.28),
              borderColor: SurveyTheme.fixedGreen,
              borderStrokeWidth: 3.0,
            ),
          ],
        ),

      // Distance / Area measurement overlays
      if (_tool == 'area' && _measurePts.length >= 3)
        PolygonLayer(
          polygons: [
            Polygon(
              points: _measurePts,
              color: SurveyTheme.fixedGreen.withOpacity(0.22),
              borderColor: SurveyTheme.fixedGreen,
              borderStrokeWidth: 2.5,
            ),
          ],
        ),
      if ((_tool == 'dist' || _tool == 'area') && _measurePts.length >= 2)
        PolylineLayer(
          polylines: [
            Polyline(
              points: _tool == 'area' && _measurePts.length >= 3
                  ? [..._measurePts, _measurePts.first]
                  : _measurePts,
              color: _tool == 'area' ? SurveyTheme.fixedGreen : SurveyTheme.cyan,
              strokeWidth: 3.0,
            ),
          ],
        ),
      if ((_tool == 'dist' || _tool == 'area') && _measurePts.length >= 2)
        MarkerLayer(
          markers: _segmentLabels(
            _measurePts,
            _tool == 'area' && _measurePts.length >= 3,
            _tool == 'area' ? SurveyTheme.fixedGreen : SurveyTheme.cyan,
          ),
        ),
      if ((_tool == 'dist' || _tool == 'area') && _measurePts.isNotEmpty)
        CircleLayer(
          circles: [
            for (final mp in _measurePts)
              CircleMarker(
                point: mp,
                radius: 5,
                color: SurveyTheme.floatAmber,
                borderColor: Colors.black,
                borderStrokeWidth: 1.5,
              ),
          ],
        ),

      // Rubber-Band lines (strictly in Feet, zero polygon fill, zero area!)
      if (rubberLines.isNotEmpty) PolylineLayer(polylines: rubberLines),
      if (rubberLabels.isNotEmpty) MarkerLayer(markers: rubberLabels),
      if (_tool == 'rubber' && rubberPts.isNotEmpty)
        MarkerLayer(
          markers: [
            for (var i = 0; i < rubberPts.length && i < 5; i++)
              Marker(
                point: rubberPts[i],
                width: 24,
                height: 24,
                child: IgnorePointer(
                  child: Container(
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: SurveyTheme
                          .rubberPalette[i % SurveyTheme.rubberPalette.length],
                      border: Border.all(color: Colors.black, width: 1.8),
                    ),
                    child: Text(
                      '${i + 1}',
                      style: const TextStyle(
                        color: Colors.black,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      if (_tool == 'rubber' && _rubberSnapRing != null)
        CircleLayer(
          circles: [
            CircleMarker(
              point: _rubberSnapRing!,
              radius: 14,
              color: Colors.transparent,
              borderColor: SurveyTheme.floatAmber,
              borderStrokeWidth: 2.2,
            ),
          ],
        ),

      // Stakeout guide line & target flag
      if (stakeTarget != null && rover != null)
        PolylineLayer(
          polylines: [
            Polyline(
              points: [rover, stakeTarget],
              color: SurveyTheme.warnOrange,
              strokeWidth: 3.0,
              pattern: StrokePattern.dashed(segments: const [12, 8]),
            ),
          ],
        ),
      if (stakeTarget != null)
        MarkerLayer(
          markers: [
            Marker(
              point: stakeTarget,
              width: 86,
              height: 44,
              alignment: Alignment.topCenter,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: SurveyTheme.warnOrange,
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      _stakeLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.black,
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  const Icon(Icons.flag, color: SurveyTheme.warnOrange, size: 24),
                ],
              ),
            ),
          ],
        ),

      // Saved GNSS Survey Points
      if (widget.savedPoints.isNotEmpty)
        MarkerLayer(
          markers: [
            for (var i = 0; i < widget.savedPoints.length; i++)
              Marker(
                point: widget.savedPoints[i],
                width: 72,
                height: 38,
                child: IgnorePointer(
                  ignoring: _tool == 'rubber' ||
                      _tool == 'area' ||
                      _tool == 'dist' ||
                      _tool == 'plot' ||
                      _pickingMovePoint ||
                      _pickingDeletePoint ||
                      _addingPoint ||
                      _movingPointIdx != null,
                  child: GestureDetector(
                    onTap: () => _openPointActions(i),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: _stakeIdx == i
                                ? SurveyTheme.warnOrange
                                : const Color(0xCC090E16),
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: _stakeIdx == i
                                  ? Colors.white
                                  : Colors.white30,
                              width: 0.8,
                            ),
                          ),
                          child: Text(
                            i < widget.savedNames.length
                                ? widget.savedNames[i]
                                : 'P${i + 1}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w800,
                              color: _stakeIdx == i
                                  ? Colors.black
                                  : SurveyTheme.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Container(
                          width: 11,
                          height: 11,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: _stakeIdx == i
                                ? SurveyTheme.warnOrange
                                : SurveyTheme.floatAmber,
                            border: Border.all(color: Colors.black, width: 1.6),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),

      // Search highlight pulse ring
      if (_searchHighlight != null)
        CircleLayer(
          circles: [
            CircleMarker(
              point: _searchHighlight!,
              radius: 18,
              color: SurveyTheme.warnOrange.withOpacity(0.22),
              borderColor: SurveyTheme.warnOrange,
              borderStrokeWidth: 2.5,
            ),
          ],
        ),

      // Live Rover accuracy circle & crisp dot
      if (rover != null && widget.fix.hAcc < 90.0)
        CircleLayer(
          circles: [
            CircleMarker(
              point: rover,
              radius: widget.fix.hAcc.clamp(0.05, 50.0),
              useRadiusInMeter: true,
              color: widget.statusColor.withOpacity(0.16),
              borderColor: widget.statusColor.withOpacity(0.75),
              borderStrokeWidth: 1.5,
            ),
          ],
        ),
      if (rover != null)
        MarkerLayer(
          markers: [
            Marker(
              point: rover,
              width: 30,
              height: 30,
              child: Container(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: widget.statusColor.withOpacity(0.24),
                  border: Border.all(color: widget.statusColor, width: 2.4),
                  boxShadow: [
                    BoxShadow(
                      color: widget.statusColor.withOpacity(0.45),
                      blurRadius: 10,
                    ),
                  ],
                ),
                child: Center(
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: widget.statusColor,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
    ];
  }

  Marker _rubberDistanceLabel(
    LatLng start,
    LatLng end,
    Color color,
    int index,
  ) {
    final latRad = (start.latitude + end.latitude) * 0.5 * math.pi / 180.0;
    final dx = (end.longitude - start.longitude) * math.cos(latRad);
    final dy = -(end.latitude - start.latitude);
    var angle = math.atan2(dy, dx) - _currentRotation * math.pi / 180.0;
    while (angle > math.pi) angle -= 2 * math.pi;
    while (angle < -math.pi) angle += 2 * math.pi;
    if (angle > math.pi / 2) angle -= math.pi;
    if (angle < -math.pi / 2) angle += math.pi;

    final feet = SurveyUnits.haversineMeters(
          start.latitude,
          start.longitude,
          end.latitude,
          end.longitude,
        ) *
        _feetPerMeter;

    return Marker(
      point: LatLng(
        (start.latitude + end.latitude) * 0.5,
        (start.longitude + end.longitude) * 0.5,
      ),
      width: 112,
      height: 24,
      child: Transform.rotate(
        angle: angle,
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: const Color(0xE6090E16),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: color, width: 1.2),
            ),
            child: Text(
              'L$index: ${feet.toStringAsFixed(2)} ft',
              maxLines: 1,
              style: TextStyle(
                fontSize: 10.2,
                color: color,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Marker> _segmentLabels(List<LatLng> pts, bool closed, Color color) {
    final labels = <Marker>[];
    final count = closed ? pts.length : pts.length - 1;
    for (var i = 0; i < count; i++) {
      final a = pts[i];
      final b = pts[(i + 1) % pts.length];
      final d = SurveyUnits.haversineMeters(
        a.latitude,
        a.longitude,
        b.latitude,
        b.longitude,
      );
      labels.add(
        Marker(
          point: LatLng(
            (a.latitude + b.latitude) * 0.5,
            (a.longitude + b.longitude) * 0.5,
          ),
          width: 78,
          height: 20,
          child: Container(
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: const Color(0xDD090E16),
              borderRadius: BorderRadius.circular(5),
              border: Border.all(color: color.withOpacity(0.8), width: 0.9),
            ),
            child: Text(
              '${(d * _feetPerMeter).toStringAsFixed(1)} ft',
              style: TextStyle(
                fontSize: 9.5,
                color: color,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ),
      );
    }
    return labels;
  }

  // ---- HUD Overlays ----

  Widget _buildTopHud() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.projectLocked)
          Container(
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(
              color: SurveyTheme.alertRed.withOpacity(0.92),
              borderRadius: BorderRadius.circular(20),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.lock, size: 12, color: Colors.white),
                SizedBox(width: 4),
                Text(
                  'LOCKED',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w900,
                    color: Colors.white,
                    letterSpacing: 0.5,
                  ),
                ),
              ],
            ),
          ),
        if (_addingPoint)
          _statusPill(
            Icons.add_location_alt,
            SurveyTheme.cyan,
            'Tap map to place point',
            () => _safeSetState(() => _addingPoint = false),
          )
        else if (_pickingMovePoint)
          _statusPill(
            Icons.open_with,
            SurveyTheme.floatAmber,
            'Tap saved point to move',
            () => _safeSetState(() => _pickingMovePoint = false),
          )
        else if (_pickingDeletePoint)
          _statusPill(
            Icons.delete_outline,
            SurveyTheme.alertRed,
            'Tap saved point to delete',
            () => _safeSetState(() => _pickingDeletePoint = false),
          )
        else if (_movingPointIdx != null)
          _statusPill(
            Icons.open_with,
            SurveyTheme.floatAmber,
            'Tap new spot for ${widget.savedNames[_movingPointIdx!]}',
            () => _safeSetState(() => _movingPointIdx = null),
          )
        else if (_tool == 'stakeout' && _stakeTarget != null)
          _stakeoutCard()
        else if (_tool == 'rubber')
          _rubberCard()
        else if (_tool == 'plot')
          _plotCard()
        else if (_tool == 'dist' || _tool == 'area')
          _measureCard(),
      ],
    );
  }

  Widget _statusPill(
    IconData icon,
    Color color,
    String text,
    VoidCallback onClose,
  ) =>
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: SurveyTheme.glassPanel(borderColor: color, radius: 12),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                text,
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(width: 6),
            InkWell(
              onTap: onClose,
              child: const Icon(Icons.close, size: 17),
            ),
          ],
        ),
      );

  Widget _rubberCard() {
    final rover = _roverLatLng;
    final pts = rover == null
        ? const <LatLng>[]
        : (_rubberMode == 3 ? _nearestFileVertices(rover, 5) : _measurePts);
    const modeNames = ['Random', 'Pt 15ft', 'File 15ft', 'Auto-5'];
    return Container(
      constraints: const BoxConstraints(maxWidth: 310),
      padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
      decoration: SurveyTheme.glassPanel(
        borderColor: SurveyTheme.cyan,
        radius: 14,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(Icons.linear_scale, size: 15, color: SurveyTheme.cyan),
              const SizedBox(width: 5),
              const Text(
                'RUBBER-BAND',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                  color: SurveyTheme.cyan,
                  letterSpacing: 0.4,
                ),
              ),
              const SizedBox(width: 6),
              InkWell(
                onTap: () => unawaited(_chooseRubberBandMode()),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: SurveyTheme.cyanSoft,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: SurveyTheme.cyan.withOpacity(0.5)),
                  ),
                  child: Text(
                    '${modeNames[_rubberMode]} ▾',
                    style: const TextStyle(
                      fontSize: 10,
                      color: SurveyTheme.cyan,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              const Spacer(),
              Text(
                '${pts.length}/5',
                style: const TextStyle(
                  fontSize: 10.5,
                  color: SurveyTheme.textSecondary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          if (rover == null)
            const Text(
              'Waiting for GNSS / GPS fix...',
              style: TextStyle(fontSize: 11, color: SurveyTheme.floatAmber),
            )
          else if (pts.isEmpty)
            Text(
              _rubberMode == 3
                  ? 'No uploaded file vertices nearby.'
                  : 'Tap map to add up to 5 live lines (ft).',
              style: const TextStyle(fontSize: 11, color: SurveyTheme.textSecondary),
            )
          else
            Wrap(
              spacing: 5,
              runSpacing: 4,
              children: [
                for (var i = 0; i < pts.length && i < 5; i++)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: SurveyTheme
                          .rubberPalette[i % SurveyTheme.rubberPalette.length]
                          .withOpacity(0.16),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: SurveyTheme
                            .rubberPalette[i % SurveyTheme.rubberPalette.length]
                            .withOpacity(0.8),
                        width: 0.9,
                      ),
                    ),
                    child: Text(
                      'L${i + 1}: ${(SurveyUnits.haversineMeters(rover.latitude, rover.longitude, pts[i].latitude, pts[i].longitude) * _feetPerMeter).toStringAsFixed(2)} ft',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        color: SurveyTheme
                            .rubberPalette[i % SurveyTheme.rubberPalette.length],
                      ),
                    ),
                  ),
              ],
            ),
          const SizedBox(height: 6),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _miniHudAction(
                Icons.undo,
                'Undo',
                SurveyTheme.floatAmber,
                _rubberMode != 3 && _measurePts.isNotEmpty
                    ? () => _safeSetState(() {
                          _measurePts.removeLast();
                          _rubberSnapRing =
                              _measurePts.isEmpty ? null : _measurePts.last;
                        })
                    : null,
              ),
              const SizedBox(width: 6),
              _miniHudAction(
                Icons.delete_outline,
                'Clear',
                SurveyTheme.alertRed,
                _measurePts.isNotEmpty
                    ? () => _safeSetState(() {
                          _measurePts.clear();
                          _rubberSnapRing = null;
                        })
                    : null,
              ),
              const SizedBox(width: 6),
              _miniHudAction(
                Icons.close,
                'Close',
                SurveyTheme.textPrimary,
                _stopRubberBand,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _miniHudAction(
    IconData icon,
    String label,
    Color color,
    VoidCallback? onTap,
  ) {
    final enabled = onTap != null;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: enabled ? color.withOpacity(0.14) : Colors.white10,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: enabled ? color.withOpacity(0.55) : Colors.white12,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: enabled ? color : Colors.white30),
            const SizedBox(width: 3),
            Text(
              label,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                color: enabled ? color : Colors.white30,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _plotCard() {
    if (_plotRing.isEmpty) {
      return _statusPill(
        Icons.touch_app,
        SurveyTheme.fixedGreen,
        'Tap inside any closed plot',
        () => _safeSetState(() => _tool = ''),
      );
    }
    final sqFt = _plotSqM * 10.7639104167;
    final dismil = sqFt / 435.6;
    final katha = dismil / 4.366;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: SurveyTheme.glassPanel(
        borderColor: SurveyTheme.fixedGreen,
        radius: 14,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${dismil.toStringAsFixed(3)} Dismil',
                  style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w900,
                    color: SurveyTheme.fixedGreen,
                  ),
                ),
                Text(
                  '${katha.toStringAsFixed(3)} Katha • ${sqFt.toStringAsFixed(1)} sq.ft • ${_plotSqM.toStringAsFixed(1)} m²',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: SurveyTheme.textPrimary,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.close, size: 18),
            onPressed: () => _safeSetState(() {
              _plotRing = const [];
              _plotSqM = 0.0;
              _tool = '';
            }),
          ),
        ],
      ),
    );
  }

  Widget _measureCard() {
    final isArea = _tool == 'area';
    final accent = isArea ? SurveyTheme.fixedGreen : SurveyTheme.cyan;
    String text;
    if (isArea) {
      if (_measurePts.length < 3) {
        text = 'Area: tap ${3 - _measurePts.length}+ corners';
      } else {
        final sqM = _polygonAreaSqM(_measurePts);
        text = SurveyUnits.formatArea(sqM);
      }
    } else {
      if (_measurePts.length < 2) {
        text = 'Distance: tap points on map';
      } else {
        final dM = _polylineLengthMeters(_measurePts);
        text =
            '${(dM * _feetPerMeter).toStringAsFixed(2)} ft  •  ${dM.toStringAsFixed(2)} m';
      }
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 7, 6, 7),
      decoration: SurveyTheme.glassPanel(borderColor: accent, radius: 13),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              text,
              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
            ),
          ),
          if (_measurePts.isNotEmpty)
            IconButton(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.all(2),
              constraints: const BoxConstraints(),
              icon: const Icon(Icons.undo, size: 17, color: SurveyTheme.floatAmber),
              onPressed: () => _safeSetState(() => _measurePts.removeLast()),
            ),
          if (_drawingFeatureName != null &&
              _measurePts.length >= (isArea ? 3 : 2))
            IconButton(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.all(2),
              constraints: const BoxConstraints(),
              icon: const Icon(Icons.save, size: 17, color: SurveyTheme.fixedGreen),
              onPressed: _saveMeasurementFeature,
            ),
          const SizedBox(width: 4),
          InkWell(
            onTap: () => _safeSetState(() {
              _measurePts.clear();
              _drawingFeatureName = null;
              _tool = '';
            }),
            child: const Icon(Icons.close, size: 17),
          ),
        ],
      ),
    );
  }

  Widget _stakeoutCard() {
    final target = _stakeTarget!;
    final rover = _roverLatLng;
    var detail = 'Waiting for Rover fix...';
    if (rover != null) {
      final dM = SurveyUnits.haversineMeters(
        rover.latitude,
        rover.longitude,
        target.latitude,
        target.longitude,
      );
      final brg = SurveyUnits.bearingDeg(
        rover.latitude,
        rover.longitude,
        target.latitude,
        target.longitude,
      );
      final uR = SurveyUnits.latLonToUtm45N(rover.latitude, rover.longitude);
      final uT = SurveyUnits.latLonToUtm45N(target.latitude, target.longitude);
      final dN = uT[0] - uR[0];
      final dE = uT[1] - uR[1];
      final ns = dN >= 0 ? 'N ${dN.toStringAsFixed(2)}m' : 'S ${(-dN).toStringAsFixed(2)}m';
      final ew = dE >= 0 ? 'E ${dE.toStringAsFixed(2)}m' : 'W ${(-dE).toStringAsFixed(2)}m';
      detail =
          '${(dM * _feetPerMeter).toStringAsFixed(2)} ft (${dM.toStringAsFixed(2)} m) • ${brg.toStringAsFixed(1)}°\n$ns  |  $ew';
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
      decoration: SurveyTheme.glassPanel(
        borderColor: SurveyTheme.warnOrange,
        radius: 14,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.flag, size: 20, color: SurveyTheme.warnOrange),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'STAKEOUT • $_stakeLabel',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                    color: SurveyTheme.warnOrange,
                  ),
                ),
                Text(
                  detail,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          if (_stakeIdx == null && _cogoTarget != null && !widget.projectLocked)
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.save, color: SurveyTheme.fixedGreen, size: 19),
              onPressed: () {
                widget.onAddManualPoint(
                  _cogoLabel ?? 'COGO_PT',
                  target.latitude,
                  target.longitude,
                );
                _showMsg('COGO target saved');
              },
            ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.close, size: 18),
            onPressed: () => _safeSetState(() {
              _tool = '';
              _stakeIdx = null;
              _cogoTarget = null;
            }),
          ),
        ],
      ),
    );
  }

  Widget _buildCompass() => GestureDetector(
        onTap: _resetNorth,
        child: Container(
          width: 44,
          height: 44,
          decoration: SurveyTheme.glassPanel(
            borderColor: SurveyTheme.cyan.withOpacity(0.5),
            radius: 22,
          ),
          child: ValueListenableBuilder<
              ({LatLng center, double zoom, double rotation})>(
            valueListenable: _cameraHud,
            builder: (_, hud, child) => Transform.rotate(
              angle: -hud.rotation * math.pi / 180.0,
              child: child,
            ),
            child: const Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  'N',
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w900,
                    color: SurveyTheme.alertRed,
                    height: 1.0,
                  ),
                ),
                Icon(Icons.navigation, size: 19, color: Colors.white),
              ],
            ),
          ),
        ),
      );

  Widget _buildQuickActions() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (_menuExpanded) ...[
          _dialItem(Icons.square_foot, 'Bhu Meter', SurveyTheme.cyan, () {
            _safeSetState(() => _menuExpanded = false);
            widget.onOpenBhuMeter();
          }),
          _dialItem(
            Icons.straighten,
            'Measure Dist',
            SurveyTheme.blueAccent,
            () => activateTool('dist'),
          ),
          _dialItem(
            Icons.pentagon_outlined,
            'Measure Area',
            SurveyTheme.fixedGreen,
            () => activateTool('area'),
          ),
          _dialItem(
            Icons.flag,
            'Stakeout Point',
            SurveyTheme.warnOrange,
            () => unawaited(_pickStakeout()),
          ),
          _dialItem(
            Icons.attractions,
            _snapEnabled ? 'Snap ON (15ft)' : 'Snap OFF',
            _snapEnabled ? SurveyTheme.floatAmber : SurveyTheme.textMuted,
            () => _safeSetState(() => _snapEnabled = !_snapEnabled),
          ),
          if (!widget.projectLocked) ...[
            _dialItem(Icons.add_location_alt, 'Add Point', SurveyTheme.cyan, () {
              _safeSetState(() {
                _menuExpanded = false;
                _addingPoint = true;
              });
              _showMsg('Tap map to add point');
            }),
            _dialItem(Icons.open_with, 'Move Point', SurveyTheme.floatAmber, () {
              _safeSetState(() {
                _menuExpanded = false;
                _pickingMovePoint = true;
              });
            }),
            _dialItem(Icons.delete_outline, 'Delete Point', SurveyTheme.alertRed, () {
              _safeSetState(() {
                _menuExpanded = false;
                _pickingDeletePoint = true;
              });
            }),
          ],
          const SizedBox(height: 6),
        ],
        // Primary compact floating quick-action bar
        Container(
          padding: const EdgeInsets.symmetric(vertical: 4),
          decoration: SurveyTheme.glassPanel(radius: 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _railBtn(Icons.add_box_outlined, 'Import', SurveyTheme.floatAmber, openImportMenu),
              _railBtn(Icons.layers, 'Layers', SurveyTheme.cyan, _showLayersSheet),
              _railBtn(
                Icons.linear_scale,
                'Rubber-Band',
                _tool == 'rubber' ? SurveyTheme.cyan : SurveyTheme.textPrimary,
                () => activateTool('rubber'),
                active: _tool == 'rubber',
              ),
              _railBtn(
                Icons.touch_app,
                'Plot Area',
                _tool == 'plot' ? SurveyTheme.fixedGreen : SurveyTheme.textPrimary,
                () => activateTool('plot'),
                active: _tool == 'plot',
              ),
              _railBtn(
                Icons.gps_fixed,
                'Record GPS',
                SurveyTheme.fixedGreen,
                widget.onRecordPoint,
              ),
              _railBtn(
                _menuExpanded ? Icons.close : Icons.tune,
                'More Tools',
                _menuExpanded ? SurveyTheme.alertRed : SurveyTheme.blueAccent,
                () => _safeSetState(() => _menuExpanded = !_menuExpanded),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _railBtn(
    IconData icon,
    String tip,
    Color color,
    VoidCallback onTap, {
    bool active = false,
  }) =>
      Tooltip(
        message: tip,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(18),
          child: Container(
            width: 40,
            height: 38,
            margin: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
            decoration: BoxDecoration(
              color: active ? color.withOpacity(0.20) : Colors.transparent,
              borderRadius: BorderRadius.circular(12),
              border: active ? Border.all(color: color.withOpacity(0.6)) : null,
            ),
            child: Icon(icon, size: 20, color: color),
          ),
        ),
      );

  Widget _dialItem(
    IconData icon,
    String label,
    Color color,
    VoidCallback onTap,
  ) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: SurveyTheme.glassPanel(radius: 8),
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Material(
              color: SurveyTheme.surfaceGlass,
              shape: CircleBorder(
                side: BorderSide(color: color.withOpacity(0.6)),
              ),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: onTap,
                child: Padding(
                  padding: const EdgeInsets.all(9),
                  child: Icon(icon, size: 17, color: color),
                ),
              ),
            ),
          ],
        ),
      );

  Future<void> _pickStakeout() async {
    _safeSetState(() => _menuExpanded = false);
    if (widget.savedPoints.isEmpty) {
      _showMsg('No saved points for stakeout.');
      return;
    }
    final idx = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Stakeout Point'),
        content: SizedBox(
          width: 300,
          height: 260,
          child: ListView.builder(
            itemCount: widget.savedPoints.length,
            itemBuilder: (_, i) => ListTile(
              dense: true,
              leading: const Icon(Icons.flag, color: SurveyTheme.warnOrange, size: 18),
              title: Text(i < widget.savedNames.length ? widget.savedNames[i] : 'P${i + 1}'),
              onTap: () => Navigator.pop(ctx, i),
            ),
          ),
        ),
      ),
    );
    if (idx == null || !mounted) return;
    final nm = idx < widget.savedNames.length ? widget.savedNames[idx] : 'P${idx + 1}';
    _safeSetState(() {
      _tool = 'stakeout';
      _stakeIdx = idx;
      _cogoTarget = null;
    });
    widget.onSpeak('Stakeout $nm');
  }

  Widget _buildZoomCluster() => Container(
        decoration: SurveyTheme.glassPanel(radius: 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _zoomBtn(Icons.add, 'Zoom In', _zoomIn),
            const Divider(height: 1, color: SurveyTheme.border),
            _zoomBtn(Icons.remove, 'Zoom Out', _zoomOut),
            const Divider(height: 1, color: SurveyTheme.border),
            _zoomBtn(Icons.fit_screen, 'Zoom Fit', _zoomToFit),
            const Divider(height: 1, color: SurveyTheme.border),
            _zoomBtn(
              Icons.my_location,
              'Follow Rover',
              _centerOnRover,
              color: _followGps ? SurveyTheme.cyan : SurveyTheme.textPrimary,
            ),
          ],
        ),
      );

  Widget _zoomBtn(
    IconData icon,
    String tip,
    VoidCallback onTap, {
    Color color = SurveyTheme.textPrimary,
  }) =>
      Tooltip(
        message: tip,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            width: 42,
            height: 36,
            child: Icon(icon, size: 20, color: color),
          ),
        ),
      );

  Widget _buildBottomLeftTelemetry() => ValueListenableBuilder<
          ({LatLng center, double zoom, double rotation})>(
        valueListenable: _cameraHud,
        builder: (_, hud, __) {
          final mpp = 156543.03392 *
              math.cos(hud.center.latitude * math.pi / 180.0).abs() /
              math.pow(2.0, hud.zoom.clamp(1.0, 24.0));
          const steps = [1.0, 2.0, 5.0, 10.0, 20.0, 50.0, 100.0, 200.0, 500.0, 1000.0, 2000.0, 5000.0];
          var chosen = steps.first;
          var barW = 54.0;
          for (final st in steps) {
            final px = st / math.max(mpp, 1e-6);
            if (px >= 42 && px <= 104) {
              chosen = st;
              barW = px;
              break;
            }
          }
          final scaleLbl = chosen >= 1000
              ? '${(chosen / 1000).toStringAsFixed(0)} km'
              : '${chosen.toStringAsFixed(0)} m (${(chosen * _feetPerMeter).toStringAsFixed(0)} ft)';
          final utm = toUtm(hud.center.latitude, hud.center.longitude, 45);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Dynamic scale bar + zoom badge
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: SurveyTheme.glassPanel(radius: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          scaleLbl,
                          style: const TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                            color: SurveyTheme.textPrimary,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'Z${hud.zoom.toStringAsFixed(1)}',
                          style: const TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w800,
                            color: SurveyTheme.cyan,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Container(
                      width: barW.clamp(36.0, 108.0),
                      height: 3,
                      decoration: BoxDecoration(
                        color: SurveyTheme.cyan,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              // Tap to toggle UTM 45N <-> WGS84 Lat/Lon
              InkWell(
                onTap: () => _safeSetState(() => _showUtmCoord = !_showUtmCoord),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: SurveyTheme.glassPanel(radius: 7),
                  child: Text(
                    _showUtmCoord
                        ? '45N E ${utm.dx.toStringAsFixed(1)}  N ${utm.dy.toStringAsFixed(1)}'
                        : '${hud.center.latitude.toStringAsFixed(6)}, ${hud.center.longitude.toStringAsFixed(6)}',
                    style: const TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w700,
                      color: SurveyTheme.textSecondary,
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      );

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        FlutterMap(
          mapController: _map,
          options: MapOptions(
            initialCenter: _currentCenter,
            initialZoom: _currentZoom,
            minZoom: _minMapZoom,
            maxZoom: _maxMapZoom,
            backgroundColor: SurveyTheme.bg,
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
            ),
            onMapReady: () {
              _ready = true;
              if (widget.layers.focus != null) {
                _lastFocusNonce = widget.layers.focusNonce;
                _fitBoundsSafe(widget.layers.focus!);
              } else if (_roverLatLng != null) {
                _map.move(_roverLatLng!, _currentZoom);
                _currentCenter = _roverLatLng!;
              }
              _safeSetState(() {});
            },
            onPositionChanged: (camera, hasGesture) {
              _currentCenter = camera.center;
              _currentZoom = camera.zoom;
              _currentRotation = camera.rotation;
              if (hasGesture && _followGps) {
                _followGps = false;
              }
              _notifyCameraHud();
            },
            onTap: (_, pt) => _handleMapTap(pt),
          ),
          children: _buildMapLayers(),
        ),
        Positioned(
          top: 10,
          left: 10,
          right: 64,
          child: _buildTopHud(),
        ),
        Positioned(
          top: 10,
          right: 10,
          child: _buildCompass(),
        ),
        Positioned(
          top: 64,
          bottom: 170,
          right: 10,
          child: Align(
            alignment: Alignment.centerRight,
            child: SingleChildScrollView(child: _buildQuickActions()),
          ),
        ),
        Positioned(
          left: 10,
          bottom: 10,
          child: _buildBottomLeftTelemetry(),
        ),
        Positioned(
          right: 10,
          bottom: 10,
          child: _buildZoomCluster(),
        ),
      ],
    );
  }
}

extension _LatLngNullableExt on MapPageState {
  LatLng? roverLatLngOrNull(LatLng? v) => v;
}
