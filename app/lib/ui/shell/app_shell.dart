import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/config/brand_config.dart';
import '../../core/state/engine_controller.dart';
import '../../core/theme/app_theme.dart';
import '../features/history/history_screen.dart';
import '../features/receive/receive_screen.dart';
import '../features/send/send_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/web_share/web_share_screen.dart';

GoRouter createAppRouter() {
  return GoRouter(
    initialLocation: '/receive',
    routes: [
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) {
          return AppShell(navigationShell: navigationShell);
        },
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/receive',
                builder: (_, _) => const ReceiveScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/send',
                builder: (_, _) => const SendScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/web-share',
                builder: (_, _) => const WebShareScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/history',
                builder: (_, _) => const HistoryScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/settings',
                builder: (_, _) => const SettingsScreen(),
              ),
            ],
          ),
        ],
      ),
    ],
  );
}

class _NavSpec {
  const _NavSpec(this.label, this.icon);
  final String label;
  final IconData icon;
}

const _navItems = [
  _NavSpec('Receive', LucideIcons.arrowDownToLine),
  _NavSpec('Send', LucideIcons.arrowUpFromLine),
  _NavSpec('Web Share', LucideIcons.globe),
  _NavSpec('History', LucideIcons.clock),
  _NavSpec('Settings', LucideIcons.settings),
];

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key, required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  bool _sidebarExpanded = true;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final st = ref.watch(engineControllerProvider);
    final idx = widget.navigationShell.currentIndex;

    // Show concise toast messages emitted by Rust/controller
    ref.listen<String?>(
      engineControllerProvider.select((s) => s.toastMessage),
      (prev, next) {
        if (next != null && next.isNotEmpty) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(
                content: Text(next),
                behavior: SnackBarBehavior.floating,
                duration: const Duration(seconds: 2),
              ),
            );
          ref.read(engineControllerProvider.notifier).clearToast();
        }
      },
    );

    final isDesktopLayout = MediaQuery.of(context).size.width >= 760;

    final content = st.initializing
        ? const Center(child: CircularProgressIndicator())
        : st.initError != null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(LucideIcons.triangleAlert, size: 32, color: p.danger),
                      const SizedBox(height: 12),
                      Text(st.initError!, textAlign: TextAlign.center),
                      const SizedBox(height: 14),
                      FilledButton(
                        onPressed: () => ref
                            .read(engineControllerProvider.notifier)
                            .bootstrap(),
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                ),
              )
            : widget.navigationShell;

    if (isDesktopLayout) {
      return Scaffold(
        body: Row(
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              width: _sidebarExpanded ? 210 : 68,
              decoration: BoxDecoration(
                color: p.surface,
                border: Border(right: BorderSide(color: p.border)),
              ),
              child: SafeArea(
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 14, 10, 14),
                      child: Row(
                        children: [
                          Icon(LucideIcons.arrowUpDown, size: 20, color: p.primary),
                          if (_sidebarExpanded) ...[
                            const SizedBox(width: 10),
                            const Expanded(
                              child: Text(
                                BrandConfig.appName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: -0.2,
                                ),
                              ),
                            ),
                          ],
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            iconSize: 16,
                            tooltip: _sidebarExpanded ? 'Collapse' : 'Expand',
                            onPressed: () => setState(
                              () => _sidebarExpanded = !_sidebarExpanded,
                            ),
                            icon: Icon(
                              _sidebarExpanded
                                  ? LucideIcons.panelLeftClose
                                  : LucideIcons.panelLeftOpen,
                              color: p.muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ListView.builder(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        itemCount: _navItems.length,
                        itemBuilder: (_, i) {
                          final item = _navItems[i];
                          final selected = i == idx;
                          final showDot = (i == 0 && st.pendingRequest != null) ||
                              (i == 2 && st.webShare.running) ||
                              (i == 3 && st.activeTransfers.isNotEmpty);

                          return Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(10),
                              onTap: () => widget.navigationShell.goBranch(i),
                              child: Container(
                                height: 40,
                                padding: EdgeInsets.symmetric(
                                  horizontal: _sidebarExpanded ? 12 : 0,
                                ),
                                decoration: BoxDecoration(
                                  color: selected
                                      ? p.primary.withValues(alpha: 0.14)
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Row(
                                  mainAxisAlignment: _sidebarExpanded
                                      ? MainAxisAlignment.start
                                      : MainAxisAlignment.center,
                                  children: [
                                    Icon(
                                      item.icon,
                                      size: 18,
                                      color: selected ? p.primary : p.muted,
                                    ),
                                    if (_sidebarExpanded) ...[
                                      const SizedBox(width: 11),
                                      Expanded(
                                        child: Text(
                                          item.label,
                                          style: TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: selected
                                                ? FontWeight.w600
                                                : FontWeight.w500,
                                            color: selected ? p.text : p.muted,
                                          ),
                                        ),
                                      ),
                                      if (showDot)
                                        Container(
                                          width: 7,
                                          height: 7,
                                          decoration: BoxDecoration(
                                            color: i == 3 ? p.cyan : p.emerald,
                                            shape: BoxShape.circle,
                                          ),
                                        ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        mainAxisAlignment: _sidebarExpanded
                            ? MainAxisAlignment.spaceBetween
                            : MainAxisAlignment.center,
                        children: [
                          if (_sidebarExpanded)
                            Expanded(
                              child: Text(
                                st.primaryIp,
                                style: AppTheme.mono(size: 11.5, color: p.muted),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            iconSize: 16,
                            tooltip: 'Toggle Theme',
                            onPressed: () {
                              final next = st.themeMode == ThemeMode.dark
                                  ? ThemeMode.light
                                  : ThemeMode.dark;
                              ref
                                  .read(engineControllerProvider.notifier)
                                  .setThemeMode(next);
                            },
                            icon: Icon(
                              st.themeMode == ThemeMode.dark
                                  ? LucideIcons.sun
                                  : LucideIcons.moon,
                              color: p.muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(child: content),
          ],
        ),
      );
    }

    // Mobile shell: 4-tab bottom bar + top-right Settings gear
    final mobileTabIndex = idx < 4 ? idx : 0;
    return Scaffold(
      appBar: AppBar(
        title: Text(_navItems[idx].label),
        actions: [
          IconButton(
            tooltip: 'Settings',
            onPressed: () => widget.navigationShell.goBranch(4),
            icon: Icon(
              LucideIcons.settings,
              size: 20,
              color: idx == 4 ? p.primary : p.muted,
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: content,
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: p.border)),
        ),
        child: NavigationBar(
          selectedIndex: mobileTabIndex,
          onDestinationSelected: (i) => widget.navigationShell.goBranch(i),
          destinations: [
            for (int i = 0; i < 4; i++)
              NavigationDestination(
                icon: Icon(_navItems[i].icon),
                label: _navItems[i].label,
              ),
          ],
        ),
      ),
    );
  }
}
