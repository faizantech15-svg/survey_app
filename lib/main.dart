import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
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

void main() => runApp(MaterialApp(
      title: 'M.F PLUS',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        primarySwatch: Colors.indigo,
        scaffoldBackgroundColor: const Color(0xFFF3F5F9),
      ),
      home: const Home(),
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

  int _tabIndex = 2; // Default to Survey tab like Survey Master workflow
  bool _showTopoMap = false;
  int? _stakePointIndex;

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

  String _projectName = 'Default_Bihar_45N';
  String _coordSystem = 'WGS 84 / UTM Zone 45N';

  static const List<int> _allBaudRates = [
    1200, 2400, 4800, 9600, 14400, 19200, 28800, 38400,
    56000, 57600, 115200, 128000, 230400, 256000, 460800,
    500000, 921600, 1000000
  ];

  final _points = <SurveyPoint>[];
  String _status = 'Not connected', _ntripStatus = 'Idle';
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
      _projectName = prefs.getString('proj_name') ?? 'Default_Bihar_45N';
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
    await prefs.setString('proj_name', _projectName);
    await prefs.setString('ntrip_host', host.text.trim());
    await prefs.setString('ntrip_port', port.text.trim());
    await prefs.setString('ntrip_mount', mount.text.trim());
    await prefs.setString('ntrip_user', user.text);
    await prefs.setString('ntrip_pass', pass.text);
    await prefs.setInt('usb_baud', _baudRate);
  }

  Future<void> _persistPoints() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('saved_points_json',
        jsonEncode(_points.map((e) => e.toJson()).toList()));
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
    await [
      Permission.bluetoothConnect,
      Permission.bluetoothScan,
      Permission.location
    ].request();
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
        setState(() => _status = 'USB permission denied');
        return;
      }
      await _usbPort!.setDTR(true);
      await _usbPort!.setRTS(true);
      await _usbPort!.setPortParameters(_baudRate, UsbPort.DATABITS_8,
          UsbPort.STOPBITS_1, UsbPort.PARITY_NONE);

      setState(() => _status =
          'USB Connected: ${d.productName ?? d.deviceName} ($_baudRate)');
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
    setState(() => _points.add(SurveyPoint(
        name, f.lat!, f.lon!, f.alt ?? 0, f.qualityName, DateTime.now())));
    _persistPoints();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Recorded: $name (${f.qualityName})'),
        duration: const Duration(seconds: 1),
      ),
    );
  }

  Future<void> _exportCsv() async {
    final sb = StringBuffer('name,lat,lon,alt,quality,time\n');
    for (final p in _points) {
      sb.writeln(
          '${p.name},${p.lat},${p.lon},${p.alt},${p.quality},${p.t.toIso8601String()}');
    }
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/${_projectName}_points.csv')
      ..writeAsStringSync(sb.toString());
    await Share.shareXFiles([XFile(file.path)]);
  }

  Future<void> _exportDxf() async {
    final sb = StringBuffer('0\nSECTION\n2\nENTITIES\n');
    for (final p in _points) {
      final y = p.lat * 111320.0;
      final x = p.lon * 111320.0 * cos(p.lat * pi / 180.0);
      sb.writeln('0\nPOINT\n8\nSURVEY\n10\n$x\n20\n$y\n30\n${p.alt}');
      sb.writeln('0\nTEXT\n8\nLABELS\n10\n${x + 0.3}\n20\n${y + 0.3}\n40\n0.5\n1\n${p.name}');
    }
    sb.writeln('0\nENDSEC\n0\nEOF');
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/${_projectName}.dxf')
      ..writeAsStringSync(sb.toString());
    await Share.shareXFiles([XFile(file.path)]);
  }

  // --- Survey Master Sub-Dialogs & Pages ---
  void _openProjectDialog() {
    final ctrl = TextEditingController(text: _projectName);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Project Manager'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: ctrl,
              decoration: const InputDecoration(labelText: 'Project Name'),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              value: _coordSystem,
              decoration: const InputDecoration(labelText: 'Coordinate System'),
              items: const [
                DropdownMenuItem(
                    value: 'WGS 84 / UTM Zone 45N',
                    child: Text('WGS 84 / UTM Zone 45N')),
                DropdownMenuItem(
                    value: 'WGS 84 / UTM Zone 44N',
                    child: Text('WGS 84 / UTM Zone 44N')),
                DropdownMenuItem(
                    value: 'WGS 84 Geographic',
                    child: Text('WGS 84 Geographic')),
              ],
              onChanged: (v) {
                if (v != null) setState(() => _coordSystem = v);
              },
            ),
            const SizedBox(height: 8),
            const Text('Local Unit: 1 कट्ठा = 4.366 डिसमिल (20 धुर)',
                style: TextStyle(fontSize: 12, color: Colors.indigo)),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () {
              if (ctrl.text.trim().isNotEmpty) {
                setState(() => _projectName = ctrl.text.trim());
                _savePrefs();
              }
              Navigator.pop(ctx);
            },
            child: const Text('Apply'),
          ),
        ],
      ),
    );
  }

  void _openPointsListSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) => SizedBox(
          height: MediaQuery.of(context).size.height * 0.72,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    Text('Points Library (${_points.length})',
                        style: const TextStyle(
                            fontSize: 17, fontWeight: FontWeight.bold)),
                    const Spacer(),
                    IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(ctx)),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: _points.isEmpty
                    ? const Center(child: Text('कोई पॉइंट सेव नहीं है'))
                    : ListView.builder(
                        itemCount: _points.length,
                        itemBuilder: (_, i) {
                          final p = _points[i];
                          return ListTile(
                            leading: CircleAvatar(
                              backgroundColor: Colors.indigo.shade100,
                              child: Text('${i + 1}'),
                            ),
                            title: Text('${p.name}  [${p.quality}]',
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold)),
                            subtitle: Text(
                                'Lat: ${p.lat.toStringAsFixed(8)}, Lon: ${p.lon.toStringAsFixed(8)}'),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.navigation,
                                      color: Colors.green),
                                  tooltip: 'Stakeout',
                                  onPressed: () {
                                    Navigator.pop(ctx);
                                    setState(() {
                                      _stakePointIndex = i;
                                      _tabIndex = 2;
                                      _showTopoMap = true;
                                    });
                                  },
                                ),
                                IconButton(
                                  icon: const Icon(Icons.delete_outline,
                                      color: Colors.red),
                                  onPressed: () {
                                    setState(() => _points.removeAt(i));
                                    setModal(() {});
                                    _persistPoints();
                                  },
                                ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
              Padding(
                padding: const EdgeInsets.all(10),
                child: Row(
                  children: [
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: _points.isEmpty ? null : _exportCsv,
                        icon: const Icon(Icons.table_chart),
                        label: const Text('Export CSV'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: _points.isEmpty ? null : _exportDxf,
                        icon: const Icon(Icons.architecture),
                        label: const Text('Export DXF'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openCommunicationPage() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => StatefulBuilder(
          builder: (ctx, setSub) => Scaffold(
            appBar: AppBar(
              title: const Text('Communication (USB / BT)'),
              actions: [
                IconButton(
                  icon: const Icon(Icons.refresh),
                  onPressed: () async {
                    await _loadDevices();
                    setSub(() {});
                  },
                ),
              ],
            ),
            body: ListView(
              padding: const EdgeInsets.all(14),
              children: [
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.info_outline, color: Colors.indigo),
                    title: Text(_status,
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    subtitle: const Text('7Semi LG290P Default: 460800'),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Text('Baud Rate: ',
                        style: TextStyle(fontWeight: FontWeight.bold)),
                    DropdownButton<int>(
                      value: _baudRate,
                      items: _allBaudRates
                          .map((b) =>
                              DropdownMenuItem(value: b, child: Text('$b')))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) {
                          setState(() => _baudRate = v);
                          setSub(() {});
                          _savePrefs();
                        }
                      },
                    ),
                    const Spacer(),
                    Switch(
                      value: _usePhoneGpsFallback,
                      onChanged: (v) {
                        setState(() => _usePhoneGpsFallback = v);
                        setSub(() {});
                      },
                    ),
                    const Text('Phone GPS'),
                  ],
                ),
                const Divider(),
                const Text('USB OTG Devices',
                    style: TextStyle(
                        fontWeight: FontWeight.bold, color: Colors.indigo)),
                if (_usbDevices.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text('कोई USB OTG डिवाइस नहीं मिला (Refresh दबाएं)'),
                  ),
                ..._usbDevices.map((d) => Card(
                      child: ListTile(
                        leading: const Icon(Icons.usb, color: Colors.blue),
                        title: Text(d.productName ?? d.deviceName),
                        subtitle: Text('VID: ${d.vid} | PID: ${d.pid}'),
                        trailing: ElevatedButton(
                          onPressed: () async {
                            await _connectUsb(d);
                            setSub(() {});
                          },
                          child: const Text('Connect'),
                        ),
                      ),
                    )),
                const Divider(),
                const Text('Bluetooth Devices',
                    style: TextStyle(
                        fontWeight: FontWeight.bold, color: Colors.indigo)),
                ..._bonded.map((d) => Card(
                      child: ListTile(
                        leading:
                            const Icon(Icons.bluetooth, color: Colors.blue),
                        title: Text(d.name ?? d.address),
                        subtitle: Text(d.address),
                        trailing: ElevatedButton(
                          onPressed: () async {
                            await _connectBt(d);
                            setSub(() {});
                          },
                          child: const Text('Connect'),
                        ),
                      ),
                    )),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openCorsPage() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => StatefulBuilder(
          builder: (ctx, setSub) => Scaffold(
            appBar: AppBar(title: const Text('Rover / CORS (NTRIP)')),
            body: ListView(
              padding: const EdgeInsets.all(14),
              children: [
                Card(
                  color: Colors.indigo.shade50,
                  child: ListTile(
                    leading: Icon(Icons.cell_tower, color: _corsStatusColor),
                    title: Text('Status: $_ntripStatus',
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    subtitle: Text('RTCM Data Received: $_rtcmBytes Bytes'),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                    controller: host,
                    decoration: const InputDecoration(
                        labelText: 'CORS Host / IP',
                        border: OutlineInputBorder())),
                const SizedBox(height: 10),
                TextField(
                    controller: port,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                        labelText: 'Port (e.g. 2101)',
                        border: OutlineInputBorder())),
                const SizedBox(height: 10),
                TextField(
                    controller: mount,
                    decoration: const InputDecoration(
                        labelText: 'Mountpoint',
                        border: OutlineInputBorder())),
                const SizedBox(height: 10),
                TextField(
                    controller: user,
                    decoration: const InputDecoration(
                        labelText: 'Username', border: OutlineInputBorder())),
                const SizedBox(height: 10),
                TextField(
                    controller: pass,
                    obscureText: true,
                    decoration: const InputDecoration(
                        labelText: 'Password', border: OutlineInputBorder())),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: () async {
                          await _startNtrip();
                          setSub(() {});
                        },
                        icon: const Icon(Icons.play_arrow),
                        label: const Text('Start CORS'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () {
                          _ntrip.disconnect();
                          setState(() {
                            _lastRtcmPacket = null;
                            _ntripStatus = 'Stopped';
                          });
                          setSub(() {});
                        },
                        icon: const Icon(Icons.stop),
                        label: const Text('Stop'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openDeviceStatusPage() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('GNSS Rover Status')),
          body: StreamBuilder(
            stream: Stream.periodic(const Duration(milliseconds: 500)),
            builder: (ctx, _) {
              final f = _nmea.fix;
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Center(
                    child: Chip(
                      backgroundColor: _satStatusColor,
                      label: Text(f.qualityName,
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 20,
                              fontWeight: FontWeight.bold)),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                              'H Accuracy: ${SurveyUnits.formatAcc(f.effectiveHAcc)}',
                              style: const TextStyle(
                                  fontSize: 15, fontWeight: FontWeight.bold)),
                          const SizedBox(height: 6),
                          Text(
                              'V Accuracy: ${SurveyUnits.formatAcc(f.effectiveVAcc)}',
                              style: const TextStyle(
                                  fontSize: 15, fontWeight: FontWeight.bold)),
                        ],
                      ),
                    ),
                  ),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Latitude:  ${f.lat?.toStringAsFixed(9) ?? '-'}'),
                          const SizedBox(height: 4),
                          Text('Longitude: ${f.lon?.toStringAsFixed(9) ?? '-'}'),
                          const SizedBox(height: 4),
                          Text('Altitude:  ${f.alt?.toStringAsFixed(3) ?? '-'} m'),
                          const SizedBox(height: 4),
                          Text('Satellites: ${f.sats}  |  HDOP: ${f.hdop ?? '-'}'),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  // --- COGO: 4th Corner Intersection from 2 Saved Points + Distances (in Feet) ---
  void _openCogo4thCornerDialog() {
    if (_points.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('COGO के लिए कम से कम 2 कोने (Points) सेव होने चाहिए')),
      );
      return;
    }
    int idx1 = 0;
    int idx2 = _points.length > 1 ? 1 : 0;
    final d1Ctrl = TextEditingController();
    final d2Ctrl = TextEditingController();
    final nameCtrl = TextEditingController(text: 'C4_${_points.length + 1}');

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('COGO: 4th Corner (Distance-Distance)'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'दो ज्ञात कोनों (Points) से चौथे कोने की नापी गई दूरी (Feet में) डालें:',
                  style: TextStyle(fontSize: 12, color: Colors.black87),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<int>(
                  value: idx1,
                  decoration: const InputDecoration(labelText: 'Corner Point A'),
                  items: List.generate(
                      _points.length,
                      (i) => DropdownMenuItem(
                          value: i, child: Text(_points[i].name))),
                  onChanged: (v) => setDlg(() => idx1 = v!),
                ),
                TextField(
                  controller: d1Ctrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                      labelText: 'Distance from Point A (Feet)'),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<int>(
                  value: idx2,
                  decoration: const InputDecoration(labelText: 'Corner Point B'),
                  items: List.generate(
                      _points.length,
                      (i) => DropdownMenuItem(
                          value: i, child: Text(_points[i].name))),
                  onChanged: (v) => setDlg(() => idx2 = v!),
                ),
                TextField(
                  controller: d2Ctrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                      labelText: 'Distance from Point B (Feet)'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: nameCtrl,
                  decoration:
                      const InputDecoration(labelText: 'New 4th Corner Name'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () {
                final r1Ft = double.tryParse(d1Ctrl.text.trim());
                final r2Ft = double.tryParse(d2Ctrl.text.trim());
                if (r1Ft == null || r2Ft == null || idx1 == idx2) return;

                final p1 = _points[idx1];
                final p2 = _points[idx2];
                const ftToM = 0.3048;
                final r1 = r1Ft * ftToM;
                final r2 = r2Ft * ftToM;

                final lat0 = p1.lat * pi / 180.0;
                final mPerDegLat = 111132.92;
                final mPerDegLon = 111412.84 * cos(lat0);

                final x2 = (p2.lon - p1.lon) * mPerDegLon;
                final y2 = (p2.lat - p1.lat) * mPerDegLat;
                final d = sqrt(x2 * x2 + y2 * y2);

                if (d == 0 || d > (r1 + r2) || d < (r1 - r2).abs()) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                        content: Text(
                            'इन दूरियों से कोना नहीं बन रहा — दूरी दोबारा जांचें')),
                  );
                  return;
                }

                final a = (r1 * r1 - r2 * r2 + d * d) / (2 * d);
                final h = sqrt(max(0.0, r1 * r1 - a * a));
                final xm = a * x2 / d;
                final ym = a * y2 / d;

                // Two intersection solutions
                final sol1Lat = p1.lat + (ym + h * x2 / d) / mPerDegLat;
                final sol1Lon = p1.lon + (xm - h * y2 / d) / mPerDegLon;
                final sol2Lat = p1.lat + (ym - h * x2 / d) / mPerDegLat;
                final sol2Lon = p1.lon + (xm + h * y2 / d) / mPerDegLon;

                Navigator.pop(ctx);
                showDialog(
                  context: context,
                  builder: (ctx2) => AlertDialog(
                    title: const Text('Select Correct Side (4th Corner)'),
                    content: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ListTile(
                          title: const Text('Option 1 (Left Side)'),
                          subtitle: Text(
                              '${sol1Lat.toStringAsFixed(8)}, ${sol1Lon.toStringAsFixed(8)}'),
                          onTap: () {
                            setState(() {
                              _points.add(SurveyPoint(nameCtrl.text.trim(),
                                  sol1Lat, sol1Lon, p1.alt, 'COGO', DateTime.now()));
                              _stakePointIndex = _points.length - 1;
                              _tabIndex = 2;
                              _showTopoMap = true;
                            });
                            _persistPoints();
                            Navigator.pop(ctx2);
                          },
                        ),
                        ListTile(
                          title: const Text('Option 2 (Right Side)'),
                          subtitle: Text(
                              '${sol2Lat.toStringAsFixed(8)}, ${sol2Lon.toStringAsFixed(8)}'),
                          onTap: () {
                            setState(() {
                              _points.add(SurveyPoint(nameCtrl.text.trim(),
                                  sol2Lat, sol2Lon, p1.alt, 'COGO', DateTime.now()));
                              _stakePointIndex = _points.length - 1;
                              _tabIndex = 2;
                              _showTopoMap = true;
                            });
                            _persistPoints();
                            Navigator.pop(ctx2);
                          },
                        ),
                      ],
                    ),
                  ),
                );
              },
              child: const Text('Calculate'),
            ),
          ],
        ),
      ),
    );
  }

  void _openPointStakeoutSelector() {
    if (_points.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Stakeout के लिए पहले कोई पॉइंट सेव करें')),
      );
      return;
    }
    showModalBottomSheet(
      context: context,
      builder: (ctx) => ListView.builder(
        itemCount: _points.length,
        itemBuilder: (_, i) {
          final p = _points[i];
          return ListTile(
            leading: const Icon(Icons.flag, color: Colors.red),
            title: Text(p.name),
            subtitle: Text('${p.lat.toStringAsFixed(7)}, ${p.lon.toStringAsFixed(7)}'),
            onTap: () {
              Navigator.pop(ctx);
              setState(() {
                _stakePointIndex = i;
                _tabIndex = 2;
                _showTopoMap = true;
              });
            },
          );
        },
      ),
    );
  }

  Widget _buildGridTile(
      IconData icon, String label, Color color, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          boxShadow: [
            BoxShadow(
                color: Colors.black.withOpacity(0.05),
                blurRadius: 6,
                offset: const Offset(0, 2))
          ],
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: color.withOpacity(0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 32, color: color),
            ),
            const SizedBox(height: 10),
            Text(
              label,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Colors.black87),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDashboardBody(GnssFix f) {
    // If user is inside Topo Survey / Stakeout map mode
    if (_tabIndex == 2 && _showTopoMap) {
      String? stakeBanner;
      if (_stakePointIndex != null &&
          _stakePointIndex! < _points.length &&
          f.lat != null &&
          f.lon != null) {
        final target = _points[_stakePointIndex!];
        final distM = SurveyUnits.haversineMeters(
            f.lat!, f.lon!, target.lat, target.lon);
        final distFt = distM * 3.280839895;
        final dNorthFt = (target.lat - f.lat!) * 111132.92 * 3.280839895;
        final dEastFt = (target.lon - f.lon!) *
            111412.84 *
            cos(f.lat! * pi / 180.0) *
            3.280839895;
        final ns = dNorthFt >= 0
            ? 'North ${dNorthFt.toStringAsFixed(2)} ft'
            : 'South ${dNorthFt.abs().toStringAsFixed(2)} ft';
        final ew = dEastFt >= 0
            ? 'East ${dEastFt.toStringAsFixed(2)} ft'
            : 'West ${dEastFt.abs().toStringAsFixed(2)} ft';
        stakeBanner =
            'Stake [${target.name}]: ${distFt.toStringAsFixed(2)} ft  ($ns, $ew)';
      }

      return Stack(
        children: [
          MapPage(
            fix: f,
            savedPoints: _points.map((p) => LatLng(p.lat, p.lon)).toList(),
            savedNames: _points.map((p) => p.name).toList(),
            onRecordPoint: _savePoint,
            onOpenPointsTab: _openPointsListSheet,
            onAddManualPoint: (name, lat, lon) {
              setState(() => _points.add(SurveyPoint(
                  name, lat, lon, 0, 'Manual', DateTime.now())));
              _persistPoints();
            },
            onMovePoint: (idx, lat, lon) {
              final old = _points[idx];
              setState(() => _points[idx] = SurveyPoint(
                  old.name, lat, lon, old.alt, old.quality, old.t));
              _persistPoints();
            },
            onDeletePoint: (idx) {
              setState(() => _points.removeAt(idx));
              _persistPoints();
            },
          ),
          Positioned(
            top: 10,
            left: 10,
            child: FloatingActionButton.small(
              heroTag: 'back_menu',
              backgroundColor: Colors.white,
              onPressed: () => setState(() {
                _showTopoMap = false;
                _stakePointIndex = null;
              }),
              child: const Icon(Icons.grid_view, color: Colors.indigo),
            ),
          ),
          if (stakeBanner != null)
            Positioned(
              top: 10,
              left: 60,
              right: 10,
              child: Card(
                color: Colors.indigo.shade900.withOpacity(0.9),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          stakeBanner,
                          style: const TextStyle(
                              color: Colors.amberAccent,
                              fontWeight: FontWeight.bold,
                              fontSize: 12),
                        ),
                      ),
                      InkWell(
                        onTap: () => setState(() => _stakePointIndex = null),
                        child: const Icon(Icons.close,
                            color: Colors.white, size: 18),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      );
    }

    // 4-Tab Survey Master Icon Grid
    final List<Widget> tiles;
    if (_tabIndex == 0) {
      // PROJECT
      tiles = [
        _buildGridTile(Icons.folder_special, 'Project Info\n($_projectName)',
            Colors.indigo, _openProjectDialog),
        _buildGridTile(Icons.public, 'Coordinate\n(UTM Zone 45N)', Colors.teal,
            _openProjectDialog),
        _buildGridTile(Icons.list_alt, 'Points List\n(${_points.length} Saved)',
            Colors.pink, _openPointsListSheet),
        _buildGridTile(
            Icons.ios_share, 'Export CSV / DXF', Colors.green, _exportCsv),
      ];
    } else if (_tabIndex == 1) {
      // DEVICE
      tiles = [
        _buildGridTile(Icons.usb, 'Communication\n(USB / Bluetooth)',
            Colors.blue, _openCommunicationPage),
        _buildGridTile(Icons.cell_tower, 'Rover / CORS\n(NTRIP)',
            Colors.deepOrange, _openCorsPage),
        _buildGridTile(Icons.satellite_alt, 'Device Status\n(${f.qualityName})',
            Colors.green, _openDeviceStatusPage),
        _buildGridTile(
            Icons.refresh, 'Refresh Devices', Colors.purple, _loadDevices),
      ];
    } else if (_tabIndex == 2) {
      // SURVEY
      tiles = [
        _buildGridTile(Icons.map, 'Topo Survey\n(HD Satellite Map)',
            Colors.indigo, () => setState(() => _showTopoMap = true)),
        _buildGridTile(Icons.flag, 'Point Stakeout\n(Navigate Corner)',
            Colors.red, _openPointStakeoutSelector),
        _buildGridTile(Icons.straighten, 'Line / Rubber\n(5 Live Feet Lines)',
            Colors.teal, () => setState(() => _showTopoMap = true)),
        _buildGridTile(Icons.square_foot, 'Area रकबा\n(4.366 डिसमिल=1 कट्ठा)',
            Colors.green, () => setState(() => _showTopoMap = true)),
      ];
    } else {
      // TOOLS
      tiles = [
        _buildGridTile(Icons.calculate, 'COGO 4th Corner\n(Intersection)',
            Colors.deepPurple, _openCogo4thCornerDialog),
        _buildGridTile(Icons.architecture, 'Export AutoCAD\n(DXF File)',
            Colors.blueGrey, _exportDxf),
        _buildGridTile(Icons.layers, 'Georeference /\nKML / JPG Map',
            Colors.orange, () => setState(() => _showTopoMap = true)),
        _buildGridTile(Icons.straighten, 'Kattha Unit Info\n(1 कट्ठा=4.366 डिसमिल)',
            Colors.brown, _openProjectDialog),
      ];
    }

    return Column(
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          color: Colors.indigo.shade50,
          child: Row(
            children: [
              const Icon(Icons.folder_open, size: 16, color: Colors.indigo),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '$_projectName  |  $_coordSystem',
                  style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Colors.indigo),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: GridView.count(
            padding: const EdgeInsets.all(16),
            crossAxisCount: 2,
            mainAxisSpacing: 14,
            crossAxisSpacing: 14,
            childAspectRatio: 1.15,
            children: tiles,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final f = _nmea.fix;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: const Color(0xFF1A237E),
        foregroundColor: Colors.white,
        title: Row(
          children: [
            const Text('M.F PLUS',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17)),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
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
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.bold)),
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
              '${f.qualityName}\nH:${f.effectiveHAcc != null ? "${f.effectiveHAcc!.toStringAsFixed(2)}m" : "-"} V:${f.effectiveVAcc != null ? "${f.effectiveVAcc!.toStringAsFixed(2)}m" : "-"}',
              textAlign: TextAlign.right,
              style: const TextStyle(fontSize: 10.5, color: Colors.white),
            ),
          ],
        ),
      ),
      body: _buildDashboardBody(f),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _tabIndex,
        type: BottomNavigationBarType.fixed,
        selectedItemColor: const Color(0xFF1A237E),
        onTap: (i) => setState(() {
          _tabIndex = i;
          if (i != 2) _showTopoMap = false;
        }),
        items: const [
          BottomNavigationBarItem(icon: Icon(Icons.folder), label: 'Project'),
          BottomNavigationBarItem(icon: Icon(Icons.router), label: 'Device'),
          BottomNavigationBarItem(icon: Icon(Icons.explore), label: 'Survey'),
          BottomNavigationBarItem(icon: Icon(Icons.build), label: 'Tools'),
        ],
      ),
    );
  }
}
