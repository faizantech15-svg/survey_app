import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_blue_classic/flutter_blue_classic.dart';
import 'package:usb_serial/usb_serial.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';
import 'package:latlong2/latlong.dart';
import 'nmea.dart';
import 'ntrip.dart';
import 'map_page.dart';
import 'units.dart';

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

  int _tabIndex = 0;
  BluetoothConnection? _btConn;
  UsbPort? _usbPort;
  StreamSubscription<Uint8List>? _usbSub;
  StreamSubscription<Position>? _phoneGpsSub;

  List<BluetoothDevice> _bonded = [];
  List<UsbDevice> _usbDevices = [];
  int _baudRate = 460800;
  double _laggiHath = 6.5;
  bool _usePhoneGpsFallback = true;
  DateTime? _lastRtkPacket;

  static const List<int> _allBaudRates = [
    1200, 2400, 4800, 9600, 14400, 19200, 28800, 38400,
    56000, 57600, 115200, 128000, 230400, 256000, 460800,
    500000, 921600, 1000000
  ];

  final _points = <SurveyPoint>[];
  String _status = 'Not connected', _ntripStatus = '';
  int _rtcmBytes = 0;
  Timer? _ggaTimer;

  final host = TextEditingController(),
      port = TextEditingController(text: '2101'),
      mount = TextEditingController(),
      user = TextEditingController(),
      pass = TextEditingController(),
      prefix = TextEditingController(text: 'P');

  @override
  void initState() {
    super.initState();
    _loadSavedPrefs();
    _loadDevices();
    _startPhoneGps();
  }

  Future<void> _loadSavedPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      host.text = prefs.getString('ntrip_host') ?? '';
      port.text = prefs.getString('ntrip_port') ?? '2101';
      mount.text = prefs.getString('ntrip_mount') ?? '';
      user.text = prefs.getString('ntrip_user') ?? '';
      pass.text = prefs.getString('ntrip_pass') ?? '';
      _baudRate = prefs.getInt('usb_baud') ?? 460800;
      _laggiHath = prefs.getDouble('laggi_hath') ?? 6.5;
    });
  }

  Future<void> _savePrefs() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('ntrip_host', host.text.trim());
    await prefs.setString('ntrip_port', port.text.trim());
    await prefs.setString('ntrip_mount', mount.text.trim());
    await prefs.setString('ntrip_user', user.text);
    await prefs.setString('ntrip_pass', pass.text);
    await prefs.setInt('usb_baud', _baudRate);
    await prefs.setDouble('laggi_hath', _laggiHath);
  }

  Future<void> _startPhoneGps() async {
    await Permission.location.request();
    _phoneGpsSub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(accuracy: LocationAccuracy.best),
    ).listen((pos) {
      final rtkActive = _lastRtkPacket != null &&
          DateTime.now().difference(_lastRtkPacket!).inSeconds < 3;
      if (!rtkActive && _usePhoneGpsFallback) {
        setState(() {
          _nmea.fix.isPhoneGps = true;
          _nmea.fix.lat = pos.latitude;
          _nmea.fix.lon = pos.longitude;
          _nmea.fix.alt = pos.altitude;
          _nmea.fix.hAcc = pos.accuracy;
          _nmea.fix.vAcc = pos.altitudeAccuracy;
        });
      }
    });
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
      await _savePrefs();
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
        _lastRtkPacket = DateTime.now();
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
        _lastRtkPacket = DateTime.now();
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
      await _savePrefs();
      await _ntrip.connect(
        host: host.text.trim(),
        port: int.parse(port.text),
        mount: mount.text.trim(),
        user: user.text,
        pass: pass.text,
        onRtcm: (b) {
          _rtcmBytes += b.length;
          _sendToReceiver(b);
        },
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
    final file = File('${dir.path}/MF_PLUS_points.csv')..writeAsStringSync(sb.toString());
    await Share.shareXFiles([XFile(file.path)]);
  }

  @override
  void dispose() {
    _phoneGpsSub?.cancel();
    _usbSub?.cancel();
    _ggaTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final f = _nmea.fix;
    final pages = [
      // Tab 0: Device & Saved CORS
      ListView(padding: const EdgeInsets.all(12), children: [
        Text(_status, style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.green)),
        const SizedBox(height: 8),
        Row(children: [
          const Text('Baud Rate: '),
          DropdownButton<int>(
            value: _baudRate,
            items: _allBaudRates
                .map((b) => DropdownMenuItem(value: b, child: Text('$b')))
                .toList(),
            onChanged: (v) {
              if (v != null) {
                setState(() => _baudRate = v);
                _savePrefs();
              }
            },
          ),
          const Spacer(),
          TextButton.icon(
              onPressed: _loadDevices, icon: const Icon(Icons.refresh), label: const Text('Refresh')),
        ]),
        Row(children: [
          const Text('लग्गी (Laggi): '),
          DropdownButton<double>(
            value: _laggiHath,
            items: const [
              DropdownMenuItem(value: 5.5, child: Text('5.5 हाथ')),
              DropdownMenuItem(value: 6.0, child: Text('6.0 हाथ')),
              DropdownMenuItem(value: 6.5, child: Text('6.5 हाथ')),
            ],
            onChanged: (v) {
              if (v != null) {
                setState(() => _laggiHath = v);
                _savePrefs();
              }
            },
          ),
          const Spacer(),
          Switch(
              value: _usePhoneGpsFallback,
              onChanged: (v) => setState(() => _usePhoneGpsFallback = v)),
          const Text('Phone GPS'),
        ]),
        const Divider(),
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
            title: Text(d.name ?? d.address),
            subtitle: Text(d.address),
            onTap: () => _connectBt(d))),
        const Divider(),
        const Text('NTRIP (CORS — Auto Saved)', style: TextStyle(fontWeight: FontWeight.bold)),
        TextField(controller: host, decoration: const InputDecoration(labelText: 'Host / IP')),
        TextField(controller: port, decoration: const InputDecoration(labelText: 'Port')),
        TextField(controller: mount, decoration: const InputDecoration(labelText: 'Mountpoint')),
        TextField(controller: user, decoration: const InputDecoration(labelText: 'Username')),
        TextField(controller: pass, obscureText: true, decoration: const InputDecoration(labelText: 'Password')),
        const SizedBox(height: 8),
        Row(children: [
          ElevatedButton(onPressed: _startNtrip, child: const Text('Connect NTRIP')),
          const SizedBox(width: 12),
          OutlinedButton(onPressed: _ntrip.disconnect, child: const Text('Stop')),
        ]),
        Text('$_ntripStatus  |  RTCM: $_rtcmBytes B'),
      ]),

      // Tab 1: Status & H/V Accuracy
      ListView(padding: const EdgeInsets.all(16), children: [
        Text(f.qualityName,
            style: TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.bold,
                color: f.quality == 4 ? Colors.green : Colors.orange)),
        const SizedBox(height: 8),
        Card(
          color: Colors.blueGrey.shade50,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('H Accuracy: ${SurveyUnits.formatAcc(f.effectiveHAcc)}',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                Text('V Accuracy: ${SurveyUnits.formatAcc(f.effectiveVAcc)}',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text('Lat: ${f.lat?.toStringAsFixed(9) ?? '-'}', style: const TextStyle(fontSize: 16)),
        Text('Lon: ${f.lon?.toStringAsFixed(9) ?? '-'}', style: const TextStyle(fontSize: 16)),
        Text('Alt: ${f.alt?.toStringAsFixed(3) ?? '-'} m', style: const TextStyle(fontSize: 16)),
        Text('Sats: ${f.sats}   |   HDOP: ${f.hdop ?? '-'}', style: const TextStyle(fontSize: 16)),
        const SizedBox(height: 16),
        TextField(controller: prefix, decoration: const InputDecoration(labelText: 'Point prefix')),
        const SizedBox(height: 8),
        ElevatedButton.icon(
          onPressed: _savePoint,
          icon: const Icon(Icons.add_location_alt),
          label: const Text('SAVE POINT'),
        ),
      ]),

      // Tab 2: Saved Points
      Column(children: [
        Expanded(
          child: ListView(
            children: _points
                .map((p) => ListTile(
                      title: Text('${p.name} (${p.quality})'),
                      subtitle: Text(
                          '${p.lat.toStringAsFixed(8)}, ${p.lon.toStringAsFixed(8)} | Alt: ${p.alt.toStringAsFixed(2)}m'),
                    ))
                .toList(),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(8),
          child: ElevatedButton.icon(
            onPressed: _points.isEmpty ? null : _export,
            icon: const Icon(Icons.share),
            label: const Text('Export & Share CSV'),
          ),
        ),
      ]),

      // Tab 3: Pro Satellite Map + 5 Rubber-Band Lines
      MapPage(
        fix: f,
        savedPoints: _points.map((p) => LatLng(p.lat, p.lon)).toList(),
        laggiHath: _laggiHath,
      ),
    ];

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            const Text('M.F PLUS', style: TextStyle(fontWeight: FontWeight.bold)),
            const Spacer(),
            Text(
              'H: ${f.effectiveHAcc != null ? "${f.effectiveHAcc!.toStringAsFixed(3)}m" : "-"} | V: ${f.effectiveVAcc != null ? "${f.effectiveVAcc!.toStringAsFixed(3)}m" : "-"}',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Colors.blue),
            ),
          ],
        ),
      ),
      body: pages[_tabIndex],
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _tabIndex,
        type: BottomNavigationBarType.fixed,
        onTap: (i) => setState(() => _tabIndex = i),
        items: const [
          BottomNavigationBarItem(icon: Icon(Icons.settings_input_hdmi), label: 'Device'),
          BottomNavigationBarItem(icon: Icon(Icons.gps_fixed), label: 'Status'),
          BottomNavigationBarItem(icon: Icon(Icons.list_alt), label: 'Points'),
          BottomNavigationBarItem(icon: Icon(Icons.map), label: 'Map'),
        ],
      ),
    );
  }
}
