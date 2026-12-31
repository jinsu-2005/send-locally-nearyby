import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/models/engine_models.dart';
import '../../../core/state/engine_controller.dart';
import '../../../core/theme/app_theme.dart';
import '../../shared/common_widgets.dart';
import '../send/apps_picker_sheet.dart';

/// Glowing floating bar shown whenever one or more bidirectional App <-> App rooms are live.
class LiveSessionBanner extends ConsumerWidget {
  const LiveSessionBanner({super.key, required this.sessions});

  final List<ActiveSessionModel> sessions;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (sessions.isEmpty) return const SizedBox.shrink();
    final p = context.palette;
    final primary = sessions.first;

    return SurfaceCard(
      radius: 18,
      borderColor: p.emerald.withValues(alpha: 0.55),
      glowColor: p.emerald,
      tintColor: p.emerald,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      child: Row(
        children: [
          TintedIconBadge(
            icon: osIcon(primary.peerOs),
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
                        primary.peerAlias,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                      ),
                    ),
                    const SizedBox(width: 6),
                    StatusDotPill(label: 'Two-Way', color: p.emerald),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${primary.peerIp} · Code ${primary.verificationCode}'
                  '${sessions.length > 1 ? ' · +${sessions.length - 1}' : ''}',
                  style: AppTheme.mono(size: 11.5, color: p.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: () => openLiveSessionSheet(context, primary.sessionId),
            style: FilledButton.styleFrom(
              backgroundColor: p.emerald,
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
            ),
            child: const Text('Room'),
          ),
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
      ),
    );
  }
}

void openLiveSessionSheet(BuildContext context, String sessionId) {
  showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => FractionallySizedBox(
      heightFactor: 0.86,
      child: LiveSessionWorkspace(sessionId: sessionId),
    ),
  );
}

class LiveSessionWorkspace extends ConsumerStatefulWidget {
  const LiveSessionWorkspace({super.key, required this.sessionId});

  final String sessionId;

  @override
  ConsumerState<LiveSessionWorkspace> createState() => _LiveSessionWorkspaceState();
}

class _LiveSessionWorkspaceState extends ConsumerState<LiveSessionWorkspace> {
  final _textCtrl = TextEditingController();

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

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final st = ref.watch(engineControllerProvider);
    final session = st.activeSessions
        .where((s) => s.sessionId == widget.sessionId)
        .firstOrNull;

    return Container(
      margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: p.emerald.withValues(alpha: 0.35)),
      ),
      child: session == null
          ? Center(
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
                    'Two-Way Room Closed',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 14),
                  OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Close'),
                  ),
                ],
              ),
            )
          : _buildBody(context, p, st, session),
    );
  }

  Widget _buildBody(
    BuildContext context,
    AppPalette p,
    AppEngineState st,
    ActiveSessionModel session,
  ) {
    final transfers = st.activeTransfers.values
        .where((t) => t.sessionId == widget.sessionId)
        .toList();
    final messages = st.sessionMessages[widget.sessionId] ?? const [];

    return Padding(
      padding: EdgeInsets.fromLTRB(
        18,
        10,
        18,
        18 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Column(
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
                icon: osIcon(session.peerOs),
                color: p.emerald,
                size: 40,
                iconSize: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      session.peerAlias,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800),
                    ),
                    Text(
                      '${session.peerIp} · Code ${session.verificationCode}',
                      style: AppTheme.mono(size: 12, color: p.muted),
                    ),
                  ],
                ),
              ),
              OutlinedButton.icon(
                onPressed: () async {
                  await ref
                      .read(engineControllerProvider.notifier)
                      .disconnectSession(session.sessionId);
                  if (context.mounted) Navigator.of(context).pop();
                },
                icon: Icon(LucideIcons.unplug, size: 15, color: p.danger),
                label: Text('Leave', style: TextStyle(color: p.danger)),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              PrismGradientButton(
                label: 'Send Files',
                icon: LucideIcons.fileUp,
                colors: [p.primary, p.cyan],
                onPressed: _pickFiles,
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
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _textCtrl,
                  onSubmitted: (_) => _sendText(),
                  decoration: const InputDecoration(
                    hintText: 'Send link or text directly...',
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
          if (transfers.isNotEmpty) ...[
            const SizedBox(height: 14),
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
          const SizedBox(height: 12),
          Expanded(
            child: messages.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TintedIconBadge(
                          icon: LucideIcons.arrowLeftRight,
                          color: p.emerald,
                          size: 48,
                          iconSize: 22,
                        ),
                        const SizedBox(height: 10),
                        const Text(
                          'Connection Stays Open Both Ways',
                          style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Both devices can send files, folders, apps, or text anytime.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: p.muted, fontSize: 12.5),
                        ),
                      ],
                    ),
                  )
                : ListView.separated(
                    itemCount: messages.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (context, i) {
                      final m = messages[i];
                      final outgoing = m.direction == 'outgoing';
                      return Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: outgoing
                              ? p.primary.withValues(alpha: p.isDark ? 0.18 : 0.11)
                              : p.surfaceAlt.withValues(alpha: 0.75),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: outgoing
                                ? p.primary.withValues(alpha: 0.4)
                                : p.border.withValues(alpha: 0.7),
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    outgoing ? 'You' : m.senderAlias,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                      color: outgoing ? p.cyan : p.emerald,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  SelectableText(
                                    m.content,
                                    style: const TextStyle(fontSize: 13.5),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              iconSize: 16,
                              tooltip: 'Copy',
                              onPressed: () {
                                Clipboard.setData(ClipboardData(text: m.content));
                                HapticFeedback.lightImpact();
                                ref
                                    .read(engineControllerProvider.notifier)
                                    .notifyToast('Copied');
                              },
                              icon: const Icon(LucideIcons.copy),
                            ),
                            if (m.isUrl)
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                iconSize: 16,
                                tooltip: 'Open link',
                                onPressed: () async {
                                  try {
                                    await launchUrl(
                                      Uri.parse(m.content.trim()),
                                      mode: LaunchMode.externalApplication,
                                    );
                                  } catch (_) {}
                                },
                                icon: Icon(LucideIcons.externalLink, color: p.cyan),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
