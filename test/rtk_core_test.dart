import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/rtk_core.dart';

String gga(int quality, String age, {String talker = 'GN'}) =>
    '\$${talker}GGA,123519.00,2559.0000,N,08627.0000,E,$quality,30,0.5,'
    '50.0,M,-55.0,M,$age,0000*00';

void main() {
  late DateTime now;
  late RtkMonitor rtk;

  setUp(() {
    now = DateTime.utc(2026, 12, 22);
    rtk = RtkMonitor(clock: () => now);
  });

  test('one quality-4 GGA with age up to 10 s is Fixed at once', () {
    rtk.onLine(gga(4, '1.0'));
    expect(rtk.status, RtkStatus.fixed);
    rtk.onLine(gga(4, '10.0', talker: 'GP'));
    expect(rtk.status, RtkStatus.fixed);
  });

  test('stale or missing correction age is Float', () {
    rtk.onLine(gga(4, '10.1'));
    expect(rtk.status, RtkStatus.float);
    rtk.onLine(gga(4, ''));
    expect(rtk.status, RtkStatus.float);
  });

  test('other qualities map to their status', () {
    const expected = {
      0: RtkStatus.none,
      1: RtkStatus.single,
      2: RtkStatus.dgps,
      5: RtkStatus.float,
    };
    expected.forEach((quality, status) {
      rtk.onLine(gga(quality, '1.0'));
      expect(rtk.status, status);
    });
  });

  test('Fixed expires after 3 s without GGA, and reset clears it', () {
    rtk.onLine(gga(4, '1.0'));
    now = now.add(const Duration(milliseconds: 2999));
    rtk.onLine(r'$GNRMC,123519.00,A,2559.0000,N,08627.0000,E*00');
    expect(rtk.isFixed, isTrue);
    now = now.add(const Duration(milliseconds: 1));
    expect(rtk.status, RtkStatus.none);
    rtk.onLine(gga(4, '1.0'));
    rtk.reset();
    expect(rtk.status, RtkStatus.none);
  });

  test('RtcmPump writes each chunk immediately and skips empty ones', () {
    final written = <List<int>>[];
    final pump = RtcmPump(written.add);
    pump.add(Uint8List.fromList([0xD3, 0x00]));
    expect(written, hasLength(1));
    pump.add(Uint8List(0));
    pump.add(Uint8List.fromList([0x13]));
    expect(written, [
      [0xD3, 0x00],
      [0x13],
    ]);
  });
}
