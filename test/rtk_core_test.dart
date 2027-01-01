import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/rtk_core.dart';

String withCs(String body) {
  var xor = 0;
  for (var i = 1; i < body.length; i++) {
    xor ^= body.codeUnitAt(i);
  }
  return '$body*${xor.toRadixString(16).toUpperCase().padLeft(2, '0')}';
}

String gga(int quality, String age, {String talker = 'GN', int sats = 30}) =>
    withCs(
        '\$${talker}GGA,123519.00,2559.0000,N,08627.0000,E,$quality,$sats,0.5,'
        '50.0,M,-55.0,M,$age,0000');

Uint8List validRtcmFrame(List<int> payload) {
  final frame = <int>[
    0xD3,
    (payload.length >> 8) & 0x03,
    payload.length & 0xFF,
    ...payload
  ];
  var crc = 0;
  for (final b in frame) {
    crc ^= b << 16;
    for (var bit = 0; bit < 8; bit++) {
      crc <<= 1;
      if ((crc & 0x1000000) != 0) crc ^= 0x1864CFB;
    }
  }
  frame.addAll([(crc >> 16) & 0xFF, (crc >> 8) & 0xFF, crc & 0xFF]);
  return Uint8List.fromList(frame);
}

String at(String time, String line) =>
    withCs(line.split('*').first.replaceFirst('123519.00', time));

void main() {
  late DateTime now;
  late RtkMonitor rtk;

  setUp(() {
    now = DateTime.utc(2026, 12, 22);
    rtk = RtkMonitor(clock: () => now);
  });

  test('quality-4 GGA requires 3 consecutive valid epochs for Fixed', () {
    rtk.onLine(at('123520.00', gga(4, '1.0')));
    expect(rtk.status, RtkStatus.float);
    rtk.onLine(at('123521.00', gga(4, '1.0')));
    expect(rtk.status, RtkStatus.float);
    rtk.onLine(at('123522.00', gga(4, '1.0')));
    expect(rtk.status, RtkStatus.fixed);
    rtk.onLine(gga(4, '6.0', talker: 'GP'));
    expect(rtk.status, RtkStatus.fixed);
  });

  test('stale correction age (>6s) or low sats (<12) drops Fixed', () {
    for (var i = 0; i < 3; i++) {
      rtk.onLine(at('12352$i.00', gga(4, '1.0')));
    }
    expect(rtk.status, RtkStatus.fixed);
    rtk.onLine(gga(4, '6.1'));
    expect(rtk.status, RtkStatus.single);
    rtk.onLine(gga(4, '1.0', sats: 8));
    expect(rtk.status, RtkStatus.float);
  });

  test('other qualities map to their status and invalid checksum is ignored',
      () {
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
    rtk.onLine(
        r'$GNGGA,123519.00,2559.0000,N,08627.0000,E,4,30,0.5,50.0,M,-55.0,M,1.0,0000*FF');
    expect(rtk.status, RtkStatus.float);
  });

  test('Fixed expires after 3 s without GGA, and reset clears it', () {
    for (var i = 0; i < 3; i++) {
      rtk.onLine(at('12352$i.00', gga(4, '1.0')));
    }
    now = now.add(const Duration(milliseconds: 2999));
    rtk.onLine(withCs(r'$GNRMC,123519.00,A,2559.0000,N,08627.0000,E'));
    expect(rtk.isFixed, isTrue);
    now = now.add(const Duration(milliseconds: 1));
    expect(rtk.status, RtkStatus.none);
    rtk.onLine(gga(4, '1.0'));
    rtk.reset();
    expect(rtk.status, RtkStatus.none);
  });

  test('repeated copies of one epoch never reach or keep Fixed', () {
    for (var i = 0; i < 5; i++) {
      rtk.onLine(gga(4, '1.0'));
    }
    expect(rtk.status, RtkStatus.float);
    now = now.add(const Duration(seconds: 3));
    rtk.onLine(gga(4, '1.0'));
    expect(rtk.status, RtkStatus.none);
  });

  test('a gap longer than the GGA timeout restarts the Fixed streak', () {
    for (var i = 0; i < 3; i++) {
      rtk.onLine(at('12352$i.00', gga(4, '1.0')));
    }
    now = now.add(const Duration(seconds: 10));
    rtk.onLine(at('123530.00', gga(4, '1.0')));
    expect(rtk.status, RtkStatus.float);
  });

  test('invalid GGA coordinates immediately invalidate RTK Fixed', () {
    for (var i = 0; i < 3; i++) {
      rtk.onLine(at('12352$i.00', gga(4, '1.0')));
    }
    expect(rtk.status, RtkStatus.fixed);

    final invalidLines = [
      r'$GNGGA,123523.00,9160.0000,N,08627.0000,E,4,30,0.5,50.0,M,-55.0,M,1.0,0000',
      r'$GNGGA,123524.00,2559.0000,Q,08627.0000,E,4,30,0.5,50.0,M,-55.0,M,1.0,0000',
      r'$GNGGA,123525.00,2559.0000,N,18100.0000,E,4,30,0.5,50.0,M,-55.0,M,1.0,0000',
      r'$GNGGA,123526.00,25xx.0000,N,08627.0000,E,4,30,0.5,50.0,M,-55.0,M,1.0,0000',
    ];
    for (final raw in invalidLines) {
      rtk.onLine(withCs(raw));
      expect(rtk.status, RtkStatus.none);
    }
    expect(RtkMonitor.isValidGeographicCoordinate(90, 180), isTrue);
    expect(RtkMonitor.isValidGeographicCoordinate(90.01, 0), isFalse);
    expect(RtkMonitor.isValidGeographicCoordinate(0, double.nan), isFalse);
  });

  test('invalid coordinates cannot accumulate a Fixed epoch streak', () {
    rtk.onLine(at('123520.00', gga(4, '1.0')));
    rtk.onLine(withCs(
      r'$GNGGA,123521.00,2560.0000,N,08627.0000,E,4,30,0.5,50.0,M,-55.0,M,1.0,0000',
    ));
    rtk.onLine(at('123522.00', gga(4, '1.0')));
    rtk.onLine(at('123523.00', gga(4, '1.0')));
    expect(rtk.status, RtkStatus.float);
  });

  test(
      'RtcmPump forwards only valid CRC24Q RTCM3 frames and skips empty/corrupt chunks',
      () {
    final written = <List<int>>[];
    final pump = RtcmPump(written.add);
    expect(pump.add(Uint8List(0)), 0);
    expect(
      pump.add(
        Uint8List.fromList([0xD3, 0x00, 0x02, 0x12, 0x34, 0x00, 0x00, 0x00]),
      ),
      0,
    );
    expect(written, isEmpty);
    final good = validRtcmFrame([0x3E, 0xD0, 0x00, 0x01]);
    expect(pump.add(Uint8List.fromList(good.sublist(0, 3))), 0);
    expect(written, isEmpty);
    expect(pump.add(Uint8List.fromList(good.sublist(3))), 1);
    expect(written, [good]);
  });
}
