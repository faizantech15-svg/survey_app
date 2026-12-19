package __PACKAGE__

import android.Manifest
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
import android.net.Uri
import android.os.Build
import android.hardware.usb.UsbManager
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import java.io.ByteArrayOutputStream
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
        private const val CAMERA_REQUEST_CODE = 4102
    }

    private var pendingCameraResult: MethodChannel.Result? = null
    private var compassEvents: EventChannel.EventSink? = null
    private var sensorManager: SensorManager? = null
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

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        val title = call.argument<String>("title") ?: "M.F PLUS RTK Survey"
                        val text = call.argument<String>("text")
                            ?: "GNSS / CORS running in background"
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
                                val intent = Intent(
                                    Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                                    Uri.parse("package:$packageName")
                                )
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
                                try {
                                    @Suppress("DEPRECATION")
                                    startActivityForResult(intent, CAMERA_REQUEST_CODE)
                                } catch (e: Exception) {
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
                                val exifClass = Class.forName("android.media.ExifInterface")
                                val exif = exifClass
                                    .getConstructor(String::class.java)
                                    .newInstance(path)
                                exifClass
                                    .getMethod("setLatLong", DoubleArray::class.java)
                                    .invoke(exif, doubleArrayOf(latitude, longitude))
                                exifClass.getMethod("saveAttributes").invoke(exif)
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
        if (requestCode != CAMERA_REQUEST_CODE) return

        val result = pendingCameraResult
        pendingCameraResult = null
        if (result == null) return
        if (resultCode != RESULT_OK) {
            result.success(null)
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
        val rotation = FloatArray(9)
        val orientation = FloatArray(3)
        SensorManager.getRotationMatrixFromVector(rotation, event.values)
        SensorManager.getOrientation(rotation, orientation)
        val heading = (Math.toDegrees(orientation[0].toDouble()) + 360.0) % 360.0
        compassEvents?.success(heading)
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

    override fun onDestroy() {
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
        pendingCameraResult?.error("CAMERA_CANCELLED", "Activity was destroyed", null)
        pendingCameraResult = null
        super.onDestroy()
    }
}
