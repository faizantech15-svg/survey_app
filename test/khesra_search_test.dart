import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:survey_app/khesra_search.dart';

KhesraMatch _match(String number) => KhesraMatch(
      rawText: number,
      normalizedDigits: number,
      mauzaIndex: 0,
      mauzaLabel: 'Test Mauza',
      layerName: 'test-map',
      latLng: const LatLng(25.0, 86.0),
    );

void main() {
  group('Khesra exact search safety', () {
    test('does not match a number embedded inside another number', () {
      final results = KhesraSearchEngine.searchKhesra(
        [_match('312'), _match('120')],
        '12',
      );
      expect(results, isEmpty);
    });

    test('normalizes Devanagari digits for exact matching', () {
      final results = KhesraSearchEngine.searchKhesra(
        [_match('1278')],
        '१२७८',
      );
      expect(results, hasLength(1));
      expect(results.single.normalizedDigits, '1278');
    });

    test('does not return an unrelated numerically-nearby plot', () {
      final results = KhesraSearchEngine.searchKhesra(
        [_match('1279')],
        '1278',
      );
      expect(results, isEmpty);
    });
  });
}
