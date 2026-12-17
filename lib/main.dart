import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_bluetooth_serial/flutter_bluetooth_serial.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:usb_serial/usb_serial.dart';
import 'dxf.dart';
import 'map_page.dart';
import 'nmea.dart';
import 'ntrip.dart';
import 'units.dart';

void main() => runApp(const MFPlusApp());

class MFPlusApp extends StatelessWidget {
  const MFPlusApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'M.F PLUS',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF10131A),
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF00BFA5),
          brightness: Brightness.dark,
        ),
        cardColor: const Color(0xFF191E29),
      ),
      home: const SplashGate(),
    );
  }
}

class SplashGate extends StatefulWidget {
  const SplashGate({super.key});

  @override
  State<SplashGate> createState() => _SplashGateState();
}

class _SplashGateState extends State<SplashGate>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  String _companyName = 'M.F PLUS';

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 6500),
    )..forward();
    _loadCompany();
    Future.delayed(const Duration(milliseconds: 6500), () {
      if (mounted) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const SurveyHomePage()),
        );
      }
    });
  }

  Future<void> _loadCompany() async {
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
      backgroundColor: const Color(0xFF0B0E14),
      body: Center(
        child: AnimatedBuilder(
          animation: _ctrl,
          builder: (context, _) {
            final t = _ctrl.value;
            final scale = 0.78 + 0.22 * Curves.easeOutBack.transform(min(1.0, t * 2.2));
            final opacity = Curves.easeIn.transform(min(1.0, t * 3.0));
            return Opacity(
              opacity: opacity,
              child: Transform.scale(
                scale: scale,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 112,
                      height: 112,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: const LinearGradient(
                          colors: [Color(0xFF00E5FF), Color(0xFF00BFA5)],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(0xFF00E5FF).withOpacity(0.45),
                            blurRadius: 28,
                            spreadRadius: 4,
                          ),
                        ],
                      ),
                      child: const Icon(
                        Icons.satellite_alt_rounded,
                        size: 58,
                        color: Color(0xFF0B0E14),
                      ),
                    ),
                    const SizedBox(height: 22),
                    Text(
                      _companyName,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 30,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 2.0,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'GNSS RTK LAND SURVEY SYSTEM',
                      style: TextStyle(
                        fontSize: 12,
                        letterSpacing: 1.6,
                        color: Color(0xFF00E5FF),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 28),
                    SizedBox(
                      width: 190,
                      child: LinearProgressIndicator(
                        value: t,
                        minHeight: 4,
                        backgroundColor: Colors.white12,
                        color: const Color(0xFF00E5FF),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class SurveyPointRecord {
  final String name;
  final String code;
  final double lat;
  final double lon;
  final double? alt;
  final double? hAcc;
  final String fixType;
  final String time;

  SurveyPointRecord({
    required this.name,
    required this.code,
    required this.lat,
    required this.lon,
    this.alt,
    this.hAcc,
    required this.fixType,
    required this.time,
  });

  Map<String, dynamic> toJson() => {
        'name': name,
        'code': code,
        'lat': lat,
        'lon': lon,
        'alt': alt,
        'hAcc': hAcc,
        'fixType': fixType,
        'time': time,
      };

  factory SurveyPointRecord.fromJson(Map<String, dynamic> j) =>
      SurveyPointRecord(
        name: j['name'] ?? 'P',
        code: j['code'] ?? 'PT',
        lat: (j['lat'] as num).toDouble(),
        lon: (j['lon'] as num).toDouble(),
        alt: (j['alt'] as num?)?.toDouble(),
        hAcc: (j['hAcc'] as num?)?.toDouble(),
        fixType: j['fixType'] ?? 'Single',
        time: j['time'] ?? '',
      );
}

class SurveyHomePage extends StatefulWidget {
  const SurveyHomePage({super.key});

  @override
  State<SurveyHomePage> createState() => _SurveyHomePageState();
}

class _SurveyHomePageState extends State<SurveyHomePage> {
  final NmeaParser _nmea = NmeaParser();
  final NtripClient _ntrip = NtripClient();
  final FlutterTts _tts = FlutterTts();

  int _tabIndex = 2; // Default: Survey Tab
  bool _isGridLayout = true;
  bool _speechPrompt = true;
  bool _trackRecording = false;
  final List<LatLng> _trackLog = [];

  String _companyName = 'M.F PLUS';
  String _projectName = 'Bihar_Survey_01';

  // GNSS Hardware State (LG290P default 460800)
  UsbPort? _usbPort;
  StreamSubscription<Uint8List>? _usbSub;
  BluetoothConnection? _btConn;
  StreamSubscription<Uint8List>? _btSub;
  String _connMode = 'none'; // none | usb | bt
  String _deviceLabel = 'Disconnected';
  int _baudRate = 460800;
  DateTime? _lastRoverPacketTime;

  // Phone GPS Auto-Fallback (SW Maps Style)
  StreamSubscription<Position>? _phoneGpsSub;
  GnssFix _phoneFix = const GnssFix();
  Timer? _autoSwitchTimer;

  // CORS / NTRIP State
  bool _corsConnected = false;
  DateTime? _lastRtcmTime;
  int _rtcmBytes = 0;
  final _hostCtrl = TextEditingController(text: '103.205.244.106');
  final _portCtrl = TextEditingController(text: '2101');
  final _mountCtrl = TextEditingController(text: 'RTCM32');
  final _userCtrl = TextEditingController();
  final _passCtrl = TextEditingController();

  // Points & Map State
  final List<SurveyPointRecord> _points = [];
  String _mapTool = 'rubber';
  int? _stakeoutIdx;
  LatLng? _cogoStakeTarget;
  String? _cogoStakeLabel;

  @override
  void initState() {
    super.initState();
    _initApp();
  }

  Future<void> _initApp() async {
    await [
      Permission.location,
      Permission.locationWhenInUse,
      Permission.bluetooth,
      Permission.bluetoothConnect,
      Permission.bluetoothScan,
    ].request();

    await _tts.setLanguage('en-IN');
    await _tts.setSpeechRate(0.5);

    await _loadPrefsAndPoints();
    _startPhoneGpsListener();

    _autoSwitchTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  Future<void> _loadPrefsAndPoints() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _companyName = prefs.getString('company_name') ?? 'M.F PLUS';
      _projectName = prefs.getString('project_name') ?? 'Bihar_Survey_01';
      _baudRate = prefs.getInt('baud_rate') ?? 460800;
      _isGridLayout = prefs.getBool('grid_layout') ?? true;
      _speechPrompt = prefs.getBool('speech_prompt') ?? true;
      _hostCtrl.text = prefs.getString('ntrip_host') ?? _hostCtrl.text;
      _portCtrl.text = prefs.getString('ntrip_port') ?? _portCtrl.text;
      _mountCtrl.text = prefs.getString('ntrip_mount') ?? _mountCtrl.text;
      _userCtrl.text = prefs.getString('ntrip_user') ?? '';
      _passCtrl.text = prefs.getString('ntrip_pass') ?? '';

      final rawPts = prefs.getString('saved_points_json');
      if (rawPts != null) {
        final list = jsonDecode(rawPts) as List;
        _points
          ..clear()
          ..addAll(list.map((e) => SurveyPointRecord.fromJson(e)));
      }
    });
  }

  Future<void> _savePrefs() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('company_name', _companyName);
    await prefs.setString('project_name', _projectName);
    await prefs.setInt('baud_rate', _baudRate);
    await prefs.setBool('grid_layout', _isGridLayout);
    await prefs.setBool('speech_prompt', _speechPrompt);
    await prefs.setString('ntrip_host', _hostCtrl.text.trim());
    await prefs.setString('ntrip_port', _portCtrl.text.trim());
    await prefs.setString('ntrip_mount', _mountCtrl.text.trim());
    await prefs.setString('ntrip_user', _userCtrl.text.trim());
    await prefs.setString('ntrip_pass', _passCtrl.text.trim());
  }

  Future<void> _savePoints() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        'saved_points_json', jsonEncode(_points.map((e) => e.toJson()).toList()));
  }

  void _speak(String text) {
    if (_speechPrompt) {
      _tts.speak(text);
    }
  }

  void _startPhoneGpsListener() {
    _phoneGpsSub?.cancel();
    _phoneGpsSub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        distanceFilter: 0,
      ),
    ).listen((pos) {
      _phoneFix = GnssFix(
        lat: pos.latitude,
        lon: pos.longitude,
        alt: pos.altitude,
        hAcc: pos.accuracy,
        quality: 1,
        sats: 12,
      );
      if (_trackRecording && !_isRoverActive) {
        _trackLog.add(LatLng(pos.latitude, pos.longitude));
      }
      if (mounted) setState(() {});
    });
  }

  bool get _isRoverActive {
    if (_connMode == 'none') return false;
    if (_lastRoverPacketTime == null) return false;
    return DateTime.now().difference(_lastRoverPacketTime!).inSeconds <= 3;
  }

  GnssFix get _activeFix {
    if (_isRoverActive && _nmea.currentFix.lat != null) {
      return _nmea.currentFix;
    }
    return _phoneFix;
  }

  Color get _receiverStatusColor {
    if (_connMode == 'none') return Colors.redAccent;
    if (_isRoverActive) {
      final q = _nmea.currentFix.quality;
      if (q == 4) return Colors.greenAccent; // RTK Fixed
      if (q == 5 || q == 2) return Colors.orangeAccent; // Float / DGPS
      return Colors.lightBlueAccent; // Rover Single
    }
    return Colors.lightBlueAccent; // Auto-switched to Phone GPS
  }

  Color get _corsStatusColor {
    if (!_corsConnected) return Colors.redAccent;
    if (_lastRtcmTime != null &&
        DateTime.now().difference(_lastRtcmTime!).inSeconds <= 5) {
      return Colors.greenAccent;
    }
    return Colors.orangeAccent;
  }

  void _onIncomingRoverBytes(Uint8List data) {
    _lastRoverPacketTime = DateTime.now();
    _nmea.feedBytes(data);
    final fix = _nmea.currentFix;
    if (_trackRecording && fix.lat != null && fix.lon != null) {
      _trackLog.add(LatLng(fix.lat!, fix.lon!));
    }
    if (mounted) setState(() {});
  }

  Future<void> _connectUsbRover() async {
    await _disconnectRover();
    final devices = await UsbSerial.listDevices();
    if (devices.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('कोई USB OTG डिवाइस नहीं मिला')),
        );
      }
      return;
    }
    final port = await devices.first.create();
    if (port == null || !(await port.open())) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('USB Port खोलने में विफल')),
        );
      }
      return;
    }
    await port.setDTR(true);
    await port.setRTS(true);
    await port.setPortParameters(
        _baudRate, UsbPort.DATABITS_8, UsbPort.STOPBITS_1, UsbPort.PARITY_NONE);

    _usbPort = port;
    _usbSub = port.inputStream?.listen(_onIncomingRoverBytes);
    setState(() {
      _connMode = 'usb';
      _deviceLabel = 'USB LG290P ($_baudRate)';
    });
    _speak('USB Rover Connected');
  }

  Future<void> _connectBluetoothRover() async {
    final bonded = await FlutterBluetoothSerial.instance.getBondedDevices();
    if (!mounted) return;
    final selected = await showDialog<BluetoothDevice>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Bluetooth Rover चुनें'),
        content: SizedBox(
          width: double.maxFinite,
          child: bonded.isEmpty
              ? const Text('फ़ोन की Bluetooth सेटिंग में पहले डिवाइस पेयर करें')
              : ListView.builder(
                  shrinkWrap: true,
                  itemCount: bonded.length,
                  itemBuilder: (_, i) => ListTile(
                    leading: const Icon(Icons.bluetooth, color: Colors.blue),
                    title: Text(bonded[i].name ?? 'Unknown'),
                    subtitle: Text(bonded[i].address),
                    onTap: () => Navigator.pop(ctx, bonded[i]),
                  ),
                ),
        ),
      ),
    );
    if (selected == null) return;

    await _disconnectRover();
    try {
      final conn = await BluetoothConnection.toAddress(selected.address);
      _btConn = conn;
      _btSub = conn.input?.listen(_onIncomingRoverBytes, onDone: () {
        if (mounted) {
          setState(() {
            _connMode = 'none';
            _deviceLabel = 'Disconnected';
          });
        }
      });
      setState(() {
        _connMode = 'bt';
        _deviceLabel = 'BT: ${selected.name ?? selected.address}';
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
    _usbSub = null;
    _usbPort = null;

    await _btSub?.cancel();
    await _btConn?.close();
    _btSub = null;
    _btConn = null;

    setState(() {
      _connMode = 'none';
      _deviceLabel = 'Disconnected';
    });
  }

  Future<void> _toggleCorsConnection() async {
    if (_corsConnected) {
      _ntrip.disconnect();
      setState(() {
        _corsConnected = false;
        _rtcmBytes = 0;
      });
      _speak('CORS Disconnected');
      return;
    }

    await _savePrefs();
    final port = int.tryParse(_portCtrl.text.trim()) ?? 2101;
    setState(() => _corsConnected = true);

    await _ntrip.connect(
      host: _hostCtrl.text.trim(),
      port: port,
      mountPoint: _mountCtrl.text.trim(),
      username: _userCtrl.text.trim(),
      password: _passCtrl.text.trim(),
      ggaSentence: _nmea.latestGga,
      onRtcmData: (rtcm) {
        _lastRtcmTime = DateTime.now();
        _rtcmBytes += rtcm.length;
        if (_connMode == 'usb' && _usbPort != null) {
          _usbPort!.write(rtcm);
        } else if (_connMode == 'bt' && _btConn != null) {
          _btConn!.output.add(rtcm);
        }
        if (mounted) setState(() {});
      },
      onError: (err) {
        if (mounted) {
          setState(() => _corsConnected = false);
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('CORS Error: $err')));
        }
      },
    );
    _speak('CORS Connected');
  }

  void _showQuickReceiverPopup() {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(Icons.settings_input_antenna,
                    color: _receiverStatusColor),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _isRoverActive
                        ? 'Active: $_deviceLabel'
                        : 'Active: Phone GPS (Auto-Switch)',
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                ),
              ],
            ),
            const Divider(),
            Row(
              children: [
                const Text('LG290P Baud Rate: '),
                const SizedBox(width: 10),
                DropdownButton<int>(
                  value: _baudRate,
                  items: const [9600, 38400, 115200, 230400, 460800, 921600]
                      .map((b) => DropdownMenuItem(value: b, child: Text('$b')))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) {
                      setState(() => _baudRate = v);
                      _savePrefs();
                      Navigator.pop(ctx);
                    }
                  },
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    icon: const Icon(Icons.usb),
                    label: const Text('USB OTG'),
                    style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.teal.shade700),
                    onPressed: () {
                      Navigator.pop(ctx);
                      _connectUsbRover();
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton.icon(
                    icon: const Icon(Icons.bluetooth),
                    label: const Text('Bluetooth'),
                    style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.blue.shade700),
                    onPressed: () {
                      Navigator.pop(ctx);
                      _connectBluetoothRover();
                    },
                  ),
                ),
              ],
            ),
            if (_connMode != 'none') ...[
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.link_off, color: Colors.redAccent),
                  label: const Text('Disconnect Rover (Switch to Phone GPS)',
                      style: TextStyle(color: Colors.redAccent)),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _disconnectRover();
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _showQuickCorsPopup() {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(Icons.cloud_sync, color: _corsStatusColor),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _corsConnected
                        ? 'CORS Connected (${(_rtcmBytes / 1024).toStringAsFixed(1)} KB)'
                        : 'CORS / NTRIP Disconnected',
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
                'Host: ${_hostCtrl.text}:${_portCtrl.text}  |  Mount: ${_mountCtrl.text}',
                style: const TextStyle(color: Colors.white70, fontSize: 12.5)),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    icon: Icon(_corsConnected ? Icons.stop : Icons.play_arrow),
                    label: Text(
                        _corsConnected ? 'Disconnect CORS' : 'Connect CORS'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _corsConnected
                          ? Colors.red.shade700
                          : Colors.green.shade700,
                    ),
                    onPressed: () {
                      Navigator.pop(ctx);
                      _toggleCorsConnection();
                    },
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: () {
                    Navigator.pop(ctx);
                    setState(() => _tabIndex = 1);
                  },
                  child: const Text('Edit CORS'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _recordCurrentPoint() {
    final fix = _activeFix;
    if (fix.lat == null || fix.lon == null) return;
    final defaultName = 'P${_points.length + 1}';
    final nameCtrl = TextEditingController(text: defaultName);
    final codeCtrl = TextEditingController(text: 'CORNER');

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Save Survey Point'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: 'Point Name')),
            TextField(
                controller: codeCtrl,
                decoration: const InputDecoration(labelText: 'Code / Remark')),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () {
              final rec = SurveyPointRecord(
                name: nameCtrl.text.trim().isEmpty
                    ? defaultName
                    : nameCtrl.text.trim(),
                code: codeCtrl.text.trim(),
                lat: fix.lat!,
                lon: fix.lon!,
                alt: fix.alt,
                hAcc: fix.hAcc,
                fixType: _isRoverActive ? _nmea.fixQualityLabel : 'Phone GPS',
                time: DateTime.now().toIso8601String(),
              );
              setState(() => _points.add(rec));
              _savePoints();
              _speak('Point Saved');
              Navigator.pop(ctx);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  Future<void> _exportFile(String ext) async {
    if (_points.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('एक्सपोर्ट करने के लिए कोई पॉइंट सेव नहीं है')),
      );
      return;
    }
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/$_projectName.$ext');

    if (ext == 'csv' || ext == 'txt') {
      final sb = StringBuffer('Name,Code,Northing_45N,Easting_45N,Lat,Lon,Alt,Fix
');
      for (final p in _points) {
        final utm = SurveyUnits.latLonToUtm45N(p.lat, p.lon);
        sb.writeln(
            '${p.name},${p.code},${utm[0].toStringAsFixed(4)},${utm[1].toStringAsFixed(4)},${p.lat.toStringAsFixed(8)},${p.lon.toStringAsFixed(8)},${p.alt?.toStringAsFixed(3) ?? "0"},${p.fixType}');
      }
      await file.writeAsString(sb.toString());
    } else if (ext == 'dxf') {
      final dxfPts = _points.map((p) {
        final utm = SurveyUnits.latLonToUtm45N(p.lat, p.lon);
        return DxfPoint(name: p.name, easting: utm[1], northing: utm[0]);
      }).toList();
      await file.writeAsString(DxfExporter.generateDxf(dxfPts));
    }

    await Share.shareXFiles([XFile(file.path)], text: '$_projectName ($ext)');
  }

  void _openCogoDialog() {
    // 2-Distance Intersection (4th Corner Finder) + UTM 45N Converter
    final p1N = TextEditingController();
    final p1E = TextEditingController();
    final d1Ft = TextEditingController();
    final p2N = TextEditingController();
    final p2E = TextEditingController();
    final d2Ft = TextEditingController();
    String resultText = '';

    if (_points.length >= 2) {
      final u1 = SurveyUnits.latLonToUtm45N(_points[0].lat, _points[0].lon);
      final u2 = SurveyUnits.latLonToUtm45N(_points[1].lat, _points[1].lon);
      p1N.text = u1[0].toStringAsFixed(3);
      p1E.text = u1[1].toStringAsFixed(3);
      p2N.text = u2[0].toStringAsFixed(3);
      p2E.text = u2[1].toStringAsFixed(3);
    }

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('COGO: 2-Distance Intersection (4th Corner)'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'दो ज्ञात कोनों (N, E) और नापी गई दूरी (Feet) से चौथा कोना निकालें:',
                  style: TextStyle(fontSize: 12, color: Colors.white70),
                ),
                TextField(
                    controller: p1N,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Corner 1 Northing (m)')),
                TextField(
                    controller: p1E,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Corner 1 Easting (m)')),
                TextField(
                    controller: d1Ft,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Distance from Corner 1 (Feet)')),
                const Divider(),
                TextField(
                    controller: p2N,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Corner 2 Northing (m)')),
                TextField(
                    controller: p2E,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Corner 2 Easting (m)')),
                TextField(
                    controller: d2Ft,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Distance from Corner 2 (Feet)')),
                const SizedBox(height: 10),
                ElevatedButton(
                  onPressed: () {
                    final y1 = double.tryParse(p1N.text.trim());
                    final x1 = double.tryParse(p1E.text.trim());
                    final r1Ft = double.tryParse(d1Ft.text.trim());
                    final y2 = double.tryParse(p2N.text.trim());
                    final x2 = double.tryParse(p2E.text.trim());
                    final r2Ft = double.tryParse(d2Ft.text.trim());
                    if (y1 == null ||
                        x1 == null ||
                        r1Ft == null ||
                        y2 == null ||
                        x2 == null ||
                        r2Ft == null) {
                      return;
                    }
                    final r1 = r1Ft / 3.280839895;
                    final r2 = r2Ft / 3.280839895;
                    final dx = x2 - x1;
                    final dy = y2 - y1;
                    final d = sqrt(dx * dx + dy * dy);
                    if (d > r1 + r2 || d < (r1 - r2).abs() || d == 0) {
                      setDlg(() => resultText = 'कोई इंटरसेक्शन नहीं बन रहा (दूरी जांचें)');
                      return;
                    }
                    final a = (r1 * r1 - r2 * r2 + d * d) / (2 * d);
                    final h = sqrt(max(0.0, r1 * r1 - a * a));
                    final xm = x1 + a * dx / d;
                    final ym = y1 + a * dy / d;

                    final sol1E = xm + h * dy / d;
                    final sol1N = ym - h * dx / d;
                    final ll1 = SurveyUnits.utm45NToLatLon(sol1N, sol1E);

                    setDlg(() {
                      resultText =
                          '4th Corner (UTM 45N):
N: ${sol1N.toStringAsFixed(3)} m | E: ${sol1E.toStringAsFixed(3)} m';
                    });

                    setState(() {
                      _cogoStakeTarget = LatLng(ll1[0], ll1[1]);
                      _cogoStakeLabel = '4th_Corner';
                    });
                  },
                  child: const Text('Calculate 4th Corner'),
                ),
                if (resultText.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(resultText,
                      style: const TextStyle(
                          color: Colors.lightGreenAccent,
                          fontWeight: FontWeight.bold)),
                  if (_cogoStakeTarget != null)
                    TextButton.icon(
                      icon: const Icon(Icons.flag, color: Colors.orange),
                      label: const Text('Stakeout on Map'),
                      onPressed: () {
                        Navigator.pop(ctx);
                        setState(() {
                          _mapTool = 'stakeout';
                          _tabIndex = 2;
                        });
                      },
                    ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
          ],
        ),
      ),
    );
  }

  Widget _buildMenuTile({
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    if (_isGridLayout) {
      return InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Card(
          elevation: 2,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                CircleAvatar(
                  radius: 22,
                  backgroundColor: color.withOpacity(0.18),
                  child: Icon(icon, color: color, size: 26),
                ),
                const SizedBox(height: 8),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 13),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 10.5, color: Colors.white60),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Card(
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: color.withOpacity(0.18),
          child: Icon(icon, color: color),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right),
        onTap: onTap,
      ),
    );
  }

  Widget _buildTabBody() {
    final fix = _activeFix;
    final accText = SurveyUnits.formatAcc(fix.hAcc);

    if (_tabIndex == 2) {
      return MapPage(
        fix: fix,
        savedPoints: _points.map((e) => LatLng(e.lat, e.lon)).toList(),
        savedNames: _points.map((e) => e.name).toList(),
        initialTool: _mapTool,
        initialStakeoutIndex: _stakeoutIdx,
        customStakeoutTarget: _cogoStakeTarget,
        customStakeoutLabel: _cogoStakeLabel,
        onRecordPoint: _recordCurrentPoint,
        onOpenPointsTab: () => setState(() => _tabIndex = 0),
        onAddManualPoint: (name, lat, lon) {
          setState(() {
            _points.add(SurveyPointRecord(
              name: name,
              code: 'MAP',
              lat: lat,
              lon: lon,
              fixType: 'Manual',
              time: DateTime.now().toIso8601String(),
            ));
          });
          _savePoints();
        },
        onMovePoint: (idx, lat, lon) {
          final old = _points[idx];
          setState(() {
            _points[idx] = SurveyPointRecord(
              name: old.name,
              code: old.code,
              lat: lat,
              lon: lon,
              alt: old.alt,
              hAcc: old.hAcc,
              fixType: old.fixType,
              time: old.time,
            );
          });
          _savePoints();
        },
        onDeletePoint: (idx) {
          setState(() => _points.removeAt(idx));
          _savePoints();
        },
        onSpeak: _speak,
      );
    }

    if (_tabIndex == 0) {
      // PROJECT TAB
      final items = [
        _buildMenuTile(
          icon: Icons.business,
          color: Colors.cyanAccent,
          title: 'Company Name',
          subtitle: _companyName,
          onTap: () {
            final c = TextEditingController(text: _companyName);
            showDialog(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('Company Name (Splash Screen)'),
                content: TextField(controller: c),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Cancel')),
                  ElevatedButton(
                    onPressed: () {
                      setState(() => _companyName = c.text.trim());
                      _savePrefs();
                      Navigator.pop(ctx);
                    },
                    child: const Text('Save'),
                  ),
                ],
              ),
            );
          },
        ),
        _buildMenuTile(
          icon: Icons.folder_open,
          color: Colors.amberAccent,
          title: 'Project Manager',
          subtitle: _projectName,
          onTap: () {
            final c = TextEditingController(text: _projectName);
            showDialog(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('Project Name'),
                content: TextField(controller: c),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Cancel')),
                  ElevatedButton(
                    onPressed: () {
                      setState(() => _projectName = c.text.trim());
                      _savePrefs();
                      Navigator.pop(ctx);
                    },
                    child: const Text('Save'),
                  ),
                ],
              ),
            );
          },
        ),
        _buildMenuTile(
          icon: Icons.location_on,
          color: Colors.pinkAccent,
          title: 'Points Database (${_points.length})',
          subtitle: 'सेव पॉइंट्स देखें, Stakeout व Delete करें',
          onTap: () {
            showModalBottomSheet(
              context: context,
              builder: (ctx) => ListView.builder(
                itemCount: _points.length,
                itemBuilder: (_, i) {
                  final p = _points[i];
                  return ListTile(
                    leading: CircleAvatar(child: Text('${i + 1}')),
                    title: Text('${p.name} (${p.fixType})'),
                    subtitle: Text(
                        '${p.lat.toStringAsFixed(7)}, ${p.lon.toStringAsFixed(7)}'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.flag, color: Colors.orange),
                          onPressed: () {
                            Navigator.pop(ctx);
                            setState(() {
                              _stakeoutIdx = i;
                              _cogoStakeTarget = null;
                              _mapTool = 'stakeout';
                              _tabIndex = 2;
                            });
                          },
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete, color: Colors.red),
                          onPressed: () {
                            setState(() => _points.removeAt(i));
                            _savePoints();
                            Navigator.pop(ctx);
                          },
                        ),
                      ],
                    ),
                  );
                },
              ),
            );
          },
        ),
        _buildMenuTile(
          icon: Icons.table_chart,
          color: Colors.greenAccent,
          title: 'Export CSV / TXT',
          subtitle: 'UTM 45N + Lat/Lon शीट शेयर करें',
          onTap: () => _exportFile('csv'),
        ),
        _buildMenuTile(
          icon: Icons.architecture,
          color: Colors.lightBlueAccent,
          title: 'Export AutoCAD DXF',
          subtitle: 'सीधे AutoCAD ड्राइंग फ़ाइल बनाएं',
          onTap: () => _exportFile('dxf'),
        ),
        _buildMenuTile(
          icon: Icons.public,
          color: Colors.deepOrangeAccent,
          title: 'Coordinate System',
          subtitle: 'WGS84 / UTM Zone 45N (Bihar)',
          onTap: () {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                  content: Text('Active Datum: WGS84 / UTM Zone 45N (87°E)')),
            );
          },
        ),
      ];

      return _isGridLayout
          ? GridView.count(
              padding: const EdgeInsets.all(12),
              crossAxisCount: 2,
              childAspectRatio: 1.15,
              children: items,
            )
          : ListView(padding: const EdgeInsets.all(12), children: items);
    }

    if (_tabIndex == 1) {
      // DEVICE TAB (Rover + CORS Settings)
      return ListView(
        padding: const EdgeInsets.all(14),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('7Semi LG290P GNSS Rover Connection',
                      style:
                          TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                  const SizedBox(height: 6),
                  Text('Status: $_deviceLabel  |  Acc: $accText',
                      style: TextStyle(color: _receiverStatusColor)),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      const Text('Baud Rate: '),
                      const SizedBox(width: 8),
                      DropdownButton<int>(
                        value: _baudRate,
                        items: const [9600, 38400, 115200, 230400, 460800, 921600]
                            .map((b) =>
                                DropdownMenuItem(value: b, child: Text('$b')))
                            .toList(),
                        onChanged: (v) {
                          if (v != null) {
                            setState(() => _baudRate = v);
                            _savePrefs();
                          }
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          icon: const Icon(Icons.usb),
                          label: const Text('Connect USB'),
                          onPressed: _connectUsbRover,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: ElevatedButton.icon(
                          icon: const Icon(Icons.bluetooth),
                          label: const Text('Connect BT'),
                          onPressed: _connectBluetoothRover,
                        ),
                      ),
                    ],
                  ),
                  if (_connMode != 'none')
                    TextButton.icon(
                      icon: const Icon(Icons.link_off, color: Colors.redAccent),
                      label: const Text('Disconnect Rover',
                          style: TextStyle(color: Colors.redAccent)),
                      onPressed: _disconnectRover,
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('CORS / NTRIP Caster Settings',
                      style:
                          TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                  const SizedBox(height: 8),
                  TextField(
                      controller: _hostCtrl,
                      decoration: const InputDecoration(labelText: 'CORS IP / Host')),
                  TextField(
                      controller: _portCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Port (e.g. 2101)')),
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
                      icon: Icon(_corsConnected ? Icons.stop : Icons.cloud_done),
                      label: Text(_corsConnected
                          ? 'Disconnect CORS'
                          : 'Save & Connect CORS'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _corsConnected
                            ? Colors.red.shade700
                            : Colors.green.shade700,
                      ),
                      onPressed: _toggleCorsConnection,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }

    // TOOLS TAB (_tabIndex == 3)
    final toolItems = [
      _buildMenuTile(
        icon: Icons.calculate,
        color: Colors.orangeAccent,
        title: 'COGO (4th Corner)',
        subtitle: '2 ज्ञात कोनों व दूरी से चौथा कोना निकालें',
        onTap: _openCogoDialog,
      ),
      _buildMenuTile(
        icon: Icons.square_foot,
        color: Colors.greenAccent,
        title: 'Area रकबा माप',
        subtitle: '4.366 डिसमिल = 1 कट्ठा, धुर, धुरकी',
        onTap: () => setState(() {
          _mapTool = 'area';
          _tabIndex = 2;
        }),
      ),
      _buildMenuTile(
        icon: Icons.flag,
        color: Colors.deepOrangeAccent,
        title: 'Point Stakeout',
        subtitle: 'Target पॉइंट की लाइव दूरी (Feet) व दिशा',
        onTap: () => setState(() {
          _mapTool = 'stakeout';
          _tabIndex = 2;
        }),
      ),
      _buildMenuTile(
        icon: Icons.layers,
        color: Colors.cyanAccent,
        title: 'Georeference / KML',
        subtitle: 'JPG/PNG नक्शा व KML/GeoJSON लोड करें',
        onTap: () => setState(() => _tabIndex = 2),
      ),
    ];

    return _isGridLayout
        ? GridView.count(
            padding: const EdgeInsets.all(12),
            crossAxisCount: 2,
            childAspectRatio: 1.15,
            children: toolItems,
          )
        : ListView(padding: const EdgeInsets.all(12), children: toolItems);
  }

  @override
  Widget build(BuildContext context) {
    final fix = _activeFix;
    final statusText = _isRoverActive
        ? '${_nmea.fixQualityLabel} | Sats: ${fix.sats}'
        : 'Phone GPS (Auto)';

    return Scaffold(
      appBar: AppBar(
        backgroundColor: const Color(0xFF151922),
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_companyName,
                style:
                    const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
            Text(
              '$statusText  •  Acc: ${SurveyUnits.formatAcc(fix.hAcc)}',
              style: TextStyle(fontSize: 10.5, color: _receiverStatusColor),
            ),
          ],
        ),
        actions: [
          // Top Status Bar Quick Receiver Connect/Disconnect
          IconButton(
            tooltip: 'Rover Connect / Disconnect',
            onPressed: _showQuickReceiverPopup,
            icon: Icon(Icons.settings_input_antenna,
                color: _receiverStatusColor),
          ),
          // Top Status Bar Quick CORS Connect/Disconnect
          IconButton(
            tooltip: 'CORS Connect / Disconnect',
            onPressed: _showQuickCorsPopup,
            icon: Icon(Icons.cloud_sync, color: _corsStatusColor),
          ),
        ],
      ),
      drawer: Drawer(
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            DrawerHeader(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                    colors: [Color(0xFF00BFA5), Color(0xFF0D47A1)]),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  const Icon(Icons.satellite_alt,
                      size: 42, color: Colors.white),
                  const SizedBox(height: 8),
                  Text(_companyName,
                      style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: Colors.white)),
                  Text('Project: $_projectName',
                      style:
                          const TextStyle(fontSize: 12, color: Colors.white70)),
                ],
              ),
            ),
            SwitchListTile(
              secondary: Icon(_isGridLayout ? Icons.grid_view : Icons.list),
              title: const Text('Main Layout (Grid / List)'),
              value: _isGridLayout,
              onChanged: (v) {
                setState(() => _isGridLayout = v);
                _savePrefs();
              },
            ),
            SwitchListTile(
              secondary: const Icon(Icons.record_voice_over),
              title: const Text('Speech Prompt (आवाज़)'),
              value: _speechPrompt,
              onChanged: (v) {
                setState(() => _speechPrompt = v);
                _savePrefs();
              },
            ),
            SwitchListTile(
              secondary: const Icon(Icons.timeline),
              title: Text('Track Record (${_trackLog.length} pts)'),
              value: _trackRecording,
              onChanged: (v) => setState(() => _trackRecording = v),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('About Software'),
              subtitle: const Text('M.F PLUS RTK Survey • UTM 45N (Bihar)'),
              onTap: () {
                Navigator.pop(context);
                showAboutDialog(
                  context: context,
                  applicationName: _companyName,
                  applicationVersion: 'v2.0 SurPad Style',
                  children: const [
                    Text(
                        '7Semi LG290P GNSS RTK Land Survey App with Auto Phone-GPS Switch, COGO, DXF & Bihar Kattha/Dismil Area.'),
                  ],
                );
              },
            ),
          ],
        ),
      ),
      body: _buildTabBody(),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: (i) => setState(() => _tabIndex = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.folder), label: 'Project'),
          NavigationDestination(icon: Icon(Icons.router), label: 'Device'),
          NavigationDestination(icon: Icon(Icons.explore), label: 'Survey'),
          NavigationDestination(icon: Icon(Icons.handyman), label: 'Tools'),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _autoSwitchTimer?.cancel();
    _phoneGpsSub?.cancel();
    _disconnectRover();
    _ntrip.disconnect();
    _tts.stop();
    super.dispose();
  }
}
