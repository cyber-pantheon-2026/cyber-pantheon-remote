# Cyber Pantheon Remote

Direct-connection remote monitoring and control suite for **Antigravity IDE**, built as two paired products — **zero relay servers, zero cloud intermediaries**:

1. **`extension/` — Antigravity IDE Extension** *(Pure VS Code / Antigravity IDE Extension — NOT an MCP Plugin)*
   - Embedded lightweight HTTP + WebSocket server on a customizable non-standard port (default **`48731`**).
   - Auto-generated Bearer Access Token with one-click copy, rotate, start/stop, and a live **Sidebar SVG QR Code**.
   - Reads local Antigravity conversation state & token telemetry (`conversation_summaries.db` + `transcript.jsonl`) using Node 22 built-in `node:sqlite` (with `sqlite3` CLI fallback — zero native C++ addons).
2. **`app/` — Flutter Cross-Platform Mobile App (iOS / Android)**
   - Dark Cyber Pantheon UI with LAN IP or DDNS / Public IP, custom Port (`48731`), Bearer Token input, and **QR Code Scanner** (`mobile_scanner`).
   - Live WebSocket dashboard for workspace/conversation status, token & cache telemetry, transcript viewer, and remote command dispatch.

---

## Downloads

Download the latest prebuilt **Android APK** (`cyber-pantheon-remote-android.apk`) and **Antigravity IDE Extension** (`cyber-pantheon-remote-*.vsix`) directly from **[GitHub Releases](https://github.com/cyber-pantheon-2026/cyber-pantheon-remote/releases/latest)**.

---

## Quick Start

### 1. Install the Antigravity IDE Extension (`.vsix`)

Pre-packaged VSIX is included at `extension/cyber-pantheon-remote-1.0.0.vsix` (and attached to GitHub Releases):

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

Open the **Cyber Pantheon Remote** sidebar view in Antigravity IDE to view your server status, custom port (default `48731`), Bearer Token, and scannable QR code.

### 2. HTTP & WebSocket API

| Method | Endpoint | Auth | Description |
| :--- | :--- | :--- | :--- |
| `GET` | `/health` | None | Liveness check (`{ "ok": true }`) |
| `GET` | `/api/status` | `Bearer <token>` | Live workspaces, conversations, and token/quota telemetry |
| `GET` | `/api/conversations/:id` | `Bearer <token>` | Recent transcript messages (`?limit=25`) |
| `POST` | `/api/conversations/:id/send` | `Bearer <token>` | Dispatch a remote prompt (`{ "prompt": "..." }`) |
| `WS` | `/ws?token=<token>` | Query token | Real-time status broadcasts |

### 3. Direct Connection Setup (LAN IP / Router Port Forwarding & Firewall)

Cyber Pantheon Remote connects **directly** from your phone to your PC without relying on any third-party relay server:

1. **Same Wi-Fi (LAN Direct)**:
   - Keep `cyberPantheonRemote.bindHost` set to `0.0.0.0` and choose your preferred port (default **`48731`**).
   - Allow TCP port `48731` through your host OS firewall (e.g., `sudo ufw allow 48731/tcp` on Linux, or Windows Defender Firewall inbound rule).
   - Scan the sidebar QR code from the Flutter app (or enter `http://<your-PC-LAN-IP>` + Port `48731` + Bearer Token).
2. **External Mobile Network (Router Port Forwarding + DDNS)**:
   - Assign your PC a static LAN IP (DHCP Reservation) in your home router settings.
   - Add a **Port Forwarding (Virtual Server)** rule on your home router forwarding an external TCP port of your choice (e.g., `48731` or any custom high port) → `<your-PC-LAN-IP>:48731`.
   - *(Optional)* Enable your router's built-in **DDNS** (e.g., `yourname.asuscomm.com`, DuckDNS, or No-IP) so you don't have to memorize your home public IP.
   - Set `cyberPantheonRemote.publicUrl` in Antigravity Extension Settings to `http://your-ddns-or-public-ip:48731` so the sidebar QR code automatically encodes your external direct-connect endpoint.
   - **Security Tips**: Always use a non-standard high port, keep the auto-generated Bearer Token private (rotate anytime from the sidebar), and restrict router firewall rules if your ISP/router supports source filtering.

### 4. Flutter App Development & CI

```bash
cd app
flutter pub get
flutter analyze
flutter test
flutter run
```

GitHub Actions (`.github/workflows/flutter-build.yml`) automatically runs `extension` tests, `flutter analyze`, `flutter test`, Android APK builds, iOS `--no-codesign` builds, and publishes **GitHub Releases** with the APK and `.vsix` attached on version tags (`v*`).
