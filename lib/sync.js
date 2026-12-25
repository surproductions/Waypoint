'use strict';
/*
 * Sync: the lists people keep (trips on Home, My flights, My map, saved itineraries) saved to
 * their account so they follow them to another phone or a computer. Each list is its own small
 * entry, sy:<accountId>:<list> = { v, at }, so one person's big logbook never slows anyone else.
 * Only the signed-in owner can read or write theirs; deleting the account deletes them.
 * Newest save wins (at = server time); the app merges if two devices changed the same list.
 */
const store = require('./store');

const LISTS = ['plans', 'flown', 'visited', 'itineraries'];
const MAX_BYTES = 400 * 1024;
const TTL = 2 * 365 * 86400; // refreshed on every save
const mem = new Map();
const key = (id, list) => `sy:${id}:${list}`;

async function read(id, list) {
  const k = key(id, list);
  if (mem.has(k)) return mem.get(k);
  const v = await store.recall(mem, k, k, () => null);
  if (mem.size > 2000) mem.delete(mem.keys().next().value);
  return v;
}

// have: { plans: 1712345678901, ... } (what the phone already has); returns only newer lists.
async function get(id, have = {}) {
  const out = {};
  for (const list of LISTS) {
    const r = await read(id, list);
    if (r && r.at > (Number(have[list]) || 0)) out[list] = r;
  }
  return out;
}

// base: the save the device had before its change. When another device has saved since, nothing is written and that
// newer list comes back ({ conflict, v, at }), so the device can combine the two instead of wiping the other's change
// (two devices used within a few minutes of each other). Without base (older apps) the newest save wins, as before.
const locks = new Map();
function put(id, list, v, base) {
  const k = key(id, list);
  const next = (locks.get(k) || Promise.resolve()).catch(() => {}).then(() => save(id, list, v, base));
  locks.set(k, next);
  next.catch(() => {}).finally(() => { if (locks.get(k) === next) locks.delete(k); });
  return next;
}
async function save(id, list, v, base) {
  if (!LISTS.includes(list)) throw Object.assign(new Error('Unknown list.'), { status: 400 });
  if (!Array.isArray(v)) throw Object.assign(new Error('Expected a list.'), { status: 400 });
  // Entries only: every app and the website leave anything else out when they read a list.
  v = v.filter(x => x && typeof x === 'object' && !Array.isArray(x));
  const size = Buffer.byteLength(JSON.stringify(v));
  if (size > MAX_BYTES) throw Object.assign(new Error('That list is too big to sync. Remove some old items.'), { status: 413 });
  const prev = await read(id, list);
  if (Number.isFinite(base) && prev && prev.at > base) return { conflict: true, v: prev.v, at: prev.at };
  const r = { v, at: Math.max(Date.now(), (prev?.at || 0) + 1) };
  mem.set(key(id, list), r);
  await store.set(key(id, list), r, TTL);
  return { at: r.at };
}

async function purge(id) {
  for (const list of LISTS) {
    mem.delete(key(id, list));
    await store.del(key(id, list)).catch(() => {});
  }
}

module.exports = { LISTS, get, put, purge };
