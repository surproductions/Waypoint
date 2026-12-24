'use strict';
/*
 * Small per-account preferences the server needs to know (Upstash pf:<accountId>). For now only the
 * time format, so notifications are written the way that person reads times everywhere else:
 * clock '12' (default, "1:05 PM") or '24' ("13:05"). Flight data itself always stays "HH:MM".
 * Also homeAirport / homeAirline (search defaults), so setting them on one device sets them everywhere,
 * lastCall (the "last call to check loads" alert, on unless false), commutes (routes flown again and again) and
 * badge (the red number of unread notifications on the app icon, on unless false), airportLead (how many minutes before
 * departure this person likes to be at the airport; unset = 2 hours, 3 when going abroad: Home's "Be there by"),
 * alerts ({ off, quiet, tz }: which kinds of notifications are off, and quiet hours; lib/calm.js).
 */
const calm = require('./calm');
const store = require('./store');

const cache = new Map();
const LEADS = [45, 60, 90, 120, 150, 180]; // minutes at the airport before departure (the same choices in the website and the app)
async function get(uid) {
  if (!uid) return {};
  return store.recall(cache, uid, 'pf:' + uid, () => ({}));
}
// The same, or the usual choices when they can't be read: for sending notifications, which shouldn't wait for them.
const peek = uid => get(uid).catch(() => ({}));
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
  // "Last call to check loads" about 45 minutes before a first choice leaves (alerts.run; on unless turned off).
  if (patch.lastCall !== undefined) next.lastCall = patch.lastCall !== false;
  // The red number of unread notifications on the app icon (iPhone app, Home Screen web app; on unless turned off).
  if (patch.badge !== undefined) next.badge = patch.badge !== false;
  if (patch.airportLead === null) delete next.airportLead; // back to the usual 2 hours (3 when going abroad)
  else if (patch.airportLead !== undefined) {
    const n = Number(patch.airportLead);
    if (!LEADS.includes(n)) throw Object.assign(new Error('Pick how long before the flight you like to be there.'), { status: 400 });
    next.airportLead = n;
  }
  // Which notifications arrive, and quiet hours (lib/calm.js). Nothing changed from the usual = nothing kept.
  if (patch.alerts !== undefined) {
    next.alerts = calm.clean(patch.alerts, next.alerts);
    if (!Object.keys(next.alerts).length) delete next.alerts;
  }
  // Commutes: routes someone flies again and again (Home shows the next flights on those days without adding them).
  if (patch.commutes !== undefined) next.commutes = cleanCommutes(patch.commutes);
  cache.set(uid, next);
  await store.set('pf:' + uid, next, 10 * 365 * 86400);
  return next;
}
// [{ id, from, to, days: [0-6, Sunday = 0], after: "HH:MM" or "", label }], at most 6.
function cleanCommutes(list) {
  if (!Array.isArray(list)) throw Object.assign(new Error('Commutes must be a list.'), { status: 400 });
  return list.slice(0, 6).map((c, i) => {
    const from = String(c?.from || '').toUpperCase();
    const to = String(c?.to || '').toUpperCase();
    if (!/^[A-Z]{3}$/.test(from) || !/^[A-Z]{3}$/.test(to) || from === to) {
      throw Object.assign(new Error('Each commute needs two different 3-letter airport codes.'), { status: 400 });
    }
    const days = [...new Set((Array.isArray(c.days) ? c.days : []).map(Number).filter(d => Number.isInteger(d) && d >= 0 && d <= 6))].sort();
    const after = /^([01]\d|2[0-3]):[0-5]\d$/.test(String(c.after || '')) ? String(c.after) : '';
    const id = /^[A-Za-z0-9_-]{1,24}$/.test(String(c.id || '')) ? String(c.id) : `c${Date.now().toString(36)}${i}`;
    return { id, from, to, days: days.length ? days : [0, 1, 2, 3, 4, 5, 6], after, label: String(c.label || '').trim().slice(0, 30) };
  });
}

async function purge(uid) { cache.delete(uid); await store.del('pf:' + uid).catch(() => {}); }

// "now leaving 14:05" → "now leaving 2:05 PM". Leaves times that already say AM/PM alone.
const TIME = /\b([01]\d|2[0-3]):([0-5]\d)\b(?!\s?[AP]M)/g;
function clockText(text, clock) {
  if (clock === '24' || typeof text !== 'string') return text;
  // A narrow space that never breaks (U+202F, like iPhone's clock), so "10:15 AM" stays on one line.
  return text.replace(TIME, (_, h, m) => `${Number(h) % 12 || 12}:${m}\u202f${Number(h) < 12 ? 'AM' : 'PM'}`);
}
// A notification ({ title, body, ... }) or Live Activity state, written for this person.
async function apply(uid, obj, keys = ['title', 'body']) {
  if (!obj) return obj;
  const clock = (await peek(uid)).clock || '12';
  if (clock === '24') return obj;
  const out = { ...obj };
  for (const k of keys) if (typeof out[k] === 'string') out[k] = clockText(out[k], clock);
  return out;
}

module.exports = { get, peek, set, purge, clockText, apply };
