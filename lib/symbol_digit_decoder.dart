import 'dart:math' as math;

import 'vector_engine.dart';
import 'vector_glyph_ocr.dart';

/// Exact reader for cadastral sheets whose plot numbers are Devanagari digit
/// OUTLINES (no TEXT entities). In this CAD font every digit outline has a
/// fixed vertex count, rigid under rotation, so no OCR guessing is needed.
class SymbolDigitDecoder {
  SymbolDigitDecoder._();

  // Outer outline vertex count -> digit. Inner holes (33, 42, 43, 54, 55,
  // 74, 75) are deliberately absent.
  static const Map<int, int> _digitByVertices = <int, int>{
    96: 0, 103: 9, 138: 2, 136: 2, 144: 3, //
    57: 4, 95: 5, 160: 6, 228: 7, 89: 8, 94: 1,
  };

  /// Returns an empty list when the drawing does not use this font, so the
  /// caller can fall back to the general OCR.
  static List<VectorGlyphLocalHit> decode(CompactVectorDataset ds) {
    final verts = ds.lod0.vertices;
    final starts = ds.lod0.lineStarts;
    // Geographic datasets are converted to metres for the geometry tests.
    final ky = ds.isLocal ? 1.0 : 111320.0;
    final kx =
        ds.isLocal ? 1.0 : ky * math.cos((ds.minY + ds.maxY) * math.pi / 360);

    final glyphs = <_Glyph>[];
    for (var id = 0; id < ds.lod0.lineCount; id++) {
      final s = starts[id];
      final e = starts[id + 1];
      final digit = _digitByVertices[e - s];
      if (digit == null) continue;
      var sx = 0.0, sy = 0.0;
      for (var v = s; v < e; v++) {
        sx += verts[v * 2];
        sy += verts[v * 2 + 1];
      }
      final cx = sx / (e - s), cy = sy / (e - s);
      var r2 = 0.0;
      for (var v = s; v < e; v++) {
        final dx = (verts[v * 2] - cx) * kx;
        final dy = (verts[v * 2 + 1] - cy) * ky;
        r2 = math.max(r2, dx * dx + dy * dy);
      }
      glyphs.add(_Glyph(
        digit,
        e - s,
        cx,
        cy,
        cx * kx,
        cy * ky,
        2 * math.sqrt(r2),
        math.atan2((verts[s * 2 + 1] - cy) * ky, (verts[s * 2] - cx) * kx),
      ));
    }
    if (glyphs.length < 200) return const [];

    // Upright reference angle per outline type = its most common angle.
    final hist = <int, List<int>>{};
    for (final g in glyphs) {
      final bin = ((g.angle + math.pi) * 180 / math.pi).floor() % 360;
      (hist[g.count] ??= List<int>.filled(360, 0))[bin]++;
    }
    final base = <int, double>{};
    hist.forEach((count, h) {
      var best = 0;
      for (var i = 1; i < 360; i++) {
        if (h[i] > h[best]) best = i;
      }
      base[count] = (best + 0.5) * math.pi / 180 - math.pi;
    });
    for (final g in glyphs) {
      g.theta = _wrap(g.angle - base[g.count]!);
    }

    final sizes = [for (final g in glyphs) g.size]..sort();
    final cell = math.max(sizes[(sizes.length * 0.9).floor()] * 1.3, 1e-9);
    final grid = <(int, int), List<int>>{};
    for (var i = 0; i < glyphs.length; i++) {
      final g = glyphs[i];
      (grid[((g.x / cell).floor(), (g.y / cell).floor())] ??= []).add(i);
    }

    final parent = List<int>.generate(glyphs.length, (i) => i);
    int find(int i) {
      while (parent[i] != i) {
        parent[i] = parent[parent[i]];
        i = parent[i];
      }
      return i;
    }

    // Link every digit to the nearest digit on its right along its baseline.
    for (var i = 0; i < glyphs.length; i++) {
      final a = glyphs[i];
      final ux = math.cos(a.theta), uy = math.sin(a.theta);
      final gx = (a.x / cell).floor(), gy = (a.y / cell).floor();
      var bestX = double.infinity;
      int? next;
      for (var ox = -1; ox <= 1; ox++) {
        for (var oy = -1; oy <= 1; oy++) {
          for (final j in grid[(gx + ox, gy + oy)] ?? const <int>[]) {
            if (j == i) continue;
            final b = glyphs[j];
            final h = math.max(a.size, b.size);
            final dx = b.x - a.x, dy = b.y - a.y;
            final along = dx * ux + dy * uy;
            final across = (dy * ux - dx * uy).abs();
            if (along > 0 &&
                along < h * 1.3 &&
                along < bestX &&
                across < h * 0.4 &&
                _wrap(b.theta - a.theta).abs() < 0.2) {
              bestX = along;
              next = j;
            }
          }
        }
      }
      if (next != null) parent[find(i)] = find(next);
    }

    final groups = <int, List<_Glyph>>{};
    for (var i = 0; i < glyphs.length; i++) {
      (groups[find(i)] ??= []).add(glyphs[i]);
    }

    final hits = <VectorGlyphLocalHit>[];
    for (final m in groups.values) {
      final ux = math.cos(m.first.theta), uy = math.sin(m.first.theta);
      m.sort((a, b) => (a.x * ux + a.y * uy).compareTo(b.x * ux + b.y * uy));
      final text = m.map((g) => g.digit).join();
      // Longer runs are merged labels or hatching, never a plot number.
      if (text.length > 4 || text.startsWith('0')) continue;
      final xs = m.map((g) => g.cx), ys = m.map((g) => g.cy);
      hits.add(VectorGlyphLocalHit(
        digits: text,
        rawDigits: text,
        cx: xs.reduce((a, b) => a + b) / m.length,
        cy: ys.reduce((a, b) => a + b) / m.length,
        confidence: 1.0,
        angleRad: m.first.theta,
        minX: xs.reduce(math.min),
        minY: ys.reduce(math.min),
        maxX: xs.reduce(math.max),
        maxY: ys.reduce(math.max),
      ));
    }
    return hits;
  }

  static double _wrap(double a) => math.atan2(math.sin(a), math.cos(a));
}

class _Glyph {
  _Glyph(this.digit, this.count, this.cx, this.cy, this.x, this.y, this.size,
      this.angle);
  final int digit, count;
  final double cx, cy, x, y, size, angle;
  double theta = 0;
}
