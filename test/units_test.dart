import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/units.dart';

void main() {
  test('invalid readout values are rendered safely', () {
    expect(SurveyUnits.formatAcc(double.nan), '-');
    expect(SurveyUnits.formatAcc(double.infinity), '-');
    expect(SurveyUnits.formatAcc(-1), '-');
    expect(SurveyUnits.jaribKadi(double.nan), '-');
    expect(SurveyUnits.formatArea(double.nan), '-');
    expect(SurveyUnits.formatArea(-1), '-');
  });

  test('invalid geographic inputs return safe zero readouts', () {
    expect(SurveyUnits.haversineMeters(double.nan, 0, 25, 86), 0);
    expect(SurveyUnits.haversineMeters(91, 0, 25, 86), 0);
    expect(SurveyUnits.bearingDeg(double.nan, 0, 25, 86), 0);
    expect(SurveyUnits.bearingDeg(25, 86, 25, 86), 0);
  });

  test('normal Bihar area conversion remains consistent', () {
    const oneKathaSqFt = 1901.83;
    const oneKathaSqM = oneKathaSqFt / 10.7639104167;
    expect(SurveyUnits.formatArea(oneKathaSqM), contains('1 Katha'));
    expect(SurveyUnits.formatArea(oneKathaSqM), contains('4.37 Dismil'));
  });
}
