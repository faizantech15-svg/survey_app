import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:printing/printing.dart' show Printing, PdfRaster;
import 'package:sqflite/sqflite.dart';
import 'package:xml/xml.dart';

import 'dxf.dart';
import 'nmea.dart';
import 'units.dart';

// ---------------------------------------------------------------------------
// Layer model
// ---------------------------------------------------------------------------

enum LayerKind { vector, image, tiles }

class MapLayer {
  MapLayer({required this.id, required this.name, required this.kind});

  final int id;
  String name;
  final LayerKind kind;
  bool visible = true;
  double opacity = 1.0;

  // Vector
  List<Polyline> lines = const [];
  List<Polygon> polygons = const [];
  List<CircleMarker> dots = const [];

  // Image / PDF
  ImageProvider? image;
  LatLngBounds? imageBounds;

  // MBTiles
  MbtilesSource? tiles;
  TileProvider? provider;

  // Zoom-to extent
  LatLngBounds? extent;
}

class LayerManager extends ChangeNotifier {
  final List<MapLayer> layers = [];
  MapLayer? pendingGeoref;
  LatLngBounds? focus;
  int focusNonce = 0;
  int _seq = 0;

  int nextId() => ++_seq;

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
// MBTiles (offline raster tiles)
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
      LatLngBounds? b;
      final parts = (meta['bounds'] ?? '').split(',');
      if (parts.length == 4) {
        final v = parts.map((e) => double.tryParse(e.trim())).toList();
        if (!v.contains(null)) {
          b = LatLngBounds(LatLng(v[1]!, v[0]!), LatLng(v[3]!, v[2]!));
        }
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
  ) => MultiFrameImageStreamCompleter(codec: _load(decode), scale: 1.0);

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
// Coordinate helpers & parsers
// ---------------------------------------------------------------------------

/// UTM (E, N) -> WGS84 LatLng.
LatLng utmToLatLng(double easting, double northing, int zone, bool north) {
  const a = 6378137.0, f = 1 / 298.257223563, k0 = 0.9996;
  final e2 = f * (2 - f), ep2 = e2 / (1 - e2);
  final x = easting - 500000.0;
  final y = north ? northing : northing - 10000000.0;
  final m = y / k0;
  final mu = m / (a * (1 - e2 / 4 - 3 * e2 * e2 / 64 - 5 * e2 * e2 * e2 / 256));
  final e1 = (1 - math.sqrt(1 - e2)) / (1 + math.sqrt(1 - e2));
  final phi1 =
      mu +
      (3 * e1 / 2 - 27 * math.pow(e1, 3) / 32) * math.sin(2 * mu) +
      (21 * e1 * e1 / 16 - 55 * math.pow(e1, 4) / 32) * math.sin(4 * mu) +
      (151 * math.pow(e1, 3) / 96) * math.sin(6 * mu) +
      (1097 * math.pow(e1, 4) / 512) * math.sin(8 * mu);
  final s = math.sin(phi1), c = math.cos(phi1), t = math.tan(phi1);
  final n1 = a / math.sqrt(1 - e2 * s * s);
  final t1 = t * t, c1 = ep2 * c * c;
  final r1 = a * (1 - e2) / math.pow(1 - e2 * s * s, 1.5);
  final d = x / (n1 * k0);
  final lat =
      phi1 -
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
  final lon =
      lon0 +
      (d -
              (1 + 2 * t1 + c1) * math.pow(d, 3) / 6 +
              (5 - 2 * c1 + 28 * t1 - 3 * c1 * c1 + 8 * ep2 + 24 * t1 * t1) *
                  math.pow(d, 5) /
                  120) /
          c;
  return LatLng(lat * 180 / math.pi, lon * 180 / math.pi);
}

class _Geo {
  final List<List<LatLng>> lines = [];
  final List<List<List<LatLng>>> polys = []; // [outer, hole1, hole2...]
  final List<LatLng> pts = [];
}

LatLng _lonLat(dynamic c) {
  final lon = (c[0] as num).toDouble();
  final lat = (c[1] as num).toDouble();
  if (lat.abs() > 90 || lon.abs() > 180) {
    throw const FormatException('Coordinates must be WGS84 (lat/lon).');
  }
  return LatLng(lat, lon);
}

void _geoJson(dynamic g, _Geo out) {
  if (g is! Map) return;
  final c = g['coordinates'];
  switch (g['type']) {
    case 'Point':
      out.pts.add(_lonLat(c));
      break;
    case 'MultiPoint':
      for (final p in c as List) {
        out.pts.add(_lonLat(p));
      }
      break;
    case 'LineString':
      out.lines.add([for (final p in c as List) _lonLat(p)]);
      break;
    case 'MultiLineString':
      for (final l in c as List) {
        out.lines.add([for (final p in l as List) _lonLat(p)]);
      }
      break;
    case 'Polygon':
      out.polys.add([
        for (final r in c as List) [for (final p in r as List) _lonLat(p)],
      ]);
      break;
    case 'MultiPolygon':
      for (final poly in c as List) {
        out.polys.add([
          for (final r in poly as List) [for (final p in r as List) _lonLat(p)],
        ]);
      }
      break;
    case 'GeometryCollection':
      for (final x in (g['geometries'] as List? ?? const [])) {
        _geoJson(x, out);
      }
      break;
    case 'Feature':
      _geoJson(g['geometry'], out);
      break;
    case 'FeatureCollection':
      for (final f in (g['features'] as List? ?? const [])) {
        _geoJson(f, out);
      }
      break;
  }
}

_Geo _parseGeoJson(String text) {
  final out = _Geo();
  _geoJson(jsonDecode(text), out);
  return out;
}

_Geo _parseKml(String text) {
  final out = _Geo();
  final doc = XmlDocument.parse(text);
  for (final c in doc.findAllElements('coordinates')) {
    final pts = <LatLng>[];
    for (final tok in c.innerText.trim().split(RegExp(r'\s+'))) {
      if (tok.isEmpty) continue;
      final p = tok.split(',');
      if (p.length < 2) continue;
      pts.add(_lonLat([double.parse(p[0]), double.parse(p[1])]));
    }
    if (pts.isEmpty) continue;
    final parent = c.parentElement?.name.local;
    if (parent == 'Point') {
      out.pts.add(pts.first);
    } else if (parent == 'LineString') {
      out.lines.add(pts);
    } else if (parent == 'LinearRing') {
      final role = c.parentElement?.parentElement?.name.local;
      if (role == 'innerBoundaryIs' && out.polys.isNotEmpty) {
        out.polys.last.add(pts);
      } else if (role == 'outerBoundaryIs' || role == 'innerBoundaryIs') {
        out.polys.add([pts]);
      } else {
        out.lines.add(pts);
      }
    }
  }
  return out;
}

DxfData _parseDxfIsolate(String text) => parseDxf(text);

const _palette = <Color>[
  Color(0xFFFFEA00),
  Color(0xFF00E5FF),
  Color(0xFFFF9100),
  Color(0xFFE040FB),
  Color(0xFF76FF03),
  Color(0xFFFF5252),
];

MapLayer _vectorLayer(
  LayerManager lm,
  String name,
  List<List<LatLng>> lines,
  List<List<List<LatLng>>> polys,
  List<LatLng> pts,
) {
  final all = <LatLng>[
    for (final l in lines) ...l,
    for (final p in polys) ...p.first,
    ...pts,
  ];
  if (all.isEmpty) throw 'No drawable geometry found in file.';
  final color = _palette[lm.layers.length % _palette.length];
  final layer = MapLayer(id: lm.nextId(), name: name, kind: LayerKind.vector);
  layer.lines = [
    for (final l in lines)
      if (l.length > 1) Polyline(points: l, strokeWidth: 2, color: color),
  ];
  layer.polygons = [
    for (final p in polys)
      if (p.first.length > 2)
        Polygon(
          points: p.first,
          holePointsList: p.length > 1 ? p.sublist(1) : null,
          color: color.withOpacity(0.18),
          borderColor: color,
          borderStrokeWidth: 2,
        ),
  ];
  layer.dots = [
    for (final p in pts)
      CircleMarker(
        point: p,
        radius: 4,
        color: color,
        borderColor: Colors.black,
        borderStrokeWidth: 1,
      ),
  ];
  layer.extent = LatLngBounds.fromPoints(all);
  return layer;
}

String _errText(Object e) {
  if (e is String) return e;
  if (e is FormatException) return e.message;
  final s = e.toString();
  return s.startsWith('Exception: ') ? s.substring(11) : s;
}

// ---------------------------------------------------------------------------
// Import sheet
// ---------------------------------------------------------------------------

Future<void> showImportSheet(
  BuildContext context,
  LayerManager lm, {
  VoidCallback? onLoaded,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: const Color(0xFF171E29),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (ctx) => _ImportSheet(lm: lm, host: context, onLoaded: onLoaded),
  );
}

class _ImportSheet extends StatelessWidget {
  const _ImportSheet({required this.lm, required this.host, this.onLoaded});
  final LayerManager lm;
  final BuildContext host;
  final VoidCallback? onLoaded;

  static const _types = <String, List<String>>{
    'dxf': ['dxf'],
    'raster': ['pdf', 'jpg', 'jpeg', 'png'],
    'mbtiles': ['mbtiles'],
    'vector': ['kml', 'geojson', 'json'],
  };

  Future<T> _busy<T>(BuildContext ctx, Future<T> Function() job) async {
    showDialog<void>(
      context: ctx,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: Center(child: CircularProgressIndicator()),
      ),
    );
    try {
      return await job();
    } finally {
      if (ctx.mounted) Navigator.of(ctx).pop();
    }
  }

  Future<({int zone, bool north})?> _askUtm(BuildContext ctx) {
    final zoneCtrl = TextEditingController(text: '45');
    var north = true;
    return showDialog<({int zone, bool north})>(
      context: ctx,
      builder: (dctx) => StatefulBuilder(
        builder: (dctx, setS) => AlertDialog(
          title: const Text('DXF Coordinate System'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Drawing looks like UTM (metres). Select the zone.',
                style: TextStyle(fontSize: 13),
              ),
              TextField(
                controller: zoneCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'UTM Zone (1-60)'),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  north ? 'Northern Hemisphere' : 'Southern Hemisphere',
                ),
                value: north,
                onChanged: (v) => setS(() => north = v),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dctx),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () {
                final z = int.tryParse(zoneCtrl.text.trim());
                if (z == null || z < 1 || z > 60) return;
                Navigator.pop(dctx, (zone: z, north: north));
              },
              child: const Text('OK'),
            ),
          ],
        ),
      ),
    );
  }

  Future<int?> _askPage(BuildContext ctx, int count) {
    final c = TextEditingController(text: '1');
    return showDialog<int>(
      context: ctx,
      builder: (dctx) => AlertDialog(
        title: Text('PDF Page (1-$count)'),
        content: TextField(
          controller: c,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'Page number'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              final p = int.tryParse(c.text.trim());
              if (p == null || p < 1 || p > count) return;
              Navigator.pop(dctx, p);
            },
            child: const Text('Load'),
          ),
        ],
      ),
    );
  }

  Future<void> _import(BuildContext ctx, String type) async {
    final messenger = ScaffoldMessenger.of(host);
    final exts = _types[type]!;
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: exts,
    );
    final path = res?.files.single.path;
    if (path == null || !ctx.mounted) return;
    final ext = path.split('.').last.toLowerCase();
    final name = path.split(RegExp(r'[\\/]')).last;
    if (!exts.contains(ext)) {
      messenger.showSnackBar(
        SnackBar(content: Text('Unsupported file type: .$ext')),
      );
      return;
    }

    MapLayer? layer;
    var georef = false;
    try {
      if (type == 'dxf') {
        final bytes = await File(path).readAsBytes();
        if (!ctx.mounted) return;
        if (bytes.length > 22 &&
            utf8.decode(bytes.sublist(0, 22), allowMalformed: true) ==
                'AutoCAD Binary DXF\r\n') {
          throw 'Binary DXF is not supported. Save as ASCII DXF.';
        }
        final dxf = await _busy(ctx, () async {
          final text = utf8.decode(bytes, allowMalformed: true);
          return compute(_parseDxfIsolate, text);
        });
        if (!ctx.mounted) return;
        LatLng Function(Offset) conv;
        final geographic =
            dxf.minX >= -180 &&
            dxf.maxX <= 180 &&
            dxf.minY >= -90 &&
            dxf.maxY <= 90;
        final utmLike =
            dxf.minX >= 100000 &&
            dxf.maxX <= 900000 &&
            dxf.minY >= 0 &&
            dxf.maxY <= 10000000;
        if (geographic) {
          conv = (o) => LatLng(o.dy, o.dx);
        } else if (utmLike) {
          final z = await _askUtm(ctx);
          if (z == null) return;
          conv = (o) => utmToLatLng(o.dx, o.dy, z.zone, z.north);
        } else {
          throw 'DXF uses local coordinates. Only UTM or Lat/Lon drawings are supported.';
        }
        final lines = <List<LatLng>>[];
        final pts = <LatLng>[];
        for (final l in dxf.lines) {
          if (l.length == 2 && l[0] == l[1]) {
            pts.add(conv(l[0]));
          } else {
            lines.add([for (final o in l) conv(o)]);
          }
        }
        layer = _vectorLayer(lm, name, lines, const [], pts);
      } else if (type == 'vector') {
        layer = await _busy(ctx, () async {
          final text = utf8.decode(
            await File(path).readAsBytes(),
            allowMalformed: true,
          );
          final g = ext == 'kml' ? _parseKml(text) : _parseGeoJson(text);
          return _vectorLayer(lm, name, g.lines, g.polys, g.pts);
        });
      } else if (type == 'mbtiles') {
        layer = await _busy(ctx, () async {
          final src = await MbtilesSource.open(path);
          final l = MapLayer(
            id: lm.nextId(),
            name: name,
            kind: LayerKind.tiles,
          );
          l.tiles = src;
          l.provider = MbtilesTileProvider(src);
          l.extent = src.bounds;
          return l;
        });
      } else {
        if (ext == 'pdf') {
          layer = await _loadPdf(ctx, path, name);
          if (layer == null) return;
        } else {
          layer = MapLayer(id: lm.nextId(), name: name, kind: LayerKind.image)
            ..image = ResizeImage.resizeIfNeeded(
              4096,
              null,
              FileImage(File(path)),
            );
        }
        georef = true;
      }
    } catch (e) {
      if (ctx.mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text('Import failed: ${_errText(e)}')),
        );
      }
      return;
    }
    if (!ctx.mounted) return;
    if (georef) {
      lm.beginGeoref(layer!);
      lm.layers.add(
