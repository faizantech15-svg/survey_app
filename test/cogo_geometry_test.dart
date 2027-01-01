import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:survey_app/cogo_geometry.dart';
import 'package:survey_app/survey_settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  List<LatLng> rectangle() {
    const n0 = 2875000.0;
    const e0 = 640000.0;
    final grid = [
      [n0, e0],
      [n0, e0 + 100],
      [n0 + 60, e0 + 100],
      [n0 + 60, e0],
    ];
    return [
      for (final p in grid)
        () {
          final ll = SurveySettings.utmToLatLon(p[0], p[1]);
          return LatLng(ll[0], ll[1]);
        }()
    ];
  }

  test('normalizes repeated closing and adjacent duplicate vertices', () {
    final ring = rectangle();
    final normalized = CogoGeometry.normalizeRing([
      ring[0],
      ring[1],
      ring[1],
      ring[2],
      ring[3],
      ring[0],
    ]);
    expect(normalized, hasLength(4));
    expect(CogoGeometry.isSimpleRing(normalized), isTrue);
  });

  test('COGO ground area uses the shared corrected map area engine', () {
    final ring = rectangle();
    expect(CogoGeometry.groundAreaSqM(ring),
        closeTo(SurveySettings.polygonAreaSqM(ring), 1e-8));
    expect(CogoGeometry.groundAreaSqM(ring), greaterThan(6000));
  });

  test('rejects bow-tie self-intersecting plot boundary', () {
    final ring = rectangle();
    final bowTie = [ring[0], ring[2], ring[1], ring[3]];
    expect(CogoGeometry.isSimpleRing(bowTie), isFalse);
    expect(CogoGeometry.groundAreaSqM(bowTie, requireSimple: true), 0);
  });

  test('rejects invalid coordinates and degenerate rings safely', () {
    expect(
      CogoGeometry.normalizeRing([
        const LatLng(double.nan, 86.6),
        const LatLng(25.88, 86.6001),
        const LatLng(25.8801, 86.6001),
      ]),
      isEmpty,
    );
    expect(CogoGeometry.groundAreaSqM(const []), 0);
    expect(CogoGeometry.groundAreaSqM([rectangle()[0], rectangle()[1]]), 0);
  });

  test('clockwise and counter-clockwise rings have equal area', () {
    final ring = rectangle();
    final reverse = ring.reversed.toList();
    expect(CogoGeometry.groundAreaSqM(ring),
        closeTo(CogoGeometry.groundAreaSqM(reverse), 1e-8));
  });
}
