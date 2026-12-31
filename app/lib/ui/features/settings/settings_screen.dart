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

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  DiagnosticsReportModel? _diag;
  bool _runningDiag = false;
  bool _togglingHotspot = false;

  void _editTextDialog({
    required String title,
    required String initial,
    required Future<void> Function(String) onSave,
    bool numeric = false,
  }) {
    final ctrl = TextEditingController(text: initial);
    final p = context.palette;
    showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: p.border),
        ),
        title: Text(title),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: numeric ? TextInputType.number : TextInputType.text,
          style: numeric ? AppTheme.mono(size: 14) : null,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              final val = ctrl.text.trim();
              if (val.isEmpty) return;
              Navigator.of(context).pop();
              await onSave(val);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  Future<void> _pickSaveFolder() async {
    try {
      final dir = await FilePicker.platform.getDirectoryPath();
      if (dir != null && dir.isNotEmpty) {
        await ref
            .read(engineControllerProvider.notifier)
            .updateSettings(saveDir: dir);
      }
    } catch (_) {
      ref.read(engineControllerProvider.notifier).notifyToast('Could not pick folder');
    }
  }

  Future<void> _runDiagnostics() async {
    setState(() => _runningDiag = true);
    try {
      final report =
          await ref.read(engineControllerProvider.notifier).runDiagnostics();
      if (mounted && report != null) setState(() => _diag = report);
    } finally {
      if (mounted) setState(() => _runningDiag = false);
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

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final st = ref.watch(engineControllerProvider);
    final cfg = st.config;
    if (cfg == null) {
      return const Center(child: CircularProgressIndicator());
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 36),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SectionLabel('General'),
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
                      onTap: () => _editTextDialog(
                        title: 'Device Name',
                        initial: cfg.alias,
                        onSave: (v) => ref
                            .read(engineControllerProvider.notifier)
                            .updateSettings(alias: v),
                      ),
                    ),
                    Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                    // Clean two-line Save Folder tile (zero ugly text wrapping!)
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
                      subtitle: 'Sort into Images, Videos, Docs, Apps, etc.',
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
                                icon: LucideIcons.zap,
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
                                      'Quick Save',
                                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                                    ),
                                    Text(
                                      cfg.receiveMode == 'auto_save'
                                          ? 'Auto-accepts incoming transfers'
                                          : cfg.receiveMode == 'off'
                                              ? 'Blocks all incoming transfers'
                                              : 'Asks Accept / Decline before saving',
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
                              (value: 'off', label: 'Off', icon: null),
                              (value: 'ask', label: 'Ask', icon: null),
                              (value: 'auto_save', label: 'Auto On', icon: null),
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
              _SectionLabel('Network & Security'),
              const SizedBox(height: 8),

              SurfaceCard(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    _SettingTile(
                      icon: LucideIcons.network,
                      iconColor: p.cyan,
                      title: 'Transfer Ports',
                      subtitle: 'App ${cfg.appPort} · Web Share ${cfg.webSharePort}',
                      monoSubtitle: true,
                      onTap: () => _editTextDialog(
                        title: 'App Port',
                        initial: cfg.appPort.toString(),
                        numeric: true,
                        onSave: (v) async {
                          final port = int.tryParse(v);
                          if (port != null && port >= 1024 && port <= 65535) {
                            await ref
                                .read(engineControllerProvider.notifier)
                                .updateSettings(appPort: port);
                          }
                        },
                      ),
                    ),
                    Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                    _SettingSwitch(
                      icon: LucideIcons.shieldCheck,
                      iconColor: p.emerald,
                      title: 'TLS 1.3 Encryption',
                      subtitle: 'Encrypts App-to-App LAN traffic',
                      value: cfg.tlsEnabled,
                      onChanged: (v) => ref
                          .read(engineControllerProvider.notifier)
                          .updateSettings(tlsEnabled: v),
                    ),
                    Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                    _SettingSwitch(
                      icon: LucideIcons.keyRound,
                      iconColor: p.primary,
                      title: 'Require PIN (Web Share)',
                      subtitle: 'Guests enter a 4-digit PIN to connect',
                      value: cfg.requirePin,
                      onChanged: (v) => ref
                          .read(engineControllerProvider.notifier)
                          .updateSettings(requirePin: v),
                    ),
                    Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                    _SettingSwitch(
                      icon: LucideIcons.lock,
                      iconColor: p.violet,
                      title: 'Web Share HTTPS',
                      subtitle: 'Self-signed HTTPS (shows browser cert warning)',
                      value: cfg.webShareHttps,
                      onChanged: (v) => ref
                          .read(engineControllerProvider.notifier)
                          .updateSettings(webShareHttps: v),
                    ),
                    Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                    _SettingSwitch(
                      icon: LucideIcons.radio,
                      iconColor: p.amber,
                      title: 'Direct Offline Hotspot',
                      subtitle: Platform.isWindows
                          ? 'Wi-Fi Direct SoftAP — share laptop-to-laptop with zero internet'
                          : 'Local-only hotspot — share directly with zero router or SIM',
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
                                  size: 98,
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
                    Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              TintedIconBadge(
                                icon: LucideIcons.activity,
                                color: p.emerald,
                                size: 34,
                                iconSize: 16,
                              ),
                              const SizedBox(width: 12),
                              const Expanded(
                                child: Text(
                                  'Network Diagnostics',
                                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                                ),
                              ),
                              OutlinedButton(
                                onPressed: _runningDiag ? null : _runDiagnostics,
                                child: Text(_runningDiag ? 'Checking...' : 'Check'),
                              ),
                            ],
                          ),
                          if (_diag != null) ...[
                            const SizedBox(height: 10),
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: p.surfaceAlt.withValues(alpha: 0.75),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: _diag!.appServerReachableLocally
                                      ? p.emerald.withValues(alpha: 0.4)
                                      : p.amber.withValues(alpha: 0.4),
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _diag!.statusSummary,
                                    style: AppTheme.mono(
                                      size: 12.5,
                                      weight: FontWeight.w600,
                                      color: _diag!.appServerReachableLocally
                                          ? p.emerald
                                          : p.amber,
                                    ),
                                  ),
                                  if (_diag!.fixHint != null) ...[
                                    const SizedBox(height: 4),
                                    Text(
                                      _diag!.fixHint!,
                                      style: TextStyle(fontSize: 12, color: p.muted),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                          if (Platform.isWindows) ...[
                            const SizedBox(height: 10),
                            OutlinedButton.icon(
                              onPressed: () async {
                                final msg = await PlatformBridge.instance
                                    .ensureWindowsFirewallRules(
                                  cfg.appPort,
                                  cfg.webSharePort,
                                );
                                ref
                                    .read(engineControllerProvider.notifier)
                                    .notifyToast(msg);
                              },
                              icon: Icon(LucideIcons.shieldAlert, size: 15, color: p.amber),
                              label: const Text('Allow in Windows Firewall'),
                            ),
                          ] else if (Platform.isLinux) ...[
                            const SizedBox(height: 10),
                            OutlinedButton.icon(
                              onPressed: () {
                                final cmd = PlatformBridge.instance
                                    .linuxFirewallCommand(cfg.appPort, cfg.webSharePort);
                                Clipboard.setData(ClipboardData(text: cmd));
                                ref
                                    .read(engineControllerProvider.notifier)
                                    .notifyToast('Copied ufw command');
                              },
                              icon: const Icon(LucideIcons.terminal, size: 15),
                              label: const Text('Copy UFW Allow Command'),
                            ),
                          ],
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

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text(
        text.toUpperCase(),
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.9,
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
                  Text(
                    title,
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: monoSubtitle
                        ? AppTheme.mono(size: 11.5, color: p.muted)
                        : TextStyle(fontSize: 12.5, color: p.muted),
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
    this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      child: Row(
        children: [
          TintedIconBadge(icon: icon, color: iconColor, size: 34, iconSize: 16),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 1),
                  Text(
                    subtitle!,
                    style: TextStyle(fontSize: 11.5, color: p.muted),
                  ),
                ],
              ],
            ),
          ),
          Switch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}
