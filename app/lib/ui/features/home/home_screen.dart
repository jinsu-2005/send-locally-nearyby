import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/models/engine_models.dart';
import '../../../core/state/engine_controller.dart';
import '../../../core/theme/app_theme.dart';
import '../../../platform/platform_bridge.dart';
import '../../shared/common_widgets.dart';
import '../../shared/connect_hub_sheet.dart';
import '../../shared/hotspot_sheet.dart';
import '../send/apps_picker_sheet.dart';
import '../session/live_session_sheet.dart';

/// Clean, everyday-friendly Home Screen:
/// - Compact Device Card with transparent Orbit Aperture emblem (gently rotates ONLY during active scan -> 0.0% idle GPU!)
/// - Clear `Send` & `Receive` quick actions so first-time users instantly know what to tap
/// - Live `Nearby Devices` list directly underneath
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  String? _connectingPeerId;
  bool _dragging = false;
  bool _scanPulseActive = false;
  Timer? _scanPulseTimer;

  @override
  void initState() {
    super.initState();
    // Brief welcoming 2.8s scan spin on launch, then stops completely for 0.0% idle GPU!
    _triggerScanPulse();
  }

  @override
  void dispose() {
    _scanPulseTimer?.cancel();
    super.dispose();
  }

  void _triggerScanPulse() {
    _scanPulseTimer?.cancel();
    if (mounted) setState(() => _scanPulseActive = true);
    _scanPulseTimer = Timer(const Duration(milliseconds: 2800), () {
      if (mounted) setState(() => _scanPulseActive = false);
    });
  }

  Future<void> _renameDevice(String currentAlias) async {
    final next = await showPrismTextInputSheet(
      context,
      title: 'Device Name',
      initialValue: currentAlias,
      hintText: 'Enter device name',
    );
    if (next != null && next.isNotEmpty) {
      await ref.read(engineControllerProvider.notifier).updateSettings(alias: next);
    }
  }

  Future<void> _sendFilesToAllConnected() async {
    try {
      final res = await FilePicker.platform.pickFiles(allowMultiple: true);
      final paths = res?.paths.whereType<String>().toList() ?? const [];
      if (paths.isNotEmpty) {
        await ref.read(engineControllerProvider.notifier).sendItemsToAllSessions(paths);
      }
    } catch (_) {
      ref
          .read(engineControllerProvider.notifier)
          .notifyToast('Could not pick files', kind: 'error');
    }
  }

  Future<void> _openQuickSendPicker() async {
    final st = ref.read(engineControllerProvider);
    // If already connected to a peer, jump straight into the live Share Room!
    if (st.appSessions.isNotEmpty) {
      openLiveSessionRoom(context, st.appSessions.first.sessionId);
      return;
    }

    final choice = await showModalBottomSheet<String>(
      context: context,
      useRootNavigator: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        final p = sheetCtx.palette;
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
          child: Center(
            heightFactor: 1.0,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Container(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
                decoration: BoxDecoration(
                  color: p.surface,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: p.border),
                ),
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
                    const Text(
                      'Choose what to send',
                      style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        _QuickPickChip(
                          icon: LucideIcons.fileUp,
                          label: 'Files',
                          color: p.primary,
                          onTap: () => Navigator.of(sheetCtx).pop('files'),
                        ),
                        _QuickPickChip(
                          icon: LucideIcons.image,
                          label: 'Photos & Videos',
                          color: p.rose,
                          onTap: () => Navigator.of(sheetCtx).pop('media'),
                        ),
                        if (!Platform.isIOS)
                          _QuickPickChip(
                            icon: LucideIcons.folderUp,
                            label: 'Folder',
                            color: p.amber,
                            onTap: () => Navigator.of(sheetCtx).pop('folder'),
                          ),
                        if (Platform.isAndroid)
                          _QuickPickChip(
                            icon: LucideIcons.package,
                            label: 'Apps',
                            color: p.emerald,
                            onTap: () => Navigator.of(sheetCtx).pop('apps'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );

    if (choice == null || !mounted) return;
    List<String> picked = const [];
    try {
      if (choice == 'files') {
        final res = await FilePicker.platform.pickFiles(allowMultiple: true);
        picked = res?.paths.whereType<String>().toList() ?? const [];
      } else if (choice == 'media') {
        final res = await FilePicker.platform.pickFiles(
          type: FileType.media,
          allowMultiple: true,
        );
        picked = res?.paths.whereType<String>().toList() ?? const [];
      } else if (choice == 'folder') {
        final dir = await FilePicker.platform.getDirectoryPath();
        if (dir != null && dir.isNotEmpty) picked = [dir];
      } else if (choice == 'apps') {
        picked = await openAndroidAppsPicker(context) ?? const [];
      }
    } catch (_) {
      ref.read(engineControllerProvider.notifier).notifyToast('Could not pick files', kind: 'error');
      return;
    }

    if (picked.isEmpty || !mounted) return;
    ref.read(engineControllerProvider.notifier).stagePaths(picked);

    final latest = ref.read(engineControllerProvider);
    if (latest.peers.length == 1) {
      // Only 1 nearby device -> connect and send immediately!
      final peer = latest.peers.first;
      await _connectToPeer(
        peerKey: peer.deviceId,
        ip: peer.ip,
        port: peer.port,
        fingerprint: peer.certFingerprintSha256,
      );
    } else if (latest.peers.isEmpty) {
      // No auto-discovered peer yet -> open Connect Hub right away!
      openConnectHubSheet(
        context,
        initialTab: PlatformBridge.isMobile ? 1 : 0,
        onConnectPeer: (ip, port, fp) => _connectToPeer(
          peerKey: '',
          ip: ip,
          port: port,
          fingerprint: fp,
        ),
      );
    } else {
      ref
          .read(engineControllerProvider.notifier)
          .notifyToast('Tap a nearby device to send ${picked.length} item(s)');
    }
  }

  Future<void> _connectToPeer({
    required String peerKey,
    required String ip,
    required int port,
    String? fingerprint,
  }) async {
    if (_connectingPeerId != null) return;
    final st = ref.read(engineControllerProvider);
    final existing = st.appSessions
        .where((s) => s.peerIp == ip || (peerKey.isNotEmpty && s.peerDeviceId == peerKey))
        .firstOrNull;
    if (existing != null) {
      if (st.stagedPaths.isNotEmpty) {
        final paths = List<String>.from(st.stagedPaths);
        ref.read(engineControllerProvider.notifier).clearStagedPaths();
        await ref
            .read(engineControllerProvider.notifier)
            .sendItemsInSession(existing.sessionId, paths);
      }
      if (mounted) {
        openLiveSessionRoom(context, existing.sessionId);
      }
      return;
    }

    setState(() => _connectingPeerId = peerKey.isEmpty ? ip : peerKey);
    HapticFeedback.lightImpact();
    try {
      final staged = List<String>.from(st.stagedPaths);
      final sess = await ref.read(engineControllerProvider.notifier).connectToPeer(
            ip: ip,
            port: port,
            pinnedFingerprint:
                (fingerprint != null && fingerprint.isNotEmpty) ? fingerprint : null,
            initialPaths: staged,
          );
      if (sess != null && staged.isNotEmpty) {
        ref.read(engineControllerProvider.notifier).clearStagedPaths();
      }
    } finally {
      if (mounted) setState(() => _connectingPeerId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final st = ref.watch(engineControllerProvider);
    final cfg = st.config;
    final alias = cfg?.alias ?? 'This Device';
    final receiveMode = cfg?.receiveMode ?? 'auto_save';
    final size = MediaQuery.of(context).size;
    final isWide = size.width >= 760 && size.height >= 520;
    final isSpinning = _scanPulseActive || st.refreshingPeers;

    Widget body = SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        18,
        10,
        18,
        isWide ? 24 : (st.appSessions.isNotEmpty ? 168 : 118),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 780),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Staged files banner (from Send button, Android Share Sheet, or Desktop Drop)
              if (st.stagedPaths.isNotEmpty) ...[
                SurfaceCard(
                  padding: const EdgeInsets.all(13),
                  borderColor: p.cyan.withValues(alpha: 0.48),
                  tintColor: p.cyan,
                  child: Row(
                    children: [
                      TintedIconBadge(
                        icon: LucideIcons.fileCheck,
                        color: p.cyan,
                        size: 36,
                        iconSize: 17,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${st.stagedPaths.length} item${st.stagedPaths.length == 1 ? '' : 's'} ready to send',
                              style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                            ),
                            Text(
                              'Tap any device below to send',
                              style: TextStyle(fontSize: 12, color: p.muted),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Clear',
                        onPressed: () =>
                            ref.read(engineControllerProvider.notifier).clearStagedPaths(),
                        icon: Icon(LucideIcons.x, size: 16, color: p.muted),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],

              // 1. Compact Your Device Card (Zero clutter, transparent Orbit Aperture emblem!)
              SurfaceCard(
                radius: 22,
                borderColor: _dragging
                    ? p.cyan
                    : (st.hasLanConnection ? p.emerald.withValues(alpha: 0.28) : null),
                tintColor: _dragging ? p.cyan : null,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        GestureDetector(
                          onTap: () {
                            _triggerScanPulse();
                            ref.read(engineControllerProvider.notifier).refreshDiscovery();
                          },
                          child: RotatingBrandLogo(size: 44, spinning: isSpinning),
                        ),
                        const SizedBox(width: 13),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(8),
                                      onTap: () => _renameDevice(alias),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(vertical: 2),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Flexible(
                                              child: Text(
                                                alias,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 17.5,
                                                  fontWeight: FontWeight.w800,
                                                  letterSpacing: -0.3,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            Icon(LucideIcons.pencil, size: 13, color: p.muted),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  InkWell(
                                    borderRadius: BorderRadius.circular(999),
                                    onTap: (st.hotspot?.active == true || !st.hasLanConnection)
                                        ? () => openHotspotQuickSheet(context)
                                        : null,
                                    child: StatusDotPill(
                                      label: st.hotspot?.active == true
                                          ? 'Hotspot'
                                          : st.hasLanConnection
                                              ? 'Ready'
                                              : 'Offline',
                                      color: st.hotspot?.active == true
                                          ? p.amber
                                          : st.hasLanConnection
                                              ? p.emerald
                                              : p.amber,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 3),
                              if (st.hasLanConnection)
                                InkWell(
                                  borderRadius: BorderRadius.circular(8),
                                  onTap: () {
                                    Clipboard.setData(ClipboardData(text: st.primaryIp));
                                    HapticFeedback.lightImpact();
                                    ref
                                        .read(engineControllerProvider.notifier)
                                        .notifyToast('Copied ${st.primaryIp}', kind: 'success');
                                  },
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(vertical: 2),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          st.primaryIp,
                                          style: AppTheme.mono(size: 12.5, color: p.muted),
                                        ),
                                        const SizedBox(width: 6),
                                        Icon(LucideIcons.copy, size: 12, color: p.cyan),
                                      ],
                                    ),
                                  ),
                                )
                              else
                                InkWell(
                                  borderRadius: BorderRadius.circular(8),
                                  onTap: () => openHotspotQuickSheet(context),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(vertical: 2),
                                    child: Text(
                                      'Connect Wi-Fi or tap for Offline Hotspot',
                                      style: TextStyle(fontSize: 12, color: p.muted),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    // Crisp, clutter-free Receive mode pill (NO long sentence caption!)
                    Row(
                      children: [
                        Text(
                          'Receive',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: p.muted,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: PrismSegmentedPill<String>(
                            options: const [
                              (value: 'auto_save', label: 'Auto', icon: LucideIcons.zap),
                              (value: 'ask', label: 'Ask', icon: LucideIcons.shieldCheck),
                              (value: 'off', label: 'Off', icon: LucideIcons.bellOff),
                            ],
                            selected: receiveMode,
                            accentColor: receiveMode == 'auto_save'
                                ? p.emerald
                                : receiveMode == 'off'
                                    ? p.muted
                                    : p.primary,
                            onChanged: (mode) => ref
                                .read(engineControllerProvider.notifier)
                                .updateSettings(receiveMode: mode),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 12),

              // 2. Unmistakable Send & Receive Quick Buttons for everyday users!
              Row(
                children: [
                  Expanded(
                    child: PrismGradientButton(
                      label: 'Send',
                      icon: LucideIcons.arrowUpFromLine,
                      colors: [p.primary, p.cyan],
                      onPressed: _openQuickSendPicker,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: () => openConnectHubSheet(
                        context,
                        initialTab: 0,
                        onConnectPeer: (ip, port, fp) => _connectToPeer(
                          peerKey: '',
                          ip: ip,
                          port: port,
                          fingerprint: fp,
                        ),
                      ),
                      icon: Icon(LucideIcons.arrowDownToLine, size: 17, color: p.emerald),
                      label: const Text(
                        'Receive',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ],
              ),

              // 3. Active Connected Devices
              if (st.appSessions.isNotEmpty) ...[
                const SizedBox(height: 16),
                Row(
                  children: [
                    Text(
                      'CONNECTED',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.7,
                        color: p.emerald,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${st.appSessions.length}',
                      style: AppTheme.mono(size: 11.5, color: p.emerald),
                    ),
                    const Spacer(),
                    if (st.appSessions.length >= 2)
                      TextButton.icon(
                        onPressed: _sendFilesToAllConnected,
                        icon: Icon(LucideIcons.sendHorizontal, size: 13, color: p.cyan),
                        label: Text(
                          'Send to All',
                          style: TextStyle(
                            color: p.cyan,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                for (final sess in st.appSessions) ...[
                  _ActiveRoomTile(
                    session: sess,
                    onOpen: () => openLiveSessionRoom(context, sess.sessionId),
                    onDisconnect: () => ref
                        .read(engineControllerProvider.notifier)
                        .disconnectSession(sess.sessionId),
                  ),
                  const SizedBox(height: 8),
                ],
              ],

              const SizedBox(height: 16),

              // 4. Nearby Devices List
              Row(
                children: [
                  Text(
                    'NEARBY DEVICES',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.7,
                      color: p.muted,
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (st.peers.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                      decoration: BoxDecoration(
                        color: p.primary.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '${st.peers.length}',
                        style: AppTheme.mono(size: 11, weight: FontWeight.w700, color: p.cyan),
                      ),
                    ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: st.refreshingPeers
                        ? null
                        : () {
                            _triggerScanPulse();
                            ref.read(engineControllerProvider.notifier).refreshDiscovery();
                          },
                    icon: Icon(LucideIcons.refreshCw, size: 14, color: p.cyan),
                    label: Text(
                      st.refreshingPeers ? 'Scanning...' : 'Scan',
                      style: TextStyle(color: p.cyan, fontSize: 12.5, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),

              if (st.peers.isEmpty)
                SurfaceCard(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
                  child: Column(
                    children: [
                      RotatingBrandLogo(size: 54, spinning: isSpinning),
                      const SizedBox(height: 14),
                      const Text(
                        'Looking for nearby devices',
                        style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        'Connect both devices to the same Wi-Fi or hotspot',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12.5, color: p.muted),
                      ),
                      const SizedBox(height: 16),
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        alignment: WrapAlignment.center,
                        children: [
                          PrismGradientButton(
                            label: PlatformBridge.isMobile ? 'Scan QR' : 'Show QR',
                            icon: PlatformBridge.isMobile ? LucideIcons.scanLine : LucideIcons.qrCode,
                            onPressed: () => openConnectHubSheet(
                              context,
                              initialTab: PlatformBridge.isMobile ? 1 : 0,
                              onConnectPeer: (ip, port, fp) => _connectToPeer(
                                peerKey: '',
                                ip: ip,
                                port: port,
                                fingerprint: fp,
                              ),
                            ),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => openConnectHubSheet(
                              context,
                              initialTab: PlatformBridge.isMobile ? 2 : 1,
                              onConnectPeer: (ip, port, fp) => _connectToPeer(
                                peerKey: '',
                                ip: ip,
                                port: port,
                                fingerprint: fp,
                              ),
                            ),
                            icon: const Icon(LucideIcons.hash, size: 15),
                            label: const Text('Enter IP'),
                          ),
                        ],
                      ),
                    ],
                  ),
                )
              else
                Column(
                  children: [
                    for (final peer in st.peers) ...[
                      _NearbyPeerTile(
                        peer: peer,
                        connecting:
                            _connectingPeerId == peer.deviceId || _connectingPeerId == peer.ip,
                        connectedSession: st.appSessions
                            .where((s) => s.peerDeviceId == peer.deviceId || s.peerIp == peer.ip)
                            .firstOrNull,
                        onTap: () => _connectToPeer(
                          peerKey: peer.deviceId,
                          ip: peer.ip,
                          port: peer.port,
                          fingerprint: peer.certFingerprintSha256,
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                  ],
                ),
            ],
          ),
        ),
      ),
    );

    if (PlatformBridge.isDesktop) {
      body = DropTarget(
        onDragEntered: (_) => setState(() => _dragging = true),
        onDragExited: (_) => setState(() => _dragging = false),
        onDragDone: (details) {
          setState(() => _dragging = false);
          final paths = details.files.map((f) => f.path).where((s) => s.isNotEmpty).toList();
          if (paths.isEmpty) return;
          if (st.appSessions.isNotEmpty) {
            final sid = st.appSessions.first.sessionId;
            ref.read(engineControllerProvider.notifier).sendItemsInSession(sid, paths);
            openLiveSessionRoom(context, sid);
          } else {
            ref.read(engineControllerProvider.notifier).stagePaths(paths);
          }
        },
        child: body,
      );
    }

    return body;
  }
}

class _QuickPickChip extends StatelessWidget {
  const _QuickPickChip({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: p.surfaceAlt.withValues(alpha: 0.78),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 17, color: color),
            const SizedBox(width: 8),
            Text(label, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    );
  }
}

class _ActiveRoomTile extends StatelessWidget {
  const _ActiveRoomTile({
    required this.session,
    required this.onOpen,
    required this.onDisconnect,
  });

  final ActiveSessionModel session;
  final VoidCallback onOpen;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return SurfaceCard(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
      borderColor: p.emerald.withValues(alpha: 0.45),
      tintColor: p.emerald,
      child: Row(
        children: [
          TintedIconBadge(
            icon: osIcon(session.peerOs),
            color: p.emerald,
            size: 40,
            iconSize: 18,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  session.peerAlias,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 2),
                Text(
                  session.peerIp,
                  style: AppTheme.mono(size: 11.5, color: p.muted),
                ),
              ],
            ),
          ),
          FilledButton(
            onPressed: onOpen,
            style: FilledButton.styleFrom(
              backgroundColor: p.emerald,
              foregroundColor: readableOnColor(p.emerald),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            ),
            child: const Text('Open', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
          const SizedBox(width: 4),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Disconnect',
            onPressed: onDisconnect,
            icon: Icon(LucideIcons.unplug, size: 17, color: p.danger),
          ),
        ],
      ),
    );
  }
}

class _NearbyPeerTile extends StatelessWidget {
  const _NearbyPeerTile({
    required this.peer,
    required this.connecting,
    required this.connectedSession,
    required this.onTap,
  });

  final DiscoveredPeerModel peer;
  final bool connecting;
  final ActiveSessionModel? connectedSession;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final accent = osAccentColor(peer.os, p);
    final isConnected = connectedSession != null;

    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: connecting ? null : onTap,
      child: SurfaceCard(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        borderColor: isConnected ? p.emerald.withValues(alpha: 0.45) : null,
        child: Row(
          children: [
            TintedIconBadge(
              icon: osIcon(peer.os),
              color: isConnected ? p.emerald : accent,
              size: 42,
              iconSize: 19,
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
                    style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${osLabel(peer.os)} · ${peer.ip}',
                    style: AppTheme.mono(size: 11.5, color: p.muted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (connecting)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(strokeWidth: 2, color: p.cyan),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Connecting...',
                    style: TextStyle(fontSize: 12.5, color: p.cyan, fontWeight: FontWeight.w600),
                  ),
                ],
              )
            else if (isConnected)
              StatusDotPill(label: 'Open', color: p.emerald)
            else
              FilledButton(
                onPressed: onTap,
                child: const Text('Share'),
              ),
          ],
        ),
      ),
    );
  }
}
