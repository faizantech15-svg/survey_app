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

    test('extracts Khesra from Hindi natural-language query', () {
      final results = KhesraSearchEngine.searchKhesra(
        [_match('663')],
        'खेसरा 663 दिखाओ',
      );
      expect(results, hasLength(1));
      expect(results.single.normalizedDigits, '663');
    });

    test('extracts Khesra from English natural-language query', () {
      final results = KhesraSearchEngine.searchKhesra(
        [_match('1278')],
        'Show Khesra number 1278',
      );
      expect(results, hasLength(1));
    });

    test('does not interpret coordinates as Khesra number', () {
      final results = KhesraSearchEngine.searchKhesra(
        [_match('25')],
        '25.123, 86.123',
      );
      expect(results, isEmpty);
    });

    test('does not guess when query contains multiple plot numbers', () {
      final results = KhesraSearchEngine.searchKhesra(
        [_match('663'), _match('1278')],
        'खेसरा 663 और 1278',
      );
      expect(results, isEmpty);
    });

    test('accepts a standalone plot number', () {
      expect(KhesraSearchEngine.extractPlotNumber('123'), '123');
    });

    test('accepts an explicitly labelled Khesra number', () {
      expect(KhesraSearchEngine.extractPlotNumber('Khesra No. 123'), '123');
      expect(KhesraSearchEngine.extractPlotNumber('खेसरा १२३'), '123');
    });

    test('rejects unrelated road and area annotations', () {
      expect(KhesraSearchEngine.extractPlotNumber('Road 123'), isEmpty);
      expect(KhesraSearchEngine.extractPlotNumber('Area 45'), isEmpty);
    });

    test('does not let a trailing Plot label legitimize Area number', () {
      expect(KhesraSearchEngine.extractPlotNumber('Area 45 Plot'), isEmpty);
      expect(KhesraSearchEngine.extractPlotNumber('Plot No. 123'), '123');
    });

    test('rejects labels containing multiple numeric values', () {
      expect(
        KhesraSearchEngine.extractPlotNumber('Plot 123 Area 45'),
        isEmpty,
      );
    });

    test('normalizes OCR visual twins in standalone search queries', () {
      final results = KhesraSearchEngine.searchKhesra(
        [_match('1278')],
        'I278',
      );
      expect(results, hasLength(1));
      expect(results.single.normalizedDigits, '1278');
    });

    test('normalizes OCR visual twins in labelled search queries', () {
      final results = KhesraSearchEngine.searchKhesra(
        [_match('663')],
        'Khesra G63',
      );
      expect(results, hasLength(1));
      expect(results.single.normalizedDigits, '663');
    });

    test('does not convert OCR-like letters inside ordinary words', () {
      final results = KhesraSearchEngine.searchKhesra(
        [_match('1278')],
        'Show Khesra number I278',
      );
      expect(results, hasLength(1));
    });

    test('uses visual-twin fallback when exact search has no result', () {
      final results = KhesraSearchEngine.searchKhesra(
        [_match('9278')],
        '1278',
      );
      expect(results, hasLength(1));
      expect(results.single.normalizedDigits, '9278');
      expect(results.single.rawText, contains('संभावित'));
    });

    test('does not use visual-twin fallback when exact match exists', () {
      final results = KhesraSearchEngine.searchKhesra(
        [_match('1278'), _match('9278')],
        '1278',
      );
      expect(results, hasLength(1));
      expect(results.single.normalizedDigits, '1278');
    });
  });
}
