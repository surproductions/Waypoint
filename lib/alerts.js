'use strict';
/*
 * Phone alerts for saved plans. Phones subscribe with Web Push; a free
 * scheduler (cron-job.org) calls /api/alerts/run every 10 minutes, which
 * checks watched flights near their departure and pushes anything that
 * changed: delays, gate changes, cancellations, departures and arrivals.
 */
const webpush = require('web-push');
const crypto = require('crypto');
const calm = require('./calm');
const prefs = require('./prefs');
const store = require('./store');
const span = require('./span');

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
    keys = (await store.need('vapid')) || null; // new keys would cut off every browser already subscribed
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
  const saved = (await store.need('watches')) || [];
  // Two requests can get here together; the second must not replace a list the first already changed.
  if (!watches) watches = new Map(saved.map(w => [w.id, w]));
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

// Someone signed out on a browser: that browser stops getting their flight alerts. Their other phones keep theirs,
// and the website makes new ones for this browser when they sign in again.
async function forgetEndpoint(user, endpoint) {
  if (!user || !endpoint) return 0;
  await load();
  let n = 0;
  for (const w of [...watches.values()]) if (w.user === user && w.subscription?.endpoint === endpoint) { watches.delete(w.id); n++; }
  if (n) await save();
  return n;
}

// An account was revoked or deleted: its flight alerts stop.
async function purgeUser(user) {
  await load();
  for (const w of [...watches.values()]) if (w.user === user) watches.delete(w.id);
  await save();
}

// Returns { ok, status, detail }; status 404/410 means the phone unsubscribed. level: how loudly it arrives (lib/calm.js);
// public/sw.js shows a silent one without a sound, and phones may take their time with it.
async function send(subscription, payload, level = 'normal') {
  await vapid();
  const quiet = level === 'silent';
  try {
    const r = await webpush.sendNotification(subscription, JSON.stringify(quiet ? { ...payload, silent: true } : payload), { TTL: 3600, urgency: quiet ? 'normal' : 'high' });
    return { ok: true, status: r.statusCode };
  } catch (e) {
    const detail = String(e.body || e.message || '').slice(0, 200);
    console.warn('Push failed:', e.statusCode, detail);
    return { ok: false, status: e.statusCode || 0, detail, gone: e.statusCode === 404 || e.statusCode === 410 };
  }
}

// The same gate written two ways ("12" from one source, "B12" from another, when a lookup falls back to another
// service) isn't a gate change (the website's sameGate and the app's GateMemory use the same rule).
function sameGate(a, b) {
  a = String(a || '').replace(/\s+/g, '').toUpperCase();
  b = String(b || '').replace(/\s+/g, '').toUpperCase();
  if (a === b) return true;
  const [short, long] = a.length < b.length ? [a, b] : [b, a];
  return !!short && long.endsWith(short) && /^\p{L}*$/u.test(long.slice(0, long.length - short.length));
}

// Compare the new status with the last one we saw and describe what changed: [{ text, kind (lib/calm.js), cancelled }].
function changes(prev = {}, now) {
  const out = [];
  const say = (text, kind = 'flight', cancelled = false) => out.push({ text, kind, cancelled });
  if (now.cancelled && !prev.cancelled) say('Cancelled', 'flight', true);
  if (now.delay >= 15 && Math.abs((prev.delay || 0) - now.delay) >= 15) {
    say(`Delayed ${span(now.delay)}${now.est ? `, now leaving ${now.est}` : ''}${now.why && now.why.late ? `. ${now.why.text.replace(/\.$/, '')}` : ''}`);
  } else if (prev.delay >= 15 && now.delay < 10) say('Back on time');
  if (now.gate && !sameGate(now.gate, prev.gate)) say(prev.gate ? `Gate changed ${prev.gate} → ${now.gate}` : `Gate ${now.gate}`);
  // A delay the airline hasn't posted yet: the plane can't be there in time, or the FAA is holding flights (lib/why.js).
  // Once per reason; a late plane that still leaves enough time to turn around isn't worth a note.
  const soon = now.why && !now.why.late && ['plane', 'stop', 'closed'].includes(now.why.kind) ? now.why.kind : '';
  if (soon && !prev.heads?.includes(soon)) say(now.why.text.replace(/\.$/, ''));
  // The airline put a smaller or bigger plane on it (lib/planes.js), or changed it back.
  if (now.swap && prev.swap?.key !== now.swap.key) say(now.swap.text);
  else if (!now.swap && prev.swap && now.plane?.src === prev.swap.src) say(`The plane changed back: ${now.plane.name}, about ${now.plane.seats} seats`);
  if (now.status === 'active' && prev.status !== 'active' && prev.status) say('Departed', 'moves');
  if (now.status === 'landed' && prev.status !== 'landed') say(`Landed${now.baggage ? `, bags at ${now.baggage}` : ''}`, 'moves');
  return out;
}

// To save flight-data requests, a flight more than 3 hours before departure, or in the air
// with more than an hour to go, is checked every 30 minutes instead of every 10.
// Remembered per flight (memory; a restart just means one extra check).
const SLOW_EVERY = 29 * 60e3;
const lastCheck = new Map();
// The latest departure delay seen for a flight, in ms (its landing moves with it).
const lateBy = st => Math.max(0, Number(st?.delay) || 0) * 60e3;
// The flight's times moved by that delay (when its bell notes expire, and when it stops being checked).
const shifted = (f, st) => {
  const d = lateBy(st);
  return d ? { ...f, depAbs: f.depAbs ? f.depAbs + d : f.depAbs, arrAbs: f.arrAbs ? f.arrAbs + d : f.arrAbs } : f;
};
// Checked until an hour after it lands, its timetable landing moved by the latest delay: a flight 2 hours late used to
// stop being checked an hour after its timetable landing, so its "Landed" alert never came. One last seen in the air
// with no delay reported is given 3 more hours.
function endOf(f, st) {
  const dep = f.depAbs || Date.parse(`${f.date}T12:00:00Z`);
  const end = (f.arrAbs || dep + 6 * 3600e3) + lateBy(st) + 3600e3;
  return st?.status === 'active' && !lateBy(st) ? end + 3 * 3600e3 : end;
}
function due(f, prev, now) {
  const dep0 = f.depAbs || Date.parse(`${f.date}T12:00:00Z`);
  const dep = dep0 + lateBy(prev);
  const arr = (f.arrAbs || dep0 + 6 * 3600e3) + lateBy(prev);
  const far = dep - now > 3 * 3600e3;
  const cruising = prev?.status === 'active' && arr - now > 3600e3;
  if (!far && !cruising) return true;
  const k = `${f.flight}|${f.date}`;
  return !lastCheck.has(k) || now - lastCheck.get(k) >= SLOW_EVERY;
}

// When a flight leaves now: its timetable time plus the latest delay.
const leavesAt = (f, st) => (f.depAbs || 0) + (Number(st?.delay) || 0) * 60e3;
const flown = st => ['active', 'en-route', 'landed', 'arrived'].includes(String(st?.status || ''));
const inMin = ms => span(ms / 60e3);

// The first flight of each plan in a trip (A, B, C…), in order.
function plansOf(w) {
  const out = [];
  for (const f of w.flights) if (!out.some(p => p.option === f.option)) out.push(f);
  return out;
}

/*
 * Backup cascade: when Plan A can't work any more (cancelled, a connection that will be missed, or so late that a
 * backup now leaves first), say which backup to try, when it leaves and from which gate. Only before Plan A's first
 * flight has left, and once per reason and backup. Uses only the statuses this run already has.
 */
function cascade(w, now) {
  const plans = plansOf(w);
  if (plans.length < 2 || plans[0].option !== 'A') return null;
  const a = plans[0];
  const aSt = w.last[`${a.flight}|${a.date}`];
  if (!a.depAbs || flown(aSt) || now > leavesAt(a, aSt)) return null;
  const aLegs = w.flights.filter(f => f.option === 'A');
  const cancelled = aLegs.find(f => w.last[`${f.flight}|${f.date}`]?.cancelled);
  const missed = aLegs.find(f => w.last[`${f.flight}|${f.date}`]?.conn === 'missed');
  const late = Number(aSt?.delay) || 0;
  const usable = p => {
    const st = w.last[`${p.flight}|${p.date}`];
    return p.depAbs && !st?.cancelled && !flown(st) && leavesAt(p, st) - now >= 20 * 60e3;
  };
  let why = null;
  let b = null;
  if (cancelled || missed) {
    why = cancelled ? 'cancelled' : 'missed';
    b = plans.slice(1).find(usable);
  } else if (late >= 15) {
    why = 'late';
    // A backup that was meant to leave after Plan A but now leaves before it.
    b = plans.slice(1).find(p => usable(p) && p.depAbs > a.depAbs && leavesAt(p, w.last[`${p.flight}|${p.date}`]) < leavesAt(a, aSt));
  }
  if (!why || !b) return null;
  const memo = `${why}|${b.option}|${b.flight}|${b.date}`;
  if (w.last.__cascade === memo) return null;
  w.last.__cascade = memo;
  const bSt = w.last[`${b.flight}|${b.date}`];
  const when = bSt?.est || b.time || '';
  const gate = bSt?.gate ? ` from gate ${bSt.gate}` : '';
  const tail = `${b.flight}${when ? ` at ${when}` : ''} (in ${inMin(leavesAt(b, bSt) - now)})${gate}.`;
  const body = why === 'cancelled' ? `${cancelled.flight} is cancelled. Try Plan ${b.option}: ${tail}`
    : why === 'missed' ? `Plan A's connection in ${missed.arr} will likely be missed. Try Plan ${b.option}: ${tail}`
    : `${a.flight} is now ${late} min late, so Plan ${b.option} leaves first: ${tail}`;
  return {
    flight: b,
    note: { kind: 'backup', leaves: leavesAt(b, bSt), cancelled: why === 'cancelled' },
    payload: {
      title: `Switch to Plan ${b.option}? ${b.flight} ${b.dep}→${b.arr}`,
      body,
      tag: `plan-${w.id}`,
      url: `/?flight=${encodeURIComponent(b.flight)}&date=${b.date}`,
    },
  };
}

/*
 * Last call: about 45 minutes before Plan A's first flight leaves (a 30–55 minute window, so one 10-minute run
 * always lands in it), one reminder to check loads on the employee travel site. Once per flight; people can turn it
 * off (prefs lastCall false). The link opens the flight with Check loads ready (loads=1).
 */
function lastCall(w, now) {
  const a = plansOf(w)[0];
  if (!a?.depAbs) return null;
  const key = `${a.flight}|${a.date}`;
  const st = w.last[key];
  const mins = (leavesAt(a, st) - now) / 60e3;
  if (mins > 55 || mins < 30 || st?.cancelled || flown(st) || w.last.__lastCall === key) return null;
  w.last.__lastCall = key;
  const backup = plansOf(w).slice(1).find(p => p.depAbs && leavesAt(p, w.last[`${p.flight}|${p.date}`]) > now + 30 * 60e3);
  const when = st?.est || a.time || '';
  return {
    flight: a,
    note: { leaves: leavesAt(a, st), reminder: 'last' },
    payload: {
      title: `Last call: check loads for ${a.flight}`,
      body: `${a.flight} ${a.dep}→${a.arr} leaves${when ? ` at ${when}` : ''}${st?.gate ? ` from gate ${st.gate}` : ''}. `
        + `Take a last look at the loads on your employee travel site${backup ? `. Your backup: ${backup.flight} at ${w.last[`${backup.flight}|${backup.date}`]?.est || backup.time}` : ''}.`,
      tag: `lastcall-${key}`,
      url: `/?flight=${encodeURIComponent(a.flight)}&date=${a.date}&loads=1`,
    },
  };
}

/*
 * Look again (Dec 2026): loads change a lot close to the flight, so Plan A gets a reminder the day before (in the
 * daytime at its airport) and about 3 hours before, on top of the last call. Each goes out once per flight, needs no
 * flight lookup, and is skipped when the person just told Waypoint what they saw (lib/seen.js; seen = their numbers for
 * this flight or null) or only just added the trip. prefs lastCall false turns all three off.
 */
const LOOKS = [
  { id: 'day', from: 28 * 60, to: 15 * 60, fresh: 12 * 60, settled: 120, daytime: true },
  { id: '3h', from: 190, to: 140, fresh: 60, settled: 30 },
];
const LAST_CALL_FRESH = 20; // minutes: they looked just now, no last call needed
const minsSince = (seen, now) => (seen?.at ? (now - seen.at) / 60e3 : Infinity);
function lookAgain(w, now, seen = null) {
  const a = plansOf(w)[0];
  if (!a?.depAbs) return null;
  const key = `${a.flight}|${a.date}`;
  const st = w.last[key];
  if (st?.cancelled || flown(st)) return null;
  const mins = (leavesAt(a, st) - now) / 60e3;
  const look = LOOKS.find(l => mins <= l.from && mins > l.to);
  if (!look) return null;
  const memo = `${key}|${look.id}`;
  const told = Array.isArray(w.last.__looks) ? w.last.__looks : [];
  if (told.includes(memo) || minsSince(seen, now) < look.fresh || now - (w.created || 0) < look.settled * 60e3) return null;
  if (look.daytime) {
    // The clock at the departure airport, from its local time and the moment it leaves.
    const local = Date.parse(`${a.date}T${/^\d{2}:\d{2}$/.test(a.time || '') ? a.time : '12:00'}:00Z`);
    const hour = new Date(now + (Number.isFinite(local) ? local - a.depAbs : -5 * 3600e3)).getUTCHours();
    if (hour < 9 || hour > 20) return null;
  }
  w.last.__looks = [...told, memo].slice(-12);
  const when = st?.est || a.time || '';
  const last = seen ? `You last looked ${inMin(now - seen.at)} ago.` : '';
  return {
    flight: a,
    note: { leaves: leavesAt(a, st), reminder: look.id },
    payload: {
      title: look.id === 'day' ? `Tomorrow: check loads for ${a.flight}` : `Look again: loads for ${a.flight}`,
      body: look.id === 'day'
        ? `${a.flight} ${a.dep}→${a.arr} leaves${when ? ` at ${when}` : ''}. From today the numbers are worth a look. Open your employee travel site, then tell Waypoint what you saw.`
        : `${a.flight} ${a.dep}→${a.arr} leaves in about 3 hours${when ? `, at ${when}` : ''}. ${last || 'You have no numbers for it yet.'} Loads change a lot from now on.`,
      tag: `look-${memo}`,
      url: `/?flight=${encodeURIComponent(a.flight)}&date=${a.date}&loads=1`,
    },
  };
}

/**
 * Check every watched flight that is within 8 hours of departure (or in the
 * air) and push changes. getStatus(flight) -> { status, delay, est, gate,
 * cancelled, baggage, inboundLate, why, plane, swap } or null.
 */
// onSent(userId, payload, flight, note): also file the alert in that person's notification bell (note: how loudly, lib/calm.js).
// seenOf(userId, flight): what that person last saw on their travel site for it ({ at, … }) or null.
async function run(getStatus, onSent, seenOf = async () => null) {
  await load();
  const now = Date.now();
  let checked = 0;
  let sent = 0;
  let skipped = 0;
  for (const [k, t] of lastCheck) if (now - t > 86400e3) lastCheck.delete(k);
  const checkedNow = new Set();
  const told = new Set(); // one bell note per person per change, even when the website and the app both watch the trip
  // Bell note (and the iPhone's push through it) plus this watch's browser push. Returns false when the phone unsubscribed.
  const deliver = async (w, payload, f, note) => {
    const tk = `${w.user}|${payload.tag}|${payload.body}`;
    if (w.user && onSent && !told.has(tk)) { told.add(tk); await onSent(w.user, payload, f, note).catch(() => {}); }
    const level = calm.level(note, (await prefs.peek(w.user)).alerts, now);
    if (level === 'off') return true; // that kind is switched off: the bell has it, nothing else
    // iPhone app watches have no browser subscription: the bell note above goes out as an Apple push.
    if (!w.subscription?.endpoint) { sent++; return true; }
    const res = await send(w.subscription, await prefs.apply(w.user, payload), level);
    if (res.gone) { watches.delete(w.id); return false; }
    if (res.ok) sent++;
    return true;
  };
  for (const w of [...watches.values()]) {
    const active = w.flights.filter(f => {
      const dep = f.depAbs || Date.parse(`${f.date}T12:00:00Z`);
      return now >= dep - 8 * 3600e3 && now <= endOf(f, w.last[`${f.flight}|${f.date}`]);
    });
    const allDone = w.flights.every(f => {
      const st = w.last[`${f.flight}|${f.date}`];
      const end = Math.max(endOf(f, st), (f.arrAbs || (f.depAbs || Date.parse(`${f.date}T23:59:00Z`)) + 6 * 3600e3) + 3600e3);
      return now > end;
    });
    if (allDone) { watches.delete(w.id); continue; }
    let alive = true;
    // Every due flight's status first, then what changed: a connection is judged against the next flight's own
    // delay from this run (judged one by one, the first look at a trip could say "will likely be missed" when the
    // connecting flight was just as late).
    const fresh = new Map();
    for (const f of active) {
      const key = `${f.flight}|${f.date}`;
      // Several people can watch one flight: once it's due this run, check it for all of them.
      if (!checkedNow.has(key) && !due(f, w.last[key], now)) { skipped++; continue; }
      checkedNow.add(key);
      lastCheck.set(key, now);
      let st = null;
      try { st = await getStatus(f); } catch { st = null; }
      checked++;
      if (st) fresh.set(key, st);
    }
    const latest = n => fresh.get(`${n.flight}|${n.date}`) || w.last[`${n.flight}|${n.date}`];
    for (const f of active) {
      const key = `${f.flight}|${f.date}`;
      const st = fresh.get(key);
      if (!st) continue;
      const before = w.last[key] || {};
      // A service that didn't name the plane this time says nothing about a swap.
      if (!st.swap && before.swap && st.plane?.src !== before.swap.src) st.swap = before.swap;
      const msgs = changes(before, st);
      st.heads = [...new Set([...(before.heads || []), ...(st.why && !st.why.late ? [st.why.kind] : [])])];
      // Tight connection: the next flight in the same option leaves soon after this one lands.
      const next = w.flights.find(n => n.option === f.option && n.dep === f.arr && n.depAbs && f.depAbs && n.depAbs > f.depAbs);
      if (next && f.arrAbs && !st.cancelled) {
        // Against when the next flight really leaves (its own delay too): both late is often still a connection.
        const spare = Math.round((leavesAt(next, latest(next)) - (f.arrAbs + lateBy(st))) / 60e3);
        const level = spare < 0 ? 'missed' : spare < 40 ? 'tight' : 'ok';
        if (level !== 'ok' && level !== (before.conn || 'ok')) {
          msgs.push({
            text: level === 'missed'
              ? `Your connection to ${next.flight} in ${f.arr} will likely be missed. Open Waypoint for Plan B`
              : `Only ${spare} min to connect to ${next.flight} in ${f.arr}`,
            kind: 'backup', leaves: leavesAt(next, latest(next)),
          });
        }
        st.conn = level;
      }
      w.last[key] = st;
      if (!msgs.length) continue;
      // All of it in one notification, as loud as its most urgent part. What this person switched off is left out of it
      // and goes in the bell only (already read).
      const { alerts } = await prefs.peek(w.user);
      const heard = msgs.map(m => ({ ...m, leaves: m.leaves ?? leavesAt(f, st) })).map(m => ({ ...m, level: calm.level(m, alerts, now) }));
      for (const part of [heard.filter(m => m.level !== 'off'), heard.filter(m => m.level === 'off')]) {
        if (!part.length || !alive) continue;
        const loudest = calm.loudest(part.map(m => m.level));
        alive = await deliver(w, {
          title: `${f.flight} ${f.dep}→${f.arr}${w.flights.length > 1 ? ` (Plan ${f.option})` : ''}`,
          body: part.map(m => m.text).join('. '),
          tag: key,
          url: `/?flight=${encodeURIComponent(f.flight)}&date=${f.date}`,
        }, shifted(f, st), part.find(m => m.level === loudest));
      }
      if (!alive) break;
    }
    if (!alive) continue;
    // Plan A can't work any more → which backup to try; and the last call to check loads before Plan A leaves.
    const swap = cascade(w, now);
    const at = f => shifted(f, w.last[`${f.flight}|${f.date}`]);
    if (swap && !(alive = await deliver(w, swap.payload, at(swap.flight), swap.note))) continue;
    if ((await prefs.peek(w.user)).lastCall !== false) {
      const first = plansOf(w)[0];
      const seen = first ? await seenOf(w.user, first).catch(() => null) : null;
      const call = lookAgain(w, now, seen) || (minsSince(seen, now) >= LAST_CALL_FRESH ? lastCall(w, now) : null);
      if (call) await deliver(w, call.payload, at(call.flight), call.note);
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

module.exports = { vapid, setSubject, upsert, remove, forgetEndpoint, purgeUser, send, run, subsByUser, persistent: () => store.enabled, _test: { cascade, lastCall, lookAgain, changes, endOf, sameGate } };
