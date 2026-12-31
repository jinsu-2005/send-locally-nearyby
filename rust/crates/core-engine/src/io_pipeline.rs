use std::fs::{File, OpenOptions};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use anyhow::{anyhow, Context, Result};
use bytes::{Bytes, BytesMut};
use tokio::sync::{mpsc, Notify};
use tokio_util::sync::CancellationToken;

/// 512 KiB I/O chunk size — minimizes blocking-thread handoffs while keeping RAM flat (~6-12 MB/stream).
pub const STREAM_CHUNK_SIZE: usize = 512 * 1024;
pub const CHANNEL_DEPTH: usize = 6;
pub const LARGE_FILE_THRESHOLD: u64 = 8 * 1024 * 1024;

#[derive(Debug, Clone)]
pub enum FileSource {
    Path(PathBuf),
    /// Zero-copy OS file descriptor (used by Android SAF `ParcelFileDescriptor.detachFd()`).
    #[cfg(unix)]
    RawFd {
        fd: i32,
        name: String,
        size: u64,
    },
}

impl FileSource {
    pub fn open_std_file(&self) -> Result<File> {
        match self {
            FileSource::Path(p) => File::open(p).with_context(|| format!("open file {}", p.display())),
            #[cfg(unix)]
            FileSource::RawFd { fd, .. } => {
                use std::os::unix::io::FromRawFd;
                // SAFETY: Android Kotlin side passes a detached/owned fd dedicated to this transfer.
                let f = unsafe { File::from_raw_fd(*fd) };
                Ok(f)
            }
        }
    }

    pub fn metadata_size(&self) -> Result<u64> {
        match self {
            FileSource::Path(p) => Ok(std::fs::metadata(p)?.len()),
            #[cfg(unix)]
            FileSource::RawFd { size, .. } => Ok(*size),
        }
    }
}

#[derive(Clone, Default)]
pub struct TransferControl {
    paused: Arc<AtomicBool>,
    resume_notify: Arc<Notify>,
    cancel: CancellationToken,
}

impl TransferControl {
    pub fn new() -> Self {
        Self {
            paused: Arc::new(AtomicBool::new(false)),
            resume_notify: Arc::new(Notify::new()),
            cancel: CancellationToken::new(),
        }
    }

    pub fn pause(&self) {
        self.paused.store(true, Ordering::SeqCst);
    }

    pub fn resume(&self) {
        self.paused.store(false, Ordering::SeqCst);
        self.resume_notify.notify_waiters();
    }

    pub fn cancel(&self) {
        self.cancel.cancel();
        self.resume_notify.notify_waiters();
    }

    pub fn is_paused(&self) -> bool {
        self.paused.load(Ordering::SeqCst)
    }

    pub fn is_cancelled(&self) -> bool {
        self.cancel.is_cancelled()
    }

    pub fn cancel_token(&self) -> CancellationToken {
        self.cancel.clone()
    }

    pub async fn wait_if_paused(&self) -> bool {
        while self.paused.load(Ordering::SeqCst) {
            if self.cancel.is_cancelled() {
                return false;
            }
            tokio::select! {
                _ = self.cancel.cancelled() => return false,
                _ = self.resume_notify.notified() => {}
            }
        }
        !self.cancel.is_cancelled()
    }

    pub fn wait_if_paused_blocking(&self) -> bool {
        while self.paused.load(Ordering::SeqCst) {
            if self.cancel.is_cancelled() {
                return false;
            }
            std::thread::sleep(Duration::from_millis(40));
        }
        !self.cancel.is_cancelled()
    }
}

#[derive(Debug, Clone)]
pub struct StreamOutcome {
    pub bytes_processed: u64,
    pub total_bytes_including_offset: u64,
    pub blake3_hex: String,
}

/// Callback invoked periodically (~120ms) with `(total_bytes_including_offset, speed_bps)`.
pub type ProgressCallback = Arc<dyn Fn(u64, f64) + Send + Sync>;

/// Spawn a dedicated blocking disk reader feeding 512 KiB chunks over a bounded channel
/// while computing BLAKE3 inline in a single pass.
pub fn spawn_file_reader(
    source: FileSource,
    start_offset: u64,
    control: TransferControl,
    on_progress: Option<ProgressCallback>,
) -> (
    mpsc::Receiver<std::io::Result<Bytes>>,
    tokio::task::JoinHandle<Result<StreamOutcome>>,
) {
    spawn_file_reader_opts(source, start_offset, control, on_progress, true)
}

/// Same as `spawn_file_reader`, with `compute_hash = false` for plain browser HTTP downloads
/// (enables instant Range seeks on multi-GB videos with zero wasted CPU hashing).
pub fn spawn_file_reader_opts(
    source: FileSource,
    start_offset: u64,
    control: TransferControl,
    on_progress: Option<ProgressCallback>,
    compute_hash: bool,
) -> (
    mpsc::Receiver<std::io::Result<Bytes>>,
    tokio::task::JoinHandle<Result<StreamOutcome>>,
) {
    let (tx, rx) = mpsc::channel::<std::io::Result<Bytes>>(CHANNEL_DEPTH);
    let rt = tokio::runtime::Handle::current();

    let handle = tokio::task::spawn_blocking(move || -> Result<StreamOutcome> {
        let mut file = source.open_std_file()?;
        let mut hasher = if compute_hash {
            Some(blake3::Hasher::new())
        } else {
            None
        };

        // If resuming with BLAKE3 verification, hash the already-sent prefix sequentially;
        // for browser Range seeks (`compute_hash == false`), seek instantaneously in O(1)!
        if start_offset > 0 {
            if let Some(ref mut h) = hasher {
                let mut prefix_rem = start_offset;
                let mut tmp = vec![0u8; STREAM_CHUNK_SIZE];
                while prefix_rem > 0 {
                    if control.is_cancelled() {
                        return Err(anyhow!("transfer cancelled"));
                    }
                    let to_read = (prefix_rem as usize).min(tmp.len());
                    let n = file.read(&mut tmp[..to_read])?;
                    if n == 0 {
                        break;
                    }
                    h.update(&tmp[..n]);
                    prefix_rem -= n as u64;
                }
            }
            file.seek(SeekFrom::Start(start_offset))?;
        }

        let started = Instant::now();
        let mut last_tick = started;
        let mut bytes_sent_this_run: u64 = 0;

        loop {
            if !control.wait_if_paused_blocking() {
                return Err(anyhow!("transfer cancelled"));
            }

            let mut buf = BytesMut::with_capacity(STREAM_CHUNK_SIZE);
            buf.resize(STREAM_CHUNK_SIZE, 0);
            let n = file.read(&mut buf)?;
            if n == 0 {
                break;
            }
            buf.truncate(n);
            if let Some(ref mut h) = hasher {
                h.update(&buf);
            }
            let frozen = buf.freeze();

            match tx.try_send(Ok(frozen)) {
                Ok(()) => {}
                Err(mpsc::error::TrySendError::Closed(_)) => {
                    return Err(anyhow!("downstream network consumer closed"));
                }
                Err(mpsc::error::TrySendError::Full(item)) => {
                    let cancel_tok = control.cancel_token();
                    rt.block_on(async {
                        tokio::select! {
                            biased;
                            _ = cancel_tok.cancelled() => Err(anyhow!("transfer cancelled")),
                            res = tx.send(item) => res.map_err(|_| anyhow!("downstream network consumer closed")),
                        }
                    })?;
                }
            }

            bytes_sent_this_run += n as u64;
            let now = Instant::now();
            if let Some(ref cb) = on_progress {
                if now.duration_since(last_tick) >= Duration::from_millis(120) {
                    let elapsed = now.duration_since(started).as_secs_f64().max(0.001);
                    cb(start_offset + bytes_sent_this_run, bytes_sent_this_run as f64 / elapsed);
                    last_tick = now;
                }
            }
        }

        if control.is_cancelled() {
            return Err(anyhow!("transfer cancelled"));
        }

        let elapsed = started.elapsed().as_secs_f64().max(0.001);
        if let Some(ref cb) = on_progress {
            cb(start_offset + bytes_sent_this_run, bytes_sent_this_run as f64 / elapsed);
        }

        Ok(StreamOutcome {
            bytes_processed: bytes_sent_this_run,
            total_bytes_including_offset: start_offset + bytes_sent_this_run,
            blake3_hex: hasher
                .map(|h| h.finalize().to_hex().to_string())
                .unwrap_or_default(),
        })
    });

    (rx, handle)
}

/// Spawn a dedicated blocking disk writer that drains incoming `Bytes` chunks into `part_path`
/// at `start_offset` while computing inline BLAKE3 over the full file in a single pass.
pub fn spawn_file_writer(
    part_path: PathBuf,
    start_offset: u64,
    control: TransferControl,
    on_progress: Option<ProgressCallback>,
) -> (
    mpsc::Sender<Bytes>,
    tokio::task::JoinHandle<Result<StreamOutcome>>,
) {
    let (tx, mut rx) = mpsc::channel::<Bytes>(CHANNEL_DEPTH);

    let handle = tokio::task::spawn_blocking(move || -> Result<StreamOutcome> {
        if let Some(parent) = part_path.parent() {
            std::fs::create_dir_all(parent)
                .with_context(|| format!("create parent dir {}", parent.display()))?;
        }

        let mut file = OpenOptions::new()
            .create(true)
            .read(true)
            .write(true)
            .open(&part_path)
            .with_context(|| format!("open part file {}", part_path.display()))?;

        let mut hasher = blake3::Hasher::new();

        if start_offset > 0 {
            let existing_len = file.metadata()?.len();
            if existing_len < start_offset {
                return Err(anyhow!(
                    "resume offset {start_offset} exceeds existing part length {existing_len}"
                ));
            }
            file.seek(SeekFrom::Start(0))?;
            let mut rem = start_offset;
            let mut tmp = vec![0u8; STREAM_CHUNK_SIZE];
            while rem > 0 {
                if control.is_cancelled() {
                    return Err(anyhow!("transfer cancelled"));
                }
                let to_read = (rem as usize).min(tmp.len());
                let n = file.read(&mut tmp[..to_read])?;
                if n == 0 {
                    break;
                }
                hasher.update(&tmp[..n]);
                rem -= n as u64;
            }
            file.set_len(start_offset)?;
            file.seek(SeekFrom::Start(start_offset))?;
        } else {
            file.set_len(0)?;
            file.seek(SeekFrom::Start(0))?;
        }

        let started = Instant::now();
        let mut last_tick = started;
        let mut bytes_written_this_run: u64 = 0;
        let mut pending = Vec::with_capacity(STREAM_CHUNK_SIZE);

        while let Some(chunk) = rx.blocking_recv() {
            if !control.wait_if_paused_blocking() {
                return Err(anyhow!("transfer cancelled"));
            }
            hasher.update(&chunk);
            bytes_written_this_run += chunk.len() as u64;

            if pending.len() + chunk.len() >= STREAM_CHUNK_SIZE {
                if !pending.is_empty() {
                    file.write_all(&pending)?;
                    pending.clear();
                }
                if chunk.len() >= STREAM_CHUNK_SIZE {
                    file.write_all(&chunk)?;
                } else {
                    pending.extend_from_slice(&chunk);
                }
            } else {
                pending.extend_from_slice(&chunk);
            }

            let now = Instant::now();
            if let Some(ref cb) = on_progress {
                if now.duration_since(last_tick) >= Duration::from_millis(120) {
                    let elapsed = now.duration_since(started).as_secs_f64().max(0.001);
                    cb(
                        start_offset + bytes_written_this_run,
                        bytes_written_this_run as f64 / elapsed,
                    );
                    last_tick = now;
                }
            }
        }

        if control.is_cancelled() {
            return Err(anyhow!("transfer cancelled"));
        }

        if !pending.is_empty() {
            file.write_all(&pending)?;
            pending.clear();
        }
        file.flush()?;

        let elapsed = started.elapsed().as_secs_f64().max(0.001);
        if let Some(ref cb) = on_progress {
            cb(
                start_offset + bytes_written_this_run,
                bytes_written_this_run as f64 / elapsed,
            );
        }

        Ok(StreamOutcome {
            bytes_processed: bytes_written_this_run,
            total_bytes_including_offset: start_offset + bytes_written_this_run,
            blake3_hex: hasher.finalize().to_hex().to_string(),
        })
    });

    (tx, handle)
}

/// Query free disk space available at `dir` (creating ancestors if needed or falling back to parent).
pub fn available_disk_bytes(dir: &Path) -> u64 {
    let mut probe = dir;
    while !probe.exists() {
        match probe.parent() {
            Some(p) => probe = p,
            None => return 0,
        }
    }
    fs4::available_space(probe).unwrap_or(0)
}

/// Recursively collect files inside `folder` preserving their relative path rooted at `folder`'s name.
pub fn collect_folder_files(folder: &Path) -> Result<Vec<(PathBuf, String, u64)>> {
    let root_name = folder
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("Folder")
        .to_string();
    let mut out = Vec::new();
    walk_recursive(folder, &root_name, &mut out)?;
    Ok(out)
}

fn walk_recursive(
    dir: &Path,
    prefix: &str,
    out: &mut Vec<(PathBuf, String, u64)>,
) -> Result<()> {
    for entry in std::fs::read_dir(dir)? {
        let entry = entry?;
        let path = entry.path();
        let meta = entry.metadata()?;
        let name = entry.file_name().to_string_lossy().to_string();
        let rel = format!("{prefix}/{name}");
        if meta.is_dir() {
            walk_recursive(&path, &rel, out)?;
        } else if meta.is_file() {
            out.push((path, rel, meta.len()));
        }
    }
    Ok(())
}
