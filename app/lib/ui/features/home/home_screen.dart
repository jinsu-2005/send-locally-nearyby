import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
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
import '../session/live_session_sheet.dart';

/// Unified Connect-First Home Screen:
/// - Compact "Your Device" card (Name, Online status, live IP, Incoming mode)
/// - Live "Nearby Devices" list right below (tap any peer -> Two-Way Share Room)
/// - ZERO idle GPU animations (0% idle GPU on Windows, razor-fast on Android)
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  String? _connectingPeerId;
  bool _dragging = false;

  Future<void> _renameDevice(String currentAlias) async {
    final next = await showPrismTextInputSheet(
      context,
      title: 'Device Name',
      subtitle: 'Visible to nearby devices on your Wi-Fi or hotspot',
      initialValue: currentAlias,
      hintText: 'Enter device name',
    );
    if (next != null && next.isNotEmpty) {
      await ref.read(engineControllerProvider.notifier).updateSettings(alias: next);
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
            pinnedFingerprint: (fingerprint != null && fingerprint.isNotEmpty) ? fingerprint : null,
            initialPaths: staged,
          );
      if (sess != null && staged.isNotEmpty) {
        ref.read(engineControllerProvider.notifier).clearStagedPaths();
      }
      // AppShell listens to autoOpenSessionId and opens LiveSessionRoom automatically;
      // also fallback here if already consumed.
    } finally {
      if (mounted) setState(() => _connectingPeerId = null);
    }
  }

  String _incomingCaption(String mode) {
    switch (mode) {
      case 'auto_save':
        return 'Accepts incoming connections & files automatically';
      case 'off':
        return 'Blocks all incoming connection requests';
      default:
        return 'Shows an Accept / Decline popup before connecting';
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final st = ref.watch(engineControllerProvider);
    final cfg = st.config;
    final alias = cfg?.alias ?? 'This Device';
    final receiveMode = cfg?.receiveMode ?? 'ask';
    final isWide = MediaQuery.of(context).size.width >= 760;

    Widget body = SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        18,
        10,
        18,
        isWide ? 24 : (st.appSessions.isNotEmpty ? 168 : 112),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 780),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Staged files banner (from Android Share Sheet or Desktop Drop)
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
                              'Tap any device below or Connect to send immediately',
                              style: TextStyle(fontSize: 12, color: p.muted),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Clear staged files',
                        onPressed: () =>
                            ref.read(engineControllerProvider.notifier).clearStagedPaths(),
                        icon: Icon(LucideIcons.x, size: 16, color: p.muted),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],

              // 1. Compact Your Device Card
              SurfaceCard(
                radius: 22,
                borderColor: _dragging
                    ? p.cyan
                    : (st.hasLanConnection ? p.emerald.withValues(alpha: 0.32) : null),
                tintColor: _dragging ? p.cyan : (st.hasLanConnection ? p.emerald : p.primary),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        TintedIconBadge(
                          icon: Platform.isAndroid || Platform.isIOS
                              ? LucideIcons.smartphone
                              : LucideIcons.monitor,
                          color: st.hasLanConnection ? p.emerald : p.amber,
                          size: 46,
                          iconSize: 22,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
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
                                                  fontSize: 18,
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
                                ],
                              ),
                              const SizedBox(height: 4),
                              Wrap(
                                spacing: 8,
                                runSpacing: 6,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  StatusDotPill(
                                    label: st.hasLanConnection ? 'Ready · Two-Way' : 'Offline',
                                    color: st.hasLanConnection ? p.emerald : p.amber,
                                  ),
                                  if (st.hasLanConnection)
                                    InkWell(
                                      borderRadius: BorderRadius.circular(999),
                                      onTap: () {
                                        Clipboard.setData(ClipboardData(text: st.primaryIp));
                                        HapticFeedback.lightImpact();
                                        ref
                                            .read(engineControllerProvider.notifier)
                                            .notifyToast('Copied IP ${st.primaryIp}');
                                      },
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: p.surfaceAlt.withValues(alpha: 0.8),
                                          borderRadius: BorderRadius.circular(999),
                                          border: Border.all(color: p.border),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Text(
                                              st.primaryIp,
                                              style: AppTheme.mono(size: 12, color: p.text),
                                            ),
                                            const SizedBox(width: 5),
                                            Icon(LucideIcons.copy, size: 12, color: p.cyan),
                                          ],
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        IconButton.outlined(
                          tooltip: 'My QR Code',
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
                          icon: const Icon(LucideIcons.qrCode, size: 18),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Text(
                          'Incoming',
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: p.text),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _incomingCaption(receiveMode),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11.5, color: p.muted),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    PrismSegmentedPill<String>(
                      options: const [
                        (value: 'ask', label: 'Ask First', icon: LucideIcons.shieldCheck),
                        (value: 'auto_save', label: 'Auto-Accept', icon: LucideIcons.zap),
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
                  ],
                ),
              ),

              // 2. Active Connected Rooms (Desktop & Mobile Quick Access)
              if (st.appSessions.isNotEmpty) ...[
                const SizedBox(height: 16),
                Row(
                  children: [
                    Text(
                      'ACTIVE CONNECTIONS',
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

              // 3. Nearby Devices Discovery List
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
                        : () => ref.read(engineControllerProvider.notifier).refreshDiscovery(),
                    icon: st.refreshingPeers
                        ? SizedBox(
                            width: 13,
                            height: 13,
                            child: CircularProgressIndicator(strokeWidth: 2, color: p.cyan),
                          )
                        : Icon(LucideIcons.refreshCw, size: 14, color: p.cyan),
                    label: Text(
                      st.refreshingPeers ? 'Scanning...' : 'Refresh',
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
                      TintedIconBadge(
                        icon: LucideIcons.radar,
                        color: p.cyan,
                        size: 52,
                        iconSize: 24,
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'Looking for Nearby Devices',
                        style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        'Open the app on another phone or PC on the same Wi-Fi or hotspot — or connect directly via QR or IP.',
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
                            label: PlatformBridge.isMobile ? 'Scan QR / Connect' : 'Connect via QR / IP',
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
                        connecting: _connectingPeerId == peer.deviceId || _connectingPeerId == peer.ip,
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
                  '${session.peerIp} · Code ${session.verificationCode}',
                  style: AppTheme.mono(size: 11.5, color: p.muted),
                ),
              ],
            ),
          ),
          FilledButton(
            onPressed: onOpen,
            style: FilledButton.styleFrom(
              backgroundColor: p.emerald,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            ),
            child: const Text('Open Room'),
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
                    'Waiting...',
                    style: TextStyle(fontSize: 12.5, color: p.cyan, fontWeight: FontWeight.w600),
                  ),
                ],
              )
            else if (isConnected)
              StatusDotPill(label: 'Open Room', color: p.emerald)
            else
              FilledButton.icon(
                onPressed: onTap,
                icon: const Icon(LucideIcons.arrowLeftRight, size: 14),
                label: const Text('Connect'),
              ),
          ],
        ),
      ),
    );
  }
}
