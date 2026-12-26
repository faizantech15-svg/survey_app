import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:latlong2/latlong.dart' show LatLng;

import 'nmea.dart';
import 'survey_theme.dart';
import 'units.dart';

/// Stakeout HUD: N/S + E/W banner, bullseye within 50 cm, proximity beeps.
class StakeoutGuide extends StatefulWidget {
  const StakeoutGuide({
    super.key,
    required this.fixes,
    required this.target,
    required this.label,
    required this.isRtkFixed,
    required this.onLocked,
    required this.onClose,
    this.onSave,
  });

  final ValueListenable<GnssFix>? fixes;
  final LatLng target;
  final String label;
  final bool Function() isRtkFixed;
  final VoidCallback onLocked;
  final VoidCallback onClose;
  final VoidCallback? onSave;

  @override
  State<StakeoutGuide> createState() => _StakeoutGuideState();
}

class _StakeoutGuideState extends State<StakeoutGuide> {
  static const _sound = MethodChannel('mf_plus/beep');
  static bool _muted = false;

  Timer? _timer;
  DateTime _lastFix = DateTime.now();
  DateTime _lastBeep = DateTime.fromMillisecondsSinceEpoch(0);
  bool _zoomed = false;
  bool _chimed = false;
  bool _stale = false;
  double? _dN, _dE, _dist;

  bool get _locked =>
      !_stale && _dist != null && _dist! <= 0.020 && widget.isRtkFixed();

  @override
  void initState() {
    super.initState();
    widget.fixes?.addListener(_onFix);
    _compute();
    _timer = Timer.periodic(const Duration(milliseconds: 350), (_) => _tick());
  }

  @override
  void didUpdateWidget(StakeoutGuide old) {
    super.didUpdateWidget(old);
    if (old.fixes != widget.fixes) {
      old.fixes?.removeListener(_onFix);
      widget.fixes?.addListener(_onFix);
    }
    if (old.target != widget.target) {
      _zoomed = false;
      _chimed = false;
      _compute();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.fixes?.removeListener(_onFix);
    super.dispose();
  }

  void _onFix() {
    _lastFix = DateTime.now();
    _stale = false;
    _compute();
    if (mounted) setState(() {});
  }

  void _compute() {
    final f = widget.fixes?.value;
    if (f?.lat == null || f?.lon == null) {
      _dN = _dE = _dist = null;
      _zoomed = false;
      return;
    }
    final r = SurveyUnits.latLonToUtm(f!.lat!, f.lon!);
    final t = SurveyUnits.latLonToUtm(
        widget.target.latitude, widget.target.longitude);
    _dN = t[0] - r[0];
    _dE = t[1] - r[1];
    _dist = math.sqrt(_dN! * _dN! + _dE! * _dE!);
    // Grid -> ground, same basis as plot sides.
    if (_dist! > 0.001) {
      final ground = SurveyUnits.utmDistanceMeters(f.lat!, f.lon!,
          widget.target.latitude, widget.target.longitude);
      final k = ground / _dist!;
      _dN = _dN! * k;
      _dE = _dE! * k;
      _dist = ground;
    }
    if (_dist! <= 0.50) _zoomed = true;
    if (_dist! > 0.65) _zoomed = false;
  }

  void _tick() {
    if (!mounted) return;
    final now = DateTime.now();
    final stale = now.difference(_lastFix).inMilliseconds > 4000;
    if (stale != _stale) setState(() => _stale = stale);
    final d = _dist;
    if (stale || d == null) return;
    if (_locked) {
      if (!_chimed) {
        _chimed = true;
        _play('lock');
        widget.onLocked();
      }
      return;
    }
    if (d > 0.04) _chimed = false;
    if (d > 1.0) return;
    final gap = d > 0.50 ? 1000 : (d > 0.10 ? 450 : 200);
    if (now.difference(_lastBeep).inMilliseconds >= gap) {
      _lastBeep = now;
      _play('beep');
    }
  }

  Future<void> _play(String kind) async {
    if (_muted) return;
    try {
      await _sound.invokeMethod<void>(kind);
    } catch (_) {
      await SystemSound.play(SystemSoundType.click);
    }
  }

  String _len(double m) {
    final a = m.abs();
    if (a < 1.0) return '${(a * 100).toStringAsFixed(1)} cm';
    return '${(a * 3.280839895).toStringAsFixed(1)} ft';
  }

  /// Top-left card: direction arrow (map is north-up), distance, N/S and E/W.
  Widget _banner() {
    final d = _dist;
    final bad = _stale || !widget.isRtkFixed();
    return Container(
      width: 230,
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 2),
      decoration: SurveyTheme.glassPanel(
          color: const Color(0xF2090E16),
          borderColor:
              _locked ? SurveyTheme.fixedGreen : SurveyTheme.blueAccent),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (d != null) ...[
            Row(
              children: [
                Transform.rotate(
                  angle: math.atan2(_dE!, _dN!),
                  child: const Icon(Icons.arrow_upward,
                      size: 52, color: Colors.white),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_len(d),
                            style: const TextStyle(
                                fontSize: 26, fontWeight: FontWeight.w900)),
                        Text(SurveyUnits.jaribKadi(d),
                            style: const TextStyle(
                                fontSize: 13, fontWeight: FontWeight.w700)),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            Text(
                '${_dN! >= 0 ? 'N' : 'S'} ${_len(_dN!)}  •  '
                '${_dE! >= 0 ? 'E' : 'W'} ${_len(_dE!)}',
                style: const TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w800)),
          ],
          if (d == null || bad)
            Text(
                d == null
                    ? 'Waiting for rover position'
                    : (_stale ? 'Signal lost: position is old' : 'No RTK FIX'),
                style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: SurveyTheme.alertRed)),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (widget.onSave != null)
                IconButton(
                    tooltip: 'Save target',
                    onPressed: widget.onSave,
                    icon: const Icon(Icons.save_outlined)),
              IconButton(
                  tooltip: _muted ? 'Unmute beep' : 'Mute beep',
                  onPressed: () => setState(() => _muted = !_muted),
                  icon: Icon(_muted ? Icons.volume_off : Icons.volume_up)),
            ],
          ),
        ],
      ),
    );
  }

  /// Bottom-left trip card: exit, target, walking time, remaining distance.
  Widget _tripCard() {
    final d = _dist;
    // About 1.2 m/s on foot.
    final eta = d == null || _stale
        ? '--'
        : (d < 72 ? '< 1 min' : '${(d / 72).ceil()} min');
    return Container(
      padding: const EdgeInsets.fromLTRB(6, 6, 14, 6),
      decoration: SurveyTheme.glassPanel(
          color: const Color(0xF2090E16), radius: 32),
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
                        '${(d * 3.280839895).toStringAsFixed(1)} ft  •  '
                        '${SurveyUnits.jaribKadi(d)}',
                        style: const TextStyle(
                            fontSize: 12.5,
                            color: SurveyTheme.textSecondary)),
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
          // Short (landscape) screens: scroll the cards, no bullseye.
          if (box.maxHeight < 340) {
            return Align(
              alignment: Alignment.topLeft,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [_banner(), const SizedBox(height: 6), _tripCard()],
                ),
              ),
            );
          }
          return Column(
        children: [
          Align(alignment: Alignment.centerLeft, child: _banner()),
          Expanded(
            child: IgnorePointer(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                child: !_zoomed || _dist == null
                    ? const SizedBox.shrink()
                    : Center(
                        child: AspectRatio(
                          aspectRatio: 1,
                          child: CustomPaint(
                            painter:
                                _BullseyePainter(_dN!, _dE!, _locked, _stale),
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

/// North-up. Centre = target, outer ring = 50 cm, white dot = rover.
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
        c, r, Paint()..color = locked ? color : const Color(0xCC090E16));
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
    // Rover sits opposite to the direction of travel still needed.
    var p = Offset(-dE, dN) * (r / 0.50);
    if (p.distance > r) p = p * (r / p.distance);
    canvas.drawCircle(c + p, 11, Paint()..color = Colors.white);
    canvas.drawCircle(c + p, 6, Paint()..color = SurveyTheme.alertRed);
  }

  @override
  bool shouldRepaint(_BullseyePainter old) =>
      old.dN != dN ||
      old.dE != dE ||
      old.locked != locked ||
      old.stale != stale;
}
