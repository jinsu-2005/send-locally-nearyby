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

/// Compact pinned bar shown whenever one or more bidirectional App <-> App sessions are live.
class LiveSessionBanner extends ConsumerWidget {
  const LiveSessionBanner({super.key, required this.sessions});

  final List<ActiveSessionModel> sessions;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (sessions.isEmpty) return const SizedBox.shrink();
    final p = context.palette;
    final primary = sessions.first;

    return SurfaceCard(
      borderColor: p.emerald.withValues(alpha: 0.45),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          Icon(osIcon(primary.peerOs), size: 18, color: p.emerald),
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
                        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
                      ),
                    ),
                    const SizedBox(width: 8),
                    StatusDotPill(label: 'Two-Way', color: p.emerald),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${primary.peerIp} · Code ${primary.verificationCode}'
                  '${sessions.length > 1 ? ' · +${sessions.length - 1} more' : ''}',
                  style: AppTheme.mono(size: 11.5, color: p.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: () => openLiveSessionSheet(context, primary.sessionId),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            ),
            child: const Text('Open'),
          ),
          const SizedBox(width: 6),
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
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: context.palette.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (_) => FractionallySizedBox(
      heightFactor: 0.82,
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
    final res = await FilePicker.platform.pickFiles(allowMultiple: true);
    if (res == null) return;
    final paths = res.paths.whereType<String>().toList();
    if (paths.isNotEmpty) {
      await ref
          .read(engineControllerProvider.notifier)
          .sendItemsInSession(widget.sessionId, paths);
    }
  }

  Future<void> _pickFolder() async {
    final dir = await FilePicker.platform.getDirectoryPath();
    if (dir != null && dir.isNotEmpty) {
      await ref
          .read(engineControllerProvider.notifier)
          .sendItemsInSession(widget.sessionId, [dir]);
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

    if (session == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(LucideIcons.unplug, size: 28, color: p.muted),
            const SizedBox(height: 10),
            Text('Session closed', style: TextStyle(color: p.muted)),
            const SizedBox(height: 14),
            OutlinedButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    }

    final transfers = st.activeTransfers.values
        .where((t) => t.sessionId == widget.sessionId)
        .toList();
    final messages = st.sessionMessages[widget.sessionId] ?? const [];

    return Padding(
      padding: EdgeInsets.fromLTRB(
        18,
        14,
        18,
        18 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(osIcon(session.peerOs), size: 20, color: p.emerald),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      session.peerAlias,
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                    Text(
                      '${session.peerIp} · Code ${session.verificationCode}',
                      style: AppTheme.mono(size: 12, color: p.muted),
                    ),
                  ],
                ),
              ),
              StatusDotPill(label: 'Two-Way', color: p.emerald),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () async {
                  await ref
                      .read(engineControllerProvider.notifier)
                      .disconnectSession(session.sessionId);
                  if (context.mounted) Navigator.of(context).pop();
                },
                icon: Icon(LucideIcons.unplug, size: 15, color: p.danger),
                label: Text('Disconnect', style: TextStyle(color: p.danger)),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: _pickFiles,
                icon: const Icon(LucideIcons.fileUp, size: 16),
                label: const Text('Send Files'),
              ),
              if (!Platform.isIOS)
                OutlinedButton.icon(
                  onPressed: _pickFolder,
                  icon: const Icon(LucideIcons.folderUp, size: 16),
                  label: const Text('Send Folder'),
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
                    hintText: 'Send link or text...',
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
                    child: Text(
                      'Both devices can send files, folders, or text here.',
                      style: TextStyle(color: p.muted, fontSize: 13),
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
                              ? p.primary.withValues(alpha: 0.14)
                              : p.surfaceAlt,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: outgoing
                                ? p.primary.withValues(alpha: 0.35)
                                : p.border,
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
                                      fontWeight: FontWeight.w600,
                                      color: p.muted,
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
                                onPressed: () => launchUrl(
                                  Uri.parse(m.content.trim()),
                                  mode: LaunchMode.externalApplication,
                                ),
                                icon: Icon(LucideIcons.externalLink, color: p.primary),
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
