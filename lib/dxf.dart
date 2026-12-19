import 'dart:math';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui';

import 'package:latlong2/latlong.dart';

import 'utm.dart';

class DxfData {
  final List<List<Offset>> lines;
  final double minX, minY, maxX, maxY;
  final List<DxfText> texts;
  final VectorSegmentIndex segmentIndex;
  final SpatialBoundsIndex textIndex;
  final List<List<LatLng>> convertedLines;
  final VectorSegmentIndex? convertedSegmentIndex;

  DxfData(
    this.lines,
    this.minX,
    this.minY,
    this.maxX,
    this.maxY, [
    this.texts = const [],
    VectorSegmentIndex? segmentIndex,
    SpatialBoundsIndex? textIndex,
  ], {
    this.convertedLines = const [],
    this.convertedSegmentIndex,
  })  : segmentIndex = segmentIndex ?? VectorSegmentIndex.fromPaths(lines),
        textIndex = textIndex ??
            SpatialBoundsIndex.fromPoints([
              for (final text in texts)
                [text.position.dx, text.position.dy],
            ]);

  factory DxfData.fromTransfer(Map<String, Object?> data) {
    final flatLines = data['lines']! as List;
    final lines = <List<Offset>>[];
    for (final raw in flatLines) {
      final values = raw as Float64List;
      final line = <Offset>[];
      for (var i = 0; i + 1 < values.length; i += 2) {
        line.add(Offset(values[i], values[i + 1]));
      }
      lines.add(line);
    }
    final texts = <DxfText>[
      for (final raw in data['texts']! as List)
        DxfText(
          Offset(
            (raw as List<Object>)[0] as double,
            (raw as List<Object>)[1] as double,
          ),
          (raw as List<Object>)[2] as String,
        ),
    ];
    final convertedLines = <List<LatLng>>[];
    final rawConverted = data['convertedLines'] as List?;
    if (rawConverted != null) {
      for (final raw in rawConverted) {
        final values = raw as Float64List;
        final line = <LatLng>[];
        for (var i = 0; i + 1 < values.length; i += 2) {
          line.add(LatLng(values[i + 1], values[i]));
        }
        convertedLines.add(line);
      }
    }
    final convertedSegmentIndexData =
        data['convertedSegmentIndex'] as Map<String, Object?>?;
    return DxfData(
      lines,
      data['minX']! as double,
      data['minY']! as double,
      data['maxX']! as double,
      data['maxY']! as double,
      texts,
      VectorSegmentIndex.fromTransfer(
        data['segmentIndex']! as Map<String, Object?>,
      ),
      SpatialBoundsIndex.fromTransfer(
        data['textIndex']! as Map<String, Object?>,
      ),
      convertedLines: convertedLines,
      convertedSegmentIndex: convertedSegmentIndexData == null
          ? null
          : VectorSegmentIndex.fromTransfer(convertedSegmentIndexData),
    );
  }
}

class DxfText {
  const DxfText(this.position, this.text);

  final Offset position;
  final String text;
}

class _RTreeNode {
  const _RTreeNode({
    required this.minX,
    required this.minY,
    required this.maxX,
    required this.maxY,
    required this.children,
    required this.isLeaf,
  });

  final double minX;
  final double minY;
  final double maxX;
  final double maxY;
  final List<int> children;
  final bool isLeaf;
}

class SpatialBoundsIndex {
  SpatialBoundsIndex._(this._bounds, this._nodes, this._root);

  static const int _fanout = 16;
  final Float64List _bounds;
  final List<_RTreeNode> _nodes;
  final int? _root;

  factory SpatialBoundsIndex.fromBounds(Float64List bounds) {
    final itemCount = bounds.length ~/ 4;
    final validIds = <int>[
      for (var id = 0; id < itemCount; id++)
        if (_validBox(bounds, id)) id,
    ];
    if (validIds.isEmpty) {
      return SpatialBoundsIndex._(bounds, const [], null);
    }

    final nodes = <_RTreeNode>[];
    var level = _makeLeaves(validIds, bounds, nodes);
    var axis = 0;
    while (level.length > 1) {
      level.sort(
        (a, b) => _center(nodes[a], axis).compareTo(_center(nodes[b], axis)),
      );
      final next = <int>[];
      for (var offset = 0; offset < level.length; offset += _fanout) {
        final children = level.skip(offset).take(_fanout).toList();
        next.add(_appendParent(nodes, children));
      }
      level = next;
      axis ^= 1;
    }
    return SpatialBoundsIndex._(bounds, nodes, level.single);
  }

  factory SpatialBoundsIndex.fromPoints(Iterable<List<double>> points) {
    final bounds = <double>[];
    for (final point in points) {
      if (point.length < 2 ||
          !point[0].isFinite ||
          !point[1].isFinite) {
        bounds.addAll([double.nan, double.nan, double.nan, double.nan]);
      } else {
        bounds.addAll([point[0], point[1], point[0], point[1]]);
      }
    }
    return SpatialBoundsIndex.fromBounds(Float64List.fromList(bounds));
  }

  factory SpatialBoundsIndex.fromTransfer(Map<String, Object?> data) {
    final bounds = data['bounds']! as Float64List;
    final nodeBounds = data['nodeBounds']! as Float64List;
    final starts = data['starts']! as Int32List;
    final counts = data['counts']! as Int32List;
    final leafFlags = data['leafFlags']! as Uint8List;
    final children = data['children']! as Int32List;
    final nodes = <_RTreeNode>[];
    for (var index = 0; index < starts.length; index++) {
      final boundsOffset = index * 4;
      final start = starts[index];
      final childEnd = start + counts[index];
      nodes.add(
        _RTreeNode(
          minX: nodeBounds[boundsOffset],
          minY: nodeBounds[boundsOffset + 1],
          maxX: nodeBounds[boundsOffset + 2],
          maxY: nodeBounds[boundsOffset + 3],
          children: children.sublist(start, childEnd),
          isLeaf: leafFlags[index] == 1,
        ),
      );
    }
    final root = data['root']! as int;
    return SpatialBoundsIndex._(bounds, nodes, root < 0 ? null : root);
  }

  Map<String, Object?> toTransfer() {
    final nodeBounds = Float64List(_nodes.length * 4);
    final starts = Int32List(_nodes.length);
    final counts = Int32List(_nodes.length);
    final leafFlags = Uint8List(_nodes.length);
    final children = <int>[];
    for (var index = 0; index < _nodes.length; index++) {
      final node = _nodes[index];
      final offset = index * 4;
      nodeBounds[offset] = node.minX;
      nodeBounds[offset + 1] = node.minY;
      nodeBounds[offset + 2] = node.maxX;
      nodeBounds[offset + 3] = node.maxY;
      starts[index] = children.length;
      counts[index] = node.children.length;
      leafFlags[index] = node.isLeaf ? 1 : 0;
      children.addAll(node.children);
    }
    return {
      'bounds': _bounds,
      'nodeBounds': nodeBounds,
      'starts': starts,
      'counts': counts,
      'leafFlags': leafFlags,
      'children': Int32List.fromList(children),
      'root': _root ?? -1,
    };
  }

  static List<int> _makeLeaves(
    List<int> ids,
    Float64List bounds,
    List<_RTreeNode> nodes,
  ) {
    ids.sort((a, b) => _centerOf(bounds, a, 0).compareTo(_centerOf(bounds, b, 0)));
    final leaves = <int>[];
    for (var offset = 0; offset < ids.length; offset += _fanout) {
      final children = ids.skip(offset).take(_fanout).toList();
      var minX = double.infinity;
      var minY = double.infinity;
      var maxX = double.negativeInfinity;
      var maxY = double.negativeInfinity;
      for (final id in children) {
        final base = id * 4;
        minX = min(minX, bounds[base]);
        minY = min(minY, bounds[base + 1]);
        maxX = max(maxX, bounds[base + 2]);
        maxY = max(maxY, bounds[base + 3]);
      }
      nodes.add(
        _RTreeNode(
          minX: minX,
          minY: minY,
          maxX: maxX,
          maxY: maxY,
          children: children,
          isLeaf: true,
        ),
      );
      leaves.add(nodes.length - 1);
    }
    return leaves;
  }

  static int _appendParent(List<_RTreeNode> nodes, List<int> children) {
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;
    for (final childId in children) {
      final child = nodes[childId];
      minX = min(minX, child.minX);
      minY = min(minY, child.minY);
      maxX = max(maxX, child.maxX);
      maxY = max(maxY, child.maxY);
    }
    nodes.add(
      _RTreeNode(
        minX: minX,
        minY: minY,
        maxX: maxX,
        maxY: maxY,
        children: children,
        isLeaf: false,
      ),
    );
    return nodes.length - 1;
  }

  static double _center(_RTreeNode node, int axis) =>
      axis == 0 ? node.minX + (node.maxX - node.minX) / 2 : node.minY + (node.maxY - node.minY) / 2;

  static double _centerOf(Float64List bounds, int id, int axis) {
    final base = id * 4;
    final minValue = bounds[base + axis];
    final maxValue = bounds[base + axis + 2];
    return minValue + (maxValue - minValue) / 2;
  }

  static bool _validBox(Float64List bounds, int id) {
    final base = id * 4;
    return bounds[base].isFinite &&
        bounds[base + 1].isFinite &&
        bounds[base + 2].isFinite &&
        bounds[base + 3].isFinite &&
        bounds[base] <= bounds[base + 2] &&
        bounds[base + 1] <= bounds[base + 3];
  }

  List<int> query(double minX, double minY, double maxX, double maxY) {
    final root = _root;
    if (root == null ||
        !minX.isFinite ||
        !minY.isFinite ||
        !maxX.isFinite ||
        !maxY.isFinite ||
        minX > maxX ||
        minY > maxY) {
      return const [];
    }
    final matches = <int>[];
    final pending = <int>[root];
    while (pending.isNotEmpty) {
      final node = _nodes[pending.removeLast()];
      if (!_overlaps(node.minX, node.minY, node.maxX, node.maxY,
          minX, minY, maxX, maxY)) {
        continue;
      }
      if (node.isLeaf) {
        for (final id in node.children) {
          final base = id * 4;
          if (_overlaps(
            _bounds[base],
            _bounds[base + 1],
            _bounds[base + 2],
            _bounds[base + 3],
            minX,
            minY,
            maxX,
            maxY,
          )) {
            matches.add(id);
          }
        }
      } else {
        pending.addAll(node.children);
      }
    }
    return matches;
  }

  static bool _overlaps(
    double aMinX,
    double aMinY,
    double aMaxX,
    double aMaxY,
    double bMinX,
    double bMinY,
    double bMaxX,
    double bMaxY,
  ) =>
      aMinX <= bMaxX &&
      aMaxX >= bMinX &&
      aMinY <= bMaxY &&
      aMaxY >= bMinY;
}

class VectorSegmentIndex {
  VectorSegmentIndex._(this.vertices, this.spatialIndex);

  final Float64List vertices;
  final SpatialBoundsIndex spatialIndex;

  int get segmentCount => vertices.length ~/ 4;

  factory VectorSegmentIndex.fromPaths(Iterable<List<Offset>> paths) {
    var segmentCount = 0;
    for (final path in paths) {
      for (var index = 1; index < path.length; index++) {
        final first = path[index - 1];
        final second = path[index];
        if (!first.dx.isFinite ||
            !first.dy.isFinite ||
            !second.dx.isFinite ||
            !second.dy.isFinite) {
          continue;
        }
        segmentCount++;
      }
    }
    final vertices = Float64List(segmentCount * 4);
    var offset = 0;
    for (final path in paths) {
      for (var index = 1; index < path.length; index++) {
        final first = path[index - 1];
        final second = path[index];
        if (!first.dx.isFinite ||
            !first.dy.isFinite ||
            !second.dx.isFinite ||
            !second.dy.isFinite) {
          continue;
        }
        vertices[offset++] = first.dx;
        vertices[offset++] = first.dy;
        vertices[offset++] = second.dx;
        vertices[offset++] = second.dy;
      }
    }
    return VectorSegmentIndex.fromSegments(vertices);
  }

  factory VectorSegmentIndex.fromSegments(Float64List vertices) {
    final safeVertices =
        vertices.length % 4 == 0 ? vertices : Float64List(0);
    final bounds = Float64List(safeVertices.length);
    for (var offset = 0; offset + 3 < safeVertices.length; offset += 4) {
      final x1 = safeVertices[offset];
      final y1 = safeVertices[offset + 1];
      final x2 = safeVertices[offset + 2];
      final y2 = safeVertices[offset + 3];
      if (!x1.isFinite || !y1.isFinite || !x2.isFinite || !y2.isFinite) {
        bounds[offset] = double.nan;
        bounds[offset + 1] = double.nan;
        bounds[offset + 2] = double.nan;
        bounds[offset + 3] = double.nan;
        continue;
      }
      bounds[offset] = min(x1, x2);
      bounds[offset + 1] = min(y1, y2);
      bounds[offset + 2] = max(x1, x2);
      bounds[offset + 3] = max(y1, y2);
    }
    return VectorSegmentIndex._(
      safeVertices,
      SpatialBoundsIndex.fromBounds(bounds),
    );
  }

  factory VectorSegmentIndex.fromTransfer(Map<String, Object?> data) =>
      VectorSegmentIndex._(
        data['vertices']! as Float64List,
        SpatialBoundsIndex.fromTransfer(data['spatialIndex']! as Map<String, Object?>),
      );

  Map<String, Object?> toTransfer() => {
        'vertices': vertices,
        'spatialIndex': spatialIndex.toTransfer(),
      };
}

/// ASCII DXF: LINE, LWPOLYLINE, POLYLINE/VERTEX, CIRCLE, ARC, POINT,
/// TEXT and MTEXT. Blocks/INSERT, hatch, binary DXF and DWG are unsupported.
DxfData _parseDxfSync(String text) {
  final raw = text.split(RegExp(r'\r?\n'));
  final lines = <List<Offset>>[];
  final texts = <DxfText>[];
  var inEnt = false;
  var type = '';
  var g = <List<String>>[];
  List<Offset>? poly;
  var polyClosed = false;

  double? f(int c) {
    for (final e in g) {
      if (int.tryParse(e[0]) == c) {
        final value = double.tryParse(e[1]);
        return value != null && value.isFinite ? value : null;
      }
    }
    return null;
  }

  List<Offset> arc(double cx, double cy, double r, double a0, double a1) {
    while (a1 <= a0) a1 += 360;
    final n = max(8, ((a1 - a0) / 7.5).ceil());
    return [
      for (var i = 0; i <= n; i++)
        Offset(cx + r * cos((a0 + (a1 - a0) * i / n) * pi / 180),
            cy + r * sin((a0 + (a1 - a0) * i / n) * pi / 180))
    ];
  }

  void flush() {
    if (!inEnt || type.isEmpty) return;
    if (type == 'LINE') {
      final a = f(10), b = f(20), c = f(11), d = f(21);
      if (a != null && b != null && c != null && d != null) {
        lines.add([Offset(a, b), Offset(c, d)]);
      }
    } else if (type == 'LWPOLYLINE') {
      final pts = <Offset>[];
      double? x;
      var closed = false;
      for (final e in g) {
        final c = int.tryParse(e[0]);
        if (c == 10) x = double.tryParse(e[1]);
        if (c == 20 && x != null) {
          final y = double.tryParse(e[1]);
          if (y != null && x.isFinite && y.isFinite) pts.add(Offset(x, y));
        }
        if (c == 70) closed = ((int.tryParse(e[1]) ?? 0) & 1) == 1;
      }
      if (closed && pts.isNotEmpty) pts.add(pts.first);
      if (pts.length > 1) lines.add(pts);
    } else if (type == 'CIRCLE') {
      final x = f(10), y = f(20), r = f(40);
      if (x != null && y != null && r != null && r > 0) {
        lines.add(arc(x, y, r, 0, 360));
      }
    } else if (type == 'ARC') {
      final x = f(10), y = f(20), r = f(40), a0 = f(50), a1 = f(51);
      if (x != null &&
          y != null &&
          r != null &&
          r > 0 &&
          a0 != null &&
          a1 != null) {
        lines.add(arc(x, y, r, a0, a1));
      }
    } else if (type == 'POINT') {
      final x = f(10), y = f(20);
      if (x != null && y != null) lines.add([Offset(x, y), Offset(x, y)]);
    } else if (type == 'TEXT' || type == 'MTEXT') {
      final x = f(10), y = f(20);
      final value = g
          .where((entry) => entry[0] == '1' || entry[0] == '3')
          .map((entry) => entry[1])
          .join();
      if (x != null && y != null && value.trim().isNotEmpty) {
        texts.add(DxfText(Offset(x, y), _cleanDxfText(value)));
      }
    } else if (type == 'POLYLINE') {
      poly = [];
      polyClosed = ((f(70) ?? 0).toInt() & 1) == 1;
    } else if (type == 'VERTEX') {
      final x = f(10), y = f(20);
      if (x != null && y != null) poly?.add(Offset(x, y));
    } else if (type == 'SEQEND') {
      if (poly != null && poly!.length > 1) {
        if (polyClosed) poly!.add(poly!.first);
        lines.add(poly!);
      }
      poly = null;
    }
  }

  for (var i = 0; i + 1 < raw.length; i += 2) {
    final code = raw[i].trim(), val = raw[i + 1].trim();
    if (code == '0') {
      flush();
      g = [];
      if (val == 'SECTION') {
        type = '';
      } else if (val == 'ENDSEC') {
        inEnt = false;
        type = '';
      } else {
        type = val;
      }
    } else if (code == '2' && type == '' && val == 'ENTITIES') {
      inEnt = true;
    } else {
      g.add([code, val]);
    }
  }
  flush();

  if (lines.isEmpty && texts.isEmpty) {
    throw 'DXF me koi supported entity nahi mili';
  }
  var minX = double.infinity, minY = double.infinity;
  var maxX = -double.infinity, maxY = -double.infinity;
  for (final l in lines) {
    for (final p in l) {
      minX = min(minX, p.dx); maxX = max(maxX, p.dx);
      minY = min(minY, p.dy); maxY = max(maxY, p.dy);
    }
  }
  for (final label in texts) {
    minX = min(minX, label.position.dx);
    maxX = max(maxX, label.position.dx);
    minY = min(minY, label.position.dy);
    maxY = max(maxY, label.position.dy);
  }
  return DxfData(lines, minX, minY, maxX, maxY, texts);
}

// Public synchronous API remains available for callers that need it.
DxfData parseDxf(String text) => _parseDxfSync(text);

Map<String, Object?> _parseDxfToTransfer(String text) {
  final data = _parseDxfSync(text);
  final geographicRange =
      data.minX >= -180 &&
      data.maxX <= 180 &&
      data.minY >= -90 &&
      data.maxY <= 90;
  final utmLike =
      data.minX >= 100000 &&
      data.maxX <= 900000 &&
      data.minY >= 0 &&
      data.maxY <= 10000000;

  LatLng convert(Offset point) {
    if (geographicRange) return LatLng(point.dy, point.dx);
    if (utmLike) return utmToLatLng(point.dx, point.dy, 45, true);
    return LatLng(point.dy, point.dx);
  }

  final convertedLines = <Float64List>[];
  final convertedLatLngPaths = <List<LatLng>>[];
  for (final line in data.lines) {
    final flat = Float64List(line.length * 2);
    final converted = <LatLng>[];
    var offset = 0;
    for (final point in line) {
      final latLng = convert(point);
      if (!latLng.latitude.isFinite ||
          !latLng.longitude.isFinite ||
          latLng.latitude.abs() > 90 ||
          latLng.longitude.abs() > 180) {
        continue;
      }
      flat[offset++] = latLng.longitude;
      flat[offset++] = latLng.latitude;
      converted.add(latLng);
    }
    if (offset == 0) continue;
    convertedLines.add(Float64List.view(
      flat.buffer,
      flat.offsetInBytes,
      offset,
    ));
    convertedLatLngPaths.add(converted);
  }

  var convertedSegmentCount = 0;
  for (final path in convertedLatLngPaths) {
    if (path.length > 1) convertedSegmentCount += path.length - 1;
  }
  final convertedVertices = Float64List(convertedSegmentCount * 4);
  var convertedVertexOffset = 0;
  for (final path in convertedLatLngPaths) {
    for (var index = 1; index < path.length; index++) {
      convertedVertices[convertedVertexOffset++] = path[index - 1].longitude;
      convertedVertices[convertedVertexOffset++] = path[index - 1].latitude;
      convertedVertices[convertedVertexOffset++] = path[index].longitude;
      convertedVertices[convertedVertexOffset++] = path[index].latitude;
    }
  }
  final convertedSegmentIndex =
      VectorSegmentIndex.fromSegments(convertedVertices).toTransfer();
  return {
    'lines': [
      for (final line in data.lines)
        (() {
          final flat = Float64List(line.length * 2);
          var offset = 0;
          for (final point in line) {
            flat[offset++] = point.dx;
            flat[offset++] = point.dy;
          }
          return flat;
        })(),
    ],
    'texts': [
      for (final text in data.texts)
        <Object>[text.position.dx, text.position.dy, text.text],
    ],
    'segmentIndex': data.segmentIndex.toTransfer(),
    'textIndex': data.textIndex.toTransfer(),
    'minX': data.minX,
    'minY': data.minY,
    'maxX': data.maxX,
    'maxY': data.maxY,
    'convertedLines': convertedLines,
    'convertedSegmentIndex': convertedSegmentIndex,
  };
}

Future<DxfData> parseDxfIsolate(String text) =>
    Isolate.run(() => _parseDxfToTransfer(text)).then(DxfData.fromTransfer);

String _cleanDxfText(String value) => value
    .replaceAll(r'\P', ' ')
    .replaceAll(r'\~', ' ')
    .replaceAll(RegExp(r'\\[A-Za-z][^;]*;'), '')
    .replaceAll(RegExp(r'[{}]'), '')
    .replaceAll('%%d', '°')
    .replaceAll('%%p', '±')
    .replaceAll('%%c', 'Ø')
    .trim();
