use std::path::{Path, PathBuf};
use std::time::Duration;

use core_engine::{EngineEvent, LocalShareEngine};
use core_protocol::types::{
    HistoryKind, ReceiveMode, SessionSseEvent, TransferDirection, TransferStatus, WebShareMode,
};
use http_body_util::{BodyExt, Full, StreamBody};
use hyper::body::Frame;
use hyper::{Method, Request, StatusCode};
use hyper_util::rt::TokioIo;
use bytes::Bytes;
use tokio_stream::wrappers::ReceiverStream;

#[tokio::test]
async fn e2e_bidirectional_app_session_and_auto_categorization() {
    let host_dir = tempfile::tempdir().unwrap();
    let client_dir = tempfile::tempdir().unwrap();
    let src_dir = tempfile::tempdir().unwrap();

    let host = LocalShareEngine::initialize(
        host_dir.path().join("data"),
        host_dir.path().join("save"),
        "Laptop".to_string(),
    )
    .unwrap();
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
    )
    .unwrap();
    let host_port = host.start_services(false).await.unwrap();

    let client = LocalShareEngine::initialize(
        client_dir.path().join("data"),
        client_dir.path().join("save"),
        "Pixel".to_string(),
    )
    .unwrap();
    client
        .update_settings(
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
        )
        .unwrap();
    let _client_port = client.start_services(false).await.unwrap();

    let mut client_events = client.subscribe_events();
    let host_fp = host.device_info().cert_fingerprint_sha256;

    // 1. Connect Pixel (Client) -> Laptop (Host) with strict TLS cert pinning
    let session = client
        .connect_to_peer("127.0.0.1".to_string(), host_port, Some(host_fp), None)
        .await
        .unwrap();

    // 2. Client -> Host: standalone image auto-categorizes into Images/
    let img_path = src_dir.path().join("sunset.jpg");
    let img_bytes = vec![0xD8u8; 256 * 1024];
    std::fs::write(&img_path, &img_bytes).unwrap();
    client
        .send_paths_in_session(&session.session_id, vec![img_path])
        .await
        .unwrap();

    let saved_img = host_dir.path().join("save").join("Images").join("sunset.jpg");
    assert!(saved_img.exists(), "standalone image should auto-sort into Images/");
    assert_eq!(std::fs::read(&saved_img).unwrap(), img_bytes);

    // 3. Client -> Host: full folder keeps directory tree intact under Folders/
    let folder = src_dir.path().join("Trip2026");
    std::fs::create_dir_all(folder.join("Day1")).unwrap();
    std::fs::write(folder.join("Day1").join("notes.txt"), b"Day 1 itinerary").unwrap();
    std::fs::write(folder.join("cover.png"), b"PNGDATA").unwrap();
    client
        .send_paths_in_session(&session.session_id, vec![folder])
        .await
        .unwrap();

    assert_eq!(
        std::fs::read(
            host_dir
                .path()
                .join("save")
                .join("Folders")
                .join("Trip2026")
                .join("Day1")
                .join("notes.txt")
        )
        .unwrap(),
        b"Day 1 itinerary"
    );
    assert_eq!(
        std::fs::read(
            host_dir
                .path()
                .join("save")
                .join("Folders")
                .join("Trip2026")
                .join("cover.png")
        )
        .unwrap(),
        b"PNGDATA"
    );

    // 4. Host -> Client RIGHT BACK over the exact same intact bidirectional session!
    let reply_pdf = src_dir.path().join("boarding_pass.pdf");
    let pdf_bytes = b"%PDF-1.7 LocalShare return transfer!".to_vec();
    std::fs::write(&reply_pdf, &pdf_bytes).unwrap();
    host.send_paths_in_session(&session.session_id, vec![reply_pdf])
        .await
        .unwrap();

    // Wait briefly for SSE-announced pull to complete on client
    let expected_client_pdf = client_dir
        .path()
        .join("save")
        .join("Documents")
        .join("boarding_pass.pdf");
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    while !expected_client_pdf.exists() && tokio::time::Instant::now() < deadline {
        tokio::time::sleep(Duration::from_millis(40)).await;
    }
    assert!(
        expected_client_pdf.exists(),
        "Host -> Client reverse transfer over intact session should land in Documents/"
    );
    assert_eq!(std::fs::read(&expected_client_pdf).unwrap(), pdf_bytes);

    // 5. Bidirectional text/link exchange
    client
        .send_text_in_session(&session.session_id, "https://example.com/hello".to_string())
        .await
        .unwrap();
    host.send_text_in_session(&session.session_id, "Got it, thanks!".to_string())
        .await
        .unwrap();

    let mut saw_host_text = false;
    let text_deadline = tokio::time::Instant::now() + Duration::from_secs(3);
    while tokio::time::Instant::now() < text_deadline {
        if let Ok(Ok(EngineEvent::TextReceived { message })) =
            tokio::time::timeout(Duration::from_millis(200), client_events.recv()).await
        {
            if message.content == "Got it, thanks!"
                && message.direction == TransferDirection::Incoming
            {
                saw_host_text = true;
                break;
            }
        }
    }
    assert!(saw_host_text, "client should receive Host -> Client text over SSE");

    // 6. Verify SQLite history on host
    let texts = host.list_history(50, Some(HistoryKind::Text), None).unwrap();
    assert!(texts.iter().any(|h| h.text_content.as_deref() == Some("https://example.com/hello")));

    client.disconnect_session(&session.session_id).await.unwrap();
    host.shutdown();
    client.shutdown();
}

#[tokio::test]
async fn e2e_web_share_pin_rate_limit_upload_and_zip64_download() {
    let host_dir = tempfile::tempdir().unwrap();
    let src_dir = tempfile::tempdir().unwrap();

    let host = LocalShareEngine::initialize(
        host_dir.path().join("data"),
        host_dir.path().join("save"),
        "DeskPC".to_string(),
    )
    .unwrap();
    host.update_settings(
        None,
        None,
        Some(true),
        Some(ReceiveMode::Ask),
        Some(0),
        Some(0),
        Some(true),
        Some(true),
        Some(false),
        None,
    )
    .unwrap();

    let web = host
        .start_web_share(Some("127.0.0.1".to_string()), Some(0))
        .await
        .unwrap();
    assert!(web.running);
    assert_eq!(web.mode, WebShareMode::TwoWay);

    // Share three files from host on Web Share — including an emoji + CJK filename!
    let f1 = src_dir.path().join("readme.txt");
    let f2 = src_dir.path().join("track.mp3");
    let f3 = src_dir
        .path()
        .join("🦇 Reincarnated as the Witch -S8《我转职成天灾魔女了》.mp4");
    std::fs::write(&f1, b"hello web guest").unwrap();
    std::fs::write(&f2, vec![0x77u8; 4096]).unwrap();
    std::fs::write(&f3, b"MP4-UNICODE-VIDEO-OK").unwrap();
    host.share_paths_on_web(vec![f1, f2, f3.clone()]).unwrap();
    // Re-sharing the same file should deduplicate instead of duplicating in stream!
    host.share_paths_on_web(vec![f3]).unwrap();
    assert_eq!(host.web_share_snapshot().shared_files.len(), 3);

    // Helper HTTP/1.1 raw request to plain-HTTP Web Share port
    async fn http_req(
        port: u16,
        method: Method,
        uri: &str,
        token: Option<&str>,
        body: Vec<u8>,
    ) -> (StatusCode, Vec<u8>) {
        let tcp = tokio::net::TcpStream::connect(("127.0.0.1", port))
            .await
            .unwrap();
        let io = TokioIo::new(tcp);
        let (mut sender, conn) = hyper::client::conn::http1::handshake(io).await.unwrap();
        tokio::spawn(async move {
            let _ = conn.await;
        });
        let mut b = Request::builder()
            .method(method)
            .uri(uri)
            .header("host", format!("127.0.0.1:{port}"))
            .header("content-type", "application/json");
        if let Some(t) = token {
            b = b.header("authorization", format!("Bearer {t}"));
        }
        let req = b
            .body(Full::new(Bytes::from(body)))
            .unwrap();
        let res = sender.send_request(req).await.unwrap();
        let st = res.status();
        let data = res.into_body().collect().await.unwrap().to_bytes().to_vec();
        (st, data)
    }

    // 1. Embedded index.html is served with zero external links
    let (st, html) = http_req(web.port, Method::GET, "/", None, vec![]).await;
    assert_eq!(st, StatusCode::OK);
    let html_s = String::from_utf8(html).unwrap();
    assert!(html_s.contains("Web Share"));
    assert!(!html_s.contains("https://cdn"));

    // 2. Wrong PIN triggers 401 -> 5th failure triggers 429 rate limit
    let bad_pin = if web.pin == "9999" { "0000" } else { "9999" };
    for attempt in 1..=5 {
        let (st, _) = http_req(
            web.port,
            Method::POST,
            "/api/v1/web/auth",
            None,
            serde_json::to_vec(&serde_json::json!({ "pin": bad_pin })).unwrap(),
        )
        .await;
        if attempt < 5 {
            assert_eq!(st, StatusCode::UNAUTHORIZED);
        } else {
            assert_eq!(st, StatusCode::TOO_MANY_REQUESTS);
        }
    }

    // Regenerate PIN clears lockout & lets valid guest authenticate
    let web2 = host.regenerate_web_pin();
    let (st, auth_body) = http_req(
        web.port,
        Method::POST,
        "/api/v1/web/auth",
        None,
        serde_json::to_vec(&serde_json::json!({ "pin": web2.pin, "guest_alias": "Safari iPhone" }))
            .unwrap(),
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let auth_json: serde_json::Value = serde_json::from_slice(&auth_body).unwrap();
    let sid = auth_json["session_id"].as_str().unwrap().to_string();
    let token = auth_json["session_token"].as_str().unwrap().to_string();

    // 3. Guest uploads a raw binary file -> auto-saved to Archives/
    let offer_body = serde_json::to_vec(&serde_json::json!({
        "items": [{
            "file_id": "up1",
            "name": "backup.zip",
            "size_bytes": 1024
        }]
    }))
    .unwrap();
    let (st, _) = http_req(
        web.port,
        Method::POST,
        &format!("/api/v1/sessions/{sid}/offers"),
        Some(&token),
        offer_body,
    )
    .await;
    assert_eq!(st, StatusCode::OK);

    let payload = vec![0x42u8; 1024];
    let (st, _) = http_req(
        web.port,
        Method::PUT,
        &format!("/api/v1/sessions/{sid}/files/up1"),
        Some(&token),
        payload.clone(),
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let saved_zip = host_dir.path().join("save").join("Archives").join("backup.zip");
    assert_eq!(std::fs::read(&saved_zip).unwrap(), payload);

    // 4a. Guest downloads the emoji + CJK filename video directly -> must return 200 OK (no InvalidHeaderValue 500!)
    let unicode_fid = host
        .web_share_snapshot()
        .shared_files
        .iter()
        .find(|f| f.name.ends_with(".mp4"))
        .unwrap()
        .file_id
        .clone();
    let (st, video_bytes) = http_req(
        web.port,
        Method::GET,
        &format!("/api/v1/sessions/{sid}/files/{unicode_fid}"),
        Some(&token),
        vec![],
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(video_bytes, b"MP4-UNICODE-VIDEO-OK");

    // 4b. Guest downloads "Download All" streaming ZIP64 STORE archive
    let (st, zip_bytes) = http_req(
        web.port,
        Method::GET,
        &format!("/api/v1/sessions/{sid}/archive.zip"),
        Some(&token),
        vec![],
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    assert!(zip_bytes.starts_with(b"PK\x03\x04"));
    assert!(zip_bytes.windows(15).any(|w| w == b"hello web guest"));

    // 5. Guest leaves via sendBeacon-friendly POST /leave -> immediately pruned from connected_clients
    assert_eq!(host.web_share_snapshot().connected_clients.len(), 1);
    let (st, _) = http_req(
        web.port,
        Method::POST,
        &format!("/api/v1/sessions/{sid}/leave?token={token}"),
        None,
        vec![],
    )
    .await;
    assert_eq!(st, StatusCode::NO_CONTENT);
    assert_eq!(host.web_share_snapshot().connected_clients.len(), 0);

    host.shutdown();
}

async fn plain_http_req(
    port: u16,
    method: Method,
    uri: &str,
    token: Option<&str>,
    body: Vec<u8>,
) -> (StatusCode, Vec<u8>) {
    let tcp = tokio::net::TcpStream::connect(("127.0.0.1", port))
        .await
        .unwrap();
    let io = TokioIo::new(tcp);
    let (mut sender, conn) = hyper::client::conn::http1::handshake(io).await.unwrap();
    tokio::spawn(async move {
        let _ = conn.await;
    });
    let mut b = Request::builder()
        .method(method)
        .uri(uri)
        .header("host", format!("127.0.0.1:{port}"))
        .header("content-type", "application/json");
    if let Some(t) = token {
        b = b.header("authorization", format!("Bearer {t}"));
    }
    let req = b.body(Full::new(Bytes::from(body))).unwrap();
    let res = sender.send_request(req).await.unwrap();
    let st = res.status();
    let data = res.into_body().collect().await.unwrap().to_bytes().to_vec();
    (st, data)
}

fn find_part_files(dir: &Path) -> Vec<PathBuf> {
    let mut out = Vec::new();
    if let Ok(entries) = std::fs::read_dir(dir) {
        for entry in entries.flatten() {
            let p = entry.path();
            if p.is_dir() {
                out.extend(find_part_files(&p));
            } else if p.extension().and_then(|e| e.to_str()) == Some("part") {
                out.push(p);
            }
        }
    }
    out
}

#[tokio::test]
async fn e2e_web_share_session_resume_after_refresh() {
    let host_dir = tempfile::tempdir().unwrap();
    let src_dir = tempfile::tempdir().unwrap();

    let host = LocalShareEngine::initialize(
        host_dir.path().join("data"),
        host_dir.path().join("save"),
        "ResumeHost".to_string(),
    )
    .unwrap();
    host.update_settings(
        None,
        None,
        Some(true),
        Some(ReceiveMode::AutoSave),
        Some(0),
        Some(0),
        Some(true),
        Some(true),
        Some(false),
        None,
    )
    .unwrap();

    let web = host
        .start_web_share(Some("127.0.0.1".to_string()), Some(0))
        .await
        .unwrap();

    let f1 = src_dir.path().join("initial.txt");
    std::fs::write(&f1, b"first shared file").unwrap();
    host.share_paths_on_web(vec![f1]).unwrap();
    host.send_text_on_web("Welcome to LocalShare!".to_string())
        .unwrap();

    // Authenticate guest browser
    let (st, auth_body) = plain_http_req(
        web.port,
        Method::POST,
        "/api/v1/web/auth",
        None,
        serde_json::to_vec(&serde_json::json!({
            "pin": web.pin,
            "guest_alias": "Chrome Laptop"
        }))
        .unwrap(),
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let auth_json: serde_json::Value = serde_json::from_slice(&auth_body).unwrap();
    let sid = auth_json["session_id"].as_str().unwrap().to_string();
    let token = auth_json["session_token"].as_str().unwrap().to_string();

    // Guest sends a message, then host adds another file + message (simulating activity before/during refresh)
    let (st, _) = plain_http_req(
        web.port,
        Method::POST,
        &format!("/api/v1/sessions/{sid}/messages"),
        Some(&token),
        serde_json::to_vec(&serde_json::json!({ "content": "Hello from guest!" })).unwrap(),
    )
    .await;
    assert_eq!(st, StatusCode::OK);

    let f2 = src_dir.path().join("after_refresh.bin");
    let f2_payload = b"payload downloadable after resume".to_vec();
    std::fs::write(&f2, &f2_payload).unwrap();
    host.share_paths_on_web(vec![f2]).unwrap();
    host.send_text_on_web("Added after_refresh.bin".to_string())
        .unwrap();

    // Wrong token must be rejected with 401
    let (bad_st, _) = plain_http_req(
        web.port,
        Method::GET,
        &format!("/api/v1/sessions/{sid}/resume?token=wrongtoken"),
        None,
        vec![],
    )
    .await;
    assert_eq!(bad_st, StatusCode::UNAUTHORIZED);

    // Valid resume restores session metadata, all live shared files, and all live messages
    let (st, resume_body) = plain_http_req(
        web.port,
        Method::GET,
        &format!("/api/v1/sessions/{sid}/resume"),
        Some(&token),
        vec![],
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let resume_json: serde_json::Value = serde_json::from_slice(&resume_body).unwrap();
    assert_eq!(resume_json["session_id"].as_str(), Some(sid.as_str()));
    assert_eq!(resume_json["session_token"].as_str(), Some(token.as_str()));
    assert_eq!(resume_json["host_alias"].as_str(), Some("ResumeHost"));
    assert_eq!(resume_json["mode"].as_str(), Some("two_way"));

    let shared_files = resume_json["shared_files"].as_array().unwrap();
    assert_eq!(shared_files.len(), 2);
    let f2_id = shared_files
        .iter()
        .find(|item| item["name"].as_str() == Some("after_refresh.bin"))
        .expect("after_refresh.bin should be present in resumed shared_files")["file_id"]
        .as_str()
        .unwrap()
        .to_string();

    let messages = resume_json["messages"].as_array().unwrap();
    let msg_texts: Vec<&str> = messages
        .iter()
        .filter_map(|m| m["content"].as_str())
        .collect();
    assert!(msg_texts.contains(&"Welcome to LocalShare!"));
    assert!(msg_texts.contains(&"Hello from guest!"));
    assert!(msg_texts.contains(&"Added after_refresh.bin"));

    // Downloading the newly shared file using the resumed session succeeds cleanly
    let (dl_st, dl_bytes) = plain_http_req(
        web.port,
        Method::GET,
        &format!("/api/v1/sessions/{sid}/files/{f2_id}?token={token}"),
        None,
        vec![],
    )
    .await;
    assert_eq!(dl_st, StatusCode::OK);
    assert_eq!(dl_bytes, f2_payload);

    host.shutdown();
}

#[tokio::test]
async fn e2e_cancel_incoming_transfer_deletes_part_and_emits_cancelled() {
    let host_dir = tempfile::tempdir().unwrap();

    let host = LocalShareEngine::initialize(
        host_dir.path().join("data"),
        host_dir.path().join("save"),
        "CancelHost".to_string(),
    )
    .unwrap();
    host.update_settings(
        None,
        None,
        Some(true),
        Some(ReceiveMode::AutoSave),
        Some(0),
        Some(0),
        Some(true),
        Some(false),
        Some(false),
        None,
    )
    .unwrap();

    let web = host
        .start_web_share(Some("127.0.0.1".to_string()), Some(0))
        .await
        .unwrap();
    let mut host_events = host.subscribe_events();

    let (st, auth_body) = plain_http_req(
        web.port,
        Method::POST,
        "/api/v1/web/auth",
        None,
        serde_json::to_vec(&serde_json::json!({ "pin": "", "guest_alias": "CancelGuest" }))
            .unwrap(),
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let auth_json: serde_json::Value = serde_json::from_slice(&auth_body).unwrap();
    let sid = auth_json["session_id"].as_str().unwrap().to_string();
    let token = auth_json["session_token"].as_str().unwrap().to_string();

    // Open SSE listener so we also verify SessionSseEvent::TransferCancelled broadcast
    let sse_tcp = tokio::net::TcpStream::connect(("127.0.0.1", web.port))
        .await
        .unwrap();
    let (mut sse_sender, sse_conn) = hyper::client::conn::http1::handshake(TokioIo::new(sse_tcp))
        .await
        .unwrap();
    tokio::spawn(async move {
        let _ = sse_conn.await;
    });
    let sse_req = Request::builder()
        .method(Method::GET)
        .uri(format!("/api/v1/sessions/{sid}/events?token={token}"))
        .header("host", format!("127.0.0.1:{}", web.port))
        .body(Full::new(Bytes::new()))
        .unwrap();
    let sse_res = sse_sender.send_request(sse_req).await.unwrap();
    assert_eq!(sse_res.status(), StatusCode::OK);
    let mut sse_body = sse_res.into_body();
    // Drain initial SessionReady frame so we know the subscription is active
    let first_frame = tokio::time::timeout(Duration::from_secs(2), sse_body.frame())
        .await
        .expect("should receive initial SSE frame")
        .unwrap()
        .unwrap();
    assert!(first_frame.data_ref().is_some());

    // Offer a 2 MiB file with stable resume_key
    let file_size: u64 = 2 * 1024 * 1024;
    let fid = "cancel_fid_1";
    let (st, _) = plain_http_req(
        web.port,
        Method::POST,
        &format!("/api/v1/sessions/{sid}/offers"),
        Some(&token),
        serde_json::to_vec(&serde_json::json!({
            "items": [{
                "file_id": fid,
                "name": "large_clip.mp4",
                "size_bytes": file_size,
                "resume_key": "rk_cancel_incoming_test"
            }]
        }))
        .unwrap(),
    )
    .await;
    assert_eq!(st, StatusCode::OK);

    // Start streaming PUT upload, send one 512 KiB chunk, then stall intentionally
    let put_tcp = tokio::net::TcpStream::connect(("127.0.0.1", web.port))
        .await
        .unwrap();
    let (mut put_sender, put_conn) = hyper::client::conn::http1::handshake(TokioIo::new(put_tcp))
        .await
        .unwrap();
    tokio::spawn(async move {
        let _ = put_conn.await;
    });

    let (chunk_tx, chunk_rx) =
        tokio::sync::mpsc::channel::<Result<Frame<Bytes>, std::io::Error>>(4);
    let stream_body = StreamBody::new(ReceiverStream::new(chunk_rx));
    let put_req = Request::builder()
        .method(Method::PUT)
        .uri(format!("/api/v1/sessions/{sid}/files/{fid}"))
        .header("host", format!("127.0.0.1:{}", web.port))
        .header("authorization", format!("Bearer {token}"))
        .header("content-length", file_size.to_string())
        .body(stream_body)
        .unwrap();

    let put_task = tokio::spawn(async move { put_sender.send_request(put_req).await });
    chunk_tx
        .send(Ok(Frame::data(Bytes::from(vec![0xABu8; 512 * 1024]))))
        .await
        .unwrap();

    // Wait for the .part file to be created and written on disk
    let save_dir = host_dir.path().join("save");
    let wait_deadline = tokio::time::Instant::now() + Duration::from_secs(3);
    let mut part_files = Vec::new();
    while tokio::time::Instant::now() < wait_deadline {
        part_files = find_part_files(&save_dir);
        if part_files
            .iter()
            .any(|p| std::fs::metadata(p).map(|m| m.len() > 0).unwrap_or(false))
        {
            break;
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    assert!(
        !part_files.is_empty(),
        "expected active .part file on disk before cancelling"
    );

    // Explicitly cancel while stream is stalled waiting for next chunk!
    let transfer_id = format!("rx_{sid}_{fid}");
    assert!(
        host.cancel_transfer(&transfer_id),
        "cancel_transfer should match active transfer control"
    );

    // Must immediately emit TransferStatus::Cancelled on host events
    let mut saw_cancelled_event = false;
    let ev_deadline = tokio::time::Instant::now() + Duration::from_secs(3);
    while tokio::time::Instant::now() < ev_deadline {
        if let Ok(Ok(EngineEvent::TransferProgress { progress })) =
            tokio::time::timeout(Duration::from_millis(200), host_events.recv()).await
        {
            if progress.transfer_id == transfer_id && progress.status == TransferStatus::Cancelled {
                saw_cancelled_event = true;
                break;
            }
        }
    }
    assert!(
        saw_cancelled_event,
        "host should immediately emit TransferStatus::Cancelled"
    );

    // Verify SSE broadcast delivered SessionSseEvent::TransferCancelled
    let mut saw_sse_cancel = false;
    let sse_deadline = tokio::time::Instant::now() + Duration::from_secs(2);
    let mut sse_buf = String::new();
    while tokio::time::Instant::now() < sse_deadline && !saw_sse_cancel {
        if let Ok(Some(Ok(frame))) =
            tokio::time::timeout(Duration::from_millis(200), sse_body.frame()).await
        {
            if let Some(data) = frame.data_ref() {
                sse_buf.push_str(&String::from_utf8_lossy(data));
                for line in sse_buf.lines() {
                    if let Some(json_str) = line.strip_prefix("data:") {
                        if let Ok(SessionSseEvent::TransferCancelled {
                            session_id,
                            file_id,
                        }) = serde_json::from_str::<SessionSseEvent>(json_str.trim())
                        {
                            if session_id == sid && file_id == fid {
                                saw_sse_cancel = true;
                                break;
                            }
                        }
                    }
                }
            }
        }
    }
    assert!(
        saw_sse_cancel,
        "SSE stream should receive SessionSseEvent::TransferCancelled"
    );

    // Drop stalled sender and confirm PUT task exits cleanly
    drop(chunk_tx);
    let _ = tokio::time::timeout(Duration::from_secs(2), put_task).await;

    // Verify .part file was completely removed from disk
    assert!(
        find_part_files(&save_dir).is_empty(),
        "cancelled incoming transfer must delete its .part file"
    );

    // Verify SQLite partial record was cleared (re-offering returns resume_offset = 0)
    let (st, reoffer_body) = plain_http_req(
        web.port,
        Method::POST,
        &format!("/api/v1/sessions/{sid}/offers"),
        Some(&token),
        serde_json::to_vec(&serde_json::json!({
            "items": [{
                "file_id": "cancel_fid_2",
                "name": "large_clip.mp4",
                "size_bytes": file_size,
                "resume_key": "rk_cancel_incoming_test"
            }]
        }))
        .unwrap(),
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let reoffer_json: serde_json::Value = serde_json::from_slice(&reoffer_body).unwrap();
    assert_eq!(
        reoffer_json["decisions"][0]["resume_offset"].as_u64(),
        Some(0),
        "SQLite partial record should be deleted on explicit cancel"
    );

    host.shutdown();
}

#[tokio::test]
async fn e2e_custom_display_filename_tab_separator_for_apk() {
    let host_dir = tempfile::tempdir().unwrap();
    let client_dir = tempfile::tempdir().unwrap();
    let src_dir = tempfile::tempdir().unwrap();

    let host = LocalShareEngine::initialize(
        host_dir.path().join("data"),
        host_dir.path().join("save"),
        "ApkHost".to_string(),
    )
    .unwrap();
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
    )
    .unwrap();
    let host_port = host.start_services(false).await.unwrap();

    let client = LocalShareEngine::initialize(
        client_dir.path().join("data"),
        client_dir.path().join("save"),
        "AndroidPhone".to_string(),
    )
    .unwrap();
    client
        .update_settings(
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
        )
        .unwrap();
    let _client_port = client.start_services(false).await.unwrap();

    // Real file on disk is named "base.apk" (Android app install layout)
    let base_apk = src_dir.path().join("base.apk");
    let apk_bytes = b"PK\x03\x04FAKE-SPOTIFY-APK-PAYLOAD".to_vec();
    std::fs::write(&base_apk, &apk_bytes).unwrap();

    let custom_spec = PathBuf::from(format!("{}\tSpotify.apk", base_apk.display()));

    // 1. Web Share offers the file under display name "Spotify.apk", not "base.apk"
    let snap = host.share_paths_on_web(vec![custom_spec.clone()]).unwrap();
    assert_eq!(snap.shared_files.len(), 1);
    assert_eq!(snap.shared_files[0].name, "Spotify.apk");
    assert_eq!(
        snap.shared_files[0].mime_type.as_deref(),
        Some("application/vnd.android.package-archive")
    );

    // 2. App-to-App session transfers "base.apk\tSpotify.apk" and saves as Apps/Spotify.apk
    let host_fp = host.device_info().cert_fingerprint_sha256;
    let session = client
        .connect_to_peer("127.0.0.1".to_string(), host_port, Some(host_fp), None)
        .await
        .unwrap();
    client
        .send_paths_in_session(&session.session_id, vec![custom_spec])
        .await
        .unwrap();

    let saved_spotify = host_dir
        .path()
        .join("save")
        .join("Apps")
        .join("Spotify.apk");
    let wrong_base = host_dir.path().join("save").join("Apps").join("base.apk");
    assert!(
        saved_spotify.exists(),
        "APK should be saved as Apps/Spotify.apk"
    );
    assert!(!wrong_base.exists(), "should NOT save as base.apk");
    assert_eq!(std::fs::read(&saved_spotify).unwrap(), apk_bytes);

    client.disconnect_session(&session.session_id).await.unwrap();
    host.shutdown();
    client.shutdown();
}
