package org.localshare.localshare

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    companion object {
        private const val METHOD_CHANNEL = "org.localshare.app/native"
        private const val EVENT_CHANNEL = "org.localshare.app/native_events"
        private const val REQ_HOTSPOT_PERM = 53321
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var eventSink: EventChannel.EventSink? = null
    private val pendingSharedItems = mutableListOf<String>()

    // Native Android NsdManager discovery state
    private var nsdManager: NsdManager? = null
    private var registrationListener: NsdManager.RegistrationListener? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null
    private var selfDeviceId: String = ""

    // Android LocalOnlyHotspot reservation
    private var hotspotReservation: WifiManager.LocalOnlyHotspotReservation? = null
    private var pendingHotspotResult: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleShareIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleShareIntent(intent)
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
                    "getDefaultDownloadDir" -> {
                        val dl = Environment.getExternalStoragePublicDirectory(
                            Environment.DIRECTORY_DOWNLOADS
                        )
                        val dir = File(dl, "LocalShare")
                        dir.mkdirs()
                        result.success(dir.absolutePath)
                    }

                    "setForegroundService" -> {
                        val active = call.argument<Boolean>("active") ?: false
                        val title = call.argument<String>("title") ?: "LocalShare"
                        val subtitle = call.argument<String>("subtitle") ?: "Transfer active"
                        val svcIntent = Intent(this, TransferForegroundService::class.java).apply {
                            putExtra(TransferForegroundService.EXTRA_TITLE, title)
                            putExtra(TransferForegroundService.EXTRA_SUBTITLE, subtitle)
                        }
                        if (active) {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                startForegroundService(svcIntent)
                            } else {
                                startService(svcIntent)
                            }
                        } else {
                            stopService(svcIntent)
                        }
                        result.success(true)
                    }

                    "openContentUris" -> {
                        val uris = call.argument<List<String>>("uris") ?: emptyList()
                        val opened = openSafContentUris(uris)
                        result.success(opened)
                    }

                    "consumeSharedItems" -> {
                        val copy = pendingSharedItems.toList()
                        pendingSharedItems.clear()
                        result.success(copy)
                    }

                    "startNativeDiscovery" -> {
                        val serviceType = call.argument<String>("serviceType") ?: "_localshare._tcp"
                        val deviceId = call.argument<String>("deviceId") ?: ""
                        val alias = call.argument<String>("alias") ?: Build.MODEL
                        val port = call.argument<Int>("port") ?: 53317
                        val fp = call.argument<String>("fingerprint") ?: ""
                        startNsdDiscovery(serviceType, deviceId, alias, port, fp)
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
                        hotspotReservation?.close()
                        hotspotReservation = null
                        result.success(true)
                    }

                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        stopNsdDiscovery()
        hotspotReservation?.close()
        hotspotReservation = null
        super.onDestroy()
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
            } catch (_: Exception) {
                // Skip unreadable URI cleanly
            }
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
                @Suppress("DEPRECATION")
                mgr.resolveService(serviceInfo, object : NsdManager.ResolveListener {
                    override fun onResolveFailed(si: NsdServiceInfo, errorCode: Int) {}
                    override fun onServiceResolved(resolved: NsdServiceInfo) {
                        val attrs = resolved.attributes
                        val id = attrs["id"]?.let { String(it) } ?: resolved.serviceName
                        if (id == selfDeviceId) return
                        val peerAlias = attrs["alias"]?.let { String(it) } ?: resolved.serviceName
                        val os = attrs["os"]?.let { String(it) } ?: "unknown"
                        val fp = attrs["fp"]?.let { String(it) } ?: ""
                        val host = resolved.host?.hostAddress ?: return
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
                })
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

    private fun stopNsdDiscovery() {
        val mgr = nsdManager ?: return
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
        try {
            wm.startLocalOnlyHotspot(object : WifiManager.LocalOnlyHotspotCallback() {
                override fun onStarted(reservation: WifiManager.LocalOnlyHotspotReservation) {
                    hotspotReservation?.close()
                    hotspotReservation = reservation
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
                    mainHandler.post {
                        result.success(mapOf("active" to true, "ssid" to ssid, "passphrase" to pass))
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
                    hotspotReservation = null
                }
            }, mainHandler)
        } catch (e: Exception) {
            result.success(mapOf("active" to false, "ssid" to "", "passphrase" to "", "note" to e.message))
        }
    }
}
