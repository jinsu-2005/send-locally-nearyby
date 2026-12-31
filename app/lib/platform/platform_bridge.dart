import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:local_notifier/local_notifier.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:window_manager/window_manager.dart';

import '../core/config/brand_config.dart';

class HotspotCredentials {
  const HotspotCredentials({
    required this.ssid,
    required this.password,
    this.isCustom = false,
  });

  final String ssid;
  final String password;
  final bool isCustom;

  Map<String, dynamic> toJson() => {
    'ssid': ssid,
    'password': password,
    'isCustom': isCustom,
  };

  factory HotspotCredentials.fromJson(Map<String, dynamic> json) {
    return HotspotCredentials(
      ssid: ((json['ssid'] ?? json['name']) as String?)?.trim() ?? '',
      password: (json['password'] as String?)?.trim() ?? '',
      isCustom: (json['isCustom'] as bool?) ?? false,
    );
  }
}

class NativeHotspotInfo {
  const NativeHotspotInfo({
    required this.active,
    required this.ssid,
    required this.passphrase,
    this.note,
    this.disablesWifi = false,
  });

  final bool active;
  final String ssid;
  final String passphrase;
  final String? note;
  final bool disablesWifi;

  static String _escapeWifiQr(String raw) => raw
      .replaceAll(r'\', r'\\')
      .replaceAll(';', r'\;')
      .replaceAll(',', r'\,')
      .replaceAll(':', r'\:')
      .replaceAll('"', r'\"');

  String get wifiQrPayload =>
      'WIFI:T:WPA;S:${_escapeWifiQr(ssid)};P:${_escapeWifiQr(passphrase)};;';

  /// Groups 8-digit numeric passwords as `1234 5678` for effortless reading.
  String get formattedPassphrase {
    if (passphrase.length == 8 && RegExp(r'^\d{8}$').hasMatch(passphrase)) {
      return '${passphrase.substring(0, 4)} ${passphrase.substring(4)}';
    }
    return passphrase;
  }
}

class AndroidSafFile {
  const AndroidSafFile({
    required this.fd,
    required this.name,
    required this.sizeBytes,
    this.relativePath,
  });

  final int fd;
  final String name;
  final int sizeBytes;
  final String? relativePath;
}

class InstalledAppInfo {
  const InstalledAppInfo({
    required this.name,
    required this.packageName,
    required this.versionName,
    required this.apkPath,
    required this.sizeBytes,
    required this.isSystem,
    required this.iconBytes,
  });

  final String name;
  final String packageName;
  final String versionName;
  final String apkPath;
  final int sizeBytes;
  final bool isSystem;
  final Uint8List iconBytes;
}

/// Unified platform glue for OS-native capabilities:
/// - Android: Real device name, MediaStore publishing, Launchable Apps APK list, SAF zero-copy FD,
///   API 35-37 safe Foreground Service, foreground MulticastLock, NsdManager, LocalOnlyHotspot
/// - Windows: Non-blocking Window Manager, real System Tray icon, Working-Set RAM trimming,
///   true offline WinRT WiFiDirect Direct Hotspot, Defender Firewall helper
/// - Linux: Wayland-safe Window/Tray guards, UFW command hints, NetworkManager offline AP
/// - iOS/macOS: Network.framework Bonjour (zero restricted multicast entitlement), Wakelock
class PlatformBridge {
  PlatformBridge._();
  static final PlatformBridge instance = PlatformBridge._();

  static const MethodChannel _channel = MethodChannel('org.localshare.app/native');
  static const EventChannel _nativeEvents = EventChannel('org.localshare.app/native_events');

  bool _trayAvailable = false;
  bool get isTrayAvailable => _trayAvailable;

  VoidCallback? _onShowWindow;
  Process? _windowsSoftApProcess;

  static bool get isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  static bool get isMobile => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  Stream<Map<String, dynamic>>? _nativeEventStream;

  Stream<Map<String, dynamic>> get nativeEvents {
    _nativeEventStream ??= _nativeEvents
        .receiveBroadcastStream()
        .where((e) => e is Map)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .handleError((_) {});
    return _nativeEventStream!;
  }

  /// Resolve default OS-friendly Downloads/`AppName` save directory, private state dir, and real device name.
  Future<({String dataDir, String saveDir, String defaultAlias})> resolveDefaultPaths() async {
    final support = await getApplicationSupportDirectory();
    final dataDir = p.join(support.path, BrandConfig.slug);
    await Directory(dataDir).create(recursive: true);

    String saveDir;
    if (Platform.isAndroid) {
      saveDir = '/storage/emulated/0/Download/${BrandConfig.defaultSaveFolderName}';
      try {
        final nativeDl = await _channel.invokeMethod<String>('getDefaultDownloadDir');
        if (nativeDl != null && nativeDl.isNotEmpty) saveDir = nativeDl;
      } catch (_) {}
    } else if (Platform.isIOS) {
      final docs = await getApplicationDocumentsDirectory();
      saveDir = p.join(docs.path, BrandConfig.defaultSaveFolderName);
    } else {
      final dl = await getDownloadsDirectory();
      final base = dl?.path ?? support.path;
      saveDir = p.join(base, BrandConfig.defaultSaveFolderName);
    }

    try {
      await Directory(saveDir).create(recursive: true);
    } catch (_) {
      final fallback = p.join(support.path, BrandConfig.defaultSaveFolderName);
      await Directory(fallback).create(recursive: true);
      saveDir = fallback;
    }

    String defaultAlias = '';
    if (Platform.isAndroid) {
      try {
        final nativeName = await _channel.invokeMethod<String>('getDeviceName');
        if (nativeName != null &&
            nativeName.trim().isNotEmpty &&
            nativeName.trim().toLowerCase() != 'localhost') {
          defaultAlias = nativeName.trim();
        }
      } catch (_) {}
    }
    if (defaultAlias.isEmpty) {
      final hostName = Platform.localHostname.split('.').first.trim();
      if (hostName.isNotEmpty && hostName.toLowerCase() != 'localhost') {
        defaultAlias = hostName;
      } else {
        defaultAlias = _fallbackAlias();
      }
    }
    return (dataDir: dataDir, saveDir: saveDir, defaultAlias: defaultAlias);
  }

  String _fallbackAlias() {
    if (Platform.isAndroid) return 'Android Phone';
    if (Platform.isIOS) return 'iPhone';
    if (Platform.isWindows) return 'Windows PC';
    if (Platform.isMacOS) return 'Mac';
    if (Platform.isLinux) return 'Linux PC';
    return BrandConfig.appName;
  }

  /// Initialize desktop window & real System Tray cleanly AFTER Flutter has mounted (zero black-screen race).
  Future<void> initDesktopShell({
    required VoidCallback onShowWindow,
    required VoidCallback onQuit,
  }) async {
    if (!isDesktop) return;
    _onShowWindow = onShowWindow;
    try {
      await windowManager.ensureInitialized();
      await windowManager.setTitle(BrandConfig.appName);
      await windowManager.setMinimumSize(const Size(780, 540));
    } catch (_) {}

    try {
      await localNotifier.setup(appName: BrandConfig.appName);
    } catch (_) {}

    // On Linux GNOME without AppIndicator extension, hiding to tray can strand the user.
    final isGnomeWithoutTray = Platform.isLinux &&
        (Platform.environment['XDG_CURRENT_DESKTOP'] ?? '').toLowerCase().contains('gnome');
    if (!isGnomeWithoutTray) {
      try {
        // CRITICAL: Always set a real icon BEFORE marking tray available so Close never hides into a ghost tray!
        final iconAsset = Platform.isWindows
            ? 'assets/brand/tray_icon.ico'
            : 'assets/brand/app_icon.png';
        await trayManager.setIcon(iconAsset);
        await trayManager.setToolTip(BrandConfig.appName);
        await trayManager.setContextMenu(
          Menu(
            items: [
              MenuItem(key: 'show', label: 'Open ${BrandConfig.appName}'),
              MenuItem.separator(),
              MenuItem(key: 'quit', label: 'Quit'),
            ],
          ),
        );
        _trayAvailable = true;
      } catch (_) {
        _trayAvailable = false;
      }
    }
  }

  /// Trim Windows working set when tucked into system tray to keep idle RAM ~15-30 MB.
  Future<void> trimWindowsMemory() async {
    if (!Platform.isWindows) return;
    try {
      await _channel.invokeMethod('trimMemory');
    } catch (_) {}
  }

  /// Detect whether the Windows build is running as an MSIX / Microsoft Store package.
  Future<bool> isWindowsMsixPackage() async {
    if (!Platform.isWindows) return false;
    try {
      final res = await _channel.invokeMethod<bool>('isMsixPackage');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> flashWindowsTaskbar() async {
    if (!Platform.isWindows) return;
    try {
      await _channel.invokeMethod('flashWindow');
    } catch (_) {}
  }

  Future<void> requestNotificationPermission() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('requestNotificationPermission');
    } catch (_) {}
  }

  Future<void> showNotification(String title, String body) async {
    if (Platform.isAndroid) {
      try {
        await _channel.invokeMethod('showNotification', {
          'title': title,
          'body': body,
        });
      } catch (_) {}
      return;
    }
    if (!isDesktop) return;
    unawaited(flashWindowsTaskbar());
    try {
      final n = LocalNotification(title: title, body: body);
      n.onClick = () {
        _onShowWindow?.call();
      };
      await n.show();
    } catch (_) {}
  }

  Future<List<String>> getAndroidDeviceAbis() async {
    if (!Platform.isAndroid) return const [];
    try {
      final res = await _channel.invokeMethod<List<dynamic>>('getDeviceAbis');
      return res?.map((e) => e.toString()).toList() ?? const [];
    } catch (_) {
      return const [];
    }
  }

  Future<String> installAndroidApk(String filePath) async {
    if (!Platform.isAndroid) return 'unsupported';
    try {
      final res = await _channel.invokeMethod<String>('installApk', {'path': filePath});
      return res ?? 'error';
    } catch (e) {
      return 'error:$e';
    }
  }

  Future<void> setKeepAwake(bool enabled) async {
    if (!isMobile) return;
    try {
      if (enabled) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } catch (_) {}
  }

  // ---------------- Native Discovery Bridges (Android NsdManager & Apple Network.framework) ----------------

  Future<void> startNativeBonjour({
    required String deviceId,
    required String alias,
    required int port,
    required String fingerprint,
  }) async {
    if (!(Platform.isAndroid || Platform.isIOS || Platform.isMacOS)) return;
    try {
      await _channel.invokeMethod('startNativeDiscovery', {
        'serviceType': BrandConfig.mdnsServiceType,
        'deviceId': deviceId,
        'alias': alias,
        'port': port,
        'fingerprint': fingerprint,
      });
    } catch (_) {}
  }

  Future<void> refreshNativeBonjour() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('refreshNativeDiscovery');
    } catch (_) {}
  }

  Future<void> stopNativeBonjour() async {
    if (!(Platform.isAndroid || Platform.isIOS || Platform.isMacOS)) return;
    try {
      await _channel.invokeMethod('stopNativeDiscovery');
    } catch (_) {}
  }

  // ---------------- Android Foreground Service, MediaStore Scan, Apps Picker & SAF FD ----------------

  Future<void> setActiveTransferService(bool active, {String? subtitle}) async {
    await setKeepAwake(active);
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('setForegroundService', {
        'active': active,
        'title': BrandConfig.appName,
        'subtitle': subtitle ?? 'Transfer in progress',
      });
    } catch (_) {}
  }

  Future<String?> scanAndroidMediaFile(String filePath, {String category = 'Other'}) async {
    if (!Platform.isAndroid || filePath.isEmpty) return null;
    try {
      return await _channel.invokeMethod<String>('scanMediaFile', {
        'path': filePath,
        'category': category,
      });
    } catch (_) {
      return null;
    }
  }

  Future<List<InstalledAppInfo>> listInstalledAndroidApps() async {
    if (!Platform.isAndroid) return const [];
    try {
      final res = await _channel.invokeMethod<List<dynamic>>('listInstalledApps');
      if (res == null) return const [];
      return res.whereType<Map>().map((raw) {
        final m = Map<String, dynamic>.from(raw);
        final iconRaw = m['iconBytes'];
        final iconBytes = iconRaw is Uint8List ? iconRaw : Uint8List(0);
        return InstalledAppInfo(
          name: (m['name'] as String?) ?? 'App',
          packageName: (m['packageName'] as String?) ?? '',
          versionName: (m['versionName'] as String?) ?? '',
          apkPath: (m['apkPath'] as String?) ?? '',
          sizeBytes: (m['sizeBytes'] as num?)?.toInt() ?? 0,
          isSystem: (m['isSystem'] as bool?) ?? false,
          iconBytes: iconBytes,
        );
      }).toList();
    } catch (_) {
      return const [];
    }
  }

  /// Open picked Android `content://` URIs as detached raw FDs for zero-copy streaming in Rust.
  Future<List<AndroidSafFile>> openAndroidContentUris(List<String> uris) async {
    if (!Platform.isAndroid || uris.isEmpty) return const [];
    try {
      final res = await _channel.invokeMethod<List<dynamic>>('openContentUris', {'uris': uris});
      if (res == null) return const [];
      return res.whereType<Map>().map((m) {
        final map = Map<String, dynamic>.from(m);
        return AndroidSafFile(
          fd: (map['fd'] as num).toInt(),
          name: (map['name'] as String?) ?? 'file',
          sizeBytes: (map['size'] as num?)?.toInt() ?? 0,
          relativePath: map['relativePath'] as String?,
        );
      }).toList();
    } catch (_) {
      return const [];
    }
  }

  Future<List<String>> consumePendingAndroidShares() async {
    if (!Platform.isAndroid) return const [];
    try {
      final res = await _channel.invokeMethod<List<dynamic>>('consumeSharedItems');
      return res?.map((e) => e.toString()).toList() ?? const [];
    } catch (_) {
      return const [];
    }
  }

  // ---------------- Firewall & True Offline Local Hotspot Helpers ----------------

  Future<bool> checkWindowsFirewallAllowed() async {
    if (!Platform.isWindows) return true;
    try {
      final res = await Process.run('netsh', [
        'advfirewall',
        'firewall',
        'show',
        'rule',
        'name=${BrandConfig.appName} (Inbound)',
      ]);
      return res.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  Future<String> ensureWindowsFirewallRules(int appPort, int webPort) async {
    if (!Platform.isWindows) return 'Not applicable on this OS';
    try {
      final exePath = Platform.resolvedExecutable;
      final discPort = BrandConfig.defaultDiscoveryPort;
      final cmd =
          'New-NetFirewallRule -DisplayName "${BrandConfig.appName} (Inbound)" -Direction Inbound -Program "$exePath" -Action Allow -Profile Any -ErrorAction SilentlyContinue; '
          'New-NetFirewallRule -DisplayName "${BrandConfig.appName} TCP $appPort-$webPort" -Direction Inbound -Protocol TCP -LocalPort $appPort,$webPort -Action Allow -Profile Any -ErrorAction SilentlyContinue; '
          'New-NetFirewallRule -DisplayName "${BrandConfig.appName} UDP Discovery" -Direction Inbound -Protocol UDP -LocalPort 5353,$discPort -Action Allow -Profile Any -ErrorAction SilentlyContinue';
      final result = await Process.run('powershell', [
        '-NoProfile',
        '-Command',
        'Start-Process powershell -Verb RunAs -Wait -ArgumentList \'-NoProfile -Command "$cmd"\'',
      ]);
      return result.exitCode == 0
          ? 'Windows Firewall rules applied'
          : 'Firewall prompt cancelled or failed';
    } catch (e) {
      return 'Firewall helper error: $e';
    }
  }

  String linuxFirewallCommand(int appPort, int webPort) {
    final discPort = BrandConfig.defaultDiscoveryPort;
    return 'sudo ufw allow $appPort/tcp && sudo ufw allow $webPort/tcp && sudo ufw allow 5353,$discPort/udp';
  }

  static const List<String> _hotspotWordsA = [
    'fast', 'blue', 'mint', 'warm', 'cool',
    'calm', 'gold', 'pure', 'neat', 'safe',
    'soft', 'bold', 'kind', 'easy', 'wide',
    'high', 'true', 'live', 'free', 'open',
  ];

  static const List<String> _hotspotWordsB = [
    'drop', 'beam', 'link', 'wave', 'port',
    'node', 'path', 'glow', 'flow', 'kite',
    'star', 'leaf', 'peak', 'wind', 'dock',
    'ring', 'core', 'line', 'sync', 'spot',
  ];

  String _cleanHotspotDeviceSlug(String? alias) {
    final raw = (alias ?? '').replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
    if (raw.isEmpty) return 'Device';
    return raw.length > 12 ? raw.substring(0, 12) : raw;
  }

  /// Friendly 10-character readable password: 2 short lowercase words + 2 digits
  /// (e.g. `fastdrop74`, `mintbeam36`) — zero symbols, <= 10 chars, WPA2-safe (>= 8 chars).
  String _generateSimpleReadablePassword() {
    final rand = math.Random.secure();
    final w1 = _hotspotWordsA[rand.nextInt(_hotspotWordsA.length)];
    final w2 = _hotspotWordsB[rand.nextInt(_hotspotWordsB.length)];
    final digits = 10 + rand.nextInt(90);
    return '$w1$w2$digits';
  }

  String _sanitizeHotspotName(String raw, {String? fallbackAlias}) {
    final cleaned = raw.replaceAll(RegExp(r'[\x00-\x1F\x7F|]'), '').trim();
    if (cleaned.isEmpty) {
      final slug = _cleanHotspotDeviceSlug(
        fallbackAlias ?? Platform.localHostname.split('.').first,
      );
      return '$slug@${BrandConfig.appName}';
    }
    return cleaned.length > 32 ? cleaned.substring(0, 32) : cleaned;
  }

  String _sanitizeHotspotPassword(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[\x00-\x1F\x7F|]'), '').trim();
    if (cleaned.isEmpty) {
      return _generateSimpleReadablePassword();
    }
    if (cleaned.length < 8) {
      throw ArgumentError('Hotspot password must be at least 8 characters');
    }
    return cleaned.length > 63 ? cleaned.substring(0, 63) : cleaned;
  }

  String _formatWindowsDirectSsid(String rawName, {String? fallbackAlias}) {
    final cleaned = _sanitizeHotspotName(rawName, fallbackAlias: fallbackAlias);
    final hasDirectPrefix = RegExp(r'^DIRECT-[A-Za-z0-9]{2}-').hasMatch(cleaned);
    final full = hasDirectPrefix ? cleaned : 'DIRECT-LS-$cleaned';
    return full.length > 32 ? full.substring(0, 32) : full;
  }

  String _escapePowerShellSingleQuoted(String value) =>
      value.replaceAll("'", "''");

  Future<File> _hotspotPrefsFile() async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory(p.join(support.path, BrandConfig.slug));
    await dir.create(recursive: true);
    return File(p.join(dir.path, 'hotspot_prefs.json'));
  }

  Future<HotspotCredentials> loadHotspotCredentials({
    String? defaultAlias,
  }) async {
    try {
      final file = await _hotspotPrefsFile();
      if (await file.exists()) {
        final raw = await file.readAsString();
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          final creds = HotspotCredentials.fromJson(decoded);
          if (creds.ssid.isNotEmpty && creds.password.length >= 8) {
            return creds;
          }
        }
      }
    } catch (_) {}

    final slug = _cleanHotspotDeviceSlug(
      defaultAlias ?? Platform.localHostname.split('.').first,
    );
    final generated = HotspotCredentials(
      ssid: '$slug@${BrandConfig.appName}',
      password: _generateSimpleReadablePassword(),
      isCustom: false,
    );
    try {
      final file = await _hotspotPrefsFile();
      await file.writeAsString(jsonEncode(generated.toJson()), flush: true);
    } catch (_) {}
    return generated;
  }

  Future<({String name, String password})> loadSavedHotspotConfig({
    String? defaultAlias,
  }) async {
    final creds = await loadHotspotCredentials(defaultAlias: defaultAlias);
    return (name: creds.ssid, password: creds.password);
  }

  Future<void> saveHotspotConfig({
    required String name,
    required String password,
  }) async {
    final cleanName = _sanitizeHotspotName(name);
    final cleanPass = _sanitizeHotspotPassword(password);
    final creds = HotspotCredentials(
      ssid: cleanName,
      password: cleanPass,
      isCustom: true,
    );
    final file = await _hotspotPrefsFile();
    await file.writeAsString(jsonEncode(creds.toJson()), flush: true);
  }

  Future<void> openAndroidHotspotSettings() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('openHotspotSettings');
    } catch (_) {}
  }

  Future<NativeHotspotInfo> startLocalHotspot({
    String? deviceAlias,
    String? customName,
    String? customPassword,
  }) async {
    if (Platform.isAndroid) {
      try {
        final res = await _channel.invokeMethod<Map<dynamic, dynamic>>('startLocalHotspot');
        if (res != null) {
          return NativeHotspotInfo(
            active: (res['active'] as bool?) ?? false,
            ssid: (res['ssid'] as String?) ?? '',
            passphrase: (res['passphrase'] as String?) ?? '',
            note: res['note'] as String?,
            disablesWifi: (res['disablesWifi'] as bool?) ?? false,
          );
        }
      } catch (e) {
        return NativeHotspotInfo(active: false, ssid: '', passphrase: '', note: '$e');
      }
    }

    if (Platform.isWindows) {
      return _startWindowsWiFiDirectSoftAp(
        deviceAlias: deviceAlias,
        customName: customName,
        customPassword: customPassword,
      );
    }

    if (Platform.isLinux) {
      try {
        final saved = await loadSavedHotspotConfig(defaultAlias: deviceAlias);
        final ssid = _sanitizeHotspotName(
          (customName != null && customName.trim().isNotEmpty) ? customName : saved.name,
          fallbackAlias: deviceAlias,
        );
        final pass = (customPassword != null && customPassword.trim().length >= 8)
            ? _sanitizeHotspotPassword(customPassword)
            : saved.password;
        final r = await Process.run('nmcli', [
          'device',
          'wifi',
          'hotspot',
          'ssid',
          ssid,
          'password',
          pass,
        ]);
        if (r.exitCode == 0) {
          return NativeHotspotInfo(active: true, ssid: ssid, passphrase: pass);
        }
        return NativeHotspotInfo(
          active: false,
          ssid: '',
          passphrase: '',
          note: (r.stderr as String?)?.trim().isNotEmpty == true
              ? (r.stderr as String).trim()
              : 'NetworkManager hotspot unavailable',
        );
      } catch (_) {
        return const NativeHotspotInfo(
          active: false,
          ssid: '',
          passphrase: '',
          note: 'Install NetworkManager (nmcli) to start a local hotspot',
        );
      }
    }

    return const NativeHotspotInfo(
      active: false,
      ssid: '',
      passphrase: '',
      note: 'Enable Personal Hotspot in system Settings',
    );
  }

  /// True 100% OFFLINE Windows Direct Hotspot using WinRT WiFiDirectAdvertisementPublisher
  /// (requires zero internet and zero admin rights!).
  Future<NativeHotspotInfo> _startWindowsWiFiDirectSoftAp({
    String? deviceAlias,
    String? customName,
    String? customPassword,
  }) async {
    await stopLocalHotspot();
    try {
      final saved = await loadSavedHotspotConfig(defaultAlias: deviceAlias);
      final rawName = (customName != null && customName.trim().isNotEmpty)
          ? customName
          : saved.name;
      final pass = (customPassword != null && customPassword.trim().length >= 8)
          ? _sanitizeHotspotPassword(customPassword)
          : saved.password;
      // WinRT Wi-Fi Direct requires the 10-char `DIRECT-XX-` prefix; prepend `DIRECT-LS-` if absent.
      final ssid = _formatWindowsDirectSsid(rawName, fallbackAlias: deviceAlias);
      final psSsid = _escapePowerShellSingleQuoted(ssid);
      final psPass = _escapePowerShellSingleQuoted(pass);

      final script = '''
\$ErrorActionPreference = 'Stop'
[Windows.Devices.WiFiDirect.WiFiDirectAdvertisementPublisher, Windows.Devices.WiFiDirect, ContentType=WindowsRuntime] | Out-Null
[Windows.Security.Credentials.PasswordCredential, Windows.Security.Credentials, ContentType=WindowsRuntime] | Out-Null
\$pub = New-Object Windows.Devices.WiFiDirect.WiFiDirectAdvertisementPublisher
\$pub.Advertisement.IsAutonomousGroupOwnerEnabled = \$true
\$pub.Advertisement.LegacySettings.IsEnabled = \$true
\$pub.Advertisement.LegacySettings.Ssid = '$psSsid'
\$cred = New-Object Windows.Security.Credentials.PasswordCredential
\$cred.Password = '$psPass'
\$pub.Advertisement.LegacySettings.Passphrase = \$cred
\$pub.Start()
Start-Sleep -Milliseconds 900
if (\$pub.Status -eq 'Started') {
  Write-Output ("READY|" + \$pub.Advertisement.LegacySettings.Ssid + "|" + \$cred.Password)
  [Console]::Out.Flush()
  while (\$true) { Start-Sleep -Seconds 60 }
} else {
  Write-Output ("ERR|Status=" + \$pub.Status)
  exit 1
}
''';

      final proc = await Process.start(
        'powershell.exe',
        ['-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-Command', script],
      );
      _windowsSoftApProcess = proc;

      final completer = Completer<NativeHotspotInfo>();
      final stderrBuf = StringBuffer();
      unawaited(
        proc.stderr.transform(utf8.decoder).listen((chunk) {
          if (stderrBuf.length < 400) stderrBuf.write(chunk);
        }).asFuture<void>().catchError((_) {}),
      );

      late StreamSubscription<String> sub;
      sub = proc.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
        if (completer.isCompleted) return;
        if (line.startsWith('READY|')) {
          final firstSep = line.indexOf('|');
          final secondSep = line.indexOf('|', firstSep + 1);
          final actualSsid = (firstSep >= 0 && secondSep > firstSep)
              ? line.substring(firstSep + 1, secondSep)
              : ssid;
          final actualPass = (secondSep >= 0 && secondSep + 1 < line.length)
              ? line.substring(secondSep + 1)
              : pass;
          completer.complete(
            NativeHotspotInfo(
              active: true,
              ssid: actualSsid,
              passphrase: actualPass,
            ),
          );
          unawaited(sub.cancel());
        } else if (line.startsWith('ERR|')) {
          completer.complete(
            NativeHotspotInfo(
              active: false,
              ssid: '',
              passphrase: '',
              note: 'Wi-Fi Direct SoftAP unavailable (${line.substring(4)}). Ensure Wi-Fi is turned ON.',
            ),
          );
          unawaited(sub.cancel());
        }
      });

      unawaited(
        proc.exitCode.then((code) {
          if (!completer.isCompleted) {
            final errMsg = stderrBuf.toString().trim().split('\n').first.trim();
            completer.complete(
              NativeHotspotInfo(
                active: false,
                ssid: '',
                passphrase: '',
                note: errMsg.isNotEmpty
                    ? 'Wi-Fi Direct SoftAP failed: $errMsg'
                    : 'Wi-Fi Direct SoftAP exited (code $code). Ensure Wi-Fi is turned ON.',
              ),
            );
            unawaited(sub.cancel());
          }
        }).catchError((_) {}),
      );

      final info = await completer.future.timeout(
        const Duration(seconds: 7),
        onTimeout: () => const NativeHotspotInfo(
          active: false,
          ssid: '',
          passphrase: '',
          note: 'Hotspot start timed out — make sure laptop Wi-Fi radio is enabled.',
        ),
      );
      if (!info.active) {
        await stopLocalHotspot();
      }
      return info;
    } catch (e) {
      await stopLocalHotspot();
      return NativeHotspotInfo(
        active: false,
        ssid: '',
        passphrase: '',
        note: 'Offline hotspot unavailable: $e',
      );
    }
  }

  Future<void> stopLocalHotspot() async {
    if (_windowsSoftApProcess != null) {
      try {
        _windowsSoftApProcess!.kill();
      } catch (_) {}
      _windowsSoftApProcess = null;
    }
    if (Platform.isAndroid) {
      try {
        await _channel.invokeMethod('stopLocalHotspot');
      } catch (_) {}
    } else if (Platform.isLinux) {
      try {
        await Process.run('nmcli', ['connection', 'down', 'Hotspot']);
      } catch (_) {}
    }
  }
}
