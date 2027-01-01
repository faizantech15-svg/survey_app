import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/line_stakeout.dart';

void main() {
  test('positive offset is left when facing B', () {
    expect(lineStakeoutSide(1), 'left');
    expect(lineStakeoutSide(-1), 'right');
    expect(lineStakeoutSide(0), 'right');
  });
}
