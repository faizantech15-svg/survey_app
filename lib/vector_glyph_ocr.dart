import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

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
  const _CachedOcrResult({required this.scaleKey, required this.hits});

  final double scaleKey;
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
    final cached = _cache[ds];
    if (cached != null && (cached.scaleKey - scaleKey).abs() < 1e-9) {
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
    _cache[ds] = _CachedOcrResult(scaleKey: scaleKey, hits: hits);
    return hits;
  }

  static List<VectorGlyphLocalHit> extractLocalHitsFromDataset(
    CompactVectorDataset ds, {
    double? metersPerLocalUnit,
  }) {
    if (ds.lod0.lineCount == 0) return const [];
    final scaleKey = _effectiveScaleKey(ds, metersPerLocalUnit);
    final cached = _cache[ds];
    if (cached != null && (cached.scaleKey - scaleKey).abs() < 1e-9) {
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
    _cache[ds] = _CachedOcrResult(scaleKey: scaleKey, hits: hits);
    return hits;
  }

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
  final lineCount = input.lineStarts.length > 1 ? input.lineStarts.length - 1 : 0;
  final samples = <double>[];
  final step = math.max(1, lineCount ~/ 8000);
  for (var i = 0; i < lineCount && samples.length < 2400; i += step) {
    final s = input.lineStarts[i];
    final e = input.lineStarts[i + 1];
    if (e - s < 2 || e - s > 64) continue;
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
    if (span > 50000.0 && q35 >= 250.0) return 0.001; // Millimeters
    if (span > 1000.0 && q35 >= 4.5 && q35 <= 60.0) return 0.3048; // Feet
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

  // 1. Collect stroke polylines (retaining horizontal, vertical, and rotated strokes).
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
    if (maxDimM < 0.06 || wM > 28.0 || hM > 28.0) continue;

    final s = starts[i];
    final e = starts[i + 1];
    if (e - s < 2 || e - s > 256) continue;

    var pathLenM = 0.0;
    var px = verts[s * 2];
    var py = verts[s * 2 + 1];
    for (var v = s + 1; v < e; v++) {
      final nx = verts[v * 2];
      final ny = verts[v * 2 + 1];
      final dx = (nx - px) * mPerDegLon;
      final dy = (ny - py) * yScale;
      pathLenM += math.sqrt(dx * dx + dy * dy);
      if (pathLenM > 65.0) break;
      px = nx;
      py = ny;
    }
    if (pathLenM > 65.0 || pathLenM < 0.06) continue;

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

  // Process largest strokes first so small bars/loops attach to main digit bodies.
  strokes.sort((a, b) => (b.wM + b.hM).compareTo(a.wM + a.hM));

  // 2. Orientation-invariant stroke merging into single-digit _GlyphBoxes.
  const cellMeters = 24.0;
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
          // Strokes of the same digit must touch/overlap tightly in BOTH axes
          // so rotated/vertical stacked digits never merge together.
          if (gapXM > refSize * 0.08 || gapYM > refSize * 0.08) continue;

          final combW =
              (math.max(g.maxX, st.maxX) - math.min(g.minX, st.minX)) *
                  mPerDegLon;
          final combH =
              (math.max(g.maxY, st.maxY) - math.min(g.minY, st.minY)) * yScale;
          final combMax = math.max(combW, combH);
          if (combMax > 24.0 || combMax > refSize * 1.32) continue;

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

  // Reject single-segment diagonal/horizontal noise while keeping valid digits.
  final glyphs = <_GlyphBox>[];
  for (final g in rawGlyphs) {
    if (g.maxDimM < 0.18 || g.wM > 24.0 || g.hM > 24.0) continue;
    final minDim = math.min(g.wM, g.hM);
    final maxDim = math.max(g.wM, g.hM);
    if (g.strokes.length == 1 && (g.strokes[0].endV - g.strokes[0].startV) == 2) {
      // Allow 2-point straight stems (vertical or rotated '1') only if narrow.
      final ratio = minDim / math.max(1e-6, maxDim);
      if (ratio >= 0.34) continue;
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
          if (sizeRatio < 0.42 || sizeRatio > 2.35) continue;
          out.add(cand);
        }
      }
    }
    return out;
  }

  for (final head in glyphs) {
    if (head.visited) continue;
    head.visited = true;
    final chain = <_GlyphBox>[head];

    // Pick closest compatible neighbor at ANY angle (0..360 deg) to seed baseline.
    final seedRadius = head.maxDimM * 1.85;
    _GlyphBox? firstPartner;
    var bestPartnerDist = double.infinity;
    for (final cand in findCandidatesNear(head, seedRadius)) {
      final dxM = (cand.midX - head.midX) * mPerDegLon;
      final dyM = (cand.midY - head.midY) * yScale;
      final d = math.sqrt(dxM * dxM + dyM * dyM);
      final avgS = (head.maxDimM + cand.maxDimM) * 0.5;
      if (d < avgS * 0.25 || d > avgS * 1.75) continue;
      if (d < bestPartnerDist) {
        bestPartnerDist = d;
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

      // Extend forward (+u) and backward (-u) along the collinear baseline up to 6 digits.
      for (final dir in const [1.0, -1.0]) {
        while (chain.length < 6) {
          final anchor = dir > 0 ? chain.last : chain.first;
          final vx = ux * dir;
          final vy = uy * dir;
          _GlyphBox? bestNext;
          var bestScore = double.infinity;

          for (final cand in findCandidatesNear(anchor, anchor.maxDimM * 1.85)) {
            final avgS = (anchor.maxDimM + cand.maxDimM) * 0.5;
            final dxM = (cand.midX - anchor.midX) * mPerDegLon;
            final dyM = (cand.midY - anchor.midY) * yScale;
            final proj = dxM * vx + dyM * vy;
            final perp = (dxM * vy - dyM * vx).abs();
            if (proj < avgS * 0.28 || proj > avgS * 1.72) continue;
            if (perp > avgS * 0.45) continue;
            final score = proj + perp * 2.4;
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

      // Compute exact 2D PCA baseline axis across all glyphs in the chain.
      if (chain.length >= 2) {
        final pca = _computeBaselinePca(chain, mPerDegLon, yScale);
        ux = pca.ux;
        uy = pca.uy;
      }
      // Standard CAD reading direction: left-to-right if non-vertical,
      // or bottom-to-top if vertical (90 deg).
      if (ux < -0.18 || (ux.abs() <= 0.18 && uy < 0)) {
        ux = -ux;
        uy = -uy;
        chain.setAll(0, chain.reversed.toList(growable: false));
      }
    }

    var angleRad = math.atan2(uy, ux);
    // Classify chain upright at (ux, uy); if rotated near vertical or upside down,
    // also compare rotated orientation if initial confidence is weak.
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
      // Single rotated glyph: check 90-deg and -90-deg upright hypotheses.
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

  // Align PCA vector with chain start->end direction.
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
  });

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
    // Rotate glyph points into upright baseline-aligned local meter coords (rx, ry).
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
    final g15 = Uint8List(225);

    var totalLen = 0.0;
    var topLen = 0.0;
    var botLen = 0.0;
    var leftLen = 0.0;
    var rightLen = 0.0;
    var tlLen = 0.0;
    var trLen = 0.0;
    var blLen = 0.0;
    var brLen = 0.0;
    var flatBotLen = 0.0;
    var flatTopLen = 0.0;

    (double, double) toNorm(int v) {
      final dx = (verts[v * 2] - cx) * mPerDegLon;
      final dy = (verts[v * 2 + 1] - cy) * yScale;
      final rx = dx * ux + dy * uy;
      final ry = -dx * uy + dy * ux;
      return ((rx - rMinX) / rotW, (ry - rMinY) / rotH);
    }

    for (final st in g.strokes) {
      final s = st.startV;
      final e = st.endV;
      for (var v = s + 1; v < e; v++) {
        final (ax, ay) = toNorm(v - 1);
        final (bx, by) = toNorm(v);

        final segLen = math.sqrt((bx - ax) * (bx - ax) + (by - ay) * (by - ay));
        if (segLen > 0) {
          final mx = (ax + bx) * 0.5;
          final my = (ay + by) * 0.5;
          totalLen += segLen;
          if (my > 0.62) topLen += segLen;
          if (my < 0.38) botLen += segLen;
          if (mx < 0.38) leftLen += segLen;
          if (mx > 0.62) rightLen += segLen;
          if (mx < 0.45 && my > 0.55) tlLen += segLen;
          if (mx > 0.55 && my > 0.55) trLen += segLen;
          if (mx < 0.45 && my < 0.45) blLen += segLen;
          if (mx > 0.55 && my < 0.45) brLen += segLen;
          if (ay < 0.16 && by < 0.16) flatBotLen += segLen;
          if (ay > 0.84 && by > 0.84) flatTopLen += segLen;
        }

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
          g15,
          15,
          1,
          (ax * 12.0).round().clamp(0, 12),
          ((1.0 - ay) * 12.0).round().clamp(0, 12),
          (bx * 12.0).round().clamp(0, 12),
          ((1.0 - by) * 12.0).round().clamp(0, 12),
          bridgeDiagonals: true,
        );
      }

      if (e - s >= 4) {
        final (fx, fy) = toNorm(s);
        final (lx, ly) = toNorm(e - 1);
        final gapSq = (fx - lx) * (fx - lx) + (fy - ly) * (fy - ly);
        if (gapSq > 0 && gapSq <= 0.012) {
          _drawSeg(
            g15,
            15,
            1,
            (fx * 12.0).round().clamp(0, 12),
            ((1.0 - fy) * 12.0).round().clamp(0, 12),
            (lx * 12.0).round().clamp(0, 12),
            ((1.0 - ly) * 12.0).round().clamp(0, 12),
            bridgeDiagonals: true,
          );
        }
      }
    }

    var gPixels = 0;
    for (var i = 0; i < 81; i++) {
      if (g9[i] != 0) gPixels++;
    }
    if (gPixels == 0) {
      return (ascii: '1', display: '1', confidence: 0.45);
    }

    final gDt = _distanceTransform9(g9);
    final holeCys = _findHoleCys15(g15);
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
    final tlFrac = tlLen * invTotal;
    final trFrac = trLen * invTotal;
    final blFrac = blLen * invTotal;
    final brFrac = brLen * invTotal;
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

      switch (p.ascii) {
        case '0':
          if (holeCount == 1 && centerHole && quadBalanced) {
            cost -= 0.45;
          } else {
            if (holeCount == 0) cost += 0.75;
            if (!quadBalanced) cost += 0.55; // Open-tail digits (like ८) are asymmetric.
            if (holeCount >= 2) cost += 0.55;
          }
          break;
        case '1':
          if (p.isDevanagari) {
            // Bihar cadastral १ has an upper-left loop/hook + descending stem.
            if (topHole && botFrac < topFrac * 1.1 && blFrac < 0.15) {
              cost -= 0.35;
            }
            if (aspect >= 0.30 && aspect <= 0.68 && blFrac < 0.18) {
              cost -= 0.15;
            }
          } else if (aspect < 0.42) {
            cost -= 0.30;
          }
          if (aspect > 0.82) cost += 0.48;
          if (holeCount >= 2) cost += 0.70;
          break;
        case '2':
          if (p.isDevanagari) {
            if (flatBotFrac > 0.22) cost += 0.30;
            if (trFrac < 0.08) cost += 0.45;
            if (brFrac < 0.08) cost += 0.25;
          } else {
            if (flatBotFrac >= 0.20) cost -= 0.25;
            if (holeCount >= 2) cost += 0.60;
          }
          break;
        case '3':
          if (rightFrac > leftFrac * 1.25) {
            cost -= 0.22;
          } else if (leftFrac > rightFrac) {
            cost += 0.45;
          }
          if (holeCount >= 2) cost += 0.55;
          break;
        case '4':
          if (holeCount == 1 && holeCys.first <= 0.58) cost -= 0.22;
          if (holeCount >= 2) cost += 0.45;
          break;
        case '5':
          if (!p.isDevanagari && flatTopFrac >= 0.18) cost -= 0.20;
          if (holeCount >= 2) cost += 0.55;
          break;
        case '6':
          if (p.isDevanagari) {
            if (leftFrac > rightFrac * 1.15) cost -= 0.20;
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
            if (flatTopFrac >= 0.18 && brFrac < 0.12) {
              cost -= 0.32;
            } else {
              cost += 0.25;
            }
            if (holeCount >= 1) cost += 0.55;
          } else {
            if (botFrac > topFrac * 1.05) cost -= 0.20;
            if (flatTopFrac > 0.26) cost += 0.40;
          }
          break;
        case '8':
          if (p.isDevanagari) {
            // Devanagari ८: open curved hook OR top-curl with open tail (sparse top-right/quad asymmetric).
            if (!quadBalanced && (trFrac < 0.22 || brFrac < 0.18) && leftFrac > 0.24) {
              cost -= 0.35;
            }
            if (holeCount == 0 && leftFrac > 0.26 && botFrac > 0.24) {
              cost -= 0.22;
            }
            if (quadBalanced && holeCount == 1 && centerHole) {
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
          if (holeCount == 1 && topHole && !botHole) {
            cost -= 0.32;
          } else if (botHole && !topHole) {
            cost += 0.50;
          }
          if (topFrac > botFrac * 1.15) cost -= 0.10;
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

  static List<double> _findHoleCys15(Uint8List g15) {
    final vis = Uint8List(225);
    final q = Int32List(225);
    var head = 0;
    var tail = 0;

    vis[0] = 1;
    q[tail++] = 0;
    while (head < tail) {
      final idx = q[head++];
      final r = idx ~/ 15;
      final c = idx % 15;
      if (r > 0) {
        final n = idx - 15;
        if (g15[n] == 0 && vis[n] == 0) {
          vis[n] = 1;
          q[tail++] = n;
        }
      }
      if (r < 14) {
        final n = idx + 15;
        if (g15[n] == 0 && vis[n] == 0) {
          vis[n] = 1;
          q[tail++] = n;
        }
      }
      if (c > 0) {
        final n = idx - 1;
        if (g15[n] == 0 && vis[n] == 0) {
          vis[n] = 1;
          q[tail++] = n;
        }
      }
      if (c < 14) {
        final n = idx + 1;
        if (g15[n] == 0 && vis[n] == 0) {
          vis[n] = 1;
          q[tail++] = n;
        }
      }
    }

    final holeCys = <double>[];
    for (var r = 1; r <= 13; r++) {
      for (var c = 1; c <= 13; c++) {
        final start = r * 15 + c;
        if (g15[start] != 0 || vis[start] != 0) continue;
        head = 0;
        tail = 0;
        vis[start] = 1;
        q[tail++] = start;
        var sumR = 0.0;
        var area = 0;
        while (head < tail) {
          final idx = q[head++];
          final cr = idx ~/ 15;
          final cc = idx % 15;
          sumR += cr;
          area++;
          if (cr > 1) {
            final n = idx - 15;
            if (g15[n] == 0 && vis[n] == 0) {
              vis[n] = 1;
              q[tail++] = n;
            }
          }
          if (cr < 13) {
            final n = idx + 15;
            if (g15[n] == 0 && vis[n] == 0) {
              vis[n] = 1;
              q[tail++] = n;
            }
          }
          if (cc > 1) {
            final n = idx - 1;
            if (g15[n] == 0 && vis[n] == 0) {
              vis[n] = 1;
              q[tail++] = n;
            }
          }
          if (cc < 13) {
            final n = idx + 1;
            if (g15[n] == 0 && vis[n] == 0) {
              vis[n] = 1;
              q[tail++] = n;
            }
          }
        }
        if (area >= 2) {
          holeCys.add(1.0 - (sumR / area - 1.0) / 12.0);
        }
      }
    }
    return holeCys;
  }

  static _DigitProto _makeProto(
    String ascii,
    String display,
    bool isDevanagari,
    List<List<double>> strokes,
  ) {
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
    );
  }

  static List<_DigitProto> _buildProtos() => [
        // 0 & ०
        _makeProto('0', '0', false, [
          [0.5, 0.95, 0.18, 0.82, 0.12, 0.50, 0.18, 0.18, 0.50, 0.05, 0.82, 0.18, 0.88, 0.50, 0.82, 0.82, 0.50, 0.95]
        ]),
        _makeProto('0', '०', true, [
          [0.5, 0.92, 0.15, 0.78, 0.08, 0.50, 0.15, 0.22, 0.50, 0.08, 0.85, 0.22, 0.92, 0.50, 0.85, 0.78, 0.50, 0.92]
        ]),
        // 1 & १ (Bihar cadastral loop+stem & open hook+stem)
        _makeProto('1', '1', false, [
          [0.25, 0.78, 0.55, 0.95, 0.55, 0.05],
          [0.20, 0.05, 0.85, 0.05],
        ]),
        _makeProto('1', '१', true, [
          [0.65, 0.76, 0.42, 0.95, 0.16, 0.78, 0.36, 0.56, 0.65, 0.76, 0.74, 0.42, 0.74, 0.05]
        ]),
        _makeProto('1', '१', true, [
          [0.56, 0.72, 0.32, 0.94, 0.14, 0.74, 0.34, 0.52, 0.60, 0.68, 0.72, 0.34, 0.86, 0.06]
        ]),
        _makeProto('1', '१', true, [
          [0.18, 0.62, 0.38, 0.92, 0.68, 0.78, 0.68, 0.05]
        ]),
        // 2 & २
        _makeProto('2', '2', false, [
          [0.15, 0.74, 0.35, 0.94, 0.72, 0.92, 0.86, 0.70, 0.55, 0.42, 0.14, 0.06, 0.88, 0.06]
        ]),
        _makeProto('2', '२', true, [
          [0.22, 0.70, 0.48, 0.95, 0.80, 0.76, 0.74, 0.52, 0.32, 0.42, 0.18, 0.56, 0.40, 0.34, 0.86, 0.05]
        ]),
        _makeProto('2', '२', true, [
          [0.35, 0.88, 0.16, 0.68, 0.38, 0.48, 0.76, 0.66, 0.58, 0.92, 0.25, 0.78, 0.35, 0.42, 0.88, 0.05]
        ]),
        // 3 & ३
        _makeProto('3', '3', false, [
          [0.18, 0.84, 0.55, 0.95, 0.84, 0.78, 0.46, 0.52, 0.86, 0.28, 0.55, 0.05, 0.16, 0.16]
        ]),
        _makeProto('3', '३', true, [
          [0.18, 0.84, 0.55, 0.95, 0.82, 0.76, 0.42, 0.54, 0.84, 0.32, 0.46, 0.14, 0.84, 0.04]
        ]),
        // 4 & ४
        _makeProto('4', '4', false, [
          [0.72, 0.05, 0.72, 0.95, 0.12, 0.34, 0.90, 0.34]
        ]),
        _makeProto('4', '4', false, [
          [0.20, 0.95, 0.20, 0.38, 0.88, 0.38],
          [0.72, 0.95, 0.72, 0.05],
        ]),
        _makeProto('4', '४', true, [
          [0.16, 0.94, 0.42, 0.50, 0.78, 0.32, 0.48, 0.10, 0.20, 0.32, 0.55, 0.52, 0.84, 0.94]
        ]),
        // 5 & ५
        _makeProto('5', '5', false, [
          [0.84, 0.94, 0.22, 0.94, 0.20, 0.54, 0.76, 0.48, 0.86, 0.22, 0.48, 0.05, 0.16, 0.16]
        ]),
        _makeProto('5', '५', true, [
          [0.20, 0.94, 0.20, 0.46, 0.50, 0.32, 0.80, 0.52, 0.80, 0.82, 0.80, 0.05]
        ]),
        // 6 & ६
        _makeProto('6', '6', false, [
          [0.74, 0.86, 0.45, 0.95, 0.16, 0.58, 0.16, 0.18, 0.52, 0.05, 0.86, 0.22, 0.52, 0.48, 0.16, 0.32]
        ]),
        _makeProto('6', '६', true, [
          [0.80, 0.84, 0.42, 0.95, 0.16, 0.74, 0.56, 0.52, 0.16, 0.28, 0.52, 0.08, 0.84, 0.16]
        ]),
        // 7 & ७
        _makeProto('7', '7', false, [
          [0.14, 0.94, 0.88, 0.94, 0.34, 0.05]
        ]),
        _makeProto('7', '७', true, [
          [0.20, 0.92, 0.16, 0.42, 0.50, 0.08, 0.84, 0.38, 0.68, 0.68, 0.44, 0.46]
        ]),
        _makeProto('7', '७', true, [
          [0.38, 0.36, 0.18, 0.20, 0.48, 0.06, 0.74, 0.28, 0.52, 0.42, 0.26, 0.32, 0.50, 0.55, 0.84, 0.92]
        ]),
        // 8 & ८ (closed figure-8 + Bihar open hook & top-loop open-tail ८)
        _makeProto('8', '8', false, [
          [0.50, 0.52, 0.20, 0.74, 0.50, 0.95, 0.80, 0.74, 0.50, 0.52, 0.16, 0.26, 0.50, 0.05, 0.84, 0.26, 0.50, 0.52]
        ]),
        _makeProto('8', '८', true, [
         [0.36, 0.92, 0.18, 0.62, 0.18, 0.24, 0.48, 0.06, 0.84, 0.22, 0.78, 0.46]
        ]),
        _makeProto('8', '८', true, [
         [0.65, 0.92, 0.28, 0.66, 0.18, 0.34, 0.36, 0.08, 0.72, 0.12, 0.86, 0.34]
        ]),
        _makeProto('8', '८', true, [
         [0.54, 0.68, 0.38, 0.92, 0.18, 0.76, 0.36, 0.58, 0.54, 0.68, 0.20, 0.36, 0.36, 0.08, 0.78, 0.14, 0.88, 0.36]
        ]),
        // 9 & ९
        _makeProto('9', '9', false, [
         [0.82, 0.68, 0.50, 0.95, 0.16, 0.76, 0.50, 0.50, 0.84, 0.70, 0.82, 0.22, 0.46, 0.05, 0.18, 0.16]
        ]),
        _makeProto('9', '९', true, [
         [0.42, 0.68, 0.66, 0.84, 0.36, 0.95, 0.16, 0.72, 0.44, 0.50, 0.78, 0.64, 0.72, 0.26, 0.56, 0.05]
        ]),
      ];
}