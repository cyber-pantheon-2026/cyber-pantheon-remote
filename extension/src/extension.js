'use strict';

const crypto = require('node:crypto');
const os = require('node:os');
const vscode = require('vscode');
const QRCode = require('qrcode');
const { createAntigravityStore } = require('./antigravityStore');
const { createRemoteServer } = require('./remoteServer');

let serverInstance = null;
let isRunning = false;
let currentPort = 48731;
let currentHost = '0.0.0.0';
let currentToken = '';
let sidebarProvider = null;
let outputChannel = null;

function logInfo(msg) {
  if (!outputChannel) {
    outputChannel = vscode.window.createOutputChannel('Cyber Pantheon Remote');
  }
  outputChannel.appendLine(`[${new Date().toISOString()}] ${msg}`);
}

function escapeHtml(str) {
  return String(str || '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

function detectLanIp() {
  const nets = os.networkInterfaces();
  for (const list of Object.values(nets)) {
    for (const iface of list || []) {
      if (iface.family === 'IPv4' && !iface.internal) return iface.address;
    }
  }
  return '127.0.0.1';
}

async function ensureToken() {
  const cfg = vscode.workspace.getConfiguration('cyberPantheonRemote');
  let token = (cfg.get('token') || '').trim();
  if (!token) {
    token = crypto.randomBytes(24).toString('hex');
    await cfg.update('token', token, vscode.ConfigurationTarget.Global);
  }
  currentToken = token;
  return token;
}

async function startServer() {
  if (isRunning && serverInstance) return;
  const cfg = vscode.workspace.getConfiguration('cyberPantheonRemote');
  currentPort = Number(cfg.get('port') || 48731);
  currentHost = String(cfg.get('host') || '0.0.0.0');
  const token = await ensureToken();
  const store = createAntigravityStore({
    getAllowedMediaRoots: () =>
      (vscode.workspace.workspaceFolders || []).map((f) => f.uri.fsPath),
    getLsConfig: () => {
      const liveCfg = vscode.workspace.getConfiguration('cyberPantheonRemote');
      return {
        lsAddress: liveCfg.get('lsAddress') || '',
        csrfToken: liveCfg.get('csrfToken') || '',
        agyPath: liveCfg.get('agyPath') || '',
      };
    },
    log: logInfo,
    onRemoteReply: (payload) => {
      serverInstance?.broadcast({
        type: 'remote_reply',
        ...payload,
        ts: Date.now(),
      });
    },
  });
  serverInstance = createRemoteServer({
    store,
    token,
    host: currentHost,
    port: currentPort,
    onClientsChanged: () => {
      void sidebarProvider?.refresh();
    },
  });
  try {
    await serverInstance.start();
    isRunning = true;
    vscode.window.showInformationMessage(
      `Cyber Pantheon Remote listening on http://${detectLanIp()}:${currentPort}`
    );
  } catch (err) {
    isRunning = false;
    serverInstance = null;
    vscode.window.showErrorMessage(`Cyber Pantheon Remote failed to start: ${err.message}`);
  }
  sidebarProvider?.refresh();
}

async function stopServer() {
  if (!serverInstance) return;
  await serverInstance.stop();
  serverInstance = null;
  isRunning = false;
  sidebarProvider?.refresh();
}

async function regenerateToken() {
  const cfg = vscode.workspace.getConfiguration('cyberPantheonRemote');
  const next = crypto.randomBytes(24).toString('hex');
  await cfg.update('token', next, vscode.ConfigurationTarget.Global);
  currentToken = next;
  if (serverInstance) serverInstance.setToken(next);
  vscode.window.showInformationMessage('Cyber Pantheon Remote: Access token regenerated.');
  sidebarProvider?.refresh();
}

class RemoteSidebarProvider {
  constructor() {
    this._view = null;
  }

  resolveWebviewView(webviewView) {
    this._view = webviewView;
    webviewView.webview.options = { enableScripts: true };
    webviewView.onDidChangeVisibility(() => {
      if (webviewView.visible) {
        void this.refresh();
      }
    });
    webviewView.webview.onDidReceiveMessage(async (msg) => {
      if (msg.cmd === 'start') await startServer();
      if (msg.cmd === 'stop') await stopServer();
      if (msg.cmd === 'regen') await regenerateToken();
      if (msg.cmd === 'kick' && typeof msg.username === 'string') {
        const kicked = serverInstance?.kickClient(msg.username);
        if (kicked) {
          vscode.window.showInformationMessage(
            `Cyber Pantheon Remote: Kicked client "${msg.username}".`
          );
        }
        await this.refresh();
      }
      if (msg.cmd === 'copyToken') {
        await vscode.env.clipboard.writeText(currentToken);
        vscode.window.showInformationMessage('Access token copied to clipboard!');
      }
      if (msg.cmd === 'copyUrl') {
        const cfg = vscode.workspace.getConfiguration('cyberPantheonRemote');
        const pub = (cfg.get('publicUrl') || '').trim();
        const url = pub || `http://${detectLanIp()}:${currentPort}`;
        await vscode.env.clipboard.writeText(url);
        vscode.window.showInformationMessage(`Server URL copied: ${url}`);
      }
    });
    void this.refresh();
  }

  async refresh() {
    if (!this._view) return;
    const cfg = vscode.workspace.getConfiguration('cyberPantheonRemote');
    const pub = (cfg.get('publicUrl') || '').trim();
    const connectUrl = pub || `http://${detectLanIp()}:${currentPort}`;
    const qrPayload = JSON.stringify({
      url: connectUrl,
      port: currentPort,
      token: currentToken,
    });
    let qrSvg = '';
    try {
      qrSvg = await QRCode.toString(qrPayload, {
        type: 'svg',
        margin: 1,
        color: { dark: '#f4ead8', light: '#17111f' },
      });
    } catch {
      qrSvg = '';
    }
    const masked = currentToken ? `${currentToken.slice(0, 6)}••••••${currentToken.slice(-4)}` : '—';
    const clientList = serverInstance ? serverInstance.getClients() : [];

    const clientsHtml =
      clientList.length === 0
        ? '<div class="muted" style="padding:6px 0;">No remote clients connected.</div>'
        : clientList
            .map((c) => {
              const timeStr = c.connectedAt
                ? new Date(c.connectedAt).toLocaleTimeString([], {
                    hour: '2-digit',
                    minute: '2-digit',
                    second: '2-digit',
                  })
                : '';
              const safeUser = escapeHtml(c.username);
              const encodedUser = encodeURIComponent(c.username);
              return `<div class="client-row">
                <div class="client-meta">
                  <div class="client-name">${safeUser}</div>
                  <div class="muted">${escapeHtml(c.ip)} · ${escapeHtml(timeStr)}</div>
                </div>
                <button class="kick-btn" data-user="${encodedUser}" onclick="kickClient(this)">Kick</button>
              </div>`;
            })
            .join('');

    this._view.webview.html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8" />
<style>
  body { font-family: system-ui, sans-serif; background: #140e1d; color: #f4ead8; padding: 14px; font-size: 13px; }
  .card { background: #211829; border: 1px solid #3e2d4d; border-radius: 10px; padding: 12px; margin-bottom: 12px; }
  .badge { display: inline-block; padding: 2px 8px; border-radius: 999px; font-size: 11px; font-weight: 700; }
  .on { background: #34d399; color: #0b261b; }
  .off { background: #ef4444; color: #fff; }
  .mono { font-family: ui-monospace, monospace; font-size: 11.5px; word-break: break-all; color: #7dd3fc; }
  .qr { background: #17111f; padding: 10px; border-radius: 8px; text-align: center; margin: 10px 0; }
  .qr svg { width: 170px; height: 170px; }
  .row { display: flex; gap: 6px; flex-wrap: wrap; margin-top: 8px; }
  button { background: #4a3660; color: #fff; border: 1px solid #7c5ca3; border-radius: 6px; padding: 6px 10px; cursor: pointer; font-size: 12px; }
  button:hover { background: #60467c; }
  .kick-btn { background: #7f1d1d; border-color: #ef4444; padding: 4px 10px; font-size: 11px; font-weight: 600; }
  .kick-btn:hover { background: #b91c1c; }
  .client-row { display: flex; align-items: center; justify-content: space-between; gap: 8px; padding: 8px 0; border-top: 1px solid #332445; }
  .client-row:first-of-type { border-top: none; }
  .client-meta { min-width: 0; }
  .client-name { font-weight: 600; color: #f4ead8; word-break: break-word; }
  .muted { color: #a796b5; font-size: 11px; }
</style>
</head>
<body>
  <div class="card">
    <div style="display:flex;justify-content:space-between;align-items:center;">
      <strong>Cyber Pantheon Remote</strong>
      <span class="badge ${isRunning ? 'on' : 'off'}">${isRunning ? 'RUNNING' : 'STOPPED'}</span>
    </div>
    <p class="muted" style="margin:6px 0 4px;">Endpoint (LAN / DDNS)</p>
    <div class="mono">${escapeHtml(connectUrl)}</div>
    <p class="muted" style="margin:8px 0 4px;">Access Token</p>
    <div class="mono">${escapeHtml(masked)}</div>
    <div class="row">
      <button onclick="send('copyUrl')">Copy URL</button>
      <button onclick="send('copyToken')">Copy Token</button>
      <button onclick="send('regen')">Rotate Token</button>
      <button onclick="send('${isRunning ? 'stop' : 'start'}')">${isRunning ? 'Stop' : 'Start'}</button>
    </div>
  </div>
  <div class="card">
    <div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:4px;">
      <strong>Connected Clients (${clientList.length})</strong>
    </div>
    ${clientsHtml}
  </div>
  <div class="card">
    <strong>Scan with Flutter App</strong>
    <div class="qr">${qrSvg}</div>
    <div class="muted">Set <code>cyberPantheonRemote.publicUrl</code> in Settings to embed your Router DDNS / public IP:port URL in this QR code.</div>
  </div>
  <script>
    const vscode = acquireVsCodeApi();
    const send = (cmd) => vscode.postMessage({ cmd });
    const kickClient = (el) => {
      const username = decodeURIComponent(el.getAttribute('data-user') || '');
      if (username) vscode.postMessage({ cmd: 'kick', username });
    };
  </script>
</body>
</html>`;
  }
}

async function activate(context) {
  sidebarProvider = new RemoteSidebarProvider();
  context.subscriptions.push(
    vscode.window.registerWebviewViewProvider('cyberPantheonRemote.sidebarView', sidebarProvider),
    vscode.commands.registerCommand('cyberPantheonRemote.start', startServer),
    vscode.commands.registerCommand('cyberPantheonRemote.stop', stopServer),
    vscode.commands.registerCommand('cyberPantheonRemote.regenerateToken', regenerateToken),
    vscode.commands.registerCommand('cyberPantheonRemote.copyToken', async () => {
      await ensureToken();
      await vscode.env.clipboard.writeText(currentToken);
      vscode.window.showInformationMessage('Cyber Pantheon Remote token copied!');
    })
  );

  await ensureToken();
  const cfg = vscode.workspace.getConfiguration('cyberPantheonRemote');
  if (cfg.get('autoStart', true)) {
    await startServer();
  }
}

async function deactivate() {
  await stopServer();
}

module.exports = { activate, deactivate };
