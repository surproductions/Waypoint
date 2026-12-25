'use strict';
/*
 * "I'm listing on this flight" (Dec 2026): someone taps it on a flight they plan to try standby on, and everyone
 * else listing on that flight sees how many other Waypoint users are (a count only, never who). Kept in Upstash
 * ls:<flight>:<date> = { ids, exp } as hashed account ids (hashed per flight, so one person can't be followed
 * from flight to flight), gone 2 hours after the flight leaves. Nothing about loads is kept here.
 */
const crypto = require('crypto');
const store = require('./store');

const mem = new Map(); // key -> { ids, exp }, so it also works without Upstash
const FLIGHT = /^[A-Z0-9]{2}\d{1,4}[A-Z]?$/;
const DATE = /^\d{4}-\d{2}-\d{2}$/;

const keyOf = (flight, date) => `ls:${flight}:${date}`;
const tokenOf = (uid, flight, date) => crypto.createHash('sha256')
  .update(`wp-listing|${uid}|${flight}|${date}`).digest('base64url').slice(0, 16);

function clean(flight, date) {
  const f = String(flight || '').toUpperCase().replace(/\s+/g, '');
  const d = String(date || '');
  // A real day on the calendar: JavaScript reads "2026-02-30" as March 2.
  const real = DATE.test(d) && !Number.isNaN(Date.parse(d)) && new Date(`${d}T00:00:00Z`).toISOString().slice(0, 10) === d;
  if (!FLIGHT.test(f) || !real) throw Object.assign(new Error('Pick a real flight and date.'), { status: 400 });
  const t = Date.parse(`${d}T12:00:00Z`);
  if (!(t > Date.now() - 2 * 86400e3 && t < Date.now() + 340 * 86400e3)) {
    throw Object.assign(new Error('That date is out of range.'), { status: 400 });
  }
  return { f, d };
}

async function read(key) {
  const m = mem.get(key);
  if (m && m.exp > Date.now()) return m;
  const v = await store.need(key);
  if (v && v.exp > Date.now() && Array.isArray(v.ids)) { mem.set(key, v); return v; }
  mem.delete(key);
  return { ids: [], exp: 0 };
}

// list: [[flight, date], …] → { "DL326|2026-12-09": { mine, others } }
async function counts(uid, list) {
  const out = {};
  for (const [flight, date] of list.slice(0, 20)) {
    let c;
    try { c = clean(flight, date); } catch { continue; }
    const v = await read(keyOf(c.f, c.d));
    const mine = v.ids.includes(tokenOf(uid, c.f, c.d));
    out[`${c.f}|${c.d}`] = { mine, others: Math.max(0, v.ids.length - (mine ? 1 : 0)) };
  }
  return out;
}

async function set(uid, { flight, date, depAbs, on } = {}) {
  const { f, d } = clean(flight, date);
  const key = keyOf(f, d);
  const v = await read(key);
  const me = tokenOf(uid, f, d);
  const ids = v.ids.filter(x => x !== me);
  if (on) ids.push(me);
  // Gone 2 hours after departure (or at the end of the next day when the time isn't known).
  const dep = Number(depAbs);
  const near = Number.isFinite(dep) && Math.abs(dep - Date.parse(`${d}T12:00:00Z`)) < 36 * 3600e3;
  const exp = near ? dep + 2 * 3600e3 : Date.parse(`${d}T23:59:00Z`) + 86400e3;
  const next = { ids: ids.slice(-200), exp: Math.max(exp, v.exp || 0) };
  if (!next.ids.length || next.exp <= Date.now()) {
    mem.delete(key);
    await store.del(key);
  } else {
    mem.set(key, next);
    await store.set(key, next, Math.max(60, (next.exp - Date.now()) / 1000));
  }
  const mine = Boolean(on) && next.exp > Date.now();
  return { mine, others: Math.max(0, (next.exp > Date.now() ? next.ids.length : 0) - (mine ? 1 : 0)) };
}

module.exports = { counts, set };
