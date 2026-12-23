import 'dart:math';
import 'dart:isolate';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:latlong2/latlong.dart';

class DxfData {
  // Flat arrays are transferred between isolates; legacy object lists are
  // materialized lazily only for callers that request them.
  List<List<Offset>>? _lines;
  List<DxfText>? _texts;
  List<List<LatLng>>? _convertedLines;
  List<List<Offset>> get lines => _lines ??= _decodeOffsetLines(vertices, lineStarts);
  List<DxfText> get texts => _texts ??= _decodeTexts(textData, textStrings);
  List<List<LatLng>> get convertedLines => _convertedLines ??=
      _decodeLatLngLines(convertedVertices, convertedLineStarts);
  final double minX, minY, maxX, maxY;
  final VectorSegmentIndex segmentIndex;
  final SpatialBoundsIndex textIndex;
  final VectorSegmentIndex? convertedSegmentIndex;
  final Float64List vertices;
  final Int32List lineStarts;
  final Float64List textData;
  final List<String> textStrings;
  final Float64List convertedVertices;
  final Int32List convertedLineStarts;
  final Float64List convertedTextData;

  DxfData(
    List<List<Offset>> lines,
    this.minX,
    this.minY,
    this.maxX,
    this.maxY, [
    List<DxfText> texts = const [],
    VectorSegmentIndex? segmentIndex,
    SpatialBoundsIndex? textIndex,
  ])  : _lines = lines,
        _texts = texts,
        vertices = _flattenOffsetLines(lines),
        lineStarts = _offsetLineStarts(lines),
        textData = _flattenTextData(texts),
        textStrings = [for (final text in texts) text.text],
        convertedVertices = Float64List(0),
        convertedLineStarts = Int32List(1),
        convertedTextData = Float64List(0),
        convertedSegmentIndex = null,
        segmentIndex = segmentIndex ?? VectorSegmentIndex.fromPaths(lines),
        textIndex = textIndex ??
            SpatialBoundsIndex.fromPoints([
              for (final text in texts)
                [text.position.dx, text.position.dy],
            ]) {
    convertedLineStarts[0] = 0;
  }

  DxfData._withConverted(
    this.vertices,
    this.lineStarts,
    this.minX,
    this.minY,
    this.maxX,
    this.maxY,
    this.textData,
    this.textStrings,
    this.convertedVertices,
    this.convertedLineStarts,
    this.convertedTextData,
    this.segmentIndex,
    this.textIndex,
    this.convertedSegmentIndex,
  );

  factory DxfData.fromTransfer(Map<String, Object?> data) {
    // Keep received typed buffers shared instead of rebuilding Offset trees.
    final convertedSegmentIndexData =
        data['convertedSegmentIndex'] as Map<String, Object?>?;
    return DxfData._withConverted(
      data['vertices']! as Float64List,
      data['lineStarts']! as Int32List,
      data['minX']! as double,
      data['minY']! as double,
      data['maxX']! as double,
      data['maxY']! as double,
      data['textData']! as Float64List,
      data['textStrings']! as List<String>,
      data['convertedVertices']! as Float64List,
      data['convertedLineStarts']! as Int32List,
      data['convertedTextData']! as Float64List,
      VectorSegmentIndex.fromTransfer(
        data['segmentIndex']! as Map<String, Object?>,
      ),
      SpatialBoundsIndex.fromTransfer(
        data['textIndex']! as Map<String, Object?>,
      ),
      convertedSegmentIndexData == null
          ? null
          : VectorSegmentIndex.fromTransfer(convertedSegmentIndexData),
    );
  }
}

Float64List _flattenOffsetLines(List<List<Offset>> lines) {
  var pointCount = 0;
  for (final line in lines) {
    pointCount += line.length;
  }
  final values = Float64List(pointCount * 2);
  var offset = 0;
  for (final line in lines) {
    for (final point in line) {
      values[offset++] = point.dx;
      values[offset++] = point.dy;
    }
  }
  return values;
}

Int32List _offsetLineStarts(List<List<Offset>> lines) {
  final starts = Int32List(lines.length + 1);
  var vertexOffset = 0;
  for (var index = 0; index < lines.length; index++) {
    starts[index] = vertexOffset;
    vertexOffset += lines[index].length;
  }
  starts[lines.length] = vertexOffset;
  return starts;
}

Float64List _flattenTextData(List<DxfText> texts) {
  final values = Float64List(texts.length * 2);
  for (var index = 0; index < texts.length; index++) {
    values[index * 2] = texts[index].position.dx;
    values[index * 2 + 1] = texts[index].position.dy;
  }
  return values;
}

List<List<Offset>> _decodeOffsetLines(Float64List vertices, Int32List starts) => [
      for (var line = 0; line + 1 < starts.length; line++)
        [
          for (var vertex = starts[line]; vertex < starts[line + 1]; vertex++)
            Offset(vertices[vertex * 2], vertices[vertex * 2 + 1]),
        ],
    ];

List<DxfText> _decodeTexts(Float64List values, List<String> strings) => [
      for (var index = 0; index < strings.length; index++)
        DxfText(Offset(values[index * 2], values[index * 2 + 1]), strings[index]),
    ];

List<List<LatLng>> _decodeLatLngLines(
  Float64List vertices,
  Int32List starts,
) =>
    [
      for (var line = 0; line + 1 < starts.length; line++)
        [
          for (var vertex = starts[line]; vertex < starts[line + 1]; vertex++)
            LatLng(vertices[vertex * 2 + 1], vertices[vertex * 2]),
        ],
    ];

class DxfText {
  const DxfText(this.position, this.text);

  final Offset position;
  final String text;
}

class _DxfGroup {
  const _DxfGroup(this.code, this.valueStart, this.valueEnd, this.number);

  final int code;
  final int valueStart;
  final int valueEnd;
  final double? number;

  String text(Uint8List bytes) => utf8.decode(
        Uint8List.sublistView(bytes, valueStart, valueEnd),
        allowMalformed: true,
      );
}

class _DoubleBuffer {
  Float64List _data = Float64List(256);
  int _length = 0;

  int get length => _length;

  void add(double value) {
    if (_length == _data.length) {
      final grown = Float64List(_data.length * 2);
      grown.setRange(0, _length, _data);
      _data = grown;
    }
    _data[_length++] = value;
  }

  void addPair(double x, double y) {
    if (_length + 2 > _data.length) {
      final newCapacity = max(_data.length * 2, _length + 2);
      final grown = Float64List(newCapacity);
      grown.setRange(0, _length, _data);
      _data = grown;
    }
    _data[_length++] = x;
    _data[_length++] = y;
  }

  Float64List take() => Float64List.sublistView(_data, 0, _length);
}

class _IntBuffer {
  Int32List _data = Int32List(128);
  int _length = 0;

  int get length => _length;

  void add(int value) {
    if (_length == _data.length) {
      final grown = Int32List(_data.length * 2);
      grown.setRange(0, _length, _data);
      _data = grown;
    }
    _data[_length++] = value;
  }

  Int32List take() => Int32List.sublistView(_data, 0, _length);
}

class SpatialBoundsIndex {
  SpatialBoundsIndex._(
    this._bounds,
    this._originX,
    this._originY,
    this._cellSize,
    this._columns,
    this._rows,
    this._cellStarts,
    this._cellCounts,
    this._segmentIds,
    this._overflowIds,
  ) : _seen = Int32List(_bounds.length ~/ 4);

  final Float64List _bounds;
  final double _originX;
  final double _originY;
  final double _cellSize;
  final int _columns;
  final int _rows;
  final Int32List _cellStarts;
  final Int32List _cellCounts;
  final Int32List _segmentIds;
  final Int32List _overflowIds;
  final Int32List _seen;
  int _generation = 0;

  factory SpatialBoundsIndex.fromBounds(Float64List bounds) {
    // The fixed 256-cell grid avoids recursive sorting during index creation.
    final itemCount = bounds.length ~/ 4;
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;
    for (var id = 0; id < itemCount; id++) {
      if (!_validBox(bounds, id)) continue;
      final offset = id * 4;
      minX = min(minX, bounds[offset]);
      minY = min(minY, bounds[offset + 1]);
      maxX = max(maxX, bounds[offset + 2]);
      maxY = max(maxY, bounds[offset + 3]);
    }
    if (!minX.isFinite) {
      return SpatialBoundsIndex._(
        bounds,
        0,
        0,
        1,
        1,
        1,
        Int32List(1),
        Int32List(1),
        Int32List(0),
        Int32List(0),
      );
    }
    final double cellSize =
        max(max(maxX - minX, maxY - minY) / 256, 1e-12).toDouble();
    final columns =
        max(1, ((maxX - minX) / cellSize).ceil()).clamp(1, 256).toInt();
    final rows =
        max(1, ((maxY - minY) / cellSize).ceil()).clamp(1, 256).toInt();
    int cellX(double value) =>
        ((value - minX) / cellSize).floor().clamp(0, columns - 1).toInt();
    int cellY(double value) =>
        ((value - minY) / cellSize).floor().clamp(0, rows - 1).toInt();
    final cellCounts = Int32List(columns * rows);
    var overflowCount = 0;
    for (var id = 0; id < itemCount; id++) {
      if (!_validBox(bounds, id)) continue;
      final offset = id * 4;
      final left = cellX(bounds[offset]);
      final right = cellX(bounds[offset + 2]);
      final top = cellY(bounds[offset + 1]);
      final bottom = cellY(bounds[offset + 3]);
      if ((right - left + 1) * (bottom - top + 1) > 256) {
        overflowCount++;
        continue;
      }
      for (var y = top; y <= bottom; y++) {
        for (var x = left; x <= right; x++) {
          cellCounts[y * columns + x]++;
        }
      }
    }
    final cellStarts = Int32List(cellCounts.length);
    var total = 0;
    for (var cell = 0; cell < cellCounts.length; cell++) {
      cellStarts[cell] = total;
      total += cellCounts[cell];
    }
    final segmentIds = Int32List(total);
    final overflowIds = Int32List(overflowCount);
    var overflowOffset = 0;
    final writeOffsets = Int32List.fromList(cellStarts);
    for (var id = 0; id < itemCount; id++) {
      if (!_validBox(bounds, id)) continue;
      final offset = id * 4;
      final left = cellX(bounds[offset]);
      final right = cellX(bounds[offset + 2]);
      final top = cellY(bounds[offset + 1]);
      final bottom = cellY(bounds[offset + 3]);
      if ((right - left + 1) * (bottom - top + 1) > 256) {
        overflowIds[overflowOffset++] = id;
        continue;
      }
      for (var y = top; y <= bottom; y++) {
        for (var x = left; x <= right; x++) {
          final cell = y * columns + x;
          segmentIds[writeOffsets[cell]++] = id;
        }
      }
    }
    return SpatialBoundsIndex._(
      bounds,
      minX,
      minY,
      cellSize,
      columns,
      rows,
      cellStarts,
      cellCounts,
      segmentIds,
      overflowIds,
    );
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
    return SpatialBoundsIndex._(
      bounds,
      data['originX']! as double,
      data['originY']! as double,
      data['cellSize']! as double,
      data['columns']! as int,
      data['rows']! as int,
      data['cellStarts']! as Int32List,
      data['cellCounts']! as Int32List,
      data['segmentIds']! as Int32List,
      data['overflowIds']! as Int32List,
    );
  }

  Map<String, Object?> toTransfer() {
    return {
      'bounds': _bounds,
      'originX': _originX,
      'originY': _originY,
      'cellSize': _cellSize,
      'columns': _columns,
      'rows': _rows,
      'cellStarts': _cellStarts,
      'cellCounts': _cellCounts,
      'segmentIds': _segmentIds,
      'overflowIds': _overflowIds,
    };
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
    if (!minX.isFinite ||
        !minY.isFinite ||
        !maxX.isFinite ||
        !maxY.isFinite ||
        minX > maxX ||
        minY > maxY) {
      return const [];
    }
    if (_cellCounts.isEmpty ||
        maxX < _originX ||
        maxY < _originY ||
        minX > _originX + _columns * _cellSize ||
        minY > _originY + _rows * _cellSize) {
      return const [];
    }
    int cellX(double value) =>
        ((value - _originX) / _cellSize)
            .floor()
            .clamp(0, _columns - 1)
            .toInt();
    int cellY(double value) =>
        ((value - _originY) / _cellSize)
            .floor()
            .clamp(0, _rows - 1)
            .toInt();
    final left = cellX(minX);
    final right = cellX(maxX);
    final top = cellY(minY);
    final bottom = cellY(maxY);
    final matches = <int>[];
    if (_generation == 0x7fffffff) {
      _seen.fillRange(0, _seen.length, 0);
      _generation = 1;
    } else {
      _generation++;
    }
    for (final id in _overflowIds) {
      _seen[id] = _generation;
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
    for (var y = top; y <= bottom; y++) {
      for (var x = left; x <= right; x++) {
        final cell = y * _columns + x;
        final end = _cellStarts[cell] + _cellCounts[cell];
        for (var offset = _cellStarts[cell]; offset < end; offset++) {
          final id = _segmentIds[offset];
          if (_seen[id] == _generation) continue;
          _seen[id] = _generation;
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

  factory VectorSegmentIndex.fromFlatLines(
    Float64List vertices,
    Int32List lineStarts,
  ) {
    var segmentCount = 0;
    for (var line = 0; line + 1 < lineStarts.length; line++) {
      final start = lineStarts[line];
      final end = lineStarts[line + 1];
      for (var vertex = start + 1; vertex < end; vertex++) {
        final x1 = vertices[(vertex - 1) * 2];
        final y1 = vertices[(vertex - 1) * 2 + 1];
        final x2 = vertices[vertex * 2];
        final y2 = vertices[vertex * 2 + 1];
        if (!x1.isFinite || !y1.isFinite || !x2.isFinite || !y2.isFinite) {
          continue;
        }
        segmentCount++;
      }
    }
    final segments = Float64List(segmentCount * 4);
    var offset = 0;
    for (var line = 0; line + 1 < lineStarts.length; line++) {
      final start = lineStarts[line];
      final end = lineStarts[line + 1];
      for (var vertex = start + 1; vertex < end; vertex++) {
        final x1 = vertices[(vertex - 1) * 2];
        final y1 = vertices[(vertex - 1) * 2 + 1];
        final x2 = vertices[vertex * 2];
        final y2 = vertices[vertex * 2 + 1];
        if (!x1.isFinite || !y1.isFinite || !x2.isFinite || !y2.isFinite) {
          continue;
        }
        segments[offset++] = x1;
        segments[offset++] = y1;
        segments[offset++] = x2;
        segments[offset++] = y2;
      }
    }
    return VectorSegmentIndex.fromSegments(segments);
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
({
  Float64List vertices,
  Int32List lineStarts,
  Float64List textData,
  List<String> textStrings,
  double minX,
  double minY,
  double maxX,
  double maxY,
}) _parseDxfBytesFlat(Uint8List bytes) {
  // Scan UTF-8 bytes directly into flat typed buffers; avoid allocating a
  // split line list, regex match objects, or Offset trees during parsing.
  final vertexBuffer = _DoubleBuffer();
  final lineStartBuffer = _IntBuffer();
  final textDataBuffer = _DoubleBuffer();
  final textStrings = <String>[];
  var vertexCount = 0;
  var minX = double.infinity, minY = double.infinity;
  var maxX = -double.infinity, maxY = -double.infinity;

  void recordPoint(double x, double y) {
    vertexBuffer.addPair(x, y);
    vertexCount++;
    minX = min(minX, x);
    maxX = max(maxX, x);
    minY = min(minY, y);
    maxY = max(maxY, y);
  }

  void beginLine() => lineStartBuffer.add(vertexCount);

  var inEnt = false;
  var type = '';
  var g = <_DxfGroup>[];
  _DoubleBuffer? polyBuffer;
  var polyClosed = false;

  double? f(int c) {
    for (final e in g) {
      if (e.code == c) return e.number;
    }
    return null;
  }

  bool equalsAscii(int start, int end, String value) {
    if (end - start != value.length) return false;
    for (var index = 0; index < value.length; index++) {
      if (bytes[start + index] != value.codeUnitAt(index)) return false;
    }
    return true;
  }

  double? parseAsciiDouble(int start, int end) {
    var index = start;
    var sign = 1.0;
    if (index < end && (bytes[index] == 45 || bytes[index] == 43)) {
      if (bytes[index] == 45) sign = -1;
      index++;
    }
    var value = 0.0;
    var digitCount = 0;
    while (index < end && bytes[index] >= 48 && bytes[index] <= 57) {
      value = value * 10 + bytes[index] - 48;
      digitCount++;
      index++;
    }
    if (index < end && bytes[index] == 46) {
      index++;
      var place = 0.1;
      while (index < end && bytes[index] >= 48 && bytes[index] <= 57) {
        value += (bytes[index] - 48) * place;
        place *= 0.1;
        digitCount++;
        index++;
      }
    }
    if (digitCount == 0) return null;
    var exponent = 0;
    var exponentSign = 1;
    if (index < end && (bytes[index] == 69 || bytes[index] == 101)) {
      index++;
      if (index < end && (bytes[index] == 45 || bytes[index] == 43)) {
        if (bytes[index] == 45) exponentSign = -1;
        index++;
      }
      var exponentDigits = 0;
      while (index < end && bytes[index] >= 48 && bytes[index] <= 57) {
        exponent = min(308, exponent * 10 + bytes[index] - 48);
        exponentDigits++;
        index++;
      }
      if (exponentDigits == 0) return null;
    }
    if (index != end) return null;
    var scale = 1.0;
    for (var power = 0; power < exponent; power++) {
      scale *= 10;
    }
    if (exponentSign < 0) scale = 1 / scale;
    final result = sign * value * scale;
    return result.isFinite ? result : null;
  }

  int? parseAsciiInt(int start, int end) {
    var index = start;
    var sign = 1;
    if (index < end && (bytes[index] == 45 || bytes[index] == 43)) {
      if (bytes[index] == 45) sign = -1;
      index++;
    }
    if (index == end) return null;
    var value = 0;
    for (; index < end; index++) {
      final digit = bytes[index] - 48;
      if (digit < 0 || digit > 9) return null;
      value = value * 10 + digit;
    }
    return value * sign;
  }

  void addArc(double cx, double cy, double r, double a0, double a1) {
    if (!cx.isFinite || !cy.isFinite || !r.isFinite || r <= 1e-9 ||
        !a0.isFinite || !a1.isFinite) {
      return;
    }
    var end = a1;
    var guard = 0;
    while (end <= a0 && guard++ < 8) {
      end += 360.0;
    }
    if (end <= a0) end = a0 + 360.0;
    final sweep = (end - a0).clamp(0.0, 360.0);
    final n = max(8, min(144, (sweep / 7.5).ceil()));
    beginLine();
    for (var i = 0; i <= n; i++) {
      final rad = (a0 + sweep * i / n) * pi / 180.0;
      recordPoint(cx + r * cos(rad), cy + r * sin(rad));
    }
  }

  void flush() {
    if (!inEnt || type.isEmpty) return;
    if (type == 'LINE') {
      final a = f(10), b = f(20), c = f(11), d = f(21);
      if (a != null && b != null && c != null && d != null) {
        beginLine();
        recordPoint(a, b);
        recordPoint(c, d);
      }
    } else if (type == 'LWPOLYLINE') {
      final pts = _DoubleBuffer();
      final bulges = <int, double>{}; // vertex index -> code 42
      var count = 0;
      double? x;
      var closed = false;
      for (final e in g) {
        final c = e.code;
        if (c == 10) x = e.number;
        if (c == 20 && x != null) {
          final y = e.number;
          if (y != null && x.isFinite && y.isFinite) {
            pts.addPair(x, y);
            count++;
          }
          x = null;
        }
        if (c == 42 && count > 0) {
          final v = e.number;
          if (v != null && v.isFinite && v != 0) bulges[count - 1] = v;
        }
        if (c == 70) {
          closed = ((parseAsciiInt(e.valueStart, e.valueEnd) ?? 0) & 1) == 1;
        }
      }
      final flat = pts.take();
      if (flat.length >= 4) {
        beginLine();
        recordPoint(flat[0], flat[1]);
        final n = flat.length ~/ 2;
        for (var k = 0; k < (closed ? n : n - 1); k++) {
          final m = (k + 1) % n;
          final x1 = flat[2 * k], y1 = flat[2 * k + 1];
          final x2 = flat[2 * m], y2 = flat[2 * m + 1];
          final bulge = bulges[k];
          final dx = x2 - x1, dy = y2 - y1;
          if (bulge != null && (dx != 0 || dy != 0)) {
            // Bulge = tan(included angle / 4); positive is counter-clockwise.
            final theta = 4 * atan(bulge);
            final h = 0.5 / tan(theta / 2); // centre offset / chord length
            final cx = (x1 + x2) / 2 - dy * h, cy = (y1 + y2) / 2 + dx * h;
            final r = sqrt((x1 - cx) * (x1 - cx) + (y1 - cy) * (y1 - cy));
            final a0 = atan2(y1 - cy, x1 - cx);
            final steps = max(2, min(144, (theta.abs() / (pi / 24)).ceil()));
            for (var t = 1; t < steps; t++) {
              final angle = a0 + theta * t / steps;
              recordPoint(cx + r * cos(angle), cy + r * sin(angle));
            }
          }
          recordPoint(x2, y2);
        }
      }
    } else if (type == 'CIRCLE') {
      final x = f(10), y = f(20), r = f(40);
      if (x != null && y != null && r != null && r > 0) {
        addArc(x, y, r, 0, 360);
      }
    } else if (type == 'ARC') {
      final x = f(10), y = f(20), r = f(40), a0 = f(50), a1 = f(51);
      if (x != null &&
          y != null &&
          r != null &&
          r > 0 &&
          a0 != null &&
          a1 != null) {
        addArc(x, y, r, a0, a1);
      }
    } else if (type == 'POINT') {
      final x = f(10), y = f(20);
      if (x != null && y != null) {
        beginLine();
        recordPoint(x, y);
        recordPoint(x, y);
      }
    } else if (type == 'TEXT' || type == 'MTEXT') {
      final x = f(10), y = f(20);
      final value = StringBuffer();
      for (final entry in g) {
        if (entry.code == 1 || entry.code == 3) {
          value.write(entry.text(bytes));
        }
      }
      final label = value.toString();
      if (x != null && y != null && label.trim().isNotEmpty) {
        textDataBuffer.addPair(x, y);
        textStrings.add(_cleanDxfText(label));
        minX = min(minX, x);
        maxX = max(maxX, x);
        minY = min(minY, y);
        maxY = max(maxY, y);
      }
    } else if (type == 'POLYLINE') {
      polyBuffer = _DoubleBuffer();
      polyClosed = ((f(70) ?? 0).toInt() & 1) == 1;
    } else if (type == 'VERTEX') {
      final x = f(10), y = f(20);
      if (x != null && y != null) polyBuffer?.addPair(x, y);
    } else if (type == 'SEQEND') {
      final buf = polyBuffer;
      if (buf != null) {
        final flat = buf.take();
        if (flat.length >= 4) {
          beginLine();
          for (var i = 0; i + 1 < flat.length; i += 2) {
            recordPoint(flat[i], flat[i + 1]);
          }
          if (polyClosed) recordPoint(flat[0], flat[1]);
        }
      }
      polyBuffer = null;
    }
  }

  int nextLineEnd(int start) {
    var end = start;
    while (end < bytes.length && bytes[end] != 10) {
      end++;
    }
    return end;
  }

  (int, int) trimRange(int start, int end) {
    while (start < end &&
        (bytes[start] == 32 ||
            bytes[start] == 9 ||
            bytes[start] == 13 ||
            bytes[start] == 10)) {
      start++;
    }
    while (end > start &&
        (bytes[end - 1] == 32 ||
            bytes[end - 1] == 9 ||
            bytes[end - 1] == 13 ||
            bytes[end - 1] == 10)) {
      end--;
    }
    return (start, end);
  }

  var cursor = 0;
  while (cursor < bytes.length) {
    final codeLineEnd = nextLineEnd(cursor);
    final codeRange = trimRange(cursor, codeLineEnd);
    cursor = codeLineEnd < bytes.length ? codeLineEnd + 1 : codeLineEnd;
    if (cursor >= bytes.length) break;
    final valueLineEnd = nextLineEnd(cursor);
    final valueRange = trimRange(cursor, valueLineEnd);
    cursor = valueLineEnd < bytes.length ? valueLineEnd + 1 : valueLineEnd;
    final code = parseAsciiInt(codeRange.$1, codeRange.$2);
    if (code == null) continue;
    final valueStart = valueRange.$1;
    final valueEnd = valueRange.$2;
    if (code == 0) {
      flush();
      g = [];
      if (equalsAscii(valueStart, valueEnd, 'SECTION')) {
        type = '';
      } else if (equalsAscii(valueStart, valueEnd, 'ENDSEC')) {
        inEnt = false;
        type = '';
      } else {
        type = String.fromCharCodes(bytes, valueStart, valueEnd);
      }
    } else if (code == 2 &&
        type == '' &&
        equalsAscii(valueStart, valueEnd, 'ENTITIES')) {
      inEnt = true;
    } else {
      g.add(
        _DxfGroup(
          code,
          valueStart,
          valueEnd,
          parseAsciiDouble(valueStart, valueEnd),
        ),
      );
    }
  }
  flush();

  lineStartBuffer.add(vertexCount);
  final vertices = vertexBuffer.take();
  final lineStarts = lineStartBuffer.take();
  final textData = textDataBuffer.take();
  if (lineStarts.length <= 1 && textStrings.isEmpty) {
    throw 'DXF me koi supported entity nahi mili';
  }
  return (
    vertices: vertices,
    lineStarts: lineStarts,
    textData: textData,
    textStrings: textStrings,
    minX: minX,
    minY: minY,
    maxX: maxX,
    maxY: maxY,
  );
}

// Public synchronous API remains available for callers that need it.
DxfData parseDxf(String text) {
  final flat = _parseDxfBytesFlat(Uint8List.fromList(utf8.encode(text)));
  final emptyStarts = Int32List(1);
  return DxfData._withConverted(
    flat.vertices,
    flat.lineStarts,
    flat.minX,
    flat.minY,
    flat.maxX,
    flat.maxY,
    flat.textData,
    flat.textStrings,
    Float64List(0),
    emptyStarts,
    Float64List(0),
    VectorSegmentIndex.fromFlatLines(flat.vertices, flat.lineStarts),
    SpatialBoundsIndex.fromBounds(_pointBoundsFromFlat(flat.textData)),
    null,
  );
}

Float64List _pointBoundsFromFlat(Float64List textData) {
  final count = textData.length ~/ 2;
  final bounds = Float64List(count * 4);
  for (var i = 0; i < count; i++) {
    final x = textData[i * 2];
    final y = textData[i * 2 + 1];
    final offset = i * 4;
    if (x.isFinite && y.isFinite) {
      bounds[offset] = x;
      bounds[offset + 1] = y;
      bounds[offset + 2] = x;
      bounds[offset + 3] = y;
    } else {
      bounds[offset] = double.nan;
      bounds[offset + 1] = double.nan;
      bounds[offset + 2] = double.nan;
      bounds[offset + 3] = double.nan;
    }
  }
  return bounds;
}

Map<String, Object?> _parseDxfBytesToTransfer(Uint8List bytes) {
  final flat = _parseDxfBytesFlat(bytes);
  final geographicRange =
      flat.minX >= -180 &&
      flat.maxX <= 180 &&
      flat.minY >= -90 &&
      flat.maxY <= 90;
  final utmLike =
      flat.minX >= 100000 &&
      flat.maxX <= 900000 &&
      flat.minY >= 0 &&
      flat.maxY <= 10000000;

  final convertedVertices = Float64List(flat.vertices.length);
  final convertedTextData = Float64List(flat.textData.length);
  var maximumSegments = 0;
  for (var line = 0; line + 1 < flat.lineStarts.length; line++) {
    maximumSegments += math.max(
      0,
      flat.lineStarts[line + 1] - flat.lineStarts[line] - 1,
    ).toInt();
  }
  final segmentVertices = Float64List(maximumSegments * 4);
  var segmentOffset = 0;
  for (var line = 0; line + 1 < flat.lineStarts.length; line++) {
    final start = flat.lineStarts[line];
    final end = flat.lineStarts[line + 1];
    for (var vertex = start; vertex < end; vertex++) {
      final x = flat.vertices[vertex * 2];
      final y = flat.vertices[vertex * 2 + 1];
      final ll = geographicRange
          ? LatLng(y, x)
          : utmLike
              ? _utmToLatLng45(x, y)
              : LatLng(y, x);
      final valid = ll.latitude.isFinite &&
          ll.longitude.isFinite &&
          ll.latitude.abs() <= 90 &&
          ll.longitude.abs() <= 180;
      convertedVertices[vertex * 2] = valid ? ll.longitude : double.nan;
      convertedVertices[vertex * 2 + 1] = valid ? ll.latitude : double.nan;
      if (vertex > start &&
          convertedVertices[(vertex - 1) * 2].isFinite &&
          convertedVertices[(vertex - 1) * 2 + 1].isFinite &&
          valid) {
        segmentVertices[segmentOffset++] =
            convertedVertices[(vertex - 1) * 2];
        segmentVertices[segmentOffset++] =
            convertedVertices[(vertex - 1) * 2 + 1];
        segmentVertices[segmentOffset++] = ll.longitude;
        segmentVertices[segmentOffset++] = ll.latitude;
      }
    }
  }
  for (var index = 0; index < flat.textStrings.length; index++) {
    final x = flat.textData[index * 2];
    final y = flat.textData[index * 2 + 1];
    final ll = geographicRange
        ? LatLng(y, x)
        : utmLike
            ? _utmToLatLng45(x, y)
            : LatLng(y, x);
    convertedTextData[index * 2] = ll.longitude;
    convertedTextData[index * 2 + 1] = ll.latitude;
  }
  final segmentIndex =
      VectorSegmentIndex.fromFlatLines(flat.vertices, flat.lineStarts)
          .toTransfer();
  final textIndex =
      SpatialBoundsIndex.fromBounds(_pointBoundsFromFlat(flat.textData))
          .toTransfer();
  final convertedSegmentIndex = VectorSegmentIndex.fromSegments(
    Float64List.sublistView(segmentVertices, 0, segmentOffset),
  ).toTransfer();
  return {
    'vertices': flat.vertices,
    'lineStarts': flat.lineStarts,
    'textData': flat.textData,
    'textStrings': flat.textStrings,
    'convertedVertices': convertedVertices,
    'convertedLineStarts': flat.lineStarts,
    'convertedTextData': convertedTextData,
    'segmentIndex': segmentIndex,
    'textIndex': textIndex,
    'minX': flat.minX,
    'minY': flat.minY,
    'maxX': flat.maxX,
    'maxY': flat.maxY,
    'convertedSegmentIndex': convertedSegmentIndex,
  };
}

Map<String, Object?> _parseDxfToTransfer(String text) =>
    _parseDxfBytesToTransfer(Uint8List.fromList(utf8.encode(text)));

Future<DxfData> parseDxfBytesIsolate(Uint8List bytes) =>
    Isolate.run(() => _parseDxfBytesToTransfer(bytes))
        .then(DxfData.fromTransfer);

Future<DxfData> parseDxfIsolate(String text) =>
    Isolate.run(() => _parseDxfToTransfer(text)).then(DxfData.fromTransfer);

// Entity-aligned byte chunks avoid UTF-8 decode/re-encode round-trips while
// letting the map importer publish early geometry without splitting legacy
// POLYLINE/VERTEX/SEQEND sequences across isolate requests.
List<({Uint8List bytes, int entities})> splitDxfEntityChunksRawBytes(
  Uint8List bytes, {
  int maxEntities = 4000,
}) {
  if (maxEntities < 1) {
    throw ArgumentError.value(maxEntities, 'maxEntities', 'Must be positive.');
  }
  const header = <int>[
    48, 10, 83, 69, 67, 84, 73, 79, 78, 10, 50, 10,
    69, 78, 84, 73, 84, 73, 69, 83, 10,
  ]; // "0\nSECTION\n2\nENTITIES\n"
  const footer = <int>[48, 10, 69, 78, 68, 83, 69, 67, 10]; // "0\nENDSEC\n"

  Uint8List wrapSlice(int start, int end) {
    final builder = BytesBuilder(copy: false)
      ..add(header)
      ..add(Uint8List.sublistView(bytes, start, end))
      ..add(footer);
    return builder.takeBytes();
  }

  final chunks = <({Uint8List bytes, int entities})>[];
  int lineEnd(int start) {
    var end = start;
    while (end < bytes.length && bytes[end] != 10) {
      end++;
    }
    return end;
  }

  (int, int) trimmed(int start, int end) {
    while (start < end &&
        (bytes[start] == 32 || bytes[start] == 9 || bytes[start] == 13)) {
      start++;
    }
    while (end > start &&
        (bytes[end - 1] == 32 || bytes[end - 1] == 9 || bytes[end - 1] == 13)) {
      end--;
    }
    return (start, end);
  }

  bool isAscii(int start, int end, String value) {
    if (end - start != value.length) return false;
    for (var i = 0; i < value.length; i++) {
      if (bytes[start + i] != value.codeUnitAt(i)) return false;
    }
    return true;
  }

  int? integer(int start, int end) {
    var result = 0;
    if (start >= end) return null;
    for (var i = start; i < end; i++) {
      final digit = bytes[i] - 48;
      if (digit < 0 || digit > 9) return null;
      result = result * 10 + digit;
    }
    return result;
  }

  var cursor = 0;
  var inSection = false;
  var inEntities = false;
  var chunkStart = -1;
  var chunkEntities = 0;
  var inPolyline = false;
  while (cursor < bytes.length) {
    final codeStart = cursor;
    final codeEnd = lineEnd(cursor);
    final codeRange = trimmed(cursor, codeEnd);
    cursor = codeEnd < bytes.length ? codeEnd + 1 : codeEnd;
    if (cursor >= bytes.length) break;
    final valueEnd = lineEnd(cursor);
    final valueRange = trimmed(cursor, valueEnd);
    cursor = valueEnd < bytes.length ? valueEnd + 1 : valueEnd;
    final code = integer(codeRange.$1, codeRange.$2);
    if (code == 0) {
      if (inEntities) {
        if (isAscii(valueRange.$1, valueRange.$2, 'ENDSEC')) {
          if (chunkEntities > 0) {
            chunks.add((
              bytes: wrapSlice(chunkStart, codeStart),
              entities: chunkEntities,
            ));
          }
          inEntities = false;
          chunkStart = -1;
          chunkEntities = 0;
          continue;
        }
        if (chunkEntities >= maxEntities && !inPolyline) {
          chunks.add((
            bytes: wrapSlice(chunkStart, codeStart),
            entities: chunkEntities,
          ));
          chunkStart = codeStart;
          chunkEntities = 0;
        }
        chunkEntities++;
        if (isAscii(valueRange.$1, valueRange.$2, 'POLYLINE')) {
          inPolyline = true;
        } else if (isAscii(valueRange.$1, valueRange.$2, 'SEQEND')) {
          inPolyline = false;
        }
      } else if (isAscii(valueRange.$1, valueRange.$2, 'SECTION')) {
        inSection = true;
      } else if (isAscii(valueRange.$1, valueRange.$2, 'ENDSEC')) {
        inSection = false;
      }
    } else if (code == 2 &&
        inSection &&
        isAscii(valueRange.$1, valueRange.$2, 'ENTITIES')) {
      inEntities = true;
      chunkStart = cursor;
    }
  }
  if (inEntities && chunkEntities > 0) {
    chunks.add((
      bytes: wrapSlice(chunkStart, bytes.length),
      entities: chunkEntities,
    ));
  }
  if (chunks.isEmpty) {
    return [(bytes: bytes, entities: 0)];
  }
  return chunks;
}

// Entity-aligned chunks let the map importer publish early geometry without
// cutting legacy POLYLINE/VERTEX/SEQEND sequences across isolate requests.
List<({String text, int entities})> splitDxfEntityChunks(
  String text, {
  int maxEntities = 4000,
}) =>
    splitDxfEntityChunksBytes(
      Uint8List.fromList(utf8.encode(text)),
      maxEntities: maxEntities,
      originalText: text,
    );

List<({String text, int entities})> splitDxfEntityChunksBytes(
  Uint8List bytes, {
  int maxEntities = 4000,
  String? originalText,
}) {
  if (maxEntities < 1) {
    throw ArgumentError.value(maxEntities, 'maxEntities', 'Must be positive.');
  }
  final chunks = <({String text, int entities})>[];
  int lineEnd(int start) {
    var end = start;
    while (end < bytes.length && bytes[end] != 10) {
      end++;
    }
    return end;
  }

  (int, int) trimmed(int start, int end) {
    while (start < end &&
        (bytes[start] == 32 || bytes[start] == 9 || bytes[start] == 13)) {
      start++;
    }
    while (end > start &&
        (bytes[end - 1] == 32 || bytes[end - 1] == 9 || bytes[end - 1] == 13)) {
      end--;
    }
    return (start, end);
  }

  bool isAscii(int start, int end, String value) {
    if (end - start != value.length) return false;
    for (var i = 0; i < value.length; i++) {
      if (bytes[start + i] != value.codeUnitAt(i)) return false;
    }
    return true;
  }

  int? integer(int start, int end) {
    var result = 0;
    if (start >= end) return null;
    for (var i = start; i < end; i++) {
      final digit = bytes[i] - 48;
      if (digit < 0 || digit > 9) return null;
      result = result * 10 + digit;
    }
    return result;
  }

  var cursor = 0;
  var inSection = false;
  var inEntities = false;
  var chunkStart = -1;
  var chunkEntities = 0;
  var inPolyline = false;
  while (cursor < bytes.length) {
    final codeStart = cursor;
    final codeEnd = lineEnd(cursor);
    final codeRange = trimmed(cursor, codeEnd);
    cursor = codeEnd < bytes.length ? codeEnd + 1 : codeEnd;
    if (cursor >= bytes.length) break;
    final valueEnd = lineEnd(cursor);
    final valueRange = trimmed(cursor, valueEnd);
    cursor = valueEnd < bytes.length ? valueEnd + 1 : valueEnd;
    final code = integer(codeRange.$1, codeRange.$2);
    if (code == 0) {
      if (inEntities) {
        if (isAscii(valueRange.$1, valueRange.$2, 'ENDSEC')) {
          if (chunkEntities > 0) {
            final body = utf8.decode(
              Uint8List.sublistView(bytes, chunkStart, codeStart),
              allowMalformed: true,
            );
            chunks.add((
              text: '0\nSECTION\n2\nENTITIES\n${body}0\nENDSEC\n',
              entities: chunkEntities,
            ));
          }
          inEntities = false;
          chunkStart = -1;
          chunkEntities = 0;
          continue;
        }
        if (chunkEntities >= maxEntities && !inPolyline) {
          final body = utf8.decode(
            Uint8List.sublistView(bytes, chunkStart, codeStart),
            allowMalformed: true,
          );
          chunks.add((
            text: '0\nSECTION\n2\nENTITIES\n${body}0\nENDSEC\n',
            entities: chunkEntities,
          ));
          chunkStart = codeStart;
          chunkEntities = 0;
        }
        final entity = String.fromCharCodes(bytes, valueRange.$1, valueRange.$2);
        chunkEntities++;
        if (entity == 'POLYLINE') inPolyline = true;
        if (entity == 'SEQEND') inPolyline = false;
      } else if (isAscii(valueRange.$1, valueRange.$2, 'SECTION')) {
        inSection = true;
      } else if (isAscii(valueRange.$1, valueRange.$2, 'ENDSEC')) {
        inSection = false;
      }
    } else if (code == 2 &&
        inSection &&
        isAscii(valueRange.$1, valueRange.$2, 'ENTITIES')) {
      inEntities = true;
      chunkStart = cursor;
    }
  }
  if (inEntities && chunkEntities > 0) {
    final body = utf8.decode(
      Uint8List.sublistView(bytes, chunkStart, bytes.length),
      allowMalformed: true,
    );
    chunks.add((
      text: '0\nSECTION\n2\nENTITIES\n${body}0\nENDSEC\n',
      entities: chunkEntities,
    ));
  }
  if (chunks.isEmpty) {
    final text = originalText ??
        utf8.decode(bytes, allowMalformed: true);
    return [(text: text, entities: 0)];
  }
  return chunks;
}

String _cleanDxfText(String value) => value
    .replaceAll(r'\P', ' ')
    .replaceAll(r'\~', ' ')
    .replaceAll(RegExp(r'\\[A-Za-z][^;]*;'), '')
    .replaceAll(RegExp(r'[{}]'), '')
    .replaceAll('%%d', '°')
    .replaceAll('%%p', '±')
    .replaceAll('%%c', 'Ø')
    .trim();

LatLng _utmToLatLng45(double easting, double northing) {
  const a = 6378137.0;
  const k0 = 0.9996;
  const e2 = 0.0066943799901413165;
  double p2(double value) => value * value;
  double p3(double value) => value * value * value;
  double p4(double value) => value * value * value * value;
  double p5(double value) => value * value * value * value * value;
  double p6(double value) => value * value * value * value * value * value;
  final ep2 = e2 / (1 - e2);
  final x = easting - 500000;
  final m = northing / k0;
  final mu = m /
      (a * (1 - e2 / 4 - 3 * p2(e2) / 64 - 5 * p3(e2) / 256));
  final e1 = (1 - math.sqrt(1 - e2)) / (1 + math.sqrt(1 - e2));
  final phi1 = mu +
      (3 * e1 / 2 - 27 * p3(e1) / 32) * math.sin(2 * mu) +
      (21 * p2(e1) / 16 - 55 * p4(e1) / 32) *
          math.sin(4 * mu) +
      (151 * p3(e1) / 96) * math.sin(6 * mu) +
      (1097 * p4(e1) / 512) * math.sin(8 * mu);
  final sinPhi = math.sin(phi1);
  final cosPhi = math.cos(phi1);
  final tanPhi = math.tan(phi1);
  final n1 = a / math.sqrt(1 - e2 * sinPhi * sinPhi);
  final t1 = tanPhi * tanPhi;
  final c1 = ep2 * cosPhi * cosPhi;
  final radiusRoot = math.sqrt(1 - e2 * sinPhi * sinPhi);
  final r1 = a * (1 - e2) / (radiusRoot * radiusRoot * radiusRoot);
  final d = x / (n1 * k0);
  final latitude = phi1 -
      (n1 * tanPhi / r1) *
          (d * d / 2 -
              (5 + 3 * t1 + 10 * c1 - 4 * c1 * c1 - 9 * ep2) *
                  p4(d) /
                  24 +
              (61 +
                      90 * t1 +
                      298 * c1 +
                      45 * t1 * t1 -
                      252 * ep2 -
                      3 * c1 * c1) *
                  p6(d) /
                  720);
  final longitudeOrigin = (45 - 1) * 6 - 180 + 3;
  final longitude = longitudeOrigin *
          math.pi /
          180 +
      (d -
              (1 + 2 * t1 + c1) * p3(d) / 6 +
              (5 -
                      2 * c1 +
                      28 * t1 -
                      3 * c1 * c1 +
                      8 * ep2 +
                      24 * t1 * t1) *
                  p5(d) /
                  120) /
          cosPhi;
  return LatLng(
    latitude * 180 / math.pi,
    longitude * 180 / math.pi,
  );
}
