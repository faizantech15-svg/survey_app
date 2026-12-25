import 'dart:io';
import 'dart:typed_data';

/// Per-page content and geospatial frame of a PDF.
class PdfPageInfo {
  PdfPageInfo(
      this.streams, this.mediaBox, this.viewport, this.geoText, this.rotate);
  final List<Uint8List> streams;
  final List<double> mediaBox; // [x0, y0, x1, y1], normalized
  final List<double>? viewport; // /VP /BBox, normalized
  final String geoText;
  final int rotate;
}

final _ref = RegExp(r'(\d+)\s+\d+\s+R\b');

List<double>? _box(String text, String key) {
  final m = RegExp('$key\\s*\\[([^\\]]*)\\]').firstMatch(text);
  if (m == null) return null;
  final v = m[1]!.trim().split(RegExp(r'\s+')).map(double.tryParse).toList();
  if (v.length != 4 || v.contains(null)) return null;
  final a = v[0]!, b = v[1]!, c = v[2]!, d = v[3]!;
  return [a < c ? a : c, b < d ? b : d, a < c ? c : a, b < d ? d : b];
}

/// Pages in document order; empty when the page tree cannot be resolved.
List<PdfPageInfo> readPdfPages(Uint8List bytes) {
  // Guard: avoid huge in-memory string copies on low-RAM field devices.
  if (bytes.length > 350 * 1024 * 1024) return <PdfPageInfo>[];
  final s = String.fromCharCodes(bytes);
  final dict = <int, String>{};
  final data = <int, (int, int)>{};
  var from = 0;
  for (final m in RegExp(r'(\d+)\s+\d+\s+obj(?![a-z])').allMatches(s)) {
    if (m.start < from) continue;
    var end = s.indexOf('endobj', m.end);
    if (end < 0) end = s.length;
    final id = int.parse(m[1]!);
    var body = s.substring(m.end, end);
    final st = body.indexOf('stream');
    if (st >= 0) {
      var a = m.end + st + 6;
      if (a < s.length && s[a] == '\r') a++;
      if (a < s.length && s[a] == '\n') a++;
      final b = s.indexOf('endstream', a);
      if (b < 0) continue;
      data[id] = (a, b);
      body = body.substring(0, st);
      end = b;
    }
    dict[id] = body;
    from = end;
  }

  Uint8List? stream(int id) {
    final range = data[id];
    if (range == null) return null;
    var (a, b) = range;
    final d = dict[id]!;
    while (b > a && (bytes[b - 1] == 10 || bytes[b - 1] == 13)) {
      b--;
    }
    final raw = Uint8List.sublistView(bytes, a, b);
    if (!d.contains('/Filter')) return raw;
    if (!d.contains('/FlateDecode')) return null;
    try {
      return Uint8List.fromList(zlib.decode(raw));
    } catch (_) {
      return null;
    }
  }

  // Objects packed in object streams (PDF 1.5+).
  for (final id in data.keys.toList()) {
    if (!dict[id]!.contains('/ObjStm')) continue;
    final raw = stream(id);
    final first =
        int.tryParse(RegExp(r'/First\s+(\d+)').firstMatch(dict[id]!)?[1] ?? '');
    if (raw == null || first == null || first > raw.length) continue;
    final text = String.fromCharCodes(raw);
    final head = text.substring(0, first).trim().split(RegExp(r'\s+'));
    for (var i = 0; i + 1 < head.length; i += 2) {
      final objId = int.tryParse(head[i]);
      final offA = int.tryParse(head[i + 1]);
      if (objId == null || offA == null) continue;
      final a = first + offA;
      final offB = i + 3 < head.length ? int.tryParse(head[i + 3]) : null;
      final b = offB != null ? first + offB : text.length;
      if (a < first || b < a || b > text.length) continue;
      dict[objId] = text.substring(a, b);
    }
  }

  int? refOf(String text, String key) => int.tryParse(
      RegExp('$key\\s+(\\d+)\\s+\\d+\\s+R\\b').firstMatch(text)?[1] ?? '');
  Iterable<int> refs(String text) =>
      _ref.allMatches(text).map((m) => int.parse(m[1]!));
  String expand(String t, int depth) => depth == 0
      ? t
      : t.replaceAllMapped(_ref, (m) {
          final d = dict[int.parse(m[1]!)];
          return d == null ? m[0]! : ' ${expand(d, depth - 1)} ';
        });

  String viewportText(String page) {
    final indirect = refOf(page, '/VP');
    if (indirect != null) return expand(dict[indirect] ?? '', 3);
    final at = page.indexOf(RegExp(r'/VP\s*\['));
    if (at < 0) return '';
    var depth = 0;
    for (var i = page.indexOf('[', at); i < page.length; i++) {
      if (page[i] == '[') depth++;
      if (page[i] == ']' && --depth == 0) {
        return expand(page.substring(at, i + 1), 3);
      }
    }
    return '';
  }

  final pages = <PdfPageInfo>[];
  final seen = <int>{};
  void walk(int id, List<double>? box, String resources, int rotate) {
    final d = dict[id];
    if (d == null || !seen.add(id)) return;
    final mediaBox = _box(d, '/MediaBox') ?? box;
    final res = d.contains('/Resources') ? d : resources;
    final rot =
        int.tryParse(RegExp(r'/Rotate\s+(-?\d+)').firstMatch(d)?[1] ?? '') ??
            rotate;
    final kids = RegExp(r'/Kids\s*\[([^\]]*)\]').firstMatch(d);
    if (kids != null) {
      for (final kid in refs(kids[1]!)) {
        walk(kid, mediaBox, res, rot);
      }
      return;
    }
    final contents = <int>[];
    final array = RegExp(r'/Contents\s*\[([^\]]*)\]').firstMatch(d);
    final single = refOf(d, '/Contents');
    if (array != null) {
      contents.addAll(refs(array[1]!));
    } else if (single != null) {
      contents.addAll(
          data.containsKey(single) ? [single] : refs(dict[single] ?? ''));
    }
    final joined = BytesBuilder();
    for (final c in contents) {
      final part = stream(c);
      if (part != null) {
        joined.add(part);
        joined.addByte(10);
      }
    }
    // Form XObjects used by this page.
    final resIndirect = refOf(res, '/Resources');
    final resText = resIndirect != null
        ? dict[resIndirect] ?? ''
        : res.substring(res.indexOf('/Resources').clamp(0, res.length));
    final candidates = <int>{for (final r in refs(resText)) r};
    final xo = refOf(resText, '/XObject');
    if (xo != null) candidates.addAll(refs(dict[xo] ?? ''));
    final streams = <Uint8List>[joined.takeBytes()];
    for (final c in candidates) {
      if (RegExp(r'/Subtype\s*/Form').hasMatch(dict[c] ?? '')) {
        final part = stream(c);
        if (part != null) streams.add(part);
      }
    }
    final vp = viewportText(d);
    pages.add(PdfPageInfo(streams, mediaBox ?? const [0, 0, 612, 792],
        _box(vp, '/BBox'), vp, rot % 360));
  }

  try {
    for (final d in dict.values.toList()) {
      if (RegExp(r'/Type\s*/Catalog').hasMatch(d)) {
        final root = refOf(d, '/Pages');
        if (root != null) {
          pages.clear();
          seen.clear();
          walk(root, null, '', 0);
        }
      }
    }
  } catch (_) {
    return <PdfPageInfo>[];
  }
  return pages;
}
