import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:latlong2/latlong.dart';

import 'vector_engine.dart';

class VectorGlyphDigitResult {
  const VectorGlyphDigitResult({
    required this.digits,
    required this.latLng,
    this.rawDigits,
    this.confidence = 1.0,
    this.angleRad = 0.0,
    this.boundsMinX = 0.0,
    this.boundsMinY = 0.0,
    this.boundsMaxX = 0.0,
    this.boundsMaxY = 0.0,
  });

  final String digits;
  final LatLng latLng;
  final String? rawDigits;
  final double confidence;
  final double angleRad;
  final double boundsMinX;
  final double boundsMinY;
  final double boundsMaxX;
  final double boundsMaxY;
}

class VectorGlyphLocalHit {
  const VectorGlyphLocalHit({
    required this.digits,
    required this.rawDigits,
    required this.cx,
    required this.cy,
    required this.confidence,
    required this.angleRad,
    required this.minX,
    required this.minY,
    required this.maxX,
    required this.maxY,
  });

  final String digits;
  final String rawDigits;
  final double cx;
  final double cy;
  final double confidence;
  final double angleRad;
  final double minX;
  final double minY;
  final double maxX;
  final double maxY;
}

class _CachedOcrResult {
  const _CachedOcrResult({
    required this.scaleKey,
    required this.fingerprint,
    required this.hits,
  });

  final double scaleKey;
  final int fingerprint;
  final List<VectorGlyphLocalHit> hits;
}

class _OcrWorkerInput {
  const _OcrWorkerInput({
    required this.vertices,
    required this.lineStarts,
    required this.lineBounds,
    required this.styleIds,
    required this.minX,
    required this.minY,
    required this.maxX,
    required this.maxY,
    required this.isLocal,
    required this.metersPerLocalUnit,
  });

  final Float64List vertices;
  final Int32List lineStarts;
  final Float64List lineBounds;
  final Uint16List styleIds;
  final double minX;
  final double minY;
  final double maxX;
  final double maxY;
  final bool isLocal;
  final double? metersPerLocalUnit;
}

class VectorGlyphOcr {
  VectorGlyphOcr._();

  static final Expando<_CachedOcrResult> _cache = Expando<_CachedOcrResult>();

  static List<VectorGlyphDigitResult> extractFromCompactDataset(
    CompactVectorDataset ds, {
    LatLng? Function(Offset local)? localToLatLng,
    double? metersPerLocalUnit,
  }) {
    final localHits = extractLocalHitsFromDataset(
      ds,
      metersPerLocalUnit: metersPerLocalUnit,
    );
    return mapLocalHitsToResults(
      ds,
      localHits,
      localToLatLng: localToLatLng,
    );
  }

  static Future<List<VectorGlyphLocalHit>> extractLocalHitsAsync(
    CompactVectorDataset ds, {
    double? metersPerLocalUnit,
  }) async {
    if (ds.lod0.lineCount == 0) return const [];
    final scaleKey = _effectiveScaleKey(ds, metersPerLocalUnit);
    final fingerprint = _datasetFingerprint(ds);
    final cached = _cache[ds];
    if (cached != null &&
        cached.fingerprint == fingerprint &&
        (cached.scaleKey - scaleKey).abs() < 1e-9) {
      return cached.hits;
    }

    final input = _OcrWorkerInput(
      vertices: ds.lod0.vertices,
      lineStarts: ds.lod0.lineStarts,
      lineBounds: ds.lineBounds,
      styleIds: ds.styleIds,
      minX: ds.minX,
      minY: ds.minY,
      maxX: ds.maxX,
      maxY: ds.maxY,
      isLocal: ds.isLocal,
      metersPerLocalUnit: metersPerLocalUnit,
    );
    final hits = await Isolate.run(() => _extractLocalHitsWorker(input));

    // Do not cache results if mutable source buffers changed during OCR.
    if (_datasetFingerprint(ds) == fingerprint) {
      _cache[ds] = _CachedOcrResult(
        scaleKey: scaleKey,
        fingerprint: fingerprint,
        hits: hits,
      );
    }
    return hits;
  }

  static List<VectorGlyphLocalHit> extractLocalHitsFromDataset(
    CompactVectorDataset ds, {
    double? metersPerLocalUnit,
  }) {
    if (ds.lod0.lineCount == 0) return const [];
    final scaleKey = _effectiveScaleKey(ds, metersPerLocalUnit);
    final fingerprint = _datasetFingerprint(ds);
    final cached = _cache[ds];
    if (cached != null &&
        cached.fingerprint == fingerprint &&
        (cached.scaleKey - scaleKey).abs() < 1e-9) {
      return cached.hits;
    }
    final hits = _extractLocalHitsWorker(_OcrWorkerInput(
      vertices: ds.lod0.vertices,
      lineStarts: ds.lod0.lineStarts,
      lineBounds: ds.lineBounds,
      styleIds: ds.styleIds,
      minX: ds.minX,
      minY: ds.minY,
      maxX: ds.maxX,
      maxY: ds.maxY,
      isLocal: ds.isLocal,
      metersPerLocalUnit: metersPerLocalUnit,
    ));
    // Synchronous extraction cannot be interleaved by another Dart task.
    _cache[ds] = _CachedOcrResult(
      scaleKey: scaleKey,
      fingerprint: fingerprint,
      hits: hits,
    );
    return hits;
  }

  @visibleForTesting
  static String classifyOutlineForTesting(List<List<double>> loops) {
    final verts = <double>[];
    _GlyphBox? glyph;
    for (final loop in loops) {
      final xs = [for (var i = 0; i < loop.length; i += 2) loop[i]]..sort();
      final ys = [for (var i = 1; i < loop.length; i += 2) loop[i]]..sort();
      final stroke = _StrokeBox(
          startV: verts.length ~/ 2,
          endV: verts.length ~/ 2 + xs.length,
          minX: xs.first,
          minY: ys.first,
          maxX: xs.last,
          maxY: ys.last,
          wM: xs.last - xs.first,
          hM: ys.last - ys.first,
          styleId: 0);
      verts.addAll(loop);
      if (glyph == null) {
        glyph = _GlyphBox.fromStroke(stroke);
      } else {
        glyph.add(stroke, 1, 1);
      }
    }
    return _DigitClassifier.classify(glyph!, Float64List.fromList(verts),
            ux: 1, uy: 0, mPerDegLon: 1, yScale: 1)
        .ascii;
  }

  @visibleForTesting
  static int fingerprintForTesting(CompactVectorDataset ds) =>
      _datasetFingerprint(ds);

  @visibleForTesting
  static int? cachedFingerprintForTesting(CompactVectorDataset ds) =>
      _cache[ds]?.fingerprint;

  static List<VectorGlyphDigitResult> mapLocalHitsToResults(
    CompactVectorDataset ds,
    List<VectorGlyphLocalHit> hits, {
    LatLng? Function(Offset local)? localToLatLng,
  }) {
    if (hits.isEmpty) return const [];
    final results = <VectorGlyphDigitResult>[];
    for (final h in hits) {
      final LatLng? ll = ds.isLocal
          ? (localToLatLng != null ? localToLatLng(Offset(h.cx, h.cy)) : null)
          : ((h.cy.abs() <= 90 && h.cx.abs() <= 180)
              ? LatLng(h.cy, h.cx)
              : null);
      if (ll != null) {
        results.add(VectorGlyphDigitResult(
          digits: h.digits,
          rawDigits: h.rawDigits,
          latLng: ll,
          confidence: h.confidence,
          angleRad: h.angleRad,
          boundsMinX: h.minX,
          boundsMinY: h.minY,
          boundsMaxX: h.maxX,
          boundsMaxY: h.maxY,
        ));
      }
    }
    return results;
  }

  /// Content fingerprint of every typed buffer consumed by the OCR worker.
  static int _datasetFingerprint(CompactVectorDataset ds) {
    const mask = 0x7fffffffffffffff;
    var hash = 0x4f1bbcdc1234567;

    void addInt(int value) {
      hash = ((hash ^ (value & mask)) * 0x100000001b3) & mask;
    }

    void addDouble(double value) => addInt(value.hashCode);

    addInt(ds.isLocal ? 1 : 0);
    addInt(ds.coordSystem.hashCode);
    addDouble(ds.minX);
    addDouble(ds.minY);
    addDouble(ds.maxX);
    addDouble(ds.maxY);

    addInt(ds.lod0.vertices.length);
    for (final value in ds.lod0.vertices) {
      addDouble(value);
    }

    addInt(ds.lod0.lineStarts.length);
    for (final value in ds.lod0.lineStarts) {
      addInt(value);
    }

    addInt(ds.lineBounds.length);
    for (final value in ds.lineBounds) {
      addDouble(value);
    }

    addInt(ds.styleIds.length);
    for (final value in ds.styleIds) {
      addInt(value);
    }
    return hash;
  }

  static double _effectiveScaleKey(
    CompactVectorDataset ds,
    double? metersPerLocalUnit,
  ) {
    if (!ds.isLocal) return -1.0;
    if (metersPerLocalUnit != null && metersPerLocalUnit > 0) {
      return metersPerLocalUnit;
    }
    return 0.0;
  }
}

double _inferLocalUnitToMeters(_OcrWorkerInput input, double span) {
  final lineCount =
      input.lineStarts.length > 1 ? input.lineStarts.length - 1 : 0;
  final samples = <double>[];
  final step = math.max(1, lineCount ~/ 8000);
  for (var i = 0; i < lineCount && samples.length < 2400; i += step) {
    final s = input.lineStarts[i];
    final e = input.lineStarts[i + 1];
    if (e - s < 2 || e - s > 96) continue;
    final bIdx = i * 4;
    if (bIdx + 3 >= input.lineBounds.length) break;
    final bw = input.lineBounds[bIdx + 2] - input.lineBounds[bIdx];
    final bh = input.lineBounds[bIdx + 3] - input.lineBounds[bIdx + 1];
    final dim = math.max(bw, bh);
    if (dim.isFinite && dim >= 0.05 && dim <= 5000.0) {
      samples.add(dim);
    }
  }
  if (samples.isNotEmpty) {
    samples.sort();
    final q35 = samples[(samples.length * 0.35).floor()];
    if (span > 50000.0 && q35 >= 250.0) return 0.001;
    if (span > 1000.0 && q35 >= 4.5 && q35 <= 60.0) return 0.3048;
  }
  return span > 2000.0 ? 0.3048 : 1.0;
}

List<VectorGlyphLocalHit> _extractLocalHitsWorker(_OcrWorkerInput input) {
  final verts = input.vertices;
  final starts = input.lineStarts;
  final bounds = input.lineBounds;
  final styleIds = input.styleIds;
  final lineCount = starts.length > 1 ? starts.length - 1 : 0;
  if (lineCount == 0) return const [];

  const mPerDegLat = 111320.0;
  final midLat = ((input.minY + input.maxY) * 0.5).clamp(-85.0, 85.0);
  final span = math.max(input.maxX - input.minX, input.maxY - input.minY);

  final double localToMeters;
  if (!input.isLocal) {
    localToMeters = 1.0;
  } else if (input.metersPerLocalUnit != null &&
      input.metersPerLocalUnit! > 0 &&
      (input.metersPerLocalUnit! - 1.0).abs() > 1e-6) {
    localToMeters = input.metersPerLocalUnit!;
  } else {
    localToMeters = _inferLocalUnitToMeters(input, span);
  }

  final mPerDegLon = input.isLocal
      ? localToMeters
      : (mPerDegLat * math.cos(midLat * math.pi / 180.0).abs().clamp(0.1, 1.0));
  final yScale = input.isLocal ? localToMeters : mPerDegLat;

  // 1. Collect stroke polylines (including outlined double-wall digit contours).
  final strokes = <_StrokeBox>[];
  for (var i = 0; i < lineCount; i++) {
    final bIdx = i * 4;
    if (bIdx + 3 >= bounds.length) break;
    final minX = bounds[bIdx];
    final minY = bounds[bIdx + 1];
    final maxX = bounds[bIdx + 2];
    final maxY = bounds[bIdx + 3];
    if (!minX.isFinite || !minY.isFinite || !maxX.isFinite || !maxY.isFinite) {
      continue;
    }

    final wM = (maxX - minX) * mPerDegLon;
    final hM = (maxY - minY) * yScale;
    final maxDimM = math.max(wM, hM);
    if (maxDimM < 0.06 || wM > 22.0 || hM > 22.0) continue;

    final s = starts[i];
    final e = starts[i + 1];
    if (e - s < 2 || e - s > 320) continue;

    var pathLenM = 0.0;
    var px = verts[s * 2];
    var py = verts[s * 2 + 1];
    for (var v = s + 1; v < e; v++) {
      final nx = verts[v * 2];
      final ny = verts[v * 2 + 1];
      final dx = (nx - px) * mPerDegLon;
      final dy = (ny - py) * yScale;
      pathLenM += math.sqrt(dx * dx + dy * dy);
      if (pathLenM > 75.0) break;
      px = nx;
      py = ny;
    }
    if (pathLenM > 75.0 || pathLenM < 0.06) continue;

    final sid = i < styleIds.length ? styleIds[i] : 0;
    strokes.add(_StrokeBox(
      startV: s,
      endV: e,
      minX: minX,
      minY: minY,
      maxX: maxX,
      maxY: maxY,
      wM: wM,
      hM: hM,
      styleId: sid,
    ));
  }

  if (strokes.isEmpty) return const [];

  strokes.sort((a, b) => (b.wM + b.hM).compareTo(a.wM + a.hM));

  // 2. Merge outer + inner contours & strokes belonging to the same digit.
  const cellMeters = 20.0;
  final cellX = cellMeters / mPerDegLon;
  final cellY = cellMeters / yScale;
  final grid = <int, List<_GlyphBox>>{};

  int cellKey(int gx, int gy) => Object.hash(gx, gy);

  final rawGlyphs = <_GlyphBox>[];
  for (final st in strokes) {
    final gx0 = ((st.minX - cellX * 0.5) / cellX).floor();
    final gx1 = ((st.maxX + cellX * 0.5) / cellX).floor();
    final gy0 = ((st.minY - cellY * 0.5) / cellY).floor();
    final gy1 = ((st.maxY + cellY * 0.5) / cellY).floor();

    _GlyphBox? merged;
    for (var gx = gx0; gx <= gx1 && merged == null; gx++) {
      for (var gy = gy0; gy <= gy1; gy++) {
        final bucket = grid[cellKey(gx, gy)];
        if (bucket == null) continue;
        for (final g in bucket) {
          if (g.styleId != st.styleId) continue;
          final refSize = math.max(0.25, math.max(g.maxDimM, st.maxDimM));
          final gapXM = math.max(
            0.0,
            math.max(st.minX - g.maxX, g.minX - st.maxX) * mPerDegLon,
          );
          final gapYM = math.max(
            0.0,
            math.max(st.minY - g.maxY, g.minY - st.maxY) * yScale,
          );
          if (gapXM > refSize * 0.08 || gapYM > refSize * 0.08) continue;

          final combW =
              (math.max(g.maxX, st.maxX) - math.min(g.minX, st.minX)) *
                  mPerDegLon;
          final combH =
              (math.max(g.maxY, st.maxY) - math.min(g.minY, st.minY)) * yScale;
          final combMax = math.max(combW, combH);
          if (combMax > 18.0 || combMax > refSize * 1.30) continue;

          g.add(st, mPerDegLon, yScale);
          merged = g;
          break;
        }
      }
    }
    if (merged == null) {
      final ng = _GlyphBox.fromStroke(st);
      rawGlyphs.add(ng);
      final k = cellKey((ng.midX / cellX).floor(), (ng.midY / cellY).floor());
      (grid[k] ??= []).add(ng);
    }
  }

  // Estimate dominant digit size so oversized symbols/trees & tiny dust are filtered.
  final sizeSamples = <double>[];
  for (final g in rawGlyphs) {
    if (g.maxDimM >= 0.4 && g.maxDimM <= 14.0 && g.strokes.length <= 12) {
      sizeSamples.add(g.maxDimM);
    }
  }
  double? medDigitSize;
  if (sizeSamples.length >= 20) {
    sizeSamples.sort();
    medDigitSize = sizeSamples[sizeSamples.length ~/ 2];
  }

  final glyphs = <_GlyphBox>[];
  for (final g in rawGlyphs) {
    if (g.maxDimM < 0.20 || g.wM > 16.0 || g.hM > 16.0) continue;
    if (medDigitSize != null &&
        (g.maxDimM < medDigitSize * 0.16 || g.maxDimM > medDigitSize * 3.60)) {
      continue;
    }
    final minDim = math.min(g.wM, g.hM);
    final maxDim = math.max(g.wM, g.hM);
    if (g.strokes.length == 1 &&
        (g.strokes[0].endV - g.strokes[0].startV) == 2) {
      if (minDim / math.max(1e-6, maxDim) >= 0.34) continue;
    }
    glyphs.add(g);
  }
  if (glyphs.isEmpty) return const [];

  // 3. Index glyphs into 2D grid & perform Multi-Angle Collinear + PCA chaining.
  final gGrid = <int, List<_GlyphBox>>{};
  for (final g in glyphs) {
    final k = cellKey((g.midX / cellX).floor(), (g.midY / cellY).floor());
    (gGrid[k] ??= []).add(g);
  }

  glyphs.sort((a, b) => a.minX.compareTo(b.minX));
  final results = <VectorGlyphLocalHit>[];

  List<_GlyphBox> findCandidatesNear(_GlyphBox g, double radiusM) {
    final rx = radiusM / mPerDegLon;
    final ry = radiusM / yScale;
    final gx0 = ((g.midX - rx) / cellX).floor();
    final gx1 = ((g.midX + rx) / cellX).floor();
    final gy0 = ((g.midY - ry) / cellY).floor();
    final gy1 = ((g.midY + ry) / cellY).floor();
    final out = <_GlyphBox>[];
    for (var gx = gx0; gx <= gx1; gx++) {
      for (var gy = gy0; gy <= gy1; gy++) {
        final bucket = gGrid[cellKey(gx, gy)];
        if (bucket == null) continue;
        for (final cand in bucket) {
          if (cand.visited || identical(cand, g)) continue;
          if (cand.styleId != g.styleId) continue;
          final sizeRatio = cand.maxDimM / math.max(1e-6, g.maxDimM);
          if (sizeRatio < 0.35 || sizeRatio > 2.45) continue;
          out.add(cand);
        }
      }
    }
    return out;
  }

  double boxEdgeGapAlong(
    _GlyphBox a,
    _GlyphBox b,
    double vx,
    double vy,
  ) {
    final centerDist =
        (b.midX - a.midX) * mPerDegLon * vx + (b.midY - a.midY) * yScale * vy;
    final halfA = 0.5 * ((a.wM * vx).abs() + (a.hM * vy).abs());
    final halfB = 0.5 * ((b.wM * vx).abs() + (b.hM * vy).abs());
    return centerDist - halfA - halfB;
  }

  for (final head in glyphs) {
    if (head.visited) continue;
    head.visited = true;
    final chain = <_GlyphBox>[head];

    final seedRadius = head.maxDimM * 2.15;
    _GlyphBox? firstPartner;
    var bestPartnerGap = double.infinity;
    for (final cand in findCandidatesNear(head, seedRadius)) {
      final dxM = (cand.midX - head.midX) * mPerDegLon;
      final dyM = (cand.midY - head.midY) * yScale;
      final d = math.sqrt(dxM * dxM + dyM * dyM);
      if (d < 1e-6) continue;
      final avgS = (head.maxDimM + cand.maxDimM) * 0.5;
      final gap = boxEdgeGapAlong(head, cand, dxM / d, dyM / d);
      if (gap < -avgS * 0.35 || gap > avgS * 1.65) continue;
      if (d < avgS * 0.20 || d > avgS * 2.40) continue;
      if (gap < bestPartnerGap) {
        bestPartnerGap = gap;
        firstPartner = cand;
      }
    }

    var ux = 1.0;
    var uy = 0.0;
    if (firstPartner != null) {
      firstPartner.visited = true;
      chain.add(firstPartner);
      final dxM = (firstPartner.midX - head.midX) * mPerDegLon;
      final dyM = (firstPartner.midY - head.midY) * yScale;
      final len = math.sqrt(dxM * dxM + dyM * dyM);
      if (len > 1e-9) {
        ux = dxM / len;
        uy = dyM / len;
      }

      for (final dir in const [1.0, -1.0]) {
        while (chain.length < 7) {
          final anchor = dir > 0 ? chain.last : chain.first;
          final vx = ux * dir;
          final vy = uy * dir;
          _GlyphBox? bestNext;
          var bestScore = double.infinity;

          for (final cand
              in findCandidatesNear(anchor, anchor.maxDimM * 2.15)) {
            final avgS = (anchor.maxDimM + cand.maxDimM) * 0.5;
            final dxM = (cand.midX - anchor.midX) * mPerDegLon;
            final dyM = (cand.midY - anchor.midY) * yScale;
            final proj = dxM * vx + dyM * vy;
            final perp = (dxM * vy - dyM * vx).abs();
            final gap = boxEdgeGapAlong(anchor, cand, vx, vy);
            if (proj < avgS * 0.20 || proj > avgS * 2.40) continue;
            if (gap < -avgS * 0.35 || gap > avgS * 1.65) continue;
            if (perp > avgS * 0.72) continue;
            final score = gap.abs() + perp * 2.5;
            if (score < bestScore) {
              bestScore = score;
              bestNext = cand;
            }
          }
          if (bestNext == null) break;
          bestNext.visited = true;
          if (dir > 0) {
            chain.add(bestNext);
          } else {
            chain.insert(0, bestNext);
          }
        }
      }

      if (chain.length >= 2) {
        final pca = _computeBaselinePca(chain, mPerDegLon, yScale);
        ux = pca.ux;
        uy = pca.uy;
      }
      if (ux < -0.18 || (ux.abs() <= 0.18 && uy < 0)) {
        ux = -ux;
        uy = -uy;
        chain.setAll(0, chain.reversed.toList(growable: false));
      }
    }

    var angleRad = math.atan2(uy, ux);
    var eval = _evaluateChain(
      chain,
      verts,
      ux,
      uy,
      mPerDegLon,
      yScale,
    );

    if (chain.length >= 2 && eval.confidence < 0.72) {
      final revChain = chain.reversed.toList(growable: false);
      final revEval = _evaluateChain(
        revChain,
        verts,
        -ux,
        -uy,
        mPerDegLon,
        yScale,
      );
      if (revEval.confidence > eval.confidence + 0.08) {
        eval = revEval;
        angleRad = math.atan2(-uy, -ux);
      }
    } else if (chain.length == 1 && eval.confidence < 0.65) {
      for (final alt in const [(0.0, 1.0), (0.0, -1.0)]) {
        final altEval = _evaluateChain(
          chain,
          verts,
          alt.$1,
          alt.$2,
          mPerDegLon,
          yScale,
        );
        if (altEval.confidence > eval.confidence + 0.12) {
          eval = altEval;
          angleRad = math.atan2(alt.$2, alt.$1);
        }
      }
    }

    if (eval.ascii.isEmpty) continue;

    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;
    for (final g in chain) {
      if (g.minX < minX) minX = g.minX;
      if (g.minY < minY) minY = g.minY;
      if (g.maxX > maxX) maxX = g.maxX;
      if (g.maxY > maxY) maxY = g.maxY;
    }

    results.add(VectorGlyphLocalHit(
      digits: eval.ascii,
      rawDigits: eval.display,
      cx: (minX + maxX) * 0.5,
      cy: (minY + maxY) * 0.5,
      confidence: eval.confidence,
      angleRad: angleRad,
      minX: minX,
      minY: minY,
      maxX: maxX,
      maxY: maxY,
    ));
  }
  return results;
}

({double ux, double uy}) _computeBaselinePca(
  List<_GlyphBox> chain,
  double mPerDegLon,
  double yScale,
) {
  var mx = 0.0;
  var my = 0.0;
  for (final g in chain) {
    mx += g.midX * mPerDegLon;
    my += g.midY * yScale;
  }
  mx /= chain.length;
  my /= chain.length;

  var sxx = 0.0;
  var syy = 0.0;
  var sxy = 0.0;
  for (final g in chain) {
    final dx = g.midX * mPerDegLon - mx;
    final dy = g.midY * yScale - my;
    sxx += dx * dx;
    syy += dy * dy;
    sxy += dx * dy;
  }
  final theta = 0.5 * math.atan2(2.0 * sxy, sxx - syy);
  var ux = math.cos(theta);
  var uy = math.sin(theta);

  final endDx = (chain.last.midX - chain.first.midX) * mPerDegLon;
  final endDy = (chain.last.midY - chain.first.midY) * yScale;
  if (endDx * ux + endDy * uy < 0) {
    ux = -ux;
    uy = -uy;
  }
  return (ux: ux, uy: uy);
}

({String ascii, String display, double confidence}) _evaluateChain(
  List<_GlyphBox> chain,
  Float64List verts,
  double ux,
  double uy,
  double mPerDegLon,
  double yScale,
) {
  final asciiBuf = StringBuffer();
  final rawBuf = StringBuffer();
  var sumConf = 0.0;
  var minConf = 1.0;

  for (final g in chain) {
    final cls = _DigitClassifier.classify(
      g,
      verts,
      ux: ux,
      uy: uy,
      mPerDegLon: mPerDegLon,
      yScale: yScale,
    );
    asciiBuf.write(cls.ascii);
    rawBuf.write(cls.display);
    sumConf += cls.confidence;
    if (cls.confidence < minConf) minConf = cls.confidence;
  }
  final meanConf = chain.isEmpty ? 0.0 : sumConf / chain.length;
  final overall = (0.55 * minConf + 0.45 * meanConf).clamp(0.05, 0.99);
  return (
    ascii: asciiBuf.toString(),
    display: rawBuf.toString(),
    confidence: overall,
  );
}

class _StrokeBox {
  const _StrokeBox({
    required this.startV,
    required this.endV,
    required this.minX,
    required this.minY,
    required this.maxX,
    required this.maxY,
    required this.wM,
    required this.hM,
    required this.styleId,
  });

  final int startV;
  final int endV;
  final double minX, minY, maxX, maxY, wM, hM;
  final int styleId;

  double get maxDimM => math.max(wM, hM);
}

class _GlyphBox {
  _GlyphBox({
    required this.minX,
    required this.minY,
    required this.maxX,
    required this.maxY,
    required this.wM,
    required this.hM,
    required this.styleId,
    required this.strokes,
  });

  factory _GlyphBox.fromStroke(_StrokeBox s) => _GlyphBox(
        minX: s.minX,
        minY: s.minY,
        maxX: s.maxX,
        maxY: s.maxY,
        wM: s.wM,
        hM: s.hM,
        styleId: s.styleId,
        strokes: [s],
      );

  double minX, minY, maxX, maxY, wM, hM;
  final int styleId;
  final List<_StrokeBox> strokes;
  bool visited = false;

  double get midX => (minX + maxX) * 0.5;
  double get midY => (minY + maxY) * 0.5;
  double get maxDimM => math.max(wM, hM);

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

class _DigitProto {
  const _DigitProto({
    required this.ascii,
    required this.display,
    required this.isDevanagari,
    required this.mask,
    required this.dt,
    required this.pixelCount,
    this.strict = false,
  });

  final bool strict;

  final String ascii;
  final String display;
  final bool isDevanagari;
  final Uint8List mask;
  final Uint8List dt;
  final int pixelCount;
}

class _DigitClassifier {
  static final List<_DigitProto> _protos = _buildProtos();

  static ({String ascii, String display, double confidence}) classify(
    _GlyphBox g,
    Float64List verts, {
    required double ux,
    required double uy,
    required double mPerDegLon,
    required double yScale,
  }) {
    final cx = g.midX;
    final cy = g.midY;
    var rMinX = double.infinity;
    var rMinY = double.infinity;
    var rMaxX = double.negativeInfinity;
    var rMaxY = double.negativeInfinity;

    for (final st in g.strokes) {
      for (var v = st.startV; v < st.endV; v++) {
        final dx = (verts[v * 2] - cx) * mPerDegLon;
        final dy = (verts[v * 2 + 1] - cy) * yScale;
        final rx = dx * ux + dy * uy;
        final ry = -dx * uy + dy * ux;
        if (rx < rMinX) rMinX = rx;
        if (rx > rMaxX) rMaxX = rx;
        if (ry < rMinY) rMinY = ry;
        if (ry > rMaxY) rMaxY = ry;
      }
    }

    final rotW = math.max(1e-6, rMaxX - rMinX);
    final rotH = math.max(1e-6, rMaxY - rMinY);
    final aspect = rotW / rotH;
    if (aspect < 0.27) {
      return (ascii: '1', display: '1', confidence: 0.90);
    }

    final g9 = Uint8List(81);
    final g19 = Uint8List(361); // 17x17 interior padded to 19x19

    (double, double) toNorm(int v) {
      final dx = (verts[v * 2] - cx) * mPerDegLon;
      final dy = (verts[v * 2 + 1] - cy) * yScale;
      final rx = dx * ux + dy * uy;
      final ry = -dx * uy + dy * ux;
      return ((rx - rMinX) / rotW, (ry - rMinY) / rotH);
    }

    // Separate closed outline contours (for hollow-stroke fill) vs open centerline strokes.
    final closedPolys = <List<double>>[];
    final singleIsThin = <bool>[];
    for (final st in g.strokes) {
      final s = st.startV;
      final e = st.endV;
      if (e - s >= 6) {
        final (fx, fy) = toNorm(s);
        final (lx, ly) = toNorm(e - 1);
        final gapSq = (fx - lx) * (fx - lx) + (fy - ly) * (fy - ly);
        if (gapSq <= 0.025) {
          final poly = <double>[];
          var perim = 0.0;
          var area2 = 0.0;
          for (var v = s; v < e; v++) {
            final (px, py) = toNorm(v);
            poly.add(px);
            poly.add(py);
            if (v > s) {
              final prevX = poly[poly.length - 4];
              final prevY = poly[poly.length - 3];
              perim += math.sqrt(
                (px - prevX) * (px - prevX) + (py - prevY) * (py - prevY),
              );
              area2 += prevX * py - px * prevY;
            }
          }
          perim += math.sqrt(gapSq);
          area2 += lx * fy - fx * ly;
          final iso = perim > 1e-6
              ? (4.0 * math.pi * (area2.abs() * 0.5)) / (perim * perim)
              : 0.0;
          closedPolys.add(poly);
          singleIsThin.add(iso < 0.45);
        }
      }
    }

    final shouldFillOutlines = closedPolys.length >= 2 ||
        (closedPolys.length == 1 && singleIsThin.first);

    if (shouldFillOutlines) {
      _scanlineXorFill(closedPolys, g9, 9, 0);
      _scanlineXorFill(closedPolys, g19, 19, 1);
    }

    var totalLen = 0.0;
    var topLen = 0.0;
    var botLen = 0.0;
    var leftLen = 0.0;
    var rightLen = 0.0;
    var mlLen = 0.0;
    var tlLen = 0.0;
    var trLen = 0.0;
    var blLen = 0.0;
    var brLen = 0.0;
    var topMidLen = 0.0;
    var centerLen = 0.0;
    var flatBotLen = 0.0;
    var flatTopLen = 0.0;

    for (final st in g.strokes) {
      final s = st.startV;
      final e = st.endV;
      for (var v = s + 1; v < e; v++) {
        final (ax, ay) = toNorm(v - 1);
        final (bx, by) = toNorm(v);

        if (!shouldFillOutlines) {
          _drawSeg(
            g9,
            9,
            0,
            (ax * 8.0).round().clamp(0, 8),
            ((1.0 - ay) * 8.0).round().clamp(0, 8),
            (bx * 8.0).round().clamp(0, 8),
            ((1.0 - by) * 8.0).round().clamp(0, 8),
            bridgeDiagonals: false,
          );
          _drawSeg(
            g19,
            19,
            1,
            (ax * 16.0).round().clamp(0, 16),
            ((1.0 - ay) * 16.0).round().clamp(0, 16),
            (bx * 16.0).round().clamp(0, 16),
            ((1.0 - by) * 16.0).round().clamp(0, 16),
            bridgeDiagonals: true,
          );
        } else {
          // Ensure razor-thin outline tips don't drop off g9/g19 after XOR fill.
          _drawSeg(
            g9,
            9,
            0,
            (ax * 8.0).round().clamp(0, 8),
            ((1.0 - ay) * 8.0).round().clamp(0, 8),
            (bx * 8.0).round().clamp(0, 8),
            ((1.0 - by) * 8.0).round().clamp(0, 8),
            bridgeDiagonals: false,
          );
        }
      }
    }

    // Compute spatial mass from the filled/rasterized 17x17 interior so
    // outline fonts and centerline fonts produce identical mass distributions.
    for (var r = 1; r <= 17; r++) {
      final ny = 1.0 - (r - 1) / 16.0;
      for (var c = 1; c <= 17; c++) {
        if (g19[r * 19 + c] == 0) continue;
        final nx = (c - 1) / 16.0;
        totalLen += 1.0;
        if (ny > 0.62) topLen += 1.0;
        if (ny < 0.38) botLen += 1.0;
        if (nx < 0.38) leftLen += 1.0;
        if (nx > 0.62) rightLen += 1.0;
        if (nx < 0.42 && ny >= 0.32 && ny <= 0.66) mlLen += 1.0;
        if (nx < 0.45 && ny > 0.55) tlLen += 1.0;
        if (nx > 0.55 && ny > 0.55) trLen += 1.0;
        if (nx < 0.42 && ny < 0.38) blLen += 1.0;
        if (nx > 0.55 && ny < 0.38) brLen += 1.0;
        if (nx >= 0.36 && nx <= 0.64 && ny > 0.78) topMidLen += 1.0;
        if (nx >= 0.36 && nx <= 0.64 && ny >= 0.36 && ny <= 0.64)
          centerLen += 1.0;
        if (ny < 0.16) flatBotLen += 1.0;
        if (ny > 0.84) flatTopLen += 1.0;
      }
    }

    var gPixels = 0;
    for (var i = 0; i < 81; i++) {
      if (g9[i] != 0) gPixels++;
    }
    if (gPixels == 0) {
      return (ascii: '', display: '', confidence: 0.0);
    }

    final gDt = _distanceTransform9(g9);
    final holeCys = _findHoleCys19(g19);
    final holeCount = holeCys.length;
    final topHole = holeCys.any((hcy) => hcy > 0.52);
    final botHole = holeCys.any((hcy) => hcy < 0.48);
    final centerHole =
        holeCount == 1 && holeCys.first >= 0.30 && holeCys.first <= 0.72;

    final invTotal = totalLen > 0 ? 1.0 / totalLen : 1.0;
    final topFrac = topLen * invTotal;
    final botFrac = botLen * invTotal;
    final leftFrac = leftLen * invTotal;
    final rightFrac = rightLen * invTotal;
    final mlFrac = mlLen * invTotal;
    final tlFrac = tlLen * invTotal;
    final trFrac = trLen * invTotal;
    final blFrac = blLen * invTotal;
    final brFrac = brLen * invTotal;
    final topMidFrac = topMidLen * invTotal;
    final centerFrac = centerLen * invTotal;
    final flatBotFrac = flatBotLen * invTotal;
    final flatTopFrac = flatTopLen * invTotal;
    final quadBalanced =
        tlFrac >= 0.14 && trFrac >= 0.14 && blFrac >= 0.14 && brFrac >= 0.14;

    final bestPerDigit = <String, double>{};
    _DigitProto best = _protos.first;
    var bestCost = double.infinity;

    for (final p in _protos) {
      var dGP = 0.0;
      for (var i = 0; i < 81; i++) {
        if (g9[i] != 0) dGP += p.dt[i];
      }
      var dPG = 0.0;
      for (var i = 0; i < 81; i++) {
        if (p.mask[i] != 0) dPG += gDt[i];
      }
      var cost = (dGP / gPixels) + (dPG / p.pixelCount);
      if (p.strict) {
        if (cost > 0.4) continue;
        cost -= 1.0; // A close real-shape match beats the heuristics.
      }

      switch (p.strict ? '' : p.ascii) {
        case '0':
          if (holeCount == 1 &&
              centerHole &&
              quadBalanced &&
              centerFrac <= 0.04) {
            cost -= 0.45;
          } else {
            if (centerFrac > 0.05)
              cost += 0.75; // Spiral-center ७ is never '0'.
            if (holeCount == 0) cost += 0.85;
            if (!quadBalanced) cost += 0.65;
            if (holeCount >= 2) cost += 0.55;
          }
          break;
        case '1':
          if (p.isDevanagari) {
            if (aspect <= 0.46 && blFrac < 0.16) {
              cost -= 0.46;
            } else if (topHole && aspect <= 0.48 && blFrac < 0.14) {
              cost -= 0.26;
            }
            if (aspect > 0.52) cost += 0.35;
          } else if (aspect < 0.42) {
            cost -= 0.34;
          }
          if (aspect > 0.80) cost += 0.55;
          if (holeCount >= 2) cost += 0.70;
          break;
        case '2':
          if (p.isDevanagari) {
            if (mlFrac >= 0.12 && blFrac < 0.18 && brFrac >= 0.12) {
              cost -= 0.28;
            }
            if (flatBotFrac > 0.26) cost += 0.25;
            if (trFrac < 0.08) cost += 0.45;
          } else {
            if (flatBotFrac >= 0.22) cost -= 0.25;
            if (holeCount >= 2) cost += 0.60;
          }
          break;
        case '3':
          // English/Devanagari 3 has an empty left-mid gap; Bihar २ has a mid-left loop.
          if (rightFrac > leftFrac * 1.30 && mlFrac < 0.10) {
            cost -= 0.25;
          } else if (mlFrac >= 0.15 && !p.isDevanagari) {
            cost += 0.32;
          } else if (leftFrac > rightFrac) {
            cost += 0.45;
          }
          if (holeCount >= 2) cost += 0.55;
          break;
        case '4':
          if (p.isDevanagari) {
            if (holeCount == 1 && holeCys.first <= 0.62) cost -= 0.26;
            if (topMidFrac < 0.08 && tlFrac >= 0.12 && trFrac >= 0.10) {
              cost -= 0.20;
            }
          } else if (holeCount == 1 && holeCys.first <= 0.58) {
            cost -= 0.20;
          }
          if (holeCount >= 2) cost += 0.45;
          break;
        case '5':
          if (p.isDevanagari) {
            if (holeCount == 0 && leftFrac >= 0.22 && trFrac < 0.14) {
              cost -= 0.22;
            }
          } else if (flatTopFrac >= 0.20) {
            cost -= 0.20;
          }
          if (holeCount >= 2) cost += 0.55;
          break;
        case '6':
          if (p.isDevanagari) {
            // Bihar ६: taller left-heavy double-curve (६१९, ६२१, ६२२).
            if (leftFrac > rightFrac * 1.06 &&
                aspect <= 0.88 &&
                centerFrac < 0.08) {
              cost -= 0.42;
            }
            if (tlFrac >= 0.14 && blFrac >= 0.14 && trFrac < 0.18) {
              cost -= 0.22;
            }
            if (botFrac > topFrac * 1.24 || aspect > 0.94) cost += 0.35;
            if (rightFrac > leftFrac * 1.2) cost += 0.45;
          } else {
            if (holeCount == 1 && botHole && !topHole) {
              cost -= 0.38;
            } else if (topHole && !botHole) {
              cost += 0.55;
            }
          }
          break;
        case '7':
          if (!p.isDevanagari) {
            if (flatTopFrac >= 0.20 && brFrac < 0.12) {
              cost -= 0.32;
            } else {
              cost += 0.25;
            }
            if (holeCount >= 1) cost += 0.55;
          } else {
            // Bihar ७ has a spiral/coil passing through the center; open arcs are ६ or ८.
            final threeLike = rightFrac > leftFrac * 1.15 && brFrac >= 0.12;
            if (centerFrac >= 0.075 && !threeLike) {
              cost -= 0.36;
            } else if (centerFrac < 0.045) {
              cost += 0.32;
            }
            if (flatTopFrac > 0.28) cost += 0.40;
          }
          break;
        case '8':
          if (p.isDevanagari) {
            // Bihar ८: bottom-heavy wide curved hook (८२०, ८२१, ८१९).
            if (botFrac >= topFrac * 1.05 &&
                trFrac < 0.24 &&
                leftFrac >= 0.20 &&
                centerFrac < 0.08) {
              cost -= 0.48;
            }
            if (aspect >= 0.74 &&
                holeCount == 0 &&
                trFrac < 0.24 &&
                centerFrac < 0.08) {
              cost -= 0.26;
            }
            if (quadBalanced &&
                holeCount == 1 &&
                centerHole &&
                centerFrac <= 0.04) {
              cost += 0.45;
            }
          } else {
            if (holeCount >= 2) {
              cost -= 0.52;
            } else if (holeCount == 0) {
              cost += 0.70;
            }
          }
          break;
        case '9':
          if (aspect < 0.44 && blFrac < 0.16)
            cost += 0.35; // Narrow stem is '१'.
          if (holeCount == 1 && topHole && !botHole && aspect >= 0.46) {
            cost -= 0.32;
          } else if (botHole && !topHole) {
            cost += 0.50;
          }
          if (topFrac > botFrac * 1.15 && aspect >= 0.46) cost -= 0.10;
          break;
      }

      final prevBest = bestPerDigit[p.ascii];
      if (prevBest == null || cost < prevBest) {
        bestPerDigit[p.ascii] = cost;
      }
      if (cost < bestCost) {
        bestCost = cost;
        best = p;
      }
    }

    var secondCost = double.infinity;
    for (final entry in bestPerDigit.entries) {
      if (entry.key == best.ascii) continue;
      if (entry.value < secondCost) secondCost = entry.value;
    }
    final margin = (secondCost - bestCost).clamp(0.0, 2.0);
    final fitScore = (1.0 - (bestCost / 2.2)).clamp(0.0, 1.0);
    final marginScore = (margin / 0.65).clamp(0.0, 1.0);
    final confidence = (0.65 * fitScore + 0.35 * marginScore).clamp(0.05, 0.99);

    return (ascii: best.ascii, display: best.display, confidence: confidence);
  }

  static void _scanlineXorFill(
    List<List<double>> polys,
    Uint8List grid,
    int stride,
    int offset,
  ) {
    final dim = stride - offset * 2;
    final xs = <double>[];
    for (var r = 0; r < dim; r++) {
      final ny = 1.0 - (r + 0.5) / dim;
      xs.clear();
      for (final poly in polys) {
        final count = poly.length ~/ 2;
        for (var i = 0, j = count - 1; i < count; j = i++) {
          final ax = poly[i * 2];
          final ay = poly[i * 2 + 1];
          final bx = poly[j * 2];
          final by = poly[j * 2 + 1];
          if ((ay > ny) != (by > ny)) {
            xs.add(ax + (ny - ay) * (bx - ax) / (by - ay));
          }
        }
      }
      if (xs.length < 2) continue;
      xs.sort();
      for (var k = 0; k + 1 < xs.length; k += 2) {
        final c0 = (xs[k] * dim - 0.5).round().clamp(0, dim - 1);
        final c1 = (xs[k + 1] * dim - 0.5).round().clamp(0, dim - 1);
        for (var c = c0; c <= c1; c++) {
          grid[(r + offset) * stride + (c + offset)] = 1;
        }
      }
    }
  }

  static void _drawSeg(
    Uint8List grid,
    int stride,
    int offset,
    int x0,
    int y0,
    int x1,
    int y1, {
    required bool bridgeDiagonals,
  }) {
    var cx = x0;
    var cy = y0;
    final dx = (x1 - x0).abs();
    final sx = x0 < x1 ? 1 : -1;
    final dy = -(y1 - y0).abs();
    final sy = y0 < y1 ? 1 : -1;
    var err = dx + dy;
    while (true) {
      grid[(cy + offset) * stride + (cx + offset)] = 1;
      if (cx == x1 && cy == y1) break;
      final e2 = 2 * err;
      final stepX = e2 >= dy;
      final stepY = e2 <= dx;
      if (bridgeDiagonals && stepX && stepY) {
        grid[(cy + offset) * stride + (cx + sx + offset)] = 1;
      }
      if (stepX) {
        err += dy;
        cx += sx;
      }
      if (stepY) {
        err += dx;
        cy += sy;
      }
    }
  }

  static Uint8List _distanceTransform9(Uint8List mask) {
    final dt = Uint8List(81);
    for (var i = 0; i < 81; i++) {
      dt[i] = mask[i] != 0 ? 0 : 30;
    }
    for (var r = 0; r < 9; r++) {
      for (var c = 0; c < 9; c++) {
        final i = r * 9 + c;
        if (dt[i] == 0) continue;
        var best = dt[i];
        if (r > 0 && dt[i - 9] + 1 < best) best = dt[i - 9] + 1;
        if (c > 0 && dt[i - 1] + 1 < best) best = dt[i - 1] + 1;
        dt[i] = best;
      }
    }
    for (var r = 8; r >= 0; r--) {
      for (var c = 8; c >= 0; c--) {
        final i = r * 9 + c;
        var best = dt[i];
        if (r < 8 && dt[i + 9] + 1 < best) best = dt[i + 9] + 1;
        if (c < 8 && dt[i + 1] + 1 < best) best = dt[i + 1] + 1;
        dt[i] = best;
      }
    }
    return dt;
  }

  static List<double> _findHoleCys19(Uint8List g19) {
    final vis = Uint8List(361);
    final q = Int32List(361);
    var head = 0;
    var tail = 0;

    vis[0] = 1;
    q[tail++] = 0;
    while (head < tail) {
      final idx = q[head++];
      final r = idx ~/ 19;
      final c = idx % 19;
      if (r > 0) {
        final n = idx - 19;
        if (g19[n] == 0 && vis[n] == 0) {
          vis[n] = 1;
          q[tail++] = n;
        }
      }
      if (r < 18) {
        final n = idx + 19;
        if (g19[n] == 0 && vis[n] == 0) {
          vis[n] = 1;
          q[tail++] = n;
        }
      }
      if (c > 0) {
        final n = idx - 1;
        if (g19[n] == 0 && vis[n] == 0) {
          vis[n] = 1;
          q[tail++] = n;
        }
      }
      if (c < 18) {
        final n = idx + 1;
        if (g19[n] == 0 && vis[n] == 0) {
          vis[n] = 1;
          q[tail++] = n;
        }
      }
    }

    final holeCys = <double>[];
    for (var r = 1; r <= 17; r++) {
      for (var c = 1; c <= 17; c++) {
        final start = r * 19 + c;
        if (g19[start] != 0 || vis[start] != 0) continue;
        head = 0;
        tail = 0;
        vis[start] = 1;
        q[tail++] = start;
        var sumR = 0.0;
        var area = 0;
        while (head < tail) {
          final idx = q[head++];
          final cr = idx ~/ 19;
          final cc = idx % 19;
          sumR += cr;
          area++;
          if (cr > 1) {
            final n = idx - 19;
            if (g19[n] == 0 && vis[n] == 0) {
              vis[n] = 1;
              q[tail++] = n;
            }
          }
          if (cr < 17) {
            final n = idx + 19;
            if (g19[n] == 0 && vis[n] == 0) {
              vis[n] = 1;
              q[tail++] = n;
            }
          }
          if (cc > 1) {
            final n = idx - 1;
            if (g19[n] == 0 && vis[n] == 0) {
              vis[n] = 1;
              q[tail++] = n;
            }
          }
          if (cc < 17) {
            final n = idx + 1;
            if (g19[n] == 0 && vis[n] == 0) {
              vis[n] = 1;
              q[tail++] = n;
            }
          }
        }
        if (area >= 4) {
          holeCys.add(1.0 - (sumR / area - 1.0) / 16.0);
        }
      }
    }
    return holeCys;
  }

  static _DigitProto _makeProto(
    String ascii,
    String display,
    bool isDevanagari,
    List<List<double>> strokes, {
    bool strict = false,
  }) {
    final mask = Uint8List(81);
    for (final s in strokes) {
      for (var i = 0; i + 3 < s.length; i += 2) {
        final x0 = (s[i] * 8.0).round().clamp(0, 8);
        final y0 = ((1.0 - s[i + 1]) * 8.0).round().clamp(0, 8);
        final x1 = (s[i + 2] * 8.0).round().clamp(0, 8);
        final y1 = ((1.0 - s[i + 3]) * 8.0).round().clamp(0, 8);
        _drawSeg(mask, 9, 0, x0, y0, x1, y1, bridgeDiagonals: false);
      }
    }
    var count = 0;
    for (var i = 0; i < 81; i++) {
      if (mask[i] != 0) count++;
    }
    return _DigitProto(
      ascii: ascii,
      display: display,
      isDevanagari: isDevanagari,
      mask: mask,
      dt: _distanceTransform9(mask),
      pixelCount: math.max(1, count),
      strict: strict,
    );
  }

  static List<_DigitProto> _buildProtos() => [
        // Traced from real map glyphs; strict, used only on a close match.
        _makeProto(
            '1',
            '१',
            true,
            [
              [
                0.25,
                1.00,
                0.15,
                0.98,
                0.00,
                0.89,
                0.00,
                0.74,
                0.31,
                0.64,
                0.31,
                0.60,
                0.03,
                0.47,
                0.70,
                0.16,
                0.70,
                0.13,
                0.63,
                0.12,
                0.63,
                0.05,
                0.71,
                0.05,
                0.82,
                0.00,
                0.88,
                0.03,
                0.97,
                0.04,
                0.97,
                0.13,
                1.00,
                0.15,
                0.44,
                0.43,
                0.44,
                0.46,
                0.83,
                0.66,
                0.83,
                0.70,
                0.90,
                0.71,
                0.90,
                0.78,
                0.83,
                0.80,
                0.83,
                0.89,
                0.62,
                0.98,
                0.61,
                1.00,
                0.25,
                1.00,
                0.25,
                1.00
              ],
              [
                0.39,
                0.96,
                0.47,
                0.96,
                0.49,
                0.93,
                0.54,
                0.93,
                0.57,
                0.89,
                0.64,
                0.89,
                0.66,
                0.85,
                0.73,
                0.84,
                0.73,
                0.69,
                0.64,
                0.65,
                0.46,
                0.65,
                0.30,
                0.71,
                0.30,
                0.73,
                0.22,
                0.73,
                0.20,
                0.79,
                0.13,
                0.80,
                0.13,
                0.85,
                0.26,
                0.89,
                0.29,
                0.93,
                0.37,
                0.93,
                0.39,
                0.96,
                0.39,
                0.96
              ]
            ],
            strict: true),
        _makeProto(
            '2',
            '२',
            true,
            [
              [
                0.14,
                1.00,
                0.00,
                0.93,
                0.07,
                0.84,
                0.15,
                0.84,
                0.24,
                0.87,
                0.44,
                0.87,
                0.46,
                0.86,
                0.73,
                0.84,
                0.78,
                0.81,
                0.78,
                0.68,
                0.72,
                0.67,
                0.72,
                0.63,
                0.57,
                0.56,
                0.46,
                0.56,
                0.37,
                0.64,
                0.17,
                0.64,
                0.16,
                0.60,
                0.10,
                0.57,
                0.10,
                0.45,
                0.15,
                0.44,
                0.20,
                0.40,
                0.28,
                0.40,
                0.33,
                0.36,
                0.44,
                0.36,
                0.49,
                0.34,
                0.85,
                0.00,
                0.96,
                0.00,
                0.97,
                0.06,
                0.64,
                0.37,
                0.64,
                0.40,
                0.70,
                0.41,
                0.76,
                0.46,
                0.87,
                0.47,
                0.87,
                0.52,
                0.93,
                0.53,
                0.93,
                0.57,
                1.00,
                0.60,
                1.00,
                0.81,
                0.93,
                0.84,
                0.93,
                0.88,
                0.89,
                0.88,
                0.76,
                0.97,
                0.69,
                0.97,
                0.67,
                1.00,
                0.14,
                1.00,
                0.14,
                1.00
              ],
              [
                0.22,
                0.55,
                0.32,
                0.56,
                0.40,
                0.49,
                0.54,
                0.49,
                0.55,
                0.45,
                0.37,
                0.42,
                0.32,
                0.47,
                0.25,
                0.48,
                0.22,
                0.55,
                0.22,
                0.55
              ]
            ],
            strict: true),
        _makeProto(
            '7',
            '७',
            true,
            [
              [
                0.01,
                1.00,
                0.00,
                0.63,
                0.02,
                0.61,
                0.02,
                0.49,
                0.07,
                0.47,
                0.10,
                0.33,
                0.14,
                0.29,
                0.14,
                0.25,
                0.19,
                0.23,
                0.22,
                0.15,
                0.25,
                0.14,
                0.34,
                0.04,
                0.40,
                0.04,
                0.41,
                0.00,
                0.68,
                0.00,
                0.75,
                0.02,
                0.80,
                0.06,
                0.85,
                0.06,
                0.86,
                0.11,
                0.95,
                0.21,
                0.95,
                0.31,
                1.00,
                0.35,
                1.00,
                0.59,
                0.95,
                0.61,
                0.93,
                0.73,
                0.89,
                0.74,
                0.83,
                0.82,
                0.75,
                0.84,
                0.53,
                0.84,
                0.43,
                0.81,
                0.43,
                0.51,
                0.47,
                0.50,
                0.60,
                0.39,
                0.60,
                0.36,
                0.80,
                0.36,
                0.79,
                0.27,
                0.75,
                0.26,
                0.71,
                0.20,
                0.63,
                0.20,
                0.61,
                0.16,
                0.53,
                0.16,
                0.49,
                0.20,
                0.44,
                0.20,
                0.26,
                0.37,
                0.23,
                0.47,
                0.19,
                0.49,
                0.16,
                0.55,
                0.16,
                0.65,
                0.11,
                0.69,
                0.11,
                0.99,
                0.01,
                1.00,
                0.01,
                1.00
              ],
              [
                0.52,
                0.73,
                0.58,
                0.78,
                0.71,
                0.78,
                0.78,
                0.74,
                0.79,
                0.69,
                0.89,
                0.61,
                0.91,
                0.48,
                0.80,
                0.48,
                0.78,
                0.44,
                0.68,
                0.44,
                0.66,
                0.48,
                0.60,
                0.48,
                0.54,
                0.53,
                0.52,
                0.59,
                0.52,
                0.73,
                0.52,
                0.73
              ]
            ],
            strict: true),
        _makeProto(
            '9',
            '९',
            true,
            [
              [
                0.27,
                1.00,
                0.19,
                0.95,
                0.06,
                0.93,
                0.06,
                0.87,
                0.00,
                0.85,
                0.00,
                0.69,
                0.17,
                0.59,
                0.17,
                0.57,
                0.72,
                0.19,
                0.72,
                0.14,
                0.66,
                0.13,
                0.66,
                0.02,
                0.70,
                0.00,
                0.88,
                0.00,
                1.00,
                0.07,
                0.97,
                0.24,
                0.56,
                0.48,
                0.48,
                0.51,
                0.50,
                0.55,
                0.56,
                0.55,
                0.80,
                0.64,
                0.83,
                0.69,
                0.83,
                0.86,
                0.71,
                0.94,
                0.71,
                0.98,
                0.27,
                1.00,
                0.27,
                1.00
              ],
              [
                0.47,
                0.95,
                0.50,
                0.92,
                0.59,
                0.92,
                0.61,
                0.89,
                0.69,
                0.88,
                0.69,
                0.84,
                0.75,
                0.81,
                0.75,
                0.74,
                0.63,
                0.69,
                0.59,
                0.63,
                0.41,
                0.62,
                0.39,
                0.58,
                0.29,
                0.58,
                0.28,
                0.61,
                0.11,
                0.71,
                0.11,
                0.83,
                0.22,
                0.87,
                0.27,
                0.92,
                0.36,
                0.92,
                0.38,
                0.95,
                0.47,
                0.95,
                0.47,
                0.95
              ]
            ],
            strict: true),
        _makeProto(
            '8',
            '८',
            true,
            [
              [
                0.81,
                1.00,
                0.16,
                0.51,
                0.00,
                0.35,
                0.00,
                0.27,
                0.13,
                0.11,
                0.19,
                0.07,
                0.30,
                0.05,
                0.38,
                0.00,
                0.65,
                0.00,
                0.67,
                0.04,
                0.83,
                0.05,
                0.84,
                0.08,
                0.89,
                0.09,
                1.00,
                0.18,
                1.00,
                0.26,
                0.83,
                0.32,
                0.81,
                0.26,
                0.70,
                0.21,
                0.64,
                0.21,
                0.57,
                0.16,
                0.32,
                0.16,
                0.21,
                0.24,
                0.23,
                0.33,
                0.87,
                0.83,
                0.81,
                1.00,
                0.81,
                1.00
              ]
            ],
            strict: true),
        _makeProto(
            '6',
            '६',
            true,
            [
              [
                0.12,
                0.98,
                0.00,
                0.91,
                0.00,
                0.74,
                0.11,
                0.66,
                0.05,
                0.39,
                0.10,
                0.38,
                0.19,
                0.31,
                0.25,
                0.29,
                0.25,
                0.27,
                0.32,
                0.27,
                0.36,
                0.23,
                0.45,
                0.23,
                0.50,
                0.20,
                0.67,
                0.20,
                0.77,
                0.13,
                0.85,
                0.00,
                1.00,
                0.00,
                0.98,
                0.06,
                0.84,
                0.21,
                0.84,
                0.24,
                0.90,
                0.27,
                0.90,
                0.36,
                0.87,
                0.37,
                0.87,
                0.43,
                0.83,
                0.43,
                0.81,
                0.46,
                0.61,
                0.46,
                0.52,
                0.41,
                0.51,
                0.33,
                0.36,
                0.35,
                0.29,
                0.39,
                0.29,
                0.51,
                0.36,
                0.55,
                0.84,
                0.54,
                0.73,
                0.69,
                0.70,
                0.72,
                0.25,
                0.72,
                0.21,
                0.74,
                0.21,
                0.81,
                0.34,
                0.87,
                0.42,
                0.85,
                0.90,
                0.86,
                0.67,
                1.00,
                0.20,
                1.00,
                0.12,
                0.98,
                0.12,
                0.98
              ],
              [
                0.68,
                0.37,
                0.75,
                0.37,
                0.79,
                0.34,
                0.78,
                0.28,
                0.68,
                0.28,
                0.68,
                0.37,
                0.68,
                0.37
              ],
              [
                0.27,
                0.66,
                0.48,
                0.67,
                0.50,
                0.65,
                0.64,
                0.65,
                0.66,
                0.60,
                0.27,
                0.60,
                0.27,
                0.66,
                0.27,
                0.66
              ]
            ],
            strict: true),
        _makeProto(
            '3',
            '३',
            true,
            [
              [
                0.01,
                1.00,
                0.00,
                0.98,
                0.15,
                0.86,
                0.50,
                0.86,
                0.72,
                0.80,
                0.72,
                0.74,
                0.65,
                0.70,
                0.18,
                0.70,
                0.17,
                0.65,
                0.20,
                0.63,
                0.20,
                0.56,
                0.24,
                0.54,
                0.73,
                0.54,
                0.75,
                0.40,
                0.64,
                0.37,
                0.62,
                0.34,
                0.55,
                0.34,
                0.47,
                0.41,
                0.27,
                0.42,
                0.12,
                0.30,
                0.19,
                0.30,
                0.26,
                0.26,
                0.27,
                0.21,
                0.47,
                0.20,
                0.70,
                0.00,
                0.91,
                0.00,
                0.91,
                0.02,
                0.71,
                0.15,
                0.71,
                0.21,
                0.81,
                0.26,
                0.94,
                0.28,
                0.94,
                0.34,
                1.00,
                0.37,
                1.00,
                0.49,
                0.94,
                0.51,
                0.94,
                0.55,
                0.86,
                0.58,
                0.86,
                0.63,
                0.91,
                0.66,
                0.91,
                0.85,
                0.87,
                0.85,
                0.71,
                0.95,
                0.64,
                0.95,
                0.59,
                0.98,
                0.15,
                0.98,
                0.13,
                1.00,
                0.01,
                1.00,
                0.01,
                1.00
              ],
              [
                0.31,
                0.35,
                0.42,
                0.35,
                0.46,
                0.32,
                0.47,
                0.26,
                0.35,
                0.26,
                0.31,
                0.30,
                0.31,
                0.35,
                0.31,
                0.35
              ],
              [
                0.30,
                0.65,
                0.65,
                0.66,
                0.69,
                0.63,
                0.69,
                0.59,
                0.41,
                0.59,
                0.31,
                0.61,
                0.30,
                0.65,
                0.30,
                0.65
              ]
            ],
            strict: true),
        _makeProto(
            '4',
            '४',
            true,
            [
              [
                0.07,
                1.00,
                0.00,
                0.87,
                0.42,
                0.52,
                0.42,
                0.48,
                0.37,
                0.41,
                0.31,
                0.40,
                0.31,
                0.34,
                0.27,
                0.31,
                0.27,
                0.22,
                0.31,
                0.19,
                0.34,
                0.08,
                0.37,
                0.08,
                0.38,
                0.04,
                0.43,
                0.04,
                0.45,
                0.00,
                0.68,
                0.00,
                0.70,
                0.04,
                0.83,
                0.08,
                0.83,
                0.13,
                0.87,
                0.14,
                0.87,
                0.23,
                0.83,
                0.26,
                0.81,
                0.34,
                0.66,
                0.46,
                0.66,
                0.50,
                1.00,
                0.85,
                1.00,
                0.88,
                0.88,
                0.98,
                0.55,
                0.63,
                0.50,
                0.62,
                0.07,
                1.00,
                0.07,
                1.00
              ],
              [
                0.37,
                0.34,
                0.41,
                0.35,
                0.51,
                0.47,
                0.56,
                0.48,
                0.73,
                0.33,
                0.73,
                0.28,
                0.77,
                0.25,
                0.77,
                0.14,
                0.72,
                0.11,
                0.63,
                0.11,
                0.62,
                0.07,
                0.53,
                0.07,
                0.51,
                0.11,
                0.47,
                0.11,
                0.45,
                0.15,
                0.37,
                0.18,
                0.37,
                0.34,
                0.37,
                0.34
              ]
            ],
            strict: true),
        _makeProto(
            '1',
            '१',
            true,
            [
              [
                0.24,
                1.00,
                0.24,
                0.98,
                0.07,
                0.91,
                0.07,
                0.88,
                0.00,
                0.85,
                0.00,
                0.78,
                0.03,
                0.77,
                0.03,
                0.70,
                0.15,
                0.70,
                0.34,
                0.62,
                0.34,
                0.59,
                0.07,
                0.44,
                0.67,
                0.15,
                0.67,
                0.11,
                0.57,
                0.11,
                0.57,
                0.05,
                0.68,
                0.00,
                0.92,
                0.00,
                1.00,
                0.07,
                0.93,
                0.12,
                0.93,
                0.15,
                0.43,
                0.41,
                0.43,
                0.45,
                0.83,
                0.65,
                0.83,
                0.82,
                0.80,
                0.87,
                0.73,
                0.89,
                0.73,
                0.93,
                0.66,
                0.94,
                0.62,
                1.00,
                0.24,
                1.00,
                0.24,
                1.00
              ],
              [
                0.24,
                0.92,
                0.49,
                0.94,
                0.50,
                0.91,
                0.67,
                0.85,
                0.67,
                0.81,
                0.74,
                0.79,
                0.74,
                0.68,
                0.57,
                0.59,
                0.50,
                0.59,
                0.50,
                0.62,
                0.16,
                0.77,
                0.16,
                0.88,
                0.24,
                0.92,
                0.24,
                0.92
              ]
            ],
            strict: true),
        // 0 & ०
        _makeProto('0', '0', false, [
          [
            0.5,
            0.95,
            0.18,
            0.82,
            0.12,
            0.50,
            0.18,
            0.18,
            0.50,
            0.05,
            0.82,
            0.18,
            0.88,
            0.50,
            0.82,
            0.82,
            0.50,
            0.95
          ]
        ]),
        _makeProto('0', '०', true, [
          [
            0.5,
            0.92,
            0.15,
            0.78,
            0.08,
            0.50,
            0.15,
            0.22,
            0.50,
            0.08,
            0.85,
            0.22,
            0.92,
            0.50,
            0.85,
            0.78,
            0.50,
            0.92
          ]
        ]),
        // 1 & १
        _makeProto('1', '1', false, [
          [0.25, 0.78, 0.55, 0.95, 0.55, 0.05],
          [0.20, 0.05, 0.85, 0.05],
        ]),
        _makeProto('1', '१', true, [
          [
            0.65,
            0.76,
            0.42,
            0.95,
            0.16,
            0.78,
            0.36,
            0.56,
            0.65,
            0.76,
            0.74,
            0.42,
            0.74,
            0.05
          ]
        ]),
        _makeProto('1', '१', true, [
          [
            0.56,
            0.72,
            0.32,
            0.94,
            0.14,
            0.74,
            0.34,
            0.52,
            0.60,
            0.68,
            0.72,
            0.34,
            0.86,
            0.06
          ]
        ]),
        _makeProto('1', '१', true, [
          [0.18, 0.62, 0.38, 0.92, 0.68, 0.78, 0.68, 0.05]
        ]),
        // 2 & २ (including Bihar cadastral arch + mid-left curl + diagonal tail)
        _makeProto('2', '2', false, [
          [
            0.15,
            0.74,
            0.35,
            0.94,
            0.72,
            0.92,
            0.86,
            0.70,
            0.55,
            0.42,
            0.14,
            0.06,
            0.88,
            0.06
          ]
        ]),
        _makeProto('2', '२', true, [
          [
            0.16,
            0.72,
            0.45,
            0.95,
            0.78,
            0.75,
            0.68,
            0.52,
            0.26,
            0.44,
            0.45,
            0.34,
            0.88,
            0.06
          ]
        ]),
        _makeProto('2', '२', true, [
          [
            0.22,
            0.70,
            0.48,
            0.95,
            0.80,
            0.76,
            0.74,
            0.52,
            0.32,
            0.42,
            0.18,
            0.56,
            0.40,
            0.34,
            0.86,
            0.05
          ]
        ]),
        // 3 & ३
        _makeProto('3', '3', false, [
          [
            0.18,
            0.84,
            0.55,
            0.95,
            0.84,
            0.78,
            0.46,
            0.52,
            0.86,
            0.28,
            0.55,
            0.05,
            0.16,
            0.16
          ]
        ]),
        _makeProto('3', '३', true, [
          [
            0.18,
            0.84,
            0.55,
            0.95,
            0.82,
            0.76,
            0.42,
            0.54,
            0.84,
            0.32,
            0.46,
            0.14,
            0.84,
            0.04
          ]
        ]),
        _makeProto('3', '३', true, [
          [
            0.15,
            0.80,
            0.50,
            0.97,
            0.85,
            0.82,
            0.40,
            0.62,
            0.85,
            0.45,
            0.55,
            0.30,
            0.15,
            0.38,
            0.90,
            0.02
          ]
        ]),
        // 4 & ४ (including Bihar crossed ribbon with top horns & center loop)
        _makeProto('4', '4', false, [
          [0.72, 0.05, 0.72, 0.95, 0.12, 0.34, 0.90, 0.34]
        ]),
        _makeProto('4', '4', false, [
          [0.20, 0.95, 0.20, 0.38, 0.88, 0.38],
          [0.72, 0.95, 0.72, 0.05],
        ]),
        _makeProto('4', '४', true, [
          [
            0.16,
            0.92,
            0.34,
            0.60,
            0.68,
            0.42,
            0.46,
            0.12,
            0.20,
            0.34,
            0.50,
            0.58,
            0.80,
            0.90
          ]
        ]),
        _makeProto('4', '४', true, [
          [
            0.18,
            0.88,
            0.52,
            0.58,
            0.78,
            0.34,
            0.50,
            0.10,
            0.22,
            0.34,
            0.52,
            0.58,
            0.82,
            0.12
          ]
        ]),
        // 5 & ५ (Bihar deep cup on left + right vertical stem)
        _makeProto('5', '5', false, [
          [
            0.84,
            0.94,
            0.22,
            0.94,
            0.20,
            0.54,
            0.76,
            0.48,
            0.86,
            0.22,
            0.48,
            0.05,
            0.16,
            0.16
          ]
        ]),
        _makeProto('5', '५', true, [
          [
            0.18,
            0.92,
            0.18,
            0.44,
            0.46,
            0.22,
            0.76,
            0.56,
            0.78,
            0.62,
            0.76,
            0.26,
            0.86,
            0.06
          ]
        ]),
        // 6 & ६ (Bihar left-facing loops + down-right tail)
        _makeProto('6', '6', false, [
          [
            0.74,
            0.86,
            0.45,
            0.95,
            0.16,
            0.58,
            0.16,
            0.18,
            0.52,
            0.05,
            0.86,
            0.22,
            0.52,
            0.48,
            0.16,
            0.32
          ]
        ]),
        _makeProto('6', '६', true, [
          [
            0.58,
            0.90,
            0.20,
            0.72,
            0.52,
            0.52,
            0.20,
            0.28,
            0.50,
            0.15,
            0.86,
            0.06
          ]
        ]),
        // 7 & ७ (Bihar U-cup / spiral curl)
        _makeProto('7', '7', false, [
          [0.14, 0.94, 0.88, 0.94, 0.34, 0.05]
        ]),
        _makeProto('7', '७', true, [
          [
            0.24,
            0.90,
            0.16,
            0.44,
            0.48,
            0.10,
            0.84,
            0.36,
            0.68,
            0.72,
            0.44,
            0.52
          ]
        ]),
        _makeProto('7', '७', true, [
          [
            0.44,
            0.88,
            0.82,
            0.70,
            0.84,
            0.28,
            0.46,
            0.08,
            0.18,
            0.34,
            0.46,
            0.56
          ]
        ]),
        _makeProto('7', '७', true, [
          [
            0.38,
            0.36,
            0.18,
            0.20,
            0.48,
            0.06,
            0.74,
            0.28,
            0.52,
            0.42,
            0.26,
            0.32,
            0.50,
            0.55,
            0.84,
            0.92
          ]
        ]),
        // 8 & ८
        _makeProto('8', '8', false, [
          [
            0.50,
            0.52,
            0.20,
            0.74,
            0.50,
            0.95,
            0.80,
            0.74,
            0.50,
            0.52,
            0.16,
            0.26,
            0.50,
            0.05,
            0.84,
            0.26,
            0.50,
            0.52
          ]
        ]),
        _makeProto('8', '८', true, [
          [
            0.36,
            0.92,
            0.16,
            0.54,
            0.22,
            0.16,
            0.54,
            0.06,
            0.86,
            0.26,
            0.76,
            0.48
          ]
        ]),
        _makeProto('8', '८', true, [
          [
            0.54,
            0.88,
            0.22,
            0.62,
            0.14,
            0.26,
            0.44,
            0.06,
            0.88,
            0.22,
            0.76,
            0.44
          ]
        ]),
        _makeProto('8', '८', true, [
          [
            0.54,
            0.68,
            0.38,
            0.92,
            0.18,
            0.76,
            0.36,
            0.58,
            0.54,
            0.68,
            0.20,
            0.36,
            0.36,
            0.08,
            0.78,
            0.14,
            0.88,
            0.36
          ]
        ]),
        // 9 & ९ (Bihar upper-left loop + tail down-right)
        _makeProto('9', '9', false, [
          [
            0.82,
            0.68,
            0.50,
            0.95,
            0.16,
            0.76,
            0.50,
            0.50,
            0.84,
            0.70,
            0.82,
            0.22,
            0.46,
            0.05,
            0.18,
            0.16
          ]
        ]),
        _makeProto('9', '९', true, [
          [
            0.48,
            0.88,
            0.18,
            0.72,
            0.42,
            0.50,
            0.66,
            0.68,
            0.48,
            0.88,
            0.66,
            0.68,
            0.74,
            0.26,
            0.88,
            0.06
          ]
        ]),
      ];
}

/// Generates crisp, proportional vector polylines for Latin digits (0-9)
/// fitted inside each recognized Devanagari hit's exact bounding box.
List<List<Offset>> buildLatinVectorStrokes(List<VectorGlyphLocalHit> hits) {
  const segs = <String, List<List<double>>>{
    '0': [
      [0, 0, 1, 0],
      [1, 0, 1, 1],
      [1, 1, 0, 1],
      [0, 1, 0, 0]
    ],
    '1': [
      [0.55, 0, 0.55, 1],
      [0.3, 0.8, 0.55, 1],
      [0.3, 0, 0.8, 0]
    ],
    '2': [
      [0, 0.8, 0.2, 1],
      [0.2, 1, 0.8, 1],
      [0.8, 1, 1, 0.75],
      [1, 0.75, 0, 0],
      [0, 0, 1, 0]
    ],
    '3': [
      [0, 1, 0.9, 1],
      [0.9, 1, 0.5, 0.55],
      [0.5, 0.55, 1, 0.35],
      [1, 0.35, 0.8, 0],
      [0.8, 0, 0, 0]
    ],
    '4': [
      [0.75, 0, 0.75, 1],
      [0.75, 1, 0, 0.35],
      [0, 0.35, 1, 0.35]
    ],
    '5': [
      [1, 1, 0, 1],
      [0, 1, 0, 0.55],
      [0, 0.55, 0.85, 0.55],
      [0.85, 0.55, 1, 0.25],
      [1, 0.25, 0.75, 0],
      [0.75, 0, 0, 0]
    ],
    '6': [
      [0.85, 1, 0.2, 1],
      [0.2, 1, 0, 0.5],
      [0, 0.5, 0, 0.15],
      [0, 0.15, 0.85, 0.15],
      [0.85, 0.15, 0.85, 0.55],
      [0.85, 0.55, 0, 0.55]
    ],
    '7': [
      [0, 1, 1, 1],
      [1, 1, 0.35, 0]
    ],
    '8': [
      [0, 0, 1, 0],
      [1, 0, 1, 1],
      [1, 1, 0, 1],
      [0, 1, 0, 0],
      [0, 0.52, 1, 0.52]
    ],
    '9': [
      [1, 0.5, 0.15, 0.5],
      [0.15, 0.5, 0.15, 1],
      [0.15, 1, 1, 1],
      [1, 1, 1, 0],
      [1, 0, 0.2, 0]
    ],
  };
  final out = <List<Offset>>[];
  for (final h in hits) {
    final s = h.digits;
    if (s.isEmpty) continue;
    final totalW = (h.maxX - h.minX).abs();
    final totalH = (h.maxY - h.minY).abs();
    if (totalW <= 0 || totalH <= 0) continue;
    final cellW = totalW / s.length;
    final padX = cellW * 0.14;
    final dw = cellW - padX * 2;
    for (var i = 0; i < s.length; i++) {
      final list = segs[s[i]];
      if (list == null) continue;
      final ox = h.minX + i * cellW + padX;
      for (final seg in list) {
        out.add([
          Offset(ox + seg[0] * dw, h.minY + seg[1] * totalH),
          Offset(ox + seg[2] * dw, h.minY + seg[3] * totalH),
        ]);
      }
    }
  }
  return out;
}
