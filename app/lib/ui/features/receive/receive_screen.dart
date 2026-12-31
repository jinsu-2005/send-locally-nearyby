import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/models/engine_models.dart';
import '../../../core/state/engine_controller.dart';
import '../../../core/theme/app_theme.dart';
import '../../../platform/platform_bridge.dart';
import '../../shared/common_widgets.dart';
import '../../shared/qr_hub_sheet.dart';
import '../../shell/app_shell.dart';
import '../session/live_session_sheet.dart';

class ReceiveScreen extends ConsumerStatefulWidget {
  const ReceiveScreen({super.key});

  @override
  ConsumerState<ReceiveScreen> createState() => _ReceiveScreenState();
}

class _ReceiveScreenState extends ConsumerState<ReceiveScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _radarCtrl;
  bool _copiedIp = false;

  @override
  void initState() {
    super.initState();
    _radarCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3400),
    )..repeat();
  }

  @override
  void dispose() {
    _radarCtrl.dispose();
    super.dispose();
  }

  void _renameDeviceDialog(String currentAlias) {
    final ctrl = TextEditingController(text: currentAlias);
    final p = context.palette;
    showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: p.border),
        ),
        title: const Text('Device Name'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Enter visible device name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              final next = ctrl.text.trim();
              if (next.isEmpty) return;
              Navigator.of(context).pop();
              await ref
                  .read(engineControllerProvider.notifier)
                  .updateSettings(alias: next);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  Future<void> _connectFromQr(String ip, int port, String? fp) async {
    final sess = await ref.read(engineControllerProvider.notifier).connectToPeer(
          ip: ip,
          port: port,
          pinnedFingerprint: fp,
        );
    if (sess != null && mounted) {
      openLiveSessionSheet(context, sess.sessionId);
    }
  }

  String _quickSaveCaption(String mode) {
    switch (mode) {
      case 'off':
        return 'Incoming requests blocked';
      case 'auto_save':
        return 'Auto-saves files without asking';
      default:
        return 'Asks before saving incoming items';
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final st = ref.watch(engineControllerProvider);
    final activeTab = ref.watch(activeTabIndexProvider);
    final cfg = st.config;
    final receiveMode = cfg?.receiveMode ?? 'ask';
    final isReady = receiveMode != 'off';
    final ipPort = '${st.primaryIp}:${st.appPort}';
    final activeTransfer = st.primaryActiveTransfer;
    final isDesktop = MediaQuery.of(context).size.width >= 760;

    // Automatically pause radar animation when off-tab or minimized (0% idle GPU & lower Windows RAM!)
    final animateRadar = isReady && st.windowVisible && activeTab == 0;

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        18,
        10,
        18,
        isDesktop ? 24 : (st.appSessions.isNotEmpty ? 168 : 108),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (isDesktop && st.appSessions.isNotEmpty) ...[
                LiveSessionBanner(sessions: st.appSessions),
                const SizedBox(height: 14),
              ],
              if (st.pendingRequest != null) ...[
                _IncomingRequestCard(request: st.pendingRequest!),
                const SizedBox(height: 14),
              ],
              if (activeTransfer != null) ...[
                ActiveTransferCard(
                  transfer: activeTransfer,
                  onPauseResume: () {
                    final ctrl = ref.read(engineControllerProvider.notifier);
                    if (activeTransfer.status == 'paused') {
                      ctrl.resumeTransfer(activeTransfer.transferId);
                    } else {
                      ctrl.pauseTransfer(activeTransfer.transferId);
                    }
                  },
                  onCancel: () => ref
                      .read(engineControllerProvider.notifier)
                      .cancelTransfer(activeTransfer.transferId),
                ),
                const SizedBox(height: 14),
              ],

              // Hero Prism Sonar Card
              SurfaceCard(
                padding: const EdgeInsets.fromLTRB(22, 26, 22, 24),
                radius: 24,
                glowColor: isReady ? p.emerald : null,
                tintColor: isReady ? p.emerald : null,
                borderColor: isReady
                    ? p.emerald.withValues(alpha: p.isDark ? 0.30 : 0.35)
                    : null,
                child: Column(
                  children: [
                    // 120Hz Smooth Concentric Sonar Radar
                    TickerMode(
                      enabled: animateRadar,
                      child: SizedBox(
                        width: 156,
                        height: 156,
                        child: RepaintBoundary(
                          child: AnimatedBuilder(
                            animation: _radarCtrl,
                            builder: (_, child) => CustomPaint(
                              painter: _SonarRadarPainter(
                                progress: _radarCtrl.value,
                                active: isReady,
                                primaryColor: isReady ? p.emerald : p.muted,
                                secondaryColor: p.cyan,
                              ),
                              child: Center(child: child),
                            ),
                            child: Container(
                              width: 68,
                              height: 68,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: isReady
                                    ? LinearGradient(
                                        begin: Alignment.topLeft,
                                        end: Alignment.bottomRight,
                                        colors: [p.emerald, p.cyan],
                                      )
                                    : null,
                                color: isReady ? null : p.surfaceAlt,
                                boxShadow: isReady
                                    ? [
                                        BoxShadow(
                                          color: p.emerald.withValues(alpha: 0.45),
                                          blurRadius: 22,
                                          spreadRadius: 2,
                                        ),
                                      ]
                                    : null,
                              ),
                              child: Icon(
                                isReady ? LucideIcons.radar : LucideIcons.shieldOff,
                                size: 30,
                                color: isReady ? Colors.white : p.muted,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),

                    const SizedBox(height: 12),

                    // Device Name + inline quick rename
                    InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: cfg == null ? null : () => _renameDeviceDialog(cfg.alias),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                cfg?.alias ?? 'Starting...',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.5,
                                ),
                              ),
                            ),
                            const SizedBox(width: 7),
                            Icon(LucideIcons.pencil, size: 14, color: p.muted),
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(height: 8),

                    StatusDotPill(
                      label: isReady ? 'Ready to Receive' : 'Receive Paused',
                      color: isReady ? p.emerald : p.muted,
                    ),

                    const SizedBox(height: 14),

                    // Copyable IP:Port Glass Pill
                    InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () {
                        Clipboard.setData(ClipboardData(text: ipPort));
                        HapticFeedback.lightImpact();
                        setState(() => _copiedIp = true);
                        ref
                            .read(engineControllerProvider.notifier)
                            .notifyToast('Copied $ipPort');
                        Future<void>.delayed(const Duration(seconds: 2), () {
                          if (mounted) setState(() => _copiedIp = false);
                        });
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                        decoration: BoxDecoration(
                          color: p.surfaceAlt.withValues(alpha: p.isDark ? 0.8 : 0.9),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: _copiedIp ? p.emerald : p.border,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(LucideIcons.wifi, size: 14, color: p.cyan),
                            const SizedBox(width: 8),
                            Text(
                              ipPort,
                              style: AppTheme.mono(size: 13.5, weight: FontWeight.w600, color: p.text),
                            ),
                            const SizedBox(width: 9),
                            Icon(
                              _copiedIp ? LucideIcons.check : LucideIcons.copy,
                              size: 14,
                              color: _copiedIp ? p.emerald : p.muted,
                            ),
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(height: 22),

                    // Dual Bidirectional Pairing Buttons (Show QR + Scan QR)
                    Row(
                      children: [
                        Expanded(
                          child: PrismGradientButton(
                            label: 'Show QR',
                            icon: LucideIcons.qrCode,
                            colors: [p.primary, p.cyan],
                            onPressed: () => openQrHubSheet(
                              context,
                              initialTab: 0,
                              onConnectPeer: _connectFromQr,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => openQrHubSheet(
                              context,
                              initialTab: 1,
                              onConnectPeer: _connectFromQr,
                            ),
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 13),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            icon: Icon(
                              PlatformBridge.isMobile
                                  ? LucideIcons.scanLine
                                  : LucideIcons.hash,
                              size: 17,
                              color: p.cyan,
                            ),
                            label: Text(
                              PlatformBridge.isMobile ? 'Scan QR' : 'Pair IP',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 14),

              // Crystal-Clear Quick Save Card
              SurfaceCard(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        TintedIconBadge(
                          icon: LucideIcons.zap,
                          color: receiveMode == 'auto_save'
                              ? p.emerald
                              : receiveMode == 'off'
                                  ? p.muted
                                  : p.primary,
                          size: 36,
                          iconSize: 17,
                        ),
                        const SizedBox(width: 11),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Quick Save',
                                style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                              ),
                              const SizedBox(height: 1),
                              Text(
                                _quickSaveCaption(receiveMode),
                                style: TextStyle(fontSize: 12, color: p.muted),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    PrismSegmentedPill<String>(
                      options: const [
                        (value: 'off', label: 'Off', icon: LucideIcons.shieldOff),
                        (value: 'ask', label: 'Ask', icon: LucideIcons.shieldCheck),
                        (value: 'auto_save', label: 'Auto On', icon: LucideIcons.zap),
                      ],
                      selected: receiveMode,
                      accentColor: receiveMode == 'auto_save' ? p.emerald : p.primary,
                      onChanged: (mode) => ref
                          .read(engineControllerProvider.notifier)
                          .updateSettings(receiveMode: mode),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SonarRadarPainter extends CustomPainter {
  const _SonarRadarPainter({
    required this.progress,
    required this.active,
    required this.primaryColor,
    required this.secondaryColor,
  });

  final double progress;
  final bool active;
  final Color primaryColor;
  final Color secondaryColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final maxR = size.shortestSide / 2;

    // Static subtle guide rings
    for (final frac in [0.55, 0.78, 0.98]) {
      canvas.drawCircle(
        center,
        maxR * frac,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = primaryColor.withValues(alpha: active ? 0.14 : 0.08),
      );
    }

    if (!active) return;

    // Dual staggered expanding concentric ripples
    for (final phase in [0.0, 0.5]) {
      final t = (progress + phase) % 1.0;
      final r = 34 + (maxR - 34) * Curves.easeOut.transform(t);
      final alpha = (1.0 - t) * 0.42;
      canvas.drawCircle(
        center,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8
          ..color = Color.lerp(primaryColor, secondaryColor, t)!.withValues(alpha: alpha),
      );
    }

    // Gentle rotating radar sweep sector
    final sweepAngle = progress * math.pi * 2;
    final rect = Rect.fromCircle(center: center, radius: maxR * 0.95);
    final sweepPaint = Paint()
      ..shader = SweepGradient(
        startAngle: 0,
        endAngle: math.pi * 0.65,
        colors: [
          secondaryColor.withValues(alpha: 0.0),
          primaryColor.withValues(alpha: 0.22),
        ],
        transform: GradientRotation(sweepAngle),
      ).createShader(rect);
    canvas.drawCircle(center, maxR * 0.95, sweepPaint);
  }

  @override
  bool shouldRepaint(covariant _SonarRadarPainter old) =>
      old.progress != progress || old.active != active;
}

class _IncomingRequestCard extends ConsumerWidget {
  const _IncomingRequestCard({required this.request});

  final IncomingSessionRequestModel request;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.palette;
    final hasItems = request.itemCount > 0;
    final lowDisk = request.freeDiskBytes > 0 &&
        request.totalBytes + (32 * 1024 * 1024) > request.freeDiskBytes;

    return SurfaceCard(
      borderColor: p.primary.withValues(alpha: 0.65),
      glowColor: p.primary,
      tintColor: p.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              TintedIconBadge(
                icon: osIcon(request.peerOs),
                color: osAccentColor(request.peerOs, p),
                size: 42,
                iconSize: 20,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      request.peerAlias,
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5),
                    ),
                    Text(
                      '${request.peerIp} · Code ${request.verificationCode}',
                      style: AppTheme.mono(size: 12, color: p.muted),
                    ),
                  ],
                ),
              ),
              StatusDotPill(label: 'Incoming', color: p.primary),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  hasItems
                      ? '${request.itemCount} item(s) · ${formatBytes(request.totalBytes)}'
                      : 'Two-way session request',
                  style: AppTheme.mono(size: 12.5, weight: FontWeight.w600, color: p.text),
                ),
              ),
              Text(
                'Free: ${formatBytes(request.freeDiskBytes)}',
                style: AppTheme.mono(
                  size: 12,
                  color: lowDisk ? p.danger : p.muted,
                ),
              ),
            ],
          ),
          if (request.previewNames.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              request.previewNames.join(', '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: p.muted),
            ),
          ],
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => ref
                      .read(engineControllerProvider.notifier)
                      .respondToIncoming(request.sessionId, false),
                  child: const Text('Decline'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: PrismGradientButton(
                  label: 'Accept',
                  icon: LucideIcons.check,
                  colors: [p.emerald, p.cyan],
                  onPressed: lowDisk
                      ? null
                      : () => ref
                          .read(engineControllerProvider.notifier)
                          .respondToIncoming(request.sessionId, true),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
