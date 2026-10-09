'use strict';
/*
 * Claude credits: each person gets a monthly allowance for trip plans written by Claude,
 * so the admin's Claude bill stays predictable. 1 credit = 1 cent of what Claude actually
 * charged (from the token counts it returns). When someone runs out, the trip planner uses
 * the free built-in guide until the 1st of next month (UTC). The admin is not limited.
 * Upstash: cr:<accountId>:<YYYY-MM> { used, plans }, cfg:credits { monthly }.
 */
const store = require('./store');

const DEFAULT_MONTHLY = Number(process.env.CLAUDE_MONTHLY_CREDITS) || 50;
// claude-opus-5-5 list prices, dollars per million tokens.
const PRICE = { input: 4, output: 20 };
const CFG = 'cfg:credits';

let cfg = {};
const ready = store.get(CFG).then(v => { cfg = v || {}; }).catch(() => {});
const monthly = () => (Number.isFinite(cfg.monthly) ? cfg.monthly : DEFAULT_MONTHLY);

async function setMonthly(n) {
  await ready;
  const v = Math.max(0, Math.min(10000, Math.round(Number(n))));
  if (!Number.isFinite(v)) throw new Error('Enter a number of credits.');
  cfg = { ...cfg, monthly: v };
  await store.set(CFG, cfg, 10 * 365 * 86400);
  return { monthly: v };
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
  const limit = monthly();
  return { limit, used: r.used, left: admin ? null : Math.max(0, limit - r.used), plans: r.plans, resets: resets(), unlimited: Boolean(admin) };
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

module.exports = { status, spend, cost, monthly, setMonthly, ready };
