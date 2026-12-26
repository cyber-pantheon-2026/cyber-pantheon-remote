# Cyber Pantheon Remote

Remote monitoring and control suite for **Antigravity IDE**, built as two paired products:

1. **`extension/` — Antigravity IDE Extension** *(Pure VS Code / Antigravity IDE Extension — NOT an MCP Plugin)*
   - Embedded lightweight HTTP + WebSocket server (configurable port, default **`48731`**).
   - Auto-generated Bearer Access Token with one-click copy, rotate, start/stop, and a live **Sidebar SVG QR Code**.
   - Reads local Antigravity conversation state & token telemetry (`conversation_summaries.db` + `transcript.jsonl`) using Node 22 built-in `node:sqlite` (with `sqlite3` CLI fallback — zero native C++ addons).
2. **`app/` — Flutter Cross-Platform Mobile App (iOS / Android)**
   - Dark Cyber Pantheon UI with LAN IP or HTTPS Cloudflare Tunnel URL, Port (`48731`), Bearer Token input, and **QR Code Scanner** (`mobile_scanner`).
   - Live WebSocket dashboard for workspace/conversation status, token & cache telemetry, transcript viewer, and remote command dispatch.

---

## Quick Start

### 1. Install the Antigravity IDE Extension (`.vsix`)

Pre-packaged VSIX is included at `extension/cyber-pantheon-remote-1.0.0.vsix`:

```bash
# Install into Antigravity / VS Code
code --install-extension extension/cyber-pantheon-remote-1.0.0.vsix
```

Or build & test from source:

```bash
cd extension
npm install
npm test
npx @vscode/vsce package
```

Open the **Cyber Pantheon Remote** sidebar view in Antigravity IDE to view your server status, port (`48731`), Bearer Token, and scannable QR code.

### 2. HTTP & WebSocket API

| Method | Endpoint | Auth | Description |
| :--- | :--- | :--- | :--- |
| `GET` | `/health` | None | Liveness check (`{ "ok": true }`) |
| `GET` | `/api/status` | `Bearer <token>` | Live workspaces, conversations, and token/quota telemetry |
| `GET` | `/api/conversations/:id` | `Bearer <token>` | Recent transcript messages (`?limit=25`) |
| `POST` | `/api/conversations/:id/send` | `Bearer <token>` | Dispatch a remote prompt (`{ "prompt": "..." }`) |
| `WS` | `/ws?token=<token>` | Query token | Real-time status broadcasts |

### 3. External Mobile Access via Cloudflare Tunnel (Port `48731`)

To monitor and control Antigravity from your phone outside your home Wi-Fi without opening router ports:

1. **Install `cloudflared`** on the host running Antigravity IDE:
   ```bash
   # Debian / Ubuntu
   curl -L https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64.deb -o /tmp/cloudflared.deb
   sudo dpkg -i /tmp/cloudflared.deb
   ```
2. **Option A — Instant Quick Tunnel (no domain required)**:
   ```bash
   cloudflared tunnel --url http://127.0.0.1:48731
   ```
   Copy the generated `https://<random>.trycloudflare.com` URL into the Flutter app's **Server URL** field (HTTPS tunnels automatically omit `:48731`) and paste your Bearer Token.
3. **Option B — Named Tunnel (persistent custom domain)**:
   ```bash
   cloudflared tunnel login
   cloudflared tunnel create cyber-pantheon-remote
   cloudflared tunnel route dns cyber-pantheon-remote remote.yourdomain.com
   cloudflared tunnel run --url http://127.0.0.1:48731 cyber-pantheon-remote
   ```
   Keep the Antigravity extension bound to `127.0.0.1:48731` so all external traffic is TLS-terminated by Cloudflare and gated by your Bearer Token.

### 4. Flutter App Development & CI

```bash
cd app
flutter pub get
flutter analyze
flutter test
flutter run
```

GitHub Actions (`.github/workflows/flutter-build.yml`) automatically runs `extension` tests, `flutter analyze`, `flutter test`, Android debug APK builds, and iOS `--no-codesign` builds on every push to `main`.
