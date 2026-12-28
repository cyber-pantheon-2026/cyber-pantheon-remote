'use strict';

const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFile, execFileSync } = require('node:child_process');

const LIVE_ACTIVITY_WINDOW_MS = 10_000;
const DEFAULT_QUOTA_TTL_MS = 60_000;
const QUOTA_EXEC_TIMEOUT_MS = 8_000;
const ALLOWED_IMAGE_EXTS = new Set(['.png', '.jpg', '.jpeg', '.webp', '.gif']);
const usageCache = new Map();

function normalizeImagePathCandidate(raw) {
  if (!raw || typeof raw !== 'string') return null;
  let cleaned = raw.trim();
  // Strip wrapping angle brackets, quotes, or trailing punctuation
  cleaned = cleaned.replace(/^[<"'`]+/, '').replace(/[>"'`.,;:!?)}\]]+$/, '');
  if (cleaned.startsWith('file://')) {
    try {
      const u = new URL(cleaned);
      cleaned = decodeURIComponent(u.pathname);
    } catch {
      cleaned = cleaned.replace(/^file:\/\//, '');
    }
  }
  // Drop #L10 or ?query suffix
  cleaned = cleaned.replace(/[?#].*$/, '');
  try {
    cleaned = decodeURIComponent(cleaned);
  } catch {
    // Keep as-is if invalid percent-encoding
  }
  if (!cleaned.startsWith('/')) return null;
  const ext = path.extname(cleaned).toLowerCase();
  if (!ALLOWED_IMAGE_EXTS.has(ext)) return null;
  return cleaned;
}

function extractImageRefsFromText(text) {
  if (!text || typeof text !== 'string') return [];
  const seen = new Set();
  const refs = [];

  const addCandidate = (rawPath, label = '') => {
    const absPath = normalizeImagePathCandidate(rawPath);
    if (!absPath || seen.has(absPath)) return;
    seen.add(absPath);
    const cleanLabel = String(label || '').trim();
    refs.push({
      path: absPath,
      name: cleanLabel || path.basename(absPath),
    });
  };

  // 1. Markdown images: ![alt](path) and Markdown links: [label](file:///path) or [label](/abs/path)
  const mdRegex = /!?\[([^\]]*)\]\(([^)\s]+)\)/g;
  let m;
  while ((m = mdRegex.exec(text)) !== null) {
    addCandidate(m[2], m[1]);
  }

  // 2. Explicit file:// URLs or bare absolute image paths (e.g. /home/.../foo.png, /media/.../bar.webp)
  const pathRegex = /(?:file:\/\/\/[^\s"'`<>()[\]]+|\/[^\s"'`<>()[\]]+\.(?:png|jpe?g|webp|gif)(?:[?#][^\s"'`<>()[\]]*)?)/gi;
  while ((m = pathRegex.exec(text)) !== null) {
    addCandidate(m[0]);
  }

  return refs;
}

function clampFraction(val) {
  const num = Number(val);
  if (!Number.isFinite(num)) return 0;
  return Math.max(0, Math.min(1, num));
}

function resolveAgyBinary(overrideBin) {
  if (overrideBin && typeof overrideBin === 'string') return overrideBin;
  const envBin = (process.env.AGY_BIN || '').trim();
  if (envBin) return envBin;
  const ext = process.platform === 'win32' ? '.exe' : '';
  const home = os.homedir();
  const candidates = [
    path.join(home, '.local', 'bin', `agy${ext}`),
    path.join(home, '.gemini', 'antigravity', 'bin', `agy${ext}`),
    `/usr/local/bin/agy${ext}`,
    `/opt/homebrew/bin/agy${ext}`,
  ];
  for (const c of candidates) {
    try {
      if (fs.existsSync(c)) return c;
    } catch {
      // Ignore permission errors
    }
  }
  return `agy${ext}`;
}

function normalizeBucket(raw) {
  if (!raw || typeof raw !== 'object') return null;
  const rawFrac =
    raw.remaining_fraction ??
    raw.remainingFraction ??
    (typeof raw.remainingPercent === 'number' ? raw.remainingPercent / 100 : undefined);
  if (rawFrac === undefined || rawFrac === null || !Number.isFinite(Number(rawFrac))) {
    return null;
  }
  const fraction = clampFraction(rawFrac);
  const rawReset = raw.reset_time ?? raw.resetTime ?? null;
  const resetTime = typeof rawReset === 'string' && rawReset.trim() ? rawReset.trim() : null;
  return {
    remainingFraction: fraction,
    remainingPercent: Math.round(fraction * 100),
    resetTime,
  };
}

function extractGroupBuckets(group) {
  const buckets = Array.isArray(group?.buckets) ? group.buckets : [];
  let fiveHour = null;
  let weekly = null;
  for (const b of buckets) {
    const win = String(b?.window || '').toLowerCase();
    const id = String(b?.id || '').toLowerCase();
    const name = String(b?.name || '').toLowerCase();
    if (win === '5h' || id.includes('5h') || name.includes('five hour') || name.includes('5-hour')) {
      fiveHour = normalizeBucket(b);
    } else if (win === 'weekly' || id.includes('weekly') || name.includes('weekly')) {
      weekly = normalizeBucket(b);
    }
  }
  return { fiveHour, weekly };
}

function parseAgyUsagePayload(payload, fetchedAt = new Date().toISOString()) {
  if (!payload || typeof payload !== 'object') {
    return {
      available: false,
      source: 'agy_cli',
      reason: 'Empty quota payload',
      fetchedAt,
      gemini: null,
      other: null,
    };
  }

  const groups =
    payload?.command?.data?.groups ||
    payload?.data?.groups ||
    payload?.groups ||
    [];

  if (!Array.isArray(groups) || groups.length === 0) {
    return {
      available: false,
      source: 'agy_cli',
      reason: 'No quota groups returned by agy usage',
      fetchedAt,
      gemini: null,
      other: null,
    };
  }

  let geminiGroup = null;
  let otherGroup = null;

  for (const g of groups) {
    const name = String(g?.name || '').toLowerCase();
    const bucketIds = Array.isArray(g?.buckets)
      ? g.buckets.map((b) => String(b?.id || '').toLowerCase()).join(',')
      : '';
    if (name.includes('gemini') || bucketIds.includes('gemini')) {
      geminiGroup = g;
    } else if (
      name.includes('claude') ||
      name.includes('gpt') ||
      name.includes('other') ||
      bucketIds.includes('3p')
    ) {
      otherGroup = g;
    }
  }

  const geminiBuckets = geminiGroup ? extractGroupBuckets(geminiGroup) : { fiveHour: null, weekly: null };
  const otherBuckets = otherGroup ? extractGroupBuckets(otherGroup) : { fiveHour: null, weekly: null };
  const hasAny = Boolean(
    geminiBuckets.fiveHour || geminiBuckets.weekly || otherBuckets.fiveHour || otherBuckets.weekly
  );

  if (!hasAny) {
    return {
      available: false,
      source: 'agy_cli',
      reason: 'Quota buckets missing in response',
      fetchedAt,
      gemini: null,
      other: null,
    };
  }

  return {
    available: true,
    source: 'agy_cli',
    fetchedAt,
    gemini: {
      label: 'GEMINI',
      fiveHour: geminiBuckets.fiveHour,
      weekly: geminiBuckets.weekly,
    },
    other: {
      label: 'OTHER',
      fiveHour: otherBuckets.fiveHour,
      weekly: otherBuckets.weekly,
    },
  };
}

function fetchQuotaViaAgyCli(agyBin) {
  return new Promise((resolve) => {
    const fetchedAt = new Date().toISOString();
    execFile(
      agyBin,
      ['usage', '--json'],
      {
        encoding: 'utf8',
        timeout: QUOTA_EXEC_TIMEOUT_MS,
        maxBuffer: 1024 * 1024,
      },
      (err, stdout) => {
        if (err) {
          resolve({
            available: false,
            source: 'agy_cli',
            reason: err.code === 'ENOENT' ? 'agy CLI not found on host' : `agy usage failed (${err.code || err.message})`,
            fetchedAt,
            gemini: null,
            other: null,
          });
          return;
        }
        const trimmed = String(stdout || '').trim();
        const jsonStart = trimmed.indexOf('{');
        if (jsonStart < 0) {
          resolve({
            available: false,
            source: 'agy_cli',
            reason: 'Non-JSON output from agy usage',
            fetchedAt,
            gemini: null,
            other: null,
          });
          return;
        }
        try {
          const parsed = JSON.parse(trimmed.slice(jsonStart));
          resolve(parseAgyUsagePayload(parsed, fetchedAt));
        } catch {
          resolve({
            available: false,
            source: 'agy_cli',
            reason: 'Malformed JSON from agy usage',
            fetchedAt,
            gemini: null,
            other: null,
          });
        }
      }
    );
  });
}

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

function extractMetadataTimestamp(rawText) {
  if (!rawText || typeof rawText !== 'string') return null;
  const m = rawText.match(
    /The current local time is:\s*(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?)/i
  );
  return m ? m[1] : null;
}

function cleanUserMessageText(rawText) {
  if (!rawText || typeof rawText !== 'string') return '';
  let text = rawText;

  // 1. Strip complete or truncated <ADDITIONAL_METADATA>...</ADDITIONAL_METADATA> blocks
  text = text.replace(/<ADDITIONAL_METADATA>[\s\S]*?<\/ADDITIONAL_METADATA>/gi, '');
  text = text.replace(/<ADDITIONAL_METADATA>[\s\S]*$/gi, '');

  // 2. Strip <USER_REQUEST> wrapper tags
  text = text.replace(/<\/?USER_REQUEST>/gi, '');

  // 3. Defensively strip injected metadata/upload boilerplate if tags were split or stripped
  text = text.replace(/^\s*The current local time is:[^\n]*\n?/gim, '');
  text = text.replace(
    /The user has uploaded \d+ image\(s\):[\s\S]*?(?:You can embed this image[^\n]*\.?|$)/gi,
    ''
  );
  text = text.replace(/You can embed this image in an artifact[^\n]*\.?/gi, '');
  text = text.replace(/^\s*The user has mentioned some items[^\n]*\n?/gim, '');

  // 4. Clean trailing/leading blank lines
  return text.replace(/\n{3,}/g, '\n\n').trim();
}

function readRelayMessages(cid, brainDir) {
  const relayFile = path.join(brainDir, cid, '.user_uploaded', 'remote_relay.jsonl');
  if (!fs.existsSync(relayFile)) return [];
  try {
    const lines = fs.readFileSync(relayFile, 'utf8').trim().split('\n');
    const out = [];
    for (const line of lines) {
      if (!line.trim()) continue;
      try {
        const obj = JSON.parse(line);
        if (!obj || typeof obj.text !== 'string' || !obj.text.trim()) continue;
        out.push({
          role: String(obj.role || 'assistant'),
          text: obj.text,
          images: extractImageRefsFromText(obj.text),
          timestamp: obj.timestamp || null,
          model: obj.model || null,
          source: 'remote_relay',
        });
      } catch {
        // Ignore malformed line
      }
    }
    return out;
  } catch {
    return [];
  }
}

function appendRelayMessage(cid, brainDir, entry) {
  try {
    const dir = path.join(brainDir, cid, '.user_uploaded');
    fs.mkdirSync(dir, { recursive: true });
    const relayFile = path.join(dir, 'remote_relay.jsonl');
    const record = {
      role: entry.role || 'user',
      text: String(entry.text || '').trim(),
      timestamp: entry.timestamp || new Date().toISOString(),
      model: entry.model || null,
      deliveryMethod: entry.deliveryMethod || 'agy_cli',
    };
    if (!record.text) return;
    fs.appendFileSync(relayFile, `${JSON.stringify(record)}\n`, 'utf8');
  } catch {
    // Non-fatal relay log failure
  }
}

function readRecentMessages(cid, brainDir, limit = 50) {
  const file = path.join(brainDir, cid, '.system_generated', 'logs', 'transcript.jsonl');
  const messages = [];
  if (fs.existsSync(file)) {
    try {
      const lines = fs.readFileSync(file, 'utf8').trim().split('\n');
      for (let i = Math.max(0, lines.length - 400); i < lines.length; i++) {
        try {
          const obj = JSON.parse(lines[i]);
          const role = obj.role || obj.type || obj.sender || 'event';
          const rawText = extractMessageText(obj);
          if (!rawText) continue;
          // Extract images and metadata timestamp BEFORE cleaning injected metadata text
          const images = extractImageRefsFromText(rawText);
          const metaTs = extractMetadataTimestamp(rawText);
          const isUser = /^(user|user_input)$/i.test(String(role));
          const displayText = isUser ? cleanUserMessageText(rawText) : rawText;
          if (!displayText && images.length === 0) continue;
          messages.push({
            role: String(role),
            text: displayText.length > 3600 ? `${displayText.slice(0, 3600)}…` : displayText,
            images,
            timestamp: obj.timestamp || obj.created_at || metaTs || null,
            model: obj.model || null,
          });
        } catch {
          // Skip invalid line
        }
      }
    } catch {
      // Ignore read error
    }
  }

  const relayMsgs = readRelayMessages(cid, brainDir);
  if (relayMsgs.length > 0) {
    messages.push(...relayMsgs);
    messages.sort((a, b) => {
      const ta = a.timestamp ? Date.parse(a.timestamp) : 0;
      const tb = b.timestamp ? Date.parse(b.timestamp) : 0;
      if (Number.isFinite(ta) && Number.isFinite(tb) && ta !== tb) {
        return ta - tb;
      }
      return 0;
    });
  }

  return messages.slice(-limit);
}

function normalizeState(rawStatus, isLive) {
  const upper = String(rawStatus || '').toUpperCase();
  if (upper.includes('RUNNING') || isLive) return 'working';
  if (upper.includes('CANCELLING')) return 'working';
  return 'idle';
}

function createAntigravityStore(overrides = {}) {
  const paths = resolveDataPaths(overrides);
  const quotaTtlMs =
    typeof overrides.quotaTtlMs === 'number' && overrides.quotaTtlMs >= 0
      ? overrides.quotaTtlMs
      : DEFAULT_QUOTA_TTL_MS;
  const agyBin = resolveAgyBinary(overrides.agyBin);
  const quotaFetcher =
    typeof overrides.fetchQuota === 'function'
      ? overrides.fetchQuota
      : () => fetchQuotaViaAgyCli(agyBin);

  let cachedLiveQuota = null;
  let lastQuotaFetchMs = 0;
  let inFlightQuota = null;

  async function refreshQuota({ force = false } = {}) {
    const now = Date.now();
    if (!force && cachedLiveQuota && now - lastQuotaFetchMs < quotaTtlMs) {
      return cachedLiveQuota;
    }
    if (inFlightQuota) {
      return inFlightQuota;
    }
    inFlightQuota = (async () => {
      try {
        const result = await quotaFetcher();
        if (result && typeof result === 'object') {
          // If caller passed raw agy JSON, normalize it automatically
          const normalized =
            typeof result.available === 'boolean'
              ? result
              : parseAgyUsagePayload(result, new Date().toISOString());
          if (normalized.available || !cachedLiveQuota || force) {
            cachedLiveQuota = normalized;
          }
          lastQuotaFetchMs = Date.now();
          return cachedLiveQuota;
        }
      } catch (err) {
        if (!cachedLiveQuota || force) {
          cachedLiveQuota = {
            available: false,
            source: 'agy_cli',
            reason: err?.message || 'Quota fetch error',
            fetchedAt: new Date().toISOString(),
            gemini: null,
            other: null,
          };
          lastQuotaFetchMs = Date.now();
        }
      } finally {
        inFlightQuota = null;
      }
      return cachedLiveQuota;
    })();
    return inFlightQuota;
  }

  function hasFreshQuota() {
    return Boolean(cachedLiveQuota && Date.now() - lastQuotaFetchMs < quotaTtlMs);
  }

  // Warm quota cache asynchronously on startup unless disabled in tests
  if (overrides.autoWarmQuota !== false) {
    void refreshQuota({ force: false });
  }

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
        live: cachedLiveQuota || {
          available: false,
          source: 'agy_cli',
          reason: 'Loading quota...',
          fetchedAt: null,
          gemini: null,
          other: null,
        },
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

  const log = typeof overrides.log === 'function' ? overrides.log : () => {};
  const onRemoteReply =
    typeof overrides.onRemoteReply === 'function' ? overrides.onRemoteReply : () => {};

  function resolveLsConfig() {
    const dynamic =
      typeof overrides.getLsConfig === 'function' ? overrides.getLsConfig() || {} : {};
    const lsAddr = String(dynamic.lsAddress || process.env.ANTIGRAVITY_LS_ADDRESS || '').trim();
    const csrf = String(dynamic.csrfToken || process.env.ANTIGRAVITY_CSRF_TOKEN || '').trim();
    const agyOverride = String(dynamic.agyPath || '').trim();
    return {
      lsAddr,
      csrf,
      effectiveAgyBin: agyOverride || agyBin,
    };
  }

  function execAgyPrint(binPath, args, timeoutMs = 120_000) {
    if (typeof overrides.runAgyPrint === 'function') {
      return overrides.runAgyPrint(binPath, args);
    }
    return new Promise((resolve) => {
      execFile(
        binPath,
        args,
        {
          encoding: 'utf8',
          timeout: timeoutMs,
          maxBuffer: 4 * 1024 * 1024,
        },
        (err, stdout, stderr) => {
          const rawOut = String(stdout || '').trim();
          const rawErr = String(stderr || '').trim();
          let parsed = null;
          const jsonIdx = rawOut.indexOf('{');
          if (jsonIdx >= 0) {
            try {
              parsed = JSON.parse(rawOut.slice(jsonIdx));
            } catch {
              // Keep rawOut
            }
          }
          resolve({
            code: err ? err.code || 1 : 0,
            enoent: Boolean(err && err.code === 'ENOENT'),
            stdout: rawOut,
            stderr: rawErr,
            parsed,
            errorMessage: err ? err.message : '',
          });
        }
      );
    });
  }

  function buildAddDirArgs(cid) {
    const dirs = new Set();
    const uploadDir = path.join(paths.brainDir, cid, '.user_uploaded');
    if (fs.existsSync(uploadDir)) dirs.add(uploadDir);
    for (const r of getAllowedMediaRoots()) {
      if (r && r !== paths.brainDir && fs.existsSync(r)) {
        dirs.add(r);
        if (dirs.size >= 4) break;
      }
    }
    const args = [];
    for (const d of dirs) {
      args.push('--add-dir', d);
    }
    return args;
  }

  async function dispatchViaAgyCli(cid, promptText, convMeta) {
    const { effectiveAgyBin } = resolveLsConfig();
    const addDirArgs = buildAddDirArgs(cid);

    // 1. Try resuming the exact conversation ID directly in agy CLI
    const resumeArgs = [
      ...addDirArgs,
      '--conversation',
      cid,
      '--output-format',
      'json',
      `--print=${promptText}`,
    ];
    log(`[send] Dispatching via agy CLI (${effectiveAgyBin}) to conversation ${cid}`);
    const first = await execAgyPrint(effectiveAgyBin, resumeArgs);

    if (first.enoent) {
      log(`[send] agy CLI not found at "${effectiveAgyBin}"`);
      return {
        ok: false,
        status: 503,
        error: 'AGY_CLI_NOT_FOUND',
        message:
          '找不到 agy CLI，請確認主機已安裝 Antigravity CLI 或於設定指定 cyberPantheonRemote.agyPath。',
      };
    }

    if (first.code === 0 && first.parsed && first.parsed.status === 'SUCCESS') {
      const replyText = String(first.parsed.response || '').trim();
      if (replyText) {
        appendRelayMessage(cid, paths.brainDir, {
          role: 'assistant',
          text: replyText,
          deliveryMethod: 'agy_cli_resume',
        });
        onRemoteReply({ conversationId: cid, text: replyText, deliveryMethod: 'agy_cli_resume' });
      }
      return {
        ok: true,
        status: 200,
        conversationId: cid,
        delivered: true,
        deliveryMethod: 'agy_cli_resume',
        response: replyText,
      };
    }

    const combinedErr = `${first.parsed?.error || ''} ${first.stderr || ''} ${first.errorMessage || ''}`;
    const isTrajectoryMissing = /trajectory not found|not_found|not found/i.test(combinedErr);

    // 2. For IDE-managed conversations whose trajectory is not in CLI store, dispatch in same workspace
    //    with conversation title & latest context so the user's instruction actually executes cleanly.
    if (isTrajectoryMissing) {
      const recentMsgs = readRecentMessages(cid, paths.brainDir, 12)
        .filter((m) => !/^(GENERIC|SYSTEM_MESSAGE|CHECKPOINT)$/i.test(m.role))
        .slice(-3);
      const contextLines = recentMsgs
        .map((m) => `[${m.role}]: ${String(m.text || '').slice(0, 320)}`)
        .join('\n');
      const title = convMeta?.title || cid.slice(0, 8);
      const contextualPrompt = contextLines
        ? `[Mobile Remote instruction for conversation "${title}" (${cid})]\nRecent context:\n${contextLines}\n\nUser instruction:\n${promptText}`
        : `[Mobile Remote instruction for conversation "${title}" (${cid})]\n\n${promptText}`;

      const fallbackArgs = [
        ...addDirArgs,
        '--output-format',
        'json',
        `--print=${contextualPrompt}`,
      ];
      log(`[send] Conversation ${cid} not in CLI trajectory store; executing in workspace via agy CLI`);
      const second = await execAgyPrint(effectiveAgyBin, fallbackArgs);
      if (second.code === 0 && second.parsed && second.parsed.status === 'SUCCESS') {
        const replyText = String(second.parsed.response || '').trim();
        if (replyText) {
          appendRelayMessage(cid, paths.brainDir, {
            role: 'assistant',
            text: replyText,
            deliveryMethod: 'agy_cli_workspace',
          });
          onRemoteReply({
            conversationId: cid,
            text: replyText,
            deliveryMethod: 'agy_cli_workspace',
            cliConversationId: second.parsed.conversation_id || null,
          });
        }
        return {
          ok: true,
          status: 200,
          conversationId: cid,
          cliConversationId: second.parsed.conversation_id || null,
          delivered: true,
          deliveryMethod: 'agy_cli_workspace',
          response: replyText,
        };
      }
      const errDetail = String(
        second.parsed?.error || second.stderr || second.errorMessage || 'agy CLI execution failed'
      ).trim();
      log(`[send] agy CLI workspace dispatch failed: ${errDetail}`);
      return {
        ok: false,
        status: 502,
        error: 'AGY_CLI_SEND_FAILED',
        message: errDetail,
      };
    }

    const detail = String(
      first.parsed?.error || first.stderr || first.errorMessage || 'agy CLI execution failed'
    ).trim();
    log(`[send] agy CLI send failed: ${detail}`);
    return {
      ok: false,
      status: 502,
      error: 'AGY_CLI_SEND_FAILED',
      message: detail,
    };
  }

  async function sendConversationMessage(cid, promptText) {
    if (typeof overrides.onSend === 'function') {
      return overrides.onSend(cid, promptText);
    }

    const status = getStatus();
    const convMeta = status.conversations.find((c) => c.id === cid || c.id.startsWith(cid)) || null;
    const resolvedCid = convMeta ? convMeta.id : cid;

    // Tier 1: Dynamically check official ConversationService if LS address is exposed
    const { lsAddr, csrf } = resolveLsConfig();
    if (lsAddr) {
      try {
        const resp = await fetch(`http://${lsAddr}/product.v1.ConversationService/SendMessage`, {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            'Connect-Protocol-Version': '1',
            ...(csrf ? { 'x-antigravity-csrf-token': csrf } : {}),
          },
          body: JSON.stringify({
            conversationId: resolvedCid,
            text: promptText,
          }),
        });
        if (resp.ok) {
          log(`[send] Delivered via ConversationService (${lsAddr}) to ${resolvedCid}`);
          return {
            ok: true,
            status: 200,
            conversationId: resolvedCid,
            delivered: true,
            deliveryMethod: 'conversation_service',
          };
        }
        log(`[send] ConversationService returned HTTP ${resp.status}; falling back to agy CLI`);
      } catch (err) {
        log(`[send] ConversationService unreachable (${err?.message}); falling back to agy CLI`);
      }
    }

    // Record user's mobile message immediately in relay log so Chat UI shows it right away
    appendRelayMessage(resolvedCid, paths.brainDir, {
      role: 'user',
      text: promptText,
      deliveryMethod: 'agy_cli',
    });

    // Tier 2: Official agy CLI execution (works in Extension Host with zero LS env vars).
    // Wait up to waitMs for fast replies; if still running, return 202 accepted and push reply via WS when done!
    const waitMs = typeof overrides.agySyncWaitMs === 'number' ? overrides.agySyncWaitMs : 3500;
    const execPromise = dispatchViaAgyCli(resolvedCid, promptText, convMeta);

    if (waitMs <= 0) {
      return execPromise;
    }

    const raceResult = await Promise.race([
      execPromise.then((res) => ({ settled: true, res })),
      new Promise((resolve) => setTimeout(() => resolve({ settled: false }), waitMs)),
    ]);

    if (raceResult.settled) {
      return raceResult.res;
    }

    // Still running in background; keep promise handled and let WS push completion
    execPromise.catch((err) => {
      log(`[send] Background agy CLI error: ${err?.message || err}`);
    });
    return {
      ok: true,
      status: 202,
      conversationId: resolvedCid,
      delivered: true,
      pending: true,
      deliveryMethod: 'agy_cli',
      message: '已送出至 Antigravity CLI 執行中，回覆完成後將自動顯示。',
    };
  }

  function getAllowedMediaRoots() {
    const roots = new Set();
    if (paths.brainDir) roots.add(paths.brainDir);
    if (Array.isArray(overrides.allowedMediaRoots)) {
      for (const r of overrides.allowedMediaRoots) {
        if (typeof r === 'string' && r.trim()) roots.add(r.trim());
      }
    }
    if (typeof overrides.getAllowedMediaRoots === 'function') {
      try {
        const dyn = overrides.getAllowedMediaRoots();
        if (Array.isArray(dyn)) {
          for (const r of dyn) {
            if (typeof r === 'string' && r.trim()) roots.add(r.trim());
          }
        }
      } catch {
        // Ignore dynamic root provider errors
      }
    }
    // Also allow workspace roots present in known Antigravity conversations
    try {
      const rows = querySummariesRows(paths.dbPath);
      for (const r of rows) {
        if (!r.workspace_uris) continue;
        try {
          const parsed = JSON.parse(r.workspace_uris);
          const list = Array.isArray(parsed) ? parsed : [parsed];
          for (const u of list) {
            if (typeof u !== 'string' || !u.trim()) continue;
            let p = u.trim();
            if (p.startsWith('file://')) {
              try {
                p = decodeURIComponent(new URL(p).pathname);
              } catch {
                p = p.replace(/^file:\/\//, '');
              }
            }
            if (p.startsWith('/')) roots.add(p);
          }
        } catch {
          // Ignore malformed workspace_uris
        }
      }
    } catch {
      // Ignore DB read issues
    }
    return Array.from(roots);
  }

  function getRecentRelayEntries(limit = 20) {
    const titleByCid = new Map();
    try {
      const rows = querySummariesRows(paths.dbPath);
      for (const r of rows) {
        const id = String(r.conversation_id || '');
        if (id) {
          titleByCid.set(id, (r.title || r.agent_name || `Conversation ${id.slice(0, 8)}`).trim());
        }
      }
    } catch {
      // Ignore DB lookup errors
    }

    const entries = [];
    if (!fs.existsSync(paths.brainDir)) return entries;

    let dirs = [];
    try {
      dirs = fs.readdirSync(paths.brainDir, { withFileTypes: true });
    } catch {
      return entries;
    }

    for (const d of dirs) {
      if (!d.isDirectory()) continue;
      const cid = d.name;
      const relayMsgs = readRelayMessages(cid, paths.brainDir);
      if (relayMsgs.length === 0) continue;
      const title = titleByCid.get(cid) || `Conversation ${cid.slice(0, 8)}`;
      for (const m of relayMsgs) {
        entries.push({
          conversationId: cid,
          shortId: cid.slice(0, 8),
          title,
          role: m.role,
          text: m.text,
          timestamp: m.timestamp || null,
        });
      }
    }

    entries.sort((a, b) => {
      const ta = a.timestamp ? Date.parse(a.timestamp) : 0;
      const tb = b.timestamp ? Date.parse(b.timestamp) : 0;
      return (Number.isFinite(tb) ? tb : 0) - (Number.isFinite(ta) ? ta : 0);
    });

    return entries.slice(0, Math.max(1, limit));
  }

  return {
    brainDir: paths.brainDir,
    getStatus,
    getConversationDetail,
    getRecentRelayEntries,
    sendConversationMessage,
    refreshQuota,
    hasFreshQuota,
    getAllowedMediaRoots,
  };
}

module.exports = {
  createAntigravityStore,
  resolveDataPaths,
  parseAgyUsagePayload,
  resolveAgyBinary,
  extractImageRefsFromText,
  extractMetadataTimestamp,
  cleanUserMessageText,
};
