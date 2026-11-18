'use strict';
/*
 * Phone alerts for saved plans. Phones subscribe with Web Push; a free
 * scheduler (cron-job.org) calls /api/alerts/run every 10 minutes, which
 * checks watched flights near their departure and pushes anything that
 * changed: delays, gate changes, cancellations, departures and arrivals.
 */
const webpush = require('web-push');
const crypto = require('crypto');
const prefs = require('./prefs');
const store = require('./store');

let keys = null;
let watches = null; // id -> watch

// Apple's push service needs a real contact: the site's own https address.
let subject = (process.env.VAPID_SUBJECT || '').trim() || null;
const setSubject = host => { if (!subject && host) subject = `https://${host}`; };

async function vapid() {
  if (keys) {
    webpush.setVapidDetails(subject || 'mailto:waypoint@example.com', keys.publicKey, keys.privateKey);
    return keys;
  }
  if (process.env.VAPID_PUBLIC_KEY && process.env.VAPID_PRIVATE_KEY) {
    keys = { publicKey: process.env.VAPID_PUBLIC_KEY, privateKey: process.env.VAPID_PRIVATE_KEY };
  } else {
    keys = (await store.get('vapid')) || null;
    if (!keys) {
      keys = webpush.generateVAPIDKeys();
      await store.set('vapid', keys, 10 * 365 * 86400);
    }
  }
  webpush.setVapidDetails(subject || 'mailto:waypoint@example.com', keys.publicKey, keys.privateKey);
  return keys;
}

async function load() {
  if (watches) return watches;
  const saved = (await store.get('watches')) || [];
  watches = new Map(saved.map(w => [w.id, w]));
  return watches;
}
async function save() {
  await store.set('watches', [...watches.values()], 60 * 86400);
}

async function upsert({ id, subscription, plan, user }) {
  await load();
  const flights = [];
  plan.options.forEach((o, oi) => o.segments.forEach(s => {
    if (flights.length < 8 && !flights.some(f => f.flight === s.flight && f.date === s.date)) {
      flights.push({ flight: s.flight, date: s.date, dep: s.dep, arr: s.arr, time: s.time,
        depAbs: s.depAbs || null, arrAbs: s.arrAbs || null, option: String.fromCharCode(65 + oi) });
    }
  }));
  const existing = id && watches.get(id);
  const watch = {
    id: existing ? id : crypto.randomBytes(9).toString('base64url'),
    subscription,
    user: user || existing?.user || null,
    title: plan.title,
    flights,
    last: existing?.last || {},
    created: existing?.created || Date.now(),
  };
  watches.set(watch.id, watch);
  await save();
  return watch.id;
}

async function remove(id) {
  await load();
  watches.delete(id);
  await save();
}

// Returns { ok, status, detail }; status 404/410 means the phone unsubscribed.
async function send(subscription, payload) {
  await vapid();
  try {
    const r = await webpush.sendNotification(subscription, JSON.stringify(payload), { TTL: 3600, urgency: 'high' });
    return { ok: true, status: r.statusCode };
  } catch (e) {
    const detail = String(e.body || e.message || '').slice(0, 200);
    console.warn('Push failed:', e.statusCode, detail);
    return { ok: false, status: e.statusCode || 0, detail, gone: e.statusCode === 404 || e.statusCode === 410 };
  }
}

// Compare the new status with the last one we saw and describe what changed.
function changes(prev = {}, now) {
  const out = [];
  if (now.cancelled && !prev.cancelled) out.push('Cancelled');
  if (now.delay >= 15 && Math.abs((prev.delay || 0) - now.delay) >= 15) {
    out.push(`Delayed ${now.delay} min${now.est ? `, now leaving ${now.est}` : ''}`);
  } else if (prev.delay >= 15 && now.delay < 10) out.push('Back on time');
  if (now.gate && now.gate !== prev.gate) out.push(prev.gate ? `Gate changed ${prev.gate} → ${now.gate}` : `Gate ${now.gate}`);
  if (now.inboundLate >= 20 && !(prev.inboundLate >= 20)) {
    out.push(`Incoming plane is ${now.inboundLate} min late, so a delay is likely`);
  }
  if (now.status === 'active' && prev.status !== 'active' && prev.status) out.push('Departed');
  if (now.status === 'landed' && prev.status !== 'landed') out.push(`Landed${now.baggage ? `, bags at ${now.baggage}` : ''}`);
  return out;
}

// To save flight-data requests, a flight more than 3 hours before departure, or in the air
// with more than an hour to go, is checked every 30 minutes instead of every 10.
// Remembered per flight (memory; a restart just means one extra check).
const SLOW_EVERY = 29 * 60e3;
const lastCheck = new Map();
function due(f, prev, now) {
  const dep = f.depAbs || Date.parse(`${f.date}T12:00:00Z`);
  const arr = f.arrAbs || dep + 6 * 3600e3;
  const far = dep - now > 3 * 3600e3;
  const cruising = prev?.status === 'active' && arr - now > 3600e3;
  if (!far && !cruising) return true;
  const k = `${f.flight}|${f.date}`;
  return !lastCheck.has(k) || now - lastCheck.get(k) >= SLOW_EVERY;
}

/**
 * Check every watched flight that is within 8 hours of departure (or in the
 * air) and push changes. getStatus(flight) -> { status, delay, est, gate,
 * cancelled, baggage, inboundLate } or null.
 */
// onSent(userId, payload): also file the alert in that person's notification bell.
async function run(getStatus, onSent) {
  await load();
  const now = Date.now();
  let checked = 0;
  let sent = 0;
  let skipped = 0;
  for (const [k, t] of lastCheck) if (now - t > 86400e3) lastCheck.delete(k);
  const checkedNow = new Set();
  const told = new Set(); // one bell note per person per change, even when the website and the app both watch the trip
  for (const w of [...watches.values()]) {
    const active = w.flights.filter(f => {
      const dep = f.depAbs || Date.parse(`${f.date}T12:00:00Z`);
      const end = (f.arrAbs || dep + 6 * 3600e3) + 3600e3;
      return now >= dep - 8 * 3600e3 && now <= end;
    });
    const allDone = w.flights.every(f => now > (f.arrAbs || (f.depAbs || Date.parse(`${f.date}T23:59:00Z`)) + 6 * 3600e3) + 3600e3);
    if (allDone) { watches.delete(w.id); continue; }
    for (const f of active) {
      const key = `${f.flight}|${f.date}`;
      // Several people can watch one flight: once it's due this run, check it for all of them.
      if (!checkedNow.has(key) && !due(f, w.last[key], now)) { skipped++; continue; }
      checkedNow.add(key);
      lastCheck.set(key, now);
      let st = null;
      try { st = await getStatus(f); } catch { st = null; }
      checked++;
      if (!st) continue;
      const msgs = changes(w.last[key], st);
      // Tight connection: the next flight in the same option leaves soon after this one lands.
      const next = w.flights.find(n => n.option === f.option && n.dep === f.arr && n.depAbs && f.depAbs && n.depAbs > f.depAbs);
      if (next && f.arrAbs && !st.cancelled) {
        const spare = Math.round((next.depAbs - (f.arrAbs + (st.delay || 0) * 60e3)) / 60e3);
        const level = spare < 0 ? 'missed' : spare < 40 ? 'tight' : 'ok';
        const before = w.last[key]?.conn || 'ok';
        if (level !== 'ok' && level !== before) {
          msgs.push(level === 'missed'
            ? `Your connection to ${next.flight} in ${f.arr} will likely be missed. Open Waypoint for Plan B`
            : `Only ${spare} min to connect to ${next.flight} in ${f.arr}`);
        }
        st.conn = level;
      }
      w.last[key] = st;
      if (!msgs.length) continue;
      const payload = {
        title: `${f.flight} ${f.dep}→${f.arr}${w.flights.length > 1 ? ` (Plan ${f.option})` : ''}`,
        body: msgs.join('. '),
        tag: key,
        url: `/?flight=${encodeURIComponent(f.flight)}&date=${f.date}`,
      };
      const tk = `${w.user}|${key}|${payload.body}`;
      if (w.user && onSent && !told.has(tk)) { told.add(tk); await onSent(w.user, payload, f).catch(() => {}); }
      // iPhone app watches have no browser subscription: the bell note above goes out as an Apple push.
      if (!w.subscription?.endpoint) { sent++; continue; }
      const res = await send(w.subscription, await prefs.apply(w.user, payload));
      if (res.gone) { watches.delete(w.id); break; }
      if (res.ok) sent++;
    }
  }
  await save();
  return { watches: watches.size, checked, skipped, sent };
}

// Browser push subscriptions behind each account's flight alerts (account id -> [subscription]), for the admin's notices.
async function subsByUser() {
  await load();
  const out = new Map();
  for (const w of watches.values()) {
    if (!w.user || !w.subscription?.endpoint) continue;
    const list = out.get(w.user) || [];
    if (!list.some(x => x.endpoint === w.subscription.endpoint)) list.push(w.subscription);
    out.set(w.user, list);
  }
  return out;
}

module.exports = { vapid, setSubject, upsert, remove, send, run, subsByUser, persistent: () => store.enabled };
