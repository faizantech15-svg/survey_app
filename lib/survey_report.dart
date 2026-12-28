import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:latlong2/latlong.dart';
import 'package:share_plus/share_plus.dart';

import 'survey_settings.dart';
import 'survey_theme.dart';
import 'units.dart';

class BiharKhatiyanDetails {
  const BiharKhatiyanDetails({
    this.mouza = '',
    this.thanaNo = '',
    this.khataNo = '',
    this.khesraNo = '',
    this.raiyatName = '',
    this.aminName = '',
    this.north = '',
    this.south = '',
    this.east = '',
    this.west = '',
  });

  final String mouza;
  final String thanaNo;
  final String khataNo;
  final String khesraNo;
  final String raiyatName;
  final String aminName;
  final String north;
  final String south;
  final String east;
  final String west;

  bool get hasAny =>
      mouza.trim().isNotEmpty ||
      thanaNo.trim().isNotEmpty ||
      khataNo.trim().isNotEmpty ||
      khesraNo.trim().isNotEmpty ||
      raiyatName.trim().isNotEmpty ||
      aminName.trim().isNotEmpty ||
      north.trim().isNotEmpty ||
      south.trim().isNotEmpty ||
      east.trim().isNotEmpty ||
      west.trim().isNotEmpty;

  bool get hasChauhaddi =>
      north.trim().isNotEmpty ||
      south.trim().isNotEmpty ||
      east.trim().isNotEmpty ||
      west.trim().isNotEmpty;
}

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
    BiharKhatiyanDetails khatiyan = const BiharKhatiyanDetails(),
  }) {
    final hi = SurveySettings.aiHindiAlerts;
    final now = DateTime.now();
    final dateStr =
        '${now.day.toString().padLeft(2, '0')}-${now.month.toString().padLeft(2, '0')}-${now.year} '
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

    final buf = StringBuffer();
    buf.writeln('====================================');
    buf.writeln(hi
        ? 'M.F PLUS — बिहार अमीन डिजिटल नापी पर्चा'
        : 'M.F PLUS — BIHAR AMIN SURVEY PARCHA');
    buf.writeln('====================================');
    buf.writeln(hi ? 'प्रोजेक्ट: $projectName' : 'Project: $projectName');
    buf.writeln(hi ? 'दिनांक व समय: $dateStr' : 'Date & Time: $dateStr');
    if (khatiyan.aminName.trim().isNotEmpty) {
      buf.writeln(hi
          ? 'अमीन / सर्वेयर: ${khatiyan.aminName.trim()}'
          : 'Amin / Surveyor: ${khatiyan.aminName.trim()}');
    }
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

    if (khatiyan.hasAny) {
      buf.writeln(hi
          ? '0. खतियान एवं चौहद्दी (KHATIYAN & CHAUHADDI)'
          : '0. KHATIYAN & BOUNDARY DETAILS');
      if (khatiyan.mouza.trim().isNotEmpty) {
        buf.writeln(hi
            ? '• मौज़ा (Mouza): ${khatiyan.mouza.trim()}'
            : '• Mouza / Village: ${khatiyan.mouza.trim()}');
      }
      if (khatiyan.thanaNo.trim().isNotEmpty) {
        buf.writeln(hi
            ? '• थाना नं. (Thana No.): ${khatiyan.thanaNo.trim()}'
            : '• Thana No.: ${khatiyan.thanaNo.trim()}');
      }
      if (khatiyan.khataNo.trim().isNotEmpty) {
        buf.writeln(hi
            ? '• खाता नं. (Khata No.): ${khatiyan.khataNo.trim()}'
            : '• Khata No.: ${khatiyan.khataNo.trim()}');
      }
      if (khatiyan.khesraNo.trim().isNotEmpty) {
        buf.writeln(hi
            ? '• खेसरा / प्लॉट नं.: ${khatiyan.khesraNo.trim()}'
            : '• Khesra / Plot No.: ${khatiyan.khesraNo.trim()}');
      }
      if (khatiyan.raiyatName.trim().isNotEmpty) {
        buf.writeln(hi
            ? '• रैयत का नाम: ${khatiyan.raiyatName.trim()}'
            : '• Raiyat / Owner: ${khatiyan.raiyatName.trim()}');
      }
      if (khatiyan.hasChauhaddi) {
        buf.writeln(
            hi ? '  --- चौहद्दी (Chauhaddi) ---' : '  --- Boundaries ---');
        if (khatiyan.north.trim().isNotEmpty) {
          buf.writeln(hi
              ? '  उत्तर (North): ${khatiyan.north.trim()}'
              : '  North: ${khatiyan.north.trim()}');
        }
        if (khatiyan.south.trim().isNotEmpty) {
          buf.writeln(hi
              ? '  दक्षिण (South): ${khatiyan.south.trim()}'
              : '  South: ${khatiyan.south.trim()}');
        }
        if (khatiyan.east.trim().isNotEmpty) {
          buf.writeln(hi
              ? '  पूरब (East): ${khatiyan.east.trim()}'
              : '  East: ${khatiyan.east.trim()}');
        }
        if (khatiyan.west.trim().isNotEmpty) {
          buf.writeln(hi
              ? '  पश्चिम (West): ${khatiyan.west.trim()}'
              : '  West: ${khatiyan.west.trim()}');
        }
      }
      buf.writeln('------------------------------------');
    }
    if (points.length >= 3) {
      final areaSqM = () {
        final utmPts = points
            .map((p) => SurveyUnits.latLonToUtm(p.latitude, p.longitude))
            .toList(growable: false);
        var sum = 0.0;
        for (var i = 0; i < utmPts.length; i++) {
          final j = (i + 1) % utmPts.length;
          sum += utmPts[i][1] * utmPts[j][0] - utmPts[j][1] * utmPts[i][0];
        }
        return sum.abs() * 0.5;
      }();
      final areaSqFt = areaSqM * 10.7639104167;
      final dismil = areaSqFt / 435.6;
      final totalKattha = katthaSqFt > 0 ? (areaSqFt / katthaSqFt) : 0.0;
      final bigha = (totalKattha / 20.0).floor();
      final remKattha = totalKattha - (bigha * 20.0);
      final wholeKattha = remKattha.floor();
      final remDhur = (remKattha - wholeKattha) * 20.0;
      final wholeDhur = remDhur.floor();
      final dhurki = (remDhur - wholeDhur) * 20.0;

      buf.writeln(hi ? '1. रकबा विवरण (AREA SUMMARY)' : '1. AREA SUMMARY');
      buf.writeln(hi
          ? '• स्थानीय मान ($areaUnitLabel): $bigha बीघा, $wholeKattha कट्ठा, $wholeDhur धुर, ${dhurki.toStringAsFixed(1)} धुरकी'
          : '• Local ($areaUnitLabel): $bigha Bigha, $wholeKattha Kattha, $wholeDhur Dhur, ${dhurki.toStringAsFixed(1)} Dhurki');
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
      for (var i = 0; i < points.length; i++) {
        final j = (i + 1) % points.length;
        final lenM = SurveyUnits.utmDistanceMeters(
          points[i].latitude,
          points[i].longitude,
          points[j].latitude,
          points[j].longitude,
        );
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

      if (points.length == 4) {
        final d1M = SurveyUnits.utmDistanceMeters(
          points[0].latitude,
          points[0].longitude,
          points[2].latitude,
          points[2].longitude,
        );
        final d2M = SurveyUnits.utmDistanceMeters(
          points[1].latitude,
          points[1].longitude,
          points[3].latitude,
          points[3].longitude,
        );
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
      final lenM = SurveyUnits.utmDistanceMeters(
        points[0].latitude,
        points[0].longitude,
        points[1].latitude,
        points[1].longitude,
      );
      final lenFt = lenM * 3.280839895;
      final n0 = names.isNotEmpty ? names[0] : 'P1';
      final n1 = names.length > 1 ? names[1] : 'P2';
      buf.writeln(hi
          ? 'दूरी ($n0 → $n1): ${lenFt.toStringAsFixed(2)} ft (${lenM.toStringAsFixed(2)} m | ${SurveyUnits.jaribKadi(lenM)})'
          : 'Distance ($n0 → $n1): ${lenFt.toStringAsFixed(2)} ft (${lenM.toStringAsFixed(2)} m)');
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
    final dismilPerKatha =
        (SurveySettings.kathaSqFt / 435.6).toStringAsFixed(3);
    await showReportSheet(
      context,
      projectName: title,
      points: ring,
      names: names,
      remarks: remarks,
      statuses: statuses,
      areaUnitLabel: '$dismilPerKatha Dismil/Katha',
      katthaSqFt: SurveySettings.kathaSqFt,
      initialKhesra: plotNumber ?? '',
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
    String initialKhesra = '',
  }) async {
    final hi = SurveySettings.aiHindiAlerts;
    final mouzaCtrl = TextEditingController();
    final thanaCtrl = TextEditingController();
    final khataCtrl = TextEditingController();
    final khesraCtrl = TextEditingController(text: initialKhesra);
    final raiyatCtrl = TextEditingController();
    final aminCtrl = TextEditingController();
    final northCtrl = TextEditingController();
    final southCtrl = TextEditingController();
    final eastCtrl = TextEditingController();
    final westCtrl = TextEditingController();
    var showKhatiyanForm = initialKhesra.trim().isNotEmpty;

    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: SurveyTheme.surfaceCard,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setSheetState) {
            final khatiyan = BiharKhatiyanDetails(
              mouza: mouzaCtrl.text,
              thanaNo: thanaCtrl.text,
              khataNo: khataCtrl.text,
              khesraNo: khesraCtrl.text,
              raiyatName: raiyatCtrl.text,
              aminName: aminCtrl.text,
              north: northCtrl.text,
              south: southCtrl.text,
              east: eastCtrl.text,
              west: westCtrl.text,
            );
            final report = buildReport(
              projectName: projectName,
              points: points,
              names: names,
              remarks: remarks,
              statuses: statuses,
              areaUnitLabel: areaUnitLabel,
              katthaSqFt: katthaSqFt,
              khatiyan: khatiyan,
            );

            Widget miniField(TextEditingController c, String label) {
              return TextField(
                controller: c,
                onChanged: (_) => setSheetState(() {}),
                style: const TextStyle(fontSize: 13),
                decoration: InputDecoration(
                  labelText: label,
                  isDense: true,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              );
            }

            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(ctx).viewInsets.bottom,
              ),
              child: SafeArea(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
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
                              hi
                                  ? 'तैयार अमीन नापी पर्चा'
                                  : 'Amin Survey Parcha',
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
                      const SizedBox(height: 4),
                      OutlinedButton.icon(
                        icon: Icon(
                          showKhatiyanForm
                              ? Icons.expand_less
                              : Icons.edit_note,
                          size: 18,
                          color: SurveyTheme.cyan,
                        ),
                        label: Text(
                          hi
                              ? (showKhatiyanForm
                                  ? 'खतियान व चौहद्दी फ़ॉर्म छिपाएँ'
                                  : 'खतियान व चौहद्दी जोड़ें (मौज़ा / खाता / खेसरा)')
                              : (showKhatiyanForm
                                  ? 'Hide Khatiyan & Chauhaddi Form'
                                  : 'Add Khatiyan & Chauhaddi Details'),
                        ),
                        onPressed: () => setSheetState(
                            () => showKhatiyanForm = !showKhatiyanForm),
                      ),
                      if (showKhatiyanForm) ...[
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: SurveyTheme.surface,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: SurveyTheme.border),
                          ),
                          child: Column(
                            children: [
                              Row(children: [
                                Expanded(
                                    child: miniField(mouzaCtrl,
                                        hi ? 'मौज़ा (Mouza)' : 'Mouza')),
                                const SizedBox(width: 8),
                                Expanded(
                                    child: miniField(thanaCtrl,
                                        hi ? 'थाना नं.' : 'Thana No.')),
                              ]),
                              const SizedBox(height: 8),
                              Row(children: [
                                Expanded(
                                    child: miniField(khataCtrl,
                                        hi ? 'खाता नं.' : 'Khata No.')),
                                const SizedBox(width: 8),
                                Expanded(
                                    child: miniField(khesraCtrl,
                                        hi ? 'खेसरा नं.' : 'Khesra No.')),
                              ]),
                              const SizedBox(height: 8),
                              Row(children: [
                                Expanded(
                                    child: miniField(raiyatCtrl,
                                        hi ? 'रैयत का नाम' : 'Raiyat Name')),
                                const SizedBox(width: 8),
                                Expanded(
                                    child: miniField(aminCtrl,
                                        hi ? 'अमीन का नाम' : 'Amin Name')),
                              ]),
                              const SizedBox(height: 8),
                              Row(children: [
                                Expanded(
                                    child: miniField(northCtrl,
                                        hi ? 'उत्तर चौहद्दी' : 'North')),
                                const SizedBox(width: 8),
                                Expanded(
                                    child: miniField(southCtrl,
                                        hi ? 'दक्षिण चौहद्दी' : 'South')),
                              ]),
                              const SizedBox(height: 8),
                              Row(children: [
                                Expanded(
                                    child: miniField(eastCtrl,
                                        hi ? 'पूरब चौहद्दी' : 'East')),
                                const SizedBox(width: 8),
                                Expanded(
                                    child: miniField(westCtrl,
                                        hi ? 'पश्चिम चौहद्दी' : 'West')),
                              ]),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      Container(
                        constraints: const BoxConstraints(maxHeight: 280),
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
                              label:
                                  Text(hi ? 'पर्चा कॉपी करें' : 'Copy Parcha'),
                              onPressed: () async {
                                await Clipboard.setData(
                                    ClipboardData(text: report));
                                if (ctx.mounted) {
                                  ScaffoldMessenger.of(ctx).showSnackBar(
                                    SnackBar(
                                      content: Text(hi
                                          ? 'अमीन पर्चा कॉपी हो गया'
                                          : 'Amin Parcha copied'),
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
                              label: Text(
                                  hi ? 'WhatsApp / Share' : 'Share Parcha'),
                              onPressed: () async {
                                await Share.share(
                                  report,
                                  subject: 'Amin Survey Parcha - $projectName',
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
          },
        ),
      );
    } finally {
      mouzaCtrl.dispose();
      thanaCtrl.dispose();
      khataCtrl.dispose();
      khesraCtrl.dispose();
      raiyatCtrl.dispose();
      aminCtrl.dispose();
      northCtrl.dispose();
      southCtrl.dispose();
      eastCtrl.dispose();
      westCtrl.dispose();
    }
  }
}
