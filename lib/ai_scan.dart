import 'dart:convert';
import 'dart:typed_data';

import 'package:latlong2/latlong.dart';

import 'ai_copilot.dart';

const String aiScanPrompt =
    'Read every Khesra (plot) number visible in the attached map screenshot, '
    'in Devanagari or English digits. Reply with only a JSON array such as '
    '[{"n":"1275","x":0.42,"y":0.31}], where x and y are the centre of the '
    'number as fractions 0..1 of image width and height. '
    'Reply [] if none are readable. Do not guess.';

class AiScanHit {
  const AiScanHit(this.raw, this.digits, this.x, this.y);
  final String raw, digits;
  final double x, y;
}

class AiScanPlace {
  const AiScanPlace(this.raw, this.digits, this.at);
  final String raw, digits;
  final LatLng at;
}

String asciiDigits(String text) => String.fromCharCodes(text
    .trim()
    .codeUnits
    .map((c) => c >= 0x0966 && c <= 0x096F ? c - 0x0966 + 48 : c));

List<AiScanHit> parseAiScan(String text) {
  final a = text.indexOf('['), b = text.lastIndexOf(']');
  if (a < 0 || b <= a) return const [];
  final Object? list;
  try {
    list = jsonDecode(text.substring(a, b + 1));
  } on FormatException {
    return const [];
  }
  if (list is! List) return const [];
  final out = <AiScanHit>[];
  final plot = RegExp(r'^\d{1,6}([/\-]\d{1,4})?$');
  for (final item in list) {
    if (item is! Map) continue;
    final raw = '${item['n']}'.trim(), x = item['x'], y = item['y'];
    final digits = asciiDigits(raw);
    if (!plot.hasMatch(digits) || x is! num || y is! num) continue;
    if (x < 0 || x > 1 || y < 0 || y > 1) continue;
    out.add(AiScanHit(raw, digits, x.toDouble(), y.toDouble()));
  }
  return out;
}

/// Sends the screenshot only: no survey points or project data.
Future<CloudAnswerResult> scanKhesraView(Uint8List png) => cloudAnswerDetailed(
    aiScanPrompt,
    CopilotData(
      points: const [],
      names: const [],
      rover: false,
      status: '',
      fixQuality: 0,
      sats: 0,
      hdop: 0,
      pdop: 0,
      hrms: null,
      diffAge: null,
      ntrip: false,
      calOn: false,
      dE: 0,
      dN: 0,
    ),
    '',
    mapSnapshotPng: png);
