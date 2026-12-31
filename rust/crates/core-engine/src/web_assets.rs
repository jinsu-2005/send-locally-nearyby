use axum::http::{header, StatusCode};
use axum::response::{IntoResponse, Response};

const INDEX_HTML: &[u8] = include_bytes!("../../../../web_share/index.html");
const STYLES_CSS: &[u8] = include_bytes!("../../../../web_share/styles.css");
const APP_JS: &[u8] = include_bytes!("../../../../web_share/app.js");

pub fn serve_asset(path: &str) -> Response {
    let clean = path.trim_start_matches('/');
    let key = if clean.is_empty() { "index.html" } else { clean };

    let entry: Option<(&'static str, &'static [u8])> = match key {
        "index.html" => Some(("text/html; charset=utf-8", INDEX_HTML)),
        "styles.css" => Some(("text/css; charset=utf-8", STYLES_CSS)),
        "app.js" => Some(("application/javascript; charset=utf-8", APP_JS)),
        _ => None,
    };

    match entry {
        Some((mime, bytes)) => (
            StatusCode::OK,
            [
                (header::CONTENT_TYPE, mime),
                (header::CACHE_CONTROL, "no-store"),
                (header::X_CONTENT_TYPE_OPTIONS, "nosniff"),
            ],
            bytes,
        )
            .into_response(),
        None => (StatusCode::NOT_FOUND, "Not Found").into_response(),
    }
}
