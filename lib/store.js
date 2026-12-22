'use strict';
/*
 * Optional persistent cache on Upstash Redis (free plan), so saved lookups
 * survive Render's free plan going to sleep. Set UPSTASH_REDIS_REST_URL and
 * UPSTASH_REDIS_REST_TOKEN on Render to turn it on. Without them everything
 * still works, using memory only.
 */
const zlib = require('zlib');
const crypto = require('crypto');

const URL_ = (process.env.UPSTASH_REDIS_REST_URL || '').trim();
const TOKEN = (process.env.UPSTASH_REDIS_REST_TOKEN || '').trim();
const enabled = Boolean(URL_ && TOKEN);
const PREFIX = 'wp:';

async function cmd(args) {
  const res = await fetch(URL_, {
    method: 'POST',
    headers: { Authorization: `Bearer ${TOKEN}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(args),
    signal: AbortSignal.timeout(8000),
  });
  const data = await res.json();
  if (data.error) throw new Error(data.error);
  return data.result;
}

const pause = ms => new Promise(r => setTimeout(r, ms));

// Values are gzipped so big route lists fit comfortably in the free plan.
async function fetchValue(key) {
  const v = await cmd(['GET', PREFIX + key]);
  if (v == null) return undefined;
  return JSON.parse(zlib.gunzipSync(Buffer.from(v, 'base64')).toString());
}

// For saved lookups, which can always be fetched again: a failed read counts as "nothing saved".
// Never use this for anything people or the admin saved (see need).
async function get(key) {
  if (!enabled) return undefined;
  try { return await fetchValue(key); } catch { return undefined; }
}

/*
 * For everything people and the admin saved (accounts, trips, the bell, settings, keys…). A failed read is not
 * "nothing saved": every change reads a list, edits it and writes it back, so one hiccup as the server woke up could
 * replace every account with an empty list (Dec 2026). Tried twice, then it throws and nothing is written.
 */
class StoreError extends Error {
  constructor() { super("Waypoint can't reach its saved data right now. Try again in a moment."); this.status = 503; this.store = true; }
}
async function need(key) {
  if (!enabled) return undefined;
  for (let i = 0; ; i++) {
    try { return await fetchValue(key); } catch (e) {
      if (i >= 1) { console.warn('Saved data read failed:', e.message); throw new StoreError(); }
      await pause(250);
    }
  }
}
// need() with a copy kept in `mem` (a Map). A change made while the read was under way wins over what it read.
async function recall(mem, memKey, key, fallback) {
  if (mem.has(memKey)) return mem.get(memKey);
  const v = await need(key);
  if (mem.has(memKey)) return mem.get(memKey);
  const out = v === undefined ? fallback() : v;
  mem.set(memKey, out);
  return out;
}
// Settings read once at start. `ready` settles after the first try; when that failed it keeps trying in the
// background. Await sure() before changing them: it throws rather than let a save replace settings never read.
function config(key, apply) {
  let loaded = false;
  let going = null;
  const load = () => {
    if (loaded) return Promise.resolve();
    if (!going) going = need(key).then(v => { if (!loaded) { loaded = true; return apply(v); } }).finally(() => { going = null; });
    return going;
  };
  const again = () => load().catch(() => { setTimeout(again, 15e3).unref(); });
  return { ready: again(), sure: load };
}

// Writes to one key go out in order, and a failed one is tried once more.
const writes = new Map();
function inOrder(key, fn) {
  const next = (writes.get(key) || Promise.resolve()).then(fn, fn);
  writes.set(key, next);
  next.catch(() => {}).finally(() => { if (writes.get(key) === next) writes.delete(key); });
  return next;
}
async function set(key, value, ttlSec) {
  if (!enabled) return;
  const packed = zlib.gzipSync(JSON.stringify(value)).toString('base64');
  await inOrder(key, async () => {
    for (let i = 0; ; i++) {
      try {
        await cmd(['SET', PREFIX + key, packed, 'EX', String(Math.max(1, Math.round(ttlSec)))]);
        return;
      } catch (e) {
        if (i >= 1) { console.warn('Shared cache write failed:', e.message); return; }
        await pause(250);
      }
    }
  });
}

async function clear() {
  if (!enabled) return 0;
  let cursor = '0';
  let removed = 0;
  do {
    const [next, keys] = await cmd(['SCAN', cursor, 'MATCH', PREFIX + 'c:*', 'COUNT', '200']);
    cursor = next;
    if (keys.length) removed += await cmd(['DEL', ...keys]);
  } while (cursor !== '0');
  return removed;
}

async function del(key) {
  if (!enabled) return;
  await inOrder(key, async () => {
    for (let i = 0; i < 2; i++) {
      try { await cmd(['DEL', PREFIX + key]); return; } catch { await pause(250); }
    }
  });
}

// Delete every key matching a pattern (e.g. 'grp:*').
async function dropMatching(pattern) {
  if (!enabled) return 0;
  let cursor = '0';
  let removed = 0;
  do {
    const [next, keys] = await cmd(['SCAN', cursor, 'MATCH', PREFIX + pattern, 'COUNT', '200']);
    cursor = next;
    if (keys.length) removed += await cmd(['DEL', ...keys]);
  } while (cursor !== '0');
  return removed;
}

/* ---------- monthly usage per API key ---------- */
const memUsage = new Map();
const month = () => new Date().toISOString().slice(0, 7);
const keyId = apiKey => crypto.createHash('sha256').update(apiKey).digest('hex').slice(0, 16);
const usageKey = (provider, apiKey) => `u:${provider}:${month()}:${keyId(apiKey)}`;

function countRequest(provider, apiKey) {
  if (!apiKey) return;
  const k = usageKey(provider, apiKey);
  memUsage.set(k, (memUsage.get(k) || 0) + 1);
  if (enabled) {
    cmd(['INCR', PREFIX + k])
      .then(() => cmd(['EXPIRE', PREFIX + k, String(40 * 86400)]))
      .catch(() => {});
  }
}

// Start this month's count for a key over (the admin's "Reset count").
async function resetUsage(provider, apiKey) {
  if (!apiKey) return;
  const k = usageKey(provider, apiKey);
  memUsage.delete(k);
  if (enabled) await cmd(['DEL', PREFIX + k]).catch(() => {});
}

async function usage(provider, apiKey) {
  if (!apiKey) return null;
  const k = usageKey(provider, apiKey);
  if (enabled) {
    try {
      const v = await cmd(['GET', PREFIX + k]);
      return Number(v) || 0;
    } catch {}
  }
  return memUsage.get(k) || 0;
}

module.exports = { enabled, get, need, recall, config, StoreError, set, del, clear, dropMatching, countRequest, usage, resetUsage, month };
