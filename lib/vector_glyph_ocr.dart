import 'dart:math' as math;
import 'dart:typed_data';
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

    // 1. Collect small stroke polylines that look like digit strokes (0.5m..7m)
    final strokes = <_StrokeBox>[];
    final mPerDegLat = 111320.0;
    final midLat = ((ds.minY + ds.maxY) * 0.5).clamp(-85.0, 85.0);
    final mPerDegLon =
        ds.isLocal ? 1.0 : (mPerDegLat * math.cos(midLat * math.pi / 180.0));
    final yScale = ds.isLocal ? 1.0 : mPerDegLat;

    for (var i = 0; i < lineCount; i++) {
      final bIdx = i * 4;
      if (bIdx + 3 >= ds.lineBounds.length) break;
      final minX = ds.lineBounds[bIdx];
      final minY = ds.lineBounds[bIdx + 1];
      final maxX = ds.lineBounds[bIdx + 2];
      final maxY = ds.lineBounds[bIdx + 3];

      final wM = (maxX - minX) * mPerDegLon;
      final hM = (maxY - minY) * yScale;
      // Plot boundary lines are huge (>6m); text/digit strokes are 0.35m..6.5m
      if (hM < 0.35 || hM > 6.5 || wM > 6.5) continue;
      if (wM < 0.05 && hM < 0.45) continue;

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

    // 2. Group overlapping/touching strokes into individual digit glyphs
    final glyphs = <_GlyphBox>[];
    for (final st in strokes) {
      _GlyphBox? merged;
      for (final g in glyphs) {
        final padX = math.max(st.wM, g.wM) * 0.22 / mPerDegLon;
        final padY = math.max(st.hM, g.hM) * 0.22 / yScale;
        if (st.minX <= g.maxX + padX &&
            st.maxX >= g.minX - padX &&
            st.minY <= g.maxY + padY &&
            st.maxY >= g.minY - padY) {
          g.add(st, mPerDegLon, yScale);
          merged = g;
          break;
        }
      }
      if (merged == null) {
        glyphs.add(_GlyphBox.fromStroke(st));
      }
    }

    // 3. Group horizontal adjacent glyphs on the same baseline into multi-digit Khesra numbers
    glyphs.sort((a, b) => a.minX.compareTo(b.minX));
    final used = Uint8List(glyphs.length);
    final results = <VectorGlyphDigitResult>[];

    for (var i = 0; i < glyphs.length; i++) {
      if (used[i] != 0) continue;
      final row = <_GlyphBox>[glyphs[i]];
      used[i] = 1;

      var added = true;
      while (added) {
        added = false;
        final tail = row.last;
        final maxGapX = (tail.hM * 2.35) / mPerDegLon;
        final maxDiffY = (tail.hM * 0.65) / yScale;
        for (var j = i + 1; j < glyphs.length; j++) {
          if (used[j] != 0) continue;
          final cand = glyphs[j];
          if (cand.minX - tail.maxX > maxGapX) break;
          if (cand.minX < tail.minX) continue;
          if ((cand.midY - tail.midY).abs() <= maxDiffY &&
              cand.hM >= tail.hM * 0.55 &&
              cand.hM <= tail.hM * 1.65) {
            row.add(cand);
            used[j] = 1;
            added = true;
            break;
          }
        }
      }

      if (row.length > 6) continue;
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
        (pts.first.dx - pts.last.dx).abs() < (g.maxX - g.minX) * 0.22 &&
        (pts.first.dy - pts.last.dy).abs() < (g.maxY - g.minY) * 0.22;

    if (closed && g.strokes.length == 1 && aspect >= 0.45 && aspect <= 0.95) {
      return '0';
    }

    // Normalized stroke geometry for Devanagari & Arabic digits
    var topHits = 0;
    var midHits = 0;
    var botHits = 0;
    var leftHits = 0;
    var rightHits = 0;
    final dxSpan = math.max(1e-12, g.maxX - g.minX);
    final dySpan = math.max(1e-12, g.maxY - g.minY);
    for (final p in pts) {
      final nx = (p.dx - g.minX) / dxSpan;
      final ny = (p.dy - g.minY) / dySpan;
      if (ny > 0.72) topHits++;
      if (ny >= 0.35 && ny <= 0.65) midHits++;
      if (ny < 0.28) botHits++;
      if (nx < 0.35) leftHits++;
      if (nx > 0.65) rightHits++;
    }

    // Count direction reversals (bends) along stroke path
    var bends = 0;
    for (var k = 2; k < n; k++) {
      final dx1 = pts[k - 1].dx - pts[k - 2].dx;
      final dy1 = pts[k - 1].dy - pts[k - 2].dy;
      final dx2 = pts[k].dx - pts[k - 1].dx;
      final dy2 = pts[k].dy - pts[k - 1].dy;
      if ((dx1 * dx2 + dy1 * dy2) < 0) bends++;
    }
    // Devanagari ८ is a diagonal/curved single stroke with low bend count and narrow-medium width
    if (!closed && bends <= 2 && aspect >= 0.32 && aspect <= 0.78 && midHits >= topHits) {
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
