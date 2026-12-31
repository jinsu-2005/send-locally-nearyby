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
    if (Platform.isWindows) {
      await Process.run('explorer', [folderPath]);
    } else if (Platform.isMacOS) {
      await Process.run('open', [folderPath]);
    } else if (Platform.isLinux) {
      await Process.run('xdg-open', [folderPath]);
    } else {
      await OpenFilex.open(folderPath);
    }
  }

  Future<void> _revealFile(String filePath) async {
    if (Platform.isWindows) {
      await Process.run('explorer', ['/select,', filePath]);
    } else if (Platform.isMacOS) {
      await Process.run('open', ['-R', filePath]);
    } else if (Platform.isLinux) {
      await Process.run('xdg-open', [path_lib.dirname(filePath)]);
    } else {
      await OpenFilex.open(filePath);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final st = ref.watch(engineControllerProvider);
    final activeTransfers = st.activeTransfers.values.toList();

    return Padding(
      padding: const EdgeInsets.all(20),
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
                        hintText: 'Search history...',
                        prefixIcon: Icon(LucideIcons.search, size: 16),
                      ),
                    ),
                  ),
                  if (PlatformBridge.isDesktop && st.config != null) ...[
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: () => _openFolder(st.config!.saveDir),
                      icon: const Icon(LucideIcons.folderOpen, size: 15),
                      label: const Text('Open Folder'),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: 'all', label: Text('All')),
                      ButtonSegment(value: 'file', label: Text('Files')),
                      ButtonSegment(value: 'text', label: Text('Text')),
                    ],
                    selected: {st.historyFilter},
                    onSelectionChanged: (sel) => ref
                        .read(engineControllerProvider.notifier)
                        .refreshHistory(filter: sel.first),
                  ),
                  const Spacer(),
                  if (st.history.isNotEmpty)
                    TextButton(
                      onPressed: () =>
                          ref.read(engineControllerProvider.notifier).clearHistory(),
                      child: Text('Clear', style: TextStyle(color: p.muted)),
                    ),
                ],
              ),
              if (activeTransfers.isNotEmpty) ...[
                const SizedBox(height: 14),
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
                        child: Text(
                          'No transfers yet',
                          style: TextStyle(color: p.muted, fontSize: 13.5),
                        ),
                      )
                    : ListView.separated(
                        itemCount: st.history.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, i) {
                          final item = st.history[i];
                          final isIncoming = item.direction == 'incoming';
                          final isText = item.kind == 'text';
                          final isUrl = isText &&
                              (item.textContent?.trim().startsWith('http://') == true ||
                                  item.textContent?.trim().startsWith('https://') == true);

                          return SurfaceCard(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 11,
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 36,
                                  height: 36,
                                  decoration: BoxDecoration(
                                    color: p.surfaceAlt,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: p.border),
                                  ),
                                  child: Icon(
                                    categoryIcon(item.category, item.kind),
                                    size: 17,
                                    color: isIncoming ? p.emerald : p.primary,
                                  ),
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
                                          fontWeight: FontWeight.w600,
                                          fontSize: 13.5,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '${isIncoming ? 'From' : 'To'} ${item.peerAlias}'
                                        '${!isText ? ' · ${formatBytes(item.sizeBytes)} · ${item.category}' : ''}',
                                        style: AppTheme.mono(size: 11.5, color: p.muted),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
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
                                      onPressed: () => launchUrl(
                                        Uri.parse(item.textContent!.trim()),
                                        mode: LaunchMode.externalApplication,
                                      ),
                                      icon: Icon(
                                        LucideIcons.externalLink,
                                        color: p.primary,
                                      ),
                                    ),
                                ] else if (item.savedPath != null) ...[
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    iconSize: 16,
                                    tooltip: 'Open',
                                    onPressed: () => OpenFilex.open(item.savedPath!),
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
