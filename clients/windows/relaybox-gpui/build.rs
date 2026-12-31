fn main() {
    #[cfg(target_os = "windows")]
    {
        let mut res = winres::WindowsResource::new();
        let ico = "../RelayBoxWin/Assets/relaybox.ico";
        if std::path::Path::new(ico).exists() {
            res.set_icon(ico);
        }
        let _ = res.compile();
    }
}
