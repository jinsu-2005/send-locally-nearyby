import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as path_lib;
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/models/engine_models.dart';
import '../../../core/state/engine_controller.dart';
import '../../../core/theme/app_theme.dart';
import '../../../platform/platform_bridge.dart';
import '../../shared/common_widgets.dart';
import '../send/apps_picker_sheet.dart';

/// Smart Auto-Collapsing Web Share Screen:
/// - 0 connected browsers -> big scannable QR + URL + 4-digit PIN
/// - >= 1 connected browser -> auto-collapses QR/PIN into compact top status bar (`+ Show QR`)
///   and expands the live browser share room!
class WebShareScreen extends ConsumerStatefulWidget {
  const WebShareScreen({super.key});

  @override
  ConsumerState<WebShareScreen> createState() => _WebShareScreenState();
}

class _WebShareScreenState extends ConsumerState<WebShareScreen> {
  final _textCtrl = TextEditingController();
  String? _selectedAdapterIp;
  bool _toggling = false;
  bool _manualExpandQr = false;
  bool _dragging = false;

  @override
  void dispose() {
    _textCtrl.dispose();
    super.dispose();
  }

  Future<void> _toggleServer(bool enable, {String? bindIp}) async {
    if (_toggling) return;
    setState(() {
      _toggling = true;
      if (!enable) _manualExpandQr = false;
    });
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

  Future<void> _addMedia() async {
    try {
      final res = await FilePicker.platform.pickFiles(
        type: FileType.media,
        allowMultiple: true,
      );
      if (res == null) return;
      final paths = res.paths.whereType<String>().toList();
      if (paths.isNotEmpty) {
        await ref.read(engineControllerProvider.notifier).sharePathsOnWeb(paths);
      }
    } catch (_) {
      ref.read(engineControllerProvider.notifier).notifyToast('Could not pick media');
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

  void _showBrowserHelp() {
    final p = context.palette;
    showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
        child: Center(
          heightFactor: 1.0,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: SurfaceCard(
              radius: 24,
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 38,
                      height: 4,
                      decoration: BoxDecoration(
                        color: p.border,
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      TintedIconBadge(
                        icon: LucideIcons.circleHelp,
                        color: p.cyan,
                        size: 36,
                        iconSize: 18,
                      ),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: Text(
                          'How Browser Sharing Works',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  _HelpBullet(
                    icon: LucideIcons.download,
                    color: p.emerald,
                    title: 'Saving files on the browser',
                    body:
                        'Browsers cannot save files silently. Guests simply tap Download next to a file — even multi-GB videos stream straight to Downloads.',
                  ),
                  const SizedBox(height: 10),
                  _HelpBullet(
                    icon: LucideIcons.wifi,
                    color: p.cyan,
                    title: 'If the browser mentions HTTP',
                    body:
                        'Chrome or Edge may show an HTTP notice for local Wi-Fi addresses. Tap "Continue to site" — transfers stay 100% on your local Wi-Fi.',
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: () => Navigator.of(sheetCtx).pop(),
                    child: const Text('Got it'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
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
    final ws = st.webShare;
    final adapters = st.adapters.where((a) => !a.isLoopback).toList();
    final effectiveBindIp = _selectedAdapterIp ?? ws.bindIp;
    final qrUrl = ws.requirePin ? '${ws.url}?pin=${ws.pin}' : ws.url;
    final isWide = MediaQuery.of(context).size.width >= 760;

    final hasGuests = ws.connectedClients.isNotEmpty;
    final showQrCard = ws.running && (!hasGuests || _manualExpandQr);
    final webTransfers = st.activeTransfers.values
        .where((t) => t.sessionId.startsWith('web_'))
        .toList();
    final webFeed = st.sessionFeed['web_room'] ?? const [];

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
              // Top Browser Bridge Header & Smart Auto-Collapsing QR/PIN Card
              SurfaceCard(
                radius: 22,
                borderColor: ws.running ? p.emerald.withValues(alpha: 0.45) : null,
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
                                    'Web Share',
                                    style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800),
                                  ),
                                  const SizedBox(width: 8),
                                  StatusDotPill(
                                    label: !ws.running
                                        ? 'Off'
                                        : hasGuests
                                            ? '${ws.connectedClients.length} Connected'
                                            : 'Waiting',
                                    color: ws.running ? p.emerald : p.muted,
                                  ),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                ws.running
                                    ? (hasGuests
                                        ? 'Browser connected — send & receive files or links'
                                        : 'Scan QR or open URL in any browser')
                                    : 'Share with any browser — no app install needed',
                                style: TextStyle(fontSize: 12, color: p.muted),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: 'How Web Share works',
                          onPressed: _showBrowserHelp,
                          icon: Icon(LucideIcons.circleHelp, size: 18, color: p.muted),
                        ),
                        Switch(
                          value: ws.running,
                          onChanged: _toggling ? null : (v) => _toggleServer(v),
                        ),
                      ],
                    ),

                    // Compact live control strip when connected and QR auto-collapsed!
                    if (ws.running && hasGuests) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                        decoration: BoxDecoration(
                          color: p.surfaceAlt.withValues(alpha: 0.78),
                          borderRadius: BorderRadius.circular(13),
                          border: Border.all(color: p.emerald.withValues(alpha: 0.35)),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Wrap(
                                spacing: 10,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  InkWell(
                                    onTap: () {
                                      Clipboard.setData(ClipboardData(text: ws.url));
                                      HapticFeedback.lightImpact();
                                      ref
                                          .read(engineControllerProvider.notifier)
                                          .notifyToast('Copied ${ws.url}');
                                    },
                                    child: Text(
                                      ws.url,
                                      style: AppTheme.mono(
                                        size: 12.5,
                                        weight: FontWeight.w600,
                                        color: p.text,
                                      ),
                                    ),
                                  ),
                                  if (ws.requirePin)
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: p.cyan.withValues(alpha: 0.14),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        'PIN ${ws.pin}',
                                        style: AppTheme.mono(
                                          size: 12,
                                          weight: FontWeight.w700,
                                          color: p.cyan,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                              ),
                              onPressed: () =>
                                  setState(() => _manualExpandQr = !_manualExpandQr),
                              icon: Icon(
                                _manualExpandQr ? LucideIcons.chevronUp : LucideIcons.qrCode,
                                size: 14,
                              ),
                              label: Text(_manualExpandQr ? 'Hide QR' : '+ Show QR'),
                            ),
                          ],
                        ),
                      ),
                    ],

                    if (!ws.running) ...[
                      const SizedBox(height: 14),
                      PrismGradientButton(
                        label: _toggling ? 'Starting...' : 'Start Web Share',
                        icon: LucideIcons.power,
                        colors: [p.cyan, p.primary],
                        onPressed: _toggling ? null : () => _toggleServer(true),
                      ),
                    ],

                    // Expanded QR + URL + PIN view (auto-shown when 0 guests or user taps + Show QR)
                    if (showQrCard) ...[
                      if (PlatformBridge.isDesktop && adapters.length > 1) ...[
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            Text(
                              'Network',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: p.muted,
                              ),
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
                      const SizedBox(height: 16),
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final wide = constraints.maxWidth > 480;
                          final qrBox = Container(
                            padding: const EdgeInsets.all(13),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(18),
                              boxShadow: [
                                BoxShadow(
                                  color: p.emerald.withValues(alpha: 0.18),
                                  blurRadius: 20,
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
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: p.muted,
                                ),
                              ),
                              const SizedBox(height: 6),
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
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 13,
                                    vertical: 10,
                                  ),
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
                                          style: AppTheme.mono(
                                            size: 13.5,
                                            weight: FontWeight.w600,
                                            color: p.text,
                                          ),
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
                                const SizedBox(height: 12),
                                Text(
                                  '4-Digit PIN',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: p.muted,
                                  ),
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
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 18,
                                          vertical: 8,
                                        ),
                                        decoration: BoxDecoration(
                                          color: p.surfaceAlt.withValues(alpha: 0.8),
                                          borderRadius: BorderRadius.circular(12),
                                          border: Border.all(
                                            color: p.cyan.withValues(alpha: 0.35),
                                          ),
                                        ),
                                        child: Text(
                                          ws.pin,
                                          style: AppTheme.mono(
                                            size: 23,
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
                                label: ws.requirePin
                                    ? 'Private Local Wi-Fi · PIN Protected'
                                    : 'Private Local Wi-Fi · Direct Access',
                                color: p.cyan,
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

              if (ws.running) ...[
                // Connected Browsers Strip
                if (hasGuests) ...[
                  const SizedBox(height: 12),
                  SurfaceCard(
                    padding: const EdgeInsets.all(13),
                    borderColor: p.emerald.withValues(alpha: 0.32),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              'CONNECTED BROWSERS',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.6,
                                color: p.emerald,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '${ws.connectedClients.length}',
                              style: AppTheme.mono(size: 11.5, color: p.emerald),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        for (final client in ws.connectedClients)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Row(
                              children: [
                                TintedIconBadge(
                                  icon: LucideIcons.globe,
                                  color: p.emerald,
                                  size: 32,
                                  iconSize: 15,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        client.peerAlias,
                                        style: const TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      Text(
                                        client.peerIp,
                                        style: AppTheme.mono(size: 11.5, color: p.muted),
                                      ),
                                    ],
                                  ),
                                ),
                                OutlinedButton(
                                  style: OutlinedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                  ),
                                  onPressed: () => ref
                                      .read(engineControllerProvider.notifier)
                                      .kickWebClient(client.sessionId),
                                  child: Text(
                                    'Disconnect',
                                    style: TextStyle(color: p.danger, fontSize: 12),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 12),

                // Share Controls (Send Files / Media / Folder / Apps / Text to Browsers)
                SurfaceCard(
                  borderColor: _dragging ? p.cyan : null,
                  tintColor: _dragging ? p.cyan : null,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const Expanded(
                            child: Text(
                              'Send to Connected Browsers',
                              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                            ),
                          ),
                          if (ws.sharedFiles.isNotEmpty)
                            Text(
                              '${ws.sharedFiles.length} shared',
                              style: AppTheme.mono(size: 12, color: p.cyan),
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          PrismGradientButton(
                            label: 'Files',
                            icon: LucideIcons.filePlus,
                            colors: [p.primary, p.cyan],
                            onPressed: _addFiles,
                          ),
                          OutlinedButton.icon(
                            onPressed: _addMedia,
                            icon: Icon(LucideIcons.image, size: 15, color: p.rose),
                            label: const Text('Media'),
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
                                hintText: 'Send a link or message to browsers...',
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
                                          style: const TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        Text(
                                          '${formatBytes(f.sizeBytes)} · Ready for browser download',
                                          style: AppTheme.mono(size: 11.5, color: p.muted),
                                        ),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    iconSize: 16,
                                    tooltip: 'Remove from browser',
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

                // Active Uploads from Browsers
                if (webTransfers.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  for (final t in webTransfers) ...[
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

                // Live Activity Feed (Files uploaded from browsers & exchanged messages)
                if (webFeed.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  SurfaceCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            const Expanded(
                              child: Text(
                                'Live Activity',
                                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                              ),
                            ),
                            Text(
                              '${webFeed.length} item${webFeed.length == 1 ? '' : 's'}',
                              style: AppTheme.mono(size: 12, color: p.muted),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        for (final item in webFeed.take(40)) ...[
                          _buildWebFeedTile(p, item),
                          const SizedBox(height: 8),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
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
          if (paths.isNotEmpty) {
            ref.read(engineControllerProvider.notifier).sharePathsOnWeb(paths);
          }
        },
        child: body,
      );
    }

    return body;
  }

  Widget _buildWebFeedTile(AppPalette p, RoomFeedItem item) {
    final outgoing = item.direction == 'outgoing';
    if (item.isText) {
      final text = item.textContent ?? item.title;
      return Container(
        padding: const EdgeInsets.all(11),
        decoration: BoxDecoration(
          color: outgoing
              ? p.primary.withValues(alpha: p.isDark ? 0.16 : 0.09)
              : p.emerald.withValues(alpha: p.isDark ? 0.14 : 0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: (outgoing ? p.primary : p.emerald).withValues(alpha: 0.35),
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
                    outgoing ? '↑ You → Browsers' : '↓ ${item.senderAlias}',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: outgoing ? p.cyan : p.emerald,
                    ),
                  ),
                  const SizedBox(height: 3),
                  SelectableText(text, style: const TextStyle(fontSize: 13.5)),
                ],
              ),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              iconSize: 15,
              tooltip: 'Copy',
              onPressed: () {
                Clipboard.setData(ClipboardData(text: text));
                ref.read(engineControllerProvider.notifier).notifyToast('Copied');
              },
              icon: const Icon(LucideIcons.copy),
            ),
            if (item.isUrl)
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 15,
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

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: p.surfaceAlt.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.emerald.withValues(alpha: 0.32)),
      ),
      child: Row(
        children: [
          TintedIconBadge(
            icon: categoryIcon(item.category, 'file'),
            color: categoryColor(item.category, 'file', p),
            size: 34,
            iconSize: 16,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                ),
                Text(
                  '↓ From ${item.senderAlias} · ${formatBytes(item.sizeBytes)}',
                  style: AppTheme.mono(size: 11.5, color: p.emerald),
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

class _HelpBullet extends StatelessWidget {
  const _HelpBullet({
    required this.icon,
    required this.color,
    required this.title,
    required this.body,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TintedIconBadge(icon: icon, color: color, size: 32, iconSize: 15),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
              const SizedBox(height: 2),
              Text(body, style: TextStyle(fontSize: 12, color: p.muted, height: 1.35)),
            ],
          ),
        ),
      ],
    );
  }
}
