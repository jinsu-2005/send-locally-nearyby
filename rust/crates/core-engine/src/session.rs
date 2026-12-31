use std::collections::HashMap;
use std::net::IpAddr;
use std::path::PathBuf;
use std::sync::{Arc, RwLock};
use std::time::{Duration, Instant};

use core_protocol::types::{
    DeviceOs, DiscoveredPeer, FileCategory, FileOfferItem, NetworkAdapterInfo,
    SessionApprovalState, SessionSseEvent, TextMessageItem, TransferProgressEvent, WebShareMode,
};
use rand::Rng;
use serde::{Deserialize, Serialize};
use tokio::sync::{broadcast, oneshot};

use crate::io_pipeline::{FileSource, TransferControl};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ActiveSessionSnapshot {
    pub session_id: String,
    pub is_host: bool,
    pub is_web_client: bool,
    pub peer_device_id: String,
    pub peer_alias: String,
    pub peer_os: DeviceOs,
    pub peer_ip: String,
    pub peer_port: u16,
    pub verification_code: String,
    pub approval_state: SessionApprovalState,
    pub offered_files_count: usize,
    pub messages_count: usize,
    pub connected_at_ms: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WebShareStateSnapshot {
    pub running: bool,
    pub bind_ip: String,
    pub port: u16,
    pub url: String,
    pub pin: String,
    pub require_pin: bool,
    pub use_https: bool,
    pub mode: WebShareMode,
    pub connected_clients: Vec<ActiveSessionSnapshot>,
    pub shared_files: Vec<FileOfferItem>,
    pub messages: Vec<TextMessageItem>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum EngineEvent {
    PeersChanged {
        peers: Vec<DiscoveredPeer>,
    },
    NetworkChanged {
        primary_ip: String,
        adapters: Vec<NetworkAdapterInfo>,
        qr_pairing: String,
    },
    IncomingSessionRequest {
        session_id: String,
        peer_alias: String,
        peer_os: DeviceOs,
        peer_ip: String,
        verification_code: String,
        item_count: u32,
        total_bytes: u64,
        preview_names: Vec<String>,
        free_disk_bytes: u64,
    },
    SessionUpdated {
        session: ActiveSessionSnapshot,
    },
    SessionClosed {
        session_id: String,
        reason: String,
    },
    TransferProgress {
        progress: TransferProgressEvent,
    },
    TextReceived {
        message: TextMessageItem,
    },
    WebShareChanged {
        state: WebShareStateSnapshot,
    },
    HistoryChanged,
    Warning {
        message: String,
    },
}

#[derive(Clone)]
pub struct OfferedLocalFile {
    pub meta: FileOfferItem,
    pub source: FileSource,
}

#[derive(Debug, Clone)]
pub struct IncomingFileReservation {
    pub file_id: String,
    pub meta: FileOfferItem,
    pub category: FileCategory,
    pub part_path: PathBuf,
    pub target_path: PathBuf,
    pub resume_key: String,
    pub resume_offset: u64,
    pub last_blake3_hex: Option<String>,
    pub bytes_received: u64,
    pub finalized: bool,
}

pub struct PeerSession {
    pub session_id: String,
    pub is_host: bool,
    pub is_web_client: bool,
    pub peer_device_id: String,
    pub peer_alias: String,
    pub peer_os: DeviceOs,
    pub peer_ip: String,
    pub peer_port: u16,
    pub peer_fingerprint: Option<String>,
    pub verification_code: String,
    pub token: String,
    pub approval_state: SessionApprovalState,
    pub connected_at_ms: i64,
    pub sse_tx: broadcast::Sender<SessionSseEvent>,
    /// Files offered BY us to the remote peer (for remote peer / browser to GET).
    pub offered_files: HashMap<String, OfferedLocalFile>,
    /// Files reserved BY the remote peer to PUT to us.
    pub incoming_files: HashMap<String, IncomingFileReservation>,
    pub messages: Vec<TextMessageItem>,
    /// Used when `ReceiveMode::Ask` awaits user Accept/Decline.
    pub approval_waiter: Option<oneshot::Sender<bool>>,
}

impl PeerSession {
    pub fn snapshot(&self) -> ActiveSessionSnapshot {
        ActiveSessionSnapshot {
            session_id: self.session_id.clone(),
            is_host: self.is_host,
            is_web_client: self.is_web_client,
            peer_device_id: self.peer_device_id.clone(),
            peer_alias: self.peer_alias.clone(),
            peer_os: self.peer_os,
            peer_ip: self.peer_ip.clone(),
            peer_port: self.peer_port,
            verification_code: self.verification_code.clone(),
            approval_state: self.approval_state,
            offered_files_count: self.offered_files.len(),
            messages_count: self.messages.len(),
            connected_at_ms: self.connected_at_ms,
        }
    }
}

struct PinAttemptState {
    failures: u32,
    locked_until: Option<Instant>,
}

pub struct SessionRegistry {
    sessions: RwLock<HashMap<String, PeerSession>>,
    /// Global files shared on Web Share (automatically offered to every current & newly joined browser).
    web_shared_files: RwLock<HashMap<String, OfferedLocalFile>>,
    web_messages: RwLock<Vec<TextMessageItem>>,
    web_pin: RwLock<String>,
    pin_limiter: RwLock<HashMap<IpAddr, PinAttemptState>>,
    transfer_controls: RwLock<HashMap<String, TransferControl>>,
}

impl SessionRegistry {
    pub fn new() -> Self {
        Self {
            sessions: RwLock::new(HashMap::new()),
            web_shared_files: RwLock::new(HashMap::new()),
            web_messages: RwLock::new(Vec::new()),
            web_pin: RwLock::new(generate_4_digit_pin()),
            pin_limiter: RwLock::new(HashMap::new()),
            transfer_controls: RwLock::new(HashMap::new()),
        }
    }

    pub fn current_pin(&self) -> String {
        self.web_pin.read().unwrap().clone()
    }

    pub fn regenerate_pin(&self) -> String {
        let pin = generate_4_digit_pin();
        *self.web_pin.write().unwrap() = pin.clone();
        self.pin_limiter.write().unwrap().clear();
        pin
    }

    /// Verify Web Share PIN with strict per-IP brute-force lockout (5 failures -> 60s lockout).
    pub fn verify_web_pin(&self, ip: IpAddr, candidate: &str, require_pin: bool) -> Result<(), PinError> {
        if !require_pin {
            return Ok(());
        }
        let now = Instant::now();
        {
            let limiter = self.pin_limiter.read().unwrap();
            if let Some(st) = limiter.get(&ip) {
                if let Some(until) = st.locked_until {
                    if until > now {
                        let secs = (until - now).as_secs().max(1);
                        return Err(PinError::RateLimited(secs));
                    }
                }
            }
        }

        let expected = self.web_pin.read().unwrap().clone();
        if constant_time_eq(expected.as_bytes(), candidate.trim().as_bytes()) {
            self.pin_limiter.write().unwrap().remove(&ip);
            return Ok(());
        }

        let mut limiter = self.pin_limiter.write().unwrap();
        let entry = limiter.entry(ip).or_insert(PinAttemptState {
            failures: 0,
            locked_until: None,
        });
        entry.failures += 1;
        if entry.failures >= 5 {
            entry.failures = 0;
            entry.locked_until = Some(now + Duration::from_secs(60));
            return Err(PinError::RateLimited(60));
        }
        Err(PinError::Invalid)
    }

    pub fn insert_session(&self, session: PeerSession) -> ActiveSessionSnapshot {
        let snap = session.snapshot();
        self.sessions
            .write()
            .unwrap()
            .insert(session.session_id.clone(), session);
        snap
    }

    pub fn get_snapshot(&self, session_id: &str) -> Option<ActiveSessionSnapshot> {
        self.sessions
            .read()
            .unwrap()
            .get(session_id)
            .map(|s| s.snapshot())
    }

    pub fn list_sessions(&self) -> Vec<ActiveSessionSnapshot> {
        let mut v: Vec<_> = self
            .sessions
            .read()
            .unwrap()
            .values()
            .map(|s| s.snapshot())
            .collect();
        v.sort_by(|a, b| b.connected_at_ms.cmp(&a.connected_at_ms));
        v
    }

    pub fn list_web_clients(&self) -> Vec<ActiveSessionSnapshot> {
        self.sessions
            .read()
            .unwrap()
            .values()
            .filter(|s| s.is_web_client)
            .map(|s| s.snapshot())
            .collect()
    }

    pub fn with_session<R>(&self, session_id: &str, f: impl FnOnce(&PeerSession) -> R) -> Option<R> {
        self.sessions.read().unwrap().get(session_id).map(f)
    }

    pub fn with_session_mut<R>(
        &self,
        session_id: &str,
        f: impl FnOnce(&mut PeerSession) -> R,
    ) -> Option<R> {
        self.sessions.write().unwrap().get_mut(session_id).map(f)
    }

    pub fn validate_token(&self, session_id: &str, token: &str) -> bool {
        self.sessions
            .read()
            .unwrap()
            .get(session_id)
            .map(|s| {
                s.approval_state == SessionApprovalState::Accepted
                    && constant_time_eq(s.token.as_bytes(), token.as_bytes())
            })
            .unwrap_or(false)
    }

    pub fn approve_session(&self, session_id: &str, accepted: bool) -> Option<ActiveSessionSnapshot> {
        let mut map = self.sessions.write().unwrap();
        let sess = map.get_mut(session_id)?;
        sess.approval_state = if accepted {
            SessionApprovalState::Accepted
        } else {
            SessionApprovalState::Rejected
        };
        if let Some(waiter) = sess.approval_waiter.take() {
            let _ = waiter.send(accepted);
        }
        if accepted {
            let _ = sess.sse_tx.send(SessionSseEvent::SessionApproved {
                session_id: sess.session_id.clone(),
                session_token: sess.token.clone(),
            });
        } else {
            let _ = sess.sse_tx.send(SessionSseEvent::SessionDeclined {
                session_id: sess.session_id.clone(),
                reason: "Declined by host".to_string(),
            });
        }
        let snap = sess.snapshot();
        if !accepted {
            map.remove(session_id);
        }
        Some(snap)
    }

    pub fn close_session(&self, session_id: &str, reason: &str) -> Option<ActiveSessionSnapshot> {
        let mut map = self.sessions.write().unwrap();
        let sess = map.remove(session_id)?;
        let _ = sess.sse_tx.send(SessionSseEvent::SessionClosed {
            session_id: sess.session_id.clone(),
            reason: reason.to_string(),
        });
        Some(sess.snapshot())
    }

    pub fn close_all_web_sessions(&self, reason: &str) {
        let ids: Vec<String> = self
            .sessions
            .read()
            .unwrap()
            .values()
            .filter(|s| s.is_web_client)
            .map(|s| s.session_id.clone())
            .collect();
        for id in ids {
            self.close_session(&id, reason);
        }
    }

    pub fn broadcast_web_mode(&self, mode: WebShareMode) {
        let map = self.sessions.read().unwrap();
        for sess in map.values().filter(|s| s.is_web_client) {
            let _ = sess.sse_tx.send(SessionSseEvent::ModeChanged { mode });
        }
    }

    pub fn web_sse_receiver_count(&self, session_id: &str) -> Option<(bool, usize)> {
        self.sessions
            .read()
            .unwrap()
            .get(session_id)
            .map(|s| (s.is_web_client, s.sse_tx.receiver_count()))
    }

    pub fn add_web_shared_files(&self, files: Vec<OfferedLocalFile>, host_alias: &str) {
        let mut added = Vec::new();
        {
            let mut global = self.web_shared_files.write().unwrap();
            for f in files {
                // Deduplicate identical file re-picks so Shared Stream stays clean!
                let already = global.values().any(|existing| {
                    existing.meta.name == f.meta.name
                        && existing.meta.relative_path == f.meta.relative_path
                        && existing.meta.size_bytes == f.meta.size_bytes
                });
                if !already {
                    global.insert(f.meta.file_id.clone(), f.clone());
                    added.push(f);
                }
            }
        }
        if added.is_empty() {
            return;
        }
        // Push immediately over SSE to every connected browser!
        let mut map = self.sessions.write().unwrap();
        for sess in map.values_mut().filter(|s| s.is_web_client) {
            for f in &added {
                sess.offered_files
                    .insert(f.meta.file_id.clone(), f.clone());
                let _ = sess.sse_tx.send(SessionSseEvent::ItemOffered {
                    session_id: sess.session_id.clone(),
                    sender_alias: host_alias.to_string(),
                    item: f.meta.clone(),
                    download_url: format!(
                        "/api/v1/sessions/{}/files/{}",
                        sess.session_id, f.meta.file_id
                    ),
                });
            }
        }
    }

    pub fn remove_web_shared_file(&self, file_id: &str) {
        self.web_shared_files.write().unwrap().remove(file_id);
        let mut map = self.sessions.write().unwrap();
        for sess in map.values_mut().filter(|s| s.is_web_client) {
            sess.offered_files.remove(file_id);
            let _ = sess.sse_tx.send(SessionSseEvent::ItemRemoved {
                session_id: sess.session_id.clone(),
                file_id: file_id.to_string(),
            });
        }
    }

    pub fn clear_web_shared_files(&self) {
        self.web_shared_files.write().unwrap().clear();
    }

    pub fn clear_web_messages(&self) {
        self.web_messages.write().unwrap().clear();
    }

    pub fn list_web_shared_files(&self) -> Vec<OfferedLocalFile> {
        self.web_shared_files
            .read()
            .unwrap()
            .values()
            .cloned()
            .collect()
    }

    pub fn push_web_host_message(&self, msg: TextMessageItem) {
        self.web_messages.write().unwrap().push(msg.clone());
        let mut map = self.sessions.write().unwrap();
        for sess in map.values_mut().filter(|s| s.is_web_client) {
            sess.messages.push(msg.clone());
            let _ = sess
                .sse_tx
                .send(SessionSseEvent::TextReceived { message: msg.clone() });
        }
    }

    pub fn push_web_guest_message(&self, from_session_id: &str, msg: TextMessageItem) {
        self.web_messages.write().unwrap().push(msg.clone());
        let mut map = self.sessions.write().unwrap();
        for sess in map
            .values_mut()
            .filter(|s| s.is_web_client && s.session_id != from_session_id)
        {
            sess.messages.push(msg.clone());
            let _ = sess
                .sse_tx
                .send(SessionSseEvent::TextReceived { message: msg.clone() });
        }
    }

    pub fn list_web_messages(&self) -> Vec<TextMessageItem> {
        self.web_messages.read().unwrap().clone()
    }

    pub fn register_transfer_control(&self, transfer_id: &str, ctrl: TransferControl) {
        self.transfer_controls
            .write()
            .unwrap()
            .insert(transfer_id.to_string(), ctrl);
    }

    pub fn unregister_transfer_control(&self, transfer_id: &str) {
        self.transfer_controls.write().unwrap().remove(transfer_id);
    }

    pub fn pause_transfer(&self, transfer_id: &str) -> bool {
        if let Some(c) = self.transfer_controls.read().unwrap().get(transfer_id) {
            c.pause();
            true
        } else {
            false
        }
    }

    pub fn resume_transfer(&self, transfer_id: &str) -> bool {
        if let Some(c) = self.transfer_controls.read().unwrap().get(transfer_id) {
            c.resume();
            true
        } else {
            false
        }
    }

    pub fn cancel_transfer(&self, transfer_id: &str) -> bool {
        if let Some(c) = self.transfer_controls.read().unwrap().get(transfer_id) {
            c.cancel();
            true
        } else {
            false
        }
    }
}

#[derive(Debug, thiserror::Error)]
pub enum PinError {
    #[error("Invalid PIN")]
    Invalid,
    #[error("Too many failed attempts. Try again in {0}s.")]
    RateLimited(u64),
}

pub fn generate_4_digit_pin() -> String {
    let mut rng = rand::rng();
    format!("{:04}", rng.random_range(0..10000u32))
}

pub fn generate_session_token() -> String {
    format!(
        "{}{}",
        uuid::Uuid::new_v4().simple(),
        uuid::Uuid::new_v4().simple()
    )
}

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (x, y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

pub type SharedSessionRegistry = Arc<SessionRegistry>;
