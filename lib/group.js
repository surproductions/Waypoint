'use strict';
/*
 * Load requests inside a private, invite-only group (StaffTraveler style, but
 * only for people holding the group code). A member asks for loads on a
 * flight; anyone in the group who checks TravelNet answers with open seats per
 * cabin and the standby count. Requests and their answers are deleted the day
 * after the flight, so no load history builds up. Stored in Upstash when it is
 * on, otherwise in memory (lost when the free server sleeps).
 */
const crypto = require('crypto');
const store = require('./store');

const CODE_CHARS = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'; // no 0/O, 1/I/L
const GROUP_TTL = 400 * 86400;
const MAX_MEMBERS = 40;
const MAX_REQUESTS = 80;
const MAX_ANSWERS = 20;

class GroupError extends Error {
  constructor(message, status = 400) { super(message); this.status = status; }
}

const mem = new Map();
const locks = new Map();

const cleanCode = c => String(c || '').toUpperCase().replace(/[^A-Z0-9]/g, '').slice(0, 8);
const text = (v, max) => String(v ?? '').replace(/\s+/g, ' ').trim().slice(0, max);
const seats = v => {
  if (v === '' || v == null) return null;
  const n = Math.round(Number(v));
  return Number.isFinite(n) && n >= 0 && n <= 500 ? n : null;
};

function newCode() {
  const bytes = crypto.randomBytes(8);
  return [...bytes].map(b => CODE_CHARS[b % CODE_CHARS.length]).join('');
}

async function read(code) {
  if (mem.has(code)) return mem.get(code);
  const g = await store.get('grp:' + code);
  if (g) mem.set(code, g);
  return g || null;
}

// Requests stay until the end of the day after the flight (UTC, with a margin
// so evening flights in US time zones are covered).
const expiresFor = date => Date.parse(`${date}T00:00:00Z`) + 2 * 86400e3 + 8 * 3600e3;
const prune = g => { g.requests = g.requests.filter(r => r.expires > Date.now()); };

// One change at a time per group, so two answers never overwrite each other.
function change(code, fn) {
  const prev = locks.get(code) || Promise.resolve();
  const next = prev.catch(() => {}).then(async () => {
    const g = await read(code);
    if (!g) throw new GroupError('This group code was not found.', 404);
    prune(g);
    const out = await fn(g);
    mem.set(code, g);
    await store.set('grp:' + code, g, GROUP_TTL);
    return out;
  });
  locks.set(code, next);
  next.finally(() => { if (locks.get(code) === next) locks.delete(code); }).catch(() => {});
  return next;
}

function newMember(name) {
  return { id: crypto.randomBytes(6).toString('base64url'), key: crypto.randomBytes(16).toString('base64url'), name, joined: Date.now() };
}

async function create(name) {
  name = text(name, 30);
  if (!name) throw new GroupError('Enter your name first.');
  let code;
  do code = newCode(); while (await read(code));
  const m = newMember(name);
  const g = { code, created: Date.now(), members: { [m.id]: m }, requests: [] };
  mem.set(code, g);
  await store.set('grp:' + code, g, GROUP_TTL);
  return { code, member: { id: m.id, key: m.key } };
}

// Slow down guessing: at most 20 wrong codes per address per hour.
const misses = new Map();
async function join(code, name, ip) {
  code = cleanCode(code);
  name = text(name, 30);
  if (!name) throw new GroupError('Enter your name first.');
  const now = Date.now();
  const tries = (misses.get(ip) || []).filter(t => now - t < 3600e3);
  if (tries.length >= 20) throw new GroupError('Too many wrong codes. Try again in an hour.', 429);
  if (code.length !== 8 || !(await read(code))) {
    misses.set(ip, [...tries, now]);
    throw new GroupError('That group code was not found. Check it with the person who invited you.', 404);
  }
  return change(code, g => {
    if (Object.keys(g.members).length >= MAX_MEMBERS) throw new GroupError('This group is full.');
    const m = newMember(name);
    g.members[m.id] = m;
    return { code, member: { id: m.id, key: m.key } };
  });
}

// Every other call needs the group code and this phone's member id and key.
async function auth(code, memberHeader) {
  code = cleanCode(code);
  const [id, key] = String(memberHeader || '').split('.');
  const g = code && await read(code);
  const m = g && id && g.members[id];
  if (!m || !key || m.key.length !== key.length || !crypto.timingSafeEqual(Buffer.from(m.key), Buffer.from(key))) {
    throw new GroupError('You are not in this group any more. Join again with the group code.', 403);
  }
  return { code, id };
}

const publicRequest = (r, me) => ({
  id: r.id, flight: r.flight, airline: r.airline, dep: r.dep, arr: r.arr, date: r.date, time: r.time,
  note: r.note, byName: r.byName, mine: r.by === me, created: r.created,
  answers: r.answers.map(a => ({
    id: a.id, byName: a.byName, mine: a.by === me, at: a.at,
    first: a.first, comfort: a.comfort, main: a.main, standby: a.standby, note: a.note,
  })),
});

async function list(code, me) {
  const g = await read(code);
  prune(g);
  return {
    members: Object.values(g.members).map(m => m.name),
    me: g.members[me].name,
    notify: Boolean(g.members[me].sub),
    requests: g.requests.slice().sort((a, b) => (a.date + (a.time || '')).localeCompare(b.date + (b.time || '')))
      .map(r => publicRequest(r, me)),
  };
}

// Returns { request, notify: [{ subscription, payload }] } for the server to push.
async function ask(code, me, body) {
  const flight = text(body.flight, 8).toUpperCase().replace(/\s/g, '');
  const date = text(body.date, 10);
  if (!/^[A-Z0-9]{2}\d{1,5}[A-Z]?$/.test(flight)) throw new GroupError('That flight number does not look right.');
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date) || expiresFor(date) < Date.now()) throw new GroupError('That flight date has passed.');
  return change(code, g => {
    const existing = g.requests.find(r => r.flight === flight && r.date === date);
    if (existing) return { request: publicRequest(existing, me), notify: [], existed: true };
    if (g.requests.length >= MAX_REQUESTS) throw new GroupError('The group has too many open requests. Remove some first.');
    const who = g.members[me];
    const r = {
      id: crypto.randomBytes(6).toString('base64url'),
      flight, date,
      airline: text(body.airline, 3).toUpperCase(),
      dep: text(body.dep, 4).toUpperCase(), arr: text(body.arr, 4).toUpperCase(),
      time: /^\d{2}:\d{2}$/.test(body.time) ? body.time : '',
      note: text(body.note, 200),
      by: me, byName: who.name, created: Date.now(), expires: expiresFor(date), answers: [],
    };
    g.requests.push(r);
    const notify = Object.values(g.members).filter(m => m.id !== me && m.sub).map(m => ({
      member: m.id, subscription: m.sub,
      payload: {
        title: `${who.name} asks for loads`,
        body: `${flight} ${r.dep}→${r.arr} ${date}${r.time ? ' ' + r.time : ''}${r.note ? `. ${r.note}` : ''}`,
        tag: `req-${r.id}`, url: '/?tab=requests',
      },
    }));
    return { request: publicRequest(r, me), notify };
  });
}

async function answer(code, me, reqId, body) {
  const a = {
    first: seats(body.first), comfort: seats(body.comfort), main: seats(body.main), standby: seats(body.standby),
    note: text(body.note, 200),
  };
  if ([a.first, a.comfort, a.main, a.standby].every(v => v == null) && !a.note) {
    throw new GroupError('Enter at least one number or a note.');
  }
  return change(code, g => {
    const r = g.requests.find(x => x.id === reqId);
    if (!r) throw new GroupError('This request was removed or has expired.', 404);
    if (r.answers.length >= MAX_ANSWERS) r.answers.shift();
    const who = g.members[me];
    r.answers.push({ id: crypto.randomBytes(5).toString('base64url'), by: me, byName: who.name, at: Date.now(), ...a });
    const asker = g.members[r.by];
    const parts = [
      a.first != null && `First ${a.first}`, a.comfort != null && `Comfort+ ${a.comfort}`,
      a.main != null && `Main ${a.main}`, a.standby != null && `${a.standby} on standby`, a.note,
    ].filter(Boolean);
    const notify = asker && asker.id !== me && asker.sub ? [{
      member: asker.id, subscription: asker.sub,
      payload: { title: `Loads for ${r.flight} from ${who.name}`, body: parts.join(', '), tag: `req-${r.id}`, url: '/?tab=requests' },
    }] : [];
    return { request: publicRequest(r, me), notify };
  });
}

async function remove(code, me, reqId) {
  return change(code, g => {
    const r = g.requests.find(x => x.id === reqId);
    if (r && r.by !== me) throw new GroupError('Only the person who asked can remove this request.', 403);
    g.requests = g.requests.filter(x => x.id !== reqId);
    return { ok: true };
  });
}

async function setPush(code, me, subscription) {
  return change(code, g => {
    if (subscription && subscription.endpoint) g.members[me].sub = subscription;
    else delete g.members[me].sub;
    return { notify: Boolean(g.members[me].sub) };
  });
}

async function dropPush(code, memberId) {
  return change(code, g => { if (g.members[memberId]) delete g.members[memberId].sub; }).catch(() => {});
}

async function leave(code, me) {
  return change(code, g => {
    delete g.members[me];
    g.requests = g.requests.filter(r => r.by !== me);
    return { ok: true };
  });
}

module.exports = { GroupError, create, join, auth, list, ask, answer, remove, setPush, dropPush, leave, persistent: () => store.enabled };
