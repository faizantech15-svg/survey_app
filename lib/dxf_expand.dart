import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// Rewrites a DXF before parsing: expands INSERT blocks (nested, scale,
/// rotation), flattens bulge curves and converts $INSUNITS to metres.
/// Text is copied byte for byte, so its encoding survives the rewrite.
/// Block entity types that cannot be drawn are counted into [skipped].
Uint8List expandDxf(Uint8List bytes, {Map<String, int>? skipped}) {
  var units = 0;
  double? extMinX, extMinY, extMaxX, extMaxY;
  var variable = '';
  var section = '';
  final blocks = <String, _Block>{};
  _Block? block;
  var needed = false;

  // Pass 1: header and blocks only; model-space entities are not retained.
  for (final e in _read(bytes)) {
    if (e.type == 'SECTION') {
      section = e.s(2);
      if (section == 'HEADER') {
        for (final (c, v) in e.g) {
          if (c == 9) variable = v;
          if (c == 70 && variable == r'$INSUNITS') units = int.tryParse(v) ?? 0;
          if (c == 10 && variable == r'$EXTMIN') extMinX = double.tryParse(v);
          if (c == 20 && variable == r'$EXTMIN') extMinY = double.tryParse(v);
          if (c == 10 && variable == r'$EXTMAX') extMaxX = double.tryParse(v);
          if (c == 20 && variable == r'$EXTMAX') extMaxY = double.tryParse(v);
        }
      }
    } else if (section == 'BLOCKS') {
      if (e.type == 'BLOCK') {
        block = _Block(e.d(10), e.d(20), e.d(30));
        blocks[e.s(2)] = block;
      } else if (e.type == 'ENDBLK') {
        block = null;
      } else {
        block?.items.add(e);
      }
    } else if (section == 'ENTITIES') {
      if (e.type == 'INSERT' ||
          e.type == 'MINSERT' ||
          (e.type == 'DIMENSION' && blocks.containsKey(e.s(2))) ||
          (e.isPath && e.g.any((p) => p.$1 == 42))) {
        needed = true;
      }
    }
  }

  final unitScale =
      const {1: 0.0254, 2: 0.3048, 4: 0.001, 5: 0.01}[units] ?? 1.0;
  bool isUtmExtent(double xScale, double yScale) =>
      extMinX != null &&
      extMinY != null &&
      extMaxX != null &&
      extMaxY != null &&
      extMinX! <= extMaxX! &&
      extMinY! <= extMaxY! &&
      extMinX! * xScale >= 100000 &&
      extMaxX! * xScale <= 900000 &&
      extMinY! * yScale >= 0 &&
      extMaxY! * yScale <= 10000000;
  final isUtmInDeclaredUnits = isUtmExtent(unitScale, unitScale);
  final isUtmAlreadyMeters = isUtmExtent(1, 1);
  final scale = isUtmInDeclaredUnits && unitScale != 1.0
      ? unitScale
      : isUtmAlreadyMeters
          ? 1.0
          : unitScale;
  if (!needed && scale == 1.0) return bytes;

  final out = BytesBuilder(copy: false);
  final pending = StringBuffer();
  void flush() {
    // [_read] maps each byte to one code unit; Latin-1 maps it back.
    out.add(latin1.encode(pending.toString()));
    pending.clear();
  }

  void w(int c, Object v) {
    pending.write('$c\n$v\n');
    if (pending.length > 65536) flush();
  }

  var nested = 0; // guards against runaway nested blocks only

  // [zs] holds one elevation per vertex of [v]; NaN means unknown.
  void path(List<(double, double, double)> v, bool closed, _M m, String layer,
      List<double> zs, List<(int, String)> colour) {
    if (v.length < 2) return;
    final pts = <(double, double)>[(v.first.$1, v.first.$2)];
    final heights = <double>[zs.first];
    for (var k = 0; k < (closed ? v.length : v.length - 1); k++) {
      final (x1, y1, bulge) = v[k];
      final (x2, y2, _) = v[(k + 1) % v.length];
      final dx = x2 - x1, dy = y2 - y1;
      if (bulge.abs() >= 1e-5 && (dx != 0 || dy != 0)) {
        final theta = 4 * math.atan(bulge);
        final h = 0.5 / math.tan(theta / 2);
        final cx = (x1 + x2) / 2 - dy * h, cy = (y1 + y2) / 2 + dx * h;
        final r = math.sqrt(math.pow(x1 - cx, 2) + math.pow(y1 - cy, 2));
        final a0 = math.atan2(y1 - cy, x1 - cx);
        final n = math.max(2, (theta.abs() / (math.pi / 24)).ceil());
        for (var t = 1; t < n; t++) {
          final a = a0 + theta * t / n;
          pts.add((cx + r * math.cos(a), cy + r * math.sin(a)));
          final z1 = zs[k], z2 = zs[(k + 1) % v.length];
          heights.add(z1 + (z2 - z1) * t / n);
        }
      }
      pts.add((x2, y2));
      heights.add(zs[(k + 1) % v.length]);
    }
    // One shared height fits an LWPOLYLINE; differing heights need 3D vertices.
    final threeD = heights.any((z) => z.isFinite) &&
        !heights.every((z) => z == heights.first);
    w(0, threeD ? 'POLYLINE' : 'LWPOLYLINE');
    w(8, layer);
    for (final (c, s) in colour) {
      w(c, s);
    }
    if (threeD) {
      w(66, 1);
      w(70, (closed ? 1 : 0) | 8);
      for (var k = 0; k < pts.length; k++) {
        final (x, y) = pts[k];
        w(0, 'VERTEX');
        w(8, layer);
        w(10, m.x(x, y));
        w(20, m.y(x, y));
        if (heights[k].isFinite) w(30, m.z(heights[k]));
        w(70, 32);
      }
      w(0, 'SEQEND');
      w(8, layer);
      return;
    }
    w(90, pts.length);
    w(70, closed ? 1 : 0);
    if (heights.first.isFinite) w(38, m.z(heights.first));
    for (final (x, y) in pts) {
      w(10, m.x(x, y));
      w(20, m.y(x, y));
    }
  }

  // Codes 10-18, 20-28 and 30-38 are coordinates; [arcRadius] covers the
  // radius of HATCH circular edges (the same code is a ratio for ellipses).
  void copyScaled(_E e) {
    w(0, e.type);
    var edge = 0, polylinePath = false;
    for (final (c, s) in e.g) {
      if (e.type == 'HATCH') {
        if (c == 92) {
          polylinePath = (int.tryParse(s) ?? 0) & 2 != 0;
          edge = 0;
        }
        if (c == 72 && !polylinePath) edge = int.tryParse(s) ?? 0;
        if (c == 75) edge = 0;
      }
      final length = (c >= 10 && c <= 18) ||
          (c >= 20 && c <= 28) ||
          (c >= 30 && c <= 38) ||
          (c == 40 &&
              ((e.type == 'HATCH' && edge == 2) ||
                  e.type == 'CIRCLE' ||
                  e.type == 'ARC' ||
                  e.type == 'TEXT' ||
                  e.type == 'MTEXT'));
      w(c, length && scale != 1.0 ? (double.tryParse(s) ?? 0) * scale : s);
    }
  }

  void emit(List<_E> items, _M m, String parentLayer, int depth,
      List<(int, String)> parentColour) {
    for (var i = 0; i < items.length; i++) {
      final e = items[i];
      if (depth == 0 && e.d(67).round() == 1) {
        if (e.type == 'POLYLINE') {
          while (i + 1 < items.length && items[i + 1].type == 'VERTEX') {
            i++;
          }
        }
        continue; // Skip Paper Space entities
      }
      if (depth > 0 && ++nested > _maxNested) {
        throw const FormatException(
            'DXF blocks expand to over $_maxNested entities; import stopped.');
      }
      final own = e.s(8);
      final layer = (own.isEmpty || own == '0') && parentLayer.isNotEmpty
          ? parentLayer
          : own;
      // Colour 0 is BYBLOCK: take the colour of the INSERT.
      final colour = e.s(62) == '0'
          ? parentColour
          : [
              for (final p in e.g)
                if (p.$1 == 62 || p.$1 == 420) p
            ];
      switch (e.type) {
        case 'INSERT' || 'MINSERT':
          final b = blocks[e.s(2)];
          if (b == null) {
            skipped?.update('INSERT without block', (n) => n + 1,
                ifAbsent: () => 1);
            break;
          }
          if (depth >= 8) {
            throw const FormatException(
                'DXF blocks are nested deeper than 8 levels; import stopped.');
          }
          final rotDeg = e.d(50);
          final rot = rotDeg * math.pi / 180;
          final cosR = math.cos(rot), sinR = math.sin(rot);
          final sx = e.d(41, 1), sy = e.d(42, 1);
          final a = cosR * sx, bb = sinR * sx;
          final c = -sinR * sy, d = cosR * sy;
          final cols = math.max(1, e.d(70, 1).round()).clamp(1, 500);
          final rows = math.max(1, e.d(71, 1).round()).clamp(1, 500);
          final colSp = e.d(44), rowSp = e.d(45);
          final mirrored = e.d(230, 1.0) < 0.0;
          final insX = e.d(10), insY = e.d(20);
          final sz = e.d(43, 1), tz = e.d(30) - b.z * sz;
          for (var r = 0; r < rows; r++) {
            for (var col = 0; col < cols; col++) {
              final gx = col * colSp, gy = r * rowSp;
              final ox = gx * cosR - gy * sinR;
              final oy = gx * sinR + gy * cosR;
              var child = _M(
                a,
                bb,
                c,
                d,
                (insX + ox) - a * b.x - c * b.y,
                (insY + oy) - bb * b.x - d * b.y,
                sz,
                tz,
              );
              if (mirrored) {
                child = const _M(-1, 0, 0, 1, 0, 0, 1, 0).combine(child);
              }
              emit(b.items, m.combine(child), layer, depth + 1, colour);
            }
          }
        case 'DIMENSION':
          final db = blocks[e.s(2)];
          if (db != null) {
            emit(db.items, m, layer, depth + 1, colour);
          } else if (depth == 0) {
            copyScaled(e);
          }
        case 'LINE':
          path([(e.d(10), e.d(20), 0), (e.d(11), e.d(21), 0)], false, m, layer,
              [e.z(30), e.z(31)], colour);
        case 'LWPOLYLINE':
          final v = <(double, double, double)>[];
          double x = 0;
          for (final (c, s) in e.g) {
            final n = double.tryParse(s) ?? 0;
            if (c == 10) x = n;
            if (c == 20) v.add((x, n, 0));
            if (c == 42 && v.isNotEmpty) v.last = (v.last.$1, v.last.$2, n);
          }
          path(v, e.d(70).toInt() & 1 == 1, m, layer,
              List.filled(v.length, e.z(38)), colour);
        case 'POLYLINE':
          final v = <(double, double, double)>[];
          final zs = <double>[];
          final flags = e.d(70).toInt();
          // A 2D polyline keeps its elevation on the header.
          final elevation = flags & 8 == 0 && e.d(30) != 0 ? e.d(30) : null;
          while (i + 1 < items.length && items[i + 1].type == 'VERTEX') {
            final p = items[++i];
            v.add((p.d(10), p.d(20), p.d(42)));
            zs.add(elevation ?? p.z(30));
          }
          path(v, flags & 1 == 1, m, layer, zs, colour);
        case 'CIRCLE' || 'ARC':
          final r = e.d(40);
          final a0 = e.type == 'ARC' ? e.d(50) : 0.0;
          var sweep = e.type == 'ARC' ? (e.d(51) - a0) % 360 : 360.0;
          if (sweep == 0) sweep = 360;
          final n = math.max(8, (sweep / 7.5).ceil());
          path([
            for (var k = 0; k <= n; k++)
              (
                e.d(10) + r * math.cos((a0 + sweep * k / n) * math.pi / 180),
                e.d(20) + r * math.sin((a0 + sweep * k / n) * math.pi / 180),
                0.0
              )
          ], false, m, layer, List.filled(n + 1, e.z(30)), colour);
        case 'TEXT' || 'MTEXT' || 'ATTRIB':
          w(0, e.type == 'MTEXT' ? 'MTEXT' : 'TEXT');
          w(8, layer);
          for (final (c, s) in colour) {
            w(c, s);
          }
          w(10, m.x(e.d(10), e.d(20)));
          w(20, m.y(e.d(10), e.d(20)));
          if (e.z(30).isFinite) w(30, m.z(e.z(30)));
          w(40, e.d(40) * math.sqrt(m.c * m.c + m.d * m.d));
          w(50, e.d(50) + math.atan2(m.b, m.a) * 180 / math.pi);
          for (final (c, s) in e.g) {
            if (c == 1 || c == 3) w(c, s);
          }
          if (e.g.any((p) => p.$1 == 11 || p.$1 == 21)) {
            w(11, m.x(e.d(11), e.d(21)));
            w(21, m.y(e.d(11), e.d(21)));
          }
        case 'SEQEND' || 'ATTDEF':
          break;
        default:
          if (depth > 0) {
            skipped?.update(e.type, (n) => n + 1, ifAbsent: () => 1);
            break;
          }
          copyScaled(e);
      }
    }
  }

  // Pass 2: rewrite one entity (or one POLYLINE group) at a time.
  section = '';
  final root = _M(scale, 0, 0, scale, 0, 0, scale, 0);
  final group = <_E>[];
  void emitGroup() {
    if (group.isEmpty) return;
    emit(group, root, '', 0, const []);
    group.clear();
  }

  for (final e in _read(bytes)) {
    if (e.type == 'SECTION') section = e.s(2);
    if (section == 'ENTITIES' && e.type != 'SECTION') {
      if (e.type != 'VERTEX') emitGroup();
      if (e.type != 'ENDSEC') {
        group.add(e);
        continue;
      }
      section = '';
    }
    w(0, e.type);
    for (final (c, s) in e.g) {
      w(c, s);
    }
  }
  emitGroup();
  flush();
  return out.takeBytes();
}

const _maxNested = 2000000;

/// Streams entities straight from the bytes (no whole-file String or line list).
/// Only ASCII whitespace is trimmed, so UTF-8 bytes such as 0x85/0xA0 survive.
Iterable<_E> _read(Uint8List bytes) sync* {
  var pos = 0;
  String line(bool keepSpaces) {
    var s = pos;
    while (pos < bytes.length && bytes[pos] != 10) {
      pos++;
    }
    var end = pos++;
    bool ws(int c) => c == 13 || (!keepSpaces && (c == 32 || c == 9));
    while (end > s && ws(bytes[end - 1])) {
      end--;
    }
    while (s < end && ws(bytes[s])) {
      s++;
    }
    return String.fromCharCodes(bytes, s, end);
  }

  _E? current;
  while (pos < bytes.length) {
    final code = int.tryParse(line(false));
    if (pos >= bytes.length) break;
    final value = line(code == 1 || code == 3);
    if (code == null) continue;
    if (code == 0) {
      if (current != null) yield current;
      current = _E(value);
    } else {
      current?.g.add((code, value));
    }
  }
  if (current != null) yield current;
}

class _E {
  _E(this.type);
  final String type;
  final g = <(int, String)>[];
  bool get isPath => type == 'LWPOLYLINE' || type == 'VERTEX';
  String s(int code) {
    for (final (c, v) in g) {
      if (c == code) return v;
    }
    return '';
  }

  double d(int code, [double fallback = 0]) =>
      double.tryParse(s(code)) ?? fallback;

  /// An elevation; NaN when the entity has none.
  double z(int code) => d(code, double.nan);
}

class _Block {
  _Block(this.x, this.y, this.z);
  final double x, y, z;
  final items = <_E>[];
}

/// 2D affine matrix: x' = a*x + c*y + tx, y' = b*x + d*y + ty,
/// with its own elevation scale and offset: z' = sz*z + tz.
class _M {
  const _M(this.a, this.b, this.c, this.d, this.tx, this.ty, this.sz, this.tz);
  final double a, b, c, d, tx, ty, sz, tz;
  double x(double px, double py) => a * px + c * py + tx;
  double y(double px, double py) => b * px + d * py + ty;
  double z(double pz) => sz * pz + tz;
  _M combine(_M o) => _M(
      a * o.a + c * o.b,
      b * o.a + d * o.b,
      a * o.c + c * o.d,
      b * o.c + d * o.d,
      x(o.tx, o.ty),
      y(o.tx, o.ty),
      sz * o.sz,
      z(o.tz));
}
