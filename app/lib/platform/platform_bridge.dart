import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:local_notifier/local_notifier.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:window_manager/window_manager.dart';

import '../core/config/brand_config.dart';

class NativeHotspotInfo {
  const NativeHotspotInfo({
    required this.active,
    required this.ssid,
    required this.passphrase,
    this.note,
  });

  final bool active;
  final String ssid;
  final String passphrase;
  final String? note;

  String get wifiQrPayload => 'WIFI:T:WPA;S:$ssid;P:$passphrase;;';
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

/// Unified platform glue for OS-native capabilities:
/// - Android: SAF zero-copy FD, Foreground Service (API 35 safe), WifiLock, NsdManager, LocalOnlyHotspot, Share Intent
/// - Windows: Tray, Window Manager, Defender Firewall rule helper, WiFiDirect offline SoftAP
/// - Linux: Wayland-safe Window/Tray guards, firewall command hints, NetworkManager AP helper
/// - iOS/macOS: Network.framework Bonjour (zero restricted multicast entitlement), Wakelock
class PlatformBridge {
  PlatformBridge._();
  static final PlatformBridge instance = PlatformBridge._();

  static const MethodChannel _channel = MethodChannel('org.localshare.app/native');
  static const EventChannel _nativeEvents = EventChannel('org.localshare.app/native_events');

  bool _trayAvailable = false;
  bool get isTrayAvailable => _trayAvailable;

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

  /// Resolve default OS-friendly Downloads/`AppName` save directory and private state directory.
  Future<({String dataDir, String saveDir, String defaultAlias})> resolveDefaultPaths() async {
    final support = await getApplicationSupportDirectory();
    final dataDir = p.join(support.path, BrandConfig.slug);
    await Directory(dataDir).create(recursive: true);

    String saveDir;
    if (Platform.isAndroid) {
      // Standard public Downloads/<AppName> — fast and visible to Gallery & Files app.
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

    final hostName = Platform.localHostname.split('.').first.trim();
    final defaultAlias = hostName.isNotEmpty ? hostName : _fallbackAlias();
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

  /// Initialize desktop window & system tray safely (guarding Linux Wayland quirks).
  Future<void> initDesktopShell({
    required VoidCallback onShowWindow,
    required VoidCallback onQuit,
  }) async {
    if (!isDesktop) return;
    try {
      await windowManager.ensureInitialized();
      const opts = WindowOptions(
        size: Size(1020, 680),
        minimumSize: Size(760, 520),
        center: true,
        title: BrandConfig.appName,
        backgroundColor: Color(0xFF0C1018),
      );
      await windowManager.waitUntilReadyToShow(opts, () async {
        await windowManager.show();
        await windowManager.focus();
      });
    } catch (_) {}

    try {
      await localNotifier.setup(appName: BrandConfig.appName);
    } catch (_) {}

    // On Linux GNOME without AppIndicator extension, hiding to tray can strand the user.
    final isGnomeWithoutTray = Platform.isLinux &&
        (Platform.environment['XDG_CURRENT_DESKTOP'] ?? '').toLowerCase().contains('gnome');
    if (!isGnomeWithoutTray) {
      try {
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

  Future<void> showNotification(String title, String body) async {
    if (!isDesktop) return;
    try {
      final n = LocalNotification(title: title, body: body);
      await n.show();
    } catch (_) {}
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

  Future<void> stopNativeBonjour() async {
    if (!(Platform.isAndroid || Platform.isIOS || Platform.isMacOS)) return;
    try {
      await _channel.invokeMethod('stopNativeDiscovery');
    } catch (_) {}
  }

  // ---------------- Android Foreground Service + WifiLock + Zero-Copy SAF FD ----------------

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

  // ---------------- Firewall & OS Local Hotspot Helpers ----------------

  Future<String> ensureWindowsFirewallRules(int appPort, int webPort) async {
    if (!Platform.isWindows) return 'Not applicable on this OS';
    try {
      final exePath = Platform.resolvedExecutable;
      final cmd =
          'New-NetFirewallRule -DisplayName "${BrandConfig.appName} (Inbound)" -Direction Inbound -Program "$exePath" -Action Allow -Profile Any -ErrorAction SilentlyContinue; '
          'New-NetFirewallRule -DisplayName "${BrandConfig.appName} TCP $appPort-$webPort" -Direction Inbound -Protocol TCP -LocalPort $appPort,$webPort -Action Allow -Profile Any -ErrorAction SilentlyContinue; '
          'New-NetFirewallRule -DisplayName "${BrandConfig.appName} UDP Discovery" -Direction Inbound -Protocol UDP -LocalPort 5353,53319 -Action Allow -Profile Any -ErrorAction SilentlyContinue';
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
    return 'sudo ufw allow $appPort/tcp && sudo ufw allow $webPort/tcp && sudo ufw allow 5353,53319/udp';
  }

  Future<NativeHotspotInfo> startLocalHotspot() async {
    if (Platform.isAndroid) {
      try {
        final res = await _channel.invokeMethod<Map<dynamic, dynamic>>('startLocalHotspot');
        if (res != null) {
          return NativeHotspotInfo(
            active: (res['active'] as bool?) ?? false,
            ssid: (res['ssid'] as String?) ?? '',
            passphrase: (res['passphrase'] as String?) ?? '',
            note: res['note'] as String?,
          );
        }
      } catch (e) {
        return NativeHotspotInfo(active: false, ssid: '', passphrase: '', note: '$e');
      }
    }

    if (Platform.isWindows) {
      try {
        final res = await _channel.invokeMethod<Map<dynamic, dynamic>>('startWindowsSoftAp');
        if (res != null) {
          return NativeHotspotInfo(
            active: (res['active'] as bool?) ?? false,
            ssid: (res['ssid'] as String?) ?? '',
            passphrase: (res['passphrase'] as String?) ?? '',
            note: res['note'] as String?,
          );
        }
      } catch (_) {}
      return const NativeHotspotInfo(
        active: false,
        ssid: '',
        passphrase: '',
        note: 'Open Windows Settings -> Network & Internet -> Mobile hotspot',
      );
    }

    if (Platform.isLinux) {
      try {
        final ssid = '${BrandConfig.appName}-${1000 + DateTime.now().millisecond}';
        final pass = 'LS${DateTime.now().millisecondsSinceEpoch % 10000000}';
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

  Future<void> stopLocalHotspot() async {
    if (Platform.isAndroid || Platform.isWindows) {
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
