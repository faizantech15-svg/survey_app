import 'dart:isolate';
import 'dart:typed_data';

int fingerprint(Float64List values) {
  final bytes = ByteData.view(
    values.buffer,
    values.offsetInBytes,
    values.lengthInBytes,
  );

  var hash = 0x123456789abcdef;
  const mask = 0x7fffffffffffffff;

  var offset = 0;
  while (offset + 4 <= values.lengthInBytes) {
    hash =
        ((hash ^ bytes.getUint32(offset, Endian.host)) * 0x100000001b3) & mask;
    offset += 4;
  }

  while (offset < values.lengthInBytes) {
    hash = ((hash ^ bytes.getUint8(offset)) * 0x100000001b3) & mask;
    offset++;
  }

  return hash;
}

double median(List<double> values) {
  values.sort();
  return values[values.length ~/ 2];
}

Future<void> main() async {
  final values = Float64List(500000);
  for (var i = 0; i < values.length; i++) {
    values[i] = i.toDouble();
  }

  final expected = fingerprint(values);

  // Warm-up
  await Isolate.run(() => fingerprint(values));

  final syncTimes = <double>[];
  final isolateTimes = <double>[];

  for (var i = 0; i < 5; i++) {
    var watch = Stopwatch()..start();
    final syncHash = fingerprint(values);
    watch.stop();
    syncTimes.add(watch.elapsedMicroseconds / 1000);

    watch = Stopwatch()..start();
    final isolateHash = await Isolate.run(() => fingerprint(values));
    watch.stop();
    isolateTimes.add(watch.elapsedMicroseconds / 1000);

    if (syncHash != expected || isolateHash != expected) {
      throw StateError('Fingerprint mismatch');
    }
  }

  print('===== ISOLATE FINGERPRINT PROBE =====');
  print('Vertices: ${values.length}');
  print('Synchronous median: ${median(syncTimes).toStringAsFixed(2)} ms');
  print('Isolate median: ${median(isolateTimes).toStringAsFixed(2)} ms');
  print('Hash consistency: PASS');
}
