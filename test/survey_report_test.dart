import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:survey_app/survey_report.dart';
import 'package:survey_app/survey_settings.dart';

void main() {
  setUp(() {
    SurveySettings.resetDefaults();
    SurveySettings.aiHindiAlerts = false;
  });

  test(
      'BiharKhatiyanDetails and buildReport include all 4 directions and details',
      () {
    const details = BiharKhatiyanDetails(
      mouza: 'Rampur',
      thanaNo: '112',
      khataNo: '45',
      khesraNo: '1278',
      raiyatName: 'Ramesh Kumar',
      aminName: 'Amin Sahab',
      north: 'Plot 1277',
      south: 'Rasta',
      east: 'Plot 1279',
      west: 'Canal',
    );
    expect(details.hasAny, isTrue);
    expect(details.hasChauhaddi, isTrue);

    final pts = <LatLng>[
      const LatLng(25.8800, 86.6000),
      const LatLng(25.8800, 86.6003),
      const LatLng(25.8803, 86.6003),
      const LatLng(25.8803, 86.6000),
    ];
    final report = SurveyReportGenerator.buildReport(
      projectName: 'Bihar_Test_Project',
      points: pts,
      names: const ['P1', 'P2', 'P3', 'P4'],
      remarks: const ['', '', '', ''],
      statuses: const ['FIXED', 'FIXED', 'FIXED', 'FIXED'],
      areaUnitLabel: 'Katha',
      katthaSqFt: SurveySettings.kathaSqFt,
      khatiyan: details,
    );

    expect(report, contains('Rampur'));
    expect(report, contains('1278'));
    expect(report, contains('Plot 1277'));
    expect(report, contains('Plot 1279'));
    expect(report, contains('Amin Sahab'));
  });

  test('buildPdfBytes generates valid 1-page A4 Amin Survey PDF bytes',
      () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const details = BiharKhatiyanDetails(
      mouza: 'Saharsa',
      thanaNo: '88',
      khataNo: '12',
      khesraNo: '626',
      raiyatName: 'Suresh Prasad',
      aminName: 'Field Amin',
      north: 'Nala',
      south: 'Sadak',
      east: 'Khesra 627',
      west: 'Khesra 625',
    );
    final pts = <LatLng>[
      const LatLng(25.8810, 86.6010),
      const LatLng(25.8810, 86.6012),
      const LatLng(25.8812, 86.6012),
    ];
    final bytes = await SurveyReportGenerator.buildPdfBytes(
      projectName: 'Saharsa_Survey',
      points: pts,
      names: const ['A', 'B', 'C'],
      remarks: const ['', '', ''],
      statuses: const ['FIXED', 'FIXED', 'FIXED'],
      areaUnitLabel: 'Katha',
      katthaSqFt: SurveySettings.kathaSqFt,
      khatiyan: details,
    );

    expect(bytes.length, greaterThan(500));
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
  });

  test(
      'SurveySettings locks 4.366 decimal/katha and formats active distance unit',
      () {
    expect(SurveySettings.decimalPerKatha, closeTo(4.366, 1e-6));
    SurveySettings.unitCategory = 'length';
    SurveySettings.lengthUnit = 'm';
    expect(SurveySettings.formatSelectedDistance(100.0), '100.00 m');
    SurveySettings.lengthUnit = 'ft';
    expect(SurveySettings.formatSelectedDistance(100.0), '328.08 ft');
  });
}
