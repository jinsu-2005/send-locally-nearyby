import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as path_lib;
import 'package:url_launcher/url_launcher.dart';

import '../../../core/models/engine_models.dart';
import '../../../core/state/engine_controller.dart';
import '../../../core/theme/app_theme.dart';
import '../../../platform/platform_bridge.dart';
import '../../shared/common_widgets.dart';
import '../send/apps_picker_sheet.dart';

/// Compact glowing banner shown when one or more connected rooms stay open in the background.
/// Supports instant room switching and "Send to All" broadcasting when 2+ devices are connected!
class LiveSessionBanner extends ConsumerWidget {
  const LiveSessionBanner({super.key, required this.sessions});

  final List<ActiveSessionModel> sessions;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (sessions.isEmpty) return const SizedBox.shrink();
    final p = context.palette;
    final primary = sessions.first;
    final multi = sessions.length > 1;

    return SurfaceCard(
      radius: 18,
      borderColor: p.emerald.withValues(alpha: 0.52),
      glowColor: p.emerald,
      tintColor: p.emerald,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      child: Row(
        children: [
          TintedIconBadge(
            icon: multi ? LucideIcons.users : osIcon(primary.peerOs),
            color: p.emerald,
            size: 36,
            iconSize: 17,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        multi ? '${sessions.length} Devices Connected' : primary.peerAlias,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (!multi) StatusDotPill(label: 'Connected', color: p.emerald),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  multi
                      ? sessions.map((s) => s.peerAlias).take(3).join(', ')
                      : '${primary.peerIp} · Code ${primary.verificationCode}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.mono(size: 11.5, color: p.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: () {
              if (multi) {
                openConnectedDevicesSheet(context);
              } else {
                openLiveSessionRoom(context, primary.sessionId);
              }
            },
            style: FilledButton.styleFrom(
              backgroundColor: p.emerald,
              foregroundColor: readableOnColor(p.emerald),
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
            ),
            child: Text(
              multi ? 'Rooms' : 'Open',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
          if (!multi) ...[
            const SizedBox(width: 4),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Disconnect',
              onPressed: () => ref
                  .read(engineControllerProvider.notifier)
                  .disconnectSession(primary.sessionId),
              icon: Icon(LucideIcons.unplug, size: 17, color: p.danger),
            ),
          ],
        ],
      ),
    );
  }
}

/// Multi-Device Switcher & Broadcast Sheet when 2+ App devices are connected simultaneously.
Future<void> openConnectedDevicesSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const _ConnectedDevicesSheet(),
  );
}

class _ConnectedDevicesSheet extends ConsumerWidget {
  const _ConnectedDevicesSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.palette;
    final sessions = ref.watch(engineControllerProvider).appSessions;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
      child: Center(
        heightFactor: 1.0,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: SurfaceCard(
            radius: 24,
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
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
                    TintedIconBadge(
                      icon: LucideIcons.users,
                      color: p.emerald,
                      size: 36,
                      iconSize: 18,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Connected Devices (${sessions.length})',
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: () => Navigator.of(context).pop(),
                      icon: Icon(LucideIcons.x, size: 18, color: p.muted),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                for (final sess in sessions) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                    decoration: BoxDecoration(
                      color: p.surfaceAlt.withValues(alpha: 0.72),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: p.emerald.withValues(alpha: 0.35)),
                    ),
                    child: Row(
                      children: [
                        TintedIconBadge(
                          icon: osIcon(sess.peerOs),
                          color: p.emerald,
                          size: 34,
                          iconSize: 16,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                sess.peerAlias,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                              ),
                              Text(
                                '${sess.peerIp} · Code ${sess.verificationCode}',
                                style: AppTheme.mono(size: 11, color: p.muted),
                              ),
                            ],
                          ),
                        ),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: p.emerald,
                            foregroundColor: readableOnColor(p.emerald),
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                          ),
                          onPressed: () {
                            Navigator.of(context).pop();
                            openLiveSessionRoom(context, sess.sessionId);
                          },
                          child: const Text('Open', style: TextStyle(fontWeight: FontWeight.w700)),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: 'Disconnect',
                          onPressed: () => ref
                              .read(engineControllerProvider.notifier)
                              .disconnectSession(sess.sessionId),
                          icon: Icon(LucideIcons.unplug, size: 16, color: p.danger),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                if (sessions.length >= 2) ...[
                  const SizedBox(height: 6),
                  PrismGradientButton(
                    label: 'Send Files to All (${sessions.length})',
                    icon: LucideIcons.sendHorizontal,
                    colors: [p.primary, p.cyan],
                    onPressed: () async {
                      final res = await FilePicker.platform.pickFiles(allowMultiple: true);
                      final paths = res?.paths.whereType<String>().toList() ?? const [];
                      if (paths.isNotEmpty) {
                        await ref
                            .read(engineControllerProvider.notifier)
                            .sendItemsToAllSessions(paths);
                        if (context.mounted) Navigator.of(context).pop();
                      }
                    },
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Opens the full-screen Share Room for an active peer session.
Future<void> openLiveSessionRoom(BuildContext context, String sessionId) {
  return Navigator.of(context, rootNavigator: true).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => LiveSessionRoomScreen(sessionId: sessionId),
    ),
  );
}

/// Backward-compatible alias.
void openLiveSessionSheet(BuildContext context, String sessionId) {
  openLiveSessionRoom(context, sessionId);
}

class LiveSessionRoomScreen extends ConsumerStatefulWidget {
  const LiveSessionRoomScreen({super.key, required this.sessionId});

  final String sessionId;

  @override
  ConsumerState<LiveSessionRoomScreen> createState() => _LiveSessionRoomScreenState();
}

class _LiveSessionRoomScreenState extends ConsumerState<LiveSessionRoomScreen> {
  final _textCtrl = TextEditingController();
  bool _dragging = false;

  @override
  void dispose() {
    _textCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickFiles() async {
    try {
      final res = await FilePicker.platform.pickFiles(allowMultiple: true);
      if (res == null) return;
      final paths = res.paths.whereType<String>().toList();
      if (paths.isNotEmpty) {
        await ref
            .read(engineControllerProvider.notifier)
            .sendItemsInSession(widget.sessionId, paths);
      }
    } catch (_) {
      ref.read(engineControllerProvider.notifier).notifyToast('Could not pick files');
    }
  }

  Future<void> _pickMedia() async {
    try {
      final res = await FilePicker.platform.pickFiles(
        type: FileType.media,
        allowMultiple: true,
      );
      if (res == null) return;
      final paths = res.paths.whereType<String>().toList();
      if (paths.isNotEmpty) {
        await ref
            .read(engineControllerProvider.notifier)
            .sendItemsInSession(widget.sessionId, paths);
      }
    } catch (_) {
      ref.read(engineControllerProvider.notifier).notifyToast('Could not pick media');
    }
  }

  Future<void> _pickFolder() async {
    try {
      final dir = await FilePicker.platform.getDirectoryPath();
      if (dir != null && dir.isNotEmpty) {
        await ref
            .read(engineControllerProvider.notifier)
            .sendItemsInSession(widget.sessionId, [dir]);
      }
    } catch (_) {
      ref.read(engineControllerProvider.notifier).notifyToast('Could not pick folder');
    }
  }

  Future<void> _pickApps() async {
    final paths = await openAndroidAppsPicker(context);
    if (paths != null && paths.isNotEmpty) {
      await ref
          .read(engineControllerProvider.notifier)
          .sendItemsInSession(widget.sessionId, paths);
    }
  }

  Future<void> _sendText() async {
    final txt = _textCtrl.text.trim();
    if (txt.isEmpty) return;
    _textCtrl.clear();
    await ref
        .read(engineControllerProvider.notifier)
        .sendTextInSession(widget.sessionId, txt);
  }

  Future<void> _pasteAndSend() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final txt = data?.text?.trim() ?? '';
    if (txt.isEmpty) return;
    await ref
        .read(engineControllerProvider.notifier)
        .sendTextInSession(widget.sessionId, txt);
    ref.read(engineControllerProvider.notifier).notifyToast('Sent pasted text');
  }

  Future<void> _revealFile(String filePath) async {
    try {
      if (Platform.isWindows) {
        await Process.run('explorer', ['/select,', filePath]);
      } else if (Platform.isMacOS) {
        await Process.run('open', ['-R', filePath]);
      } else if (Platform.isLinux) {
        await Process.run('xdg-open', [path_lib.dirname(filePath)]);
      } else {
        await OpenFilex.open(filePath);
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final st = ref.watch(engineControllerProvider);
    final session = st.activeSessions
        .where((s) => s.sessionId == widget.sessionId)
        .firstOrNull;
    final transfers = st.activeTransfers.values
        .where((t) => t.sessionId == widget.sessionId)
        .toList();
    final feed = st.sessionFeed[widget.sessionId] ?? const [];

    Widget content = Scaffold(
      body: PrismBackdrop(
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Top Navigation Header
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 8, 14, 8),
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: 'Back (keeps connection open)',
                          onPressed: () {
                            FocusManager.instance.primaryFocus?.unfocus();
                            Navigator.of(context).pop();
                          },
                          icon: const Icon(LucideIcons.arrowLeft, size: 21),
                        ),
                        const SizedBox(width: 4),
                        if (session != null) ...[
                          TintedIconBadge(
                            icon: osIcon(session.peerOs),
                            color: p.emerald,
                            size: 38,
                            iconSize: 18,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        session.peerAlias,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 16.5,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    StatusDotPill(label: 'Connected', color: p.emerald),
                                  ],
                                ),
                                Text(
                                  '${session.peerIp} · Code ${session.verificationCode}',
                                  style: AppTheme.mono(size: 11.5, color: p.muted),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            onPressed: () async {
                              FocusManager.instance.primaryFocus?.unfocus();
                              await ref
                                  .read(engineControllerProvider.notifier)
                                  .disconnectSession(session.sessionId);
                              if (context.mounted) Navigator.of(context).pop();
                            },
                            icon: Icon(LucideIcons.unplug, size: 15, color: p.danger),
                            label: Text('Disconnect', style: TextStyle(color: p.danger)),
                          ),
                        ] else
                          const Expanded(
                            child: Text(
                              'Share Room',
                              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                            ),
                          ),
                      ],
                    ),
                  ),

                  if (session == null)
                    Expanded(
                      child: Center(
                        child: SurfaceCard(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              TintedIconBadge(
                                icon: LucideIcons.unplug,
                                color: p.muted,
                                size: 52,
                                iconSize: 22,
                              ),
                              const SizedBox(height: 12),
                              const Text(
                                'Connection Closed',
                                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'The other device disconnected.',
                                style: TextStyle(fontSize: 12.5, color: p.muted),
                              ),
                              const SizedBox(height: 14),
                              FilledButton(
                                onPressed: () => Navigator.of(context).pop(),
                                child: const Text('Return Home'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  else ...[
                    // Action Strip + Text Composer
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                      child: SurfaceCard(
                        padding: const EdgeInsets.all(14),
                        borderColor: _dragging ? p.cyan : null,
                        tintColor: _dragging ? p.cyan : null,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                PrismGradientButton(
                                  label: 'Files',
                                  icon: LucideIcons.fileUp,
                                  colors: [p.primary, p.cyan],
                                  onPressed: _pickFiles,
                                ),
                                OutlinedButton.icon(
                                  onPressed: _pickMedia,
                                  icon: Icon(LucideIcons.image, size: 16, color: p.rose),
                                  label: const Text('Media'),
                                ),
                                if (!Platform.isIOS)
                                  OutlinedButton.icon(
                                    onPressed: _pickFolder,
                                    icon: Icon(LucideIcons.folderUp, size: 16, color: p.amber),
                                    label: const Text('Folder'),
                                  ),
                                if (Platform.isAndroid)
                                  OutlinedButton.icon(
                                    onPressed: _pickApps,
                                    icon: Icon(LucideIcons.package, size: 16, color: p.emerald),
                                    label: const Text('Apps'),
                                  ),
                              ],
                            ),
                            if (PlatformBridge.isDesktop) ...[
                              const SizedBox(height: 8),
                              Text(
                                _dragging
                                    ? 'Drop to send to ${session.peerAlias}'
                                    : 'Drag & drop files here, or press Ctrl+V to paste.',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: _dragging ? p.cyan : p.muted,
                                  fontWeight: _dragging ? FontWeight.w700 : FontWeight.w400,
                                ),
                              ),
                            ],
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    controller: _textCtrl,
                                    onSubmitted: (_) => _sendText(),
                                    decoration: const InputDecoration(
                                      hintText: 'Send a link or message...',
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                FilledButton(
                                  onPressed: _sendText,
                                  child: const Icon(LucideIcons.sendHorizontal, size: 16),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),

                    // Active Transfers
                    if (transfers.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                        child: Column(
                          children: [
                            for (final t in transfers) ...[
                              ActiveTransferCard(
                                transfer: t,
                                onPauseResume: () {
                                  final ctrl = ref.read(engineControllerProvider.notifier);
                                  if (t.status == 'paused') {
                                    ctrl.resumeTransfer(t.transferId);
                                  } else {
                                    ctrl.pauseTransfer(t.transferId);
                                  }
                                },
                                onCancel: () => ref
                                    .read(engineControllerProvider.notifier)
                                    .cancelTransfer(t.transferId),
                              ),
                              const SizedBox(height: 8),
                            ],
                          ],
                        ),
                      ),

                    // Live Activity Stream (Files + Messages)
                    Expanded(
                      child: feed.isEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    TintedIconBadge(
                                      icon: LucideIcons.arrowLeftRight,
                                      color: p.emerald,
                                      size: 54,
                                      iconSize: 24,
                                    ),
                                    const SizedBox(height: 12),
                                    const Text(
                                      'Share Room Ready',
                                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                                    ),
                                    const SizedBox(height: 5),
                                    Text(
                                      'Send files, folders, apps, or links — items from ${session.peerAlias} appear right here.',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(color: p.muted, fontSize: 13),
                                    ),
                                  ],
                                ),
                              ),
                            )
                          : ListView.separated(
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                              itemCount: feed.length,
                              separatorBuilder: (_, _) => const SizedBox(height: 8),
                              itemBuilder: (context, i) => _buildFeedCard(p, feed[i]),
                            ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );

    if (PlatformBridge.isDesktop) {
      content = CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyV, control: true): _pasteAndSend,
          const SingleActivator(LogicalKeyboardKey.keyV, meta: true): _pasteAndSend,
        },
        child: DropTarget(
          onDragEntered: (_) => setState(() => _dragging = true),
          onDragExited: (_) => setState(() => _dragging = false),
          onDragDone: (details) {
            setState(() => _dragging = false);
            if (session == null) return;
            final paths = details.files.map((f) => f.path).where((s) => s.isNotEmpty).toList();
            if (paths.isNotEmpty) {
              ref
                  .read(engineControllerProvider.notifier)
                  .sendItemsInSession(widget.sessionId, paths);
            }
          },
          child: content,
        ),
      );
    }

    return content;
  }

  Widget _buildFeedCard(AppPalette p, RoomFeedItem item) {
    final outgoing = item.direction == 'outgoing';
    final accent = outgoing ? p.primary : p.emerald;

    if (item.isText) {
      final text = item.textContent ?? item.title;
      return SurfaceCard(
        padding: const EdgeInsets.all(13),
        borderColor: accent.withValues(alpha: 0.36),
        tintColor: accent,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    outgoing ? '↑ You' : '↓ ${item.senderAlias}',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: outgoing ? p.cyan : p.emerald,
                    ),
                  ),
                  const SizedBox(height: 4),
                  SelectableText(text, style: const TextStyle(fontSize: 13.5)),
                ],
              ),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              iconSize: 16,
              tooltip: 'Copy',
              onPressed: () {
                Clipboard.setData(ClipboardData(text: text));
                HapticFeedback.lightImpact();
                ref.read(engineControllerProvider.notifier).notifyToast('Copied');
              },
              icon: const Icon(LucideIcons.copy),
            ),
            if (item.isUrl)
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 16,
                tooltip: 'Open link',
                onPressed: () async {
                  try {
                    await launchUrl(
                      Uri.parse(text.trim()),
                      mode: LaunchMode.externalApplication,
                    );
                  } catch (_) {}
                },
                icon: Icon(LucideIcons.externalLink, color: p.cyan),
              ),
          ],
        ),
      );
    }

    final catColor = categoryColor(item.category, 'file', p);
    return SurfaceCard(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
      borderColor: accent.withValues(alpha: 0.32),
      child: Row(
        children: [
          TintedIconBadge(
            icon: categoryIcon(item.category, 'file'),
            color: catColor,
            size: 38,
            iconSize: 18,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 2),
                Text(
                  '${outgoing ? '↑ Sent' : '↓ Received from ${item.senderAlias}'} · ${formatBytes(item.sizeBytes)}',
                  style: AppTheme.mono(
                    size: 11.5,
                    color: outgoing ? p.cyan : p.emerald,
                  ),
                ),
              ],
            ),
          ),
          if (item.savedPath != null && item.savedPath!.isNotEmpty) ...[
            IconButton(
              visualDensity: VisualDensity.compact,
              iconSize: 16,
              tooltip: 'Open',
              onPressed: () async {
                try {
                  await OpenFilex.open(item.savedPath!);
                } catch (_) {}
              },
              icon: const Icon(LucideIcons.externalLink),
            ),
            if (PlatformBridge.isDesktop)
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 16,
                tooltip: 'Reveal in Folder',
                onPressed: () => _revealFile(item.savedPath!),
                icon: const Icon(LucideIcons.folderSearch),
              ),
          ],
        ],
      ),
    );
  }
}
