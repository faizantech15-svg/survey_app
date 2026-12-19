import 'dart:math';
import 'dart:math' as math;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_classic/flutter_blue_classic.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:usb_serial/usb_serial.dart';

import 'bhu_meter.dart';
import 'map_page.dart';
import 'nmea.dart';
import 'ntrip.dart';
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
  bool _bhuMeterActive = false;
  bool _gridLayout = true;
  bool _speechEnabled = true;
  bool _ttsReady = false;
  int _ttsInitGeneration = 0;
  String _voiceGender = 'female';
  String _activeVoiceName = 'Auto English (en-IN / en-US)';
  String _lastSpokenText = '';
  DateTime _lastSpokenAt = DateTime.fromMillisecondsSinceEpoch(0);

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
  DateTime? _lastGgaPacketTime;
  DateTime? _lastGsaPacketTime;
  DateTime? _lastGstPacketTime;
  DateTime? _lastCorrectionPacketTime;
  final GnssQualityEngine _gnssQualityEngine = GnssQualityEngine();
  Timer? _watchdogTimer;
  StreamSubscription<Position>? _phoneGpsSub;
  final StreamController<List<String>> _nmeaLineStream =
      StreamController<List<String>>.broadcast();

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
  final Map<String, _SatelliteSignal> _phoneSatelliteSignals = {};
  final Map<String, Set<int>> _usedSatellitesByTalker = {};
  StreamSubscription<dynamic>? _phoneGnssStatusSub;
  StateSetter? _skyplotDialogSetState;
  final List<String> _recentNmea = [];
  final List<LatLng> _savedPoints = [];
  final List<String> _savedNames = [];
  final List<double> _savedAlts = [];
  final List<String> _savedQualities = [];
  final List<String> _savedRemarks = [];
  final List<Map<String, String>> _savedAttributes = [];
  final List<String> _projectAttributeNames = [];
  bool _drawingMode = false;
  final Map<String, String> _displaySettings = {
    'distance': 'Meter',
    'area': 'Katha / Decimal',
  };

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
  Timer? _supervisorHeartbeat;
  final NtripDataWatchdog _ntripDataWatchdog =
      NtripDataWatchdog(timeout: Duration(seconds: 4));
  StreamSubscription<dynamic>? _usbDeviceSub;
  bool _usbAttached = true;
  bool _usbDisconnected = false;
  int _batteryLevel = 100;
  DateTime _lastBatteryRead = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastSupervisorSetState = DateTime.fromMillisecondsSinceEpoch(0);
  bool _lowPowerMode = false;
  String _supervisorUsbMessage = '';
  final RtcmBaseStationParser _rtcmBaseStationParser =
      RtcmBaseStationParser();
  ({double latitude, double longitude})? _corsBasePosition;

  // Background service (Foreground Service + WakeLock, native Kotlin)
  static const MethodChannel _bgChannel = MethodChannel(
    'mfplus/background_service',
  );
  static const MethodChannel _cameraChannel = MethodChannel('mfplus/camera');
  static const EventChannel _compassChannel = EventChannel('mfplus/compass');
  static const EventChannel _gnssStatusChannel = EventChannel(
    'mfplus/gnss_status',
  );
  static const EventChannel _usbDeviceChannel = EventChannel(
    'mfplus/usb_device',
  );
  late final Stream<double> _compassStream = _compassChannel
      .receiveBroadcastStream()
      .map((value) => (value as num).toDouble());
  bool _bgServiceOn = false;
  bool _bgSyncing = false;
  bool _bgSyncAgain = false;
  bool _bgNotifAsked = false;
  bool _bgWarned = false;
  String _bgLastText = '';
  bool _lastRtkFixed = false;

  @override
  void initState() {
    super.initState();
    _layers.addListener(_onLayersChanged);
    _loadAllPrefs();
    unawaited(_initTts());
    _startInternalGpsFallback();
    _startUsbDeviceHeartbeat();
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

  // ---- Gender-selectable English TTS --------------------------------------

  Map<String, String>? _pickBestVoice(
    List<Map<String, String>> voices,
    String gender,
  ) {
    if (voices.isEmpty) return null;

    bool matchesGender(Map<String, String> v) {
      final name = (v['name'] ?? '').toLowerCase();
      final voiceGender = (v['gender'] ?? '').toLowerCase();
      if (voiceGender == gender) return true;
      if (voiceGender == 'female' || voiceGender == 'male') return false;
      if (gender == 'female') {
        return name.contains('female') ||
            name.contains('-ene-') ||
            name.contains('-end-') ||
            name.contains('-enc-') ||
            name.contains('-sfg-') ||
            name.contains('-iob-') ||
            name.contains('-iol-') ||
            name.contains('samantha') ||
            name.contains('karen') ||
            name.contains('veena') ||
            name.contains('lekha');
      }
      return (name.contains('male') && !name.contains('female')) ||
          name.contains('-ena-') ||
          name.contains('-enb-') ||
          name.contains('-iom-') ||
          name.contains('-tpc-') ||
          name.contains('-tpd-') ||
          name.contains('-tpf-') ||
          name.contains('rishi');
    }

    bool hasLocale(Map<String, String> v, String prefix) {
      final loc = (v['locale'] ?? '').toLowerCase().replaceAll('_', '-');
      return loc.startsWith(prefix);
    }

    for (final locale in ['en-in', 'en-us', 'en']) {
      final matches = voices
          .where(
            (voice) =>
                hasLocale(voice, locale) && matchesGender(voice),
          )
          .toList()
        ..sort((a, b) {
          final qualityA = int.tryParse(a['quality'] ?? '') ?? 0;
          final qualityB = int.tryParse(b['quality'] ?? '') ?? 0;
          return qualityB.compareTo(qualityA);
        });
      if (matches.isNotEmpty) return matches.first;
    }
    for (final locale in ['en-in', 'en-us', 'en']) {
      for (final voice in voices) {
        if (hasLocale(voice, locale)) return voice;
      }
    }
    return null;
  }

  Future<void> _initTts() async {
    final generation = ++_ttsInitGeneration;
    try {
      await _tts.awaitSpeakCompletion(false);
      await _tts.setVolume(1.0);
      await _tts.setLanguage('en-IN');

      final raw = await _tts.getVoices;
      if (generation != _ttsInitGeneration) return;
      final parsed = <Map<String, String>>[];
      if (raw is List) {
        for (final item in raw) {
          if (item is Map) {
            final name = item['name']?.toString() ?? '';
            final locale = item['locale']?.toString() ?? '';
            final gender = item['gender']?.toString() ?? '';
            if (name.isNotEmpty && locale.isNotEmpty) {
              parsed.add({
                'name': name,
                'locale': locale,
                'gender': gender,
                'quality': item['quality']?.toString() ?? '',
              });
            }
          }
        }
      }

      final chosen = _pickBestVoice(parsed, _voiceGender);
      if (chosen != null) {
        final voiceMap = <String, String>{
          'name': chosen['name']!,
          'locale': chosen['locale']!,
        };
        await _tts.setLanguage(chosen['locale']!);
        if (generation != _ttsInitGeneration) return;
        await _tts.setVoice(voiceMap);
        if (generation != _ttsInitGeneration) return;
        if (mounted) {
          setState(() => _activeVoiceName = chosen['name']!);
        }
      } else {
        await _tts.setLanguage('en-IN');
        if (generation != _ttsInitGeneration) return;
        if (mounted) {
          setState(
            () => _activeVoiceName = 'System English voice (gender unavailable)',
          );
        }
      }

      // Re-apply speech rate & pitch after language/voice selection
      await _tts.setSpeechRate(0.50);
      await _tts.setPitch(1.08);
      if (generation != _ttsInitGeneration) return;
      _ttsReady = true;
    } catch (_) {
      if (generation == _ttsInitGeneration) {
        _ttsReady = false;
        if (mounted) {
          setState(() => _activeVoiceName = 'TTS voice unavailable');
        }
      }
    }
  }

  Future<void> _changeVoiceGender(String gender) async {
    if (gender != 'female' && gender != 'male') return;
    setState(() {
      _voiceGender = gender;
      _activeVoiceName =
          'Selecting ${gender == 'female' ? 'Female' : 'Male'} voice...';
    });
    await _saveSettings();
    await _initTts();
    await _testVoice();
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

  Widget _voiceGenderSelector() => DropdownButtonFormField<String>(
    value: _voiceGender,
    isExpanded: true,
    decoration: const InputDecoration(
      labelText: 'Voice Gender',
      isDense: true,
      border: OutlineInputBorder(),
    ),
    items: const [
      DropdownMenuItem(value: 'female', child: Text('Female')),
      DropdownMenuItem(value: 'male', child: Text('Male')),
    ],
    onChanged: (value) {
      if (value != null) unawaited(_changeVoiceGender(value));
    },
  );

  double? get _currentDiffAgeSeconds {
    final receiverAge = _fix.diffAgeSeconds;
    final lastGga = _lastGgaPacketTime;
    if (receiverAge == null || lastGga == null) return null;
    return receiverAge + DateTime.now().difference(lastGga).inMilliseconds / 1000;
  }

  double? get _corsBaseDistanceKm {
    final base = _corsBasePosition;
    final latitude = _fix.lat;
    final longitude = _fix.lon;
    if (!_ntripConnected ||
        base == null ||
        latitude == null ||
        longitude == null ||
        !latitude.isFinite ||
        !longitude.isFinite ||
        latitude.abs() > 90 ||
        longitude.abs() > 180) {
      return null;
    }
    return SurveyUnits.haversineMeters(
          base.latitude,
          base.longitude,
          latitude,
          longitude,
        ) /
        1000;
  }

  String get _corsDistanceLabel {
    final distanceKm = _corsBaseDistanceKm;
    return distanceKm == null
        ? 'CORS'
        : 'CORS (${distanceKm.toStringAsFixed(1)} km)';
  }

  bool get _isRtkFixed =>
      _gnssQualityEngine.status == GnssQualityStatus.fixed;

  bool _isRecentReceiverValue(DateTime? time) {
    if (time == null) return false;
    final age = DateTime.now().difference(time);
    return !age.isNegative && age <= const Duration(seconds: 5);
  }

  void _refreshGnssQuality({bool newGgaEpoch = false}) {
    final now = DateTime.now();
    final lastGga = _lastGgaPacketTime;
    final ggaFresh = lastGga != null &&
        !now.difference(lastGga).isNegative &&
        now.difference(lastGga) <= const Duration(seconds: 2);
    final lastCorrection = _lastCorrectionPacketTime;
    final correctionsFresh = _ntripConnected &&
        lastCorrection != null &&
        !now.difference(lastCorrection).isNegative &&
        now.difference(lastCorrection) <= const Duration(seconds: 5);
    _gnssQualityEngine.evaluate(
      fix: _fix,
      now: now,
      externalReceiverConnected: _roverConnected,
      phoneGps: _usingInternalGps,
      ggaFresh: ggaFresh,
      gsaFresh: _isRecentReceiverValue(_lastGsaPacketTime),
      // LG290P receivers may omit GST; their explicitly provisional GGA
      // accuracy estimate is accepted while the RTK/CORS inputs remain fresh.
      gstFresh: _isRecentReceiverValue(_lastGstPacketTime) ||
          (_fix.fixQuality == 4 && _fix.usesProvisionalAccuracy),
      corsFresh: correctionsFresh,
      differentialAgeSeconds: _currentDiffAgeSeconds,
      newGgaEpoch: newGgaEpoch,
    );
  }

  void _handleFixQualityTransition() {
    final isFixed = _isRtkFixed;
    if (isFixed && !_lastRtkFixed) {
      _speak('RTK Fixed.');
    } else if (_lastRtkFixed && !isFixed) {
      _speak('RTK Fix lost.');
    }
    _lastRtkFixed = isFixed;
  }

  void _updateFix(GnssFix next, {bool newGgaEpoch = false}) {
    setState(() => _fix = next);
    _skyplotDialogSetState?.call(() {});
    _refreshGnssQuality(newGgaEpoch: newGgaEpoch);
    _handleFixQualityTransition();
  }

  // ---- Preferences & Survey Storage ---------------------------------------

  void _loadPointListIntoState(String? ptsJson) {
    _savedPoints.clear();
    _savedNames.clear();
    _savedAlts.clear();
    _savedQualities.clear();
    _savedRemarks.clear();
    _savedAttributes.clear();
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
        _savedRemarks.add(item['remarks']?.toString() ?? '');
        final attributes = item['attributes'];
        _savedAttributes.add(
          attributes is Map
              ? attributes.map(
                  (key, value) =>
                      MapEntry(key.toString(), value.toString()),
                )
              : <String, String>{},
        );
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
      _voiceGender = prefs.getString('voice_gender') == 'male'
          ? 'male'
          : 'female';
      _connMode = prefs.getString('conn_mode') ?? 'USB';
      _baudRate = prefs.getInt('baud_rate') ?? 460800;
      _trackColor = Color(
        prefs.getInt('track_color') ?? Colors.greenAccent.value,
      );
      _layers.trackColor = _trackColor;
      _trackName =
          prefs.getString('track_name_$_projectName') ??
          prefs.getString('track_name') ??
          'Track 1';
      _trackRemarks =
          prefs.getString('track_remarks_$_projectName') ??
          prefs.getString('track_remarks') ??
          '';
      _trackMinDistance = prefs.getDouble('track_min_distance') ?? 1.0;
      _trackMinSeconds = prefs.getInt('track_min_seconds') ?? 1;
      _trackMinAccuracy = prefs.getDouble('track_min_accuracy') ?? 10.0;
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
      final attributeJson = prefs.getString('project_attributes_$_projectName');
      if (attributeJson != null) {
        try {
          final decoded = jsonDecode(attributeJson);
          if (decoded is List) {
            _projectAttributeNames
              ..clear()
              ..addAll(decoded.map((value) => value.toString()));
          }
        } on FormatException {
          _projectAttributeNames.clear();
        }
      } else {
        _projectAttributeNames.clear();
      }
      _displaySettings['distance'] =
          prefs.getString('units_distance') ?? 'Meter';
      _displaySettings['area'] =
          prefs.getString('units_area') ?? 'Katha / Decimal';

      final ptsJson =
          prefs.getString('pts_$_projectName') ??
          prefs.getString('saved_points_json');
      _loadPointListIntoState(ptsJson);
      _loadTrackFromPrefs(prefs.getString('track_$_projectName'));
    });
    await _initTts();
    await _restorePhotoLayers(_projectName);
    await _restoreRecordedGeometryLayers(_projectName);
  }

  Future<void> _saveSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('company_name', _companyName);
    await prefs.setString('project_name', _projectName);
    await prefs.setBool('grid_layout', _gridLayout);
    await prefs.setBool('speech_enabled', _speechEnabled);
    await prefs.setString('voice_gender', _voiceGender);
    await prefs.setString('conn_mode', _connMode);
    await prefs.setInt('baud_rate', _baudRate);
    await prefs.setInt('track_color', _trackColor.value);
    await prefs.setString('track_name', _trackName);
    await prefs.setString('track_remarks', _trackRemarks);
    await prefs.setString('track_name_$_projectName', _trackName);
    await prefs.setString('track_remarks_$_projectName', _trackRemarks);
    await prefs.setDouble('track_min_distance', _trackMinDistance);
    await prefs.setInt('track_min_seconds', _trackMinSeconds);
    await prefs.setDouble('track_min_accuracy', _trackMinAccuracy);
    await prefs.setString('instrument_height', _instrumentHeightCtrl.text);
    await prefs.setString('bt_name', _btDeviceName);
    await prefs.setString('bt_addr', _btDeviceAddress);
    await prefs.setString('ntrip_host', _hostCtrl.text.trim());
    await prefs.setString('ntrip_port', _portCtrl.text.trim());
    await prefs.setString('ntrip_mount', _mountCtrl.text.trim());
    await prefs.setString('ntrip_user', _userCtrl.text.trim());
    await prefs.setString('ntrip_pass', _passCtrl.text.trim());
    await prefs.setString('cors_profiles', jsonEncode(_corsProfiles));
    await prefs.setString(
      'units_distance',
      _displaySettings['distance'] ?? 'Meter',
    );
    await prefs.setString(
      'units_area',
      _displaySettings['area'] ?? 'Katha / Decimal',
    );
    await prefs.setString(
      'project_attributes_$_projectName',
      jsonEncode(_projectAttributeNames),
    );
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
        'remarks': i < _savedRemarks.length ? _savedRemarks[i] : '',
        'attributes': i < _savedAttributes.length
            ? _savedAttributes[i]
            : <String, String>{},
      };
    });
    await prefs.setString('pts_$_projectName', jsonEncode(data));
    await prefs.setString(
      'track_$_projectName',
      jsonEncode(
        _track
            .map((point) => [point.latitude, point.longitude])
            .toList(),
      ),
    );
  }

  void _loadTrackFromPrefs(String? trackJson) {
    _track.clear();
    if (trackJson == null || trackJson.isEmpty) return;
    try {
      final decoded = jsonDecode(trackJson);
      if (decoded is! List) return;
      for (final value in decoded) {
        if (value is! List || value.length < 2) continue;
        final latitude = (value[0] as num?)?.toDouble();
        final longitude = (value[1] as num?)?.toDouble();
        if (latitude == null ||
            longitude == null ||
            !latitude.isFinite ||
            !longitude.isFinite ||
            latitude.abs() > 90 ||
            longitude.abs() > 180) {
          continue;
        }
        _track.add(LatLng(latitude, longitude));
      }
    } on FormatException {
      _track.clear();
    }
  }

  // ---- GNSS / Watchdog / Serial -------------------------------------------

  void _startWatchdog() {
    _watchdogTimer?.cancel();
    _watchdogTimer = Timer.periodic(const Duration(milliseconds: 300), (_) {
      if (!mounted) return;
      final now = DateTime.now();
      if (_roverConnected && _lastRoverPacketTime != null) {
        final missingFor =
            now.difference(_lastRoverPacketTime!).inMilliseconds;
        if (missingFor >= 1200 && !_usingInternalGps) {
          final reason = _connMode == 'USB'
              ? 'USB Disconnected'
              : 'Bluetooth Disconnected';
          _switchToPhoneGps(reason);
        }
      }
      if (_ntripDataWatchdog.isStalled(connected: _ntripConnected)) {
        _recoverStalledNtrip();
      }
      if (now.difference(_lastBatteryRead).inSeconds >= 10) {
        unawaited(_readBatteryLevel());
      }
      final wasFixed = _isRtkFixed;
      _refreshGnssQuality();
      if (wasFixed != _isRtkFixed) {
        setState(() {});
        _handleFixQualityTransition();
      }
    });
  }

  void _startUsbDeviceHeartbeat() {
    _usbDeviceSub?.cancel();
    _usbDeviceSub = _usbDeviceChannel.receiveBroadcastStream().listen(
      (event) {
        if (!mounted) return;
        final value = event?.toString();
        if (value == 'usb_detached') {
          _switchToPhoneGps('USB Disconnected');
        } else if (value == 'usb_attached') {
          _usbAttached = true;
          _usbDisconnected = false;
          _supervisorUsbMessage = '';
          if (_connMode == 'USB' && !_roverConnected) {
            unawaited(_connectUsb());
          }
          setState(() {});
        }
      },
      onError: (_) {},
    );
  }

  void _switchToPhoneGps(String reason) {
    if (!mounted) return;
    final needsStateChange =
        !_usingInternalGps || _supervisorUsbMessage != reason;
    if (needsStateChange) {
      setState(() {
        _usingInternalGps = true;
        _supervisorUsbMessage = reason;
        if (_connMode == 'USB') {
          _usbDisconnected = reason == 'USB Disconnected';
          _roverConnected = false;
          unawaited(_usbSub?.cancel());
          _usbSub = null;
          unawaited(_usbPort?.close());
          _usbPort = null;
        }
      });
    }
    if (_ntripConnected) {
      _stopNtrip(status: 'Stopped: GNSS fallback');
    }
    _toast(reason, seconds: 3);
  }

  void _recoverStalledNtrip() {
    if (!_ntripWanted || !_ntripConnected) return;
    _ntripDataWatchdog.clear();
    _ntripRetry?.cancel();
    _supervisorHeartbeat?.cancel();
    _usbDeviceSub?.cancel();
    _ntripSocket?.destroy();
    _ntripSocket = null;
    setState(() {
      _ntripConnected = false;
      _ntripStatus = 'RTCM stalled. Reconnecting...';
    });
    _scheduleNtripRetry('RTCM data stalled');
  }

  Future<void> _readBatteryLevel() async {
    _lastBatteryRead = DateTime.now();
    try {
      final value =
          await _bgChannel.invokeMethod<int>('getBatteryLevel');
      if (value == null || !mounted) return;
      setState(() {
        _batteryLevel = value.clamp(0, 100).toInt();
        _lowPowerMode = _batteryLevel < 15;
      });
    } catch (_) {
      // Android BatteryManager is optional on unsupported builds.
    }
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

    _startAndroidGnssStatus();
    _phoneGpsSub =
        Geolocator.getPositionStream(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.bestForNavigation,
            distanceFilter: 0,
          ),
        ).listen((pos) {
          if (!_roverConnected || _usingInternalGps) {
            if (!mounted) return;
            setState(() => _usingInternalGps = true);
            final fix = GnssFix(
              lat: pos.latitude,
              lon: pos.longitude,
              alt: pos.altitude,
              fixQuality: 1,
              sats: _phoneSatelliteSignals.values
                  .where((satellite) => satellite.usedInFix)
                  .length,
              hdop: 1.0,
              pdop: 1.0,
              hAcc: pos.accuracy,
              vAcc: pos.altitudeAccuracy > 0
                  ? pos.altitudeAccuracy
                  : pos.accuracy * 1.5,
            );
            _recordTrack(fix);
            _updateFix(fix);
          }
        }, onError: (_) {});
  }

  void _startAndroidGnssStatus() {
    if (_phoneGnssStatusSub != null) return;
    _phoneGnssStatusSub = _gnssStatusChannel
        .receiveBroadcastStream()
        .listen(
          _updateAndroidSatelliteSignals,
          onError: (Object error) {
            if (!mounted) return;
            _toast('Phone GNSS satellite status unavailable: $error');
          },
        );
  }

  void _updateAndroidSatelliteSignals(dynamic event) {
    if (event is! List) return;
    final updated = <String, _SatelliteSignal>{};
    for (final entry in event) {
      if (entry is! Map) continue;
      final constellation = (entry['constellation'] as num?)?.toInt();
      final id = (entry['svid'] as num?)?.toInt();
      final elevation = (entry['elevationDegrees'] as num?)?.toDouble();
      final azimuth = (entry['azimuthDegrees'] as num?)?.toDouble();
      final snr = (entry['cn0DbHz'] as num?)?.toDouble();
      final talker = switch (constellation) {
        1 => 'G',
        2 => 'S',
        3 => 'R',
        4 => 'J',
        5 => 'B',
        6 => 'E',
        7 => 'I',
        _ => null,
      };
      if (talker == null ||
          id == null ||
          elevation == null ||
          azimuth == null ||
          snr == null ||
          !elevation.isFinite ||
          !azimuth.isFinite ||
          !snr.isFinite) {
        continue;
      }
      updated['$talker:$id'] = _SatelliteSignal(
        talker: talker,
        id: id,
        elevation: elevation.clamp(0, 90).toDouble(),
        azimuth: azimuth % 360,
        snr: snr.clamp(0, 99).toDouble(),
        usedInFix: entry['usedInFix'] == true,
      );
    }
    if (!mounted) return;
    setState(() {
      _phoneSatelliteSignals
        ..clear()
        ..addAll(updated);
      if (_usingInternalGps) {
        _fix.sats = updated.values
            .where((satellite) => satellite.usedInFix)
            .length;
      }
    });
    _skyplotDialogSetState?.call(() {});
  }

  List<_SatelliteSignal> get _currentSkyplotSatellites =>
      (_usingInternalGps ? _phoneSatelliteSignals : _satelliteSignals)
          .values
          .toList();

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
    unawaited(_savePointsToPrefs());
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
      _recentNmea.add(line);
      if (_recentNmea.length > 100) _recentNmea.removeAt(0);
      _nmeaLineStream.add(List<String>.unmodifiable(_recentNmea));
      if (line.contains('GSV')) _updateSatelliteSignals(line);
      final receivedAt = DateTime.now();
      if (line.contains('GGA')) _lastGgaPacketTime = receivedAt;
      final updated = _nmea.parseLine(line);
      if (updated == null || !mounted) continue;
      if (line.contains('GSA')) {
        _lastGsaPacketTime = receivedAt;
        _updateUsedSatelliteSignals(line);
      }
      if (line.contains('GST')) {
        _lastGstPacketTime = updated.hasMeasuredAccuracy ? receivedAt : null;
      }
      _recordTrack(updated);
      _updateFix(updated, newGgaEpoch: line.contains('GGA'));
      if (line.contains('GGA')) _forwardGga(line);
    }
  }

  String _canonicalTalkerPrefix(String talkerId, {int? systemId}) {
    if (talkerId == 'GN' && systemId != null) {
      return switch (systemId) {
        1 => 'G',
        2 => 'R',
        3 => 'E',
        4 => 'B',
        5 => 'J',
        6 => 'I',
        7 => 'S',
        _ => 'G',
      };
    }
    return switch (talkerId) {
      'GP' || 'GN' => 'G',
      'GL' => 'R',
      'GA' => 'E',
      'GB' || 'BD' => 'B',
      'GQ' || 'QZ' => 'J',
      'GI' || 'IR' => 'I',
      'SB' || 'GS' => 'S',
      _ => talkerId,
    };
  }

  void _updateSatelliteSignals(String line) {
    final starIdx = line.indexOf('*');
    final body = starIdx > 1 ? line.substring(1, starIdx) : line.substring(1);
    final fields = body.split(',');
    final talkerId = fields.first.length >= 2
        ? fields.first.substring(0, 2)
        : fields.first;
    final prefix = _canonicalTalkerPrefix(talkerId);
    if (fields.length > 2 && fields[2] == '1') {
      _satelliteSignals.removeWhere((_, signal) => signal.talker == prefix);
    }
    for (var i = 4; i + 3 < fields.length; i += 4) {
      final id = int.tryParse(fields[i]);
      final elevation = int.tryParse(fields[i + 1]);
      final azimuth = int.tryParse(fields[i + 2]);
      final snr = int.tryParse(fields[i + 3]) ?? 0;
      if (id == null || elevation == null || azimuth == null) {
        continue;
      }
      _satelliteSignals['$prefix:$id'] = _SatelliteSignal(
        talker: prefix,
        id: id,
        elevation: elevation.clamp(0, 90).toDouble(),
        azimuth: (azimuth % 360).toDouble(),
        snr: snr.clamp(0, 99).toDouble(),
        usedInFix: _usedSatellitesByTalker[prefix]?.contains(id) ?? false,
      );
    }
    if (mounted) {
      setState(() {});
      _skyplotDialogSetState?.call(() {});
    }
  }

  void _updateUsedSatelliteSignals(String line) {
    final starIdx = line.indexOf('*');
    final body = starIdx > 1 ? line.substring(1, starIdx) : line.substring(1);
    final fields = body.split(',');
    final talkerId = fields.first.length >= 2
        ? fields.first.substring(0, 2)
        : fields.first;
    final systemId = fields.length > 18 ? int.tryParse(fields[18]) : null;
    final prefix = _canonicalTalkerPrefix(talkerId, systemId: systemId);
    final usedIds = <int>{};
    for (var index = 3; index <= 14 && index < fields.length; index++) {
      final id = int.tryParse(fields[index]);
      if (id != null && id > 0) usedIds.add(id);
    }
    final previous = _usedSatellitesByTalker.putIfAbsent(prefix, () => <int>{});
    previous
      ..clear()
      ..addAll(usedIds);
    if (kDebugMode) {
      debugPrint('GSA $line -> $_usedSatellitesByTalker');
    }
    for (final entry in _satelliteSignals.entries.toList()) {
      final sat = entry.value;
      _satelliteSignals[entry.key] = _SatelliteSignal(
        talker: sat.talker,
        id: sat.id,
        elevation: sat.elevation,
        azimuth: sat.azimuth,
        snr: sat.snr,
        usedInFix:
            _usedSatellitesByTalker[sat.talker]?.contains(sat.id) ?? false,
      );
    }
    if (mounted) {
      setState(() {});
      _skyplotDialogSetState?.call(() {});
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
        _lastGgaPacketTime = null;
        _lastGsaPacketTime = null;
        _lastGstPacketTime = null;
      });
      _refreshGnssQuality();
      _handleFixQualityTransition();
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
        _lastGgaPacketTime = null;
        _lastGsaPacketTime = null;
        _lastGstPacketTime = null;
      });
      _refreshGnssQuality();
      _handleFixQualityTransition();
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
    setState(() {
      _usbPort = null;
      _btConn = null;
      _roverConnected = false;
      _usingInternalGps = true;
    });
    _refreshGnssQuality();
    _handleFixQualityTransition();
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
    final track = _trackRecord ? 'Track: recording' : 'Track: off';
    return '$rover  |  $cors  |  $track';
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
    final want = _roverConnected || _ntripWanted || _trackRecord;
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
    _lastCorrectionPacketTime = null;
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
    _ntripDataWatchdog.clear();
    _rtcmBaseStationParser.clear();
    _corsBasePosition = null;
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
    if (payload.isNotEmpty) {
      _lastCorrectionPacketTime = DateTime.now();
      _ntripDataWatchdog.markData();
      final basePosition = _rtcmBaseStationParser.addBytes(payload);
      if (basePosition != null) {
        final previous = _corsBasePosition;
        final moved = previous == null ||
            SurveyUnits.haversineMeters(
                  previous.latitude,
                  previous.longitude,
                  basePosition.latitude,
                  basePosition.longitude,
                ) >
                0.01;
        _corsBasePosition = basePosition;
        if (moved && mounted) {
          setState(() {});
          _skyplotDialogSetState?.call(() {});
        }
      }
      _writeToRover(payload);
      _refreshGnssQuality();
    }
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
    _refreshGnssQuality();
    _handleFixQualityTransition();
    unawaited(_syncBackgroundService());
    if (wasConnected) {
      _speak('CORS disconnected.');
    }
    _ntripRetry?.cancel();
    _ntripRetry = Timer(const Duration(seconds: 1), _startNtrip);
  }

  void _stopNtrip({String status = 'Disconnected', bool announce = false}) {
    final wasConnected = _ntripConnected;
    final wasWanted = _ntripWanted;
    _ntripWanted = false;
    _lastCorrectionPacketTime = null;
    _ntripDataWatchdog.clear();
    _corsBasePosition = null;
    _rtcmBaseStationParser.clear();
    _ntripRetry?.cancel();
    _ntripSocket?.destroy();
    _ntripSocket = null;
    unawaited(_syncBackgroundService());
    if (!mounted) return;
    setState(() {
      _ntripConnected = false;
      _ntripStatus = status;
    });
    _refreshGnssQuality();
    _handleFixQualityTransition();
    if (announce && (wasConnected || wasWanted)) {
      _speak('CORS disconnected.');
    }
  }

  // ---- Helpers & Surveys --------------------------------------------------

  String _qualityText(int q) {
    switch (q) {
      case 4:
        return _usingInternalGps
            ? 'PHONE GPS'
            : _isRtkFixed
                ? 'RTK FIXED'
                : 'RTK FLOAT';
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
        return _isRtkFixed ? Colors.greenAccent : Colors.amberAccent;
      case 5:
        return Colors.amberAccent;
      case 2:
        return Colors.amberAccent;
      case 1:
        return Colors.redAccent;
      default:
        return Colors.redAccent;
    }
  }

  Color _liveFixColor() {
    if (_usingInternalGps) return Colors.redAccent;
    if (_fix.fixQuality == 4) {
      return _isRtkFixed ? Colors.greenAccent : Colors.amberAccent;
    }
    if (_fix.fixQuality == 5 || _fix.fixQuality == 2) {
      return Colors.amberAccent;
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
    if (name != _projectName) {
      await _savePointsToPrefs();
      await _saveRecordedGeometryLayers();
    }
    final prefs = await SharedPreferences.getInstance();
    final ptsRaw = prefs.getString('pts_$name');
    final trackRaw = prefs.getString('track_$name');
    final trackName =
        prefs.getString('track_name_$name') ?? prefs.getString('track_name');
    final trackRemarks = prefs.getString('track_remarks_$name') ??
        prefs.getString('track_remarks');
    if (!mounted) return;
    final isLocked = prefs.getBool('locked_$name') ?? false;
    setState(() {
      _projectName = name;
      _projectLocked = isLocked;
      _stakeIndex = null;
      _cogoStakeTarget = null;
      _lastTrackPointAt = null;
      if (trackName != null) _trackName = trackName;
      if (trackRemarks != null) _trackRemarks = trackRemarks;
      _loadTrackFromPrefs(trackRaw);
      _loadPointListIntoState(ptsRaw);
    });
    await _savePointsToPrefs();
    await _saveSettings();
    await _restorePhotoLayers(name);
    await _restoreRecordedGeometryLayers(name);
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
    await prefs.remove('track_$name');
    await prefs.remove('track_name_$name');
    await prefs.remove('track_remarks_$name');
    await prefs.remove('photo_records_$name');
    await prefs.remove('recorded_features_$name');
    await prefs.remove('locked_$name');
    await prefs.remove('pin_$name');
    if (name == _projectName) {
      await prefs.remove('saved_points_json');
      final defaultLocked = prefs.getBool('locked_Default_Survey') ?? false;
      final defaultPtsRaw = prefs.getString('pts_Default_Survey');
      final defaultTrackRaw = prefs.getString('track_Default_Survey');
      if (!mounted) return;
      setState(() {
        _projectName = 'Default_Survey';
        _projectLocked = defaultLocked;
        _stakeIndex = null;
        _cogoStakeTarget = null;
        _lastTrackPointAt = null;
        _loadTrackFromPrefs(defaultTrackRaw);
        _loadPointListIntoState(defaultPtsRaw);
      });
      await _restorePhotoLayers('Default_Survey');
      await _restoreRecordedGeometryLayers('Default_Survey');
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

  Future<void> _recordCurrentPoint({
    String remarks = '',
    Map<String, String> attributes = const {},
  }) async {
    if (_projectLocked) {
      _showProjectLockedAlert();
      return;
    }
    if (_fix.lat == null || _fix.lon == null) {
      _toast('No GPS position available');
      return;
    }
    if (!_isRtkFixed) {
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
      _savedRemarks.add(remarks.trim());
      _savedAttributes.add(Map<String, String>.from(attributes));
    });
    _savePointsToPrefs();
    _speak('Point saved.');
    _toast('$name saved (${_qualityText(_fix.fixQuality)})', seconds: 1);
  }

  void _addManualPoint(
    String name,
    double lat,
    double lon, {
    String remarks = '',
    Map<String, String> attributes = const {},
    bool persist = true,
  }) {
    if (_projectLocked) {
      _showProjectLockedAlert();
      return;
    }
    setState(() {
      _savedPoints.add(LatLng(lat, lon));
      _savedNames.add(name);
      _savedAlts.add(0.0);
      _savedQualities.add('MANUAL');
      _savedRemarks.add(remarks.trim());
      _savedAttributes.add(Map<String, String>.from(attributes));
    });
    if (persist) _savePointsToPrefs();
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
      if (idx < _savedRemarks.length) _savedRemarks.removeAt(idx);
      if (idx < _savedAttributes.length) _savedAttributes.removeAt(idx);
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

    Future<String> _projectJson() async => jsonEncode({
      'format': 'mfplus-project-v1',
      'project': _projectName,
      'company': _companyName,
      'coordinateSystem': 'WGS84 / UTM Zone 45N',
      'points': List.generate(_savedPoints.length, (i) {
        final point = _savedPoints[i];
        return {
          'name': i < _savedNames.length ? _savedNames[i] : 'P${i + 1}',
          'lat': point.latitude,
          'lon': point.longitude,
          'alt': i < _savedAlts.length ? _savedAlts[i] : 0.0,
          'q': i < _savedQualities.length ? _savedQualities[i] : 'GPS',
          'remarks': i < _savedRemarks.length ? _savedRemarks[i] : '',
          'attributes': i < _savedAttributes.length
              ? _savedAttributes[i]
              : <String, String>{},
        };
      }),
      'track': _track
          .map((point) => [point.latitude, point.longitude])
          .toList(),
      'attributes': _projectAttributeNames,
    });

    Future<void> _shareProject() async {
      try {
        final dir = await _exportDir();
        final file = File('${dir.path}/${_safeFilePrefix()}_project.json');
        await file.writeAsString(await _projectJson());
        await Share.shareXFiles(
          [XFile(file.path)],
          subject: '$_projectName Survey Project',
        );
      } catch (error) {
        _toast('Project share failed: $error');
      }
    }

    Future<void> _exportGeoJson() async {
      try {
        final features = <Map<String, dynamic>>[];
        for (var i = 0; i < _savedPoints.length; i++) {
          final point = _savedPoints[i];
          features.add({
            'type': 'Feature',
            'properties': {
              'name': i < _savedNames.length ? _savedNames[i] : 'P${i + 1}',
              'remarks': i < _savedRemarks.length ? _savedRemarks[i] : '',
              'quality': i < _savedQualities.length ? _savedQualities[i] : 'GPS',
              'attributes': i < _savedAttributes.length
                  ? _savedAttributes[i]
                  : <String, String>{},
            },
            'geometry': {
              'type': 'Point',
              'coordinates': [point.longitude, point.latitude],
            },
          });
        }
        if (_track.length > 1) {
          features.add({
            'type': 'Feature',
            'properties': {'name': _trackName, 'type': 'track'},
            'geometry': {
              'type': 'LineString',
              'coordinates': _track
                  .map((point) => [point.longitude, point.latitude])
                  .toList(),
            },
          });
        }
        for (final layer in _layers.layers) {
          for (var i = 0; i < layer.lines.length; i++) {
            features.add({
              'type': 'Feature',
              'properties': {'name': '${layer.name} Line ${i + 1}'},
              'geometry': {
                'type': 'LineString',
                'coordinates': layer.lines[i].points
                    .map((point) => [point.longitude, point.latitude])
                    .toList(),
              },
            });
          }
          for (var i = 0; i < layer.polygons.length; i++) {
            features.add({
              'type': 'Feature',
              'properties': {'name': '${layer.name} Polygon ${i + 1}'},
              'geometry': {
                'type': 'Polygon',
                'coordinates': [
                  [
                    ...layer.polygons[i].points
                        .map((point) => [point.longitude, point.latitude]),
                    [
                      layer.polygons[i].points.first.longitude,
                      layer.polygons[i].points.first.latitude,
                    ],
                  ],
                ],
              },
            });
          }
        }
        final file = File(
          '${(await _exportDir()).path}/${_safeFilePrefix()}.geojson',
        );
        await file.writeAsString(
          jsonEncode({'type': 'FeatureCollection', 'features': features}),
        );
        _toastShare('GeoJSON exported', file.path);
      } catch (error) {
        _toast('GeoJSON export failed: $error');
      }
    }

    String _xmlEscape(String value) => value
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');

    Future<void> _exportKml() async {
      try {
        final xml = StringBuffer(
          '<?xml version="1.0" encoding="UTF-8"?>'
          '<kml xmlns="http://www.opengis.net/kml/2.2"><Document>',
        );
        xml.write('<name>${_xmlEscape(_projectName)}</name>');
        for (var i = 0; i < _savedPoints.length; i++) {
          final point = _savedPoints[i];
          final name = i < _savedNames.length ? _savedNames[i] : 'P${i + 1}';
          final remarks = i < _savedRemarks.length ? _savedRemarks[i] : '';
          xml.write(
            '<Placemark><name>${_xmlEscape(name)}</name><description>${_xmlEscape(remarks)}</description>'
            '<Point><coordinates>${point.longitude},${point.latitude},${i < _savedAlts.length ? _savedAlts[i] : 0.0}</coordinates></Point></Placemark>',
          );
        }
        for (var i = 0; i < _layers.layers.length; i++) {
          final layer = _layers.layers[i];
          for (var j = 0; j < layer.lines.length; j++) {
            final coordinates = layer.lines[j].points
                .map((point) => '${point.longitude},${point.latitude},0')
                .join(' ');
            xml.write(
              '<Placemark><name>${_xmlEscape('${layer.name} Line ${j + 1}')}</name><LineString><coordinates>$coordinates</coordinates></LineString></Placemark>',
            );
          }
          for (var j = 0; j < layer.polygons.length; j++) {
            final coordinates = [
              ...layer.polygons[j].points,
              layer.polygons[j].points.first,
            ].map((point) => '${point.longitude},${point.latitude},0').join(' ');
            xml.write(
              '<Placemark><name>${_xmlEscape('${layer.name} Polygon ${j + 1}')}</name>'
              '<Polygon><outerBoundaryIs><LinearRing><coordinates>$coordinates</coordinates></LinearRing></outerBoundaryIs></Polygon></Placemark>',
            );
          }
        }
        if (_track.length > 1) {
          final coordinates = _track
              .map((point) => '${point.longitude},${point.latitude},0')
              .join(' ');
          xml.write(
            '<Placemark><name>${_xmlEscape(_trackName)}</name><LineString><coordinates>$coordinates</coordinates></LineString></Placemark>',
          );
        }
        xml.write('</Document></kml>');
        final file = File('${(await _exportDir()).path}/${_safeFilePrefix()}.kml');
        await file.writeAsString(xml.toString());
        _toastShare('KML exported', file.path);
      } catch (error) {
        _toast('KML export failed: $error');
      }
    }

    Future<void> _showExportProjectDialog() async {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Export Project'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                dense: true,
                leading: const Icon(Icons.table_chart),
                title: const Text('CSV'),
                onTap: () {
                  Navigator.pop(ctx);
                  _exportCsv();
                },
              ),
              ListTile(
                dense: true,
                leading: const Icon(Icons.architecture),
                title: const Text('DXF · UTM 45N'),
                onTap: () {
                  Navigator.pop(ctx);
                  _exportDxf();
                },
              ),
              ListTile(
                dense: true,
                leading: const Icon(Icons.map),
                title: const Text('KML'),
                onTap: () {
                  Navigator.pop(ctx);
                  _exportKml();
                },
              ),
              ListTile(
                dense: true,
                leading: const Icon(Icons.data_object),
                title: const Text('GeoJSON'),
                onTap: () {
                  Navigator.pop(ctx);
                  _exportGeoJson();
                },
              ),
            ],
          ),
        ),
      
    );
    }

    List<String> _parseCsvRow(String row) {
      final values = <String>[];
      final value = StringBuffer();
      var quoted = false;
      for (var i = 0; i < row.length; i++) {
        final char = row[i];
        if (char == '"') {
          if (quoted && i + 1 < row.length && row[i + 1] == '"') {
            value.write('"');
            i++;
          } else {
            quoted = !quoted;
          }
        } else if (char == ',' && !quoted) {
          values.add(value.toString().trim());
          value.clear();
        } else {
          value.write(char);
        }
      }
      values.add(value.toString().trim());
      return values;
    }

    Future<String?> _pickTextFile(List<String> extensions) async {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: extensions,
        withData: false,
      );
      if (result == null || result.files.isEmpty) return null;
      final file = result.files.single;
      // withData: false -> file.bytes is always null (dead fallback branch); path is used.
      if (file.bytes != null) return utf8.decode(file.bytes!);
      final path = file.path;
      if (path == null) throw StateError('Selected file has no readable path');
      return File(path).readAsString();
    }

    Future<void> _importProjectFile() async {
      if (_projectLocked) {
        _showProjectLockedAlert();
        return;
      }
      try {
        final content = await _pickTextFile(['csv', 'json']);
        if (content == null) return;
        if (content.trimLeft().startsWith('{')) {
          final decoded = jsonDecode(content);
          if (decoded is! Map || decoded['points'] is! List) {
            throw const FormatException('Project JSON has no points list.');
          }
          _appendImportedPoints(decoded['points'] as List);
          final fields = decoded['attributes'];
          if (fields is List) {
            _projectAttributeNames
              ..clear()
              ..addAll(fields.map((value) => value.toString()));
          }
        } else {
          _importCsvText(content);
        }
        await _savePointsToPrefs();
        await _saveSettings();
        _toast('Project data imported');
      } on FormatException catch (error) {
        _toast('Import format error: ${error.message}');
      } catch (error) {
        _toast('Project import failed: $error');
      }
    }

    void _importCsvText(String content) {
      final rows = const LineSplitter()
          .convert(content)
          .where((row) => row.trim().isNotEmpty)
          .toList();
      if (rows.length < 2) throw const FormatException('CSV has no data rows.');
      final headers = _parseCsvRow(rows.first)
          .map((value) => value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), ''))
          .toList();
      final latIndex = headers.indexWhere(
        (header) => header == 'latitude' || header == 'lat',
      );
      final lonIndex = headers.indexWhere(
        (header) => header == 'longitude' || header == 'lon' || header == 'long',
      );
      final northIndex = headers.indexWhere(
        (header) => header == 'northing45n' || header == 'northing' || header == 'north',
      );
      final eastIndex = headers.indexWhere(
        (header) => header == 'easting45n' || header == 'easting' || header == 'east',
      );
      if ((latIndex < 0 || lonIndex < 0) &&
          (northIndex < 0 || eastIndex < 0)) {
        throw const FormatException(
          'CSV needs Latitude/Longitude or Northing/Easting columns.',
        );
      }
      for (final row in rows.skip(1)) {
        final values = _parseCsvRow(row);
        final nameIndex = headers.indexWhere(
          (header) => header == 'name' || header == 'pointid' || header == 'id',
        );
        final remarkIndex = headers.indexWhere(
          (header) => header == 'remarks' || header == 'remark' || header == 'description',
        );
        double? lat;
        double? lon;
        if (latIndex >= 0 &&
            lonIndex >= 0 &&
            latIndex < values.length &&
            lonIndex < values.length) {
          lat = double.tryParse(values[latIndex]);
          lon = double.tryParse(values[lonIndex]);
        }
        if ((lat == null || lon == null) &&
            northIndex >= 0 &&
            eastIndex >= 0 &&
            northIndex < values.length &&
            eastIndex < values.length) {
          final north = double.tryParse(values[northIndex]);
          final east = double.tryParse(values[eastIndex]);
          if (north != null && east != null) {
            final converted = SurveyUnits.utm45NToLatLon(north, east);
            lat = converted[0];
            lon = converted[1];
          }
        }
        final name = nameIndex >= 0 && nameIndex < values.length
            ? values[nameIndex]
            : '';
        final remarks = remarkIndex >= 0 && remarkIndex < values.length
            ? values[remarkIndex]
            : '';
        if (lat == null || lon == null || !lat.isFinite || !lon.isFinite) {
          continue;
        }
        _addManualPoint(
          name.isEmpty ? _nextName('P') : name,
          lat,
          lon,
          remarks: remarks,
          persist: false,
        );
      }
    }

    void _appendImportedPoints(List<dynamic> points) {
      var imported = 0;
      for (final value in points) {
        if (value is! Map) continue;
        final lat = (value['lat'] as num?)?.toDouble();
        final lon = (value['lon'] as num?)?.toDouble();
        if (lat == null ||
            lon == null ||
            !lat.isFinite ||
            !lon.isFinite ||
            lat.abs() > 90 ||
            lon.abs() > 180) {
          continue;
        }
        final attributes = value['attributes'];
        _addManualPoint(
          value['name']?.toString().trim().isNotEmpty == true
              ? value['name'].toString()
              : _nextName('P'),
          lat,
          lon,
          remarks: value['remarks']?.toString() ?? '',
          attributes: attributes is Map
              ? attributes.map(
                  (key, entry) =>
                      MapEntry(key.toString(), entry.toString()),
                )
              : const <String, String>{},
        persist: false,
        );
        imported++;
      }
      if (imported == 0) throw const FormatException('No valid points found.');
    }

    Future<void> _saveTemplate() async {
      final name = TextEditingController();
      final templateName = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Save Survey Template'),
          content: TextField(
            controller: name,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Template name'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, name.text.trim()),
              child: const Text('Save'),
            ),
          ],
        ),
      );
      name.dispose();
      if (templateName == null || templateName.trim().isEmpty) return;
      final prefs = await SharedPreferences.getInstance();
      final template = await _projectJson();
      await prefs.setString('template_${templateName.trim()}', template);
      final names = prefs.getStringList('survey_templates') ?? [];
      if (!names.contains(templateName.trim())) {
        names.add(templateName.trim());
        await prefs.setStringList('survey_templates', names);
      }
      _toast('Template saved: ${templateName.trim()}');
    }

    Future<void> _exportTemplate({bool share = false}) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final templateName = await showDialog<String>(
          context: context,
          builder: (ctx) {
            final names = prefs.getStringList('survey_templates') ?? [];
            return AlertDialog(
              title: const Text('Select Template'),
              content: SizedBox(
                width: 300,
                child: names.isEmpty
                    ? const Text('No saved templates. Create one first.')
                    : ListView(
                        shrinkWrap: true,
                        children: [
                          for (final name in names)
                            ListTile(
                              dense: true,
                              title: Text(name),
                              onTap: () => Navigator.pop(ctx, name),
                            ),
                        ],
                      ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Close'),
                ),
              ],
            );
          },
        );
        if (templateName == null) return;
        final json = prefs.getString('template_$templateName');
        if (json == null) throw StateError('Saved template data is missing');
        final file = File(
          '${(await _exportDir()).path}/${_safeFilePrefix()}_${_safeFilePrefix()}.template.json',
        );
        await file.writeAsString(json);
        if (share) {
          await Share.shareXFiles(
            [XFile(file.path)],
            subject: '$templateName Survey Template',
          );
        } else {
          _toastShare('Template exported', file.path);
        }
      } catch (error) {
        _toast('Template export failed: $error');
      }
    }

    Future<void> _importTemplate() async {
      if (_projectLocked) {
        _showProjectLockedAlert();
        return;
      }
      try {
        final content = await _pickTextFile(['json']);
        if (content == null) return;
        final decoded = jsonDecode(content);
        if (decoded is! Map || decoded['points'] is! List) {
          throw const FormatException('Template JSON has no points list.');
        }
        _appendImportedPoints(decoded['points'] as List);
        await _savePointsToPrefs();
        _toast('Template points added to $_projectName');
      } on FormatException catch (error) {
        _toast('Template format error: ${error.message}');
      } catch (error) {
        _toast('Template import failed: $error');
      }
    }

    Future<void> _showFtpUploadDialog() async {
      final host = TextEditingController();
      final port = TextEditingController(text: '21');
      final username = TextEditingController();
      final password = TextEditingController();
      final remotePath = TextEditingController(
        text: '${_safeFilePrefix()}_project.json',
      );
      final values = await showDialog<List<String>>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Upload Project to FTP'),
          content: SizedBox(
            width: 360,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final entry in [
                    (host, 'FTP host'),
                    (port, 'Port'),
                    (username, 'Username'),
                    (password, 'Password'),
                    (remotePath, 'Remote file path'),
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
                  const Padding(
                    padding: EdgeInsets.only(top: 10),
                    child: Text(
                      'Standard FTP does not encrypt credentials or project data. Use only a trusted network.',
                      style: TextStyle(fontSize: 11, color: Colors.orangeAccent),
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
            FilledButton(
              onPressed: () => Navigator.pop(ctx, [
                host.text.trim(),
                port.text.trim(),
                username.text,
                password.text,
                remotePath.text.trim(),
              ]),
              child: const Text('Upload'),
            ),
          ],
        ),
      );
      host.dispose();
      port.dispose();
      username.dispose();
      password.dispose();
      remotePath.dispose();
      if (values == null) return;
      if (values[0].isEmpty ||
          int.tryParse(values[1]) == null ||
          values[4].isEmpty) {
        _toast('Enter a valid FTP host, port, and remote path');
        return;
      }
      await _uploadProjectToFtp(
        values[0],
        int.parse(values[1]),
        values[2],
        values[3],
        values[4],
      );
    }

    Future<void> _uploadProjectToFtp(
      String host,
      int port,
      String username,
      String password,
      String remotePath,
    ) async {
      Socket? control;
      Socket? data;
      StreamIterator<String>? replies;
      try {
        control = await Socket.connect(
          host,
          port,
          timeout: const Duration(seconds: 12),
        );
        replies = StreamIterator<String>(
          control
              .cast<List<int>>()
              .transform(utf8.decoder)
              .transform(const LineSplitter()),
        );

        Future<String> readReply() async {
          if (!await replies!.moveNext()) {
            throw const SocketException('FTP server closed the connection');
          }
          var line = replies.current;
          if (line.length >= 4 && line[3] == '-') {
            final code = line.substring(0, 3);
            do {
              if (!await replies!.moveNext()) {
                throw const SocketException('FTP server closed the connection');
              }
              line = replies.current;
            } while (!line.startsWith('$code '));
          }
          return line;
        }

        Future<String> command(String value) async {
          control!.write('$value\r\n');
          await control.flush();
          return readReply();
        }

        final greeting = await readReply();
        if (!greeting.startsWith('220')) {
          throw StateError('FTP greeting rejected: $greeting');
        }
        var response = await command('USER $username');
        if (response.startsWith('331')) {
          response = await command('PASS $password');
        }
        if (!response.startsWith('230')) {
          throw StateError('FTP login failed: $response');
        }
        response = await command('TYPE I');
        if (!response.startsWith('200')) {
          throw StateError('FTP binary mode failed: $response');
        }
        response = await command('PASV');
        final match = RegExp(
          r'\((\d+),(\d+),(\d+),(\d+),(\d+),(\d+)\)',
        ).firstMatch(response);
        if (!response.startsWith('227') || match == null) {
          throw StateError('FTP passive mode failed: $response');
        }
        final dataPort =
            int.parse(match.group(5)!) * 256 + int.parse(match.group(6)!);
        data = await Socket.connect(
          host,
          dataPort,
          timeout: const Duration(seconds: 12),
        );
        response = await command('STOR $remotePath');
        if (!response.startsWith('125') && !response.startsWith('150')) {
          throw StateError('FTP upload could not start: $response');
        }
        data.add(utf8.encode(await _projectJson()));
        await data.flush();
        await data.close();
        data = null;
        response = await readReply();
        if (!response.startsWith('226') && !response.startsWith('250')) {
          throw StateError('FTP upload failed: $response');
        }
        await command('QUIT');
        _toast('Project uploaded to FTP');
      } catch (error) {
        _toast('FTP upload failed: $error');
      } finally {
        await replies?.cancel();
        data?.destroy();
        control?.destroy();
      }
    }
  Widget _drawerAction(
    IconData icon,
    String title,
    VoidCallback action,
  ) => ListTile(
    dense: true,
    leading: Icon(icon, size: 19, color: Colors.white70),
    title: Text(title, style: const TextStyle(fontSize: 13)),
    onTap: () {
      Navigator.pop(context);
      action();
    },
  );

  Widget _drawerSection(
    IconData icon,
    String title,
    List<Widget> children,
  ) => ExpansionTile(
    leading: Icon(icon, color: Colors.cyanAccent),
    title: Text(
      title,
      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
    ),
    childrenPadding: const EdgeInsets.only(left: 14),
    children: children,
  );

  List<Widget> _buildDrawerSections() => [
    _drawerSection(Icons.folder, 'Projects', [
      _drawerAction(Icons.create_new_folder, 'New Project', _createSurvey),
      _drawerAction(Icons.folder_open, 'Open / Manage Projects', _showCompactProjectPicker),
      _drawerAction(Icons.tune, 'Project Settings', _showProjectSettings),
      _drawerAction(Icons.list_alt, 'Project Attributes', _showProjectAttributes),
    ]),
    _drawerSection(Icons.map, 'Map & Data', [
      _drawerAction(
        Icons.layers,
        'Layers',
        () => _mapKey.currentState?.openCompactLayersDialog(),
      ),
      _drawerAction(Icons.search, 'Search / Go To', _showSearchDialog),
      _drawerAction(Icons.zoom_out_map, 'Zoom Extents', () {
        setState(() => _tabIndex = 2);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _mapKey.currentState?.zoomToExtents();
        });
      }),
      _drawerAction(Icons.format_list_bulleted, 'Feature List', _showFeatureList),
    ]),
    _drawerSection(Icons.settings_input_antenna, 'Instruments', [
      _drawerAction(Icons.sensors, 'External GNSS Connection', _showGnssConnectionDialog),
      _drawerAction(Icons.info_outline, 'GNSS Status', _showGnssStatusDialog),
      _drawerAction(Icons.satellite_alt, 'Skyplot', _showSkyplotDialog),
      _drawerAction(Icons.cloud, 'NTRIP Client', _showCorsDialog),
      _drawerAction(Icons.terminal, 'NMEA Monitor', _showNmeaMonitor),
    ]),
    _drawerSection(Icons.fiber_manual_record, 'Record', [
      _drawerAction(Icons.add_location_alt, 'Feature', _showFeatureDialog),
    ]),
    _drawerSection(Icons.file_open, 'Import', [
      _drawerAction(Icons.file_open, 'Import Project / CSV', _importProjectFile),
      _drawerAction(Icons.layers, 'Import Layer', _openImportSheet),
    ]),
    _drawerSection(Icons.share, 'Export / Share', [
      _drawerAction(Icons.share, 'Share Project', _shareProject),
      _drawerAction(Icons.save_alt, 'Export Project', _showExportProjectDialog),
    ]),
    _drawerSection(Icons.more_horiz, 'Other', [
      _drawerAction(Icons.settings, 'Settings', _showSettingsDialog),
    ]),
  ];

  Future<void> _showCompactProjectPicker() async {
    final surveys = await _listSurveys();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: Text('Projects (${surveys.length})'),
          content: SizedBox(
            width: 360,
            height: MediaQuery.of(ctx).size.height * 0.48,
            child: ListView(
              children: [
                for (final survey in surveys)
                  ListTile(
                    dense: true,
                    leading: Icon(
                      survey.key == _projectName
                          ? Icons.folder_open
                          : Icons.folder,
                      color: survey.key == _projectName
                          ? Colors.greenAccent
                          : Colors.white70,
                    ),
                    title: Text(
                      survey.key,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text('${survey.value} points'),
                    trailing: IconButton(
                      tooltip: 'Lock / unlock project',
                      icon: const Icon(Icons.lock_outline, size: 18),
                      onPressed: () => _toggleProjectLock(
                        survey.key,
                        (callback) => update(callback),
                      ),
                    ),
                    onTap: () async {
                      Navigator.pop(ctx);
                      await _openSurvey(survey.key);
                      if (mounted) setState(() => _tabIndex = 2);
                    },
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close'),
            ),
            FilledButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                _createSurvey();
              },
              icon: const Icon(Icons.add, size: 18),
              label: const Text('New'),
            ),
          ],
        ),
      ),
    );
  }

  void _setDrawingMode(bool drawing) {
    setState(() {
      _drawingMode = drawing;
      _tabIndex = 2;
      if (!drawing) _mapTool = 'rubber';
      _toolNonce++;
    });
    if (drawing) _toast('Drawing mode enabled — select a drawing tool');
  }

  Future<void> _showSettingsDialog() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: const Text('Settings'),
          content: SizedBox(
            width: 340,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Voice alerts'),
                    value: _speechEnabled,
                    onChanged: (value) {
                      setState(() => _speechEnabled = value);
                      _saveSettings();
                      if (value) {
                        _testVoice();
                      } else {
                        unawaited(_tts.stop());
                      }
                      update(() {});
                    },
                  ),
                  _voiceGenderSelector(),
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: _testVoice,
                      icon: const Icon(Icons.volume_up, size: 18),
                      label: const Text('Test voice'),
                    ),
                  ),
                  DropdownButtonFormField<String>(
                    value: _displaySettings['distance'],
                    decoration: const InputDecoration(labelText: 'Distance units'),
                    items: const ['Meter', 'Feet']
                        .map((unit) => DropdownMenuItem(
                              value: unit,
                              child: Text(unit),
                            ))
                        .toList(),
                    onChanged: (value) {
                      if (value == null) return;
                      setState(() => _displaySettings['distance'] = value);
                      _saveSettings();
                      update(() {});
                    },
                  ),
                  DropdownButtonFormField<String>(
                    value: _displaySettings['area'],
                    decoration: const InputDecoration(labelText: 'Area units'),
                    items: const [
                      'Katha / Decimal',
                      'Square meter',
                      'Square feet',
                    ]
                        .map((unit) => DropdownMenuItem(
                              value: unit,
                              child: Text(unit),
                            ))
                        .toList(),
                    onChanged: (value) {
                      if (value == null) return;
                      setState(() => _displaySettings['area'] = value);
                      _saveSettings();
                      update(() {});
                    },
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.height),
                    title: const Text('Antenna height'),
                    subtitle: Text('${_instrumentHeightCtrl.text} m'),
                    onTap: () {
                      Navigator.pop(ctx);
                      _showAntennaHeightDialog();
                    },
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.battery_charging_full),
                    title: const Text('Battery optimization'),
                    subtitle: const Text('Allow GNSS background service'),
                    onTap: _requestBatteryOptimizationExemption,
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.lock),
                    title: Text(
                      _projectLocked ? 'Unlock Project PIN' : 'Set Project PIN',
                    ),
                    onTap: () {
                      _toggleProjectLock(
                        _projectName,
                        (callback) => setState(callback),
                      );
                    },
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
      ),
    );
  }

  Future<void> _showAboutDialog() async {
    showAboutDialog(
      context: context,
      applicationName: 'M.F PLUS RTK Survey',
      applicationVersion: '2.4.0',
      applicationIcon: const Icon(
        Icons.satellite_alt,
        color: Colors.cyanAccent,
        size: 36,
      ),
      children: const [
        Text(
          'GNSS land-survey tools with NTRIP/CORS, Phone GPS fallback, COGO, '
          'Bihar UTM Zone 45N, georeferencing, and KML/GeoJSON/DXF/CSV support.',
        ),
      ],
    );
  }

  Future<void> _showUiModeDialog() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('UI Mode'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            RadioListTile<bool>(
              dense: true,
              title: const Text('Map Mode'),
              value: false,
              groupValue: _drawingMode,
              onChanged: (_) {
                Navigator.pop(ctx);
                _setDrawingMode(false);
              },
            ),
            RadioListTile<bool>(
              dense: true,
              title: const Text('Drawing Mode'),
              value: true,
              groupValue: _drawingMode,
              onChanged: (_) {
                Navigator.pop(ctx);
                _setDrawingMode(true);
              },
            ),
          ],
        ),
      ),
    );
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

  Future<void> _showAntennaHeightDialog() async {
    final controller = TextEditingController(
      text: _instrumentHeightCtrl.text,
    );
    final height = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Antenna Height Setup'),
        content: SizedBox(
          width: 300,
          child: TextField(
            controller: controller,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Instrument height (m)',
              helperText: 'Measured from survey point to antenna reference',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (height == null) return;
    final value = double.tryParse(height);
    if (value == null || !value.isFinite || value < 0 || value > 20) {
      _toast('Enter a valid antenna height between 0 and 20 m');
      return;
    }
    _instrumentHeightCtrl.text = value.toStringAsFixed(3);
    await _saveSettings();
    if (mounted) setState(() {});
  }

  Future<void> _showNmeaMonitor() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            const Expanded(child: Text('NMEA Monitor')),
            Text(
              _roverConnected ? 'LIVE' : 'OFFLINE',
              style: TextStyle(
                fontSize: 11,
                color: _roverConnected ? Colors.greenAccent : Colors.white54,
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 480,
          height: MediaQuery.of(ctx).size.height * 0.55,
          child: StreamBuilder<List<String>>(
            stream: _nmeaLineStream.stream,
            initialData: _recentNmea,
            builder: (ctx, snapshot) {
              final lines = snapshot.data ?? const <String>[];
              return lines.isEmpty
                  ? const Center(
                      child: Text('Waiting for receiver NMEA sentences'),
                    )
                  : ListView.builder(
                      reverse: true,
                      itemCount: lines.length,
                      itemBuilder: (ctx, index) {
                        final line = lines[lines.length - 1 - index];
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: SelectableText(
                            line,
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 10,
                              color: Colors.greenAccent,
                            ),
                          ),
                        );
                      },
                    );
            },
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

  Future<void> _captureGeotaggedPhoto() async {
    if (_projectLocked) {
      _showProjectLockedAlert();
      return;
    }
    final latitude = _fix.lat;
    final longitude = _fix.lon;
    if (latitude == null || longitude == null) {
      _toast('A valid GNSS or phone GPS position is required for a photo');
      return;
    }
    try {
      final bytes = await _cameraChannel.invokeMethod<Uint8List>('capture');
      if (bytes == null || bytes.isEmpty || !mounted) return;
      final stamp = DateTime.now().toIso8601String().replaceAll(':', '-');
      final name = 'Photo_${_savedPoints.length + 1}_$stamp';
      final photoDirectory = Directory(
        '${(await getApplicationDocumentsDirectory()).path}/survey_photos',
      );
      await photoDirectory.create(recursive: true);
      final photoFile = File('${photoDirectory.path}/$name.jpg');
      await photoFile.writeAsBytes(bytes, flush: true);
      var exifTagged = false;
      try {
        exifTagged =
            await _cameraChannel.invokeMethod<bool>('tagExif', {
              'path': photoFile.path,
              'latitude': latitude,
              'longitude': longitude,
            }) ??
            false;
      } on MissingPluginException {
        exifTagged = false;
      } on PlatformException {
        exifTagged = false;
      }
      final metadata = {
        'latitude': latitude,
        'longitude': longitude,
        'altitude': _fix.alt,
        'horizontalAccuracyM': _fix.hAcc,
        'verticalAccuracyM': _fix.vAcc,
        'quality': _qualityText(_fix.fixQuality),
        'capturedAt': DateTime.now().toIso8601String(),
        'coordinateSystem': 'WGS84 / UTM Zone 45N',
      };
      await File('${photoFile.path}.json').writeAsString(jsonEncode(metadata));
      final prefs = await SharedPreferences.getInstance();
      final savedPhotos = <Map<String, dynamic>>[];
      final existing = prefs.getString('photo_records_$_projectName');
      if (existing != null) {
        try {
          final decoded = jsonDecode(existing);
          if (decoded is List) {
            savedPhotos.addAll(
              decoded.whereType<Map>().map(
                (entry) => entry.map(
                  (key, value) => MapEntry(key.toString(), value),
                ),
              ),
            );
          }
        } on FormatException {
          savedPhotos.clear();
        }
      }
      savedPhotos.add({
        'name': '$name (${latitude.toStringAsFixed(7)}, ${longitude.toStringAsFixed(7)})',
        'path': photoFile.path,
        ...metadata,
      });
      await prefs.setString(
        'photo_records_$_projectName',
        jsonEncode(savedPhotos),
      );
      const halfMeters = 4.0;
      final latOffset = halfMeters / 111132.0;
      final cosLat = cos(latitude * pi / 180).abs().clamp(0.1, 1.0);
      final lonOffset = halfMeters / (111320.0 * cosLat);
      final bounds = LatLngBounds(
        LatLng(latitude + latOffset, longitude - lonOffset),
        LatLng(latitude - latOffset, longitude + lonOffset),
      );
      final photoLayer = MapLayer(
        id: _layers.nextId(),
        name:
            '$name (${latitude.toStringAsFixed(7)}, ${longitude.toStringAsFixed(7)})',
        kind: LayerKind.image,
      )
        ..image = FileImage(photoFile)
        ..imageBounds = bounds
        ..extent = bounds;
      _layers.add(photoLayer, zoom: false);
      setState(() => _tabIndex = 2);
      _toast(
        exifTagged
            ? 'Photo saved with GPS EXIF and added to the map'
            : 'Photo and GPS sidecar metadata saved to the map',
      );
    } on PlatformException catch (error) {
      _toast('Camera error: ${error.message ?? error.code}');
    } on MissingPluginException {
      _toast('Camera is unavailable in this Android build');
    }
  }

  Future<void> _restorePhotoLayers(String projectName) async {
    final oldPhotoLayers = _layers.layers
        .where(
          (layer) =>
              layer.kind == LayerKind.image &&
              layer.name.startsWith('Photo_'),
        )
        .toList();
    for (final layer in oldPhotoLayers) {
      _layers.remove(layer);
    }

    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('photo_records_$projectName');
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        throw const FormatException('Photo index is not a list.');
      }
      for (final item in decoded.whereType<Map>()) {
        final path = item['path']?.toString();
        final latitude = (item['latitude'] as num?)?.toDouble();
        final longitude = (item['longitude'] as num?)?.toDouble();
        if (path == null ||
            latitude == null ||
            longitude == null ||
            !latitude.isFinite ||
            !longitude.isFinite ||
            latitude.abs() > 90 ||
            longitude.abs() > 180) {
          continue;
        }
        final file = File(path);
        if (!await file.exists()) continue;
        const halfMeters = 4.0;
        final latOffset = halfMeters / 111132.0;
        final cosLat = cos(latitude * pi / 180).abs().clamp(0.1, 1.0);
        final lonOffset = halfMeters / (111320.0 * cosLat);
        final bounds = LatLngBounds(
          LatLng(latitude + latOffset, longitude - lonOffset),
          LatLng(latitude - latOffset, longitude + lonOffset),
        );
        final layer = MapLayer(
          id: _layers.nextId(),
          name: item['name']?.toString() ?? 'Photo_',
          kind: LayerKind.image,
        )
          ..image = FileImage(file)
          ..imageBounds = bounds
          ..extent = bounds;
        _layers.add(layer, zoom: false);
      }
    } on FormatException catch (error) {
      _toast('Saved photo index is invalid: ${error.message}');
    }
  }

  Future<void> _saveRecordedGeometryLayers() async {
    final prefs = await SharedPreferences.getInstance();
    final features = <Map<String, dynamic>>[];
    for (final layer in _layers.layers.where((item) => item.isRecordedFeature)) {
      if (layer.polygons.isNotEmpty) {
        features.add({
          'name': layer.name,
          'remarks': layer.remarks,
          'type': 'polygon',
          'points': [
            for (final point in layer.polygons.first.points)
              [point.latitude, point.longitude],
          ],
        });
      } else if (layer.lines.isNotEmpty) {
        features.add({
          'name': layer.name,
          'remarks': layer.remarks,
          'type': 'line',
          'points': [
            for (final point in layer.lines.first.points)
              [point.latitude, point.longitude],
          ],
        });
      }
    }
    await prefs.setString(
      'recorded_features_$_projectName',
      jsonEncode(features),
    );
  }

  void _persistRecordedGeometryLayers() {
    unawaited(
      _saveRecordedGeometryLayers().catchError((Object error) {
        _toast('Unable to save survey features: $error');
      }),
    );
  }

  Future<void> _restoreRecordedGeometryLayers(String projectName) async {
    for (final layer in _layers.layers
        .where((item) => item.isRecordedFeature)
        .toList()) {
      _layers.remove(layer);
    }
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('recorded_features_$projectName');
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        throw const FormatException('Recorded features are not a list.');
      }
      for (final item in decoded.whereType<Map>()) {
        final rawPoints = item['points'];
        if (rawPoints is! List) continue;
        final points = <LatLng>[];
        for (final value in rawPoints) {
          if (value is! List || value.length < 2) continue;
          final latitude = (value[0] as num?)?.toDouble();
          final longitude = (value[1] as num?)?.toDouble();
          if (latitude == null ||
              longitude == null ||
              !latitude.isFinite ||
              !longitude.isFinite ||
              latitude.abs() > 90 ||
              longitude.abs() > 180) {
            continue;
          }
          points.add(LatLng(latitude, longitude));
        }
        final type = item['type']?.toString();
        if ((type == 'polygon' && points.length < 3) ||
            (type == 'line' && points.length < 2)) {
          continue;
        }
        if (type != 'polygon' && type != 'line') continue;
        final layer = MapLayer(
          id: _layers.nextId(),
          name: item['name']?.toString() ?? 'Survey Feature',
          kind: LayerKind.vector,
        )
          ..isRecordedFeature = true
          ..remarks = item['remarks']?.toString() ?? ''
          ..extent = LatLngBounds.fromPoints(points);
        if (type == 'polygon') {
          layer.polygons = [
            Polygon(
              points: points,
              color: Colors.greenAccent.withOpacity(0.2),
              borderColor: Colors.greenAccent,
              borderStrokeWidth: 2,
            ),
          ];
        } else {
          layer.lines = [
            Polyline(
              points: points,
              color: Colors.lightBlueAccent,
              strokeWidth: 3,
            ),
          ];
        }
        _layers.add(layer, zoom: false);
      }
    } on FormatException catch (error) {
      _toast('Saved feature data is invalid: ${error.message}');
    }
  }

  Future<void> _showCompassDialog() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Magnetic Compass'),
        content: SizedBox(
          width: 280,
          height: 250,
          child: StreamBuilder<double>(
            stream: _compassStream,
            builder: (ctx, snapshot) {
              if (snapshot.hasError) {
                return const Center(
                  child: Text('Compass sensor is unavailable on this device.'),
                );
              }
              final heading = snapshot.data;
              if (heading == null) {
                return const Center(child: CircularProgressIndicator());
              }
              return Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Transform.rotate(
                    angle: -heading * pi / 180,
                    child: const Icon(
                      Icons.navigation,
                      size: 130,
                      color: Colors.cyanAccent,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '${heading.toStringAsFixed(1)}°',
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const Text(
                    'Magnetic heading',
                    style: TextStyle(color: Colors.white60, fontSize: 11),
                  ),
                ],
              );
            },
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

  Future<void> _showAreaCalculator() async {
    final controller = TextEditingController();
    var unit = 'Square meter';
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: const Text('Area Calculator'),
          content: SizedBox(
            width: 310,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: controller,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Area value',
                    isDense: true,
                  ),
                  onChanged: (_) => update(() {}),
                ),
                DropdownButtonFormField<String>(
                  value: unit,
                  decoration: const InputDecoration(labelText: 'Input unit'),
                  items: const [
                    DropdownMenuItem(
                      value: 'Square meter',
                      child: Text('Square meter'),
                    ),
                    DropdownMenuItem(
                      value: 'Square feet',
                      child: Text('Square feet'),
                    ),
                    DropdownMenuItem(
                      value: 'Decimal',
                      child: Text('Decimal'),
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) update(() => unit = value);
                  },
                ),
                const SizedBox(height: 12),
                if (double.tryParse(controller.text) case final value?
                    when value.isFinite && value >= 0)
                  Text(
                    SurveyUnits.formatArea(
                      unit == 'Square feet'
                          ? value / 10.7639104167
                          : unit == 'Decimal'
                              ? value * 435.6 / 10.7639104167
                              : value,
                    ),
                    textAlign: TextAlign.center,
                  ),
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                    'Bihar conversion: 1 Katha = 4.366 Decimal',
                    style: TextStyle(fontSize: 11, color: Colors.white60),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
  }

  void _openCogoCalculator() {
    if (_savedPoints.length < 2) {
      _toast('At least two saved points are required for COGO');
      return;
    }
    var mode = 'Intersection 2 Dist';
    var pointA = 0;
    var pointB = 1;
    var turnRight = true;
    final distACtrl = TextEditingController(text: '10');
    final distBCtrl = TextEditingController(text: '10');
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: const Text('COGO Calculation'),
          content: SizedBox(
            width: 360,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    value: mode,
                    decoration: const InputDecoration(labelText: 'Method'),
                    items: const [
                      DropdownMenuItem(
                        value: 'Intersection 2 Dist',
                        child: Text('Intersection 2 Dist'),
                      ),
                      DropdownMenuItem(
                        value: 'Offset',
                        child: Text('Offset line'),
                      ),
                      DropdownMenuItem(
                        value: 'Divide Line',
                        child: Text('Divide line'),
                      ),
                      DropdownMenuItem(
                        value: 'Positive',
                        child: Text('Positive (Bearing / Distance)'),
                      ),
                      DropdownMenuItem(
                        value: 'Inverse',
                        child: Text('Inverse (Between points)'),
                      ),
                    ],
                    onChanged: (value) {
                      if (value != null) update(() => mode = value);
                    },
                  ),
                  for (final entry in [
                    (pointA, 'Point A'),
                    (pointB, 'Point B'),
                  ])
                    DropdownButtonFormField<int>(
                      value: entry.$1,
                      decoration: InputDecoration(labelText: entry.$2),
                      items: List.generate(_savedPoints.length, (index) {
                        return DropdownMenuItem(
                          value: index,
                          child: Text(
                            index < _savedNames.length
                                ? _savedNames[index]
                                : 'P${index + 1}',
                          ),
                        );
                      }),
                      onChanged: (value) => update(() {
                        if (entry.$2 == 'Point A') {
                          pointA = value ?? 0;
                        } else {
                          pointB = value ?? 1;
                        }
                      }),
                    ),
                  TextField(
                    controller: distACtrl,
                    enabled: mode != 'Inverse',
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
                    decoration: InputDecoration(
                      labelText: switch (mode) {
                        'Intersection 2 Dist' => 'Distance from A (m)',
                        'Offset' => 'Offset (m)',
                        'Divide Line' => 'Division ratio (0–1)',
                        'Positive' => 'Bearing clockwise from North (°)',
                        _ => 'Not required',
                      },
                    ),
                  ),
                  if (mode == 'Intersection 2 Dist' || mode == 'Positive')
                    TextField(
                      controller: distBCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: InputDecoration(
                        labelText: mode == 'Positive'
                            ? 'Distance from A (m)'
                            : 'Distance from B (m)',
                      ),
                    ),
                  if (mode != 'Divide Line' &&
                      mode != 'Inverse' &&
                      mode != 'Positive')
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(turnRight ? 'Right side' : 'Left side'),
                      value: turnRight,
                      onChanged: (value) => update(() => turnRight = value),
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
            FilledButton(
              onPressed: () {
                if (mode != 'Positive' && pointA == pointB) {
                  _toast('Select two different base points');
                  return;
                }
                final start = _savedPoints[pointA];
                if (mode == 'Inverse') {
                  final end = _savedPoints[pointB];
                  final inverseDistance = SurveyUnits.haversineMeters(
                    start.latitude,
                    start.longitude,
                    end.latitude,
                    end.longitude,
                  );
                  final bearing = SurveyUnits.bearingDeg(
                    start.latitude,
                    start.longitude,
                    end.latitude,
                    end.longitude,
                  );
                  _toast(
                    'Inverse: ${inverseDistance.toStringAsFixed(3)} m '
                    '(${(inverseDistance * 3.280839895).toStringAsFixed(2)} ft), '
                    'bearing ${bearing.toStringAsFixed(3)}°',
                    seconds: 6,
                  );
                  return;
                }
                final end = mode == 'Positive' ? start : _savedPoints[pointB];
                final startUtm = SurveyUnits.latLonToUtm45N(
                  start.latitude,
                  start.longitude,
                );
                final endUtm = SurveyUnits.latLonToUtm45N(
                  end.latitude,
                  end.longitude,
                );
                final dx = endUtm[1] - startUtm[1];
                final dy = endUtm[0] - startUtm[0];
                final length = sqrt(dx * dx + dy * dy);
                if (mode != 'Positive' && length <= 0.001) {
                  _toast('Base points are too close');
                  return;
                }
                final input = double.tryParse(distACtrl.text.trim());
                if (input == null || !input.isFinite) {
                  _toast('Enter a valid COGO value');
                  return;
                }
                var targetEasting = endUtm[1];
                var targetNorthing = endUtm[0];
                if (mode == 'Positive') {
                  final distance = double.tryParse(distBCtrl.text.trim());
                  if (input < 0 ||
                      input >= 360 ||
                      distance == null ||
                      !distance.isFinite ||
                      distance <= 0) {
                    _toast(
                      'Enter a bearing from 0° to <360° and a positive distance',
                    );
                    return;
                  }
                  final bearing = input * pi / 180;
                  targetEasting = startUtm[1] + distance * sin(bearing);
                  targetNorthing = startUtm[0] + distance * cos(bearing);
                } else if (mode == 'Intersection 2 Dist') {
                  final distanceB = double.tryParse(distBCtrl.text.trim());
                  if (input <= 0 ||
                      distanceB == null ||
                      !distanceB.isFinite ||
                      distanceB <= 0) {
                    _toast('Enter positive distances');
                    return;
                  }
                  final along =
                      (input * input - distanceB * distanceB + length * length) /
                      (2 * length);
                  final heightSquared = input * input - along * along;
                  if (heightSquared < 0) {
                    _toast('The two distances do not intersect');
                    return;
                  }
                  final side = turnRight ? -1.0 : 1.0;
                  final offset = sqrt(heightSquared) * side;
                  targetEasting =
                      startUtm[1] + along * dx / length - offset * dy / length;
                  targetNorthing =
                      startUtm[0] + along * dy / length + offset * dx / length;
                } else if (mode == 'Offset') {
                  final side = turnRight ? -1.0 : 1.0;
                  targetEasting += side * input * dy / length;
                  targetNorthing -= side * input * dx / length;
                } else {
                  if (input < 0 || input > 1) {
                    _toast('Division ratio must be between 0 and 1');
                    return;
                  }
                  targetEasting = startUtm[1] + dx * input;
                  targetNorthing = startUtm[0] + dy * input;
                }
                final latLon = SurveyUnits.utm45NToLatLon(
                  targetNorthing,
                  targetEasting,
                );
                if (!latLon[0].isFinite || !latLon[1].isFinite) {
                  _toast('COGO produced an invalid coordinate');
                  return;
                }
                final name = _nextName('COGO_');
                Navigator.pop(ctx);
                _addManualPoint(name, latLon[0], latLon[1]);
                _startStakeout(_savedPoints.length - 1);
                _toast('$mode result saved as $name');
              },
              child: Text(
                mode == 'Inverse'
                    ? 'Calculate Inverse'
                    : 'Calculate & Stakeout',
              ),
            ),
          ],
        ),
      ),
    ).then((_) {
      distACtrl.dispose();
      distBCtrl.dispose();
    });
  }

  Future<void> _showCoordinateConverter() async {
    final first = TextEditingController();
    final second = TextEditingController();
    var mode = 'Lat/Lon → UTM 45N';
    String? output;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: const Text('Coordinates Converter'),
          content: SizedBox(
            width: 340,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  value: mode,
                  items: const [
                    DropdownMenuItem(
                      value: 'Lat/Lon → UTM 45N',
                      child: Text('Lat/Lon → UTM 45N'),
                    ),
                    DropdownMenuItem(
                      value: 'UTM 45N → Lat/Lon',
                      child: Text('UTM 45N → Lat/Lon'),
                    ),
                  ],
                  onChanged: (value) {
                    if (value == null) return;
                    update(() {
                      mode = value;
                      output = null;
                    });
                  },
                ),
                TextField(
                  controller: first,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                  decoration: InputDecoration(
                    labelText: mode == 'Lat/Lon → UTM 45N'
                        ? 'Latitude'
                        : 'Northing (m)',
                  ),
                ),
                TextField(
                  controller: second,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                  decoration: InputDecoration(
                    labelText: mode == 'Lat/Lon → UTM 45N'
                        ? 'Longitude'
                        : 'Easting (m)',
                  ),
                ),
                if (output != null) ...[
                  const SizedBox(height: 12),
                  SelectableText(output!, textAlign: TextAlign.center),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close'),
            ),
            FilledButton(
              onPressed: () {
                final a = double.tryParse(first.text.trim());
                final b = double.tryParse(second.text.trim());
                if (a == null || b == null || !a.isFinite || !b.isFinite) {
                  _toast('Enter valid coordinates');
                  return;
                }
                if (mode == 'Lat/Lon → UTM 45N') {
                  if (a.abs() > 90 || b.abs() > 180) {
                    _toast('Latitude/longitude is out of range');
                    return;
                  }
                  final utm = SurveyUnits.latLonToUtm45N(a, b);
                  update(() {
                    output =
                        'Northing: ${utm[0].toStringAsFixed(3)} m\n'
                        'Easting: ${utm[1].toStringAsFixed(3)} m';
                  });
                } else {
                  final latLon = SurveyUnits.utm45NToLatLon(a, b);
                  if (!latLon[0].isFinite ||
                      !latLon[1].isFinite ||
                      latLon[0].abs() > 90 ||
                      latLon[1].abs() > 180) {
                    _toast('UTM coordinates are out of range');
                    return;
                  }
                  update(() {
                    output =
                        'Latitude: ${latLon[0].toStringAsFixed(8)}\n'
                        'Longitude: ${latLon[1].toStringAsFixed(8)}';
                  });
                }
              },
              child: const Text('Convert'),
            ),
          ],
        ),
      ),
    );
    first.dispose();
    second.dispose();
  }

  Widget _buildCompactDeviceTab() {
    return _gridOrList([
      _buildMenuTile(
        Icons.calculate,
        Colors.cyanAccent,
        'COGO Calculation',
        'Intersection · Offset · Divide',
        _openCogoCalculator,
      ),
      _buildMenuTile(
        Icons.swap_horiz,
        Colors.lightBlueAccent,
        'Coordinates Converter',
        'Lat/Lon ↔ UTM 45N',
        _showCoordinateConverter,
      ),
      _buildMenuTile(
        Icons.flag,
        Colors.orangeAccent,
        'Stakeout',
        '${_savedPoints.length} available points',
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
        'Area Calculator',
        'Katha · Decimal · sq.ft',
        _showAreaCalculator,
      ),
      _buildMenuTile(
        Icons.height,
        Colors.amberAccent,
        'Antenna Height Setup',
        '${_instrumentHeightCtrl.text} m',
        _showAntennaHeightDialog,
      ),
      _buildMenuTile(
        Icons.terminal,
        Colors.lightBlueAccent,
        'NMEA Monitor',
        _roverConnected ? 'Live receiver data' : 'Receiver disconnected',
        _showNmeaMonitor,
      ),
    ]);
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
                    'Voice Alerts',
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
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: _voiceGenderSelector(),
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
      child: Container(
        height: 34,
        constraints: const BoxConstraints(minWidth: 42),
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: color),
            const SizedBox(width: 2),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  label,
                  maxLines: 1,
                  style: TextStyle(
                    color: color,
                    fontSize: 9,
                    height: 1.0,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showAppDoctor() async {
    final findings = AppSupervisorEngine.diagnose(
      AppSupervisorSnapshot(
        roverConnected: _roverConnected,
        usingPhoneGps: _usingInternalGps,
        usbConnected: _usbAttached,
        bluetoothConnected: _btConn != null,
        usbDisconnected: _usbDisconnected,
        gnssFresh: _isRecentReceiverValue(_lastRoverPacketTime),
        rtKFixed: _isRtkFixed,
        satelliteCount: _fix.sats,
        satelliteUsedCount: _currentSkyplotSatellites
            .where((satellite) => satellite.usedInFix)
            .length,
        pdop: _fix.pdop,
        ntripWanted: _ntripWanted,
        ntripConnected: _ntripConnected,
        correctionFresh: _isRecentReceiverValue(_lastCorrectionPacketTime),
        corsBaseDistanceKm: _corsBaseDistanceKm,
        batteryLevel: _batteryLevel,
        lowPowerMode: _lowPowerMode,
        projectLocked: _projectLocked,
        savedPointCount: _savedPoints.length,
        stakeoutActive: _stakeIndex != null || _cogoStakeTarget != null,
        layerCount: _layers.layers.length,
        vectorLayerCount: _layers.activeVectorLayerCount,
        vectorSegmentCount: _layers.activeVectorSegmentCount,
        vectorCullingActive: _layers.vectorViewportCullingActive,
        lowPowerVectorThrottleActive:
            _lowPowerMode || _layers.lowPowerVectorThrottleActive,
        incompleteGeoreferenceCount: _layers.layers
            .where(
              (layer) =>
                  (layer.isLocalDxf && !layer.dxfGeoreferenced) ||
                  (layer.kind == LayerKind.image && layer.imageBounds == null),
            )
            .length,
        ttsReady: _ttsReady,
        databaseReady: true,
      ),
    );
    final Set<String> _seen = {};
    final dedupedFindings = <_SupervisorFinding>[
      for (final finding in findings)
        if (_seen.add(finding.title)) finding,
    ];
    for (final finding in dedupedFindings) {
      if (finding.autoFixType == _SupervisorAutoFix.usbReconnect) {
        finding.autoFix = () async {
          if (_connMode == 'USB') await _connectUsb();
        };
      } else if (finding.autoFixType == _SupervisorAutoFix.corsReconnect) {
        finding.autoFix = () async {
          _stopNtrip(status: 'Auto-fix restart');
          await Future<void>.delayed(const Duration(milliseconds: 200));
          await _toggleNtrip();
        };
      } else if (finding.autoFixType == _SupervisorAutoFix.phoneGps) {
        finding.autoFix = () async {
          _switchToPhoneGps('Phone GPS fallback');
        };
      } else if (finding.autoFixType == _SupervisorAutoFix.tts) {
        finding.autoFix = () async {
          await _initTts();
          _toast('TTS engine initialized');
        };
      } else if (finding.autoFixType == _SupervisorAutoFix.powerMode) {
        finding.autoFix = () async {
          setState(() {
            _lowPowerMode = true;
            _batteryLevel = math.min(_batteryLevel, 14);
          });
          await _syncBackgroundService();
          _toast('Low-power mode enabled');
        };
      }
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.psychology_alt, color: Colors.cyanAccent),
            SizedBox(width: 8),
            Text('AI Assistant / App Doctor'),
          ],
        ),
        content: SizedBox(
          width: 380,
          height: 440,
          child: ListView(
            children: [
              for (final finding in dedupedFindings)
                Card(
                  color: finding.critical
                      ? const Color(0xFF4A1F25)
                      : const Color(0xFF172A32),
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          finding.title,
                          style: TextStyle(
                            color: finding.critical
                                ? Colors.redAccent
                                : Colors.cyanAccent,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(finding.hindiAdvice),
                        if (finding.autoFix != null) ...[
                          const SizedBox(height: 8),
                          Align(
                            alignment: Alignment.centerRight,
                            child: TextButton.icon(
                              onPressed: () async {
                                Navigator.pop(ctx);
                                await finding.autoFix!();
                              },
                              icon: const Icon(Icons.auto_fix_high),
                              label: const Text('1-Tap Auto-Fix'),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
            ],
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
    _phoneGnssStatusSub?.cancel();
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
    _nmeaLineStream.close();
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

  String get _statusBarFixLabel {
    if (_usingInternalGps) {
      return _fix.fixQuality > 0 ? 'SINGLE' : 'NO FIX';
    }
    if (_fix.fixQuality == 4) {
      return _isRtkFixed ? 'RTK FIX' : 'RTK FLOAT';
    }
    if (_fix.fixQuality == 5 || _fix.fixQuality == 2) {
      return 'RTK FLOAT';
    }
    if (_fix.fixQuality == 1) return 'SINGLE';
    return 'NO FIX';
  }

  String _fixLabel(int quality) {
    switch (quality) {
      case 4:
        return _usingInternalGps
            ? 'PHONE GPS'
            : _isRtkFixed
                ? 'FIXED'
                : 'FLOAT';
      case 5:
        return 'FLOAT';
      case 2:
        return 'DGPS';
      case 1:
        return _usingInternalGps ? 'PHONE GPS' : 'SINGLE';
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
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          _skyplotDialogSetState = setDialogState;
          final lat = _fix.lat;
          final lon = _fix.lon;
          final satellites = _currentSkyplotSatellites;
          final usedCount = satellites
              .where((satellite) => satellite.usedInFix)
              .length;
          final utm = lat == null || lon == null
              ? null
              : SurveyUnits.latLonToUtm45N(lat, lon);
          final age = _currentDiffAgeSeconds;
          return AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
        title: const Text('Skyplot', style: TextStyle(fontSize: 18)),
        content: SizedBox(
          width: 330,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _statusLine(
                  'Satellites in view / in use',
                  '${satellites.length} / $usedCount',
                ),
                _statusLine(
                  'UTC Time',
                  _fix.utcTime.isEmpty ? '—' : _fix.utcTime,
                ),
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
                _statusLine(
                  'Ortho Ht',
                  '${_formatLocation(_fix.alt, decimals: 3)} m',
                ),
                _statusLine(
                  'PDOP / HDOP / VDOP',
                  '${_fix.pdop.toStringAsFixed(2)} / ${_fix.hdop.toStringAsFixed(2)} / ${_fix.vdop.toStringAsFixed(2)}',
                ),
                _statusLine(
                  'Accuracy',
                  'H ${_fmtAcc(_fix.hAcc).replaceFirst('m', '')} m · '
                  'V ${_fmtAcc(_fix.vAcc).replaceFirst('m', '')} m',
                ),
                _statusLine(
                  'Age of Differential',
                  age == null ? '—' : '${age.toStringAsFixed(1)} s',
                ),
                _statusLine(
                  'Base Distance',
                  _corsBaseDistanceKm == null
                      ? '—'
                      : '${_corsBaseDistanceKm!.toStringAsFixed(1)} km',
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: 224,
                  height: 224,
                  child: CustomPaint(
                    painter: _SkyplotPainter(satellites),
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  '● GPS  ▲ GLO  ■ GAL  ◆ BDS  ✱ SBAS  ·  Filled = Used',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 9.5, color: Colors.white70),
                ),
                const SizedBox(height: 2),
                const Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.square, size: 9, color: Colors.greenAccent),
                    SizedBox(width: 3),
                    Text('≥35', style: TextStyle(fontSize: 9, color: Colors.white70)),
                    SizedBox(width: 8),
                    Icon(Icons.square, size: 9, color: Colors.amberAccent),
                    SizedBox(width: 3),
                    Text('25–34', style: TextStyle(fontSize: 9, color: Colors.white70)),
                    SizedBox(width: 8),
                    Icon(Icons.square, size: 9, color: Colors.lightBlueAccent),
                    SizedBox(width: 3),
                    Text('<25 dB-Hz', style: TextStyle(fontSize: 9, color: Colors.white70)),
                  ],
                ),
                const SizedBox(height: 10),
                SizedBox(
                  height: 74,
                  child: CustomPaint(
                    painter: _SignalBarsPainter(satellites),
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
          );
        },
      ),
    );
    _skyplotDialogSetState = null;
  }

  Future<void> _showGnssStatusDialog() async {
    final lat = _fix.lat;
    final lon = _fix.lon;
    final utm = lat == null || lon == null
        ? null
        : SurveyUnits.latLonToUtm45N(lat, lon);
    final ellipsoidHeight =
        _fix.alt == null || _fix.geoidSeparation == null
        ? null
        : _fix.alt! + _fix.geoidSeparation!;
    final dateText = _fix.date.isEmpty
        ? DateTime.now().toLocal().toString().split('.').first
        : _fix.date;
    final age = _currentDiffAgeSeconds;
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
                  _usingInternalGps
                      ? 'Phone GPS'
                      : _roverConnected
                          ? 'GNSS Receiver'
                          : 'Disconnected',
                ),
                _statusLine('Fix Type', _fixLabel(_fix.fixQuality)),
                _statusLine(
                  'Date / Time',
                  '$dateText / ${_fix.utcTime}',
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
                  '${_formatLocation(ellipsoidHeight, decimals: 3)} / ${_formatLocation(_fix.alt, decimals: 3)} m',
                ),
                _statusLine(
                  'Speed / Bearing',
                  '${_formatLocation(_fix.speedMetersPerSecond, decimals: 2)} m/s / ${_formatLocation(_fix.bearingDegrees, decimals: 1)}°',
                ),
                _statusLine(
                  'Satellites in view / in use',
                  '${_currentSkyplotSatellites.length} / '
                  '${_currentSkyplotSatellites.where((satellite) => satellite.usedInFix).length}',
                ),
                _statusLine(
                  'PDOP / HDOP / VDOP',
                  '${_fix.pdop.toStringAsFixed(2)} / ${_fix.hdop.toStringAsFixed(2)} / ${_fix.vdop.toStringAsFixed(2)}',
                ),
                _statusLine(
                  'Accuracy H / V',
                  '${_fmtAcc(_fix.hAcc)} / ${_fmtAcc(_fix.vAcc)} m',
                ),
                _statusLine(
                  'Age of Differential',
                  age == null ? 'Unavailable' : '${age.toStringAsFixed(1)} s',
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
    final featureName = TextEditingController(text: _nextName('Feature_'));
    final attributeControllers = {
      for (final name in _projectAttributeNames) name: TextEditingController(),
    };
    final availableLayers = <String>{
      'Survey Features',
      ..._layers.layers
          .where((layer) => layer.kind == LayerKind.vector)
          .map((layer) => layer.name),
    }.toList();
    var selectedLayer = availableLayers.first;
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
                    value: selectedLayer,
                    decoration: const InputDecoration(
                      labelText: 'Layer',
                      isDense: true,
                    ),
                    items: [
                      ...availableLayers.map(
                        (layer) => DropdownMenuItem(
                          value: layer,
                          child: Text(
                            layer,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        updateDialog(() => selectedLayer = value);
                      }
                    },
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
                  if (featureType != 'Point')
                    TextField(
                      controller: featureName,
                      decoration: const InputDecoration(
                        labelText: 'Feature name',
                        isDense: true,
                      ),
                    ),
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
                  for (final entry in attributeControllers.entries)
                    TextField(
                      controller: entry.value,
                      decoration: InputDecoration(
                        labelText: entry.key,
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
                      _recordCurrentPoint(
                        remarks: remarks.text,
                        attributes: {
                          for (final entry in attributeControllers.entries)
                            entry.key: entry.value.text.trim(),
                        },
                      );
                    }
                  : () {
                      final drawingName = featureName.text.trim();
                      if (drawingName.isEmpty) {
                        _toast('Feature name cannot be empty');
                        return;
                      }
                      final drawingLayer = selectedLayer.trim();
                      final drawingRemarks = remarks.text.trim();
                      Navigator.pop(ctx);
                      setState(() {
                        _drawingMode = true;
                        _tabIndex = 2;
                      });
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        _mapKey.currentState?.beginFeatureDrawing(
                          name: '$drawingLayer / $drawingName',
                          remarks: drawingRemarks,
                          polygon: featureType == 'Polygon',
                        );
                      });
                      _toast('Tap map vertices, then save the feature');
                    },
              icon: const Icon(Icons.save, size: 18),
              label: const Text('Save +'),
            ),
          ],
        ),
      ),
    );
    remarks.dispose();
    featureName.dispose();
    for (final controller in attributeControllers.values) {
      controller.dispose();
    }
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
                unawaited(_saveSettings());
                unawaited(_syncBackgroundService());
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

  void _openBhuMeterMap({required bool satellite}) {
    if (satellite) {
      _layers.baseMapMode = 0;
      _layers.changed();
    }
    setState(() {
      _bhuMeterActive = false;
      _tabIndex = 2;
      _mapTool = 'area';
      _toolNonce++;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _mapKey.currentState?.activateTool('area');
    });
  }

  Future<void> _showProjectSettings() async {
    final projectName = TextEditingController(text: _projectName);
    final companyName = TextEditingController(text: _companyName);
    final result = await showDialog<({String project, String company})>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Project Settings'),
        content: SizedBox(
          width: 340,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: projectName,
                decoration: const InputDecoration(
                  labelText: 'Project name',
                  isDense: true,
                ),
              ),
              TextField(
                controller: companyName,
                decoration: const InputDecoration(
                  labelText: 'Company name',
                  isDense: true,
                ),
              ),
              const ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text('Coordinate reference'),
                subtitle: Text('WGS84 · UTM Zone 45N'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final project = projectName.text.trim().replaceAll(
                RegExp(r'[\\/:*?"<>|]'),
                '_',
              );
              final company = companyName.text.trim();
              if (project.isEmpty || company.isEmpty) return;
              Navigator.pop(ctx, (project: project, company: company));
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    projectName.dispose();
    companyName.dispose();
    if (result == null) return;
    final prefs = await SharedPreferences.getInstance();
    if (result.project != _projectName) {
      await _savePointsToPrefs();
      final oldName = _projectName;
      final newExists = prefs.containsKey('pts_${result.project}');
      if (newExists) {
        final overwrite = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Replace project?'),
            content: Text(
              'A project named ${result.project} already exists. Replace it with the current project data?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Replace'),
              ),
            ],
          ),
        );
        if (overwrite != true) return;
      }
      await prefs.setString('pts_${result.project}', jsonEncode(
        List.generate(_savedPoints.length, (i) {
          final point = _savedPoints[i];
          return {
            'name': i < _savedNames.length ? _savedNames[i] : 'P${i + 1}',
            'lat': point.latitude,
            'lon': point.longitude,
            'alt': i < _savedAlts.length ? _savedAlts[i] : 0.0,
            'q': i < _savedQualities.length ? _savedQualities[i] : 'GPS',
            'remarks': i < _savedRemarks.length ? _savedRemarks[i] : '',
            'attributes': i < _savedAttributes.length
                ? _savedAttributes[i]
                : <String, String>{},
          };
        }),
      ));
      await prefs.setString(
        'track_${result.project}',
        jsonEncode(
          _track
              .map((point) => [point.latitude, point.longitude])
              .toList(),
        ),
      );
      final wasLocked = prefs.getBool('locked_$oldName') ?? false;
      if (wasLocked) {
        await prefs.setBool('locked_${result.project}', true);
      }
      final oldAttributes =
          prefs.getString('project_attributes_$oldName') ?? '[]';
      await prefs.setString(
        'project_attributes_${result.project}',
        oldAttributes,
      );
      setState(() {
        _projectName = result.project;
        _projectLocked = wasLocked;
        if (oldName != result.project) {
          _projectAttributeNames
            ..clear()
            ..addAll(
              (jsonDecode(oldAttributes) as List).map((v) => v.toString()),
            );
        }
      });
      await prefs.setString('project_name', result.project);
      await prefs.remove('pts_$oldName');
      await prefs.remove('track_$oldName');
      await prefs.setString(
        'track_name_${result.project}',
        prefs.getString('track_name_$oldName') ?? _trackName,
      );
      await prefs.setString(
        'track_remarks_${result.project}',
        prefs.getString('track_remarks_$oldName') ?? _trackRemarks,
      );
      await prefs.remove('track_name_$oldName');
      await prefs.remove('track_remarks_$oldName');
      final photoRecords = prefs.getString('photo_records_$oldName');
      if (photoRecords != null) {
        await prefs.setString('photo_records_${result.project}', photoRecords);
        await prefs.remove('photo_records_$oldName');
      }
      await prefs.remove('locked_$oldName');
      await prefs.remove('pin_$oldName');
      await prefs.remove('project_attributes_$oldName');
    }
    setState(() => _companyName = result.company);
    await prefs.setString('company_name', result.company);
    await _saveSettings();
  }

  Future<void> _showProjectAttributes() async {
    final controller = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: const Text('Project Attributes'),
          content: SizedBox(
            width: 340,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Wrap(
                  spacing: 6,
                  children: [
                    for (final name in _projectAttributeNames)
                      InputChip(
                        label: Text(name),
                        onDeleted: () {
                          setState(() => _projectAttributeNames.remove(name));
                          _saveSettings();
                          update(() {});
                        },
                      ),
                  ],
                ),
                TextField(
                  controller: controller,
                  decoration: InputDecoration(
                    labelText: 'New point field',
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.add),
                      onPressed: () {
                        final name = controller.text.trim();
                        if (name.isEmpty ||
                            _projectAttributeNames.contains(name)) {
                          return;
                        }
                        setState(() => _projectAttributeNames.add(name));
                        controller.clear();
                        _saveSettings();
                        update(() {});
                      },
                    ),
                  ),
                  onSubmitted: (name) {
                    final field = name.trim();
                    if (field.isEmpty ||
                        _projectAttributeNames.contains(field)) {
                      return;
                    }
                    setState(() => _projectAttributeNames.add(field));
                    controller.clear();
                    _saveSettings();
                    update(() {});
                  },
                ),
                const SizedBox(height: 8),
                const Text(
                  'These custom fields are collected when recording points.',
                  style: TextStyle(fontSize: 11, color: Colors.white60),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Done'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
  }

  Future<void> _showSearchDialog() async {
    final query = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Search / Go To'),
        content: SizedBox(
          width: 340,
          child: TextField(
            controller: query,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'Point ID, remark, lat/lon or UTM:E,N',
              hintText: 'P12, boundary, 25.99,86.46 or UTM:500000,2870000',
            ),
            onSubmitted: (_) => _searchMap(query.text, ctx),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => _searchMap(query.text, ctx),
            child: const Text('Find'),
          ),
        ],
      ),
    );
    query.dispose();
  }

  void _searchMap(String raw, BuildContext dialogContext) {
    final value = raw.trim();
    if (value.isEmpty) return;
    final pointIndex = _savedNames.indexWhere(
      (name) => name.toLowerCase().contains(value.toLowerCase()),
    );
    final remarksIndex = _savedRemarks.indexWhere(
      (remarks) => remarks.toLowerCase().contains(value.toLowerCase()),
    );
    final matchedIndex = pointIndex >= 0 ? pointIndex : remarksIndex;
    if (matchedIndex >= 0) {
      final point = _savedPoints[matchedIndex];
      Navigator.pop(dialogContext);
      setState(() => _tabIndex = 2);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _mapKey.currentState?.focusCoordinate(point);
      });
      return;
    }
    final coordinateText = value.toUpperCase().startsWith('UTM:')
        ? value.substring(4)
        : value;
    final parts = coordinateText.split(RegExp(r'[,;\s]+'));
    if (parts.length >= 2) {
      final first = double.tryParse(parts[0]);
      final second = double.tryParse(parts[1]);
      if (first != null && second != null && first.isFinite && second.isFinite) {
        final coordinate = value.toUpperCase().startsWith('UTM:')
            ? SurveyUnits.utm45NToLatLon(second, first)
            : [first, second];
        if (coordinate[0].abs() <= 90 && coordinate[1].abs() <= 180) {
          Navigator.pop(dialogContext);
          setState(() => _tabIndex = 2);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _mapKey.currentState?.focusCoordinate(
              LatLng(coordinate[0], coordinate[1]),
            );
          });
          return;
        }
      }
    }
    _toast('No matching point or valid coordinate found');
  }

  Future<void> _showFeatureList() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Feature List (${_savedPoints.length} points)'),
        content: SizedBox(
          width: 390,
          height: MediaQuery.of(ctx).size.height * 0.55,
          child: ListView(
            children: [
              for (var i = 0; i < _savedPoints.length; i++)
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.place, color: Colors.cyanAccent),
                  title: Text(
                    i < _savedNames.length ? _savedNames[i] : 'P${i + 1}',
                  ),
                  subtitle: Text(
                    i < _savedRemarks.length && _savedRemarks[i].isNotEmpty
                        ? _savedRemarks[i]
                        : i < _savedQualities.length
                            ? _savedQualities[i]
                            : 'GPS',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: PopupMenuButton<String>(
                    onSelected: (action) {
                      if (action == 'edit') {
                        _renamePoint(i, () {});
                      } else if (action == 'delete') {
                        _deletePoint(i);
                      } else if (action == 'stakeout') {
                        Navigator.pop(ctx);
                        _startStakeout(i);
                      } else if (action == 'move') {
                        Navigator.pop(ctx);
                        setState(() => _tabIndex = 2);
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          _mapKey.currentState?.beginMovingPoint(i);
                        });
                      } else if (action == 'zoom') {
                        Navigator.pop(ctx);
                        setState(() => _tabIndex = 2);
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          _mapKey.currentState?.focusCoordinate(
                            _savedPoints[i],
                          );
                        });
                      }
                    },
                    itemBuilder: (context) => const [
                      PopupMenuItem(value: 'edit', child: Text('Edit name')),
                      PopupMenuItem(value: 'move', child: Text('Move point')),
                      PopupMenuItem(value: 'zoom', child: Text('Zoom to')),
                      PopupMenuItem(value: 'stakeout', child: Text('Stakeout')),
                      PopupMenuItem(value: 'delete', child: Text('Delete')),
                    ],
                  ),
                  onTap: () => _showPointDetail(i),
                ),
              if (_track.isNotEmpty)
                Builder(
                  builder: (context) {
                    var length = 0.0;
                    for (var i = 1; i < _track.length; i++) {
                      length += SurveyUnits.haversineMeters(
                        _track[i - 1].latitude,
                        _track[i - 1].longitude,
                        _track[i].latitude,
                        _track[i].longitude,
                      );
                    }
                    return ListTile(
                      dense: true,
                      leading: Icon(
                        Icons.route,
                        color: _trackRecord
                            ? Colors.greenAccent
                            : Colors.white70,
                      ),
                      title: Text(_trackName),
                      subtitle: Text(
                        '${_track.length} vertices · ${length.toStringAsFixed(2)} m'
                        '${_trackRemarks.isEmpty ? '' : ' · $_trackRemarks'}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () {
                        Navigator.pop(ctx);
                        setState(() => _tabIndex = 2);
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          _mapKey.currentState?.zoomToPoints(_track);
                        });
                      },
                      trailing: PopupMenuButton<String>(
                        onSelected: (action) async {
                          if (action == 'stakeout') {
                            if (_projectLocked) {
                              _showProjectLockedAlert();
                              return;
                            }
                            final endpoint = _track.last;
                            _addManualPoint(
                              '${_trackName}_End',
                              endpoint.latitude,
                              endpoint.longitude,
                            );
                            Navigator.pop(ctx);
                            _startStakeout(_savedPoints.length - 1);
                          } else if (action == 'clear') {
                            if (_projectLocked) {
                              _showProjectLockedAlert();
                              return;
                            }
                            final confirm = await showDialog<bool>(
                              context: context,
                              builder: (dialog) => AlertDialog(
                                title: const Text('Delete track?'),
                                content: Text('Delete $_trackName?'),
                                actions: [
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.pop(dialog, false),
                                    child: const Text('Cancel'),
                                  ),
                                  FilledButton(
                                    onPressed: () =>
                                        Navigator.pop(dialog, true),
                                    child: const Text('Delete'),
                                  ),
                                ],
                              ),
                            );
                            if (confirm != true) return;
                            setState(() {
                              _track.clear();
                              _trackRecord = false;
                            });
                            unawaited(_savePointsToPrefs());
                            unawaited(_saveSettings());
                            unawaited(_syncBackgroundService());
                          }
                        },
                        itemBuilder: (context) => const [
                          PopupMenuItem(
                            value: 'stakeout',
                            child: Text('Stakeout endpoint'),
                          ),
                          PopupMenuItem(
                            value: 'clear',
                            child: Text('Delete track'),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              for (final layer in _layers.layers)
                for (var i = 0; i < layer.polygons.length; i++)
                  Builder(
                    builder: (context) {
                      final polygon = layer.polygons[i];
                      return ListTile(
                        dense: true,
                        leading: const Icon(
                          Icons.pentagon_outlined,
                          color: Colors.orangeAccent,
                        ),
                        title: Text(
                          layer.isRecordedFeature
                              ? layer.name
                              : '${layer.name} · Polygon ${i + 1}',
                        ),
                        subtitle: Text(
                          '${SurveyUnits.formatArea(_polygonAreaSqM(polygon.points))}'
                          '${layer.remarks.isEmpty ? '' : ' · ${layer.remarks}'}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () {
                          Navigator.pop(ctx);
                          setState(() => _tabIndex = 2);
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            _mapKey.currentState?.zoomToPoints(polygon.points);
                          });
                        },
                        trailing: PopupMenuButton<String>(
                          onSelected: (action) async {
                            if (action == 'stakeout' &&
                                polygon.points.isNotEmpty) {
                              if (_projectLocked) {
                                _showProjectLockedAlert();
                                return;
                              }
                              final vertex = polygon.points.first;
                              _addManualPoint(
                                '${layer.name}_Stake',
                                vertex.latitude,
                                vertex.longitude,
                              );
                              Navigator.pop(ctx);
                              _startStakeout(_savedPoints.length - 1);
                            } else if (action == 'delete') {
                              _removeLayerFeature(
                                layer,
                                polygonIndex: i,
                              );
                              if (layer.isRecordedFeature) {
                                Navigator.pop(ctx);
                                await _showFeatureList();
                              }
                            } else if (action == 'edit' &&
                                layer.isRecordedFeature) {
                              await _editRecordedGeometry(layer);
                              if (mounted) {
                                Navigator.pop(ctx);
                                await _showFeatureList();
                              }
                            }
                          },
                          itemBuilder: (context) => [
                            if (layer.isRecordedFeature)
                              const PopupMenuItem(
                                value: 'edit',
                                child: Text('Edit name / remarks'),
                              ),
                            PopupMenuItem(
                              value: 'stakeout',
                              child: Text('Stakeout first vertex'),
                            ),
                            const PopupMenuItem(
                              value: 'delete',
                              child: Text('Delete polygon'),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
              for (final layer in _layers.layers)
                for (var i = 0; i < layer.lines.length; i++)
                  Builder(
                    builder: (context) {
                      final line = layer.lines[i];
                      var length = 0.0;
                      for (var j = 1; j < line.points.length; j++) {
                        length += SurveyUnits.haversineMeters(
                          line.points[j - 1].latitude,
                          line.points[j - 1].longitude,
                          line.points[j].latitude,
                          line.points[j].longitude,
                        );
                      }
                      return ListTile(
                        dense: true,
                        leading: const Icon(
                          Icons.timeline,
                          color: Colors.lightBlueAccent,
                        ),
                        title: Text(
                          layer.isRecordedFeature
                              ? layer.name
                              : '${layer.name} · Line ${i + 1}',
                        ),
                        subtitle: Text(
                          '${line.points.length} vertices · ${length.toStringAsFixed(2)} m'
                          '${layer.remarks.isEmpty ? '' : ' · ${layer.remarks}'}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () {
                          Navigator.pop(ctx);
                          setState(() => _tabIndex = 2);
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            _mapKey.currentState?.zoomToPoints(line.points);
                          });
                        },
                        trailing: PopupMenuButton<String>(
                          onSelected: (action) async {
                            if (action == 'stakeout' && line.points.isNotEmpty) {
                              if (_projectLocked) {
                                _showProjectLockedAlert();
                                return;
                              }
                              final vertex = line.points.first;
                              _addManualPoint(
                                '${layer.name}_Stake',
                                vertex.latitude,
                                vertex.longitude,
                              );
                              Navigator.pop(ctx);
                              _startStakeout(_savedPoints.length - 1);
                            } else if (action == 'delete') {
                              _removeLayerFeature(layer, lineIndex: i);
                              if (layer.isRecordedFeature) {
                                Navigator.pop(ctx);
                                await _showFeatureList();
                              }
                            } else if (action == 'edit' &&
                                layer.isRecordedFeature) {
                              await _editRecordedGeometry(layer);
                              if (mounted) {
                                Navigator.pop(ctx);
                                await _showFeatureList();
                              }
                            }
                          },
                          itemBuilder: (context) => [
                            if (layer.isRecordedFeature)
                              const PopupMenuItem(
                                value: 'edit',
                                child: Text('Edit name / remarks'),
                              ),
                            PopupMenuItem(
                              value: 'stakeout',
                              child: Text('Stakeout first vertex'),
                            ),
                            const PopupMenuItem(
                              value: 'delete',
                              child: Text('Delete line'),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
            ],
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

  void _removeLayerFeature(
    MapLayer layer, {
    int? lineIndex,
    int? polygonIndex,
  }) {
    if (_projectLocked) {
      _showProjectLockedAlert();
      return;
    }
    if (lineIndex != null &&
        lineIndex >= 0 &&
        lineIndex < layer.lines.length) {
      layer.lines = List.of(layer.lines)..removeAt(lineIndex);
    }
    if (polygonIndex != null &&
        polygonIndex >= 0 &&
        polygonIndex < layer.polygons.length) {
      layer.polygons = List.of(layer.polygons)..removeAt(polygonIndex);
    }
    if (layer.isRecordedFeature &&
        layer.lines.isEmpty &&
        layer.polygons.isEmpty) {
      _layers.remove(layer);
    }
    _layers.changed();
    if (layer.isRecordedFeature) _persistRecordedGeometryLayers();
    _toast('Feature deleted from ${layer.name}');
  }

  Future<void> _editRecordedGeometry(MapLayer layer) async {
    if (_projectLocked) {
      _showProjectLockedAlert();
      return;
    }
    final name = TextEditingController(text: layer.name);
    final remarks = TextEditingController(text: layer.remarks);
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Edit Feature'),
        content: SizedBox(
          width: 320,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                decoration: const InputDecoration(
                  labelText: 'Feature name',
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
            ],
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
    if (saved == true && name.text.trim().isNotEmpty) {
      layer
        ..name = name.text.trim()
        ..remarks = remarks.text.trim();
      _layers.changed();
      await _saveRecordedGeometryLayers();
      _toast('Feature updated');
    } else if (saved == true) {
      _toast('Feature name cannot be empty');
    }
    name.dispose();
    remarks.dispose();
  }

  double _polygonAreaSqM(List<LatLng> points) {
    if (points.length < 3) return 0;
    final utm = points
        .map((point) => SurveyUnits.latLonToUtm45N(
              point.latitude,
              point.longitude,
            ))
        .toList();
    var area = 0.0;
    for (var i = 0; i < utm.length; i++) {
      final current = utm[i];
      final next = utm[(i + 1) % utm.length];
      area += current[1] * next[0] - next[1] * current[0];
    }
    return area.abs() / 2;
  }

  Future<void> _showPointDetail(int index) async {
    final point = _savedPoints[index];
    final utm = SurveyUnits.latLonToUtm45N(point.latitude, point.longitude);
    final name = index < _savedNames.length
        ? _savedNames[index]
        : 'P${index + 1}';
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(name),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'UTM 45N: E ${utm[1].toStringAsFixed(3)}, N ${utm[0].toStringAsFixed(3)} m',
            ),
            Text(
              'Lat/Lon: ${point.latitude.toStringAsFixed(7)}, ${point.longitude.toStringAsFixed(7)}',
            ),
            if (index < _savedRemarks.length &&
                _savedRemarks[index].isNotEmpty)
              Text('Remarks: ${_savedRemarks[index]}'),
            for (final entry in index < _savedAttributes.length
                ? _savedAttributes[index].entries
                : const <MapEntry<String, String>>[])
              Text('${entry.key}: ${entry.value}'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              _startStakeout(index);
            },
            child: const Text('Stakeout'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              _renamePoint(index, () {});
            },
            child: const Text('Edit name'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final qColor = _liveFixColor();
    final skySatellites = _currentSkyplotSatellites;
    final skySatellitesInUse =
        skySatellites.where((satellite) => satellite.usedInFix).length;
    final corsColor = _ntripConnected
        ? Colors.greenAccent
        : _ntripWanted
        ? Colors.amberAccent
        : Colors.redAccent;

    return Scaffold(
      drawer: _bhuMeterActive
          ? null
          : Drawer(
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
            ..._buildDrawerSections(),
            const Divider(height: 1),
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
              title: const Text('Voice Alerts'),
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
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: _voiceGenderSelector(),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.timeline, color: Colors.greenAccent),
              title: const Text('Track Recording'),
              subtitle: Text('${_track.length} track points'),
              value: _trackRecord,
              onChanged: (v) {
                setState(() => _trackRecord = v);
                _saveSettings();
                unawaited(_syncBackgroundService());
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
                unawaited(_savePointsToPrefs());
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
          _bhuMeterActive ? 'Bhu Meter' : _projectName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        actions: _bhuMeterActive
            ? const []
            : [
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
        bottom: !_bhuMeterActive && _tabIndex == 2
            ? PreferredSize(
                preferredSize: const Size.fromHeight(62),
                child: Container(
                  height: 62,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: Color.alphaBlend(
                      qColor.withOpacity(0.14),
                      const Color(0xFF101722),
                    ),
                    border: Border(
                      bottom: BorderSide(
                        color: qColor.withOpacity(0.55),
                        width: 1.5,
                      ),
                    ),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          InkWell(
                            onTap: _showGnssConnectionDialog,
                            child: Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: Icon(
                                _usbDisconnected
                                    ? Icons.usb_off
                                    : Icons.sensors,
                                size: 19,
                                color: qColor,
                              ),
                            ),
                          ),
                          Text(
                            _statusBarFixLabel,
                            maxLines: 1,
                            style: TextStyle(
                              color: qColor,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.3,
                            ),
                          ),
                          const Spacer(),
                          InkWell(
                            onTap: _showSkyplotDialog,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.satellite_alt,
                                  size: 17,
                                  color: qColor,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  '${skySatellites.length} / $skySatellitesInUse',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Spacer(),
                          InkWell(
                            onTap: _showCorsDialog,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 5),
                              child: Icon(
                                Icons.cloud,
                                size: 19,
                                color: corsColor,
                              ),
                            ),
                          ),
                          InkWell(
                            onTap: _showAppDoctor,
                            child: const Padding(
                              padding: EdgeInsets.only(left: 5),
                              child: Icon(
                                Icons.psychology_alt,
                                size: 19,
                                color: Colors.cyanAccent,
                              ),
                            ),
                          ),
                        ],
                      ),
                      InkWell(
                        onTap: _showGnssStatusDialog,
                        child: SizedBox(
                          width: double.infinity,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.timer_outlined,
                                  size: 13,
                                  color: Colors.white70,
                                ),
                                const SizedBox(width: 2),
                                Text(
                                  'Age: ${_currentDiffAgeSeconds == null ? '—' : '${_currentDiffAgeSeconds!.toStringAsFixed(1)}s'}',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Text(
                                  'ΔH: ${_fmtAcc(_fix.hAcc)}',
                                  style: const TextStyle(
                                    color: Colors.cyanAccent,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Text(
                                  'ΔV: ${_fmtAcc(_fix.vAcc)}',
                                  style: const TextStyle(
                                    color: Colors.cyanAccent,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Text(
                                  'CORS: ${_corsBaseDistanceKm == null ? '—' : '${_corsBaseDistanceKm!.toStringAsFixed(1)} km'}',
                                  style: TextStyle(
                                    color: corsColor,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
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
      body: _bhuMeterActive
          ? BhuMeterPage(onOpenMapMeasurement: _openBhuMeterMap)
          : IndexedStack(
              index: _tabIndex,
              children: [
                _buildProjectTab(),
                _buildCompactDeviceTab(),
                MapPage(
                  key: _mapKey,
                  fix: _fix,
                  statusColor: _liveFixColor(),
                  projectLocked: _projectLocked,
                  lowPowerMode: _lowPowerMode,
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
                  onOpenBhuMeter: () => setState(() => _bhuMeterActive = true),
                  onOpenPointsTab: _openPointsDatabase,
                  onAddManualPoint: _addManualPoint,
                  onMovePoint: _movePoint,
                  onDeletePoint: _deletePoint,
                  onSpeak: _speak,
                  onGeometrySaved: (_) => _persistRecordedGeometryLayers(),
                ),
                _buildToolsTab(),
              ],
            ),
      bottomNavigationBar: SafeArea(
        child: Row(
          children: [
            if (_bhuMeterActive)
              IconButton(
                tooltip: 'Switch to M.F PLUS Survey',
                onPressed: () => setState(() => _bhuMeterActive = false),
                icon: const Icon(Icons.swap_horiz, color: Colors.cyanAccent),
              ),
            if (!_bhuMeterActive && _tabIndex != 2)
              Expanded(
                child: BottomNavigationBar(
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
              )
            else
              const Spacer(),
          ],
        ),
      ),
    );
  }
}

enum _SupervisorAutoFix {
  usbReconnect,
  phoneGps,
  corsReconnect,
  tts,
  powerMode,
}

class AppSupervisorSnapshot {
  const AppSupervisorSnapshot({
    required this.roverConnected,
    required this.usingPhoneGps,
    required this.usbConnected,
    required this.bluetoothConnected,
    required this.usbDisconnected,
    required this.gnssFresh,
    required this.rtKFixed,
    required this.satelliteCount,
    required this.satelliteUsedCount,
    required this.pdop,
    required this.ntripWanted,
    required this.ntripConnected,
    required this.correctionFresh,
    required this.corsBaseDistanceKm,
    required this.batteryLevel,
    required this.lowPowerMode,
    required this.projectLocked,
    required this.savedPointCount,
    required this.stakeoutActive,
    required this.layerCount,
    required this.vectorLayerCount,
    required this.vectorSegmentCount,
    required this.vectorCullingActive,
    required this.lowPowerVectorThrottleActive,
    required this.incompleteGeoreferenceCount,
    required this.ttsReady,
    required this.databaseReady,
  });

  final bool roverConnected;
  final bool usingPhoneGps;
  final bool usbConnected;
  final bool bluetoothConnected;
  final bool usbDisconnected;
  final bool gnssFresh;
  final bool rtKFixed;
  final int satelliteCount;
  final int satelliteUsedCount;
  final double pdop;
  final bool ntripWanted;
  final bool ntripConnected;
  final bool correctionFresh;
  final double? corsBaseDistanceKm;
  final int batteryLevel;
  final bool lowPowerMode;
  final bool projectLocked;
  final int savedPointCount;
  final bool stakeoutActive;
  final int layerCount;
  final int vectorLayerCount;
  final int vectorSegmentCount;
  final bool vectorCullingActive;
  final bool lowPowerVectorThrottleActive;
  final int incompleteGeoreferenceCount;
  final bool ttsReady;
  final bool databaseReady;
}

class _SupervisorFinding {
  _SupervisorFinding({
    required this.title,
    required this.hindiAdvice,
    required this.critical,
    this.autoFixType,
  });

  final String title;
  final String hindiAdvice;
  final bool critical;
  final _SupervisorAutoFix? autoFixType;
  Future<void> Function()? autoFix;
}

class AppSupervisorEngine {
  static List<_SupervisorFinding> diagnose(AppSupervisorSnapshot s) {
    final findings = <_SupervisorFinding>[];

    if (s.usbDisconnected || (!s.roverConnected && s.bluetoothConnected == false)) {
      findings.add(_SupervisorFinding(
        title: 'Hardware / GNSS',
        hindiAdvice:
            'Hardware में कमी: बाहरी रोवर जुड़ा नहीं है। असली कारण USB कनेक्शन या Bluetooth लिंक बंद है। '
            'केबल फिर लगाएँ या Bluetooth चुनें; ऐप अभी Phone GPS fallback में जा सकता है.',
        critical: s.usbDisconnected,
        autoFixType: s.usbConnected
            ? _SupervisorAutoFix.usbReconnect
            : _SupervisorAutoFix.phoneGps,
      ));
    } else if (!s.gnssFresh) {
      findings.add(_SupervisorFinding(
        title: 'GNSS Data Flow',
        hindiAdvice:
            'GNSS डेटा 1.5 सेकंड से नहीं आ रहा। असली कारण हो सकता है USB timeout, wrong baud/ke प्रसारण बंद। '
            'केबल दोबारा लगाएँ या 460800 baud जाँचें; यहाँ Phone GPS fallback सुरक्षित रहेगा.',
        critical: true,
        autoFixType: _SupervisorAutoFix.phoneGps,
      ));
    } else {
      findings.add(_SupervisorFinding(
        title: 'Hardware / GNSS',
        hindiAdvice:
            '${s.usbConnected ? 'USB' : s.bluetoothConnected ? 'Bluetooth' : 'Phone GPS'} लिंक; '
            '${s.rtKFixed ? 'RTK Fixed' : 'RTK Float/अन्य'}। '
            'Satellites: ${s.satelliteUsedCount} in use / ${s.satelliteCount} रिपोर्टेड, '
            'PDOP ${s.pdop.toStringAsFixed(1)}.'
            '${s.rtKFixed ? '' : ' Fixed के लिए CORS और खुला आकाश जाँचें.'}',
        critical: false,
      ));
    }

    findings.add(_SupervisorFinding(
      title: 'QGIS R-Tree + GPU Vector Engine / CAD Performance',
      hindiAdvice: 'QGIS R-Tree + GPU Vector Engine सक्रिय है (${s.vectorLayerCount} सक्रिय लेयर / '
          '${s.vectorSegmentCount} सेगमेंट); '
          '${s.vectorCullingActive ? 'viewport bounding-box culling चालू है' : 'viewport culling बंद है'}। '
          '${s.vectorSegmentCount >= 50000 || s.lowPowerVectorThrottleActive ? 'भारी डेटा/Low-Power स्थिति के कारण render throttle सक्रिय है; ' : ''}'
          'R-Tree viewport culling और raw-vertex batching 60–120 FPS लक्ष्य हेतु रेंडरिंग का काम घटाते हैं; वास्तविक FPS डिवाइस/डेटा पर निर्भर है। '
          '${s.incompleteGeoreferenceCount > 0 ? 'Ungeoreferenced CAD/image लेयर को पहले नियंत्रण बिंदुओं से Georeference करें, फिर Apply करें।' : 'लेयर स्वास्थ्य सामान्य है।'}',
      critical: !s.vectorCullingActive ||
          (s.vectorSegmentCount >= 50000 &&
              !s.lowPowerVectorThrottleActive),
    ));

    if (s.ntripWanted) {
      findings.add(
        s.ntripConnected && s.correctionFresh
            ? _SupervisorFinding(
                title: 'CORS / NTRIP',
                hindiAdvice:
                    s.corsBaseDistanceKm == null
                        ? 'CORS डेटा बह रहा है, लेकिन बेस स्थिति अभी RTCM में नहीं मिली। Mountpoint मान्य है; इसलिए दूरी तब तक नहीं दिखाई जाएगी.'
                        : 'CORS डेटा ठीक बह रहा है। बेस से दूरी ${s.corsBaseDistanceKm!.toStringAsFixed(1)} km है.',
                critical: false,
              )
            : _SupervisorFinding(
                title: 'CORS / NTRIP',
                hindiAdvice:
                    'CORS RTCM डेटा रुक गया है या कनेक्शन अधूरा है। असली कारण internet/mountpoint या socket timeout हो सकता है।'
                    ' ऑटो-रीकनेक्शन चालू है.',
                critical: true,
                autoFixType: _SupervisorAutoFix.corsReconnect,
              ),
      );
    } else {
      findings.add(_SupervisorFinding(
        title: 'CORS / NTRIP',
        hindiAdvice:
            'CORS अभी बंद है। RTK सुधार नहीं मिलेंगे; सत्यापित Host, Port और Mountpoint डालकर CORS शुरू करें.',
        critical: false,
      ));
    }

    if (s.incompleteGeoreferenceCount > 0) {
      findings.add(_SupervisorFinding(
        title: 'Map / Georeferencing',
        hindiAdvice:
            '${s.incompleteGeoreferenceCount} image/DXF लेयर में Georeferencing अधूरी है। असली कारण कम control points या लागू न करना है।'
            ' पहले सभी लेयर के लिए GCP जोड़कर Apply करें.',
        critical: true,
      ));
    } else {
      findings.add(_SupervisorFinding(
        title: 'Map / Georeferencing',
        hindiAdvice:
            'Map modules ठीक हैं। सक्रिय लेयरें ${s.layerCount} हैं; DXF/KML/KML और वेक्टर rendering पर कोई अधूरी Georeferencing नहीं मिली.',
        critical: false,
      ));
    }

    if (s.savedPointCount == 0) {
      findings.add(_SupervisorFinding(
        title: 'Survey / Stakeout / COGO',
        hindiAdvice:
            'Survey में कोई रिकॉर्डेड point नहीं है। असली कमी saved points की है; Record Point करें, तभी Stakeout और COGO सहज चलेगा.',
        critical: false,
      ));
    } else {
      findings.add(_SupervisorFinding(
        title: 'Survey / Stakeout / COGO',
        hindiAdvice:
            s.projectLocked
                ? 'Project Locked है; data सुरक्षित है पर editing/change बंद है. ${s.savedPointCount} recorded points हैं।'
                : s.stakeoutActive
                    ? 'Stakeout/COGO target सक्रिय है और ${s.savedPointCount} saved points उपलब्ध हैं.'
                    : '${s.savedPointCount} saved points हैं और project editing की स्थिति ठीक है.',
        critical: false,
      ));
    }

    if (!s.ttsReady) {
      findings.add(_SupervisorFinding(
        title: 'Bhu Meter / Storage / TTS',
        hindiAdvice:
            'TTS आवाज़ इंजन तैयार नहीं है। असली कारण engine initialize न होना या भाषा उपलब्ध न होना हो सकता है.',
        critical: false,
        autoFixType: _SupervisorAutoFix.tts,
      ));
    } else {
      findings.add(_SupervisorFinding(
        title: 'Bhu Meter / Storage / TTS',
        hindiAdvice:
            'Bhu Meter और database/storage उपलब्ध हैं। TTS engine तैयार है; export और area-calculation modules usable हैं.',
        critical: false,
      ));
    }

    if (s.batteryLevel < 15 || s.lowPowerMode) {
      findings.add(_SupervisorFinding(
        title: 'Power / Memory',
        hindiAdvice:
            'बैटरी ${s.batteryLevel}% या उससे कम है। भारी map rebuild/logging से battery drain हो सकता है; low-power throttle चलाएँ.',
        critical: true,
        autoFixType: _SupervisorAutoFix.powerMode,
      ));
    } else {
      findings.add(_SupervisorFinding(
        title: 'Power / Memory',
        hindiAdvice:
            'बैटरी ${s.batteryLevel}% है। Memory और background rebuild सामान्य सीमाओं में रखें; heavy zoom पर simplification सक्रिय रखें.',
        critical: false,
      ));
    }

    if (!s.databaseReady) {
      findings.add(_SupervisorFinding(
        title: 'Database',
        hindiAdvice:
            'Project database response नहीं दे रही। असली कारण storage permission या file lock हो सकता है.',
        critical: true,
      ));
    }
    return findings;
  }
}

class _SatelliteSignal {
  const _SatelliteSignal({
    required this.talker,
    required this.id,
    required this.elevation,
    required this.azimuth,
    required this.snr,
    required this.usedInFix,
  });

  final String talker;
  final int id;
  final double elevation;
  final double azimuth;
  final double snr;
  final bool usedInFix;

  String get displayId {
    final prefix = switch (talker) {
      'G' || 'GP' || 'GN' => 'G',
      'R' || 'GL' => 'R',
      'E' || 'GA' => 'E',
      'B' || 'GB' || 'BD' => 'B',
      'J' || 'GQ' => 'J',
      'I' || 'GI' => 'I',
      'S' || 'SB' => 'S',
      _ => talker,
    };
    return '$prefix$id';
  }
}

Color _satelliteSnrColor(double snr) {
  if (snr >= 35) return Colors.greenAccent;
  if (snr >= 25) return Colors.amberAccent;
  return Colors.lightBlueAccent;
}

class _SkyplotPainter extends CustomPainter {
  _SkyplotPainter(this.satellites);

  final List<_SatelliteSignal> satellites;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.shortestSide * 0.40;
    final ringPaint = Paint()
      ..color = Colors.white38
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final minorSpokePaint = Paint()
      ..color = Colors.white12
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8;

    for (final elevation in const [0, 30, 60]) {
      final r = radius * (1 - elevation / 90);
      canvas.drawCircle(center, r, ringPaint);
      final label = TextPainter(
        text: TextSpan(
          text: '$elevation°',
          style: const TextStyle(fontSize: 8.5, color: Colors.white70),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      label.paint(canvas, Offset(center.dx + 3, center.dy - r + 2));
    }

    const azLabels = [
      'N', '30', '60', 'E', '120', '150', 'S', '210', '240', 'W', '300', '330',
    ];
    for (var i = 0; i < 12; i++) {
      final deg = i * 30.0;
      final rad = deg * pi / 180;
      final isCardinal = i % 3 == 0;
      canvas.drawLine(
        center,
        Offset(center.dx + radius * sin(rad), center.dy - radius * cos(rad)),
        isCardinal ? ringPaint : minorSpokePaint,
      );
      final tp = TextPainter(
        text: TextSpan(
          text: azLabels[i],
          style: TextStyle(
            fontSize: isCardinal ? 10.5 : 8.5,
            fontWeight: isCardinal ? FontWeight.w800 : FontWeight.w500,
            color: isCardinal ? Colors.white : Colors.white70,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final labelDist = radius + 12;
      tp.paint(
        canvas,
        Offset(
          center.dx + labelDist * sin(rad) - tp.width / 2,
          center.dy - labelDist * cos(rad) - tp.height / 2,
        ),
      );
    }

    for (final satellite in satellites) {
      final angle = satellite.azimuth * pi / 180;
      final distance = radius * (1 - satellite.elevation / 90);
      final point = Offset(
        center.dx + distance * sin(angle),
        center.dy - distance * cos(angle),
      );
      final color = _satelliteSnrColor(satellite.snr);
      final used = satellite.usedInFix;
      final r = used ? 5.0 : 4.5;
      final paint = Paint()
        ..color = color
        ..style = used ? PaintingStyle.fill : PaintingStyle.stroke
        ..strokeWidth = 1.5;

      switch (satellite.talker) {
        case 'R' || 'GL':
          final path = Path()
            ..moveTo(point.dx, point.dy - r)
            ..lineTo(point.dx + r * 0.95, point.dy + r * 0.8)
            ..lineTo(point.dx - r * 0.95, point.dy + r * 0.8)
            ..close();
          canvas.drawPath(path, paint);
        case 'E' || 'GA':
          canvas.drawRect(
            Rect.fromCenter(center: point, width: r * 1.8, height: r * 1.8),
            paint,
          );
        case 'B' || 'GB' || 'BD':
          final path = Path()
            ..moveTo(point.dx, point.dy - r * 1.1)
            ..lineTo(point.dx + r * 1.1, point.dy)
            ..lineTo(point.dx, point.dy + r * 1.1)
            ..lineTo(point.dx - r * 1.1, point.dy)
            ..close();
          canvas.drawPath(path, paint);
        case 'S' || 'SB' || 'GS':
          final starPaint = Paint()
            ..color = used ? color : color.withOpacity(0.75)
            ..style = PaintingStyle.stroke
            ..strokeWidth = used ? 2.2 : 1.2
            ..strokeCap = StrokeCap.round;
          for (var k = 0; k < 3; k++) {
            final a = k * pi / 3;
            canvas.drawLine(
              Offset(point.dx - r * cos(a), point.dy - r * sin(a)),
              Offset(point.dx + r * cos(a), point.dy + r * sin(a)),
              starPaint,
            );
          }
        default:
          canvas.drawCircle(point, r, paint);
      }

      final id = TextPainter(
        text: TextSpan(
          text: satellite.displayId,
          style: TextStyle(
            fontSize: 7.5,
            color: used ? Colors.white : Colors.white70,
            fontWeight: used ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      id.paint(canvas, Offset(point.dx + r + 2, point.dy - id.height / 2));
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
      final topLabel = TextPainter(
        text: TextSpan(
          text: satellite == null ? '—' : satellite.snr.toStringAsFixed(0),
          style: const TextStyle(fontSize: 8, color: Colors.white70),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: barWidth);
      topLabel.paint(
        canvas,
        Offset(
          i * (barWidth + gap) + (barWidth - topLabel.width) / 2,
          0,
        ),
      );
      final bottomLabel = TextPainter(
        text: TextSpan(
          text: satellite?.displayId ?? '',
          style: const TextStyle(fontSize: 7, color: Colors.white70),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: barWidth);
      bottomLabel.paint(
        canvas,
        Offset(
          i * (barWidth + gap) + (barWidth - bottomLabel.width) / 2,
          size.height - bottomLabel.height,
        ),
      );
      final barTop = topLabel.height + 2;
      final barBottom = size.height - bottomLabel.height - 3;
      final barHeight = (barBottom - barTop).clamp(0, double.infinity);
      final height = satellite == null
          ? 0.0
          : (satellite.snr / 60 * barHeight)
              .clamp(2, barHeight)
              .toDouble();
      final paint = Paint()
        ..color = satellite == null
            ? Colors.white24
            : _satelliteSnrColor(satellite.snr);
      canvas.drawRect(
        Rect.fromLTWH(
          i * (barWidth + gap),
          barBottom - height,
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
