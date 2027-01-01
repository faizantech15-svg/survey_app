import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/nmea.dart';
import 'package:survey_app/rtk_core.dart';

String cs(String body) {
  var x = 0;
  for (var i = 1; i < body.length; i++) {
    x ^= body.codeUnitAt(i);
  }
  return '$body*${x.toRadixString(16).toUpperCase().padLeft(2, '0')}';
}

String gga(String time, {int q = 4}) => cs(
    '\$GNGGA,$time,2559.0000,N,08627.0000,E,$q,30,0.5,50.0,M,-55.0,M,1.0,0000');

final String gsa = cs(r'$GNGSA,A,3,01,02,03,,,,,,,,,1.0,0.7,0.8,1');

void main() {
  late DateTime now;
  late NmeaParser parser;
  late RtkMonitor rtk;

  void wait(int seconds) => now = now.add(Duration(seconds: seconds));

  GnssFix? feed(String line) {
    rtk.onLine(line);
    return parser.parseLine(line);
  }

  void fixThree() {
    for (var i = 0; i < 3; i++) {
      feed(gga('12000$i.00'));
    }
    expect(rtk.status, RtkStatus.fixed);
    expect(parser.hasLivePosition, isTrue);
  }

  setUp(() {
    now = DateTime.utc(2027, 1, 1, 12);
    parser = NmeaParser(clock: () => now);
    rtk = RtkMonitor(clock: () => now);
  });

  test('No Fix clears the position at once', () {
    fixThree();
    final fix = feed(gga('120003.00', q: 0));
    expect(fix?.lat, isNull);
    expect(parser.hasLivePosition, isFalse);
    expect(rtk.status, RtkStatus.none);
  });

  test('other sentences do not keep a position alive after GGA stops', () {
    fixThree();
    wait(2);
    expect(feed(gsa)?.lat, isNotNull);
    wait(2);
    expect(feed(gsa)?.lat, isNull);
    expect(parser.hasLivePosition, isFalse);
    expect(rtk.status, RtkStatus.none);
  });

  test('a repeated epoch is ignored and expires', () {
    fixThree();
    for (var i = 0; i < 4; i++) {
      wait(1);
      expect(feed(gga('120002.00')), isNull);
    }
    expect(parser.hasLivePosition, isFalse);
    expect(rtk.status, RtkStatus.none);
  });

  test('older epochs neither refresh the position nor build Fixed', () {
    fixThree();
    wait(2);
    expect(feed(gga('115959.00')), isNull);
    wait(1);
    expect(feed(gga('120001.00')), isNull);
    expect(parser.hasLivePosition, isFalse);
    expect(rtk.status, RtkStatus.none);
  });

  test('bad checksum does not refresh', () {
    fixThree();
    wait(4);
    final good = gga('120006.00');
    final tail = good.endsWith('00') ? '01' : '00';
    expect(feed('${good.substring(0, good.length - 2)}$tail'), isNull);
    expect(parser.hasLivePosition, isFalse);
  });

  test('Fixed to Float to No Fix', () {
    fixThree();
    feed(gga('120003.00', q: 5));
    expect(rtk.status, RtkStatus.float);
    feed(gga('120004.00', q: 0));
    expect(rtk.status, RtkStatus.none);
    expect(parser.hasLivePosition, isFalse);
  });

  test('a new epoch restores the position; Fixed needs three again', () {
    fixThree();
    wait(5);
    feed(gga('120007.00'));
    expect(parser.hasLivePosition, isTrue);
    expect(rtk.status, RtkStatus.float);
    feed(gga('120008.00'));
    feed(gga('120009.00'));
    expect(rtk.status, RtkStatus.fixed);
  });

  test('reconnect reset accepts any first epoch', () {
    fixThree();
    parser.reset();
    rtk.reset();
    feed(gga('110000.00'));
    expect(parser.hasLivePosition, isTrue);
  });

  test('UTC midnight is a forward step', () {
    feed(gga('235959.00'));
    wait(1);
    expect(feed(gga('000000.00')), isNotNull);
  });

  test('time that jumps back recovers after a long silence', () {
    fixThree();
    wait(11);
    expect(feed(gga('110000.00')), isNull);
    wait(1);
    expect(feed(gga('110001.00'))?.lat, isNotNull);
  });
}
