use std::net::SocketAddr;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::Duration;

use anyhow::{anyhow, Context, Result};
use bytes::Bytes;
use futures_util::StreamExt;
use http_body_util::{BodyExt, Full, StreamBody};
use hyper::body::Frame;
use hyper::{Method, Request, StatusCode};
use hyper_util::rt::TokioIo;
use rustls::pki_types::ServerName;
use tokio::io::{AsyncRead, AsyncWrite};
use tokio::sync::broadcast;
use tokio_rustls::TlsConnector;
use tokio_stream::wrappers::ReceiverStream;
use tracing::debug;

use core_protocol::categorizer::resolve_target_path;
use core_protocol::sanitizer::unique_path;
use core_protocol::types::{
    derive_verification_code, DeviceInfo, DeviceOs, FileCategory, FileOfferItem, HistoryItem,
    HistoryKind, OfferBatchRequest, OfferBatchResponse, SendTextRequest, SessionApprovalState,
    SessionConnectRequest, SessionConnectResponse, SessionSseEvent, TextMessageItem,
    TransferDirection, TransferProgressEvent, TransferStatus, VerifyFileRequest,
    VerifyFileResponse,
};

use crate::config::EngineConfig;
use crate::crypto::build_peer_client_config;
use crate::io_pipeline::{
    spawn_file_reader, spawn_file_writer, FileSource, TransferControl, LARGE_FILE_THRESHOLD,
};
use crate::network::connect_tuned_stream;
use crate::session::{EngineEvent, PeerSession, SharedSessionRegistry};
use crate::storage::{PartialTransferRecord, StateStore};

trait AsyncStream: AsyncRead + AsyncWrite + Unpin + Send {}
impl<T: AsyncRead + AsyncWrite + Unpin + Send> AsyncStream for T {}

async fn open_http1_sender(
    ip: &str,
    port: u16,
    use_tls: bool,
    expected_fp: Option<String>,
) -> Result<hyper::client::conn::http1::SendRequest<http_body_util::combinators::BoxBody<Bytes, std::io::Error>>> {
    let addr: SocketAddr = format!("{ip}:{port}")
        .parse()
        .with_context(|| format!("invalid peer addr {ip}:{port}"))?;

    let tcp = tokio::time::timeout(Duration::from_secs(6), connect_tuned_stream(addr))
        .await
        .context("peer connection timed out")??;

    let stream: Box<dyn AsyncStream> = if use_tls {
        let tls_cfg = build_peer_client_config(expected_fp);
        let connector = TlsConnector::from(tls_cfg);
        let sni = ServerName::try_from("localhost".to_string())?;
        let tls = tokio::time::timeout(Duration::from_secs(6), connector.connect(sni, tcp))
            .await
            .context("TLS handshake timed out")??;
        Box::new(tls)
    } else {
        Box::new(tcp)
    };

    let io = TokioIo::new(stream);
    let (sender, conn) = hyper::client::conn::http1::handshake(io).await?;
    tokio::spawn(async move {
        if let Err(e) = conn.await {
            debug!("client http1 conn ended: {e}");
        }
    });
    Ok(sender)
}

fn full_body(bytes: Vec<u8>) -> http_body_util::combinators::BoxBody<Bytes, std::io::Error> {
    Full::new(Bytes::from(bytes))
        .map_err(|never| match never {})
        .boxed()
}

pub async fn probe_peer_info(ip: &str, port: u16, use_tls: bool) -> Option<DeviceInfo> {
    let mut sender = open_http1_sender(ip, port, use_tls, None).await.ok()?;
    let req = Request::builder()
        .method(Method::GET)
        .uri("/api/v1/info")
        .header("host", format!("{ip}:{port}"))
        .body(full_body(Vec::new()))
        .ok()?;
    let res = tokio::time::timeout(Duration::from_secs(3), sender.send_request(req))
        .await
        .ok()?
        .ok()?;
    if res.status() != StatusCode::OK {
        return None;
    }
    let collected = res.into_body().collect().await.ok()?.to_bytes();
    serde_json::from_slice::<DeviceInfo>(&collected).ok()
}

pub struct ClientContext {
    pub config: Arc<std::sync::RwLock<EngineConfig>>,
    pub store: Arc<StateStore>,
    pub sessions: SharedSessionRegistry,
    pub events_tx: broadcast::Sender<EngineEvent>,
    pub self_device: DeviceInfo,
}

/// Establish a persistent bidirectional session with a remote host peer and start the SSE listener
/// so the host can immediately push files & text back over the same intact connection!
pub async fn connect_bidirectional_session(
    ctx: Arc<ClientContext>,
    ip: String,
    port: u16,
    use_tls: bool,
    pinned_fingerprint: Option<String>,
    pin: Option<String>,
    summary: Option<core_protocol::types::BatchSummary>,
) -> Result<crate::session::ActiveSessionSnapshot> {
    let mut sender = open_http1_sender(&ip, port, use_tls, pinned_fingerprint.clone()).await?;

    let payload = SessionConnectRequest {
        client_device: ctx.self_device.clone(),
        pin,
        is_web_client: false,
        requested_items_summary: summary,
    };
    let req_bytes = serde_json::to_vec(&payload)?;
    let req = Request::builder()
        .method(Method::POST)
        .uri("/api/v1/sessions/connect")
        .header("host", format!("{ip}:{port}"))
        .header("content-type", "application/json")
        .body(full_body(req_bytes))?;

    let res = tokio::time::timeout(Duration::from_secs(65), sender.send_request(req))
        .await
        .context("timed out waiting for peer approval")??;

    let status = res.status();
    let body_bytes = res.into_body().collect().await?.to_bytes();

    if status != StatusCode::OK {
        let msg = serde_json::from_slice::<serde_json::Value>(&body_bytes)
            .ok()
            .and_then(|v| v.get("error").and_then(|e| e.as_str()).map(|s| s.to_string()))
            .unwrap_or_else(|| format!("Peer rejected connection (HTTP {status})"));
        return Err(anyhow!(msg));
    }

    let connect_res: SessionConnectResponse = serde_json::from_slice(&body_bytes)?;
    let token = connect_res
        .session_token
        .ok_or_else(|| anyhow!("Peer did not issue a session token"))?;

    let effective_fp = pinned_fingerprint.or_else(|| {
        if connect_res.host_device.cert_fingerprint_sha256.is_empty() {
            None
        } else {
            Some(connect_res.host_device.cert_fingerprint_sha256.clone())
        }
    });

    if let Some(ref fp) = effective_fp {
        let _ = ctx.store.upsert_trusted_peer(
            &connect_res.host_device.device_id,
            &connect_res.host_device.alias,
            fp,
        );
    }

    let (sse_tx, _) = broadcast::channel(128);
    let verification_code = if connect_res.verification_code.is_empty() {
        derive_verification_code(
            &ctx.self_device.cert_fingerprint_sha256,
            &connect_res.host_device.cert_fingerprint_sha256,
        )
    } else {
        connect_res.verification_code
    };

    let session = PeerSession {
        session_id: connect_res.session_id.clone(),
        is_host: false,
        is_web_client: false,
        peer_device_id: connect_res.host_device.device_id.clone(),
        peer_alias: connect_res.host_device.alias.clone(),
        peer_os: connect_res.host_device.os,
        peer_ip: ip.clone(),
        peer_port: port,
        peer_fingerprint: effective_fp.clone(),
        verification_code,
        token: token.clone(),
        approval_state: SessionApprovalState::Accepted,
        connected_at_ms: chrono::Utc::now().timestamp_millis(),
        sse_tx,
        offered_files: Default::default(),
        incoming_files: Default::default(),
        messages: Vec::new(),
        approval_waiter: None,
    };

    let snap = ctx.sessions.insert_session(session);
    let _ = ctx.events_tx.send(EngineEvent::SessionUpdated {
        session: snap.clone(),
    });

    // Spawn persistent background SSE listener so Host -> Client offers & texts stream immediately!
    spawn_remote_sse_loop(
        Arc::clone(&ctx),
        connect_res.session_id,
        ip,
        port,
        use_tls,
        effective_fp,
        token,
        connect_res.host_device.alias,
        connect_res.host_device.os,
    );

    Ok(snap)
}

#[allow(clippy::too_many_arguments)]
fn spawn_remote_sse_loop(
    ctx: Arc<ClientContext>,
    session_id: String,
    ip: String,
    port: u16,
    use_tls: bool,
    fp: Option<String>,
    token: String,
    host_alias: String,
    host_os: DeviceOs,
) {
    tokio::spawn(async move {
        let mut sender = match open_http1_sender(&ip, port, use_tls, fp.clone()).await {
            Ok(s) => s,
            Err(e) => {
                debug!("SSE open failed for {session_id}: {e}");
                return;
            }
        };

        let uri = format!("/api/v1/sessions/{session_id}/events");
        let Ok(req) = Request::builder()
            .method(Method::GET)
            .uri(&uri)
            .header("host", format!("{ip}:{port}"))
            .header("authorization", format!("Bearer {token}"))
            .header("accept", "text/event-stream")
            .body(full_body(Vec::new()))
        else {
            return;
        };

        let Ok(res) = sender.send_request(req).await else {
            return;
        };
        if res.status() != StatusCode::OK {
            return;
        }

        let mut body = res.into_body();
        let mut line_buf = String::new();

        while let Some(frame_res) = body.frame().await {
            let Ok(frame) = frame_res else { break };
            let Some(data) = frame.data_ref() else { continue };
            let chunk = String::from_utf8_lossy(data);
            line_buf.push_str(&chunk);

            while let Some(pos) = line_buf.find('\n') {
                let line = line_buf[..pos].trim_end_matches('\r').to_string();
                line_buf.drain(..=pos);

                if let Some(json_str) = line.strip_prefix("data:") {
                    let payload = json_str.trim();
                    if payload.is_empty() {
                        continue;
                    }
                    let Ok(evt) = serde_json::from_str::<SessionSseEvent>(payload) else {
                        continue;
                    };

                    match evt {
                        SessionSseEvent::TextReceived { mut message } => {
                            message.direction = TransferDirection::Incoming;
                            ctx.sessions.with_session_mut(&session_id, |s| {
                                s.messages.push(message.clone());
                            });
                            let hist = HistoryItem {
                                id: message.message_id.clone(),
                                session_id: session_id.clone(),
                                peer_alias: host_alias.clone(),
                                peer_os: host_os,
                                kind: HistoryKind::Text,
                                title: message.content.chars().take(80).collect(),
                                saved_path: None,
                                text_content: Some(message.content.clone()),
                                size_bytes: message.content.len() as u64,
                                direction: TransferDirection::Incoming,
                                status: TransferStatus::Completed,
                                category: FileCategory::Other,
                                blake3_hex: None,
                                created_at_ms: message.created_at_ms,
                            };
                            let _ = ctx.store.insert_history(&hist);
                            let _ = ctx.events_tx.send(EngineEvent::TextReceived { message });
                            let _ = ctx.events_tx.send(EngineEvent::HistoryChanged);
                        }
                        SessionSseEvent::ItemOffered { item, .. } => {
                            // Host offered a file in the intact two-way session -> pull immediately!
                            let ctx_dl = Arc::clone(&ctx);
                            let sid_dl = session_id.clone();
                            let ip_dl = ip.clone();
                            let fp_dl = fp.clone();
                            let tok_dl = token.clone();
                            let alias_dl = host_alias.clone();
                            tokio::spawn(async move {
                                if let Err(e) = pull_offered_file(
                                    ctx_dl, &sid_dl, &ip_dl, port, use_tls, fp_dl, &tok_dl,
                                    &alias_dl, host_os, item,
                                )
                                .await
                                {
                                    debug!("pull_offered_file failed: {e}");
                                }
                            });
                        }
                        SessionSseEvent::TransferCancelled {
                            session_id: ev_sid,
                            file_id,
                        } => {
                            ctx.sessions
                                .cancel_transfer(&format!("tx_{ev_sid}_{file_id}"));
                            ctx.sessions
                                .cancel_transfer(&format!("rx_{ev_sid}_{file_id}"));
                        }
                        SessionSseEvent::SessionClosed { reason, .. } => {
                            ctx.sessions.close_session(&session_id, &reason);
                            let _ = ctx.events_tx.send(EngineEvent::SessionClosed {
                                session_id: session_id.clone(),
                                reason,
                            });
                            return;
                        }
                        _ => {}
                    }
                }
            }
        }

        // Stream dropped -> clean up local session if still present
        if ctx
            .sessions
            .close_session(&session_id, "Connection closed")
            .is_some()
        {
            let _ = ctx.events_tx.send(EngineEvent::SessionClosed {
                session_id,
                reason: "Connection closed".to_string(),
            });
        }
    });
}

#[allow(clippy::too_many_arguments)]
async fn pull_offered_file(
    ctx: Arc<ClientContext>,
    session_id: &str,
    ip: &str,
    port: u16,
    use_tls: bool,
    fp: Option<String>,
    token: &str,
    host_alias: &str,
    host_os: DeviceOs,
    item: FileOfferItem,
) -> Result<String> {
    let cfg = ctx.config.read().unwrap().clone();
    let (desired_target, category) = resolve_target_path(
        &cfg.save_dir,
        &item.name,
        item.relative_path.as_deref(),
        cfg.organize_by_type,
    );

    let resume_key = item.resume_key.clone().unwrap_or_else(|| {
        format!(
            "pull::{}::{}::{}",
            host_alias,
            item.relative_path.as_deref().unwrap_or(&item.name),
            item.size_bytes
        )
    });

    let mut start_offset = 0u64;
    let mut part_path = PathBuf::from(format!(
        "{}.{}.part",
        desired_target.display(),
        &item.file_id.chars().take(8).collect::<String>()
    ));
    let mut target_path = desired_target.clone();

    if let Ok(Some(prev)) = ctx.store.get_partial(&resume_key) {
        let p = PathBuf::from(&prev.part_path);
        if prev.expected_size == item.size_bytes && p.exists() {
            if let Ok(m) = std::fs::metadata(&p) {
                if m.len() <= item.size_bytes {
                    start_offset = m.len();
                    part_path = p;
                    target_path = PathBuf::from(prev.target_path);
                }
            }
        }
    }

    let _ = ctx.store.upsert_partial(&PartialTransferRecord {
        resume_key: resume_key.clone(),
        part_path: part_path.to_string_lossy().to_string(),
        target_path: target_path.to_string_lossy().to_string(),
        expected_size: item.size_bytes,
        bytes_written: start_offset,
    });

    let mut sender = open_http1_sender(ip, port, use_tls, fp).await?;
    let mut req_builder = Request::builder()
        .method(Method::GET)
        .uri(format!("/api/v1/sessions/{session_id}/files/{}", item.file_id))
        .header("host", format!("{ip}:{port}"))
        .header("authorization", format!("Bearer {token}"));
    if start_offset > 0 {
        req_builder = req_builder.header("range", format!("bytes={start_offset}-"));
    }
    let req = req_builder.body(full_body(Vec::new()))?;
    let res = sender.send_request(req).await?;
    if res.status() != StatusCode::OK && res.status() != StatusCode::PARTIAL_CONTENT {
        return Err(anyhow!("host download failed: HTTP {}", res.status()));
    }

    let transfer_id = format!("rx_{session_id}_{}", item.file_id);
    let control = TransferControl::new();
    ctx.sessions
        .register_transfer_control(&transfer_id, control.clone());

    let total_bytes = item.size_bytes;
    let events_tx = ctx.events_tx.clone();
    let tid_cb = transfer_id.clone();
    let sid_cb = session_id.to_string();
    let fid_cb = item.file_id.clone();
    let name_cb = item.name.clone();
    let alias_cb = host_alias.to_string();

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

    let (writer_tx, writer_handle) =
        spawn_file_writer(part_path.clone(), start_offset, control.clone(), Some(progress_cb));

    let mut body = res.into_body();
    let cancel_token = control.cancel_token();
    let mut pull_err: Option<String> = None;
    let mut bytes_received_so_far: u64 = start_offset;

    loop {
        if !control.wait_if_paused().await {
            break;
        }
        let next_frame = tokio::select! {
            biased;
            _ = cancel_token.cancelled() => {
                break;
            }
            frame = body.frame() => frame,
        };
        let Some(frame_res) = next_frame else {
            break;
        };
        match frame_res {
            Ok(frame) => {
                if let Some(bytes) = frame.data_ref() {
                    if !bytes.is_empty() {
                        let chunk_len = bytes.len() as u64;
                        let send_ok = tokio::select! {
                            biased;
                            _ = cancel_token.cancelled() => false,
                            res = writer_tx.send(bytes.clone()) => {
                                if res.is_err() {
                                    pull_err = Some("Disk writer aborted".to_string());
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
                }
            }
            Err(e) => {
                pull_err = Some(format!("Network error during download: {e}"));
                break;
            }
        }
    }
    drop(writer_tx);
    drop(body);

    let write_res = writer_handle.await;
    ctx.sessions.unregister_transfer_control(&transfer_id);

    if control.is_cancelled() {
        let _ = std::fs::remove_file(&part_path);
        let _ = ctx.store.remove_partial(&resume_key);
        let _ = ctx.events_tx.send(EngineEvent::TransferProgress {
            progress: TransferProgressEvent {
                transfer_id,
                session_id: session_id.to_string(),
                file_id: item.file_id,
                file_name: item.name,
                peer_alias: host_alias.to_string(),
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
        return Ok(String::new());
    }

    if let Some(err_msg) = pull_err {
        let _ = ctx.events_tx.send(EngineEvent::TransferProgress {
            progress: TransferProgressEvent {
                transfer_id,
                session_id: session_id.to_string(),
                file_id: item.file_id,
                file_name: item.name,
                peer_alias: host_alias.to_string(),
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
        return Err(anyhow!(err_msg));
    }

    let outcome = match write_res {
        Ok(Ok(o)) => o,
        Ok(Err(e)) => {
            let err_msg = e.to_string();
            let _ = ctx.events_tx.send(EngineEvent::TransferProgress {
                progress: TransferProgressEvent {
                    transfer_id,
                    session_id: session_id.to_string(),
                    file_id: item.file_id,
                    file_name: item.name,
                    peer_alias: host_alias.to_string(),
                    direction: TransferDirection::Incoming,
                    bytes_transferred: bytes_received_so_far,
                    total_bytes,
                    speed_bytes_per_sec: 0.0,
                    eta_seconds: None,
                    status: TransferStatus::Failed,
                    category,
                    saved_path: None,
                    error: Some(err_msg),
                },
            });
            return Err(e);
        }
        Err(e) => {
            let err_msg = e.to_string();
            let _ = ctx.events_tx.send(EngineEvent::TransferProgress {
                progress: TransferProgressEvent {
                    transfer_id,
                    session_id: session_id.to_string(),
                    file_id: item.file_id,
                    file_name: item.name,
                    peer_alias: host_alias.to_string(),
                    direction: TransferDirection::Incoming,
                    bytes_transferred: bytes_received_so_far,
                    total_bytes,
                    speed_bytes_per_sec: 0.0,
                    eta_seconds: None,
                    status: TransferStatus::Failed,
                    category,
                    saved_path: None,
                    error: Some(err_msg),
                },
            });
            return Err(e.into());
        }
    };

    if outcome.total_bytes_including_offset < total_bytes {
        let err_msg = format!(
            "Download ended early ({} of {} bytes received)",
            outcome.total_bytes_including_offset, total_bytes
        );
        let _ = ctx.events_tx.send(EngineEvent::TransferProgress {
            progress: TransferProgressEvent {
                transfer_id,
                session_id: session_id.to_string(),
                file_id: item.file_id,
                file_name: item.name,
                peer_alias: host_alias.to_string(),
                direction: TransferDirection::Incoming,
                bytes_transferred: outcome.total_bytes_including_offset,
                total_bytes,
                speed_bytes_per_sec: 0.0,
                eta_seconds: None,
                status: TransferStatus::Failed,
                category,
                saved_path: None,
                error: Some(err_msg.clone()),
            },
        });
        return Err(anyhow!(err_msg));
    }

    let final_path = unique_path(&target_path);
    if let Some(parent) = final_path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    std::fs::rename(&part_path, &final_path)?;
    let _ = ctx.store.remove_partial(&resume_key);
    let saved_str = final_path.to_string_lossy().to_string();

    let hist = HistoryItem {
        id: uuid::Uuid::new_v4().to_string(),
        session_id: session_id.to_string(),
        peer_alias: host_alias.to_string(),
        peer_os: host_os,
        kind: if category == FileCategory::Folders {
            HistoryKind::Folder
        } else {
            HistoryKind::File
        },
        title: item.relative_path.clone().unwrap_or(item.name.clone()),
        saved_path: Some(saved_str.clone()),
        text_content: None,
        size_bytes: outcome.total_bytes_including_offset,
        direction: TransferDirection::Incoming,
        status: TransferStatus::Completed,
        category,
        blake3_hex: Some(outcome.blake3_hex),
        created_at_ms: chrono::Utc::now().timestamp_millis(),
    };
    let _ = ctx.store.insert_history(&hist);

    let _ = ctx.events_tx.send(EngineEvent::TransferProgress {
        progress: TransferProgressEvent {
            transfer_id,
            session_id: session_id.to_string(),
            file_id: item.file_id,
            file_name: item.name,
            peer_alias: host_alias.to_string(),
            direction: TransferDirection::Incoming,
            bytes_transferred: outcome.total_bytes_including_offset,
            total_bytes,
            speed_bytes_per_sec: 0.0,
            eta_seconds: Some(0),
            status: TransferStatus::Completed,
            category,
            saved_path: Some(saved_str.clone()),
            error: None,
        },
    });
    let _ = ctx.events_tx.send(EngineEvent::HistoryChanged);

    Ok(saved_str)
}

#[derive(Clone)]
pub struct OutgoingFileJob {
    pub meta: FileOfferItem,
    pub source: FileSource,
}

/// Push a batch of files/folders from Client -> Host over an active session with adaptive concurrency
/// (4 concurrent streams for small files < 8 MB, sequential 1 stream for large files >= 8 MB)
/// and single-pass inline BLAKE3 verification.
pub async fn push_files_to_host(
    ctx: Arc<ClientContext>,
    session_id: &str,
    jobs: Vec<OutgoingFileJob>,
) -> Result<()> {
    let (ip, port, fp, token, peer_alias, peer_os) = ctx
        .sessions
        .with_session(session_id, |s| {
            (
                s.peer_ip.clone(),
                s.peer_port,
                s.peer_fingerprint.clone(),
                s.token.clone(),
                s.peer_alias.clone(),
                s.peer_os,
            )
        })
        .ok_or_else(|| anyhow!("session {session_id} not found"))?;
    let use_tls = ctx.config.read().unwrap().tls_enabled;

    // Step 1: Prepare batch on host (free space + resume offsets)
    let mut sender = open_http1_sender(&ip, port, use_tls, fp.clone()).await?;
    let offer_req = OfferBatchRequest {
        items: jobs.iter().map(|j| j.meta.clone()).collect(),
    };
    let req = Request::builder()
        .method(Method::POST)
        .uri(format!("/api/v1/sessions/{session_id}/offers"))
        .header("host", format!("{ip}:{port}"))
        .header("authorization", format!("Bearer {token}"))
        .header("content-type", "application/json")
        .body(full_body(serde_json::to_vec(&offer_req)?))?;

    let res = sender.send_request(req).await?;
    if res.status() != StatusCode::OK {
        return Err(anyhow!("host rejected batch offers: HTTP {}", res.status()));
    }
    let offer_res: OfferBatchResponse =
        serde_json::from_slice(&res.into_body().collect().await?.to_bytes())?;

    let decisions: std::collections::HashMap<_, _> = offer_res
        .decisions
        .into_iter()
        .map(|d| (d.file_id.clone(), d))
        .collect();

    let mut small_jobs = Vec::new();
    let mut large_jobs = Vec::new();
    for job in jobs {
        let Some(dec) = decisions.get(&job.meta.file_id) else {
            continue;
        };
        if !dec.accepted {
            continue;
        }
        let pair = (job, dec.resume_offset, dec.category);
        if pair.0.meta.size_bytes >= LARGE_FILE_THRESHOLD {
            large_jobs.push(pair);
        } else {
            small_jobs.push(pair);
        }
    }

    // Small files: bounded concurrency of 4
    let sem = Arc::new(tokio::sync::Semaphore::new(4));
    let mut handles = Vec::new();
    for (job, offset, cat) in small_jobs {
        let permit = sem.clone().acquire_owned().await?;
        let ctx_c = Arc::clone(&ctx);
        let sid_c = session_id.to_string();
        let ip_c = ip.clone();
        let fp_c = fp.clone();
        let tok_c = token.clone();
        let alias_c = peer_alias.clone();
        handles.push(tokio::spawn(async move {
            let _permit = permit;
            upload_single_job(
                ctx_c, &sid_c, &ip_c, port, use_tls, fp_c, &tok_c, &alias_c, peer_os, job, offset,
                cat,
            )
            .await
        }));
    }
    for h in handles {
        h.await??;
    }

    // Large files: sequential single high-throughput stream
    for (job, offset, cat) in large_jobs {
        upload_single_job(
            Arc::clone(&ctx),
            session_id,
            &ip,
            port,
            use_tls,
            fp.clone(),
            &token,
            &peer_alias,
            peer_os,
            job,
            offset,
            cat,
        )
        .await?;
    }

    Ok(())
}

#[allow(clippy::too_many_arguments)]
async fn upload_single_job(
    ctx: Arc<ClientContext>,
    session_id: &str,
    ip: &str,
    port: u16,
    use_tls: bool,
    fp: Option<String>,
    token: &str,
    peer_alias: &str,
    peer_os: DeviceOs,
    job: OutgoingFileJob,
    start_offset: u64,
    category: FileCategory,
) -> Result<()> {
    let total_bytes = job.meta.size_bytes;
    let remaining_bytes = total_bytes.saturating_sub(start_offset);
    let transfer_id = format!("tx_{session_id}_{}", job.meta.file_id);
    let control = TransferControl::new();
    ctx.sessions
        .register_transfer_control(&transfer_id, control.clone());

    let last_bytes = Arc::new(AtomicU64::new(start_offset));
    let last_bytes_cb = Arc::clone(&last_bytes);

    let events_tx = ctx.events_tx.clone();
    let tid_cb = transfer_id.clone();
    let sid_cb = session_id.to_string();
    let fid_cb = job.meta.file_id.clone();
    let name_cb = job.meta.name.clone();
    let alias_cb = peer_alias.to_string();

    let emit_terminal = |status: TransferStatus, saved_path: Option<String>, error: Option<String>| {
        let done = if status == TransferStatus::Completed {
            total_bytes
        } else {
            last_bytes.load(Ordering::Relaxed)
        };
        let _ = ctx.events_tx.send(EngineEvent::TransferProgress {
            progress: TransferProgressEvent {
                transfer_id: transfer_id.clone(),
                session_id: session_id.to_string(),
                file_id: job.meta.file_id.clone(),
                file_name: job.meta.name.clone(),
                peer_alias: peer_alias.to_string(),
                direction: TransferDirection::Outgoing,
                bytes_transferred: done,
                total_bytes,
                speed_bytes_per_sec: 0.0,
                eta_seconds: if status == TransferStatus::Completed {
                    Some(0)
                } else {
                    None
                },
                status,
                category,
                saved_path,
                error,
            },
        });
    };

    let progress_cb = Arc::new(move |done: u64, speed: f64| {
        last_bytes_cb.store(done, Ordering::Relaxed);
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
                direction: TransferDirection::Outgoing,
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

    let cancel_token = control.cancel_token();
    let mut sender = tokio::select! {
        biased;
        _ = cancel_token.cancelled() => {
            ctx.sessions.unregister_transfer_control(&transfer_id);
            emit_terminal(TransferStatus::Cancelled, None, Some("Cancelled".to_string()));
            return Ok(());
        }
        res = open_http1_sender(ip, port, use_tls, fp.clone()) => match res {
            Ok(s) => s,
            Err(e) => {
                ctx.sessions.unregister_transfer_control(&transfer_id);
                if control.is_cancelled() {
                    emit_terminal(TransferStatus::Cancelled, None, Some("Cancelled".to_string()));
                    return Ok(());
                }
                emit_terminal(TransferStatus::Failed, None, Some(e.to_string()));
                return Err(e);
            }
        }
    };

    let (rx, reader_handle) =
        spawn_file_reader(job.source, start_offset, control.clone(), Some(progress_cb));

    let frame_stream = ReceiverStream::new(rx).map(|res| res.map(Frame::data));
    let stream_body = BodyExt::boxed(StreamBody::new(frame_stream));

    let put_req = match Request::builder()
        .method(Method::PUT)
        .uri(format!("/api/v1/sessions/{session_id}/files/{}", job.meta.file_id))
        .header("host", format!("{ip}:{port}"))
        .header("authorization", format!("Bearer {token}"))
        .header("x-offset", start_offset.to_string())
        .header("content-length", remaining_bytes.to_string())
        .body(stream_body)
    {
        Ok(r) => r,
        Err(e) => {
            control.cancel();
            let _ = reader_handle.await;
            ctx.sessions.unregister_transfer_control(&transfer_id);
            emit_terminal(TransferStatus::Failed, None, Some(e.to_string()));
            return Err(e.into());
        }
    };

    let put_res_opt = tokio::select! {
        biased;
        _ = cancel_token.cancelled() => None,
        res = sender.send_request(put_req) => Some(res),
    };

    let put_res = match put_res_opt {
        None => {
            drop(sender);
            let _ = reader_handle.await;
            ctx.sessions.unregister_transfer_control(&transfer_id);
            emit_terminal(TransferStatus::Cancelled, None, Some("Cancelled".to_string()));
            return Ok(());
        }
        Some(Err(e)) => {
            drop(sender);
            let _ = reader_handle.await;
            ctx.sessions.unregister_transfer_control(&transfer_id);
            if control.is_cancelled() {
                emit_terminal(TransferStatus::Cancelled, None, Some("Cancelled".to_string()));
                return Ok(());
            }
            emit_terminal(TransferStatus::Failed, None, Some(e.to_string()));
            return Err(e.into());
        }
        Some(Ok(r)) => r,
    };

    let put_status = put_res.status();
    let put_body = put_res
        .into_body()
        .collect()
        .await
        .ok()
        .map(|c| c.to_bytes())
        .unwrap_or_default();

    if put_status != StatusCode::OK {
        let host_cancelled = serde_json::from_slice::<serde_json::Value>(&put_body)
            .ok()
            .and_then(|v| {
                v.get("error")
                    .and_then(|e| e.as_str())
                    .map(|s| s.eq_ignore_ascii_case("cancelled"))
            })
            .unwrap_or(false);
        if host_cancelled {
            control.cancel();
        }
        drop(sender);
        let _ = reader_handle.await;
        ctx.sessions.unregister_transfer_control(&transfer_id);
        if control.is_cancelled() || host_cancelled {
            emit_terminal(TransferStatus::Cancelled, None, Some("Cancelled".to_string()));
            return Ok(());
        }
        let msg = format!("file upload failed with HTTP {put_status}");
        emit_terminal(TransferStatus::Failed, None, Some(msg.clone()));
        return Err(anyhow!(msg));
    }

    let outcome = match reader_handle.await {
        Ok(Ok(o)) => o,
        Ok(Err(e)) => {
            ctx.sessions.unregister_transfer_control(&transfer_id);
            if control.is_cancelled() {
                emit_terminal(TransferStatus::Cancelled, None, Some("Cancelled".to_string()));
                return Ok(());
            }
            emit_terminal(TransferStatus::Failed, None, Some(e.to_string()));
            return Err(e);
        }
        Err(e) => {
            ctx.sessions.unregister_transfer_control(&transfer_id);
            if control.is_cancelled() {
                emit_terminal(TransferStatus::Cancelled, None, Some("Cancelled".to_string()));
                return Ok(());
            }
            emit_terminal(TransferStatus::Failed, None, Some(e.to_string()));
            return Err(e.into());
        }
    };

    if control.is_cancelled() {
        ctx.sessions.unregister_transfer_control(&transfer_id);
        emit_terminal(TransferStatus::Cancelled, None, Some("Cancelled".to_string()));
        return Ok(());
    }

    // Step 3: Post-stream single-pass BLAKE3 verification & atomic commit on host
    let verify_req = VerifyFileRequest {
        blake3_hex: outcome.blake3_hex.clone(),
        total_bytes: outcome.total_bytes_including_offset,
    };
    let req = Request::builder()
        .method(Method::POST)
        .uri(format!(
            "/api/v1/sessions/{session_id}/files/{}/verify",
            job.meta.file_id
        ))
        .header("host", format!("{ip}:{port}"))
        .header("authorization", format!("Bearer {token}"))
        .header("content-type", "application/json")
        .body(full_body(serde_json::to_vec(&verify_req)?))?;

    let verify_res = match sender.send_request(req).await {
        Ok(r) => r,
        Err(e) => {
            ctx.sessions.unregister_transfer_control(&transfer_id);
            if control.is_cancelled() {
                emit_terminal(TransferStatus::Cancelled, None, Some("Cancelled".to_string()));
                return Ok(());
            }
            emit_terminal(TransferStatus::Failed, None, Some(e.to_string()));
            return Err(e.into());
        }
    };
    ctx.sessions.unregister_transfer_control(&transfer_id);

    let v_status = verify_res.status();
    let v_bytes = match verify_res.into_body().collect().await {
        Ok(c) => c.to_bytes(),
        Err(e) => {
            emit_terminal(TransferStatus::Failed, None, Some(e.to_string()));
            return Err(e.into());
        }
    };
    if v_status != StatusCode::OK {
        let msg = format!("BLAKE3 verification rejected by host (HTTP {v_status})");
        emit_terminal(TransferStatus::Failed, None, Some(msg.clone()));
        return Err(anyhow!(msg));
    }
    let verified: VerifyFileResponse = match serde_json::from_slice(&v_bytes) {
        Ok(v) => v,
        Err(e) => {
            emit_terminal(TransferStatus::Failed, None, Some(e.to_string()));
            return Err(e.into());
        }
    };
    if !verified.verified {
        let msg = "BLAKE3 integrity mismatch".to_string();
        emit_terminal(TransferStatus::Failed, None, Some(msg.clone()));
        return Err(anyhow!(msg));
    }

    let hist = HistoryItem {
        id: uuid::Uuid::new_v4().to_string(),
        session_id: session_id.to_string(),
        peer_alias: peer_alias.to_string(),
        peer_os,
        kind: if category == FileCategory::Folders {
            HistoryKind::Folder
        } else {
            HistoryKind::File
        },
        title: job.meta.relative_path.clone().unwrap_or(job.meta.name.clone()),
        saved_path: None,
        text_content: None,
        size_bytes: total_bytes,
        direction: TransferDirection::Outgoing,
        status: TransferStatus::Completed,
        category,
        blake3_hex: Some(outcome.blake3_hex),
        created_at_ms: chrono::Utc::now().timestamp_millis(),
    };
    let _ = ctx.store.insert_history(&hist);

    emit_terminal(TransferStatus::Completed, verified.saved_path, None);
    let _ = ctx.events_tx.send(EngineEvent::HistoryChanged);
    Ok(())
}

pub async fn send_text_to_host(
    ctx: Arc<ClientContext>,
    session_id: &str,
    content: String,
) -> Result<TextMessageItem> {
    let (ip, port, fp, token, peer_alias, peer_os) = ctx
        .sessions
        .with_session(session_id, |s| {
            (
                s.peer_ip.clone(),
                s.peer_port,
                s.peer_fingerprint.clone(),
                s.token.clone(),
                s.peer_alias.clone(),
                s.peer_os,
            )
        })
        .ok_or_else(|| anyhow!("session not found"))?;
    let use_tls = ctx.config.read().unwrap().tls_enabled;

    let mut sender = open_http1_sender(&ip, port, use_tls, fp).await?;
    let req = Request::builder()
        .method(Method::POST)
        .uri(format!("/api/v1/sessions/{session_id}/messages"))
        .header("host", format!("{ip}:{port}"))
        .header("authorization", format!("Bearer {token}"))
        .header("content-type", "application/json")
        .body(full_body(serde_json::to_vec(&SendTextRequest {
            content: content.clone(),
        })?))?;

    let res = sender.send_request(req).await?;
    if res.status() != StatusCode::OK {
        return Err(anyhow!("failed to send text: HTTP {}", res.status()));
    }
    let mut msg: TextMessageItem =
        serde_json::from_slice(&res.into_body().collect().await?.to_bytes())?;
    msg.direction = TransferDirection::Outgoing;
    msg.sender_alias = ctx.self_device.alias.clone();

    let hist = HistoryItem {
        id: msg.message_id.clone(),
        session_id: session_id.to_string(),
        peer_alias,
        peer_os,
        kind: HistoryKind::Text,
        title: content.chars().take(80).collect(),
        saved_path: None,
        text_content: Some(content.clone()),
        size_bytes: content.len() as u64,
        direction: TransferDirection::Outgoing,
        status: TransferStatus::Completed,
        category: FileCategory::Other,
        blake3_hex: None,
        created_at_ms: msg.created_at_ms,
    };
    let _ = ctx.store.insert_history(&hist);
    let _ = ctx.events_tx.send(EngineEvent::HistoryChanged);
    Ok(msg)
}

pub async fn disconnect_remote(
    ctx: Arc<ClientContext>,
    session_id: &str,
) -> Result<()> {
    let Some((ip, port, fp, token)) = ctx.sessions.with_session(session_id, |s| {
        (
            s.peer_ip.clone(),
            s.peer_port,
            s.peer_fingerprint.clone(),
            s.token.clone(),
        )
    }) else {
        return Ok(());
    };
    let use_tls = ctx.config.read().unwrap().tls_enabled;
    if let Ok(mut sender) = open_http1_sender(&ip, port, use_tls, fp).await {
        if let Ok(req) = Request::builder()
            .method(Method::DELETE)
            .uri(format!("/api/v1/sessions/{session_id}"))
            .header("host", format!("{ip}:{port}"))
            .header("authorization", format!("Bearer {token}"))
            .body(full_body(Vec::new()))
        {
            let _ = tokio::time::timeout(Duration::from_secs(3), sender.send_request(req)).await;
        }
    }
    Ok(())
}
