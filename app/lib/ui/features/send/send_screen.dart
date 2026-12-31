import 'dart:convert';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:path/path.dart' as path_lib;

import '../../../core/state/engine_controller.dart';
import '../../../core/theme/app_theme.dart';
import '../../../platform/platform_bridge.dart';
import '../../shared/common_widgets.dart';
import '../session/live_session_sheet.dart';

class SendScreen extends ConsumerStatefulWidget {
  const SendScreen({super.key});

  @override
  ConsumerState<SendScreen> createState() => _SendScreenState();
}

class _SendScreenState extends ConsumerState<SendScreen> {
  bool _dragging = false;
  bool _connecting = false;

  Future<void> _pickFiles({FileType type = FileType.any}) async {
    final res = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      type: type,
    );
    if (res == null) return;
    final paths = res.paths.whereType<String>().toList();
    if (paths.isNotEmpty) {
      ref.read(engineControllerProvider.notifier).stagePaths(paths);
    }
  }

  Future<void> _pickFolder() async {
    final dir = await FilePicker.platform.getDirectoryPath();
    if (dir != null && dir.isNotEmpty) {
      ref.read(engineControllerProvider.notifier).stagePaths([dir]);
    }
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim();
    if (text == null || text.isEmpty) return;
    final st = ref.read(engineControllerProvider);
    if (st.appSessions.isNotEmpty) {
      await ref
          .read(engineControllerProvider.notifier)
          .sendTextInSession(st.appSessions.first.sessionId, text);
      ref.read(engineControllerProvider.notifier).notifyToast('Sent pasted text');
    } else {
      if (mounted) _showTextDialog(initial: text);
    }
  }

  void _showTextDialog({String initial = ''}) {
    final ctrl = TextEditingController(text: initial);
    final st = ref.read(engineControllerProvider);
    final p = context.palette;

    showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: p.border),
        ),
        title: const Text('Send Text or Link'),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: ctrl,
            maxLines: 4,
            autofocus: true,
            decoration: const InputDecoration(hintText: 'Paste link or snippet...'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              final text = ctrl.text.trim();
              if (text.isEmpty) return;
              Navigator.of(context).pop();
              if (st.appSessions.isNotEmpty) {
                await ref
                    .read(engineControllerProvider.notifier)
                    .sendTextInSession(st.appSessions.first.sessionId, text);
              } else if (st.peers.isNotEmpty) {
                final peer = st.peers.first;
                final sess = await ref
                    .read(engineControllerProvider.notifier)
                    .connectToPeer(
                      ip: peer.ip,
                      port: peer.port,
                      pinnedFingerprint: peer.certFingerprintSha256.isEmpty
                          ? null
                          : peer.certFingerprintSha256,
                    );
                if (sess != null) {
                  await ref
                      .read(engineControllerProvider.notifier)
                      .sendTextInSession(sess.sessionId, text);
                }
              } else {
                ref
                    .read(engineControllerProvider.notifier)
                    .notifyToast('Connect to a device first');
              }
            },
            child: const Text('Send'),
          ),
        ],
      ),
    );
  }

  void _showManualIpDialog() {
    final ipCtrl = TextEditingController();
    final portCtrl = TextEditingController(
      text: (ref.read(engineControllerProvider).config?.appPort ?? 53317).toString(),
    );
    final p = context.palette;

    showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: p.border),
        ),
        title: const Text('Manual IP'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: ipCtrl,
              autofocus: true,
              style: AppTheme.mono(size: 13.5),
              decoration: const InputDecoration(hintText: '192.168.1.42'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: portCtrl,
              keyboardType: TextInputType.number,
              style: AppTheme.mono(size: 13.5),
              decoration: const InputDecoration(hintText: '53317'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final ip = ipCtrl.text.trim();
              final port = int.tryParse(portCtrl.text.trim()) ?? 53317;
              if (ip.isEmpty) return;
              Navigator.of(context).pop();
              _connectAndSend(ip: ip, port: port);
            },
            child: const Text('Connect'),
          ),
        ],
      ),
    );
  }

  void _openQrScanner() {
    if (!PlatformBridge.isMobile) {
      _showManualIpDialog();
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.black,
      builder: (ctx) => SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.72,
        child: Stack(
          children: [
            MobileScanner(
              onDetect: (capture) {
                final raw = capture.barcodes.firstOrNull?.rawValue;
                if (raw == null || raw.isEmpty) return;
                Navigator.of(ctx).pop();
                _handleScannedQr(raw);
              },
            ),
            Positioned(
              top: 14,
              right: 14,
              child: IconButton.filled(
                onPressed: () => Navigator.of(ctx).pop(),
                icon: const Icon(LucideIcons.x),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _handleScannedQr(String raw) {
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final ip = map['ip'] as String?;
      final port = (map['port'] as num?)?.toInt() ?? 53317;
      final fp = map['fp'] as String?;
      if (ip != null && ip.isNotEmpty) {
        _connectAndSend(ip: ip, port: port, pinnedFp: fp);
        return;
      }
    } catch (_) {}

    // Also allow plain "ip:port" QR codes
    final parts = raw.trim().split(':');
    if (parts.length == 2) {
      final port = int.tryParse(parts[1]) ?? 53317;
      _connectAndSend(ip: parts[0], port: port);
    }
  }

  Future<void> _connectAndSend({
    required String ip,
    required int port,
    String? pinnedFp,
  }) async {
    if (_connecting) return;
    setState(() => _connecting = true);
    try {
      final ctrl = ref.read(engineControllerProvider.notifier);
      final st = ref.read(engineControllerProvider);

      // Reuse intact live two-way session if already connected to this peer!
      final existing = st.appSessions
          .where((s) => s.peerIp == ip && s.peerPort == port)
          .firstOrNull;
      if (existing != null) {
        if (st.stagedPaths.isNotEmpty) {
          final toSend = [...st.stagedPaths];
          ctrl.clearStagedPaths();
          await ctrl.sendItemsInSession(existing.sessionId, toSend);
        } else if (mounted) {
          openLiveSessionSheet(context, existing.sessionId);
        }
        return;
      }

      final toSend = [...st.stagedPaths];
      final sess = await ctrl.connectToPeer(
        ip: ip,
        port: port,
        pinnedFingerprint: pinnedFp,
        initialPaths: toSend,
      );
      if (sess != null) {
        ctrl.clearStagedPaths();
        if (mounted) openLiveSessionSheet(context, sess.sessionId);
      }
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final st = ref.watch(engineControllerProvider);
    final isDesktop = PlatformBridge.isDesktop;

    final body = SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (st.appSessions.isNotEmpty) ...[
                LiveSessionBanner(sessions: st.appSessions),
                const SizedBox(height: 14),
              ],
              SurfaceCard(
                borderColor: _dragging ? p.primary : null,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _QuickActionChip(
                          icon: LucideIcons.file,
                          label: 'Files',
                          onTap: () => _pickFiles(),
                        ),
                        _QuickActionChip(
                          icon: LucideIcons.image,
                          label: 'Media',
                          onTap: () => _pickFiles(type: FileType.media),
                        ),
                        if (!Platform.isIOS)
                          _QuickActionChip(
                            icon: LucideIcons.folder,
                            label: 'Folder',
                            onTap: _pickFolder,
                          ),
                        _QuickActionChip(
                          icon: LucideIcons.type,
                          label: 'Text',
                          onTap: () => _showTextDialog(),
                        ),
                      ],
                    ),
                    if (isDesktop) ...[
                      const SizedBox(height: 14),
                      Container(
                        height: 82,
                        decoration: BoxDecoration(
                          color: _dragging
                              ? p.primary.withValues(alpha: 0.1)
                              : p.surfaceAlt,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: _dragging ? p.primary : p.border,
                          ),
                        ),
                        child: Center(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(LucideIcons.upload, size: 18, color: p.muted),
                              const SizedBox(width: 8),
                              Text(
                                'Drop files or folders · Ctrl+V to paste',
                                style: TextStyle(color: p.muted, fontSize: 13),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                    if (st.stagedPaths.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Text(
                            'Selected (${st.stagedPaths.length})',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: p.muted,
                            ),
                          ),
                          const Spacer(),
                          TextButton(
                            onPressed: () => ref
                                .read(engineControllerProvider.notifier)
                                .clearStagedPaths(),
                            child: const Text('Clear'),
                          ),
                        ],
                      ),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: st.stagedPaths.map((fp) {
                          return InputChip(
                            label: Text(
                              path_lib.basename(fp),
                              overflow: TextOverflow.ellipsis,
                            ),
                            onDeleted: () => ref
                                .read(engineControllerProvider.notifier)
                                .removeStagedPath(fp),
                          );
                        }).toList(),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  const Text(
                    'Nearby',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                  ),
                  if (_connecting) ...[
                    const SizedBox(width: 10),
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ],
                  const Spacer(),
                  if (PlatformBridge.isMobile) ...[
                    OutlinedButton.icon(
                      onPressed: _openQrScanner,
                      icon: const Icon(LucideIcons.scanLine, size: 15),
                      label: const Text('Scan QR'),
                    ),
                    const SizedBox(width: 8),
                  ],
                  OutlinedButton.icon(
                    onPressed: _showManualIpDialog,
                    icon: const Icon(LucideIcons.hash, size: 15),
                    label: const Text('Manual IP'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (st.peers.isEmpty)
                SurfaceCard(
                  padding: const EdgeInsets.symmetric(vertical: 34, horizontal: 16),
                  child: Column(
                    children: [
                      Icon(LucideIcons.wifi, size: 24, color: p.muted),
                      const SizedBox(height: 10),
                      Text(
                        'Searching local network',
                        style: TextStyle(color: p.muted, fontSize: 13.5),
                      ),
                    ],
                  ),
                )
              else
                ListView.separated(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: st.peers.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (_, i) {
                    final peer = st.peers[i];
                    final isConnected = st.appSessions.any(
                      (s) => s.peerIp == peer.ip && s.peerPort == peer.port,
                    );
                    return SurfaceCard(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      borderColor: isConnected ? p.emerald.withValues(alpha: 0.45) : null,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () => _connectAndSend(
                          ip: peer.ip,
                          port: peer.port,
                          pinnedFp: peer.certFingerprintSha256.isEmpty
                              ? null
                              : peer.certFingerprintSha256,
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 38,
                              height: 38,
                              decoration: BoxDecoration(
                                color: p.surfaceAlt,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: p.border),
                              ),
                              child: Icon(
                                osIcon(peer.os),
                                size: 18,
                                color: isConnected ? p.emerald : p.primary,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    peer.alias,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                      fontSize: 14,
                                    ),
                                  ),
                                  Text(
                                    '${osLabel(peer.os)} · ${peer.ip}',
                                    style: AppTheme.mono(size: 12, color: p.muted),
                                  ),
                                ],
                              ),
                            ),
                            if (isConnected)
                              StatusDotPill(label: 'Connected', color: p.emerald)
                            else
                              Icon(LucideIcons.chevronRight, size: 18, color: p.muted),
                          ],
                        ),
                      ),
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );

    final withShortcuts = CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyV, control: true):
            _pasteFromClipboard,
        const SingleActivator(LogicalKeyboardKey.keyV, meta: true):
            _pasteFromClipboard,
      },
      child: Focus(autofocus: true, child: body),
    );

    if (!isDesktop) return withShortcuts;

    return DropTarget(
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: (_) => setState(() => _dragging = false),
      onDragDone: (details) {
        setState(() => _dragging = false);
        final paths = details.files.map((f) => f.path).where((s) => s.isNotEmpty).toList();
        if (paths.isNotEmpty) {
          ref.read(engineControllerProvider.notifier).stagePaths(paths);
        }
      },
      child: withShortcuts,
    );
  }
}

class _QuickActionChip extends StatelessWidget {
  const _QuickActionChip({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: p.surfaceAlt,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: p.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: p.primary),
            const SizedBox(width: 8),
            Text(
              label,
              style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500),
            ),
          ],
        ),
      ),
    );
  }
}
