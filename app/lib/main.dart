import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import 'core/config/brand_config.dart';
import 'core/state/engine_controller.dart';
import 'core/theme/app_theme.dart';
import 'platform/platform_bridge.dart';
import 'ui/shell/app_shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  if (PlatformBridge.isDesktop) {
    await PlatformBridge.instance.initDesktopShell(
      onShowWindow: () async {
        await windowManager.show();
        await windowManager.focus();
      },
      onQuit: () => exit(0),
    );
  }

  runApp(const ProviderScope(child: LocalShareApp()));
}

class LocalShareApp extends ConsumerStatefulWidget {
  const LocalShareApp({super.key});

  @override
  ConsumerState<LocalShareApp> createState() => _LocalShareAppState();
}

class _LocalShareAppState extends ConsumerState<LocalShareApp>
    with WindowListener, TrayListener {
  late final GoRouter _router;

  @override
  void initState() {
    super.initState();
    _router = createAppRouter();
    if (PlatformBridge.isDesktop) {
      windowManager.addListener(this);
      trayManager.addListener(this);
      if (PlatformBridge.instance.isTrayAvailable) {
        windowManager.setPreventClose(true);
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(engineControllerProvider.notifier).bootstrap();
    });
  }

  @override
  void dispose() {
    if (PlatformBridge.isDesktop) {
      windowManager.removeListener(this);
      trayManager.removeListener(this);
    }
    super.dispose();
  }

  @override
  void onWindowClose() async {
    if (PlatformBridge.instance.isTrayAvailable) {
      await windowManager.hide();
    } else {
      await windowManager.destroy();
    }
  }

  @override
  void onTrayIconMouseDown() async {
    await windowManager.show();
    await windowManager.focus();
  }

  @override
  void onTrayIconRightMouseDown() async {
    await trayManager.popUpContextMenu();
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) async {
    if (menuItem.key == 'show') {
      await windowManager.show();
      await windowManager.focus();
    } else if (menuItem.key == 'quit') {
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
      exit(0);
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
