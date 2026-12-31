import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:path/path.dart' as path_lib;

import '../../../core/config/brand_config.dart';
import '../../../core/state/engine_controller.dart';
import '../../../core/theme/app_theme.dart';
import '../../../platform/platform_bridge.dart';
import '../../shared/common_widgets.dart';
import '../../shared/qr_hub_sheet.dart';
import '../../shell/app_shell.dart';
import '../session/live_session_sheet.dart';
import 'apps_picker_sheet.dart';

class SendScreen extends ConsumerStatefulWidget {
  const SendScreen({super.key});

  @override
  ConsumerState<SendScreen> createState() => _SendScreenState();
}

class _SendScreenState extends ConsumerState<SendScreen>
    with SingleTickerProviderStateMixin {
  bool _dragging = false;
  bool _connecting = false;
  late final AnimationController _scanCtrl;

  @override
  void initState() {
    super.initState();
    _scanCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    )..repeat();
  }

  @override
  void dispose() {
    _scanCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickFiles({FileType type = FileType.any}) async {
    try {
      final res = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        type: type,
      );
      if (res == null) return;
      final paths = res.paths.whereType<String>().toList();
      if (paths.isNotEmpty) {
        ref.read(engineControllerProvider.notifier).stagePaths(paths);
      }
    } catch (e) {
      ref.read(engineControllerProvider.notifier).notifyToast('Could not open file picker');
    }
  }

  Future<void> _pickFolder() async {
    try {
      final dir = await FilePicker.platform.getDirectoryPath();
      if (dir != null && dir.isNotEmpty) {
        ref.read(engineControllerProvider.notifier).stagePaths([dir]);
      }
    } catch (_) {
      ref.read(engineControllerProvider.notifier).notifyToast('Could not pick folder');
    }
  }

  Future<void> _pickApps() async {
    final paths = await openAndroidAppsPicker(context);
    if (paths != null && paths.isNotEmpty) {
      ref.read(engineControllerProvider.notifier).stagePaths(paths);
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
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: p.border),
        ),
        title: Row(
          children: [
            TintedIconBadge(icon: LucideIcons.type, color: p.violet, size: 32, iconSize: 16),
            const SizedBox(width: 10),
            const Text('Send Text or Link'),
          ],
        ),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: ctrl,
            maxLines: 4,
            autofocus: true,
            decoration: const InputDecoration(hintText: 'Paste a URL, note, or code snippet...'),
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
    final st = ref.read(engineControllerProvider);
    final ipCtrl = TextEditingController();
    final portCtrl = TextEditingController(
      text: (st.config?.appPort ?? BrandConfig.defaultAppPort).toString(),
    );
    final p = context.palette;

    final parts = st.primaryIp.split('.');
    final subnetPrefix =
        parts.length == 4 && st.hasLanConnection ? '${parts[0]}.${parts[1]}.${parts[2]}.' : '';

    showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: p.border),
        ),
        title: const Text('Connect by IP'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (subnetPrefix.isNotEmpty) ...[
              Text(
                'Shortcut: enter just the last digits (e.g. 42 → ${subnetPrefix}42)',
                style: TextStyle(fontSize: 12, color: p.cyan),
              ),
              const SizedBox(height: 10),
            ],
            TextField(
              controller: ipCtrl,
              autofocus: true,
              style: AppTheme.mono(size: 14),
              decoration: InputDecoration(
                hintText: subnetPrefix.isNotEmpty ? '${subnetPrefix}42 or 42' : '192.168.1.42',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: portCtrl,
              keyboardType: TextInputType.number,
              style: AppTheme.mono(size: 14),
              decoration: InputDecoration(hintText: '${BrandConfig.defaultAppPort}'),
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
              var ip = ipCtrl.text.trim();
              if (ip.isEmpty) return;
              if (ip.startsWith('.')) ip = ip.substring(1);
              if (RegExp(r'^\d{1,3}$').hasMatch(ip) && subnetPrefix.isNotEmpty) {
                ip = '$subnetPrefix$ip';
              }
              final port = int.tryParse(portCtrl.text.trim()) ?? BrandConfig.defaultAppPort;
              Navigator.of(context).pop();
              _connectAndSend(ip: ip, port: port);
            },
            child: const Text('Connect'),
          ),
        ],
      ),
    );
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
    final activeTab = ref.watch(activeTabIndexProvider);
    final isDesktop = PlatformBridge.isDesktop;
    final isWide = MediaQuery.of(context).size.width >= 760;

    // Pause empty-state scan ripple when off-tab or minimized
    final animateScan = st.peers.isEmpty && st.windowVisible && activeTab == 1;

    final body = SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        18,
        10,
        18,
        isWide ? 24 : (st.appSessions.isNotEmpty ? 168 : 108),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 740),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (isWide && st.appSessions.isNotEmpty) ...[
                LiveSessionBanner(sessions: st.appSessions),
                const SizedBox(height: 14),
              ],

              // Balanced Colorful Prism Glass Action Grid (NO orphan buttons!)
              SurfaceCard(
                padding: const EdgeInsets.all(14),
                borderColor: _dragging ? p.cyan : null,
                glowColor: _dragging ? p.cyan : null,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    LayoutBuilder(
                      builder: (context, c) {
                        final cols = c.maxWidth >= 520 ? 4 : 2;
                        final tiles = [
                          _ActionTile(
                            icon: LucideIcons.file,
                            label: 'Files',
                            subtitle: 'Any type',
                            color: p.primary,
                            onTap: () => _pickFiles(),
                          ),
                          _ActionTile(
                            icon: LucideIcons.image,
                            label: 'Media',
                            subtitle: 'Photos & Video',
                            color: p.rose,
                            onTap: () => _pickFiles(type: FileType.media),
                          ),
                          if (!Platform.isIOS)
                            _ActionTile(
                              icon: LucideIcons.folder,
                              label: 'Folder',
                              subtitle: 'Full tree',
                              color: p.amber,
                              onTap: _pickFolder,
                            ),
                          _ActionTile(
                            icon: LucideIcons.type,
                            label: 'Text',
                            subtitle: 'Links & notes',
                            color: p.violet,
                            onTap: () => _showTextDialog(),
                          ),
                        ];
                        return GridView.count(
                          crossAxisCount: cols,
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          mainAxisSpacing: 10,
                          crossAxisSpacing: 10,
                          childAspectRatio: cols == 4 ? 1.55 : 2.15,
                          children: tiles,
                        );
                      },
                    ),

                    // Dedicated full-width Android Installed Apps Share Tile
                    if (Platform.isAndroid) ...[
                      const SizedBox(height: 10),
                      InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () {
                          HapticFeedback.selectionClick();
                          _pickApps();
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                p.emerald.withValues(alpha: p.isDark ? 0.18 : 0.12),
                                p.cyan.withValues(alpha: p.isDark ? 0.08 : 0.05),
                              ],
                            ),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: p.emerald.withValues(alpha: 0.35)),
                          ),
                          child: Row(
                            children: [
                              TintedIconBadge(
                                icon: LucideIcons.package,
                                color: p.emerald,
                                size: 36,
                                iconSize: 18,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      'Installed Apps',
                                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                                    ),
                                    Text(
                                      'Send Android APKs directly over Wi-Fi',
                                      style: TextStyle(fontSize: 11.5, color: p.muted),
                                    ),
                                  ],
                                ),
                              ),
                              Icon(LucideIcons.chevronRight, size: 18, color: p.emerald),
                            ],
                          ),
                        ),
                      ),
                    ],

                    if (isDesktop) ...[
                      const SizedBox(height: 12),
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        height: 76,
                        decoration: BoxDecoration(
                          color: _dragging
                              ? p.cyan.withValues(alpha: 0.14)
                              : p.surfaceAlt.withValues(alpha: 0.6),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: _dragging ? p.cyan : p.border.withValues(alpha: 0.7),
                            width: _dragging ? 1.5 : 1,
                          ),
                        ),
                        child: Center(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                LucideIcons.uploadCloud,
                                size: 19,
                                color: _dragging ? p.cyan : p.muted,
                              ),
                              const SizedBox(width: 10),
                              Text(
                                _dragging
                                    ? 'Release to add items'
                                    : 'Drop files or folders here · Ctrl+V to paste',
                                style: TextStyle(
                                  color: _dragging ? p.cyan : p.muted,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],

                    // Staged Selection Tray
                    if (st.stagedPaths.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: p.primary.withValues(alpha: p.isDark ? 0.14 : 0.08),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: p.primary.withValues(alpha: 0.35)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Icon(LucideIcons.layers, size: 15, color: p.cyan),
                                const SizedBox(width: 7),
                                Expanded(
                                  child: Text(
                                    '${st.stagedPaths.length} ready — tap a device below to send',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                      color: p.text,
                                    ),
                                  ),
                                ),
                                InkWell(
                                  onTap: () => ref
                                      .read(engineControllerProvider.notifier)
                                      .clearStagedPaths(),
                                  child: Text(
                                    'Clear',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: p.danger,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: st.stagedPaths.map((fp) {
                                return InputChip(
                                  visualDensity: VisualDensity.compact,
                                  label: Text(
                                    path_lib.basename(fp),
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                  onDeleted: () => ref
                                      .read(engineControllerProvider.notifier)
                                      .removeStagedPath(fp),
                                );
                              }).toList(),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 18),

              // Nearby Section Header + Refresh + Unified QR + Manual IP
              Row(
                children: [
                  const Text(
                    'Nearby',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(width: 8),
                  if (st.peers.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: p.emerald.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text(
                        '${st.peers.length}',
                        style: AppTheme.mono(size: 11.5, weight: FontWeight.w700, color: p.emerald),
                      ),
                    ),
                  if (_connecting) ...[
                    const SizedBox(width: 10),
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2, color: p.cyan),
                    ),
                  ],
                  const Spacer(),
                  IconButton.outlined(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Scan Again',
                    onPressed: st.refreshingPeers
                        ? null
                        : () {
                            HapticFeedback.lightImpact();
                            ref.read(engineControllerProvider.notifier).refreshDiscovery();
                          },
                    icon: st.refreshingPeers
                        ? SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2, color: p.cyan),
                          )
                        : const Icon(LucideIcons.refreshCw, size: 15),
                  ),
                  const SizedBox(width: 6),
                  OutlinedButton.icon(
                    onPressed: () => openQrHubSheet(
                      context,
                      initialTab: PlatformBridge.isMobile ? 1 : 0,
                      onConnectPeer: (ip, port, fp) =>
                          _connectAndSend(ip: ip, port: port, pinnedFp: fp),
                    ),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    ),
                    icon: Icon(
                      PlatformBridge.isMobile ? LucideIcons.scanLine : LucideIcons.qrCode,
                      size: 15,
                      color: p.cyan,
                    ),
                    label: Text(PlatformBridge.isMobile ? 'QR' : 'My QR'),
                  ),
                  const SizedBox(width: 6),
                  OutlinedButton.icon(
                    onPressed: _showManualIpDialog,
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    ),
                    icon: Icon(LucideIcons.hash, size: 15, color: p.primary),
                    label: const Text('IP'),
                  ),
                ],
              ),

              const SizedBox(height: 10),

              if (st.peers.isEmpty)
                SurfaceCard(
                  padding: const EdgeInsets.symmetric(vertical: 34, horizontal: 20),
                  child: Column(
                    children: [
                      TickerMode(
                        enabled: animateScan,
                        child: SizedBox(
                          width: 78,
                          height: 78,
                          child: AnimatedBuilder(
                            animation: _scanCtrl,
                            builder: (_, child) {
                              final t = _scanCtrl.value;
                              return Stack(
                                alignment: Alignment.center,
                                children: [
                                  Container(
                                    width: 42 + 34 * t,
                                    height: 42 + 34 * t,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: p.cyan.withValues(alpha: (1 - t) * 0.55),
                                        width: 1.6,
                                      ),
                                    ),
                                  ),
                                  child!,
                                ],
                              );
                            },
                            child: TintedIconBadge(
                              icon: LucideIcons.wifi,
                              color: p.cyan,
                              size: 44,
                              iconSize: 20,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'Scanning local network...',
                        style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Keep both devices on the same Wi-Fi or hotspot, or pair with QR / IP.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: p.muted, fontSize: 12.5),
                      ),
                    ],
                  ),
                )
              else
                ListView.separated(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: st.peers.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (_, i) {
                    final peer = st.peers[i];
                    final isConnected = st.appSessions.any(
                      (s) => s.peerIp == peer.ip && s.peerPort == peer.port,
                    );
                    final accent = isConnected ? p.emerald : osAccentColor(peer.os, p);
                    return SurfaceCard(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      borderColor: isConnected ? p.emerald.withValues(alpha: 0.5) : null,
                      glowColor: isConnected ? p.emerald : null,
                      tintColor: isConnected ? p.emerald : null,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () {
                          HapticFeedback.lightImpact();
                          _connectAndSend(
                            ip: peer.ip,
                            port: peer.port,
                            pinnedFp: peer.certFingerprintSha256.isEmpty
                                ? null
                                : peer.certFingerprintSha256,
                          );
                        },
                        child: Row(
                          children: [
                            TintedIconBadge(
                              icon: osIcon(peer.os),
                              color: accent,
                              size: 42,
                              iconSize: 20,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    peer.alias,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 14.5,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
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
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                                decoration: BoxDecoration(
                                  color: p.primary.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  st.stagedPaths.isNotEmpty ? 'Send' : 'Connect',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: p.primary,
                                  ),
                                ),
                              ),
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

class _ActionTile extends StatelessWidget {
  const _ActionTile({
    required this.icon,
    required this.label,
    required this.subtitle,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final String subtitle;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(15),
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                color.withValues(alpha: p.isDark ? 0.16 : 0.11),
                p.surfaceAlt.withValues(alpha: p.isDark ? 0.72 : 0.85),
              ],
            ),
            borderRadius: BorderRadius.circular(15),
            border: Border.all(color: color.withValues(alpha: 0.28)),
          ),
          child: Row(
            children: [
              TintedIconBadge(
                icon: icon,
                color: color,
                size: 36,
                iconSize: 18,
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: p.muted),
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
