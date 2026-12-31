import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localshare/core/models/engine_models.dart';
import 'package:localshare/core/rust_bridge/api.dart' as rust;
import 'package:localshare/core/rust_bridge/frb_generated.dart';

ExternalLibrary? _findTestNativeLibrary() {
  final fileName = Platform.isWindows
      ? 'localshare_core.dll'
      : Platform.isMacOS
          ? 'liblocalshare_core.dylib'
          : 'liblocalshare_core.so';
  final directCandidates = <String>[
    if (Platform.isLinux) 'build/native_assets/linux/$fileName',
    if (Platform.isMacOS) 'build/native_assets/macos/$fileName',
    if (Platform.isWindows) 'build/native_assets/windows/$fileName',
  ];
  for (final path in directCandidates) {
    if (File(path).existsSync()) {
      return ExternalLibrary.open(path);
    }
  }
  final nativeAssetsDir = Directory('build/native_assets');
  if (nativeAssetsDir.existsSync()) {
    for (final entity in nativeAssetsDir.listSync(recursive: true)) {
      if (entity is File &&
          entity.uri.pathSegments.last == fileName &&
          !entity.path.contains('android')) {
        return ExternalLibrary.open(entity.path);
      }
    }
  }
  return null;
}

void main() {
  test('formatBytes and formatSpeed produce clean tabular strings', () {
    expect(formatBytes(0), '0 B');
    expect(formatBytes(512), '512 B');
    expect(formatBytes(1024 * 1024), '1.0 MB');
    expect(formatBytes(250 * 1024 * 1024), '250 MB');
    expect(formatSpeed(100 * 1024 * 1024), '100 MB/s');
    expect(formatEta(75), '1m 15s');
  });

  test('EngineConfigModel parses defaults cleanly', () {
    final cfg = EngineConfigModel.fromJson({
      'device_id': 'dev-1',
      'alias': 'DeskPC',
      'save_dir': '/tmp/LocalShare',
      'organize_by_type': true,
      'receive_mode': 'ask',
      'app_port': 53317,
      'web_share_port': 53318,
      'web_share_mode': 'two_way',
      'tls_enabled': true,
      'require_pin': true,
      'web_share_https': false,
    });
    expect(cfg.alias, 'DeskPC');
    expect(cfg.organizeByType, true);
    expect(cfg.webShareMode, 'two_way');
  });

  test('Live Dart <-> Rust FFI initializes engine, starts Web Share, and runs diagnostics', () async {
    await RustLib.init(externalLibrary: _findTestNativeLibrary());
    final tmp = await Directory.systemTemp.createTemp('localshare_ffi_test_');
    try {
      final bootJson = await rust.initEngine(
        dataDir: '${tmp.path}${Platform.pathSeparator}data',
        defaultSaveDir: '${tmp.path}${Platform.pathSeparator}save',
        defaultAlias: 'TestDevice',
        enableDiscovery: false,
      );
      final boot = jsonDecode(bootJson) as Map<String, dynamic>;
      expect((boot['config'] as Map)['alias'], 'TestDevice');

      final wsJson = await rust.startWebShare(bindIp: '127.0.0.1', port: 0);
      final ws = WebShareStateModel.fromJson(jsonDecode(wsJson) as Map<String, dynamic>);
      expect(ws.running, isTrue);
      expect(ws.pin.length, 4);
      expect(ws.mode, 'two_way');

      final diagJson = await rust.runDiagnostics();
      final diag = DiagnosticsReportModel.fromJson(jsonDecode(diagJson) as Map<String, dynamic>);
      expect(diag.appServerReachableLocally, isTrue);

      await rust.stopWebShare();
      await rust.shutdownEngine();
    } finally {
      await tmp.delete(recursive: true);
    }
  });
}
