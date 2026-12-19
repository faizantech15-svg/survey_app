import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

class NtripDataWatchdog {
  NtripDataWatchdog({this.timeout = const Duration(seconds: 4)});

  final Duration timeout;
  DateTime? _lastDataAt;

  void markData() => _lastDataAt = DateTime.now();

  void clear() => _lastDataAt = null;

  bool isStalled({required bool connected}) {
    if (!connected) return false;
    final last = _lastDataAt;
    return last != null &&
        DateTime.now().difference(last) >= timeout;
  }
}

class NtripClient {
  Socket? _s;
  bool connected = false;

  /// [onRtcm] receives correction bytes to forward to the receiver.
  Future<void> connect({
    required String host,
    required int port,
    required String mount,
    required String user,
    required String pass,
    required void Function(Uint8List) onRtcm,
    required void Function(String) onStatus,
  }) async {
    await disconnect();
    _s = await Socket.connect(host, port, timeout: const Duration(seconds: 10));
    final auth = base64Encode(utf8.encode('$user:$pass'));
    _s!.add(utf8.encode('GET /$mount HTTP/1.1\r\n'
        'Host: $host\r\n'
        'Ntrip-Version: Ntrip/2.0\r\n'
        'User-Agent: NTRIP SurveyApp/0.1\r\n'
        'Authorization: Basic $auth\r\n'
        'Connection: close\r\n\r\n'));
    var headerDone = false;
    final head = BytesBuilder();
    _s!.listen((data) {
      if (headerDone) return onRtcm(Uint8List.fromList(data));
      head.add(data);
      final txt = latin1.decode(head.toBytes());
      final end = txt.indexOf('\r\n\r\n');
      if (end < 0 && !txt.startsWith('ICY 200 OK')) return;
      headerDone = true;
      if (txt.contains(' 200 ')) {
        connected = true;
        onStatus('NTRIP connected');
        final rest = head.toBytes().sublist(end >= 0 ? end + 4 : txt.indexOf('\r\n') + 2);
        if (rest.isNotEmpty) onRtcm(Uint8List.fromList(rest));
      } else {
        onStatus('NTRIP error: ${txt.split('\r\n').first}');
        disconnect();
      }
    }, onDone: () {
      connected = false;
      onStatus('NTRIP closed');
    }, onError: (e) {
      connected = false;
      onStatus('NTRIP error: $e');
    });
  }

  void sendGga(String gga) {
    if (connected) _s?.add(utf8.encode('$gga\r\n'));
  }

  Future<void> disconnect() async {
    connected = false;
    await _s?.close();
    _s = null;
  }
}

class RtcmBaseStationParser {
  final List<int> _buffer = [];

  void clear() => _buffer.clear();

  ({double latitude, double longitude})? addBytes(Uint8List bytes) {
    _buffer.addAll(bytes);
    ({double latitude, double longitude})? latest;

    while (_buffer.length >= 3) {
      final sync = _buffer.indexOf(0xD3);
      if (sync < 0) {
        _buffer.clear();
        break;
      }
      if (sync > 0) _buffer.removeRange(0, sync);
      if (_buffer.length < 3) break;

      final payloadLength = ((_buffer[1] & 0x03) << 8) | _buffer[2];
      final frameLength = payloadLength + 6;
      if (_buffer.length < frameLength) break;

      final frame = _buffer.sublist(0, frameLength);
      _buffer.removeRange(0, frameLength);
      if (_crc24q(frame, frameLength - 3) !=
          ((frame[frameLength - 3] << 16) |
              (frame[frameLength - 2] << 8) |
              frame[frameLength - 1])) {
        continue;
      }

      final payload = Uint8List.fromList(frame.sublist(3, frameLength - 3));
      if (payload.length * 8 < 152) continue;
      final messageType = _readUnsigned(payload, 0, 12);
      if (messageType != 1005 && messageType != 1006) {
        continue;
      }

      const ecefOffset = 34;
      final x = _readSigned(payload, ecefOffset, 38) * 0.0001;
      final y = _readSigned(payload, ecefOffset + 40, 38) * 0.0001;
      final z = _readSigned(payload, ecefOffset + 80, 38) * 0.0001;
      final position = _toGeodetic(x, y, z);
      if (position != null) latest = position;
    }

    return latest;
  }

  static int _crc24q(List<int> data, int length) {
    var crc = 0;
    for (var index = 0; index < length; index++) {
      crc ^= data[index] << 16;
      for (var bit = 0; bit < 8; bit++) {
        crc <<= 1;
        if ((crc & 0x1000000) != 0) crc ^= 0x1864CFB;
      }
    }
    return crc & 0xFFFFFF;
  }

  static int _readUnsigned(Uint8List bytes, int start, int count) {
    var value = 0;
    for (var bit = start; bit < start + count; bit++) {
      value = (value << 1) |
          ((bytes[bit >> 3] >> (7 - (bit & 7))) & 1);
    }
    return value;
  }

  static int _readSigned(Uint8List bytes, int start, int count) {
    final value = _readUnsigned(bytes, start, count);
    final signBit = 1 << (count - 1);
    return (value & signBit) == 0 ? value : value - (1 << count);
  }

  static ({double latitude, double longitude})? _toGeodetic(
    double x,
    double y,
    double z,
  ) {
    const semiMajor = 6378137.0;
    const eccentricitySquared = 6.69437999014e-3;
    final p = math.sqrt(x * x + y * y);
    final radiusFromCenter = math.sqrt(p * p + z * z);
    if (!radiusFromCenter.isFinite ||
        radiusFromCenter < 5000000 ||
        radiusFromCenter > 8000000) {
      return null;
    }
    final longitude = math.atan2(y, x);
    if (p < 1e-8) {
      return (
        latitude: z > 0 ? 90.0 : -90.0,
        longitude: longitude * 180 / math.pi,
      );
    }

    var latitude = math.atan2(z, p * (1 - eccentricitySquared));
    for (var iteration = 0; iteration < 10; iteration++) {
      final sinLatitude = math.sin(latitude);
      final radius = semiMajor /
          math.sqrt(1 - eccentricitySquared * sinLatitude * sinLatitude);
      final height = p / math.cos(latitude) - radius;
      final next = math.atan2(
        z,
        p * (1 - eccentricitySquared * radius / (radius + height)),
      );
      if ((next - latitude).abs() < 1e-12) {
        latitude = next;
        break;
      }
      latitude = next;
    }
    final latitudeDegrees = latitude * 180 / math.pi;
    final longitudeDegrees = longitude * 180 / math.pi;
    if (!latitudeDegrees.isFinite ||
        !longitudeDegrees.isFinite ||
        latitudeDegrees.abs() > 90 ||
        longitudeDegrees.abs() > 180) {
      return null;
    }
    return (latitude: latitudeDegrees, longitude: longitudeDegrees);
  }
}
