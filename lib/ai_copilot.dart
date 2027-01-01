import 'package:flutter/services.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_pending.dart';
import 'khesra_search.dart';
import 'survey_ai.dart';
import 'survey_settings.dart';
import 'units.dart';

/// Live snapshot of the active project. Coordinates never leave the phone.
class CopilotData {
  CopilotData({
    required this.points,
    required this.names,
    required this.rover,
    required this.status,
    required this.fixQuality,
    required this.sats,
    required this.hdop,
    required this.pdop,
    required this.hrms,
    required this.diffAge,
    required this.ntrip,
    required this.calOn,
    required this.dE,
    required this.dN,
    this.projectId = '',
    this.boundaryPoints,
    this.boundaryNames,
    this.boundaryGroupName,
  });

  final List<LatLng> points;
  final List<String> names;
  final bool rover, ntrip, calOn;
  final String projectId;
  final String status;
  final int fixQuality, sats;
  final double hdop, pdop, dE, dN;
  final double? hrms, diffAge;
  final List<LatLng>? boundaryPoints;
  final List<String>? boundaryNames;
  final String? boundaryGroupName;

  List<LatLng> get activeBoundaryPoints =>
      (boundaryPoints != null && boundaryPoints!.isNotEmpty)
          ? boundaryPoints!
          : points;

  List<String> get activeBoundaryNames {
    if (boundaryPoints != null && boundaryPoints!.isNotEmpty) {
      if (boundaryNames != null &&
          boundaryNames!.length == boundaryPoints!.length) {
        return boundaryNames!;
      }
      return [for (var i = 0; i < boundaryPoints!.length; i++) 'B${i + 1}'];
    }
    return names;
  }

  CopilotData withBoundary({
    required List<LatLng> pts,
    required List<String> nms,
    required String groupName,
  }) =>
      CopilotData(
        points: points,
        names: names,
        rover: rover,
        status: status,
        fixQuality: fixQuality,
        sats: sats,
        hdop: hdop,
        pdop: pdop,
        hrms: hrms,
        diffAge: diffAge,
        ntrip: ntrip,
        calOn: calOn,
        dE: dE,
        dN: dN,
        projectId: projectId,
        boundaryPoints: pts,
        boundaryNames: nms,
        boundaryGroupName: groupName,
      );
}

class BoundaryGroup {
  const BoundaryGroup({
    required this.name,
    required this.points,
    required this.names,
  });
  final String name;
  final List<LatLng> points;
  final List<String> names;
}

/// Extracts logical boundary groups by point-name prefix (ignoring standalone
/// topo/COGO clutter when a proper boundary group exists).
List<BoundaryGroup> extractBoundaryGroups(CopilotData d) {
  if (d.boundaryPoints != null && d.boundaryPoints!.isNotEmpty) {
    return [
      BoundaryGroup(
        name: d.boundaryGroupName ?? 'Selected Boundary',
        points: d.activeBoundaryPoints,
        names: d.activeBoundaryNames,
      ),
    ];
  }
  final grouped = <String, List<int>>{};
  final prefixRe = RegExp(r'^([A-Za-z_\-]+?)\d+$');
  for (var i = 0; i < d.points.length; i++) {
    final nm = i < d.names.length ? d.names[i].trim() : 'P${i + 1}';
    final m = prefixRe.firstMatch(nm);
    final key = m != null ? m.group(1)! : 'Other';
    (grouped[key] ??= <int>[]).add(i);
  }
  final out = <BoundaryGroup>[];
  for (final e in grouped.entries) {
    if (e.value.length >= 3) {
      out.add(BoundaryGroup(
        name: '${e.key} (${e.value.length} pts)',
        points: [for (final idx in e.value) d.points[idx]],
        names: [
          for (final idx in e.value)
            idx < d.names.length ? d.names[idx] : 'P${idx + 1}'
        ],
      ));
    }
  }
  if (out.isEmpty && d.points.isNotEmpty) {
    out.add(BoundaryGroup(
      name: 'All (${d.points.length} pts)',
      points: d.points,
      names: d.names,
    ));
  }
  return out;
}

CopilotData scopeToSelectedBoundary(CopilotData d, [String? query]) {
  if (d.boundaryPoints != null && d.boundaryPoints!.isNotEmpty) return d;
  final groups = extractBoundaryGroups(d);
  if (groups.isEmpty) return d;
  if (query != null && query.trim().isNotEmpty) {
    final ql = query.toLowerCase();
    for (final g in groups) {
      final tag = g.name.split(' ').first.toLowerCase();
      if (tag.isNotEmpty &&
          RegExp(r'(^|[^a-z0-9])${RegExp.escape(tag)}([^a-z0-9]|\d|$)')
              .hasMatch(ql)) {
        return d.withBoundary(pts: g.points, nms: g.names, groupName: g.name);
      }
    }
  }
  final primary = groups.firstWhere(
    (g) => g.name.startsWith('P '),
    orElse: () => groups.firstWhere(
      (g) => !g.name.startsWith('T ') && !g.name.startsWith('COGO'),
      orElse: () => groups.first,
    ),
  );
  return d.withBoundary(
      pts: primary.points, nms: primary.names, groupName: primary.name);
}

class Geometry {
  Geometry(CopilotData d) {
    final pts = List<LatLng>.of(d.activeBoundaryPoints);
    final nms = List<String>.of(d.activeBoundaryNames);
    final p = [
      for (final x in pts) SurveyUnits.latLonToUtm(x.latitude, x.longitude)
    ];
    double dist(List<double> a, List<double> b) =>
        math.sqrt(math.pow(a[0] - b[0], 2) + math.pow(a[1] - b[1], 2));
    if (p.length > 3 && dist(p.first, p.last) <= 1.0) {
      closure = dist(p.first, p.last);
      p.removeLast();
      pts.removeLast();
      if (nms.length > p.length) nms.removeLast();
    }
    final n = p.length;
    const dupCell = 0.04;
    final buckets = <int, List<int>>{};
    int packKey(int cx, int cy) =>
        ((cx & 0x7FFFFFFF) << 31) ^ (cy & 0x7FFFFFFF);
    for (var i = 0; i < n; i++) {
      final cx = (p[i][1] / dupCell).floor();
      final cy = (p[i][0] / dupCell).floor();
      (buckets[packKey(cx, cy)] ??= <int>[]).add(i);
    }
    for (var i = 0; i < n; i++) {
      final cx = (p[i][1] / dupCell).floor();
      final cy = (p[i][0] / dupCell).floor();
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          final cell = buckets[packKey(cx + dx, cy + dy)];
          if (cell == null) continue;
          for (final j in cell) {
            if (j <= i) continue;
            if (dist(p[i], p[j]) <= 0.02) {
              duplicates.add('${nms[i]}/${nms[j]}');
            }
          }
        }
      }
    }
    if (n < 3) return;
    for (var i = 0; i < n; i++) {
      final j = (i + 1) % n;
      sides.add(SurveyUnits.utmDistanceMeters(
        pts[i].latitude,
        pts[i].longitude,
        pts[j].latitude,
        pts[j].longitude,
      ));
    }
    areaM2 = SurveySettings.polygonAreaSqM(pts);
    crosses = SurveyAI.hasSelfIntersection(pts);
  }
  double areaM2 = 0;
  double? closure;
  bool crosses = false;
  final List<double> sides = [];
  final List<String> duplicates = [];

  double get sqft => areaM2 * 10.7639104167;
  double get dismil => sqft / 435.6;
  double get kattha => SurveySettings.kathaSqFt > 0
      ? (sqft / SurveySettings.kathaSqFt)
      : (dismil / 4.366);
  double get acre => sqft / 43560;

  String get areaText {
    final whole = kattha.floor();
    return '${kattha.toStringAsFixed(3)} Kattha (${whole ~/ 20} Bigha ${whole % 20} Kattha '
        '${((kattha - whole) * 20).toStringAsFixed(2)} Dhur)\n'
        '${dismil.toStringAsFixed(2)} Dismil, ${acre.toStringAsFixed(4)} Acre, ${sqft.toStringAsFixed(1)} sq.ft';
  }
}

class Reply {
  Reply(this.text, [this.action]);
  final String text;
  final String? action; // cogo | cal | dxf | ntrip | stakeout | export_report
}

class CopilotAlert {
  const CopilotAlert(this.text, [this.action, this.isSignal = false]);
  final String text;
  final String? action;

  /// Transient signal warnings are kept off the persistent map button.
  final bool isSignal;
}

List<CopilotAlert> alerts(CopilotData d, [Geometry? geometry]) {
  final scoped = scopeToSelectedBoundary(d);
  final g = geometry ?? Geometry(scoped);
  int at(String name) => math.max(0, scoped.names.indexOf(name));
  return [
    if (g.crosses)
      const CopilotAlert(
          'Boundary crosses itself - check point order', 'zoom:0'),
    if (g.closure != null && g.closure! > 0.05)
      CopilotAlert(
          'Closure error ${g.closure!.toStringAsFixed(2)} m - inspect corner',
          'zoom:${d.points.length - 1}'),
    if (g.duplicates.isNotEmpty)
      CopilotAlert('Duplicate points ${g.duplicates.first}',
          'zoom:${at(g.duplicates.first.split('/').first)}'),
    if (d.rover && d.fixQuality != 4)
      CopilotAlert(
          'RTK not Fixed (${d.status})', d.ntrip ? null : 'ntrip', true),
    if (d.rover && d.pdop > 3 && d.pdop < 99)
      CopilotAlert('High PDOP ${d.pdop.toStringAsFixed(1)} - move to open sky',
          null, true),
  ];
}

List<String> warnings(CopilotData d, Geometry g) =>
    [for (final a in alerts(d, g)) a.text];

/// Distances along side 1-2 (from point 1) of cut lines that are square to
/// that side and give [shares] equal areas.
List<double> equalCuts(CopilotData d, int shares) {
  final pts = d.activeBoundaryPoints;
  final p = [
    for (final x in pts) SurveyUnits.latLonToUtm(x.latitude, x.longitude)
  ];
  if (p.length < 3 || shares < 2) return const [];
  final dn = p[1][0] - p[0][0], de = p[1][1] - p[0][1];
  final len = math.sqrt(dn * dn + de * de);
  if (len < 0.01) return const [];
  final q = [
    for (final x in p)
      [
        ((x[1] - p[0][1]) * de + (x[0] - p[0][0]) * dn) / len,
        ((x[0] - p[0][0]) * de - (x[1] - p[0][1]) * dn) / len,
      ]
  ];
  double area(List<List<double>> r) {
    var a = 0.0;
    for (var i = 0; i < r.length; i++) {
      final j = (i + 1) % r.length;
      a += r[i][0] * r[j][1] - r[j][0] * r[i][1];
    }
    return a.abs() / 2;
  }

  double below(double cut) {
    final out = <List<double>>[];
    for (var i = 0; i < q.length; i++) {
      final a = q[i], b = q[(i + 1) % q.length];
      if (a[0] <= cut) out.add(a);
      if ((a[0] - cut) * (b[0] - cut) < 0) {
        final t = (cut - a[0]) / (b[0] - a[0]);
        out.add([cut, a[1] + t * (b[1] - a[1])]);
      }
    }
    return area(out);
  }

  final total = area(q);
  final lo0 = q.map((x) => x[0]).reduce(math.min),
      hi0 = q.map((x) => x[0]).reduce(math.max);
  return [
    for (var k = 1; k < shares; k++)
      () {
        var lo = lo0, hi = hi0;
        for (var i = 0; i < 50; i++) {
          final mid = (lo + hi) / 2;
          if (below(mid) < total * k / shares) {
            lo = mid;
          } else {
            hi = mid;
          }
        }
        return SurveySettings.gridToGroundMeters(pts[0].latitude, p[0][1], lo);
      }()
  ];
}

String _diag(CopilotData d, int i, int j) {
  final pts = d.activeBoundaryPoints;
  return SurveyUnits.utmDistanceMeters(
    pts[i].latitude,
    pts[i].longitude,
    pts[j].latitude,
    pts[j].longitude,
  ).toStringAsFixed(3);
}

bool _isHindiQuery(String q) =>
    RegExp(r'[\u0900-\u097F]').hasMatch(q) ||
    RegExp(
      r'\b(bhai|batwara|rakba|kattha|katha|bigha|dhur|hissa|bhag|banto|janch|bataye|batao|kya|kyon|kyu|kaise|dikhao|chalo|naksha|chauhaddi|jamin|zamin|kitna|kitni|hisse|baanto)\b',
      caseSensitive: false,
    ).hasMatch(q);

String _normalizeHindiNumbers(String input) {
  const devDigits = {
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
  var out = input;
  devDigits.forEach((k, v) => out = out.replaceAll(k, v));
  const wordNums = {
    'दो': '2',
    'तीन': '3',
    'चार': '4',
    'पांच': '5',
    'पाँच': '5',
    'छह': '6',
    'छः': '6',
    'सात': '7',
    'आठ': '8',
    'नौ': '9',
    'दस': '10',
    'एक': '1',
    'ek': '1',
    'do': '2',
    'teen': '3',
    'char': '4',
    'chaar': '4',
    'panch': '5',
    'paanch': '5',
  };
  wordNums.forEach((w, d) {
    out = out.replaceAll(
        RegExp('(^|\\s)$w(\\s|\$)', caseSensitive: false), ' $d ');
  });
  return out;
}

int? _parsePartitionShares(String normalizedLower) {
  final patterns = [
    RegExp(
      r'(\d+)\s*(?:equal|share|shares|part|parts|brother|brothers|bhai|bhaiya|hissa|hisse|bhag|tukde|plot|plots|भाई|भाइयों|हिस्सा|हिस्से|हिस्सों|भाग|भागों|टुकड़े|टुकड़ों|बराबर)',
    ),
    RegExp(
        r'(?:into|in|by|में|बंटवारा|बटवारा|बांटो|बाँटो|split|divide)\s*(\d+)'),
    RegExp(r'(\d+)\s*(?:में|मे)\s*(?:बांट|बाँट|divide|split)'),
  ];
  for (final re in patterns) {
    final m = re.firstMatch(normalizedLower);
    if (m != null) {
      final v = int.tryParse(m.group(1) ?? '');
      if (v != null) return v;
    }
  }
  final anyNum = RegExp(r'\b(\d+)\b').firstMatch(normalizedLower);
  return anyNum == null ? null : int.tryParse(anyNum.group(1)!);
}

bool _wantsVisionMapRead(String q) => RegExp(
      r'vision|नक्शा पढ़|नक्शा देख|नक्शा रीड|read map|map read|blurry|चौहद्दी|chauhaddi|shape|आकार|पढ़ कर बता',
      caseSensitive: false,
    ).hasMatch(q);

/// Questions that need reasoning or Vision go to the cloud; plain measurements stay local.
bool needsCloud(String q) {
  if (_wantsVisionMapRead(q)) return true;
  final norm = _normalizeHindiNumbers(q);
  final hasReason = RegExp(
    r'why|how|plan|dispute|troubleshoot|summar|advice|should|road|unequal|ratio|legal|क्यों|कैसे|विवाद|सलाह|रास्ता|कानूनी|\?.*\?',
    caseSensitive: false,
  ).hasMatch(norm);
  final hasLocal = RegExp(
    r'khesra|khasra|plot|खसरा|खेसरा|प्लॉट|area|kattha|katha|dismil|bigha|dhur|side|closure|quality|divid|batwara|banto|baanto|split|partition|share|bhai|hissa|hisse|bhag|tukd|rakba|jamin|zamin|front|depth|cors|ntrip|disconnect|calib|dxf|signal|rtk|fix|gnss|diagnos|health|फ्रंट|गहराई|रकबा|क्षेत्रफल|कठ्ठा|कट्ठा|डिसमिल|बीघा|धुर|भुजा|बंटवारा|बटवारा|भाई|हिस्स|भाग|सिग्नल|सैटेलाइट|जांच|जाँच|गुणवत्ता|कैलिब्रेशन|डीएक्सएफ|एक्सपोर्ट',
    caseSensitive: false,
  ).hasMatch(norm);
  return hasReason || !hasLocal;
}

Reply offlineAnswer(String q, CopilotData rawData) {
  final hi = _isHindiQuery(q);
  if (_wantsVisionMapRead(q)) {
    return Reply(
      hi
          ? 'वर्तमान नक्शे की स्क्रीनशॉट (Vision AI) कैप्चर करके खसरा नंबर व चौहद्दी पढ़ी जा रही है...'
          : 'Capturing active map viewport for Vision AI plot & chauhaddi reading...',
    );
  }

  final khesraQueryMatch = RegExp(
    r'(?:खसरा|खेसरा|प्लॉट|khesra|khasra|plot)\s*(?:नंबर|नं\.?|no\.?|number|#)?\s*([०-९0-9]{1,5}(?:[/\-][०-९0-9a-zA-Zक-ह]{1,3})?)',
    caseSensitive: false,
  ).firstMatch(q);
  if (khesraQueryMatch != null) {
    final targetPlot = khesraQueryMatch.group(1)!;
    final dictRes = KhesraSearchEngine.matchInDictionary(targetPlot);
    final hit = dictRes.exactOrCorrected;
    if (hit != null) {
      return Reply(
        hi
            ? '📍 खेसरा ${hit.rawText} (${hit.mauzaLabel}) मिल गया है। नक्शे पर सीधे जाने के लिए Open दबाएं।'
            : '📍 Found Khesra ${hit.rawText} (${hit.mauzaLabel}). Tap Open to jump on the map.',
        'khesra:$targetPlot',
      );
    }
    if (dictRes.nearbyNumbers.isNotEmpty) {
      final options = dictRes.nearbyNumbers.join(', ');
      return Reply(
        hi
            ? 'खेसरा $targetPlot के कई संभावित रिकॉर्ड मिले: $options। सही नंबर चुनें।'
            : 'Multiple possible records for $targetPlot: $options. Select the exact plot.',
      );
    }
    return Reply(
      hi
          ? '🔍 नक्शे की लेयर में खेसरा $targetPlot खोजने के लिए Open दबाएं।'
          : '🔍 Tap Open to locate Khesra $targetPlot on the active map layer.',
      'khesra:$targetPlot',
    );
  }

  final d = scopeToSelectedBoundary(rawData, q);
  final g = Geometry(d);
  final pts = d.activeBoundaryPoints;
  final nms = d.activeBoundaryNames;
  final groupTag = d.boundaryGroupName ?? 'Selected Boundary';
  final s = _normalizeHindiNumbers(q).toLowerCase();
  bool has(String pattern) => RegExp(pattern).hasMatch(s);

  String gnss() => !d.rover
      ? (hi
          ? 'अभी रोवर से लाइव सिग्नल नहीं मिल रहा है। कृपया केबल या Bluetooth और खुला आसमान जाँच लें।'
          : 'No live rover fix. Check the cable or Bluetooth, power and sky view.')
      : hi
          ? '${d.status}: ${d.sats} सैटेलाइट, HDOP ${d.hdop.toStringAsFixed(1)}, '
              'PDOP ${d.pdop.toStringAsFixed(1)}, HRMS ${d.hrms == null ? 'N/A (\$GPGST उपलब्ध नहीं)' : '${d.hrms!.toStringAsFixed(3)} m'}, '
              'करेक्शन एज ${d.diffAge?.toStringAsFixed(1) ?? '-'} s, NTRIP ${d.ntrip ? 'कनेक्टेड' : 'डिस्कनेक्टेड'}।'
          : '${d.status}: ${d.sats} satellites, HDOP ${d.hdop.toStringAsFixed(1)}, '
              'PDOP ${d.pdop.toStringAsFixed(1)}, HRMS ${d.hrms == null ? 'N/A (no \$GPGST)' : '${d.hrms!.toStringAsFixed(3)} m'}, '
              'correction age ${d.diffAge?.toStringAsFixed(1) ?? '-'} s, NTRIP ${d.ntrip ? 'connected' : 'disconnected'}.';

  final numM = RegExp(
          r'(\d+(?:\.\d+)?)\s*(kadi|link|कड़ी|कडी|feet|ft|फीट|फुट|meter|m|मीटर|dismil|decimal|डिसमिल|kattha|katha|कट्ठा|कठा)')
      .firstMatch(s);
  if (numM != null &&
      has(r'convert|badl|kitna|kitne|mein|me|into|to|बदल|कितन|में|बराबर')) {
    final v = double.tryParse(numM.group(1)!) ?? 0;
    final u = numM.group(2)!;
    if (RegExp(r'kadi|link|कड़ी|कडी').hasMatch(u)) {
      final ft = v * 0.66;
      return Reply(hi
          ? '$v कड़ी = ${ft.toStringAsFixed(2)} फ़ीट (${(ft * 0.3048).toStringAsFixed(2)} मीटर)।'
          : '$v links (kadi) = ${ft.toStringAsFixed(2)} ft (${(ft * 0.3048).toStringAsFixed(2)} m).');
    }
    if (RegExp(r'feet|ft|फीट|फुट').hasMatch(u)) {
      return Reply(hi
          ? '$v फ़ीट = ${(v / 0.66).toStringAsFixed(2)} कड़ी (${(v * 0.3048).toStringAsFixed(2)} मीटर)।'
          : '$v ft = ${(v / 0.66).toStringAsFixed(2)} kadi (${(v * 0.3048).toStringAsFixed(2)} m).');
    }
    if (RegExp(r'dismil|decimal|डिसमिल').hasMatch(u)) {
      final kt = v / 4.366;
      return Reply(hi
          ? '$v डिसमिल = ${kt.toStringAsFixed(3)} कट्ठा (${(v * 435.6).toStringAsFixed(1)} वर्ग फ़ीट)।'
          : '$v dismil = ${kt.toStringAsFixed(3)} kattha (${(v * 435.6).toStringAsFixed(1)} sq ft).');
    }
    if (RegExp(r'kattha|katha|कट्ठा|कठा').hasMatch(u)) {
      final dm = v * 4.366;
      return Reply(hi
          ? '$v कट्ठा = ${dm.toStringAsFixed(3)} डिसमिल (${(dm * 435.6).toStringAsFixed(1)} वर्ग फ़ीट)।'
          : '$v kattha = ${dm.toStringAsFixed(3)} dismil (${(dm * 435.6).toStringAsFixed(1)} sq ft).');
    }
  }
  if (has(
      r'perimet|parimap|paridhi|gola|ghera|परिमाप|परिधि|घेरा|कुल लंबाई|कुल लम्बाई')) {
    if (pts.length < 2)
      return Reply(hi
          ? 'परिमाप के लिए कम से कम 2 कोने रिकॉर्ड करें।'
          : 'Record at least 2 points for perimeter.');
    final m = g.sides.fold(0.0, (a, b) => a + b);
    return Reply(hi
        ? '$groupTag का कुल परिमाप: ${m.toStringAsFixed(2)} मीटर | ${(m * 3.28084).toStringAsFixed(2)} फ़ीट | ${(m * 3.28084 / 0.66).toStringAsFixed(1)} कड़ी।'
        : '$groupTag perimeter: ${m.toStringAsFixed(2)} m | ${(m * 3.28084).toStringAsFixed(2)} ft.');
  }
  if (has(
      r'divid|division|batwara|split|partition|share|brother|bhai|बंटवारा|बटवारा|बांट|बाँट|भाई|हिस्स|भाग|टुकड़')) {
    if (g.areaM2 == 0) {
      return Reply(hi
          ? 'कृपया $groupTag में कम से कम 3 कोने के पॉइंट रिकॉर्ड करें।'
          : 'Record at least 3 boundary points in $groupTag first.');
    }
    final n = _parsePartitionShares(s);
    if (n == null) {
      return Reply(hi
          ? 'कृपया हिस्से की संख्या लिखें, जैसे "3 भाई" या "4 हिस्से"।'
          : 'Specify the number of shares (e.g., "3 shares" or "3 भाई").');
    }
    if (n < 2 || n > 20) {
      return Reply(
          hi ? '2 से 20 हिस्सों के बीच पूछें।' : 'Ask for 2 to 20 shares.');
    }
    if (g.crosses) {
      return Reply(hi
          ? 'कृपया पॉइंट का क्रम सुधारें: $groupTag की सीमा रेखा आपस में कट रही है।'
          : 'Fix the point order first: $groupTag boundary crosses itself.');
    }
    final cuts = equalCuts(d, n);
    String fmtCut(double m) =>
        '${(m * 3.280839895).toStringAsFixed(2)} ft / ${(m / 0.201168).toStringAsFixed(1)} कड़ी (${m.toStringAsFixed(2)} m)';
    return Reply(
      hi
          ? '[$groupTag] $n बराबर हिस्से — प्रत्येक ${(g.kattha / n).toStringAsFixed(3)} कट्ठा '
              '(${(g.dismil / n).toStringAsFixed(2)} डिसमिल)।\n'
              'भुजा ${nms[0]} से ${nms[1]} पर सीधी बाँट रेखा (${nms[0]} से दूरी):\n• '
              '${cuts.map(fmtCut).join('\n• ')}\n'
              'पॉइंट लगाने से पहले रास्ता और रकबा ज़रूर जाँच लें।'
          : '[$groupTag] $n equal shares, each ${(g.kattha / n).toStringAsFixed(3)} Kattha '
              '(${(g.dismil / n).toStringAsFixed(2)} Dismil).\n'
              'Cut lines square to side ${nms[0]}→${nms[1]}, measured from ${nms[0]} along it:\n• '
              '${cuts.map(fmtCut).join('\n• ')}\n'
              'Confirm road access and each share before marking.',
      'cogo',
    );
  }
  if (has(r'calib|shift|कैलिब्रेशन|शिफ्ट')) {
    return Reply(
      d.calOn
          ? (hi
              ? 'कैलिब्रेशन चालू: dE ${d.dE.toStringAsFixed(3)} m, dN ${d.dN.toStringAsFixed(3)} m। दूसरे ज्ञात पॉइंट पर जांचें।'
              : 'Calibration ON: dE ${d.dE.toStringAsFixed(3)} m, dN ${d.dN.toStringAsFixed(3)} m. Verify on a second known point.')
          : (hi
              ? 'कैलिब्रेशन अभी बंद है। पुराने नक्शे से मिलान करने के लिए किसी ज्ञात पॉइंट से शिफ्ट सेट करें।'
              : 'Calibration is OFF. Use a known point if you need to match an old survey or map.'),
      'cal',
    );
  }
  if (has(r'dxf|export|autocad|डीएक्सएफ|एक्सपोर्ट')) {
    return Reply(
      hi
          ? 'AutoCAD के लिए प्रोजेक्ट को DXF में एक्सपोर्ट करें।'
          : 'Export the project as DXF for AutoCAD.',
      'dxf',
    );
  }
  if (has(r'quality|closure|check|error|गुणवत्ता|जांच|जाँच|त्रुटि|क्लोज़र')) {
    final w = warnings(d, g);
    return Reply(
      hi
          ? '[$groupTag: ${pts.length} पॉइंट] '
              '${g.closure == null ? 'पहला पॉइंट दोबारा नहीं लिया गया है, इसलिए क्लोज़र जाँच उपलब्ध नहीं है।' : 'क्लोज़र अंतर ${(g.closure! * 100).toStringAsFixed(1)} cm है।'}\n'
              '${w.isEmpty ? 'कोई समस्या नहीं मिली।' : w.join('\n')}'
          : '[$groupTag: ${pts.length} points] '
              '${g.closure == null ? 'No repeated start point, so closure error cannot be measured. Re-shoot the first point last.' : 'Closure error ${(g.closure! * 100).toStringAsFixed(1)} cm.'}\n'
              '${w.isEmpty ? 'No problems detected.' : w.join('\n')}',
    );
  }
  if (has(
      r'area|jamin|zamin|kattha|katha|dismil|bigha|dhur|side|rakba|front|depth|रकबा|क्षेत्रफल|कठ्ठा|कट्ठा|डिसमिल|बीघा|धुर|भुजा|फ्रंट|गहराई')) {
    final mD =
        RegExp(r'(\d+(?:\.\d+)?)\s*(?:dismil|decimal|डिसमिल)').firstMatch(s);
    final mK =
        RegExp(r'(\d+(?:\.\d+)?)\s*(?:kattha|katha|कट्ठा|कठ्ठा)').firstMatch(s);
    final mF = RegExp(
            r'(?:front|width|चौड़ाई|फ्रंट)\D*(\d+(?:\.\d+)?)|(\d+(?:\.\d+)?)\s*(?:ft|feet|फीट)\s*(?:front|चौड़ाई|फ्रंट)')
        .firstMatch(s);
    if (mD != null || mK != null) {
      final dismil = mD != null
          ? double.parse(mD.group(1)!)
          : double.parse(mK!.group(1)!) * 4.366;
      final totKattha = dismil / 4.366;
      final k = totKattha.floor();
      final dhur = (totKattha - k) * 20.0;
      final sqft = dismil * 435.6;
      final front =
          mF != null ? double.tryParse(mF.group(1) ?? mF.group(2) ?? '') : null;
      final depthTxt = (front != null && front > 0)
          ? (hi
              ? '\n• ${front.toStringAsFixed(1)} फीट फ्रंट पर गहराई: ${(sqft / front).toStringAsFixed(2)} फीट'
              : '\n• Depth at ${front.toStringAsFixed(1)} ft front: ${(sqft / front).toStringAsFixed(2)} ft')
          : '';
      return Reply(hi
          ? 'सटीक बिहार भूमि गणना (1 कट्ठा = 4.366 डिसमिल):\n• डिसमिल: ${dismil.toStringAsFixed(3)}\n• कट्ठा-धूर: $k कट्ठा ${dhur.toStringAsFixed(2)} धूर\n• वर्ग फीट: ${sqft.toStringAsFixed(1)} sq.ft$depthTxt'
          : 'Bihar Land Conversion (1 Kattha = 4.366 Dismil):\n• Dismil: ${dismil.toStringAsFixed(3)}\n• Kattha-Dhur: $k Kattha ${dhur.toStringAsFixed(2)} Dhur\n• Sq.Ft: ${sqft.toStringAsFixed(1)} sq.ft$depthTxt');
    }
    if (g.areaM2 == 0) {
      return Reply(hi
          ? 'कृपया $groupTag में कम से कम 3 कोने के पॉइंट रिकॉर्ड करें या सीधा नंबर पूछें (जैसे: "15 डिसमिल में कितना कट्ठा" या "5 डिसमिल 40 फीट फ्रंट गहराई")।'
          : 'Record at least 3 points in $groupTag, or ask directly (e.g. "15 dismil in kattha" or "5 dismil 40 ft front depth").');
    }
    final sidesTxt = [
      for (var i = 0; i < g.sides.length; i++)
        '${nms[i]}→${nms[(i + 1) % g.sides.length]} ${g.sides[i].toStringAsFixed(3)} m'
    ].join('; ');
    return Reply(
      hi
          ? 'रकबा [$groupTag]:\n${g.areaText}\n'
              '${g.sides.length == 4 ? 'विकर्ण (Diagonals): ${_diag(d, 0, 2)} m, ${_diag(d, 1, 3)} m\n' : ''}'
              'भुजाएँ: $sidesTxt'
          : 'Area [$groupTag]:\n${g.areaText}\n'
              '${g.sides.length == 4 ? 'Diagonals: ${_diag(d, 0, 2)} m, ${_diag(d, 1, 3)} m\n' : ''}'
              'Sides: $sidesTxt',
    );
  }
  if (has(
      r'rtk|fix|signal|gnss|satell|health|ntrip|cors|disconnect|usb|सिग्नल|सैटेलाइट|फिक्स|नेटवर्क|बेस|कनेक्ट|हट')) {
    final guide = hi
        ? '\n• CORS कब जोड़ें: जब रोवर पर कम से कम 8-10 सैटेलाइट आ जाएं और 3D Fix दिखने लगे।'
            '\n• CORS/नेट हटने पर: 10-15 सेकंड इंतज़ार करें (ऑटो-रीकनेक्ट चलेगा); जब तक दोबारा RTK Fixed न हो, कोने का पॉइंट सेव न करें।'
            '\n• USB/BT हटने पर: केबल/पावर जाँचें, जुड़ते ही 460800 baud पर डेटा फिर शुरू हो जाएगा।'
        : '\n• When to connect CORS: Once 8-10+ satellites lock with a 3D fix.'
            '\n• If CORS drops: Wait 10-15s for auto-reconnect; pause high-precision shots until RTK Fixed returns.'
            '\n• If USB/BT drops: Re-seat cable/power; stream resumes at 460800 baud.';
    return Reply('${gnss()}$guide', d.ntrip ? null : 'ntrip');
  }
  return Reply(
    hi
        ? 'सुपर ऑफ़लाइन अमीन AI: पूछें — रकबा/कट्ठा-धूर ("15 डिसमिल में कितना कट्ठा"), फ्रंट-गहराई ("5 डिसमिल 40 फीट फ्रंट"), बंटवारा ("3 भाई"), सैटेलाइट/CORS गाइड, क्वालिटी चेक या DXF एक्सपोर्ट।'
        : 'Super Offline Amin AI: Ask area/Kattha-Dhur ("15 dismil in kattha"), front-depth ("5 dismil 40 ft front"), partition ("3 shares"), satellite/CORS guide, quality check, or DXF export.',
  );
}

class CloudAnswerResult {
  const CloudAnswerResult({this.text, this.errorReason, this.action});
  final String? text;
  final String? errorReason;
  final String? action;
}

({String cleanText, String? action}) _extractStructuredAction(String rawText) {
  String? action;
  final keptLines = <String>[];
  for (final line in rawText.split('\n')) {
    final trimmed = line.trim();
    if (RegExp(r'^ACTION:STAKEOUT$', caseSensitive: false).hasMatch(trimmed)) {
      action ??= 'stakeout';
      continue;
    }
    if (RegExp(r'^ACTION:EXPORT_REPORT$', caseSensitive: false)
        .hasMatch(trimmed)) {
      action ??= 'export_report';
      continue;
    }
    keptLines.add(line);
  }
  return (cleanText: keptLines.join('\n').trim(), action: action);
}

List<String> _geminiModelCandidates() {
  final configured = SurveySettings.aiCloudModel.trim();
  final allowed = SurveySettings.geminiModelFallbacks;
  final selected = allowed.contains(configured)
      ? configured
      : SurveySettings.defaultGeminiModel;
  return [
    selected,
    for (final model in allowed)
      if (model != selected) model,
  ];
}

String _safeCloudHttpError(int statusCode, String body, String apiKey) {
  var message = '';
  try {
    final decoded = jsonDecode(body);
    if (decoded is Map) {
      final error = decoded['error'];
      if (error is Map && error['message'] is String) {
        message = (error['message'] as String).trim();
      }
    }
  } catch (_) {}
  if (apiKey.isNotEmpty) {
    message = message.replaceAll(apiKey, '[redacted]');
  }
  message = message.replaceAll(RegExp(r'[\r\n\t]+'), ' ').trim();
  if (message.length > 180) {
    message = '${message.substring(0, 180)}…';
  }
  return message.isEmpty ? 'HTTP $statusCode' : 'HTTP $statusCode: $message';
}

Future<CloudAnswerResult> cloudAnswerDetailed(
  String q,
  CopilotData rawData,
  String history, {
  Uint8List? mapSnapshotPng,
}) async {
  final hi = _isHindiQuery(q);
  final key = SurveySettings.aiApiKey.trim();
  if (key.isEmpty) {
    return CloudAnswerResult(
      errorReason: hi
          ? 'Cloud AI की API Key सेट नहीं है — इसलिए ऑफ़लाइन जवाब दिखाया गया है।'
          : 'Cloud AI API key is not configured — showing offline answer.',
    );
  }

  final d = scopeToSelectedBoundary(rawData, q);
  final pts = d.activeBoundaryPoints;
  final nms = d.activeBoundaryNames;
  final isClaude = key.startsWith('sk-ant-');
  final isOpenAi = key.startsWith('sk-') && !isClaude;
  final isGemini = !isClaude && !isOpenAi;

  final g = Geometry(d);
  final langRule = hi ? 'simple Hindi (Devanagari)' : 'clear English';
  final system =
      'You are a senior land surveyor and GNSS engineer working in Bihar. '
      'Reason carefully, then give only the conclusion and clear steps in $langRule. '
      'Use the given data and LOCAL RESULT numbers; do not recalculate them differently. '
      '1 Kattha = ${(SurveySettings.kathaSqFt / 435.6).toStringAsFixed(3)} Dismil = ${SurveySettings.kathaSqFt.toStringAsFixed(2)} sq.ft. Never invent measurements. '
      'If a map screenshot is attached, carefully read Devanagari/English Khesra plot numbers, '
      'parcel shapes, and adjacent plot numbers (chauhaddi). '
      'If the user wants to jump/zoom to a Khesra number, or open Stakeout / Export Report, '
      'add a final line with exactly one of: ACTION:STAKEOUT or ACTION:EXPORT_REPORT. '
      'For boundary disputes, say that an official amin measurement and records decide.';

  final p = [
    for (final x in pts) SurveyUnits.latLonToUtm(x.latitude, x.longitude)
  ];
  final user = '${jsonEncode({
        'boundary_group': d.boundaryGroupName,
        'points_east_north_m': [
          for (var i = 0; i < p.length; i++)
            [
              nms[i],
              (p[i][1] - p[0][1]).toStringAsFixed(3),
              (p[i][0] - p[0][0]).toStringAsFixed(3)
            ]
        ],
        'total_boundary_points': pts.length,
        'area': g.areaM2 == 0 ? null : g.areaText,
        'closure_m': g.closure,
        'rover': d.rover,
        'fix': d.status,
        'hrms_m': d.hrms,
        'satellites': d.sats,
        'pdop': d.pdop,
        'correction_age_s': d.diffAge,
        'ntrip': d.ntrip,
        'calibrated': d.calOn,
        'alerts': warnings(d, g),
        'has_map_snapshot': mapSnapshotPng != null,
      })}\nLOCAL RESULT: ${offlineAnswer(q, d).text}\n$history\nQuestion: $q';

  final imgB64 = mapSnapshotPng == null ? null : base64Encode(mapSnapshotPng);
  final hasImage = imgB64 != null && imgB64.isNotEmpty;
  final reqTimeout = Duration(seconds: hasImage ? 45 : 22);
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);

  try {
    if (isGemini) {
      final models = _geminiModelCandidates();
      var lastStatus = 0;
      var lastGeminiError = '';
      for (final model in models) {
        final req = await client.postUrl(Uri.parse(
          'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent',
        ));
        req.headers.contentType = ContentType.json;
        req.headers.set('x-goog-api-key', key);
        req.add(utf8.encode(jsonEncode({
          'system_instruction': {
            'parts': [
              {'text': system}
            ]
          },
          'contents': [
            {
              'role': 'user',
              'parts': [
                {'text': user},
                if (imgB64 != null)
                  {
                    'inline_data': {
                      'mime_type': 'image/png',
                      'data': imgB64,
                    }
                  },
              ],
            }
          ],
        })));
        final res = await req.close().timeout(reqTimeout);
        final bodyBytes =
            await res.fold<BytesBuilder>(BytesBuilder(), (b, chunk) {
          if (b.length + chunk.length > 1024 * 1024) {
            throw const FormatException('Cloud AI response exceeds 1 MiB');
          }
          b.add(chunk);
          return b;
        }).timeout(reqTimeout);
        lastStatus = res.statusCode;
        final responseBody =
            utf8.decode(bodyBytes.takeBytes(), allowMalformed: true);
        if (lastStatus != 200) {
          lastGeminiError = _safeCloudHttpError(lastStatus, responseBody, key);
          if (lastStatus == 400 ||
              lastStatus == 404 ||
              lastStatus == 429 ||
              lastStatus == 503) {
            continue;
          }
          return CloudAnswerResult(
            errorReason: hi
                ? 'Gemini API त्रुटि: $lastGeminiError — ऑफ़लाइन उत्तर दिखाया गया है।'
                : 'Gemini API error: $lastGeminiError — showing offline answer.',
          );
        }
        final j = jsonDecode(responseBody);
        final text =
            ((j['candidates']?[0]?['content']?['parts'] as List?) ?? const [])
                .map((part) => part['text'] ?? '')
                .join();
        if (text.trim().isEmpty) {
          return CloudAnswerResult(
            errorReason: hi
                ? 'Cloud AI से कोई उत्तर नहीं मिला — ऑफलाइन उत्तर दिखाया गया है।'
                : 'Cloud AI returned an empty response — offline result shown above.',
          );
        }
        final parsed = _extractStructuredAction(text);
        return CloudAnswerResult(text: parsed.cleanText, action: parsed.action);
      }
      final diagnostic =
          lastGeminiError.isEmpty ? 'HTTP $lastStatus' : lastGeminiError;
      return CloudAnswerResult(
        errorReason: hi
            ? 'Gemini के सभी उपलब्ध model असफल रहे ($diagnostic) — ऑफ़लाइन उत्तर दिखाया गया है।'
            : 'All Gemini model attempts failed ($diagnostic) — showing offline answer.',
      );
    }

    // Anthropic Claude, OpenRouter (sk-or- 5-model Vision/Text fallback), or OpenAI
    final isOpenRouter = key.startsWith('sk-or-');
    final configured = SurveySettings.aiCloudModel.trim();
    if (isOpenRouter) {
      final orModels = <String>[
        if (configured.contains('/') && !configured.contains('exp:free'))
          configured,
        if (imgB64 != null) ...const [
          'google/gemma-3-27b-it:free',
          'meta-llama/llama-3.2-11b-vision-instruct:free',
          'qwen/qwen2.5-vl-72b-instruct:free',
          'nvidia/nemotron-nano-12b-v2-vl:free',
          'openrouter/free',
        ] else ...const [
          'openrouter/free',
          'google/gemma-3-27b-it:free',
          'meta-llama/llama-3.3-70b-instruct:free',
          'deepseek/deepseek-chat-v3-0324:free',
        ],
      ];
      final visionAddon = imgB64 != null
          ? (hi
              ? '\n\nनक्शा विश्लेषण निर्देश: इस नक्शे की इमेज को ध्यान से देखकर (1) बीच के मुख्य खसरा नंबर, (2) उत्तर, दक्षिण, पूर्व और पश्चिम दिशा की चौहद्दी के प्लॉट नंबर, (3) प्लॉट की आकृति (आयताकार/त्रिभुजाकार/असमान), और (4) किसी अस्पष्ट देवनागरी/अंग्रेजी अंक की चेतावनी को साफ़ बिंदुओं में लिखें।'
              : '\n\nMap Analysis Rules: Carefully inspect the map screenshot and report (1) primary central Khesra numbers, (2) North/South/East/West chauhaddi neighbor plot numbers, (3) parcel shape, and (4) any ambiguous Devanagari/English digit warnings.')
          : '';
      var lastOrStatus = 0;
      var lastOrDetail = '';
      for (final model in orModels.toSet()) {
        final req = await client.postUrl(
          cloudAiUri(key),
        );
        req.headers.contentType = ContentType.json;
        req.headers.set('Authorization', 'Bearer $key');
        req.headers.set('HTTP-Referer', 'https://github.com');
        req.headers.set('X-Title', 'M.F PLUS Survey');
        req.add(utf8.encode(jsonEncode({
          'model': model,
          'max_tokens': 1400,
          'temperature': 0.2,
          'messages': [
            {'role': 'system', 'content': '$system$visionAddon'},
            {
              'role': 'user',
              'content': imgB64 == null
                  ? user
                  : [
                      {'type': 'text', 'text': user},
                      {
                        'type': 'image_url',
                        'image_url': {'url': 'data:image/png;base64,$imgB64'},
                      },
                    ],
            }
          ],
        })));
        final res = await req.close().timeout(const Duration(seconds: 28));
        final bodyBytes =
            await res.fold<BytesBuilder>(BytesBuilder(), (b, chunk) {
          if (b.length + chunk.length > 1024 * 1024) {
            throw const FormatException('Cloud AI response exceeds 1 MiB');
          }
          b.add(chunk);
          return b;
        }).timeout(const Duration(seconds: 28));
        lastOrStatus = res.statusCode;
        final rawBody = utf8.decode(bodyBytes.takeBytes());
        if (lastOrStatus == 400 ||
            lastOrStatus == 404 ||
            lastOrStatus == 429 ||
            lastOrStatus == 502 ||
            lastOrStatus == 503) {
          try {
            final errJson = jsonDecode(rawBody);
            lastOrDetail =
                (errJson['error']?['message'] ?? '').toString().trim();
          } catch (_) {}
          continue;
        }
        if (lastOrStatus != 200) {
          return CloudAnswerResult(
            errorReason: hi
                ? 'OpenRouter त्रुटि (HTTP $lastOrStatus) — कृपया API Key जाँचें। ऊपर ऑफ़लाइन जवाब दिया गया है।'
                : 'OpenRouter error (HTTP $lastOrStatus) — check API key. Offline result shown above.',
          );
        }
        final j = jsonDecode(rawBody);
        final text =
            (j['choices']?[0]?['message']?['content'] ?? '').toString();
        if (text.trim().isEmpty) continue;
        final parsed = _extractStructuredAction(text);
        return CloudAnswerResult(
          text: parsed.cleanText,
          action: parsed.action,
        );
      }
      final detailHint = lastOrDetail.isNotEmpty ? ' ($lastOrDetail)' : '';
      return CloudAnswerResult(
        errorReason: hi
            ? 'OpenRouter के सभी मुफ़्त मॉडल अभी व्यस्त हैं (HTTP $lastOrStatus)$detailHint — ऊपर ऑफ़लाइन उत्तर दिया गया है।'
            : 'All OpenRouter free models are currently busy (HTTP $lastOrStatus)$detailHint — offline result shown above.',
      );
    }

    final Uri uri;
    final Map<String, Object?> payload;
    final req = await client.postUrl(
      uri = cloudAiUri(key),
    );
    req.headers.contentType = ContentType.json;
    if (isClaude) {
      final model = cloudAiModel(key, configured);
      req.headers.set('x-api-key', key);
      req.headers.set('anthropic-version', '2023-06-01');
      payload = {
        'model': model,
        'max_tokens': 4096,
        'system': system,
        'messages': [
          {
            'role': 'user',
            'content': imgB64 == null
                ? user
                : [
                    {
                      'type': 'image',
                      'source': {
                        'type': 'base64',
                        'media_type': 'image/png',
                        'data': imgB64,
                      },
                    },
                    {'type': 'text', 'text': user},
                  ],
          }
        ],
      };
    } else {
      final model = cloudAiModel(key, configured);
      req.headers.set('Authorization', 'Bearer $key');
      payload = {
        'model': model,
        cloudAiTokenField(key): 4096,
        'messages': [
          {'role': 'system', 'content': system},
          {
            'role': 'user',
            'content': imgB64 == null
                ? user
                : [
                    {'type': 'text', 'text': user},
                    {
                      'type': 'image_url',
                      'image_url': {'url': 'data:image/png;base64,$imgB64'},
                    },
                  ],
          }
        ],
      };
    }
    assert(uri.hasScheme);
    req.add(utf8.encode(jsonEncode(payload)));

    final res = await req.close().timeout(const Duration(seconds: 25));
    final bodyBytes = await res.fold<BytesBuilder>(BytesBuilder(), (b, chunk) {
      if (b.length + chunk.length > 1024 * 1024) {
        throw const FormatException('Cloud AI response exceeds 1 MiB');
      }
      b.add(chunk);
      return b;
    }).timeout(const Duration(seconds: 25));
    final body = utf8.decode(bodyBytes.takeBytes());
    if (res.statusCode != 200) {
      return CloudAnswerResult(
        errorReason: hi
            ? 'Cloud AI में समस्या आई (HTTP ${res.statusCode}) — कृपया API Key या कोटा जाँचें। ऊपर ऑफ़लाइन जवाब दिया गया है।'
            : 'Cloud AI error (HTTP ${res.statusCode}) — check API key or quota. Offline result shown above.',
      );
    }
    final j = jsonDecode(body);
    final text = isClaude
        ? ((j['content'] as List?) ?? const [])
            .whereType<Map>()
            .where((part) => part['type'] == 'text')
            .map((part) => part['text'] ?? '')
            .join()
        : ((j['choices']?[0]?['message']?['content'] as String?) ?? '');
    if (text.trim().isEmpty) {
      return CloudAnswerResult(
        errorReason: hi
            ? 'Cloud AI से कोई उत्तर नहीं मिला — ऑफलाइन उत्तर दिखाया गया है।'
            : 'Cloud AI returned an empty response — offline result shown above.',
      );
    }
    final parsed = _extractStructuredAction(text);
    return CloudAnswerResult(text: parsed.cleanText, action: parsed.action);
  } on TimeoutException {
    return CloudAnswerResult(
      errorReason: hi
          ? 'Cloud AI समय समाप्त (Timeout) — ऑफलाइन उत्तर दिखाया गया है।'
          : 'Cloud AI timed out — showing offline result above.',
    );
  } on SocketException {
    return CloudAnswerResult(
      errorReason: hi
          ? 'इंटरनेट उपलब्ध नहीं (Offline) — ऑफलाइन सर्वे इंजन का उत्तर दिखाया गया है।'
          : 'Device is offline — showing offline survey engine result above.',
    );
  } catch (e) {
    return CloudAnswerResult(
      errorReason: hi
          ? 'Cloud AI विफल ($e) — ऑफलाइन उत्तर दिखाया गया है।'
          : 'Cloud AI unavailable ($e) — showing offline result above.',
    );
  } finally {
    client.close(force: true);
  }
}

/// Backward-compatible wrapper returning null on failure.
Future<String?> cloudAnswer(
  String q,
  CopilotData d,
  String history, {
  Uint8List? mapSnapshotPng,
}) async =>
    (await cloudAnswerDetailed(
      q,
      d,
      history,
      mapSnapshotPng: mapSnapshotPng,
    ))
        .text;

class AiRobotChatAvatar extends StatelessWidget {
  final double size;
  const AiRobotChatAvatar({super.key, this.size = 36});
  @override
  Widget build(BuildContext context) => SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _AiRobotChatPainter()));
}

class _AiRobotChatPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size s) {
    final c = Offset(s.width * 0.5, s.height * 0.48), r = s.width * 0.44;
    canvas.drawCircle(
        c,
        r,
        Paint()
          ..shader = const LinearGradient(
                  colors: [Color(0xFF40C4FF), Color(0xFF0277BD)])
              .createShader(Rect.fromCircle(center: c, radius: r)));
    canvas.drawPath(
        Path()
          ..moveTo(s.width * 0.62, s.height * 0.82)
          ..lineTo(s.width * 0.88, s.height * 0.94)
          ..lineTo(s.width * 0.80, s.height * 0.68)
          ..close(),
        Paint()..color = const Color(0xFF0288D1));
    canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromCenter(
                center: Offset(s.width * 0.5, s.height * 0.47),
                width: s.width * 0.56,
                height: s.height * 0.44),
            Radius.circular(s.width * 0.22)),
        Paint()..color = Colors.white);
    canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromCenter(
                center: Offset(s.width * 0.5, s.height * 0.48),
                width: s.width * 0.44,
                height: s.height * 0.26),
            Radius.circular(s.width * 0.11)),
        Paint()..color = const Color(0xFF0D1B2A));
    for (final x in [s.width * 0.39, s.width * 0.61]) {
      canvas.drawCircle(Offset(x, s.height * 0.49), s.width * 0.065,
          Paint()..color = const Color(0xFF00E5FF));
      canvas.drawCircle(Offset(x, s.height * 0.49), s.width * 0.03,
          Paint()..color = Colors.white);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class CopilotVoiceService {
  static const _ch = MethodChannel('mfplus/voice');
  static Future<String?> listenOnce() async {
    try {
      final r = (await _ch.invokeMethod<String>('listen'))?.trim();
      return (r == null || r.isEmpty) ? null : r;
    } catch (_) {
      return null;
    }
  }
}

class CopilotSheet extends StatefulWidget {
  const CopilotSheet({
    super.key,
    required this.read,
    required this.speak,
    required this.onAction,
    this.captureMapPng,
    this.initialQuery,
  });

  final CopilotData Function() read;
  final void Function(String) speak;
  final void Function(String) onAction;
  final Future<Uint8List?> Function()? captureMapPng;
  final String? initialQuery;

  @override
  State<CopilotSheet> createState() => _CopilotSheetState();
}

typedef _CopilotChatItem = ({String text, String badge, String? action});

class _CopilotSheetState extends State<CopilotSheet> {
  static final List<_CopilotChatItem> _sessionChat = <_CopilotChatItem>[];
  static final List<PendingAiTask> _pendingTasks = <PendingAiTask>[];
  static String? _chatProject;
  static bool _pendingLoaded = false;

  final _input = TextEditingController();
  List<_CopilotChatItem> get _chat => _sessionChat;
  bool _busy = false, _tts = false, _syncingPending = false;
  String? _selectedGroupName;
  Timer? _autoHealTimer;

  @override
  void initState() {
    super.initState();
    _autoHealTimer = Timer.periodic(
      const Duration(seconds: 12),
      (_) => unawaited(_drainPendingTasks()),
    );
    final project = widget.read().projectId;
    if (_chatProject != project) _sessionChat.clear();
    _chatProject = project;
    unawaited(_restorePending());
    final iq = widget.initialQuery?.trim();
    if (iq != null && iq.isNotEmpty)
      WidgetsBinding.instance.addPostFrameCallback((_) => _ask(iq));
  }

  @override
  void dispose() {
    _autoHealTimer?.cancel();
    _input.dispose();
    super.dispose();
  }

  Future<void> _restorePending() async {
    final prefs = await SharedPreferences.getInstance();
    if (!_pendingLoaded) {
      _pendingLoaded = true;
      _pendingTasks.insertAll(0, loadPendingAi(prefs));
    }
    if (mounted) setState(() {});
    await _drainPendingTasks();
  }

  Future<void> _savePending() async =>
      savePendingAi(await SharedPreferences.getInstance(), _pendingTasks);

  void _appendChat(_CopilotChatItem item) {
    _sessionChat.add(item);
    if (_sessionChat.length > 40) {
      _sessionChat.removeRange(0, _sessionChat.length - 40);
    }
  }

  bool _isTransientNetworkFailure(String? reason) {
    if (reason == null) return false;
    final r = reason.toLowerCase();
    return r.contains('offline') ||
        r.contains('timeout') ||
        r.contains('socket') ||
        r.contains('429') ||
        r.contains('503') ||
        r.contains('इंटरनेट') ||
        r.contains('समय समाप्त');
  }

  Future<void> _drainPendingTasks() async {
    if (_syncingPending || _busy || _pendingTasks.isEmpty) return;
    if (!SurveySettings.aiCloudEnabled ||
        SurveySettings.aiApiKey.trim().isEmpty) {
      return;
    }
    _syncingPending = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      while (_pendingTasks.isNotEmpty && mounted) {
        final raw = widget.read();
        final consentKey =
            aiConsentKey(raw.projectId, SurveySettings.aiApiKey.trim());
        if (!(prefs.getBool(consentKey) ?? false)) break;
        final groups = extractBoundaryGroups(raw);
        final i = _pendingTasks.indexWhere((t) =>
            t.projectId == raw.projectId &&
            (t.group == null || groups.any((g) => g.name == t.group)));
        if (i < 0) break;
        final task = _pendingTasks[i];
        var data = groups.isEmpty ? raw : scopeToSelectedBoundary(raw);
        for (final g in groups.where((g) => g.name == task.group)) {
          data =
              raw.withBoundary(pts: g.points, nms: g.names, groupName: g.name);
        }
        final res = await cloudAnswerDetailed(task.query, data, task.history,
            mapSnapshotPng: task.snapshot);
        if (res.text != null) {
          if (!_pendingTasks.remove(task)) break;
          await _savePending();
          final hi = _isHindiQuery(task.query);
          final prefix = hi
              ? '🔄 इंटरनेट जुड़ते ही अधूरा सवाल पूरा किया गया (${task.query}):\n'
              : '🔄 Auto-completed after reconnecting (${task.query}):\n';
          final item = (
            text: '$prefix${res.text!}',
            badge: 'AUTONOMOUS SYNCED AI',
            action: res.action,
          );
          if (mounted) {
            setState(() => _appendChat(item));
            if (_tts) widget.speak(res.text!);
          } else {
            _appendChat(item);
          }
        } else {
          break;
        }
      }
    } finally {
      _syncingPending = false;
    }
  }

  CopilotData _scopedData(CopilotData raw) {
    final groups = extractBoundaryGroups(raw);
    if (groups.isEmpty) return raw;
    if (_selectedGroupName == null) return scopeToSelectedBoundary(raw);
    final match = groups.where((g) => g.name == _selectedGroupName);
    if (match.isEmpty) return scopeToSelectedBoundary(raw);
    final g = match.first;
    return raw.withBoundary(pts: g.points, nms: g.names, groupName: g.name);
  }

  Future<void> _ask(String q, {bool forceVision = false}) async {
    if (q.trim().isEmpty || _busy) return;
    final teachMatch = RegExp(
      r'(?:सुधारो|सिखाओ|train|fix)\s*([०-९0-9]{1,5})\s*(?:को|->|=|to)\s*([०-९0-9]{1,5})',
      caseSensitive: false,
    ).firstMatch(q.trim());
    if (teachMatch != null) {
      final wrongNum = teachMatch.group(1)!;
      final rightNum = teachMatch.group(2)!;
      _input.clear();
      await KhesraSearchEngine.teachCorrection(wrongNum, rightNum);
      if (!mounted) return;
      setState(() {
        _appendChat((text: q, badge: 'YOU', action: null));
        _appendChat((
          text:
              '✅ सीख लिया और स्थायी मेमोरी में सेव कर दिया: अब "$wrongNum" की जगह "$rightNum" पहचाना जाएगा। अब Search में "$rightNum" खोजें।',
          badge: 'AI TRAINED MEMORY',
          action: null,
        ));
      });
      return;
    }
    _input.clear();
    setState(() {
      _busy = true;
      _appendChat((text: q, badge: 'YOU', action: null));
    });
    final data = _scopedData(widget.read());
    final local = offlineAnswer(q, data);
    final history = _chat.reversed
        .skip(1)
        .take(4)
        .toList()
        .reversed
        .map((m) => '${m.badge}: ${m.text}')
        .join('\n');
    setState(() => _appendChat(
        (text: local.text, badge: 'OFFLINE AI', action: local.action)));

    CloudAnswerResult? cloud;
    final wantCloud = forceVision || needsCloud(q);
    if (wantCloud &&
        SurveySettings.aiCloudEnabled &&
        SurveySettings.aiApiKey.trim().isNotEmpty) {
      final prefs = await SharedPreferences.getInstance();
      final consentKey =
          aiConsentKey(data.projectId, SurveySettings.aiApiKey.trim());
      var consent = prefs.getBool(consentKey) ?? false;
      if (!consent && mounted) {
        consent = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('Cloud AI Privacy Notice'),
                content: const SingleChildScrollView(
                  child: Text(
                      'For this project: if you continue, selected survey information (and map viewport screenshot when Vision AI is used) may be sent to the configured cloud AI provider, including point names, relative coordinates, survey measurements, GNSS/RTK status and recent chat context. Do not continue if this data must remain on this device.'),
                ),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('Not now')),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('Allow cloud AI')),
                ],
              ),
            ) ??
            false;
        if (consent) await prefs.setBool(consentKey, true);
      }
      if (consent) {
        Uint8List? snap;
        if ((forceVision || _wantsVisionMapRead(q)) &&
            widget.captureMapPng != null) {
          snap = await widget.captureMapPng!();
        }
        cloud = await cloudAnswerDetailed(
          q,
          data,
          history,
          mapSnapshotPng: snap,
        );
        if (cloud.text == null &&
            _isTransientNetworkFailure(cloud.errorReason) &&
            _pendingTasks.length < 5) {
          _pendingTasks.add(PendingAiTask(
            projectId: data.projectId,
            query: q,
            history: history,
            group: _selectedGroupName,
            snapshot: snap,
          ));
          await _savePending();
        }
      }
    } else if (forceVision &&
        (!SurveySettings.aiCloudEnabled ||
            SurveySettings.aiApiKey.trim().isEmpty)) {
      cloud = CloudAnswerResult(
        errorReason: _isHindiQuery(q)
            ? 'Vision AI के लिए Settings में Cloud AI चालू करें और API Key दर्ज करें।'
            : 'Enable Cloud AI and set an API key in Settings to use Vision AI.',
      );
    }

    if (!mounted) return;
    setState(() {
      _busy = false;
      if (cloud?.text != null) {
        final trained = KhesraSearchEngine.learnFromVisionResponse(
          cloud!.text!,
          center: data.rover
              ? data.points.isNotEmpty
                  ? data.points.last
                  : null
              : null,
        );
        final learnedNote = trained > 0
            ? '\n🧠 Vision AI ने इस नक्शे से $trained प्लॉट नंबर सीखकर ऑफ़लाइन मेमोरी में स्थायी सेव कर लिए हैं।'
            : '';
        _appendChat((
          text: '${cloud.text!}$learnedNote',
          badge: 'CLOUD + LOCAL HYBRID AI',
          action: cloud.action,
        ));
      } else if (cloud?.errorReason != null) {
        final queuedNote = _isTransientNetworkFailure(cloud?.errorReason)
            ? (_isHindiQuery(q)
                ? '\n⏳ यह सवाल ऑटो-सिंक कतार में सुरक्षित है — इंटरनेट आते ही AI खुद पूरा कर देगा।'
                : '\n⏳ Queued for autonomous sync — AI will complete this automatically once online.')
            : '';
        _appendChat((
          text: '${cloud!.errorReason!}$queuedNote',
          badge: 'OFFLINE STATUS',
          action: null,
        ));
      }
    });
    if (_tts) widget.speak(cloud?.text ?? local.text);
    if (_pendingTasks.isNotEmpty) {
      unawaited(_drainPendingTasks());
    }
  }

  @override
  Widget build(BuildContext context) {
    final raw = widget.read();
    final groups = extractBoundaryGroups(raw);
    final d = _scopedData(raw);
    final g = Geometry(d);
    final found = alerts(d, g);
    final chips = [
      if (widget.captureMapPng != null) 'नक्शा पढ़ें (Vision AI)',
      if (d.rover && d.fixQuality != 4) 'Why is RTK not Fixed?',
      if (g.areaM2 > 0) ...[
        'Plot Area & Sides',
        'Divide into 3 equal shares',
        'Full survey summary'
      ],
      'Survey Quality Check',
      'RTK Signal Diagnosis',
    ];
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.7,
        child: Column(children: [
          ListTile(
            title: const Text('AI Copilot'),
            subtitle: g.areaM2 == 0
                ? null
                : Text('Ready to divide ${g.kattha.toStringAsFixed(2)} Kattha'),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              if (_pendingTasks.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text('Sync ${_pendingTasks.length}',
                        style: const TextStyle(fontSize: 11)),
                  ),
                ),
              if (_chat.isNotEmpty)
                IconButton(
                  tooltip: 'Clear chat',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => setState(() {
                    _sessionChat.clear();
                    _pendingTasks.clear();
                    unawaited(_savePending());
                  }),
                ),
              IconButton(
                  tooltip: 'Read aloud',
                  icon: Icon(_tts
                      ? Icons.volume_up_outlined
                      : Icons.volume_off_outlined),
                  onPressed: () => setState(() => _tts = !_tts)),
            ]),
          ),
          if (groups.length > 1)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  const Text('Boundary: ',
                      style: TextStyle(fontSize: 12, color: Colors.white70)),
                  for (final grp in groups)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(grp.name,
                            style: const TextStyle(fontSize: 11)),
                        selected: (d.boundaryGroupName ?? groups.first.name) ==
                            grp.name,
                        onSelected: (_) =>
                            setState(() => _selectedGroupName = grp.name),
                      ),
                    ),
                ],
              ),
            ),
          Wrap(spacing: 6, children: [
            for (final chip in chips)
              ActionChip(
                label: Text(chip),
                onPressed: () => _ask(
                  chip == 'नक्शा पढ़ें (Vision AI)'
                      ? 'इस नक्शे में दिख रहे खसरा नंबर और चौहद्दी पढ़कर बताओ।'
                      : chip,
                  forceVision: chip == 'नक्शा पढ़ें (Vision AI)',
                ),
              ),
          ]),
          for (final a in found.take(2))
            ListTile(
              dense: true,
              leading: const Icon(Icons.error_outline),
              title: Text(a.text),
              trailing: a.action == null
                  ? null
                  : TextButton(
                      onPressed: () => widget.onAction(a.action!),
                      child: const Text('Fix')),
            ),
          Expanded(
            child: ListView(
                padding: const EdgeInsets.all(12),
                reverse: true,
                children: [
                  for (final m in _chat.reversed)
                    Card(
                      child: ListTile(
                        title: Text(m.badge,
                            style: const TextStyle(
                                fontSize: 11, fontWeight: FontWeight.bold)),
                        subtitle: SelectableText(m.text),
                        trailing: m.action == null
                            ? null
                            : TextButton(
                                onPressed: () => widget.onAction(m.action!),
                                child: const Text('Open')),
                      ),
                    ),
                ]),
          ),
          if (_busy) const LinearProgressIndicator(),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
            child: Row(children: [
              CircleAvatar(
                backgroundColor: const Color(0x2600E5FF),
                child: IconButton(
                  icon: const Icon(Icons.mic, color: const Color(0xFF00E5FF)),
                  tooltip: 'बोलकर पूछें',
                  onPressed: () async {
                    final sp = await CopilotVoiceService.listenOnce();
                    if (sp != null && mounted) {
                      _input.text = sp;
                      unawaited(_ask(sp));
                    }
                  },
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                  child: TextField(
                controller: _input,
                onSubmitted: _ask,
                decoration: InputDecoration(
                  isDense: true,
                  hintText:
                      'लिखें या बोलें: "खसरा 626 दिखाओ" / "721 गलत है सही 619 है"',
                  suffixIcon: IconButton(
                      icon: const Icon(Icons.send),
                      onPressed: () => _ask(_input.text)),
                ),
              )),
            ]),
          ),
        ]),
      ),
    );
  }
}
