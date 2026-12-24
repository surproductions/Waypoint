'use strict';
/*
 * Apple push (APNs) for the iPhone app in ios/: every bell notification also goes to the person's
 * iPhones, and flights tracked as a Live Activity get Lock Screen / Dynamic Island updates.
 * Needs an Apple Developer account: APNS_KEY (the .p8 key's text), APNS_KEY_ID, APNS_TEAM_ID and
 * APNS_BUNDLE_ID (the app's bundle id). Without them everything here quietly does nothing.
 * Upstash: ap:<accountId> = [{ token, env, at }] (max 10 devices), la:all = [{ uid, token, env,
 * flight, date, dep, arr, at, last }] (Live Activities, dropped a day after the flight).
 * env is 'sandbox' for builds from Xcode, 'production' for TestFlight and the App Store.
 */
const http2 = require('http2');
const crypto = require('crypto');
const store = require('./store');
const prefs = require('./prefs');
const calm = require('./calm');

const KEY = (process.env.APNS_KEY || '').replace(/\\n/g, '\n').trim();
const KEY_ID = (process.env.APNS_KEY_ID || '').trim();
const TEAM_ID = (process.env.APNS_TEAM_ID || '').trim();
const BUNDLE = (process.env.APNS_BUNDLE_ID || 'app.waypoint.standby').trim();
const ready = () => Boolean(KEY && KEY_ID && TEAM_ID);

/* ---------- the signed token APNs wants (renewed every 50 minutes) ---------- */
let jwt = null;
function token() {
  if (jwt && Date.now() - jwt.at < 50 * 60e3) return jwt.value;
  const b64 = o => Buffer.from(JSON.stringify(o)).toString('base64url');
  const head = b64({ alg: 'ES256', kid: KEY_ID });
  const body = b64({ iss: TEAM_ID, iat: Math.floor(Date.now() / 1000) });
  const sig = crypto.sign('sha256', Buffer.from(`${head}.${body}`), { key: KEY, dsaEncoding: 'ieee-p1363' }).toString('base64url');
  jwt = { value: `${head}.${body}.${sig}`, at: Date.now() };
  return jwt.value;
}

const sessions = {};
function session(env) {
  const host = env === 'sandbox' ? 'https://api.sandbox.push.apple.com' : 'https://api.push.apple.com';
  if (!sessions[env] || sessions[env].closed || sessions[env].destroyed) {
    sessions[env] = http2.connect(host);
    sessions[env].on('error', () => { sessions[env] = null; });
    sessions[env].setTimeout(5 * 60e3, () => { sessions[env]?.close(); sessions[env] = null; });
  }
  return sessions[env];
}

// One push. Resolves { status, reason }; 410 / BadDeviceToken mean the token is gone.
function send(env, deviceToken, payload, headers = {}) {
  return new Promise(resolve => {
    let req;
    try {
      req = session(env).request({
        ':method': 'POST', ':path': `/3/device/${deviceToken}`,
        authorization: `bearer ${token()}`, 'apns-topic': BUNDLE, 'apns-push-type': 'alert', 'apns-priority': '10',
        ...headers,
      });
    } catch (e) { resolve({ status: 0, reason: e.message }); return; }
    let status = 0, data = '';
    req.setTimeout(10000, () => { req.close(); resolve({ status: 0, reason: 'timeout' }); });
    req.on('response', h => { status = h[':status']; });
    req.on('data', c => { data += c; });
    req.on('end', () => { let reason = ''; try { reason = JSON.parse(data).reason || ''; } catch {} resolve({ status, reason }); });
    req.on('error', e => resolve({ status: 0, reason: e.message }));
    req.end(JSON.stringify(payload));
  });
}
const gone = r => r.status === 410 || /BadDeviceToken|Unregistered|DeviceTokenNotForTopic/.test(r.reason);

/* ---------- devices ---------- */
const cleanToken = t => (/^[0-9a-f]{32,200}$/i.test(String(t || '')) ? String(t).toLowerCase() : null);
const cleanEnv = e => (e === 'sandbox' ? 'sandbox' : 'production');
async function devices(uid) { return (await store.need('ap:' + uid)) || []; }
async function register(uid, rawToken, env) {
  const t = cleanToken(rawToken);
  if (!t) throw Object.assign(new Error('Not a device token.'), { status: 400 });
  // An iPhone belongs to whoever signed in on it last: someone whose session ended without signing out (revoked, or
  // no signal) must not keep sending their notifications to it.
  const owner = await store.need('apo:' + t);
  if (owner && owner !== uid) await unregister(owner, t);
  if (owner !== uid) await store.set('apo:' + t, uid, 400 * 86400);
  const list = (await devices(uid)).filter(d => d.token !== t);
  list.unshift({ token: t, env: cleanEnv(env), at: Date.now() });
  await store.set('ap:' + uid, list.slice(0, 10), 400 * 86400);
  return { ok: true, ready: ready() };
}
async function unregister(uid, rawToken) {
  const t = cleanToken(rawToken);
  await store.set('ap:' + uid, (await devices(uid)).filter(d => d.token !== t), 400 * 86400);
}

// A bell notification → a banner on each of the person's iPhones. url tells the app what to open; unread is the
// number for the app icon (0 when the person turned the number off); level is how loudly it arrives (lib/calm.js).
const LEVELS = { urgent: 'time-sensitive', normal: 'active', silent: 'passive' };
async function notify(uid, item, unread, level = 'normal') {
  if (!ready() || !uid || uid === 'admin') return;
  const list = await devices(uid);
  if (!list.length) return;
  const flight = /[?&]flight=/.test(item.url || '');
  const payload = {
    aps: {
      alert: { title: item.title, body: item.body }, ...(level === 'silent' ? {} : { sound: 'default' }),
      'thread-id': item.kind || 'waypoint', category: flight ? 'WP_FLIGHT' : 'WP_GENERAL',
      'interruption-level': LEVELS[level] || 'active',
      ...(await badgeFor(uid, unread)),
    },
    url: item.url || '/',
  };
  await sendAll(uid, list, payload, level === 'silent' ? { 'apns-priority': '5' } : undefined);
}
async function badgeFor(uid, unread) {
  if (!Number.isInteger(unread)) return {};
  return { badge: (await prefs.peek(uid)).badge === false ? 0 : Math.max(0, unread) };
}
async function sendAll(uid, list, payload, headers) {
  const dead = [];
  for (const d of list) {
    const r = await send(d.env, d.token, payload, headers);
    if (gone(r)) dead.push(d.token);
  }
  if (dead.length) await store.set('ap:' + uid, list.filter(d => !dead.includes(d.token)), 400 * 86400);
}
// Notifications read or deleted (on the website, the watch or another iPhone): just the new number on the app icon,
// with no banner or sound. Skipped when the number is off (the app keeps it at 0 itself).
async function badge(uid, unread) {
  if (!ready() || !uid || uid === 'admin' || !Number.isInteger(unread)) return;
  if ((await prefs.peek(uid)).badge === false) return;
  const list = await devices(uid);
  if (list.length) await sendAll(uid, list, { aps: { badge: Math.max(0, unread) } }, { 'apns-priority': '5' });
}

// "Send a test notification" in the iPhone app: one banner to this person's iPhones.
async function test(uid) {
  if (!ready()) return { ready: false, devices: 0, sent: 0 };
  const list = await devices(uid);
  let sent = 0;
  for (const d of list) {
    const r = await send(d.env, d.token, {
      aps: { alert: { title: 'Waypoint test', body: 'Notifications are working on this iPhone.' }, sound: 'default', category: 'WP_GENERAL' },
      url: '/',
    });
    if (r.status === 200) sent++;
  }
  return { ready: true, devices: list.length, sent };
}

/* ---------- Live Activities ---------- */
const LA_KEY = 'la:all';
async function activities() { return (await store.need(LA_KEY)) || []; }
async function saveActivities(list) { await store.set(LA_KEY, list, 7 * 86400); }
// One change at a time, each on the newest list.
let laLock = Promise.resolve();
function changeActivities(fn) {
  const next = laLock.catch(() => {}).then(async () => { const list = await fn(await activities()); await saveActivities(list); return list; });
  laLock = next;
  return next;
}
async function trackActivity(uid, b) {
  const t = cleanToken(b.token);
  const flight = String(b.flight || '').toUpperCase();
  if (!t || !/^[A-Z0-9]{2}\d{1,4}[A-Z]?$/.test(flight) || !/^\d{4}-\d{2}-\d{2}$/.test(b.date || '')) {
    throw Object.assign(new Error('Missing flight details.'), { status: 400 });
  }
  await changeActivities(all => {
    const list = all.filter(a => a.token !== t);
    if (list.filter(a => a.uid === uid).length >= 10) throw Object.assign(new Error('You can track up to 10 flights on the Lock Screen.'), { status: 400 });
    list.push({ uid, token: t, env: cleanEnv(b.env), flight, date: b.date, dep: String(b.dep || '').toUpperCase().slice(0, 3), arr: String(b.arr || '').toUpperCase().slice(0, 3), depAbs: Number(b.depAbs) || null, at: Date.now(), last: null, prev: null });
    return list;
  });
  return { ok: true, ready: ready() };
}
async function stopActivity(uid, rawToken) {
  const t = cleanToken(rawToken);
  await changeActivities(l => l.filter(a => !(a.uid === uid && a.token === t)));
}

// What changed enough to light up the screen (the rest update quietly), as loud as the same news in a notification:
// landing never lights it up, nor does anything in quiet hours that can wait.
function alertFor(prev, s, alerts) {
  if (!prev) return null;
  const cancelled = s.phase === 'cancelled';
  const how = calm.level({ kind: s.phase === 'landed' ? 'moves' : 'flight', leaves: s.depAbs, cancelled }, alerts);
  if (how === 'off' || how === 'silent') return null;
  if (s.phase === 'cancelled' && prev.phase !== 'cancelled') return 'This flight was cancelled.';
  if (s.depGate && prev.depGate && s.depGate !== prev.depGate) return `Gate changed from ${prev.depGate} to ${s.depGate}.`;
  if (s.delayMin - prev.delayMin >= 15) return `Now leaving at ${s.depTime} (${s.delayMin} min late).`;
  return null;
}

// Called by the 10-minute alerts run. statusOf({ flight, date, dep, arr }) → content state or null
// (same shape as FlightAttributes.ContentState in ios/Shared). Only changes are pushed; flights more
// than 6 hours away are skipped to save flight-data lookups.
// ownOf(activity, state) → extra keys for that person only (the seats they saw), or {}.
async function updateActivities(statusOf, ownOf = async () => ({})) {
  if (!ready()) return { activities: 0, sent: 0 };
  const today = new Date(Date.now() - 36 * 3600e3).toISOString().slice(0, 10);
  const list = (await activities()).filter(a => a.date >= today);
  let sent = 0;
  const byFlight = new Map();
  for (const a of list) {
    const k = `${a.flight}|${a.date}|${a.dep}`;
    if (a.depAbs && Date.now() < a.depAbs - 6 * 3600e3) continue;
    if (!byFlight.has(k)) byFlight.set(k, await statusOf(a).catch(() => null));
    const base = byFlight.get(k);
    if (!base) continue;
    const full = { ...base, ...(await ownOf(a, base).catch(() => ({}))) };
    // Times written the way this person reads them (12- or 24-hour).
    const state = await prefs.apply(a.uid, { ...full, alert: alertFor(a.prev, base, (await prefs.peek(a.uid)).alerts) }, ['depTime', 'arrTime', 'boardTime', 'alert']);
    const sig = JSON.stringify(full);
    // Unchanged: still sent about every 30 minutes, with a new "as of" time, so the card isn't shown as out of date.
    if (sig === a.last && Date.now() - (a.sentAt || 0) < 28 * 60e3) continue;
    const done = state.phase === 'landed' || state.phase === 'cancelled';
    const now = Math.floor(Date.now() / 1000);
    const r = await send(a.env, a.token, {
      aps: {
        timestamp: now, event: done ? 'end' : 'update', 'content-state': { ...state, asOf: Date.now() },
        ...(done ? { 'dismissal-date': now + 2 * 3600 } : { 'stale-date': now + 40 * 60 }),
        ...(state.alert ? { alert: { title: `${a.flight} ${state.statusText}`, body: state.alert } } : {}),
      },
    }, { 'apns-push-type': 'liveactivity', 'apns-topic': `${BUNDLE}.push-type.liveactivity`, 'apns-priority': state.alert ? '10' : '5' });
    if (gone(r) || done) a.dead = true;
    else { a.last = sig; a.prev = base; a.sentAt = Date.now(); }
    if (r.status === 200) sent++;
  }
  // Checking every flight takes a while: a Live Activity started or stopped meanwhile stays that way.
  const done = new Map(list.map(a => [a.token, a]));
  const kept = await changeActivities(l => l.filter(a => a.date >= today).map(a => done.get(a.token) || a).filter(a => !a.dead));
  return { activities: kept.length, sent };
}

async function purge(uid) {
  await store.del('ap:' + uid).catch(() => {});
  await changeActivities(l => l.filter(a => a.uid !== uid));
}

module.exports = { ready, register, unregister, notify, badge, test, trackActivity, stopActivity, updateActivities, purge, BUNDLE };
