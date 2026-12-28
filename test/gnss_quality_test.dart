import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/nmea.dart';

void main() {
  test('NMEA parser derives horizontal accuracy from GST sigma values', () {
    final parser = NmeaParser();
    final fix = parser.parseLine(
      r'$GNGST,123519,0,0,0,0,0.03,0.04,0.05*58',
    );

    expect(fix?.hasMeasuredAccuracy, isTrue);
    expect(fix?.hAcc, closeTo(0.05, 0.000001));
    expect(fix?.vAcc, closeTo(0.05, 0.000001));
  });
}
