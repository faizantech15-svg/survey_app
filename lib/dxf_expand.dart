import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// Rewrites a DXF before parsing: expands INSERT blocks (nested, scale,
/// rotation), flattens bulge curves and converts $INSUNITS to metres.
Uint8List expandDxf(Uint8List bytes) {
  var units = 0;
  double? extX, extY;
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
          if (c == 10 && variable == r'$EXTMIN') extX = double.tryParse(v);
          if (c == 20 && variable == r'$EXTMIN') extY = double.tryParse(v);
        }
      }
    } else if (section == 'BLOCKS') {
      if (e.type == 'BLOCK') {
        block = _Block(e.d(10), e.d(20));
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

  // UTM 45N drawings are already metres, whatever the header claims.
  final isUtm = extX != null &&
      extY != null &&
      extX > 1e5 &&
      extX < 9e5 &&
      extY > 2e6 &&
      extY < 3.2e6;
  final scale = isUtm
      ? 1.0
      : const {1: 0.0254, 2: 0.3048, 4: 0.001, 5: 0.01}[units] ?? 1.0;
  if (!needed && scale == 1.0) return bytes;

  final out = BytesBuilder(copy: false);
  final pending = StringBuffer();
  void flush() {
    out.add(latin1.encode(pending.toString()));
    pending.clear();
  }

  void w(int c, Object v) {
    pending.write('$c\n$v\n');
    if (pending.length > 65536) flush();
  }

  var nested = 0; // guards against runaway nested blocks only

  void path(List<(double, double, double)> v, bool closed, _M m, String layer) {
    if (v.length < 2) return;
    final pts = <(double, double)>[(v.first.$1, v.first.$2)];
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
        }
      }
      pts.add((x2, y2));
    }
    w(0, 'LWPOLYLINE');
    w(8, layer);
    w(90, pts.length);
    w(70, closed ? 1 : 0);
    for (final (x, y) in pts) {
      w(10, m.x(x, y));
      w(20, m.y(x, y));
    }
  }

  void emit(List<_E> items, _M m, String parentLayer, int depth) {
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
      switch (e.type) {
        case 'INSERT' || 'MINSERT':
          final b = blocks[e.s(2)];
          if (b == null) break;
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
              );
              if (mirrored) {
                child = const _M(-1, 0, 0, 1, 0, 0).combine(child);
              }
              emit(b.items, m.combine(child), layer, depth + 1);
            }
          }
        case 'DIMENSION':
          final db = blocks[e.s(2)];
          if (db != null) {
            emit(db.items, m, layer, depth + 1);
          } else if (depth == 0) {
            w(0, e.type);
            for (final (c, s) in e.g) {
              final coord = (c >= 10 && c <= 18) || (c >= 20 && c <= 28);
              w(
                  c,
                  coord && scale != 1.0
                      ? (double.tryParse(s) ?? 0) * scale
                      : s);
            }
          }
        case 'LINE':
          path([(e.d(10), e.d(20), 0), (e.d(11), e.d(21), 0)], false, m, layer);
        case 'LWPOLYLINE':
          final v = <(double, double, double)>[];
          double x = 0;
          for (final (c, s) in e.g) {
            final n = double.tryParse(s) ?? 0;
            if (c == 10) x = n;
            if (c == 20) v.add((x, n, 0));
            if (c == 42 && v.isNotEmpty) v.last = (v.last.$1, v.last.$2, n);
          }
          path(v, e.d(70).toInt() & 1 == 1, m, layer);
        case 'POLYLINE':
          final v = <(double, double, double)>[];
          while (i + 1 < items.length && items[i + 1].type == 'VERTEX') {
            final p = items[++i];
            v.add((p.d(10), p.d(20), p.d(42)));
          }
          path(v, e.d(70).toInt() & 1 == 1, m, layer);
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
          ], false, m, layer);
        case 'TEXT' || 'MTEXT' || 'ATTRIB':
          w(0, e.type == 'MTEXT' ? 'MTEXT' : 'TEXT');
          w(8, layer);
          w(10, m.x(e.d(10), e.d(20)));
          w(20, m.y(e.d(10), e.d(20)));
          w(40, e.d(40) * math.sqrt(m.c * m.c + m.d * m.d));
          w(50, e.d(50) + math.atan2(m.b, m.a) * 180 / math.pi);
          for (final (c, s) in e.g) {
            if (c == 1 || c == 3) w(c, s);
          }
        case 'SEQEND' || 'ATTDEF':
          break;
        default:
          if (depth > 0) break; // unsupported entity inside a block
          w(0, e.type);
          for (final (c, s) in e.g) {
            final coord = (c >= 10 && c <= 18) || (c >= 20 && c <= 28);
            w(c, coord && scale != 1.0 ? (double.tryParse(s) ?? 0) * scale : s);
          }
      }
    }
  }

  // Pass 2: rewrite one entity (or one POLYLINE group) at a time.
  section = '';
  final root = _M(scale, 0, 0, scale, 0, 0);
  final group = <_E>[];
  void emitGroup() {
    if (group.isEmpty) return;
    emit(group, root, '', 0);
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
}

class _Block {
  _Block(this.x, this.y);
  final double x, y;
  final items = <_E>[];
}

/// 2D affine matrix: x' = a*x + c*y + tx, y' = b*x + d*y + ty.
class _M {
  const _M(this.a, this.b, this.c, this.d, this.tx, this.ty);
  final double a, b, c, d, tx, ty;
  double x(double px, double py) => a * px + c * py + tx;
  double y(double px, double py) => b * px + d * py + ty;
  _M combine(_M o) => _M(a * o.a + c * o.b, b * o.a + d * o.b,
      a * o.c + c * o.d, b * o.c + d * o.d, x(o.tx, o.ty), y(o.tx, o.ty));
}
