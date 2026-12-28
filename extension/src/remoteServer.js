'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');
const { WebSocketServer } = require('ws');

const MAX_BODY_BYTES = 64 * 1024;
const MAX_UPLOAD_BYTES = 15 * 1024 * 1024; // 15 MB binary limit per upload
const MAX_UPLOAD_JSON_BYTES = 22 * 1024 * 1024; // base64 overhead (~33%) + JSON wrapper
const MAX_MEDIA_SERVE_BYTES = 30 * 1024 * 1024; // 30 MB max single image preview

const MEDIA_MIME_BY_EXT = {
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.gif': 'image/gif',
};

function resolveSafeMediaFile(rawPath, allowedRoots) {
  if (typeof rawPath !== 'string' || !rawPath.trim()) {
    return { ok: false, status: 400, error: 'MISSING_PATH' };
  }
  if (rawPath.includes('\0')) {
    return { ok: false, status: 403, error: 'PATH_NOT_ALLOWED' };
  }

  let candidate = rawPath.trim();
  if (candidate.startsWith('file://')) {
    try {
      candidate = decodeURIComponent(new URL(candidate).pathname);
    } catch {
      return { ok: false, status: 400, error: 'INVALID_PATH' };
    }
  }
  if (!path.isAbsolute(candidate)) {
    return { ok: false, status: 403, error: 'PATH_NOT_ALLOWED' };
  }

  // Check raw path segments for explicit traversal attempts before resolution
  const normalized = path.resolve(candidate);
  const ext = path.extname(normalized).toLowerCase();
  const mimeType = MEDIA_MIME_BY_EXT[ext];
  if (!mimeType) {
    return { ok: false, status: 403, error: 'UNSUPPORTED_MEDIA_TYPE' };
  }

  if (!fs.existsSync(normalized)) {
    return { ok: false, status: 404, error: 'FILE_NOT_FOUND' };
  }

  let realFile;
  let stat;
  try {
    realFile = fs.realpathSync(normalized);
    stat = fs.statSync(realFile);
  } catch {
    return { ok: false, status: 404, error: 'FILE_NOT_FOUND' };
  }

  if (!stat.isFile()) {
    return { ok: false, status: 403, error: 'PATH_NOT_ALLOWED' };
  }

  // Re-verify extension on realpath in case of symlink to non-image file
  const realExt = path.extname(realFile).toLowerCase();
  const realMime = MEDIA_MIME_BY_EXT[realExt];
  if (!realMime) {
    return { ok: false, status: 403, error: 'UNSUPPORTED_MEDIA_TYPE' };
  }

  if (stat.size > MAX_MEDIA_SERVE_BYTES) {
    return { ok: false, status: 413, error: 'FILE_TOO_LARGE' };
  }

  // Enforce strict root whitelist on realpath
  const validRoots = [];
  for (const r of allowedRoots || []) {
    if (typeof r !== 'string' || !r.trim()) continue;
    try {
      validRoots.push(fs.realpathSync(path.resolve(r.trim())));
    } catch {
      validRoots.push(path.resolve(r.trim()));
    }
  }

  const isAllowed = validRoots.some((root) => {
    const prefix = root.endsWith(path.sep) ? root : root + path.sep;
    return realFile === root || realFile.startsWith(prefix);
  });

  if (!isAllowed) {
    return { ok: false, status: 403, error: 'PATH_NOT_ALLOWED' };
  }

  const etag = `"${stat.size.toString(16)}-${Math.round(stat.mtimeMs).toString(16)}"`;
  return { ok: true, realFile, stat, mimeType: realMime, etag };
}

function constantTimeEquals(a, b) {
  const bufA = Buffer.from(String(a || ''), 'utf8');
  const bufB = Buffer.from(String(b || ''), 'utf8');
  if (bufA.length !== bufB.length || bufA.length === 0) return false;
  return crypto.timingSafeEqual(bufA, bufB);
}

function extractToken(req, parsedUrl) {
  const auth = req.headers.authorization || '';
  if (auth.toLowerCase().startsWith('bearer ')) {
    return auth.slice(7).trim();
  }
  const headerTok = req.headers['x-remote-token'];
  if (typeof headerTok === 'string' && headerTok.trim()) {
    return headerTok.trim();
  }
  return parsedUrl.searchParams.get('token') || '';
}

function extractUsername(req, parsedUrl) {
  const headerUser = req.headers['x-remote-username'];
  const raw =
    typeof headerUser === 'string' && headerUser.trim()
      ? headerUser
      : parsedUrl.searchParams.get('username') || '';
  return String(raw).trim().slice(0, 48);
}

function extractClientId(req, parsedUrl) {
  const headerCid = req.headers['x-remote-client-id'];
  const raw =
    typeof headerCid === 'string' && headerCid.trim()
      ? headerCid
      : parsedUrl.searchParams.get('clientId') || '';
  return String(raw).trim().slice(0, 64);
}

function normalizeClientIp(req) {
  const fwd = req.headers['x-forwarded-for'];
  if (typeof fwd === 'string' && fwd.trim()) {
    return fwd.split(',')[0].trim();
  }
  const addr = req.socket?.remoteAddress || 'unknown';
  return addr.startsWith('::ffff:') ? addr.slice(7) : addr;
}

function sanitizeFilename(rawName) {
  const base = path.basename(String(rawName || 'upload.bin')).replace(/[\x00-\x1f]/g, '');
  const safe = base.replace(/[^a-zA-Z0-9._-]/g, '_').replace(/^\.+/, '');
  return safe || 'upload.bin';
}

function sanitizeConversationId(cid) {
  const safe = String(cid || '').replace(/[^a-zA-Z0-9._-]/g, '');
  if (!safe || safe === '.' || safe === '..') return null;
  return safe;
}

function readJsonBody(req, maxBytes = MAX_BODY_BYTES) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let total = 0;
    let rejected = false;
    req.on('data', (chunk) => {
      if (rejected) return;
      total += chunk.length;
      if (total > maxBytes) {
        rejected = true;
        reject(new Error('PAYLOAD_TOO_LARGE'));
        req.resume();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      if (rejected) return;
      const raw = Buffer.concat(chunks).toString('utf8').trim();
      if (!raw) return resolve({});
      try {
        resolve(JSON.parse(raw));
      } catch {
        reject(new Error('INVALID_JSON'));
      }
    });
    req.on('error', (err) => {
      if (!rejected) reject(err);
    });
  });
}

function sendJson(res, status, data) {
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8' });
  res.end(JSON.stringify(data));
}

function createRemoteServer({
  store,
  token,
  host = '0.0.0.0',
  port = 48731,
  pollMs = 3000,
  heartbeatMs = 20000,
  onClientsChanged = null,
  onRelayUpdated = null,
}) {
  let activeToken = token || crypto.randomBytes(24).toString('hex');
  let pollTimer = null;
  let heartbeatTimer = null;
  // Map<lowercaseUsername, { username, ip, clientId, connectedAt, isAlive, ws }>
  const activeClients = new Map();

  function notifyClientsChanged() {
    if (typeof onClientsChanged === 'function') {
      try {
        onClientsChanged(getClients());
      } catch {
        // Ignore listener errors.
      }
    }
  }

  function getClients() {
    return Array.from(activeClients.values()).map((c) => ({
      username: c.username,
      ip: c.ip,
      connectedAt: c.connectedAt,
    }));
  }

  function kickClient(username) {
    const key = String(username || '').trim().toLowerCase();
    const entry = activeClients.get(key);
    if (!entry) return false;
    // Remove immediately so the username is released right away
    activeClients.delete(key);
    try {
      entry.ws.close(4010, 'KICKED_BY_HOST');
    } catch {
      // Ignore already closed socket
    }
    notifyClientsChanged();
    return true;
  }

  function resolveUploadDir(cid) {
    const safeCid = sanitizeConversationId(cid);
    if (!safeCid) return null;
    const baseBrain = store.brainDir || path.join(os.homedir(), '.gemini', 'antigravity', 'brain');
    return path.join(baseBrain, safeCid, '.user_uploaded');
  }

  const httpServer = http.createServer(async (req, res) => {
    // CORS headers for direct LAN / DDNS mobile & web clients
    res.setHeader('Access-Control-Allow-Origin', req.headers.origin || '*');
    res.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
    res.setHeader(
      'Access-Control-Allow-Headers',
      'Content-Type, Authorization, X-Remote-Token, X-Remote-Username, X-Remote-Check-Unique, X-Remote-Refresh-Quota, If-None-Match'
    );

    if (req.method === 'OPTIONS') {
      res.writeHead(204);
      res.end();
      return;
    }

    const parsedUrl = new URL(req.url || '/', `http://${req.headers.host || '127.0.0.1'}`);
    const pathname = parsedUrl.pathname;

    // Public liveness check (no sensitive data)
    if (req.method === 'GET' && pathname === '/health') {
      sendJson(res, 200, {
        ok: true,
        service: 'cyber-pantheon-remote',
        version: '1.7.0',
        wsClients: activeClients.size,
      });
      return;
    }

    // All /api/* endpoints require valid Bearer token
    const provided = extractToken(req, parsedUrl);
    if (!constantTimeEquals(provided, activeToken)) {
      sendJson(res, 401, { ok: false, error: 'UNAUTHORIZED' });
      return;
    }

    // All /api/* endpoints require a non-empty username
    const username = extractUsername(req, parsedUrl);
    if (!username) {
      sendJson(res, 400, {
        ok: false,
        error: 'USERNAME_REQUIRED',
        message: 'A non-empty X-Remote-Username header or username query parameter is required.',
      });
      return;
    }

    // Pre-connect uniqueness verification (used by ConnectScreen before opening WS)
    const clientId = extractClientId(req, parsedUrl);
    const checkUnique =
      req.headers['x-remote-check-unique'] === '1' ||
      parsedUrl.searchParams.get('checkUnique') === '1';
    if (checkUnique) {
      const existing = activeClients.get(username.toLowerCase());
      const sameDevice = Boolean(clientId && existing?.clientId && existing.clientId === clientId);
      const isStale = existing && existing.ws.readyState !== 1;
      if (existing && !sameDevice && !isStale) {
        sendJson(res, 409, {
          ok: false,
          error: 'USERNAME_IN_USE',
          message: `Username "${username}" is already connected.`,
        });
        return;
      }
    }

    if (req.method === 'GET' && pathname === '/api/clients') {
      sendJson(res, 200, { ok: true, count: activeClients.size, clients: getClients() });
      return;
    }

    if (req.method === 'GET' && pathname === '/api/relay-log') {
      const limit = Math.max(1, Math.min(50, Number(parsedUrl.searchParams.get('limit') || 20)));
      const entries =
        typeof store.getRecentRelayEntries === 'function'
          ? store.getRecentRelayEntries(limit)
          : [];
      sendJson(res, 200, { ok: true, count: entries.length, entries });
      return;
    }

    if (req.method === 'GET' && pathname === '/api/status') {
      const forceQuota =
        req.headers['x-remote-refresh-quota'] === '1' ||
        parsedUrl.searchParams.get('refreshQuota') === '1';
      if (typeof store.refreshQuota === 'function') {
        const shouldAwait = forceQuota || (typeof store.hasFreshQuota === 'function' && !store.hasFreshQuota());
        if (shouldAwait) {
          await Promise.race([
            store.refreshQuota({ force: forceQuota }),
            new Promise((resolve) => setTimeout(resolve, 4500)),
          ]);
        } else {
          void store.refreshQuota({ force: false });
        }
      }
      sendJson(res, 200, {
        ...store.getStatus(),
        connectedClients: activeClients.size,
      });
      return;
    }

    if (req.method === 'GET' && pathname === '/api/media') {
      const requestedPath = parsedUrl.searchParams.get('path') || '';
      const allowedRoots =
        typeof store.getAllowedMediaRoots === 'function'
          ? store.getAllowedMediaRoots()
          : [store.brainDir || path.join(os.homedir(), '.gemini', 'antigravity', 'brain')];
      const check = resolveSafeMediaFile(requestedPath, allowedRoots);
      if (!check.ok) {
        sendJson(res, check.status, { ok: false, error: check.error });
        return;
      }

      const ifNoneMatch = String(req.headers['if-none-match'] || '').trim();
      if (ifNoneMatch && (ifNoneMatch === check.etag || ifNoneMatch === `W/${check.etag}`)) {
        res.writeHead(304, {
          ETag: check.etag,
          'Cache-Control': 'private, max-age=86400',
        });
        res.end();
        return;
      }

      try {
        const buf = fs.readFileSync(check.realFile);
        res.writeHead(200, {
          'Content-Type': check.mimeType,
          'Content-Length': String(buf.length),
          ETag: check.etag,
          'Cache-Control': 'private, max-age=86400',
          'X-Content-Type-Options': 'nosniff',
        });
        res.end(buf);
      } catch {
        sendJson(res, 404, { ok: false, error: 'FILE_NOT_FOUND' });
      }
      return;
    }

    const convMatch = pathname.match(/^\/api\/conversations\/([^/]+)$/);
    if (req.method === 'GET' && convMatch) {
      const cid = decodeURIComponent(convMatch[1]);
      const limit = Math.max(1, Math.min(200, Number(parsedUrl.searchParams.get('limit') || 60)));
      const detail = store.getConversationDetail(cid, limit);
      if (!detail) {
        sendJson(res, 404, { ok: false, error: 'CONVERSATION_NOT_FOUND' });
        return;
      }
      sendJson(res, 200, detail);
      return;
    }

    const uploadMatch = pathname.match(/^\/api\/conversations\/([^/]+)\/upload$/);
    if (req.method === 'POST' && uploadMatch) {
      const cid = decodeURIComponent(uploadMatch[1]);
      const uploadDir = resolveUploadDir(cid);
      if (!uploadDir) {
        sendJson(res, 400, { ok: false, error: 'INVALID_CONVERSATION_ID' });
        return;
      }
      let body;
      try {
        body = await readJsonBody(req, MAX_UPLOAD_JSON_BYTES);
      } catch (err) {
        sendJson(res, err.message === 'PAYLOAD_TOO_LARGE' ? 413 : 400, {
          ok: false,
          error: err.message,
        });
        return;
      }

      const rawFiles = Array.isArray(body.files)
        ? body.files
        : body.filename && body.contentBase64
          ? [{ filename: body.filename, contentBase64: body.contentBase64, mimeType: body.mimeType }]
          : [];

      if (rawFiles.length === 0) {
        sendJson(res, 400, { ok: false, error: 'NO_FILES_PROVIDED' });
        return;
      }

      fs.mkdirSync(uploadDir, { recursive: true });
      const savedFiles = [];
      let totalBinaryBytes = 0;

      for (const item of rawFiles) {
        const safeName = sanitizeFilename(item.filename);
        const rawB64 = String(item.contentBase64 || '').replace(/^data:[^;]+;base64,/, '');
        const buf = Buffer.from(rawB64, 'base64');
        totalBinaryBytes += buf.length;
        if (buf.length === 0) {
          sendJson(res, 400, { ok: false, error: 'EMPTY_FILE' });
          return;
        }
        if (buf.length > MAX_UPLOAD_BYTES || totalBinaryBytes > MAX_UPLOAD_BYTES) {
          sendJson(res, 413, {
            ok: false,
            error: 'FILE_TOO_LARGE',
            message: 'Uploaded file exceeds the 15 MB limit.',
          });
          return;
        }
        const stamped = `${Date.now()}_${crypto.randomBytes(3).toString('hex')}_${safeName}`;
        const destPath = path.resolve(uploadDir, stamped);
        if (!destPath.startsWith(path.resolve(uploadDir) + path.sep)) {
          sendJson(res, 400, { ok: false, error: 'INVALID_FILENAME' });
          return;
        }
        fs.writeFileSync(destPath, buf);
        savedFiles.push({
          filename: safeName,
          storedName: stamped,
          path: destPath,
          size: buf.length,
          mimeType: String(item.mimeType || 'application/octet-stream'),
        });
      }

      const promptText = String(body.prompt || body.message || '').trim();
      let dispatchResult = null;
      if (promptText || body.dispatch === true) {
        const attachLines = savedFiles.map((f) => `[Uploaded file: ${f.path}]`).join('\n');
        const combined = promptText ? `${promptText}\n\n${attachLines}` : attachLines;
        dispatchResult = await store.sendConversationMessage(cid, combined);
        if (dispatchResult.ok) {
          broadcast({
            type: 'command_sent',
            conversationId: cid,
            username,
            text: combined,
            files: savedFiles,
            ts: Date.now(),
          });
          if (typeof onRelayUpdated === 'function') {
            try {
              onRelayUpdated({ conversationId: cid, username });
            } catch {
              // Ignore listener errors
            }
          }
        }
      }

      sendJson(res, 200, {
        ok: true,
        conversationId: cid,
        username,
        files: savedFiles,
        delivered: dispatchResult ? Boolean(dispatchResult.ok) : false,
        dispatch: dispatchResult,
      });
      return;
    }

    const sendMatch = pathname.match(/^\/api\/conversations\/([^/]+)\/send$/);
    if (req.method === 'POST' && sendMatch) {
      const cid = decodeURIComponent(sendMatch[1]);
      let body;
      try {
        body = await readJsonBody(req, MAX_BODY_BYTES);
      } catch (err) {
        sendJson(res, err.message === 'PAYLOAD_TOO_LARGE' ? 413 : 400, {
          ok: false,
          error: err.message,
        });
        return;
      }
      const promptText = String(body.prompt || body.message || body.text || '').trim();
      const attachments = Array.isArray(body.attachments) ? body.attachments : [];
      const attachLines = attachments
        .filter((a) => a && typeof a.path === 'string' && a.path.trim())
        .map((a) => `[Uploaded file: ${a.path.trim()}]`)
        .join('\n');
      const finalPrompt = [promptText, attachLines].filter(Boolean).join('\n\n').trim();

      if (!finalPrompt) {
        sendJson(res, 400, { ok: false, error: 'EMPTY_PROMPT' });
        return;
      }
      const result = await store.sendConversationMessage(cid, finalPrompt);
      if (result.ok) {
        broadcast({
          type: 'command_sent',
          conversationId: cid,
          username,
          text: finalPrompt,
          ts: Date.now(),
        });
        if (typeof onRelayUpdated === 'function') {
          try {
            onRelayUpdated({ conversationId: cid, username });
          } catch {
            // Ignore listener errors
          }
        }
      }
      sendJson(res, result.status || (result.ok ? 200 : 500), result);
      return;
    }

    sendJson(res, 404, { ok: false, error: 'NOT_FOUND' });
  });

  const wss = new WebSocketServer({ noServer: true });

  httpServer.on('upgrade', (req, socket, head) => {
    const parsedUrl = new URL(req.url || '/', `http://${req.headers.host || '127.0.0.1'}`);
    const provided = extractToken(req, parsedUrl);
    if (parsedUrl.pathname !== '/ws' || !constantTimeEquals(provided, activeToken)) {
      socket.write('HTTP/1.1 401 Unauthorized\r\n\r\n');
      socket.destroy();
      return;
    }
    const username = extractUsername(req, parsedUrl);
    const clientId = extractClientId(req, parsedUrl);
    wss.handleUpgrade(req, socket, head, (ws) => {
      wss.emit('connection', ws, req, username, clientId);
    });
  });

  function broadcast(payload) {
    const raw = JSON.stringify(payload);
    for (const entry of activeClients.values()) {
      if (entry.ws.readyState === 1) {
        entry.ws.send(raw);
      }
    }
  }

  wss.on('connection', (ws, req, username, clientId = '') => {
    if (!username) {
      ws.close(4008, 'USERNAME_REQUIRED');
      return;
    }
    const key = username.toLowerCase();
    const existing = activeClients.get(key);
    if (existing) {
      const sameDevice = Boolean(clientId && existing.clientId && existing.clientId === clientId);
      const isStale = existing.ws.readyState !== 1;
      if (sameDevice || isStale) {
        try {
          existing.ws.close(4000, 'SESSION_REPLACED');
        } catch {
          // Ignore already closed socket
        }
        activeClients.delete(key);
      } else {
        ws.close(4009, 'USERNAME_IN_USE');
        return;
      }
    }

    const entry = {
      username,
      ip: normalizeClientIp(req),
      clientId,
      connectedAt: new Date().toISOString(),
      isAlive: true,
      ws,
    };
    activeClients.set(key, entry);
    notifyClientsChanged();

    ws.on('pong', () => {
      entry.isAlive = true;
    });

    ws.on('message', (rawMsg) => {
      entry.isAlive = true;
      try {
        const parsed = JSON.parse(String(rawMsg || ''));
        if (parsed && parsed.type === 'ping' && ws.readyState === 1) {
          ws.send(JSON.stringify({ type: 'pong', ts: Date.now() }));
        }
      } catch {
        // Ignore non-JSON frames
      }
    });

    ws.send(
      JSON.stringify({
        type: 'status',
        data: { ...store.getStatus(), connectedClients: activeClients.size },
      })
    );

    ws.on('close', () => {
      if (activeClients.get(key)?.ws === ws) {
        activeClients.delete(key);
        notifyClientsChanged();
      }
    });
  });

  async function start() {
    await new Promise((resolve, reject) => {
      httpServer.once('error', reject);
      httpServer.listen(port, host, () => {
        httpServer.off('error', reject);
        resolve();
      });
    });
    if (pollMs > 0) {
      pollTimer = setInterval(() => {
        if (activeClients.size > 0) {
          if (typeof store.refreshQuota === 'function') {
            void store.refreshQuota({ force: false });
          }
          broadcast({
            type: 'status',
            data: { ...store.getStatus(), connectedClients: activeClients.size },
          });
        }
      }, pollMs);
      pollTimer.unref?.();
    }
    if (heartbeatMs > 0) {
      heartbeatTimer = setInterval(() => {
        for (const [k, entry] of activeClients.entries()) {
          if (!entry.isAlive || entry.ws.readyState !== 1) {
            try {
              entry.ws.terminate();
            } catch {
              // Ignore
            }
            activeClients.delete(k);
            notifyClientsChanged();
            continue;
          }
          entry.isAlive = false;
          try {
            entry.ws.ping();
          } catch {
            // Ignore
          }
        }
      }, heartbeatMs);
      heartbeatTimer.unref?.();
    }
    const addr = httpServer.address();
    return { host, port: typeof addr === 'object' && addr ? addr.port : port };
  }

  async function stop() {
    if (pollTimer) {
      clearInterval(pollTimer);
      pollTimer = null;
    }
    if (heartbeatTimer) {
      clearInterval(heartbeatTimer);
      heartbeatTimer = null;
    }
    for (const entry of activeClients.values()) {
      try {
        entry.ws.close(1001, 'Server stopping');
      } catch {
        // Ignore
      }
    }
    activeClients.clear();
    notifyClientsChanged();
    await new Promise((resolve) => httpServer.close(() => resolve()));
  }

  function setToken(nextToken) {
    activeToken = nextToken;
    for (const entry of activeClients.values()) {
      try {
        entry.ws.close(4001, 'Token rotated');
      } catch {
        // Ignore
      }
    }
    activeClients.clear();
    notifyClientsChanged();
  }

  function getClientCount() {
    return activeClients.size;
  }

  return {
    httpServer,
    wss,
    start,
    stop,
    setToken,
    getClientCount,
    getClients,
    kickClient,
    broadcast,
    getToken: () => activeToken,
  };
}

module.exports = {
  createRemoteServer,
  sanitizeFilename,
  resolveSafeMediaFile,
};
