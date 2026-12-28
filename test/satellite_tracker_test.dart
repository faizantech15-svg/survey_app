import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/nmea.dart';

void main() {
  test('second signal and second constellation do not wipe or double count',
      () {
    final p = NmeaParser()
      ..parseLine(
          r'$GPGSV,2,1,05,01,40,100,40,02,50,110,41,03,60,120,42,04,10,130,45,1*66')
      ..parseLine(r'$GPGSV,2,2,05,05,30,140,20,1*50')
      ..parseLine(r'$GPGSV,1,1,02,01,40,100,30,02,50,110,30,8*6C')
      ..parseLine(r'$GBGSV,1,1,01,01,45,200,38,1*4E');

    final sats = p.tracker.satellites();
    expect(sats.length, 6);
    expect(sats['G:1']!.snr, 40);
    expect(sats.values.where((s) => s.isClean).length, 4);
  });

  test('used is never capped by GSA and in view is never below used', () {
    final p = NmeaParser()
      ..parseLine(
          r'$GNGSA,A,3,01,02,03,04,05,06,07,08,09,10,11,12,1.0,0.6,0.8,4*38')
      ..parseLine(r'$GNGSA,A,3,13,14,,,,,,,,,,,1.0,0.6,0.8,4*3C');
    final fix = p.parseLine(
      r'$GNGGA,123519,2559.0000,N,08628.0000,E,4,14,0.6,50.0,M,-50.0,M,1.0,0000*6A',
    );

    expect(fix!.sats, 14);
    expect(p.tracker.inViewCount(), 14);
  });
}
