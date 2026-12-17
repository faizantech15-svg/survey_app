import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_classic/flutter_blue_classic.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';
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
    _scale = Tween<double>(
      begin: 0.85,
      end: 1.0,
    ).animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOutBack));
    _ctrl.forward();

    Timer(const Duration(milliseconds: 3500), () {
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
  final FlutterTts _tts = FlutterTts();

  int _tabIndex = 2;
  bool _gridLayout = true;
  bool _speechEnabled = true;
  bool _ttsReady = false;
  String _activeVoiceName = 'Auto Female (en-IN / en-US)';
  String _lastSpokenText = '';
  DateTime _lastSpokenAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _lastFixQuality = 0;

  bool _trackRecord = false;
  String _companyName = 'M.F PLUS';
  String _projectName = 'Bihar_Survey_Project';
  bool _projectLocked = false;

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

  final LayerManager _layers = LayerManager();
  int _toolNonce = 0;
  final List<LatLng> _track = [];
  DateTime _lastGgaSent = DateTime.fromMillisecondsSinceEpoch(0);
  final BytesBuilder _ntripHeader = BytesBuilder();
  bool _ntripHeaderDone = false;
  bool _ntripWanted = false;
  Timer? _ntripRetry;

  // Background service (Foreground Service + WakeLock, native Kotlin)
  static const MethodChannel _bgChannel = MethodChannel(
    'mfplus/background_service',
  );
  bool _bgServiceOn = false;
  bool _bgSyncing = false;
  bool _bgSyncAgain = false;
  bool _bgNotifAsked = false;
  bool _bgWarned = false;
  String _bgLastText = '';

  @override
  void initState() {
    super.initState();
    _layers.addListener(_onLayersChanged);
    _loadAllPrefs();
    unawaited(_initTts());
    _startInternalGpsFallback();
    _startWatchdog();
  }

  void _onLayersChanged() {
    if (mounted) setState(() {});
  }

  void _toast(String msg, {int seconds = 3}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          duration: Duration(seconds: seconds),
        ),
      );
  }

  void _toastShare(String label, String path) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 8),
          content: Text('$label saved:\n$path', maxLines: 3),
          action: SnackBarAction(
            label: 'SHARE',
            onPressed: () => Share.shareXFiles(
              [XFile(path)],
              subject: '$_projectName Survey Export',
            ),
          ),
        ),
      );
  }

  // ---- Professional Female Voice TTS --------------------------------------

  Map<String, String>? _pickBestFemaleVoice(
    List<Map<String, String>> voices,
  ) {
    if (voices.isEmpty) return null;

    const preferredExact = <String>[
      'en-in-x-ene-local',
      'en-in-x-ene-network',
      'en-in-x-end-local',
      'en-in-x-enc-local',
      'en-us-x-sfg-local',
      'en-us-x-sfg-network',
      'en-us-x-tpf-local',
      'en-us-x-iob-local',
      'en-us-x-iol-local',
    ];

    for (final target in preferredExact) {
      for (final v in voices) {
        if ((v['name'] ?? '').toLowerCase() == target) {
          return v;
        }
      }
    }

    bool isFemale(Map<String, String> v) {
      final name = (v['name'] ?? '').toLowerCase();
      final gender = (v['gender'] ?? '').toLowerCase();
      return gender == 'female' ||
          name.contains('female') ||
          name.contains('-ene-') ||
          name.contains('-end-') ||
          name.contains('-enc-') ||
          name.contains('-sfg-') ||
          name.contains('-tpf-') ||
          name.contains('-iob-') ||
          name.contains('samantha') ||
          name.contains('karen') ||
          name.contains('veena') ||
          name.contains('rishi') == false && name.contains('lekha');
    }

    bool hasLocale(Map<String, String> v, String prefix) {
      final loc = (v['locale'] ?? '').toLowerCase().replaceAll('_', '-');
      return loc.startsWith(prefix);
    }

    for (final v in voices) {
      if (hasLocale(v, 'en-in') && isFemale(v)) return v;
    }
    for (final v in voices) {
      if (hasLocale(v, 'en-us') && isFemale(v)) return v;
    }
    for (final v in voices) {
      if (hasLocale(v, 'en') && isFemale(v)) return v;
    }
    for (final v in voices) {
      if (hasLocale(v, 'en-in')) return v;
    }
    for (final v in voices) {
      if (hasLocale(v, 'en-us')) return v;
    }
    for (final v in voices) {
      if (hasLocale(v, 'en')) return v;
    }
    return null;
  }

  Future<void> _initTts() async {
    try {
      await _tts.awaitSpeakCompletion(false);
      await _tts.setVolume(1.0);
      await _tts.setLanguage('en-IN');

      final raw = await _tts.getVoices;
      final parsed = <Map<String, String>>[];
      if (raw is List) {
        for (final item in raw) {
          if (item is Map) {
            final name = item['name']?.toString() ?? '';
            final locale = item['locale']?.toString() ?? '';
            final gender = item['gender']?.toString() ?? '';
            if (name.isNotEmpty && locale.isNotEmpty) {
              parsed.add({'name': name, 'locale': locale, 'gender': gender});
            }
          }
        }
      }

      final chosen = _pickBestFemaleVoice(parsed);
      if (chosen != null) {
        final voiceMap = <String, String>{
          'name': chosen['name']!,
          'locale': chosen['locale']!,
        };
        await _tts.setLanguage(chosen['locale']!);
        await _tts.setVoice(voiceMap);
        if (mounted) {
          setState(() => _activeVoiceName = chosen['name']!);
        }
      } else {
        await _tts.setLanguage('en-IN');
      }

      // Re-apply speech rate & pitch after language/voice selection
      await _tts.setSpeechRate(0.50);
      await _tts.setPitch(1.08);
      _ttsReady = true;
    } catch (_) {
      _ttsReady = false;
    }
  }

  void _speak(String text, {bool force = false}) {
    if (!_speechEnabled && !force) return;
    final clean = text.trim();
    if (clean.isEmpty) return;

    final now = DateTime.now();
    if (!force &&
        clean == _lastSpokenText &&
        now.difference(_lastSpokenAt).inMilliseconds < 1500) {
      return;
    }
    _lastSpokenText = clean;
    _lastSpokenAt = now;
    unawaited(_speakAsync(clean));
  }

  Future<void> _speakAsync(String text) async {
    try {
      if (!_ttsReady) {
        await _initTts();
      }
      await _tts.stop();
      await _tts.setSpeechRate(0.50);
      await _tts.setPitch(1.08);
      await _tts.speak(text);
    } catch (_) {}
  }

  Future<void> _testVoice() async {
    if (!_ttsReady) {
      await _initTts();
    }
    _speak(
      'M.F Plus R T K survey voice alerts active.',
      force: true,
    );
    _toast('Testing voice: $_activeVoiceName', seconds: 2);
  }

  void _handleFixQualityTransition(int newQuality) {
    if (newQuality == 4 && _lastFixQuality != 4) {
      _speak('RTK Fixed.');
    } else if (_lastFixQuality == 4 && newQuality != 4) {
      _speak('RTK Fix lost.');
    }
    _lastFixQuality = newQuality;
  }

  // ---- Preferences & Survey Storage ---------------------------------------

  void _loadPointListIntoState(String? ptsJson) {
    _savedPoints.clear();
    _savedNames.clear();
    _savedAlts.clear();
    _savedQualities.clear();
    if (ptsJson == null || ptsJson.isEmpty) return;
    try {
      final decoded = jsonDecode(ptsJson);
      if (decoded is! List) return;
      for (final item in decoded) {
        if (item is! Map) continue;
        final lat = (item['lat'] as num?)?.toDouble();
        final lon = (item['lon'] as num?)?.toDouble();
        if (lat == null ||
            lon == null ||
            !lat.isFinite ||
            !lon.isFinite ||
            lat.abs() > 90 ||
            lon.abs() > 180) {
          continue;
        }
        _savedPoints.add(LatLng(lat, lon));
        _savedNames.add(item['name']?.toString() ?? 'P${_savedPoints.length}');
        final alt = (item['alt'] as num?)?.toDouble() ?? 0.0;
        _savedAlts.add(alt.isFinite ? alt : 0.0);
        _savedQualities.add(item['q']?.toString() ?? 'GPS');
      }
    } catch (_) {}
  }

  Future<void> _loadAllPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _companyName = prefs.getString('company_name') ?? 'M.F PLUS';
      _projectName = prefs.getString('project_name') ?? 'Bihar_Survey_Project';
      _projectLocked = prefs.getBool('locked_$_projectName') ?? false;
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

      final ptsJson =
          prefs.getString('pts_$_projectName') ??
          prefs.getString('saved_points_json');
      _loadPointListIntoState(ptsJson);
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
        'name': i < _savedNames.length ? _savedNames[i] : 'P${i + 1}',
        'lat': _savedPoints[i].latitude,
        'lon': _savedPoints[i].longitude,
        'alt': i < _savedAlts.length ? _savedAlts[i] : 0.0,
        'q': i < _savedQualities.length ? _savedQualities[i] : 'GPS',
      };
    });
    await prefs.setString('pts_$_projectName', jsonEncode(data));
  }

  // ---- GNSS / Watchdog / Serial -------------------------------------------

  void _startWatchdog() {
    _watchdogTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_roverConnected && _lastRoverPacketTime != null) {
        final diff = DateTime.now().difference(_lastRoverPacketTime!).inSeconds;
        if (diff >= 3 && !_usingInternalGps) {
          setState(() => _usingInternalGps = true);
          _handleFixQualityTransition(1);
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

    _phoneGpsSub =
        Geolocator.getPositionStream(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.bestForNavigation,
            distanceFilter: 0,
          ),
        ).listen((pos) {
          if (!_roverConnected || _usingInternalGps) {
            if (!mounted) return;
            _handleFixQualityTransition(1);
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
        }, onError: (_) {});
  }

  bool _nmeaChecksumOk(String line) {
    final star = line.indexOf('*');
    if (star < 0 || line.length < star + 3) return true;
    var c = 0;
    for (var i = 1; i < star; i++) {
      c ^= line.codeUnitAt(i);
    }
    final given = int.tryParse(line.substring(star + 1, star + 3), radix: 16);
    return given == null || given == c;
  }

  void _recordTrack(GnssFix f) {
    if (!_trackRecord || f.lat == null || f.lon == null || f.fixQuality == 0) {
      return;
    }
    final p = LatLng(f.lat!, f.lon!);
    if (_track.isNotEmpty) {
      final l = _track.last;
      final d = SurveyUnits.haversineMeters(
        l.latitude,
        l.longitude,
        p.latitude,
        p.longitude,
      );
      if (d < 0.5) return;
    }
    _track.add(p);
  }

  void _forwardGga(String line) {
    final s = _ntripSocket;
    if (!_ntripConnected || s == null || _fix.fixQuality == 0) return;
    final now = DateTime.now();
    if (now.difference(_lastGgaSent).inSeconds < 5) return;
    _lastGgaSent = now;
    try {
      s.write('$line\r\n');
    } catch (_) {}
  }

  void _onIncomingSerialBytes(Uint8List bytes) {
    _lastRoverPacketTime = DateTime.now();
    _usingInternalGps = false;
    _nmeaBuffer += ascii.decode(bytes, allowInvalid: true);
    if (_nmeaBuffer.length > 4096) {
      _nmeaBuffer = _nmeaBuffer.substring(_nmeaBuffer.length - 1024);
    }
    while (_nmeaBuffer.contains('\n')) {
      final idx = _nmeaBuffer.indexOf('\n');
      final line = _nmeaBuffer.substring(0, idx).trim();
      _nmeaBuffer = _nmeaBuffer.substring(idx + 1);
      if (!line.startsWith('\$') || !_nmeaChecksumOk(line)) continue;
      final updated = _nmea.parseLine(line);
      if (updated == null || !mounted) continue;
      _recordTrack(updated);
      _handleFixQualityTransition(updated.fixQuality);
      setState(() => _fix = updated);
      if (line.contains('GGA')) _forwardGga(line);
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
    try {
      final devices = await UsbSerial.listDevices();
      if (devices.isEmpty) {
        _toast('No USB receiver detected');
        return;
      }
      final port = await devices.first.create();
      if (port == null) {
        _toast('Unable to access USB device');
        return;
      }
      final opened = await port.open();
      if (!opened) {
        _toast('Unable to open USB port');
        return;
      }

      await port.setDTR(true);
      await port.setRTS(true);
      await port.setPortParameters(
        _baudRate,
        UsbPort.DATABITS_8,
        UsbPort.STOPBITS_1,
        UsbPort.PARITY_NONE,
      );

      _usbSub?.cancel();
      _usbSub = port.inputStream?.listen(
        _onIncomingSerialBytes,
        onDone: () {
          _disconnectRover();
        },
        onError: (_) {
          _disconnectRover();
        },
        cancelOnError: true,
      );

      setState(() {
        _usbPort = port;
        _roverConnected = true;
        _usingInternalGps = false;
        _lastRoverPacketTime = DateTime.now();
      });
      unawaited(_syncBackgroundService());
      _speak('Rover connected.');
      _toast('Rover connected (USB)', seconds: 2);
    } catch (e) {
      _toast('USB error: $e');
    }
  }

  Future<bool> _ensureBtPermission() async {
    final r = await [
      Permission.bluetoothConnect,
      Permission.bluetoothScan,
    ].request();
    final s = r[Permission.bluetoothConnect];
    if (s != null && s.isPermanentlyDenied) {
      _toast('Bluetooth permission denied. Enable it in App Settings.');
      return false;
    }
    return true;
  }

  Future<void> _connectBluetooth() async {
    if (_btDeviceAddress.isEmpty) {
      _toast('Select a Bluetooth device first');
      return;
    }
    if (!await _ensureBtPermission()) return;
    try {
      final conn = await _bluetooth.connect(_btDeviceAddress);
      if (conn == null) {
        _toast('Bluetooth connection failed');
        return;
      }
      _btSub?.cancel();
      _btSub = conn.input?.listen(
        _onIncomingSerialBytes,
        onDone: () {
          _disconnectRover();
        },
        onError: (_) {
          _disconnectRover();
        },
        cancelOnError: true,
      );
      setState(() {
        _btConn = conn;
        _roverConnected = true;
        _usingInternalGps = false;
        _lastRoverPacketTime = DateTime.now();
      });
      unawaited(_syncBackgroundService());
      _speak('Rover connected.');
      _toast('Rover connected (Bluetooth)', seconds: 2);
    } catch (e) {
      _toast('Bluetooth error: $e');
    }
  }

  Future<void> _disconnectRover() async {
    final wasConnected = _roverConnected;
    await _usbSub?.cancel();
    _usbSub = null;
    try {
      await _usbPort?.close();
    } catch (_) {}
    await _btSub?.cancel();
    _btSub = null;
    try {
      _btConn?.dispose();
    } catch (_) {}
    if (!mounted) return;
    _lastFixQuality = 0;
    setState(() {
      _usbPort = null;
      _btConn = null;
      _roverConnected = false;
      _usingInternalGps = true;
    });
    unawaited(_syncBackgroundService());
    if (wasConnected) {
      _speak('Rover disconnected.');
    }
  }

  // ---- Background service (Foreground Service + WakeLock) ------------------

  String _backgroundStatusText() {
    final rover = _roverConnected
        ? 'Rover: ${_usbPort != null ? 'USB' : 'Bluetooth'}'
        : 'Rover: not connected';
    final cors = _ntripWanted && _ntripConnected
        ? 'CORS: streaming'
        : _ntripWanted
        ? 'CORS: connecting...'
        : 'CORS: off';
    return '$rover  |  $cors';
  }

  /// Call after any change of rover / NTRIP state. Runs one update at a time.
  Future<void> _syncBackgroundService() async {
    if (_bgSyncing) {
      _bgSyncAgain = true;
      return;
    }
    _bgSyncing = true;
    try {
      do {
        _bgSyncAgain = false;
        await _applyBackgroundService();
      } while (_bgSyncAgain);
    } finally {
      _bgSyncing = false;
    }
  }

  Future<void> _applyBackgroundService() async {
    final want = _roverConnected || _ntripWanted;
    if (!want) {
      if (_bgServiceOn) {
        _bgServiceOn = false;
        _bgLastText = '';
        _bgWarned = false;
        try {
          await _bgChannel.invokeMethod<bool>('stop');
        } catch (_) {}
      }
      return;
    }

    final text = _backgroundStatusText();
    if (_bgServiceOn && text == _bgLastText) return;

    if (!_bgNotifAsked) {
      _bgNotifAsked = true;
      try {
        await Permission.notification.request();
      } catch (_) {}
    }

    try {
      await _bgChannel.invokeMethod<bool>('start', {
        'title': 'M.F PLUS RTK Survey',
        'text': text,
      });
      await Future<void>.delayed(const Duration(milliseconds: 400));
      final running = await _bgChannel.invokeMethod<bool>('isRunning') ?? false;
      _bgServiceOn = running;
      _bgLastText = running ? text : '';
      if (!running && !_bgWarned) {
        _bgWarned = true;
        _toast(
          'Background service could not start. Allow Location and Bluetooth permissions.',
          seconds: 5,
        );
      }
    } on PlatformException catch (e) {
      _toast('Background service error: ${e.message ?? e.code}');
    } on MissingPluginException {
      // Native service not installed in this build.
    }
  }

  // ---- NTRIP / CORS --------------------------------------------------------

  Future<void> _toggleNtrip() async {
    if (_ntripWanted) {
      _stopNtrip(announce: true);
      return;
    }
    final host = _hostCtrl.text.trim();
    final mount = _mountCtrl.text.trim();
    if (host.isEmpty || mount.isEmpty) {
      _toast('Enter CORS host and mountpoint');
      return;
    }
    if (int.tryParse(_portCtrl.text.trim()) == null) {
      _toast('Invalid port number');
      return;
    }
    await _saveSettings();
    _ntripWanted = true;
    unawaited(_syncBackgroundService());
    await _startNtrip();
  }

  Future<void> _startNtrip() async {
    if (!_ntripWanted || !mounted) return;
    final host = _hostCtrl.text.trim();
    final port = int.tryParse(_portCtrl.text.trim()) ?? 2101;
    final mount = _mountCtrl.text.trim();
    final auth = base64Encode(
      utf8.encode('${_userCtrl.text.trim()}:${_passCtrl.text.trim()}'),
    );
    _ntripRetry?.cancel();
    setState(() => _ntripStatus = 'Connecting...');
    _ntripHeader.clear();
    _ntripHeaderDone = false;
    _lastGgaSent = DateTime.fromMillisecondsSinceEpoch(0);
    try {
      final socket = await Socket.connect(
        host,
        port,
        timeout: const Duration(seconds: 8),
      );
      if (!_ntripWanted || !mounted) {
        socket.destroy();
        return;
      }
      socket.setOption(SocketOption.tcpNoDelay, true);
      socket.write(
        'GET /$mount HTTP/1.0\r\n'
        'User-Agent: NTRIP MF_PLUS/1.0\r\n'
        'Authorization: Basic $auth\r\n\r\n',
      );
      _ntripSocket = socket;
      socket.listen(
        (data) => _onNtripData(socket, Uint8List.fromList(data)),
        onDone: () => _onNtripClosed(socket),
        onError: (_) => _onNtripClosed(socket),
        cancelOnError: true,
      );
    } catch (_) {
      _scheduleNtripRetry('Connection failed');
    }
  }

  void _onNtripData(Socket socket, Uint8List data) {
    if (!identical(socket, _ntripSocket)) return;
    var payload = data;
    if (!_ntripHeaderDone) {
      _ntripHeader.add(data);
      final buf = _ntripHeader.toBytes();
      final text = latin1.decode(buf);
      var end = text.indexOf('\r\n\r\n');
      var skip = 4;
      if (end < 0 && text.startsWith('ICY 200 OK')) {
        end = text.indexOf('\r\n');
        skip = 2;
      }
      if (end < 0) {
        if (buf.length > 4096) _stopNtrip(status: 'Invalid response');
        return;
      }
      final first = text.split('\r\n').first;
      if (first.startsWith('SOURCETABLE')) {
        _stopNtrip(status: 'Mountpoint not found');
        _toast('CORS: mountpoint not found');
        return;
      }
      if (!first.contains(' 200')) {
        final msg = first.contains('401')
            ? 'Authentication failed'
            : first.contains('404')
            ? 'Mountpoint not found'
            : 'Error: $first';
        _stopNtrip(status: msg);
        _toast('CORS: $msg');
        return;
      }
      _ntripHeaderDone = true;
      payload = Uint8List.fromList(buf.sublist(end + skip));
      final wasConnected = _ntripConnected;
      setState(() {
        _ntripConnected = true;
        _ntripStatus = 'Streaming RTCM';
      });
      unawaited(_syncBackgroundService());
      if (!wasConnected) {
        _speak('CORS correction connected.');
      }
    }
    if (payload.isNotEmpty) _writeToRover(payload);
  }

  void _writeToRover(Uint8List d) {
    if (!_roverConnected) return;
    try {
      if (_usbPort != null) {
        _usbPort!.write(d).catchError((_) {});
      } else if (_btConn != null) {
        _btConn!.output.add(d);
      }
    } catch (_) {}
  }

  void _onNtripClosed(Socket s) {
    if (!identical(s, _ntripSocket)) return;
    _ntripSocket = null;
    _scheduleNtripRetry('Connection lost');
  }

  void _scheduleNtripRetry(String why) {
    if (!_ntripWanted || !mounted) return;
    final wasConnected = _ntripConnected;
    setState(() {
      _ntripConnected = false;
      _ntripStatus = '$why. Retrying...';
    });
    unawaited(_syncBackgroundService());
    if (wasConnected) {
      _speak('CORS disconnected.');
    }
    _ntripRetry?.cancel();
    _ntripRetry = Timer(const Duration(seconds: 5), _startNtrip);
  }

  void _stopNtrip({String status = 'Disconnected', bool announce = false}) {
    final wasConnected = _ntripConnected;
    final wasWanted = _ntripWanted;
    _ntripWanted = false;
    _ntripRetry?.cancel();
    _ntripSocket?.destroy();
    _ntripSocket = null;
    unawaited(_syncBackgroundService());
    if (!mounted) return;
    setState(() {
      _ntripConnected = false;
      _ntripStatus = status;
    });
    if (announce && (wasConnected || wasWanted)) {
      _speak('CORS disconnected.');
    }
  }

  // ---- Helpers & Surveys --------------------------------------------------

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
    if (!acc.isFinite || acc >= 90.0) return '--';
    if (acc < 1.0) return '${acc.toStringAsFixed(3)}m';
    return '${acc.toStringAsFixed(2)}m';
  }

  Future<List<MapEntry<String, int>>> _listSurveys() async {
    final prefs = await SharedPreferences.getInstance();
    final out = <MapEntry<String, int>>[];
    for (final k in prefs.getKeys()) {
      if (!k.startsWith('pts_')) continue;
      var n = 0;
      try {
        n = (jsonDecode(prefs.getString(k) ?? '[]') as List).length;
      } catch (_) {}
      out.add(MapEntry(k.substring(4), n));
    }
    out.removeWhere((e) => e.key == _projectName);
    out.add(MapEntry(_projectName, _savedPoints.length));
    out.sort((a, b) => a.key.toLowerCase().compareTo(b.key.toLowerCase()));
    return out;
  }

  void _createSurvey() {
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Create Survey'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Survey name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () async {
              final name = ctrl.text.trim().replaceAll(
                RegExp(r'[\\/:*?"<>|]'),
                '_',
              );
              if (name.isEmpty) return;
              Navigator.pop(ctx);
              final prefs = await SharedPreferences.getInstance();
              final exists = prefs.containsKey('pts_$name');
              await _openSurvey(name);
              _toast(
                exists
                    ? 'Survey already exists. Loaded: $name'
                    : 'Survey created: $name',
              );
              if (mounted) setState(() => _tabIndex = 2);
            },
            child: const Text('Create'),
          ),
        ],
      ),
    );
  }

  // Each survey keeps its own points.
  Future<void> _openSurvey(String name) async {
    if (name != _projectName) await _savePointsToPrefs();
    final prefs = await SharedPreferences.getInstance();
    final ptsRaw = prefs.getString('pts_$name');
    if (!mounted) return;
    final isLocked = prefs.getBool('locked_$name') ?? false;
    setState(() {
      _projectName = name;
      _projectLocked = isLocked;
      _stakeIndex = null;
      _cogoStakeTarget = null;
      _track.clear();
      _loadPointListIntoState(ptsRaw);
    });
    await _savePointsToPrefs();
    await _saveSettings();
  }

  Future<bool> _projectIsLocked(String name) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool('locked_$name') ?? false;
  }

  Future<void> _toggleProjectLock(
    String name,
    void Function(void Function()) setModal,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final locked = prefs.getBool('locked_$name') ?? false;
    final pinCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(locked ? 'Unlock Project' : 'Lock Project'),
        content: TextField(
          controller: pinCtrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          maxLength: 4,
          obscureText: true,
          decoration: const InputDecoration(
            labelText: '4-digit Project PIN',
            hintText: 'Enter 4 digits',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(d, true),
            child: Text(locked ? 'Unlock' : 'Lock'),
          ),
        ],
      ),
    );
    final pin = pinCtrl.text.trim();
    pinCtrl.dispose();
    if (ok != true) return;
    if (!RegExp(r'^\d{4}$').hasMatch(pin)) {
      _toast('Enter a valid 4-digit PIN.');
      return;
    }
    if (locked) {
      final savedPin = prefs.getString('pin_$name') ?? '';
      if (pin != savedPin) {
        _toast('Incorrect PIN. Project remains locked.');
        return;
      }
      await prefs.setBool('locked_$name', false);
      if (name == _projectName && mounted) {
        setState(() => _projectLocked = false);
      }
      _toast('Project unlocked: $name');
    } else {
      await prefs.setString('pin_$name', pin);
      await prefs.setBool('locked_$name', true);
      if (name == _projectName && mounted) {
        setState(() => _projectLocked = true);
      }
      _toast('Project locked: $name');
    }
    setModal(() {});
  }

  void _showProjectLockedAlert() {
    _toast(
      'Project locked by Project Manager. Geometry editing and deletion are restricted.',
      seconds: 4,
    );
  }

  Future<void> _requestBatteryOptimizationExemption() async {
    try {
      final ignoring =
          await _bgChannel.invokeMethod<bool>(
            'isIgnoringBatteryOptimizations',
          ) ??
          false;
      if (ignoring) {
        _toast(
          'Battery optimization is already disabled (Background run allowed).',
        );
        return;
      }
      await _bgChannel.invokeMethod<bool>('requestIgnoreBatteryOptimizations');
      _toast('Battery optimization settings opened.');
    } on MissingPluginException {
      _toast('Background battery service is not available in this build.');
    } on PlatformException catch (e) {
      _toast('Unable to open battery settings: ${e.message ?? e.code}');
    } catch (e) {
      _toast('Unable to open battery settings: $e');
    }
  }

  Future<void> _deleteSurvey(String name) async {
    if (await _projectIsLocked(name)) {
      _showProjectLockedAlert();
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('pts_$name');
    await prefs.remove('locked_$name');
    await prefs.remove('pin_$name');
    if (name == _projectName) {
      await prefs.remove('saved_points_json');
      final defaultLocked = prefs.getBool('locked_Default_Survey') ?? false;
      final defaultPtsRaw = prefs.getString('pts_Default_Survey');
      if (!mounted) return;
      setState(() {
        _projectName = 'Default_Survey';
        _projectLocked = defaultLocked;
        _stakeIndex = null;
        _cogoStakeTarget = null;
        _track.clear();
        _loadPointListIntoState(defaultPtsRaw);
      });
      await _saveSettings();
    }
  }

  Future<void> _openSurveyManager() async {
    var surveys = await _listSurveys();
    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.8,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                  child: Row(
                    children: [
                      Text(
                        'Saved Surveys (${surveys.length})',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: surveys.length,
                    itemBuilder: (_, i) {
                      final sv = surveys[i];
                      final active = sv.key == _projectName;
                      return ListTile(
                        leading: Icon(
                          active ? Icons.folder_open : Icons.folder,
                          color: active
                              ? Colors.greenAccent
                              : Colors.amberAccent,
                        ),
                        title: Text(sv.key),
                        subtitle: Text(
                          '${sv.value} points${active ? '  |  Active' : ''}',
                        ),
                        onTap: () async {
                          Navigator.pop(ctx);
                          await _openSurvey(sv.key);
                          _toast('Survey loaded: ${sv.key}');
                        },
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            FutureBuilder<bool>(
                              future: _projectIsLocked(sv.key),
                              builder: (context, snap) {
                                final isLocked = snap.data ?? false;
                                return IconButton(
                                  tooltip: isLocked
                                      ? 'Unlock project'
                                      : 'Lock project',
                                  icon: Icon(
                                    isLocked ? Icons.lock : Icons.lock_open,
                                    color: isLocked
                                        ? Colors.redAccent
                                        : Colors.greenAccent,
                                  ),
                                  onPressed: () =>
                                      _toggleProjectLock(sv.key, setModal),
                                );
                              },
                            ),
                            TextButton(
                              onPressed: () async {
                                Navigator.pop(ctx);
                                await _openSurvey(sv.key);
                                _toast('Survey loaded: ${sv.key}');
                              },
                              child: Text(active ? 'Reload' : 'Open'),
                            ),
                            IconButton(
                              icon: const Icon(Icons.delete, color: Colors.red),
                              tooltip: 'Delete survey',
                              onPressed: () async {
                                if (await _projectIsLocked(sv.key)) {
                                  _showProjectLockedAlert();
                                  return;
                                }
                                final ok = await showDialog<bool>(
                                  context: ctx,
                                  builder: (d) => AlertDialog(
                                    title: const Text('Delete Survey'),
                                    content: Text(
                                      'Delete ${sv.key} and its ${sv.value} points? This cannot be undone.',
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.pop(d, false),
                                        child: const Text('Cancel'),
                                      ),
                                      ElevatedButton(
                                        onPressed: () => Navigator.pop(d, true),
                                        child: const Text('Delete'),
                                      ),
                                    ],
                                  ),
                                );
                                if (ok != true) return;
                                await _deleteSurvey(sv.key);
                                surveys = await _listSurveys();
                                setModal(() {});
                                _toast('Survey deleted: ${sv.key}');
                              },
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _nextName(String prefix) {
    final re = RegExp('^$prefix(\\d+)\$');
    var n = 0;
    for (final s in _savedNames) {
      final m = re.firstMatch(s);
      if (m != null) n = max(n, int.parse(m.group(1)!));
    }
    return '$prefix${n + 1}';
  }

  Future<void> _recordCurrentPoint() async {
    if (_projectLocked) {
      _showProjectLockedAlert();
      return;
    }
    if (_fix.lat == null || _fix.lon == null) {
      _toast('No GPS position available');
      return;
    }
    if (_fix.fixQuality != 4) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('No RTK Fix'),
          content: Text(
            'Status: ${_qualityText(_fix.fixQuality)}, H: ${_fmtAcc(_fix.hAcc)}. Save anyway?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    final name = _nextName('P');
    setState(() {
      _savedPoints.add(LatLng(_fix.lat!, _fix.lon!));
      _savedNames.add(name);
      _savedAlts.add(_fix.alt ?? 0.0);
      _savedQualities.add(_qualityText(_fix.fixQuality));
    });
    _savePointsToPrefs();
    _speak('Point saved.');
    _toast('$name saved (${_qualityText(_fix.fixQuality)})', seconds: 1);
  }

  void _addManualPoint(String name, double lat, double lon) {
    if (_projectLocked) {
      _showProjectLockedAlert();
      return;
    }
    setState(() {
      _savedPoints.add(LatLng(lat, lon));
      _savedNames.add(name);
      _savedAlts.add(0.0);
      _savedQualities.add('MANUAL');
    });
    _savePointsToPrefs();
    _speak('Point saved.');
  }

  void _movePoint(int idx, double lat, double lon) {
    if (_projectLocked) {
      _showProjectLockedAlert();
      return;
    }
    if (idx < 0 || idx >= _savedPoints.length) return;
    setState(() {
      _savedPoints[idx] = LatLng(lat, lon);
    });
    _savePointsToPrefs();
  }

  void _deletePoint(int idx) {
    if (_projectLocked) {
      _showProjectLockedAlert();
      return;
    }
    if (idx < 0 || idx >= _savedPoints.length) return;
    setState(() {
      _savedPoints.removeAt(idx);
      if (idx < _savedNames.length) _savedNames.removeAt(idx);
      if (idx < _savedAlts.length) _savedAlts.removeAt(idx);
      if (idx < _savedQualities.length) _savedQualities.removeAt(idx);
      _stakeIndex = null;
    });
    _savePointsToPrefs();
  }

  String _csvSafe(String v) => v.replaceAll(RegExp(r'[,\r\n]'), '_');

  String _safeFilePrefix() {
    final clean = _projectName.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    return clean.isEmpty ? 'Survey' : clean;
  }

  Future<Directory> _exportDir() async =>
      await getExternalStorageDirectory() ??
      await getApplicationDocumentsDirectory();

  Future<void> _exportCsv() async {
    if (_savedPoints.isEmpty) {
      _toast('No points to export');
      return;
    }
    try {
      final sb = StringBuffer(
        'Name,Latitude,Longitude,Northing_45N,Easting_45N,Elevation,Status\n',
      );
      for (int i = 0; i < _savedPoints.length; i++) {
        final p = _savedPoints[i];
        if (!p.latitude.isFinite || !p.longitude.isFinite) continue;
        final pName = i < _savedNames.length ? _savedNames[i] : 'P${i + 1}';
        final pAlt = i < _savedAlts.length ? _savedAlts[i] : 0.0;
        final pQual = i < _savedQualities.length ? _savedQualities[i] : 'GPS';
        final utm = SurveyUnits.latLonToUtm45N(p.latitude, p.longitude);
        sb.writeln(
          '${_csvSafe(pName)},${p.latitude.toStringAsFixed(8)},${p.longitude.toStringAsFixed(8)},${utm[0].toStringAsFixed(3)},${utm[1].toStringAsFixed(3)},${pAlt.toStringAsFixed(2)},${_csvSafe(pQual)}',
        );
      }
      final dir = await _exportDir();
      final file = File('${dir.path}/${_safeFilePrefix()}_points.csv');
      await file.writeAsString(sb.toString());
      _toastShare('CSV exported', file.path);
    } catch (e) {
      _toast('Export failed: $e');
    }
  }

  Future<void> _exportDxf() async {
    if (_savedPoints.isEmpty && _track.length < 2) {
      _toast('No points to export');
      return;
    }
    try {
      final sb = StringBuffer();
      sb.writeln('0\nSECTION\n2\nENTITIES');
      for (int i = 0; i < _savedPoints.length; i++) {
        final p = _savedPoints[i];
        if (!p.latitude.isFinite || !p.longitude.isFinite) continue;
        final pName = (i < _savedNames.length ? _savedNames[i] : 'P${i + 1}')
            .replaceAll(RegExp(r'[\r\n]'), ' ');
        final pAlt = i < _savedAlts.length ? _savedAlts[i] : 0.0;
        final utm = SurveyUnits.latLonToUtm45N(p.latitude, p.longitude);
        sb.writeln(
          '0\nPOINT\n8\nSURVEY_POINTS\n10\n${utm[1].toStringAsFixed(4)}\n20\n${utm[0].toStringAsFixed(4)}\n30\n${pAlt.toStringAsFixed(3)}',
        );
        sb.writeln(
          '0\nTEXT\n8\nPOINT_LABELS\n10\n${(utm[1] + 0.3).toStringAsFixed(4)}\n20\n${(utm[0] + 0.3).toStringAsFixed(4)}\n40\n0.5\n1\n$pName',
        );
      }
      if (_track.length > 1) {
        sb.writeln('0\nPOLYLINE\n8\nTRACK\n66\n1\n70\n0');
        for (final t in _track) {
          if (!t.latitude.isFinite || !t.longitude.isFinite) continue;
          final u = SurveyUnits.latLonToUtm45N(t.latitude, t.longitude);
          sb.writeln(
            '0\nVERTEX\n8\nTRACK\n10\n${u[1].toStringAsFixed(4)}\n20\n${u[0].toStringAsFixed(4)}\n30\n0.0',
          );
        }
        sb.writeln('0\nSEQEND\n8\nTRACK');
      }
      sb.writeln('0\nENDSEC\n0\nEOF');
      final dir = await _exportDir();
      final file = File('${dir.path}/${_safeFilePrefix()}_autocad.dxf');
      await file.writeAsString(sb.toString());
      _toastShare('DXF exported', file.path);
    } catch (e) {
      _toast('Export failed: $e');
    }
  }

  void _startStakeout(int i) {
    setState(() {
      _mapTool = 'stakeout';
      _stakeIndex = i;
      _cogoStakeTarget = null;
      _toolNonce++;
      _tabIndex = 2;
    });
  }

  void _activateTool(String tool) {
    setState(() {
      _mapTool = tool;
      _toolNonce++;
      _tabIndex = 2;
    });
  }

  Future<void> _renamePoint(int i, void Function() refresh) async {
    if (_projectLocked) {
      _showProjectLockedAlert();
      return;
    }
    final ctrl = TextEditingController(
      text: i < _savedNames.length ? _savedNames[i] : 'P${i + 1}',
    );
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename Point'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Point name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty || i >= _savedNames.length) return;
    setState(() => _savedNames[i] = name);
    _savePointsToPrefs();
    refresh();
  }

  void _openPointsDatabase({bool pickForStakeout = false}) {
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
                    Text(
                      pickForStakeout
                          ? 'Select Stakeout Point'
                          : 'Points Database (${_savedPoints.length})',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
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
                child: _savedPoints.isEmpty
                    ? const Center(
                        child: Text(
                          'No saved points',
                          style: TextStyle(color: Colors.white54),
                        ),
                      )
                    : ListView.builder(
                        controller: scrollCtrl,
                        itemCount: _savedPoints.length,
                        itemBuilder: (_, i) {
                          final p = _savedPoints[i];
                          final pName = i < _savedNames.length
                              ? _savedNames[i]
                              : 'P${i + 1}';
                          final pQual = i < _savedQualities.length
                              ? _savedQualities[i]
                              : 'GPS';
                          final utm = SurveyUnits.latLonToUtm45N(
                            p.latitude,
                            p.longitude,
                          );
                          return ListTile(
                            leading: CircleAvatar(
                              backgroundColor: Colors.blueAccent,
                              child: Text(
                                '${i + 1}',
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                            title: Text('$pName  ($pQual)'),
                            subtitle: Text(
                              'N: ${utm[0].toStringAsFixed(3)}  E: ${utm[1].toStringAsFixed(3)}\n'
                              'Lat: ${p.latitude.toStringAsFixed(7)}, Lon: ${p.longitude.toStringAsFixed(7)}',
                            ),
                            onTap: pickForStakeout
                                ? () {
                                    Navigator.pop(ctx);
                                    _startStakeout(i);
                                  }
                                : () => _renamePoint(i, () => setModal(() {})),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: const Icon(
                                    Icons.flag,
                                    color: Colors.orange,
                                  ),
                                  tooltip: 'Stakeout',
                                  onPressed: () {
                                    Navigator.pop(ctx);
                                    _startStakeout(i);
                                  },
                                ),
                                if (!pickForStakeout && !_projectLocked)
                                  IconButton(
                                    icon: const Icon(
                                      Icons.delete,
                                      color: Colors.red,
                                    ),
                                    tooltip: 'Delete point',
                                    onPressed: () async {
                                      final ok = await showDialog<bool>(
                                        context: ctx,
                                        builder: (d) => AlertDialog(
                                          title: const Text('Delete Point'),
                                          content: Text(
                                            'Delete point $pName?',
                                          ),
                                          actions: [
                                            TextButton(
                                              onPressed: () =>
                                                  Navigator.pop(d, false),
                                              child: const Text('Cancel'),
                                            ),
                                            ElevatedButton(
                                              onPressed: () =>
                                                  Navigator.pop(d, true),
                                              child: const Text('Delete'),
                                            ),
                                          ],
                                        ),
                                      );
                                      if (ok != true) return;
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
        const SnackBar(content: Text('Min. 2 points required for COGO')),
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
                      value: i,
                      child: Text(
                        i < _savedNames.length ? _savedNames[i] : 'P${i + 1}',
                      ),
                    ),
                  ),
                  onChanged: (v) => setDlg(() => idxA = v ?? 0),
                ),
                DropdownButtonFormField<int>(
                  value: idxB,
                  decoration: const InputDecoration(labelText: 'Base Corner B'),
                  items: List.generate(
                    _savedPoints.length,
                    (i) => DropdownMenuItem(
                      value: i,
                      child: Text(
                        i < _savedNames.length ? _savedNames[i] : 'P${i + 1}',
                      ),
                    ),
                  ),
                  onChanged: (v) => setDlg(() => idxB = v ?? 1),
                ),
                TextField(
                  controller: sideDistCtrl,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Side length (ft)',
                  ),
                ),
                SwitchListTile(
                  title: Text(
                    turnRight ? 'Turn Right (+90°)' : 'Turn Left (-90°)',
                  ),
                  value: turnRight,
                  onChanged: (v) => setDlg(() => turnRight = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () {
                final ft = double.tryParse(sideDistCtrl.text.trim()) ?? 0;
                if (ft <= 0 || !ft.isFinite || idxA == idxB) {
                  _toast(
                    'Enter positive side length and choose 2 different corners',
                  );
                  return;
                }
                final pA = _savedPoints[idxA];
                final pB = _savedPoints[idxB];
                final distM = ft / 3.280839895;

                final dLat = pB.latitude - pA.latitude;
                final dLon =
                    (pB.longitude - pA.longitude) *
                    cos(pA.latitude * pi / 180.0);
                final bearing = atan2(dLon, dLat);
                final turnAngle =
                    bearing + (turnRight ? (pi / 2.0) : (-pi / 2.0));

                final cosLatB = cos(
                  pB.latitude * pi / 180.0,
                ).abs().clamp(0.01, 1.0);
                final newLat =
                    (pB.latitude + (distM * cos(turnAngle)) / 111132.0).clamp(
                      -89.9,
                      89.9,
                    );
                final newLon =
                    (pB.longitude +
                            (distM * sin(turnAngle)) / (111320.0 * cosLatB))
                        .clamp(-179.9, 179.9);

                final target = LatLng(newLat, newLon);
                setState(() {
                  _cogoStakeTarget = target;
                  _cogoStakeLabel = 'COGO_PT';
                  _stakeIndex = null;
                  _toolNonce++;
                  _mapTool = 'stakeout';
                  _tabIndex = 2;
                });
                Navigator.pop(ctx);
                _speak('COGO target set.');
              },
              child: const Text('Stakeout'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMenuTile(
    IconData icon,
    Color color,
    String title,
    String subtitle,
    VoidCallback onTap,
  ) {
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
              Text(
                title,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 12.5,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 10, color: Colors.white60),
              ),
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

  Widget _gridOrList(List<Widget> items) => Padding(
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

  void _openImportSheet() {
    if (_projectLocked) {
      _showProjectLockedAlert();
      return;
    }
    showImportSheet(
      context,
      _layers,
      onLoaded: () => setState(() => _tabIndex = 2),
    );
  }

  Widget _buildProjectTab() {
    return _gridOrList([
      _buildMenuTile(
        Icons.add_location_alt,
        Colors.cyanAccent,
        'Create Survey',
        'New survey',
        _createSurvey,
      ),
      _buildMenuTile(
        Icons.folder_special,
        Colors.amberAccent,
        'Project Manager',
        _projectName,
        _openSurveyManager,
      ),
      _buildMenuTile(
        Icons.list_alt,
        Colors.pinkAccent,
        'Points Database',
        '${_savedPoints.length} points',
        _openPointsDatabase,
      ),
      _buildMenuTile(
        Icons.layers,
        Colors.deepPurpleAccent,
        'Import Map / CAD',
        '${_layers.layers.length} layers',
        _openImportSheet,
      ),
      _buildMenuTile(
        Icons.table_chart,
        Colors.greenAccent,
        'Export CSV',
        'Lat/Lon & UTM',
        _exportCsv,
      ),
      _buildMenuTile(
        Icons.architecture,
        Colors.orangeAccent,
        'Export AutoCAD DXF',
        'UTM 45N drawing',
        _exportDxf,
      ),
    ]);
  }

  Future<void> _selectBluetoothDevice() async {
    if (!await _ensureBtPermission()) return;
    final bonded = await _bluetooth.bondedDevices ?? [];
    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: bonded.isEmpty
            ? const Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'No paired devices. Pair the receiver in Android Bluetooth settings first.',
                ),
              )
            : ListView(
                shrinkWrap: true,
                children: [
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
                    child: Text(
                      'Paired Devices',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  for (final d in bonded)
                    ListTile(
                      leading: const Icon(Icons.bluetooth),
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
                    ),
                ],
              ),
      ),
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
                const Text(
                  'GNSS Receiver',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    ChoiceChip(
                      label: const Text('USB OTG'),
                      selected: _connMode == 'USB',
                      onSelected: _roverConnected
                          ? null
                          : (_) {
                              setState(() => _connMode = 'USB');
                              _saveSettings();
                            },
                    ),
                    const SizedBox(width: 10),
                    ChoiceChip(
                      label: const Text('Bluetooth'),
                      selected: _connMode == 'BT',
                      onSelected: _roverConnected
                          ? null
                          : (_) {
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
                    decoration: const InputDecoration(labelText: 'Baud rate'),
                    items:
                        const [
                              4800,
                              9600,
                              19200,
                              38400,
                              57600,
                              115200,
                              230400,
                              460800,
                              921600,
                            ]
                            .map(
                              (b) => DropdownMenuItem(
                                value: b,
                                child: Text('$b bps'),
                              ),
                            )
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
                    title: Text(
                      _btDeviceName.isEmpty
                          ? 'No device selected'
                          : '$_btDeviceName ($_btDeviceAddress)',
                    ),
                    trailing: ElevatedButton(
                      onPressed: _selectBluetoothDevice,
                      child: const Text('Select'),
                    ),
                  ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _roverConnected
                          ? const Color(0xFFFF1744)
                          : const Color(0xFF00FF41),
                      foregroundColor: _roverConnected
                          ? Colors.white
                          : Colors.black,
                      elevation: 6,
                      side: const BorderSide(color: Colors.white, width: 2),
                      minimumSize: const Size.fromHeight(58),
                      textStyle: const TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1,
                      ),
                    ),
                    onPressed: _toggleRoverConnection,
                    icon: Icon(
                      _roverConnected ? Icons.link_off : Icons.link,
                      size: 26,
                    ),
                    label: Text(
                      _roverConnected ? 'DISCONNECT ROVER' : 'CONNECT ROVER',
                    ),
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
                    const Text(
                      'CORS / NTRIP',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const Spacer(),
                    Flexible(
                      child: Text(
                        _ntripStatus,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: _ntripConnected
                              ? Colors.greenAccent
                              : Colors.orangeAccent,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
                TextField(
                  controller: _hostCtrl,
                  enabled: !_ntripWanted,
                  decoration: const InputDecoration(labelText: 'Host / IP'),
                ),
                TextField(
                  controller: _portCtrl,
                  enabled: !_ntripWanted,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Port'),
                ),
                TextField(
                  controller: _mountCtrl,
                  enabled: !_ntripWanted,
                  decoration: const InputDecoration(labelText: 'Mountpoint'),
                ),
                TextField(
                  controller: _userCtrl,
                  enabled: !_ntripWanted,
                  decoration: const InputDecoration(labelText: 'Username'),
                ),
                TextField(
                  controller: _passCtrl,
                  enabled: !_ntripWanted,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Password'),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _ntripWanted
                          ? const Color(0xFFFF1744)
                          : const Color(0xFFFFEA00),
                      foregroundColor: _ntripWanted
                          ? Colors.white
                          : Colors.black,
                      elevation: 6,
                      side: const BorderSide(color: Colors.white, width: 2),
                      minimumSize: const Size.fromHeight(58),
                      textStyle: const TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1,
                      ),
                    ),
                    onPressed: _toggleNtrip,
                    icon: Icon(
                      _ntripWanted ? Icons.stop_circle : Icons.cell_tower,
                      size: 26,
                    ),
                    label: Text(_ntripWanted ? 'STOP NTRIP' : 'START NTRIP'),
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
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(
                    Icons.record_voice_over,
                    color: Colors.cyanAccent,
                  ),
                  title: const Text(
                    'Voice Alerts (Female Voice)',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  subtitle: Text(
                    _speechEnabled
                        ? 'Active: $_activeVoiceName'
                        : 'Voice alerts muted',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                  value: _speechEnabled,
                  onChanged: (v) {
                    setState(() => _speechEnabled = v);
                    _saveSettings();
                    if (!v) {
                      unawaited(_tts.stop());
                    } else {
                      _speak('Voice alerts enabled.', force: true);
                    }
                  },
                ),
                const SizedBox(height: 6),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.cyanAccent,
                      side: const BorderSide(color: Colors.cyanAccent),
                      minimumSize: const Size.fromHeight(46),
                    ),
                    onPressed: _testVoice,
                    icon: const Icon(Icons.volume_up),
                    label: const Text(
                      'Test Voice',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        Card(
          color: const Color(0xFF263238),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFFFC107),
                  foregroundColor: Colors.black,
                  minimumSize: const Size.fromHeight(58),
                  side: const BorderSide(color: Colors.white, width: 2),
                  elevation: 7,
                  textStyle: const TextStyle(fontWeight: FontWeight.w900),
                ),
                onPressed: _requestBatteryOptimizationExemption,
                icon: const Icon(Icons.battery_charging_full, size: 26),
                label: const Text(
                  'Allow Background Run (Disable Battery Saver)',
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildToolsTab() {
    return _gridOrList([
      _buildMenuTile(
        Icons.crop_square,
        Colors.amberAccent,
        'COGO',
        '4th corner (90° offset)',
        _openCogo4thCornerDialog,
      ),
      _buildMenuTile(
        Icons.flag,
        Colors.orangeAccent,
        'Stakeout',
        'Navigate to point',
        () {
          if (_savedPoints.isEmpty) {
            _toast('No saved points');
          } else {
            _openPointsDatabase(pickForStakeout: true);
          }
        },
      ),
      _buildMenuTile(
        Icons.square_foot,
        Colors.greenAccent,
        'Area',
        'Polygon area',
        () => _activateTool('area'),
      ),
      _buildMenuTile(
        Icons.straighten,
        Colors.cyanAccent,
        'Live Lines',
        'Distance to last 5 points',
        () => _activateTool('rubber'),
      ),
    ]);
  }

  Widget _statusAction({
    required IconData icon,
    required String label,
    required Color color,
    required String tip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tip,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 24, color: color),
              Text(
                label,
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.bold,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _editCompanyName() async {
    final ctrl = TextEditingController(text: _companyName);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Company Name'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Company name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    setState(() => _companyName = name);
    _saveSettings();
  }

  @override
  void dispose() {
    unawaited(_tts.stop());
    _ntripWanted = false;
    _ntripRetry?.cancel();
    _layers.removeListener(_onLayersChanged);
    _layers.dispose();
    _watchdogTimer?.cancel();
    _phoneGpsSub?.cancel();
    _usbSub?.cancel();
    _usbPort?.close();
    _btSub?.cancel();
    _btConn?.dispose();
    _ntripSocket?.destroy();
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _mountCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qText = _qualityText(_fix.fixQuality);
    final qColor = _qualityColor(_fix.fixQuality);
    final corsColor = _ntripConnected
        ? Colors.greenAccent
        : _ntripWanted
        ? Colors.amberAccent
        : Colors.redAccent;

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
                  const Icon(
                    Icons.satellite_alt,
                    color: Colors.cyanAccent,
                    size: 38,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    _companyName,
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    _projectName,
                    style: const TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                ],
              ),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.grid_view, color: Colors.cyanAccent),
              title: const Text('Grid View'),
              value: _gridLayout,
              onChanged: (v) {
                setState(() => _gridLayout = v);
                _saveSettings();
              },
            ),
            SwitchListTile(
              secondary: const Icon(
                Icons.record_voice_over,
                color: Colors.amberAccent,
              ),
              title: const Text('Voice Alerts (Female)'),
              value: _speechEnabled,
              onChanged: (v) {
                setState(() => _speechEnabled = v);
                _saveSettings();
                if (!v) {
                  unawaited(_tts.stop());
                } else {
                  _speak('Voice alerts enabled.', force: true);
                }
              },
            ),
            SwitchListTile(
              secondary: const Icon(Icons.timeline, color: Colors.greenAccent),
              title: const Text('Track Recording'),
              subtitle: Text('${_track.length} track points'),
              value: _trackRecord,
              onChanged: (v) {
                setState(() => _trackRecord = v);
                _toast(
                  v ? 'Track recording started' : 'Track recording stopped',
                  seconds: 2,
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_sweep, color: Colors.redAccent),
              title: const Text('Clear Track'),
              enabled: _track.isNotEmpty && !_projectLocked,
              onTap: () {
                Navigator.pop(context);
                if (_projectLocked) {
                  _showProjectLockedAlert();
                  return;
                }
                setState(() => _track.clear());
                _toast('Track cleared', seconds: 2);
              },
            ),
            ListTile(
              leading: const Icon(Icons.business, color: Colors.white70),
              title: const Text('Company Name'),
              onTap: () {
                Navigator.pop(context);
                _editCompanyName();
              },
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.info_outline, color: Colors.white70),
              title: const Text('About'),
              subtitle: const Text('M.F PLUS RTK Survey v2.4 (UTM 45N)'),
              onTap: () {
                Navigator.pop(context);
                showAboutDialog(
                  context: context,
                  applicationName: 'M.F PLUS RTK Survey',
                  applicationVersion: '2.4.0',
                  children: const [
                    Text(
                      'RTK GNSS land survey system.\nCoordinate system: WGS84 / UTM Zone 45N.',
                    ),
                  ],
                );
              },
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
                  color: qColor,
                  fontWeight: FontWeight.bold,
                  fontSize: 10.5,
                ),
              ),
            ),
            const SizedBox(width: 6),
            const Icon(Icons.satellite_alt, size: 17, color: Colors.white),
            const SizedBox(width: 2),
            Text(
              '${_fix.sats}',
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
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
          _statusAction(
            icon: _roverConnected ? Icons.sensors : Icons.sensors_off,
            label: 'ROVER',
            color: _roverConnected ? Colors.greenAccent : Colors.redAccent,
            tip: _roverConnected ? 'Disconnect Rover' : 'Connect Rover',
            onTap: _toggleRoverConnection,
          ),
          _statusAction(
            icon: Icons.cell_tower,
            label: 'CORS',
            color: corsColor,
            tip: _ntripWanted ? 'Stop NTRIP' : 'Start NTRIP',
            onTap: _toggleNtrip,
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: IndexedStack(
        index: _tabIndex,
        children: [
          _buildProjectTab(),
          _buildDeviceTab(),
          MapPage(
            fix: _fix,
            projectLocked: _projectLocked,
            savedPoints: _savedPoints,
            savedNames: _savedNames,
            trackPoints: _track,
            layers: _layers,
            initialTool: _mapTool,
            toolNonce: _toolNonce,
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
            icon: Icon(Icons.settings_input_antenna),
            label: 'Device',
          ),
          BottomNavigationBarItem(icon: Icon(Icons.map), label: 'Survey'),
          BottomNavigationBarItem(icon: Icon(Icons.handyman), label: 'Tools'),
        ],
      ),
    );
  }
}