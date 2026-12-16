import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
