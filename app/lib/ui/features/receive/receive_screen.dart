import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../../core/models/engine_models.dart';
import '../../../core/state/engine_controller.dart';
import '../../../core/theme/app_theme.dart';
import '../../shared/common_widgets.dart';
import '../session/live_session_sheet.dart';

class ReceiveScreen extends ConsumerStatefulWidget {
  const ReceiveScreen({super.key});

  @override
  ConsumerState<ReceiveScreen> createState() => _ReceiveScreenState();
}

class _ReceiveScreenState extends ConsumerState<ReceiveScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..repeat();
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    super.dispose();
  }

  void _showQrDialog(BuildContext context, String alias, String ipPort, String qrData) {
    final p = context.palette;
    showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: p.border),
        ),
        title: Row(
          children: [
            const Icon(LucideIcons.qrCode, size: 18),
            const SizedBox(width: 8),
            Expanded(child: Text(alias, overflow: TextOverflow.ellipsis)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
              ),
              child: QrImageView(
                data: qrData.isEmpty ? ipPort : qrData,
                size: 210,
                backgroundColor: Colors.white,
              ),
            ),
            const SizedBox(height: 12),
            SelectableText(ipPort, style: AppTheme.mono(size: 13, color: p.muted)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final st = ref.watch(engineControllerProvider);
    final cfg = st.config;
    final receiveMode = cfg?.receiveMode ?? 'ask';
    final isReady = receiveMode != 'off';
    final ipPort = '${st.primaryIp}:${st.appPort}';
    final activeTransfer = st.primaryActiveTransfer;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (st.appSessions.isNotEmpty) ...[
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
              SurfaceCard(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 30),
                child: Column(
                  children: [
                    SizedBox(
                      width: 112,
                      height: 112,
                      child: AnimatedBuilder(
                        animation: _pulseCtrl,
                        builder: (_, child) {
                          final v = _pulseCtrl.value;
                          final color = isReady ? p.emerald : p.muted;
                          return Stack(
                            alignment: Alignment.center,
                            children: [
                              if (isReady)
                                Container(
                                  width: 64 + 46 * v,
                                  height: 64 + 46 * v,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: color.withValues(alpha: (1 - v) * 0.45),
                                      width: 1.75,
                                    ),
                                  ),
                                ),
                              child!,
                            ],
                          );
                        },
                        child: Container(
                          width: 64,
                          height: 64,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: (isReady ? p.emerald : p.muted).withValues(alpha: 0.14),
                            border: Border.all(
                              color: (isReady ? p.emerald : p.muted).withValues(alpha: 0.4),
                              width: 1.5,
                            ),
                          ),
                          child: Icon(
                            LucideIcons.radar,
                            size: 28,
                            color: isReady ? p.emerald : p.muted,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      cfg?.alias ?? 'Loading...',
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.3,
                      ),
                    ),
                    const SizedBox(height: 6),
                    StatusDotPill(
                      label: isReady ? 'Ready to Receive' : 'Receive Off',
                      color: isReady ? p.emerald : p.muted,
                    ),
                    const SizedBox(height: 14),
                    InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () {
                        Clipboard.setData(ClipboardData(text: ipPort));
                        ref
                            .read(engineControllerProvider.notifier)
                            .notifyToast('Copied $ipPort');
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                        decoration: BoxDecoration(
                          color: p.surfaceAlt,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: p.border),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              ipPort,
                              style: AppTheme.mono(size: 13.5, color: p.text),
                            ),
                            const SizedBox(width: 8),
                            Icon(LucideIcons.copy, size: 14, color: p.muted),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 22),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          'Quick Save',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: p.muted,
                          ),
                        ),
                        const SizedBox(width: 12),
                        SegmentedButton<String>(
                          showSelectedIcon: false,
                          segments: const [
                            ButtonSegment(value: 'off', label: Text('Off')),
                            ButtonSegment(value: 'ask', label: Text('Ask')),
                            ButtonSegment(value: 'auto_save', label: Text('On')),
                          ],
                          selected: {receiveMode},
                          onSelectionChanged: (sel) {
                            ref
                                .read(engineControllerProvider.notifier)
                                .updateSettings(receiveMode: sel.first);
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    OutlinedButton.icon(
                      onPressed: () => _showQrDialog(
                        context,
                        cfg?.alias ?? 'Device',
                        ipPort,
                        st.qrPairingJson,
                      ),
                      icon: const Icon(LucideIcons.qrCode, size: 16),
                      label: const Text('Show QR'),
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
      borderColor: p.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(osIcon(request.peerOs), size: 20, color: p.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      request.peerAlias,
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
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
                  style: AppTheme.mono(size: 12.5, color: p.text),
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
                child: FilledButton(
                  onPressed: lowDisk
                      ? null
                      : () => ref
                          .read(engineControllerProvider.notifier)
                          .respondToIncoming(request.sessionId, true),
                  child: const Text('Accept'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
