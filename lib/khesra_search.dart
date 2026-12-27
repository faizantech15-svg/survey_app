import 'dart:math' as math;
import 'dart:ui';

import 'package:latlong2/latlong.dart';

import 'map_page.dart';
import 'vector_glyph_ocr.dart';

/// Represents a Khesra / Plot label extracted from an imported CAD (DXF) layer,
/// tagged with its auto-detected Mauza zone so repeated Khesra numbers across
/// 5+ Mauzas in the same CAD drawing never get confused.
class KhesraMatch {
  const KhesraMatch({
    required this.rawText,
    required this.normalizedDigits,
    required this.mauzaIndex,
    required this.mauzaLabel,
    required this.layerName,
    required this.latLng,
    this.distanceMeters,
  });

  final String rawText;
  final String normalizedDigits;
  final int mauzaIndex;
  final String mauzaLabel;
  final String layerName;
  final LatLng latLng;
  final double? distanceMeters;
}

class KhesraSearchEngine {
  KhesraSearchEngine._();

  static const Map<String, String> _devanagariDigits = <String, String>{
    '०': '0',
    '१': '1',
    '२': '2',
    '३': '3',
    '४': '4',
    '५': '5',
    '६': '6',
    '७': '7',
    '८': '8',
    '९': '9',
  };

  /// Converts Devanagari numerals (१२५/४) into ASCII digits (125/4)
  /// so surveyors can search in either Hindi or English digits.
  static String normalizeKhesraText(String input) {
    var out = input.trim();
    if (out.isEmpty) return '';
    _devanagariDigits.forEach((hi, en) {
      out = out.replaceAll(hi, en);
    });
    out = out.replaceFirst(
      RegExp(
        r'^(?:khesra|khasra|plot|kh|खेसरा|खसरा|खे\.?)\s*[:\-\.]?\s*',
        caseSensitive: false,
      ),
      '',
    );
    return out.trim();
  }

  /// Extracts numeric core (e.g., "125" or "125/2") if the text looks like a plot number.
  static String extractPlotNumber(String input) {
    final norm = normalizeKhesraText(input);
    final match = RegExp(r'\b(\d{1,5}(?:[/\-]\d{1,4})?)\b').firstMatch(norm);
    return match?.group(1) ?? '';
  }

  /// Converts an unreferenced/preview DXF source coordinate to approximate LatLng
  /// using the layer's active control pairs or preview center.
  static LatLng? _previewDxfToLatLng(MapLayer layer, Offset pt) {
    final activePairs =
        layer.dxfControlPairs.where((p) => p.active).toList(growable: false);
    if (activePairs.length >= 2) {
      final p0 = activePairs[0];
      final p1 = activePairs[1];
      final sdx = p1.source.dx - p0.source.dx;
      final sdy = p1.source.dy - p0.source.dy;
      final sLen2 = sdx * sdx + sdy * sdy;
      if (sLen2 > 1e-12) {
        final tdx = p1.target.longitude - p0.target.longitude;
        final tdy = p1.target.latitude - p0.target.latitude;
        final vx = pt.dx - p0.source.dx;
        final vy = pt.dy - p0.source.dy;
        final a = (sdx * tdx + sdy * tdy) / sLen2;
        final b = (sdx * tdy - sdy * tdx) / sLen2;
        final lon = p0.target.longitude + a * vx - b * vy;
        final lat = p0.target.latitude + b * vx + a * vy;
        if (lat.abs() <= 90 && lon.abs() <= 180) return LatLng(lat, lon);
      }
    }
    final center = layer.dxfPreviewCenter;
    if (center != null) {
      const metersPerDegLat = 111320.0;
      final cosLat = math.cos(center.latitude * math.pi / 180.0).abs();
      final metersPerDegLon = metersPerDegLat * (cosLat < 0.1 ? 0.1 : cosLat);
      final scale = layer.dxfPreviewMetersPerUnit;
      final dLat = ((pt.dy - layer.dxfSourceCenter.dy) * scale) / metersPerDegLat;
      final dLon = ((pt.dx - layer.dxfSourceCenter.dx) * scale) / metersPerDegLon;
      final lat = center.latitude + dLat;
      final lon = center.longitude + dLon;
      if (lat.abs() <= 90 && lon.abs() <= 180) return LatLng(lat, lon);
    }
    if (pt.dy.abs() <= 90 && pt.dx.abs() <= 180 && (pt.dx != 0 || pt.dy != 0)) {
      return LatLng(pt.dy, pt.dx);
    }
    return null;
  }

  /// Automatically separates a multi-Mauza CAD file (e.g. 5 Mauzas in one DXF)
  /// into distinct spatial Mauza clusters based on coordinate gaps & headers.
  static List<KhesraMatch> indexAllKhesras(
    List<MapLayer> layers, {
    LatLng? currentGps,
  }) {
    final rawItems = <({
      MapLayer layer,
      String text,
      String plotNum,
      LatLng latLng,
    })>[];

    final mauzaHeaders = <({
      MapLayer layer,
      LatLng latLng,
      String title,
    })>[];

    final mauzaHeaderRe = RegExp(
      r'(?:मौजा|मौज़ा|mauza|village|ग्राम)\s*[:\-]?\s*\S+',
      caseSensitive: false,
    );

    for (final layer in layers) {
      if (!layer.visible) continue;

      final cds = layer.compactDataset;
      if (cds != null && cds.labelTexts.isEmpty && cds.lod0.lineCount > 0) {
        final glyphHits = VectorGlyphOcr.extractFromCompactDataset(
          cds,
          localToLatLng: (pt) => _previewDxfToLatLng(layer, pt),
        );
        for (final gh in glyphHits) {
          rawItems.add((
            layer: layer,
            text: gh.digits,
            plotNum: gh.digits,
            latLng: gh.latLng,
          ));
        }
      } else if (cds != null && cds.labelTexts.isNotEmpty) {
        final count = cds.labelTexts.length;
        for (var idx = 0; idx < count; idx++) {
          final clean = cds.labelTexts[idx].trim();
          if (clean.isEmpty) continue;
          final cIdx = idx * 2;
          if (cIdx + 1 >= cds.labelCoords.length) break;
          final x = cds.labelCoords[cIdx];
          final y = cds.labelCoords[cIdx + 1];
          final LatLng? ll = !cds.isLocal
              ? ((y.abs() <= 90 && x.abs() <= 180) ? LatLng(y, x) : null)
              : _previewDxfToLatLng(layer, Offset(x, y));
          if (ll == null) continue;
          if (mauzaHeaderRe.hasMatch(clean)) {
            mauzaHeaders.add((layer: layer, latLng: ll, title: clean));
            continue;
          }
          final plotNum = extractPlotNumber(clean);
          if (plotNum.isEmpty) continue;
          rawItems.add((
            layer: layer,
            text: clean,
            plotNum: plotNum,
            latLng: ll,
          ));
        }
      } else if (layer.textLabels.isNotEmpty) {
        for (final lbl in layer.textLabels) {
          final clean = lbl.text.trim();
          if (clean.isEmpty) continue;
          if (mauzaHeaderRe.hasMatch(clean)) {
            mauzaHeaders.add((layer: layer, latLng: lbl.point, title: clean));
            continue;
          }
          final plotNum = extractPlotNumber(clean);
          if (plotNum.isEmpty) continue;
          rawItems.add((
            layer: layer,
            text: clean,
            plotNum: plotNum,
            latLng: lbl.point,
          ));
        }
      } else if (layer.dxfSourceTexts.isNotEmpty) {
        for (final t in layer.dxfSourceTexts) {
          final clean = t.text.trim();
          if (clean.isEmpty) continue;
          final ll = _previewDxfToLatLng(layer, t.position);
          if (ll == null) continue;
          if (mauzaHeaderRe.hasMatch(clean)) {
            mauzaHeaders.add((layer: layer, latLng: ll, title: clean));
            continue;
          }
          final plotNum = extractPlotNumber(clean);
          if (plotNum.isEmpty) continue;
          rawItems.add((
            layer: layer,
            text: clean,
            plotNum: plotNum,
            latLng: ll,
          ));
        }
      }
    }

    if (rawItems.isEmpty) return const <KhesraMatch>[];

    // Spatial clustering by Lat/Lng proximity (~500m separation between Mauzas)
    // so 5 separate Mauza sheets in a single DXF file get distinct Mauza IDs.
    final clusterIds = List<int>.filled(rawItems.length, -1);
    var nextCluster = 0;
    const thresholdDeg = 0.0045;

    for (var i = 0; i < rawItems.length; i++) {
      if (clusterIds[i] != -1) continue;
      final cid = nextCluster++;
      clusterIds[i] = cid;
      final queue = <int>[i];
      while (queue.isNotEmpty) {
        final curr = queue.removeLast();
        final p1 = rawItems[curr].latLng;
        for (var j = 0; j < rawItems.length; j++) {
          if (clusterIds[j] != -1) continue;
          if (rawItems[j].layer != rawItems[curr].layer) continue;
          final p2 = rawItems[j].latLng;
          if ((p1.latitude - p2.latitude).abs() <= thresholdDeg &&
              (p1.longitude - p2.longitude).abs() <= thresholdDeg) {
            clusterIds[j] = cid;
            queue.add(j);
          }
        }
      }
    }

    // Assign human-readable Mauza label to each cluster
    final clusterNames = <int, String>{};
    for (var cid = 0; cid < nextCluster; cid++) {
      String? headerMatch;
      var bestDist = double.infinity;
      for (var i = 0; i < rawItems.length; i++) {
        if (clusterIds[i] != cid) continue;
        final item = rawItems[i];
        for (final h in mauzaHeaders) {
          if (h.layer != item.layer) continue;
          final d = _haversineMeters(h.latLng, item.latLng);
          if (d < bestDist) {
            bestDist = d;
            headerMatch = h.title;
          }
        }
      }
      clusterNames[cid] = headerMatch ?? 'मौज़ा ${cid + 1}';
    }

    final results = <KhesraMatch>[];
    for (var i = 0; i < rawItems.length; i++) {
      final item = rawItems[i];
      final cid = clusterIds[i];
      final distM = currentGps != null
          ? _haversineMeters(currentGps, item.latLng)
          : null;
      results.add(KhesraMatch(
        rawText: item.text,
        normalizedDigits: item.plotNum,
        mauzaIndex: cid,
        mauzaLabel: clusterNames[cid] ?? 'मौज़ा ${cid + 1}',
        layerName: item.layer.name,
        latLng: item.latLng,
        distanceMeters: distM,
      ));
    }
    return results;
  }

  /// Searches Khesra numbers (accepting both १२५ and 125), optionally filtered by Mauza,
  /// and ranks exact matches + nearest GPS Mauza first.
  static List<KhesraMatch> searchKhesra(
    List<KhesraMatch> allKhesras,
    String query, {
    int? mauzaFilter,
  }) {
    final normQuery = normalizeKhesraText(query).toLowerCase();
    if (normQuery.isEmpty) return const <KhesraMatch>[];

    final matches = allKhesras.where((k) {
      if (mauzaFilter != null && k.mauzaIndex != mauzaFilter) return false;
      final d = k.normalizedDigits.toLowerCase();
      final r = k.rawText.toLowerCase();
      return d == normQuery ||
          d.startsWith('$normQuery/') ||
          d.startsWith('$normQuery-') ||
          d.contains(normQuery) ||
          r.contains(normQuery);
    }).toList();

    matches.sort((a, b) {
      final aExact = a.normalizedDigits == normQuery ? 0 : 1;
      final bExact = b.normalizedDigits == normQuery ? 0 : 1;
      if (aExact != bExact) return aExact.compareTo(bExact);
      final da = a.distanceMeters ?? double.infinity;
      final db = b.distanceMeters ?? double.infinity;
      return da.compareTo(db);
    });

    return matches;
  }

  static double _haversineMeters(LatLng a, LatLng b) {
    const r = 6371000.0;
    final dLat = (b.latitude - a.latitude) * math.pi / 180.0;
    final dLon = (b.longitude - a.longitude) * math.pi / 180.0;
    final lat1 = a.latitude * math.pi / 180.0;
    final lat2 = b.latitude * math.pi / 180.0;
    final h = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1) *
            math.cos(lat2) *
            math.sin(dLon / 2) *
            math.sin(dLon / 2);
    return 2 * r * math.atan2(math.sqrt(h), math.sqrt(1 - h));
  }
}
