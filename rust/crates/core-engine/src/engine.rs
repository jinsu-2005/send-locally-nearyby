use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::path::{Path, PathBuf};
use std::sync::{Arc, RwLock};

use anyhow::{anyhow, Result};
use core_protocol::brand::{DEFAULT_APP_PORT, DEFAULT_WEB_SHARE_PORT, PROTOCOL_VERSION};
use core_protocol::types::{
    is_likely_url, BatchSummary, DeviceInfo, DeviceOs, DiscoveredPeer, FileCategory, FileOfferItem,
    HistoryItem, HistoryKind, NetworkAdapterInfo, QrPairingPayload, ReceiveMode, SessionSseEvent,
    TextMessageItem, TransferDirection, TransferStatus, WebShareMode,
};
use serde::{Deserialize, Serialize};
use tokio::sync::broadcast;
use tokio_util::sync::CancellationToken;

use crate::client::{
    connect_bidirectional_session, disconnect_remote, probe_peer_info, push_files_to_host,
    send_text_to_host, ClientContext, OutgoingFileJob,
};
use crate::config::EngineConfig;
use crate::crypto::DeviceTlsIdentity;
use crate::discovery::DiscoveryService;
use crate::io_pipeline::{available_disk_bytes, collect_folder_files, FileSource};
use crate::network::{list_ranked_adapters, primary_lan_ip};
use crate::server::{build_router, spawn_listener, ServerContext};
use crate::session::{
    ActiveSessionSnapshot, EngineEvent, OfferedLocalFile, SessionRegistry, SharedSessionRegistry,
    WebShareStateSnapshot,
};
use crate::storage::StateStore;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DiagnosticsReport {
    pub local_ip: String,
    pub app_port: u16,
    pub app_server_reachable_locally: bool,
    pub adapter_count: usize,
    pub has_non_virtual_lan: bool,
    pub free_disk_bytes: u64,
    pub status_summary: String,
    pub fix_hint: Option<String>,
}

struct WebShareHandle {
    cancel: CancellationToken,
    pinned_bind_ip: Option<String>,
    port: u16,
    use_https: bool,
}

pub struct LocalShareEngine {
    config: Arc<RwLock<EngineConfig>>,
    identity: Arc<DeviceTlsIdentity>,
    store: Arc<StateStore>,
    sessions: SharedSessionRegistry,
    discovery: Arc<DiscoveryService>,
    events_tx: broadcast::Sender<EngineEvent>,
    app_server_cancel: RwLock<Option<CancellationToken>>,
    app_bound_port: RwLock<u16>,
    web_share: Arc<RwLock<Option<WebShareHandle>>>,
}

impl LocalShareEngine {
    pub fn initialize(data_dir: PathBuf, default_save_dir: PathBuf, default_alias: String) -> Result<Arc<Self>> {
        let store = Arc::new(StateStore::open(&data_dir)?);
        let cfg = match store.load_config()? {
            Some(mut loaded) => {
                loaded.data_dir = data_dir.clone();
                let mut migrated = false;
                if loaded.alias.trim().is_empty()
                    || loaded.alias.eq_ignore_ascii_case("localhost")
                    || loaded.alias.eq_ignore_ascii_case("unknown")
                {
                    loaded.alias = default_alias.clone();
                    migrated = true;
                }
                // Migrate legacy 53317/53318 ports away from LocalSend collision range
                if loaded.app_port == 53317 {
                    loaded.app_port = DEFAULT_APP_PORT;
                    migrated = true;
                }
                if loaded.web_share_port == 53318 {
                    loaded.web_share_port = DEFAULT_WEB_SHARE_PORT;
                    migrated = true;
                }
                // Always keep best-practice defaults: TLS 1.3 on for App<->App, Two-Way Web Share, clean local HTTP
                if !loaded.tls_enabled {
                    loaded.tls_enabled = true;
                    migrated = true;
                }
                if loaded.web_share_https {
                    loaded.web_share_https = false;
                    migrated = true;
                }
                if loaded.web_share_mode != WebShareMode::TwoWay {
                    loaded.web_share_mode = WebShareMode::TwoWay;
                    migrated = true;
                }
                if migrated {
                    let _ = store.save_config(&loaded);
                }
                loaded
            }
            None => {
                let fresh = EngineConfig::with_defaults(data_dir.clone(), default_save_dir, default_alias);
                store.save_config(&fresh)?;
                fresh
            }
        };

        let _ = std::fs::create_dir_all(&cfg.save_dir);
        let identity = Arc::new(DeviceTlsIdentity::load_or_create(&data_dir, &cfg.device_id)?);
        let (events_tx, _) = broadcast::channel(512);
        let sessions = Arc::new(SessionRegistry::new());
        let discovery = Arc::new(DiscoveryService::new(
            cfg.device_id.clone(),
            events_tx.clone(),
        ));
        let initial_port = cfg.app_port;

        Ok(Arc::new(Self {
            config: Arc::new(RwLock::new(cfg)),
            identity,
            store,
            sessions,
            discovery,
            events_tx,
            app_server_cancel: RwLock::new(None),
            app_bound_port: RwLock::new(initial_port),
            web_share: Arc::new(RwLock::new(None)),
        }))
    }

    pub fn subscribe_events(&self) -> broadcast::Receiver<EngineEvent> {
        self.events_tx.subscribe()
    }

    pub fn config(&self) -> EngineConfig {
        self.config.read().unwrap().clone()
    }

    pub fn device_info(&self) -> DeviceInfo {
        let cfg = self.config.read().unwrap().clone();
        DeviceInfo {
            device_id: cfg.device_id,
            alias: cfg.alias,
            os: DeviceOs::current(),
            protocol_version: PROTOCOL_VERSION.to_string(),
            app_port: *self.app_bound_port.read().unwrap(),
            cert_fingerprint_sha256: self.identity.fingerprint_sha256.clone(),
        }
    }

    pub fn qr_pairing_json(&self) -> String {
        let info = self.device_info();
        let ip = primary_lan_ip(self.config.read().unwrap().selected_bind_ip.as_deref());
        let payload = QrPairingPayload {
            v: 1,
            mode: "app".to_string(),
            ip,
            port: info.app_port,
            fp: Some(info.cert_fingerprint_sha256),
            alias: Some(info.alias),
        };
        serde_json::to_string(&payload).unwrap_or_default()
    }

    pub async fn start_services(self: &Arc<Self>, enable_discovery: bool) -> Result<u16> {
        let cfg = self.config.read().unwrap().clone();
        let bind_addr = SocketAddr::new(IpAddr::V4(Ipv4Addr::UNSPECIFIED), cfg.app_port);
        let cancel = CancellationToken::new();

        let eng_for_snap = Arc::downgrade(self);
        let ctx = ServerContext {
            config: Arc::clone(&self.config),
            identity: Arc::clone(&self.identity),
            store: Arc::clone(&self.store),
            sessions: Arc::clone(&self.sessions),
            events_tx: self.events_tx.clone(),
            is_web_share_listener: false,
            web_share_snapshot_cb: Arc::new(move || {
                eng_for_snap
                    .upgrade()
                    .map(|e| e.web_share_snapshot())
                    .unwrap_or_else(empty_web_share_snapshot)
            }),
        };

        let router = build_router(ctx);
        let tls_cfg = if cfg.tls_enabled {
            Some(Arc::clone(&self.identity.server_config))
        } else {
            None
        };

        let local_addr =
            spawn_listener_with_fallback(bind_addr.ip(), cfg.app_port, router, tls_cfg, cancel.clone())
                .await?;
        *self.app_bound_port.write().unwrap() = local_addr.port();
        *self.app_server_cancel.write().unwrap() = Some(cancel.clone());

        if enable_discovery {
            let eng = Arc::clone(self);
            let eng_probe = Arc::clone(self);
            self.discovery.start(
                Arc::new(move || eng.device_info()),
                Arc::new(move |ip, port| {
                    let use_tls = eng_probe.config.read().unwrap().tls_enabled;
                    Box::pin(async move { probe_peer_info(&ip, port, use_tls).await })
                }),
            );
        }

        // Background LAN/Hotspot network watcher: automatically updates IP, QR codes,
        // Web Share URL, and discovery whenever the user switches Wi-Fi or turns on a hotspot!
        let watcher_eng = Arc::downgrade(self);
        let watcher_cancel = cancel;
        tokio::spawn(async move {
            let mut last_sig = String::new();
            let mut tick = tokio::time::interval(std::time::Duration::from_secs(3));
            tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
            loop {
                tokio::select! {
                    _ = watcher_cancel.cancelled() => break,
                    _ = tick.tick() => {
                        let Some(eng) = watcher_eng.upgrade() else { break };
                        let adapters = list_ranked_adapters();
                        let selected = eng.config.read().unwrap().selected_bind_ip.clone();
                        let primary = primary_lan_ip(selected.as_deref());
                        let mut sig = primary.clone();
                        for a in &adapters {
                            sig.push('|');
                            sig.push_str(&a.ip);
                        }
                        if last_sig.is_empty() {
                            last_sig = sig;
                            continue;
                        }
                        if sig != last_sig {
                            last_sig = sig;
                            let qr_pairing = eng.qr_pairing_json();
                            let _ = eng.events_tx.send(EngineEvent::NetworkChanged {
                                primary_ip: primary,
                                adapters,
                                qr_pairing,
                            });
                            if eng.web_share.read().unwrap().is_some() {
                                let snap = eng.web_share_snapshot();
                                let _ = eng.events_tx.send(EngineEvent::WebShareChanged { state: snap });
                            }
                            eng.discovery.trigger_refresh();
                        }
                    }
                }
            }
        });

        Ok(local_addr.port())
    }

    pub fn shutdown(&self) {
        self.discovery.stop();
        if let Some(c) = self.app_server_cancel.write().unwrap().take() {
            c.cancel();
        }
        self.stop_web_share();
    }

    // ---------------- Web Share ----------------

    pub fn web_share_snapshot(&self) -> WebShareStateSnapshot {
        let cfg = self.config.read().unwrap().clone();
        let active = self.web_share.read().unwrap();
        let live_ip = primary_lan_ip(cfg.selected_bind_ip.as_deref());
        let (running, bind_ip, port, use_https) = match active.as_ref() {
            Some(h) => (
                true,
                h.pinned_bind_ip.clone().unwrap_or(live_ip),
                h.port,
                h.use_https,
            ),
            None => (false, live_ip, cfg.web_share_port, cfg.web_share_https),
        };
        let scheme = if use_https { "https" } else { "http" };
        let url = format!("{scheme}://{bind_ip}:{port}");

        WebShareStateSnapshot {
            running,
            bind_ip,
            port,
            url,
            pin: self.sessions.current_pin(),
            require_pin: cfg.require_pin,
            use_https,
            mode: cfg.web_share_mode,
            connected_clients: self.sessions.list_web_clients(),
            shared_files: self
                .sessions
                .list_web_shared_files()
                .into_iter()
                .map(|f| f.meta)
                .collect(),
            messages: self.sessions.list_web_messages(),
        }
    }

    pub async fn start_web_share(
        self: &Arc<Self>,
        bind_ip_override: Option<String>,
        port_override: Option<u16>,
    ) -> Result<WebShareStateSnapshot> {
        // Silently cancel any prior listener without emitting a spurious Stopped event
        // (avoids Android foreground-service start/stop race).
        self.stop_web_share_internal(false);

        let cfg = self.config.read().unwrap().clone();
        let pinned_ip = bind_ip_override
            .clone()
            .filter(|s| !s.trim().is_empty() && s != "0.0.0.0");
        let port = port_override.unwrap_or(cfg.web_share_port);

        let bind_ip_addr = match pinned_ip.as_deref() {
            Some(ip_s) => ip_s.parse::<IpAddr>()?,
            None => IpAddr::V4(Ipv4Addr::UNSPECIFIED),
        };

        let cancel = CancellationToken::new();
        let eng_for_snap = Arc::downgrade(self);
        let ctx = ServerContext {
            config: Arc::clone(&self.config),
            identity: Arc::clone(&self.identity),
            store: Arc::clone(&self.store),
            sessions: Arc::clone(&self.sessions),
            events_tx: self.events_tx.clone(),
            is_web_share_listener: true,
            web_share_snapshot_cb: Arc::new(move || {
                eng_for_snap
                    .upgrade()
                    .map(|e| e.web_share_snapshot())
                    .unwrap_or_else(empty_web_share_snapshot)
            }),
        };

        let router = build_router(ctx);
        let tls_cfg = if cfg.web_share_https {
            Some(Arc::clone(&self.identity.server_config))
        } else {
            None
        };

        let local_addr =
            spawn_listener_with_fallback(bind_ip_addr, port, router, tls_cfg, cancel.clone())
                .await?;
        *self.web_share.write().unwrap() = Some(WebShareHandle {
            cancel,
            pinned_bind_ip: pinned_ip,
            port: local_addr.port(),
            use_https: cfg.web_share_https,
        });

        let snap = self.web_share_snapshot();
        let _ = self
            .events_tx
            .send(EngineEvent::WebShareChanged { state: snap.clone() });
        Ok(snap)
    }

    pub fn stop_web_share(&self) -> WebShareStateSnapshot {
        self.stop_web_share_internal(true)
    }

    fn stop_web_share_internal(&self, emit_event: bool) -> WebShareStateSnapshot {
        if let Some(handle) = self.web_share.write().unwrap().take() {
            handle.cancel.cancel();
        }
        self.sessions.close_all_web_sessions("Web Share stopped");
        if emit_event {
            self.sessions.clear_web_messages();
        }
        let snap = self.web_share_snapshot();
        if emit_event {
            let _ = self
                .events_tx
                .send(EngineEvent::WebShareChanged { state: snap.clone() });
        }
        snap
    }

    pub fn set_web_share_mode(&self, mode: WebShareMode) -> Result<WebShareStateSnapshot> {
        {
            let mut cfg = self.config.write().unwrap();
            cfg.web_share_mode = mode;
            self.store.save_config(&cfg)?;
        }
        self.sessions.broadcast_web_mode(mode);
        let snap = self.web_share_snapshot();
        let _ = self
            .events_tx
            .send(EngineEvent::WebShareChanged { state: snap.clone() });
        Ok(snap)
    }

    pub fn regenerate_web_pin(&self) -> WebShareStateSnapshot {
        let _ = self.sessions.regenerate_pin();
        let snap = self.web_share_snapshot();
        let _ = self
            .events_tx
            .send(EngineEvent::WebShareChanged { state: snap.clone() });
        snap
    }

    pub fn kick_web_client(&self, session_id: &str) -> WebShareStateSnapshot {
        self.sessions.close_session(session_id, "Removed by host");
        let _ = self.events_tx.send(EngineEvent::SessionClosed {
            session_id: session_id.to_string(),
            reason: "Removed by host".to_string(),
        });
        let snap = self.web_share_snapshot();
        let _ = self
            .events_tx
            .send(EngineEvent::WebShareChanged { state: snap.clone() });
        snap
    }

    pub fn share_paths_on_web(&self, paths: Vec<PathBuf>) -> Result<WebShareStateSnapshot> {
        let offered = build_offered_files_from_paths(&paths)?;
        let alias = self.config.read().unwrap().alias.clone();
        self.sessions.add_web_shared_files(offered, &alias);
        let snap = self.web_share_snapshot();
        let _ = self
            .events_tx
            .send(EngineEvent::WebShareChanged { state: snap.clone() });
        Ok(snap)
    }

    pub fn remove_web_shared_file(&self, file_id: &str) -> WebShareStateSnapshot {
        self.sessions.remove_web_shared_file(file_id);
        let snap = self.web_share_snapshot();
        let _ = self
            .events_tx
            .send(EngineEvent::WebShareChanged { state: snap.clone() });
        snap
    }

    pub fn send_text_on_web(&self, content: String) -> Result<TextMessageItem> {
        let text = content.trim().to_string();
        if text.is_empty() {
            return Err(anyhow!("empty text"));
        }
        let alias = self.config.read().unwrap().alias.clone();
        let msg = TextMessageItem {
            message_id: uuid::Uuid::new_v4().to_string(),
            session_id: "web_broadcast".to_string(),
            sender_alias: alias,
            direction: TransferDirection::Outgoing,
            is_url: is_likely_url(&text),
            content: text,
            created_at_ms: chrono::Utc::now().timestamp_millis(),
        };
        self.sessions.push_web_host_message(msg.clone());
        let snap = self.web_share_snapshot();
        let _ = self
            .events_tx
            .send(EngineEvent::WebShareChanged { state: snap });
        Ok(msg)
    }

    // ---------------- Bidirectional Peer Sessions ----------------

    fn client_context(&self) -> Arc<ClientContext> {
        Arc::new(ClientContext {
            config: Arc::clone(&self.config),
            store: Arc::clone(&self.store),
            sessions: Arc::clone(&self.sessions),
            events_tx: self.events_tx.clone(),
            self_device: self.device_info(),
        })
    }

    pub async fn connect_to_peer(
        &self,
        ip: String,
        port: u16,
        pinned_fp: Option<String>,
        summary: Option<BatchSummary>,
    ) -> Result<ActiveSessionSnapshot> {
        let use_tls = self.config.read().unwrap().tls_enabled;
        connect_bidirectional_session(
            self.client_context(),
            ip,
            port,
            use_tls,
            pinned_fp,
            None,
            summary,
        )
        .await
    }

    pub fn respond_to_incoming_session(
        &self,
        session_id: &str,
        accept: bool,
    ) -> Option<ActiveSessionSnapshot> {
        let snap = self.sessions.approve_session(session_id, accept);
        if let Some(ref s) = snap {
            if accept {
                let _ = self
                    .events_tx
                    .send(EngineEvent::SessionUpdated { session: s.clone() });
            } else {
                let _ = self.events_tx.send(EngineEvent::SessionClosed {
                    session_id: session_id.to_string(),
                    reason: "Declined".to_string(),
                });
            }
        }
        snap
    }

    /// Send files or entire folders inside an intact bidirectional session — works identically
    /// whether this device initiated the session (Client -> Host push) OR accepted it (Host -> Client offer + pull)!
    pub async fn send_paths_in_session(&self, session_id: &str, paths: Vec<PathBuf>) -> Result<()> {
        let is_host = self
            .sessions
            .with_session(session_id, |s| s.is_host)
            .ok_or_else(|| anyhow!("session {session_id} not found"))?;
        let offered = build_offered_files_from_paths(&paths)?;

        if is_host {
            let my_alias = self.config.read().unwrap().alias.clone();
            self.sessions.with_session_mut(session_id, |s| {
                for f in &offered {
                    s.offered_files.insert(f.meta.file_id.clone(), f.clone());
                    let _ = s.sse_tx.send(SessionSseEvent::ItemOffered {
                        session_id: s.session_id.clone(),
                        sender_alias: my_alias.clone(),
                        item: f.meta.clone(),
                        download_url: format!(
                            "/api/v1/sessions/{}/files/{}",
                            s.session_id, f.meta.file_id
                        ),
                    });
                }
            });
            if let Some(snap) = self.sessions.get_snapshot(session_id) {
                let _ = self
                    .events_tx
                    .send(EngineEvent::SessionUpdated { session: snap });
            }
            Ok(())
        } else {
            let jobs = offered
                .into_iter()
                .map(|o| OutgoingFileJob {
                    meta: o.meta,
                    source: o.source,
                })
                .collect();
            push_files_to_host(self.client_context(), session_id, jobs).await
        }
    }

    /// Zero-copy Android SAF FD sending inside an active bidirectional session.
    #[cfg(unix)]
    pub async fn send_raw_fd_in_session(
        &self,
        session_id: &str,
        fd: i32,
        file_name: String,
        relative_path: Option<String>,
        size_bytes: u64,
    ) -> Result<()> {
        let is_host = self
            .sessions
            .with_session(session_id, |s| s.is_host)
            .ok_or_else(|| anyhow!("session {session_id} not found"))?;

        let meta = FileOfferItem {
            file_id: format!("fd_{}", uuid::Uuid::new_v4().simple()),
            name: file_name.clone(),
            relative_path,
            size_bytes,
            mime_type: Some(
                mime_guess::from_path(&file_name)
                    .first_or_octet_stream()
                    .to_string(),
            ),
            resume_key: None,
        };
        let source = FileSource::RawFd {
            fd,
            name: file_name,
            size: size_bytes,
        };

        if is_host {
            let my_alias = self.config.read().unwrap().alias.clone();
            self.sessions.with_session_mut(session_id, |s| {
                s.offered_files.insert(
                    meta.file_id.clone(),
                    OfferedLocalFile {
                        meta: meta.clone(),
                        source,
                    },
                );
                let _ = s.sse_tx.send(SessionSseEvent::ItemOffered {
                    session_id: s.session_id.clone(),
                    sender_alias: my_alias,
                    item: meta.clone(),
                    download_url: format!("/api/v1/sessions/{}/files/{}", s.session_id, meta.file_id),
                });
            });
            Ok(())
        } else {
            push_files_to_host(
                self.client_context(),
                session_id,
                vec![OutgoingFileJob { meta, source }],
            )
            .await
        }
    }

    /// Send text or link in either direction over an intact session!
    pub async fn send_text_in_session(&self, session_id: &str, content: String) -> Result<TextMessageItem> {
        let text = content.trim().to_string();
        if text.is_empty() {
            return Err(anyhow!("empty message"));
        }
        let (is_host, peer_alias, peer_os) = self
            .sessions
            .with_session(session_id, |s| (s.is_host, s.peer_alias.clone(), s.peer_os))
            .ok_or_else(|| anyhow!("session {session_id} not found"))?;

        if is_host {
            let my_alias = self.config.read().unwrap().alias.clone();
            let msg = TextMessageItem {
                message_id: uuid::Uuid::new_v4().to_string(),
                session_id: session_id.to_string(),
                sender_alias: my_alias,
                direction: TransferDirection::Outgoing,
                is_url: is_likely_url(&text),
                content: text.clone(),
                created_at_ms: chrono::Utc::now().timestamp_millis(),
            };
            self.sessions.with_session_mut(session_id, |s| {
                s.messages.push(msg.clone());
                let _ = s
                    .sse_tx
                    .send(SessionSseEvent::TextReceived { message: msg.clone() });
            });
            let hist = HistoryItem {
                id: msg.message_id.clone(),
                session_id: session_id.to_string(),
                peer_alias,
                peer_os,
                kind: HistoryKind::Text,
                title: text.chars().take(80).collect(),
                saved_path: None,
                text_content: Some(text.clone()),
                size_bytes: text.len() as u64,
                direction: TransferDirection::Outgoing,
                status: TransferStatus::Completed,
                category: FileCategory::Other,
                blake3_hex: None,
                created_at_ms: msg.created_at_ms,
            };
            let _ = self.store.insert_history(&hist);
            let _ = self.events_tx.send(EngineEvent::HistoryChanged);
            Ok(msg)
        } else {
            send_text_to_host(self.client_context(), session_id, text).await
        }
    }

    pub async fn disconnect_session(&self, session_id: &str) -> Result<()> {
        let is_host = self
            .sessions
            .with_session(session_id, |s| s.is_host)
            .unwrap_or(true);
        if !is_host {
            let _ = disconnect_remote(self.client_context(), session_id).await;
        }
        self.sessions.close_session(session_id, "Disconnected");
        let _ = self.events_tx.send(EngineEvent::SessionClosed {
            session_id: session_id.to_string(),
            reason: "Disconnected".to_string(),
        });
        Ok(())
    }

    pub fn list_active_sessions(&self) -> Vec<ActiveSessionSnapshot> {
        self.sessions.list_sessions()
    }

    // ---------------- Transfers, Settings, Discovery & History ----------------

    pub fn pause_transfer(&self, transfer_id: &str) -> bool {
        self.sessions.pause_transfer(transfer_id)
    }

    pub fn resume_transfer(&self, transfer_id: &str) -> bool {
        self.sessions.resume_transfer(transfer_id)
    }

    pub fn cancel_transfer(&self, transfer_id: &str) -> bool {
        self.sessions.cancel_transfer(transfer_id)
    }

    pub fn list_peers(&self) -> Vec<DiscoveredPeer> {
        self.discovery.list_peers()
    }

    pub fn trigger_discovery_refresh(&self) {
        self.discovery.trigger_refresh();
    }

    pub fn upsert_native_discovered_peer(&self, peer: DiscoveredPeer) {
        self.discovery.upsert_peer(peer);
    }

    pub fn remove_native_discovered_peer(&self, device_id: &str) {
        self.discovery.remove_peer(device_id);
    }

    pub fn list_adapters(&self) -> Vec<NetworkAdapterInfo> {
        list_ranked_adapters()
    }

    pub fn primary_ip(&self) -> String {
        primary_lan_ip(self.config.read().unwrap().selected_bind_ip.as_deref())
    }

    pub fn update_settings(
        &self,
        alias: Option<String>,
        save_dir: Option<PathBuf>,
        organize_by_type: Option<bool>,
        receive_mode: Option<ReceiveMode>,
        app_port: Option<u16>,
        web_share_port: Option<u16>,
        tls_enabled: Option<bool>,
        require_pin: Option<bool>,
        web_share_https: Option<bool>,
        selected_bind_ip: Option<Option<String>>,
    ) -> Result<EngineConfig> {
        let mut cfg = self.config.write().unwrap();
        if let Some(a) = alias {
            let trimmed = a.trim();
            if !trimmed.is_empty() {
                cfg.alias = trimmed.to_string();
            }
        }
        if let Some(dir) = save_dir {
            let _ = std::fs::create_dir_all(&dir);
            cfg.save_dir = dir;
        }
        if let Some(org) = organize_by_type {
            cfg.organize_by_type = org;
        }
        if let Some(rm) = receive_mode {
            cfg.receive_mode = rm;
        }
        if let Some(p) = app_port {
            cfg.app_port = p;
        }
        if let Some(p) = web_share_port {
            cfg.web_share_port = p;
        }
        if let Some(t) = tls_enabled {
            cfg.tls_enabled = t;
        }
        if let Some(rp) = require_pin {
            cfg.require_pin = rp;
        }
        if let Some(wh) = web_share_https {
            cfg.web_share_https = wh;
        }
        if let Some(ip) = selected_bind_ip {
            cfg.selected_bind_ip = ip;
        }
        self.store.save_config(&cfg)?;
        Ok(cfg.clone())
    }

    pub fn list_history(
        &self,
        limit: u32,
        filter_kind: Option<HistoryKind>,
        query: Option<&str>,
    ) -> Result<Vec<HistoryItem>> {
        self.store.list_history(limit, filter_kind, query)
    }

    pub fn delete_history_item(&self, id: &str) -> Result<()> {
        self.store.delete_history_item(id)?;
        let _ = self.events_tx.send(EngineEvent::HistoryChanged);
        Ok(())
    }

    pub fn clear_history(&self) -> Result<()> {
        self.store.clear_history()?;
        let _ = self.events_tx.send(EngineEvent::HistoryChanged);
        Ok(())
    }

    pub async fn run_diagnostics(&self) -> DiagnosticsReport {
        let cfg = self.config.read().unwrap().clone();
        let adapters = list_ranked_adapters();
        let has_non_virtual = adapters.iter().any(|a| !a.is_loopback && !a.is_virtual);
        let local_ip = primary_lan_ip(cfg.selected_bind_ip.as_deref());
        let port = *self.app_bound_port.read().unwrap();
        let reachable = probe_peer_info("127.0.0.1", port, cfg.tls_enabled)
            .await
            .is_some();
        let free_disk_bytes = available_disk_bytes(&cfg.save_dir);

        let (status_summary, fix_hint) = if !has_non_virtual {
            (
                "No active Wi-Fi or Ethernet LAN detected".to_string(),
                Some("Connect both devices to the same Wi-Fi or start a mobile hotspot.".to_string()),
            )
        } else if !reachable {
            (
                "Local transfer listener is unreachable".to_string(),
                Some("Allow this app through your OS firewall or restart Receive.".to_string()),
            )
        } else {
            (
                format!("Ready on {local_ip}:{port}"),
                Some(
                    "If nearby devices don't appear, router AP isolation may be active — use QR/Manual IP or a hotspot."
                        .to_string(),
                ),
            )
        };

        DiagnosticsReport {
            local_ip,
            app_port: port,
            app_server_reachable_locally: reachable,
            adapter_count: adapters.len(),
            has_non_virtual_lan: has_non_virtual,
            free_disk_bytes,
            status_summary,
            fix_hint,
        }
    }
}

fn build_offered_files_from_paths(paths: &[PathBuf]) -> Result<Vec<OfferedLocalFile>> {
    let mut out = Vec::new();
    for raw_path in paths {
        let (actual_path, custom_name) = if let Some(s) = raw_path.to_str() {
            if let Some((p, display)) = s.split_once('\t') {
                let trimmed = display.trim();
                let name_opt = if trimmed.is_empty() {
                    None
                } else {
                    Some(trimmed.to_string())
                };
                (PathBuf::from(p), name_opt)
            } else {
                (raw_path.clone(), None)
            }
        } else {
            (raw_path.clone(), None)
        };

        let meta = std::fs::metadata(&actual_path)?;
        if meta.is_dir() {
            for (file_path, rel, size) in collect_folder_files(&actual_path)? {
                out.push(make_offered_file(&file_path, Some(rel), size, None));
            }
        } else if meta.is_file() {
            out.push(make_offered_file(
                &actual_path,
                None,
                meta.len(),
                custom_name,
            ));
        }
    }
    Ok(out)
}

fn make_offered_file(
    path: &Path,
    relative_path: Option<String>,
    size_bytes: u64,
    display_name: Option<String>,
) -> OfferedLocalFile {
    let mime = match display_name.as_deref() {
        Some(dn) if !dn.is_empty() => mime_guess::from_path(dn),
        _ => mime_guess::from_path(path),
    }
    .first_or_octet_stream()
    .to_string();
    let name = display_name
        .filter(|n| !n.is_empty())
        .unwrap_or_else(|| {
            path.file_name()
                .and_then(|s| s.to_str())
                .unwrap_or("file")
                .to_string()
        });
    OfferedLocalFile {
        meta: FileOfferItem {
            file_id: format!("f_{}", uuid::Uuid::new_v4().simple()),
            name,
            relative_path,
            size_bytes,
            mime_type: Some(mime),
            resume_key: None,
        },
        source: FileSource::Path(path.to_path_buf()),
    }
}

fn empty_web_share_snapshot() -> WebShareStateSnapshot {
    WebShareStateSnapshot {
        running: false,
        bind_ip: "127.0.0.1".to_string(),
        port: DEFAULT_WEB_SHARE_PORT,
        url: format!("http://127.0.0.1:{DEFAULT_WEB_SHARE_PORT}"),
        pin: "0000".to_string(),
        require_pin: true,
        use_https: false,
        mode: WebShareMode::TwoWay,
        connected_clients: Vec::new(),
        shared_files: Vec::new(),
        messages: Vec::new(),
    }
}

/// Try binding `desired_port`; if occupied (e.g. another app owns it), automatically
/// probe nearby fallback ports before falling back to an OS-assigned port (`0`).
async fn spawn_listener_with_fallback(
    ip: IpAddr,
    desired_port: u16,
    router: axum::Router,
    tls_cfg: Option<Arc<rustls::ServerConfig>>,
    cancel: CancellationToken,
) -> Result<SocketAddr> {
    let mut candidates = vec![desired_port];
    if desired_port != 0 {
        for offset in [10u16, 20, 30, 40] {
            if let Some(p) = desired_port.checked_add(offset) {
                candidates.push(p);
            }
        }
        candidates.push(0);
    }

    let mut last_err = None;
    for port in candidates {
        match spawn_listener(
            SocketAddr::new(ip, port),
            router.clone(),
            tls_cfg.clone(),
            cancel.clone(),
        )
        .await
        {
            Ok(addr) => return Ok(addr),
            Err(e) => last_err = Some(e),
        }
    }
    Err(last_err.unwrap_or_else(|| anyhow!("Failed to bind local listener")))
}
