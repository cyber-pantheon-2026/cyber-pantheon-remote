'use strict';

const crypto = require('node:crypto');
const http = require('node:http');
const { WebSocketServer } = require('ws');

const MAX_BODY_BYTES = 32 * 1024;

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

function readJsonBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let total = 0;
    req.on('data', (chunk) => {
      total += chunk.length;
      if (total > MAX_BODY_BYTES) {
        reject(new Error('PAYLOAD_TOO_LARGE'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      const raw = Buffer.concat(chunks).toString('utf8').trim();
      if (!raw) return resolve({});
      try {
        resolve(JSON.parse(raw));
      } catch {
        reject(new Error('INVALID_JSON'));
      }
    });
    req.on('error', reject);
  });
}

function sendJson(res, status, data) {
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8' });
  res.end(JSON.stringify(data));
}

function createRemoteServer({ store, token, host = '0.0.0.0', port = 48731, pollMs = 3000 }) {
  let activeToken = token || crypto.randomBytes(24).toString('hex');
  let pollTimer = null;

  const httpServer = http.createServer(async (req, res) => {
    // CORS headers for Flutter Web / Cloudflare Tunnel clients
    res.setHeader('Access-Control-Allow-Origin', req.headers.origin || '*');
    res.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
    res.setHeader('Access-Control-Allow-Headers', 'Content-Type, Authorization, X-Remote-Token');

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
        version: '1.0.0',
        wsClients: wss.clients.size,
      });
      return;
    }

    // All /api/* endpoints require valid Bearer token
    const provided = extractToken(req, parsedUrl);
    if (!constantTimeEquals(provided, activeToken)) {
      sendJson(res, 401, { ok: false, error: 'UNAUTHORIZED' });
      return;
    }

    if (req.method === 'GET' && pathname === '/api/status') {
      sendJson(res, 200, store.getStatus());
      return;
    }

    const convMatch = pathname.match(/^\/api\/conversations\/([^/]+)$/);
    if (req.method === 'GET' && convMatch) {
      const cid = decodeURIComponent(convMatch[1]);
      const limit = Math.max(1, Math.min(100, Number(parsedUrl.searchParams.get('limit') || 20)));
      const detail = store.getConversationDetail(cid, limit);
      if (!detail) {
        sendJson(res, 404, { ok: false, error: 'CONVERSATION_NOT_FOUND' });
        return;
      }
      sendJson(res, 200, detail);
      return;
    }

    const sendMatch = pathname.match(/^\/api\/conversations\/([^/]+)\/send$/);
    if (req.method === 'POST' && sendMatch) {
      const cid = decodeURIComponent(sendMatch[1]);
      let body;
      try {
        body = await readJsonBody(req);
      } catch (err) {
        sendJson(res, err.message === 'PAYLOAD_TOO_LARGE' ? 413 : 400, {
          ok: false,
          error: err.message,
        });
        return;
      }
      const promptText = String(body.prompt || body.message || body.text || '').trim();
      if (!promptText) {
        sendJson(res, 400, { ok: false, error: 'EMPTY_PROMPT' });
        return;
      }
      const result = await store.sendConversationMessage(cid, promptText);
      if (result.ok) {
        broadcast({ type: 'command_sent', conversationId: cid, text: promptText, ts: Date.now() });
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
    wss.handleUpgrade(req, socket, head, (ws) => {
      wss.emit('connection', ws, req);
    });
  });

  function broadcast(payload) {
    const raw = JSON.stringify(payload);
    for (const client of wss.clients) {
      if (client.readyState === 1) {
        client.send(raw);
      }
    }
  }

  wss.on('connection', (ws) => {
    ws.send(JSON.stringify({ type: 'status', data: store.getStatus() }));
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
        if (wss.clients.size > 0) {
          broadcast({ type: 'status', data: store.getStatus() });
        }
      }, pollMs);
      pollTimer.unref?.();
    }
    const addr = httpServer.address();
    return { host, port: typeof addr === 'object' && addr ? addr.port : port };
  }

  async function stop() {
    if (pollTimer) {
      clearInterval(pollTimer);
      pollTimer = null;
    }
    for (const client of wss.clients) {
      client.close(1001, 'Server stopping');
    }
    await new Promise((resolve) => httpServer.close(() => resolve()));
  }

  function setToken(nextToken) {
    activeToken = nextToken;
    for (const client of wss.clients) {
      client.close(4001, 'Token rotated');
    }
  }

  function getClientCount() {
    return wss.clients.size;
  }

  return {
    httpServer,
    wss,
    start,
    stop,
    setToken,
    getClientCount,
    getToken: () => activeToken,
  };
}

module.exports = {
  createRemoteServer,
};
