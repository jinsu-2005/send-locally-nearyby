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
import '../../shared/hotspot_sheet.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  bool _togglingHotspot = false;
  bool _showAdvanced = false;

  // Update & Windows Firewall state
  bool _checkingUpdate = false;
  bool _downloadingUpdate = false;
  double _downloadProgress = 0;
  String? _updateStatus;
  AppUpdateInfo? _updateInfo;
  bool _isMsix = false;
  bool? _firewallAllowed;
  bool _applyingFirewall = false;

  @override
  void initState() {
    super.initState();
    if (Platform.isWindows) {
      PlatformBridge.instance.isWindowsMsixPackage().then((v) {
        if (mounted) setState(() => _isMsix = v);
      });
      _refreshFirewallStatus();
    }
  }

  Future<void> _refreshFirewallStatus() async {
    final ok = await PlatformBridge.instance.checkWindowsFirewallAllowed();
    if (mounted) setState(() => _firewallAllowed = ok);
  }

  Future<void> _applyFirewallRules(EngineConfigModel cfg) async {
    if (_applyingFirewall) return;
    setState(() => _applyingFirewall = true);
    try {
      final msg = await PlatformBridge.instance.ensureWindowsFirewallRules(
        cfg.appPort,
        cfg.webSharePort,
      );
      final ok = await PlatformBridge.instance.checkWindowsFirewallAllowed();
      if (mounted) setState(() => _firewallAllowed = ok);
      ref.read(engineControllerProvider.notifier).notifyToast(
            msg,
            kind: ok ? 'success' : 'info',
          );
    } finally {
      if (mounted) setState(() => _applyingFirewall = false);
    }
  }

  void _showHotspotHelp() {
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
            constraints: const BoxConstraints(maxWidth: 440),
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
                        icon: LucideIcons.radio,
                        color: p.amber,
                        size: 36,
                        iconSize: 18,
                      ),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: Text(
                          'Offline Hotspot Guide',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Use this when there is no Wi-Fi router nearby. Either device can turn it on:',
                    style: TextStyle(fontSize: 12.5, color: p.muted, height: 1.35),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '1. Turn on Offline Hotspot on this device.\n'
                    '2. On the other device, scan the Wi-Fi QR code (or join the Wi-Fi using the 8-digit password).\n'
                    '3. Open ${BrandConfig.appName} — both devices appear automatically and can send or receive.',
                    style: TextStyle(fontSize: 13, color: p.text, height: 1.45),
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

    final size = MediaQuery.of(context).size;
    final isWide = size.width >= 760 && size.height >= 520;

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(18, 8, 18, isWide ? 42 : 154),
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
                                      'Incoming Transfers',
                                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                                    ),
                                    const SizedBox(height: 1),
                                    Text(
                                      cfg.receiveMode == 'auto_save'
                                          ? 'Saves incoming files automatically'
                                          : cfg.receiveMode == 'off'
                                              ? 'Blocks incoming connections'
                                              : 'Asks before accepting each device',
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
                              (value: 'auto_save', label: 'Auto', icon: null),
                              (value: 'ask', label: 'Ask', icon: null),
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
                      value: cfg.requirePin,
                      onChanged: (v) => ref
                          .read(engineControllerProvider.notifier)
                          .updateSettings(requirePin: v),
                    ),
                    Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                    _SettingSwitch(
                      icon: LucideIcons.radio,
                      iconColor: p.amber,
                      title: 'Offline Hotspot',
                      subtitle: 'Direct Wi-Fi between devices — no router needed',
                      onHelpTap: _showHotspotHelp,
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
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(8),
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: QrImageView(
                                      data: st.hotspot!.wifiQrPayload,
                                      size: 88,
                                      backgroundColor: Colors.white,
                                    ),
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        StatusDotPill(label: 'Hotspot Active', color: p.amber),
                                        const SizedBox(height: 7),
                                        Text(
                                          st.hotspot!.ssid,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: AppTheme.mono(size: 13, weight: FontWeight.w700),
                                        ),
                                        const SizedBox(height: 4),
                                        Row(
                                          children: [
                                            Expanded(
                                              child: SelectableText(
                                                st.hotspot!.formattedPassphrase,
                                                style: AppTheme.mono(
                                                  size: 14,
                                                  weight: FontWeight.w700,
                                                  color: p.cyan,
                                                ),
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
                                                    .notifyToast('Copied password', kind: 'success');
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
                              const SizedBox(height: 10),
                              if (Platform.isAndroid && st.hotspot!.disablesWifi) ...[
                                Text(
                                  'Wi-Fi is paused on this phone while Offline Hotspot is active.',
                                  style: TextStyle(fontSize: 11.5, color: p.amber, height: 1.35),
                                ),
                                const SizedBox(height: 6),
                              ],
                              Text(
                                '1. Scan QR or join Wi-Fi on the other device.\n'
                                '2. Open ${BrandConfig.appName} — devices connect automatically.',
                                style: TextStyle(fontSize: 11.5, color: p.muted, height: 1.35),
                              ),
                              if (Platform.isWindows || Platform.isLinux) ...[
                                const SizedBox(height: 10),
                                Align(
                                  alignment: Alignment.centerLeft,
                                  child: OutlinedButton.icon(
                                    style: OutlinedButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 7,
                                      ),
                                    ),
                                    onPressed: () => openHotspotEditSheet(context, ref),
                                    icon: const Icon(LucideIcons.pencil, size: 14),
                                    label: const Text('Edit Name & Password'),
                                  ),
                                ),
                              ] else if (Platform.isAndroid) ...[
                                const SizedBox(height: 10),
                                Align(
                                  alignment: Alignment.centerLeft,
                                  child: OutlinedButton.icon(
                                    style: OutlinedButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 7,
                                      ),
                                    ),
                                    onPressed: () =>
                                        PlatformBridge.instance.openAndroidHotspotSettings(),
                                    icon: const Icon(LucideIcons.settings, size: 14),
                                    label: const Text('Use Phone Hotspot'),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ] else if (Platform.isWindows || Platform.isLinux) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(60, 0, 14, 12),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () => openHotspotEditSheet(context, ref),
                            icon: Icon(LucideIcons.pencil, size: 13, color: p.cyan),
                            label: Text(
                              'Customize Hotspot Name & Password',
                              style: TextStyle(fontSize: 12, color: p.cyan),
                            ),
                          ),
                        ),
                      ),
                    ],
                    if (Platform.isWindows) ...[
                      Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                      InkWell(
                        onTap: _applyingFirewall ? null : () => _applyFirewallRules(cfg),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                          child: Row(
                            children: [
                              TintedIconBadge(
                                icon: LucideIcons.shieldCheck,
                                color: _firewallAllowed == true ? p.emerald : p.amber,
                                size: 34,
                                iconSize: 16,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      'Windows Firewall',
                                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                                    ),
                                    Text(
                                      _firewallAllowed == true
                                          ? 'Allowed on local network'
                                          : _firewallAllowed == false
                                              ? 'Action needed for LAN transfers'
                                              : 'Checking status...',
                                      style: TextStyle(fontSize: 11.5, color: p.muted),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              if (_firewallAllowed == true)
                                StatusDotPill(label: 'Allowed', color: p.emerald)
                              else
                                OutlinedButton(
                                  onPressed: _applyingFirewall
                                      ? null
                                      : () => _applyFirewallRules(cfg),
                                  style: OutlinedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 7,
                                    ),
                                  ),
                                  child: Text(_applyingFirewall ? 'Allowing...' : 'Allow'),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ] else if (Platform.isLinux) ...[
                      Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                      _SettingTile(
                        icon: LucideIcons.terminal,
                        iconColor: p.cyan,
                        title: 'Linux Firewall (UFW)',
                        subtitle: 'Copy allow command',
                        onTap: () {
                          final cmd = PlatformBridge.instance
                              .linuxFirewallCommand(cfg.appPort, cfg.webSharePort);
                          Clipboard.setData(ClipboardData(text: cmd));
                          ref
                              .read(engineControllerProvider.notifier)
                              .notifyToast('Copied UFW command', kind: 'success');
                        },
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
                            const Expanded(
                              child: Text(
                                'Advanced',
                                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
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
                                    ? 'Microsoft Store'
                                    : 'v${BrandConfig.version} · GitHub Releases',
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
    this.subtitle,
    this.monoSubtitle = false,
    required this.onTap,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String? subtitle;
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
                  if (subtitle != null && subtitle!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: monoSubtitle
                          ? AppTheme.mono(size: 11.5, color: p.muted)
                          : TextStyle(fontSize: 12, color: p.muted),
                    ),
                  ],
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
    this.subtitle,
    this.onHelpTap,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String? subtitle;
  final VoidCallback? onHelpTap;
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
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (onHelpTap != null) ...[
                      const SizedBox(width: 4),
                      InkWell(
                        borderRadius: BorderRadius.circular(99),
                        onTap: onHelpTap,
                        child: Padding(
                          padding: const EdgeInsets.all(2),
                          child: Icon(LucideIcons.circleHelp, size: 15, color: p.muted),
                        ),
                      ),
                    ],
                  ],
                ),
                if (subtitle != null && subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 1),
                  Text(subtitle!, style: TextStyle(fontSize: 11.5, color: p.muted)),
                ],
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
