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
import '../send/apps_picker_sheet.dart';

class WebShareScreen extends ConsumerStatefulWidget {
  const WebShareScreen({super.key});

  @override
  ConsumerState<WebShareScreen> createState() => _WebShareScreenState();
}

class _WebShareScreenState extends ConsumerState<WebShareScreen> {
  final _textCtrl = TextEditingController();
  String? _selectedAdapterIp;
  bool _toggling = false;

  @override
  void dispose() {
    _textCtrl.dispose();
    super.dispose();
  }

  Future<void> _toggleServer(bool enable, {String? bindIp}) async {
    if (_toggling) return;
    setState(() => _toggling = true);
    HapticFeedback.lightImpact();
    try {
      await ref
          .read(engineControllerProvider.notifier)
          .toggleWebShare(enable, bindIp: bindIp ?? _selectedAdapterIp);
    } finally {
      if (mounted) setState(() => _toggling = false);
    }
  }

  Future<void> _addFiles() async {
    try {
      final res = await FilePicker.platform.pickFiles(allowMultiple: true);
      if (res == null) return;
      final paths = res.paths.whereType<String>().toList();
      if (paths.isNotEmpty) {
        await ref.read(engineControllerProvider.notifier).sharePathsOnWeb(paths);
      }
    } catch (_) {
      ref.read(engineControllerProvider.notifier).notifyToast('Could not pick files');
    }
  }

  Future<void> _addFolder() async {
    try {
      final dir = await FilePicker.platform.getDirectoryPath();
      if (dir != null && dir.isNotEmpty) {
        await ref.read(engineControllerProvider.notifier).sharePathsOnWeb([dir]);
      }
    } catch (_) {
      ref.read(engineControllerProvider.notifier).notifyToast('Could not pick folder');
    }
  }

  Future<void> _addApps() async {
    final paths = await openAndroidAppsPicker(context);
    if (paths != null && paths.isNotEmpty) {
      await ref.read(engineControllerProvider.notifier).sharePathsOnWeb(paths);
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
    final isWide = MediaQuery.of(context).size.width >= 760;

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        18,
        10,
        18,
        isWide ? 24 : (st.appSessions.isNotEmpty ? 168 : 108),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Hero Web Share Power Card
              SurfaceCard(
                radius: 22,
                borderColor: ws.running ? p.emerald.withValues(alpha: 0.45) : null,
                glowColor: ws.running ? p.emerald : null,
                tintColor: ws.running ? p.emerald : p.cyan,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        TintedIconBadge(
                          icon: LucideIcons.globe,
                          color: ws.running ? p.emerald : p.cyan,
                          size: 42,
                          iconSize: 20,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Text(
                                    'Browser Bridge',
                                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                                  ),
                                  const SizedBox(width: 8),
                                  StatusDotPill(
                                    label: ws.running ? 'Live' : 'Off',
                                    color: ws.running ? p.emerald : p.muted,
                                  ),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                ws.running
                                    ? 'Any phone or laptop browser on this Wi-Fi can connect'
                                    : 'Share with guests with zero app install & zero internet',
                                style: TextStyle(fontSize: 12, color: p.muted),
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          value: ws.running,
                          onChanged: _toggling ? null : (v) => _toggleServer(v),
                        ),
                      ],
                    ),

                    if (PlatformBridge.isDesktop && adapters.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Text(
                            'Adapter',
                            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: p.muted),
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
                                  _toggleServer(true, bindIp: ip);
                                }
                              },
                            ),
                          ),
                        ],
                      ),
                    ],

                    const SizedBox(height: 14),

                    PrismSegmentedPill<String>(
                      options: const [
                        (value: 'two_way', label: 'Two-Way', icon: LucideIcons.arrowLeftRight),
                        (value: 'download_only', label: 'Download', icon: LucideIcons.download),
                        (value: 'upload_only', label: 'Upload', icon: LucideIcons.upload),
                      ],
                      selected: ws.mode,
                      accentColor: ws.running ? p.emerald : p.cyan,
                      onChanged: (m) => ref
                          .read(engineControllerProvider.notifier)
                          .setWebShareMode(m),
                    ),

                    if (!ws.running) ...[
                      const SizedBox(height: 14),
                      PrismGradientButton(
                        label: _toggling ? 'Starting...' : 'Start Web Share',
                        icon: LucideIcons.power,
                        colors: [p.cyan, p.primary],
                        onPressed: _toggling ? null : () => _toggleServer(true),
                      ),
                    ] else ...[
                      const SizedBox(height: 18),
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final wide = constraints.maxWidth > 500;
                          final qrBox = Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(18),
                              boxShadow: [
                                BoxShadow(
                                  color: p.emerald.withValues(alpha: 0.22),
                                  blurRadius: 22,
                                ),
                              ],
                            ),
                            child: Stack(
                              alignment: Alignment.center,
                              children: [
                                QrImageView(
                                  data: qrUrl,
                                  size: 162,
                                  backgroundColor: Colors.white,
                                  errorCorrectionLevel: QrErrorCorrectLevel.H,
                                ),
                                Container(
                                  padding: const EdgeInsets.all(3),
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(9),
                                  ),
                                  child: const BrandLogoMark(size: 28),
                                ),
                              ],
                            ),
                          );
                          final details = Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Open in Browser',
                                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.muted),
                              ),
                              const SizedBox(height: 5),
                              InkWell(
                                borderRadius: BorderRadius.circular(12),
                                onTap: () {
                                  Clipboard.setData(ClipboardData(text: ws.url));
                                  HapticFeedback.lightImpact();
                                  ref
                                      .read(engineControllerProvider.notifier)
                                      .notifyToast('Copied ${ws.url}');
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
                                  decoration: BoxDecoration(
                                    color: p.surfaceAlt.withValues(alpha: 0.8),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: p.border),
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          ws.url,
                                          style: AppTheme.mono(size: 13.5, weight: FontWeight.w600, color: p.text),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Icon(LucideIcons.copy, size: 15, color: p.cyan),
                                    ],
                                  ),
                                ),
                              ),
                              if (ws.requirePin) ...[
                                const SizedBox(height: 14),
                                Text(
                                  '4-Digit PIN',
                                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.muted),
                                ),
                                const SizedBox(height: 5),
                                Row(
                                  children: [
                                    InkWell(
                                      borderRadius: BorderRadius.circular(12),
                                      onTap: () {
                                        Clipboard.setData(ClipboardData(text: ws.pin));
                                        ref
                                            .read(engineControllerProvider.notifier)
                                            .notifyToast('Copied PIN ${ws.pin}');
                                      },
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
                                        decoration: BoxDecoration(
                                          color: p.surfaceAlt.withValues(alpha: 0.8),
                                          borderRadius: BorderRadius.circular(12),
                                          border: Border.all(color: p.cyan.withValues(alpha: 0.35)),
                                        ),
                                        child: Text(
                                          ws.pin,
                                          style: AppTheme.mono(
                                            size: 24,
                                            weight: FontWeight.w800,
                                            letterSpacing: 7,
                                            color: p.cyan,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    IconButton.outlined(
                                      tooltip: 'New PIN',
                                      onPressed: () {
                                        HapticFeedback.lightImpact();
                                        ref
                                            .read(engineControllerProvider.notifier)
                                            .regenerateWebPin();
                                      },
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

              // Shared Items & Broadcast Text Card
              SurfaceCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'Shared with Browsers',
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                          ),
                        ),
                        Text(
                          '${ws.sharedFiles.length} item${ws.sharedFiles.length == 1 ? '' : 's'}',
                          style: AppTheme.mono(size: 12, color: p.muted),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          onPressed: _addFiles,
                          icon: Icon(LucideIcons.filePlus, size: 15, color: p.primary),
                          label: const Text('Files'),
                        ),
                        if (!Platform.isIOS)
                          OutlinedButton.icon(
                            onPressed: _addFolder,
                            icon: Icon(LucideIcons.folderPlus, size: 15, color: p.amber),
                            label: const Text('Folder'),
                          ),
                        if (Platform.isAndroid)
                          OutlinedButton.icon(
                            onPressed: _addApps,
                            icon: Icon(LucideIcons.package, size: 15, color: p.emerald),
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
                              hintText: 'Share a link or text with browsers...',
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
                          padding: const EdgeInsets.only(bottom: 7),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            decoration: BoxDecoration(
                              color: p.surfaceAlt.withValues(alpha: 0.65),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: p.border.withValues(alpha: 0.6)),
                            ),
                            child: Row(
                              children: [
                                TintedIconBadge(
                                  icon: f.name.toLowerCase().endsWith('.apk')
                                      ? LucideIcons.package
                                      : LucideIcons.file,
                                  color: f.name.toLowerCase().endsWith('.apk')
                                      ? p.emerald
                                      : p.primary,
                                  size: 32,
                                  iconSize: 15,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        f.relativePath ?? f.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                                      ),
                                      Text(
                                        formatBytes(f.sizeBytes),
                                        style: AppTheme.mono(size: 11.5, color: p.muted),
                                      ),
                                    ],
                                  ),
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
                        ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 14),

              // Connected Browsers Card
              SurfaceCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Text(
                          'Connected Browsers',
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: ws.connectedClients.isNotEmpty
                                ? p.emerald.withValues(alpha: 0.16)
                                : p.surfaceAlt,
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: Text(
                            '${ws.connectedClients.length}',
                            style: AppTheme.mono(
                              size: 11.5,
                              weight: FontWeight.w700,
                              color: ws.connectedClients.isNotEmpty ? p.emerald : p.muted,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    if (ws.connectedClients.isEmpty)
                      Text(
                        'No browsers connected yet',
                        style: TextStyle(fontSize: 13, color: p.muted),
                      )
                    else
                      for (final c in ws.connectedClients)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            children: [
                              TintedIconBadge(
                                icon: LucideIcons.globe,
                                color: p.emerald,
                                size: 36,
                                iconSize: 17,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      c.peerAlias,
                                      style: const TextStyle(fontWeight: FontWeight.w600),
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
