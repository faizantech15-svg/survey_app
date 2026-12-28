import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/nmea.dart';

void main() {
  group('NMEA coordinate validation', () {
    test('accepts valid zero and geographic boundaries', () {
      final parser = NmeaParser();
      final zero = parser.parseLine(
          r'$GPGGA,120000,0000.000,N,00000.000,E,1,08,0.9,10.0,M,0.0,M,,*41');
      expect(zero?.lat, 0);
      expect(zero?.lon, 0);
      final northPole = parser.parseLine(
          r'$GPGGA,120001,9000.000,N,18000.000,E,1,08,0.9,10.0,M,0.0,M,,*40');
      expect(northPole?.lat, 90);
      expect(northPole?.lon, 180);
    });

    test('rejects invalid minutes, degree bounds and hemispheres', () {
      final parser = NmeaParser();
      for (final line in [
        r'$GPGGA,120000,1260.000,N,08000.000,E,1,08,0.9,10.0,M,0.0,M,,*4C',
        r'$GPGGA,120000,9000.001,N,08000.000,E,1,08,0.9,10.0,M,0.0,M,,*41',
        r'$GPGGA,120000,2500.000,Q,08000.000,E,1,08,0.9,10.0,M,0.0,M,,*51',
        r'$GPGGA,120000,2500.000,N,18100.000,E,1,08,0.9,10.0,M,0.0,M,,*4E',
        r'$GPGGA,120000,2500.000,N,08060.000,E,1,08,0.9,10.0,M,0.0,M,,*48',
      ]) {
        final fix = parser.parseLine(line);
        expect(fix?.fixQuality, 0, reason: line);
        expect(fix?.lat, isNull, reason: line);
        expect(fix?.lon, isNull, reason: line);
      }
    });

    test('rejects NaN and infinity numeric fields', () {
      final parser = NmeaParser();
      final fix = parser.parseLine(
        r'$GPGGA,120000,2500.000,N,08000.000,E,1,08,NaN,Infinity,M,NaN,M,,*7A',
      );
      expect(fix?.hdop, 99.9);
      expect(fix?.alt, isNull);
      expect(fix?.geoidSeparation, isNull);
    });
  });

  test('reset clears every field and satellite state', () {
    final parser = NmeaParser();
    parser.parseLine(
        r'$GPGGA,120000,2500.000,N,08000.000,E,4,12,0.7,55.0,M,2.0,M,1.0,0100*63');
    parser.parseLine(r'$GPGSA,A,3,01,02,03,,,,,,,,,1.0,0.7,0.8*10');
    parser.parseLine(
        r'$GPRMC,120000,A,2500.000,N,08000.000,E,2.0,90.0,221226,,,A*40');
    parser.reset();
    final next = parser.parseLine(r'$GPGGA,120001,,,,,0,00,,*48');
    expect(next?.lat, isNull);
    expect(next?.lon, isNull);
    expect(next?.alt, isNull);
    expect(next?.fixQuality, 0);
    expect(next?.sats, 0);
    expect(next?.hdop, 99.9);
    expect(next?.pdop, 99.9);
    expect(next?.vdop, 99.9);
    expect(next?.diffAgeSeconds, isNull);
    expect(next?.geoidSeparation, isNull);
    expect(next?.speedMetersPerSecond, isNull);
    expect(next?.bearingDegrees, isNull);
    expect(next?.date, isEmpty);
    expect(next?.utcTime, '120001');
    expect(next?.hasMeasuredAccuracy, isFalse);
  });
}
