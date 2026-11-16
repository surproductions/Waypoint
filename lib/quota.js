'use strict';
/*
 * Flight-data quotas: keep the free (or paid) AirLabs and AeroDataBox plans from running out
 * by surprise.
 * - Monthly quota per service (admin setting): live lookups pause at 100% until the 1st;
 *   saved (cached) results keep working. The admin's bell gets a note at 70%, 90% and 100%.
 * - Daily live lookups per person (admin setting, 0 = off): a request that needed fresh data
 *   counts as one lookup; past the limit that person gets saved results only until tomorrow.
 *   The admin has no daily limit.
 * Every request runs inside an AsyncLocalStorage context (see server.js), so gate() knows
 * who asked without touching each route.
 * Upstash: cfg:quota { airlabs, adb, daily }, qw:<service>:<YYYY-MM> (warned level),
 * lk:<accountId>:<YYYY-MM-DD> (lookups today).
 */
const { AsyncLocalStorage } = require('async_hooks');
const store = require('./store');

const als = new AsyncLocalStorage();
const DEFAULTS = { airlabs: 1000, adb: 600, fa: 300, serpapi: 250, daily: 30 };
const NAMES = { airlabs: 'AirLabs', adb: 'AeroDataBox', fa: 'FlightAware', serpapi: 'SerpApi (Google Flights)' };
const CFG = 'cfg:quota';

let cfg = {};
const ready = store.get(CFG).then(v => { cfg = v || {}; }).catch(() => {});
const settings = () => ({ ...DEFAULTS, ...cfg });

async function setSettings(patch = {}) {
  await ready;
  const next = { ...cfg };
  for (const k of Object.keys(DEFAULTS)) {
    if (patch[k] === undefined) continue;
    const n = Math.round(Number(patch[k]));
    if (!Number.isFinite(n) || n < 0 || n > 10000000) throw Object.assign(new Error('Enter a number (0 or more).'), { status: 400 });
    next[k] = n;
  }
  cfg = next;
  await store.set(CFG, cfg, 10 * 365 * 86400);
  warned.clear();
  return settings();
}

class QuotaError extends Error {
  constructor(message, kind) { super(message); this.status = 429; this.quota = kind; }
}
const refillDay = () => {
  const t = new Date();
  return new Date(Date.UTC(t.getUTCFullYear(), t.getUTCMonth() + 1, 1))
    .toLocaleDateString('en-US', { month: 'long', day: 'numeric', timeZone: 'UTC' });
};
const MONTHLY_MSG = () => `Live flight lookups are paused until ${refillDay()} because this month's flight data is used up. Saved results, your flights on Home and everything else still work.`;
const DAILY_MSG = n => `You've used today's ${n} live flight lookups. Saved results still show; you get more tomorrow.`;

// This month's count per service, read from the shared counter now and then and kept up to date here.
let keyFor = () => '';
const used = new Map(); // service -> { n, t, m }
// Counts are per key (store.usageKey), so a new key starts at 0; k remembers which key a count is for.
const keyTag = service => { const k = keyFor(service) || ''; return k ? k.slice(-6) : ''; };
async function usedNow(service) {
  const m = store.month(), k = keyTag(service);
  const hit = used.get(service);
  if (hit && hit.m === m && hit.k === k && Date.now() - hit.t < 60e3) return hit.n;
  const fromStore = (await store.usage(service, keyFor(service)).catch(() => null)) || 0;
  // Counts made here may not have reached the shared counter yet, so never go backwards (same key only).
  const now = used.get(service);
  const n = now && now.m === m && now.k === k ? Math.max(fromStore, now.n) : fromStore;
  used.set(service, { n, t: Date.now(), m, k });
  return n;
}

// The admin's "Reset count" (e.g. the provider reset the key, or the plan changed): this month's count
// for the current key goes back to 0, and the 70/90/100% notes can come again.
async function reset(service) {
  if (!NAMES[service]) throw Object.assign(new Error('Unknown service.'), { status: 400 });
  await store.resetUsage(service, keyFor(service));
  used.delete(service);
  const qk = `qw:${service}:${store.month()}`;
  warned.delete(qk);
  await store.del(qk).catch(() => {});
}

// Bell notes for the admin at 70%, 90% and 100% (once each per month).
const warned = new Map();
let notify = null;
// One check at a time per service, so two requests never send the same note twice.
const warnQueue = new Map();
function checkWarn(service, n) {
  const next = (warnQueue.get(service) || Promise.resolve()).then(() => warnOnce(service, n)).catch(() => {});
  warnQueue.set(service, next);
  return next;
}
async function warnOnce(service, n) {
  const q = settings()[service];
  if (!q || !notify) return;
  const level = n >= q ? 100 : n >= q * 0.9 ? 90 : n >= q * 0.7 ? 70 : 0;
  if (!level) return;
  const k = `qw:${service}:${store.month()}`;
  const before = warned.has(k) ? warned.get(k) : ((await store.get(k).catch(() => 0)) || 0);
  if (level <= before) { warned.set(k, before); return; }
  warned.set(k, level);
  await store.set(k, level, 40 * 86400).catch(() => {});
  const name = NAMES[service];
  await notify({
    title: level === 100 ? `${name}: this month's limit is used up` : `${name}: ${level}% of this month's limit used`,
    body: level === 100
      ? `Live lookups that need ${name} are paused until ${refillDay()}. Raise the limit in Settings → Flight data limits if you upgraded your plan.`
      : `${n} of ${q} used. Consider upgrading the plan, or lower the daily lookups per person in Settings → Flight data limits.`,
    url: '/?tab=settings',
  }).catch(() => {});
}

// Called before every AirLabs / AeroDataBox request. Throws QuotaError to stop it.
async function gate(service, apiKey) {
  const ctx = als.getStore();
  if (ctx?.dailyFull) { ctx.blocked = DAILY_MSG(settings().daily); throw new QuotaError(ctx.blocked, 'daily'); }
  const q = settings()[service];
  await usedNow(service);
  // Read and bump in one step (no await in between), so parallel requests can't both slip in.
  const n = used.get(service).n;
  if (q && n >= q) {
    if (ctx) { ctx.blocked = MONTHLY_MSG(); (ctx.full = ctx.full || new Set()).add(service); }
    checkWarn(service, n);
    throw new QuotaError(MONTHLY_MSG(), 'monthly');
  }
  store.countRequest(service, apiKey);
  used.set(service, { ...used.get(service), n: n + 1 });
  if (ctx) ctx.live++;
  checkWarn(service, n + 1);
}

// A service told us its own limit is used up (its count can differ from ours).
function providerFull(service) {
  const q = settings()[service];
  if (q) used.set(service, { n: Math.max(q, used.get(service)?.n || 0), t: Date.now(), m: store.month(), k: keyTag(service) });
  const ctx = als.getStore();
  if (ctx) { ctx.blocked = MONTHLY_MSG(); (ctx.full = ctx.full || new Set()).add(service); }
  return new QuotaError(MONTHLY_MSG(), 'monthly');
}

// Is there any of this month's limit left for a service? (Used to pick a backup before trying.)
async function available(service) {
  const q = settings()[service];
  if (!q) return true;
  return (await usedNow(service)) < q;
}
// This request was stopped by a service's monthly limit (not the person's daily one).
const hitMonthly = service => Boolean(als.getStore()?.full?.has(service));
// A backup answered after all: don't tell the app lookups were paused.
function clearBlocked() {
  const ctx = als.getStore();
  if (ctx && !ctx.dailyFull) ctx.blocked = null;
}

/* ---------- daily lookups per person ---------- */
const today = () => new Date().toISOString().slice(0, 10);
const dayKey = id => `lk:${id}:${today()}`;
const daily = new Map();
async function lookupsToday(id) {
  const k = dayKey(id);
  if (daily.has(k)) return daily.get(k);
  const n = (await store.get(k).catch(() => 0)) || 0;
  daily.set(k, n);
  return n;
}
async function countLookup(id) {
  const k = dayKey(id);
  const n = (await lookupsToday(id)) + 1;
  daily.set(k, n);
  if (daily.size > 2000) for (const key of daily.keys()) if (!key.endsWith(today())) daily.delete(key);
  await store.set(k, n, 2 * 86400).catch(() => {});
}

// Start a request's context. Lookups (search, flight, boards) by people other than the admin
// count toward the daily limit; past it, only saved results are served.
async function begin(user, admin, lookup) {
  const ctx = { user, admin, lookup, live: 0, blocked: null, dailyFull: false };
  const lim = settings().daily;
  if (lookup && user && !admin && lim && (await lookupsToday(user)) >= lim) ctx.dailyFull = true;
  return ctx;
}
async function end(ctx) {
  if (ctx.lookup && ctx.user && !ctx.admin && ctx.live > 0) await countLookup(ctx.user).catch(() => {});
}

// What the app shows: paused services for everyone; percentages for the admin; your lookups today.
async function status(user, admin) {
  const s = settings();
  // When each count starts again: monthly limits on the 1st, daily lookups at midnight (both UTC, like the counters).
  const t = new Date();
  const resets = {
    month: Date.UTC(t.getUTCFullYear(), t.getUTCMonth() + 1, 1),
    day: Date.UTC(t.getUTCFullYear(), t.getUTCMonth(), t.getUTCDate() + 1),
  };
  const out = { paused: [], refill: refillDay(), resets, now: Date.now(), daily: s.daily ? { limit: s.daily, used: user ? await lookupsToday(user) : 0 } : null };
  for (const service of Object.keys(NAMES)) {
    // The admin sees every service, so a limit can be set before its key is added.
    if (!keyFor(service)) {
      if (admin) (out.services = out.services || []).push({ id: service, name: NAMES[service], used: 0, limit: s[service], noKey: true });
      continue;
    }
    const n = await usedNow(service);
    if (s[service] && n >= s[service]) out.paused.push(NAMES[service]);
    if (admin) (out.services = out.services || []).push({ id: service, name: NAMES[service], used: n, limit: s[service] });
  }
  // Services still answering when another one is used up (backups).
  const left = [];
  for (const service of ['fa', 'adb', 'serpapi']) {
    if (keyFor(service) && !(s[service] && (await usedNow(service)) >= s[service])) left.push(service === 'serpapi' ? 'Google Flights' : NAMES[service]);
  }
  out.backups = out.paused.length ? left : [];
  if (admin) out.settings = s;
  return out;
}

module.exports = {
  lookupsToday, reset, available, hitMonthly, clearBlocked,
  als, gate, providerFull, begin, end, status, settings, setSettings, QuotaError, ready,
  setKeyLookup: fn => { keyFor = fn; }, onWarn: fn => { notify = fn; },
};
