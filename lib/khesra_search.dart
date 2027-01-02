import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'hybrid_khesra_ocr.dart';
import 'map_page.dart';
import 'mauza_boundaries.dart';
import 'symbol_digit_decoder.dart';
import 'vector_glyph_ocr.dart';
import 'vector_engine.dart';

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
      hasKrutiSignature =
          RegExp(r'(?:^|\s)\[?[a-zA-Z]{2,}[ksShqwa~]').hasMatch(out) &&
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
    final tokenPattern = RegExp(r"\b\d{1,6}(?:[/\-]\d{1,4})?\b");
    final matches = tokenPattern.allMatches(norm).toList();

    // Multiple numeric values are ambiguous: never guess.
    if (matches.length != 1) return "";

    final token = matches.single.group(0)!;
    final trimmed = norm.trim();

    // A number without surrounding text is safe to accept.
    if (trimmed == token) return token;

    // A parcel label must appear BEFORE its number. Allow common
    // number markers between the label and number (e.g. "Plot No. 123").
    final labelledNumber = RegExp(
      r"(?:^|[^A-Za-z])(?:khesra|khasra|plot|खेसरा|खसरा|प्लॉट|प्लाट)"
      r"\s*(?:(?:no\.?|number|संख्या|नं\.?)\s*)?"
      r"[:#.\-]?\s*\d{1,6}(?:[/\-]\d{1,4})?(?!\d)",
      caseSensitive: false,
    );

    if (!labelledNumber.hasMatch(input)) return "";
    return token;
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
    final mapper = layerGeorefMapper(layer);
    if (mapper != null) {
      final ll = mapper(pt);
      if (ll.latitude.isFinite &&
          ll.longitude.isFinite &&
          ll.latitude.abs() <= 90 &&
          ll.longitude.abs() <= 180) {
        return ll;
      }
    }
    final center = layer.dxfPreviewCenter;
    if (center != null) {
      final ll = offsetByMetres(
        center,
        (pt - layer.dxfSourceCenter) * layer.dxfPreviewMetersPerUnit,
      );
      if (ll.latitude.abs() <= 90 && ll.longitude.abs() <= 180) return ll;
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

  static Future<String> _layersSignature(List<MapLayer> layers) async {
    var hash = 0x4f1bbcdc1234567;
    const mask = 0x7fffffffffffffff;

    void addInt(int value) {
      hash = ((hash ^ (value & mask)) * 0x100000001b3) & mask;
    }

    void addString(String value) {
      addInt(value.length);
      for (final unit in value.codeUnits) {
        addInt(unit);
      }
    }

    void addDouble(double value) => addString(value.toString());

    void addOffset(Offset point) {
      addDouble(point.dx);
      addDouble(point.dy);
    }

    void addLatLng(LatLng point) {
      addDouble(point.latitude);
      addDouble(point.longitude);
    }

    void addOffsets(Iterable<Offset> points) {
      var count = 0;
      for (final point in points) {
        count++;
        addOffset(point);
      }
      addInt(count);
    }

    void addLatLngs(Iterable<LatLng> points) {
      var count = 0;
      for (final point in points) {
        count++;
        addLatLng(point);
      }
      addInt(count);
    }

    // Hash typed-array storage directly. This avoids allocating decimal
    // strings for millions of CAD coordinates during cache validation.
    void addTypedData(TypedData values) {
      addInt(values.lengthInBytes);
      final bytes = ByteData.view(
        values.buffer,
        values.offsetInBytes,
        values.lengthInBytes,
      );

      var offset = 0;
      while (offset + 4 <= values.lengthInBytes) {
        addInt(bytes.getUint32(offset, Endian.host));
        offset += 4;
      }
      while (offset < values.lengthInBytes) {
        addInt(bytes.getUint8(offset));
        offset++;
      }
    }

    addString('khesra-index-v2');

    for (final layer in layers) {
      if (!layer.visible) continue;

      addInt(identityHashCode(layer));
      addString(layer.name);
      addString(layer.kind.toString());
      addString(layer.sourcePath);
      addInt(layer.visible ? 1 : 0);

      if (layer.sourcePath.isNotEmpty) {
        try {
          final file = File(layer.sourcePath);
          if (await file.exists()) {
            final stat = await file.stat();
            addInt(stat.size);
            addInt(stat.modified.microsecondsSinceEpoch);
          } else {
            addString('source-file-missing');
          }
        } catch (_) {
          addString('source-file-unavailable');
        }
      }

      // Compact CAD dataset: fingerprint all source arrays and text labels.
      final ds = layer.compactDataset;
      if (ds == null) {
        addString('no-compact-dataset');
      } else {
        addString('compact-dataset');
        addInt(identityHashCode(ds));
        addInt(ds.isLocal ? 1 : 0);
        addString(ds.coordSystem);
        addInt(ds.rawVertexCount);
        addDouble(ds.minX);
        addDouble(ds.minY);
        addDouble(ds.maxX);
        addDouble(ds.maxY);

        void addTier(VectorLodTier tier) {
          addTypedData(tier.vertices);
          addTypedData(tier.lineStarts);
        }

        addTier(ds.lod0);
        addTier(ds.lod1);
        addTier(ds.lod2);

        addTypedData(ds.styleIds);
        addTypedData(ds.closedFlags);
        addTypedData(ds.lineBounds);
        addTypedData(ds.pointCoords);
        addTypedData(ds.pointStyleIds);
        addTypedData(ds.labelCoords);
        addTypedData(ds.labelColors);

        addInt(ds.styles.length);
        for (final style in ds.styles) {
          addInt(style.argb);
          addDouble(style.strokeWidth);
          addInt(style.fillArgb);
          addString(style.name);
        }

        addInt(ds.labelTexts.length);
        for (final text in ds.labelTexts) {
          addString(text);
        }

        addInt(ds.importWarnings.length);
        for (final warning in ds.importWarnings) {
          addString(warning);
        }
      }

      // Explicit map labels.
      addInt(layer.textLabels.length);
      for (final label in layer.textLabels) {
        addString(label.text);
        addLatLng(label.point);
      }

      // Original DXF TEXT/MTEXT entities: content AND coordinates.
      addInt(layer.dxfSourceTexts.length);
      for (final text in layer.dxfSourceTexts) {
        addString(text.text);
        addOffset(text.position);
      }

      // Original CAD geometry, including in-place list mutations.
      addInt(layer.dxfSourceLines.length);
      for (final line in layer.dxfSourceLines) {
        addOffsets(line);
      }
      addOffsets(layer.dxfSourceVertices);

      addInt(layer.lines.length);
      for (final line in layer.lines) {
        addLatLngs(line.points);
      }

      addInt(layer.polygons.length);
      for (final polygon in layer.polygons) {
        addLatLngs(polygon.points);
      }

      // Georeferencing / preview transform state.
      addInt(layer.isLocalDxf ? 1 : 0);
      addInt(layer.dxfGeoreferenced ? 1 : 0);
      addDouble(layer.dxfExtraRotationDeg);
      addString(layer.dxfTransformModel.toString());
      addDouble(layer.dxfPreviewMetersPerUnit);
      addOffset(layer.dxfSourceCenter);

      if (layer.dxfPreviewCenter != null) {
        addLatLng(layer.dxfPreviewCenter!);
      }

      addInt(layer.dxfControlPairs.length);
      for (final pair in layer.dxfControlPairs) {
        addInt(pair.active ? 1 : 0);
        addOffset(pair.source);
        addLatLng(pair.target);
      }

      final bounds = layer.imageBounds;
      if (bounds != null) {
        addLatLng(bounds.southWest);
        addLatLng(bounds.northEast);
      }

      for (final point in [
        layer.imageTopLeft,
        layer.imageBottomLeft,
        layer.imageBottomRight,
      ]) {
        if (point != null) addLatLng(point);
      }

      addDouble(layer.imageAspectRatio);
      addInt(layer.isGeoPdf ? 1 : 0);
      addInt(layer.tiles?.minZoom ?? -1);
      addInt(layer.tiles?.maxZoom ?? -1);
    }

    return hash.toRadixString(16);
  }

  @visibleForTesting
  static Future<String> layersSignatureForTesting(List<MapLayer> layers) =>
      _layersSignature(layers);

  static String? _cachedAsyncSig;
  static List<KhesraMatch>? _cachedAsyncMatches;
  static String? _inFlightSig;
  static Future<List<KhesraMatch>>? _inFlightFuture;

  /// Layers read exactly from digit outlines: no look-alike suggestions there.
  static final Set<String> _exactLayers = <String>{};

  @visibleForTesting
  static int indexBuildCountForTesting = 0;

  static final Map<String, String> _learnedDigitCorrections =
      <String, String>{};
  static bool _learnedLoaded = false;

  static Future<void> loadLearnedCorrections() async {
    if (_learnedLoaded) return;
    _learnedLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('ai_khesra_corrections_v1');
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            final ks = normalizeOcrKhesraToken(k.toString());
            final vs = normalizeOcrKhesraToken(v.toString());
            if (ks.isNotEmpty && vs.isNotEmpty) {
              _learnedDigitCorrections[ks] = vs;
            }
          });
        }
      }
    } catch (_) {}
  }

  static Future<void> teachCorrection(String wrongRaw, String rightRaw) async {
    await loadLearnedCorrections();
    final w = normalizeOcrKhesraToken(wrongRaw);
    final r = normalizeOcrKhesraToken(rightRaw);
    if (w.isEmpty || r.isEmpty || w == r) return;
    _learnedDigitCorrections[w] = r;
    if (_cachedAsyncMatches != null) {
      _cachedAsyncMatches = _applyLearnedCorrections(_cachedAsyncMatches!);
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          'ai_khesra_corrections_v1', jsonEncode(_learnedDigitCorrections));
    } catch (_) {}
  }

  static List<KhesraMatch> _applyLearnedCorrections(List<KhesraMatch> list) {
    if (_learnedDigitCorrections.isEmpty) return list;
    return [
      for (final m in list)
        if (_learnedDigitCorrections.containsKey(m.normalizedDigits))
          KhesraMatch(
            rawText:
                '${_learnedDigitCorrections[m.normalizedDigits]!} (AI Trained)',
            normalizedDigits: _learnedDigitCorrections[m.normalizedDigits]!,
            mauzaIndex: m.mauzaIndex,
            mauzaLabel: m.mauzaLabel,
            layerName: m.layerName,
            latLng: m.latLng,
            distanceMeters: m.distanceMeters,
          )
        else
          m,
    ];
  }

  /// Vision output is untrusted and must never create permanent corrections.
  /// Keep this compatibility method for existing callers; explicit user-driven
  /// corrections continue to use [teachCorrection].
  static int learnFromVisionResponse(String visionText, {LatLng? center}) {
    return 0;
  }

  /// Live dictionary of all Khesra numbers extracted from the active map.
  static List<KhesraMatch> get liveMapDictionary =>
      List<KhesraMatch>.unmodifiable(_cachedAsyncMatches ?? const []);

  static void seedLiveDictionary(List<KhesraMatch> matches) {
    _cachedAsyncMatches = List<KhesraMatch>.from(matches);
  }

  static String normalizeOcrKhesraToken(String raw) {
    var s = raw.trim().toUpperCase();
    _devanagariDigits.forEach((hi, en) => s = s.replaceAll(hi, en));
    return s
        .replaceAll('O', '0')
        .replaceAll('D', '0')
        .replaceAll('Q', '0')
        .replaceAll('I', '1')
        .replaceAll('L', '1')
        .replaceAll('Z', '2')
        .replaceAll('S', '5')
        .replaceAll('G', '6')
        .replaceAll('T', '7')
        .replaceAll('B', '8')
        .replaceAll(RegExp(r'[^0-9/\-]'), '');
  }

  /// Matches a query (even with OCR typos) against the active map's Khesra dictionary.
  static ({KhesraMatch? exactOrCorrected, List<String> nearbyNumbers})
      matchInDictionary(String rawQuery) {
    final dict = _cachedAsyncMatches ?? const <KhesraMatch>[];
    if (dict.isEmpty) return (exactOrCorrected: null, nearbyNumbers: const []);
    final norm = normalizeOcrKhesraToken(rawQuery);
    if (norm.isEmpty) return (exactOrCorrected: null, nearbyNumbers: const []);

    for (final m in dict) {
      if (m.normalizedDigits == norm) {
        return (exactOrCorrected: m, nearbyNumbers: const []);
      }
    }
    final base = norm.split(RegExp(r'[/\-]')).first;
    final prefixMatches = <String>[];
    for (final m in dict) {
      final mBase = m.normalizedDigits.split(RegExp(r'[/\-]')).first;
      if (mBase == base && prefixMatches.length < 6) {
        prefixMatches.add(m.normalizedDigits);
      }
    }
    if (prefixMatches.isNotEmpty) {
      return (
        exactOrCorrected: null,
        nearbyNumbers: prefixMatches,
      );
    }
    // 3. Visual Devanagari glyph shape-confusion suggestions (1-digit visual twins).
    final shapeMatches = _findVisualShapeTwins(dict, base);
    if (shapeMatches.isNotEmpty) {
      return (
        exactOrCorrected: null,
        nearbyNumbers:
            shapeMatches.map((m) => '${m.normalizedDigits} (संभावित)').toList(),
      );
    }

    // No arbitrary numeric-neighbour suggestions: an OCR/query typo must not
    // make a different parcel look like a plausible exact result.
    return (exactOrCorrected: null, nearbyNumbers: const []);
  }

  static const Map<String, String> _devanagariVisualTwins = <String, String>{
    '0': '9',
    '1': '9',
    '2': '3',
    '3': '2',
    '4': '5',
    '5': '47',
    '6': '0',
    '7': '5',
    '8': '6',
    '9': '01',
  };

  static List<KhesraMatch> _findVisualShapeTwins(
    List<KhesraMatch> dict,
    String base,
  ) {
    if (base.isEmpty || base.length > 5) return const [];
    final oneEditVariants = <String>{};
    for (var i = 0; i < base.length; i++) {
      final ch = base[i];
      final twins = _devanagariVisualTwins[ch];
      if (twins == null) continue;
      for (var k = 0; k < twins.length; k++) {
        oneEditVariants
            .add('${base.substring(0, i)}${twins[k]}${base.substring(i + 1)}');
      }
    }

    // Also allow 2-digit Devanagari shape-twins for 3-5 digit plot numbers
    // (e.g., Bihar cadastral ७/५ + ५/४/६ double-glyph confusion across the map).
    final twoEditVariants = <String>{};
    if (base.length >= 3) {
      for (final v1 in oneEditVariants) {
        for (var i = 0; i < v1.length; i++) {
          final twins = _devanagariVisualTwins[v1[i]];
          if (twins == null) continue;
          for (var k = 0; k < twins.length; k++) {
            final v2 = '${v1.substring(0, i)}${twins[k]}${v1.substring(i + 1)}';
            if (v2 != base && !oneEditVariants.contains(v2)) {
              twoEditVariants.add(v2);
            }
          }
        }
      }
    }

    final scored = <(int tier, double dist, KhesraMatch match)>[];
    for (final m in dict) {
      final mBase = m.normalizedDigits.split(RegExp(r'[/\-]')).first;
      int? tier;
      if (oneEditVariants.contains(mBase)) {
        tier = 1;
      } else if (twoEditVariants.contains(mBase)) {
        tier = 2;
      }
      if (tier != null) {
        scored.add((tier, m.distanceMeters ?? double.infinity, m));
      }
    }
    scored.sort((a, b) {
      final t = a.$1.compareTo(b.$1);
      if (t != 0) return t;
      return a.$2.compareTo(b.$2);
    });

    final seen = <String>{};
    final out = <KhesraMatch>[];
    for (final item in scored) {
      final key = '${item.$3.mauzaIndex}:${item.$3.normalizedDigits}';
      if (seen.add(key)) {
        out.add(item.$3);
        if (out.length >= 30) break;
      }
    }
    return out;
  }

  /// Universal 4-Engine Async Khesra Indexing across Vector CAD, PDF, Image & MBTiles.
  static Future<List<KhesraMatch>> indexAllKhesrasAsync(
    List<MapLayer> layers, {
    LatLng? currentGps,
  }) async {
    final sig = await _layersSignature(layers);
    final cached = _cachedAsyncMatches;
    if (cached != null && _cachedAsyncSig == sig) {
      final refreshed = _refreshDistances(cached, currentGps);
      _cachedAsyncMatches = refreshed;
      return refreshed;
    }
    final existing = _inFlightFuture;
    if (existing != null && _inFlightSig == sig) {
      final refreshed = _refreshDistances(await existing, currentGps);
      if (_cachedAsyncSig == sig) _cachedAsyncMatches = refreshed;
      return refreshed;
    }
    final future = _runIndexAllKhesrasAsync(layers);
    _inFlightSig = sig;
    _inFlightFuture = future;
    try {
      var result = await future;
      var resultSig = sig;
      var verifiedSig = await _layersSignature(layers);

      // Source changed while OCR/indexing was running. Rebuild once using
      // the latest source snapshot instead of caching a mixed/stale result.
      if (verifiedSig != sig) {
        result = await _runIndexAllKhesrasAsync(layers);
        resultSig = verifiedSig;
        verifiedSig = await _layersSignature(layers);
      }

      if (verifiedSig == resultSig) {
        _cachedAsyncSig = resultSig;
        _cachedAsyncMatches = result;
      } else {
        // A second mutation occurred during retry. Do not preserve stale data.
        _cachedAsyncSig = null;
        _cachedAsyncMatches = null;
      }

      final refreshed = _refreshDistances(result, currentGps);
      if (_cachedAsyncSig == sig) _cachedAsyncMatches = refreshed;
      return refreshed;
    } finally {
      if (_inFlightSig == sig) {
        _inFlightSig = null;
        _inFlightFuture = null;
      }
    }
  }

  static List<KhesraMatch> _refreshDistances(
    List<KhesraMatch> matches,
    LatLng? currentGps,
  ) {
    final refreshed = [
      for (final match in matches)
        KhesraMatch(
          rawText: match.rawText,
          normalizedDigits: match.normalizedDigits,
          mauzaIndex: match.mauzaIndex,
          mauzaLabel: match.mauzaLabel,
          layerName: match.layerName,
          latLng: match.latLng,
          distanceMeters: currentGps == null
              ? null
              : _haversineMeters(currentGps, match.latLng),
        ),
    ];
    return refreshed;
  }

  static Future<List<KhesraMatch>> _runIndexAllKhesrasAsync(
    List<MapLayer> layers,
  ) async {
    indexBuildCountForTesting++;
    final rawItems = <_RawKhesraItem>[];
    final mauzaHeaders = <_MauzaHeader>[];
    var exactIndex = false;

    for (final layer in layers) {
      if (!layer.visible) continue;

      _exactLayers.remove(layer.name);

      // Engine 1: Direct CAD / MapTextLabel + KrutiDev-010/Chanakya decoding.
      _collectExplicitTextItems(layer, rawItems, mauzaHeaders);

      // Engine 2 + Engine 3: PCA Vector Glyph OCR + ML Kit Neural Verification.
      final cds = layer.compactDataset;
      final exact = cds == null
          ? const <VectorGlyphLocalHit>[]
          : SymbolDigitDecoder.decode(cds);
      if (exact.isNotEmpty) {
        exactIndex = true;
        _exactLayers.add(layer.name);
        _addGlyphHits(layer, cds!, exact, rawItems);
      }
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
        final allHits = <VectorGlyphLocalHit>[...exact, ...verifiedHits];
        if (allHits.isNotEmpty) {
          final lStrokes = buildLatinVectorStrokes(allHits);
          final eBoxes = allHits
              .map((h) => [h.minX, h.minY, h.maxX, h.maxY])
              .toList(growable: false);
          layer.compactDataset = cds.withLatinGlyphStrokes(lStrokes, eBoxes);
        }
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

    await loadLearnedCorrections();
    final deduped = _deduplicateRawItems(rawItems, radiusMeters: 6.0);
    final matches = _buildClusteredMatches(
      deduped,
      mauzaHeaders,
    );
    // Old OCR corrections must not rewrite exactly decoded numbers.
    return exactIndex ? matches : _applyLearnedCorrections(matches);
  }

  /// Synchronous fallback (Engines 1 + 2).
  static List<KhesraMatch> indexAllKhesras(
    List<MapLayer> layers, {
    LatLng? currentGps,
  }) {
    final rawItems = <_RawKhesraItem>[];
    final mauzaHeaders = <_MauzaHeader>[];
    var exactIndex = false;

    for (final layer in layers) {
      if (!layer.visible) continue;
      _collectExplicitTextItems(layer, rawItems, mauzaHeaders);

      final cds = layer.compactDataset;
      final exact = cds == null
          ? const <VectorGlyphLocalHit>[]
          : SymbolDigitDecoder.decode(cds);
      if (exact.isNotEmpty) {
        exactIndex = true;
        _exactLayers.add(layer.name);
        _addGlyphHits(layer, cds!, exact, rawItems);
      } else if (cds != null && cds.lod0.lineCount > 0) {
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
    final matches = _buildClusteredMatches(
      deduped,
      mauzaHeaders,
      currentGps: currentGps,
    );
    return exactIndex ? matches : _applyLearnedCorrections(matches);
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
        layer,
        [for (final idx in indices) rawItems[idx]],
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
    MapLayer layer,
    List<_RawKhesraItem> items,
    List<_MauzaHeader> headers,
  ) {
    final n = items.length;
    if (n == 0) return const [];
    if (n == 1) return const [0];

    var sumLat = 0.0;
    var sumLon = 0.0;
    for (final it in items) {
      sumLat += it.latLng.latitude;
      sumLon += it.latLng.longitude;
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
      final p = items[i].latLng;
      final x = (p.longitude - refLon) * mPerDegLon;
      final y = (p.latitude - refLat) * mPerDegLat;
      mx[i] = x;
      my[i] = y;
      if (x < minMx) minMx = x;
      if (x > maxMx) maxMx = x;
      if (y < minMy) minMy = y;
      if (y > maxMy) maxMy = y;
    }

    // Drawn boundaries are exact; the estimates below are only a fallback.
    if (items.every((it) => _boundaryMauza.containsKey(it.latLng))) {
      return _renumberDense(
          [for (final it in items) _boundaryMauza[it.latLng]!]);
    }

    // Numbering restarts in every Mauza, so copies of one number must fall
    // in different Mauzas.
    final repeated = _splitByRepeats(items, mx, my);
    if (repeated != null) return repeated;

    // Large joined sheets: headers and number pockets over-split them.
    if (n > 800 && math.max(maxMx - minMx, maxMy - minMy) > 1200.0) {
      final split = _splitIntoVillages(items, mx, my);
      if (_countClusters(split) >= 3) return split;
    }

    // Level 1: Explicit Mauza text headers.
    if (headers.length >= 3) {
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

    // Level 2: Enclosing village-scale closed polygons inside the CAD dataset.
    final polySplit = _clusterByEnclosingVillagePolygons(
      layer,
      items,
      mx,
      my,
      refLat,
      refLon,
      mPerDegLat,
      mPerDegLon,
    );
    if (polySplit != null) return polySplit;

    // Level 3: Spatial gap & fine density-valley clustering.
    final dMed = _medianNearestNeighborM(mx, my);
    final minMajorSize = (n * 0.015).round().clamp(5, 25);
    final baseEps = (dMed * 4.2).clamp(140.0, 260.0);
    var bestLabels = _clusterWithMajorFilter(
      mx,
      my,
      eps: baseEps,
      minMajorSize: minMajorSize,
    );
    var majorCount = _countClusters(bestLabels);

    final spanM = math.max(maxMx - minMx, maxMy - minMy);
    if (majorCount == 1 && n >= 80 && spanM > 1000.0) {
      for (final tryEps in [
        math.max(95.0, dMed * 3.0),
        math.max(70.0, dMed * 2.4),
        math.max(55.0, dMed * 2.0),
      ]) {
        if (tryEps >= baseEps - 8.0) continue;
        final candidate = _clusterWithMajorFilter(
          mx,
          my,
          eps: tryEps,
          minMajorSize: math.max(25, n ~/ 25),
        );
        final cnt = _countClusters(candidate);
        if (cnt >= 2 && cnt <= 12 && cnt > majorCount) {
          bestLabels = candidate;
          majorCount = cnt;
          if (cnt >= 5) break;
        }
      }
    }

    // Level 4: Sub-split any oversized contiguous cluster (> 400 plots & > 1.4 km)
    // using low-number (1..65) Mauza reset anchor seeds.
    if (n >= 900 && spanM > 1400.0 && majorCount < 5) {
      final finalOut = List<int>.from(bestLabels);
      var nextCid = majorCount;
      for (var cid = 0; cid < majorCount; cid++) {
        final subIdx = <int>[
          for (var i = 0; i < n; i++)
            if (bestLabels[i] == cid) i,
        ];
        if (subIdx.length < 400) continue;
        var sMinX = double.infinity;
        var sMaxX = double.negativeInfinity;
        var sMinY = double.infinity;
        var sMaxY = double.negativeInfinity;
        for (final i in subIdx) {
          if (mx[i] < sMinX) sMinX = mx[i];
          if (mx[i] > sMaxX) sMaxX = mx[i];
          if (my[i] < sMinY) sMinY = my[i];
          if (my[i] > sMaxY) sMaxY = my[i];
        }
        if (math.max(sMaxX - sMinX, sMaxY - sMinY) < 1200.0) continue;

        final subItems = [for (final i in subIdx) items[i]];
        final subMx = [for (final i in subIdx) mx[i]];
        final subMy = [for (final i in subIdx) my[i]];
        final subSplit = _clusterByLowNumberSeeds(subItems, subMx, subMy);
        if (subSplit != null && _countClusters(subSplit) >= 2) {
          for (var k = 0; k < subIdx.length; k++) {
            final localC = subSplit[k];
            finalOut[subIdx[k]] = localC == 0 ? cid : (nextCid + localC - 1);
          }
          nextCid += _countClusters(subSplit) - 1;
        }
      }
      bestLabels = _renumberDense(finalOut);
    }

    return bestLabels;
  }

  static List<int>? _clusterByEnclosingVillagePolygons(
    MapLayer layer,
    List<_RawKhesraItem> items,
    List<double> mx,
    List<double> my,
    double refLat,
    double refLon,
    double mPerDegLat,
    double mPerDegLon,
  ) {
    final cds = layer.compactDataset;
    if (cds == null || cds.lod0.lineCount == 0) return null;
    final n = items.length;
    final lineCount = cds.lod0.lineCount;
    final verts = cds.lod0.vertices;
    final starts = cds.lod0.lineStarts;
    final bounds = cds.lineBounds;
    final closedFlags = cds.closedFlags;

    final polys = <({
      double minX,
      double minY,
      double maxX,
      double maxY,
      double areaSqM,
      List<double> pts,
    })>[];

    for (var id = 0; id < lineCount; id++) {
      final s = starts[id];
      final e = starts[id + 1];
      if (e - s < 4) continue;
      final isClosed = (id < closedFlags.length && closedFlags[id] == 1) ||
          ((verts[s * 2] - verts[(e - 1) * 2]).abs() < 1e-4 &&
              (verts[s * 2 + 1] - verts[(e - 1) * 2 + 1]).abs() < 1e-4);
      if (!isClosed) continue;

      final bo = id * 4;
      var minPx = double.infinity;
      var minPy = double.infinity;
      var maxPx = double.negativeInfinity;
      var maxPy = double.negativeInfinity;
      final pts = <double>[];

      if (!cds.isLocal) {
        final wM = (bounds[bo + 2] - bounds[bo]) * mPerDegLon;
        final hM = (bounds[bo + 3] - bounds[bo + 1]) * mPerDegLat;
        if (wM < 120.0 || hM < 120.0 || wM > 8000.0 || hM > 8000.0) continue;
        for (var v = s; v < e; v++) {
          final x = (verts[v * 2] - refLon) * mPerDegLon;
          final y = (verts[v * 2 + 1] - refLat) * mPerDegLat;
          pts.add(x);
          pts.add(y);
          if (x < minPx) minPx = x;
          if (x > maxPx) maxPx = x;
          if (y < minPy) minPy = y;
          if (y > maxPy) maxPy = y;
        }
      } else {
        for (var v = s; v < e; v++) {
          final ll = _previewDxfToLatLng(
            layer,
            Offset(verts[v * 2], verts[v * 2 + 1]),
          );
          if (ll == null) continue;
          final x = (ll.longitude - refLon) * mPerDegLon;
          final y = (ll.latitude - refLat) * mPerDegLat;
          pts.add(x);
          pts.add(y);
          if (x < minPx) minPx = x;
          if (x > maxPx) maxPx = x;
          if (y < minPy) minPy = y;
          if (y > maxPy) maxPy = y;
        }
        final wM = maxPx - minPx;
        final hM = maxPy - minPy;
        if (wM < 120.0 || hM < 120.0 || wM > 8000.0 || hM > 8000.0) continue;
      }

      if (pts.length < 8) continue;
      var area2 = 0.0;
      final cnt = pts.length ~/ 2;
      for (var i = 0; i < cnt; i++) {
        final j = (i + 1) % cnt;
        area2 += pts[i * 2] * pts[j * 2 + 1] - pts[j * 2] * pts[i * 2 + 1];
      }
      final areaSqM = area2.abs() * 0.5;
      if (areaSqM < 15000.0 || areaSqM > 40000000.0) continue;
      polys.add((
        minX: minPx,
        minY: minPy,
        maxX: maxPx,
        maxY: maxPy,
        areaSqM: areaSqM,
        pts: pts,
      ));
      if (polys.length >= 64) break;
    }

    if (polys.length < 2) return null;
    polys.sort((a, b) => a.areaSqM.compareTo(b.areaSqM));

    bool pointInPoly(double px, double py, List<double> pts) {
      var inside = false;
      final cnt = pts.length ~/ 2;
      for (var i = 0, j = cnt - 1; i < cnt; j = i++) {
        final ax = pts[i * 2];
        final ay = pts[i * 2 + 1];
        final bx = pts[j * 2];
        final by = pts[j * 2 + 1];
        if ((ay > py) != (by > py) &&
            px < (bx - ax) * (py - ay) / (by - ay) + ax) {
          inside = !inside;
        }
      }
      return inside;
    }

    final owners = List<int>.filled(n, -1);
    final counts = List<int>.filled(polys.length, 0);
    for (var i = 0; i < n; i++) {
      final px = mx[i];
      final py = my[i];
      for (var p = 0; p < polys.length; p++) {
        final poly = polys[p];
        if (px < poly.minX ||
            px > poly.maxX ||
            py < poly.minY ||
            py > poly.maxY) {
          continue;
        }
        if (pointInPoly(px, py, poly.pts)) {
          owners[i] = p;
          counts[p]++;
          break;
        }
      }
    }

    final minOwn = math.max(25, n ~/ 30);
    final validPolys = <int>[
      for (var p = 0; p < polys.length; p++)
        if (counts[p] >= minOwn) p,
    ];
    if (validPolys.length < 2 || validPolys.length > 16) return null;

    var covered = 0;
    for (final p in validPolys) {
      covered += counts[p];
    }
    if (covered < n * 0.40) return null;

    final validSet = validPolys.toSet();
    final out = List<int>.filled(n, 0);
    for (var i = 0; i < n; i++) {
      final o = owners[i];
      if (o >= 0 && validSet.contains(o)) {
        out[i] = o;
        continue;
      }
      var bestP = validPolys.first;
      var bestD2 = double.infinity;
      for (final p in validPolys) {
        final poly = polys[p];
        final cx = (poly.minX + poly.maxX) * 0.5;
        final cy = (poly.minY + poly.maxY) * 0.5;
        final dx = mx[i] - cx;
        final dy = my[i] - cy;
        final d2 = dx * dx + dy * dy;
        if (d2 < bestD2) {
          bestD2 = d2;
          bestP = p;
        }
      }
      out[i] = bestP;
    }
    return _renumberDense(out);
  }

  static const int _villageCount = 5;

  /// Mauza of each decoded label, taken from the drawn boundaries.
  static final Map<LatLng, int> _boundaryMauza = <LatLng, int>{};

  static void _addGlyphHits(
    MapLayer layer,
    CompactVectorDataset cds,
    List<VectorGlyphLocalHit> hits,
    List<_RawKhesraItem> out,
  ) {
    final mauzas = MauzaBoundaries.assign(cds, hits);
    if (mauzas != null) {
      for (var i = 0; i < hits.length; i++) {
        // Map one hit at a time so its Mauza stays paired with its position.
        for (final gh in VectorGlyphOcr.mapLocalHitsToResults(
          cds,
          [hits[i]],
          localToLatLng: (pt) => _previewDxfToLatLng(layer, pt),
        )) {
          _boundaryMauza[gh.latLng] = mauzas[i];
        }
      }
    }
    for (final gh in VectorGlyphOcr.mapLocalHitsToResults(
      cds,
      hits,
      localToLatLng: (pt) => _previewDxfToLatLng(layer, pt),
    )) {
      out.add((
        layer: layer,
        text: gh.digits,
        plotNum: gh.digits,
        latLng: gh.latLng,
        confidence: 1.0,
      ));
    }
  }

  /// k-means into [_villageCount] regions, with one copy of each number per
  /// region. Returns null unless the sheet clearly repeats its numbering.
  static List<int>? _splitByRepeats(
    List<_RawKhesraItem> items,
    List<double> mx,
    List<double> my,
  ) {
    final n = items.length;
    final same = <String, List<int>>{};
    for (var i = 0; i < n; i++) {
      (same[items[i].plotNum] ??= []).add(i);
    }
    if (n < 2000 || same.values.where((v) => v.length >= 3).length < 300) {
      return null;
    }
    List<int>? best;
    var bestCost = double.infinity;
    for (var seed = 0; seed < 6; seed++) {
      final random = math.Random(seed);
      final picks = List<int>.generate(n, (i) => i)..shuffle(random);
      final cx = [for (final i in picks.take(_villageCount)) mx[i]];
      final cy = [for (final i in picks.take(_villageCount)) my[i]];
      final labels = List<int>.filled(n, 0);
      double dist(int i, int c) => math.sqrt((mx[i] - cx[c]) * (mx[i] - cx[c]) +
          (my[i] - cy[c]) * (my[i] - cy[c]));
      var cost = 0.0;
      for (var round = 0; round < 30; round++) {
        for (final members in same.values) {
          final pairs = [
            for (final i in members)
              for (var c = 0; c < _villageCount; c++) (dist(i, c), i, c)
          ]..sort((a, b) => a.$1.compareTo(b.$1));
          final done = <int>{}, used = <int>{};
          for (final (_, i, c) in pairs) {
            if (done.contains(i) || used.contains(c)) continue;
            labels[i] = c;
            done.add(i);
            used.add(c);
          }
          // More than five copies: the rest go to their nearest region.
          for (final i in members) {
            if (done.contains(i)) continue;
            var near = 0;
            for (var c = 1; c < _villageCount; c++) {
              if (dist(i, c) < dist(i, near)) near = c;
            }
            labels[i] = near;
          }
        }
        cost = 0;
        final sx = List<double>.filled(_villageCount, 0);
        final sy = List<double>.filled(_villageCount, 0);
        final count = List<int>.filled(_villageCount, 0);
        for (var i = 0; i < n; i++) {
          final c = labels[i];
          cost += dist(i, c);
          sx[c] += mx[i];
          sy[c] += my[i];
          count[c]++;
        }
        for (var c = 0; c < _villageCount; c++) {
          if (count[c] == 0) continue;
          cx[c] = sx[c] / count[c];
          cy[c] = sy[c] / count[c];
        }
      }
      if (cost < bestCost) {
        bestCost = cost;
        best = List<int>.from(labels);
      }
    }
    return _renumberDense(best!);
  }

  /// Splits a large joined sheet into [_villageCount] nearest-seed regions.
  /// Seeds start where low plot numbers are densest. Borders are approximate.
  static List<int> _splitIntoVillages(
    List<_RawKhesraItem> items,
    List<double> mx,
    List<double> my,
  ) {
    final n = items.length;
    double d2(int a, int b) {
      final dx = mx[a] - mx[b];
      final dy = my[a] - my[b];
      return dx * dx + dy * dy;
    }

    final low = <int>[
      for (var i = 0; i < n; i++)
        if ((int.tryParse(items[i].plotNum) ?? 9999) <= 45) i,
    ];
    final density = <int, int>{
      for (final i in low)
        i: low.where((j) => d2(i, j) <= 200.0 * 200.0).length,
    };
    low.sort((a, b) => density[b]!.compareTo(density[a]!));

    final seeds = <int>[];
    for (final i in low) {
      if (seeds.length == _villageCount) break;
      if (density[i]! >= 6 && seeds.every((s) => d2(i, s) >= 850.0 * 850.0)) {
        seeds.add(i);
      }
    }
    if (seeds.isEmpty) seeds.add(0);
    // Too few number resets: add the plot farthest from every seed.
    while (seeds.length < _villageCount) {
      var far = 0;
      var best = -1.0;
      for (var i = 0; i < n; i++) {
        final d = seeds.map((s) => d2(i, s)).reduce(math.min);
        if (d > best) {
          best = d;
          far = i;
        }
      }
      seeds.add(far);
    }

    // Move each seed to the middle of its region so sizes even out.
    final cx = [for (final s in seeds) mx[s]];
    final cy = [for (final s in seeds) my[s]];
    final labels = List<int>.filled(n, 0);
    for (var round = 0; round < 8; round++) {
      final sx = List<double>.filled(_villageCount, 0);
      final sy = List<double>.filled(_villageCount, 0);
      final count = List<int>.filled(_villageCount, 0);
      for (var i = 0; i < n; i++) {
        var best = double.infinity;
        for (var c = 0; c < _villageCount; c++) {
          final dx = mx[i] - cx[c];
          final dy = my[i] - cy[c];
          if (dx * dx + dy * dy < best) {
            best = dx * dx + dy * dy;
            labels[i] = c;
          }
        }
        sx[labels[i]] += mx[i];
        sy[labels[i]] += my[i];
        count[labels[i]]++;
      }
      for (var c = 0; c < _villageCount; c++) {
        if (count[c] == 0) continue;
        cx[c] = sx[c] / count[c];
        cy[c] = sy[c] / count[c];
      }
    }
    return _renumberDense(labels);
  }

  static List<int>? _clusterByLowNumberSeeds(
    List<_RawKhesraItem> items,
    List<double> mx,
    List<double> my,
  ) {
    final n = items.length;
    final lowIndices = <int>[];
    for (var i = 0; i < n; i++) {
      final numVal = int.tryParse(items[i].plotNum);
      if (numVal != null && numVal >= 1 && numVal <= 65) {
        lowIndices.add(i);
      }
    }
    if (lowIndices.length < 8) return null;

    final lMx = [for (final i in lowIndices) mx[i]];
    final lMy = [for (final i in lowIndices) my[i]];
    final raw = _connectedComponentsGrid(lMx, lMy, 320.0);
    final groups = <int, List<int>>{};
    for (var k = 0; k < raw.length; k++) {
      (groups[raw[k]] ??= []).add(k);
    }

    final anchors = <({double x, double y})>[];
    for (final g in groups.values) {
      if (g.length < 3) continue;
      var sx = 0.0;
      var sy = 0.0;
      for (final k in g) {
        sx += lMx[k];
        sy += lMy[k];
      }
      final cx = sx / g.length;
      final cy = sy / g.length;
      var tooClose = false;
      for (final a in anchors) {
        final dx = a.x - cx;
        final dy = a.y - cy;
        if (dx * dx + dy * dy < 450.0 * 450.0) {
          tooClose = true;
          break;
        }
      }
      if (!tooClose) anchors.add((x: cx, y: cy));
    }

    if (anchors.length < 2 || anchors.length > 12) return null;
    final out = List<int>.filled(n, 0);
    for (var i = 0; i < n; i++) {
      var bestA = 0;
      var bestD2 = double.infinity;
      for (var a = 0; a < anchors.length; a++) {
        final dx = mx[i] - anchors[a].x;
        final dy = my[i] - anchors[a].y;
        final d2 = dx * dx + dy * dy;
        if (d2 < bestD2) {
          bestD2 = d2;
          bestA = a;
        }
      }
      out[i] = bestA;
    }
    return _renumberDense(out);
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

  /// Extracts one unambiguous Khesra number from a user query.
  static String _extractSearchPlotNumber(String input) {
    final value = input.trim();
    if (value.isEmpty) return '';

    // Coordinates must never be interpreted as plot numbers.
    if (RegExp(
      r'^[+-]?\d{1,3}\.\d+\s*[,;]\s*[+-]?\d{1,3}\.\d+$',
    ).hasMatch(value)) {
      return '';
    }

    var normalized = value.toLowerCase();
    _devanagariDigits.forEach((hi, en) {
      normalized = normalized.replaceAll(hi, en);
    });
    normalized = normalized.replaceAll(RegExp(r'\s+'), ' ').trim();

    // OCR engines commonly confuse these Latin glyphs with digits. Convert
    // them only inside digit-like tokens so ordinary words are never changed.
    String normalizeOcrDigitToken(String token) => token
        .replaceAll(RegExp(r'[oO]'), '0')
        .replaceAll(RegExp(r'[iIl|]'), '1')
        .replaceAll(RegExp(r'[zZ]'), '2')
        .replaceAll(RegExp(r'[sS]'), '5')
        .replaceAll(RegExp(r'[gG]'), '6')
        .replaceAll(RegExp(r'[bB]'), '8');

    final standalone = RegExp(
      r'^[0-9oOil|zZsSgGbB]{1,6}(?:[/\-][0-9oOil|zZsSgGbB]{1,4})?$',
    );
    if (standalone.hasMatch(normalized)) {
      final converted = normalizeOcrDigitToken(normalized);
      if (RegExp(r'^\d{1,6}(?:[/\-]\d{1,4})?$').hasMatch(converted)) {
        return converted;
      }
    }

    final hasKeyword = RegExp(
      r'(?:khesra|khasra|plot|खेसरा|खसरा|खे\.?|प्लॉट|प्लाट|नंबर|संख्या|no\.?)',
      caseSensitive: false,
    ).hasMatch(normalized);
    if (!hasKeyword) return '';

    final matches = RegExp(
      r'[0-9oOil|zZsSgGbB]{1,6}(?:[/\-][0-9oOil|zZsSgGbB]{1,4})?',
    ).allMatches(normalized);

    final numbers = <String>{};
    for (final match in matches) {
      final start = match.start;
      final end = match.end;
      if (start > 0 && RegExp(r'[\w.]').hasMatch(normalized[start - 1])) {
        continue;
      }
      if (end < normalized.length &&
          RegExp(r'[\w.]').hasMatch(normalized[end])) {
        continue;
      }
      final converted = normalizeOcrDigitToken(match.group(0)!);
      if (RegExp(r'^\d{1,6}(?:[/\-]\d{1,4})?$').hasMatch(converted)) {
        numbers.add(converted);
      }
    }
    return numbers.length == 1 ? numbers.single : '';
  }

  /// Searches Khesra numbers (accepting both १२५ and 125), optionally filtered by Mauza,
  /// and ranks exact matches + nearest GPS Mauza first.
  static List<KhesraMatch> searchKhesra(
    List<KhesraMatch> allKhesras,
    String query, {
    int? mauzaFilter,
  }) {
    final normQuery = _extractSearchPlotNumber(query);
    if (normQuery.isEmpty) return const <KhesraMatch>[];

    final matches = allKhesras.where((k) {
      if (mauzaFilter != null && k.mauzaIndex != mauzaFilter) return false;
      return normalizeKhesraText(k.normalizedDigits).toLowerCase() == normQuery;
    }).toList();

    matches.sort((a, b) {
      final aExact = a.normalizedDigits.toLowerCase() == normQuery ? 0 : 1;
      final bExact = b.normalizedDigits.toLowerCase() == normQuery ? 0 : 1;
      if (aExact != bExact) return aExact.compareTo(bExact);
      final da = a.distanceMeters ?? double.infinity;
      final db = b.distanceMeters ?? double.infinity;
      return da.compareTo(db);
    });

    // Keep visual-twin suggestions separate and only include Mauzas without
    // an exact result.
    final matchedMauzas = <int>{for (final m in matches) m.mauzaIndex};
    final base = normQuery.split(RegExp(r'[/\-]')).first;
    final guessable =
        allKhesras.where((k) => !_exactLayers.contains(k.layerName)).toList();
    final pool = mauzaFilter == null
        ? guessable.where((k) => !matchedMauzas.contains(k.mauzaIndex)).toList()
        : (matchedMauzas.contains(mauzaFilter)
            ? const <KhesraMatch>[]
            : guessable.where((k) => k.mauzaIndex == mauzaFilter).toList());
    final twins = <KhesraMatch>[];
    if (pool.isNotEmpty) {
      final byMauza = <int, List<KhesraMatch>>{};
      for (final item in pool) {
        (byMauza[item.mauzaIndex] ??= []).add(item);
      }
      final mKeys = byMauza.keys.toList()..sort();
      for (final mId in mKeys) {
        twins.addAll(_findVisualShapeTwins(byMauza[mId]!, base).take(2));
      }
    }
    return [
      ...matches,
      for (final t in twins)
        KhesraMatch(
          rawText: '${t.rawText} ≈ संभावित',
          normalizedDigits: t.normalizedDigits,
          mauzaIndex: t.mauzaIndex,
          mauzaLabel: '${t.mauzaLabel} ≈ संभावित',
          layerName: t.layerName,
          latLng: t.latLng,
          distanceMeters: t.distanceMeters,
        ),
    ];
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
