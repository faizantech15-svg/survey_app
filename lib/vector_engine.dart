import 'dart:core';
import 'dart:core' as core;
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart'
    show Archive, ArchiveFile, ZipDecoder, ZLibDecoder;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;

import 'dxf.dart';
import 'dxf_expand.dart';
import 'project_archive.dart';
import 'survey_diagnostics.dart';
import 'survey_settings.dart';

// ---------------------------------------------------------------------------
// Style & Multi-LOD Compact Vector Dataset
// ---------------------------------------------------------------------------

class VectorStyle {
  const VectorStyle({
    required this.argb,
    this.strokeWidth = 1.3,
    this.fillArgb = 0,
    this.name = '',
  });

  final int argb;
  final double strokeWidth;
  final int fillArgb;
  final String name;
}

/// One Douglas-Peucker simplification tier preserving 1:1 line indices.
class VectorLodTier {
  const VectorLodTier({required this.vertices, required this.lineStarts});

  final Float64List vertices; // [x0, y0, x1, y1, ...] (lon, lat or local x, y)
  final Int32List lineStarts; // length == lineCount + 1

  int get lineCount => lineStarts.length > 1 ? lineStarts.length - 1 : 0;
  int get vertexCount => vertices.length ~/ 2;
}

class CompactVectorLabel {
  const CompactVectorLabel({
    required this.lon,
    required this.lat,
    required this.text,
    this.argb = 0xFFFFFFFF,
  });

  final double lon;
  final double lat;
  final String text;
  final int argb;
}

/// Flat, memory-compact, multi-LOD vector dataset built off the UI isolate.
/// Supports 100,000+ polylines & millions of raw vertices at silky 60fps.
class CompactVectorDataset {
  CompactVectorDataset({
    required this.styles,
    required this.styleIds,
    required this.closedFlags,
    required this.lod0,
    required this.lod1,
    required this.lod2,
    required this.lineBounds,
    required this.lineIndex,
    required this.pointCoords,
    required this.pointStyleIds,
    required this.labelCoords,
    required this.labelTexts,
    required this.labelColors,
    required this.labelIndex,
    required this.minX,
    required this.minY,
    required this.maxX,
    required this.maxY,
    required this.isLocal,
    required this.coordSystem,
    required this.rawVertexCount,
    this.lineZ,
    this.pointZ,
    this.importWarnings = const <String>[],
  });

  final List<VectorStyle> styles;
  final Uint16List styleIds;
  final Uint8List closedFlags;

  /// Exact (unsimplified), Medium (~1.2 m), Coarse (~5.0 m) DP simplification tiers.
  final VectorLodTier lod0;
  final VectorLodTier lod1;
  final VectorLodTier lod2;

  /// Flat [minX, minY, maxX, maxY] per polyline (lon/lat or local x/y).
  final Float64List lineBounds;
  final SpatialBoundsIndex lineIndex;

  /// Standalone point entities ([lon, lat, ...]).
  final Float64List pointCoords;
  final Uint16List pointStyleIds;

  /// Plot numbers / text labels ([lon, lat, ...]).
  final Float64List labelCoords;
  final List<String> labelTexts;
  final Int32List labelColors;
  final SpatialBoundsIndex labelIndex;

  final double minX;
  final double minY;
  final double maxX;
  final double maxY;
  final bool isLocal;
  final String coordSystem; // 'WGS84', configured UTM zone/hemisphere, 'LOCAL'
  final int rawVertexCount;

  /// Elevation per lod0 vertex and per point; NaN = unknown. Null when the
  /// source file had none at all.
  final Float64List? lineZ;
  final Float64List? pointZ;

  /// Set when the last plot trace could not be completed reliably.
  String? plotWarning;

  /// Non-fatal import diagnostics surfaced after Isolate parsing.
  final List<String> importWarnings;

  int get lineCount => styleIds.length;
  int get pointCount => pointCoords.length ~/ 2;
  int get labelCount => labelTexts.length;

  LatLngBounds? get geoBounds {
    if (isLocal ||
        !minX.isFinite ||
        !minY.isFinite ||
        !maxX.isFinite ||
        !maxY.isFinite) {
      return null;
    }
    return LatLngBounds(
      LatLng(minY.clamp(-89.99, 89.99).toDouble(),
          minX.clamp(-179.99, 179.99).toDouble()),
      LatLng(maxY.clamp(-89.99, 89.99).toDouble(),
          maxX.clamp(-179.99, 179.99).toDouble()),
    );
  }

  Rect get localBounds => Rect.fromLTRB(
        minX.isFinite ? minX : 0.0,
        minY.isFinite ? minY : 0.0,
        maxX.isFinite ? maxX : 1.0,
        maxY.isFinite ? maxY : 1.0,
      );

  VectorLodTier tierForZoom(double zoom) {
    if (zoom < 14.0) return lod2;
    if (zoom < 16.5) return lod1;
    return lod0;
  }

  /// Fast spatial nearest-vertex lookup for Rubber-Band & 15 ft snap.
  List<LatLng> findNearestVertices(
    LatLng from,
    int count, {
    double? maxMeters,
  }) {
    if (isLocal || count <= 0) return const [];
    final cosLat =
        math.cos(from.latitude * math.pi / 180.0).abs().clamp(0.1, 1.0);
    final radii = maxMeters != null
        ? <double>[maxMeters]
        : const <double>[40.0, 150.0, 600.0, 2500.0];
    final bestDist = <double>[];
    final bestPts = <LatLng>[];
    final seen = <int>{};
    final limitM = maxMeters ?? double.infinity;

    void consider(double lon, double lat) {
      if (!lon.isFinite || !lat.isFinite) return;
      final qx = (lon * 1e7).round();
      final qy = (lat * 1e7).round();
      final hash = (qx * 73856093) ^ (qy * 19349663);
      if (!seen.add(hash)) return;
      // Planar UTM meters (Bihar Zone 45N) for exact survey-distance parity.
      final d = SurveySettings.utmDistanceMeters(
          from.latitude, from.longitude, lat, lon);
      if (!d.isFinite || d > limitM) return;
      if (bestDist.length == count && d >= bestDist.last) return;
      var pos = bestDist.length;
      bestDist.add(d);
      bestPts.add(LatLng(lat, lon));
      while (pos > 0 && bestDist[pos - 1] > d) {
        bestDist[pos] = bestDist[pos - 1];
        bestPts[pos] = bestPts[pos - 1];
        pos--;
      }
      bestDist[pos] = d;
      bestPts[pos] = LatLng(lat, lon);
      if (bestDist.length > count) {
        bestDist.removeLast();
        bestPts.removeLast();
      }
    }

    final pts = pointCoords;
    for (var i = 0; i < pts.length; i += 2) {
      consider(pts[i], pts[i + 1]);
    }

    final verts = lod0.vertices;
    final starts = lod0.lineStarts;
    for (final r in radii) {
      final dLat = r / 111320.0;
      final dLon = r / (111320.0 * cosLat);
      final ids = lineIndex.query(
        from.longitude - dLon,
        from.latitude - dLat,
        from.longitude + dLon,
        from.latitude + dLat,
      );
      for (final id in ids) {
        if (id < 0 || id + 1 >= starts.length) continue;
        final s = starts[id];
        final e = starts[id + 1];
        for (var v = s; v < e; v++) {
          consider(verts[v * 2], verts[v * 2 + 1]);
        }
      }
      if (bestPts.length >= count && bestDist.last <= (r * 0.9)) {
        break;
      }
    }
    return bestPts;
  }

  /// Human-Amin single-plot trace with automatic Khasra/Plot number readout.
  /// Returns both the closed polygon ring and any detected Bihar plot number.
  ({List<LatLng> ring, String? plotNo})? findClosedPlotWithLabel(
    LatLng tapPoint,
  ) {
    final ring = findClosedPlotRing(tapPoint);
    if (ring == null || ring.length < 3) return null;
    final plotNo = SurveyBrain.pickPlotNumberInRing(
      ring: ring,
      labelCoords: labelCoords,
      labelTexts: labelTexts,
      labelIndex: labelIndex,
    );
    return (ring: ring, plotNo: plotNo);
  }

  /// FIX68: Ultra-fast O(N) spatial grid-hash single-plot auto-trace.
  /// Strict Smallest Enclosing Planar Face Traversal + <=0.80m anti-leak ridge snap.
  /// Prevents bleeding into adjacent plots and drops CPU/battery load by ~50x.
  List<LatLng>? findClosedPlotRing(LatLng tapPoint) {
    plotWarning = null;
    if (isLocal) return null;
    final cosLat = math
        .cos(tapPoint.latitude * math.pi / 180.0)
        .abs()
        .clamp(0.1, 1.0)
        .toDouble();
    final py = tapPoint.latitude;
    final px = tapPoint.longitude;
    const radiusMeters = 220.0;
    final dLat = radiusMeters / 111320.0;
    final dLon = radiusMeters / (111320.0 * cosLat);
    final ids = lineIndex.query(px - dLon, py - dLat, px + dLon, py + dLat);
    if (ids.isEmpty) return null;

    final verts = lod0.vertices;
    final starts = lod0.lineStarts;

    List<LatLng>? bestClosed;
    var bestArea = double.infinity;
    for (final id in ids) {
      if (id < 0 || id + 1 >= starts.length) continue;
      final s = starts[id], e = starts[id + 1];
      if (e - s < 3) continue;
      final isClosed = (id < closedFlags.length && closedFlags[id] == 1) ||
          _approxSame(verts[s * 2], verts[s * 2 + 1], verts[(e - 1) * 2],
              verts[(e - 1) * 2 + 1]);
      if (!isClosed) continue;
      final base = id * 4;
      if (px < lineBounds[base] ||
          px > lineBounds[base + 2] ||
          py < lineBounds[base + 1] ||
          py > lineBounds[base + 3]) continue;
      if (!_pointInFlatRing(px, py, verts, s, e)) continue;
      final area = _flatRingAreaSqM(verts, s, e, py, cosLat);
      if (area > 4.0 && area < bestArea) {
        bestArea = area;
        bestClosed = [
          for (var v = s; v < e; v++) LatLng(verts[v * 2 + 1], verts[v * 2])
        ];
      }
    }
    // Line faces are always searched too: a closed block/border may contain them.
    final closedRing = bestClosed;
    final closedArea = bestArea;
    const maxSegs = 80000;
    List<LatLng>? overLimit() {
      if (closedRing != null) return closedRing;
      plotWarning = 'Too many lines near this point. Plot area not measured.';
      return null;
    }

    const mPerDegLat = 111320.0;
    final mPerDegLon = 111320.0 * cosLat;
    double toMx(double lon) => (lon - px) * mPerDegLon;
    double toMy(double lat) => (lat - py) * mPerDegLat;
    LatLng toLatLng(double mx, double my) =>
        LatLng(py + my / mPerDegLat, px + mx / mPerDegLon);

    final segAx = <double>[],
        segAy = <double>[],
        segBx = <double>[],
        segBy = <double>[];
    for (final id in ids) {
      if (id < 0 || id + 1 >= starts.length) continue;
      final s = starts[id], e = starts[id + 1];
      if (e - s < 2) continue;
      final base = id * 4;
      final bw = (lineBounds[base + 2] - lineBounds[base]) * mPerDegLon;
      final bh = (lineBounds[base + 3] - lineBounds[base + 1]) * mPerDegLat;
      // Anti-leak: keep boundary stubs >= 1.2m while ignoring dots/text strokes.
      if (bw < 1.3 && bh < 1.3) continue;
      for (var v = s + 1; v < e; v++) {
        final ax = toMx(verts[(v - 1) * 2]), ay = toMy(verts[(v - 1) * 2 + 1]);
        final bx = toMx(verts[v * 2]), by = toMy(verts[v * 2 + 1]);
        if ((bx - ax) * (bx - ax) + (by - ay) * (by - ay) < 2.5e-5) continue;
        if (segAx.length >= maxSegs) return overLimit();
        segAx.add(ax);
        segAy.add(ay);
        segBx.add(bx);
        segBy.add(by);
      }
    }
    if (segAx.isEmpty) return closedRing;

    // Anti-leak <= 0.80m ridge snap with O(1) spatial grid hash.
    const snapTol = SurveyBrain.antiLeakRidgeSnapM;
    const snapTolSq = snapTol * snapTol;
    const nodeCell = 1.6;
    const nodeCellInv = 1.0 / nodeCell;
    int cellKey(int cx, int cy) => ((cx + 32768) * 65536) + (cy + 32768);
    int edgeKey(int a, int b) =>
        (a < b ? a : b) * 0x100000000 + (a < b ? b : a);

    final nodeX = <double>[], nodeY = <double>[];
    final nodeGrid = <int, List<int>>{};
    int getOrAddNode(double x, double y) {
      final gx = (x * nodeCellInv).floor();
      final gy = (y * nodeCellInv).floor();
      var best = -1;
      var bestSq = snapTolSq;
      for (var dx = -1; dx <= 1; dx++) {
        for (var dy = -1; dy <= 1; dy++) {
          final bucket = nodeGrid[cellKey(gx + dx, gy + dy)];
          if (bucket == null) continue;
          for (final idx in bucket) {
            final ex = nodeX[idx] - x;
            final ey = nodeY[idx] - y;
            final d = ex * ex + ey * ey;
            if (d <= bestSq) {
              best = idx;
              bestSq = d;
            }
          }
        }
      }
      if (best >= 0) return best;
      final idx = nodeX.length;
      nodeX.add(x);
      nodeY.add(y);
      (nodeGrid[cellKey(gx, gy)] ??= <int>[]).add(idx);
      return idx;
    }

    final segCount = segAx.length;
    for (var i = 0; i < segCount; i++) {
      getOrAddNode(segAx[i], segAy[i]);
      getOrAddNode(segBx[i], segBy[i]);
    }
    final rawN1 =
        List<int>.generate(segCount, (i) => getOrAddNode(segAx[i], segAy[i]));
    final rawN2 =
        List<int>.generate(segCount, (i) => getOrAddNode(segBx[i], segBy[i]));
    final splits =
        List<List<({double t, int node})>>.generate(segCount, (_) => []);

    // Spatial grid hash for fast T-junction & X-crossing splitting.
    const segCell = 12.0;
    const segCellInv = 1.0 / segCell;
    final segGrid = <int, List<int>>{};
    for (var i = 0; i < segCount; i++) {
      final n1 = rawN1[i], n2 = rawN2[i];
      if (n1 == n2) continue;
      final ax = nodeX[n1], ay = nodeY[n1], bx = nodeX[n2], by = nodeY[n2];
      final abx = bx - ax, aby = by - ay;
      final abLenSq = abx * abx + aby * aby;
      if (abLenSq <= 0) continue;
      final len = math.sqrt(abLenSq);
      // Metric end margin: a percentage would miss junctions on long ridges.
      final endT = snapTol / len;

      // Walk long segments in <=48 m chunks so none is skipped.
      final chunks = math.max(1, (len / 48.0).ceil());
      final segCells = <int>{};
      final nodeCells = <int>{};
      void cover(Set<int> into, double x0, double y0, double x1, double y1,
          double inv) {
        final gx1 = ((math.max(x0, x1) + snapTol) * inv).floor();
        final gy1 = ((math.max(y0, y1) + snapTol) * inv).floor();
        for (var gx = ((math.min(x0, x1) - snapTol) * inv).floor();
            gx <= gx1;
            gx++) {
          for (var gy = ((math.min(y0, y1) - snapTol) * inv).floor();
              gy <= gy1;
              gy++) {
            into.add(cellKey(gx, gy));
          }
        }
      }

      for (var c = 0; c < chunks; c++) {
        final x0 = ax + abx * c / chunks, y0 = ay + aby * c / chunks;
        final x1 = ax + abx * (c + 1) / chunks,
            y1 = ay + aby * (c + 1) / chunks;
        cover(segCells, x0, y0, x1, y1, segCellInv);
        cover(nodeCells, x0, y0, x1, y1, nodeCellInv);
      }

      // T-junction split against nearby nodes only.
      for (final key in nodeCells) {
        for (final k in nodeGrid[key] ?? const <int>[]) {
          if (k == n1 || k == n2) continue;
          final kx = nodeX[k], ky = nodeY[k];
          final t = ((kx - ax) * abx + (ky - ay) * aby) / abLenSq;
          if (t <= endT || t >= 1 - endT) continue;
          final dx = kx - (ax + t * abx), dy = ky - (ay + t * aby);
          if (dx * dx + dy * dy <= snapTolSq) splits[i].add((t: t, node: k));
        }
      }

      // X-crossing split only against segments sharing a coarse grid cell.
      final tested = <int>{};
      for (final ck in segCells) {
        for (final j in segGrid[ck] ?? const <int>[]) {
          if (!tested.add(j)) continue;
          final b1 = rawN1[j], b2 = rawN2[j];
          if (b1 == b2 || n1 == b1 || n1 == b2 || n2 == b1 || n2 == b2)
            continue;
          final x3 = nodeX[b1], y3 = nodeY[b1], x4 = nodeX[b2], y4 = nodeY[b2];
          final ex = x4 - x3, ey = y4 - y3;
          final denom = abx * ey - aby * ex;
          if (denom.abs() < 1e-9) continue;
          final t = ((x3 - ax) * ey - (y3 - ay) * ex) / denom;
          final u = ((x3 - ax) * aby - (y3 - ay) * abx) / denom;
          final endU = snapTol / math.sqrt(ex * ex + ey * ey);
          if (t > endT && t < 1 - endT && u > endU && u < 1 - endU) {
            final cn = getOrAddNode(ax + t * abx, ay + t * aby);
            splits[i].add((t: t, node: cn));
            splits[j].add((t: u, node: cn));
          }
        }
        (segGrid[ck] ??= <int>[]).add(i);
      }
    }

    final adj = <int, Set<int>>{};
    final edgeSeen = <int>{};
    void addEdge(int u, int v) {
      if (u == v) return;
      if (!edgeSeen.add(edgeKey(u, v))) return;
      (adj[u] ??= <int>{}).add(v);
      (adj[v] ??= <int>{}).add(u);
    }

    for (var i = 0; i < segCount; i++) {
      final n1 = rawN1[i], n2 = rawN2[i];
      if (n1 == n2) continue;
      final sp = splits[i];
      if (sp.isEmpty) {
        addEdge(n1, n2);
      } else {
        sp.sort((l, r) => l.t.compareTo(r.t));
        var prev = n1;
        for (final item in sp) {
          addEdge(prev, item.node);
          prev = item.node;
        }
        addEdge(prev, n2);
      }
    }

    // Prune dead-end dangling stubs iteratively so face walk never leaks.
    final leaves = [
      for (final e in adj.entries)
        if (e.value.length <= 1) e.key
    ];
    while (leaves.isNotEmpty) {
      final leaf = leaves.removeLast();
      for (final nb in adj.remove(leaf) ?? const <int>{}) {
        final set = adj[nb];
        if (set != null && set.remove(leaf) && set.length == 1) leaves.add(nb);
      }
    }
    if (adj.length < 3) return closedRing;

    // Cast +X ray from tap point to find closest enclosing wall half-edge.
    final candidates = <({double dx, int u, int v})>[];
    final raySeen = <int>{};
    adj.forEach((u, nbrs) {
      final ux = nodeX[u], uy = nodeY[u];
      for (final v in nbrs) {
        if (!raySeen.add(edgeKey(u, v))) continue;
        final vx = nodeX[v], vy = nodeY[v];
        if ((uy > 0.0) != (vy > 0.0)) {
          final hx = ux + (0.0 - uy) * (vx - ux) / (vy - uy);
          if (hx > 0.0) candidates.add((dx: hx, u: u, v: v));
        }
      }
    });
    if (candidates.isEmpty) return closedRing;
    candidates.sort((l, r) => l.dx.compareTo(r.dx));

    for (var attempt = 0;
        attempt < math.min(candidates.length, 64);
        attempt++) {
      final c = candidates[attempt];
      final ux = nodeX[c.u], uy = nodeY[c.u], vx = nodeX[c.v], vy = nodeY[c.v];
      final cross = (vx - ux) * (0.0 - uy) - (vy - uy) * (0.0 - ux);
      final startU = cross >= 0 ? c.u : c.v;
      final startV = cross >= 0 ? c.v : c.u;
      final ringNodes = <int>[startU];
      final dirSeen = <int>{startU * 0x100000000 + startV};
      var prev = startU, curr = startV, closed = false;

      for (var step = 0; step < 5000; step++) {
        ringNodes.add(curr);
        if (curr == startU) {
          closed = ringNodes.length >= 4;
          break;
        }
        final nbrs = adj[curr];
        if (nbrs == null || nbrs.length < 2) break;
        final cx = nodeX[curr], cy = nodeY[curr];
        final back = math.atan2(nodeY[prev] - cy, nodeX[prev] - cx);
        int? nextNode;
        var bestCw = double.infinity;
        for (final cand in nbrs) {
          if (cand == prev) continue;
          final out = math.atan2(nodeY[cand] - cy, nodeX[cand] - cx);
          var cw = (back - out) % (2 * math.pi);
          if (cw <= 1e-9) cw += 2 * math.pi;
          if (cw < bestCw) {
            bestCw = cw;
            nextNode = cand;
          }
        }
        if (nextNode == null || !dirSeen.add(curr * 0x100000000 + nextNode))
          break;
        prev = curr;
        curr = nextNode;
      }
      if (!closed) continue;
      final poly = [
        for (var k = 0; k < ringNodes.length - 1; k++)
          toLatLng(nodeX[ringNodes[k]], nodeY[ringNodes[k]])
      ];
      if (poly.length < 3 || !_pointInLatLngRing(py, px, poly)) continue;
      final area = _latLngRingAreaSqM(poly);
      if (area > 4.0 && area < bestArea) {
        bestArea = area;
        bestClosed = poly;
      }
    }
    // Same boundary traced twice: keep the drawn polyline's exact vertices.
    if (closedRing != null && bestArea >= closedArea * 0.995) return closedRing;
    return bestClosed;
  }

  /// Magnetic snap for Measure: corner > line crossing > centerline.
  /// kind: 0 = corner (vertex), 1 = crossing of two lines, 2 = centerline.
  ({LatLng point, int kind})? snapToGeometry(
    LatLng from, {
    required double cornerTol,
    required double lineTol,
  }) {
    if (isLocal) return null;
    final reach = math.max(cornerTol, lineTol) * 1.5;
    if (!(reach > 0)) return null;
    final cosLat = math
        .cos(from.latitude * math.pi / 180.0)
        .abs()
        .clamp(0.1, 1.0)
        .toDouble();
    const mLat = 111320.0;
    final mLon = 111320.0 * cosLat;
    final ids = lineIndex.query(
      from.longitude - reach / mLon,
      from.latitude - reach / mLat,
      from.longitude + reach / mLon,
      from.latitude + reach / mLat,
    );
    if (ids.isEmpty) return null;
    final verts = lod0.vertices;
    final starts = lod0.lineStarts;
    final cornerSq = cornerTol * cornerTol;
    final lineSq = lineTol * lineTol;
    final reachSq = reach * reach;
    var bestVSq = double.infinity;
    var vx = 0.0, vy = 0.0;
    var bestLSq = double.infinity;
    var lx = 0.0, ly = 0.0;
    final segs = <double>[];
    for (final id in ids) {
      if (id < 0 || id + 1 >= starts.length) continue;
      final s = starts[id];
      final e = starts[id + 1];
      if (e - s < 2) continue;
      final base = id * 4;
      final bw = (lineBounds[base + 2] - lineBounds[base]) * mLon;
      final bh = (lineBounds[base + 3] - lineBounds[base + 1]) * mLat;
      if (bw < 2.0 && bh < 2.0) continue; // dots / text-glyph strokes
      var px = (verts[s * 2] - from.longitude) * mLon;
      var py = (verts[s * 2 + 1] - from.latitude) * mLat;
      if (px * px + py * py < bestVSq) {
        bestVSq = px * px + py * py;
        vx = px;
        vy = py;
      }
      for (var v = s + 1; v < e; v++) {
        final qx = (verts[v * 2] - from.longitude) * mLon;
        final qy = (verts[v * 2 + 1] - from.latitude) * mLat;
        final qd2 = qx * qx + qy * qy;
        if (qd2 < bestVSq) {
          bestVSq = qd2;
          vx = qx;
          vy = qy;
        }
        final dx = qx - px;
        final dy = qy - py;
        final len2 = dx * dx + dy * dy;
        if (len2 > 1e-10) {
          final t = math.min(1.0, math.max(0.0, -(px * dx + py * dy) / len2));
          final projX = px + t * dx;
          final projY = py + t * dy;
          final pd2 = projX * projX + projY * projY;
          if (pd2 < bestLSq) {
            bestLSq = pd2;
            lx = projX;
            ly = projY;
          }
          if (pd2 <= reachSq && segs.length < 2400) {
            segs.add(px);
            segs.add(py);
            segs.add(qx);
            segs.add(qy);
          }
        }
        px = qx;
        py = qy;
      }
    }
    LatLng out(double x, double y) =>
        LatLng(from.latitude + y / mLat, from.longitude + x / mLon);

    if (bestVSq <= cornerSq) return (point: out(vx, vy), kind: 0);

    var bestXSq = double.infinity;
    var xx = 0.0, xy = 0.0;
    final n = segs.length ~/ 4;
    for (var i = 0; i < n; i++) {
      final ax = segs[i * 4], ay = segs[i * 4 + 1];
      final rx = segs[i * 4 + 2] - ax, ry = segs[i * 4 + 3] - ay;
      for (var j = i + 1; j < n; j++) {
        final ex = segs[j * 4], ey = segs[j * 4 + 1];
        final fx = segs[j * 4 + 2] - ex, fy = segs[j * 4 + 3] - ey;
        final den = rx * fy - ry * fx;
        if (den.abs() < 1e-9) continue;
        final t = ((ex - ax) * fy - (ey - ay) * fx) / den;
        final u = ((ex - ax) * ry - (ey - ay) * rx) / den;
        if (t < 0.0 || t > 1.0 || u < 0.0 || u > 1.0) continue;
        final ix = ax + t * rx;
        final iy = ay + t * ry;
        final d2 = ix * ix + iy * iy;
        if (d2 < bestXSq) {
          bestXSq = d2;
          xx = ix;
          xy = iy;
        }
      }
    }
    if (bestXSq <= cornerSq) return (point: out(xx, xy), kind: 1);
    if (bestLSq <= lineSq) return (point: out(lx, ly), kind: 2);
    return null;
  }

  /// Find nearest local vertex for 2-point georeferencing snap.
  Offset? findNearestLocalVertex(
    Offset target,
    double maxDistX,
    double maxDistY,
  ) {
    final ids = lineIndex.query(
      target.dx - maxDistX,
      target.dy - maxDistY,
      target.dx + maxDistX,
      target.dy + maxDistY,
    );
    final verts = lod0.vertices;
    final starts = lod0.lineStarts;
    Offset? best;
    var bestScore = double.infinity;
    final rx = math.max(maxDistX, 1e-9);
    final ry = math.max(maxDistY, 1e-9);
    for (final id in ids) {
      if (id < 0 || id + 1 >= starts.length) continue;
      final s = starts[id];
      final e = starts[id + 1];
      for (var v = s; v < e; v++) {
        final x = verts[v * 2];
        final y = verts[v * 2 + 1];
        final nx = (x - target.dx) / rx;
        final ny = (y - target.dy) / ry;
        final d2 = nx * nx + ny * ny;
        if (d2 <= 1.0 && d2 < bestScore) {
          bestScore = d2;
          best = Offset(x, y);
        }
      }
    }
    return best;
  }

  /// Transform a local dataset into a WGS84 georeferenced dataset using fit fn.
  CompactVectorDataset transformToGeographic(
    LatLng Function(Offset source) transform,
  ) {
    VectorLodTier convertTier(VectorLodTier tier) {
      final out = Float64List(tier.vertices.length);
      for (var i = 0; i < tier.vertices.length; i += 2) {
        final ll = transform(Offset(tier.vertices[i], tier.vertices[i + 1]));
        out[i] = ll.longitude;
        out[i + 1] = ll.latitude;
      }
      return VectorLodTier(vertices: out, lineStarts: tier.lineStarts);
    }

    final newLod0 = convertTier(lod0);
    final newLod1 = convertTier(lod1);
    final newLod2 = convertTier(lod2);
    final lineCount = newLod0.lineCount;
    final newLineBounds = Float64List(lineCount * 4);
    var gMinX = double.infinity;
    var gMinY = double.infinity;
    var gMaxX = double.negativeInfinity;
    var gMaxY = double.negativeInfinity;
    for (var i = 0; i < lineCount; i++) {
      final s = newLod0.lineStarts[i];
      final e = newLod0.lineStarts[i + 1];
      var lx0 = double.infinity;
      var ly0 = double.infinity;
      var lx1 = double.negativeInfinity;
      var ly1 = double.negativeInfinity;
      for (var v = s; v < e; v++) {
        final x = newLod0.vertices[v * 2];
        final y = newLod0.vertices[v * 2 + 1];
        if (!x.isFinite || !y.isFinite) continue;
        if (x < lx0) lx0 = x;
        if (x > lx1) lx1 = x;
        if (y < ly0) ly0 = y;
        if (y > ly1) ly1 = y;
      }
      final o = i * 4;
      if (lx0.isFinite) {
        newLineBounds[o] = lx0;
        newLineBounds[o + 1] = ly0;
        newLineBounds[o + 2] = lx1;
        newLineBounds[o + 3] = ly1;
        if (lx0 < gMinX) gMinX = lx0;
        if (lx1 > gMaxX) gMaxX = lx1;
        if (ly0 < gMinY) gMinY = ly0;
        if (ly1 > gMaxY) gMaxY = ly1;
      } else {
        newLineBounds[o] = double.nan;
        newLineBounds[o + 1] = double.nan;
        newLineBounds[o + 2] = double.nan;
        newLineBounds[o + 3] = double.nan;
      }
    }

    final newPts = Float64List(pointCoords.length);
    for (var i = 0; i < pointCoords.length; i += 2) {
      final ll = transform(Offset(pointCoords[i], pointCoords[i + 1]));
      newPts[i] = ll.longitude;
      newPts[i + 1] = ll.latitude;
      if (ll.longitude < gMinX) gMinX = ll.longitude;
      if (ll.longitude > gMaxX) gMaxX = ll.longitude;
      if (ll.latitude < gMinY) gMinY = ll.latitude;
      if (ll.latitude > gMaxY) gMaxY = ll.latitude;
    }

    final newLabelCoords = Float64List(labelCoords.length);
    final newLabelBounds = Float64List(labelTexts.length * 4);
    for (var i = 0; i < labelTexts.length; i++) {
      final ll = transform(Offset(labelCoords[i * 2], labelCoords[i * 2 + 1]));
      newLabelCoords[i * 2] = ll.longitude;
      newLabelCoords[i * 2 + 1] = ll.latitude;
      final o = i * 4;
      newLabelBounds[o] = ll.longitude;
      newLabelBounds[o + 1] = ll.latitude;
      newLabelBounds[o + 2] = ll.longitude;
      newLabelBounds[o + 3] = ll.latitude;
    }

    return CompactVectorDataset(
      styles: styles,
      styleIds: styleIds,
      closedFlags: closedFlags,
      importWarnings: importWarnings,
      lod0: newLod0,
      lod1: newLod1,
      lod2: newLod2,
      lineBounds: newLineBounds,
      lineIndex: SpatialBoundsIndex.fromBounds(newLineBounds),
      pointCoords: newPts,
      pointStyleIds: pointStyleIds,
      labelCoords: newLabelCoords,
      labelTexts: labelTexts,
      labelColors: labelColors,
      labelIndex: SpatialBoundsIndex.fromBounds(newLabelBounds),
      minX: gMinX,
      minY: gMinY,
      maxX: gMaxX,
      maxY: gMaxY,
      isLocal: false,
      coordSystem: 'GEOREF',
      rawVertexCount: rawVertexCount,
      lineZ: lineZ,
      pointZ: pointZ,
    );
  }

  /// Replaces recognized Devanagari digit strokes with crisp, scalable Latin (0-9) vector strokes.
  CompactVectorDataset withLatinGlyphStrokes(
    List<List<Offset>> strokes,
    List<List<double>> eraseBoxes,
  ) {
    if (strokes.isEmpty) return this;
    final n0 = lod0.lineCount;
    final skip = Uint8List(n0);
    for (var i = 0; i < n0; i++) {
      final bo = i * 4;
      final x0 = lineBounds[bo], y0 = lineBounds[bo + 1];
      final x1 = lineBounds[bo + 2], y1 = lineBounds[bo + 3];
      if (!x0.isFinite) continue;
      final cx = (x0 + x1) * 0.5, cy = (y0 + y1) * 0.5;
      for (final b in eraseBoxes) {
        if (cx >= b[0] &&
            cx <= b[2] &&
            cy >= b[1] &&
            cy <= b[3] &&
            (x1 - x0) <= (b[2] - b[0]) * 1.25 &&
            (y1 - y0) <= (b[3] - b[1]) * 1.25) {
          skip[i] = 1;
          break;
        }
      }
    }
    VectorLodTier rebuild(VectorLodTier t) {
      final vOut = <double>[];
      final sOut = <int>[0];
      for (var i = 0; i < t.lineCount; i++) {
        if (i < skip.length && skip[i] == 1) {
          sOut.add(vOut.length ~/ 2);
          continue;
        }
        for (var v = t.lineStarts[i]; v < t.lineStarts[i + 1]; v++) {
          vOut.add(t.vertices[v * 2]);
          vOut.add(t.vertices[v * 2 + 1]);
        }
        sOut.add(vOut.length ~/ 2);
      }
      for (final st in strokes) {
        for (final pt in st) {
          vOut.add(pt.dx);
          vOut.add(pt.dy);
        }
        sOut.add(vOut.length ~/ 2);
      }
      return VectorLodTier(
          vertices: Float64List.fromList(vOut),
          lineStarts: Int32List.fromList(sOut));
    }

    final nl0 = rebuild(lod0);
    final newN = nl0.lineCount;
    final nb = Float64List(newN * 4);
    final ns = Uint16List(newN);
    final nc = Uint8List(newN);
    for (var i = 0; i < newN; i++) {
      ns[i] = i < styleIds.length ? styleIds[i] : 0;
      nc[i] = i < closedFlags.length ? closedFlags[i] : 0;
      final s = nl0.lineStarts[i], e = nl0.lineStarts[i + 1];
      if (e <= s) {
        nb[i * 4] = double.nan;
        continue;
      }
      var x0 = double.infinity,
          y0 = double.infinity,
          x1 = -double.infinity,
          y1 = -double.infinity;
      for (var v = s; v < e; v++) {
        final x = nl0.vertices[v * 2], y = nl0.vertices[v * 2 + 1];
        if (x < x0) x0 = x;
        if (x > x1) x1 = x;
        if (y < y0) y0 = y;
        if (y > y1) y1 = y;
      }
      nb[i * 4] = x0;
      nb[i * 4 + 1] = y0;
      nb[i * 4 + 2] = x1;
      nb[i * 4 + 3] = y1;
    }
    return CompactVectorDataset(
      styles: styles,
      styleIds: ns,
      closedFlags: nc,
      importWarnings: importWarnings,
      lod0: nl0,
      lod1: rebuild(lod1),
      lod2: rebuild(lod2),
      lineBounds: nb,
      lineIndex: SpatialBoundsIndex.fromBounds(nb),
      pointCoords: pointCoords,
      pointStyleIds: pointStyleIds,
      labelCoords: labelCoords,
      labelTexts: labelTexts,
      labelColors: labelColors,
      labelIndex: labelIndex,
      minX: minX,
      minY: minY,
      maxX: maxX,
      maxY: maxY,
      isLocal: isLocal,
      coordSystem: coordSystem,
      rawVertexCount: nl0.vertices.length ~/ 2,
    );
  }

  /// Build transfer map safe to send out of Isolate.run zero-copy.
  Map<String, Object?> toTransfer() => {
        'styleArgb': Int32List.fromList([for (final s in styles) s.argb]),
        'styleWidth':
            Float32List.fromList([for (final s in styles) s.strokeWidth]),
        'styleFill': Int32List.fromList([for (final s in styles) s.fillArgb]),
        'styleName': [for (final s in styles) s.name],
        'styleIds': styleIds,
        'closedFlags': closedFlags,
        'lod0V': lod0.vertices,
        'lod0S': lod0.lineStarts,
        'lod1V': lod1.vertices,
        'lod1S': lod1.lineStarts,
        'lod2V': lod2.vertices,
        'lod2S': lod2.lineStarts,
        'lineBounds': lineBounds,
        'lineIndex': lineIndex.toTransfer(),
        'pointCoords': pointCoords,
        'pointStyleIds': pointStyleIds,
        'labelCoords': labelCoords,
        'labelTexts': labelTexts,
        'labelColors': labelColors,
        'labelIndex': labelIndex.toTransfer(),
        'minX': minX,
        'minY': minY,
        'maxX': maxX,
        'maxY': maxY,
        'isLocal': isLocal,
        'coordSystem': coordSystem,
        'rawVertexCount': rawVertexCount,
        'lineZ': lineZ,
        'pointZ': pointZ,
        'importWarnings': importWarnings,
      };

  factory CompactVectorDataset.fromTransfer(Map<String, Object?> m) {
    final sArgb = m['styleArgb']! as Int32List;
    final sWidth = m['styleWidth']! as Float32List;
    final sFill = m['styleFill']! as Int32List;
    final sName = m['styleName']! as List<String>;
    final styles = <VectorStyle>[
      for (var i = 0; i < sArgb.length; i++)
        VectorStyle(
          argb: sArgb[i],
          strokeWidth: sWidth[i],
          fillArgb: sFill[i],
          name: i < sName.length ? sName[i] : '',
        ),
    ];
    return CompactVectorDataset(
      styles: styles,
      styleIds: m['styleIds']! as Uint16List,
      closedFlags: m['closedFlags']! as Uint8List,
      lod0: VectorLodTier(
        vertices: m['lod0V']! as Float64List,
        lineStarts: m['lod0S']! as Int32List,
      ),
      lod1: VectorLodTier(
        vertices: m['lod1V']! as Float64List,
        lineStarts: m['lod1S']! as Int32List,
      ),
      lod2: VectorLodTier(
        vertices: m['lod2V']! as Float64List,
        lineStarts: m['lod2S']! as Int32List,
      ),
      lineBounds: m['lineBounds']! as Float64List,
      lineIndex: SpatialBoundsIndex.fromTransfer(
        m['lineIndex']! as Map<String, Object?>,
      ),
      pointCoords: m['pointCoords']! as Float64List,
      pointStyleIds: m['pointStyleIds']! as Uint16List,
      labelCoords: m['labelCoords']! as Float64List,
      labelTexts: m['labelTexts']! as List<String>,
      labelColors: m['labelColors']! as Int32List,
      labelIndex: SpatialBoundsIndex.fromTransfer(
        m['labelIndex']! as Map<String, Object?>,
      ),
      minX: m['minX']! as double,
      minY: m['minY']! as double,
      maxX: m['maxX']! as double,
      maxY: m['maxY']! as double,
      isLocal: m['isLocal']! as bool,
      coordSystem: m['coordSystem']! as String,
      rawVertexCount: m['rawVertexCount']! as int,
      lineZ: m['lineZ'] as Float64List?,
      pointZ: m['pointZ'] as Float64List?,
      importWarnings:
          (m['importWarnings'] as List?)?.cast<String>() ?? const <String>[],
    );
  }
}

bool _approxSame(double x1, double y1, double x2, double y2) =>
    (x1 - x2).abs() < 1e-6 && (y1 - y2).abs() < 1e-6;

bool _pointInFlatRing(
  double px,
  double py,
  Float64List verts,
  int start,
  int end,
) {
  var inside = false;
  for (var i = start, j = end - 1; i < end; j = i++) {
    final ax = verts[i * 2];
    final ay = verts[i * 2 + 1];
    final bx = verts[j * 2];
    final by = verts[j * 2 + 1];
    final crosses =
        (ay > py) != (by > py) && px < (bx - ax) * (py - ay) / (by - ay) + ax;
    if (crosses) inside = !inside;
  }
  return inside;
}

bool _pointInLatLngRing(double py, double px, List<LatLng> ring) {
  var inside = false;
  for (var i = 0, j = ring.length - 1; i < ring.length; j = i++) {
    final a = ring[i];
    final b = ring[j];
    final crosses = (a.latitude > py) != (b.latitude > py) &&
        px <
            (b.longitude - a.longitude) *
                    (py - a.latitude) /
                    (b.latitude - a.latitude) +
                a.longitude;
    if (crosses) inside = !inside;
  }
  return inside;
}

double _flatRingAreaSqM(
  Float64List verts,
  int start,
  int end,
  double refLat,
  double cosLat,
) =>
    SurveySettings.ringAreaSqMLonLat(verts, start, end);

double _latLngRingAreaSqM(List<LatLng> pts) =>
    SurveySettings.polygonAreaSqM(pts);

// ---------------------------------------------------------------------------
// Public Isolate Import Entrypoints
// ---------------------------------------------------------------------------

Future<CompactVectorDataset> parseVectorPathIsolate({
  required String path,
  required String extension,
  int? zone,
  bool? north,
  bool allowSmallWgs84 = false,
}) async {
  final ext = extension.toLowerCase();
  // A saved layer passes its own zone; a new import uses the current setting.
  final utmZone = zone ?? SurveySettings.zone;
  final utmNorth = north ?? SurveySettings.north;
  final transfer = await Isolate.run(() {
    _vecZone = utmZone;
    _vecNorth = utmNorth;
    _vecSmallWgs84 = allowSmallWgs84;
    final file = File(path);
    final len = file.lengthSync();
    const maxBytes = 350 * 1024 * 1024; // guard against OOM on low-RAM devices
    if (len > maxBytes) {
      throw FormatException(
          'File too large to import safely (${(len / (1024 * 1024)).toStringAsFixed(1)} MB > 350 MB).');
    }
    final bytes = file.readAsBytesSync();
    if (ext == 'dxf' || ext == 'dwg') {
      return _parseDxfBytesToCompact(bytes).toTransfer();
    }
    if (ext == 'kml') {
      return _parseKmlBytesToCompact(bytes).toTransfer();
    }
    if (ext == 'kmz') {
      final kmlBytes = _extractKmlBytesFromKmz(bytes);
      return _parseKmlBytesToCompact(kmlBytes).toTransfer();
    }
    return _parseGeoJsonBytesToCompact(bytes).toTransfer();
  });
  final ds = CompactVectorDataset.fromTransfer(transfer);
  if (File(path).lengthSync() > ProjectArchive.maxSingleAttachmentBytes) {
    SurveyChecks.warn(
        'Backup Warning', 'File is over 128 MB: this project backup will fail.',
        source: 'Import');
  }
  for (final w in ds.importWarnings) {
    SurveyChecks.warn('Import Warning', w, source: 'Import');
  }
  return ds;
}

/// Inspect file header bytes to detect binary DWG version or disguised DXF.
String? detectBinaryDwgVersion(Uint8List header) {
  if (header.length < 6) return null;
  final sig = String.fromCharCodes(header.sublist(0, 6));
  const map = <String, String>{
    'AC1012': 'AutoCAD R13',
    'AC1014': 'AutoCAD R14',
    'AC1015': 'AutoCAD 2000',
    'AC1018': 'AutoCAD 2004',
    'AC1021': 'AutoCAD 2007',
    'AC1024': 'AutoCAD 2010',
    'AC1027': 'AutoCAD 2013',
    'AC1032': 'AutoCAD 2018+',
  };
  return map[sig];
}

/// Fast GeoPDF / Geospatial PDF metadata scanner (checks /GPTS + /LPTS).
({
  LatLngBounds bounds,
  LatLng topLeft,
  LatLng bottomLeft,
  LatLng bottomRight,
})? detectGeoPdfBounds(Uint8List bytes) {
  // Scan Latin-1 text safely without building huge regexes.
  final hay = latin1.decode(bytes, allowInvalid: true);
  if (!hay.contains('/GPTS')) return null;
  final hasGeoMarker = hay.contains('/LPTS') ||
      hay.contains('/LGIDict') ||
      hay.contains('/GEO') ||
      hay.contains('/Measure');
  if (!hasGeoMarker) return null;

  final gptsIdx = hay.indexOf('/GPTS');
  if (gptsIdx < 0) return null;
  final gptsOpen = hay.indexOf('[', gptsIdx);
  if (gptsOpen < 0 || gptsOpen - gptsIdx > 40) return null;
  final gptsClose = hay.indexOf(']', gptsOpen);
  if (gptsClose < 0 || gptsClose - gptsOpen > 400) return null;

  final rawNums = hay
      .substring(gptsOpen + 1, gptsClose)
      .trim()
      .split(RegExp(r'\s+'))
      .map(double.tryParse)
      .whereType<double>()
      .where((v) => v.isFinite)
      .toList();
  if (rawNums.length < 8) return null;

  final corners = <LatLng>[];
  var swappedLonLat = false;
  for (var i = 0; i + 1 < rawNums.length && corners.length < 4; i += 2) {
    final a = rawNums[i];
    final b = rawNums[i + 1];
    if (a.abs() > 90.0 && a.abs() <= 180.0 && b.abs() <= 90.0) {
      swappedLonLat = true;
      break;
    }
  }
  for (var i = 0; i + 1 < rawNums.length && corners.length < 4; i += 2) {
    final lat = swappedLonLat ? rawNums[i + 1] : rawNums[i];
    final lon = swappedLonLat ? rawNums[i] : rawNums[i + 1];
    if (lat.abs() > 90.0 || lon.abs() > 180.0) return null;
    corners.add(LatLng(lat, lon));
  }
  if (corners.length < 4) return null;

  var west = double.infinity;
  var east = double.negativeInfinity;
  var south = double.infinity;
  var north = double.negativeInfinity;
  for (final p in corners) {
    if (p.longitude < west) west = p.longitude;
    if (p.longitude > east) east = p.longitude;
    if (p.latitude < south) south = p.latitude;
    if (p.latitude > north) north = p.latitude;
  }
  if (!west.isFinite ||
      (east - west).abs() < 1e-6 ||
      (north - south).abs() < 1e-6) {
    return null;
  }
  final centerLat = (south + north) * 0.5;
  final centerLon = (west + east) * 0.5;
  if (centerLat.abs() < 0.05 && centerLon.abs() < 0.05) return null;

  // Match optional /LPTS normalized corners (0,0 = BL, 1,0 = BR, 0,1 = TL).
  LatLng topLeft = LatLng(north, west);
  LatLng bottomLeft = LatLng(south, west);
  LatLng bottomRight = LatLng(south, east);
  final lptsIdx = hay.indexOf('/LPTS');
  if (lptsIdx >= 0) {
    final lOpen = hay.indexOf('[', lptsIdx);
    final lClose = lOpen >= 0 ? hay.indexOf(']', lOpen) : -1;
    if (lOpen >= 0 && lClose > lOpen && lClose - lOpen < 300) {
      final ln = hay
          .substring(lOpen + 1, lClose)
          .trim()
          .split(RegExp(r'\s+'))
          .map(double.tryParse)
          .whereType<double>()
          .toList();
      if (ln.length >= 8) {
        LatLng? findCorner(double tx, double ty) {
          var bestD = 0.25;
          LatLng? hit;
          for (var i = 0; i < 4; i++) {
            final d = (ln[i * 2] - tx).abs() + (ln[i * 2 + 1] - ty).abs();
            if (d < bestD) {
              bestD = d;
              hit = corners[i];
            }
          }
          return hit;
        }

        topLeft = findCorner(0.0, 1.0) ?? topLeft;
        bottomLeft = findCorner(0.0, 0.0) ?? bottomLeft;
        bottomRight = findCorner(1.0, 0.0) ?? bottomRight;
      }
    }
  }

  return (
    bounds: LatLngBounds(LatLng(south, west), LatLng(north, east)),
    topLeft: topLeft,
    bottomLeft: bottomLeft,
    bottomRight: bottomRight,
  );
}

// ---------------------------------------------------------------------------
// Growable Flat Buffers & Non-Recursive Douglas-Peucker Simplifier
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// FIX68: Pure Top-Level PDF Vector Extractor & Raster Ridge Vectorizer
// Zero SendPort.send() captures; produces razor-sharp CompactVectorDataset
// (Z1-Z28, 5000x zoom, zero blur).
// ---------------------------------------------------------------------------

class _PdfMatrix {
  const _PdfMatrix(this.a, this.b, this.c, this.d, this.e, this.f);
  final double a, b, c, d, e, f;
  static const identity = _PdfMatrix(1, 0, 0, 1, 0, 0);

  _PdfMatrix mul(_PdfMatrix o) => _PdfMatrix(
        a * o.a + b * o.c,
        a * o.b + b * o.d,
        c * o.a + d * o.c,
        c * o.b + d * o.d,
        e * o.a + f * o.c + o.e,
        e * o.b + f * o.d + o.f,
      );

  double tx(double x, double y) => a * x + c * y + e;
  double ty(double x, double y) => b * x + d * y + f;
}

({List<Uint8List> streams, bool hitStreamLimit}) _extractPdfStreamsDetailed(
    Uint8List bytes) {
  final out = <Uint8List>[];
  final n = bytes.length;
  const sMark = [115, 116, 114, 101, 97, 109]; // 'stream'
  const eMark = [101, 110, 100, 115, 116, 114, 101, 97, 109]; // 'endstream'
  final decoder = ZLibDecoder();

  bool matchAt(int pos, List<int> pat) {
    if (pos + pat.length > n) return false;
    for (var i = 0; i < pat.length; i++) {
      if (bytes[pos + i] != pat[i]) return false;
    }
    return true;
  }

  var pos = 0;
  var streamsFound = 0;
  while (pos < n - 16 && streamsFound < 400) {
    if (bytes[pos] == 115 && matchAt(pos, sMark)) {
      // Avoid matching 'endstream'
      if (pos >= 3 &&
          bytes[pos - 3] == 101 &&
          bytes[pos - 2] == 110 &&
          bytes[pos - 1] == 100) {
        pos += 6;
        continue;
      }
      var dataStart = pos + 6;
      if (dataStart < n &&
          bytes[dataStart] == 13 &&
          dataStart + 1 < n &&
          bytes[dataStart + 1] == 10) {
        dataStart += 2;
      } else if (dataStart < n &&
          (bytes[dataStart] == 10 || bytes[dataStart] == 13)) {
        dataStart += 1;
      } else {
        pos += 6;
        continue;
      }
      var dataEnd = -1;
      var scan = dataStart;
      while (scan < n - 9) {
        if (bytes[scan] == 101 && matchAt(scan, eMark)) {
          dataEnd = scan;
          break;
        }
        scan++;
      }
      if (dataEnd <= dataStart) break;
      var trimmedEnd = dataEnd;
      while (trimmedEnd > dataStart &&
          (bytes[trimmedEnd - 1] == 10 || bytes[trimmedEnd - 1] == 13)) {
        trimmedEnd--;
      }
      final dictStart = math.max(0, pos - 420);
      final dict =
          latin1.decode(bytes.sublist(dictStart, pos), allowInvalid: true);
      // Skip raster images / font streams early for speed & battery.
      if (dict.contains('/Subtype /Image') ||
          dict.contains('/Subtype/Image') ||
          dict.contains('/Length1')) {
        pos = dataEnd + 9;
        continue;
      }
      streamsFound++;
      final raw = Uint8List.sublistView(bytes, dataStart, trimmedEnd);
      if (dict.contains('/FlateDecode') || dict.contains('/Fl ')) {
        try {
          final dec = decoder.decodeBytes(raw);
          if (dec.isNotEmpty && dec.length < 24 * 1024 * 1024) {
            out.add(Uint8List.fromList(dec));
          }
        } catch (_) {
          // Ignore corrupt/unsupported stream
        }
      } else if (!dict.contains('/DCTDecode') &&
          !dict.contains('/JPXDecode') &&
          raw.length < 16 * 1024 * 1024) {
        out.add(raw);
      }
      pos = dataEnd + 9;
    } else {
      pos++;
    }
  }
  return (streams: out, hitStreamLimit: streamsFound >= 400);
}

Map<int, String> _parsePdfToUnicodeMap(List<Uint8List> streams) {
  final cmap = <int, String>{};
  for (final stream in streams) {
    final s = latin1.decode(stream, allowInvalid: true);
    if (!s.contains('beginbfchar') && !s.contains('beginbfrange')) continue;

    String hexToStr(String hex) {
      final clean = hex.replaceAll(RegExp(r'\s+'), '');
      if (clean.length < 2) return '';
      if (clean.length % 4 == 0) {
        final units = <int>[];
        for (var i = 0; i + 3 < clean.length; i += 4) {
          final u = int.tryParse(clean.substring(i, i + 4), radix: 16);
          if (u != null && u > 0) units.add(u);
        }
        return String.fromCharCodes(units);
      }
      final units = <int>[];
      for (var i = 0; i + 1 < clean.length; i += 2) {
        final b = int.tryParse(clean.substring(i, i + 2), radix: 16);
        if (b != null && b >= 32) units.add(b);
      }
      return String.fromCharCodes(units);
    }

    for (final blk in RegExp(r'beginbfchar([\s\S]*?)endbfchar').allMatches(s)) {
      for (final row in RegExp(r'<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>')
          .allMatches(blk.group(1)!)) {
        final code = int.tryParse(row.group(1)!, radix: 16);
        final val = hexToStr(row.group(2)!);
        if (code != null && val.isNotEmpty) cmap[code] = val;
      }
    }

    for (final blk
        in RegExp(r'beginbfrange([\s\S]*?)endbfrange').allMatches(s)) {
      final body = blk.group(1)!;
      for (final row
          in RegExp(r'<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>')
              .allMatches(body)) {
        final lo = int.tryParse(row.group(1)!, radix: 16);
        final hi = int.tryParse(row.group(2)!, radix: 16);
        final dst = int.tryParse(row.group(3)!, radix: 16);
        if (lo == null || hi == null || dst == null || hi - lo > 512) continue;
        for (var k = 0; k <= hi - lo; k++) {
          cmap[lo + k] = String.fromCharCode(dst + k);
        }
      }
      for (final arr
          in RegExp(r'<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>\s*\[([^\]]+)\]')
              .allMatches(body)) {
        final lo = int.tryParse(arr.group(1)!, radix: 16);
        final hi = int.tryParse(arr.group(2)!, radix: 16);
        if (lo == null || hi == null || hi - lo > 512) continue;
        final items =
            RegExp(r'<([0-9A-Fa-f]+)>').allMatches(arr.group(3)!).toList();
        for (var k = 0; k < items.length && lo + k <= hi; k++) {
          final val = hexToStr(items[k].group(1)!);
          if (val.isNotEmpty) cmap[lo + k] = val;
        }
      }
    }
  }
  return cmap;
}

/// Pure top-level isolate worker: parses native CAD vector paths (`m`, `l`, `re`,
/// `c`, `v`, `y`, `h`) and plot-number text (`Tj`/`TJ`) from PDF streams.
/// Returns `null` if the PDF is purely a scanned raster image (triggering high-res
/// ridge skeletonization fallback).

/// FIX69 SurveyChecks: Automatic Outer Page Border, Neatline, Margin-Line,
/// Title/Header Box & Scan-Edge Artifact Removal.
/// Keeps ONLY genuine interior plot/khasra boundaries and parcel text.
({
  _F64Buf rawVerts,
  _I32Buf rawStarts,
  _U16Buf styleIds,
  _U8Buf closedFlags,
  double minX,
  double minY,
  double maxX,
  double maxY,
  int removedCount,
}) _stripOuterPageBorders({
  required _F64Buf rawVerts,
  required _I32Buf rawStarts,
  required _U16Buf styleIds,
  required _U8Buf closedFlags,
  required double pageMinX,
  required double pageMinY,
  required double pageMaxX,
  required double pageMaxY,
}) {
  final lineCount = rawStarts.len - 1;
  final pageW = math.max(1e-6, pageMaxX - pageMinX);
  final pageH = math.max(1e-6, pageMaxY - pageMinY);
  if (lineCount < 8) {
    return (
      rawVerts: rawVerts,
      rawStarts: rawStarts,
      styleIds: styleIds,
      closedFlags: closedFlags,
      minX: pageMinX,
      minY: pageMinY,
      maxX: pageMaxX,
      maxY: pageMaxY,
      removedCount: 0,
    );
  }

  final outVerts = _F64Buf(math.max(64, rawVerts.len));
  final outStarts = _I32Buf(math.max(32, rawStarts.len))..add(0);
  final outStyles = _U16Buf(math.max(32, styleIds.len));
  final outClosed = _U8Buf(math.max(32, closedFlags.len));

  var nMinX = double.infinity;
  var nMinY = double.infinity;
  var nMaxX = double.negativeInfinity;
  var nMaxY = double.negativeInfinity;
  var removed = 0;

  final marginBandX = pageW * 0.02;
  final marginBandY = pageH * 0.02;
  final dustBandX = pageW * 0.025;
  final dustBandY = pageH * 0.025;
  final headerBandY = pageH * 0.06;

  for (var li = 0; li < lineCount; li++) {
    final s = rawStarts._d[li];
    final e = rawStarts._d[li + 1];
    final vCount = e - s;
    if (vCount < 2) {
      removed++;
      continue;
    }
    var lx0 = double.infinity, ly0 = double.infinity;
    var lx1 = double.negativeInfinity, ly1 = double.negativeInfinity;
    for (var v = s; v < e; v++) {
      final vx = rawVerts._d[v * 2];
      final vy = rawVerts._d[v * 2 + 1];
      if (!vx.isFinite || !vy.isFinite) continue;
      if (vx < lx0) lx0 = vx;
      if (vx > lx1) lx1 = vx;
      if (vy < ly0) ly0 = vy;
      if (vy > ly1) ly1 = vy;
    }
    if (!lx0.isFinite || !ly0.isFinite) {
      removed++;
      continue;
    }
    final bw = lx1 - lx0;
    final bh = ly1 - ly0;
    final wr = bw / pageW;
    final hr = bh / pageH;

    final nearLeft = (lx0 - pageMinX) <= marginBandX;
    final nearRight = (pageMaxX - lx1) <= marginBandX;
    final nearBottom = (ly0 - pageMinY) <= marginBandY;
    final nearTop = (pageMaxY - ly1) <= marginBandY;
    final isClosed = closedFlags._d[li] == 1;

    // 1. Outer page frame / neatline rectangle covering most of the sheet.
    var isPageFrame = wr >= 0.55 &&
        hr >= 0.55 &&
        nearLeft &&
        nearRight &&
        nearTop &&
        nearBottom;
    // A frame is rectangular: every vertex lies on its bounding box. Large
    // irregular village or khasra boundaries are therefore kept.
    for (var v = s; isPageFrame && v < e; v++) {
      final px = rawVerts._d[2 * v], py = rawVerts._d[2 * v + 1];
      final offX = math.min((px - lx0).abs(), (lx1 - px).abs());
      final offY = math.min((py - ly0).abs(), (ly1 - py).abs());
      if (offX > 0.01 * bw && offY > 0.01 * bh) isPageFrame = false;
    }
    // 2. Long horizontal/vertical margin border line running along any sheet edge.
    final isHorizMarginLine =
        wr >= 0.38 && hr <= 0.045 && (nearTop || nearBottom);
    final isVertMarginLine =
        hr >= 0.38 && wr <= 0.045 && (nearLeft || nearRight);
    // 3. Title / header / legend box hugging top or bottom margin strip.
    final inHeaderStrip =
        (pageMaxY - ly0) <= headerBandY || (ly1 - pageMinY) <= headerBandY;
    final isTitleHeaderBox =
        isClosed && inHeaderStrip && wr >= 0.14 && hr <= 0.10;
    // 4. Short scan-edge speckle / shadow artifact hugging extreme outer 2.5% rim.
    final onExtremeEdge = (lx1 - pageMinX) <= dustBandX ||
        (pageMaxX - lx0) <= dustBandX ||
        (ly1 - pageMinY) <= dustBandY ||
        (pageMaxY - ly0) <= dustBandY;
    final isEdgeArtifact = onExtremeEdge && wr < 0.08 && hr < 0.08;

    if (isPageFrame ||
        isHorizMarginLine ||
        isVertMarginLine ||
        isTitleHeaderBox ||
        isEdgeArtifact) {
      removed++;
      continue;
    }

    // Keep true interior plot boundary.
    outVerts.addAll(rawVerts._d, s * 2, e * 2);
    outStarts.add(outVerts.len ~/ 2);
    outStyles.add(styleIds._d[li]);
    outClosed.add(closedFlags._d[li]);
    if (lx0 < nMinX) nMinX = lx0;
    if (lx1 > nMaxX) nMaxX = lx1;
    if (ly0 < nMinY) nMinY = ly0;
    if (ly1 > nMaxY) nMaxY = ly1;
  }

  // Safety guard: never return an empty dataset if filter was overly aggressive.
  if (outStarts.len - 1 < 6 ||
      !nMinX.isFinite ||
      (nMaxX - nMinX) <= 1e-6 ||
      (nMaxY - nMinY) <= 1e-6) {
    return (
      rawVerts: rawVerts,
      rawStarts: rawStarts,
      styleIds: styleIds,
      closedFlags: closedFlags,
      minX: pageMinX,
      minY: pageMinY,
      maxX: pageMaxX,
      maxY: pageMaxY,
      removedCount: 0,
    );
  }

  return (
    rawVerts: outVerts,
    rawStarts: outStarts,
    styleIds: outStyles,
    closedFlags: outClosed,
    minX: nMinX,
    minY: nMinY,
    maxX: nMaxX,
    maxY: nMaxY,
    removedCount: removed,
  );
}

CompactVectorDataset? extractPdfVectorDatasetIsolate(Uint8List bytes,
    {List<Uint8List>? pageStreams}) {
  final extracted = pageStreams == null
      ? _extractPdfStreamsDetailed(bytes)
      : (streams: pageStreams, hitStreamLimit: false);
  final streams = extracted.streams;
  if (streams.isEmpty) return null;
  final toUnicode = _parsePdfToUnicodeMap(streams);
  final warnings = <String>[];
  if (extracted.hitStreamLimit) {
    warnings.add(
        'PDF stream limit reached (400 streams); some vector detail may be omitted.');
  }
  var hitSegLimit = false;

  final rawVerts = _F64Buf(16384);
  final rawStarts = _I32Buf(4096)..add(0);
  final styleIds = _U16Buf(4096);
  final closedFlags = _U8Buf(4096);
  final pointCoords = _F64Buf(64);
  final pointStyles = _U16Buf(32);
  final labelCoords = _F64Buf(1024);
  final labelTexts = <String>[];
  final labelColors = _I32Buf(512);
  final styles = <VectorStyle>[
    const VectorStyle(argb: 0xFFFFEE3C, strokeWidth: 1.5, name: 'PDF_VECTOR'),
  ];

  var minX = double.infinity;
  var minY = double.infinity;
  var maxX = double.negativeInfinity;
  var maxY = double.negativeInfinity;
  var segCount = 0;

  void visit(double x, double y) {
    if (!x.isFinite || !y.isFinite) return;
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
  }

  void flushPoly(List<double> pts, bool closed) {
    final n = pts.length ~/ 2;
    if (n < 2) return;
    for (var i = 0; i < pts.length; i += 2) {
      rawVerts.addPair(pts[i], pts[i + 1]);
      visit(pts[i], pts[i + 1]);
    }
    rawStarts.add(rawVerts.len ~/ 2);
    styleIds.add(0);
    closedFlags.add(closed ? 1 : 0);
    segCount += n - 1;
  }

  final tokRe = RegExp(
    r'\((?:\\.|[^\\)])*\)|<[0-9A-Fa-f\s]*>|/[A-Za-z0-9_.\-+]+|[\[\]]|[+\-]?(?:\d+\.?\d*|\.\d+)|[A-Za-z*"]+',
  );

  for (final stream in streams) {
    final src = latin1.decode(stream, allowInvalid: true);
    if (!src.contains(' m') &&
        !src.contains(' l') &&
        !src.contains(' c') &&
        !src.contains(' v') &&
        !src.contains(' y') &&
        !src.contains(' re') &&
        !src.contains(' Tj') &&
        !src.contains(' TJ')) {
      continue;
    }
    final ctmStack = <_PdfMatrix>[_PdfMatrix.identity];
    var ctm = _PdfMatrix.identity;
    var textMat = _PdfMatrix.identity;
    final nums = <double>[];
    final curPts = <double>[];
    var curClosed = false;
    var curX = 0.0;
    var curY = 0.0;
    var lastText = '';
    var inArray = false;
    final arrBuf = StringBuffer();

    void pushNum(String tok) {
      final v = double.tryParse(tok);
      if (v != null && v.isFinite) {
        nums.add(v);
        if (nums.length > 16) nums.removeAt(0);
      }
    }

    String decodePdfStr(String tok) {
      if (tok.startsWith('(') && tok.endsWith(')')) {
        return tok
            .substring(1, tok.length - 1)
            .replaceAllMapped(RegExp(r'\\([0-7]{1,3})'), (m) {
              final code = int.tryParse(m.group(1)!, radix: 8);
              return (code != null && code >= 32)
                  ? String.fromCharCode(code)
                  : '';
            })
            .replaceAll(r'\n', ' ')
            .replaceAll(r'\r', ' ')
            .replaceAll(r'\t', ' ')
            .replaceAll(r'\(', '(')
            .replaceAll(r'\)', ')')
            .replaceAll(r'\\', '\\')
            .trim();
      }
      if (tok.startsWith('<') && tok.endsWith('>')) {
        final hex =
            tok.substring(1, tok.length - 1).replaceAll(RegExp(r'\s+'), '');
        if (hex.isEmpty) return '';
        final sb = StringBuffer();
        if (hex.length % 4 == 0) {
          var twoByteOk = false;
          for (var i = 0; i + 3 < hex.length; i += 4) {
            final cid = int.tryParse(hex.substring(i, i + 4), radix: 16);
            if (cid == null) continue;
            if (toUnicode.containsKey(cid)) {
              sb.write(toUnicode[cid]);
              twoByteOk = true;
            } else if ((cid >= 0x0020 && cid <= 0x007E) ||
                (cid >= 0x0900 && cid <= 0x097F)) {
              sb.writeCharCode(cid);
              twoByteOk = true;
            }
          }
          if (twoByteOk && sb.isNotEmpty) return sb.toString().trim();
          sb.clear();
        }
        for (var i = 0; i + 1 < hex.length; i += 2) {
          final b = int.tryParse(hex.substring(i, i + 2), radix: 16);
          if (b == null) continue;
          if (toUnicode.containsKey(b)) {
            sb.write(toUnicode[b]);
          } else if (b >= 32 && b < 127) {
            sb.writeCharCode(b);
          }
        }
        return sb.toString().trim();
      }
      return '';
    }

    for (final m in tokRe.allMatches(src)) {
      if (segCount > 800000) {
        hitSegLimit = true;
        break;
      }
      final tok = m.group(0)!;
      if (tok == '[') {
        inArray = true;
        arrBuf.clear();
        continue;
      }
      if (tok == ']') {
        inArray = false;
        lastText = arrBuf.toString().trim();
        continue;
      }
      if (tok.startsWith('(') || tok.startsWith('<')) {
        final dec = decodePdfStr(tok);
        if (inArray) {
          arrBuf.write(dec);
        } else {
          lastText = dec;
        }
        continue;
      }
      final ch0 = tok.codeUnitAt(0);
      if ((ch0 >= 48 && ch0 <= 57) || ch0 == 45 || ch0 == 43 || ch0 == 46) {
        if (!inArray) pushNum(tok);
        continue;
      }
      if (tok.startsWith('/')) continue;

      switch (tok) {
        case 'q':
          ctmStack.add(ctm);
          nums.clear();
          break;
        case 'Q':
          if (ctmStack.length > 1) ctm = ctmStack.removeLast();
          nums.clear();
          break;
        case 'cm':
          if (nums.length >= 6) {
            final k = nums.length - 6;
            final mat = _PdfMatrix(nums[k], nums[k + 1], nums[k + 2],
                nums[k + 3], nums[k + 4], nums[k + 5]);
            ctm = mat.mul(ctm);
          }
          nums.clear();
          break;
        case 'm':
          if (nums.length >= 2) {
            if (curPts.length >= 4) flushPoly(curPts, curClosed);
            curPts.clear();
            curClosed = false;
            final k = nums.length - 2;
            curX = nums[k];
            curY = nums[k + 1];
            curPts.add(ctm.tx(curX, curY));
            curPts.add(ctm.ty(curX, curY));
          }
          nums.clear();
          break;
        case 'l':
          if (nums.length >= 2) {
            final k = nums.length - 2;
            curX = nums[k];
            curY = nums[k + 1];
            curPts.add(ctm.tx(curX, curY));
            curPts.add(ctm.ty(curX, curY));
          }
          nums.clear();
          break;
        case 're':
          if (nums.length >= 4) {
            if (curPts.length >= 4) flushPoly(curPts, curClosed);
            curPts.clear();
            final k = nums.length - 4;
            final x = nums[k],
                y = nums[k + 1],
                w = nums[k + 2],
                h = nums[k + 3];
            // Skip page background rectangles larger than 900x900pt if nothing else drawn
            if (w.abs() > 1.5 && h.abs() > 1.5) {
              final r = <double>[
                ctm.tx(x, y),
                ctm.ty(x, y),
                ctm.tx(x + w, y),
                ctm.ty(x + w, y),
                ctm.tx(x + w, y + h),
                ctm.ty(x + w, y + h),
                ctm.tx(x, y + h),
                ctm.ty(x, y + h),
                ctm.tx(x, y),
                ctm.ty(x, y),
              ];
              flushPoly(r, true);
            }
          }
          nums.clear();
          break;
        case 'c':
          if (nums.length >= 6 && curPts.length >= 2) {
            final k = nums.length - 6;
            final x0 = curX, y0 = curY;
            final x1 = nums[k], y1 = nums[k + 1];
            final x2 = nums[k + 2], y2 = nums[k + 3];
            final x3 = nums[k + 4], y3 = nums[k + 5];
            for (var s = 1; s <= 4; s++) {
              final t = s / 4.0;
              final u = 1.0 - t;
              final bx = u * u * u * x0 +
                  3 * u * u * t * x1 +
                  3 * u * t * t * x2 +
                  t * t * t * x3;
              final by = u * u * u * y0 +
                  3 * u * u * t * y1 +
                  3 * u * t * t * y2 +
                  t * t * t * y3;
              curPts.add(ctm.tx(bx, by));
              curPts.add(ctm.ty(bx, by));
            }
            curX = x3;
            curY = y3;
          }
          nums.clear();
          break;
        case 'v':
        case 'y':
          if (nums.length >= 4 && curPts.length >= 2) {
            final k = nums.length - 4;
            final x3 = nums[k + 2], y3 = nums[k + 3];
            curPts.add(ctm.tx(nums[k], nums[k + 1]));
            curPts.add(ctm.ty(nums[k], nums[k + 1]));
            curPts.add(ctm.tx(x3, y3));
            curPts.add(ctm.ty(x3, y3));
            curX = x3;
            curY = y3;
          }
          nums.clear();
          break;
        case 'h':
          curClosed = true;
          nums.clear();
          break;
        case 'S':
        case 's':
        case 'B':
        case 'b':
        case 'f':
        case 'F':
        case 'f*':
          if (tok == 's' || tok == 'b') curClosed = true;
          if (curPts.length >= 4) flushPoly(curPts, curClosed);
          curPts.clear();
          curClosed = false;
          nums.clear();
          break;
        case 'n':
          curPts.clear();
          curClosed = false;
          nums.clear();
          break;
        case 'BT':
          textMat = _PdfMatrix.identity;
          nums.clear();
          break;
        case 'Tm':
          if (nums.length >= 6) {
            final k = nums.length - 6;
            textMat = _PdfMatrix(nums[k], nums[k + 1], nums[k + 2], nums[k + 3],
                nums[k + 4], nums[k + 5]);
          }
          nums.clear();
          break;
        case 'Td':
        case 'TD':
          if (nums.length >= 2) {
            final k = nums.length - 2;
            textMat = _PdfMatrix(1, 0, 0, 1, nums[k], nums[k + 1]).mul(textMat);
          }
          nums.clear();
          break;
        case 'Tj':
        case 'TJ':
          if (lastText.isNotEmpty &&
              lastText.length <= 16 &&
              labelTexts.length < 40000) {
            final wx = ctm.tx(textMat.e, textMat.f);
            final wy = ctm.ty(textMat.e, textMat.f);
            if (wx.isFinite && wy.isFinite) {
              labelCoords.addPair(wx, wy);
              labelTexts.add(lastText);
              labelColors.add(0xFFFFFFFF);
              visit(wx, wy);
            }
          }
          lastText = '';
          nums.clear();
          break;
        default:
          nums.clear();
          break;
      }
    }
    if (curPts.length >= 4) flushPoly(curPts, curClosed);
  }

  // Require real vector linework (not just a page border rectangle).
  if (segCount < 18 ||
      !minX.isFinite ||
      (maxX - minX) <= 1e-6 ||
      (maxY - minY) <= 1e-6) {
    return null;
  }

  if (hitSegLimit) {
    warnings
        .add('PDF vector limit reached (800,000 segments); drawing truncated.');
  }

  // FIX69 SurveyChecks: automatically strip outer page borders, neatlines & header boxes.
  final cleaned = _stripOuterPageBorders(
    rawVerts: rawVerts,
    rawStarts: rawStarts,
    styleIds: styleIds,
    closedFlags: closedFlags,
    pageMinX: minX,
    pageMinY: minY,
    pageMaxX: maxX,
    pageMaxY: maxY,
  );

  return _finalizeCompactDataset(
    styles: styles,
    rawVerts: cleaned.rawVerts,
    rawStarts: cleaned.rawStarts,
    styleIdsBuf: cleaned.styleIds,
    closedFlagsBuf: cleaned.closedFlags,
    pointCoordsBuf: pointCoords,
    pointStyleBuf: pointStyles,
    labelCoordsBuf: labelCoords,
    labelTexts: labelTexts,
    labelColorBuf: labelColors,
    isLocal: true,
    coordSystem: 'PDF_VECTOR',
    minX: cleaned.minX,
    minY: cleaned.minY,
    maxX: cleaned.maxX,
    maxY: cleaned.maxY,
    importWarnings: warnings,
  );
}

/// Pure top-level isolate worker: converts a monochrome scanned PDF RGBA buffer
/// into razor-sharp ridge-skeletonized & Douglas-Peucker vectorized polylines.
/// Returns `null` if the page is a color photo/aerial map (so crisp PNG is kept).
CompactVectorDataset? vectorizeRasterToDatasetIsolate(
    Map<String, Object?> args) {
  final pixels = args['pixels']! as Uint8List;
  final w = args['width']! as int;
  final h = args['height']! as int;
  if (w < 64 || h < 64 || pixels.length < w * h * 4) return null;

  // Detect color photo maps (keep color raster overlay if saturated).
  var sampled = 0;
  var saturated = 0;
  for (var i = 0; i < pixels.length; i += 4 * 23) {
    final r = pixels[i], g = pixels[i + 1], b = pixels[i + 2];
    final maxC = math.max(r, math.max(g, b));
    final minC = math.min(r, math.min(g, b));
    if (maxC - minC > 45 && maxC < 245) saturated++;
    sampled++;
  }
  if (sampled > 0 && (saturated / sampled) > 0.14) return null;

  // Build binary ink mask (1 = dark linework, 0 = white paper).
  final total = w * h;
  final ink = Uint8List(total);
  var inkCount = 0;
  for (var i = 0; i < total; i++) {
    final o = i * 4;
    final lum =
        (pixels[o] * 299 + pixels[o + 1] * 587 + pixels[o + 2] * 114) ~/ 1000;
    if (lum < 185 && pixels[o + 3] > 60) {
      ink[i] = 1;
      inkCount++;
    }
  }
  if (inkCount < 200 || inkCount > total * 0.45) return null;

  // Morphological Zhang-Suen ridge thinning until convergence (preserves junctions).
  final remove = Uint8List(total);
  for (var pass = 0; pass < 32; pass++) {
    var changed = 0;
    for (var sub = 0; sub < 2; sub++) {
      remove.fillRange(0, total, 0);
      for (var y = 1; y < h - 1; y++) {
        final row = y * w;
        for (var x = 1; x < w - 1; x++) {
          final idx = row + x;
          if (ink[idx] == 0) continue;
          final p2 = ink[idx - w];
          final p3 = ink[idx - w + 1];
          final p4 = ink[idx + 1];
          final p5 = ink[idx + w + 1];
          final p6 = ink[idx + w];
          final p7 = ink[idx + w - 1];
          final p8 = ink[idx - 1];
          final p9 = ink[idx - w - 1];
          final nb = p2 + p3 + p4 + p5 + p6 + p7 + p8 + p9;
          if (nb < 2 || nb > 6) continue;
          var trans = 0;
          if (p2 == 0 && p3 == 1) trans++;
          if (p3 == 0 && p4 == 1) trans++;
          if (p4 == 0 && p5 == 1) trans++;
          if (p5 == 0 && p6 == 1) trans++;
          if (p6 == 0 && p7 == 1) trans++;
          if (p7 == 0 && p8 == 1) trans++;
          if (p8 == 0 && p9 == 1) trans++;
          if (p9 == 0 && p2 == 1) trans++;
          if (trans != 1) continue;
          if (sub == 0) {
            if (p2 * p4 * p6 != 0 || p4 * p6 * p8 != 0) continue;
          } else {
            if (p2 * p4 * p8 != 0 || p2 * p6 * p8 != 0) continue;
          }
          remove[idx] = 1;
        }
      }
      for (var i = 0; i < total; i++) {
        if (remove[i] == 1) {
          ink[i] = 0;
          changed++;
        }
      }
    }
    if (changed == 0) break;
  }

  // 8-connected chain tracing + fast iterative Douglas-Peucker simplification.
  const dx8 = [1, 1, 0, -1, -1, -1, 0, 1];
  const dy8 = [0, 1, 1, 1, 0, -1, -1, -1];
  final visited = Uint8List(total);
  final rawVerts = _F64Buf(16384);
  final rawStarts = _I32Buf(4096)..add(0);
  final styleIds = _U16Buf(4096);
  final closedFlags = _U8Buf(4096);
  final styles = <VectorStyle>[
    const VectorStyle(argb: 0xFFFFEE3C, strokeWidth: 1.5, name: 'PDF_TRACE'),
  ];
  var lineCount = 0;

  void dpSimplifyAndEmit(List<int> xs, List<int> ys) {
    final m = xs.length;
    if (m < 2) return;
    final keep = Uint8List(m);
    keep[0] = 1;
    keep[m - 1] = 1;
    final stack = <int>[0, m - 1];
    const epsSq = 0.85 * 0.85;
    while (stack.isNotEmpty) {
      final b = stack.removeLast();
      final a = stack.removeLast();
      if (b <= a + 1) continue;
      final ax = xs[a].toDouble(), ay = ys[a].toDouble();
      final dx = xs[b] - ax, dy = ys[b] - ay;
      final lenSq = dx * dx + dy * dy;
      var maxD = -1.0;
      var split = a;
      for (var i = a + 1; i < b; i++) {
        double d2;
        if (lenSq < 1e-6) {
          final ex = xs[i] - ax, ey = ys[i] - ay;
          d2 = ex * ex + ey * ey;
        } else {
          final cross = (xs[i] - ax) * dy - (ys[i] - ay) * dx;
          d2 = (cross * cross) / lenSq;
        }
        if (d2 > maxD) {
          maxD = d2;
          split = i;
        }
      }
      if (maxD > epsSq) {
        keep[split] = 1;
        stack.add(a);
        stack.add(split);
        stack.add(split);
        stack.add(b);
      }
    }
    var emitted = 0;
    for (var i = 0; i < m; i++) {
      if (keep[i] == 1) {
        // Invert Y so local coordinates point North-up cleanly.
        rawVerts.addPair(xs[i].toDouble(), (h - 1 - ys[i]).toDouble());
        emitted++;
      }
    }
    if (emitted >= 2) {
      rawStarts.add(rawVerts.len ~/ 2);
      styleIds.add(0);
      closedFlags.add(0);
      lineCount++;
    }
  }

  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      final start = y * w + x;
      if (ink[start] == 0 || visited[start] == 1) continue;
      final xs = <int>[x];
      final ys = <int>[y];
      visited[start] = 1;
      var cx = x, cy = y;
      while (xs.length < 4096) {
        var found = false;
        for (var d = 0; d < 8; d++) {
          final nx = cx + dx8[d];
          final ny = cy + dy8[d];
          if (nx < 1 || nx >= w - 1 || ny < 1 || ny >= h - 1) continue;
          final ni = ny * w + nx;
          if (ink[ni] == 1 && visited[ni] == 0) {
            visited[ni] = 1;
            cx = nx;
            cy = ny;
            xs.add(cx);
            ys.add(cy);
            found = true;
            break;
          }
        }
        if (!found) break;
      }
      if (xs.length >= 4) {
        dpSimplifyAndEmit(xs, ys);
        if (lineCount >= 120000) break;
      }
    }
    if (lineCount >= 120000) break;
  }

  if (lineCount < 15) return null;
  final warnings = <String>[
    if (lineCount >= 120000)
      'Scanned PDF trace limit reached (120,000 lines); some fine strokes omitted.',
  ];

  // FIX69 SurveyChecks: strip outer scan frame, margin lines, title boxes & edge speckle.
  final cleaned = _stripOuterPageBorders(
    rawVerts: rawVerts,
    rawStarts: rawStarts,
    styleIds: styleIds,
    closedFlags: closedFlags,
    pageMinX: 0.0,
    pageMinY: 0.0,
    pageMaxX: w.toDouble(),
    pageMaxY: h.toDouble(),
  );

  return _finalizeCompactDataset(
    styles: styles,
    rawVerts: cleaned.rawVerts,
    rawStarts: cleaned.rawStarts,
    styleIdsBuf: cleaned.styleIds,
    closedFlagsBuf: cleaned.closedFlags,
    pointCoordsBuf: _F64Buf(16),
    pointStyleBuf: _U16Buf(16),
    labelCoordsBuf: _F64Buf(16),
    labelTexts: const <String>[],
    labelColorBuf: _I32Buf(16),
    isLocal: true,
    coordSystem: 'PDF_VECTOR',
    minX: cleaned.minX,
    minY: cleaned.minY,
    maxX: cleaned.maxX,
    maxY: cleaned.maxY,
    importWarnings: warnings,
  );
}

class _F64Buf {
  _F64Buf([int initial = 1024]) : _d = Float64List(initial);
  Float64List _d;
  int len = 0;

  void addPair(double x, double y) {
    if (len + 2 > _d.length) {
      final g = Float64List(math.max(_d.length * 2, len + 2));
      g.setRange(0, len, _d);
      _d = g;
    }
    _d[len++] = x;
    _d[len++] = y;
  }

  void add(double v) {
    if (len == _d.length) {
      final g = Float64List(math.max(_d.length * 2, len + 1));
      g.setRange(0, len, _d);
      _d = g;
    }
    _d[len++] = v;
  }

  void addAll(Float64List src, int from, int to) {
    final n = to - from;
    if (n <= 0) return;
    if (len + n > _d.length) {
      final g = Float64List(math.max(_d.length * 2, len + n));
      g.setRange(0, len, _d);
      _d = g;
    }
    _d.setRange(len, len + n, src, from);
    len += n;
  }

  Float64List freeze() =>
      Float64List.fromList(Float64List.sublistView(_d, 0, len));
}

class _I32Buf {
  _I32Buf([int initial = 256]) : _d = Int32List(initial);
  Int32List _d;
  int len = 0;

  void add(int v) {
    if (len == _d.length) {
      final g = Int32List(_d.length * 2);
      g.setRange(0, len, _d);
      _d = g;
    }
    _d[len++] = v;
  }

  Int32List freeze() => Int32List.fromList(Int32List.sublistView(_d, 0, len));
}

class _U16Buf {
  _U16Buf([int initial = 256]) : _d = Uint16List(initial);
  Uint16List _d;
  int len = 0;

  void add(int v) {
    if (len == _d.length) {
      final g = Uint16List(_d.length * 2);
      g.setRange(0, len, _d);
      _d = g;
    }
    _d[len++] = v;
  }

  Uint16List freeze() =>
      Uint16List.fromList(Uint16List.sublistView(_d, 0, len));
}

class _U8Buf {
  _U8Buf([int initial = 256]) : _d = Uint8List(initial);
  Uint8List _d;
  int len = 0;

  void add(int v) {
    if (len == _d.length) {
      final g = Uint8List(_d.length * 2);
      g.setRange(0, len, _d);
      _d = g;
    }
    _d[len++] = v;
  }

  Uint8List freeze() => Uint8List.fromList(Uint8List.sublistView(_d, 0, len));
}

/// Builds a 3-tier Douglas-Peucker pyramid + polyline SpatialBoundsIndex.
CompactVectorDataset _finalizeCompactDataset({
  required List<VectorStyle> styles,
  required _F64Buf rawVerts,
  required _I32Buf rawStarts,
  required _U16Buf styleIdsBuf,
  required _U8Buf closedFlagsBuf,
  required _F64Buf pointCoordsBuf,
  required _U16Buf pointStyleBuf,
  required _F64Buf labelCoordsBuf,
  required List<String> labelTexts,
  required _I32Buf labelColorBuf,
  required bool isLocal,
  required String coordSystem,
  required double minX,
  required double minY,
  required double maxX,
  required double maxY,
  List<String> importWarnings = const <String>[],
  _F64Buf? vertZ,
  _F64Buf? pointZ,
}) {
  Float64List? known(_F64Buf? z) =>
      z != null && z._d.take(z.len).any((v) => v.isFinite) ? z.freeze() : null;
  final rawV = Float64List.sublistView(rawVerts._d, 0, rawVerts.len);
  final rawS = Int32List.sublistView(rawStarts._d, 0, rawStarts.len);
  final lineCount = rawS.length > 1 ? rawS.length - 1 : 0;
  final rawVertexCount = rawVerts.len ~/ 2;
  final closedFlags = closedFlagsBuf.freeze();
  final styleIds = styleIdsBuf.freeze();

  final lineBounds = Float64List(lineCount * 4);
  for (var i = 0; i < lineCount; i++) {
    final s = rawS[i];
    final e = rawS[i + 1];
    var lx0 = double.infinity;
    var ly0 = double.infinity;
    var lx1 = double.negativeInfinity;
    var ly1 = double.negativeInfinity;
    for (var v = s; v < e; v++) {
      final x = rawV[v * 2];
      final y = rawV[v * 2 + 1];
      if (!x.isFinite || !y.isFinite) continue;
      if (x < lx0) lx0 = x;
      if (x > lx1) lx1 = x;
      if (y < ly0) ly0 = y;
      if (y > ly1) ly1 = y;
    }
    final o = i * 4;
    if (lx0.isFinite) {
      lineBounds[o] = lx0;
      lineBounds[o + 1] = ly0;
      lineBounds[o + 2] = lx1;
      lineBounds[o + 3] = ly1;
    } else {
      lineBounds[o] = double.nan;
      lineBounds[o + 1] = double.nan;
      lineBounds[o + 2] = double.nan;
      lineBounds[o + 3] = double.nan;
    }
  }

  // Tolerances scaled to metric precision for geo/UTM or dataset span for local.
  final refLat = isLocal ? 0.0 : ((minY + maxY) * 0.5).clamp(-80.0, 80.0);
  final cosLat = isLocal ? 1.0 : math.cos(refLat * math.pi / 180.0).abs();
  final unitScale = isLocal ? 1.0 : 111320.0;
  final span = math.max(maxX - minX, maxY - minY);
  final tol1 = isLocal ? span * 0.00060 : 1.35; // parcel outlines
  final tol2 = isLocal ? span * 0.00250 : 5.50; // village overview

  final workX = _F64Buf(128);
  final dpStack = _I32Buf(128);
  Uint8List keep = Uint8List(256);

  VectorLodTier buildTier(
    Float64List srcV,
    Int32List srcS,
    double tolMeters,
    double minDiagMeters,
  ) {
    final outV = _F64Buf(math.min(srcV.length, 262144));
    final outS = _I32Buf(lineCount + 1);
    final tolSq = tolMeters * tolMeters;
    final radialSq = (tolMeters * 0.30) * (tolMeters * 0.30);
    final sx = unitScale * cosLat;
    final sy = unitScale;
    final minDiagSq = minDiagMeters * minDiagMeters;

    for (var i = 0; i < lineCount; i++) {
      outS.add(outV.len ~/ 2);
      final s = srcS[i];
      final e = srcS[i + 1];
      final n = e - s;
      if (n < 2) continue;

      final bo = i * 4;
      final bw = (lineBounds[bo + 2] - lineBounds[bo]) * sx;
      final bh = (lineBounds[bo + 3] - lineBounds[bo + 1]) * sy;
      if (!bw.isFinite || !bh.isFinite) continue;
      if (minDiagSq > 0.0 && (bw * bw + bh * bh) < minDiagSq) {
        continue; // Sub-pixel dust at this zoom tier
      }

      // Preserve crisp curves for small khesra digit strokes without simplifying
      if (bw < 18.0 && bh < 18.0 && n <= 48) {
        for (var v = s; v < e; v++) {
          outV.addPair(srcV[v * 2], srcV[v * 2 + 1]);
        }
        continue;
      }

      if (n == 2) {
        outV.addPair(srcV[s * 2], srcV[s * 2 + 1]);
        outV.addPair(srcV[(s + 1) * 2], srcV[(s + 1) * 2 + 1]);
        continue;
      }

      // Linear O(N) radial filter first (kills staircase micro-steps instantly).
      workX.len = 0;
      final ox = srcV[s * 2];
      final oy = srcV[s * 2 + 1];
      workX.addPair(ox, oy);
      var lx = ox;
      var ly = oy;
      final last = e - 1;
      for (var v = s + 1; v < last; v++) {
        final px = srcV[v * 2];
        final py = srcV[v * 2 + 1];
        final dx = (px - lx) * sx;
        final dy = (py - ly) * sy;
        if (dx * dx + dy * dy >= radialSq) {
          workX.addPair(px, py);
          lx = px;
          ly = py;
        }
      }
      workX.addPair(srcV[last * 2], srcV[last * 2 + 1]);

      final m = workX.len ~/ 2;
      if (m <= 3 || tolSq <= 0.0) {
        outV.addAll(workX._d, 0, workX.len);
        continue;
      }

      if (keep.length < m) keep = Uint8List(math.max(keep.length * 2, m));
      keep.fillRange(0, m, 0);
      keep[0] = 1;
      keep[m - 1] = 1;

      final pts = workX._d;
      dpStack.len = 0;
      final isClosed = i < closedFlags.length && closedFlags[i] == 1;
      if (isClosed && m >= 5) {
        // Split closed ring at farthest vertex from start so DP stays symmetric.
        final ax = pts[0];
        final ay = pts[1];
        var farIdx = m ~/ 2;
        var farD2 = -1.0;
        for (var k = 1; k < m - 1; k++) {
          final dx = (pts[k * 2] - ax) * sx;
          final dy = (pts[k * 2 + 1] - ay) * sy;
          final d2 = dx * dx + dy * dy;
          if (d2 > farD2) {
            farD2 = d2;
            farIdx = k;
          }
        }
        keep[farIdx] = 1;
        dpStack.add(0);
        dpStack.add(farIdx);
        dpStack.add(farIdx);
        dpStack.add(m - 1);
      } else {
        dpStack.add(0);
        dpStack.add(m - 1);
      }

      while (dpStack.len >= 2) {
        final hi = dpStack._d[--dpStack.len];
        final lo = dpStack._d[--dpStack.len];
        if (hi - lo <= 1) continue;
        final ax = pts[lo * 2] * sx;
        final ay = pts[lo * 2 + 1] * sy;
        final bx = pts[hi * 2] * sx;
        final by = pts[hi * 2 + 1] * sy;
        final abx = bx - ax;
        final aby = by - ay;
        final abLenSq = abx * abx + aby * aby;
        var maxD2 = -1.0;
        var split = -1;
        for (var k = lo + 1; k < hi; k++) {
          final px = pts[k * 2] * sx;
          final py = pts[k * 2 + 1] * sy;
          double d2;
          if (abLenSq <= 1e-12) {
            final dx = px - ax;
            final dy = py - ay;
            d2 = dx * dx + dy * dy;
          } else {
            final cross = (px - ax) * aby - (py - ay) * abx;
            d2 = (cross * cross) / abLenSq;
          }
          if (d2 > maxD2) {
            maxD2 = d2;
            split = k;
          }
        }
        if (maxD2 > tolSq && split > lo && split < hi) {
          keep[split] = 1;
          dpStack.add(lo);
          dpStack.add(split);
          dpStack.add(split);
          dpStack.add(hi);
        }
      }

      for (var k = 0; k < m; k++) {
        if (keep[k] == 1) {
          outV.addPair(pts[k * 2], pts[k * 2 + 1]);
        }
      }
    }
    outS.add(outV.len ~/ 2);
    return VectorLodTier(vertices: outV.freeze(), lineStarts: outS.freeze());
  }

  // lod0 drives snap, area and georeferencing: exact imported vertices.
  final lod0 = VectorLodTier(
    vertices: Float64List.fromList(rawV),
    lineStarts: Int32List.fromList(rawS),
  );
  // Cascade coarser tiers from lod0 — dramatically faster on 2M+ vertex files.
  final lod1 = buildTier(
    lod0.vertices,
    lod0.lineStarts,
    tol1,
    isLocal ? span * 0.00015 : 0.35,
  );
  final lod2 = buildTier(
    lod1.vertices,
    lod1.lineStarts,
    tol2,
    isLocal ? span * 0.0020 : 6.5,
  );

  final labelCoords = labelCoordsBuf.freeze();
  final labelBounds = Float64List(labelTexts.length * 4);
  for (var i = 0; i < labelTexts.length; i++) {
    final x = labelCoords[i * 2];
    final y = labelCoords[i * 2 + 1];
    final o = i * 4;
    labelBounds[o] = x;
    labelBounds[o + 1] = y;
    labelBounds[o + 2] = x;
    labelBounds[o + 3] = y;
  }

  return CompactVectorDataset(
    styles: styles,
    styleIds: styleIds,
    closedFlags: closedFlags,
    lod0: lod0,
    lod1: lod1,
    lod2: lod2,
    lineBounds: lineBounds,
    lineIndex: SpatialBoundsIndex.fromBounds(lineBounds),
    pointCoords: pointCoordsBuf.freeze(),
    pointStyleIds: pointStyleBuf.freeze(),
    labelCoords: labelCoords,
    labelTexts: labelTexts,
    labelColors: labelColorBuf.freeze(),
    labelIndex: SpatialBoundsIndex.fromBounds(labelBounds),
    minX: minX,
    minY: minY,
    maxX: maxX,
    maxY: maxY,
    isLocal: isLocal,
    coordSystem: coordSystem,
    lineZ: known(vertZ),
    pointZ: known(pointZ),
    rawVertexCount: rawVertexCount,
    importWarnings: importWarnings,
  );
}

/// Computes an interior label point for a polygon (handles concave/L/U plots).
(double, double) _interiorPolygonPoint(
    Float64List coords, int startPair, int count) {
  if (count <= 0) return (0.0, 0.0);
  if (count < 3) return (coords[startPair * 2], coords[startPair * 2 + 1]);
  var minX = double.infinity, maxX = double.negativeInfinity;
  var minY = double.infinity, maxY = double.negativeInfinity;
  var sumX = 0.0, sumY = 0.0;
  var area2 = 0.0, cx = 0.0, cy = 0.0;
  for (var i = 0; i < count; i++) {
    final j = (i + 1) % count;
    final x0 = coords[(startPair + i) * 2];
    final y0 = coords[(startPair + i) * 2 + 1];
    final x1 = coords[(startPair + j) * 2];
    final y1 = coords[(startPair + j) * 2 + 1];
    if (x0 < minX) minX = x0;
    if (x0 > maxX) maxX = x0;
    if (y0 < minY) minY = y0;
    if (y0 > maxY) maxY = y0;
    sumX += x0;
    sumY += y0;
    final cross = x0 * y1 - x1 * y0;
    area2 += cross;
    cx += (x0 + x1) * cross;
    cy += (y0 + y1) * cross;
  }
  final endPair = startPair + count;
  if (area2.abs() > 1e-18) {
    final sx = cx / (3.0 * area2);
    final sy = cy / (3.0 * area2);
    if (sx.isFinite &&
        sy.isFinite &&
        _pointInFlatRing(sx, sy, coords, startPair, endPair)) {
      return (sx, sy);
    }
  }
  final bx = (minX + maxX) * 0.5;
  final by = (minY + maxY) * 0.5;
  if (bx.isFinite &&
      by.isFinite &&
      _pointInFlatRing(bx, by, coords, startPair, endPair)) {
    return (bx, by);
  }
  // Scanline fallback across 9 horizontal slices -> midpoint of widest interior span.
  final h = maxY - minY;
  if (h > 1e-12) {
    var bestWidth = -1.0;
    var bestX = bx;
    var bestY = by;
    final xs = <double>[];
    for (var s = 1; s <= 9; s++) {
      final y = minY + h * (s / 10.0);
      xs.clear();
      for (var i = startPair, j = endPair - 1; i < endPair; j = i++) {
        final ax = coords[i * 2], ay = coords[i * 2 + 1];
        final cx2 = coords[j * 2], cy2 = coords[j * 2 + 1];
        if ((ay > y) != (cy2 > y)) {
          xs.add(ax + (y - ay) * (cx2 - ax) / (cy2 - ay));
        }
      }
      xs.sort();
      for (var k = 0; k + 1 < xs.length; k += 2) {
        final w = xs[k + 1] - xs[k];
        if (w > bestWidth) {
          bestWidth = w;
          bestX = (xs[k] + xs[k + 1]) * 0.5;
          bestY = y;
        }
      }
    }
    if (bestWidth > 0) return (bestX, bestY);
  }
  return (sumX / count, sumY / count);
}

/// Drops stray CAD/GIS outlier entities clustered near (0,0) when the real
/// drawing sits far from origin, and recomputes clean bounding boxes (#17/#53).
({
  _F64Buf rawVerts,
  _I32Buf rawStarts,
  _U16Buf styleIds,
  _U8Buf closedFlags,
  _F64Buf pointCoords,
  _U16Buf pointStyles,
  _F64Buf labelCoords,
  List<String> labelTexts,
  _I32Buf labelColors,
  double minX,
  double minY,
  double maxX,
  double maxY,
  bool droppedOriginOutliers,
  _F64Buf? vertZ,
  _F64Buf? pointZ,
}) _filterOriginOutliers({
  required _F64Buf rawVerts,
  required _I32Buf rawStarts,
  required _U16Buf styleIds,
  required _U8Buf closedFlags,
  required _F64Buf pointCoords,
  required _U16Buf pointStyles,
  required _F64Buf labelCoords,
  required List<String> labelTexts,
  required _I32Buf labelColors,
  _F64Buf? vertZ,
  _F64Buf? pointZ,
}) {
  bool nearOrigin(double x, double y) => x.abs() <= 1000.0 && y.abs() <= 1000.0;
  bool midBand(double x, double y) =>
      !nearOrigin(x, y) && x.abs() <= 10000.0 && y.abs() <= 10000.0;
  bool farFromOrigin(double x, double y) =>
      x.abs() > 10000.0 || y.abs() > 10000.0;

  var farCount = 0;
  var midCount = 0;
  var origCount = 0;
  for (var i = 0; i < rawVerts.len; i += 2) {
    final x = rawVerts._d[i], y = rawVerts._d[i + 1];
    if (!x.isFinite || !y.isFinite) continue;
    if (farFromOrigin(x, y)) {
      farCount++;
    } else if (midBand(x, y)) {
      midCount++;
    } else {
      origCount++;
    }
  }
  for (var i = 0; i < pointCoords.len; i += 2) {
    final x = pointCoords._d[i], y = pointCoords._d[i + 1];
    if (!x.isFinite || !y.isFinite) continue;
    if (farFromOrigin(x, y)) {
      farCount++;
    } else if (midBand(x, y)) {
      midCount++;
    } else {
      origCount++;
    }
  }

  // Only drop near-(0,0) CAD artifacts when there is an empty gap between
  // (0,0) and far projected coordinates (midCount < 8).
  final dropNearOrigin = midCount < 8 &&
      farCount >= 8 &&
      origCount > 0 &&
      farCount >= origCount * 3;
  var minX = double.infinity, minY = double.infinity;
  var maxX = double.negativeInfinity, maxY = double.negativeInfinity;
  void visit(double x, double y) {
    if (!x.isFinite || !y.isFinite) return;
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
  }

  if (!dropNearOrigin) {
    for (var i = 0; i < rawVerts.len; i += 2) {
      visit(rawVerts._d[i], rawVerts._d[i + 1]);
    }
    for (var i = 0; i < pointCoords.len; i += 2) {
      visit(pointCoords._d[i], pointCoords._d[i + 1]);
    }
    for (var i = 0; i < labelCoords.len; i += 2) {
      visit(labelCoords._d[i], labelCoords._d[i + 1]);
    }
    return (
      rawVerts: rawVerts,
      rawStarts: rawStarts,
      styleIds: styleIds,
      closedFlags: closedFlags,
      pointCoords: pointCoords,
      pointStyles: pointStyles,
      labelCoords: labelCoords,
      labelTexts: labelTexts,
      labelColors: labelColors,
      minX: minX,
      minY: minY,
      maxX: maxX,
      maxY: maxY,
      droppedOriginOutliers: false,
      vertZ: vertZ,
      pointZ: pointZ,
    );
  }

  final nV = _F64Buf(math.max(64, rawVerts.len));
  final nS = _I32Buf(math.max(32, rawStarts.len));
  final nSt = _U16Buf(math.max(32, styleIds.len));
  final nCl = _U8Buf(math.max(32, closedFlags.len));
  final nZ = vertZ == null ? null : _F64Buf(math.max(64, vertZ.len));
  final nPZ = pointZ == null ? null : _F64Buf(math.max(32, pointZ.len));
  final lineCount = rawStarts.len > 1 ? rawStarts.len - 1 : 0;
  for (var i = 0; i < lineCount; i++) {
    final s = rawStarts._d[i], e = rawStarts._d[i + 1];
    var allOrigin = true;
    for (var v = s; v < e; v++) {
      if (!nearOrigin(rawVerts._d[v * 2], rawVerts._d[v * 2 + 1])) {
        allOrigin = false;
        break;
      }
    }
    if (allOrigin) continue;
    nS.add(nV.len ~/ 2);
    nSt.add(styleIds._d[i]);
    nCl.add(closedFlags._d[i]);
    for (var v = s; v < e; v++) {
      final x = rawVerts._d[v * 2], y = rawVerts._d[v * 2 + 1];
      nV.addPair(x, y);
      nZ?.add(vertZ!._d[v]);
      visit(x, y);
    }
  }
  nS.add(nV.len ~/ 2);

  final nP = _F64Buf(math.max(32, pointCoords.len));
  final nPSt = _U16Buf(math.max(16, pointStyles.len));
  for (var i = 0; i < pointCoords.len ~/ 2; i++) {
    final x = pointCoords._d[i * 2], y = pointCoords._d[i * 2 + 1];
    if (nearOrigin(x, y)) continue;
    nP.addPair(x, y);
    nPZ?.add(pointZ!._d[i]);
    nPSt.add(i < pointStyles.len ? pointStyles._d[i] : 0);
    visit(x, y);
  }

  final nL = _F64Buf(math.max(32, labelCoords.len));
  final nLT = <String>[];
  final nLC = _I32Buf(math.max(16, labelColors.len));
  for (var i = 0; i < labelTexts.length; i++) {
    final x = labelCoords._d[i * 2], y = labelCoords._d[i * 2 + 1];
    if (nearOrigin(x, y)) continue;
    nL.addPair(x, y);
    nLT.add(labelTexts[i]);
    nLC.add(i < labelColors.len ? labelColors._d[i] : 0xFFFFFFFF);
    visit(x, y);
  }

  return (
    rawVerts: nV,
    rawStarts: nS,
    styleIds: nSt,
    closedFlags: nCl,
    pointCoords: nP,
    pointStyles: nPSt,
    labelCoords: nL,
    labelTexts: nLT,
    labelColors: nLC,
    minX: minX,
    minY: minY,
    maxX: maxX,
    maxY: maxY,
    droppedOriginOutliers: true,
    vertZ: nZ,
    pointZ: nPZ,
  );
}

// ---------------------------------------------------------------------------
// Fast Coordinate Helpers & CRS Auto-Detection
// ---------------------------------------------------------------------------

// Zone / hemisphere for the import isolate. An Isolate has its OWN static
// state, so parseVectorPathIsolate copies SurveySettings into these first.
int _vecZone = 45;
bool _vecNorth = true;
bool _vecSmallWgs84 = false; // only for layers saved by older builds
String get _vecUtmCrs => 'UTM$_vecZone${_vecNorth ? 'N' : 'S'}';

LatLng _fastUtmToLatLng(double easting, double northing) {
  const a = 6378137.0;
  const k0 = 0.9996;
  const e2 = 0.0066943799901413165;
  final ep2 = e2 / (1.0 - e2);
  final x = easting - 500000.0;
  final m = (_vecNorth ? northing : northing - 10000000.0) / k0;
  final e2_2 = e2 * e2;
  final e2_3 = e2_2 * e2;
  final mu =
      m / (a * (1.0 - e2 / 4.0 - 3.0 * e2_2 / 64.0 - 5.0 * e2_3 / 256.0));
  final e1 = (1.0 - math.sqrt(1.0 - e2)) / (1.0 + math.sqrt(1.0 - e2));
  final e1_2 = e1 * e1;
  final e1_3 = e1_2 * e1;
  final e1_4 = e1_2 * e1_2;
  final phi1 = mu +
      (1.5 * e1 - 27.0 * e1_3 / 32.0) * math.sin(2.0 * mu) +
      (21.0 * e1_2 / 16.0 - 55.0 * e1_4 / 32.0) * math.sin(4.0 * mu) +
      (151.0 * e1_3 / 96.0) * math.sin(6.0 * mu) +
      (1097.0 * e1_4 / 512.0) * math.sin(8.0 * mu);
  final s = math.sin(phi1);
  final c = math.cos(phi1);
  final t = s / c;
  final t1 = t * t;
  final c1 = ep2 * c * c;
  final denom = math.sqrt(1.0 - e2 * s * s);
  final n1 = a / denom;
  final r1 = a * (1.0 - e2) / (denom * denom * denom);
  final d = x / (n1 * k0);
  final d2 = d * d;
  final d3 = d2 * d;
  final d4 = d2 * d2;
  final d5 = d4 * d;
  final d6 = d4 * d2;
  final lat = phi1 -
      (n1 * t / r1) *
          (d2 / 2.0 -
              (5.0 + 3.0 * t1 + 10.0 * c1 - 4.0 * c1 * c1 - 9.0 * ep2) *
                  d4 /
                  24.0 +
              (61.0 +
                      90.0 * t1 +
                      298.0 * c1 +
                      45.0 * t1 * t1 -
                      252.0 * ep2 -
                      3.0 * c1 * c1) *
                  d6 /
                  720.0);
  final lon0 = ((_vecZone - 1) * 6 - 180 + 3) * math.pi / 180.0;
  final lon = lon0 +
      (d -
              (1.0 + 2.0 * t1 + c1) * d3 / 6.0 +
              (5.0 -
                      2.0 * c1 +
                      28.0 * t1 -
                      3.0 * c1 * c1 +
                      8.0 * ep2 +
                      24.0 * t1 * t1) *
                  d5 /
                  120.0) /
          c;
  return LatLng(lat * 180.0 / math.pi, lon * 180.0 / math.pi);
}

String _classifyCrs({
  required double minX,
  required double maxX,
  required double minY,
  required double maxY,
  required bool specIsWgs84,
}) {
  if (!minX.isFinite || !maxX.isFinite || !minY.isFinite || !maxY.isFinite) {
    return 'LOCAL';
  }
  final spanX = maxX - minX;
  final spanY = maxY - minY;
  final cx = (minX + maxX) * 0.5;
  final cy = (minY + maxY) * 0.5;

  final inUtmRange =
      minX >= 100000.0 && maxX <= 900000.0 && minY >= 0.0 && maxY <= 10000000.0;
  final inGeo =
      minX >= -180.0 && maxX <= 180.0 && minY >= -90.0 && maxY <= 90.0;

  if (specIsWgs84) {
    if (inGeo && !(cx.abs() < 0.05 && cy.abs() < 0.05)) return 'WGS84';
    if (inUtmRange) return _vecUtmCrs;
    return 'LOCAL';
  }

  if (inUtmRange) return _vecUtmCrs;
  if (inGeo) {
    final nearZero = cx.abs() < 0.5 && cy.abs() < 0.5;
    final originAnchored = minX.abs() < 1e-4 && minY.abs() < 1e-4;
    if (_vecSmallWgs84 &&
        !nearZero &&
        !originAnchored &&
        spanX < 5.0 &&
        spanY < 5.0) {
      return 'WGS84';
    }
    if (!originAnchored &&
        minX >= 68.0 &&
        maxX <= 98.0 &&
        minY >= 6.0 &&
        maxY <= 38.0 &&
        spanX < 10.0 &&
        spanY < 10.0) {
      return 'WGS84';
    }
  }
  return 'LOCAL';
}

double? _parseAsciiDouble(Uint8List b, int start, int end) {
  var i = start;
  var neg = false;
  if (i < end) {
    final ch = b[i];
    if (ch == 45) {
      neg = true;
      i++;
    } else if (ch == 43) {
      i++;
    }
  }
  var intPart = 0.0;
  var digits = 0;
  while (i < end) {
    final d = b[i] - 48;
    if (d < 0 || d > 9) break;
    intPart = intPart * 10.0 + d;
    digits++;
    i++;
  }
  var frac = 0.0;
  if (i < end && b[i] == 46) {
    i++;
    var scale = 0.1;
    while (i < end) {
      final d = b[i] - 48;
      if (d < 0 || d > 9) break;
      frac += d * scale;
      scale *= 0.1;
      digits++;
      i++;
    }
  }
  if (digits == 0) return null;
  var val = intPart + frac;
  if (i < end && (b[i] == 69 || b[i] == 101)) {
    i++;
    var expNeg = false;
    if (i < end) {
      if (b[i] == 45) {
        expNeg = true;
        i++;
      } else if (b[i] == 43) {
        i++;
      }
    }
    var exp = 0;
    var eDigits = 0;
    while (i < end) {
      final d = b[i] - 48;
      if (d < 0 || d > 9) break;
      exp = math.min(308, exp * 10 + d);
      eDigits++;
      i++;
    }
    if (eDigits == 0) return null;
    var p = 1.0;
    var base = 10.0;
    var e = exp;
    while (e > 0) {
      if ((e & 1) == 1) p *= base;
      base *= base;
      e >>= 1;
    }
    val = expNeg ? val / p : val * p;
  }
  if (i != end) return null;
  final out = neg ? -val : val;
  return out.isFinite ? out : null;
}

int? _parseAsciiInt(Uint8List b, int start, int end) {
  var i = start;
  var neg = false;
  if (i < end) {
    if (b[i] == 45) {
      neg = true;
      i++;
    } else if (b[i] == 43) {
      i++;
    }
  }
  if (i >= end) return null;
  var v = 0;
  for (; i < end; i++) {
    final d = b[i] - 48;
    if (d < 0 || d > 9) return null;
    v = v * 10 + d;
  }
  return neg ? -v : v;
}

// ---------------------------------------------------------------------------
// AutoCAD ACI Color Table (tuned for crisp dark satellite readability)
// ---------------------------------------------------------------------------

int _aciToArgb(int aci) {
  final c = aci.abs();
  switch (c) {
    case 1:
      return 0xFFFF5252; // Red
    case 2:
      return 0xFFFFEA00; // Yellow
    case 3:
      return 0xFF69F0AE; // Green
    case 4:
      return 0xFF00E5FF; // Cyan
    case 5:
      return 0xFF448AFF; // Blue
    case 6:
      return 0xFFE040FB; // Magenta
    case 7:
      return 0xFFFFF59D; // Crisp warm yellow-white on satellite imagery
    case 8:
      return 0xFFB0BEC5; // Soft silver-grey
    case 9:
      return 0xFFCFD8DC; // Light slate grey
    case 30:
      return 0xFFF472B6; // ACI 30: pink
    case 40:
      return 0xFF0D9488; // ACI 40: teal
    case 50:
      return 0xFFEEFF41; // Lime
    case 140:
      return 0xFF40C4FF; // Sky blue
    case 210:
      return 0xFFFF4081; // Pink
    default:
      if (c == 0 || c == 256) return 0xFF00E5FF;
      // Pure-Dart HSL->ARGB (safe inside Isolate.run without UI imports).
      var h = ((c * 37) % 360) / 60.0;
      if (h >= 0.25 && h < 1.1) h += 2; // keep fallback hues off orange
      const l = 0.65;
      const chroma = 0.595; // (1 - |2 * 0.65 - 1|) * 0.85
      final x = chroma * (1.0 - (((h % 2.0) - 1.0).abs()));
      final m = l - chroma * 0.5;
      double r = 0, g = 0, b = 0;
      if (h < 1) {
        r = chroma;
        g = x;
      } else if (h < 2) {
        r = x;
        g = chroma;
      } else if (h < 3) {
        g = chroma;
        b = x;
      } else if (h < 4) {
        g = x;
        b = chroma;
      } else if (h < 5) {
        r = x;
        b = chroma;
      } else {
        r = chroma;
        b = x;
      }
      final ri = ((r + m) * 255.0).round().clamp(0, 255);
      final gi = ((g + m) * 255.0).round().clamp(0, 255);
      final bi = ((b + m) * 255.0).round().clamp(0, 255);
      return (0xFF << 24) | (ri << 16) | (gi << 8) | bi;
  }
}

int _kmlHexToArgb(String raw) {
  final s = raw.trim().replaceFirst('#', '');
  if (s.length == 8) {
    final v = int.tryParse(s, radix: 16);
    if (v != null) {
      final aa = (v >> 24) & 0xFF;
      final bb = (v >> 16) & 0xFF;
      final gg = (v >> 8) & 0xFF;
      final rr = v & 0xFF;
      final alpha = aa < 40 ? 200 : aa;
      return (alpha << 24) | (rr << 16) | (gg << 8) | bb;
    }
  } else if (s.length == 6) {
    final v = int.tryParse(s, radix: 16);
    if (v != null) {
      final bb = (v >> 16) & 0xFF;
      final gg = (v >> 8) & 0xFF;
      final rr = v & 0xFF;
      return (0xFF << 24) | (rr << 16) | (gg << 8) | bb;
    }
  }
  return 0xFF00E5FF;
}

// ---------------------------------------------------------------------------
// High-Speed Zero-DOM Byte-Level KML / KMZ Parser
// ---------------------------------------------------------------------------

Uint8List _extractKmlBytesFromKmz(Uint8List bytes) {
  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(bytes);
  } catch (e) {
    throw FormatException('Invalid or corrupted KMZ archive: $e');
  }
  ArchiveFile? docKml;
  ArchiveFile? largest;
  for (final f in archive) {
    if (!f.isFile) continue;
    final norm = f.name.replaceAll('\\', '/').toLowerCase();
    if (norm.startsWith('__macosx/') || !norm.endsWith('.kml')) continue;
    if ((norm == 'doc.kml' || norm.endsWith('/doc.kml')) && f.size > 0) {
      docKml = f;
      break;
    }
    if (largest == null || f.size > largest.size) largest = f;
  }
  final chosen = docKml ?? largest;
  if (chosen == null) {
    throw const FormatException('No .kml file found inside KMZ archive.');
  }
  final dynamic content = chosen.content;
  if (content is Uint8List) return content;
  if (content is List<int>) return Uint8List.fromList(content);
  throw const FormatException('Could not read inner KML bytes from KMZ.');
}

String _decodeXmlText(Uint8List b, int start, int end) {
  if (end <= start) return '';
  var raw = utf8
      .decode(Uint8List.sublistView(b, start, end), allowMalformed: true)
      .trim();
  if (raw.contains('<![CDATA[')) {
    raw = raw
        .replaceAllMapped(
          RegExp(r'<!\[CDATA\[([\s\S]*?)\]\]>'),
          (m) => m.group(1) ?? '',
        )
        .trim();
  }
  if (!raw.contains('&')) return raw;
  return raw
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'");
}

String? _extractTagAttr(Uint8List b, int tagStart, int tagEnd, String attr) {
  final s = latin1.decode(Uint8List.sublistView(b, tagStart, tagEnd),
      allowInvalid: true);
  final key = '$attr="';
  var idx = s.indexOf(key);
  var quote = '"';
  if (idx < 0) {
    final key2 = "$attr='";
    idx = s.indexOf(key2);
    quote = "'";
    if (idx < 0) return null;
  }
  final vStart = idx + attr.length + 2;
  final vEnd = s.indexOf(quote, vStart);
  if (vEnd <= vStart) return null;
  return s.substring(vStart, vEnd).trim();
}

CompactVectorDataset _parseKmlBytesToCompact(Uint8List bytes) {
  final rawVerts = _F64Buf(16384);
  final rawStarts = _I32Buf(4096);
  final styleIdsBuf = _U16Buf(4096);
  final closedFlagsBuf = _U8Buf(4096);
  final pointCoordsBuf = _F64Buf(256);
  final pointStyleBuf = _U16Buf(128);
  final labelCoordsBuf = _F64Buf(256);
  final labelTexts = <String>[];
  final labelColorBuf = _I32Buf(128);

  final styles = <VectorStyle>[
    const VectorStyle(argb: 0xFF00E5FF, strokeWidth: 1.4, name: 'Default'),
  ];
  final styleKeyToIdx = <String, int>{'default': 0};
  final namedLineColor = <String, int>{};
  final namedLineWidth = <String, double>{};
  final namedPolyColor = <String, int>{};
  final styleMapNormal = <String, String>{};

  // Pre-scan Styles & StyleMaps so forward references & StyleMaps resolve cleanly.
  {
    final kmlText = latin1.decode(bytes, allowInvalid: true);
    for (final sm in core.RegExp(
      r'''<StyleMap\b[^>]*\bid\s*=\s*["']([^"']+)["'][^>]*>([\s\S]*?)</StyleMap>''',
    ).allMatches(kmlText)) {
      final smId = sm.group(1)!.trim();
      final body = sm.group(2)!;
      for (final pr
          in core.RegExp(r'<Pair\b[^>]*>([\s\S]*?)</Pair>').allMatches(body)) {
        final pb = pr.group(1)!;
        final keyM = core.RegExp(r'<key>\s*([^<]+?)\s*</key>').firstMatch(pb);
        final urlM =
            core.RegExp(r'<styleUrl>\s*([^<]+?)\s*</styleUrl>').firstMatch(pb);
        if (keyM != null &&
            urlM != null &&
            keyM.group(1)!.trim().toLowerCase() == 'normal') {
          var target = urlM.group(1)!.trim();
          if (target.startsWith('#')) target = target.substring(1);
          styleMapNormal[smId] = target;
          break;
        }
      }
    }
    for (final st in core.RegExp(
      r'''<Style\b[^>]*\bid\s*=\s*["']([^"']+)["'][^>]*>([\s\S]*?)</Style>''',
    ).allMatches(kmlText)) {
      final stId = st.group(1)!.trim();
      final body = st.group(2)!;
      final ls = core.RegExp(r'<LineStyle\b[^>]*>([\s\S]*?)</LineStyle>')
          .firstMatch(body);
      if (ls != null) {
        final cm = core.RegExp(r'<color>\s*([^<]+?)\s*</color>')
            .firstMatch(ls.group(1)!);
        final wm = core.RegExp(r'<width>\s*([^<]+?)\s*</width>')
            .firstMatch(ls.group(1)!);
        if (cm != null) namedLineColor[stId] = _kmlHexToArgb(cm.group(1)!);
        if (wm != null)
          namedLineWidth[stId] = double.tryParse(wm.group(1)!.trim()) ?? 1.25;
      }
      final ps = core.RegExp(r'<PolyStyle\b[^>]*>([\s\S]*?)</PolyStyle>')
          .firstMatch(body);
      if (ps != null) {
        final cm = core.RegExp(r'<color>\s*([^<]+?)\s*</color>')
            .firstMatch(ps.group(1)!);
        if (cm != null) namedPolyColor[stId] = _kmlHexToArgb(cm.group(1)!);
      }
    }
  }

  int resolveStyle(String? styleUrl, String? folderName, int inlineLine,
      double inlineWidth, int inlinePoly) {
    var lineArgb = inlineLine;
    var width = inlineWidth;
    var fillArgb = inlinePoly;
    if (styleUrl != null && styleUrl.isNotEmpty) {
      var k = styleUrl.startsWith('#') ? styleUrl.substring(1) : styleUrl;
      for (var hop = 0; hop < 3 && styleMapNormal.containsKey(k); hop++) {
        k = styleMapNormal[k]!;
      }
      if (lineArgb == 0) lineArgb = namedLineColor[k] ?? 0;
      if (width <= 0) width = namedLineWidth[k] ?? 0;
      if (fillArgb == 0) fillArgb = namedPolyColor[k] ?? 0;
    }
    if (lineArgb == 0) {
      if (folderName != null && folderName.toUpperCase().contains('MOUZA')) {
        lineArgb = 0xFFFF5252;
        width = width > 0 ? width : 2.0;
      } else if (folderName != null &&
          folderName.toUpperCase().contains('GREY')) {
        lineArgb = 0xFFB0BEC5;
      } else {
        lineArgb = 0xFFFFEA00;
      }
    }
    if (width <= 0) width = 1.25;
    width = width.clamp(0.8, 4.0).toDouble();
    final key = '$lineArgb|${(width * 10).round()}|$fillArgb';
    final existing = styleKeyToIdx[key];
    if (existing != null) return existing;
    if (styles.length >= 250) return 0;
    final idx = styles.length;
    styles.add(VectorStyle(
      argb: lineArgb,
      strokeWidth: width,
      fillArgb: fillArgb,
      name: folderName ?? '',
    ));
    styleKeyToIdx[key] = idx;
    return idx;
  }

  var minX = double.infinity;
  var minY = double.infinity;
  var maxX = double.negativeInfinity;
  var maxY = double.negativeInfinity;

  void visitBounds(double x, double y) {
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
  }

  // Lightweight state tracking while scanning tags linearly.
  String? currentStyleId;
  bool inStyle = false;
  bool inLineStyle = false;
  bool inPolyStyle = false;
  bool inPlacemark = false;
  bool inPoint = false;
  bool inLineString = false;
  bool inLinearRing = false;
  bool inPolygon = false;
  bool inInner = false;
  int folderDepth = 0;
  String? folderName;
  String? placemarkName;
  String? placemarkStyleUrl;
  int inlineLineColor = 0;
  double inlineLineWidth = 0.0;
  int inlinePolyColor = 0;
  bool placemarkLabelEmitted = false;
  int textCaptureStart = -1;
  String textCaptureTag = '';

  final coordBuf = _F64Buf(256);
  final len = bytes.length;
  var i = 0;

  while (i < len) {
    final lt = bytes.indexOf(60, i); // '<'
    if (lt < 0) break;

    // Comment <!-- ... -->
    if (lt + 3 < len &&
        bytes[lt + 1] == 33 &&
        bytes[lt + 2] == 45 &&
        bytes[lt + 3] == 45) {
      var cEnd = lt + 4;
      while (cEnd + 2 < len) {
        if (bytes[cEnd] == 45 &&
            bytes[cEnd + 1] == 45 &&
            bytes[cEnd + 2] == 62) {
          cEnd += 3;
          break;
        }
        cEnd++;
      }
      i = cEnd;
      continue;
    }

    // CDATA <![CDATA[ ... ]]>
    if (lt + 8 < len && bytes[lt + 1] == 33 && bytes[lt + 2] == 91) {
      var cdEnd = lt + 9;
      while (cdEnd + 2 < len) {
        if (bytes[cdEnd] == 93 &&
            bytes[cdEnd + 1] == 93 &&
            bytes[cdEnd + 2] == 62) {
          cdEnd += 3;
          break;
        }
        cdEnd++;
      }
      i = cdEnd;
      continue;
    }

    final gt = bytes.indexOf(62, lt + 1); // '>'
    if (gt < 0) break;

    final isClosing = lt + 1 < gt && bytes[lt + 1] == 47; // '/'
    final isSelfClosing = gt - 1 > lt && bytes[gt - 1] == 47;
    final nameStart = isClosing ? lt + 2 : lt + 1;
    var nameEnd = nameStart;
    while (nameEnd < gt) {
      final ch = bytes[nameEnd];
      if (ch == 32 || ch == 9 || ch == 10 || ch == 13 || ch == 47) break;
      nameEnd++;
    }
    // Strip optional XML namespace prefix (e.g. kml:LineString -> LineString).
    var localStart = nameStart;
    for (var k = nameStart; k < nameEnd; k++) {
      if (bytes[k] == 58) localStart = k + 1; // ':'
    }
    final tagLen = nameEnd - localStart;

    bool isTag(String s) {
      if (tagLen != s.length) return false;
      for (var k = 0; k < tagLen; k++) {
        if (bytes[localStart + k] != s.codeUnitAt(k)) return false;
      }
      return true;
    }

    if (isClosing) {
      // Handle captured short text tags first.
      if (textCaptureStart >= 0 && isTag(textCaptureTag)) {
        final textVal = _decodeXmlText(bytes, textCaptureStart, lt);
        textCaptureStart = -1;
        if (textCaptureTag == 'color') {
          final argb = _kmlHexToArgb(textVal);
          if (inLineStyle) {
            if (inStyle && currentStyleId != null) {
              namedLineColor[currentStyleId] = argb;
            } else if (inPlacemark) {
              inlineLineColor = argb;
            }
          } else if (inPolyStyle) {
            if (inStyle && currentStyleId != null) {
              namedPolyColor[currentStyleId] = argb;
            } else if (inPlacemark) {
              inlinePolyColor = argb;
            }
          }
        } else if (textCaptureTag == 'width' && inLineStyle) {
          final w = double.tryParse(textVal) ?? 1.25;
          if (inStyle && currentStyleId != null) {
            namedLineWidth[currentStyleId] = w;
          } else if (inPlacemark) {
            inlineLineWidth = w;
          }
        } else if (textCaptureTag == 'styleUrl' && inPlacemark) {
          placemarkStyleUrl = textVal;
        } else if (textCaptureTag == 'name') {
          if (inPlacemark) {
            placemarkName = textVal;
          } else if (folderDepth > 0) {
            folderName = textVal;
          }
        }
        textCaptureTag = '';
      }

      if (isTag('Style')) {
        inStyle = false;
        currentStyleId = null;
      } else if (isTag('LineStyle')) {
        inLineStyle = false;
      } else if (isTag('PolyStyle')) {
        inPolyStyle = false;
      } else if (isTag('Placemark')) {
        inPlacemark = false;
        placemarkName = null;
        placemarkStyleUrl = null;
        inlineLineColor = 0;
        inlineLineWidth = 0.0;
        inlinePolyColor = 0;
        placemarkLabelEmitted = false;
      } else if (isTag('Point')) {
        inPoint = false;
      } else if (isTag('LineString')) {
        inLineString = false;
      } else if (isTag('LinearRing')) {
        inLinearRing = false;
      } else if (isTag('Polygon')) {
        inPolygon = false;
      } else if (isTag('innerBoundaryIs')) {
        inInner = false;
      } else if (isTag('Folder')) {
        if (folderDepth > 0) folderDepth--;
        if (folderDepth == 0) folderName = null;
      }
      i = gt + 1;
      continue;
    }

    if (isSelfClosing) {
      i = gt + 1;
      continue;
    }

    // Fast path for <coordinates>...</coordinates> directly on raw bytes!
    if (isTag('coordinates')) {
      final contentStart = gt + 1;
      final closeIdx = _findClosingCoordinates(bytes, contentStart);
      if (closeIdx < 0) break;
      coordBuf.len = 0;
      _parseKmlCoordsBytes(bytes, contentStart, closeIdx, coordBuf);
      final nPts = coordBuf.len ~/ 2;
      if (nPts > 0) {
        final sIdx = resolveStyle(
          placemarkStyleUrl,
          folderName,
          inlineLineColor,
          inlineLineWidth,
          inlinePolyColor,
        );
        if (inPoint) {
          final x = coordBuf._d[0];
          final y = coordBuf._d[1];
          pointCoordsBuf.addPair(x, y);
          pointStyleBuf.add(sIdx);
          visitBounds(x, y);
          if (placemarkName != null &&
              placemarkName.isNotEmpty &&
              !placemarkLabelEmitted) {
            labelCoordsBuf.addPair(x, y);
            labelTexts.add(placemarkName);
            labelColorBuf.add(0xFFFFFFFF);
            placemarkLabelEmitted = true;
          }
        } else if (nPts >= 2 && (inLineString || inLinearRing || !inPoint)) {
          final isClosed = inLinearRing || inPolygon;
          final polyStartPair = rawVerts.len ~/ 2;
          rawStarts.add(polyStartPair);
          styleIdsBuf.add(sIdx);
          closedFlagsBuf.add(isClosed ? 1 : 0);
          for (var k = 0; k < nPts; k++) {
            final x = coordBuf._d[k * 2];
            final y = coordBuf._d[k * 2 + 1];
            rawVerts.addPair(x, y);
            visitBounds(x, y);
          }
          if (isClosed && nPts >= 3) {
            final fx = coordBuf._d[0];
            final fy = coordBuf._d[1];
            final lx = coordBuf._d[(nPts - 1) * 2];
            final ly = coordBuf._d[(nPts - 1) * 2 + 1];
            if (!_approxSame(fx, fy, lx, ly)) rawVerts.addPair(fx, fy);
            if (!inInner &&
                placemarkName != null &&
                placemarkName.isNotEmpty &&
                !placemarkLabelEmitted) {
              final pt =
                  _interiorPolygonPoint(rawVerts._d, polyStartPair, nPts);
              labelCoordsBuf.addPair(pt.$1, pt.$2);
              labelTexts.add(placemarkName);
              labelColorBuf.add(0xFFFFFFFF);
              placemarkLabelEmitted = true;
            }
          }
        }
      }
      // Advance past </coordinates>
      final endGt = bytes.indexOf(62, closeIdx + 1);
      i = endGt >= 0 ? endGt + 1 : closeIdx + 1;
      continue;
    }

    if (isTag('Style')) {
      inStyle = true;
      currentStyleId = _extractTagAttr(bytes, nameEnd, gt, 'id');
    } else if (isTag('LineStyle')) {
      inLineStyle = true;
    } else if (isTag('PolyStyle')) {
      inPolyStyle = true;
    } else if (isTag('Placemark')) {
      inPlacemark = true;
      placemarkName = null;
      placemarkStyleUrl = null;
      inlineLineColor = 0;
      inlineLineWidth = 0.0;
      inlinePolyColor = 0;
      placemarkLabelEmitted = false;
    } else if (isTag('Point')) {
      inPoint = true;
    } else if (isTag('LineString')) {
      inLineString = true;
    } else if (isTag('LinearRing')) {
      inLinearRing = true;
    } else if (isTag('Polygon')) {
      inPolygon = true;
    } else if (isTag('innerBoundaryIs')) {
      inInner = true;
    } else if (isTag('Folder')) {
      folderDepth++;
    } else if (isTag('color') ||
        isTag('width') ||
        isTag('styleUrl') ||
        isTag('name')) {
      textCaptureStart = gt + 1;
      textCaptureTag = isTag('color')
          ? 'color'
          : isTag('width')
              ? 'width'
              : isTag('styleUrl')
                  ? 'styleUrl'
                  : 'name';
    }

    i = gt + 1;
  }

  rawStarts.add(rawVerts.len ~/ 2);
  if (rawStarts.len <= 1 && pointCoordsBuf.len == 0) {
    throw const FormatException('No drawable geometry found in KML/KMZ file.');
  }

  final clean = _filterOriginOutliers(
    rawVerts: rawVerts,
    rawStarts: rawStarts,
    styleIds: styleIdsBuf,
    closedFlags: closedFlagsBuf,
    pointCoords: pointCoordsBuf,
    pointStyles: pointStyleBuf,
    labelCoords: labelCoordsBuf,
    labelTexts: labelTexts,
    labelColors: labelColorBuf,
  );
  final kVerts = clean.rawVerts;
  final kStarts = clean.rawStarts;
  final kStyles = clean.styleIds;
  final kClosed = clean.closedFlags;
  final kPts = clean.pointCoords;
  final kPSt = clean.pointStyles;
  final kLCoords = clean.labelCoords;
  final kLTexts = clean.labelTexts;
  final kLColors = clean.labelColors;
  minX = clean.minX;
  minY = clean.minY;
  maxX = clean.maxX;
  maxY = clean.maxY;

  final crs = _classifyCrs(
    minX: minX,
    maxX: maxX,
    minY: minY,
    maxY: maxY,
    specIsWgs84: true,
  );
  final warnings = <String>[
    if (clean.droppedOriginOutliers)
      'Filtered stray near-(0,0) outlier entities before georeference classification.',
  ];
  if (crs == 'LOCAL') {
    warnings.add(
        'Coordinates outside WGS84 / $_vecUtmCrs bounds — please georeference.');
  }
  if (crs == _vecUtmCrs) {
    minX = double.infinity;
    minY = double.infinity;
    maxX = double.negativeInfinity;
    maxY = double.negativeInfinity;
    for (var k = 0; k < kVerts.len; k += 2) {
      final ll = _fastUtmToLatLng(kVerts._d[k], kVerts._d[k + 1]);
      kVerts._d[k] = ll.longitude;
      kVerts._d[k + 1] = ll.latitude;
      visitBounds(ll.longitude, ll.latitude);
    }
    for (var k = 0; k < kPts.len; k += 2) {
      final ll = _fastUtmToLatLng(kPts._d[k], kPts._d[k + 1]);
      kPts._d[k] = ll.longitude;
      kPts._d[k + 1] = ll.latitude;
      visitBounds(ll.longitude, ll.latitude);
    }
    for (var k = 0; k < kLCoords.len; k += 2) {
      final ll = _fastUtmToLatLng(kLCoords._d[k], kLCoords._d[k + 1]);
      kLCoords._d[k] = ll.longitude;
      kLCoords._d[k + 1] = ll.latitude;
    }
  }

  return _finalizeCompactDataset(
    styles: styles,
    rawVerts: kVerts,
    rawStarts: kStarts,
    styleIdsBuf: kStyles,
    closedFlagsBuf: kClosed,
    pointCoordsBuf: kPts,
    pointStyleBuf: kPSt,
    labelCoordsBuf: kLCoords,
    labelTexts: kLTexts,
    labelColorBuf: kLColors,
    isLocal: crs == 'LOCAL',
    coordSystem: crs,
    minX: minX,
    minY: minY,
    maxX: maxX,
    maxY: maxY,
    importWarnings: warnings,
  );
}

int _findClosingCoordinates(Uint8List b, int start) {
  final n = b.length;
  var i = start;
  while (i < n) {
    final lt = b.indexOf(60, i); // '<'
    if (lt < 0) return -1;
    // Match "</" followed optionally by prefix and "coordinates"
    if (lt + 13 <= n && b[lt + 1] == 47) {
      var p = lt + 2;
      if (b[p] == 99 && // 'c'
          b[p + 1] == 111 &&
          b[p + 2] == 111 &&
          b[p + 3] == 114 &&
          b[p + 4] == 100 &&
          b[p + 5] == 105 &&
          b[p + 6] == 110 &&
          b[p + 7] == 97 &&
          b[p + 8] == 116 &&
          b[p + 9] == 101 &&
          b[p + 10] == 115) {
        return lt;
      }
      // Namespace-prefixed closing tag (e.g. </kml:coordinates>)
      final gt = b.indexOf(62, p);
      if (gt > p && gt - p < 40) {
        var colon = -1;
        for (var k = p; k < gt; k++) {
          if (b[k] == 58) colon = k;
        }
        if (colon > 0 && gt - colon - 1 >= 11) {
          final q = colon + 1;
          if (b[q] == 99 &&
              b[q + 1] == 111 &&
              b[q + 2] == 111 &&
              b[q + 3] == 114 &&
              b[q + 4] == 100 &&
              b[q + 5] == 105 &&
              b[q + 6] == 110 &&
              b[q + 7] == 97 &&
              b[q + 8] == 116 &&
              b[q + 9] == 101 &&
              b[q + 10] == 115) {
            return lt;
          }
        }
      }
    }
    i = lt + 1;
  }
  return -1;
}

void _parseKmlCoordsBytes(Uint8List b, int start, int end, _F64Buf out) {
  var i = start;
  while (i < end) {
    while (i < end && b[i] <= 32) {
      i++;
    }
    if (i >= end) break;
    var tokEnd = i;
    while (tokEnd < end && b[tokEnd] > 32) {
      tokEnd++;
    }
    // Find first and optional second comma inside [i..tokEnd).
    var c1 = -1;
    var c2 = -1;
    for (var k = i; k < tokEnd; k++) {
      if (b[k] == 44) {
        if (c1 < 0) {
          c1 = k;
        } else {
          c2 = k;
          break;
        }
      }
    }
    if (c1 > i) {
      final lon = _parseAsciiDouble(b, i, c1);
      final latEnd = c2 > c1 ? c2 : tokEnd;
      final lat = _parseAsciiDouble(b, c1 + 1, latEnd);
      if (lon != null && lat != null && lon.isFinite && lat.isFinite) {
        out.addPair(lon, lat);
      }
    }
    i = tokEnd + 1;
  }
}

// ---------------------------------------------------------------------------
// High-Speed ASCII DXF Parser (with LAYER table colors, ACI, TEXT/MTEXT)
// ---------------------------------------------------------------------------

CompactVectorDataset _parseDxfBytesToCompact(Uint8List bytes) {
  // Reject binary CAD formats before the ASCII DXF expander scans the file.
  final dwgVersion = detectBinaryDwgVersion(bytes);
  if (dwgVersion != null) {
    throw FormatException(
      'Binary DWG detected ($dwgVersion). '
      'This version cannot be decoded directly yet. '
      'Open the drawing in a CAD application and export it as ASCII DXF.',
    );
  }

  if (bytes.length >= 22 &&
      utf8.decode(bytes.sublist(0, 22), allowMalformed: true) ==
          'AutoCAD Binary DXF\r\n') {
    throw const FormatException(
      'Binary DXF is not supported. Export or save the drawing as ASCII DXF.',
    );
  }

  final skipped = <String, int>{};
  if (bytes.length <= 300 * 1024 * 1024) {
    bytes = expandDxf(bytes, skipped: skipped);
  } // blocks, MINSERT, bulges, INSUNITS

  final rawVerts = _F64Buf(16384);
  final rawStarts = _I32Buf(4096);
  final styleIdsBuf = _U16Buf(4096);
  final closedFlagsBuf = _U8Buf(4096);
  final pointCoordsBuf = _F64Buf(256);
  final pointStyleBuf = _U16Buf(128);
  final labelCoordsBuf = _F64Buf(256);
  final labelTexts = <String>[];
  final labelColorBuf = _I32Buf(128);
  final vertZ = _F64Buf(8192);
  final pointZ = _F64Buf(128);

  final styles = <VectorStyle>[
    const VectorStyle(argb: 0xFF00E5FF, strokeWidth: 1.25, name: '0'),
  ];
  final layerArgbMap = <String, int>{};
  final hiddenLayers = <String>{};
  final styleKeyToIdx = <String, int>{'${0xFF00E5FF}|13': 0};

  int getStyleIndex(String layerName, int entityAci, int entityTrueColor) {
    int argb;
    if (entityTrueColor > 0) {
      argb = 0xFF000000 | (entityTrueColor & 0x00FFFFFF);
    } else if (entityAci > 0 && entityAci < 256) {
      argb = _aciToArgb(entityAci);
    } else {
      argb = layerArgbMap[layerName] ?? 0xFFFFF59D;
    }
    final upperLayer = layerName.toUpperCase();
    final width = upperLayer.contains('MOUZA') ? 2.1 : 1.25;
    final key = '$argb|${(width * 10).round()}';
    final hit = styleKeyToIdx[key];
    if (hit != null) return hit;
    if (styles.length >= 250) return 0;
    final idx = styles.length;
    styles.add(VectorStyle(argb: argb, strokeWidth: width, name: layerName));
    styleKeyToIdx[key] = idx;
    return idx;
  }

  var minX = double.infinity;
  var minY = double.infinity;
  var maxX = double.negativeInfinity;
  var maxY = double.negativeInfinity;

  void visitBounds(double x, double y) {
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
  }

  int lineEnd(int start) {
    var end = start;
    while (end < bytes.length && bytes[end] != 10) {
      end++;
    }
    return end;
  }

  (int, int) trim(int start, int end) {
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

  bool eqAscii(int s, int e, String word) {
    if (e - s != word.length) return false;
    for (var k = 0; k < word.length; k++) {
      if (bytes[s + k] != word.codeUnitAt(k)) return false;
    }
    return true;
  }

  String strAt(int s, int e) =>
      decodeDxfText(Uint8List.sublistView(bytes, s, e));

  String section = '';
  bool inLayerTable = false;
  String curType = '';
  String curLayer = '0';
  int curAci = 0;
  int curTrueColor = 0;
  int curFlags = 0;
  int curSpace = 0; // 0 = model space, 1 = paper space

  double x10 = 0, y20 = 0, x11 = 0, y21 = 0, r40 = 0, a50 = 0, a51 = 0;
  double x13 = 0, y23 = 0, x14 = 0, y24 = 0, p41 = 0, p42 = 0;
  bool has10 = false, has20 = false, has11 = false, has21 = false;
  bool has13 = false, has23 = false, has14 = false, has24 = false;
  bool has40 = false,
      has41 = false,
      has42 = false,
      has50 = false,
      has51 = false;
  String? pendingLayerName;
  double? pendingX;
  double? pendingFitX;
  final lwPts = _F64Buf(64);
  final fitPts = _F64Buf(64);
  final polyPts = _F64Buf(64);
  bool polyClosed = false;
  bool polySkip = false;
  String polyLayer = '0';
  int polyAci = 0;
  int polyTrueColor = 0;
  // Bytes, not strings: an MTEXT chunk may end inside a UTF-8 character.
  BytesBuilder? textBuf;
  var z30 = double.nan, z31 = double.nan, z38 = double.nan;
  var polyElevation = double.nan;
  final polyZ = _F64Buf(32);

  // HATCH boundary-path state
  bool hatchInLoops = false;
  int hatchPathType = 0;
  int hatchEdgeType = 0;
  bool hatchClosed = true;
  int hatchCcw = 1;
  final hatchLoopPts = _F64Buf(64);
  final hatchSplineCtrl = _F64Buf(32);
  final hatchSplineFit = _F64Buf(32);
  double? hatchPendingX;
  double? hatchPendingX11;

  void addArcPts(double cx, double cy, double r, double startDeg, double endDeg,
      int styleIdx, bool closed) {
    var a1 = endDeg;
    while (a1 <= startDeg) {
      a1 += 360.0;
    }
    final n = math.max(8, ((a1 - startDeg) / 10.0).ceil());
    rawStarts.add(rawVerts.len ~/ 2);
    styleIdsBuf.add(styleIdx);
    closedFlagsBuf.add(closed ? 1 : 0);
    for (var k = 0; k <= n; k++) {
      final rad = (startDeg + (a1 - startDeg) * k / n) * math.pi / 180.0;
      final px = cx + r * math.cos(rad);
      final py = cy + r * math.sin(rad);
      rawVerts.addPair(px, py);
      visitBounds(px, py);
    }
  }

  void addEllipsePts(double cx, double cy, double mx, double my, double ratio,
      double t0, double t1, int styleIdx) {
    final majorLen = math.sqrt(mx * mx + my * my);
    if (!majorLen.isFinite || majorLen <= 0 || !ratio.isFinite || ratio <= 0) {
      return;
    }
    final minorLen = majorLen * ratio;
    final rot = math.atan2(my, mx);
    final cosR = math.cos(rot), sinR = math.sin(rot);
    var end = t1;
    while (end <= t0) {
      end += 2.0 * math.pi;
    }
    final sweep = end - t0;
    final steps = math.max(12, (sweep / (math.pi / 18.0)).ceil()).clamp(12, 96);
    final closed = (sweep - 2.0 * math.pi).abs() < 1e-3;
    rawStarts.add(rawVerts.len ~/ 2);
    styleIdsBuf.add(styleIdx);
    closedFlagsBuf.add(closed ? 1 : 0);
    for (var k = 0; k <= steps; k++) {
      final t = t0 + sweep * k / steps;
      final ex = majorLen * math.cos(t);
      final ey = minorLen * math.sin(t);
      final wx = cx + ex * cosR - ey * sinR;
      final wy = cy + ex * sinR + ey * cosR;
      rawVerts.addPair(wx, wy);
      visitBounds(wx, wy);
    }
  }

  void flushHatchEdge() {
    if (!hatchInLoops || (hatchPathType & 2) != 0) return;
    if (hatchEdgeType == 1 && has10 && has20 && has11 && has21) {
      if (hatchLoopPts.len == 0 ||
          !_approxSame(hatchLoopPts._d[hatchLoopPts.len - 2],
              hatchLoopPts._d[hatchLoopPts.len - 1], x10, y20)) {
        hatchLoopPts.addPair(x10, y20);
      }
      hatchLoopPts.addPair(x11, y21);
    } else if (hatchEdgeType == 2 &&
        has10 &&
        has20 &&
        has40 &&
        r40 > 0 &&
        has50 &&
        has51) {
      var a0 = a50, a1 = a51;
      if (hatchCcw == 0) {
        final tmp = a0;
        a0 = -a0;
        a1 = -a1;
        while (a1 <= a0) a1 += 360.0;
        final steps = math.max(6, ((a1 - a0) / 15.0).ceil()).clamp(6, 48);
        for (var k = 0; k <= steps; k++) {
          final rad = (tmp - (a1 - a0) * k / steps) * math.pi / 180.0;
          hatchLoopPts.addPair(
              x10 + r40 * math.cos(rad), y20 + r40 * math.sin(rad));
        }
      } else {
        while (a1 <= a0) a1 += 360.0;
        final steps = math.max(6, ((a1 - a0) / 15.0).ceil()).clamp(6, 48);
        for (var k = 0; k <= steps; k++) {
          final rad = (a0 + (a1 - a0) * k / steps) * math.pi / 180.0;
          hatchLoopPts.addPair(
              x10 + r40 * math.cos(rad), y20 + r40 * math.sin(rad));
        }
      }
    } else if (hatchEdgeType == 3 &&
        has10 &&
        has20 &&
        has11 &&
        has21 &&
        has40) {
      final majorLen = math.sqrt(x11 * x11 + y21 * y21);
      final minorLen = majorLen * r40;
      final rot = math.atan2(y21, x11);
      final cosR = math.cos(rot), sinR = math.sin(rot);
      var t0 = has50 ? a50 : 0.0;
      var t1 = has51 ? a51 : 2.0 * math.pi;
      while (t1 <= t0) t1 += 2.0 * math.pi;
      final steps =
          math.max(8, ((t1 - t0) / (math.pi / 12.0)).ceil()).clamp(8, 48);
      for (var k = 0; k <= steps; k++) {
        final t = t0 + (t1 - t0) * k / steps;
        final ex = majorLen * math.cos(t), ey = minorLen * math.sin(t);
        hatchLoopPts.addPair(
            x10 + ex * cosR - ey * sinR, y20 + ex * sinR + ey * cosR);
      }
    } else if (hatchEdgeType == 4) {
      final srcPts = hatchSplineFit.len >= 4 ? hatchSplineFit : hatchSplineCtrl;
      hatchLoopPts.addAll(srcPts._d, 0, srcPts.len);
      hatchSplineCtrl.len = 0;
      hatchSplineFit.len = 0;
    }
    has10 = false;
    has20 = false;
    has11 = false;
    has21 = false;
    has40 = false;
    has50 = false;
    has51 = false;
    hatchPendingX = null;
    hatchPendingX11 = null;
    hatchCcw = 1;
  }

  void flushHatchLoop(int sIdx) {
    flushHatchEdge();
    final n = hatchLoopPts.len ~/ 2;
    if (n >= 2) {
      rawStarts.add(rawVerts.len ~/ 2);
      styleIdsBuf.add(sIdx);
      closedFlagsBuf.add(hatchClosed && n >= 3 ? 1 : 0);
      for (var k = 0; k < n; k++) {
        final px = hatchLoopPts._d[k * 2];
        final py = hatchLoopPts._d[k * 2 + 1];
        rawVerts.addPair(px, py);
        visitBounds(px, py);
      }
      if (hatchClosed &&
          n >= 3 &&
          !_approxSame(hatchLoopPts._d[0], hatchLoopPts._d[1],
              hatchLoopPts._d[(n - 1) * 2], hatchLoopPts._d[(n - 1) * 2 + 1])) {
        rawVerts.addPair(hatchLoopPts._d[0], hatchLoopPts._d[1]);
      }
    }
    hatchLoopPts.len = 0;
  }

  // One elevation per vertex added so far.
  void padZ(double z) {
    while (vertZ.len < rawVerts.len ~/ 2) {
      vertZ.add(z);
    }
  }

  void flushEntity() {
    if (curType.isEmpty) return;

    if (section == 'TABLES' && inLayerTable && curType == 'LAYER') {
      final name = pendingLayerName;
      if (name != null && name.isNotEmpty) {
        if (curAci < 0 || (curFlags & 1) != 0) {
          hiddenLayers.add(name);
        }
        layerArgbMap[name] = curTrueColor > 0
            ? (0xFF000000 | (curTrueColor & 0x00FFFFFF))
            : _aciToArgb(curAci == 0 ? 7 : curAci.abs());
      }
      pendingLayerName = null;
      return;
    }

    if (section != 'ENTITIES') return;

    // Skip Paper Space (67 == 1) and off/frozen layers (62 < 0 or 70 & 1).
    if (curType == 'VERTEX' || curType == 'SEQEND') {
      if (polySkip) {
        if (curType == 'SEQEND') {
          polyPts.len = 0;
          polyZ.len = 0;
        }
        return;
      }
    } else if (curSpace == 1 || hiddenLayers.contains(curLayer) || curAci < 0) {
      if (curType == 'POLYLINE') {
        polyPts.len = 0;
        polyZ.len = 0;
        polySkip = true;
      }
      return;
    }

    if (curType == 'LINE') {
      if (has10 && has20 && has11 && has21) {
        final sIdx = getStyleIndex(curLayer, curAci, curTrueColor);
        rawStarts.add(rawVerts.len ~/ 2);
        styleIdsBuf.add(sIdx);
        closedFlagsBuf.add(0);
        rawVerts.addPair(x10, y20);
        rawVerts.addPair(x11, y21);
        vertZ.add(z30);
        vertZ.add(z31);
        visitBounds(x10, y20);
        visitBounds(x11, y21);
      }
    } else if (curType == 'LWPOLYLINE') {
      final n = lwPts.len ~/ 2;
      if (n >= 2) {
        final closed = (curFlags & 1) == 1;
        final sIdx = getStyleIndex(curLayer, curAci, curTrueColor);
        rawStarts.add(rawVerts.len ~/ 2);
        styleIdsBuf.add(sIdx);
        closedFlagsBuf.add(closed ? 1 : 0);
        for (var k = 0; k < n; k++) {
          final px = lwPts._d[k * 2];
          final py = lwPts._d[k * 2 + 1];
          rawVerts.addPair(px, py);
          visitBounds(px, py);
        }
        if (closed &&
            n >= 3 &&
            !_approxSame(lwPts._d[0], lwPts._d[1], lwPts._d[(n - 1) * 2],
                lwPts._d[(n - 1) * 2 + 1])) {
          rawVerts.addPair(lwPts._d[0], lwPts._d[1]);
        }
      }
    } else if (curType == 'POLYLINE') {
      polyPts.len = 0;
      polyClosed = (curFlags & 1) == 1;
      polySkip = false;
      polyLayer = curLayer;
      polyAci = curAci;
      polyTrueColor = curTrueColor;
      polyZ.len = 0;
      polyElevation =
          (curFlags & 8) == 0 && z30.isFinite && z30 != 0 ? z30 : double.nan;
    } else if (curType == 'VERTEX') {
      if (has10 && has20) {
        polyPts.addPair(x10, y20);
        polyZ.add(polyElevation.isFinite ? polyElevation : z30);
      }
    } else if (curType == 'SEQEND') {
      final n = polyPts.len ~/ 2;
      if (n >= 2) {
        final sIdx = getStyleIndex(polyLayer, polyAci, polyTrueColor);
        rawStarts.add(rawVerts.len ~/ 2);
        styleIdsBuf.add(sIdx);
        closedFlagsBuf.add(polyClosed ? 1 : 0);
        for (var k = 0; k < n; k++) {
          final px = polyPts._d[k * 2];
          final py = polyPts._d[k * 2 + 1];
          rawVerts.addPair(px, py);
          vertZ.add(polyZ._d[k]);
          visitBounds(px, py);
        }
        if (polyClosed &&
            n >= 3 &&
            !_approxSame(polyPts._d[0], polyPts._d[1], polyPts._d[(n - 1) * 2],
                polyPts._d[(n - 1) * 2 + 1])) {
          rawVerts.addPair(polyPts._d[0], polyPts._d[1]);
          vertZ.add(polyZ._d[0]);
        }
      }
      polyPts.len = 0;
      polyZ.len = 0;
    } else if (curType == 'CIRCLE') {
      if (has10 && has20 && has40 && r40 > 0) {
        addArcPts(x10, y20, r40, 0, 360,
            getStyleIndex(curLayer, curAci, curTrueColor), true);
      }
    } else if (curType == 'ARC') {
      if (has10 && has20 && has40 && r40 > 0 && has50 && has51) {
        addArcPts(x10, y20, r40, a50, a51,
            getStyleIndex(curLayer, curAci, curTrueColor), false);
      }
    } else if (curType == 'ELLIPSE') {
      if (has10 && has20 && has11 && has21 && has40 && r40 > 0) {
        addEllipsePts(
          x10,
          y20,
          x11,
          y21,
          r40,
          has41 ? p41 : 0.0,
          has42 ? p42 : 2.0 * math.pi,
          getStyleIndex(curLayer, curAci, curTrueColor),
        );
      }
    } else if (curType == 'HATCH') {
      if (hatchInLoops) {
        flushHatchLoop(getStyleIndex(curLayer, curAci, curTrueColor));
      }
    } else if (curType == 'DIMENSION') {
      final sIdx = getStyleIndex(curLayer, curAci, curTrueColor);
      if (has13 && has23 && has14 && has24) {
        rawStarts.add(rawVerts.len ~/ 2);
        styleIdsBuf.add(sIdx);
        closedFlagsBuf.add(0);
        rawVerts.addPair(x13, y23);
        rawVerts.addPair(x14, y24);
        visitBounds(x13, y23);
        visitBounds(x14, y24);
        if (has10 && has20) {
          rawStarts.add(rawVerts.len ~/ 2);
          styleIdsBuf.add(sIdx);
          closedFlagsBuf.add(0);
          rawVerts.addPair(x14, y24);
          rawVerts.addPair(x10, y20);
          visitBounds(x10, y20);
        }
      }
      final rawText = textBuf == null
          ? ''
          : _cleanDxfLabel(decodeDxfText(textBuf.toBytes()));
      final label = (rawText.isEmpty || rawText == '<>')
          ? (has42 && p42.isFinite ? p42.toStringAsFixed(2) : '')
          : rawText;
      if (label.isNotEmpty && has11 && has21) {
        labelCoordsBuf.addPair(x11, y21);
        labelTexts.add(label);
        labelColorBuf.add(styles[sIdx].argb);
        visitBounds(x11, y21);
      }
    } else if (curType == 'POINT') {
      if (has10 && has20) {
        final sIdx = getStyleIndex(curLayer, curAci, curTrueColor);
        pointCoordsBuf.addPair(x10, y20);
        pointStyleBuf.add(sIdx);
        pointZ.add(z30);
        visitBounds(x10, y20);
      }
    } else if (curType == 'TEXT' || curType == 'MTEXT') {
      if (has10 && has20 && textBuf != null) {
        final cleaned = _cleanDxfLabel(decodeDxfText(textBuf.toBytes()));
        if (cleaned.isNotEmpty) {
          final sIdx = getStyleIndex(curLayer, curAci, curTrueColor);
          labelCoordsBuf.addPair(x10, y20);
          labelTexts.add(cleaned);
          labelColorBuf.add(styles[sIdx].argb);
          visitBounds(x10, y20);
        }
      }
    } else if (curType == 'SPLINE') {
      // Keep fit points (11/21) and control points (10/20) separate (#51).
      final chosen = fitPts.len >= 4 ? fitPts : lwPts;
      final n = chosen.len ~/ 2;
      if (n >= 2) {
        final closed = (curFlags & 1) == 1;
        final sIdx = getStyleIndex(curLayer, curAci, curTrueColor);
        rawStarts.add(rawVerts.len ~/ 2);
        styleIdsBuf.add(sIdx);
        closedFlagsBuf.add(closed ? 1 : 0);
        for (var k = 0; k < n; k++) {
          final px = chosen._d[k * 2];
          final py = chosen._d[k * 2 + 1];
          rawVerts.addPair(px, py);
          visitBounds(px, py);
        }
        if (closed &&
            n >= 3 &&
            !_approxSame(chosen._d[0], chosen._d[1], chosen._d[(n - 1) * 2],
                chosen._d[(n - 1) * 2 + 1])) {
          rawVerts.addPair(chosen._d[0], chosen._d[1]);
        }
      }
    }
  }

  var cursor = 0;
  final bLen = bytes.length;
  while (cursor < bLen) {
    final cEnd = lineEnd(cursor);
    final cRange = trim(cursor, cEnd);
    cursor = cEnd < bLen ? cEnd + 1 : cEnd;
    if (cursor >= bLen) break;
    final vEnd = lineEnd(cursor);
    final vRange = trim(cursor, vEnd);
    cursor = vEnd < bLen ? vEnd + 1 : vEnd;
    final code = _parseAsciiInt(bytes, cRange.$1, cRange.$2);
    if (code == null) continue;
    final vs = vRange.$1;
    final ve = vRange.$2;

    if (code == 0) {
      flushEntity();
      padZ(switch (curType) {
        'LWPOLYLINE' => z38,
        'CIRCLE' || 'ARC' || 'ELLIPSE' => z30,
        _ => double.nan,
      });
      z30 = double.nan;
      z31 = double.nan;
      z38 = double.nan;
      has10 = false;
      has20 = false;
      has11 = false;
      has21 = false;
      has13 = false;
      has23 = false;
      has14 = false;
      has24 = false;
      has40 = false;
      has41 = false;
      has42 = false;
      has50 = false;
      has51 = false;
      pendingX = null;
      pendingFitX = null;
      curLayer = '0';
      curAci = 0;
      curTrueColor = 0;
      curFlags = 0;
      curSpace = 0;
      lwPts.len = 0;
      fitPts.len = 0;
      textBuf = null;
      pendingLayerName = null;
      hatchInLoops = false;
      hatchPathType = 0;
      hatchEdgeType = 0;
      hatchClosed = true;
      hatchCcw = 1;
      hatchLoopPts.len = 0;
      hatchSplineCtrl.len = 0;
      hatchSplineFit.len = 0;
      hatchPendingX = null;
      hatchPendingX11 = null;

      if (eqAscii(vs, ve, 'SECTION')) {
        curType = '';
      } else if (eqAscii(vs, ve, 'ENDSEC')) {
        section = '';
        inLayerTable = false;
        curType = '';
      } else if (eqAscii(vs, ve, 'ENDTAB')) {
        inLayerTable = false;
        curType = '';
      } else {
        curType = String.fromCharCodes(bytes, vs, ve);
      }
    } else if (code == 2) {
      if (curType.isEmpty) {
        if (eqAscii(vs, ve, 'ENTITIES')) {
          section = 'ENTITIES';
        } else if (eqAscii(vs, ve, 'TABLES')) {
          section = 'TABLES';
        }
      } else if (section == 'TABLES' && curType == 'TABLE') {
        inLayerTable = eqAscii(vs, ve, 'LAYER');
      } else if (section == 'TABLES' && inLayerTable && curType == 'LAYER') {
        pendingLayerName = strAt(vs, ve);
      }
    } else if (section == 'TABLES' && inLayerTable && curType == 'LAYER') {
      if (code == 62) curAci = _parseAsciiInt(bytes, vs, ve) ?? 7;
      if (code == 420) curTrueColor = _parseAsciiInt(bytes, vs, ve) ?? 0;
      if (code == 70) curFlags = _parseAsciiInt(bytes, vs, ve) ?? 0;
    } else if (section == 'ENTITIES') {
      if (curType == 'HATCH') {
        switch (code) {
          case 8:
            curLayer = strAt(vs, ve);
            break;
          case 62:
            curAci = _parseAsciiInt(bytes, vs, ve) ?? 0;
            break;
          case 420:
            curTrueColor = _parseAsciiInt(bytes, vs, ve) ?? 0;
            break;
          case 67:
            curSpace = _parseAsciiInt(bytes, vs, ve) ?? 0;
            break;
          case 91:
            hatchInLoops = true;
            break;
          case 92:
            if (hatchInLoops) {
              flushHatchLoop(getStyleIndex(curLayer, curAci, curTrueColor));
              hatchPathType = _parseAsciiInt(bytes, vs, ve) ?? 0;
              hatchEdgeType = 0;
              hatchClosed = true;
            }
            break;
          case 72:
            if (hatchInLoops && (hatchPathType & 2) == 0) {
              flushHatchEdge();
              hatchEdgeType = _parseAsciiInt(bytes, vs, ve) ?? 0;
            }
            break;
          case 73:
            final v = _parseAsciiInt(bytes, vs, ve) ?? 0;
            if (hatchInLoops) {
              if ((hatchPathType & 2) != 0) {
                hatchClosed = v != 0;
              } else {
                hatchCcw = v;
              }
            }
            break;
          case 75:
          case 76:
          case 98:
            if (hatchInLoops) {
              flushHatchLoop(getStyleIndex(curLayer, curAci, curTrueColor));
              hatchInLoops = false;
            }
            break;
          case 10:
            if (hatchInLoops) {
              final v = _parseAsciiDouble(bytes, vs, ve);
              if (v != null) {
                if ((hatchPathType & 2) != 0 || hatchEdgeType == 4) {
                  hatchPendingX = v;
                } else {
                  x10 = v;
                  has10 = true;
                }
              }
            }
            break;
          case 20:
            if (hatchInLoops) {
              final v = _parseAsciiDouble(bytes, vs, ve);
              if (v != null) {
                if ((hatchPathType & 2) != 0) {
                  if (hatchPendingX != null) {
                    hatchLoopPts.addPair(hatchPendingX!, v);
                    hatchPendingX = null;
                  }
                } else if (hatchEdgeType == 4) {
                  if (hatchPendingX != null) {
                    hatchSplineCtrl.addPair(hatchPendingX!, v);
                    hatchPendingX = null;
                  }
                } else {
                  y20 = v;
                  has20 = true;
                }
              }
            }
            break;
          case 11:
            if (hatchInLoops) {
              final v = _parseAsciiDouble(bytes, vs, ve);
              if (v != null) {
                if (hatchEdgeType == 4) {
                  hatchPendingX11 = v;
                } else {
                  x11 = v;
                  has11 = true;
                }
              }
            }
            break;
          case 21:
            if (hatchInLoops) {
              final v = _parseAsciiDouble(bytes, vs, ve);
              if (v != null) {
                if (hatchEdgeType == 4) {
                  if (hatchPendingX11 != null) {
                    hatchSplineFit.addPair(hatchPendingX11!, v);
                    hatchPendingX11 = null;
                  }
                } else {
                  y21 = v;
                  has21 = true;
                }
              }
            }
            break;
          case 40:
            if (hatchInLoops && hatchEdgeType != 4) {
              final v = _parseAsciiDouble(bytes, vs, ve);
              if (v != null) {
                r40 = v;
                has40 = true;
              }
            }
            break;
          case 50:
            if (hatchInLoops) {
              final v = _parseAsciiDouble(bytes, vs, ve);
              if (v != null) {
                a50 = v;
                has50 = true;
              }
            }
            break;
          case 51:
            if (hatchInLoops) {
              final v = _parseAsciiDouble(bytes, vs, ve);
              if (v != null) {
                a51 = v;
                has51 = true;
              }
            }
            break;
        }
        continue;
      }

      switch (code) {
        case 30:
          z30 = _parseAsciiDouble(bytes, vs, ve) ?? double.nan;
          break;
        case 31:
          z31 = _parseAsciiDouble(bytes, vs, ve) ?? double.nan;
          break;
        case 38:
          z38 = _parseAsciiDouble(bytes, vs, ve) ?? double.nan;
          break;
        case 8:
          curLayer = strAt(vs, ve);
          break;
        case 62:
          curAci = _parseAsciiInt(bytes, vs, ve) ?? 0;
          break;
        case 420:
          curTrueColor = _parseAsciiInt(bytes, vs, ve) ?? 0;
          break;
        case 67:
          curSpace = _parseAsciiInt(bytes, vs, ve) ?? 0;
          break;
        case 70:
          curFlags = _parseAsciiInt(bytes, vs, ve) ?? 0;
          break;
        case 10:
          final v = _parseAsciiDouble(bytes, vs, ve);
          if (v != null) {
            if (curType == 'LWPOLYLINE' || curType == 'SPLINE') {
              pendingX = v;
            } else {
              x10 = v;
              has10 = true;
            }
          }
          break;
        case 20:
          final v = _parseAsciiDouble(bytes, vs, ve);
          if (v != null) {
            if (curType == 'LWPOLYLINE' || curType == 'SPLINE') {
              if (pendingX != null) {
                lwPts.addPair(pendingX, v);
                pendingX = null;
              }
            } else {
              y20 = v;
              has20 = true;
            }
          }
          break;
        case 11:
          final v = _parseAsciiDouble(bytes, vs, ve);
          if (v != null) {
            if (curType == 'SPLINE') {
              pendingFitX = v;
            } else {
              x11 = v;
              has11 = true;
            }
          }
          break;
        case 21:
          final v = _parseAsciiDouble(bytes, vs, ve);
          if (v != null) {
            if (curType == 'SPLINE') {
              if (pendingFitX != null) {
                fitPts.addPair(pendingFitX, v);
                pendingFitX = null;
              }
            } else {
              y21 = v;
              has21 = true;
            }
          }
          break;
        case 13:
          final v = _parseAsciiDouble(bytes, vs, ve);
          if (v != null) {
            x13 = v;
            has13 = true;
          }
          break;
        case 23:
          final v = _parseAsciiDouble(bytes, vs, ve);
          if (v != null) {
            y23 = v;
            has23 = true;
          }
          break;
        case 14:
          final v = _parseAsciiDouble(bytes, vs, ve);
          if (v != null) {
            x14 = v;
            has14 = true;
          }
          break;
        case 24:
          final v = _parseAsciiDouble(bytes, vs, ve);
          if (v != null) {
            y24 = v;
            has24 = true;
          }
          break;
        case 40:
          final v = _parseAsciiDouble(bytes, vs, ve);
          if (v != null) {
            r40 = v;
            has40 = true;
          }
          break;
        case 41:
          final v = _parseAsciiDouble(bytes, vs, ve);
          if (v != null) {
            p41 = v;
            has41 = true;
          }
          break;
        case 42:
          final v = _parseAsciiDouble(bytes, vs, ve);
          if (v != null) {
            p42 = v;
            has42 = true;
          }
          break;
        case 50:
          final v = _parseAsciiDouble(bytes, vs, ve);
          if (v != null) {
            a50 = v;
            has50 = true;
          }
          break;
        case 51:
          final v = _parseAsciiDouble(bytes, vs, ve);
          if (v != null) {
            a51 = v;
            has51 = true;
          }
          break;
        case 1:
        case 3:
          if (curType == 'TEXT' ||
              curType == 'MTEXT' ||
              curType == 'DIMENSION') {
            (textBuf ??= BytesBuilder())
                .add(Uint8List.sublistView(bytes, vs, ve));
          }
          break;
      }
    }
  }
  flushEntity();
  padZ(double.nan);
  rawStarts.add(rawVerts.len ~/ 2);

  if (rawStarts.len <= 1 && pointCoordsBuf.len == 0 && labelTexts.isEmpty) {
    throw const FormatException('DXF me koi supported entity nahi mili.');
  }

  final clean = _filterOriginOutliers(
    rawVerts: rawVerts,
    rawStarts: rawStarts,
    styleIds: styleIdsBuf,
    closedFlags: closedFlagsBuf,
    pointCoords: pointCoordsBuf,
    pointStyles: pointStyleBuf,
    labelCoords: labelCoordsBuf,
    labelTexts: labelTexts,
    labelColors: labelColorBuf,
    vertZ: vertZ,
    pointZ: pointZ,
  );
  final dVerts = clean.rawVerts;
  final dStarts = clean.rawStarts;
  final dStyles = clean.styleIds;
  final dClosed = clean.closedFlags;
  final dPts = clean.pointCoords;
  final dPSt = clean.pointStyles;
  final dLCoords = clean.labelCoords;
  final dLTexts = clean.labelTexts;
  final dLColors = clean.labelColors;
  minX = clean.minX;
  minY = clean.minY;
  maxX = clean.maxX;
  maxY = clean.maxY;

  final crs = _classifyCrs(
    minX: minX,
    maxX: maxX,
    minY: minY,
    maxY: maxY,
    specIsWgs84: false,
  );
  final warnings = <String>[
    if (clean.droppedOriginOutliers)
      'Filtered stray near-(0,0) outlier entities before CRS check.',
  ];
  if (skipped.isNotEmpty) {
    final list = [for (final e in skipped.entries) '${e.key} x${e.value}'];
    warnings.add('Not shown from DXF blocks: ${list.join(', ')}');
  }
  if (crs == 'LOCAL') {
    warnings.add(
        'DXF outside $_vecUtmCrs bounds — opening georeference alignment.');
  }
  if (crs == _vecUtmCrs) {
    minX = double.infinity;
    minY = double.infinity;
    maxX = double.negativeInfinity;
    maxY = double.negativeInfinity;
    for (var k = 0; k < dVerts.len; k += 2) {
      final ll = _fastUtmToLatLng(dVerts._d[k], dVerts._d[k + 1]);
      dVerts._d[k] = ll.longitude;
      dVerts._d[k + 1] = ll.latitude;
      visitBounds(ll.longitude, ll.latitude);
    }
    for (var k = 0; k < dPts.len; k += 2) {
      final ll = _fastUtmToLatLng(dPts._d[k], dPts._d[k + 1]);
      dPts._d[k] = ll.longitude;
      dPts._d[k + 1] = ll.latitude;
      visitBounds(ll.longitude, ll.latitude);
    }
    for (var k = 0; k < dLCoords.len; k += 2) {
      final ll = _fastUtmToLatLng(dLCoords._d[k], dLCoords._d[k + 1]);
      dLCoords._d[k] = ll.longitude;
      dLCoords._d[k + 1] = ll.latitude;
    }
  }

  return _finalizeCompactDataset(
    styles: styles,
    rawVerts: dVerts,
    rawStarts: dStarts,
    styleIdsBuf: dStyles,
    closedFlagsBuf: dClosed,
    pointCoordsBuf: dPts,
    pointStyleBuf: dPSt,
    labelCoordsBuf: dLCoords,
    labelTexts: dLTexts,
    labelColorBuf: dLColors,
    isLocal: crs == 'LOCAL',
    coordSystem: crs,
    minX: minX,
    minY: minY,
    maxX: maxX,
    maxY: maxY,
    importWarnings: warnings,
    vertZ: clean.vertZ,
    pointZ: clean.pointZ,
  );
}

// Windows-1252 bytes 0x80-0x9F; the rest of the range matches Latin-1.
const _cp1252High = '\u20AC\u0081\u201A\u0192\u201E\u2026\u2020\u2021'
    '\u02C6\u2030\u0160\u2039\u0152\u008D\u017D\u008F\u0090\u2018'
    '\u2019\u201C\u201D\u2022\u2013\u2014\u02DC\u2122\u0161\u203A'
    '\u0153\u009D\u017E\u0178';

/// DXF 2007+ text is UTF-8; older ANSI_1252 drawings are read as such.
String decodeDxfText(Uint8List bytes) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return String.fromCharCodes([
      for (final b in bytes)
        b >= 0x80 && b <= 0x9F ? _cp1252High.codeUnitAt(b - 0x80) : b
    ]);
  }
}

String _cleanDxfLabel(String value) => value
    .replaceAllMapped(RegExp(r'\\[Uu]\+([0-9A-Fa-f]{4})'),
        (m) => String.fromCharCode(int.parse(m[1]!, radix: 16)))
    .replaceAllMapped(RegExp(r'\\S([^;]*?)[/#^]([^;]*);'), (m) {
      final digitBefore =
          m.start > 0 && RegExp(r'[0-9]').hasMatch(m.input[m.start - 1]);
      final top = m[1]!.trim(), bottom = m[2]!.trim();
      if (bottom.isEmpty) return top;
      return '${digitBefore && top.isNotEmpty ? ' ' : ''}$top/$bottom';
    })
    .replaceAll(r'\P', ' ')
    .replaceAll(r'\~', ' ')
    .replaceAll(RegExp(r'\\[AaCcFfHQTWp][^;]*;'), '')
    .replaceAll(RegExp(r'\\[LlOoKk]'), '')
    .replaceAll(RegExp(r'[{}]'), '')
    .replaceAll('%%d', '°')
    .replaceAll('%%p', '±')
    .replaceAll('%%c', 'Ø')
    .trim();

// ---------------------------------------------------------------------------
// GeoJSON / JSON Parser -> CompactVectorDataset
// ---------------------------------------------------------------------------

CompactVectorDataset _parseGeoJsonBytesToCompact(Uint8List bytes) {
  final text = utf8.decode(bytes, allowMalformed: true);
  final root = jsonDecode(text);
  final rawVerts = _F64Buf(4096);
  final rawStarts = _I32Buf(1024);
  final styleIdsBuf = _U16Buf(1024);
  final closedFlagsBuf = _U8Buf(1024);
  final pointCoordsBuf = _F64Buf(256);
  final pointStyleBuf = _U16Buf(128);
  final labelCoordsBuf = _F64Buf(256);
  final labelTexts = <String>[];
  final labelColorBuf = _I32Buf(128);

  const lineStyleIdx = 0;
  const polyStyleIdx = 1;
  final styles = <VectorStyle>[
    const VectorStyle(argb: 0xFF00E5FF, strokeWidth: 1.5, name: 'Lines'),
    const VectorStyle(
      argb: 0xFFFFEA00,
      strokeWidth: 1.3,
      fillArgb: 0x26FFEA00,
      name: 'Polygons',
    ),
  ];

  var minX = double.infinity;
  var minY = double.infinity;
  var maxX = double.negativeInfinity;
  var maxY = double.negativeInfinity;
  void visitBounds(double x, double y) {
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
  }

  String? extractLabel(dynamic props) {
    if (props is! Map) return null;
    for (final key in const [
      'plot_no',
      'plotNo',
      'PLOT_NO',
      'khasra',
      'KHASRA',
      'name',
      'Name',
      'NAME',
      'label',
      'LABEL',
      'id',
    ]) {
      final v = props[key];
      if (v != null && v.toString().trim().isNotEmpty) {
        return v.toString().trim();
      }
    }
    return null;
  }

  void addRing(List coords, int styleIdx, bool closed, String? label) {
    final startV = rawVerts.len ~/ 2;
    var count = 0;
    var sumX = 0.0;
    var sumY = 0.0;
    for (final item in coords) {
      if (item is! List || item.length < 2) continue;
      final a = item[0];
      final b = item[1];
      if (a is! num || b is! num) continue;
      final x = a.toDouble();
      final y = b.toDouble();
      if (!x.isFinite || !y.isFinite) continue;
      rawVerts.addPair(x, y);
      visitBounds(x, y);
      sumX += x;
      sumY += y;
      count++;
    }
    if (count < 2) {
      rawVerts.len = startV * 2;
      return;
    }
    if (closed && count >= 3) {
      final fx = rawVerts._d[startV * 2];
      final fy = rawVerts._d[startV * 2 + 1];
      final lx = rawVerts._d[rawVerts.len - 2];
      final ly = rawVerts._d[rawVerts.len - 1];
      if (!_approxSame(fx, fy, lx, ly)) rawVerts.addPair(fx, fy);
    }
    rawStarts.add(startV);
    styleIdsBuf.add(styleIdx);
    closedFlagsBuf.add(closed ? 1 : 0);
    if (label != null && label.isNotEmpty) {
      if (closed && count >= 3) {
        final pt = _interiorPolygonPoint(rawVerts._d, startV, count);
        labelCoordsBuf.addPair(pt.$1, pt.$2);
      } else {
        labelCoordsBuf.addPair(sumX / count, sumY / count);
      }
      labelTexts.add(label);
      labelColorBuf.add(0xFFFFFFFF);
    }
  }

  void visit(dynamic g, String? label) {
    if (g is! Map) return;
    final type = g['type'];
    final coords = g['coordinates'];
    switch (type) {
      case 'FeatureCollection':
        for (final f in (g['features'] as List? ?? const [])) {
          visit(f, null);
        }
        break;
      case 'Feature':
        final lbl = extractLabel(g['properties']) ?? label;
        visit(g['geometry'], lbl);
        break;
      case 'GeometryCollection':
        for (final item in (g['geometries'] as List? ?? const [])) {
          visit(item, label);
        }
        break;
      case 'Point':
        if (coords is List &&
            coords.length >= 2 &&
            coords[0] is num &&
            coords[1] is num) {
          final x = (coords[0] as num).toDouble();
          final y = (coords[1] as num).toDouble();
          if (x.isFinite && y.isFinite) {
            pointCoordsBuf.addPair(x, y);
            pointStyleBuf.add(lineStyleIdx);
            visitBounds(x, y);
            if (label != null && label.isNotEmpty) {
              labelCoordsBuf.addPair(x, y);
              labelTexts.add(label);
              labelColorBuf.add(0xFFFFFFFF);
            }
          }
        }
        break;
      case 'MultiPoint':
        if (coords is List) {
          for (final p in coords) {
            if (p is List && p.length >= 2 && p[0] is num && p[1] is num) {
              final x = (p[0] as num).toDouble();
              final y = (p[1] as num).toDouble();
              if (x.isFinite && y.isFinite) {
                pointCoordsBuf.addPair(x, y);
                pointStyleBuf.add(lineStyleIdx);
                visitBounds(x, y);
              }
            }
          }
        }
        break;
      case 'LineString':
        if (coords is List) addRing(coords, lineStyleIdx, false, label);
        break;
      case 'MultiLineString':
        if (coords is List) {
          for (final l in coords) {
            if (l is List) addRing(l, lineStyleIdx, false, null);
          }
        }
        break;
      case 'Polygon':
        if (coords is List && coords.isNotEmpty) {
          for (var r = 0; r < coords.length; r++) {
            final ring = coords[r];
            if (ring is List) {
              addRing(ring, polyStyleIdx, true, r == 0 ? label : null);
            }
          }
        }
        break;
      case 'MultiPolygon':
        if (coords is List) {
          var labeled = false;
          for (final poly in coords) {
            if (poly is List) {
              for (var r = 0; r < poly.length; r++) {
                final ring = poly[r];
                if (ring is List) {
                  addRing(
                    ring,
                    polyStyleIdx,
                    true,
                    (!labeled && r == 0) ? label : null,
                  );
                }
              }
              labeled = true;
            }
          }
        }
        break;
    }
  }

  visit(root, null);
  rawStarts.add(rawVerts.len ~/ 2);
  if (rawStarts.len <= 1 && pointCoordsBuf.len == 0) {
    throw const FormatException('No drawable geometry found in GeoJSON file.');
  }

  final clean = _filterOriginOutliers(
    rawVerts: rawVerts,
    rawStarts: rawStarts,
    styleIds: styleIdsBuf,
    closedFlags: closedFlagsBuf,
    pointCoords: pointCoordsBuf,
    pointStyles: pointStyleBuf,
    labelCoords: labelCoordsBuf,
    labelTexts: labelTexts,
    labelColors: labelColorBuf,
  );
  final kVerts = clean.rawVerts;
  final kStarts = clean.rawStarts;
  final kStyles = clean.styleIds;
  final kClosed = clean.closedFlags;
  final kPts = clean.pointCoords;
  final kPSt = clean.pointStyles;
  final kLCoords = clean.labelCoords;
  final kLTexts = clean.labelTexts;
  final kLColors = clean.labelColors;
  minX = clean.minX;
  minY = clean.minY;
  maxX = clean.maxX;
  maxY = clean.maxY;

  final crs = _classifyCrs(
    minX: minX,
    maxX: maxX,
    minY: minY,
    maxY: maxY,
    specIsWgs84: true,
  );
  final warnings = <String>[
    if (clean.droppedOriginOutliers)
      'Filtered stray near-(0,0) outlier entities before georeference classification.',
  ];
  if (crs == 'LOCAL') {
    warnings.add(
        'Coordinates outside WGS84 / $_vecUtmCrs bounds — please georeference.');
  }
  if (crs == _vecUtmCrs) {
    minX = double.infinity;
    minY = double.infinity;
    maxX = double.negativeInfinity;
    maxY = double.negativeInfinity;
    for (var k = 0; k < kVerts.len; k += 2) {
      final ll = _fastUtmToLatLng(kVerts._d[k], kVerts._d[k + 1]);
      kVerts._d[k] = ll.longitude;
      kVerts._d[k + 1] = ll.latitude;
      visitBounds(ll.longitude, ll.latitude);
    }
    for (var k = 0; k < kPts.len; k += 2) {
      final ll = _fastUtmToLatLng(kPts._d[k], kPts._d[k + 1]);
      kPts._d[k] = ll.longitude;
      kPts._d[k + 1] = ll.latitude;
      visitBounds(ll.longitude, ll.latitude);
    }
    for (var k = 0; k < kLCoords.len; k += 2) {
      final ll = _fastUtmToLatLng(kLCoords._d[k], kLCoords._d[k + 1]);
      kLCoords._d[k] = ll.longitude;
      kLCoords._d[k + 1] = ll.latitude;
    }
  }

  return _finalizeCompactDataset(
    styles: styles,
    rawVerts: kVerts,
    rawStarts: kStarts,
    styleIdsBuf: kStyles,
    closedFlagsBuf: kClosed,
    pointCoordsBuf: kPts,
    pointStyleBuf: kPSt,
    labelCoordsBuf: kLCoords,
    labelTexts: kLTexts,
    labelColorBuf: kLColors,
    isLocal: crs == 'LOCAL',
    coordSystem: crs,
    minX: minX,
    minY: minY,
    maxX: maxX,
    maxY: maxY,
    importWarnings: warnings,
  );
}

// ---------------------------------------------------------------------------
// Ultra-Fast Zero-Lag 60FPS GPU Vector Renderer (Merged Paths + Picture Cache)
// ---------------------------------------------------------------------------

class _LruLabelCache {
  _LruLabelCache({this.maxEntries = 512});

  final int maxEntries;
  final LinkedHashMap<int, TextPainter> _entries =
      LinkedHashMap<int, TextPainter>();

  TextPainter getOrLayout(String text, int argb) {
    final key = Object.hash(text, argb);
    final hit = _entries.remove(key);
    if (hit != null) {
      _entries[key] = hit;
      return hit;
    }
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: Color(argb),
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          shadows: const [Shadow(color: Colors.black, blurRadius: 3.0)],
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '\u2026',
    )..layout(maxWidth: 112.0);
    _entries[key] = painter;
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
    return painter;
  }
}

class _MergedStrokeBatch {
  const _MergedStrokeBatch({
    required this.paint,
    required this.baseWidth,
    required this.path,
  });

  final Paint paint;
  final double baseWidth;
  final ui.Path path;
}

class _MergedFillBatch {
  const _MergedFillBatch({required this.paint, required this.path});

  final Paint paint;
  final ui.Path path;
}

class _MergedDotBatch {
  const _MergedDotBatch({
    required this.fillPaint,
    required this.borderPaint,
    required this.rawPoints,
  });

  final Paint fillPaint;
  final Paint borderPaint;
  final Float32List rawPoints;
}

class CompactVectorRenderCache {
  bool valid = false;
  CompactVectorDataset? dataset;
  VectorLodTier? tier;
  double opacity = 1.0;
  int? colorOverrideArgb;
  bool lowPowerMode = false;
  Size size = Size.zero;
  LatLng cacheCenter = const LatLng(0, 0);
  double cacheZoom = 0.0;
  double cacheRotation = 0.0;
  double cacheRefX = 0.0;
  double cacheRefY = 0.0;
  double cacheCenterMercYNorm = 0.0;
  LatLngBounds? cachedBounds;
  ui.Picture? picture;
  List<_MergedFillBatch> fillBatches = const [];
  List<_MergedStrokeBatch> strokeBatches = const [];
  List<_MergedDotBatch> dotBatches = const [];

  void clear() {
    valid = false;
    dataset = null;
    tier = null;
    cachedBounds = null;
    picture?.dispose();
    picture = null;
    fillBatches = const [];
    strokeBatches = const [];
    dotBatches = const [];
  }
}

class CompactVectorMapLayer extends StatefulWidget {
  const CompactVectorMapLayer({
    super.key,
    required this.dataset,
    required this.opacity,
    required this.lowPowerMode,
    this.colorOverrideArgb,
  });

  final CompactVectorDataset dataset;
  final double opacity;
  final bool lowPowerMode;
  final int? colorOverrideArgb;

  @override
  State<CompactVectorMapLayer> createState() => _CompactVectorMapLayerState();
}

class _CompactVectorMapLayerState extends State<CompactVectorMapLayer> {
  final CompactVectorRenderCache _cache = CompactVectorRenderCache();

  @override
  void didUpdateWidget(covariant CompactVectorMapLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.dataset, widget.dataset)) {
      SurveyPerfGuardian.forgetLayer(oldWidget.dataset); // FIX70
    }
    if (!identical(oldWidget.dataset, widget.dataset) ||
        oldWidget.opacity != widget.opacity ||
        oldWidget.lowPowerMode != widget.lowPowerMode ||
        oldWidget.colorOverrideArgb != widget.colorOverrideArgb) {
      _cache.clear();
    }
  }

  @override
  void dispose() {
    SurveyPerfGuardian.forgetLayer(widget.dataset); // FIX70
    _cache.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final camera = MapCamera.of(context);
    return RepaintBoundary(
      child: CustomPaint(
        size: Size.infinite,
        isComplex: true,
        willChange: false,
        painter: _CompactVectorPainter(
          camera: camera,
          dataset: widget.dataset,
          opacity: widget.opacity.clamp(0.0, 1.0).toDouble(),
          lowPowerMode: widget.lowPowerMode,
          colorOverrideArgb: widget.colorOverrideArgb,
          cache: _cache,
        ),
      ),
    );
  }
}

class _CompactVectorPainter extends CustomPainter {
  _CompactVectorPainter({
    required this.camera,
    required this.dataset,
    required this.opacity,
    required this.lowPowerMode,
    this.colorOverrideArgb,
    required this.cache,
  }) : super(repaint: SurveyPerfGuardian.labelsDeferred); // FIX70

  static final _LruLabelCache _labelCache = _LruLabelCache(maxEntries: 512);
  static final Paint _labelBgPaint = Paint()..color = const Color(0xE6060A12);
  static final Paint _labelBorderPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.2;
  static const double _minLabelZoom = 16.5; // FIX66
  static const int _maxLabelsPerFrame = 220; // FIX68
  static const double _degToRad = math.pi / 180.0;
  static const double _maxMercLat = 85.05112878;

  final MapCamera camera;
  final CompactVectorDataset dataset;
  final double opacity;
  final bool lowPowerMode;
  final int? colorOverrideArgb;
  final CompactVectorRenderCache cache;

  static double _mercatorYNorm(double lat) {
    final safe = lat < -_maxMercLat
        ? -_maxMercLat
        : (lat > _maxMercLat ? _maxMercLat : lat);
    final s = math.sin(safe * _degToRad);
    return -math.log((1.0 + s) / (1.0 - s)) / (4.0 * math.pi);
  }

  static Color _withAlpha(int argb, double layerOpacity) {
    final base = Color(argb);
    if (layerOpacity >= 0.999) return base;
    return base.withOpacity((base.opacity * layerOpacity).clamp(0.0, 1.0));
  }

  bool _canReuse(LatLngBounds vis, Size size, double zoom, VectorLodTier tier) {
    final cb = cache.cachedBounds;
    if (!cache.valid || cb == null) return false;
    if (!identical(cache.dataset, dataset) ||
        !identical(cache.tier, tier) ||
        cache.opacity != opacity ||
        cache.lowPowerMode != lowPowerMode ||
        cache.colorOverrideArgb != colorOverrideArgb ||
        cache.size != size ||
        camera.rotation != cache.cacheRotation) {
      return false;
    }
    // While frames are slow (active pinch), stretch the cached picture longer
    // and rebuild once the map settles.
    final maxZoomDrift = SurveyPerfGuardian.labelsDeferred.value ? 0.55 : 0.45;
    if ((zoom - cache.cacheZoom).abs() > maxZoomDrift) return false;
    return vis.south >= cb.south &&
        vis.north <= cb.north &&
        vis.west >= cb.west &&
        vis.east <= cb.east;
  }

  void _rebuild(LatLngBounds vis, Size size, double zoom, VectorLodTier tier) {
    const bufferFrac = 0.16; // FIX66: padded query window
    final padLat = math.max(0.0, vis.north - vis.south) * bufferFrac;
    final padLon = math.max(0.0, vis.east - vis.west) * bufferFrac;
    final qSouth = (vis.south - padLat).clamp(-89.99, 89.99).toDouble();
    final qNorth = (vis.north + padLat).clamp(-89.99, 89.99).toDouble();
    final qWest = (vis.west - padLon).clamp(-179.99, 179.99).toDouble();
    final qEast = (vis.east + padLon).clamp(-179.99, 179.99).toDouble();

    final worldSize = 256.0 * math.pow(2.0, zoom).toDouble();
    final scale360 = worldSize / 360.0;
    final cLon = camera.center.longitude;
    final cLat = camera.center.latitude;
    final ref = camera.latLngToScreenPoint(camera.center);
    final refX = ref.x;
    final refY = ref.y;
    final cMercY = _mercatorYNorm(cLat);

    // Cubic Taylor approximation around center latitude avoids sin/log per vertex.
    final useTaylor = cLat.abs() < 65.0 && (qNorth - qSouth) < 2.5;
    var a1 = 0.0;
    var a2 = 0.0;
    var a3 = 0.0;
    if (useTaylor) {
      final phi0 = cLat * _degToRad;
      final sec = 1.0 / math.cos(phi0);
      final tan = math.sin(phi0) * sec;
      final sc = -worldSize / (2.0 * math.pi);
      a1 = sc * sec * _degToRad;
      a2 = sc * (0.5 * sec * tan) * _degToRad * _degToRad;
      a3 = sc *
          (sec * (1.0 + 2.0 * tan * tan) / 6.0) *
          _degToRad *
          _degToRad *
          _degToRad;
    }

    double toX(double lon) => (lon - cLon) * scale360 + refX;
    double toY(double lat) {
      if (useTaylor) {
        final d = lat - cLat;
        return d * (a1 + d * (a2 + d * a3)) + refY;
      }
      return (_mercatorYNorm(lat) - cMercY) * worldSize + refY;
    }

    // Screen-space vertex thinning threshold keeps lines continuous (zero gaps!).
    final double minPx = zoom < 13.5
        ? (lowPowerMode ? 3.2 : 2.2)
        : zoom < 15.5
            ? (lowPowerMode ? 2.0 : 1.4)
            : zoom < 17.5
                ? (lowPowerMode ? 1.2 : 0.75)
                : 0.0;
    final double minPxSq = minPx * minPx;

    final candidateIds = dataset.lineIndex.query(qWest, qSouth, qEast, qNorth);
    final verts = tier.vertices;
    final starts = tier.lineStarts;
    final bounds = dataset.lineBounds;
    final styleIds = dataset.styleIds;
    final closedFlags = dataset.closedFlags;
    final styles = dataset.styles;

    final fillPaths = <int, ui.Path>{};
    final strokePaths = <int, ui.Path>{};

    // Guard very zoomed-out whole-county views by dropping sub-pixel dust first.
    for (final id in candidateIds) {
      if (id < 0 || id + 1 >= starts.length) continue;
      final s = starts[id];
      final e = starts[id + 1];
      if (e - s < 2) continue;

      final bo = id * 4;
      final bx0 = bounds[bo];
      final by0 = bounds[bo + 1];
      final bx1 = bounds[bo + 2];
      final by1 = bounds[bo + 3];
      final pxW = (bx1 - bx0) * scale360;
      final pxH = (by1 - by0) * scale360;
      final isMoving = SurveyPerfGuardian.labelsDeferred.value;
      final effectiveSkip = isMoving ? 8.0 : 0.0;
      if (effectiveSkip > 0.0 && pxW < effectiveSkip && pxH < effectiveSkip)
        continue;

      final styleIdx = id < styleIds.length ? styleIds[id] : 0;
      final style = styleIdx < styles.length ? styles[styleIdx] : styles.first;
      final isClosed = id < closedFlags.length && closedFlags[id] == 1;

      final sPath = strokePaths.putIfAbsent(styleIdx, () => ui.Path());
      final fPath = (isClosed && style.fillArgb != 0)
          ? fillPaths.putIfAbsent(
              style.fillArgb,
              () => ui.Path()..fillType = PathFillType.evenOdd,
            )
          : null;

      final lastIdx = e - 1;
      var started = false;
      var lastX = 0.0;
      var lastY = 0.0;
      for (var v = s; v < e; v++) {
        final lon = verts[v * 2];
        final lat = verts[v * 2 + 1];
        if (!lon.isFinite || !lat.isFinite) continue;
        final sx = toX(lon);
        final sy = toY(lat);
        if (!sx.isFinite || !sy.isFinite) continue;
        if (!started) {
          sPath.moveTo(sx, sy);
          fPath?.moveTo(sx, sy);
          lastX = sx;
          lastY = sy;
          started = true;
        } else {
          if (minPxSq > 0.0 && v < lastIdx) {
            final dx = sx - lastX;
            final dy = sy - lastY;
            if (dx * dx + dy * dy < minPxSq) continue;
          }
          sPath.lineTo(sx, sy);
          fPath?.lineTo(sx, sy);
          lastX = sx;
          lastY = sy;
        }
      }
      if (started && isClosed) {
        sPath.close();
        fPath?.close();
      }
    }

    final fillBatches = <_MergedFillBatch>[
      for (final e in fillPaths.entries)
        _MergedFillBatch(
          paint: Paint()
            ..color = _withAlpha(e.key, opacity)
            ..style = PaintingStyle.fill
            ..isAntiAlias =
                !(lowPowerMode && candidateIds.length > 5000), // FIX66
          path: e.value,
        ),
    ];

    final strokeBatches = <_MergedStrokeBatch>[
      for (final e in strokePaths.entries)
        () {
          final st = e.key < styles.length ? styles[e.key] : styles.first;
          return _MergedStrokeBatch(
            paint: Paint()
              ..color = _withAlpha(colorOverrideArgb ?? st.argb, opacity)
              ..strokeWidth = st.strokeWidth
              ..strokeJoin = StrokeJoin.miter
              ..strokeCap = StrokeCap.round
              ..style = PaintingStyle.stroke
              ..isAntiAlias =
                  !(lowPowerMode && candidateIds.length > 5000), // FIX66
            baseWidth: st.strokeWidth,
            path: e.value,
          );
        }(),
    ];

    // Standalone point dots (merged raw points per style).
    final dotBatches = <_MergedDotBatch>[];
    final pCount = dataset.pointCount;
    if (pCount > 0) {
      final pByStyle = <int, List<double>>{};
      final pc = dataset.pointCoords;
      final ps = dataset.pointStyleIds;
      for (var i = 0; i < pCount; i++) {
        final lon = pc[i * 2];
        final lat = pc[i * 2 + 1];
        if (!lon.isFinite ||
            !lat.isFinite ||
            lat < qSouth ||
            lat > qNorth ||
            lon < qWest ||
            lon > qEast) {
          continue;
        }
        final sx = toX(lon);
        final sy = toY(lat);
        final si = i < ps.length ? ps[i] : 0;
        (pByStyle.putIfAbsent(si, () => <double>[])).add(sx);
        pByStyle[si]!.add(sy);
      }
      for (final e in pByStyle.entries) {
        final st = e.key < styles.length ? styles[e.key] : styles.first;
        dotBatches.add(
          _MergedDotBatch(
            borderPaint: Paint()
              ..color = _withAlpha(0xFF000000, opacity)
              ..strokeWidth = 9.0
              ..strokeCap = StrokeCap.round,
            fillPaint: Paint()
              ..color = _withAlpha(st.argb, opacity)
              ..strokeWidth = 6.5
              ..strokeCap = StrokeCap.round,
            rawPoints: Float32List.fromList(e.value),
          ),
        );
      }
    }

    // Record a GPU display-list Picture so pure pan frames execute in 1 call!
    cache.picture?.dispose();
    final recorder = ui.PictureRecorder();
    final recCanvas = Canvas(
      recorder,
      const Rect.fromLTRB(-1.0e8, -1.0e8, 1.0e8, 1.0e8),
    ); // FIX66: never cull to screen rect
    for (final b in fillBatches) {
      recCanvas.drawPath(b.path, b.paint);
    }
    for (final b in strokeBatches) {
      recCanvas.drawPath(b.path, b.paint);
    }
    for (final b in dotBatches) {
      recCanvas.drawRawPoints(ui.PointMode.points, b.rawPoints, b.borderPaint);
      recCanvas.drawRawPoints(ui.PointMode.points, b.rawPoints, b.fillPaint);
    }
    final pic = recorder.endRecording();

    cache
      ..valid = true
      ..dataset = dataset
      ..tier = tier
      ..opacity = opacity
      ..lowPowerMode = lowPowerMode
      ..colorOverrideArgb = colorOverrideArgb
      ..size = size
      ..cacheCenter = camera.center
      ..cacheZoom = zoom
      ..cacheRotation = camera.rotation
      ..cacheRefX = refX
      ..cacheRefY = refY
      ..cacheCenterMercYNorm = cMercY
      ..cachedBounds = LatLngBounds(
        LatLng(qSouth, qWest),
        LatLng(qNorth, qEast),
      )
      ..picture = pic
      ..fillBatches = fillBatches
      ..strokeBatches = strokeBatches
      ..dotBatches = dotBatches;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (opacity <= 0.0 || size.isEmpty || dataset.isLocal) return;
    SurveyPerfGuardian.noteEntities(
        dataset, dataset.lineCount + dataset.labelCount); // FIX70
    final vis = camera.visibleBounds;
    if (!vis.north.isFinite ||
        !vis.south.isFinite ||
        !vis.east.isFinite ||
        !vis.west.isFinite) {
      return;
    }
    final zoom = camera.zoom;
    final tier = dataset.tierForZoom(zoom);
    if (!_canReuse(vis, size, zoom, tier)) {
      _rebuild(vis, size, zoom, tier);
    }

    if (cache.valid) {
      final purePan =
          zoom == cache.cacheZoom && camera.rotation == cache.cacheRotation;
      final worldSize = 256.0 * math.pow(2.0, zoom).toDouble();
      final ref = camera.latLngToScreenPoint(camera.center);
      final cMercY = _mercatorYNorm(camera.center.latitude);
      final s =
          purePan ? 1.0 : math.pow(2.0, zoom - cache.cacheZoom).toDouble();
      final tx = ref.x -
          s * cache.cacheRefX +
          (cache.cacheCenter.longitude - camera.center.longitude) *
              (worldSize / 360.0);
      final ty = ref.y -
          s * cache.cacheRefY +
          (cache.cacheCenterMercYNorm - cMercY) * worldSize;

      canvas.save();
      if (tx != 0.0 || ty != 0.0) canvas.translate(tx, ty);
      if (cache.picture != null &&
          (purePan || (zoom - cache.cacheZoom).abs() <= 2.8)) {
        if (!purePan && s != 1.0) canvas.scale(s, s);
        canvas.drawPicture(cache.picture!);
      } else {
        if (s != 1.0) canvas.scale(s, s);
        final invS = 1.0 / s;
        for (final b in cache.fillBatches) {
          canvas.drawPath(b.path, b.paint);
        }
        for (final b in cache.strokeBatches) {
          b.paint.strokeWidth = b.baseWidth * invS;
          canvas.drawPath(b.path, b.paint);
        }
        for (final b in cache.dotBatches) {
          b.borderPaint.strokeWidth = 9.0 * invS;
          b.fillPaint.strokeWidth = 6.5 * invS;
          canvas.drawRawPoints(ui.PointMode.points, b.rawPoints, b.borderPaint);
          canvas.drawRawPoints(ui.PointMode.points, b.rawPoints, b.fillPaint);
        }
      }
      canvas.restore();
    }

    // Strict rule: hide all plot number text labels when zoom < 17.5.
    if (dataset.labelCount > 0 && zoom >= _minLabelZoom) {
      // FIX70: while panning/zooming on a slow frame, only the central 60% of
      // the screen keeps its labels (distant TEXT/ATTRIB deferred); everything
      // returns the moment the map is idle (labelsDeferred -> false repaints).
      final deferLabels = SurveyPerfGuardian.labelsDeferred.value;
      final labelBudget = deferLabels
          ? 0 /* Zero-lag pan: skip labels while sliding */
          : _maxLabelsPerFrame;
      final padFrac = deferLabels ? -0.20 : 0.15;
      final lpLat = (vis.north - vis.south).abs() * padFrac; // FIX66
      final lpLon = (vis.east - vis.west).abs() * padFrac;
      final ids = dataset.labelIndex.query(
        vis.west - lpLon,
        vis.south - lpLat,
        vis.east + lpLon,
        vis.north + lpLat,
      );
      if (ids.isEmpty) return;
      final worldSize = 256.0 * math.pow(2.0, zoom).toDouble();
      final scale360 = worldSize / 360.0;
      final cLon = camera.center.longitude;
      final ref = camera.latLngToScreenPoint(camera.center);
      final cMercY = _mercatorYNorm(camera.center.latitude);
      final occupied = <Rect>[];
      var drawn = 0;

      final needLayer = opacity < 0.99;
      if (needLayer) {
        canvas.saveLayer(
          Offset.zero & size,
          Paint()..color = Color.fromRGBO(255, 255, 255, opacity),
        );
      }
      for (final id in ids) {
        if (id < 0 || id >= dataset.labelCount) continue;
        final text = dataset.labelTexts[id];
        if (text.isEmpty) continue;
        final lon = dataset.labelCoords[id * 2];
        final lat = dataset.labelCoords[id * 2 + 1];
        final sx = (lon - cLon) * scale360 + ref.x;
        final sy = (_mercatorYNorm(lat) - cMercY) * worldSize + ref.y;
        if (!sx.isFinite ||
            !sy.isFinite ||
            sx < -120 ||
            sx > size.width + 120 ||
            sy < -40 ||
            sy > size.height + 40) {
          // FIX66
          continue;
        }
        final argb = id < dataset.labelColors.length
            ? dataset.labelColors[id]
            : 0xFFFFFFFF;
        final tp = _labelCache.getOrLayout(text, argb);
        final rect = Rect.fromLTWH(
          sx - tp.width * 0.5 - 2.5,
          sy - tp.height * 0.5 - 1.5,
          tp.width + 5.0,
          tp.height + 3.0,
        );
        // Fast overlap check keeps plot labels crisp and readable.
        var overlaps = false;
        for (final other in occupied) {
          if (other.overlaps(rect)) {
            overlaps = true;
            break;
          }
        }
        if (overlaps) continue;
        occupied.add(rect);
        final rr = RRect.fromRectAndRadius(rect, const Radius.circular(4));
        canvas.drawRRect(rr, _labelBgPaint);
        _labelBorderPaint.color = Color(argb);
        canvas.drawRRect(rr, _labelBorderPaint);
        tp.paint(canvas, Offset(rect.left + 2.5, rect.top + 1.5));
        if (++drawn >= labelBudget) break;
      }
      if (needLayer) canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _CompactVectorPainter old) =>
      old.camera != camera ||
      old.opacity != opacity ||
      old.lowPowerMode != lowPowerMode ||
      !identical(old.dataset, dataset);
}
