use std::path::PathBuf;
use std::sync::{Arc, OnceLock};

use anyhow::{anyhow, Result};
use core_engine::LocalShareEngine;
use core_protocol::types::{DeviceOs, DiscoveredPeer, HistoryKind, ReceiveMode, WebShareMode};
use tokio::sync::Mutex;

use crate::frb_generated::StreamSink;

static RUNTIME: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
static ENGINE: OnceLock<Mutex<Option<Arc<LocalShareEngine>>>> = OnceLock::new();

fn rt() -> &'static tokio::runtime::Runtime {
    RUNTIME.get_or_init(|| {
        // Bound worker threads to 2..4 to keep idle & active desktop RAM ultra-low
        // while easily saturating gigabit / Wi-Fi 6/7 LAN speeds.
        let workers = std::thread::available_parallelism()
            .map(|n| n.get().clamp(2, 4))
            .unwrap_or(2);
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(workers)
            .max_blocking_threads(8)
            .enable_all()
            .thread_name("localshare-rt")
            .build()
            .expect("build tokio runtime")
    })
}

fn engine_slot() -> &'static Mutex<Option<Arc<LocalShareEngine>>> {
    ENGINE.get_or_init(|| Mutex::new(None))
}

async fn get_engine() -> Result<Arc<LocalShareEngine>> {
    let guard = engine_slot().lock().await;
    guard
        .as_ref()
        .cloned()
        .ok_or_else(|| anyhow!("Engine not initialized"))
}

/// Initialize the Rust core engine, SQLite store, TLS identity, App listener, and LAN discovery.
/// Returns JSON of the initial engine status snapshot.
pub async fn init_engine(
    data_dir: String,
    default_save_dir: String,
    default_alias: String,
    enable_discovery: bool,
) -> Result<String> {
    let mut slot = engine_slot().lock().await;
    if let Some(existing) = slot.as_ref() {
        return Ok(build_bootstrap_json(existing));
    }

    let eng = LocalShareEngine::initialize(
        PathBuf::from(data_dir),
        PathBuf::from(default_save_dir),
        default_alias,
    )?;

    let eng_start = Arc::clone(&eng);
    rt().spawn(async move { eng_start.start_services(enable_discovery).await })
        .await??;

    let json = build_bootstrap_json(&eng);
    *slot = Some(eng);
    Ok(json)
}

fn build_bootstrap_json(eng: &LocalShareEngine) -> String {
    let payload = serde_json::json!({
        "config": eng.config(),
        "device_info": eng.device_info(),
        "primary_ip": eng.primary_ip(),
        "adapters": eng.list_adapters(),
        "qr_pairing": eng.qr_pairing_json(),
        "web_share": eng.web_share_snapshot(),
        "sessions": eng.list_active_sessions(),
        "peers": eng.list_peers(),
    });
    serde_json::to_string(&payload).unwrap_or_else(|_| "{}".to_string())
}

/// Subscribe to all real-time Rust engine events (peers, incoming session prompts, live transfer
/// MB/s progress, incoming text, Web Share updates, history updates) as JSON strings.
pub fn subscribe_events(sink: StreamSink<String>) -> Result<()> {
    rt().spawn(async move {
        let Ok(eng) = get_engine().await else {
            return;
        };
        let mut rx = eng.subscribe_events();
        loop {
            match rx.recv().await {
                Ok(evt) => {
                    if let Ok(json) = serde_json::to_string(&evt) {
                        if sink.add(json).is_err() {
                            break;
                        }
                    }
                }
                Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
                Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
            }
        }
    });
    Ok(())
}

pub async fn get_status_json() -> Result<String> {
    let eng = get_engine().await?;
    Ok(build_bootstrap_json(&eng))
}

pub async fn shutdown_engine() -> Result<()> {
    let mut slot = engine_slot().lock().await;
    if let Some(eng) = slot.take() {
        eng.shutdown();
    }
    Ok(())
}

// ---------------- Discovery Hooks (Native NsdManager / Bonjour) ----------------

pub async fn upsert_native_peer(
    device_id: String,
    alias: String,
    os: String,
    ip: String,
    port: u16,
    fingerprint: String,
    source: String,
) -> Result<()> {
    let eng = get_engine().await?;
    let parsed_os: DeviceOs =
        serde_json::from_str(&format!("\"{}\"", os.to_ascii_lowercase()))
            .unwrap_or(DeviceOs::Unknown);
    eng.upsert_native_discovered_peer(DiscoveredPeer {
        device_id,
        alias,
        os: parsed_os,
        ip,
        port,
        cert_fingerprint_sha256: fingerprint,
        discovery_source: source,
        last_seen_ms: chrono::Utc::now().timestamp_millis(),
    });
    Ok(())
}

pub async fn remove_native_peer(device_id: String) -> Result<()> {
    let eng = get_engine().await?;
    eng.remove_native_discovered_peer(&device_id);
    Ok(())
}

pub async fn refresh_discovery() -> Result<()> {
    let eng = get_engine().await?;
    eng.trigger_discovery_refresh();
    Ok(())
}

// ---------------- Bidirectional Peer Sessions ----------------

pub async fn connect_to_peer(
    ip: String,
    port: u16,
    pinned_fingerprint: Option<String>,
    item_count: u32,
    total_bytes: u64,
    preview_names: Vec<String>,
) -> Result<String> {
    let eng = get_engine().await?;
    let summary = if item_count > 0 || !preview_names.is_empty() {
        Some(core_protocol::types::BatchSummary {
            item_count,
            total_bytes,
            preview_names,
        })
    } else {
        None
    };
    let snap = rt()
        .spawn(async move { eng.connect_to_peer(ip, port, pinned_fingerprint, summary).await })
        .await??;
    Ok(serde_json::to_string(&snap)?)
}

pub async fn respond_to_incoming_session(session_id: String, accept: bool) -> Result<String> {
    let eng = get_engine().await?;
    let snap = eng.respond_to_incoming_session(&session_id, accept);
    Ok(serde_json::to_string(&snap)?)
}

pub async fn send_paths_in_session(session_id: String, paths: Vec<String>) -> Result<()> {
    let eng = get_engine().await?;
    let pbufs: Vec<PathBuf> = paths.into_iter().map(PathBuf::from).collect();
    rt().spawn(async move { eng.send_paths_in_session(&session_id, pbufs).await })
        .await?
}

/// Zero-copy Android SAF file descriptor transfer entry point.
pub async fn send_raw_fd_in_session(
    session_id: String,
    fd: i32,
    file_name: String,
    relative_path: Option<String>,
    size_bytes: u64,
) -> Result<()> {
    #[cfg(unix)]
    {
        let eng = get_engine().await?;
        rt().spawn(async move {
            eng.send_raw_fd_in_session(&session_id, fd, file_name, relative_path, size_bytes)
                .await
        })
        .await?
    }
    #[cfg(not(unix))]
    {
        let _ = (session_id, fd, file_name, relative_path, size_bytes);
        Err(anyhow!("Raw FD transfer is only supported on Unix/Android"))
    }
}

pub async fn send_text_in_session(session_id: String, content: String) -> Result<String> {
    let eng = get_engine().await?;
    let msg = rt()
        .spawn(async move { eng.send_text_in_session(&session_id, content).await })
        .await??;
    Ok(serde_json::to_string(&msg)?)
}

pub async fn disconnect_session(session_id: String) -> Result<()> {
    let eng = get_engine().await?;
    rt().spawn(async move { eng.disconnect_session(&session_id).await })
        .await?
}

// ---------------- Transfer Controls ----------------

pub async fn pause_transfer(transfer_id: String) -> Result<bool> {
    let eng = get_engine().await?;
    Ok(eng.pause_transfer(&transfer_id))
}

pub async fn resume_transfer(transfer_id: String) -> Result<bool> {
    let eng = get_engine().await?;
    Ok(eng.resume_transfer(&transfer_id))
}

pub async fn cancel_transfer(transfer_id: String) -> Result<bool> {
    let eng = get_engine().await?;
    Ok(eng.cancel_transfer(&transfer_id))
}

// ---------------- Web Share ----------------

pub async fn start_web_share(bind_ip: Option<String>, port: Option<u16>) -> Result<String> {
    let eng = get_engine().await?;
    let snap = rt()
        .spawn(async move { eng.start_web_share(bind_ip, port).await })
        .await??;
    Ok(serde_json::to_string(&snap)?)
}

pub async fn stop_web_share() -> Result<String> {
    let eng = get_engine().await?;
    Ok(serde_json::to_string(&eng.stop_web_share())?)
}

pub async fn set_web_share_mode(mode: String) -> Result<String> {
    let eng = get_engine().await?;
    let parsed: WebShareMode = serde_json::from_str(&format!("\"{mode}\""))
        .unwrap_or(WebShareMode::TwoWay);
    let snap = eng.set_web_share_mode(parsed)?;
    Ok(serde_json::to_string(&snap)?)
}

pub async fn regenerate_web_pin() -> Result<String> {
    let eng = get_engine().await?;
    Ok(serde_json::to_string(&eng.regenerate_web_pin())?)
}

pub async fn kick_web_client(session_id: String) -> Result<String> {
    let eng = get_engine().await?;
    Ok(serde_json::to_string(&eng.kick_web_client(&session_id))?)
}

pub async fn share_paths_on_web(paths: Vec<String>) -> Result<String> {
    let eng = get_engine().await?;
    let pbufs: Vec<PathBuf> = paths.into_iter().map(PathBuf::from).collect();
    let snap = eng.share_paths_on_web(pbufs)?;
    Ok(serde_json::to_string(&snap)?)
}

pub async fn remove_web_shared_file(file_id: String) -> Result<String> {
    let eng = get_engine().await?;
    Ok(serde_json::to_string(&eng.remove_web_shared_file(&file_id))?)
}

pub async fn send_text_on_web(content: String) -> Result<String> {
    let eng = get_engine().await?;
    let msg = eng.send_text_on_web(content)?;
    Ok(serde_json::to_string(&msg)?)
}

// ---------------- Settings, History & Diagnostics ----------------

#[allow(clippy::too_many_arguments)]
pub async fn update_settings(
    alias: Option<String>,
    save_dir: Option<String>,
    organize_by_type: Option<bool>,
    receive_mode: Option<String>,
    app_port: Option<u16>,
    web_share_port: Option<u16>,
    tls_enabled: Option<bool>,
    require_pin: Option<bool>,
    web_share_https: Option<bool>,
    selected_bind_ip: Option<String>,
) -> Result<String> {
    let eng = get_engine().await?;
    let parsed_rm = receive_mode
        .as_deref()
        .and_then(|s| serde_json::from_str::<ReceiveMode>(&format!("\"{s}\"")).ok());
    let bind_opt = selected_bind_ip.map(|ip| if ip.is_empty() { None } else { Some(ip) });
    let cfg = eng.update_settings(
        alias,
        save_dir.map(PathBuf::from),
        organize_by_type,
        parsed_rm,
        app_port,
        web_share_port,
        tls_enabled,
        require_pin,
        web_share_https,
        bind_opt,
    )?;
    Ok(serde_json::to_string(&cfg)?)
}

pub async fn list_history(
    limit: u32,
    filter_kind: Option<String>,
    query: Option<String>,
) -> Result<String> {
    let eng = get_engine().await?;
    let fk = filter_kind
        .as_deref()
        .and_then(|s| serde_json::from_str::<HistoryKind>(&format!("\"{s}\"")).ok());
    let items = eng.list_history(limit, fk, query.as_deref())?;
    Ok(serde_json::to_string(&items)?)
}

pub async fn delete_history_item(id: String) -> Result<()> {
    let eng = get_engine().await?;
    eng.delete_history_item(&id)
}

pub async fn clear_history() -> Result<()> {
    let eng = get_engine().await?;
    eng.clear_history()
}

pub async fn run_diagnostics() -> Result<String> {
    let eng = get_engine().await?;
    let report = rt().spawn(async move { eng.run_diagnostics().await }).await?;
    Ok(serde_json::to_string(&report)?)
}
