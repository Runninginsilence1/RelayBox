# RelayBox Protocol Specification (v1)

This document defines the unified contract between `relaybox-server` and all native clients (macOS, iOS, Android, Windows, Web).

## 1. Discovery & Multi-Server Auto-Switching

### 1.1 mDNS Service
- **Service Type**: `_relaybox._tcp`
- **Domain**: `local.`
- **TXT Records**:
  - `id=<server_id>` (UUID v4, uniquely identifies a Home/Office instance)
  - `name=<server_name>` (e.g. `Office`, `Home`)
  - `ver=1`

### 1.2 Pairing Payload (QR Code)
The pairing QR code encodes a URI:

```text
relaybox://pair?id=<server_id>&name=<url_encoded_name>&host=<lan_ip>&port=<port>&token=<access_token>
```

### 1.3 Client Auto-Routing Flow
1. On launch or foreground resume, the client concurrently sends `GET /api/ping` (300ms timeout) to all saved servers.
2. In parallel, the client browses `_relaybox._tcp.local.`. If a discovered service's `id` matches a saved server whose IP changed (DHCP), the client updates the saved `host`/`port` and pings it.
3. The first reachable saved server becomes the active workspace.

---

## 2. Authentication

All endpoints under `/api/*` **except** `GET /api/ping` require authentication via either:
- HTTP Header: `Authorization: Bearer <token>`
- Query Parameter: `?token=<token>` (used for WebSocket connections and `<img src>` / file downloads)

---

## 3. Data Model (`Message`)

```json
{
  "id": 42,
  "type": "image",
  "text": "optional caption or plain text",
  "file_name": "screenshot.png",
  "file_size": 245120,
  "mime_type": "image/png",
  "width": 1920,
  "height": 1080,
  "has_thumb": true,
  "device_name": "MacBook Pro",
  "pinned": false,
  "created_at": "2026-12-29T15:50:00Z"
}
```

`type` is one of: `"text"`, `"image"`, `"file"`.

---

## 4. HTTP REST Endpoints

### `GET /api/ping` (Unauthenticated)
Health check & identity probe.
```json
{
  "server_id": "550e8400-e29b-41d4-a716-446655440000",
  "name": "Office",
  "version": "1.0.0"
}
```

### `GET /api/server/info` (Authenticated)
Returns server configuration, LAN addresses, storage usage, and pairing URI.
```json
{
  "server_id": "...",
  "name": "Office",
  "port": 8765,
  "lan_ips": ["192.168.1.50"],
  "pair_uri": "relaybox://pair?...",
  "retention_days": 7,
  "max_storage_mb": 10240,
  "used_storage_bytes": 12345678,
  "message_count": 128
}
```

### `PATCH /api/server/settings` (Authenticated)
Update mutable server settings (`name`, `retention_days`, `max_storage_mb`).

### `GET /api/pair/qr` (Authenticated)
Returns `image/png` QR code encoding `pair_uri`.

### `GET /api/messages` (Authenticated)
Query parameters:
- `before_id` (int64, optional): Load older messages (`id < before_id`), ordered by `id ASC` in response.
- `after_id` (int64, optional): Incremental sync after reconnect (`id > after_id`), ordered by `id ASC`.
- `limit` (int, default `50`, max `200`).

Response:
```json
{
  "messages": [ /* Message[] ordered oldest -> newest */ ],
  "has_more": true
}
```

### `POST /api/messages/text` (Authenticated)
Body:
```json
{
  "text": "hello world",
  "device_name": "iPhone 16 Pro"
}
```
Returns `201 Created` with the created `Message`.

### `POST /api/messages/file` (Authenticated)
`multipart/form-data`:
- `file` (required): Binary file stream
- `text` (optional): Caption
- `device_name` (optional): Sender device label

Returns `201 Created` with the created `Message`.

### `GET /api/files/:id` (Authenticated)
Streams the original file with `Content-Type`, `Content-Disposition` (use `?download=1` for attachment), and full HTTP `Range` support.

### `GET /api/files/:id/thumb` (Authenticated)
Returns the JPEG thumbnail for image messages (`404` if none).

### `PATCH /api/messages/:id/pin` (Authenticated)
Body: `{ "pinned": true }`
Pinned messages are exempt from automatic TTL/storage cleanup.

### `DELETE /api/messages/:id` (Authenticated)
Deletes the message metadata and associated original/thumbnail files from disk.

---

## 5. WebSocket Protocol

Connect to: `ws://<host>:<port>/api/ws?token=<token>&device=<url_encoded_device_name>`

Server pushes JSON envelopes:
```json
{
  "event": "message.created",
  "data": { /* Message */ }
}
```

Supported events:
- `message.created` — `data`: `Message`
- `message.updated` — `data`: `Message` (e.g. pin toggled)
- `message.deleted` — `data`: `{ "id": 42 }`

Clients should send WebSocket ping frames (or reply to server pings) and on reconnect call `GET /api/messages?after_id=<last_seen_id>` to catch any missed events.
