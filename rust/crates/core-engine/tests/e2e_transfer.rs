use std::time::Duration;

use core_engine::{EngineEvent, LocalShareEngine};
use core_protocol::types::{HistoryKind, ReceiveMode, TransferDirection, WebShareMode};
use http_body_util::{BodyExt, Full};
use hyper::{Method, Request, StatusCode};
use hyper_util::rt::TokioIo;
use bytes::Bytes;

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
