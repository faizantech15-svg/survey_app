import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_blue_classic/flutter_blue_classic.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';
import 'nmea.dart';
import 'ntrip.dart';
import 'map_page.dart';

void main() => runApp(const MaterialApp(home: Home()));

class SurveyPoint {
  final String name;
  final double lat, lon, alt;
  final String quality;
  final DateTime t;
  SurveyPoint(this.name, this.lat, this.lon, this.alt, this.quality, this.t);
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final _bt = FlutterBlueClassic();
  final _nmea = NmeaParser();
  final _ntrip = NtripClient();
  BluetoothConnection? _conn;
  List<BluetoothDevice> _bonded = [];
  final _points = <SurveyPoint>[];
  String _status = 'Not connected', _ntripStatus = '';
  int _rtcmBytes = 0;
  Timer? _ggaTimer;

  final host = TextEditingController(), port = TextEditingController(text: '2101'),
      mount = TextEditingController(), user = TextEditingController(),
      pass = TextEditingController(), prefix = TextEditingController(text: 'P');

  @override
  void initState() {
    super.initState();
    _loadDevices();
  }

  Future<void> _loadDevices() async {
    await [Permission.bluetoothConnect, Permission.bluetoothScan, Permission.location].request();
    final d = await _bt.bondedDevices ?? [];
    setState(() => _bonded = d);
  }

  Future<void> _connect(BluetoothDevice d) async {
    try {
      setState(() => _status = 'Connecting...');
      _conn = await _bt.connect(d.address);
      setState(() => _status = 'Connected: ${d.name}');
      _conn!.input?.listen((Uint8List b) {
        if (_nmea.feed(latin1.decode(b, allowInvalid: true))) setState(() {});
      }, onDone: () => setState(() => _status = 'Disconnected'));
    } catch (e) {
      setState(() => _status = 'Error: $e');
    }
  }

  Future<void> _startNtrip() async {
    try {
      await _ntrip.connect(
        host: host.text.trim(), port: int.parse(port.text), mount: mount.text.trim(),
        user: user.text, pass: pass.text,
        onRtcm: (b) { _rtcmBytes += b.length; _conn?.output.add(b); },
        onStatus: (s) => setState(() => _ntripStatus = s),
      );
      _ggaTimer?.cancel();
      _ggaTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        final g = _nmea.lastGga;
        if (g != null) _ntrip.sendGga(g);
      });
    } catch (e) {
      setState(() => _ntripStatus = 'Error: $e');
    }
  }

  void _savePoint() {
    final f = _nmea.fix;
    if (f.lat == null || f.lon == null) return;
    final name = '${prefix.text}${_points.length + 1}';
    setState(() => _points.add(
        SurveyPoint(name, f.lat!, f.lon!, f.alt ?? 0, f.qualityName, DateTime.now())));
  }

  Future<void> _export() async {
    final sb = StringBuffer('name,lat,lon,alt,quality,time\n');
    for (final p in _points) {
      sb.writeln('${p.name},${p.lat},${p.lon},${p.alt},${p.quality},${p.t.toIso8601String()}');
    }
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/points.csv')..writeAsStringSync(sb.toString());
    await Share.shareXFiles([XFile(file.path)]);
  }

  @override
  Widget build(BuildContext context) {
    final f = _nmea.fix;
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(title: const Text('Survey App'),
            bottom: const TabBar(tabs: [Tab(text: 'Device'), Tab(text: 'Status'), Tab(text: 'Points'), Tab(text: 'Map')])),
        body: TabBarView(children: [
          ListView(padding: const EdgeInsets.all(12), children: [
            Text(_status),
            ..._bonded.map((d) => ListTile(
                title: Text(d.name ?? d.address), subtitle: Text(d.address),
                onTap: () => _connect(d))),
            TextButton(onPressed: _loadDevices, child: const Text('Refresh paired devices')),
            const Divider(),
            const Text('NTRIP', style: TextStyle(fontWeight: FontWeight.bold)),
            TextField(controller: host, decoration: const InputDecoration(labelText: 'Host')),
            TextField(controller: port, decoration: const InputDecoration(labelText: 'Port')),
            TextField(controller: mount, decoration: const InputDecoration(labelText: 'Mountpoint')),
            TextField(controller: user, decoration: const InputDecoration(labelText: 'Username')),
            TextField(controller: pass, obscureText: true, decoration: const InputDecoration(labelText: 'Password')),
            Row(children: [
              ElevatedButton(onPressed: _startNtrip, child: const Text('Connect NTRIP')),
              const SizedBox(width: 12),
              OutlinedButton(onPressed: _ntrip.disconnect, child: const Text('Stop')),
            ]),
            Text('$_ntripStatus  |  RTCM: $_rtcmBytes B'),
          ]),
          ListView(padding: const EdgeInsets.all(16), children: [
            Text(f.qualityName, style: Theme.of(context).textTheme.headlineMedium),
            Text('Lat: ${f.lat?.toStringAsFixed(9) ?? '-'}'),
            Text('Lon: ${f.lon?.toStringAsFixed(9) ?? '-'}'),
            Text('Alt: ${f.alt ?? '-'} m'),
            Text('Sats: ${f.sats}   HDOP: ${f.hdop ?? '-'}'),
            Text('UTC: ${f.time}'),
            const SizedBox(height: 16),
            TextField(controller: prefix, decoration: const InputDecoration(labelText: 'Point prefix')),
            const SizedBox(height: 8),
            ElevatedButton(onPressed: _savePoint, child: const Text('SAVE POINT')),
          ]),
          Column(children: [
            Expanded(child: ListView(children: _points.map((p) => ListTile(
                title: Text(p.name),
                subtitle: Text('${p.lat.toStringAsFixed(8)}, ${p.lon.toStringAsFixed(8)}  ${p.quality}'))).toList())),
            Padding(padding: const EdgeInsets.all(8),
                child: ElevatedButton(onPressed: _points.isEmpty ? null : _export, child: const Text('Export CSV'))),
          ]),
          MapPage(fix: f),
        ]),
      ),
    );
  }
}
