package org.localshare.localshare

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ComponentName
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.BitmapDrawable
import android.graphics.drawable.Drawable
import android.media.MediaScannerConnection
import android.net.Uri
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.util.LinkedList
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val METHOD_CHANNEL = "org.localshare.app/native"
        private const val EVENT_CHANNEL = "org.localshare.app/native_events"
        private const val REQ_HOTSPOT_PERM = 54521
        private const val REQ_NOTIF_PERM = 54522
        private const val HOTSPOT_NOTIF_ID = 54529
        private const val ALERTS_CHANNEL_ID = "localshare_alerts"
        private const val HOTSPOT_CHANNEL_ID = "localshare_hotspot"
    }

    private var alertNotifIdCounter = 60000

    private val mainHandler = Handler(Looper.getMainLooper())
    private val bgExecutor = Executors.newFixedThreadPool(2)
    private val safeNsdExecutor = java.util.concurrent.Executor { runnable ->
        try {
            if (!bgExecutor.isShutdown) {
                bgExecutor.execute(runnable)
            }
        } catch (_: Exception) {}
    }
    private var eventSink: EventChannel.EventSink? = null
    private val pendingSharedItems = mutableListOf<String>()

    // Foreground MulticastLock so Nearby mDNS & UDP broadcasts work reliably while app is open
    private var discoveryMulticastLock: WifiManager.MulticastLock? = null

    // Native Android NsdManager discovery state
    private var nsdManager: NsdManager? = null
    private var registrationListener: NsdManager.RegistrationListener? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null
    private val serviceInfoCallbacks = mutableListOf<NsdManager.ServiceInfoCallback>()
    private val legacyResolveQueue = LinkedList<NsdServiceInfo>()
    private var legacyResolving = false
    private var selfDeviceId: String = ""
    private var lastServiceType: String = "_localshare._tcp"
    private var lastAlias: String = ""
    private var lastPort: Int = 54517
    private var lastFingerprint: String = ""

    // Android LocalOnlyHotspot reservation
    private var hotspotReservation: WifiManager.LocalOnlyHotspotReservation? = null
    private var pendingHotspotResult: MethodChannel.Result? = null
    private var isActivityResumed: Boolean = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        ensureAlertsNotificationChannel()
        ensureHotspotNotificationChannel()
        handleShareIntent(intent)
    }

    override fun onResume() {
        super.onResume()
        isActivityResumed = true
        acquireDiscoveryMulticastLock()
    }

    override fun onPause() {
        isActivityResumed = false
        releaseDiscoveryMulticastLock()
        super.onPause()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleShareIntent(intent)
    }

    private fun acquireDiscoveryMulticastLock() {
        try {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager ?: return
            if (discoveryMulticastLock == null) {
                discoveryMulticastLock = wm.createMulticastLock("LocalShare::DiscoveryLock").apply {
                    setReferenceCounted(false)
                }
            }
            if (discoveryMulticastLock?.isHeld == false) {
                discoveryMulticastLock?.acquire()
            }
        } catch (_: Exception) {}
    }

    private fun releaseDiscoveryMulticastLock() {
        try {
            if (discoveryMulticastLock?.isHeld == true) {
                discoveryMulticastLock?.release()
            }
        } catch (_: Exception) {}
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, METHOD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getDeviceName" -> {
                        result.success(resolveFriendlyDeviceName())
                    }

                    "getDefaultDownloadDir" -> {
                        result.success(resolveWritableDownloadDir())
                    }

                    "scanMediaFile" -> {
                        val filePath = call.argument<String>("path") ?: ""
                        val category = call.argument<String>("category") ?: "Other"
                        bgExecutor.execute {
                            val published = publishAndScanFile(filePath, category)
                            mainHandler.post { result.success(published) }
                        }
                    }

                    "listInstalledApps" -> {
                        bgExecutor.execute {
                            val apps = queryLaunchableApps()
                            mainHandler.post { result.success(apps) }
                        }
                    }

                    "setForegroundService" -> {
                        val active = call.argument<Boolean>("active") ?: false
                        val title = call.argument<String>("title") ?: "LocalShare"
                        val subtitle = call.argument<String>("subtitle") ?: "Transfer active"
                        updateForegroundServiceSafely(active, title, subtitle)
                        result.success(true)
                    }

                    "openContentUris" -> {
                        val uris = call.argument<List<String>>("uris") ?: emptyList()
                        bgExecutor.execute {
                            val opened = openSafContentUris(uris)
                            mainHandler.post { result.success(opened) }
                        }
                    }

                    "consumeSharedItems" -> {
                        val copy = pendingSharedItems.toList()
                        pendingSharedItems.clear()
                        result.success(copy)
                    }

                    "startNativeDiscovery" -> {
                        val serviceType = call.argument<String>("serviceType") ?: "_localshare._tcp"
                        val deviceId = call.argument<String>("deviceId") ?: ""
                        val alias = call.argument<String>("alias") ?: resolveFriendlyDeviceName()
                        val port = call.argument<Int>("port") ?: 54517
                        val fp = call.argument<String>("fingerprint") ?: ""
                        lastServiceType = serviceType
                        selfDeviceId = deviceId
                        lastAlias = alias
                        lastPort = port
                        lastFingerprint = fp
                        acquireDiscoveryMulticastLock()
                        startNsdDiscovery(serviceType, deviceId, alias, port, fp)
                        result.success(true)
                    }

                    "refreshNativeDiscovery" -> {
                        acquireDiscoveryMulticastLock()
                        if (selfDeviceId.isNotEmpty()) {
                            startNsdDiscovery(lastServiceType, selfDeviceId, lastAlias, lastPort, lastFingerprint)
                        }
                        result.success(true)
                    }

                    "stopNativeDiscovery" -> {
                        stopNsdDiscovery()
                        result.success(true)
                    }

                    "startLocalHotspot" -> {
                        startAndroidLocalHotspot(result)
                    }

                    "stopLocalHotspot" -> {
                        try {
                            hotspotReservation?.close()
                        } catch (_: Exception) {}
                        hotspotReservation = null
                        cancelHotspotOngoingNotification()
                        result.success(true)
                    }

                    "openHotspotSettings" -> {
                        result.success(openAndroidHotspotSettings())
                    }

                    "requestNotificationPermission" -> {
                        requestAndroidNotificationPermission()
                        result.success(true)
                    }

                    "showNotification" -> {
                        val title = call.argument<String>("title") ?: "LocalShare"
                        val body = call.argument<String>("body") ?: ""
                        postHeadsUpNotification(title, body)
                        result.success(true)
                    }

                    "getDeviceAbis" -> {
                        result.success(Build.SUPPORTED_ABIS.toList())
                    }

                    "installApk" -> {
                        val apkPath = call.argument<String>("path") ?: ""
                        result.success(triggerApkInstall(apkPath))
                    }

                    else -> result.notImplemented()
                }
            }
    }

    private fun ensureAlertsNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(NotificationManager::class.java) ?: return
            val channel = NotificationChannel(
                ALERTS_CHANNEL_ID,
                "Incoming Requests & Transfers",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Alerts when a nearby device requests to connect or sends files"
                enableVibration(true)
            }
            nm.createNotificationChannel(channel)
        }
    }

    private fun ensureHotspotNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(NotificationManager::class.java) ?: return
            val channel = NotificationChannel(
                HOTSPOT_CHANNEL_ID,
                "Offline Hotspot",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Persistent status while LocalShare Offline Hotspot is active"
            }
            nm.createNotificationChannel(channel)
        }
    }

    private fun showHotspotOngoingNotification(ssid: String) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED
            ) {
                return
            }
            ensureHotspotNotificationChannel()
            val nm = getSystemService(NotificationManager::class.java) ?: return
            val openIntent = Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val pi = PendingIntent.getActivity(
                this,
                HOTSPOT_NOTIF_ID,
                openIntent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(this, HOTSPOT_CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(this).setPriority(Notification.PRIORITY_LOW)
            }
            val notif = builder
                .setContentTitle("Offline Hotspot Active")
                .setContentText("$ssid · Tap to view QR or stop")
                .setSmallIcon(R.drawable.ic_stat_localshare)
                .setOngoing(true)
                .setContentIntent(pi)
                .build()
            nm.notify(HOTSPOT_NOTIF_ID, notif)
        } catch (_: Exception) {}
    }

    private fun cancelHotspotOngoingNotification() {
        try {
            val nm = getSystemService(NotificationManager::class.java)
            nm?.cancel(HOTSPOT_NOTIF_ID)
        } catch (_: Exception) {}
    }

    private fun openAndroidHotspotSettings(): Boolean {
        val candidates = listOf(
            Intent(Intent.ACTION_MAIN).apply {
                component = ComponentName(
                    "com.android.settings",
                    "com.android.settings.TetherSettings"
                )
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            },
            Intent("android.settings.TETHER_SETTINGS").apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            },
            Intent(Settings.ACTION_WIRELESS_SETTINGS).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            },
            Intent(Settings.ACTION_WIFI_SETTINGS).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        )
        for (intent in candidates) {
            try {
                startActivity(intent)
                return true
            } catch (_: Exception) {}
        }
        return false
    }

    private fun requestAndroidNotificationPermission() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED
            ) {
                try {
                    ActivityCompat.requestPermissions(
                        this,
                        arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                        REQ_NOTIF_PERM
                    )
                } catch (_: Exception) {}
            }
        }
    }

    private fun postHeadsUpNotification(title: String, body: String) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED
            ) {
                return
            }
            ensureAlertsNotificationChannel()
            val nm = getSystemService(NotificationManager::class.java) ?: return
            val openIntent = Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val pi = PendingIntent.getActivity(
                this,
                alertNotifIdCounter,
                openIntent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(this, ALERTS_CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(this).setPriority(Notification.PRIORITY_HIGH)
            }
            val notif = builder
                .setContentTitle(title)
                .setContentText(body)
                .setSmallIcon(R.drawable.ic_stat_localshare)
                .setAutoCancel(true)
                .setContentIntent(pi)
                .build()
            alertNotifIdCounter += 1
            nm.notify(alertNotifIdCounter, notif)
        } catch (_: Exception) {}
    }

    private fun triggerApkInstall(apkPath: String): String {
        if (apkPath.isEmpty()) return "missing_path"
        val apkFile = File(apkPath)
        if (!apkFile.exists()) return "file_not_found"

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !packageManager.canRequestPackageInstalls()
        ) {
            try {
                val permIntent = Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName")
                ).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(permIntent)
            } catch (_: Exception) {}
            return "needs_install_permission"
        }

        return try {
            val contentUri = FileProvider.getUriForFile(
                this,
                "$packageName.localshare.updater",
                apkFile
            )
            val installIntent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(contentUri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(installIntent)
            "ok"
        } catch (e: Exception) {
            "error:${e.message ?: "install_failed"}"
        }
    }

    override fun onDestroy() {
        releaseDiscoveryMulticastLock()
        stopNsdDiscovery()
        try {
            hotspotReservation?.close()
        } catch (_: Exception) {}
        hotspotReservation = null
        cancelHotspotOngoingNotification()
        bgExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun resolveFriendlyDeviceName(): String {
        val candidates = mutableListOf<String?>()
        try {
            candidates.add(Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME))
        } catch (_: Exception) {}
        try {
            candidates.add(Settings.Secure.getString(contentResolver, "bluetooth_name"))
        } catch (_: Exception) {}

        for (raw in candidates) {
            val cleaned = raw?.trim() ?: continue
            val low = cleaned.lowercase()
            if (cleaned.isNotEmpty() &&
                low != "localhost" &&
                low != "unknown" &&
                low != "null" &&
                low != "android"
            ) {
                return cleaned
            }
        }

        val mfg = Build.MANUFACTURER?.trim().orEmpty()
        val model = Build.MODEL?.trim().orEmpty()
        if (model.isEmpty() || model.equals("unknown", ignoreCase = true)) return "Android Phone"
        val titleModel = model.split(" ")
            .filter { it.isNotEmpty() }
            .joinToString(" ") { w -> w.replaceFirstChar { it.uppercaseChar() } }
        if (mfg.isNotEmpty() &&
            !model.startsWith(mfg, ignoreCase = true) &&
            !model.startsWith("moto", ignoreCase = true)
        ) {
            val capMfg = mfg.replaceFirstChar { it.uppercaseChar() }
            return "$capMfg $titleModel"
        }
        return titleModel
    }

    /**
     * Prefer public Downloads/LocalShare if writable by our UID, otherwise transparently use
     * app external Downloads staging (and publish completed files via MediaStore.Downloads).
     */
    private fun resolveWritableDownloadDir(): String {
        try {
            val publicDl = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            val target = File(publicDl, "LocalShare")
            if (target.exists() || target.mkdirs()) {
                val probe = File(target, ".ls_write_probe")
                probe.writeText("ok")
                probe.delete()
                return target.absolutePath
            }
        } catch (_: Exception) {}

        val fallback = File(getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: filesDir, "LocalShare")
        fallback.mkdirs()
        return fallback.absolutePath
    }

    private fun publishAndScanFile(filePath: String, category: String): String {
        if (filePath.isEmpty()) return filePath
        val file = File(filePath)
        if (!file.exists()) return filePath

        // If already inside public Download/, trigger MediaScanner so Gallery & Files show it immediately.
        val publicDl = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS).absolutePath
        if (file.absolutePath.startsWith(publicDl)) {
            try {
                MediaScannerConnection.scanFile(this, arrayOf(file.absolutePath), null, null)
            } catch (_: Exception) {}
            return file.absolutePath
        }

        // If written to app-private staging due to Scoped Storage, publish cleanly into MediaStore.Downloads.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                val sub = if (category.isNotEmpty()) "LocalShare/$category" else "LocalShare"
                val values = ContentValues().apply {
                    put(MediaStore.Downloads.DISPLAY_NAME, file.name)
                    put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/$sub")
                    put(MediaStore.Downloads.IS_PENDING, 1)
                }
                val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                if (uri != null) {
                    contentResolver.openOutputStream(uri)?.use { out ->
                        FileInputStream(file).use { input ->
                            input.copyTo(out, 256 * 1024)
                        }
                    }
                    values.clear()
                    values.put(MediaStore.Downloads.IS_PENDING, 0)
                    contentResolver.update(uri, values, null, null)
                    return "$publicDl/$sub/${file.name}"
                }
            } catch (_: Exception) {}
        }
        return file.absolutePath
    }

    /**
     * List installed launchable apps (zero root, zero restricted permissions) so users can share
     * APKs directly over local Wi-Fi from the Send screen.
     */
    private fun queryLaunchableApps(): List<Map<String, Any?>> {
        val pm = packageManager
        val intent = Intent(Intent.ACTION_MAIN).apply {
            addCategory(Intent.CATEGORY_LAUNCHER)
        }
        val resolved = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.queryIntentActivities(intent, PackageManager.ResolveInfoFlags.of(0))
        } else {
            @Suppress("DEPRECATION")
            pm.queryIntentActivities(intent, 0)
        }

        val seen = HashSet<String>()
        val items = mutableListOf<Map<String, Any?>>()
        for (ri in resolved) {
            val ai = ri.activityInfo?.applicationInfo ?: continue
            val pkg = ai.packageName ?: continue
            if (pkg == packageName || !seen.add(pkg)) continue

            val apkPath = ai.publicSourceDir ?: ai.sourceDir ?: continue
            val apkFile = File(apkPath)
            if (!apkFile.exists() || !apkFile.canRead()) continue

            val label = ri.loadLabel(pm)?.toString()?.trim().orEmpty().ifEmpty { pkg }
            val isSystem = (ai.flags and ApplicationInfo.FLAG_SYSTEM) != 0 &&
                (ai.flags and ApplicationInfo.FLAG_UPDATED_SYSTEM_APP) == 0

            val versionName = try {
                val pInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    pm.getPackageInfo(pkg, PackageManager.PackageInfoFlags.of(0))
                } else {
                    @Suppress("DEPRECATION")
                    pm.getPackageInfo(pkg, 0)
                }
                pInfo.versionName ?: ""
            } catch (_: Exception) {
                ""
            }

            val iconBytes = try {
                drawableToPngBytes(ri.loadIcon(pm), 84)
            } catch (_: Exception) {
                ByteArray(0)
            }

            items.add(
                mapOf(
                    "name" to label,
                    "packageName" to pkg,
                    "versionName" to versionName,
                    "apkPath" to apkPath,
                    "sizeBytes" to apkFile.length(),
                    "isSystem" to isSystem,
                    "iconBytes" to iconBytes
                )
            )
        }

        items.sortWith(
            compareBy<Map<String, Any?>> { it["isSystem"] as? Boolean ?: false }
                .thenBy { (it["name"] as? String ?: "").lowercase() }
        )
        return items
    }

    private fun drawableToPngBytes(drawable: Drawable, sizePx: Int): ByteArray {
        val bmp = if (drawable is BitmapDrawable && drawable.bitmap != null) {
            Bitmap.createScaledBitmap(drawable.bitmap, sizePx, sizePx, true)
        } else {
            val created = Bitmap.createBitmap(sizePx, sizePx, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(created)
            drawable.setBounds(0, 0, canvas.width, canvas.height)
            drawable.draw(canvas)
            created
        }
        val out = ByteArrayOutputStream()
        bmp.compress(Bitmap.CompressFormat.PNG, 90, out)
        return out.toByteArray()
    }

    private fun updateForegroundServiceSafely(active: Boolean, title: String, subtitle: String) {
        if (active) {
            // Only start FGS when Activity is in foreground or service is already promoted
            if (!isActivityResumed && !TransferForegroundService.isRunning) {
                return
            }
            val svcIntent = Intent(this, TransferForegroundService::class.java).apply {
                action = TransferForegroundService.ACTION_START
                putExtra(TransferForegroundService.EXTRA_TITLE, title)
                putExtra(TransferForegroundService.EXTRA_SUBTITLE, subtitle)
            }
            try {
                if (TransferForegroundService.isRunning) {
                    // Already running in foreground: safe lightweight notification update
                    startService(svcIntent)
                } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    ContextCompat.startForegroundService(this, svcIntent)
                } else {
                    startService(svcIntent)
                }
            } catch (_: Exception) {
                // Gracefully ignore ForegroundServiceStartNotAllowedException on Android 12-17
            }
        } else {
            if (!TransferForegroundService.isRunning) return
            try {
                val stopIntent = Intent(this, TransferForegroundService::class.java).apply {
                    action = TransferForegroundService.ACTION_STOP
                }
                startService(stopIntent)
            } catch (_: Exception) {
                try {
                    stopService(Intent(this, TransferForegroundService::class.java))
                } catch (_: Exception) {}
            }
        }
    }

    private fun emitEvent(map: Map<String, Any?>) {
        mainHandler.post { eventSink?.success(map) }
    }

    /** Zero-copy SAF file descriptor opening: detaches OS FD so Rust reads straight from kernel without copying to cache. */
    private fun openSafContentUris(uriStrings: List<String>): List<Map<String, Any?>> {
        val out = mutableListOf<Map<String, Any?>>()
        for (raw in uriStrings) {
            try {
                val uri = Uri.parse(raw)
                var name = "file"
                var size = 0L
                contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                        if (nameIdx >= 0) name = cursor.getString(nameIdx) ?: name
                        if (sizeIdx >= 0) size = cursor.getLong(sizeIdx)
                    }
                }
                val pfd = contentResolver.openFileDescriptor(uri, "r") ?: continue
                if (size <= 0L) {
                    size = pfd.statSize.coerceAtLeast(0L)
                }
                val detachedFd = pfd.detachFd()
                out.add(
                    mapOf(
                        "fd" to detachedFd,
                        "name" to name,
                        "size" to size,
                        "relativePath" to null
                    )
                )
            } catch (_: Exception) {}
        }
        return out
    }

    private fun handleShareIntent(intent: Intent?) {
        if (intent == null) return
        val incoming = mutableListOf<String>()
        when (intent.action) {
            Intent.ACTION_SEND -> {
                @Suppress("DEPRECATION")
                val uri = intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
                if (uri != null) {
                    incoming.add(uri.toString())
                }
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                @Suppress("DEPRECATION")
                val uris = intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
                uris?.forEach { incoming.add(it.toString()) }
            }
        }
        if (incoming.isNotEmpty()) {
            pendingSharedItems.addAll(incoming)
            emitEvent(mapOf("type" to "shared_items", "items" to incoming))
        }
    }

    private fun startNsdDiscovery(
        serviceType: String,
        deviceId: String,
        alias: String,
        port: Int,
        fingerprint: String
    ) {
        stopNsdDiscovery()
        selfDeviceId = deviceId
        val mgr = getSystemService(Context.NSD_SERVICE) as? NsdManager ?: return
        nsdManager = mgr

        val regInfo = NsdServiceInfo().apply {
            serviceName = deviceId.ifEmpty { "ls_${Build.MODEL}" }
            this.serviceType = serviceType
            setPort(port)
            setAttribute("id", deviceId)
            setAttribute("alias", alias)
            setAttribute("os", "android")
            setAttribute("fp", fingerprint)
            setAttribute("v", "1")
        }

        val regListener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(info: NsdServiceInfo) {}
            override fun onRegistrationFailed(info: NsdServiceInfo, errorCode: Int) {}
            override fun onServiceUnregistered(info: NsdServiceInfo) {}
            override fun onUnregistrationFailed(info: NsdServiceInfo, errorCode: Int) {}
        }
        registrationListener = regListener
        try {
            mgr.registerService(regInfo, NsdManager.PROTOCOL_DNS_SD, regListener)
        } catch (_: Exception) {}

        val discListener = object : NsdManager.DiscoveryListener {
            override fun onStartDiscoveryFailed(type: String, code: Int) {}
            override fun onStopDiscoveryFailed(type: String, code: Int) {}
            override fun onDiscoveryStarted(type: String) {}
            override fun onDiscoveryStopped(type: String) {}

            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                resolveNsdService(mgr, serviceInfo)
            }

            override fun onServiceLost(serviceInfo: NsdServiceInfo) {
                emitEvent(mapOf("type" to "peer_lost", "deviceId" to serviceInfo.serviceName))
            }
        }
        discoveryListener = discListener
        try {
            mgr.discoverServices(serviceType, NsdManager.PROTOCOL_DNS_SD, discListener)
        } catch (_: Exception) {}
    }

    private fun resolveNsdService(mgr: NsdManager, serviceInfo: NsdServiceInfo) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            try {
                val cb = object : NsdManager.ServiceInfoCallback {
                    override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) {}
                    override fun onServiceUpdated(resolved: NsdServiceInfo) {
                        emitResolvedPeer(resolved)
                    }
                    override fun onServiceLost() {}
                    override fun onServiceInfoCallbackUnregistered() {}
                }
                synchronized(serviceInfoCallbacks) {
                    serviceInfoCallbacks.add(cb)
                }
                mgr.registerServiceInfoCallback(serviceInfo, safeNsdExecutor, cb)
                return
            } catch (_: Exception) {}
        }

        // Sequential queue for API <34 to avoid FAILURE_ALREADY_ACTIVE collisions
        synchronized(legacyResolveQueue) {
            legacyResolveQueue.add(serviceInfo)
            if (!legacyResolving) {
                drainLegacyResolveQueue(mgr)
            }
        }
    }

    private fun drainLegacyResolveQueue(mgr: NsdManager) {
        val next = synchronized(legacyResolveQueue) {
            if (legacyResolveQueue.isEmpty()) {
                legacyResolving = false
                return
            }
            legacyResolving = true
            legacyResolveQueue.poll()
        } ?: return

        try {
            @Suppress("DEPRECATION")
            mgr.resolveService(next, object : NsdManager.ResolveListener {
                override fun onResolveFailed(si: NsdServiceInfo, errorCode: Int) {
                    drainLegacyResolveQueue(mgr)
                }

                override fun onServiceResolved(resolved: NsdServiceInfo) {
                    emitResolvedPeer(resolved)
                    drainLegacyResolveQueue(mgr)
                }
            })
        } catch (_: Exception) {
            drainLegacyResolveQueue(mgr)
        }
    }

    private fun emitResolvedPeer(resolved: NsdServiceInfo) {
        val attrs = resolved.attributes
        val id = attrs["id"]?.let { String(it) } ?: resolved.serviceName
        if (id == selfDeviceId || id.isEmpty()) return
        val peerAlias = attrs["alias"]?.let { String(it) } ?: resolved.serviceName
        val os = attrs["os"]?.let { String(it) } ?: "unknown"
        val fp = attrs["fp"]?.let { String(it) } ?: ""

        val host = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            resolved.hostAddresses.firstOrNull { it is java.net.Inet4Address && !it.isLoopbackAddress }?.hostAddress
                ?: resolved.hostAddresses.firstOrNull()?.hostAddress
        } else {
            @Suppress("DEPRECATION")
            resolved.host?.hostAddress
        } ?: return

        emitEvent(
            mapOf(
                "type" to "peer_found",
                "deviceId" to id,
                "alias" to peerAlias,
                "os" to os,
                "ip" to host,
                "port" to resolved.port,
                "fingerprint" to fp,
                "source" to "android_nsd"
            )
        )
    }

    private fun stopNsdDiscovery() {
        val mgr = nsdManager ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            synchronized(serviceInfoCallbacks) {
                for (cb in serviceInfoCallbacks) {
                    try {
                        mgr.unregisterServiceInfoCallback(cb)
                    } catch (_: Exception) {}
                }
                serviceInfoCallbacks.clear()
            }
        }
        synchronized(legacyResolveQueue) {
            legacyResolveQueue.clear()
            legacyResolving = false
        }
        try {
            registrationListener?.let { mgr.unregisterService(it) }
        } catch (_: Exception) {}
        try {
            discoveryListener?.let { mgr.stopServiceDiscovery(it) }
        } catch (_: Exception) {}
        registrationListener = null
        discoveryListener = null
    }

    private fun startAndroidLocalHotspot(result: MethodChannel.Result) {
        val perm = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.NEARBY_WIFI_DEVICES
        } else {
            Manifest.permission.ACCESS_FINE_LOCATION
        }

        if (ContextCompat.checkSelfPermission(this, perm) != PackageManager.PERMISSION_GRANTED) {
            pendingHotspotResult = result
            ActivityCompat.requestPermissions(this, arrayOf(perm), REQ_HOTSPOT_PERM)
            return
        }

        launchLocalOnlyHotspot(result)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_HOTSPOT_PERM) {
            val res = pendingHotspotResult ?: return
            pendingHotspotResult = null
            if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                launchLocalOnlyHotspot(res)
            } else {
                res.success(mapOf("active" to false, "ssid" to "", "passphrase" to "", "note" to "Permission denied"))
            }
        }
    }

    @Suppress("MissingPermission")
    private fun launchLocalOnlyHotspot(result: MethodChannel.Result) {
        val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
        if (wm == null) {
            result.success(mapOf("active" to false, "ssid" to "", "passphrase" to "", "note" to "Wi-Fi unavailable"))
            return
        }
        val disablesWifi = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                !wm.isStaApConcurrencySupported
            } catch (_: Exception) {
                true
            }
        } else {
            true
        }
        try {
            var activeReservation: WifiManager.LocalOnlyHotspotReservation? = null
            wm.startLocalOnlyHotspot(object : WifiManager.LocalOnlyHotspotCallback() {
                override fun onStarted(reservation: WifiManager.LocalOnlyHotspotReservation) {
                    activeReservation = reservation
                    val previous = hotspotReservation
                    hotspotReservation = reservation
                    if (previous != null && previous !== reservation) {
                        try {
                            previous.close()
                        } catch (_: Exception) {}
                    }
                    val ssid: String
                    val pass: String
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        val cfg = reservation.softApConfiguration
                        ssid = cfg.ssid ?: "LocalShare"
                        pass = cfg.passphrase ?: ""
                    } else {
                        @Suppress("DEPRECATION")
                        val cfg = reservation.wifiConfiguration
                        ssid = cfg?.SSID ?: "LocalShare"
                        pass = cfg?.preSharedKey ?: ""
                    }
                    showHotspotOngoingNotification(ssid)
                    mainHandler.post {
                        result.success(
                            mapOf(
                                "active" to true,
                                "ssid" to ssid,
                                "passphrase" to pass,
                                "disablesWifi" to disablesWifi
                            )
                        )
                    }
                }

                override fun onFailed(reason: Int) {
                    mainHandler.post {
                        result.success(
                            mapOf(
                                "active" to false,
                                "ssid" to "",
                                "passphrase" to "",
                                "note" to "Hotspot start failed (code $reason)"
                            )
                        )
                    }
                }

                override fun onStopped() {
                    if (hotspotReservation == null || hotspotReservation === activeReservation) {
                        hotspotReservation = null
                        cancelHotspotOngoingNotification()
                        emitEvent(mapOf("type" to "hotspot_stopped"))
                    }
                }
            }, mainHandler)
        } catch (e: Exception) {
            result.success(mapOf("active" to false, "ssid" to "", "passphrase" to "", "note" to e.message))
        }
    }
}
