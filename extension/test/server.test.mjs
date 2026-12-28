import { describe, it, before, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import WebSocket from 'ws';
import storeMod from '../src/antigravityStore.js';
import serverMod from '../src/remoteServer.js';

const {
  createAntigravityStore,
  parseAgyUsagePayload,
  extractImageRefsFromText,
  extractMetadataTimestamp,
  cleanUserMessageText,
} = storeMod;
const { createRemoteServer } = serverMod;

describe('Cyber Pantheon Remote Extension Server v1.7.0', () => {
  let tmpDir;
  let workspaceDir;
  let outsideDir;
  let sampleBrainPng;
  let sampleWsWebp;
  let outsidePng;
  let sampleTxt;
  let srv;
  let baseUrl;
  let wsUrl;
  const TOKEN = 'test-secret-token-48731';
  const sentCalls = [];
  let clientChangeEvents = 0;
  let quotaFetchCount = 0;

  before(async () => {
    tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'cp-remote-test-'));
    const dbPath = path.join(tmpDir, 'conversation_summaries.db');
    const brainDir = path.join(tmpDir, 'brain');
    workspaceDir = path.join(tmpDir, 'workspace_proj');
    outsideDir = path.join(tmpDir, 'outside_secret');
    fs.mkdirSync(workspaceDir, { recursive: true });
    fs.mkdirSync(outsideDir, { recursive: true });

    // Minimal valid 1x1 PNG bytes
    const pngBytes = Buffer.from(
      '89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4890000000a49444154789c63000100000500010d0a2db40000000049454e44ae426082',
      'hex'
    );
    const uploadDir = path.join(brainDir, 'conv-001', '.user_uploaded');
    fs.mkdirSync(uploadDir, { recursive: true });
    sampleBrainPng = path.join(uploadDir, 'hero_preview.png');
    fs.writeFileSync(sampleBrainPng, pngBytes);

    sampleWsWebp = path.join(workspaceDir, 'render_frame.webp');
    fs.writeFileSync(sampleWsWebp, Buffer.from('RIFF\x10\x00\x00\x00WEBPVP8 '));

    outsidePng = path.join(outsideDir, 'secret.png');
    fs.writeFileSync(outsidePng, pngBytes);

    sampleTxt = path.join(workspaceDir, 'secrets.txt');
    fs.writeFileSync(sampleTxt, 'top-secret-text');

    const db = new DatabaseSync(dbPath);
    db.exec(`
      CREATE TABLE conversation_summaries (
        conversation_id TEXT PRIMARY KEY,
        title TEXT,
        preview TEXT,
        last_modified_time TEXT,
        status TEXT,
        project_id TEXT,
        agent_name TEXT,
        parent_conversation_id TEXT,
        step_count INTEGER,
        workspace_uris TEXT,
        killed INTEGER DEFAULT 0
      );
    `);
    db.prepare(
      `INSERT INTO conversation_summaries VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0)`
    ).run(
      'conv-001',
      'Tech Support',
      'Building remote control app',
      new Date().toISOString(),
      'CASCADE_RUN_STATUS_RUNNING',
      'proj-1',
      'Tech Support',
      '',
      42,
      '["file:///media/zhuelly/Project/Developer/VideoIdea"]'
    );
    db.close();

    const logDir = path.join(brainDir, 'conv-001', '.system_generated', 'logs');
    fs.mkdirSync(logDir, { recursive: true });
    fs.writeFileSync(
      path.join(logDir, 'transcript.jsonl'),
      [
        JSON.stringify({ role: 'user', text: 'Build cyber-pantheon-remote', input_tokens: 1200, output_tokens: 300, cache_read_tokens: 5000, model: 'gemini-4-neon-high' }),
        JSON.stringify({
          role: 'assistant',
          text: `On it! Preview [hero_preview.png](file://${sampleBrainPng}) and ![render](${sampleWsWebp})`,
        }),
      ].join('\n') + '\n'
    );

    const store = createAntigravityStore({
      dbPath,
      brainDir,
      allowedMediaRoots: [workspaceDir],
      autoWarmQuota: false,
      fetchQuota: async () => {
        quotaFetchCount++;
        return {
          status: 'SUCCESS',
          command: {
            name: 'usage',
            data: {
              groups: [
                {
                  name: 'Gemini Models',
                  buckets: [
                    {
                      id: 'gemini-5h',
                      window: '5h',
                      remaining_fraction: quotaFetchCount > 1 ? 0.91 : 0.93,
                      reset_time: '2026-12-26T13:26:00Z',
                    },
                    {
                      id: 'gemini-weekly',
                      window: 'weekly',
                      remaining_fraction: 0.84,
                      reset_time: '2027-01-01T11:57:36Z',
                    },
                  ],
                },
                {
                  name: 'Claude and GPT models',
                  buckets: [
                    { id: '3p-5h', window: '5h', remaining_fraction: 1 },
                    { id: '3p-weekly', window: 'weekly', remaining_fraction: 1 },
                  ],
                },
              ],
            },
          },
        };
      },
      onSend: async (cid, text) => {
        sentCalls.push({ cid, text });
        return { ok: true, status: 200, conversationId: cid, delivered: true };
      },
    });

    srv = createRemoteServer({
      store,
      token: TOKEN,
      host: '127.0.0.1',
      port: 0,
      pollMs: 0,
      onClientsChanged: () => {
        clientChangeEvents++;
      },
    });
    const bound = await srv.start();
    baseUrl = `http://127.0.0.1:${bound.port}`;
    wsUrl = `ws://127.0.0.1:${bound.port}/ws`;
  });

  after(async () => {
    await srv.stop();
    fs.rmSync(tmpDir, { recursive: true, force: true });
  });

  it('GET /health succeeds without authentication and reports v1.7.0', async () => {
    const r = await fetch(`${baseUrl}/health`);
    assert.equal(r.status, 200);
    const j = await r.json();
    assert.equal(j.ok, true);
    assert.equal(j.version, '1.7.0');
  });

  it('rejects missing token (401) and missing username (400 USERNAME_REQUIRED)', async () => {
    const r401 = await fetch(`${baseUrl}/api/status`);
    assert.equal(r401.status, 401);

    const r400 = await fetch(`${baseUrl}/api/status`, {
      headers: { Authorization: `Bearer ${TOKEN}` },
    });
    assert.equal(r400.status, 400);
    const j400 = await r400.json();
    assert.equal(j400.error, 'USERNAME_REQUIRED');

    // WS without username closes with 4008
    const wsNoUser = new WebSocket(`${wsUrl}?token=${TOKEN}`);
    const closeEvt = await new Promise((resolve) => {
      wsNoUser.once('close', (code, reason) => resolve({ code, reason: reason.toString() }));
    });
    assert.equal(closeEvt.code, 4008);
    assert.equal(closeEvt.reason, 'USERNAME_REQUIRED');
  });

  it('GET /api/status and /api/conversations/:id succeed with valid Bearer token + username', async () => {
    const headers = {
      Authorization: `Bearer ${TOKEN}`,
      'X-Remote-Username': 'MasterPhone',
    };
    const r200 = await fetch(`${baseUrl}/api/status`, { headers });
    assert.equal(r200.status, 200);
    const j = await r200.json();
    assert.equal(j.ok, true);
    assert.equal(j.summary.totalConversations, 1);

    const r404 = await fetch(`${baseUrl}/api/conversations/missing-id`, { headers });
    assert.equal(r404.status, 404);

    const rConv = await fetch(`${baseUrl}/api/conversations/conv-001`, { headers });
    assert.equal(rConv.status, 200);
    const jConv = await rConv.json();
    assert.equal(jConv.messages.length, 2);
  });

  it('enforces unique case-insensitive usernames (409 / WS 4009) and releases immediately on kick (WS 4010)', async () => {
    const ws1 = new WebSocket(`${wsUrl}?token=${TOKEN}&username=EllyPhone`);
    await new Promise((resolve, reject) => {
      ws1.once('error', reject);
      ws1.once('message', () => resolve());
    });
    assert.equal(srv.getClientCount(), 1);
    assert.equal(srv.getClients()[0].username, 'EllyPhone');
    assert.ok(clientChangeEvents > 0);

    // HTTP pre-check rejects duplicate username (case-insensitive) with 409
    const rDup = await fetch(`${baseUrl}/api/status`, {
      headers: {
        Authorization: `Bearer ${TOKEN}`,
        'X-Remote-Username': 'ellyphone',
        'X-Remote-Check-Unique': '1',
      },
    });
    assert.equal(rDup.status, 409);
    const jDup = await rDup.json();
    assert.equal(jDup.error, 'USERNAME_IN_USE');

    // WS duplicate username closes with 4009
    const wsDup = new WebSocket(`${wsUrl}?token=${TOKEN}&username=ELLYPHONE`);
    const dupClose = await new Promise((resolve) => {
      wsDup.once('close', (code, reason) => resolve({ code, reason: reason.toString() }));
    });
    assert.equal(dupClose.code, 4009);
    assert.equal(dupClose.reason, 'USERNAME_IN_USE');

    // Kick EllyPhone -> closes ws1 with 4010 and immediately frees username
    const kickClosePromise = new Promise((resolve) => {
      ws1.once('close', (code, reason) => resolve({ code, reason: reason.toString() }));
    });
    const kicked = srv.kickClient('EllyPhone');
    assert.equal(kicked, true);
    assert.equal(srv.getClientCount(), 0);
    const kickClose = await kickClosePromise;
    assert.equal(kickClose.code, 4010);
    assert.equal(kickClose.reason, 'KICKED_BY_HOST');

    // Reconnect immediately with the same username now succeeds
    const wsRe = new WebSocket(`${wsUrl}?token=${TOKEN}&username=EllyPhone`);
    await new Promise((resolve, reject) => {
      wsRe.once('error', reject);
      wsRe.once('message', () => resolve());
    });
    assert.equal(srv.getClientCount(), 1);
    wsRe.close();
    await new Promise((resolve) => wsRe.once('close', resolve));
  });

  it('POST /api/conversations/:id/upload sanitizes filenames, enforces 15MB limit, saves file, and dispatches prompt', async () => {
    const sampleBytes = Buffer.from('hello cyber pantheon attachment', 'utf8');
    const r = await fetch(`${baseUrl}/api/conversations/conv-001/upload`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${TOKEN}`,
        'X-Remote-Username': 'UploaderUser',
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        filename: '../../etc/passwd..png',
        mimeType: 'image/png',
        contentBase64: sampleBytes.toString('base64'),
        prompt: 'Please inspect this screenshot',
      }),
    });
    assert.equal(r.status, 200);
    const j = await r.json();
    assert.equal(j.ok, true);
    assert.equal(j.files.length, 1);
    assert.ok(!j.files[0].filename.includes('..') || !j.files[0].path.includes('/etc/'));
    assert.ok(j.files[0].path.includes('.user_uploaded'));
    assert.equal(fs.readFileSync(j.files[0].path, 'utf8'), 'hello cyber pantheon attachment');
    assert.equal(j.delivered, true);
    assert.ok(sentCalls[sentCalls.length - 1].text.includes(j.files[0].path));
    assert.ok(sentCalls[sentCalls.length - 1].text.includes('Please inspect this screenshot'));

    // >15 MB binary payload rejected with 413
    const hugeBuf = Buffer.alloc(15 * 1024 * 1024 + 64, 0x41);
    const r413 = await fetch(`${baseUrl}/api/conversations/conv-001/upload`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${TOKEN}`,
        'X-Remote-Username': 'UploaderUser',
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        filename: 'huge.bin',
        contentBase64: hugeBuf.toString('base64'),
      }),
    });
    assert.equal(r413.status, 413);
  });

  it('GET /api/status returns live Gemini/Other 5h & Weekly quota and supports refreshQuota=1 + graceful fallback', async () => {
    const headers = {
      Authorization: `Bearer ${TOKEN}`,
      'X-Remote-Username': 'QuotaWatcher',
    };
    const r1 = await fetch(`${baseUrl}/api/status`, { headers });
    assert.equal(r1.status, 200);
    const j1 = await r1.json();
    assert.equal(j1.quota.live.available, true);
    assert.equal(j1.quota.live.gemini.fiveHour.remainingPercent, 93);
    assert.equal(j1.quota.live.gemini.fiveHour.resetTime, '2026-12-26T13:26:00Z');
    assert.equal(j1.quota.live.gemini.weekly.remainingPercent, 84);
    assert.equal(j1.quota.live.other.fiveHour.remainingPercent, 100);
    assert.equal(j1.quota.live.other.fiveHour.resetTime, null);
    assert.equal(j1.quota.live.other.weekly.remainingPercent, 100);

    // Force refresh triggers fresh fetch (93% -> 91%)
    const r2 = await fetch(`${baseUrl}/api/status?refreshQuota=1`, { headers });
    assert.equal(r2.status, 200);
    const j2 = await r2.json();
    assert.equal(j2.quota.live.gemini.fiveHour.remainingPercent, 91);

    // Malformed / unavailable payload degrades gracefully
    const bad = parseAgyUsagePayload({ status: 'ERROR' });
    assert.equal(bad.available, false);
    assert.equal(bad.gemini, null);

    // Store with failing fetcher never breaks getStatus()
    const offlineStore = createAntigravityStore({
      dbPath: path.join(tmpDir, 'nonexistent.db'),
      brainDir: path.join(tmpDir, 'brain'),
      autoWarmQuota: false,
      fetchQuota: async () => {
        throw new Error('CLI offline');
      },
    });
    await offlineStore.refreshQuota({ force: true });
    const offlineStatus = offlineStore.getStatus();
    assert.equal(offlineStatus.ok, true);
    assert.equal(offlineStatus.quota.live.available, false);
    assert.match(offlineStatus.quota.live.reason, /CLI offline/);
  });

  it('GET /api/media enforces strict image & root whitelist, supports ETag 304, and rejects traversal/non-images/symlinks', async () => {
    const headers = {
      Authorization: `Bearer ${TOKEN}`,
      'X-Remote-Username': 'MediaViewer',
    };

    // 1. Conversation detail extracts image refs from markdown link + markdown image
    const rConv = await fetch(`${baseUrl}/api/conversations/conv-001`, { headers });
    const jConv = await rConv.json();
    assert.equal(jConv.messages[1].images.length, 2);
    assert.equal(jConv.messages[1].images[0].path, sampleBrainPng);
    assert.equal(jConv.messages[1].images[1].path, sampleWsWebp);

    // 2. Allowed PNG under brainDir returns 200 + ETag + Cache-Control
    const rOk = await fetch(
      `${baseUrl}/api/media?path=${encodeURIComponent(sampleBrainPng)}`,
      { headers }
    );
    assert.equal(rOk.status, 200);
    assert.equal(rOk.headers.get('content-type'), 'image/png');
    assert.equal(rOk.headers.get('cache-control'), 'private, max-age=86400');
    const etag = rOk.headers.get('etag');
    assert.ok(etag && etag.length > 2);
    const bodyBuf = Buffer.from(await rOk.arrayBuffer());
    assert.ok(bodyBuf.length > 20);

    // 3. Conditional GET with If-None-Match returns 304 Not Modified
    const r304 = await fetch(
      `${baseUrl}/api/media?path=${encodeURIComponent(sampleBrainPng)}`,
      { headers: { ...headers, 'If-None-Match': etag } }
    );
    assert.equal(r304.status, 304);

    // 4. Allowed WEBP under workspace folder returns 200
    const rWs = await fetch(
      `${baseUrl}/api/media?path=${encodeURIComponent(sampleWsWebp)}`,
      { headers }
    );
    assert.equal(rWs.status, 200);
    assert.equal(rWs.headers.get('content-type'), 'image/webp');

    // 5. Path traversal attempt (..) escaping workspace -> 403 PATH_NOT_ALLOWED
    const traversal = `${workspaceDir}/../outside_secret/secret.png`;
    const rTrav = await fetch(
      `${baseUrl}/api/media?path=${encodeURIComponent(traversal)}`,
      { headers }
    );
    assert.equal(rTrav.status, 403);
    assert.equal((await rTrav.json()).error, 'PATH_NOT_ALLOWED');

    // 6. Direct outside path -> 403 PATH_NOT_ALLOWED
    const rOut = await fetch(
      `${baseUrl}/api/media?path=${encodeURIComponent(outsidePng)}`,
      { headers }
    );
    assert.equal(rOut.status, 403);

    // 7. Non-image file inside workspace -> 403 UNSUPPORTED_MEDIA_TYPE
    const rTxt = await fetch(
      `${baseUrl}/api/media?path=${encodeURIComponent(sampleTxt)}`,
      { headers }
    );
    assert.equal(rTxt.status, 403);
    assert.equal((await rTxt.json()).error, 'UNSUPPORTED_MEDIA_TYPE');

    // 8. Symlink inside workspace pointing to outside image -> 403 PATH_NOT_ALLOWED
    const escapeLink = path.join(workspaceDir, 'escape_link.png');
    fs.symlinkSync(outsidePng, escapeLink);
    const rSym = await fetch(
      `${baseUrl}/api/media?path=${encodeURIComponent(escapeLink)}`,
      { headers }
    );
    assert.equal(rSym.status, 403);

    // 9. Missing file inside allowed root -> 404
    const r404 = await fetch(
      `${baseUrl}/api/media?path=${encodeURIComponent(path.join(workspaceDir, 'nope.png'))}`,
      { headers }
    );
    assert.equal(r404.status, 404);

    // 10. Bare path extraction helper test
    const extracted = extractImageRefsFromText(
      'Uploaded: /home/u/.user_uploaded/a.jpg and [b](file:///media/p/b.png#L1) and ![c](/tmp/c.gif)'
    );
    assert.deepEqual(
      extracted.map((x) => x.path),
      ['/media/p/b.png', '/tmp/c.gif', '/home/u/.user_uploaded/a.jpg']
    );
  });

  it('allows same-device clientId reconnect to reclaim session cleanly and responds to JSON ping/pong', async () => {
    const ws1 = new WebSocket(`${wsUrl}?token=${TOKEN}&username=WakePhone&clientId=dev-abc-123`);
    await new Promise((resolve, reject) => {
      ws1.once('error', reject);
      ws1.once('message', () => resolve());
    });
    assert.equal(srv.getClients().some((c) => c.username === 'WakePhone'), true);

    // JSON ping receives pong
    const pongPromise = new Promise((resolve) => {
      ws1.on('message', (data) => {
        const parsed = JSON.parse(data.toString());
        if (parsed.type === 'pong') resolve(parsed);
      });
    });
    ws1.send(JSON.stringify({ type: 'ping' }));
    const pong = await pongPromise;
    assert.equal(pong.type, 'pong');

    // Same device wakes from sleep and reconnects with same clientId -> cleanly replaces old socket (4000)
    const oldClosePromise = new Promise((resolve) => {
      ws1.once('close', (code, reason) => resolve({ code, reason: reason.toString() }));
    });
    const ws2 = new WebSocket(`${wsUrl}?token=${TOKEN}&username=WakePhone&clientId=dev-abc-123`);
    await new Promise((resolve, reject) => {
      ws2.once('error', reject);
      ws2.once('message', () => resolve());
    });
    const oldClose = await oldClosePromise;
    assert.equal(oldClose.code, 4000);
    assert.equal(oldClose.reason, 'SESSION_REPLACED');
    assert.equal(srv.getClients().filter((c) => c.username === 'WakePhone').length, 1);

    ws2.close();
    await new Promise((resolve) => ws2.once('close', resolve));
  });

  it('dispatches messages via official agy CLI without ANTIGRAVITY_LS_ADDRESS (zero ANTIGRAVITY_LS_UNAVAILABLE) and merges relay messages', async () => {
    const prevLs = process.env.ANTIGRAVITY_LS_ADDRESS;
    delete process.env.ANTIGRAVITY_LS_ADDRESS;
    const calls = [];
    const relayEvents = [];
    try {
      const cliStore = createAntigravityStore({
        dbPath: path.join(tmpDir, 'conversation_summaries.db'),
        brainDir: path.join(tmpDir, 'brain'),
        allowedMediaRoots: [workspaceDir],
        autoWarmQuota: false,
        agySyncWaitMs: 0,
        onRemoteReply: (evt) => relayEvents.push(evt),
        runAgyPrint: async (_bin, args) => {
          calls.push(args);
          if (args.includes('--conversation')) {
            return {
              code: 1,
              enoent: false,
              stdout: '',
              stderr: 'trajectory not found: conv-001',
              parsed: { status: 'ERROR', error: 'trajectory not found: conv-001' },
            };
          }
          return {
            code: 0,
            enoent: false,
            stdout: '',
            stderr: '',
            parsed: {
              conversation_id: 'cli-ws-999',
              status: 'SUCCESS',
              response: 'Executed cleanly via agy CLI!',
            },
          };
        },
      });

      const res = await cliStore.sendConversationMessage('conv-001', 'Run smoke test');
      assert.equal(res.ok, true);
      assert.equal(res.delivered, true);
      assert.equal(res.deliveryMethod, 'agy_cli_workspace');
      assert.equal(res.response, 'Executed cleanly via agy CLI!');
      assert.equal(calls.length, 2);
      assert.equal(relayEvents.length, 1);

      // Verify both user prompt and AI reply appear in getConversationDetail() and getRecentRelayEntries()
      const detail = cliStore.getConversationDetail('conv-001', 50);
      assert.ok(detail.messages.some((m) => m.text.includes('Run smoke test')));
      assert.ok(detail.messages.some((m) => m.text.includes('Executed cleanly via agy CLI!')));

      const relayLog = cliStore.getRecentRelayEntries(10);
      assert.ok(relayLog.length >= 2);
      assert.equal(relayLog[0].title, 'Tech Support');
      assert.ok(relayLog.some((e) => e.role === 'user' && e.text.includes('Run smoke test')));
      assert.ok(relayLog.some((e) => e.role === 'assistant' && e.text.includes('Executed cleanly via agy CLI!')));
    } finally {
      if (prevLs !== undefined) process.env.ANTIGRAVITY_LS_ADDRESS = prevLs;
    }
  });

  it('purges <USER_REQUEST>, <ADDITIONAL_METADATA>, and image upload boilerplate while preserving images & timestamp', async () => {
    const rawUserMsg = [
      '<USER_REQUEST>',
      '好的，請幫我簡化時間與圖片訊息！',
      '</USER_REQUEST>',
      '<ADDITIONAL_METADATA>',
      'The current local time is: 2026-12-28T15:59:56+08:00.',
      '',
      'The user has uploaded 1 image(s):',
      `- ${sampleBrainPng}`,
      'You can embed this image in an artifact if you need the USER to review it.',
      '</ADDITIONAL_METADATA>',
    ].join('\n');

    assert.equal(extractMetadataTimestamp(rawUserMsg), '2026-12-28T15:59:56+08:00');
    assert.equal(cleanUserMessageText(rawUserMsg), '好的，請幫我簡化時間與圖片訊息！');
    const imgs = extractImageRefsFromText(rawUserMsg);
    assert.equal(imgs.length, 1);
    assert.equal(imgs[0].path, sampleBrainPng);

    // GET /api/relay-log endpoint returns structured entries
    const rRelay = await fetch(`${baseUrl}/api/relay-log`, {
      headers: {
        Authorization: `Bearer ${TOKEN}`,
        'X-Remote-Username': 'RelayInspector',
      },
    });
    assert.equal(rRelay.status, 200);
    const jRelay = await rRelay.json();
    assert.equal(jRelay.ok, true);
    assert.ok(Array.isArray(jRelay.entries));
  });
});
