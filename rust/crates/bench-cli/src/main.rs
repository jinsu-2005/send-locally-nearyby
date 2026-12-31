use std::time::Instant;

use anyhow::Result;
use core_engine::LocalShareEngine;
use core_protocol::types::ReceiveMode;

#[tokio::main]
async fn main() -> Result<()> {
    let args: Vec<String> = std::env::args().collect();
    let large_mb: usize = args
        .get(1)
        .and_then(|s| s.parse().ok())
        .unwrap_or(128);
    let small_count: usize = args
        .get(2)
        .and_then(|s| s.parse().ok())
        .unwrap_or(200);

    let host_dir = tempfile::tempdir()?;
    let client_dir = tempfile::tempdir()?;
    let src_dir = tempfile::tempdir()?;

    let host = LocalShareEngine::initialize(
        host_dir.path().join("data"),
        host_dir.path().join("save"),
        "Bench-Host".to_string(),
    )?;
    host.update_settings(
        None,
        None,
        Some(true),
        Some(ReceiveMode::AutoSave),
        Some(0),
        Some(0),
        Some(true),
        None,
        None,
        None,
    )?;
    let host_port = host.start_services(false).await?;

    let client = LocalShareEngine::initialize(
        client_dir.path().join("data"),
        client_dir.path().join("save"),
        "Bench-Client".to_string(),
    )?;
    client.update_settings(
        None,
        None,
        Some(true),
        Some(ReceiveMode::AutoSave),
        Some(0),
        Some(0),
        Some(true),
        None,
        None,
        None,
    )?;
    let _client_port = client.start_services(false).await?;

    let host_fp = host.device_info().cert_fingerprint_sha256;
    let sess = client
        .connect_to_peer("127.0.0.1".to_string(), host_port, Some(host_fp), None)
        .await?;

    // 1. Large single-file TLS 1.3 + HTTP/1.1 + inline BLAKE3 benchmark
    let large_file = src_dir.path().join("sample_video.mp4");
    {
        use std::io::Write;
        let mut f = std::fs::File::create(&large_file)?;
        let chunk = vec![0x5Au8; 1024 * 1024];
        for _ in 0..large_mb {
            f.write_all(&chunk)?;
        }
        f.flush()?;
    }

    let t0 = Instant::now();
    client
        .send_paths_in_session(&sess.session_id, vec![large_file])
        .await?;
    let dt = t0.elapsed().as_secs_f64();
    let mbps = (large_mb as f64) / dt;
    println!(
        "[BENCH] Large single file ({large_mb} MiB, TLS 1.3 + inline BLAKE3): {:.2}s -> {:.1} MiB/s",
        dt, mbps
    );

    // 2. Batch of small files (adaptive 4-stream keep-alive pool)
    let batch_dir = src_dir.path().join("photos_batch");
    std::fs::create_dir_all(&batch_dir)?;
    let small_payload = vec![0xC3u8; 64 * 1024]; // 64 KiB each
    for i in 0..small_count {
        std::fs::write(batch_dir.join(format!("img_{i:04}.jpg")), &small_payload)?;
    }

    let t1 = Instant::now();
    client
        .send_paths_in_session(&sess.session_id, vec![batch_dir])
        .await?;
    let dt2 = t1.elapsed().as_secs_f64();
    let batch_mb = (small_count * 64) as f64 / 1024.0;
    println!(
        "[BENCH] Small-file folder ({small_count} x 64 KiB = {:.1} MiB, TLS 1.3 + BLAKE3): {:.2}s -> {:.1} MiB/s ({:.0} files/s)",
        batch_mb,
        dt2,
        batch_mb / dt2,
        small_count as f64 / dt2
    );

    client.disconnect_session(&sess.session_id).await?;
    host.shutdown();
    client.shutdown();
    Ok(())
}
