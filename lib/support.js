'use strict';
/*
 * Support messages (Nov 2026): a conversation between one person and the admin.
 * - Signed-in people write from Help → Contact support (website and iPhone app). The admin answers in Settings →
 *   Support messages; the answer lands in their bell (and goes out as a phone notification).
 * - People who aren't signed in can write from the landing page (and the app's "What is Waypoint?") with their
 *   email address; the admin's answer is emailed to them.
 * Upstash sp:all = [thread], newest activity first, at most 300 (finished ones are dropped first when full).
 * thread = { id, by (account id, or null when written without signing in), name, email, src web|app|landing,
 *   page, version, device, done, created, updated, adminUnread, userUnread,
 *   messages: [{ from 'user'|'admin', text, at, emailed? }] (at most 60) }
 */
const crypto = require('crypto');
const store = require('./store');

const KEY = 'sp:all';
const TTL = 400 * 86400;
const MAX_THREADS = 300;
const MAX_MESSAGES = 60;
const mem = new Map(); // memory copy when Upstash is off

const clean = (v, max) => String(v ?? '').replace(/\r\n/g, '\n').replace(/\n{4,}/g, '\n\n\n').trim().slice(0, max);
const fail = (message, status = 400) => Object.assign(new Error(message), { status });
const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/;

async function readAll() { return (await store.get(KEY).catch(() => null)) || mem.get(KEY) || []; }
async function writeAll(list) { mem.set(KEY, list); await store.set(KEY, list, TTL).catch(() => {}); }
// One change at a time, so two messages arriving together can't overwrite each other.
let chain = Promise.resolve();
function change(fn) {
  const run = chain.then(async () => {
    const list = await readAll();
    const out = await fn(list);
    await writeAll(list);
    return out;
  });
  chain = run.catch(() => {});
  return run;
}

/* ---------- limits (in memory; enough to stop a runaway script) ---------- */
const counts = new Map();
function limit(key, max, message) {
  const n = counts.get(key) || 0;
  if (n >= max) throw fail(message, 429);
  counts.set(key, n + 1);
  if (counts.size > 5000) counts.clear();
}
const today = () => new Date().toISOString().slice(0, 10);
const hour = () => new Date().toISOString().slice(0, 13);

/* ---------- what each side sees ---------- */
// "open" = waiting for the admin, "answered" = the admin wrote last, "done" = the admin marked it finished.
const statusOf = t => (t.done ? 'done' : t.messages[t.messages.length - 1]?.from === 'admin' ? 'answered' : 'open');
const forUser = t => ({
  id: t.id, status: statusOf(t), created: t.created, updated: t.updated, unread: Boolean(t.userUnread),
  messages: t.messages.map(m => ({ from: m.from, text: m.text, at: m.at })),
});
const forAdmin = t => ({ ...t, status: statusOf(t), signedIn: Boolean(t.by) });

/* ---------- people ---------- */
async function mine(userId) {
  return (await readAll()).filter(t => t.by === userId).map(forUser);
}

// A new conversation. meta: { by, name, email, src, page, version, device }; by is null from the landing page.
async function create(meta, text) {
  const body = clean(text, 2000);
  if (body.length < 3) throw fail('Type a few words first.');
  const day = today();
  if (meta.by) {
    limit(`t|${meta.by}|${day}`, 8, "That's 8 new conversations today. Add to one you already started, or try again tomorrow.");
  }
  const now = Date.now();
  const t = {
    id: crypto.randomBytes(6).toString('base64url'),
    by: meta.by || null, name: clean(meta.name, 60), email: clean(meta.email, 120).toLowerCase(),
    src: ['web', 'app', 'landing'].includes(meta.src) ? meta.src : 'web',
    page: clean(meta.page, 40), version: clean(meta.version, 30), device: clean(meta.device, 60),
    done: false, created: now, updated: now, adminUnread: true, userUnread: false,
    messages: [{ from: 'user', text: body, at: now }],
  };
  await change(list => {
    list.unshift(t);
    if (list.length > MAX_THREADS) {
      // Full: drop the oldest finished conversation, else the oldest one.
      const i = list.map(x => x.done).lastIndexOf(true);
      list.splice(i >= 0 ? i : list.length - 1, 1);
    }
  });
  return t;
}

// Written without signing in (landing page): name, a real-looking email, the message. A hidden field that people
// never fill ("website") catches simple bots. Limited per address and per day for everyone together.
async function createPublic(body, ip) {
  if (body.website) throw fail('Message not sent.');
  const email = clean(body.email, 120).toLowerCase();
  if (!EMAIL.test(email)) throw fail('Enter your email address, so we can answer.');
  const name = clean(body.name, 60);
  limit(`ph|${ip}|${hour()}`, 3, 'Thanks! That is 3 messages this hour. Please wait a little before sending another.');
  limit(`pd|${ip}|${today()}`, 6, "Thanks! That's 6 messages today. We'll answer the ones we have first.");
  limit(`pall|${today()}`, 40, 'Too many messages today. Please try again tomorrow.');
  return create({ by: null, name, email, src: body.src === 'app' ? 'app' : 'landing', device: body.device }, body.text);
}

// A message in an existing conversation. from 'user' (only the person who started it) or 'admin'.
async function reply(id, from, text, userId) {
  const body = clean(text, 2000);
  if (body.length < 1) throw fail('Type a message first.');
  if (from === 'user') limit(`m|${userId}|${today()}`, 40, "That's a lot of messages today. Try again tomorrow.");
  return change(list => {
    const t = list.find(x => x.id === id);
    if (!t || (from === 'user' && t.by !== userId)) throw fail('That conversation was not found.', 404);
    if (t.messages.length >= MAX_MESSAGES) throw fail('This conversation is very long. Start a new one, please.');
    const now = Date.now();
    t.messages.push({ from, text: body, at: now });
    t.updated = now;
    if (from === 'user') { t.adminUnread = true; t.done = false; } else { t.userUnread = true; t.adminUnread = false; }
    // Newest activity first.
    list.splice(list.indexOf(t), 1);
    list.unshift(t);
    return t;
  });
}

async function markRead(id, who, userId) {
  return change(list => {
    const t = list.find(x => x.id === id);
    if (!t || (who === 'user' && t.by !== userId)) return null;
    if (who === 'user') t.userUnread = false; else t.adminUnread = false;
    return t;
  });
}

// The email-sending result of the admin's last message (for answers to people who weren't signed in).
async function noteEmailed(id, ok) {
  return change(list => {
    const t = list.find(x => x.id === id);
    const m = t && t.messages[t.messages.length - 1];
    if (m && m.from === 'admin') m.emailed = ok;
    return t;
  });
}

/* ---------- the admin ---------- */
async function all() { return (await readAll()).map(forAdmin); }
async function find(id) { return (await readAll()).find(t => t.id === id) || null; }
async function setDone(id, done) {
  return change(list => {
    const t = list.find(x => x.id === id);
    if (!t) throw fail('That conversation was not found.', 404);
    t.done = Boolean(done);
    t.adminUnread = false;
    return t;
  });
}
async function remove(id) {
  return change(list => {
    const i = list.findIndex(x => x.id === id);
    if (i >= 0) list.splice(i, 1);
  });
}
// An account was deleted: its conversations go too.
async function purgeUser(userId) {
  return change(list => {
    for (let i = list.length - 1; i >= 0; i--) if (list[i].by === userId) list.splice(i, 1);
  });
}

module.exports = {
  mine, create, createPublic, reply, markRead, noteEmailed, all, find, setDone, remove, purgeUser,
  forUser, forAdmin, statusOf,
};
