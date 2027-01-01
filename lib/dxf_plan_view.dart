import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'vector_engine.dart';

/// Fitting of drawing coordinates into a box (CAD Y axis points up).
class _Fit {
  _Fit(this.b, Size size)
      : s = math.min(size.width / math.max(b.width, 1e-6),
            size.height / math.max(b.height, 1e-6)) {
    ox = (size.width - b.width * s) * 0.5;
    oy = (size.height - b.height * s) * 0.5;
  }

  final Rect b;
  final double s;
  late final double ox;
  late final double oy;

  double x(double v) => ox + (v - b.left) * s;
  double y(double v) => oy + (b.bottom - v) * s;
  Offset point(Offset p) => Offset(x(p.dx), y(p.dy));
}

/// Renders the part [region] (box coordinates) of the drawing into a bitmap of
/// [k] pixels per box unit. Only entities inside the region are visited, and the
/// work yields to the UI every few thousand lines. Returns null if cancelled.
Future<ui.Image?> _renderRegion({
  required CompactVectorDataset ds,
  required _Fit fit,
  required Rect region,
  required double k,
  required double strokePx,
  required bool Function() cancelled,
  Color? color,
  double labelScale = 0.0,
}) async {
  final w = math.max(1, (region.width * k).round());
  final h = math.max(1, (region.height * k).round());
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.clipRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));

  final b = fit.b;
  final minX = b.left + (region.left - fit.ox) / fit.s;
  final maxX = b.left + (region.right - fit.ox) / fit.s;
  final maxY = b.bottom - (region.top - fit.oy) / fit.s;
  final minY = b.bottom - (region.bottom - fit.oy) / fit.s;

  final ids = ds.lineIndex.query(minX, minY, maxX, maxY);
  final verts = ds.lod0.vertices;
  final starts = ds.lod0.lineStarts;
  final bounds = ds.lineBounds;
  final paths = <int, ui.Path>{};
  final paint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = strokePx;

  void flush() {
    for (final entry in paths.entries) {
      final style =
          entry.key < ds.styles.length ? ds.styles[entry.key] : ds.styles.first;
      paint.color = color ?? Color(style.argb);
      canvas.drawPath(entry.value, paint);
    }
    paths.clear();
  }

  double px(double v) => (fit.x(v) - region.left) * k;
  double py(double v) => (fit.y(v) - region.top) * k;

  var batch = 0;
  for (final id in ids) {
    if (id < 0 || id + 1 >= starts.length) continue;
    final s = starts[id];
    final e = starts[id + 1];
    if (e - s < 2) continue;
    // Skip entities smaller than one pixel: they cannot be seen.
    if ((bounds[id * 4 + 2] - bounds[id * 4]) * fit.s * k < 0.7 &&
        (bounds[id * 4 + 3] - bounds[id * 4 + 1]) * fit.s * k < 0.7) {
      continue;
    }
    final si = id < ds.styleIds.length ? ds.styleIds[id] : 0;
    final path = paths.putIfAbsent(si, () => ui.Path());
    var lx = px(verts[s * 2]);
    var ly = py(verts[s * 2 + 1]);
    path.moveTo(lx, ly);
    for (var v = s + 1; v < e; v++) {
      final x = px(verts[v * 2]);
      final y = py(verts[v * 2 + 1]);
      if (v < e - 1 && (x - lx).abs() < 0.7 && (y - ly).abs() < 0.7) continue;
      path.lineTo(x, y);
      lx = x;
      ly = y;
    }
    if (id < ds.closedFlags.length && ds.closedFlags[id] == 1) path.close();
    if (++batch >= 4000) {
      batch = 0;
      flush();
      await Future<void>.delayed(Duration.zero);
      if (cancelled()) {
        recorder.endRecording().dispose();
        return null;
      }
    }
  }
  flush();

  if (labelScale > 0.0 && ds.labelCount > 0) {
    final occupied = <Rect>[];
    for (final id in ds.labelIndex.query(minX, minY, maxX, maxY)) {
      if (occupied.length >= 250) break;
      if (id < 0 || id >= ds.labelCount) continue;
      final at =
          Offset(px(ds.labelCoords[id * 2]), py(ds.labelCoords[id * 2 + 1]));
      if (occupied.any((r) => r.contains(at))) continue;
      final tp = TextPainter(
        text: TextSpan(
          text: ds.labelTexts[id],
          style: const TextStyle(
            color: Colors.white,
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
            shadows: [Shadow(color: Colors.black, blurRadius: 3)],
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: 112);
      final rect = Rect.fromCenter(
          center: at,
          width: tp.width * labelScale,
          height: tp.height * labelScale);
      if (!occupied.any((r) => r.overlaps(rect))) {
        occupied.add(rect);
        canvas.save();
        canvas.translate(rect.left, rect.top);
        canvas.scale(labelScale);
        tp.paint(canvas, Offset.zero);
        canvas.restore();
      }
      tp.dispose();
    }
  }

  final picture = recorder.endRecording();
  try {
    return await picture.toImage(w, h);
  } finally {
    picture.dispose();
  }
}

/// Whole-drawing bitmap used as a single cheap overlay on the satellite map.
/// Its aspect ratio equals the drawing bounds, so the corners map 1:1.
Future<Uint8List?> renderDxfOverviewPng(
  CompactVectorDataset ds, {
  required Color color,
  double longSide = 3072,
}) async {
  final b = ds.localBounds;
  final longest = math.max(b.width, b.height);
  if (!longest.isFinite || longest <= 0) return null;
  final size = Size(math.max(1.0, b.width / longest * longSide),
      math.max(1.0, b.height / longest * longSide));
  final image = await _renderRegion(
    ds: ds,
    fit: _Fit(b, size),
    region: Offset.zero & size,
    k: 1.0,
    strokePx: 2.0,
    color: color,
    cancelled: () => false,
  );
  if (image == null) return null;
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data?.buffer.asUint8List();
  } finally {
    // ui.Image owns a native image resource; release it even if PNG encoding
    // throws or returns no ByteData.
    image.dispose();
  }
}

/// Plan view for 2-Point Georeferencing. During a gesture only cached bitmaps
/// are transformed; the visible area is redrawn sharply once the gesture stops.
class DxfPlanView extends StatefulWidget {
  const DxfPlanView({
    super.key,
    required this.dataset,
    required this.controller,
    required this.viewport,
    this.highlightSource,
    this.controlPoints = const [],
  });

  final CompactVectorDataset dataset;
  final TransformationController controller;

  /// Size of the surrounding InteractiveViewer.
  final Size viewport;
  final Offset? highlightSource;
  final List<Offset> controlPoints;

  @override
  State<DxfPlanView> createState() => _DxfPlanViewState();
}

class _DxfPlanViewState extends State<DxfPlanView> {
  ui.Image? _overview;
  ui.Image? _detail;
  Rect _detailRect = Rect.zero;
  Size _box = Size.zero;
  double _dpr = 1.0;
  Timer? _idle;
  int _generation = 0;
  int _overviewGeneration = 0;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_schedule);
  }

  @override
  void didUpdateWidget(covariant DxfPlanView old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, widget.controller)) {
      old.controller.removeListener(_schedule);
      widget.controller.addListener(_schedule);
    }

    final datasetChanged = !identical(old.dataset, widget.dataset);
    final viewportChanged = old.viewport != widget.viewport;
    if (datasetChanged) {
      // Cached ui.Images represent the old dataset and must not remain visible
      // after the parent supplies a replacement drawing.
      _generation++;
      _overviewGeneration++;
      _idle?.cancel();
      _overview?.dispose();
      _overview = null;
      _detail?.dispose();
      _detail = null;
      _detailRect = Rect.zero;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(_renderOverview());
        _schedule();
      });
    } else if (viewportChanged) {
      _schedule();
    }
  }

  @override
  void dispose() {
    _generation++;
    _overviewGeneration++;
    _idle?.cancel();
    widget.controller.removeListener(_schedule);
    _overview?.dispose();
    _detail?.dispose();
    super.dispose();
  }

  void _schedule() {
    _generation++; // cancels a render that is now out of date
    _idle?.cancel();
    _idle = Timer(const Duration(milliseconds: 50), _renderDetail);
  }

  Future<void> _renderOverview() async {
    final box = _box;
    final dataset = widget.dataset;
    final generation = ++_overviewGeneration;
    final image = await _renderRegion(
      ds: dataset,
      fit: _Fit(dataset.localBounds, box),
      region: Offset.zero & box,
      k: math.min(_dpr * 2, 2048 / math.max(box.longestSide, 1)),
      strokePx: 1.5,
      cancelled: () =>
          !mounted ||
          box != _box ||
          generation != _overviewGeneration ||
          !identical(dataset, widget.dataset),
    );
    if (image == null) return;
    if (!mounted ||
        box != _box ||
        generation != _overviewGeneration ||
        !identical(dataset, widget.dataset)) {
      image.dispose();
      return;
    }
    setState(() {
      _overview?.dispose();
      _overview = image;
    });
  }

  Future<void> _renderDetail() async {
    if (!mounted || _box.isEmpty) return;
    final generation = ++_generation;
    final scale = widget.controller.value.getMaxScaleOnAxis();
    final visible = Rect.fromPoints(
      widget.controller.toScene(Offset.zero),
      widget.controller.toScene(
        Offset(widget.viewport.width, widget.viewport.height),
      ),
    );
    final region = visible
        .inflate(visible.shortestSide * 0.12)
        .intersect(Offset.zero & _box);
    if (region.width <= 0 || region.height <= 0) return;
    final k = math.min(scale * _dpr, 4096 / region.longestSide);
    final image = await _renderRegion(
      ds: widget.dataset,
      fit: _Fit(widget.dataset.localBounds, _box),
      region: region,
      k: k,
      strokePx: 1.1 * k / scale,
      // Plot / Khesra numbers only once zoomed in.
      labelScale: scale >= 3.0 ? k / scale : 0.0,
      cancelled: () => !mounted || generation != _generation,
    );
    if (image == null) return;
    if (!mounted || generation != _generation) {
      image.dispose();
      return;
    }
    setState(() {
      _detail?.dispose();
      _detail = image;
      _detailRect = region;
    });
  }

  @override
  Widget build(BuildContext context) {
    _dpr = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        if (size != _box) {
          _box = size;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            unawaited(_renderOverview());
            _schedule();
          });
        }
        return Stack(
          fit: StackFit.expand,
          children: [
            RepaintBoundary(
              child: CustomPaint(
                painter: _BitmapPainter(_overview, _detail, _detailRect),
              ),
            ),
            RepaintBoundary(
              child: CustomPaint(
                painter: _PinPainter(
                  bounds: widget.dataset.localBounds,
                  controller: widget.controller,
                  highlight: widget.highlightSource,
                  points: widget.controlPoints,
                ),
              ),
            ),
            if (_overview == null)
              const Center(child: CircularProgressIndicator()),
          ],
        );
      },
    );
  }
}

class _BitmapPainter extends CustomPainter {
  _BitmapPainter(this.overview, this.detail, this.detailRect);

  final ui.Image? overview;
  final ui.Image? detail;
  final Rect detailRect;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..filterQuality = FilterQuality.high;
    void draw(ui.Image image, Rect dst) => canvas.drawImageRect(
        image,
        Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        dst,
        paint);

    final base = overview;
    final sharp = detail;
    if (sharp != null) draw(sharp, detailRect);
    if (base != null) {
      canvas.save();
      if (sharp != null) {
        canvas.clipRect(detailRect, clipOp: ui.ClipOp.difference);
      }
      draw(base, Offset.zero & size);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _BitmapPainter old) =>
      old.overview != overview ||
      old.detail != detail ||
      old.detailRect != detailRect;
}

class _PinPainter extends CustomPainter {
  _PinPainter({
    required this.bounds,
    required this.controller,
    required this.highlight,
    required List<Offset> points,
  })  : points = List<Offset>.unmodifiable(points),
        super(repaint: controller);

  final Rect bounds;
  final TransformationController controller;
  final Offset? highlight;
  final List<Offset> points;

  @override
  void paint(Canvas canvas, Size size) {
    final fit = _Fit(bounds, size);
    final inv = 1.0 / math.max(controller.value.getMaxScaleOnAxis(), 0.001);
    final hit = highlight;
    if (hit != null) {
      final c = fit.point(hit);
      // Green endpoint lock indicator, kept at a constant screen size.
      final half = 6.0 * inv;
      canvas.drawRect(
        Rect.fromCenter(center: c, width: half * 2, height: half * 2),
        Paint()
          ..color = const Color(0xFF00E676)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0 * inv,
      );
    }
    for (var i = 0; i < points.length; i++) {
      final c = fit.point(points[i]);
      canvas.drawCircle(c, 8 * inv, Paint()..color = const Color(0xFF00E5FF));
      final tp = TextPainter(
        text: TextSpan(
          text: '${i + 1}',
          style: const TextStyle(
              color: Colors.black, fontSize: 9.5, fontWeight: FontWeight.w900),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      canvas.save();
      canvas.translate(c.dx, c.dy);
      canvas.scale(inv);
      tp.paint(canvas, Offset(-tp.width / 2, -tp.height / 2));
      canvas.restore();
      tp.dispose();
    }
  }

  @override
  bool shouldRepaint(covariant _PinPainter old) {
    if (old.bounds != bounds ||
        old.highlight != highlight ||
        !identical(old.controller, controller) ||
        old.points.length != points.length) {
      return true;
    }

    for (var i = 0; i < points.length; i++) {
      if (old.points[i] != points[i]) return true;
    }
    return false;
  }
}
