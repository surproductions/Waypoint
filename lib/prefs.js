'use strict';
/*
 * Small per-account preferences the server needs to know (Upstash pf:<accountId>). For now only the
 * time format, so notifications are written the way that person reads times everywhere else:
 * clock '12' (default, "1:05 PM") or '24' ("13:05"). Flight data itself always stays "HH:MM".
 * Also homeAirport / homeAirline (search defaults), so setting them on one device sets them everywhere.
 */
const store = require('./store');

const cache = new Map();
async function get(uid) {
  if (!uid) return {};
  if (cache.has(uid)) return cache.get(uid);
  const v = (await store.get('pf:' + uid).catch(() => null)) || {};
  cache.set(uid, v);
  return v;
}
async function set(uid, patch = {}) {
  const next = { ...(await get(uid)) };
  if (patch.clock !== undefined) {
    if (!['12', '24'].includes(patch.clock)) throw Object.assign(new Error('Pick 12-hour or 24-hour.'), { status: 400 });
    next.clock = patch.clock;
  }
  // Home airport and usual airline: the defaults for searches, shared by the website and the iPhone app.
  if (patch.homeAirport !== undefined) {
    const a = String(patch.homeAirport || '').toUpperCase();
    if (a && !/^[A-Z]{3}$/.test(a)) throw Object.assign(new Error('Use a 3-letter airport code.'), { status: 400 });
    next.homeAirport = a;
  }
  if (patch.homeAirline !== undefined) {
    const l = String(patch.homeAirline || '').toUpperCase();
    if (l && !/^[A-Z0-9]{2}$/.test(l)) throw Object.assign(new Error('Use a 2-letter airline code.'), { status: 400 });
    next.homeAirline = l;
  }
  cache.set(uid, next);
  await store.set('pf:' + uid, next, 10 * 365 * 86400);
  return next;
}
async function purge(uid) { cache.delete(uid); await store.del('pf:' + uid).catch(() => {}); }

// "now leaving 14:05" → "now leaving 2:05 PM". Leaves times that already say AM/PM alone.
const TIME = /\b([01]\d|2[0-3]):([0-5]\d)\b(?!\s?[AP]M)/g;
function clockText(text, clock) {
  if (clock === '24' || typeof text !== 'string') return text;
  return text.replace(TIME, (_, h, m) => `${Number(h) % 12 || 12}:${m} ${Number(h) < 12 ? 'AM' : 'PM'}`);
}
// A notification ({ title, body, ... }) or Live Activity state, written for this person.
async function apply(uid, obj, keys = ['title', 'body']) {
  if (!obj) return obj;
  const clock = (await get(uid)).clock || '12';
  if (clock === '24') return obj;
  const out = { ...obj };
  for (const k of keys) if (typeof out[k] === 'string') out[k] = clockText(out[k], clock);
  return out;
}

module.exports = { get, set, purge, clockText, apply };
