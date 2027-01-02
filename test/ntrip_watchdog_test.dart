import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/ntrip.dart';

void main() {
  test('disconnect and reconnect restart correction timeout state', () {
    var now = DateTime.utc(2027, 1, 1);
    final watchdog = NtripDataWatchdog(
      timeout: const Duration(seconds: 4),
      clock: () => now,
    );

    watchdog.markData();
    now = now.add(const Duration(seconds: 3));
    expect(watchdog.isStalled(connected: false), isFalse);
    watchdog.clear();
    now = now.add(const Duration(minutes: 1));
    expect(watchdog.isStalled(connected: true), isFalse);

    watchdog.markData();
    now = now.add(const Duration(seconds: 3));
    expect(watchdog.isStalled(connected: true), isFalse);
    watchdog.markData();
    now = now.add(const Duration(seconds: 3));
    expect(watchdog.isStalled(connected: true), isFalse);
    now = now.add(const Duration(seconds: 1));
    expect(watchdog.isStalled(connected: true), isTrue);
    watchdog.clear();
    expect(watchdog.isStalled(connected: true), isFalse);
  });
}
