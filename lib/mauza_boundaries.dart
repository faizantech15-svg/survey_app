import 'dart:math' as math;
import 'dart:typed_data';

import 'vector_engine.dart';
import 'vector_glyph_ocr.dart';

/// Splits decoded plot numbers into Mauzas using the thick boundary bands of a
/// cadastral sheet (three or more near-parallel lines close together).
class MauzaBoundaries {
  MauzaBoundaries._();

  /// A Mauza id (0..4) per hit, or null when no usable boundaries are found.
  static List<int>? assign(
    CompactVectorDataset ds,
    List<VectorGlyphLocalHit> hits,
  ) {
    if (hits.length < 2000) return null;
    final ky = ds.isLocal ? 1.0 : 111320.0;
    final kx =
        ds.isLocal ? 1.0 : ky * math.cos((ds.minY + ds.maxY) * math.pi / 360);

    // One drawing unit "u", from the median digit height (about 19 u).
    final heights = <double>[];
    for (final h in hits) {
      final digits = h.digits.length;
      if (digits < 2) continue;
      final w = (h.maxX - h.minX) * kx, t = (h.maxY - h.minY) * ky;
      heights.add(math.sqrt(w * w + t * t) / (digits - 1));
    }
    if (heights.isEmpty) return null;
    heights.sort();
    final u = heights[heights.length ~/ 2] / 19;
    if (u <= 0) return null;

    final verts = ds.lod0.vertices;
    final starts = ds.lod0.lineStarts;
    final seg = <double>[]; // ax, ay, dirX, dirY, length
    for (var id = 0; id < ds.lod0.lineCount; id++) {
      for (var v = starts[id]; v + 1 < starts[id + 1]; v++) {
        final ax = verts[v * 2] * kx, ay = verts[v * 2 + 1] * ky;
        final dx = verts[v * 2 + 2] * kx - ax;
        final dy = verts[v * 2 + 3] * ky - ay;
        final len = math.sqrt(dx * dx + dy * dy);
        if (len > 8 * u) seg.addAll([ax, ay, dx / len, dy / len, len]);
      }
    }
    final n = seg.length ~/ 5;
    if (n == 0) return null;

    final cellG = 25 * u;
    final grid = <(int, int), List<int>>{};
    for (var i = 0; i < n; i++) {
      final o = i * 5;
      for (var t = 0.0; t < seg[o + 4] + cellG / 2; t += cellG / 2) {
        final s = math.min(t, seg[o + 4]);
        final key = (
          ((seg[o] + seg[o + 2] * s) / cellG).floor(),
          ((seg[o + 1] + seg[o + 3] * s) / cellG).floor(),
        );
        final list = grid[key] ??= <int>[];
        if (list.isEmpty || list.last != i) list.add(i);
      }
    }

    bool isThick(int i) {
      final o = i * 5;
      final mx = seg[o] + seg[o + 2] * seg[o + 4] / 2;
      final my = seg[o + 1] + seg[o + 3] * seg[o + 4] / 2;
      final gx = (mx / cellG).floor(), gy = (my / cellG).floor();
      final seen = <int>{i};
      var parallel = 0;
      for (var a = -1; a <= 1; a++) {
        for (var b = -1; b <= 1; b++) {
          for (final j in grid[(gx + a, gy + b)] ?? const <int>[]) {
            if (!seen.add(j)) continue;
            final p = j * 5;
            if ((seg[o + 2] * seg[p + 2] + seg[o + 3] * seg[p + 3]).abs() <
                0.99) {
              continue;
            }
            final wx = mx - seg[p], wy = my - seg[p + 1];
            final along = wx * seg[p + 2] + wy * seg[p + 3];
            final perp = wx * seg[p + 3] - wy * seg[p + 2];
            if (along >= -2 * u &&
                along <= seg[p + 4] + 2 * u &&
                perp.abs() < 13 * u &&
                ++parallel >= 2) {
              return true;
            }
          }
        }
      }
      return false;
    }

    // Raster of the sheet, 8 u per cell, with a 20 cell margin.
    final cell = 8 * u;
    final originX = ds.minX * kx - 20 * cell;
    final originY = ds.minY * ky - 20 * cell;
    final w = ((ds.maxX - ds.minX) * kx / cell).ceil() + 41;
    final h = ((ds.maxY - ds.minY) * ky / cell).ceil() + 41;
    if (w <= 0 || h <= 0 || w * h > 16000000) return null;
    int cellOf(double x, double y) {
      final cx = ((x - originX) / cell).floor().clamp(0, w - 1);
      final cy = ((y - originY) / cell).floor().clamp(0, h - 1);
      return cy * w + cx;
    }

    final all = Uint8List(w * h), bar = Uint8List(w * h);
    for (var i = 0; i < n; i++) {
      final o = i * 5;
      final thick = isThick(i);
      final steps = (seg[o + 4] / (3 * u)).floor() + 1;
      for (var k = 0; k <= steps; k++) {
        final s = seg[o + 4] * k / steps;
        final c =
            cellOf(seg[o] + seg[o + 2] * s, seg[o + 1] + seg[o + 3] * s);
        all[c] = 1;
        if (thick) bar[c] = 1;
      }
    }

    // Outside of the sheet: reachable from the corner, then grown back.
    final near = _dilate(all, w, h, 8);
    final outside = Uint8List(w * h);
    _flood(0, w, h, (c) => near[c] == 0 && outside[c] == 0,
        (c) => outside[c] = 1);
    final blocked = _dilate(bar, w, h, 2);
    final grown = _dilate(outside, w, h, 8);
    for (var c = 0; c < w * h; c++) {
      if (grown[c] == 1) blocked[c] = 1;
    }

    final label = Int32List(w * h);
    var next = 0;
    for (var c = 0; c < w * h; c++) {
      if (blocked[c] == 1 || label[c] != 0) continue;
      final id = ++next;
      _flood(c, w, h, (d) => blocked[d] == 0 && label[d] == 0,
          (d) => label[d] = id);
    }

    final own = [
      for (final hit in hits) label[cellOf(hit.cx * kx, hit.cy * ky)],
    ];
    final count = <int, int>{};
    for (final r in own) {
      if (r != 0) count[r] = (count[r] ?? 0) + 1;
    }
    final top = count.keys.toList()
      ..sort((a, b) => count[b]!.compareTo(count[a]!));
    if (top.length < 5 || count[top[4]]! < hits.length * 0.05) return null;
    final main = top.sublist(0, 5);

    final result = [for (final r in own) main.indexOf(r)];
    final numbers = [for (var k = 0; k < 5; k++) <String>{}];
    for (var i = 0; i < hits.length; i++) {
      if (result[i] >= 0) numbers[result[i]].add(hits[i].digits);
    }

    // A large pocket (e.g. land between canal banks) joins the Mauza whose
    // numbers it repeats least.
    final pockets = <int, List<int>>{};
    for (var i = 0; i < hits.length; i++) {
      if (result[i] < 0 && own[i] != 0) (pockets[own[i]] ??= []).add(i);
    }
    for (final members in pockets.values) {
      if (members.length < 20) continue;
      var best = 0, bestOverlap = 1 << 30;
      for (var k = 0; k < 5; k++) {
        final overlap =
            members.where((i) => numbers[k].contains(hits[i].digits)).length;
        if (overlap < bestOverlap) {
          best = k;
          bestOverlap = overlap;
        }
      }
      for (final i in members) {
        result[i] = best;
      }
    }

    // Labels on a boundary or in tiny pockets follow their nearest neighbour.
    final done = [
      for (var i = 0; i < hits.length; i++)
        if (result[i] >= 0) i,
    ];
    for (var i = 0; i < hits.length; i++) {
      if (result[i] >= 0) continue;
      var bestD = double.infinity;
      for (final j in done) {
        final dx = (hits[i].cx - hits[j].cx) * kx;
        final dy = (hits[i].cy - hits[j].cy) * ky;
        if (dx * dx + dy * dy < bestD) {
          bestD = dx * dx + dy * dy;
          result[i] = result[j];
        }
      }
    }
    return result;
  }

  static void _flood(
    int start,
    int w,
    int h,
    bool Function(int) open,
    void Function(int) mark,
  ) {
    if (!open(start)) return;
    mark(start);
    final stack = <int>[start];
    void visit(int d) {
      if (!open(d)) return;
      mark(d);
      stack.add(d);
    }

    while (stack.isNotEmpty) {
      final c = stack.removeLast();
      final x = c % w;
      if (x > 0) visit(c - 1);
      if (x < w - 1) visit(c + 1);
      if (c >= w) visit(c - w);
      if (c < w * (h - 1)) visit(c + w);
    }
  }

  /// Grows set cells by [times] four-neighbour steps.
  static Uint8List _dilate(Uint8List source, int w, int h, int times) {
    var current = Uint8List.fromList(source);
    for (var t = 0; t < times; t++) {
      final next = Uint8List.fromList(current);
      for (var c = 0; c < w * h; c++) {
        if (current[c] == 0) continue;
        final x = c % w;
        if (x > 0) next[c - 1] = 1;
        if (x < w - 1) next[c + 1] = 1;
        if (c >= w) next[c - w] = 1;
        if (c < w * (h - 1)) next[c + w] = 1;
      }
      current = next;
    }
    return current;
  }
}
