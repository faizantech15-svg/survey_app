import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:latlong2/latlong.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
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
        : 'M.F PLUS - BIHAR AMIN SURVEY PARCHA');
    buf.writeln('====================================');
    buf.writeln(hi
        ? 'प्रोजेक्ट: $projectName'
        : 'Project: ${projectName.replaceAll(RegExp(r'[—–]'), '-')}');
    buf.writeln(hi ? 'दिनांक व समय: $dateStr' : 'Date & Time: $dateStr');
    if (khatiyan.aminName.trim().isNotEmpty) {
      buf.writeln(hi
          ? 'अमीन / सर्वेयर: ${khatiyan.aminName.trim()}'
          : 'Amin / Surveyor: ${khatiyan.aminName.trim()}');
    }
    buf.writeln(hi
        ? 'कुल रिकॉर्ड पॉइंट: ${points.length}'
        : 'Total Points: ${points.length}');

    final isMapParcel =
        statuses.isNotEmpty && statuses.every((s) => s.toUpperCase() == 'PLOT');
    final fixedCount =
        statuses.where((s) => s.trim().toUpperCase() == 'FIXED').length;
    if (points.isNotEmpty) {
      if (isMapParcel) {
        buf.writeln(hi
            ? 'स्रोत: कैडस्ट्रल नक्शा (${points.length} कोने)'
            : 'Source: Cadastral Map Parcel (${points.length} corners)');
      } else {
        buf.writeln(hi
            ? 'RTK Fixed पॉइंट: $fixedCount / ${points.length}'
            : 'RTK Fixed Points: $fixedCount / ${points.length}');
      }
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
      final areaSqM = SurveySettings.polygonAreaSqM(points);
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

  static Future<Uint8List?> _renderPlotSketchPng(
    List<LatLng> points,
    List<String> names,
  ) async {
    if (points.length < 2) return null;
    const w = 640.0;
    const h = 360.0;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, w, h));

    canvas.drawRect(
      const Rect.fromLTWH(0, 0, w, h),
      Paint()..color = const Color(0xFFFFFFFF),
    );
    canvas.drawRect(
      const Rect.fromLTWH(4, 4, w - 8, h - 8),
      Paint()
        ..color = const Color(0xFFCBD5E1)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );

    final utms = [
      for (final p in points) SurveyUnits.latLonToUtm(p.latitude, p.longitude)
    ];
    var minE = utms.first[1], maxE = utms.first[1];
    var minN = utms.first[0], maxN = utms.first[0];
    for (final u in utms) {
      if (u[1] < minE) minE = u[1];
      if (u[1] > maxE) maxE = u[1];
      if (u[0] < minN) minN = u[0];
      if (u[0] > maxN) maxN = u[0];
    }
    final spanE = math.max(maxE - minE, 0.5);
    final spanN = math.max(maxN - minN, 0.5);
    const pad = 46.0;
    final scale = math.min((w - pad * 2) / spanE, (h - pad * 2) / spanN);
    final cx = w / 2;
    final cy = h / 2;
    final midE = (minE + maxE) / 2;
    final midN = (minN + maxN) / 2;

    Offset toCanvas(List<double> u) => Offset(
          cx + (u[1] - midE) * scale,
          cy - (u[0] - midN) * scale,
        );

    final pts = [for (final u in utms) toCanvas(u)];
    final path = ui.Path()..moveTo(pts.first.dx, pts.first.dy);
    for (var i = 1; i < pts.length; i++) {
      path.lineTo(pts[i].dx, pts[i].dy);
    }
    if (pts.length >= 3) path.close();

    if (pts.length >= 3) {
      canvas.drawPath(
        path,
        Paint()
          ..color = const Color(0xFFE0F2FE)
          ..style = PaintingStyle.fill,
      );
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = const Color(0xFF0369A1)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4,
    );

    void drawLabel(String text, Offset pos, Color color, {double size = 11}) {
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            color: color,
            fontSize: size,
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, pos - Offset(tp.width / 2, tp.height / 2));
    }

    drawLabel('N', const Offset(w / 2, 16), const Color(0xFF0F172A), size: 15);
    drawLabel('S', const Offset(w / 2, h - 16), const Color(0xFF0F172A),
        size: 15);
    drawLabel('W', const Offset(18, h / 2), const Color(0xFF0F172A), size: 15);
    drawLabel('E', const Offset(w - 18, h / 2), const Color(0xFF0F172A),
        size: 15);

    final segCount = pts.length >= 3 ? pts.length : pts.length - 1;
    if (segCount <= 16) {
      for (var i = 0; i < segCount; i++) {
        final j = (i + 1) % pts.length;
        final lenM = SurveyUnits.utmDistanceMeters(
          points[i].latitude,
          points[i].longitude,
          points[j].latitude,
          points[j].longitude,
        );
        final ft = lenM * 3.280839895;
        if (ft < 2.0) continue;
        final mid = Offset(
          (pts[i].dx + pts[j].dx) / 2,
          (pts[i].dy + pts[j].dy) / 2,
        );
        drawLabel("${ft.toStringAsFixed(1)}'", mid, const Color(0xFF1E3A8A),
            size: 10);
      }
    }

    for (var i = 0; i < pts.length; i++) {
      canvas.drawCircle(
        pts[i],
        3.6,
        Paint()..color = const Color(0xFFB91C1C),
      );
      final lbl = i < names.length ? names[i] : 'C${i + 1}';
      drawLabel(lbl, pts[i] + const Offset(0, -12), const Color(0xFF7F1D1D),
          size: 10.5);
    }

    final img = await recorder.endRecording().toImage(w.toInt(), h.toInt());
    final byteData = await img.toByteData(format: ui.ImageByteFormat.png);
    return byteData?.buffer.asUint8List();
  }

  /// Latin-1 text stays real PDF text. Anything else (Hindi) is shaped by the
  /// Flutter engine and embedded as a PNG, so no TTF is needed.
  static Future<pw.Widget> _pdfText(
    String text, {
    required double maxWidth,
    required double fontSize,
    bool bold = false,
  }) async {
    if (text.runes.every((r) => r <= 0xFF)) {
      return pw.Text(
        text,
        style: pw.TextStyle(
          fontSize: fontSize,
          fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
        ),
      );
    }

    const scale = 4.0; // About 288 dpi.
    final builder = ui.ParagraphBuilder(
      ui.ParagraphStyle(
        fontSize: fontSize * scale,
        fontWeight: bold ? ui.FontWeight.bold : ui.FontWeight.normal,
      ),
    )
      ..pushStyle(ui.TextStyle(color: const ui.Color(0xFF000000)))
      ..addText(text);
    final paragraph = builder.build()
      ..layout(ui.ParagraphConstraints(width: maxWidth * scale));
    final used = math.min(maxWidth * scale, paragraph.maxIntrinsicWidth);
    final width = math.max(1, used.ceil());
    final height = math.max(1, paragraph.height.ceil());

    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawParagraph(paragraph, ui.Offset.zero);
    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();
    paragraph.dispose();
    if (data == null) throw StateError('Could not encode PDF text image');

    return pw.Image(
      pw.MemoryImage(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      ),
      width: width / scale,
      height: height / scale,
    );
  }

  static Future<Uint8List> buildPdfBytes({
    required String projectName,
    required List<LatLng> points,
    required List<String> names,
    required List<String> remarks,
    required List<String> statuses,
    required String areaUnitLabel,
    required double katthaSqFt,
    BiharKhatiyanDetails khatiyan = const BiharKhatiyanDetails(),
  }) async {
    final doc = pw.Document();
    final sketchPng = await _renderPlotSketchPng(points, names);
    final now = DateTime.now();
    final dateStr =
        '${now.day.toString().padLeft(2, '0')}-${now.month.toString().padLeft(2, '0')}-${now.year} '
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    final isMap =
        statuses.isNotEmpty && statuses.every((s) => s.toUpperCase() == 'PLOT');
    final fixed =
        statuses.where((s) => s.trim().toUpperCase() == 'FIXED').length;

    final projectLine = await _pdfText(
      'Project: ${projectName.replaceAll(RegExp(r'[—–]'), '-')}',
      maxWidth: 540,
      fontSize: 10,
    );
    final detailRows = <List<Object>>[
      for (final row in [
        ('Mouza', khatiyan.mouza),
        ('Thana No.', khatiyan.thanaNo),
        ('Khata No.', khatiyan.khataNo),
        ('Khesra No.', khatiyan.khesraNo),
        ('Raiyat Name', khatiyan.raiyatName),
        ('North (Uttar)', khatiyan.north),
        ('South (Dakshin)', khatiyan.south),
        ('East (Purab)', khatiyan.east),
        ('West (Pashchim)', khatiyan.west),
      ])
        [
          row.$1,
          await _pdfText(
            row.$2.isEmpty ? '-' : row.$2,
            maxWidth: 140,
            fontSize: 8.5,
          ),
        ],
    ];
    final localHeader = await _pdfText(
      'Local ($areaUnitLabel)',
      maxWidth: 200,
      fontSize: 9.5,
      bold: true,
    );
    final sideLabels = <pw.Widget>[];
    if (points.length >= 3) {
      for (var i = 0; i < points.length; i++) {
        final j = (i + 1) % points.length;
        final n1 = i < names.length ? names[i] : 'C${i + 1}';
        final n2 = j < names.length ? names[j] : 'C${j + 1}';
        sideLabels.add(
          await _pdfText('$n1 -> $n2', maxWidth: 120, fontSize: 9),
        );
      }
    }

    // pdf prints "has no Unicode support" for Helvetica even with plain English
    // text. Non-Latin text is rasterized above, so only that line is dropped.
    final zone = Zone.current.fork(
      specification: ZoneSpecification(
        print: (self, parent, zone, line) {
          if (!line.contains('has no Unicode support')) {
            parent.print(zone, line);
          }
        },
      ),
    );
    final page = pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(24),
      build: (pw.Context context) => [
        pw.Header(
          level: 0,
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text('M.F PLUS - BIHAR AMIN SURVEY PARCHA',
                  style: pw.TextStyle(
                      fontSize: 14, fontWeight: pw.FontWeight.bold)),
              pw.Text(
                  '$dateStr | ${isMap ? "Map (${points.length} pts)" : "Fixed $fixed/${points.length}"}',
                  style: const pw.TextStyle(fontSize: 9)),
            ],
          ),
        ),
        projectLine,
        pw.SizedBox(height: 8),
        pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            if (sketchPng != null)
              pw.Expanded(
                flex: 6,
                child: pw.Container(
                  height: 165,
                  decoration: pw.BoxDecoration(
                      border: pw.Border.all(color: PdfColors.grey400)),
                  child: pw.Image(pw.MemoryImage(sketchPng),
                      fit: pw.BoxFit.contain),
                ),
              ),
            if (sketchPng != null) pw.SizedBox(width: 8),
            pw.Expanded(
              flex: 5,
              child: pw.TableHelper.fromTextArray(
                cellStyle: const pw.TextStyle(fontSize: 8.5),
                headerStyle:
                    pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold),
                headerDecoration:
                    const pw.BoxDecoration(color: PdfColors.grey200),
                headers: const ['LAND FULL DETAILS', 'VALUE'],
                data: detailRows,
              ),
            ),
          ],
        ),
        if (points.length >= 3) ...[
          pw.SizedBox(height: 8),
          pw.Builder(builder: (c) {
            final sqM = SurveySettings.polygonAreaSqM(points);
            final sqFt = sqM * 10.7639104167;
            final dismil = sqFt / 435.6;
            final totK = katthaSqFt > 0 ? (sqFt / katthaSqFt) : 0.0;
            final b = (totK / 20.0).floor();
            final rk = totK - (b * 20.0);
            final k = rk.floor();
            final rd = (rk - k) * 20.0;
            final d = rd.floor();
            final dk = (rd - d) * 20.0;
            return pw.TableHelper.fromTextArray(
              cellStyle: const pw.TextStyle(fontSize: 9.5),
              headerStyle:
                  pw.TextStyle(fontSize: 9.5, fontWeight: pw.FontWeight.bold),
              headers: [localHeader, 'Kattha', 'Dismil', 'Sq.Ft', 'Sq.M'],
              data: [
                [
                  '$b Bigha, $k Kattha, $d Dhur, ${dk.toStringAsFixed(1)} Dhurki',
                  totK.toStringAsFixed(3),
                  dismil.toStringAsFixed(2),
                  sqFt.toStringAsFixed(1),
                  sqM.toStringAsFixed(2),
                ]
              ],
            );
          }),
          pw.SizedBox(height: 8),
          pw.TableHelper.fromTextArray(
            cellStyle: const pw.TextStyle(fontSize: 9),
            headerStyle:
                pw.TextStyle(fontSize: 9.5, fontWeight: pw.FontWeight.bold),
            headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
            headers: const ['Side', 'Feet', 'Latitude', 'Longitude'],
            data: [
              for (var i = 0; i < points.length; i++)
                () {
                  final j = (i + 1) % points.length;
                  final m = SurveyUnits.utmDistanceMeters(
                    points[i].latitude,
                    points[i].longitude,
                    points[j].latitude,
                    points[j].longitude,
                  );
                  return [
                    sideLabels[i],
                    (m * 3.280839895).toStringAsFixed(2),
                    points[i].latitude.toStringAsFixed(7),
                    points[i].longitude.toStringAsFixed(7),
                  ];
                }(),
            ],
          ),
        ],
        pw.SizedBox(height: 14),
        pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text('Amin / Surveyor Sign: ___________________',
              style: const pw.TextStyle(fontSize: 9.5)),
        ),
      ],
    );
    zone.run(() => doc.addPage(page));
    return zone.run(() => doc.save());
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
                              icon: const Icon(Icons.picture_as_pdf, size: 18),
                              label: Text(hi ? 'PDF / Print' : 'PDF / Print'),
                              onPressed: () async {
                                final safeName = projectName.replaceAll(
                                    RegExp(r'[^a-zA-Z0-9_-]+'), '_');
                                await Printing.layoutPdf(
                                  name: '${safeName}_Parcha.pdf',
                                  onLayout: (_) => buildPdfBytes(
                                    projectName: projectName,
                                    points: points,
                                    names: names,
                                    remarks: remarks,
                                    statuses: statuses,
                                    areaUnitLabel: areaUnitLabel,
                                    katthaSqFt: katthaSqFt,
                                    khatiyan: khatiyan,
                                  ),
                                );
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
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
