package org.orixon.app
import android.content.IntentFilter
import android.content.BroadcastReceiver
import androidx.core.content.FileProvider
import android.view.OrientationEventListener
import android.database.sqlite.SQLiteDatabase
import android.database.ContentObserver
import android.content.pm.ActivityInfo

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Color
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.media.AudioManager
import android.view.MotionEvent
import android.media.MediaMetadataRetriever
import android.media.MediaScannerConnection
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.app.PendingIntent
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.app.PictureInPictureParams
import android.util.Rational
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import android.os.StrictMode
import android.provider.MediaStore
import android.provider.Settings
import android.view.View
import android.webkit.CookieManager
import android.webkit.WebStorage
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.webkit.URLUtil
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.Inet4Address
import java.net.NetworkInterface
import java.util.concurrent.Executors

class MainActivity : FlutterActivity(), SensorEventListener {

    // === BEGIN FULL APP GYRO ENGINE ===
    private var fullAppGyroListener: OrientationEventListener? = null
    private var autoRotateObserver: ContentObserver? = null
    private var isTvInterfaceActive: Boolean = false
    private var isPlayerScreenLocked: Boolean = false
    private var lastAppliedGyroOrientation: Int = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
    private var lastGyroFlipMs: Long = 0L

    private fun loadTvInterfacePref(): Boolean {
        val prefs = getSharedPreferences("orixon_prefs", Context.MODE_PRIVATE)
        if (prefs.contains("tv_interface_mode")) {
            return prefs.getBoolean("tv_interface_mode", false)
        }
        try {
            val candidates = listOf(
                File(applicationInfo.dataDir, "app_flutter/orixon.sqlite"),
                File(applicationInfo.dataDir, "app_flutter/app_database.sqlite"),
                getDatabasePath("orixon.sqlite")
            )
            for (f in candidates) {
                if (f != null && f.exists()) {
                    val db = SQLiteDatabase.openDatabase(f.absolutePath, null, SQLiteDatabase.OPEN_READONLY)
                    val c = db.rawQuery("SELECT value FROM app_settings WHERE key IN ('Android TV interface', 'tv_interface_mode', 'Display & Interface::Android TV interface') LIMIT 1", null)
                    var res = false
                    if (c.moveToFirst()) {
                        val v = c.getString(0)?.trim()?.lowercase() ?: "false"
                        res = (v == "true" || v == "1" || v == "on")
                    }
                    c.close()
                    db.close()
                    prefs.edit().putBoolean("tv_interface_mode", res).apply()
                    return res
                }
            }
        } catch (_: Throwable) {}
        return false
    }

    private fun saveTvInterfacePref(enabled: Boolean) {
        isTvInterfaceActive = enabled
        getSharedPreferences("orixon_prefs", Context.MODE_PRIVATE)
            .edit().putBoolean("tv_interface_mode", enabled).apply()
    }

    private fun isPhoneSystemAutoRotateEnabled(): Boolean {
        return try {
            Settings.System.getInt(contentResolver, Settings.System.ACCELEROMETER_ROTATION, 0) == 1
        } catch (_: Throwable) { false }
    }

    private fun startFullAppGyroEngine() {
        isTvInterfaceActive = loadTvInterfacePref()
        applyGyroBaselineMode()

        if (autoRotateObserver == null) {
            autoRotateObserver = object : ContentObserver(mainHandler) {
                override fun onChange(selfChange: Boolean) {
                    super.onChange(selfChange)
                    applyGyroBaselineMode()
                }
            }
            try {
                contentResolver.registerContentObserver(
                    Settings.System.getUriFor(Settings.System.ACCELEROMETER_ROTATION),
                    false,
                    autoRotateObserver!!
                )
            } catch (_: Throwable) {}
        }

        if (fullAppGyroListener == null) {
            fullAppGyroListener = object : OrientationEventListener(this, SensorManager.SENSOR_DELAY_UI) {
                override fun onOrientationChanged(angle: Int) {
                    if (angle == ORIENTATION_UNKNOWN || isPlayerScreenLocked) return
                    val now = System.currentTimeMillis()
                    if (now - lastGyroFlipMs < 350L) return

                    val sysAutoOn = isPhoneSystemAutoRotateEnabled()

                    val nextOrientation = when {
                        isTvInterfaceActive -> when {
                            angle in 35..145 -> ActivityInfo.SCREEN_ORIENTATION_REVERSE_LANDSCAPE
                            angle in 215..325 -> ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
                            else -> lastAppliedGyroOrientation
                        }
                        !sysAutoOn -> when {
                            angle >= 315 || angle <= 45 -> ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
                            angle in 135..225 -> ActivityInfo.SCREEN_ORIENTATION_REVERSE_PORTRAIT
                            else -> lastAppliedGyroOrientation
                        }
                        else -> when {
                            angle >= 325 || angle <= 35 -> ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
                            angle in 55..125 -> ActivityInfo.SCREEN_ORIENTATION_REVERSE_LANDSCAPE
                            angle in 145..215 -> ActivityInfo.SCREEN_ORIENTATION_REVERSE_PORTRAIT
                            angle in 235..305 -> ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
                            else -> lastAppliedGyroOrientation
                        }
                    }

                    if (nextOrientation != ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED &&
                        nextOrientation != lastAppliedGyroOrientation) {
                        lastGyroFlipMs = now
                        lastAppliedGyroOrientation = nextOrientation
                        super@MainActivity.setRequestedOrientation(nextOrientation)
                    }
                }
            }
        }
        try {
            if (fullAppGyroListener?.canDetectOrientation() == true) {
                fullAppGyroListener?.enable()
            }
        } catch (_: Throwable) {}
    }

    private fun stopFullAppGyroEngine() {
        try { fullAppGyroListener?.disable() } catch (_: Throwable) {}
    }

    private fun cleanupGyroObservers() {
        stopFullAppGyroEngine()
        try {
            autoRotateObserver?.let { contentResolver.unregisterContentObserver(it) }
            autoRotateObserver = null
        } catch (_: Throwable) {}
    }

    private fun applyGyroBaselineMode() {
        if (isPlayerScreenLocked) return
        val sysAutoOn = isPhoneSystemAutoRotateEnabled()
        val desired = when {
            isTvInterfaceActive -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            !sysAutoOn -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
            else -> ActivityInfo.SCREEN_ORIENTATION_FULL_SENSOR
        }
        if (lastAppliedGyroOrientation != desired) {
            lastAppliedGyroOrientation = desired
            super.setRequestedOrientation(desired)
        }
    }

    override fun setRequestedOrientation(requestedOrientation: Int) {
        applyGyroBaselineMode()
    }
    // === END FULL APP GYRO ENGINE ===


    


    private var wifiLock: WifiManager.WifiLock? = null
    private var netCallback: ConnectivityManager.NetworkCallback? = null
    private var playerControlChannel: MethodChannel? = null
    private var mediaSession: MediaSession? = null
    private var noisyReceiverRegistered = false
    private val noisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) {
                notifyPlayerControl("pause")
            }
        }
    }
    private val audioFocusListener = AudioManager.OnAudioFocusChangeListener { change ->
        if (change == AudioManager.AUDIOFOCUS_LOSS ||
            change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) {
            notifyPlayerControl("audioFocusLost")
        }
    }
    private val thumbnailExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingDeleteResult: MethodChannel.Result? = null

    companion object {
        private const val CHANNEL = "com.example.orixon/local_media"
        private const val SYS_CHANNEL = "com.example.orixon/system_tools"
        private const val PLAYER_CONTROL_CHANNEL = "com.example.orixon/player_controls"
        private const val WEBX_CHANNEL = "com.example.orixon/webx"
        private const val VIDEO_PERMISSION_REQUEST = 4101
        private const val STORAGE_PERMISSION_REQUEST = 4102
        private const val MODULE_PERMISSION_REQUEST = 4103
        private const val FILE_ACCESS_REQUEST = 9203
        private const val MEDIA_DELETE_REQUEST = 9202
    }

    private var sensorManager: SensorManager? = null
    private var vrGyroActive = false
    private var vrYaw = 0.0
    private var vrPitch = 0.0
    private var lastSensorTs = 0L

    private fun hasMotionSensors(): Boolean {
        return try {
            val sm = getSystemService(Context.SENSOR_SERVICE) as? SensorManager ?: return false
            sm.getDefaultSensor(Sensor.TYPE_GYROSCOPE) != null ||
                sm.getDefaultSensor(Sensor.TYPE_GAME_ROTATION_VECTOR) != null ||
                sm.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR) != null ||
                sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) != null
        } catch (_: Throwable) {
            false
        }
    }

    private fun startVrGyroTracking() {
        try {
            if (sensorManager == null) {
                sensorManager = getSystemService(Context.SENSOR_SERVICE) as? SensorManager
            }
            val sm = sensorManager ?: return
            if (vrGyroActive) return
            vrYaw = 0.0
            vrPitch = 0.0
            lastSensorTs = 0L
            val gyro = sm.getDefaultSensor(Sensor.TYPE_GYROSCOPE)
            val rot = sm.getDefaultSensor(Sensor.TYPE_GAME_ROTATION_VECTOR)
                ?: sm.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
            val accel = sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
            if (gyro != null) sm.registerListener(this, gyro, SensorManager.SENSOR_DELAY_GAME)
            if (rot != null) sm.registerListener(this, rot, SensorManager.SENSOR_DELAY_GAME)
            if (gyro == null && rot == null && accel != null) {
                sm.registerListener(this, accel, SensorManager.SENSOR_DELAY_GAME)
            }
            vrGyroActive = true
        } catch (_: Throwable) {}
    }

    private fun stopVrGyroTracking() {
        try {
            sensorManager?.unregisterListener(this)
            vrGyroActive = false
        } catch (_: Throwable) {}
    }

    override fun onSensorChanged(event: SensorEvent?) {
        if (event == null || !vrGyroActive) return
        when (event.sensor.type) {
            Sensor.TYPE_GYROSCOPE -> {
                if (lastSensorTs != 0L) {
                    val dt = (event.timestamp - lastSensorTs) * 1e-9
                    if (dt > 0.0 && dt < 0.5) {
                        // Integrate angular velocity for smooth 360 head tracking
                        vrYaw = (vrYaw - event.values[1] * dt * 1.35).coerceIn(-1.25, 1.25)
                        vrPitch = (vrPitch + event.values[0] * dt * 1.15).coerceIn(-0.70, 0.70)
                    }
                }
                lastSensorTs = event.timestamp
            }
            Sensor.TYPE_ACCELEROMETER -> {
                val ax = event.values[0].toDouble()
                val ay = event.values[1].toDouble()
                val az = event.values[2].toDouble()
                vrPitch = (vrPitch * 0.88 + (az / 12.0).coerceIn(-0.65, 0.65) * 0.12)
                vrYaw = (vrYaw * 0.88 + (-ax / 12.0).coerceIn(-1.1, 1.1) * 0.12)
            }
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    // Support external USB / Bluetooth VR Headsets & Gyro AirMice connected to Android TV
    override fun onGenericMotionEvent(event: MotionEvent?): Boolean {
        if (vrGyroActive && event != null) {
            val rx = event.getAxisValue(MotionEvent.AXIS_RX) + event.getAxisValue(MotionEvent.AXIS_Z)
            val ry = event.getAxisValue(MotionEvent.AXIS_RY) + event.getAxisValue(MotionEvent.AXIS_RZ)
            if (Math.abs(rx) > 0.01f || Math.abs(ry) > 0.01f) {
                vrYaw = (vrYaw + rx * 0.08).coerceIn(-1.25, 1.25)
                vrPitch = (vrPitch + ry * 0.08).coerceIn(-0.70, 0.70)
            }
        }
        return super.onGenericMotionEvent(event)
    }

    private fun openUrlExternal(url: String) {
        try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
        } catch (_: Throwable) {}
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        registerNoisyReceiver()
        startFullAppGyroEngine()
        enableNetworkTurboMode()
    }

    private fun registerNoisyReceiver() {
        if (noisyReceiverRegistered) return
        try {
            val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
            if (Build.VERSION.SDK_INT >= 33) {
                registerReceiver(noisyReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("DEPRECATION")
                registerReceiver(noisyReceiver, filter)
            }
            noisyReceiverRegistered = true
        } catch (_: Throwable) {}
    }

    private fun notifyPlayerControl(action: String) {
        mainHandler.post {
            playerControlChannel?.invokeMethod(action, null)
        }
    }

    private fun requestPlaybackAudioFocus(): Boolean {
        return try {
            val am = getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return false
            @Suppress("DEPRECATION")
            am.requestAudioFocus(
                audioFocusListener,
                AudioManager.STREAM_MUSIC,
                AudioManager.AUDIOFOCUS_GAIN
            ) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        } catch (_: Throwable) { false }
    }

    private fun abandonPlaybackAudioFocus() {
        try {
            val am = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            if (am != null) {
                @Suppress("DEPRECATION")
                am.abandonAudioFocus(audioFocusListener)
            }
        } catch (_: Throwable) {}
    }

    private fun ensureMediaSession() {
        if (mediaSession != null) return
        try {
            val session = MediaSession(this, "ORIXON Media")
            session.setFlags(
                MediaSession.FLAG_HANDLES_MEDIA_BUTTONS or
                    MediaSession.FLAG_HANDLES_TRANSPORT_CONTROLS
            )
            session.setSessionActivity(
                PendingIntent.getActivity(
                    this,
                    4107,
                    Intent(this, MainActivity::class.java).apply {
                        flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                    },
                    PendingIntent.FLAG_UPDATE_CURRENT or
                        (if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0)
                )
            )
            session.setCallback(object : MediaSession.Callback() {
                override fun onPlay() = notifyPlayerControl("play")
                override fun onPause() = notifyPlayerControl("pause")
                override fun onSkipToNext() = notifyPlayerControl("next")
                override fun onSkipToPrevious() = notifyPlayerControl("previous")
            })
            session.isActive = true
            mediaSession = session
        } catch (_: Throwable) {}
    }

    private fun updateMediaSession(call: MethodCall) {
        ensureMediaSession()
        val session = mediaSession ?: return
        try {
            val title = call.argument<String>("title")?.takeIf { it.isNotBlank() } ?: "ORIXON"
            val playing = call.argument<Boolean>("playing") ?: false
            val duration = (call.argument<Number>("durationMs")?.toLong() ?: 0L).coerceAtLeast(0L)
            val position = (call.argument<Number>("positionMs")?.toLong() ?: 0L).coerceAtLeast(0L)
            session.setMetadata(
                MediaMetadata.Builder()
                    .putString(MediaMetadata.METADATA_KEY_TITLE, title)
                    .putString(MediaMetadata.METADATA_KEY_ARTIST, "ORIXON")
                    .putLong(MediaMetadata.METADATA_KEY_DURATION, duration)
                    .build()
            )
            val actions = PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or
                PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_SKIP_TO_NEXT or
                PlaybackState.ACTION_SKIP_TO_PREVIOUS
            session.setPlaybackState(
                PlaybackState.Builder()
                    .setActions(actions)
                    .setState(
                        if (playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED,
                        position,
                        if (playing) 1.0f else 0.0f
                    )
                    .build()
            )
        } catch (_: Throwable) {}
    }

    private fun releaseMediaSession() {
        try {
            mediaSession?.isActive = false
            mediaSession?.release()
        } catch (_: Throwable) {}
        mediaSession = null
    }

    override fun onResume() {
        super.onResume()
        startFullAppGyroEngine()
        enableNetworkTurboMode()
    }

    override fun onPause() {
        stopFullAppGyroEngine()
        super.onPause()
    }

    override fun onDestroy() {
        stopVrGyroTracking()
        releaseNetworkTurboMode()
        abandonPlaybackAudioFocus()
        releaseMediaSession()
        if (noisyReceiverRegistered) {
            try { unregisterReceiver(noisyReceiver) } catch (_: Throwable) {}
            noisyReceiverRegistered = false
        }
        cleanupGyroObservers()
        super.onDestroy()
    }

    private fun enableNetworkTurboMode() {
        try {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            if (wm != null && wifiLock == null) {
                val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                } else {
                    @Suppress("DEPRECATION")
                    WifiManager.WIFI_MODE_FULL_HIGH_PERF
                }
                wifiLock = wm.createWifiLock(mode, "Orixon:NetworkTurboLock").apply {
                    setReferenceCounted(false)
                    acquire()
                }
            }
        } catch (_: Throwable) {}

        try {
            val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            if (cm != null && netCallback == null) {
                val req = NetworkRequest.Builder()
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED)
                    .addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
                    .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                    .build()
                val cb = object : ConnectivityManager.NetworkCallback() {
                    override fun onAvailable(network: Network) {
                        try { cm.reportNetworkConnectivity(network, true) } catch (_: Throwable) {}
                    }
                }
                netCallback = cb
                cm.requestNetwork(req, cb)
            }
        } catch (_: Throwable) {}
    }

    private fun releaseNetworkTurboMode() {
        try {
            wifiLock?.let { if (it.isHeld) it.release() }
            wifiLock = null
        } catch (_: Throwable) {}
        try {
            val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            netCallback?.let { cm?.unregisterNetworkCallback(it) }
            netCallback = null
        } catch (_: Throwable) {}
    }

    private fun webXCacheDirectory(): File =
        File(applicationInfo.dataDir, "app_webview/Default/Cache")

    private fun directorySize(directory: File): Long {
        if (!directory.exists()) return 0L
        if (directory.isFile) return directory.length()
        return directory.listFiles()?.sumOf { child ->
            if (child.isDirectory) directorySize(child) else child.length()
        } ?: 0L
    }

    private fun scanMediaFile(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")
        if (path.isNullOrBlank()) {
            result.error("INVALID_PATH", "A saved file path is required.", null)
            return
        }
        val file = File(path)
        if (!file.isFile) {
            result.success(false)
            return
        }
        try {
            MediaScannerConnection.scanFile(
                applicationContext,
                arrayOf(file.absolutePath),
                null
            ) { _, _ -> }
            result.success(true)
        } catch (_: Throwable) {
            result.success(false)
        }
    }

    private fun getVideoThumbnail(call: MethodCall, result: MethodChannel.Result) {
        val uriValue = call.argument<String>("uri")
        if (uriValue.isNullOrBlank()) {
            result.error("INVALID_URI", "Video URI is required.", null)
            return
        }
        val width = (call.argument<Int>("maxWidth") ?: 320).coerceIn(64, 1280)
        val height = (call.argument<Int>("maxHeight") ?: 180).coerceIn(64, 1280)
        val timeMs = (call.argument<Number>("timeMs")?.toLong() ?: -1L)
        val timeUs = if (timeMs >= 0L) timeMs * 1000L else -1L

        thumbnailExecutor.execute {
            var retriever: MediaMetadataRetriever? = null
            var bitmap: Bitmap? = null
            try {
                retriever = MediaMetadataRetriever()
                if (uriValue.startsWith("content://")) {
                    retriever.setDataSource(this@MainActivity, Uri.parse(uriValue))
                } else {
                    val cleanPath = uriValue.removePrefix("file://")
                    retriever.setDataSource(cleanPath)
                }
                val option = if (timeUs >= 0L) MediaMetadataRetriever.OPTION_CLOSEST else MediaMetadataRetriever.OPTION_CLOSEST_SYNC
                val frame = if (Build.VERSION.SDK_INT >= 27) {
                    retriever.getScaledFrameAtTime(timeUs, option, width, height)
                } else {
                    retriever.getFrameAtTime(timeUs, option)
                } ?: throw IllegalStateException("No video frame")
                bitmap = frame
                val bytes = ByteArrayOutputStream().use { out ->
                    bitmap.compress(Bitmap.CompressFormat.JPEG, 72, out)
                    out.toByteArray()
                }
                mainHandler.post { result.success(bytes) }
            } catch (e: Exception) {
                mainHandler.post { result.error("THUMBNAIL_FAILED", e.message, null) }
            } finally {
                bitmap?.recycle()
                try { retriever?.release() } catch (_: Exception) {}
            }
        }
    }

    private fun requestVideoPermission(result: MethodChannel.Result) {
        if (hasVideoPermission()) {
            result.success(true)
            return
        }
        pendingPermissionResult = result
        val perms = when {
            Build.VERSION.SDK_INT >= 34 -> arrayOf(Manifest.permission.READ_MEDIA_VIDEO, Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
            Build.VERSION.SDK_INT >= 33 -> arrayOf(Manifest.permission.READ_MEDIA_VIDEO)
            else -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
        requestPermissions(perms, VIDEO_PERMISSION_REQUEST)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        when (requestCode) {
            VIDEO_PERMISSION_REQUEST -> {
                pendingPermissionResult?.success(hasVideoPermission())
                pendingPermissionResult = null
            }
            STORAGE_PERMISSION_REQUEST -> {
                pendingPermissionResult?.success(hasAllFilesPermission())
                pendingPermissionResult = null
            }
            MODULE_PERMISSION_REQUEST -> {
                val granted = Build.VERSION.SDK_INT < 33 ||
                    checkSelfPermission(Manifest.permission.NEARBY_WIFI_DEVICES) == PackageManager.PERMISSION_GRANTED
                pendingPermissionResult?.success(granted)
                pendingPermissionResult = null
            }
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        when (requestCode) {
            FILE_ACCESS_REQUEST -> {
                pendingPermissionResult?.success(hasAllFilesPermission())
                pendingPermissionResult = null
            }
            MEDIA_DELETE_REQUEST -> {
                pendingDeleteResult?.success(resultCode == android.app.Activity.RESULT_OK)
                pendingDeleteResult = null
            }
        }
    }

    private fun requestModulePermission(module: String, result: MethodChannel.Result) {
        when (module.lowercase()) {
            "media", "media hub" -> requestVideoPermission(result)
            "file", "file hub" -> {
                if (hasAllFilesPermission()) {
                    result.success(true)
                } else {
                    pendingPermissionResult = result
                    requestAllFilesPermission()
                }
            }
            "share", "share hub" -> {
                if (Build.VERSION.SDK_INT >= 33 &&
                    checkSelfPermission(Manifest.permission.NEARBY_WIFI_DEVICES) != PackageManager.PERMISSION_GRANTED
                ) {
                    pendingPermissionResult = result
                    requestPermissions(
                        arrayOf(Manifest.permission.NEARBY_WIFI_DEVICES),
                        MODULE_PERMISSION_REQUEST
                    )
                } else {
                    result.success(true)
                }
            }
            else -> result.error("UNKNOWN_MODULE", "Unknown permission module.", null)
        }
    }

    private fun queryInternalVideos(): List<Map<String, Any?>> {
        if (!hasVideoPermission()) throw SecurityException("Permission denied")
        val projection = arrayOf(
            MediaStore.Video.Media._ID,
            MediaStore.Video.Media.DISPLAY_NAME,
            MediaStore.Video.Media.MIME_TYPE,
            MediaStore.Video.Media.SIZE,
            MediaStore.Video.Media.DATE_MODIFIED,
            MediaStore.Video.Media.DURATION,
            MediaStore.Video.Media.BUCKET_DISPLAY_NAME,
            MediaStore.Video.Media.RELATIVE_PATH
        )
        val videos = mutableListOf<Map<String, Any?>>()
        val col = MediaStore.Video.Media.EXTERNAL_CONTENT_URI
        contentResolver.query(col, projection, null, null, "${MediaStore.Video.Media.DATE_MODIFIED} DESC")?.use { c ->
            val idCol = c.getColumnIndexOrThrow(MediaStore.Video.Media._ID)
            val nameCol = c.getColumnIndexOrThrow(MediaStore.Video.Media.DISPLAY_NAME)
            val mimeCol = c.getColumnIndexOrThrow(MediaStore.Video.Media.MIME_TYPE)
            val sizeCol = c.getColumnIndexOrThrow(MediaStore.Video.Media.SIZE)
            val modCol = c.getColumnIndexOrThrow(MediaStore.Video.Media.DATE_MODIFIED)
            val durCol = c.getColumnIndexOrThrow(MediaStore.Video.Media.DURATION)
            val bucketCol = c.getColumnIndexOrThrow(MediaStore.Video.Media.BUCKET_DISPLAY_NAME)
            val pathCol = c.getColumnIndexOrThrow(MediaStore.Video.Media.RELATIVE_PATH)
            while (c.moveToNext()) {
                val id = c.getLong(idCol)
                videos.add(mapOf(
                    "uri" to Uri.withAppendedPath(col, id.toString()).toString(),
                    "fileName" to c.getString(nameCol),
                    "mimeType" to c.getString(mimeCol),
                    "sizeBytes" to c.getLong(sizeCol),
                    "dateModified" to c.getLong(modCol),
                    "durationMs" to c.getLong(durCol),
                    "folderName" to (c.getString(pathCol) ?: c.getString(bucketCol) ?: "")
                ))
            }
        }
        return videos
    }

    private fun hasVideoPermission(): Boolean = when {
        Build.VERSION.SDK_INT >= 34 ->
            checkSelfPermission(Manifest.permission.READ_MEDIA_VIDEO) == PackageManager.PERMISSION_GRANTED ||
            checkSelfPermission(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED) == PackageManager.PERMISSION_GRANTED
        Build.VERSION.SDK_INT >= 33 ->
            checkSelfPermission(Manifest.permission.READ_MEDIA_VIDEO) == PackageManager.PERMISSION_GRANTED
        else ->
            checkSelfPermission(Manifest.permission.READ_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED
    }

    private fun hasAllFilesPermission(): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) Environment.isExternalStorageManager()
        else checkSelfPermission(Manifest.permission.READ_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED

    private fun requestAllFilesPermission() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                startActivityForResult(
                    Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.parse("package:$packageName")),
                    FILE_ACCESS_REQUEST
                )
            } catch (_: Exception) {
                try {
                    startActivityForResult(
                        Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION),
                        FILE_ACCESS_REQUEST
                    )
                } catch (error: Exception) {
                    pendingPermissionResult?.error("FILE_ACCESS_SETTINGS", error.message, null)
                    pendingPermissionResult = null
                }
            }
        } else {
            requestPermissions(
                arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE, Manifest.permission.WRITE_EXTERNAL_STORAGE),
                STORAGE_PERMISSION_REQUEST
            )
        }
    }

    private fun getStorageRoots(): List<Map<String, Any>> {
        val list = mutableListOf<Map<String, Any>>()
        val seen = mutableSetOf<String>()
        fun addVol(label: String, dir: File?) {
            if (dir == null || !dir.exists()) return
            val can = try { dir.canonicalPath } catch (_: Exception) { dir.absolutePath }
            if (!seen.add(can)) return
            try {
                val st = StatFs(dir.absolutePath)
                list.add(mapOf("name" to label, "path" to dir.absolutePath, "totalBytes" to st.totalBytes, "freeBytes" to st.availableBytes))
            } catch (_: Exception) {}
        }
        addVol("Internal Storage", Environment.getExternalStorageDirectory())
        val extDirs = getExternalFilesDirs(null)
        for (i in extDirs.indices) {
            val root = extDirs[i]?.parentFile?.parentFile?.parentFile?.parentFile
            if (root != null && root.exists()) addVol(if (i == 0) "Internal Storage" else "USB / SD Drive $i", root)
        }
        return list
    }

    private fun getRealStorageStats(): Map<String, Long> {
        val stats = StatFs(Environment.getExternalStorageDirectory().absolutePath)
        val total = stats.totalBytes
        val available = stats.availableBytes
        return mapOf(
            "totalBytes" to total,
            "availableBytes" to available,
            "usedBytes" to (total - available).coerceAtLeast(0L)
        )
    }

    private fun getLocalWifiIp(): String? {
        return try {
            val interfaces = NetworkInterface.getNetworkInterfaces()?.toList().orEmpty()
            val ordered = interfaces.sortedBy {
                when {
                    it.name.startsWith("wlan", true) -> 0
                    it.name.startsWith("wifi", true) -> 1
                    it.name.startsWith("eth", true) -> 2
                    else -> 3
                }
            }
            ordered.asSequence()
                .filter { it.isUp && !it.isLoopback }
                .flatMap { it.inetAddresses.toList().asSequence() }
                .filterIsInstance<Inet4Address>()
                .firstOrNull { !it.isLoopbackAddress && !it.isLinkLocalAddress }
                ?.hostAddress
        } catch (_: Exception) {
            null
        }
    }

    private fun openHotspotSettings() {
        val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            Intent(Settings.Panel.ACTION_WIFI)
        } else {
            Intent(Settings.ACTION_WIFI_SETTINGS)
        }
        startActivity(intent)
    }

    private fun deleteMediaUri(uriOrPath: String, result: MethodChannel.Result) {
        if (uriOrPath.isBlank()) {
            result.success(false)
            return
        }
        try {
            if (uriOrPath.startsWith("content://")) {
                val uri = Uri.parse(uriOrPath)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    pendingDeleteResult = result
                    val request = MediaStore.createDeleteRequest(contentResolver, listOf(uri))
                    startIntentSenderForResult(
                        request.intentSender,
                        MEDIA_DELETE_REQUEST,
                        null,
                        0,
                        0,
                        0
                    )
                } else {
                    result.success(contentResolver.delete(uri, null, null) > 0)
                }
            } else {
                val file = File(uriOrPath.removePrefix("file://"))
                result.success(file.exists() && file.delete())
            }
        } catch (error: Exception) {
            pendingDeleteResult = null
            result.error("DELETE_FAILED", error.message, null)
        }
    }

    private fun shareFilesNative(paths: List<String>) {
        if (paths.isEmpty()) return
        // Uses AndroidX FileProvider
        val uris = ArrayList<Uri>()
        for (p in paths) {
            if (p.startsWith("content://")) {
                uris.add(Uri.parse(p))
            } else {
                val f = File(p.removePrefix("file://"))
                if (f.exists()) {
                    try {
                        uris.add(FileProvider.getUriForFile(this@MainActivity, "$packageName.fileprovider", f))
                    } catch (_: Exception) {
                        // Never fall back to exposed file:// URIs.
                    }
                }
            }
        }
        if (uris.isEmpty()) return
        val sendIntent = if (uris.size == 1) {
            Intent(Intent.ACTION_SEND).apply {
                type = "*/*"
                putExtra(Intent.EXTRA_STREAM, uris[0])
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
        } else {
            Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                type = "*/*"
                putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
        }
        startActivity(
            Intent.createChooser(sendIntent, "Send via ORIXON Share")
                .apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
        )
    }

    private fun openFileExternal(path: String, mimeType: String?) {
        val f = File(path)
        if (!f.exists()) return
        val isApk = path.endsWith(".apk", ignoreCase = true) ||
            mimeType == "application/vnd.android.package-archive"
        if (isApk) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !packageManager.canRequestPackageInstalls()) {
                try {
                    val permIntent = Intent(
                        android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.parse("package:$packageName")
                    ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
                    startActivity(permIntent)
                } catch (_: Throwable) {}
                return
            }
            val apkUri = try {
                FileProvider.getUriForFile(this@MainActivity, "$packageName.fileprovider", f)
            } catch (error: Exception) {
                throw IllegalStateException("Unable to create a secure file share URI.", error)
            }
            val installIntent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(apkUri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            try {
                startActivity(installIntent)
            } catch (_: Throwable) {}
            return
        }
        val uri = FileProvider.getUriForFile(
            this@MainActivity,
            "$packageName.fileprovider",
            f
        )
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mimeType ?: "*/*")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        startActivity(Intent.createChooser(intent, "Open with"))
    }

    private fun getNetworkStatus(): String {
        val cm = getSystemService(ConnectivityManager::class.java)
        val net = cm.activeNetwork ?: return "offline"
        val cap = cm.getNetworkCapabilities(net) ?: return "offline"
        if (!cap.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) return "offline"
        return when {
            cap.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            cap.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            cap.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "mobile"
            else -> "offline"
        }
    }

    private var autoPipArmed: Boolean = false

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (autoPipArmed && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !isInPictureInPictureMode) {
            try {
                val params = PictureInPictureParams.Builder()
                    .setAspectRatio(Rational(16, 9))
                    .build()
                enterPictureInPictureMode(params)
            } catch (_: Throwable) {}
        }
    }

    private var pendingExternalFile: String? = null
    private var orixonIntentChannel: MethodChannel? = null

    private fun handleIncomingIntent(intent: Intent?) {
        if (intent == null) return
        val action = intent.action ?: return
        var uri: Uri? = null
        if (action == Intent.ACTION_VIEW) {
            uri = intent.data
        } else if (action == Intent.ACTION_SEND) {
            uri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(Intent.EXTRA_STREAM)
            }
            if (uri == null) {
                val txt = intent.getStringExtra(Intent.EXTRA_TEXT)
                if (!txt.isNullOrBlank() && (txt.startsWith("http://") || txt.startsWith("https://"))) {
                    uri = Uri.parse(txt.trim())
                }
            }
        } else if (action == Intent.ACTION_SEND_MULTIPLE) {
            val list = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
            }
            if (!list.isNullOrEmpty()) uri = list[0]
        }
        if (uri == null) return
        val resolved = resolveIncomingUriToPath(uri) ?: return
        if (resolved.endsWith(".apk", ignoreCase = true)) {
            openFileExternal(resolved, "application/vnd.android.package-archive")
            return
        }
        pendingExternalFile = resolved
        try {
            orixonIntentChannel?.invokeMethod("onExternalFile", resolved)
        } catch (_: Throwable) {}
    }

    private fun resolveIncomingUriToPath(uri: Uri): String? {
        return try {
            val scheme = uri.scheme?.lowercase() ?: ""
            if (scheme == "http" || scheme == "https") {
                if (uri.host.isNullOrBlank() || !uri.userInfo.isNullOrEmpty()) null else uri.toString()
            } else if (scheme == "file") {
                uri.path
            } else if (scheme == "content") {
                var displayName = "orixon_media_${System.currentTimeMillis()}"
                contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val idx = cursor.getColumnIndex(android.provider.OpenableColumns.DISPLAY_NAME)
                        if (idx >= 0) {
                            val name = cursor.getString(idx)
                            if (!name.isNullOrBlank()) displayName = name
                        }
                    }
                }
                val safeBase = displayName
                    .replace(Regex("[^A-Za-z0-9._ -]"), "_")
                    .trim()
                    .take(180)
                    .let { if (it.isBlank() || it == "." || it == "..") "orixon_media_${System.currentTimeMillis()}" else it }
                val dir = File(cacheDir, "orixon_incoming").apply { mkdirs() }
                var outFile = File(dir, safeBase)
                var suffix = 1
                while (outFile.exists()) {
                    val dot = safeBase.lastIndexOf('.')
                    val stem = if (dot > 0) safeBase.substring(0, dot) else safeBase
                    val ext = if (dot > 0) safeBase.substring(dot) else ""
                    outFile = File(dir, "$stem ($suffix)$ext")
                    suffix++
                }
                val input = contentResolver.openInputStream(uri) ?: return null
                var copied = 0L
                try {
                    outFile.outputStream().use { output ->
                        input.use { source ->
                            val buffer = ByteArray(64 * 1024)
                            while (true) {
                                val count = source.read(buffer)
                                if (count < 0) break
                                copied += count
                                if (copied > 256L * 1024L * 1024L) {
                                    throw IllegalStateException("Shared file exceeds the 256 MB import limit.")
                                }
                                output.write(buffer, 0, count)
                            }
                        }
                    }
                    if (copied > 0L) outFile.absolutePath else {
                        outFile.delete()
                        null
                    }
                } catch (error: Throwable) {
                    outFile.delete()
                    throw error
                }
            } else {
                null
            }
        } catch (_: Throwable) {
            null
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingIntent(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        orixonIntentChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "org.orixon.app/intents")
        orixonIntentChannel?.setMethodCallHandler { call, result ->
            if (call.method == "getPendingExternalFile") {
                val p = pendingExternalFile
                pendingExternalFile = null
                result.success(p)
            } else {
                result.notImplemented()
            }
        }
        handleIncomingIntent(intent)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        playerControlChannel = MethodChannel(messenger, PLAYER_CONTROL_CHANNEL)
        playerControlChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "requestAudioFocus" -> result.success(requestPlaybackAudioFocus())
                "abandonAudioFocus" -> {
                    abandonPlaybackAudioFocus()
                    result.success(true)
                }
                "updateMediaSession" -> {
                    updateMediaSession(call)
                    result.success(true)
                }
                "releaseMediaSession" -> {
                    releaseMediaSession()
                    abandonPlaybackAudioFocus()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "ping" -> result.success(true)
                "hasVideoPermission" -> result.success(hasVideoPermission())
                "requestVideoPermission" -> requestVideoPermission(result)
                "getVideoThumbnail" -> getVideoThumbnail(call, result)
                "scanMediaFile" -> scanMediaFile(call, result)
                "getNetworkStatus" -> result.success(getNetworkStatus())
                "scanVideos" -> try { result.success(queryInternalVideos()) } catch (e: Exception) { result.error("SCAN_FAILED", e.message, null) }
                else -> result.notImplemented()
            }
        }

        MethodChannel(messenger, SYS_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getWebXCacheBytes" -> result.success(webXCacheDirectory().let { directorySize(it) })
                "clearWebXCache" -> {
                    try {
                        val active = WebxViewHolder.activeWebView
                        if (active != null) {
                            active.clearBrowsingData {
                                webXCacheDirectory().deleteRecursively()
                                result.success(true)
                            }
                        } else {
                            webXCacheDirectory().deleteRecursively()
                            result.success(true)
                        }
                    } catch (_: Throwable) {
                        result.success(false)
                    }
                }
                "hasMotionSensors" -> result.success(hasMotionSensors())
                "startVrGyro" -> {
                    startVrGyroTracking()
                    result.success(true)
                }
                "stopVrGyro" -> {
                    stopVrGyroTracking()
                    result.success(true)
                }
                "getVrGyroAngles" -> {
                    result.success(mapOf("yaw" to vrYaw, "pitch" to vrPitch))
                }
                "openUrlExternal" -> {
                    val u = call.argument<String>("url") ?: "https://skramjanali.github.io/orixon"
                    openUrlExternal(u)
                    result.success(true)
                }
                "getDeviceVolumePercent" -> {
                    val pct = try {
                        val am = applicationContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                        if (am != null) {
                            val maxVol = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
                            val curVol = am.getStreamVolume(AudioManager.STREAM_MUSIC)
                            (curVol.toDouble() / maxVol.toDouble()) * 100.0
                        } else null
                    } catch (_: Throwable) { null }
                    result.success(pct)
                }
                "setDeviceVolumePercent" -> {
                    val pct = (call.argument<Number>("percent")?.toDouble() ?: 75.0).coerceIn(0.0, 100.0)
                    try {
                        val am = applicationContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                        if (am != null) {
                            if (pct > 0.0 && Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                                try { am.adjustStreamVolume(AudioManager.STREAM_MUSIC, AudioManager.ADJUST_UNMUTE, 0) } catch (_: Throwable) {}
                            }
                            val maxVol = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
                            val targetVol = Math.round((pct / 100.0) * maxVol.toDouble()).toInt().coerceIn(0, maxVol)
                            am.setStreamVolume(AudioManager.STREAM_MUSIC, targetVol, 0)
                        }
                    } catch (_: Throwable) {}
                    result.success(true)
                }
                "setAutoPipArmed" -> {
                    autoPipArmed = (call.arguments as? Boolean) ?: false
                    result.success(true)
                }
                "enterPipMode" -> {
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            val params = PictureInPictureParams.Builder()
                                .setAspectRatio(Rational(16, 9))
                                .build()
                            val ok = enterPictureInPictureMode(params)
                            result.success(ok)
                        } else {
                            result.success(false)
                        }
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                "getHdrDisplayCapabilities" -> {
                    val hdrInfo = try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                            val caps = window.decorView.display?.hdrCapabilities
                            mapOf(
                                "supported" to (caps?.supportedHdrTypes?.isNotEmpty() == true),
                                "types" to (caps?.supportedHdrTypes?.toList() ?: emptyList<Int>()),
                                "desiredMaxLuminance" to (caps?.desiredMaxLuminance ?: 0.0f),
                                "desiredMaxAverageLuminance" to (caps?.desiredMaxAverageLuminance ?: 0.0f),
                                "desiredMinLuminance" to (caps?.desiredMinLuminance ?: 0.0f)
                            )
                        } else {
                            mapOf("supported" to false, "types" to emptyList<Int>())
                        }
                    } catch (_: Throwable) {
                        mapOf("supported" to false, "types" to emptyList<Int>())
                    }
                    result.success(hdrInfo)
                }
                "getWindowBrightness" -> {
                    val brightness = try {
                        val value = window.attributes.screenBrightness
                        if (value >= 0f) (value * 100.0f).toDouble() else 100.0
                    } catch (_: Throwable) { 100.0 }
                    result.success(brightness)
                }
                "setWindowBrightness" -> {
                    val b = (call.argument<Number>("brightness")?.toFloat() ?: -1.0f)
                    mainHandler.post {
                        try {
                            val lp = window.attributes
                            lp.screenBrightness = if (b < 0f) -1.0f else b.coerceIn(0.01f, 1.0f)
                            window.attributes = lp
                        } catch (_: Throwable) {}
                    }
                    result.success(true)
                }
                "deleteMediaUri" -> deleteMediaUri(call.argument<String>("uri") ?: "", result)
                "setScreenLocked", "setPlayerScreenLocked" -> {
                    isPlayerScreenLocked = call.argument<Boolean>("locked") ?: false
                    result.success(true)
                }
                "setTvInterfaceMode" -> { saveTvInterfacePref(call.argument<Boolean>("enabled") ?: false); applyGyroBaselineMode(); result.success(true) }
                "requestModulePermission" -> requestModulePermission(call.argument<String>("module") ?: "", result)
                "getRealStorageStats" -> result.success(getRealStorageStats())
                "getLocalWifiIp" -> result.success(getLocalWifiIp())
                "openHotspotSettings" -> {
                    try { openHotspotSettings(); result.success(true) }
                    catch (error: Exception) { result.error("HOTSPOT_SETTINGS", error.message, null) }
                }
                "hasAllFilesPermission" -> result.success(hasAllFilesPermission())
                "requestAllFilesPermission" -> { requestAllFilesPermission(); result.success(true) }
                "getStorageRoots" -> result.success(getStorageRoots())
                "shareFiles" -> {
                    val paths = (call.argument<List<*>>("paths"))?.map { it.toString() } ?: emptyList()
                    shareFilesNative(paths)
                    result.success(true)
                }
                "shareFileExternal" -> {
                    val paths = (call.argument<List<*>>("paths"))?.map { it.toString() }
                        ?: listOfNotNull(call.argument<String>("path"))
                    shareFilesNative(paths)
                    result.success(true)
                }
                "openFileExternal" -> {
                    try {
                        openFileExternal(call.argument<String>("path") ?: "", call.argument<String>("mimeType"))
                        result.success(true)
                    } catch (error: Exception) {
                        result.error("OPEN_FILE_FAILED", error.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        val webxChannel = MethodChannel(messenger, WEBX_CHANNEL)
        WebxViewHolder.attachChannel(webxChannel)
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "orixon/webx_webview",
            OrixonWebxFactory(messenger, mainHandler)
        )
    }
}

object WebxViewHolder {
    var activeWebView: OrixonWebxPlatformView? = null
    var channel: MethodChannel? = null

    fun attachChannel(ch: MethodChannel) {
        channel = ch
        ch.setMethodCallHandler { call, result ->
            val view = activeWebView
            if (view == null) {
                result.success(null)
                return@setMethodCallHandler
            }
            when (call.method) {
                "loadUrl" -> { view.loadUrl(call.argument<String>("url") ?: "https://duckduckgo.com"); result.success(true) }
                "goBack" -> { view.goBack(); result.success(true) }
                "goForward" -> { view.goForward(); result.success(true) }
                "reload" -> { view.reload(); result.success(true) }
                "setAdBlock" -> { view.adBlockEnabled = call.argument<Boolean>("enabled") ?: true; result.success(true) }
                "setDesktopMode" -> { view.setDesktopMode(call.argument<Boolean>("desktop") ?: false); result.success(true) }
                "clearCache" -> view.clearBrowsingData { result.success(true) }
                "evalJs" -> view.evaluateJs(call.argument<String>("script") ?: "") { value ->
                    result.success(value)
                }
                "clickAt" -> {
                    val x = (call.argument<Double>("x") ?: 0.0).toFloat()
                    val y = (call.argument<Double>("y") ?: 0.0).toFloat()
                    view.simulateClick(x, y)
                    result.success(true)
                }
                "scrollBy" -> {
                    view.scrollBy(call.argument<Int>("dx") ?: 0, call.argument<Int>("dy") ?: 0)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }
}

class OrixonWebxFactory(
    private val messenger: BinaryMessenger,
    private val mainHandler: Handler
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as? Map<*, *>
        val initialUrl = (params?.get("initialUrl") as? String) ?: "https://duckduckgo.com"
        val adBlock = (params?.get("adBlock") as? Boolean) ?: true
        val view = OrixonWebxPlatformView(context, mainHandler, initialUrl, adBlock)
        WebxViewHolder.activeWebView = view
        return view
    }
}

@SuppressLint("SetJavaScriptEnabled")
class OrixonWebxPlatformView(
    context: Context,
    private val mainHandler: Handler,
    initialUrl: String,
    var adBlockEnabled: Boolean
) : PlatformView {

    private val webView: WebView = WebView(context)
    private val adDomains = listOf(
        "doubleclick.net", "googlesyndication.com", "googleadservices.com",
        "popads.net", "popcash.net", "exoclick.com", "propellerads.com",
        "adsterra.com", "juicyads.com", "clickadu.com", "hilltopads.net"
    )

    init {
        webView.setBackgroundColor(Color.parseColor("#080E1A"))
        CookieManager.getInstance().setAcceptCookie(true)
        CookieManager.getInstance().setAcceptThirdPartyCookies(webView, false)

        webView.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            databaseEnabled = false
            mediaPlaybackRequiresUserGesture = true
            allowFileAccess = false
            allowContentAccess = false
            allowFileAccessFromFileURLs = false
            allowUniversalAccessFromFileURLs = false
            loadsImagesAutomatically = true
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                safeBrowsingEnabled = true
            }
            useWideViewPort = true
            loadWithOverviewMode = true
            builtInZoomControls = true
            displayZoomControls = false
            setSupportMultipleWindows(false)
            userAgentString = "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"
        }

        webView.webChromeClient = object : WebChromeClient() {
            override fun onProgressChanged(view: WebView?, newProgress: Int) {
                mainHandler.post { WebxViewHolder.channel?.invokeMethod("onProgress", mapOf("progress" to newProgress)) }
            }
            override fun onReceivedTitle(view: WebView?, title: String?) {
                mainHandler.post { WebxViewHolder.channel?.invokeMethod("onTitleChanged", mapOf("title" to (title ?: ""), "url" to (view?.url ?: ""))) }
            }
        }

        webView.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(
                view: WebView?,
                request: WebResourceRequest?
            ): Boolean {
                val target = request?.url ?: return true
                val scheme = target.scheme?.lowercase()
                // The browser must never navigate to file:, content:, javascript:, or app-specific schemes.
                return scheme != "https" && scheme != "http" ||
                    target.host.isNullOrBlank() || !target.userInfo.isNullOrEmpty()
            }

            override fun onPageStarted(view: WebView?, url: String?, favicon: Bitmap?) {
                super.onPageStarted(view, url, favicon)
                mainHandler.post { WebxViewHolder.channel?.invokeMethod("onPageStarted", mapOf("url" to (url ?: ""))) }
            }
            override fun onPageFinished(view: WebView?, url: String?) {
                super.onPageFinished(view, url)
                mainHandler.post { WebxViewHolder.channel?.invokeMethod("onPageFinished", mapOf("url" to (url ?: ""), "title" to (view?.title ?: ""))) }
            }
            override fun shouldInterceptRequest(view: WebView?, request: WebResourceRequest?): WebResourceResponse? {
                val host = request?.url?.host?.lowercase() ?: return null
                val isAdHost = adDomains.any { host == it || host.endsWith(".$it") }
                if (adBlockEnabled && isAdHost) {
                    return WebResourceResponse("text/plain", "utf-8", ByteArrayInputStream(ByteArray(0)))
                }
                return super.shouldInterceptRequest(view, request)
            }
        }

        webView.setDownloadListener { url, userAgent, contentDisposition, mimeType, contentLength ->
            mainHandler.post {
                val downloadUrl = url ?: return@post
                WebxViewHolder.channel?.invokeMethod("onDownloadStart", mapOf(
                    "url" to downloadUrl,
                    "fileName" to URLUtil.guessFileName(downloadUrl, contentDisposition ?: "", mimeType ?: ""),
                    "userAgent" to (userAgent ?: ""),
                    "mimeType" to (mimeType ?: ""),
                    "contentLength" to contentLength
                ))
            }
        }

        loadUrl(initialUrl)
    }

    fun loadUrl(url: String) {
        val target = try { Uri.parse(url) } catch (_: Exception) { null }
        val scheme = target?.scheme?.lowercase()
        if (target != null &&
            (scheme == "https" || scheme == "http") &&
            !target.host.isNullOrBlank() &&
            target.userInfo.isNullOrEmpty()) {
            webView.loadUrl(target.toString())
        }
    }
    fun goBack() { if (webView.canGoBack()) webView.goBack() }
    fun goForward() { if (webView.canGoForward()) webView.goForward() }
    fun reload() = webView.reload()

    fun setDesktopMode(desktop: Boolean) {
        webView.settings.userAgentString = if (desktop) {
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        } else {
            "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"
        }
        webView.reload()
    }

    fun evaluateJs(script: String, callback: (String?) -> Unit) {
        webView.evaluateJavascript(script) { value -> callback(value) }
    }

    fun clearBrowsingData(callback: () -> Unit) {
        webView.post {
            webView.stopLoading()
            webView.clearCache(true)
            webView.clearHistory()
            webView.clearFormData()
            webView.clearSslPreferences()
            WebStorage.getInstance().deleteAllData()
            CookieManager.getInstance().removeAllCookies {
                CookieManager.getInstance().flush()
                callback()
            }
        }
    }

    fun simulateClick(x: Float, y: Float) {
        webView.evaluateJavascript("(function(){var e=document.elementFromPoint($x,$y);if(e){e.focus();e.click();}})();", null)
    }

    fun scrollBy(dx: Int, dy: Int) = webView.scrollBy(dx, dy)
    override fun getView(): View = webView
    override fun dispose() {
        if (WebxViewHolder.activeWebView === this) WebxViewHolder.activeWebView = null
        webView.destroy()
    }
}
