import 'dart:async';

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart' hide Path;

import 'cogo_tools.dart' show En;
import 'nmea.dart';

/// Continuous survey recorder. [_read] returns null when a fix must be skipped.
class AutoTopo {
  static final state = ValueNotifier<({bool on, bool paused, int count})>(
      (on: false, paused: false, count: 0));
  static Timer? _timer;
  static GnssFix? Function() _read = () => null;
  static bool Function(GnssFix) _save = (_) => false;
  static bool _byDistance = true;
  static double _step = 2;
  static LatLng? _last;
  static DateTime _lastAt = DateTime.fromMillisecondsSinceEpoch(0);
  static String _epoch = '';

  static void start({
    required bool byDistance,
    required double step,
    required GnssFix? Function() read,
    required bool Function(GnssFix) save,
  }) {
    stop();
    _byDistance = byDistance;
    _step = step.isFinite && step > 0 ? step : (byDistance ? 2.0 : 1.0);
    _read = read;
    _save = save;
    _last = null;
    _epoch = '';
    _lastAt = DateTime.fromMillisecondsSinceEpoch(0);
    state.value = (on: true, paused: false, count: 0);
    _timer = Timer.periodic(const Duration(milliseconds: 200), (_) => _tick());
  }

  static void _tick() {
    final s = state.value;
    if (!s.on || s.paused) return;
    final f = _read();
    if (f == null || f.fixQuality == 0 || f.lat == null || f.lon == null) {
      return;
    }
    final lat = f.lat!;
    final lon = f.lon!;
    if (!lat.isFinite || !lon.isFinite || lat.abs() > 90 || lon.abs() > 180) {
      return;
    }
    // Accuracy guard: skip noisy/unsafe fixes for auto-topo records.
    final hdop = f.hdop;
    if (hdop != null && hdop.isFinite && hdop > 5.0) return;
    final hAcc = f.hAcc;
    if (hAcc != null && hAcc.isFinite && hAcc > 10.0) return;
    final vAcc = f.vAcc;
    if (vAcc != null && vAcc.isFinite && vAcc > 15.0) return;
    // Never record the same receiver epoch twice.
    final epoch = f.utcTime.isNotEmpty ? f.utcTime : '$lat,$lon';
    if (epoch == _epoch) return;
    final p = LatLng(lat, lon);
    final now = DateTime.now();
    final last = _last;
    final due = _byDistance
        ? last == null || (En.of(p) - En.of(last)).len >= _step
        : now.difference(_lastAt).inMilliseconds >= (_step * 1000 - 100);
    if (!due) return;
    if (!_save(f)) {
      stop();
      return;
    }
    _last = p;
    _lastAt = now;
    _epoch = epoch;
    state.value = (on: true, paused: false, count: s.count + 1);
  }

  static void togglePause() {
    final s = state.value;
    state.value = (on: s.on, paused: !s.paused, count: s.count);
  }

  static void stop() {
    _timer?.cancel();
    _timer = null;
    state.value = (on: false, paused: false, count: state.value.count);
  }
}

/// Add as a child of FlutterMap.
class AutoTopoBar extends StatelessWidget {
  const AutoTopoBar({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: AutoTopo.state,
        builder: (context, s, _) => !s.on
            ? const SizedBox.shrink()
            : Align(
                alignment: const Alignment(-0.95, -0.3),
                child: Card(
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Padding(
                      padding: const EdgeInsets.only(left: 12),
                      child: Text(
                          '${s.paused ? 'PAUSED' : 'AUTO'}  ${s.count} pts'),
                    ),
                    IconButton(
                        icon: Icon(s.paused ? Icons.play_arrow : Icons.pause),
                        onPressed: AutoTopo.togglePause),
                    const IconButton(
                        icon: Icon(Icons.stop), onPressed: AutoTopo.stop),
                  ]),
                ),
              ),
      );
}
