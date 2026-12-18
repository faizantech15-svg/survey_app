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
  final GlobalKey<MapPageState> _mapKey = GlobalKey<MapPageState>();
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
  String _trackName = 'Track 1';
  String _trackRemarks = '';
  double _trackMinDistance = 0.5;
  int _trackMinSeconds = 0;
  double _trackMinAccuracy = 99.9;
  Color _trackColor = Colors.greenAccent;
  DateTime? _lastTrackPointAt;
  String _companyName = 'M.F PLUS';
  String _projectName = 'Bihar_Survey_Project';
  bool _projectLocked = false;

  String _connMode = 'USB';
  int _baudRate = 460800;
  final TextEditingController _instrumentHeightCtrl =
      TextEditingController(text: '0.000');
  int _usbDeviceCount = 0;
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
  final List<Map<String, String>> _corsProfiles = [];
  String? _selectedCorsProfile;

  GnssFix _fix = GnssFix();
  final Map<String, _SatelliteSignal> _satelliteSignals = {};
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
      _trackColor = Color(
        prefs.getInt('track_color') ?? Colors.greenAccent.value,
      );
      _layers.trackColor = _trackColor;
      _instrumentHeightCtrl.text =
          prefs.getString('instrument_height') ?? '0.000';
      _btDeviceName = prefs.getString('bt_name') ?? '';
      _btDeviceAddress = prefs.getString('bt_addr') ?? '';

      _hostCtrl.text = prefs.getString('ntrip_host') ?? '103.205.244.106';
      _portCtrl.text = prefs.getString('ntrip_port') ?? '2101';
      _mountCtrl.text = prefs.getString('ntrip_mount') ?? 'RTCM32_GREC';
      _userCtrl.text = prefs.getString('ntrip_user') ?? '';
      _passCtrl.text = prefs.getString('ntrip_pass') ?? '';
      final savedProfiles = prefs.getString('cors_profiles');
      if (savedProfiles != null) {
        try {
          final decoded = jsonDecode(savedProfiles);
          if (decoded is List) {
            _corsProfiles
              ..clear()
              ..addAll(
                decoded.whereType<Map>().map(
                  (entry) => entry.map(
                    (key, value) => MapEntry(key.toString(), value.toString()),
                  ),
                ),
              );
          }
        } on FormatException {
          _corsProfiles.clear();
        }
      }
      _selectedCorsProfile = prefs.getString('cors_profile_selected');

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
    await prefs.setInt('track_color', _trackColor.value);
    await prefs.setString('instrument_height', _instrumentHeightCtrl.text);
    await prefs.setString('bt_name', _btDeviceName);
    await prefs.setString('bt_addr', _btDeviceAddress);
    await prefs.setString('ntrip_host', _hostCtrl.text.trim());
    await prefs.setString('ntrip_port', _portCtrl.text.trim());
    await prefs.setString('ntrip_mount', _mountCtrl.text.trim());
    await prefs.setString('ntrip_user', _userCtrl.text.trim());
    await prefs.setString('ntrip_pass', _passCtrl.text.trim());
    await prefs.setString('cors_profiles', jsonEncode(_corsProfiles));
    if (_selectedCorsProfile != null) {
      await prefs.setString('cors_profile_selected', _selectedCorsProfile!);
    }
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
    if (!_trackRecord ||
        f.lat == null ||
        f.lon == null ||
        f.fixQuality == 0 ||
        f.hAcc > _trackMinAccuracy) {
      return;
    }
    final now = DateTime.now();
    if (_lastTrackPointAt != null &&
        now.difference(_lastTrackPointAt!).inSeconds < _trackMinSeconds) {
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
      if (d < _trackMinDistance) return;
    }
    _track.add(p);
    _lastTrackPointAt = now;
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
      if (line.contains('GSV')) _updateSatelliteSignals(line);
      final updated = _nmea.parseLine(line);
      if (updated == null || !mounted) continue;
      _recordTrack(updated);
      _handleFixQualityTransition(updated.fixQuality);
      setState(() => _fix = updated);
      if (line.contains('GGA')) _forwardGga(line);
    }
  }

  void _updateSatelliteSignals(String line) {
    final fields = line.substring(1).split(',');
    final talker = fields.first.length >= 2
        ? fields.first.substring(0, 2)
        : fields.first;
    if (fields.length > 2 && fields[2] == '1') {
      _satelliteSignals.removeWhere((_, signal) => signal.talker == talker);
    }
    for (var i = 4; i + 3 < fields.length; i += 4) {
      final id = int.tryParse(fields[i]);
      final elevation = int.tryParse(fields[i + 1]);
      final azimuth = int.tryParse(fields[i + 2]);
      final snr = int.tryParse(fields[i + 3]);
      if (id == null || elevation == null || azimuth == null || snr == null) {
        continue;
      }
      _satelliteSignals['$talker:$id'] = _SatelliteSignal(
        talker: talker,
        id: id,
        elevation: elevation.clamp(0, 90).toInt(),
        azimuth: azimuth % 360,
        snr: snr.clamp(0, 99).toInt(),
      );
    }
    if (mounted) setState(() {});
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
        return Colors.orangeAccent;
      case 1:
        return Colors.lightBlueAccent;
      default:
        return Colors.redAccent;
    }
  }

  Color _liveFixColor() {
    if (_roverConnected) return _qualityColor(_fix.fixQuality);
    if (_usingInternalGps && _fix.fixQuality == 1) {
      return Colors.lightBlueAccent;
    }
    return Colors.redAccent;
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

  Widget _compactStatusButton(
    IconData icon,
    Color color,
    VoidCallback onTap,
    String label,
  ) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: color),
            const SizedBox(width: 2),
            Text(
              label,
              style: TextStyle(
                color: color,
                fontSize: 9,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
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
    _instrumentHeightCtrl.dispose();
    super.dispose();
  }

  Future<void> _refreshGnssDevices(StateSetter updateDialog) async {
    try {
      if (_connMode == 'USB') {
        final devices = await UsbSerial.listDevices();
        if (!mounted) return;
        updateDialog(() => _usbDeviceCount = devices.length);
        _toast(
          devices.isEmpty
              ? 'No USB receiver detected'
              : '${devices.length} USB device(s) found',
          seconds: 2,
        );
      } else {
        await _selectBluetoothDevice();
        if (mounted) updateDialog(() {});
      }
    } catch (e) {
      _toast('Device scan error: $e');
    }
  }

  Future<void> _showGnssConnectionDialog() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, updateDialog) => AlertDialog(
          title: Row(
            children: [
              Icon(Icons.sensors, color: _liveFixColor()),
              const SizedBox(width: 8),
              const Expanded(child: Text('GNSS Connection')),
              IconButton(
                tooltip: 'Refresh devices',
                onPressed: () => _refreshGnssDevices(updateDialog),
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          content: SizedBox(
            width: 360,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.58,
              ),
              child: ListView(
                shrinkWrap: true,
                children: [
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'USB', label: Text('USB Serial')),
                      ButtonSegment(value: 'BT', label: Text('Bluetooth')),
                    ],
                    selected: {_connMode},
                    onSelectionChanged: _roverConnected
                        ? null
                        : (value) {
                            setState(() => _connMode = value.first);
                            _saveSettings();
                            updateDialog(() {});
                          },
                  ),
                  const SizedBox(height: 8),
                  if (_connMode == 'USB')
                    DropdownButtonFormField<int>(
                      value: _baudRate,
                      isDense: true,
                      decoration: const InputDecoration(
                        labelText: 'Baud rate',
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                      ),
                      items: const [
                        9600,
                        19200,
                        38400,
                        57600,
                        115200,
                        230400,
                        460800,
                        921600,
                      ].map((baud) {
                        return DropdownMenuItem(
                          value: baud,
                          child: Text('$baud bps'),
                        );
                      }).toList(),
                      onChanged: (value) {
                        if (value == null) return;
                        setState(() => _baudRate = value);
                        _saveSettings();
                        updateDialog(() {});
                      },
                    )
                  else
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.bluetooth),
                      title: Text(
                        _btDeviceName.isEmpty
                            ? 'No paired receiver selected'
                            : _btDeviceName,
                      ),
                      subtitle: Text(
                        _btDeviceAddress.isEmpty
                            ? 'Pair receiver in Android settings'
                            : _btDeviceAddress,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: TextButton(
                        onPressed: _selectBluetoothDevice,
                        child: const Text('Select'),
                      ),
                    ),
                  TextField(
                    controller: _instrumentHeightCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Instrument height (m)',
                      isDense: true,
                    ),
                    onChanged: (_) => _saveSettings(),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _connMode == 'USB'
                        ? 'USB devices found: $_usbDeviceCount'
                        : _btDeviceName.isEmpty
                            ? 'Bluetooth device: not selected'
                            : 'Device: $_btDeviceName',
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Status: ${_roverConnected ? 'Connected' : _usingInternalGps ? 'Phone GPS fallback' : 'Disconnected'}',
                    style: TextStyle(
                      color: _liveFixColor(),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close'),
            ),
            FilledButton(
              onPressed: () async {
                await _toggleRoverConnection();
                if (mounted) updateDialog(() {});
              },
              child: Text(_roverConnected ? 'Disconnect' : 'Connect'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _editCorsProfile({int? index}) async {
    final old = index == null ? null : _corsProfiles[index];
    final name = TextEditingController(text: old?['name'] ?? '');
    final host = TextEditingController(text: old?['host'] ?? _hostCtrl.text);
    final port = TextEditingController(text: old?['port'] ?? _portCtrl.text);
    final mount = TextEditingController(
      text: old?['mount'] ?? _mountCtrl.text,
    );
    final user = TextEditingController(text: old?['user'] ?? _userCtrl.text);
    final pass = TextEditingController(text: old?['pass'] ?? _passCtrl.text);
    final save = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(index == null ? 'New CORS Profile' : 'Edit CORS Profile'),
        content: SizedBox(
          width: 360,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final entry in [
                  (name, 'Profile name'),
                  (host, 'Host / IP'),
                  (port, 'Port'),
                  (mount, 'Mountpoint'),
                  (user, 'Username'),
                  (pass, 'Password'),
                ])
                  TextField(
                    controller: entry.$1,
                    obscureText: entry.$2 == 'Password',
                    keyboardType: entry.$2 == 'Port'
                        ? TextInputType.number
                        : TextInputType.text,
                    decoration: InputDecoration(
                      labelText: entry.$2,
                      isDense: true,
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (save == true && name.text.trim().isNotEmpty) {
      final profile = <String, String>{
        'name': name.text.trim(),
        'host': host.text.trim(),
        'port': port.text.trim(),
        'mount': mount.text.trim(),
        'user': user.text.trim(),
        'pass': pass.text,
      };
      setState(() {
        if (index == null) {
          _corsProfiles.add(profile);
        } else {
          _corsProfiles[index] = profile;
        }
        _selectedCorsProfile = profile['name'];
        _applyCorsProfile(profile);
      });
      await _saveSettings();
    }
    name.dispose();
    host.dispose();
    port.dispose();
    mount.dispose();
    user.dispose();
    pass.dispose();
  }

  void _applyCorsProfile(Map<String, String> profile) {
    _hostCtrl.text = profile['host'] ?? '';
    _portCtrl.text = profile['port'] ?? '2101';
    _mountCtrl.text = profile['mount'] ?? '';
    _userCtrl.text = profile['user'] ?? '';
    _passCtrl.text = profile['pass'] ?? '';
  }

  Future<void> _showCorsDialog() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, updateDialog) => AlertDialog(
          title: Row(
            children: [
              Icon(
                Icons.cloud,
                color: _ntripConnected
                    ? Colors.greenAccent
                    : _ntripWanted
                        ? Colors.orangeAccent
                        : Colors.redAccent,
              ),
              const SizedBox(width: 8),
              const Expanded(child: Text('NTRIP Client')),
              IconButton(
                tooltip: 'Add profile',
                onPressed: () async {
                  await _editCorsProfile();
                  updateDialog(() {});
                },
                icon: const Icon(Icons.add),
              ),
            ],
          ),
          content: SizedBox(
            width: 370,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.62,
              ),
              child: ListView(
                shrinkWrap: true,
                children: [
                  if (_corsProfiles.isNotEmpty)
                    for (var i = 0; i < _corsProfiles.length; i++)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        selected: _selectedCorsProfile ==
                            _corsProfiles[i]['name'],
                        title: Text(_corsProfiles[i]['name'] ?? 'CORS'),
                        subtitle: Text(
                          '${_corsProfiles[i]['host'] ?? ''}:${_corsProfiles[i]['port'] ?? ''} / ${_corsProfiles[i]['mount'] ?? ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: _ntripWanted
                            ? null
                            : () {
                                setState(() {
                                  _selectedCorsProfile =
                                      _corsProfiles[i]['name'];
                                  _applyCorsProfile(_corsProfiles[i]);
                                });
                                _saveSettings();
                                updateDialog(() {});
                              },
                        trailing: Wrap(
                          spacing: 0,
                          children: [
                            IconButton(
                              tooltip: 'Edit profile',
                              icon: const Icon(Icons.edit, size: 18),
                              onPressed: _ntripWanted
                                  ? null
                                  : () async {
                                      await _editCorsProfile(index: i);
                                      updateDialog(() {});
                                    },
                            ),
                            IconButton(
                              tooltip: 'Delete profile',
                              icon: const Icon(
                                Icons.delete_outline,
                                size: 18,
                                color: Colors.redAccent,
                              ),
                              onPressed: _ntripWanted
                                  ? null
                                  : () {
                                      final deletedName =
                                          _corsProfiles[i]['name'];
                                      setState(() {
                                        _corsProfiles.removeAt(i);
                                        if (_selectedCorsProfile ==
                                            deletedName) {
                                          _selectedCorsProfile = null;
                                        }
                                      });
                                      _saveSettings();
                                      updateDialog(() {});
                                    },
                            ),
                          ],
                        ),
                      ),
                  const Divider(),
                  TextField(
                    controller: _hostCtrl,
                    enabled: !_ntripWanted,
                    decoration: const InputDecoration(
                      labelText: 'Host / IP',
                      isDense: true,
                    ),
                  ),
                  TextField(
                    controller: _portCtrl,
                    enabled: !_ntripWanted,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Port',
                      isDense: true,
                    ),
                  ),
                  TextField(
                    controller: _mountCtrl,
                    enabled: !_ntripWanted,
                    decoration: const InputDecoration(
                      labelText: 'Mountpoint',
                      isDense: true,
                    ),
                  ),
                  TextField(
                    controller: _userCtrl,
                    enabled: !_ntripWanted,
                    decoration: const InputDecoration(
                      labelText: 'Username',
                      isDense: true,
                    ),
                  ),
                  TextField(
                    controller: _passCtrl,
                    enabled: !_ntripWanted,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Password',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _ntripStatus,
                    style: TextStyle(
                      color: _ntripConnected
                          ? Colors.greenAccent
                          : Colors.orangeAccent,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close'),
            ),
            FilledButton(
              onPressed: () async {
                await _toggleNtrip();
                if (mounted) updateDialog(() {});
              },
              child: Text(_ntripWanted ? 'Disconnect' : 'Connect'),
            ),
          ],
        ),
      ),
    );
  }

  String _formatLocation(double? value, {int decimals = 7}) =>
      value == null || !value.isFinite ? '—' : value.toStringAsFixed(decimals);

  String _fixLabel(int quality) {
    switch (quality) {
      case 4:
        return 'FIXED';
      case 5:
        return 'FLOAT';
      case 2:
        return 'DGPS';
      case 1:
        return 'SINGLE';
      default:
        return 'NO FIX';
    }
  }

  Widget _statusLine(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      children: [
        Expanded(
          child: Text(label, style: const TextStyle(color: Colors.white60)),
        ),
        Flexible(
          child: Text(
            value,
            textAlign: TextAlign.right,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
      ],
    ),
  );

  Future<void> _showSkyplotDialog() async {
    final lat = _fix.lat;
    final lon = _fix.lon;
    final utm = lat == null || lon == null
        ? null
        : SurveyUnits.latLonToUtm45N(lat, lon);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Skyplot'),
        content: SizedBox(
          width: 340,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _statusLine('UTC Time', _fix.utcTime.isEmpty ? '—' : _fix.utcTime),
                _statusLine(
                  'Lat / Lon',
                  '${_formatLocation(lat)}, ${_formatLocation(lon)}',
                ),
                _statusLine(
                  'UTM 45N X / Y',
                  utm == null
                      ? '—'
                      : '${utm[1].toStringAsFixed(3)} / ${utm[0].toStringAsFixed(3)} m',
                ),
                _statusLine('Ortho Ht', '${_formatLocation(_fix.alt, decimals: 3)} m'),
                _statusLine('PDOP / HDOP / VDOP', '— / ${_fmtAcc(_fix.hdop)} / —'),
                _statusLine(
                  'Accuracy',
                  'H ${_fmtAcc(_fix.hAcc)} m · V ${_fmtAcc(_fix.vAcc)} m',
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: 174,
                  height: 174,
                  child: CustomPaint(
                    painter: _SkyplotPainter(_satelliteSignals.values.toList()),
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Azimuth / elevation radar',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 10, color: Colors.white54),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  height: 55,
                  child: CustomPaint(
                    painter: _SignalBarsPainter(
                      _satelliteSignals.values.toList(),
                    ),
                    child: const SizedBox.expand(),
                  ),
                ),
                Text(
                  'Satellite SNR (dB-Hz)',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 10, color: Colors.white54),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _showGnssStatusDialog() async {
    final lat = _fix.lat;
    final lon = _fix.lon;
    final utm = lat == null || lon == null
        ? null
        : SurveyUnits.latLonToUtm45N(lat, lon);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('GNSS Status'),
        content: SizedBox(
          width: 340,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _statusLine(
                  'Location Source',
                  _usingInternalGps ? 'Phone GPS' : _roverConnected ? 'GNSS Receiver' : 'Disconnected',
                ),
                _statusLine('Fix Type', _fixLabel(_fix.fixQuality)),
                _statusLine(
                  'Date / Time',
                  '${DateTime.now().toLocal().toString().split('.').first} / ${_fix.utcTime}',
                ),
                _statusLine(
                  'Lat / Lon',
                  '${_formatLocation(lat)}, ${_formatLocation(lon)}',
                ),
                _statusLine(
                  'UTM Zone 45N',
                  utm == null
                      ? '—'
                      : 'X ${utm[1].toStringAsFixed(3)} · Y ${utm[0].toStringAsFixed(3)} m',
                ),
                _statusLine(
                  'Ellipsoidal / MSL Height',
                  '— / ${_formatLocation(_fix.alt, decimals: 3)} m',
                ),
                _statusLine('Speed / Bearing', '— / —'),
                _statusLine('Satellites', '${_fix.sats}'),
                _statusLine('PDOP / HDOP / VDOP', '— / ${_fmtAcc(_fix.hdop)} / —'),
                _statusLine(
                  'Accuracy H / V',
                  '${_fmtAcc(_fix.hAcc)} / ${_fmtAcc(_fix.vAcc)} m',
                ),
                _statusLine(
                  'Age of Differential',
                  _ntripConnected ? 'Streaming (age unavailable)' : '—',
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _showFeatureDialog() async {
    final remarks = TextEditingController();
    var featureType = 'Point';
    var averageSeconds = 1;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, updateDialog) => AlertDialog(
          title: const Text('Record Feature'),
          content: SizedBox(
            width: 350,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    value: _layers.layers.isEmpty
                        ? 'Survey Points'
                        : _layers.layers.last.name,
                    decoration: const InputDecoration(
                      labelText: 'Layer',
                      isDense: true,
                    ),
                    items: [
                      const DropdownMenuItem(
                        value: 'Survey Points',
                        child: Text('Survey Points'),
                      ),
                      ..._layers.layers.map(
                        (layer) => DropdownMenuItem(
                          value: layer.name,
                          child: Text(
                            layer.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                    onChanged: (_) {},
                  ),
                  DropdownButtonFormField<String>(
                    value: featureType,
                    decoration: const InputDecoration(
                      labelText: 'Feature type',
                      isDense: true,
                    ),
                    items: const ['Point', 'Line', 'Polygon']
                        .map(
                          (type) => DropdownMenuItem(
                            value: type,
                            child: Text(type),
                          ),
                        )
                        .toList(),
                    onChanged: (value) {
                      if (value != null) updateDialog(() => featureType = value);
                    },
                  ),
                  _statusLine('Next Point ID', _nextName('P')),
                  _statusLine(
                    'UTM 45N',
                    _fix.lat == null || _fix.lon == null
                        ? '—'
                        : SurveyUnits.latLonToUtm45N(
                            _fix.lat!,
                            _fix.lon!,
                          ).reversed.map((v) => v.toStringAsFixed(3)).join(', '),
                  ),
                  _statusLine('Accuracy', '${_fmtAcc(_fix.hAcc)} m'),
                  DropdownButtonFormField<int>(
                    value: averageSeconds,
                    decoration: const InputDecoration(
                      labelText: 'Averaging',
                      isDense: true,
                    ),
                    items: const [1, 5, 10, 30]
                        .map(
                          (seconds) => DropdownMenuItem(
                            value: seconds,
                            child: Text('$seconds seconds'),
                          ),
                        )
                        .toList(),
                    onChanged: (value) {
                      if (value != null) {
                        updateDialog(() => averageSeconds = value);
                      }
                    },
                  ),
                  TextField(
                    controller: remarks,
                    decoration: const InputDecoration(
                      labelText: 'Remarks',
                      isDense: true,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton.icon(
              onPressed: featureType == 'Point'
                  ? () {
                      Navigator.pop(ctx);
                      _recordCurrentPoint();
                    }
                  : null,
              icon: const Icon(Icons.save, size: 18),
              label: const Text('Save +'),
            ),
          ],
        ),
      ),
    );
    remarks.dispose();
  }

  Future<void> _showTrackDialog() async {
    final name = TextEditingController(text: _trackName);
    final remarks = TextEditingController(text: _trackRemarks);
    final minDist = TextEditingController(
      text: _trackMinDistance.toStringAsFixed(1),
    );
    final minTime = TextEditingController(text: '$_trackMinSeconds');
    final minAccuracy = TextEditingController(
      text: _trackMinAccuracy.toStringAsFixed(1),
    );
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, updateDialog) => AlertDialog(
          title: const Text('Record Track'),
          content: SizedBox(
            width: 350,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: name,
                    decoration: const InputDecoration(
                      labelText: 'Track name',
                      isDense: true,
                    ),
                  ),
                  TextField(
                    controller: remarks,
                    decoration: const InputDecoration(
                      labelText: 'Remarks',
                      isDense: true,
                    ),
                  ),
                  DropdownButtonFormField<Color>(
                    value: _trackColor,
                    decoration: const InputDecoration(
                      labelText: 'Color',
                      isDense: true,
                    ),
                    items: const [
                      (Colors.greenAccent, 'Green'),
                      (Colors.cyanAccent, 'Cyan'),
                      (Colors.orangeAccent, 'Orange'),
                      (Colors.pinkAccent, 'Pink'),
                    ].map((entry) {
                      return DropdownMenuItem(
                        value: entry.$1,
                        child: Text(entry.$2),
                      );
                    }).toList(),
                    onChanged: (value) {
                      if (value == null) return;
                      setState(() {
                        _trackColor = value;
                        _layers.trackColor = value;
                        _layers.changed();
                      });
                      _saveSettings();
                      updateDialog(() {});
                    },
                  ),
                  TextField(
                    controller: minDist,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Min distance (m)',
                      isDense: true,
                    ),
                  ),
                  TextField(
                    controller: minTime,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Min time (seconds)',
                      isDense: true,
                    ),
                  ),
                  TextField(
                    controller: minAccuracy,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Max accuracy (m)',
                      isDense: true,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close'),
            ),
            FilledButton(
              onPressed: () {
                final distance = double.tryParse(minDist.text);
                final time = int.tryParse(minTime.text);
                final accuracy = double.tryParse(minAccuracy.text);
                if (distance == null ||
                    !distance.isFinite ||
                    distance < 0 ||
                    time == null ||
                    time < 0 ||
                    accuracy == null ||
                    !accuracy.isFinite ||
                    accuracy <= 0 ||
                    name.text.trim().isEmpty) {
                  _toast('Enter valid track settings');
                  return;
                }
                setState(() {
                  _trackName = name.text.trim();
                  _trackRemarks = remarks.text.trim();
                  _trackMinDistance = distance;
                  _trackMinSeconds = time;
                  _trackMinAccuracy = accuracy;
                  _layers.trackColor = _trackColor;
                  _trackRecord = !_trackRecord;
                  _lastTrackPointAt = null;
                });
                Navigator.pop(ctx);
                _toast(
                  _trackRecord ? 'Track recording started' : 'Track stopped',
                  seconds: 2,
                );
              },
              child: Text(_trackRecord ? 'Stop' : 'Start'),
            ),
          ],
        ),
      ),
    );
    name.dispose();
    remarks.dispose();
    minDist.dispose();
    minTime.dispose();
    minAccuracy.dispose();
  }

  void _openMapMenu(String value) {
    switch (value) {
      case 'import':
        _mapKey.currentState?.openImportMenu();
        break;
      case 'distance':
        _mapKey.currentState?.activateTool('dist');
        break;
      case 'area':
        _mapKey.currentState?.activateTool('area');
        break;
      case 'points':
        _openPointsDatabase();
        break;
      case 'project':
        setState(() => _tabIndex = 0);
        break;
      case 'device':
        setState(() => _tabIndex = 1);
        break;
      case 'tools':
        setState(() => _tabIndex = 3);
        break;
      case 'survey':
        setState(() => _tabIndex = 2);
        break;
    }
  }


  @override
  Widget build(BuildContext context) {
    final qColor = _liveFixColor();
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
        title: Text(
          _projectName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        actions: [
          IconButton(
            tooltip: 'Layers',
            visualDensity: VisualDensity.compact,
            onPressed: () => _mapKey.currentState?.openCompactLayersDialog(),
            icon: const Icon(Icons.layers),
          ),
          PopupMenuButton<String>(
            tooltip: 'Record',
            onSelected: (value) {
              if (value == 'feature') _showFeatureDialog();
              if (value == 'track') _showTrackDialog();
            },
            itemBuilder: (context) => const [
              PopupMenuItem(
                value: 'feature',
                child: ListTile(
                  dense: true,
                  leading: Icon(Icons.add_location_alt),
                  title: Text('Record Feature'),
                ),
              ),
              PopupMenuItem(
                value: 'track',
                child: ListTile(
                  dense: true,
                  leading: Icon(Icons.route),
                  title: Text('Record Track'),
                ),
              ),
            ],
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  Icon(Icons.fiber_manual_record, color: Colors.redAccent, size: 13),
                  SizedBox(width: 3),
                  Text(
                    'REC',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
                  ),
                ],
              ),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'More options',
            onSelected: _openMapMenu,
            itemBuilder: (context) => const [
              PopupMenuItem(value: 'import', child: Text('Import map / CAD')),
              PopupMenuItem(value: 'distance', child: Text('Measure distance')),
              PopupMenuItem(value: 'area', child: Text('Measure area')),
              PopupMenuDivider(),
              PopupMenuItem(value: 'points', child: Text('Points database')),
              PopupMenuItem(value: 'project', child: Text('Project')),
              PopupMenuItem(value: 'device', child: Text('GNSS device')),
              PopupMenuItem(value: 'tools', child: Text('Survey tools')),
              PopupMenuItem(value: 'survey', child: Text('Survey map')),
            ],
          ),
          const SizedBox(width: 4),
        ],
        bottom: _tabIndex == 2
            ? PreferredSize(
                preferredSize: const Size.fromHeight(34),
                child: Container(
                  height: 34,
                  color: const Color(0xFF101722),
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Row(
                    children: [
                      _compactStatusButton(
                        Icons.sensors,
                        _liveFixColor(),
                        _showGnssConnectionDialog,
                        'GNSS',
                      ),
                      _compactStatusButton(
                        Icons.cloud,
                        corsColor,
                        _showCorsDialog,
                        'CORS',
                      ),
                      Expanded(
                        child: InkWell(
                          onTap: _showSkyplotDialog,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.satellite_alt, size: 16, color: qColor),
                              const SizedBox(width: 3),
                              Flexible(
                                child: Text(
                                  '${_satelliteSignals.length}(${_fix.sats}) ${_fixLabel(_fix.fixQuality)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: qColor,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      InkWell(
                        onTap: _showGnssStatusDialog,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 5),
                          child: Text(
                            'ΔH ${(_fix.hAcc * 3.280839895).toStringAsFixed(1)}′  ΔV ${(_fix.vAcc * 3.280839895).toStringAsFixed(1)}′',
                            maxLines: 1,
                            style: const TextStyle(
                              color: Colors.cyanAccent,
                              fontSize: 9,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              )
            : null,
      ),
      body: IndexedStack(
        index: _tabIndex,
        children: [
          _buildProjectTab(),
          _buildDeviceTab(),
          MapPage(
            key: _mapKey,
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
      bottomNavigationBar: _tabIndex == 2
          ? null
          : BottomNavigationBar(
              currentIndex: _tabIndex,
              onTap: (i) => setState(() => _tabIndex = i),
              type: BottomNavigationBarType.fixed,
              backgroundColor: const Color(0xFF151C28),
              selectedItemColor: Colors.cyanAccent,
              unselectedItemColor: Colors.white60,
              items: const [
                BottomNavigationBarItem(
                  icon: Icon(Icons.folder),
                  label: 'Project',
                ),
                BottomNavigationBarItem(
                  icon: Icon(Icons.settings_input_antenna),
                  label: 'Device',
                ),
                BottomNavigationBarItem(
                  icon: Icon(Icons.map),
                  label: 'Survey',
                ),
                BottomNavigationBarItem(
                  icon: Icon(Icons.handyman),
                  label: 'Tools',
                ),
              ],
            ),
    );
  }
}

class _SatelliteSignal {
  const _SatelliteSignal({
    required this.talker,
    required this.id,
    required this.elevation,
    required this.azimuth,
    required this.snr,
  });

  final String talker;
  final int id;
  final int elevation;
  final int azimuth;
  final int snr;
}

class _SkyplotPainter extends CustomPainter {
  _SkyplotPainter(this.satellites);

  final List<_SatelliteSignal> satellites;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.shortestSide * 0.46;
    final grid = Paint()
      ..color = Colors.white38
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final fraction in [1.0, 0.66, 0.33]) {
      canvas.drawCircle(center, radius * fraction, grid);
    }
    canvas.drawLine(
      Offset(center.dx - radius, center.dy),
      Offset(center.dx + radius, center.dy),
      grid,
    );
    canvas.drawLine(
      Offset(center.dx, center.dy - radius),
      Offset(center.dx, center.dy + radius),
      grid,
    );
    final labels = ['N', 'E', 'S', 'W'];
    final positions = [
      Offset(center.dx - 4, center.dy - radius - 14),
      Offset(center.dx + radius + 3, center.dy - 5),
      Offset(center.dx - 3, center.dy + radius + 3),
      Offset(center.dx - radius - 14, center.dy - 5),
    ];
    for (var i = 0; i < labels.length; i++) {
      final text = TextPainter(
        text: TextSpan(
          text: labels[i],
          style: const TextStyle(fontSize: 10, color: Colors.white70),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      text.paint(canvas, positions[i]);
    }
    for (final satellite in satellites) {
      final angle = satellite.azimuth * math.pi / 180;
      final distance = radius * (1 - satellite.elevation / 90);
      final point = Offset(
        center.dx + distance * math.sin(angle),
        center.dy - distance * math.cos(angle),
      );
      final marker = Paint()
        ..color = satellite.snr >= 35
            ? Colors.greenAccent
            : satellite.snr >= 25
                ? Colors.orangeAccent
                : Colors.lightBlueAccent;
      canvas.drawCircle(point, 4, marker);
    }
  }

  @override
  bool shouldRepaint(covariant _SkyplotPainter oldDelegate) =>
      satellites != oldDelegate.satellites;
}

class _SignalBarsPainter extends CustomPainter {
  _SignalBarsPainter(this.satellites);

  final List<_SatelliteSignal> satellites;

  @override
  void paint(Canvas canvas, Size size) {
    final count = satellites.length.clamp(1, 16);
    final gap = 4.0;
    final barWidth = (size.width - gap * (count - 1)) / count;
    for (var i = 0; i < count; i++) {
      final satellite = satellites.isEmpty ? null : satellites[i];
      final height = satellite == null
          ? 0.0
          : (satellite.snr / 60 * (size.height - 6))
              .clamp(2, size.height - 6)
              .toDouble();
      final paint = Paint()
        ..color = satellite == null
            ? Colors.white24
            : satellite.snr >= 35
                ? Colors.greenAccent
                : satellite.snr >= 25
                    ? Colors.orangeAccent
                    : Colors.lightBlueAccent;
      canvas.drawRect(
        Rect.fromLTWH(
          i * (barWidth + gap),
          size.height - 3 - height,
          barWidth,
          height,
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SignalBarsPainter oldDelegate) =>
      satellites != oldDelegate.satellites;
}
