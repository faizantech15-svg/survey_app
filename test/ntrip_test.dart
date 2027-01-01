import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/ntrip.dart';

void main() {
  test('NTRIP watchdog marks only explicitly accepted correction data', () {
    var now = DateTime.utc(2027, 1, 1);
    final watchdog = NtripDataWatchdog(
      timeout: const Duration(seconds: 4),
      clock: () => now,
    );

    expect(watchdog.isStalled(connected: true), isFalse);
    watchdog.markData();
    now = now.add(const Duration(seconds: 3, milliseconds: 999));
    expect(watchdog.isStalled(connected: true), isFalse);
    now = now.add(const Duration(milliseconds: 1));
    expect(watchdog.isStalled(connected: true), isTrue);
    expect(watchdog.isStalled(connected: false), isFalse);
    watchdog.clear();
    expect(watchdog.isStalled(connected: true), isFalse);
  });
}
