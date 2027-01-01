import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:survey_app/ai_copilot.dart';
import 'package:survey_app/survey_report.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('report counts only exact FIXED statuses', () {
    final report = SurveyReportGenerator.buildReport(
      projectName: 'Test',
      points: const [LatLng(25.88, 86.60)],
      names: const ['P1'],
      remarks: const [],
      statuses: const ['FIXED', 'NOT FIXED', 'FLOAT', 'FIX?'],
      areaUnitLabel: 'Katha',
      katthaSqFt: 1901.83,
    );
    expect(report, contains('1 / 1'));
  });

  test('buildPdfBytes generates valid 1-page A4 amin parcha PDF', () async {
    final pts = [
      const LatLng(25.8800, 86.6000),
      const LatLng(25.8800, 86.6003),
      const LatLng(25.8802, 86.6003),
      const LatLng(25.8802, 86.6000),
    ];
    final pdf = await SurveyReportGenerator.buildPdfBytes(
      projectName: 'Saharsa_Test',
      points: pts,
      names: const ['C1', 'C2', 'C3', 'C4'],
      remarks: const ['', '', '', ''],
      statuses: const ['MAP', 'MAP', 'MAP', 'MAP'],
      areaUnitLabel: 'Katha',
      katthaSqFt: 1901.83,
      khatiyan: const BiharKhatiyanDetails(mouza: 'Saharsa', khesraNo: '1238'),
    );
    expect(pdf.length, greaterThan(500));
    expect(String.fromCharCodes(pdf.take(5)), '%PDF-');
  });

  test('buildPdfBytes handles Hindi fields without font warnings', () async {
    final logs = <String>[];
    final pdf = await runZoned(
      () => SurveyReportGenerator.buildPdfBytes(
        projectName: 'सहरसा नापी',
        points: const [
          LatLng(25.8800, 86.6000),
          LatLng(25.8800, 86.6003),
          LatLng(25.8802, 86.6003),
        ],
        names: const ['कोना 1', 'कोना 2', 'कोना 3'],
        remarks: const ['', '', ''],
        statuses: const ['MAP', 'MAP', 'MAP'],
        areaUnitLabel: 'कट्ठा',
        katthaSqFt: 1901.83,
        khatiyan: const BiharKhatiyanDetails(
          mouza: 'पहाड़पुर',
          raiyatName: 'रामप्रसाद सिंह',
          north: 'सड़क',
        ),
      ),
      zoneSpecification: ZoneSpecification(
        print: (self, parent, zone, line) => logs.add(line),
      ),
    );

    expect(String.fromCharCodes(pdf.take(5)), '%PDF-');
    expect(
      logs.where(
        (l) => l.contains('Unicode') || l.contains('Unable to find a font'),
      ),
      isEmpty,
    );
  });

  test('offlineAnswer computes Bihar land conversion, depth, and CORS guide',
      () {
    final data = CopilotData(
      points: const [],
      names: const [],
      rover: true,
      status: 'SINGLE',
      fixQuality: 1,
      sats: 12,
      hdop: 0.9,
      pdop: 1.5,
      hrms: 0.45,
      diffAge: null,
      ntrip: false,
      calOn: false,
      dE: 0,
      dN: 0,
    );
    final areaReply = offlineAnswer('4.366 dismil 40 ft front depth', data);
    expect(areaReply.text, contains('1 Kattha'));
    expect(areaReply.text, contains('47.55 ft'));

    final corsReply =
        offlineAnswer('when to connect cors and disconnect', data);
    expect(corsReply.text, contains('8-10+ satellites'));
    expect(corsReply.action, 'ntrip');

    final kadiReply = offlineAnswer('100 कड़ी को फ़ीट में बदलें', data);
    expect(kadiReply.text, contains('66.00'));

    final katthaReply = offlineAnswer('2 kattha into dismil', data);
    expect(katthaReply.text, contains('8.732'));
  });
}
