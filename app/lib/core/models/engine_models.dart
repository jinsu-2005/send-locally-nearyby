import 'dart:math' as math;

import '../config/brand_config.dart';

class EngineConfigModel {
  const EngineConfigModel({
    required this.deviceId,
    required this.alias,
    required this.saveDir,
    required this.organizeByType,
    required this.receiveMode,
    required this.appPort,
    required this.webSharePort,
    required this.webShareMode,
    required this.tlsEnabled,
    required this.requirePin,
    required this.webShareHttps,
    this.selectedBindIp,
  });

  final String deviceId;
  final String alias;
  final String saveDir;
  final bool organizeByType;
  final String receiveMode; // 'off' | 'ask' | 'auto_save'
  final int appPort;
  final int webSharePort;
  final String webShareMode; // 'two_way' | 'download_only' | 'upload_only'
  final bool tlsEnabled;
  final bool requirePin;
  final bool webShareHttps;
  final String? selectedBindIp;

  factory EngineConfigModel.fromJson(Map<String, dynamic> j) {
    return EngineConfigModel(
      deviceId: (j['device_id'] as String?) ?? '',
      alias: (j['alias'] as String?) ?? 'Device',
      saveDir: (j['save_dir'] as String?) ?? '',
      organizeByType: (j['organize_by_type'] as bool?) ?? true,
      receiveMode: (j['receive_mode'] as String?) ?? 'ask',
      appPort: (j['app_port'] as num?)?.toInt() ?? BrandConfig.defaultAppPort,
      webSharePort: (j['web_share_port'] as num?)?.toInt() ?? BrandConfig.defaultWebSharePort,
      webShareMode: (j['web_share_mode'] as String?) ?? 'two_way',
      tlsEnabled: (j['tls_enabled'] as bool?) ?? true,
      requirePin: (j['require_pin'] as bool?) ?? true,
      webShareHttps: (j['web_share_https'] as bool?) ?? false,
      selectedBindIp: j['selected_bind_ip'] as String?,
    );
  }
}

class NetworkAdapterModel {
  const NetworkAdapterModel({
    required this.name,
    required this.ip,
    required this.isVirtual,
    required this.isLoopback,
    required this.score,
  });

  final String name;
  final String ip;
  final bool isVirtual;
  final bool isLoopback;
  final int score;

  factory NetworkAdapterModel.fromJson(Map<String, dynamic> j) {
    return NetworkAdapterModel(
      name: (j['name'] as String?) ?? 'Adapter',
      ip: (j['ip'] as String?) ?? '127.0.0.1',
      isVirtual: (j['is_virtual'] as bool?) ?? false,
      isLoopback: (j['is_loopback'] as bool?) ?? false,
      score: (j['score'] as num?)?.toInt() ?? 0,
    );
  }
}

class DiscoveredPeerModel {
  const DiscoveredPeerModel({
    required this.deviceId,
    required this.alias,
    required this.os,
    required this.ip,
    required this.port,
    required this.certFingerprintSha256,
    required this.discoverySource,
  });

  final String deviceId;
  final String alias;
  final String os;
  final String ip;
  final int port;
  final String certFingerprintSha256;
  final String discoverySource;

  factory DiscoveredPeerModel.fromJson(Map<String, dynamic> j) {
    return DiscoveredPeerModel(
      deviceId: (j['device_id'] as String?) ?? '',
      alias: (j['alias'] as String?) ?? 'Device',
      os: (j['os'] as String?) ?? 'unknown',
      ip: (j['ip'] as String?) ?? '',
      port: (j['port'] as num?)?.toInt() ?? BrandConfig.defaultAppPort,
      certFingerprintSha256: (j['cert_fingerprint_sha256'] as String?) ?? '',
      discoverySource: (j['discovery_source'] as String?) ?? 'mdns',
    );
  }
}

class ActiveSessionModel {
  const ActiveSessionModel({
    required this.sessionId,
    required this.isHost,
    required this.isWebClient,
    required this.peerDeviceId,
    required this.peerAlias,
    required this.peerOs,
    required this.peerIp,
    required this.peerPort,
    required this.verificationCode,
    required this.approvalState,
    required this.offeredFilesCount,
    required this.messagesCount,
  });

  final String sessionId;
  final bool isHost;
  final bool isWebClient;
  final String peerDeviceId;
  final String peerAlias;
  final String peerOs;
  final String peerIp;
  final int peerPort;
  final String verificationCode;
  final String approvalState;
  final int offeredFilesCount;
  final int messagesCount;

  factory ActiveSessionModel.fromJson(Map<String, dynamic> j) {
    return ActiveSessionModel(
      sessionId: (j['session_id'] as String?) ?? '',
      isHost: (j['is_host'] as bool?) ?? false,
      isWebClient: (j['is_web_client'] as bool?) ?? false,
      peerDeviceId: (j['peer_device_id'] as String?) ?? '',
      peerAlias: (j['peer_alias'] as String?) ?? 'Peer',
      peerOs: (j['peer_os'] as String?) ?? 'unknown',
      peerIp: (j['peer_ip'] as String?) ?? '',
      peerPort: (j['peer_port'] as num?)?.toInt() ?? BrandConfig.defaultAppPort,
      verificationCode: (j['verification_code'] as String?) ?? '',
      approvalState: (j['approval_state'] as String?) ?? 'accepted',
      offeredFilesCount: (j['offered_files_count'] as num?)?.toInt() ?? 0,
      messagesCount: (j['messages_count'] as num?)?.toInt() ?? 0,
    );
  }
}

class IncomingSessionRequestModel {
  const IncomingSessionRequestModel({
    required this.sessionId,
    required this.peerAlias,
    required this.peerOs,
    required this.peerIp,
    required this.verificationCode,
    required this.itemCount,
    required this.totalBytes,
    required this.previewNames,
    required this.freeDiskBytes,
  });

  final String sessionId;
  final String peerAlias;
  final String peerOs;
  final String peerIp;
  final String verificationCode;
  final int itemCount;
  final int totalBytes;
  final List<String> previewNames;
  final int freeDiskBytes;

  factory IncomingSessionRequestModel.fromJson(Map<String, dynamic> j) {
    return IncomingSessionRequestModel(
      sessionId: (j['session_id'] as String?) ?? '',
      peerAlias: (j['peer_alias'] as String?) ?? 'Peer',
      peerOs: (j['peer_os'] as String?) ?? 'unknown',
      peerIp: (j['peer_ip'] as String?) ?? '',
      verificationCode: (j['verification_code'] as String?) ?? '',
      itemCount: (j['item_count'] as num?)?.toInt() ?? 0,
      totalBytes: (j['total_bytes'] as num?)?.toInt() ?? 0,
      previewNames: (j['preview_names'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      freeDiskBytes: (j['free_disk_bytes'] as num?)?.toInt() ?? 0,
    );
  }
}

class SharedFileItemModel {
  const SharedFileItemModel({
    required this.fileId,
    required this.name,
    this.relativePath,
    required this.sizeBytes,
  });

  final String fileId;
  final String name;
  final String? relativePath;
  final int sizeBytes;

  factory SharedFileItemModel.fromJson(Map<String, dynamic> j) {
    return SharedFileItemModel(
      fileId: (j['file_id'] as String?) ?? '',
      name: (j['name'] as String?) ?? '',
      relativePath: j['relative_path'] as String?,
      sizeBytes: (j['size_bytes'] as num?)?.toInt() ?? 0,
    );
  }
}

class WebShareStateModel {
  const WebShareStateModel({
    required this.running,
    required this.bindIp,
    required this.port,
    required this.url,
    required this.pin,
    required this.requirePin,
    required this.useHttps,
    required this.mode,
    required this.connectedClients,
    required this.sharedFiles,
    this.messages = const [],
  });

  final bool running;
  final String bindIp;
  final int port;
  final String url;
  final String pin;
  final bool requirePin;
  final bool useHttps;
  final String mode; // 'two_way' | 'download_only' | 'upload_only'
  final List<ActiveSessionModel> connectedClients;
  final List<SharedFileItemModel> sharedFiles;
  final List<TextMessageModel> messages;

  static const empty = WebShareStateModel(
    running: false,
    bindIp: '127.0.0.1',
    port: BrandConfig.defaultWebSharePort,
    url: 'http://127.0.0.1:${BrandConfig.defaultWebSharePort}',
    pin: '0000',
    requirePin: true,
    useHttps: false,
    mode: 'two_way',
    connectedClients: [],
    sharedFiles: [],
    messages: [],
  );

  factory WebShareStateModel.fromJson(Map<String, dynamic> j) {
    return WebShareStateModel(
      running: (j['running'] as bool?) ?? false,
      bindIp: (j['bind_ip'] as String?) ?? '127.0.0.1',
      port: (j['port'] as num?)?.toInt() ?? BrandConfig.defaultWebSharePort,
      url: (j['url'] as String?) ?? '',
      pin: (j['pin'] as String?) ?? '0000',
      requirePin: (j['require_pin'] as bool?) ?? true,
      useHttps: (j['use_https'] as bool?) ?? false,
      mode: (j['mode'] as String?) ?? 'two_way',
      connectedClients: (j['connected_clients'] as List<dynamic>? ?? const [])
          .map((e) => ActiveSessionModel.fromJson(e as Map<String, dynamic>))
          .toList(),
      sharedFiles: (j['shared_files'] as List<dynamic>? ?? const [])
          .map((e) => SharedFileItemModel.fromJson(e as Map<String, dynamic>))
          .toList(),
      messages: (j['messages'] as List<dynamic>? ?? const [])
          .map((e) => TextMessageModel.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

/// Unified chronological entry inside a Two-Way Share Room (either a file transfer or a text/link).
class RoomFeedItem {
  const RoomFeedItem({
    required this.id,
    required this.sessionId,
    required this.isText,
    required this.direction,
    required this.senderAlias,
    required this.title,
    required this.createdAtMs,
    this.textContent,
    this.isUrl = false,
    this.sizeBytes = 0,
    this.category = 'other',
    this.savedPath,
  });

  final String id;
  final String sessionId;
  final bool isText;
  final String direction; // 'incoming' | 'outgoing'
  final String senderAlias;
  final String title;
  final int createdAtMs;
  final String? textContent;
  final bool isUrl;
  final int sizeBytes;
  final String category;
  final String? savedPath;
}

class TransferProgressModel {
  const TransferProgressModel({
    required this.transferId,
    required this.sessionId,
    required this.fileId,
    required this.fileName,
    required this.peerAlias,
    required this.direction,
    required this.bytesTransferred,
    required this.totalBytes,
    required this.speedBytesPerSec,
    this.etaSeconds,
    required this.status,
    required this.category,
    this.savedPath,
    this.error,
  });

  final String transferId;
  final String sessionId;
  final String fileId;
  final String fileName;
  final String peerAlias;
  final String direction; // 'incoming' | 'outgoing'
  final int bytesTransferred;
  final int totalBytes;
  final double speedBytesPerSec;
  final int? etaSeconds;
  final String status; // 'active' | 'paused' | 'completed' | 'failed' | 'cancelled'
  final String category;
  final String? savedPath;
  final String? error;

  double get progress =>
      totalBytes > 0 ? (bytesTransferred / totalBytes).clamp(0.0, 1.0) : (status == 'completed' ? 1.0 : 0.0);

  bool get isActive => status == 'active' || status == 'paused' || status == 'pending';

  factory TransferProgressModel.fromJson(Map<String, dynamic> j) {
    return TransferProgressModel(
      transferId: (j['transfer_id'] as String?) ?? '',
      sessionId: (j['session_id'] as String?) ?? '',
      fileId: (j['file_id'] as String?) ?? '',
      fileName: (j['file_name'] as String?) ?? '',
      peerAlias: (j['peer_alias'] as String?) ?? '',
      direction: (j['direction'] as String?) ?? 'incoming',
      bytesTransferred: (j['bytes_transferred'] as num?)?.toInt() ?? 0,
      totalBytes: (j['total_bytes'] as num?)?.toInt() ?? 0,
      speedBytesPerSec: (j['speed_bytes_per_sec'] as num?)?.toDouble() ?? 0,
      etaSeconds: (j['eta_seconds'] as num?)?.toInt(),
      status: (j['status'] as String?) ?? 'active',
      category: (j['category'] as String?) ?? 'other',
      savedPath: j['saved_path'] as String?,
      error: j['error'] as String?,
    );
  }
}

class TextMessageModel {
  const TextMessageModel({
    required this.messageId,
    required this.sessionId,
    required this.senderAlias,
    required this.direction,
    required this.content,
    required this.isUrl,
    required this.createdAtMs,
  });

  final String messageId;
  final String sessionId;
  final String senderAlias;
  final String direction;
  final String content;
  final bool isUrl;
  final int createdAtMs;

  factory TextMessageModel.fromJson(Map<String, dynamic> j) {
    return TextMessageModel(
      messageId: (j['message_id'] as String?) ?? '',
      sessionId: (j['session_id'] as String?) ?? '',
      senderAlias: (j['sender_alias'] as String?) ?? '',
      direction: (j['direction'] as String?) ?? 'incoming',
      content: (j['content'] as String?) ?? '',
      isUrl: (j['is_url'] as bool?) ?? false,
      createdAtMs: (j['created_at_ms'] as num?)?.toInt() ?? 0,
    );
  }
}

class HistoryItemModel {
  const HistoryItemModel({
    required this.id,
    required this.sessionId,
    required this.peerAlias,
    required this.peerOs,
    required this.kind,
    required this.title,
    this.savedPath,
    this.textContent,
    required this.sizeBytes,
    required this.direction,
    required this.status,
    required this.category,
    required this.createdAtMs,
  });

  final String id;
  final String sessionId;
  final String peerAlias;
  final String peerOs;
  final String kind; // 'file' | 'folder' | 'text'
  final String title;
  final String? savedPath;
  final String? textContent;
  final int sizeBytes;
  final String direction;
  final String status;
  final String category;
  final int createdAtMs;

  factory HistoryItemModel.fromJson(Map<String, dynamic> j) {
    return HistoryItemModel(
      id: (j['id'] as String?) ?? '',
      sessionId: (j['session_id'] as String?) ?? '',
      peerAlias: (j['peer_alias'] as String?) ?? '',
      peerOs: (j['peer_os'] as String?) ?? 'unknown',
      kind: (j['kind'] as String?) ?? 'file',
      title: (j['title'] as String?) ?? '',
      savedPath: j['saved_path'] as String?,
      textContent: j['text_content'] as String?,
      sizeBytes: (j['size_bytes'] as num?)?.toInt() ?? 0,
      direction: (j['direction'] as String?) ?? 'incoming',
      status: (j['status'] as String?) ?? 'completed',
      category: (j['category'] as String?) ?? 'other',
      createdAtMs: (j['created_at_ms'] as num?)?.toInt() ?? 0,
    );
  }
}

class DiagnosticsReportModel {
  const DiagnosticsReportModel({
    required this.localIp,
    required this.appPort,
    required this.appServerReachableLocally,
    required this.adapterCount,
    required this.hasNonVirtualLan,
    required this.freeDiskBytes,
    required this.statusSummary,
    this.fixHint,
  });

  final String localIp;
  final int appPort;
  final bool appServerReachableLocally;
  final int adapterCount;
  final bool hasNonVirtualLan;
  final int freeDiskBytes;
  final String statusSummary;
  final String? fixHint;

  factory DiagnosticsReportModel.fromJson(Map<String, dynamic> j) {
    return DiagnosticsReportModel(
      localIp: (j['local_ip'] as String?) ?? '127.0.0.1',
      appPort: (j['app_port'] as num?)?.toInt() ?? BrandConfig.defaultAppPort,
      appServerReachableLocally: (j['app_server_reachable_locally'] as bool?) ?? false,
      adapterCount: (j['adapter_count'] as num?)?.toInt() ?? 0,
      hasNonVirtualLan: (j['has_non_virtual_lan'] as bool?) ?? false,
      freeDiskBytes: (j['free_disk_bytes'] as num?)?.toInt() ?? 0,
      statusSummary: (j['status_summary'] as String?) ?? '',
      fixHint: j['fix_hint'] as String?,
    );
  }
}

String formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  final i = math.min((math.log(bytes) / math.log(1024)).floor(), units.length - 1);
  final v = bytes / math.pow(1024, i);
  if (i == 0) return '${v.toStringAsFixed(0)} B';
  return '${v.toStringAsFixed(v >= 100 ? 0 : 1)} ${units[i]}';
}

String formatSpeed(double bps) {
  if (bps <= 0) return '0 MB/s';
  final mb = bps / (1024 * 1024);
  if (mb >= 1) return '${mb.toStringAsFixed(mb >= 100 ? 0 : 1)} MB/s';
  return '${(bps / 1024).toStringAsFixed(0)} KB/s';
}

String formatEta(int? secs) {
  if (secs == null || secs <= 0) return '';
  if (secs < 60) return '${secs}s';
  final m = secs ~/ 60;
  final s = secs % 60;
  return '${m}m ${s}s';
}
