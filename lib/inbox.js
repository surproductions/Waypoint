'use strict';
/*
 * Notification inbox (the bell): what Waypoint told each person, whether or not a phone
 * push went out. Answers to your load requests, new requests (if you chose "all"), and
 * flight alerts for trips you watch. Kept per account in Upstash (nt:<accountId>), the
 * newest 60 for 30 days; memory only when Upstash is off. Notifications about a flight
 * (expires) disappear 2 hours after it lands, like flights on Home.
 */
const crypto = require('crypto');
const calm = require('./calm');
const prefs = require('./prefs');
const store = require('./store');

const MAX = 60;
const TTL = 30 * 86400;
const mem = new Map();
const locks = new Map();
const key = id => `nt:${id}`;
const live = list => {
  const now = Date.now();
  return list.filter(n => n.at > now - TTL * 1000 && !(n.expires && n.expires < now));
};

async function read(userId) {
  return store.recall(mem, userId, key(userId), () => []);
}

// One change at a time per person, so two notifications never overwrite each other.
function change(userId, fn) {
  const prev = locks.get(userId) || Promise.resolve();
  const next = prev.catch(() => {}).then(async () => {
    const list = await read(userId);
    const out = fn(list);
    const kept = live(out || list).slice(0, MAX);
    mem.set(userId, kept);
    await store.set(key(userId), kept, TTL).catch(() => {});
    return kept;
  });
  locks.set(userId, next);
  next.finally(() => { if (locks.get(userId) === next) locks.delete(userId); }).catch(() => {});
  return next;
}

// payload: { title, body, url, tag }; kind: 'answer' | 'request' | 'alert';
// expires: when to drop it (2 hours after the flight lands), or null to keep 30 days.
// note: what lib/calm.js needs to say how loudly it arrives ({ kind, leaves, cancelled, reminder }); ring: false = only
// the bell, still unread (Requests → Notify me is off). A kind the person switched off is filed as already read.
// server.js: hook also sends it to the person's iPhones (lib/apns.js) with the number of unread ones for the app
// icon; readHook updates that number when some are read or deleted, or when one arrives without a banner.
// Gives back the level it arrived with, for the browser push next to it.
let hook = null;
let readHook = null;
const unreadOf = list => live(list).filter(n => !n.read).length;
async function add(userId, payload, kind = 'info', expires = null, note = null) {
  if (!userId || !payload) return 'off';
  const level = note?.ring === false ? 'off' : calm.level(note || { kind: calm.OF_BELL[kind] }, (await prefs.peek(userId)).alerts);
  payload = await prefs.apply(userId, payload); // times in this person's 12- or 24-hour format
  const item = {
    // A note about a flight stays at least 2 hours, so one sent late (a long delay's "Landed") isn't gone at once.
    id: crypto.randomBytes(6).toString('base64url'), kind, expires: expires ? Math.max(expires, Date.now() + 2 * 3600e3) : null,
    title: String(payload.title || '').slice(0, 120), body: String(payload.body || '').slice(0, 300),
    url: payload.url || '/', at: Date.now(), read: level === 'off' && note?.ring !== false,
  };
  let kept;
  // The saved bell can't be read right now: this one note is lost, not the whole bell, and what caused it goes on.
  try { kept = await change(userId, list => [item, ...list]); } catch (e) { console.warn('Bell note not saved:', e.message); return level; }
  if (level !== 'off') { if (hook) hook(userId, item, unreadOf(kept), level); }
  else if (!item.read && readHook) readHook(userId, unreadOf(kept));
  return level;
}

async function list(userId) {
  const items = live(await read(userId));
  return { items, unread: items.filter(n => !n.read).length, badge: (await prefs.peek(userId)).badge !== false };
}
// The account was deleted.
async function purge(userId) { await change(userId, () => []).catch(() => {}); mem.delete(userId); await store.del(key(userId)); }
// Reading or deleting changes the number on the app icon only when it was showing unread ones.
async function changed(userId, fn) {
  const before = unreadOf(await read(userId));
  const after = unreadOf(await change(userId, fn));
  if (readHook && after !== before) readHook(userId, after);
}
const markRead = (userId, id) => changed(userId, l => l.map(n => (id === 'all' || n.id === id ? { ...n, read: true } : n)));
const remove = (userId, id) => changed(userId, l => (id === 'all' ? [] : l.filter(n => n.id !== id)));

module.exports = { add, list, purge, markRead, remove, onAdd: fn => { hook = fn; }, onRead: fn => { readHook = fn; } };
