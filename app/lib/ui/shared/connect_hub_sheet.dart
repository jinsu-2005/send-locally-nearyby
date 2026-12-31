import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/config/brand_config.dart';
import '../../core/models/engine_models.dart';
import '../../core/state/engine_controller.dart';
import '../../core/theme/app_theme.dart';
import '../../platform/platform_bridge.dart';
import 'common_widgets.dart';
import 'hotspot_sheet.dart';

typedef PeerConnectCallback = void Function(String ip, int port, String? pinnedFingerprint);

/// Unified Connect-First Hub opened from the center Dock `Connect` button (mobile)
/// or sidebar `Quick Connect` button (desktop).
/// Tabs: `My QR` · `Scan QR` (mobile) · `Enter IP` + built-in Direct Offline Hotspot helper.
Future<void> openConnectHubSheet(
  BuildContext context, {
  int initialTab = 0, // 0 = My QR, 1 = Scan QR (mobile) / Enter IP (desktop), 2 = Enter IP (mobile)
  required PeerConnectCallback onConnectPeer,
}) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _ConnectHubSheet(
      initialTab: initialTab,
      onConnectPeer: onConnectPeer,
    ),
  );
}

class _ConnectHubSheet extends ConsumerStatefulWidget {
  const _ConnectHubSheet({
    required this.initialTab,
    required this.onConnectPeer,
  });

  final int initialTab;
  final PeerConnectCallback onConnectPeer;

  @override
  ConsumerState<_ConnectHubSheet> createState() => _ConnectHubSheetState();
}

class _ConnectHubSheetState extends ConsumerState<_ConnectHubSheet> {
  // Logical tabs: 'my_qr' | 'scan_qr' | 'enter_ip'
  late String _tab;
  bool _copiedIp = false;
  bool _cameraChecking = false;
  bool _cameraGranted = false;
  bool _cameraDeniedForever = false;
  bool _torchOn = false;
  bool _handledScan = false;
  bool _connecting = false;
  bool _togglingHotspot = false;
  MobileScannerController? _scannerCtrl;

  final _ipCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (PlatformBridge.isMobile) {
      _tab = widget.initialTab == 1
          ? 'scan_qr'
          : widget.initialTab == 2
              ? 'enter_ip'
              : 'my_qr';
    } else {
      _tab = widget.initialTab == 0 ? 'my_qr' : 'enter_ip';
    }
    if (_tab == 'scan_qr' && PlatformBridge.isMobile) {
      _ensureCameraPermission();
    }
  }

  @override
  void dispose() {
    _ipCtrl.dispose();
    _scannerCtrl?.dispose();
    super.dispose();
  }

  void _closeSheet() {
    FocusManager.instance.primaryFocus?.unfocus();
    Navigator.of(context).pop();
  }

  Future<void> _ensureCameraPermission() async {
    if (!PlatformBridge.isMobile) return;
    setState(() => _cameraChecking = true);
    try {
      var status = await Permission.camera.status;
      if (!status.isGranted) {
        status = await Permission.camera.request();
      }
      if (!mounted) return;
      if (status.isGranted) {
        _scannerCtrl ??= MobileScannerController(
          detectionSpeed: DetectionSpeed.normal,
          facing: CameraFacing.back,
        );
        setState(() {
          _cameraGranted = true;
          _cameraDeniedForever = false;
          _cameraChecking = false;
        });
      } else {
        setState(() {
          _cameraGranted = false;
          _cameraDeniedForever = status.isPermanentlyDenied;
          _cameraChecking = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _cameraGranted = false;
          _cameraChecking = false;
        });
      }
    }
  }

  void _switchTab(String next) {
    if (next == _tab) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _tab = next);
    if (next == 'scan_qr' && PlatformBridge.isMobile && !_cameraGranted) {
      _ensureCameraPermission();
    }
  }

  void _processRawQr(String raw) {
    if (_handledScan) return;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;

    // 1. Standard Wi-Fi Hotspot QR (`WIFI:T:WPA;S:<ssid>;P:<pass>;;`)
    if (trimmed.toUpperCase().startsWith('WIFI:')) {
      final ssidMatch = RegExp(r'S:([^;]*)').firstMatch(trimmed);
      final passMatch = RegExp(r'P:([^;]*)').firstMatch(trimmed);
      final ssid = ssidMatch?.group(1)?.trim() ?? '';
      final pass = passMatch?.group(1)?.trim() ?? '';
      if (ssid.isNotEmpty) {
        _handledScan = true;
        HapticFeedback.mediumImpact();
        if (pass.isNotEmpty) {
          Clipboard.setData(ClipboardData(text: pass));
        }
        _closeSheet();
        ref.read(engineControllerProvider.notifier).notifyToast(
              pass.isNotEmpty
                  ? 'Join Wi-Fi "$ssid" — password copied!'
                  : 'Join Wi-Fi "$ssid" in your device Wi-Fi settings',
              kind: 'success',
            );
        return;
      }
    }

    // 2. LocalShare JSON pairing payload
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map<String, dynamic>) {
        final ip = (decoded['ip'] as String?)?.trim();
        final port = (decoded['port'] as num?)?.toInt() ?? BrandConfig.defaultAppPort;
        final fp = decoded['fp'] as String?;
        if (ip != null && ip.isNotEmpty) {
          _handledScan = true;
          HapticFeedback.mediumImpact();
          _closeSheet();
          widget.onConnectPeer(ip, port, fp);
          return;
        }
      }
    } catch (_) {}

    // 2. URL or plain "ip[:port]"
    final cleaned = trimmed
        .replaceFirst(RegExp(r'^https?://'), '')
        .split('/')
        .first
        .split('?')
        .first;
    final parts = cleaned.split(':');
    if (parts.isNotEmpty && RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(parts[0])) {
      final port = parts.length > 1
          ? (int.tryParse(parts[1]) ?? BrandConfig.defaultAppPort)
          : BrandConfig.defaultAppPort;
      _handledScan = true;
      HapticFeedback.mediumImpact();
      _closeSheet();
      widget.onConnectPeer(parts[0], port, null);
      return;
    }

    ref
        .read(engineControllerProvider.notifier)
        .notifyToast('Not a valid ${BrandConfig.appName} QR code');
  }

  Future<void> _scanFromGallery() async {
    if (!PlatformBridge.isMobile) return;
    try {
      final picked = await FilePicker.platform.pickFiles(type: FileType.image);
      final path = picked?.files.singleOrNull?.path;
      if (path == null || path.isEmpty) return;

      _scannerCtrl ??= MobileScannerController(autoStart: false);
      final capture = await _scannerCtrl!.analyzeImage(path);
      final raw = capture?.barcodes.firstOrNull?.rawValue;
      if (raw != null && raw.isNotEmpty) {
        _processRawQr(raw);
      } else {
        ref.read(engineControllerProvider.notifier).notifyToast('No QR code found in image');
      }
    } catch (_) {
      ref.read(engineControllerProvider.notifier).notifyToast('Could not read QR image');
    }
  }

  String _resolveTypedIp(String raw, String subnetPrefix) {
    var ip = raw.trim().replaceFirst(RegExp(r'^https?://'), '').split('/').first;
    if (ip.startsWith('.')) ip = ip.substring(1);
    final hostOnly = ip.split(':').first;
    if (RegExp(r'^\d{1,3}$').hasMatch(hostOnly) && subnetPrefix.isNotEmpty) {
      return '$subnetPrefix$hostOnly';
    }
    return hostOnly;
  }

  int _resolveTypedPort(String raw, int fallbackPort) {
    final cleaned = raw.trim().replaceFirst(RegExp(r'^https?://'), '').split('/').first;
    final parts = cleaned.split(':');
    if (parts.length > 1) {
      return int.tryParse(parts[1]) ?? fallbackPort;
    }
    return fallbackPort;
  }

  void _submitManualIp(AppEngineState st) {
    final raw = _ipCtrl.text.trim();
    if (raw.isEmpty || _connecting) return;

    final parts = st.primaryIp.split('.');
    final subnetPrefix =
        parts.length == 4 && st.hasLanConnection ? '${parts[0]}.${parts[1]}.${parts[2]}.' : '';
    final ip = _resolveTypedIp(raw, subnetPrefix);
    final port = _resolveTypedPort(raw, st.config?.appPort ?? BrandConfig.defaultAppPort);

    if (!RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(ip)) {
      ref
          .read(engineControllerProvider.notifier)
          .notifyToast('Enter a valid IP (e.g. ${subnetPrefix.isNotEmpty ? '${subnetPrefix}89' : '192.168.1.42'})');
      return;
    }

    setState(() => _connecting = true);
    HapticFeedback.mediumImpact();
    _closeSheet();
    widget.onConnectPeer(ip, port, null);
  }

  Future<void> _toggleHotspot(bool enable) async {
    if (_togglingHotspot) return;
    setState(() => _togglingHotspot = true);
    try {
      await ref.read(engineControllerProvider.notifier).toggleLocalHotspot(enable);
    } finally {
      if (mounted) setState(() => _togglingHotspot = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final st = ref.watch(engineControllerProvider);

    // Auto-close QR sheet the instant another device scans & requests/connects
    // so the Accept popup or Share Room appears immediately on top!
    ref.listen<IncomingSessionRequestModel?>(
      engineControllerProvider.select((s) => s.pendingRequest),
      (prev, next) {
        if (prev == null && next != null && mounted) {
          _closeSheet();
        }
      },
    );
    ref.listen<String?>(
      engineControllerProvider.select((s) => s.autoOpenSessionId),
      (prev, next) {
        if (next != null && next.isNotEmpty && mounted) {
          _closeSheet();
        }
      },
    );

    final alias = st.config?.alias ?? 'This Device';
    final qrData = st.qrPairingJson.isEmpty ? '${st.primaryIp}:${st.appPort}' : st.qrPairingJson;
    final inset = MediaQuery.of(context).viewInsets.bottom;
    final maxH = MediaQuery.of(context).size.height * 0.88;

    return Padding(
      padding: EdgeInsets.fromLTRB(12, 0, 12, 12 + inset),
      child: Center(
        heightFactor: 1.0,
        child: Container(
          constraints: BoxConstraints(maxHeight: maxH, maxWidth: 520),
          decoration: BoxDecoration(
            color: p.surface,
            borderRadius: BorderRadius.circular(26),
            border: Border.all(color: p.border),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: p.isDark ? 0.52 : 0.16),
                blurRadius: 30,
                offset: const Offset(0, -6),
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: p.border,
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    const BrandLogoMark(size: 26),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'Connect Device',
                        style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: _closeSheet,
                      icon: Icon(LucideIcons.x, size: 18, color: p.muted),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                PrismSegmentedPill<String>(
                  options: [
                    const (value: 'my_qr', label: 'My QR', icon: LucideIcons.qrCode),
                    if (PlatformBridge.isMobile)
                      const (value: 'scan_qr', label: 'Scan QR', icon: LucideIcons.scanLine),
                    const (value: 'enter_ip', label: 'Enter IP', icon: LucideIcons.hash),
                  ],
                  selected: _tab,
                  onChanged: _switchTab,
                ),
                const SizedBox(height: 16),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_tab == 'my_qr')
                          _buildMyQrTab(p, st, alias, qrData)
                        else if (_tab == 'scan_qr' && PlatformBridge.isMobile)
                          _buildMobileScannerTab(p)
                        else
                          _buildEnterIpTab(p, st),
                        const SizedBox(height: 16),
                        _buildHotspotHelper(p, st),
                      ],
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

  Widget _buildMyQrTab(AppPalette p, AppEngineState st, String alias, String qrData) {
    // When Offline Hotspot is active, show ONLY the single Wi-Fi Join QR (never two stacked QRs!)
    if (st.hotspot?.active == true) {
      final hs = st.hotspot!;
      final canCustomize = Platform.isWindows || Platform.isLinux;
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
              boxShadow: [
                BoxShadow(
                  color: p.amber.withValues(alpha: 0.24),
                  blurRadius: 22,
                  spreadRadius: -4,
                ),
              ],
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                QrImageView(
                  data: hs.wifiQrPayload,
                  size: 196,
                  backgroundColor: Colors.white,
                  errorCorrectionLevel: QrErrorCorrectLevel.H,
                ),
                Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: const BrandLogoMark(size: 30),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          StatusDotPill(label: 'Offline Hotspot Active', color: p.amber),
          const SizedBox(height: 8),
          SelectableText(
            hs.ssid,
            style: AppTheme.mono(size: 14, weight: FontWeight.w700, color: p.text),
          ),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            decoration: BoxDecoration(
              color: p.surfaceAlt,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: p.cyan.withValues(alpha: 0.35)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Password: ',
                  style: TextStyle(fontSize: 12, color: p.muted, fontWeight: FontWeight.w600),
                ),
                SelectableText(
                  hs.formattedPassphrase,
                  style: AppTheme.mono(size: 14.5, weight: FontWeight.w800, color: p.cyan),
                ),
                const SizedBox(width: 6),
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: hs.passphrase));
                    HapticFeedback.lightImpact();
                    ref
                        .read(engineControllerProvider.notifier)
                        .notifyToast('Copied password', kind: 'success');
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(LucideIcons.copy, size: 14, color: p.cyan),
                  ),
                ),
                if (canCustomize) ...[
                  const SizedBox(width: 2),
                  InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => openHotspotEditSheet(context, ref),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(LucideIcons.pencil, size: 14, color: p.muted),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '1. Scan this QR or join this Wi-Fi on the other device.\n'
            '2. Open ${BrandConfig.appName} — devices connect automatically.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11.5, color: p.muted, height: 1.4),
          ),
        ],
      );
    }

    // When completely offline (no Wi-Fi and no Hotspot), NEVER show a broken 127.0.0.1 QR!
    if (!st.hasLanConnection) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
        decoration: BoxDecoration(
          color: p.surfaceAlt.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: p.border),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TintedIconBadge(
              icon: LucideIcons.wifiOff,
              color: p.amber,
              size: 52,
              iconSize: 22,
            ),
            const SizedBox(height: 12),
            const Text(
              'No Wi-Fi Connected',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 5),
            Text(
              'Connect both devices to the same Wi-Fi, or turn on Offline Hotspot below.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: p.muted, height: 1.35),
            ),
          ],
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(20),
            boxShadow: [
              BoxShadow(
                color: p.primary.withValues(alpha: 0.20),
                blurRadius: 22,
                spreadRadius: -4,
              ),
            ],
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              QrImageView(
                data: qrData,
                size: 198,
                backgroundColor: Colors.white,
                errorCorrectionLevel: QrErrorCorrectLevel.H,
                eyeStyle: const QrEyeStyle(
                  eyeShape: QrEyeShape.circle,
                  color: Color(0xFF0A1224),
                ),
                dataModuleStyle: const QrDataModuleStyle(
                  dataModuleShape: QrDataModuleShape.circle,
                  color: Color(0xFF0A1224),
                ),
              ),
              Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: const BrandLogoMark(size: 30),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Text(
          alias,
          style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 4),
        Text(
          'Scan from another device to connect',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: p.muted),
        ),
        const SizedBox(height: 10),
        InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () {
            Clipboard.setData(ClipboardData(text: st.primaryIp));
            HapticFeedback.lightImpact();
            setState(() => _copiedIp = true);
            Future<void>.delayed(const Duration(seconds: 2), () {
              if (mounted) setState(() => _copiedIp = false);
            });
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: p.surfaceAlt,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _copiedIp ? p.emerald : p.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'IP: ${st.primaryIp}',
                  style: AppTheme.mono(size: 13.5, weight: FontWeight.w600, color: p.text),
                ),
                const SizedBox(width: 8),
                Icon(
                  _copiedIp ? LucideIcons.check : LucideIcons.copy,
                  size: 14,
                  color: _copiedIp ? p.emerald : p.cyan,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildMobileScannerTab(AppPalette p) {
    if (_cameraChecking) {
      return const SizedBox(
        height: 260,
        child: Center(child: CircularProgressIndicator()),
      );
    }

    if (!_cameraGranted) {
      return Container(
        height: 250,
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: p.surfaceAlt,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: p.border),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            TintedIconBadge(icon: LucideIcons.camera, color: p.cyan, size: 48, iconSize: 22),
            const SizedBox(height: 12),
            const Text(
              'Camera Permission Needed',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(
              'Allow camera to scan a peer QR code, or pick a QR screenshot.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: p.muted),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: _cameraDeniedForever
                      ? () => openAppSettings()
                      : _ensureCameraPermission,
                  icon: const Icon(LucideIcons.camera, size: 15),
                  label: Text(_cameraDeniedForever ? 'Open Settings' : 'Allow Camera'),
                ),
                OutlinedButton.icon(
                  onPressed: _scanFromGallery,
                  icon: const Icon(LucideIcons.image, size: 15),
                  label: const Text('Gallery'),
                ),
              ],
            ),
          ],
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: SizedBox(
            height: 265,
            child: Stack(
              fit: StackFit.expand,
              children: [
                MobileScanner(
                  controller: _scannerCtrl,
                  onDetect: (capture) {
                    final raw = capture.barcodes.firstOrNull?.rawValue;
                    if (raw != null && raw.isNotEmpty) {
                      _processRawQr(raw);
                    }
                  },
                ),
                IgnorePointer(
                  child: Center(
                    child: Container(
                      width: 196,
                      height: 196,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: p.cyan, width: 2.5),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  right: 10,
                  top: 10,
                  child: Material(
                    color: Colors.black54,
                    shape: const CircleBorder(),
                    child: IconButton(
                      tooltip: 'Flashlight',
                      onPressed: () async {
                        await _scannerCtrl?.toggleTorch();
                        if (mounted) setState(() => _torchOn = !_torchOn);
                      },
                      icon: Icon(
                        _torchOn ? LucideIcons.flashlightOff : LucideIcons.flashlight,
                        color: _torchOn ? p.amber : Colors.white,
                        size: 18,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: Text(
                'Point at the other device\'s QR code',
                style: TextStyle(fontSize: 12.5, color: p.muted),
              ),
            ),
            OutlinedButton.icon(
              onPressed: _scanFromGallery,
              icon: const Icon(LucideIcons.image, size: 14),
              label: const Text('Gallery'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildEnterIpTab(AppPalette p, AppEngineState st) {
    final parts = st.primaryIp.split('.');
    final subnetPrefix =
        parts.length == 4 && st.hasLanConnection ? '${parts[0]}.${parts[1]}.${parts[2]}.' : '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Crystal-clear "Your IP" banner so nobody ever wonders where the IP is!
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
          decoration: BoxDecoration(
            color: p.surfaceAlt.withValues(alpha: 0.8),
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: p.border),
          ),
          child: Row(
            children: [
              Icon(LucideIcons.wifi, size: 16, color: st.hasLanConnection ? p.emerald : p.amber),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'This Device\'s IP',
                      style: TextStyle(fontSize: 11, color: p.muted, fontWeight: FontWeight.w600),
                    ),
                    Text(
                      st.hasLanConnection ? st.primaryIp : 'Connect to Wi-Fi or Hotspot',
                      style: AppTheme.mono(size: 14, weight: FontWeight.w700, color: p.text),
                    ),
                  ],
                ),
              ),
              if (st.hasLanConnection)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Copy IP',
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: st.primaryIp));
                    HapticFeedback.lightImpact();
                    ref
                        .read(engineControllerProvider.notifier)
                        .notifyToast('Copied ${st.primaryIp}');
                  },
                  icon: Icon(LucideIcons.copy, size: 15, color: p.cyan),
                ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Text(
          'Other Device\'s IP Address',
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: p.text),
        ),
        const SizedBox(height: 4),
        Text(
          subnetPrefix.isNotEmpty
              ? 'Type their full IP, or just the last number (e.g. 89 → ${subnetPrefix}89)'
              : 'Type the IP address shown on the other device\'s Home screen',
          style: TextStyle(fontSize: 12, color: p.muted),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _ipCtrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          style: AppTheme.mono(size: 15, weight: FontWeight.w600),
          onSubmitted: (_) => _submitManualIp(st),
          decoration: InputDecoration(
            hintText: subnetPrefix.isNotEmpty ? '${subnetPrefix}89 or 89' : '192.168.1.42',
            prefixIcon: Icon(LucideIcons.globe, size: 17, color: p.cyan),
          ),
        ),
        const SizedBox(height: 14),
        PrismGradientButton(
          label: _connecting ? 'Connecting...' : 'Connect',
          icon: LucideIcons.arrowRight,
          onPressed: _connecting ? null : () => _submitManualIp(st),
        ),
      ],
    );
  }

  Widget _buildHotspotHelper(AppPalette p, AppEngineState st) {
    final active = st.hotspot?.active == true;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
      decoration: BoxDecoration(
        color: active
            ? p.amber.withValues(alpha: p.isDark ? 0.13 : 0.08)
            : p.surfaceAlt.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(
          color: active ? p.amber.withValues(alpha: 0.45) : p.border.withValues(alpha: 0.7),
        ),
      ),
      child: Row(
        children: [
          TintedIconBadge(
            icon: LucideIcons.radio,
            color: p.amber,
            size: 34,
            iconSize: 16,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Offline Hotspot',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                ),
                Text(
                  active
                      ? (Platform.isAndroid && st.hotspot?.disablesWifi == true
                          ? 'Active · Wi-Fi paused while on'
                          : 'Active · ${st.hotspot!.ssid}')
                      : 'Direct Wi-Fi between devices — no router needed',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: p.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Switch(
            value: active,
            onChanged: _togglingHotspot
                ? null
                : (v) async {
                    await _toggleHotspot(v);
                    if (v && mounted) setState(() => _tab = 'my_qr');
                  },
          ),
        ],
      ),
    );
  }
}
