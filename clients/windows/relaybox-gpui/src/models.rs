use chrono::{DateTime, Local, Utc};
use serde::{Deserialize, Serialize};
use url::Url;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ServerProfile {
    pub id: String,
    pub name: String,
    pub host: String,
    pub port: u16,
    pub token: String,
}

impl ServerProfile {
    pub fn base_url(&self) -> String {
        format!("http://{}:{}", self.host, self.port)
    }

    pub fn pairing_uri(&self) -> String {
        let mut u = Url::parse("relaybox://pair").unwrap();
        u.query_pairs_mut()
            .append_pair("id", &self.id)
            .append_pair("name", &self.name)
            .append_pair("host", &self.host)
            .append_pair("port", &self.port.to_string())
            .append_pair("token", &self.token);
        u.to_string()
    }

    pub fn parse_pairing_uri(raw: &str) -> Option<Self> {
        let u = Url::parse(raw.trim()).ok()?;
        if !u.scheme().eq_ignore_ascii_case("relaybox") {
            return None;
        }
        let mut id = None;
        let mut name = None;
        let mut host = None;
        let mut port = None;
        let mut token = None;
        for (k, v) in u.query_pairs() {
            match k.as_ref() {
                "id" => id = Some(v.into_owned()),
                "name" => name = Some(v.into_owned()),
                "host" => host = Some(v.into_owned()),
                "port" => port = v.parse::<u16>().ok(),
                "token" => token = Some(v.into_owned()),
                _ => {}
            }
        }
        let host = host.filter(|s| !s.is_empty())?;
        Some(Self {
            id: id.filter(|s| !s.is_empty())?,
            name: name.filter(|s| !s.is_empty()).unwrap_or_else(|| host.clone()),
            host,
            port: port?,
            token: token.filter(|s| !s.is_empty())?,
        })
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RelayMessage {
    pub id: i64,
    #[serde(rename = "type")]
    pub msg_type: String,
    #[serde(default)]
    pub text: String,
    #[serde(default)]
    pub file_name: String,
    #[serde(default)]
    pub file_size: u64,
    #[serde(default)]
    pub mime_type: String,
    #[serde(default)]
    pub has_thumb: bool,
    #[serde(default)]
    pub device_name: String,
    #[serde(default)]
    pub pinned: bool,
    pub created_at: DateTime<Utc>,
}

impl RelayMessage {
    pub fn is_image(&self) -> bool {
        self.msg_type.eq_ignore_ascii_case("image")
    }

    pub fn is_file(&self) -> bool {
        self.msg_type.eq_ignore_ascii_case("file")
    }

    pub fn is_video(&self) -> bool {
        if self.mime_type.to_lowercase().starts_with("video/") {
            return true;
        }
        let lower = self.file_name.to_lowercase();
        [".mp4", ".mov", ".m4v", ".mkv", ".webm", ".avi"]
            .iter()
            .any(|ext| lower.ends_with(ext))
    }

    pub fn formatted_size(&self) -> String {
        format_bytes(self.file_size)
    }

    pub fn formatted_time(&self) -> String {
        self.created_at
            .with_timezone(&Local)
            .format("%m-%d %H:%M")
            .to_string()
    }

    pub fn is_long_text(&self) -> bool {
        self.text.chars().count() > 160 || self.text.lines().count() > 4
    }

    pub fn preview_text(&self) -> String {
        let joined: String = self.text.lines().take(4).collect::<Vec<_>>().join("\n");
        let chars: Vec<char> = joined.chars().collect();
        if chars.len() > 160 {
            format!("{}…", chars[..160].iter().collect::<String>().trim_end())
        } else {
            format!("{}…", joined.trim_end())
        }
    }
}

#[derive(Debug, Clone, Deserialize)]
pub struct MessagesPage {
    pub messages: Vec<RelayMessage>,
    pub has_more: bool,
}

#[derive(Debug, Clone, Deserialize)]
pub struct ServerPing {
    pub server_id: String,
    pub name: String,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum DownloadState {
    Downloading,
    Completed,
    Failed,
    Cancelled,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DownloadRecord {
    pub id: String,
    pub message_id: i64,
    pub server_id: String,
    pub file_name: String,
    pub state: DownloadState,
    pub received_bytes: u64,
    pub total_bytes: u64,
    pub local_path: Option<String>,
    pub error_message: Option<String>,
    pub updated_at: DateTime<Utc>,
}

impl DownloadRecord {
    pub fn progress(&self) -> f32 {
        if self.total_bytes > 0 {
            (self.received_bytes as f32 / self.total_bytes as f32).clamp(0.0, 1.0)
        } else if self.state == DownloadState::Completed {
            1.0
        } else {
            0.0
        }
    }

    pub fn formatted_progress(&self) -> String {
        if self.total_bytes > 0 {
            format!(
                "{} / {} · {}%",
                format_bytes(self.received_bytes),
                format_bytes(self.total_bytes),
                (self.progress() * 100.0) as u32
            )
        } else {
            format_bytes(self.received_bytes)
        }
    }
}

#[derive(Debug, Clone)]
pub struct UploadProgress {
    pub label: String,
    pub fraction: f32,
}

pub fn format_bytes(bytes: u64) -> String {
    if bytes == 0 {
        return "0 B".into();
    }
    const UNITS: [&str; 4] = ["B", "KB", "MB", "GB"];
    let mut n = bytes as f64;
    let mut i = 0;
    while n >= 1024.0 && i < UNITS.len() - 1 {
        n /= 1024.0;
        i += 1;
    }
    if i == 0 {
        format!("{bytes} B")
    } else {
        format!("{n:.1} {}", UNITS[i])
    }
}
