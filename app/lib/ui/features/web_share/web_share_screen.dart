import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../../core/models/engine_models.dart';
import '../../../core/state/engine_controller.dart';
import '../../../core/theme/app_theme.dart';
import '../../../platform/platform_bridge.dart';
import '../../shared/common_widgets.dart';

class WebShareScreen extends ConsumerStatefulWidget {
  const WebShareScreen({super.key});

  @override
  ConsumerState<WebShareScreen> createState() => _WebShareScreenState();
}

class _WebShareScreenState extends ConsumerState<WebShareScreen> {
  final _textCtrl = TextEditingController();
  String? _selectedAdapterIp;

  @override
  void dispose() {
    _textCtrl.dispose();
    super.dispose();
  }

  Future<void> _addFiles() async {
    final res = await FilePicker.platform.pickFiles(allowMultiple: true);
    if (res == null) return;
    final paths = res.paths.whereType<String>().toList();
    if (paths.isNotEmpty) {
      await ref.read(engineControllerProvider.notifier).sharePathsOnWeb(paths);
    }
  }

  Future<void> _addFolder() async {
    final dir = await FilePicker.platform.getDirectoryPath();
    if (dir != null && dir.isNotEmpty) {
      await ref.read(engineControllerProvider.notifier).sharePathsOnWeb([dir]);
    }
  }

  Future<void> _sendText() async {
    final txt = _textCtrl.text.trim();
    if (txt.isEmpty) return;
    _textCtrl.clear();
    await ref.read(engineControllerProvider.notifier).sendTextOnWeb(txt);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final st = ref.watch(engineControllerProvider);
    final ws = st.webShare;
    final adapters = st.adapters.where((a) => !a.isLoopback).toList();
    final effectiveBindIp = _selectedAdapterIp ?? ws.bindIp;
    final qrUrl = ws.requirePin ? '${ws.url}?pin=${ws.pin}' : ws.url;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SurfaceCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          LucideIcons.globe,
                          size: 20,
                          color: ws.running ? p.emerald : p.muted,
                        ),
                        const SizedBox(width: 10),
                        const Text(
                          'Web Share',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(width: 10),
                        StatusDotPill(
                          label: ws.running ? 'Running' : 'Stopped',
                          color: ws.running ? p.emerald : p.muted,
                        ),
                        const Spacer(),
                        Switch(
                          value: ws.running,
                          onChanged: (v) => ref
                              .read(engineControllerProvider.notifier)
                              .toggleWebShare(v, bindIp: _selectedAdapterIp),
                        ),
                      ],
                    ),
                    if (PlatformBridge.isDesktop && adapters.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Text(
                            'Adapter',
                            style: TextStyle(fontSize: 13, color: p.muted),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: DropdownButtonFormField<String>(
                              initialValue: adapters.any((a) => a.ip == effectiveBindIp)
                                  ? effectiveBindIp
                                  : adapters.first.ip,
                              isExpanded: true,
                              decoration: const InputDecoration(isDense: true),
                              items: adapters.map((a) {
                                final tag = a.isVirtual ? ' · virtual' : '';
                                return DropdownMenuItem(
                                  value: a.ip,
                                  child: Text(
                                    '${a.ip} (${a.name}$tag)',
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTheme.mono(size: 12.5),
                                  ),
                                );
                              }).toList(),
                              onChanged: (ip) {
                                setState(() => _selectedAdapterIp = ip);
                                if (ws.running && ip != null) {
                                  ref
                                      .read(engineControllerProvider.notifier)
                                      .toggleWebShare(true, bindIp: ip);
                                }
                              },
                            ),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 14),
                    SegmentedButton<String>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(value: 'two_way', label: Text('Two-Way')),
                        ButtonSegment(value: 'download_only', label: Text('Download Only')),
                        ButtonSegment(value: 'upload_only', label: Text('Upload Only')),
                      ],
                      selected: {ws.mode},
                      onSelectionChanged: (sel) => ref
                          .read(engineControllerProvider.notifier)
                          .setWebShareMode(sel.first),
                    ),
                    if (ws.running) ...[
                      const SizedBox(height: 18),
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final wide = constraints.maxWidth > 520;
                          final qrBox = Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: QrImageView(
                              data: qrUrl,
                              size: 156,
                              backgroundColor: Colors.white,
                            ),
                          );
                          final details = Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Local URL', style: TextStyle(fontSize: 12, color: p.muted)),
                              const SizedBox(height: 4),
                              InkWell(
                                borderRadius: BorderRadius.circular(8),
                                onTap: () {
                                  Clipboard.setData(ClipboardData(text: ws.url));
                                  ref
                                      .read(engineControllerProvider.notifier)
                                      .notifyToast('Copied ${ws.url}');
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                                  decoration: BoxDecoration(
                                    color: p.surfaceAlt,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: p.border),
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          ws.url,
                                          style: AppTheme.mono(size: 13.5, color: p.text),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Icon(LucideIcons.copy, size: 15, color: p.muted),
                                    ],
                                  ),
                                ),
                              ),
                              if (ws.requirePin) ...[
                                const SizedBox(height: 14),
                                Text('PIN', style: TextStyle(fontSize: 12, color: p.muted)),
                                const SizedBox(height: 4),
                                Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 16,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: p.surfaceAlt,
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(color: p.border),
                                      ),
                                      child: Text(
                                        ws.pin,
                                        style: AppTheme.mono(
                                          size: 22,
                                          weight: FontWeight.w700,
                                          letterSpacing: 6,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    IconButton.outlined(
                                      tooltip: 'New PIN',
                                      onPressed: () => ref
                                          .read(engineControllerProvider.notifier)
                                          .regenerateWebPin(),
                                      icon: const Icon(LucideIcons.refreshCw, size: 16),
                                    ),
                                  ],
                                ),
                              ],
                              const SizedBox(height: 12),
                              StatusDotPill(
                                label: ws.useHttps ? 'Local HTTPS' : 'Local HTTP · PIN protected',
                                color: ws.useHttps ? p.emerald : p.amber,
                              ),
                            ],
                          );

                          if (wide) {
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                qrBox,
                                const SizedBox(width: 20),
                                Expanded(child: details),
                              ],
                            );
                          }
                          return Column(
                            children: [
                              qrBox,
                              const SizedBox(height: 16),
                              details,
                            ],
                          );
                        },
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 14),
              SurfaceCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Text(
                          'Shared with Browsers',
                          style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                        ),
                        const Spacer(),
                        OutlinedButton.icon(
                          onPressed: _addFiles,
                          icon: const Icon(LucideIcons.plus, size: 15),
                          label: const Text('Files'),
                        ),
                        if (!Platform.isIOS) ...[
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            onPressed: _addFolder,
                            icon: const Icon(LucideIcons.folderPlus, size: 15),
                            label: const Text('Folder'),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _textCtrl,
                            onSubmitted: (_) => _sendText(),
                            decoration: const InputDecoration(
                              hintText: 'Share link or text with browsers...',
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
                    if (ws.sharedFiles.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      for (final f in ws.sharedFiles)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Row(
                            children: [
                              Icon(LucideIcons.file, size: 16, color: p.primary),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  f.relativePath ?? f.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              Text(
                                formatBytes(f.sizeBytes),
                                style: AppTheme.mono(size: 12, color: p.muted),
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                iconSize: 16,
                                tooltip: 'Remove',
                                onPressed: () => ref
                                    .read(engineControllerProvider.notifier)
                                    .removeWebSharedFile(f.fileId),
                                icon: Icon(LucideIcons.x, color: p.muted),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 14),
              SurfaceCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Connected Browsers (${ws.connectedClients.length})',
                      style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 10),
                    if (ws.connectedClients.isEmpty)
                      Text(
                        'None connected',
                        style: TextStyle(fontSize: 13, color: p.muted),
                      )
                    else
                      for (final c in ws.connectedClients)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Row(
                            children: [
                              Icon(LucideIcons.globe, size: 16, color: p.emerald),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      c.peerAlias,
                                      style: const TextStyle(fontWeight: FontWeight.w500),
                                    ),
                                    Text(
                                      c.peerIp,
                                      style: AppTheme.mono(size: 11.5, color: p.muted),
                                    ),
                                  ],
                                ),
                              ),
                              OutlinedButton(
                                onPressed: () => ref
                                    .read(engineControllerProvider.notifier)
                                    .kickWebClient(c.sessionId),
                                child: Text('Disconnect', style: TextStyle(color: p.danger)),
                              ),
                            ],
                          ),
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
