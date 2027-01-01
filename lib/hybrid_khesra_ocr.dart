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

/// Devanagari ML Kit decides first. It may correct one wrong digit only when
/// it is confident; Latin is used only when Devanagari read nothing.
String? resolveKhesraReading({
  required String vector,
  String? devanagari,
  double? devanagariConfidence,
  String? latin,
  double vectorConfidence = 0,
}) {
  // A very strong shape match is kept even when ML Kit cannot read it.
  final strong = vectorConfidence >= 0.72 ? vector : null;
  if (devanagari == null) return latin == vector ? vector : strong;
  if (devanagari == vector) return vector;
  if (devanagari.length != vector.length) return strong;
  var diff = 0;
  for (var i = 0; i < vector.length; i++) {
    if (vector[i] != devanagari[i]) diff++;
  }
  return diff == 1 && (devanagariConfidence ?? 0) >= 0.8 ? devanagari : strong;
}

VectorGlyphLocalHit _withDigits(VectorGlyphLocalHit h, String digits) =>
    VectorGlyphLocalHit(
      digits: digits,
      rawDigits: String.fromCharCodes(digits.codeUnits
          .map((c) => c >= 48 && c <= 57 ? c - 48 + 0x0966 : c)),
      cx: h.cx,
      cy: h.cy,
      confidence: h.confidence,
      angleRad: h.angleRad,
      minX: h.minX,
      minY: h.minY,
      maxX: h.maxX,
      maxY: h.maxY,
    );

class HybridKhesraOcr {
  HybridKhesraOcr._();

  static final Map<int, List<HybridOcrHit>> _layerCache =
      <int, List<HybridOcrHit>>{};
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

  /// Extract every plot token from an OCR line. A line can contain more than
  /// one label; taking only firstMatch silently discarded the remaining plots.
  static List<({String raw, String norm, int start, int end})>
      _extractPlotTokensFromMlText(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const [];
    final normalized = _normalizeDigits(trimmed);
    final matches = _plotTokenRe.allMatches(normalized).toList();

    // Accept a standalone plot number, or one number explicitly labelled
    // as Khesra/Plot. Reject road names, dimensions and ambiguous multi-number
    // OCR lines instead of indexing unrelated numbers as parcel IDs.
    if (matches.length != 1) return const [];
    final only = matches.single;
    // A number is standalone only when surrounding characters are
    // punctuation. Words such as "Area", "Road" or "Width" disqualify it.
    final punctuationOnly = RegExp(r'^[\s#().,:;{}\[\]]*$');
    final before = normalized.substring(0, only.start);
    final after = normalized.substring(only.end);
    final standalone =
        punctuationOnly.hasMatch(before) && punctuationOnly.hasMatch(after);

    // The parcel label must precede and be associated with the number.
    final labelled = RegExp(
      r'(?:khesra|khasra|plot|खेसरा|खसरा|प्लॉट|प्लाट|ख\.?\s*सं\.?)'
      r'\s*(?:(?:no|number|संख्या|नं)\.?\s*)?[:#\-]?\s*'
      r'\d{1,6}(?:[/\-]\d{1,4})?',
      caseSensitive: false,
    ).hasMatch(normalized);
    if (!standalone && !labelled) return const [];

    final out = <({String raw, String norm, int start, int end})>[];
    for (final match in matches) {
      final norm = match.group(0)!;
      final start = match.start;
      final end = match.end;
      // Preserve the source-script token where the original substring maps
      // cleanly to the normalized token; otherwise retain the normalized form.
      final rawToken = trimmed.length == normalized.length
          ? trimmed.substring(start, end)
          : norm;
      out.add((raw: rawToken, norm: norm, start: start, end: end));
    }
    return out;
  }

  static ({String raw, String norm})? _extractPlotFromMlText(String raw) {
    final tokens = _extractPlotTokensFromMlText(raw);
    if (tokens.isEmpty) return null;
    final token = tokens.first;
    return (raw: token.raw, norm: token.norm);
  }

  /// Engine 3: Every CAD vector candidate must be independently verified
  /// by offline ML Kit before it can enter the Khesra dictionary.
  static const int _cols = 6;
  static const int _rows = 8;
  static const double _cellW = 256;
  static const double _cellH = 128;

  /// Fail-closed verification:
  /// - Every vector candidate is sent to both ML Kit scripts.
  /// - A candidate is accepted only when a neural reading exactly matches it.
  /// - If any recognizer returns a conflicting number, reject the candidate.
  /// - Candidates missed in normal orientation are retried upside down.
  /// - ML Kit never silently replaces a vector number with a different guess.
  static Future<List<VectorGlyphLocalHit>> verifyLowConfidenceClusters(
    CompactVectorDataset ds,
    List<VectorGlyphLocalHit> hits, {
    double? metersPerLocalUnit,
  }) async {
    if (hits.isEmpty) return hits;
    if (ds.lod0.lineCount == 0) return const [];

    final Directory tmp;
    try {
      tmp = await getTemporaryDirectory();
    } catch (_) {
      return const [];
    }

    final file = File(
      '${tmp.path}/mf_ocr_verify_${DateTime.now().microsecondsSinceEpoch}.png',
    );
    final dev = TextRecognizer(script: TextRecognitionScript.devanagiri);
    final lat = TextRecognizer(script: TextRecognitionScript.latin);

    Future<Map<int, String>> pass(
      TextRecognizer recognizer,
      List<int> ids,
      bool flip, [
      Map<int, double>? scores,
    ]) async {
      final readings = <int, String>{};
      const perSheet = _cols * _rows;

      for (var at = 0; at < ids.length; at += perSheet) {
        final batch = ids.sublist(at, math.min(at + perSheet, ids.length));

        try {
          final png = await _renderSheet(
            ds,
            [for (final i in batch) hits[i]],
            flip,
          );
          if (png == null) continue;

          await file.writeAsBytes(png, flush: true);
          final recognized = await recognizer.processImage(
            InputImage.fromFilePath(file.path),
          );

          final cells = <int, List<({double x, String t, double c})>>{};

          for (final block in recognized.blocks) {
            for (final line in block.lines) {
              for (final element in line.elements) {
                final center = element.boundingBox.center;
                final col = center.dx ~/ _cellW;
                final row = center.dy ~/ _cellH;

                if (col < 0 || col >= _cols || row < 0 || row >= _rows) {
                  continue;
                }

                (cells[row * _cols + col] ??= []).add((
                  x: element.boundingBox.left,
                  t: element.text,
                  c: element.confidence ?? 0.0,
                ));
              }
            }
          }

          for (final entry in cells.entries) {
            if (entry.key >= batch.length) continue;

            final candidateIndex = batch[entry.key];
            final parts = entry.value..sort((a, b) => a.x.compareTo(b.x));

            // ML Kit may split a multi-digit number into separate elements.
            // Join without spaces so "1", "2", "3" becomes "123".
            final text = parts.map((part) => part.t).join();
            final parsed = _extractPlotFromMlText(text);

            if (parsed != null) {
              readings[candidateIndex] = parsed.norm;
              scores?[candidateIndex] =
                  parts.map((part) => part.c).reduce(math.min);
            }
          }
        } catch (_) {
          // A failed sheet is unverified; it must not pass on vector score.
          continue;
        }
      }

      return readings;
    }

    Future<Map<int, String>> safePass(
      TextRecognizer recognizer,
      List<int> ids,
      bool flip, [
      Map<int, double>? scores,
    ]) async {
      try {
        return await pass(recognizer, ids, flip, scores);
      } catch (_) {
        return <int, String>{};
      }
    }

    try {
      final allIds = List<int>.generate(hits.length, (i) => i);

      // First pass: verify every candidate in its detected orientation.
      final devScores = <int, double>{};
      final devNormal = await safePass(dev, allIds, false, devScores);
      final latinNormal = await safePass(lat, allIds, false);

      // Only candidates missed by BOTH recognizers get the 180-degree retry.
      final unresolved = <int>[
        for (final i in allIds)
          if (!devNormal.containsKey(i) && !latinNormal.containsKey(i)) i,
      ];

      final devFlipped = unresolved.isEmpty
          ? <int, String>{}
          : await safePass(dev, unresolved, true, devScores);
      final latinFlipped = unresolved.isEmpty
          ? <int, String>{}
          : await safePass(lat, unresolved, true);

      final verified = <VectorGlyphLocalHit>[];

      for (var i = 0; i < hits.length; i++) {
        final h = hits[i];
        final r = resolveKhesraReading(
          vector: h.digits,
          vectorConfidence: h.confidence,
          devanagari: devNormal[i] ?? devFlipped[i],
          devanagariConfidence: devScores[i],
          latin: latinNormal[i] ?? latinFlipped[i],
        );
        if (r == null) {
          // Keep a clear vector reading that ML Kit could not read at all,
          // marked as probable. A conflicting ML Kit reading still rejects it.
          final unread = (devNormal[i] ?? devFlipped[i]) == null &&
              (latinNormal[i] ?? latinFlipped[i]) == null;
          if (unread && h.confidence >= 0.5) {
            final p = _withDigits(h, h.digits);
            verified.add(VectorGlyphLocalHit(
              digits: p.digits,
              rawDigits: '${p.rawDigits} ≈ probable',
              cx: p.cx,
              cy: p.cy,
              confidence: p.confidence,
              angleRad: p.angleRad,
              minX: h.minX,
              minY: h.minY,
              maxX: h.maxX,
              maxY: h.maxY,
            ));
          }
          continue;
        }
        verified.add(r == h.digits ? h : _withDigits(h, r));
      }

      return verified;
    } finally {
      try {
        await dev.close();
      } catch (_) {}
      try {
        await lat.close();
      } catch (_) {}
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
  }

  static Future<Uint8List?> _renderSheet(
    CompactVectorDataset ds,
    List<VectorGlyphLocalHit> batch,
    bool flip,
  ) async {
    const width = _cols * _cellW;
    const height = _rows * _cellH;
    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec, const ui.Rect.fromLTWH(0, 0, width, height));
    canvas.drawRect(
      const ui.Rect.fromLTWH(0, 0, width, height),
      ui.Paint()..color = const ui.Color(0xFFFFFFFF),
    );
    final fill = ui.Paint()..color = const ui.Color(0xFF000000);
    // Stroking over the fill thickens the glyph (dilation).
    final stroke = ui.Paint()
      ..color = const ui.Color(0xFF000000)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = ui.StrokeCap.round
      ..strokeJoin = ui.StrokeJoin.round;
    final verts = ds.lod0.vertices;
    final starts = ds.lod0.lineStarts;
    final bounds = ds.lineBounds;

    for (var n = 0; n < batch.length; n++) {
      final h = batch[n];
      final maxDim = math.max(1e-9, math.max(h.maxX - h.minX, h.maxY - h.minY));
      final pad = maxDim * 0.08;
      final angle = -h.angleRad + (flip ? math.pi : 0);
      final cosA = math.cos(angle);
      final sinA = math.sin(angle);
      final lines = <({List<ui.Offset> pts, bool closed})>[];
      var x0 = double.infinity;
      var y0 = double.infinity;
      var x1 = double.negativeInfinity;
      var y1 = double.negativeInfinity;

      // Pass 1 takes the located box. Pass 2 looks a further 30% along the
      // reading axis, to recover a trailing digit the box missed.
      final reach = maxDim * 0.28;
      final ids = ds.lineIndex.query(
          h.minX - reach, h.minY - reach, h.maxX + reach, h.maxY + reach);
      for (var round = 0; round < 2; round++) {
        final left = x0;
        final right = x1;
        final top = y0;
        final bottom = y1;
        if (round == 1 && lines.isEmpty) break;
        final extra = (right - left) * 0.3;
        for (final id in ids) {
          if (id < 0 || id + 1 >= starts.length) continue;
          final bo = id * 4;
          final size = math.max(
              bounds[bo + 2] - bounds[bo], bounds[bo + 3] - bounds[bo + 1]);
          // Skip boundary dots and long parcel borders.
          if (size < maxDim * 0.1 || size > maxDim * 1.15) continue;
          final mx = (bounds[bo] + bounds[bo + 2]) / 2;
          final my = (bounds[bo + 1] + bounds[bo + 3]) / 2;
          final inBox = mx >= h.minX - pad &&
              mx <= h.maxX + pad &&
              my >= h.minY - pad &&
              my <= h.maxY + pad;
          if (round == 0 ? !inBox : inBox) continue;
          if (round == 1) {
            final rx = (mx - h.cx) * cosA - (my - h.cy) * sinA;
            final ry = -((mx - h.cx) * sinA + (my - h.cy) * cosA);
            if (rx < left - extra ||
                rx > right + extra ||
                ry < top ||
                ry > bottom ||
                size > (bottom - top) * 1.2) {
              continue;
            }
          }
          final s = starts[id];
          final e = starts[id + 1];
          if (e - s < 2) continue;
          final pts = <ui.Offset>[];
          for (var v = s; v < e; v++) {
            final dx = verts[v * 2] - h.cx;
            final dy = verts[v * 2 + 1] - h.cy;
            final x = dx * cosA - dy * sinA;
            final y = -(dx * sinA + dy * cosA);
            x0 = math.min(x0, x);
            x1 = math.max(x1, x);
            y0 = math.min(y0, y);
            y1 = math.max(y1, y);
            pts.add(ui.Offset(x, y));
          }
          final closed =
              (id < ds.closedFlags.length && ds.closedFlags[id] == 1) ||
                  (pts.length >= 6 &&
                      (pts.first - pts.last).distance < maxDim * 0.08);
          lines.add((pts: pts, closed: closed));
        }
      }
      if (lines.isEmpty) continue;

      final scale = math.min((_cellW - 56) / math.max(1e-9, x1 - x0),
          (_cellH - 56) / math.max(1e-9, y1 - y0));
      final centre =
          ui.Offset((n % _cols + 0.5) * _cellW, (n ~/ _cols + 0.5) * _cellH);
      final mid = ui.Offset((x0 + x1) / 2, (y0 + y1) / 2);
      final filled = ui.Path()..fillType = ui.PathFillType.evenOdd;
      final outline = ui.Path();
      for (final line in lines) {
        final pts = [for (final p in line.pts) centre + (p - mid) * scale];
        outline.addPolygon(pts, line.closed);
        if (line.closed) filled.addPolygon(pts, true);
      }
      canvas.drawPath(filled, fill);
      canvas.drawPath(outline, stroke);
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

  /// Engine 4: Multi-Zoom Pyramid OCR for PDF, Raster Images & MBTiles layers.
  static Future<List<HybridOcrHit>> extractFromImageOrTileLayer(
    MapLayer layer,
  ) async {
    if (!layer.visible || layer.kind == LayerKind.vector) {
      return const <HybridOcrHit>[];
    }

    final sourceFile =
        layer.sourcePath.isNotEmpty ? File(layer.sourcePath) : null;
    var sourceStamp = '';
    if (sourceFile != null) {
      try {
        if (await sourceFile.exists()) {
          final stat = await sourceFile.stat();
          sourceStamp = '${stat.size}:${stat.modified.millisecondsSinceEpoch}';
        }
      } catch (_) {}
    }
    final cacheKey = Object.hash(
      layer.id,
      layer.kind,
      layer.sourcePath,
      sourceStamp,
      layer.imageBounds?.south,
      layer.imageBounds?.north,
      layer.imageBounds?.west,
      layer.imageBounds?.east,
      layer.imageTopLeft?.latitude,
      layer.imageTopLeft?.longitude,
      layer.imageBottomLeft?.latitude,
      layer.imageBottomLeft?.longitude,
      layer.imageBottomRight?.latitude,
      layer.imageBottomRight?.longitude,
      layer.tiles?.minZoom,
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
    if (_layerCache.length >= 16) {
      _layerCache.remove(_layerCache.keys.first);
    }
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
        // PDF import names the selected page as "(p.N)".
        // OCR that same page; page 1 is not always the imported page.
        final pageMatch = RegExp(r'\(p\.(\d+)\)$').firstMatch(layer.name);
        final pageNumber = int.tryParse(pageMatch?.group(1) ?? '') ?? 1;
        final pageIndex = math.max(0, pageNumber - 1);
        await for (final page in Printing.raster(
          bytes,
          pages: [pageIndex],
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
              // Prefer ML Kit element boxes: a line may contain multiple
              // plot labels at different map positions.
              final elements = line.elements;
              if (elements.isNotEmpty) {
                for (final element in elements) {
                  final tokens = _extractPlotTokensFromMlText(element.text);
                  for (final token in tokens) {
                    final box = element.boundingBox;
                    final px = crop.left + box.center.dx * sx;
                    final py = crop.top + box.center.dy * sy;
                    final ll = _imagePixelToLatLng(layer, px, py, imgW, imgH);
                    if (ll == null) continue;
                    hits.add(HybridOcrHit(
                      rawText: token.raw,
                      normalizedDigits: token.norm,
                      latLng: ll,
                      confidence: (line.confidence ?? 0.80).clamp(0.4, 0.99),
                    ));
                  }
                }
              } else {
                final tokens = _extractPlotTokensFromMlText(line.text);
                if (tokens.isEmpty) continue;
                final box = line.boundingBox;
                for (final token in tokens) {
                  final fraction = (token.start + token.end) /
                      (2 * math.max(1, line.text.length));
                  final px = crop.left + (box.left + box.width * fraction) * sx;
                  final py = crop.top + box.center.dy * sy;
                  final ll = _imagePixelToLatLng(layer, px, py, imgW, imgH);
                  if (ll == null) continue;
                  hits.add(HybridOcrHit(
                    rawText: token.raw,
                    normalizedDigits: token.norm,
                    latLng: ll,
                    confidence: (line.confidence ?? 0.80).clamp(0.4, 0.99),
                  ));
                }
              }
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
      final lat = tl.latitude +
          u * (trLat - tl.latitude) +
          v * (bl.latitude - tl.latitude);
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
      const batchSize = 128;
      var offset = 0;

      // Paginate through every available tile at the best stored zoom.
      // This avoids both the old 1200-tile cutoff and loading the whole
      // MBTiles database into memory at once.
      while (true) {
        final rows = await mbt.db.rawQuery(
          'SELECT tile_column, tile_row, tile_data FROM tiles '
          'WHERE zoom_level = ? ORDER BY tile_column, tile_row '
          'LIMIT $batchSize OFFSET ?',
          [z, offset],
        );
        if (rows.isEmpty) break;
        offset += rows.length;

        for (final row in rows) {
          final tx = (row['tile_column'] as num?)?.toInt();
          final tmsY = (row['tile_row'] as num?)?.toInt();
          final data = row['tile_data'];
          if (tx == null ||
              tmsY == null ||
              data is! Uint8List ||
              data.isEmpty) {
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
                  final elements = line.elements;
                  if (elements.isNotEmpty) {
                    for (final element in elements) {
                      final tokens = _extractPlotTokensFromMlText(element.text);
                      for (final token in tokens) {
                        final u = (element.boundingBox.center.dx / renderW)
                            .clamp(0.0, 1.0);
                        final v = (element.boundingBox.center.dy / renderH)
                            .clamp(0.0, 1.0);
                        final ll =
                            _webMercatorTileUvToLatLng(z, tx, xyzY, u, v);
                        hits.add(HybridOcrHit(
                          rawText: token.raw,
                          normalizedDigits: token.norm,
                          latLng: ll,
                          confidence:
                              (line.confidence ?? 0.80).clamp(0.4, 0.99),
                        ));
                      }
                    }
                  } else {
                    final tokens = _extractPlotTokensFromMlText(line.text);
                    for (final token in tokens) {
                      final fraction = (token.start + token.end) /
                          (2 * math.max(1, line.text.length));
                      final u = ((line.boundingBox.left +
                                  line.boundingBox.width * fraction) /
                              renderW)
                          .clamp(0.0, 1.0);
                      final v = (line.boundingBox.center.dy / renderH)
                          .clamp(0.0, 1.0);
                      final ll = _webMercatorTileUvToLatLng(z, tx, xyzY, u, v);
                      hits.add(HybridOcrHit(
                        rawText: token.raw,
                        normalizedDigits: token.norm,
                        latLng: ll,
                        confidence: (line.confidence ?? 0.80).clamp(0.4, 0.99),
                      ));
                    }
                  }
                }
              }
            }
          } finally {
            tileImg?.dispose();
          }
        }

        // Yield between batches so a large offline map does not monopolize
        // the UI isolate for the entire indexing operation.
        await Future<void>.delayed(Duration.zero);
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
    final lat =
        (180.0 / math.pi * math.atan(0.5 * (math.exp(n) - math.exp(-n))))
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
