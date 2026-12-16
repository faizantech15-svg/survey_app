import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_blue_classic/flutter_blue_classic.dart';
import 'package:usb_serial/usb_serial.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';
import 'nmea.dart';
import 'ntrip.dart';
import 'map_page.dart';

void main() => runApp(const MaterialApp(
  title: 'M.F PLUS',
  debugShowCheckedModeBanner: false,
  home: Home(),
));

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
  
  BluetoothConnection? _btConn;
  UsbPort? _usbPort;
  StreamSubscription<Uint8List>? _usbSub;
  
  List<BluetoothDevice> _bonded = [];
  List<UsbDevice> _usbDevices = [];
  int _baudRate = 460800;

  static const List<int> _allBaudRates = [
    1200, 2400, 4800, 9600, 14400, 19200, 28800, 38400,
    56000, 57600, 115200, 128000, 230400, 256000, 460800,
    500000, 921600, 1000000
  ];
  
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
    final btList = await _bt.bondedDevices ?? [];
    final usbList = await UsbSerial.listDevices();
    setState(() {
      _bonded = btList;
      _usbDevices = usbList;
    });
  }

  Future<void> _disconnectAll() async {
    await _usbSub?.cancel();
    _usbSub = null;
    await _usbPort?.close();
    _usbPort = null;
    await _btConn?.finish();
    _btConn = null;
  }

  Future<void> _connectUsb(UsbDevice d) async {
    try {
      await _disconnectAll();
      setState(() => _status = 'Connecting USB...');
      _usbPort = await d.create();
      if (_usbPort == null || !(await _usbPort!.open())) {
        setState(() => _status = 'USB permission denied or failed');
        return;
      }
      await _usbPort!.setDTR(true);
      await _usbPort!.setRTS(true);
      await _usbPort!.setPortParameters(
        _baudRate, UsbPort.DATABITS_8, UsbPort.STOPBITS_1, UsbPort.PARITY_NONE);
      
      setState(() => _status = 'USB Connected: ${d.productName ?? d.deviceName} ($_baudRate)');
      _usbSub = _usbPort!.inputStream?.listen((Uint8List b) {
        if (_nmea.feed(latin1.decode(b, allowInvalid: true))) setState(() {});
      }, onDone: () => setState(() => _status = 'USB Disconnected'));
    } catch (e) {
      setState(() => _status = 'USB Error: $e');
    }
  }

  Future<void> _connectBt(BluetoothDevice d) async {
    try {
      await _disconnectAll();
      setState(() => _status = 'Connecting BT...');
      _btConn = await _bt.connect(d.address);
      setState(() => _status = 'BT Connected: ${d.name}');
      _btConn!.input?.listen((Uint8List b) {
        if (_nmea.feed(latin1.decode(b, allowInvalid: true))) setState(() {});
      }, onDone: () => setState(() => _status = 'BT Disconnected'));
    } catch (e) {
      setState(() => _status = 'BT Error: $e');
    }
  }

  void _sendToReceiver(Uint8List data) {
    if (_usbPort != null) {
      _usbPort!.write(data);
    } else if (_btConn != null) {
      _btConn!.output.add(data);
    }
  }

  Future<void> _startNtrip() async {
    try {
      await _ntrip.connect(
        host: host.text.trim(), port: int.parse(port.text), mount: mount.text.trim(),
        user: user.text, pass: pass.text,
        onRtcm: (b) { _rtcmBytes += b.length; _sendToReceiver(b); },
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
        appBar: AppBar(
          title: const Text('M.F PLUS', style: TextStyle(fontWeight: FontWeight.bold)),
          bottom: const TabBar(tabs: [
            Tab(text: 'Device'),
            Tab(text: 'Status'),
            Tab(text: 'Points'),
            Tab(text: 'Map')
          ]),
        ),
        body: TabBarView(children: [
          ListView(padding: const EdgeInsets.all(12), children: [
            Text(_status, style: const TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Row(children: [
              const Text('USB Baud Rate: '),
              DropdownButton<int>(
                value: _baudRate,
                items: _allBaudRates
                    .map((b) => DropdownMenuItem(value: b, child: Text('$b'))).toList(),
                onChanged: (v) { if (v != null) setState(() => _baudRate = v); },
              ),
              const Spacer(),
              TextButton.icon(onPressed: _loadDevices, icon: const Icon(Icons.refresh), label: const Text('Refresh')),
            ]),
            const Text('USB Devices (OTG)', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.blue)),
            if (_usbDevices.isEmpty) const Text('Koi USB device nahi mila (OTG lagake Refresh dabaye)'),
            ..._usbDevices.map((d) => ListTile(
                leading: const Icon(Icons.usb),
                title: Text(d.productName ?? d.deviceName),
                subtitle: Text('VID: ${d.vid} PID: ${d.pid}'),
                onTap: () => _connectUsb(d))),
            const Divider(),
            const Text('Bluetooth Devices', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.blue)),
            ..._bonded.map((d) => ListTile(
                leading: const Icon(Icons.bluetooth),
                title: Text(d.name ?? d.address), subtitle: Text(d.address),
                onTap: () => _connectBt(d))),
            const Divider(),
            const Text('NTRIP (CORS)', style: TextStyle(fontWeight: FontWeight.bold)),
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
