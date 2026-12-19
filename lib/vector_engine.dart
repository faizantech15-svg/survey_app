import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart' show Archive, ArchiveFile, ZipDecoder;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;

import 'dxf.dart';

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
  });

  final List<VectorStyle> styles;
  final Uint16List styleIds;
  final Uint8List closedFlags;

  /// Fine (~0.15 m), Medium (~1.2 m), Coarse (~5.0 m) DP simplification tiers.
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
  final String coordSystem; // 'WGS84', 'UTM45N', 'LOCAL'
  final int rawVertexCount;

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
    if (zoom >= 17.5) return lod0;
    if (zoom >= 14.5) return lod1;
    return lod2;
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
    final limitSq = maxMeters == null ? double.infinity : maxMeters * maxMeters;

    void consider(double lon, double lat) {
      if (!lon.isFinite || !lat.isFinite) return;
      final qx = (lon * 1e7).round();
      final qy = (lat * 1e7).round();
      final hash = (qx * 73856093) ^ (qy * 19349663);
      if (!seen.add(hash)) return;
      final dy = (lat - from.latitude) * 111320.0;
      final dx = (lon - from.longitude) * 111320.0 * cosLat;
      final d2 = dx * dx + dy * dy;
      if (d2 > limitSq) return;
      if (bestDist.length == count && d2 >= bestDist.last) return;
      var pos = bestDist.length;
      bestDist.add(d2);
      bestPts.add(LatLng(lat, lon));
      while (pos > 0 && bestDist[pos - 1] > d2) {
        bestDist[pos] = bestDist[pos - 1];
        bestPts[pos] = bestPts[pos - 1];
        pos--;
      }
      bestDist[pos] = d2;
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
      if (bestPts.length >= count &&
          bestDist.last <= (r * 0.9) * (r * 0.9)) {
        break;
      }
    }
    return bestPts;
  }

  /// Fast local closed-plot lookup for tap-inside-plot Dismil/Katha area.
  /// Uses ONLY plot boundary lines (ignores dots & plot numbers), splits T & X crossings.
  List<LatLng>? findClosedPlotRing(LatLng tapPoint) {
    if (isLocal) return null;
    final cosLat = math.cos(tapPoint.latitude * math.pi / 180.0).abs().clamp(0.1, 1.0);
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
      final isClosed = closedFlags[id] == 1 ||
          _approxSame(verts[s * 2], verts[s * 2 + 1], verts[(e - 1) * 2], verts[(e - 1) * 2 + 1]);
      if (!isClosed) continue;
      final base = id * 4;
      if (px < lineBounds[base] || px > lineBounds[base + 2] ||
          py < lineBounds[base + 1] || py > lineBounds[base + 3]) continue;
      if (!_pointInFlatRing(px, py, verts, s, e)) continue;
      final area = _flatRingAreaSqM(verts, s, e, py, cosLat);
      if (area > 6.0 && area < bestArea) {
        bestArea = area;
        bestClosed = [for (var v = s; v < e; v++) LatLng(verts[v * 2 + 1], verts[v * 2])];
      }
    }
    if (bestClosed != null) return bestClosed;
    if (ids.length > 5000) return null;

    const mPerDegLat = 111320.0;
    final mPerDegLon = 111320.0 * cosLat;
    double toMx(double lon) => (lon - px) * mPerDegLon;
    double toMy(double lat) => (lat - py) * mPerDegLat;
    LatLng toLatLng(double mx, double my) => LatLng(py + my / mPerDegLat, px + mx / mPerDegLon);

    final segAx = <double>[], segAy = <double>[], segBx = <double>[], segBy = <double>[];
    for (final id in ids) {
      if (id < 0 || id + 1 >= starts.length) continue;
      final s = starts[id], e = starts[id + 1];
      if (e - s < 2) continue;
      final base = id * 4;
      final bw = (lineBounds[base + 2] - lineBounds[base]) * mPerDegLon;
      final bh = (lineBounds[base + 3] - lineBounds[base + 1]) * mPerDegLat;
      // Ignore dots (< 0.35m) and plot-number glyphs (< 3.5m)
      if (bw < 3.5 && bh < 3.5) continue;
      for (var v = s + 1; v < e; v++) {
        final ax = toMx(verts[(v - 1) * 2]), ay = toMy(verts[(v - 1) * 2 + 1]);
        final bx = toMx(verts[v * 2]), by = toMy(verts[v * 2 + 1]);
        if ((bx - ax) * (bx - ax) + (by - ay) * (by - ay) < 0.04) continue;
        segAx.add(ax); segAy.add(ay); segBx.add(bx); segBy.add(by);
        if (segAx.length >= 5500) break;
      }
      if (segAx.length >= 5500) break;
    }
    if (segAx.isEmpty) return null;

    const snapTol = 0.65;
    const snapTolSq = snapTol * snapTol;
    final nodeX = <double>[], nodeY = <double>[];
    int getOrAddNode(double x, double y) {
      for (var i = 0; i < nodeX.length; i++) {
        final dx = nodeX[i] - x, dy = nodeY[i] - y;
        if (dx * dx + dy * dy <= snapTolSq) return i;
      }
      nodeX.add(x); nodeY.add(y);
      return nodeX.length - 1;
    }

    final rawN1 = List<int>.generate(segAx.length, (i) => getOrAddNode(segAx[i], segAy[i]));
    final rawN2 = List<int>.generate(segAx.length, (i) => getOrAddNode(segBx[i], segBy[i]));
    final splits = List<List<({double t, int node})>>.generate(segAx.length, (_) => []);

    for (var i = 0; i < segAx.length; i++) {
      final n1 = rawN1[i], n2 = rawN2[i];
      if (n1 == n2) continue;
      final ax = nodeX[n1], ay = nodeY[n1], bx = nodeX[n2], by = nodeY[n2];
      final abx = bx - ax, aby = by - ay;
      final abLenSq = abx * abx + aby * aby;
      if (abLenSq < 0.25) continue;
      for (var k = 0; k < nodeX.length; k++) {
        if (k == n1 || k == n2) continue;
        final kx = nodeX[k], ky = nodeY[k];
        if (kx < math.min(ax, bx) - snapTol || kx > math.max(ax, bx) + snapTol ||
            ky < math.min(ay, by) - snapTol || ky > math.max(ay, by) + snapTol) continue;
        final t = ((kx - ax) * abx + (ky - ay) * aby) / abLenSq;
        if (t <= 0.02 || t >= 0.98) continue;
        final dx = kx - (ax + t * abx), dy = ky - (ay + t * aby);
        if (dx * dx + dy * dy <= snapTolSq) splits[i].add((t: t, node: k));
      }
    }

    for (var i = 0; i < segAx.length; i++) {
      final a1 = rawN1[i], a2 = rawN2[i];
      if (a1 == a2) continue;
      final x1 = nodeX[a1], y1 = nodeY[a1], x2 = nodeX[a2], y2 = nodeY[a2];
      final rdx = x2 - x1, rdy = y2 - y1;
      for (var j = i + 1; j < segAx.length; j++) {
        final b1 = rawN1[j], b2 = rawN2[j];
        if (b1 == b2 || a1 == b1 || a1 == b2 || a2 == b1 || a2 == b2) continue;
        final x3 = nodeX[b1], y3 = nodeY[b1], x4 = nodeX[b2], y4 = nodeY[b2];
        final denom = rdx * (y4 - y3) - rdy * (x4 - x3);
        if (denom.abs() < 1e-9) continue;
        final t = ((x3 - x1) * (y4 - y3) - (y3 - y1) * (x4 - x3)) / denom;
        final u = ((x3 - x1) * rdy - (y3 - y1) * rdx) / denom;
        if (t > 0.02 && t < 0.98 && u > 0.02 && u < 0.98) {
          final cn = getOrAddNode(x1 + t * rdx, y1 + t * rdy);
          splits[i].add((t: t, node: cn));
          splits[j].add((t: u, node: cn));
        }
      }
    }

    final adj = <int, Set<int>>{};
    final edgeSeen = <int>{};
    void addEdge(int u, int v) {
      if (u == v) return;
      final a = u < v ? u : v, b = u < v ? v : u;
      if (!edgeSeen.add((a << 16) | b)) return;
      (adj[u] ??= <int>{}).add(v);
      (adj[v] ??= <int>{}).add(u);
    }

    for (var i = 0; i < segAx.length; i++) {
      final n1 = rawN1[i], n2 = rawN2[i];
      if (n1 == n2) continue;
      final sp = splits[i];
      if (sp.isEmpty) {
        addEdge(n1, n2);
      } else {
        sp.sort((l, r) => l.t.compareTo(r.t));
        var prev = n1;
        for (final item in sp) { addEdge(prev, item.node); prev = item.node; }
        addEdge(prev, n2);
      }
    }

    bool pruned;
    do {
      pruned = false;
      final leaves = [for (final e in adj.entries) if (e.value.length <= 1) e.key];
      if (leaves.isNotEmpty) {
        pruned = true;
        for (final leaf in leaves) {
          for (final nb in adj.remove(leaf) ?? const <int>{}) { adj[nb]?.remove(leaf); }
        }
      }
    } while (pruned);
    if (adj.length < 3) return null;

    final candidates = <({double dx, int u, int v})>[];
    final raySeen = <int>{};
    adj.forEach((u, nbrs) {
      final ux = nodeX[u], uy = nodeY[u];
      for (final v in nbrs) {
        final a = u < v ? u : v, b = u < v ? v : u;
        if (!raySeen.add((a << 16) | b)) continue;
        final vx = nodeX[v], vy = nodeY[v];
        if ((uy > 0.0) != (vy > 0.0)) {
          final hx = ux + (0.0 - uy) * (vx - ux) / (vy - uy);
          if (hx > 0.0) candidates.add((dx: hx, u: u, v: v));
        }
      }
    });
    if (candidates.isEmpty) return null;
    candidates.sort((l, r) => l.dx.compareTo(r.dx));

    for (var attempt = 0; attempt < math.min(candidates.length, 16); attempt++) {
      final c = candidates[attempt];
      final ux = nodeX[c.u], uy = nodeY[c.u], vx = nodeX[c.v], vy = nodeY[c.v];
      final cross = (vx - ux) * (0.0 - uy) - (vy - uy) * (0.0 - ux);
      final startU = cross >= 0 ? c.u : c.v;
      final startV = cross >= 0 ? c.v : c.u;
      final ringNodes = <int>[startU];
      final dirSeen = <int>{(startU << 16) | startV};
      var prev = startU, curr = startV, closed = false;

      for (var step = 0; step < 360; step++) {
        ringNodes.add(curr);
        if (curr == startU) { closed = ringNodes.length >= 4; break; }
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
          if (cw < bestCw) { bestCw = cw; nextNode = cand; }
        }
        if (nextNode == null || !dirSeen.add((curr << 16) | nextNode)) break;
        prev = curr; curr = nextNode;
      }
      if (!closed) continue;
      final poly = [for (var k = 0; k < ringNodes.length - 1; k++) toLatLng(nodeX[ringNodes[k]], nodeY[ringNodes[k]])];
      if (poly.length < 3 || !_pointInLatLngRing(py, px, poly)) continue;
      final area = _latLngRingAreaSqM(poly);
      if (area > 6.0 && area < bestArea) { bestArea = area; bestClosed = poly; }
    }
    return bestClosed;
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
      final ll =
          transform(Offset(labelCoords[i * 2], labelCoords[i * 2 + 1]));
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
    final crosses = (ay > py) != (by > py) &&
        px < (bx - ax) * (py - ay) / (by - ay) + ax;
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
) {
  final ox = verts[start * 2];
  final oy = verts[start * 2 + 1];
  const mPerDeg = 111320.0;
  final sx = mPerDeg * cosLat;
  var sum = 0.0;
  for (var i = start, j = end - 1; i < end; j = i++) {
    final xi = (verts[i * 2] - ox) * sx;
    final yi = (verts[i * 2 + 1] - oy) * mPerDeg;
    final xj = (verts[j * 2] - ox) * sx;
    final yj = (verts[j * 2 + 1] - oy) * mPerDeg;
    sum += (xj * yi) - (xi * yj);
  }
  return sum.abs() * 0.5;
}

double _latLngRingAreaSqM(List<LatLng> pts) {
  if (pts.length < 3) return 0.0;
  final refLat = pts.first.latitude;
  final refLon = pts.first.longitude;
  final cosLat = math.cos(refLat * math.pi / 180.0);
  const mPerDeg = 111320.0;
  final sx = mPerDeg * cosLat;
  var sum = 0.0;
  for (var i = 0, j = pts.length - 1; i < pts.length; j = i++) {
    final xi = (pts[i].longitude - refLon) * sx;
    final yi = (pts[i].latitude - refLat) * mPerDeg;
    final xj = (pts[j].longitude - refLon) * sx;
    final yj = (pts[j].latitude - refLat) * mPerDeg;
    sum += (xj * yi) - (xi * yj);
  }
  return sum.abs() * 0.5;
}

// ---------------------------------------------------------------------------
// Public Isolate Import Entrypoints
// ---------------------------------------------------------------------------

Future<CompactVectorDataset> parseVectorPathIsolate({
  required String path,
  required String extension,
}) async {
  final ext = extension.toLowerCase();
  final transfer = await Isolate.run(() {
    final bytes = File(path).readAsBytesSync();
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
  return CompactVectorDataset.fromTransfer(transfer);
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

  Float64List freeze() => Float64List.fromList(Float64List.sublistView(_d, 0, len));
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

  Uint16List freeze() => Uint16List.fromList(Uint16List.sublistView(_d, 0, len));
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
}) {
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
  final tol0 = isLocal ? span * 0.00008 : 0.18; // ~7 in — RTK crisp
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

  final lod0 = buildTier(rawV, rawS, tol0, 0.0);
  // Cascade coarser tiers from lod0 — dramatically faster on 2M+ vertex files.
  final lod1 = buildTier(
    lod0.vertices,
    lod0.lineStarts,
    tol1,
    isLocal ? span * 0.0005 : 1.6,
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
    rawVertexCount: rawVertexCount,
  );
}

// ---------------------------------------------------------------------------
// Fast Coordinate Helpers & CRS Auto-Detection
// ---------------------------------------------------------------------------

LatLng _fastUtm45NToLatLng(double easting, double northing) {
  const a = 6378137.0;
  const k0 = 0.9996;
  const e2 = 0.0066943799901413165;
  final ep2 = e2 / (1.0 - e2);
  final x = easting - 500000.0;
  final m = northing / k0;
  final e2_2 = e2 * e2;
  final e2_3 = e2_2 * e2;
  final mu = m / (a * (1.0 - e2 / 4.0 - 3.0 * e2_2 / 64.0 - 5.0 * e2_3 / 256.0));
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
  const lon0 = 87.0 * math.pi / 180.0;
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

  final inUtm45 = minX >= 100000.0 &&
      maxX <= 900000.0 &&
      minY >= 100000.0 &&
      maxY <= 9400000.0;
  final inGeo = minX >= -180.0 &&
      maxX <= 180.0 &&
      minY >= -90.0 &&
      maxY <= 90.0;

  if (specIsWgs84) {
    if (inGeo && !(cx.abs() < 0.05 && cy.abs() < 0.05)) return 'WGS84';
    if (inUtm45) return 'UTM45N';
    return 'LOCAL';
  }

  // For DXF: check UTM 45N first (e.g., Bihar ~ E:200k-800k, N:2.6M-3.1M).
  if (inUtm45) return 'UTM45N';
  if (inGeo) {
    // Reject obvious local CAD drawings anchored at (0,0) or spanning > 5 deg.
    final nearZero = cx.abs() < 0.5 && cy.abs() < 0.5;
    final originAnchored = minX.abs() < 1e-4 && minY.abs() < 1e-4;
    if (!nearZero && !originAnchored && spanX < 5.0 && spanY < 5.0) {
      return 'WGS84';
    }
    // Accept real-world regional DXFs in India [68..98, 6..38] with non-zero anchor.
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
      return 0xFFFF9100; // Orange
    case 40:
      return 0xFFFFC400; // Amber
    case 50:
      return 0xFFEEFF41; // Lime
    case 140:
      return 0xFF40C4FF; // Sky blue
    case 210:
      return 0xFFFF4081; // Pink
    default:
      if (c == 0 || c == 256) return 0xFF00E5FF;
      // Pure-Dart HSL->ARGB (safe inside Isolate.run without UI imports).
      final h = ((c * 37) % 360) / 60.0;
      const s = 0.85;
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
  final raw = utf8.decode(Uint8List.sublistView(b, start, end), allowMalformed: true).trim();
  if (!raw.contains('&')) return raw;
  return raw
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'");
}

String? _extractTagAttr(Uint8List b, int tagStart, int tagEnd, String attr) {
  final s = latin1.decode(Uint8List.sublistView(b, tagStart, tagEnd), allowInvalid: true);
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

  int resolveStyle(String? styleUrl, String? folderName, int inlineLine, double inlineWidth, int inlinePoly) {
    var lineArgb = inlineLine;
    var width = inlineWidth;
    var fillArgb = inlinePoly;
    if (lineArgb == 0 && styleUrl != null && styleUrl.isNotEmpty) {
      final k = styleUrl.startsWith('#') ? styleUrl.substring(1) : styleUrl;
      lineArgb = namedLineColor[k] ?? 0;
      if (width <= 0) width = namedLineWidth[k] ?? 0;
      if (fillArgb == 0) fillArgb = namedPolyColor[k] ?? 0;
    }
    if (lineArgb == 0) {
      if (folderName != null && folderName.toUpperCase().contains('MOUZA')) {
        lineArgb = 0xFFFF5252;
        width = width > 0 ? width : 2.0;
      } else if (folderName != null && folderName.toUpperCase().contains('GREY')) {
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
    if (lt + 3 < len && bytes[lt + 1] == 33 && bytes[lt + 2] == 45 && bytes[lt + 3] == 45) {
      var cEnd = lt + 4;
      while (cEnd + 2 < len) {
        if (bytes[cEnd] == 45 && bytes[cEnd + 1] == 45 && bytes[cEnd + 2] == 62) {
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
        if (bytes[cdEnd] == 93 && bytes[cdEnd + 1] == 93 && bytes[cdEnd + 2] == 62) {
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
          rawStarts.add(rawVerts.len ~/ 2);
          styleIdsBuf.add(sIdx);
          closedFlagsBuf.add(isClosed ? 1 : 0);
          var sumX = 0.0;
          var sumY = 0.0;
          for (var k = 0; k < nPts; k++) {
            final x = coordBuf._d[k * 2];
            final y = coordBuf._d[k * 2 + 1];
            rawVerts.addPair(x, y);
            visitBounds(x, y);
            sumX += x;
            sumY += y;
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
              labelCoordsBuf.addPair(sumX / nPts, sumY / nPts);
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

  final crs = _classifyCrs(
    minX: minX,
    maxX: maxX,
    minY: minY,
    maxY: maxY,
    specIsWgs84: true,
  );
  if (crs == 'UTM45N') {
    minX = double.infinity;
    minY = double.infinity;
    maxX = double.negativeInfinity;
    maxY = double.negativeInfinity;
    for (var k = 0; k < rawVerts.len; k += 2) {
      final ll = _fastUtm45NToLatLng(rawVerts._d[k], rawVerts._d[k + 1]);
      rawVerts._d[k] = ll.longitude;
      rawVerts._d[k + 1] = ll.latitude;
      visitBounds(ll.longitude, ll.latitude);
    }
    for (var k = 0; k < pointCoordsBuf.len; k += 2) {
      final ll = _fastUtm45NToLatLng(pointCoordsBuf._d[k], pointCoordsBuf._d[k + 1]);
      pointCoordsBuf._d[k] = ll.longitude;
      pointCoordsBuf._d[k + 1] = ll.latitude;
      visitBounds(ll.longitude, ll.latitude);
    }
    for (var k = 0; k < labelCoordsBuf.len; k += 2) {
      final ll = _fastUtm45NToLatLng(labelCoordsBuf._d[k], labelCoordsBuf._d[k + 1]);
      labelCoordsBuf._d[k] = ll.longitude;
      labelCoordsBuf._d[k + 1] = ll.latitude;
    }
  }

  return _finalizeCompactDataset(
    styles: styles,
    rawVerts: rawVerts,
    rawStarts: rawStarts,
    styleIdsBuf: styleIdsBuf,
    closedFlagsBuf: closedFlagsBuf,
    pointCoordsBuf: pointCoordsBuf,
    pointStyleBuf: pointStyleBuf,
    labelCoordsBuf: labelCoordsBuf,
    labelTexts: labelTexts,
    labelColorBuf: labelColorBuf,
    isLocal: crs == 'LOCAL',
    coordSystem: crs,
    minX: minX,
    minY: minY,
    maxX: maxX,
    maxY: maxY,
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
  if (bytes.length > 22 &&
      utf8.decode(bytes.sublist(0, 22), allowMalformed: true) ==
          'AutoCAD Binary DXF\r\n') {
    throw const FormatException(
      'Binary DXF is not supported. Save as ASCII DXF.',
    );
  }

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
    const VectorStyle(argb: 0xFF00E5FF, strokeWidth: 1.25, name: '0'),
  ];
  final layerArgbMap = <String, int>{};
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
      utf8.decode(Uint8List.sublistView(bytes, s, e), allowMalformed: true);

  String section = '';
  bool inLayerTable = false;
  String curType = '';
  String curLayer = '0';
  int curAci = 0;
  int curTrueColor = 0;
  int curFlags = 0;

  // Entity scratch fields (zero List allocation per entity!).
  double x10 = 0, y20 = 0, x11 = 0, y21 = 0, r40 = 0, a50 = 0, a51 = 0;
  bool has10 = false, has20 = false, has11 = false, has21 = false;
  bool has40 = false, has50 = false, has51 = false;
  String? pendingLayerName;
  double? pendingX;
  final lwPts = _F64Buf(64);
  final polyPts = _F64Buf(64);
  bool polyClosed = false;
  String polyLayer = '0';
  int polyAci = 0;
  int polyTrueColor = 0;
  StringBuffer? textBuf;

  void addArcPts(double cx, double cy, double r, double startDeg, double endDeg, int styleIdx, bool closed) {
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

  void flushEntity() {
    if (curType.isEmpty) return;

    if (section == 'TABLES' && inLayerTable && curType == 'LAYER') {
      final name = pendingLayerName;
      if (name != null && name.isNotEmpty) {
        layerArgbMap[name] = curTrueColor > 0
            ? (0xFF000000 | (curTrueColor & 0x00FFFFFF))
            : _aciToArgb(curAci == 0 ? 7 : curAci);
      }
      pendingLayerName = null;
      return;
    }

    if (section != 'ENTITIES') return;

    if (curType == 'LINE') {
      if (has10 && has20 && has11 && has21) {
        final sIdx = getStyleIndex(curLayer, curAci, curTrueColor);
        rawStarts.add(rawVerts.len ~/ 2);
        styleIdsBuf.add(sIdx);
        closedFlagsBuf.add(0);
        rawVerts.addPair(x10, y20);
        rawVerts.addPair(x11, y21);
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
        if (closed && n >= 3 && !_approxSame(lwPts._d[0], lwPts._d[1], lwPts._d[(n - 1) * 2], lwPts._d[(n - 1) * 2 + 1])) {
          rawVerts.addPair(lwPts._d[0], lwPts._d[1]);
        }
      }
    } else if (curType == 'POLYLINE') {
      polyPts.len = 0;
      polyClosed = (curFlags & 1) == 1;
      polyLayer = curLayer;
      polyAci = curAci;
      polyTrueColor = curTrueColor;
    } else if (curType == 'VERTEX') {
      if (has10 && has20) polyPts.addPair(x10, y20);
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
          visitBounds(px, py);
        }
        if (polyClosed && n >= 3 && !_approxSame(polyPts._d[0], polyPts._d[1], polyPts._d[(n - 1) * 2], polyPts._d[(n - 1) * 2 + 1])) {
          rawVerts.addPair(polyPts._d[0], polyPts._d[1]);
        }
      }
      polyPts.len = 0;
    } else if (curType == 'CIRCLE') {
      if (has10 && has20 && has40 && r40 > 0) {
        addArcPts(x10, y20, r40, 0, 360, getStyleIndex(curLayer, curAci, curTrueColor), true);
      }
    } else if (curType == 'ARC') {
      if (has10 && has20 && has40 && r40 > 0 && has50 && has51) {
        addArcPts(x10, y20, r40, a50, a51, getStyleIndex(curLayer, curAci, curTrueColor), false);
      }
    } else if (curType == 'POINT') {
      if (has10 && has20) {
        final sIdx = getStyleIndex(curLayer, curAci, curTrueColor);
        pointCoordsBuf.addPair(x10, y20);
        pointStyleBuf.add(sIdx);
        visitBounds(x10, y20);
      }
    } else if (curType == 'TEXT' || curType == 'MTEXT') {
      if (has10 && has20 && textBuf != null) {
        final cleaned = _cleanDxfLabel(textBuf!.toString());
        if (cleaned.isNotEmpty) {
          final sIdx = getStyleIndex(curLayer, curAci, curTrueColor);
          labelCoordsBuf.addPair(x10, y20);
          labelTexts.add(cleaned);
          labelColorBuf.add(styles[sIdx].argb);
          visitBounds(x10, y20);
        }
      }
    } else if (curType == 'SPLINE') {
      final n = lwPts.len ~/ 2;
      if (n >= 2) {
        final sIdx = getStyleIndex(curLayer, curAci, curTrueColor);
        rawStarts.add(rawVerts.len ~/ 2);
        styleIdsBuf.add(sIdx);
        closedFlagsBuf.add(0);
        for (var k = 0; k < n; k++) {
          final px = lwPts._d[k * 2];
          final py = lwPts._d[k * 2 + 1];
          rawVerts.addPair(px, py);
          visitBounds(px, py);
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
      has10 = false;
      has20 = false;
      has11 = false;
      has21 = false;
      has40 = false;
      has50 = false;
      has51 = false;
      pendingX = null;
      curLayer = '0';
      curAci = 0;
      curTrueColor = 0;
      curFlags = 0;
      lwPts.len = 0;
      textBuf = null;
      pendingLayerName = null;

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
    } else if (section == 'ENTITIES') {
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
                lwPts.addPair(pendingX!, v);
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
              pendingX = v;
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
              if (pendingX != null) {
                lwPts.addPair(pendingX!, v);
                pendingX = null;
              }
            } else {
              y21 = v;
              has21 = true;
            }
          }
          break;
        case 40:
          final v = _parseAsciiDouble(bytes, vs, ve);
          if (v != null) {
            r40 = v;
            has40 = true;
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
          if (curType == 'TEXT' || curType == 'MTEXT') {
            (textBuf ??= StringBuffer()).write(strAt(vs, ve));
          }
          break;
      }
    }
  }
  flushEntity();
  rawStarts.add(rawVerts.len ~/ 2);

  if (rawStarts.len <= 1 && pointCoordsBuf.len == 0 && labelTexts.isEmpty) {
    throw const FormatException('DXF me koi supported entity nahi mili.');
  }

  final crs = _classifyCrs(
    minX: minX,
    maxX: maxX,
    minY: minY,
    maxY: maxY,
    specIsWgs84: false,
  );
  if (crs == 'UTM45N') {
    minX = double.infinity;
    minY = double.infinity;
    maxX = double.negativeInfinity;
    maxY = double.negativeInfinity;
    for (var k = 0; k < rawVerts.len; k += 2) {
      final ll = _fastUtm45NToLatLng(rawVerts._d[k], rawVerts._d[k + 1]);
      rawVerts._d[k] = ll.longitude;
      rawVerts._d[k + 1] = ll.latitude;
      visitBounds(ll.longitude, ll.latitude);
    }
    for (var k = 0; k < pointCoordsBuf.len; k += 2) {
      final ll = _fastUtm45NToLatLng(pointCoordsBuf._d[k], pointCoordsBuf._d[k + 1]);
      pointCoordsBuf._d[k] = ll.longitude;
      pointCoordsBuf._d[k + 1] = ll.latitude;
      visitBounds(ll.longitude, ll.latitude);
    }
    for (var k = 0; k < labelCoordsBuf.len; k += 2) {
      final ll = _fastUtm45NToLatLng(labelCoordsBuf._d[k], labelCoordsBuf._d[k + 1]);
      labelCoordsBuf._d[k] = ll.longitude;
      labelCoordsBuf._d[k + 1] = ll.latitude;
    }
  }

  return _finalizeCompactDataset(
    styles: styles,
    rawVerts: rawVerts,
    rawStarts: rawStarts,
    styleIdsBuf: styleIdsBuf,
    closedFlagsBuf: closedFlagsBuf,
    pointCoordsBuf: pointCoordsBuf,
    pointStyleBuf: pointStyleBuf,
    labelCoordsBuf: labelCoordsBuf,
    labelTexts: labelTexts,
    labelColorBuf: labelColorBuf,
    isLocal: crs == 'LOCAL',
    coordSystem: crs,
    minX: minX,
    minY: minY,
    maxX: maxX,
    maxY: maxY,
  );
}

String _cleanDxfLabel(String value) => value
    .replaceAll(r'\P', ' ')
    .replaceAll(r'\~', ' ')
    .replaceAll(RegExp(r'\\[A-Za-z][^;]*;'), '')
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
      labelCoordsBuf.addPair(sumX / count, sumY / count);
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
        if (coords is List && coords.length >= 2 && coords[0] is num && coords[1] is num) {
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

  final crs = _classifyCrs(
    minX: minX,
    maxX: maxX,
    minY: minY,
    maxY: maxY,
    specIsWgs84: true,
  );
  if (crs == 'UTM45N') {
    minX = double.infinity;
    minY = double.infinity;
    maxX = double.negativeInfinity;
    maxY = double.negativeInfinity;
    for (var k = 0; k < rawVerts.len; k += 2) {
      final ll = _fastUtm45NToLatLng(rawVerts._d[k], rawVerts._d[k + 1]);
      rawVerts._d[k] = ll.longitude;
      rawVerts._d[k + 1] = ll.latitude;
      visitBounds(ll.longitude, ll.latitude);
    }
    for (var k = 0; k < pointCoordsBuf.len; k += 2) {
      final ll = _fastUtm45NToLatLng(pointCoordsBuf._d[k], pointCoordsBuf._d[k + 1]);
      pointCoordsBuf._d[k] = ll.longitude;
      pointCoordsBuf._d[k + 1] = ll.latitude;
      visitBounds(ll.longitude, ll.latitude);
    }
    for (var k = 0; k < labelCoordsBuf.len; k += 2) {
      final ll = _fastUtm45NToLatLng(labelCoordsBuf._d[k], labelCoordsBuf._d[k + 1]);
      labelCoordsBuf._d[k] = ll.longitude;
      labelCoordsBuf._d[k + 1] = ll.latitude;
    }
  }

  return _finalizeCompactDataset(
    styles: styles,
    rawVerts: rawVerts,
    rawStarts: rawStarts,
    styleIdsBuf: styleIdsBuf,
    closedFlagsBuf: closedFlagsBuf,
    pointCoordsBuf: pointCoordsBuf,
    pointStyleBuf: pointStyleBuf,
    labelCoordsBuf: labelCoordsBuf,
    labelTexts: labelTexts,
    labelColorBuf: labelColorBuf,
    isLocal: crs == 'LOCAL',
    coordSystem: crs,
    minX: minX,
    minY: minY,
    maxX: maxX,
    maxY: maxY,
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
  });

  final CompactVectorDataset dataset;
  final double opacity;
  final bool lowPowerMode;

  @override
  State<CompactVectorMapLayer> createState() => _CompactVectorMapLayerState();
}

class _CompactVectorMapLayerState extends State<CompactVectorMapLayer> {
  final CompactVectorRenderCache _cache = CompactVectorRenderCache();

  @override
  void didUpdateWidget(covariant CompactVectorMapLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.dataset, widget.dataset) ||
        oldWidget.opacity != widget.opacity ||
        oldWidget.lowPowerMode != widget.lowPowerMode) {
      _cache.clear();
    }
  }

  @override
  void dispose() {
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
    required this.cache,
  });

  static final _LruLabelCache _labelCache = _LruLabelCache(maxEntries: 512);
  static final Paint _labelBgPaint = Paint()..color = const Color(0x9A060B12);
  static const double _minLabelZoom = 17.5;
  static const int _maxLabelsPerFrame = 140;
  static const double _degToRad = math.pi / 180.0;
  static const double _maxMercLat = 85.05112878;

  final MapCamera camera;
  final CompactVectorDataset dataset;
  final double opacity;
  final bool lowPowerMode;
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
        cache.size != size ||
        camera.rotation != cache.cacheRotation) {
      return false;
    }
    if ((zoom - cache.cacheZoom).abs() > 1.8) return false;
    return vis.south >= cb.south &&
        vis.north <= cb.north &&
        vis.west >= cb.west &&
        vis.east <= cb.east;
  }

  void _rebuild(LatLngBounds vis, Size size, double zoom, VectorLodTier tier) {
    const bufferFrac = 0.85;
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
    final double minDiagSkip = zoom < 15.0 ? 1.4 : (zoom < 17.0 ? 0.6 : 0.0);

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
    final cullTiny = minDiagSkip > 0.0;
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
      if (cullTiny) {
        final pxW = (bx1 - bx0) * scale360;
        final pxH = (by1 - by0) * scale360;
        if (pxW < minDiagSkip && pxH < minDiagSkip) continue;
      }

      final styleIdx = id < styleIds.length ? styleIds[id] : 0;
      final style =
          styleIdx < styles.length ? styles[styleIdx] : styles.first;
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
            ..isAntiAlias = !lowPowerMode && candidateIds.length < 12000,
          path: e.value,
        ),
    ];

    final strokeBatches = <_MergedStrokeBatch>[
      for (final e in strokePaths.entries)
        () {
          final st = e.key < styles.length ? styles[e.key] : styles.first;
          return _MergedStrokeBatch(
            paint: Paint()
              ..color = _withAlpha(st.argb, opacity)
              ..strokeWidth = st.strokeWidth
              ..strokeJoin = StrokeJoin.miter
              ..strokeCap = StrokeCap.round
              ..style = PaintingStyle.stroke
              ..isAntiAlias = !lowPowerMode && candidateIds.length < 12000,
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
    final recCanvas = Canvas(recorder, Offset.zero & size);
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
      final purePan = zoom == cache.cacheZoom &&
          camera.rotation == cache.cacheRotation;
      final worldSize = 256.0 * math.pow(2.0, zoom).toDouble();
      final ref = camera.latLngToScreenPoint(camera.center);
      final cMercY = _mercatorYNorm(camera.center.latitude);
      final s = purePan ? 1.0 : math.pow(2.0, zoom - cache.cacheZoom).toDouble();
      final tx = ref.x -
          s * cache.cacheRefX +
          (cache.cacheCenter.longitude - camera.center.longitude) *
              (worldSize / 360.0);
      final ty = ref.y -
          s * cache.cacheRefY +
          (cache.cacheCenterMercYNorm - cMercY) * worldSize;

      canvas.save();
      if (tx != 0.0 || ty != 0.0) canvas.translate(tx, ty);
      if (cache.picture != null && (purePan || (zoom - cache.cacheZoom).abs() <= 1.8)) {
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
      final ids = dataset.labelIndex.query(
        vis.west,
        vis.south,
        vis.east,
        vis.north,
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
            sx < -40 ||
            sx > size.width + 40 ||
            sy < -20 ||
            sy > size.height + 20) {
          continue;
        }
        final argb =
            id < dataset.labelColors.length ? dataset.labelColors[id] : 0xFFFFFFFF;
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
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(3)),
          _labelBgPaint,
        );
        tp.paint(canvas, Offset(rect.left + 2.5, rect.top + 1.5));
        if (++drawn >= _maxLabelsPerFrame) break;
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

// ---------------------------------------------------------------------------
// Fast Local CAD Preview Painter (used inside 2-Point Georeferencing Tool)
// ---------------------------------------------------------------------------

class CompactLocalPreviewPainter extends CustomPainter {
  CompactLocalPreviewPainter({
    required this.dataset,
    this.highlightSource,
    this.controlPoints = const [],
  });

  final CompactVectorDataset dataset;
  final Offset? highlightSource;
  final List<Offset> controlPoints;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = dataset.localBounds;
    final w = math.max(bounds.width, 1e-6);
    final h = math.max(bounds.height, 1e-6);
    final scale = math.min(size.width / w, size.height / h);
    final ox = (size.width - w * scale) * 0.5;
    final oy = (size.height - h * scale) * 0.5;

    Offset toCanvas(double x, double y) => Offset(
          ox + (x - bounds.left) * scale,
          oy + (bounds.bottom - y) * scale,
        );

    final tier = dataset.lod1.vertexCount > 6000 ? dataset.lod2 : dataset.lod0;
    final verts = tier.vertices;
    final starts = tier.lineStarts;
    final styleIds = dataset.styleIds;
    final styles = dataset.styles;
    final paths = <int, ui.Path>{};

    for (var i = 0; i < tier.lineCount; i++) {
      final s = starts[i];
      final e = starts[i + 1];
      if (e - s < 2) continue;
      final si = i < styleIds.length ? styleIds[i] : 0;
      final p = paths.putIfAbsent(si, () => ui.Path());
      final p0 = toCanvas(verts[s * 2], verts[s * 2 + 1]);
      p.moveTo(p0.dx, p0.dy);
      for (var v = s + 1; v < e; v++) {
        final pv = toCanvas(verts[v * 2], verts[v * 2 + 1]);
        p.lineTo(pv.dx, pv.dy);
      }
    }

    for (final e in paths.entries) {
      final st = e.key < styles.length ? styles[e.key] : styles.first;
      canvas.drawPath(
        e.value,
        Paint()
          ..color = Color(st.argb)
          ..strokeWidth = 1.1
          ..style = PaintingStyle.stroke,
      );
    }

    // Highlight snapped corner
    if (highlightSource != null) {
      final sp = toCanvas(highlightSource!.dx, highlightSource!.dy);
      canvas.drawCircle(
        sp,
        7,
        Paint()
          ..color = const Color(0xFFFFD600)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }

    // Draw numbered control points
    for (var i = 0; i < controlPoints.length; i++) {
      final cp = toCanvas(controlPoints[i].dx, controlPoints[i].dy);
      canvas.drawCircle(cp, 8, Paint()..color = const Color(0xFF00E5FF));
      canvas.drawCircle(
        cp,
        8,
        Paint()
          ..color = Colors.black
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
      final tp = TextPainter(
        text: TextSpan(
          text: '${i + 1}',
          style: const TextStyle(
            color: Colors.black,
            fontSize: 9.5,
            fontWeight: FontWeight.w900,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(cp.dx - tp.width / 2, cp.dy - tp.height / 2));
    }
  }

  @override
  bool shouldRepaint(covariant CompactLocalPreviewPainter old) =>
      !identical(old.dataset, dataset) ||
      old.highlightSource != highlightSource ||
      old.controlPoints.length != controlPoints.length;
}
