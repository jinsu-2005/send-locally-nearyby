import 'dart:io';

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

class HistoryScreen extends ConsumerStatefulWidget {
  const HistoryScreen({super.key});

  @override
  ConsumerState<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends ConsumerState<HistoryScreen> {
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _openFolder(String folderPath) async {
    try {
      if (Platform.isWindows) {
        await Process.run('explorer', [folderPath]);
      } else if (Platform.isMacOS) {
        await Process.run('open', [folderPath]);
      } else if (Platform.isLinux) {
        await Process.run('xdg-open', [folderPath]);
      } else {
        await OpenFilex.open(folderPath);
      }
    } catch (_) {
      ref.read(engineControllerProvider.notifier).notifyToast('Could not open folder');
    }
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
    } catch (_) {
      ref.read(engineControllerProvider.notifier).notifyToast('Could not reveal file');
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final st = ref.watch(engineControllerProvider);
    final activeTransfers = st.activeTransfers.values.toList();
    final size = MediaQuery.of(context).size;
    final isWide = size.width >= 760 && size.height >= 520;

    return Padding(
      padding: EdgeInsets.fromLTRB(18, 10, 18, isWide ? 18 : 0),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 780),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      onChanged: (q) => ref
                          .read(engineControllerProvider.notifier)
                          .refreshHistory(query: q),
                      decoration: const InputDecoration(
                        hintText: 'Search transfers, links, devices...',
                        prefixIcon: Icon(LucideIcons.search, size: 16),
                      ),
                    ),
                  ),
                  if (PlatformBridge.isDesktop && st.config != null) ...[
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: () => _openFolder(st.config!.saveDir),
                      icon: Icon(LucideIcons.folderOpen, size: 15, color: p.amber),
                      label: const Text('Open Folder'),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: PrismSegmentedPill<String>(
                      compact: true,
                      options: const [
                        (value: 'all', label: 'All', icon: null),
                        (value: 'file', label: 'Files', icon: LucideIcons.file),
                        (value: 'text', label: 'Text', icon: LucideIcons.type),
                      ],
                      selected: st.historyFilter,
                      accentColor: p.violet,
                      onChanged: (f) => ref
                          .read(engineControllerProvider.notifier)
                          .refreshHistory(filter: f),
                    ),
                  ),
                  if (st.history.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    TextButton.icon(
                      onPressed: () =>
                          ref.read(engineControllerProvider.notifier).clearHistory(),
                      icon: Icon(LucideIcons.trash2, size: 14, color: p.muted),
                      label: Text('Clear', style: TextStyle(color: p.muted)),
                    ),
                  ],
                ],
              ),
              if (activeTransfers.isNotEmpty) ...[
                const SizedBox(height: 12),
                for (final t in activeTransfers) ...[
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
                child: st.history.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TintedIconBadge(
                              icon: LucideIcons.clock,
                              color: p.violet,
                              size: 54,
                              iconSize: 24,
                            ),
                            const SizedBox(height: 12),
                            const Text(
                              'No transfers yet',
                              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Received & sent files, apps, and links will appear here.',
                              style: TextStyle(color: p.muted, fontSize: 12.5),
                            ),
                          ],
                        ),
                      )
                    : ListView.separated(
                        padding: EdgeInsets.only(
                          bottom: isWide ? 16 : (st.appSessions.isNotEmpty ? 168 : 108),
                        ),
                        itemCount: st.history.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, i) {
                          final item = st.history[i];
                          final isIncoming = item.direction == 'incoming';
                          final isText = item.kind == 'text';
                          final isUrl = isText &&
                              (item.textContent?.trim().startsWith('http://') == true ||
                                  item.textContent?.trim().startsWith('https://') == true);
                          final badgeColor = categoryColor(item.category, item.kind, p);

                          return SurfaceCard(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 13,
                              vertical: 11,
                            ),
                            child: Row(
                              children: [
                                TintedIconBadge(
                                  icon: categoryIcon(item.category, item.kind),
                                  color: badgeColor,
                                  size: 40,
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
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 13.5,
                                        ),
                                      ),
                                      const SizedBox(height: 3),
                                      Row(
                                        children: [
                                          Icon(
                                            isIncoming
                                                ? LucideIcons.arrowDownLeft
                                                : LucideIcons.arrowUpRight,
                                            size: 12,
                                            color: isIncoming ? p.emerald : p.primary,
                                          ),
                                          const SizedBox(width: 4),
                                          Expanded(
                                            child: Text(
                                              '${item.peerAlias}'
                                              '${!isText ? ' · ${formatBytes(item.sizeBytes)} · ${item.category}' : ''}',
                                              style: AppTheme.mono(size: 11.5, color: p.muted),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                                if (isText && item.textContent != null) ...[
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    iconSize: 16,
                                    tooltip: 'Copy',
                                    onPressed: () {
                                      Clipboard.setData(
                                        ClipboardData(text: item.textContent!),
                                      );
                                      HapticFeedback.lightImpact();
                                      ref
                                          .read(engineControllerProvider.notifier)
                                          .notifyToast('Copied');
                                    },
                                    icon: const Icon(LucideIcons.copy),
                                  ),
                                  if (isUrl)
                                    IconButton(
                                      visualDensity: VisualDensity.compact,
                                      iconSize: 16,
                                      tooltip: 'Open link',
                                      onPressed: () async {
                                        try {
                                          await launchUrl(
                                            Uri.parse(item.textContent!.trim()),
                                            mode: LaunchMode.externalApplication,
                                          );
                                        } catch (_) {}
                                      },
                                      icon: Icon(LucideIcons.externalLink, color: p.cyan),
                                    ),
                                ] else if (item.savedPath != null) ...[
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
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  iconSize: 16,
                                  tooltip: 'Delete entry',
                                  onPressed: () => ref
                                      .read(engineControllerProvider.notifier)
                                      .deleteHistoryItem(item.id),
                                  icon: Icon(LucideIcons.trash2, color: p.muted),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
