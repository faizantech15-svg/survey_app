import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/rover_layer.dart';

void main() {
  test('bearing interpolates the short way across north', () {
    expect(lerpBearing(350, 10, 0.5), closeTo(0, 1e-9));
    expect(lerpBearing(10, 350, 0.25), closeTo(5, 1e-9));
  });
}
