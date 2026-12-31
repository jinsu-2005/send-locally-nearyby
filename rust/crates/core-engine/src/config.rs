use std::path::PathBuf;

use core_protocol::brand::{DEFAULT_APP_PORT, DEFAULT_WEB_SHARE_PORT};
use core_protocol::types::{ReceiveMode, WebShareMode};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EngineConfig {
    pub device_id: String,
    pub alias: String,
    pub data_dir: PathBuf,
    pub save_dir: PathBuf,
    pub organize_by_type: bool,
    pub receive_mode: ReceiveMode,
    pub app_port: u16,
    pub web_share_port: u16,
    pub web_share_mode: WebShareMode,
    pub tls_enabled: bool,
    pub require_pin: bool,
    pub web_share_https: bool,
    pub selected_bind_ip: Option<String>,
}

impl EngineConfig {
    pub fn with_defaults(data_dir: PathBuf, save_dir: PathBuf, alias: String) -> Self {
        Self {
            device_id: uuid::Uuid::new_v4().to_string(),
            alias,
            data_dir,
            save_dir,
            organize_by_type: true,
            receive_mode: ReceiveMode::AutoSave,
            app_port: DEFAULT_APP_PORT,
            web_share_port: DEFAULT_WEB_SHARE_PORT,
            web_share_mode: WebShareMode::TwoWay,
            tls_enabled: true,
            require_pin: true,
            web_share_https: false,
            selected_bind_ip: None,
        }
    }
}
