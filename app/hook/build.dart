import 'dart:io';

import 'package:flutter_rust_bridge_hooks/flutter_rust_bridge_hooks.dart';

Map<String, String> _extraCargoEnv() {
  final env = <String, String>{};
  if (Platform.isWindows && (Platform.environment['LIB'] ?? '').isEmpty) {
    final home = Platform.environment['USERPROFILE'];
    if (home != null) {
      final xwin = Directory('$home\\.xwin');
      if (xwin.existsSync()) {
        env['LIB'] = [
          '$home\\.xwin\\crt\\lib\\x86_64',
          '$home\\.xwin\\sdk\\lib\\um\\x86_64',
          '$home\\.xwin\\sdk\\lib\\ucrt\\x86_64',
        ].join(';');
      }
    }
  }
  return env;
}

/// Work around `native_toolchain_rust` splitting Cargo `.d` depfile paths on
/// unescaped whitespace when the project directory contains spaces (e.g.
/// `D:\Wireless\ File\ Sharing\...` -> `["D:\Wireless\", "File\", "Sharing\..."]`).
void _repairSpaceSplitDependencies(BuildOutputBuilder output) {
  final raw = output.json['dependencies'];
  if (raw is! List) return;

  final repaired = <String>[];
  final seen = <String>{};
  final buffer = StringBuffer();

  for (final item in raw) {
    final s = item.toString();
    if (s.endsWith(r'\') && !s.endsWith(r'\\')) {
      buffer.write(s.substring(0, s.length - 1));
      buffer.write(' ');
      continue;
    }

    final candidate = buffer.isEmpty ? s : '${buffer.toString()}$s';
    buffer.clear();

    if (seen.add(candidate) && File(candidate).existsSync()) {
      repaired.add(candidate);
    }
  }

  output.json['dependencies'] = repaired;

  // Explicitly track all workspace Rust & embedded Web Share source files via typed Uri API
  // so Flutter hooks_runner ALWAYS rebuilds when any Rust or Web Share file changes.
  for (final rootPath in const ['../rust/crates', '../web_share']) {
    final dir = Directory(rootPath);
    if (!dir.existsSync()) continue;
    for (final entity in dir.listSync(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final p = entity.path;
      if (p.endsWith('.rs') ||
          p.endsWith('Cargo.toml') ||
          p.endsWith('.html') ||
          p.endsWith('.css') ||
          p.endsWith('.js')) {
        output.dependencies.add(entity.uri);
      }
    }
  }
}

void main(List<String> args) async {
  await build(args, (input, output) async {
    await FlutterRustBridgeNativeAssetsBuilder(
      assetName: 'core/rust_bridge/frb_generated.io.dart',
      cratePath: '../rust/crates/ffi-bridge',
      extraCargoEnvironmentVariables: _extraCargoEnv(),
    ).run(
      input: input,
      output: output,
    );
    _repairSpaceSplitDependencies(output);
  });
}
