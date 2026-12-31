use crate::models::{
    DownloadRecord, DownloadState, MessagesPage, RelayMessage, ServerPing, ServerProfile,
    UploadProgress,
};
use crate::store::{
    default_downloads_dir, load_config, load_downloads, save_config, save_downloads,
    unique_download_path, ConfigData,
};
use anyhow::{anyhow, Result};
use chrono::Utc;
use futures_util::StreamExt;
use reqwest::multipart;
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tokio::io::AsyncWriteExt;
use tokio_tungstenite::connect_async;
use url::Url;

#[derive(Debug, Clone)]
pub struct SharedState {
    pub config: ConfigData,
    pub active_server: Option<ServerProfile>,
    pub is_connected: bool,
    pub messages: Vec<RelayMessage>,
    pub has_more: bool,
    pub downloads: Vec<DownloadRecord>,
    pub upload: Option<UploadProgress>,
    pub status_hint: String,
    pub toast: Option<(String, Instant)>,
    pub version: u64,
}

impl SharedState {
    pub fn bump(&mut self) {
        self.version = self.version.wrapping_add(1);
    }

    pub fn set_toast(&mut self, msg: impl Into<String>) {
        self.toast = Some((msg.into(), Instant::now()));
        self.bump();
    }

    pub fn upsert_message(&mut self, msg: RelayMessage) {
        if let Some(existing) = self.messages.iter_mut().find(|m| m.id == msg.id) {
            *existing = msg;
        } else {
            self.messages.push(msg);
            self.messages.sort_by_key(|m| m.id);
        }
        self.bump();
    }

    pub fn upsert_download(&mut self, rec: DownloadRecord) {
        if let Some(existing) = self.downloads.iter_mut().find(|d| d.id == rec.id) {
            *existing = rec;
        } else {
            self.downloads.insert(0, rec);
        }
        save_downloads(&self.downloads);
        self.bump();
    }
}

pub struct RelayBackend {
    pub state: Arc<Mutex<SharedState>>,
    rt: tokio::runtime::Runtime,
    http: reqwest::Client,
    ping_http: reqwest::Client,
    ws_abort: Arc<Mutex<Option<tokio::task::AbortHandle>>>,
    dl_aborts: Arc<Mutex<HashMap<String, tokio::task::AbortHandle>>>,
    device_name: String,
}

impl RelayBackend {
    pub fn new() -> Arc<Self> {
        let rt = tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
            .expect("tokio runtime");
        let http = reqwest::Client::builder()
            .timeout(Duration::from_secs(600))
            .build()
            .expect("http client");
        let ping_http = reqwest::Client::builder()
            .timeout(Duration::from_millis(700))
            .build()
            .expect("ping http client");

        let device_name = std::env::var("COMPUTERNAME")
            .or_else(|_| std::env::var("HOSTNAME"))
            .unwrap_or_else(|_| "Windows GPUI".into());

        let state = Arc::new(Mutex::new(SharedState {
            config: load_config(),
            active_server: None,
            is_connected: false,
            messages: Vec::new(),
            has_more: false,
            downloads: load_downloads(),
            upload: None,
            status_hint: String::new(),
            toast: None,
            version: 1,
        }));

        let backend = Arc::new(Self {
            state,
            rt,
            http,
            ping_http,
            ws_abort: Arc::new(Mutex::new(None)),
            dl_aborts: Arc::new(Mutex::new(HashMap::new())),
            device_name,
        });

        backend.auto_connect();
        backend
    }

    pub fn snapshot(&self) -> SharedState {
        self.state.lock().unwrap().clone()
    }

    pub fn auto_connect(self: &Arc<Self>) {
        let this = Arc::clone(self);
        self.rt.spawn(async move {
            let (profiles, preferred) = {
                let st = this.state.lock().unwrap();
                (st.config.profiles.clone(), st.config.preferred_server_id.clone())
            };
            if profiles.is_empty() {
                let mut st = this.state.lock().unwrap();
                st.active_server = None;
                st.is_connected = false;
                st.bump();
                return;
            }
            let mut ordered = profiles;
            if let Some(pref) = preferred {
                if let Some(idx) = ordered.iter().position(|p| p.id == pref) {
                    let p = ordered.remove(idx);
                    ordered.insert(0, p);
                }
            }
            for p in ordered {
                if let Ok(ping) = this.ping_server(&p.host, p.port).await {
                    if ping.server_id == p.id {
                        this.select_server_inner(p).await;
                        return;
                    }
                }
            }
            let mut st = this.state.lock().unwrap();
            st.is_connected = false;
            st.status_hint = "当前局域网未检测到可用的服务端".into();
            st.bump();
        });
    }

    pub fn select_server(self: &Arc<Self>, profile: ServerProfile) {
        let this = Arc::clone(self);
        self.rt.spawn(async move {
            this.select_server_inner(profile).await;
        });
    }

    async fn select_server_inner(self: &Arc<Self>, profile: ServerProfile) {
        {
            let mut st = self.state.lock().unwrap();
            st.config.preferred_server_id = Some(profile.id.clone());
            save_config(&st.config);
            let changed = st
                .active_server
                .as_ref()
                .map(|a| a.id != profile.id || a.host != profile.host || a.port != profile.port)
                .unwrap_or(true);
            if changed {
                st.active_server = Some(profile.clone());
                st.messages.clear();
                st.has_more = false;
            }
            st.bump();
        }
        self.load_initial_messages(&profile).await;
        self.start_ws(profile);
    }

    pub fn add_or_update_profile(self: &Arc<Self>, profile: ServerProfile) {
        {
            let mut st = self.state.lock().unwrap();
            if let Some(existing) = st.config.profiles.iter_mut().find(|p| p.id == profile.id) {
                *existing = profile.clone();
            } else {
                st.config.profiles.push(profile.clone());
            }
            st.config.preferred_server_id = Some(profile.id.clone());
            save_config(&st.config);
            st.set_toast(format!("已添加服务端：{}", profile.name));
        }
        self.select_server(profile);
    }

    pub fn add_manual_server(self: &Arc<Self>, name: String, host: String, port: u16, token: String) {
        let this = Arc::clone(self);
        self.rt.spawn(async move {
            match this.ping_server(&host, port).await {
                Ok(ping) => {
                    let prof = ServerProfile {
                        id: ping.server_id,
                        name: if name.trim().is_empty() { ping.name } else { name.trim().into() },
                        host: host.trim().into(),
                        port,
                        token: token.trim().into(),
                    };
                    this.add_or_update_profile(prof);
                }
                Err(e) => {
                    let mut st = this.state.lock().unwrap();
                    st.set_toast(format!("连接失败：{e}"));
                }
            }
        });
    }

    pub fn remove_profile(self: &Arc<Self>, id: String) {
        let was_active = {
            let mut st = self.state.lock().unwrap();
            st.config.profiles.retain(|p| p.id != id);
            if st.config.preferred_server_id.as_deref() == Some(&id) {
                st.config.preferred_server_id = None;
            }
            save_config(&st.config);
            let active = st.active_server.as_ref().map(|a| a.id == id).unwrap_or(false);
            if active {
                st.active_server = None;
                st.messages.clear();
                st.is_connected = false;
            }
            st.bump();
            active
        };
        if was_active {
            if let Some(h) = self.ws_abort.lock().unwrap().take() {
                h.abort();
            }
            self.auto_connect();
        }
    }

    pub fn toggle_ask_save(&self) {
        let mut st = self.state.lock().unwrap();
        st.config.ask_save_location = !st.config.ask_save_location;
        save_config(&st.config);
        st.bump();
    }

    pub fn toggle_collapse_long_text(&self) {
        let mut st = self.state.lock().unwrap();
        st.config.collapse_long_text = !st.config.collapse_long_text;
        save_config(&st.config);
        st.bump();
    }

    pub fn send_text(self: &Arc<Self>, text: String) {
        let trimmed = text.trim().to_string();
        if trimmed.is_empty() {
            return;
        }
        let this = Arc::clone(self);
        self.rt.spawn(async move {
            let Some(srv) = this.state.lock().unwrap().active_server.clone() else {
                return;
            };
            let res = this
                .http
                .post(format!("{}/api/messages/text", srv.base_url()))
                .bearer_auth(&srv.token)
                .json(&serde_json::json!({
                    "text": trimmed,
                    "device_name": this.device_name,
                }))
                .send()
                .await;
            match res {
                Ok(resp) if resp.status().is_success() => {
                    if let Ok(msg) = resp.json::<RelayMessage>().await {
                        this.state.lock().unwrap().upsert_message(msg);
                    }
                }
                Ok(resp) => {
                    this.state
                        .lock()
                        .unwrap()
                        .set_toast(format!("发送失败：HTTP {}", resp.status()));
                }
                Err(e) => {
                    this.state.lock().unwrap().set_toast(format!("发送失败：{e}"));
                }
            }
        });
    }

    pub fn upload_bytes(self: &Arc<Self>, bytes: Vec<u8>, file_name: String, mime_type: String) {
        let this = Arc::clone(self);
        self.rt.spawn(async move {
            let Some(srv) = this.state.lock().unwrap().active_server.clone() else {
                return;
            };
            {
                let mut st = this.state.lock().unwrap();
                st.upload = Some(UploadProgress {
                    label: format!("正在上传 {file_name}"),
                    fraction: 0.5,
                });
                st.bump();
            }
            let part = multipart::Part::bytes(bytes)
                .file_name(file_name.clone())
                .mime_str(&mime_type)
                .unwrap_or_else(|_| multipart::Part::bytes(Vec::new()));
            let form = multipart::Form::new()
                .text("device_name", this.device_name.clone())
                .part("file", part);
            let res = this
                .http
                .post(format!("{}/api/messages/file", srv.base_url()))
                .bearer_auth(&srv.token)
                .multipart(form)
                .send()
                .await;
            match res {
                Ok(resp) if resp.status().is_success() => {
                    let parsed = resp.json::<RelayMessage>().await.ok();
                    let mut st = this.state.lock().unwrap();
                    st.upload = None;
                    if let Some(msg) = parsed {
                        st.upsert_message(msg);
                        st.set_toast(format!("已发送 {file_name}"));
                    }
                }
                Ok(resp) => {
                    let mut st = this.state.lock().unwrap();
                    st.upload = None;
                    st.set_toast(format!("上传失败：HTTP {}", resp.status()));
                }
                Err(e) => {
                    let mut st = this.state.lock().unwrap();
                    st.upload = None;
                    st.set_toast(format!("上传失败：{e}"));
                }
            }
        });
    }

    pub fn upload_files(self: &Arc<Self>, paths: Vec<PathBuf>) {
        if paths.is_empty() {
            return;
        }
        let this = Arc::clone(self);
        self.rt.spawn(async move {
            let Some(srv) = this.state.lock().unwrap().active_server.clone() else {
                return;
            };
            let total = paths.len();
            for (idx, path) in paths.into_iter().enumerate() {
                let name = path
                    .file_name()
                    .and_then(|n| n.to_str())
                    .unwrap_or("file.bin")
                    .to_string();
                {
                    let mut st = this.state.lock().unwrap();
                    st.upload = Some(UploadProgress {
                        label: if total > 1 {
                            format!("({}/{}) 正在上传 {name}", idx + 1, total)
                        } else {
                            format!("正在上传 {name}")
                        },
                        fraction: 0.25,
                    });
                    st.bump();
                }
                match tokio::fs::read(&path).await {
                    Ok(bytes) => {
                        let part = multipart::Part::bytes(bytes).file_name(name.clone());
                        let form = multipart::Form::new()
                            .text("device_name", this.device_name.clone())
                            .part("file", part);
                        let res = this
                            .http
                            .post(format!("{}/api/messages/file", srv.base_url()))
                            .bearer_auth(&srv.token)
                            .multipart(form)
                            .send()
                            .await;
                        if let Ok(resp) = res {
                            if resp.status().is_success() {
                                if let Ok(msg) = resp.json::<RelayMessage>().await {
                                    this.state.lock().unwrap().upsert_message(msg);
                                }
                            }
                        }
                    }
                    Err(e) => {
                        this.state
                            .lock()
                            .unwrap()
                            .set_toast(format!("读取失败 {name}: {e}"));
                    }
                }
            }
            let mut st = this.state.lock().unwrap();
            st.upload = None;
            st.set_toast(if total == 1 {
                "上传完成".into()
            } else {
                format!("已上传 {total} 个文件")
            });
        });
    }

    pub fn toggle_pin(self: &Arc<Self>, msg: RelayMessage) {
        let this = Arc::clone(self);
        self.rt.spawn(async move {
            let Some(srv) = this.state.lock().unwrap().active_server.clone() else {
                return;
            };
            if let Ok(resp) = this
                .http
                .patch(format!("{}/api/messages/{}/pin", srv.base_url(), msg.id))
                .bearer_auth(&srv.token)
                .json(&serde_json::json!({ "pinned": !msg.pinned }))
                .send()
                .await
            {
                if let Ok(updated) = resp.json::<RelayMessage>().await {
                    this.state.lock().unwrap().upsert_message(updated);
                }
            }
        });
    }

    pub fn delete_message(self: &Arc<Self>, id: i64) {
        let this = Arc::clone(self);
        self.rt.spawn(async move {
            let Some(srv) = this.state.lock().unwrap().active_server.clone() else {
                return;
            };
            if let Ok(resp) = this
                .http
                .delete(format!("{}/api/messages/{}", srv.base_url(), id))
                .bearer_auth(&srv.token)
                .send()
                .await
            {
                if resp.status().is_success() {
                    let mut st = this.state.lock().unwrap();
                    st.messages.retain(|m| m.id != id);
                    st.bump();
                }
            }
        });
    }

    pub fn load_older_messages(self: &Arc<Self>) {
        let this = Arc::clone(self);
        self.rt.spawn(async move {
            let (srv, first_id) = {
                let st = this.state.lock().unwrap();
                (st.active_server.clone(), st.messages.first().map(|m| m.id))
            };
            let (Some(srv), Some(before_id)) = (srv, first_id) else {
                return;
            };
            if let Ok(resp) = this
                .http
                .get(format!(
                    "{}/api/messages?before_id={}&limit=50",
                    srv.base_url(),
                    before_id
                ))
                .bearer_auth(&srv.token)
                .send()
                .await
            {
                if let Ok(page) = resp.json::<MessagesPage>().await {
                    let mut st = this.state.lock().unwrap();
                    let mut combined = page.messages;
                    combined.append(&mut st.messages);
                    st.messages = combined;
                    st.has_more = page.has_more;
                    st.bump();
                }
            }
        });
    }

    pub fn start_download(
        self: &Arc<Self>,
        server: ServerProfile,
        msg: RelayMessage,
        custom_dest: Option<PathBuf>,
    ) {
        let key = format!("{}-{}", server.id, msg.id);
        if let Some(old) = self.dl_aborts.lock().unwrap().remove(&key) {
            old.abort();
        }

        let safe_name = if msg.file_name.is_empty() {
            format!("relaybox-{}.bin", msg.id)
        } else {
            msg.file_name.clone()
        };
        let final_path = custom_dest
            .unwrap_or_else(|| unique_download_path(&default_downloads_dir(), &safe_name));
        let part_path = PathBuf::from(format!("{}.part", final_path.display()));
        let existing_offset = std::fs::metadata(&part_path).map(|m| m.len()).unwrap_or(0);

        let rec = DownloadRecord {
            id: key.clone(),
            message_id: msg.id,
            server_id: server.id.clone(),
            file_name: safe_name.clone(),
            state: DownloadState::Downloading,
            received_bytes: existing_offset,
            total_bytes: msg.file_size,
            local_path: Some(final_path.to_string_lossy().into_owned()),
            error_message: None,
            updated_at: Utc::now(),
        };
        self.state.lock().unwrap().upsert_download(rec);

        let this = Arc::clone(self);
        let key_clone = key.clone();
        let handle = self.rt.spawn(async move {
            let res = this
                .stream_download_resumable(
                    &server,
                    msg.id,
                    &part_path,
                    &final_path,
                    existing_offset,
                    msg.file_size,
                    &key_clone,
                )
                .await;
            let mut st = this.state.lock().unwrap();
            if let Some(r) = st.downloads.iter_mut().find(|d| d.id == key_clone) {
                match res {
                    Ok(()) => {
                        r.state = DownloadState::Completed;
                        if r.total_bytes > 0 {
                            r.received_bytes = r.total_bytes;
                        }
                        r.local_path = Some(final_path.to_string_lossy().into_owned());
                        r.error_message = None;
                        r.updated_at = Utc::now();
                        save_downloads(&st.downloads);
                        st.set_toast(format!("下载完成：{safe_name}"));
                    }
                    Err(e) => {
                        r.state = DownloadState::Failed;
                        r.error_message = Some(e.to_string());
                        r.updated_at = Utc::now();
                        save_downloads(&st.downloads);
                        st.bump();
                    }
                }
            }
            this.dl_aborts.lock().unwrap().remove(&key_clone);
        });
        self.dl_aborts
            .lock()
            .unwrap()
            .insert(key, handle.abort_handle());
    }

    pub fn cancel_download(&self, id: &str) {
        if let Some(h) = self.dl_aborts.lock().unwrap().remove(id) {
            h.abort();
        }
        let mut st = self.state.lock().unwrap();
        if let Some(r) = st.downloads.iter_mut().find(|d| d.id == id) {
            if r.state == DownloadState::Downloading {
                r.state = DownloadState::Cancelled;
                r.error_message = Some("已暂停（支持断点续传）".into());
                r.updated_at = Utc::now();
            }
        }
        save_downloads(&st.downloads);
        st.bump();
    }

    pub fn remove_download_record(&self, id: &str) {
        self.cancel_download(id);
        let mut st = self.state.lock().unwrap();
        st.downloads.retain(|d| d.id != id);
        save_downloads(&st.downloads);
        st.bump();
    }

    pub fn clear_completed_downloads(&self) {
        let mut st = self.state.lock().unwrap();
        st.downloads.retain(|d| d.state != DownloadState::Completed);
        save_downloads(&st.downloads);
        st.bump();
    }

    pub fn copy_image_to_clipboard(self: &Arc<Self>, server: ServerProfile, msg_id: i64) {
        let this = Arc::clone(self);
        self.rt.spawn(async move {
            let url = format!(
                "{}/api/files/{}?token={}",
                server.base_url(),
                msg_id,
                urlencoding(&server.token)
            );
            match this.http.get(&url).send().await {
                Ok(resp) if resp.status().is_success() => {
                    if let Ok(bytes) = resp.bytes().await {
                        match crate::clipboard::write_image_bytes(&bytes) {
                            Ok(()) => this.state.lock().unwrap().set_toast("已复制原图到剪贴板"),
                            Err(e) => this.state.lock().unwrap().set_toast(format!("复制原图失败：{e}")),
                        }
                    }
                }
                _ => this.state.lock().unwrap().set_toast("下载原图失败"),
            }
        });
    }

    async fn stream_download_resumable(
        &self,
        server: &ServerProfile,
        msg_id: i64,
        part_path: &PathBuf,
        final_path: &PathBuf,
        mut offset: u64,
        expected_total: u64,
        key: &str,
    ) -> Result<()> {
        let url = format!(
            "{}/api/files/{}?token={}",
            server.base_url(),
            msg_id,
            urlencoding(&server.token)
        );
        let mut req = self.http.get(&url);
        if offset > 0 {
            req = req.header("Range", format!("bytes={offset}-"));
        }
        let resp = req.send().await?;
        let status = resp.status();
        let mut total = expected_total;

        if status == reqwest::StatusCode::PARTIAL_CONTENT {
            if let Some(cr) = resp.headers().get("content-range").and_then(|v| v.to_str().ok()) {
                if let Some(slash) = cr.rfind('/') {
                    if let Ok(parsed) = cr[slash + 1..].parse::<u64>() {
                        total = parsed;
                    }
                }
            }
        } else if status == reqwest::StatusCode::OK {
            offset = 0;
            let _ = tokio::fs::remove_file(part_path).await;
            if let Some(len) = resp.content_length() {
                total = len;
            }
        } else if status == reqwest::StatusCode::RANGE_NOT_SATISFIABLE {
            let _ = tokio::fs::remove_file(part_path).await;
            return Err(anyhow!("断点已失效，请点继续重试"));
        } else {
            return Err(anyhow!("HTTP {}", status));
        }

        if let Some(parent) = final_path.parent() {
            let _ = tokio::fs::create_dir_all(parent).await;
        }
        let mut file = tokio::fs::OpenOptions::new()
            .create(true)
            .write(true)
            .append(offset > 0)
            .truncate(offset == 0)
            .open(part_path)
            .await?;

        let mut stream = resp.bytes_stream();
        let mut received = offset;
        let mut last_emit = Instant::now() - Duration::from_secs(1);

        while let Some(chunk) = stream.next().await {
            let data = chunk?;
            file.write_all(&data).await?;
            received += data.len() as u64;
            if last_emit.elapsed() >= Duration::from_millis(120) {
                last_emit = Instant::now();
                let mut st = self.state.lock().unwrap();
                if let Some(r) = st.downloads.iter_mut().find(|d| d.id == key) {
                    r.received_bytes = received;
                    if total > 0 {
                        r.total_bytes = total;
                    }
                }
                st.bump();
            }
        }
        file.flush().await?;
        drop(file);

        let _ = tokio::fs::remove_file(final_path).await;
        tokio::fs::rename(part_path, final_path).await?;
        Ok(())
    }

    async fn ping_server(&self, host: &str, port: u16) -> Result<ServerPing> {
        let resp = self
            .ping_http
            .get(format!("http://{host}:{port}/api/ping"))
            .send()
            .await?;
        if !resp.status().is_success() {
            return Err(anyhow!("HTTP {}", resp.status()));
        }
        Ok(resp.json::<ServerPing>().await?)
    }

    async fn load_initial_messages(&self, server: &ServerProfile) {
        if let Ok(resp) = self
            .http
            .get(format!("{}/api/messages?limit=50", server.base_url()))
            .bearer_auth(&server.token)
            .send()
            .await
        {
            if let Ok(page) = resp.json::<MessagesPage>().await {
                let mut st = self.state.lock().unwrap();
                st.messages = page.messages;
                st.has_more = page.has_more;
                st.status_hint.clear();
                st.bump();
            }
        }
    }

    async fn sync_incremental(&self, server: &ServerProfile) {
        let last_id = self.state.lock().unwrap().messages.last().map(|m| m.id);
        let Some(after_id) = last_id else {
            self.load_initial_messages(server).await;
            return;
        };
        if let Ok(resp) = self
            .http
            .get(format!(
                "{}/api/messages?after_id={after_id}&limit=200",
                server.base_url()
            ))
            .bearer_auth(&server.token)
            .send()
            .await
        {
            if let Ok(page) = resp.json::<MessagesPage>().await {
                let mut st = self.state.lock().unwrap();
                for m in page.messages {
                    st.upsert_message(m);
                }
            }
        }
    }

    fn start_ws(self: &Arc<Self>, profile: ServerProfile) {
        if let Some(old) = self.ws_abort.lock().unwrap().take() {
            old.abort();
        }
        let this = Arc::clone(self);
        let handle = self.rt.spawn(async move {
            loop {
                let mut ws_url = Url::parse(&format!("ws://{}:{}/api/ws", profile.host, profile.port)).unwrap();
                ws_url
                    .query_pairs_mut()
                    .append_pair("token", &profile.token)
                    .append_pair("device", &this.device_name);

                match connect_async(ws_url.as_str()).await {
                    Ok((mut stream, _)) => {
                        {
                            let mut st = this.state.lock().unwrap();
                            st.is_connected = true;
                            st.status_hint.clear();
                            st.bump();
                        }
                        this.sync_incremental(&profile).await;

                        while let Some(Ok(msg)) = stream.next().await {
                            if let tokio_tungstenite::tungstenite::Message::Text(txt) = msg {
                                if let Ok(v) = serde_json::from_str::<serde_json::Value>(&txt) {
                                    match v.get("event").and_then(|e| e.as_str()) {
                                        Some("message.created") | Some("message.updated") => {
                                            if let Some(d) = v.get("data") {
                                                if let Ok(m) = serde_json::from_value::<RelayMessage>(d.clone()) {
                                                    this.state.lock().unwrap().upsert_message(m);
                                                }
                                            }
                                        }
                                        Some("message.deleted") => {
                                            if let Some(id) = v.pointer("/data/id").and_then(|x| x.as_i64()) {
                                                let mut st = this.state.lock().unwrap();
                                                st.messages.retain(|m| m.id != id);
                                                st.bump();
                                            }
                                        }
                                        _ => {}
                                    }
                                }
                            }
                        }
                    }
                    Err(_) => {}
                }
                {
                    let mut st = this.state.lock().unwrap();
                    st.is_connected = false;
                    st.bump();
                }
                tokio::time::sleep(Duration::from_secs(2)).await;
            }
        });
        *self.ws_abort.lock().unwrap() = Some(handle.abort_handle());
    }
}

fn urlencoding(s: &str) -> String {
    url::form_urlencoded::byte_serialize(s.as_bytes()).collect()
}
