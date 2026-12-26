import { describe, it, before, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import WebSocket from 'ws';
import storeMod from '../src/antigravityStore.js';
import serverMod from '../src/remoteServer.js';

const { createAntigravityStore } = storeMod;
const { createRemoteServer } = serverMod;

describe('Cyber Pantheon Remote Extension Server', () => {
  let tmpDir;
  let srv;
  let baseUrl;
  let wsUrl;
  const TOKEN = 'test-secret-token-48731';
  const sentCalls = [];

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
      onSend: async (cid, text) => {
        sentCalls.push({ cid, text });
        return { ok: true, status: 200, conversationId: cid, delivered: true };
      },
    });

    srv = createRemoteServer({ store, token: TOKEN, host: '127.0.0.1', port: 0, pollMs: 0 });
    const bound = await srv.start();
    baseUrl = `http://127.0.0.1:${bound.port}`;
    wsUrl = `ws://127.0.0.1:${bound.port}/ws`;
  });

  after(async () => {
    await srv.stop();
    fs.rmSync(tmpDir, { recursive: true, force: true });
  });

  it('GET /health succeeds without authentication', async () => {
    const r = await fetch(`${baseUrl}/health`);
    assert.equal(r.status, 200);
    const j = await r.json();
    assert.equal(j.ok, true);
    assert.equal(j.service, 'cyber-pantheon-remote');
  });

  it('GET /api/status rejects missing/invalid token with 401 and succeeds with Bearer token', async () => {
    const r401 = await fetch(`${baseUrl}/api/status`);
    assert.equal(r401.status, 401);

    const r200 = await fetch(`${baseUrl}/api/status`, {
      headers: { Authorization: `Bearer ${TOKEN}` },
    });
    assert.equal(r200.status, 200);
    const j = await r200.json();
    assert.equal(j.ok, true);
    assert.equal(j.summary.totalConversations, 1);
    assert.equal(j.summary.runningCount, 1);
    assert.equal(j.summary.totalInputTokens, 1200);
    assert.equal(j.conversations[0].workspace, 'VideoIdea');
  });

  it('GET /api/conversations/:id returns latest messages and 404 for unknown ID', async () => {
    const r404 = await fetch(`${baseUrl}/api/conversations/missing-id`, {
      headers: { Authorization: `Bearer ${TOKEN}` },
    });
    assert.equal(r404.status, 404);

    const r200 = await fetch(`${baseUrl}/api/conversations/conv-001`, {
      headers: { Authorization: `Bearer ${TOKEN}` },
    });
    assert.equal(r200.status, 200);
    const j = await r200.json();
    assert.equal(j.conversation.id, 'conv-001');
    assert.equal(j.messages.length, 2);
  });

  it('POST /api/conversations/:id/send authenticates, dispatches prompt, and broadcasts over WS', async () => {
    const ws = new WebSocket(`${wsUrl}?token=${TOKEN}`);
    const received = [];
    await new Promise((resolve, reject) => {
      ws.once('error', reject);
      ws.on('message', (buf) => {
        received.push(JSON.parse(buf.toString()));
        if (received.length === 1) resolve();
      });
    });
    assert.equal(received[0].type, 'status');

    const wsEventPromise = new Promise((resolve) => {
      ws.once('message', (buf) => resolve(JSON.parse(buf.toString())));
    });

    const r = await fetch(`${baseUrl}/api/conversations/conv-001/send`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${TOKEN}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ prompt: 'Run pytest and report' }),
    });
    assert.equal(r.status, 200);
    const j = await r.json();
    assert.equal(j.ok, true);
    assert.equal(sentCalls.length, 1);
    assert.equal(sentCalls[0].text, 'Run pytest and report');

    const evt = await wsEventPromise;
    assert.equal(evt.type, 'command_sent');
    assert.equal(evt.conversationId, 'conv-001');
    ws.close();
  });
});
