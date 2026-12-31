import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/models/engine_models.dart';
import '../../../core/theme/app_theme.dart';
import '../../../platform/platform_bridge.dart';
import '../../shared/common_widgets.dart';

/// Searchable Android Installed Apps picker so users can share APKs directly over local Wi-Fi!
Future<List<String>?> openAndroidAppsPicker(BuildContext context) {
  return showModalBottomSheet<List<String>>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const _AppsPickerSheet(),
  );
}

class _AppsPickerSheet extends StatefulWidget {
  const _AppsPickerSheet();

  @override
  State<_AppsPickerSheet> createState() => _AppsPickerSheetState();
}

class _AppsPickerSheetState extends State<_AppsPickerSheet> {
  final _searchCtrl = TextEditingController();
  List<InstalledAppInfo> _allApps = const [];
  final Map<String, String> _selectedDisplayByPath = {};
  bool _loading = true;
  bool _showSystem = false;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _loadApps();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadApps() async {
    final apps = await PlatformBridge.instance.listInstalledAndroidApps();
    if (mounted) {
      setState(() {
        _allApps = apps;
        _loading = false;
      });
    }
  }

  List<InstalledAppInfo> get _filtered {
    final q = _query.trim().toLowerCase();
    return _allApps.where((app) {
      if (!_showSystem && app.isSystem) return false;
      if (q.isEmpty) return true;
      return app.name.toLowerCase().contains(q) ||
          app.packageName.toLowerCase().contains(q);
    }).toList();
  }

  String _safeApkFilename(InstalledAppInfo app) {
    final cleaned = app.name
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final base = cleaned.isEmpty ? app.packageName : cleaned;
    return base.toLowerCase().endsWith('.apk') ? base : '$base.apk';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final list = _filtered;

    return Container(
      height: MediaQuery.of(context).size.height * 0.85,
      margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: p.border),
      ),
      child: Column(
        children: [
          const SizedBox(height: 10),
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: p.border,
              borderRadius: BorderRadius.circular(99),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 12, 8),
            child: Row(
              children: [
                TintedIconBadge(
                  icon: LucideIcons.package,
                  color: p.emerald,
                  size: 36,
                  iconSize: 18,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Share Installed Apps',
                        style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
                      ),
                      Text(
                        '${list.length} apps · streams APK directly',
                        style: TextStyle(fontSize: 12, color: p.muted),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: Icon(LucideIcons.x, size: 19, color: p.muted),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: (v) => setState(() => _query = v),
                    decoration: const InputDecoration(
                      hintText: 'Search apps...',
                      prefixIcon: Icon(LucideIcons.search, size: 16),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilterChip(
                  label: const Text('System', style: TextStyle(fontSize: 12)),
                  selected: _showSystem,
                  onSelected: (v) => setState(() => _showSystem = v),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: _loading
                ? Center(child: CircularProgressIndicator(color: p.emerald))
                : list.isEmpty
                    ? Center(
                        child: Text(
                          'No matching apps found',
                          style: TextStyle(color: p.muted),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                        itemCount: list.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (_, i) {
                          final app = list[i];
                          final selected = _selectedDisplayByPath.containsKey(app.apkPath);
                          return InkWell(
                            borderRadius: BorderRadius.circular(14),
                            onTap: () {
                              HapticFeedback.selectionClick();
                              setState(() {
                                if (selected) {
                                  _selectedDisplayByPath.remove(app.apkPath);
                                } else {
                                  _selectedDisplayByPath[app.apkPath] = _safeApkFilename(app);
                                }
                              });
                            },
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 160),
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                              decoration: BoxDecoration(
                                color: selected
                                    ? p.emerald.withValues(alpha: p.isDark ? 0.18 : 0.12)
                                    : p.surfaceAlt.withValues(alpha: 0.65),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: selected
                                      ? p.emerald.withValues(alpha: 0.55)
                                      : p.border.withValues(alpha: 0.6),
                                ),
                              ),
                              child: Row(
                                children: [
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(11),
                                    child: app.iconBytes.isNotEmpty
                                        ? Image.memory(
                                            app.iconBytes,
                                            width: 40,
                                            height: 40,
                                            fit: BoxFit.cover,
                                          )
                                        : TintedIconBadge(
                                            icon: LucideIcons.package,
                                            color: p.emerald,
                                            size: 40,
                                            iconSize: 18,
                                          ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          app.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                            fontSize: 14,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          '${app.versionName.isNotEmpty ? 'v${app.versionName} · ' : ''}${formatBytes(app.sizeBytes)}',
                                          style: AppTheme.mono(size: 11.5, color: p.muted),
                                        ),
                                      ],
                                    ),
                                  ),
                                  AnimatedContainer(
                                    duration: const Duration(milliseconds: 160),
                                    width: 24,
                                    height: 24,
                                    decoration: BoxDecoration(
                                      color: selected ? p.emerald : Colors.transparent,
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: selected ? p.emerald : p.border,
                                        width: 1.6,
                                      ),
                                    ),
                                    child: selected
                                        ? const Icon(LucideIcons.check, size: 14, color: Colors.white)
                                        : null,
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
          ),
          if (_selectedDisplayByPath.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
              child: PrismGradientButton(
                label:
                    'Select ${_selectedDisplayByPath.length} App${_selectedDisplayByPath.length > 1 ? 's' : ''}',
                icon: LucideIcons.check,
                colors: [p.emerald, p.cyan],
                onPressed: () {
                  final encoded = _selectedDisplayByPath.entries
                      .map((e) => '${e.key}\t${e.value}')
                      .toList();
                  Navigator.of(context).pop(encoded);
                },
              ),
            ),
        ],
      ),
    );
  }
}
