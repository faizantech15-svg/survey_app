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

  Map<String, dynamic> toJson() => {
        'name': name,
        'lat': lat,
        'lon': lon,
        'alt': alt,
        'quality': quality,
        't': t.toIso8601String(),
      };

  factory SurveyPoint.fromJson(Map<String, dynamic> j) => SurveyPoint(
        j['name'],
        (j['lat'] as num).toDouble(),
        (j['lon'] as num).toDouble(),
        (j['alt'] as num).toDouble(),
        j['quality'] ?? '',
        DateTime.tryParse(j['t'] ?? '') ?? DateTime.now(),
      );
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
  bool _usePhoneGpsFallback = true;
  DateTime? _lastRtkPacket;
  DateTime? _lastRtcmPacket;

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

  Color get _satStatusColor {
    final f = _nmea.fix;
    if (f.isPhoneGps) return Colors.blue;
    if (f.quality == 4) return Colors.green;
    if (f.quality == 5 || f.quality == 2) return Colors.amber.shade700;
    if (f.quality == 1) return Colors.blue;
    return Colors.red;
  }

  Color get _corsStatusColor {
    if (_lastRtcmPacket != null &&
        DateTime.now().difference(_lastRtcmPacket!).inSeconds < 6) {
      return Colors.green;
    }
    if (_ntripStatus.toLowerCase().contains('connect')) {
      return Colors.amber.shade700;
    }
    return Colors.red;
  }

  Future<void> _loadSavedPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final savedPtsRaw = prefs.getString('saved_points_json');
    setState(() {
      host.text = prefs.getString('ntrip_host') ?? '';
      port.text = prefs.getString('ntrip_port') ?? '2101';
      mount.text = prefs.getString('ntrip_mount') ?? '';
      user.text = prefs.getString('ntrip_user') ?? '';
      pass.text = prefs.getString('ntrip_pass') ?? '';
      _baudRate = prefs.getInt('usb_baud') ?? 460800;
      if (savedPtsRaw != null) {
        final list = jsonDecode(savedPtsRaw) as List;
        _points.clear();
        _points.addAll(list.map((e) => SurveyPoint.fromJson(e)));
      }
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
  }

  Future<void> _persistPoints() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        'saved_points_json', jsonEncode(_points.map((e) => e.toJson()).toList()));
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
          _lastRtcmPacket = DateTime.now();
          _sendToReceiver(b);
          setState(() {});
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
    _persistPoints();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Recorded: $name (${f.qualityName})'),
        duration: const Duration(seconds: 1),
      ),
    );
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
          Switch(
              value: _usePhoneGpsFallback,
              onChanged: (v) => setState(() => _usePhoneGpsFallback = v)),
          const Text('Phone GPS'),
          TextButton.icon(
              onPressed: _loadDevices, icon: const Icon(Icons.refresh), label: const Text('Refresh')),
        ]),
        const Text('मानक इकाई: 1 कट्ठा = 4.366 डिसमिल (20 धुर)',
            style: TextStyle(fontSize: 12, color: Colors.black54, fontWeight: FontWeight.bold)),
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
          OutlinedButton(
              onPressed: () {
                _ntrip.disconnect();
                setState(() {
                  _lastRtcmPacket = null;
                  _ntripStatus = 'Stopped';
                });
              },
              child: const Text('Stop')),
        ]),
        Text('$_ntripStatus  |  RTCM: $_rtcmBytes B'),
      ]),

      ListView(padding: const EdgeInsets.all(16), children: [
        Text(f.qualityName,
            style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: _satStatusColor)),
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

      Column(children: [
        Expanded(
          child: _points.isEmpty
              ? const Center(child: Text('Abhi koi point record nahi hua hai'))
              : ListView.builder(
                  itemCount: _points.length,
                  itemBuilder: (ctx, i) {
                    final p = _points[i];
                    return ListTile(
                      title: Text('${p.name} (${p.quality})'),
                      subtitle: Text(
                          '${p.lat.toStringAsFixed(8)}, ${p.lon.toStringAsFixed(8)} | Alt: ${p.alt.toStringAsFixed(2)}m'),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline, color: Colors.red),
                        onPressed: () {
                          setState(() => _points.removeAt(i));
                          _persistPoints();
                        },
                      ),
                    );
                  },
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

      MapPage(
        fix: f,
        savedPoints: _points.map((p) => LatLng(p.lat, p.lon)).toList(),
        savedNames: _points.map((p) => p.name).toList(),
        onRecordPoint: _savePoint,
        onOpenPointsTab: () => setState(() => _tabIndex = 2),
        onAddManualPoint: (name, lat, lon) {
          setState(() => _points.add(SurveyPoint(name, lat, lon, 0, 'Manual', DateTime.now())));
          _persistPoints();
        },
        onMovePoint: (idx, lat, lon) {
          final old = _points[idx];
          setState(() =>
              _points[idx] = SurveyPoint(old.name, lat, lon, old.alt, old.quality, old.t));
          _persistPoints();
        },
        onDeletePoint: (idx) {
          setState(() => _points.removeAt(idx));
          _persistPoints();
        },
      ),
    ];

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            const Text('M.F PLUS', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              decoration: BoxDecoration(
                color: _satStatusColor,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.satellite_alt, color: Colors.white, size: 15),
                  const SizedBox(width: 3),
                  Text('${f.sats}',
                      style: const TextStyle(
                          color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: _corsStatusColor,
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.cell_tower, color: Colors.white, size: 15),
            ),
            const Spacer(),
            Text(
              'H:${f.effectiveHAcc != null ? "${f.effectiveHAcc!.toStringAsFixed(2)}m" : "-"}\nV:${f.effectiveVAcc != null ? "${f.effectiveVAcc!.toStringAsFixed(2)}m" : "-"}',
              textAlign: TextAlign.right,
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.black87),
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
