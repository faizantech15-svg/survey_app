import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:survey_app/khesra_search.dart';

void main() {
  test('exact search returns only exact parcel numbers across all Mauzas', () {
    final samples = <KhesraMatch>[
      for (var i = 0; i < 5; i++)
        KhesraMatch(
          rawText: '1278',
          normalizedDigits: '1278',
          mauzaIndex: i,
          mauzaLabel: 'मौज़ा ${i + 1}',
          layerName: '5_Mauza',
          latLng: LatLng(26.050 + i * 0.01, 86.510 + i * 0.01),
        ),
      const KhesraMatch(
        rawText: '1258',
        normalizedDigits: '1258',
        mauzaIndex: 0,
        mauzaLabel: 'मौज़ा 1',
        layerName: '5_Mauza',
        latLng: LatLng(26.051, 86.511),
      ),
      const KhesraMatch(
        rawText: '1276',
        normalizedDigits: '1276',
        mauzaIndex: 2,
        mauzaLabel: 'मौज़ा 3',
        layerName: '5_Mauza',
        latLng: LatLng(26.071, 86.531),
      ),
    ];

    final results = KhesraSearchEngine.searchKhesra(samples, '1278');

    expect(results, hasLength(5));
    expect(results.every((match) => match.normalizedDigits == '1278'), isTrue);
    expect(results.map((match) => match.mauzaIndex).toSet(), {0, 1, 2, 3, 4});
  });

  test('visual-twin fallback is marked and skips Mauzas with exact matches',
      () {
    final samples = <KhesraMatch>[
      const KhesraMatch(
        rawText: '1278',
        normalizedDigits: '1278',
        mauzaIndex: 0,
        mauzaLabel: 'मौज़ा 1',
        layerName: '5_Mauza',
        latLng: LatLng(26.050, 86.510),
      ),
      const KhesraMatch(
        rawText: '१२५८',
        normalizedDigits: '1258',
        mauzaIndex: 0,
        mauzaLabel: 'मौज़ा 1',
        layerName: '5_Mauza',
        latLng: LatLng(26.051, 86.511),
      ),
      const KhesraMatch(
        rawText: '१२५८',
        normalizedDigits: '1258',
        mauzaIndex: 1,
        mauzaLabel: 'मौज़ा 2',
        layerName: '5_Mauza',
        latLng: LatLng(26.060, 86.520),
      ),
      const KhesraMatch(
        rawText: '१२७६',
        normalizedDigits: '1276',
        mauzaIndex: 2,
        mauzaLabel: 'मौज़ा 3',
        layerName: '5_Mauza',
        latLng: LatLng(26.070, 86.530),
      ),
      const KhesraMatch(
        rawText: '१२५६',
        normalizedDigits: '1256',
        mauzaIndex: 3,
        mauzaLabel: 'मौज़ा 4',
        layerName: '5_Mauza',
        latLng: LatLng(26.080, 86.540),
      ),
    ];

    final results = KhesraSearchEngine.searchKhesra(samples, '1278');
    final exact = results.where((match) => match.normalizedDigits == '1278');
    final suggestions =
        results.where((match) => match.normalizedDigits != '1278');

    expect(exact.map((match) => match.mauzaIndex), [0]);
    expect(suggestions, isNotEmpty);
    expect(
      suggestions.every((match) =>
          match.rawText.contains('≈') ||
          match.rawText.contains('(संभावित)') ||
          match.mauzaLabel.contains('≈') ||
          match.mauzaLabel.contains('(संभावित)')),
      isTrue,
    );
    expect(suggestions.any((match) => match.mauzaIndex == 0), isFalse);
  });
}
