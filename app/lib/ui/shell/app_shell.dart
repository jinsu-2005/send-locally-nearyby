import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/config/brand_config.dart';
import '../../core/state/engine_controller.dart';
import '../../core/theme/app_theme.dart';
import '../features/history/history_screen.dart';
import '../features/receive/receive_screen.dart';
import '../features/send/send_screen.dart';
import '../features/session/live_session_sheet.dart';
import '../features/settings/settings_screen.dart';
import '../features/web_share/web_share_screen.dart';
import '../shared/common_widgets.dart';

/// Tracks the currently visible tab index so off-tab screens pause looping animations (0% idle GPU/RAM waste).
final activeTabIndexProvider = StateProvider<int>((ref) => 0);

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
      // Dedicated pushed mobile Settings route with a true Back button (never breaks bottom dock state!)
      GoRoute(
        path: '/settings-page',
        pageBuilder: (context, state) => CustomTransitionPage<void>(
          key: state.pageKey,
          transitionDuration: const Duration(milliseconds: 240),
          reverseTransitionDuration: const Duration(milliseconds: 200),
          child: const _MobileSettingsPage(),
          transitionsBuilder: (context, animation, secondaryAnimation, child) {
            final curved = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
            return FadeTransition(
              opacity: curved,
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: const Offset(0.05, 0),
                  end: Offset.zero,
                ).animate(curved),
                child: child,
              ),
            );
          },
        ),
      ),
    ],
  );
}

class _MobileSettingsPage extends StatelessWidget {
  const _MobileSettingsPage();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: false,
      body: PrismBackdrop(
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 16, 4),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: 'Back',
                      onPressed: () => context.pop(),
                      icon: const Icon(LucideIcons.arrowLeft, size: 21),
                    ),
                    const SizedBox(width: 4),
                    const Text(
                      'Settings',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.4,
                      ),
                    ),
                  ],
                ),
              ),
              const Expanded(child: SettingsScreen()),
            ],
          ),
        ),
      ),
    );
  }
}

class _NavSpec {
  const _NavSpec(this.label, this.icon, this.accentKind);
  final String label;
  final IconData icon;
  final String accentKind;
}

const _navItems = [
  _NavSpec('Receive', LucideIcons.arrowDownToLine, 'emerald'),
  _NavSpec('Send', LucideIcons.arrowUpFromLine, 'primary'),
  _NavSpec('Web Share', LucideIcons.globe, 'cyan'),
  _NavSpec('History', LucideIcons.clock, 'violet'),
  _NavSpec('Settings', LucideIcons.settings, 'primary'),
];

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key, required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  bool _sidebarExpanded = true;

  Color _navAccent(int i, AppPalette p) {
    switch (_navItems[i].accentKind) {
      case 'emerald':
        return p.emerald;
      case 'cyan':
        return p.cyan;
      case 'violet':
        return p.violet;
      default:
        return p.primary;
    }
  }

  void _selectBranch(int i) {
    if (i != widget.navigationShell.currentIndex) {
      HapticFeedback.selectionClick();
    }
    ref.read(activeTabIndexProvider.notifier).state = i;
    widget.navigationShell.goBranch(i);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final st = ref.watch(engineControllerProvider);
    final idx = widget.navigationShell.currentIndex;

    // Keep activeTabIndexProvider synchronized with GoRouter branch index
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ref.read(activeTabIndexProvider) != idx) {
        ref.read(activeTabIndexProvider.notifier).state = idx;
      }
    });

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
                margin: const EdgeInsets.fromLTRB(16, 0, 16, 92),
                duration: const Duration(seconds: 2),
              ),
            );
          ref.read(engineControllerProvider.notifier).clearToast();
        }
      },
    );

    final isDesktopLayout = MediaQuery.of(context).size.width >= 760;

    final bodyContent = st.initializing
        ? Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const BrandLogoMark(size: 62),
                const SizedBox(height: 18),
                SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.5, color: p.cyan),
                ),
              ],
            ),
          )
        : st.initError != null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: SurfaceCard(
                    borderColor: p.danger.withValues(alpha: 0.45),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TintedIconBadge(
                          icon: LucideIcons.triangleAlert,
                          color: p.danger,
                          size: 48,
                          iconSize: 22,
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          'Engine Startup Issue',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          st.initError!,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: p.muted, fontSize: 13),
                        ),
                        const SizedBox(height: 16),
                        PrismGradientButton(
                          label: 'Retry Startup',
                          icon: LucideIcons.refreshCw,
                          onPressed: () => ref
                              .read(engineControllerProvider.notifier)
                              .bootstrap(),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            : Column(
                children: [
                  if (!st.hasLanConnection && st.hotspot?.active != true)
                    _OfflineHotspotBanner(
                      onStartHotspot: () => ref
                          .read(engineControllerProvider.notifier)
                          .toggleLocalHotspot(true),
                    ),
                  Expanded(child: widget.navigationShell),
                ],
              );

    // ---------------- Desktop Glass Sidebar Shell ----------------
    if (isDesktopLayout) {
      return Scaffold(
        body: PrismBackdrop(
          child: Row(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                width: _sidebarExpanded ? 248 : 74,
                decoration: BoxDecoration(
                  color: p.glass,
                  border: Border(
                    right: BorderSide(
                      color: p.isDark
                          ? Colors.white.withValues(alpha: 0.08)
                          : p.border,
                    ),
                  ),
                ),
                child: SafeArea(
                  child: Column(
                    children: [
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          _sidebarExpanded ? 14 : 10,
                          12,
                          8,
                          10,
                        ),
                        child: Row(
                          mainAxisAlignment: _sidebarExpanded
                              ? MainAxisAlignment.start
                              : MainAxisAlignment.center,
                          children: [
                            const BrandLogoMark(size: 30),
                            if (_sidebarExpanded) ...[
                              const SizedBox(width: 11),
                              Expanded(
                                child: Text(
                                  BrandConfig.appName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.3,
                                  ),
                                ),
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                iconSize: 16,
                                tooltip: 'Collapse',
                                onPressed: () => setState(
                                  () => _sidebarExpanded = false,
                                ),
                                icon: Icon(LucideIcons.panelLeftClose, color: p.muted),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (!_sidebarExpanded)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: IconButton(
                            visualDensity: VisualDensity.compact,
                            iconSize: 16,
                            tooltip: 'Expand',
                            onPressed: () => setState(() => _sidebarExpanded = true),
                            icon: Icon(LucideIcons.panelLeftOpen, color: p.muted),
                          ),
                        ),
                      Expanded(
                        child: ListView.builder(
                          padding: const EdgeInsets.symmetric(horizontal: 11),
                          itemCount: _navItems.length,
                          itemBuilder: (_, i) {
                            final item = _navItems[i];
                            final selected = i == idx;
                            final accent = _navAccent(i, p);
                            final dotColor = i == 0 && st.pendingRequest != null
                                ? p.amber
                                : i == 2 && st.webShare.running
                                    ? p.emerald
                                    : i == 3 && st.activeTransfers.isNotEmpty
                                        ? p.cyan
                                        : null;

                            return Padding(
                              padding: const EdgeInsets.only(bottom: 5),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(13),
                                onTap: () => _selectBranch(i),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 200),
                                  curve: Curves.easeOutCubic,
                                  height: 44,
                                  padding: EdgeInsets.symmetric(
                                    horizontal: _sidebarExpanded ? 12 : 0,
                                  ),
                                  decoration: BoxDecoration(
                                    gradient: selected
                                        ? LinearGradient(
                                            colors: [
                                              accent.withValues(alpha: p.isDark ? 0.24 : 0.16),
                                              accent.withValues(alpha: p.isDark ? 0.08 : 0.05),
                                            ],
                                          )
                                        : null,
                                    borderRadius: BorderRadius.circular(13),
                                    border: Border.all(
                                      color: selected
                                          ? accent.withValues(alpha: 0.4)
                                          : Colors.transparent,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisAlignment: _sidebarExpanded
                                        ? MainAxisAlignment.start
                                        : MainAxisAlignment.center,
                                    children: [
                                      Stack(
                                        clipBehavior: Clip.none,
                                        children: [
                                          Icon(
                                            item.icon,
                                            size: 19,
                                            color: selected ? accent : p.muted,
                                          ),
                                          if (dotColor != null && !_sidebarExpanded)
                                            Positioned(
                                              right: -3,
                                              top: -3,
                                              child: _LivePulseDot(color: dotColor),
                                            ),
                                        ],
                                      ),
                                      if (_sidebarExpanded) ...[
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Text(
                                            item.label,
                                            style: TextStyle(
                                              fontSize: 13.5,
                                              fontWeight: selected
                                                  ? FontWeight.w700
                                                  : FontWeight.w500,
                                              color: selected ? p.text : p.muted,
                                            ),
                                          ),
                                        ),
                                        if (dotColor != null)
                                          _LivePulseDot(color: dotColor),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      // Bottom desktop LAN IP & theme toggle
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: _sidebarExpanded ? 10 : 0,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: p.surfaceAlt.withValues(alpha: 0.65),
                            borderRadius: BorderRadius.circular(13),
                            border: Border.all(color: p.border.withValues(alpha: 0.7)),
                          ),
                          child: Row(
                            mainAxisAlignment: _sidebarExpanded
                                ? MainAxisAlignment.spaceBetween
                                : MainAxisAlignment.center,
                            children: [
                              if (_sidebarExpanded)
                                Expanded(
                                  child: Row(
                                    children: [
                                      Container(
                                        width: 7,
                                        height: 7,
                                        decoration: BoxDecoration(
                                          color: st.hasLanConnection ? p.emerald : p.amber,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                      const SizedBox(width: 7),
                                      Expanded(
                                        child: Text(
                                          st.hasLanConnection ? st.primaryIp : 'Offline',
                                          style: AppTheme.mono(size: 11.5, color: p.muted),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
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
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(child: bodyContent),
            ],
          ),
        ),
      );
    }

    // ---------------- Mobile Floating Frosted Glass Pill Dock Shell ----------------
    final mobileTabIndex = idx < 4 ? idx : 0;
    final bottomSafe = MediaQuery.of(context).padding.bottom;

    return Scaffold(
      extendBody: true,
      body: PrismBackdrop(
        child: Stack(
          children: [
            SafeArea(
              bottom: false,
              child: Column(
                children: [
                  // Sleek minimal mobile top header
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 10, 12, 6),
                    child: Row(
                      children: [
                        const BrandLogoMark(size: 28),
                        const SizedBox(width: 10),
                        Text(
                          _navItems[mobileTabIndex].label,
                          style: const TextStyle(
                            fontSize: 21,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.5,
                          ),
                        ),
                        const Spacer(),
                        if (st.hotspot?.active == true)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: StatusDotPill(label: 'Hotspot', color: p.amber),
                          ),
                        Material(
                          color: p.surfaceAlt.withValues(alpha: p.isDark ? 0.65 : 0.85),
                          borderRadius: BorderRadius.circular(13),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(13),
                            onTap: () {
                              HapticFeedback.selectionClick();
                              context.push('/settings-page');
                            },
                            child: Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(13),
                                border: Border.all(
                                  color: p.isDark
                                      ? Colors.white.withValues(alpha: 0.08)
                                      : p.border,
                                ),
                              ),
                              child: Icon(LucideIcons.settings, size: 19, color: p.text),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(child: bodyContent),
                ],
              ),
            ),

            // Floating Two-Way Connected Room pill (visible above dock across any tab!)
            if (st.appSessions.isNotEmpty)
              Positioned(
                left: 16,
                right: 16,
                bottom: bottomSafe + 86,
                child: LiveSessionBanner(sessions: st.appSessions),
              ),

            // Signature Floating Frosted Glass Pill Dock
            Positioned(
              left: 16,
              right: 16,
              bottom: bottomSafe + 12,
              child: _FloatingGlassPillDock(
                selectedIndex: mobileTabIndex,
                onSelected: _selectBranch,
                pendingIncoming: st.pendingRequest != null,
                webShareRunning: st.webShare.running,
                hasActiveTransfer: st.activeTransfers.isNotEmpty,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FloatingGlassPillDock extends StatelessWidget {
  const _FloatingGlassPillDock({
    required this.selectedIndex,
    required this.onSelected,
    required this.pendingIncoming,
    required this.webShareRunning,
    required this.hasActiveTransfer,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final bool pendingIncoming;
  final bool webShareRunning;
  final bool hasActiveTransfer;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: p.isDark ? 0.55 : 0.14),
            blurRadius: 28,
            spreadRadius: -4,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(28),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: Container(
            height: 66,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            decoration: BoxDecoration(
              color: p.isDark
                  ? const Color(0xCC11192D)
                  : const Color(0xE6FFFFFF),
              borderRadius: BorderRadius.circular(28),
              border: Border.all(
                color: p.isDark
                    ? Colors.white.withValues(alpha: 0.13)
                    : p.border.withValues(alpha: 0.95),
                width: 1.1,
              ),
            ),
            child: Row(
              children: List.generate(4, (i) {
                final item = _navItems[i];
                final selected = i == selectedIndex;
                final accent = i == 0
                    ? p.emerald
                    : i == 1
                        ? p.primary
                        : i == 2
                            ? p.cyan
                            : p.violet;
                final dotColor = i == 0 && pendingIncoming
                    ? p.amber
                    : i == 2 && webShareRunning
                        ? p.emerald
                        : i == 3 && hasActiveTransfer
                            ? p.cyan
                            : null;

                return Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onSelected(i),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 240),
                      curve: Curves.easeOutCubic,
                      margin: const EdgeInsets.symmetric(horizontal: 2),
                      decoration: BoxDecoration(
                        gradient: selected
                            ? LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  accent.withValues(alpha: p.isDark ? 0.30 : 0.18),
                                  accent.withValues(alpha: p.isDark ? 0.12 : 0.08),
                                ],
                              )
                            : null,
                        borderRadius: BorderRadius.circular(22),
                        border: Border.all(
                          color: selected
                              ? accent.withValues(alpha: 0.45)
                              : Colors.transparent,
                        ),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Stack(
                            clipBehavior: Clip.none,
                            children: [
                              AnimatedScale(
                                scale: selected ? 1.08 : 0.96,
                                duration: const Duration(milliseconds: 220),
                                curve: Curves.easeOutBack,
                                child: Icon(
                                  item.icon,
                                  size: 20,
                                  color: selected ? accent : p.muted,
                                ),
                              ),
                              if (dotColor != null)
                                Positioned(
                                  right: -5,
                                  top: -3,
                                  child: _LivePulseDot(color: dotColor),
                                ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            item.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                              color: selected ? (p.isDark ? Colors.white : accent) : p.muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }),
            ),
          ),
        ),
      ),
    );
  }
}

class _LivePulseDot extends StatelessWidget {
  const _LivePulseDot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(color: color.withValues(alpha: 0.75), blurRadius: 6),
        ],
      ),
    );
  }
}

class _OfflineHotspotBanner extends StatelessWidget {
  const _OfflineHotspotBanner({required this.onStartHotspot});

  final VoidCallback onStartHotspot;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: SurfaceCard(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        radius: 14,
        borderColor: p.amber.withValues(alpha: 0.45),
        tintColor: p.amber,
        child: Row(
          children: [
            Icon(LucideIcons.wifiOff, size: 17, color: p.amber),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'No Wi-Fi LAN detected — start an offline Direct Hotspot?',
                style: TextStyle(fontSize: 12.5, color: p.text, fontWeight: FontWeight.w500),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: onStartHotspot,
              style: FilledButton.styleFrom(
                backgroundColor: p.amber,
                foregroundColor: Colors.black,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              ),
              child: const Text('Start', style: TextStyle(fontWeight: FontWeight.w700)),
            ),
          ],
        ),
      ),
    );
  }
}
