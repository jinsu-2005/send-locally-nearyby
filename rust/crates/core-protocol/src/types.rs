use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DeviceOs {
    Android,
    Ios,
    Windows,
    Linux,
    Macos,
    Web,
    Unknown,
}

impl DeviceOs {
    pub fn current() -> Self {
        #[cfg(target_os = "android")]
        {
            Self::Android
        }
        #[cfg(target_os = "ios")]
        {
            Self::Ios
        }
        #[cfg(target_os = "windows")]
        {
            Self::Windows
        }
        #[cfg(target_os = "linux")]
        {
            Self::Linux
        }
        #[cfg(target_os = "macos")]
        {
            Self::Macos
        }
        #[cfg(not(any(
            target_os = "android",
            target_os = "ios",
            target_os = "windows",
            target_os = "linux",
            target_os = "macos"
        )))]
        {
            Self::Unknown
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ReceiveMode {
    /// Do Not Disturb: reject incoming connection/transfer requests.
    Off,
    /// Prompt user once per session before accepting.
    Ask,
    /// Automatically accept and save incoming transfers.
    AutoSave,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WebShareMode {
    /// Guests can both upload to host and download from host.
    TwoWay,
    /// Guests can only download files/text offered by host.
    DownloadOnly,
    /// Guests can only upload files/text to host.
    UploadOnly,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TransferDirection {
    Incoming,
    Outgoing,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TransferStatus {
    Pending,
    Active,
    Paused,
    Completed,
    Failed,
    Cancelled,
    Declined,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FileCategory {
    Images,
    Videos,
    Audio,
    Documents,
    Archives,
    Apps,
    Folders,
    Other,
}

impl FileCategory {
    pub fn folder_name(self) -> &'static str {
        match self {
            Self::Images => "Images",
            Self::Videos => "Videos",
            Self::Audio => "Audio",
            Self::Documents => "Documents",
            Self::Archives => "Archives",
            Self::Apps => "Apps",
            Self::Folders => "Folders",
            Self::Other => "Other",
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DeviceInfo {
    pub device_id: String,
    pub alias: String,
    pub os: DeviceOs,
    pub protocol_version: String,
    pub app_port: u16,
    pub cert_fingerprint_sha256: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DiscoveredPeer {
    pub device_id: String,
    pub alias: String,
    pub os: DeviceOs,
    pub ip: String,
    pub port: u16,
    pub cert_fingerprint_sha256: String,
    pub discovery_source: String,
    pub last_seen_ms: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SessionConnectRequest {
    pub client_device: DeviceInfo,
    #[serde(default)]
    pub pin: Option<String>,
    #[serde(default)]
    pub is_web_client: bool,
    #[serde(default)]
    pub requested_items_summary: Option<BatchSummary>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BatchSummary {
    pub item_count: u32,
    pub total_bytes: u64,
    pub preview_names: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SessionConnectResponse {
    pub session_id: String,
    pub status: SessionApprovalState,
    pub session_token: Option<String>,
    pub host_device: DeviceInfo,
    pub verification_code: String,
    pub web_share_mode: Option<WebShareMode>,
    pub free_disk_bytes: u64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SessionApprovalState {
    Accepted,
    PendingApproval,
    Rejected,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FileOfferItem {
    pub file_id: String,
    pub name: String,
    /// Relative path inside a folder transfer (e.g. "Trip/day1/img.jpg"), or None for standalone files.
    #[serde(default)]
    pub relative_path: Option<String>,
    pub size_bytes: u64,
    #[serde(default)]
    pub mime_type: Option<String>,
    /// Optional stable fingerprint/key to enable cross-drop resume matching.
    #[serde(default)]
    pub resume_key: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OfferBatchRequest {
    pub items: Vec<FileOfferItem>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FileOfferDecision {
    pub file_id: String,
    pub accepted: bool,
    pub resume_offset: u64,
    pub category: FileCategory,
    #[serde(default)]
    pub reject_reason: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OfferBatchResponse {
    pub session_id: String,
    pub decisions: Vec<FileOfferDecision>,
    pub free_disk_bytes: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct VerifyFileRequest {
    pub blake3_hex: String,
    pub total_bytes: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct VerifyFileResponse {
    pub file_id: String,
    pub verified: bool,
    pub bytes_received: u64,
    pub computed_blake3_hex: String,
    #[serde(default)]
    pub saved_path: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SendTextRequest {
    pub content: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TextMessageItem {
    pub message_id: String,
    pub session_id: String,
    pub sender_alias: String,
    pub direction: TransferDirection,
    pub content: String,
    pub is_url: bool,
    pub created_at_ms: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum SessionSseEvent {
    SessionReady {
        session_id: String,
        host_alias: String,
        mode: WebShareMode,
    },
    SessionApproved {
        session_id: String,
        session_token: String,
    },
    SessionDeclined {
        session_id: String,
        reason: String,
    },
    ItemOffered {
        session_id: String,
        sender_alias: String,
        item: FileOfferItem,
        download_url: String,
    },
    ItemRemoved {
        session_id: String,
        file_id: String,
    },
    FileCompleted {
        session_id: String,
        file_id: String,
        file_name: String,
        size_bytes: u64,
        direction: TransferDirection,
    },
    TransferCancelled {
        session_id: String,
        file_id: String,
    },
    TextReceived {
        message: TextMessageItem,
    },
    ModeChanged {
        mode: WebShareMode,
    },
    SessionClosed {
        session_id: String,
        reason: String,
    },
    Heartbeat {
        ts_ms: i64,
    },
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TransferProgressEvent {
    pub transfer_id: String,
    pub session_id: String,
    pub file_id: String,
    pub file_name: String,
    pub peer_alias: String,
    pub direction: TransferDirection,
    pub bytes_transferred: u64,
    pub total_bytes: u64,
    pub speed_bytes_per_sec: f64,
    pub eta_seconds: Option<u64>,
    pub status: TransferStatus,
    pub category: FileCategory,
    #[serde(default)]
    pub saved_path: Option<String>,
    #[serde(default)]
    pub error: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HistoryItem {
    pub id: String,
    pub session_id: String,
    pub peer_alias: String,
    pub peer_os: DeviceOs,
    pub kind: HistoryKind,
    pub title: String,
    #[serde(default)]
    pub saved_path: Option<String>,
    #[serde(default)]
    pub text_content: Option<String>,
    pub size_bytes: u64,
    pub direction: TransferDirection,
    pub status: TransferStatus,
    pub category: FileCategory,
    #[serde(default)]
    pub blake3_hex: Option<String>,
    pub created_at_ms: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum HistoryKind {
    File,
    Folder,
    Text,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct NetworkAdapterInfo {
    pub name: String,
    pub ip: String,
    pub subnet_broadcast: Option<String>,
    pub is_virtual: bool,
    pub is_loopback: bool,
    pub score: i32,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct QrPairingPayload {
    pub v: u8,
    pub mode: String,
    pub ip: String,
    pub port: u16,
    #[serde(default)]
    pub fp: Option<String>,
    #[serde(default)]
    pub alias: Option<String>,
}

/// Detect whether a text snippet is a direct HTTP(S) URL.
pub fn is_likely_url(text: &str) -> bool {
    let trimmed = text.trim();
    (trimmed.starts_with("https://") || trimmed.starts_with("http://"))
        && !trimmed.contains(char::is_whitespace)
        && trimmed.len() > 10
}

/// Derive a human-friendly 4-character SAS verification code from two SHA-256 cert fingerprints.
pub fn derive_verification_code(fp_a: &str, fp_b: &str) -> String {
    let (first, second) = if fp_a <= fp_b {
        (fp_a, fp_b)
    } else {
        (fp_b, fp_a)
    };
    let mut hasher = blake3::Hasher::new();
    hasher.update(first.as_bytes());
    hasher.update(b"::");
    hasher.update(second.as_bytes());
    let digest = hasher.finalize();
    let bytes = digest.as_bytes();
    // Unambiguous alphabet (excludes 0/O, 1/I/L)
    const ALPHABET: &[u8] = b"23456789ABCDEFGHJKMNPQRSTUVWXYZ";
    (0..4)
        .map(|i| {
            let idx = (bytes[i] as usize) % ALPHABET.len();
            ALPHABET[idx] as char
        })
        .collect()
}
