import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/config/brand_config.dart';
import '../../core/state/engine_controller.dart';
import '../../core/theme/app_theme.dart';
import '../../platform/platform_bridge.dart';
import 'common_widgets.dart';

typedef QrConnectCallback = void Function(String ip, int port, String? pinnedFingerprint);

/// Unified bidirectional QR Hub (`My QR` | `Scan QR`) accessible from BOTH Receive and Send.
/// Eliminates the Android black-screen camera bug via explicit camera permission handling,
/// adds a glowing animated laser scan frame, torch toggle, and gallery image QR scan!
Future<void> openQrHubSheet(
  BuildContext context, {
  int initialTab = 0, // 0 = My QR, 1 = Scan QR
  required QrConnectCallback onConnectPeer,
}) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _QrHubSheet(
      initialTab: initialTab,
      onConnectPeer: onConnectPeer,
    ),
  );
}

class _QrHubSheet extends ConsumerStatefulWidget {
  const _QrHubSheet({
    required this.initialTab,
    required this.onConnectPeer,
  });

  final int initialTab;
  final QrConnectCallback onConnectPeer;

  @override
  ConsumerState<_QrHubSheet> createState() => _QrHubSheetState();
}

class _QrHubSheetState extends ConsumerState<_QrHubSheet>
    with SingleTickerProviderStateMixin {
  late int _tab;
  bool _copied = false;
  bool _cameraChecking = false;
  bool _cameraGranted = false;
  bool _cameraDeniedForever = false;
  bool _torchOn = false;
  bool _handledScan = false;
  MobileScannerController? _scannerCtrl;
  late final AnimationController _laserCtrl;

  @override
  void initState() {
    super.initState();
    _tab = widget.initialTab;
    _laserCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..repeat(reverse: true);
    if (_tab == 1 && PlatformBridge.isMobile) {
      _ensureCameraPermission();
    }
  }

  @override
  void dispose() {
    _laserCtrl.dispose();
    _scannerCtrl?.dispose();
    super.dispose();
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

  void _switchTab(int next) {
    if (next == _tab) return;
    setState(() => _tab = next);
    if (next == 1 && PlatformBridge.isMobile && !_cameraGranted) {
      _ensureCameraPermission();
    }
  }

  void _processRawQr(String raw) {
    if (_handledScan) return;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;

    // 1. Standard LocalShare JSON pairing payload
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map<String, dynamic>) {
        final ip = (decoded['ip'] as String?)?.trim();
        final port = (decoded['port'] as num?)?.toInt() ?? BrandConfig.defaultAppPort;
        final fp = decoded['fp'] as String?;
        if (ip != null && ip.isNotEmpty) {
          _handledScan = true;
          HapticFeedback.mediumImpact();
          Navigator.of(context).pop();
          widget.onConnectPeer(ip, port, fp);
          return;
        }
      }
    } catch (_) {}

    // 2. URL or plain "ip:port"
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
      Navigator.of(context).pop();
      widget.onConnectPeer(parts[0], port, null);
      return;
    }

    ref.read(engineControllerProvider.notifier).notifyToast('Not a valid ${BrandConfig.appName} QR code');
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
    } catch (e) {
      ref.read(engineControllerProvider.notifier).notifyToast('Could not read QR image');
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final st = ref.watch(engineControllerProvider);
    final alias = st.config?.alias ?? 'Device';
    final ipPort = '${st.primaryIp}:${st.appPort}';
    final qrData = st.qrPairingJson.isEmpty ? ipPort : st.qrPairingJson;
    final maxH = MediaQuery.of(context).size.height * 0.84;

    return Container(
      constraints: BoxConstraints(maxHeight: maxH, maxWidth: 520),
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: p.border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: p.isDark ? 0.5 : 0.16),
            blurRadius: 32,
            offset: const Offset(0, -6),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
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
            const SizedBox(height: 14),
            Row(
              children: [
                const BrandLogoMark(size: 26),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Pair Device',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: () => Navigator.of(context).pop(),
                  icon: Icon(LucideIcons.x, size: 18, color: p.muted),
                ),
              ],
            ),
            const SizedBox(height: 14),
            PrismSegmentedPill<int>(
              options: [
                const (value: 0, label: 'My QR Code', icon: LucideIcons.qrCode),
                (
                  value: 1,
                  label: PlatformBridge.isMobile ? 'Scan QR' : 'Connect by IP',
                  icon: PlatformBridge.isMobile ? LucideIcons.scanLine : LucideIcons.hash,
                ),
              ],
              selected: _tab,
              onChanged: _switchTab,
            ),
            const SizedBox(height: 18),
            Flexible(
              child: SingleChildScrollView(
                child: _tab == 0
                    ? _buildMyQrTab(p, alias, ipPort, qrData)
                    : PlatformBridge.isMobile
                        ? _buildMobileScannerTab(p)
                        : _buildDesktopQuickPairTab(p, st.primaryIp, st.appPort),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMyQrTab(AppPalette p, String alias, String ipPort, String qrData) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(22),
            boxShadow: [
              BoxShadow(
                color: p.primary.withValues(alpha: 0.25),
                blurRadius: 28,
                spreadRadius: -4,
              ),
            ],
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              QrImageView(
                data: qrData,
                size: 215,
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
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const BrandLogoMark(size: 36),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Text(
          alias,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 4),
        Text(
          'Either device can scan to start a two-way room',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12.5, color: p.muted),
        ),
        const SizedBox(height: 12),
        InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () {
            Clipboard.setData(ClipboardData(text: ipPort));
            HapticFeedback.lightImpact();
            setState(() => _copied = true);
            Future<void>.delayed(const Duration(seconds: 2), () {
              if (mounted) setState(() => _copied = false);
            });
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            decoration: BoxDecoration(
              color: p.surfaceAlt,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _copied ? p.emerald : p.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(ipPort, style: AppTheme.mono(size: 13.5, color: p.text)),
                const SizedBox(width: 8),
                Icon(
                  _copied ? LucideIcons.check : LucideIcons.copy,
                  size: 15,
                  color: _copied ? p.emerald : p.muted,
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
        height: 290,
        child: Center(child: CircularProgressIndicator()),
      );
    }

    if (!_cameraGranted) {
      return Container(
        height: 270,
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: p.surfaceAlt,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: p.border),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            TintedIconBadge(icon: LucideIcons.camera, color: p.cyan, size: 52, iconSize: 24),
            const SizedBox(height: 14),
            const Text(
              'Camera Permission Needed',
              style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(
              'Allow camera access to scan a peer QR code, or import a QR screenshot.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: p.muted),
            ),
            const SizedBox(height: 16),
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
                  label: const Text('From Gallery'),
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
          borderRadius: BorderRadius.circular(22),
          child: SizedBox(
            height: 290,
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
                // Animated glowing cyan scanner overlay
                IgnorePointer(
                  child: AnimatedBuilder(
                    animation: _laserCtrl,
                    builder: (_, _) => CustomPaint(
                      painter: _ScanFramePainter(
                        progress: _laserCtrl.value,
                        accent: p.cyan,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  bottom: 12,
                  left: 12,
                  right: 12,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _OverlayPillBtn(
                        icon: _torchOn ? LucideIcons.flashlightOff : LucideIcons.flashlight,
                        label: _torchOn ? 'Flash Off' : 'Flash',
                        onTap: () async {
                          await _scannerCtrl?.toggleTorch();
                          setState(() => _torchOn = !_torchOn);
                        },
                      ),
                      _OverlayPillBtn(
                        icon: LucideIcons.image,
                        label: 'Gallery',
                        onTap: _scanFromGallery,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          'Point at any ${BrandConfig.appName} QR code to pair instantly',
          style: TextStyle(fontSize: 12.5, color: p.muted),
        ),
      ],
    );
  }

  Widget _buildDesktopQuickPairTab(AppPalette p, String myIp, int defaultPort) {
    return _DesktopSmartIpForm(
      myIp: myIp,
      defaultPort: defaultPort,
      onConnect: (ip, port) {
        Navigator.of(context).pop();
        widget.onConnectPeer(ip, port, null);
      },
    );
  }
}

class _DesktopSmartIpForm extends StatefulWidget {
  const _DesktopSmartIpForm({
    required this.myIp,
    required this.defaultPort,
    required this.onConnect,
  });

  final String myIp;
  final int defaultPort;
  final void Function(String ip, int port) onConnect;

  @override
  State<_DesktopSmartIpForm> createState() => _DesktopSmartIpFormState();
}

class _DesktopSmartIpFormState extends State<_DesktopSmartIpForm> {
  final _ipCtrl = TextEditingController();
  late final TextEditingController _portCtrl;

  @override
  void initState() {
    super.initState();
    _portCtrl = TextEditingController(text: widget.defaultPort.toString());
  }

  @override
  void dispose() {
    _ipCtrl.dispose();
    _portCtrl.dispose();
    super.dispose();
  }

  String get _subnetPrefix {
    final parts = widget.myIp.split('.');
    if (parts.length == 4 && widget.myIp != '127.0.0.1') {
      return '${parts[0]}.${parts[1]}.${parts[2]}.';
    }
    return '';
  }

  void _submit() {
    var raw = _ipCtrl.text.trim();
    if (raw.isEmpty) return;
    // Smart Short-IP: typing "42" or ".42" auto-completes current subnet!
    if (raw.startsWith('.')) raw = raw.substring(1);
    if (RegExp(r'^\d{1,3}$').hasMatch(raw) && _subnetPrefix.isNotEmpty) {
      raw = '$_subnetPrefix$raw';
    }
    final port = int.tryParse(_portCtrl.text.trim()) ?? widget.defaultPort;
    widget.onConnect(raw, port);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_subnetPrefix.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              'Tip: Type just the last number (e.g. 42) to connect to ${_subnetPrefix}42',
              style: TextStyle(fontSize: 12.5, color: p.cyan),
            ),
          ),
        Row(
          children: [
            Expanded(
              flex: 3,
              child: TextField(
                controller: _ipCtrl,
                autofocus: true,
                onSubmitted: (_) => _submit(),
                style: AppTheme.mono(size: 14),
                decoration: InputDecoration(
                  hintText: _subnetPrefix.isNotEmpty ? '${_subnetPrefix}42 or 42' : '192.168.1.42',
                  prefixIcon: const Icon(LucideIcons.globe, size: 16),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _portCtrl,
                keyboardType: TextInputType.number,
                onSubmitted: (_) => _submit(),
                style: AppTheme.mono(size: 14),
                decoration: const InputDecoration(hintText: 'Port'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        PrismGradientButton(
          label: 'Connect Two-Way Room',
          icon: LucideIcons.arrowRight,
          onPressed: _submit,
        ),
      ],
    );
  }
}

class _OverlayPillBtn extends StatelessWidget {
  const _OverlayPillBtn({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black.withValues(alpha: 0.62),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: Colors.white),
              const SizedBox(width: 6),
              Text(
                label,
                style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ScanFramePainter extends CustomPainter {
  const _ScanFramePainter({required this.progress, required this.accent});

  final double progress;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final boxSize = size.shortestSide * 0.66;
    final left = (size.width - boxSize) / 2;
    final top = (size.height - boxSize) / 2 - 12;
    final rect = Rect.fromLTWH(left, top, boxSize, boxSize);

    // Dim outside the scan window
    final dimPath = Path()
      ..addRect(Offset.zero & size)
      ..addRRect(RRect.fromRectAndRadius(rect, const Radius.circular(18)))
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(dimPath, Paint()..color = Colors.black.withValues(alpha: 0.45));

    // Glowing corner brackets
    final cornerPaint = Paint()
      ..color = accent
      ..strokeWidth = 3.2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    const len = 26.0;
    // Top-left
    canvas.drawLine(Offset(rect.left, rect.top + len), Offset(rect.left, rect.top), cornerPaint);
    canvas.drawLine(Offset(rect.left, rect.top), Offset(rect.left + len, rect.top), cornerPaint);
    // Top-right
    canvas.drawLine(Offset(rect.right - len, rect.top), Offset(rect.right, rect.top), cornerPaint);
    canvas.drawLine(Offset(rect.right, rect.top), Offset(rect.right, rect.top + len), cornerPaint);
    // Bottom-left
    canvas.drawLine(Offset(rect.left, rect.bottom - len), Offset(rect.left, rect.bottom), cornerPaint);
    canvas.drawLine(Offset(rect.left, rect.bottom), Offset(rect.left + len, rect.bottom), cornerPaint);
    // Bottom-right
    canvas.drawLine(Offset(rect.right - len, rect.bottom), Offset(rect.right, rect.bottom), cornerPaint);
    canvas.drawLine(Offset(rect.right, rect.bottom), Offset(rect.right, rect.bottom - len), cornerPaint);

    // Smooth animated laser line
    final y = rect.top + 12 + (rect.height - 24) * progress;
    final laserPaint = Paint()
      ..shader = LinearGradient(
        colors: [
          accent.withValues(alpha: 0.0),
          accent,
          accent.withValues(alpha: 0.0),
        ],
      ).createShader(Rect.fromLTWH(rect.left + 8, y - 1, rect.width - 16, 2))
      ..strokeWidth = 2.4;
    canvas.drawLine(Offset(rect.left + 8, y), Offset(rect.right - 8, y), laserPaint);
  }

  @override
  bool shouldRepaint(covariant _ScanFramePainter old) => old.progress != progress;
}
