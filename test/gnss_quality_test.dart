import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/nmea.dart';

void main() {
  test('NMEA parser derives horizontal accuracy from GST sigma values', () {
    final parser = NmeaParser();
    final fix = parser.parseLine(
      r'$GNGST,123519,0,0,0,0,0.03,0.04,0.05',
    );

    expect(fix?.hasMeasuredAccuracy, isTrue);
    expect(fix?.hAcc, closeTo(0.05, 0.000001));
    expect(fix?.vAcc, closeTo(0.05, 0.000001));
  });

  group('GnssQualityEngine', () {
    late GnssQualityEngine engine;
    late DateTime now;

    setUp(() {
      engine = GnssQualityEngine();
      now = DateTime.utc(2026, 12, 18);
    });

    GnssFix fixedCandidate(String epoch, {double longitude = 86.46}) =>
        GnssFix(
          lat: 25.99,
          lon: longitude,
          fixQuality: 4,
          sats: 14,
          pdop: 1.2,
          hdop: 0.8,
          hAcc: 0.03,
          vAcc: 0.05,
          hasMeasuredAccuracy: true,
          diffAgeSeconds: 1,
          utcTime: epoch,
        );

    GnssQualityStatus evaluate(
      GnssFix fix, {
      bool connected = true,
      bool phoneGps = false,
      bool ggaFresh = true,
      bool gsaFresh = true,
      bool gstFresh = true,
      bool corsFresh = true,
      bool newGgaEpoch = true,
    }) =>
        engine.evaluate(
          fix: fix,
          now: now,
          externalReceiverConnected: connected,
          phoneGps: phoneGps,
          ggaFresh: ggaFresh,
          gsaFresh: gsaFresh,
          gstFresh: gstFresh,
          corsFresh: corsFresh,
          differentialAgeSeconds: fix.diffAgeSeconds,
          newGgaEpoch: newGgaEpoch,
        );

    test('requires three qualified GGA epochs before Fixed', () {
      expect(evaluate(fixedCandidate('1')), GnssQualityStatus.float);
      now = now.add(const Duration(seconds: 1));
      expect(evaluate(fixedCandidate('2')), GnssQualityStatus.float);
      now = now.add(const Duration(seconds: 1));
      expect(evaluate(fixedCandidate('3')), GnssQualityStatus.float);
      now = now.add(const Duration(seconds: 1));
      expect(evaluate(fixedCandidate('4')), GnssQualityStatus.fixed);
    });

    test('downgrades immediately when any required quality source is stale', () {
      for (var i = 1; i <= 4; i++) {
        evaluate(fixedCandidate('$i'));
        now = now.add(const Duration(seconds: 1));
      }
      expect(
        evaluate(fixedCandidate('5'), corsFresh: false),
        GnssQualityStatus.float,
      );
    });

    test('Phone GPS and a multipath jump cannot retain Fixed status', () {
      for (var i = 1; i <= 4; i++) {
        evaluate(fixedCandidate('$i'));
        now = now.add(const Duration(seconds: 1));
      }
      expect(
        evaluate(
          fixedCandidate('5', longitude: 86.461),
        ),
        GnssQualityStatus.float,
      );
      expect(
        evaluate(fixedCandidate('6'), phoneGps: true),
        GnssQualityStatus.single,
      );
    });
  });
}
