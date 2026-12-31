import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../platform/platform_bridge.dart';
import '../config/brand_config.dart';
import '../models/engine_models.dart';
import '../rust_bridge/api.dart' as rust;
import '../rust_bridge/frb_generated.dart';

class AppEngineState {
  const AppEngineState({
    this.initialized = false,
    this.initializing = true,
    this.initError,
    this.config,
    this.primaryIp = '127.0.0.1',
    this.appPort = BrandConfig.defaultAppPort,
    this.adapters = const [],
    this.qrPairingJson = '',
    this.peers = const [],
    this.activeSessions = const [],
    this.pendingRequest,
    this.webShare = WebShareStateModel.empty,
    this.activeTransfers = const {},
    this.sessionMessages = const {},
    this.sessionFeed = const {},
    this.autoOpenSessionId,
    this.history = const [],
    this.historyFilter = 'all',
    this.historyQuery = '',
    this.themeMode = ThemeMode.dark,
    this.stagedPaths = const [],
    this.hotspot,
    this.windowVisible = true,
    this.refreshingPeers = false,
    this.toastMessage,
    this.toastKind = 'info',
  });

  final bool initialized;
  final bool initializing;
  final String? initError;
  final EngineConfigModel? config;
  final String primaryIp;
  final int appPort;
  final List<NetworkAdapterModel> adapters;
  final String qrPairingJson;
  final List<DiscoveredPeerModel> peers;
  final List<ActiveSessionModel> activeSessions;
  final IncomingSessionRequestModel? pendingRequest;
  final WebShareStateModel webShare;
  final Map<String, TransferProgressModel> activeTransfers;
  final Map<String, List<TextMessageModel>> sessionMessages;
  final Map<String, List<RoomFeedItem>> sessionFeed;
  final String? autoOpenSessionId;
  final List<HistoryItemModel> history;
  final String historyFilter; // 'all' | 'file' | 'text'
  final String historyQuery;
  final ThemeMode themeMode;
  final List<String> stagedPaths;
  final NativeHotspotInfo? hotspot;
  final bool windowVisible;
  final bool refreshingPeers;
  final String? toastMessage;
  final String toastKind; // 'info' | 'success' | 'error'

  bool get hasLanConnection =>
      primaryIp.isNotEmpty && primaryIp != '127.0.0.1' && primaryIp != '0.0.0.0';

  List<ActiveSessionModel> get appSessions =>
      activeSessions.where((s) => !s.isWebClient).toList();

  TransferProgressModel? get primaryActiveTransfer {
    final active = activeTransfers.values.where((t) => t.isActive).toList();
    return active.isEmpty ? null : active.first;
  }

  AppEngineState copyWith({
    bool? initialized,
    bool? initializing,
    String? initError,
    bool clearInitError = false,
    EngineConfigModel? config,
    String? primaryIp,
    int? appPort,
    List<NetworkAdapterModel>? adapters,
    String? qrPairingJson,
    List<DiscoveredPeerModel>? peers,
    List<ActiveSessionModel>? activeSessions,
    IncomingSessionRequestModel? pendingRequest,
    bool clearPendingRequest = false,
    WebShareStateModel? webShare,
    Map<String, TransferProgressModel>? activeTransfers,
    Map<String, List<TextMessageModel>>? sessionMessages,
    Map<String, List<RoomFeedItem>>? sessionFeed,
    String? autoOpenSessionId,
    bool clearAutoOpenSession = false,
    List<HistoryItemModel>? history,
    String? historyFilter,
    String? historyQuery,
    ThemeMode? themeMode,
    List<String>? stagedPaths,
    NativeHotspotInfo? hotspot,
    bool clearHotspot = false,
    bool? windowVisible,
    bool? refreshingPeers,
    String? toastMessage,
    String? toastKind,
    bool clearToast = false,
  }) {
    return AppEngineState(
      initialized: initialized ?? this.initialized,
      initializing: initializing ?? this.initializing,
      initError: clearInitError ? null : (initError ?? this.initError),
      config: config ?? this.config,
      primaryIp: primaryIp ?? this.primaryIp,
      appPort: appPort ?? this.appPort,
      adapters: adapters ?? this.adapters,
      qrPairingJson: qrPairingJson ?? this.qrPairingJson,
      peers: peers ?? this.peers,
      activeSessions: activeSessions ?? this.activeSessions,
      pendingRequest: clearPendingRequest ? null : (pendingRequest ?? this.pendingRequest),
      webShare: webShare ?? this.webShare,
      activeTransfers: activeTransfers ?? this.activeTransfers,
      sessionMessages: sessionMessages ?? this.sessionMessages,
      sessionFeed: sessionFeed ?? this.sessionFeed,
      autoOpenSessionId: clearAutoOpenSession
          ? null
          : (autoOpenSessionId ?? this.autoOpenSessionId),
      history: history ?? this.history,
      historyFilter: historyFilter ?? this.historyFilter,
      historyQuery: historyQuery ?? this.historyQuery,
      themeMode: themeMode ?? this.themeMode,
      stagedPaths: stagedPaths ?? this.stagedPaths,
      hotspot: clearHotspot ? null : (hotspot ?? this.hotspot),
      windowVisible: windowVisible ?? this.windowVisible,
      refreshingPeers: refreshingPeers ?? this.refreshingPeers,
      toastMessage: clearToast ? null : (toastMessage ?? this.toastMessage),
      toastKind: clearToast ? 'info' : (toastKind ?? this.toastKind),
    );
  }
}

final engineControllerProvider =
    StateNotifierProvider<EngineController, AppEngineState>((ref) {
  final ctrl = EngineController();
  ref.onDispose(ctrl.disposeController);
  return ctrl;
});

class EngineController extends StateNotifier<AppEngineState> {
  EngineController() : super(const AppEngineState());

  StreamSubscription<String>? _rustEventsSub;
  StreamSubscription<Map<String, dynamic>>? _nativeEventsSub;
  bool _rustInited = false;
  bool _fgsLastActive = false;
  String _fgsLastSubtitle = '';

  String _cleanErr(Object e) {
    final raw = e
        .toString()
        .replaceFirst('AnyhowException(', '')
        .replaceFirst('Exception: ', '')
        .replaceAll(RegExp(r'\)$'), '')
        .trim();
    final low = raw.toLowerCase();
    if (low.contains('os error 103') ||
        low.contains('os error 10053') ||
        low.contains('os error 10054') ||
        low.contains('connection abort') ||
        low.contains('connection reset')) {
      return 'Connection dropped — check Wi-Fi and try again';
    }
    if (low.contains('timed out') ||
        low.contains('os error 110') ||
        low.contains('os error 10060')) {
      return 'Could not reach device — check both are on the same Wi-Fi or hotspot';
    }
    if (low.contains('refused') ||
        low.contains('os error 111') ||
        low.contains('os error 10061')) {
      return 'Open ${BrandConfig.appName} on the other device first';
    }
    if (low.contains('no route') ||
        low.contains('unreachable') ||
        low.contains('network is down')) {
      return 'Device unreachable — your Wi-Fi may block local sharing (try Offline Hotspot)';
    }
    if (low.contains('receiver is set to off')) {
      return 'Other device has receiving turned Off';
    }
    if (low.contains('declined') || low.contains('rejected')) {
      return 'Connection was declined';
    }
    final firstLine = raw.split('\n').first.trim();
    return firstLine.isEmpty ? 'Something went wrong' : firstLine;
  }

  void setWindowVisible(bool visible) {
    if (state.windowVisible != visible) {
      state = state.copyWith(windowVisible: visible);
    }
  }

  Future<void> bootstrap() async {
    if (state.initialized) return;
    state = state.copyWith(initializing: true, clearInitError: true);

    try {
      if (!_rustInited) {
        await RustLib.init();
        _rustInited = true;
      }

      final paths = await PlatformBridge.instance.resolveDefaultPaths();
      final jsonStr = await rust.initEngine(
        dataDir: paths.dataDir,
        defaultSaveDir: paths.saveDir,
        defaultAlias: paths.defaultAlias,
        enableDiscovery: true,
      );

      _applyBootstrapJson(jsonStr);
      _listenRustEvents();
      _listenNativeEvents();

      final cfg = state.config;
      if (cfg != null) {
        final dev = (jsonDecode(jsonStr) as Map<String, dynamic>)['device_info']
            as Map<String, dynamic>?;
        final fp = (dev?['cert_fingerprint_sha256'] as String?) ?? '';
        await PlatformBridge.instance.startNativeBonjour(
          deviceId: cfg.deviceId,
          alias: cfg.alias,
          port: state.appPort,
          fingerprint: fp,
        );
      }

      final shared = await PlatformBridge.instance.consumePendingAndroidShares();
      if (shared.isNotEmpty) {
        state = state.copyWith(stagedPaths: [...state.stagedPaths, ...shared]);
      }

      await refreshHistory();
      state = state.copyWith(initialized: true, initializing: false);
      // Request Android 13-17 POST_NOTIFICATIONS permission gently so incoming alerts are never missed.
      unawaited(PlatformBridge.instance.requestNotificationPermission());
    } catch (e) {
      state = state.copyWith(initializing: false, initError: _cleanErr(e));
    }
  }

  void _applyBootstrapJson(String jsonStr) {
    final map = jsonDecode(jsonStr) as Map<String, dynamic>;
    final cfg = EngineConfigModel.fromJson(map['config'] as Map<String, dynamic>);
    final dev = map['device_info'] as Map<String, dynamic>?;
    final appPort = (dev?['app_port'] as num?)?.toInt() ?? cfg.appPort;
    final adapters = (map['adapters'] as List<dynamic>? ?? const [])
        .map((e) => NetworkAdapterModel.fromJson(e as Map<String, dynamic>))
        .toList();
    final peers = (map['peers'] as List<dynamic>? ?? const [])
        .map((e) => DiscoveredPeerModel.fromJson(e as Map<String, dynamic>))
        .toList();
    final sessions = (map['sessions'] as List<dynamic>? ?? const [])
        .map((e) => ActiveSessionModel.fromJson(e as Map<String, dynamic>))
        .toList();
    final web = map['web_share'] != null
        ? WebShareStateModel.fromJson(map['web_share'] as Map<String, dynamic>)
        : WebShareStateModel.empty;

    state = state.copyWith(
      config: cfg,
      primaryIp: (map['primary_ip'] as String?) ?? '127.0.0.1',
      appPort: appPort,
      adapters: adapters,
      qrPairingJson: (map['qr_pairing'] as String?) ?? '',
      peers: peers,
      activeSessions: sessions,
      webShare: web,
    );
  }

  void _listenRustEvents() {
    _rustEventsSub?.cancel();
    _rustEventsSub = rust.subscribeEvents().listen((raw) {
      try {
        final map = jsonDecode(raw) as Map<String, dynamic>;
        final type = map['type'] as String?;
        switch (type) {
          case 'peers_changed':
            final peers = (map['peers'] as List<dynamic>? ?? const [])
                .map((e) => DiscoveredPeerModel.fromJson(e as Map<String, dynamic>))
                .toList();
            state = state.copyWith(peers: peers);
            break;

          case 'network_changed':
            final nextIp = (map['primary_ip'] as String?) ?? state.primaryIp;
            final nextAdapters = (map['adapters'] as List<dynamic>? ?? const [])
                .map((e) => NetworkAdapterModel.fromJson(e as Map<String, dynamic>))
                .toList();
            final nextQr = (map['qr_pairing'] as String?) ?? state.qrPairingJson;
            state = state.copyWith(
              primaryIp: nextIp,
              adapters: nextAdapters,
              qrPairingJson: nextQr,
            );
            unawaited(PlatformBridge.instance.refreshNativeBonjour());
            break;

          case 'incoming_session_request':
            final req = IncomingSessionRequestModel.fromJson(map);
            state = state.copyWith(pendingRequest: req);
            PlatformBridge.instance.showNotification(
              '${req.peerAlias} wants to connect',
              req.itemCount > 0
                  ? '${req.itemCount} item(s) · ${formatBytes(req.totalBytes)} · Tap to Accept'
                  : 'Match code ${req.verificationCode} · Tap to Accept or Decline',
            );
            break;

          case 'session_updated':
            final sess =
                ActiveSessionModel.fromJson(map['session'] as Map<String, dynamic>);
            final next = [...state.activeSessions];
            final idx = next.indexWhere((s) => s.sessionId == sess.sessionId);
            final isBrandNewAppSession =
                idx < 0 && !sess.isWebClient && sess.approvalState == 'accepted';
            if (idx >= 0) {
              next[idx] = sess;
            } else {
              next.insert(0, sess);
            }
            state = state.copyWith(
              activeSessions: next,
              clearPendingRequest:
                  state.pendingRequest?.sessionId == sess.sessionId,
              autoOpenSessionId: isBrandNewAppSession ? sess.sessionId : null,
            );
            _syncForegroundService();
            break;

          case 'session_closed':
            final sid = map['session_id'] as String? ?? '';
            final next =
                state.activeSessions.where((s) => s.sessionId != sid).toList();
            state = state.copyWith(
              activeSessions: next,
              clearPendingRequest: state.pendingRequest?.sessionId == sid,
            );
            _syncForegroundService();
            break;

          case 'transfer_progress':
            final prog = TransferProgressModel.fromJson(
              map['progress'] as Map<String, dynamic>,
            );
            final nextMap = Map<String, TransferProgressModel>.from(state.activeTransfers);
            var nextFeed = state.sessionFeed;
            final wasEmpty = nextMap.isEmpty;
            if (prog.status == 'completed' ||
                prog.status == 'cancelled' ||
                prog.status == 'failed') {
              nextMap.remove(prog.transferId);
              if (prog.status == 'completed') {
                final feedCopy = Map<String, List<RoomFeedItem>>.from(state.sessionFeed);
                final feedKey = _resolveFeedKey(prog.sessionId);
                final items = List<RoomFeedItem>.from(feedCopy[feedKey] ?? const []);
                if (!items.any((x) => x.id == prog.transferId)) {
                  items.insert(
                    0,
                    RoomFeedItem(
                      id: prog.transferId,
                      sessionId: prog.sessionId,
                      isText: false,
                      direction: prog.direction,
                      senderAlias: prog.direction == 'outgoing' ? 'You' : prog.peerAlias,
                      title: prog.fileName,
                      createdAtMs: DateTime.now().millisecondsSinceEpoch,
                      sizeBytes: prog.totalBytes,
                      category: prog.category,
                      savedPath: prog.savedPath,
                    ),
                  );
                  feedCopy[feedKey] = items;
                  nextFeed = feedCopy;
                }
              }
              if (prog.status == 'cancelled') {
                notifyToast('Cancelled ${prog.fileName}');
              } else if (prog.status == 'failed' && prog.error != null && prog.error!.isNotEmpty) {
                notifyToast(_cleanErr(prog.error!), kind: 'error');
              }
              if (prog.status == 'completed' && prog.direction == 'incoming') {
                if (Platform.isAndroid && prog.savedPath != null && prog.savedPath!.isNotEmpty) {
                  unawaited(
                    PlatformBridge.instance.scanAndroidMediaFile(
                      prog.savedPath!,
                      category: prog.category,
                    ),
                  );
                }
                PlatformBridge.instance.showNotification(
                  'Received ${prog.fileName}',
                  'Saved from ${prog.peerAlias}',
                );
              }
            } else {
              nextMap[prog.transferId] = prog;
            }
            state = state.copyWith(activeTransfers: nextMap, sessionFeed: nextFeed);
            // Only sync FGS on active-set empty<->non-empty transitions (never spam every progress tick!)
            if (wasEmpty != nextMap.isEmpty) {
              _syncForegroundService();
            }
            break;

          case 'text_received':
            final msg = TextMessageModel.fromJson(
              map['message'] as Map<String, dynamic>,
            );
            final nextMsgs = Map<String, List<TextMessageModel>>.from(state.sessionMessages);
            final list = List<TextMessageModel>.from(nextMsgs[msg.sessionId] ?? const []);
            list.insert(0, msg);
            nextMsgs[msg.sessionId] = list;

            final feedCopy = Map<String, List<RoomFeedItem>>.from(state.sessionFeed);
            final feedKey = _resolveFeedKey(msg.sessionId);
            final feedItems = List<RoomFeedItem>.from(feedCopy[feedKey] ?? const []);
            if (!feedItems.any((x) => x.id == msg.messageId)) {
              feedItems.insert(
                0,
                RoomFeedItem(
                  id: msg.messageId,
                  sessionId: msg.sessionId,
                  isText: true,
                  direction: msg.direction,
                  senderAlias: msg.senderAlias,
                  title: msg.content,
                  textContent: msg.content,
                  isUrl: msg.isUrl,
                  createdAtMs: msg.createdAtMs,
                ),
              );
              feedCopy[feedKey] = feedItems;
            }

            state = state.copyWith(
              sessionMessages: nextMsgs,
              sessionFeed: feedCopy,
              toastMessage: 'Message from ${msg.senderAlias}',
            );
            PlatformBridge.instance.showNotification(
              'Message from ${msg.senderAlias}',
              msg.content,
            );
            break;

          case 'web_share_changed':
            final ws = WebShareStateModel.fromJson(
              map['state'] as Map<String, dynamic>,
            );
            state = state.copyWith(webShare: ws);
            _syncForegroundService();
            break;

          case 'history_changed':
            unawaited(refreshHistory());
            break;

          case 'warning':
            state = state.copyWith(
              toastMessage: (map['message'] as String?) ?? 'Warning',
            );
            break;
        }
      } catch (_) {}
    });
  }

  void _listenNativeEvents() {
    if (!(Platform.isAndroid || Platform.isIOS || Platform.isMacOS)) return;
    _nativeEventsSub?.cancel();
    _nativeEventsSub = PlatformBridge.instance.nativeEvents.listen((evt) {
      final type = evt['type'] as String?;
      if (type == 'peer_found') {
        unawaited(rust.upsertNativePeer(
          deviceId: (evt['deviceId'] as String?) ?? '',
          alias: (evt['alias'] as String?) ?? 'Nearby Device',
          os: (evt['os'] as String?) ?? 'unknown',
          ip: (evt['ip'] as String?) ?? '',
          port: (evt['port'] as num?)?.toInt() ?? BrandConfig.defaultAppPort,
          fingerprint: (evt['fingerprint'] as String?) ?? '',
          source: (evt['source'] as String?) ?? 'native_bonjour',
        ));
      } else if (type == 'peer_lost') {
        final id = (evt['deviceId'] as String?) ?? '';
        if (id.isNotEmpty) {
          unawaited(rust.removeNativePeer(deviceId: id));
        }
      } else if (type == 'shared_items') {
        final items = (evt['items'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toList();
        if (items.isNotEmpty) {
          state = state.copyWith(stagedPaths: [...state.stagedPaths, ...items]);
        }
      } else if (type == 'hotspot_stopped') {
        if (state.hotspot?.active == true) {
          state = state.copyWith(clearHotspot: true);
          notifyToast('Offline Hotspot turned off');
          unawaited(refreshStatus());
        }
      }
    });
  }

  void _syncForegroundService() {
    final active = state.activeTransfers.isNotEmpty ||
        state.webShare.running ||
        state.appSessions.isNotEmpty;
    final sub = state.activeTransfers.isNotEmpty
        ? 'Transferring ${state.activeTransfers.length} file(s)'
        : state.webShare.running
            ? 'Web Share active on ${state.webShare.url}'
            : 'Connected to ${state.appSessions.length} peer(s)';
    // Strict deduplication so Android FGS never receives redundant rapid start/stop races!
    if (active == _fgsLastActive && (!active || sub == _fgsLastSubtitle)) {
      return;
    }
    _fgsLastActive = active;
    _fgsLastSubtitle = sub;
    unawaited(PlatformBridge.instance.setActiveTransferService(active, subtitle: sub));
  }

  Future<void> refreshStatus() async {
    if (!state.initialized) return;
    try {
      final jsonStr = await rust.getStatusJson();
      _applyBootstrapJson(jsonStr);
    } catch (_) {}
  }

  Future<void> refreshDiscovery() async {
    if (!state.initialized || state.refreshingPeers) return;
    state = state.copyWith(refreshingPeers: true);
    try {
      await rust.refreshDiscovery();
      await PlatformBridge.instance.refreshNativeBonjour();
      await refreshStatus();
      await Future<void>.delayed(const Duration(milliseconds: 900));
    } catch (_) {
    } finally {
      if (mounted) {
        state = state.copyWith(refreshingPeers: false);
      }
    }
  }

  // ---------------- Sessions & Transfers ----------------

  void stagePaths(List<String> paths) {
    if (paths.isEmpty) return;
    final existing = {...state.stagedPaths};
    final merged = [...state.stagedPaths];
    for (final p in paths) {
      if (existing.add(p)) merged.add(p);
    }
    state = state.copyWith(stagedPaths: merged);
  }

  void removeStagedPath(String path) {
    state = state.copyWith(
      stagedPaths: state.stagedPaths.where((p) => p != path).toList(),
    );
  }

  void clearStagedPaths() {
    state = state.copyWith(stagedPaths: const []);
  }

  Future<ActiveSessionModel?> connectToPeer({
    required String ip,
    required int port,
    String? pinnedFingerprint,
    List<String> initialPaths = const [],
  }) async {
    try {
      int totalBytes = 0;
      final preview = <String>[];
      for (final path in initialPaths) {
        final name = path.split(Platform.pathSeparator).last;
        if (preview.length < 4) preview.add(name);
        try {
          final f = File(path);
          if (await f.exists()) totalBytes += await f.length();
        } catch (_) {}
      }

      final jsonStr = await rust.connectToPeer(
        ip: ip,
        port: port,
        pinnedFingerprint: pinnedFingerprint,
        itemCount: initialPaths.length,
        totalBytes: BigInt.from(totalBytes),
        previewNames: preview,
      );
      final sess = ActiveSessionModel.fromJson(
        jsonDecode(jsonStr) as Map<String, dynamic>,
      );

      if (initialPaths.isNotEmpty) {
        await sendItemsInSession(sess.sessionId, initialPaths);
      }
      return sess;
    } catch (e) {
      notifyToast(_cleanErr(e), kind: 'error');
      return null;
    }
  }

  String _resolveFeedKey(String sessionId) {
    if (sessionId.startsWith('web_') || sessionId == 'web_broadcast') {
      return 'web_room';
    }
    return sessionId;
  }

  void consumeAutoOpenSession() {
    if (state.autoOpenSessionId != null) {
      state = state.copyWith(clearAutoOpenSession: true);
    }
  }

  Future<void> respondToIncoming(String sessionId, bool accept) async {
    try {
      await rust.respondToIncomingSession(sessionId: sessionId, accept: accept);
      state = state.copyWith(
        clearPendingRequest: true,
        autoOpenSessionId: accept ? sessionId : null,
      );
    } catch (e) {
      notifyToast(_cleanErr(e));
    }
  }

  /// Sends files/folders/APKs (including zero-copy Android `content://` SAF FDs!) over an intact session.
  Future<void> sendItemsInSession(String sessionId, List<String> paths) async {
    if (paths.isEmpty) return;
    try {
      final contentUris = paths.where((p) => p.startsWith('content://')).toList();
      final regularPaths = paths.where((p) => !p.startsWith('content://')).toList();

      if (contentUris.isNotEmpty && Platform.isAndroid) {
        final fds = await PlatformBridge.instance.openAndroidContentUris(contentUris);
        for (final f in fds) {
          await rust.sendRawFdInSession(
            sessionId: sessionId,
            fd: f.fd,
            fileName: f.name,
            relativePath: f.relativePath,
            sizeBytes: BigInt.from(f.sizeBytes),
          );
        }
      }

      if (regularPaths.isNotEmpty) {
        await rust.sendPathsInSession(sessionId: sessionId, paths: regularPaths);
      }
    } catch (e) {
      notifyToast('Send failed: ${_cleanErr(e)}');
    }
  }

  Future<void> sendTextInSession(String sessionId, String content) async {
    final trimmed = content.trim();
    if (trimmed.isEmpty) return;
    try {
      final jsonStr = await rust.sendTextInSession(
        sessionId: sessionId,
        content: trimmed,
      );
      final msg = TextMessageModel.fromJson(
        jsonDecode(jsonStr) as Map<String, dynamic>,
      );
      final next = Map<String, List<TextMessageModel>>.from(state.sessionMessages);
      final list = List<TextMessageModel>.from(next[sessionId] ?? const []);
      list.insert(0, msg);
      next[sessionId] = list;

      final feedCopy = Map<String, List<RoomFeedItem>>.from(state.sessionFeed);
      final feedItems = List<RoomFeedItem>.from(feedCopy[sessionId] ?? const []);
      feedItems.insert(
        0,
        RoomFeedItem(
          id: msg.messageId,
          sessionId: sessionId,
          isText: true,
          direction: 'outgoing',
          senderAlias: 'You',
          title: msg.content,
          textContent: msg.content,
          isUrl: msg.isUrl,
          createdAtMs: msg.createdAtMs,
        ),
      );
      feedCopy[sessionId] = feedItems;
      state = state.copyWith(sessionMessages: next, sessionFeed: feedCopy);
    } catch (e) {
      notifyToast('Failed to send text: ${_cleanErr(e)}');
    }
  }

  /// Broadcast files/folders/APKs to ALL currently connected app sessions at once.
  Future<void> sendItemsToAllSessions(List<String> paths) async {
    final sessions = state.appSessions;
    if (paths.isEmpty || sessions.isEmpty) return;
    for (final s in sessions) {
      await sendItemsInSession(s.sessionId, paths);
    }
    notifyToast(
      'Sending to ${sessions.length} connected device${sessions.length == 1 ? '' : 's'}',
      kind: 'success',
    );
  }

  /// Broadcast text or link to ALL currently connected app sessions at once.
  Future<void> sendTextToAllSessions(String content) async {
    final trimmed = content.trim();
    final sessions = state.appSessions;
    if (trimmed.isEmpty || sessions.isEmpty) return;
    for (final s in sessions) {
      await sendTextInSession(s.sessionId, trimmed);
    }
    notifyToast(
      'Sent to ${sessions.length} device${sessions.length == 1 ? '' : 's'}',
      kind: 'success',
    );
  }

  Future<void> disconnectSession(String sessionId) async {
    try {
      await rust.disconnectSession(sessionId: sessionId);
    } catch (e) {
      notifyToast(_cleanErr(e));
    }
  }

  Future<void> pauseTransfer(String transferId) async {
    try {
      await rust.pauseTransfer(transferId: transferId);
      final cur = state.activeTransfers[transferId];
      if (cur != null) {
        final next = Map<String, TransferProgressModel>.from(state.activeTransfers);
        next[transferId] = TransferProgressModel(
          transferId: cur.transferId,
          sessionId: cur.sessionId,
          fileId: cur.fileId,
          fileName: cur.fileName,
          peerAlias: cur.peerAlias,
          direction: cur.direction,
          bytesTransferred: cur.bytesTransferred,
          totalBytes: cur.totalBytes,
          speedBytesPerSec: 0,
          etaSeconds: cur.etaSeconds,
          status: 'paused',
          category: cur.category,
        );
        state = state.copyWith(activeTransfers: next);
      }
    } catch (e) {
      notifyToast(_cleanErr(e));
    }
  }

  Future<void> resumeTransfer(String transferId) async {
    try {
      await rust.resumeTransfer(transferId: transferId);
    } catch (e) {
      notifyToast(_cleanErr(e));
    }
  }

  Future<void> cancelTransfer(String transferId) async {
    final next = Map<String, TransferProgressModel>.from(state.activeTransfers)
      ..remove(transferId);
    state = state.copyWith(activeTransfers: next);
    try {
      await rust.cancelTransfer(transferId: transferId);
    } catch (e) {
      notifyToast(_cleanErr(e), kind: 'error');
    }
  }

  // ---------------- Web Share ----------------

  Future<void> toggleWebShare(bool enable, {String? bindIp}) async {
    try {
      final jsonStr = enable
          ? await rust.startWebShare(bindIp: bindIp)
          : await rust.stopWebShare();
      final ws = WebShareStateModel.fromJson(
        jsonDecode(jsonStr) as Map<String, dynamic>,
      );
      var nextFeed = state.sessionFeed;
      if (!enable && nextFeed.containsKey('web_room')) {
        nextFeed = Map<String, List<RoomFeedItem>>.from(nextFeed)..remove('web_room');
      }
      state = state.copyWith(webShare: ws, sessionFeed: nextFeed);
      _syncForegroundService();
    } catch (e) {
      notifyToast('Web Share error: ${_cleanErr(e)}');
    }
  }

  Future<void> setWebShareMode(String mode) async {
    try {
      final jsonStr = await rust.setWebShareMode(mode: mode);
      state = state.copyWith(
        webShare: WebShareStateModel.fromJson(jsonDecode(jsonStr) as Map<String, dynamic>),
      );
    } catch (e) {
      notifyToast(_cleanErr(e));
    }
  }

  Future<void> regenerateWebPin() async {
    try {
      final jsonStr = await rust.regenerateWebPin();
      state = state.copyWith(
        webShare: WebShareStateModel.fromJson(jsonDecode(jsonStr) as Map<String, dynamic>),
      );
    } catch (e) {
      notifyToast(_cleanErr(e));
    }
  }

  Future<void> kickWebClient(String sessionId) async {
    try {
      final jsonStr = await rust.kickWebClient(sessionId: sessionId);
      state = state.copyWith(
        webShare: WebShareStateModel.fromJson(jsonDecode(jsonStr) as Map<String, dynamic>),
      );
    } catch (e) {
      notifyToast(_cleanErr(e));
    }
  }

  Future<void> sharePathsOnWeb(List<String> paths) async {
    if (paths.isEmpty) return;
    try {
      final jsonStr = await rust.sharePathsOnWeb(paths: paths);
      state = state.copyWith(
        webShare: WebShareStateModel.fromJson(jsonDecode(jsonStr) as Map<String, dynamic>),
      );
    } catch (e) {
      notifyToast('Unable to add files: ${_cleanErr(e)}');
    }
  }

  Future<void> removeWebSharedFile(String fileId) async {
    try {
      final jsonStr = await rust.removeWebSharedFile(fileId: fileId);
      state = state.copyWith(
        webShare: WebShareStateModel.fromJson(jsonDecode(jsonStr) as Map<String, dynamic>),
      );
    } catch (e) {
      notifyToast(_cleanErr(e));
    }
  }

  Future<void> sendTextOnWeb(String content) async {
    final trimmed = content.trim();
    if (trimmed.isEmpty) return;
    try {
      final jsonStr = await rust.sendTextOnWeb(content: trimmed);
      final msg = TextMessageModel.fromJson(jsonDecode(jsonStr) as Map<String, dynamic>);
      final feedCopy = Map<String, List<RoomFeedItem>>.from(state.sessionFeed);
      final items = List<RoomFeedItem>.from(feedCopy['web_room'] ?? const []);
      items.insert(
        0,
        RoomFeedItem(
          id: msg.messageId,
          sessionId: 'web_broadcast',
          isText: true,
          direction: 'outgoing',
          senderAlias: 'You',
          title: msg.content,
          textContent: msg.content,
          isUrl: msg.isUrl,
          createdAtMs: msg.createdAtMs,
        ),
      );
      feedCopy['web_room'] = items;
      state = state.copyWith(sessionFeed: feedCopy);
      notifyToast('Sent to connected browsers');
    } catch (e) {
      notifyToast(_cleanErr(e));
    }
  }

  // ---------------- Settings, History & Diagnostics ----------------

  void setThemeMode(ThemeMode mode) {
    state = state.copyWith(themeMode: mode);
  }

  Future<void> updateSettings({
    String? alias,
    String? saveDir,
    bool? organizeByType,
    String? receiveMode,
    int? appPort,
    int? webSharePort,
    bool? tlsEnabled,
    bool? requirePin,
    bool? webShareHttps,
    String? selectedBindIp,
  }) async {
    try {
      final jsonStr = await rust.updateSettings(
        alias: alias,
        saveDir: saveDir,
        organizeByType: organizeByType,
        receiveMode: receiveMode,
        appPort: appPort,
        webSharePort: webSharePort,
        tlsEnabled: tlsEnabled,
        requirePin: requirePin,
        webShareHttps: webShareHttps,
        selectedBindIp: selectedBindIp,
      );
      final cfg = EngineConfigModel.fromJson(jsonDecode(jsonStr) as Map<String, dynamic>);
      state = state.copyWith(config: cfg);
      await refreshStatus();
    } catch (e) {
      notifyToast('Settings error: ${_cleanErr(e)}');
    }
  }

  Future<void> refreshHistory({String? filter, String? query}) async {
    try {
      final nextFilter = filter ?? state.historyFilter;
      final nextQuery = query ?? state.historyQuery;
      final jsonStr = await rust.listHistory(
        limit: 200,
        filterKind: nextFilter == 'all' ? null : nextFilter,
        query: nextQuery.isEmpty ? null : nextQuery,
      );
      final list = (jsonDecode(jsonStr) as List<dynamic>)
          .map((e) => HistoryItemModel.fromJson(e as Map<String, dynamic>))
          .toList();
      state = state.copyWith(
        history: list,
        historyFilter: nextFilter,
        historyQuery: nextQuery,
      );
    } catch (_) {}
  }

  Future<void> deleteHistoryItem(String id) async {
    try {
      await rust.deleteHistoryItem(id: id);
      await refreshHistory();
    } catch (e) {
      notifyToast(_cleanErr(e));
    }
  }

  Future<void> clearHistory() async {
    try {
      await rust.clearHistory();
      await refreshHistory();
    } catch (e) {
      notifyToast(_cleanErr(e));
    }
  }

  Future<DiagnosticsReportModel?> runDiagnostics() async {
    try {
      final jsonStr = await rust.runDiagnostics();
      return DiagnosticsReportModel.fromJson(jsonDecode(jsonStr) as Map<String, dynamic>);
    } catch (e) {
      notifyToast('Diagnostics failed: ${_cleanErr(e)}');
      return null;
    }
  }

  Future<void> saveHotspotCredentials({
    required String name,
    required String password,
  }) async {
    try {
      await PlatformBridge.instance.saveHotspotConfig(
        name: name,
        password: password,
      );
      if (state.hotspot?.active == true) {
        await toggleLocalHotspot(false);
        await toggleLocalHotspot(true);
      } else {
        notifyToast('Saved Offline Hotspot credentials', kind: 'success');
      }
    } catch (e) {
      notifyToast('Could not save hotspot settings: ${_cleanErr(e)}', kind: 'error');
    }
  }

  Future<void> toggleLocalHotspot(bool enable) async {
    try {
      if (!enable) {
        await PlatformBridge.instance.stopLocalHotspot();
        state = state.copyWith(clearHotspot: true);
        await refreshStatus();
        return;
      }
      final info = await PlatformBridge.instance.startLocalHotspot(
        deviceAlias: state.config?.alias,
      );
      state = state.copyWith(hotspot: info);
      if (info.active) {
        notifyToast('Offline Hotspot ready: ${info.ssid}', kind: 'success');
        await Future<void>.delayed(const Duration(milliseconds: 500));
        await refreshStatus();
      } else if (info.note != null) {
        notifyToast(info.note!, kind: 'error');
      }
    } catch (e) {
      notifyToast('Hotspot error: ${_cleanErr(e)}', kind: 'error');
    }
  }

  void notifyToast(String msg, {String kind = 'info'}) {
    state = state.copyWith(toastMessage: msg, toastKind: kind);
  }

  void clearToast() {
    state = state.copyWith(clearToast: true);
  }

  void disposeController() {
    _rustEventsSub?.cancel();
    _nativeEventsSub?.cancel();
    unawaited(PlatformBridge.instance.stopLocalHotspot());
    unawaited(PlatformBridge.instance.stopNativeBonjour());
    unawaited(rust.shutdownEngine());
  }
}
