import 'package:latlong2/latlong.dart' hide Path;
import 'dart:ui' as ui;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart' show Archive, ArchiveFile, ZipDecoder;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter_map/flutter_map.dart';
import 'package:printing/printing.dart' show Printing, PdfRaster;
import 'package:sqflite/sqflite.dart';
import 'package:xml/xml.dart';

import 'dxf.dart';
import 'nmea.dart';
import 'units.dart';
import 'utm.dart';

Future<VectorSegmentIndex> _mergeDxfSegmentIndexes(
  List<Float64List> vertexChunks,
) async {
  final transfer = await Isolate.run(() {
    var totalLength = 0;
    for (final chunk in vertexChunks) {
      totalLength += chunk.length;
    }
    final combined = Float64List(totalLength);
    var offset = 0;
    for (final chunk in vertexChunks) {
      combined.setRange(offset, offset + chunk.length, chunk);
      offset += chunk.length;
    }
    return VectorSegmentIndex.fromSegments(combined).toTransfer();
  });
  return VectorSegmentIndex.fromTransfer(transfer);
}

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
  bool isRecordedFeature = false;
  String remarks = '';

  // Vector
  List<Polyline> lines = const [];
  List<Polygon> polygons = const [];
  List<CircleMarker> dots = const [];
  List<MapTextLabel> textLabels = const [];

  // Image / PDF
  ImageProvider? image;
  LatLngBounds? imageBounds;
  LatLng? imageTopLeft;
  LatLng? imageBottomLeft;
  LatLng? imageBottomRight;
  double imageAspectRatio = 1.0;
  List<List<Offset>> imageSourceTraces = const [];
  bool showImageVectorTrace = false;

  // MBTiles
  MbtilesSource? tiles;
  TileProvider? provider;

  // Zoom-to extent
  LatLngBounds? extent;

  // Local-coordinate DXF preview and field georeferencing.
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

  List<Polyline>? _lineBoundsSource;
  int _lineCountForCache = -1;
  List<LatLngBounds?> _lineBoundsCache = const [];
  Float64List lineBboxes = Float64List(0); // [minLat, maxLat, minLon, maxLon]
  SpatialBoundsIndex? _lineIndex;
  List<Polyline>? _vectorLinesSource;
  List<Polygon>? _polygonBoundsSource;
  int _polygonCountForCache = -1;
  List<LatLngBounds?> _polygonBoundsCache = const [];
  Float64List polygonBboxes = Float64List(0); // [minLat, maxLat, minLon, maxLon]
  List<Polygon>? _vectorPolygonsSource;
  VectorSegmentIndex? _vectorSegmentIndex;
  List<Polygon>? _polygonIndexSource;
  int _polygonIndexCount = -1;
  SpatialBoundsIndex? _polygonIndex;
  SpatialBoundsIndex? _labelIndex;
  Float64List labelBboxes = Float64List(0); // [minLat, maxLat, minLon, maxLon]
  List<MapTextLabel>? _labelIndexSource;
  int _labelCountForCache = -1;
  List<List<Offset>>? _segmentDxfSource;
  bool? _segmentDxfGeoreferenced;
  int _segmentCountCache = 0;

  void indexVectorBounds() {
    final linesChanged = !identical(_lineBoundsSource, lines) ||
        _lineCountForCache != lines.length ||
        lineBboxes.length != lines.length * 4;
    final polygonsChanged = !identical(_polygonBoundsSource, polygons) ||
        _polygonCountForCache != polygons.length ||
        polygonBboxes.length != polygons.length * 4;
    final needSegmentIndex = _vectorSegmentIndex == null ||
        !identical(_vectorLinesSource, lines) ||
        !identical(_vectorPolygonsSource, polygons);

    if (linesChanged) {
      _lineBoundsSource = lines;
      _lineCountForCache = lines.length;
      final newLineBboxes = Float64List(lines.length * 4);
      final lineLonLatBounds =
          lines.length > 256 ? Float64List(lines.length * 4) : null;
      for (var index = 0; index < lines.length; index++) {
        final offset = index * 4;
        var south = double.infinity;
        var north = double.negativeInfinity;
        var west = double.infinity;
        var east = double.negativeInfinity;
        for (final pt in lines[index].points) {
          final lat = pt.latitude;
          final lon = pt.longitude;
          if (!lat.isFinite ||
              !lon.isFinite ||
              lat < -90 ||
              lat > 90 ||
              lon < -180 ||
              lon > 180) {
            continue;
          }
          if (lat < south) south = lat;
          if (lat > north) north = lat;
          if (lon < west) west = lon;
          if (lon > east) east = lon;
        }
        if (south.isFinite &&
            north.isFinite &&
            west.isFinite &&
            east.isFinite) {
          newLineBboxes[offset] = south;
          newLineBboxes[offset + 1] = north;
          newLineBboxes[offset + 2] = west;
          newLineBboxes[offset + 3] = east;
          if (lineLonLatBounds != null) {
            lineLonLatBounds[offset] = west;
            lineLonLatBounds[offset + 1] = south;
            lineLonLatBounds[offset + 2] = east;
            lineLonLatBounds[offset + 3] = north;
          }
        } else {
          newLineBboxes[offset] = double.nan;
          newLineBboxes[offset + 1] = double.nan;
          newLineBboxes[offset + 2] = double.nan;
          newLineBboxes[offset + 3] = double.nan;
          if (lineLonLatBounds != null) {
            lineLonLatBounds[offset] = double.nan;
            lineLonLatBounds[offset + 1] = double.nan;
            lineLonLatBounds[offset + 2] = double.nan;
            lineLonLatBounds[offset + 3] = double.nan;
          }
        }
      }
      _lineBoundsCache = const [];
      lineBboxes = newLineBboxes;
      _lineIndex = lineLonLatBounds != null
          ? SpatialBoundsIndex.fromBounds(lineLonLatBounds)
          : null;
    } else if (lines.length > 256 && _lineIndex == null) {
      final lineLonLatBounds = Float64List(lines.length * 4);
      for (var index = 0; index < lines.length; index++) {
        final offset = index * 4;
        lineLonLatBounds[offset] = lineBboxes[offset + 2];
        lineLonLatBounds[offset + 1] = lineBboxes[offset];
        lineLonLatBounds[offset + 2] = lineBboxes[offset + 3];
        lineLonLatBounds[offset + 3] = lineBboxes[offset + 1];
      }
      _lineIndex = SpatialBoundsIndex.fromBounds(lineLonLatBounds);
    }

    if (polygonsChanged) {
      _polygonBoundsSource = polygons;
      _polygonCountForCache = polygons.length;
      final newPolyBboxes = Float64List(polygons.length * 4);
      final needPolygonIndex = _polygonIndex == null ||
          !identical(_polygonIndexSource, polygons) ||
          _polygonIndexCount != polygons.length;
      final polygonBounds =
          needPolygonIndex ? Float64List(polygons.length * 4) : null;
      for (var index = 0; index < polygons.length; index++) {
        final polygon = polygons[index];
        final offset = index * 4;
        var south = double.infinity;
        var north = double.negativeInfinity;
        var west = double.infinity;
        var east = double.negativeInfinity;
        for (final pt in polygon.points) {
          final lat = pt.latitude;
          final lon = pt.longitude;
          if (!lat.isFinite ||
              !lon.isFinite ||
              lat < -90 ||
              lat > 90 ||
              lon < -180 ||
              lon > 180) {
            continue;
          }
          if (lat < south) south = lat;
          if (lat > north) north = lat;
          if (lon < west) west = lon;
          if (lon > east) east = lon;
        }
        for (final hole in polygon.holePointsList ?? const <List<LatLng>>[]) {
          for (final pt in hole) {
            final lat = pt.latitude;
            final lon = pt.longitude;
            if (!lat.isFinite ||
                !lon.isFinite ||
                lat < -90 ||
                lat > 90 ||
                lon < -180 ||
                lon > 180) {
              continue;
            }
            if (lat < south) south = lat;
            if (lat > north) north = lat;
            if (lon < west) west = lon;
            if (lon > east) east = lon;
          }
        }
        if (south.isFinite &&
            north.isFinite &&
            west.isFinite &&
            east.isFinite) {
          newPolyBboxes[offset] = south;
          newPolyBboxes[offset + 1] = north;
          newPolyBboxes[offset + 2] = west;
          newPolyBboxes[offset + 3] = east;
          if (polygonBounds != null) {
            polygonBounds[offset] = west;
            polygonBounds[offset + 1] = south;
            polygonBounds[offset + 2] = east;
            polygonBounds[offset + 3] = north;
          }
        } else {
          newPolyBboxes[offset] = double.nan;
          newPolyBboxes[offset + 1] = double.nan;
          newPolyBboxes[offset + 2] = double.nan;
          newPolyBboxes[offset + 3] = double.nan;
          if (polygonBounds != null) {
            polygonBounds[offset] = double.nan;
            polygonBounds[offset + 1] = double.nan;
            polygonBounds[offset + 2] = double.nan;
            polygonBounds[offset + 3] = double.nan;
          }
        }
      }
      _polygonBoundsCache = const [];
      polygonBboxes = newPolyBboxes;
      if (polygonBounds != null) {
        _polygonIndex = SpatialBoundsIndex.fromBounds(polygonBounds);
        _polygonIndexSource = polygons;
        _polygonIndexCount = polygons.length;
      }
    }

    if (needSegmentIndex) {
      _vectorLinesSource = lines;
      _vectorPolygonsSource = polygons;
      final paths = <List<LatLng>>[
        for (final line in lines) line.points,
        for (final polygon in polygons) _closedRing(polygon.points),
        for (final polygon in polygons)
          for (final hole in polygon.holePointsList ?? const <List<LatLng>>[])
            _closedRing(hole),
      ];
      _vectorSegmentIndex = VectorSegmentIndex.fromSegments(
        _flattenLatLngSegments(paths),
      );
    }

    if (!identical(_labelIndexSource, textLabels) ||
        _labelCountForCache != textLabels.length ||
        labelBboxes.length != textLabels.length * 4) {
      _labelIndexSource = textLabels;
      _labelCountForCache = textLabels.length;
      final newLabelBboxes = Float64List(textLabels.length * 4);
      final labelBoundsLonLat = Float64List(textLabels.length * 4);
      for (var index = 0; index < textLabels.length; index++) {
        final pt = textLabels[index].point;
        final offset = index * 4;
        if (pt.latitude.isFinite && pt.longitude.isFinite) {
          newLabelBboxes[offset] = pt.latitude;
          newLabelBboxes[offset + 1] = pt.latitude;
          newLabelBboxes[offset + 2] = pt.longitude;
          newLabelBboxes[offset + 3] = pt.longitude;
          labelBoundsLonLat[offset] = pt.longitude;
          labelBoundsLonLat[offset + 1] = pt.latitude;
          labelBoundsLonLat[offset + 2] = pt.longitude;
          labelBoundsLonLat[offset + 3] = pt.latitude;
        } else {
          newLabelBboxes[offset] = double.nan;
          newLabelBboxes[offset + 1] = double.nan;
          newLabelBboxes[offset + 2] = double.nan;
          newLabelBboxes[offset + 3] = double.nan;
          labelBoundsLonLat[offset] = double.nan;
          labelBoundsLonLat[offset + 1] = double.nan;
          labelBoundsLonLat[offset + 2] = double.nan;
          labelBoundsLonLat[offset + 3] = double.nan;
        }
      }
      labelBboxes = newLabelBboxes;
      _labelIndex = SpatialBoundsIndex.fromBounds(labelBoundsLonLat);
    }
  }

  void installPrebuiltIndexes({
    required VectorSegmentIndex segments,
    required SpatialBoundsIndex polygons,
    Float64List? prebuiltLineBboxes,
    SpatialBoundsIndex? prebuiltLineIndex,
    Float64List? prebuiltPolygonBboxes,
  }) {
    _vectorLinesSource = lines;
    _vectorPolygonsSource = this.polygons;
    _vectorSegmentIndex = segments;
    _polygonIndex = polygons;
    _polygonIndexSource = this.polygons;
    _polygonIndexCount = this.polygons.length;
    if (prebuiltLineBboxes != null &&
        prebuiltLineBboxes.length == lines.length * 4) {
      _lineBoundsSource = lines;
      _lineCountForCache = lines.length;
      lineBboxes = prebuiltLineBboxes;
      _lineBoundsCache = const [];
      _lineIndex = prebuiltLineIndex;
    } else {
      _lineBoundsSource = null;
      _lineCountForCache = -1;
      _lineBoundsCache = const [];
      lineBboxes = Float64List(0);
      _lineIndex = null;
    }
    if (prebuiltPolygonBboxes != null &&
        prebuiltPolygonBboxes.length == this.polygons.length * 4) {
      _polygonBoundsSource = this.polygons;
      _polygonCountForCache = this.polygons.length;
      polygonBboxes = prebuiltPolygonBboxes;
      _polygonBoundsCache = const [];
    } else {
      _polygonBoundsSource = null;
      _polygonCountForCache = -1;
      _polygonBoundsCache = const [];
      polygonBboxes = Float64List(0);
    }
    _labelIndexSource = null;
    _labelCountForCache = -1;
    _segmentDxfSource = dxfSourceLines;
    _segmentDxfGeoreferenced = dxfGeoreferenced;
    _segmentCountCache = segments.segmentCount +
        (isLocalDxf && !dxfGeoreferenced
            ? (dxfSegmentIndex?.segmentCount ?? 0)
            : 0);
  }

  SpatialBoundsIndex? get lineIndex {
    indexVectorBounds();
    return _lineIndex;
  }

  VectorSegmentIndex get vectorSegmentIndex {
    indexVectorBounds();
    return _vectorSegmentIndex ?? VectorSegmentIndex.fromSegments(Float64List(0));
  }

  SpatialBoundsIndex get polygonIndex {
    indexVectorBounds();
    return _polygonIndex ?? SpatialBoundsIndex.fromBounds(Float64List(0));
  }

  SpatialBoundsIndex get labelIndex {
    indexVectorBounds();
    return _labelIndex ?? SpatialBoundsIndex.fromBounds(Float64List(0));
  }

  List<LatLngBounds?> get lineBounds {
    indexVectorBounds();
    if (_lineBoundsCache.length != lines.length) {
      final cache = List<LatLngBounds?>.filled(lines.length, null);
      for (var i = 0; i < lines.length; i++) {
        final offset = i * 4;
        final s = lineBboxes[offset];
        if (s.isFinite) {
          cache[i] = LatLngBounds(
            LatLng(s, lineBboxes[offset + 2]),
            LatLng(lineBboxes[offset + 1], lineBboxes[offset + 3]),
          );
        }
      }
      _lineBoundsCache = cache;
    }
    return _lineBoundsCache;
  }

  List<LatLngBounds?> get polygonBounds {
    indexVectorBounds();
    if (_polygonBoundsCache.length != polygons.length) {
      final cache = List<LatLngBounds?>.filled(polygons.length, null);
      for (var i = 0; i < polygons.length; i++) {
        final offset = i * 4;
        final s = polygonBboxes[offset];
        if (s.isFinite) {
          cache[i] = LatLngBounds(
            LatLng(s, polygonBboxes[offset + 2]),
            LatLng(polygonBboxes[offset + 1], polygonBboxes[offset + 3]),
          );
        }
      }
      _polygonBoundsCache = cache;
    }
    return _polygonBoundsCache;
  }

  int get vectorSegmentCount {
    if (!identical(_vectorLinesSource, lines) ||
        !identical(_vectorPolygonsSource, polygons) ||
        !identical(_segmentDxfSource, dxfSourceLines) ||
        _segmentDxfGeoreferenced != dxfGeoreferenced) {
      _vectorLinesSource = lines;
      _vectorPolygonsSource = polygons;
      _segmentDxfSource = dxfSourceLines;
      _segmentDxfGeoreferenced = dxfGeoreferenced;
      _segmentCountCache = vectorSegmentIndex.segmentCount +
          (isLocalDxf && !dxfGeoreferenced
              ? (dxfSegmentIndex?.segmentCount ?? 0)
              : 0);
    }
    return _segmentCountCache;
  }

  List<Polyline> visibleLines(LatLngBounds? bounds) {
    if (bounds == null) return lines;
    indexVectorBounds();
    final vSouth = bounds.south;
    final vNorth = bounds.north;
    final vWest = bounds.west;
    final vEast = bounds.east;
    if (_lineIndex != null) {
      final ids = _lineIndex!.query(vWest, vSouth, vEast, vNorth);
      return [
        for (final index in ids)
          if (index >= 0 && index < lines.length) lines[index],
      ];
    }
    return [
      for (var index = 0; index < lines.length; index++)
        if (lineBboxes[index * 4].isFinite &&
            lineBboxes[index * 4 + 1] >= vSouth &&
            lineBboxes[index * 4] <= vNorth &&
            lineBboxes[index * 4 + 3] >= vWest &&
            lineBboxes[index * 4 + 2] <= vEast)
          lines[index],
    ];
  }

  List<Polygon> visiblePolygons(LatLngBounds? bounds) {
    if (bounds == null) return polygons;
    final visibleIds = polygonIndex.query(
      bounds.west,
      bounds.south,
      bounds.east,
      bounds.north,
    );
    return [
      for (final index in visibleIds)
        if (index >= 0 && index < polygons.length) polygons[index],
    ];
  }
}

Float64List _flattenLatLngSegments(Iterable<List<LatLng>> paths) {
  var segmentCount = 0;
  for (final path in paths) {
    for (var index = 1; index < path.length; index++) {
      final first = path[index - 1];
      final second = path[index];
      if (first.latitude.isFinite &&
          first.longitude.isFinite &&
          second.latitude.isFinite &&
          second.longitude.isFinite) {
        segmentCount++;
      }
    }
  }
  final coordinates = Float64List(segmentCount * 4);
  var offset = 0;
  for (final path in paths) {
    for (var index = 1; index < path.length; index++) {
      final first = path[index - 1];
      final second = path[index];
      if (!first.latitude.isFinite ||
          !first.longitude.isFinite ||
          !second.latitude.isFinite ||
          !second.longitude.isFinite) {
        continue;
      }
      coordinates[offset++] = first.longitude;
      coordinates[offset++] = first.latitude;
      coordinates[offset++] = second.longitude;
      coordinates[offset++] = second.latitude;
    }
  }
  return coordinates;
}

List<LatLng> _closedRing(List<LatLng> ring) =>
    ring.length > 2 && ring.first != ring.last ? [...ring, ring.first] : ring;

LatLngBounds? _boundsForLatLngs(Iterable<LatLng> points) {
  var south = double.infinity;
  var north = double.negativeInfinity;
  var west = double.infinity;
  var east = double.negativeInfinity;
  for (final point in points) {
    final lat = point.latitude;
    final lon = point.longitude;
    if (!lat.isFinite ||
        !lon.isFinite ||
        lat < -90 ||
        lat > 90 ||
        lon < -180 ||
        lon > 180) {
      continue;
    }
    south = math.min(south, lat);
    north = math.max(north, lat);
    west = math.min(west, lon);
    east = math.max(east, lon);
  }
  if (!south.isFinite || !north.isFinite || !west.isFinite || !east.isFinite) {
    return null;
  }
  return LatLngBounds(LatLng(south, west), LatLng(north, east));
}

double? _finiteMean(Iterable<double> values) {
  var total = 0.0;
  var count = 0;
  for (final value in values) {
    if (!value.isFinite) return null;
    total += value;
    if (!total.isFinite) return null;
    count++;
  }
  if (count == 0) return null;
  final mean = total / count;
  return mean.isFinite ? mean : null;
}

LatLngBounds? _bufferBounds(LatLngBounds? bounds, double fraction) {
  if (bounds == null ||
      !bounds.north.isFinite ||
      !bounds.south.isFinite ||
      !bounds.east.isFinite ||
      !bounds.west.isFinite) {
    return null;
  }
  final latPadding =
      math.max(0.0, bounds.north - bounds.south).toDouble() * fraction;
  final lonPadding =
      math.max(0.0, bounds.east - bounds.west).toDouble() * fraction;
  return LatLngBounds(
    LatLng(
      (bounds.south - latPadding).clamp(-90.0, 90.0).toDouble(),
      (bounds.west - lonPadding).clamp(-180.0, 180.0).toDouble(),
    ),
    LatLng(
      (bounds.north + latPadding).clamp(-90.0, 90.0).toDouble(),
      (bounds.east + lonPadding).clamp(-180.0, 180.0).toDouble(),
    ),
  );
}

bool _boundsOverlap(LatLngBounds a, LatLngBounds b) =>
    a.south <= b.north &&
    a.north >= b.south &&
    a.west <= b.east &&
    a.east >= b.west;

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

class LayerManager extends ChangeNotifier {
  final List<MapLayer> layers = [];
  MapLayer? pendingGeoref;
  LatLngBounds? focus;
  int focusNonce = 0;
  int baseMapMode = 3;
  bool showTracks = true;
  bool showPhotos = true;
  Color trackColor = Colors.greenAccent;
  int _seq = 0;

  int nextId() => ++_seq;

  int get activeVectorLayerCount => layers
      .where((layer) => layer.visible && layer.kind == LayerKind.vector)
      .length;

  int get activeVectorSegmentCount => layers
      .where((layer) => layer.visible && layer.kind == LayerKind.vector)
      .fold<int>(0, (total, layer) => total + layer.vectorSegmentCount);

  bool get vectorViewportCullingActive => true;

  bool get lowPowerVectorThrottleActive => activeVectorSegmentCount >= 50000;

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
  VectorSegmentIndex? segmentIndex;
  SpatialBoundsIndex? polygonIndex;
  Float64List? lineBboxes;
  SpatialBoundsIndex? lineIndex;
  Float64List? polygonBboxes;
}

Offset _rawCoord(dynamic c) {
  if (c is! List || c.length < 2 || c[0] is! num || c[1] is! num) {
    throw const FormatException('Invalid coordinate pair.');
  }
  final x = (c[0] as num).toDouble();
  final y = (c[1] as num).toDouble();
  if (!x.isFinite || !y.isFinite) {
    throw const FormatException('Coordinates must be finite numbers.');
  }
  return Offset(x, y);
}

class _RawGeo {
  final List<List<Offset>> lines = [];
  final List<List<List<Offset>>> polys = [];
  final List<Offset> pts = [];
}

void _geoJsonRaw(dynamic g, _RawGeo out) {
  if (g is! Map) return;
  final c = g['coordinates'];
  switch (g['type']) {
    case 'Point':
      out.pts.add(_rawCoord(c));
      break;
    case 'MultiPoint':
      if (c is! List) return;
      for (final p in c) {
        out.pts.add(_rawCoord(p));
      }
      break;
    case 'LineString':
      if (c is! List) return;
      final line = [for (final p in c) _rawCoord(p)];
      if (line.length > 1) out.lines.add(line);
      break;
    case 'MultiLineString':
      if (c is! List) return;
      for (final l in c) {
        if (l is! List) continue;
        final line = [for (final p in l) _rawCoord(p)];
        if (line.length > 1) out.lines.add(line);
      }
      break;
    case 'Polygon':
      if (c is! List || c.isEmpty) return;
      final rings = <List<Offset>>[
        for (final r in c)
          if (r is List && r.isNotEmpty) [for (final p in r) _rawCoord(p)],
      ];
      if (rings.isNotEmpty && rings.first.length > 2) {
        out.polys.add(rings);
      }
      break;
    case 'MultiPolygon':
      if (c is! List) return;
      for (final poly in c) {
        if (poly is! List || poly.isEmpty) continue;
        final rings = <List<Offset>>[
          for (final r in poly)
            if (r is List && r.isNotEmpty) [for (final p in r) _rawCoord(p)],
        ];
        if (rings.isNotEmpty && rings.first.length > 2) {
          out.polys.add(rings);
        }
      }
      break;
    case 'GeometryCollection':
      for (final x in (g['geometries'] as List? ?? const [])) {
        _geoJsonRaw(x, out);
      }
      break;
    case 'Feature':
      _geoJsonRaw(g['geometry'], out);
      break;
    case 'FeatureCollection':
      for (final f in (g['features'] as List? ?? const [])) {
        _geoJsonRaw(f, out);
      }
      break;
  }
}

_RawGeo _parseGeoJsonRaw(String text) {
  final out = _RawGeo();
  _geoJsonRaw(jsonDecode(text), out);
  return out;
}

_RawGeo _parseKmlRaw(String text) {
  final out = _RawGeo();
  final doc = XmlDocument.parse(text);
  for (final c in doc.findAllElements('coordinates')) {
    final pts = <Offset>[];
    for (final tok in c.innerText.trim().split(RegExp(r'\s+'))) {
      if (tok.isEmpty) continue;
      final p = tok.split(',');
      if (p.length < 2) continue;
      final x = double.tryParse(p[0]);
      final y = double.tryParse(p[1]);
      if (x == null || y == null || !x.isFinite || !y.isFinite) {
        throw const FormatException('Invalid coordinate in KML.');
      }
      pts.add(Offset(x, y));
    }
    if (pts.isEmpty) continue;
    final parent = c.parentElement?.name.local;
    if (parent == 'Point') {
      out.pts.add(pts.first);
    } else if (parent == 'LineString') {
      if (pts.length > 1) out.lines.add(pts);
    } else if (parent == 'LinearRing') {
      final role = c.parentElement?.parentElement?.name.local;
      if (role == 'innerBoundaryIs' && out.polys.isNotEmpty) {
        if (pts.length > 2) out.polys.last.add(pts);
      } else if (role == 'outerBoundaryIs' || role == 'innerBoundaryIs') {
        if (pts.length > 2) out.polys.add([pts]);
      } else if (pts.length > 1) {
        out.lines.add(pts);
      }
    }
  }
  return out;
}

String _extractKmlFromKmz(Uint8List bytes) {
  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(bytes);
  } catch (e) {
    throw FormatException('Invalid or corrupted KMZ archive: $e');
  }
  ArchiveFile? docKml;
  ArchiveFile? largestKml;
  for (final file in archive) {
    if (!file.isFile) continue;
    final normalized = file.name.replaceAll('\\', '/').toLowerCase();
    if (normalized.startsWith('__macosx/') || !normalized.endsWith('.kml')) {
      continue;
    }
    if ((normalized == 'doc.kml' || normalized.endsWith('/doc.kml')) &&
        file.size > 0) {
      docKml = file;
      break;
    }
    if (largestKml == null || file.size > largestKml.size) {
      largestKml = file;
    }
  }
  final chosen = docKml ?? largestKml;
  if (chosen == null) {
    throw const FormatException('No .kml file found inside KMZ archive.');
  }
  final dynamic rawContent = chosen.content;
  final List<int> kmlBytes;
  if (rawContent is Uint8List) {
    kmlBytes = rawContent;
  } else if (rawContent is List<int>) {
    kmlBytes = rawContent;
  } else {
    throw const FormatException('Could not read inner KML file from KMZ.');
  }
  if (kmlBytes.isEmpty) {
    throw const FormatException('Inner KML file inside KMZ is empty.');
  }
  return utf8.decode(kmlBytes, allowMalformed: true);
}

Map<String, Object?> _parseVectorFileIsolate(Map<String, Object?> input) {
  final extension = input['extension']! as String;
  final bytes = input['bytes']! as Uint8List;
  final text = extension == 'kmz'
      ? _extractKmlFromKmz(bytes)
      : utf8.decode(bytes, allowMalformed: true);
  final raw = (extension == 'kml' || extension == 'kmz')
      ? _parseKmlRaw(text)
      : _parseGeoJsonRaw(text);

  var minX = double.infinity;
  var maxX = double.negativeInfinity;
  var minY = double.infinity;
  var maxY = double.negativeInfinity;
  var hasAny = false;
  void visit(Offset p) {
    hasAny = true;
    minX = math.min(minX, p.dx);
    maxX = math.max(maxX, p.dx);
    minY = math.min(minY, p.dy);
    maxY = math.max(maxY, p.dy);
  }

  for (final line in raw.lines) {
    for (final p in line) {
      visit(p);
    }
  }
  for (final poly in raw.polys) {
    for (final ring in poly) {
      for (final p in ring) {
        visit(p);
      }
    }
  }
  for (final p in raw.pts) {
    visit(p);
  }
  if (!hasAny) {
    throw const FormatException('No drawable geometry found in file.');
  }

  final utmLike = minX >= 100000 &&
      maxX <= 900000 &&
      minY >= 0 &&
      maxY <= 10000000;
  final geographicRange =
      minX >= -180 && maxX <= 180 && minY >= -90 && maxY <= 90;

  List<List<List<double>>> serializeRawLines(List<List<Offset>> lines) => [
        for (final line in lines)
          [
            for (final p in line) [p.dx, p.dy],
          ],
      ];

  LatLng? tryConvert(Offset p) {
    final ll = utmLike ? utmToLatLng(p.dx, p.dy, 45, true) : LatLng(p.dy, p.dx);
    if (!ll.latitude.isFinite ||
        !ll.longitude.isFinite ||
        ll.latitude.abs() > 90 ||
        ll.longitude.abs() > 180) {
      return null;
    }
    return ll;
  }

  var isLocal = !utmLike && !geographicRange;
  final geo = _Geo();
  if (!isLocal) {
    outer:
    {
      for (final line in raw.lines) {
        final outLine = <LatLng>[];
        for (final p in line) {
          final ll = tryConvert(p);
          if (ll == null) {
            isLocal = true;
            break outer;
          }
          outLine.add(ll);
        }
        if (outLine.length > 1) geo.lines.add(outLine);
      }
      for (final poly in raw.polys) {
        final outPoly = <List<LatLng>>[];
        for (final ring in poly) {
          final outRing = <LatLng>[];
          for (final p in ring) {
            final ll = tryConvert(p);
            if (ll == null) {
              isLocal = true;
              break outer;
            }
            outRing.add(ll);
          }
          if (outRing.isNotEmpty) outPoly.add(outRing);
        }
        if (outPoly.isNotEmpty && outPoly.first.length > 2) {
          geo.polys.add(outPoly);
        }
      }
      for (final p in raw.pts) {
        final ll = tryConvert(p);
        if (ll == null) {
          isLocal = true;
          break outer;
        }
        geo.pts.add(ll);
      }
    }
  }

  if (isLocal) {
    return {
      'isLocal': true,
      'isUtm': false,
      'rawLines': serializeRawLines(raw.lines),
      'rawPolygons': [
        for (final poly in raw.polys) serializeRawLines(poly),
      ],
      'rawPoints': [
        for (final p in raw.pts) [p.dx, p.dy],
      ],
    };
  }

  final vectorPaths = <List<LatLng>>[
    ...geo.lines,
    for (final polygon in geo.polys)
      for (final ring in polygon) _closedRing(ring),
  ];
  final vectorIndex = VectorSegmentIndex.fromSegments(
    _flattenLatLngSegments(vectorPaths),
  );
  final lineBboxes = Float64List(geo.lines.length * 4);
  final lineLonLatBounds =
      geo.lines.length > 256 ? Float64List(geo.lines.length * 4) : null;
  for (var lineIdx = 0; lineIdx < geo.lines.length; lineIdx++) {
    final line = geo.lines[lineIdx];
    final offset = lineIdx * 4;
    var west = double.infinity;
    var east = double.negativeInfinity;
    var south = double.infinity;
    var north = double.negativeInfinity;
    for (final point in line) {
      final lat = point.latitude;
      final lon = point.longitude;
      if (!lat.isFinite || !lon.isFinite) continue;
      if (lon < west) west = lon;
      if (lon > east) east = lon;
      if (lat < south) south = lat;
      if (lat > north) north = lat;
    }
    if (west.isFinite && east.isFinite && south.isFinite && north.isFinite) {
      lineBboxes[offset] = south;
      lineBboxes[offset + 1] = north;
      lineBboxes[offset + 2] = west;
      lineBboxes[offset + 3] = east;
      if (lineLonLatBounds != null) {
        lineLonLatBounds[offset] = west;
        lineLonLatBounds[offset + 1] = south;
        lineLonLatBounds[offset + 2] = east;
        lineLonLatBounds[offset + 3] = north;
      }
    } else {
      lineBboxes[offset] = double.nan;
      lineBboxes[offset + 1] = double.nan;
      lineBboxes[offset + 2] = double.nan;
      lineBboxes[offset + 3] = double.nan;
      if (lineLonLatBounds != null) {
        lineLonLatBounds[offset] = double.nan;
        lineLonLatBounds[offset + 1] = double.nan;
        lineLonLatBounds[offset + 2] = double.nan;
        lineLonLatBounds[offset + 3] = double.nan;
      }
    }
  }

  final polygonBboxes = Float64List(geo.polys.length * 4);
  final polygonBounds = Float64List(geo.polys.length * 4);
  for (var polygonIndex = 0;
      polygonIndex < geo.polys.length;
      polygonIndex++) {
    final polygon = geo.polys[polygonIndex];
    final offset = polygonIndex * 4;
    var west = double.infinity;
    var east = double.negativeInfinity;
    var south = double.infinity;
    var north = double.negativeInfinity;
    for (final ring in polygon) {
      for (final point in ring) {
        final lat = point.latitude;
        final lon = point.longitude;
        if (!lat.isFinite || !lon.isFinite) continue;
        if (lon < west) west = lon;
        if (lon > east) east = lon;
        if (lat < south) south = lat;
        if (lat > north) north = lat;
      }
    }
    if (west.isFinite && east.isFinite && south.isFinite && north.isFinite) {
      polygonBboxes[offset] = south;
      polygonBboxes[offset + 1] = north;
      polygonBboxes[offset + 2] = west;
      polygonBboxes[offset + 3] = east;
      polygonBounds[offset] = west;
      polygonBounds[offset + 1] = south;
      polygonBounds[offset + 2] = east;
      polygonBounds[offset + 3] = north;
    } else {
      polygonBboxes[offset] = double.nan;
      polygonBboxes[offset + 1] = double.nan;
      polygonBboxes[offset + 2] = double.nan;
      polygonBboxes[offset + 3] = double.nan;
      polygonBounds[offset] = double.nan;
      polygonBounds[offset + 1] = double.nan;
      polygonBounds[offset + 2] = double.nan;
      polygonBounds[offset + 3] = double.nan;
    }
  }

  List<List<List<double>>> serializeLines(List<List<LatLng>> lines) => [
        for (final line in lines)
          [
            for (final point in line) [point.latitude, point.longitude],
          ],
      ];

  return {
    'isLocal': false,
    'isUtm': utmLike,
    'lines': serializeLines(geo.lines),
    'polygons': [
      for (final polygon in geo.polys) serializeLines(polygon),
    ],
    'points': [
      for (final point in geo.pts) [point.latitude, point.longitude],
    ],
    'segmentIndex': vectorIndex.toTransfer(),
    'lineBboxes': lineBboxes,
    'lineIndex': lineLonLatBounds != null
        ? SpatialBoundsIndex.fromBounds(lineLonLatBounds).toTransfer()
        : null,
    'polygonBboxes': polygonBboxes,
    'polygonIndex': SpatialBoundsIndex.fromBounds(
      polygonBounds,
    ).toTransfer(),
  };
}

_Geo _decodeGeoTransfer(Map<String, Object?> data) {
  List<List<LatLng>> decodeLines(List<dynamic> rawLines) => [
        for (final rawLine in rawLines)
          [
            for (final rawPoint in rawLine as List)
              LatLng(
                (rawPoint as List)[0] as double,
                (rawPoint as List)[1] as double,
              ),
          ],
      ];

  final lineIndexTransfer = data['lineIndex'] as Map<String, Object?>?;
  final geo = _Geo()
    ..lines.addAll(decodeLines(data['lines']! as List))
    ..polys.addAll([
      for (final rawPolygon in data['polygons']! as List)
        decodeLines(rawPolygon as List),
    ])
    ..pts.addAll([
      for (final rawPoint in data['points']! as List)
        LatLng(
          (rawPoint as List)[0] as double,
          (rawPoint as List)[1] as double,
        ),
    ]);
  geo
    ..segmentIndex = VectorSegmentIndex.fromTransfer(
      data['segmentIndex']! as Map<String, Object?>,
    )
    ..lineBboxes = data['lineBboxes'] as Float64List?
    ..lineIndex = lineIndexTransfer == null
        ? null
        : SpatialBoundsIndex.fromTransfer(lineIndexTransfer)
    ..polygonBboxes = data['polygonBboxes'] as Float64List?
    ..polygonIndex = SpatialBoundsIndex.fromTransfer(
      data['polygonIndex']! as Map<String, Object?>,
    );
  return geo;
}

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
  List<LatLng> pts, {
  VectorSegmentIndex? indexedSegments,
  SpatialBoundsIndex? indexedPolygons,
  Float64List? prebuiltLineBboxes,
  SpatialBoundsIndex? prebuiltLineIndex,
  Float64List? prebuiltPolygonBboxes,
  LatLngBounds? extentOverride,
}) {
  var hasCoordinates = false;
  Iterable<LatLng> allPoints() sync* {
    for (final line in lines) {
      for (final point in line) {
        hasCoordinates = true;
        yield point;
      }
    }
    for (final polygon in polys) {
      for (final ring in polygon) {
        for (final point in ring) {
          hasCoordinates = true;
          yield point;
        }
      }
    }
    for (final point in pts) {
      hasCoordinates = true;
      yield point;
    }
  }
  for (final point in allPoints()) {
    if (!point.latitude.isFinite ||
        !point.longitude.isFinite ||
        point.latitude.abs() > 90 ||
        point.longitude.abs() > 180) {
      throw 'Vector file contains invalid coordinates.';
    }
  }
  if (!hasCoordinates && extentOverride == null) {
    throw 'No drawable geometry found in file.';
  }
  final extent = extentOverride ?? _boundsForLatLngs(allPoints());
  if (extent == null) throw 'Vector file has no valid coordinates.';
  final color = _palette[lm.layers.length % _palette.length];
  final layer = MapLayer(id: lm.nextId(), name: name, kind: LayerKind.vector);
  layer.lines = [
    for (final l in lines)
      if (l.length > 1) Polyline(points: l, strokeWidth: 1.2, color: color),
  ];
  layer.polygons = [
    for (final p in polys)
      if (p.isNotEmpty && p.first.length > 2)
        Polygon(
          points: p.first,
          holePointsList: p.length > 1 ? p.sublist(1) : null,
          color: color.withOpacity(0.18),
          borderColor: color,
          borderStrokeWidth: 1.2,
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
  layer.extent = extent;
  if (indexedSegments != null && indexedPolygons != null) {
    layer.installPrebuiltIndexes(
      segments: indexedSegments,
      polygons: indexedPolygons,
      prebuiltLineBboxes: prebuiltLineBboxes,
      prebuiltLineIndex: prebuiltLineIndex,
      prebuiltPolygonBboxes: prebuiltPolygonBboxes,
    );
  } else {
    layer.indexVectorBounds();
  }
  return layer;
}

String _errText(Object e) {
  if (e is String) return e;
  if (e is FormatException) return e.message;
  final s = e.toString();
  return s.startsWith('Exception: ') ? s.substring(11) : s;
}

Offset _latLngToLocalMeters(LatLng point, LatLng origin) {
  const earthRadius = 6371000.0;
  final latitudeRadians = origin.latitude * math.pi / 180.0;
  return Offset(
    earthRadius *
        math.cos(latitudeRadians) *
        (point.longitude - origin.longitude) *
        math.pi /
        180.0,
    earthRadius * (point.latitude - origin.latitude) * math.pi / 180.0,
  );
}

LatLng _localMetersToLatLng(Offset point, LatLng origin) {
  const earthRadius = 6371000.0;
  final latitudeRadians = origin.latitude * math.pi / 180.0;
  final longitudeScale = earthRadius * math.cos(latitudeRadians);
  if (longitudeScale.abs() < 1) {
    throw StateError('Cannot georeference a DXF near the poles.');
  }
  return LatLng(
    origin.latitude + point.dy / earthRadius * 180.0 / math.pi,
    origin.longitude + point.dx / longitudeScale * 180.0 / math.pi,
  );
}

class _ImportStepFailure implements Exception {}

// ---------------------------------------------------------------------------
// Import sheet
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
    backgroundColor: const Color(0xFF171E29),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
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
  static const _maxImageDimension = 1000;
  static const _maxPdfImageDimension = 4096;
  static const _pdfPageScanDpi = 12.0;
  static const _pdfRenderFallbackDimensions = [4096, 3000, 2048];
  static const Color _pdfInkColor = Color(0xFFFFFF00);

  static const _types = <String, List<String>>{
    'raster': ['pdf', 'jpg', 'jpeg', 'png'],
    'dxf': ['dxf'],
    'dwg': ['dwg'],
    'kml': ['kml', 'kmz'],
    'geojson': ['geojson', 'json'],
    'mbtiles': ['mbtiles'],
  };

  Future<T> _busy<T>(
    BuildContext ctx,
    Future<T> Function() job, {
    ValueListenable<String>? progress,
  }) async {
    showDialog<void>(
      context: ctx,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: Center(
          child: progress == null
              ? const CircularProgressIndicator()
              : ValueListenableBuilder<String>(
                  valueListenable: progress,
                  builder: (context, status, _) => Container(
                    width: 280,
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surface,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const LinearProgressIndicator(),
                        const SizedBox(height: 10),
                        Text(status, style: const TextStyle(fontSize: 12)),
                      ],
                    ),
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

  Future<T> _guardStep<T>(
    BuildContext ctx,
    ScaffoldMessengerState messenger,
    String step,
    Future<T> Function() action,
  ) async {
    try {
      return await action();
    } catch (error, stackTrace) {
      debugPrint('Map import [$step] failed: $error\n$stackTrace');
      if (ctx.mounted) {
        messenger.showSnackBar(
          SnackBar(
            content: Text('$step failed: ${_errText(error)}'),
            duration: const Duration(seconds: 6),
          ),
        );
      }
      throw _ImportStepFailure();
    }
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

  Future<MapLayer?> _loadPdf(
    BuildContext ctx,
    String path,
    String name,
    ScaffoldMessengerState messenger,
  ) async {
    final file = File(path);
    final length = await _guardStep(
      ctx,
      messenger,
      'PDF file access',
      file.length,
    );
    if (length == 0) throw 'PDF file is empty.';
    if (length > _maxPdfBytes) {
      throw 'PDF is larger than 100 MB. Choose a smaller file.';
    }
    final bytes = await _guardStep(
      ctx,
      messenger,
      'PDF file read',
      file.readAsBytes,
    );
    if (!ctx.mounted) return null;
    final pageSizes = await _guardStep<List<({int width, int height})>>(
      ctx,
      messenger,
      'PDF page scan',
      () => _busy<List<({int width, int height})>>(
        ctx,
        () async {
          final sizes = <({int width, int height})>[];
          await for (final raster in Printing.raster(
            bytes,
            dpi: _pdfPageScanDpi,
          )) {
            sizes.add((width: raster.width, height: raster.height));
          }
          return sizes;
        },
      ),
    );
    if (!ctx.mounted) return null;
    final pageCount = pageSizes.length;
    if (pageCount == 0) throw 'PDF has no pages.';
    var page = 1;
    if (pageCount > 1) {
      final picked = await _askPage(ctx, pageCount);
      if (picked == null || !ctx.mounted) return null;
      page = picked;
    }
    final pageSize = pageSizes[page - 1];
    final scanMaxDimension = math.max(pageSize.width, pageSize.height);
    final targetDpi = (_pdfPageScanDpi *
            _maxPdfImageDimension / math.max(1, scanMaxDimension))
        .toDouble();
    final png = await _guardStep(
      ctx,
      messenger,
      'PDF page render',
      () => _busy<Uint8List>(
        ctx,
        () => _renderPdfPageWithFallback(bytes, page - 1, targetDpi),
      ),
    );
    if (!ctx.mounted) return null;
    final processedPdf = await _guardStep(
      ctx,
      messenger,
      'PDF transparency and neon processing',
      () => _makePdfInkTransparent(png),
    );
    final provider = ResizeImage.resizeIfNeeded(
      _maxPdfImageDimension,
      _maxPdfImageDimension,
      MemoryImage(processedPdf.png),
    );
    final layer = MapLayer(
      id: lm.nextId(),
      name: pageCount > 1 ? '$name (p.$page)' : name,
      kind: LayerKind.image,
    )
      ..image = provider
      ..imageSourceTraces = processedPdf.traces;
    layer.imageAspectRatio = await _imageAspectRatio(provider);
    return layer;
  }

  Future<({Uint8List png, List<List<Offset>> traces})>
      _makePdfInkTransparent(Uint8List png) async {
    final codec = await ui.instantiateImageCodec(png);
    final frame = await codec.getNextFrame();
    final source = frame.image;
    try {
      final data = await source.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) {
        throw StateError('Could not read rendered PDF pixels.');
      }
      final pixels =
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      final inkRed = _pdfInkColor.red;
      final inkGreen = _pdfInkColor.green;
      final inkBlue = _pdfInkColor.blue;
      for (var index = 0; index < pixels.length; index += 4) {
        final red = pixels[index];
        final green = pixels[index + 1];
        final blue = pixels[index + 2];
        final luminance = (red * 299 + green * 587 + blue * 114) ~/ 1000;
        final ink = 255 - luminance;
        pixels[index] = inkRed;
        pixels[index + 1] = inkGreen;
        pixels[index + 2] = inkBlue;
        pixels[index + 3] =
            ink < 18 ? 0 : (pixels[index + 3] * ink ~/ 255);
      }
      final traces = _traceRasterInk(
        pixels,
        source.width,
        source.height,
      );
      final decoded = Completer<ui.Image>();
      ui.decodeImageFromPixels(
        pixels,
        source.width,
        source.height,
        ui.PixelFormat.rgba8888,
        decoded.complete,
        rowBytes: source.width * 4,
      );
      final neonImage = await decoded.future;
      try {
        final encoded =
            await neonImage.toByteData(format: ui.ImageByteFormat.png);
        if (encoded == null) {
          throw StateError('Could not encode transparent neon PDF image.');
        }
        return (
          png: encoded.buffer.asUint8List(
            encoded.offsetInBytes,
            encoded.lengthInBytes,
          ),
          traces: traces,
        );
      } finally {
        neonImage.dispose();
      }
    } finally {
      source.dispose();
      codec.dispose();
    }
  }

  List<List<Offset>> _traceRasterInk(
    Uint8List rgba,
    int width,
    int height,
  ) {
    const rowStep = 2;
    const maxCenterShift = 6.0;
    const minRunWidth = 2;
    final completed = <List<Offset>>[];
    var active = <List<Offset>>[];

    for (var y = 0; y < height; y += rowStep) {
      final runs = <({int start, int end})>[];
      var x = 0;
      while (x < width) {
        while (x < width && rgba[(y * width + x) * 4 + 3] < 48) {
          x++;
        }
        final start = x;
        while (x < width && rgba[(y * width + x) * 4 + 3] >= 48) {
          x++;
        }
        if (x - start >= minRunWidth) runs.add((start: start, end: x - 1));
      }

      final matched = <int>{};
      final activeByX = <int, List<int>>{};
      for (var index = 0; index < active.length; index++) {
        final bucket = active[index].last.dx.floor();
        activeByX.putIfAbsent(bucket, () => []).add(index);
      }
      final nextActive = <List<Offset>>[];
      for (final run in runs) {
        final center = (run.start + run.end) / 2;
        var bestIndex = -1;
        var bestDistance = maxCenterShift;
        for (var bucket = center.floor() - maxCenterShift.toInt();
            bucket <= center.floor() + maxCenterShift.toInt();
            bucket++) {
          for (final index in activeByX[bucket] ?? const <int>[]) {
            if (matched.contains(index)) continue;
            final distance = (active[index].last.dx - center).abs();
            if (distance <= bestDistance) {
              bestDistance = distance;
              bestIndex = index;
            }
          }
        }
        final trace = bestIndex < 0
            ? <Offset>[]
            : active[bestIndex];
        if (bestIndex >= 0) matched.add(bestIndex);
        trace.add(Offset(center, y.toDouble()));
        nextActive.add(trace);
      }
      for (var index = 0; index < active.length; index++) {
        if (!matched.contains(index) && active[index].length > 1) {
          completed.add(active[index]);
        }
      }
      active = nextActive;
    }
    completed.addAll(active.where((trace) => trace.length > 1));
    return [
      for (final trace in completed)
        [
          for (final point in trace)
            Offset(point.dx / width, point.dy / height),
        ],
    ];
  }

  Future<double> _imageAspectRatio(ImageProvider provider) {
    final completer = Completer<double>();
    final stream = provider.resolve(const ImageConfiguration());
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        stream.removeListener(listener);
        final width = info.image.width.toDouble();
        final height = info.image.height.toDouble();
        completer.complete(height > 0 ? width / height : 1.0);
      },
      onError: (Object error, StackTrace? stackTrace) {
        stream.removeListener(listener);
        completer.completeError(error, stackTrace);
      },
    );
    stream.addListener(listener);
    return completer.future;
  }

  Future<Uint8List> _renderPdfPageWithFallback(
    Uint8List bytes,
    int pageIndex,
    double targetDpi,
  ) async {
    Object? lastError;
    StackTrace? lastStackTrace;
    for (final maxDimension in _pdfRenderFallbackDimensions) {
      try {
        final dpi = targetDpi * maxDimension / _maxPdfImageDimension;
        final raster = await Printing.raster(
          bytes,
          pages: [pageIndex],
          dpi: dpi,
        ).first;
        return await raster.toPng();
      } catch (error, stackTrace) {
        lastError = error;
        lastStackTrace = stackTrace;
        debugPrint(
          'PDF render at $maxDimension px failed; trying a smaller size: '
          '$error\n$stackTrace',
        );
      }
    }
    Error.throwWithStackTrace(
      StateError(
        'PDF rendering failed at 4096, 3000, and 2048 px: $lastError',
      ),
      lastStackTrace ?? StackTrace.current,
    );
  }

  MapLayer _createLocalDxfLayer(
    DxfData dxf,
    String name,
    LayerManager manager,
  ) {
    final bounds = initialImageBounds;
    final center = bounds?.center ??
        const LatLng(25.99, 86.46);
    final sourceCenter = Offset(
      (dxf.minX + dxf.maxX) / 2,
      (dxf.minY + dxf.maxY) / 2,
    );
    final sourceWidth = math.max(dxf.maxX - dxf.minX, 1e-6).toDouble();
    final sourceHeight = math.max(dxf.maxY - dxf.minY, 1e-6).toDouble();
    final viewWidth = bounds == null
        ? 120.0
        : SurveyUnits.haversineMeters(
            center.latitude,
            bounds.southWest.longitude,
            center.latitude,
            bounds.northEast.longitude,
          );
    final viewHeight = bounds == null
        ? 120.0
        : SurveyUnits.haversineMeters(
            bounds.southWest.latitude,
            center.longitude,
            bounds.northEast.latitude,
            center.longitude,
          );
    final safeViewWidth =
        viewWidth.isFinite && viewWidth > 0 ? viewWidth : 120.0;
    final safeViewHeight =
        viewHeight.isFinite && viewHeight > 0 ? viewHeight : 120.0;
    final metersPerUnit =
        (math.min(
                  safeViewWidth / sourceWidth,
                  safeViewHeight / sourceHeight,
                ) *
                0.72)
            .toDouble();
    LatLng previewPoint(Offset source) => _localMetersToLatLng(
      Offset(
        (source.dx - sourceCenter.dx) * metersPerUnit,
        (source.dy - sourceCenter.dy) * metersPerUnit,
      ),
      center,
    );
    final displayLines = [
      for (final line in dxf.lines) line.map(previewPoint).toList(),
    ];
    final layer = _vectorLayer(
      manager,
      name,
      displayLines,
      const [],
      const [],
      indexedSegments: dxf.segmentIndex,
      indexedPolygons: SpatialBoundsIndex.fromBounds(Float64List(0)),
    );
    final vertices = <Offset>{};
    for (final line in dxf.lines) {
      vertices.addAll(line);
    }
    layer
      ..isLocalDxf = true
      ..dxfSourceLines = dxf.lines
      ..dxfSegmentIndex = dxf.segmentIndex
      ..dxfSourceTexts = dxf.texts
      ..dxfTextIndex = dxf.textIndex
      ..dxfSourceVertices = vertices.toList(growable: false)
      ..dxfPreviewCenter = center
      ..dxfPreviewMetersPerUnit = metersPerUnit
      ..dxfSourceCenter = sourceCenter
      ..textLabels = [
        for (final text in dxf.texts)
          MapTextLabel(point: previewPoint(text.position), text: text.text),
      ];
    // Reuse the source-space R-tree; it was built inside the DXF isolate.
    layer.installPrebuiltIndexes(
      segments: dxf.segmentIndex,
      polygons: SpatialBoundsIndex.fromBounds(Float64List(0)),
    );
    return layer;
  }

  List<LatLng> _dxfPointEntities(DxfData dxf) {
    final points = <LatLng>[];
    final starts = dxf.convertedLineStarts;
    final coordinates = dxf.convertedVertices;
    for (var line = 0; line + 1 < starts.length; line++) {
      final start = starts[line];
      if (starts[line + 1] - start != 2) continue;
      final x = coordinates[start * 2];
      final y = coordinates[start * 2 + 1];
      if (x == coordinates[(start + 1) * 2] &&
          y == coordinates[(start + 1) * 2 + 1] &&
          x.isFinite &&
          y.isFinite) {
        points.add(LatLng(y, x));
      }
    }
    return points;
  }

  LatLngBounds? _dxfGeographicExtent(DxfData dxf) {
    var west = double.infinity;
    var south = double.infinity;
    var east = double.negativeInfinity;
    var north = double.negativeInfinity;
    final coordinates = dxf.convertedVertices;
    for (var vertex = 0; vertex < coordinates.length ~/ 2; vertex++) {
      final longitude = coordinates[vertex * 2];
      final latitude = coordinates[vertex * 2 + 1];
      if (!longitude.isFinite || !latitude.isFinite) continue;
      west = math.min(west, longitude).toDouble();
      east = math.max(east, longitude).toDouble();
      south = math.min(south, latitude).toDouble();
      north = math.max(north, latitude).toDouble();
    }
    for (var text = 0; text < dxf.textStrings.length; text++) {
      final longitude = dxf.convertedTextData[text * 2];
      final latitude = dxf.convertedTextData[text * 2 + 1];
      if (!longitude.isFinite || !latitude.isFinite) continue;
      west = math.min(west, longitude).toDouble();
      east = math.max(east, longitude).toDouble();
      south = math.min(south, latitude).toDouble();
      north = math.max(north, latitude).toDouble();
    }
    if (!west.isFinite || !south.isFinite || !east.isFinite || !north.isFinite) {
      return null;
    }
    return LatLngBounds(LatLng(south, west), LatLng(north, east));
  }

  MapLayer _createGeographicDxfLayer(
    DxfData dxf,
    String name,
    LayerManager manager,
  ) {
    final emptyPolygons = SpatialBoundsIndex.fromBounds(Float64List(0));
    final layer = _vectorLayer(
      manager,
      name,
      const [],
      const [],
      _dxfPointEntities(dxf),
      indexedSegments: dxf.convertedSegmentIndex,
      indexedPolygons: emptyPolygons,
      extentOverride: _dxfGeographicExtent(dxf),
    );
    layer.textLabels = [
      for (var text = 0; text < dxf.textStrings.length; text++)
        MapTextLabel(
          point: LatLng(
            dxf.convertedTextData[text * 2 + 1],
            dxf.convertedTextData[text * 2],
          ),
          text: dxf.textStrings[text],
        ),
    ];
    layer.indexVectorBounds();
    return layer;
  }

  void _appendGeographicDxfChunk(
    MapLayer layer,
    DxfData dxf,
    VectorSegmentIndex segments,
  ) {
    layer.installPrebuiltIndexes(
      segments: segments,
      polygons: SpatialBoundsIndex.fromBounds(Float64List(0)),
    );
    final dotColor =
        layer.dots.isNotEmpty ? layer.dots.first.color : Colors.cyanAccent;
    layer.dots.addAll([
      for (final point in _dxfPointEntities(dxf))
        CircleMarker(
          point: point,
          radius: 4,
          color: dotColor,
          borderColor: Colors.black,
          borderStrokeWidth: 1,
        ),
    ]);
    layer.textLabels.addAll([
      for (var text = 0; text < dxf.textStrings.length; text++)
        MapTextLabel(
          point: LatLng(
            dxf.convertedTextData[text * 2 + 1],
            dxf.convertedTextData[text * 2],
          ),
          text: dxf.textStrings[text],
        ),
    ]);
    final oldExtent = layer.extent;
    final addedExtent = _dxfGeographicExtent(dxf);
    if (addedExtent != null) {
      if (oldExtent == null) {
        layer.extent = addedExtent;
      } else {
        layer.extent = LatLngBounds(
          LatLng(
            math.min(oldExtent.south, addedExtent.south).toDouble(),
            math.min(oldExtent.west, addedExtent.west).toDouble(),
          ),
          LatLng(
            math.max(oldExtent.north, addedExtent.north).toDouble(),
            math.max(oldExtent.east, addedExtent.east).toDouble(),
          ),
        );
      }
    }
  }

  Future<void> _import(BuildContext ctx, String type) async {
    final messenger = ScaffoldMessenger.of(host);
    if (ctx.mounted) {
      Navigator.of(ctx).pop();
      await Future<void>.delayed(Duration.zero);
    }
    if (!host.mounted) return;
    final exts = _types[type]!;
    FilePickerResult? res;
    try {
      res = await FilePicker.platform.pickFiles(
        type: FileType.any,
        withData: false,
      );
    } catch (e) {
      debugPrint('Map import [file picker] failed: $e');
      if (host.mounted) {
        messenger.showSnackBar(
          SnackBar(
            content: Text('File picker failed: ${_errText(e)}'),
            duration: const Duration(seconds: 6),
          ),
        );
      }
      return;
    }
    if (res == null || res.files.isEmpty || !host.mounted) return;
    final selectedFile = res.files.single;
    final path = selectedFile.path;
    if (path == null) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Selected file has no readable path.')),
      );
      return;
    }
    String extractExt(String value) =>
        value.contains('.') ? value.split('.').last.toLowerCase().trim() : '';
    final name = selectedFile.name.isNotEmpty
        ? selectedFile.name
        : path.split(RegExp(r'[/\\]')).last;
    final nameExt = extractExt(name);
    final ext = nameExt.isNotEmpty
        ? nameExt
        : (selectedFile.extension != null &&
                selectedFile.extension!.trim().isNotEmpty
            ? selectedFile.extension!.toLowerCase().trim()
            : extractExt(path));
    if (!exts.contains(ext)) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Unsupported file type: ${ext.isEmpty ? '(no extension)' : '.$ext'}',
          ),
        ),
      );
      return;
    }
    if (type == 'dwg') {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Selected "$name". Binary DWG cannot be parsed directly — convert to ASCII DXF first.',
          ),
          duration: const Duration(seconds: 5),
        ),
      );
      return;
    }

    MapLayer? layer;
    var addedEarlyLayer = false;
    try {
      if (type == 'dxf') {
        final bytes = await File(path).readAsBytes();
        if (!host.mounted) return;
        if (bytes.length > 22 &&
            utf8.decode(bytes.sublist(0, 22), allowMalformed: true) ==
                'AutoCAD Binary DXF\r\n') {
          throw 'Binary DXF is not supported. Save as ASCII DXF.';
        }
        final chunks = splitDxfEntityChunksRawBytes(bytes);
        DxfData? parsedDxf;
        var geometryStreamed = false;
        if (chunks.length > 1) {
          final progress = ValueNotifier<String>('Preparing DXF entities...');
          var loadedEntities = 0;
          final totalEntities = chunks.fold<int>(
            0,
            (total, chunk) => total + chunk.entities,
          );
          final segmentVertexChunks = <Float64List>[];
          VectorSegmentIndex? accumulatedSegments;
          try {
            await _busy(
              host,
              () async {
                for (var index = 0; index < chunks.length; index++) {
                  final part = await parseDxfBytesIsolate(chunks[index].bytes);
                  parsedDxf = part;
                  if (index == 0) {
                    final geographicRange = part.minX >= -180 &&
                        part.maxX <= 180 &&
                        part.minY >= -90 &&
                        part.maxY <= 90;
                    final expectedCenter = initialImageBounds?.center ??
                        const LatLng(25.99, 86.46);
                    final geographicCenter = LatLng(
                      (part.minY + part.maxY) / 2,
                      (part.minX + part.maxX) / 2,
                    );
                    final geographic = geographicRange &&
                        SurveyUnits.haversineMeters(
                              expectedCenter.latitude,
                              expectedCenter.longitude,
                              geographicCenter.latitude,
                              geographicCenter.longitude,
                            ) <
                            100000;
                    final utmLike = part.minX >= 100000 &&
                        part.maxX <= 900000 &&
                        part.minY >= 0 &&
                        part.maxY <= 10000000;
                    if (!geographic && !utmLike) {
                      parsedDxf = await parseDxfBytesIsolate(bytes);
                      break;
                    }
                  }
                  final partSegments = part.convertedSegmentIndex;
                  if (partSegments == null) {
                    throw StateError('DXF isolate returned no converted index.');
                  }
                  segmentVertexChunks.add(partSegments.vertices);
                  final isFirst = index == 0;
                  final isLast = index == chunks.length - 1;
                  final shouldRebuild = isFirst || isLast || (index % 3 == 0);
                  if (shouldRebuild) {
                    accumulatedSegments = isFirst
                        ? partSegments
                        : await _mergeDxfSegmentIndexes(segmentVertexChunks);
                  }
                  final currentSegments = accumulatedSegments ?? partSegments;
                  if (layer == null) {
                    layer = _createGeographicDxfLayer(part, name, lm);
                    layer!.installPrebuiltIndexes(
                      segments: currentSegments,
                      polygons: SpatialBoundsIndex.fromBounds(Float64List(0)),
                    );
                    lm.add(layer!);
                    addedEarlyLayer = true;
                    onLoaded?.call();
                  } else {
                    _appendGeographicDxfChunk(
                      layer!,
                      part,
                      currentSegments,
                    );
                    if (shouldRebuild) lm.notifyListeners();
                    onLoaded?.call();
                  }
                  loadedEntities += chunks[index].entities;
                  progress.value =
                      'Loaded $loadedEntities / $totalEntities entities';
                }
              },
              progress: progress,
            );
          } finally {
            progress.dispose();
          }
          geometryStreamed = addedEarlyLayer;
        } else {
          parsedDxf = await _busy(host, () => parseDxfBytesIsolate(bytes));
        }
        if (!host.mounted) return;
        final DxfData dxf =
            parsedDxf ?? await _busy(host, () => parseDxfBytesIsolate(bytes));
        if (geometryStreamed) {
          layer?.indexVectorBounds();
        } else {
        if (!dxf.minX.isFinite ||
            !dxf.maxX.isFinite ||
            !dxf.minY.isFinite ||
            !dxf.maxY.isFinite) {
          throw 'DXF contains invalid (NaN/Infinite) coordinates.';
        }
        final geographicRange =
            dxf.minX >= -180 &&
            dxf.maxX <= 180 &&
            dxf.minY >= -90 &&
            dxf.maxY <= 90;
        final expectedCenter =
            initialImageBounds?.center ?? const LatLng(25.99, 86.46);
        final dxfCenter = LatLng(
          (dxf.minY + dxf.maxY) / 2,
          (dxf.minX + dxf.maxX) / 2,
        );
        final geographic = geographicRange &&
            SurveyUnits.haversineMeters(
                  expectedCenter.latitude,
                  expectedCenter.longitude,
                  dxfCenter.latitude,
                  dxfCenter.longitude,
                ) <
                100000;
        final utmLike =
            dxf.minX >= 100000 &&
            dxf.maxX <= 900000 &&
            dxf.minY >= 0 &&
            dxf.maxY <= 10000000;
        if (!geographic && !utmLike) {
          layer = _createLocalDxfLayer(dxf, name, lm);
        } else {
          final pts = <LatLng>[];
          var west = double.infinity;
          var south = double.infinity;
          var east = double.negativeInfinity;
          var north = double.negativeInfinity;
          final starts = dxf.convertedLineStarts;
          final coordinates = dxf.convertedVertices;
          for (var vertex = 0; vertex < coordinates.length ~/ 2; vertex++) {
            final longitude = coordinates[vertex * 2];
            final latitude = coordinates[vertex * 2 + 1];
            if (!longitude.isFinite || !latitude.isFinite) continue;
            west = math.min(west, longitude).toDouble();
            east = math.max(east, longitude).toDouble();
            south = math.min(south, latitude).toDouble();
            north = math.max(north, latitude).toDouble();
          }
          for (var lineIndex = 0;
              lineIndex + 1 < starts.length;
              lineIndex++) {
            final start = starts[lineIndex];
            final end = starts[lineIndex + 1];
            if (end - start == 2 &&
                coordinates[start * 2] == coordinates[(start + 1) * 2] &&
                coordinates[start * 2 + 1] ==
                    coordinates[(start + 1) * 2 + 1]) {
              pts.add(
                LatLng(
                  coordinates[start * 2 + 1],
                  coordinates[start * 2],
                ),
              );
            }
          }
          final convertedExtent = west.isFinite &&
                  south.isFinite &&
                  east.isFinite &&
                  north.isFinite
              ? LatLngBounds(
                  LatLng(south, west),
                  LatLng(north, east),
                )
              : null;
          layer = _vectorLayer(
            lm,
            name,
            const [],
            const [],
            pts,
            indexedSegments: dxf.convertedSegmentIndex,
            indexedPolygons:
                SpatialBoundsIndex.fromBounds(Float64List(0)),
            extentOverride: convertedExtent,
          )
            ..textLabels = [
              for (var text = 0; text < dxf.textStrings.length; text++)
                MapTextLabel(
                  point: LatLng(
                    dxf.convertedTextData[text * 2 + 1],
                    dxf.convertedTextData[text * 2],
                  ),
                  text: dxf.textStrings[text],
                ),
            ]
            ..indexVectorBounds();
        }
        }
      } else if (type == 'kml' || type == 'geojson') {
        final parsed = await _busy(
          host,
          () async => compute(
            _parseVectorFileIsolate,
            {
              'extension': ext,
              'bytes': await File(path).readAsBytes(),
            },
          ),
        );
        if (!host.mounted) return;
        final isLocalRaw = parsed['isLocal'] == true;
        final isUtm = parsed['isUtm'] == true;
        if (isLocalRaw) {
          List<List<Offset>> decodeOffsets(List<dynamic> rawLines) => [
                for (final rawLine in rawLines)
                  [
                    for (final rawPt in rawLine as List)
                      Offset(
                        (rawPt as List)[0] as double,
                        rawPt[1] as double,
                      ),
                  ],
              ];
          final rawLines = decodeOffsets(parsed['rawLines']! as List);
          final rawPolys = [
            for (final rawPoly in parsed['rawPolygons']! as List)
              decodeOffsets(rawPoly as List),
          ];
          final rawPts = [
            for (final rawPt in parsed['rawPoints']! as List)
              Offset(
                (rawPt as List)[0] as double,
                rawPt[1] as double,
              ),
          ];
          final sourceLines = <List<Offset>>[
            for (final line in rawLines)
              if (line.length > 1) line,
            for (final poly in rawPolys)
              for (final ring in poly)
                if (ring.length > 2)
                  ring.first == ring.last ? ring : [...ring, ring.first],
            for (final pt in rawPts) [pt, pt],
          ];
          final vertices = <Offset>{
            for (final line in sourceLines) ...line,
          };
          layer = MapLayer(
            id: lm.nextId(),
            name: name,
            kind: LayerKind.vector,
          )
            ..isLocalDxf = true
            ..dxfGeoreferenced = false
            ..dxfSourceLines = sourceLines
            ..dxfSourceVertices = vertices.toList(growable: false)
            ..dxfSegmentIndex = VectorSegmentIndex.fromPaths(sourceLines)
            ..dxfSourceTexts = const []
            ..dxfTextIndex = SpatialBoundsIndex.fromBounds(Float64List(0))
            ..extent = null;
        } else {
          final geo = _decodeGeoTransfer(parsed);
          layer = _vectorLayer(
            lm,
            name,
            geo.lines,
            geo.polys,
            geo.pts,
            indexedSegments: geo.segmentIndex,
            indexedPolygons: geo.polygonIndex,
            prebuiltLineBboxes: geo.lineBboxes,
            prebuiltLineIndex: geo.lineIndex,
            prebuiltPolygonBboxes: geo.polygonBboxes,
          );
          final expectedCenter =
              initialImageBounds?.center ?? const LatLng(25.99, 86.46);
          final layerCenter = layer.extent?.center;
          final isUnreferenced = !isUtm &&
              (layerCenter == null ||
                  SurveyUnits.haversineMeters(
                        expectedCenter.latitude,
                        expectedCenter.longitude,
                        layerCenter.latitude,
                        layerCenter.longitude,
                      ) >=
                      100000);
          if (isUnreferenced) {
            final origin = layerCenter ?? const LatLng(0, 0);
            final sourceLines = <List<Offset>>[
              for (final line in geo.lines)
                if (line.length > 1)
                  [for (final p in line) _latLngToLocalMeters(p, origin)],
              for (final poly in geo.polys)
                for (final ring in poly)
                  if (ring.length > 2)
                    [
                      for (final p in _closedRing(ring))
                        _latLngToLocalMeters(p, origin),
                    ],
              for (final pt in geo.pts)
                [
                  _latLngToLocalMeters(pt, origin),
                  _latLngToLocalMeters(pt, origin),
                ],
            ];
            final vertices = <Offset>{
              for (final line in sourceLines) ...line,
            };
            layer
              ..isLocalDxf = true
              ..dxfGeoreferenced = false
              ..dxfSourceLines = sourceLines
              ..dxfSourceVertices = vertices.toList(growable: false)
              ..dxfSegmentIndex = VectorSegmentIndex.fromPaths(sourceLines)
              ..dxfSourceTexts = const []
              ..dxfTextIndex = SpatialBoundsIndex.fromBounds(Float64List(0))
              ..polygons = const []
              ..dots = const []
              ..extent = null
              ..indexVectorBounds();
          }
        }
      } else if (type == 'mbtiles') {
        layer = await _busy(host, () async {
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
          layer = await _loadPdf(host, path, name, messenger);
          if (layer == null) return;
        } else {
          final provider = ResizeImage.resizeIfNeeded(
              _maxImageDimension,
              _maxImageDimension,
              FileImage(File(path)),
            );
          layer = MapLayer(id: lm.nextId(), name: name, kind: LayerKind.image)
            ..image = provider
            ..imageAspectRatio = await _imageAspectRatio(provider);
        }
        layer!
          ..imageBounds = null
          ..extent = null
          ..opacity = 0.85;
      }
    } catch (e) {
      if (e is _ImportStepFailure) return;
      if (addedEarlyLayer && layer != null) lm.remove(layer!);
      debugPrint('Map import failed: $e');
      if (host.mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text('Import failed: ${_errText(e)}')),
        );
      }
      return;
    }
    if (!host.mounted) return;
    final importedLayer = layer;
    if (importedLayer == null) return;
    final needsGeoreference =
        (importedLayer.isLocalDxf && !importedLayer.dxfGeoreferenced) ||
            (importedLayer.kind == LayerKind.image &&
                importedLayer.imageBounds == null);
    if (needsGeoreference) {
      final georeferenced =
          await onNeedsGeoreference?.call(importedLayer) ?? false;
      if (!georeferenced || !host.mounted) return;
    }
    if (!addedEarlyLayer) lm.add(importedLayer);
    onLoaded?.call();
    messenger.showSnackBar(
      SnackBar(content: Text('Loaded layer: ${importedLayer.name}')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.layers, color: Colors.cyanAccent),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Import Map / CAD Layer',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const Divider(),
            _tile(
              context,
              icon: Icons.picture_as_pdf,
              color: Colors.redAccent,
              title: 'PDF/Image Plan (.pdf, .png, .jpg)',
              subtitle: '2–10 Point Georeference',
              type: 'raster',
            ),
            _tile(
              context,
              icon: Icons.architecture,
              color: Colors.amberAccent,
              title: 'AutoCAD DXF (.dxf)',
              subtitle: 'ASCII DXF (UTM or Lat/Lon)',
              type: 'dxf',
            ),
            _tile(
              context,
              icon: Icons.design_services,
              color: Colors.orangeAccent,
              title: 'AutoCAD DWG (.dwg)',
              subtitle: 'Convert to DXF first',
              type: 'dwg',
            ),
            _tile(
              context,
              icon: Icons.polyline,
              color: Colors.cyanAccent,
              title: 'KML/KMZ (.kml, .kmz)',
              subtitle: 'WGS84 points, lines & polygons (.kml & .kmz)',
              type: 'kml',
            ),
            _tile(
              context,
              icon: Icons.data_object,
              color: Colors.lightBlueAccent,
              title: 'GeoJSON (.geojson, .json)',
              subtitle: 'WGS84 points, lines & polygons',
              type: 'geojson',
            ),
            _tile(
              context,
              icon: Icons.grid_on,
              color: Colors.greenAccent,
              title: 'Offline MBTiles (.mbtiles)',
              subtitle: 'Raster offline map tiles',
              type: 'mbtiles',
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
    required String type,
  }) {
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: color.withOpacity(0.16),
        child: Icon(icon, color: color),
      ),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(subtitle, style: const TextStyle(fontSize: 12)),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => _import(ctx, type),
    );
  }
}

class _SimilarityFit {
  const _SimilarityFit({
    required this.sourceOrigin,
    required this.targetOrigin,
    required this.a,
    required this.b,
    required this.scale,
  });

  final Offset sourceOrigin;
  final LatLng targetOrigin;
  final double a;
  final double b;
  final double scale;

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
  final sourceX = _finiteMean(pairs.map((pair) => pair.source.dx));
  final sourceY = _finiteMean(pairs.map((pair) => pair.source.dy));
  final targetLatitude = _finiteMean(pairs.map((pair) => pair.target.latitude));
  final targetLongitude =
      _finiteMean(pairs.map((pair) => pair.target.longitude));
  if (sourceX == null ||
      sourceY == null ||
      targetLatitude == null ||
      targetLongitude == null) {
    return null;
  }
  final sourceOrigin = Offset(sourceX, sourceY);
  final targetOrigin = LatLng(targetLatitude, targetLongitude);
  var denominator = 0.0;
  var coefficientA = 0.0;
  var coefficientB = 0.0;
  for (final pair in pairs) {
    final source = pair.source - sourceOrigin;
    final target = _latLngToLocalMeters(pair.target, targetOrigin);
    denominator += source.dx * source.dx + source.dy * source.dy;
    coefficientA += source.dx * target.dx + source.dy * target.dy;
    coefficientB += source.dx * target.dy - source.dy * target.dx;
  }
  if (!denominator.isFinite || denominator <= 1e-12) return null;
  final a = coefficientA / denominator;
  final b = coefficientB / denominator;
  final scale = math.sqrt(a * a + b * b);
  if (!scale.isFinite || scale <= 1e-12) return null;
  return _SimilarityFit(
    sourceOrigin: sourceOrigin,
    targetOrigin: targetOrigin,
    a: a,
    b: b,
    scale: scale,
  );
}

class _GeoreferenceDialog extends StatefulWidget {
  const _GeoreferenceDialog({
    required this.layer,
    required this.savedPoints,
    required this.savedNames,
    required this.initialCenter,
    required this.rover,
    this.initialPickMode,
  });

  final MapLayer layer;
  final List<LatLng> savedPoints;
  final List<String> savedNames;
  final LatLng initialCenter;
  final LatLng? rover;
  final String? initialPickMode;

  @override
  State<_GeoreferenceDialog> createState() => _GeoreferenceDialogState();
}

class _GeoreferenceDialogState extends State<_GeoreferenceDialog> {
  final List<DxfControlPair> _pairs = [];
  final TransformationController _transformationController =
      TransformationController();
  final GlobalKey _viewerKey = GlobalKey();
  String? _error;
  bool _showVectorTrace = false;
  bool _snapCorners = true;
  Offset? _snapNormalized;
  late final Rect? _dxfSourceBounds = _finiteOffsetBounds(
    widget.layer.dxfSourceLines.expand((line) => line),
  );

  bool get _isDxf => widget.layer.isLocalDxf;

  @override
  void dispose() {
    _transformationController.dispose();
    super.dispose();
  }

  void _zoomBy(double factor) {
    final currentScale =
        _transformationController.value.getMaxScaleOnAxis();
    if (!currentScale.isFinite || currentScale <= 0) return;
    final targetScale = (currentScale * factor).clamp(0.2, 10000.0).toDouble();
    if (!targetScale.isFinite) return;
    if (targetScale == currentScale) return;
    final renderObject = _viewerKey.currentContext?.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) return;
    final focus = renderObject.size.center(Offset.zero);
    final scaleBy = targetScale / currentScale;
    final matrix = Matrix4.identity()
      ..translate(focus.dx, focus.dy)
      ..scale(scaleBy)
      ..translate(-focus.dx, -focus.dy);
    _transformationController.value =
        matrix..multiply(_transformationController.value);
  }

  double get _sourceAspect {
    if (!_isDxf) return widget.layer.imageAspectRatio;
    final bounds = _dxfSourceBounds;
    if (bounds == null || bounds.width <= 0 || bounds.height <= 0) {
      return 1;
    }
    final aspect = bounds.width / bounds.height;
    return aspect.isFinite && aspect > 0 ? aspect : 1;
  }

  Offset _sourceAt(Offset normalized) {
    if (!_isDxf) {
      return Offset(
        normalized.dx * _sourceAspect,
        -normalized.dy,
      );
    }
    final bounds = _dxfSourceBounds;
    if (bounds == null) return const Offset(0.5, 0.5);
    return Offset(
      bounds.left + normalized.dx * bounds.width,
      bounds.bottom - normalized.dy * bounds.height,
    );
  }

  Offset _sourceNormalized(Offset source) {
    if (!_isDxf) {
      return Offset(source.dx / _sourceAspect, -source.dy);
    }
    final bounds = _dxfSourceBounds;
    if (bounds == null) return const Offset(0.5, 0.5);
    return Offset(
      bounds.width == 0 ? 0.5 : (source.dx - bounds.left) / bounds.width,
      bounds.height == 0 ? 0.5 : (bounds.bottom - source.dy) / bounds.height,
    );
  }

  Offset _snapSource(Offset normalized) {
    if (!_snapCorners) {
      _snapNormalized = null;
      return _sourceAt(normalized);
    }
    final renderObject = _viewerKey.currentContext?.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) {
      _snapNormalized = null;
      return _sourceAt(normalized);
    }
    var width = renderObject.size.width;
    var height = width / _sourceAspect;
    if (height > renderObject.size.height) {
      height = renderObject.size.height;
      width = height * _sourceAspect;
    }
    final scale = _transformationController.value.getMaxScaleOnAxis();
    if (!scale.isFinite || scale <= 0 || width <= 0 || height <= 0) {
      _snapNormalized = null;
      return _sourceAt(normalized);
    }
    var bestPriority = 99;
    var nearestDistance = 24.0;
    Offset? nearest;
    void consider(Offset point, int priority) {
      final candidate = _sourceNormalized(point);
      final dx = (candidate.dx - normalized.dx) * width * scale;
      final dy = (candidate.dy - normalized.dy) * height * scale;
      final distance = math.sqrt(dx * dx + dy * dy);
      if (distance > 24.0) return;
      if (priority < bestPriority ||
          (priority == bestPriority && distance < nearestDistance)) {
        bestPriority = priority;
        nearestDistance = distance;
        nearest = candidate;
      }
    }

    if (_isDxf) {
      final bounds = _dxfSourceBounds;
      final segmentIndex = widget.layer.dxfSegmentIndex;
      if (bounds != null && segmentIndex != null) {
        // Query the source-space index so large plans are not scanned per tap.
        final source = _sourceAt(normalized);
        final sourceRadiusX = 24.0 * bounds.width / (width * scale);
        final sourceRadiusY = 24.0 * bounds.height / (height * scale);
        final segmentIds = segmentIndex.spatialIndex.query(
          source.dx - sourceRadiusX,
          source.dy - sourceRadiusY,
          source.dx + sourceRadiusX,
          source.dy + sourceRadiusY,
        );
        final endpointCounts = <String, int>{};
        String keyOf(Offset p) =>
            '${p.dx.toStringAsFixed(4)},${p.dy.toStringAsFixed(4)}';
        for (final segmentId in segmentIds) {
          final offset = segmentId * 4;
          if (offset + 3 >= segmentIndex.vertices.length) continue;
          final p1 = Offset(
            segmentIndex.vertices[offset],
            segmentIndex.vertices[offset + 1],
          );
          final p2 = Offset(
            segmentIndex.vertices[offset + 2],
            segmentIndex.vertices[offset + 3],
          );
          endpointCounts.update(keyOf(p1), (v) => v + 1, ifAbsent: () => 1);
          endpointCounts.update(keyOf(p2), (v) => v + 1, ifAbsent: () => 1);
        }
        for (final segmentId in segmentIds) {
          final offset = segmentId * 4;
          if (offset + 3 >= segmentIndex.vertices.length) continue;
          final p1 = Offset(
            segmentIndex.vertices[offset],
            segmentIndex.vertices[offset + 1],
          );
          final p2 = Offset(
            segmentIndex.vertices[offset + 2],
            segmentIndex.vertices[offset + 3],
          );
          consider(p1, (endpointCounts[keyOf(p1)] ?? 1) >= 2 ? 0 : 1);
          consider(p2, (endpointCounts[keyOf(p2)] ?? 1) >= 2 ? 0 : 1);
          consider(Offset((p1.dx + p2.dx) / 2, (p1.dy + p2.dy) / 2), 2);
        }
      } else {
        for (final point in widget.layer.dxfSourceVertices) {
          consider(point, 0);
        }
      }
    } else {
      for (final trace in widget.layer.imageSourceTraces) {
        for (var i = 0; i < trace.length; i++) {
          final p = Offset(trace[i].dx * _sourceAspect, -trace[i].dy);
          final isEndpoint = i == 0 || i == trace.length - 1;
          consider(p, isEndpoint ? 1 : 0);
          if (i + 1 < trace.length) {
            final next = Offset(
              trace[i + 1].dx * _sourceAspect,
              -trace[i + 1].dy,
            );
            consider(Offset((p.dx + next.dx) / 2, (p.dy + next.dy) / 2), 2);
          }
        }
      }
    }
    _snapNormalized = nearest;
    return nearest == null ? _sourceAt(normalized) : _sourceAt(nearest!);
  }

  Future<void> _addControlPoint(Offset source) async {
    if (_pairs.length >= 10) {
      setState(() => _error = 'A maximum of 10 control-point pairs is allowed.');
      return;
    }
    final method = (_pairs.isEmpty && widget.initialPickMode != null)
        ? widget.initialPickMode
        : await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Choose target coordinate'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.satellite_alt, color: Colors.cyanAccent),
              title: const Text(
                'From Satellite View (सैटेलाइट नक्शे से चुनें)',
              ),
              onTap: () => Navigator.pop(ctx, 'satellite'),
            ),
            ListTile(
              leading: const Icon(Icons.edit_location_alt,
                  color: Colors.amberAccent),
              title: const Text(
                'Enter Coordinates / Saved Point '
                '(कोऑर्डिनेट लिखें या रिकॉर्ड पॉइंट चुनें)',
              ),
              onTap: () => Navigator.pop(ctx, 'coordinates'),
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
    if (!mounted || method == null) return;
    final target = method == 'satellite'
        ? await _pickSatellitePoint()
        : await _enterTargetPoint();
    if (!mounted || target == null) return;
    setState(() {
      _pairs.add(DxfControlPair(source: source, target: target));
      _error = null;
    });
  }

  Future<LatLng?> _pickSatellitePoint() =>
      Navigator.of(context).push<LatLng>(
        MaterialPageRoute<LatLng>(
          fullscreenDialog: true,
          builder: (_) => _SatellitePointPicker(
            initialCenter: widget.initialCenter,
            rover: widget.rover,
            savedPoints: widget.savedPoints,
            savedNames: widget.savedNames,
            snapCorners: _snapCorners,
            sourceSegmentIndex:
                !widget.layer.isLocalDxf && widget.layer.extent != null
                    ? widget.layer.vectorSegmentIndex
                    : null,
            overlayLayer: widget.layer,
            controlPairs: List<DxfControlPair>.of(_pairs),
            sourceAspect: _sourceAspect,
          ),
        ),
      );

  Future<LatLng?> _enterTargetPoint() async {
    final easting = TextEditingController();
    final northing = TextEditingController();
    final latitude = TextEditingController();
    final longitude = TextEditingController();
    var useUtm = true;
    var errorText = '';
    try {
      return await showDialog<LatLng>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: const Text('Target Coordinate (UTM Zone 45N)'),
            content: SizedBox(
              width: 380,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DropdownButtonFormField<bool>(
                      value: useUtm,
                      decoration: const InputDecoration(labelText: 'Format'),
                      items: const [
                        DropdownMenuItem(
                          value: true,
                          child: Text('Easting / Northing — UTM 45N'),
                        ),
                        DropdownMenuItem(
                          value: false,
                          child: Text('Latitude / Longitude — WGS84'),
                        ),
                      ],
                      onChanged: (value) => setDialogState(() {
                        useUtm = value ?? true;
                        errorText = '';
                      }),
                    ),
                    if (useUtm) ...[
                      TextField(
                        controller: easting,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(labelText: 'Easting'),
                      ),
                      TextField(
                        controller: northing,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration:
                            const InputDecoration(labelText: 'Northing'),
                      ),
                    ] else ...[
                      TextField(
                        controller: latitude,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                          signed: true,
                        ),
                        decoration: const InputDecoration(labelText: 'Latitude'),
                      ),
                      TextField(
                        controller: longitude,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                          signed: true,
                        ),
                        decoration:
                            const InputDecoration(labelText: 'Longitude'),
                      ),
                    ],
                    if (widget.savedPoints.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      const Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Or choose a recorded GNSS/GPS point',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      SizedBox(
                        height: 150,
                        child: ListView.builder(
                          itemCount: widget.savedPoints.length,
                          itemBuilder: (ctx, index) {
                            final point = widget.savedPoints[index];
                            final name = index < widget.savedNames.length
                                ? widget.savedNames[index]
                                : 'P${index + 1}';
                            return ListTile(
                              dense: true,
                              leading: const Icon(Icons.gps_fixed, size: 18),
                              title: Text(name),
                              subtitle: Text(
                                '${point.latitude.toStringAsFixed(7)}, '
                                '${point.longitude.toStringAsFixed(7)}',
                              ),
                              onTap: () => Navigator.pop(ctx, point),
                            );
                          },
                        ),
                      ),
                    ],
                    if (errorText.isNotEmpty)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          errorText,
                          style: const TextStyle(color: Colors.redAccent),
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
              ElevatedButton(
                onPressed: () {
                  final LatLng? point;
                  if (useUtm) {
                    final e = double.tryParse(easting.text.trim());
                    final n = double.tryParse(northing.text.trim());
                    if (e == null ||
                        n == null ||
                        !e.isFinite ||
                        !n.isFinite ||
                        e < 100000 ||
                        e > 900000 ||
                        n < 0 ||
                        n > 10000000) {
                      setDialogState(() {
                        errorText = 'Enter valid UTM Zone 45N coordinates.';
                      });
                      return;
                    }
                    point = utmToLatLng(e, n, 45, true);
                  } else {
                    final lat = double.tryParse(latitude.text.trim());
                    final lon = double.tryParse(longitude.text.trim());
                    if (lat == null ||
                        lon == null ||
                        !lat.isFinite ||
                        !lon.isFinite ||
                        lat.abs() > 90 ||
                        lon.abs() > 180) {
                      setDialogState(() {
                        errorText = 'Enter valid WGS84 latitude and longitude.';
                      });
                      return;
                    }
                    point = LatLng(lat, lon);
                  }
                  Navigator.pop(ctx, point);
                },
                child: const Text('Use Coordinates'),
              ),
            ],
          ),
        ),
      );
    } finally {
      easting.dispose();
      northing.dispose();
      latitude.dispose();
      longitude.dispose();
    }
  }

  void _apply() {
    if (_pairs.length < 2) return;
    final fit = _fitSimilarityTransform(_pairs);
    if (fit == null) {
      setState(
        () => _error =
            'Control points must use valid, distinct source locations.',
      );
      return;
    }

    LatLng transform(Offset source) => fit.transform(source);

    try {
      if (_isDxf) {
        final fittedLines = [
          for (final line in widget.layer.dxfSourceLines)
            line.map(transform).toList(),
        ];
        final allPoints = fittedLines.expand((line) => line).toList();
        _validatePoints(allPoints);
        final color = widget.layer.lines.isNotEmpty
            ? widget.layer.lines.first.color
            : Colors.cyanAccent;
        widget.layer
          ..lines = [
            for (final line in fittedLines)
              if (line.length > 1 &&
                  !(line.length == 2 &&
                      line[0].latitude == line[1].latitude &&
                      line[0].longitude == line[1].longitude))
                Polyline(points: line, color: color, strokeWidth: 1.5),
          ]
          ..dots = [
            for (final line in fittedLines)
              if (line.length == 2 &&
                  line[0].latitude == line[1].latitude &&
                  line[0].longitude == line[1].longitude)
                CircleMarker(
                  point: line[0],
                  radius: 4,
                  color: color,
                  borderColor: Colors.black,
                  borderStrokeWidth: 1,
                ),
          ]
          ..extent = LatLngBounds.fromPoints(allPoints)
          ..textLabels = [
            for (final text in widget.layer.dxfSourceTexts)
              MapTextLabel(point: transform(text.position), text: text.text),
          ]
          ..dxfGeoreferenced = true;
        widget.layer.dxfControlPairs
          ..clear()
          ..addAll(_pairs);
      } else {
        final corners = [
          transform(const Offset(0, 0)),
          transform(const Offset(0, -1)),
          transform(Offset(_sourceAspect, -1)),
        ];
        _validatePoints(corners);
        final fittedTraces = _showVectorTrace
            ? [
                for (final trace in widget.layer.imageSourceTraces)
                  trace.map(
                    (point) => transform(
                      Offset(point.dx * _sourceAspect, -point.dy),
                    ),
                  ).toList(),
              ]
            : <List<LatLng>>[];
        if (fittedTraces.isNotEmpty) {
          _validatePoints(fittedTraces.expand((trace) => trace).toList());
        }
        widget.layer
          ..imageTopLeft = corners[0]
          ..imageBottomLeft = corners[1]
          ..imageBottomRight = corners[2]
          ..imageBounds = LatLngBounds.fromPoints(corners)
          ..extent = LatLngBounds.fromPoints(corners)
          ..showImageVectorTrace = _showVectorTrace
          ..lines = [
            for (final trace in fittedTraces)
              if (trace.length > 1)
                Polyline(
                  points: trace,
                  color: const Color(0xFFFFFF00),
                  strokeWidth: 1.5,
                ),
          ];
        widget.layer.dxfControlPairs
          ..clear()
          ..addAll(_pairs);
      }
      widget.layer.indexVectorBounds();
      Navigator.pop(context, true);
    } catch (error) {
      setState(() => _error = 'Could not apply georeferencing: $error');
    }
  }

  void _validatePoints(List<LatLng> points) {
    if (points.isEmpty ||
        points.any(
          (point) =>
              !point.latitude.isFinite ||
              !point.longitude.isFinite ||
              point.latitude.abs() > 90 ||
              point.longitude.abs() > 180,
        )) {
      throw StateError('Transformed coordinates are outside map limits.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.sizeOf(context);
    return Dialog(
      insetPadding: const EdgeInsets.all(14),
      child: SizedBox(
        width: math.min(900.0, media.width - 40).toDouble(),
        height: math.min(760.0, media.height - 40).toDouble(),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Georeference: ${widget.layer.name}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Pinch to zoom and pan. Tap a source point, then choose its real-world location.',
                style: TextStyle(fontSize: 12),
              ),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Snap to corners (चुंबक)',
                  style: TextStyle(fontSize: 12),
                ),
                value: _snapCorners,
                onChanged: (enabled) => setState(() {
                  _snapCorners = enabled;
                  _snapNormalized = null;
                }),
              ),
              if (!_isDxf && widget.layer.imageSourceTraces.isNotEmpty)
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text(
                    'Overlay approximate neon vector traces',
                    style: TextStyle(fontSize: 12),
                  ),
                  value: _showVectorTrace,
                  onChanged: (value) => setState(
                    () => _showVectorTrace = value ?? false,
                  ),
                ),
              const SizedBox(height: 8),
              Expanded(
                child: ClipRect(
                  child: Stack(
                    key: _viewerKey,
                    children: [
                      Positioned.fill(
                        child: InteractiveViewer(
                          transformationController:
                              _transformationController,
                          minScale: 0.2,
                          maxScale: 10000.0,
                          boundaryMargin: const EdgeInsets.all(100000),
                          child: _GeorefSourcePreview(
                            layer: widget.layer,
                            aspectRatio: _sourceAspect,
                            pairs: _pairs,
                            transformationController:
                                _transformationController,
                            viewerKey: _viewerKey,
                            onTap: (normalized) => setState(() {
                              final source = _snapSource(normalized);
                              unawaited(_addControlPoint(source));
                            }),
                          ),
                        ),
                      ),
                      if (_snapNormalized != null)
                        Positioned.fill(
                          child: IgnorePointer(
                            child: CustomPaint(
                              painter: _GeorefSnapIndicatorPainter(
                                normalized: _snapNormalized!,
                                aspectRatio: _sourceAspect,
                              transformationController:
                                  _transformationController,
                              viewerKey: _viewerKey,
                              ),
                            ),
                          ),
                        ),
                      Positioned(
                        right: 8,
                        bottom: 8,
                        child: Material(
                          color: Colors.black87,
                          borderRadius: BorderRadius.circular(8),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: 'Zoom in',
                                visualDensity: VisualDensity.compact,
                                onPressed: () => _zoomBy(2),
                                icon: const Icon(Icons.add),
                              ),
                              IconButton(
                                tooltip: 'Zoom out',
                                visualDensity: VisualDensity.compact,
                                onPressed: () => _zoomBy(0.5),
                                icon: const Icon(Icons.remove),
                              ),
                              IconButton(
                                tooltip: 'Fit to view',
                                visualDensity: VisualDensity.compact,
                                onPressed: () {
                                  _transformationController.value =
                                      Matrix4.identity();
                                  setState(() => _snapNormalized = null);
                                },
                                icon: const Icon(Icons.fit_screen),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  const Text(
                    'Control points',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(width: 8),
                  Text('${_pairs.length} / 10'),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: _pairs.length >= 10
                        ? null
                        : () => _addControlPoint(const Offset(0.5, 0.5)),
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Add pair'),
                  ),
                ],
              ),
              SizedBox(
                height: 58,
                child: _pairs.isEmpty
                    ? const Align(
                        alignment: Alignment.centerLeft,
                        child: Text('Tap a point on the plan to add GCP 1.'),
                      )
                    : ListView(
                        scrollDirection: Axis.horizontal,
                        children: [
                          for (var index = 0; index < _pairs.length; index++)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: InputChip(
                                label: Text(
                                  'GCP ${index + 1}: '
                                  '${_pairs[index].target.latitude.toStringAsFixed(5)}, '
                                  '${_pairs[index].target.longitude.toStringAsFixed(5)}',
                                ),
                                onDeleted: () => setState(() {
                                  _pairs.removeAt(index);
                                  _error = null;
                                }),
                              ),
                            ),
                        ],
                      ),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 5),
                  child: Text(
                    _error!,
                    style: const TextStyle(color: Colors.redAccent),
                  ),
                ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton.icon(
                    onPressed: _pairs.length < 2 ? null : _apply,
                    icon: const Icon(Icons.add_to_photos),
                    label: const Text('Apply & Add to Map'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GeorefSourcePreview extends StatelessWidget {
  const _GeorefSourcePreview({
    required this.layer,
    required this.aspectRatio,
    required this.pairs,
    required this.transformationController,
    required this.viewerKey,
    required this.onTap,
  });

  final MapLayer layer;
  final double aspectRatio;
  final List<DxfControlPair> pairs;
  final TransformationController transformationController;
  final GlobalKey viewerKey;
  final ValueChanged<Offset> onTap;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) {
          final safeAspect = aspectRatio.isFinite && aspectRatio > 0
              ? aspectRatio
              : 1.0;
          var width = constraints.maxWidth;
          var height = width / safeAspect;
          if (height > constraints.maxHeight) {
            height = constraints.maxHeight;
            width = height * safeAspect;
          }
          return Center(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (details) {
                final renderObject =
                    viewerKey.currentContext?.findRenderObject();
                if (renderObject is! RenderBox || !renderObject.hasSize) return;
                final viewportPosition =
                    renderObject.globalToLocal(details.globalPosition);
                final scenePosition =
                    transformationController.toScene(viewportPosition);
                final left = (constraints.maxWidth - width) / 2;
                final top = (constraints.maxHeight - height) / 2;
                onTap(
                  Offset(
                    ((scenePosition.dx - left) / width)
                        .clamp(0.0, 1.0)
                        .toDouble(),
                    ((scenePosition.dy - top) / height)
                        .clamp(0.0, 1.0)
                        .toDouble(),
                  ),
                );
              },
              child: SizedBox(
                width: width,
                height: height,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (layer.isLocalDxf)
                      Stack(
                        fit: StackFit.expand,
                        children: [
                          CustomPaint(
                            painter: _DxfPreviewPainter(
                              layer.dxfSegmentIndex ??
                                  VectorSegmentIndex.fromPaths(
                                    layer.dxfSourceLines,
                                  ),
                              lines: layer.dxfSourceLines,
                              transformationController:
                                  transformationController,
                              viewerKey: viewerKey,
                            ),
                          ),
                          CustomPaint(
                            painter: _DxfTextPreviewPainter(
                              layer.dxfSourceLines,
                              layer.dxfSourceTexts,
                              textIndex: layer.dxfTextIndex ??
                                  SpatialBoundsIndex.fromPoints([
                                    for (final text in layer.dxfSourceTexts)
                                      [
                                        text.position.dx,
                                        text.position.dy,
                                      ],
                                  ]),
                              transformationController:
                                  transformationController,
                              viewerKey: viewerKey,
                            ),
                          ),
                        ],
                      )
                    else if (layer.image != null)
                      Image(
                        image: layer.image!,
                        fit: BoxFit.fill,
                        filterQuality: FilterQuality.none,
                        errorBuilder: (_, error, __) => Center(
                          child: Text('Could not display file: $error'),
                        ),
                      ),
                    CustomPaint(
                      painter: _GeorefPointPainter(
                        points: [
                          for (final pair in pairs)
                            _sourceNormalized(pair.source, layer, safeAspect),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );

  static Offset _sourceNormalized(
    Offset source,
    MapLayer layer,
    double aspectRatio,
  ) {
    if (!layer.isLocalDxf) {
      return Offset(source.dx / aspectRatio, -source.dy);
    }
    final bounds = _finiteOffsetBounds(
      layer.dxfSourceLines.expand((line) => line),
    );
    if (bounds == null) return const Offset(0.5, 0.5);
    return Offset(
      bounds.width == 0 ? 0.5 : (source.dx - bounds.left) / bounds.width,
      bounds.height == 0 ? 0.5 : (bounds.bottom - source.dy) / bounds.height,
    );
  }
}

Rect? _finiteOffsetBounds(Iterable<Offset> points) {
  var minX = double.infinity;
  var maxX = double.negativeInfinity;
  var minY = double.infinity;
  var maxY = double.negativeInfinity;
  for (final point in points) {
    if (!point.dx.isFinite || !point.dy.isFinite) continue;
    minX = math.min(minX, point.dx);
    maxX = math.max(maxX, point.dx);
    minY = math.min(minY, point.dy);
    maxY = math.max(maxY, point.dy);
  }
  if (!minX.isFinite || !maxX.isFinite || !minY.isFinite || !maxY.isFinite) {
    return null;
  }
  final bounds = Rect.fromLTRB(minX, minY, maxX, maxY);
  return bounds.width.isFinite && bounds.height.isFinite ? bounds : null;
}

Rect _previewVisibleRect(
  TransformationController controller,
  GlobalKey viewerKey,
  Size fallbackSize,
) {
  final renderObject = viewerKey.currentContext?.findRenderObject();
  if (renderObject is! RenderBox || !renderObject.hasSize) {
    return Offset.zero & fallbackSize;
  }
  final viewportSize = renderObject.size;
  final first = controller.toScene(Offset.zero);
  final second = controller.toScene(
    Offset(viewportSize.width, viewportSize.height),
  );
  if (!first.dx.isFinite ||
    !first.dy.isFinite ||
    !second.dx.isFinite ||
    !second.dy.isFinite) {
  return Offset.zero & fallbackSize;
  }
  return Rect.fromPoints(first, second);
}

Rect? _previewSourceRect(Rect visible, Size size, Rect sourceBounds) {
  if (!size.width.isFinite ||
      !size.height.isFinite ||
      size.width <= 0 ||
      size.height <= 0) {
    return null;
  }
  final rangeX = sourceBounds.width;
  final rangeY = sourceBounds.height;
  final firstX = sourceBounds.left + visible.left / size.width * rangeX;
  final secondX = sourceBounds.left + visible.right / size.width * rangeX;
  final firstY = sourceBounds.bottom - visible.top / size.height * rangeY;
  final secondY = sourceBounds.bottom - visible.bottom / size.height * rangeY;
  final result = Rect.fromLTRB(
    math.min(firstX, secondX),
    math.min(firstY, secondY),
    math.max(firstX, secondX),
    math.max(firstY, secondY),
  );
  return result.left.isFinite &&
          result.top.isFinite &&
          result.right.isFinite &&
          result.bottom.isFinite
      ? result
      : null;
}

class _DxfTextPreviewPainter extends CustomPainter {
  _DxfTextPreviewPainter(
    this.lines,
    this.texts, {
    required this.textIndex,
    required this.transformationController,
    required this.viewerKey,
  })  : _sourceBounds = _finiteOffsetBounds(lines.expand((line) => line)),
        super(repaint: transformationController);

  final List<List<Offset>> lines;
  final List<DxfText> texts;
  final SpatialBoundsIndex textIndex;
  final TransformationController transformationController;
  final GlobalKey viewerKey;
  final Rect? _sourceBounds;

  @override
  void paint(Canvas canvas, Size size) {
    if (lines.isEmpty || texts.isEmpty) return;
    final bounds = _sourceBounds;
    if (bounds == null) return;
    final rangeX = math.max(bounds.width, 1e-9).toDouble();
    final rangeY = math.max(bounds.height, 1e-9).toDouble();
    if (!rangeX.isFinite || !rangeY.isFinite) return;
    final visible = _previewVisibleRect(
      transformationController,
      viewerKey,
      size,
    );
    final scale = transformationController.value.getMaxScaleOnAxis();
    if (!scale.isFinite || scale < 3.5) return;
    final visibleSource = _previewSourceRect(visible, size, bounds);
    if (visibleSource == null) return;
    var count = 0;
    final visibleTextIds = textIndex.query(
      visibleSource.left,
      visibleSource.top,
      visibleSource.right,
      visibleSource.bottom,
    );
    for (final textId in visibleTextIds) {
      if (textId >= texts.length) continue;
      final text = texts[textId];
      if (!text.position.dx.isFinite || !text.position.dy.isFinite) continue;
      final position = Offset(
        (text.position.dx - bounds.left) / rangeX * size.width,
        (bounds.bottom - text.position.dy) / rangeY * size.height,
      );
      if (!visible.contains(position)) continue;
      final fontSize = (8 / scale).clamp(0.001, 8.0).toDouble();
      final painter = TextPainter(
        text: TextSpan(
          text: text.text,
          style: TextStyle(
            color: Colors.yellowAccent,
            fontSize: fontSize,
            fontWeight: FontWeight.w400,
            shadows: [
              Shadow(color: Colors.black, blurRadius: 2 / scale),
            ],
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '\u2026',
      )..layout(maxWidth: (120 / scale).clamp(0.1, 120.0).toDouble());
      painter.paint(canvas, position);
      if (++count >= 60) break;
    }
  }

  @override
  bool shouldRepaint(covariant _DxfTextPreviewPainter oldDelegate) =>
      !identical(oldDelegate.lines, lines) ||
      !identical(oldDelegate.texts, texts) ||
      !identical(oldDelegate.textIndex, textIndex) ||
      oldDelegate.transformationController != transformationController;
}

class _DxfPreviewPainter extends CustomPainter {
  _DxfPreviewPainter(
    this.segmentIndex, {
    required this.lines,
    required this.transformationController,
    required this.viewerKey,
  })  : _sourceBounds = _finiteOffsetBounds(lines.expand((line) => line)),
        super(repaint: transformationController);

  final VectorSegmentIndex segmentIndex;
  final List<List<Offset>> lines;
  final TransformationController transformationController;
  final GlobalKey viewerKey;
  final Rect? _sourceBounds;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = _sourceBounds;
    if (bounds == null) return;
    final rangeX = math.max(bounds.width, 1e-9).toDouble();
    final rangeY = math.max(bounds.height, 1e-9).toDouble();
    if (!rangeX.isFinite || !rangeY.isFinite) return;
    final scale = transformationController.value.getMaxScaleOnAxis();
    if (!scale.isFinite || scale <= 0) return;
    final visible = _previewVisibleRect(
      transformationController,
      viewerKey,
      size,
    );
    final visibleSource = _previewSourceRect(visible, size, bounds);
    if (visibleSource == null) return;
    final segmentIds = segmentIndex.spatialIndex.query(
      visibleSource.left,
      visibleSource.top,
      visibleSource.right,
      visibleSource.bottom,
    );
    final rawPoints = Float32List(segmentIds.length * 4);
    final standalonePoints = <Offset>[];
    var pointOffset = 0;
    for (final segmentId in segmentIds) {
      final sourceOffset = segmentId * 4;
      final x1 = segmentIndex.vertices[sourceOffset];
      final y1 = segmentIndex.vertices[sourceOffset + 1];
      final x2 = segmentIndex.vertices[sourceOffset + 2];
      final y2 = segmentIndex.vertices[sourceOffset + 3];
      final screenX1 = (x1 - bounds.left) / rangeX * size.width;
      final screenY1 = (bounds.bottom - y1) / rangeY * size.height;
      final screenX2 = (x2 - bounds.left) / rangeX * size.width;
      final screenY2 = (bounds.bottom - y2) / rangeY * size.height;
      if (!screenX1.isFinite ||
          !screenY1.isFinite ||
          !screenX2.isFinite ||
          !screenY2.isFinite) {
        continue;
      }
      if (x1 == x2 && y1 == y2) {
        standalonePoints.add(Offset(screenX1, screenY1));
        continue;
      }
      rawPoints[pointOffset++] = screenX1;
      rawPoints[pointOffset++] = screenY1;
      rawPoints[pointOffset++] = screenX2;
      rawPoints[pointOffset++] = screenY2;
    }
    final paint = Paint()
      ..color = Colors.cyanAccent
      ..strokeWidth = (1.1 / scale).clamp(0.001, 1.5).toDouble()
      ..style = PaintingStyle.stroke;
    if (pointOffset > 0) {
      canvas.drawRawPoints(
        ui.PointMode.lines,
        Float32List.sublistView(rawPoints, 0, pointOffset),
        paint,
      );
    }
    if (standalonePoints.isNotEmpty) {
      final dotPaint = Paint()..color = Colors.cyanAccent;
      final radius = (3.5 / scale).clamp(0.001, 4.0).toDouble();
      for (final point in standalonePoints) {
        canvas.drawCircle(point, radius, dotPaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DxfPreviewPainter oldDelegate) =>
      !identical(oldDelegate.segmentIndex, segmentIndex) ||
      !identical(oldDelegate.lines, lines) ||
      oldDelegate.transformationController != transformationController;
}

class _VectorLabelPainterCache {
  _VectorLabelPainterCache({this.maxEntries = 512});

  final int maxEntries;
  final LinkedHashMap<String, TextPainter> _entries =
      LinkedHashMap<String, TextPainter>();

  static const TextStyle _labelStyle = TextStyle(
    color: Colors.white,
    fontSize: 10.5,
    fontWeight: FontWeight.w600,
    shadows: [Shadow(color: Colors.black, blurRadius: 2.5)],
  );

  TextPainter getOrLayout(String text) {
    final hit = _entries.remove(text);
    if (hit != null) {
      _entries[text] = hit;
      return hit;
    }
    final painter = TextPainter(
      text: TextSpan(text: text, style: _labelStyle),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '\u2026',
    )..layout(maxWidth: 110.0);
    _entries[text] = painter;
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
    return painter;
  }
}

class _Float32ListBuilder {
  Float32List _data = Float32List(64);
  int _length = 0;

  void addPair(double x, double y) {
    if (_length + 2 > _data.length) {
      final grown = Float32List(_data.length * 2);
      grown.setRange(0, _length, _data);
      _data = grown;
    }
    _data[_length++] = x;
    _data[_length++] = y;
  }

  Float32List view() => Float32List.sublistView(_data, 0, _length);
}

class _CachedFillBatch {
  const _CachedFillBatch({required this.paint, required this.path});

  final Paint paint;
  final ui.Path path;
}

class _CachedStrokeBatch {
  const _CachedStrokeBatch({
    required this.paint,
    required this.strokeWidth,
    required this.path,
  });

  final Paint paint;
  final double strokeWidth;
  final ui.Path path;
}

class _CachedDotBatch {
  const _CachedDotBatch({
    required this.fillPaint,
    required this.borderPaint,
    required this.radius,
    required this.borderWidth,
    required this.rawPoints,
  });

  final Paint fillPaint;
  final Paint? borderPaint;
  final double radius;
  final double borderWidth;
  final Float32List rawPoints;
}

class _VectorRenderCache {
  bool valid = false;
  MapLayer? layer;
  VectorSegmentIndex? segmentIndex;
  SpatialBoundsIndex? polygonIndex;
  SpatialBoundsIndex? lineIndex;
  int lineCount = -1;
  int polygonCount = -1;
  int dotCount = -1;
  int segmentCount = -1;
  bool lowPowerMode = false;
  double opacity = 1.0;
  Size size = Size.zero;
  LatLng cacheCenter = const LatLng(0, 0);
  double cacheZoom = 0.0;
  double cacheRotation = 0.0;
  double cacheRefX = 0.0;
  double cacheRefY = 0.0;
  double cacheCenterMercYNorm = 0.0;
  bool useFastMercator = false;
  LatLngBounds? cachedBounds;
  List<_CachedFillBatch> fillBatches = const [];
  List<_CachedStrokeBatch> strokeBatches = const [];
  List<_CachedDotBatch> dotBatches = const [];

  void clear() {
    valid = false;
    layer = null;
    segmentIndex = null;
    polygonIndex = null;
    lineIndex = null;
    cachedBounds = null;
    fillBatches = const [];
    strokeBatches = const [];
    dotBatches = const [];
  }
}

class _GpuSpatialVectorLayer extends StatefulWidget {
  const _GpuSpatialVectorLayer({
    super.key,
    required this.layer,
    required this.lowPowerMode,
  });

  final MapLayer layer;
  final bool lowPowerMode;

  @override
  State<_GpuSpatialVectorLayer> createState() => _GpuSpatialVectorLayerState();
}

class _GpuSpatialVectorLayerState extends State<_GpuSpatialVectorLayer> {
  final _VectorRenderCache _cache = _VectorRenderCache();

  @override
  void didUpdateWidget(covariant _GpuSpatialVectorLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.layer, widget.layer)) {
      _cache.clear();
    }
  }

  @override
  void dispose() {
    _cache.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final camera = MapCamera.of(context);
    return RepaintBoundary(
      child: CustomPaint(
        size: Size.infinite,
        isComplex: true,
        willChange: true,
        painter: _GpuSpatialVectorPainter(
          camera: camera,
          layer: widget.layer,
          lowPowerMode: widget.lowPowerMode,
          cache: _cache,
        ),
      ),
    );
  }
}

class _GpuSpatialVectorPainter extends CustomPainter {
  _GpuSpatialVectorPainter({
    required this.camera,
    required this.layer,
    required this.lowPowerMode,
    required this.cache,
  })  : segmentIndex = layer.vectorSegmentIndex,
        polygonIndex = layer.polygonIndex,
        lineIndex = layer.lineIndex,
        labelIndex = layer.labelIndex,
        lines = layer.lines,
        polygons = layer.polygons,
        dots = layer.dots,
        textLabels = layer.textLabels,
        lineBboxes = layer.lineBboxes,
        polygonBboxes = layer.polygonBboxes,
        labelBboxes = layer.labelBboxes,
        lineCount = layer.lines.length,
        polygonCount = layer.polygons.length,
        dotCount = layer.dots.length,
        labelCount = layer.textLabels.length,
        opacity = layer.opacity.clamp(0.0, 1.0).toDouble();

  static final _VectorLabelPainterCache _labelCache =
      _VectorLabelPainterCache(maxEntries: 512);
  static final Paint _labelBgPaint = Paint()..color = const Color(0x6B000000);
  static const double _minLabelZoom = 17.5;
  static const int _maxLabelsPerFrame = 120;
  static const double _maxMercatorLat = 85.05112878;
  static const double _degToRad = math.pi / 180.0;
  static const double _fastCacheMaxZoom = 24.0;
  static const double _maxZoomDriftForCache = 0.25;

  final MapCamera camera;
  final MapLayer layer;
  final bool lowPowerMode;
  final _VectorRenderCache cache;
  final VectorSegmentIndex segmentIndex;
  final SpatialBoundsIndex polygonIndex;
  final SpatialBoundsIndex? lineIndex;
  final SpatialBoundsIndex labelIndex;
  final List<Polyline> lines;
  final List<Polygon> polygons;
  final List<CircleMarker> dots;
  final List<MapTextLabel> textLabels;
  final Float64List lineBboxes;
  final Float64List polygonBboxes;
  final Float64List labelBboxes;
  final int lineCount;
  final int polygonCount;
  final int dotCount;
  final int labelCount;
  final double opacity;

  static double _mercatorYNorm(double lat) {
    final safeLat = lat < -_maxMercatorLat
        ? -_maxMercatorLat
        : (lat > _maxMercatorLat ? _maxMercatorLat : lat);
    final s = math.sin(safeLat * _degToRad);
    return -math.log((1.0 + s) / (1.0 - s)) / (4.0 * math.pi);
  }

  static Color _applyOpacity(Color color, double layerOpacity) {
    if (layerOpacity >= 0.999) return color;
    return color.withOpacity((color.opacity * layerOpacity).clamp(0.0, 1.0));
  }

  bool _canReuseCache(LatLngBounds rawVisible, Size size, double zoom) {
    final cBounds = cache.cachedBounds;
    if (!cache.valid || cBounds == null) return false;
    if (!identical(cache.layer, layer) ||
        !identical(cache.segmentIndex, segmentIndex) ||
        !identical(cache.polygonIndex, polygonIndex) ||
        !identical(cache.lineIndex, lineIndex)) {
      return false;
    }
    if (cache.lineCount != lineCount ||
        cache.polygonCount != polygonCount ||
        cache.dotCount != dotCount ||
        cache.segmentCount != segmentIndex.segmentCount ||
        cache.lowPowerMode != lowPowerMode ||
        cache.opacity != opacity ||
        cache.size != size) {
      return false;
    }
    if (!cache.useFastMercator ||
        zoom > _fastCacheMaxZoom ||
        camera.rotation != 0.0 ||
        cache.cacheRotation != 0.0) {
      return false;
    }
    if ((zoom - cache.cacheZoom).abs() > _maxZoomDriftForCache) {
      return false;
    }
    return rawVisible.south >= cBounds.south &&
        rawVisible.north <= cBounds.north &&
        rawVisible.west >= cBounds.west &&
        rawVisible.east <= cBounds.east;
  }

  void _rebuildCache(LatLngBounds rawVisible, Size size, double zoom) {
    final bufferFraction =
        (segmentIndex.segmentCount > 40000 || zoom < 14.0) ? 0.15 : 0.22;
    final buffered = _bufferBounds(rawVisible, bufferFraction);
    if (buffered == null) {
      cache.clear();
      return;
    }
    final qSouth = buffered.south;
    final qNorth = buffered.north;
    final qWest = buffered.west;
    final qEast = buffered.east;

    final useFastMercator = zoom <= _fastCacheMaxZoom && camera.rotation == 0.0;
    final double worldSize =
        useFastMercator ? 256.0 * math.pow(2.0, zoom).toDouble() : 0.0;
    final double scale360 = worldSize / 360.0;
    final double cLon = camera.center.longitude;
    final double cLat = camera.center.latitude;
    double refX = 0.0;
    double refY = 0.0;
    double cMercYNorm = 0.0;
    // Cubic Taylor approximation around center latitude avoids sin/log per vertex.
    final bool useTaylorY =
        useFastMercator && cLat.abs() < 65.0 && (qNorth - qSouth) < 2.5;
    double a1 = 0.0;
    double a2 = 0.0;
    double a3 = 0.0;
    if (useFastMercator) {
      final ref = camera.latLngToScreenPoint(camera.center);
      refX = ref.x;
      refY = ref.y;
      cMercYNorm = _mercatorYNorm(cLat);
      if (useTaylorY) {
        final phi0 = cLat * _degToRad;
        final sec = 1.0 / math.cos(phi0);
        final tan = math.sin(phi0) * sec;
        final sc = -worldSize / (2.0 * math.pi);
        a1 = sc * sec * _degToRad;
        a2 = sc * (0.5 * sec * tan) * _degToRad * _degToRad;
        a3 = sc *
            (sec * (1.0 + 2.0 * tan * tan) / 6.0) *
            _degToRad *
            _degToRad *
            _degToRad;
      }
    }

    double toScreenX(double lon, double lat) {
      if (useFastMercator) return (lon - cLon) * scale360 + refX;
      return camera.latLngToScreenPoint(LatLng(lat, lon)).x;
    }

    double toScreenY(double lon, double lat) {
      if (useTaylorY) {
        final dLat = lat - cLat;
        return dLat * (a1 + dLat * (a2 + dLat * a3)) + refY;
      }
      if (useFastMercator) {
        return (_mercatorYNorm(lat) - cMercYNorm) * worldSize + refY;
      }
      return camera.latLngToScreenPoint(LatLng(lat, lon)).y;
    }

    final double minSegPx = zoom < 14.0
        ? (lowPowerMode ? 2.2 : 1.5)
        : zoom < 16.0
            ? (lowPowerMode ? 1.6 : 1.0)
            : zoom < 18.0
                ? (lowPowerMode ? 1.0 : 0.6)
                : 0.0;
    final double minSegPxSq = minSegPx * minSegPx;
    final double padX = size.width * bufferFraction + 16.0;
    final double padY = size.height * bufferFraction + 16.0;
    final double cullMinX = -padX;
    final double cullMaxX = size.width + padX;
    final double cullMinY = -padY;
    final double cullMaxY = size.height + padY;

    final fillBatchMap = <int, ui.Path>{};
    final strokeBatchMap =
        <(int, int), ({Color color, double strokeWidth, ui.Path path})>{};

    ui.Path getStrokePath(Color color, double strokeWidth) {
      final key = (color.value, (strokeWidth * 10).round());
      final existing = strokeBatchMap[key];
      if (existing != null) return existing.path;
      final path = ui.Path();
      strokeBatchMap[key] = (
        color: color,
        strokeWidth: strokeWidth,
        path: path,
      );
      return path;
    }

    void addRingToPath(ui.Path path, List<LatLng> ring, {required bool close}) {
      if (ring.length < 2) return;
      var started = false;
      var lastX = 0.0;
      var lastY = 0.0;
      final lastIndex = ring.length - 1;
      for (var i = 0; i < ring.length; i++) {
        final pt = ring[i];
        final lat = pt.latitude;
        final lon = pt.longitude;
        if (!lat.isFinite ||
            !lon.isFinite ||
            lat.abs() > 90 ||
            lon.abs() > 180) {
          continue;
        }
        final sx = toScreenX(lon, lat);
        final sy = toScreenY(lon, lat);
        if (!sx.isFinite || !sy.isFinite) continue;
        if (!started) {
          path.moveTo(sx, sy);
          lastX = sx;
          lastY = sy;
          started = true;
        } else {
          final dx = sx - lastX;
          final dy = sy - lastY;
          if (minSegPxSq > 0.0 &&
              i < lastIndex &&
              dx * dx + dy * dy < minSegPxSq) {
            continue;
          }
          path.lineTo(sx, sy);
          lastX = sx;
          lastY = sy;
        }
      }
      if (started && close) path.close();
    }

    if (polygonCount > 0) {
      final polygonIds = polygonIndex.query(qWest, qSouth, qEast, qNorth);
      final hasPolyBboxes = polygonBboxes.length == polygonCount * 4;
      final skipTinyPoly = zoom < 16.0;
      for (final polygonId in polygonIds) {
        if (polygonId < 0 || polygonId >= polygonCount) continue;
        if (hasPolyBboxes) {
          final base = polygonId * 4;
          final minLat = polygonBboxes[base];
          final maxLat = polygonBboxes[base + 1];
          final minLon = polygonBboxes[base + 2];
          final maxLon = polygonBboxes[base + 3];
          if (!minLat.isFinite ||
              maxLat < qSouth ||
              minLat > qNorth ||
              maxLon < qWest ||
              minLon > qEast) {
            continue;
          }
          if (skipTinyPoly) {
            final pxW = (toScreenX(maxLon, minLat) - toScreenX(minLon, minLat)).abs();
            final pxH = (toScreenY(minLon, maxLat) - toScreenY(minLon, minLat)).abs();
            if (pxW < 0.5 && pxH < 0.5) continue;
          }
        }
        final polygon = polygons[polygonId];
        if (polygon.points.length < 3) continue;
        final fillColor = polygon.color;
        if (fillColor != null && fillColor.opacity > 0) {
          final fillPath = fillBatchMap.putIfAbsent(
            fillColor.value,
            () => ui.Path()..fillType = PathFillType.evenOdd,
          );
          addRingToPath(fillPath, polygon.points, close: true);
          for (final hole in polygon.holePointsList ?? const <List<LatLng>>[]) {
            if (hole.length >= 3) addRingToPath(fillPath, hole, close: true);
          }
        }
        if (polygon.borderStrokeWidth > 0 && polygon.borderColor.opacity > 0) {
          final borderPath = getStrokePath(
            polygon.borderColor,
            polygon.borderStrokeWidth,
          );
          addRingToPath(borderPath, polygon.points, close: true);
          for (final hole in polygon.holePointsList ?? const <List<LatLng>>[]) {
            if (hole.length >= 3) addRingToPath(borderPath, hole, close: true);
          }
        }
      }
    }

    if (lineCount > 0) {
      final hasLineBboxes = lineBboxes.length == lineCount * 4;
      final skipTinyLine = zoom < 16.0;
      final Iterable<int> lineIds = lineIndex != null
          ? lineIndex!.query(qWest, qSouth, qEast, qNorth)
          : Iterable<int>.generate(lineCount);
      for (final id in lineIds) {
        if (id < 0 || id >= lineCount) continue;
        if (hasLineBboxes) {
          final base = id * 4;
          final minLat = lineBboxes[base];
          final maxLat = lineBboxes[base + 1];
          final minLon = lineBboxes[base + 2];
          final maxLon = lineBboxes[base + 3];
          if (!minLat.isFinite ||
              maxLat < qSouth ||
              minLat > qNorth ||
              maxLon < qWest ||
              minLon > qEast) {
            continue;
          }
          if (skipTinyLine) {
            final pxW = (toScreenX(maxLon, minLat) - toScreenX(minLon, minLat)).abs();
            final pxH = (toScreenY(minLon, maxLat) - toScreenY(minLon, minLat)).abs();
            if (pxW < 0.5 && pxH < 0.5) continue;
          }
        }
        final line = lines[id];
        if (line.points.length < 2 ||
            line.strokeWidth <= 0 ||
            line.color.opacity <= 0) {
          continue;
        }
        final path = getStrokePath(line.color, line.strokeWidth);
        addRingToPath(path, line.points, close: false);
      }
    } else if (polygonCount == 0 && segmentIndex.segmentCount > 0) {
      // Pre-indexed DXF / vector layer: merge visible segments into one ui.Path.
      final segmentIds = segmentIndex.spatialIndex.query(
        qWest,
        qSouth,
        qEast,
        qNorth,
      );
      final lodStride = segmentIds.length > 40000
          ? (zoom < 13.0
              ? 8
              : zoom < 15.0
                  ? 3
                  : 1)
          : 1;
      final batchPath = ui.Path();
      var hasSegments = false;
      var hasLast = false;
      var lastX = 0.0;
      var lastY = 0.0;
      final vertices = segmentIndex.vertices;
      for (var candidate = 0; candidate < segmentIds.length; candidate++) {
        if (lodStride > 1 && candidate % lodStride != 0) continue;
        final offset = segmentIds[candidate] * 4;
        if (offset + 3 >= vertices.length) continue;
        final x1 = vertices[offset];
        final y1 = vertices[offset + 1];
        final x2 = vertices[offset + 2];
        final y2 = vertices[offset + 3];
        if (!x1.isFinite || !y1.isFinite || !x2.isFinite || !y2.isFinite) {
          continue;
        }
        if (x1 == x2 && y1 == y2) continue;
        final segMinLon = x1 < x2 ? x1 : x2;
        final segMaxLon = x1 > x2 ? x1 : x2;
        final segMinLat = y1 < y2 ? y1 : y2;
        final segMaxLat = y1 > y2 ? y1 : y2;
        if (segMaxLat < qSouth ||
            segMinLat > qNorth ||
            segMaxLon < qWest ||
            segMinLon > qEast) {
          continue;
        }
        final sx1 = toScreenX(x1, y1);
        final sy1 = toScreenY(x1, y1);
        final sx2 = toScreenX(x2, y2);
        final sy2 = toScreenY(x2, y2);
        if (!sx1.isFinite || !sy1.isFinite || !sx2.isFinite || !sy2.isFinite) {
          continue;
        }
        if ((sx1 < cullMinX && sx2 < cullMinX) ||
            (sx1 > cullMaxX && sx2 > cullMaxX) ||
            (sy1 < cullMinY && sy2 < cullMinY) ||
            (sy1 > cullMaxY && sy2 > cullMaxY)) {
          continue;
        }
        if (minSegPxSq > 0.0) {
          final dx = sx2 - sx1;
          final dy = sy2 - sy1;
          if (dx * dx + dy * dy < minSegPxSq) continue;
        }
        if (hasLast &&
            (sx1 - lastX).abs() < 0.05 &&
            (sy1 - lastY).abs() < 0.05) {
          batchPath.lineTo(sx2, sy2);
        } else {
          batchPath.moveTo(sx1, sy1);
          batchPath.lineTo(sx2, sy2);
        }
        lastX = sx2;
        lastY = sy2;
        hasLast = true;
        hasSegments = true;
      }
      if (hasSegments) {
        final color = lines.isNotEmpty
            ? lines.first.color
            : polygons.isNotEmpty
                ? polygons.first.borderColor
                : Colors.cyanAccent;
        strokeBatchMap[(color.value, 12)] = (
          color: color,
          strokeWidth: 1.2,
          path: batchPath,
        );
      }
    }

    final dotBatches = <_CachedDotBatch>[];
    if (dotCount > 0) {
      final dotBatchMap = <(int, int, int, int),
          ({
            Color color,
            Color borderColor,
            double radius,
            double borderWidth,
            _Float32ListBuilder pts,
          })>{};
      for (var i = 0; i < dotCount; i++) {
        final dot = dots[i];
        if (dot.radius <= 0) continue;
        final lat = dot.point.latitude;
        final lon = dot.point.longitude;
        if (!lat.isFinite ||
            !lon.isFinite ||
            lat < qSouth ||
            lat > qNorth ||
            lon < qWest ||
            lon > qEast) {
          continue;
        }
        final sx = toScreenX(lon, lat);
        final sy = toScreenY(lon, lat);
        if (!sx.isFinite ||
            !sy.isFinite ||
            sx < cullMinX ||
            sx > cullMaxX ||
            sy < cullMinY ||
            sy > cullMaxY) {
          continue;
        }
        final bColor = dot.borderColor ?? Colors.transparent;
        final key = (
          dot.color.value,
          bColor.value,
          (dot.radius * 10).round(),
          (dot.borderStrokeWidth * 10).round(),
        );
        final batch = dotBatchMap.putIfAbsent(
          key,
          () => (
            color: dot.color,
            borderColor: bColor,
            radius: dot.radius,
            borderWidth: dot.borderStrokeWidth,
            pts: _Float32ListBuilder(),
          ),
        );
        batch.pts.addPair(sx, sy);
      }
      for (final batch in dotBatchMap.values) {
        final raw = batch.pts.view();
        final borderPaint = batch.borderWidth > 0 && batch.borderColor.opacity > 0
            ? (Paint()
              ..color = _applyOpacity(batch.borderColor, opacity)
              ..strokeWidth = (batch.radius + batch.borderWidth) * 2.0
              ..strokeCap = StrokeCap.round)
            : null;
        final fillPaint = Paint()
          ..color = _applyOpacity(batch.color, opacity)
          ..strokeWidth = batch.radius * 2.0
          ..strokeCap = StrokeCap.round;
        dotBatches.add(
          _CachedDotBatch(
            fillPaint: fillPaint,
            borderPaint: borderPaint,
            radius: batch.radius,
            borderWidth: batch.borderWidth,
            rawPoints: raw,
          ),
        );
      }
    }

    cache
      ..valid = true
      ..layer = layer
      ..segmentIndex = segmentIndex
      ..polygonIndex = polygonIndex
      ..lineIndex = lineIndex
      ..lineCount = lineCount
      ..polygonCount = polygonCount
      ..dotCount = dotCount
      ..segmentCount = segmentIndex.segmentCount
      ..lowPowerMode = lowPowerMode
      ..opacity = opacity
      ..size = size
      ..cacheCenter = camera.center
      ..cacheZoom = zoom
      ..cacheRotation = camera.rotation
      ..cacheRefX = refX
      ..cacheRefY = refY
      ..cacheCenterMercYNorm = cMercYNorm
      ..useFastMercator = useFastMercator
      ..cachedBounds = buffered
      ..fillBatches = [
        for (final entry in fillBatchMap.entries)
          _CachedFillBatch(
            paint: Paint()
              ..color = _applyOpacity(Color(entry.key), opacity)
              ..isAntiAlias = !lowPowerMode
              ..style = PaintingStyle.fill,
            path: entry.value,
          ),
      ]
      ..strokeBatches = [
        for (final batch in strokeBatchMap.values)
          _CachedStrokeBatch(
            paint: Paint()
              ..color = _applyOpacity(batch.color, opacity)
              ..strokeWidth = batch.strokeWidth
              ..strokeJoin = StrokeJoin.round
              ..strokeCap = StrokeCap.round
              ..isAntiAlias = !lowPowerMode
              ..style = PaintingStyle.stroke,
            strokeWidth: batch.strokeWidth,
            path: batch.path,
          ),
      ]
      ..dotBatches = dotBatches;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (opacity <= 0.0 || size.isEmpty) return;
    final rawVisible = camera.visibleBounds;
    final zoom = camera.zoom;
    if (!rawVisible.north.isFinite ||
        !rawVisible.south.isFinite ||
        !rawVisible.east.isFinite ||
        !rawVisible.west.isFinite) {
      return;
    }

    if (!_canReuseCache(rawVisible, size, zoom)) {
      _rebuildCache(rawVisible, size, zoom);
    }

    if (cache.valid &&
        (cache.fillBatches.isNotEmpty ||
            cache.strokeBatches.isNotEmpty ||
            cache.dotBatches.isNotEmpty)) {
      final hasTransform = cache.useFastMercator &&
          (zoom != cache.cacheZoom ||
              camera.center != cache.cacheCenter);
      double invScale = 1.0;
      if (hasTransform) {
        final s = math.pow(2.0, zoom - cache.cacheZoom).toDouble();
        invScale = 1.0 / s;
        final worldSize = 256.0 * math.pow(2.0, zoom).toDouble();
        final ref = camera.latLngToScreenPoint(camera.center);
        final centerMercYNorm = _mercatorYNorm(camera.center.latitude);
        final tx = ref.x -
            s * cache.cacheRefX +
            (cache.cacheCenter.longitude - camera.center.longitude) *
                (worldSize / 360.0);
        final ty = ref.y -
            s * cache.cacheRefY +
            (cache.cacheCenterMercYNorm - centerMercYNorm) * worldSize;
        canvas.save();
        canvas.translate(tx, ty);
        if (s != 1.0) canvas.scale(s, s);
      }

      for (final batch in cache.fillBatches) {
        canvas.drawPath(batch.path, batch.paint);
      }
      for (final batch in cache.strokeBatches) {
        batch.paint.strokeWidth = batch.strokeWidth * invScale;
        canvas.drawPath(batch.path, batch.paint);
      }
      for (final batch in cache.dotBatches) {
        if (batch.borderPaint != null) {
          batch.borderPaint!.strokeWidth =
              (batch.radius + batch.borderWidth) * 2.0 * invScale;
          canvas.drawRawPoints(
            ui.PointMode.points,
            batch.rawPoints,
            batch.borderPaint!,
          );
        }
        batch.fillPaint.strokeWidth = batch.radius * 2.0 * invScale;
        canvas.drawRawPoints(
          ui.PointMode.points,
          batch.rawPoints,
          batch.fillPaint,
        );
      }

      if (hasTransform) {
        canvas.restore();
      }
    }

    // LOD-culled plot numbers / text labels with bounded LRU TextPainter cache.
    if (labelCount > 0 &&
        zoom >= _minLabelZoom &&
        !(layer.isLocalDxf && !layer.dxfGeoreferenced)) {
      final vSouth = rawVisible.south;
      final vNorth = rawVisible.north;
      final vWest = rawVisible.west;
      final vEast = rawVisible.east;
      final useFastMercator = zoom <= _fastCacheMaxZoom && camera.rotation == 0.0;
      final double worldSize =
          useFastMercator ? 256.0 * math.pow(2.0, zoom).toDouble() : 0.0;
      final double scale360 = worldSize / 360.0;
      final double cLon = camera.center.longitude;
      double refX = 0.0;
      double refY = 0.0;
      double cMercYNorm = 0.0;
      if (useFastMercator) {
        final ref = camera.latLngToScreenPoint(camera.center);
        refX = ref.x;
        refY = ref.y;
        cMercYNorm = _mercatorYNorm(camera.center.latitude);
      }
      double labelToScreenX(double lon, double lat) {
        if (useFastMercator) return (lon - cLon) * scale360 + refX;
        return camera.latLngToScreenPoint(LatLng(lat, lon)).x;
      }

      double labelToScreenY(double lon, double lat) {
        if (useFastMercator) {
          return (_mercatorYNorm(lat) - cMercYNorm) * worldSize + refY;
        }
        return camera.latLngToScreenPoint(LatLng(lat, lon)).y;
      }

      final hasLabelBboxes = labelBboxes.length == labelCount * 4;
      final labelIds = labelIndex.query(vWest, vSouth, vEast, vNorth);
      final needOpacityLayer = opacity < 0.99;
      if (needOpacityLayer) {
        canvas.saveLayer(
          Offset.zero & size,
          Paint()..color = Color.fromRGBO(255, 255, 255, opacity),
        );
      }
      final double minX = -48.0;
      final double maxX = size.width + 48.0;
      final double minY = -24.0;
      final double maxY = size.height + 24.0;
      var drawn = 0;
      for (final labelId in labelIds) {
        if (labelId < 0 || labelId >= labelCount) continue;
        if (hasLabelBboxes) {
          final base = labelId * 4;
          final minLat = labelBboxes[base];
          final maxLat = labelBboxes[base + 1];
          final minLon = labelBboxes[base + 2];
          final maxLon = labelBboxes[base + 3];
          if (!minLat.isFinite ||
              maxLat < vSouth ||
              minLat > vNorth ||
              maxLon < vWest ||
              minLon > vEast) {
            continue;
          }
        }
        final label = textLabels[labelId];
        final text = label.text;
        if (text.isEmpty) continue;
        final sx = labelToScreenX(label.point.longitude, label.point.latitude);
        final sy = labelToScreenY(label.point.longitude, label.point.latitude);
        if (!sx.isFinite ||
            !sy.isFinite ||
            sx < minX ||
            sx > maxX ||
            sy < minY ||
            sy > maxY) {
          continue;
        }
        final tp = _labelCache.getOrLayout(text);
        final dx = sx - tp.width * 0.5;
        final dy = sy - tp.height * 0.5;
        canvas.drawRect(
          Rect.fromLTWH(dx - 2.0, dy - 1.0, tp.width + 4.0, tp.height + 2.0),
          _labelBgPaint,
        );
        tp.paint(canvas, Offset(dx, dy));
        if (++drawn >= _maxLabelsPerFrame) break;
      }
      if (needOpacityLayer) {
        canvas.restore();
      }
    }
  }

  @override
  bool shouldRepaint(covariant _GpuSpatialVectorPainter oldDelegate) =>
      oldDelegate.camera != camera ||
      oldDelegate.lowPowerMode != lowPowerMode ||
      oldDelegate.opacity != opacity ||
      !identical(oldDelegate.layer, layer) ||
      !identical(oldDelegate.segmentIndex, segmentIndex) ||
      !identical(oldDelegate.polygonIndex, polygonIndex) ||
      !identical(oldDelegate.lineIndex, lineIndex) ||
      !identical(oldDelegate.labelIndex, labelIndex) ||
      oldDelegate.lineCount != lineCount ||
      oldDelegate.polygonCount != polygonCount ||
      oldDelegate.dotCount != dotCount ||
      oldDelegate.labelCount != labelCount;
}

class _GeorefPointPainter extends CustomPainter {
  const _GeorefPointPainter({required this.points});
  final List<Offset> points;

  @override
  void paint(Canvas canvas, Size size) {
    for (var index = 0; index < points.length; index++) {
      final center = Offset(
        points[index].dx * size.width,
        points[index].dy * size.height,
      );
      canvas.drawCircle(
        center,
        9,
        Paint()
          ..color = Colors.redAccent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
      final text = TextPainter(
        text: TextSpan(
          text: '${index + 1}',
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.bold,
            shadows: [Shadow(color: Colors.black, blurRadius: 3)],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      text.paint(canvas, center + const Offset(8, -8));
    }
  }

  @override
  bool shouldRepaint(covariant _GeorefPointPainter oldDelegate) =>
      !listEquals(oldDelegate.points, points);
}

class _GeorefSnapIndicatorPainter extends CustomPainter {
  const _GeorefSnapIndicatorPainter({
    required this.normalized,
    required this.aspectRatio,
    required this.transformationController,
    required this.viewerKey,
  }) : super(repaint: transformationController);

  final Offset normalized;
  final double aspectRatio;
  final TransformationController transformationController;
  final GlobalKey viewerKey;

  @override
  void paint(Canvas canvas, Size size) {
    final renderObject = viewerKey.currentContext?.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) return;
    var childWidth = renderObject.size.width;
    var childHeight = childWidth / aspectRatio;
    if (childHeight > renderObject.size.height) {
      childHeight = renderObject.size.height;
      childWidth = childHeight * aspectRatio;
    }
    final sceneX =
        (renderObject.size.width - childWidth) / 2 + normalized.dx * childWidth;
    final sceneY = (renderObject.size.height - childHeight) / 2 +
        normalized.dy * childHeight;
    final matrix = transformationController.value.storage;
    final center = Offset(
      matrix[0] * sceneX + matrix[4] * sceneY + matrix[12],
      matrix[1] * sceneX + matrix[5] * sceneY + matrix[13],
    );
    final radius = (8 + math.log(matrix[0].abs().clamp(1.0, 10000.0)) * 1.5)
        .clamp(8.0, 16.0)
        .toDouble();
    final ringPaint = Paint()
      ..color = Colors.yellowAccent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawCircle(center, radius, ringPaint);
    canvas.drawCircle(
      center,
      2.5,
      Paint()..color = Colors.yellowAccent,
    );
  }

  @override
  bool shouldRepaint(covariant _GeorefSnapIndicatorPainter oldDelegate) =>
      oldDelegate.normalized != normalized ||
      oldDelegate.aspectRatio != aspectRatio ||
      oldDelegate.transformationController != transformationController;
}

class _SatellitePointPicker extends StatefulWidget {
  const _SatellitePointPicker({
    required this.initialCenter,
    required this.rover,
    required this.savedPoints,
    this.savedNames = const [],
    required this.snapCorners,
    required this.sourceSegmentIndex,
    this.overlayLayer,
    this.controlPairs = const [],
    this.sourceAspect = 1.0,
  });

  final LatLng initialCenter;
  final LatLng? rover;
  final List<LatLng> savedPoints;
  final List<String> savedNames;
  final bool snapCorners;
  final VectorSegmentIndex? sourceSegmentIndex;
  final MapLayer? overlayLayer;
  final List<DxfControlPair> controlPairs;
  final double sourceAspect;

  @override
  State<_SatellitePointPicker> createState() => _SatellitePointPickerState();
}

class _SatellitePointPickerState extends State<_SatellitePointPicker> {
  final MapController _mapController = MapController();
  LatLng? _selectedPoint;
  MapCamera? _camera;
  late LatLng _center = widget.initialCenter;
  double _zoom = 17;
  String? _snapLabel;
  late bool _snapCorners = widget.snapCorners;
  bool _rotateOverlayMode = false;
  double _overlayRotationRad = 0.0;
  double _rotationStartRad = 0.0;

  static const double _maxZoom = 1000;

  late final _SimilarityFit? _baseOverlayFit =
      _fitSimilarityTransform(widget.controlPairs);

  double _metersPerPixel(double lat, double zoom) {
    final safeZoom = zoom.clamp(0.0, 40.0).toDouble();
    return 156543.03392 *
        math.cos(lat * math.pi / 180).abs() /
        math.pow(2, safeZoom);
  }

  void _moveZoom(double delta) {
    final target = (_zoom + delta).clamp(0.0, _maxZoom).toDouble();
    _mapController.move(_center, target);
    setState(() => _zoom = target);
  }

  void _setZoom(double target) {
    final safeTarget = target.clamp(0.0, _maxZoom).toDouble();
    _mapController.move(_center, safeTarget);
    setState(() => _zoom = safeTarget);
  }

  ({LatLng point, String? label}) _snapPoint(
    TapPosition tapPosition,
    LatLng point,
  ) {
    final camera = _camera;
    final tapPoint = tapPosition.relative;
    if (camera == null || tapPoint == null) {
      return (point: point, label: null);
    }
    var closestPoint = point;
    String? closestLabel;
    var closestPixels = 24.0;
    void consider(
      LatLng candidate,
      String label, {
      bool allowBeyondPixelRadius = false,
    }) {
      final screen = camera.latLngToScreenPoint(candidate);
      final dx = screen.x - tapPoint.dx;
      final dy = screen.y - tapPoint.dy;
      final pixels = math.sqrt(dx * dx + dy * dy);
      if (pixels <= closestPixels ||
          (allowBeyondPixelRadius && closestLabel == null)) {
        closestPixels = pixels;
        closestPoint = candidate;
        closestLabel = label;
      }
    }

    final segmentIndex = _snapCorners ? widget.sourceSegmentIndex : null;
    if (segmentIndex != null) {
      // Query the prebuilt spatial grid so large plans are not scanned per tap.
      final metersPerPixel = _metersPerPixel(point.latitude, camera.zoom);
      if (metersPerPixel.isFinite && metersPerPixel > 0) {
        final radiusMeters = 24 * metersPerPixel;
        final latitudeDelta = radiusMeters / 111320;
        final longitudeScale =
            111320 * math.cos(point.latitude * math.pi / 180).abs();
        final longitudeDelta = longitudeScale > 1e-6
            ? radiusMeters / longitudeScale
            : 180.0;
        final segmentIds = segmentIndex.spatialIndex.query(
          point.longitude - longitudeDelta,
          point.latitude - latitudeDelta,
          point.longitude + longitudeDelta,
          point.latitude + latitudeDelta,
        );
        for (final segmentId in segmentIds) {
          final offset = segmentId * 4;
          if (offset + 3 >= segmentIndex.vertices.length) continue;
          consider(
            LatLng(
              segmentIndex.vertices[offset + 1],
              segmentIndex.vertices[offset],
            ),
            'CORNER',
          );
          consider(
            LatLng(
              segmentIndex.vertices[offset + 3],
              segmentIndex.vertices[offset + 2],
            ),
            'CORNER',
          );
        }
      }
    }
    if (_snapCorners) {
      for (var index = 0; index < widget.savedPoints.length; index++) {
        final saved = widget.savedPoints[index];
        final distance = SurveyUnits.haversineMeters(
          point.latitude,
          point.longitude,
          saved.latitude,
          saved.longitude,
        );
        if (distance <= 8) {
          final label = index < widget.savedNames.length &&
                  widget.savedNames[index].trim().isNotEmpty
              ? widget.savedNames[index].trim()
              : 'P${index + 1}';
          consider(
            saved,
            label,
            allowBeyondPixelRadius: true,
          );
        }
      }
      final rover = widget.rover;
      if (rover != null &&
          SurveyUnits.haversineMeters(
                point.latitude,
                point.longitude,
                rover.latitude,
                rover.longitude,
              ) <=
              5) {
        consider(rover, 'ROVER', allowBeyondPixelRadius: true);
      }
    }
    return (point: closestPoint, label: closestLabel);
  }

  Widget _scaleBar() {
    if (_zoom > 40) {
      return Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: Colors.black87,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              '0.05 m',
              style: TextStyle(color: Colors.white, fontSize: 11),
            ),
            Container(width: 64, height: 3, color: Colors.white),
          ],
        ),
      );
    }
    final metersPerPixel = _metersPerPixel(_center.latitude, _zoom);
    if (!metersPerPixel.isFinite || metersPerPixel <= 0) {
      return const SizedBox.shrink();
    }
    const steps = <double>[
      0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 20, 50, 100, 200, 500, 1000,
      2000, 5000, 10000, 25000, 50000, 100000,
    ];
    var chosen = steps.first;
    var width = (steps.first / metersPerPixel).clamp(12.0, 120.0).toDouble();
    var found = false;
    for (final step in steps) {
      final pixels = step / metersPerPixel;
      if (pixels >= 48 && pixels <= 120) {
        chosen = step;
        width = pixels;
        found = true;
        break;
      }
    }
    if (!found && steps.last / metersPerPixel < 48) {
      chosen = steps.last;
      width = (chosen / metersPerPixel).clamp(12.0, 120.0).toDouble();
    }
    final label = chosen >= 1000
        ? '${(chosen / 1000).toStringAsFixed(chosen % 1000 == 0 ? 0 : 1)} km'
        : '${chosen.toStringAsFixed(chosen < 1 ? 2 : 0)} m';
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.black87,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: const TextStyle(color: Colors.white, fontSize: 11)),
          Container(
            width: width.clamp(12, 120).toDouble(),
            height: 3,
            color: Colors.white,
          ),
        ],
      ),
    );
  }

  List<Widget> _buildAlignedOverlayLayers() {
    final layer = widget.overlayLayer;
    final fit = _baseOverlayFit;
    if (layer == null || fit == null) return const [];
    if (layer.isLocalDxf && layer.dxfSourceLines.isNotEmpty) {
      return [
        PolylineLayer(
          polylines: [
            for (final line in layer.dxfSourceLines)
              if (line.length > 1)
                Polyline(
                  points: [
                    for (final pt in line)
                      fit.transform(pt, extraRotationRad: _overlayRotationRad),
                  ],
                  color: Colors.yellowAccent.withOpacity(0.8),
                  strokeWidth: 1.5,
                ),
          ],
        ),
      ];
    }
    if (layer.image != null) {
      final topLeft = fit.transform(
        const Offset(0, 0),
        extraRotationRad: _overlayRotationRad,
      );
      final bottomLeft = fit.transform(
        const Offset(0, -1),
        extraRotationRad: _overlayRotationRad,
      );
      final bottomRight = fit.transform(
        Offset(widget.sourceAspect, -1),
        extraRotationRad: _overlayRotationRad,
      );
      return [
        OverlayImageLayer(
          overlayImages: [
            RotatedOverlayImage(
              topLeftCorner: topLeft,
              bottomLeftCorner: bottomLeft,
              bottomRightCorner: bottomRight,
              imageProvider: layer.image!,
              opacity: 0.55,
              gaplessPlayback: true,
              filterQuality: FilterQuality.medium,
            ),
          ],
        ),
      ];
    }
    return const [];
  }

  @override
  Widget build(BuildContext context) {
    final utm = toUtm(_center.latitude, _center.longitude, 45);
    final hasOverlay = widget.overlayLayer != null && _baseOverlayFit != null;
    final rotDeg = _overlayRotationRad * 180.0 / math.pi;
    return Scaffold(
      backgroundColor: const Color(0xFF0E131B),
      appBar: AppBar(
        title: const Text('Satellite Point Picker'),
        actions: [
          IconButton(
            tooltip: 'Center on rover',
            onPressed: widget.rover == null
                ? null
                : () {
                    _mapController.move(widget.rover!, _zoom);
                    setState(() => _center = widget.rover!);
                  },
            icon: const Icon(Icons.my_location),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: _selectedPoint == null
                ? null
                : () => Navigator.pop(context, _selectedPoint),
            child: const Text('Use point'),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: Stack(
        children: [
          FlutterMap(
            mapController: _mapController,
            options: MapOptions(
              initialCenter: widget.initialCenter,
              initialZoom: 17,
              minZoom: 0,
              maxZoom: _maxZoom,
              interactionOptions: const InteractionOptions(
                flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
              ),
              onPositionChanged: (camera, _) => setState(() {
                _camera = camera;
                _center = camera.center;
                _zoom = camera.zoom;
              }),
              onTap: (tap, point) {
                final snapped = _snapPoint(tap, point);
                setState(() {
                  _selectedPoint = snapped.point;
                  _snapLabel = snapped.label;
                });
              },
            ),
            children: [
              TileLayer(
                urlTemplate:
                    'https://mt1.google.com/vt/lyrs=y&x={x}&y={y}&z={z}',
                userAgentPackageName: 'com.mfplus.survey',
                maxNativeZoom: 20,
                maxZoom: _maxZoom,
                tileProvider: NetworkTileProvider(),
              ),
              ..._buildAlignedOverlayLayers(),
              if (_selectedPoint != null)
                MarkerLayer(
                  markers: [
                    Marker(
                      point: _selectedPoint!,
                      width: 108,
                      height: 48,
                      child: _SnapMarker(label: _snapLabel ?? 'Selected'),
                    ),
                  ],
                ),
            ],
          ),
          if (hasOverlay && _rotateOverlayMode)
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onScaleStart: (_) => _rotationStartRad = _overlayRotationRad,
                onScaleUpdate: (details) => setState(() {
                  _overlayRotationRad = _rotationStartRad + details.rotation;
                }),
                child: const SizedBox.expand(),
              ),
            ),
          const IgnorePointer(
            child: Center(
              child: CustomPaint(
                size: Size(40, 40),
                painter: _CenterCrosshairPainter(),
              ),
            ),
          ),
          Positioned(
            top: 10,
            left: 10,
            right: 10,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.black87,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'Zoom: ${_zoom.toStringAsFixed(1)}  ·  '
                    '${_center.latitude.toStringAsFixed(7)}, '
                    '${_center.longitude.toStringAsFixed(7)}  ·  '
                    'UTM 45N E ${utm.dx.toStringAsFixed(2)} N ${utm.dy.toStringAsFixed(2)}',
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    FilterChip(
                      selected: _snapCorners,
                      visualDensity: VisualDensity.compact,
                      backgroundColor: Colors.black87,
                      selectedColor: Colors.amber.withOpacity(0.28),
                      avatar: Icon(
                        Icons.attractions,
                        size: 16,
                        color:
                            _snapCorners ? Colors.amberAccent : Colors.white60,
                      ),
                      label: Text(
                        'Snap to corners (चुंबक) ${_snapCorners ? 'ON' : 'OFF'}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                        ),
                      ),
                      onSelected: (value) =>
                          setState(() => _snapCorners = value),
                    ),
                    if (hasOverlay)
                      FilterChip(
                        selected: _rotateOverlayMode,
                        visualDensity: VisualDensity.compact,
                        backgroundColor: Colors.black87,
                        selectedColor: Colors.cyan.withOpacity(0.28),
                        avatar: Icon(
                          Icons.rotate_right,
                          size: 16,
                          color: _rotateOverlayMode
                              ? Colors.cyanAccent
                              : Colors.white60,
                        ),
                        label: Text(
                          _rotateOverlayMode
                              ? 'Rotate Overlay (${rotDeg.toStringAsFixed(1)}°)'
                              : 'Rotate Overlay',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                          ),
                        ),
                        onSelected: (value) =>
                            setState(() => _rotateOverlayMode = value),
                      ),
                    if (hasOverlay && _overlayRotationRad.abs() > 1e-4)
                      ActionChip(
                        visualDensity: VisualDensity.compact,
                        backgroundColor: Colors.black87,
                        label: const Text(
                          'Reset 0°',
                          style: TextStyle(color: Colors.white, fontSize: 11),
                        ),
                        onPressed: () =>
                            setState(() => _overlayRotationRad = 0.0),
                      ),
                  ],
                ),
              ],
            ),
          ),
          Positioned(
            left: 10,
            bottom: 56,
            child: _scaleBar(),
          ),
          Positioned(
            right: 10,
            bottom: 56,
            child: Column(
              children: [
                _PickerZoomButton(
                  icon: Icons.add,
                  onTap: () => _moveZoom(1),
                ),
                _PickerZoomButton(
                  icon: Icons.remove,
                  onTap: () => _moveZoom(-1),
                ),
              ],
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 8,
            child: Center(
              child: Material(
                color: Colors.black87,
                borderRadius: BorderRadius.circular(24),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Wrap(
                    spacing: 2,
                    children: [
                      for (final preset in const [1, 10, 100, 500, 1000])
                        TextButton(
                          onPressed: () => _setZoom(preset.toDouble()),
                          child: Text('${preset}×'),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SnapMarker extends StatelessWidget {
  const _SnapMarker({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.black87,
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              label,
              style: const TextStyle(color: Colors.white, fontSize: 10),
            ),
          ),
          if (label == 'CORNER')
            Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: Colors.yellowAccent, width: 2),
              ),
              child: Center(
                child: Container(
                  width: 5,
                  height: 5,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.yellowAccent,
                  ),
                ),
              ),
            )
          else
            const Icon(Icons.add_location, color: Colors.redAccent, size: 30),
        ],
      );
}

class _PickerZoomButton extends StatelessWidget {
  const _PickerZoomButton({
    required this.icon,
    required this.onTap,
    this.onDoubleTap,
  });

  final IconData icon;
  final VoidCallback onTap;
  final VoidCallback? onDoubleTap;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Material(
          color: Colors.black87,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            onDoubleTap: onDoubleTap,
            child: SizedBox(
              width: 44,
              height: 44,
              child: Icon(icon, color: Colors.white),
            ),
          ),
        ),
      );
}

class _CenterCrosshairPainter extends CustomPainter {
  const _CenterCrosshairPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final paint = Paint()
      ..color = Colors.yellowAccent
      ..strokeWidth = 1.5;
    canvas.drawLine(Offset(center.dx - 18, center.dy), Offset(center.dx + 18, center.dy), paint);
    canvas.drawLine(Offset(center.dx, center.dy - 18), Offset(center.dx, center.dy + 18), paint);
    canvas.drawCircle(center, 4, paint..style = PaintingStyle.stroke);
  }

  @override
  bool shouldRepaint(covariant _CenterCrosshairPainter oldDelegate) => false;
}

// ---------------------------------------------------------------------------
// MapPage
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
  static const double _maxMapZoom = 1000.0;
  static const double _minMapZoom = 0.0;

  final MapController _map = MapController();
  bool _ready = false;

  // Safe cached camera state (never read _map.camera before _ready or in build)
  double _currentZoom = 18.0;
  double _currentRotation = 0.0;
  LatLng _currentCenter = const LatLng(25.99, 86.46);
  late final ValueNotifier<({LatLng center, double zoom, double rotation})>
      _cameraHudNotifier;

  bool _followGps = true;
  bool _menuExpanded = false;
  bool _snapEnabled = false;
  bool _addingPoint = false;
  bool _pickingMovePoint = false;
  bool _pickingDeletePoint = false;
  bool _rubberRecordedPointsOnly = false;
  bool _rubberFileSnap = false; // tap snaps to uploaded-file vertices
  bool _rubberAuto = false; // live nearest-5 uploaded-file points
  LatLng? _rubberSnapIndicator;
  List<LatLng>? _fileVertexCache;
  List<LatLng> _plotRing = const [];
  double _plotSqM = 0.0;
  String? _drawingFeatureName;
  String _drawingFeatureRemarks = '';
  bool _drawingFeatureIsPolygon = false;
  LatLng? _searchHighlight;
  Timer? _searchHighlightTimer;

  late String _tool; // 'rubber', 'dist', 'area', 'stakeout'
  int? _stakeIdx;
  LatLng? _cogoTarget;
  String? _cogoLabel;
  DateTime _lastStakeBeep = DateTime.fromMillisecondsSinceEpoch(0);

  final List<LatLng> _measurePts = [];
  int? _movingPointIdx;
  LatLng? _georefCorner1;
  MapLayer? _activeDxfGeoref;
  Offset? _pendingDxfSource;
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
    _cameraHudNotifier = ValueNotifier<
        ({LatLng center, double zoom, double rotation})>((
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
      final requestedRubber = widget.initialTool == 'rubber' &&
          widget.toolNonce != oldWidget.toolNonce;
      _tool = requestedRubber ? '' : widget.initialTool;
      _stakeIdx = widget.initialStakeoutIndex;
      _cogoTarget = widget.customStakeoutTarget;
      _cogoLabel = widget.customStakeoutLabel;
      _movingPointIdx = null;
      _pickingMovePoint = false;
      _pickingDeletePoint = false;
      _addingPoint = false;
      _rubberSnapIndicator = null;
      if (_tool == 'area' || _tool == 'dist') {
        _measurePts.clear();
      }
      if (requestedRubber) {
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

    if (widget.projectLocked &&
        (_movingPointIdx != null ||
            _pickingMovePoint ||
            _pickingDeletePoint ||
            _addingPoint)) {
      _movingPointIdx = null;
      _pickingMovePoint = false;
      _pickingDeletePoint = false;
      _addingPoint = false;
    }

    // Stakeout proximity sound cue
    final rover = _roverLatLng;
    final target = _stakeTarget;
    if (_tool == 'stakeout' && rover != null && target != null) {
      final distM = SurveyUnits.haversineMeters(
        rover.latitude,
        rover.longitude,
        target.latitude,
        target.longitude,
      );
      if (distM <= 0.15) {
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

  void _notifyCameraHud() {
    _cameraHudNotifier.value = (
      center: _currentCenter,
      zoom: _currentZoom,
      rotation: _currentRotation,
    );
  }

  @override
  void dispose() {
    _searchHighlightTimer?.cancel();
    _cameraHudNotifier.dispose();
    widget.layers.removeListener(_onLayersUpdated);
    super.dispose();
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

  void _fitBoundsSafe(LatLngBounds bounds) {
    if (!_ready) return;
    final dLat = (bounds.north - bounds.south).abs();
    final dLon = (bounds.east - bounds.west).abs();
    _followGps = false;
    if (dLat < 1e-7 && dLon < 1e-7) {
      _map.move(bounds.center, 19.0);
      _currentCenter = bounds.center;
      _currentZoom = 19.0;
      _notifyCameraHud();
      _safeSetState(() {});
      return;
    }
    _map.fitCamera(
      CameraFit.bounds(
        bounds: bounds,
        padding: const EdgeInsets.all(40),
        maxZoom: 24.0,
      ),
    );
  }

  void _onLayersUpdated() {
    _fileVertexCache = null;
    if (_activeDxfGeoref != null &&
        !widget.layers.layers.contains(_activeDxfGeoref)) {
      _activeDxfGeoref = null;
      _pendingDxfSource = null;
    }
    if (widget.layers.pendingGeoref == null && _georefCorner1 != null) {
      _georefCorner1 = null;
    }
    if (_ready &&
        widget.layers.focus != null &&
        widget.layers.focusNonce != _lastFocusNonce) {
      _lastFocusNonce = widget.layers.focusNonce;
      final bounds = widget.layers.focus!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_ready) return;
        _fitBoundsSafe(bounds);
      });
    }
    _safeSetState(() {});
  }

  void _showMsg(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  void _showLockedWarning() {
    _showMsg(
      'Project locked by Project Manager. Geometry editing, import, and deletion are restricted.',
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

  LatLng _snapTapPoint(LatLng point, {int? excludeIndex}) {
    if (!_snapEnabled || widget.savedPoints.isEmpty) return point;
    LatLng? nearest;
    var nearestDistance = 5.0;
    for (var i = 0; i < widget.savedPoints.length; i++) {
      if (i == excludeIndex) continue;
      final saved = widget.savedPoints[i];
      final distance = SurveyUnits.haversineMeters(
        point.latitude,
        point.longitude,
        saved.latitude,
        saved.longitude,
      );
      if (distance < nearestDistance) {
        nearest = saved;
        nearestDistance = distance;
      }
    }
    return nearest ?? point;
  }

  void _startDxfGeoreference(MapLayer layer) {
    if (widget.projectLocked) {
      _showLockedWarning();
      return;
    }
    if (!layer.isLocalDxf || layer.dxfGeoreferenced) return;
    _safeSetState(() {
      _activeDxfGeoref = layer;
      _pendingDxfSource = null;
      _measurePts.clear();
    });
    _showMsg(
      'Georeference DXF: tap a source vertex; then choose its saved GNSS point.',
    );
  }

  void _cancelDxfGeoreference() {
    _safeSetState(() {
      _activeDxfGeoref = null;
      _pendingDxfSource = null;
    });
  }

  LatLng _localDxfPreviewPoint(MapLayer layer, Offset source) {
    final center = layer.dxfPreviewCenter;
    if (center == null) return _currentCenter;
    return _localMetersToLatLng(
      Offset(
        (source.dx - layer.dxfSourceCenter.dx) *
            layer.dxfPreviewMetersPerUnit,
        (source.dy - layer.dxfSourceCenter.dy) *
            layer.dxfPreviewMetersPerUnit,
      ),
      center,
    );
  }

  Offset? _snapLocalDxfVertex(MapLayer layer, LatLng tapPoint) {
    Offset? nearest;
    var nearestDistance = 15.0 * 0.3048;
    for (final source in layer.dxfSourceVertices) {
      final preview = _localDxfPreviewPoint(layer, source);
      final distance = SurveyUnits.haversineMeters(
        tapPoint.latitude,
        tapPoint.longitude,
        preview.latitude,
        preview.longitude,
      );
      if (distance <= nearestDistance) {
        nearest = source;
        nearestDistance = distance;
      }
    }
    return nearest;
  }

  Future<int?> _chooseDxfTargetPoint(MapLayer layer) async {
    if (widget.savedPoints.isEmpty) {
      _showMsg('Record at least one GNSS/GPS point before georeferencing.');
      return null;
    }
    return showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Select target for Pair ${layer.dxfControlPairs.length + 1}'),
        content: SizedBox(
          width: 340,
          height: 320,
          child: ListView.builder(
            itemCount: widget.savedPoints.length,
            itemBuilder: (ctx, index) {
              final point = widget.savedPoints[index];
              final name = index < widget.savedNames.length
                  ? widget.savedNames[index]
                  : 'P${index + 1}';
              return ListTile(
                dense: true,
                leading: const Icon(
                  Icons.gps_fixed,
                  color: Colors.cyanAccent,
                ),
                title: Text(name),
                subtitle: Text(
                  '${point.latitude.toStringAsFixed(7)}, '
                  '${point.longitude.toStringAsFixed(7)}',
                ),
                onTap: () => Navigator.pop(ctx, index),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
  }

  Future<void> _recordDxfControlPair(
    MapLayer layer,
    Offset source,
  ) async {
    final targetIndex = await _chooseDxfTargetPoint(layer);
    if (!mounted) return;
    if (targetIndex == null || targetIndex >= widget.savedPoints.length) {
      _safeSetState(() => _pendingDxfSource = null);
      return;
    }
    if (layer.dxfControlPairs.length >= 10) {
      _showMsg('A maximum of 10 control-point pairs is allowed.');
      return;
    }
    layer.dxfControlPairs.add(
      DxfControlPair(
        source: source,
        target: widget.savedPoints[targetIndex],
      ),
    );
    _safeSetState(() {
      _activeDxfGeoref = layer;
      _pendingDxfSource = null;
    });
    widget.layers.changed();
    _showMsg('Control pair ${layer.dxfControlPairs.length} added.');
  }

  void _applyDxfGeoreference(MapLayer layer) {
    final pairs = layer.dxfControlPairs;
    if (pairs.length < 2) {
      _showMsg('Add at least 2 control-point pairs first.');
      return;
    }
    final targetLatitude =
        _finiteMean(pairs.map((pair) => pair.target.latitude));
    final targetLongitude =
        _finiteMean(pairs.map((pair) => pair.target.longitude));
    final sourceX = _finiteMean(pairs.map((pair) => pair.source.dx));
    final sourceY = _finiteMean(pairs.map((pair) => pair.source.dy));
    if (targetLatitude == null ||
        targetLongitude == null ||
        sourceX == null ||
        sourceY == null) {
      _showMsg('Control points contain invalid coordinates.');
      return;
    }
    final targetOrigin = LatLng(targetLatitude, targetLongitude);
    final sourceOrigin = Offset(
      sourceX,
      sourceY,
    );
    var denominator = 0.0;
    var coefficientA = 0.0;
    var coefficientB = 0.0;
    for (final pair in pairs) {
      final source = pair.source - sourceOrigin;
      final target = _latLngToLocalMeters(pair.target, targetOrigin);
      denominator += source.dx * source.dx + source.dy * source.dy;
      coefficientA += source.dx * target.dx + source.dy * target.dy;
      coefficientB += source.dx * target.dy - source.dy * target.dx;
    }
    if (!denominator.isFinite || denominator <= 1e-12) {
      _showMsg('Control source points must not all be at the same vertex.');
      return;
    }
    final a = coefficientA / denominator;
    final b = coefficientB / denominator;
    final scale = math.sqrt(a * a + b * b);
    if (!scale.isFinite || scale <= 1e-12) {
      _showMsg('Control points do not define a valid uniform transform.');
      return;
    }

    Offset transform(Offset source) {
      final centered = source - sourceOrigin;
      return Offset(
        a * centered.dx - b * centered.dy,
        b * centered.dx + a * centered.dy,
      );
    }

    try {
      final fittedLines = [
        for (final line in layer.dxfSourceLines)
          line
              .map((point) => _localMetersToLatLng(
                    transform(point),
                    targetOrigin,
                  ))
              .toList(),
      ];
      final allPoints = fittedLines.expand((line) => line).toList();
      if (allPoints.isEmpty ||
          allPoints.any(
            (point) =>
                !point.latitude.isFinite ||
                !point.longitude.isFinite ||
                point.latitude.abs() > 90 ||
                point.longitude.abs() > 180,
          )) {
        throw StateError('The fitted DXF coordinates are outside map limits.');
      }
      final color = layer.lines.isNotEmpty
          ? layer.lines.first.color
          : Colors.cyanAccent;
      layer.lines = [
        for (final line in fittedLines)
          if (line.length > 1)
            Polyline(points: line, color: color, strokeWidth: 1.5),
      ];
      layer
        ..extent = LatLngBounds.fromPoints(allPoints)
        ..textLabels = [
          for (final text in layer.dxfSourceTexts)
            MapTextLabel(
              point: _localMetersToLatLng(
                transform(text.position),
                targetOrigin,
              ),
              text: text.text,
            ),
        ]
        ..dxfGeoreferenced = true;
      layer.indexVectorBounds();
      _safeSetState(() {
        _activeDxfGeoref = null;
        _pendingDxfSource = null;
      });
      widget.layers.requestFocus(layer.extent!);
      _showMsg(
        'Uniform DXF fit applied from ${pairs.length} control-point pairs '
        '(scale ${scale.toStringAsFixed(6)}).',
      );
    } catch (error) {
      _showMsg('Could not apply DXF georeference: $error');
    }
  }

  bool get _hasCadPdfOrVectorLayer => widget.layers.layers.any(
        (layer) =>
            !layer.isRecordedFeature &&
            (layer.kind == LayerKind.vector ||
                (layer.kind == LayerKind.image &&
                    !layer.name.startsWith('Photo_'))),
      );

  String _nextManualPointName() {
    final re = RegExp(r'^P(\d+)$');
    var maxNum = 0;
    for (final s in widget.savedNames) {
      final m = re.firstMatch(s);
      if (m != null) {
        final v = int.tryParse(m.group(1)!) ?? 0;
        if (v > maxNum) maxNum = v;
      }
    }
    return 'P${maxNum + 1}';
  }

  Future<void> _promptAndAddManualPoint(LatLng point) async {
    final nameCtrl = TextEditingController(text: _nextManualPointName());
    final remarksCtrl = TextEditingController();
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add Point'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${point.latitude.toStringAsFixed(7)}, '
                '${point.longitude.toStringAsFixed(7)}',
                style: const TextStyle(fontSize: 11, color: Colors.white70),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: nameCtrl,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Point Name',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: remarksCtrl,
                decoration: const InputDecoration(
                  labelText: 'Remarks',
                  isDense: true,
                ),
              ),
            ],
          ),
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
    final name = nameCtrl.text.trim().isEmpty
        ? _nextManualPointName()
        : nameCtrl.text.trim();
    final remarks = remarksCtrl.text.trim();
    nameCtrl.dispose();
    remarksCtrl.dispose();
    if (saved != true || !mounted) return;
    final withRemarks = widget.onAddManualPointWithRemarks;
    if (withRemarks != null) {
      withRemarks(name, point.latitude, point.longitude, remarks);
    } else {
      widget.onAddManualPoint(name, point.latitude, point.longitude);
    }
    _showMsg('Added point $name');
    _safeSetState(() {});
  }

  Future<void> _confirmDeletePoint(int idx) async {
    if (idx < 0 || idx >= widget.savedPoints.length || !mounted) return;
    final name =
        idx < widget.savedNames.length ? widget.savedNames[idx] : 'P${idx + 1}';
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
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    widget.onDeletePoint(idx);
    _showMsg('Deleted point $name');
  }

  void _handleMapTap(LatLng tapPoint) {
    if (_addingPoint) {
      _safeSetState(() => _addingPoint = false);
      if (widget.projectLocked) {
        _showLockedWarning();
        return;
      }
      final point = _snapTapPoint(tapPoint);
      unawaited(_promptAndAddManualPoint(point));
      return;
    }

    final pending = widget.layers.pendingGeoref;
    if (pending != null) {
      if (widget.projectLocked) {
        widget.layers.endGeoref();
        widget.layers.remove(pending);
        _georefCorner1 = null;
        _showLockedWarning();
        return;
      }
      if (_georefCorner1 == null) {
        _safeSetState(() => _georefCorner1 = tapPoint);
        _showMsg('Top-Left set. Now tap Bottom-Right corner.');
      } else {
        final dLat = (_georefCorner1!.latitude - tapPoint.latitude).abs();
        final dLon = (_georefCorner1!.longitude - tapPoint.longitude).abs();
        if (dLat < 1e-7 || dLon < 1e-7) {
          _showMsg('Corners are too close. Tap a distinct Bottom-Right corner.');
          return;
        }
        final bounds = LatLngBounds(_georefCorner1!, tapPoint);
        pending.imageBounds = bounds;
        pending.extent = bounds;
        _georefCorner1 = null;
        widget.layers.endGeoref();
        widget.layers.requestFocus(bounds);
        _showMsg('Georeference applied to ${pending.name}');
      }
      return;
    }

    final activeDxf = _activeDxfGeoref;
    if (activeDxf != null) {
      if (activeDxf.dxfControlPairs.length >= 10) {
        _showMsg('Maximum of 10 control-point pairs reached.');
        return;
      }
      final source = _snapLocalDxfVertex(activeDxf, tapPoint);
      if (source == null) {
        _showMsg('Tap within 15 ft of a DXF vertex to snap a source point.');
        return;
      }
      _pendingDxfSource = source;
      unawaited(_recordDxfControlPair(activeDxf, source));
      _safeSetState(() {});
      return;
    }

    if (_pickingMovePoint) {
      if (widget.projectLocked) {
        _safeSetState(() => _pickingMovePoint = false);
        _showLockedWarning();
        return;
      }
      final tol = math.max(_screenTolerance(tapPoint, 32), 15.0 * 0.3048);
      final idx = _nearestSavedPointIndex(tapPoint, tol);
      if (idx == null) {
        _showMsg('Tap closer to a saved point.');
        return;
      }
      final name = idx < widget.savedNames.length
          ? widget.savedNames[idx]
          : 'P${idx + 1}';
      _safeSetState(() {
        _pickingMovePoint = false;
        _movingPointIdx = idx;
      });
      _showMsg('Tap new location on map for $name');
      return;
    }

    if (_pickingDeletePoint) {
      if (widget.projectLocked) {
        _safeSetState(() => _pickingDeletePoint = false);
        _showLockedWarning();
        return;
      }
      final tol = math.max(_screenTolerance(tapPoint, 32), 15.0 * 0.3048);
      final idx = _nearestSavedPointIndex(tapPoint, tol);
      if (idx == null) {
        _showMsg('Tap closer to a saved point.');
        return;
      }
      _safeSetState(() => _pickingDeletePoint = false);
      unawaited(_confirmDeletePoint(idx));
      return;
    }

    if (_movingPointIdx != null) {
      if (widget.projectLocked) {
        _safeSetState(() => _movingPointIdx = null);
        _showLockedWarning();
        return;
      }
      final idx = _movingPointIdx!;
      final point = _snapTapPoint(tapPoint, excludeIndex: idx);
      _safeSetState(() => _movingPointIdx = null);
      widget.onMovePoint(idx, point.latitude, point.longitude);
      _showMsg('Point moved');
      return;
    }

    if (_tool == 'dist' || _tool == 'area') {
      _safeSetState(() => _measurePts.add(tapPoint));
      return;
    }
    if (_tool == 'plot') {
      _handlePlotTap(tapPoint);
      return;
    }
    if (_tool == 'rubber') {
      LatLng point = tapPoint;
      if (_rubberRecordedPointsOnly) {
        final idx = _nearestSavedPointIndex(tapPoint, 15.0 * 0.3048);
        if (idx == null) {
          _safeSetState(() => _rubberSnapIndicator = null);
          _showMsg('Tap within 15 ft of a recorded point.');
          return;
        }
        point = widget.savedPoints[idx];
        _rubberSnapIndicator = point;
      } else {
        _rubberSnapIndicator = null;
      }
      _appendRubberPoint(point);
    }
  }

  // ---- Uploaded-file points (Rubber-Band) & one-click plot area ----------

  double _screenTolerance(LatLng at, double pixels) {
    final mpp = 156543.03392 *
        math.cos(at.latitude * math.pi / 180.0).abs().clamp(0.05, 1.0) /
        math.pow(2.0, _currentZoom);
    return (pixels * mpp).clamp(0.5, 100.0).toDouble();
  }

  List<LatLng> _fileVertices() {
    final cached = _fileVertexCache;
    if (cached != null) return cached;
    final seen = <String>{};
    final out = <LatLng>[];
    void add(LatLng p) {
      final key =
          '${(p.latitude * 1e7).round()},${(p.longitude * 1e7).round()}';
      if (seen.add(key)) out.add(p);
    }

    for (final l in widget.layers.layers) {
      if (!l.visible || l.kind != LayerKind.vector) continue;
      if (l.isLocalDxf && !l.dxfGeoreferenced) continue;
      if (l.isRecordedFeature) continue;
      for (final d in l.dots) {
        add(d.point);
      }
      for (final line in l.lines) {
        line.points.forEach(add);
      }
      for (final poly in l.polygons) {
        poly.points.forEach(add);
      }
    }
    return _fileVertexCache = out;
  }

  /// Up to [count] uploaded-file vertices nearest to [from], closest first.
  List<LatLng> _nearestFileVertices(
    LatLng from,
    int count, {
    double? maxMeters,
  }) {
    final cosLat = math.cos(from.latitude * math.pi / 180.0).abs();
    final best = <MapEntry<double, LatLng>>[];
    for (final v in _fileVertices()) {
      final dy = (v.latitude - from.latitude) * 111320.0;
      final dx = (v.longitude - from.longitude) * 111320.0 * cosLat;
      final d2 = dx * dx + dy * dy;
      if (maxMeters != null && d2 > maxMeters * maxMeters) continue;
      if (best.length < count) {
        best.add(MapEntry(d2, v));
        best.sort((a, b) => a.key.compareTo(b.key));
      } else if (d2 < best.last.key) {
        best.last = MapEntry(d2, v);
        best.sort((a, b) => a.key.compareTo(b.key));
      }
    }
    return [for (final e in best) e.value];
  }

  bool _pointInRing(LatLng p, List<LatLng> ring) {
    var inside = false;
    for (var i = 0, j = ring.length - 1; i < ring.length; j = i++) {
      final a = ring[i];
      final b = ring[j];
      final crosses = (a.latitude > p.latitude) != (b.latitude > p.latitude) &&
          p.longitude <
              (b.longitude - a.longitude) *
                      (p.latitude - a.latitude) /
                      (b.latitude - a.latitude) +
                  a.longitude;
      if (crosses) inside = !inside;
    }
    return inside;
  }

  List<LatLng>? _closedRingFromSegmentIndex(
    VectorSegmentIndex index,
    LatLng tapPoint,
  ) {
    final bounds = _ready ? _map.camera.visibleBounds : null;
    final queryBounds = bounds ??
        LatLngBounds(
          LatLng(tapPoint.latitude - 0.005, tapPoint.longitude - 0.005),
          LatLng(tapPoint.latitude + 0.005, tapPoint.longitude + 0.005),
        );
    final segmentIds = index.spatialIndex.query(
      queryBounds.west,
      queryBounds.south,
      queryBounds.east,
      queryBounds.north,
    );
    if (segmentIds.isEmpty || segmentIds.length > 6000) return null;

    final cosLat =
        math.cos(tapPoint.latitude * math.pi / 180.0).abs().clamp(0.1, 1.0);
    String keyOf(double lon, double lat) =>
        '${(lon * 1e7).round()},${(lat * 1e7).round()}';

    final nodes = <String, LatLng>{};
    final adj = <String, Set<String>>{};
    final edgeKeys = <String>{};
    final candidates = <({double dx, String a, String b})>[];
    final py = tapPoint.latitude;
    final px = tapPoint.longitude;

    for (final segId in segmentIds) {
      final offset = segId * 4;
      if (offset + 3 >= index.vertices.length) continue;
      final x1 = index.vertices[offset];
      final y1 = index.vertices[offset + 1];
      final x2 = index.vertices[offset + 2];
      final y2 = index.vertices[offset + 3];
      if (!x1.isFinite || !y1.isFinite || !x2.isFinite || !y2.isFinite) {
        continue;
      }
      final k1 = keyOf(x1, y1);
      final k2 = keyOf(x2, y2);
      if (k1 == k2) continue;
      nodes.putIfAbsent(k1, () => LatLng(y1, x1));
      nodes.putIfAbsent(k2, () => LatLng(y2, x2));
      final edgeId = k1.compareTo(k2) < 0 ? '$k1|$k2' : '$k2|$k1';
      if (!edgeKeys.add(edgeId)) continue;
      adj.putIfAbsent(k1, () => <String>{}).add(k2);
      adj.putIfAbsent(k2, () => <String>{}).add(k1);

      if ((y1 > py) != (y2 > py)) {
        final hx = x1 + (py - y1) * (x2 - x1) / (y2 - y1);
        if (hx > px) {
          candidates.add((dx: hx - px, a: k1, b: k2));
        }
      }
    }
    if (candidates.isEmpty) return null;
    candidates.sort((l, r) => l.dx.compareTo(r.dx));

    List<LatLng>? bestRing;
    var bestArea = double.infinity;
    final maxAttempts = math.min(candidates.length, 10);
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      final c = candidates[attempt];
      final pa = nodes[c.a]!;
      final pb = nodes[c.b]!;
      final cross = ((pb.longitude - pa.longitude) * cosLat) *
              (py - pa.latitude) -
          (pb.latitude - pa.latitude) * ((px - pa.longitude) * cosLat);
      final startU = cross >= 0 ? c.a : c.b;
      final startV = cross >= 0 ? c.b : c.a;

      final ring = <LatLng>[nodes[startU]!];
      final visitedDirected = <String>{'$startU>$startV'};
      var prev = startU;
      var curr = startV;
      var closed = false;

      for (var step = 0; step < 256; step++) {
        final currPt = nodes[curr]!;
        ring.add(currPt);
        if (curr == startU) {
          closed = ring.length >= 4;
          break;
        }
        final neighbors = adj[curr];
        if (neighbors == null || neighbors.isEmpty) break;
        final prevPt = nodes[prev]!;
        final backAngle = math.atan2(
          prevPt.latitude - currPt.latitude,
          (prevPt.longitude - currPt.longitude) * cosLat,
        );
        String? nextKey;
        var bestCw = double.infinity;
        for (final cand in neighbors) {
          if (cand == prev) continue;
          final candPt = nodes[cand]!;
          final outAngle = math.atan2(
            candPt.latitude - currPt.latitude,
            (candPt.longitude - currPt.longitude) * cosLat,
          );
          var cw = (backAngle - outAngle) % (2 * math.pi);
          if (cw <= 1e-12) cw += 2 * math.pi;
          if (cw < bestCw) {
            bestCw = cw;
            nextKey = cand;
          }
        }
        if (nextKey == null) break;
        final dirKey = '$curr>$nextKey';
        if (!visitedDirected.add(dirKey)) break;
        prev = curr;
        curr = nextKey;
      }

      if (!closed) continue;
      final poly = ring.sublist(0, ring.length - 1);
      if (poly.length < 3 || !_pointInRing(tapPoint, poly)) continue;
      final area = _polygonAreaSqM(poly);
      if (area > 0 && area < bestArea) {
        bestArea = area;
        bestRing = poly;
      }
    }
    return bestRing;
  }

  void _handlePlotTap(LatLng tapPoint) {
    final rings = <List<LatLng>>[];
    for (final l in widget.layers.layers) {
      if (!l.visible || l.kind != LayerKind.vector) continue;
      if (l.isLocalDxf && !l.dxfGeoreferenced) continue;
      for (final poly in l.polygons) {
        if (poly.points.length >= 3) rings.add(poly.points);
      }
      for (final line in l.lines) {
        final pts = line.points;
        if (pts.length >= 4 &&
            SurveyUnits.haversineMeters(
                  pts.first.latitude,
                  pts.first.longitude,
                  pts.last.latitude,
                  pts.last.longitude,
                ) <
                0.05) {
          rings.add(pts);
        }
      }
      if (l.polygons.isEmpty &&
          l.lines.isEmpty &&
          l.vectorSegmentIndex.segmentCount > 0) {
        final derived =
            _closedRingFromSegmentIndex(l.vectorSegmentIndex, tapPoint);
        if (derived != null) rings.add(derived);
      }
    }
    List<LatLng>? chosen;
    var chosenArea = double.infinity;
    for (final ring in rings) {
      if (!_pointInRing(tapPoint, ring)) continue;
      final area = _polygonAreaSqM(ring);
      if (area > 0 && area < chosenArea) {
        chosen = ring;
        chosenArea = area;
      }
    }
    if (chosen == null) {
      _safeSetState(() {
        _plotRing = const [];
        _plotSqM = 0.0;
      });
      _showMsg('Tap inside a closed plot of the uploaded file.');
      return;
    }
    final ring = chosen;
    _safeSetState(() {
      _plotRing = ring;
      _plotSqM = chosenArea;
    });
  }

  Widget _plotBanner() {
    if (_plotRing.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.teal.shade900.withOpacity(0.92),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.greenAccent),
        ),
        child: const Text(
          'Plot Area: tap inside any plot of the uploaded file',
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
        ),
      );
    }
    final sqFt = _plotSqM * 10.7639104167;
    final dismil = sqFt / 435.6;
    final katha = dismil / 4.366;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.teal.shade900.withOpacity(0.94),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.greenAccent, width: 1.5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${dismil.toStringAsFixed(3)} Dismil',
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: Colors.greenAccent,
                  ),
                ),
                Text(
                  '${katha.toStringAsFixed(3)} Katha | '
                  '${_plotSqM.toStringAsFixed(2)} m² | '
                  '${sqFt.toStringAsFixed(1)} sq.ft',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          InkWell(
            onTap: () => _safeSetState(() {
              _plotRing = const [];
              _plotSqM = 0.0;
            }),
            child: const Icon(Icons.close, size: 18),
          ),
        ],
      ),
    );
  }

  void _appendRubberPoint(LatLng point) {
    if (_measurePts.length >= 5) {
      _showMsg('Rubber-Band holds up to 5 points; clear it to start again.');
      return;
    }
    _safeSetState(() => _measurePts.add(point));
  }

  int? _nearestSavedPointIndex(LatLng point, double toleranceMeters) {
    int? nearestIdx;
    var nearestDistance = toleranceMeters;
    for (var i = 0; i < widget.savedPoints.length; i++) {
      final saved = widget.savedPoints[i];
      final distance = SurveyUnits.haversineMeters(
        point.latitude,
        point.longitude,
        saved.latitude,
        saved.longitude,
      );
      if (distance <= nearestDistance) {
        nearestIdx = i;
        nearestDistance = distance;
      }
    }
    return nearestIdx;
  }

  void _placeGeorefAtCurrentView(MapLayer pending) {
    if (widget.projectLocked) {
      widget.layers.endGeoref();
      widget.layers.remove(pending);
      _georefCorner1 = null;
      _showLockedWarning();
      return;
    }
    final halfMeters =
        60.0 * math.pow(2.0, (18.0 - _currentZoom).clamp(-4.0, 8.0));
    final dLat = halfMeters / 111132.0;
    final cosLat =
        math.cos(_currentCenter.latitude * math.pi / 180.0).abs().clamp(0.1, 1.0);
    final dLon = halfMeters / (111320.0 * cosLat);
    final tl = LatLng(
      (_currentCenter.latitude + dLat).clamp(-89.9, 89.9),
      (_currentCenter.longitude - dLon).clamp(-179.9, 179.9),
    );
    final br = LatLng(
      (_currentCenter.latitude - dLat).clamp(-89.9, 89.9),
      (_currentCenter.longitude + dLon).clamp(-179.9, 179.9),
    );
    final bounds = LatLngBounds(tl, br);
    pending.imageBounds = bounds;
    pending.extent = bounds;
    _georefCorner1 = null;
    widget.layers.endGeoref();
    _showMsg('Placed ${pending.name} at current map center');
  }

  void _zoomIn() {
    if (!_ready) return;
    final z = (_currentZoom + 1.0).clamp(_minMapZoom, _maxMapZoom);
    _currentZoom = z;
    _map.move(_currentCenter, z);
    _notifyCameraHud();
  }

  void _zoomOut() {
    if (!_ready) return;
    final z = (_currentZoom - 1.0).clamp(_minMapZoom, _maxMapZoom);
    _currentZoom = z;
    _map.move(_currentCenter, z);
    _notifyCameraHud();
  }

  Future<void> _showZoomPresets() async {
    final preset = await showModalBottomSheet<double>(
      context: context,
      builder: (context) => SafeArea(
        child: Wrap(
          children: [
            for (final zoom in const [100.0, 500.0, 1000.0])
              ListTile(
                leading: const Icon(Icons.zoom_in),
                title: Text('Zoom $zoom'),
                onTap: () => Navigator.pop(context, zoom),
              ),
          ],
        ),
      ),
    );
    if (preset == null || !_ready) return;
    _currentZoom = preset;
    _map.move(_currentCenter, preset);
    _notifyCameraHud();
  }

  void _resetNorth() {
    if (!_ready) return;
    _currentRotation = 0.0;
    _map.rotate(0.0);
    _notifyCameraHud();
  }

  void _centerOnRover() {
    final rover = _roverLatLng;
    if (rover == null) {
      _showMsg('No GPS / Rover position available');
      return;
    }
    if (!_ready) return;
    final targetZoom = _currentZoom < 17.0 ? 18.0 : _currentZoom;
    _map.move(rover, targetZoom);
    _currentCenter = rover;
    _currentZoom = targetZoom;
    _notifyCameraHud();
    if (!_followGps) {
      _safeSetState(() => _followGps = true);
    }
  }

  void _zoomToFit() {
    if (!_ready) return;
    final pts = <LatLng>[...widget.savedPoints, ...widget.trackPoints];
    final rover = _roverLatLng;
    if (rover != null) pts.add(rover);
    for (final l in widget.layers.layers) {
      if (l.visible && l.extent != null) {
        pts.add(l.extent!.southWest);
        pts.add(l.extent!.northEast);
      }
    }
    if (pts.isEmpty) {
      _showMsg('Nothing to fit on map yet');
      return;
    }
    _fitBoundsSafe(LatLngBounds.fromPoints(pts));
  }

  void _openImportMenu() {
    if (widget.projectLocked) {
      _showLockedWarning();
      return;
    }
    showImportSheet(
      context,
      widget.layers,
      onNeedsGeoreference: _openGeoreferencingDialog,
      initialImageBounds: _ready
          ? _map.camera.visibleBounds
          : _approximateCurrentBounds(),
    );
  }

  Future<bool> _openGeoreferencingDialog(MapLayer layer) async {
    if (!mounted) return false;
    if (widget.projectLocked) {
      _showLockedWarning();
      return false;
    }
    final mode = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Georeference Required (जियोरेफरेंस ज़रूरी है)'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '"${layer.name}" has no matching map coordinates. '
              'Choose how to assign control points (minimum 2 required):',
              style: const TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            ListTile(
              leading:
                  const Icon(Icons.edit_location_alt, color: Colors.amberAccent),
              title: const Text('From Coordinates (निर्देशांक से)'),
              onTap: () => Navigator.pop(ctx, 'coordinates'),
            ),
            ListTile(
              leading:
                  const Icon(Icons.satellite_alt, color: Colors.cyanAccent),
              title: const Text('From Satellite View (सैटेलाइट नक्शे से)'),
              onTap: () => Navigator.pop(ctx, 'satellite'),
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
    if (!mounted || mode == null) return false;
    final applied = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (_) => _GeoreferenceDialog(
            layer: layer,
            savedPoints: widget.savedPoints,
            savedNames: widget.savedNames,
            initialCenter: _roverLatLng ?? _currentCenter,
            rover: _roverLatLng,
            initialPickMode: mode,
          ),
        ) ??
        false;
    return applied && layer.dxfControlPairs.length >= 2;
  }

  LatLngBounds _approximateCurrentBounds() {
    final halfMeters =
        60.0 * math.pow(2.0, (18.0 - _currentZoom).clamp(-4.0, 8.0));
    final dLat = halfMeters / 111132.0;
    final cosLat =
        math.cos(_currentCenter.latitude * math.pi / 180.0).abs().clamp(0.1, 1.0);
    final dLon = halfMeters / (111320.0 * cosLat);
    return LatLngBounds(
      LatLng(
        (_currentCenter.latitude + dLat).clamp(-89.9, 89.9).toDouble(),
        (_currentCenter.longitude - dLon).clamp(-179.9, 179.9).toDouble(),
      ),
      LatLng(
        (_currentCenter.latitude - dLat).clamp(-89.9, 89.9).toDouble(),
        (_currentCenter.longitude + dLon).clamp(-179.9, 179.9).toDouble(),
      ),
    );
  }

  void openCompactLayersDialog() => _openCompactLayersDialog();

  void openImportMenu() => _openImportMenu();

  void _clearAndStopRubberBand() {
    _safeSetState(() {
      _tool = '';
      _rubberRecordedPointsOnly = false;
      _rubberFileSnap = false;
      _rubberAuto = false;
      _rubberSnapIndicator = null;
      _measurePts.clear();
    });
    _showMsg('Rubber-Band OFF');
  }

  void activateTool(String tool) {
    _menuExpanded = false;
    _pickingMovePoint = false;
    _pickingDeletePoint = false;
    _addingPoint = false;
    _movingPointIdx = null;
    if (tool == 'rubber') {
      if (_tool == 'rubber') {
        _clearAndStopRubberBand();
      } else {
        unawaited(_chooseRubberBandMode());
      }
      return;
    }
    _safeSetState(() {
      _tool = tool;
      _rubberRecordedPointsOnly = false;
      _rubberFileSnap = false;
      _rubberAuto = false;
      _rubberSnapIndicator = null;
      _plotRing = const [];
      _plotSqM = 0.0;
      _measurePts.clear();
      _drawingFeatureName = null;
      _drawingFeatureRemarks = '';
    });
  }

  Future<void> _chooseRubberBandMode() async {
    final mode = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rubber-Band Mode'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.touch_app, color: Colors.cyanAccent),
              title: const Text('Random Rubber-Band'),
              subtitle: const Text('Tap anywhere on map to add point (max 5)'),
              onTap: () => Navigator.pop(ctx, 0),
            ),
            ListTile(
              leading: const Icon(Icons.gps_fixed, color: Colors.amberAccent),
              title: const Text('Record Point Rubber-Band (चुंबक)'),
              subtitle: const Text(
                'Snaps only to saved points within 15 ft radius (max 5)',
              ),
              onTap: () => Navigator.pop(ctx, 1),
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
      _rubberRecordedPointsOnly = mode == 1;
      _rubberFileSnap = false;
      _rubberAuto = false;
      _rubberSnapIndicator = null;
      _fileVertexCache = null;
      _measurePts.clear();
      _drawingFeatureName = null;
      _drawingFeatureRemarks = '';
    });
    _showMsg(
      mode == 1
          ? 'Rubber-Band ON: Record Point (15 ft magnet snap)'
          : 'Rubber-Band ON: Random tap mode',
    );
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

  void _saveMeasurementFeature() {
    final minimumPoints = _drawingFeatureIsPolygon ? 3 : 2;
    if (_drawingFeatureName == null ||
        _measurePts.length < minimumPoints ||
        widget.projectLocked) {
      return;
    }
    final points = List<LatLng>.unmodifiable(_measurePts);
    final layer = MapLayer(
      id: widget.layers.nextId(),
      name: _drawingFeatureName!,
      kind: LayerKind.vector,
    )
      ..isRecordedFeature = true
      ..remarks = _drawingFeatureRemarks
      ..extent = LatLngBounds.fromPoints(points);
    if (_drawingFeatureIsPolygon) {
      layer.polygons = [
        Polygon(
          points: points,
          color: Colors.greenAccent.withOpacity(0.2),
          borderColor: Colors.greenAccent,
          borderStrokeWidth: 2,
        ),
      ];
    } else {
      layer.lines = [
        Polyline(
          points: points,
          color: Colors.lightBlueAccent,
          strokeWidth: 3,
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
    _showMsg('${layer.name} saved to feature list');
  }

  void zoomToExtents() => _zoomToFit();

  void focusCoordinate(LatLng point) {
    if (!_ready) return;
    _followGps = false;
    _map.move(point, 19.0);
    _currentCenter = point;
    _currentZoom = 19.0;
    _notifyCameraHud();
    _safeSetState(() {
      _searchHighlight = point;
    });
    _searchHighlightTimer?.cancel();
    _searchHighlightTimer = Timer(const Duration(seconds: 5), () {
      _safeSetState(() => _searchHighlight = null);
    });
  }

  void zoomToPoints(List<LatLng> points) {
    if (!_ready || points.isEmpty) return;
    _followGps = false;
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
      _rubberSnapIndicator = null;
      _tool = '';
    });
    _showMsg(
      'Tap a new location for ${index < widget.savedNames.length ? widget.savedNames[index] : 'P${index + 1}'}',
    );
  }

  Widget _bgMapRadioOption({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 16,
                height: 16,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected ? Colors.cyanAccent : Colors.white54,
                    width: 2,
                  ),
                ),
                child: selected
                    ? Center(
                        child: Container(
                          width: 8,
                          height: 8,
                          decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            color: Colors.cyanAccent,
                          ),
                        ),
                      )
                    : null,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: selected ? FontWeight.bold : FontWeight.w500,
                    color: selected ? Colors.cyanAccent : Colors.white70,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openCompactLayersDialog() {
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) {
          final isHybrid = widget.layers.baseMapMode != 0;
          return AlertDialog(
            title: const Text('Layers'),
            content: SizedBox(
              width: 360,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(ctx).size.height * 0.62,
                ),
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1F2837),
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: Row(
                        children: [
                          _bgMapRadioOption(
                            label: 'Google Hybrid',
                            selected: isHybrid,
                            onTap: () {
                              widget.layers.baseMapMode = 3;
                              widget.layers.changed();
                              setDialog(() {});
                            },
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 30,
                              minHeight: 30,
                            ),
                            tooltip: 'Switch background map',
                            icon: const Icon(
                              Icons.swap_horiz,
                              size: 18,
                              color: Colors.cyanAccent,
                            ),
                            onPressed: () {
                              widget.layers.baseMapMode = isHybrid ? 0 : 3;
                              widget.layers.changed();
                              setDialog(() {});
                            },
                          ),
                          _bgMapRadioOption(
                            label: 'Satellite',
                            selected: !isHybrid,
                            onTap: () {
                              widget.layers.baseMapMode = 0;
                              widget.layers.changed();
                              setDialog(() {});
                            },
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    for (final layer in widget.layers.layers)
                    Card(
                      color: const Color(0xFF1F2837),
                      child: ListTile(
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8,
                        ),
                        leading: Checkbox(
                          value: layer.visible,
                          onChanged: (value) {
                            layer.visible = value ?? true;
                            widget.layers.changed();
                            setDialog(() {});
                          },
                        ),
                        title: Text(
                          layer.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(layer.kind.name.toUpperCase()),
                        onTap: () {
                          final bounds = layer.extent ?? layer.imageBounds;
                          if (bounds == null) return;
                          Navigator.pop(ctx);
                          widget.layers.requestFocus(bounds);
                        },
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if ((layer.extent ?? layer.imageBounds) != null)
                              IconButton(
                                tooltip: 'Zoom to layer',
                                icon: const Icon(
                                  Icons.center_focus_strong,
                                  color: Colors.amberAccent,
                                ),
                                onPressed: () {
                                  final bounds =
                                      layer.extent ?? layer.imageBounds!;
                                  Navigator.pop(ctx);
                                  widget.layers.requestFocus(bounds);
                                },
                              ),
                            if (layer.isLocalDxf &&
                                !layer.dxfGeoreferenced &&
                                !widget.projectLocked)
                              IconButton(
                                tooltip: 'Georeference DXF',
                                icon: const Icon(
                                  Icons.gps_fixed,
                                  color: Colors.cyanAccent,
                                ),
                                onPressed: () {
                                  Navigator.pop(ctx);
                                  _startDxfGeoreference(layer);
                                },
                              ),
                            if (!widget.projectLocked)
                              IconButton(
                                tooltip: 'Delete layer',
                                icon: const Icon(
                                  Icons.delete_outline,
                                  color: Colors.redAccent,
                                ),
                                onPressed: () {
                                  widget.layers.remove(layer);
                                  setDialog(() {});
                                },
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Close'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _openPhotoPreview(MapLayer layer) async {
    final image = layer.image;
    if (image == null || !mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          layer.name,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        content: SizedBox(
          width: 320,
          height: 240,
          child: Image(image: image, fit: BoxFit.contain),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  void _openLayersSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF171E29),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.72,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                  child: Row(
                    children: [
                      const Icon(Icons.layers, color: Colors.cyanAccent),
                      const SizedBox(width: 8),
                      Text(
                        'Map Layers (${widget.layers.layers.length})',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const Spacer(),
                      if (!widget.projectLocked &&
                          widget.layers.layers.isNotEmpty)
                        TextButton.icon(
                          onPressed: () {
                            widget.layers.clearAll();
                            setModal(() {});
                          },
                          icon: const Icon(
                            Icons.delete_sweep,
                            color: Colors.redAccent,
                            size: 18,
                          ),
                          label: const Text(
                            'Clear',
                            style: TextStyle(color: Colors.redAccent),
                          ),
                        ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                if (widget.layers.layers.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'No CAD / Map layers imported yet.',
                      style: TextStyle(color: Colors.white54),
                    ),
                  )
                else
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: widget.layers.layers.length,
                      itemBuilder: (_, i) {
                        final l = widget.layers.layers[i];
                        return Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 4,
                          ),
                          child: Card(
                            color: const Color(0xFF1F2837),
                            child: Column(
                              children: [
                                ListTile(
                                  dense: true,
                                  leading: Checkbox(
                                    value: l.visible,
                                    onChanged: (value) {
                                      l.visible = value ?? true;
                                      widget.layers.changed();
                                      setModal(() {});
                                    },
                                  ),
                                  title: Text(
                                    l.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: Text(l.kind.name.toUpperCase()),
                                  onTap: () {
                                    final bounds = l.extent ?? l.imageBounds;
                                    if (bounds == null) return;
                                    Navigator.pop(ctx);
                                    widget.layers.requestFocus(bounds);
                                  },
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if ((l.extent ?? l.imageBounds) != null)
                                        IconButton(
                                          tooltip: 'Zoom to layer',
                                          icon: const Icon(
                                            Icons.center_focus_strong,
                                            color: Colors.amberAccent,
                                          ),
                                          onPressed: () {
                                            Navigator.pop(ctx);
                                            widget.layers.requestFocus(
                                              l.extent ?? l.imageBounds!,
                                            );
                                          },
                                        ),
                                      if (!widget.projectLocked)
                                        IconButton(
                                          tooltip: 'Delete layer',
                                          icon: const Icon(
                                            Icons.delete_outline,
                                            color: Colors.redAccent,
                                          ),
                                          onPressed: () {
                                            widget.layers.remove(l);
                                            setModal(() {});
                                          },
                                        ),
                                    ],
                                  ),
                                ),
                                if (l.kind == LayerKind.image &&
                                    !widget.projectLocked)
                                  Align(
                                    alignment: Alignment.centerRight,
                                    child: TextButton.icon(
                                      onPressed: () {
                                        Navigator.pop(ctx);
                                        widget.layers.beginGeoref(l);
                                        _showMsg(
                                          'Tap Top-Left and Bottom-Right on map to place ${l.name}',
                                        );
                                      },
                                      icon: const Icon(
                                        Icons.gps_fixed,
                                        size: 16,
                                      ),
                                      label: const Text(
                                        '2-Point Georeference',
                                      ),
                                    ),
                                  ),
                                if (l.isLocalDxf &&
                                    !l.dxfGeoreferenced &&
                                    !widget.projectLocked)
                                  Align(
                                    alignment: Alignment.centerRight,
                                    child: TextButton.icon(
                                      onPressed: () {
                                        Navigator.pop(ctx);
                                        _startDxfGeoreference(l);
                                      },
                                      icon: const Icon(
                                        Icons.gps_fixed,
                                        size: 16,
                                      ),
                                      label: const Text('Georeference DXF'),
                                    ),
                                  ),
                                if (l.kind == LayerKind.image ||
                                    l.kind == LayerKind.tiles)
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      16,
                                      0,
                                      16,
                                      8,
                                    ),
                                    child: Row(
                                      children: [
                                        const Text(
                                          'Opacity',
                                          style: TextStyle(fontSize: 11),
                                        ),
                                        Expanded(
                                          child: Slider(
                                            value: l.opacity,
                                            min: 0.1,
                                            max: 1.0,
                                            onChanged: (v) {
                                              l.opacity = v;
                                              widget.layers.changed();
                                              setModal(() {});
                                            },
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openPointActions(int idx) {
    if (idx < 0 || idx >= widget.savedPoints.length) return;
    final p = widget.savedPoints[idx];
    final name =
        idx < widget.savedNames.length ? widget.savedNames[idx] : 'P${idx + 1}';
    final utm = SurveyUnits.latLonToUtm45N(p.latitude, p.longitude);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF171E29),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.place, color: Colors.cyanAccent),
                  const SizedBox(width: 8),
                  Text(
                    name,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const Spacer(),
                  if (widget.projectLocked)
                    const Chip(
                      label: Text('LOCKED', style: TextStyle(fontSize: 11)),
                      avatar: Icon(Icons.lock, size: 15, color: Colors.red),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'N: ${utm[0].toStringAsFixed(3)} m   E: ${utm[1].toStringAsFixed(3)} m',
                style: const TextStyle(color: Colors.cyanAccent, fontSize: 13),
              ),
              Text(
                'Lat: ${p.latitude.toStringAsFixed(7)}, Lon: ${p.longitude.toStringAsFixed(7)}',
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ElevatedButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _safeSetState(() {
                        _tool = 'stakeout';
                        _stakeIdx = idx;
                        _cogoTarget = null;
                      });
                      widget.onSpeak('Stakeout $name');
                    },
                    icon: const Icon(Icons.flag),
                    label: const Text('Stakeout'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      if (widget.projectLocked) {
                        _showLockedWarning();
                        return;
                      }
                      _safeSetState(() => _movingPointIdx = idx);
                      _showMsg('Tap new location on map for $name');
                    },
                    icon: const Icon(Icons.open_with),
                    label: const Text('Move'),
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.redAccent,
                    ),
                    onPressed: () {
                      Navigator.pop(ctx);
                      if (widget.projectLocked) {
                        _showLockedWarning();
                        return;
                      }
                      widget.onDeletePoint(idx);
                    },
                    icon: const Icon(Icons.delete),
                    label: const Text('Delete'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  double _polylineLengthMeters(List<LatLng> pts) {
    var total = 0.0;
    for (var i = 1; i < pts.length; i++) {
      total += SurveyUnits.haversineMeters(
        pts[i - 1].latitude,
        pts[i - 1].longitude,
        pts[i].latitude,
        pts[i].longitude,
      );
    }
    return total;
  }

  double _polygonAreaSqM(List<LatLng> pts) {
    if (pts.length < 3) return 0.0;
    const r = 6378137.0;
    final lat0 = pts.first.latitude * math.pi / 180.0;
    final cosLat0 = math.cos(lat0);
    var sum = 0.0;
    for (var i = 0; i < pts.length; i++) {
      final p1 = pts[i];
      final p2 = pts[(i + 1) % pts.length];
      final x1 =
          (p1.longitude - pts.first.longitude) * math.pi / 180.0 * r * cosLat0;
      final y1 = (p1.latitude - pts.first.latitude) * math.pi / 180.0 * r;
      final x2 =
          (p2.longitude - pts.first.longitude) * math.pi / 180.0 * r * cosLat0;
      final y2 = (p2.latitude - pts.first.latitude) * math.pi / 180.0 * r;
      sum += (x1 * y2 - x2 * y1);
    }
    return sum.abs() * 0.5;
  }

  /// Dynamic Meter/Feet scale bar using safe camera HUD notifier.
  Widget _scaleBar() {
    return ValueListenableBuilder<
        ({LatLng center, double zoom, double rotation})>(
      valueListenable: _cameraHudNotifier,
      builder: (context, hud, _) {
        final latRad = hud.center.latitude * math.pi / 180.0;
        final mPerPx =
            156543.03392 * math.cos(latRad) / math.pow(2.0, hud.zoom);
        if (!mPerPx.isFinite || mPerPx <= 0) return const SizedBox.shrink();

        const steps = <double>[
          0.05,
          0.1,
          0.2,
          0.5,
          1,
          2,
          5,
          10,
          20,
          50,
          100,
          200,
          500,
          1000,
          2000,
          5000,
          10000,
          25000,
          50000,
        ];
        var chosenM = steps.first;
        var barPx = (chosenM / mPerPx).clamp(48.0, 120.0).toDouble();
        var found = false;
        for (final s in steps) {
          final px = s / mPerPx;
          if (px >= 48.0 && px <= 120.0) {
            chosenM = s;
            barPx = px;
            found = true;
            break;
          }
        }
        if (!found && steps.last / mPerPx < 48.0) {
          chosenM = steps.last;
          barPx = (chosenM / mPerPx).clamp(48.0, 120.0).toDouble();
        }

        final mLabel = chosenM >= 1000
            ? '${(chosenM / 1000).toStringAsFixed(chosenM % 1000 == 0 ? 0 : 1)} km'
            : chosenM < 1
                ? '${chosenM.toStringAsFixed(2)} m'
                : '${chosenM.toStringAsFixed(0)} m';
        final ftVal = chosenM * 3.280839895;
        final ftLabel = ftVal >= 100
            ? '${ftVal.toStringAsFixed(0)} ft'
            : '${ftVal.toStringAsFixed(1)} ft';

        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(
            color: Colors.black.withOpacity(0.68),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Colors.white24),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '$mLabel  |  $ftLabel',
                style: const TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 3),
              SizedBox(
                width: barPx,
                height: 6,
                child: const DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border(
                      left: BorderSide(color: Colors.cyanAccent, width: 2),
                      right: BorderSide(color: Colors.cyanAccent, width: 2),
                      bottom: BorderSide(color: Colors.cyanAccent, width: 2.5),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildTopHud() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.projectLocked)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            decoration: BoxDecoration(
              color: Colors.red.shade900.withOpacity(0.9),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.redAccent, width: 1.2),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.lock, size: 14, color: Colors.white),
                SizedBox(width: 4),
                Text(
                  'LOCKED',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),
        if (widget.layers.pendingGeoref != null) ...[
          const SizedBox(height: 6),
          _georefBanner(widget.layers.pendingGeoref!),
        ] else if (_activeDxfGeoref != null) ...[
          const SizedBox(height: 6),
          _dxfGeoreferencePanel(_activeDxfGeoref!),
        ] else if (_addingPoint) ...[
          const SizedBox(height: 6),
          _infoBanner(
            color: Colors.blueGrey.shade900,
            text: 'Tap the map to add a point',
            onClose: () => _safeSetState(() => _addingPoint = false),
          ),
        ] else if (_pickingMovePoint) ...[
          const SizedBox(height: 6),
          _infoBanner(
            color: Colors.amber.shade900,
            text: 'Tap nearest saved point to move',
            onClose: () => _safeSetState(() => _pickingMovePoint = false),
          ),
        ] else if (_pickingDeletePoint) ...[
          const SizedBox(height: 6),
          _infoBanner(
            color: Colors.red.shade900,
            text: 'Tap nearest saved point to delete',
            onClose: () => _safeSetState(() => _pickingDeletePoint = false),
          ),
        ] else if (_movingPointIdx != null) ...[
          const SizedBox(height: 6),
          _infoBanner(
            color: Colors.amber.shade900,
            text:
                'Tap map to move ${widget.savedNames[_movingPointIdx!]} to new position',
            onClose: () => _safeSetState(() => _movingPointIdx = null),
          ),
        ] else if (_tool == 'stakeout' && _stakeTarget != null) ...[
          const SizedBox(height: 6),
          _stakeoutBanner(),
        ] else if (_tool == 'plot') ...[
          const SizedBox(height: 6),
          _plotBanner(),
        ] else if (_tool == 'dist' || _tool == 'area' || _tool == 'rubber') ...[
          const SizedBox(height: 6),
          _measureBanner(),
        ],
      ],
    );
  }

  Widget _dxfGeoreferencePanel(MapLayer layer) {
    final pairs = layer.dxfControlPairs;
    return Container(
      constraints: const BoxConstraints(maxWidth: 330),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.deepPurple.shade900.withOpacity(0.94),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.cyanAccent),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'Georeference DXF • Pairs Added: ${pairs.length} / 10',
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
          ),
          Text(
            _pendingDxfSource == null
                ? 'Tap a DXF vertex (15 ft snap), then choose a saved GNSS point.'
                : 'Choose the saved GNSS/GPS target for this source vertex.',
            style: const TextStyle(fontSize: 10, color: Colors.white70),
          ),
          if (pairs.isNotEmpty)
            Wrap(
              spacing: 4,
              children: [
                for (var index = 0; index < pairs.length; index++)
                  InputChip(
                    label: Text('Pair ${index + 1}'),
                    onDeleted: () {
                      pairs.removeAt(index);
                      widget.layers.changed();
                      _safeSetState(() {});
                    },
                  ),
              ],
            ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: _cancelDxfGeoreference,
                child: const Text('Cancel'),
              ),
              const SizedBox(width: 4),
              ElevatedButton(
                onPressed: pairs.length < 2
                    ? null
                    : () => _applyDxfGeoreference(layer),
                child: const Text('Apply / Lock DXF'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _georefBanner(MapLayer pending) {
    final stepText = _georefCorner1 == null
        ? 'Georef "${pending.name}": Tap TOP-LEFT on map'
        : 'Georef "${pending.name}": Tap BOTTOM-RIGHT on map';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.deepPurple.shade900.withOpacity(0.92),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.cyanAccent),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              stepText,
              style:
                  const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 6),
          TextButton(
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: () => _placeGeorefAtCurrentView(pending),
            child: const Text(
              'Place Here',
              style: TextStyle(color: Colors.cyanAccent, fontSize: 11.5),
            ),
          ),
          IconButton(
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
            icon: const Icon(Icons.close, size: 18, color: Colors.white),
            onPressed: () {
              _georefCorner1 = null;
              widget.layers.remove(pending);
            },
          ),
        ],
      ),
    );
  }

  Widget _infoBanner({
    required Color color,
    required String text,
    required VoidCallback onClose,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withOpacity(0.92),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white30),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              text,
              style:
                  const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 6),
          InkWell(
            onTap: onClose,
            child: const Icon(Icons.close, size: 18),
          ),
        ],
      ),
    );
  }

  Widget _stakeoutBanner() {
    final target = _stakeTarget!;
    final rover = _roverLatLng;
    var details = 'Waiting for Rover fix...';
    if (rover != null) {
      final distM = SurveyUnits.haversineMeters(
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
      final ns = dN >= 0
          ? 'N ${dN.toStringAsFixed(2)}m'
          : 'S ${(-dN).toStringAsFixed(2)}m';
      final ew = dE >= 0
          ? 'E ${dE.toStringAsFixed(2)}m'
          : 'W ${(-dE).toStringAsFixed(2)}m';
      details =
          'Dist: ${distM.toStringAsFixed(2)}m (${(distM * 3.280839895).toStringAsFixed(1)}ft)  •  ${brg.toStringAsFixed(1)}°\nMove: $ns  |  $ew';
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.orange.shade900.withOpacity(0.92),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.orangeAccent),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.flag, size: 18, color: Colors.yellowAccent),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              'Stakeout $_stakeLabel\n$details',
              style:
                  const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
            ),
          ),
          if (_stakeIdx == null &&
              _cogoTarget != null &&
              !widget.projectLocked) ...[
            const SizedBox(width: 6),
            InkWell(
              onTap: () {
                widget.onAddManualPoint(
                  _cogoLabel ?? 'COGO_PT',
                  target.latitude,
                  target.longitude,
                );
                _showMsg('COGO target saved to points');
              },
              child: const Padding(
                padding: EdgeInsets.all(2),
                child: Icon(Icons.save, size: 18, color: Colors.greenAccent),
              ),
            ),
          ],
          const SizedBox(width: 6),
          InkWell(
            onTap: () => _safeSetState(() {
              _tool = '';
              _stakeIdx = null;
              _cogoTarget = null;
            }),
            child: const Icon(Icons.close, size: 18),
          ),
        ],
      ),
    );
  }

  Widget _measureBanner() {
    String summary;
    if (_tool == 'rubber') {
      final modeLabel =
          _rubberRecordedPointsOnly ? 'Magnet 15 ft' : 'Random';
      summary = _measurePts.length < 2
          ? 'Rubber-Band ON ($modeLabel) • ${_measurePts.length}/5 pts • Feet'
          : 'Rubber-Band ON ($modeLabel) • ${_measurePts.length}/5 pts • '
                '${(_polylineLengthMeters(_measurePts) * 3.280839895).toStringAsFixed(2)} ft';
    } else if (_tool == 'area') {
      if (_measurePts.length < 3) {
        summary = 'Area Mode: Tap ${3 - _measurePts.length}+ corners on map';
      } else {
        final sqM = _polygonAreaSqM(_measurePts);
        final perim =
            _polylineLengthMeters([..._measurePts, _measurePts.first]);
        summary =
            'Area: ${sqM.toStringAsFixed(2)} m² | ${SurveyUnits.formatArea(sqM)}\nPerimeter: ${perim.toStringAsFixed(2)} m (${(perim * 3.280839895).toStringAsFixed(1)} ft)';
      }
    } else {
      if (_measurePts.length < 2) {
        summary = 'Distance Mode: Tap points on map to measure';
      } else {
        final dM = _polylineLengthMeters(_measurePts);
        summary =
            'Distance: ${dM.toStringAsFixed(2)} m  |  ${(dM * 3.280839895).toStringAsFixed(2)} ft';
      }
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.teal.shade900.withOpacity(0.92),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.cyanAccent),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              summary,
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
            ),
          ),
          if (_measurePts.isNotEmpty) ...[
            const SizedBox(width: 6),
            InkWell(
              onTap: () => _safeSetState(() {
                _measurePts.removeLast();
                _rubberSnapIndicator =
                    _measurePts.isEmpty ? null : _measurePts.last;
              }),
              child: const Padding(
                padding: EdgeInsets.all(2),
                child: Icon(Icons.undo, size: 18, color: Colors.amberAccent),
              ),
            ),
            InkWell(
              onTap: () {
                if (_tool == 'rubber') {
                  _clearAndStopRubberBand();
                } else {
                  _safeSetState(() => _measurePts.clear());
                }
              },
              child: const Padding(
                padding: EdgeInsets.all(2),
                child: Icon(
                  Icons.delete_outline,
                  size: 18,
                  color: Colors.redAccent,
                ),
              ),
            ),
          ],
          if (_drawingFeatureName != null &&
              _measurePts.length >= (_drawingFeatureIsPolygon ? 3 : 2))
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Save ${_drawingFeatureName!}',
              onPressed: _saveMeasurementFeature,
              icon: const Icon(
                Icons.save,
                size: 18,
                color: Colors.greenAccent,
              ),
            ),
          const SizedBox(width: 4),
          InkWell(
            onTap: () {
              if (_tool == 'rubber') {
                _clearAndStopRubberBand();
              } else {
                _safeSetState(() {
                  _measurePts.clear();
                  _drawingFeatureName = null;
                  _drawingFeatureRemarks = '';
                  _tool = '';
                });
              }
            },
            child: const Icon(Icons.close, size: 18),
          ),
        ],
      ),
    );
  }

  Widget _buildCompass() {
    return GestureDetector(
      onTap: _resetNorth,
      child: Container(
        width: 46,
        height: 46,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.black.withOpacity(0.72),
          border: Border.all(color: Colors.cyanAccent.withOpacity(0.6)),
        ),
        child: ValueListenableBuilder<
            ({LatLng center, double zoom, double rotation})>(
          valueListenable: _cameraHudNotifier,
          builder: (context, hud, child) => Transform.rotate(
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
                  color: Colors.redAccent,
                  height: 1.0,
                ),
              ),
              Icon(Icons.navigation, size: 22, color: Colors.white),
            ],
          ),
        ),
      ),
    );
  }

  Widget _floatBtn({
    required IconData icon,
    required String tip,
    required VoidCallback onTap,
    Color color = Colors.white,
    String? badge,
    bool active = false,
    double size = 40,
    double iconSize = 20,
  }) {
    return Tooltip(
      message: tip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: active
                ? Colors.cyanAccent.withOpacity(0.24)
                : Colors.black.withOpacity(0.72),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: active ? Colors.cyanAccent : Colors.white24,
            ),
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              Icon(icon, size: iconSize, color: color),
              if (badge != null)
                Positioned(
                  right: 3,
                  top: 3,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.cyanAccent,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      badge,
                      style: const TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.bold,
                        color: Colors.black,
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

  Widget _buildRightFloatingMenu() {
    final hasEditableLayer = _hasCadPdfOrVectorLayer;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_menuExpanded) ...[
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => _safeSetState(() => _menuExpanded = false),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.black87,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Colors.white24),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.close, size: 14, color: Colors.white70),
                    SizedBox(width: 4),
                    Text(
                      'Close',
                      style: TextStyle(fontSize: 10, color: Colors.white70),
                    ),
                  ],
                ),
              ),
            ),
          ),
          _speedDialAction(
            Icons.square_foot,
            'Open Bhu Meter',
            () {
              _safeSetState(() => _menuExpanded = false);
              widget.onOpenBhuMeter();
            },
            color: Colors.cyanAccent,
          ),
          _speedDialAction(
            Icons.ads_click,
            'Snap ${_snapEnabled ? 'On' : 'Off'}',
            () => _safeSetState(() => _snapEnabled = !_snapEnabled),
          ),
          _speedDialAction(
            Icons.gps_fixed,
            'Record Using GPS',
            () {
              _safeSetState(() => _menuExpanded = false);
              widget.onRecordPoint();
            },
          ),
          _speedDialAction(
            Icons.layers,
            widget.layers.layers.isEmpty
                ? 'Active Layer'
                : widget.layers.layers.last.name,
            () {
              _safeSetState(() => _menuExpanded = false);
              _openCompactLayersDialog();
            },
          ),
          if (hasEditableLayer) ...[
            _speedDialAction(
              Icons.open_with,
              'Move Point',
              _choosePointToMove,
            ),
            _speedDialAction(
              Icons.delete_outline,
              'Delete Point',
              _choosePointToDelete,
            ),
            _speedDialAction(Icons.add_location_alt, 'Add Point', () {
              if (widget.projectLocked) {
                _showLockedWarning();
                return;
              }
              _safeSetState(() {
                _menuExpanded = false;
                _pickingMovePoint = false;
                _pickingDeletePoint = false;
                _movingPointIdx = null;
                _addingPoint = true;
              });
              _showMsg('Tap the map to add a point');
            }),
          ],
          _speedDialAction(
            Icons.pentagon_outlined,
            'Measure Area',
            () => activateTool('area'),
            color: _tool == 'area' ? Colors.greenAccent : Colors.white,
            active: _tool == 'area',
          ),
          _speedDialAction(
            Icons.touch_app,
            'Plot Area (Dismil)',
            () => activateTool('plot'),
            color: _tool == 'plot' ? Colors.greenAccent : Colors.white,
            active: _tool == 'plot',
          ),
          _speedDialAction(
            Icons.navigation,
            'Stakeout Point',
            _choosePointForStakeout,
            color: Colors.lightBlueAccent,
            active: _tool == 'stakeout',
          ),
          _speedDialAction(
            Icons.linear_scale,
            _tool == 'rubber' ? 'Rubber-Band (ON)' : 'Rubber-Band',
            () => activateTool('rubber'),
            color: _tool == 'rubber' ? Colors.cyanAccent : Colors.white,
            active: _tool == 'rubber',
          ),
        ] else
          _floatBtn(
            icon: Icons.edit,
            tip: 'Survey tools',
            color: Colors.lightBlueAccent,
            size: 52,
            iconSize: 28,
            onTap: () => _safeSetState(() => _menuExpanded = true),
          ),
      ],
    );
  }

  Widget _speedDialAction(
    IconData icon,
    String label,
    VoidCallback onTap, {
    Color color = Colors.white,
    bool active = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            constraints: const BoxConstraints(maxWidth: 140),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
            decoration: BoxDecoration(
              color: Colors.black87,
              borderRadius: BorderRadius.circular(5),
            ),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 10),
            ),
          ),
          const SizedBox(width: 5),
          _floatBtn(
            icon: icon,
            tip: label,
            color: widget.projectLocked &&
                    (label == 'Move Point' ||
                        label == 'Delete Point' ||
                        label == 'Add Point')
                ? Colors.white38
                : color,
            active: active,
            onTap: onTap,
          ),
        ],
      ),
    );
  }

  Future<int?> _choosePoint() => showDialog<int>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Select Point'),
      content: SizedBox(
        width: 300,
        height: 260,
        child: ListView.builder(
          itemCount: widget.savedPoints.length,
          itemBuilder: (ctx, i) => ListTile(
            dense: true,
            title: Text(
              i < widget.savedNames.length ? widget.savedNames[i] : 'P${i + 1}',
            ),
            onTap: () => Navigator.pop(ctx, i),
          ),
        ),
      ),
    ),
  );

  void _choosePointToMove() {
    if (widget.projectLocked) {
      _showLockedWarning();
      return;
    }
    if (widget.savedPoints.isEmpty) {
      _showMsg('No saved points to move.');
      return;
    }
    _safeSetState(() {
      _menuExpanded = false;
      _pickingMovePoint = true;
      _pickingDeletePoint = false;
      _addingPoint = false;
      _movingPointIdx = null;
      _rubberSnapIndicator = null;
      _tool = '';
    });
    _showMsg('Tap nearest saved point to move');
  }

  void _choosePointToDelete() {
    if (widget.projectLocked) {
      _showLockedWarning();
      return;
    }
    if (widget.savedPoints.isEmpty) {
      _showMsg('No saved points to delete.');
      return;
    }
    _safeSetState(() {
      _menuExpanded = false;
      _pickingDeletePoint = true;
      _pickingMovePoint = false;
      _addingPoint = false;
      _movingPointIdx = null;
      _rubberSnapIndicator = null;
      _tool = '';
    });
    _showMsg('Tap nearest saved point to delete');
  }

  Future<void> _choosePointForStakeout() async {
    _safeSetState(() => _menuExpanded = false);
    if (widget.savedPoints.isEmpty) {
      _showMsg('No saved points for stakeout.');
      return;
    }
    final idx = await _choosePoint();
    if (idx == null || idx >= widget.savedPoints.length) return;
    final name = idx < widget.savedNames.length
        ? widget.savedNames[idx]
        : 'P${idx + 1}';
    _safeSetState(() {
      _tool = 'stakeout';
      _stakeIdx = idx;
      _cogoTarget = null;
      _pickingMovePoint = false;
      _pickingDeletePoint = false;
      _addingPoint = false;
      _movingPointIdx = null;
      _rubberSnapIndicator = null;
    });
    widget.onSpeak('Stakeout $name');
  }

  Widget _buildZoomCluster() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.black.withOpacity(0.75),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white24),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _zoomClusterBtn(
            Icons.add,
            'Zoom In (long-press for presets)',
            _zoomIn,
            onLongPress: _showZoomPresets,
          ),
          const Divider(height: 1, color: Colors.white24),
          _zoomClusterBtn(Icons.remove, 'Zoom Out', _zoomOut),
          const Divider(height: 1, color: Colors.white24),
          _zoomClusterBtn(Icons.fit_screen, 'Zoom to Fit', _zoomToFit),
          const Divider(height: 1, color: Colors.white24),
          _zoomClusterBtn(
            Icons.my_location,
            'Center on Rover',
            _centerOnRover,
            color: _followGps ? Colors.cyanAccent : Colors.white,
          ),
        ],
      ),
    );
  }

  Widget _zoomClusterBtn(
    IconData icon,
    String tip,
    VoidCallback onTap, {
    Color color = Colors.white,
    VoidCallback? onLongPress,
  }) {
    return Tooltip(
      message: tip,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: SizedBox(
          width: 42,
          height: 38,
          child: Icon(icon, size: 20, color: color),
        ),
      ),
    );
  }

  List<Marker> _segmentLabels(List<LatLng> pts, bool closed, Color color) {
    final labels = <Marker>[];
    if (pts.length < 2) return labels;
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
          width: 74,
          height: 18,
          rotate: true,
          child: Container(
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Colors.black.withOpacity(0.75),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: color.withOpacity(0.7), width: 0.7),
            ),
            child: Text(
              '${d.toStringAsFixed(2)}m',
              style: TextStyle(
                fontSize: 9.5,
                color: color,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ),
      );
    }
    return labels;
  }

  Marker _alignedDistanceLabel(LatLng start, LatLng end) {
    final latitudeRadians =
        (start.latitude + end.latitude) * 0.5 * math.pi / 180.0;
    final dx = (end.longitude - start.longitude) * math.cos(latitudeRadians);
    final dy = -(end.latitude - start.latitude);
    var angle = math.atan2(dy, dx) - _currentRotation * math.pi / 180.0;
    while (angle > math.pi) {
      angle -= 2 * math.pi;
    }
    while (angle < -math.pi) {
      angle += 2 * math.pi;
    }
    if (angle > math.pi / 2) angle -= math.pi;
    if (angle < -math.pi / 2) angle += math.pi;
    final distanceMeters = SurveyUnits.haversineMeters(
      start.latitude,
      start.longitude,
      end.latitude,
      end.longitude,
    );
    final distanceLabel = distanceMeters >= 1000
        ? '${(distanceMeters / 1000).toStringAsFixed(2)} km'
        : _formatFeetInches(distanceMeters);
    return Marker(
      point: LatLng(
        (start.latitude + end.latitude) * 0.5,
        (start.longitude + end.longitude) * 0.5,
      ),
      width: 132,
      height: 24,
      child: Transform.rotate(
        angle: angle,
        child: Center(
          child: Text(
            distanceLabel,
            maxLines: 1,
            style: TextStyle(
              fontSize: 11,
              color: Colors.white,
              fontWeight: FontWeight.bold,
              shadows: const [
                Shadow(color: Colors.black, blurRadius: 3),
                Shadow(color: Colors.black, blurRadius: 6),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _formatFeetInches(double meters) {
    final totalInches = (meters * 39.37007874).round();
    final feet = totalInches ~/ 12;
    final inches = totalInches % 12;
    return '$feet\' $inches"';
  }

  List<Widget> _buildMapLayers() {
    final rover = _roverLatLng;
    final stakeTarget = _stakeTarget;

    final rubberLines = <Polyline>[];
    final rubberLabels = <Marker>[];
    if (_tool == 'rubber' && rover != null) {
      final rubberPts =
          _rubberAuto ? _nearestFileVertices(rover, 5) : _measurePts;
      for (final point in rubberPts) {
        rubberLines.add(
          Polyline(
            points: [rover, point],
            color: Colors.cyanAccent,
            strokeWidth: 2.5,
          ),
        );
        rubberLabels.add(_alignedDistanceLabel(rover, point));
      }
    }

    final measureLabels = (_tool == 'dist' || _tool == 'area')
        ? _segmentLabels(
            _measurePts,
            _tool == 'area' && _measurePts.length >= 3,
            _tool == 'area' ? Colors.greenAccent : Colors.cyanAccent,
          )
        : const <Marker>[];

    final vectorLayers = <Widget>[];
    for (final layer in widget.layers.layers) {
      if (!layer.visible || layer.kind != LayerKind.vector) continue;
      vectorLayers.add(
        _GpuSpatialVectorLayer(
          key: ValueKey<int>(layer.id),
          layer: layer,
          lowPowerMode:
              widget.lowPowerMode || widget.layers.lowPowerVectorThrottleActive,
        ),
      );
    }

    return [
      if (widget.layers.baseMapMode == 0)
        TileLayer(
          urlTemplate:
              'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}',
          maxNativeZoom: 20,
          maxZoom: _maxMapZoom,
          tileProvider: NetworkTileProvider(),
        )
      else
        TileLayer(
          urlTemplate:
              'https://mt1.google.com/vt/lyrs=y&x={x}&y={y}&z={z}',
          userAgentPackageName: 'com.mfplus.survey',
          maxNativeZoom: 20,
          maxZoom: _maxMapZoom,
          tileProvider: NetworkTileProvider(),
        ),

      // Imported MBTiles
      for (final l in widget.layers.layers)
        if (l.visible && l.kind == LayerKind.tiles && l.provider != null)
          TileLayer(
            tileProvider: l.provider!,
            minNativeZoom: (l.tiles?.minZoom ?? 0).clamp(0, 22),
            maxNativeZoom: (l.tiles?.maxZoom ?? 19).clamp(
              (l.tiles?.minZoom ?? 0).clamp(0, 22),
              22,
            ),
            maxZoom: _maxMapZoom,
            tileBuilder: l.opacity >= 0.99
                ? null
                : (context, tileWidget, tile) =>
                    Opacity(opacity: l.opacity, child: tileWidget),
          ),

      // Imported Images / PDFs
      for (final l in widget.layers.layers)
        if (l.visible &&
              widget.layers.showPhotos &&
              l.kind == LayerKind.image &&
            l.image != null &&
            l.imageBounds != null)
          OverlayImageLayer(
            overlayImages: [
              RotatedOverlayImage(
                topLeftCorner:
                    l.imageTopLeft ?? l.imageBounds!.northWest,
                bottomLeftCorner:
                    l.imageBottomLeft ?? l.imageBounds!.southWest,
                bottomRightCorner:
                    l.imageBottomRight ?? l.imageBounds!.southEast,
                imageProvider: l.image!,
                opacity: l.opacity,
                gaplessPlayback: true,
                filterQuality: FilterQuality.none,
              ),
            ],
          ),

      for (final l in widget.layers.layers)
        if (l.visible &&
            l.showImageVectorTrace &&
            l.kind == LayerKind.image &&
            l.lines.isNotEmpty)
          PolylineLayer(
            polylines: l.lines,
            simplificationTolerance: _currentZoom < 16 ? 0.8 : 0.3,
          ),

      if (widget.layers.showPhotos)
        MarkerLayer(
          markers: [
            for (final layer in widget.layers.layers)
              if (layer.visible &&
                  layer.kind == LayerKind.image &&
                  layer.name.startsWith('Photo_') &&
                  layer.extent != null)
                Marker(
                  point: LatLng(
                    (layer.extent!.southWest.latitude +
                            layer.extent!.northEast.latitude) /
                        2,
                    (layer.extent!.southWest.longitude +
                            layer.extent!.northEast.longitude) /
                        2,
                  ),
                  width: 34,
                  height: 38,
                  child: GestureDetector(
                    onTap: () => _openPhotoPreview(layer),
                    child: const CircleAvatar(
                      backgroundColor: Colors.deepPurple,
                      child: Icon(
                        Icons.photo_camera,
                        color: Colors.white,
                        size: 19,
                      ),
                    ),
                  ),
                ),
          ],
        ),

      // Imported Vectors (DXF / KML / GeoJSON) — labels drawn on Canvas with LRU cache
      ...vectorLayers,

      // Track recording line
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

      if (_tool == 'plot' && _plotRing.length >= 3)
        PolygonLayer(
          polygons: [
            Polygon(
              points: _plotRing,
              color: Colors.greenAccent.withOpacity(0.28),
              borderColor: Colors.greenAccent,
              borderStrokeWidth: 3.0,
            ),
          ],
        ),
      if (rubberLines.isNotEmpty) PolylineLayer(polylines: rubberLines),
      if (rubberLabels.isNotEmpty) MarkerLayer(markers: rubberLabels),
      if (_tool == 'rubber' &&
          _rubberRecordedPointsOnly &&
          (_rubberSnapIndicator != null || _measurePts.isNotEmpty))
        MarkerLayer(
          markers: [
            for (final pt in <LatLng>{
              ..._measurePts,
              if (_rubberSnapIndicator != null) _rubberSnapIndicator!,
            })
              Marker(
                point: pt,
                width: 24,
                height: 24,
                child: IgnorePointer(
                  child: Container(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: Colors.yellowAccent,
                        width: 2.2,
                      ),
                    ),
                    child: Center(
                      child: Container(
                        width: 6,
                        height: 6,
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          color: Colors.yellowAccent,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),

      // Distance / Area measurement overlays
      if (_tool == 'area' && _measurePts.length >= 3)
        PolygonLayer(
          polygons: [
            Polygon(
              points: _measurePts,
              color: Colors.greenAccent.withOpacity(0.22),
              borderColor: Colors.greenAccent,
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
              color: _tool == 'area' ? Colors.greenAccent : Colors.cyanAccent,
              strokeWidth: 3.0,
            ),
          ],
        ),
      if (measureLabels.isNotEmpty) MarkerLayer(markers: measureLabels),
      if (_measurePts.isNotEmpty)
        CircleLayer(
          circles: [
            for (final mp in _measurePts)
              CircleMarker(
                point: mp,
                radius: 5,
                color: Colors.yellowAccent,
                borderColor: Colors.black,
                borderStrokeWidth: 1.5,
              ),
          ],
        ),

      // Stakeout guide line & target
      if (stakeTarget != null && rover != null)
        PolylineLayer(
          polylines: [
            Polyline(
              points: [rover, stakeTarget],
              color: Colors.orangeAccent,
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
              width: 90,
              height: 46,
              rotate: true,
              alignment: Alignment.topCenter,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.orange.shade900,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      _stakeLabel,
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const Icon(Icons.flag, color: Colors.orangeAccent, size: 26),
                ],
              ),
            ),
          ],
        ),

      // Georef corner 1 marker
      if (_georefCorner1 != null)
        MarkerLayer(
          markers: [
            Marker(
              point: _georefCorner1!,
              width: 34,
              height: 34,
              rotate: true,
              child: Container(
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.deepPurpleAccent,
                  border: Border.all(color: Colors.white, width: 2),
                ),
                child: const Text(
                  'TL',
                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold),
                ),
              ),
            ),
          ],
        ),

      // Saved survey points
      if (widget.savedPoints.isNotEmpty)
        MarkerLayer(
          markers: [
            for (var i = 0; i < widget.savedPoints.length; i++)
              Marker(
                point: widget.savedPoints[i],
                width: 76,
                height: 42,
                rotate: true,
                child: IgnorePointer(
                  ignoring: _tool == 'rubber' ||
                      _pickingMovePoint ||
                      _pickingDeletePoint ||
                      _addingPoint ||
                      _movingPointIdx != null ||
                      _tool == 'area' ||
                      _tool == 'plot',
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
                                ? Colors.orange.shade900
                                : Colors.black.withOpacity(0.75),
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: _stakeIdx == i
                                  ? Colors.orangeAccent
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
                            style: const TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Container(
                          width: 12,
                          height: 12,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: _stakeIdx == i
                                ? Colors.orangeAccent
                                : Colors.yellowAccent,
                            border: Border.all(color: Colors.black, width: 1.8),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),

      if (_searchHighlight != null)
        MarkerLayer(
          markers: [
            Marker(
              point: _searchHighlight!,
              width: 42,
              height: 42,
              child: Container(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.orangeAccent, width: 3),
                  color: Colors.orangeAccent.withOpacity(0.18),
                ),
                child: const Center(
                  child: Icon(
                    Icons.search,
                    size: 18,
                    color: Colors.orangeAccent,
                  ),
                ),
              ),
            ),
          ],
        ),

      // Rover accuracy circle + position crosshair
      if (rover != null && widget.fix.hAcc < 90.0)
        CircleLayer(
          circles: [
            CircleMarker(
              point: rover,
              radius: widget.fix.hAcc.clamp(0.05, 50.0),
              useRadiusInMeter: true,
              color: Colors.cyanAccent.withOpacity(0.16),
              borderColor: widget.statusColor.withOpacity(0.7),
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
                  color: widget.statusColor.withOpacity(0.25),
                  border: Border.all(color: widget.statusColor, width: 2.2),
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
            backgroundColor: const Color(0xFF0E131B),
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
            ),
            onMapReady: () {
              _ready = true;
              if (widget.layers.focus != null) {
                _lastFocusNonce = widget.layers.focusNonce;
                _fitBoundsSafe(widget.layers.focus!);
              } else {
                final rover = _roverLatLng;
                if (rover != null) {
                  _map.move(rover, _currentZoom);
                  _currentCenter = rover;
                }
              }
              _safeSetState(() {});
            },
            onPositionChanged: (MapCamera camera, bool hasGesture) {
              final crossedTraceLod = (_currentZoom < 16.0) != (camera.zoom < 16.0);
              final followChanged = hasGesture && _followGps;
              _currentCenter = camera.center;
              _currentZoom = camera.zoom;
              _currentRotation = camera.rotation;
              if (followChanged) {
                _followGps = false;
              }
              _notifyCameraHud();
              if (followChanged ||
                  (crossedTraceLod &&
                      widget.layers.layers.any(
                        (l) =>
                            l.visible &&
                            l.showImageVectorTrace &&
                            l.kind == LayerKind.image &&
                            l.lines.isNotEmpty,
                      ))) {
                _safeSetState(() {});
              }
            },
            onTap: (TapPosition tapPosition, LatLng point) =>
                _handleMapTap(point),
          ),
          children: _buildMapLayers(),
        ),

        // Top-left HUD (coords, LOCKED badge, active tool/georef banners)
        Positioned(
          top: 10,
          left: 10,
          right: 66,
          child: _buildTopHud(),
        ),

        // Top-right Live Compass
        Positioned(
          top: 10,
          right: 10,
          child: _buildCompass(),
        ),

        // Right-side Floating Import / Layer / Measure Menu (safe gap above zoom)
        Positioned(
          top: 64,
          bottom: 176,
          right: 10,
          child: Align(
            alignment: Alignment.bottomRight,
            child: SingleChildScrollView(
              reverse: true,
              child: _buildRightFloatingMenu(),
            ),
          ),
        ),

        // Bottom-left Dynamic Scale Bar
        Positioned(
          left: 10,
          bottom: 60,
          child: _scaleBar(),
        ),

        Positioned(
          left: 10,
          bottom: 112,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.black.withOpacity(0.72),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: ValueListenableBuilder<
                  ({LatLng center, double zoom, double rotation})>(
                valueListenable: _cameraHudNotifier,
                builder: (context, hud, _) => Text(
                  'Z: ${hud.zoom.toStringAsFixed(1)}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        ),

        // Bottom-right Compact Zoom Cluster (+, -, Fit, Rover)
        Positioned(
          right: 10,
          bottom: 12,
          child: _buildZoomCluster(),
        ),

      ],
    );
  }
}