# RelayBox

A self-hosted LAN asynchronous relay suite combining **Telegram Saved Messages** ergonomics with **LocalSend** LAN speed — built with **native clients for every platform**.

## Highlights

- **Asynchronous Relay**: Send text, screenshots, photos, videos, or multi-GB files and walk away — no need for the receiving device to stay awake or in the foreground.
- **Multi-Environment Auto-Switch (Home / Office)**: Save multiple LAN servers; clients probe saved servers concurrently and use mDNS/Bonjour (`_relaybox._tcp`) to auto-recover if DHCP changes the server IP.
- **Client-to-Client QR Sharing**: Any paired client (iOS, macOS, Android, Windows, CLI) can display a `relaybox://pair?...` QR code or pairing URI to pair another device without returning to the server.
- **Resumable Downloads (HTTP `Range`)**: Telegram-style inline progress bars on message cards, persistent download history, pause/resume, and `.part` partial-file recovery across all platforms.
- **External Drive Protection**: Configurable disk I/O rate limit (`max_io_mbps`, default `100 MB/s`) on both server and CLI to prevent external SSDs/enclosures from overheating or dropping off during loopback/burst transfers.
- **Zero Cloud & Lossless Originals**: Fast 640px thumbnails in the chat feed; copying or downloading always yields the original uncompressed file.

## Repository Layout

```text
RelayBox/
├── docs/
│   └── PROTOCOL.md              # Unified HTTP / WebSocket / mDNS / Pairing QR spec
├── server/                      # Pure-Go server + cross-platform shell CLI (no CGO)
│   ├── cmd/relaybox-server/     # Single-binary server (SQLite + embedded Web UI + mDNS)
│   └── cmd/relaybox/            # Shell CLI (send, stdin pipe, ls, get, watch, share)
└── clients/
    ├── apple/                   # Shared RelayBoxKit + macOS MenuBar app + iOS app + Share Extension
    ├── android/                 # Kotlin + Jetpack Compose + NSD mDNS + QR + System Share Sheet
    └── windows/                 # C# WPF system tray app + global hotkey + drag-drop
```

## Quick Start

### 1. Server (macOS / Windows / Linux)

```bash
cd server
go run ./cmd/relaybox-server --name "Office" --port 9527
```

- Open `http://localhost:9527` for the embedded Web UI & pairing QR code.
- Default data directory: `~/.relaybox/` (`%USERPROFILE%\.relaybox\` on Windows). Use `--data <path>` to customize.
- Default disk I/O limit: `100 MB/s` (`--max-io-mbps 0` for unlimited).

### 2. Shell CLI (Linux / macOS / Windows)

```bash
# Pair with a server
relaybox pair "relaybox://pair?..."

# Send text, pipe stdin, or stream-upload files
relaybox send "hello"
tail -n 50 app.log | relaybox send
relaybox send ./archive.tar.gz ./screenshot.png

# List, download (with resume), or live-watch
relaybox ls
relaybox get
relaybox watch --download ./inbox
relaybox share
```

### 3. Build All Binaries (from macOS)

```bash
# Go Server & CLI
cd server
go build -o ../dist/relaybox-server-darwin-arm64 ./cmd/relaybox-server
GOOS=windows GOARCH=amd64 go build -o ../dist/relaybox-server-windows-amd64.exe ./cmd/relaybox-server
go build -o ../dist/relaybox-cli-darwin-arm64 ./cmd/relaybox
GOOS=linux GOARCH=amd64 go build -o ../dist/relaybox-cli-linux-amd64 ./cmd/relaybox
GOOS=linux GOARCH=arm64 go build -o ../dist/relaybox-cli-linux-arm64 ./cmd/relaybox
GOOS=windows GOARCH=amd64 go build -o ../dist/relaybox-cli-windows-amd64.exe ./cmd/relaybox

# Apple (macOS + iOS + Share Extension)
cd ../clients/apple && xcodegen generate && open RelayBox.xcodeproj

# Android
cd ../android && ./gradlew assembleDebug

# Windows (self-contained single-file exe)
cd ../windows/RelayBoxWin
dotnet publish -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true
```
