import { describe, it, before, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import WebSocket from 'ws';
import storeMod from '../src/antigravityStore.js';
import serverMod from '../src/remoteServer.js';

const { createAntigravityStore, parseAgyUsagePayload } = storeMod;
const { createRemoteServer } = serverMod;

describe('Cyber Pantheon Remote Extension Server v1.2.0', () => {
  let tmpDir;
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
        JSON.stringify({ role: 'assistant', text: 'On it! Server ready on port 48731.' }),
      ].join('\n') + '\n'
    );

    const store = createAntigravityStore({
      dbPath,
      brainDir,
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

  it('GET /health succeeds without authentication and reports v1.2.0', async () => {
    const r = await fetch(`${baseUrl}/health`);
    assert.equal(r.status, 200);
    const j = await r.json();
    assert.equal(j.ok, true);
    assert.equal(j.version, '1.2.0');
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
});
