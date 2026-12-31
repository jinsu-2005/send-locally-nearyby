import 'dart:convert';
import 'dart:io';

import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../platform/platform_bridge.dart';
import '../config/brand_config.dart';

class AppUpdateInfo {
  const AppUpdateInfo({
    required this.hasUpdate,
    required this.currentVersion,
    required this.latestVersion,
    required this.isMicrosoftStore,
    this.releaseNotes,
    this.releaseUrl,
    this.assetName,
    this.assetDownloadUrl,
    this.assetSizeBytes = 0,
  });

  final bool hasUpdate;
  final String currentVersion;
  final String latestVersion;
  final bool isMicrosoftStore;
  final String? releaseNotes;
  final String? releaseUrl;
  final String? assetName;
  final String? assetDownloadUrl;
  final int assetSizeBytes;
}

/// Platform-aware update checker & installer:
/// - Windows MSIX (Microsoft Store): opens Microsoft Store PDP directly
/// - Android: fetches GitHub Release matching device ABI APK, downloads with progress, triggers APK installer
/// - Windows standalone (.exe / portable): fetches GitHub Release installer & downloads/opens it
class UpdateService {
  UpdateService._();
  static final UpdateService instance = UpdateService._();

  Future<AppUpdateInfo> checkForUpdates() async {
    final isMsix = await PlatformBridge.instance.isWindowsMsixPackage();
    if (isMsix) {
      return AppUpdateInfo(
        hasUpdate: false,
        currentVersion: BrandConfig.version,
        latestVersion: BrandConfig.version,
        isMicrosoftStore: true,
        releaseUrl: BrandConfig.msStoreProductId.isNotEmpty
            ? 'ms-windows-store://pdp/?ProductId=${BrandConfig.msStoreProductId}'
            : 'https://github.com/${BrandConfig.githubRepo}/releases',
      );
    }

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      Map<String, dynamic>? release = await _fetchJsonMap(
        client,
        'https://api.github.com/repos/${BrandConfig.githubRepo}/releases/latest',
      );
      if (release == null) {
        final list = await _fetchJsonList(
          client,
          'https://api.github.com/repos/${BrandConfig.githubRepo}/releases?per_page=5',
        );
        if (list != null && list.isNotEmpty && list.first is Map<String, dynamic>) {
          release = list.first as Map<String, dynamic>;
        }
      }
      if (release == null) {
        throw Exception('Could not reach GitHub Releases. Check your internet connection.');
      }

      final rawTag = (release['tag_name'] as String?) ?? BrandConfig.version;
      final latest = _normalizeVersion(rawTag);
      final current = _normalizeVersion(BrandConfig.version);
      final hasUpdate = _compareSemver(latest, current) > 0;
      final htmlUrl = (release['html_url'] as String?) ??
          'https://github.com/${BrandConfig.githubRepo}/releases';
      final body = (release['body'] as String?)?.trim();
      final assets = (release['assets'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .toList();

      Map<String, dynamic>? bestAsset;
      if (Platform.isAndroid) {
        final abis = await PlatformBridge.instance.getAndroidDeviceAbis();
        bestAsset = _pickBestAndroidAsset(assets, abis);
      } else if (Platform.isWindows) {
        bestAsset = _pickBestWindowsAsset(assets);
      }

      return AppUpdateInfo(
        hasUpdate: hasUpdate,
        currentVersion: current,
        latestVersion: latest,
        isMicrosoftStore: false,
        releaseNotes: body,
        releaseUrl: htmlUrl,
        assetName: bestAsset?['name'] as String?,
        assetDownloadUrl: bestAsset?['browser_download_url'] as String?,
        assetSizeBytes: (bestAsset?['size'] as num?)?.toInt() ?? 0,
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<bool> openMicrosoftStore() async {
    final uri = BrandConfig.msStoreProductId.isNotEmpty
        ? Uri.parse('ms-windows-store://pdp/?ProductId=${BrandConfig.msStoreProductId}')
        : Uri.parse('https://github.com/${BrandConfig.githubRepo}/releases');
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  /// Downloads the release asset with live progress (`0.0..1.0`) and launches native installer.
  Future<String> downloadAndInstall(
    AppUpdateInfo info, {
    required void Function(double progress, int receivedBytes, int totalBytes) onProgress,
  }) async {
    if (info.isMicrosoftStore) {
      await openMicrosoftStore();
      return 'opened_store';
    }
    final url = info.assetDownloadUrl;
    final fileName = info.assetName;
    if (url == null || url.isEmpty || fileName == null || fileName.isEmpty) {
      if (info.releaseUrl != null) {
        await launchUrl(Uri.parse(info.releaseUrl!), mode: LaunchMode.externalApplication);
      }
      return 'opened_release_page';
    }

    final tmpBase = await getTemporaryDirectory();
    final updatesDir = Directory(p.join(tmpBase.path, 'updates'));
    await updatesDir.create(recursive: true);
    final outFile = File(p.join(updatesDir.path, fileName));
    if (await outFile.exists()) {
      await outFile.delete();
    }

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set(HttpHeaders.userAgentHeader, '${BrandConfig.appName}/${BrandConfig.version}');
      final res = await req.close();
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw Exception('Download failed (HTTP ${res.statusCode})');
      }
      final total = res.contentLength > 0 ? res.contentLength : info.assetSizeBytes;
      int received = 0;
      final sink = outFile.openWrite();
      try {
        await for (final chunk in res) {
          sink.add(chunk);
          received += chunk.length;
          final pct = total > 0 ? (received / total).clamp(0.0, 1.0) : 0.0;
          onProgress(pct, received, total);
        }
      } finally {
        await sink.flush();
        await sink.close();
      }
    } finally {
      client.close(force: true);
    }

    if (Platform.isAndroid) {
      return PlatformBridge.instance.installAndroidApk(outFile.path);
    }
    final res = await OpenFilex.open(outFile.path);
    return res.type == ResultType.done ? 'ok' : (res.message);
  }

  Map<String, dynamic>? _pickBestAndroidAsset(
    List<Map<String, dynamic>> assets,
    List<String> abis,
  ) {
    final apks = assets.where((a) {
      final name = ((a['name'] as String?) ?? '').toLowerCase();
      return name.endsWith('.apk');
    }).toList();
    if (apks.isEmpty) return null;

    for (final abi in abis) {
      final lowAbi = abi.toLowerCase();
      for (final a in apks) {
        if (((a['name'] as String?) ?? '').toLowerCase().contains(lowAbi)) {
          return a;
        }
      }
    }
    for (final a in apks) {
      final name = ((a['name'] as String?) ?? '').toLowerCase();
      if (name.contains('universal') || name.contains('release')) {
        return a;
      }
    }
    return apks.first;
  }

  Map<String, dynamic>? _pickBestWindowsAsset(List<Map<String, dynamic>> assets) {
    for (final a in assets) {
      final name = ((a['name'] as String?) ?? '').toLowerCase();
      if (name.endsWith('setup.exe') || name.endsWith('.exe')) {
        return a;
      }
    }
    for (final a in assets) {
      final name = ((a['name'] as String?) ?? '').toLowerCase();
      if (name.contains('windows') && name.endsWith('.zip')) {
        return a;
      }
    }
    return null;
  }

  Future<Map<String, dynamic>?> _fetchJsonMap(HttpClient client, String url) async {
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      req.headers.set(HttpHeaders.userAgentHeader, '${BrandConfig.appName}/${BrandConfig.version}');
      final res = await req.close();
      if (res.statusCode != 200) return null;
      final body = await res.transform(utf8.decoder).join();
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  Future<List<dynamic>?> _fetchJsonList(HttpClient client, String url) async {
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      req.headers.set(HttpHeaders.userAgentHeader, '${BrandConfig.appName}/${BrandConfig.version}');
      final res = await req.close();
      if (res.statusCode != 200) return null;
      final body = await res.transform(utf8.decoder).join();
      final decoded = jsonDecode(body);
      return decoded is List<dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  String _normalizeVersion(String raw) {
    var v = raw.trim();
    if (v.startsWith('v') || v.startsWith('V')) v = v.substring(1);
    final plusIdx = v.indexOf('+');
    if (plusIdx >= 0) v = v.substring(0, plusIdx);
    return v;
  }

  int _compareSemver(String a, String b) {
    final aParts = a.split('-');
    final bParts = b.split('-');
    final aNums = aParts[0].split('.').map((s) => int.tryParse(s) ?? 0).toList();
    final bNums = bParts[0].split('.').map((s) => int.tryParse(s) ?? 0).toList();
    for (int i = 0; i < 3; i++) {
      final av = i < aNums.length ? aNums[i] : 0;
      final bv = i < bNums.length ? bNums[i] : 0;
      if (av != bv) return av.compareTo(bv);
    }
    // Stable release (no pre-release suffix) is newer than rc/beta of the same x.y.z
    final aPre = aParts.length > 1 ? aParts[1] : '';
    final bPre = bParts.length > 1 ? bParts[1] : '';
    if (aPre.isEmpty && bPre.isNotEmpty) return 1;
    if (aPre.isNotEmpty && bPre.isEmpty) return -1;
    return aPre.compareTo(bPre);
  }
}
