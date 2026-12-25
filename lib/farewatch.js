'use strict';
/*
 * Fare watch: for flights someone might buy a backup ticket on. After "Check live price", tapping
 * "Alert me if it drops" saves a watch; the 10-minute alerts run checks each watch about once a
 * day (live price, shared 45-minute cache) and tells the person when it drops by $10 or more, or
 * reaches their target. At most 5 per person; watches end after the flight date.
 * Upstash fw:all = { [accountId]: [watch] } (one small entry for everyone).
 */
const crypto = require('crypto');
const store = require('./store');

const KEY = 'fw:all';
const MAX = 5;
const EVERY_MS = 20 * 3600e3;
const PER_RUN = 15; // spread the searches out
const mem = new Map();
let lock = Promise.resolve();

const load = () => store.recall(mem, KEY, KEY, () => ({}));
function change(fn) {
  lock = lock.catch(() => {}).then(async () => {
    const a = await load();
    const out = await fn(a);
    await store.set(KEY, a, 400 * 86400).catch(() => {});
    return out;
  });
  return lock;
}
const strip = w => ({ id: w.id, dep: w.dep, arr: w.arr, date: w.date, flights: w.flights, target: w.target, last: w.last, low: w.low, lastAt: w.lastAt, created: w.created });

async function list(uid) { return ((await load())[uid] || []).map(strip); }

async function add(uid, { dep, arr, date, flights, last, target, subscription }) {
  // A real day on the calendar ("2026-02-30" reads as March 2), and not one that has gone by.
  const real = /^\d{4}-\d{2}-\d{2}$/.test(date) && !Number.isNaN(Date.parse(date)) && new Date(`${date}T00:00:00Z`).toISOString().slice(0, 10) === date;
  if (!/^[A-Z]{3}$/.test(dep) || !/^[A-Z]{3}$/.test(arr) || !real) throw Object.assign(new Error('Missing route or date.'), { status: 400 });
  if (date < new Date(Date.now() - 86400e3).toISOString().slice(0, 10)) throw Object.assign(new Error('That flight has already gone.'), { status: 400 });
  return change(a => {
    const mine = a[uid] || [];
    const same = mine.find(w => w.dep === dep && w.arr === arr && w.date === date && w.flights.join() === flights.join());
    if (same) { same.target = target ?? same.target; if (subscription?.endpoint) same.sub = subscription; return mine.map(strip); }
    if (mine.length >= MAX) throw Object.assign(new Error(`You can watch up to ${MAX} prices. Remove one in Settings → Ticket price alerts.`), { status: 400 });
    const price = Number(last) || null;
    mine.push({ id: crypto.randomBytes(6).toString('base64url'), dep, arr, date, flights: flights.slice(0, 4),
      target: Number(target) || null, last: price, low: price, lastAt: Date.now(), created: Date.now(),
      sub: subscription?.endpoint ? subscription : null });
    a[uid] = mine;
    return mine.map(strip);
  });
}

async function remove(uid, id) {
  return change(a => { a[uid] = (a[uid] || []).filter(w => w.id !== id); if (!a[uid].length) delete a[uid]; return (a[uid] || []).map(strip); });
}

// priceOf(watch) → number | null; onDrop(uid, watch, price, before) sends the alert.
async function run(priceOf, onDrop) {
  const a = await load();
  const today = new Date().toISOString().slice(0, 10);
  const due = [];
  for (const [uid, ws] of Object.entries(a)) {
    for (const w of ws) if (w.date >= today && Date.now() - (w.lastAt || 0) >= EVERY_MS) due.push([uid, w]);
  }
  let checked = 0, dropped = 0;
  for (const [uid, w] of due.slice(0, PER_RUN)) {
    let price;
    try { price = await priceOf(w); } catch (e) { if (e.quota) break; continue; }
    checked++;
    w.lastAt = Date.now();
    if (price == null) continue;
    const before = w.last;
    const hitTarget = w.target && price <= w.target && !(before != null && before <= w.target);
    if ((before != null && price <= before - 10) || hitTarget) { dropped++; await onDrop(uid, w, price, before).catch(() => {}); }
    w.last = price;
    w.low = w.low == null ? price : Math.min(w.low, price);
  }
  // Drop watches for flights that have gone.
  await change(x => { for (const uid of Object.keys(x)) { x[uid] = x[uid].filter(w => w.date >= today); if (!x[uid].length) delete x[uid]; } });
  return { due: due.length, checked, dropped };
}

async function purge(uid) { return change(a => { delete a[uid]; }); }

module.exports = { list, add, remove, run, purge, MAX };
