import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:survey_app/georef_satellite_target.dart';

void main() {
  test('satellite target stays exactly where tapped', () {
    const raw = LatLng(25.880012, 86.600034);
    expect(georefSatelliteTargetCoordinate(raw), same(raw));
  });

  test('georef page has no 15 ft satellite snap', () {
    final src = File('lib/map_page.dart').readAsStringSync();
    final start = src.indexOf('class _InteractiveGeorefPage extends');
    final end = src.indexOf('class _ImageGeorefPinPainter');
    expect(start, greaterThanOrEqualTo(0));
    expect(end, greaterThan(start));
    final page = src.substring(start, end);
    expect(page, isNot(contains('15 ft')));
    expect(page, isNot(contains('_snapMeters15Ft')));
    expect(page, contains('georefSatelliteTargetCoordinate(raw)'));
    expect(page, contains('snapRadiusPx = 12.0'));
  });
}
