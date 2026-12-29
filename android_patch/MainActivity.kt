package __PACKAGE__

import android.Manifest
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.BroadcastReceiver
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.GnssStatus
import android.location.LocationManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.hardware.usb.UsbManager
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.MediaStore
import android.provider.Settings
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity(), SensorEventListener {

    companion object {
        const val CHANNEL = "mfplus/background_service"
        const val CAMERA_CHANNEL = "mfplus/camera"
        const val COMPASS_CHANNEL = "mfplus/compass"
        const val GNSS_STATUS_CHANNEL = "mfplus/gnss_status"
        const val USB_DEVICE_CHANNEL = "mfplus/usb_device"
        const val STORAGE_CHANNEL = "mfplus/storage"
        const val FILE_INTENT_CHANNEL = "com.mfplus.survey/file_intent"
        private const val CAMERA_REQUEST_CODE = 4102
        private const val VOICE_REQUEST_CODE = 4103
        private var pendingVoiceResult: MethodChannel.Result? = null
    }

    private var pendingCameraResult: MethodChannel.Result? = null
    private var pendingCameraUri: Uri? = null
    private var compassEvents: EventChannel.EventSink? = null
    private var sensorManager: SensorManager? = null
    private val compassRot = FloatArray(9)
    private val compassOrient = FloatArray(3)
    private var locationManager: LocationManager? = null
    private var gnssStatusCallback: GnssStatus.Callback? = null
    private var usbEvents: EventChannel.EventSink? = null
    private val usbDetachReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                UsbManager.ACTION_USB_DEVICE_DETACHED ->
                    usbEvents?.success("usb_detached")
                UsbManager.ACTION_USB_DEVICE_ATTACHED ->
                    usbEvents?.success("usb_attached")
            }
        }
    }

    // MFPLUS_CRASH_LOGGER
    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(newBase)
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            writeCrash(newBase, thread.name + "\n" + error.stackTraceToString())
            previous?.uncaughtException(thread, error)
        }
        // Native crash of the previous run (Android 11+).
        try {
            if (Build.VERSION.SDK_INT >= 30) {
                val am = newBase.getSystemService(Context.ACTIVITY_SERVICE)
                    as android.app.ActivityManager
                val last = am.getHistoricalProcessExitReasons(null, 0, 1).firstOrNull()
                if (last != null &&
                    last.reason == android.app.ApplicationExitInfo.REASON_CRASH_NATIVE
                ) {
                    writeCrash(newBase, "Previous native crash: $last")
                }
            }
        } catch (_: Throwable) {
        }
    }

    private fun writeCrash(ctx: Context, message: String) {
        try {
            val dir = java.io.File(ctx.filesDir, "diagnostics").apply { mkdirs() }
            // Keep only the five newest crash reports; app-private storage is
            // not visible to other applications or the public Downloads folder.
            dir.listFiles()?.filter { it.isFile && it.name.startsWith("crash_") }
                ?.sortedByDescending { it.lastModified() }
                ?.drop(4)?.forEach { it.delete() }
            val safe = message
                .replace(Regex("(?i)(password|token|authorization|secret)=?[^\\s&]+"),
                    "$1=[REDACTED]")
                .replace(Regex("/(?:data|storage)/[^\\s]+"), "[PATH_REDACTED]")
            val report = java.io.File(dir, "crash_${System.currentTimeMillis()}.txt")
            report.writeText("Android ${Build.VERSION.SDK_INT} ${Build.MODEL}\n$safe")
        } catch (_: Throwable) {
            // Crash reporting must never replace the original exception.
        }
    }

    // Back on the root screen must not destroy the Flutter engine mid-survey.
    override fun popSystemNavigator(): Boolean {
        if (!SurveyForegroundService.isRunning) return false
        moveTaskToBack(true)
        return true
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        SurveyForegroundService.activityAlive = true
        // Cold start. Skip re-creation and relaunch from Recents, which would
        // import the same file again.
        if (savedInstanceState == null &&
            (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) == 0
        ) {
            receiveFile(intent)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        receiveFile(intent)
    }

    private var fileIntentChannel: MethodChannel? = null
    private val pendingFiles = ArrayList<Map<String, String>>() // UI thread only
    private val incomingExecutor = ThreadPoolExecutor(1, 2, 30, TimeUnit.SECONDS, ArrayBlockingQueue(8), ThreadPoolExecutor.AbortPolicy())
    private val maxIncomingBytes = 512L * 1024L * 1024L

    @Suppress("DEPRECATION")
    private fun receiveFile(source: Intent) {
        val uri: Uri = when (source.action) {
            Intent.ACTION_VIEW -> source.data
            Intent.ACTION_SEND -> source.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
            else -> null
        } ?: return
        val mime = source.type
        try { incomingExecutor.execute {
            val entry = try {
                copyToCache(uri, mime)
            } catch (e: Exception) {
                mapOf(
                    "name" to (uri.lastPathSegment ?: "file"),
                    "error" to (e.message ?: e.javaClass.simpleName)
                )
            }
            runOnUiThread {
                pendingFiles.add(entry)
                fileIntentChannel?.invokeMethod("filesReady", null)
            }
        } } catch (_: java.util.concurrent.RejectedExecutionException) {
            runOnUiThread {
                pendingFiles.add(mapOf("name" to (uri.lastPathSegment ?: "file"), "error" to "Too many pending imports"))
                fileIntentChannel?.invokeMethod("filesReady", null)
            }
        }
    }

    private fun copyToCache(uri: Uri, mime: String?): Map<String, String> {
        if (uri.scheme == "file") {
            // Never let another app make us open our own private files.
            val target = File(uri.path ?: "").canonicalPath
            if (target.startsWith(File(applicationInfo.dataDir).canonicalPath)) {
                throw IOException("Private app file")
            }
        } else if (uri.scheme != "content") {
            throw IOException("Unsupported link type")
        }

        var display: String? = null
        if (uri.scheme == "content") {
            contentResolver.query(
                uri,
                arrayOf(android.provider.OpenableColumns.DISPLAY_NAME),
                null, null, null
            )?.use { c -> if (c.moveToFirst()) display = c.getString(0) }
        }
        var name = (display ?: uri.lastPathSegment ?: "import")
            .substringAfterLast('/')
            .replace(Regex("[\\\\:*?\"<>|]"), "_")
        if (name.isBlank() || name == "." || name == "..") name = "import"
        if (!name.contains('.')) {
            val ext = when (mime ?: contentResolver.getType(uri)) {
                "application/pdf" -> "pdf"
                "text/csv", "text/comma-separated-values" -> "csv"
                "application/json" -> "json"
                "application/geo+json" -> "geojson"
                "application/vnd.google-earth.kml+xml" -> "kml"
                "application/vnd.google-earth.kmz" -> "kmz"
                "application/dxf", "image/vnd.dxf", "image/x-dxf" -> "dxf"
                "application/acad", "application/dwg" -> "dwg"
                else -> null
            }
            if (ext != null) name = "$name.$ext"
        }

        val root = File(cacheDir, "incoming")
        val dayAgo = System.currentTimeMillis() - 24L * 60 * 60 * 1000
        root.listFiles()?.filter { it.lastModified() < dayAgo }
            ?.forEach { it.deleteRecursively() }
        val dir = File(root, System.nanoTime().toString())
        if (!dir.mkdirs()) throw IOException("Cannot create import folder")
        val out = File(dir, name)
        try {
            contentResolver.openInputStream(uri)?.use { input ->
                out.outputStream().use { output ->
                    val buffer = ByteArray(64 * 1024)
                    var total = 0L
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        total += count
                        if (total > maxIncomingBytes) throw IOException("Incoming file exceeds 512 MiB limit")
                        output.write(buffer, 0, count)
                    }
                }
            } ?: throw IOException("Cannot read file")
        } catch (error: Exception) {
            dir.deleteRecursively()
            throw error
        }
        return mapOf("name" to name, "path" to out.absolutePath)
    }

    private var beeper: android.media.ToneGenerator? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        fileIntentChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger, FILE_INTENT_CHANNEL
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "takePending") {
                    result.success(ArrayList(pendingFiles))
                    pendingFiles.clear()
                } else {
                    result.notImplemented()
                }
            }
        }

        // Public storage: Documents/MF_PLUS (survives app update AND uninstall).
        // Stakeout proximity beeps (no audio assets needed)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "mf_plus/beep")
            .setMethodCallHandler { call, result ->
                try {
                    val tone = beeper ?: android.media.ToneGenerator(
                        android.media.AudioManager.STREAM_MUSIC, 100
                    ).also { beeper = it }
                    when (call.method) {
                        "beep" -> tone.startTone(android.media.ToneGenerator.TONE_PROP_BEEP, 80)
                        "lock" -> tone.startTone(android.media.ToneGenerator.TONE_PROP_BEEP2, 400)
                    }
                    result.success(null)
                } catch (e: RuntimeException) {
                    result.error("BEEP", e.message, null)
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, STORAGE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "saveFile" -> {
                        val name = call.argument<String>("name")
                        val bytes = call.argument<ByteArray>("bytes")
                        val mime = call.argument<String>("mime") ?: "application/octet-stream"
                        val folder = call.argument<String>("folder") ?: "MF_PLUS"
                        if (name.isNullOrBlank() || bytes == null) {
                            result.error("SAVE_ARGUMENTS", "Missing file name or data", null)
                        } else if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q &&
                            checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) !=
                            PackageManager.PERMISSION_GRANTED
                        ) {
                            result.error(
                                "STORAGE_PERMISSION",
                                "Storage permission is required on Android 9 and below",
                                null
                            )
                        } else {
                            // Disk work off the UI thread; reply on the UI thread.
                            SurveyForegroundService.activeSaves.incrementAndGet()
                            Thread {
                                try {
                                    val path = savePublicFile(name, bytes, mime, folder)
                                    runOnUiThread { result.success(path) }
                                } catch (e: Exception) {
                                    runOnUiThread {
                                        result.error("SAVE_FAILED", e.message, null)
                                    }
                                } finally {
                                    SurveyForegroundService.activeSaves.decrementAndGet()
                                }
                            }.start()
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
    // MFPLUS_FGS_GUARD
    fun granted(name: String) =
        checkSelfPermission(name) == android.content.pm.PackageManager.PERMISSION_GRANTED
    val locationOk = android.os.Build.VERSION.SDK_INT < 23 ||
        granted("android.permission.ACCESS_FINE_LOCATION") ||
        granted("android.permission.ACCESS_COARSE_LOCATION")
    val bluetoothOk = android.os.Build.VERSION.SDK_INT < 31 ||
        granted("android.permission.BLUETOOTH_CONNECT")
    if (!locationOk && !bluetoothOk) {
        result.error("PERMISSION_REQUIRED", "Location या Nearby devices permission दें", null)
    } else {
                        val title = call.argument<String>("title") ?: "M.F PLUS RTK Survey"
                        val text = call.argument<String>("text")
                            ?: "GNSS / Base Station running in background"
                        try {
                            val intent = Intent(this, SurveyForegroundService::class.java).apply {
                                action = SurveyForegroundService.ACTION_START
                                putExtra(SurveyForegroundService.EXTRA_TITLE, title)
                                putExtra(SurveyForegroundService.EXTRA_TEXT, text)
                            }
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                startForegroundService(intent)
                            } else {
                                startService(intent)
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("START_FAILED", e.message, null)
                        }
                    }
}

                    "stop" -> {
                        try {
                            stopService(Intent(this, SurveyForegroundService::class.java))
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("STOP_FAILED", e.message, null)
                        }
                    }

                    "isRunning" -> result.success(SurveyForegroundService.isRunning)

                    "getBatteryLevel" -> {
                        val batteryManager =
                            getSystemService(Context.BATTERY_SERVICE) as android.os.BatteryManager
                        val level = batteryManager.getIntProperty(
                            android.os.BatteryManager.BATTERY_PROPERTY_CAPACITY
                        )
                        result.success(level)
                    }

                    "isIgnoringBatteryOptimizations" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                            result.success(pm.isIgnoringBatteryOptimizations(packageName))
                        } else {
                            result.success(true)
                        }
                    }

                    "requestIgnoreBatteryOptimizations" -> {
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                                val intent = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                                startActivity(intent)
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("BATTERY_REQUEST_FAILED", e.message, null)
                        }
                    }

                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "mfplus/voice").setMethodCallHandler { call, res ->
            if (call.method == "listen") {
                val i = Intent(android.speech.RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                    putExtra(android.speech.RecognizerIntent.EXTRA_LANGUAGE_MODEL, android.speech.RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                    putExtra(android.speech.RecognizerIntent.EXTRA_LANGUAGE, "hi-IN")
                }
                if (pendingVoiceResult != null || i.resolveActivity(packageManager) == null) res.success(null)
                else { pendingVoiceResult = res; @Suppress("DEPRECATION") startActivityForResult(i, VOICE_REQUEST_CODE) }
            } else res.notImplemented()
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CAMERA_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "capture" -> {
                        if (pendingCameraResult != null) {
                            result.error(
                                "CAMERA_BUSY",
                                "A camera request is already active",
                                null
                            )
                        } else {
                            val intent = Intent("android.media.action.IMAGE_CAPTURE")
                            if (intent.resolveActivity(packageManager) == null) {
                                result.error(
                                    "CAMERA_UNAVAILABLE",
                                    "No camera app is available",
                                    null
                                )
                            } else {
                                pendingCameraResult = result
                                pendingCameraUri = try {
                                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                                        val cv = ContentValues().apply {
                                            put(MediaStore.Images.Media.DISPLAY_NAME, "mf_cam_${System.currentTimeMillis()}.jpg")
                                            put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
                                        }
                                        contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, cv)
                                    } else null
                                } catch (_: Exception) { null }
                                pendingCameraUri?.let { intent.putExtra(MediaStore.EXTRA_OUTPUT, it) }
                                try {
                                    @Suppress("DEPRECATION")
                                    startActivityForResult(intent, CAMERA_REQUEST_CODE)
                                } catch (e: Exception) {
                                    pendingCameraUri?.let { try { contentResolver.delete(it, null, null) } catch (_: Exception) {} }
                                    pendingCameraUri = null
                                    pendingCameraResult = null
                                    result.error("CAMERA_FAILED", e.message, null)
                                }
                            }
                        }
                    }

                    "tagExif" -> {
                        val path = call.argument<String>("path")
                        val latitude = call.argument<Double>("latitude")
                        val longitude = call.argument<Double>("longitude")
                        if (path == null || latitude == null || longitude == null) {
                            result.error("EXIF_ARGUMENTS", "Missing photo coordinates", null)
                        } else if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) {
                            result.success(false)
                        } else {
                            try {
                                val exif = android.media.ExifInterface(path)
                                fun dms(value: Double): String {
                                    val total = Math.round(Math.abs(value) * 3600.0 * 10000.0)
                                    val degrees = total / 36000000L
                                    val minutes = (total % 36000000L) / 600000L
                                    val seconds = total % 600000L
                                    return "$degrees/1,$minutes/1,$seconds/10000"
                                }
                                exif.setAttribute(android.media.ExifInterface.TAG_GPS_LATITUDE, dms(latitude))
                                exif.setAttribute(
                                    android.media.ExifInterface.TAG_GPS_LATITUDE_REF,
                                    if (latitude >= 0) "N" else "S"
                                )
                                exif.setAttribute(android.media.ExifInterface.TAG_GPS_LONGITUDE, dms(longitude))
                                exif.setAttribute(
                                    android.media.ExifInterface.TAG_GPS_LONGITUDE_REF,
                                    if (longitude >= 0) "E" else "W"
                                )
                                exif.saveAttributes()
                                result.success(true)
                            } catch (e: Exception) {
                                result.error("EXIF_TAG_FAILED", e.message, null)
                            }
                        }
                    }
                    else -> {
                        result.notImplemented()
                    }
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, COMPASS_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    compassEvents = events
                    sensorManager = getSystemService(Context.SENSOR_SERVICE) as SensorManager
                    val sensor = sensorManager?.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
                    if (sensor == null) {
                        events?.error(
                            "COMPASS_UNAVAILABLE",
                            "Rotation sensor is unavailable",
                            null
                        )
                    } else {
                        sensorManager?.registerListener(
                            this@MainActivity,
                            sensor,
                            SensorManager.SENSOR_DELAY_UI
                        )
                    }
                }

                override fun onCancel(arguments: Any?) {
                    sensorManager?.unregisterListener(this@MainActivity)
                    compassEvents = null
                }
            })

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, USB_DEVICE_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    usbEvents = events
                    val filter = IntentFilter().apply {
                        addAction(UsbManager.ACTION_USB_DEVICE_ATTACHED)
                        addAction(UsbManager.ACTION_USB_DEVICE_DETACHED)
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        registerReceiver(
                            usbDetachReceiver,
                            filter,
                            Context.RECEIVER_NOT_EXPORTED
                        )
                    } else {
                        @Suppress("UnspecifiedRegisterReceiverFlag")
                        registerReceiver(usbDetachReceiver, filter)
                    }
                    val usbManager =
                        getSystemService(Context.USB_SERVICE) as UsbManager
                    events?.success(
                        if (usbManager.deviceList.isEmpty()) "usb_detached"
                        else "usb_attached"
                    )
                }

                override fun onCancel(arguments: Any?) {
                    try {
                        unregisterReceiver(usbDetachReceiver)
                    } catch (_: IllegalArgumentException) {
                    }
                    usbEvents = null
                }
            })

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, GNSS_STATUS_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) {
                        events?.error(
                            "GNSS_STATUS_UNAVAILABLE",
                            "Android satellite status requires Android 7.0 or later",
                            null
                        )
                        return
                    }
                    if (checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) !=
                        PackageManager.PERMISSION_GRANTED
                    ) {
                        events?.error(
                            "LOCATION_PERMISSION_REQUIRED",
                            "Precise location permission is required for GNSS satellite status",
                            null
                        )
                        return
                    }
                    try {
                        locationManager =
                            getSystemService(Context.LOCATION_SERVICE) as LocationManager
                        val callback = object : GnssStatus.Callback() {
                            override fun onSatelliteStatusChanged(status: GnssStatus) {
                                val satellites = (0 until status.satelliteCount).map { index ->
                                    mapOf(
                                        "svid" to status.getSvid(index),
                                        "constellation" to status.getConstellationType(index),
                                        "cn0DbHz" to status.getCn0DbHz(index).toDouble(),
                                        "elevationDegrees" to
                                            status.getElevationDegrees(index).toDouble(),
                                        "azimuthDegrees" to
                                            status.getAzimuthDegrees(index).toDouble(),
                                        "usedInFix" to status.usedInFix(index)
                                    )
                                }
                                events?.success(satellites)
                            }
                        }
                        gnssStatusCallback = callback
                        val registered = locationManager?.registerGnssStatusCallback(
                            callback,
                            Handler(Looper.getMainLooper())
                        ) == true
                        if (!registered) {
                            gnssStatusCallback = null
                            events?.error(
                                "GNSS_STATUS_REGISTRATION_FAILED",
                                "Android did not register the GNSS status callback",
                                null
                            )
                        }
                    } catch (e: Exception) {
                        gnssStatusCallback = null
                        locationManager = null
                        events?.error("GNSS_STATUS_FAILED", e.message, null)
                    }
                }

                override fun onCancel(arguments: Any?) {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                        gnssStatusCallback?.let { locationManager?.unregisterGnssStatusCallback(it) }
                    }
                    gnssStatusCallback = null
                    locationManager = null
                }
            })
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == VOICE_REQUEST_CODE) {
            val m = if (resultCode == RESULT_OK) data?.getStringArrayListExtra(android.speech.RecognizerIntent.EXTRA_RESULTS) else null
            pendingVoiceResult?.success(m?.firstOrNull()); pendingVoiceResult = null; return
        }
        if (requestCode != CAMERA_REQUEST_CODE) return

        val result = pendingCameraResult
        val photoUri = pendingCameraUri
        pendingCameraResult = null
        pendingCameraUri = null
        if (result == null) {
            photoUri?.let { try { contentResolver.delete(it, null, null) } catch (_: Exception) {} }
            return
        }
        if (resultCode != RESULT_OK) {
            photoUri?.let { try { contentResolver.delete(it, null, null) } catch (_: Exception) {} }
            result.success(null)
            return
        }

        val fullBytes: ByteArray? = photoUri?.let { uri ->
            try {
                contentResolver.openInputStream(uri)?.use { it.readBytes() }
            } catch (_: Exception) {
                null
            } finally {
                try { contentResolver.delete(uri, null, null) } catch (_: Exception) {}
            }
        }
        if (fullBytes != null && fullBytes.isNotEmpty()) {
            result.success(fullBytes)
            return
        }

        val bitmap = data?.extras?.get("data") as? Bitmap
        if (bitmap == null) {
            result.error("CAMERA_EMPTY", "Camera returned no image", null)
            return
        }
        val bytes = ByteArrayOutputStream().use { output ->
            bitmap.compress(Bitmap.CompressFormat.JPEG, 92, output)
            output.toByteArray()
        }
        result.success(bytes)
    }

    override fun onSensorChanged(event: SensorEvent?) {
        if (event?.sensor?.type != Sensor.TYPE_ROTATION_VECTOR) return
        SensorManager.getRotationMatrixFromVector(compassRot, event.values)
        SensorManager.getOrientation(compassRot, compassOrient)
        val heading = (Math.toDegrees(compassOrient[0].toDouble()) + 360.0) % 360.0
        compassEvents?.success(heading)
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

    /**
     * Writes [bytes] to Documents/[folder]/[name] and returns the final path.
     * API 29+: MediaStore (no permission, file survives uninstall).
     * API 21-28: plain file in the public Documents folder.
     */
    private fun savePublicFile(
        name: String,
        bytes: ByteArray,
        mime: String,
        folder: String
    ): String {
        val safe = name.replace(Regex("[\\\\/:*?\"<>|]"), "_")
        val root = if (folder == "M.F_PLUS") Environment.DIRECTORY_DOWNLOADS else Environment.DIRECTORY_DOCUMENTS
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            @Suppress("DEPRECATION")
            val dir = File(
                Environment.getExternalStoragePublicDirectory(root),
                folder
            )
            if (!dir.exists() && !dir.mkdirs()) throw IOException("Cannot create ${dir.path}")
            val out = File(dir, safe)
            out.writeBytes(bytes)
            MediaScannerConnection.scanFile(this, arrayOf(out.absolutePath), null, null)
            return out.absolutePath
        }

        val resolver = contentResolver
        val relative = "${root}/$folder/"
        val collection = MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)

        // Never truncate the only good copy: write a new row, then drop the old.
        var previous: Uri? = null
        resolver.query(
            collection,
            arrayOf(MediaStore.MediaColumns._ID),
            "${MediaStore.MediaColumns.DISPLAY_NAME}=? AND ${MediaStore.MediaColumns.RELATIVE_PATH}=?",
            arrayOf(safe, relative),
            null
        )?.use { c ->
            if (c.moveToFirst()) previous = ContentUris.withAppendedId(collection, c.getLong(0))
        }
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, safe)
            put(MediaStore.MediaColumns.MIME_TYPE, mime)
            put(MediaStore.MediaColumns.RELATIVE_PATH, relative)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val target: Uri = resolver.insert(collection, values)
            ?: throw IOException("MediaStore insert failed")
        try {
            resolver.openOutputStream(target, "wt")?.use {
                it.write(bytes)
                it.flush()
            } ?: throw IOException("openOutputStream returned null")
            resolver.update(
                target,
                ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) },
                null, null
            )
        } catch (e: Exception) {
            try {
                resolver.delete(target, null, null)
            } catch (_: Exception) {
            }
            throw e
        }
        previous?.let { old ->
            try {
                if (resolver.delete(old, null, null) > 0) {
                    resolver.update(
                        target,
                        ContentValues().apply { put(MediaStore.MediaColumns.DISPLAY_NAME, safe) },
                        null, null
                    )
                }
            } catch (_: Exception) {
                // Old file belongs to an earlier install: keep both.
            }
        }

        // Read back the final display name (MediaStore may have renamed it).
        var finalName = safe
        target.let { uri ->
            resolver.query(
                uri,
                arrayOf(MediaStore.MediaColumns.DISPLAY_NAME),
                null,
                null,
                null
            )?.use { c ->
                if (c.moveToFirst()) finalName = c.getString(0) ?: safe
            }
        }
        return "/storage/emulated/0/$relative$finalName"
    }

    override fun onPause() {
        sensorManager?.unregisterListener(this)
        super.onPause()
    }

    override fun onResume() {
        super.onResume()
        if (compassEvents != null) {
            sensorManager?.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)?.let { sensor ->
                sensorManager?.registerListener(this, sensor, SensorManager.SENSOR_DELAY_UI)
            }
        }
    }

    override fun onDestroy() {
        SurveyForegroundService.activityAlive = false
        sensorManager?.unregisterListener(this)
        compassEvents = null
        try {
            unregisterReceiver(usbDetachReceiver)
        } catch (_: IllegalArgumentException) {
        }
        usbEvents = null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            gnssStatusCallback?.let { locationManager?.unregisterGnssStatusCallback(it) }
        }
        gnssStatusCallback = null
        locationManager = null
        beeper?.release()
        beeper = null
        pendingCameraUri?.let { try { contentResolver.delete(it, null, null) } catch (_: Exception) {} }
        pendingCameraUri = null
        pendingCameraResult?.error("CAMERA_CANCELLED", "Activity was destroyed", null)
        pendingCameraResult = null
        super.onDestroy()
    }
}
