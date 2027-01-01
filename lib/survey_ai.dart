// M.F PLUS — Extra-Advanced SurveyAI Engine (fix69)
// 100% synchronous in-memory intelligence + structured real-time diagnostic bus.
// ZERO network/API keys, ZERO chat UI bloat, ZERO heap churn.
// Standards: Bihar, India | UTM Zone 45N | 1 Katha = 4.366 Decimal (1901.83 sq.ft)
//            7Semi LG290P RTK Rover (460800 baud, >=15° elev mask, >=32 dB-Hz C/N0)

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show FrameTiming;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:latlong2/latlong.dart' hide Path;

import 'dxf.dart';
import 'nmea.dart';
import 'survey_settings.dart';
import 'survey_theme.dart';

enum DiagnosticSeverity { info, warning, error }

class SurveyDiagnostic {
  const SurveyDiagnostic({
    required this.severity,
    required this.source,
    required this.title,
    required this.detail,
    required this.timestamp,
  });

  final DiagnosticSeverity severity;
  final String source;
  final String title;
  final String detail;
  final DateTime timestamp;

  String get formattedCopyText {
    final hh = timestamp.hour.toString().padLeft(2, '0');
    final mm = timestamp.minute.toString().padLeft(2, '0');
    final ss = timestamp.second.toString().padLeft(2, '0');
    final sev = severity.name.toUpperCase();
    return '[$hh:$mm:$ss][$sev][$source] $title — $detail';
  }
}

/// Immutable result of the <5 microsecond silent point-recording field guard.
class PointGuardResult {
  const PointGuardResult({
    required this.isRtkFixed,
    required this.qualityLabel,
    required this.isNearDuplicate,
    required this.highErrorWarning,
    this.nearestName,
    this.nearestDistM,
    this.reason,
  });

  final bool isRtkFixed;
  final String qualityLabel;
  final bool isNearDuplicate;
  final bool highErrorWarning;
  final String? nearestName;
  final double? nearestDistM;
  final String? reason;

  bool get needsConfirm => !isRtkFixed || isNearDuplicate || highErrorWarning;
}

/// Immutable result of plot geometry anomaly analysis.
class PlotAnalysis {
  const PlotAnalysis({
    required this.shapeType,
    required this.compactness,
    required this.perimeterM,
    required this.isAnomalous,
    this.hasSelfIntersection = false,
    this.hint,
  });

  final String shapeType;
  final double compactness;
  final double perimeterM;
  final bool isAnomalous;
  final bool hasSelfIntersection;
  final String? hint;
}

/// Central real-time AI diagnostics, geometry validator & smart cadastral engine.
class SurveyAI {
  const SurveyAI._();

  static const int _maxHistory = 40;
  static const double duplicateVertexThresholdM =
      0.05; // <0.05m duplicate/jitter guard
  static const double highGeorefRmsWarnM = 0.05; // FIX70: > 5 cm
  static const double highGeorefRmsErrorM = 0.50;
  static const double minElevationMaskDeg = GnssThresholds.minElevationDeg;
  static const double minSnrDbHz = GnssThresholds.minSnrDbHz;

  static final ValueNotifier<SurveyDiagnostic?> latestDiagnostic =
      ValueNotifier<SurveyDiagnostic?>(null);
  static final List<SurveyDiagnostic> history = <SurveyDiagnostic>[];
  static DateTime _lastSameMsgAt = DateTime.fromMillisecondsSinceEpoch(0);
  static String _lastSameKey = '';

  /// FIX70: every diagnostic auto-hides from the bar after 3 seconds.
  static const Duration barAutoDismiss = Duration(seconds: 3);
  static Timer? _dismissTimer;
  // Machine-generated sources get a long re-show cooldown so a repeating
  // condition can never keep the bar permanently on screen.
  static const Set<String> _autoSources = <String>{'RTK', 'RTK-AI', 'Perf'};

  /// Emits a structured diagnostic to the compact bottom map diagnostic bar.
  static void report(
    DiagnosticSeverity severity,
    String title,
    String detail, {
    String source = 'SurveyAI',
    bool dedupe = true,
  }) {
    final now = DateTime.now();
    final key = '${severity.name}|$source|$title|$detail';
    final cooldownMs = _autoSources.contains(source) ? 20000 : 2500;
    if (dedupe &&
        key == _lastSameKey &&
        now.difference(_lastSameMsgAt).inMilliseconds < cooldownMs) {
      return;
    }
    _lastSameKey = key;
    _lastSameMsgAt = now;
    final entry = SurveyDiagnostic(
      severity: severity,
      source: source,
      title: title,
      detail: detail,
      timestamp: now,
    );
    history.insert(0, entry);
    if (history.length > _maxHistory) history.removeLast();
    latestDiagnostic.value = entry;
    _dismissTimer?.cancel();
    _dismissTimer = Timer(barAutoDismiss, () {
      if (identical(latestDiagnostic.value, entry)) {
        latestDiagnostic.value = null;
      }
    });
  }

  static void clear() {
    _dismissTimer?.cancel();
    latestDiagnostic.value = null;
  }

  static void info(String title, String detail, {String source = 'SurveyAI'}) =>
      report(DiagnosticSeverity.info, title, detail, source: source);

  static void warn(String title, String detail, {String source = 'SurveyAI'}) =>
      report(DiagnosticSeverity.warning, title, detail, source: source);

  static void error(String title, String detail,
          {String source = 'SurveyAI'}) =>
      report(DiagnosticSeverity.error, title, detail, source: source);

  /// Classifies raw toast/status messages automatically into compact bottom bar severity.
  static void classifyAndReport(String rawMessage, {String source = 'App'}) {
    final m = rawMessage.trim();
    if (m.isEmpty) return;
    final low = m.toLowerCase();
    if (low.contains('fail') ||
        low.contains('error') ||
        low.contains('invalid') ||
        low.contains('unable') ||
        low.contains('corrupt') ||
        low.contains('denied') ||
        low.contains('cannot') ||
        low.contains('unavailable') ||
        low.contains('missing')) {
      error('Operation Failed', m, source: source);
    } else if (low.contains('no matching') ||
        low.contains('no points') ||
        low.contains('no saved') ||
        low.contains('no valid') ||
        low.contains('no gps') ||
        low.contains('multipath') ||
        low.contains('weak') ||
        low.contains('disconnected') ||
        low.contains('lost') ||
        low.contains('locked') ||
        low.contains('too close') ||
        low.contains('duplicate') ||
        low.contains('intersect') ||
        low.contains('unclosed') ||
        low.contains('warning')) {
      warn('Survey Warning', m, source: source);
    } else {
      info('Status', m, source: source);
    }
  }

  /// Evaluates georeference RMS error and emits structured diagnostic if high.
  static void checkGeorefRms(double rmsMeters, {String layerName = 'Layer'}) {
    if (!rmsMeters.isFinite) return;
    if (rmsMeters > highGeorefRmsErrorM) {
      error(
        'Georef RMS Too High',
        '$layerName RMS = ${SurveySettings.formatSmartDistance(rmsMeters)}. Re-pick accurate corners.',
        source: 'Georef',
      );
    } else if (rmsMeters > highGeorefRmsWarnM) {
      warn(
        'Georef RMS Elevated',
        '$layerName RMS = ${SurveySettings.formatSmartDistance(rmsMeters)}. Fine-tune control points.',
        source: 'Georef',
      );
    } else {
      info(
        'Georeference Applied',
        '$layerName aligned (RMS ${SurveySettings.formatSmartDistance(rmsMeters)})',
        source: 'Georef',
      );
    }
  }

  /// Detects if two 2D segments (a->b) and (c->d) strictly cross.
  static bool segmentsIntersect(
    LatLng a,
    LatLng b,
    LatLng c,
    LatLng d,
  ) {
    double cross(LatLng o, LatLng p, LatLng q) =>
        (p.longitude - o.longitude) * (q.latitude - o.latitude) -
        (p.latitude - o.latitude) * (q.longitude - o.longitude);
    final d1 = cross(a, b, c);
    final d2 = cross(a, b, d);
    final d3 = cross(c, d, a);
    final d4 = cross(c, d, b);
    const eps = 1e-12;
    return ((d1 > eps && d2 < -eps) || (d1 < -eps && d2 > eps)) &&
        ((d3 > eps && d4 < -eps) || (d3 < -eps && d4 > eps));
  }

  /// Checks a closed polygon ring for self-intersecting / bow-tie edges
  /// across all vertices using a 2D spatial grid index (no truncation).
  static bool hasSelfIntersection(List<LatLng> ring) {
    final n = ring.length;
    if (n < 4) return false;
    if (n <= 48) {
      for (var i = 0; i < n; i++) {
        final a = ring[i];
        final b = ring[(i + 1) % n];
        for (var j = i + 2; j < n; j++) {
          if (i == 0 && j == n - 1) continue;
          final c = ring[j];
          final d = ring[(j + 1) % n];
          if (segmentsIntersect(a, b, c, d)) return true;
        }
      }
      return false;
    }

    var minLon = double.infinity, maxLon = double.negativeInfinity;
    var minLat = double.infinity, maxLat = double.negativeInfinity;
    for (final p in ring) {
      if (!p.latitude.isFinite || !p.longitude.isFinite) return false;
      if (p.longitude < minLon) minLon = p.longitude;
      if (p.longitude > maxLon) maxLon = p.longitude;
      if (p.latitude < minLat) minLat = p.latitude;
      if (p.latitude > maxLat) maxLat = p.latitude;
    }
    final spanX = math.max(maxLon - minLon, 1e-9);
    final spanY = math.max(maxLat - minLat, 1e-9);
    final gridDim = math.sqrt(n).ceil().clamp(8, 128);
    final grid = <int, List<int>>{};
    final segMinX = Float64List(n);
    final segMaxX = Float64List(n);
    final segMinY = Float64List(n);
    final segMaxY = Float64List(n);

    for (var i = 0; i < n; i++) {
      final a = ring[i];
      final b = ring[(i + 1) % n];
      final x0 = math.min(a.longitude, b.longitude);
      final x1 = math.max(a.longitude, b.longitude);
      final y0 = math.min(a.latitude, b.latitude);
      final y1 = math.max(a.latitude, b.latitude);
      segMinX[i] = x0;
      segMaxX[i] = x1;
      segMinY[i] = y0;
      segMaxY[i] = y1;
      final cx0 =
          (((x0 - minLon) / spanX) * gridDim).floor().clamp(0, gridDim - 1);
      final cx1 =
          (((x1 - minLon) / spanX) * gridDim).floor().clamp(0, gridDim - 1);
      final cy0 =
          (((y0 - minLat) / spanY) * gridDim).floor().clamp(0, gridDim - 1);
      final cy1 =
          (((y1 - minLat) / spanY) * gridDim).floor().clamp(0, gridDim - 1);
      for (var cy = cy0; cy <= cy1; cy++) {
        for (var cx = cx0; cx <= cx1; cx++) {
          (grid[cy * gridDim + cx] ??= <int>[]).add(i);
        }
      }
    }

    final seenStamp = Int32List(n);
    var stamp = 0;
    for (var i = 0; i < n; i++) {
      final a = ring[i];
      final b = ring[(i + 1) % n];
      final cx0 = (((segMinX[i] - minLon) / spanX) * gridDim)
          .floor()
          .clamp(0, gridDim - 1);
      final cx1 = (((segMaxX[i] - minLon) / spanX) * gridDim)
          .floor()
          .clamp(0, gridDim - 1);
      final cy0 = (((segMinY[i] - minLat) / spanY) * gridDim)
          .floor()
          .clamp(0, gridDim - 1);
      final cy1 = (((segMaxY[i] - minLat) / spanY) * gridDim)
          .floor()
          .clamp(0, gridDim - 1);
      stamp++;
      for (var cy = cy0; cy <= cy1; cy++) {
        for (var cx = cx0; cx <= cx1; cx++) {
          final cell = grid[cy * gridDim + cx];
          if (cell == null) continue;
          for (final j in cell) {
            if (j <= i + 1) continue;
            if (i == 0 && j == n - 1) continue;
            if (seenStamp[j] == stamp) continue;
            seenStamp[j] = stamp;
            if (segMaxX[i] < segMinX[j] ||
                segMaxX[j] < segMinX[i] ||
                segMaxY[i] < segMinY[j] ||
                segMaxY[j] < segMinY[i]) {
              continue;
            }
            if (segmentsIntersect(a, b, ring[j], ring[(j + 1) % n])) {
              return true;
            }
          }
        }
      }
    }
    return false;
  }

  /// Removes duplicate / jitter vertices closer than [minSpacingM] (default 0.05m).
  static List<LatLng> cleanJitterVertices(
    List<LatLng> pts, {
    double minSpacingM = duplicateVertexThresholdM,
  }) {
    if (pts.length < 2) return pts;
    final out = <LatLng>[pts.first];
    final minSq = minSpacingM * minSpacingM;
    final cosLat = math
        .cos(pts.first.latitude * SurveyBrain.degToRad)
        .abs()
        .clamp(0.1, 1.0)
        .toDouble();
    for (var i = 1; i < pts.length; i++) {
      final prev = out.last;
      final cur = pts[i];
      if (!cur.latitude.isFinite || !cur.longitude.isFinite) continue;
      if (SurveyBrain.fastDistSqMCached(prev.latitude, prev.longitude,
              cur.latitude, cur.longitude, cosLat) >=
          minSq) {
        out.add(cur);
      }
    }
    return out;
  }

  /// Returns true when the boundary closes within [tolM] meters.
  static bool isClosedBoundary(List<LatLng> pts, {double tolM = 0.25}) {
    if (pts.length < 3) return false;
    final d = SurveyBrain.fastDistM(
      pts.first.latitude,
      pts.first.longitude,
      pts.last.latitude,
      pts.last.longitude,
    );
    return d <= tolM;
  }

  /// Validates a polygon ring and emits compact bottom diagnostics when anomalous.
  static PlotAnalysis validateAndReportPlot(
    List<LatLng> ring,
    double areaSqM, {
    String? plotNo,
  }) {
    final analysis = SurveyBrain.analyzePlotShape(ring, areaSqM);
    if (analysis.hasSelfIntersection) {
      error(
        'Crossing Boundary',
        'Polygon edges self-intersect${plotNo != null ? ' (Plot $plotNo)' : ''}. Drag vertex to fix.',
        source: 'Geometry',
      );
    } else if (analysis.isAnomalous && analysis.hint != null) {
      warn(
        'Plot Geometry Check',
        '${plotNo != null ? 'Plot $plotNo: ' : ''}${analysis.hint}',
        source: 'Geometry',
      );
    } else if (areaSqM > 0 && areaSqM.isFinite) {
      info(
        SurveyCoPilot.t('प्लॉट क्षेत्रफल', 'Plot Area'),
        '${plotNo != null ? 'Plot $plotNo: ' : ''}${SurveyBihar.oneLine(areaSqM)}',
        source: 'Geometry',
      );
    }
    return analysis;
  }
}

/// Pure static, allocation-light, synchronous Bihar Amin & CAD AI Brain.
class SurveyBrain {
  const SurveyBrain._();

  static const double metersPerDegLat = 111320.0;
  static const double feetPerMeter = 3.280839895;
  static const double degToRad = math.pi / 180.0;
  static const double defaultKathaDecimal = 4.366;
  static const double duplicateThresholdM =
      0.05; // <0.05m strict duplicate guard
  static const double nearDuplicateWarnM =
      0.30; // <0.30m near-duplicate field alert
  static const double maxSafeHAccM = GnssThresholds.maxGstM;
  static const double maxSafeVAccM = GnssThresholds.maxGstM;
  static const double antiLeakRidgeSnapM =
      0.08; // 8 cm surveyor-grade ridge snap
  static const int defaultUtmZone = 45;

  static double fastDistSqM(
    double lat1,
    double lon1,
    double lat2,
    double lon2,
  ) {
    final cosLat = math.cos((lat1 + lat2) * 0.5 * degToRad).abs();
    final safeCos = cosLat < 0.1 ? 0.1 : cosLat;
    return fastDistSqMCached(lat1, lon1, lat2, lon2, safeCos);
  }

  static double fastDistM(
    double lat1,
    double lon1,
    double lat2,
    double lon2,
  ) =>
      math.sqrt(fastDistSqM(lat1, lon1, lat2, lon2));

  static double fastDistSqMCached(
    double lat1,
    double lon1,
    double lat2,
    double lon2,
    double cosLat,
  ) {
    // WGS84 metres per degree at this latitude (cosLat = cos(latitude)).
    final c = cosLat;
    final cos2 = 2 * c * c - 1;
    final mLat = 111132.92 - 559.82 * cos2 + 1.175 * (2 * cos2 * cos2 - 1);
    final mLon = 111412.84 * c - 93.5 * (4 * c * c * c - 3 * c);
    final dy = (lat2 - lat1) * mLat;
    final dx = (lon2 - lon1) * mLon;
    return dx * dx + dy * dy;
  }

  /// Type-safe UTM helper matching `SurveySettings.latLonToUtm` EXACTLY.
  /// Returns `List<double>` = `[northing, easting]` (index 0 = N, index 1 = E).
  static List<double> utmNorthingEasting(double lat, double lon) =>
      SurveySettings.latLonToUtm(lat, lon);

  static double utmNorthing(double lat, double lon) =>
      SurveySettings.latLonToUtm(lat, lon)[0];

  static double utmEasting(double lat, double lon) =>
      SurveySettings.latLonToUtm(lat, lon)[1];

  static ({double sqFt, double dismil, double katha, double dhur}) biharArea(
    double sqM,
  ) {
    final safe = sqM.isFinite && sqM > 0.0 ? sqM : 0.0;
    return (
      sqFt: SurveySettings.sqFeet(safe),
      dismil: SurveySettings.decimal(safe),
      katha: SurveySettings.katha(safe),
      dhur: SurveySettings.dhur(safe),
    );
  }

  static String formatPlotPill(double sqM, {String? plotNo}) {
    final a = biharArea(sqM);
    final core =
        '${a.dismil.toStringAsFixed(2)} Dismil  |  ${a.katha.toStringAsFixed(3)} Katha';
    if (plotNo != null && plotNo.isNotEmpty) {
      return 'Plot $plotNo  |  $core';
    }
    return core;
  }

  static PointGuardResult guardPointRecord({
    required double lat,
    required double lon,
    required bool isRtkFixed,
    required String qualityLabel,
    required double? hAcc,
    required double? vAcc,
    required List<LatLng> savedPoints,
    required List<String> savedNames,
  }) {
    final cosLat = math.cos(lat * degToRad).abs().clamp(0.1, 1.0).toDouble();
    final dupSq = nearDuplicateWarnM * nearDuplicateWarnM;
    var bestSq = dupSq + 1.0;
    String? nearName;
    for (var i = 0; i < savedPoints.length; i++) {
      final p = savedPoints[i];
      final d2 = fastDistSqMCached(lat, lon, p.latitude, p.longitude, cosLat);
      if (d2 <= dupSq && d2 < bestSq) {
        bestSq = d2;
        nearName = i < savedNames.length ? savedNames[i] : 'P${i + 1}';
      }
    }
    final isDup = nearName != null;
    final nearDist = isDup ? math.sqrt(bestSq) : null;
    final isExactDup = nearDist != null && nearDist < duplicateThresholdM;

    final hBad =
        isRtkFixed && hAcc != null && hAcc.isFinite && hAcc > maxSafeHAccM;
    final vBad =
        isRtkFixed && vAcc != null && vAcc.isFinite && vAcc > maxSafeVAccM;
    final highErr = hBad || vBad;

    String? reason;
    if (!isRtkFixed && isDup) {
      reason =
          '$qualityLabel • Near $nearName (${SurveySettings.formatSmartDistance(nearDist!)})';
    } else if (!isRtkFixed) {
      reason = '$qualityLabel (No RTK FIX)';
    } else if (isExactDup) {
      reason =
          'Duplicate (<0.05m): ${(nearDist * 100).toStringAsFixed(1)} cm from $nearName';
    } else if (isDup) {
      reason =
          'Near $nearName (${SurveySettings.formatSmartDistance(nearDist!)})';
    } else if (highErr) {
      final hTxt = hAcc == null ? '—' : '${(hAcc * 100).toStringAsFixed(1)}cm';
      final vTxt = vAcc == null ? '—' : '${(vAcc * 100).toStringAsFixed(1)}cm';
      reason = 'Accuracy degraded: ΔH $hTxt • ΔV $vTxt';
    }

    return PointGuardResult(
      isRtkFixed: isRtkFixed,
      qualityLabel: qualityLabel,
      isNearDuplicate: isDup,
      highErrorWarning: highErr,
      nearestName: nearName,
      nearestDistM: nearDist,
      reason: reason,
    );
  }

  static PlotAnalysis analyzePlotShape(List<LatLng> ring, double areaSqM) {
    final n = ring.length;
    if (n < 3 || areaSqM <= 0.0 || !areaSqM.isFinite) {
      return const PlotAnalysis(
        shapeType: 'Invalid',
        compactness: 0.0,
        perimeterM: 0.0,
        isAnomalous: true,
        hint: 'Polygon too small or unclosed',
      );
    }
    var perim = 0.0;
    final cosLat =
        math.cos(ring[0].latitude * degToRad).abs().clamp(0.1, 1.0).toDouble();
    for (var i = 0; i < n; i++) {
      final a = ring[i];
      final b = ring[(i + 1) % n];
      perim += math.sqrt(
        fastDistSqMCached(
            a.latitude, a.longitude, b.latitude, b.longitude, cosLat),
      );
    }
    final selfX = SurveyAI.hasSelfIntersection(ring);
    final compactness =
        perim > 1e-6 ? (4.0 * math.pi * areaSqM) / (perim * perim) : 0.0;
    String shape;
    if (n == 3) {
      shape = 'Triangle';
    } else if (n == 4) {
      shape = 'Quad';
    } else if (n <= 6) {
      shape = 'Polygon ($n)';
    } else {
      shape = 'Irregular ($n)';
    }
    String? hint;
    var anomalous = false;
    if (selfX) {
      anomalous = true;
      hint = 'Self-intersecting boundary edges';
    } else if (compactness < 0.07) {
      anomalous = true;
      hint = 'Sliver / narrow strip';
    } else if (areaSqM > 60000.0) {
      anomalous = true;
      hint = 'Very large plot (>14.8 ac)';
    }
    return PlotAnalysis(
      shapeType: shape,
      compactness: compactness,
      perimeterM: perim,
      isAnomalous: anomalous,
      hasSelfIntersection: selfX,
      hint: hint,
    );
  }

  static final RegExp _khasraRe =
      RegExp(r'^[0-9]{1,5}(?:[/\-][0-9A-Za-z]{1,3})?[A-Za-z]?$');

  static bool isLikelyPlotNumber(String raw) {
    final s = raw.trim();
    if (s.isEmpty || s.length > 9) return false;
    if (s.contains('.') || s.startsWith('000')) return false;
    return _khasraRe.hasMatch(s);
  }

  static bool pointInRing(double lat, double lon, List<LatLng> ring) {
    var inside = false;
    final n = ring.length;
    for (var i = 0, j = n - 1; i < n; j = i++) {
      final ai = ring[i];
      final aj = ring[j];
      final intersects = (ai.latitude > lat) != (aj.latitude > lat) &&
          lon <
              (aj.longitude - ai.longitude) *
                      (lat - ai.latitude) /
                      (aj.latitude - ai.latitude) +
                  ai.longitude;
      if (intersects) inside = !inside;
    }
    return inside;
  }

  static String? pickPlotNumberInRing({
    required List<LatLng> ring,
    required Float64List labelCoords,
    required List<String> labelTexts,
    required SpatialBoundsIndex labelIndex,
  }) {
    if (ring.length < 3 || labelTexts.isEmpty) return null;
    var minLat = double.infinity;
    var maxLat = double.negativeInfinity;
    var minLon = double.infinity;
    var maxLon = double.negativeInfinity;
    var sumLat = 0.0;
    var sumLon = 0.0;
    for (final p in ring) {
      final la = p.latitude;
      final lo = p.longitude;
      if (la < minLat) minLat = la;
      if (la > maxLat) maxLat = la;
      if (lo < minLon) minLon = lo;
      if (lo > maxLon) maxLon = lo;
      sumLat += la;
      sumLon += lo;
    }
    final cLat = sumLat / ring.length;
    final cLon = sumLon / ring.length;
    final cosLat = math.cos(cLat * degToRad).abs().clamp(0.1, 1.0).toDouble();

    final ids = labelIndex.query(minLon, minLat, maxLon, maxLat);
    if (ids.isEmpty) return null;

    String? bestText;
    var bestScore = double.infinity;
    for (final id in ids) {
      if (id < 0 || id >= labelTexts.length) continue;
      final txt = labelTexts[id].trim();
      if (txt.isEmpty || !isLikelyPlotNumber(txt)) continue;
      final lon = labelCoords[id * 2];
      final lat = labelCoords[id * 2 + 1];
      if (!lat.isFinite || !lon.isFinite) continue;
      if (!pointInRing(lat, lon, ring)) continue;
      final d2 = fastDistSqMCached(cLat, cLon, lat, lon, cosLat);
      if (d2 < bestScore) {
        bestScore = d2;
        bestText = txt;
      }
    }
    return bestText;
  }

  static ({LatLng point, int kind, String tag})? pickBestSavedPointSnap(
    LatLng raw,
    List<LatLng> savedPoints,
    double maxMeters,
  ) {
    if (savedPoints.isEmpty || !(maxMeters > 0)) return null;
    final cosLat =
        math.cos(raw.latitude * degToRad).abs().clamp(0.1, 1.0).toDouble();
    final maxSq = maxMeters * maxMeters;
    var bestSq = maxSq + 1.0;
    LatLng? best;
    for (var i = 0; i < savedPoints.length; i++) {
      final p = savedPoints[i];
      final d2 = fastDistSqMCached(
        raw.latitude,
        raw.longitude,
        p.latitude,
        p.longitude,
        cosLat,
      );
      if (d2 <= maxSq && d2 < bestSq) {
        bestSq = d2;
        best = p;
      }
    }
    if (best == null) return null;
    return (point: best, kind: 0, tag: 'Point');
  }
}

// ============================================================================
// FIX70 — On-device AI Co-Pilot (100% offline; cloud is strictly opt-in)
//   * SurveyToast          : uniform auto-dismissing SnackBars (2.5s / 3.5s)
//   * SurveyCoPilot        : status badge state, language, voice gate
//   * SurveyPerfGuardian   : adaptive 60 FPS label deferral while panning
//   * SurveyRtk            : RTK / multipath / NTRIP root-cause diagnostician
//   * SurveyBihar          : Bihar land-unit conversions (1 Katha = 4.366 Dec)
//   * SurveyAudit          : polygon + georeference auditor
//   * SurveyCloudAi        : optional cloud explanation (API key in settings)
//   * SurveyAiBadge        : small collapsible status badge widget
// ============================================================================

enum AiStatus { optimal, optimizing, rtkWarning }

/// Uniform SnackBar helper: never stacks, always auto-dismisses.
/// info/success = 2500 ms, warning/error = 3500 ms.
class SurveyToast {
  const SurveyToast._();

  static const int infoMs = 2500;
  static const int alertMs = 3500;

  static Timer? _guard;
  static ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _active;

  static void show(
    ScaffoldMessengerState? messenger,
    String message, {
    DiagnosticSeverity severity = DiagnosticSeverity.info,
    SnackBarAction? action,
    int? durationMs,
  }) {
    if (messenger == null || message.trim().isEmpty) return;
    final ms =
        durationMs ?? (severity == DiagnosticSeverity.info ? infoMs : alertMs);
    try {
      messenger.clearSnackBars();
      final ctrl = messenger.showSnackBar(
        SnackBar(
          content: Text(
            message,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          duration: Duration(milliseconds: ms),
          action: action,
        ),
      );
      _active = ctrl;
      _guard?.cancel();
      // Hard guarantee: even if a SnackBar is persisted by the framework
      // (e.g. because it carries an action), it is closed after [ms].
      _guard = Timer(Duration(milliseconds: ms + 150), () {
        if (identical(_active, ctrl)) {
          try {
            messenger.hideCurrentSnackBar();
          } catch (_) {}
        }
      });
      ctrl.closed.then((_) {
        if (identical(_active, ctrl)) _active = null;
      });
    } catch (_) {}
  }

  static void showIn(
    BuildContext context,
    String message, {
    DiagnosticSeverity severity = DiagnosticSeverity.info,
    SnackBarAction? action,
    int? durationMs,
  }) =>
      show(
        ScaffoldMessenger.maybeOf(context),
        message,
        severity: severity,
        action: action,
        durationMs: durationMs,
      );
}

/// Shared state for the AI status badge + language / voice helpers.
class SurveyCoPilot {
  const SurveyCoPilot._();

  static final ValueNotifier<AiStatus> status =
      ValueNotifier<AiStatus>(AiStatus.optimal);
  static final ValueNotifier<String> hint = ValueNotifier<String>('');

  static void Function(String text)? voiceHook;
  static bool _attached = false;
  static DateTime _lastVoiceAt = DateTime.fromMillisecondsSinceEpoch(0);
  static Timer? _expiry;

  /// Call once (main.dart initState). Safe to call repeatedly.
  static void attach({void Function(String text)? onVoice}) {
    if (onVoice != null) voiceHook = onVoice;
    if (_attached) return;
    _attached = true;
    SurveyPerfGuardian.start();
    refreshStatus();
  }

  static String t(String hi, String en) => en;

  /// Spoken hint (romanised Hindi so the existing en-IN female voice reads it
  /// naturally). Globally rate-limited to one hint every 25 s.
  static void speak(String text) {
    if (!SurveySettings.aiVoiceHints) return;
    final hook = voiceHook;
    if (hook == null) return;
    final now = DateTime.now();
    if (now.difference(_lastVoiceAt).inSeconds < 25) return;
    _lastVoiceAt = now;
    try {
      hook(text);
    } catch (_) {}
  }

  static void refreshStatus() {
    final now = DateTime.now();
    AiStatus s;
    String h;
    final issue = SurveyRtk.activeIssueText(now);
    if (issue != null) {
      s = AiStatus.rtkWarning;
      h = issue;
    } else if (SurveyPerfGuardian.labelsDeferred.value) {
      s = AiStatus.optimizing;
      h = t('FPS गार्ड: दूर के लेबल अस्थायी छिपे',
          'FPS guard: distant labels deferred');
    } else {
      s = AiStatus.optimal;
      h = t('सब ठीक है', 'All good');
    }
    if (status.value != s) status.value = s;
    if (hint.value != h) hint.value = h;
  }

  /// Re-evaluates status shortly after an RTK issue is due to expire.
  static void scheduleExpiryCheck() {
    _expiry?.cancel();
    _expiry = Timer(const Duration(seconds: 11), refreshStatus);
  }
}

// ---------------------------------------------------------------------------
// Adaptive 60 FPS smoothness guardian
// ---------------------------------------------------------------------------
class SurveyPerfGuardian {
  const SurveyPerfGuardian._();

  static const double slowFrameMs = 20.0; // < 50 FPS
  static const double recoverFrameMs = 15.0;
  static const int heavyEntityThreshold = 60000;
  static const int movingLabelBudget = 60;
  static const Duration idleDelay = Duration(milliseconds: 160);

  /// true => painters must skip distant TEXT/ATTRIB labels (map is moving
  /// AND frames are slow / the scene is heavy). Flips back to false on idle.
  static final ValueNotifier<bool> labelsDeferred = ValueNotifier<bool>(false);

  static bool _started = false;
  static bool _moving = false;
  static bool _degraded = false;
  static double _emaMs = 8.0;
  static int _slowStreak = 0;
  static Timer? _idleTimer;
  static final Map<int, int> _entitiesByLayer = <int, int>{};

  static bool get isMoving => _moving;
  static bool get isDegraded => _degraded;
  static double get avgFrameMs => _emaMs;
  static int get entityCount {
    var n = 0;
    for (final v in _entitiesByLayer.values) {
      n += v;
    }
    return n;
  }

  static void start() {
    if (_started) return;
    _started = true;
    try {
      SchedulerBinding.instance.addTimingsCallback(_onTimings);
    } catch (_) {
      _started = false;
    }
  }

  /// Painters report their active entity count (lines + labels).
  static void noteEntities(Object layerKey, int count) {
    _entitiesByLayer[identityHashCode(layerKey)] = count;
  }

  static void forgetLayer(Object layerKey) {
    _entitiesByLayer.remove(identityHashCode(layerKey));
  }

  /// Call on every USER pan / zoom position change.
  static void markMotion() {
    if (!_started) start();
    _moving = true;
    _idleTimer?.cancel();
    _idleTimer = Timer(idleDelay, () {
      _moving = false;
      _slowStreak = 0;
      _publish();
    });
    _publish();
  }

  static void _onTimings(List<FrameTiming> timings) {
    if (!_moving) return; // only judge frames while panning / zooming
    for (final t in timings) {
      final ms = t.totalSpan.inMicroseconds / 1000.0;
      if (!ms.isFinite || ms <= 0 || ms > 1000) continue;
      _emaMs = _emaMs * 0.85 + ms * 0.15;
      if (ms > slowFrameMs) {
        _slowStreak++;
      } else if (_slowStreak > 0) {
        _slowStreak--;
      }
    }
    if (!_degraded && (_emaMs > slowFrameMs || _slowStreak >= 4)) {
      _degraded = true;
    } else if (_degraded && _emaMs < recoverFrameMs && _slowStreak == 0) {
      _degraded = false;
    }
    _publish();
  }

  static void _publish() {
    final heavyScene = entityCount >= heavyEntityThreshold && _emaMs > 13.0;
    final want = _moving && (_degraded || heavyScene);
    if (labelsDeferred.value != want) {
      labelsDeferred.value = want;
      SurveyCoPilot.refreshStatus();
    }
  }
}

// ---------------------------------------------------------------------------
// Smart RTK & multipath diagnostician (GGA / GSA / GSV / VTG / NTRIP age)
// ---------------------------------------------------------------------------
class RtkSnapshot {
  const RtkSnapshot({
    required this.now,
    required this.externalRover,
    required this.fixQuality,
    this.rtkFixed = false,
    required this.sats,
    required this.hdop,
    required this.pdop,
    required this.hAcc,
    required this.hasMeasuredAccuracy,
    required this.trackedSats,
    required this.rejectedSats,
    required this.ntripWanted,
    required this.ntripConnected,
    required this.speedMps,
    this.diffAgeSeconds,
    this.correctionAgeSeconds,
  });

  final DateTime now;
  final bool externalRover;
  final int fixQuality; // GGA quality: 4 = RTK fixed, 5 = float
  final bool rtkFixed; // RtkMonitor status
  final int sats; // GGA/GSA satellites in use
  final double hdop; // GGA / GSA
  final double pdop; // GSA
  final double hAcc; // GST
  final bool hasMeasuredAccuracy;
  final int trackedSats; // GSV
  final int rejectedSats; // GSV low-elevation / weak
  final bool ntripWanted;
  final bool ntripConnected;
  final double speedMps; // VTG / RMC
  final double? diffAgeSeconds; // GGA age of differential
  final double? correctionAgeSeconds; // time since last RTCM byte
}

enum _RtkIssue { none, ntripStall, multipath, lowGeometry }

class _Epoch {
  const _Epoch(this.t, this.q, this.sats, this.hdop, this.hAcc);
  final DateTime t;
  final int q;
  final int sats;
  final double hdop;
  final double hAcc;
}

class SurveyRtk {
  const SurveyRtk._();

  static final List<_Epoch> _hist = <_Epoch>[];
  static DateTime _lastIngest = DateTime.fromMillisecondsSinceEpoch(0);
  static _RtkIssue _issue = _RtkIssue.none;
  static DateTime _issueUntil = DateTime.fromMillisecondsSinceEpoch(0);
  static String _issueText = '';
  static DateTime? _ntripDownSince;
  static int _geomBad = 0;
  static final Map<_RtkIssue, DateTime> _lastAlert = <_RtkIssue, DateTime>{};

  static String? activeIssueText(DateTime now) =>
      (_issue != _RtkIssue.none && now.isBefore(_issueUntil))
          ? _issueText
          : null;

  static void reset() {
    _hist.clear();
    _ntripDownSince = null;
    _geomBad = 0;
    _clearIssue();
  }

  static void _clearIssue() {
    if (_issue == _RtkIssue.none) return;
    _issue = _RtkIssue.none;
    SurveyCoPilot.refreshStatus();
  }

  static void ingest(RtkSnapshot s) {
    final now = s.now;
    if (now.difference(_lastIngest).inMilliseconds < 450) return;
    _lastIngest = now;

    if (!s.externalRover) {
      reset();
      return;
    }

    _hist.add(_Epoch(now, s.fixQuality, s.sats, s.hdop, s.hAcc));
    while (_hist.isNotEmpty && now.difference(_hist.first.t).inSeconds > 30) {
      _hist.removeAt(0);
    }

    // 1) NTRIP caster stall ------------------------------------------------
    var ntripBad = false;
    if (s.ntripWanted) {
      if (!s.ntripConnected) {
        _ntripDownSince ??= now;
        if (now.difference(_ntripDownSince!).inSeconds >= 4) ntripBad = true;
      } else {
        _ntripDownSince = null;
        final ca = s.correctionAgeSeconds;
        final da = s.diffAgeSeconds;
        if ((ca != null && ca > 6.0) || (da != null && da > 12.0)) {
          ntripBad = true;
        }
      }
    } else {
      _ntripDownSince = null;
    }
    if (ntripBad) {
      final age = s.diffAgeSeconds;
      _raise(
        _RtkIssue.ntripStall,
        now,
        titleHi: 'CORS रुका हुआ है',
        titleEn: 'NTRIP Stalled',
        hi: 'CORS करेक्शन रुक गया है।'
            '${age != null ? ' (age ${age.toStringAsFixed(0)}s)' : ''}'
            ' कृपया इंटरनेट, माउंटपॉइंट जाँचें और Base Station दोबारा Connect करें।',
        en: 'NTRIP stalled'
            '${age != null ? ' (age ${age.toStringAsFixed(0)}s)' : ''}'
            '. Options: 1) Check internet/CORS 2) Verify mountpoint 3) Reconnect Base Station manually.',
        // Main app already speaks "Base disconnected" on a hard drop.
        voice: s.ntripConnected
            ? 'N T R I P ruka hua hai, auto reconnect ho raha hai.'
            : null,
      );
      return;
    }

    // While Fixed there are no geometry or multipath warnings.
    if (s.fixQuality == 0 || s.rtkFixed) {
      _geomBad = 0;
      _clearIssue();
      return;
    }

    // 2) Canopy / wall multipath bounce ------------------------------------
    var flips = 0;
    for (var i = 1; i < _hist.length; i++) {
      final a = _hist[i - 1];
      final b = _hist[i];
      if (now.difference(b.t).inSeconds > 20) continue;
      if (a.q > 0 && b.q > 0 && ((a.q == 4) != (b.q == 4))) flips++;
    }
    var maxSats = s.sats;
    var minHdop = double.infinity;
    var maxHdop = 0.0;
    var minAcc = double.infinity;
    var maxAcc = 0.0;
    for (final e in _hist) {
      if (now.difference(e.t).inSeconds > 10) continue;
      if (e.sats > maxSats) maxSats = e.sats;
      if (e.hdop.isFinite && e.hdop < 50) {
        if (e.hdop < minHdop) minHdop = e.hdop;
        if (e.hdop > maxHdop) maxHdop = e.hdop;
      }
      if (e.hAcc.isFinite && e.hAcc < 90 && e.hAcc > 0.0005) {
        if (e.hAcc < minAcc) minAcc = e.hAcc;
        if (e.hAcc > maxAcc) maxAcc = e.hAcc;
      }
    }
    final satDrop = maxSats - s.sats >= 3;
    final hdopJump = minHdop.isFinite && (maxHdop - minHdop) >= 0.6;
    final rejHigh = s.trackedSats > 0 &&
        s.rejectedSats >= 6 &&
        s.rejectedSats / s.trackedSats >= 0.5;
    final accSpike = s.hasMeasuredAccuracy &&
        minAcc.isFinite &&
        maxAcc > 0.03 &&
        maxAcc >= 3.0 * minAcc;
    final score = (flips >= 2 ? 2 : 0) +
        (satDrop ? 1 : 0) +
        (hdopJump ? 1 : 0) +
        (rejHigh ? 1 : 0) +
        (accSpike ? 1 : 0);
    if (score >= 2 && s.speedMps < 1.5) {
      _geomBad = 0;
      _raise(
        _RtkIssue.multipath,
        now,
        titleHi: 'सिग्नल भटकाव (Multipath)',
        titleEn: 'Multipath',
        hi: 'पेड़ या दीवार के पास सिग्नल भटक रहा है। कृपया थोड़ा खुले आसमान में आ जाएँ और 2-3 सेकंड स्थिर रुकें।',
        en: 'Multipath near tree/wall. Options: 1) Move to open sky 2) Hold still 2-3s 3) Raise antenna.',
        voice:
            'Ped ya deewar ke paas multipath signal hai, thoda khule mein jaaiye.',
      );
      return;
    }

    // 3) Low satellite geometry ---------------------------------------------
    final pdopBad =
        s.pdop.isFinite && s.pdop < 90 && s.pdop > GnssThresholds.maxPdop;
    final hdopBad =
        s.hdop.isFinite && s.hdop < 90 && s.hdop > GnssThresholds.maxHdop;
    final fewSats = s.sats > 0 && s.sats < GnssThresholds.minCleanSats;
    if (pdopBad || hdopBad || fewSats) {
      _geomBad++;
    } else {
      _geomBad = 0;
    }
    if (_geomBad >= 4) {
      final p = s.pdop < 90 ? s.pdop.toStringAsFixed(1) : '—';
      _raise(
        _RtkIssue.lowGeometry,
        now,
        titleHi: 'कमज़ोर सैटेलाइट सिग्नल',
        titleEn: 'Low Geometry',
        hi: 'सैटेलाइट स्थिति अभी कमज़ोर है (PDOP $p, ${s.sats} सैटेलाइट)। कृपया खुले में 10 से 15 सेकंड प्रतीक्षा करें।',
        en: 'Weak satellite geometry (PDOP $p, ${s.sats} sats). Options: 1) Move to open sky 2) Wait 10-15s 3) Keep clear of obstructions.',
        voice: 'Satellite geometry kamzor hai, khule aasman mein jaaiye.',
      );
      return;
    }

    _clearIssue();
  }

  static void _raise(
    _RtkIssue issue,
    DateTime now, {
    required String titleHi,
    required String titleEn,
    required String hi,
    required String en,
    String? voice,
  }) {
    _issue = issue;
    _issueUntil = now.add(const Duration(seconds: 10));
    _issueText = SurveyCoPilot.t(hi, en);
    final last = _lastAlert[issue];
    if (last == null || now.difference(last).inSeconds >= 20) {
      _lastAlert[issue] = now;
      SurveyAI.warn(
        SurveyCoPilot.t(titleHi, titleEn),
        _issueText,
        source: 'RTK-AI',
      );
      if (voice != null) SurveyCoPilot.speak(voice);
    }
    SurveyCoPilot.refreshStatus();
    SurveyCoPilot.scheduleExpiryCheck();
  }
}

// ---------------------------------------------------------------------------
// Bihar land-unit conversions (1 Katha = 4.366 Decimal = 1901.83 sq.ft)
// ---------------------------------------------------------------------------
class SurveyBihar {
  const SurveyBihar._();

  static const double sqFtPerKatha =
      SurveySettings.defaultDecimalPerKatha * SurveySettings.sqFtPerDecimal;

  static ({
    double sqM,
    double sqFt,
    double decimal,
    double katha,
    double dhur,
    double bigha,
    double acre,
  }) convert(double sqM) {
    final safe = sqM.isFinite && sqM > 0.0 ? sqM : 0.0;
    return (
      sqM: safe,
      sqFt: SurveySettings.sqFeet(safe),
      decimal: SurveySettings.decimal(safe),
      katha: SurveySettings.katha(safe),
      dhur: SurveySettings.dhur(safe),
      bigha: SurveySettings.bigha(safe),
      acre: SurveySettings.acre(safe),
    );
  }

  static String oneLine(double sqM) {
    final a = convert(sqM);
    return '${a.katha.toStringAsFixed(3)} Katha | ${a.dhur.toStringAsFixed(2)} Dhur | '
        '${a.bigha.toStringAsFixed(4)} Bigha | ${a.decimal.toStringAsFixed(2)} Dismil | '
        '${a.sqFt.toStringAsFixed(1)} sq.ft';
  }

  static String utmLine(double lat, double lon) {
    final u = SurveySettings.latLonToUtm(lat, lon);
    return 'E ${u[1].toStringAsFixed(2)}  N ${u[0].toStringAsFixed(2)}';
  }

  static double sqMFromKatha(double k) =>
      k * sqFtPerKatha / SurveySettings.sqFtPerSqM;
  static double sqMFromDhur(double d) => sqMFromKatha(d / 20.0);
  static double sqMFromBigha(double b) => sqMFromKatha(b * 20.0);
  static double sqMFromDecimal(double d) =>
      d * SurveySettings.sqFtPerDecimal / SurveySettings.sqFtPerSqM;
  static double sqMFromSqFt(double f) => f / SurveySettings.sqFtPerSqM;
}

// ---------------------------------------------------------------------------
// Polygon + georeference auditor
// ---------------------------------------------------------------------------
class PolygonAudit {
  const PolygonAudit({
    required this.vertexCount,
    required this.gapM,
    required this.isUnclosed,
    required this.selfIntersects,
    required this.duplicatePairs,
    required this.degenerate,
  });

  final int vertexCount;
  final double gapM;
  final bool isUnclosed;
  final bool selfIntersects;
  final List<List<int>> duplicatePairs;
  final bool degenerate;

  bool get hasProblem =>
      isUnclosed || selfIntersects || duplicatePairs.isNotEmpty || degenerate;
}

class SurveyAudit {
  const SurveyAudit._();

  static const double duplicateTolM = 0.02; // 2 cm
  static const double georefRmsWarnM = 0.05; // 5 cm

  /// True when all points lie (almost) on one line.
  static bool collinear(
    List<double> xs,
    List<double> ys, {
    double absTol = 0.02,
    double relTol = 0.0,
  }) {
    final n = math.min(xs.length, ys.length);
    if (n < 3) return false;
    var bi = 0;
    var bj = 1;
    var best = -1.0;
    for (var i = 0; i < n; i++) {
      for (var j = i + 1; j < n; j++) {
        final dx = xs[j] - xs[i];
        final dy = ys[j] - ys[i];
        final d2 = dx * dx + dy * dy;
        if (d2 > best) {
          best = d2;
          bi = i;
          bj = j;
        }
      }
    }
    final span = math.sqrt(best);
    if (!(span > 1e-9)) return true;
    final ux = (xs[bj] - xs[bi]) / span;
    final uy = (ys[bj] - ys[bi]) / span;
    var maxPerp = 0.0;
    for (var k = 0; k < n; k++) {
      final perp = ((xs[k] - xs[bi]) * uy - (ys[k] - ys[bi]) * ux).abs();
      if (perp > maxPerp) maxPerp = perp;
    }
    return maxPerp <= math.max(absTol, relTol * span);
  }

  /// Audits a polygon / polyline (planar UTM 45N metres).
  /// [implicitClosed] = true for rings whose last edge back to the first
  /// vertex is implied (survey polygons). With [gapOnly] only a near-closing
  /// gap (2 cm .. 2 m) is reported.
  static PolygonAudit auditPolygon(
    List<LatLng> pts, {
    bool implicitClosed = true,
    bool report = true,
    bool gapOnly = false,
    String label = '',
  }) {
    final n = pts.length;
    if (n < 3) {
      return const PolygonAudit(
        vertexCount: 0,
        gapM: 0,
        isUnclosed: false,
        selfIntersects: false,
        duplicatePairs: <List<int>>[],
        degenerate: false,
      );
    }
    final xs = List<double>.filled(n, 0.0);
    final ys = List<double>.filled(n, 0.0);
    for (var i = 0; i < n; i++) {
      final p = pts[i];
      if (!p.latitude.isFinite || !p.longitude.isFinite) {
        return const PolygonAudit(
          vertexCount: 0,
          gapM: 0,
          isUnclosed: false,
          selfIntersects: false,
          duplicatePairs: <List<int>>[],
          degenerate: false,
        );
      }
      final u = SurveySettings.latLonToUtm(p.latitude, p.longitude);
      xs[i] = u[1];
      ys[i] = u[0];
    }
    double dist(int i, int j) {
      final dx = xs[i] - xs[j];
      final dy = ys[i] - ys[j];
      return math.sqrt(dx * dx + dy * dy);
    }

    final gap = dist(0, n - 1);
    final unclosed = !implicitClosed && gap > duplicateTolM;

    final dups = <List<int>>[];
    if (!gapOnly) {
      const cellSize = duplicateTolM * 2.0;
      final buckets = <int, List<int>>{};
      int packKey(int cx, int cy) =>
          ((cx & 0x7FFFFFFF) << 31) ^ (cy & 0x7FFFFFFF);
      for (var i = 0; i < n; i++) {
        final cx = (xs[i] / cellSize).floor();
        final cy = (ys[i] / cellSize).floor();
        (buckets[packKey(cx, cy)] ??= <int>[]).add(i);
      }
      for (var i = 0; i < n && dups.length < 5; i++) {
        final cx = (xs[i] / cellSize).floor();
        final cy = (ys[i] / cellSize).floor();
        for (var dy = -1; dy <= 1 && dups.length < 5; dy++) {
          for (var dx = -1; dx <= 1 && dups.length < 5; dx++) {
            final cell = buckets[packKey(cx + dx, cy + dy)];
            if (cell == null) continue;
            for (final j in cell) {
              if (j <= i) continue;
              if (i == 0 && j == n - 1 && !implicitClosed) continue;
              if (dist(i, j) <= duplicateTolM) dups.add(<int>[i, j]);
            }
          }
        }
      }
    }
    final selfX = !gapOnly && n >= 4 && SurveyAI.hasSelfIntersection(pts);
    final degenerate = !gapOnly && collinear(xs, ys, absTol: duplicateTolM);

    final audit = PolygonAudit(
      vertexCount: n,
      gapM: gap,
      isUnclosed: unclosed,
      selfIntersects: selfX,
      duplicatePairs: dups,
      degenerate: degenerate,
    );

    if (report) {
      final prefix = label.isEmpty ? '' : '$label: ';
      if (gapOnly) {
        if (unclosed && gap <= 2.0) {
          SurveyAI.warn(
            SurveyCoPilot.t('बॉर्डर खुला है', 'Open Boundary'),
            '$prefix${SurveyCoPilot.t('पहले-आख़िरी पॉइंट में', 'gap between first & last point:')} '
            '${(gap * 100).toStringAsFixed(1)} cm',
            source: 'Geometry',
          );
        }
      } else if (audit.hasProblem) {
        final parts = <String>[];
        if (selfX) {
          parts.add(SurveyCoPilot.t('किनारे आपस में कटते हैं', 'edges cross'));
        }
        if (unclosed) {
          parts.add(SurveyCoPilot.t(
            'बॉर्डर खुला (gap ${(gap * 100).toStringAsFixed(1)} cm)',
            'unclosed gap ${(gap * 100).toStringAsFixed(1)} cm',
          ));
        }
        if (dups.isNotEmpty) {
          final d = dups.first;
          parts.add(SurveyCoPilot.t(
            'डुप्लिकेट पॉइंट #${d[0] + 1}/#${d[1] + 1} (≤2 cm)',
            'duplicate pts #${d[0] + 1}/#${d[1] + 1} (≤2 cm)',
          ));
        }
        if (degenerate) {
          parts.add(
              SurveyCoPilot.t('सारे पॉइंट एक सीध में', 'all points collinear'));
        }
        final text = '$prefix${parts.join(' • ')}';
        if (selfX) {
          SurveyAI.error(
            SurveyCoPilot.t('ज्योमेट्री त्रुटि', 'Geometry Error'),
            text,
            source: 'Geometry',
          );
        } else {
          SurveyAI.warn(
            SurveyCoPilot.t('ज्योमेट्री जाँच', 'Geometry Check'),
            text,
            source: 'Geometry',
          );
        }
      }
    }
    return audit;
  }

  /// Flags collinear control points (3+ pairs) in the georeference tool.
  /// Returns true when the control geometry is degenerate.
  static bool auditGeorefControl({
    required List<LatLng> targets,
    required double rmsMeters,
    String layerName = 'Layer',
  }) {
    if (targets.length < 3) return false;
    final xs = <double>[];
    final ys = <double>[];
    for (final p in targets) {
      if (!p.latitude.isFinite || !p.longitude.isFinite) return false;
      final u = SurveySettings.latLonToUtm(p.latitude, p.longitude);
      xs.add(u[1]);
      ys.add(u[0]);
    }
    final bad = collinear(xs, ys, absTol: 0.05, relTol: 0.03);
    if (bad) {
      SurveyAI.error(
        SurveyCoPilot.t('जियोरेफ़ पॉइंट एक सीध में', 'Georef Points Collinear'),
        SurveyCoPilot.t(
          '$layerName: कंट्रोल पॉइंट एक ही सीध में आ गए हैं — कृपया नक्शे के अलग-अलग कोनों पर पॉइंट चुनें',
          '$layerName: control points nearly in a line — pick well-spread corners',
        ),
        source: 'Georef',
      );
    }
    return bad;
  }
}

// ---------------------------------------------------------------------------
// Optional cloud AI (opt-in: needs API key in Settings -> AI Co-Pilot)
// Only the diagnostic text is sent — never coordinates or project data.
// ---------------------------------------------------------------------------
String _safeSurveyCloudError(int statusCode, String body, String apiKey) {
  var message = '';
  try {
    final decoded = jsonDecode(body);
    if (decoded is Map) {
      final error = decoded['error'];
      if (error is Map && error['message'] is String) {
        message = (error['message'] as String).trim();
      }
    }
  } catch (_) {}
  if (apiKey.isNotEmpty) {
    message = message.replaceAll(apiKey, '[redacted]');
  }
  message = message.replaceAll(RegExp(r'[\\r\\n\\t]+'), ' ').trim();
  if (message.length > 180) {
    message = '${message.substring(0, 180)}…';
  }
  return message.isEmpty ? 'HTTP $statusCode' : 'HTTP $statusCode: $message';
}

Uri cloudAiUri(String key) {
  if (key.startsWith('sk-ant-')) {
    return Uri.https('api.anthropic.com', '/v1/messages');
  }
  if (key.startsWith('sk-or-')) {
    return Uri.https('openrouter.ai', '/api/v1/chat/completions');
  }
  return Uri.https('api.openai.com', '/v1/chat/completions');
}

String cloudAiModel(String key, String cfg) {
  if (key.startsWith('sk-ant-')) {
    final ok = cfg.startsWith('claude-') && !cfg.startsWith('claude-3');
    return ok ? cfg : 'claude-haiku-5-5';
  }
  if (key.startsWith('sk-or-')) {
    return cfg.contains('/') ? cfg : 'openrouter/free';
  }
  final ok = cfg.startsWith('gpt-') && !cfg.startsWith('gpt-4');
  return ok ? cfg : 'gpt-6-luna';
}

String cloudAiTokenField(String key) =>
    key.startsWith('sk-or-') ? 'max_tokens' : 'max_completion_tokens';

class SurveyCloudAi {
  const SurveyCloudAi._();

  static bool get enabled =>
      SurveySettings.aiCloudEnabled &&
      SurveySettings.aiApiKey.trim().isNotEmpty;

  static Future<String> explain(SurveyDiagnostic d) async {
    if (!enabled) {
      return SurveyCoPilot.t(
          'Cloud AI अभी बंद है (Settings में जाकर चालू करें)',
          'Cloud AI is off (Settings → AI Co-Pilot)');
    }
    final key = SurveySettings.aiApiKey.trim();
    final isClaude = key.startsWith('sk-ant-');
    final isOpenAi = key.startsWith('sk-') && !isClaude;
    final isGemini = !isClaude && !isOpenAi;
    final cfg = SurveySettings.aiCloudModel.trim();
    final sysTxt = 'You are a field assistant for an RTK GNSS land surveyor in '
        'Bihar, India (UTM ${SurveySettings.zoneLabel}, 1 Katha = ${(SurveySettings.kathaSqFt / 435.6).toStringAsFixed(3)} Decimal). Reply in '
        '${SurveySettings.aiHindiAlerts ? 'simple Hindi (Devanagari)' : 'simple English'}, '
        'max 4 short lines, practical field steps only.';
    final usrTxt =
        'App diagnostic [${d.severity.name}] ${d.source} · ${d.title}: ${d.detail}. '
        'Explain the likely cause and what to do now.';
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final HttpClientRequest req;
      final List<int> body;
      if (isGemini) {
        final model = SurveySettings.geminiModelFallbacks.contains(cfg)
            ? cfg
            : SurveySettings.defaultGeminiModel;
        req = await client.postUrl(Uri.parse(
            'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent'));
        req.headers.set('content-type', 'application/json');
        req.headers.set('x-goog-api-key', key);
        body = utf8.encode(jsonEncode({
          'system_instruction': {
            'parts': [
              {'text': sysTxt}
            ]
          },
          'contents': [
            {
              'role': 'user',
              'parts': [
                {'text': usrTxt}
              ]
            }
          ],
        }));
      } else if (isClaude) {
        final model = cloudAiModel(key, cfg);
        req = await client.postUrl(cloudAiUri(key));
        req.headers.set('content-type', 'application/json');
        req.headers.set('x-api-key', key);
        req.headers.set('anthropic-version', '2023-06-01');
        body = utf8.encode(jsonEncode({
          'model': model,
          'max_tokens': 4096,
          'system': sysTxt,
          'messages': [
            {'role': 'user', 'content': usrTxt}
          ],
        }));
      } else {
        final model = cloudAiModel(key, cfg);
        req = await client.postUrl(cloudAiUri(key));
        req.headers.set('content-type', 'application/json');
        req.headers.set('Authorization', 'Bearer $key');
        body = utf8.encode(jsonEncode({
          'model': model,
          cloudAiTokenField(key): 4096,
          'messages': [
            {'role': 'system', 'content': sysTxt},
            {'role': 'user', 'content': usrTxt}
          ],
        }));
      }
      req.contentLength = body.length;
      req.add(body);
      final resp = await req.close().timeout(const Duration(seconds: 30));
      final responseBytes =
          await resp.fold<BytesBuilder>(BytesBuilder(), (b, chunk) {
        if (b.length + chunk.length > 1024 * 1024) {
          throw const FormatException('Cloud AI response exceeds 1 MiB');
        }
        b.add(chunk);
        return b;
      }).timeout(const Duration(seconds: 30));
      final text = utf8.decode(responseBytes.takeBytes());
      if (resp.statusCode != 200) {
        return 'Cloud AI API error: ${_safeSurveyCloudError(resp.statusCode, text, key)}';
      }
      final j = jsonDecode(text);
      if (j is Map) {
        if (isGemini && j['candidates'] is List) {
          final parts =
              (j['candidates'] as List).firstOrNull?['content']?['parts'];
          if (parts is List) {
            final out = parts
                .whereType<Map>()
                .map((p) => p['text']?.toString() ?? '')
                .join()
                .trim();
            if (out.isNotEmpty) return out;
          }
        } else if (isClaude && j['content'] is List) {
          final out = (j['content'] as List)
              .whereType<Map>()
              .where((c) => c['type'] == 'text')
              .map((c) => c['text']?.toString() ?? '')
              .join()
              .trim();
          if (out.isNotEmpty) return out;
        } else if (isOpenAi && j['choices'] is List) {
          final out = ((j['choices'] as List)
                      .firstOrNull?['message']?['content']
                      ?.toString() ??
                  '')
              .trim();
          if (out.isNotEmpty) return out;
        }
      }
      return SurveyCoPilot.t('कोई जवाब नहीं मिला', 'No answer received');
    } catch (_) {
      return SurveyCoPilot.t(
          'Cloud AI से संपर्क नहीं हो पा रहा, कृपया इंटरनेट जाँचें',
          'Cloud AI unavailable (check internet)');
    } finally {
      client.close(force: true);
    }
  }
}

// ---------------------------------------------------------------------------
// Compact, collapsible AI status badge (never blocks the map)
// ---------------------------------------------------------------------------
class SurveyAiBadge extends StatefulWidget {
  const SurveyAiBadge({super.key});

  @override
  State<SurveyAiBadge> createState() => _SurveyAiBadgeState();
}

class _SurveyAiBadgeState extends State<SurveyAiBadge> {
  static bool _expanded = false;
  late final Listenable _merged =
      Listenable.merge(<Listenable>[SurveyCoPilot.status, SurveyCoPilot.hint]);

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _merged,
      builder: (context, _) {
        final st = SurveyCoPilot.status.value;
        final (Color c, String label, IconData icon) = switch (st) {
          AiStatus.optimal => (
              SurveyTheme.fixedGreen,
              'Optimal',
              Icons.auto_awesome
            ),
          AiStatus.optimizing => (SurveyTheme.cyan, 'Optimizing', Icons.speed),
          AiStatus.rtkWarning => (
              SurveyTheme.cyan,
              'RTK Warning',
              Icons.satellite_alt
            ),
        };
        final showLabel = _expanded || st != AiStatus.optimal;
        return Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => setState(() => _expanded = !_expanded),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xCC060A12),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: c.withOpacity(0.8), width: 1.0),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 13, color: c),
                  if (showLabel) ...[
                    const SizedBox(width: 5),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        color: c,
                      ),
                    ),
                  ],
                  if (_expanded) ...[
                    const SizedBox(width: 6),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 170),
                      child: Text(
                        SurveyCoPilot.hint.value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 10,
                          color: Colors.white70,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
