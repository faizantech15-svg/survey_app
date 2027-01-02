import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:survey_app/khesra_search.dart';

void main() {
  test('searchKhesra returns matches across all 5 Mauzas together', () {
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
        rawText: '1278',
        normalizedDigits: '1278',
        mauzaIndex: 1,
        mauzaLabel: 'मौज़ा 2',
        layerName: '5_Mauza',
        latLng: LatLng(26.060, 86.520),
      ),
      const KhesraMatch(
        rawText: '१२५८',
        normalizedDigits: '1258',
        mauzaIndex: 2,
        mauzaLabel: 'मौज़ा 3',
        layerName: '5_Mauza',
        latLng: LatLng(26.070, 86.530),
      ),
      const KhesraMatch(
        rawText: '१२७६',
        normalizedDigits: '1276',
        mauzaIndex: 3,
        mauzaLabel: 'मौज़ा 4',
        layerName: '5_Mauza',
        latLng: LatLng(26.080, 86.540),
      ),
      const KhesraMatch(
        rawText: '१२५६',
        normalizedDigits: '1256',
        mauzaIndex: 4,
        mauzaLabel: 'मौज़ा 5',
        layerName: '5_Mauza',
        latLng: LatLng(26.090, 86.550),
      ),
    ];

    final results = KhesraSearchEngine.searchKhesra(samples, '1278');
    final mauzas = results.map((m) => m.mauzaIndex).toSet();
    expect(mauzas, containsAll(<int>[0, 1, 2, 3, 4]));
  });
}
