import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_classic/flutter_blue_classic.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:usb_serial/usb_serial.dart';

import 'map_page.dart';
import 'nmea.dart';
import 'units.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MfPlusSurveyApp());
}

class MfPlusSurveyApp extends StatelessWidget {
  const MfPlusSurveyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'M.F PLUS',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0E131B),
        primaryColor: const Color(0xFF1976D2),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF2196F3),
          secondary: Color(0xFF00E676),
          surface: Color(0xFF171E29),
        ),
      ),
      home: const SplashScreen(),
    );
  }
}

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;
  late Animation<double> _fade;
  late Animation<double> _scale;
  String _companyName = 'M.F PLUS';

  @override
  void initState() {
    super.initState();
    _loadCompanyName();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    );
    _fade = CurvedAnimation(parent: _ctrl, curve: Curves.easeIn);
    _scale = Tween<double>(begin: 0.85, end: 1.0).animate(
      CurvedAnimation(parent: _ctrl, curve: Curves.easeOutBack),
    );
    _ctrl.forward();

    Timer(const Duration(milliseconds: 6500), () {
      if (mounted) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const SurveyHomePage()),
        );
      }
    });
  }

  Future<void> _loadCompanyName() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString('company_name');
    if (saved != null && saved.trim().isNotEmpty && mounted) {
      setState(() => _companyName = saved.trim());
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0A0F18),
      body: Center(
        child: FadeTransition(
          opacity: _fade,
          child: ScaleTransition(
            scale: _scale,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.cyanAccent, width: 2.5),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.cyanAccent.withOpacity(0.25),
                        blurRadius: 28,
                        spreadRadius: 4,
                      ),
                    ],
                  ),
                  child: const Icon(
                    Icons.satellite_alt,
                    size: 72,
                    color: Colors.cyanAccent,
                  ),
                ),
                const SizedBox(height: 26),
                Text(
                  _companyName,
                  style: const TextStyle(
                    fontSize: 34,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 3.0,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'RTK GNSS LAND SURVEY SYSTEM',
                  style: TextStyle(
                    fontSize: 13,
                    letterSpacing: 2.0,
                    color: Colors.cyanAccent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 36),
                const SizedBox(
                  width: 180,
                  child: LinearProgressIndicator(
                    color: Colors.cyanAccent,
                    backgroundColor: Colors.white12,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class SurveyHomePage extends StatefulWidget {
  const SurveyHomePage({super.key});

  @override
  State<SurveyHomePage> createState() => _SurveyHomePageState();
}

class _SurveyHomePageState extends State<SurveyHomePage> {
  final NmeaParser _nmea = NmeaParser();
  final FlutterBlueClassic _bluetooth = FlutterBlueClassic();

  int _tabIndex = 2;
  bool _gridLayout = true;
  bool _speechEnabled = true;
  bool _trackRecord = false;
  String _companyName = 'M.F PLUS';
  String _projectName = 'Bihar_Survey_Project';

  String _connMode = 'USB';
  int _baudRate = 460800;
  UsbPort? _usbPort;
  StreamSubscription<Uint8List>? _usbSub;
  BluetoothConnection? _btConn;
  StreamSubscription<Uint8List>? _btSub;
  String _btDeviceName = '';
  String _btDeviceAddress = '';

  bool _roverConnected = false;
  bool _usingInternalGps = false;
  DateTime? _lastRoverPacketTime;
  Timer? _watchdogTimer;
  StreamSubscription<Position>? _phoneGpsSub;

  Socket? _ntripSocket;
  bool _ntripConnected = false;
  String _ntripStatus = 'Disconnected';
  final _hostCtrl = TextEditingController(text: '103.205.244.106');
  final _portCtrl = TextEditingController(text: '2101');
  final _mountCtrl = TextEditingController(text: 'RTCM32_GREC');
  final _userCtrl = TextEditingController();
  final _passCtrl = TextEditingController();

  GnssFix _fix = GnssFix();
  final List<LatLng> _savedPoints = [];
  final List<String> _savedNames = [];
  final List<double> _savedAlts = [];
  final List<String> _savedQualities = [];

  String _mapTool = 'rubber';
  int? _stakeIndex;
  LatLng? _cogoStakeTarget;
  String? _cogoStakeLabel;

  String _nmeaBuffer = '';

  @override
  void initState() {
    super.initState();
    _loadAllPrefs();
    _startInternalGpsFallback();
    _startWatchdog();
  }

  void _speak(String text) {
    if (_speechEnabled) {
      SystemSound.play(SystemSoundType.click);
    }
  }

  Future<void> _loadAllPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _companyName = prefs.getString('company_name') ?? 'M.F PLUS';
      _projectName = prefs.getString('project_name') ?? 'Bihar_Survey_Project';
      _gridLayout = prefs.getBool('grid_layout') ?? true;
      _speechEnabled = prefs.getBool('speech_enabled') ?? true;
      _connMode = prefs.getString('conn_mode') ?? 'USB';
      _baudRate = prefs.getInt('baud_rate') ?? 460800;
      _btDeviceName = prefs.getString('bt_name') ?? '';
      _btDeviceAddress = prefs.getString('bt_addr') ?? '';

      _hostCtrl.text = prefs.getString('ntrip_host') ?? '103.205.244.106';
      _portCtrl.text = prefs.getString('ntrip_port') ?? '2101';
      _mountCtrl.text = prefs.getString('ntrip_mount') ?? 'RTCM32_GREC';
      _userCtrl.text = prefs.getString('ntrip_user') ?? '';
      _passCtrl.text = prefs.getString('ntrip_pass') ?? '';

      final ptsJson = prefs.getString('pts_$_projectName') ??
          prefs.getString('saved_points_json');
      if (ptsJson != null) {
        final list = jsonDecode(ptsJson) as List;
        _savedPoints.clear();
        _savedNames.clear();
        _savedAlts.clear();
        _savedQualities.clear();
        for (final item in list) {
          _savedPoints.add(LatLng(
            (item['lat'] as num).toDouble(),
            (item['lon'] as num).toDouble(),
          ));
          _savedNames.add(item['name']?.toString() ?? 'P');
          _savedAlts.add((item['alt'] as num?)?.toDouble() ?? 0.0);
          _savedQualities.add(item['q']?.toString() ?? 'GPS');
        }
      }
    });
  }

  Future<void> _saveSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('company_name', _companyName);
    await prefs.setString('project_name', _projectName);
    await prefs.setBool('grid_layout', _gridLayout);
    await prefs.setBool('speech_enabled', _speechEnabled);
    await prefs.setString('conn_mode', _connMode);
    await prefs.setInt('baud_rate', _baudRate);
    await prefs.setString('bt_name', _btDeviceName);
    await prefs.setString('bt_addr', _btDeviceAddress);
    await prefs.setString('ntrip_host', _hostCtrl.text.trim());
    await prefs.setString('ntrip_port', _portCtrl.text.trim());
    await prefs.setString('ntrip_mount', _mountCtrl.text.trim());
    await prefs.setString('ntrip_user', _userCtrl.text.trim());
    await prefs.setString('ntrip_pass', _passCtrl.text.trim());
  }

  Future<void> _savePointsToPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final data = List.generate(_savedPoints.length, (i) {
      return {
        'name': _savedNames[i],
        'lat': _savedPoints[i].latitude,
        'lon': _savedPoints[i].longitude,
        'alt': i < _savedAlts.length ? _savedAlts[i] : 0.0,
        'q': i < _savedQualities.length ? _savedQualities[i] : 'GPS',
      };
    });
    await prefs.setString('pts_$_projectName', jsonEncode(data));
  }

  void _startWatchdog() {
    _watchdogTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_roverConnected && _lastRoverPacketTime != null) {
        final diff = DateTime.now().difference(_lastRoverPacketTime!).inSeconds;
        if (diff >= 3 && !_usingInternalGps) {
          setState(() => _usingInternalGps = true);
          _speak('Rover signal lost');
        }
      }
    });
  }

  Future<void> _startInternalGpsFallback() async {
    LocationPermission perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.deniedForever ||
        perm == LocationPermission.denied) {
      return;
    }

    _phoneGpsSub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        distanceFilter: 0,
      ),
    ).listen((pos) {
      if (!_roverConnected || _usingInternalGps) {
        setState(() {
          _usingInternalGps = true;
          _fix = GnssFix(
            lat: pos.latitude,
            lon: pos.longitude,
            alt: pos.altitude,
            fixQuality: 1,
            sats: 12,
            hdop: 1.0,
            hAcc: pos.accuracy,
            vAcc: pos.altitudeAccuracy > 0
                ? pos.altitudeAccuracy
                : pos.accuracy * 1.5,
          );
        });
      }
    });
  }

  void _onIncomingSerialBytes(Uint8List bytes) {
    _lastRoverPacketTime = DateTime.now();
    if (_usingInternalGps) {
      _usingInternalGps = false;
    }
    final chunk = ascii.decode(bytes, allowInvalid: true);
    _nmeaBuffer += chunk;
    while (_nmeaBuffer.contains('\n')) {
      final idx = _nmeaBuffer.indexOf('\n');
      final line = _nmeaBuffer.substring(0, idx).trim();
      _nmeaBuffer = _nmeaBuffer.substring(idx + 1);
      if (line.startsWith('\$')) {
        final updated = _nmea.parseLine(line);
        if (updated != null && mounted) {
          setState(() {
            _fix = updated;
          });
          if (_ntripConnected &&
              _ntripSocket != null &&
              line.contains('GGA')) {
            try {
              _ntripSocket!.write('$line\r\n');
            } catch (_) {}
          }
        }
      }
    }
  }

  Future<void> _toggleRoverConnection() async {
    if (_roverConnected) {
      await _disconnectRover();
    } else {
      if (_connMode == 'USB') {
        await _connectUsb();
      } else {
        await _connectBluetooth();
      }
    }
  }

  Future<void> _connectUsb() async {
    final devices = await UsbSerial.listDevices();
    if (devices.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('कोई USB OTG Rover नहीं मिला')),
        );
      }
      return;
    }
    final port = await devices.first.create();
    if (port == null) return;
    final opened = await port.open();
    if (!opened) return;

    await port.setDTR(true);
    await port.setRTS(true);
    await port.setPortParameters(
      _baudRate,
      UsbPort.DATABITS_8,
      UsbPort.STOPBITS_1,
      UsbPort.PARITY_NONE,
    );

    _usbSub?.cancel();
    _usbSub = port.inputStream?.listen(_onIncomingSerialBytes, onDone: () {
      _disconnectRover();
    });

    setState(() {
      _usbPort = port;
      _roverConnected = true;
      _usingInternalGps = false;
      _lastRoverPacketTime = DateTime.now();
    });
    _speak('USB Rover Connected');
  }

  Future<void> _connectBluetooth() async {
    if (_btDeviceAddress.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('पहले Device टैब से Bluetooth डिवाइस चुनें')),
        );
      }
      return;
    }
    try {
      final conn = await _bluetooth.connect(_btDeviceAddress);
      if (conn == null) return;
      _btSub?.cancel();
      _btSub = conn.input?.listen(_onIncomingSerialBytes, onDone: () {
        _disconnectRover();
      });
      setState(() {
        _btConn = conn;
        _roverConnected = true;
        _usingInternalGps = false;
        _lastRoverPacketTime = DateTime.now();
      });
      _speak('Bluetooth Rover Connected');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('BT Error: $e')));
      }
    }
  }

  Future<void> _disconnectRover() async {
    await _usbSub?.cancel();
    await _usbPort?.close();
    await _btSub?.cancel();
    _btConn?.dispose();
    setState(() {
      _usbPort = null;
      _btConn = null;
      _roverConnected = false;
      _usingInternalGps = true;
    });
    _speak('Rover Disconnected');
  }

  Future<void> _toggleNtrip() async {
    if (_ntripConnected) {
      _ntripSocket?.destroy();
      setState(() {
        _ntripSocket = null;
        _ntripConnected = false;
        _ntripStatus = 'Disconnected';
      });
      _speak('CORS Disconnected');
      return;
    }

    final host = _hostCtrl.text.trim();
    final port = int.tryParse(_portCtrl.text.trim()) ?? 2101;
    final mount = _mountCtrl.text.trim();
    final user = _userCtrl.text.trim();
    final pass = _passCtrl.text.trim();

    if (host.isEmpty || mount.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('CORS IP और Mountpoint भरें')),
      );
      return;
    }

    await _saveSettings();
    setState(() => _ntripStatus = 'Connecting...');

    try {
      final socket =
          await Socket.connect(host, port, timeout: const Duration(seconds: 8));
      final auth = base64Encode(utf8.encode('$user:$pass'));
      final req = 'GET /$mount HTTP/1.0\r\n'
          'User-Agent: NTRIP MF_PLUS/1.0\r\n'
          'Authorization: Basic $auth\r\n\r\n';
      socket.write(req);

      socket.listen(
        (Uint8List rtcmData) {
          if (!_ntripConnected) {
            final headerCheck = ascii.decode(rtcmData, allowInvalid: true);
            if (headerCheck.contains('200 OK') ||
                headerCheck.contains('ICY 200')) {
              setState(() {
                _ntripConnected = true;
                _ntripStatus = 'RTCM Streaming';
              });
              _speak('CORS Connected');
            }
          }
          if (_roverConnected && _usbPort != null) {
            _usbPort!.write(rtcmData);
          } else if (_roverConnected && _btConn != null) {
            _btConn!.output.add(rtcmData);
          }
        },
        onDone: () {
          if (mounted) {
            setState(() {
              _ntripConnected = false;
              _ntripStatus = 'Disconnected';
            });
          }
        },
        onError: (e) {
          if (mounted) {
            setState(() {
              _ntripConnected = false;
              _ntripStatus = 'Error';
            });
          }
        },
      );

      setState(() => _ntripSocket = socket);
    } catch (e) {
      setState(() => _ntripStatus = 'Failed');
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('CORS Error: $e')));
      }
    }
  }

  String _qualityText(int q) {
    switch (q) {
      case 4:
        return 'RTK FIXED';
      case 5:
        return 'RTK FLOAT';
      case 2:
        return 'DGPS';
      case 1:
        return _roverConnected && !_usingInternalGps ? 'SINGLE' : 'GPS';
      default:
        return 'NO FIX';
    }
  }

  Color _qualityColor(int q) {
    switch (q) {
      case 4:
        return Colors.greenAccent;
      case 5:
        return Colors.orangeAccent;
      case 2:
        return Colors.cyanAccent;
      case 1:
        return Colors.lightBlueAccent;
      default:
        return Colors.redAccent;
    }
  }

  String _fmtAcc(double acc) {
    if (acc >= 90.0) return '--';
    if (acc < 1.0) return '${acc.toStringAsFixed(3)}m';
    return '${acc.toStringAsFixed(2)}m';
  }

  void _createSurvey() {
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Create Survey'),
        content: TextField(controller: ctrl, autofocus: true,
            decoration: const InputDecoration(labelText: 'Survey name')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () async {
              final name = ctrl.text.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
              if (name.isEmpty) return;
              Navigator.pop(ctx);
              await _openSurvey(name);
              if (mounted) setState(() => _tabIndex = 2);
            },
            child: const Text('Start'),
          ),
        ],
      ),
    );
  }

  // Har survey ke points alag save hote hain
  Future<void> _openSurvey(String name) async {
    await _savePointsToPrefs();
    final prefs = await SharedPreferences.getInstance();
    final list = jsonDecode(prefs.getString('pts_$name') ?? '[]') as List;
    setState(() {
      _projectName = name;
      _stakeIndex = null;
      _savedPoints.clear();
      _savedNames.clear();
      _savedAlts.clear();
      _savedQualities.clear();
      for (final p in list) {
        _savedPoints.add(LatLng((p['lat'] as num).toDouble(), (p['lon'] as num).toDouble()));
        _savedNames.add(p['name'].toString());
        _savedAlts.add((p['alt'] as num).toDouble());
        _savedQualities.add(p['q'].toString());
      }
    });
    await _savePointsToPrefs();
    await _saveSettings();
  }

  Future<void> _recordCurrentPoint() async {
    if (_fix.lat == null || _fix.lon == null) return;
    if (_fix.fixQuality != 4) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('RTK FIXED nahi hai'),
          content: Text('Abhi: ${_qualityText(_fix.fixQuality)}, accuracy ${_fmtAcc(_fix.hAcc)}. Phir bhi save karein?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Nahi')),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    final name = 'P${_savedPoints.length + 1}';
    setState(() {
      _savedPoints.add(LatLng(_fix.lat!, _fix.lon!));
      _savedNames.add(name);
      _savedAlts.add(_fix.alt ?? 0.0);
      _savedQualities.add(_qualityText(_fix.fixQuality));
    });
    _savePointsToPrefs();
    _speak('Point Saved');
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 1),
        content: Text('$name Saved (${_qualityText(_fix.fixQuality)})'),
      ),
    );
  }

  void _addManualPoint(String name, double lat, double lon) {
    setState(() {
      _savedPoints.add(LatLng(lat, lon));
      _savedNames.add(name);
      _savedAlts.add(0.0);
      _savedQualities.add('MANUAL');
    });
    _savePointsToPrefs();
    _speak('Point Added');
  }

  void _movePoint(int idx, double lat, double lon) {
    if (idx < 0 || idx >= _savedPoints.length) return;
    setState(() {
      _savedPoints[idx] = LatLng(lat, lon);
    });
    _savePointsToPrefs();
  }

  void _deletePoint(int idx) {
    if (idx < 0 || idx >= _savedPoints.length) return;
    setState(() {
      _savedPoints.removeAt(idx);
      if (idx < _savedNames.length) _savedNames.removeAt(idx);
      if (idx < _savedAlts.length) _savedAlts.removeAt(idx);
      if (idx < _savedQualities.length) _savedQualities.removeAt(idx);
    });
    _savePointsToPrefs();
  }

  Future<void> _exportCsv() async {
    if (_savedPoints.isEmpty) return;
    final sb = StringBuffer(
        'Name,Latitude,Longitude,Northing_45N,Easting_45N,Elevation,Status\n');
    for (int i = 0; i < _savedPoints.length; i++) {
      final p = _savedPoints[i];
      final utm = SurveyUnits.latLonToUtm45N(p.latitude, p.longitude);
      sb.writeln(
          '${_savedNames[i]},${p.latitude.toStringAsFixed(8)},${p.longitude.toStringAsFixed(8)},${utm[0].toStringAsFixed(3)},${utm[1].toStringAsFixed(3)},${_savedAlts[i].toStringAsFixed(2)},${_savedQualities[i]}');
    }
    final dir = await getExternalStorageDirectory() ??
        await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/${_projectName}_points.csv');
    await file.writeAsString(sb.toString());
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('CSV Exported: ${file.path}')));
    }
  }

  Future<void> _exportDxf() async {
    if (_savedPoints.isEmpty) return;
    final sb = StringBuffer();
    sb.writeln('0\nSECTION\n2\nENTITIES');
    for (int i = 0; i < _savedPoints.length; i++) {
      final p = _savedPoints[i];
      final utm = SurveyUnits.latLonToUtm45N(p.latitude, p.longitude);
      sb.writeln(
          '0\nPOINT\n8\nSURVEY_POINTS\n10\n${utm[1].toStringAsFixed(4)}\n20\n${utm[0].toStringAsFixed(4)}\n30\n${_savedAlts[i].toStringAsFixed(3)}');
      sb.writeln(
          '0\nTEXT\n8\nPOINT_LABELS\n10\n${(utm[1] + 0.3).toStringAsFixed(4)}\n20\n${(utm[0] + 0.3).toStringAsFixed(4)}\n40\n0.5\n1\n${_savedNames[i]}');
    }
    sb.writeln('0\nENDSEC\n0\nEOF');
    final dir = await getExternalStorageDirectory() ??
        await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/${_projectName}_autocad.dxf');
    await file.writeAsString(sb.toString());
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('AutoCAD DXF Exported: ${file.path}')));
    }
  }

  void _openPointsDatabase() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.7,
          builder: (_, scrollCtrl) => Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    Text('Points Database (${_savedPoints.length})',
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.bold)),
                    const Spacer(),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView.builder(
                  controller: scrollCtrl,
                  itemCount: _savedPoints.length,
                  itemBuilder: (_, i) {
                    final p = _savedPoints[i];
                    final utm =
                        SurveyUnits.latLonToUtm45N(p.latitude, p.longitude);
                    return ListTile(
                      leading: CircleAvatar(
                        backgroundColor: Colors.blueAccent,
                        child: Text('${i + 1}',
                            style: const TextStyle(fontSize: 12)),
                      ),
                      title: Text('${_savedNames[i]}  (${_savedQualities[i]})'),
                      subtitle: Text(
                          'N: ${utm[0].toStringAsFixed(3)}  E: ${utm[1].toStringAsFixed(3)}\nLat: ${p.latitude.toStringAsFixed(7)}, Lon: ${p.longitude.toStringAsFixed(7)}'),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.flag, color: Colors.orange),
                            tooltip: 'Stakeout',
                            onPressed: () {
                              Navigator.pop(ctx);
                              setState(() {
                                _mapTool = 'stakeout';
                                _stakeIndex = i;
                                _cogoStakeTarget = null;
                                _tabIndex = 2;
                              });
                            },
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete, color: Colors.red),
                            onPressed: () {
                              _deletePoint(i);
                              setModal(() {});
                            },
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openCogo4thCornerDialog() {
    if (_savedPoints.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('पहले कम से कम 2 कोने (P1 और P2) रिकॉर्ड करें')),
      );
      return;
    }
    int idxA = 0;
    int idxB = 1;
    final sideDistCtrl = TextEditingController(text: '50');
    bool turnRight = true;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('COGO: 4th Corner (90° Offset)'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<int>(
                  value: idxA,
                  decoration: const InputDecoration(labelText: 'Base Corner A'),
                  items: List.generate(
                      _savedPoints.length,
                      (i) => DropdownMenuItem(
                          value: i, child: Text(_savedNames[i]))),
                  onChanged: (v) => setDlg(() => idxA = v ?? 0),
                ),
                DropdownButtonFormField<int>(
                  value: idxB,
                  decoration: const InputDecoration(labelText: 'Base Corner B'),
                  items: List.generate(
                      _savedPoints.length,
                      (i) => DropdownMenuItem(
                          value: i, child: Text(_savedNames[i]))),
                  onChanged: (v) => setDlg(() => idxB = v ?? 1),
                ),
                TextField(
                  controller: sideDistCtrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration:
                      const InputDecoration(labelText: 'Side Length (Feet)'),
                ),
                SwitchListTile(
                  title:
                      Text(turnRight ? 'Turn Right (+90°)' : 'Turn Left (-90°)'),
                  value: turnRight,
                  onChanged: (v) => setDlg(() => turnRight = v),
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
                final ft = double.tryParse(sideDistCtrl.text.trim()) ?? 0;
                if (ft <= 0 || idxA == idxB) return;
                final pA = _savedPoints[idxA];
                final pB = _savedPoints[idxB];
                final distM = ft / 3.280839895;

                final dLat = pB.latitude - pA.latitude;
                final dLon = (pB.longitude - pA.longitude) *
                    cos(pA.latitude * pi / 180.0);
                final bearing = atan2(dLon, dLat);
                final turnAngle =
                    bearing + (turnRight ? (pi / 2.0) : (-pi / 2.0));

                final newLat =
                    pB.latitude + (distM * cos(turnAngle)) / 111132.0;
                final newLon = pB.longitude +
                    (distM * sin(turnAngle)) /
                        (111320.0 * cos(pB.latitude * pi / 180.0));

                final target = LatLng(newLat, newLon);
                setState(() {
                  _cogoStakeTarget = target;
                  _cogoStakeLabel = 'COGO_PT';
                  _mapTool = 'stakeout';
                  _tabIndex = 2;
                });
                Navigator.pop(ctx);
                _speak('COGO point ready');
              },
              child: const Text('Stakeout on Map'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMenuTile(IconData icon, Color color, String title,
      String subtitle, VoidCallback onTap) {
    if (_gridLayout) {
      return InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: const Color(0xFF1A2230),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.white10),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: color, size: 32),
              const SizedBox(height: 8),
              Text(title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 12.5)),
              const SizedBox(height: 2),
              Text(subtitle,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 10, color: Colors.white60)),
            ],
          ),
        ),
      );
    }
    return Card(
      color: const Color(0xFF1A2230),
      child: ListTile(
        leading: Icon(icon, color: color, size: 28),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
        subtitle: Text(subtitle, style: const TextStyle(fontSize: 12)),
        trailing: const Icon(Icons.chevron_right),
        onTap: onTap,
      ),
    );
  }

  Widget _buildProjectTab() {
    final items = [
      _buildMenuTile(Icons.add_location_alt, Colors.cyanAccent, 'Create Survey',
          'New survey', _createSurvey),
      _buildMenuTile(Icons.folder_special, Colors.amberAccent,
          'Project Manager', _projectName, () {
        final ctrl = TextEditingController(text: _projectName);
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Project Name'),
            content: TextField(controller: ctrl),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Cancel')),
              ElevatedButton(
                onPressed: () {
                  if (ctrl.text.trim().isNotEmpty) {
                    _openSurvey(ctrl.text.trim());
                  }
                  Navigator.pop(ctx);
                },
                child: const Text('Save'),
              ),
            ],
          ),
        );
      }),
      _buildMenuTile(Icons.list_alt, Colors.pinkAccent, 'Points Database',
          '${_savedPoints.length} Points Saved', _openPointsDatabase),
      _buildMenuTile(Icons.table_chart, Colors.greenAccent, 'Export CSV / TXT',
          'Excel & Coordinates', _exportCsv),
      _buildMenuTile(Icons.architecture, Colors.orangeAccent,
          'Export AutoCAD DXF', 'UTM 45N CAD Drawing', _exportDxf),
      ];

    return Padding(
      padding: const EdgeInsets.all(12),
      child: _gridLayout
          ? GridView.count(
              crossAxisCount: 3,
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
              children: items,
            )
          : ListView(children: items),
    );
  }

  Widget _buildDeviceTab() {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Card(
          color: const Color(0xFF1A2230),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('GNSS Receiver (7Semi LG290P)',
                    style:
                        TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                const SizedBox(height: 10),
                Row(
                  children: [
                    ChoiceChip(
                      label: const Text('USB OTG'),
                      selected: _connMode == 'USB',
                      onSelected: (_) {
                        setState(() => _connMode = 'USB');
                        _saveSettings();
                      },
                    ),
                    const SizedBox(width: 10),
                    ChoiceChip(
                      label: const Text('Bluetooth'),
                      selected: _connMode == 'BT',
                      onSelected: (_) {
                        setState(() => _connMode = 'BT');
                        _saveSettings();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (_connMode == 'USB')
                  DropdownButtonFormField<int>(
                    value: _baudRate,
                    decoration: const InputDecoration(labelText: 'Baud Rate'),
                    items: const [4800, 9600, 19200, 38400, 57600, 115200, 230400, 460800, 921600]
                        .map((b) =>
                            DropdownMenuItem(value: b, child: Text('$b bps')))
                        .toList(),
                    onChanged: (v) {
                      if (v != null) {
                        setState(() => _baudRate = v);
                        _saveSettings();
                      }
                    },
                  )
                else
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(_btDeviceName.isEmpty
                        ? 'No Bluetooth Device Selected'
                        : '$_btDeviceName ($_btDeviceAddress)'),
                    trailing: ElevatedButton(
                      onPressed: () async {
                        final bonded = await _bluetooth.bondedDevices ?? [];
                        if (!mounted) return;
                        showModalBottomSheet(
                          context: context,
                          builder: (ctx) => ListView(
                            children: bonded
                                .map((d) => ListTile(
                                      title: Text(d.name ?? 'Unknown'),
                                      subtitle: Text(d.address),
                                      onTap: () {
                                        setState(() {
                                          _btDeviceName = d.name ?? 'BT GNSS';
                                          _btDeviceAddress = d.address;
                                        });
                                        _saveSettings();
                                        Navigator.pop(ctx);
                                      },
                                    ))
                                .toList(),
                          ),
                        );
                      },
                      child: const Text('Select BT'),
                    ),
                  ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _roverConnected
                          ? const Color(0xFFD50000)
                          : const Color(0xFF00FF66),
                      foregroundColor: _roverConnected ? Colors.white : Colors.black,
                      minimumSize: const Size.fromHeight(52),
                      textStyle: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                    ),
                    onPressed: _toggleRoverConnection,
                    icon: Icon(_roverConnected ? Icons.link_off : Icons.link),
                    label: Text(_roverConnected
                        ? 'Disconnect Rover'
                        : 'Connect Rover'),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        Card(
          color: const Color(0xFF1A2230),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Text('CORS / NTRIP Caster',
                        style: TextStyle(
                            fontSize: 15, fontWeight: FontWeight.bold)),
                    const Spacer(),
                    Text(_ntripStatus,
                        style: TextStyle(
                            color: _ntripConnected
                                ? Colors.greenAccent
                                : Colors.orangeAccent,
                            fontSize: 12)),
                  ],
                ),
                TextField(
                    controller: _hostCtrl,
                    decoration:
                        const InputDecoration(labelText: 'CORS IP / Host')),
                TextField(
                    controller: _portCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Port')),
                TextField(
                    controller: _mountCtrl,
                    decoration: const InputDecoration(labelText: 'Mountpoint')),
                TextField(
                    controller: _userCtrl,
                    decoration: const InputDecoration(labelText: 'Username')),
                TextField(
                    controller: _passCtrl,
                    obscureText: true,
                    decoration: const InputDecoration(labelText: 'Password')),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _ntripConnected
                          ? const Color(0xFFD50000)
                          : const Color(0xFFFFEA00),
                      foregroundColor: _ntripConnected ? Colors.white : Colors.black,
                      minimumSize: const Size.fromHeight(52),
                      textStyle: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                    ),
                    onPressed: _toggleNtrip,
                    icon: Icon(
                        _ntripConnected ? Icons.portable_wifi_off : Icons.cell_tower),
                    label: Text(_ntripConnected
                        ? 'Disconnect CORS'
                        : 'Start NTRIP / CORS'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildToolsTab() {
    final items = [
      _buildMenuTile(Icons.crop_square, Colors.amberAccent,
          'COGO (4th Corner)', '90° Offset Stakeout', _openCogo4thCornerDialog),
      _buildMenuTile(Icons.flag, Colors.orangeAccent, 'Point Stakeout',
          'Navigate to Point', () {
        setState(() {
          _mapTool = 'stakeout';
          _tabIndex = 2;
        });
      }),
      _buildMenuTile(Icons.square_foot, Colors.greenAccent, 'Area रकबा',
          '4.366 डिसमिल = 1 कट्ठा', () {
        setState(() {
          _mapTool = 'area';
          _tabIndex = 2;
        });
      }),
      _buildMenuTile(Icons.straighten, Colors.cyanAccent, 'Rubber-Band Line',
          '5 Live Lines (Feet)', () {
        setState(() {
          _mapTool = 'rubber';
          _tabIndex = 2;
        });
      }),
    ];

    return Padding(
      padding: const EdgeInsets.all(12),
      child: _gridLayout
          ? GridView.count(
              crossAxisCount: 3,
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
              children: items,
            )
          : ListView(children: items),
    );
  }

  @override
  void dispose() {
    _watchdogTimer?.cancel();
    _phoneGpsSub?.cancel();
    _usbSub?.cancel();
    _usbPort?.close();
    _btSub?.cancel();
    _btConn?.dispose();
    _ntripSocket?.destroy();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qText = _qualityText(_fix.fixQuality);
    final qColor = _qualityColor(_fix.fixQuality);

    return Scaffold(
      drawer: Drawer(
        backgroundColor: const Color(0xFF131923),
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            DrawerHeader(
              decoration: const BoxDecoration(color: Color(0xFF1A2536)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  const Icon(Icons.satellite_alt,
                      color: Colors.cyanAccent, size: 38),
                  const SizedBox(height: 10),
                  Text(_companyName,
                      style: const TextStyle(
                          fontSize: 20, fontWeight: FontWeight.bold)),
                  Text(_projectName,
                      style:
                          const TextStyle(fontSize: 12, color: Colors.white70)),
                ],
              ),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.grid_view, color: Colors.cyanAccent),
              title: const Text('Grid Layout (List / Grid)'),
              value: _gridLayout,
              onChanged: (v) {
                setState(() => _gridLayout = v);
                _saveSettings();
              },
            ),
            SwitchListTile(
              secondary:
                  const Icon(Icons.record_voice_over, color: Colors.amberAccent),
              title: const Text('Speech Prompt (आवाज़)'),
              value: _speechEnabled,
              onChanged: (v) {
                setState(() => _speechEnabled = v);
                _saveSettings();
              },
            ),
            SwitchListTile(
              secondary: const Icon(Icons.timeline, color: Colors.greenAccent),
              title: const Text('Track Record'),
              value: _trackRecord,
              onChanged: (v) => setState(() => _trackRecord = v),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.info_outline, color: Colors.white70),
              title: const Text('About Software'),
              subtitle: const Text('M.F PLUS RTK Survey v2.0 (Bihar UTM 45N)'),
              onTap: () => Navigator.pop(context),
            ),
          ],
        ),
      ),
      appBar: AppBar(
        backgroundColor: const Color(0xFF151C28),
        titleSpacing: 0,
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: qColor.withOpacity(0.18),
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: qColor, width: 1.1),
              ),
              child: Text(
                qText,
                style: TextStyle(
                    color: qColor, fontWeight: FontWeight.bold, fontSize: 10.5),
              ),
            ),
            const SizedBox(width: 5),
            const Icon(Icons.satellite_alt, size: 15, color: Colors.white),
            const SizedBox(width: 2),
            Text(
              '${_fix.sats}',
              style: const TextStyle(fontSize: 10.5, color: Colors.white70),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black26,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  'H:${_fmtAcc(_fix.hAcc)} V:${_fmtAcc(_fix.vAcc)}',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.cyanAccent,
                  ),
                ),
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            tooltip: _roverConnected ? 'Disconnect Rover' : 'Connect Rover',
            icon: Icon(
              Icons.settings_input_antenna,
              size: 25,
              color: _roverConnected ? Colors.greenAccent : Colors.redAccent,
            ),
            onPressed: _toggleRoverConnection,
          ),
          IconButton(
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            tooltip: _ntripConnected ? 'Disconnect CORS' : 'Connect CORS',
            icon: Icon(
              Icons.cell_tower,
              size: 25,
              color: _ntripConnected ? Colors.greenAccent : Colors.orangeAccent,
            ),
            onPressed: _toggleNtrip,
          ),
        ],
      ),
      body: IndexedStack(
        index: _tabIndex,
        children: [
          _buildProjectTab(),
          _buildDeviceTab(),
          MapPage(
            fix: _fix,
            savedPoints: _savedPoints,
            savedNames: _savedNames,
            initialTool: _mapTool,
            initialStakeoutIndex: _stakeIndex,
            customStakeoutTarget: _cogoStakeTarget,
            customStakeoutLabel: _cogoStakeLabel,
            onRecordPoint: _recordCurrentPoint,
            onOpenPointsTab: _openPointsDatabase,
            onAddManualPoint: _addManualPoint,
            onMovePoint: _movePoint,
            onDeletePoint: _deletePoint,
            onSpeak: _speak,
          ),
          _buildToolsTab(),
        ],
      ),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _tabIndex,
        onTap: (i) => setState(() => _tabIndex = i),
        type: BottomNavigationBarType.fixed,
        backgroundColor: const Color(0xFF151C28),
        selectedItemColor: Colors.cyanAccent,
        unselectedItemColor: Colors.white60,
        items: const [
          BottomNavigationBarItem(icon: Icon(Icons.folder), label: 'Project'),
          BottomNavigationBarItem(
              icon: Icon(Icons.settings_input_antenna), label: 'Device'),
          BottomNavigationBarItem(icon: Icon(Icons.map), label: 'Survey'),
          BottomNavigationBarItem(icon: Icon(Icons.handyman), label: 'Tools'),
        ],
      ),
    );
  }
}
