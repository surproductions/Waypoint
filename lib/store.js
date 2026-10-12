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

// Values are gzipped so big route lists fit comfortably in the free plan.
async function get(key) {
  if (!enabled) return undefined;
  try {
    const v = await cmd(['GET', PREFIX + key]);
    if (v == null) return undefined;
    return JSON.parse(zlib.gunzipSync(Buffer.from(v, 'base64')).toString());
  } catch {
    return undefined;
  }
}

async function set(key, value, ttlSec) {
  if (!enabled) return;
  try {
    const packed = zlib.gzipSync(JSON.stringify(value)).toString('base64');
    await cmd(['SET', PREFIX + key, packed, 'EX', String(Math.max(1, Math.round(ttlSec)))]);
  } catch (e) {
    console.warn('Shared cache write failed:', e.message);
  }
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
  try { await cmd(['DEL', PREFIX + key]); } catch {}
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

module.exports = { enabled, get, set, del, clear, dropMatching, countRequest, usage, resetUsage, month };
