import 'dart:math';
import 'dart:ui';

class DxfData {
  final List<List<Offset>> lines;
  final double minX, minY, maxX, maxY;
  final List<DxfText> texts;
  DxfData(
    this.lines,
    this.minX,
    this.minY,
    this.maxX,
    this.maxY, [
    this.texts = const [],
  ]);
}

class DxfText {
  const DxfText(this.position, this.text);

  final Offset position;
  final String text;
}

/// ASCII DXF: LINE, LWPOLYLINE, POLYLINE/VERTEX, CIRCLE, ARC, POINT,
/// TEXT and MTEXT. Blocks/INSERT, hatch, binary DXF and DWG are unsupported.
DxfData parseDxf(String text) {
  final raw = text.split(RegExp(r'\r?\n'));
  final lines = <List<Offset>>[];
  final texts = <DxfText>[];
  var inEnt = false;
  var type = '';
  var g = <List<String>>[];
  List<Offset>? poly;
  var polyClosed = false;

  double? f(int c) {
    for (final e in g) {
      if (int.tryParse(e[0]) == c) return double.tryParse(e[1]);
    }
    return null;
  }

  List<Offset> arc(double cx, double cy, double r, double a0, double a1) {
    while (a1 <= a0) a1 += 360;
    final n = max(8, ((a1 - a0) / 7.5).ceil());
    return [
      for (var i = 0; i <= n; i++)
        Offset(cx + r * cos((a0 + (a1 - a0) * i / n) * pi / 180),
            cy + r * sin((a0 + (a1 - a0) * i / n) * pi / 180))
    ];
  }

  void flush() {
    if (!inEnt || type.isEmpty) return;
    if (type == 'LINE') {
      final a = f(10), b = f(20), c = f(11), d = f(21);
      if (a != null && b != null && c != null && d != null) {
        lines.add([Offset(a, b), Offset(c, d)]);
      }
    } else if (type == 'LWPOLYLINE') {
      final pts = <Offset>[];
      double? x;
      var closed = false;
      for (final e in g) {
        final c = int.tryParse(e[0]);
        if (c == 10) x = double.tryParse(e[1]);
        if (c == 20 && x != null) {
          final y = double.tryParse(e[1]);
          if (y != null) pts.add(Offset(x, y));
        }
        if (c == 70) closed = ((int.tryParse(e[1]) ?? 0) & 1) == 1;
      }
      if (closed && pts.isNotEmpty) pts.add(pts.first);
      if (pts.length > 1) lines.add(pts);
    } else if (type == 'CIRCLE') {
      final x = f(10), y = f(20), r = f(40);
      if (x != null && y != null && r != null) lines.add(arc(x, y, r, 0, 360));
    } else if (type == 'ARC') {
      final x = f(10), y = f(20), r = f(40), a0 = f(50), a1 = f(51);
      if (x != null && y != null && r != null && a0 != null && a1 != null) {
        lines.add(arc(x, y, r, a0, a1));
      }
    } else if (type == 'POINT') {
      final x = f(10), y = f(20);
      if (x != null && y != null) lines.add([Offset(x, y), Offset(x, y)]);
    } else if (type == 'TEXT' || type == 'MTEXT') {
      final x = f(10), y = f(20);
      final value = g
          .where((entry) => entry[0] == '1' || entry[0] == '3')
          .map((entry) => entry[1])
          .join();
      if (x != null && y != null && value.trim().isNotEmpty) {
        texts.add(DxfText(Offset(x, y), _cleanDxfText(value)));
      }
    } else if (type == 'POLYLINE') {
      poly = [];
      polyClosed = ((f(70) ?? 0).toInt() & 1) == 1;
    } else if (type == 'VERTEX') {
      final x = f(10), y = f(20);
      if (x != null && y != null) poly?.add(Offset(x, y));
    } else if (type == 'SEQEND') {
      if (poly != null && poly!.length > 1) {
        if (polyClosed) poly!.add(poly!.first);
        lines.add(poly!);
      }
      poly = null;
    }
  }

  for (var i = 0; i + 1 < raw.length; i += 2) {
    final code = raw[i].trim(), val = raw[i + 1].trim();
    if (code == '0') {
      flush();
      g = [];
      if (val == 'SECTION') {
        type = '';
      } else if (val == 'ENDSEC') {
        inEnt = false;
        type = '';
      } else {
        type = val;
      }
    } else if (code == '2' && type == '' && val == 'ENTITIES') {
      inEnt = true;
    } else {
      g.add([code, val]);
    }
  }
  flush();

  if (lines.isEmpty && texts.isEmpty) {
    throw 'DXF me koi supported entity nahi mili';
  }
  var minX = double.infinity, minY = double.infinity;
  var maxX = -double.infinity, maxY = -double.infinity;
  for (final l in lines) {
    for (final p in l) {
      minX = min(minX, p.dx); maxX = max(maxX, p.dx);
      minY = min(minY, p.dy); maxY = max(maxY, p.dy);
    }
  }
  for (final label in texts) {
    minX = min(minX, label.position.dx);
    maxX = max(maxX, label.position.dx);
    minY = min(minY, label.position.dy);
    maxY = max(maxY, label.position.dy);
  }
  return DxfData(lines, minX, minY, maxX, maxY, texts);
}

String _cleanDxfText(String value) => value
    .replaceAll(r'\P', ' ')
    .replaceAll(r'\~', ' ')
    .replaceAll(RegExp(r'\\[A-Za-z][^;]*;'), '')
    .replaceAll(RegExp(r'[{}]'), '')
    .replaceAll('%%d', '°')
    .replaceAll('%%p', '±')
    .replaceAll('%%c', 'Ø')
    .trim();
