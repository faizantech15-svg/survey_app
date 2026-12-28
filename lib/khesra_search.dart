import 'dart:math' as math;
import 'dart:ui';

import 'package:latlong2/latlong.dart';

import 'hybrid_khesra_ocr.dart';
import 'map_page.dart';
import 'vector_glyph_ocr.dart';

/// Represents a Khesra / Plot label extracted from an imported CAD (DXF),
/// GeoJSON/KML, PDF, Raster Image, or MBTiles layer, tagged with its Mauza zone.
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

typedef _RawKhesraItem = ({
  MapLayer layer,
  String text,
  String plotNum,
  LatLng latLng,
  double confidence,
});

typedef _MauzaHeader = ({
  MapLayer layer,
  LatLng latLng,
  String title,
});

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

  static final RegExp _mauzaHeaderRe = RegExp(
    r'(?:मौजा|मौज़ा|mauza|village|ग्राम)\s*[:\-]?\s*\S+',
    caseSensitive: false,
  );

  // Common KrutiDev-010 / Chanakya -> Unicode Devanagari multi-char tokens.
  static const List<(String, String)> _krutiTokens = <(String, String)>[
    ('ekSt+k', 'मौज़ा'),
    ('ekStk', 'मौजा'),
    ('[ksljk', 'खेसरा'),
    ('[kljk', 'खसरा'),
    ('[ks-', 'खे.'),
    ('xzke', 'ग्राम'),
    ('IykWV', 'प्लॉट'),
    ('IykV', 'प्लाट'),
    ('la[;k', 'संख्या'),
    ('la-', 'सं.'),
    ('uEcj', 'नंबर'),
    ('ua-', 'नं.'),
    ('jk-la-', 'रा.सं.'),
    ('Fkkuk', 'थाना'),
    ('vkjkth', 'आराजी'),
    ('rglhy', 'तहसील'),
    ('ftyk', 'जिला'),
  ];

  static const Map<String, String> _krutiChars = <String, String>{
    'k': 'ा',
    'h': 'ी',
    'q': 'ु',
    'w': 'ू',
    's': 'े',
    'S': 'ै',
    'a': 'ं',
    'W': 'ँ',
    '~': '्',
    'Z': 'र्',
    'd': 'क',
    '[': 'ख',
    'x': 'ग',
    '?': 'घ',
    'p': 'च',
    'N': 'छ',
    't': 'ज',
    '>': 'झ',
    'V': 'ट',
    'B': 'ठ',
    'M': 'ड',
    '<': 'ढ',
    '.': 'ण',
    'r': 'त',
    'F': 'थ',
    'n': 'द',
    '/': 'ध',
    'u': 'न',
    'i': 'प',
    'Q': 'फ',
    'c': 'ब',
    'H': 'भ',
    'e': 'म',
    ';': 'य',
    'j': 'र',
    'y': 'ल',
    'o': 'व',
    "'": 'श',
    '"': 'ष',
    'l': 'स',
    'g': 'ह',
    'K': 'ज्ञ',
    'A': '।',
  };

  /// Decodes legacy KrutiDev-010 / Chanakya CAD strings into Unicode Devanagari
  /// while leaving pure Unicode Devanagari and English numbers untouched.
  static String decodeLegacyHindiFont(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return '';
    // Already Unicode Devanagari or purely digits/punctuation.
    if (RegExp(r'[\u0900-\u097F]').hasMatch(trimmed)) return trimmed;
    if (RegExp(r'^[\d\s/\-\.]+$').hasMatch(trimmed)) return trimmed;

    var out = trimmed;
    var hasKrutiSignature = false;
    for (final (k, v) in _krutiTokens) {
      if (out.contains(k)) {
        out = out.replaceAll(k, v);
        hasKrutiSignature = true;
      }
    }
    if (!hasKrutiSignature) {
      // Detect KrutiDev glyph markers such as '[' + consonant, 'f' matra before letter,
      // or trailing 'k'/'s'/'S' vowel marks alongside lowercase ASCII letters.
      hasKrutiSignature = RegExp(r'(?:^|\s)\[?[a-zA-Z]{2,}[ksShqwa~]').hasMatch(out) &&
          !RegExp(
            r'\b(?:khesra|khasra|plot|mauza|village|road|canal|river|pond|school)\b',
            caseSensitive: false,
          ).hasMatch(out);
    }
    if (!hasKrutiSignature) return trimmed;

    // Handle pre-positioned short-i matra 'f' + consonant -> consonant + 'ि'.
    out = out.replaceAllMapped(RegExp(r'f([A-Za-z\[\]\?\.])'), (m) {
      final base = _krutiChars[m.group(1)!] ?? m.group(1)!;
      return '$baseि';
    });

    final sb = StringBuffer();
    for (var i = 0; i < out.length; i++) {
      final ch = out[i];
      final code = ch.codeUnitAt(0);
      if ((code >= 0x0900 && code <= 0x097F) ||
          (code >= 48 && code <= 57) ||
          ch == ' ') {
        sb.write(ch);
      } else {
        sb.write(_krutiChars[ch] ?? ch);
      }
    }
    return sb.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// Converts Devanagari numerals (१२५/४) and KrutiDev/Chanakya labels
  /// into normalized ASCII digits (125/4) for search matching.
  static String normalizeKhesraText(String input) {
    var out = decodeLegacyHindiFont(input);
    if (out.isEmpty) return '';
    _devanagariDigits.forEach((hi, en) {
      out = out.replaceAll(hi, en);
    });
    out = out.replaceFirst(
      RegExp(
        r'^(?:khesra|khasra|plot|kh|खेसरा|खसरा|खे\.?|प्लॉट|प्लाट|सं\.?)\s*[:\-\.]?\s*',
        caseSensitive: false,
      ),
      '',
    );
    return out.trim();
  }

  /// Extracts numeric core (1 to 6 digits, e.g., "125", "1288", "125/2").
  static String extractPlotNumber(String input) {
    final norm = normalizeKhesraText(input);
    final match = RegExp(r'\b(\d{1,6}(?:[/\-]\d{1,4})?)\b').firstMatch(norm);
    return match?.group(1) ?? '';
  }

  static double? _estimateMetersPerLocalUnit(MapLayer layer) {
    final activePairs =
        layer.dxfControlPairs.where((p) => p.active).toList(growable: false);
    if (activePairs.length >= 2) {
      final p0 = activePairs[0];
      final p1 = activePairs[1];
      final sdx = p1.source.dx - p0.source.dx;
      final sdy = p1.source.dy - p0.source.dy;
      final srcDist = math.sqrt(sdx * sdx + sdy * sdy);
      if (srcDist > 1e-6) {
        final geoDist = _haversineMeters(p0.target, p1.target);
        if (geoDist.isFinite && geoDist > 1e-3) {
          return geoDist / srcDist;
        }
      }
    }
    final previewScale = layer.dxfPreviewMetersPerUnit;
    if (previewScale > 0 && (previewScale - 1.0).abs() > 1e-6) {
      return previewScale;
    }
    return null;
  }

  static LatLng? _previewDxfToLatLng(
    MapLayer layer,
    Offset pt, {
    bool allowRawGeoFallback = false,
  }) {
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
    if (allowRawGeoFallback &&
        pt.dy.abs() <= 90 &&
        pt.dx.abs() <= 180 &&
        (pt.dx != 0 || pt.dy != 0)) {
      return LatLng(pt.dy, pt.dx);
    }
    return null;
  }

  /// Engine 1: Direct CAD Text (TEXT / MTEXT / ATTRIB / MapTextLabel) + KrutiDev decoding.
  static void _collectExplicitTextItems(
    MapLayer layer,
    List<_RawKhesraItem> rawItems,
    List<_MauzaHeader> mauzaHeaders,
  ) {
    final cds = layer.compactDataset;
    if (cds != null && cds.labelTexts.isNotEmpty) {
      final count = cds.labelTexts.length;
      for (var idx = 0; idx < count; idx++) {
        final clean = decodeLegacyHindiFont(cds.labelTexts[idx]);
        if (clean.isEmpty) continue;
        final cIdx = idx * 2;
        if (cIdx + 1 >= cds.labelCoords.length) break;
        final x = cds.labelCoords[cIdx];
        final y = cds.labelCoords[cIdx + 1];
        final LatLng? ll = !cds.isLocal
            ? ((y.abs() <= 90 && x.abs() <= 180) ? LatLng(y, x) : null)
            : _previewDxfToLatLng(layer, Offset(x, y));
        if (ll == null) continue;
        if (_mauzaHeaderRe.hasMatch(clean)) {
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
          confidence: 1.0,
        ));
      }
    }

    if (layer.textLabels.isNotEmpty) {
      for (final lbl in layer.textLabels) {
        final clean = decodeLegacyHindiFont(lbl.text);
        if (clean.isEmpty) continue;
        if (_mauzaHeaderRe.hasMatch(clean)) {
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
          confidence: 1.0,
        ));
      }
    }

    if (layer.dxfSourceTexts.isNotEmpty) {
      final allowRaw = cds != null && !cds.isLocal;
      for (final t in layer.dxfSourceTexts) {
        final clean = decodeLegacyHindiFont(t.text);
        if (clean.isEmpty) continue;
        final ll = _previewDxfToLatLng(
          layer,
          t.position,
          allowRawGeoFallback: allowRaw,
        );
        if (ll == null) continue;
        if (_mauzaHeaderRe.hasMatch(clean)) {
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
          confidence: 1.0,
        ));
      }
    }
  }

  static List<_RawKhesraItem> _deduplicateRawItems(
    List<_RawKhesraItem> items, {
    double radiusMeters = 6.0,
  }) {
    if (items.length <= 1) return items;
    const cellDeg = 0.0001; // ~11 m
    final grid = <int, List<int>>{};
    final kept = <_RawKhesraItem>[];

    for (final item in items) {
      final gx = (item.latLng.longitude / cellDeg).floor();
      final gy = (item.latLng.latitude / cellDeg).floor();
      int? dupIdx;
      for (var dx = -1; dx <= 1 && dupIdx == null; dx++) {
        for (var dy = -1; dy <= 1 && dupIdx == null; dy++) {
          final bucket = grid[Object.hash(gx + dx, gy + dy)];
          if (bucket == null) continue;
          for (final kIdx in bucket) {
            final existing = kept[kIdx];
            if (existing.layer == item.layer &&
                existing.plotNum == item.plotNum &&
                _haversineMeters(existing.latLng, item.latLng) <=
                    radiusMeters) {
              dupIdx = kIdx;
              break;
            }
          }
        }
      }
      if (dupIdx == null) {
        final newIdx = kept.length;
        kept.add(item);
        (grid[Object.hash(gx, gy)] ??= []).add(newIdx);
      } else if (item.confidence > kept[dupIdx].confidence) {
        kept[dupIdx] = item;
      }
    }
    return kept;
  }

  /// Universal 4-Engine Async Khesra Indexing across Vector CAD, PDF, Image & MBTiles.
  static Future<List<KhesraMatch>> indexAllKhesrasAsync(
    List<MapLayer> layers, {
    LatLng? currentGps,
  }) async {
    final rawItems = <_RawKhesraItem>[];
    final mauzaHeaders = <_MauzaHeader>[];

    for (final layer in layers) {
      if (!layer.visible) continue;

      // Engine 1: Direct CAD / MapTextLabel + KrutiDev-010/Chanakya decoding.
      _collectExplicitTextItems(layer, rawItems, mauzaHeaders);

      // Engine 2 + Engine 3: PCA Vector Glyph OCR + ML Kit Neural Verification.
      final cds = layer.compactDataset;
      if (cds != null && cds.lod0.lineCount > 0) {
        final mpu = cds.isLocal ? _estimateMetersPerLocalUnit(layer) : null;
        final localHits = await VectorGlyphOcr.extractLocalHitsAsync(
          cds,
          metersPerLocalUnit: mpu,
        );
        final verifiedHits = await HybridKhesraOcr.verifyLowConfidenceClusters(
          cds,
          localHits,
          metersPerLocalUnit: mpu,
        );
        final glyphHits = VectorGlyphOcr.mapLocalHitsToResults(
          cds,
          verifiedHits,
          localToLatLng: (pt) => _previewDxfToLatLng(layer, pt),
        );
        for (final gh in glyphHits) {
          rawItems.add((
            layer: layer,
            text: gh.rawDigits ?? gh.digits,
            plotNum: gh.digits,
            latLng: gh.latLng,
            confidence: gh.confidence,
          ));
        }
      }

      // Engine 4: Multi-Zoom Pyramid OCR for PDF, Raster Images & MBTiles.
      if (layer.kind == LayerKind.image || layer.kind == LayerKind.tiles) {
        final hybridHits =
            await HybridKhesraOcr.extractFromImageOrTileLayer(layer);
        for (final hh in hybridHits) {
          rawItems.add((
            layer: layer,
            text: hh.rawText,
            plotNum: hh.normalizedDigits,
            latLng: hh.latLng,
            confidence: hh.confidence,
          ));
        }
      }
    }

    final deduped = _deduplicateRawItems(rawItems, radiusMeters: 6.0);
    return _buildClusteredMatches(
      deduped,
      mauzaHeaders,
      currentGps: currentGps,
    );
  }

  /// Synchronous fallback (Engines 1 + 2).
  static List<KhesraMatch> indexAllKhesras(
    List<MapLayer> layers, {
    LatLng? currentGps,
  }) {
    final rawItems = <_RawKhesraItem>[];
    final mauzaHeaders = <_MauzaHeader>[];

    for (final layer in layers) {
      if (!layer.visible) continue;
      _collectExplicitTextItems(layer, rawItems, mauzaHeaders);

      final cds = layer.compactDataset;
      if (cds != null && cds.lod0.lineCount > 0) {
        final mpu = cds.isLocal ? _estimateMetersPerLocalUnit(layer) : null;
        final glyphHits = VectorGlyphOcr.extractFromCompactDataset(
          cds,
          localToLatLng: (pt) => _previewDxfToLatLng(layer, pt),
          metersPerLocalUnit: mpu,
        );
        for (final gh in glyphHits) {
          rawItems.add((
            layer: layer,
            text: gh.rawDigits ?? gh.digits,
            plotNum: gh.digits,
            latLng: gh.latLng,
            confidence: gh.confidence,
          ));
        }
      }
    }

    final deduped = _deduplicateRawItems(rawItems, radiusMeters: 6.0);
    return _buildClusteredMatches(
      deduped,
      mauzaHeaders,
      currentGps: currentGps,
    );
  }

  static List<KhesraMatch> _buildClusteredMatches(
    List<_RawKhesraItem> rawItems,
    List<_MauzaHeader> mauzaHeaders, {
    LatLng? currentGps,
  }) {
    if (rawItems.isEmpty) return const <KhesraMatch>[];

    final byLayer = <MapLayer, List<int>>{};
    for (var i = 0; i < rawItems.length; i++) {
      (byLayer[rawItems[i].layer] ??= []).add(i);
    }

    final clusterIds = List<int>.filled(rawItems.length, -1);
    var nextCluster = 0;

    for (final entry in byLayer.entries) {
      final layer = entry.key;
      final indices = entry.value;
      final layerHeaders = [
        for (final h in mauzaHeaders)
          if (h.layer == layer) h,
      ];
      final localCids = _clusterLayerPoints(
        [for (final idx in indices) rawItems[idx].latLng],
        layerHeaders,
      );
      var maxLocal = -1;
      for (var k = 0; k < indices.length; k++) {
        final cid = localCids[k];
        if (cid > maxLocal) maxLocal = cid;
        clusterIds[indices[k]] = nextCluster + cid;
      }
      nextCluster += maxLocal + 1;
    }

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
          if (d < bestDist && d < 2000.0) {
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
      final distM =
          currentGps != null ? _haversineMeters(currentGps, item.latLng) : null;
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

  static List<int> _clusterLayerPoints(
    List<LatLng> points,
    List<_MauzaHeader> headers,
  ) {
    final n = points.length;
    if (n == 0) return const [];
    if (n == 1) return const [0];

    var sumLat = 0.0;
    var sumLon = 0.0;
    for (final p in points) {
      sumLat += p.latitude;
      sumLon += p.longitude;
    }
    final refLat = sumLat / n;
    final refLon = sumLon / n;
    const mPerDegLat = 111320.0;
    final mPerDegLon =
        mPerDegLat * math.cos(refLat * math.pi / 180.0).abs().clamp(0.1, 1.0);

    final mx = List<double>.filled(n, 0.0);
    final my = List<double>.filled(n, 0.0);
    var minMx = double.infinity;
    var maxMx = double.negativeInfinity;
    var minMy = double.infinity;
    var maxMy = double.negativeInfinity;

    for (var i = 0; i < n; i++) {
      final x = (points[i].longitude - refLon) * mPerDegLon;
      final y = (points[i].latitude - refLat) * mPerDegLat;
      mx[i] = x;
      my[i] = y;
      if (x < minMx) minMx = x;
      if (x > maxMx) maxMx = x;
      if (y < minMy) minMy = y;
      if (y > maxMy) maxMy = y;
    }

    final dMed = _medianNearestNeighborM(mx, my);
    final minMajorSize = (n * 0.015).round().clamp(5, 25);

    final baseEps = (dMed * 4.2).clamp(160.0, 280.0);
    var bestLabels = _clusterWithMajorFilter(
      mx,
      my,
      eps: baseEps,
      minMajorSize: minMajorSize,
    );
    var majorCount = _countClusters(bestLabels);

    if (majorCount == 1 && headers.length >= 2) {
      final hMx = [
        for (final h in headers) (h.latLng.longitude - refLon) * mPerDegLon
      ];
      final hMy = [
        for (final h in headers) (h.latLng.latitude - refLat) * mPerDegLat
      ];
      final out = List<int>.filled(n, 0);
      for (var i = 0; i < n; i++) {
        var bestH = 0;
        var bestD2 = double.infinity;
        for (var h = 0; h < headers.length; h++) {
          final dx = mx[i] - hMx[h];
          final dy = my[i] - hMy[h];
          final d2 = dx * dx + dy * dy;
          if (d2 < bestD2) {
            bestD2 = d2;
            bestH = h;
          }
        }
        out[i] = bestH;
      }
      return _renumberDense(out);
    }

    final spanM = math.max(maxMx - minMx, maxMy - minMy);
    if (majorCount == 1 && n >= 80 && spanM > 1400.0) {
      for (final tryEps in [
        math.max(115.0, dMed * 3.0),
        math.max(95.0, dMed * 2.3),
      ]) {
        if (tryEps >= baseEps - 10.0) continue;
        final candidate = _clusterWithMajorFilter(
          mx,
          my,
          eps: tryEps,
          minMajorSize: math.max(12, minMajorSize),
        );
        final cnt = _countClusters(candidate);
        if (cnt >= 2 && cnt <= 16) {
          bestLabels = candidate;
          majorCount = cnt;
          break;
        }
      }
    }

    // For contiguous dense multi-Mauza CAD sheets (> 1500 plots), split along
    // low-density boundary valleys between sheet interiors.
    if (majorCount == 1 && n > 1500) {
      final valleySplit = _splitContiguousByDensityValleys(mx, my);
      if (valleySplit != null) {
        bestLabels = valleySplit;
      }
    }

    return bestLabels;
  }

  static List<int>? _splitContiguousByDensityValleys(
    List<double> mx,
    List<double> my,
  ) {
    final n = mx.length;
    for (final cellM in const [180.0, 140.0]) {
      final cellCounts = <int, int>{};
      final cellCoords = <int, (int, int)>{};
      final itemCells = List<int>.filled(n, 0);

      for (var i = 0; i < n; i++) {
        final gx = (mx[i] / cellM).floor();
        final gy = (my[i] / cellM).floor();
        final key = Object.hash(gx, gy);
        itemCells[i] = key;
        cellCounts[key] = (cellCounts[key] ?? 0) + 1;
        cellCoords[key] = (gx, gy);
      }

      final countsList = cellCounts.values.toList()..sort();
      if (countsList.length < 12) continue;
      final medCell = countsList[countsList.length ~/ 2];
      final coreMin = math.max(3, (medCell * 0.45).ceil());

      final coreCells = <int>{
        for (final e in cellCounts.entries)
          if (e.value >= coreMin) e.key,
      };
      if (coreCells.length < 6) continue;

      final cellCluster = <int, int>{};
      var nextCid = 0;
      final queue = <int>[];
      for (final startKey in coreCells) {
        if (cellCluster.containsKey(startKey)) continue;
        final cid = nextCid++;
        cellCluster[startKey] = cid;
        queue.add(startKey);
        while (queue.isNotEmpty) {
          final curr = queue.removeLast();
          final (gx, gy) = cellCoords[curr]!;
          for (var dx = -1; dx <= 1; dx++) {
            for (var dy = -1; dy <= 1; dy++) {
              final nb = Object.hash(gx + dx, gy + dy);
              if (!coreCells.contains(nb) || cellCluster.containsKey(nb)) {
                continue;
              }
              cellCluster[nb] = cid;
              queue.add(nb);
            }
          }
        }
      }

      if (nextCid < 2 || nextCid > 12) continue;

      // Measure cluster sizes and assign sparse boundary cells to nearest core.
      final clusterSizes = List<int>.filled(nextCid, 0);
      final sumX = List<double>.filled(nextCid, 0.0);
      final sumY = List<double>.filled(nextCid, 0.0);
      for (var i = 0; i < n; i++) {
        final cid = cellCluster[itemCells[i]];
        if (cid == null) continue;
        clusterSizes[cid]++;
        sumX[cid] += mx[i];
        sumY[cid] += my[i];
      }

      final minValid = math.max(40, n ~/ 25);
      final validCids = <int>[
        for (var c = 0; c < nextCid; c++)
          if (clusterSizes[c] >= minValid) c,
      ];
      if (validCids.length < 2) continue;

      final out = List<int>.filled(n, 0);
      for (var i = 0; i < n; i++) {
        final cid = cellCluster[itemCells[i]];
        if (cid != null && clusterSizes[cid] >= minValid) {
          out[i] = cid;
          continue;
        }
        var bestC = validCids.first;
        var bestD2 = double.infinity;
        for (final vc in validCids) {
          final cx = sumX[vc] / clusterSizes[vc];
          final cy = sumY[vc] / clusterSizes[vc];
          final dx = mx[i] - cx;
          final dy = my[i] - cy;
          final d2 = dx * dx + dy * dy;
          if (d2 < bestD2) {
            bestD2 = d2;
            bestC = vc;
          }
        }
        out[i] = bestC;
      }
      return _renumberDense(out);
    }
    return null;
  }

  static double _medianNearestNeighborM(List<double> mx, List<double> my) {
    final n = mx.length;
    if (n < 2) return 35.0;
    const cellM = 120.0;
    final grid = <int, List<int>>{};
    for (var i = 0; i < n; i++) {
      final gx = (mx[i] / cellM).floor();
      final gy = (my[i] / cellM).floor();
      (grid[Object.hash(gx, gy)] ??= []).add(i);
    }

    final step = math.max(1, n ~/ 1200);
    final nnDists = <double>[];
    for (var i = 0; i < n; i += step) {
      final gx = (mx[i] / cellM).floor();
      final gy = (my[i] / cellM).floor();
      var bestSq = double.infinity;
      for (var ring = 1; ring <= 2; ring++) {
        for (var dx = -ring; dx <= ring; dx++) {
          for (var dy = -ring; dy <= ring; dy++) {
            final bucket = grid[Object.hash(gx + dx, gy + dy)];
            if (bucket == null) continue;
            for (final j in bucket) {
              if (j == i) continue;
              final ex = mx[j] - mx[i];
              final ey = my[j] - my[i];
              final d2 = ex * ex + ey * ey;
              if (d2 < bestSq) bestSq = d2;
            }
          }
        }
        if (bestSq.isFinite) break;
      }
      if (bestSq.isFinite) nnDists.add(math.sqrt(bestSq));
    }

    if (nnDists.isEmpty) return 35.0;
    nnDists.sort();
    return nnDists[nnDists.length ~/ 2].clamp(10.0, 120.0);
  }

  static List<int> _clusterWithMajorFilter(
    List<double> mx,
    List<double> my, {
    required double eps,
    required int minMajorSize,
  }) {
    final n = mx.length;
    final raw = _connectedComponentsGrid(mx, my, eps);
    final counts = <int, int>{};
    for (final c in raw) {
      counts[c] = (counts[c] ?? 0) + 1;
    }

    final majorIds = <int>{
      for (final e in counts.entries)
        if (e.value >= minMajorSize) e.key,
    };
    if (majorIds.isEmpty) return _renumberDense(raw);

    final sumX = <int, double>{};
    final sumY = <int, double>{};
    for (var i = 0; i < n; i++) {
      final c = raw[i];
      if (!majorIds.contains(c)) continue;
      sumX[c] = (sumX[c] ?? 0.0) + mx[i];
      sumY[c] = (sumY[c] ?? 0.0) + my[i];
    }

    final majorList = majorIds.toList(growable: false);
    final merged = List<int>.from(raw);
    for (var i = 0; i < n; i++) {
      final c = raw[i];
      if (majorIds.contains(c)) continue;
      var bestCid = majorList.first;
      var bestD2 = double.infinity;
      for (final mc in majorList) {
        final cnt = counts[mc]!;
        final cx = sumX[mc]! / cnt;
        final cy = sumY[mc]! / cnt;
        final dx = mx[i] - cx;
        final dy = my[i] - cy;
        final d2 = dx * dx + dy * dy;
        if (d2 < bestD2) {
          bestD2 = d2;
          bestCid = mc;
        }
      }
      merged[i] = bestCid;
    }

    return _renumberDense(merged);
  }

  static List<int> _connectedComponentsGrid(
    List<double> mx,
    List<double> my,
    double eps,
  ) {
    final n = mx.length;
    final epsSq = eps * eps;
    final grid = <int, List<int>>{};
    for (var i = 0; i < n; i++) {
      final gx = (mx[i] / eps).floor();
      final gy = (my[i] / eps).floor();
      (grid[Object.hash(gx, gy)] ??= []).add(i);
    }

    final labels = List<int>.filled(n, -1);
    var nextCid = 0;
    final queue = <int>[];

    for (var i = 0; i < n; i++) {
      if (labels[i] != -1) continue;
      final cid = nextCid++;
      labels[i] = cid;
      queue.add(i);
      while (queue.isNotEmpty) {
        final curr = queue.removeLast();
        final gx = (mx[curr] / eps).floor();
        final gy = (my[curr] / eps).floor();
        for (var dx = -1; dx <= 1; dx++) {
          for (var dy = -1; dy <= 1; dy++) {
            final bucket = grid[Object.hash(gx + dx, gy + dy)];
            if (bucket == null) continue;
            for (final j in bucket) {
              if (labels[j] != -1) continue;
              final ex = mx[j] - mx[curr];
              final ey = my[j] - my[curr];
              if (ex * ex + ey * ey <= epsSq) {
                labels[j] = cid;
                queue.add(j);
              }
            }
          }
        }
      }
    }
    return labels;
  }

  static List<int> _renumberDense(List<int> labels) {
    final remap = <int, int>{};
    var next = 0;
    return [
      for (final c in labels) remap.putIfAbsent(c, () => next++),
    ];
  }

  static int _countClusters(List<int> labels) {
    final seen = <int>{};
    for (final c in labels) {
      seen.add(c);
    }
    return seen.length;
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
      final aExact = a.normalizedDigits.toLowerCase() == normQuery ? 0 : 1;
      final bExact = b.normalizedDigits.toLowerCase() == normQuery ? 0 : 1;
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