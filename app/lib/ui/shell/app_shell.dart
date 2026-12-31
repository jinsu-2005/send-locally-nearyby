import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/config/brand_config.dart';
import '../../core/models/engine_models.dart';
import '../../core/state/engine_controller.dart';
import '../../core/theme/app_theme.dart';
import '../features/history/history_screen.dart';
import '../features/home/home_screen.dart';
import '../features/session/live_session_sheet.dart';
import '../features/settings/settings_screen.dart';
import '../features/web_share/web_share_screen.dart';
import '../shared/common_widgets.dart';
import '../shared/connect_hub_sheet.dart';
import '../shared/hotspot_sheet.dart';

final activeTabIndexProvider = StateProvider<int>((ref) => 0);

GoRouter createAppRouter() {
  return GoRouter(
    initialLocation: '/home',
    routes: [
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) {
          return AppShell(navigationShell: navigationShell);
        },
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/home',
                builder: (_, _) => const HomeScreen(),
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
  const _NavSpec(this.label, this.shortLabel, this.icon, this.accentKind);
  final String label;
  final String shortLabel;
  final IconData icon;
  final String accentKind;
}

const _navItems = [
  _NavSpec('Home', 'Home', LucideIcons.house, 'emerald'),
  _NavSpec('Web Share', 'Web', LucideIcons.globe, 'cyan'),
  _NavSpec('History', 'History', LucideIcons.clock, 'violet'),
  _NavSpec('Settings', 'Settings', LucideIcons.settings, 'primary'),
];

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key, required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  bool _sidebarExpanded = true;
  OverlayEntry? _incomingOverlayEntry;
  String? _renderedIncomingSessionId;
  OverlayEntry? _toastOverlayEntry;
  Timer? _toastTimer;

  @override
  void dispose() {
    _toastTimer?.cancel();
    _removeToastOverlay();
    _removeIncomingOverlay();
    super.dispose();
  }

  void _removeIncomingOverlay() {
    _incomingOverlayEntry?.remove();
    _incomingOverlayEntry = null;
    _renderedIncomingSessionId = null;
  }

  void _syncIncomingOverlay(IncomingSessionRequestModel? request) {
    if (!mounted) return;
    if (request == null) {
      _removeIncomingOverlay();
      return;
    }
    if (_renderedIncomingSessionId == request.sessionId &&
        _incomingOverlayEntry != null) {
      return;
    }
    _removeIncomingOverlay();
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    _renderedIncomingSessionId = request.sessionId;
    _incomingOverlayEntry = OverlayEntry(
      builder: (overlayCtx) => _GlobalIncomingRequestOverlay(
        request: request,
        onAccept: () {
          _removeIncomingOverlay();
          ref
              .read(engineControllerProvider.notifier)
              .respondToIncoming(request.sessionId, true);
        },
        onDecline: () {
          _removeIncomingOverlay();
          ref
              .read(engineControllerProvider.notifier)
              .respondToIncoming(request.sessionId, false);
        },
      ),
    );
    overlay.insert(_incomingOverlayEntry!);
  }

  void _removeToastOverlay() {
    _toastOverlayEntry?.remove();
    _toastOverlayEntry = null;
  }

  void _showTopToast(String message, String kind) {
    if (!mounted) return;
    _toastTimer?.cancel();
    _removeToastOverlay();
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    _toastOverlayEntry = OverlayEntry(
      builder: (_) => _TopNotificationPill(
        message: message,
        kind: kind,
        onDismiss: () {
          _toastTimer?.cancel();
          _removeToastOverlay();
        },
      ),
    );
    overlay.insert(_toastOverlayEntry!);
    _toastTimer = Timer(const Duration(milliseconds: 2800), () {
      _removeToastOverlay();
    });
  }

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

  void _openConnectHub({int initialTab = 0}) {
    HapticFeedback.mediumImpact();
    openConnectHubSheet(
      context,
      initialTab: initialTab,
      onConnectPeer: (ip, port, fp) async {
        final st = ref.read(engineControllerProvider);
        final staged = List<String>.from(st.stagedPaths);
        final sess = await ref.read(engineControllerProvider.notifier).connectToPeer(
              ip: ip,
              port: port,
              pinnedFingerprint: fp,
              initialPaths: staged,
            );
        if (sess != null && staged.isNotEmpty) {
          ref.read(engineControllerProvider.notifier).clearStagedPaths();
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final st = ref.watch(engineControllerProvider);
    final idx = widget.navigationShell.currentIndex;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ref.read(activeTabIndexProvider) != idx) {
        ref.read(activeTabIndexProvider.notifier).state = idx;
      }
    });

    // Automatically open Full-Screen Share Room on BOTH devices upon connection!
    ref.listen<String?>(
      engineControllerProvider.select((s) => s.autoOpenSessionId),
      (prev, next) {
        if (next != null && next.isNotEmpty) {
          ref.read(engineControllerProvider.notifier).consumeAutoOpenSession();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              openLiveSessionRoom(context, next);
            }
          });
        }
      },
    );

    // Mount Incoming Connection Popup in Flutter's ROOT Overlay so it is ALWAYS above QR modals & rooms!
    ref.listen<IncomingSessionRequestModel?>(
      engineControllerProvider.select((s) => s.pendingRequest),
      (prev, next) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _syncIncomingOverlay(next);
        });
      },
    );

    // Keep root overlay synced if request was already pending on rebuild/theme change
    if (st.pendingRequest?.sessionId != _renderedIncomingSessionId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncIncomingOverlay(ref.read(engineControllerProvider).pendingRequest);
      });
    }

    // Show sleek Top Floating Pill notifications (never collides with bottom mobile dock!)
    ref.listen<String?>(
      engineControllerProvider.select((s) => s.toastMessage),
      (prev, next) {
        if (next != null && next.isNotEmpty) {
          final kind = ref.read(engineControllerProvider).toastKind;
          ref.read(engineControllerProvider.notifier).clearToast();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _showTopToast(next, kind);
          });
        }
      },
    );

    final screenSize = MediaQuery.of(context).size;
    // Only use Desktop sidebar when BOTH width AND height can comfortably fit it
    // (prevents mobile/short windows from ever collapsing into a clipped sidebar!).
    final isDesktopLayout = screenSize.width >= 760 && screenSize.height >= 520;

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
                          onPressed: () =>
                              ref.read(engineControllerProvider.notifier).bootstrap(),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            : widget.navigationShell;

    // ---------------- Desktop Left Glass Sidebar Shell ----------------
    if (isDesktopLayout) {
      return Scaffold(
        body: PrismBackdrop(
          child: Stack(
            children: [
              Row(
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    width: _sidebarExpanded ? 248 : 76,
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
                                    onPressed: () =>
                                        setState(() => _sidebarExpanded = false),
                                    icon: Icon(LucideIcons.panelLeftClose, color: p.muted),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          if (!_sidebarExpanded)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: IconButton(
                                visualDensity: VisualDensity.compact,
                                iconSize: 16,
                                tooltip: 'Expand',
                                onPressed: () =>
                                    setState(() => _sidebarExpanded = true),
                                icon: Icon(LucideIcons.panelLeftOpen, color: p.muted),
                              ),
                            ),

                          // Prominent Connect-First CTA Button at Top of Sidebar
                          Padding(
                            padding: EdgeInsets.fromLTRB(
                              _sidebarExpanded ? 12 : 12,
                              2,
                              _sidebarExpanded ? 12 : 12,
                              12,
                            ),
                            child: _sidebarExpanded
                                ? PrismGradientButton(
                                    label: 'Quick Connect',
                                    icon: LucideIcons.link2,
                                    onPressed: () => _openConnectHub(initialTab: 0),
                                  )
                                : Tooltip(
                                    message: 'Quick Connect',
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(14),
                                      onTap: () => _openConnectHub(initialTab: 0),
                                      child: Container(
                                        width: 48,
                                        height: 44,
                                        decoration: BoxDecoration(
                                          gradient: p.prismGradient,
                                          borderRadius: BorderRadius.circular(14),
                                        ),
                                        child: const Icon(
                                          LucideIcons.link2,
                                          color: Colors.white,
                                          size: 19,
                                        ),
                                      ),
                                    ),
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
                                final dotColor = i == 0 && st.appSessions.isNotEmpty
                                    ? p.emerald
                                    : i == 1 && st.webShare.running
                                        ? p.emerald
                                        : i == 2 && st.activeTransfers.isNotEmpty
                                            ? p.cyan
                                            : null;

                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 5),
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(13),
                                    onTap: () => _selectBranch(i),
                                    child: AnimatedContainer(
                                      duration: const Duration(milliseconds: 180),
                                      curve: Curves.easeOutCubic,
                                      height: 44,
                                      padding: EdgeInsets.symmetric(
                                        horizontal: _sidebarExpanded ? 12 : 0,
                                      ),
                                      decoration: BoxDecoration(
                                        gradient: selected
                                            ? LinearGradient(
                                                colors: [
                                                  accent.withValues(
                                                      alpha: p.isDark ? 0.24 : 0.16),
                                                  accent.withValues(
                                                      alpha: p.isDark ? 0.08 : 0.05),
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
                                                  child: _LiveDot(color: dotColor),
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
                                              _LiveDot(color: dotColor),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),

                          // Compact Status + Theme Footer (no duplicate IP box!)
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
                                border: Border.all(
                                  color: st.hotspot?.active == true
                                      ? p.amber.withValues(alpha: 0.5)
                                      : p.border.withValues(alpha: 0.7),
                                ),
                              ),
                              child: Row(
                                mainAxisAlignment: _sidebarExpanded
                                    ? MainAxisAlignment.spaceBetween
                                    : MainAxisAlignment.center,
                                children: [
                                  if (_sidebarExpanded)
                                    Expanded(
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(8),
                                        onTap: (st.hotspot?.active == true || !st.hasLanConnection)
                                            ? () => openHotspotQuickSheet(context)
                                            : null,
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(vertical: 2),
                                          child: Row(
                                            children: [
                                              Container(
                                                width: 7,
                                                height: 7,
                                                decoration: BoxDecoration(
                                                  color: st.hotspot?.active == true
                                                      ? p.amber
                                                      : st.hasLanConnection
                                                          ? p.emerald
                                                          : p.amber,
                                                  shape: BoxShape.circle,
                                                ),
                                              ),
                                              const SizedBox(width: 7),
                                              Expanded(
                                                child: Text(
                                                  st.hotspot?.active == true
                                                      ? 'Hotspot · View QR'
                                                      : st.hasLanConnection
                                                          ? 'Ready'
                                                          : 'Offline',
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w600,
                                                    color: st.hotspot?.active == true
                                                        ? p.amber
                                                        : p.muted,
                                                  ),
                                                  overflow: TextOverflow.ellipsis,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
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
            ],
          ),
        ),
      );
    }

    // ---------------- Mobile Zero-Blur Floating Prism Dock Shell ----------------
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
                  // Minimal Mobile Header
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 10, 12, 6),
                    child: Row(
                      children: [
                        const BrandLogoMark(size: 28),
                        const SizedBox(width: 10),
                        Text(
                          _navItems[idx.clamp(0, _navItems.length - 1)].label,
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
                            child: InkWell(
                              borderRadius: BorderRadius.circular(999),
                              onTap: () {
                                HapticFeedback.selectionClick();
                                openHotspotQuickSheet(context);
                              },
                              child: StatusDotPill(label: 'Hotspot', color: p.amber),
                            ),
                          ),
                        Material(
                          color: p.surfaceAlt.withValues(alpha: p.isDark ? 0.65 : 0.85),
                          borderRadius: BorderRadius.circular(13),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(13),
                            onTap: () {
                              HapticFeedback.selectionClick();
                              final next = st.themeMode == ThemeMode.dark
                                  ? ThemeMode.light
                                  : ThemeMode.dark;
                              ref
                                  .read(engineControllerProvider.notifier)
                                  .setThemeMode(next);
                            },
                            child: Container(
                              width: 38,
                              height: 38,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(13),
                                border: Border.all(
                                  color: p.isDark
                                      ? Colors.white.withValues(alpha: 0.08)
                                      : p.border,
                                ),
                              ),
                              child: Icon(
                                st.themeMode == ThemeMode.dark
                                    ? LucideIcons.sun
                                    : LucideIcons.moon,
                                size: 18,
                                color: p.text,
                              ),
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

            // Floating Connected Room pill (visible above dock across any tab!)
            if (st.appSessions.isNotEmpty)
              Positioned(
                left: 14,
                right: 14,
                bottom: bottomSafe + 90,
                child: LiveSessionBanner(sessions: st.appSessions),
              ),

            // Symmetrical 2-1-2 Zero-Blur Floating Prism Dock with Elevated Center Connect Button
            Positioned(
              left: 14,
              right: 14,
              bottom: bottomSafe + 12,
              child: _ConnectFirstFloatingDock(
                selectedIndex: idx,
                onSelected: _selectBranch,
                onTapConnect: () => _openConnectHub(initialTab: 0),
                hasActiveSession: st.appSessions.isNotEmpty,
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

/// Zero-BackdropFilter Frosted Prism Glass Floating Dock (0% blur overhead, 120 FPS smooth!)
/// Layout: `Home` · `Web` · **[Glowing Center `Connect` Orb]** · `History` · `Settings`
class _ConnectFirstFloatingDock extends StatelessWidget {
  const _ConnectFirstFloatingDock({
    required this.selectedIndex,
    required this.onSelected,
    required this.onTapConnect,
    required this.hasActiveSession,
    required this.webShareRunning,
    required this.hasActiveTransfer,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final VoidCallback onTapConnect;
  final bool hasActiveSession;
  final bool webShareRunning;
  final bool hasActiveTransfer;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;

    return Stack(
      clipBehavior: Clip.none,
      alignment: Alignment.center,
      children: [
        Container(
          height: 66,
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
          decoration: BoxDecoration(
            color: p.isDark
                ? const Color(0xF011192D)
                : const Color(0xF5FFFFFF),
            borderRadius: BorderRadius.circular(28),
            border: Border.all(
              color: p.isDark
                  ? Colors.white.withValues(alpha: 0.12)
                  : p.border,
              width: 1.1,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: p.isDark ? 0.50 : 0.12),
                blurRadius: 24,
                spreadRadius: -4,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Row(
            children: [
              _dockTab(p, 0, dotColor: hasActiveSession ? p.emerald : null),
              _dockTab(p, 1, dotColor: webShareRunning ? p.emerald : null),
              // Center spacer for the elevated glowing Connect button
              const SizedBox(width: 68),
              _dockTab(p, 2, dotColor: hasActiveTransfer ? p.cyan : null),
              _dockTab(p, 3),
            ],
          ),
        ),

        // Center Elevated Hero `Connect` Button
        Positioned(
          top: -12,
          child: GestureDetector(
            onTap: onTapConnect,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    gradient: p.heroAccentGradient,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: p.isDark ? p.bg : Colors.white,
                      width: 3,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: p.primary.withValues(alpha: 0.48),
                        blurRadius: 18,
                        offset: const Offset(0, 5),
                      ),
                    ],
                  ),
                  child: const Icon(
                    LucideIcons.scanLine,
                    color: Colors.white,
                    size: 23,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  'Connect',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    color: p.cyan,
                    letterSpacing: -0.1,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _dockTab(AppPalette p, int i, {Color? dotColor}) {
    final item = _navItems[i];
    final selected = i == selectedIndex;
    final accent = i == 0
        ? p.emerald
        : i == 1
            ? p.cyan
            : i == 2
                ? p.violet
                : p.primary;

    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onSelected(i),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          margin: const EdgeInsets.symmetric(horizontal: 2),
          decoration: BoxDecoration(
            color: selected
                ? accent.withValues(alpha: p.isDark ? 0.20 : 0.12)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  Icon(
                    item.icon,
                    size: 20,
                    color: selected ? accent : p.muted,
                  ),
                  if (dotColor != null)
                    Positioned(
                      right: -5,
                      top: -3,
                      child: _LiveDot(color: dotColor),
                    ),
                ],
              ),
              const SizedBox(height: 3),
              Text(
                item.shortLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? (p.isDark ? Colors.white : accent) : p.muted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Sleek Top Floating Pill Notification mounted in the root Overlay (zero collision with bottom dock).
class _TopNotificationPill extends StatelessWidget {
  const _TopNotificationPill({
    required this.message,
    required this.kind,
    required this.onDismiss,
  });

  final String message;
  final String kind;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final (Color accent, IconData icon) = switch (kind) {
      'success' => (p.emerald, LucideIcons.circleCheck),
      'error' => (p.danger, LucideIcons.circleAlert),
      _ => (p.cyan, LucideIcons.info),
    };

    return Positioned(
      top: 0,
      left: 16,
      right: 16,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Center(
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0.0, end: 1.0),
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              builder: (context, t, child) => Opacity(
                opacity: t,
                child: Transform.translate(
                  offset: Offset(0, -14 * (1 - t)),
                  child: child,
                ),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: onDismiss,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: p.isDark
                            ? const Color(0xF2121A2E)
                            : const Color(0xFAFFFFFF),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: accent.withValues(alpha: p.isDark ? 0.55 : 0.45),
                          width: 1.1,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: p.isDark ? 0.45 : 0.14),
                            blurRadius: 20,
                            offset: const Offset(0, 6),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(icon, size: 17, color: accent),
                          const SizedBox(width: 9),
                          Flexible(
                            child: Text(
                              message,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: p.text,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Unmistakable Global Incoming Connection Request Overlay mounted in the ROOT Overlay
/// so it ALWAYS appears above QR modals, bottom sheets, and share rooms!
class _GlobalIncomingRequestOverlay extends StatelessWidget {
  const _GlobalIncomingRequestOverlay({
    required this.request,
    required this.onAccept,
    required this.onDecline,
  });

  final IncomingSessionRequestModel request;
  final VoidCallback onAccept;
  final VoidCallback onDecline;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;

    return Positioned.fill(
      child: Material(
        color: Colors.black.withValues(alpha: 0.56),
        child: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0.94, end: 1.0),
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                builder: (context, scale, child) => Transform.scale(
                  scale: scale,
                  child: child,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: SurfaceCard(
                    radius: 24,
                    padding: const EdgeInsets.all(20),
                    borderColor: p.emerald.withValues(alpha: 0.55),
                    glowColor: p.emerald,
                    tintColor: p.emerald,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            TintedIconBadge(
                              icon: osIcon(request.peerOs),
                              color: p.emerald,
                              size: 46,
                              iconSize: 22,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  StatusDotPill(
                                    label: 'Incoming Connection',
                                    color: p.emerald,
                                  ),
                                  const SizedBox(height: 5),
                                  Text(
                                    request.peerAlias,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          decoration: BoxDecoration(
                            color: p.surfaceAlt.withValues(alpha: 0.8),
                            borderRadius: BorderRadius.circular(13),
                            border: Border.all(color: p.border),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    '${osLabel(request.peerOs)} · ${request.peerIp}',
                                    style: AppTheme.mono(size: 12, color: p.muted),
                                  ),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: p.cyan.withValues(alpha: 0.16),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Text(
                                      'Code ${request.verificationCode}',
                                      style: AppTheme.mono(
                                        size: 12,
                                        weight: FontWeight.w800,
                                        color: p.cyan,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              if (request.itemCount > 0) ...[
                                const SizedBox(height: 6),
                                Text(
                                  '${request.itemCount} item${request.itemCount == 1 ? '' : 's'} · ${formatBytes(request.totalBytes)}',
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                if (request.previewNames.isNotEmpty)
                                  Text(
                                    request.previewNames.join(', '),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 12, color: p.muted),
                                  ),
                              ] else ...[
                                const SizedBox(height: 6),
                                Text(
                                  'Wants to connect and share files with this device.',
                                  style: TextStyle(fontSize: 12.5, color: p.muted),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(vertical: 13),
                                  side: BorderSide(color: p.danger.withValues(alpha: 0.5)),
                                ),
                                onPressed: onDecline,
                                icon: Icon(LucideIcons.x, size: 17, color: p.danger),
                                label: Text(
                                  'Decline',
                                  style: TextStyle(
                                    color: p.danger,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: PrismGradientButton(
                                label: 'Accept',
                                icon: LucideIcons.check,
                                colors: [p.emerald, p.cyan],
                                onPressed: onAccept,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LiveDot extends StatelessWidget {
  const _LiveDot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
      ),
    );
  }
}
