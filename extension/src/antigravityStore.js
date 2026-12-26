'use strict';

const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync } = require('node:child_process');

const LIVE_ACTIVITY_WINDOW_MS = 10_000;
const usageCache = new Map();

function resolveDataPaths(overrides = {}) {
  const dataDir = overrides.dataDir || path.join(os.homedir(), '.gemini', 'antigravity');
  return {
    dataDir,
    dbPath: overrides.dbPath || path.join(dataDir, 'conversation_summaries.db'),
    brainDir: overrides.brainDir || path.join(dataDir, 'brain'),
  };
}

function parseWorkspaceName(rawUris) {
  if (!rawUris) return 'Default';
  try {
    const parsed = JSON.parse(rawUris);
    const first = Array.isArray(parsed) ? parsed[0] : parsed;
    if (!first) return 'Default';
    const cleaned = String(first).replace(/^file:\/\//, '').replace(/\/+$/, '');
    return path.basename(cleaned) || 'Default';
  } catch {
    return 'Default';
  }
}

function querySummariesRows(dbPath) {
  if (!fs.existsSync(dbPath)) return [];

  // Primary: Node 22+ built-in node:sqlite (zero external binary dependency)
  try {
    const { DatabaseSync } = require('node:sqlite');
    const db = new DatabaseSync(dbPath, { readOnly: true });
    try {
      const cols = new Set(
        db.prepare('PRAGMA table_info(conversation_summaries)').all().map((r) => r.name)
      );
      const stepCol = cols.has('step_count') ? 'step_count' : 'NULL AS step_count';
      const wsCol = cols.has('workspace_uris') ? 'workspace_uris' : "'' AS workspace_uris";
      const pinnedCol = cols.has('pinned') ? 'pinned' : '0 AS pinned';
      const rows = db
        .prepare(
          `SELECT conversation_id, title, preview, last_modified_time, status,
                  project_id, agent_name, parent_conversation_id, ${stepCol}, ${wsCol}, ${pinnedCol}
           FROM conversation_summaries
           WHERE killed = 0 AND (parent_conversation_id = '' OR parent_conversation_id IS NULL)
           ORDER BY last_modified_time DESC
           LIMIT 50`
        )
        .all();

      const projectByCid = new Map();
      try {
        const ftsRows = db
          .prepare(
            `SELECT DISTINCT c0 AS cid, c12 AS project
             FROM conversations_fts_content
             WHERE c12 IS NOT NULL AND c12 != ''`
          )
          .all();
        for (const fr of ftsRows) {
          if (fr.cid && fr.project) projectByCid.set(fr.cid, String(fr.project));
        }
      } catch {
        // Optional FTS content table not present in minimal/test databases
      }

      for (const r of rows) {
        r.project_name = projectByCid.get(r.conversation_id) || '';
      }
      return rows;
    } finally {
      db.close();
    }
  } catch {
    // Fallback: sqlite3 CLI JSON output (if running inside older Electron/Node host)
    try {
      const out = execFileSync(
        'sqlite3',
        [
          '-readonly',
          '-json',
          dbPath,
          `SELECT conversation_id, title, preview, last_modified_time, status,
                  project_id, agent_name, parent_conversation_id, step_count, workspace_uris
           FROM conversation_summaries
           WHERE killed = 0 AND (parent_conversation_id = '' OR parent_conversation_id IS NULL)
           ORDER BY last_modified_time DESC
           LIMIT 50;`,
        ],
        { encoding: 'utf8', timeout: 3000 }
      );
      return out.trim() ? JSON.parse(out) : [];
    } catch {
      return [];
    }
  }
}

function probeLiveActivity(cid, brainDir, nowMs) {
  const sysgen = path.join(brainDir, cid, '.system_generated');
  const candidates = [
    path.join(sysgen, 'logs', 'transcript.jsonl'),
    path.join(sysgen, 'logs', 'transcript_full.jsonl'),
    path.join(sysgen, 'steps'),
  ];
  let latestMs = null;
  for (const p of candidates) {
    try {
      const st = fs.statSync(p);
      if (latestMs === null || st.mtimeMs > latestMs) latestMs = st.mtimeMs;
    } catch {
      // Ignore missing files
    }
  }
  if (latestMs === null) return { isLive: false, latestIso: null };
  const ageMs = nowMs - latestMs;
  return {
    isLive: ageMs <= LIVE_ACTIVITY_WINDOW_MS,
    latestIso: new Date(latestMs).toISOString(),
  };
}

function readTranscriptUsage(cid, brainDir) {
  const file = path.join(brainDir, cid, '.system_generated', 'logs', 'transcript.jsonl');
  let st;
  try {
    st = fs.statSync(file);
  } catch {
    return null;
  }
  const cached = usageCache.get(file);
  if (cached && cached.mtimeMs === st.mtimeMs && cached.size === st.size) {
    return cached.usage;
  }

  let inputTokens = 0;
  let outputTokens = 0;
  let cacheReadTokens = 0;
  let turns = 0;
  let model = null;

  try {
    const raw = fs.readFileSync(file, 'utf8');
    for (const line of raw.split('\n')) {
      if (!line.includes('input_tokens') && !line.includes('output_tokens')) continue;
      try {
        const obj = JSON.parse(line);
        if (typeof obj.input_tokens === 'number' || typeof obj.output_tokens === 'number') {
          turns++;
          inputTokens += Number(obj.input_tokens || 0);
          outputTokens += Number(obj.output_tokens || 0);
          cacheReadTokens += Number(obj.cache_read_tokens || 0);
          if (obj.model) model = String(obj.model);
        }
      } catch {
        // Ignore malformed JSON line
      }
    }
  } catch {
    return null;
  }

  const usage =
    turns > 0
      ? {
          inputTokens,
          outputTokens,
          cacheReadTokens,
          totalTokens: inputTokens + outputTokens,
          turns,
          model,
        }
      : null;

  usageCache.set(file, { mtimeMs: st.mtimeMs, size: st.size, usage });
  return usage;
}

function extractMessageText(obj) {
  if (typeof obj.text === 'string' && obj.text.trim()) return obj.text.trim();
  if (typeof obj.content === 'string' && obj.content.trim()) return obj.content.trim();
  if (typeof obj.message === 'string' && obj.message.trim()) return obj.message.trim();
  if (Array.isArray(obj.parts)) {
    const joined = obj.parts
      .map((p) => (typeof p === 'string' ? p : p && typeof p.text === 'string' ? p.text : ''))
      .filter(Boolean)
      .join('\n')
      .trim();
    if (joined) return joined;
  }
  return '';
}

function readRecentMessages(cid, brainDir, limit = 20) {
  const file = path.join(brainDir, cid, '.system_generated', 'logs', 'transcript.jsonl');
  if (!fs.existsSync(file)) return [];
  try {
    const lines = fs.readFileSync(file, 'utf8').trim().split('\n');
    const messages = [];
    for (let i = Math.max(0, lines.length - 120); i < lines.length; i++) {
      try {
        const obj = JSON.parse(lines[i]);
        const role = obj.role || obj.type || obj.sender || 'event';
        const text = extractMessageText(obj);
        if (!text) continue;
        messages.push({
          role: String(role),
          text: text.length > 600 ? `${text.slice(0, 600)}…` : text,
          timestamp: obj.timestamp || obj.created_at || null,
          model: obj.model || null,
        });
      } catch {
        // Skip invalid line
      }
    }
    return messages.slice(-limit);
  } catch {
    return [];
  }
}

function normalizeState(rawStatus, isLive) {
  const upper = String(rawStatus || '').toUpperCase();
  if (upper.includes('RUNNING') || isLive) return 'working';
  if (upper.includes('CANCELLING')) return 'working';
  return 'idle';
}

function createAntigravityStore(overrides = {}) {
  const paths = resolveDataPaths(overrides);

  function getStatus() {
    const nowMs = Date.now();
    const rows = querySummariesRows(paths.dbPath);
    const workspaceCounts = new Map();
    let totalInputTokens = 0;
    let totalOutputTokens = 0;
    let totalCacheReadTokens = 0;
    let runningCount = 0;
    let activeModel = null;

    const conversations = rows.map((r) => {
      const cid = String(r.conversation_id || '');
      const wsName = parseWorkspaceName(r.workspace_uris);
      const live = probeLiveActivity(cid, paths.brainDir, nowMs);
      const state = normalizeState(r.status, live.isLive);
      if (state === 'working') runningCount++;

      const usage = readTranscriptUsage(cid, paths.brainDir);
      if (usage) {
        totalInputTokens += usage.inputTokens;
        totalOutputTokens += usage.outputTokens;
        totalCacheReadTokens += usage.cacheReadTokens;
        if (!activeModel && usage.model) activeModel = usage.model;
      }

      const wsEntry = workspaceCounts.get(wsName) || { name: wsName, count: 0, runningCount: 0 };
      wsEntry.count++;
      if (state === 'working') wsEntry.runningCount++;
      workspaceCounts.set(wsName, wsEntry);

      const projectName = String(r.project_name || '').trim() || wsName;

      return {
        id: cid,
        shortId: cid.slice(0, 8),
        title: (r.title || r.agent_name || `Conversation ${cid.slice(0, 8)}`).trim(),
        preview: String(r.preview || '').slice(0, 200),
        workspace: wsName,
        projectId: String(r.project_id || ''),
        projectName,
        pinned: Boolean(Number(r.pinned)),
        state,
        rawStatus: r.status || '',
        stepCount: typeof r.step_count === 'number' ? r.step_count : null,
        updatedAt: live.latestIso || r.last_modified_time || null,
        usage,
      };
    });

    return {
      ok: true,
      generatedAt: new Date(nowMs).toISOString(),
      hostName: os.hostname(),
      summary: {
        totalConversations: conversations.length,
        runningCount,
        idleCount: conversations.length - runningCount,
        totalInputTokens,
        totalOutputTokens,
        totalCacheReadTokens,
        totalTokens: totalInputTokens + totalOutputTokens,
      },
      quota: {
        activeModel: activeModel || 'gemini-4-neon-high',
        totalTokensTracked: totalInputTokens + totalOutputTokens,
        cacheReadTokensTracked: totalCacheReadTokens,
        source: fs.existsSync(paths.dbPath) ? 'local_sqlite+transcript' : 'offline',
      },
      workspaces: Array.from(workspaceCounts.values()).sort((a, b) => b.count - a.count),
      conversations,
    };
  }

  function getConversationDetail(cid, limit = 20) {
    const status = getStatus();
    const conv = status.conversations.find((c) => c.id === cid || c.id.startsWith(cid));
    if (!conv) return null;
    const messages = readRecentMessages(conv.id, paths.brainDir, limit);
    return {
      ok: true,
      conversation: conv,
      messages,
      messageCount: messages.length,
    };
  }

  async function sendConversationMessage(cid, promptText) {
    if (typeof overrides.onSend === 'function') {
      return overrides.onSend(cid, promptText);
    }

    const lsAddr = (process.env.ANTIGRAVITY_LS_ADDRESS || '').trim();
    const csrf = (process.env.ANTIGRAVITY_CSRF_TOKEN || '').trim();
    if (!lsAddr) {
      return {
        ok: false,
        status: 503,
        error: 'ANTIGRAVITY_LS_UNAVAILABLE',
        message: 'Antigravity Language Server address is not exposed in this extension host environment.',
      };
    }

    const resp = await fetch(`http://${lsAddr}/product.v1.ConversationService/SendMessage`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'Connect-Protocol-Version': '1',
        ...(csrf ? { 'x-antigravity-csrf-token': csrf } : {}),
      },
      body: JSON.stringify({
        conversationId: cid,
        text: promptText,
      }),
    });

    if (!resp.ok) {
      const detail = await resp.text().catch(() => '');
      return {
        ok: false,
        status: resp.status,
        error: 'LS_SEND_FAILED',
        message: detail || `Language Server returned HTTP ${resp.status}`,
      };
    }
    return { ok: true, status: 200, conversationId: cid, delivered: true };
  }

  return {
    brainDir: paths.brainDir,
    getStatus,
    getConversationDetail,
    sendConversationMessage,
  };
}

module.exports = {
  createAntigravityStore,
  resolveDataPaths,
};
