use crate::api::RelayBackend;
use crate::clipboard::{self, ClipboardContent};
use crate::models::{DownloadRecord, DownloadState, RelayMessage, ServerProfile};
use gpui::{
    div, img, prelude::*, px, rgb, rgba, Context, FocusHandle, Focusable, Image, ImageFormat,
    KeyDownEvent, Render, SharedString, Window,
};
use std::collections::HashSet;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ActiveTab {
    Feed,
    Downloads,
    Settings,
}

pub struct RelayBoxAppView {
    backend: Arc<RelayBackend>,
    focus_handle: FocusHandle,
    tab: ActiveTab,
    input_text: String,
    expanded_ids: HashSet<i64>,
    qr_preview: Option<(ServerProfile, Arc<Image>)>,
    last_version: u64,
}

impl RelayBoxAppView {
    pub fn new(backend: Arc<RelayBackend>, cx: &mut Context<Self>) -> Self {
        let focus_handle = cx.focus_handle();
        let view = Self {
            backend: Arc::clone(&backend),
            focus_handle,
            tab: ActiveTab::Feed,
            input_text: String::new(),
            expanded_ids: HashSet::new(),
            qr_preview: None,
            last_version: 0,
        };

        // Lightweight background poller to wake GPUI whenever the Tokio backend updates state.
        let poll_backend = Arc::clone(&backend);
        cx.spawn(async move |this, cx| loop {
            cx.background_executor()
                .timer(Duration::from_millis(120))
                .await;
            let ver = poll_backend.state.lock().unwrap().version;
            let keep_running = this
                .update(cx, |view, cx| {
                    if view.last_version != ver {
                        view.last_version = ver;
                        cx.notify();
                    }
                })
                .is_ok();
            if !keep_running {
                break;
            }
        })
        .detach();

        view
    }

    fn handle_key_down(&mut self, event: &KeyDownEvent, _window: &mut Window, cx: &mut Context<Self>) {
        if self.tab != ActiveTab::Feed {
            return;
        }
        let ks = &event.keystroke;
        if (ks.modifiers.control || ks.modifiers.platform) && ks.key.eq_ignore_ascii_case("v") {
            self.paste_and_send(cx);
            return;
        }
        match ks.key.as_str() {
            "enter" => {
                if !self.input_text.trim().is_empty() {
                    let txt = std::mem::take(&mut self.input_text);
                    self.backend.send_text(txt);
                    cx.notify();
                }
            }
            "backspace" => {
                self.input_text.pop();
                cx.notify();
            }
            "space" => {
                self.input_text.push(' ');
                cx.notify();
            }
            _ => {
                if let Some(ch) = &ks.key_char {
                    if !ks.modifiers.control && !ks.modifiers.platform && !ks.modifiers.alt {
                        self.input_text.push_str(ch);
                        cx.notify();
                    }
                }
            }
        }
    }

    fn paste_and_send(&mut self, cx: &mut Context<Self>) {
        match clipboard::read_clipboard() {
            ClipboardContent::ImagePng(png) => {
                let ts = chrono::Utc::now().timestamp();
                self.backend
                    .upload_bytes(png, format!("screenshot-{ts}.png"), "image/png".into());
            }
            ClipboardContent::Text(txt) => {
                self.backend.send_text(txt);
            }
            ClipboardContent::Empty => {
                self.backend.state.lock().unwrap().set_toast("剪贴板为空");
            }
        }
        cx.notify();
    }

    fn pick_and_upload_files(&mut self, cx: &mut Context<Self>) {
        let backend = Arc::clone(&self.backend);
        std::thread::spawn(move || {
            if let Some(files) = rfd::FileDialog::new().pick_files() {
                backend.upload_files(files);
            }
        });
        cx.notify();
    }

    fn pair_from_clipboard(&mut self, cx: &mut Context<Self>) {
        if let ClipboardContent::Text(txt) = clipboard::read_clipboard() {
            if let Some(prof) = ServerProfile::parse_pairing_uri(&txt) {
                self.backend.add_or_update_profile(prof);
                cx.notify();
                return;
            }
        }
        self.backend
            .state
            .lock()
            .unwrap()
            .set_toast("请先复制 relaybox://pair?... 配对链接到剪贴板");
        cx.notify();
    }

    fn save_message_file(&self, srv: ServerProfile, msg: RelayMessage, ask_location: bool) {
        let backend = Arc::clone(&self.backend);
        if ask_location {
            let default_name = if msg.file_name.is_empty() {
                format!("relaybox-{}.bin", msg.id)
            } else {
                msg.file_name.clone()
            };
            std::thread::spawn(move || {
                if let Some(dest) = rfd::FileDialog::new().set_file_name(&default_name).save_file()
                {
                    backend.start_download(srv, msg, Some(dest));
                }
            });
        } else {
            backend.start_download(srv, msg, None);
        }
    }

    fn open_qr_for(&mut self, prof: ServerProfile, cx: &mut Context<Self>) {
        match clipboard::generate_qr_png(&prof.pairing_uri()) {
            Ok(png) => {
                let image = Arc::new(Image::from_bytes(ImageFormat::Png, png));
                self.qr_preview = Some((prof, image));
            }
            Err(e) => {
                self.backend
                    .state
                    .lock()
                    .unwrap()
                    .set_toast(format!("二维码生成失败：{e}"));
            }
        }
        cx.notify();
    }

    fn render_header(
        &self,
        snap: &crate::api::SharedState,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let active_dl = snap
            .downloads
            .iter()
            .filter(|d| d.state == DownloadState::Downloading)
            .count();
        let dl_label = if active_dl > 0 {
            format!("下载({active_dl})")
        } else {
            "下载".into()
        };
        let server_label = snap
            .active_server
            .as_ref()
            .map(|s| s.name.clone())
            .unwrap_or_else(|| "未连接".into());

        div()
            .flex()
            .items_center()
            .justify_between()
            .px(px(14.0))
            .py(px(10.0))
            .bg(rgb(0x171A21))
            .border_b_1()
            .border_color(rgb(0x2B313F))
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(8.0))
                    .child(
                        div()
                            .w(px(9.0))
                            .h(px(9.0))
                            .rounded_full()
                            .bg(if snap.is_connected {
                                rgb(0x22C55E)
                            } else {
                                rgb(0xF59E0B)
                            }),
                    )
                    .child(
                        div()
                            .text_sm()
                            .font_weight(gpui::FontWeight::SEMIBOLD)
                            .text_color(rgb(0xE8ECF3))
                            .child(format!("{server_label} · RelayBox")),
                    ),
            )
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(6.0))
                    .child(self.nav_btn("消息", self.tab == ActiveTab::Feed, cx.listener(|this, _, _, cx| {
                        this.tab = ActiveTab::Feed;
                        this.qr_preview = None;
                        cx.notify();
                    })))
                    .child(self.nav_btn(&dl_label, self.tab == ActiveTab::Downloads, cx.listener(|this, _, _, cx| {
                        this.tab = ActiveTab::Downloads;
                        this.qr_preview = None;
                        cx.notify();
                    })))
                    .child(self.nav_btn("设置", self.tab == ActiveTab::Settings, cx.listener(|this, _, _, cx| {
                        this.tab = ActiveTab::Settings;
                        cx.notify();
                    })))
                    .child(
                        div()
                            .id("paste-send-btn")
                            .px(px(10.0))
                            .py(px(5.0))
                            .rounded(px(7.0))
                            .bg(rgb(0x2563EB))
                            .text_xs()
                            .text_color(rgb(0xFFFFFF))
                            .cursor_pointer()
                            .child("粘贴发送")
                            .on_click(cx.listener(|this, _, _, cx| this.paste_and_send(cx))),
                    ),
            )
    }

    fn nav_btn(
        &self,
        label: &str,
        active: bool,
        on_click: impl Fn(&gpui::ClickEvent, &mut Window, &mut gpui::App) + 'static,
    ) -> impl IntoElement {
        let id = SharedString::from(format!("nav-{label}"));
        div()
            .id(id)
            .px(px(9.0))
            .py(px(5.0))
            .rounded(px(7.0))
            .bg(if active { rgb(0x2B3447) } else { rgb(0x1F242E) })
            .border_1()
            .border_color(if active { rgb(0x3B82F6) } else { rgb(0x2B313F) })
            .text_xs()
            .text_color(rgb(0xE8ECF3))
            .cursor_pointer()
            .child(label.to_string())
            .on_click(on_click)
    }

    fn render_feed(
        &self,
        snap: &crate::api::SharedState,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let mut feed_list = div()
            .id("feed-scroll")
            .flex_1()
            .overflow_y_scroll()
            .p(px(14.0))
            .flex()
            .flex_col()
            .gap(px(10.0));

        if snap.config.profiles.is_empty() {
            feed_list = feed_list.child(
                div()
                    .mt(px(60.0))
                    .flex()
                    .flex_col()
                    .items_center()
                    .gap(px(12.0))
                    .child(
                        div()
                            .text_base()
                            .font_weight(gpui::FontWeight::SEMIBOLD)
                            .text_color(rgb(0xE8ECF3))
                            .child("还没有配置 RelayBox 服务端"),
                    )
                    .child(
                        div()
                            .text_xs()
                            .text_color(rgb(0x8B95A7))
                            .child("复制任意客户端的 relaybox://pair?... 链接，点击下方按钮一键配对。"),
                    )
                    .child(
                        div()
                            .id("empty-pair-btn")
                            .px(px(14.0))
                            .py(px(7.0))
                            .rounded(px(8.0))
                            .bg(rgb(0x2563EB))
                            .text_xs()
                            .text_color(rgb(0xFFFFFF))
                            .cursor_pointer()
                            .child("从剪贴板粘贴配对链接")
                            .on_click(cx.listener(|this, _, _, cx| this.pair_from_clipboard(cx))),
                    ),
            );
        } else {
            if snap.has_more {
                feed_list = feed_list.child(
                    div()
                        .id("load-more-btn")
                        .mx_auto()
                        .px(px(12.0))
                        .py(px(4.0))
                        .rounded(px(6.0))
                        .bg(rgb(0x1F242E))
                        .text_xs()
                        .text_color(rgb(0x93C5FD))
                        .cursor_pointer()
                        .child("加载更早消息")
                        .on_click(cx.listener(|this, _, _, _| this.backend.load_older_messages())),
                );
            }

            if snap.messages.is_empty() {
                feed_list = feed_list.child(
                    div()
                        .mt(px(50.0))
                        .mx_auto()
                        .text_xs()
                        .text_color(rgb(0x8B95A7))
                        .child("暂无消息。点右上角「粘贴发送」或下方选文件/输入文字即可同步。"),
                );
            }

            for msg in &snap.messages {
                let dl = snap.active_server.as_ref().and_then(|srv| {
                    let key = format!("{}-{}", srv.id, msg.id);
                    snap.downloads.iter().find(|d| d.id == key).cloned()
                });
                feed_list = feed_list.child(self.render_message_card(
                    msg.clone(),
                    snap.active_server.clone(),
                    dl,
                    snap.config.collapse_long_text,
                    snap.config.ask_save_location,
                    cx,
                ));
            }
        }

        // Composer footer
        let mut composer = div()
            .px(px(12.0))
            .py(px(10.0))
            .bg(rgb(0x171A21))
            .border_t_1()
            .border_color(rgb(0x2B313F))
            .flex()
            .flex_col()
            .gap(px(6.0));

        if let Some(up) = &snap.upload {
            composer = composer.child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .px(px(8.0))
                    .py(px(4.0))
                    .rounded(px(6.0))
                    .bg(rgb(0x1F242E))
                    .text_xs()
                    .text_color(rgb(0x93C5FD))
                    .child(up.label.clone()),
            );
        }

        let input_display = if self.input_text.is_empty() {
            "直接打字回车发送，或按 Ctrl+V 粘贴截图/文字...".to_string()
        } else {
            self.input_text.clone()
        };
        let is_placeholder = self.input_text.is_empty();

        composer = composer.child(
            div()
                .flex()
                .items_center()
                .gap(px(8.0))
                .child(
                    div()
                        .id("pick-files-btn")
                        .px(px(10.0))
                        .py(px(7.0))
                        .rounded(px(8.0))
                        .bg(rgb(0x1F242E))
                        .border_1()
                        .border_color(rgb(0x2B313F))
                        .text_xs()
                        .text_color(rgb(0xE8ECF3))
                        .cursor_pointer()
                        .child("选文件")
                        .on_click(cx.listener(|this, _, _, cx| this.pick_and_upload_files(cx))),
                )
                .child(
                    div()
                        .flex_1()
                        .px(px(10.0))
                        .py(px(7.0))
                        .rounded(px(8.0))
                        .bg(rgb(0x0F1115))
                        .border_1()
                        .border_color(rgb(0x2B313F))
                        .text_xs()
                        .text_color(if is_placeholder {
                            rgb(0x64748B)
                        } else {
                            rgb(0xE8ECF3)
                        })
                        .child(input_display),
                )
                .child(
                    div()
                        .id("send-text-btn")
                        .px(px(14.0))
                        .py(px(7.0))
                        .rounded(px(8.0))
                        .bg(rgb(0x3B82F6))
                        .text_xs()
                        .text_color(rgb(0xFFFFFF))
                        .cursor_pointer()
                        .child("发送")
                        .on_click(cx.listener(|this, _, _, cx| {
                            if !this.input_text.trim().is_empty() {
                                let txt = std::mem::take(&mut this.input_text);
                                this.backend.send_text(txt);
                                cx.notify();
                            }
                        })),
                ),
        );

        div()
            .flex_1()
            .min_h(px(0.0))
            .flex()
            .flex_col()
            .child(feed_list)
            .child(composer)
    }

    fn render_message_card(
        &self,
        msg: RelayMessage,
        server: Option<ServerProfile>,
        dl: Option<DownloadRecord>,
        collapse_enabled: bool,
        ask_save: bool,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let mut card = div()
            .p(px(12.0))
            .rounded(px(11.0))
            .bg(rgb(0x1F242E))
            .border_1()
            .border_color(if msg.pinned {
                rgb(0xD97706)
            } else {
                rgb(0x2B313F)
            })
            .flex()
            .flex_col()
            .gap(px(8.0));

        // Meta row
        card = card.child(
            div()
                .flex()
                .items_center()
                .justify_between()
                .child(
                    div()
                        .flex()
                        .items_center()
                        .gap(px(6.0))
                        .child(
                            div()
                                .px(px(8.0))
                                .py(px(2.0))
                                .rounded(px(99.0))
                                .bg(rgba(0x3B82F626))
                                .text_xs()
                                .text_color(rgb(0x93C5FD))
                                .child(msg.device_name.clone()),
                        )
                        .when(msg.pinned, |el| {
                            el.child(div().text_xs().text_color(rgb(0xF59E0B)).child("★ 收藏"))
                        }),
                )
                .child(
                    div()
                        .text_xs()
                        .text_color(rgb(0x8B95A7))
                        .child(msg.formatted_time()),
                ),
        );

        // File / Image / Video block
        if msg.is_image() || msg.is_file() {
            let icon = if msg.is_image() {
                "🖼️"
            } else if msg.is_video() {
                "🎬"
            } else {
                "📄"
            };
            card = card.child(
                div()
                    .p(px(9.0))
                    .rounded(px(8.0))
                    .bg(rgb(0x171A21))
                    .border_1()
                    .border_color(rgb(0x2B313F))
                    .flex()
                    .items_center()
                    .gap(px(8.0))
                    .child(div().text_sm().child(icon))
                    .child(
                        div()
                            .flex_1()
                            .flex()
                            .flex_col()
                            .gap(px(2.0))
                            .child(
                                div()
                                    .text_xs()
                                    .font_weight(gpui::FontWeight::MEDIUM)
                                    .text_color(rgb(0xE8ECF3))
                                    .child(if msg.file_name.is_empty() {
                                        format!("file-{}", msg.id)
                                    } else {
                                        msg.file_name.clone()
                                    }),
                            )
                            .child(
                                div()
                                    .text_xs()
                                    .text_color(rgb(0x8B95A7))
                                    .child(msg.formatted_size()),
                            ),
                    ),
            );
        }

        // Text with optional collapse
        if !msg.text.is_empty() {
            let is_long = msg.is_long_text();
            let is_expanded = self.expanded_ids.contains(&msg.id);
            let should_collapse = collapse_enabled && is_long && !is_expanded;
            let shown = if should_collapse {
                msg.preview_text()
            } else {
                msg.text.clone()
            };
            let msg_id = msg.id;

            let mut txt_col = div().flex().flex_col().gap(px(4.0)).child(
                div()
                    .text_sm()
                    .text_color(rgb(0xE8ECF3))
                    .child(shown),
            );
            if collapse_enabled && is_long {
                txt_col = txt_col.child(
                    div()
                        .id(SharedString::from(format!("expand-{msg_id}")))
                        .text_xs()
                        .text_color(rgb(0x60A5FA))
                        .cursor_pointer()
                        .child(if is_expanded { "收起" } else { "展开全文" })
                        .on_click(cx.listener(move |this, _, _, cx| {
                            if !this.expanded_ids.remove(&msg_id) {
                                this.expanded_ids.insert(msg_id);
                            }
                            cx.notify();
                        })),
                );
            }
            card = card.child(txt_col);
        }

        // Inline download bar
        if let Some(rec) = dl {
            card = card.child(self.render_inline_download(rec, server.clone(), msg.clone(), cx));
        }

        // Action row
        let mut actions = div().flex().flex_wrap().gap(px(6.0));
        if !msg.text.is_empty() {
            let txt = msg.text.clone();
            actions = actions.child(self.small_btn(
                format!("copy-txt-{}", msg.id),
                "复制文字",
                cx.listener(move |this, _, _, _| {
                    let _ = clipboard::write_text(&txt);
                    this.backend.state.lock().unwrap().set_toast("已复制文字");
                }),
            ));
        }
        if msg.is_image() {
            if let Some(srv) = server.clone() {
                let id = msg.id;
                actions = actions.child(self.small_btn(
                    format!("copy-img-{id}"),
                    "复制原图",
                    cx.listener(move |this, _, _, _| {
                        this.backend.copy_image_to_clipboard(srv.clone(), id);
                    }),
                ));
            }
        }
        if msg.is_image() || msg.is_file() {
            if let Some(srv) = server.clone() {
                let m = msg.clone();
                actions = actions.child(self.small_btn(
                    format!("save-{}", msg.id),
                    "保存",
                    cx.listener(move |this, _, _, _| {
                        this.save_message_file(srv.clone(), m.clone(), ask_save);
                    }),
                ));
            }
        }
        {
            let m = msg.clone();
            actions = actions.child(self.small_btn(
                format!("pin-{}", msg.id),
                if msg.pinned { "★ 已收藏" } else { "☆ 收藏" },
                cx.listener(move |this, _, _, _| this.backend.toggle_pin(m.clone())),
            ));
        }
        {
            let id = msg.id;
            actions = actions.child(self.small_btn(
                format!("del-{id}"),
                "删除",
                cx.listener(move |this, _, _, _| this.backend.delete_message(id)),
            ));
        }

        card.child(actions)
    }

    fn render_inline_download(
        &self,
        rec: DownloadRecord,
        server: Option<ServerProfile>,
        msg: RelayMessage,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let mut box_el = div()
            .p(px(8.0))
            .rounded(px(7.0))
            .bg(rgb(0x171A21))
            .flex()
            .flex_col()
            .gap(px(5.0));

        match rec.state {
            DownloadState::Downloading => {
                let rec_id = rec.id.clone();
                let pct = (rec.progress() * 100.0).clamp(0.0, 100.0);
                box_el = box_el
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .justify_between()
                            .child(
                                div()
                                    .text_xs()
                                    .text_color(rgb(0x93C5FD))
                                    .child(format!("下载中 · {}", rec.formatted_progress())),
                            )
                            .child(self.small_btn(
                                format!("pause-{rec_id}"),
                                "暂停",
                                cx.listener(move |this, _, _, _| {
                                    this.backend.cancel_download(&rec_id);
                                }),
                            )),
                    )
                    .child(
                        div()
                            .h(px(4.0))
                            .w_full()
                            .rounded(px(2.0))
                            .bg(rgb(0x2B313F))
                            .child(
                                div()
                                    .h(px(4.0))
                                    .w(gpui::relative(pct / 100.0))
                                    .rounded(px(2.0))
                                    .bg(rgb(0x3B82F6)),
                            ),
                    );
            }
            DownloadState::Completed => {
                let local_path = rec.local_path.clone();
                box_el = box_el.child(
                    div()
                        .flex()
                        .items_center()
                        .justify_between()
                        .child(
                            div()
                                .text_xs()
                                .text_color(rgb(0x22C55E))
                                .child("✓ 已下载"),
                        )
                        .when_some(local_path, |el, p| {
                            let id = rec.id.clone();
                            el.child(self.small_btn(
                                format!("open-{id}"),
                                "打开目录",
                                cx.listener(move |_, _, _, _| {
                                    let target = PathBuf::from(&p);
                                    let dir = target.parent().unwrap_or(&target);
                                    let _ = open::that(dir);
                                }),
                            ))
                        }),
                );
            }
            DownloadState::Failed | DownloadState::Cancelled => {
                let err = rec
                    .error_message
                    .clone()
                    .unwrap_or_else(|| "下载中断".into());
                let local_dest = rec.local_path.clone().map(PathBuf::from);
                box_el = box_el.child(
                    div()
                        .flex()
                        .items_center()
                        .justify_between()
                        .child(
                            div()
                                .text_xs()
                                .text_color(rgb(0xF59E0B))
                                .child(format!("⚠ {err}")),
                        )
                        .when_some(server, |el, srv| {
                            let id = rec.id.clone();
                            el.child(self.small_btn(
                                format!("resume-{id}"),
                                "继续下载",
                                cx.listener(move |this, _, _, _| {
                                    this.backend
                                        .start_download(srv.clone(), msg.clone(), local_dest.clone());
                                }),
                            ))
                        }),
                );
            }
        }
        box_el
    }

    fn render_downloads(
        &self,
        snap: &crate::api::SharedState,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let mut list = div()
            .id("downloads-scroll")
            .flex_1()
            .overflow_y_scroll()
            .p(px(14.0))
            .flex()
            .flex_col()
            .gap(px(10.0))
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(
                        div()
                            .text_sm()
                            .font_weight(gpui::FontWeight::SEMIBOLD)
                            .text_color(rgb(0xE8ECF3))
                            .child("下载管理（支持断点续传）"),
                    )
                    .child(self.small_btn(
                        "clear-done-dl".into(),
                        "清空已完成",
                        cx.listener(|this, _, _, _| this.backend.clear_completed_downloads()),
                    )),
            );

        if snap.downloads.is_empty() {
            list = list.child(
                div()
                    .mt(px(40.0))
                    .mx_auto()
                    .text_xs()
                    .text_color(rgb(0x8B95A7))
                    .child("暂无下载记录。"),
            );
        }

        for rec in &snap.downloads {
            let srv = snap
                .config
                .profiles
                .iter()
                .find(|p| p.id == rec.server_id)
                .cloned();
            let stub = RelayMessage {
                id: rec.message_id,
                msg_type: "file".into(),
                text: String::new(),
                file_name: rec.file_name.clone(),
                file_size: rec.total_bytes,
                mime_type: String::new(),
                has_thumb: false,
                device_name: String::new(),
                pinned: false,
                created_at: rec.updated_at,
            };
            let rm_id = rec.id.clone();
            list = list.child(
                div()
                    .p(px(10.0))
                    .rounded(px(10.0))
                    .bg(rgb(0x1F242E))
                    .border_1()
                    .border_color(rgb(0x2B313F))
                    .flex()
                    .flex_col()
                    .gap(px(6.0))
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .justify_between()
                            .child(
                                div()
                                    .text_xs()
                                    .font_weight(gpui::FontWeight::MEDIUM)
                                    .text_color(rgb(0xE8ECF3))
                                    .child(rec.file_name.clone()),
                            )
                            .child(self.small_btn(
                                format!("rm-dl-{rm_id}"),
                                "移除",
                                cx.listener(move |this, _, _, _| {
                                    this.backend.remove_download_record(&rm_id);
                                }),
                            )),
                    )
                    .child(self.render_inline_download(rec.clone(), srv, stub, cx)),
            );
        }
        list
    }

    fn render_settings(
        &self,
        snap: &crate::api::SharedState,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let mut panel = div()
            .id("settings-scroll")
            .flex_1()
            .overflow_y_scroll()
            .p(px(14.0))
            .flex()
            .flex_col()
            .gap(px(12.0));

        // Pair from clipboard CTA
        panel = panel.child(
            div()
                .p(px(12.0))
                .rounded(px(10.0))
                .bg(rgb(0x1F242E))
                .border_1()
                .border_color(rgb(0x2B313F))
                .flex()
                .items_center()
                .justify_between()
                .child(
                    div()
                        .flex()
                        .flex_col()
                        .gap(px(2.0))
                        .child(
                            div()
                                .text_xs()
                                .font_weight(gpui::FontWeight::SEMIBOLD)
                                .text_color(rgb(0xE8ECF3))
                                .child("添加公司 / 家里服务端"),
                        )
                        .child(
                            div()
                                .text_xs()
                                .text_color(rgb(0x8B95A7))
                                .child("复制 relaybox://pair?... 链接后一键解析添加"),
                        ),
                )
                .child(
                    div()
                        .id("settings-pair-clip")
                        .px(px(10.0))
                        .py(px(6.0))
                        .rounded(px(7.0))
                        .bg(rgb(0x2563EB))
                        .text_xs()
                        .text_color(rgb(0xFFFFFF))
                        .cursor_pointer()
                        .child("从剪贴板配对")
                        .on_click(cx.listener(|this, _, _, cx| this.pair_from_clipboard(cx))),
                ),
        );

        // Saved servers
        let mut srv_card = div()
            .p(px(12.0))
            .rounded(px(10.0))
            .bg(rgb(0x1F242E))
            .border_1()
            .border_color(rgb(0x2B313F))
            .flex()
            .flex_col()
            .gap(px(8.0))
            .child(
                div()
                    .text_xs()
                    .font_weight(gpui::FontWeight::SEMIBOLD)
                    .text_color(rgb(0xE8ECF3))
                    .child("已保存的服务端"),
            );

        if snap.config.profiles.is_empty() {
            srv_card = srv_card.child(
                div()
                    .text_xs()
                    .text_color(rgb(0x8B95A7))
                    .child("暂无服务端"),
            );
        }
        for p in &snap.config.profiles {
            let is_cur = snap
                .active_server
                .as_ref()
                .map(|a| a.id == p.id)
                .unwrap_or(false);
            let p_sw = p.clone();
            let p_qr = p.clone();
            let p_rm = p.id.clone();
            srv_card = srv_card.child(
                div()
                    .p(px(8.0))
                    .rounded(px(7.0))
                    .bg(rgb(0x171A21))
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .child(
                                div()
                                    .text_xs()
                                    .font_weight(gpui::FontWeight::MEDIUM)
                                    .text_color(rgb(0xE8ECF3))
                                    .child(if is_cur {
                                        format!("● {}", p.name)
                                    } else {
                                        p.name.clone()
                                    }),
                            )
                            .child(
                                div()
                                    .text_xs()
                                    .text_color(rgb(0x8B95A7))
                                    .child(format!("{}:{}", p.host, p.port)),
                            ),
                    )
                    .child(
                        div()
                            .flex()
                            .gap(px(6.0))
                            .child(self.small_btn(
                                format!("qr-{}", p.id),
                                "二维码",
                                cx.listener(move |this, _, _, cx| {
                                    this.open_qr_for(p_qr.clone(), cx);
                                }),
                            ))
                            .when(!is_cur, |el| {
                                el.child(self.small_btn(
                                    format!("sw-{}", p.id),
                                    "切换",
                                    cx.listener(move |this, _, _, _| {
                                        this.backend.select_server(p_sw.clone());
                                    }),
                                ))
                            })
                            .child(self.small_btn(
                                format!("rm-srv-{}", p.id),
                                "删除",
                                cx.listener(move |this, _, _, _| {
                                    this.backend.remove_profile(p_rm.clone());
                                }),
                            )),
                    ),
            );
        }
        panel = panel.child(srv_card);

        // Offline QR Preview Box
        if let Some((prof, qr_img)) = &self.qr_preview {
            let uri = prof.pairing_uri();
            panel = panel.child(
                div()
                    .p(px(14.0))
                    .rounded(px(10.0))
                    .bg(rgb(0x1F242E))
                    .border_1()
                    .border_color(rgb(0x3B82F6))
                    .flex()
                    .flex_col()
                    .items_center()
                    .gap(px(10.0))
                    .child(
                        div()
                            .text_xs()
                            .font_weight(gpui::FontWeight::SEMIBOLD)
                            .text_color(rgb(0xE8ECF3))
                            .child(format!("离线配对二维码：{}", prof.name)),
                    )
                    .child(
                        div()
                            .p(px(10.0))
                            .rounded(px(10.0))
                            .bg(rgb(0xFFFFFF))
                            .child(img(Arc::clone(qr_img)).w(px(200.0)).h(px(200.0))),
                    )
                    .child(
                        div()
                            .flex()
                            .gap(px(8.0))
                            .child(self.small_btn(
                                "copy-qr-uri".into(),
                                "复制配对链接",
                                cx.listener(move |this, _, _, _| {
                                    let _ = clipboard::write_text(&uri);
                                    this.backend.state.lock().unwrap().set_toast("已复制配对链接");
                                }),
                            ))
                            .child(self.small_btn(
                                "close-qr".into(),
                                "收起二维码",
                                cx.listener(|this, _, _, cx| {
                                    this.qr_preview = None;
                                    cx.notify();
                                }),
                            )),
                    ),
            );
        }

        // Preferences
        panel = panel.child(
            div()
                .p(px(12.0))
                .rounded(px(10.0))
                .bg(rgb(0x1F242E))
                .border_1()
                .border_color(rgb(0x2B313F))
                .flex()
                .flex_col()
                .gap(px(10.0))
                .child(
                    div()
                        .text_xs()
                        .font_weight(gpui::FontWeight::SEMIBOLD)
                        .text_color(rgb(0xE8ECF3))
                        .child("下载与显示设置"),
                )
                .child(self.toggle_row(
                    "toggle-ask-save",
                    "每次保存时询问保存位置（关闭则默认保存到系统「下载」目录）",
                    snap.config.ask_save_location,
                    cx.listener(|this, _, _, _| this.backend.toggle_ask_save()),
                ))
                .child(self.toggle_row(
                    "toggle-collapse-text",
                    "折叠长文字（超过 4 行默认收起，点开可查看全文）",
                    snap.config.collapse_long_text,
                    cx.listener(|this, _, _, _| this.backend.toggle_collapse_long_text()),
                )),
        );

        panel
    }

    fn toggle_row(
        &self,
        id: &'static str,
        label: &'static str,
        checked: bool,
        on_click: impl Fn(&gpui::ClickEvent, &mut Window, &mut gpui::App) + 'static,
    ) -> impl IntoElement {
        div()
            .id(id)
            .flex()
            .items_center()
            .justify_between()
            .cursor_pointer()
            .child(div().text_xs().text_color(rgb(0xE8ECF3)).child(label))
            .child(
                div()
                    .px(px(10.0))
                    .py(px(3.0))
                    .rounded(px(99.0))
                    .bg(if checked { rgb(0x2563EB) } else { rgb(0x2B313F) })
                    .text_xs()
                    .text_color(rgb(0xFFFFFF))
                    .child(if checked { "开启" } else { "关闭" }),
            )
            .on_click(on_click)
    }

    fn small_btn(
        &self,
        id: String,
        label: &'static str,
        on_click: impl Fn(&gpui::ClickEvent, &mut Window, &mut gpui::App) + 'static,
    ) -> impl IntoElement {
        div()
            .id(SharedString::from(id))
            .px(px(8.0))
            .py(px(3.0))
            .rounded(px(6.0))
            .bg(rgb(0x282F3C))
            .border_1()
            .border_color(rgb(0x3B4354))
            .text_xs()
            .text_color(rgb(0xE8ECF3))
            .cursor_pointer()
            .child(label)
            .on_click(on_click)
    }
}

impl Focusable for RelayBoxAppView {
    fn focus_handle(&self, _cx: &gpui::App) -> FocusHandle {
        self.focus_handle.clone()
    }
}

impl Render for RelayBoxAppView {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let snap = self.backend.snapshot();
        let active_toast = snap
            .toast
            .as_ref()
            .filter(|(_, t)| t.elapsed() < Duration::from_secs(2))
            .map(|(s, _)| s.clone());

        div()
            .track_focus(&self.focus_handle)
            .on_key_down(cx.listener(Self::handle_key_down))
            .size_full()
            .bg(rgb(0x0F1115))
            .text_color(rgb(0xE8ECF3))
            .flex()
            .flex_col()
            .relative()
            .child(self.render_header(&snap, cx))
            .child(match self.tab {
                ActiveTab::Feed => self.render_feed(&snap, cx).into_any_element(),
                ActiveTab::Downloads => self.render_downloads(&snap, cx).into_any_element(),
                ActiveTab::Settings => self.render_settings(&snap, cx).into_any_element(),
            })
            .when_some(active_toast, |el, msg| {
                el.child(
                    div()
                        .absolute()
                        .top(px(54.0))
                        .left(px(0.0))
                        .right(px(0.0))
                        .flex()
                        .justify_center()
                        .child(
                            div()
                                .px(px(14.0))
                                .py(px(6.0))
                                .rounded(px(99.0))
                                .bg(rgb(0x111827))
                                .border_1()
                                .border_color(rgb(0x374151))
                                .text_xs()
                                .text_color(rgb(0xFFFFFF))
                                .child(msg),
                        ),
                )
            })
    }
}
