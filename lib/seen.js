'use strict';
/*
 * "What did you see?" (Dec 2026): the seats someone saw for a flight on their own employee travel site, typed in when
 * they come back from Check loads: open seats (below zero when it's oversold), people ahead of them on the standby
 * list, and how many are traveling. Waypoint shows them as the seat line and lets them replace the estimate.
 *
 * Private: only that account reads them (GET /api/seen), they are never in shared trips, family links, the Requests
 * feed or the Claude connector, they never feed the estimate, and they are deleted the day after the flight like the
 * Requests feed (lib/requests.js), so no load history builds up.
 *
 * Upstash sn:<accountId> = { "DL1234|2026-12-23|ATL": { open, ahead, party, at, was: { open, ahead, at } } }.
 * `at` is when the person looked. Newest look per flight wins, so a phone that was offline at the gate can send its
 * numbers later without wiping newer ones. { gone: true, at } = cleared by the person (so an older copy on another
 * device doesn't bring it back).
 */
const store = require('./store');

const KEY = /^([A-Z0-9]{2}\d{1,4}[A-Z]?)\|(\d{4}-\d{2}-\d{2})\|([A-Z]{3})$/;
const MAX = 60;
const SAME_LOOK = 3 * 60e3; // changed again within 3 minutes = fixing a typo, not a new look
const mem = new Map();
const locks = new Map();

// Gone at the end of the day after the flight (UTC, with a margin for evening flights in US time zones), the same
// moment requests and their answers are deleted.
const expiresFor = date => Date.parse(`${date}T00:00:00Z`) + 2 * 86400e3 + 8 * 3600e3;
const keyOf = (flight, date, dep) => `${String(flight || '').toUpperCase().replace(/\s+/g, '')}|${date}|${String(dep || '').toUpperCase()}`;

const bad = message => Object.assign(new Error(message), { status: 400 });
const whole = (v, lo, hi) => {
  const n = Number(v);
  return v !== '' && v != null && Number.isInteger(n) && n >= lo && n <= hi ? n : null;
};

function prune(map, now = Date.now()) {
  const out = {};
  for (const [k, v] of Object.entries(map || {})) {
    const m = KEY.exec(k);
    if (m && v && expiresFor(m[2]) > now) out[k] = v;
  }
  return out;
}
const read = async uid => prune(await store.recall(mem, uid, 'sn:' + uid, () => ({})));
const shown = map => Object.fromEntries(Object.entries(map).filter(([, v]) => !v.gone));

// What this person saw, by flight. For their own screens only.
async function all(uid) {
  return shown(await read(uid));
}
// The same for one flight, or null (their Lock Screen, and to skip a reminder when they just looked).
async function forFlight(uid, flight, date, dep) {
  if (!uid) return null;
  try {
    const v = (await read(uid))[keyOf(flight, date, dep)];
    return v && !v.gone ? v : null;
  } catch { return null; }
}

// Which numbers count for one flight: what they saw themselves, unless loads someone shared are more than an hour newer.
// The same rule as seatsFor (public/app.jsx) and SeatNumbers.pick (ios/Shared/Seats.swift). ahead: people ahead of them,
// or the whole standby list for shared loads (null when not given); mine false = someone else's numbers.
const NEWER = 60 * 60e3;
function pick(mine, shared) {
  if (mine && !(shared && shared.at > mine.at + NEWER)) return { open: mine.open, ahead: mine.ahead, party: mine.party, at: mine.at, mine: true };
  if (shared) return { open: shared.open, ahead: shared.standby, party: 0, at: shared.at, mine: false };
  return null;
}

function clean(v, now) {
  const at = Math.min(now, whole(v?.at, 1, Number.MAX_SAFE_INTEGER) || now);
  if (v?.gone === true) return { gone: true, at };
  const open = whole(v?.open, -99, 500);
  const ahead = whole(v?.ahead, 0, 300);
  const party = whole(v?.party, 1, 9);
  if (open == null || ahead == null || party == null) throw bad('Enter the open seats, the people ahead of you and how many you are.');
  return { open, ahead, party, at };
}
// The look before this one, so the seat line can show that you moved up.
const before = (old, next) => {
  if (!old || old.gone) return null;
  return next.at - old.at > SAME_LOOK ? { open: old.open, ahead: old.ahead, at: old.at } : old.was || null;
};

// items: { "DL1234|2026-12-23|ATL": { open, ahead, party, at } | { gone: true, at }, … } → everything they saw.
function put(uid, items) {
  const prev = locks.get(uid) || Promise.resolve();
  const next = prev.catch(() => {}).then(async () => {
    const now = Date.now();
    if (!items || typeof items !== 'object' || Array.isArray(items)) throw bad('Nothing to save.');
    const map = { ...(await read(uid)) };
    for (const [k, v] of Object.entries(items).slice(0, MAX)) {
      const m = KEY.exec(k);
      if (!m) throw bad('Pick a real flight and date.');
      const exp = expiresFor(m[2]);
      if (!Number.isFinite(exp) || exp > now + 345 * 86400e3) throw bad('That date is out of range.');
      if (exp <= now) continue; // the flight is over: nothing is kept
      const one = clean(v, now);
      const old = map[k];
      if (old && old.at > one.at) continue;
      const was = one.gone ? null : before(old, one);
      map[k] = was ? { ...one, was } : one;
    }
    // The newest looks, if someone ever has more than fits.
    const kept = Object.fromEntries(Object.entries(map).sort((a, b) => b[1].at - a[1].at).slice(0, MAX));
    mem.set(uid, kept);
    const last = Math.max(0, ...Object.keys(kept).map(k => expiresFor(KEY.exec(k)[2])));
    if (last) await store.set('sn:' + uid, kept, Math.max(60, (last - now) / 1000));
    else await store.del('sn:' + uid);
    return shown(kept);
  });
  locks.set(uid, next);
  next.catch(() => {}).finally(() => { if (locks.get(uid) === next) locks.delete(uid); });
  return next;
}

// Once a day (the alerts run): numbers whose flight is over are deleted from the saved copy too, also for people who
// haven't opened Waypoint since.
async function sweep(uids) {
  for (const uid of uids) {
    try {
      const raw = await store.recall(mem, uid, 'sn:' + uid, () => ({}));
      if (Object.keys(raw).length > Object.keys(prune(raw)).length) await put(uid, {});
    } catch { /* the next day tries again */ }
  }
}

// The account was deleted.
async function purge(uid) { mem.delete(uid); await store.del('sn:' + uid).catch(() => {}); }

module.exports = { all, forFlight, put, pick, sweep, purge, keyOf, expiresFor };
