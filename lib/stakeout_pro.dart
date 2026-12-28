import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'survey_theme.dart';
import 'units.dart';

class StakeoutPro extends StatefulWidget {
  const StakeoutPro({
    super.key,
    required this.label,
    required this.dist,
    required this.dE,
    required this.dN,
    required this.locked,
    required this.stale,
    required this.isRtkFixed,
    required this.onClose,
    this.onSave,
  });

  final String label;
  final double? dist;
  final double? dE;
  final double? dN;
  final bool locked;
  final bool stale;
  final bool Function() isRtkFixed;
  final VoidCallback onClose;
  final VoidCallback? onSave;

  @override
  State<StakeoutPro> createState() => _StakeoutProState();
}

class _StakeoutProState extends State<StakeoutPro> {
  double? _dist;
  double? _dE;
  double? _dN;
  bool _locked = false;
  bool _stale = false;
  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    _dist = widget.dist;
    _dE = widget.dE;
    _dN = widget.dN;
    _locked = widget.locked;
    _stale = widget.stale;
  }

  @override
  void didUpdateWidget(covariant StakeoutPro oldWidget) {
    super.didUpdateWidget(oldWidget);
    _dist = widget.dist;
    _dE = widget.dE;
    _dN = widget.dN;
    _locked = widget.locked;
    _stale = widget.stale;
  }

  Widget _tripCard() {
    final d = _dist;
    final eta = d == null || _stale
        ? '--'
        : (d < 72 ? '< 1 min' : '${(d / 72).ceil()} min');
    return Container(
      padding: const EdgeInsets.fromLTRB(6, 6, 14, 6),
      decoration:
          SurveyTheme.glassPanel(color: const Color(0xF2090E16), radius: 32),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
              tooltip: 'Exit navigation',
              style: IconButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: Colors.black,
                  minimumSize: const Size(52, 52)),
              onPressed: widget.onClose,
              icon: const Icon(Icons.close)),
          const SizedBox(width: 10),
          if (_dE != null && _dN != null) ...[
            Transform.rotate(
              angle: math.atan2(_dE!, _dN!),
              child:
                  const Icon(Icons.arrow_upward, size: 28, color: Colors.white),
            ),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${widget.label}  •  $eta walk',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w800)),
                if (d != null)
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                        '${d < 1.0 ? "${(d * 100).toStringAsFixed(1)} cm" : "${d.toStringAsFixed(2)} m"}  •  '
                        '${(d * 3.280839895).toStringAsFixed(2)} ft  •  '
                        '${SurveyUnits.jaribKadi(d)}',
                        style: const TextStyle(
                            fontSize: 12.5, color: SurveyTheme.textSecondary)),
                  ),
                if (_dN != null && _dE != null)
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                        '${_dN! >= 0 ? "N" : "S"} ${(_dN!.abs() / 0.201168).toStringAsFixed(1)} कड़ी (${_dN!.abs().toStringAsFixed(2)}m)  •  '
                        '${_dE! >= 0 ? "E" : "W"} ${(_dE!.abs() / 0.201168).toStringAsFixed(1)} कड़ी (${_dE!.abs().toStringAsFixed(2)}m)',
                        style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: _locked
                                ? SurveyTheme.fixedGreen
                                : SurveyTheme.cyan)),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) {
          if (box.maxHeight < 340) {
            return Align(
              alignment: Alignment.topLeft,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [_tripCard()],
                ),
              ),
            );
          }
          return Column(
            children: [
              Expanded(
                child: IgnorePointer(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 250),
                    child: (!_zoomed && (_dist == null || _dist! > 1.5)) ||
                            _dist == null
                        ? const SizedBox.shrink()
                        : Center(
                            child: AspectRatio(
                              aspectRatio: 1,
                              child: CustomPaint(
                                painter: _BullseyePainter(
                                    _dN!, _dE!, _locked, _stale),
                              ),
                            ),
                          ),
                  ),
                ),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(right: 60),
                  child: _tripCard(),
                ),
              ),
            ],
          );
        },
      );
}

class _BullseyePainter extends CustomPainter {
  _BullseyePainter(this.dN, this.dE, this.locked, this.stale);

  final double dN, dE;
  final bool locked, stale;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2 - 8;
    final color = stale
        ? Colors.grey
        : (locked ? SurveyTheme.fixedGreen : SurveyTheme.blueAccent);
    canvas.drawCircle(
        c, r, Paint()..color = locked ? color : const Color(0x33FFFFFF));
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = locked ? Colors.black : color;
    for (final f in const [1.0, 0.6, 0.25]) {
      canvas.drawCircle(c, r * f, line);
    }
    canvas.drawLine(c - Offset(r, 0), c + Offset(r, 0), line);
    canvas.drawLine(c - Offset(0, r), c + Offset(0, r), line);
    if (locked) {
      final tick = Path()
        ..moveTo(c.dx - r * 0.4, c.dy)
        ..lineTo(c.dx - r * 0.1, c.dy + r * 0.3)
        ..lineTo(c.dx + r * 0.45, c.dy - r * 0.35);
      canvas.drawPath(
          tick,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 14
            ..strokeCap = StrokeCap.round
            ..color = Colors.white);
      return;
    }
    var p = Offset(dE, -dN) * (r / 0.50);
    if (p.distance > r) p = p * (r / p.distance);
    canvas.drawCircle(c + p, 11, Paint()..color = Colors.white);
    canvas.drawCircle(c + p, 6, Paint()..color = SurveyTheme.cyan);
  }

  @override
  bool shouldRepaint(_BullseyePainter old) =>
      old.dN != dN ||
      old.dE != dE ||
      old.locked != locked ||
      old.stale != stale;
}
