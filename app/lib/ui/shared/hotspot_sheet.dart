import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/config/brand_config.dart';
import '../../core/state/engine_controller.dart';
import '../../core/theme/app_theme.dart';
import '../../platform/platform_bridge.dart';
import 'common_widgets.dart';

/// Interactive Hotspot Quick Sheet opened when tapping the top `Hotspot` pill
/// or offline hotspot controls anywhere in the app.
Future<void> openHotspotQuickSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const _HotspotQuickSheet(),
  );
}

/// Clean keyboard-safe editor for permanent custom Offline Hotspot Name & simple visible Password
/// (supported natively on Windows & Linux).
Future<void> openHotspotEditSheet(BuildContext context, WidgetRef ref) async {
  final alias = ref.read(engineControllerProvider).config?.alias;
  final saved = await PlatformBridge.instance.loadSavedHotspotConfig(defaultAlias: alias);
  if (!context.mounted) return;

  final updated = await showModalBottomSheet<({String name, String password})>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _HotspotEditSheet(
      initialName: saved.name,
      initialPassword: saved.password,
    ),
  );

  if (updated != null) {
    await ref.read(engineControllerProvider.notifier).saveHotspotCredentials(
          name: updated.name,
          password: updated.password,
        );
  }
}

class _HotspotQuickSheet extends ConsumerStatefulWidget {
  const _HotspotQuickSheet();

  @override
  ConsumerState<_HotspotQuickSheet> createState() => _HotspotQuickSheetState();
}

class _HotspotQuickSheetState extends ConsumerState<_HotspotQuickSheet> {
  bool _busy = false;

  Future<void> _toggle(bool enable) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await ref.read(engineControllerProvider.notifier).toggleLocalHotspot(enable);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final st = ref.watch(engineControllerProvider);
    final hs = st.hotspot;
    final active = hs?.active == true;
    final canCustomize = Platform.isWindows || Platform.isLinux;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
      child: Center(
        heightFactor: 1.0,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: SurfaceCard(
            radius: 26,
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            borderColor: active ? p.amber.withValues(alpha: 0.45) : p.border,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: p.border,
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      TintedIconBadge(
                        icon: LucideIcons.radio,
                        color: p.amber,
                        size: 36,
                        iconSize: 18,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Offline Hotspot',
                              style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800),
                            ),
                            Text(
                              active ? 'Ready for other devices to join' : 'Direct Wi-Fi — no router needed',
                              style: TextStyle(fontSize: 12, color: p.muted),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: () => Navigator.of(context).pop(),
                        icon: Icon(LucideIcons.x, size: 18, color: p.muted),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  if (active) ...[
                    Center(
                      child: Container(
                        padding: const EdgeInsets.all(13),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(20),
                          boxShadow: [
                            BoxShadow(
                              color: p.amber.withValues(alpha: 0.22),
                              blurRadius: 20,
                            ),
                          ],
                        ),
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            QrImageView(
                              data: hs!.wifiQrPayload,
                              size: 186,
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
                      ),
                    ),
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.all(13),
                      decoration: BoxDecoration(
                        color: p.surfaceAlt.withValues(alpha: 0.78),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: p.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'Wi-Fi Name',
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: p.muted),
                          ),
                          const SizedBox(height: 2),
                          SelectableText(
                            hs.ssid,
                            style: AppTheme.mono(size: 13.5, weight: FontWeight.w700, color: p.text),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            'Password',
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: p.muted),
                          ),
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Expanded(
                                child: SelectableText(
                                  hs.formattedPassphrase,
                                  style: AppTheme.mono(
                                    size: 16,
                                    weight: FontWeight.w800,
                                    color: p.cyan,
                                  ),
                                ),
                              ),
                              IconButton.outlined(
                                visualDensity: VisualDensity.compact,
                                iconSize: 15,
                                tooltip: 'Copy Password',
                                onPressed: () {
                                  Clipboard.setData(ClipboardData(text: hs.passphrase));
                                  HapticFeedback.lightImpact();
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
                    if (Platform.isAndroid && hs.disablesWifi) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Icon(LucideIcons.info, size: 14, color: p.amber),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              'Wi-Fi is paused on this phone while Offline Hotspot is active.',
                              style: TextStyle(fontSize: 11.5, color: p.muted),
                            ),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 10),
                    Text(
                      '1. Scan this QR or join the Wi-Fi on the other device.\n'
                      '2. Open ${BrandConfig.appName} — both devices appear automatically.',
                      style: TextStyle(fontSize: 12, color: p.muted, height: 1.4),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        if (canCustomize) ...[
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _busy ? null : () => openHotspotEditSheet(context, ref),
                              icon: const Icon(LucideIcons.pencil, size: 15),
                              label: const Text('Edit'),
                            ),
                          ),
                          const SizedBox(width: 10),
                        ] else if (Platform.isAndroid) ...[
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () =>
                                  PlatformBridge.instance.openAndroidHotspotSettings(),
                              icon: const Icon(LucideIcons.settings, size: 15),
                              label: const Text('Phone Hotspot'),
                            ),
                          ),
                          const SizedBox(width: 10),
                        ],
                        Expanded(
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              side: BorderSide(color: p.danger.withValues(alpha: 0.5)),
                            ),
                            onPressed: _busy ? null : () => _toggle(false),
                            icon: Icon(LucideIcons.powerOff, size: 15, color: p.danger),
                            label: Text(
                              _busy ? 'Stopping...' : 'Stop Hotspot',
                              style: TextStyle(color: p.danger, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ] else ...[
                    Text(
                      'Create a direct private Wi-Fi network so another phone or laptop can connect even with no Wi-Fi router around.',
                      style: TextStyle(fontSize: 13, color: p.muted, height: 1.4),
                    ),
                    const SizedBox(height: 16),
                    PrismGradientButton(
                      label: _busy ? 'Starting...' : 'Start Offline Hotspot',
                      icon: LucideIcons.radio,
                      colors: [p.amber, const Color(0xFFF97316)],
                      onPressed: _busy ? null : () => _toggle(true),
                    ),
                    if (canCustomize) ...[
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: () => openHotspotEditSheet(context, ref),
                        icon: const Icon(LucideIcons.pencil, size: 15),
                        label: const Text('Customize Name & Password'),
                      ),
                    ] else if (Platform.isAndroid) ...[
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: () => PlatformBridge.instance.openAndroidHotspotSettings(),
                        icon: const Icon(LucideIcons.settings, size: 15),
                        label: const Text('Use Phone\'s Built-in Hotspot'),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HotspotEditSheet extends StatefulWidget {
  const _HotspotEditSheet({
    required this.initialName,
    required this.initialPassword,
  });

  final String initialName;
  final String initialPassword;

  @override
  State<_HotspotEditSheet> createState() => _HotspotEditSheetState();
}

class _HotspotEditSheetState extends State<_HotspotEditSheet> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _passCtrl;
  String? _error;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.initialName);
    _passCtrl = TextEditingController(text: widget.initialPassword);
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  void _save() {
    final name = _nameCtrl.text.trim();
    final pass = _passCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Enter a hotspot name');
      return;
    }
    if (pass.length < 8 || pass.length > 16) {
      setState(() => _error = 'Password must be 8 to 16 letters/numbers');
      return;
    }
    if (!RegExp(r'^[A-Za-z0-9]+$').hasMatch(pass)) {
      setState(() => _error = 'Use simple letters and numbers only (no symbols)');
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    Navigator.of(context).pop((name: name, password: pass));
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final inset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(12, 0, 12, 12 + inset),
      child: Center(
        heightFactor: 1.0,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: SurfaceCard(
            radius: 24,
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: p.border,
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                const Text(
                  'Offline Hotspot Credentials',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 4),
                Text(
                  'Saved permanently — use simple letters and 1–2 numbers so it is easy to type.',
                  style: TextStyle(fontSize: 12, color: p.muted),
                ),
                const SizedBox(height: 14),
                Text(
                  'Hotspot Name',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.muted),
                ),
                const SizedBox(height: 5),
                TextField(
                  controller: _nameCtrl,
                  maxLength: 22,
                  decoration: const InputDecoration(
                    hintText: 'MyPC@LocalShare',
                    counterText: '',
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Simple Password (always visible, 8–16 chars)',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.muted),
                ),
                const SizedBox(height: 5),
                TextField(
                  controller: _passCtrl,
                  maxLength: 16,
                  style: AppTheme.mono(size: 15, weight: FontWeight.w700),
                  onSubmitted: (_) => _save(),
                  decoration: const InputDecoration(
                    hintText: 'swiftlink42',
                    counterText: '',
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  Text(_error!, style: TextStyle(fontSize: 12, color: p.danger)),
                ],
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    OutlinedButton(
                      onPressed: () {
                        FocusManager.instance.primaryFocus?.unfocus();
                        Navigator.of(context).pop();
                      },
                      child: const Text('Cancel'),
                    ),
                    const SizedBox(width: 10),
                    FilledButton(
                      onPressed: _save,
                      child: const Text('Save'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
