import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/config/brand_config.dart';
import '../../../core/models/engine_models.dart';
import '../../../core/services/update_service.dart';
import '../../../core/state/engine_controller.dart';
import '../../../core/theme/app_theme.dart';
import '../../../platform/platform_bridge.dart';
import '../../shared/common_widgets.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  bool _togglingHotspot = false;
  bool _showAdvanced = false;

  // Update state
  bool _checkingUpdate = false;
  bool _downloadingUpdate = false;
  double _downloadProgress = 0;
  String? _updateStatus;
  AppUpdateInfo? _updateInfo;
  bool _isMsix = false;

  @override
  void initState() {
    super.initState();
    if (Platform.isWindows) {
      PlatformBridge.instance.isWindowsMsixPackage().then((v) {
        if (mounted) setState(() => _isMsix = v);
      });
    }
  }

  Future<void> _renameDevice(String currentAlias) async {
    final next = await showPrismTextInputSheet(
      context,
      title: 'Device Name',
      subtitle: 'Shown to nearby devices on your local network',
      initialValue: currentAlias,
      hintText: 'Enter device name',
    );
    if (next != null && next.isNotEmpty) {
      await ref.read(engineControllerProvider.notifier).updateSettings(alias: next);
    }
  }

  Future<void> _editPort({
    required String title,
    required int currentPort,
    required Future<void> Function(int) onSave,
  }) async {
    final raw = await showPrismTextInputSheet(
      context,
      title: title,
      subtitle: 'Choose a port between 1024 and 65535 (restart app to apply)',
      initialValue: currentPort.toString(),
      hintText: '$currentPort',
      numeric: true,
    );
    if (raw == null) return;
    final parsed = int.tryParse(raw);
    if (parsed != null && parsed >= 1024 && parsed <= 65535) {
      await onSave(parsed);
      ref.read(engineControllerProvider.notifier).notifyToast('Saved port $parsed');
    } else {
      ref.read(engineControllerProvider.notifier).notifyToast('Port must be 1024–65535');
    }
  }

  Future<void> _pickSaveFolder() async {
    try {
      final dir = await FilePicker.platform.getDirectoryPath();
      if (dir != null && dir.isNotEmpty) {
        await ref.read(engineControllerProvider.notifier).updateSettings(saveDir: dir);
      }
    } catch (_) {
      ref.read(engineControllerProvider.notifier).notifyToast('Could not pick folder');
    }
  }

  Future<void> _toggleHotspot(bool v) async {
    if (_togglingHotspot) return;
    setState(() => _togglingHotspot = true);
    try {
      await ref.read(engineControllerProvider.notifier).toggleLocalHotspot(v);
    } finally {
      if (mounted) setState(() => _togglingHotspot = false);
    }
  }

  Future<void> _checkForUpdates() async {
    if (_checkingUpdate || _downloadingUpdate) return;
    if (_isMsix) {
      await UpdateService.instance.openMicrosoftStore();
      return;
    }

    setState(() {
      _checkingUpdate = true;
      _updateStatus = null;
    });
    try {
      final info = await UpdateService.instance.checkForUpdates();
      if (!mounted) return;
      setState(() {
        _updateInfo = info;
        _updateStatus = info.hasUpdate
            ? 'Version ${info.latestVersion} is available!'
            : 'You are on the latest version (v${info.currentVersion}).';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _updateStatus = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  Future<void> _installUpdate() async {
    final info = _updateInfo;
    if (info == null || _downloadingUpdate) return;

    setState(() {
      _downloadingUpdate = true;
      _downloadProgress = 0;
      _updateStatus = 'Downloading ${info.assetName ?? 'update'}...';
    });
    try {
      final outcome = await UpdateService.instance.downloadAndInstall(
        info,
        onProgress: (pct, rx, total) {
          if (!mounted) return;
          setState(() {
            _downloadProgress = pct;
            _updateStatus = total > 0
                ? 'Downloading ${(pct * 100).round()}% · ${formatBytes(rx)} / ${formatBytes(total)}'
                : 'Downloading ${formatBytes(rx)}...';
          });
        },
      );
      if (!mounted) return;
      if (outcome == 'needs_install_permission') {
        setState(() {
          _updateStatus = 'Allow "Install unknown apps", then tap Install Update again.';
        });
      } else if (outcome == 'ok') {
        setState(() {
          _updateStatus = 'Installer launched.';
        });
      } else {
        setState(() {
          _updateStatus = 'Update ready ($outcome).';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _updateStatus = 'Update failed: ${e.toString().replaceFirst('Exception: ', '')}';
      });
    } finally {
      if (mounted) setState(() => _downloadingUpdate = false);
    }
  }

  Future<void> _openUrl(String url) async {
    try {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (_) {
      ref.read(engineControllerProvider.notifier).notifyToast('Could not open link');
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final st = ref.watch(engineControllerProvider);
    final cfg = st.config;
    if (cfg == null) {
      return const Center(child: CircularProgressIndicator());
    }

    final isWide = MediaQuery.of(context).size.width >= 760;

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(18, 8, 18, isWide ? 42 : 124),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 1. GENERAL
              const _SectionLabel('General'),
              const SizedBox(height: 8),
              SurfaceCard(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    _SettingTile(
                      icon: LucideIcons.smartphone,
                      iconColor: p.primary,
                      title: 'Device Name',
                      subtitle: cfg.alias,
                      onTap: () => _renameDevice(cfg.alias),
                    ),
                    Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                    _SettingTile(
                      icon: LucideIcons.folder,
                      iconColor: p.amber,
                      title: 'Save Folder',
                      subtitle: cfg.saveDir,
                      monoSubtitle: true,
                      onTap: _pickSaveFolder,
                    ),
                    Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                    _SettingSwitch(
                      icon: LucideIcons.folderTree,
                      iconColor: p.emerald,
                      title: 'Categorize by File Type',
                      subtitle: 'Sort into Images, Videos, Documents, Apps, etc.',
                      value: cfg.organizeByType,
                      onChanged: (v) => ref
                          .read(engineControllerProvider.notifier)
                          .updateSettings(organizeByType: v),
                    ),
                    Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              TintedIconBadge(
                                icon: LucideIcons.shieldCheck,
                                color: p.cyan,
                                size: 34,
                                iconSize: 16,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      'Incoming Connections',
                                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                                    ),
                                    Text(
                                      cfg.receiveMode == 'auto_save'
                                          ? 'Accepts incoming connections & files automatically'
                                          : cfg.receiveMode == 'off'
                                              ? 'Blocks all incoming connection requests'
                                              : 'Shows an Accept / Decline popup before connecting',
                                      style: TextStyle(fontSize: 11.5, color: p.muted),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          PrismSegmentedPill<String>(
                            options: const [
                              (value: 'ask', label: 'Ask First', icon: null),
                              (value: 'auto_save', label: 'Auto-Accept', icon: null),
                              (value: 'off', label: 'Off', icon: null),
                            ],
                            selected: cfg.receiveMode,
                            accentColor: cfg.receiveMode == 'auto_save' ? p.emerald : p.primary,
                            onChanged: (rm) => ref
                                .read(engineControllerProvider.notifier)
                                .updateSettings(receiveMode: rm),
                          ),
                        ],
                      ),
                    ),
                    Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              TintedIconBadge(
                                icon: LucideIcons.palette,
                                color: p.violet,
                                size: 34,
                                iconSize: 16,
                              ),
                              const SizedBox(width: 12),
                              const Text(
                                'Appearance',
                                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          PrismSegmentedPill<ThemeMode>(
                            options: const [
                              (value: ThemeMode.dark, label: 'Dark', icon: LucideIcons.moon),
                              (value: ThemeMode.light, label: 'Light', icon: LucideIcons.sun),
                              (value: ThemeMode.system, label: 'Auto', icon: LucideIcons.monitor),
                            ],
                            selected: st.themeMode,
                            accentColor: p.violet,
                            onChanged: (m) => ref
                                .read(engineControllerProvider.notifier)
                                .setThemeMode(m),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 20),

              // 2. SHARING & NETWORK (Clean, non-scary)
              const _SectionLabel('Sharing & Network'),
              const SizedBox(height: 8),
              SurfaceCard(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    _SettingSwitch(
                      icon: LucideIcons.keyRound,
                      iconColor: p.primary,
                      title: 'Require PIN for Web Share',
                      subtitle: 'Guests enter a 4-digit PIN (auto-filled when scanning QR)',
                      value: cfg.requirePin,
                      onChanged: (v) => ref
                          .read(engineControllerProvider.notifier)
                          .updateSettings(requirePin: v),
                    ),
                    Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                    _SettingSwitch(
                      icon: LucideIcons.radio,
                      iconColor: p.amber,
                      title: 'Direct Offline Hotspot',
                      subtitle: Platform.isWindows
                          ? 'Creates a private Wi-Fi network — share with zero router or internet'
                          : 'Share directly phone-to-PC with zero Wi-Fi router or SIM',
                      value: st.hotspot?.active ?? false,
                      onChanged: _togglingHotspot ? null : _toggleHotspot,
                    ),
                    if (st.hotspot?.active == true) ...[
                      Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: p.amber.withValues(alpha: p.isDark ? 0.12 : 0.08),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: p.amber.withValues(alpha: 0.35)),
                          ),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: QrImageView(
                                  data: st.hotspot!.wifiQrPayload,
                                  size: 90,
                                  backgroundColor: Colors.white,
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    StatusDotPill(label: 'Hotspot Active', color: p.amber),
                                    const SizedBox(height: 8),
                                    Text(
                                      st.hotspot!.ssid,
                                      style: AppTheme.mono(size: 13.5, weight: FontWeight.w700),
                                    ),
                                    const SizedBox(height: 4),
                                    Row(
                                      children: [
                                        Expanded(
                                          child: SelectableText(
                                            st.hotspot!.passphrase,
                                            style: AppTheme.mono(size: 13, color: p.cyan),
                                          ),
                                        ),
                                        IconButton(
                                          visualDensity: VisualDensity.compact,
                                          iconSize: 15,
                                          tooltip: 'Copy Password',
                                          onPressed: () {
                                            Clipboard.setData(
                                              ClipboardData(text: st.hotspot!.passphrase),
                                            );
                                            ref
                                                .read(engineControllerProvider.notifier)
                                                .notifyToast('Copied hotspot password');
                                          },
                                          icon: const Icon(LucideIcons.copy),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                    if (Platform.isWindows) ...[
                      Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            final msg = await PlatformBridge.instance.ensureWindowsFirewallRules(
                              cfg.appPort,
                              cfg.webSharePort,
                            );
                            ref.read(engineControllerProvider.notifier).notifyToast(msg);
                          },
                          icon: Icon(LucideIcons.shieldCheck, size: 15, color: p.emerald),
                          label: const Text('Allow in Windows Firewall'),
                        ),
                      ),
                    ] else if (Platform.isLinux) ...[
                      Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: OutlinedButton.icon(
                          onPressed: () {
                            final cmd = PlatformBridge.instance
                                .linuxFirewallCommand(cfg.appPort, cfg.webSharePort);
                            Clipboard.setData(ClipboardData(text: cmd));
                            ref.read(engineControllerProvider.notifier).notifyToast('Copied UFW command');
                          },
                          icon: const Icon(LucideIcons.terminal, size: 15),
                          label: const Text('Copy UFW Firewall Command'),
                        ),
                      ),
                    ],
                    Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                    InkWell(
                      onTap: () => setState(() => _showAdvanced = !_showAdvanced),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        child: Row(
                          children: [
                            TintedIconBadge(
                              icon: LucideIcons.slidersHorizontal,
                              color: p.muted,
                              size: 34,
                              iconSize: 16,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'Advanced',
                                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                                  ),
                                  Text(
                                    'Encrypted transfers (TLS 1.3) are always on automatically',
                                    style: TextStyle(fontSize: 11.5, color: p.muted),
                                  ),
                                ],
                              ),
                            ),
                            Icon(
                              _showAdvanced ? LucideIcons.chevronUp : LucideIcons.chevronDown,
                              size: 16,
                              color: p.muted,
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (_showAdvanced) ...[
                      Divider(height: 1, color: p.border.withValues(alpha: 0.5)),
                      _SettingTile(
                        icon: LucideIcons.network,
                        iconColor: p.cyan,
                        title: 'App Transfer Port',
                        subtitle: '${cfg.appPort}',
                        monoSubtitle: true,
                        onTap: () => _editPort(
                          title: 'App Transfer Port',
                          currentPort: cfg.appPort,
                          onSave: (port) => ref
                              .read(engineControllerProvider.notifier)
                              .updateSettings(appPort: port),
                        ),
                      ),
                      Divider(height: 1, color: p.border.withValues(alpha: 0.5)),
                      _SettingTile(
                        icon: LucideIcons.globe,
                        iconColor: p.cyan,
                        title: 'Web Share Port',
                        subtitle: '${cfg.webSharePort}',
                        monoSubtitle: true,
                        onTap: () => _editPort(
                          title: 'Web Share Port',
                          currentPort: cfg.webSharePort,
                          onSave: (port) => ref
                              .read(engineControllerProvider.notifier)
                              .updateSettings(webSharePort: port),
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 20),

              // 3. UPDATES
              const _SectionLabel('Updates'),
              const SizedBox(height: 8),
              SurfaceCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        TintedIconBadge(
                          icon: LucideIcons.downloadCloud,
                          color: p.cyan,
                          size: 38,
                          iconSize: 18,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _isMsix ? 'Microsoft Store Updates' : 'Software Updates',
                                style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                              ),
                              Text(
                                _isMsix
                                    ? 'Updates are delivered via Microsoft Store'
                                    : 'Current version v${BrandConfig.version} · via GitHub Releases',
                                style: TextStyle(fontSize: 12, color: p.muted),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          onPressed: (_checkingUpdate || _downloadingUpdate)
                              ? null
                              : _checkForUpdates,
                          child: Text(
                            _isMsix
                                ? 'Open Store'
                                : _checkingUpdate
                                    ? 'Checking...'
                                    : 'Check',
                          ),
                        ),
                      ],
                    ),
                    if (_updateStatus != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: p.surfaceAlt.withValues(alpha: 0.78),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: _updateInfo?.hasUpdate == true
                                ? p.emerald.withValues(alpha: 0.45)
                                : p.border,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              _updateStatus!,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: _updateInfo?.hasUpdate == true ? p.emerald : p.text,
                              ),
                            ),
                            if (_downloadingUpdate) ...[
                              const SizedBox(height: 8),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(99),
                                child: LinearProgressIndicator(
                                  value: _downloadProgress > 0 ? _downloadProgress : null,
                                  minHeight: 6,
                                  color: p.cyan,
                                  backgroundColor: p.border,
                                ),
                              ),
                            ] else if (_updateInfo?.hasUpdate == true) ...[
                              const SizedBox(height: 10),
                              PrismGradientButton(
                                label: Platform.isAndroid
                                    ? 'Download & Install Update'
                                    : 'Download Installer',
                                icon: LucideIcons.download,
                                colors: [p.emerald, p.cyan],
                                onPressed: _installUpdate,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 20),

              // 4. ABOUT
              const _SectionLabel('About'),
              const SizedBox(height: 8),
              SurfaceCard(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        children: [
                          const BrandLogoMark(size: 46),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    const Text(
                                      BrandConfig.appName,
                                      style: TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: -0.3,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: p.primary.withValues(alpha: 0.16),
                                        borderRadius: BorderRadius.circular(99),
                                      ),
                                      child: Text(
                                        'v${BrandConfig.version}',
                                        style: AppTheme.mono(
                                          size: 11.5,
                                          weight: FontWeight.w700,
                                          color: p.cyan,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  '${BrandConfig.tagline} · Free & Open Source (MIT)',
                                  style: TextStyle(fontSize: 12, color: p.muted),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                    _SettingTile(
                      icon: LucideIcons.codeXml,
                      iconColor: p.text,
                      title: 'GitHub Repository',
                      subtitle: 'github.com/${BrandConfig.githubRepo}',
                      monoSubtitle: true,
                      onTap: () => _openUrl('https://github.com/${BrandConfig.githubRepo}'),
                    ),
                    if (BrandConfig.websiteUrl.isNotEmpty) ...[
                      Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                      _SettingTile(
                        icon: LucideIcons.globe,
                        iconColor: p.cyan,
                        title: 'Official Website',
                        subtitle: BrandConfig.websiteUrl.replaceFirst(RegExp(r'^https?://'), ''),
                        monoSubtitle: true,
                        onTap: () => _openUrl(BrandConfig.websiteUrl),
                      ),
                    ],
                    Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                    _SettingTile(
                      icon: LucideIcons.bug,
                      iconColor: p.amber,
                      title: 'Report an Issue',
                      subtitle: 'Share feedback or report a bug on GitHub',
                      onTap: () => _openUrl('https://github.com/${BrandConfig.githubRepo}/issues'),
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

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.7,
          color: context.palette.muted,
        ),
      ),
    );
  }
}

class _SettingTile extends StatelessWidget {
  const _SettingTile({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    this.monoSubtitle = false,
    required this.onTap,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;
  final bool monoSubtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            TintedIconBadge(icon: icon, color: iconColor, size: 34, iconSize: 16),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: monoSubtitle
                        ? AppTheme.mono(size: 11.5, color: p.muted)
                        : TextStyle(fontSize: 12, color: p.muted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(LucideIcons.chevronRight, size: 16, color: p.muted),
          ],
        ),
      ),
    );
  }
}

class _SettingSwitch extends StatelessWidget {
  const _SettingSwitch({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          TintedIconBadge(icon: icon, color: iconColor, size: 34, iconSize: 16),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                const SizedBox(height: 1),
                Text(subtitle, style: TextStyle(fontSize: 11.5, color: p.muted)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Switch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}
