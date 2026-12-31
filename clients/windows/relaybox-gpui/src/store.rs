use crate::models::{DownloadRecord, DownloadState, ServerProfile};
use serde::{Deserialize, Serialize};
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ConfigData {
    #[serde(default)]
    pub profiles: Vec<ServerProfile>,
    #[serde(default)]
    pub preferred_server_id: Option<String>,
    #[serde(default)]
    pub ask_save_location: bool,
    #[serde(default = "default_true")]
    pub collapse_long_text: bool,
}

fn default_true() -> bool {
    true
}

impl Default for ConfigData {
    fn default() -> Self {
        Self {
            profiles: Vec::new(),
            preferred_server_id: None,
            ask_save_location: false,
            collapse_long_text: true,
        }
    }
}

pub fn app_data_dir() -> PathBuf {
    let dir = dirs::config_dir()
        .unwrap_or_else(|| PathBuf::from("."))
        .join("RelayBoxGPUI");
    let _ = fs::create_dir_all(&dir);
    dir
}

pub fn default_downloads_dir() -> PathBuf {
    let dir = dirs::download_dir().unwrap_or_else(|| {
        dirs::home_dir()
            .unwrap_or_else(|| PathBuf::from("."))
            .join("Downloads")
    });
    let _ = fs::create_dir_all(&dir);
    dir
}

pub fn unique_download_path(dir: &Path, raw_name: &str) -> PathBuf {
    let safe = raw_name.replace(['/', '\\', ':', '*', '?', '"', '<', '>', '|'], "_");
    let candidate = dir.join(&safe);
    if !candidate.exists() {
        return candidate;
    }
    let stem = Path::new(&safe)
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("file");
    let ext = Path::new(&safe)
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or("");
    for i in 1..10_000 {
        let name = if ext.is_empty() {
            format!("{stem} ({i})")
        } else {
            format!("{stem} ({i}).{ext}")
        };
        let p = dir.join(name);
        if !p.exists() {
            return p;
        }
    }
    candidate
}

pub fn load_config() -> ConfigData {
    let path = app_data_dir().join("config.json");
    fs::read_to_string(path)
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default()
}

pub fn save_config(cfg: &ConfigData) {
    let path = app_data_dir().join("config.json");
    if let Ok(json) = serde_json::to_string_pretty(cfg) {
        let _ = fs::write(path, json);
    }
}

pub fn load_downloads() -> Vec<DownloadRecord> {
    let path = app_data_dir().join("downloads.json");
    let mut list: Vec<DownloadRecord> = fs::read_to_string(path)
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default();
    for rec in &mut list {
        if rec.state == DownloadState::Downloading {
            rec.state = DownloadState::Cancelled;
            rec.error_message = Some("上次下载未完成（可断点续传）".into());
        }
    }
    list.sort_by(|a, b| b.updated_at.cmp(&a.updated_at));
    list
}

pub fn save_downloads(records: &[DownloadRecord]) {
    let path = app_data_dir().join("downloads.json");
    if let Ok(json) = serde_json::to_string_pretty(records) {
        let _ = fs::write(path, json);
    }
}
