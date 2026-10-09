'use strict';
/*
 * Claude credits: each person gets a monthly allowance for trip plans written by Claude,
 * so the admin's Claude bill stays predictable. 1 credit = 1 cent of what Claude actually
 * charged (from the token counts it returns). When someone runs out, the trip planner uses
 * the free built-in guide until the 1st of next month (UTC). The admin has a separate limit
 * that only the admin sets (blank = no limit).
 * Upstash: cr:<accountId>:<YYYY-MM> { used, plans }, cfg:credits { monthly, admin }.
 */
const store = require('./store');

const DEFAULT_MONTHLY = Number(process.env.CLAUDE_MONTHLY_CREDITS) || 50;
// claude-opus-5-5 list prices, dollars per million tokens.
const PRICE = { input: 4, output: 20 };
const CFG = 'cfg:credits';

let cfg = {};
const ready = store.get(CFG).then(v => { cfg = v || {}; }).catch(() => {});
const monthly = () => (Number.isFinite(cfg.monthly) ? cfg.monthly : DEFAULT_MONTHLY);

// The admin's own limit: a number, or null for no limit.
const adminMonthly = () => (Number.isFinite(cfg.admin) ? cfg.admin : null);
const settings = () => ({ monthly: monthly(), admin: adminMonthly() });

// patch: { monthly?, admin? } (admin: '' or null = no limit).
async function setLimits(patch = {}) {
  await ready;
  const num = n => {
    const v = Math.round(Number(n));
    if (!Number.isFinite(v) || v < 0) throw new Error('Enter a number of credits (0 or more).');
    return Math.min(100000, v);
  };
  const next = { ...cfg };
  if (patch.monthly !== undefined) next.monthly = num(patch.monthly);
  if (patch.admin !== undefined) {
    if (patch.admin === '' || patch.admin === null) delete next.admin;
    else next.admin = num(patch.admin);
  }
  cfg = next;
  await store.set(CFG, cfg, 10 * 365 * 86400);
  return settings();
}

const month = (t = new Date()) => `${t.getUTCFullYear()}-${String(t.getUTCMonth() + 1).padStart(2, '0')}`;
const resets = (t = new Date()) => new Date(Date.UTC(t.getUTCFullYear(), t.getUTCMonth() + 1, 1)).toISOString().slice(0, 10);
const key = id => `cr:${id}:${month()}`;
const mem = new Map();

async function read(id) {
  const k = key(id);
  if (mem.has(k)) return mem.get(k);
  const v = (await store.get(k).catch(() => null)) || { used: 0, plans: 0 };
  mem.set(k, v);
  return v;
}

// What a person has: { limit, used, left, plans, resets, unlimited }.
async function status(id, admin = false) {
  await ready;
  const r = await read(id);
  const limit = admin ? adminMonthly() : monthly();
  const unlimited = limit == null;
  return { limit, used: r.used, left: unlimited ? null : Math.max(0, limit - r.used), plans: r.plans, resets: resets(), unlimited, admin: Boolean(admin) };
}

// Credits for one Claude reply, from its usage numbers (at least 1).
const cost = usage => Math.max(1, Math.ceil(((usage?.input_tokens || 0) * PRICE.input + (usage?.output_tokens || 0) * PRICE.output) / 1e6 * 100));

let lock = Promise.resolve();
function spend(id, credits) {
  lock = lock.catch(() => {}).then(async () => {
    const r = await read(id);
    const next = { used: r.used + credits, plans: r.plans + 1 };
    mem.set(key(id), next);
    await store.set(key(id), next, 40 * 86400).catch(() => {});
  });
  return lock;
}

module.exports = { status, spend, cost, monthly, adminMonthly, settings, setLimits, ready };
