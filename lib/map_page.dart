import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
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
      lm.layers.add(layer);
      lm.changed();
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Tap Top-Left corner of the image on the map'),
        ),
      );
    } else {
      lm.add(layer!);
      messenger.showSnackBar(
        SnackBar(content: Text('Layer loaded: ${layer.name}')),
      );
    }
    Navigator.of(ctx).pop();
    onLoaded?.call();
  }

  Future<MapLayer?> _loadPdf(BuildContext ctx, String path, String name) async {
    final Uint8List pdfBytes = await File(path).readAsBytes();

    // Pass 1: fast low-DPI scan -> page count and size of every page (PDF points).
    const scanDpi = 18.0;
    final pageSizes = await _busy(ctx, () async {
      final list = <ui.Size>[];
      await for (final r in Printing.raster(pdfBytes, dpi: scanDpi)) {
        list.add(ui.Size(r.width * 72.0 / scanDpi, r.height * 72.0 / scanDpi));
      }
      return list;
    });
    if (pageSizes.isEmpty) throw 'Unable to read PDF.';
    if (!ctx.mounted) return null;

    var pageNo = 1;
    if (pageSizes.length > 1) {
      final p = await _askPage(ctx, pageSizes.length);
      if (p == null) return null;
      pageNo = p;
    }
    if (!ctx.mounted) return null;

    final size = pageSizes[pageNo - 1];
    final longSide = math.max(size.width, size.height);
    if (longSide <= 0) throw 'Unable to render PDF page.';
    final dpi = 72.0 * (4096 / longSide);

    // Pass 2: render the chosen page (long side = 4096 px) on a white background.
    final bytes = await _busy(ctx, () async {
      PdfRaster? raster;
      await for (final r in Printing.raster(
        pdfBytes,
        pages: [pageNo - 1],
        dpi: dpi,
      )) {
        raster = r;
        break;
      }
      if (raster == null) throw 'Unable to render PDF page.';
      final src = await raster.toImage();
      final w = src.width;
      final h = src.height;
      final rec = ui.PictureRecorder();
      final canvas = ui.Canvas(rec);
      canvas.drawRect(
        ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        ui.Paint()..color = const ui.Color(0xFFFFFFFF),
      );
      canvas.drawImage(src, ui.Offset.zero, ui.Paint());
      final flat = await rec.endRecording().toImage(w, h);
      src.dispose();
      final data = await flat.toByteData(format: ui.ImageByteFormat.png);
      flat.dispose();
      if (data == null) throw 'Unable to render PDF page.';
      return data.buffer.asUint8List();
    });
    return MapLayer(id: lm.nextId(), name: name, kind: LayerKind.image)
      ..image = MemoryImage(bytes);
  }

  Widget _option(
    BuildContext ctx,
    IconData icon,
    Color color,
    String title,
    String sub,
    String type,
  ) {
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: color.withOpacity(0.18),
        child: Icon(icon, color: color),
      ),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
      subtitle: Text(sub, style: const TextStyle(fontSize: 12)),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => _import(ctx, type),
    );
  }

  IconData _kindIcon(LayerKind k) => k == LayerKind.vector
      ? Icons.polyline
      : k == LayerKind.image
      ? Icons.image
      : Icons.grid_on;

  Future<void> _confirmClear(BuildContext ctx) async {
    final ok = await showDialog<bool>(
      context: ctx,
      builder: (d) => AlertDialog(
        title: const Text('Clear All Layers'),
        content: const Text('Remove all imported layers from the map?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(d, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (ok == true) lm.clearAll();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.88,
        ),
        child: AnimatedBuilder(
          animation: lm,
          builder: (ctx, _) => ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 12),
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 14, 16, 6),
                child: Text(
                  'Import Map / CAD',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
              ),
              _option(
                ctx,
                Icons.architecture,
                Colors.orangeAccent,
                'AutoCAD DXF',
                'Lines, polylines and points (.dxf)',
                'dxf',
              ),
              _option(
                ctx,
                Icons.picture_as_pdf,
                Colors.redAccent,
                'PDF / Image',
                'Georeference map sheet (.pdf, .jpg, .png)',
                'raster',
              ),
              _option(
                ctx,
                Icons.map,
                Colors.lightGreenAccent,
                'MBTiles',
                'Offline map tiles (.mbtiles)',
                'mbtiles',
              ),
              _option(
                ctx,
                Icons.timeline,
                Colors.cyanAccent,
                'KML / GeoJSON',
                'Boundaries and plots (.kml, .geojson, .json)',
                'vector',
              ),
              const Divider(height: 22),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Text(
                      'Layers (${lm.layers.length})',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const Spacer(),
                    if (lm.layers.isNotEmpty)
                      TextButton.icon(
                        onPressed: () => _confirmClear(ctx),
                        icon: const Icon(Icons.layers_clear, size: 18),
                        label: const Text('Clear All'),
                      ),
                  ],
                ),
              ),
              if (lm.layers.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                    'No layers loaded',
                    style: TextStyle(color: Colors.white54),
                  ),
                ),
              for (final l in List.of(lm.layers))
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Card(
                    color: const Color(0xFF1F2837),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(10, 6, 4, 2),
                      child: Column(
                        children: [
                          Row(
                            children: [
                              Icon(
                                _kindIcon(l.kind),
                                size: 20,
                                color: Colors.white70,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  l.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 13.5),
                                ),
                              ),
                              if (l.kind == LayerKind.image)
                                IconButton(
                                  tooltip: 'Georeference',
                                  visualDensity: VisualDensity.compact,
                                  icon: Icon(
                                    Icons.edit_location_alt,
                                    color: l.imageBounds == null
                                        ? Colors.orangeAccent
                                        : Colors.white70,
                                  ),
                                  onPressed: () {
                                    lm.beginGeoref(l);
                                    Navigator.pop(ctx);
                                    onLoaded?.call();
                                  },
                                ),
                              if (l.extent != null)
                                IconButton(
                                  tooltip: 'Zoom to layer',
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(Icons.zoom_in_map),
                                  onPressed: () {
                                    lm.requestFocus(l.extent!);
                                    Navigator.pop(ctx);
                                    onLoaded?.call();
                                  },
                                ),
                              IconButton(
                                tooltip: 'Remove layer',
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(
                                  Icons.delete_outline,
                                  color: Colors.redAccent,
                                ),
                                onPressed: () => lm.remove(l),
                              ),
                              Switch(
                                value: l.visible,
                                onChanged: (v) {
                                  l.visible = v;
                                  lm.changed();
                                },
                              ),
                            ],
                          ),
                          Row(
                            children: [
                              const Icon(
                                Icons.opacity,
                                size: 16,
                                color: Colors.white54,
                              ),
                              Expanded(
                                child: Slider(
                                  min: 0.1,
                                  max: 1.0,
                                  value: l.opacity,
                                  onChanged: (v) {
                                    l.opacity = v;
                                    lm.changed();
                                  },
                                ),
                              ),
                              SizedBox(
                                width: 42,
                                child: Text(
                                  '${(l.opacity * 100).round()}%',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                            ],
                          ),
                          if (l.kind == LayerKind.image &&
                              l.imageBounds == null)
                            const Padding(
                              padding: EdgeInsets.only(bottom: 6),
                              child: Text(
                                'Not georeferenced',
                                style: TextStyle(
                                  color: Colors.orangeAccent,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Map page
// ---------------------------------------------------------------------------

class MapPage extends StatefulWidget {
  final GnssFix fix;
  final bool projectLocked;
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
  final VoidCallback onOpenPointsTab;
  final void Function(String, double, double) onAddManualPoint;
  final void Function(int, double, double) onMovePoint;
  final void Function(int) onDeletePoint;
  final void Function(String) onSpeak;

  const MapPage({
    super.key,
    required this.fix,
    this.projectLocked = false,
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
  String? _measureMode;
  final List<LatLng> _measurePoints = [];
  late String _tool = widget.initialTool;
  int? _stake;
  int? _moving;

  // Georeferencing
  MapLayer? _grLayer;
  LatLng? _grTl;
  LatLng? _grBr;
  int _seenFocus = 0;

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
    widget.layers.addListener(_onLayers);
    _seenFocus = widget.layers.focusNonce;
  }

  @override
  void dispose() {
    widget.layers.removeListener(_onLayers);
    super.dispose();
  }

  void _onLayers() {
    if (!mounted) return;
    final lm = widget.layers;
    if (lm.pendingGeoref != null && !identical(lm.pendingGeoref, _grLayer)) {
      _grLayer = lm.pendingGeoref;
      _grTl = null;
      _grBr = null;
      _follow = false;
    } else if (lm.pendingGeoref == null) {
      _grLayer = null;
      _grTl = null;
      _grBr = null;
    }
    if (lm.focusNonce != _seenFocus) {
      _seenFocus = lm.focusNonce;
      final b = lm.focus;
      if (b != null && _ready) {
        _follow = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          try {
            _map.fitCamera(
              CameraFit.bounds(
                bounds: b,
                padding: const EdgeInsets.all(32),
                maxZoom: 24,
              ),
            );
          } catch (_) {}
        });
      }
    }
    setState(() {});
  }

  @override
  void didUpdateWidget(covariant MapPage old) {
    super.didUpdateWidget(old);
    if (old.toolNonce != widget.toolNonce) {
      _tool = widget.initialTool;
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

  void _onMapTap(LatLng p) {
    if (_measureMode != null) {
      setState(() => _measurePoints.add(p));
      return;
    }
    final lm = widget.layers;
    final gl = _grLayer;
    if (gl != null && lm.pendingGeoref != null) {
      if (widget.projectLocked) { _lockedAlert(); return; }
      if (_grTl == null) {
        setState(() => _grTl = p);
      } else if (_grBr == null) {
        final tl = _grTl!;
        if (p.latitude >= tl.latitude || p.longitude <= tl.longitude) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Bottom-Right must be south-east of Top-Left. Try again.',
              ),
            ),
          );
          return;
        }
        setState(() => _grBr = p);
        gl.imageBounds = LatLngBounds(tl, p);
        gl.extent = gl.imageBounds;
        lm.changed();
      }
      return;
    }
    final i = _moving;
    if (i == null) return;
    if (widget.projectLocked) {
      setState(() => _moving = null);
      _lockedAlert();
      return;
    }
    widget.onMovePoint(i, p.latitude, p.longitude);
    setState(() => _moving = null);
  }

  void _addManual(LatLng p) {
    if (widget.projectLocked) { _lockedAlert(); return; }
    final ctrl = TextEditingController(
      text: 'M${widget.savedPoints.length + 1}',
    );
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add Point'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(labelText: 'Point name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              final n = ctrl.text.trim();
              if (n.isEmpty) return;
              widget.onAddManualPoint(n, p.latitude, p.longitude);
              Navigator.pop(ctx);
            },
            child: const Text('Add'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDelete(int i) async {
    if (widget.projectLocked) { _lockedAlert(); return; }
    final name = widget.savedNames[i];
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Point'),
        content: Text('Delete point $name?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok == true) {
      _stake = null;
      widget.onDeletePoint(i);
    }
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
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            item(Icons.flag, 'Stakeout ${widget.savedNames[i]}', () {
              setState(() {
                _tool = 'stakeout';
                _stake = i;
              });
            }),
            if (!widget.projectLocked)
              item(
                Icons.open_with,
                'Move Point',
                () => setState(() => _moving = i),
              ),
            if (!widget.projectLocked)
              item(Icons.delete, 'Delete Point', () => _confirmDelete(i)),
          ],
        ),
      ),
    );
  }

  Marker _label(LatLng a, LatLng b) => Marker(
    point: LatLng(
      (a.latitude + b.latitude) / 2,
      (a.longitude + b.longitude) / 2,
    ),
    width: 90,
    height: 22,
    child: Container(
      alignment: Alignment.center,
      color: Colors.black87,
      child: Text(
        _feet(_meters(a, b)),
        style: const TextStyle(
          color: Colors.yellowAccent,
          fontSize: 12,
          fontWeight: FontWeight.bold,
        ),
      ),
    ),
  );

  Widget _button(
    IconData icon,
    VoidCallback onTap, {
    Color color = const Color(0xFF2196F3),
    String? tip,
  }) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: FloatingActionButton(
      heroTag: null,
      mini: true,
      tooltip: tip,
      backgroundColor: color,
      foregroundColor: Colors.white,
      onPressed: onTap,
      child: Icon(icon),
    ),
  );

  void _lockedAlert() {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Project locked by Project Manager. Geometry editing and deletion are restricted.'),
        duration: Duration(seconds: 4),
      ),
    );
  }

  double _measurementAreaSqm(List<LatLng> points) {
    if (points.length < 3) return 0;
    final u = points.map(_utm).toList();
    var sum = 0.0;
    for (var i = 0; i < u.length; i++) {
      final j = (i + 1) % u.length;
      sum += u[i][1] * u[j][0] - u[j][1] * u[i][0];
    }
    return sum.abs() / 2;
  }

  double _measurementDistance() {
    var total = 0.0;
    for (var i = 1; i < _measurePoints.length; i++) {
      total += _meters(_measurePoints[i - 1], _measurePoints[i]);
    }
    return total;
  }

  double _niceScaleDistance(double raw) {
    if (raw <= 0) return 1;
    final power = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
    final n = raw / power;
    return (n >= 5 ? 5 : n >= 2 ? 2 : 1) * power;
  }

  Widget _scaleBar() {
    final lat = _here?.latitude ?? _map.camera.center.latitude;
    final mpp = 156543.03392 * math.cos(lat * math.pi / 180) /
        math.pow(2, _map.camera.zoom);
    final distance = _niceScaleDistance(mpp * 100);
    final width = (distance / mpp).clamp(24.0, 116.0).toDouble();
    final feet = distance * 3.280839895;
    return IgnorePointer(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: Colors.black.withOpacity(0.88),
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: Colors.white, width: 1.2),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('${distance >= 1000 ? (distance / 1000).toStringAsFixed(2) + ' km' : distance.toStringAsFixed(distance < 10 ? 1 : 0) + ' m'}',
              style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
            Container(width: width, height: 5,
              decoration: BoxDecoration(border: const Border(
                left: BorderSide(color: Colors.white, width: 2),
                right: BorderSide(color: Colors.white, width: 2),
                bottom: BorderSide(color: Colors.white, width: 2),
              ), color: Colors.white24)),
            Text('${feet.toStringAsFixed(feet < 10 ? 1 : 0)} ft',
              style: const TextStyle(color: Colors.amberAccent, fontSize: 10, fontWeight: FontWeight.bold)),
          ],
        ),
      ),
    );
  }

  Widget _measureInfo() {
    final d = _measurementDistance();
    final area = _measurementAreaSqm(_measurePoints);
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(color: Colors.black.withOpacity(0.9),
        borderRadius: BorderRadius.circular(8), border: Border.all(color: Colors.amberAccent)),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('DISTANCE: ${d.toStringAsFixed(2)} m  |  ${(d * 3.280839895).toStringAsFixed(2)} ft',
          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12)),
        if (_measureMode == 'area')
          Text(_measurePoints.length < 3 ? 'AREA: Add at least 3 points' :
            'AREA: ${area.toStringAsFixed(2)} m²  |  ${(area * 10.7639104).toStringAsFixed(2)} ft²',
            style: const TextStyle(color: Colors.amberAccent, fontWeight: FontWeight.bold, fontSize: 12)),
        Row(mainAxisSize: MainAxisSize.min, children: [
          TextButton(onPressed: () => setState(() => _measurePoints.clear()),
            child: const Text('Clear', style: TextStyle(color: Colors.white))),
          if (_measureMode == 'area' && _measurePoints.length >= 3)
            TextButton(onPressed: () => setState(() => _measureMode = null),
              child: const Text('Finish Area', style: TextStyle(color: Colors.greenAccent))),
          TextButton(onPressed: () => setState(() { _measureMode = null; _measurePoints.clear(); }),
            child: const Text('Close', style: TextStyle(color: Colors.redAccent))),
        ]),
      ]),
    );
  }

  String _info() {
    final here = _here;
    if (_moving != null) return 'Tap new position on map';
    if (_tool == 'area') {
      final pts = widget.savedPoints;
      if (pts.length < 3) return 'Min. 3 points required for Area';
      final u = pts.map(_utm).toList();
      var sum = 0.0;
      for (var i = 0; i < u.length; i++) {
        final j = (i + 1) % u.length;
        sum +=
            (u[i][1] - u[0][1]) * (u[j][0] - u[0][0]) -
            (u[j][1] - u[0][1]) * (u[i][0] - u[0][0]);
      }
      return SurveyUnits.formatArea(sum.abs() / 2);
    }
    if (_tool == 'stakeout') {
      final t = _target;
      if (t == null) return 'Select a stakeout point';
      if (here == null) return 'Waiting for GPS position';
      final a = _utm(here), b = _utm(t);
      final name = widget.customStakeoutTarget != null
          ? widget.customStakeoutLabel ?? 'Target'
          : widget.savedNames[_stake!];
      return '$name: ${_feet(_meters(here, t))}\n'
          'North ${_feet(b[0] - a[0])} | East ${_feet(b[1] - a[1])}';
    }
    return '';
  }

  // ---- Layer rendering ----------------------------------------------------

  Widget _op(MapLayer l, String tag, Widget child) =>
      Opacity(key: ValueKey('$tag${l.id}'), opacity: l.opacity, child: child);

  List<Widget> _layerWidgets() {
    final vis = widget.layers.layers.where((l) => l.visible).toList();
    final out = <Widget>[];
    for (final l in vis.where((l) => l.kind == LayerKind.tiles)) {
      final src = l.tiles!;
      out.add(
        _op(
          l,
          't',
          TileLayer(
            urlTemplate: 'mbtiles://{z}/{x}/{y}',
            tileProvider: l.provider!,
            minNativeZoom: src.minZoom,
            maxNativeZoom: src.maxZoom,
            maxZoom: 25.5,
          ),
        ),
      );
    }
    for (final l in vis.where((l) => l.kind == LayerKind.image)) {
      final b = l.imageBounds;
      if (b == null || l.image == null) continue;
      out.add(
        OverlayImageLayer(
          key: ValueKey('i${l.id}'),
          overlayImages: [
            OverlayImage(
              bounds: b,
              opacity: l.opacity,
              imageProvider: l.image!,
            ),
          ],
        ),
      );
    }
    for (final l in vis.where((l) => l.kind == LayerKind.vector)) {
      if (l.polygons.isNotEmpty) {
        out.add(_op(l, 'pg', PolygonLayer(polygons: l.polygons)));
      }
      if (l.lines.isNotEmpty) {
        out.add(_op(l, 'pl', PolylineLayer(polylines: l.lines)));
      }
      if (l.dots.isNotEmpty) {
        out.add(_op(l, 'pt', CircleLayer(circles: l.dots)));
      }
    }
    return out;
  }

  Widget _georefPanel() {
    final l = _grLayer!;
    final step = _grTl == null
        ? 'Georeference: tap Top-Left corner on map'
        : _grBr == null
        ? 'Georeference: tap Bottom-Right corner on map'
        : 'Georeferenced. Adjust opacity, then tap Done.';
    return Positioned(
      left: 8,
      right: 70,
      bottom: 8,
      child: Material(
        color: Colors.black.withOpacity(0.88),
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                step,
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  color: Colors.amberAccent,
                ),
              ),
              Row(
                children: [
                  const Icon(Icons.opacity, size: 18),
                  Expanded(
                    child: Slider(
                      min: 0.1,
                      max: 1.0,
                      value: l.opacity,
                      onChanged: (v) {
                        l.opacity = v;
                        widget.layers.changed();
                      },
                    ),
                  ),
                  Text(
                    '${(l.opacity * 100).round()}%',
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () {
                      widget.layers.remove(l);
                    },
                    child: const Text('Cancel'),
                  ),
                  TextButton(
                    onPressed: () {
                      setState(() {
                        _grTl = null;
                        _grBr = null;
                      });
                      l.imageBounds = null;
                      widget.layers.changed();
                    },
                    child: const Text('Redo'),
                  ),
                  ElevatedButton(
                    onPressed: (_grBr == null || widget.projectLocked) ? null : widget.layers.endGeoref,
                    child: const Text('Done'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final here = _here;
    final pts = widget.savedPoints;
    final target = _tool == 'stakeout' ? _target : null;
    final utm = here == null ? null : _utm(here);
    final rubber = _tool == 'rubber' && here != null
        ? pts.skip(math.max(0, pts.length - 5)).toList()
        : <LatLng>[];
    final info = _info();
    final georef = _grLayer != null;

    return Column(
      children: [
        Expanded(
          child: Stack(
            children: [
              FlutterMap(
                mapController: _map,
                options: MapOptions(
                  initialCenter: here ?? const LatLng(25.99, 86.46),
                  initialZoom: 18,
                  maxZoom: 25.5,
                  onMapReady: () => _ready = true,
                  onTap: (_, p) => _onMapTap(p),
                  onLongPress: (_, p) {
                    if (!georef) _addManual(p);
                  },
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
                    maxZoom: 25.5,
                  ),
                  ..._layerWidgets(),
                  if (_tool == 'area' && pts.length >= 3)
                    PolygonLayer(
                      polygons: [
                        Polygon(
                          points: List.of(pts),
                          color: Colors.greenAccent.withOpacity(0.25),
                          borderColor: Colors.greenAccent,
                          borderStrokeWidth: 3,
                        ),
                      ],
                    ),
                  if (_measureMode == 'area' && _measurePoints.length >= 3)
                    PolygonLayer(polygons: [Polygon(
                      points: List.of(_measurePoints),
                      color: Colors.amberAccent.withOpacity(0.20),
                      borderColor: Colors.amberAccent,
                      borderStrokeWidth: 3,
                    )]),
                  if (_measurePoints.length > 1)
                    PolylineLayer(polylines: [Polyline(
                      points: List.of(_measurePoints),
                      color: Colors.yellowAccent,
                      strokeWidth: 4,
                    )]),
                  PolylineLayer(
                    polylines: [
                      if (widget.trackPoints.length > 1)
                        Polyline(
                          points: List.of(widget.trackPoints),
                          color: Colors.limeAccent,
                          strokeWidth: 3,
                        ),
                      for (final p in rubber)
                        Polyline(
                          points: [p, here!],
                          color: Colors.cyanAccent,
                          strokeWidth: 2,
                        ),
                      if (target != null && here != null)
                        Polyline(
                          points: [here, target],
                          color: Colors.orangeAccent,
                          strokeWidth: 3,
                        ),
                    ],
                  ),
                  MarkerLayer(
                    markers: [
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
                            child: Column(
                              children: [
                                const Icon(
                                  Icons.circle,
                                  color: Colors.redAccent,
                                  size: 14,
                                ),
                                Text(
                                  widget.savedNames[i],
                                  maxLines: 1,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: Colors.white,
                                    backgroundColor: Colors.black54,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      if (_grTl != null)
                        Marker(
                          point: _grTl!,
                          child: const Icon(
                            Icons.add_location_alt,
                            color: Colors.amberAccent,
                            size: 30,
                          ),
                        ),
                      if (_grBr != null)
                        Marker(
                          point: _grBr!,
                          child: const Icon(
                            Icons.add_location_alt,
                            color: Colors.amberAccent,
                            size: 30,
                          ),
                        ),
                      if (target != null)
                        Marker(
                          point: target,
                          child: const Icon(
                            Icons.gps_not_fixed,
                            color: Colors.orangeAccent,
                            size: 30,
                          ),
                        ),
                      for (var mi = 0; mi < _measurePoints.length; mi++)
                        Marker(point: _measurePoints[mi], width: 24, height: 24,
                          child: const Icon(Icons.location_on, color: Colors.yellowAccent, size: 22)),
                      if (here != null)
                        Marker(
                          point: here,
                          child: const Icon(
                            Icons.gps_fixed,
                            color: Colors.lightBlueAccent,
                            size: 28,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
              if (widget.projectLocked)
                Positioned(
                  top: 8, right: 8,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                    decoration: BoxDecoration(color: const Color(0xFFD50000),
                      border: Border.all(color: Colors.white, width: 2),
                      borderRadius: BorderRadius.circular(8),
                      boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 6)]),
                    child: const Text('🔒 LOCKED', style: TextStyle(color: Colors.white,
                      fontSize: 15, fontWeight: FontWeight.w900, letterSpacing: 1.1)),
                  ),
                ),
              if (_measureMode != null)
                Positioned(top: 56, left: 8, child: _measureInfo()),
              if (info.isNotEmpty && !georef && _measureMode == null)
                Positioned(
                  top: 54,
                  left: 8,
                  right: 8,
                  child: Container(
                    color: Colors.black87,
                    padding: const EdgeInsets.all(8),
                    child: Text(
                      info,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              if (georef) _georefPanel(),
              Positioned(
                left: 10,
                top: 10,
                child: Column(
                  children: [
                    Material(
                      color: Colors.black87,
                      shape: const CircleBorder(),
                      child: IconButton(
                        tooltip: 'Return to True North',
                        onPressed: () { if (_ready) _map.rotate(0); },
                        icon: Transform.rotate(
                          angle: -_map.camera.rotation * math.pi / 180,
                          child: const Icon(Icons.explore, color: Colors.cyanAccent, size: 27),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Positioned(
                left: 10,
                bottom: 10,
                child: Column(
                  children: [
                    _button(Icons.straighten, () => setState(() {
                      _measureMode = _measureMode == 'distance' ? null : 'distance';
                      _measurePoints.clear();
                    }), color: _measureMode == 'distance' ? Colors.orange : const Color(0xFF00695C),
                      tip: 'Measure Distance'),
                    _button(Icons.square_foot, () => setState(() {
                      _measureMode = _measureMode == 'area' ? null : 'area';
                      _measurePoints.clear();
                    }), color: _measureMode == 'area' ? Colors.orange : const Color(0xFF8E24AA),
                      tip: 'Measure Area'),
                  ],
                ),
              ),
              Positioned(
                bottom: 12,
                left: 0,
                right: 0,
                child: Center(child: _scaleBar()),
              ),
              Positioned(
                right: 76,
                bottom: 10,
                child: Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(color: Colors.black.withOpacity(0.92),
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(color: Colors.white, width: 1.5)),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    IconButton(
                      tooltip: 'Zoom In',
                      visualDensity: VisualDensity.compact,
                      onPressed: () { if (_ready) _map.move(_map.camera.center, (_map.camera.zoom + 1).clamp(1.0, 25.5).toDouble()); },
                      icon: const Icon(Icons.add, color: Colors.white, size: 25),
                    ),
                    IconButton(
                      tooltip: 'Zoom Out',
                      visualDensity: VisualDensity.compact,
                      onPressed: () { if (_ready) _map.move(_map.camera.center, (_map.camera.zoom - 1).clamp(1.0, 25.5).toDouble()); },
                      icon: const Icon(Icons.remove, color: Colors.white, size: 25),
                    ),
                    IconButton(
                      tooltip: 'Zoom to Fit / Center on Rover',
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        if (!_ready) return;
                        if (widget.savedPoints.length > 1) {
                          try { _map.fitCamera(CameraFit.bounds(
                            bounds: LatLngBounds.fromPoints(widget.savedPoints),
                            padding: const EdgeInsets.all(48), maxZoom: 22)); }
                          catch (_) { if (_here != null) _map.move(_here!, 18); }
                        } else if (_here != null) { _follow = true; _map.move(_here!, 18); }
                      },
                      icon: const Icon(Icons.fit_screen, color: Colors.amberAccent, size: 22),
                    ),
                  ]),
                ),
              ),
              Positioned(
                right: 10,
                bottom: 10,
                child: Column(
                  children: [
                    PopupMenuButton<String>(
                      icon: const CircleAvatar(child: Icon(Icons.tune)),
                      iconSize: 40,
                      tooltip: 'Survey Tools',
                      onSelected: (v) => setState(() => _tool = v),
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                          value: 'rubber',
                          child: Text('Live Lines'),
                        ),
                        PopupMenuItem(value: 'area', child: Text('Area')),
                        PopupMenuItem(
                          value: 'stakeout',
                          child: Text('Stakeout'),
                        ),
                        PopupMenuItem(value: 'none', child: Text('None')),
                      ],
                    ),
                    _button(
                      Icons.layers,
                      () {
                        if (widget.projectLocked) { _lockedAlert(); return; }
                        showImportSheet(context, widget.layers);
                      },
                      color: widget.projectLocked ? Colors.grey : Colors.deepPurple,
                      tip: 'Import Layer',
                    ),
                    _button(
                      Icons.list_alt,
                      widget.onOpenPointsTab,
                      color: Colors.pink,
                      tip: 'Points',
                    ),
                    _button(
                      Icons.add_location_alt,
                      widget.onRecordPoint,
                      color: Colors.red,
                      tip: 'Record Point',
                    ),
                    _button(
                      Icons.satellite_alt,
                      () => setState(() => _satellite = !_satellite),
                      tip: 'Satellite / Map',
                    ),
                    _button(Icons.my_location, () {
                      _follow = true;
                      if (here != null) _map.move(here, _map.camera.zoom);
                    }, tip: 'My Location'),
                  ],
                ),
              ),
            ],
          ),
        ),
        Container(
          width: double.infinity,
          color: const Color(0xFF151C28),
          padding: const EdgeInsets.all(6),
          child: Text(
            utm == null
                ? 'Waiting for GPS position...'
                : 'N: ${utm[0].toStringAsFixed(3)}  E: ${utm[1].toStringAsFixed(3)}  Elev: ${widget.fix.alt?.toStringAsFixed(2) ?? '-'} m',
            style: const TextStyle(
              color: Colors.lightGreenAccent,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
      ],
    );
  }
}
