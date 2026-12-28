import 'dart:math' as math;
import 'dart:ui';

import 'package:latlong2/latlong.dart';

import 'vector_engine.dart';

class VectorGlyphDigitResult {
  const VectorGlyphDigitResult({
    required this.digits,
    required this.latLng,
  });

  final String digits;
  final LatLng latLng;
}

class VectorGlyphOcr {
  VectorGlyphOcr._();

  static List<VectorGlyphDigitResult> extractFromCompactDataset(
    CompactVectorDataset ds, {
    LatLng? Function(Offset local)? localToLatLng,
  }) {
    final lod = ds.lod0;
    final lineCount = lod.lineCount;
    if (lineCount == 0) return const [];

    final mPerDegLat = 111320.0;
    final midLat = ((ds.minY + ds.maxY) * 0.5).clamp(-85.0, 85.0);
    // In local Feet CAD maps (span > 2000 units), convert ft -> m (0.3048)
    final span = math.max(ds.maxX - ds.minX, ds.maxY - ds.minY);
    final localToMeters = (ds.isLocal && span > 2000.0) ? 0.3048 : 1.0;
    final mPerDegLon = ds.isLocal
        ? localToMeters
        : (mPerDegLat * math.cos(midLat * math.pi / 180.0));
    final yScale = ds.isLocal ? localToMeters : mPerDegLat;

    // 1. Collect small stroke polylines (0.25m..14.0m / ~0.8ft..45ft)
    final strokes = <_StrokeBox>[];
    for (var i = 0; i < lineCount; i++) {
      final bIdx = i * 4;
      if (bIdx + 3 >= ds.lineBounds.length) break;
      final minX = ds.lineBounds[bIdx];
      final minY = ds.lineBounds[bIdx + 1];
      final maxX = ds.lineBounds[bIdx + 2];
      final maxY = ds.lineBounds[bIdx + 3];

      final wM = (maxX - minX) * mPerDegLon;
      final hM = (maxY - minY) * yScale;
      if (hM < 0.25 || hM > 14.0 || wM > 14.0) continue;
      if (wM < 0.04 && hM < 0.40) continue;

      final s = lod.lineStarts[i];
      final e = lod.lineStarts[i + 1];
      if (e - s < 2) continue;

      final pts = <Offset>[];
      for (var v = s; v < e; v++) {
        pts.add(Offset(lod.vertices[v * 2], lod.vertices[v * 2 + 1]));
      }
      strokes.add(_StrokeBox(
        minX: minX,
        minY: minY,
        maxX: maxX,
        maxY: maxY,
        wM: wM,
        hM: hM,
        pts: pts,
      ));
    }

    if (strokes.isEmpty) return const [];

    // 2. Bucket strokes into 2D spatial grid (~12m cells) for ultra-fast merging
    final cellX = 12.0 / mPerDegLon;
    final cellY = 12.0 / yScale;
    final grid = <int, List<_GlyphBox>>{};

    int cellKey(double x, double y) {
      final gx = (x / cellX).floor();
      final gy = (y / cellY).floor();
      return (gx * 73856093) ^ (gy * 19349663);
    }

    final glyphs = <_GlyphBox>[];
    for (final st in strokes) {
      final gx0 = ((st.minX - cellX * 0.3) / cellX).floor();
      final gx1 = ((st.maxX + cellX * 0.3) / cellX).floor();
      final gy0 = ((st.minY - cellY * 0.3) / cellY).floor();
      final gy1 = ((st.maxY + cellY * 0.3) / cellY).floor();

      _GlyphBox? merged;
      for (var gx = gx0; gx <= gx1 && merged == null; gx++) {
        for (var gy = gy0; gy <= gy1; gy++) {
          final bucket = grid[(gx * 73856093) ^ (gy * 19349663)];
          if (bucket == null) continue;
          for (final g in bucket) {
            final padX = math.max(st.wM, g.wM) * 0.28 / mPerDegLon;
            final padY = math.max(st.hM, g.hM) * 0.28 / yScale;
            if (st.minX <= g.maxX + padX &&
                st.maxX >= g.minX - padX &&
                st.minY <= g.maxY + padY &&
                st.maxY >= g.minY - padY) {
              g.add(st, mPerDegLon, yScale);
              merged = g;
              break;
            }
          }
        }
      }
      if (merged == null) {
        final ng = _GlyphBox.fromStroke(st);
        glyphs.add(ng);
        grid.putIfAbsent(cellKey(ng.midX, ng.midY), () => []).add(ng);
      }
    }

    // 3. Index glyphs into 2D grid & chain horizontal multi-digit Khesra numbers
    final gGrid = <int, List<_GlyphBox>>{};
    for (final g in glyphs) {
      gGrid.putIfAbsent(cellKey(g.midX, g.midY), () => []).add(g);
    }

    // Sort left-to-right so every Khesra starts from its leftmost digit
    glyphs.sort((a, b) => a.minX.compareTo(b.minX));
    final results = <VectorGlyphDigitResult>[];

    for (final head in glyphs) {
      if (head.visited) continue;
      head.visited = true;
      final row = <_GlyphBox>[head];

      while (row.length < 6) {
        final tail = row.last;
        final maxGapX = (tail.hM * 2.2) / mPerDegLon;
        final maxDiffY = (tail.hM * 0.65) / yScale;

        _GlyphBox? bestNext;
        var bestDx = double.infinity;

        final gx0 = ((tail.minX) / cellX).floor();
        final gx1 = ((tail.maxX + maxGapX) / cellX).floor();
        final gy0 = ((tail.minY - maxDiffY) / cellY).floor();
        final gy1 = ((tail.maxY + maxDiffY) / cellY).floor();

        for (var gx = gx0; gx <= gx1; gx++) {
          for (var gy = gy0; gy <= gy1; gy++) {
            final bucket = gGrid[(gx * 73856093) ^ (gy * 19349663)];
            if (bucket == null) continue;
            for (final cand in bucket) {
              if (cand.visited) continue;
              final dx = cand.minX - tail.maxX;
              if (dx < -(tail.wM * 0.25) / mPerDegLon || dx > maxGapX) continue;
              if ((cand.midY - tail.midY).abs() > maxDiffY) continue;
              if (cand.hM < tail.hM * 0.50 || cand.hM > tail.hM * 1.85) continue;
              if (dx < bestDx) {
                bestDx = dx;
                bestNext = cand;
              }
            }
          }
        }

        if (bestNext == null) break;
        bestNext.visited = true;
        row.add(bestNext);
      }

      final sb = StringBuffer();
      for (final g in row) {
        sb.write(_classifyDigit(g));
      }
      final digits = sb.toString();
      if (digits.isEmpty) continue;

      final cx = (row.first.minX + row.last.maxX) * 0.5;
      final cy = (row.first.minY + row.last.maxY) * 0.5;
      final LatLng? ll = ds.isLocal
          ? (localToLatLng != null ? localToLatLng(Offset(cx, cy)) : null)
          : ((cy.abs() <= 90 && cx.abs() <= 180) ? LatLng(cy, cx) : null);
      if (ll != null) {
        results.add(VectorGlyphDigitResult(digits: digits, latLng: ll));
      }
    }
    return results;
  }

  static String _classifyDigit(_GlyphBox g) {
    final aspect = g.hM > 0 ? (g.wM / g.hM) : 0.5;
    if (aspect < 0.28) return '1';

    final pts = g.allPoints;
    final n = pts.length;
    final closed = n >= 4 &&
        (pts.first.dx - pts.last.dx).abs() < (g.maxX - g.minX) * 0.24 &&
        (pts.first.dy - pts.last.dy).abs() < (g.maxY - g.minY) * 0.24;

    if (closed && g.strokes.length == 1 && aspect >= 0.45 && aspect <= 0.98) {
      return '0';
    }

    var topHits = 0;
    var midHits = 0;
    var botHits = 0;
    var leftHits = 0;
    var rightHits = 0;
    var bends = 0;
    final dxSpan = math.max(1e-12, g.maxX - g.minX);
    final dySpan = math.max(1e-12, g.maxY - g.minY);
    for (var k = 0; k < n; k++) {
      final p = pts[k];
      final nx = (p.dx - g.minX) / dxSpan;
      final ny = (p.dy - g.minY) / dySpan;
      if (ny > 0.72) topHits++;
      if (ny >= 0.35 && ny <= 0.65) midHits++;
      if (ny < 0.28) botHits++;
      if (nx < 0.35) leftHits++;
      if (nx > 0.65) rightHits++;
      if (k >= 2) {
        final dx1 = pts[k - 1].dx - pts[k - 2].dx;
        final dy1 = pts[k - 1].dy - pts[k - 2].dy;
        final dx2 = p.dx - pts[k - 1].dx;
        final dy2 = p.dy - pts[k - 1].dy;
        if ((dx1 * dx2 + dy1 * dy2) < 0) bends++;
      }
    }

    if (!closed && bends <= 2 && aspect >= 0.30 && aspect <= 0.78 && midHits >= topHits) {
      return '8';
    }
    if (closed && midHits > n * 0.28) return '8';
    if (closed && topHits > botHits) return '9';
    if (closed && botHits >= topHits) return '6';
    if (topHits > n * 0.34 && rightHits > leftHits && botHits < n * 0.25) {
      return '7';
    }
    if (leftHits > rightHits * 1.25 && midHits > n * 0.24) return '4';
    if (rightHits >= leftHits && topHits > n * 0.22 && botHits > n * 0.20) {
      return (bends >= 4 || midHits > n * 0.28) ? '3' : '2';
    }
    if (leftHits >= rightHits && topHits > n * 0.20 && botHits > n * 0.20) {
      return bends >= 4 ? '6' : '5';
    }
    return '0';
  }
}

class _StrokeBox {
  const _StrokeBox({
    required this.minX,
    required this.minY,
    required this.maxX,
    required this.maxY,
    required this.wM,
    required this.hM,
    required this.pts,
  });

  final double minX, minY, maxX, maxY, wM, hM;
  final List<Offset> pts;
}

class _GlyphBox {
  _GlyphBox({
    required this.minX,
    required this.minY,
    required this.maxX,
    required this.maxY,
    required this.wM,
    required this.hM,
    required this.strokes,
  });

  factory _GlyphBox.fromStroke(_StrokeBox s) => _GlyphBox(
        minX: s.minX,
        minY: s.minY,
        maxX: s.maxX,
        maxY: s.maxY,
        wM: s.wM,
        hM: s.hM,
        strokes: [s],
      );

  double minX, minY, maxX, maxY, wM, hM;
  final List<_StrokeBox> strokes;
  bool visited = false;

  double get midX => (minX + maxX) * 0.5;
  double get midY => (minY + maxY) * 0.5;

  List<Offset> get allPoints => [for (final s in strokes) ...s.pts];

  void add(_StrokeBox s, double mPerDegLon, double yScale) {
    if (s.minX < minX) minX = s.minX;
    if (s.minY < minY) minY = s.minY;
    if (s.maxX > maxX) maxX = s.maxX;
    if (s.maxY > maxY) maxY = s.maxY;
    wM = (maxX - minX) * mPerDegLon;
    hM = (maxY - minY) * yScale;
    strokes.add(s);
  }
}
