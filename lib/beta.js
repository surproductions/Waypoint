'use strict';
/*
 * Beta tools (Nov 2026): the admin's switches, feedback people send, feature counts, the end-of-beta survey and a
 * log of notifications the admin sent out.
 * - Switches (cfg:beta): on = beta label + one-time welcome for testers; survey = the survey is open.
 * - Feedback (fb:all, newest 200): kind, text, the page it was sent from, app version, device. The admin sees who
 *   sent it, so they can reply.
 * - Feature counts (fu:<YYYY-MM>): per feature, how many times and how many people used it this month. People are
 *   counted with a salted, shortened hash of the account id, so the counts say nothing about who did what.
 *   Counted in memory and written once a minute (one Upstash write instead of one per tap).
 * - Survey (sv:responses): one answer per person, kept by the same kind of hash, so the admin sees the answers
 *   without names (people answer more honestly that way). Answering again replaces the earlier answer.
 * - Broadcasts (bc:log, newest 30): what the admin sent, to how many people, when.
 */
const crypto = require('crypto');
const store = require('./store');

const CFG = 'cfg:beta';
const DEFAULTS = { on: false, survey: false };
let cfg = { ...DEFAULTS };
let salt = null;
const switches = store.config(CFG, v => { if (v) cfg = { ...DEFAULTS, ...v }; });
const salted = store.config('cfg:betasalt', async v => {
  salt = v || crypto.randomBytes(16).toString('hex');
  if (!v) await store.set('cfg:betasalt', salt, 10 * 365 * 86400);
});
const ready = Promise.all([switches.ready, salted.ready]);
const hashId = id => crypto.createHash('sha256').update(`${salt}:${id}`).digest('base64url').slice(0, 10);
const month = (t = new Date()) => t.toISOString().slice(0, 7);
const clean = (v, max) => String(v ?? '').replace(/\r\n/g, '\n').trim().slice(0, max);

async function settings() { await ready; return { ...cfg }; }
async function setSettings(patch = {}) {
  await switches.sure();
  if (typeof patch.on === 'boolean') cfg.on = patch.on;
  if (typeof patch.survey === 'boolean') cfg.survey = patch.survey;
  await store.set(CFG, cfg, 10 * 365 * 86400);
  return { ...cfg };
}

/* ---------- features people use ---------- */
// The only names counted (anything else is ignored), with how the admin screen labels them.
const FEATURES = {
  'app:open': 'Opened Waypoint',
  'tab:plan': 'Home', 'tab:routes': 'Routes', 'tab:flight': 'Flights', 'tab:map': 'Map', 'tab:requests': 'Requests', 'tab:settings': 'Settings',
  'flight:lookup': 'Looked up a flight', 'flight:open': 'Opened a flight screen',
  'routes:search': 'Searched routes', 'routes:anywhere': 'Where can I go?', 'routes:loads': 'Shared loads board', 'routes:cost': 'Cost estimate',
  'board:dep': 'Departures board', 'board:arr': 'Arrivals board',
  'home:add': 'Added a flight to Home', 'home:refresh': 'Updated live status by hand', 'home:share': 'Shared a trip with family',
  'home:pdf': 'Saved a trip PDF', 'home:stays': 'Opened Hotel & car', 'home:stay-saved': 'Saved a hotel or car option',
  'alerts:on': 'Turned on notifications', 'loads:check': 'Opened the employee travel site', 'loads:ask': 'Asked for loads', 'loads:askAll': 'Asked for loads on every plan of a trip',
  'loads:answer': 'Shared loads', 'seen:save': 'Typed in the seats they saw (only counted, never the numbers)', 'price:live': 'Checked a live price', 'ask:chat': 'Used Ask Waypoint', 'ask:trip': 'Planned a trip',
  'log:add': 'Added to My flights', 'log:import': 'Imported travel history (My flights)', 'map:add': 'Added a place to My map', 'map:explore': 'Opened Explore',
  'feedback:sent': 'Sent feedback', 'survey:done': 'Answered the survey', 'activity:start': 'Started a Live Activity (app)', 'activity:auto': 'A Live Activity started by itself (app)',
  'tab:help': 'Help', 'help:search': 'Searched help', 'help:article': 'Read a help article', 'support:sent': 'Wrote to support',
  'listing:set': "Said I'm listing on a flight", 'commute:save': 'Saved a commute', 'commute:open': 'Used a commute card',
  'home:gethome': 'Get me home', 'home:overnight': 'Looked at tomorrow\'s first flights (overnight plan)', 'home:planA': 'Made a backup Plan A',
  'pack:add': 'Added a packing tip to the checklist', 'undo': 'Put back something just removed (Undo)',
  'home:backup': 'Added the next flight as a backup from the board', 'home:dayline': "Dragged the line of today's chances", 'home:airport': 'Kept the gate and countdown on screen (At the airport)', 'routes:result': 'Opened a result in Routes',
  'airport:lead': 'Chose when to be at the airport', 'airport:leave': 'Set a "Time to leave" reminder (app)',
  'theme:classic': 'Chose the Classic theme', 'theme:colorful': 'Chose the Colorful theme',
  'theme:midnight': 'Chose the Midnight theme', 'theme:sand': 'Chose the Sand theme',
};
const pending = new Map(); // `${month}|${name}` -> { n, a, ids: Set }
// names: one entry per use (the same name may repeat); at most 60 per call and 20 of one name, so a
// misbehaving phone can't inflate the counts much.
function record(userId, names, src) {
  if (!userId || !Array.isArray(names)) return 0;
  const m = month();
  const h = salt ? hashId(userId) : null;
  const uses = new Map();
  for (const name of names.slice(0, 60).map(String)) if (FEATURES[name]) uses.set(name, Math.min(20, (uses.get(name) || 0) + 1));
  let kept = 0;
  for (const [name, n] of uses) {
    const k = `${m}|${name}`;
    const p = pending.get(k) || { n: 0, a: 0, ids: new Set() };
    p.n += n;
    if (src === 'app') p.a += n;
    if (h) p.ids.add(h);
    pending.set(k, p);
    kept += n;
  }
  return kept;
}
let flushing = null;
async function flush() {
  if (flushing || !pending.size) return flushing;
  const batch = [...pending.entries()];
  pending.clear();
  // Couldn't be read or written right now: counted again with the next batch.
  const back = () => {
    for (const [k, p] of batch) {
      const q = pending.get(k);
      if (q) { q.n += p.n; q.a += p.a; p.ids.forEach(x => q.ids.add(x)); } else pending.set(k, p);
    }
  };
  flushing = (async () => {
    const byMonth = new Map();
    for (const [k, p] of batch) {
      const [m, name] = k.split('|');
      if (!byMonth.has(m)) byMonth.set(m, []);
      byMonth.get(m).push([name, p]);
    }
    for (const [m, rows] of byMonth) {
      const key = `fu:${m}`;
      const cur = (await store.need(key)) || mem.get(key) || {};
      for (const [name, p] of rows) {
        const r = cur[name] || { n: 0, a: 0, p: [] };
        r.n += p.n; r.a = (r.a || 0) + p.a;
        r.p = [...new Set([...(r.p || []), ...p.ids])].slice(0, 5000);
        cur[name] = r;
      }
      mem.set(key, cur);
      await store.set(key, cur, 400 * 86400).catch(() => {});
    }
  })().catch(back).finally(() => { flushing = null; });
  return flushing;
}
const mem = new Map(); // memory copy when Upstash is off
setInterval(() => { flush().catch(() => {}); }, 60e3).unref();

async function features(m = month()) {
  await flush().catch(() => {});
  const cur = (await store.get(`fu:${m}`).catch(() => null)) || mem.get(`fu:${m}`) || {};
  const rows = Object.entries(cur).filter(([name]) => FEATURES[name]).map(([name, r]) => ({
    name, label: FEATURES[name], uses: r.n || 0, app: r.a || 0, people: (r.p || []).length,
  }));
  rows.sort((a, b) => b.people - a.people || b.uses - a.uses);
  const unused = Object.keys(FEATURES).filter(name => !cur[name]).map(name => FEATURES[name]);
  return { month: m, rows, unused };
}

/* ---------- feedback ---------- */
const FB = 'fb:all';
const KINDS = { bug: 'Something is wrong', idea: 'Idea', like: 'Something I like', other: 'Other' };
const fbDaily = new Map(); // `${id}|${date}` -> count
async function readList(key) { return (await store.need(key)) || mem.get(key) || []; }
async function writeList(key, list, ttl) { mem.set(key, list); await store.set(key, list, ttl).catch(() => {}); }

async function addFeedback(user, body = {}) {
  const text = clean(body.text, 2000);
  if (text.length < 3) throw Object.assign(new Error('Type a few words first.'), { status: 400 });
  const day = new Date().toISOString().slice(0, 10);
  const k = `${user.id}|${day}`;
  if ((fbDaily.get(k) || 0) >= 10) throw Object.assign(new Error("That's 10 messages today. Thank you! Send more tomorrow."), { status: 429 });
  fbDaily.set(k, (fbDaily.get(k) || 0) + 1);
  if (fbDaily.size > 2000) for (const key of fbDaily.keys()) if (!key.endsWith(day)) fbDaily.delete(key);
  const item = {
    id: crypto.randomBytes(6).toString('base64url'), at: Date.now(), read: false,
    by: user.id, name: clean(user.name, 60), email: clean(user.email, 120),
    kind: KINDS[body.kind] ? body.kind : 'other', text,
    page: clean(body.page, 40), version: clean(body.version, 30), device: clean(body.device, 60), src: body.src === 'app' ? 'app' : 'web',
  };
  const list = await readList(FB);
  await writeList(FB, [item, ...list].slice(0, 200), 400 * 86400);
  return item;
}
const listFeedback = () => readList(FB);
async function changeFeedback(id, fn) {
  const list = await readList(FB);
  const out = fn(list);
  await writeList(FB, out, 400 * 86400);
  return out;
}
const removeFeedback = id => changeFeedback(id, l => (id === 'all' ? [] : l.filter(x => x.id !== id)));
const readFeedback = id => changeFeedback(id, l => l.map(x => (id === 'all' || x.id === id ? { ...x, read: true } : x)));

/* ---------- survey ---------- */
const SV = 'sv:responses';
const OFTEN = { daily: 'Most days', few: 'A few times a week', weekly: 'About once a week', less: 'Less than that' };
const MISS = {
  backups: 'Backups (Plan A, B, C)', status: 'Live flight status', alerts: 'Notifications for flights', loads: 'Shared loads',
  estimates: 'Standby estimates', family: 'Family link', stays: 'Hotel & car', cost: 'Cost estimates',
  log: 'My flights', anywhere: 'Where can I go?', app: 'iPhone app and Watch', pdf: 'Trip PDF',
};
const PAY = { no: "I wouldn't pay", '2.99': '$2.99 a month', '4.99': '$4.99 a month', '7.99': '$7.99 a month', yearly: "I'd rather pay yearly" };
const QUESTIONS = { often: OFTEN, miss: MISS, pay: PAY };

function cleanAnswers(a = {}) {
  const out = {
    often: OFTEN[a.often] ? a.often : null,
    miss: Array.isArray(a.miss) ? [...new Set(a.miss.filter(x => MISS[x]))].slice(0, 12) : [],
    pay: PAY[a.pay] ? a.pay : null,
    nps: Number.isInteger(a.nps) && a.nps >= 0 && a.nps <= 10 ? a.nps : null,
    missing: clean(a.missing, 1000),
    other: clean(a.other, 1000),
  };
  if (!out.often && !out.miss.length && !out.pay && out.nps == null && !out.missing && !out.other) {
    throw Object.assign(new Error('Answer at least one question first.'), { status: 400 });
  }
  return out;
}
async function answerSurvey(userId, answers, src) {
  await salted.sure();
  const all = (await store.need(SV)) || mem.get(SV) || {};
  all[hashId(userId)] = { a: cleanAnswers(answers), at: Date.now(), src: src === 'app' ? 'app' : 'web' };
  mem.set(SV, all);
  await store.set(SV, all, 400 * 86400).catch(() => {});
  return { ok: true };
}
async function surveyState(userId) {
  await salted.sure();
  const all = (await store.need(SV)) || mem.get(SV) || {};
  const mine = all[hashId(userId)];
  return { open: cfg.survey, answered: Boolean(mine), mine: mine ? mine.a : null };
}
async function surveyResults() {
  const all = Object.values((await store.need(SV)) || mem.get(SV) || {});
  const count = (field, opts) => Object.keys(opts).map(k => ({ key: k, label: opts[k], n: all.filter(r => r.a[field] === k).length }));
  const miss = Object.keys(MISS).map(k => ({ key: k, label: MISS[k], n: all.filter(r => (r.a.miss || []).includes(k)).length })).sort((x, y) => y.n - x.n);
  const scores = all.map(r => r.a.nps).filter(n => n != null);
  const promoters = scores.filter(n => n >= 9).length, detractors = scores.filter(n => n <= 6).length;
  // No times and no answer order: with a handful of testers, "just now" would say who wrote it.
  const texts = all.flatMap(r => [r.a.missing && { q: "What's missing", text: r.a.missing }, r.a.other && { q: 'Anything else', text: r.a.other }]
    .filter(Boolean)).sort((x, y) => x.q.localeCompare(y.q) || x.text.localeCompare(y.text));
  return {
    answers: all.length,
    often: count('often', OFTEN), pay: count('pay', PAY), miss,
    nps: scores.length ? { answers: scores.length, average: Math.round((scores.reduce((a, b) => a + b, 0) / scores.length) * 10) / 10,
      score: Math.round(((promoters - detractors) / scores.length) * 100) } : null,
    texts,
  };
}

/* ---------- broadcasts ---------- */
const BC = 'bc:log';
async function logBroadcast(entry) {
  const list = await readList(BC);
  await writeList(BC, [{ id: crypto.randomBytes(6).toString('base64url'), at: Date.now(), ...entry }, ...list].slice(0, 30), 400 * 86400);
}
const broadcasts = () => readList(BC);

module.exports = {
  settings, setSettings, record, flush, features, FEATURES,
  addFeedback, listFeedback, removeFeedback, readFeedback, KINDS,
  answerSurvey, surveyState, surveyResults, QUESTIONS,
  logBroadcast, broadcasts,
};
