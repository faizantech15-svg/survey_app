import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfx/pdfx.dart';
import 'package:share_plus/share_plus.dart';
import 'dxf.dart';
import 'nmea.dart';
import 'utm.dart';

class MapPoint {
  final String name, src;
  final double e, n;
  MapPoint(this.name, this.e, this.n, this.src);
}

Offset _cmul(Offset a, Offset b) =>
    Offset(a.dx * b.dx - a.dy * b.dy, a.dx * b.dy + a.dy * b.dx);
Offset _cdiv(Offset a, Offset b) {
  final d = b.dx * b.dx + b.dy * b.dy;
  return Offset((a.dx * b.dx + a.dy * b.dy) / d, (a.dy * b.dx - a.dx * b.dy) / d);
}

class MapPage extends StatefulWidget {
  final GnssFix fix;
  const MapPage({super.key, required this.fix});
  @override
  State<MapPage> createState() => _MapPageState();
}

class _MapPageState extends State<MapPage> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  final tc = TransformationController();
  final zone = TextEditingController(text: '45');
  final pts = <MapPoint>[];
  Size size = Size.zero;
  Widget? bg;
  bool isImage = false, fitPending = false;
  late Offset Function(double, double) toPx;
  late Offset Function(Offset) toWorld;
  Offset? pending;
  int calStep = 0;
  Offset? calP1, calW1;
  String info = '';

  Future<void> _open() async {
    final r = await FilePicker.platform.pickFiles(
        type: FileType.custom, allowedExtensions: ['jpg', 'jpeg', 'png', 'pdf', 'dxf']);
    final path = r?.files.single.path;
    if (path == null) return;
    final ext = path.split('.').last.toLowerCase();
    try {
      if (ext == 'dxf') {
        _loadDxf(path);
      } else if (ext == 'pdf') {
        await _loadImage(await _renderPdf(path));
      } else {
        await _loadImage(await File(path).readAsBytes());
      }
    } catch (e) {
      setState(() => info = 'Error: $e');
    }
  }

  Future<Uint8List> _renderPdf(String path) async {
    final doc = await PdfDocument.openFile(path);
    final page = await doc.getPage(1);
    final img = await page.render(
        width: page.width * 2, height: page.height * 2,
        format: PdfPageImageFormat.png, backgroundColor: '#FFFFFF');
    await page.close();
    await doc.close();
    return img!.bytes;
  }

  Future<void> _loadImage(Uint8List bytes) async {
    final img = await decodeImageFromList(bytes);
    final h = img.height.toDouble();
    setState(() {
      size = Size(img.width.toDouble(), h);
      bg = Image.memory(bytes, width: size.width, height: size.height, fit: BoxFit.fill);
      toWorld = (p) => Offset(p.dx, h - p.dy);
      toPx = (e, n) => Offset(e, h - n);
      isImage = true;
      _reset('Image loaded (pixel coords). Calibrate karo to real E/N milenge.');
    });
  }

  void _loadDxf(String path) {
    final bytes = File(path).readAsBytesSync();
    final text = utf8.decode(bytes, allowMalformed: true);
    if (text.startsWith('AutoCAD Binary DXF')) throw 'Binary DXF supported nahi, ASCII DXF save karo';
    final d = parseDxf(text);
    final w = d.maxX - d.minX, h = d.maxY - d.minY;
    final s = 1000 / max(max(w, h), 1e-9);
    const pad = 20.0;
    final Offset Function(double, double) tp =
        (e, n) => Offset((e - d.minX) * s + pad, (d.maxY - n) * s + pad);
    setState(() {
      size = Size(w * s + 2 * pad, h * s + 2 * pad);
      toPx = tp;
      toWorld = (p) => Offset((p.dx - pad) / s + d.minX, d.maxY - (p.dy - pad) / s);
      bg = Container(color: Colors.white,
          child: CustomPaint(size: size, painter: _DxfPainter(d.lines, tp)));
      isImage = false;
      _reset('DXF loaded (${d.lines.length} entities). Coordinates = DXF units.');
    });
  }

  void _reset(String msg) {
    pts.clear();
    pending = null;
    calStep = 0;
    fitPending = true;
    info = msg;
  }

  Future<Offset?> _askWorld(String title) {
    final e = TextEditingController(), n = TextEditingController();
    const kb = TextInputType.numberWithOptions(decimal: true, signed: true);
    return showDialog<Offset>(
        context: context,
        builder: (c) => AlertDialog(
              title: Text(title),
              content: Column(mainAxisSize: MainAxisSize.min, children: [
                TextField(controller: e, keyboardType: kb,
                    decoration: const InputDecoration(labelText: 'Easting / X')),
                TextField(controller: n, keyboardType: kb,
                    decoration: const InputDecoration(labelText: 'Northing / Y')),
              ]),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
                TextButton(
                    onPressed: () {
                      final a = double.tryParse(e.text), b = double.tryParse(n.text);
                      if (a != null && b != null) Navigator.pop(c, Offset(a, b));
                    },
                    child: const Text('OK')),
              ],
            ));
  }

  Future<void> _tap(TapUpDetails d) async {
    final p = d.localPosition;
    if (calStep == 0) {
      setState(() => pending = toWorld(p));
      return;
    }
    final w = await _askWorld('Point $calStep ke real coordinates');
    if (w == null) return setState(() { calStep = 0; info = 'Calibration cancelled'; });
    if (calStep == 1) {
      setState(() { calP1 = p; calW1 = w; calStep = 2; info = 'Ab doosra point tap karo'; });
      return;
    }
    final p1 = Offset(calP1!.dx, -calP1!.dy), p2 = Offset(p.dx, -p.dy);
    if ((p2 - p1).distance < 1) return setState(() { calStep = 0; info = 'Dono points alag rakho'; });
    final a = _cdiv(w - calW1!, p2 - p1);
    final b = calW1! - _cmul(a, p1);
    setState(() {
      toWorld = (px) => _cmul(a, Offset(px.dx, -px.dy)) + b;
      toPx = (e, n) { final q = _cdiv(Offset(e, n) - b, a); return Offset(q.dx, -q.dy); };
      pts.clear(); pending = null; calStep = 0;
      info = 'Calibrated. Scale: ${a.distance.toStringAsFixed(4)} unit/pixel';
    });
  }

  Offset? _gnssWorld() {
    final f = widget.fix;
    if (f.lat == null || f.lon == null) return null;
    return toUtm(f.lat!, f.lon!, int.tryParse(zone.text) ?? 45);
  }

  void _save(Offset w, String src) =>
      setState(() => pts.add(MapPoint('P${pts.length + 1}', w.dx, w.dy, src)));

  Future<void> _export() async {
    final sb = StringBuffer('name,E,N,source\n');
    for (final p in pts) {
      sb.writeln('${p.name},${p.e.toStringAsFixed(3)},${p.n.toStringAsFixed(3)},${p.src}');
    }
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/map_points.csv')..writeAsStringSync(sb.toString());
    await Share.shareXFiles([XFile(file.path)]);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final g = bg == null ? null : _gnssWorld();
    return Column(children: [
      Padding(
        padding: const EdgeInsets.all(8),
        child: Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          ElevatedButton.icon(onPressed: _open, icon: const Icon(Icons.folder_open), label: const Text('Import')),
          if (isImage)
            OutlinedButton(
                onPressed: () => setState(() { calStep = 1; info = 'Image par pehla point tap karo'; }),
                child: const Text('Calibrate')),
          SizedBox(width: 80, child: TextField(controller: zone, keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'UTM zone', isDense: true))),
        ]),
      ),
      if (info.isNotEmpty) Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: Text(info)),
      Expanded(
        child: bg == null
            ? const Center(child: Text('Import dabake jpg / png / pdf / dxf chuno'))
            : LayoutBuilder(builder: (ctx, c) {
                if (fitPending) {
                  fitPending = false;
                  final s = min(c.maxWidth / size.width, c.maxHeight / size.height);
                  WidgetsBinding.instance.addPostFrameCallback(
                      (_) => tc.value = Matrix4.identity()..scale(s));
                }
                return ClipRect(
                  child: InteractiveViewer(
                    transformationController: tc,
                    constrained: false,
                    minScale: 0.02,
                    maxScale: 60,
                    boundaryMargin: const EdgeInsets.all(double.infinity),
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapUp: _tap,
                      child: SizedBox(
                        width: size.width, height: size.height,
                        child: Stack(children: [
                          bg!,
                          Positioned.fill(
                              child: CustomPaint(
                                  painter: _OverlayPainter(pts, toPx, pending, g, size))),
                        ]),
                      ),
                    ),
                  ),
                );
              }),
      ),
      Padding(
        padding: const EdgeInsets.all(8),
        child: Column(children: [
          Text(pending == null
              ? 'Map par tap karke point chuno'
              : 'Tapped: E ${pending!.dx.toStringAsFixed(3)}  N ${pending!.dy.toStringAsFixed(3)}'),
          Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            ElevatedButton(
                onPressed: pending == null ? null : () => _save(pending!, 'tap'),
                child: const Text('Save tapped')),
            ElevatedButton(
                onPressed: g == null ? null : () => _save(g, 'GNSS'),
                child: const Text('Record GNSS')),
            OutlinedButton(onPressed: pts.isEmpty ? null : _export, child: Text('Export (${pts.length})')),
          ]),
        ]),
      ),
    ]);
  }
}

class _DxfPainter extends CustomPainter {
  final List<List<Offset>> lines;
  final Offset Function(double, double) toPx;
  _DxfPainter(this.lines, this.toPx);
  @override
  void paint(Canvas canvas, Size s) {
    final p = Paint()..color = Colors.black..style = PaintingStyle.stroke..strokeWidth = 1;
    for (final l in lines) {
      final path = Path();
      for (var i = 0; i < l.length; i++) {
        final q = toPx(l[i].dx, l[i].dy);
        i == 0 ? path.moveTo(q.dx, q.dy) : path.lineTo(q.dx, q.dy);
      }
      canvas.drawPath(path, p);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => false;
}

class _OverlayPainter extends CustomPainter {
  final List<MapPoint> pts;
  final Offset Function(double, double) toPx;
  final Offset? pending, gnss;
  final Size content;
  _OverlayPainter(this.pts, this.toPx, this.pending, this.gnss, this.content);

  @override
  void paint(Canvas canvas, Size s) {
    final r = max(content.width, content.height) / 150;
    final red = Paint()..color = Colors.red;
    for (final p in pts) {
      final q = toPx(p.e, p.n);
      canvas.drawCircle(q, r, red);
      final tp = TextPainter(
          text: TextSpan(text: p.name, style: TextStyle(color: Colors.red, fontSize: r * 2.5)),
          textDirection: TextDirection.ltr)..layout();
      tp.paint(canvas, q + Offset(r * 1.2, -r * 2.5));
    }
    if (pending != null) {
      final q = toPx(pending!.dx, pending!.dy);
      final b = Paint()..color = Colors.blue..strokeWidth = r / 3;
      canvas.drawLine(q - Offset(r * 2, 0), q + Offset(r * 2, 0), b);
      canvas.drawLine(q - Offset(0, r * 2), q + Offset(0, r * 2), b);
    }
    if (gnss != null) {
      final q = toPx(gnss!.dx, gnss!.dy);
      canvas.drawCircle(q, r * 1.5, Paint()..color = Colors.green.withOpacity(0.6));
      canvas.drawCircle(q, r * 1.5,
          Paint()..color = Colors.green..style = PaintingStyle.stroke..strokeWidth = r / 3);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => true;
}
