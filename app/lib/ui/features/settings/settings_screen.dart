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
          borderRadius: BorderRadius.circular(14),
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
    final dir = await FilePicker.platform.getDirectoryPath();
    if (dir != null && dir.isNotEmpty) {
      await ref
          .read(engineControllerProvider.notifier)
          .updateSettings(saveDir: dir);
    }
  }

  Future<void> _runDiagnostics() async {
    setState(() => _runningDiag = true);
    try {
      final report =
          await ref.read(engineControllerProvider.notifier).runDiagnostics();
      if (mounted) setState(() => _diag = report);
    } finally {
      if (mounted) setState(() => _runningDiag = false);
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
      padding: const EdgeInsets.all(20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'General',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: p.muted,
                ),
              ),
              const SizedBox(height: 8),
              SurfaceCard(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    _SettingTile(
                      icon: LucideIcons.smartphone,
                      title: 'Device Name',
                      trailing: Text(
                        cfg.alias,
                        style: TextStyle(color: p.muted, fontSize: 13.5),
                      ),
                      onTap: () => _editTextDialog(
                        title: 'Device Name',
                        initial: cfg.alias,
                        onSave: (v) => ref
                            .read(engineControllerProvider.notifier)
                            .updateSettings(alias: v),
                      ),
                    ),
                    Divider(height: 1, color: p.border),
                    _SettingTile(
                      icon: LucideIcons.folder,
                      title: 'Save Folder',
                      trailing: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 240),
                        child: Text(
                          cfg.saveDir,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.mono(size: 12, color: p.muted),
                        ),
                      ),
                      onTap: _pickSaveFolder,
                    ),
                    Divider(height: 1, color: p.border),
                    _SettingSwitch(
                      icon: LucideIcons.folderTree,
                      title: 'Categorize by File Type',
                      value: cfg.organizeByType,
                      onChanged: (v) => ref
                          .read(engineControllerProvider.notifier)
                          .updateSettings(organizeByType: v),
                    ),
                    Divider(height: 1, color: p.border),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      child: Row(
                        children: [
                          Icon(LucideIcons.download, size: 17, color: p.muted),
                          const SizedBox(width: 12),
                          const Expanded(
                            child: Text('Quick Save', style: TextStyle(fontSize: 14)),
                          ),
                          SegmentedButton<String>(
                            showSelectedIcon: false,
                            segments: const [
                              ButtonSegment(value: 'off', label: Text('Off')),
                              ButtonSegment(value: 'ask', label: Text('Ask')),
                              ButtonSegment(value: 'auto_save', label: Text('On')),
                            ],
                            selected: {cfg.receiveMode},
                            onSelectionChanged: (sel) => ref
                                .read(engineControllerProvider.notifier)
                                .updateSettings(receiveMode: sel.first),
                          ),
                        ],
                      ),
                    ),
                    Divider(height: 1, color: p.border),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      child: Row(
                        children: [
                          Icon(LucideIcons.palette, size: 17, color: p.muted),
                          const SizedBox(width: 12),
                          const Expanded(
                            child: Text('Theme', style: TextStyle(fontSize: 14)),
                          ),
                          SegmentedButton<ThemeMode>(
                            showSelectedIcon: false,
                            segments: const [
                              ButtonSegment(value: ThemeMode.dark, label: Text('Dark')),
                              ButtonSegment(value: ThemeMode.light, label: Text('Light')),
                              ButtonSegment(value: ThemeMode.system, label: Text('Auto')),
                            ],
                            selected: {st.themeMode},
                            onSelectionChanged: (sel) => ref
                                .read(engineControllerProvider.notifier)
                                .setThemeMode(sel.first),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 22),
              Text(
                'Network & Security',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: p.muted,
                ),
              ),
              const SizedBox(height: 8),
              SurfaceCard(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    _SettingTile(
                      icon: LucideIcons.network,
                      title: 'Port',
                      trailing: Text(
                        '${cfg.appPort} / ${cfg.webSharePort}',
                        style: AppTheme.mono(size: 13, color: p.muted),
                      ),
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
                    Divider(height: 1, color: p.border),
                    _SettingSwitch(
                      icon: LucideIcons.shieldCheck,
                      title: 'Encryption (TLS 1.3)',
                      value: cfg.tlsEnabled,
                      onChanged: (v) => ref
                          .read(engineControllerProvider.notifier)
                          .updateSettings(tlsEnabled: v),
                    ),
                    Divider(height: 1, color: p.border),
                    _SettingSwitch(
                      icon: LucideIcons.keyRound,
                      title: 'Require PIN (Web Share)',
                      value: cfg.requirePin,
                      onChanged: (v) => ref
                          .read(engineControllerProvider.notifier)
                          .updateSettings(requirePin: v),
                    ),
                    Divider(height: 1, color: p.border),
                    _SettingSwitch(
                      icon: LucideIcons.lock,
                      title: 'Web Share HTTPS',
                      value: cfg.webShareHttps,
                      onChanged: (v) => ref
                          .read(engineControllerProvider.notifier)
                          .updateSettings(webShareHttps: v),
                    ),
                    Divider(height: 1, color: p.border),
                    _SettingSwitch(
                      icon: LucideIcons.radio,
                      title: 'Local Hotspot',
                      value: st.hotspot?.active ?? false,
                      onChanged: (v) => ref
                          .read(engineControllerProvider.notifier)
                          .toggleLocalHotspot(v),
                    ),
                    if (st.hotspot?.active == true) ...[
                      Divider(height: 1, color: p.border),
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: QrImageView(
                                data: st.hotspot!.wifiQrPayload,
                                size: 96,
                                backgroundColor: Colors.white,
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    st.hotspot!.ssid,
                                    style: AppTheme.mono(size: 13.5, weight: FontWeight.w600),
                                  ),
                                  const SizedBox(height: 4),
                                  SelectableText(
                                    st.hotspot!.passphrase,
                                    style: AppTheme.mono(size: 13, color: p.muted),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    Divider(height: 1, color: p.border),
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Icon(LucideIcons.activity, size: 17, color: p.muted),
                              const SizedBox(width: 12),
                              const Expanded(
                                child: Text(
                                  'Network Diagnostics',
                                  style: TextStyle(fontSize: 14),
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
                                color: p.surfaceAlt,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: p.border),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _diag!.statusSummary,
                                    style: AppTheme.mono(
                                      size: 12.5,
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
                              icon: const Icon(LucideIcons.shieldAlert, size: 15),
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

class _SettingTile extends StatelessWidget {
  const _SettingTile({
    required this.icon,
    required this.title,
    required this.trailing,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final Widget trailing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        child: Row(
          children: [
            Icon(icon, size: 17, color: p.muted),
            const SizedBox(width: 12),
            Expanded(child: Text(title, style: const TextStyle(fontSize: 14))),
            const SizedBox(width: 8),
            trailing,
            const SizedBox(width: 6),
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
    required this.title,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: Row(
        children: [
          Icon(icon, size: 17, color: p.muted),
          const SizedBox(width: 12),
          Expanded(child: Text(title, style: const TextStyle(fontSize: 14))),
          Switch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}
