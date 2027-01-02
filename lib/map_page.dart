import 'khesra_search.dart';
import 'ai_copilot.dart';
import 'package:flutter/services.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'cogo_geometry.dart';
import 'cogo_tools.dart';
import 'auto_topo.dart';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'survey_ai.dart';
import 'survey_report.dart';
import 'survey_settings.dart';
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:printing/printing.dart' show Printing;
import 'package:sqflite/sqflite.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'crs_record.dart';
import 'dxf.dart';
import 'georef.dart';
import 'georef_preview.dart';
import 'georef_satellite_target.dart';
import 'nmea.dart';
import 'rover_layer.dart';
import 'survey_theme.dart';
import 'stakeout_pro.dart';
import 'distance_tool_snap.dart';
import 'units.dart';
import 'utm.dart';
import 'vector_engine.dart';
import 'pdf_pages.dart';
import 'dxf_plan_view.dart';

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
  const DxfControlPair(
      {required this.source, required this.target, this.active = true});

  final Offset source;
  final LatLng target;
  final bool active;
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
  String sourcePath = ''; // FIX66: imported file, stored per project
  double dxfExtraRotationDeg = 0.0; // FIX66
  // Persist the solver used for newly georeferenced layers; null means legacy project.
  GeorefModel? dxfTransformModel;
  // UTM zone / hemisphere the source file was read with.
  int utmZone = 45;
  bool utmNorth = true;

  // Primary high-speed multi-LOD vector store (DXF / KML / KMZ / GeoJSON)
  CompactVectorDataset? compactDataset;
  List<List<LatLng>> latinVectorGlyphs = const [];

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
      (kind == LayerKind.image &&
          imageBounds == null &&
          !name.startsWith('Photo_'));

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
      return imageBounds == null
          ? 'RASTER • NEEDS GEOREF'
          : 'RASTER • GEOREFERENCED';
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
    return _fallbackSegmentIndex ??
        VectorSegmentIndex.fromSegments(Float64List(0));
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
              final west =
                  _tileXToLon(minX, maxZ).clamp(-179.9, 179.9).toDouble();
              final east =
                  _tileXToLon(maxX + 1, maxZ).clamp(-179.9, 179.9).toDouble();
              final north =
                  _tileYToLat(topY, maxZ).clamp(-85.0, 85.0).toDouble();
              final south =
                  _tileYToLat(botY, maxZ).clamp(-85.0, 85.0).toDouble();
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
  final r =
      SurveySettings.utmToLatLon(northing, easting, zone: zone, north: north);
  return LatLng(r[0], r[1]);
}

/// WGS84 metres per radian (north, east) at [lat] degrees.
(double, double) _wgs84Radii(double lat) {
  const a = 6378137.0;
  const e2 = 0.00669437999014;
  final phi = lat * math.pi / 180.0;
  final w = 1 - e2 * math.sin(phi) * math.sin(phi);
  return (a * (1 - e2) / (w * math.sqrt(w)), a / math.sqrt(w) * math.cos(phi));
}

Offset _latLngToLocalMeters(LatLng point, LatLng origin) {
  final (north, east) = _wgs84Radii(origin.latitude);
  return Offset(
    east * (point.longitude - origin.longitude) * math.pi / 180.0,
    north * (point.latitude - origin.latitude) * math.pi / 180.0,
  );
}

LatLng _localMetersToLatLng(Offset point, LatLng origin) {
  final (north, east) = _wgs84Radii(origin.latitude);
  if (east.abs() < 1) {
    throw StateError('Cannot georeference near the poles.');
  }
  return LatLng(
    origin.latitude + point.dy / north * 180.0 / math.pi,
    origin.longitude + point.dx / east * 180.0 / math.pi,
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

Future<List<PdfPageInfo>> _readPagesAsync(Uint8List b) =>
    _runReadPagesIsolate(b);

Future<CompactVectorDataset?> _extractPageAsync(
        Uint8List b, List<Uint8List>? streams) =>
    _runExtractPageIsolate(b, streams);

/// Maps source coordinates (y up) inside the GeoPDF [frame] to lat/lon.
LatLng Function(Offset) _geoPdfMapper(
    ({
      LatLngBounds bounds,
      LatLng topLeft,
      LatLng bottomLeft,
      LatLng bottomRight,
    }) g,
    Rect frame) {
  LatLng lerp(LatLng a, LatLng b, double t) => LatLng(
      a.latitude + (b.latitude - a.latitude) * t,
      a.longitude + (b.longitude - a.longitude) * t);
  final topRight = LatLng(
      g.topLeft.latitude + g.bottomRight.latitude - g.bottomLeft.latitude,
      g.topLeft.longitude + g.bottomRight.longitude - g.bottomLeft.longitude);
  return (s) {
    final u = (s.dx - frame.left) / math.max(1e-9, frame.width);
    final v = (frame.bottom - s.dy) / math.max(1e-9, frame.height);
    return lerp(
        lerp(g.topLeft, topRight, u), lerp(g.bottomLeft, g.bottomRight, u), v);
  };
}

/// The GeoPDF viewport (else the page) in vector or rendered-pixel space.
Rect _pdfFrame(PdfPageInfo? info, [Size? image]) {
  if (info == null) return Offset.zero & (image ?? const Size(1, 1));
  final m = info.mediaBox, v = info.viewport ?? m;
  if (image == null) return Rect.fromLTRB(v[0], v[1], v[2], v[3]);
  if (info.rotate != 0) return Offset.zero & image;
  final sx = image.width / (m[2] - m[0]), sy = image.height / (m[3] - m[1]);
  return Rect.fromLTRB((v[0] - m[0]) * sx, (v[1] - m[1]) * sy,
      (v[2] - m[0]) * sx, (v[3] - m[1]) * sy);
}

class _SimilarityFit {
  const _SimilarityFit({
    required this.sourceOrigin,
    required this.targetOrigin,
    required this.a,
    required this.b,
    required this.scale,
    required this.rmsErrorMeters,
    double? m12,
    double? m22,
    this.affine = false,
    this.model,
  })  : m12 = m12 ?? -b,
        m22 = m22 ?? a;

  final Offset sourceOrigin;
  final LatLng targetOrigin;
  final double a;
  final double b;
  final double m12;
  final double m22;
  final double scale;
  final double rmsErrorMeters;
  final bool affine;
  final GeorefTransform? model;

  String get modelName => model == null
      ? (affine ? 'Affine (legacy)' : 'Helmert (legacy)')
      : switch (model!.model) {
          GeorefModel.helmert => 'Helmert',
          GeorefModel.affine => 'Affine',
          GeorefModel.polynomial1 => 'Polynomial 1',
          GeorefModel.polynomial2 => 'Polynomial 2',
          GeorefModel.thinPlateSpline => 'TPS',
        };

  List<double> residuals(List<DxfControlPair> pairs, double rotationRad) => [
        for (final p in pairs)
          _latLngToLocalMeters(
            transform(p.source, extraRotationRad: rotationRad),
            p.target,
          ).distance,
      ];

  LatLng transform(Offset source, {double extraRotationRad = 0.0}) {
    double dx;
    double dy;
    if (model != null) {
      final xy = model!.transform(source.dx, source.dy);
      dx = xy.$1;
      dy = xy.$2;
    } else {
      final centered = source - sourceOrigin;
      dx = a * centered.dx + m12 * centered.dy;
      dy = b * centered.dx + m22 * centered.dy;
    }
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

/// Original similarity/affine implementation retained verbatim in behaviour
/// for project restore. Existing project JSON has no transform-version field,
/// so silently changing its 6+ GCP fits would move already-surveyed geometry.
_SimilarityFit? _fitSimilarityTransform(List<DxfControlPair> pairs) {
  if (pairs.length < 2) return null;
  final sx = _finiteMean(pairs.map((p) => p.source.dx));
  final sy = _finiteMean(pairs.map((p) => p.source.dy));
  final tLat = _finiteMean(pairs.map((p) => p.target.latitude));
  final tLon = _finiteMean(pairs.map((p) => p.target.longitude));
  if (sx == null || sy == null || tLat == null || tLon == null) return null;
  final sourceOrigin = Offset(sx, sy);
  final targetOrigin = LatLng(tLat, tLon);
  final fit = solveGeoref([
    for (final pair in pairs)
      (
        x: pair.source.dx - sx,
        y: pair.source.dy - sy,
        e: _latLngToLocalMeters(pair.target, targetOrigin).dx,
        n: _latLngToLocalMeters(pair.target, targetOrigin).dy,
      ),
  ]);
  if (fit == null) return null;
  return _SimilarityFit(
    sourceOrigin: sourceOrigin,
    targetOrigin: targetOrigin,
    a: fit.m11,
    b: fit.m21,
    m12: fit.m12,
    m22: fit.m22,
    affine: fit.affine,
    scale: math.sqrt(fit.m11 * fit.m11 + fit.m21 * fit.m21),
    rmsErrorMeters: fit.rms,
  );
}

/// New georeferences use the shared automatic Helmert/Affine/Polynomial/TPS
/// engine. This is intentionally separate from the legacy restore path above.
_SimilarityFit? _fitAdvancedTransform(List<DxfControlPair> pairs,
    {GeorefModel? model, bool strict = true}) {
  if (pairs.length < 2) return null;
  final sx = _finiteMean(pairs.map((p) => p.source.dx));
  final sy = _finiteMean(pairs.map((p) => p.source.dy));
  final tLat = _finiteMean(pairs.map((p) => p.target.latitude));
  final tLon = _finiteMean(pairs.map((p) => p.target.longitude));
  if (sx == null || sy == null || tLat == null || tLon == null) return null;
  final targetOrigin = LatLng(tLat, tLon);
  final samples = <GcpSample>[
    for (final pair in pairs)
      (
        x: pair.source.dx,
        y: pair.source.dy,
        e: _latLngToLocalMeters(pair.target, targetOrigin).dx,
        n: _latLngToLocalMeters(pair.target, targetOrigin).dy,
      ),
  ];
  final modelFit = fitGeorefTransform(samples, model: model, strict: strict);
  if (modelFit == null) return null;
  return _SimilarityFit(
    sourceOrigin: Offset(sx, sy),
    targetOrigin: targetOrigin,
    a: 1,
    b: 0,
    scale: 1,
    affine: modelFit.model != GeorefModel.helmert,
    model: modelFit,
    rmsErrorMeters: modelFit.rms,
  );
}

/// The fit that rebuilds a saved georeference.
_SimilarityFit? _restoreFit(List<DxfControlPair> pairs, GeorefModel? model) {
  if (pairs.length < 2) return null;
  return model == null
      ? _fitSimilarityTransform(pairs)
      : _fitAdvancedTransform(pairs, model: model, strict: false);
}

/// Source-to-map function of a georeferenced layer, identical to the one that
/// places its geometry. Null when the layer has no usable control pairs.
LatLng Function(Offset source)? layerGeorefMapper(MapLayer layer) {
  final fit = _restoreFit(
    layer.dxfControlPairs.where((p) => p.active).toList(),
    layer.dxfTransformModel,
  );
  if (fit == null) return null;
  final rotation = layer.dxfExtraRotationDeg * math.pi / 180.0;
  return (source) => fit.transform(source, extraRotationRad: rotation);
}

/// [metres] east (dx) and north (dy) of [origin], as used by the map.
LatLng offsetByMetres(LatLng origin, Offset metres) =>
    _localMetersToLatLng(metres, origin);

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
  Future<String> Function(String sourcePath, String displayName)?
      onPersistImportedFile,
}) {
  // FIX66: no floating "Import Map / CAD Layer" popup card any more. The Map
  // Layers sheet (+ Import) and the side drawer (Import Layer) open the
  // auto-detecting file picker directly.
  final sheet = _ImportSheet(
    lm: lm,
    host: context,
    onLoaded: onLoaded,
    onNeedsGeoreference: onNeedsGeoreference,
    initialImageBounds: initialImageBounds,
    onPersistImportedFile: onPersistImportedFile,
  );
  return sheet._pickAndImport(
    context,
    _ImportSheet._supportedExts,
    'Map / CAD',
    popFirst: false,
  );
}

/// Imports a file received from Android "Open with" through the same path as
/// the in-app picker.
Future<void> importFileFromPath(
  BuildContext context,
  LayerManager lm,
  String path,
  String name, {
  Future<bool> Function(MapLayer layer)? onNeedsGeoreference,
}) {
  final sheet = _ImportSheet(
    lm: lm,
    host: context,
    onNeedsGeoreference: onNeedsGeoreference,
  );
  return sheet._importPath(ScaffoldMessenger.of(context), path, name,
      _ImportSheet._supportedExts, 'Map / CAD');
}

// Pure top-level isolate workers (FIX68: zero `this`/`State`/`BuildContext` capture).
Uint8List _fix67ProcessPdfPixels(Map<String, Object?> args) {
  final pixels = args['pixels']! as Uint8List;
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
          (pixels[i] * 299 + pixels[i + 1] * 587 + pixels[i + 2] * 114) ~/ 1000;
      if (lum > 240) {
        pixels[i + 3] = 0;
      }
    }
  } else {
    // Classic cadastral B&W scan -> crisp high-contrast neon yellow ink.
    for (var i = 0; i < pixels.length; i += 4) {
      final lum =
          (pixels[i] * 299 + pixels[i + 1] * 587 + pixels[i + 2] * 114) ~/ 1000;
      final ink = 255 - lum;
      pixels[i] = 255;
      pixels[i + 1] = 238;
      pixels[i + 2] = 60;
      pixels[i + 3] = ink < 20 ? 0 : (pixels[i + 3] * ink ~/ 255);
    }
  }
  return pixels;
}

class _ImportSheet extends StatelessWidget {
  const _ImportSheet({
    required this.lm,
    required this.host,
    this.onLoaded,
    this.onNeedsGeoreference,
    this.initialImageBounds,
    this.onPersistImportedFile,
  });

  final LayerManager lm;
  final BuildContext host;
  final VoidCallback? onLoaded;
  final Future<bool> Function(MapLayer layer)? onNeedsGeoreference;
  final LatLngBounds? initialImageBounds;
  final Future<String> Function(String sourcePath, String displayName)?
      onPersistImportedFile;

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

  String _extractExt(String name, String path) {
    String extOf(String value) {
      final base = value.split(RegExp(r'[/\\]')).last.trim();
      final dot = base.lastIndexOf('.');
      return dot > 0 && dot < base.length - 1
          ? base.substring(dot + 1).toLowerCase().trim()
          : '';
    }

    final nameExt = extOf(name);
    final pathExt = extOf(path);
    // Android document providers can report a display name ending in .zip
    // while the resolved readable path points to the actual .dxf file.
    // Prefer whichever candidate is a format this importer really supports.
    if (_supportedExts.contains(nameExt)) return nameExt;
    if (_supportedExts.contains(pathExt)) return pathExt;
    return nameExt.isNotEmpty ? nameExt : pathExt;
  }

  Future<void> _pickAndImport(
    BuildContext ctx,
    Set<String> allowedExts,
    String categoryLabel, {
    bool popFirst = true, // FIX66
  }) async {
    final messenger = ScaffoldMessenger.of(host);
    if (popFirst && ctx.mounted) {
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
        SurveyToast.show(
          messenger,
          'File picker failed: ${_errText(e)}',
          severity: DiagnosticSeverity.error,
        );
      }
      return;
    }
    if (res == null || res.files.isEmpty || !host.mounted) return;

    final file = res.files.single;
    final pickedPath = file.path;
    if (pickedPath == null) {
      SurveyToast.show(
        messenger,
        'Selected file has no readable path.',
        severity: DiagnosticSeverity.error,
      );
      return;
    }
    final name = file.name.isNotEmpty
        ? file.name
        : pickedPath.split(RegExp(r'[/\\]')).last;
    await _importPath(messenger, pickedPath, name, allowedExts, categoryLabel);
  }

  Future<void> _importPath(
    ScaffoldMessengerState messenger,
    String sourcePath,
    String name,
    Set<String> allowedExts,
    String categoryLabel,
  ) async {
    String path = sourcePath;
    if (onPersistImportedFile != null) {
      try {
        path = await onPersistImportedFile!(path, name);
      } catch (_) {
        // Fallback to original path if copying fails.
      }
    }
    final ext = _extractExt(name, path);

    if (!allowedExts.contains(ext) && !_supportedExts.contains(ext)) {
      SurveyToast.show(
        messenger,
        'Unsupported file ".${ext.isEmpty ? 'unknown' : ext}" for $categoryLabel.',
        severity: DiagnosticSeverity.warning,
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
                    Icon(Icons.info_outline, color: SurveyTheme.cyan),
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
        SurveyToast.show(
          messenger,
          'Import failed: ${_errText(e)}',
          severity: DiagnosticSeverity.error,
        );
      }
      return;
    }

    if (!host.mounted || layer == null) return;
    final imported = layer;
    imported
      ..sourcePath = path // FIX66: linked to active project
      ..utmZone = SurveySettings.zone
      ..utmNorth = SurveySettings.north;

    final impWarnings =
        imported.compactDataset?.importWarnings ?? const <String>[];
    for (final w in impWarnings) {
      SurveyAI.warn('Import Warning', w, source: 'Import');
    }
    if (impWarnings.isNotEmpty && host.mounted) {
      SurveyToast.show(
        messenger,
        impWarnings.first,
        severity: DiagnosticSeverity.warning,
      );
    }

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
      SurveyToast.show(messenger, msg);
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
    ScaffoldMessengerState messenger, {
    int? forcePage, // FIX66
  }) async {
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

    List<PdfPageInfo> pages;
    try {
      pages = await _readPagesAsync(bytes);
    } catch (_) {
      pages = const <PdfPageInfo>[];
    }
    if (!ctx.mounted) return null;
    var page = 1;
    if (forcePage != null && forcePage >= 1 && forcePage <= pages.length) {
      page = forcePage;
    } else if (pages.length > 1) {
      final picked = await _askPdfPage(ctx, pages.length);
      if (picked == null || !ctx.mounted) return null;
      page = picked;
    }
    final info = pages.isEmpty ? null : pages[page - 1];

    // Smart GeoPDF check, limited to the chosen page when there are several.
    ({
      LatLngBounds bounds,
      LatLng topLeft,
      LatLng bottomLeft,
      LatLng bottomRight,
    })? geoPdf;
    try {
      final geoBytes = pages.length > 1 && info != null
          ? latin1.encode(info.geoText)
          : bytes;
      geoPdf = await Isolate.run(() => detectGeoPdfBounds(geoBytes));
    } catch (_) {
      geoPdf = null;
    }

    // Unknown page tree: never merge pages; fall through to the raster path.
    CompactVectorDataset? nativeVec;
    if (info != null) {
      try {
        nativeVec = await _busy<CompactVectorDataset?>(
          ctx,
          'Extracting vector CAD lines...',
          () =>
              _extractPageAsync(bytes, pages.length > 1 ? info.streams : null),
        );
      } catch (e) {
        nativeVec = null;
        debugPrint('PDF vector extract failed: $e');
      }
    }
    if (!ctx.mounted) return null;
    debugPrint('PDF nativeVec lineCount = ${nativeVec?.lineCount}');
    // debug snackbar removed
    if (nativeVec != null && nativeVec.lineCount >= 18) {
      CompactVectorDataset finalDs = nativeVec;
      if (geoPdf != null) {
        finalDs = nativeVec
            .transformToGeographic(_geoPdfMapper(geoPdf, _pdfFrame(info)));
      }
      final layer = MapLayer(
        id: lm.nextId(),
        name: pages.length > 1 ? '$name (p.$page)' : name,
        kind: LayerKind.vector,
      )
        ..compactDataset = finalDs
        ..coordSystem = geoPdf != null ? 'GeoPDF' : finalDs.coordSystem
        ..isLocalDxf = finalDs.isLocal
        ..dxfGeoreferenced = !finalDs.isLocal
        ..isGeoPdf = geoPdf != null
        ..extent = finalDs.geoBounds
        ..opacity = 0.92;
      return layer;
    }

    // FIX68 Step 2: Scanned PDF fallback — render high-res (3400px–4096px).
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

    if (pages.length <= 1 && pageSizes.length > 1) {
      if (forcePage != null &&
          forcePage >= 1 &&
          forcePage <= pageSizes.length) {
        page = forcePage;
      } else {
        final picked = await _askPdfPage(ctx, pageSizes.length);
        if (picked == null || !ctx.mounted) return null;
        page = picked;
      }
    }
    page = math.min(page, pageSizes.length);

    final sz = pageSizes[page - 1];
    final maxDim = math.max(sz.width, sz.height);
    final targetDpi =
        (_pdfPageScanDpi * _maxPdfImageDimension / math.max(1, maxDim))
            .toDouble();

    final png = await _busy<Uint8List>(
      ctx,
      'Rendering PDF page $page (HD)...',
      () => _renderPdfWithFallback(bytes, page - 1, targetDpi),
    );
    if (!ctx.mounted) return null;
    if (png.length < 24) throw StateError('Rendered PDF image is empty.');
    final head = ByteData.sublistView(png, 16, 24); // PNG IHDR size
    final imageSize =
        Size(head.getUint32(0).toDouble(), head.getUint32(4).toDouble());
    final pixelFrame = _pdfFrame(info, imageSize);

    // FIX68 Step 3: Try ridge-skeletonization + DP vectorization on monochrome scans.
    final tracedVec = await _busy<CompactVectorDataset?>(
      ctx,
      'Vectorizing scan lines...',
      () => _tryVectorizePng(png),
    );
    if (!ctx.mounted) return null;
    if (tracedVec != null && tracedVec.lineCount >= 15) {
      CompactVectorDataset finalDs = tracedVec;
      if (geoPdf != null) {
        finalDs =
            tracedVec.transformToGeographic(_geoPdfMapper(geoPdf, pixelFrame));
      }
      return MapLayer(
        id: lm.nextId(),
        name: pageSizes.length > 1 ? '$name (p.$page)' : name,
        kind: LayerKind.vector,
      )
        ..compactDataset = finalDs
        ..coordSystem = geoPdf != null ? 'GeoPDF' : finalDs.coordSystem
        ..isLocalDxf = finalDs.isLocal
        ..dxfGeoreferenced = !finalDs.isLocal
        ..isGeoPdf = geoPdf != null
        ..extent = finalDs.geoBounds
        ..opacity = 0.92;
    }

    // Color photo/aerial PDF fallback — crisp transparent PNG.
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
      // Extend the viewport georeference to the full rendered page.
      final at = _geoPdfMapper(geoPdf, pixelFrame);
      final tl = at(Offset(0, imageSize.height));
      final bl = at(Offset.zero);
      final br = at(Offset(imageSize.width, 0));
      final bounds = LatLngBounds.fromPoints(
          [tl, bl, br, at(Offset(imageSize.width, imageSize.height))]);
      layer
        ..isGeoPdf = true
        ..coordSystem = 'GeoPDF'
        ..imageBounds = bounds
        ..imageTopLeft = tl
        ..imageBottomLeft = bl
        ..imageBottomRight = br
        ..extent = bounds;
    }
    return layer;
  }

  Future<CompactVectorDataset?> _tryVectorizePng(Uint8List png) async {
    final codec = await ui.instantiateImageCodec(png);
    final frame = await codec.getNextFrame();
    final source = frame.image;
    try {
      final data = await source.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) return null;
      final raw = Uint8List.fromList(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
      return await Isolate.run(() => vectorizeRasterToDatasetIsolate({
            'pixels': raw,
            'width': source.width,
            'height': source.height,
          }));
    } catch (_) {
      return null;
    } finally {
      source.dispose();
      codec.dispose();
    }
  }

  Future<int?> _askPdfPage(BuildContext ctx, int count) async {
    final c = TextEditingController(text: '1');
    try {
      return await showDialog<int>(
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
    } finally {
      c.dispose();
    }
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
      final processed =
          await Isolate.run(() => _fix67ProcessPdfPixels({'pixels': raw}));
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
                  child: const Icon(Icons.layers,
                      color: SurveyTheme.cyan, size: 20),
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
                  icon:
                      const Icon(Icons.close, color: SurveyTheme.textSecondary),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const SizedBox(height: 10),
            _tile(
              context,
              icon: Icons.file_open_outlined,
              color: SurveyTheme.cyan,
              title: 'Any Supported File (Auto-Detect)',
              subtitle:
                  '.pdf · .dxf · .dwg · .kml · .kmz · .geojson · .mbtiles · .jpg · .png',
              exts: _supportedExts,
              label: 'Map / CAD',
              highlight: true,
            ),
            const SizedBox(height: 4),
            _tile(
              context,
              icon: Icons.architecture,
              color: SurveyTheme.cyan,
              title: 'AutoCAD DXF / DWG',
              subtitle: 'CAD drawing, placed automatically or with 2 points',
              exts: const {'dxf', 'dwg'},
              label: 'CAD',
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
          style:
              const TextStyle(fontSize: 11, color: SurveyTheme.textSecondary),
        ),
        trailing: Icon(Icons.chevron_right, color: color.withOpacity(0.8)),
        onTap: () => _pickAndImport(ctx, exts, label),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Interactive 2-Point Georeferencing Tool (Opacity Slider)
// ---------------------------------------------------------------------------

class _InteractiveGeorefPage extends StatefulWidget {
  const _InteractiveGeorefPage({
    required this.layer,
    required this.savedPoints,
    required this.savedNames,
    required this.existingLayers,
    required this.initialCenter,
    this.rover,
    required this.fix,
    required this.isRtkFixed,
    this.fixListenable,
  });

  final MapLayer layer;
  final List<LatLng> savedPoints;
  final List<String> savedNames;
  final List<MapLayer> existingLayers;
  final LatLng initialCenter;
  final LatLng? rover;
  final GnssFix fix;
  final bool Function() isRtkFixed;
  final ValueListenable<GnssFix>? fixListenable;

  @override
  State<_InteractiveGeorefPage> createState() => _InteractiveGeorefPageState();
}

class _InteractiveGeorefPageState extends State<_InteractiveGeorefPage> {
  final TransformationController _sourceCtrl = TransformationController();
  final MapController _mapCtrl = MapController();
  final GlobalKey _sourceKey = GlobalKey();
  final List<DxfControlPair> _pairs = [];
  GeorefModel? _chosenModel; // null = automatic model by active GCP count
  bool _showGcpTable = false;
  bool _showAdjustPanel = false;
  bool _editingActive = true;

  List<DxfControlPair> get _activePairs =>
      _pairs.where((p) => p.active).toList(growable: false);

  int _tab = 0; // 0 = Pick on Plan, 1 = Align on Satellite
  Offset? _pendingSource;
  Offset? _sourceSnapNorm;
  LatLng? _pendingTarget;
  bool _snapEnabled = true;
  double _overlayOpacity = 0.72;
  double _extraRotationDeg = 0.0;
  LatLng _center = const LatLng(25.99, 86.46);
  double _zoom = 17.5;
  String? _snapBadge;
  String? _error;
  Size _planViewport = Size.zero;
  MemoryImage? _planOverlay; // DXF bitmap for the satellite preview
  // Per-vertex preview for curved models (Polynomial 2 / TPS).
  CompactVectorDataset? _warpPreview;
  String _warpKey = '';
  bool _rotating = false;

  bool get _isLocalVector =>
      widget.layer.isLocalDxf && widget.layer.compactDataset != null;

  double get _sourceAspect {
    if (_isLocalVector) {
      final b = widget.layer.compactDataset!.localBounds;
      if (b.width > 0 && b.height > 0) {
        final r = b.width / b.height;
        if (r.isFinite && r > 0) return r;
      }
      return 1.0;
    }
    return widget.layer.imageAspectRatio > 0
        ? widget.layer.imageAspectRatio
        : 1.0;
  }

  Rect get _vectorBounds => _isLocalVector
      ? widget.layer.compactDataset!.localBounds
      : const Rect.fromLTWH(0, 0, 1, 1);

  @override
  void initState() {
    super.initState();
    _center = widget.rover ?? widget.initialCenter;
    _overlayOpacity = widget.layer.opacity.clamp(0.15, 1.0);
    if (_isLocalVector) unawaited(_buildPlanOverlay());
  }

  /// Rebuilt only when the pins, model or rotation change; the old geometry
  /// is kept while the rotation slider is being dragged.
  CompactVectorDataset _warpedPreview(_SimilarityFit fit, double extraRad) {
    final key = [
      fit.model!.model.name,
      extraRad,
      for (final p in _activePairs) '${p.source}>${p.target}',
    ].join('|');
    final cached = _warpPreview;
    if (cached != null && (key == _warpKey || _rotating)) return cached;
    _warpKey = key;
    return _warpPreview = georefVectorDataset(widget.layer.compactDataset!,
        (s) => fit.transform(s, extraRotationRad: extraRad));
  }

  Future<void> _buildPlanOverlay() async {
    final png = await renderDxfOverviewPng(widget.layer.compactDataset!,
        color: SurveyTheme.cyan);
    if (!mounted || png == null) return;
    setState(() => _planOverlay = MemoryImage(png));
  }

  @override
  void dispose() {
    _planOverlay?.evict();
    _sourceCtrl.dispose();
    _mapCtrl.dispose();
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

  void _commitSourceAt(Offset local) {
    // local is scene coordinates (from _sourceCtrl.toScene). Normalize
    // directly against the drawing's own bounds so the result is
    // zoom-independent (QGIS behaviour).
    final rb = _sourceKey.currentContext?.findRenderObject();
    if (rb is! RenderBox || !rb.hasSize) return;
    // toScene gives coordinates in the zoomed AspectRatio child.
    // drawW/drawH (rb.size) are also in the zoomed space, so they match.
    final drawW = rb.size.width;
    final drawH = rb.size.height;
    final nx = (local.dx / math.max(1e-9, drawW)).clamp(0.0, 1.0);
    final nyTopDown = (local.dy / math.max(1e-9, drawH)).clamp(0.0, 1.0);
    var srcPt = _isLocalVector
        ? Offset(
            _vectorBounds.left + nx * _vectorBounds.width,
            _vectorBounds.bottom - nyTopDown * _vectorBounds.height,
          )
        : _normToSource(Offset(nx, nyTopDown));
    Offset? snapNorm;

    if (_snapEnabled && _isLocalVector) {
      final b = _vectorBounds;
      final drawW = rb.size.width;
      final drawH = rb.size.height;
      const snapRadiusPx = 12.0;
      final tolX = snapRadiusPx * b.width / math.max(1e-9, drawW);
      final tolY = snapRadiusPx * b.height / math.max(1e-9, drawH);
      final snapped = widget.layer.compactDataset!
          .findNearestLocalVertex(srcPt, tolX, tolY);
      if (snapped != null) {
        final dxPx = (snapped.dx - srcPt.dx) * drawW / b.width;
        final dyPx = (snapped.dy - srcPt.dy) * drawH / b.height;
        if (dxPx * dxPx + dyPx * dyPx <= snapRadiusPx * snapRadiusPx) {
          srcPt = snapped;
          snapNorm = _sourceToNorm(snapped);
        }
      }
    }

    setState(() {
      _pendingSource = srcPt;
      _sourceSnapNorm = snapNorm;
      _error = null;
      // FIX68: Stay on 1. Plan so user inspects/fine-tunes with loupe; advance only on OK.
    });
  }

  LatLng _snapTargetOnSatellite(LatLng raw) =>
      georefSatelliteTargetCoordinate(raw);

  void _handleSatelliteTap(LatLng tapPoint) {
    final pending = _pendingSource;
    if (pending == null) {
      setState(() => _error = 'First pick a corner on the "Plan Source" tab.');
      return;
    }
    setState(() {
      _pendingTarget = _snapTargetOnSatellite(tapPoint);
      _snapBadge = null;
      _error = null;
      // FIX68: Stay on 2. Satellite so user inspects/fine-tunes with loupe; commit only on OK.
    });
  }

  double _rmsOf(_SimilarityFit fit) {
    final usedPairs = _activePairs;
    final errors =
        fit.residuals(usedPairs, _extraRotationDeg * math.pi / 180.0);
    return math
        .sqrt(errors.fold<double>(0, (a, e) => a + e * e) / errors.length);
  }

  /// Puts a confirmed pair back into the pickers so it can be moved.
  void _editPair(int index) {
    if (_pendingSource != null) {
      setState(() => _error = 'Finish the current point first.');
      return;
    }
    setState(() {
      final pair = _pairs.removeAt(index);
      _pendingSource = pair.source;
      _sourceSnapNorm = _sourceToNorm(pair.source);
      _pendingTarget =
          null; // Re-pick target through any of the four target modes.
      _editingActive = pair.active;
      _snapBadge = null;
      _tab = 0;
      _error = null;
    });
  }

  void _confirmGeorefStep() {
    if (_tab == 0) {
      if (_pendingSource == null) return;
      setState(() {
        _tab = 1;
        _error = null;
      });
      return;
    }
    final src = _pendingSource;
    final dst = _pendingTarget;
    if (src == null || dst == null) return;
    setState(() {
      _pairs.add(
          DxfControlPair(source: src, target: dst, active: _editingActive));
      _editingActive = true;
      _pendingSource = null;
      _sourceSnapNorm = null;
      _pendingTarget = null;
      _error = null;
      _tab = 0; // QGIS workflow: return to Source Canvas for the next GCP.
    });
  }

  Future<void> _captureLiveRtkTarget() async {
    if (_pendingSource == null) {
      setState(() => _error = 'पहले Source Canvas पर GCP pin करें।');
      return;
    }
    final fix = widget.fixListenable?.value ?? widget.fix;
    if (fix.lat == null ||
        fix.lon == null ||
        !fix.lat!.isFinite ||
        !fix.lon!.isFinite ||
        fix.lat!.abs() > 90 ||
        fix.lon!.abs() > 180) {
      setState(() => _error = 'Live GNSS coordinate उपलब्ध नहीं है।');
      return;
    }
    if (!widget.isRtkFixed()) {
      final use = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('RTK Fixed नहीं है'),
          content: const Text(
            'वर्तमान GNSS position survey-grade RTK Fixed नहीं है। '
            'बेहतर विकल्प: RTK Fixed होने तक प्रतीक्षा करें, Satellite Map से point चुनें, '
            'Saved RTK Point इस्तेमाल करें, या verified coordinate manually डालें। '
            'क्या आप फिर भी मौजूदा GNSS coordinate इस्तेमाल करना चाहते हैं?',
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Use Anyway')),
          ],
        ),
      );
      if (use != true || !mounted) return;
    }
    setState(() {
      _pendingTarget = LatLng(fix.lat!, fix.lon!);
      _snapBadge =
          widget.isRtkFixed() ? 'LIVE RTK FIXED' : 'LIVE GNSS (NOT FIXED)';
      _tab = 1;
      _error = null;
    });
  }

  Future<void> _selectSavedRtkTarget() async {
    final source = _pendingSource;
    if (source == null) {
      setState(() => _error = 'पहले Source Canvas पर GCP pin करें।');
      return;
    }
    if (widget.savedPoints.isEmpty) {
      setState(() => _error = 'कोई Saved RTK Point उपलब्ध नहीं है।');
      return;
    }
    final selected = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Saved RTK Points'),
        content: SizedBox(
          width: double.maxFinite,
          height: math.min(420, widget.savedPoints.length * 64.0),
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: widget.savedPoints.length,
            itemBuilder: (_, i) {
              final point = widget.savedPoints[i];
              final name = i < widget.savedNames.length
                  ? widget.savedNames[i]
                  : 'P${i + 1}';
              return ListTile(
                dense: true,
                leading: const Icon(Icons.gps_fixed, color: SurveyTheme.cyan),
                title: Text(name),
                subtitle: Text(
                    '${point.latitude.toStringAsFixed(7)}, ${point.longitude.toStringAsFixed(7)}'),
                onTap: () => Navigator.pop(ctx, i),
              );
            },
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))
        ],
      ),
    );
    if (selected == null || !mounted || selected >= widget.savedPoints.length)
      return;
    setState(() {
      _pairs.add(DxfControlPair(
          source: source,
          target: widget.savedPoints[selected],
          active: _editingActive));
      _editingActive = true;
      _pendingSource = null;
      _pendingTarget = null;
      _sourceSnapNorm = null;
      _error = null;
      _tab = 0;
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
          title: Text('Target #${_pairs.length + 1}'),
          content: SizedBox(
            width: double.infinity,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SegmentedButton<bool>(
                    segments: [
                      ButtonSegment(
                          value: true, label: const Text('Easting / Northing')),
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
                      decoration:
                          const InputDecoration(labelText: 'Easting (m)'),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: nCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration:
                          const InputDecoration(labelText: 'Northing (m)'),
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
                  if (widget.rover != null) ...[
                    const SizedBox(height: 8),
                    TextButton.icon(
                      icon: const Icon(Icons.my_location, size: 16),
                      label: const Text('Use last rover position (not live)'),
                      onPressed: () => Navigator.pop(ctx, widget.rover),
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
                        style: const TextStyle(
                            color: SurveyTheme.alertRed, fontSize: 12),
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
                    setDlg(() => err = 'Invalid Easting / Northing.');
                    return;
                  }
                  Navigator.pop(
                      ctx,
                      utmToLatLng(
                          e, n, SurveySettings.zone, SurveySettings.north));
                } else {
                  final lat = double.tryParse(latCtrl.text.trim());
                  final lon = double.tryParse(lonCtrl.text.trim());
                  if (lat == null ||
                      lon == null ||
                      lat.abs() > 90 ||
                      lon.abs() > 180) {
                    setDlg(() => err = 'Invalid Lat / Lon values.');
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
      _pairs.add(DxfControlPair(
          source: pending, target: chosen, active: _editingActive));
      _editingActive = true;
      _pendingSource = null;
      _sourceSnapNorm = null;
      _error = null;
      _tab = 0; // QGIS workflow: return to Source Canvas for the next GCP.
    });
  }

  Future<void> _apply() async {
    final fit = _fitAdvancedTransform(_activePairs, model: _chosenModel);
    if (fit == null) {
      const err = 'Pins are duplicate, in one line, or do not suit this model. '
          'Move a pin or add one off the line.';
      SurveyAI.error('Georeference Error', err, source: 'Georef');
      setState(() => _error = err);
      return;
    }
    final usedPairs = _activePairs;
    final errors =
        fit.residuals(usedPairs, _extraRotationDeg * math.pi / 180.0);
    final rms =
        math.sqrt(errors.fold<double>(0, (a, e) => a + e * e) / errors.length);
    final maxResidual =
        errors.fold<double>(0, (max, value) => value > max ? value : max);
    if (rms > 0.5 || maxResidual > 0.5) {
      final apply = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text(
              'RMS ${rms.toStringAsFixed(2)} m • Max ${maxResidual.toStringAsFixed(2)} m'),
          content: SingleChildScrollView(
            child: Text([
              for (var i = 0; i < errors.length; i++)
                'Pin ${i + 1}: ${errors[i].toStringAsFixed(2)} m'
            ].join('\n')),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(d, false),
                child: const Text('Fix pins')),
            FilledButton(
                onPressed: () => Navigator.pop(d, true),
                child: const Text('Apply anyway')),
          ],
        ),
      );
      if (apply != true || !mounted) return;
    }
    SurveyAI.checkGeorefRms(rms, layerName: widget.layer.name);
    SurveyAudit.auditGeorefControl(
      targets: usedPairs.map((p) => p.target).toList(),
      rmsMeters: rms,
      layerName: widget.layer.name,
    ); // FIX70
    final extraRad = _extraRotationDeg * math.pi / 180.0;
    LatLng xform(Offset s) => fit.transform(s, extraRotationRad: extraRad);

    try {
      if (_isLocalVector) {
        final ds = georefVectorDataset(widget.layer.compactDataset!, xform);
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
      widget.layer.dxfExtraRotationDeg = _extraRotationDeg; // FIX66
      // Save the model that was actually used, also in Automatic mode, so
      // reopening the project rebuilds exactly the same fit.
      final fitted = fit.model;
      if (fitted == null) {
        setState(() => _error = 'Georeference transform model उपलब्ध नहीं है।');
        return;
      }
      widget.layer.dxfTransformModel = fitted.model;
      Navigator.of(context).pop(true);
    } catch (e) {
      setState(() => _error = 'Could not apply georeference: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final fit = _activePairs.length >= 2
        ? _fitAdvancedTransform(_activePairs, model: _chosenModel)
        : null;
    final extraRad = _extraRotationDeg * math.pi / 180.0;
    final residuals =
        fit?.residuals(_activePairs, extraRad) ?? const <double>[];
    final rms = residuals.isEmpty
        ? 0.0
        : math.sqrt(
            residuals.fold<double>(0, (sum, value) => sum + value * value) /
                residuals.length);
    final maxResidual =
        residuals.fold<double>(0, (max, value) => value > max ? value : max);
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
            tooltip:
                _snapEnabled ? '12px Corner Snap ON' : '12px Corner Snap OFF',
            icon: Icon(
              Icons.attractions,
              color: _snapEnabled ? SurveyTheme.cyan : SurveyTheme.textMuted,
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
                          _pendingSource != null
                              ? '2. Tap Target!'
                              : '2. Satellite',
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
                      : (_pendingSource != null
                          ? Icons.gps_fixed
                          : Icons.layers),
                  size: 15,
                  color: _pendingSource != null
                      ? SurveyTheme.cyan
                      : SurveyTheme.cyan,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _error ??
                        (_tab == 0
                            ? 'Tap corner #${_pairs.length + 1} on the plan (pinch to zoom)'
                            : _pendingSource != null
                                ? 'Tap matching point #${_pairs.length + 1} on Satellite'
                                : canApply
                                    ? 'Preview aligned! Adjust opacity/rotation & Apply'
                                    : _activePairs.length >= 2
                                        ? 'Bad pin layout. Move or add a pin'
                                        : 'Add ${2 - _activePairs.length} more pair(s) from the Plan tab'),
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: _error != null
                          ? SurveyTheme.alertRed
                          : SurveyTheme.textPrimary,
                    ),
                  ),
                ),
                if ((_tab == 0 && _pendingSource == null) ||
                    (_tab == 1 && _pendingTarget == null)) ...[
                  SizedBox(
                    height: 44,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(children: [
                        TextButton.icon(
                          style: TextButton.styleFrom(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 3),
                              minimumSize: const Size(38, 44)),
                          onPressed: () => setState(() {
                            _tab = 1;
                            _error = null;
                          }),
                          icon: const Icon(Icons.satellite_alt, size: 16),
                          label:
                              const Text('Map', style: TextStyle(fontSize: 10)),
                        ),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 3),
                              minimumSize: const Size(38, 44)),
                          onPressed: _captureLiveRtkTarget,
                          icon: const Icon(Icons.gps_fixed, size: 17),
                          label: const Text('Live RTK',
                              style: TextStyle(fontSize: 10)),
                        ),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 3),
                              minimumSize: const Size(38, 44)),
                          onPressed: _selectSavedRtkTarget,
                          icon: const Icon(Icons.bookmark, size: 16),
                          label: const Text('Saved',
                              style: TextStyle(fontSize: 10)),
                        ),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 3),
                              minimumSize: const Size(38, 44)),
                          onPressed: _enterTargetManually,
                          icon: const Icon(Icons.edit_location_alt, size: 16),
                          label: const Text('Manual',
                              style: TextStyle(fontSize: 10)),
                        ),
                      ]),
                    ),
                  ),
                ],
                if ((_tab == 0 && _pendingSource != null) ||
                    (_tab == 1 &&
                        _pendingSource != null &&
                        _pendingTarget != null)) ...[
                  const SizedBox(width: 6),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: SurveyTheme.fixedGreen,
                      foregroundColor: Colors.black,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: _confirmGeorefStep,
                    child: const Text(
                      'OK',
                      style:
                          TextStyle(fontSize: 13, fontWeight: FontWeight.w900),
                    ),
                  ),
                ],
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
          // Transformation model selector: automatic by default, explicit QGIS models optional.
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            color: SurveyTheme.surface,
            child: Row(children: [
              const Icon(Icons.transform, size: 16, color: SurveyTheme.cyan),
              const SizedBox(width: 8),
              const Text('Transformation',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
              const SizedBox(width: 8),
              Expanded(
                  child: DropdownButtonHideUnderline(
                      child: DropdownButton<GeorefModel?>(
                isExpanded: true,
                value: _chosenModel,
                style: const TextStyle(
                    fontSize: 11, color: SurveyTheme.textPrimary),
                items: [
                  const DropdownMenuItem(
                      value: null,
                      child: Text('Automatic (2 Helmert / 3+ Affine)')),
                  for (final m in georefModelsFor(raster: !_isLocalVector))
                    DropdownMenuItem(
                        value: m,
                        child: Text(switch (m) {
                          GeorefModel.helmert =>
                            'Helmert / Similarity (2+ GCP)',
                          GeorefModel.affine => 'Affine (3+ GCP)',
                          GeorefModel.polynomial1 => 'Polynomial 1 (3+ GCP)',
                          GeorefModel.polynomial2 => 'Polynomial 2 (6+ GCP)',
                          GeorefModel.thinPlateSpline =>
                            'Thin Plate Spline (3+ GCP)',
                        })),
                ],
                onChanged: (v) => setState(() {
                  _chosenModel = v;
                  _error = null;
                }),
              ))),
            ]),
          ),
          // Collapsible GCP management table. Existing points remain in project format.
          if (_pairs.isNotEmpty)
            Container(
              color: SurveyTheme.bgElevated,
              child: Column(children: [
                InkWell(
                  onTap: () => setState(() => _showGcpTable = !_showGcpTable),
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                    child: Row(children: [
                      Icon(
                          _showGcpTable ? Icons.expand_less : Icons.expand_more,
                          size: 18),
                      const SizedBox(width: 6),
                      Text(
                          'GCP TABLE  •  ${_pairs.length} points  •  ${_activePairs.length} active',
                          style: const TextStyle(
                              fontSize: 11, fontWeight: FontWeight.w800)),
                      const Spacer(),
                      if (fit != null)
                        Text(
                            'RMS ${rms.toStringAsFixed(3)} m • Max ${maxResidual.toStringAsFixed(3)} m'
                            '${rms < 0.001 ? ' (check point se jaanchein)' : ''}',
                            style: const TextStyle(
                                fontSize: 10, color: SurveyTheme.fixedGreen)),
                    ]),
                  ),
                ),
                if (_showGcpTable)
                  SizedBox(
                    height: math.min(190.0, 54.0 + _pairs.length * 45.0),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: SingleChildScrollView(
                        child: DataTable(
                          headingRowHeight: 30,
                          dataRowMinHeight: 36,
                          dataRowMaxHeight: 44,
                          columnSpacing: 12,
                          horizontalMargin: 8,
                          columns: const [
                            DataColumn(label: Text('ID')),
                            DataColumn(label: Text('Source X, Y')),
                            DataColumn(label: Text('Target E, N')),
                            DataColumn(label: Text('dX / dY (m)')),
                            DataColumn(label: Text('Active')),
                            DataColumn(label: Text('Actions')),
                          ],
                          rows: [
                            for (var i = 0; i < _pairs.length; i++)
                              DataRow(cells: [
                                DataCell(Text('P${i + 1}')),
                                DataCell(Text(
                                    '${_pairs[i].source.dx.toStringAsFixed(3)}, ${_pairs[i].source.dy.toStringAsFixed(3)}')),
                                DataCell(Text(
                                    '${toUtm(_pairs[i].target.latitude, _pairs[i].target.longitude, SurveySettings.zone, north: SurveySettings.north).dx.toStringAsFixed(3)}, ${toUtm(_pairs[i].target.latitude, _pairs[i].target.longitude, SurveySettings.zone, north: SurveySettings.north).dy.toStringAsFixed(3)}')),
                                DataCell(Text(() {
                                  if (fit == null) return 'N/A';
                                  final predicted = fit.transform(
                                      _pairs[i].source,
                                      extraRotationRad:
                                          _extraRotationDeg * math.pi / 180.0);
                                  final d = _latLngToLocalMeters(
                                      predicted, _pairs[i].target);
                                  return '${d.dx.toStringAsFixed(3)} / ${d.dy.toStringAsFixed(3)}';
                                }())),
                                DataCell(Checkbox(
                                    value: _pairs[i].active,
                                    onChanged: (v) => setState(() {
                                          final p = _pairs[i];
                                          _pairs[i] = DxfControlPair(
                                              source: p.source,
                                              target: p.target,
                                              active: v ?? true);
                                        }))),
                                DataCell(Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                          tooltip: 'Edit GCP',
                                          visualDensity: VisualDensity.compact,
                                          icon: const Icon(Icons.edit_outlined,
                                              size: 17),
                                          onPressed: () => _editPair(i)),
                                      IconButton(
                                          tooltip: 'Delete GCP',
                                          visualDensity: VisualDensity.compact,
                                          icon: const Icon(Icons.delete_outline,
                                              size: 17),
                                          onPressed: () => setState(() {
                                                _pairs.removeAt(i);
                                                _error = null;
                                              })),
                                    ])),
                              ]),
                          ],
                        ),
                      ),
                    ),
                  ),
              ]),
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
                  InkWell(
                    onTap: () =>
                        setState(() => _showAdjustPanel = !_showAdjustPanel),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          const Icon(Icons.tune,
                              size: 16, color: SurveyTheme.cyan),
                          const SizedBox(width: 6),
                          const Text('Adjust opacity / rotation',
                              style: TextStyle(
                                  fontSize: 12, fontWeight: FontWeight.w700)),
                          const Spacer(),
                          Icon(
                              _showAdjustPanel
                                  ? Icons.expand_less
                                  : Icons.expand_more,
                              size: 18),
                        ],
                      ),
                    ),
                  ),
                  if (_showAdjustPanel) ...[
                    Row(
                      children: [
                        const Icon(Icons.opacity,
                            size: 16, color: SurveyTheme.cyan),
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
                            onChanged: (v) =>
                                setState(() => _overlayOpacity = v),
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
                            color: SurveyTheme.cyan,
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
                              onChangeStart: (_) => _rotating = true,
                              onChanged: (v) =>
                                  setState(() => _extraRotationDeg = v),
                              onChangeEnd: (_) =>
                                  setState(() => _rotating = false),
                            ),
                          ),
                          if (_extraRotationDeg.abs() > 0.05)
                            TextButton(
                              style: TextButton.styleFrom(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 8),
                                minimumSize: const Size(48, 48),
                              ),
                              onPressed: () =>
                                  setState(() => _extraRotationDeg = 0.0),
                              child: const Text('0°',
                                  style: TextStyle(fontSize: 12)),
                            ),
                        ],
                      ),
                  ],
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
                                label: Text(
                                  'P${i + 1}',
                                  style: const TextStyle(fontSize: 11),
                                ),
                                deleteIcon: const Icon(Icons.close, size: 14),
                                tooltip: 'Edit point',
                                onPressed: () => _editPair(i),
                                onDeleted: () => setState(() {
                                  _pairs.removeAt(i);
                                  _error = null;
                                }),
                              ),
                            ),
                          if (fit != null)
                            Center(
                              child: Text(
                                '  ${fit.modelName}'
                                '  RMS: ${_rmsOf(fit).toStringAsFixed(2)} m  ('
                                '${fit.residuals(_activePairs, _extraRotationDeg * math.pi / 180.0).asMap().entries.map((e) => 'P${e.key + 1} ${e.value.toStringAsFixed(2)}').join(', ')})',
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
                          icon:
                              const Icon(Icons.check_circle_outlined, size: 18),
                          label: Text(
                            canApply
                                ? 'Apply & View on Map'
                                : _activePairs.length >= 2
                                    ? 'Fix pins'
                                    : 'Pick ${2 - _activePairs.length} Point${2 - _activePairs.length == 1 ? "" : "s"}',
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
          child: LayoutBuilder(
            builder: (context, constraints) {
              _planViewport = constraints.biggest;
              return _LoupePicker(
                enabled: true,
                tapToPick: false,
                fixedCenterPick: true,
                onPick: (p, size) {
                  _commitSourceAt(_sourceCtrl.toScene(p));
                },
                child: InteractiveViewer(
                  transformationController: _sourceCtrl,
                  minScale: 0.5,
                  // High zoom is required to pick cadastral corners precisely on
                  // large DXF plans. Detail rendering remains tile/region bounded.
                  maxScale: 500.0,
                  child: GestureDetector(
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: AspectRatio(
                        key: _sourceKey,
                        aspectRatio: _sourceAspect,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (_isLocalVector)
                              DxfPlanView(
                                dataset: widget.layer.compactDataset!,
                                controller: _sourceCtrl,
                                viewport: _planViewport,
                                highlightSource: _pendingSource,
                                controlPoints: [
                                  for (final p in _pairs) p.source
                                ],
                              )
                            else if (widget.layer.image != null)
                              Image(
                                image: widget.layer.image!,
                                fit: BoxFit.fill,
                                filterQuality: FilterQuality.high,
                              ),
                            if (!_isLocalVector)
                              CustomPaint(
                                painter: _ImageGeorefPinPainter(
                                  pins: [
                                    for (final p in _pairs)
                                      _sourceToNorm(p.source),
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
              ); // end _LoupePicker (plan)
            },
          ),
        ),
        // Compact QGIS-style zoom cluster (top-right, not covering map)
        Positioned(
          right: 8,
          top: 8,
          child: Column(
            mainAxisSize: MainAxisSize.min,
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
        // Add GCP action button (bottom-right)
        Positioned(
          right: 12,
          bottom: 12,
          child: FloatingActionButton.extended(
            heroTag: 'qgis_add_gcp_btn',
            onPressed: _pickCenterCrosshair,
            backgroundColor: const Color(0xFF00E676),
            foregroundColor: const Color(0xFF06110A),
            icon: const Icon(Icons.add_location_alt, size: 18),
            label: Text(
              'Add GCP #${_pairs.length + 1}',
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
            ),
          ),
        ),
      ],
    );
  }

  void _pickCenterCrosshair() {
    if (_planViewport == Size.zero) return;
    final centerPt = _planViewport.center(Offset.zero);
    final scenePt = _sourceCtrl.toScene(centerPt);
    _commitSourceAt(scenePt);
  }

  void _zoomSource(double factor) {
    final s = _sourceCtrl.value.getMaxScaleOnAxis();
    final target = (s * factor).clamp(0.5, 500.0);
    final c = _planViewport.center(Offset.zero);
    final ratio = target / s;
    final m = Matrix4.identity()
      ..translate(c.dx, c.dy)
      ..scale(ratio)
      ..translate(-c.dx, -c.dy);
    _sourceCtrl.value = m..multiply(_sourceCtrl.value);
  }

  Widget _buildSatelliteAlignView(_SimilarityFit? fit, double extraRad) {
    final previewWidgets = <Widget>[];
    final curved = fit?.model?.model;
    if (fit != null &&
        curved != null &&
        _isLocalVector &&
        georefNeedsVertexPreview(curved)) {
      previewWidgets.add(CompactVectorMapLayer(
        dataset: _warpedPreview(fit, extraRad),
        opacity: _overlayOpacity,
        lowPowerMode: false,
      ));
    } else if (fit != null) {
      _warpPreview = null;
      final ImageProvider? overlay =
          _isLocalVector ? _planOverlay : widget.layer.image;
      if (overlay != null) {
        final r = _isLocalVector
            ? _vectorBounds
            : Rect.fromLTRB(0, -1, _sourceAspect, 0);
        LatLng at(double x, double y) =>
            fit.transform(Offset(x, y), extraRotationRad: extraRad);
        previewWidgets.add(
          OverlayImageLayer(
            overlayImages: [
              RotatedOverlayImage(
                topLeftCorner: at(r.left, r.bottom),
                bottomLeftCorner: at(r.left, r.top),
                bottomRightCorner: at(r.right, r.top),
                imageProvider: overlay,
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
        _LoupePicker(
          enabled: true,
          onPick: (p, size) => _handleSatelliteTap(
              _loupeScreenToLatLng(p, size, _center, _zoom, 0.0)),
          child: FlutterMap(
            mapController: _mapCtrl,
            options: MapOptions(
              initialCenter: _center,
              initialZoom: _zoom,
              minZoom: 2,
              maxZoom: 28,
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
                urlTemplate:
                    'https://mt1.google.com/vt/lyrs=y&x={x}&y={y}&z={z}',
                userAgentPackageName: 'com.mfplus.survey',
                maxNativeZoom: 19,
                maxZoom: 28,
                tileProvider: NetworkTileProvider(),
              ),
              ...previewWidgets,
              if (widget.savedPoints.isNotEmpty)
                CircleLayer(
                  circles: [
                    for (final p in widget.savedPoints)
                      CircleMarker(
                        point: p,
                        radius: 5,
                        color: SurveyTheme.cyan,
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
              if (_pendingTarget != null)
                MarkerLayer(
                  markers: [
                    Marker(
                      point: _pendingTarget!,
                      width: 34,
                      height: 34,
                      child: IgnorePointer(
                        child: Container(
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: SurveyTheme.fixedGreen.withOpacity(0.88),
                            border: Border.all(color: Colors.white, width: 2.2),
                            boxShadow: const [
                              BoxShadow(blurRadius: 6, color: Colors.black54),
                            ],
                          ),
                          child: const Icon(
                            Icons.my_location,
                            size: 16,
                            color: Colors.black,
                          ),
                        ),
                      ),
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
                borderColor: SurveyTheme.cyan,
                radius: 20,
              ),
              child: Text(
                'Target: $_snapBadge',
                style: const TextStyle(
                  fontSize: 11,
                  color: SurveyTheme.cyan,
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
                () => _mapCtrl.move(_center, (_zoom + 1).clamp(2, 28)),
              ),
              const SizedBox(height: 6),
              _miniRoundBtn(
                Icons.remove,
                () => _mapCtrl.move(_center, (_zoom - 1).clamp(2, 28)),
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
          child: SizedBox(
            width: 48,
            height: 48,
            child: Icon(icon, size: 22, color: SurveyTheme.textPrimary),
          ),
        ),
      );
}

class _ImageGeorefPinPainter extends CustomPainter {
  final List<Offset> pins;
  final Offset? pendingNorm;
  const _ImageGeorefPinPainter({required this.pins, this.pendingNorm});

  void _drawQgisCross(
      Canvas canvas, Offset c, Color color, String label, double invScale) {
    final arm = 10.0 * invScale;
    final r = 4.0 * invScale;
    final sw = (1.6 * invScale).clamp(0.02, 3.0);

    final bgPaint = Paint()
      ..color = const Color(0xD9000000)
      ..strokeWidth = sw * 2.2
      ..style = PaintingStyle.stroke;
    final fgPaint = Paint()
      ..color = color
      ..strokeWidth = sw
      ..style = PaintingStyle.stroke;

    canvas.drawLine(
        Offset(c.dx - arm, c.dy), Offset(c.dx + arm, c.dy), bgPaint);
    canvas.drawLine(
        Offset(c.dx, c.dy - arm), Offset(c.dx, c.dy + arm), bgPaint);
    canvas.drawLine(
        Offset(c.dx - arm, c.dy), Offset(c.dx + arm, c.dy), fgPaint);
    canvas.drawLine(
        Offset(c.dx, c.dy - arm), Offset(c.dx, c.dy + arm), fgPaint);

    canvas.drawCircle(c, r, bgPaint);
    canvas.drawCircle(c, r, fgPaint);

    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: TextStyle(
          color: color,
          fontSize: (11.0 * invScale).clamp(0.15, 16.0),
          fontWeight: FontWeight.bold,
          backgroundColor: const Color(0xCC0A1019),
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(c.dx + 6.0 * invScale, c.dy - 14.0 * invScale));
  }

  @override
  void paint(Canvas canvas, Size size) {
    final m = canvas.getTransform();
    final scaleX = m[0].abs();
    final invScale = scaleX > 0.0001 ? (1.0 / scaleX) : 1.0;

    for (int i = 0; i < pins.length; i++) {
      final p = Offset(pins[i].dx * size.width, pins[i].dy * size.height);
      _drawQgisCross(canvas, p, const Color(0xFF00E676), '#${i + 1}', invScale);
    }
    if (pendingNorm != null) {
      final p =
          Offset(pendingNorm!.dx * size.width, pendingNorm!.dy * size.height);
      _drawQgisCross(canvas, p, const Color(0xFFFFD600), 'GCP', invScale);
    }
  }

  @override
  bool shouldRepaint(covariant _ImageGeorefPinPainter old) =>
      old.pins != pins || old.pendingNorm != pendingNorm;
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

class _BingHybridTileProvider extends NetworkTileProvider {
  _BingHybridTileProvider();

  static String _toQuadKey(int x, int y, int z) {
    final buf = StringBuffer();
    for (int i = z; i > 0; i--) {
      int digit = 0;
      final mask = 1 << (i - 1);
      if ((x & mask) != 0) digit++;
      if ((y & mask) != 0) digit += 2;
      buf.write(digit);
    }
    return buf.toString();
  }

  @override
  String getTileUrl(TileCoordinates coordinates, TileLayer options) {
    final q = _toQuadKey(coordinates.x, coordinates.y, coordinates.z);
    final sub = (coordinates.x + coordinates.y) & 3;
    return 'https://ecn.t$sub.tiles.virtualearth.net/tiles/h$q.jpeg?g=14306&mkt=en-IN';
  }
}

class MapPage extends StatefulWidget {
  const MapPage({
    super.key,
    required this.fix,
    required this.statusColor,
    required this.projectLocked,
    required this.lowPowerMode,
    required this.savedPoints,
    required this.savedNames,
    this.savedMarkerColors = const [],
    this.savedMarkerIcons = const [],
    required this.trackPoints,
    required this.layers,
    required this.initialTool,
    required this.toolNonce,
    required this.initialStakeoutIndex,
    required this.customStakeoutTarget,
    required this.customStakeoutLabel,
    this.onOpenAiChat,
    this.onVoiceAiQuery,
    required this.onRecordPoint,
    required this.isRtkFixed,
    this.onOpenPointsTab,
    required this.onAddManualPoint,
    this.onAddManualPointWithRemarks,
    required this.onMovePoint,
    required this.onDeletePoint,
    required this.onSpeak,
    required this.onGeometrySaved,
    this.fixListenable,
    required this.roverPose,
    this.copilotButton,
    this.onPersistImportedFile,
  });

  final GnssFix fix;
  final ValueListenable<GnssFix>? fixListenable;
  final ValueListenable<RoverPose?> roverPose;
  final Widget? copilotButton;
  final VoidCallback? onOpenAiChat;
  final VoidCallback? onVoiceAiQuery;
  final Future<String> Function(String sourcePath, String displayName)?
      onPersistImportedFile;
  final Color statusColor;
  final bool projectLocked;
  final bool lowPowerMode;
  final List<LatLng> savedPoints;
  final List<String> savedNames;
  final List<int> savedMarkerColors;
  final List<String> savedMarkerIcons;
  final List<LatLng> trackPoints;
  final LayerManager layers;
  final String initialTool;
  final int toolNonce;
  final int? initialStakeoutIndex;
  final LatLng? customStakeoutTarget;
  final String? customStakeoutLabel;
  final VoidCallback onRecordPoint;
  final bool Function() isRtkFixed;
  final VoidCallback? onOpenPointsTab;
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
  // One HTTP client per source for the life of the map, not one per rebuild.
  final NetworkTileProvider _baseTiles = NetworkTileProvider();
  final _BingHybridTileProvider _bingTiles = _BingHybridTileProvider();
  static const double _maxMapZoom = 28.0;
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
  bool _snapEnabled = true;
  bool _addingPoint = false;
  bool _pickingMovePoint = false;
  bool _pickingDeletePoint = false;
  int? _movingPointIdx;

  // Rubber-Band state (strictly live distance lines in feet, max 5, zero fill)
  // mode: 0 = Random, 1 = Recorded Pt 15ft, 2 = File Pt 15ft, 3 = Auto 5 Nearest
  int _rubberMode = 0;
  LatLng? _rubberSnapRing;

  // Plot area (Dismil / Katha + auto Khasra/Plot#)
  List<LatLng> _plotRing = const [];
  double _plotSqM = 0.0;
  String? _plotNumber;

  // Distance / Area / Feature recording
  final List<LatLng> _measurePts = [];
  bool _measureClosed = false; // Manual area: last point joined first point
  String _snapNote = '';
  int? _selVertex; // FIX66: selected corner (Manual / Auto area)
  bool _vertexDragging = false;
  Offset? _vertexDragFinger;
  String? _drawingFeatureName;
  String _drawingFeatureRemarks = '';
  bool _drawingFeatureIsPolygon = false;

  // Search highlight
  LatLng? _searchHighlight;
  Timer? _searchTimer;
  late GnssFix _liveFix;

  GnssFix get _currentFix => widget.fixListenable?.value ?? _liveFix;

  static const double _followDeadZonePx = 80.0;
  bool _hadRover = false;
  int _trackLen = 0;

  // Position is stale when no new fix has arrived for 4 seconds.
  Timer? _staleTimer;
  String _fixKey = '';
  DateTime _fixSeen = DateTime.now();
  bool _fixStale = false;

  void _noteFix() {
    final f = _currentFix;
    final key = f.utcTime.isNotEmpty ? f.utcTime : '${f.lat},${f.lon}';
    if (key == _fixKey) return;
    _fixKey = key;
    _fixSeen = DateTime.now();
    _fixStale = false;
  }

  void _checkStale() {
    if (!mounted) return;
    _noteFix();
    final stale = DateTime.now().difference(_fixSeen).inSeconds >= 4;
    if (stale == _fixStale) return;
    _fixStale = stale;
    if (_tool == 'rubber') setState(() {});
  }

  void _onFixTick() {
    if (!mounted) return;
    _liveFix = _currentFix;
    _noteFix();
    final p = _roverLatLng;
    // The rover dot animates itself. Rebuild the map page only when another
    // layer depends on this fix (track, rubber band, stakeout line).
    final needsLayers = (p != null) != _hadRover ||
        widget.trackPoints.length != _trackLen ||
        _tool == 'rubber' ||
        _stakeTarget != null;
    _hadRover = p != null;
    _trackLen = widget.trackPoints.length;
    if (needsLayers) setState(() {});
    if (p != null) _followRover(p);
  }

  /// Follow mode pans only when the rover leaves the central dead zone, so the
  /// tile/vector canvas stays still while the dot glides.
  void _followRover(LatLng p) {
    if (!_ready || !_followGps) return;
    final metersPerPx = 156543.03392 *
        math.cos(p.latitude * math.pi / 180.0).abs() /
        math.pow(2.0, _currentZoom);
    final meters = SurveyBrain.fastDistM(_currentCenter.latitude,
        _currentCenter.longitude, p.latitude, p.longitude);
    if (meters / math.max(metersPerPx, 1e-9) <= _followDeadZonePx) return;
    _map.move(p, _currentZoom);
    _currentCenter = p;
    _notifyCameraHud();
  }

  // Stakeout
  late String _tool; // '', 'rubber', 'dist', 'area', 'plot', 'stakeout'
  int? _stakeIdx;
  int _savedCount = 0;
  LatLng? _cogoTarget;
  String? _cogoLabel;

  int _lastFocusNonce = 0;

  @override
  void initState() {
    super.initState();
    _tool = widget.initialTool;
    _savedCount = widget.savedPoints.length;
    _stakeIdx = widget.initialStakeoutIndex;
    _cogoTarget = widget.customStakeoutTarget;
    _cogoLabel = widget.customStakeoutLabel;
    _lastFocusNonce = widget.layers.focusNonce;
    _liveFix = widget.fix;
    widget.fixListenable?.addListener(_onFixTick);
    _noteFix();
    _staleTimer =
        Timer.periodic(const Duration(seconds: 1), (_) => _checkStale());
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
    // The list is mutated in place, so compare with the remembered length.
    if (widget.savedPoints.length < _savedCount &&
        _tool == 'stakeout' &&
        _stakeIdx != null) {
      _stakeIdx = null;
      _tool = '';
    }
    _savedCount = widget.savedPoints.length;
    if (!identical(oldWidget.fixListenable, widget.fixListenable)) {
      oldWidget.fixListenable?.removeListener(_onFixTick);
      widget.fixListenable?.addListener(_onFixTick);
    }
    _liveFix = widget.fixListenable?.value ?? widget.fix;
    if (!identical(oldWidget.layers, widget.layers)) {
      oldWidget.layers.removeListener(_onLayersUpdated);
      widget.layers.addListener(_onLayersUpdated);
    }

    if (widget.toolNonce != oldWidget.toolNonce ||
        widget.initialTool != oldWidget.initialTool) {
      final wantRubber = widget.initialTool == 'rubber' &&
          widget.toolNonce != oldWidget.toolNonce;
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

    if (_ready &&
        _followGps &&
        widget.fix.lat != null &&
        widget.fix.lon != null &&
        (widget.fix.lat != oldWidget.fix.lat ||
            widget.fix.lon != oldWidget.fix.lon)) {
      final p = LatLng(widget.fix.lat!, widget.fix.lon!);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _followRover(p);
      });
    }
  }

  @override
  void dispose() {
    widget.fixListenable?.removeListener(_onFixTick);
    _staleTimer?.cancel();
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

  LatLng? get _roverLatLng {
    final f = _currentFix;
    return (f.lat != null &&
            f.lon != null &&
            f.lat!.isFinite &&
            f.lon!.isFinite)
        ? LatLng(f.lat!, f.lon!)
        : null;
  }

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
    SurveyAI.classifyAndReport(msg, source: 'Map');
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
      onPersistImportedFile: widget.onPersistImportedFile,
    );
  }

  Future<void> importIncomingFile(String path, String name) async {
    if (!mounted) return;
    if (widget.projectLocked) {
      _showLockedWarning();
      return;
    }
    await importFileFromPath(
      context,
      widget.layers,
      path,
      name,
      onNeedsGeoreference: openGeoreferencingForLayer,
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
          fix: widget.fix,
          fixListenable: widget.fixListenable,
          isRtkFixed: widget.isRtkFixed,
        ),
      ),
    );
    return result == true;
  }

  void activateTool(String tool) {
    _coordPick = null;
    _selVertex = null; // FIX66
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
    });
  }

  void zoomToExtents() => _zoomToFit();

  bool get snapEnabled => _snapEnabled;

  void toggleSnap() => _safeSetState(() => _snapEnabled = !_snapEnabled);

  /// Starts add / move / delete point picking (opened from the Menu sheet).
  void Function(LatLng)? _coordPick;

  /// The next map tap (snapped to plan corners) is returned to [onPicked].
  void pickCoordinate(void Function(LatLng) onPicked) {
    activateTool('');
    _coordPick = onPicked;
    _showMsg('Tap the known point');
  }

  void startPointEdit(String mode) {
    activateTool('');
    _safeSetState(() {
      _addingPoint = mode == 'add';
      _pickingMovePoint = mode == 'move';
      _pickingDeletePoint = mode == 'delete';
    });
    if (mode == 'add') _showMsg('Tap map to add point');
  }

  final GlobalKey _mapCaptureKey = GlobalKey();

  Future<Uint8List?> captureMapSnapshotPng() async {
    try {
      final boundary = _mapCaptureKey.currentContext?.findRenderObject()
          as RenderRepaintBoundary?;
      if (boundary == null) return null;
      final dpr = MediaQuery.maybeOf(context)?.devicePixelRatio ?? 1.5;
      final size = boundary.size;
      final maxSide = size.width > size.height ? size.width : size.height;
      final targetRatio =
          maxSide > 0 ? (1024.0 / maxSide).clamp(0.75, 1.5) : 1.15;
      final image = await boundary.toImage(
          pixelRatio: dpr < targetRatio ? dpr.clamp(0.75, 1.5) : targetRatio);
      try {
        final bd = await image.toByteData(format: ui.ImageByteFormat.png);
        return bd?.buffer.asUint8List();
      } finally {
        image.dispose();
      }
    } catch (_) {
      return null;
    }
  }

  /// Map snapshot plus a converter for 0..1 positions inside it.
  Future<({Uint8List png, LatLng Function(double, double) locate})?>
      captureForAiScan() async {
    final size = _mapCaptureKey.currentContext?.size;
    if (!_ready || size == null) return null;
    final center = _currentCenter;
    final zoom = _currentZoom;
    final turn = _currentRotation;
    final png = await captureMapSnapshotPng();
    if (png == null) return null;
    return (
      png: png,
      locate: (double x, double y) => _loupeScreenToLatLng(
          Offset(x * size.width, y * size.height), size, center, zoom, turn),
    );
  }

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
      final d = SurveyUnits.utmDistanceMeters(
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

  LatLng _snapTapPoint(LatLng raw, {int? excludeIdx, double px = 12}) {
    if (!_snapEnabled) return raw;
    LatLng? best;
    final tolerance = _magnetMeters(raw, px); // capped at 15 ft
    var bestD = tolerance;
    for (var i = 0; i < widget.savedPoints.length; i++) {
      if (i == excludeIdx) continue;
      final d = SurveyUnits.utmDistanceMeters(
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
    final fileHit = _nearestFileVertices(raw, 1, maxMeters: tolerance);
    if (fileHit.isNotEmpty) return fileHit.first;
    final rawUtm = SurveyUnits.latLonToUtm(
      raw.latitude,
      raw.longitude,
    );
    LatLng? bestFoot;
    var bestFootDistance = tolerance;

    for (var i = 0; i + 1 < widget.savedPoints.length; i++) {
      if (i == excludeIdx || i + 1 == excludeIdx) continue;

      final a = widget.savedPoints[i];
      final b = widget.savedPoints[i + 1];
      final au = SurveyUnits.latLonToUtm(a.latitude, a.longitude);
      final bu = SurveyUnits.latLonToUtm(b.latitude, b.longitude);

      final dn = bu[0] - au[0];
      final de = bu[1] - au[1];
      final len2 = dn * dn + de * de;
      if (!len2.isFinite || len2 <= 1e-12) continue;

      final rn = rawUtm[0] - au[0];
      final re = rawUtm[1] - au[1];
      final t = (rn * dn + re * de) / len2;

      // Endpoint snapping is handled by the vertex snap above.
      if (t <= 0.02 || t >= 0.98) continue;

      final footN = au[0] + t * dn;
      final footE = au[1] + t * de;

      try {
        final ll = SurveyUnits.utmToLatLon(footN, footE);
        final foot = LatLng(ll[0], ll[1]);
        final distance = SurveyUnits.utmDistanceMeters(
          raw.latitude,
          raw.longitude,
          foot.latitude,
          foot.longitude,
        );

        if (distance.isFinite && distance < bestFootDistance) {
          bestFootDistance = distance;
          bestFoot = foot;
        }
      } catch (_) {
        continue;
      }
    }

    if (bestFoot != null) {
      _snapNote = '⊥ 90°';
      return bestFoot;
    }
    return raw;
  }

  List<LatLng> _nearestFileVertices(
    LatLng from,
    int count, {
    double? maxMeters,
  }) {
    if (count <= 0) return const [];
    final limitM = maxMeters == null ? double.infinity : maxMeters;
    final bestD = <double>[];
    final bestP = <LatLng>[];
    final seen = <int>{};

    void offer(LatLng pt) {
      final qx = (pt.longitude * 1e7).round();
      final qy = (pt.latitude * 1e7).round();
      if (!seen.add((qx * 73856093) ^ (qy * 19349663))) return;
      // Use the same planar Bihar UTM distance as all survey measurements/labels.
      final d = SurveyUnits.utmDistanceMeters(
        from.latitude,
        from.longitude,
        pt.latitude,
        pt.longitude,
      );
      if (!d.isFinite || d > limitM) return;
      if (bestD.length == count && d >= bestD.last) return;
      var i = bestD.length;
      bestD.add(d);
      bestP.add(pt);
      while (i > 0 && bestD[i - 1] > d) {
        bestD[i] = bestD[i - 1];
        bestP[i] = bestP[i - 1];
        i--;
      }
      bestD[i] = d;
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
        for (final pt
            in ds.findNearestVertices(from, count, maxMeters: maxMeters)) {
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
    final pick = _coordPick;
    if (pick != null) {
      _coordPick = null;
      pick(_snapTapPoint(tap));
      return;
    }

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
      _handleManualMeasureTap(tap);
      return;
    }

    if (_tool == 'plot') {
      _handlePlotTap(tap);
      return;
    }
    if (_tool == '') {
      _handlePlotTap(tap, fromIdleMap: true);
      return;
    }

    if (_tool == 'rubber') {
      if ((_roverLatLng) == null) {
        _showMsg('Live GPS / Rover fix required for Rubber-Band.');
        return;
      }
      if (_rubberMode == 3) {
        _showMsg('Smart Nearest tracks the live Rover automatically.');
        return;
      }
      if (_measurePts.length >= 5) {
        _showMsg('Multi-Line holds up to 5 lines. Undo or Clear first.');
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

  void _handlePlotTap(LatLng tap, {bool fromIdleMap = false}) {
    // FIX66: corner select / deselect for the auto-detected plot ring
    final hitV = _hitAreaVertex(tap);
    if (hitV != null) {
      _safeSetState(() => _selVertex = hitV);
      return;
    }
    if (_selVertex != null) {
      _safeSetState(() => _selVertex = null);
      return;
    }
    List<LatLng>? chosen;
    String? chosenPlotNo;
    String? firstWarning;
    var bestArea = double.infinity;

    for (final l in widget.layers.layers) {
      if (!l.visible || l.kind != LayerKind.vector) continue;
      final ds = l.compactDataset;
      if (ds != null && !ds.isLocal) {
        final hit = ds.findClosedPlotWithLabel(tap);
        firstWarning ??= ds.plotWarning;
        if (hit != null) {
          final a = _polygonAreaSqM(hit.ring);
          if (a > 0 && a < bestArea) {
            chosen = hit.ring;
            chosenPlotNo = hit.plotNo;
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
            chosenPlotNo = null;
            bestArea = a;
          }
        }
      }
    }

    if (chosen == null) {
      if (firstWarning != null && mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(firstWarning)));
      }
      if (fromIdleMap) return;
      _safeSetState(() {
        _plotRing = const [];
        _plotSqM = 0.0;
        _plotNumber = null;
      });
      // FIX68: No bulky black SnackBar banner on miss.
      return;
    }
    final cleanRing = SurveyAI.cleanJitterVertices(_normalizeRing(chosen));
    final cleanArea = _polygonAreaSqM(cleanRing);
    SurveyAI.validateAndReportPlot(cleanRing, cleanArea, plotNo: chosenPlotNo);
    _safeSetState(() {
      _plotRing = cleanRing;
      _plotSqM = cleanArea;
      _plotNumber = chosenPlotNo;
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

  // ---- Manual / Auto Measure helpers (magnet snap, closed polygon, auto plot) ----

  bool get _isMeasureClosed => _tool == 'area'
      ? _measurePts.length >= 3
      : (_measureClosed && _measurePts.length >= 3); // FIX66

  /// Finger-sized magnet radius in metres (px on screen), capped at 15 ft.
  double _magnetMeters(LatLng at, double px) {
    final mpp = 156543.03392 *
        math.cos(at.latitude * math.pi / 180.0).abs().clamp(0.05, 1.0) /
        math.pow(2.0, _currentZoom);
    return (px * mpp).clamp(0.02, _snap15FtMeters).toDouble();
  }

  /// Manual-mode magnet: saved point > corner > line crossing > centerline.
  LatLng _measureSnap(LatLng raw) {
    _snapNote = '';
    if (!_snapEnabled) return raw;
    final cornerTol = _magnetMeters(raw, 26.0);
    final lineTol = _magnetMeters(raw, 14.0);
    LatLng? bestPt;
    var bestKind = 99;
    var bestD = double.infinity;
    for (final p in widget.savedPoints) {
      final d = SurveyBrain.fastDistM(
          raw.latitude, raw.longitude, p.latitude, p.longitude);
      if (d <= cornerTol && d < bestD) {
        bestD = d;
        bestPt = p;
        bestKind = 0;
      }
    }
    if (bestPt != null) {
      _snapNote = 'Snap: saved point';
      return bestPt;
    }
    for (final l in widget.layers.layers) {
      if (!l.visible || l.kind != LayerKind.vector || l.isRecordedFeature) {
        continue;
      }
      final ds = l.compactDataset;
      if (ds == null || ds.isLocal) continue;
      final hit =
          ds.snapToGeometry(raw, cornerTol: cornerTol, lineTol: lineTol);
      if (hit == null) continue;
      final d = SurveyUnits.utmDistanceMeters(
          raw.latitude, raw.longitude, hit.point.latitude, hit.point.longitude);
      if (hit.kind < bestKind || (hit.kind == bestKind && d < bestD)) {
        bestKind = hit.kind;
        bestD = d;
        bestPt = hit.point;
      }
    }
    if (bestPt == null) {
      final v = _nearestFileVertices(raw, 1, maxMeters: cornerTol);
      if (v.isNotEmpty) {
        bestPt = v.first;
        bestKind = 0;
      }
    }
    if (bestPt == null || bestKind > 1) {
      final perp = _perpendicularSnapForMeasure(raw, lineTol);
      if (perp != null) {
        _snapNote = 'Snap: ⊥ Perp';
        return perp;
      }
    }
    if (bestPt == null) return raw;
    _snapNote = bestKind == 0
        ? 'Snap: corner'
        : (bestKind == 1 ? 'Snap: line crossing' : 'Snap: centerline');
    return bestPt;
  }

  LatLng? _perpendicularSnapForMeasure(LatLng raw, double tolerance) {
    final segments = <(LatLng, LatLng)>[];
    for (var i = 0; i + 1 < widget.savedPoints.length; i++) {
      segments.add((widget.savedPoints[i], widget.savedPoints[i + 1]));
    }
    for (var i = 0; i + 1 < _measurePts.length; i++) {
      segments.add((_measurePts[i], _measurePts[i + 1]));
    }
    final latReach = tolerance / 111320.0;
    final cosLat = math.cos(raw.latitude * math.pi / 180).abs().clamp(0.1, 1.0);
    final lonReach = tolerance / (111320.0 * cosLat);
    for (final layer in widget.layers.layers) {
      if (!layer.visible ||
          layer.kind != LayerKind.vector ||
          layer.isRecordedFeature) {
        continue;
      }
      final dataset = layer.compactDataset;
      if (dataset != null && !dataset.isLocal) {
        final candidates = dataset.lineIndex.query(
          raw.longitude - lonReach,
          raw.latitude - latReach,
          raw.longitude + lonReach,
          raw.latitude + latReach,
        );
        final vertices = dataset.lod0.vertices;
        final starts = dataset.lod0.lineStarts;
        for (final id in candidates) {
          if (id < 0 || id + 1 >= starts.length) continue;
          final start = starts[id];
          final end = starts[id + 1];
          for (var i = start; i + 1 < end; i++) {
            segments.add((
              LatLng(vertices[i * 2 + 1], vertices[i * 2]),
              LatLng(vertices[(i + 1) * 2 + 1], vertices[(i + 1) * 2]),
            ));
          }
        }
        continue;
      }
      for (final line in layer.lines) {
        for (var i = 0; i + 1 < line.points.length; i++) {
          segments.add((line.points[i], line.points[i + 1]));
        }
      }
      for (final polygon in layer.polygons) {
        for (var i = 0; i < polygon.points.length; i++) {
          segments.add((
            polygon.points[i],
            polygon.points[(i + 1) % polygon.points.length],
          ));
        }
      }
    }
    return perpendicularFootSnap(
      raw,
      segments,
      toleranceMeters: tolerance,
    );
  }

  void _handleManualMeasureTap(LatLng tap) {
    // FIX66: tapping a corner selects it; tapping background deselects it.
    if (_tool == 'area') {
      final hit = _hitAreaVertex(tap);
      if (hit != null) {
        _safeSetState(() => _selVertex = hit);
        return;
      }
      if (_selVertex != null) {
        _safeSetState(() => _selVertex = null);
        return;
      }
    }
    final snapped = _measureSnap(tap);
    _safeSetState(() {
      _measureClosed = false;
      _measurePts.add(snapped);
    });
    // FIX70: live geometry audit (duplicates <=2 cm, crossings, collinear, gap).
    if (_tool == 'area' && _measurePts.length >= 3) {
      SurveyAudit.auditPolygon(_measurePts,
          implicitClosed: true, label: 'Area');
    } else if (_tool == 'dist' && _measurePts.length >= 4) {
      SurveyAudit.auditPolygon(
        _measurePts,
        implicitClosed: false,
        gapOnly: true,
        label: 'Path',
      );
    }
  }

  // FIX66: corners being edited (Manual = _measurePts, Auto = _plotRing).
  List<LatLng> get _areaEditPts => _tool == 'plot' ? _plotRing : _measurePts;

  int? _hitAreaVertex(LatLng tap) {
    final pts = _areaEditPts;
    if (pts.isEmpty || !_ready) return null;
    final cam = _map.camera;
    final t = cam.latLngToScreenPoint(tap);
    int? best;
    var bestD = 32.0 * 32.0;
    for (var i = 0; i < pts.length; i++) {
      final s = cam.latLngToScreenPoint(pts[i]);
      final dx = s.x - t.x;
      final dy = s.y - t.y;
      final d = dx * dx + dy * dy;
      if (d <= bestD) {
        bestD = d;
        best = i;
      }
    }
    return best;
  }

  void _moveAreaVertex(int i, LatLng p) {
    if (_tool == 'plot') {
      if (i < 0 || i >= _plotRing.length) return;
      final r = List<LatLng>.of(_plotRing);
      r[i] = p;
      _plotRing = r;
      _plotSqM = _polygonAreaSqM(r);
    } else {
      if (i < 0 || i >= _measurePts.length) return;
      _measurePts[i] = p;
    }
  }

  void _deleteSelectedVertex() {
    final i = _selVertex;
    if (i == null) return;
    _safeSetState(() {
      if (_tool == 'plot') {
        if (i >= 0 && i < _plotRing.length) {
          final r = List<LatLng>.of(_plotRing)..removeAt(i);
          if (r.length < 3) {
            _plotRing = const [];
            _plotSqM = 0.0;
            _plotNumber = null;
          } else {
            _plotRing = r;
            _plotSqM = _polygonAreaSqM(r);
          }
        }
      } else if (i >= 0 && i < _measurePts.length) {
        _measurePts.removeAt(i);
      }
      _selVertex = null;
      _vertexDragging = false;
      _vertexDragFinger = null;
    });
  }

  void _undoMeasurePoint() => _safeSetState(() {
        if (_measurePts.isNotEmpty) _measurePts.removeLast();
        _measureClosed = false;
        _selVertex = null;
      });

  void _closeAreaTool() => _safeSetState(() {
        _measurePts.clear();
        _measureClosed = false;
        _drawingFeatureName = null;
        _plotRing = const [];
        _plotSqM = 0.0;
        _selVertex = null;
        _vertexDragging = false;
        _vertexDragFinger = null;
        _snapNote = '';
        _tool = '';
      });

  void _switchMeasureMode(String tool) {
    // FIX66: also clears the selected vertex
    if (_tool == tool) return;
    _safeSetState(() {
      _tool = tool;
      _plotRing = const [];
      _plotSqM = 0.0;
      _measurePts.clear();
      _measureClosed = false;
      _selVertex = null;
      _vertexDragging = false;
      _vertexDragFinger = null;
      _snapNote = '';
    });
  }

  List<LatLng> _normalizeRing(List<LatLng> r) {
    final out = <LatLng>[];
    for (final p in r) {
      if (out.isNotEmpty &&
          SurveyUnits.utmDistanceMeters(out.last.latitude, out.last.longitude,
                  p.latitude, p.longitude) <
              0.02) {
        continue;
      }
      out.add(p);
    }
    while (out.length > 1 &&
        SurveyUnits.utmDistanceMeters(out.first.latitude, out.first.longitude,
                out.last.latitude, out.last.longitude) <
            0.02) {
      out.removeLast();
    }
    return out;
  }

  List<Marker> _ringSideLabels(List<LatLng> ring, Color color) {
    final out = <Marker>[];
    for (var i = 0; i < ring.length && i < 120; i++) {
      final a = ring[i];
      final b = ring[(i + 1) % ring.length];
      final d = SurveyUnits.utmDistanceMeters(
          a.latitude, a.longitude, b.latitude, b.longitude);
      if (d < 0.45) continue;
      out.add(Marker(
          point: _visibleEdgeAnchor(a, b),
          width: d >= 1000.0 ? 156 : 96,
          height: 22,
          child: IgnorePointer(
              child: Center(
                  child: Text(SurveySettings.formatSmartDistance(d),
                      maxLines: 1,
                      style: const TextStyle(
                          fontSize: 12.5,
                          color: Colors.white,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.2,
                          shadows: _crispLabelShadows))))));
    }
    return out;
  }

  Widget _measureModeToggle() {
    final auto = _tool == 'plot';
    Widget chip(String label, IconData icon, bool active, VoidCallback onTap) =>
        InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            child: Container(
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: active ? SurveyTheme.blueAccent : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: SurveyTheme.blueAccent, width: 1.2),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon,
                      size: 16,
                      color: active ? Colors.black : SurveyTheme.blueAccent),
                  const SizedBox(width: 5),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w900,
                      color: active ? Colors.black : SurveyTheme.blueAccent,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        chip(
            'Manual', Icons.touch_app, !auto, () => _switchMeasureMode('area')),
        const SizedBox(width: 6),
        chip('Auto', Icons.auto_fix_high, auto,
            () => _switchMeasureMode('plot')),
      ],
    );
  }

  Widget _measureCard() {
    // FIX66: ultra-compact [Manual | Auto] pill + tiny Dismil/Katha pill
    if (_tool != 'area' || _drawingFeatureName != null) {
      return _measureCardCore();
    }
    final hasArea = _measurePts.length >= 3;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _areaTogglePill(onClose: _closeAreaTool),
        if (_measurePts.isNotEmpty) ...[
          const SizedBox(height: 6),
          _areaResultPill(
            sqM: hasArea ? _polygonAreaSqM(_measurePts) : 0.0,
            onUndo: _undoMeasurePoint,
            onClose: _closeAreaTool,
          ),
        ],
      ],
    );
  }

  Widget _areaTogglePill({required VoidCallback onClose}) => Container(
        padding: const EdgeInsets.fromLTRB(4, 2, 2, 2),
        decoration: SurveyTheme.glassPanel(
            borderColor: SurveyTheme.blueAccent, radius: 13, borderWidth: 1.3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _measureModeToggle(),
            const SizedBox(width: 2),
            InkWell(
              onTap: onClose,
              borderRadius: BorderRadius.circular(10),
              child: const SizedBox(
                width: 48,
                height: 48,
                child: Icon(Icons.close, size: 19),
              ),
            ),
          ],
        ),
      );

  Widget _areaResultPill({
    required double sqM,
    String? plotNo,
    VoidCallback? onUndo,
    VoidCallback? onReport,
    required VoidCallback onClose,
  }) {
    final dismil = SurveySettings.decimal(sqM);
    final kdFull = SurveySettings.formatKathaDhur(sqM);
    final subParts = <String>[
      if (plotNo != null && plotNo.isNotEmpty) 'Plot $plotNo',
      '${dismil.toStringAsFixed(2)} Dismil',
    ];
    Widget icon(IconData i, Color c, VoidCallback? t) => InkWell(
          onTap: t,
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            width: 44,
            height: 44,
            child: Icon(i, size: 21, color: t == null ? Colors.white30 : c),
          ),
        );
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
      decoration: SurveyTheme.glassPanel(
          borderColor: SurveyTheme.fixedGreen, radius: 14, borderWidth: 1.5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  kdFull,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 19.0,
                    fontWeight: FontWeight.w900,
                    color: SurveyTheme.fixedGreen,
                    letterSpacing: 0.2,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subParts.join('  •  '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16.0,
                    fontWeight: FontWeight.w800,
                    color: SurveyTheme.textPrimary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (onUndo != null) icon(Icons.undo, SurveyTheme.cyan, onUndo),
          if (onReport != null)
            icon(Icons.description_outlined, SurveyTheme.cyan, onReport),
          icon(Icons.close, SurveyTheme.textPrimary, onClose),
        ],
      ),
    );
  }

  Widget _plotCard() {
    final hasRing = _plotRing.length >= 3;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _areaTogglePill(onClose: _closeAreaTool),
        if (hasRing) ...[
          const SizedBox(height: 6),
          _plotCardCore(),
        ],
      ],
    );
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
            Expanded(child: Text('Multi-Line')),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              '5 live multi-lines',
              style: TextStyle(fontSize: 12, color: SurveyTheme.textSecondary),
            ),
            const SizedBox(height: 10),
            _rubberOption(
              ctx,
              0,
              Icons.touch_app,
              SurveyTheme.cyan,
              'Free Tap',
              'Pick up to 5 map spots',
            ),
            _rubberOption(
              ctx,
              1,
              Icons.gps_fixed,
              SurveyTheme.cyan,
              'Survey Points',
              '15 ft snap to saved points',
            ),
            _rubberOption(
              ctx,
              2,
              Icons.polyline_outlined,
              SurveyTheme.fixedGreen,
              'Plot Corners',
              '15 ft snap to file corners',
            ),
            _rubberOption(
              ctx,
              3,
              Icons.radar,
              SurveyTheme.purpleAccent,
              'Smart Nearest',
              'Auto-track 5 closest corners',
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
        title: Text(title,
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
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
              decoration:
                  const InputDecoration(labelText: 'Remarks (optional)'),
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
    final name =
        nameCtrl.text.trim().isEmpty ? 'P${mx + 1}' : nameCtrl.text.trim();
    final rem = remCtrl.text.trim();
    nameCtrl.dispose();
    remCtrl.dispose();
    if (ok != true || !mounted) return;
    if (widget.onAddManualPointWithRemarks != null) {
      widget.onAddManualPointWithRemarks!(
          name, point.latitude, point.longitude, rem);
    } else {
      widget.onAddManualPoint(name, point.latitude, point.longitude);
    }
    _showMsg('Saved point $name');
  }

  Future<void> _confirmDeletePoint(int idx) async {
    final nm =
        idx < widget.savedNames.length ? widget.savedNames[idx] : 'P${idx + 1}';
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
    final nm =
        idx < widget.savedNames.length ? widget.savedNames[idx] : 'P${idx + 1}';
    final pt = widget.savedPoints[idx];
    final utm = toUtm(pt.latitude, pt.longitude, SurveySettings.zone,
        north: SurveySettings.north);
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
                style:
                    const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 2),
              Text(
                'E ${utm.dx.toStringAsFixed(3)} m  •  N ${utm.dy.toStringAsFixed(3)} m\n'
                'Lat/Lon: ${pt.latitude.toStringAsFixed(7)}, ${pt.longitude.toStringAsFixed(7)}',
                style: const TextStyle(
                  fontSize: 11.5,
                  color: SurveyTheme.textSecondary,
                ),
              ),
              const SizedBox(height: 10),
              ListTile(
                dense: true,
                leading: const Icon(Icons.near_me, color: SurveyTheme.cyan),
                title: const Text('Stakeout this Point'),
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
                  leading: const Icon(Icons.delete_outline,
                      color: SurveyTheme.alertRed),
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
    if (_roverLatLng != null) {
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
                      ],
                    ),
                    const SizedBox(height: 12),
                    SegmentedButton<int>(
                      segments: const [
                        ButtonSegment(
                          value: 3,
                          icon: Icon(Icons.map, size: 15),
                          label: Text('Google'),
                        ),
                        ButtonSegment(
                          value: 2,
                          icon: Icon(Icons.public, size: 15),
                          label: Text('Bing'),
                        ),
                        ButtonSegment(
                          value: 0,
                          icon: Icon(Icons.satellite_alt, size: 15),
                          label: Text('Esri'),
                        ),
                      ],
                      selected: {
                        widget.layers.baseMapMode == 2
                            ? 2
                            : (widget.layers.baseMapMode == 0 ? 0 : 3)
                      },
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
                                    color:
                                        SurveyTheme.textMuted.withOpacity(0.6),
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
                                  padding:
                                      const EdgeInsets.fromLTRB(10, 6, 6, 4),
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
                                                      fontSize: 12,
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
                                              tooltip: 'Zoom to layer',
                                              icon: const Icon(
                                                Icons
                                                    .center_focus_strong_outlined,
                                                color: SurveyTheme.cyan,
                                                size: 21,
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
                                              tooltip: 'Georeference',
                                              icon: const Icon(
                                                Icons.tune_outlined,
                                                color: SurveyTheme.cyan,
                                                size: 21,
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
                                              tooltip: 'Remove layer',
                                              icon: const Icon(
                                                Icons.delete_outline,
                                                color: SurveyTheme.alertRed,
                                                size: 21,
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
                                                fontSize: 12,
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
      sum += SurveyUnits.utmDistanceMeters(
        pts[i - 1].latitude,
        pts[i - 1].longitude,
        pts[i].latitude,
        pts[i].longitude,
      );
    }
    return sum;
  }

  double _polygonAreaSqM(List<LatLng> pts) => CogoGeometry.groundAreaSqM(pts);

  // ---- Map Layers ----

  List<Widget> _buildMapLayers() {
    final rover = _roverLatLng;
    final stakeTarget = _stakeTarget;

    // Live Rubber-Band (up to 5 simultaneous lines strictly in feet, zero fill)
    final rubberPts = (_tool == 'rubber' && rover != null)
        ? (_rubberMode == 3 ? _nearestFileVertices(rover, 5) : _measurePts)
        : const <LatLng>[];

    final rubberLines = <Polyline>[];
    final rubberLabels = <Marker>[];
    if (_tool == 'rubber' && rover != null && rubberPts.isNotEmpty) {
      for (var i = 0; i < rubberPts.length && i < 5; i++) {
        final target = rubberPts[i];
        final c = _fixStale
            ? Colors.grey
            : SurveyTheme.rubberPalette[i % SurveyTheme.rubberPalette.length];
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
        maxNativeZoom: widget.layers.baseMapMode == 0 ? 18 : 19,
        maxZoom: _maxMapZoom,
        tileProvider: widget.layers.baseMapMode == 2 ? _bingTiles : _baseTiles,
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
                  bottomLeftCorner:
                      l.imageBottomLeft ?? l.imageBounds!.southWest,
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
            lowPowerMode: widget.lowPowerMode ||
                widget.layers.lowPowerVectorThrottleActive,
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
      if (_selVertex != null)
        Builder(builder: (context) {
          final isPlot = _tool == 'plot' && _plotRing.length >= 3;
          final ring = isPlot ? _plotRing : _areaEditPts;
          final closed =
              isPlot || (_tool == 'area' && _areaEditPts.length >= 3);
          final tc = _computeTrueCorner(ring, _selVertex!, closed: closed);
          if (tc == null) return const SizedBox.shrink();
          final leftStart = ring[tc.leftIdx];
          final rightStart = ring[tc.rightIdx];
          final lFt = _utmDistPts(leftStart, tc.corner) * 3.280839895;
          final rFt = _utmDistPts(rightStart, tc.corner) * 3.280839895;
          return Stack(
            children: [
              PolylineLayer(
                polylines: [
                  Polyline(
                      points: [leftStart, tc.corner, rightStart],
                      strokeWidth: 4.5,
                      color: Colors.black.withOpacity(0.85)),
                  Polyline(
                      points: [leftStart, tc.corner, rightStart],
                      strokeWidth: 2.6,
                      color: SurveyTheme.cyan,
                      pattern: StrokePattern.dashed(segments: const [10, 6])),
                ],
              ),
              CircleLayer(
                circles: [
                  CircleMarker(
                      point: tc.corner,
                      radius: 8,
                      color: SurveyTheme.cyan,
                      borderColor: Colors.black,
                      borderStrokeWidth: 2.2),
                ],
              ),
              MarkerLayer(
                markers: [
                  Marker(
                    point: tc.corner,
                    width: 152,
                    height: 36,
                    alignment: Alignment.topCenter,
                    child: IgnorePointer(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                            color: Colors.black.withOpacity(0.88),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                                color: SurveyTheme.cyan, width: 1.2)),
                        child: Text(
                            'CORNER +${tc.offsetFt.toStringAsFixed(2)} ft\nL:${lFt.toStringAsFixed(1)} | R:${rFt.toStringAsFixed(1)} ft',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                color: SurveyTheme.cyan,
                                fontSize: 9.5,
                                fontWeight: FontWeight.w800,
                                height: 1.15)),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          );
        }),
      if (_tool == 'plot' && _plotRing.length >= 3) ...[
        PolygonLayer(
          polygons: [
            Polygon(
              points: _plotRing,
              color: const Color(0xFF00E5FF).withOpacity(0.22),
            ),
          ],
        ),
        PolylineLayer(
          polylines: [
            Polyline(
              points: [..._plotRing, _plotRing.first],
              strokeWidth: 5.5,
              color: Colors.black.withOpacity(0.85),
            ),
            Polyline(
              points: [..._plotRing, _plotRing.first],
              strokeWidth: 3.2,
              color: const Color(0xFF00E5FF),
            ),
          ],
        ),
        MarkerLayer(
            markers: _ringSideLabels(_plotRing, SurveyTheme.blueAccent)),
        CircleLayer(
          circles: [
            for (var ci = 0; ci < _plotRing.length; ci++)
              CircleMarker(
                point: _plotRing[ci],
                radius: ci == _selVertex ? 8 : 5, // FIX66
                color: ci == _selVertex
                    ? SurveyTheme.fixedGreen
                    : SurveyTheme.cyan,
                borderColor: ci == _selVertex ? Colors.white : Colors.black,
                borderStrokeWidth: 1.5,
              ),
          ],
        ),
      ],

      // Distance / Area measurement overlays
      if (_tool == 'area' && _isMeasureClosed)
        PolygonLayer(
          polygons: [
            Polygon(
              points: _measurePts,
              color: SurveyTheme.blueAccent.withOpacity(0.30),
              borderColor: SurveyTheme.blueAccent,
              borderStrokeWidth: 2.5,
            ),
          ],
        ),
      if ((_tool == 'dist' || _tool == 'area') && _measurePts.length >= 2)
        PolylineLayer(
          polylines: [
            Polyline(
              points: _isMeasureClosed
                  ? [..._measurePts, _measurePts.first]
                  : _measurePts,
              color:
                  _tool == 'area' ? SurveyTheme.blueAccent : SurveyTheme.cyan,
              strokeWidth: 3.0,
            ),
          ],
        ),
      if ((_tool == 'dist' || _tool == 'area') && _measurePts.length >= 2)
        MarkerLayer(
          markers: _segmentLabels(
            _measurePts,
            _isMeasureClosed,
            _tool == 'area' ? SurveyTheme.blueAccent : SurveyTheme.cyan,
          ),
        ),
      // FIX68: keep only top green Dismil | Katha pill (no center polygon box)
      if ((_tool == 'dist' || _tool == 'area') && _measurePts.isNotEmpty)
        CircleLayer(
          circles: [
            for (var vi = 0; vi < _measurePts.length; vi++)
              CircleMarker(
                point: _measurePts[vi],
                radius: (_tool == 'area' && vi == _selVertex) ? 8 : 5, // FIX66
                color: (_tool == 'area' && vi == _selVertex)
                    ? SurveyTheme.fixedGreen
                    : SurveyTheme.cyan,
                borderColor: (_tool == 'area' && vi == _selVertex)
                    ? Colors.white
                    : Colors.black,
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
                        fontSize: 12,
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
              borderColor: SurveyTheme.cyan,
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
              color: SurveyTheme.blueAccent.withOpacity(0.30),
              strokeWidth: 12,
            ),
            Polyline(
              points: [rover, stakeTarget],
              color: SurveyTheme.blueAccent,
              strokeWidth: 4.5,
            ),
          ],
        ),
      if (stakeTarget != null)
        MarkerLayer(
          markers: [
            Marker(
              point: stakeTarget,
              width: 160,
              height: 48,
              alignment: Alignment.topCenter,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: SurveyTheme.cyan,
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      'Stakeout: $_stakeLabel',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.black,
                        fontSize: 12,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  const Icon(Icons.location_on,
                      color: SurveyTheme.cyan, size: 24),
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
                width: 76,
                height: 46,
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
                                ? SurveyTheme.cyan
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
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: _stakeIdx == i
                                  ? Colors.black
                                  : SurveyTheme.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Builder(builder: (_) {
                          const palette = [
                            Colors.cyan,
                            Colors.redAccent,
                            Color(0xFF00E676),
                            Colors.cyanAccent,
                            Colors.pinkAccent,
                            Colors.white,
                          ];
                          const iconMap = {
                            'flag': Icons.flag,
                            'pin': Icons.location_on,
                            'target': Icons.my_location,
                            'pillar': Icons.account_balance,
                            'tree': Icons.park,
                            'well': Icons.water_drop,
                          };
                          final cIdx = i < widget.savedMarkerColors.length
                              ? widget.savedMarkerColors[i]
                                  .clamp(0, palette.length - 1)
                              : 0;
                          final iKey = i < widget.savedMarkerIcons.length
                              ? widget.savedMarkerIcons[i]
                              : 'flag';
                          final mColor = _stakeIdx == i
                              ? const Color(0xFF00E5FF)
                              : (cIdx == 0
                                  ? const Color(0xFFFF1744)
                                  : palette[cIdx]);
                          return Container(
                            width: 24,
                            height: 24,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: const Color(0xFF10141A).withOpacity(0.92),
                              border: Border.all(
                                color: _stakeIdx == i
                                    ? const Color(0xFF00E5FF)
                                    : Colors.white,
                                width: 1.6,
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withOpacity(0.55),
                                  blurRadius: 4,
                                ),
                              ],
                            ),
                            child: Icon(
                              iconMap[iKey] ?? Icons.flag,
                              color: mColor,
                              size: 15,
                            ),
                          );
                        }),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),

      const CogoPreviewLayer(),
      const AutoTopoBar(),

      // Search highlight pulse ring
      if (_searchHighlight != null)
        CircleLayer(
          circles: [
            CircleMarker(
              point: _searchHighlight!,
              radius: 18,
              color: SurveyTheme.cyan.withOpacity(0.22),
              borderColor: SurveyTheme.cyan,
              borderStrokeWidth: 2.5,
            ),
          ],
        ),

      // Live rover: self-animating, repaints on its own.
      RoverMarkerLayer(
        key: const ValueKey<String>('rover'),
        pose: widget.roverPose,
      ),
      if (stakeTarget != null && rover != null)
        MarkerLayer(
          markers: [
            Marker(
              point: rover,
              width: 40,
              height: 40,
              child: IgnorePointer(
                child: Transform.rotate(
                  angle: SurveyUnits.bearingDeg(rover.latitude, rover.longitude,
                          stakeTarget.latitude, stakeTarget.longitude) *
                      math.pi /
                      180,
                  child: const Icon(Icons.navigation,
                      size: 36,
                      color: SurveyTheme.blueAccent,
                      shadows: [Shadow(blurRadius: 8, color: Colors.black87)]),
                ),
              ),
            ),
          ],
        ),
    ];
  }

  LatLng _visibleEdgeAnchor(LatLng a, LatLng b) {
    try {
      final bounds = _map.camera.visibleBounds;
      final padLat = (bounds.north - bounds.south) * 0.08;
      final padLng = (bounds.east - bounds.west) * 0.08;
      final minLat = bounds.south + padLat;
      final maxLat = bounds.north - padLat;
      final minLng = bounds.west + padLng;
      final maxLng = bounds.east - padLng;

      final dx = b.longitude - a.longitude;
      final dy = b.latitude - a.latitude;
      double t0 = 0.0;
      double t1 = 1.0;

      bool clip(double p, double q) {
        if (p.abs() < 1e-12) return q >= 0;
        final r = q / p;
        if (p < 0) {
          if (r > t1) return false;
          if (r > t0) t0 = r;
        } else {
          if (r < t0) return false;
          if (r < t1) t1 = r;
        }
        return true;
      }

      if (clip(-dx, a.longitude - minLng) &&
          clip(dx, maxLng - a.longitude) &&
          clip(-dy, a.latitude - minLat) &&
          clip(dy, maxLat - a.latitude) &&
          t0 <= t1) {
        final tm = (t0 + t1) * 0.5;
        return LatLng(a.latitude + dy * tm, a.longitude + dx * tm);
      }
    } catch (_) {}
    return LatLng(
      (a.latitude + b.latitude) * 0.5,
      (a.longitude + b.longitude) * 0.5,
    );
  }

  static const List<Shadow> _crispLabelShadows = [
    Shadow(color: Colors.black, offset: Offset(-1.1, -1.1), blurRadius: 1.5),
    Shadow(color: Colors.black, offset: Offset(1.1, -1.1), blurRadius: 1.5),
    Shadow(color: Colors.black, offset: Offset(-1.1, 1.1), blurRadius: 1.5),
    Shadow(color: Colors.black, offset: Offset(1.1, 1.1), blurRadius: 1.5),
    Shadow(color: Colors.black, offset: Offset(0, 0), blurRadius: 4.0),
  ];

  Marker _rubberDistanceLabel(
    LatLng start,
    LatLng end,
    Color color,
    int index,
  ) {
    // Use planar UTM 45N (E, N) for both angle and distance so the label
    // and polyline agree exactly, with no cos(lat) degree approximation.
    final utmStart = SurveyUnits.latLonToUtm(start.latitude, start.longitude);
    final utmEnd = SurveyUnits.latLonToUtm(end.latitude, end.longitude);
    final dE = utmEnd[1] - utmStart[1];
    final dN = utmEnd[0] - utmStart[0];
    var angle = math.atan2(-dN, dE) - _currentRotation * math.pi / 180.0;
    while (angle > math.pi) angle -= 2 * math.pi;
    while (angle < -math.pi) angle += 2 * math.pi;
    if (angle > math.pi / 2) angle -= math.pi;
    if (angle < -math.pi / 2) angle += math.pi;

    final meters = SurveyUnits.utmDistanceMeters(
      start.latitude,
      start.longitude,
      end.latitude,
      end.longitude,
    );
    final kadiStr = '${(meters / 0.201168).toStringAsFixed(1)} कड़ी';
    final baseTxt = '${SurveySettings.formatSmartDistance(meters)} ($kadiStr)';
    final tag =
        _fixStale ? 'OLD ' : (widget.isRtkFixed() ? '' : '≈ NOT FIXED ');
    final distTxt = '$tag$baseTxt';

    return Marker(
      point: _visibleEdgeAnchor(start, end),
      width: meters >= 1000.0 ? 330 : 290,
      height: 24,
      child: Transform.rotate(
        angle: angle,
        child: IgnorePointer(
          child: Center(
            child: Text(
              distTxt,
              maxLines: 1,
              style: const TextStyle(
                fontSize: 12.5,
                color: Colors.white,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.2,
                shadows: _crispLabelShadows,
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
      final d = SurveyUnits.utmDistanceMeters(
        a.latitude,
        a.longitude,
        b.latitude,
        b.longitude,
      );
      labels.add(
        Marker(
          point: _visibleEdgeAnchor(a, b),
          width: d >= 1000.0 ? 156 : 100,
          height: 22,
          child: IgnorePointer(
            child: Center(
              child: Text(
                SurveySettings.formatSmartDistance(d),
                maxLines: 1,
                style: const TextStyle(
                  fontSize: 12.5,
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.2,
                  shadows: _crispLabelShadows,
                ),
              ),
            ),
          ),
        ),
      );
    }
    return labels;
  }

  // ---- HUD Overlays ----

  double _utmDistPts(LatLng a, LatLng b) => SurveyUnits.utmDistanceMeters(
      a.latitude, a.longitude, b.latitude, b.longitude);

  ({LatLng corner, int leftIdx, int rightIdx, double offsetFt})?
      _computeTrueCorner(List<LatLng> ring, int selIdx,
          {required bool closed}) {
    final n = ring.length;
    if (n < 3 || selIdx < 0 || selIdx >= n) return null;
    if (!closed && (selIdx == 0 || selIdx == n - 1)) return null;
    int prevIdx(int idx) => (idx - 1 + n) % n;
    int nextIdx(int idx) => (idx + 1) % n;

    int l2 = selIdx;
    int l1 = prevIdx(l2);
    int stepsL = 0;
    while (stepsL < 4 && (closed || l1 > 0)) {
      if (_utmDistPts(ring[l1], ring[l2]) >= 2.2) break;
      final cand = prevIdx(l1);
      if (cand == selIdx || (!closed && cand >= l1)) break;
      l2 = l1;
      l1 = cand;
      stepsL++;
    }

    int r1 = selIdx;
    int r2 = nextIdx(r1);
    int stepsR = 0;
    while (stepsR < 4 && (closed || r2 < n - 1)) {
      if (_utmDistPts(ring[r1], ring[r2]) >= 2.2) break;
      final cand = nextIdx(r2);
      if (cand == selIdx || (!closed && cand <= r2)) break;
      r1 = r2;
      r2 = cand;
      stepsR++;
    }

    if (stepsR == 0 && (closed || nextIdx(r2) > r2)) {
      final afterR2 = nextIdx(r2);
      if (afterR2 != l1 &&
          _utmDistPts(ring[r1], ring[r2]) < 2.2 &&
          _utmDistPts(ring[r2], ring[afterR2]) >= 2.2) {
        r1 = r2;
        r2 = afterR2;
      }
    }
    if (stepsL == 0 && (closed || prevIdx(l1) < l1)) {
      final beforeL1 = prevIdx(l1);
      if (beforeL1 != r2 &&
          _utmDistPts(ring[l1], ring[l2]) < 2.2 &&
          _utmDistPts(ring[beforeL1], ring[l1]) >= 2.2) {
        l2 = l1;
        l1 = beforeL1;
      }
    }

    if (l1 == r2 || (l2 == r2 && l1 == r1)) return null;

    final uL1 = SurveyUnits.latLonToUtm(ring[l1].latitude, ring[l1].longitude);
    final uL2 = SurveyUnits.latLonToUtm(ring[l2].latitude, ring[l2].longitude);
    final uR2 = SurveyUnits.latLonToUtm(ring[r2].latitude, ring[r2].longitude);
    final uR1 = SurveyUnits.latLonToUtm(ring[r1].latitude, ring[r1].longitude);

    final dx1 = uL2[0] - uL1[0], dy1 = uL2[1] - uL1[1];
    final dx2 = uR1[0] - uR2[0], dy2 = uR1[1] - uR2[1];
    final denom = dx1 * dy2 - dy1 * dx2;
    if (denom.abs() < 1e-6) return null;

    final t = ((uR2[0] - uL1[0]) * dy2 - (uR2[1] - uL1[1]) * dx2) / denom;
    final intN = uL1[0] + t * dx1;
    final intE = uL1[1] + t * dy1;
    if (intE < 100000 || intE > 900000 || intN < 0 || intN > 10000000)
      return null;
    final ll = SurveyUnits.utmToLatLon(intN, intE);
    final corner = LatLng(ll[0], ll[1]);
    final offM = _utmDistPts(ring[selIdx], corner);
    if (offM < 0.03 || offM > 5.0) return null;

    return (
      corner: corner,
      leftIdx: l2,
      rightIdx: r1,
      offsetFt: offM * 3.280839895,
    );
  }

  Future<void> _applyTrueCornerSnap() async {
    final i = _selVertex;
    if (i == null || i < 0 || i >= _areaEditPts.length) return;
    final closed = _tool == 'area' && _areaEditPts.length >= 3;
    final tc = _computeTrueCorner(_areaEditPts, i, closed: closed);
    if (tc == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Fix corner?'),
        content: Text('The corner moves ${tc.offsetFt.toStringAsFixed(2)} ft. '
            'Area and side lengths will change.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: const Text('Fix')),
        ],
      ),
    );
    if (ok != true || !mounted || i >= _areaEditPts.length) return;
    final before = List<LatLng>.of(_areaEditPts);
    final tool = _tool;
    _safeSetState(() {
      final pts = List<LatLng>.from(_areaEditPts);
      final toRemove = <int>{};
      int cur = (tc.leftIdx + 1) % pts.length;
      int guard = 0;
      while (cur != tc.rightIdx && guard < pts.length) {
        toRemove.add(cur);
        cur = (cur + 1) % pts.length;
        guard++;
      }
      if (toRemove.isEmpty) {
        pts[i] = tc.corner;
        _selVertex = i;
      } else {
        final next = <LatLng>[];
        bool inserted = false;
        for (int idx = 0; idx < pts.length; idx++) {
          if (toRemove.contains(idx)) {
            if (!inserted) {
              next.add(tc.corner);
              _selVertex = next.length - 1;
              inserted = true;
            }
          } else {
            next.add(pts[idx]);
          }
        }
        pts
          ..clear()
          ..addAll(next);
      }
      if (pts.length < 3)
        pts
          ..clear()
          ..addAll(before);
      if (_tool == 'plot' || (_tool == '' && _plotRing.length >= 3)) {
        _plotRing = List<LatLng>.of(pts);
      } else {
        _measurePts
          ..clear()
          ..addAll(pts);
      }
    });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: const Text('Corner updated'),
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () {
          if (!mounted || _tool != tool) return;
          _safeSetState(() {
            if (_tool == 'plot' || (_tool == '' && _plotRing.length >= 3)) {
              _plotRing = List<LatLng>.of(before);
            } else {
              _measurePts
                ..clear()
                ..addAll(before);
            }
            _selVertex = null;
          });
        },
      ),
    ));
  }

  Widget _buildVertexMover() {
    // FIX66: green teardrop mover handle + red x delete for the selected corner
    final i = _selVertex;
    if ((_tool != 'area' && _tool != 'plot') ||
        i == null ||
        i < 0 ||
        i >= _areaEditPts.length ||
        !_ready) {
      return const SizedBox.shrink();
    }
    const handleDrop = 30.0;
    return Positioned.fill(
      child: LayoutBuilder(
        builder: (context, c) {
          final size = Size(c.maxWidth, c.maxHeight);
          return ValueListenableBuilder<
              ({LatLng center, double zoom, double rotation})>(
            valueListenable: _cameraHud,
            builder: (context, hud, _) {
              final cur = _areaEditPts;
              if (i >= cur.length) return const SizedBox.shrink();
              final sp = _map.camera.latLngToScreenPoint(cur[i]);
              final v = Offset(sp.x.toDouble(), sp.y.toDouble());
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  if (_vertexDragging)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: _LoupeBubble(finger: v, bounds: size),
                      ),
                    ),
                  if (!_vertexDragging)
                    Builder(builder: (context) {
                      final isPlot = _tool == 'plot' && _plotRing.length >= 3;
                      final ring = isPlot ? _plotRing : _areaEditPts;
                      final closed = isPlot ||
                          (_tool == 'area' && _areaEditPts.length >= 3);
                      final tc = _computeTrueCorner(ring, i, closed: closed);
                      if (tc == null) return const SizedBox.shrink();
                      final csp = _map.camera.latLngToScreenPoint(tc.corner);
                      final cv = Offset(csp.x.toDouble(), csp.y.toDouble());
                      return Positioned(
                        left: cv.dx - 78,
                        top: cv.dy + 14,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (!isPlot)
                              GestureDetector(
                                onTap: _applyTrueCornerSnap,
                                child: Container(
                                  height: 48,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10),
                                  decoration: BoxDecoration(
                                      color: SurveyTheme.fixedGreen,
                                      borderRadius: BorderRadius.circular(18),
                                      border: Border.all(
                                          color: Colors.white, width: 1.5),
                                      boxShadow: const [
                                        BoxShadow(
                                            blurRadius: 4,
                                            color: Colors.black54)
                                      ]),
                                  child: const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.crop_square,
                                            size: 15, color: Colors.white),
                                        SizedBox(width: 4),
                                        Text('Fix Corner',
                                            style: TextStyle(
                                                color: Colors.white,
                                                fontSize: 11,
                                                fontWeight: FontWeight.w800))
                                      ]),
                                ),
                              ),
                            if (!isPlot) const SizedBox(width: 6),
                            GestureDetector(
                              onTap: () {
                                _safeSetState(() {
                                  _cogoTarget = tc.corner;
                                  _cogoLabel = 'TRUE CORNER';
                                  _stakeIdx = null;
                                  _selVertex = null;
                                  _tool = 'stakeout';
                                });
                                _showMsg(
                                    'Stakeout set to True Corner (+${tc.offsetFt.toStringAsFixed(2)} ft).');
                              },
                              child: Container(
                                height: 48,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 10),
                                decoration: BoxDecoration(
                                    color: SurveyTheme.cyan,
                                    borderRadius: BorderRadius.circular(18),
                                    border: Border.all(
                                        color: Colors.white, width: 1.5),
                                    boxShadow: const [
                                      BoxShadow(
                                          blurRadius: 4, color: Colors.black54)
                                    ]),
                                child: const Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.near_me,
                                          size: 15, color: Colors.black),
                                      SizedBox(width: 4),
                                      Text('Stakeout',
                                          style: TextStyle(
                                              color: Colors.black,
                                              fontSize: 11,
                                              fontWeight: FontWeight.w800))
                                    ]),
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                  if (!_vertexDragging)
                    Positioned(
                      left: v.dx - 24,
                      top: v.dy - 24 - 38,
                      width: 48,
                      height: 48,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: _deleteSelectedVertex,
                        child: Center(
                          child: Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                              color: SurveyTheme.alertRed,
                              shape: BoxShape.circle,
                              border:
                                  Border.all(color: Colors.white, width: 1.8),
                              boxShadow: const [
                                BoxShadow(blurRadius: 4, color: Colors.black54),
                              ],
                            ),
                            child: const Icon(Icons.close,
                                size: 18, color: Colors.white),
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    left: v.dx - 26,
                    top: v.dy + handleDrop - 26,
                    width: 52,
                    height: 52,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanStart: (d) => _safeSetState(() {
                        _vertexDragging = true;
                        _vertexDragFinger = v + const Offset(0, handleDrop);
                      }),
                      onPanUpdate: (d) {
                        final f = (_vertexDragFinger ??
                                (v + const Offset(0, handleDrop))) +
                            d.delta;
                        _vertexDragFinger = f;
                        final target = f - const Offset(0, handleDrop);
                        final raw = _loupeScreenToLatLng(target, size,
                            _currentCenter, _currentZoom, _currentRotation);
                        final snapped = _measureSnap(raw);
                        _safeSetState(() => _moveAreaVertex(i, snapped));
                      },
                      onPanEnd: (_) => _safeSetState(() {
                        _vertexDragging = false;
                        _vertexDragFinger = null;
                        _snapNote = '';
                      }),
                      onPanCancel: () => _safeSetState(() {
                        _vertexDragging = false;
                        _vertexDragFinger = null;
                      }),
                      child: Center(
                        child: Transform.rotate(
                          angle: -3 * math.pi / 4,
                          child: Container(
                            width: 30,
                            height: 30,
                            decoration: BoxDecoration(
                              color: SurveyTheme.fixedGreen,
                              border: Border.all(color: Colors.white, width: 2),
                              borderRadius: const BorderRadius.only(
                                topLeft: Radius.circular(15),
                                topRight: Radius.circular(15),
                                bottomLeft: Radius.circular(15),
                              ),
                              boxShadow: const [
                                BoxShadow(blurRadius: 5, color: Colors.black54),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }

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
                    fontSize: 12,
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
            SurveyTheme.cyan,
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
            SurveyTheme.cyan,
            'Tap new spot for ${widget.savedNames[_movingPointIdx!]}',
            () => _safeSetState(() => _movingPointIdx = null),
          )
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
        padding: const EdgeInsets.fromLTRB(12, 2, 2, 2),
        decoration: SurveyTheme.glassPanel(
            borderColor: color, radius: 12, borderWidth: 1.3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 17, color: color),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                text,
                style: const TextStyle(
                    fontSize: 12.5, fontWeight: FontWeight.w800),
              ),
            ),
            const SizedBox(width: 4),
            InkWell(
              onTap: onClose,
              borderRadius: BorderRadius.circular(10),
              child: const SizedBox(
                width: 48,
                height: 48,
                child: Icon(Icons.close, size: 19),
              ),
            ),
          ],
        ),
      );

  Widget _rubberCard() {
    // FIX66: minimal one-line pill  Random v | Undo | Clear | x
    const modeNames = ['Free Tap', 'Points', 'Corners', 'Nearest'];
    final canEdit = _rubberMode != 3;
    Widget divider() => Container(
          width: 1,
          height: 18,
          margin: const EdgeInsets.symmetric(horizontal: 2),
          color: Colors.white24,
        );
    Widget action(String label, Color color, VoidCallback? onTap) => InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            child: Container(
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: onTap == null ? Colors.white30 : color,
                ),
              ),
            ),
          ),
        );
    return Container(
      padding: const EdgeInsets.fromLTRB(6, 0, 2, 0),
      decoration: SurveyTheme.glassPanel(
          borderColor: SurveyTheme.cyan, radius: 16, borderWidth: 1.3),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: () => unawaited(_chooseRubberBandMode()),
            borderRadius: BorderRadius.circular(8),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              child: Container(
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  '${modeNames[_rubberMode]} \u25BE',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w900,
                    color: SurveyTheme.cyan,
                  ),
                ),
              ),
            ),
          ),
          divider(),
          action(
            'Undo',
            SurveyTheme.cyan,
            canEdit && _measurePts.isNotEmpty
                ? () => _safeSetState(() {
                      _measurePts.removeLast();
                      _rubberSnapRing =
                          _measurePts.isEmpty ? null : _measurePts.last;
                    })
                : null,
          ),
          divider(),
          action(
            'Clear',
            SurveyTheme.alertRed,
            canEdit && _measurePts.isNotEmpty
                ? () => _safeSetState(() {
                      _measurePts.clear();
                      _rubberSnapRing = null;
                    })
                : null,
          ),
          divider(),
          InkWell(
            onTap: _stopRubberBand,
            borderRadius: BorderRadius.circular(8),
            child: const SizedBox(
              width: 48,
              height: 48,
              child: Icon(Icons.close, size: 19),
            ),
          ),
        ],
      ),
    );
  }

  Widget _plotCardCore() {
    // FIX66: only Dismil + Katha (+ close); no banner when nothing is picked
    if (_plotRing.length < 3) return const SizedBox.shrink();
    return _areaResultPill(
      sqM: _plotSqM,
      plotNo: _plotNumber,
      onReport: () => unawaited(
        SurveyReportGenerator.showPlotParchaSheet(
          context,
          ring: _plotRing,
          plotNumber: _plotNumber,
        ),
      ),
      onClose: _closeAreaTool,
    );
  }

  Widget _measureCardCore() {
    // FIX66: compact single-line pill (distance / feature drawing)
    final isArea = _tool == 'area';
    final accent = isArea ? SurveyTheme.fixedGreen : SurveyTheme.cyan;
    String text;
    if (isArea) {
      if (_measurePts.length < 3) {
        text = '${_measurePts.length} pts';
      } else {
        final sqM = _polygonAreaSqM(_measurePts);
        final kdShort = SurveySettings.formatKathaDhur(sqM)
            .replaceAll(' Katha ', 'k ')
            .replaceAll(' Katha', 'k')
            .replaceAll(' Dhur', 'd');
        text = '$kdShort | ${(sqM / 40.468564224).toStringAsFixed(2)} Dismil';
      }
    } else if (_measurePts.length < 2) {
      text = SurveySettings.formatSelectedDistance(0);
    } else {
      final dM = _polylineLengthMeters(_measurePts);
      text = SurveySettings.formatSelectedDistance(dM);
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(9, 2, 3, 2),
      decoration: SurveyTheme.glassPanel(borderColor: accent, radius: 13),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                text,
                maxLines: 1,
                style: const TextStyle(
                    fontSize: 12.5, fontWeight: FontWeight.w800),
              ),
            ),
          ),
          if (_snapNote.isNotEmpty) ...[
            const SizedBox(width: 6),
            Text(
              _snapNote,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: SurveyTheme.cyan,
              ),
            ),
          ],
          if (_measurePts.isNotEmpty)
            InkWell(
              onTap: _undoMeasurePoint,
              borderRadius: BorderRadius.circular(10),
              child: const SizedBox(
                width: 48,
                height: 48,
                child: Icon(Icons.undo, size: 19, color: SurveyTheme.cyan),
              ),
            ),
          if (_drawingFeatureName != null &&
              _measurePts.length >= (isArea ? 3 : 2))
            InkWell(
              onTap: _saveMeasurementFeature,
              borderRadius: BorderRadius.circular(10),
              child: const SizedBox(
                width: 48,
                height: 48,
                child:
                    Icon(Icons.save, size: 19, color: SurveyTheme.fixedGreen),
              ),
            ),
          InkWell(
            onTap: _closeAreaTool,
            borderRadius: BorderRadius.circular(10),
            child: const SizedBox(
              width: 48,
              height: 48,
              child: Icon(Icons.close, size: 19),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildZoomCluster() => Container(
        decoration: SurveyTheme.glassPanel(radius: 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _zoomBtn(
              Icons.my_location,
              'Follow Rover',
              _centerOnRover,
              color: _followGps ? SurveyTheme.cyan : SurveyTheme.textPrimary,
            ),
            const Divider(height: 1, color: SurveyTheme.border),
            _zoomBtn(Icons.layers, 'Layers and basemap', _showLayersSheet),
          ],
        ),
      );

  Widget _zoomBtn(
    IconData icon,
    String tip,
    VoidCallback onTap, {
    Color color = SurveyTheme.textPrimary,
  }) =>
      Semantics(
        button: true,
        label: tip,
        child: Tooltip(
          message: tip,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: 48,
              height: 48,
              child: Icon(icon, size: 24, color: color),
            ),
          ),
        ),
      );

  Widget _buildBottomLeftTelemetry() =>
      ValueListenableBuilder<({LatLng center, double zoom, double rotation})>(
        valueListenable: _cameraHud,
        builder: (_, hud, __) {
          final mpp = 156543.03392 *
              math.cos(hud.center.latitude * math.pi / 180.0).abs() /
              math.pow(2.0, hud.zoom.clamp(1.0, 28.0));
          const steps = [
            1.0,
            2.0,
            5.0,
            10.0,
            20.0,
            50.0,
            100.0,
            200.0,
            500.0,
            1000.0,
            2000.0,
            5000.0
          ];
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
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: SurveyTheme.textPrimary,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'Z${hud.zoom.toStringAsFixed(1)}',
                          style: const TextStyle(
                            fontSize: 12,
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
            ],
          );
        },
      );

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        _LoupePicker(
          enabled: _addingPoint ||
              _movingPointIdx != null ||
              _tool == 'dist' ||
              _tool == 'area' ||
              (_tool == 'rubber' && _rubberMode != 3),
          onPick: (p, size) => _handleMapTap(_loupeScreenToLatLng(
              p, size, _currentCenter, _currentZoom, _currentRotation)),
          child: RepaintBoundary(
            key: _mapCaptureKey,
            child: FlutterMap(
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
                  if (hasGesture) SurveyPerfGuardian.markMotion(); // FIX70
                  _currentCenter = camera.center;
                  _currentZoom = camera.zoom;
                  _currentRotation = camera.rotation;
                  if (hasGesture && _followGps) {
                    _followGps = false;
                  }
                  _notifyCameraHud();
                },
                onTap: (_, pt) {
                  // Normal view: one tap on a saved point or plot corner navigates.
                  if (_tool == '' &&
                      _coordPick == null &&
                      !_addingPoint &&
                      !_pickingMovePoint &&
                      !_pickingDeletePoint &&
                      _movingPointIdx == null) {
                    final corner = _snapTapPoint(pt, px: 24);
                    if (corner != pt) {
                      _safeSetState(() {
                        _tool = 'stakeout';
                        _stakeIdx = null;
                        _cogoTarget = corner;
                        _cogoLabel = 'Plot Corner';
                      });
                      widget.onSpeak('Navigation started');
                      return;
                    }
                  }
                  _handleMapTap(pt);
                },
              ),
              children: _buildMapLayers(),
            ),
          ),
        ),
        _buildVertexMover(), // FIX66
        Positioned(
          top: 10,
          left: 10,
          right: 10,
          child: _buildTopHud(),
        ),
        if (_tool == 'stakeout' && _stakeTarget != null)
          Positioned(
            left: 8,
            right: 8,
            bottom: 112,
            child: Builder(
              builder: (context) {
                final r = _roverLatLng;
                final t = _stakeTarget!;
                double? dist, dE, dN;
                if (r != null) {
                  final uR = SurveyUnits.latLonToUtm(r.latitude, r.longitude);
                  final uT = SurveyUnits.latLonToUtm(t.latitude, t.longitude);
                  dN = uT[0] - uR[0];
                  dE = uT[1] - uR[1];
                  dist = math.sqrt(dE * dE + dN * dN);
                }
                final locked =
                    dist != null && dist <= 0.03 && widget.isRtkFixed();
                return StakeoutPro(
                  label: _stakeLabel,
                  dist: dist,
                  dE: dE,
                  dN: dN,
                  locked: locked,
                  stale: r == null,
                  isRtkFixed: widget.isRtkFixed,
                  onClose: () => _safeSetState(() {
                    _tool = '';
                    _stakeIdx = null;
                    _cogoTarget = null;
                  }),
                );
              },
            ),
          ),
        Positioned(
          left: 10,
          bottom: 10,
          child: _buildBottomLeftTelemetry(),
        ),
        if (MediaQuery.sizeOf(context).height >= 520) ...[
          const Positioned(
            left: 10,
            right: 68,
            bottom: 62,
            child: _SurveyAiDiagnosticBar(),
          ),
          Positioned(
            left: 10,
            bottom: 94,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onOpenAiChat,
                child: Container(
                  padding: const EdgeInsets.fromLTRB(4, 3, 10, 3),
                  decoration: BoxDecoration(
                      color: const Color(0xE60B192C),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(
                          color: const Color(0xFF40C4FF), width: 1.3)),
                  child: const Row(mainAxisSize: MainAxisSize.min, children: [
                    AiRobotChatAvatar(size: 34),
                    SizedBox(width: 6),
                    Text('AI Chat',
                        style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            fontSize: 12)),
                  ]),
                ),
              ),
              const SizedBox(width: 6),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onVoiceAiQuery,
                child: Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                      color: const Color(0xE60B192C),
                      shape: BoxShape.circle,
                      border: Border.all(
                          color: const Color(0xFF00E5FF), width: 1.3)),
                  child:
                      const Icon(Icons.mic, color: Color(0xFF00E5FF), size: 20),
                ),
              ),
            ]),
          ),
        ],
        Positioned(
          right: 10,
          bottom: 10,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (widget.copilotButton != null) ...[
                widget.copilotButton!,
                const SizedBox(height: 8),
              ],
              _buildZoomCluster(),
            ],
          ),
        ),
      ],
    );
  }
}

/// FIX70: Compact bottom AI diagnostic bar. Auto-hides after 3 s
/// (SurveyAI.barAutoDismiss), TAP anywhere = dismiss now,
/// (i) icon / long-press = full details + history + optional Cloud AI.
class _SurveyAiDiagnosticBar extends StatelessWidget {
  const _SurveyAiDiagnosticBar();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SurveyDiagnostic?>(
      valueListenable: SurveyAI.latestDiagnostic,
      builder: (context, diag, _) {
        if (diag == null) return const SizedBox.shrink();
        final (Color accent, IconData icon) = switch (diag.severity) {
          DiagnosticSeverity.error => (
              SurveyTheme.alertRed,
              Icons.error_outline
            ),
          DiagnosticSeverity.warning => (SurveyTheme.cyan, Icons.error_outline),
          DiagnosticSeverity.info => (
              SurveyTheme.fixedGreen,
              Icons.auto_awesome
            ),
        };
        return Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: SurveyAI.clear,
            onLongPress: () => _showDetailsDialog(context, diag),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: BoxDecoration(
                color: const Color(0xEB060A12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: accent.withOpacity(0.85), width: 1.1),
                boxShadow: const [
                  BoxShadow(blurRadius: 8, color: Colors.black54),
                ],
              ),
              child: Row(
                children: [
                  Icon(icon, size: 14, color: accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '${diag.title}: ${diag.detail}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  GestureDetector(
                    onTap: () => _showDetailsDialog(context, diag),
                    child: const Padding(
                      padding: EdgeInsets.all(2),
                      child: Icon(Icons.info_outline,
                          size: 15, color: Colors.white70),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void _showDetailsDialog(BuildContext context, SurveyDiagnostic diag) {
    String? cloudText;
    var cloudBusy = false;
    final accent = diag.severity == DiagnosticSeverity.error
        ? SurveyTheme.alertRed
        : diag.severity == DiagnosticSeverity.warning
            ? SurveyTheme.cyan
            : SurveyTheme.fixedGreen;
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          backgroundColor: const Color(0xFF0E1520),
          title: Row(
            children: [
              Icon(
                diag.severity == DiagnosticSeverity.error
                    ? Icons.error_outline
                    : diag.severity == DiagnosticSeverity.warning
                        ? Icons.error_outline
                        : Icons.auto_awesome,
                color: accent,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${diag.source} · ${diag.title}',
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: double.infinity,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 320),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SelectableText(
                      diag.formattedCopyText,
                      style:
                          const TextStyle(fontSize: 12.5, color: Colors.white),
                    ),
                    if (SurveyCloudAi.enabled) ...[
                      const SizedBox(height: 10),
                      if (cloudBusy)
                        const LinearProgressIndicator(minHeight: 2)
                      else if (cloudText != null)
                        SelectableText(
                          cloudText!,
                          style: const TextStyle(
                            fontSize: 12,
                            color: SurveyTheme.cyan,
                          ),
                        )
                      else
                        TextButton.icon(
                          onPressed: () async {
                            final prefs = await SharedPreferences.getInstance();
                            var consent =
                                prefs.getBool('ai_cloud_privacy_consent_v1') ??
                                    false;
                            if (!consent) {
                              consent = await showDialog<bool>(
                                    context: ctx,
                                    builder: (noticeCtx) => AlertDialog(
                                      title:
                                          const Text('Cloud AI Privacy Notice'),
                                      content: const Text(
                                          'The diagnostic text shown here will be sent to the configured cloud AI provider for explanation. Continue only if you agree to share this diagnostic information.'),
                                      actions: [
                                        TextButton(
                                            onPressed: () =>
                                                Navigator.pop(noticeCtx, false),
                                            child: const Text('Not now')),
                                        FilledButton(
                                            onPressed: () =>
                                                Navigator.pop(noticeCtx, true),
                                            child:
                                                const Text('Allow cloud AI')),
                                      ],
                                    ),
                                  ) ??
                                  false;
                              if (consent)
                                await prefs.setBool(
                                    'ai_cloud_privacy_consent_v1', true);
                            }
                            if (!consent) return;
                            setS(() => cloudBusy = true);
                            final r = await SurveyCloudAi.explain(diag);
                            if (!ctx.mounted) return;
                            setS(() {
                              cloudBusy = false;
                              cloudText = r;
                            });
                          },
                          icon: const Icon(Icons.cloud_outlined, size: 15),
                          label: const Text('Explain with Cloud AI'),
                        ),
                    ],
                    if (SurveyAI.history.length > 1) ...[
                      const Divider(height: 18, color: Colors.white24),
                      const Text(
                        'Recent Diagnostics',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: Colors.white60,
                        ),
                      ),
                      const SizedBox(height: 6),
                      for (final h in SurveyAI.history.skip(1).take(6))
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text(
                            h.formattedCopyText,
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.white70,
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton.icon(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: diag.formattedCopyText));
                Navigator.pop(ctx);
              },
              icon: const Icon(Icons.copy, size: 15),
              label: const Text('Copy'),
            ),
            TextButton(
              onPressed: () {
                SurveyAI.clear();
                Navigator.pop(ctx);
              },
              child: const Text('Dismiss'),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Precision Loupe: long-press (hold) then drag -> round magnifier with a '+'
// crosshair floats above the finger; release picks the exact crosshair spot.
// A quick tap still works exactly as before. Used by 2-Point Georeference
// (plan + satellite) and Map Measurement.
// ---------------------------------------------------------------------------

LatLng _loupeScreenToLatLng(
  Offset local,
  Size size,
  LatLng center,
  double zoom,
  double rotationDeg,
) {
  final world = 256.0 * math.pow(2.0, zoom).toDouble();
  double projY(double lat) {
    final s = math.sin(lat * math.pi / 180.0).clamp(-0.9999, 0.9999).toDouble();
    return (0.5 - math.log((1.0 + s) / (1.0 - s)) / (4.0 * math.pi)) * world;
  }

  var dx = local.dx - size.width / 2.0;
  var dy = local.dy - size.height / 2.0;
  if (rotationDeg.abs() > 1e-6) {
    final r = -rotationDeg * math.pi / 180.0;
    final c = math.cos(r);
    final s = math.sin(r);
    final nx = dx * c - dy * s;
    final ny = dx * s + dy * c;
    dx = nx;
    dy = ny;
  }
  final px = (center.longitude + 180.0) / 360.0 * world + dx;
  final py = projY(center.latitude) + dy;
  final lon = px / world * 360.0 - 180.0;
  final n = math.pi - 2.0 * math.pi * py / world;
  final lat = 180.0 / math.pi * math.atan(0.5 * (math.exp(n) - math.exp(-n)));
  return LatLng(lat.clamp(-85.0, 85.0).toDouble(), lon);
}

class _LoupePicker extends StatefulWidget {
  final bool tapToPick;
  final bool fixedCenterPick;
  const _LoupePicker({
    this.tapToPick = false,
    this.fixedCenterPick = false,
    required this.enabled,
    required this.onPick,
    required this.child,
  });

  final bool enabled;
  final void Function(Offset local, Size size) onPick;
  final Widget child;

  @override
  State<_LoupePicker> createState() => _LoupePickerState();
}

class _LoupePickerState extends State<_LoupePicker> {
  final ValueNotifier<Offset?> _finger = ValueNotifier<Offset?>(null);
  int? _tapPointer;
  Offset? _tapDownPosition;
  bool _tapMoved = false;
  bool _multiPointerGesture = false;
  bool _longPressTriggered = false;

  void _pointerDown(PointerDownEvent event) {
    if (_tapPointer != null) {
      // A pinch/rotate gesture must never be interpreted as a point pick.
      _multiPointerGesture = true;
      return;
    }
    _tapPointer = event.pointer;
    _tapDownPosition = event.localPosition;
    _tapMoved = false;
    _multiPointerGesture = false;
    _longPressTriggered = false;
  }

  void _pointerMove(PointerMoveEvent event) {
    if (event.pointer != _tapPointer || _tapDownPosition == null) return;
    if ((event.localPosition - _tapDownPosition!).distance > 12.0) {
      _tapMoved = true;
    }
  }

  void _pointerUp(PointerUpEvent event, Size size) {
    if (event.pointer != _tapPointer) return;
    final shouldPick = widget.enabled &&
        widget.tapToPick &&
        !_tapMoved &&
        !_multiPointerGesture &&
        !_longPressTriggered;
    final position =
        widget.fixedCenterPick ? size.center(Offset.zero) : event.localPosition;
    _tapPointer = null;
    _tapDownPosition = null;
    _tapMoved = false;
    _multiPointerGesture = false;
    if (shouldPick) widget.onPick(position, size);
  }

  void _pointerCancel(PointerCancelEvent event) {
    if (event.pointer != _tapPointer) return;
    _tapPointer = null;
    _tapDownPosition = null;
    _tapMoved = false;
    _multiPointerGesture = false;
  }

  @override
  void dispose() {
    _finger.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final on = widget.enabled;
    return LayoutBuilder(
      builder: (context, c) {
        final size = Size(
          c.maxWidth.isFinite ? c.maxWidth : 0.0,
          c.maxHeight.isFinite ? c.maxHeight : 0.0,
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            // Raw pointer observation does not compete with InteractiveViewer
            // in Flutter's gesture arena. Pan/pinch stays with the viewer;
            // only a stationary, single-pointer release is treated as a tap.
            Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: on ? _pointerDown : null,
              onPointerMove: on ? _pointerMove : null,
              onPointerUp: on ? (e) => _pointerUp(e, size) : null,
              onPointerCancel: on ? _pointerCancel : null,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onLongPressStart: on
                    ? (d) {
                        _longPressTriggered = true;
                        _finger.value = widget.fixedCenterPick
                            ? size.center(Offset.zero)
                            : d.localPosition;
                      }
                    : null,
                onLongPressMoveUpdate: on
                    ? (d) => _finger.value = widget.fixedCenterPick
                        ? size.center(Offset.zero)
                        : d.localPosition
                    : null,
                onLongPressEnd: on
                    ? (d) {
                        _finger.value = null;
                        _longPressTriggered = true;
                        widget.onPick(
                            widget.fixedCenterPick
                                ? size.center(Offset.zero)
                                : d.localPosition,
                            size);
                      }
                    : null,
                onLongPressCancel: on ? () => _finger.value = null : null,
                child: widget.child,
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: ValueListenableBuilder<Offset?>(
                  valueListenable: _finger,
                  builder: (context, f, _) {
                    if (f == null) return const SizedBox.shrink();
                    return _LoupeBubble(finger: f, bounds: size);
                  },
                ),
              ),
            ),
            if (widget.fixedCenterPick)
              const Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(painter: _FixedCenterReticlePainter()),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _FixedCenterReticlePainter extends CustomPainter {
  const _FixedCenterReticlePainter();
  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final p = Paint()
      ..color = const Color(0xFFFF1744)
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke;
    canvas.drawLine(Offset(c.dx - 15, c.dy), Offset(c.dx - 4, c.dy), p);
    canvas.drawLine(Offset(c.dx + 4, c.dy), Offset(c.dx + 15, c.dy), p);
    canvas.drawLine(Offset(c.dx, c.dy - 15), Offset(c.dx, c.dy - 4), p);
    canvas.drawLine(Offset(c.dx, c.dy + 4), Offset(c.dx, c.dy + 15), p);
    canvas.drawCircle(c, 2.0, p);
  }

  @override
  bool shouldRepaint(covariant _FixedCenterReticlePainter oldDelegate) => false;
}

class _LoupeBubble extends StatelessWidget {
  const _LoupeBubble({required this.finger, required this.bounds});

  final Offset finger;
  final Size bounds;

  static const double _d = 120.0;
  static const double _lift = 96.0;

  @override
  Widget build(BuildContext context) {
    const r = _d / 2.0;
    final cx = finger.dx
        .clamp(r + 6.0, math.max(r + 6.0, bounds.width - r - 6.0))
        .toDouble();
    var cy = finger.dy - _lift;
    if (cy - r < 6.0)
      cy = finger.dy + _lift; // near top edge: show below finger
    cy = cy
        .clamp(r + 6.0, math.max(r + 6.0, bounds.height - r - 6.0))
        .toDouble();
    final center = Offset(cx, cy);
    return Stack(
      children: [
        Positioned(
          left: cx - r,
          top: cy - r,
          width: _d,
          height: _d,
          child: Stack(
            children: [
              RawMagnifier(
                size: const Size(_d, _d),
                magnificationScale: 3.0,
                focalPointOffset: finger - center,
                decoration: MagnifierDecoration(
                  shape: const CircleBorder(
                    side: BorderSide(color: Color(0xFF00E5FF), width: 3),
                  ),
                  shadows: const [
                    BoxShadow(blurRadius: 12, color: Color(0xAA000000)),
                  ],
                ),
              ),
              const CustomPaint(
                size: Size(_d, _d),
                painter: _LoupeCrossPainter(),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _LoupeCrossPainter extends CustomPainter {
  const _LoupeCrossPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final halo = Paint()
      ..color = Colors.black87
      ..strokeWidth = 3.4
      ..style = PaintingStyle.stroke;
    final line = Paint()
      ..color = const Color(0xFFFF1744)
      ..strokeWidth = 1.4
      ..style = PaintingStyle.stroke;
    const arm = 24.0;
    const gap = 3.0;
    for (final p in [halo, line]) {
      canvas.drawLine(Offset(c.dx - arm, c.dy), Offset(c.dx - gap, c.dy), p);
      canvas.drawLine(Offset(c.dx + gap, c.dy), Offset(c.dx + arm, c.dy), p);
      canvas.drawLine(Offset(c.dx, c.dy - arm), Offset(c.dx, c.dy - gap), p);
      canvas.drawLine(Offset(c.dx, c.dy + gap), Offset(c.dx, c.dy + arm), p);
    }
    canvas.drawCircle(c, 1.6, Paint()..color = const Color(0xFFFF1744));
  }

  @override
  bool shouldRepaint(covariant _LoupeCrossPainter old) => false;
}

// ---------------------------------------------------------------------------
// FIX66: per-project imported map / CAD layer persistence helpers
// ---------------------------------------------------------------------------

List<DxfControlPair> _fix66DecodePairs(Object? raw) {
  final out = <DxfControlPair>[];
  if (raw is! List) return out;
  for (final it in raw) {
    if (it is! Map) continue;
    final sx = (it['sx'] as num?)?.toDouble();
    final sy = (it['sy'] as num?)?.toDouble();
    final lat = (it['lat'] as num?)?.toDouble();
    final lon = (it['lon'] as num?)?.toDouble();
    if (sx == null || sy == null || lat == null || lon == null) continue;
    out.add(DxfControlPair(
        source: Offset(sx, sy),
        target: LatLng(lat, lon),
        active: it['active'] is bool ? it['active'] as bool : true));
  }
  return out;
}

/// JSON description of an imported layer (null = not a persistable import).
Map<String, dynamic>? mapLayerToProjectJson(MapLayer l) {
  if (l.sourcePath.isEmpty ||
      l.isRecordedFeature ||
      l.name.startsWith('Photo_')) {
    return null;
  }
  if (l.needsGeoreference) return null; // not yet georeferenced
  final j = <String, dynamic>{
    'path': l.sourcePath,
    'name': l.name,
    'kind': l.kind.name,
    'visible': l.visible,
    'opacity': l.opacity,
    'zone': l.utmZone,
    'hemisphere': l.utmNorth ? 'N' : 'S',
    if (l.coordSystem == 'WGS84') 'crs': 'WGS84',
  };
  final pm = RegExp(r'\(p\.(\d+)\)$').firstMatch(l.name);
  if (pm != null) j['page'] = int.tryParse(pm.group(1)!) ?? 1;
  if (l.kind == LayerKind.image && !l.isGeoPdf && l.imageBounds != null) {
    j['corners'] = [
      for (final c in [l.imageTopLeft, l.imageBottomLeft, l.imageBottomRight])
        c == null ? null : [c.latitude, c.longitude],
    ];
    final b = l.imageBounds!;
    j['bounds'] = [b.south, b.west, b.north, b.east];
  }
  if (l.dxfControlPairs.isNotEmpty) {
    j['pairs'] = [
      for (final p in l.dxfControlPairs)
        {
          'sx': p.source.dx,
          'sy': p.source.dy,
          'lat': p.target.latitude,
          'lon': p.target.longitude,
          'active': p.active,
        },
    ];
    j['rot'] = l.dxfExtraRotationDeg;
    if (l.dxfTransformModel != null) {
      j['transformModel'] = l.dxfTransformModel!.name;
    }
  }
  return j;
}

/// Re-creates an imported layer from [mapLayerToProjectJson] output.
/// Returns null when the source file is gone or cannot be restored.
Future<MapLayer?> mapLayerFromProjectJson(
  BuildContext context,
  LayerManager lm,
  Map<String, dynamic> j,
) async {
  final path = j['path']?.toString() ?? '';
  if (path.isEmpty || !await File(path).exists()) return null;
  final baseName = path.split(RegExp(r'[/\\]')).last;
  final name = j['name']?.toString() ?? baseName;
  final ext =
      baseName.contains('.') ? baseName.split('.').last.toLowerCase() : '';
  final crs = savedLayerCrs(j);
  MapLayer? layer;

  if (const {'dxf', 'dwg', 'kml', 'kmz', 'geojson', 'json'}.contains(ext)) {
    final ds = await parseVectorPathIsolate(
      path: path,
      extension: ext == 'dwg' ? 'dxf' : ext,
      zone: crs.zone,
      north: crs.north,
      allowSmallWgs84: crs.smallWgs84,
    );
    for (final w in ds.importWarnings) {
      SurveyAI.warn('Import Warning', w, source: 'Import');
    }
    layer = MapLayer(id: lm.nextId(), name: name, kind: LayerKind.vector)
      ..compactDataset = ds
      ..coordSystem = ds.coordSystem
      ..isLocalDxf = ds.isLocal
      ..dxfGeoreferenced = !ds.isLocal
      ..extent = ds.geoBounds;
    if (ds.isLocal) {
      final pairs = _fix66DecodePairs(j['pairs']);
      final savedModelName = j['transformModel'] as String?;
      GeorefModel? savedModel;
      if (savedModelName != null) {
        for (final candidate in GeorefModel.values) {
          if (candidate.name == savedModelName) {
            savedModel = candidate;
            break;
          }
        }
      }
      final used = pairs.where((p) => p.active).toList();
      final fit = _restoreFit(used, savedModel);
      if (fit == null) return null;
      final rotDeg = (j['rot'] as num?)?.toDouble() ?? 0.0;
      final rad = rotDeg * math.pi / 180.0;
      final g = ds.transformToGeographic(
        (s) => fit.transform(s, extraRotationRad: rad),
      );
      layer
        ..compactDataset = g
        ..isLocalDxf = false
        ..dxfGeoreferenced = true
        ..coordSystem = 'GEOREF'
        ..extent = g.geoBounds
        ..dxfExtraRotationDeg = rotDeg
        ..dxfTransformModel = savedModel;
      layer.dxfControlPairs
        ..clear()
        ..addAll(pairs);
    }
  } else if (ext == 'mbtiles') {
    final src = await MbtilesSource.open(path);
    layer = MapLayer(id: lm.nextId(), name: name, kind: LayerKind.tiles)
      ..tiles = src
      ..provider = MbtilesTileProvider(src)
      ..coordSystem = 'WGS84'
      ..extent = src.bounds;
  } else if (ext == 'pdf') {
    if (!context.mounted) return null;
    final sheet = _ImportSheet(lm: lm, host: context);
    layer = await sheet._loadPdf(
      context,
      path,
      baseName,
      ScaffoldMessenger.of(context),
      forcePage: (j['page'] as num?)?.toInt() ?? 1,
    );
    if (layer == null) return null;
    layer.name = name;
    if (layer.kind == LayerKind.vector &&
        layer.isLocalDxf &&
        layer.compactDataset != null) {
      final pairs = _fix66DecodePairs(j['pairs']);
      final savedModelName = j['transformModel'] as String?;
      GeorefModel? savedModel;
      if (savedModelName != null) {
        for (final candidate in GeorefModel.values) {
          if (candidate.name == savedModelName) {
            savedModel = candidate;
            break;
          }
        }
      }
      final used = pairs.where((p) => p.active).toList();
      final fit = _restoreFit(used, savedModel);
      if (fit != null) {
        final rotDeg = (j['rot'] as num?)?.toDouble() ?? 0.0;
        final rad = rotDeg * math.pi / 180.0;
        final g = layer.compactDataset!.transformToGeographic(
          (s) => fit.transform(s, extraRotationRad: rad),
        );
        layer..compactDataset = g;
        KhesraSearchEngine.indexAllKhesrasAsync([layer]);
        layer
          ..isLocalDxf = false
          ..dxfGeoreferenced = true
          ..coordSystem = 'GEOREF'
          ..extent = g.geoBounds
          ..dxfExtraRotationDeg = rotDeg
          ..dxfTransformModel = savedModel;
        layer.dxfControlPairs
          ..clear()
          ..addAll(pairs);
      }
    }
  } else if (const {'jpg', 'jpeg', 'png'}.contains(ext)) {
    final provider = ResizeImage.resizeIfNeeded(
      _ImportSheet._maxImageDimension,
      _ImportSheet._maxImageDimension,
      FileImage(File(path)),
    );
    final sheet = _ImportSheet(lm: lm, host: context);
    final ratio = await sheet._imageAspectRatio(provider);
    layer = MapLayer(id: lm.nextId(), name: name, kind: LayerKind.image)
      ..image = provider
      ..imageAspectRatio = ratio;
  } else {
    return null;
  }

  // Georeference of rasters / non-GeoPDF PDFs.
  if (layer.kind == LayerKind.image && !layer.isGeoPdf) {
    final b = j['bounds'];
    if (b is List && b.length == 4) {
      final bounds = LatLngBounds(
        LatLng((b[0] as num).toDouble(), (b[1] as num).toDouble()),
        LatLng((b[2] as num).toDouble(), (b[3] as num).toDouble()),
      );
      layer
        ..imageBounds = bounds
        ..extent = bounds;
      final c = j['corners'];
      if (c is List && c.length == 3) {
        LatLng? ll(Object? v) => (v is List && v.length == 2)
            ? LatLng((v[0] as num).toDouble(), (v[1] as num).toDouble())
            : null;
        layer
          ..imageTopLeft = ll(c[0])
          ..imageBottomLeft = ll(c[1])
          ..imageBottomRight = ll(c[2]);
      }
    }
    final pairs = _fix66DecodePairs(j['pairs']);
    if (pairs.isNotEmpty) {
      layer.dxfControlPairs
        ..clear()
        ..addAll(pairs);
    }
  }
  if (layer.needsGeoreference) return null;

  layer
    ..sourcePath = path
    ..utmZone = crs.zone
    ..utmNorth = crs.north
    ..visible = j['visible'] != false
    ..opacity = ((j['opacity'] as num?)?.toDouble() ?? layer.opacity)
        .clamp(0.0, 1.0)
        .toDouble();
  return layer;
}

Future<List<PdfPageInfo>> _runReadPagesIsolate(Uint8List b) =>
    Isolate.run(() => readPdfPages(b));

Future<CompactVectorDataset?> _runExtractPageIsolate(
        Uint8List b, List<Uint8List>? streams) =>
    Isolate.run(() => extractPdfVectorDatasetIsolate(b, pageStreams: streams));
