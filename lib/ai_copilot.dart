import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:shared_preferences/shared_preferences.dart';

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
    this.boundaryPoints,
    this.boundaryNames,
    this.boundaryGroupName,
  });

  final List<LatLng> points;
  final List<String> names;
  final bool rover, ntrip, calOn;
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
  // Prefer primary survey boundary ('P') over Auto-Topo ('T') or COGO.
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
    var a = 0.0;
    for (var i = 0; i < n; i++) {
      final j = (i + 1) % n;
      a += (p[i][1] - p[0][1]) * (p[j][0] - p[0][0]) -
          (p[j][1] - p[0][1]) * (p[i][0] - p[0][0]);
      sides.add(dist(p[i], p[j]));
    }
    areaM2 = a.abs() / 2;
    crosses = SurveyAI.hasSelfIntersection(pts);
  }
  double areaM2 = 0;
  double? closure;
  bool crosses = false;
  final List<double> sides = [];
  final List<String> duplicates = [];

  double get sqft => areaM2 * 10.7639104167;
  double get dismil => sqft / 435.6;
  double get kattha => sqft / 1901.83;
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
  final String? action; // cogo | cal | dxf | ntrip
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
  // u = along the side, v = square to it.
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
        return lo;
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
      r'\b(bhai|batwara|rakba|kattha|katha|bigha|dhur|hissa|bhag|banto|janch|bataye|batao|kya|kyon|kyu|kaise)\b',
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
      r'(\d+)\s*(?:equal|share|shares|part|parts|brother|brothers|bhai|bhaiya|plot|plots|भाई|भाइयों|हिस्सा|हिस्से|हिस्सों|भाग|भागों|टुकड़े|टुकड़ों|बराबर)',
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

/// Questions that need reasoning go to the cloud; plain measurements stay local.
bool needsCloud(String q) {
  final norm = _normalizeHindiNumbers(q);
  final hasReason = RegExp(
    r'why|how|plan|dispute|troubleshoot|summar|advice|should|road|unequal|ratio|legal|क्यों|कैसे|विवाद|सलाह|रास्ता|कानूनी|\?.*\?',
    caseSensitive: false,
  ).hasMatch(norm);
  final hasLocal = RegExp(
    r'area|kattha|katha|dismil|bigha|dhur|side|closure|quality|divid|batwara|split|partition|share|bhai|calib|dxf|signal|rtk|fix|gnss|diagnos|health|रकबा|क्षेत्रफल|कठ्ठा|कट्ठा|डिसमिल|बीघा|धुर|भुजा|बंटवारा|बटवारा|भाई|हिस्स|भाग|सिग्नल|सैटेलाइट|जांच|जाँच|गुणवत्ता|कैलिब्रेशन|डीएक्सएफ|एक्सपोर्ट',
    caseSensitive: false,
  ).hasMatch(norm);
  return hasReason || !hasLocal;
}

Reply offlineAnswer(String q, CopilotData rawData) {
  final d = scopeToSelectedBoundary(rawData, q);
  final g = Geometry(d);
  final pts = d.activeBoundaryPoints;
  final nms = d.activeBoundaryNames;
  final groupTag = d.boundaryGroupName ?? 'Selected Boundary';
  final hi = _isHindiQuery(q);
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
    return Reply(
      hi
          ? '[$groupTag] $n बराबर हिस्से — प्रत्येक ${(g.kattha / n).toStringAsFixed(3)} कट्ठा '
              '(${(g.dismil / n).toStringAsFixed(2)} डिसमिल)।\n'
              'भुजा ${nms[0]} से ${nms[1]} पर सीधी बाँट रेखा (${nms[0]} से दूरी): '
              '${cuts.map((c) => '${c.toStringAsFixed(3)} m').join(', ')}\n'
              'पॉइंट लगाने से पहले रास्ता और रकबा ज़रूर जाँच लें।'
          : '[$groupTag] $n equal shares, each ${(g.kattha / n).toStringAsFixed(3)} Kattha '
              '(${(g.dismil / n).toStringAsFixed(2)} Dismil).\n'
              'Cut lines square to side ${nms[0]}→${nms[1]}, measured from ${nms[0]} along it: '
              '${cuts.map((c) => '${c.toStringAsFixed(3)} m').join(', ')}.\n'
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
      r'area|kattha|katha|dismil|bigha|dhur|side|rakba|रकबा|क्षेत्रफल|कठ्ठा|कट्ठा|डिसमिल|बीघा|धुर|भुजा')) {
    if (g.areaM2 == 0) {
      return Reply(hi
          ? 'कृपया $groupTag में कम से कम 3 कोने के पॉइंट रिकॉर्ड करें।'
          : 'Record at least 3 boundary points in $groupTag first.');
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
      r'rtk|fix|signal|gnss|satell|health|ntrip|cors|सिग्नल|सैटेलाइट|फिक्स|नेटवर्क|बेस')) {
    final why = d.fixQuality == 4
        ? ''
        : (hi
            ? '\nRTK Fixed पाने के लिए: खुले आसमान में रहें, NTRIP चालू रखें और करेक्शन एज 10 सेकंड से कम रखें।'
            : '\nTo get Fixed: open sky, away from walls and trees, NTRIP connected, correction age under 10 s.');
    return Reply('${gnss()}$why', d.ntrip ? null : 'ntrip');
  }
  return Reply(
    hi
        ? 'ऑफलाइन AI में पूछें: रकबा व भुजाएं, RTK सिग्नल जांच, क्वालिटी चेक, बंटवारा (जैसे "3 भाई"), कैलिब्रेशन, DXF एक्सपोर्ट।'
        : 'Offline AI can answer: area and sides, RTK diagnosis, quality and closure check, plot division (e.g. "3 भाई" / "3 shares"), calibration, DXF export.',
  );
}

class CloudAnswerResult {
  const CloudAnswerResult({this.text, this.errorReason});
  final String? text;
  final String? errorReason;
}

Future<CloudAnswerResult> cloudAnswerDetailed(
  String q,
  CopilotData rawData,
  String history,
) async {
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
  final claude = key.startsWith('sk-ant-');
  final base = claude ? 'https://api.anthropic.com/v1' : '';
  final model = claude
      ? (SurveySettings.aiCloudModel.startsWith('claude-')
          ? SurveySettings.aiCloudModel
          : 'claude-3-5-haiku-latest')
      : 'gemini-3.5-flash-lite';
  final g = Geometry(d);
  final langRule = hi ? 'simple Hindi (Devanagari)' : 'clear English';
  final system =
      'You are a senior land surveyor and GNSS engineer working in Bihar. '
      'Reason carefully, then give only the conclusion and clear steps in $langRule. '
      'Use the given data and LOCAL RESULT numbers; do not recalculate them differently. '
      '1 Kattha = 4.366 Dismil = 1901.83 sq.ft. Never invent measurements. '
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
      })}\nLOCAL RESULT: ${offlineAnswer(q, d).text}\n$history\nQuestion: $q';
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final gemini = base.isEmpty;
    final req = await client.postUrl(Uri.parse(gemini
        ? 'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent'
        : '$base/messages'));
    req.headers.contentType = ContentType.json;
    if (gemini) {
      req.headers.set('x-goog-api-key', key);
    } else {
      req.headers.set('x-api-key', key);
      req.headers.set('anthropic-version', '2023-06-01');
    }
    req.add(utf8.encode(jsonEncode(gemini
        ? {
            'system_instruction': {
              'parts': [
                {'text': system}
              ]
            },
            'contents': [
              {
                'role': 'user',
                'parts': [
                  {'text': user}
                ]
              }
            ],
          }
        : {
            'model': model,
            'max_tokens': 1024,
            'system': system,
            'messages': [
              {'role': 'user', 'content': user}
            ],
          })));
    final res = await req.close().timeout(const Duration(seconds: 25));
    final bodyBytes = await res.fold<BytesBuilder>(BytesBuilder(), (b, chunk) {
      if (b.length + chunk.length > 1024 * 1024)
        throw const FormatException('Cloud AI response exceeds 1 MiB');
      b.add(chunk);
      return b;
    }).timeout(const Duration(seconds: 25));
    final body = utf8.decode(bodyBytes.takeBytes());
    if (res.statusCode != 200) {
      return CloudAnswerResult(
        errorReason: hi
            ? 'Cloud AI में समस्या आई (HTTP ${res.statusCode}) — कृपया API Key या इंटरनेट जाँचें। ऊपर ऑफ़लाइन जवाब दिया गया है।'
            : 'Cloud AI error (HTTP ${res.statusCode}) — check API key or quota. Offline result shown above.',
      );
    }
    final j = jsonDecode(body);
    final text = !gemini
        ? ((j['content'] as List?) ?? const [])
            .whereType<Map>()
            .map((part) => part['text'] ?? '')
            .join()
        : ((j['candidates']?[0]?['content']?['parts'] as List?) ?? const [])
            .map((part) => part['text'] ?? '')
            .join();
    if (text.trim().isEmpty) {
      return CloudAnswerResult(
        errorReason: hi
            ? 'Cloud AI से कोई उत्तर नहीं मिला — ऑफलाइन उत्तर दिखाया गया है।'
            : 'Cloud AI returned an empty response — offline result shown above.',
      );
    }
    return CloudAnswerResult(text: text.trim());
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
Future<String?> cloudAnswer(String q, CopilotData d, String history) async =>
    (await cloudAnswerDetailed(q, d, history)).text;

class CopilotSheet extends StatefulWidget {
  const CopilotSheet(
      {super.key,
      required this.read,
      required this.speak,
      required this.onAction});
  final CopilotData Function() read;
  final void Function(String) speak;
  final void Function(String) onAction;
  @override
  State<CopilotSheet> createState() => _CopilotSheetState();
}

class _CopilotSheetState extends State<CopilotSheet> {
  final _input = TextEditingController();
  final List<({String text, String badge, String? action})> _chat = [];
  bool _busy = false, _tts = false;
  String? _selectedGroupName;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  CopilotData _scopedData(CopilotData raw) {
    final groups = extractBoundaryGroups(raw);
    if (groups.isEmpty) return raw;
    final chosen = _selectedGroupName == null
        ? scopeToSelectedBoundary(raw)
        : () {
            final match = groups.where((g) => g.name == _selectedGroupName);
            if (match.isEmpty) return scopeToSelectedBoundary(raw);
            final g = match.first;
            return raw.withBoundary(
                pts: g.points, nms: g.names, groupName: g.name);
          }();
    return chosen;
  }

  Future<void> _ask(String q) async {
    if (q.trim().isEmpty || _busy) return;
    _input.clear();
    setState(() {
      _busy = true;
      _chat.add((text: q, badge: 'YOU', action: null));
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
    setState(() => _chat
        .add((text: local.text, badge: 'OFFLINE AI', action: local.action)));
    CloudAnswerResult? cloud;
    if (needsCloud(q) &&
        SurveySettings.aiCloudEnabled &&
        SurveySettings.aiApiKey.trim().isNotEmpty) {
      final prefs = await SharedPreferences.getInstance();
      var consent = prefs.getBool('ai_cloud_privacy_consent_v1') ?? false;
      if (!consent && mounted) {
        consent = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('Cloud AI Privacy Notice'),
                content: const SingleChildScrollView(
                  child: Text(
                      'If you continue, selected survey information may be sent to the configured cloud AI provider, including point names, relative coordinates, survey measurements, GNSS/RTK status and recent chat context. Do not continue if this data must remain on this device.'),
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
        if (consent) await prefs.setBool('ai_cloud_privacy_consent_v1', true);
      }
      if (consent) cloud = await cloudAnswerDetailed(q, data, history);
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (cloud?.text != null) {
        _chat.add((
          text: cloud!.text!,
          badge: 'CLOUD + LOCAL HYBRID AI',
          action: null
        ));
      } else if (cloud?.errorReason != null) {
        _chat.add(
            (text: cloud!.errorReason!, badge: 'OFFLINE STATUS', action: null));
      }
    });
    if (_tts) widget.speak(cloud?.text ?? local.text);
  }

  @override
  Widget build(BuildContext context) {
    final raw = widget.read();
    final groups = extractBoundaryGroups(raw);
    final d = _scopedData(raw);
    final g = Geometry(d);
    final found = alerts(d, g);
    final chips = [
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
              IconButton(
                  tooltip: 'Read aloud',
                  icon: Icon(_tts ? Icons.volume_up_outlined : Icons.volume_off_outlined),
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
              ActionChip(label: Text(chip), onPressed: () => _ask(chip)),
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
            padding: const EdgeInsets.all(8),
            child: TextField(
              controller: _input,
              onSubmitted: _ask,
              decoration: InputDecoration(
                hintText: 'Ask about this survey',
                suffixIcon: IconButton(
                    icon: const Icon(Icons.send),
                    onPressed: () => _ask(_input.text)),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}
