import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import 'core/config/brand_config.dart';
import 'core/state/engine_controller.dart';
import 'core/theme/app_theme.dart';
import 'platform/platform_bridge.dart';
import 'ui/shell/app_shell.dart';

bool? _lastLockedToPortrait;

/// Lock phones (`shortestSide < 600` logical dp) to portrait-only while allowing
/// tablets (`shortestSide >= 600` logical dp) all orientations.
Future<void> _applyMobileOrientationLock() async {
  if (!(Platform.isAndroid || Platform.isIOS)) return;
  final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
  if (view == null || view.devicePixelRatio <= 0 || view.physicalSize.isEmpty) {
    return;
  }
  final shortestSide = (view.physicalSize / view.devicePixelRatio).shortestSide;
  final isPhone = shortestSide < 600;
  if (_lastLockedToPortrait == isPhone) return;
  _lastLockedToPortrait = isPhone;
  if (isPhone) {
    await SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
    ]);
  } else {
    await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Lock mobile phones to portrait-only while keeping tablets free to rotate.
  await _applyMobileOrientationLock();

  // Edge-to-edge transparent system bars on Android so our floating glass dock shines cleanly.
  if (Platform.isAndroid) {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarDividerColor: Colors.transparent,
      ),
    );
  }

  // Mount Flutter immediately — NEVER block before runApp() with windowManager.waitUntilReadyToShow()
  // (blocking pre-runApp caused the Windows startup black-screen race!).
  runApp(const ProviderScope(child: LocalShareApp()));
}

class LocalShareApp extends ConsumerStatefulWidget {
  const LocalShareApp({super.key});

  @override
  ConsumerState<LocalShareApp> createState() => _LocalShareAppState();
}

class _LocalShareAppState extends ConsumerState<LocalShareApp>
    with WindowListener, TrayListener, WidgetsBindingObserver {
  late final GoRouter _router;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _router = createAppRouter();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_initPostFrame());
    });
  }

  Future<void> _initPostFrame() async {
    if (PlatformBridge.isMobile) {
      unawaited(_applyMobileOrientationLock());
    }
    if (PlatformBridge.isDesktop) {
      await PlatformBridge.instance.initDesktopShell(
        onShowWindow: _restoreWindow,
        onQuit: _quitApp,
      );
      windowManager.addListener(this);
      trayManager.addListener(this);
      if (PlatformBridge.instance.isTrayAvailable) {
        try {
          await windowManager.setPreventClose(true);
        } catch (_) {}
      }
    }
    await ref.read(engineControllerProvider.notifier).bootstrap();
  }

  Future<void> _restoreWindow() async {
    ref.read(engineControllerProvider.notifier).setWindowVisible(true);
    try {
      await windowManager.show();
      if (await windowManager.isMinimized()) {
        await windowManager.restore();
      }
      await windowManager.focus();
    } catch (_) {}
  }

  Future<void> _quitApp() async {
    await PlatformBridge.instance.stopLocalHotspot();
    try {
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
    } catch (_) {}
    exit(0);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (PlatformBridge.isDesktop) {
      windowManager.removeListener(this);
      trayManager.removeListener(this);
    }
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    if (PlatformBridge.isMobile) {
      unawaited(_applyMobileOrientationLock());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final visible = state == AppLifecycleState.resumed;
    ref.read(engineControllerProvider.notifier).setWindowVisible(visible);
    if (visible && PlatformBridge.isMobile) {
      unawaited(ref.read(engineControllerProvider.notifier).refreshStatus());
    }
  }

  @override
  void onWindowClose() async {
    if (PlatformBridge.instance.isTrayAvailable) {
      ref.read(engineControllerProvider.notifier).setWindowVisible(false);
      await windowManager.hide();
      // Trim Windows working set when tucked into tray so background RAM drops to ~15-30 MB!
      await PlatformBridge.instance.trimWindowsMemory();
    } else {
      await _quitApp();
    }
  }

  @override
  void onWindowMinimize() {
    ref.read(engineControllerProvider.notifier).setWindowVisible(false);
    unawaited(PlatformBridge.instance.trimWindowsMemory());
  }

  @override
  void onWindowRestore() {
    ref.read(engineControllerProvider.notifier).setWindowVisible(true);
  }

  @override
  void onWindowFocus() {
    ref.read(engineControllerProvider.notifier).setWindowVisible(true);
  }

  @override
  void onTrayIconMouseDown() async {
    await _restoreWindow();
  }

  @override
  void onTrayIconRightMouseDown() async {
    try {
      await trayManager.popUpContextMenu();
    } catch (_) {}
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) async {
    if (menuItem.key == 'show') {
      await _restoreWindow();
    } else if (menuItem.key == 'quit') {
      await _quitApp();
    }
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = ref.watch(
      engineControllerProvider.select((s) => s.themeMode),
    );

    return MaterialApp.router(
      title: BrandConfig.appName,
      debugShowCheckedModeBanner: false,
      themeMode: themeMode,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      routerConfig: _router,
    );
  }
}
