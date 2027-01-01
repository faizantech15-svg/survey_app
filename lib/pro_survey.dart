import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'nmea.dart';
import 'units.dart';

/// 1-point site calibration (UTM shift) plus averaging / guard settings.
class SiteCalibration {
  static double dE = 0, dN = 0, dH = 0; // dH: height datum offset (m)
  static bool active = false;
  static int epochs = 1;
  static bool fixedGuard = false;
  static double maxHrms = GnssThresholds.maxGstM;

  static String project = 'Default_Survey';

  static void loadFrom(SharedPreferences p, String name) {
    project = name;
    // One-time move of the old global calibration to the open project.
    final oe = p.getDouble('cal_de'), on = p.getDouble('cal_dn');
    if (oe != null && on != null) {
      p.setDouble('cal_de_$name', oe);
      p.setDouble('cal_dn_$name', on);
      p.setBool('cal_on_$name', p.getBool('cal_on') ?? false);
      p.remove('cal_de');
      p.remove('cal_dn');
      p.remove('cal_on');
    }
    dE = p.getDouble('cal_de_$name') ?? 0;
    dN = p.getDouble('cal_dn_$name') ?? 0;
    dH = p.getDouble('cal_dh_$name') ?? 0;
    active = p.getBool('cal_on_$name') ?? false;
    epochs = p.getInt('avg_epochs') ?? 1;
    fixedGuard = p.getBool('fixed_guard') ?? false;
    maxHrms = p.getDouble('max_hrms') ?? GnssThresholds.maxGstM;
  }

  static Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setDouble('cal_de_$project', dE);
    await p.setDouble('cal_dn_$project', dN);
    await p.setDouble('cal_dh_$project', dH);
    await p.setBool('cal_on_$project', active);
    await p.setInt('avg_epochs', epochs);
    await p.setBool('fixed_guard', fixedGuard);
    await p.setDouble('max_hrms', maxHrms);
  }

  /// Returns a shifted COPY, so a reused parser object is never shifted twice.
  static GnssFix apply(GnssFix f) {
    if (!active || f.lat == null || f.lon == null) return f;
    final u = SurveyUnits.latLonToUtm(f.lat!, f.lon!);
    final ll = SurveyUnits.utmToLatLon(u[0] + dN, u[1] + dE);
    return copy(f, ll[0], ll[1], f.alt == null ? null : f.alt! + dH);
  }

  static GnssFix copy(GnssFix f, double? lat, double? lon, double? alt) =>
      GnssFix(
        lat: lat,
        lon: lon,
        alt: alt,
        fixQuality: f.fixQuality,
        sats: f.sats,
        hdop: f.hdop,
        pdop: f.pdop,
        vdop: f.vdop,
        hAcc: f.hAcc,
        vAcc: f.vAcc,
        usesProvisionalAccuracy: f.usesProvisionalAccuracy,
        diffAgeSeconds: f.diffAgeSeconds,
        rmsResidual: f.rmsResidual,
        hasMeasuredAccuracy: f.hasMeasuredAccuracy,
        geoidSeparation: f.geoidSeparation,
        speedMetersPerSecond: f.speedMetersPerSecond,
        bearingDegrees: f.bearingDegrees,
        date: f.date,
        utcTime: f.utcTime,
      );
}

/// Collects [SiteCalibration.epochs] new positions and returns their average.
class AveragingDialog extends StatefulWidget {
  const AveragingDialog(
      {super.key, required this.fixes, required this.accept, this.target});

  final int? target;

  final ValueListenable<GnssFix> fixes;
  final bool Function(GnssFix) accept;

  @override
  State<AveragingDialog> createState() => _AveragingDialogState();
}

class _AveragingDialogState extends State<AveragingDialog> {
  final List<List<double>> _s = []; // northing, easting, alt
  late String _lastTime = widget.fixes.value.utcTime;
  double _n = 0, _e = 0, _rms = 0;
  int _skipped = 0;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    widget.fixes.addListener(_onFix);
  }

  @override
  void dispose() {
    widget.fixes.removeListener(_onFix);
    super.dispose();
  }

  void _onFix() {
    if (!mounted) return;
    final f = widget.fixes.value;
    if (_done ||
        f.lat == null ||
        f.lon == null ||
        !f.lat!.isFinite ||
        !f.lon!.isFinite) return;
    // Several sentences share one epoch; count each timestamp once.
    if (f.utcTime.isNotEmpty && f.utcTime == _lastTime) return;
    _lastTime = f.utcTime;
    if (!widget.accept(f)) {
      setState(() => _skipped++);
      return;
    }
    final u = SurveyUnits.latLonToUtm(f.lat!, f.lon!);
    _s.add([u[0], u[1], f.alt ?? double.nan]);
    _n = _s.fold(0.0, (a, x) => a + x[0]) / _s.length;
    _e = _s.fold(0.0, (a, x) => a + x[1]) / _s.length;
    _rms = math.sqrt(_s.fold(0.0,
            (a, x) => a + math.pow(x[0] - _n, 2) + math.pow(x[1] - _e, 2)) /
        _s.length);
    _done = _s.length >= (widget.target ?? SiteCalibration.epochs);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(
          'Averaging ${_s.length}/${widget.target ?? SiteCalibration.epochs}',
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LinearProgressIndicator(
                value: _s.length / (widget.target ?? SiteCalibration.epochs)),
            const SizedBox(height: 10),
            if (_s.isNotEmpty)
              Text(
                'E ${_e.toStringAsFixed(3)}\nN ${_n.toStringAsFixed(3)}\n'
                'Spread (RMS) ${(_rms * 100).toStringAsFixed(1)} cm',
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
            if (_skipped > 0)
              Text(
                'Skipped (weak fix): $_skipped',
                style: const TextStyle(
                  color: Colors.pinkAccent,
                  fontWeight: FontWeight.w700,
                ),
              ),
          ],
        ),
        actions: [
          TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: !_done
                ? null
                : () {
                    final ll = SurveyUnits.utmToLatLon(_n, _e);
                    final validAlts = _s.where((x) => x[2].isFinite).toList();
                    final alt = validAlts.isEmpty
                        ? double.nan // unknown
                        : validAlts.fold(0.0, (a, x) => a + x[2]) /
                            validAlts.length;
                    Navigator.pop(context, <double>[ll[0], ll[1], alt]);
                  },
            child: const Text('Save'),
          ),
        ],
      );
}
