#![cfg_attr(target_os = "windows", windows_subsystem = "windows")]

mod api;
mod app_view;
mod clipboard;
mod models;
mod store;

use api::RelayBackend;
use app_view::RelayBoxAppView;
use gpui::{px, size, AppContext, Application, Bounds, WindowBounds, WindowOptions};

fn main() {
    let backend = RelayBackend::new();

    Application::new().run(move |cx| {
        let bounds = Bounds::centered(None, size(px(480.0), px(680.0)), cx);
        cx.open_window(
            WindowOptions {
                window_bounds: Some(WindowBounds::Windowed(bounds)),
                ..Default::default()
            },
            |_, cx| cx.new(|cx| RelayBoxAppView::new(backend, cx)),
        )
        .expect("failed to open RelayBox GPUI window");
        cx.activate(true);
    });
}
