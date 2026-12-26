# Google Play Console 上架填表全攻略（Cyber Pantheon Remote）

> **套件識別碼 (`applicationId`)**：`io.github.cyberpantheon2026.remote`  
> **版本號**：`1.1.0` (`versionCode: 2`)  
> **正式隱私權政策網址**：`https://cyber-pantheon-2026.github.io/homepage/privacy/remote`  
> **官方開源倉庫**：`https://github.com/cyber-pantheon-2026/cyber-pantheon-remote`

---

## 0. 上傳前準備：產生正式簽章 Keystore（只需做一次）

Play Console 第一次上傳 `.aab` 時必須使用正式 Release Upload Key（不可用 debug key）：

```bash
cd /media/zhuelly/Project/Developer/VideoIdea/cyber_patheon_remote
./scripts/generate_play_keystore.sh
```

腳本會在 `.secrets/`（已 `.gitignore` 保護，絕不進 Git）產生 `upload-keystore.jks`，並印出 4 行 `gh secret set` 指令：
- `ANDROID_KEYSTORE_BASE64`
- `ANDROID_KEYSTORE_PASSWORD`
- `ANDROID_KEY_ALIAS`
- `ANDROID_KEY_PASSWORD`

將這 4 個 Secrets 設進 GitHub Repo 後，推送任何 commit 或 tag（例如 `v1.1.1`），GitHub Actions 會自動產出已正式簽章的 **`cyber-pantheon-remote-android.aab`**！

---

## 1. 商店商品詳情（Store Listing）— 直接複製貼上

### English (en-US) — Default Language

* **App name** *(≤ 30 chars)*:
  ```text
  Cyber Pantheon Remote
  ```
* **Short description** *(76 chars, ≤ 80 chars)*:
  ```text
  Direct LAN/DDNS remote monitor & controller for your local Antigravity IDE.
  ```
* **Full description** *(≤ 4,000 chars)*:
  ```text
  Cyber Pantheon Remote is a lightweight, direct-connection companion app for developers running Google Antigravity IDE on their own workstation.

  Zero cloud relays. Zero third-party servers. Your phone connects directly to the Cyber Pantheon Remote IDE extension on your PC over your home Wi-Fi (LAN) or your own router Port Forwarding / DDNS setup.

  KEY FEATURES
  • Instant QR Code Pairing — Scan the SVG QR code in the Antigravity IDE sidebar to fill in your host URL, custom port (default 48731), and Bearer access token.
  • Live Workspace & Conversation Dashboard — Mirrors the desktop Antigravity sidebar with top Pinned conversations and collapsible Projects folders, real-time WebSocket status indicators, and token/cache telemetry.
  • Rich Markdown Transcripts — Read formatted responses with headings, lists, inline code, fenced code blocks, and clickable conversation:// links, with automatic scroll to the latest message.
  • Remote Prompts, Images & Files — Send instructions from your phone and upload screenshots or files (up to 15 MB) straight into your local conversation workspace.
  • Host-Side Security Controls — Mandatory unique Username per client, case-insensitive duplicate rejection, and one-click Kick from the IDE sidebar.

  REQUIREMENTS
  • Antigravity IDE (or VS Code-compatible host) with the open-source "Cyber Pantheon Remote" extension installed.
  • Local network (LAN) connectivity or a user-configured router Port Forwarding / firewall rule.
  ```

### 繁體中文 (zh-TW)

* **應用程式名稱** *(≤ 30 字)*:
  ```text
  Cyber Pantheon Remote
  ```
* **簡短說明** *(36 字, ≤ 80 字)*:
  ```text
  免中繼伺服器！透過區網或自家路由器直連監控與遠端操控電腦端 Antigravity IDE。
  ```
* **完整說明** *(≤ 4,000 字)*:
  ```text
  Cyber Pantheon Remote 是專為 Google Antigravity IDE 開發者打造的輕量級遠端監控與操控 App。

  完全不經過第三方中繼伺服器或雲端代管，手機直接透過家用 Wi-Fi（區網 IP）或您自行設定的家用路由器 Port Forwarding / DDNS，直連家中電腦的 Antigravity IDE 擴充套件。

  核心功能
  • 側邊欄 QR Code 一秒配對 — 掃描電腦端 IDE 側邊欄即時產生的 QR Code，自動帶入主機網址、自訂冷門 Port（預設 48731）與 Bearer Token。
  • 比照電腦端側邊欄介面 — 頂部獨立顯示 Pinned 置頂對話，下方依 Projects 專案資料夾收合分組，即時 WebSocket 同步執行狀態（LIVE）與 Token 用量。
  • 完整 Markdown 對話渲染與自動捲底 — 美化深色樣式支援程式碼區塊、清單、超連結與 conversation:// 對話跳轉，開啟即自動捲動至最新訊息。
  • 手機上傳圖片與檔案 — 隨時從手機傳送文字指令、截圖或檔案（上限 15 MB）至本機對話工作區，讓 AI 代理人直接讀取處理。
  • 電腦端主動控管安全 — 強制要求唯一 Username 識別防重複登入，並可在電腦 IDE 側邊欄即時查看連線清單與一鍵踢除（Kick）。

  使用需求
  • 電腦端需安裝開源擴充套件「Cyber Pantheon Remote」（支援 Antigravity IDE / VS Code）。
  • 手機與電腦需位於同區網，或由使用者自行於家用路由器設定通訊埠轉發（Port Forwarding）與防火牆規則。
  ```

### 商店分類與聯絡資訊
* **App or game**: `App`
* **Free or paid**: `Free`
* **Category**: `Tools`（工具）或 `Productivity`（生產力）
* **Tags**: `Developer tools`, `Remote access`, `Productivity`
* **Privacy Policy URL**: `https://cyber-pantheon-2026.github.io/homepage/privacy/remote`
* **Website**: `https://cyber-pantheon-2026.github.io/homepage/`
* **Support Email**: *(填寫你的 Google Play 開發者聯絡信箱)*

---

## 2. 圖形素材清單（Graphic Assets）

| Play Console 欄位 | 規格 | 專案檔案位置 |
| :--- | :--- | :--- |
| **App icon** | `512 × 512 px` PNG (32-bit, ≤ 1 MB) | `store/google_play/app_icon_512.png` |
| **Feature graphic** | `1024 × 500 px` PNG/JPEG (≤ 15 MB) | `store/google_play/feature_graphic_1024x500.png` |
| **Phone screenshots** | 至少 2 張（建議 4 張，9:16 或 16:9，邊長 320–3840 px） | `store/google_play/screenshot_01..04.png` |

---

## 3. App Content（應用程式內容）逐題填表對照

### A. Privacy Policy（隱私權政策）
* 貼上：`https://cyber-pantheon-2026.github.io/homepage/privacy/remote`

### B. Ads（廣告）
* **Does your app contain ads?** → 選 **`No, my app does not contain ads`**。

### C. App Access（應用程式存取權）
* **All functionality in my app is available without any access restrictions** → 選 **`All or some functionality is restricted`** → 點擊 **Add instructions**：
  * **Name**: `Self-Hosted Local IDE Utility (No Cloud Account Required)`
  * **Username / Password**: 填 `N/A`（勾選 *No other information is required*）
  * **Instructions for reviewers**:
    ```text
    Cyber Pantheon Remote is a self-hosted developer utility that connects directly to the user's own local Antigravity IDE extension over LAN or user-configured port forwarding. No cloud account or sign-up exists. To test the UI, reviewers can inspect the Connect screen and QR scanner directly, or install the open-source companion extension from https://github.com/cyber-pantheon-2026/cyber-pantheon-remote/releases/latest on a local machine.
    ```

### D. Content Rating（內容分級 — IARC）
* Category: **`Utility, Productivity, Communication, or Other`**
* 所有暴力、色情、賭博、語言、受管制物品題目全部選 **`No`**
* Does the app allow users to interact / exchange content? → 選 **`No`**（僅連線至使用者自己的本機 IDE，非公開社群聊天平台）
* 預期評級：**`Everyone` / `PEGI 3` / `普遍級 0+`**。

### E. Target Audience（目標對象）
* Target age group: 勾選 **`18 and over`**（開發者工具，避免觸發兒童家庭政策額外審查）。
* Appeal to children: 選 **`No`**。

### F. News / COVID-19 / Government / Financial / Health
* 全部選 **`No`**（非新聞、非政府、非金融、非醫療 App）。

### G. Data Safety（資料安全性 — 逐題勾選）
| Play Console 問題 | 勾選答案 | 說明 |
| :--- | :--- | :--- |
| Does your app collect or share any of the required user data types? | **No** | 本 App 不連線至開發者伺服器，不收集、不儲存、不分享任何使用者資料至第三方；所有通訊僅在使用者手機與使用者自有電腦之間直連。 |
| Is all of the user data collected by your app encrypted in transit? | *(若選 No 則自動略過)* | 若使用 HTTPS 反向代理則為 TLS 加密；區網直連為本地內網。 |
| App permissions explanation (Camera / Photos) | 僅在前景使用 | 相機僅用於掃描 IDE 側邊欄 QR Code；相簿/檔案僅在使用者主動點擊上傳按鈕時讀取並傳送至使用者自己的本機電腦。 |

---

## 4. 個人開發者「12 人 × 14 天封閉測試（Closed Testing）」操作步驟

Google Play 個人開發者帳號首次上架正式版前，需完成 **Closed Testing（至少 12 位測試人員連續參與 14 天）**：

1. **建立 Closed Testing 軌道**：
   * 進入 Play Console → **Testing → Closed testing → Manage track → Create new release**。
   * 第一次建立時，點擊 **Choose signing key → Use Google-generated key (Play App Signing)**（推薦！由 Google 代管正式上架金鑰，我們的 `upload-keystore.jks` 作為上傳金鑰）。
   * 上傳 GitHub Release 下載的已簽章 **`cyber-pantheon-remote-android.aab`**。
   * 填寫 Release Notes（例如：`v1.1.0 Initial closed testing build with Markdown rendering, file upload, and desktop sidebar grouping.`）→ **Next → Save → Send for review**。
2. **加入 12 位測試人員（Testers）**：
   * 在 Closed testing 頁籤 → **Testers** → 建立 Email 清單（至少填入 **14–16 個**真實 Google 帳號信箱以防有人漏點，親友、自己備用機或開發者測試互助社群皆可）→ **Save**。
   * 複製 **Join on Android / Join on the web** 測試連結發給測試人員。
3. **完成 14 天連續測試**：
   * 請至少 **12 位**測試人員點擊連結接受邀請、從 Play 商店安裝 App，並在 14 天內偶爾開啟幾次（切勿中途退出測試計畫或解除安裝）。
   * 14 天期滿且 Play Console 儀表板顯示 **`12 testers opted-in for 14 days continuously`** 綠勾後，點擊 **Apply for production access**。
4. **申請正式上架（Production Access）問答參考**：
   * *How did you recruit testers?* → `Recruited fellow developers and community members who use Antigravity IDE / VS Code daily.`
   * *What feedback did you receive and what changes did you make?* → `Added rich Markdown rendering, auto-scroll to latest message, 15 MB image/file upload, unique username collision protection, host kick controls, and Pinned/Projects sidebar grouping.`
   * 審核通過（通常 1–3 天）後即可一鍵將 `v1.1.0` 推向 **Production（正式版）**！
