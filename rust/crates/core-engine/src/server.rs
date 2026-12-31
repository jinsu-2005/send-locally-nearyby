use std::collections::HashMap;
use std::convert::Infallible;
use std::net::SocketAddr;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, RwLock};
use std::time::{Duration, Instant};

use anyhow::Result;
use axum::body::Body;
use axum::extract::{ConnectInfo, DefaultBodyLimit, Path as AxumPath, Query, Request, State};
use axum::http::{header, HeaderMap, HeaderValue, StatusCode};
use axum::response::sse::{Event, KeepAlive, Sse};
use axum::response::{IntoResponse, Response};
use axum::routing::{delete, get, post, put};
use axum::{Json, Router};
use bytes::Bytes;
use futures_util::StreamExt;
use hyper_util::rt::TokioIo;
use hyper_util::server::conn::auto::Builder as AutoConnBuilder;
use percent_encoding::{percent_decode_str, utf8_percent_encode, NON_ALPHANUMERIC};
use serde::{Deserialize, Serialize};
use tokio::sync::{broadcast, oneshot};
use tokio_rustls::TlsAcceptor;
use tokio_stream::wrappers::ReceiverStream;
use tokio_util::sync::CancellationToken;
use tower::Service;
use tracing::{debug, warn};

use core_protocol::brand::{APP_NAME, PROTOCOL_VERSION};
use core_protocol::categorizer::resolve_target_path;
use core_protocol::sanitizer::unique_path;
use core_protocol::types::{
    derive_verification_code, is_likely_url, DeviceInfo, DeviceOs, FileCategory, FileOfferDecision,
    FileOfferItem, HistoryItem, HistoryKind, OfferBatchRequest, OfferBatchResponse, ReceiveMode,
    SendTextRequest, SessionApprovalState, SessionConnectRequest, SessionConnectResponse,
    SessionSseEvent, TextMessageItem, TransferDirection, TransferProgressEvent, TransferStatus,
    VerifyFileRequest, VerifyFileResponse, WebShareMode,
};
use core_protocol::zip_stream::Zip64StoreWriter;

use crate::config::EngineConfig;
use crate::crypto::DeviceTlsIdentity;
use crate::io_pipeline::{
    available_disk_bytes, spawn_file_reader_opts, spawn_file_writer, TransferControl,
    STREAM_CHUNK_SIZE,
};
use crate::network::{bind_tuned_listener, tune_accepted_stream};
use crate::session::{
    EngineEvent, IncomingFileReservation, OfferedLocalFile, PeerSession, PinError,
    SharedSessionRegistry,
};
use crate::storage::{PartialTransferRecord, StateStore};
use crate::web_assets::serve_asset;

#[derive(Clone)]
pub struct ServerContext {
    pub config: Arc<RwLock<EngineConfig>>,
    pub identity: Arc<DeviceTlsIdentity>,
    pub store: Arc<StateStore>,
    pub sessions: SharedSessionRegistry,
    pub events_tx: broadcast::Sender<EngineEvent>,
    pub is_web_share_listener: bool,
    pub web_share_snapshot_cb: Arc<dyn Fn() -> crate::session::WebShareStateSnapshot + Send + Sync>,
}

impl ServerContext {
    pub fn device_info(&self) -> DeviceInfo {
        let cfg = self.config.read().unwrap().clone();
        DeviceInfo {
            device_id: cfg.device_id,
            alias: cfg.alias,
            os: DeviceOs::current(),
            protocol_version: PROTOCOL_VERSION.to_string(),
            app_port: cfg.app_port,
            cert_fingerprint_sha256: self.identity.fingerprint_sha256.clone(),
        }
    }

    fn emit_web_share_changed(&self) {
        if self.is_web_share_listener {
            let snap = (self.web_share_snapshot_cb)();
            let _ = self
                .events_tx
                .send(EngineEvent::WebShareChanged { state: snap });
        }
    }
}

pub fn build_router(ctx: ServerContext) -> Router {
    let is_web = ctx.is_web_share_listener;
    let api = Router::new()
        .route("/api/v1/info", get(handle_info))
        .route("/api/v1/web/status", get(handle_web_status))
        .route("/api/v1/web/auth", post(handle_web_auth))
        .route("/api/v1/sessions/connect", post(handle_session_connect))
        .route("/api/v1/sessions/{sid}/resume", get(handle_session_resume))
        .route("/api/v1/sessions/{sid}/events", get(handle_session_events))
        .route("/api/v1/sessions/{sid}/offers", post(handle_session_offers))
        .route(
            "/api/v1/sessions/{sid}/files/{fid}",
            put(handle_file_upload)
                .get(handle_file_download)
                .layer(DefaultBodyLimit::disable()),
        )
        .route(
            "/api/v1/sessions/{sid}/files/{fid}/verify",
            post(handle_file_verify),
        )
        .route(
            "/api/v1/sessions/{sid}/archive.zip",
            get(handle_archive_zip),
        )
        .route(
            "/api/v1/sessions/{sid}/messages",
            post(handle_session_message),
        )
        .route(
            "/api/v1/sessions/{sid}",
            delete(handle_session_disconnect),
        )
        .route(
            "/api/v1/sessions/{sid}/leave",
            post(handle_session_leave),
        )
        .with_state(ctx);

    if is_web {
        api.fallback(get(handle_static_asset))
    } else {
        api
    }
}

/// Start an HTTP/1.1 listener (with optional TLS 1.3 via `rustls`) bound to `bind_addr`.
pub async fn spawn_listener(
    bind_addr: SocketAddr,
    router: Router,
    tls_config: Option<Arc<rustls::ServerConfig>>,
    cancel: CancellationToken,
) -> Result<SocketAddr> {
    let listener = bind_tuned_listener(bind_addr)?;
    let local_addr = listener.local_addr()?;
    let tls_acceptor = tls_config.map(TlsAcceptor::from);

    tokio::spawn(async move {
        loop {
            tokio::select! {
                _ = cancel.cancelled() => break,
                accepted = listener.accept() => {
                    let (stream, remote_addr) = match accepted {
                        Ok(pair) => pair,
                        Err(e) => {
                            debug!("accept error on {local_addr}: {e}");
                            continue;
                        }
                    };
                    tune_accepted_stream(&stream);
                    let router_clone = router.clone();
                    let acceptor = tls_acceptor.clone();
                    let conn_cancel = cancel.clone();

                    tokio::spawn(async move {
                        let tower_svc = router_clone.into_service();
                        let hyper_svc = hyper::service::service_fn(move |mut req: hyper::Request<hyper::body::Incoming>| {
                            req.extensions_mut().insert(ConnectInfo(remote_addr));
                            let mut svc = tower_svc.clone();
                            async move {
                                let res = svc.call(req).await;
                                res
                            }
                        });

                        let mut builder = AutoConnBuilder::new(hyper_util::rt::TokioExecutor::new());
                        builder.http1().keep_alive(true).writev(true);

                        if let Some(acc) = acceptor {
                            match acc.accept(stream).await {
                                Ok(tls_stream) => {
                                    let io = TokioIo::new(tls_stream);
                                    let conn = builder.serve_connection(io, hyper_svc);
                                    tokio::select! {
                                        _ = conn_cancel.cancelled() => {}
                                        res = conn => {
                                            if let Err(e) = res {
                                                debug!("tls http conn ended ({remote_addr}): {e}");
                                            }
                                        }
                                    }
                                }
                                Err(e) => {
                                    debug!("tls handshake failed ({remote_addr}): {e}");
                                }
                            }
                        } else {
                            let io = TokioIo::new(stream);
                            let conn = builder.serve_connection(io, hyper_svc);
                            tokio::select! {
                                _ = conn_cancel.cancelled() => {}
                                res = conn => {
                                    if let Err(e) = res {
                                        debug!("http conn ended ({remote_addr}): {e}");
                                    }
                                }
                            }
                        }
                    });
                }
            }
        }
    });

    Ok(local_addr)
}

// ---------------- Handlers ----------------

async fn handle_static_asset(req: Request) -> Response {
    serve_asset(req.uri().path())
}

async fn handle_info(State(ctx): State<ServerContext>) -> Json<DeviceInfo> {
    Json(ctx.device_info())
}

#[derive(Serialize)]
struct WebStatusResponse {
    app_name: &'static str,
    host_alias: String,
    require_pin: bool,
    mode: WebShareMode,
}

async fn handle_web_status(State(ctx): State<ServerContext>) -> Json<WebStatusResponse> {
    let cfg = ctx.config.read().unwrap().clone();
    Json(WebStatusResponse {
        app_name: APP_NAME,
        host_alias: cfg.alias,
        require_pin: cfg.require_pin,
        mode: cfg.web_share_mode,
    })
}

#[derive(Deserialize)]
struct WebAuthRequest {
    #[serde(default)]
    pin: String,
    #[serde(default)]
    guest_alias: Option<String>,
}

#[derive(Serialize)]
struct WebAuthResponse {
    session_id: String,
    session_token: String,
    host_alias: String,
    mode: WebShareMode,
    shared_files: Vec<FileOfferItem>,
    messages: Vec<TextMessageItem>,
}

async fn handle_web_auth(
    State(ctx): State<ServerContext>,
    ConnectInfo(remote): ConnectInfo<SocketAddr>,
    Json(req): Json<WebAuthRequest>,
) -> Response {
    if !ctx.is_web_share_listener {
        return json_err(StatusCode::FORBIDDEN, "Web Share is disabled on this port");
    }

    let cfg = ctx.config.read().unwrap().clone();
    if let Err(err) = ctx
        .sessions
        .verify_web_pin(remote.ip(), &req.pin, cfg.require_pin)
    {
        return match err {
            PinError::Invalid => json_err(StatusCode::UNAUTHORIZED, "Invalid PIN"),
            PinError::RateLimited(secs) => json_err(
                StatusCode::TOO_MANY_REQUESTS,
                &format!("Too many attempts. Wait {secs}s."),
            ),
        };
    }

    let session_id = format!("web_{}", uuid::Uuid::new_v4().simple());
    let token = crate::session::generate_session_token();
    let (sse_tx, _) = broadcast::channel(128);
    let shared_files = ctx.sessions.list_web_shared_files();
    let shared_map: HashMap<String, OfferedLocalFile> = shared_files
        .iter()
        .map(|f| (f.meta.file_id.clone(), f.clone()))
        .collect();
    let messages = ctx.sessions.list_web_messages();

    let guest_alias = req
        .guest_alias
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| format!("Browser ({})", remote.ip()));

    let session = PeerSession {
        session_id: session_id.clone(),
        is_host: true,
        is_web_client: true,
        peer_device_id: format!("web-{}", remote.ip()),
        peer_alias: guest_alias,
        peer_os: DeviceOs::Web,
        peer_ip: remote.ip().to_string(),
        peer_port: remote.port(),
        peer_fingerprint: None,
        verification_code: ctx.sessions.current_pin(),
        token: token.clone(),
        approval_state: SessionApprovalState::Accepted,
        connected_at_ms: chrono::Utc::now().timestamp_millis(),
        sse_tx,
        offered_files: shared_map,
        incoming_files: HashMap::new(),
        messages: messages.clone(),
        approval_waiter: None,
    };

    let snap = ctx.sessions.insert_session(session);
    let _ = ctx
        .events_tx
        .send(EngineEvent::SessionUpdated { session: snap });
    ctx.emit_web_share_changed();

    let payload = WebAuthResponse {
        session_id,
        session_token: token.clone(),
        host_alias: cfg.alias,
        mode: cfg.web_share_mode,
        shared_files: shared_files.into_iter().map(|f| f.meta).collect(),
        messages,
    };

    let cookie = format!("ls_token={token}; HttpOnly; SameSite=Strict; Path=/");
    let mut res = (StatusCode::OK, Json(payload)).into_response();
    if let Ok(val) = HeaderValue::from_str(&cookie) {
        res.headers_mut().insert(header::SET_COOKIE, val);
    }
    res
}

async fn handle_session_connect(
    State(ctx): State<ServerContext>,
    ConnectInfo(remote): ConnectInfo<SocketAddr>,
    Json(req): Json<SessionConnectRequest>,
) -> Response {
    let cfg = ctx.config.read().unwrap().clone();
    if cfg.receive_mode == ReceiveMode::Off {
        return json_err(StatusCode::FORBIDDEN, "Receiver is set to Off");
    }

    // Track peer identity via TOFU; emit warning if known device fingerprint changed!
    if !req.client_device.cert_fingerprint_sha256.is_empty() {
        if let Ok(false) = ctx.store.upsert_trusted_peer(
            &req.client_device.device_id,
            &req.client_device.alias,
            &req.client_device.cert_fingerprint_sha256,
        ) {
            let _ = ctx.events_tx.send(EngineEvent::Warning {
                message: format!(
                    "Security notice: {} presented a changed certificate fingerprint.",
                    req.client_device.alias
                ),
            });
        }
    }

    let free_disk = available_disk_bytes(&cfg.save_dir);
    let host_info = ctx.device_info();
    let verification_code = derive_verification_code(
        &host_info.cert_fingerprint_sha256,
        &req.client_device.cert_fingerprint_sha256,
    );

    let session_id = format!("sess_{}", uuid::Uuid::new_v4().simple());
    let token = crate::session::generate_session_token();
    let (sse_tx, _) = broadcast::channel(128);

    let auto_accept = cfg.receive_mode == ReceiveMode::AutoSave;
    let (approval_tx, approval_rx) = if auto_accept {
        (None, None)
    } else {
        let (tx, rx) = oneshot::channel();
        (Some(tx), Some(rx))
    };

    let session = PeerSession {
        session_id: session_id.clone(),
        is_host: true,
        is_web_client: req.is_web_client,
        peer_device_id: req.client_device.device_id.clone(),
        peer_alias: req.client_device.alias.clone(),
        peer_os: req.client_device.os,
        peer_ip: remote.ip().to_string(),
        peer_port: req.client_device.app_port,
        peer_fingerprint: Some(req.client_device.cert_fingerprint_sha256.clone()),
        verification_code: verification_code.clone(),
        token: token.clone(),
        approval_state: if auto_accept {
            SessionApprovalState::Accepted
        } else {
            SessionApprovalState::PendingApproval
        },
        connected_at_ms: chrono::Utc::now().timestamp_millis(),
        sse_tx,
        offered_files: HashMap::new(),
        incoming_files: HashMap::new(),
        messages: Vec::new(),
        approval_waiter: approval_tx,
    };

    let snap = ctx.sessions.insert_session(session);

    if auto_accept {
        let _ = ctx
            .events_tx
            .send(EngineEvent::SessionUpdated { session: snap });
        return (
            StatusCode::OK,
            Json(SessionConnectResponse {
                session_id,
                status: SessionApprovalState::Accepted,
                session_token: Some(token),
                host_device: host_info,
                verification_code,
                web_share_mode: None,
                free_disk_bytes: free_disk,
            }),
        )
            .into_response();
    }

    // Emit incoming approval prompt to Flutter UI and await user Accept/Decline (up to 60s).
    let summary = req.requested_items_summary;
    let _ = ctx.events_tx.send(EngineEvent::IncomingSessionRequest {
        session_id: session_id.clone(),
        peer_alias: req.client_device.alias.clone(),
        peer_os: req.client_device.os,
        peer_ip: remote.ip().to_string(),
        verification_code: verification_code.clone(),
        item_count: summary.as_ref().map(|s| s.item_count).unwrap_or(0),
        total_bytes: summary.as_ref().map(|s| s.total_bytes).unwrap_or(0),
        preview_names: summary
            .map(|s| s.preview_names)
            .unwrap_or_default(),
        free_disk_bytes: free_disk,
    });

    let accepted = match approval_rx {
        Some(rx) => tokio::time::timeout(Duration::from_secs(60), rx)
            .await
            .ok()
            .and_then(|r| r.ok())
            .unwrap_or(false),
        None => false,
    };

    if accepted {
        if let Some(updated) = ctx.sessions.get_snapshot(&session_id) {
            let _ = ctx
                .events_tx
                .send(EngineEvent::SessionUpdated { session: updated });
        }
        (
            StatusCode::OK,
            Json(SessionConnectResponse {
                session_id,
                status: SessionApprovalState::Accepted,
                session_token: Some(token),
                host_device: host_info,
                verification_code,
                web_share_mode: None,
                free_disk_bytes: free_disk,
            }),
        )
            .into_response()
    } else {
        ctx.sessions.close_session(&session_id, "Declined or timed out");
        let _ = ctx.events_tx.send(EngineEvent::SessionClosed {
            session_id: session_id.clone(),
            reason: "Declined".to_string(),
        });
        (
            StatusCode::FORBIDDEN,
            Json(SessionConnectResponse {
                session_id,
                status: SessionApprovalState::Rejected,
                session_token: None,
                host_device: host_info,
                verification_code,
                web_share_mode: None,
                free_disk_bytes: free_disk,
            }),
        )
            .into_response()
    }
}

#[derive(Deserialize)]
struct TokenQuery {
    #[serde(default)]
    token: Option<String>,
}

fn extract_token(headers: &HeaderMap, query_token: Option<&str>) -> Option<String> {
    if let Some(auth) = headers
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok())
    {
        if let Some(bearer) = auth.strip_prefix("Bearer ") {
            return Some(bearer.trim().to_string());
        }
    }
    if let Some(qt) = query_token {
        if !qt.is_empty() {
            return Some(qt.to_string());
        }
    }
    if let Some(cookie) = headers.get(header::COOKIE).and_then(|v| v.to_str().ok()) {
        for part in cookie.split(';') {
            let kv = part.trim();
            if let Some(val) = kv.strip_prefix("ls_token=") {
                return Some(val.to_string());
            }
        }
    }
    None
}

async fn handle_session_resume(
    State(ctx): State<ServerContext>,
    AxumPath(sid): AxumPath<String>,
    Query(q): Query<TokenQuery>,
    headers: HeaderMap,
) -> Response {
    let Some(token) = extract_token(&headers, q.token.as_deref()) else {
        return json_err(StatusCode::UNAUTHORIZED, "Missing session token");
    };
    if !ctx.sessions.validate_token(&sid, &token) {
        return json_err(StatusCode::UNAUTHORIZED, "Invalid session token");
    }

    let cfg = ctx.config.read().unwrap().clone();
    let shared_files = ctx.sessions.list_web_shared_files();
    let messages = ctx.sessions.list_web_messages();

    ctx.sessions.with_session_mut(&sid, |s| {
        if s.is_web_client {
            for f in &shared_files {
                s.offered_files
                    .entry(f.meta.file_id.clone())
                    .or_insert_with(|| f.clone());
            }
        }
    });

    let payload = WebAuthResponse {
        session_id: sid,
        session_token: token.clone(),
        host_alias: cfg.alias,
        mode: cfg.web_share_mode,
        shared_files: shared_files.into_iter().map(|f| f.meta).collect(),
        messages,
    };

    let cookie = format!("ls_token={token}; HttpOnly; SameSite=Strict; Path=/");
    let mut res = (StatusCode::OK, Json(payload)).into_response();
    if let Ok(val) = HeaderValue::from_str(&cookie) {
        res.headers_mut().insert(header::SET_COOKIE, val);
    }
    res
}

async fn handle_session_events(
    State(ctx): State<ServerContext>,
    AxumPath(sid): AxumPath<String>,
    Query(q): Query<TokenQuery>,
    headers: HeaderMap,
) -> Response {
    let Some(token) = extract_token(&headers, q.token.as_deref()) else {
        return json_err(StatusCode::UNAUTHORIZED, "Missing session token");
    };
    if !ctx.sessions.validate_token(&sid, &token) {
        return json_err(StatusCode::UNAUTHORIZED, "Invalid session token");
    }

    let Some(mut rx) = ctx.sessions.with_session(&sid, |s| s.sse_tx.subscribe()) else {
        return json_err(StatusCode::NOT_FOUND, "Session not found");
    };

    let (tx, stream_rx) = tokio::sync::mpsc::channel::<Result<Event, Infallible>>(64);
    let host_alias = ctx.config.read().unwrap().alias.clone();
    let mode = ctx.config.read().unwrap().web_share_mode;
    let sid_clone = sid.clone();
    let ctx_cleanup = ctx.clone();

    tokio::spawn(async move {
        let ready = SessionSseEvent::SessionReady {
            session_id: sid_clone.clone(),
            host_alias,
            mode,
        };
        if let Ok(json) = serde_json::to_string(&ready) {
            let _ = tx.send(Ok(Event::default().data(json))).await;
        }

        let mut heartbeat = tokio::time::interval(Duration::from_secs(10));
        loop {
            tokio::select! {
                _ = tx.closed() => break,
                _ = heartbeat.tick() => {
                    let hb = SessionSseEvent::Heartbeat { ts_ms: chrono::Utc::now().timestamp_millis() };
                    if let Ok(json) = serde_json::to_string(&hb) {
                        if tx.send(Ok(Event::default().data(json))).await.is_err() {
                            break;
                        }
                    }
                }
                msg = rx.recv() => {
                    match msg {
                        Ok(ev) => {
                            let should_stop = matches!(ev, SessionSseEvent::SessionClosed { .. });
                            if let Ok(json) = serde_json::to_string(&ev) {
                                if tx.send(Ok(Event::default().data(json))).await.is_err() {
                                    break;
                                }
                            }
                            if should_stop {
                                break;
                            }
                        }
                        Err(broadcast::error::RecvError::Lagged(_)) => continue,
                        Err(broadcast::error::RecvError::Closed) => break,
                    }
                }
            }
        }

        // Release our broadcast receiver so receiver_count() drops immediately.
        drop(rx);

        // If this was a Web Share browser tab and it doesn't reconnect within 25 seconds,
        // automatically prune the session so ghost browsers never linger on the host!
        tokio::time::sleep(Duration::from_secs(25)).await;
        if let Some((true, 0)) = ctx_cleanup.sessions.web_sse_receiver_count(&sid_clone) {
            if ctx_cleanup
                .sessions
                .close_session(&sid_clone, "Browser disconnected")
                .is_some()
            {
                let _ = ctx_cleanup.events_tx.send(EngineEvent::SessionClosed {
                    session_id: sid_clone,
                    reason: "Browser disconnected".to_string(),
                });
                ctx_cleanup.emit_web_share_changed();
            }
        }
    });

    Sse::new(ReceiverStream::new(stream_rx))
        .keep_alive(KeepAlive::new().interval(Duration::from_secs(15)))
        .into_response()
}

async fn handle_session_offers(
    State(ctx): State<ServerContext>,
    AxumPath(sid): AxumPath<String>,
    headers: HeaderMap,
    Json(req): Json<OfferBatchRequest>,
) -> Response {
    let Some(token) = extract_token(&headers, None) else {
        return json_err(StatusCode::UNAUTHORIZED, "Missing session token");
    };
    if !ctx.sessions.validate_token(&sid, &token) {
        return json_err(StatusCode::UNAUTHORIZED, "Invalid session token");
    }

    let cfg = ctx.config.read().unwrap().clone();
    let is_web = ctx
        .sessions
        .with_session(&sid, |s| s.is_web_client)
        .unwrap_or(false);
    if is_web && cfg.web_share_mode == WebShareMode::DownloadOnly {
        return json_err(StatusCode::FORBIDDEN, "Web Share is in Download Only mode");
    }

    let free_disk = available_disk_bytes(&cfg.save_dir);
    let mut remaining_budget = free_disk;
    let mut decisions = Vec::with_capacity(req.items.len());

    let peer_device_id = ctx
        .sessions
        .with_session(&sid, |s| s.peer_device_id.clone())
        .unwrap_or_default();

    for item in req.items {
        let (desired_target, category) = resolve_target_path(
            &cfg.save_dir,
            &item.name,
            item.relative_path.as_deref(),
            cfg.organize_by_type,
        );

        let resume_key = item.resume_key.clone().unwrap_or_else(|| {
            format!(
                "{}::{}::{}",
                peer_device_id,
                item.relative_path.as_deref().unwrap_or(&item.name),
                item.size_bytes
            )
        });

        // Check existing partial transfer for resumability
        let mut resume_offset = 0u64;
        let mut part_path = PathBuf::from(format!("{}.part", desired_target.display()));
        let mut target_path = desired_target.clone();

        if let Ok(Some(prev)) = ctx.store.get_partial(&resume_key) {
            let prev_part = PathBuf::from(&prev.part_path);
            if prev.expected_size == item.size_bytes && prev_part.exists() {
                if let Ok(meta) = std::fs::metadata(&prev_part) {
                    if meta.len() <= item.size_bytes {
                        resume_offset = meta.len();
                        part_path = prev_part;
                        target_path = PathBuf::from(prev.target_path);
                    }
                }
            }
        }

        let needed_bytes = item.size_bytes.saturating_sub(resume_offset);
        // Leave a 32 MiB safety buffer on disk so we never brick the OS partition
        if free_disk > 0 && needed_bytes + (32 * 1024 * 1024) > remaining_budget {
            decisions.push(FileOfferDecision {
                file_id: item.file_id,
                accepted: false,
                resume_offset: 0,
                category,
                reject_reason: Some("Not enough free disk space".to_string()),
            });
            continue;
        }
        remaining_budget = remaining_budget.saturating_sub(needed_bytes);

        if resume_offset == 0 {
            target_path = unique_path(&target_path);
            part_path = PathBuf::from(format!(
                "{}.{}.part",
                target_path.display(),
                &item.file_id.chars().take(8).collect::<String>()
            ));
        }

        let reservation = IncomingFileReservation {
            file_id: item.file_id.clone(),
            meta: item.clone(),
            category,
            part_path: part_path.clone(),
            target_path: target_path.clone(),
            resume_key: resume_key.clone(),
            resume_offset,
            last_blake3_hex: None,
            bytes_received: resume_offset,
            finalized: false,
        };

        let _ = ctx.store.upsert_partial(&PartialTransferRecord {
            resume_key,
            part_path: part_path.to_string_lossy().to_string(),
            target_path: target_path.to_string_lossy().to_string(),
            expected_size: item.size_bytes,
            bytes_written: resume_offset,
        });

        ctx.sessions.with_session_mut(&sid, |s| {
            s.incoming_files.insert(item.file_id.clone(), reservation);
        });

        decisions.push(FileOfferDecision {
            file_id: item.file_id,
            accepted: true,
            resume_offset,
            category,
            reject_reason: None,
        });
    }

    (
        StatusCode::OK,
        Json(OfferBatchResponse {
            session_id: sid,
            decisions,
            free_disk_bytes: free_disk,
        }),
    )
        .into_response()
}

async fn handle_file_upload(
    State(ctx): State<ServerContext>,
    AxumPath((sid, fid)): AxumPath<(String, String)>,
    headers: HeaderMap,
    request: Request,
) -> Response {
    let Some(token) = extract_token(&headers, None) else {
        return json_err(StatusCode::UNAUTHORIZED, "Missing session token");
    };
    if !ctx.sessions.validate_token(&sid, &token) {
        return json_err(StatusCode::UNAUTHORIZED, "Invalid session token");
    }

    let (reservation, peer_alias, peer_os, is_web_client) = match ctx.sessions.with_session(&sid, |s| {
        (
            s.incoming_files.get(&fid).cloned(),
            s.peer_alias.clone(),
            s.peer_os,
            s.is_web_client,
        )
    }) {
        Some((Some(r), alias, os, web)) => (r, alias, os, web),
        _ => return json_err(StatusCode::NOT_FOUND, "File offer reservation not found"),
    };

    let offset = headers
        .get("x-offset")
        .and_then(|v| v.to_str().ok())
        .and_then(|s| s.parse::<u64>().ok())
        .unwrap_or(reservation.resume_offset);

    let transfer_id = format!("rx_{sid}_{fid}");
    let control = TransferControl::new();
    ctx.sessions
        .register_transfer_control(&transfer_id, control.clone());

    let total_bytes = reservation.meta.size_bytes;
    let file_name = reservation.meta.name.clone();
    let category = reservation.category;
    let events_tx = ctx.events_tx.clone();
    let tid_cb = transfer_id.clone();
    let sid_cb = sid.clone();
    let fid_cb = fid.clone();
    let alias_cb = peer_alias.clone();
    let name_cb = file_name.clone();

    let progress_cb = Arc::new(move |done: u64, speed: f64| {
        let rem = total_bytes.saturating_sub(done);
        let eta = if speed > 1.0 {
            Some((rem as f64 / speed).ceil() as u64)
        } else {
            None
        };
        let _ = events_tx.send(EngineEvent::TransferProgress {
            progress: TransferProgressEvent {
                transfer_id: tid_cb.clone(),
                session_id: sid_cb.clone(),
                file_id: fid_cb.clone(),
                file_name: name_cb.clone(),
                peer_alias: alias_cb.clone(),
                direction: TransferDirection::Incoming,
                bytes_transferred: done,
                total_bytes,
                speed_bytes_per_sec: speed,
                eta_seconds: eta,
                status: TransferStatus::Active,
                category,
                saved_path: None,
                error: None,
            },
        });
    });

    let (writer_tx, writer_handle) = spawn_file_writer(
        reservation.part_path.clone(),
        offset,
        control.clone(),
        Some(progress_cb),
    );

    let mut body_stream = request.into_body().into_data_stream();
    let cancel_token = control.cancel_token();
    let mut stream_err: Option<String> = None;
    let mut bytes_received_so_far: u64 = offset;

    loop {
        if !control.wait_if_paused().await {
            stream_err = Some("Cancelled".to_string());
            break;
        }
        let next_chunk = tokio::select! {
            biased;
            _ = cancel_token.cancelled() => {
                stream_err = Some("Cancelled".to_string());
                break;
            }
            chunk = body_stream.next() => chunk,
        };
        let Some(next_chunk) = next_chunk else {
            break;
        };
        match next_chunk {
            Ok(bytes) => {
                if bytes.is_empty() {
                    continue;
                }
                let chunk_len = bytes.len() as u64;
                let send_ok = tokio::select! {
                    biased;
                    _ = cancel_token.cancelled() => {
                        stream_err = Some("Cancelled".to_string());
                        false
                    }
                    res = writer_tx.send(bytes) => {
                        if res.is_err() {
                            stream_err = Some("Disk writer aborted".to_string());
                            false
                        } else {
                            true
                        }
                    }
                };
                if !send_ok {
                    break;
                }
                bytes_received_so_far = bytes_received_so_far.saturating_add(chunk_len);
            }
            Err(e) => {
                stream_err = Some(format!("Network stream error: {e}"));
                break;
            }
        }
    }
    drop(writer_tx);

    let write_result = writer_handle.await;
    ctx.sessions.unregister_transfer_control(&transfer_id);

    if control.is_cancelled() {
        let _ = std::fs::remove_file(&reservation.part_path);
        let _ = ctx.store.remove_partial(&reservation.resume_key);
        ctx.sessions.with_session_mut(&sid, |s| {
            s.incoming_files.remove(&fid);
            let _ = s.sse_tx.send(SessionSseEvent::TransferCancelled {
                session_id: sid.clone(),
                file_id: fid.clone(),
            });
        });
        let _ = ctx.events_tx.send(EngineEvent::TransferProgress {
            progress: TransferProgressEvent {
                transfer_id,
                session_id: sid,
                file_id: fid,
                file_name,
                peer_alias,
                direction: TransferDirection::Incoming,
                bytes_transferred: bytes_received_so_far,
                total_bytes,
                speed_bytes_per_sec: 0.0,
                eta_seconds: None,
                status: TransferStatus::Cancelled,
                category,
                saved_path: None,
                error: Some("Cancelled".to_string()),
            },
        });
        return json_err(StatusCode::BAD_REQUEST, "Cancelled");
    }

    if let Some(err_msg) = stream_err {
        let _ = ctx.events_tx.send(EngineEvent::TransferProgress {
            progress: TransferProgressEvent {
                transfer_id,
                session_id: sid,
                file_id: fid,
                file_name,
                peer_alias,
                direction: TransferDirection::Incoming,
                bytes_transferred: bytes_received_so_far,
                total_bytes,
                speed_bytes_per_sec: 0.0,
                eta_seconds: None,
                status: TransferStatus::Failed,
                category,
                saved_path: None,
                error: Some(err_msg.clone()),
            },
        });
        return json_err(StatusCode::BAD_REQUEST, &err_msg);
    }

    let outcome = match write_result {
        Ok(Ok(o)) => o,
        Ok(Err(e)) => {
            let err_msg = e.to_string();
            let _ = ctx.events_tx.send(EngineEvent::TransferProgress {
                progress: TransferProgressEvent {
                    transfer_id,
                    session_id: sid,
                    file_id: fid,
                    file_name,
                    peer_alias,
                    direction: TransferDirection::Incoming,
                    bytes_transferred: bytes_received_so_far,
                    total_bytes,
                    speed_bytes_per_sec: 0.0,
                    eta_seconds: None,
                    status: TransferStatus::Failed,
                    category,
                    saved_path: None,
                    error: Some(err_msg.clone()),
                },
            });
            return json_err(StatusCode::INTERNAL_SERVER_ERROR, &err_msg);
        }
        Err(e) => {
            let err_msg = e.to_string();
            let _ = ctx.events_tx.send(EngineEvent::TransferProgress {
                progress: TransferProgressEvent {
                    transfer_id,
                    session_id: sid,
                    file_id: fid,
                    file_name,
                    peer_alias,
                    direction: TransferDirection::Incoming,
                    bytes_transferred: bytes_received_so_far,
                    total_bytes,
                    speed_bytes_per_sec: 0.0,
                    eta_seconds: None,
                    status: TransferStatus::Failed,
                    category,
                    saved_path: None,
                    error: Some(err_msg.clone()),
                },
            });
            return json_err(StatusCode::INTERNAL_SERVER_ERROR, &err_msg);
        }
    };

    // Update partial state & reservation with computed inline BLAKE3
    let _ = ctx.store.upsert_partial(&PartialTransferRecord {
        resume_key: reservation.resume_key.clone(),
        part_path: reservation.part_path.to_string_lossy().to_string(),
        target_path: reservation.target_path.to_string_lossy().to_string(),
        expected_size: total_bytes,
        bytes_written: outcome.total_bytes_including_offset,
    });

    ctx.sessions.with_session_mut(&sid, |s| {
        if let Some(res) = s.incoming_files.get_mut(&fid) {
            res.bytes_received = outcome.total_bytes_including_offset;
            res.last_blake3_hex = Some(outcome.blake3_hex.clone());
        }
    });

    // Plain-HTTP browsers cannot run SubtleCrypto; finalize immediately when expected byte length matches.
    let mut final_saved_path: Option<String> = None;
    if is_web_client && outcome.total_bytes_including_offset == total_bytes {
        if let Ok(saved) = finalize_incoming_file(
            &ctx,
            &sid,
            &fid,
            &peer_alias,
            peer_os,
            &outcome.blake3_hex,
            outcome.total_bytes_including_offset,
        ) {
            final_saved_path = Some(saved);
        }
    }

    (
        StatusCode::OK,
        Json(VerifyFileResponse {
            file_id: fid,
            verified: final_saved_path.is_some(),
            bytes_received: outcome.total_bytes_including_offset,
            computed_blake3_hex: outcome.blake3_hex,
            saved_path: final_saved_path,
        }),
    )
        .into_response()
}

async fn handle_file_verify(
    State(ctx): State<ServerContext>,
    AxumPath((sid, fid)): AxumPath<(String, String)>,
    headers: HeaderMap,
    Json(req): Json<VerifyFileRequest>,
) -> Response {
    let Some(token) = extract_token(&headers, None) else {
        return json_err(StatusCode::UNAUTHORIZED, "Missing session token");
    };
    if !ctx.sessions.validate_token(&sid, &token) {
        return json_err(StatusCode::UNAUTHORIZED, "Invalid session token");
    }

    let Some((res, peer_alias, peer_os)) = ctx.sessions.with_session(&sid, |s| {
        (
            s.incoming_files.get(&fid).cloned(),
            s.peer_alias.clone(),
            s.peer_os,
        )
    }) else {
        return json_err(StatusCode::NOT_FOUND, "Session not found");
    };
    let Some(res) = res else {
        return json_err(StatusCode::NOT_FOUND, "File reservation not found");
    };

    let computed = res.last_blake3_hex.clone().unwrap_or_default();
    let matches = !computed.is_empty()
        && computed.eq_ignore_ascii_case(&req.blake3_hex)
        && res.bytes_received == req.total_bytes;

    if !matches {
        return (
            StatusCode::CONFLICT,
            Json(VerifyFileResponse {
                file_id: fid,
                verified: false,
                bytes_received: res.bytes_received,
                computed_blake3_hex: computed,
                saved_path: None,
            }),
        )
            .into_response();
    }

    match finalize_incoming_file(
        &ctx,
        &sid,
        &fid,
        &peer_alias,
        peer_os,
        &computed,
        res.bytes_received,
    ) {
        Ok(saved_path) => (
            StatusCode::OK,
            Json(VerifyFileResponse {
                file_id: fid,
                verified: true,
                bytes_received: res.bytes_received,
                computed_blake3_hex: computed,
                saved_path: Some(saved_path),
            }),
        )
            .into_response(),
        Err(e) => json_err(StatusCode::INTERNAL_SERVER_ERROR, &e.to_string()),
    }
}

fn finalize_incoming_file(
    ctx: &ServerContext,
    sid: &str,
    fid: &str,
    peer_alias: &str,
    peer_os: DeviceOs,
    blake3_hex: &str,
    bytes_received: u64,
) -> Result<String> {
    let res = ctx
        .sessions
        .with_session(sid, |s| s.incoming_files.get(fid).cloned())
        .flatten()
        .ok_or_else(|| anyhow::anyhow!("missing incoming file"))?;

    let final_target = unique_path(&res.target_path);
    if let Some(parent) = final_target.parent() {
        std::fs::create_dir_all(parent)?;
    }
    std::fs::rename(&res.part_path, &final_target)?;
    let _ = ctx.store.remove_partial(&res.resume_key);

    let saved_str = final_target.to_string_lossy().to_string();
    ctx.sessions.with_session_mut(sid, |s| {
        if let Some(r) = s.incoming_files.get_mut(fid) {
            r.finalized = true;
        }
        let _ = s.sse_tx.send(SessionSseEvent::FileCompleted {
            session_id: sid.to_string(),
            file_id: fid.to_string(),
            file_name: res.meta.name.clone(),
            size_bytes: bytes_received,
            direction: TransferDirection::Incoming,
        });
    });

    let hist = HistoryItem {
        id: uuid::Uuid::new_v4().to_string(),
        session_id: sid.to_string(),
        peer_alias: peer_alias.to_string(),
        peer_os,
        kind: if res.category == FileCategory::Folders {
            HistoryKind::Folder
        } else {
            HistoryKind::File
        },
        title: res
            .meta
            .relative_path
            .clone()
            .unwrap_or_else(|| res.meta.name.clone()),
        saved_path: Some(saved_str.clone()),
        text_content: None,
        size_bytes: bytes_received,
        direction: TransferDirection::Incoming,
        status: TransferStatus::Completed,
        category: res.category,
        blake3_hex: Some(blake3_hex.to_string()),
        created_at_ms: chrono::Utc::now().timestamp_millis(),
    };
    let _ = ctx.store.insert_history(&hist);

    let _ = ctx.events_tx.send(EngineEvent::TransferProgress {
        progress: TransferProgressEvent {
            transfer_id: format!("rx_{sid}_{fid}"),
            session_id: sid.to_string(),
            file_id: fid.to_string(),
            file_name: res.meta.name,
            peer_alias: peer_alias.to_string(),
            direction: TransferDirection::Incoming,
            bytes_transferred: bytes_received,
            total_bytes: res.meta.size_bytes,
            speed_bytes_per_sec: 0.0,
            eta_seconds: Some(0),
            status: TransferStatus::Completed,
            category: res.category,
            saved_path: Some(saved_str.clone()),
            error: None,
        },
    });
    let _ = ctx.events_tx.send(EngineEvent::HistoryChanged);

    Ok(saved_str)
}

async fn handle_file_download(
    State(ctx): State<ServerContext>,
    AxumPath((sid, fid)): AxumPath<(String, String)>,
    Query(q): Query<TokenQuery>,
    headers: HeaderMap,
) -> Response {
    let Some(token) = extract_token(&headers, q.token.as_deref()) else {
        return json_err(StatusCode::UNAUTHORIZED, "Missing session token");
    };
    if !ctx.sessions.validate_token(&sid, &token) {
        return json_err(StatusCode::UNAUTHORIZED, "Invalid session token");
    }

    let cfg = ctx.config.read().unwrap().clone();
    let (offered, peer_alias, is_web) = match ctx.sessions.with_session(&sid, |s| {
        (
            s.offered_files.get(&fid).cloned(),
            s.peer_alias.clone(),
            s.is_web_client,
        )
    }) {
        Some((Some(o), alias, web)) => (o, alias, web),
        _ => return json_err(StatusCode::NOT_FOUND, "Offered file not found"),
    };

    if is_web && cfg.web_share_mode == WebShareMode::UploadOnly {
        return json_err(StatusCode::FORBIDDEN, "Web Share is in Upload Only mode");
    }

    let total_size = offered.meta.size_bytes;
    let start_offset = headers
        .get(header::RANGE)
        .and_then(|v| v.to_str().ok())
        .and_then(parse_range_start)
        .unwrap_or(0)
        .min(total_size);

    let remaining = total_size.saturating_sub(start_offset);
    let transfer_id = format!("tx_{sid}_{fid}");
    let control = TransferControl::new();
    ctx.sessions
        .register_transfer_control(&transfer_id, control.clone());

    let events_tx = ctx.events_tx.clone();
    let tid_cb = transfer_id.clone();
    let sid_cb = sid.clone();
    let fid_cb = fid.clone();
    let name_cb = offered.meta.name.clone();
    let alias_cb = peer_alias.clone();
    let cat = core_protocol::categorizer::categorize_filename(&offered.meta.name);

    let last_bytes = Arc::new(AtomicU64::new(start_offset));
    let last_bytes_cb = Arc::clone(&last_bytes);

    let progress_cb = Arc::new(move |done: u64, speed: f64| {
        last_bytes_cb.store(done, Ordering::Relaxed);
        let rem = total_size.saturating_sub(done);
        let eta = if speed > 1.0 {
            Some((rem as f64 / speed).ceil() as u64)
        } else {
            None
        };
        let _ = events_tx.send(EngineEvent::TransferProgress {
            progress: TransferProgressEvent {
                transfer_id: tid_cb.clone(),
                session_id: sid_cb.clone(),
                file_id: fid_cb.clone(),
                file_name: name_cb.clone(),
                peer_alias: alias_cb.clone(),
                direction: TransferDirection::Outgoing,
                bytes_transferred: done,
                total_bytes: total_size,
                speed_bytes_per_sec: speed,
                eta_seconds: eta,
                status: if done >= total_size {
                    TransferStatus::Completed
                } else {
                    TransferStatus::Active
                },
                category: cat,
                saved_path: None,
                error: None,
            },
        });
    });

    let (rx, handle) = spawn_file_reader_opts(
        offered.source.clone(),
        start_offset,
        control.clone(),
        Some(progress_cb),
        !is_web,
    );
    let sessions_cleanup = ctx.sessions.clone();
    let tid_cleanup = transfer_id.clone();
    let sid_cleanup = sid.clone();
    let fid_cleanup = fid.clone();
    let name_cleanup = offered.meta.name.clone();
    let alias_cleanup = peer_alias.clone();
    let events_cleanup = ctx.events_tx.clone();
    let ctrl_cleanup = control.clone();
    let last_bytes_cleanup = Arc::clone(&last_bytes);
    tokio::spawn(async move {
        let res = handle.await;
        sessions_cleanup.unregister_transfer_control(&tid_cleanup);
        let cancelled = ctrl_cleanup.is_cancelled();
        let completed_ok = matches!(
            &res,
            Ok(Ok(outcome)) if !cancelled && outcome.total_bytes_including_offset >= total_size
        );
        if !completed_ok {
            if cancelled {
                sessions_cleanup.with_session(&sid_cleanup, |s| {
                    let _ = s.sse_tx.send(SessionSseEvent::TransferCancelled {
                        session_id: sid_cleanup.clone(),
                        file_id: fid_cleanup.clone(),
                    });
                });
            }
            let (status, bytes_done, err_msg) = match res {
                Ok(Ok(outcome)) => (
                    if cancelled {
                        TransferStatus::Cancelled
                    } else {
                        TransferStatus::Failed
                    },
                    outcome.total_bytes_including_offset,
                    if cancelled {
                        "Cancelled".to_string()
                    } else {
                        "Transfer ended early".to_string()
                    },
                ),
                Ok(Err(e)) => (
                    if cancelled {
                        TransferStatus::Cancelled
                    } else {
                        TransferStatus::Failed
                    },
                    last_bytes_cleanup.load(Ordering::Relaxed),
                    if cancelled {
                        "Cancelled".to_string()
                    } else {
                        e.to_string()
                    },
                ),
                Err(e) => (
                    if cancelled {
                        TransferStatus::Cancelled
                    } else {
                        TransferStatus::Failed
                    },
                    last_bytes_cleanup.load(Ordering::Relaxed),
                    if cancelled {
                        "Cancelled".to_string()
                    } else {
                        e.to_string()
                    },
                ),
            };
            let _ = events_cleanup.send(EngineEvent::TransferProgress {
                progress: TransferProgressEvent {
                    transfer_id: tid_cleanup,
                    session_id: sid_cleanup,
                    file_id: fid_cleanup,
                    file_name: name_cleanup,
                    peer_alias: alias_cleanup,
                    direction: TransferDirection::Outgoing,
                    bytes_transferred: bytes_done,
                    total_bytes: total_size,
                    speed_bytes_per_sec: 0.0,
                    eta_seconds: None,
                    status,
                    category: cat,
                    saved_path: None,
                    error: Some(err_msg),
                },
            });
        }
    });

    let body_stream = futures_util::stream::unfold(
        (rx, control.cancel_token(), false),
        |(mut rx, cancel, done)| async move {
            if done {
                return None;
            }
            tokio::select! {
                biased;
                _ = cancel.cancelled() => Some((
                    Err(std::io::Error::new(
                        std::io::ErrorKind::Interrupted,
                        "transfer cancelled",
                    )),
                    (rx, cancel, true),
                )),
                item = rx.recv() => item.map(|chunk| (chunk, (rx, cancel, false))),
            }
        },
    );
    let body = Body::from_stream(body_stream);
    let ascii_name = ascii_fallback_filename(&offered.meta.name);
    let encoded_name = utf8_percent_encode(&offered.meta.name, NON_ALPHANUMERIC).to_string();
    let disposition = format!(
        "attachment; filename=\"{ascii_name}\"; filename*=UTF-8''{encoded_name}"
    );

    let mut resp_builder = Response::builder()
        .header(header::CONTENT_TYPE, "application/octet-stream")
        .header(header::CONTENT_DISPOSITION, disposition)
        .header(header::ACCEPT_RANGES, "bytes")
        .header(header::CONTENT_LENGTH, remaining.to_string());

    if start_offset > 0 && total_size > 0 {
        resp_builder = resp_builder
            .status(StatusCode::PARTIAL_CONTENT)
            .header(
                header::CONTENT_RANGE,
                format!("bytes {}-{}/{}", start_offset, total_size - 1, total_size),
            );
    } else {
        resp_builder = resp_builder.status(StatusCode::OK);
    }

    resp_builder
        .body(body)
        .unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response())
}

/// On-the-fly streaming ZIP64 (`STORE`, zero compression, zero temp disk) for Web Share folders / "Download All".
async fn handle_archive_zip(
    State(ctx): State<ServerContext>,
    AxumPath(sid): AxumPath<String>,
    Query(q): Query<TokenQuery>,
    headers: HeaderMap,
) -> Response {
    let Some(token) = extract_token(&headers, q.token.as_deref()) else {
        return json_err(StatusCode::UNAUTHORIZED, "Missing session token");
    };
    if !ctx.sessions.validate_token(&sid, &token) {
        return json_err(StatusCode::UNAUTHORIZED, "Invalid session token");
    }

    let files: Vec<OfferedLocalFile> = ctx
        .sessions
        .with_session(&sid, |s| s.offered_files.values().cloned().collect())
        .unwrap_or_default();

    if files.is_empty() {
        return json_err(StatusCode::NOT_FOUND, "No shared files available");
    }

    let (tx, rx) = tokio::sync::mpsc::channel::<std::io::Result<Bytes>>(6);

    tokio::task::spawn_blocking(move || {
        use std::io::Read;
        let mut zip = Zip64StoreWriter::new();
        let mut buf = vec![0u8; STREAM_CHUNK_SIZE];

        for item in files {
            let entry_name = item
                .meta
                .relative_path
                .clone()
                .unwrap_or_else(|| item.meta.name.clone());
            let Ok(mut file) = item.source.open_std_file() else {
                continue;
            };
            let hdr = zip.begin_entry(&entry_name, item.meta.size_bytes);
            if tx.blocking_send(Ok(Bytes::from(hdr))).is_err() {
                return;
            }
            loop {
                match file.read(&mut buf) {
                    Ok(0) => break,
                    Ok(n) => {
                        let slice = &buf[..n];
                        zip.update_entry_chunk(slice);
                        if tx
                            .blocking_send(Ok(Bytes::copy_from_slice(slice)))
                            .is_err()
                        {
                            return;
                        }
                    }
                    Err(e) => {
                        let _ = tx.blocking_send(Err(e));
                        return;
                    }
                }
            }
            let desc = zip.finish_entry();
            if tx.blocking_send(Ok(Bytes::from(desc))).is_err() {
                return;
            }
        }

        let trailer = zip.finish_archive();
        let _ = tx.blocking_send(Ok(Bytes::from(trailer)));
    });

    let body = Body::from_stream(ReceiverStream::new(rx));
    Response::builder()
        .status(StatusCode::OK)
        .header(header::CONTENT_TYPE, "application/zip")
        .header(
            header::CONTENT_DISPOSITION,
            format!("attachment; filename=\"{}-files.zip\"", APP_NAME),
        )
        .body(body)
        .unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response())
}

async fn handle_session_message(
    State(ctx): State<ServerContext>,
    AxumPath(sid): AxumPath<String>,
    headers: HeaderMap,
    Json(req): Json<SendTextRequest>,
) -> Response {
    let Some(token) = extract_token(&headers, None) else {
        return json_err(StatusCode::UNAUTHORIZED, "Missing session token");
    };
    if !ctx.sessions.validate_token(&sid, &token) {
        return json_err(StatusCode::UNAUTHORIZED, "Invalid session token");
    }

    let content = req.content.trim().to_string();
    if content.is_empty() {
        return json_err(StatusCode::BAD_REQUEST, "Empty message");
    }

    let Some((peer_alias, peer_os, is_web_client)) = ctx
        .sessions
        .with_session(&sid, |s| (s.peer_alias.clone(), s.peer_os, s.is_web_client))
    else {
        return json_err(StatusCode::NOT_FOUND, "Session not found");
    };

    let msg = TextMessageItem {
        message_id: uuid::Uuid::new_v4().to_string(),
        session_id: sid.clone(),
        sender_alias: peer_alias.clone(),
        direction: TransferDirection::Incoming,
        is_url: is_likely_url(&content),
        content: content.clone(),
        created_at_ms: chrono::Utc::now().timestamp_millis(),
    };

    ctx.sessions.with_session_mut(&sid, |s| {
        s.messages.push(msg.clone());
    });
    if is_web_client {
        ctx.sessions.push_web_guest_message(&sid, msg.clone());
    }

    let hist = HistoryItem {
        id: msg.message_id.clone(),
        session_id: sid,
        peer_alias,
        peer_os,
        kind: HistoryKind::Text,
        title: content.chars().take(80).collect(),
        saved_path: None,
        text_content: Some(content.clone()),
        size_bytes: content.len() as u64,
        direction: TransferDirection::Incoming,
        status: TransferStatus::Completed,
        category: FileCategory::Other,
        blake3_hex: None,
        created_at_ms: msg.created_at_ms,
    };
    let _ = ctx.store.insert_history(&hist);
    let _ = ctx
        .events_tx
        .send(EngineEvent::TextReceived { message: msg.clone() });
    if is_web_client {
        ctx.emit_web_share_changed();
    }
    let _ = ctx.events_tx.send(EngineEvent::HistoryChanged);

    (StatusCode::OK, Json(msg)).into_response()
}

async fn handle_session_disconnect(
    State(ctx): State<ServerContext>,
    AxumPath(sid): AxumPath<String>,
    Query(q): Query<TokenQuery>,
    headers: HeaderMap,
) -> Response {
    let Some(token) = extract_token(&headers, q.token.as_deref()) else {
        return json_err(StatusCode::UNAUTHORIZED, "Missing session token");
    };
    if !ctx.sessions.validate_token(&sid, &token) {
        return json_err(StatusCode::UNAUTHORIZED, "Invalid session token");
    }

    ctx.sessions.close_session(&sid, "Peer disconnected");
    let _ = ctx.events_tx.send(EngineEvent::SessionClosed {
        session_id: sid,
        reason: "Peer disconnected".to_string(),
    });
    ctx.emit_web_share_changed();
    StatusCode::NO_CONTENT.into_response()
}

/// POST-friendly disconnect endpoint used by browser `navigator.sendBeacon()` on tab close.
async fn handle_session_leave(
    State(ctx): State<ServerContext>,
    AxumPath(sid): AxumPath<String>,
    Query(q): Query<TokenQuery>,
    headers: HeaderMap,
) -> Response {
    handle_session_disconnect(State(ctx), AxumPath(sid), Query(q), headers).await
}

fn ascii_fallback_filename(name: &str) -> String {
    let mut out = String::with_capacity(name.len());
    let mut last_under = false;
    for c in name.chars() {
        if c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '_' | ' ' | '(' | ')') {
            out.push(c);
            last_under = c == '_';
        } else if !last_under {
            out.push('_');
            last_under = true;
        }
    }
    let trimmed = out.trim_matches(|c: char| c == ' ' || c == '_' || c == '.');
    if trimmed.is_empty() {
        "download".to_string()
    } else {
        trimmed.to_string()
    }
}

fn parse_range_start(header_val: &str) -> Option<u64> {
    let stripped = header_val.trim().strip_prefix("bytes=")?;
    let first = stripped.split(',').next()?.trim();
    let start_str = first.split('-').next()?.trim();
    if start_str.is_empty() {
        return None;
    }
    start_str.parse::<u64>().ok()
}

fn json_err(status: StatusCode, msg: &str) -> Response {
    let body = serde_json::json!({ "error": msg });
    (status, Json(body)).into_response()
}

#[allow(dead_code)]
fn _keep_instant(_: Instant) {}
#[allow(dead_code)]
fn _keep_warn() {
    warn!("unused");
}
#[allow(dead_code)]
fn _decode_header(v: &str) -> String {
    percent_decode_str(v).decode_utf8_lossy().to_string()
}
