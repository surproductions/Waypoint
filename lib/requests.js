'use strict';
/*
 * Load requests, open to everyone signed in to Waypoint (StaffTraveler style). Someone
 * asks for loads on a real flight; anyone who checks their travel site answers with open
 * seats per cabin and the standby count. Requests and answers are deleted the
 * day after the flight, so no load history builds up. Stored in Upstash when it
 * is on, otherwise in memory (lost when the free server sleeps).
 */
const crypto = require('crypto');
const day = require('./day');
const store = require('./store');

const FEED_KEY = 'rq:feed';
const SUBS_KEY = 'rq:subs';
const SUBS_TTL = 400 * 86400;
const MAX_REQUESTS = 200;
const MAX_OPEN_PER_PERSON = 10;
const MAX_ANSWERS = 20;
const MAX_SUBS = 500;

class RequestError extends Error {
  constructor(message, status = 400) { super(message); this.status = status; }
}

const mem = new Map();
const locks = new Map();

const text = (v, max) => String(v ?? '').replace(/\s+/g, ' ').trim().slice(0, max);
const seats = v => {
  if (v === '' || v == null) return null;
  const n = Math.round(Number(v));
  return Number.isFinite(n) && n >= 0 && n <= 500 ? n : null;
};

async function read(key, fallback) {
  if (mem.has(key)) return mem.get(key);
  const v = (await store.need(key)) ?? fallback;
  if (mem.has(key)) return mem.get(key);
  if (v !== undefined) mem.set(key, v);
  return v;
}
async function write(key, v, ttl) {
  mem.set(key, v);
  await store.set(key, v, ttl);
}

// One change at a time per key, so two answers never overwrite each other.
function change(key, fallback, ttl, fn) {
  const prev = locks.get(key) || Promise.resolve();
  const next = prev.catch(() => {}).then(async () => {
    const v = await read(key, fallback);
    const out = await fn(v);
    await write(key, v, ttl);
    return out;
  });
  locks.set(key, next);
  next.finally(() => { if (locks.get(key) === next) locks.delete(key); }).catch(() => {});
  return next;
}

// Requests stay until the end of the day after the flight (UTC, with a margin
// so evening flights in US time zones are covered).
const expiresFor = date => Date.parse(`${date}T00:00:00Z`) + 2 * 86400e3 + 8 * 3600e3;
const FEED_TTL = 4 * 86400;
const freshFeed = () => ({ requests: [] });
const prune = feed => { feed.requests = feed.requests.filter(r => r.expires > Date.now()); };
const changeFeed = fn => change(FEED_KEY, freshFeed(), FEED_TTL, feed => { prune(feed); return fn(feed); });

/* ---------- the shared feed ---------- */
// Who may delete what: only your own request (and only while nobody else has
// answered it, so others' loads aren't wiped with it) and your own answers.
// The admin can remove anything, for moderation.
const canRemoveRequest = (r, me, admin) => admin || (r.by === me && r.answers.every(a => a.by === me));
const canRemoveAnswer = (a, me, admin) => admin || a.by === me;

const publicRequest = (r, me, admin = false) => ({
  id: r.id, flight: r.flight, airline: r.airline, dep: r.dep, arr: r.arr, date: r.date, time: r.time,
  note: r.note, byName: r.byName, mine: r.by === me, created: r.created, shared: Boolean(r.shared),
  canRemove: canRemoveRequest(r, me, admin),
  answers: r.answers.map(a => ({
    id: a.id, byName: a.byName, mine: a.by === me, at: a.at, canRemove: canRemoveAnswer(a, me, admin),
    first: a.first, comfort: a.comfort, main: a.main, standby: a.standby, note: a.note,
  })),
});

// What someone picked under Notify me, or null when they never did.
const modeOf = s => (!s ? null : s.off ? 'off' : s.all ? 'all' : 'answers');

async function list(me, admin = false) {
  const feed = await read(FEED_KEY, freshFeed());
  prune(feed);
  const subs = await read(SUBS_KEY, {});
  return {
    me: me.name,
    notify: modeOf(subs[me.id]) || 'off',
    // Nothing chosen yet: the iPhone app rings for answers (its bell notes go out as Apple push), a browser can't.
    chosen: Boolean(subs[me.id]),
    requests: feed.requests.slice()
      .sort((a, b) => (a.date + (a.time || '')).localeCompare(b.date + (b.time || '')))
      .map(r => publicRequest(r, me.id, admin)),
  };
}

// "DL1234 ATL→LAX, Wed, Dec 23 at 08:05", or for several: "3 flights ATL→LAX, Wed, Dec 23: DL1234 08:05, DL456 12:30…"
function flightsText(rs) {
  const at = r => (r.time ? ` ${r.time}` : '');
  if (rs.length === 1) return `${rs[0].flight} ${rs[0].dep}→${rs[0].arr}, ${day(rs[0].date)}${rs[0].time ? ` at ${rs[0].time}` : ''}`;
  const one = key => new Set(rs.map(key)).size === 1;
  const route = one(r => `${r.dep}→${r.arr}`), date = one(r => r.date);
  const list = rs.slice(0, 5).map(r => `${r.flight}${route ? '' : ` ${r.dep}→${r.arr}`}${date ? '' : ` ${day(r.date)}`}${at(r)}`);
  return `${rs.length} flights${route ? ` ${rs[0].dep}→${rs[0].arr}` : ''}${date ? `, ${day(rs[0].date)}` : ''}: ${list.join(', ')}${rs.length > 5 ? ` and ${rs.length - 5} more` : ''}`;
}

// flights are already checked against the schedule by the server. One request each, in one change, and one
// notification for all of them (every plan of a trip can be asked for at once).
// Returns { requests, added, existed, refused: [{ flight, why }], notify: [{ member, subscription, payload }], inbox }.
async function askMany(me, flights, note) {
  const out = await changeFeed(feed => {
    const got = { requests: [], added: [], existed: 0, refused: [] };
    for (const f of flights) {
      const existing = feed.requests.find(r => r.flight === f.flight && r.date === f.date && r.dep === f.dep);
      if (existing) { got.requests.push(publicRequest(existing, me.id)); got.existed++; continue; }
      const why = feed.requests.filter(r => r.by === me.id && !r.shared).length >= MAX_OPEN_PER_PERSON
        ? `You have ${MAX_OPEN_PER_PERSON} open requests. Remove one first.`
        : feed.requests.length >= MAX_REQUESTS ? 'Too many open requests right now. Try again later.' : null;
      if (why) { got.refused.push({ flight: f.flight, why }); continue; }
      const r = {
        id: crypto.randomBytes(6).toString('base64url'),
        flight: f.flight, date: f.date, airline: f.airline || f.flight.slice(0, 2),
        dep: f.dep, arr: f.arr, time: f.time || '',
        note: text(note, 200),
        by: me.id, byName: me.name, created: Date.now(), expires: expiresFor(f.date), answers: [],
      };
      feed.requests.push(r);
      got.added.push(r);
      got.requests.push(publicRequest(r, me.id));
    }
    return got;
  });
  if (!out.added.length) return { ...out, added: 0, notify: [], inbox: [] };
  const subs = await read(SUBS_KEY, {});
  const said = out.added[0].note;
  const payload = {
    title: `${me.name} asks for loads`, body: `${flightsText(out.added)}${said ? `. ${said}` : ''}`,
    tag: `req-${out.added[0].id}`, url: '/?tab=requests',
  };
  const notify = Object.entries(subs).filter(([id, s]) => id !== me.id && s.all).map(([id, s]) => ({ member: id, subscription: s.sub, payload }));
  return { ...out, added: out.added.length, notify, inbox: notify.map(n => ({ member: n.member, payload: n.payload, kind: 'request' })) };
}
// One flight. Returns { request, existed, notify, inbox }.
async function ask(me, f, note) {
  const out = await askMany(me, [f], note);
  if (out.refused.length) throw new RequestError(out.refused[0].why);
  return { request: out.requests[0], existed: out.existed > 0, notify: out.notify, inbox: out.inbox };
}

const cleanAnswer = body => {
  const a = {
    first: seats(body.first), comfort: seats(body.comfort), main: seats(body.main), standby: seats(body.standby),
    note: text(body.note, 200),
  };
  if ([a.first, a.comfort, a.main, a.standby].every(v => v == null) && !a.note) {
    throw new RequestError('Enter at least one number or a note.');
  }
  return a;
};

// Someone checked their travel site and shares what they saw, whether or not anyone asked.
// f is a flight already checked against the schedule by the server.
async function shareLoads(me, f, body) {
  const a = cleanAnswer(body);
  const out = await changeFeed(feed => {
    let r = feed.requests.find(x => x.flight === f.flight && x.date === f.date && x.dep === f.dep);
    if (!r) {
      if (feed.requests.length >= MAX_REQUESTS) throw new RequestError('Too many open flights right now. Try again later.');
      r = {
        id: crypto.randomBytes(6).toString('base64url'),
        flight: f.flight, date: f.date, airline: f.airline || f.flight.slice(0, 2),
        dep: f.dep, arr: f.arr, time: f.time || '', note: '', shared: true,
        by: me.id, byName: me.name, created: Date.now(), expires: expiresFor(f.date), answers: [],
      };
      feed.requests.push(r);
    }
    if (r.answers.length >= MAX_ANSWERS) r.answers.shift();
    r.answers.push({ id: crypto.randomBytes(5).toString('base64url'), by: me.id, byName: me.name, at: Date.now(), ...a });
    return { request: publicRequest(r, me.id), asker: r.shared ? null : r.by, flight: r.flight, id: r.id };
  });
  const subs = await read(SUBS_KEY, {});
  const payload = { title: `Loads for ${out.flight} from ${me.name}`, body: describe(a), tag: `req-${out.id}`, url: '/?tab=requests' };
  const s = out.asker && out.asker !== me.id && subs[out.asker];
  const notify = s && !s.off ? [{ member: out.asker, subscription: s.sub, payload }] : [];
  // The bell gets it whether or not the person turned on phone notifications (ring: false = Notify me is off).
  const inbox = out.asker && out.asker !== me.id ? [{ member: out.asker, payload, kind: 'answer', ring: !s?.off }] : [];
  return { request: out.request, notify, inbox };
}

const describe = a => [
  a.first != null && `First ${a.first}`, a.comfort != null && `Comfort+ ${a.comfort}`,
  a.main != null && `Main ${a.main}`, a.standby != null && `${a.standby} on standby`, a.note,
].filter(Boolean).join(', ');

async function answer(me, reqId, body) {
  const a = {
    first: seats(body.first), comfort: seats(body.comfort), main: seats(body.main), standby: seats(body.standby),
    note: text(body.note, 200),
  };
  if ([a.first, a.comfort, a.main, a.standby].every(v => v == null) && !a.note) {
    throw new RequestError('Enter at least one number or a note.');
  }
  const out = await changeFeed(feed => {
    const r = feed.requests.find(x => x.id === reqId);
    if (!r) throw new RequestError('This request was removed or has expired.', 404);
    if (r.answers.length >= MAX_ANSWERS) r.answers.shift();
    r.answers.push({ id: crypto.randomBytes(5).toString('base64url'), by: me.id, byName: me.name, at: Date.now(), ...a });
    return { request: publicRequest(r, me.id), asker: r.by, flight: r.flight, id: r.id };
  });
  const subs = await read(SUBS_KEY, {});
  const s = out.asker !== me.id && subs[out.asker];
  const parts = [
    a.first != null && `First ${a.first}`, a.comfort != null && `Comfort+ ${a.comfort}`,
    a.main != null && `Main ${a.main}`, a.standby != null && `${a.standby} on standby`, a.note,
  ].filter(Boolean);
  const payload = { title: `Loads for ${out.flight} from ${me.name}`, body: parts.join(', '), tag: `req-${out.id}`, url: '/?tab=requests' };
  const notify = s && !s.off ? [{ member: out.asker, subscription: s.sub, payload }] : [];
  const inbox = out.asker !== me.id ? [{ member: out.asker, payload, kind: 'answer', ring: !s?.off }] : [];
  return { request: out.request, notify, inbox };
}

async function remove(me, reqId, admin = false) {
  return changeFeed(feed => {
    const r = feed.requests.find(x => x.id === reqId);
    if (!r) return { ok: true };
    if (!canRemoveRequest(r, me.id, admin)) {
      throw new RequestError(r.by === me.id
        ? 'Other people have shared loads on this, so it stays until the day after the flight.'
        : 'Only the person who asked can remove this request.', 403);
    }
    feed.requests = feed.requests.filter(x => x.id !== reqId);
    return { ok: true };
  });
}

async function removeAnswer(me, reqId, answerId, admin = false) {
  return changeFeed(feed => {
    const r = feed.requests.find(x => x.id === reqId);
    const a = r && r.answers.find(x => x.id === answerId);
    if (!a) return { ok: true };
    if (!canRemoveAnswer(a, me.id, admin)) throw new RequestError('You can only delete loads you shared.', 403);
    r.answers = r.answers.filter(x => x.id !== answerId);
    // Loads shared without a request disappear with their last answer.
    if (r.shared && !r.answers.length) feed.requests = feed.requests.filter(x => x.id !== reqId);
    return { ok: true };
  });
}

// mode: 'off' | 'answers' (answers to my requests) | 'all' (also every new request)
// app: true from the iPhone app, which has no browser push: the choice is kept without a subscription
// (its notifications reach the bell, and from there the phone through Apple push).
async function setPush(me, subscription, mode, app = false) {
  return change(SUBS_KEY, {}, SUBS_TTL, subs => {
    if (!subs[me.id] && Object.keys(subs).length >= MAX_SUBS) throw new RequestError('Notifications are full right now.');
    // "Off" is kept as a choice of its own, or answers would go on ringing on their iPhone.
    const onApp = app || Boolean(subs[me.id]?.app);
    if (mode === 'off') subs[me.id] = { sub: null, all: false, off: true, app: onApp };
    else if (!subscription?.endpoint && !app) delete subs[me.id];
    else subs[me.id] = { sub: subscription?.endpoint ? subscription : subs[me.id]?.sub || null, all: mode === 'all', app: onApp };
    return { notify: modeOf(subs[me.id]) || 'off' };
  });
}

// An account was revoked or deleted: remove its requests, answers and notifications.
async function purgeUser(userId) {
  await changeFeed(feed => {
    feed.requests = feed.requests.filter(r => r.by !== userId);
    feed.requests.forEach(r => { r.answers = r.answers.filter(a => a.by !== userId); });
  });
  await dropPush(userId);
}

// This browser can't be reached any more. A choice made in the iPhone app stays: it decides what rings there.
async function dropSub(memberId) {
  return change(SUBS_KEY, {}, SUBS_TTL, subs => {
    if (subs[memberId]?.app) subs[memberId].sub = null; else delete subs[memberId];
  }).catch(() => {});
}
// Signed out on this browser: it stops ringing for their requests (a choice made in the iPhone app stays).
async function forgetEndpoint(memberId, endpoint) {
  if (!memberId || !endpoint) return;
  return change(SUBS_KEY, {}, SUBS_TTL, subs => {
    if (subs[memberId]?.sub?.endpoint !== endpoint) return;
    if (subs[memberId].app) subs[memberId].sub = null; else delete subs[memberId];
  });
}
async function dropPush(memberId) {
  return change(SUBS_KEY, {}, SUBS_TTL, subs => { delete subs[memberId]; }).catch(() => {});
}

// Browser push subscriptions people turned on for Requests (account id -> subscription), for the admin's notices.
async function pushSubs() {
  const subs = await read(SUBS_KEY, {});
  return Object.fromEntries(Object.entries(subs || {}).filter(([, s]) => s?.sub?.endpoint).map(([id, s]) => [id, s.sub]));
}

// The newest shared loads for one flight: { open, standby (null when not given), at }, or null.
async function latestLoads(flight, date) {
  const feed = await read(FEED_KEY, freshFeed());
  const r = feed.requests.find(x => x.flight === flight && x.date === date && (x.answers || []).length);
  const a = r && r.answers[r.answers.length - 1];
  if (!a) return null;
  const seats = ['first', 'comfort', 'main'].map(k => a[k]).filter(v => Number.isFinite(Number(v)) && v !== null && v !== '');
  if (!seats.length) return null;
  return { open: seats.reduce((n, v) => n + Number(v), 0), standby: a.standby != null && a.standby !== '' ? Number(a.standby) : null, at: a.at };
}
// The same in a few words for the Lock Screen ("16 open · 6 on standby").
const loadsText = l => (l ? `${l.open} open${l.standby != null ? ` · ${l.standby} on standby` : ''}` : null);

module.exports = {
  latestLoads, loadsText,
  RequestError, list, ask, askMany, answer, shareLoads, remove, removeAnswer, setPush, dropPush, dropSub, forgetEndpoint, purgeUser, pushSubs,
  persistent: () => store.enabled,
};
