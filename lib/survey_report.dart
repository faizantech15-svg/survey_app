import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:latlong2/latlong.dart';
import 'package:share_plus/share_plus.dart';

import 'survey_settings.dart';
import 'survey_theme.dart';
import 'units.dart';

class SurveyReportGenerator {
  SurveyReportGenerator._();

  static String buildReport({
    required String projectName,
    required List<LatLng> points,
    required List<String> names,
    required List<String> remarks,
    required List<String> statuses,
    required String areaUnitLabel,
    required double katthaSqFt,
  }) {
    final hi = SurveySettings.aiHindiAlerts;
    final now = DateTime.now();
    final dateStr =
        '${now.day.toString().padLeft(2, '0')}-${now.month.toString().padLeft(2, '0')}-${now.year} '
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

    final buf = StringBuffer();
    buf.writeln('====================================');
    buf.writeln(hi
        ? 'M.F PLUS — डिजिटल भूमि सर्वेक्षण रिपोर्ट'
        : 'M.F PLUS — DIGITAL LAND SURVEY REPORT');
    buf.writeln('====================================');
    buf.writeln(hi ? 'प्रोजेक्ट: $projectName' : 'Project: $projectName');
    buf.writeln(hi ? 'दिनांक व समय: $dateStr' : 'Date & Time: $dateStr');
    buf.writeln(hi
        ? 'कुल रिकॉर्ड पॉइंट: ${points.length}'
        : 'Total Points: ${points.length}');

    final fixedCount =
        statuses.where((s) => s.toUpperCase().contains('FIX')).length;
    if (points.isNotEmpty) {
      buf.writeln(hi
          ? 'RTK Fixed पॉइंट: $fixedCount / ${points.length}'
          : 'RTK Fixed Points: $fixedCount / ${points.length}');
    }
    buf.writeln('------------------------------------');

    if (points.length >= 3) {
      final projected = _toLocalMeters(points);
      final areaSqM = _polygonAreaSqM(projected);
      final areaSqFt = areaSqM * 10.7639104167;
      final dismil = areaSqFt / 435.6;
      final totalKattha = katthaSqFt > 0 ? (areaSqFt / katthaSqFt) : 0.0;
      final bigha = (totalKattha / 20.0).floor();
      final remKattha = totalKattha - (bigha * 20.0);
      final wholeKattha = remKattha.floor();
      final dhur = (remKattha - wholeKattha) * 20.0;

      buf.writeln(hi ? '1. रकबा विवरण (AREA SUMMARY)' : '1. AREA SUMMARY');
      buf.writeln(hi
          ? '• स्थानीय मान ($areaUnitLabel): $bigha बीघा, $wholeKattha कट्ठा, ${dhur.toStringAsFixed(2)} धुर'
          : '• Local ($areaUnitLabel): $bigha Bigha, $wholeKattha Kattha, ${dhur.toStringAsFixed(2)} Dhur');
      buf.writeln(hi
          ? '• कुल कट्ठा: ${totalKattha.toStringAsFixed(3)} कट्ठा'
          : '• Total Kattha: ${totalKattha.toStringAsFixed(3)} Kattha');
      buf.writeln(hi
          ? '• डिसमिल (Dismil): ${dismil.toStringAsFixed(2)} डिसमिल'
          : '• Dismil: ${dismil.toStringAsFixed(2)} Dismil');
      buf.writeln(hi
          ? '• वर्ग फ़ीट: ${areaSqFt.toStringAsFixed(1)} sq.ft'
          : '• Square Feet: ${areaSqFt.toStringAsFixed(1)} sq.ft');
      buf.writeln(hi
          ? '• वर्ग मीटर: ${areaSqM.toStringAsFixed(2)} sq.m'
          : '• Square Meters: ${areaSqM.toStringAsFixed(2)} sq.m');

      var perimeterM = 0.0;
      buf.writeln('');
      buf.writeln(hi ? '2. भुजाओं की लंबाई (SIDES)' : '2. BOUNDARY SIDES');
      for (var i = 0; i < projected.length; i++) {
        final j = (i + 1) % projected.length;
        final lenM = _dist2D(projected[i], projected[j]);
        perimeterM += lenM;
        final lenFt = lenM * 3.280839895;
        final n1 = i < names.length ? names[i] : 'P${i + 1}';
        final n2 = j < names.length ? names[j] : 'P${j + 1}';
        buf.writeln(
            '• $n1 → $n2: ${lenFt.toStringAsFixed(2)} ft (${lenM.toStringAsFixed(2)} m | ${SurveyUnits.jaribKadi(lenM)})');
      }
      buf.writeln(hi
          ? '• कुल परिमाप: ${(perimeterM * 3.280839895).toStringAsFixed(2)} ft (${perimeterM.toStringAsFixed(2)} m)'
          : '• Total Perimeter: ${(perimeterM * 3.280839895).toStringAsFixed(2)} ft (${perimeterM.toStringAsFixed(2)} m)');

      if (projected.length == 4) {
        final d1M = _dist2D(projected[0], projected[2]);
        final d2M = _dist2D(projected[1], projected[3]);
        final n0 = names.isNotEmpty ? names[0] : 'P1';
        final n1 = names.length > 1 ? names[1] : 'P2';
        final n2 = names.length > 2 ? names[2] : 'P3';
        final n3 = names.length > 3 ? names[3] : 'P4';
        buf.writeln('');
        buf.writeln(hi ? '3. विकर्ण (DIAGONALS)' : '3. DIAGONALS');
        buf.writeln(
            '• $n0 ↔ $n2: ${(d1M * 3.280839895).toStringAsFixed(2)} ft (${d1M.toStringAsFixed(2)} m)');
        buf.writeln(
            '• $n1 ↔ $n3: ${(d2M * 3.280839895).toStringAsFixed(2)} ft (${d2M.toStringAsFixed(2)} m)');
      }
      buf.writeln('------------------------------------');
    } else if (points.length == 2) {
      final projected = _toLocalMeters(points);
      final lenM = _dist2D(projected[0], projected[1]);
      final lenFt = lenM * 3.280839895;
      buf.writeln(hi
          ? 'दूरी (${names[0]} → ${names[1]}): ${lenFt.toStringAsFixed(2)} ft (${lenM.toStringAsFixed(2)} m | ${(lenFt / 66.0).toStringAsFixed(2)} जरीब)'
          : 'Distance (${names[0]} → ${names[1]}): ${lenFt.toStringAsFixed(2)} ft (${lenM.toStringAsFixed(2)} m)');
      buf.writeln('------------------------------------');
    }

    if (points.isNotEmpty) {
      buf.writeln(hi
          ? '4. पॉइंट निर्देशांक सूची (COORDINATES)'
          : '4. POINT COORDINATES');
      for (var i = 0; i < points.length; i++) {
        final p = points[i];
        final name = i < names.length ? names[i] : 'P${i + 1}';
        final rem = (i < remarks.length && remarks[i].trim().isNotEmpty)
            ? ' [${remarks[i].trim()}]'
            : '';
        final st = (i < statuses.length && statuses[i].trim().isNotEmpty)
            ? ' (${statuses[i].trim()})'
            : '';
        final utm = SurveyUnits.latLonToUtm(p.latitude, p.longitude);
        buf.writeln(
            '${i + 1}. $name$rem$st: ${p.latitude.toStringAsFixed(7)}, ${p.longitude.toStringAsFixed(7)} | E:${utm[1].toStringAsFixed(2)} N:${utm[0].toStringAsFixed(2)}');
      }
      buf.writeln('====================================');
    } else {
      buf.writeln(hi
          ? 'इस प्रोजेक्ट में अभी कोई पॉइंट सेव नहीं है।'
          : 'No saved points in this project yet.');
    }

    return buf.toString();
  }

  static Future<void> showPlotParchaSheet(
    BuildContext context, {
    String projectName = 'M.F PLUS Survey',
    required List<LatLng> ring,
    String? plotNumber,
  }) async {
    final names = [for (var i = 0; i < ring.length; i++) 'C${i + 1}'];
    final remarks = [
      for (var i = 0; i < ring.length; i++)
        plotNumber != null && plotNumber.isNotEmpty
            ? 'Khesra $plotNumber Corner ${i + 1}'
            : 'Plot Corner ${i + 1}'
    ];
    final statuses = List<String>.filled(ring.length, 'PLOT');
    final title = plotNumber != null && plotNumber.isNotEmpty
        ? '$projectName — Khesra $plotNumber'
        : '$projectName — Selected Plot';
    await showReportSheet(
      context,
      projectName: title,
      points: ring,
      names: names,
      remarks: remarks,
      statuses: statuses,
      areaUnitLabel: '4.366 Dismil/Katha',
      katthaSqFt: SurveySettings.kathaSqFt,
    );
  }

  static Future<void> showReportSheet(
    BuildContext context, {
    required String projectName,
    required List<LatLng> points,
    required List<String> names,
    required List<String> remarks,
    required List<String> statuses,
    required String areaUnitLabel,
    required double katthaSqFt,
  }) async {
    final report = buildReport(
      projectName: projectName,
      points: points,
      names: names,
      remarks: remarks,
      statuses: statuses,
      areaUnitLabel: areaUnitLabel,
      katthaSqFt: katthaSqFt,
    );
    final hi = SurveySettings.aiHindiAlerts;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: SurveyTheme.surfaceCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.description_outlined,
                      color: SurveyTheme.cyan),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      hi ? 'तैयार भूमि नापी रिपोर्ट' : 'Survey Field Report',
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Container(
                constraints: const BoxConstraints(maxHeight: 340),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: SurveyTheme.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: SurveyTheme.border),
                ),
                child: SingleChildScrollView(
                  child: SelectableText(
                    report,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12.5,
                      height: 1.4,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.copy, size: 18),
                      label: Text(hi ? 'रिपोर्ट कॉपी करें' : 'Copy Report'),
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: report));
                        if (ctx.mounted) {
                          ScaffoldMessenger.of(ctx).showSnackBar(
                            SnackBar(
                              content: Text(hi
                                  ? 'नापी रिपोर्ट कॉपी हो गई'
                                  : 'Survey report copied'),
                            ),
                          );
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      icon: const Icon(Icons.share, size: 18),
                      label: Text(hi ? 'WhatsApp / Share' : 'Share Report'),
                      onPressed: () async {
                        await Share.share(
                          report,
                          subject: 'Survey Report - $projectName',
                        );
                      },
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  static List<Offset> _toLocalMeters(List<LatLng> pts) {
    final lat0 = pts.first.latitude;
    final lon0 = pts.first.longitude;
    const mPerDegLat = 111320.0;
    final mPerDegLon = mPerDegLat * math.cos(lat0 * math.pi / 180.0);
    return pts
        .map((p) => Offset(
              (p.longitude - lon0) * mPerDegLon,
              (p.latitude - lat0) * mPerDegLat,
            ))
        .toList(growable: false);
  }

  static double _polygonAreaSqM(List<Offset> pts) {
    var sum = 0.0;
    for (var i = 0; i < pts.length; i++) {
      final j = (i + 1) % pts.length;
      sum += pts[i].dx * pts[j].dy - pts[j].dx * pts[i].dy;
    }
    return sum.abs() * 0.5;
  }

  static double _dist2D(Offset a, Offset b) {
    final dx = b.dx - a.dx;
    final dy = b.dy - a.dy;
    return math.sqrt(dx * dx + dy * dy);
  }
}
