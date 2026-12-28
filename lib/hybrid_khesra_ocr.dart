import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';

import 'map_page.dart';
import 'vector_engine.dart';
import 'vector_glyph_ocr.dart';

class HybridOcrHit {
  const HybridOcrHit({
    required this.rawText,
    required this.normalizedDigits,
    required this.latLng,
    required this.confidence,
    this.votes = 1,
  });

  final String rawText;
  final String normalizedDigits;
  final LatLng latLng;
  final double confidence;
  final int votes;
}

class HybridKhesraOcr {
  HybridKhesraOcr._();

  static final Map<int, List<HybridOcrHit>> _layerCache =
      <int, List<HybridOcrHit>>{};
  static final Expando<List<VectorGlyphLocalHit>> _verifiedVectorCache =
      Expando<List<VectorGlyphLocalHit>>();

  static const Map<String, String> _devanagariToAscii = <String, String>{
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

  static final RegExp _plotTokenRe = RegExp(r'\d{1,6}(?:[/\-]\d{1,4})?');

  static String _normalizeDigits(String text) {
    var out = text.trim();
    _devanagariToAscii.forEach((hi, en) {
      out = out.replaceAll(hi, en);
    });
    return out;
  }

  static ({String raw, String norm})? _extractPlotFromMlText(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final normalized = _normalizeDigits(trimmed);
    final match = _plotTokenRe.firstMatch(normalized);
    if (match == null) return null;
    final norm = match.group(0)!;
    final devMatch =
        RegExp(r'[०-९]{1,6}(?:[/\-][०-९]{1,4})?').firstMatch(trimmed);
    return (raw: devMatch?.group(0) ?? norm, norm: norm);
  }

  /// Engine 3: Renders offscreen 320x240 high-contrast patches for ambiguous
  /// CAD vector clusters and verifies them using dual-script offline ML Kit.
  static Future<List<VectorGlyphLocalHit>> verifyLowConfidenceClusters(
    CompactVectorDataset ds,
    List<VectorGlyphLocalHit> hits, {
    double? metersPerLocalUnit,
    int maxPatches = 180,
  }) async {
    final cached = _verifiedVectorCache[ds];
    if (cached != null) return cached;
    if (hits.isEmpty || ds.lod0.lineCount == 0) return hits;

    final candidateIndices = <int>[];
    for (var i = 0; i < hits.length; i++) {
      final h = hits[i];
      final needsCheck = h.confidence < 0.78 ||
          (h.digits.length >= 3 && h.digits.length <= 5 && h.confidence < 0.85);
      if (needsCheck) candidateIndices.add(i);
    }
    if (candidateIndices.isEmpty) {
      _verifiedVectorCache[ds] = hits;
      return hits;
    }

    candidateIndices.sort(
      (a, b) => hits[a].confidence.compareTo(hits[b].confidence),
    );
    if (candidateIndices.length > maxPatches) {
      candidateIndices.length = maxPatches;
    }

    final updated = List<VectorGlyphLocalHit>.from(hits);
    final tmpDir = await getTemporaryDirectory();
    final patchFile = File(
      '${tmpDir.path}/mf_ocr_patch_${DateTime.now().microsecondsSinceEpoch}.png',
    );
    final devRecognizer =
        TextRecognizer(script: TextRecognitionScript.devanagiri);
    final latRecognizer = TextRecognizer(script: TextRecognitionScript.latin);

    try {
      for (final idx in candidateIndices) {
        final h = hits[idx];
        final pngBytes = await _renderClusterPatchPng(ds, h);
        if (pngBytes == null) continue;
        await patchFile.writeAsBytes(pngBytes, flush: true);

        final input = InputImage.fromFilePath(patchFile.path);
        final results = await Future.wait<RecognizedText>([
          devRecognizer.processImage(input),
          latRecognizer.processImage(input),
        ]);

        final candidate = _pickBestPatchCandidate(
          results[0],
          results[1],
          320.0,
          240.0,
          fallbackDigits: h.digits,
        );
        if (candidate != null && candidate.norm != h.digits) {
          updated[idx] = VectorGlyphLocalHit(
            digits: candidate.norm,
            rawDigits: candidate.raw,
            cx: h.cx,
            cy: h.cy,
            confidence: math.max(h.confidence, candidate.conf),
            angleRad: h.angleRad,
            minX: h.minX,
            minY: h.minY,
            maxX: h.maxX,
            maxY: h.maxY,
          );
        } else if (candidate != null && candidate.norm == h.digits) {
          updated[idx] = VectorGlyphLocalHit(
            digits: h.digits,
            rawDigits: candidate.raw,
            cx: h.cx,
            cy: h.cy,
            confidence: math.max(h.confidence, 0.90),
            angleRad: h.angleRad,
            minX: h.minX,
            minY: h.minY,
            maxX: h.maxX,
            maxY: h.maxY,
          );
        }
      }
    } catch (_) {
      // Keep vector OCR result if ML Kit native library is unavailable.
    } finally {
      await devRecognizer.close();
      await latRecognizer.close();
      try {
        if (await patchFile.exists()) await patchFile.delete();
      } catch (_) {}
    }

    _verifiedVectorCache[ds] = updated;
    return updated;
  }

  static Future<Uint8List?> _renderClusterPatchPng(
    CompactVectorDataset ds,
    VectorGlyphLocalHit h,
  ) async {
    const width = 320.0;
    const height = 240.0;
    final bw = math.max(1e-9, h.maxX - h.minX);
    final bh = math.max(1e-9, h.maxY - h.minY);
    final maxDim = math.max(bw, bh);
    final queryPad = maxDim * 0.55;

    final ids = ds.lineIndex.query(
      h.minX - queryPad,
      h.minY - queryPad,
      h.maxX + queryPad,
      h.maxY + queryPad,
    );
    if (ids.isEmpty) return null;

    final verts = ds.lod0.vertices;
    final starts = ds.lod0.lineStarts;
    final bounds = ds.lineBounds;

    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(
      rec,
      const ui.Rect.fromLTWH(0, 0, width, height),
    );
    canvas.drawRect(
      const ui.Rect.fromLTWH(0, 0, width, height),
      ui.Paint()..color = const ui.Color(0xFFFFFFFF),
    );

    final cosA = math.cos(-h.angleRad);
    final sinA = math.sin(-h.angleRad);
    final spanX = math.max(bw, bh * 0.8) + queryPad * 1.2;
    final spanY = math.max(bh, bw * 0.6) + queryPad * 1.2;
    final scale = math.min((width * 0.72) / spanX, (height * 0.68) / spanY);

    final strokePaint = ui.Paint()
      ..color = const ui.Color(0xFF000000)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 3.0
      ..strokeCap = ui.StrokeCap.round
      ..strokeJoin = ui.StrokeJoin.round;
    final fillPaint = ui.Paint()
      ..color = const ui.Color(0xFF000000)
      ..style = ui.PaintingStyle.fill;
    final fillPath = ui.Path()..fillType = ui.PathFillType.evenOdd;
    final strokePath = ui.Path();

    final maxBoundaryAllowed = maxDim * 2.6;
    var drawn = 0;
    var hasFilled = false;
    var hasStroked = false;
    for (final id in ids) {
      if (id < 0 || id + 1 >= starts.length) continue;
      final bo = id * 4;
      final lw = bounds[bo + 2] - bounds[bo];
      final lh = bounds[bo + 3] - bounds[bo + 1];
      if (lw > maxBoundaryAllowed || lh > maxBoundaryAllowed) continue;

      final s = starts[id];
      final e = starts[id + 1];
      if (e - s < 2) continue;

      final fx = verts[s * 2];
      final fy = verts[s * 2 + 1];
      final lx = verts[(e - 1) * 2];
      final ly = verts[(e - 1) * 2 + 1];
      final isClosed = (id < ds.closedFlags.length && ds.closedFlags[id] == 1) ||
          (e - s >= 6 && (fx - lx).abs() < maxDim * 0.08 && (fy - ly).abs() < maxDim * 0.08);
      final target = isClosed ? fillPath : strokePath;
      if (isClosed) {
        hasFilled = true;
      } else {
        hasStroked = true;
      }

      for (var v = s; v < e; v++) {
        final dx = verts[v * 2] - h.cx;
        final dy = verts[v * 2 + 1] - h.cy;
        final rx = dx * cosA - dy * sinA;
        final ry = dx * sinA + dy * cosA;
        final sx = width * 0.5 + rx * scale;
        final sy = height * 0.5 - ry * scale;
        if (v == s) {
          target.moveTo(sx, sy);
        } else {
          target.lineTo(sx, sy);
        }
      }
      if (isClosed) target.close();
      drawn++;
    }
    if (hasFilled) canvas.drawPath(fillPath, fillPaint);
    if (hasStroked) canvas.drawPath(strokePath, strokePaint);

    if (drawn == 0) {
      rec.endRecording().dispose();
      return null;
    }

    final pic = rec.endRecording();
    final img = await pic.toImage(width.toInt(), height.toInt());
    pic.dispose();
    try {
      final bd = await img.toByteData(format: ui.ImageByteFormat.png);
      return bd?.buffer.asUint8List();
    } finally {
      img.dispose();
    }
  }

  static ({String raw, String norm, double conf})? _pickBestPatchCandidate(
    RecognizedText dev,
    RecognizedText lat,
    double patchW,
    double patchH, {
    required String fallbackDigits,
  }) {
    final candidates = <({String raw, String norm, double score, double conf})>[];
    final cx = patchW * 0.5;
    final cy = patchH * 0.5;

    void collect(RecognizedText rec, {required bool isDev}) {
      for (final block in rec.blocks) {
        for (final line in block.lines) {
          final parsed = _extractPlotFromMlText(line.text);
          if (parsed == null) continue;
          final box = line.boundingBox;
          final dx = (box.center.dx - cx) / patchW;
          final dy = (box.center.dy - cy) / patchH;
          final distPenalty = math.sqrt(dx * dx + dy * dy);
          final lineConf = (line.confidence ?? 0.78).clamp(0.4, 0.99);
          final lenBonus = parsed.norm.length >= fallbackDigits.length ? 0.15 : 0.0;
          final scriptBonus = isDev ? 0.08 : 0.0;
          final score = lineConf + lenBonus + scriptBonus - distPenalty * 0.8;
          candidates.add((
            raw: parsed.raw,
            norm: parsed.norm,
            score: score,
            conf: lineConf,
          ));
        }
      }
    }

    collect(dev, isDev: true);
    collect(lat, isDev: false);
    if (candidates.isEmpty) return null;
    candidates.sort((a, b) => b.score.compareTo(a.score));
    final best = candidates.first;
    return (raw: best.raw, norm: best.norm, conf: best.conf);
  }

  /// Engine 4: Multi-Zoom Pyramid OCR for PDF, Raster Images & MBTiles layers.
  static Future<List<HybridOcrHit>> extractFromImageOrTileLayer(
    MapLayer layer,
  ) async {
    if (!layer.visible || layer.kind == LayerKind.vector) {
      return const <HybridOcrHit>[];
    }

    final cacheKey = Object.hash(
      layer.id,
      layer.kind,
      layer.sourcePath,
      layer.imageBounds?.south,
      layer.imageBounds?.west,
      layer.tiles?.maxZoom,
    );
    final cached = _layerCache[cacheKey];
    if (cached != null) return cached;

    final List<HybridOcrHit> rawHits;
    if (layer.kind == LayerKind.image) {
      rawHits = await _extractFromImageLayer(layer);
    } else {
      rawHits = await _extractFromMbtilesLayer(layer);
    }

    final merged = _deduplicateConsensus(rawHits, radiusMeters: 8.0);
    _layerCache[cacheKey] = merged;
    return merged;
  }

  static Future<List<HybridOcrHit>> _extractFromImageLayer(
    MapLayer layer,
  ) async {
    if (layer.sourcePath.isEmpty ||
        (layer.imageBounds == null &&
            (layer.imageTopLeft == null ||
                layer.imageBottomLeft == null ||
                layer.imageBottomRight == null))) {
      return const <HybridOcrHit>[];
    }

    final file = File(layer.sourcePath);
    if (!await file.exists()) return const <HybridOcrHit>[];

    ui.Image? fullImage;
    final hits = <HybridOcrHit>[];
    final tmpDir = await getTemporaryDirectory();
    final tileFile = File(
      '${tmpDir.path}/mf_pyr_${layer.id}_${DateTime.now().microsecondsSinceEpoch}.png',
    );
    final devRecognizer =
        TextRecognizer(script: TextRecognitionScript.devanagiri);
    final latRecognizer = TextRecognizer(script: TextRecognitionScript.latin);

    try {
      final bytes = await file.readAsBytes();
      if (layer.sourcePath.toLowerCase().endsWith('.pdf')) {
        await for (final page in Printing.raster(
          bytes,
          pages: const [0],
          dpi: 220,
        )) {
          fullImage = await page.toImage();
          break;
        }
      } else {
        final codec = await ui.instantiateImageCodec(bytes);
        final frame = await codec.getNextFrame();
        fullImage = frame.image;
        codec.dispose();
      }

      if (fullImage == null) return const <HybridOcrHit>[];
      final imgW = fullImage.width.toDouble();
      final imgH = fullImage.height.toDouble();

      final crops = <ui.Rect>[
        ui.Rect.fromLTWH(0, 0, imgW, imgH),
      ];
      const grid = 3;
      const overlap = 0.15;
      final cellW = imgW / grid;
      final cellH = imgH / grid;
      for (var r = 0; r < grid; r++) {
        for (var c = 0; c < grid; c++) {
          final left = math.max(0.0, (c - overlap) * cellW);
          final top = math.max(0.0, (r - overlap) * cellH);
          final right = math.min(imgW, (c + 1 + overlap) * cellW);
          final bottom = math.min(imgH, (r + 1 + overlap) * cellH);
          crops.add(ui.Rect.fromLTRB(left, top, right, bottom));
        }
      }

      for (final crop in crops) {
        final targetW = math.min(1280, math.max(640, crop.width.round()));
        final targetH = math.max(
          256,
          (targetW * (crop.height / math.max(1.0, crop.width))).round(),
        );
        final pngBytes = await _renderImageCropPng(
          fullImage,
          crop,
          targetW,
          targetH,
        );
        if (pngBytes == null) continue;
        await tileFile.writeAsBytes(pngBytes, flush: true);

        final input = InputImage.fromFilePath(tileFile.path);
        final recResults = await Future.wait<RecognizedText>([
          devRecognizer.processImage(input),
          latRecognizer.processImage(input),
        ]);

        final sx = crop.width / targetW;
        final sy = crop.height / targetH;
        for (var scriptIdx = 0; scriptIdx < 2; scriptIdx++) {
          for (final block in recResults[scriptIdx].blocks) {
            for (final line in block.lines) {
              final parsed = _extractPlotFromMlText(line.text);
              if (parsed == null) continue;
              final px = crop.left + line.boundingBox.center.dx * sx;
              final py = crop.top + line.boundingBox.center.dy * sy;
              final ll = _imagePixelToLatLng(layer, px, py, imgW, imgH);
              if (ll == null) continue;
              hits.add(HybridOcrHit(
                rawText: parsed.raw,
                normalizedDigits: parsed.norm,
                latLng: ll,
                confidence: (line.confidence ?? 0.80).clamp(0.4, 0.99),
              ));
            }
          }
        }
      }
    } catch (_) {
      // Return whatever hits were safely extracted.
    } finally {
      fullImage?.dispose();
      await devRecognizer.close();
      await latRecognizer.close();
      try {
        if (await tileFile.exists()) await tileFile.delete();
      } catch (_) {}
    }
    return hits;
  }

  static Future<Uint8List?> _renderImageCropPng(
    ui.Image src,
    ui.Rect crop,
    int outW,
    int outH,
  ) async {
    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(
      rec,
      ui.Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
    );
    canvas.drawImageRect(
      src,
      crop,
      ui.Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
      ui.Paint()..filterQuality = ui.FilterQuality.high,
    );
    final pic = rec.endRecording();
    final outImg = await pic.toImage(outW, outH);
    pic.dispose();
    try {
      final bd = await outImg.toByteData(format: ui.ImageByteFormat.png);
      return bd?.buffer.asUint8List();
    } finally {
      outImg.dispose();
    }
  }

  static LatLng? _imagePixelToLatLng(
    MapLayer layer,
    double px,
    double py,
    double imgW,
    double imgH,
  ) {
    final u = (px / math.max(1.0, imgW)).clamp(0.0, 1.0);
    final v = (py / math.max(1.0, imgH)).clamp(0.0, 1.0);

    final tl = layer.imageTopLeft;
    final bl = layer.imageBottomLeft;
    final br = layer.imageBottomRight;
    if (tl != null && bl != null && br != null) {
      final trLat = tl.latitude + br.latitude - bl.latitude;
      final trLon = tl.longitude + br.longitude - bl.longitude;
      final lat =
          tl.latitude + u * (trLat - tl.latitude) + v * (bl.latitude - tl.latitude);
      final lon = tl.longitude +
          u * (trLon - tl.longitude) +
          v * (bl.longitude - tl.longitude);
      if (lat.abs() <= 90 && lon.abs() <= 180) return LatLng(lat, lon);
    }

    final b = layer.imageBounds;
    if (b != null) {
      final lat = b.north - v * (b.north - b.south);
      final lon = b.west + u * (b.east - b.west);
      if (lat.abs() <= 90 && lon.abs() <= 180) return LatLng(lat, lon);
    }
    return null;
  }

  static Future<List<HybridOcrHit>> _extractFromMbtilesLayer(
    MapLayer layer,
  ) async {
    final mbt = layer.tiles;
    if (mbt == null) return const <HybridOcrHit>[];

    final z = mbt.maxZoom;
    final rows = await mbt.db.rawQuery(
      'SELECT tile_column, tile_row, tile_data FROM tiles '
      'WHERE zoom_level = ? ORDER BY tile_column, tile_row LIMIT 80',
      [z],
    );
    if (rows.isEmpty) return const <HybridOcrHit>[];

    final hits = <HybridOcrHit>[];
    final tmpDir = await getTemporaryDirectory();
    final tileFile = File(
      '${tmpDir.path}/mf_mbt_${layer.id}_${DateTime.now().microsecondsSinceEpoch}.png',
    );
    final devRecognizer =
        TextRecognizer(script: TextRecognitionScript.devanagiri);
    final latRecognizer = TextRecognizer(script: TextRecognitionScript.latin);

    try {
      final maxTmsY = (1 << z) - 1;
      for (final row in rows) {
        final tx = (row['tile_column'] as num?)?.toInt();
        final tmsY = (row['tile_row'] as num?)?.toInt();
        final data = row['tile_data'];
        if (tx == null || tmsY == null || data is! Uint8List || data.isEmpty) {
          continue;
        }
        final xyzY = maxTmsY - tmsY;

        ui.Image? tileImg;
        try {
          final codec = await ui.instantiateImageCodec(data);
          final frame = await codec.getNextFrame();
          tileImg = frame.image;
          codec.dispose();

          final renderW = math.max(512, tileImg.width);
          final renderH = math.max(512, tileImg.height);
          final pngBytes = await _renderImageCropPng(
            tileImg,
            ui.Rect.fromLTWH(
              0,
              0,
              tileImg.width.toDouble(),
              tileImg.height.toDouble(),
            ),
            renderW,
            renderH,
          );
          if (pngBytes == null) continue;
          await tileFile.writeAsBytes(pngBytes, flush: true);

          final input = InputImage.fromFilePath(tileFile.path);
          final recResults = await Future.wait<RecognizedText>([
            devRecognizer.processImage(input),
            latRecognizer.processImage(input),
          ]);

          for (var scriptIdx = 0; scriptIdx < 2; scriptIdx++) {
            for (final block in recResults[scriptIdx].blocks) {
              for (final line in block.lines) {
                final parsed = _extractPlotFromMlText(line.text);
                if (parsed == null) continue;
                final u =
                    (line.boundingBox.center.dx / renderW).clamp(0.0, 1.0);
                final v =
                    (line.boundingBox.center.dy / renderH).clamp(0.0, 1.0);
                final ll = _webMercatorTileUvToLatLng(z, tx, xyzY, u, v);
                hits.add(HybridOcrHit(
                  rawText: parsed.raw,
                  normalizedDigits: parsed.norm,
                  latLng: ll,
                  confidence: (line.confidence ?? 0.80).clamp(0.4, 0.99),
                ));
              }
            }
          }
        } finally {
          tileImg?.dispose();
        }
      }
    } catch (_) {
      // Gracefully keep partial hits.
    } finally {
      await devRecognizer.close();
      await latRecognizer.close();
      try {
        if (await tileFile.exists()) await tileFile.delete();
      } catch (_) {}
    }
    return hits;
  }

  static LatLng _webMercatorTileUvToLatLng(
    int z,
    int tileX,
    int xyzY,
    double u,
    double v,
  ) {
    final scale = 1 << z;
    final lon = ((tileX + u) / scale * 360.0 - 180.0).clamp(-180.0, 180.0);
    final n = math.pi - 2.0 * math.pi * (xyzY + v) / scale;
    final lat = (180.0 / math.pi * math.atan(0.5 * (math.exp(n) - math.exp(-n))))
        .clamp(-85.05, 85.05);
    return LatLng(lat, lon);
  }

  static List<HybridOcrHit> _deduplicateConsensus(
    List<HybridOcrHit> raw, {
    required double radiusMeters,
  }) {
    if (raw.length <= 1) return raw;
    const cellDeg = 0.0001;
    final grid = <int, List<int>>{};
    final kept = <HybridOcrHit>[];

    for (final item in raw) {
      final gx = (item.latLng.longitude / cellDeg).floor();
      final gy = (item.latLng.latitude / cellDeg).floor();
      int? matchIdx;
      for (var dx = -1; dx <= 1 && matchIdx == null; dx++) {
        for (var dy = -1; dy <= 1 && matchIdx == null; dy++) {
          final bucket = grid[Object.hash(gx + dx, gy + dy)];
          if (bucket == null) continue;
          for (final kIdx in bucket) {
            final existing = kept[kIdx];
            if (existing.normalizedDigits == item.normalizedDigits &&
                _haversineMeters(existing.latLng, item.latLng) <=
                    radiusMeters) {
              matchIdx = kIdx;
              break;
            }
          }
        }
      }
      if (matchIdx == null) {
        final newIdx = kept.length;
        kept.add(item);
        (grid[Object.hash(gx, gy)] ??= []).add(newIdx);
      } else {
        final prev = kept[matchIdx];
        final better = item.confidence > prev.confidence ? item : prev;
        kept[matchIdx] = HybridOcrHit(
          rawText: better.rawText,
          normalizedDigits: better.normalizedDigits,
          latLng: LatLng(
            (prev.latLng.latitude * prev.votes + item.latLng.latitude) /
                (prev.votes + 1),
            (prev.latLng.longitude * prev.votes + item.latLng.longitude) /
                (prev.votes + 1),
          ),
          confidence: math.max(prev.confidence, item.confidence),
          votes: prev.votes + 1,
        );
      }
    }
    return kept;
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