import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:path_provider/path_provider.dart';

import 'cogo_tools.dart' show En;

typedef DxfLine = ({List<LatLng> pts, bool closed});

/// DXF R2000 with Unicode escape sequences, coordinates in UTM metres.
String buildDxf({
  required List<LatLng> points,
  required List<String> names,
  required List<double> alts,
  required List<DxfLine> boundaries,
  required List<LatLng> track,
}) {
  final sb = StringBuffer();
  final all = <LatLng>[
    ...points,
    ...track,
    for (final b in boundaries) ...b.pts
  ];
  var extent = 100.0;
  if (all.isNotEmpty) {
    final east = all.map((v) => En.of(v).e);
    final norths = all.map((v) => En.of(v).n);
    extent = math
        .max(
            1.0,
            math.max(
                east.reduce((a, b) => math.max(a, b).toDouble()) -
                    east.reduce((a, b) => math.min(a, b).toDouble()),
                norths.reduce((a, b) => math.max(a, b).toDouble()) -
                    norths.reduce((a, b) => math.min(a, b).toDouble())))
        .toDouble();
  }
  final textHeight = (extent * 0.004).clamp(0.8, 8.0).toDouble();
  void g(int code, Object v) => sb.write('$code\r\n$v\r\n');
  String f(double v) => v.toStringAsFixed(4);
  String dxfText(String value) => value.runes.map((r) {
        if (r >= 0x20 && r <= 0x7E) return String.fromCharCode(r);
        if (r <= 0xFFFF)
          return r'\U+' + r.toRadixString(16).toUpperCase().padLeft(4, '0');
        final v = r - 0x10000;
        final hi = 0xD800 + (v >> 10);
        final lo = 0xDC00 + (v & 0x3FF);
        return r'\U+' +
            hi.toRadixString(16).toUpperCase() +
            r'\U+' +
            lo.toRadixString(16).toUpperCase();
      }).join();
  void xyz(double e, double n, double z) {
    g(10, f(e));
    g(20, f(n));
    g(30, f(z));
  }

  g(0, 'SECTION');
  g(2, 'HEADER');
  g(9, r'$ACADVER');
  g(1, 'AC1015');
  g(0, 'ENDSEC');
  g(0, 'SECTION');
  g(2, 'TABLES');
  g(0, 'TABLE');
  g(2, 'LAYER');
  g(70, 4);
  const layers = {'POINTS': 1, 'LABELS': 7, 'BOUNDARY': 3, 'TRACK': 5};
  layers.forEach((name, color) {
    g(0, 'LAYER');
    g(2, name);
    g(70, 0);
    g(62, color);
    g(6, 'CONTINUOUS');
  });
  g(0, 'ENDTAB');
  g(0, 'ENDSEC');
  g(0, 'SECTION');
  g(2, 'ENTITIES');
  for (var i = 0; i < points.length; i++) {
    final p = En.of(points[i]);
    final z = i < alts.length ? alts[i] : 0.0;
    final name = dxfText((i < names.length ? names[i] : 'P${i + 1}')
        .replaceAll(RegExp(r'[\r\n\x00-\x08\x0B\x0C\x0E-\x1F]'), ' '));
    g(0, 'POINT');
    g(8, 'POINTS');
    xyz(p.e, p.n, z);
    final rows = [
      name,
      'E ${p.e.toStringAsFixed(3)}',
      'N ${p.n.toStringAsFixed(3)}',
      'Z ${z.toStringAsFixed(3)}',
    ];
    for (var k = 0; k < rows.length; k++) {
      g(0, 'TEXT');
      g(8, 'LABELS');
      xyz(p.e + textHeight * 0.65, p.n - textHeight * 1.15 * k, z);
      g(40, k == 0 ? textHeight : textHeight * 0.72);
      g(1, rows[k]);
    }
  }
  void poly(List<LatLng> pts, String layer, bool closed) {
    if (pts.length < 2) return;
    g(0, 'POLYLINE');
    g(8, layer);
    g(66, 1);
    xyz(0, 0, 0);
    g(70, closed ? 1 : 0);
    for (final q in pts) {
      final p = En.of(q);
      g(0, 'VERTEX');
      g(8, layer);
      xyz(p.e, p.n, 0);
    }
    g(0, 'SEQEND');
    g(8, layer);
  }

  for (final b in boundaries) {
    poly(b.pts, 'BOUNDARY', b.closed);
  }
  poly(track, 'TRACK', false);
  g(0, 'ENDSEC');
  g(0, 'EOF');
  return sb.toString();
}

/// Saves to Download/M.F_PLUS. Returns (shown path, file for the share sheet).
Future<({String shown, String share})> saveDxf(String name, String text) async {
  final safe = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  final bytes = Uint8List.fromList(ascii.encode(text));
  final tmp = File('${(await getTemporaryDirectory()).path}/$safe');
  await tmp.writeAsBytes(bytes, flush: true);
  final path = await const MethodChannel('mfplus/storage')
      .invokeMethod<String>('saveFile', {
    'name': safe,
    'bytes': bytes,
    'mime': 'application/octet-stream',
    'folder': 'M.F_PLUS',
  });
  if (path == null || path.isEmpty)
    throw const FileSystemException('Save failed');
  return (shown: path, share: tmp.path);
}
