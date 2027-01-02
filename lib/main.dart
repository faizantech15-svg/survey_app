import 'dart:math';
import 'dart:math' as math;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'survey_settings.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_blue_classic/flutter_blue_classic.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path/path.dart' as p;
import 'package:usb_serial/usb_serial.dart';

import 'map_page.dart';
import 'nmea.dart';
import 'rtk_core.dart';
import 'secret_prefs.dart';
import 'rover_layer.dart';
import 'ntrip.dart';
import 'survey_ai.dart';
import 'survey_theme.dart';
import 'units.dart';
import 'pro_survey.dart';
import 'track_codec.dart';
import 'cogo_tools.dart';
import 'line_stakeout.dart';
import 'auto_topo.dart';
import 'dxf_export.dart';
import 'khesra_search.dart';
import 'survey_report.dart';
import 'ai_copilot.dart';
import 'ai_pending.dart';
import 'ai_scan.dart';
import 'file_intent.dart';
import 'data_safety.dart';
import 'owned_save_queue.dart';
import 'project_loader.dart';
import 'project_archive.dart';
import 'project_restore.dart';
import 'public_storage.dart';

Future<void> _pruneStaleTempCache() async {
  try {
    final tmp = await getTemporaryDirectory();
    if (!await tmp.exists()) return;
    final cutoff = DateTime.now().subtract(const Duration(hours: 6));
    await for (final ent in tmp.list(followLinks: false)) {
      try {
        final st = await ent.stat();
        if (st.modified.isBefore(cutoff)) {
          await ent.delete(recursive: true);
        }
      } catch (_) {}
    }
  } catch (_) {}
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    debugPrint('MF_PLUS_ERR: ${details.exceptionAsString()}');
  };
  WidgetsBinding.instance.platformDispatcher.onError = (error, stack) {
    debugPrint('MF_PLUS_ASYNC_ERR: $error\n$stack');
    return true;
  };
  runApp(const MfPlusSurveyApp());
}

class MfPlusSurveyApp extends StatelessWidget {
  const MfPlusSurveyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: SurveyTheme.sunlightMode,
      builder: (_, isSun, __) => MaterialApp(
        title: 'M.F PLUS',
        debugShowCheckedModeBanner: false,
        theme: isSun ? SurveyTheme.sunlightTheme() : SurveyTheme.darkTheme(),
        home: const SplashScreen(),
      ),
    );
  }
}

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with TickerProviderStateMixin {
  late AnimationController _ctrl;
  bool _navigated = false;
  late AnimationController _pulseCtrl;
  late Animation<double> _fade;
  late Animation<double> _scale;
  late Animation<double> _taglineFade;
  late Animation<Offset> _taglineSlide;
  String _companyName = 'M.F PLUS';

  @override
  void initState() {
    super.initState();
    Future<void>.delayed(
        const Duration(seconds: 5), () => unawaited(_pruneStaleTempCache()));
    _loadCompanyName();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    );
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    )..repeat();
    _fade = CurvedAnimation(parent: _ctrl, curve: Curves.easeIn);
    _scale = Tween<double>(
      begin: 0.85,
      end: 1.0,
    ).animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOutBack));
    _taglineFade = CurvedAnimation(
      parent: _ctrl,
      curve: const Interval(0.35, 0.95, curve: Curves.easeOut),
    );
    _taglineSlide = Tween<Offset>(
      begin: const Offset(0, 0.45),
      end: Offset.zero,
    ).animate(
      CurvedAnimation(
        parent: _ctrl,
        curve: const Interval(0.35, 0.95, curve: Curves.easeOutCubic),
      ),
    );
    _ctrl.forward();
  }

  Future<void> _loadCompanyName() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString('company_name');
    if (saved != null && saved.trim().isNotEmpty && mounted) {
      setState(() => _companyName = saved.trim());
    }
    if (mounted && !_navigated) {
      _navigated = true;
      _ctrl.stop();
      _pulseCtrl.stop();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const SurveyHomePage()),
        );
      });
    }
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.of(context).disableAnimations) {
      _ctrl.value = 1.0;
      _pulseCtrl.stop();
      _pulseCtrl.value = 0.0;
    }
  }

  @override
  Widget build(BuildContext context) {
    const bgMidnight = Color(0xFF060A12);
    const emerald = Color(0xFF00E676);
    const cyan = Color(0xFF00E5FF);
    const gold = Color(0xFF10B981);

    return Scaffold(
      backgroundColor: bgMidnight,
      body: Center(
        child: FadeTransition(
          opacity: _fade,
          child: ScaleTransition(
            scale: _scale,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AnimatedBuilder(
                  animation: _pulseCtrl,
                  builder: (_, __) {
                    final p = _pulseCtrl.value;
                    final ringColor = Color.lerp(
                      emerald,
                      cyan,
                      (math.sin(p * math.pi * 2) * 0.5 + 0.5),
                    )!;
                    return Stack(
                      alignment: Alignment.center,
                      children: [
                        Container(
                          width: 132 + p * 34,
                          height: 132 + p * 34,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: gold.withOpacity((1.0 - p) * 0.55),
                              width: 1.6,
                            ),
                          ),
                        ),
                        Container(
                          width: 118 + p * 18,
                          height: 118 + p * 18,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: cyan.withOpacity((1.0 - p) * 0.72),
                              width: 1.8,
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.all(24),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: const LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [
                                Color(0xFF0B1F1A),
                                Color(0xFF071624),
                              ],
                            ),
                            border: Border.all(color: ringColor, width: 2.6),
                            boxShadow: [
                              BoxShadow(
                                color: emerald.withOpacity(0.28),
                                blurRadius: 28,
                                spreadRadius: 4,
                              ),
                              BoxShadow(
                                color: cyan.withOpacity(0.22),
                                blurRadius: 18,
                                spreadRadius: 2,
                              ),
                            ],
                          ),
                          child: const Icon(
                            Icons.satellite_alt,
                            size: 68,
                            color: cyan,
                          ),
                        ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 26),
                Text(
                  _companyName,
                  style: const TextStyle(
                    fontSize: 34,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 3.2,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 6),
                FadeTransition(
                  opacity: _taglineFade,
                  child: SlideTransition(
                    position: _taglineSlide,
                    child: AnimatedBuilder(
                      animation: _pulseCtrl,
                      builder: (_, child) {
                        final shift = _pulseCtrl.value * 2.0 - 1.0;
                        return ShaderMask(
                          shaderCallback: (bounds) => LinearGradient(
                            begin: Alignment(shift - 0.8, 0),
                            end: Alignment(shift + 0.8, 0),
                            colors: const [cyan, emerald, gold, cyan],
                          ).createShader(bounds),
                          child: child,
                        );
                      },
                      child: const Text(
                        'Powered by AI',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 2.4,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  'RTK GNSS LAND SURVEY SYSTEM',
                  style: TextStyle(
                    fontSize: 11.5,
                    letterSpacing: 1.9,
                    color: gold,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 34),
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: const SizedBox(
                    width: 190,
                    height: 4,
                    child: LinearProgressIndicator(
                      color: emerald,
                      backgroundColor: Colors.white12,
                    ),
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
  String? _dockActiveLabel;

  final GlobalKey<MapPageState> _mapKey = GlobalKey<MapPageState>();
  final NmeaParser _nmea = NmeaParser();
  final FlutterBlueClassic _bluetooth = FlutterBlueClassic();
  final FlutterTts _tts = FlutterTts();

  int _tabIndex = 2;
  bool _gridLayout = true;
  bool _ttsReady = false;
  Map<String, String>? _enFemaleVoice;
  Map<String, String>? _hiFemaleVoice;
  String _activeTtsLang = '';
  int _ttsInitGeneration = 0;
  String _voiceGender = 'female';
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
  bool _usbConnecting = false;
  BluetoothConnection? _btConn;
  StreamSubscription<Uint8List>? _btSub;
  bool _btConnecting = false;
  bool _btWanted = false;
  Timer? _btReconnectTimer;
  int _btReconnectAttempts = 0;
  bool _lg290pEleAck = false;
  bool _lg290pGstAck = false;
  Timer? _lg290pAckTimer;
  int _lg290pConfigGen = 0;
  String _btDeviceName = '';
  String _btDeviceAddress = '';

  bool _roverConnected = false;
  bool _usingInternalGps = false;
  bool _phoneGpsWanted = false;
  DateTime? _lastRoverPacketTime;
  DateTime? get _lastGgaPacketTime => _nmea.lastGgaAt;
  DateTime? _lastPhoneFixAt;
  DateTime? _lastCorrectionPacketTime;
  final RtkMonitor _rtk = RtkMonitor();
  late final RtcmPump _rtcmPump = RtcmPump(_writeToRover);
  int _cleanGsvSats = 0;
  int _rejectedMultipathSats = 0;
  DateTime _lastUserActivityAt = DateTime.now();
  int _batteryStage = 0; // 0=active, 1=idle(3m), 2=deepSleep(10m)
  Timer? _batteryIdleTimer;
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
  GnssFix _rawFix = GnssFix(); // receiver position before calibration
  // FIX68 60 FPS: isolate high-frequency GNSS/NMEA & satellite ticks so
  // Scaffold / IndexedStack / FlutterMap never rebuild on GPS ticks.
  final ValueNotifier<GnssFix> _fixNotifier = ValueNotifier<GnssFix>(GnssFix());
  // PATCH_A: only external receiver epochs go into these.
  final ValueNotifier<GnssFix> _roverNotifier =
      ValueNotifier<GnssFix>(GnssFix());
  final ValueNotifier<GnssFix> _rawRoverNotifier =
      ValueNotifier<GnssFix>(GnssFix());
  final Set<String> _corruptProjects = <String>{};
  // PATCH_B
  Timer? _uiTimer;
  DateTime _uiAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _saveTimer;
  int _pointsSaveGeneration = 0;
  Future<void> _pointsSaveTail = Future<void>.value();
  final OwnedSaveQueue _layerSaves = OwnedSaveQueue();
  final ProjectLoader _loads = ProjectLoader();

  /// Project whose recorded features are loaded; null while switching.
  String? _recordedOwner;
  AppLifecycleListener? _lifecycle;
  DateTime _criticalUntil = DateTime.fromMillisecondsSinceEpoch(0);

  // Rover dot data: updated on every fix, not held back by the UI throttle.
  final ValueNotifier<RoverPose?> _roverPose = ValueNotifier<RoverPose?>(null);

  void _publishRoverPose() {
    final lat = _fix.lat;
    final lon = _fix.lon;
    if (lat == null || lon == null || !lat.isFinite || !lon.isFinite) {
      _roverPose.value = null;
      return;
    }
    final moving = (_fix.speedMetersPerSecond ?? 0) >= 0.3;
    _roverPose.value = (
      lat: lat,
      lon: lon,
      heading: moving ? _fix.bearingDegrees : null,
      hAcc: _fix.hAcc,
      color: _liveFixColor(),
    );
  }

  void _publishUi() {
    _uiTimer = null;
    if (!mounted) return;
    _uiAt = DateTime.now();
    _fixNotifier.value = _fix;
    _skyplotDialogSetState?.call(() {});
  }

  Timer? _backupTimer;
  final Map<String, List<Map<String, dynamic>>> _unrestored = {};

  void _backupSoon() {
    _backupTimer ??= Timer(const Duration(seconds: 15), () {
      _backupTimer = null;
      unawaited(_backupPublic());
    });
  }

  Future<void> _backupTail = Future<void>.value();

  /// Dated backup first, then the project file, in Documents/MF_PLUS.
  Future<void> _backupPublic() {
    _backupTimer?.cancel();
    _backupTimer = null;
    return _backupTail = _backupTail.then((_) => _writeBackup());
  }

  Future<void> _writeBackup() async {
    final project = _projectName;
    final base = _safeFilePrefix();
    if (_corruptProjects.contains(project)) return;
    try {
      final bytes = await _buildProjectArchiveBytes();
      if (project != _projectName) return; // switched while reading
      final dir = await _exportDir();
      final day = DateTime.now().toIso8601String().substring(0, 10);
      await _writeAtomic(
          File('${dir.path}/${base}_backup_$day.mfplus.zip'), bytes);
      final latest = File('${dir.path}/${base}_project.mfplus.zip');
      await _writeAtomic(latest, bytes);
      await _publish(latest);
    } catch (e) {
      _toast('Project backup failed: $e');
    }
  }

  Future<void> _writeAtomic(File target, Uint8List bytes) async {
    final temp = File('${target.path}.tmp');
    await temp.writeAsBytes(bytes, flush: true);
    await temp.rename(target.path);
  }

  Future<Map<String, Object?>> _projectArchiveState() async {
    final prefs = await SharedPreferences.getInstance();
    final project = _projectName;
    final projectPrefs = <String, Object?>{};
    for (final key in prefs.getKeys()) {
      if (_isProjectSettingKey(key, project)) {
        final value = prefs.get(key);
        if (value is String ||
            value is num ||
            value is bool ||
            value is List<String>) {
          projectPrefs[key] = value;
        }
      }
    }
    final points = <Map<String, Object?>>[
      for (var i = 0; i < _savedPoints.length; i++) _pointRecord(i),
    ];
    final layersRaw = prefs.getString('imported_layers_$project') ?? '[]';
    final layerRecords = jsonDecode(layersRaw);
    final attachments = <String, String>{};
    if (layerRecords is List) {
      for (var i = 0; i < layerRecords.length; i++) {
        final item = layerRecords[i];
        if (item is! Map) continue;
        final path = item['path']?.toString() ?? '';
        if (path.isEmpty) continue;
        final file = File(path);
        if (!await file.exists()) {
          throw StateError('Missing layer file for backup: $path');
        }
        final attachmentId = 'layers/$i/${p.basename(path)}';
        item['archiveAttachment'] = attachmentId;
        attachments[attachmentId] = path;
      }
    }
    final photoRaw = prefs.getString('photo_records_$project') ?? '[]';
    var serializedPhotos = photoRaw;
    try {
      final photoRows = jsonDecode(photoRaw);
      if (photoRows is List) {
        for (var i = 0; i < photoRows.length; i++) {
          final row = photoRows[i];
          if (row is! Map) continue;
          final path =
              (row['path'] ?? row['file'] ?? row['imagePath'])?.toString() ??
                  '';
          if (path.isEmpty) continue;
          final file = File(path);
          if (!await file.exists()) {
            throw StateError('Missing photo file for backup: $path');
          }
          final attachmentId = 'photos/$i/${p.basename(path)}';
          row['archiveAttachment'] = attachmentId;
          attachments[attachmentId] = path;
          final sidecar = File('$path.json');
          if (await sidecar.exists()) {
            final sidecarId = 'photos/$i/${p.basename(path)}.json';
            row['archiveSidecarAttachment'] = sidecarId;
            attachments[sidecarId] = sidecar.path;
          }
        }
        serializedPhotos = jsonEncode(photoRows);
      }
    } on StateError {
      rethrow;
    } catch (_) {
      throw FormatException('Photo records are invalid for project $project');
    }
    return <String, Object?>{
      'project': project,
      'company': _companyName,
      'coordinateSystem': 'WGS84 / UTM Zone ${SurveySettings.zoneLabel}',
      'points': points,
      'track': trackRows(_track, _trackAlts),
      'attributes': List<String>.from(_projectAttributeNames),
      'markerStyles': {
        'colors': List<int>.from(_savedMarkerColors),
        'icons': List<String>.from(_savedMarkerIcons),
      },
      'layers': layerRecords,
      'recordedFeatures': prefs.getString('recorded_features_$project') ?? '[]',
      'photos': serializedPhotos,
      'calibration': {
        for (final key in [
          'cal_de_$project',
          'cal_dn_$project',
          'cal_on_$project'
        ])
          if (prefs.containsKey(key)) key: prefs.get(key),
      },
      'settings': projectPrefs,
      'trackName': _trackName,
      'trackRemarks': _trackRemarks,
      '_attachmentPaths': attachments,
    };
  }

  Future<Uint8List> _buildProjectArchiveBytes() async {
    final state = await _projectArchiveState();
    final pathMap = state.remove('_attachmentPaths') as Map<String, String>;
    final attachments = <String, Uint8List>{};
    for (final entry in pathMap.entries) {
      final file = File(entry.value);
      if (!await file.exists()) {
        throw StateError('Missing project attachment: ${entry.value}');
      }
      attachments[entry.key] = await file.readAsBytes();
    }
    return ProjectArchive(
      projectId: _projectName,
      state: state,
      attachments: attachments,
    ).encodeOffThread();
  }

  Map<String, Object?> _pointRecord(int i) => {
        'name': i < _savedNames.length ? _savedNames[i] : 'P${i + 1}',
        'lat': _savedPoints[i].latitude,
        'lon': _savedPoints[i].longitude,
        'alt': i < _savedAlts.length ? _savedAlts[i] : null,
        'q': i < _savedQualities.length ? _savedQualities[i] : 'GPS',
        'remarks': i < _savedRemarks.length ? _savedRemarks[i] : '',
        'attributes': i < _savedAttributes.length
            ? _savedAttributes[i]
            : <String, String>{},
      };

  /// Restores records written after the last completed save.
  void _replayJournal() {
    if (_corruptProjects.contains(_projectName)) return;
    final records = Journal.read(_projectName);
    if (records.isEmpty) return;
    final track = {for (final t in _track) '${t.latitude},${t.longitude}'};
    final points = {
      for (var i = 0; i < _savedPoints.length; i++)
        '${_savedNames[i]},${_savedPoints[i].latitude},${_savedPoints[i].longitude}'
    };
    for (final r in records) {
      try {
        final lat = (r['lat'] as num).toDouble();
        final lon = (r['lon'] as num).toDouble();
        if (lat.abs() > 90 || lon.abs() > 180) continue;
        if (r['t'] == 'trk') {
          if (track.add('$lat,$lon')) {
            _track.add(LatLng(lat, lon));
            _trackAlts.add((r['alt'] as num?)?.toDouble());
          }
        } else if (points.add('${r['name']},$lat,$lon')) {
          _savedPoints.add(LatLng(lat, lon));
          _savedNames.add('${r['name']}');
          _savedAlts.add((r['alt'] as num?)?.toDouble());
          _savedQualities.add('${r['q']}');
          _savedRemarks.add('${r['remarks']}');
          _savedAttributes.add(<String, String>{});
        }
      } on Object catch (_) {}
    }
    unawaited(_savePointsToPrefs());
  }

  Future<void> _backupRaw(String kind, String name, String raw) async {
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('${kind}bak_${name}_$stamp', raw);
    try {
      await PublicStorage.saveText('${name}_${kind}_damaged_$stamp.json', raw);
    } catch (_) {}
  }

  void _savePointsSoon() {
    _saveTimer ??= Timer(const Duration(seconds: 5), () {
      _saveTimer = null;
      unawaited(_savePointsToPrefs());
    });
  }

  /// Persist active points and tracks before app close / task removal.
  /// Writes SharedPreferences first, then flushes the project archive through
  /// the native storage channel (which holds the foreground-service kill grace).
  Future<void> _flushPoints() async {
    final pending = _saveTimer != null || _backupTimer != null;
    _saveTimer?.cancel();
    _saveTimer = null;
    await _savePointsToPrefs();
    if (_projectLayersSaveTimer != null) {
      _projectLayersSaveTimer?.cancel();
      _projectLayersSaveTimer = null;
      try {
        await _saveProjectImportedLayers();
      } catch (_) {}
    }
    if (pending) {
      await _backupPublic();
    } else {
      _backupTimer?.cancel();
      _backupTimer = null;
    }
  }

  void _onAutoTopoState() {
    final s = AutoTopo.state.value;
    if (!s.on || s.paused) unawaited(_flushPoints());
  }

  /// Manual internal-GPS disconnect: never auto-restarts the location stream.
  void _stopPhoneGps() {
    final wasInternal = _usingInternalGps;
    _phoneGpsWanted = false;
    _usingInternalGps = false;
    _phoneGpsSub?.cancel();
    _phoneGpsSub = null;
    _phoneGnssStatusSub?.cancel();
    _phoneGnssStatusSub = null;
    _phoneSatelliteSignals.clear();
    if (wasInternal) _resetLiveFix();
  }

  Future<void> _publish(File file) async {
    try {
      await const MethodChannel('mfplus/storage').invokeMethod('saveFile', {
        'name': file.uri.pathSegments.last,
        'bytes': await file.readAsBytes(),
        'mime': 'application/octet-stream',
        'folder': PublicStorage.folder,
      });
      _toast('Saved to ${PublicStorage.folder}');
    } catch (e) {
      _toast('Public save failed: $e');
    }
  }

  /// One rule for point and photo capture.
  bool get _positionIsCurrent {
    if (!_usingInternalGps) return _liveRover != null;
    final at = _lastPhoneFixAt;
    if (at == null) return false;
    final age = DateTime.now().difference(at);
    return !age.isNegative && age < const Duration(seconds: 10);
  }

  /// Removes a rover position that no new GGA epoch has confirmed.
  void _expireStaleRover() {
    if (!mounted || !_roverConnected || _usingInternalGps) return;
    if (_nmea.hasLivePosition) return;
    if (_fix.lat == null && _roverNotifier.value.lat == null) return;
    setState(() {
      _roverNotifier.value = GnssFix();
      _rawRoverNotifier.value = GnssFix();
      _resetLiveFix();
    });
  }

  GnssFix? get _liveRover {
    final f = _roverNotifier.value;
    final t = _lastGgaPacketTime;
    if (!_roverConnected ||
        _usingInternalGps ||
        !_nmea.hasLivePosition ||
        t == null ||
        DateTime.now().difference(t).inSeconds >= 3 ||
        f.fixQuality == 0 ||
        f.lat == null ||
        f.lon == null) {
      return null;
    }
    return f;
  }

  void _clearRover() {
    _nmea.reset();
    _rtk.reset();
    _satelliteSignals.clear();
    _cleanGsvSats = 0;
    _rejectedMultipathSats = 0;
    _dismissSignalBanner();
    _nmeaBuffer = '';
    _roverNotifier.value = GnssFix();
    _rawRoverNotifier.value = GnssFix();
    _resetLiveFix();
  }

  /// A dead source must never leave its last position on screen or saveable.
  void _resetLiveFix() {
    if (!mounted) return;
    _fix = GnssFix();
    _rawFix = GnssFix();
    _fixNotifier.value = _fix;
    _roverPose.value = null;
  }

  double get _poleHeight =>
      double.tryParse(_instrumentHeightCtrl.text.trim()) ?? 0.0;
  final ValueNotifier<int> _satNotifier = ValueNotifier<int>(0);
  final Map<String, _SatelliteSignal> _satelliteSignals = {};
  final Map<String, _SatelliteSignal> _phoneSatelliteSignals = {};
  StreamSubscription<dynamic>? _phoneGnssStatusSub;
  StateSetter? _skyplotDialogSetState;
  DateTime? _lastSatelliteUpdate;
  final List<String> _recentNmea = [];
  final List<LatLng> _savedPoints = [];
  final List<String> _savedNames = [];
  final List<double?> _savedAlts = [];
  final List<String> _savedQualities = [];
  final List<String> _savedRemarks = [];
  final List<Map<String, String>> _savedAttributes = [];
  final List<int> _savedMarkerColors = [];
  final List<String> _savedMarkerIcons = [];

  static const List<Color> _kMarkerPalette = [
    Colors.cyan,
    Colors.redAccent,
    Color(0xFF00E676),
    Colors.cyanAccent,
    Colors.pinkAccent,
    Colors.white,
  ];

  static const Map<String, IconData> _kMarkerIconMap = {
    'flag': Icons.flag,
    'pin': Icons.location_on,
    'target': Icons.my_location,
    'pillar': Icons.account_balance,
    'tree': Icons.park,
    'well': Icons.water_drop,
  };

  IconData _markerIconFor(int idx) {
    final key =
        idx < _savedMarkerIcons.length ? _savedMarkerIcons[idx] : 'flag';
    return _kMarkerIconMap[key] ?? Icons.flag;
  }

  Color _markerColorFor(int idx) {
    final cIdx = idx < _savedMarkerColors.length ? _savedMarkerColors[idx] : 0;
    return _kMarkerPalette[cIdx.clamp(0, _kMarkerPalette.length - 1)];
  }

  void _loadMarkerStylesFromPrefs(SharedPreferences prefs) {
    _savedMarkerColors.clear();
    _savedMarkerIcons.clear();
    final cRaw = prefs.getString('mcolors_$_projectName');
    final iRaw = prefs.getString('micons_$_projectName');
    if (cRaw != null && cRaw.isNotEmpty) {
      for (final s in cRaw.split(',')) {
        _savedMarkerColors.add(int.tryParse(s) ?? 0);
      }
    }
    if (iRaw != null && iRaw.isNotEmpty) {
      _savedMarkerIcons.addAll(iRaw.split(','));
    }
  }

  Future<void> _saveMarkerStylesToPrefs(SharedPreferences prefs) async {
    await prefs.setString(
        'mcolors_$_projectName', _savedMarkerColors.join(','));
    await prefs.setString('micons_$_projectName', _savedMarkerIcons.join(','));
  }

  Future<void> _pickMarkerStyle(BuildContext context, int index) async {
    while (_savedMarkerColors.length <= index) {
      _savedMarkerColors.add(0);
    }
    while (_savedMarkerIcons.length <= index) {
      _savedMarkerIcons.add('flag');
    }
    int selColor = _savedMarkerColors[index];
    String selIcon = _savedMarkerIcons[index];

    await showDialog<void>(
      context: context,
      builder: (dCtx) => StatefulBuilder(
        builder: (dCtx, setDState) => AlertDialog(
          backgroundColor: const Color(0xFF121826),
          title: const Text('Marker Color & Icon',
              style: TextStyle(color: Colors.white, fontSize: 16)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Select Color',
                  style: TextStyle(color: Colors.white70, fontSize: 12)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 10,
                children: List.generate(_kMarkerPalette.length, (ci) {
                  final c = _kMarkerPalette[ci];
                  final active = selColor == ci;
                  return GestureDetector(
                    onTap: () => setDState(() => selColor = ci),
                    child: Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: c,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: active ? Colors.cyanAccent : Colors.white24,
                          width: active ? 3 : 1,
                        ),
                      ),
                    ),
                  );
                }),
              ),
              const SizedBox(height: 16),
              const Text('Select Icon',
                  style: TextStyle(color: Colors.white70, fontSize: 12)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: _kMarkerIconMap.entries.map((e) {
                  final active = selIcon == e.key;
                  return GestureDetector(
                    onTap: () => setDState(() => selIcon = e.key),
                    child: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: active
                            ? Colors.cyanAccent.withOpacity(0.18)
                            : Colors.white10,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: active ? Colors.cyanAccent : Colors.white24,
                        ),
                      ),
                      child: Icon(
                        e.value,
                        color: _kMarkerPalette[selColor],
                        size: 24,
                      ),
                    ),
                  );
                }).toList(),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dCtx),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () {
                _savedMarkerColors[index] = selColor;
                _savedMarkerIcons[index] = selIcon;
                SharedPreferences.getInstance().then(_saveMarkerStylesToPrefs);
                setState(() {});
                Navigator.pop(dCtx);
              },
              child: const Text('Apply'),
            ),
          ],
        ),
      ),
    );
  }

  final List<String> _projectAttributeNames = [];
  final Map<String, String> _displaySettings = {
    'distance': 'Meter',
    'area': 'Katha / Decimal',
  };

  String _mapTool = '';
  int? _stakeIndex;
  LatLng? _cogoStakeTarget;
  String? _cogoStakeLabel;

  String _nmeaBuffer = '';

  final LayerManager _layers = LayerManager();
  int _toolNonce = 0;
  final List<LatLng> _track = [];
  final List<double?> _trackAlts = [];
  DateTime _lastGgaSent = DateTime.fromMillisecondsSinceEpoch(0);
  final BytesBuilder _ntripHeader = BytesBuilder();
  bool _ntripHeaderDone = false;
  bool _ntripWanted = false;
  int _ntripGen = 0;
  Timer? _ntripHeaderTimeout;
  Timer? _ntripFirstRtcmTimeout;
  Timer? _ntripRetry;
  int _ntripRetryCount = 0;
  int _ntripRetryDelay = 1;
  final NtripDataWatchdog _ntripDataWatchdog =
      NtripDataWatchdog(timeout: Duration(seconds: 10));
  int _ntripStalls = 0;
  DateTime? _ntripStreamSince;
  StreamSubscription<dynamic>? _usbDeviceSub;
  bool _usbAttached = true;
  bool _usbDisconnected = false;
  int _batteryLevel = 100;
  DateTime _lastBatteryRead = DateTime.fromMillisecondsSinceEpoch(0);
  bool _lowPowerMode = false;
  final RtcmBaseStationParser _rtcmBaseStationParser = RtcmBaseStationParser();
  ({double latitude, double longitude})? _corsBasePosition;

  // Background service (Foreground Service + WakeLock, native Kotlin)
  static const MethodChannel _bgChannel = MethodChannel(
    'mfplus/background_service',
  );
  static const MethodChannel _cameraChannel = MethodChannel('mfplus/camera');
  static const EventChannel _gnssStatusChannel = EventChannel(
    'mfplus/gnss_status',
  );
  static const EventChannel _usbDeviceChannel = EventChannel(
    'mfplus/usb_device',
  );
  bool _bgServiceOn = false;
  bool _bgSyncing = false;
  bool _bgSyncAgain = false;
  bool _bgNotifAsked = false;
  bool _bgWarned = false;
  String _bgLastText = '';
  bool _lastRtkFixed = false;
  DateTime _lastSupervisorRun = DateTime.fromMillisecondsSinceEpoch(0);
  final Map<String, DateTime> _lastSupervisorAlertAt = {};
  bool _wasRoverConnected = false;
  bool _wasUsbDisconnected = false;
  bool _wasNtripHealthy = false;
  bool _wasLowBattery = false;

  @override
  void initState() {
    super.initState();
    _layers.addListener(_onLayersChanged);
    unawaited(_loadAllPrefs().whenComplete(_startupDone.complete));
    FileIntent.listen(_drainIncomingFiles);
    unawaited(_drainIncomingFiles());
    SurveyCoPilot.attach(onVoice: (t) => _speak(t)); // FIX70
    unawaited(_initTts());
    unawaited(_askBatteryExemptionOnce());
    // Zero background drain on launch: no GPS stream, watchdog or idle timer
    // until the user explicitly connects a rover, Base Station, Phone GPS or track.
    _lifecycle = AppLifecycleListener(
      onHide: () => unawaited(_flushPoints()),
      onPause: () => unawaited(_flushPoints()),
      onDetach: () => unawaited(_flushPoints()),
    );
    AutoTopo.state.addListener(_onAutoTopoState);
    _startUsbDeviceHeartbeat();
    _syncPowerTimers();
  }

  // ---- Android "Open with" ----------------------------------------------
  final Completer<void> _startupDone = Completer<void>();
  bool _drainingFiles = false;

  Future<void> _drainIncomingFiles() async {
    if (_drainingFiles) return;
    _drainingFiles = true;
    try {
      // Import only after the saved project and its maps are restored.
      await _startupDone.future
          .timeout(const Duration(seconds: 90), onTimeout: () {});
      while (mounted) {
        final files = await FileIntent.takePending();
        if (files.isEmpty) break;
        for (final file in files) {
          if (!mounted) return;
          try {
            await _openIncomingFile(file);
          } catch (e) {
            _toast('Could not open ${file['name']}: $e');
          }
        }
      }
    } finally {
      _drainingFiles = false;
    }
  }

  Future<void> _openIncomingFile(Map<String, String> file) async {
    final name = file['name'] ?? 'file';
    final path = file['path'];
    if (path == null) {
      _toast('Could not open $name: ${file['error'] ?? 'unreadable file'}');
      return;
    }
    if (_projectLocked) {
      _showProjectLockedAlert();
      return;
    }
    final lower = name.toLowerCase();
    if (lower.endsWith('.csv') ||
        (lower.endsWith('.json') && await _isProjectJson(path))) {
      await _applyProjectContent(await File(path).readAsString());
      return;
    }
    setState(() {
      _tabIndex = 2;
    });
    await WidgetsBinding.instance.endOfFrame;
    await _mapKey.currentState?.importIncomingFile(path, name);
  }

  /// A .json file is either a project (points list) or a GeoJSON map.
  Future<bool> _isProjectJson(String path) async {
    try {
      final file = File(path);
      if (await file.length() > 20 * 1024 * 1024) return false;
      final decoded = jsonDecode(await file.readAsString());
      return decoded is Map && decoded['points'] is List;
    } on FormatException {
      return false;
    }
  }

  void _onLayersChanged() {
    if (mounted) setState(() {});
    _scheduleProjectLayersSave(); // FIX66
  }

  void _toast(String msg, {int seconds = 3}) {
    if (!mounted) return;
    SurveyAI.classifyAndReport(msg, source: 'M.F PLUS');
  }

  void _toastShare(String label, String path) {
    if (!mounted) return;
    // FIX70: auto-dismissing (3.5 s, it carries a SHARE action), never stacks.
    SurveyToast.show(
      ScaffoldMessenger.maybeOf(context),
      '$label saved:\n$path',
      severity: DiagnosticSeverity.warning,
      action: SnackBarAction(
        label: 'SHARE',
        onPressed: () => Share.shareXFiles(
          [XFile(path)],
          subject: '$_projectName Survey Export',
        ),
      ),
    );
  }

  // ---- Natural Neural Indian Female TTS (FIX69) ----------------------------
  Map<String, String>? _pickBestVoice(
    List<Map<String, String>> voices,
    String gender,
  ) {
    if (voices.isEmpty) return null;
    // Highest-clarity railway-announcement style Google Neural / Network Indian Female priority.
    const preferredOrder = [
      'en-in-x-ena-local',
      'en-in-x-enc-local',
      'hi-in-x-hia-local',
      'hi-in-x-hie-local',
      'en-in-x-ena-network',
      'en-in-x-enc-network',
      'hi-in-x-hia-network',
      'hi-in-x-hie-network',
      'en-in-language',
    ];
    for (final wanted in preferredOrder) {
      for (final v in voices) {
        if ((v['name'] ?? '').toLowerCase() == wanted) return v;
      }
    }
    bool isFemale(Map<String, String> v) {
      final name = (v['name'] ?? '').toLowerCase();
      final vg = (v['gender'] ?? '').toLowerCase();
      if (vg == 'female') return true;
      if (vg == 'male') return false;
      return name.contains('female') ||
          name.contains('-enc-') ||
          name.contains('-sfg-') ||
          name.contains('veena') ||
          name.contains('lekha') ||
          name.contains('samantha') ||
          name.contains('karen');
    }

    bool isNet(Map<String, String> v) {
      final n = (v['name'] ?? '').toLowerCase();
      return n.contains('network') ||
          n.contains('neural') ||
          n.contains('wavenet');
    }

    bool hasLocale(Map<String, String> v, String prefix) => (v['locale'] ?? '')
        .toLowerCase()
        .replaceAll('_', '-')
        .startsWith(prefix);

    for (final locale in ['en-in', 'en-us', 'en']) {
      final netFemale = voices
          .where((v) => hasLocale(v, locale) && isFemale(v) && isNet(v))
          .toList()
        ..sort((a, b) => (int.tryParse(b['quality'] ?? '') ?? 0)
            .compareTo(int.tryParse(a['quality'] ?? '') ?? 0));
      if (netFemale.isNotEmpty) return netFemale.first;
      final anyFemale = voices
          .where((v) => hasLocale(v, locale) && isFemale(v))
          .toList()
        ..sort((a, b) => (int.tryParse(b['quality'] ?? '') ?? 0)
            .compareTo(int.tryParse(a['quality'] ?? '') ?? 0));
      if (anyFemale.isNotEmpty) {
        anyFemale.sort((a, b) {
          int score(Map<String, String> v) {
            final n = (v['name'] ?? '').toLowerCase();
            final l = (v['locale'] ?? '').toLowerCase();
            final q = (v['quality'] ?? '').toLowerCase();
            int sc = 0;
            if (l.startsWith('en-in'))
              sc += 50;
            else if (l.startsWith('en-gb') || l.startsWith('en-us')) sc += 25;
            if (n.contains('network') || q.contains('high')) sc += 40;
            if (n.contains('ene') || n.contains('end') || n.contains('ahp'))
              sc += 20;
            return sc;
          }

          return score(b).compareTo(score(a));
        });
        return anyFemale.first;
      }
    }
    for (final locale in ['en-in', 'en-us', 'en']) {
      for (final voice in voices) {
        if (hasLocale(voice, locale)) return voice;
      }
    }
    return null;
  }

  Future<void>? _ttsInitInFlight;

  Future<void> _initTts() {
    final active = _ttsInitInFlight;
    if (active != null) return active;
    final run = _runInitTts().whenComplete(() {
      _ttsInitInFlight = null;
    });
    _ttsInitInFlight = run;
    return run;
  }

  Future<void> _runInitTts() async {
    final generation = ++_ttsInitGeneration;
    try {
      // setEngine() हटाया गया: flutter_tts के onInit में startup crash होता था।
      await _tts.awaitSpeakCompletion(true);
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

      Map<String, String>? chosen;
      if (_voiceGender != 'male') {
        const preferredFemaleIds = <String>[
          'en-us-x-sfg',
          'en-us-x-tpf',
          'en-us-x-iob',
          'en-us-x-iol',
          'en-gb-x-gba',
        ];
        for (final id in preferredFemaleIds) {
          for (final v in parsed) {
            if ((v['name'] ?? '').toLowerCase().contains(id)) {
              chosen = v;
              break;
            }
          }
          if (chosen != null) break;
        }
        chosen ??= parsed.cast<Map<String, String>?>().firstWhere(
              (v) =>
                  (v!['locale'] ?? '').toLowerCase().startsWith('en-us') &&
                  ((v['gender'] ?? '').toLowerCase() == 'female' ||
                      (v['name'] ?? '').toLowerCase().contains('female')),
              orElse: () => null,
            );
      }
      chosen ??= _pickBestVoice(parsed, _voiceGender);

      if (chosen != null) {
        _enFemaleVoice = <String, String>{
          'name': chosen['name']!,
          'locale': chosen['locale']!,
        };
      }
      // Also find natural Indian Hindi female voice (hi-IN) for Devanagari text
      Map<String, String>? hiChosen;
      if (_voiceGender != 'male') {
        const preferredHindiIds = <String>[
          'hi-in-x-hia',
          'hi-in-x-hid',
          'hi-in-x-hie',
          'hi-in-x-cfn',
        ];
        for (final id in preferredHindiIds) {
          for (final v in parsed) {
            if ((v['name'] ?? '').toLowerCase().contains(id)) {
              hiChosen = v;
              break;
            }
          }
          if (hiChosen != null) break;
        }
        hiChosen ??= parsed.cast<Map<String, String>?>().firstWhere(
              (v) =>
                  (v!['locale'] ?? '').toLowerCase().startsWith('hi') &&
                  ((v['gender'] ?? '').toLowerCase() != 'male'),
              orElse: () => null,
            );
      }
      if (hiChosen != null) {
        _hiFemaleVoice = <String, String>{
          'name': hiChosen['name']!,
          'locale': hiChosen['locale']!,
        };
      }

      if (_enFemaleVoice != null) {
        await _tts.setLanguage(_enFemaleVoice!['locale']!);
        if (generation != _ttsInitGeneration) return;
        await _tts.setVoice(_enFemaleVoice!);
        _activeTtsLang = 'en';
        if (generation != _ttsInitGeneration) return;
      } else {
        await _tts.setLanguage('en-US');
        _activeTtsLang = 'en';
        if (generation != _ttsInitGeneration) return;
      }

      // Crisp, calm studio-female pacing & pitch matching reference voice
      await _tts.setSpeechRate(0.45);
      await _tts.setPitch(1.06);
      if (generation != _ttsInitGeneration) return;
      _ttsReady = true;
    } catch (_) {
      if (generation == _ttsInitGeneration) {
        _ttsReady = false;
      }
    }
  }

  void _speak(String text, {bool force = false}) {
    final clean = text.trim();
    if (clean.isEmpty) return;

    final now = DateTime.now();
    final critical =
        RegExp(r'lost|disconnect|warning|not fixed', caseSensitive: false)
            .hasMatch(clean);
    if (!critical && !force && now.isBefore(_criticalUntil)) return;
    if (critical) _criticalUntil = now.add(const Duration(seconds: 4));
    if (!force &&
        clean == _lastSpokenText &&
        now.difference(_lastSpokenAt).inMilliseconds < 1500) {
      return;
    }
    _lastSpokenText = clean;
    _lastSpokenAt = now;
    if (critical || force) {
      _ttsQueue.clear();
      _ttsQueue.add(clean);
      unawaited(_drainTtsQueue(interrupt: true));
    } else {
      if (_ttsQueue.length >= 4) _ttsQueue.removeAt(0);
      _ttsQueue.add(clean);
      unawaited(_drainTtsQueue());
    }
  }

  final List<String> _ttsQueue = <String>[];
  bool _ttsDraining = false;
  bool _ttsDisposed = false;

  Future<void> _drainTtsQueue({bool interrupt = false}) async {
    if (_ttsDisposed) return;
    if (interrupt) {
      try {
        await _tts.stop();
      } catch (_) {}
    }
    if (_ttsDraining) return;
    _ttsDraining = true;
    try {
      while (_ttsQueue.isNotEmpty && !_ttsDisposed && mounted) {
        final next = _ttsQueue.removeAt(0);
        await _speakAsync(next);
      }
    } finally {
      _ttsDraining = false;
    }
  }

  Future<void> _speakAsync(String text) async {
    try {
      if (_ttsDisposed || !mounted) return;
      if (!_ttsReady) {
        await _initTts();
      }
      final hasHindi = RegExp(r'[\u0900-\u097F]').hasMatch(text);
      if (hasHindi) {
        if (_activeTtsLang != 'hi') {
          if (_hiFemaleVoice != null) {
            await _tts.setLanguage(_hiFemaleVoice!['locale']!);
            await _tts.setVoice(_hiFemaleVoice!);
          } else {
            await _tts.setLanguage('hi-IN');
          }
          _activeTtsLang = 'hi';
        }
        await _tts.setSpeechRate(0.48);
        await _tts.setPitch(1.04);
      } else {
        if (_activeTtsLang != 'en') {
          if (_enFemaleVoice != null) {
            await _tts.setLanguage(_enFemaleVoice!['locale']!);
            await _tts.setVoice(_enFemaleVoice!);
          } else {
            await _tts.setLanguage('en-US');
          }
          _activeTtsLang = 'en';
        }
        await _tts.setSpeechRate(0.45);
        await _tts.setPitch(1.06);
      }
      final spoken = text.replaceAll('M.F Plus', 'M F Plus');
      await _tts.speak(spoken);
    } catch (_) {}
  }

  double? get _currentDiffAgeSeconds {
    final receiverAge = _fix.diffAgeSeconds;
    final lastGga = _lastGgaPacketTime;
    if (receiverAge == null || lastGga == null) return null;
    return receiverAge +
        DateTime.now().difference(lastGga).inMilliseconds / 1000;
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

  /// One status for the status bar, bulb, capture lock and stakeout.
  RtkStatus get _rtkStatus =>
      _roverConnected && !_usingInternalGps ? _rtk.status : RtkStatus.none;

  bool get _isRtkFixed => _rtkStatus == RtkStatus.fixed;

  bool _isRecentReceiverValue(DateTime? time) {
    if (time == null) return false;
    final age = DateTime.now().difference(time);
    return !age.isNegative && age <= const Duration(seconds: 5);
  }

  void _feedRtkDiagnostics() {
    final now = DateTime.now();
    // FIX70: on-device RTK / multipath / NTRIP root-cause diagnostician.
    final corrAt = _lastCorrectionPacketTime;
    SurveyRtk.ingest(RtkSnapshot(
      now: now,
      externalRover: _roverConnected && !_usingInternalGps,
      fixQuality: _fix.fixQuality,
      rtkFixed: _isRtkFixed,
      sats: _fix.sats,
      hdop: _fix.hdop,
      pdop: _fix.pdop,
      hAcc: _fix.hAcc,
      hasMeasuredAccuracy: _fix.hasMeasuredAccuracy,
      trackedSats: _cleanGsvSats + _rejectedMultipathSats,
      rejectedSats: _rejectedMultipathSats,
      ntripWanted: _ntripWanted,
      ntripConnected: _ntripConnected,
      speedMps: _fix.speedMetersPerSecond ?? 0.0,
      diffAgeSeconds: _currentDiffAgeSeconds,
      correctionAgeSeconds: corrAt == null
          ? null
          : now.difference(corrAt).inMilliseconds / 1000.0,
    ));
  }

  // Copilot bulb: lights at most once per 30 s, stays lit for 2.5 s.
  static const Duration _signalCooldown = Duration(seconds: 30);
  final ValueNotifier<CopilotAlert?> _signalBanner =
      ValueNotifier<CopilotAlert?>(null);
  DateTime? _lastSignalWarningTime;
  Timer? _signalBannerTimer;

  void _dismissSignalBanner() {
    _signalBannerTimer?.cancel();
    _signalBannerTimer = null;
    _signalBanner.value = null;
  }

  String? _lastMistakeShown;

  /// Lights the bulb for a new survey mistake or a weak-signal warning.
  /// Mistakes are checked only when [checkMistakes] is true (watchdog tick),
  /// because boundary geometry is too costly to check on every NMEA line.
  void _updateSignalBanner({bool checkMistakes = false}) {
    if (!mounted) return;
    final rover = _liveRover;
    final weak = rover != null && !_isRtkFixed;
    if (!weak && (_signalBanner.value?.isSignal ?? false)) {
      _dismissSignalBanner();
    }
    if (_tabIndex != 2) return; // don't spend the cooldown off the map
    final now = DateTime.now();
    final last = _lastSignalWarningTime;
    if (last != null && now.difference(last) < _signalCooldown) return;

    CopilotAlert? next;
    if (checkMistakes) {
      final found = _liveAlerts();
      if (found.isEmpty) {
        _lastMistakeShown = null;
      } else if (found.first.text != _lastMistakeShown) {
        next = found.first;
        _lastMistakeShown = next.text;
      }
    }
    if (next == null && rover != null && weak) {
      final action = _ntripConnected ? null : 'ntrip';
      if (rover.pdop > 3 && rover.pdop < 99) {
        next = CopilotAlert(
            'High PDOP ${rover.pdop.toStringAsFixed(1)} - move to open sky',
            null,
            true);
      } else {
        final kind = switch (_rtkStatus) {
          RtkStatus.float => 'RTK Float',
          RtkStatus.dgps => 'DGPS',
          _ => 'Single',
        };
        next = CopilotAlert('RTK not Fixed ($kind)', action, true);
      }
    }
    if (next == null) return;
    _lastSignalWarningTime = now;
    _signalBanner.value = next;
    _signalBannerTimer?.cancel();
    _signalBannerTimer = Timer(const Duration(milliseconds: 2500), () {
      _signalBanner.value = null;
    });
  }

  bool _lastRtkFloat = false;

  void _handleFixQualityTransition() {
    final isFixed = _isRtkFixed;
    final isFloat = !isFixed && _rtkStatus == RtkStatus.float;
    if (isFixed && !_lastRtkFixed) {
      _speak('RTK Fixed.');
      _dismissSignalBanner();
    } else if (isFloat && _lastRtkFixed) {
      _speak('RTK Fix lost. Float.');
    } else if (isFloat && !_lastRtkFloat) {
      _speak('RTK Float.');
    } else if ((_lastRtkFixed || _lastRtkFloat) && !isFixed && !isFloat) {
      _speak('RTK Fix lost.');
    }
    _lastRtkFixed = isFixed;
    _lastRtkFloat = isFloat;
  }

  void _updateFix(GnssFix next) {
    final wasFixed = _lastRtkFixed;
    _fix = next;
    _feedRtkDiagnostics();
    _handleFixQualityTransition();
    _updateSignalBanner();
    _publishRoverPose();
    final wait = 500 - DateTime.now().difference(_uiAt).inMilliseconds;
    // A change of Fixed state skips the UI throttle.
    if (wait <= 0 || wasFixed != _lastRtkFixed) {
      _uiTimer?.cancel();
      _publishUi();
    } else {
      _uiTimer ??= Timer(Duration(milliseconds: wait), _publishUi);
    }
  }

  // ---- Preferences & Survey Storage ---------------------------------------

  void _loadPointListIntoState(String? ptsJson, [String? project]) {
    final name = project ?? _projectName;
    _corruptProjects.remove(name);
    _savedPoints.clear();
    _savedNames.clear();
    _savedAlts.clear();
    _savedQualities.clear();
    _savedRemarks.clear();
    _savedAttributes.clear();
    if (ptsJson == null || ptsJson.isEmpty) return;
    try {
      final decoded = jsonDecode(ptsJson);
      if (decoded is! List) throw const FormatException('Not a list');
      for (final item in decoded) {
        if (item is! Map) throw const FormatException('Bad record');
        final lat = (item['lat'] as num?)?.toDouble();
        final lon = (item['lon'] as num?)?.toDouble();
        if (lat == null ||
            lon == null ||
            !lat.isFinite ||
            !lon.isFinite ||
            lat.abs() > 90 ||
            lon.abs() > 180) {
          throw const FormatException('Bad coordinate');
        }
        _savedPoints.add(LatLng(lat, lon));
        _savedNames.add(item['name']?.toString() ?? 'P${_savedPoints.length}');
        final alt = (item['alt'] as num?)?.toDouble();
        _savedAlts.add(alt != null && alt.isFinite ? alt : null);
        _savedQualities.add(item['q']?.toString() ?? 'GPS');
        _savedRemarks.add(item['remarks']?.toString() ?? '');
        final attributes = item['attributes'];
        _savedAttributes.add(
          attributes is Map
              ? attributes.map(
                  (key, value) => MapEntry(key.toString(), value.toString()),
                )
              : <String, String>{},
        );
      }
    } catch (_) {
      _corruptProjects.add(name);
      _projectLocked = true;
      unawaited(_backupCorrupt(name, ptsJson));
    }
  }

  Future<void> _backupCorrupt(String name, String raw) async {
    await _backupRaw('pts', name, raw);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Point data is damaged'),
        content: Text('$name could not be read completely. The original data '
            'was not overwritten and a backup was kept. Do not record in this project.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('OK'))
        ],
      ),
    );
  }

  Future<void> _loadAllPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    await SurveySettings.loadSecureSecrets(prefs);
    Journal.dir = (await getApplicationDocumentsDirectory()).path;
    final ntripPass = await SecretPrefs.read(prefs, 'ntrip_pass');
    final savedProfiles = await SecretPrefs.read(prefs, 'cors_profiles');
    if (!mounted) return;
    setState(() {
      _companyName = prefs.getString('company_name') ?? 'M.F PLUS';
      _projectName = prefs.getString('project_name') ?? 'Bihar_Survey_Project';
      _projectLocked = prefs.getBool('locked_$_projectName') ?? false;
      _gridLayout = prefs.getBool('grid_layout') ?? true;
      SurveySettings.loadFrom(prefs);
      SiteCalibration.loadFrom(prefs, _projectName);
      _voiceGender = 'female';
      _connMode = prefs.getString('conn_mode') ?? 'USB';
      _baudRate = prefs.getInt('baud_rate') ?? 460800;
      _trackColor = Color(
        prefs.getInt('track_color') ?? Colors.greenAccent.value,
      );
      _layers.trackColor = _trackColor;
      _trackName = prefs.getString('track_name_$_projectName') ??
          prefs.getString('track_name') ??
          'Track 1';
      _trackRemarks = prefs.getString('track_remarks_$_projectName') ??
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
      _passCtrl.text = ntripPass ?? '';
      if (savedProfiles != null) {
        try {
          final decoded = jsonDecode(savedProfiles);
          if (decoded is List) {
            _corsProfiles
              ..clear()
              ..addAll(
                decoded.whereType<Map>().map(
                      (entry) => entry.map(
                        (key, value) =>
                            MapEntry(key.toString(), value.toString()),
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
        _projectAttributeNames
          ..clear()
          ..addAll(const [
            'Khata',
            'Khesra/Plot No',
            'Owner/Raiyat Name',
            'Land Type',
            'Remarks',
          ]);
      }
      _displaySettings['distance'] =
          prefs.getString('units_distance') ?? 'Meter';
      _displaySettings['area'] =
          prefs.getString('units_area') ?? 'Katha / Decimal';

      final ptsJson = prefs.getString('pts_$_projectName') ??
          prefs.getString('saved_points_json');
      _loadPointListIntoState(ptsJson);
      _loadMarkerStylesFromPrefs(prefs);
      _loadTrackFromPrefs(prefs.getString('track_$_projectName'));
      _replayJournal();
    });
    await _initTts();
    await _loadProjectLayers(_projectName, _loads.begin()); // FIX66
  }

  Future<void> _saveSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('company_name', _companyName);
    await prefs.setString('project_name', _projectName);
    await prefs.setBool('grid_layout', _gridLayout);
    await SurveySettings.saveTo(prefs);
    await prefs.setString('voice_gender', _voiceGender);
    await prefs.setString('conn_mode', _connMode);
    await prefs.setInt('baud_rate', _baudRate);
    await prefs.setInt('track_color', _trackColor.value);
    await prefs.setString('track_name', _trackName);
    await _saveMarkerStylesToPrefs(prefs);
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
    await SecretPrefs.write(prefs, 'ntrip_pass', _passCtrl.text.trim());
    await SecretPrefs.write(prefs, 'cors_profiles', jsonEncode(_corsProfiles));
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

  Future<void> _savePointsToPrefs() {
    _saveTimer?.cancel();
    _saveTimer = null;
    // Capture immutable project-specific state synchronously before queueing.
    final project = _projectName;
    final revision = ++_pointsSaveGeneration;
    final journalSize = Journal.length(project);
    final pointsJson = jsonEncode([
      for (var i = 0; i < _savedPoints.length; i++) _pointRecord(i),
    ]);
    final trackJson = jsonEncode(trackRows(_track, _trackAlts));
    final corrupt = _corruptProjects.contains(project);
    final completer = Completer<void>();
    _pointsSaveTail = _pointsSaveTail.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        // Writes are serialized; each snapshot is bound to its original project.
        final ptsOk =
            corrupt ? true : await prefs.setString('pts_$project', pointsJson);
        final trkOk = await prefs.setString('track_$project', trackJson);
        if (ptsOk && trkOk) {
          if (!corrupt) Journal.clearIfUnchanged(project, journalSize);
        } else if (mounted) {
          _toast('Warning: Storage write failed — journal kept safe');
        }
        if (revision == _pointsSaveGeneration && project == _projectName) {
          _backupSoon();
        }
        completer.complete();
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  void _loadTrackFromPrefs(String? trackJson) {
    _track.clear();
    _trackAlts.clear();
    if (trackJson == null || trackJson.isEmpty) return;
    final (:points, :alts, :bad) = decodeTrack(trackJson);
    _track.addAll(points);
    _trackAlts.addAll(alts);
    if (bad) unawaited(_backupRaw('trk', _projectName, trackJson));
  }

  // ---- GNSS / Watchdog / Serial -------------------------------------------

  bool get _hasActiveConnection =>
      _roverConnected ||
      _ntripWanted ||
      _ntripConnected ||
      _trackRecord ||
      _usingInternalGps;

  /// Start/stop periodic timers and the foreground service with actual work.
  /// When everything is disconnected, no periodic Dart timer stays alive.
  void _syncPowerTimers() {
    if (!mounted) return;
    if (!_hasActiveConnection) {
      if (_backupTimer != null) unawaited(_backupPublic());
    }
    _startWatchdog();
    _startSmartBatteryOptimizer();
    unawaited(_syncBackgroundService());
  }

  void _startWatchdog() {
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
    if (!_hasActiveConnection) return;
    _watchdogTimer = Timer.periodic(const Duration(milliseconds: 1500), (_) {
      if (!mounted) return;
      final now = DateTime.now();
      if (!_hasActiveConnection) {
        _syncPowerTimers();
        return;
      }
      if (_roverConnected && _lastRoverPacketTime != null) {
        final missingFor = now.difference(_lastRoverPacketTime!).inMilliseconds;
        if (missingFor >= 5000 && !_usingInternalGps) {
          final reason =
              _connMode == 'USB' ? 'Satellite' : 'Bluetooth Disconnected';
          _handleExternalRoverLost(reason);
        }
      }
      if (_ntripDataWatchdog.isStalled(connected: _ntripConnected)) {
        _recoverStalledNtrip();
      }
      if (now.difference(_lastBatteryRead).inSeconds >= 10) {
        unawaited(_readBatteryLevel());
      }
      _expireStaleRover();
      _feedRtkDiagnostics();
      _updateSignalBanner(checkMistakes: true);
      if (_lastRtkFixed != _isRtkFixed) {
        setState(() {});
        _handleFixQualityTransition();
        _publishRoverPose();
      }
      _runBackgroundSupervisor(now);
    });
  }

  void _startUsbDeviceHeartbeat() {
    _usbDeviceSub?.cancel();
    _usbDeviceSub = _usbDeviceChannel.receiveBroadcastStream().listen(
      (event) {
        if (!mounted) return;
        final value = event?.toString();
        if (value == 'usb_detached') {
          unawaited(_onUsbDetached());
        } else if (value == 'usb_attached') {
          // Manual-only connect: do NOT auto-connect USB until user taps Connect.
          setState(() {
            _usbAttached = true;
            _usbDisconnected = false;
          });
        }
      },
      onError: (_) {},
    );
  }

  /// Ignores the start-up status event and unrelated USB devices.
  Future<void> _onUsbDetached() async {
    if (_usbPort == null) return;
    final left = await UsbSerial.listDevices();
    if (!mounted || _pickVerifiedUsbDevice(left) != null) return;
    _handleExternalRoverLost('Satellite', hardDetach: true);
  }

  /// External rover / USB link was lost. Tear down all active links and timers;
  /// never auto-start Phone GPS, BT/USB reconnect or NTRIP after a disconnect.
  void _handleExternalRoverLost(String reason, {bool hardDetach = false}) {
    if (!mounted) return;
    final wasRoverConnected = _roverConnected;
    final isUsbDetach = hardDetach;
    _clearRover();
    _btWanted = false;
    _btReconnectTimer?.cancel();
    _btReconnectTimer = null;
    _btReconnectAttempts = 0;
    _lg290pConfigGen++;
    _lg290pAckTimer?.cancel();
    _lg290pAckTimer = null;

    final closeUsb = hardDetach || _connMode == 'USB' || _usbPort != null;
    final closeBt = hardDetach || _connMode == 'BT' || _btConn != null;
    setState(() {
      _roverConnected = false;
      _usingInternalGps = false;
      if (isUsbDetach) {
        _usbAttached = false;
        _usbDisconnected = true;
      }
    });
    if (closeUsb) {
      unawaited(_usbSub?.cancel());
      _usbSub = null;
      try {
        unawaited(_usbPort?.close());
      } catch (_) {}
      _usbPort = null;
    }
    if (closeBt) {
      unawaited(_btSub?.cancel());
      _btSub = null;
      try {
        _btConn?.dispose();
      } catch (_) {}
      _btConn = null;
    }
    if (_ntripWanted || _ntripConnected) {
      _stopNtrip(status: 'Paused (Rover Disconnected)', announce: false);
    }
    _syncPowerTimers();
    if (wasRoverConnected) {
      // External rover loss automatically falls back to Phone GPS. Manual
      // Phone GPS disconnects use _stopPhoneGps and never enter this path.
      unawaited(_startInternalGpsFallback());
    }
    if (wasRoverConnected || isUsbDetach) {
      final what = reason == 'Satellite'
          ? 'Satellite disconnected'
          : '$reason. Satellite disconnected';
      _speakSupervisorAlert(
        'rover_lost_$reason',
        '$what. Reconnect manually when ready.',
      );
      _toast('$what.', seconds: 3);
    }
  }

  void _recoverStalledNtrip() {
    if (!_ntripWanted) return;
    final since = _ntripStreamSince;
    if (since != null && DateTime.now().difference(since).inSeconds >= 60) {
      _ntripStalls = 0;
    }
    _ntripStreamSince = null;
    _ntripDataWatchdog.clear();
    _ntripSocket?.destroy();
    _ntripSocket = null;
    if (++_ntripStalls > 3) {
      _stopNtrip(status: 'Paused (No corrections)');
      _speak('CORS warning. No corrections. Tap to reconnect.');
      return;
    }
    _speak('CORS warning. Corrections stalled.');
    _scheduleNtripRetry('No RTCM for 10 s', gen: _ntripGen);
  }

  void _speakSupervisorAlert(
    String key,
    String message, {
    Duration cooldown = const Duration(seconds: 30),
  }) {
    final now = DateTime.now();
    final last = _lastSupervisorAlertAt[key];
    if (last != null && now.difference(last) < cooldown) return;
    _lastSupervisorAlertAt[key] = now;
    _speak(message);
  }

  AppSupervisorSnapshot _buildSupervisorSnapshot() => AppSupervisorSnapshot(
        roverConnected: _roverConnected,
        usingPhoneGps: _usingInternalGps,
        usbConnected: _usbAttached,
        bluetoothConnected: _btConn != null,
        usbDisconnected: _usbDisconnected,
        gnssFresh: _isRecentReceiverValue(_lastRoverPacketTime),
        rtKFixed: _isRtkFixed,
        satelliteCount: _fix.sats,
        satelliteUsedCount: _satelliteCounts.used,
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
      );

  void _runBackgroundSupervisor(DateTime now) {
    if (now.difference(_lastSupervisorRun).inSeconds < 2) return;
    _lastSupervisorRun = now;
    final snapshot = _buildSupervisorSnapshot();

    final usbLostEdge = snapshot.usbDisconnected && !_wasUsbDisconnected;
    final roverLostEdge =
        _wasRoverConnected && !snapshot.roverConnected && !_usingInternalGps;
    final staleRoverEdge =
        snapshot.roverConnected && !snapshot.gnssFresh && !_usingInternalGps;
    if (usbLostEdge || roverLostEdge || staleRoverEdge) {
      _handleExternalRoverLost(
        _connMode == 'USB' ? 'Satellite' : 'Bluetooth Disconnected',
      );
    }
    _wasUsbDisconnected = snapshot.usbDisconnected;
    _wasRoverConnected = snapshot.roverConnected;

    final ntripHealthy = snapshot.ntripConnected && snapshot.correctionFresh;
    if (snapshot.roverConnected &&
        !_usingInternalGps &&
        snapshot.gnssFresh &&
        !snapshot.ntripWanted &&
        !snapshot.ntripConnected &&
        (snapshot.satelliteUsedCount >= 8 || snapshot.satelliteCount >= 8)) {
      _speakSupervisorAlert(
        'cors_ready_prompt',
        'Satellites ready. Connect CORS now for RTK Fixed accuracy.',
        cooldown: const Duration(minutes: 3),
      );
    }
    if (snapshot.ntripWanted && _wasNtripHealthy && !ntripHealthy) {
      _recoverStalledNtrip();
      _speakSupervisorAlert(
        'cors_lost',
        'CORS disconnected. Auto-reconnecting, pause shots until RTK Fixed returns.',
      );
    }
    _wasNtripHealthy = ntripHealthy;

    if (snapshot.batteryLevel < 15 && !_wasLowBattery) {
      _lowPowerMode = true;
      _speakSupervisorAlert(
        'low_battery',
        'Low battery. Low power mode enabled.',
        cooldown: const Duration(minutes: 2),
      );
      if (mounted) setState(() {});
    }
    _wasLowBattery = snapshot.batteryLevel < 15;

    if (!snapshot.ttsReady) {
      final lastInit = _lastSupervisorAlertAt['tts_init'];
      if (lastInit == null || now.difference(lastInit).inSeconds >= 60) {
        _lastSupervisorAlertAt['tts_init'] = now;
        unawaited(_initTts());
      }
    }
  }

  Future<void> _readBatteryLevel() async {
    _lastBatteryRead = DateTime.now();
    try {
      final value = await _bgChannel.invokeMethod<int>('getBatteryLevel');
      if (value == null || !mounted) return;
      final level = value.clamp(0, 100).toInt();
      if (level == _batteryLevel) return;
      setState(() {
        _batteryLevel = level;
        _lowPowerMode = level < 15 || _batteryStage > 0;
      });
    } catch (_) {
      // Android BatteryManager is optional on unsupported builds.
    }
  }

  /// Manual Phone GPS connect/disconnect. Never auto-starts on rover loss.
  Future<void> _togglePhoneGps() async {
    if (_usingInternalGps ||
        _phoneGpsSub != null ||
        _phoneGnssStatusSub != null) {
      _stopPhoneGps();
      if (mounted) setState(() {});
      _syncPowerTimers();
      _toast('Phone GPS disconnected');
      return;
    }
    if (_roverConnected) {
      _toast('Disconnect the external rover first');
      return;
    }
    if (_ntripWanted || _ntripConnected) {
      _stopNtrip(status: 'Paused (Phone GPS)', announce: false);
    }
    await _startInternalGpsFallback();
    _syncPowerTimers();
  }

  Future<void> _startInternalGpsFallback() async {
    if (!mounted ||
        _roverConnected ||
        _phoneGpsWanted ||
        _phoneGpsSub != null) {
      return;
    }
    LocationPermission perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.deniedForever ||
        perm == LocationPermission.denied) {
      _toast('Location permission required for Phone GPS');
      return;
    }
    if (!mounted || _roverConnected || _phoneGpsSub != null) return;
    _phoneGpsWanted = true;
    _startAndroidGnssStatus();
    try {
      _phoneGpsSub = Geolocator.getPositionStream(
        locationSettings: Platform.isAndroid
            ? AndroidSettings(
                accuracy: LocationAccuracy.high,
                distanceFilter: 0,
                intervalDuration: const Duration(seconds: 2),
              )
            : const LocationSettings(
                accuracy: LocationAccuracy.high,
                distanceFilter: 0,
              ),
      ).listen((pos) {
        if (!mounted || !_phoneGpsWanted || _roverConnected) return;
        final fixAge = DateTime.now().difference(pos.timestamp);
        if (fixAge.isNegative ||
            fixAge >= const Duration(seconds: 10) ||
            !RtkMonitor.isValidGeographicCoordinate(
              pos.latitude,
              pos.longitude,
            )) {
          return;
        }
        if (!_usingInternalGps) setState(() => _usingInternalGps = true);
        // Time stamp (hhmmss.sss, like GGA) so stale checks work.
        final t = pos.timestamp.toUtc();
        String two(int v) => v.toString().padLeft(2, '0');
        final fix = GnssFix(
          utcTime: '${two(t.hour)}${two(t.minute)}${two(t.second)}.'
              '${t.millisecond.toString().padLeft(3, '0')}',
          lat: pos.latitude,
          lon: pos.longitude,
          alt: pos.altitude,
          fixQuality: 1,
          sats: _cleanPhoneSatelliteCount,
          // Phone Location API does not report DOP: leave unknown (99.9) so
          // the strict HDOP <= 1.2 / PDOP <= 1.8 filter is never bypassed.
          hdop: 99.9,
          pdop: 99.9,
          vdop: 99.9,
          hAcc: pos.accuracy,
          vAcc: pos.altitudeAccuracy > 0 ? pos.altitudeAccuracy : 99.9,
          hasMeasuredAccuracy: true,
        );
        _lastPhoneFixAt = pos.timestamp;
        _recordTrack(fix);
        _updateFix(fix);
      }, onError: (_) {
        _stopPhoneGps();
        if (mounted) setState(() {});
        _syncPowerTimers();
      });
      if (mounted && _phoneGpsSub != null && !_usingInternalGps) {
        setState(() => _usingInternalGps = true);
      }
      _toast('Phone GPS connected');
    } catch (e) {
      _stopPhoneGps();
      debugPrint('Internal GPS fallback skipped: $e');
    }
  }

  void _startAndroidGnssStatus() {
    if (_phoneGnssStatusSub != null) return;
    _phoneGnssStatusSub = _gnssStatusChannel.receiveBroadcastStream().listen(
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
        usedInFix: entry['usedInFix'] == true ||
            (updated['$talker:$id']?.usedInFix ?? false),
      );
    }
    if (!mounted || !_phoneGpsWanted) return;
    _phoneSatelliteSignals
      ..clear()
      ..addAll(updated);
    if (_usingInternalGps) {
      _fix.sats = _cleanPhoneSatelliteCount;
    }
    _satNotifier.value++;
    _skyplotDialogSetState?.call(() {});
  }

  int get _cleanPhoneSatelliteCount => _phoneSatelliteSignals.values
      .where((satellite) =>
          satellite.usedInFix &&
          satellite.elevation >= GnssThresholds.minElevationDeg &&
          satellite.snr >= GnssThresholds.minSnrDbHz)
      .length;

  List<_SatelliteSignal> get _currentSkyplotSatellites =>
      (_usingInternalGps ? _phoneSatelliteSignals : _satelliteSignals)
          .values
          .toList();

  bool _nmeaChecksumOk(String line) {
    final star = line.indexOf('*');
    if (star < 0 || line.length < star + 3) return false;
    var c = 0;
    for (var i = 1; i < star; i++) {
      c ^= line.codeUnitAt(i);
    }
    final given = int.tryParse(line.substring(star + 1, star + 3), radix: 16);
    return given != null && given == c;
  }

  void _recordTrack(GnssFix f) {
    if (!_trackRecord ||
        f.lat == null ||
        f.lon == null ||
        f.fixQuality == 0 ||
        !f.hasMeasuredAccuracy ||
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
      final d = SurveyUnits.utmDistanceMeters(
        l.latitude,
        l.longitude,
        p.latitude,
        p.longitude,
      );
      if (d < _trackMinDistance) return;
    }
    final rawAlt =
        f.alt == null ? null : f.alt! - (_usingInternalGps ? 0.0 : _poleHeight);
    final trkAlt = rawAlt != null && rawAlt.isFinite ? rawAlt : null;
    _track.add(p);
    _trackAlts.add(trkAlt);
    Journal.append(_projectName,
        {'t': 'trk', 'lat': p.latitude, 'lon': p.longitude, 'alt': trkAlt});
    _lastTrackPointAt = now;
    _savePointsSoon();
  }

  void _forwardGga(String line) {
    final s = _ntripSocket;
    if (!_ntripConnected || s == null || _fix.fixQuality == 0) return;
    final now = DateTime.now();
    if (now.difference(_lastGgaSent).inMilliseconds < 900) return;
    _lastGgaSent = now;
    try {
      s.write('$line\r\n');
    } catch (_) {}
  }

  void _onIncomingSerialBytes(Uint8List bytes) {
    _nmeaBuffer += ascii.decode(bytes, allowInvalid: true);
    while (_nmeaBuffer.contains('\n')) {
      final idx = _nmeaBuffer.indexOf('\n');
      final line = _nmeaBuffer.substring(0, idx).trim();
      _nmeaBuffer = _nmeaBuffer.substring(idx + 1);
      if (!line.startsWith('\$') || !_nmeaChecksumOk(line)) continue;
      _lastRoverPacketTime = DateTime.now();
      _handleLg290pAckLine(line);
      _recentNmea.add(line);
      if (_recentNmea.length > 100) _recentNmea.removeAt(0);
      if (_nmeaLineStream.hasListener)
        _nmeaLineStream.add(List<String>.unmodifiable(_recentNmea));
      _rtk.onLine(line);
      _expireStaleRover();
      final updated = _nmea.parseLine(line);
      if (line.contains('GGA')) _syncSatelliteSignals();
      if (updated == null || !mounted) continue;
      // Leave phone fallback only on a valid rover GGA.
      if (line.contains('GGA') &&
          updated.fixQuality > 0 &&
          RtkMonitor.isValidGeographicCoordinate(updated.lat, updated.lon)) {
        _usingInternalGps = false;
        if (_phoneGpsSub != null) _stopPhoneGps();
      }
      final shifted = SiteCalibration.apply(updated);
      if (line.contains('GGA')) {
        _rawRoverNotifier.value = updated;
        _roverNotifier.value = shifted;
      }
      if (_usingInternalGps) continue;
      _rawFix = updated;
      if (_liveRover != null) _recordTrack(shifted);
      _updateFix(shifted);
      if (line.contains('GGA')) _forwardGga(line);
    }
    // Drop only a runaway partial line; complete sentences are already handled.
    if (_nmeaBuffer.length > 4096) {
      _nmeaBuffer = _nmeaBuffer.substring(_nmeaBuffer.length - 1024);
    }
  }

  /// Rebuilds the skyplot list and clean/rejected counts from the parser.
  void _syncSatelliteSignals() {
    final now = DateTime.now();
    final seen = _nmea.tracker.satellites(now);
    final used = _nmea.tracker.usedKeys(now);
    var clean = 0;
    for (final s in seen.values) {
      if (s.isClean) clean++;
    }
    _cleanGsvSats = clean;
    _rejectedMultipathSats = seen.length - clean;
    _satelliteSignals.clear();
    for (final s in seen.values) {
      final elevation = s.elevation;
      final azimuth = s.azimuth;
      if (elevation == null || azimuth == null) continue; // cannot plot
      _satelliteSignals[s.key] = _SatelliteSignal(
        talker: s.system,
        id: s.id,
        elevation: elevation,
        azimuth: azimuth,
        snr: s.snr,
        usedInFix: used.contains(s.key),
      );
    }
    if (_lastSatelliteUpdate == null ||
        now.difference(_lastSatelliteUpdate!) >
            const Duration(milliseconds: 500)) {
      if (mounted) {
        _satNotifier.value++;
        _uiTimer ??= Timer(const Duration(milliseconds: 500), _publishUi);
      }
      _lastSatelliteUpdate = now;
    }
  }

  /// Satellites (used, inView) for the active source; inView is never < used.
  ({int used, int inView}) get _satelliteCounts {
    final int used;
    final int inView;
    if (_usingInternalGps) {
      used = _cleanPhoneSatelliteCount;
      inView = _phoneSatelliteSignals.length;
    } else {
      // A stale fix must not keep showing satellites after a disconnect.
      used = _isRecentReceiverValue(_lastGgaPacketTime) ? _fix.sats : 0;
      inView = _nmea.tracker.inViewCount();
    }
    return (used: used, inView: math.max(used, inView));
  }

  static const Set<int> _knownGnssUsbVids = <int>{
    0x10C4, // Silicon Labs CP210x (7Semi LG290P)
    0x1A86, // WCH CH340 / CH341 / CH9102
    0x0403, // FTDI FT232R / FT2232
    0x067B, // Prolific PL2303
    0x1546, // u-blox
    0x2C7C, // Quectel
    0x0483, // STMicroelectronics Virtual COM
    0x2341, // Arduino CDC
  };

  int _scoreUsbReceiverDevice(UsbDevice d) {
    final desc =
        '${d.productName ?? ''} ${d.manufacturerName ?? ''} ${d.deviceName}'
            .toLowerCase();
    var score = 0;
    if (d.vid == 0x10C4 || d.vid == 0x2C7C) score += 100;
    if (d.vid != null && _knownGnssUsbVids.contains(d.vid)) score += 60;
    if (RegExp(r'lg290|quectel|7semi|gnss|gps|rtk').hasMatch(desc)) score += 80;
    if (RegExp(r'cp210|ch34|ch91|ftdi|pl2303|uart|serial|cdc').hasMatch(desc)) {
      score += 30;
    }
    return score;
  }

  UsbDevice? _pickVerifiedUsbDevice(List<UsbDevice> devices) {
    UsbDevice? best;
    var bestScore = 0;
    for (final d in devices) {
      final s = _scoreUsbReceiverDevice(d);
      if (s > bestScore) {
        bestScore = s;
        best = d;
      }
    }
    return best;
  }

  Future<void> _toggleRoverConnection() async {
    if (_roverConnected) {
      await _disconnectRover(manual: true);
    } else if (_btConnecting || (_btReconnectTimer?.isActive ?? false)) {
      _btWanted = false;
      _btReconnectTimer?.cancel();
      _btReconnectTimer = null;
      _btReconnectAttempts = 0;
      _toast('Bluetooth connect cancelled');
    } else {
      if (_connMode == 'USB') {
        await _connectUsb();
      } else {
        await _connectBluetooth();
      }
    }
  }

  Future<void> _connectUsb() async {
    if (_usbConnecting) return;
    _usbConnecting = true;
    try {
      _btWanted = false;
      _btReconnectTimer?.cancel();
      _btReconnectAttempts = 0;
      _stopPhoneGps();
      await _usbSub?.cancel();
      _usbSub = null;
      try {
        await _usbPort?.close();
      } catch (_) {}
      _usbPort = null;
      _clearRover();
      final devices = await UsbSerial.listDevices();
      if (devices.isEmpty) {
        _toast('No USB receiver detected');
        return;
      }
      final verified = _pickVerifiedUsbDevice(devices);
      if (verified == null) {
        final seen = devices
            .map((d) =>
                '${d.productName ?? d.deviceName} (VID:${d.vid?.toRadixString(16) ?? "?"})')
            .join(', ');
        _toast('No verified GNSS USB receiver found ($seen)');
        return;
      }
      final port = await verified.create();
      if (port == null) {
        _toast(
            'Unable to access USB device (${verified.productName ?? verified.deviceName})');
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
          unawaited(_disconnectRover());
        },
        onError: (_) {
          unawaited(_disconnectRover());
        },
        cancelOnError: true,
      );

      setState(() {
        _usbPort = port;
        _roverConnected = true;
        _usingInternalGps = false;
        _lastRoverPacketTime = DateTime.now();
      });
      _nmea.reset();
      _rtk.reset();
      _sendLg290pAntiMultipathConfig(usb: port);
      _feedRtkDiagnostics();
      _handleFixQualityTransition();
      _syncPowerTimers();
      _speak('Satellite connected.');
      _toast(
        'Rover connected (USB: ${verified.productName ?? verified.deviceName})',
        seconds: 2,
      );
    } catch (e) {
      _toast('USB error: $e');
    } finally {
      _usbConnecting = false;
    }
  }

  Future<bool> _ensureBtPermission() async {
    final r = await [
      Permission.bluetoothConnect,
      Permission.bluetoothScan,
    ].request();
    final s = r[Permission.bluetoothConnect];
    if (s != null && !s.isGranted) {
      _toast(s.isPermanentlyDenied
          ? 'Bluetooth permission denied. Enable it in App Settings.'
          : 'Bluetooth permission is required.');
      return false;
    }
    return true;
  }

  void _scheduleBluetoothReconnect() {
    if (!mounted ||
        !_btWanted ||
        _connMode != 'BT' ||
        _roverConnected ||
        _btConnecting ||
        _btDeviceAddress.isEmpty) {
      return;
    }
    if (_btReconnectTimer?.isActive == true) return;
    _btReconnectAttempts++;
    if (_btReconnectAttempts > 3) {
      _btWanted = false;
      _btReconnectTimer?.cancel();
      _btReconnectTimer = null;
      _toast('Bluetooth offline. Auto-reconnect paused to save battery.');
      return;
    }
    final delaySec = math.min(10, 1 << math.min(3, _btReconnectAttempts));
    _toast('Bluetooth dropped. Reconnecting in ${delaySec}s...', seconds: 2);
    _btReconnectTimer = Timer(Duration(seconds: delaySec), () {
      _btReconnectTimer = null;
      if (mounted && _btWanted && _connMode == 'BT' && !_roverConnected) {
        unawaited(_connectBluetooth(isReconnect: true));
      }
    });
  }

  Future<void> _onBluetoothLinkDropped() async {
    final wasConnected = _roverConnected;
    await _disconnectRover(manual: false);
    if (wasConnected && _btWanted && _connMode == 'BT' && mounted) {
      _scheduleBluetoothReconnect();
    }
  }

  Future<void> _connectBluetooth({bool isReconnect = false}) async {
    if (_btDeviceAddress.isEmpty) {
      if (!isReconnect) _toast('Select a Bluetooth device first');
      return;
    }
    if (_btConnecting) return;
    _btConnecting = true;
    var retry = false;
    try {
      if (!await _ensureBtPermission()) return;
      _stopPhoneGps();
      _btWanted = true;
      _btReconnectTimer?.cancel();
      _btReconnectTimer = null;
      await _btSub?.cancel();
      _btSub = null;
      try {
        _btConn?.dispose();
      } catch (_) {}
      _btConn = null;

      final conn = await _bluetooth.connect(_btDeviceAddress);
      if (conn == null) {
        if (!isReconnect) _toast('Bluetooth connection failed');
        retry = true;
        return;
      }
      if (!_btWanted || !mounted) {
        conn.dispose(); // cancelled while connecting
        return;
      }
      _btReconnectAttempts = 0;
      _btSub = conn.input?.listen(
        _onIncomingSerialBytes,
        onDone: () {
          unawaited(_onBluetoothLinkDropped());
        },
        onError: (_) {
          unawaited(_onBluetoothLinkDropped());
        },
        cancelOnError: true,
      );
      if (!mounted) {
        try {
          conn.dispose();
        } catch (_) {}
        return;
      }
      setState(() {
        _btConn = conn;
        _roverConnected = true;
        _usingInternalGps = false;
        _lastRoverPacketTime = DateTime.now();
      });
      _nmea.reset();
      _rtk.reset();
      _sendLg290pAntiMultipathConfig(bt: conn);
      _feedRtkDiagnostics();
      _handleFixQualityTransition();
      _syncPowerTimers();
      _speak('Satellite connected.');
      _toast(
        isReconnect ? 'Bluetooth reconnected' : 'Rover connected (Bluetooth)',
        seconds: 2,
      );
    } catch (e) {
      if (!isReconnect) _toast('Bluetooth error: $e');
      retry = true;
    } finally {
      _btConnecting = false;
      if (retry && _btWanted) _scheduleBluetoothReconnect();
    }
  }

  Future<void> _disconnectRover({bool manual = false}) async {
    if (manual) {
      _btWanted = false;
      _btReconnectTimer?.cancel();
      _btReconnectTimer = null;
      _btReconnectAttempts = 0;
    }
    _lg290pConfigGen++;
    _lg290pAckTimer?.cancel();
    _lg290pAckTimer = null;
    final wasConnected = _roverConnected;
    _clearRover();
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
      _usingInternalGps = false;
    });
    _stopPhoneGps();
    if (manual) {
      _usbDisconnected = false;
      _usbAttached = true;
      if (_ntripWanted || _ntripConnected) {
        _stopNtrip(status: 'Disconnected', announce: false);
      }
    }
    _syncPowerTimers();
    _feedRtkDiagnostics();
    _handleFixQualityTransition();
    if (wasConnected) {
      _speak('Satellite disconnected.');
    }
  }

  // ---- Background service (Foreground Service + WakeLock) ------------------

  String _backgroundStatusText() {
    final rover = _roverConnected
        ? 'Rover: ${_usbPort != null ? 'USB' : 'Bluetooth'}'
        : 'Rover: not connected';
    final cors = _ntripWanted && _ntripConnected
        ? 'Base Station: streaming'
        : _ntripWanted
            ? 'Base Station: connecting...'
            : 'Base Station: off';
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
    final want =
        _roverConnected || _ntripWanted || _trackRecord || _usingInternalGps;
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
      _toast('Enter Base Station host and mountpoint');
      return;
    }
    if (!_validPort(_portCtrl.text)) {
      _toast('Invalid port number');
      return;
    }
    await _saveSettings();
    _ntripRetryDelay = 1;
    _ntripRetryCount = 0;
    _ntripStalls = 0;
    _ntripWanted = true;
    _syncPowerTimers();
    await _startNtrip();
  }

  Future<void> _startNtrip() async {
    if (!_ntripWanted || !mounted) return;
    final gen = ++_ntripGen;
    _ntripHeaderTimeout?.cancel();
    _ntripHeaderTimeout = null;
    _ntripFirstRtcmTimeout?.cancel();
    _ntripFirstRtcmTimeout = null;
    _lastCorrectionPacketTime = null;
    final host = _hostCtrl.text.trim();
    final port = int.tryParse(_portCtrl.text.trim());
    final mount = _mountCtrl.text.trim();
    if (host.isEmpty ||
        port == null ||
        port < 1 ||
        port > 65535 ||
        mount.isEmpty ||
        mount.contains('/') ||
        mount.contains(' ') ||
        host.contains(RegExp(r'\s'))) {
      _stopNtrip(status: 'Invalid host, port or mountpoint');
      _toast('Enter a valid NTRIP host, port (1–65535) and mountpoint');
      return;
    }
    final auth = base64Encode(
      utf8.encode('${_userCtrl.text.trim()}:${_passCtrl.text.trim()}'),
    );
    _ntripRetry?.cancel();
    _ntripSocket?.destroy();
    _ntripSocket = null;
    setState(() => _ntripStatus = 'Connecting...');
    _ntripHeader.clear();
    _ntripHeaderDone = false;
    _ntripDataWatchdog.clear();
    _rtcmBaseStationParser.clear();
    _corsBasePosition = null;
    _lastGgaSent = DateTime.fromMillisecondsSinceEpoch(0);
    try {
      // Port 443 uses TLS; other ports remain raw TCP and are explicitly warned.
      final Socket socket;
      if (port == 443) {
        socket = await SecureSocket.connect(host, port,
            timeout: const Duration(seconds: 8),
            onBadCertificate: (_) => false);
      } else {
        if (mounted)
          _toast('Warning: NTRIP credentials use unencrypted TCP on this port');
        socket = await Socket.connect(host, port,
            timeout: const Duration(seconds: 8));
      }
      if (gen != _ntripGen || !_ntripWanted || !mounted) {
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
      _ntripHeaderTimeout = Timer(const Duration(seconds: 8), () {
        if (gen != _ntripGen || _ntripHeaderDone || !_ntripWanted || !mounted) {
          return;
        }
        if (identical(_ntripSocket, socket)) {
          _ntripSocket = null;
        }
        socket.destroy();
        _scheduleNtripRetry('NTRIP header timeout', gen: gen);
      });
      socket.listen(
        (data) => _onNtripData(socket, Uint8List.fromList(data), gen),
        onDone: () => _onNtripClosed(socket, gen),
        onError: (_) => _onNtripClosed(socket, gen),
        cancelOnError: true,
      );
    } catch (_) {
      if (gen == _ntripGen) {
        _scheduleNtripRetry('Connection failed', gen: gen);
      }
    }
  }

  void _onNtripData(Socket socket, Uint8List data, int gen) {
    if (gen != _ntripGen || !identical(socket, _ntripSocket)) return;
    if (!mounted) return;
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
        _toast('Base Station: mountpoint not found');
        return;
      }
      final accepted = RegExp(
              r'^(?:HTTP/\d(?:\.\d)?\s+200(?:\s|$)|ICY 200 OK$)',
              caseSensitive: false)
          .hasMatch(first.trim());
      if (!accepted) {
        final msg = first.contains('401')
            ? 'Authentication failed'
            : first.contains('404')
                ? 'Mountpoint not found'
                : 'Error: $first';
        _stopNtrip(status: msg);
        _toast('Base Station: $msg');
        return;
      }
      _ntripHeaderDone = true;
      _ntripStreamSince = DateTime.now();
      _ntripHeaderTimeout?.cancel();
      _ntripHeaderTimeout = null;
      payload = Uint8List.fromList(buf.sublist(end + skip));
      final wasConnected = _ntripConnected;
      setState(() {
        _ntripRetryCount = 0;
        _ntripRetryDelay = 1;
        _ntripConnected = true;
        _ntripStatus = 'Waiting for RTCM...';
      });
      _ntripFirstRtcmTimeout?.cancel();
      _ntripFirstRtcmTimeout = Timer(const Duration(seconds: 8), () {
        if (gen != _ntripGen ||
            !_ntripWanted ||
            _lastCorrectionPacketTime != null ||
            !mounted) {
          return;
        }
        if (identical(_ntripSocket, socket)) {
          _ntripSocket = null;
        }
        socket.destroy();
        _scheduleNtripRetry('No RTCM data', gen: gen);
      });
      _syncPowerTimers();
      if (!wasConnected) {
        _speak('CORS connected.');
      }
    }
    if (payload.isNotEmpty) {
      final acceptedFrames = _rtcmPump.add(payload);
      if (acceptedFrames > 0) {
        _ntripFirstRtcmTimeout?.cancel();
        _ntripFirstRtcmTimeout = null;
        if (_ntripStatus != 'Streaming RTCM') {
          setState(() => _ntripStatus = 'Streaming RTCM');
        }
        _lastCorrectionPacketTime = DateTime.now();
        _ntripDataWatchdog.markData();
      }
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

  void _onNtripClosed(Socket s, int gen) {
    if (gen != _ntripGen || !identical(s, _ntripSocket)) return;
    _ntripSocket = null;
    _scheduleNtripRetry('Connection lost', gen: gen);
  }

  void _scheduleNtripRetry(String why, {int? gen}) {
    if ((gen != null && gen != _ntripGen) || !_ntripWanted || !mounted) return;
    _ntripHeaderTimeout?.cancel();
    _ntripHeaderTimeout = null;
    _ntripFirstRtcmTimeout?.cancel();
    _ntripFirstRtcmTimeout = null;
    final retryGen = _ntripGen;
    final wasConnected = _ntripConnected;
    _ntripRetryCount++;
    _ntripRetryDelay = _ntripRetryCount <= 3
        ? (_ntripRetryDelay * 2).clamp(2, 16)
        : (_ntripRetryDelay * 2).clamp(30, 60);
    setState(() {
      _ntripConnected = false;
      _ntripStatus =
          '$why. Retry #$_ntripRetryCount in ${_ntripRetryDelay}s...';
    });
    _feedRtkDiagnostics();
    _handleFixQualityTransition();
    _syncPowerTimers();
    if (wasConnected) {
      _speak('CORS disconnected.');
    }
    _ntripRetry?.cancel();
    _ntripRetry = Timer(Duration(seconds: _ntripRetryDelay), () {
      if (retryGen == _ntripGen && _ntripWanted && mounted) {
        unawaited(_startNtrip());
      }
    });
  }

  void _stopNtrip({String status = 'Disconnected', bool announce = false}) {
    final wasConnected = _ntripConnected;
    final wasWanted = _ntripWanted;
    _ntripGen++;
    _ntripWanted = false;
    _ntripHeaderTimeout?.cancel();
    _ntripHeaderTimeout = null;
    _ntripFirstRtcmTimeout?.cancel();
    _ntripFirstRtcmTimeout = null;
    _lastCorrectionPacketTime = null;
    _ntripDataWatchdog.clear();
    _corsBasePosition = null;
    _rtcmBaseStationParser.clear();
    _ntripRetry?.cancel();
    _ntripSocket?.destroy();
    _ntripSocket = null;
    if (!mounted) return;
    setState(() {
      _ntripConnected = false;
      _ntripStatus = status;
    });
    _syncPowerTimers();
    _feedRtkDiagnostics();
    _handleFixQualityTransition();
    if (announce && (wasConnected || wasWanted)) {
      _speak('CORS disconnected.');
    }
  }

  // ---- Helpers & Surveys --------------------------------------------------

  String _qualityText(int q) {
    if (_usingInternalGps) {
      return q == 4
          ? 'PHONE GPS'
          : q > 0
              ? 'GPS'
              : 'NO FIX';
    }
    return switch (_rtkStatus) {
      RtkStatus.fixed => 'RTK FIXED',
      RtkStatus.float => 'RTK FLOAT',
      RtkStatus.dgps => 'DGPS',
      RtkStatus.single => 'SINGLE',
      RtkStatus.none => 'NO FIX',
    };
  }

  Color _liveFixColor() => switch (_rtkStatus) {
        RtkStatus.fixed => Colors.greenAccent,
        RtkStatus.float || RtkStatus.dgps => Colors.pinkAccent,
        _ => Colors.redAccent,
      };

  String _fmtAcc(double acc) {
    if (!acc.isFinite || acc >= 90.0) return 'N/A';
    if (acc < 1.0) return '${acc.toStringAsFixed(3)}m';
    return '${acc.toStringAsFixed(2)}m';
  }

  String _fmtFixAcc(GnssFix f, double acc) {
    // Only a fresh $GPGST from the rover counts as measured accuracy.
    if (_usingInternalGps || !f.hasMeasuredAccuracy) return 'N/A';
    return _fmtAcc(acc);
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
    // FIX66: imported maps per project (shown in Project Manager)
    _projectMapNames.clear();
    for (final k in prefs.getKeys()) {
      if (!k.startsWith('imported_layers_')) continue;
      final names = <String>[];
      try {
        for (final it in (jsonDecode(prefs.getString(k) ?? '[]') as List)) {
          if (it is Map) names.add(it['name']?.toString() ?? '');
        }
      } catch (_) {}
      _projectMapNames[k.substring('imported_layers_'.length)] = names;
    }
    _projectMapNames[_projectName] = [
      for (final l in _layers.layers)
        if (mapLayerToProjectJson(l) != null) l.name,
    ];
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
              if (!await _openSurvey(name)) return;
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
    ).then((_) => ctrl.dispose());
  }

  // Each survey keeps its own points.
  void _loadProjectExtras(SharedPreferences prefs) {
    _loadMarkerStylesFromPrefs(prefs);
    _projectAttributeNames.clear();
    final raw = prefs.getString('project_attributes_$_projectName');
    if (raw == null) return;
    try {
      final value = jsonDecode(raw);
      if (value is List) _projectAttributeNames.addAll(value.map((e) => '$e'));
    } on FormatException {
      // Damaged list: keep it empty.
    }
  }

  bool _isProjectSettingKey(String key, String project) {
    const prefixes = [
      'track_name_',
      'track_remarks_',
      'locked_',
      'pin_',
      'cal_de_',
      'cal_dn_',
      'cal_dh_',
      'cal_on_',
      'mcolors_',
      'micons_',
      'project_attributes_',
    ];
    return key.startsWith('sv_') ||
        key == 'units_distance' ||
        key == 'units_area' ||
        prefixes.any((prefix) => key == '$prefix$project');
  }

  /// Returns false when a newer open request replaced this one.
  Future<bool> _openSurvey(String name) async {
    final ticket = _loads.begin();
    try {
      final switched = await _loads.exclusive(() async =>
          _loads.isCurrent(ticket) && await _switchSurveyData(name));
      if (!switched) return false;
      await _loadProjectLayers(name, ticket);
      return _loads.isCurrent(ticket);
    } catch (_) {
      // The switch failed: finish loading whichever project is still active.
      if (_loads.isCurrent(ticket) && _layerSaves.owner != _projectName) {
        unawaited(_loadProjectLayers(_projectName, ticket));
      }
      rethrow;
    }
  }

  Future<bool> _switchSurveyData(String name) async {
    CogoSession.useProject(name);
    if (name != _projectName) {
      _trackRecord = false;
      AutoTopo.stop();
      _syncPowerTimers();
      await _saveSettings();
      await _savePointsToPrefs();
      await _backupPublic();
      await _saveRecordedGeometryLayers();
      _projectLayersSaveTimer?.cancel(); // FIX66
      await _saveProjectImportedLayers();
    } else {
      // Reload: write a pending map change before reading it back.
      _projectLayersSaveTimer?.cancel();
      await _saveProjectImportedLayers();
    }
    final prefs = await SharedPreferences.getInstance();
    final ptsRaw = prefs.getString('pts_$name');
    final trackRaw = prefs.getString('track_$name');
    final trackName =
        prefs.getString('track_name_$name') ?? prefs.getString('track_name');
    final trackRemarks = prefs.getString('track_remarks_$name') ??
        prefs.getString('track_remarks');
    if (!mounted) return false;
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
      _loadPointListIntoState(ptsRaw, name);
      _replayJournal();
      SiteCalibration.loadFrom(prefs, name);
      _loadProjectExtras(prefs);
    });
    await _savePointsToPrefs();
    await _saveSettings();
    return true;
  }

  void _clearProjectLayers() {
    for (final layer in _layers.layers
        .where((l) =>
            l.sourcePath.isNotEmpty ||
            l.isRecordedFeature ||
            l.name.startsWith('Photo_'))
        .toList()) {
      _layers.remove(layer);
    }
  }

  /// The only way project layers are loaded. [ticket] comes from [_loads];
  /// once a newer one exists nothing more is added for this project.
  Future<void> _loadProjectLayers(String name, int ticket) async {
    bool isCurrent() =>
        mounted && _loads.isCurrent(ticket) && name == _projectName;
    if (!isCurrent()) return;
    _layerSaves.owner = null;
    _recordedOwner = null;
    _clearProjectLayers();
    await _restoreRecordedGeometryLayers(name, isCurrent);
    if (!isCurrent()) return;
    _recordedOwner = name;
    await _restorePhotoLayers(name, isCurrent);
    if (!isCurrent()) return;
    await _restoreProjectImportedLayers(name, isCurrent);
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

  Future<void> _askBatteryExemptionOnce() async {
    await _startupDone.future;
    final prefs = await SharedPreferences.getInstance();
    if (!mounted || (prefs.getBool('battery_asked') ?? false)) return;
    await prefs.setBool('battery_asked', true);
    await _requestBatteryOptimizationExemption();
  }

  Future<void> _requestBatteryOptimizationExemption() async {
    try {
      final ignoring = await _bgChannel.invokeMethod<bool>(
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
    await _loads.exclusive(() => _deleteSurveyData(name));
  }

  Future<void> _deleteSurveyData(String name) async {
    final prefs = await SharedPreferences.getInstance();
    int? ticket;
    if (name == _projectName) {
      ticket = _loads.begin();
      _recordedOwner = null;
      _saveTimer?.cancel();
      _saveTimer = null;
      _projectLayersSaveTimer?.cancel();
      _layerSaves.owner = null;
    }
    // Queued writes must finish first, or they would recreate the project.
    await _pointsSaveTail.catchError((Object _) {});
    await _layerSaves.idle;
    await prefs.remove('pts_$name');
    await prefs.remove('track_$name');
    await prefs.remove('track_name_$name');
    await prefs.remove('track_remarks_$name');
    await prefs.remove('photo_records_$name');
    await prefs.remove('recorded_features_$name');
    await prefs.remove('imported_layers_$name'); // FIX66
    try {
      final mapsDir = await _projectMapsDir(name);
      if (await mapsDir.exists()) await mapsDir.delete(recursive: true);
    } catch (_) {}
    await prefs.remove('locked_$name');
    await prefs.remove('pin_$name');
    Journal.delete(name);
    for (final k in [
      'cal_de_',
      'cal_dn_',
      'cal_dh_',
      'cal_on_',
      'mcolors_',
      'micons_',
      'project_attributes_',
    ]) {
      await prefs.remove('$k$name');
    }
    if (ticket != null) {
      await prefs.remove('saved_points_json');
      final defaultLocked = prefs.getBool('locked_Default_Survey') ?? false;
      final defaultPtsRaw = prefs.getString('pts_Default_Survey');
      final defaultTrackRaw = prefs.getString('track_Default_Survey');
      if (!mounted) return;
      AutoTopo.stop();
      setState(() {
        _trackRecord = false;
        _projectName = 'Default_Survey';
        _projectLocked = defaultLocked;
        _stakeIndex = null;
        _cogoStakeTarget = null;
        _lastTrackPointAt = null;
        _loadTrackFromPrefs(defaultTrackRaw);
        _loadPointListIntoState(defaultPtsRaw, 'Default_Survey');
        SiteCalibration.loadFrom(prefs, 'Default_Survey');
        _loadProjectExtras(prefs);
      });
      _syncPowerTimers();
      await _loadProjectLayers('Default_Survey', ticket); // FIX66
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
                          color:
                              active ? Colors.greenAccent : Colors.pinkAccent,
                        ),
                        title: Text(sv.key),
                        isThreeLine:
                            (_projectMapNames[sv.key] ?? const <String>[])
                                .isNotEmpty,
                        subtitle: Text(
                          _projectSubtitle(sv.key, sv.value, active), // FIX66
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () async {
                          Navigator.pop(ctx);
                          if (!await _openSurvey(sv.key)) return;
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
                                if (!await _openSurvey(sv.key)) return;
                                _toast('Survey loaded: ${sv.key}');
                              },
                              child: Text(active ? 'Reload' : 'Open'),
                            ),
                            IconButton(
                              icon: const Icon(Icons.delete_outlined,
                                  color: Colors.red),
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
                                      'Delete ${sv.key}, its ${sv.value} points and ${(_projectMapNames[sv.key] ?? const <String>[]).length} imported maps? This cannot be undone.', // FIX66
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

  /// Returns [wanted], or wanted_2, wanted_3 ... if another point has it.
  String _uniqueName(String wanted, {int? skip}) {
    final base = wanted.trim().isEmpty ? _nextName('P') : wanted.trim();
    bool taken(String candidate) {
      final lower = candidate.toLowerCase();
      for (var i = 0; i < _savedNames.length; i++) {
        if (i != skip &&
            _savedNames[i].length == candidate.length &&
            _savedNames[i].toLowerCase() == lower) {
          return true;
        }
      }
      return false;
    }

    if (!taken(base)) return base;
    var n = 2;
    while (taken('${base}_$n')) {
      n++;
    }
    return '${base}_$n';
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
    int epochsOverride = 0,
  }) async {
    if (_projectLocked) {
      _showProjectLockedAlert();
      return;
    }
    if (_fix.lat == null || _fix.lon == null) {
      _toast('No GPS position available');
      return;
    }
    if (!_positionIsCurrent) {
      _toast('Position is not live');
      return;
    }
    var fix = _fix; // snapshot at button press
    var rtkFixed = _isRtkFixed;
    final label = _qualityText(fix.fixQuality); // label at button press
    final guard = SurveyBrain.guardPointRecord(
      lat: fix.lat!,
      lon: fix.lon!,
      isRtkFixed: rtkFixed,
      qualityLabel: _qualityText(fix.fixQuality),
      hAcc: (!_usingInternalGps && !fix.hasMeasuredAccuracy) ? null : fix.hAcc,
      vAcc: (!_usingInternalGps && !fix.hasMeasuredAccuracy) ? null : fix.vAcc,
      savedPoints: _savedPoints,
      savedNames: _savedNames,
    );
    if (guard.needsConfirm) {
      final dlgTitle = !guard.isRtkFixed
          ? 'No RTK Fix'
          : (guard.isNearDuplicate
              ? 'Near Duplicate (<0.3m)'
              : 'Accuracy Alert');
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          // FIX68: compact silent field-guard dialog
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 56, vertical: 24),
          titlePadding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          actionsPadding: const EdgeInsets.fromLTRB(8, 0, 8, 2),
          buttonPadding: const EdgeInsets.symmetric(horizontal: 6),
          title: Text(
            dlgTitle,
            style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800),
          ),
          content: Text(
            '${guard.reason ?? guard.qualityLabel} \u2022 H ${_fmtFixAcc(fix, fix.hAcc)}\nSave anyway?',
            style: const TextStyle(fontSize: 12.2),
          ),
          actions: [
            TextButton(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(48, 48),
              ),
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            TextButton(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(48, 48),
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    final guardOn = SiteCalibration.fixedGuard;
    bool good(GnssFix f) =>
        _isRtkFixed &&
        f.fixQuality == 4 &&
        f.hasMeasuredAccuracy &&
        f.hAcc <= SiteCalibration.maxHrms;
    // The dialog above already covers a missing fix; this covers high HRMS.
    final weak = guardOn && rtkFixed && fix.hasMeasuredAccuracy && !good(fix);
    if (weak && !guard.needsConfirm) {
      if (!await _confirm('High HRMS',
          'Accuracy exceeds ${(SiteCalibration.maxHrms * 100).toStringAsFixed(1)} cm. Save anyway?'))
        return;
    }
    if (rtkFixed && !_usingInternalGps && !fix.hasMeasuredAccuracy) {
      if (!mounted) return;
      if (!await _confirm(
          'Accuracy N/A', 'No fresh GST from the rover. Save anyway?')) return;
    }
    if (!mounted) return;
    var label2 = label;
    final epochs = epochsOverride > 0 ? epochsOverride : SiteCalibration.epochs;
    if (epochs > 1) {
      if (_liveRover == null) {
        _toast('Connect the RTK rover first');
        return;
      }
      var allFixed = rtkFixed;
      final avg = await showDialog<List<double>>(
        context: context,
        barrierDismissible: false,
        builder: (_) => AveragingDialog(
          fixes: _roverNotifier,
          accept: (f) {
            if (_liveRover == null) return false;
            if (guardOn && !weak && !good(f)) return false;
            allFixed = allFixed && _isRtkFixed;
            return true;
          },
        ),
      );
      if (avg == null || !mounted) return;
      fix = SiteCalibration.copy(
          fix, avg[0], avg[1], avg[2].isFinite ? avg[2] : null);
      if (rtkFixed && !allFixed) label2 = 'Mixed (fix lost)';
    }
    final name = _nextName('P');
    setState(() {
      _savedPoints.add(LatLng(fix.lat!, fix.lon!));
      _savedNames.add(name);
      _savedAlts.add(fix.alt == null
          ? null
          : fix.alt! - (_usingInternalGps ? 0.0 : _poleHeight));
      _savedQualities.add(label2);
      _savedRemarks.add(remarks.trim());
      _savedAttributes.add(Map<String, String>.from(attributes));
    });
    _savePointsToPrefs();
    _speak('Point saved.');
    _toast('$name saved ($label2)', seconds: 1);
  }

  Future<bool> _confirm(String title, String text) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(text),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('OK')),
          ],
        ),
      ) ==
      true;

  /// Shift = known position minus the live receiver position.
  Future<void> _calibrateTo(double easting, double northing) async {
    if (_liveRover == null) {
      _toast('Connect the rover first');
      return;
    }
    if (!_isRtkFixed &&
        !await _confirm('No RTK Fix',
            'Calibration without RTK Fixed can be wrong by metres. Continue?'))
      return;
    if (!mounted) return;
    final project = _projectName;
    // Started with RTK Fixed: average only Fixed readings.
    final needFixed = _isRtkFixed;
    final avg = await showDialog<List<double>>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AveragingDialog(
        fixes: _rawRoverNotifier,
        target: 5,
        accept: (f) => _liveRover != null && (!needFixed || _isRtkFixed),
      ),
    );
    if (avg == null || !mounted || project != _projectName) return;
    final u = SurveyUnits.latLonToUtm(avg[0], avg[1]);
    final de = easting - u[1], dn = northing - u[0];
    if (!await _confirm('Apply calibration?',
        'dE ${de.toStringAsFixed(3)} m\ndN ${dn.toStringAsFixed(3)} m')) return;
    _setCalibration(de, dn, true);
  }

  void _setCalibration(double de, double dn, bool on) {
    setState(() {
      SiteCalibration.dE = de;
      SiteCalibration.dN = dn;
      SiteCalibration.active = on;
    });
    if (!_usingInternalGps) {
      _fix = SiteCalibration.apply(_rawFix);
      _fixNotifier.value = _fix;
      _publishRoverPose();
    }
    SiteCalibration.save();
  }

  void _calibrateToLatLon(double lat, double lon) {
    final u = SurveyUnits.latLonToUtm(lat, lon);
    _calibrateTo(u[1], u[0]);
  }

  Future<void> _enterKnownPoint() async {
    final e = TextEditingController(), n = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Known point'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
              controller: e,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Easting')),
          TextField(
              controller: n,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Northing')),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Next')),
        ],
      ),
    );
    final east = double.tryParse(e.text.trim()),
        north = double.tryParse(n.text.trim());
    e.dispose();
    n.dispose();
    if (ok != true || !mounted) return;
    if (east == null || north == null) {
      _toast('Invalid Easting / Northing');
      return;
    }
    await _calibrateTo(east, north);
  }

  /// Vector lines within about 300 m of [at], for plot boundary tracing.
  List<List<LatLng>> _parcelLinesNear(LatLng at) {
    const dLat = 0.0027, dLon = 0.003;
    final out = <List<LatLng>>[];
    void offer(List<LatLng> pts) {
      for (var i = 0; i + 1 < pts.length; i++) {
        final a = pts[i], b = pts[i + 1];
        if (math.min(a.latitude, b.latitude) > at.latitude + dLat ||
            math.max(a.latitude, b.latitude) < at.latitude - dLat ||
            math.min(a.longitude, b.longitude) > at.longitude + dLon ||
            math.max(a.longitude, b.longitude) < at.longitude - dLon) {
          continue;
        }
        out.add([a, b]);
      }
    }

    for (final l in _layers.layers) {
      if (!l.visible || l.kind != LayerKind.vector || l.isRecordedFeature) {
        continue;
      }
      final ds = l.compactDataset;
      if (ds != null && !ds.isLocal) {
        final verts = ds.lod0.vertices;
        final starts = ds.lod0.lineStarts;
        for (final id in ds.lineIndex.query(at.longitude - dLon,
            at.latitude - dLat, at.longitude + dLon, at.latitude + dLat)) {
          if (id < 0 || id + 1 >= starts.length) continue;
          final pts = [
            for (var v = starts[id]; v < starts[id + 1]; v++)
              LatLng(verts[v * 2 + 1], verts[v * 2])
          ];
          if (pts.length > 2 &&
              id < ds.closedFlags.length &&
              ds.closedFlags[id] == 1) {
            pts.add(pts.first);
          }
          offer(pts);
        }
        continue;
      }
      for (final line in l.lines) {
        offer(line.points);
      }
      for (final poly in l.polygons) {
        if (poly.points.isNotEmpty) {
          offer([...poly.points, poly.points.first]);
        }
      }
    }
    return out;
  }

  void _pickOnMap(void Function(LatLng) onPicked) {
    setState(() => _tabIndex = 2);
    final map = _mapKey.currentState;
    if (map == null) {
      _toast('Open the Map screen first');
      return;
    }
    map.pickCoordinate(onPicked);
  }

  void _openLineStakeout() {
    LineStakeoutPage.useProject(_projectName);
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => LineStakeoutPage(
        fixes: _roverNotifier,
        names: _savedNames,
        points: _savedPoints,
        isRtkFixed: () => _isRtkFixed,
        speak: _speak,
        pickOnMap: _pickOnMap,
      ),
    ));
  }

  void _openAutoTopo() => _openSheet((ctx) => [
        _sheetHeader('Auto-Topo settings'),
        _sheetItem(
            ctx,
            AutoTopo.onlyFixed
                ? Icons.check_box
                : Icons.check_box_outline_blank,
            'RTK Fixed Only (Default ON)', () {
          AutoTopo.onlyFixed = !AutoTopo.onlyFixed;
          _toast(AutoTopo.onlyFixed
              ? 'Auto-Topo: RTK Fixed only ON'
              : 'Auto-Topo: Any fix allowed');
        }),
        _sheetHeader('Auto-Topo interval'),
        for (final m in const [1, 2, 5])
          _sheetItem(ctx, Icons.straighten, 'Every $m m',
              () => _startAutoTopo(true, m.toDouble())),
        for (final s in const [2, 5])
          _sheetItem(ctx, Icons.timer, 'Every $s s',
              () => _startAutoTopo(false, s.toDouble())),
        _sheetItem(ctx, Icons.stop, 'Stop Auto-Topo', AutoTopo.stop),
      ]);

  void _startAutoTopo(bool byDistance, double step) {
    if (_projectLocked) {
      _showProjectLockedAlert();
      return;
    }
    final project = _projectName;
    var next = 1;
    setState(() => _tabIndex = 2);
    AutoTopo.start(
      byDistance: byDistance,
      step: step,
      requireFixed: AutoTopo.onlyFixed,
      read: () {
        final f = _liveRover;
        if (!mounted || f == null) return null;
        if ((AutoTopo.onlyFixed || SiteCalibration.fixedGuard) &&
            !_isRtkFixed) {
          return null;
        }
        return f;
      },
      save: (f) {
        if (!mounted || _projectLocked || _projectName != project) return false;
        while (_savedNames.contains('T$next')) {
          next++;
        }
        setState(() {
          _savedPoints.add(LatLng(f.lat!, f.lon!));
          _savedNames.add('T$next');
          _savedAlts.add(f.alt == null ? null : f.alt! - _poleHeight);
          _savedQualities.add(_isRtkFixed ? 'RTK FIXED' : 'NOT FIXED');
          _savedRemarks.add('AUTO-TOPO');
          _savedAttributes.add(<String, String>{});
        });
        Journal.append(_projectName,
            {'t': 'pt', ..._pointRecord(_savedPoints.length - 1)});
        _savePointsSoon();
        return true;
      },
    );
    _toast('Auto-Topo started (rover positions only)');
  }

  CopilotData _copilotData() {
    final f = _liveRover;
    return CopilotData(
      points: _savedPoints,
      names: _savedNames,
      // boundaryPoints intentionally left null so CopilotSheet can
      // build multi-boundary selector chips from points/names.
      boundaryPoints: null,
      boundaryNames: null,
      boundaryGroupName: null,
      rover: f != null,
      status: f == null
          ? 'No rover fix'
          : switch (_rtkStatus) {
              RtkStatus.fixed => 'RTK Fixed',
              RtkStatus.float => 'RTK Float',
              RtkStatus.dgps => 'DGPS',
              RtkStatus.single => 'Single',
              RtkStatus.none => 'No fix',
            },
      fixQuality: f == null
          ? 0
          : _isRtkFixed
              ? 4
              : (f.fixQuality == 4 ? 5 : f.fixQuality),
      sats: f?.sats ?? 0,
      hdop: f?.hdop ?? 99.9,
      pdop: f?.pdop ?? 99.9,
      hrms: f != null && !_usingInternalGps && f.hasMeasuredAccuracy
          ? f.hAcc
          : null,
      diffAge: f?.diffAgeSeconds,
      ntrip: _ntripConnected,
      calOn: SiteCalibration.active,
      dE: SiteCalibration.dE,
      dN: SiteCalibration.dN,
      projectId: _projectName,
    );
  }

  // AI_V2
  String _aiStamp = '';
  List<CopilotAlert> _aiAlerts = const [];

  List<CopilotAlert> _liveAlerts() {
    final d = _copilotData();
    final k =
        '${Object.hashAll(d.points)}|${d.rover}|${d.fixQuality}|${d.pdop.toStringAsFixed(1)}|${d.ntrip}';
    if (k != _aiStamp) {
      _aiStamp = k;
      _aiAlerts = alerts(d).where((a) => !a.isSignal).toList();
    }
    return _aiAlerts;
  }

  void _runAiAction(String a) {
    if (a == 'cogo') _openCogo();
    if (a == 'cal') _openCalibrationSheet();
    if (a == 'dxf') _exportDxf();
    if (a == 'ntrip') _showCorsDialog();
    if (a == 'stakeout') {
      setState(() {
        _mapTool = 'stakeout';
        _toolNonce++;
        _tabIndex = 2;
      });
    }
    if (a == 'export_report') {
      SurveyReportGenerator.showReportSheet(
        context,
        projectName: _projectName,
        points: List<LatLng>.of(_savedPoints),
        names: List<String>.of(_savedNames),
        remarks: List<String>.of(_savedRemarks),
        statuses: List<String>.of(_savedQualities),
        areaUnitLabel:
            '${(SurveySettings.kathaSqFt / 435.6).toStringAsFixed(3)} Decimal / Katha',
        katthaSqFt: SurveySettings.kathaSqFt,
      );
    }
    if (a.startsWith('zoom:')) {
      final i = int.tryParse(a.substring(5)) ?? 0;
      if (i >= 0 && i < _savedPoints.length) {
        setState(() => _tabIndex = 2);
        _mapKey.currentState?.zoomToPoints([_savedPoints[i]]);
      }
    }
    if (a.startsWith('khesra:')) {
      final qKhesra = a.substring(7).trim();
      if (qKhesra.isNotEmpty) {
        unawaited(() async {
          final all = await KhesraSearchEngine.indexAllKhesrasAsync(
              _layers.layers,
              currentGps: null);
          final found = KhesraSearchEngine.searchKhesra(all, qKhesra);
          if (!mounted) return;
          if (found.isEmpty) {
            _toast('खेसरा $qKhesra नक्शे में नहीं मिला');
            return;
          }
          final m = found.first;
          setState(() => _tabIndex = 2);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _mapKey.currentState?.focusCoordinate(m.latLng);
          });
          _toast('खेसरा ${m.rawText} (${m.mauzaLabel}) पर ज़ूम किया गया');
        }());
      }
    }
  }

  void _openCopilot([String? initialQuery]) {
    unawaited(KhesraSearchEngine.indexAllKhesrasAsync(_layers.layers,
        currentGps: null));
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => CopilotSheet(
        initialQuery: initialQuery,
        read: _copilotData,
        speak: (t) => _speak(t, force: true),
        captureMapPng: () async {
          if (_tabIndex != 2 && mounted) {
            setState(() => _tabIndex = 2);
            await Future<void>.delayed(const Duration(milliseconds: 120));
          }
          return _mapKey.currentState?.captureMapSnapshotPng();
        },
        onAction: (a) {
          Navigator.pop(ctx);
          _runAiAction(a);
        },
      ),
    );
  }

  void _openCogo() {
    CogoSession.useProject(_projectName);
    CogoPage.open(
      context,
      CogoHost(
        names: _savedNames,
        points: _savedPoints,
        rtk: () {
          final f = _liveRover;
          if (f == null) return null;
          if (SiteCalibration.fixedGuard && !_isRtkFixed) {
            return null;
          }
          if (!_isRtkFixed) _toast('Warning: RTK is not Fixed');
          return LatLng(f.lat!, f.lon!);
        },
        pickOnMap: (onPicked) {
          setState(() => _tabIndex = 2);
          final map = _mapKey.currentState;
          if (map == null) {
            _toast('Open the Map screen first');
            return;
          }
          map.pickCoordinate(onPicked);
        },
        parcelLines: _parcelLinesNear,
        findKhesra: (query) async {
          final all = await KhesraSearchEngine.indexAllKhesrasAsync(
              _layers.layers,
              currentGps: null);
          final found = KhesraSearchEngine.searchKhesra(all, query);
          if (found.isEmpty) return null;
          final k = found.first;
          return (at: k.latLng, label: '${k.rawText} (${k.mauzaLabel})');
        },
        show: (pts) {
          setState(() => _tabIndex = 2);
          _mapKey.currentState?.zoomToPoints(pts);
        },
        save: (list) {
          if (_projectLocked) {
            _showProjectLockedAlert();
            return;
          }
          for (final e in list) {
            _addManualPoint(e.key, e.value.latitude, e.value.longitude,
                remarks: 'COGO', persist: false);
          }
          _savePointsToPrefs();
          _toast('${list.length} COGO points saved');
        },
        stakeout: (name, p) {
          setState(() {
            _mapTool = 'stakeout';
            _stakeIndex = null;
            _cogoStakeTarget = p;
            _cogoStakeLabel = name;
            _toolNonce++;
            _tabIndex = 2;
          });
        },
      ),
    );
  }

  Future<void> _enterHeightOffset() async {
    final ctrl =
        TextEditingController(text: SiteCalibration.dH.toStringAsFixed(3));
    final value = await showDialog<double>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Height datum offset (m)'),
        content: TextField(
          controller: ctrl,
          keyboardType: const TextInputType.numberWithOptions(
              signed: true, decimal: true),
          decoration: const InputDecoration(
              helperText: 'Benchmark height minus measured height'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(d, double.tryParse(ctrl.text)),
              child: const Text('Apply')),
        ],
      ),
    );
    ctrl.dispose();
    if (value == null || !value.isFinite || !mounted) return;
    SiteCalibration.dH = value;
    _setCalibration(SiteCalibration.dE, SiteCalibration.dN,
        SiteCalibration.active || value != 0);
  }

  void _openCalibrationSheet() => _openSheet((ctx) => [
        _sheetHeader(SiteCalibration.active
            ? 'Calibration on: dE ${SiteCalibration.dE.toStringAsFixed(3)}, dN ${SiteCalibration.dN.toStringAsFixed(3)}'
            : 'Calibration off'),
        _sheetItem(
            ctx, Icons.list, 'Pick any saved point', _pickCalibrationPoint),
        _sheetItem(
            ctx, Icons.keyboard, 'Enter Easting / Northing', _enterKnownPoint),
        _sheetItem(
            ctx,
            Icons.touch_app,
            'Tap point on map / plan',
            () => _mapKey.currentState?.pickCoordinate(
                (p) => _calibrateToLatLon(p.latitude, p.longitude))),
        _sheetItem(
            ctx,
            Icons.height,
            'Height offset: ${SiteCalibration.dH.toStringAsFixed(3)} m',
            _enterHeightOffset),
        _sheetItem(ctx, Icons.restart_alt, 'Reset calibration', () {
          SiteCalibration.dH = 0;
          _setCalibration(0, 0, false);
        }),
        _sheetHeader('Point averaging (samples)'),
        for (final n in const [1, 5, 10, 15])
          _sheetItem(
              ctx,
              SiteCalibration.epochs == n
                  ? Icons.radio_button_checked
                  : Icons.radio_button_off,
              n == 1 ? 'Instant' : '$n samples', () {
            SiteCalibration.epochs = n;
            SiteCalibration.save();
            _toast(n == 1
                ? 'Point averaging: Instant (1 sample)'
                : 'Point averaging: $n samples सेट किया गया');
          }),
        _sheetItem(
            ctx,
            SiteCalibration.fixedGuard
                ? Icons.check_box
                : Icons.check_box_outline_blank,
            'RTK Fixed only guard (HRMS 0.03 m)', () {
          SiteCalibration.fixedGuard = !SiteCalibration.fixedGuard;
          SiteCalibration.save();
          _toast(SiteCalibration.fixedGuard
              ? 'RTK Fixed only guard चालू है (ON)'
              : 'RTK Fixed only guard बंद है (OFF)');
        }),
      ]);

  void _pickCalibrationPoint() => _openSheet((ctx) => [
        _sheetHeader('Known point'),
        for (var i = 0; i < _savedPoints.length && i < _savedNames.length; i++)
          _sheetItem(
              ctx,
              Icons.place,
              _savedNames[i],
              () => _calibrateToLatLon(
                  _savedPoints[i].latitude, _savedPoints[i].longitude)),
      ]);

  void _addManualPoint(
    String name,
    double lat,
    double lon, {
    String remarks = '',
    Map<String, String> attributes = const {},
    bool persist = true,
    double? alt,
    String quality = 'MANUAL',
  }) {
    if (_projectLocked) {
      _showProjectLockedAlert();
      return;
    }
    final unique = _uniqueName(name);
    if (persist && unique != name.trim()) {
      _toast('"$name" पहले से है, "$unique" नाम से सेव किया', seconds: 3);
    }
    setState(() {
      _savedPoints.add(LatLng(lat, lon));
      _savedNames.add(unique);
      _savedAlts.add(alt != null && alt.isFinite ? alt : null);
      _savedQualities.add(quality);
      _savedRemarks.add(remarks.trim());
      _savedAttributes.add(Map<String, String>.from(attributes));
    });
    if (persist) _savePointsToPrefs();
    _speak('Point saved.');
  }

  final List<VoidCallback> _moveUndoStack = [];

  void _undoLastMove() {
    if (_projectLocked || _moveUndoStack.isEmpty) return;
    _moveUndoStack.removeLast()();
  }

  void _movePoint(int idx, double lat, double lon) {
    if (_projectLocked) {
      _showProjectLockedAlert();
      return;
    }
    if (idx < 0 || idx >= _savedPoints.length) return;
    final project = _projectName;
    final old = _savedPoints[idx];
    final oldQuality = _savedQualities[idx];
    final oldAttributes = Map<String, String>.from(_savedAttributes[idx]);
    final moved = LatLng(lat, lon);
    setState(() {
      _savedPoints[idx] = moved;
      _savedQualities[idx] = 'MANUAL';
      _savedAttributes[idx] = {
        'original_gnss': '${old.latitude},${old.longitude}'
            ' alt=${_savedAlts[idx] ?? '-'} q=$oldQuality',
        ...oldAttributes, // keeps the first original reading
      };
    });
    _savePointsToPrefs();
    void undo() {
      if (!mounted ||
          project != _projectName ||
          idx >= _savedPoints.length ||
          _savedPoints[idx] != moved) {
        return;
      }
      setState(() {
        _savedPoints[idx] = old;
        _savedQualities[idx] = oldQuality;
        _savedAttributes[idx] = oldAttributes;
      });
      _savePointsToPrefs();
    }

    _moveUndoStack.add(undo);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('${_savedNames[idx]} moved (MANUAL)'),
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () {
          if (_moveUndoStack.remove(undo)) undo();
        },
      ),
    ));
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
      if (idx < _savedMarkerColors.length) _savedMarkerColors.removeAt(idx);
      if (idx < _savedMarkerIcons.length) _savedMarkerIcons.removeAt(idx);
      _stakeIndex = null;
    });
    _savePointsToPrefs();
  }

  String _safeFilePrefix() {
    final clean = _projectName.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    return clean.isEmpty ? 'Survey' : clean;
  }

  Future<Directory> _exportDir() async =>
      await getExternalStorageDirectory() ??
      await getApplicationDocumentsDirectory();

  String _csvCell(String v) {
    final t = v.replaceAll(RegExp(r'[\r\n]+'), ' ');
    return t.contains(',') || t.contains('"')
        ? '"${t.replaceAll('"', '""')}"'
        : t;
  }

  Future<void> _exportCsv() async {
    if (_savedPoints.isEmpty) {
      _toast('No points to export');
      return;
    }
    try {
      final sb = StringBuffer(
        '\uFEFFName,Latitude,Longitude,Northing_${SurveySettings.zoneLabel},Easting_${SurveySettings.zoneLabel},Elevation,Status,Remarks,Attributes\n',
      );
      for (int i = 0; i < _savedPoints.length; i++) {
        final p = _savedPoints[i];
        if (!p.latitude.isFinite || !p.longitude.isFinite) continue;
        final pName = i < _savedNames.length ? _savedNames[i] : 'P${i + 1}';
        final pAlt = i < _savedAlts.length ? _savedAlts[i] : null;
        final pQual = i < _savedQualities.length ? _savedQualities[i] : 'GPS';
        final utm = SurveyUnits.latLonToUtm(p.latitude, p.longitude);
        sb.writeln(
          '${_csvCell(pName)},${p.latitude.toStringAsFixed(8)},${p.longitude.toStringAsFixed(8)},${utm[0].toStringAsFixed(3)},${utm[1].toStringAsFixed(3)},${pAlt?.toStringAsFixed(2) ?? ''},${_csvCell(pQual)},${_csvCell(i < _savedRemarks.length ? _savedRemarks[i] : '')},${_csvCell(i < _savedAttributes.length ? _savedAttributes[i].entries.map((e) => '${e.key}=${e.value}').join('; ') : '')}',
        );
      }
      final name =
          '${_safeFilePrefix()}_points_${DateTime.now().toIso8601String().substring(0, 19).replaceAll(RegExp(r'[-:]'), '')}.csv';
      final saved = await PublicStorage.saveBytes(
        name,
        Uint8List.fromList(utf8.encode(sb.toString())),
      );
      _toastShare('CSV (${saved.displayPath})', saved.sharePath);
    } catch (e) {
      _toast('Export failed: $e');
    }
  }

  Future<void> _exportDxf() async {
    if (_savedPoints.isEmpty &&
        _track.length < 2 &&
        !_layers.layers.any((l) => l.isRecordedFeature)) {
      _toast('No points to export');
      return;
    }
    try {
      final features = _layers.layers.where((l) => l.isRecordedFeature);
      final text = buildDxf(
        points: _savedPoints,
        names: _savedNames,
        alts: _savedAlts,
        remarks: _savedRemarks,
        boundaries: [
          for (final l in features) ...[
            for (final x in l.lines) (pts: x.points, closed: false),
            for (final x in l.polygons) (pts: x.points, closed: true),
          ],
        ],
        track: _track,
        trackAlts: _trackAlts,
      );
      final saved = await saveDxf('${_safeFilePrefix()}_autocad.dxf', text);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('DXF saved'),
          content: Text(saved.shown),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Close')),
            FilledButton(
              onPressed: () {
                Navigator.pop(ctx);
                Share.shareXFiles([XFile(saved.share)]);
              },
              child: const Text('Share'),
            ),
          ],
        ),
      );
    } catch (e) {
      _toast('Export failed: $e');
    }
  }

  Future<void> _shareProject() async {
    try {
      final dir = await _exportDir();
      final file = File('${dir.path}/${_safeFilePrefix()}_project.mfplus.zip');
      await _writeAtomic(file, await _buildProjectArchiveBytes());
      await _publish(file);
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
      final saved = await PublicStorage.saveBytes(
        '${_safeFilePrefix()}.geojson',
        Uint8List.fromList(
          utf8.encode(
            jsonEncode({'type': 'FeatureCollection', 'features': features}),
          ),
        ),
      );
      _toastShare('GeoJSON (${saved.displayPath})', saved.sharePath);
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
        final alt = i < _savedAlts.length ? _savedAlts[i] : null;
        xml.write(
          '<Placemark><name>${_xmlEscape(name)}</name><description>${_xmlEscape(remarks)}</description>'
          '<Point><coordinates>${point.longitude},${point.latitude}${alt == null ? '' : ',$alt'}</coordinates></Point></Placemark>',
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
      final saved = await PublicStorage.saveBytes(
        '${_safeFilePrefix()}.kml',
        Uint8List.fromList(utf8.encode(xml.toString())),
      );
      _toastShare('KML (${saved.displayPath})', saved.sharePath);
    } catch (error) {
      _toast('KML export failed: $error');
    }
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

  Future<void> _importProjectFile() async {
    if (_projectLocked) {
      _showProjectLockedAlert();
      return;
    }
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        withData: false,
      );
      if (result == null || result.files.isEmpty) return;
      final picked = result.files.single;
      final ext = picked.name.split('.').last.toLowerCase();
      if (ext == 'zip' || ext == 'mfplus') {
        final bytes = picked.bytes ??
            (picked.path == null
                ? null
                : await File(picked.path!).readAsBytes());
        if (bytes == null) throw StateError('Selected archive is not readable');
        await _restoreProjectArchive(bytes);
      } else if (ext == 'json') {
        final content = picked.bytes != null
            ? utf8.decode(picked.bytes!)
            : await File(picked.path!).readAsString();
        await _applyProjectContent(content);
      } else if (ext == 'csv') {
        final content = picked.bytes != null
            ? utf8.decode(picked.bytes!)
            : await File(picked.path!).readAsString();
        _importCsvText(content);
        await _savePointsToPrefs();
        _toast('CSV points imported');
      } else {
        throw FormatException('Unsupported project file: .$ext');
      }
    } on FormatException catch (error) {
      _toast('Import format error: ${error.message}');
    } catch (error) {
      _toast('Project import failed: $error');
    }
  }

  Future<void> _restoreProjectArchive(List<int> bytes) async {
    final archive = ProjectArchive.decode(bytes);
    final state = archive.state;
    final project = (state['project'] ?? archive.projectId).toString();
    final points = state['points'];
    if (points is! List)
      throw const FormatException('Archive points are missing');
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    if (prefs.containsKey('pts_$project') &&
        !await _confirm('Replace project?',
            '"$project" already exists and will be overwritten.')) return;
    await _savePointsToPrefs();
    // Write any pending map change to the current project before replacing data.
    _projectLayersSaveTimer?.cancel();
    await _saveProjectImportedLayers();
    _unrestored.remove(project);
    final mapDir = await _projectMapsDir(project);
    await mapDir.create(recursive: true);
    final token = DateTime.now().microsecondsSinceEpoch.toString();
    final staging = Directory(p.join(mapDir.path, '.restore_staging_$token'));
    final committed = Directory(p.join(mapDir.path, 'restore_$token'));
    final restoredPaths = <String, String>{};
    final oldPrefs = snapshotPrefs(prefs);
    var filesCommitted = false;
    // No layer save may overwrite the data being restored.
    final release = await _loads.lock();
    final ticket = _loads.begin();
    final previousProject = _projectName;
    final previousOwner = _layerSaves.owner;
    final previousRecordedOwner = _recordedOwner;
    _layerSaves.owner = null;
    _recordedOwner = null;
    await _layerSaves.idle;
    try {
      await staging.create(recursive: true);
      for (final entry in archive.attachments.entries) {
        final relative = p.posix.normalize(entry.key.replaceAll('\\', '/'));
        if (relative.startsWith('../') ||
            relative == '..' ||
            p.posix.isAbsolute(relative)) {
          throw FormatException('Unsafe attachment identity: ${entry.key}');
        }
        final staged = File(p.joinAll([staging.path, ...relative.split('/')]));
        await staged.parent.create(recursive: true);
        await staged.writeAsBytes(entry.value, flush: true);
        if (!await staged.exists() ||
            await staged.length() != entry.value.length) {
          throw FileSystemException(
              'Attachment staging verification failed', staged.path);
        }
        restoredPaths[relative] =
            p.joinAll([committed.path, ...relative.split('/')]);
      }
      await staging.rename(committed.path);
      filesCommitted = true;

      String? resolveAttachment(String oldPath) {
        if (oldPath.isEmpty) return null;
        final normalized = p.posix.normalize(oldPath.replaceAll('\\', '/'));
        if (restoredPaths.containsKey(normalized))
          return restoredPaths[normalized];
        final matches = restoredPaths.entries
            .where(
                (e) => p.posix.basename(e.key) == p.posix.basename(normalized))
            .toList();
        return matches.length == 1 ? matches.single.value : null;
      }

      final layerList = state['layers'];
      final updatedLayers = <Map<String, dynamic>>[];
      if (layerList is List) {
        for (final raw in layerList.whereType<Map>()) {
          final layer = Map<String, dynamic>.from(raw);
          final oldPath = layer['path']?.toString() ?? '';
          final identity = layer['archiveAttachment']?.toString() ?? '';
          final resolved =
              resolveAttachment(identity.isNotEmpty ? identity : oldPath);
          layer.remove('archiveAttachment');
          if (resolved != null) layer['path'] = resolved;
          final path = layer['path']?.toString() ?? '';
          if (path.isNotEmpty && !await File(path).exists()) {
            _unrestored.putIfAbsent(project, () => []).add(layer);
          } else {
            updatedLayers.add(layer);
          }
        }
      }
      final track = state['track'];
      final attributes = state['attributes'];
      final styles = state['markerStyles'];
      final colors = styles is Map ? styles['colors'] : null;
      final icons = styles is Map ? styles['icons'] : null;
      final writes = <String, Object>{
        'pts_$project': jsonEncode(points),
        'track_$project': jsonEncode(track ?? []),
        'track_name_$project': state['trackName']?.toString() ?? 'Track',
        'track_remarks_$project': state['trackRemarks']?.toString() ?? '',
        'project_name': project,
        'project_attributes_$project':
            jsonEncode(attributes is List ? attributes : <String>[]),
        'imported_layers_$project': jsonEncode(updatedLayers),
        'recorded_features_$project':
            state['recordedFeatures']?.toString() ?? '[]',
      };
      if (state['company'] != null)
        writes['company_name'] = state['company'].toString();
      var photoJson = state['photos']?.toString() ?? '[]';
      try {
        final photoRows = jsonDecode(photoJson);
        if (photoRows is List) {
          for (final row in photoRows.whereType<Map>()) {
            final identity = row['archiveAttachment']?.toString() ?? '';
            final resolvedIdentity = resolveAttachment(identity);
            row.remove('archiveAttachment');
            row.remove('archiveSidecarAttachment');
            for (final key in const ['path', 'file', 'imagePath']) {
              if (resolvedIdentity != null) {
                row[key] = resolvedIdentity;
                break;
              }
              final resolved = resolveAttachment(row[key]?.toString() ?? '');
              if (resolved != null) row[key] = resolved;
            }
          }
          photoJson = jsonEncode(photoRows);
        }
      } catch (_) {
        throw const FormatException('Photo records in archive are invalid');
      }
      writes['photo_records_$project'] = photoJson;
      if (colors is List) writes['mcolors_$project'] = colors.join(',');
      if (icons is List) writes['micons_$project'] = icons.join(',');
      final settings = state['settings'];
      if (settings is Map) {
        for (final entry in settings.entries) {
          final key = entry.key;
          final value = entry.value;
          if (key is! String || !_isProjectSettingKey(key, project)) continue;
          if (value != null) writes[key] = value as Object;
        }
      }
      final calibration = state['calibration'];
      if (calibration is Map) {
        for (final entry in calibration.entries) {
          if (entry.key is String &&
              _isProjectSettingKey(entry.key as String, project) &&
              entry.value is num)
            writes[entry.key as String] = (entry.value as num).toDouble();
        }
      }
      for (final entry in writes.entries) {
        await writePref(prefs, entry.key, entry.value);
      }
      if (!mounted) return;
      AutoTopo.stop();
      setState(() {
        _projectName = project;
        _projectLocked = false; // so archived points are not refused
        _trackRecord = false;
        _lastTrackPointAt = null;
        _stakeIndex = null;
        _cogoStakeTarget = null;
        _companyName = state['company']?.toString() ?? _companyName;
        _trackName = state['trackName']?.toString() ?? _trackName;
        _trackRemarks = state['trackRemarks']?.toString() ?? _trackRemarks;
        _savedPoints.clear();
        _savedNames.clear();
        _savedAlts.clear();
        _savedQualities.clear();
        _savedRemarks.clear();
        _savedAttributes.clear();
        if (points.isNotEmpty) _appendImportedPoints(points);
        _loadTrackFromPrefs(jsonEncode(track ?? []));
        SiteCalibration.loadFrom(prefs, project);
        _projectLocked = prefs.getBool('locked_$project') ?? false;
        _projectAttributeNames
          ..clear()
          ..addAll(attributes is List
              ? attributes.map((v) => '$v')
              : const <String>[]);
        _savedMarkerColors
          ..clear()
          ..addAll(colors is List
              ? colors.whereType<num>().map((v) => v.toInt())
              : const <int>[]);
        _savedMarkerIcons
          ..clear()
          ..addAll(icons is List ? icons.map((v) => '$v') : const <String>[]);
      });
      _syncPowerTimers();
      await _loadProjectLayers(project, ticket);
      _toast(_unrestored[project]?.isNotEmpty == true
          ? 'Archive restored with ${_unrestored[project]!.length} missing layer(s)'
          : 'Complete project archive restored');
    } catch (_) {
      // Restore preferences to the exact pre-restore snapshot.
      await rollbackPrefs(prefs, oldPrefs);
      if (_projectName == previousProject) {
        _layerSaves.owner = previousOwner;
        _recordedOwner = previousRecordedOwner;
        // A load that this restore interrupted has to run again.
        if (previousOwner == null) {
          await _loadProjectLayers(previousProject, _loads.begin());
        }
      }
      if (filesCommitted && await committed.exists())
        await committed.delete(recursive: true);
      rethrow;
    } finally {
      release();
      if (await staging.exists()) await staging.delete(recursive: true);
    }
  }

  Future<void> _applyProjectContent(String content) async {
    try {
      if (content.trimLeft().startsWith('{')) {
        final decoded = jsonDecode(content);
        if (decoded is! Map)
          throw const FormatException('Invalid project JSON');
        // Legacy v1 exports remain importable without changing their meaning.
        final body = projectJsonBody(decoded);
        _appendImportedPoints(body['points'] as List);
        if (_track.isEmpty && body['track'] is List) {
          _loadTrackFromPrefs(jsonEncode(body['track']));
        }
        final fields = body['attributes'];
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
        .map(
            (value) => value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), ''))
        .toList();
    final latIndex = headers.indexWhere(
      (header) => header == 'latitude' || header == 'lat',
    );
    final lonIndex = headers.indexWhere(
      (header) => header == 'longitude' || header == 'lon' || header == 'long',
    );
    final northIndex = headers.indexWhere(
      (header) =>
          header == 'northing45n' || header == 'northing' || header == 'north',
    );
    final eastIndex = headers.indexWhere(
      (header) =>
          header == 'easting45n' || header == 'easting' || header == 'east',
    );
    if ((latIndex < 0 || lonIndex < 0) && (northIndex < 0 || eastIndex < 0)) {
      throw const FormatException(
        'CSV needs Latitude/Longitude or Northing/Easting columns.',
      );
    }
    var accepted = 0;
    var rejected = 0;
    for (final row in rows.skip(1)) {
      final values = _parseCsvRow(row);
      final nameIndex = headers.indexWhere(
        (header) => header == 'name' || header == 'pointid' || header == 'id',
      );
      final remarkIndex = headers.indexWhere(
        (header) =>
            header == 'remarks' ||
            header == 'remark' ||
            header == 'description',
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
          try {
            final converted = SurveyUnits.utmToLatLon(north, east);
            lat = converted[0];
            lon = converted[1];
          } on ArgumentError {
            lat = null;
            lon = null;
          }
        }
      }
      final name =
          nameIndex >= 0 && nameIndex < values.length ? values[nameIndex] : '';
      final remarks = remarkIndex >= 0 && remarkIndex < values.length
          ? values[remarkIndex]
          : '';
      if (lat == null ||
          lon == null ||
          !lat.isFinite ||
          !lon.isFinite ||
          !inBihar(lat, lon)) {
        rejected++;
        continue;
      }
      String cell(bool Function(String) match) {
        final i = headers.indexWhere(match);
        return i >= 0 && i < values.length ? values[i].trim() : '';
      }

      final q = cell((h) => h == 'quality' || h == 'q' || h == 'fixquality');
      _addManualPoint(
        name.isEmpty ? _nextName('P') : name,
        lat,
        lon,
        remarks: remarks,
        alt: double.tryParse(
            cell((h) => h.startsWith('elev') || h.startsWith('alt'))),
        quality: q.isEmpty ? 'MANUAL' : q,
        persist: false,
      );
      accepted++;
    }
    if (accepted == 0) {
      throw FormatException('No valid Bihar points; $rejected rows rejected.');
    }
    if (rejected > 0) {
      unawaited(showDialog<void>(
        context: context,
        builder: (d) => AlertDialog(
          title: const Text('CSV import'),
          content: Text('$accepted points imported, $rejected rows rejected '
              '(invalid or outside Bihar).'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(d), child: const Text('OK'))
          ],
        ),
      ));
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
        alt: double.tryParse('${value['alt']}'),
        quality: value['q']?.toString() ?? 'MANUAL',
        attributes: attributes is Map
            ? attributes.map(
                (key, entry) => MapEntry(key.toString(), entry.toString()),
              )
            : const <String, String>{},
        persist: false,
      );
      imported++;
    }
    if (imported == 0) throw const FormatException('No valid points found.');
  }

  // ---- FIX70 Helpers: LG290P NMEA checksum, Track Sheet, Unified Import, Smart Battery ----
  String _withNmeaChecksum(String body) {
    final raw = body.startsWith('\$') ? body.substring(1) : body;
    var cs = 0;
    for (var i = 0; i < raw.length; i++) {
      cs ^= raw.codeUnitAt(i);
    }
    final hex = cs.toRadixString(16).toUpperCase().padLeft(2, '0');
    return '\$$raw*$hex\r\n';
  }

  void _handleLg290pAckLine(String line) {
    if (!line.startsWith('\$PQTM')) return;
    if (line.startsWith('\$PQTMCFGELETHD,OK')) {
      _lg290pEleAck = true;
    } else if (line.startsWith('\$PQTMCFGMSGRATE,OK')) {
      _lg290pGstAck = true;
    } else if (line.startsWith('\$PQTMCFGELETHD,ERROR') ||
        line.startsWith('\$PQTMCFGMSGRATE,ERROR')) {
      _lg290pAckTimer?.cancel();
      _lg290pAckTimer = null;
      SurveyAI.warn('LG290P Config Error', line, source: 'GNSS');
    }
    if (_lg290pEleAck && _lg290pGstAck && _lg290pAckTimer != null) {
      _lg290pAckTimer?.cancel();
      _lg290pAckTimer = null;
      SurveyAI.info(
        'LG290P Ready',
        '15° mask & \$GPGST output verified',
        source: 'GNSS',
      );
    }
  }

  void _sendLg290pAntiMultipathConfig({UsbPort? usb, BluetoothConnection? bt}) {
    final gen = ++_lg290pConfigGen;
    _lg290pEleAck = false;
    _lg290pGstAck = false;
    _lg290pAckTimer?.cancel();
    final eleCmd = ascii.encode(
      _withNmeaChecksum(
        'PQTMCFGELETHD,W,${GnssThresholds.minElevationDeg.toStringAsFixed(1)}',
      ),
    );
    final gstCmd = ascii.encode(_withNmeaChecksum('PQTMCFGMSGRATE,W,GST,1'));

    void transmit() {
      if (!_lg290pEleAck) {
        try {
          usb?.write(eleCmd).catchError((_) {});
        } catch (_) {}
        try {
          bt?.output.add(eleCmd);
        } catch (_) {}
      }
      if (!_lg290pGstAck) {
        try {
          usb?.write(gstCmd).catchError((_) {});
        } catch (_) {}
        try {
          bt?.output.add(gstCmd);
        } catch (_) {}
      }
    }

    transmit();
    var attempts = 0;
    _lg290pAckTimer =
        Timer.periodic(const Duration(milliseconds: 600), (timer) {
      if (!mounted || gen != _lg290pConfigGen || !_roverConnected) {
        timer.cancel();
        if (identical(_lg290pAckTimer, timer)) _lg290pAckTimer = null;
        return;
      }
      if (_lg290pEleAck && _lg290pGstAck) {
        timer.cancel();
        if (identical(_lg290pAckTimer, timer)) _lg290pAckTimer = null;
        return;
      }
      attempts++;
      if (attempts <= 2) {
        transmit();
      } else {
        timer.cancel();
        if (identical(_lg290pAckTimer, timer)) _lg290pAckTimer = null;
        final missing = <String>[
          if (!_lg290pEleAck) 'ElevMask',
          if (!_lg290pGstAck) '\$GPGST',
        ].join(' & ');
        SurveyAI.warn(
          'LG290P ACK Timeout',
          'No ACK for $missing at $_baudRate baud',
          source: 'GNSS',
        );
      }
    });
  }

  void _touchUserActivity() {
    _lastUserActivityAt = DateTime.now();
    if (_batteryStage != 0) {
      _batteryStage = 0;
      final nextLow = _batteryLevel < 15;
      if (nextLow != _lowPowerMode && mounted) {
        setState(() => _lowPowerMode = nextLow);
      } else {
        _lowPowerMode = nextLow;
      }
    }
  }

  void _startSmartBatteryOptimizer() {
    _batteryIdleTimer?.cancel();
    _batteryIdleTimer = null;
    if (!_hasActiveConnection) {
      _batteryStage = 0;
      final nextLow = _batteryLevel < 15;
      if (nextLow != _lowPowerMode && mounted) {
        setState(() => _lowPowerMode = nextLow);
      }
      return;
    }
    _batteryIdleTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted) return;
      final idle = DateTime.now().difference(_lastUserActivityAt);
      final nextStage = idle >= const Duration(minutes: 10)
          ? 2
          : (idle >= const Duration(minutes: 3) ? 1 : 0);
      if (nextStage != _batteryStage) {
        _batteryStage = nextStage;
        final nextLow = nextStage > 0 || _batteryLevel < 15;
        if (nextLow != _lowPowerMode && mounted) {
          setState(() => _lowPowerMode = nextLow);
        } else {
          _lowPowerMode = nextLow;
        }
        if (nextStage == 1) {
          SurveyAI.info(
              'Battery Optimizer', 'Idle 3m — low-power throttle enabled',
              source: 'Power');
        } else if (nextStage == 2) {
          SurveyAI.info(
              'Battery Optimizer', 'Deep sleep 10m — minimal power draw',
              source: 'Power');
        }
      }
    });
  }

  Future<void> _showTrackDrawerSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF121926),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SwitchListTile(
                  secondary: const Icon(Icons.timeline_outlined,
                      color: Colors.greenAccent),
                  title: const Text('Track Recording',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text('${_track.length} track points'),
                  value: _trackRecord,
                  onChanged: (v) {
                    setState(() => _trackRecord = v);
                    setS(() {});
                    _saveSettings();
                    _syncPowerTimers();
                    SurveyAI.info(
                      'Track',
                      v ? 'Track recording started' : 'Track recording stopped',
                      source: 'Record',
                    );
                  },
                ),
                ListTile(
                  leading:
                      const Icon(Icons.tune_outlined, color: Colors.cyanAccent),
                  title: const Text('Track Settings'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _showTrackDialog();
                  },
                ),
                ListTile(
                  leading:
                      const Icon(Icons.delete_sweep, color: Colors.redAccent),
                  title: const Text('Clear Track'),
                  enabled: _track.isNotEmpty && !_projectLocked,
                  onTap: () {
                    Navigator.pop(ctx);
                    if (_projectLocked) {
                      _showProjectLockedAlert();
                      return;
                    }
                    setState(() {
                      _track.clear();
                      _trackAlts.clear();
                    });
                    unawaited(_savePointsToPrefs());
                    SurveyAI.info('Track', 'Track cleared', source: 'Record');
                  },
                ),
              ],
            ),
          ),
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
    ctrl.dispose();
    if (name == null || name.isEmpty || i >= _savedNames.length) return;
    final unique = _uniqueName(name, skip: i);
    if (unique != name) {
      _toast('"$name" पहले से है, "$unique" नाम रखा', seconds: 3);
    }
    setState(() => _savedNames[i] = unique);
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
                          final utm = SurveyUnits.latLonToUtm(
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
                                  icon: Icon(
                                    _markerIconFor(i),
                                    color: _markerColorFor(i),
                                  ),
                                  tooltip: 'Stakeout',
                                  onPressed: () {
                                    Navigator.pop(ctx);
                                    _startStakeout(i);
                                  },
                                ),
                                IconButton(
                                  icon: const Icon(
                                    Icons.palette_outlined,
                                    color: Colors.cyanAccent,
                                    size: 20,
                                  ),
                                  tooltip: 'Marker Color & Icon',
                                  onPressed: () async {
                                    await _pickMarkerStyle(ctx, i);
                                    setModal(() {});
                                  },
                                ),
                                if (!pickForStakeout && !_projectLocked)
                                  IconButton(
                                    icon: const Icon(
                                      Icons.delete_outlined,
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
      SurveyToast.show(
        ScaffoldMessenger.maybeOf(context),
        'Min. 2 points required for COGO',
        severity: DiagnosticSeverity.warning,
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
          title: const Text('Right Angle Offset (4th Corner)'),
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

                final a = SurveyUnits.latLonToUtm(pA.latitude, pA.longitude);
                final b = SurveyUnits.latLonToUtm(pB.latitude, pB.longitude);
                final gridDistM =
                    SurveySettings.groundToGridMeters(pB.latitude, b[1], distM);
                final dN = b[0] - a[0], dE = b[1] - a[1];
                final len = sqrt(dE * dE + dN * dN);
                if (len <= 0.001) {
                  _toast('Base points are too close');
                  return;
                }
                final k = (turnRight ? 1.0 : -1.0) * gridDistM / len;
                final ll =
                    SurveyUnits.utmToLatLon(b[0] - dE * k, b[1] + dN * k);
                final newLat = ll[0], newLon = ll[1];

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
    ).then((_) => sideDistCtrl.dispose());
  }

  void _openImportSheet() {
    if (_projectLocked) {
      _showProjectLockedAlert();
      return;
    }
    final mapState = _mapKey.currentState;
    if (mapState != null) {
      setState(() => _tabIndex = 2);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _mapKey.currentState?.openImportMenu();
      });
      return;
    }
    showImportSheet(
      context,
      _layers,
      onLoaded: () => setState(() => _tabIndex = 2),
    );
  }

  Future<void> _selectBluetoothDevice() async {
    if (!await _ensureBtPermission()) return;
    final bonded = await () async {
      try {
        return await _bluetooth.bondedDevices ?? [];
      } catch (_) {
        _toast(
            'Bluetooth बंद है या उपलब्ध नहीं। Bluetooth चालू करके दोबारा कोशिश करें।');
        return null;
      }
    }();
    if (bonded == null || !mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: bonded.isEmpty
            ? const Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'कोई paired device नहीं मिला। Bluetooth चालू करें और receiver को Android Bluetooth में pair करें।',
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
                              fontSize: 12,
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
    final fix = _fix; // position and quality at button press
    final latitude = fix.lat;
    final longitude = fix.lon;
    if (latitude == null || longitude == null || !_positionIsCurrent) {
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
        exifTagged = await _cameraChannel.invokeMethod<bool>('tagExif', {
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
        'altitude': fix.alt,
        'horizontalAccuracyM': fix.hAcc,
        'verticalAccuracyM': fix.vAcc,
        'quality': _qualityText(fix.fixQuality),
        'capturedAt': DateTime.now().toIso8601String(),
        'coordinateSystem': 'WGS84 / UTM Zone ${SurveySettings.zoneLabel}',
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
        'name':
            '$name (${latitude.toStringAsFixed(7)}, ${longitude.toStringAsFixed(7)})',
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

  // FIX66: every project owns its imported map / CAD layers (DXF, KML, KMZ,
  // PDF, GeoJSON, MBTiles, images) next to its recorded points.
  final Map<String, List<String>> _projectMapNames = {};
  Timer? _projectLayersSaveTimer;

  String _safeProjectDir(String name) =>
      name.replaceAll(RegExp(r'[^A-Za-z0-9_\-]'), '_');

  Future<Directory> _projectMapsDir(String project) async {
    final docs = await getApplicationDocumentsDirectory();
    return Directory(
      p.join(docs.path, 'project_maps', _safeProjectDir(project)),
    );
  }

  String _projectSubtitle(String key, int pts, bool active) {
    final maps = _projectMapNames[key] ?? const <String>[];
    final b = StringBuffer(
      '$pts points \u00B7 ${maps.length} map${maps.length == 1 ? '' : 's'}',
    );
    if (active) b.write('  |  Active');
    if (maps.isNotEmpty) {
      b.write('\n');
      b.write(maps.take(3).join(', '));
      if (maps.length > 3) b.write(' +${maps.length - 3}');
    }
    return b.toString();
  }

  void _scheduleProjectLayersSave() {
    _projectLayersSaveTimer?.cancel();
    final project = _projectName;
    _projectLayersSaveTimer = Timer(const Duration(milliseconds: 600), () {
      // The failure is already shown to the user by the write itself.
      unawaited(_saveProjectImportedLayers(project).catchError((Object _) {}));
    });
  }

  Future<void> _saveProjectImportedLayers([String? project]) {
    final name = project ?? _projectName;
    return _layerSaves.save(
      project: name,
      activeProject: _projectName,
      capture: () => (
        layers: _layers.layers.toList(),
        unrestored: [...?_unrestored[name]],
      ),
      write: (snapshot) async {
        try {
          final dir = await _projectMapsDir(name);
          final list = <Map<String, dynamic>>[];
          for (final layer in snapshot.layers) {
            if (layer.sourcePath.isEmpty) continue;
            if (!p.isWithin(dir.path, layer.sourcePath)) {
              final src = File(layer.sourcePath);
              if (await src.exists()) {
                layer.sourcePath =
                    await storeByContent(layer.sourcePath, dir.path);
              }
            }
            final record = mapLayerToProjectJson(layer);
            if (record != null) list.add(record);
          }
          for (final item in snapshot.unrestored) {
            if (!list.any((record) => record['path'] == item['path'])) {
              list.add(Map<String, dynamic>.from(item));
            }
          }
          final prefs = await SharedPreferences.getInstance();
          if (!await prefs.setString(
              'imported_layers_$name', jsonEncode(list))) {
            throw StateError('Storage write failed');
          }
        } catch (error) {
          if (mounted) _toast('Project layer save failed: $error');
          rethrow;
        }
      },
    );
  }

  Future<void> _restoreProjectImportedLayers(
    String projectName,
    bool Function() isCurrent,
  ) async {
    var missing = 0;
    var loaded = 0;
    var complete = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!isCurrent()) return;
      final raw = prefs.getString('imported_layers_$projectName');
      final failed = _unrestored[projectName] = <Map<String, dynamic>>[];
      if (raw == null || raw.isEmpty) {
        _layerSaves.owner = projectName;
        return;
      }
      final Object? decoded;
      try {
        decoded = jsonDecode(raw);
        if (decoded is! List) throw const FormatException('Not a list');
      } on Object {
        await _backupRaw('layers', projectName, raw);
        if (!isCurrent()) return;
        _layerSaves.owner = projectName;
        return;
      }
      complete = await loadWhileCurrent<Map<dynamic, dynamic>, MapLayer>(
        items: decoded.whereType<Map<dynamic, dynamic>>(),
        isCurrent: isCurrent,
        load: (item) => mapLayerFromProjectJson(
          context,
          _layers,
          Map<String, dynamic>.from(item),
        ),
        add: (layer) {
          _layers.add(layer, zoom: false);
          loaded++;
        },
        fail: (item) {
          failed.add(Map<String, dynamic>.from(item));
          missing++;
        },
        discard: (layer) => layer.tiles?.close(),
      );
    } catch (error) {
      if (mounted) {
        _toast(
            'Maps not loaded; reopen the project before editing them: $error');
      }
    }
    if (!isCurrent()) return;
    if (complete) {
      _layerSaves.owner = projectName;
      // Persist any change the user made while maps were still loading.
      _scheduleProjectLayersSave();
    }
    if (loaded > 0 || missing > 0) {
      _toast(
        missing > 0
            ? 'Project maps: $loaded loaded, $missing missing'
            : 'Project maps loaded: $loaded',
        seconds: 2,
      );
    }
  }

  Future<void> _restorePhotoLayers(
    String projectName,
    bool Function() isCurrent,
  ) async {
    final oldPhotoLayers = _layers.layers
        .where(
          (layer) =>
              layer.kind == LayerKind.image && layer.name.startsWith('Photo_'),
        )
        .toList();
    for (final layer in oldPhotoLayers) {
      _layers.remove(layer);
    }

    final prefs = await SharedPreferences.getInstance();
    if (!isCurrent()) return;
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
        if (!isCurrent()) return;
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
    // Never write while another project's features may be in memory.
    final project = _projectName;
    if (project != _recordedOwner) return;
    final features = <Map<String, dynamic>>[];
    for (final layer
        in _layers.layers.where((item) => item.isRecordedFeature)) {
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
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'recorded_features_$project',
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

  Future<void> _restoreRecordedGeometryLayers(
    String projectName,
    bool Function() isCurrent,
  ) async {
    for (final layer
        in _layers.layers.where((item) => item.isRecordedFeature).toList()) {
      _layers.remove(layer);
    }
    final prefs = await SharedPreferences.getInstance();
    if (!isCurrent()) return;
    final raw = prefs.getString('recorded_features_$projectName');
    if (raw == null || raw.isEmpty) return;
    var damaged = false;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        throw const FormatException('Recorded features are not a list.');
      }
      for (final item in decoded) {
        try {
          if (item is! Map) throw const FormatException('Bad feature');
          final rawPoints = item['points'];
          if (rawPoints is! List) throw const FormatException('Bad points');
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
              damaged = true;
              continue;
            }
            points.add(LatLng(latitude, longitude));
          }
          final type = item['type']?.toString();
          if ((type == 'polygon' && points.length < 3) ||
              (type == 'line' && points.length < 2)) {
            damaged = true;
            continue;
          }
          if (type != 'polygon' && type != 'line') {
            damaged = true;
            continue;
          }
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
        } on Object {
          damaged = true;
        }
      }
    } on Object catch (error) {
      damaged = true;
      _toast('Saved feature data is invalid: $error');
    }
    if (damaged) await _backupRaw('rec', projectName, raw);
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
            width: double.infinity,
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
                          ? value / SurveySettings.sqFtPerSqM
                          : unit == 'Decimal'
                              ? value *
                                  SurveySettings.sqFtPerDecimal /
                                  SurveySettings.sqFtPerSqM
                              : value,
                    ),
                    textAlign: TextAlign.center,
                  ),
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    'Bihar standard',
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
    if (_projectLocked) {
      _showProjectLockedAlert();
      return;
    }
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
            width: double.infinity,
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
                  final a =
                      SurveyUnits.latLonToUtm(start.latitude, start.longitude);
                  final b =
                      SurveyUnits.latLonToUtm(end.latitude, end.longitude);
                  final dN = b[0] - a[0], dE = b[1] - a[1];
                  final inverseDistance = sqrt(dE * dE + dN * dN);
                  final bearing = (atan2(dE, dN) * 180 / pi + 360) % 360;
                  _toast(
                    'Inverse: ${inverseDistance.toStringAsFixed(3)} m '
                    '(${(inverseDistance * 3.280839895).toStringAsFixed(2)} ft), '
                    'bearing ${bearing.toStringAsFixed(3)}°',
                    seconds: 6,
                  );
                  return;
                }
                final end = mode == 'Positive' ? start : _savedPoints[pointB];
                final startUtm = SurveyUnits.latLonToUtm(
                  start.latitude,
                  start.longitude,
                );
                final endUtm = SurveyUnits.latLonToUtm(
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
                  final gDist = SurveySettings.groundToGridMeters(
                      start.latitude, startUtm[1], distance);
                  targetEasting = startUtm[1] + gDist * sin(bearing);
                  targetNorthing = startUtm[0] + gDist * cos(bearing);
                } else if (mode == 'Intersection 2 Dist') {
                  final distanceB = double.tryParse(distBCtrl.text.trim());
                  if (input <= 0 ||
                      distanceB == null ||
                      !distanceB.isFinite ||
                      distanceB <= 0) {
                    _toast('Enter positive distances');
                    return;
                  }
                  final gA = SurveySettings.groundToGridMeters(
                      start.latitude, startUtm[1], input);
                  final gB = SurveySettings.groundToGridMeters(
                      start.latitude, startUtm[1], distanceB);
                  final along =
                      (gA * gA - gB * gB + length * length) / (2 * length);
                  final heightSquared = gA * gA - along * along;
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
                  final side = turnRight ? 1.0 : -1.0;
                  final gOff = SurveySettings.groundToGridMeters(
                      start.latitude, startUtm[1], input);
                  targetEasting += side * gOff * dy / length;
                  targetNorthing -= side * gOff * dx / length;
                } else {
                  if (input < 0 || input > 1) {
                    _toast('Division ratio must be between 0 and 1');
                    return;
                  }
                  targetEasting = startUtm[1] + dx * input;
                  targetNorthing = startUtm[0] + dy * input;
                }
                final latLon = (() {
                  try {
                    return SurveyUnits.utmToLatLon(
                        targetNorthing, targetEasting);
                  } catch (_) {
                    return [double.nan, double.nan];
                  }
                })();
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
            width: double.infinity,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  value: mode,
                  items: [
                    DropdownMenuItem(
                      value: 'Lat/Lon → UTM 45N',
                      child: const Text('Lat/Lon → Easting/Northing'),
                    ),
                    DropdownMenuItem(
                      value: 'UTM 45N → Lat/Lon',
                      child: const Text('Easting/Northing → Lat/Lon'),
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
                  final utm = (() {
                    try {
                      return SurveyUnits.latLonToUtm(a, b);
                    } catch (_) {
                      return [double.nan, double.nan];
                    }
                  })();
                  update(() {
                    output = 'Northing: ${utm[0].toStringAsFixed(3)} m\n'
                        'Easting: ${utm[1].toStringAsFixed(3)} m';
                  });
                } else {
                  final latLon = (() {
                    try {
                      return SurveyUnits.utmToLatLon(a, b);
                    } catch (_) {
                      return [double.nan, double.nan];
                    }
                  })();
                  if (!latLon[0].isFinite ||
                      !latLon[1].isFinite ||
                      latLon[0].abs() > 90 ||
                      latLon[1].abs() > 180) {
                    _toast('Easting/Northing values are out of range');
                    return;
                  }
                  update(() {
                    output = 'Latitude: ${latLon[0].toStringAsFixed(8)}\n'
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

  @override
  void dispose() {
    _ttsDisposed = true;
    _ttsQueue.clear();
    unawaited(_tts.stop());
    FileIntent.stop();
    AutoTopo.state.removeListener(_onAutoTopoState);
    AutoTopo.stop();
    unawaited(_flushPoints());
    _lifecycle?.dispose();
    _uiTimer?.cancel();
    _signalBannerTimer?.cancel();
    _signalBanner.dispose();
    unawaited(_tts.stop());
    _ntripGen++;
    _ntripWanted = false;
    _ntripConnected = false;
    _btWanted = false;
    _phoneGpsWanted = false;
    _usingInternalGps = false;
    _trackRecord = false;
    _roverConnected = false;
    _bgServiceOn = false;
    unawaited(_bgChannel.invokeMethod<bool>('stop').catchError((_) => false));
    _ntripRetry?.cancel();
    _layers.removeListener(_onLayersChanged);
    _layers.dispose();
    _ntripHeaderTimeout?.cancel();
    _ntripFirstRtcmTimeout?.cancel();
    _btReconnectTimer?.cancel();
    _lg290pAckTimer?.cancel();
    _backupTimer?.cancel();
    _saveTimer?.cancel();
    _watchdogTimer?.cancel();
    _batteryIdleTimer?.cancel();
    _usbDeviceSub?.cancel();
    _phoneGpsSub?.cancel();
    _phoneGnssStatusSub?.cancel();
    _usbSub?.cancel();
    try {
      unawaited(_usbPort?.close());
    } catch (_) {}
    _btSub?.cancel();
    try {
      _btConn?.dispose();
    } catch (_) {}
    _ntripSocket?.destroy();
    _ntripHeader.clear();
    _rtcmBaseStationParser.clear();
    _ntripDataWatchdog.clear();
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _mountCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    _instrumentHeightCtrl.dispose();
    _fixNotifier.dispose();
    _roverNotifier.dispose();
    _rawRoverNotifier.dispose();
    _roverPose.dispose();
    _satNotifier.dispose();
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
            width: double.infinity,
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
                      value: const [
                        9600,
                        19200,
                        38400,
                        57600,
                        115200,
                        230400,
                        460800,
                        921600,
                      ].contains(_baudRate)
                          ? _baudRate
                          : 460800,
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
                        onPressed: () async {
                          await _selectBluetoothDevice();
                          if (ctx.mounted) updateDialog(() {});
                        },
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
                    onChanged: (v) {
                      Future.delayed(const Duration(milliseconds: 600), () {
                        if (mounted && _instrumentHeightCtrl.text == v) {
                          final t = v.trim();
                          if (t.isNotEmpty &&
                              (double.tryParse(t) == null ||
                                  double.parse(t) < 0 ||
                                  double.parse(t) > 20)) {
                            _toast('Invalid pole height — use dot (e.g. 1.80)');
                            return;
                          }
                          _saveSettings();
                        }
                      });
                    },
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
                    'Status: ${_roverConnected ? 'Connected' : _usingInternalGps ? 'Phone GPS (manual)' : 'Disconnected'}',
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
            OutlinedButton(
              onPressed: () async {
                await _togglePhoneGps();
                if (ctx.mounted) updateDialog(() {});
              },
              child: Text(
                _usingInternalGps || _phoneGpsSub != null
                    ? 'Stop Phone GPS'
                    : 'Phone GPS',
              ),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close'),
            ),
            FilledButton(
              onPressed: () async {
                await _toggleRoverConnection();
                if (ctx.mounted) updateDialog(() {});
              },
              child: Text(
                _roverConnected
                    ? 'Disconnect'
                    : (_btConnecting || (_btReconnectTimer?.isActive ?? false))
                        ? 'Cancel'
                        : 'Connect',
              ),
            ),
          ],
        ),
      ),
    );
  }

  bool _validPort(String text) {
    final n = int.tryParse(text.trim());
    return n != null && n >= 1 && n <= 65535;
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
    final watched = Listenable.merge([name, host, port, mount]);
    String? errorFor(TextEditingController field) {
      if (identical(field, port)) {
        return _validPort(port.text) ? null : 'Port 1 से 65535 के बीच डालें';
      }
      if (field.text.trim().isNotEmpty) return null;
      if (identical(field, name)) return 'Profile name खाली नहीं हो सकता';
      if (identical(field, host)) return 'Host / IP खाली नहीं हो सकता';
      if (identical(field, mount)) return 'Mountpoint खाली नहीं हो सकता';
      return null;
    }

    final save = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(index == null
            ? 'New Base Station Profile'
            : 'Edit Base Station Profile'),
        content: SizedBox(
          width: double.infinity,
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
                  ListenableBuilder(
                    listenable: watched,
                    builder: (_, __) => TextField(
                      controller: entry.$1,
                      obscureText: entry.$2 == 'Password',
                      keyboardType: entry.$2 == 'Port'
                          ? TextInputType.number
                          : TextInputType.text,
                      decoration: InputDecoration(
                        labelText: entry.$2,
                        isDense: true,
                        errorText: errorFor(entry.$1),
                      ),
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
          ListenableBuilder(
            listenable: watched,
            builder: (_, __) => FilledButton(
              onPressed:
                  [name, host, port, mount].every((c) => errorFor(c) == null)
                      ? () => Navigator.pop(ctx, true)
                      : null,
              child: const Text('Save'),
            ),
          ),
        ],
      ),
    );
    if (save == true) {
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
                        ? Colors.cyanAccent
                        : Colors.redAccent,
              ),
              const SizedBox(width: 8),
              const Expanded(child: Text('Base Station Client')),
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
            width: double.infinity,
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
                        selected:
                            _selectedCorsProfile == _corsProfiles[i]['name'],
                        title: Text(_corsProfiles[i]['name'] ?? 'BASE'),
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
                              icon: const Icon(Icons.edit_outlined, size: 18),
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
                          : Colors.cyanAccent,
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
    return switch (_rtkStatus) {
      RtkStatus.fixed => 'RTK FIX',
      RtkStatus.float || RtkStatus.dgps => 'RTK FLOAT',
      RtkStatus.single => 'SINGLE',
      RtkStatus.none => 'NO FIX',
    };
  }

  String _fixLabel(int quality) {
    if (_usingInternalGps) return quality > 0 ? 'PHONE GPS' : 'NO FIX';
    return switch (_rtkStatus) {
      RtkStatus.fixed => 'FIXED',
      RtkStatus.float => 'FLOAT',
      RtkStatus.dgps => 'DGPS',
      RtkStatus.single => 'SINGLE',
      RtkStatus.none => 'NO FIX',
    };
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

  Future<void> _showSatelliteTable(List<_SatelliteSignal> satellites) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Satellite Table'),
        content: ConstrainedBox(
          constraints: BoxConstraints(
              maxWidth: 520, maxHeight: MediaQuery.of(ctx).size.height * 0.65),
          child: SingleChildScrollView(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                columns: const [
                  DataColumn(label: Text('Satellite')),
                  DataColumn(label: Text('Elevation')),
                  DataColumn(label: Text('Azimuth')),
                  DataColumn(label: Text('SNR')),
                  DataColumn(label: Text('Use')),
                ],
                rows: [
                  for (final sat in satellites)
                    DataRow(cells: [
                      DataCell(Text(sat.displayId,
                          style: const TextStyle(fontSize: 15))),
                      DataCell(Text('${sat.elevation.toStringAsFixed(0)}°',
                          style: const TextStyle(fontSize: 15))),
                      DataCell(Text('${sat.azimuth.toStringAsFixed(0)}°',
                          style: const TextStyle(fontSize: 15))),
                      DataCell(Text(sat.snr.toStringAsFixed(1),
                          style: const TextStyle(fontSize: 15))),
                      DataCell(Text(sat.usedInFix ? 'USED' : '—',
                          style: const TextStyle(fontSize: 15))),
                    ]),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Close'))
        ],
      ),
    );
  }

  Future<void> _showSkyplotDialog() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          _skyplotDialogSetState = setDialogState;
          final lat = _fix.lat;
          final lon = _fix.lon;
          final satellites = _currentSkyplotSatellites;
          final usedCount =
              satellites.where((satellite) => satellite.usedInFix).length;
          final utm = lat == null || lon == null
              ? null
              : SurveyUnits.latLonToUtm(lat, lon);
          final age = _currentDiffAgeSeconds;
          return AlertDialog(
            insetPadding:
                const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
            title: const Text('Skyplot', style: TextStyle(fontSize: 18)),
            content: SizedBox(
              width: double.infinity,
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
                      'Easting / Northing',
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
                      'H ${_fmtFixAcc(_fix, _fix.hAcc)} · '
                          'V ${_fmtFixAcc(_fix, _fix.vAcc)}',
                    ),
                    _statusLine(
                      'Age of Differential',
                      age == null ? '—' : '${age.toStringAsFixed(1)} s',
                    ),
                    _statusLine(
                      'Base Station Distance',
                      _corsBaseDistanceKm == null
                          ? '—'
                          : SurveySettings.formatSmartDistance(
                              _corsBaseDistanceKm! * 1000),
                    ),
                    const SizedBox(height: 8),
                    Tooltip(
                      message: 'Tap to open Satellite Table',
                      child: InkWell(
                        onTap: () => _showSatelliteTable(satellites),
                        borderRadius: BorderRadius.circular(112),
                        child: SizedBox(
                          width: 224,
                          height: 224,
                          child:
                              CustomPaint(painter: _SkyplotPainter(satellites)),
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      '● GPS  ▲ GLO  ■ GAL  ◆ BDS  ✱ SBAS  ·  Filled = Used',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, color: Colors.white70),
                    ),
                    const SizedBox(height: 2),
                    const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.square, size: 9, color: Colors.greenAccent),
                        SizedBox(width: 3),
                        Text('≥35',
                            style:
                                TextStyle(fontSize: 12, color: Colors.white70)),
                        SizedBox(width: 8),
                        Icon(Icons.square, size: 9, color: Colors.pinkAccent),
                        SizedBox(width: 3),
                        Text('25–34',
                            style:
                                TextStyle(fontSize: 12, color: Colors.white70)),
                        SizedBox(width: 8),
                        Icon(Icons.square,
                            size: 9, color: Colors.lightBlueAccent),
                        SizedBox(width: 3),
                        Text('<25 dB-Hz',
                            style:
                                TextStyle(fontSize: 12, color: Colors.white70)),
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
                      style:
                          const TextStyle(fontSize: 12, color: Colors.white54),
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
    // FIX66: live dialog -- every field is recomputed once per second
    Timer? ticker;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) {
          ticker ??= Timer.periodic(const Duration(seconds: 1), (_) {
            if (ctx.mounted) setDialog(() {});
          });
          final lat = _fix.lat;
          final lon = _fix.lon;
          final utm = lat == null || lon == null
              ? null
              : SurveyUnits.latLonToUtm(lat, lon);
          final ellipsoidHeight =
              _fix.alt == null || _fix.geoidSeparation == null
                  ? null
                  : _fix.alt! + _fix.geoidSeparation!;
          final dateText = _fix.date.isEmpty
              ? DateTime.now().toLocal().toString().split('.').first
              : _fix.date;
          final age = _currentDiffAgeSeconds;
          final sats = _satelliteCounts;
          return AlertDialog(
            title: const Text('GNSS Status'),
            content: SizedBox(
              width: double.infinity,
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
                    _statusLine('Date / Time', '$dateText / ${_fix.utcTime}'),
                    _statusLine(
                      'Lat / Lon',
                      '${_formatLocation(lat)}, ${_formatLocation(lon)}',
                    ),
                    _statusLine(
                      'Easting / Northing',
                      utm == null
                          ? '\u2014'
                          : 'X ${utm[1].toStringAsFixed(3)} \u00B7 Y ${utm[0].toStringAsFixed(3)} m',
                    ),
                    _statusLine(
                      'Ellipsoidal / MSL Height',
                      '${_formatLocation(ellipsoidHeight, decimals: 3)} / ${_formatLocation(_fix.alt, decimals: 3)} m',
                    ),
                    _statusLine(
                      'Speed / Bearing',
                      '${_formatLocation(_fix.speedMetersPerSecond, decimals: 2)} m/s / ${_formatLocation(_fix.bearingDegrees, decimals: 1)}\u00B0',
                    ),
                    _statusLine(
                      'Satellites in view / in use',
                      '${sats.inView} / ${sats.used}',
                    ),
                    _statusLine(
                      'PDOP / HDOP / VDOP',
                      '${_fix.pdop.toStringAsFixed(2)} / ${_fix.hdop.toStringAsFixed(2)} / ${_fix.vdop.toStringAsFixed(2)}',
                    ),
                    _statusLine(
                      'Accuracy H / V',
                      '${_fmtFixAcc(_fix, _fix.hAcc)} / ${_fmtFixAcc(_fix, _fix.vAcc)}',
                    ),
                    _statusLine(
                      'Age of Differential',
                      age == null
                          ? 'Unavailable'
                          : '${age.toStringAsFixed(1)} s',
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
    ticker?.cancel();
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
            width: double.infinity,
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
                      if (value != null)
                        updateDialog(() => featureType = value);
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
                    'Easting / Northing',
                    _fix.lat == null || _fix.lon == null
                        ? '—'
                        : SurveyUnits.latLonToUtm(
                            _fix.lat!,
                            _fix.lon!,
                          )
                            .reversed
                            .map((v) => v.toStringAsFixed(3))
                            .join(', '),
                  ),
                  _statusLine('Accuracy', _fmtFixAcc(_fix, _fix.hAcc)),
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
                        epochsOverride: averageSeconds,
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
            width: double.infinity,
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
                  DropdownButtonFormField<int>(
                    value: const [
                      0xFF69F0AE,
                      0xFF18FFFF,
                      0xFFFFFFFF,
                      0xFFFF4081
                    ].contains(_trackColor.value)
                        ? _trackColor.value
                        : 0xFF69F0AE,
                    decoration: const InputDecoration(
                      labelText: 'Color',
                      isDense: true,
                    ),
                    items: const [
                      DropdownMenuItem(value: 0xFF69F0AE, child: Text('Green')),
                      DropdownMenuItem(value: 0xFF18FFFF, child: Text('Cyan')),
                      DropdownMenuItem(value: 0xFFFFFFFF, child: Text('White')),
                      DropdownMenuItem(value: 0xFFFF4081, child: Text('Pink')),
                    ],
                    onChanged: (value) {
                      if (value == null) return;
                      setState(() {
                        _trackColor = Color(value);
                        _layers.trackColor = _trackColor;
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
                _syncPowerTimers();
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

  Future<void> _showProjectAttributes() async {
    final controller = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: const Text('Project Attributes'),
          content: SizedBox(
            width: double.infinity,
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

  Future<List<AiScanPlace>> _aiScanView() async {
    final key = SurveySettings.aiApiKey.trim();
    if (!SurveySettings.aiCloudEnabled || key.isEmpty) {
      _toast('पहले Settings में Cloud AI चालू करें और API key डालें');
      return const [];
    }
    final prefs = await SharedPreferences.getInstance();
    final consentKey = aiConsentKey(_projectName, key);
    if (!(prefs.getBool(consentKey) ?? false)) {
      if (!mounted) return const [];
      final ok = await _confirm('Cloud AI privacy',
          'For this project, the current map view (imagery, plot numbers, points and your position marker) will be sent to your AI provider. Continue?');
      if (!ok) return const [];
      await prefs.setBool(consentKey, true);
    }
    if (!mounted) return const [];
    if (_tabIndex != 2) {
      setState(() => _tabIndex = 2);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    final view = await _mapKey.currentState?.captureForAiScan();
    if (view == null) {
      _toast('Map screenshot नहीं मिला');
      return const [];
    }
    final result = await scanKhesraView(view.png);
    final text = result.text;
    if (text == null) {
      _toast(result.errorReason ?? 'AI Scan failed');
      return const [];
    }
    final places = [
      for (final h in parseAiScan(text))
        AiScanPlace(h.raw, h.digits, view.locate(h.x, h.y))
    ];
    _toast('AI Vision: ${places.length} नंबर मिले (≈ संभावित)');
    return places;
  }

  Future<void> _showSearchDialog() async {
    final query = TextEditingController();
    final fix = _roverNotifier.value;
    final fixLat = fix.lat;
    final fixLon = fix.lon;
    final gps = (fixLat != null &&
            fixLon != null &&
            fixLat.isFinite &&
            fixLon.isFinite &&
            (fixLat != 0 || fixLon != 0))
        ? LatLng(fixLat, fixLon)
        : (_savedPoints.isNotEmpty ? _savedPoints.last : null);

    // Never re-read a large map on the UI thread: show the last index, if any,
    // while the fresh one is built.
    final fastInitial = KhesraSearchEngine.liveMapDictionary;
    final indexFuture = KhesraSearchEngine.indexAllKhesrasAsync(_layers.layers,
        currentGps: gps);

    var allKhesras = List<KhesraMatch>.from(fastInitial);
    var indexing = fastInitial.isEmpty;
    var dialogOpen = true;
    var listenerAttached = false;
    final mauzaMap = <int, String>{};
    int? selectedMauza;
    var matches = <KhesraMatch>[];
    var aiPlaces = <AiScanPlace>[];
    var scanning = false;
    List<AiScanPlace> shownAi() {
      final q = asciiDigits(query.text);
      return aiPlaces.where((p) => p.digits.contains(q)).take(30).toList();
    }

    void jumpToAi(BuildContext ctx, AiScanPlace place) {
      Navigator.pop(ctx);
      if (!mounted) return;
      setState(() => _tabIndex = 2);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _mapKey.currentState?.focusCoordinate(place.at);
      });
      _toast('≈ AI Vision: खेसरा ${place.raw} के आसपास');
    }

    void refreshMatches(String text) {
      matches = KhesraSearchEngine.searchKhesra(
        allKhesras,
        text,
        mauzaFilter: selectedMauza,
      );
    }

    void applyLoaded(List<KhesraMatch> loaded, {bool done = true}) {
      // Mauza ids can change between the fast and the verified index, so
      // keep the selected filter on the same place on the ground.
      LatLng? anchor;
      for (final k in allKhesras) {
        if (k.mauzaIndex == selectedMauza) {
          anchor = k.latLng;
          break;
        }
      }
      selectedMauza = null;
      if (anchor != null) {
        var best = double.infinity;
        for (final k in loaded) {
          final d = const Distance().distance(anchor, k.latLng);
          if (d < best) {
            best = d;
            selectedMauza = k.mauzaIndex;
          }
        }
      }
      allKhesras = loaded;
      if (done) indexing = false;
      mauzaMap.clear();
      for (final k in loaded) {
        mauzaMap[k.mauzaIndex] = k.mauzaLabel;
      }
      refreshMatches(query.text);
    }

    if (fastInitial.isEmpty == false) {
      applyLoaded(fastInitial, done: false);
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) {
          if (!listenerAttached) {
            listenerAttached = true;
            indexFuture.then((loaded) {
              if (!dialogOpen || !ctx.mounted) return;
              update(() => applyLoaded(loaded));
            }).catchError((_) {
              if (!dialogOpen || !ctx.mounted) return;
              update(() => indexing = false);
            });
          }

          Future<void> handleSubmit({required bool jumpOnMulti}) async {
            if (indexing) {
              try {
                final loaded = await indexFuture;
                if (!dialogOpen || !ctx.mounted) return;
                update(() => applyLoaded(loaded));
              } catch (_) {
                if (!dialogOpen || !ctx.mounted) return;
                update(() => indexing = false);
              }
            }
            if (!dialogOpen || !ctx.mounted) return;
            if (matches.length == 1 || (jumpOnMulti && matches.isNotEmpty)) {
              final hit = matches.first;
              Navigator.pop(ctx);
              if (!mounted) return;
              setState(() => _tabIndex = 2);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                _mapKey.currentState?.focusCoordinate(hit.latLng);
              });
              _toast(
                  'खेसरा ${hit.rawText} (${hit.mauzaLabel}) पर ज़ूम किया गया');
            } else if (matches.isEmpty && shownAi().isNotEmpty) {
              jumpToAi(ctx, shownAi().first);
            } else if (matches.isEmpty) {
              _searchMap(query.text, ctx);
            }
          }

          final sortedMauzas = mauzaMap.entries.toList()
            ..sort((a, b) => a.key.compareTo(b.key));
          // Chip counts: matches for the typed number, else numbers indexed.
          final counted = query.text.trim().isEmpty
              ? allKhesras
              : KhesraSearchEngine.searchKhesra(allKhesras, query.text);
          final mauzaCounts = <int, int>{};
          for (final k in counted) {
            mauzaCounts[k.mauzaIndex] = (mauzaCounts[k.mauzaIndex] ?? 0) + 1;
          }

          return AlertDialog(
            title: Row(
              children: [
                const Icon(Icons.search, color: SurveyTheme.cyan),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(allKhesras.isNotEmpty
                      ? 'खेसरा / Point Search (${mauzaMap.length} मौज़ा)'
                      : (indexing
                          ? 'खेसरा / Point Search (लोड हो रहा है...)'
                          : 'Search / Go To')),
                ),
              ],
            ),
            content: SizedBox(
              width: double.maxFinite,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (indexing) ...[
                    const LinearProgressIndicator(minHeight: 2),
                    const SizedBox(height: 8),
                  ],
                  TextField(
                    controller: query,
                    autofocus: true,
                    decoration: InputDecoration(
                      labelText: allKhesras.isNotEmpty
                          ? 'खेसरा नंबर (१२५ या 125), Point या Lat,Lon'
                          : 'Point name, remark or lat, lon',
                      hintText: allKhesras.isNotEmpty
                          ? 'जैसे: 125, २८०, 1288, P12'
                          : 'P12, boundary, 25.99,86.46',
                      suffixIcon: query.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear),
                              onPressed: () => update(() {
                                query.clear();
                                matches = <KhesraMatch>[];
                              }),
                            )
                          : null,
                    ),
                    onChanged: (v) => update(() => refreshMatches(v)),
                    onSubmitted: (_) =>
                        unawaited(handleSubmit(jumpOnMulti: false)),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      icon: const Icon(Icons.document_scanner, size: 18),
                      label: Text(scanning ? 'Scanning…' : 'AI Scan View'),
                      onPressed: scanning
                          ? null
                          : () async {
                              update(() => scanning = true);
                              var found = <AiScanPlace>[];
                              try {
                                found = await _aiScanView();
                              } catch (_) {
                                _toast('AI Scan failed');
                              }
                              if (!dialogOpen || !ctx.mounted) return;
                              update(() {
                                scanning = false;
                                aiPlaces = found;
                              });
                            },
                    ),
                  ),
                  if (shownAi().isNotEmpty)
                    Flexible(
                      child: SingleChildScrollView(
                        child: Column(
                          children: [
                            for (final place in shownAi())
                              ListTile(
                                dense: true,
                                leading: const Icon(Icons.auto_awesome),
                                title: Text(
                                    'खेसरा ${place.raw} (${place.digits})'),
                                subtitle: const Text('AI Vision ≈ संभावित'),
                                onTap: () => jumpToAi(ctx, place),
                              ),
                          ],
                        ),
                      ),
                    ),
                  if (sortedMauzas.length > 1) ...[
                    const SizedBox(height: 8),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          ChoiceChip(
                            label: Text('सभी (${sortedMauzas.length})'),
                            selected: selectedMauza == null,
                            onSelected: (_) => update(() {
                              selectedMauza = null;
                              refreshMatches(query.text);
                            }),
                          ),
                          const SizedBox(width: 6),
                          for (final entry in sortedMauzas) ...[
                            ChoiceChip(
                              label: Text(
                                  '${entry.value} (${mauzaCounts[entry.key] ?? 0})'),
                              selected: selectedMauza == entry.key,
                              onSelected: (_) => update(() {
                                selectedMauza = entry.key;
                                refreshMatches(query.text);
                              }),
                            ),
                            const SizedBox(width: 6),
                          ],
                        ],
                      ),
                    ),
                  ],
                  if (matches.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 230),
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: matches.length > 30 ? 30 : matches.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (_, idx) {
                          final m = matches[idx];
                          final distTxt = m.distanceMeters == null
                              ? ''
                              : (m.distanceMeters! >= 1000
                                  ? ' • ${(m.distanceMeters! / 1000).toStringAsFixed(2)} km'
                                  : ' • ${m.distanceMeters!.toStringAsFixed(0)} m');
                          return ListTile(
                            dense: true,
                            contentPadding:
                                const EdgeInsets.symmetric(horizontal: 4),
                            leading: CircleAvatar(
                              radius: 16,
                              backgroundColor: SurveyTheme.cyanSoft,
                              child: Text(
                                'M${m.mauzaIndex + 1}',
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: SurveyTheme.cyan,
                                ),
                              ),
                            ),
                            title: Text(
                              'खेसरा ${m.rawText} (${m.normalizedDigits})',
                              style:
                                  const TextStyle(fontWeight: FontWeight.w700),
                            ),
                            subtitle: Text('${m.mauzaLabel}$distTxt'),
                            trailing: const Icon(Icons.my_location, size: 18),
                            onTap: () {
                              Navigator.pop(ctx);
                              if (!mounted) return;
                              setState(() => _tabIndex = 2);
                              WidgetsBinding.instance.addPostFrameCallback((_) {
                                _mapKey.currentState?.focusCoordinate(m.latLng);
                              });
                              _toast(
                                  'खेसरा ${m.rawText} (${m.mauzaLabel}) पर ज़ूम किया गया');
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => unawaited(handleSubmit(jumpOnMulti: true)),
                child: const Text('Find'),
              ),
            ],
          );
        },
      ),
    );
    dialogOpen = false;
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
    final qLower = value.toLowerCase();
    final attrIndex = _savedAttributes.indexWhere(
      (attrs) => attrs.values.any((v) => v.toLowerCase().contains(qLower)),
    );
    final matchedIndex = pointIndex >= 0
        ? pointIndex
        : (remarksIndex >= 0 ? remarksIndex : attrIndex);
    if (matchedIndex >= 0) {
      final point = _savedPoints[matchedIndex];
      Navigator.pop(dialogContext);
      setState(() => _tabIndex = 2);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _mapKey.currentState?.focusCoordinate(point);
      });
      return;
    }
    final coordinateText =
        value.toUpperCase().startsWith('UTM:') ? value.substring(4) : value;
    final parts = coordinateText.split(RegExp(r'[,;\s]+'));
    if (parts.length >= 2) {
      final first = double.tryParse(parts[0]);
      final second = double.tryParse(parts[1]);
      if (first != null &&
          second != null &&
          first.isFinite &&
          second.isFinite) {
        final coordinate = value.toUpperCase().startsWith('UTM:')
            ? SurveyUnits.utmToLatLon(second, first)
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

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _touchUserActivity(),
      child: Scaffold(
        drawer: _buildAppDrawer(),
        appBar: PreferredSize(
          preferredSize: const Size.fromHeight(92),
          child: SafeArea(
              bottom: false,
              child: MediaQuery.withClampedTextScaling(
                  maxScaleFactor: 1.15, child: _buildStatusPill())),
        ),
        body: MapPage(
          key: _mapKey,
          fix: _fix,
          statusColor: _liveFixColor(),
          projectLocked: _projectLocked,
          lowPowerMode: _lowPowerMode,
          savedPoints: _savedPoints,
          savedNames: _savedNames,
          savedMarkerColors: _savedMarkerColors,
          savedMarkerIcons: _savedMarkerIcons,
          trackPoints: _track,
          layers: _layers,
          initialTool: _mapTool,
          toolNonce: _toolNonce,
          initialStakeoutIndex: _stakeIndex,
          customStakeoutTarget: _cogoStakeTarget,
          customStakeoutLabel: _cogoStakeLabel,
          onRecordPoint: _recordCurrentPoint,
          isRtkFixed: () => _isRtkFixed,
          onOpenPointsTab: _openPointsDatabase,
          onAddManualPoint: _addManualPoint,
          onAddManualPointWithRemarks: (name, lat, lon, remarks) =>
              _addManualPoint(name, lat, lon, remarks: remarks),
          onMovePoint: _movePoint,
          onDeletePoint: _deletePoint,
          onSpeak: _speak,
          onGeometrySaved: (_) => _persistRecordedGeometryLayers(),
          fixListenable: _fixNotifier,
          roverPose: _roverPose,
          copilotButton: _buildCopilotButton(),
          onOpenAiChat: () => _openCopilot(),
          onVoiceAiQuery: () async {
            final spoken = await CopilotVoiceService.listenOnce();
            if (!mounted) return;
            _openCopilot((spoken != null && spoken.trim().isNotEmpty)
                ? spoken.trim()
                : null);
          },
        ),
        bottomNavigationBar: _buildDock(),
      ),
    );
  }

  /// Copilot "bulb": dim 40 dp icon when idle, glowing cyan while it warns.
  Widget _buildCopilotButton() => ValueListenableBuilder<CopilotAlert?>(
        valueListenable: _signalBanner,
        builder: (context, alert, _) {
          final lit = alert != null;
          final radius = BorderRadius.circular(12);
          return Tooltip(
            message: 'AI Copilot',
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              decoration: BoxDecoration(
                color: lit ? SurveyTheme.cyan : Colors.black.withOpacity(0.38),
                borderRadius: radius,
                boxShadow: [
                  BoxShadow(
                    color: SurveyTheme.cyan.withOpacity(lit ? 0.75 : 0.0),
                    blurRadius: lit ? 16 : 0,
                    spreadRadius: lit ? 2 : 0,
                  ),
                ],
              ),
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  borderRadius: radius,
                  onTap: () => _openCopilot(),
                  child: AnimatedSize(
                    duration: const Duration(milliseconds: 200),
                    alignment: Alignment.centerRight,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                          minWidth: 40, minHeight: 40, maxWidth: 240),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (alert != null)
                            Flexible(
                              child: Padding(
                                padding: const EdgeInsets.only(left: 10),
                                child: Text(
                                  alert.text,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      color: Colors.black,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800),
                                ),
                              ),
                            ),
                          SizedBox.square(
                            dimension: 40,
                            child: Icon(
                              lit ? Icons.lightbulb : Icons.lightbulb_outline,
                              size: 21,
                              color: lit ? Colors.black : Colors.white60,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );

  Widget _buildAppDrawer() {
    void closeAnd(VoidCallback fn) {
      Navigator.of(context).pop();
      fn();
    }

    return Drawer(
      backgroundColor: const Color(0xFF060A12),
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.satellite_alt,
                          color: SurveyTheme.cyan, size: 28),
                      SizedBox(width: 10),
                      Text(
                        'M.F PLUS',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w900,
                          color: SurveyTheme.cyan,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(_companyName,
                      style:
                          const TextStyle(fontSize: 12, color: Colors.white70)),
                  Text('UTM Zone ${SurveySettings.zoneLabel}',
                      style:
                          const TextStyle(fontSize: 11, color: Colors.white54)),
                ],
              ),
            ),
            for (final group in _toolCatalog()) ...[
              const Divider(color: Colors.white24),
              _drawerHeader(group.title),
              for (final tool in group.tools)
                ListTile(
                  leading: Icon(tool.icon),
                  title: Text(tool.label),
                  onTap: () => closeAnd(tool.run),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _drawerHeader(String title) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
        child: Text(
          title.toUpperCase(),
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w900,
            color: SurveyTheme.cyan,
            letterSpacing: 1.2,
          ),
        ),
      );

  Widget _buildStatusPill() => ListenableBuilder(
        listenable: Listenable.merge([_fixNotifier, _satNotifier]),
        builder: (context, _) {
          final color = _liveFixColor();
          final sats = _satelliteCounts;
          final age = _currentDiffAgeSeconds;
          final base = _corsBaseDistanceKm;
          return Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
            child: Material(
              color: SurveyTheme.surfaceCard,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: color, width: 1.6),
              ),
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: _openGnssSheet,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(
                        children: [
                          Builder(
                            builder: (ctx) => IconButton(
                              icon: const Icon(Icons.menu,
                                  size: 22, color: Colors.white),
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                  minWidth: 32, minHeight: 32),
                              tooltip: 'Menu',
                              onPressed: () => Scaffold.of(ctx).openDrawer(),
                            ),
                          ),
                          Icon(
                              _usbDisconnected
                                  ? Icons.usb_off
                                  : (_rtkStatus == RtkStatus.fixed
                                      ? Icons.gps_fixed
                                      : (_rtkStatus == RtkStatus.float ||
                                              _rtkStatus == RtkStatus.dgps
                                          ? Icons.gps_not_fixed
                                          : Icons.gps_off)),
                              size: 20,
                              color: color),
                          const SizedBox(width: 6),
                          Text(_statusBarFixLabel,
                              style: TextStyle(
                                  color: color,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w900)),
                          const SizedBox(width: 8),
                          Icon(Icons.cell_tower,
                              size: 20,
                              color: !_ntripConnected
                                  ? Colors.grey
                                  : (age != null && age <= 3
                                      ? SurveyTheme.fixedGreen
                                      : SurveyTheme.cyan)),
                          const SizedBox(width: 8),
                          _TowerSignalBars(
                            bars: _isRtkFixed
                                ? 4
                                : (sats.used >= 12
                                    ? 3
                                    : (sats.used >= 6
                                        ? 2
                                        : (sats.used > 0 ? 1 : 0))),
                            activeColor: color,
                          ),
                          const SizedBox(width: 3),
                          Text('${sats.used}/${sats.inView}',
                              style: const TextStyle(
                                  color: SurveyTheme.textPrimary,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800)),
                          const Spacer(),
                          if (SiteCalibration.active)
                            const Text('CAL  ',
                                style: TextStyle(
                                    color: SurveyTheme.cyan,
                                    fontWeight: FontWeight.w900)),
                          const Icon(Icons.expand_more,
                              color: SurveyTheme.textMuted),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          _readout(
                              'HDOP',
                              _fix.lat == null || _fix.hdop >= 90
                                  ? 'N/A'
                                  : _fix.hdop.toStringAsFixed(2)),
                          _readout(
                              'Correction age',
                              age == null
                                  ? '—'
                                  : '${age.toStringAsFixed(1)} s'),
                          _readout(
                              'Base distance',
                              base == null
                                  ? '—'
                                  : SurveySettings.formatSmartDistance(
                                      base * 1000)),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      );

  Widget _readout(String label, String value) => Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label,
                maxLines: 1,
                style: const TextStyle(
                    color: SurveyTheme.textMuted, fontSize: 10.5)),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(value,
                  style: const TextStyle(
                      color: SurveyTheme.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.w800)),
            ),
          ],
        ),
      );

  Widget _buildDock() => Material(
        color: SurveyTheme.bgElevated,
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 4),
            child: Row(
              children: [
                _dockButton(Icons.straighten, 'Measure', _openMeasureSheet),
                _dockButton(Icons.assistant_navigation, 'Stakeout',
                    _startPointStakeout),
                _dockButton(
                  Icons.add_location_alt,
                  'Capture Point',
                  _recordCurrentPoint,
                  primary: true,
                ),
                _dockButton(Icons.file_open, 'Import', _openImportChooser),
                _dockButton(Icons.apps, 'Toolbox', _openMenuSheet),
              ],
            ),
          ),
        ),
      );

  Widget _dockButton(
    IconData icon,
    String label,
    VoidCallback onTap, {
    bool primary = false,
  }) {
    final isActive = !primary && _dockActiveLabel == label;
    final foreground = isActive ? SurveyTheme.cyan : SurveyTheme.textSecondary;

    return Expanded(
      child: Semantics(
        button: true,
        label: label,
        child: Tooltip(
          message: label,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () {
                setState(() => _dockActiveLabel = label);
                onTap();
              },
              child: SizedBox(
                height: 68,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      width: primary ? 58 : 46,
                      height: primary ? 42 : 34,
                      decoration: BoxDecoration(
                        color: primary
                            ? SurveyTheme.cyan
                            : isActive
                                ? SurveyTheme.cyanSoft
                                : Colors.transparent,
                        borderRadius: BorderRadius.circular(13),
                        border: primary
                            ? null
                            : Border.all(
                                color: isActive
                                    ? SurveyTheme.cyan.withOpacity(0.5)
                                    : Colors.transparent,
                              ),
                      ),
                      child: Icon(
                        icon,
                        size: primary ? 27 : 23,
                        color: primary ? Colors.black : foreground,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          label,
                          maxLines: 1,
                          style: TextStyle(
                            color: primary ? SurveyTheme.cyan : foreground,
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _openSheet(List<Widget> Function(BuildContext ctx) items) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: SurveyTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
      ),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.75),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(vertical: 8),
            children: items(ctx),
          ),
        ),
      ),
    );
  }

  Widget _sheetHeader(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 4),
        child: Text(text,
            style: const TextStyle(
                color: SurveyTheme.cyan,
                fontSize: 13,
                fontWeight: FontWeight.w800)),
      );

  Widget _sheetItem(
          BuildContext ctx, IconData icon, String label, VoidCallback action) =>
      ListTile(
        leading: Icon(icon, size: 22, color: SurveyTheme.textPrimary),
        title: Text(label),
        onTap: () {
          Navigator.pop(ctx);
          action();
        },
      );

  void _openGnssSheet() => _openSheet((ctx) => [
        _sheetHeader('GNSS and Corrections'),
        _sheetItem(ctx, Icons.sensors, 'Receiver Connection',
            _showGnssConnectionDialog),
        _sheetItem(ctx, Icons.cell_tower, 'NTRIP Client', _showCorsDialog),
        _sheetItem(
            ctx, Icons.info_outline, 'GNSS Status', _showGnssStatusDialog),
        _sheetItem(ctx, Icons.radar, 'Satellite Skyplot', _showSkyplotDialog),
        _sheetItem(ctx, Icons.terminal, 'NMEA Monitor', _showNmeaMonitor),
      ]);

  void _openMeasureSheet() => _openSheet((ctx) => [
        _sheetHeader('Measure'),
        _sheetItem(ctx, Icons.straighten, 'Distance Measurement',
            () => _activateTool('dist')),
        _sheetItem(ctx, Icons.square_foot, 'Area Measurement',
            () => _activateTool('area')),
        _sheetItem(
            ctx, Icons.select_all, 'Parcel Area', () => _activateTool('plot')),
        _sheetItem(ctx, Icons.multiline_chart, 'Multi-Line Measurement',
            () => _activateTool('rubber')),
      ]);

  void _openImportChooser() {
    if (_projectLocked) {
      _showProjectLockedAlert();
      return;
    }
    _openSheet((ctx) => [
          _sheetHeader('Import and Georeference'),
          _sheetItem(
              ctx, Icons.map, 'Import Map, CAD or PDF', _openImportSheet),
          _sheetItem(ctx, Icons.table_view, 'Import CSV or Project',
              _importProjectFile),
        ]);
  }

  Future<void> _showAiSettingsDialog() async {
    var hindiAlerts = SurveySettings.aiHindiAlerts;
    var voiceHints = SurveySettings.aiVoiceHints;
    var cloudEnabled = SurveySettings.aiCloudEnabled;
    var model = SurveySettings.aiCloudModel;
    final keyCtrl = TextEditingController(text: SurveySettings.aiApiKey);
    var obscure = true;
    const models = <String>[
      'gemini-3.5-flash-lite',
    ];
    if (!models.contains(model)) {
      model = SurveySettings.defaultGeminiModel;
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.auto_awesome, color: SurveyTheme.cyan),
              SizedBox(width: 8),
              Expanded(child: Text('AI Field Copilot')),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Hindi Field Alerts'),
                  subtitle:
                      const Text('प्रोफ़ेशनल हिंदी में सर्वे अलर्ट दिखाएँ'),
                  value: hindiAlerts,
                  onChanged: (v) => update(() => hindiAlerts = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Voice Hints (TTS)'),
                  subtitle: const Text('स्टूडियो महिला आवाज़ में अलर्ट सुनाएँ'),
                  value: voiceHints,
                  onChanged: (v) => update(() => voiceHints = v),
                ),
                const Divider(),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Cloud AI Analysis'),
                  subtitle: const Text('गहरे सर्वे विश्लेषण के लिए इंटरनेट AI'),
                  value: cloudEnabled,
                  onChanged: (v) => update(() => cloudEnabled = v),
                ),
                if (cloudEnabled) ...[
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    value: model,
                    decoration: const InputDecoration(labelText: 'AI Model'),
                    items: models
                        .map((m) => DropdownMenuItem(value: m, child: Text(m)))
                        .toList(),
                    onChanged: (v) {
                      if (v != null) update(() => model = v);
                    },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: keyCtrl,
                    obscureText: obscure,
                    decoration: InputDecoration(
                      labelText: 'Google AI Studio API Key (Android Keystore)',
                      hintText: 'AIza...',
                      suffixIcon: IconButton(
                        icon: Icon(
                            obscure ? Icons.visibility : Icons.visibility_off),
                        onPressed: () => update(() => obscure = !obscure),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                SurveySettings.aiHindiAlerts = hindiAlerts;
                SurveySettings.aiVoiceHints = voiceHints;
                SurveySettings.aiCloudEnabled = cloudEnabled;
                SurveySettings.aiCloudModel = model;
                SurveySettings.aiApiKey = keyCtrl.text.trim();
                await _saveSettings();
                if (mounted) setState(() {});
                if (ctx.mounted) Navigator.pop(ctx);
                _toast(
                  cloudEnabled &&
                          SurveySettings.aiApiKey.isNotEmpty &&
                          SurveySettings.aiApiKeyStorageReady
                      ? 'Cloud AI saved securely in Keystore'
                      : cloudEnabled && SurveySettings.aiApiKey.isNotEmpty
                          ? 'Secure storage failed. Cloud AI is disabled.'
                          : 'Offline AI Copilot settings saved',
                );
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    keyCtrl.dispose();
  }

  Future<void> _showUnitsDialog() async {
    var category = 'Area';
    var areaUnit = _displaySettings['area'] ?? 'Katha / Decimal';
    var lengthUnit = _displaySettings['distance'] ?? 'Meter';
    const areaOptions = [
      'Katha / Decimal',
      'Sq. Feet',
      'Sq. Meter',
      'Feet',
      'Meter'
    ];
    const lengthOptions = [
      'Feet (ft)',
      'Meter (m)',
      'Kilometer (km)',
      'Mile (mi)'
    ];

    var utmZone = SurveySettings.zone;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) {
          final options = category == 'Area' ? areaOptions : lengthOptions;
          var current = category == 'Area' ? areaUnit : lengthUnit;
          if (!options.contains(current)) current = options.first;
          return AlertDialog(
            title: const Text('Units'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  value: category,
                  decoration: const InputDecoration(
                      labelText: 'Category', isDense: true),
                  items: const [
                    DropdownMenuItem(value: 'Area', child: Text('रकबा (Area)')),
                    DropdownMenuItem(
                        value: 'Length', child: Text('लंबाई (Length)')),
                  ],
                  onChanged: (v) {
                    if (v != null) update(() => category = v);
                  },
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: current,
                  decoration:
                      const InputDecoration(labelText: 'Unit', isDense: true),
                  items: [
                    for (final o in options)
                      DropdownMenuItem(value: o, child: Text(o))
                  ],
                  onChanged: (v) {
                    if (v == null) return;
                    update(() {
                      if (category == 'Area')
                        areaUnit = v;
                      else
                        lengthUnit = v;
                    });
                  },
                ),
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: SurveyTheme.surfaceCard,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    category == 'Area'
                        ? '4.366 Decimal (1 Katha = 1901.83 sq.ft)'
                        : '0',
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<int>(
                  value: utmZone,
                  decoration: const InputDecoration(
                    labelText: 'UTM Zone (Bihar CRS)',
                    isDense: true,
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: 45,
                      child: Text('45N — East/Central Bihar'),
                    ),
                    DropdownMenuItem(
                      value: 44,
                      child: Text('44N — West Bihar (<84°E)'),
                    ),
                  ],
                  onChanged: (v) {
                    if (v != null) update(() => utmZone = v);
                  },
                ),
              ],
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Cancel')),
              FilledButton(
                onPressed: () async {
                  _displaySettings['area'] = areaUnit;
                  _displaySettings['distance'] = lengthUnit;
                  SurveySettings.zone = utmZone;
                  SurveySettings.unitCategory =
                      category == 'Area' ? 'area' : 'length';
                  SurveySettings.areaUnit = areaUnit;
                  SurveySettings.setLengthUnitFromLabel(lengthUnit);
                  await _saveSettings();
                  if (mounted) setState(() {});
                  if (ctx.mounted) Navigator.pop(ctx);
                  _toast('Units updated');
                },
                child: const Text('Save'),
              ),
            ],
          );
        },
      ),
    );
  }

  void _showCompanyName() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Company Name'),
        content: Text(_companyName, style: const TextStyle(fontSize: 16)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Close'))
        ],
      ),
    );
  }

  void _showAbout() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('About'),
        content: const Text(
            'M.F PLUS RTK Survey v2.4 (UTM 45N)\n\nBihar Land Survey & GNSS RTK App'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Close'))
        ],
      ),
    );
  }

  void _showUserManualDialog() => _openSheet((ctx) => [
        _sheetHeader('User Manual'),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: Text(
            'नीचे के बटन (Bottom buttons)\n'
            '• Measure: Distance, Area या Plot चुनें, फिर नक्शे पर टैप करें। दूरी ft, Jarib और Kadi में दिखती है।\n'
            '• Stakeout: सेव किया हुआ Point चुनें। या नक्शे पर किसी प्लॉट के कोने पर सीधे टैप करें (Snapping On रखें)। × से बंद करें।\n'
            '• Capture Point: जहाँ खड़े हैं वह Point सेव करें। FIXED होने पर ही लें।\n'
            '• Import: नक्शा (PDF, CAD, फोटो) या Points CSV खोलें।\n'
            '• Toolbox: बाकी सभी टूल।\n\n'
            'Toolbox\n'
            '• New Project / Project Manager: नया काम बनाएँ या पुराना खोलें।\n'
            '• Point Database / Feature Search: Point देखें और खोजें।\n'
            '• Export / Share Project: फाइल सेव करें या भेजें।\n'
            '• Project Properties: काम का विवरण भरें।\n'
            '• Plot Partition: प्लॉट का बंटवारा।\n'
            '• Line Stakeout: सीधी रेखा (मेड़) पर चलें।\n'
            '• Feature Survey: खेत की सीमा या रेखा रिकॉर्ड करें।\n'
            '• Area Converter: रकबा बदलें।\n'
            '• Right Angle Offset: समकोण से नया कोना निकालें।\n'
            '• Distance Intersection: दो दूरियों से नया कोना निकालें।\n'
            '• Add / Move / Delete Point: नक्शे पर Point जोड़ें या खिसकाना वापस लें।\n'
            '• Snapping: कोने पर अपने आप चिपकना ON/OFF।\n'
            '• Zoom Extents: पूरा नक्शा देखें।\n\n'
            'Setup\n'
            '• Receiver Connection / NTRIP Client: Rover और Base Station जोड़ें।\n'
            '• Site Calibration: ज्ञात Point से मिलान करें।\n'
            '• Coordinate Converter: Lat/Lon और Easting/Northing बदलें।\n'
            '• Auto Topo / Track Recorder: चलते हुए Point या रास्ता रिकॉर्ड करें।\n'
            '• Geotagged Photo: लोकेशन वाली फोटो लें।\n\n'
            'बिहार माप (Units)\n'
            '• 1 Jarib = 66 ft = 100 Kadi\n'
            '• 1 Katha = 4.366 Decimal = 1901.83 sq.ft\n'
            '• 1 m = 3.280839895 ft',
            style: TextStyle(fontSize: 13.5, height: 1.5),
          ),
        ),
      ]);

  void _openMenuSheet() => _openSheet((ctx) => [
        _sheetHeader('Project: $_projectName'),
        for (final group in _toolCatalog()) ...[
          _sheetHeader(group.title),
          _tileGrid([
            for (final tool in group.tools)
              _menuTile(ctx, tool.icon, tool.label, tool.run),
          ]),
        ],
      ]);

  void _startPointStakeout() {
    if (_savedPoints.isEmpty) {
      _toast('No saved survey points available for stakeout');
      return;
    }
    _openPointsDatabase(pickForStakeout: true);
  }

  void _unlocked(VoidCallback action) {
    if (_projectLocked) {
      _showProjectLockedAlert();
      return;
    }
    action();
  }

  void _openSurveyReport() {
    SurveyReportGenerator.showReportSheet(
      context,
      projectName: _projectName,
      points: List<LatLng>.of(_savedPoints),
      names: List<String>.of(_savedNames),
      remarks: List<String>.of(_savedRemarks),
      statuses: List<String>.of(_savedQualities),
      areaUnitLabel:
          '${(SurveySettings.kathaSqFt / 435.6).toStringAsFixed(3)} Decimal / Katha',
      katthaSqFt: SurveySettings.kathaSqFt,
    );
  }

  /// Single source for the Toolbox and the side menu.
  List<_ToolGroup> _toolCatalog() {
    final snap = _mapKey.currentState?.snapEnabled ?? false;
    return [
      (
        title: 'Data Capture',
        tools: [
          (
            icon: Icons.add_location_alt,
            label: 'Capture Point',
            run: _recordCurrentPoint
          ),
          (
            icon: Icons.polyline,
            label: 'Feature Survey',
            run: _showFeatureDialog
          ),
          (icon: Icons.auto_mode, label: 'Auto Topo', run: _openAutoTopo),
          (
            icon: Icons.route,
            label: 'Track Recorder',
            run: _showTrackDrawerSheet
          ),
          (
            icon: Icons.add_a_photo_outlined,
            label: 'Geotagged Photo',
            run: _captureGeotaggedPhoto
          ),
        ],
      ),
      (
        title: 'Stakeout and COGO',
        tools: [
          (
            icon: Icons.assistant_navigation,
            label: 'Point Stakeout',
            run: _startPointStakeout
          ),
          (
            icon: Icons.linear_scale,
            label: 'Line Stakeout',
            run: _openLineStakeout
          ),
          (icon: Icons.call_split, label: 'Plot Partition', run: _openCogo),
          (
            icon: Icons.square_outlined,
            label: 'Right Angle Offset',
            run: _openCogo4thCornerDialog
          ),
          (
            icon: Icons.join_inner,
            label: 'Distance Intersection',
            run: _openCogoCalculator
          ),
        ],
      ),
      (
        title: 'Measure and Convert',
        tools: [
          (
            icon: Icons.straighten,
            label: 'Distance',
            run: () => _activateTool('dist')
          ),
          (
            icon: Icons.square_foot,
            label: 'Area',
            run: () => _activateTool('area')
          ),
          (
            icon: Icons.select_all,
            label: 'Parcel Area',
            run: () => _activateTool('plot')
          ),
          (
            icon: Icons.multiline_chart,
            label: 'Multi-Line',
            run: () => _activateTool('rubber')
          ),
          (
            icon: Icons.calculate,
            label: 'Area Converter',
            run: _showAreaCalculator
          ),
          (
            icon: Icons.swap_horiz,
            label: 'Coordinate Converter',
            run: _showCoordinateConverter
          ),
          (icon: Icons.tune, label: 'Measurement Units', run: _showUnitsDialog),
        ],
      ),
      (
        title: 'Map and Editing',
        tools: [
          (
            icon: Icons.layers,
            label: 'Layers',
            run: () => _mapKey.currentState?.openCompactLayersDialog()
          ),
          (
            icon: Icons.manage_search,
            label: 'Feature Search',
            run: _showSearchDialog
          ),
          (
            icon: Icons.storage,
            label: 'Point Database',
            run: _openPointsDatabase
          ),
          (
            icon: Icons.fit_screen,
            label: 'Zoom Extents',
            run: () => _mapKey.currentState?.zoomToExtents()
          ),
          (
            icon: Icons.pan_tool_alt_outlined,
            label: 'Pan Mode',
            run: () => _mapKey.currentState?.activateTool('')
          ),
          (
            icon: snap ? Icons.grid_on : Icons.grid_off,
            label: snap ? 'Snapping: On' : 'Snapping: Off',
            run: () {
              final map = _mapKey.currentState;
              if (map == null) return;
              map.toggleSnap();
              _toast(map.snapEnabled ? 'Snapping on' : 'Snapping off');
            }
          ),
          if (!_projectLocked) ...[
            (
              icon: Icons.add_location,
              label: 'Add Point',
              run: () => _mapKey.currentState?.startPointEdit('add')
            ),
            (
              icon: Icons.edit_location_alt,
              label: 'Move Point',
              run: () => _mapKey.currentState?.startPointEdit('move')
            ),
            (
              icon: Icons.wrong_location,
              label: 'Delete Point',
              run: () => _mapKey.currentState?.startPointEdit('delete')
            ),
            if (_moveUndoStack.isNotEmpty)
              (icon: Icons.undo, label: 'Undo Move', run: _undoLastMove),
          ],
        ],
      ),
      (
        title: 'GNSS and Calibration',
        tools: [
          (
            icon: Icons.sensors,
            label: 'Receiver Connection',
            run: _showGnssConnectionDialog
          ),
          (icon: Icons.cell_tower, label: 'NTRIP Client', run: _showCorsDialog),
          (
            icon: Icons.info_outline,
            label: 'GNSS Status',
            run: _showGnssStatusDialog
          ),
          (
            icon: Icons.radar,
            label: 'Satellite Skyplot',
            run: _showSkyplotDialog
          ),
          (icon: Icons.terminal, label: 'NMEA Monitor', run: _showNmeaMonitor),
          (
            icon: Icons.explore,
            label: 'Site Calibration',
            run: _openCalibrationSheet
          ),
        ],
      ),
      (
        title: 'Import and Export',
        tools: [
          (
            icon: Icons.map_outlined,
            label: 'Import Map / CAD / PDF',
            run: () => _unlocked(_openImportSheet)
          ),
          (
            icon: Icons.upload_file,
            label: 'Import CSV / Project',
            run: () => _unlocked(_importProjectFile)
          ),
          (icon: Icons.table_view, label: 'Export CSV', run: _exportCsv),
          (icon: Icons.architecture, label: 'Export DXF', run: _exportDxf),
          (icon: Icons.public, label: 'Export KML', run: _exportKml),
          (
            icon: Icons.data_object,
            label: 'Export GeoJSON',
            run: _exportGeoJson
          ),
          (icon: Icons.ios_share, label: 'Share Project', run: _shareProject),
          (
            icon: Icons.description_outlined,
            label: 'Survey Report',
            run: _openSurveyReport
          ),
        ],
      ),
      (
        title: 'Project',
        tools: [
          (
            icon: Icons.create_new_folder_outlined,
            label: 'New Project',
            run: _createSurvey
          ),
          (
            icon: Icons.folder_open,
            label: 'Project Manager',
            run: _openSurveyManager
          ),
          (
            icon: Icons.assignment_outlined,
            label: 'Project Properties',
            run: _showProjectAttributes
          ),
        ],
      ),
      (
        title: 'Assistance',
        tools: [
          (icon: Icons.auto_awesome, label: 'AI Assistant', run: _openCopilot),
          (
            icon: Icons.smart_toy_outlined,
            label: 'AI Configuration',
            run: _showAiSettingsDialog
          ),
          (
            icon: Icons.menu_book,
            label: 'User Guide',
            run: _showUserManualDialog
          ),
          (
            icon: Icons.business_outlined,
            label: 'Company Profile',
            run: _showCompanyName
          ),
          (icon: Icons.info_outline, label: 'About', run: _showAbout),
        ],
      ),
    ];
  }

  Widget _tileGrid(List<Widget> tiles) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: LayoutBuilder(
          builder: (context, box) => Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final t in tiles)
                SizedBox(width: (box.maxWidth - 16) / 3, child: t),
            ],
          ),
        ),
      );

  Widget _menuTile(
          BuildContext ctx, IconData icon, String label, VoidCallback action) =>
      Material(
        color: SurveyTheme.surfaceCard,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () {
            Navigator.pop(ctx);
            action();
          },
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 84),
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 26, color: SurveyTheme.cyan),
                  const SizedBox(height: 6),
                  Text(label,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w600)),
                ],
              ),
            ),
          ),
        ),
      );
}

typedef _Tool = ({IconData icon, String label, VoidCallback run});
typedef _ToolGroup = ({String title, List<_Tool> tools});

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
  if (snr >= 25) return Colors.pinkAccent;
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
          style: const TextStyle(fontSize: 12, color: Colors.white70),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      label.paint(canvas, Offset(center.dx + 3, center.dy - r + 2));
    }

    const azLabels = [
      'N',
      '30',
      '60',
      'E',
      '120',
      '150',
      'S',
      '210',
      '240',
      'W',
      '300',
      '330',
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
            fontSize: 12,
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
          style: const TextStyle(fontSize: 12, color: Colors.white70),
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
          style: const TextStyle(fontSize: 12, color: Colors.white70),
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
          : (satellite.snr / 60 * barHeight).clamp(2, barHeight).toDouble();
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

class _TowerSignalBars extends StatelessWidget {
  final int bars;
  final Color activeColor;
  const _TowerSignalBars({required this.bars, required this.activeColor});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 18,
      height: 16,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: List.generate(4, (i) {
          final filled = i < bars;
          return Container(
            width: 3.2,
            height: 4.0 + (i * 3.5),
            decoration: BoxDecoration(
              color: filled ? activeColor : Colors.white24,
              borderRadius: BorderRadius.circular(1.5),
            ),
          );
        }),
      ),
    );
  }
}
