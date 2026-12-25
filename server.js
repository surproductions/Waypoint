'use strict';
const express = require('express');
const path = require('path');
const {
  findItineraries, departuresForDay, arrivalsForDay, localParts, dayStart,
  normalizeRoute, operatesOn, instanceOn, hhmm, isStale, DAYS, utcOffset,
} = require('./lib/engine');
const weather = require('./lib/weather');
const adb = require('./lib/aerodatabox');
const { buildSchedule, verifyItineraries } = require('./lib/verify');
const store = require('./lib/store');
const beta = require('./lib/beta');
const help = require('./lib/help');
const support = require('./lib/support');
const explore = require('./lib/explore');
const inbox = require('./lib/inbox');
const prefs = require('./lib/prefs');
const apns = require('./lib/apns');
// Every bell notification also goes to the person's iPhones (the iOS app; needs the APNS_* keys).
inbox.onAdd((uid, item, unread) => apns.notify(uid, item, unread).catch(() => {}));
inbox.onRead((uid, unread) => apns.badge(uid, unread).catch(() => {}));
const credits = require('./lib/credits');
const livePrice = require('./lib/liveprice');
const flightAware = require('./lib/flightaware');
const openSky = require('./lib/opensky');
const odds = require('./lib/odds');
const fareWatch = require('./lib/farewatch');
const costs = require('./lib/costs');
const sync = require('./lib/sync');
const tripPlanner = require('./lib/tripplanner');
const places = require('./lib/places');
const airportSites = require('./lib/airportsites');
const fares = require('./lib/fares');
const span = require('./lib/span');
const calm = require('./lib/calm');
const dayText = require('./lib/day');
const alerts = require('./lib/alerts');
const requests = require('./lib/requests');
const accounts = require('./lib/accounts');
const keys = require('./lib/keys');
const crypto = require('crypto');
const quota = require('./lib/quota');
const listing = require('./lib/listing');
const seen = require('./lib/seen');
adb.onRequest(key => quota.gate('adb', key));
adb.onFull(() => quota.providerFull('adb'));
quota.setKeyLookup(service => keys.get(service === 'fa' ? 'flightaware' : service));
// Quota warnings (70%, 90%, used up) go to the admin's bell.
quota.onWarn(payload => inbox.add('admin', payload, 'info'));
const cabins = require('./lib/cabins.json');
const planes = require('./lib/planes');
const faa = require('./lib/faa');
const why = require('./lib/why');

const app = express();
const PORT = Number(process.env.PORT) || 3000;
const BASE = 'https://airlabs.co/api/v9';
const ROUTES_TTL_MS = 7 * 24 * 60 * 60 * 1000; // weekly patterns; AeroDataBox corrects the times
const LIVE_TTL_MS = 2 * 60 * 1000;
const MAX_PAGES = Number(process.env.MAX_PAGES) || 80;     // 80 x 50 rows = 4,000 on free keys
const PARALLEL_PAGES = 5;
let pageLimit = Number(process.env.ROUTES_PAGE_LIMIT) || 500;

const cache = new Map();
const inflight = new Map();

const VERSION = '2026-10-03.228';

// Always revalidate app files so phones pick up new versions right away.
const jsonBody = express.json({ limit: '200kb' });
// Synced lists (a long logbook) get a bigger allowance on their own route.
app.use((req, res, next) => (req.path.startsWith('/api/sync/') ? next() : jsonBody(req, res, next)));
// The website's code, converted once here instead of on every phone (lib/appjs.js).
const appJs = require('./lib/appjs');
appJs.build();
app.get('/app.js', appJs.serve);
app.use(express.static(path.join(__dirname, 'public'), {
  setHeaders: res => res.setHeader('Cache-Control', 'no-cache'),
}));

app.get('/api/version', (req, res) => res.json({ version: VERSION }));

/* ---------- sign-in: only verified airline emails (and the admin) can use the API ---------- */
app.set('trust proxy', 1);
const INTERNAL_TOKEN = crypto.randomBytes(24).toString('base64url'); // the Claude connector's own API calls
const COOKIE = 'wp_session';
const tokenOf = req => {
  const m = String(req.get('cookie') || '').match(new RegExp(`(?:^|;\\s*)${COOKIE}=([^;]+)`));
  return m ? decodeURIComponent(m[1]) : '';
};
function setSession(req, res, token, admin) {
  const maxAge = admin ? 12 * 3600 : 180 * 86400;
  res.setHeader('Set-Cookie', `${COOKIE}=${token ? encodeURIComponent(token) : ''}; Path=/; HttpOnly; SameSite=Lax; Max-Age=${token ? maxAge : 0}${req.secure ? '; Secure' : ''}`);
}
const ipOf = req => String(req.get('x-forwarded-for') || req.ip || '').split(',')[0].trim();

// Family links stay public: their live refresh may look up the flights in that shared plan.
async function sharedFlightAllowed(req) {
  const id = String(req.get('x-share-id') || '');
  if (req.method !== 'GET' || req.path !== '/flight' || !id) return false;
  const entry = shares.get(id) || await store.get('share:' + id);
  const flight = String(req.query.flight || '').toUpperCase();
  const options = Array.isArray(entry?.plan?.options) ? entry.plan.options : [];
  return options.some(o => Array.isArray(o?.segments) && o.segments.some(s => s?.flight === flight && s.date === req.query.date));
}
const PUBLIC_API = [/^\/version$/, /^\/auth\//, /^\/push\/key$/, /^\/alerts\/run$/, /^\/ics$/, /^\/logo\/[A-Z0-9]{2}$/, /^\/help$/, /^\/support\/public$/];
app.use('/api', async (req, res, next) => {
  try {
    req.auth = await accounts.session(tokenOf(req));
    if (req.auth) return next();
    if (req.get('x-internal') && req.get('x-internal') === INTERNAL_TOKEN) return next();
    if (PUBLIC_API.some(r => r.test(req.path))) return next();
    if (req.method === 'GET' && /^\/share\/[^/]+$/.test(req.path)) return next();
    if (await sharedFlightAllowed(req)) return next();
    res.status(401).json({ error: 'Please sign in.', signin: true });
  } catch (e) {
    next(e);
  }
});
// Flight-data quotas (lib/quota.js): each API request runs in a context that knows who asked.
// Lookups by people (not the admin) count toward the daily limit; when a limit stops a live
// lookup, the answer carries quotaNotice so the app can say why results are only saved ones.
const LOOKUPS = /^\/(search|flight|departures|arrivals|requests\/flights|live-price|anywhere)$/;
app.use('/api', async (req, res, next) => {
  let ctx;
  try {
    ctx = await quota.begin(req.auth?.user?.id, Boolean(req.auth?.admin), req.method === 'GET' && LOOKUPS.test(req.path));
  } catch { return next(); }
  const json = res.json.bind(res);
  res.json = body => json(ctx.blocked && body && typeof body === 'object' && !Array.isArray(body) && !body.error
    ? { ...body, quotaNotice: ctx.blocked } : body);
  res.on('finish', () => { quota.end(ctx); });
  quota.als.run(ctx, next);
});




class HttpError extends Error {
  constructor(message, status = 400) {
    super(message);
    this.status = status;
  }
}

// A slip in the code itself (not a message written for people): its wording means nothing to someone on a phone.
const isBug = err => err instanceof TypeError || err instanceof ReferenceError || err instanceof RangeError || err instanceof SyntaxError;
const wrap = fn => (req, res) =>
  fn(req, res).catch(err => {
    const status = err.status || 500;
    // A deliberate "not set up" / "service down" answer needs one line in the log; anything else the whole trace.
    if (status >= 500) console.error(err instanceof HttpError ? `${req.method} ${req.path}: ${err.message}` : err);
    const plain = !isBug(err) && err.message;
    res.status(status).json({ error: plain || "Something went wrong on Waypoint's side. Try again in a moment." });
  });

app.get('/api/auth/me', (req, res) => res.json({
  user: req.auth?.user || null, admin: Boolean(req.auth?.admin), setup: accounts.status(),
  keys: req.auth ? keys.available() : null,
}));
app.post('/api/auth/start', wrap(async (req, res) => {
  res.json(await accounts.start(req.body?.email, ipOf(req), req.body?.invite));
}));
// The app's join screen: is this invite code good? Checked before it asks for an email; nothing is used up.
app.post('/api/auth/invite', wrap(async (req, res) => {
  res.json(await accounts.checkInvite(req.body?.invite, ipOf(req)));
}));
app.post('/api/auth/verify', wrap(async (req, res) => {
  const out = await accounts.verify(req.body?.email, req.body?.code, req.body?.name, req.get('user-agent'), req.body?.invite);
  if (out.needsWork) return res.json({ needsWork: true, ticket: out.ticket });
  if (out.needsPersonal) return res.json({ needsPersonal: true, ticket: out.ticket });
  setSession(req, res, out.token, false);
  res.json({ user: out.user, admin: false });
}));
// New accounts: confirm an airline work email once (after the personal email).
app.post('/api/auth/work/start', wrap(async (req, res) => {
  res.json(await accounts.workStart(req.body?.ticket, req.body?.email, ipOf(req)));
}));
app.post('/api/auth/work/verify', wrap(async (req, res) => {
  const out = await accounts.workVerify(req.body?.ticket, req.body?.code, req.get('user-agent'));
  setSession(req, res, out.token, false);
  res.json({ user: out.user, admin: false });
}));
// Face ID / Touch ID sign-in (passkeys). The site's address is the passkey's home (rpID); set
// PASSKEY_ORIGIN (e.g. https://waypoint.example.com) to pin it instead of using the request's host.
const rpOf = req => {
  const origin = (process.env.PASSKEY_ORIGIN || `${req.protocol}://${req.get('host')}`).replace(/\/$/, '');
  return { origin, id: new URL(origin).hostname };
};
const signedInUser = req => {
  if (!req.auth || req.auth.admin) throw new HttpError('Please sign in.', 401);
  return req.auth.user.id;
};
app.post('/api/auth/passkey/register/options', wrap(async (req, res) => res.json(await accounts.passkeyOptions(signedInUser(req), rpOf(req)))));
app.post('/api/auth/passkey/register', wrap(async (req, res) => {
  res.json({ passkeys: await accounts.passkeyRegister(signedInUser(req), req.body?.response, rpOf(req), req.body?.name) });
}));
app.get('/api/auth/passkeys', wrap(async (req, res) => res.json({ passkeys: await accounts.passkeyList(signedInUser(req)) })));
app.delete('/api/auth/passkeys/:id', wrap(async (req, res) => {
  res.json({ passkeys: await accounts.passkeyRemove(signedInUser(req), String(req.params.id).slice(0, 400)) });
}));
app.post('/api/auth/passkey/login/options', wrap(async (req, res) => res.json(await accounts.passkeyLoginOptions(rpOf(req), ipOf(req)))));
app.post('/api/auth/passkey/login', wrap(async (req, res) => {
  const out = await accounts.passkeyLogin(req.body?.cid, req.body?.response, rpOf(req), req.get('user-agent'));
  setSession(req, res, out.token, false);
  res.json({ user: out.user, admin: false });
}));

// Older accounts that tried to sign in with a work email: move them to a personal email first.
app.post('/api/auth/move/start', wrap(async (req, res) => {
  res.json(await accounts.moveStart(req.body?.ticket, req.body?.email, ipOf(req)));
}));
app.post('/api/auth/move/verify', wrap(async (req, res) => {
  const out = await accounts.moveVerify(req.body?.ticket, req.body?.code, req.get('user-agent'));
  setSession(req, res, out.token, false);
  res.json({ user: out.user, admin: false });
}));
// Change your sign-in email (signed in; e.g. from a work address to a personal one).
app.post('/api/auth/email/start', wrap(async (req, res) => {
  if (!req.auth || req.auth.admin) throw new HttpError('Please sign in.', 401);
  res.json(await accounts.emailStart(req.auth.user.id, req.body?.email, ipOf(req)));
}));
app.post('/api/auth/email/verify', wrap(async (req, res) => {
  if (!req.auth || req.auth.admin) throw new HttpError('Please sign in.', 401);
  res.json(await accounts.emailVerify(req.auth.user.id, req.body?.code));
}));
app.post('/api/auth/admin', wrap(async (req, res) => {
  const out = await accounts.adminLogin(req.body?.password, ipOf(req), req.get('user-agent'));
  setSession(req, res, out.token, true);
  res.json({ user: out.user, admin: true });
}));
app.post('/api/auth/signout', wrap(async (req, res) => {
  await accounts.endSession(tokenOf(req));
  setSession(req, res, '', false);
  res.json({ ok: true });
}));
// Your devices: list, sign out one (by id) or 'others'. This device can't be removed here (use Sign out).
app.get('/api/auth/devices', wrap(async (req, res) => {
  if (!req.auth) throw new HttpError('Please sign in.', 401);
  res.json({ devices: await accounts.devices(req.auth.user.id, tokenOf(req)) });
}));
app.delete('/api/auth/devices/:id', wrap(async (req, res) => {
  if (!req.auth) throw new HttpError('Please sign in.', 401);
  res.json(await accounts.removeDevice(req.auth.user.id, tokenOf(req), String(req.params.id).slice(0, 20)));
}));
app.post('/api/auth/name', wrap(async (req, res) => {
  if (!req.auth) throw new HttpError('Please sign in.', 401);
  res.json(await accounts.rename(req.auth.user.id, req.body?.name));
}));

// Preferences the server needs for writing notifications (time format). The website and the iPhone app
// both read and save it here, so the choice follows the person to every device.
app.get('/api/prefs', wrap(async (req, res) => {
  if (!req.auth) throw new HttpError('Please sign in.', 401);
  res.json(await prefs.get(req.auth.user.id));
}));
app.put('/api/prefs', wrap(async (req, res) => {
  if (!req.auth) throw new HttpError('Please sign in.', 401);
  const b = req.body || {};
  try {
    res.json(await prefs.set(req.auth.user.id, { clock: b.clock, homeAirport: b.homeAirport, homeAirline: b.homeAirline, lastCall: b.lastCall, commutes: b.commutes, badge: b.badge, airportLead: b.airportLead, alerts: b.alerts }));
  } catch (e) { throw new HttpError(e.message, e.status || 400); }
}));

/* ---------- what you saw on your employee travel site (lib/seen.js): only ever shown to you ---------- */
const seenHits = new Map(); // account id -> recent change times (240 an hour)
app.get('/api/seen', wrap(async (req, res) => res.json({ seen: await seen.all(meOf(req).id), now: Date.now() })));
app.post('/api/seen', wrap(async (req, res) => {
  const me = meOf(req);
  const now = Date.now();
  const hits = (seenHits.get(me.id) || []).filter(t => now - t < 3600e3);
  if (hits.length >= 240) throw new HttpError('Too many changes for now. Try again in a little while.', 429);
  hits.push(now);
  seenHits.set(me.id, hits);
  try { res.json({ seen: await seen.put(me.id, req.body?.set), now }); } catch (e) { throw new HttpError(e.message, e.status || 400); }
}));

/* ---------- beta tools: label, feedback, feature counts, survey (lib/beta.js) ---------- */
const meOf = req => {
  if (!req.auth?.user) throw new HttpError('Please sign in.', 401);
  return req.auth.user;
};

/* ---------- "I'm listing on this flight" (lib/listing.js): a count of other Waypoint users, never who ---------- */
const listingHits = new Map(); // account id -> recent change times (60 an hour)
app.get('/api/listing', wrap(async (req, res) => {
  const me = meOf(req);
  const list = String(req.query.f || '').split(',').map(x => x.split('|')).filter(x => x.length === 2);
  res.json(await listing.counts(me.id, list));
}));
app.post('/api/listing', wrap(async (req, res) => {
  const me = meOf(req);
  const now = Date.now();
  const hits = (listingHits.get(me.id) || []).filter(t => now - t < 3600e3);
  if (hits.length >= 60) throw new HttpError('Too many changes for now. Try again in a little while.', 429);
  hits.push(now);
  listingHits.set(me.id, hits);
  try { res.json(await listing.set(me.id, req.body || {})); } catch (e) { throw new HttpError(e.message, e.status || 400); }
}));
app.get('/api/beta', wrap(async (req, res) => {
  const me = meOf(req);
  const s = await beta.settings();
  // The survey's answers are only read while it's open (one shared read less on every open otherwise).
  const answered = s.survey ? (await beta.surveyState(me.id)).answered : false;
  res.json({ on: s.on, survey: { open: s.survey, answered }, questions: beta.QUESTIONS, kinds: beta.KINDS });
}));
app.post('/api/feedback', wrap(async (req, res) => {
  const me = meOf(req);
  let item;
  try { item = await beta.addFeedback(me, req.body || {}); } catch (e) { throw new HttpError(e.message, e.status || 400); }
  beta.record(me.id, ['feedback:sent'], item.src);
  if (me.id !== 'admin') {
    const what = { bug: 'Problem', idea: 'Idea', like: 'Thumbs up', other: 'Feedback' }[item.kind] || 'Feedback';
    inbox.add('admin', { title: `${what} from ${item.name || 'someone'}`, body: item.text.slice(0, 200), url: '/?tab=settings&beta=feedback' }, 'feedback').catch(() => {});
  }
  res.json({ ok: true });
}));
// Feature counts: names only (lib/beta.js keeps a list of the ones it counts), no details about what was looked up.
app.post('/api/usage', (req, res) => {
  if (!req.auth?.user) return res.status(204).end();
  beta.record(req.auth.user.id, Array.isArray(req.body?.events) ? req.body.events : [], req.body?.src);
  res.status(204).end();
});
app.get('/api/survey', wrap(async (req, res) => {
  const me = meOf(req);
  res.json({ ...(await beta.surveyState(me.id)), questions: beta.QUESTIONS });
}));
app.post('/api/survey', wrap(async (req, res) => {
  const me = meOf(req);
  if (!(await beta.settings()).survey) throw new HttpError('The survey is closed.', 400);
  try { await beta.answerSurvey(me.id, req.body?.answers || {}, req.body?.src); } catch (e) { throw new HttpError(e.message, e.status || 400); }
  beta.record(me.id, ['survey:done'], req.body?.src);
  res.json({ ok: true });
}));

// Website notifications (Web Push) to people's browsers: the subscriptions they made for Requests and for flight
// alerts, each address once. (iPhone app users get Apple push from their bell instead.) kind: which switch in their
// notification settings it belongs to (lib/calm.js), if any.
async function webPushTo(userIds, payload, kind = null) {
  const rq = await requests.pushSubs().catch(() => ({}));
  const watchSubs = await alerts.subsByUser().catch(() => new Map());
  let pushed = 0;
  for (const id of userIds) {
    const level = calm.level({ kind }, (await prefs.peek(id)).alerts);
    if (level === 'off') continue;
    const subs = [rq[id], ...(watchSubs.get(id) || [])].filter(Boolean)
      .filter((x, i, all) => all.findIndex(y => y.endpoint === x.endpoint) === i);
    for (const sub of subs) {
      const r = await alerts.send(sub, payload, level).catch(() => null);
      if (r?.ok) pushed++;
    }
  }
  return pushed;
}

/* ---------- help articles and support messages (lib/help.js, lib/support.js) ---------- */
// Help is public, so the landing page can show its short version (?public=1).
app.get('/api/help', (req, res) => {
  res.set('Cache-Control', 'no-cache');
  res.json({ version: VERSION, ...help.list({ publicOnly: req.query.public === '1' || !req.auth }) });
});
// Tell the admin (bell + their iPhones) that someone wrote.
function supportToAdmin(t, text) {
  const who = t.name || t.email || 'Someone';
  inbox.add('admin', {
    title: `${t.by ? 'Support' : 'Support (not signed in)'}: ${who}`,
    body: text.slice(0, 200), url: `/?tab=settings&support=${t.id}`,
  }, 'support').catch(() => {});
}
app.get('/api/support', wrap(async (req, res) => {
  const me = meOf(req);
  res.json({ threads: await support.mine(me.id) });
}));
// Written without signing in (landing page, or the app's "What is Waypoint?"): the answer is emailed.
app.post('/api/support/public', wrap(async (req, res) => {
  let t;
  try { t = await support.createPublic(req.body || {}, ipOf(req)); } catch (e) { throw new HttpError(e.message, e.status || 400); }
  supportToAdmin(t, t.messages[0].text);
  res.json({ ok: true, mail: accounts.mailReady() });
}));
app.post('/api/support', wrap(async (req, res) => {
  const me = meOf(req);
  const b = req.body || {};
  let t;
  try {
    t = await support.create({ by: me.id, name: me.name, email: me.email, src: b.src === 'app' ? 'app' : 'web', page: b.page, version: b.version, device: b.device }, b.text);
  } catch (e) { throw new HttpError(e.message, e.status || 400); }
  supportToAdmin(t, t.messages[0].text);
  beta.record(me.id, ['support:sent'], t.src);
  res.json({ thread: support.forUser(t), threads: await support.mine(me.id) });
}));
app.post('/api/support/:id/read', wrap(async (req, res) => {
  const me = meOf(req);
  await support.markRead(String(req.params.id), 'user', me.id);
  res.json({ ok: true });
}));
app.post('/api/support/:id', wrap(async (req, res) => {
  const me = meOf(req);
  const id = String(req.params.id);
  // Already waiting unread for the admin: no second notification for the same conversation.
  const before = await support.find(id);
  let t;
  try { t = await support.reply(id, 'user', req.body?.text, me.id); } catch (e) { throw new HttpError(e.message, e.status || 400); }
  if (!before?.adminUnread) supportToAdmin(t, t.messages[t.messages.length - 1].text);
  res.json({ thread: support.forUser(t) });
}));

/* ---------- admin: accounts and who may join ---------- */
app.use('/api/admin', (req, res, next) => (req.auth?.admin ? next() : res.status(403).json({ error: 'Admin sign-in needed.' })));
app.get('/api/admin/users', wrap(async (req, res) => {
  res.json({ users: await accounts.listUsers(), rules: await accounts.getRules(), setup: accounts.status(), limits: await accounts.usage() });
}));
app.post('/api/admin/users/:id/revoke', wrap(async (req, res) => {
  await accounts.setStatus(String(req.params.id), 'revoked');
  await requests.purgeUser(String(req.params.id));
  await alerts.purgeUser(String(req.params.id));
  res.json({ ok: true });
}));
app.post('/api/admin/users/:id/restore', wrap(async (req, res) => {
  res.json(await accounts.setStatus(String(req.params.id), 'active'));
}));
// One-time invite codes for new accounts (only the admin makes them).
app.get('/api/admin/invites', wrap(async (req, res) => res.json({ invites: await accounts.listInvites() })));
app.post('/api/admin/invites', wrap(async (req, res) => res.json({ invites: await accounts.createInvite(req.body?.note) })));
app.delete('/api/admin/invites/:code', wrap(async (req, res) => res.json({ invites: await accounts.deleteInvite(String(req.params.code)) })));
app.put('/api/admin/limits', wrap(async (req, res) => {
  res.json(await accounts.setLimits({ maxUsers: req.body?.maxUsers, maxSessions: req.body?.maxSessions }));
}));
app.post('/api/admin/users/:id/signout', wrap(async (req, res) => {
  res.json(await accounts.signOutAll(String(req.params.id)));
}));
app.delete('/api/admin/users/:id', wrap(async (req, res) => {
  await accounts.removeUser(String(req.params.id));
  await requests.purgeUser(String(req.params.id));
  await sync.purge(String(req.params.id));
  await fareWatch.purge(String(req.params.id));
  await apns.purge(String(req.params.id));
  await prefs.purge(String(req.params.id));
  await alerts.purgeUser(String(req.params.id));
  await inbox.purge(String(req.params.id));
  await seen.purge(String(req.params.id));
  await support.purgeUser(String(req.params.id)).catch(() => {});
  res.json({ ok: true });
}));
app.get('/api/admin/keys', (req, res) => res.json({ keys: keys.summary(), persistent: keys.persistent(), credits: credits.settings() }));
app.put('/api/admin/credits', wrap(async (req, res) => {
  try { res.json(await credits.setLimits({ monthly: req.body?.monthly, admin: req.body?.admin })); } catch (e) { throw new HttpError(e.message); }
}));
app.put('/api/admin/keys', wrap(async (req, res) => {
  const b = req.body || {};
  res.json({ keys: await keys.set({ airlabs: b.airlabs, adb: b.adb, tp: b.tp, claude: b.claude, serpapi: b.serpapi, flightaware: b.flightaware }) });
}));
app.put('/api/admin/rules', wrap(async (req, res) => {
  res.json(await accounts.setRules(req.body || {}));
}));
// Admin: beta switches, feedback, what people use, survey results, and notices to everyone or chosen people.
app.get('/api/admin/beta', wrap(async (req, res) => {
  res.json({
    settings: await beta.settings(), feedback: await beta.listFeedback(),
    features: await beta.features(/^\d{4}-\d{2}$/.test(String(req.query.month || '')) ? String(req.query.month) : undefined),
    survey: await beta.surveyResults(), broadcasts: await beta.broadcasts(),
  });
}));
app.put('/api/admin/beta', wrap(async (req, res) => {
  res.json({ settings: await beta.setSettings({ on: req.body?.on, survey: req.body?.survey }) });
}));
app.post('/api/admin/feedback/:id/read', wrap(async (req, res) => res.json({ feedback: await beta.readFeedback(String(req.params.id)) })));
app.delete('/api/admin/feedback/:id', wrap(async (req, res) => res.json({ feedback: await beta.removeFeedback(String(req.params.id)) })));

// Where a notice opens when tapped: only Waypoint's own screens.
const NOTICE_LINKS = {
  home: '/?tab=plan', routes: '/?tab=routes', flights: '/?tab=flight', map: '/?tab=map', requests: '/?tab=requests',
  settings: '/?tab=settings', survey: '/?survey=1', feedback: '/?feedback=1', none: '/',
};
let noticesToday = { day: '', n: 0 };
app.post('/api/admin/broadcast', wrap(async (req, res) => {
  const b = req.body || {};
  const title = String(b.title || '').replace(/\s+/g, ' ').trim().slice(0, 80);
  const body = String(b.body || '').replace(/\s+/g, ' ').trim().slice(0, 280);
  if (!title || !body) throw new HttpError('Add a title and a message.');
  const url = NOTICE_LINKS[b.link] || '/';
  const day = new Date().toISOString().slice(0, 10);
  if (noticesToday.day !== day) noticesToday = { day, n: 0 };
  if (noticesToday.n >= 25) throw new HttpError("That's 25 notices today. Try again tomorrow.", 429);
  const people = (await accounts.listUsers()).filter(u => u.status !== 'revoked');
  let targets;
  if (b.to === 'me') targets = [{ id: 'admin', name: 'You' }];
  else if (b.to === 'all') targets = people;
  else if (Array.isArray(b.to)) targets = people.filter(u => b.to.includes(u.id));
  else throw new HttpError('Choose who gets it.');
  if (!targets.length) throw new HttpError('Choose at least one person.');
  noticesToday.n++;
  // The bell (which also reaches their iPhones through Apple push), then each browser that allowed notifications.
  for (const u of targets) await inbox.add(u.id, { title, body, url }, 'news').catch(() => {});
  const pushed = await webPushTo(targets.map(u => u.id), { title, body, url, tag: `wp-news-${Date.now()}` }, 'news');
  if (b.to !== 'me') await beta.logBroadcast({ title, body, link: b.link || 'none', to: b.to === 'all' ? 'all' : targets.length, people: targets.length, pushed });
  res.json({ ok: true, people: targets.length, pushed, broadcasts: await beta.broadcasts() });
}));

// Admin: support messages. An answer goes to the person's bell (and phone), or by email when they wrote without
// signing in.
app.get('/api/admin/support', wrap(async (req, res) => {
  res.json({ threads: await support.all(), mail: accounts.mailReady() });
}));
app.post('/api/admin/support/:id/read', wrap(async (req, res) => {
  await support.markRead(String(req.params.id), 'admin');
  res.json({ threads: await support.all() });
}));
app.post('/api/admin/support/:id/done', wrap(async (req, res) => {
  try { await support.setDone(String(req.params.id), req.body?.done !== false); } catch (e) { throw new HttpError(e.message, e.status || 400); }
  res.json({ threads: await support.all() });
}));
app.delete('/api/admin/support/:id', wrap(async (req, res) => {
  await support.remove(String(req.params.id));
  res.json({ threads: await support.all() });
}));
app.post('/api/admin/support/:id', wrap(async (req, res) => {
  const id = String(req.params.id);
  let t;
  try { t = await support.reply(id, 'admin', req.body?.text); } catch (e) { throw new HttpError(e.message, e.status || 400); }
  const text = t.messages[t.messages.length - 1].text;
  let note = '';
  if (t.by) {
    await inbox.add(t.by, { title: 'Waypoint support answered', body: text.slice(0, 200), url: `/?support=${t.id}` }, 'support').catch(() => {});
    await webPushTo([t.by], { title: 'Waypoint support answered', body: text.slice(0, 200), url: `/?support=${t.id}`, tag: `wp-support-${t.id}` });
  } else {
    // Written without signing in: email the answer, with what they wrote below it.
    const theirs = [...t.messages].reverse().find(m => m.from === 'user');
    const origin = `${req.protocol}://${req.get('host')}`;
    const mail = `${text}\n\n— Waypoint support\n\n${theirs ? `You wrote:\n${theirs.text}\n\n` : ''}To write again, use the contact form at ${origin}`;
    try {
      await accounts.sendMail(t.email, 'Re: your message to Waypoint', mail, "The answer is saved, but the email couldn't be sent.");
      await support.noteEmailed(id, true);
    } catch (e) {
      await support.noteEmailed(id, false);
      note = e.message;
    }
  }
  res.json({ threads: await support.all(), note });
}));


function apiKeyFrom(req) {
  const key = keys.get('airlabs');
  if (!key) throw new HttpError("Flight data isn't set up yet. The admin needs to add the AirLabs key in Settings.", 503);
  return key;
}

async function airlabsData(endpoint, params, apiKey, stats, whole = false) {
  const qs = new URLSearchParams({ ...params, api_key: apiKey });
  await quota.gate('airlabs', apiKey);
  stats.calls++;
  let res;
  try {
    res = await fetch(`${BASE}/${endpoint}?${qs}`);
  } catch {
    throw new HttpError("The server couldn't reach AirLabs. Check its internet connection.", 502);
  }
  let data;
  try {
    data = await res.json();
  } catch {
    throw new HttpError(`AirLabs sent an unreadable reply (HTTP ${res.status}).`, 502);
  }
  if (data && data.error) {
    const msg = data.error.message || data.error.code || 'unknown error';
    if (/limit|quota|exceed/i.test(msg) && !/key|auth|token/i.test(msg)) throw quota.providerFull('airlabs');
    throw new HttpError(`AirLabs: ${msg}`, /key|auth|token/i.test(msg) ? 401 : 502);
  }
  if (!res.ok) throw new HttpError(`AirLabs returned HTTP ${res.status}.`, 502);
  return whole ? data : (data.response ?? null);
}

async function airlabs(endpoint, params, apiKey, stats) {
  const r = await airlabsData(endpoint, params, apiKey, stats);
  return Array.isArray(r) ? r : [];
}

// Memory first, then the shared Upstash cache (survives restarts), then the API.
// The last saved copy of a lookup, however old (up to maxAge), without asking the service again. Used when
// live lookups are paused: the 10-minute flight-alert check keeps fetching watched flights, so its copy is
// often the newest gate and delay Waypoint has.
async function peekCached(key, maxAge) {
  const hit = cache.get(key) || await store.get('c:' + key).catch(() => null);
  return hit && Date.now() - hit.t < maxAge ? hit : null;
}

async function cached(key, ttl, stats, loader) {
  const hit = cache.get(key);
  if (hit && Date.now() - hit.t < ttl) {
    stats.cached++;
    return hit.v;
  }
  if (inflight.has(key)) {
    stats.cached++;
    return inflight.get(key);
  }
  const persist = ttl >= 5 * 60e3;
  const p = (async () => {
    if (persist) {
      const saved = await store.get('c:' + key);
      if (saved && Date.now() - saved.t < ttl) {
        stats.cached++;
        cache.set(key, saved);
        return saved.v;
      }
    }
    const v = await loader();
    const entry = { t: Date.now(), v };
    cache.set(key, entry);
    if (persist) store.set('c:' + key, entry, ttl / 1000);
    return v;
  })().finally(() => inflight.delete(key));
  inflight.set(key, p);
  return p;
}

async function routesPage(params, offset, apiKey, stats) {
  const q = { ...params, limit: pageLimit, offset };
  let body;
  try {
    body = await airlabsData('routes', q, apiKey, stats, true);
  } catch (e) {
    if (pageLimit > 50 && /limit/i.test(e.message)) {
      pageLimit = 50;
      return routesPage(params, offset, apiKey, stats);
    }
    throw e;
  }
  const rows = Array.isArray(body?.response) ? body.response : [];
  const hasMore = body?.request?.has_more;
  return { rows, hasMore: typeof hasMore === 'boolean' ? hasMore : null };
}

function getRoutes(params, apiKey, stats) {
  const clean = Object.fromEntries(Object.entries(params).filter(([, v]) => v));
  const key = 'routes:' + JSON.stringify(clean, Object.keys(clean).sort());
  return cached(key, ROUTES_TTL_MS, stats, async () => {
    const first = await routesPage(clean, 0, apiKey, stats);
    const all = [...first.rows];
    const size = first.rows.length;
    const more = p => (p.hasMore === null ? p.rows.length === size && size > 0 : p.hasMore);
    let complete = !more(first);
    let offset = size;
    let pages = 1;
    // Fetch the remaining pages a few at a time in parallel.
    while (!complete && pages < MAX_PAGES) {
      const batch = Math.min(PARALLEL_PAGES, MAX_PAGES - pages);
      const results = await Promise.all(
        Array.from({ length: batch }, (_, i) => routesPage(clean, offset + i * size, apiKey, stats)));
      for (const r of results) {
        all.push(...r.rows);
        pages++;
        if (!more(r)) { complete = true; break; }
      }
      offset += batch * size;
    }
    // Exactly one full free-plan page and nothing after it means AirLabs
    // capped the answer at 50 rows, so treat the list as incomplete.
    if (all.length === 50 && size === 50) complete = false;
    return { rows: all, complete };
  });
}

const IATA = /^[A-Z]{3}$/;
const AIRLINE = /^[A-Z0-9]{2}$/;

function airportCode(v, label) {
  const s = String(v || '').trim().toUpperCase();
  if (!IATA.test(s)) throw new HttpError(`${label} needs a 3-letter airport code, like ATL.`);
  return s;
}
function airlineCode(v) {
  const s = String(v || '').trim().toUpperCase();
  if (!s) return '';
  if (!AIRLINE.test(s)) throw new HttpError('Airline needs a 2-character code, like DL.');
  return s;
}
// A real day on the calendar: JavaScript reads "2026-02-30" as March 2, so check it comes back the same.
const realDay = s => /^\d{4}-\d{2}-\d{2}$/.test(s) && !Number.isNaN(Date.parse(s)) && new Date(s + 'T00:00:00Z').toISOString().slice(0, 10) === s;
function isoDate(v) {
  const s = String(v || '');
  if (!realDay(s)) throw new HttpError('Pick a valid date.');
  return s;
}
function num(v, def, min, max) {
  const n = Number(v);
  return Number.isFinite(n) && v !== '' ? Math.min(max, Math.max(min, Math.round(n))) : def;
}

// Admin dashboard: most-searched routes this month (counts only, no one's name), kept in Upstash
// st:routes:<YYYY-MM>, saved at most once a minute.
const routeCounts = { month: '', counts: null, dirty: false };
async function routeStats() {
  const m = store.month();
  if (routeCounts.month !== m) {
    const saved = (await store.need('st:routes:' + m)) || {};
    // Set together, after the read: two searches at once, or a failed read, must not start the month over.
    if (routeCounts.month !== m) { routeCounts.counts = saved; routeCounts.month = m; }
  }
  return routeCounts.counts;
}
function countRoute(from, to) {
  routeStats().then(c => { const k = `${from}-${to}`; c[k] = (c[k] || 0) + 1; routeCounts.dirty = true; }).catch(() => {});
}
setInterval(() => {
  if (!routeCounts.dirty) return;
  routeCounts.dirty = false;
  store.set('st:routes:' + routeCounts.month, routeCounts.counts, 70 * 86400).catch(() => {});
}, 60e3).unref?.();

app.get('/api/admin/dashboard', wrap(async (req, res) => {
  const users = (await accounts.listUsers()).filter(u => u.status === 'active');
  const now = Date.now();
  const seen = days => users.filter(u => u.lastSeen && now - u.lastSeen < days * 86400e3).length;
  const q = quota.settings();
  const near = [];
  for (const u of users) {
    const [looked, cr] = await Promise.all([quota.lookupsToday(u.id).catch(() => 0), credits.status(u.id).catch(() => null)]);
    const flags = [];
    if (q.daily && looked >= q.daily * 0.8) flags.push(`${looked} of ${q.daily} lookups today`);
    if (cr && keys.get('claude') && cr.limit && cr.used >= cr.limit * 0.8) flags.push(`${cr.used} of ${cr.limit} Claude credits`);
    if (flags.length) near.push({ name: u.name, flags });
  }
  const counts = await routeStats();
  const top = Object.entries(counts).sort((a, b) => b[1] - a[1]).slice(0, 10).map(([route, n]) => ({ route, n }));
  res.json({
    people: { total: users.length, today: seen(1), week: seen(7), month: seen(30), max: (await accounts.usage()).maxUsers },
    devices: (await accounts.usage()).sessions,
    services: (await quota.status('admin', true)).services || [],
    dayOfMonth: new Date().getUTCDate(),
    daysInMonth: new Date(Date.UTC(new Date().getUTCFullYear(), new Date().getUTCMonth() + 1, 0)).getUTCDate(),
    topRoutes: top, near,
  });
}));

// Backup when AirLabs can't answer (monthly limit used up, or no key): Google Flights via SerpApi.
async function googleRoutes(opts) {
  const serp = keys.get('serpapi');
  if (!serp || !(await quota.available('serpapi'))) return null;
  try {
    const g = await livePrice.routes(opts, serp, cached, code => places.info(code)?.tz);
    quota.clearBlocked();
    return g;
  } catch { return null; }
}
const GOOGLE_NOTE = "This month's route data is used up, so these flights come from Google Flights: real times for that date and prices, but no gates or terminals.";

app.get('/api/search', wrap(async (req, res) => {
  const stats = { calls: 0, cached: 0, truncated: false };
  const from = airportCode(req.query.from, 'From');
  const to = airportCode(req.query.to, 'To');
  if (from === to) throw new HttpError('From and To need to be different airports.');
  countRoute(from, to);
  const opts = {
    from,
    to,
    date: isoDate(req.query.date),
    maxStops: num(req.query.maxStops, 1, 0, 3),
    maxHours: num(req.query.maxHours, 48, 1, 48),
    minConnect: num(req.query.minConnect, 45, 15, 360),
    maxLayover: num(req.query.maxLayover, 12, 1, 36),
    breadth: num(req.query.breadth, 12, 2, 40),
    airline: airlineCode(req.query.airline),
    connect: ['airline', 'alliance', 'any'].includes(req.query.connect) ? req.query.connect : 'any',
    maxAgeDays: num(req.query.maxAgeDays, 60, 0, 3650),
    notBefore: req.query.hideDeparted === '1' ? Date.now() : 0,
    // "Leaving after": only first flights at or after this local time at the From airport (minutes of the day).
    afterMin: /^([01]\d|2[0-3]):[0-5]\d$/.test(req.query.after || '') ? Number(req.query.after.slice(0, 2)) * 60 + Number(req.query.after.slice(3, 5)) : 0,
    // "Arriving by": the last flight lands by this local date and time at the To airport.
    arriveBy: /^\d{4}-\d{2}-\d{2}T([01]\d|2[0-3]):[0-5]\d$/.test(req.query.arriveBy || '') ? req.query.arriveBy : '',
  };
  const started = Date.now();
  const apiKey = keys.get('airlabs');
  let result = null;
  let airlabsOut = !apiKey || !(await quota.available('airlabs'));
  if (!airlabsOut) {
    try {
      result = await findItineraries(opts, p => getRoutes(p, apiKey, stats));
    } catch (e) {
      if (!e.quota) throw e;
      airlabsOut = e.quota === 'monthly';
      if (!airlabsOut) throw e;
    }
    // Searches skip airports they couldn't fetch, so a used-up limit shows up here rather than as an error.
    if (result && !result.itineraries.length && quota.hitMonthly('airlabs')) airlabsOut = true;
  }
  if (airlabsOut) {
    const g = await googleRoutes(opts);
    if (g && opts.afterMin) {
      const mins = t => (/^\d{2}:\d{2}/.test(String(t || '')) ? Number(t.slice(0, 2)) * 60 + Number(t.slice(3, 5)) : null);
      g.itineraries = (g.itineraries || []).filter(it => { const m = mins(it.legs?.[0]?.depTime); return m == null || m >= opts.afterMin; });
    }
    if (g && opts.arriveBy) {
      g.itineraries = (g.itineraries || []).filter(it => {
        const last = it.legs?.[it.legs.length - 1];
        return !last || !last.arrDate || !last.arrTime || `${last.arrDate}T${String(last.arrTime).slice(0, 5)}` <= opts.arriveBy;
      });
    }
    if (g) {
      return res.json({
        itineraries: g.itineraries, warnings: [GOOGLE_NOTE], truncated: false, staleSkipped: 0, verify: null,
        source: 'google', googleLink: g.link || null, stats: { calls: stats.calls, cached: stats.cached, ms: Date.now() - started },
      });
    }
    if (!apiKey) throw new HttpError("Flight data isn't set up yet. The admin needs to add the AirLabs key in Settings.", 503);
    if (!result) throw new quota.QuotaError(quota.settings().airlabs ? "Route searches are paused until next month because this month's flight data is used up." : 'Route searches are paused.', 'monthly');
  }

  // Check first flights against the airline's real schedule for that date.
  const adbKey = keys.get('adb');
  let verify = null;
  if (adbKey && req.query.verify !== '0' && result.itineraries.length) {
    try {
      const st = { adb: 0, calls: 0, cached: 0 };
      const day = await cached(`adbday:${from}:${opts.date}`, 30 * 60e3, st,
        () => adb.departures({ airport: from, date: opts.date, after: '', before: '', airline: '', key: adbKey }, st));
      if (day.length >= 5) {
        const v = verifyItineraries(result.itineraries, buildSchedule(day), opts);
        result.itineraries = v.itineraries;
        verify = { corrected: v.corrected, removed: v.removed, requests: st.adb };
      } else {
        verify = { error: 'The airline schedule for that date isn\'t available yet.' };
      }
    } catch (e) {
      verify = { error: e.message };
    }
  }

  // Not checked against that day's real schedule (no AeroDataBox key, its lookups are paused, or it failed): the times
  // are the airlines' weekly timetables, which can still show last season's times. Say so in plain words.
  const unchecked = !(verify && !verify.error) && result.itineraries.length > 0;
  // Planes by name ("Boeing 757-200"), for the opened result.
  for (const it of result.itineraries) for (const l of it.legs) if (l.aircraft && !l.aircraftName) l.aircraftName = planes.nameOf(l.aircraft) || undefined;
  res.json({
    ...result,
    verify,
    unchecked,
    uncheckedNote: unchecked ? UNCHECKED_NOTE : null,
    truncated: result.truncated || stats.truncated,
    stats: { calls: stats.calls, cached: stats.cached, ms: Date.now() - started },
  });
}));

const UNCHECKED_NOTE = "These times come from the airlines' weekly timetables and couldn't be checked against this day's real schedule right now, so a flight may have moved or may not fly that day. Open a flight or check your employee travel site before you go.";
const HHMM = /^([01]\d|2[0-3]):[0-5]\d$/;

// AeroDataBox often leaves gates out. On today's board, fill them in from AirLabs' live
// schedule (one request per airport and direction, shared for 10 minutes).
// Returns { flights, gateInfo } so the board can say where gates came from (or why not).
async function addGates(flights, airport, airline, date, dir, req, stats) {
  const tz = places.info(airport)?.tz;
  let today = date;
  try { if (tz) today = new Intl.DateTimeFormat('en-CA', { timeZone: tz }).format(new Date()); } catch {}
  const had = flights.filter(f => f.live?.gate).length;
  if (date !== today) return { flights, gateInfo: { had, notToday: true } };
  if (had === flights.length) return { flights, gateInfo: { had } };
  let apiKey;
  try { apiKey = apiKeyFrom(req); } catch { return { flights, gateInfo: { had, error: 'no AirLabs key' } }; }
  try {
    const field = dir === 'dep' ? 'dep_iata' : 'arr_iata';
    const params = airline ? { [field]: airport, airline_iata: airline } : { [field]: airport };
    const sched = await cached(`gates:${dir}:${airport}:${airline}`, 10 * 60e3, stats, () => airlabs('schedules', params, apiKey, stats));
    const by = new Map();
    let withGate = 0;
    for (const x of sched) {
      const when = dir === 'dep' ? x.dep_time : x.arr_time;
      if (when && when.slice(0, 10) !== date) continue;
      const gate = dir === 'dep' ? x.dep_gate : x.arr_gate;
      const term = dir === 'dep' ? x.dep_terminal : x.arr_terminal;
      if (!gate && !term) continue;
      if (gate) withGate++;
      by.set(x.flight_iata, { gate, term, baggage: x.arr_baggage });
      if (x.cs_flight_iata) by.set(x.cs_flight_iata, { gate, term, baggage: x.arr_baggage });
    }
    let added = 0;
    const out = flights.map(f => {
      const g = by.get(f.flight);
      if (!g) return f;
      if (!f.live?.gate && g.gate) added++;
      const termKey = dir === 'dep' ? 'depTerminal' : 'arrTerminal';
      return {
        ...f,
        [termKey]: f[termKey] || g.term || null,
        live: { ...(f.live || {}), gate: f.live?.gate || g.gate || null, baggage: f.live?.baggage || (dir === 'arr' ? g.baggage : null) || null },
      };
    });
    return { flights: out, gateInfo: { had, rows: sched.length, withGate, added } };
  } catch (e) {
    return { flights, gateInfo: { had, error: e.message } };
  }
}

app.get('/api/departures', wrap(async (req, res) => {
  const airport = airportCode(req.query.airport, 'Airport');
  const airline = airlineCode(req.query.airline);
  const date = isoDate(req.query.date);
  const after = HHMM.test(req.query.after || '') ? req.query.after : '';
  const before = HHMM.test(req.query.before || '') ? req.query.before : '';

  // Preferred: AeroDataBox returns every flight in the chosen time window.
  const adbKey = keys.get('adb');
  if (adbKey) {
    const stats = { calls: 0, cached: 0, adb: 0 };
    const ck = `adb:${airport}:${airline}:${date}:${after}:${before}`;
    const flights = await cached(ck, 5 * 60e3, stats,
      () => adb.departures({ airport, date, after, before, airline, key: adbKey }, stats));
    const g = await addGates(flights, airport, airline, date, 'dep', req, stats);
    return res.json({ provider: 'AeroDataBox', flights: g.flights, gateInfo: g.gateInfo, live: true, truncated: false, stats });
  }

  const apiKey = apiKeyFrom(req);
  const stats = { calls: 0, cached: 0, truncated: false };
  const { rows, complete } = await getRoutes({ dep_iata: airport, airline_iata: airline }, apiKey, stats);
  if (!complete) stats.truncated = true;
  const { flights, stale } = departuresForDay(rows, airport, date, airline, num(req.query.maxAgeDays, 60, 0, 3650));
  const reachedDest = complete ? null : rows.reduce((m, r) => (r.arr_iata > m ? r.arr_iata : m), '');

  // On the current local day, layer in live status from the schedules API.
  let live = false;
  const off = flights[0]?.depOff;
  if (off != null && localParts(Date.now(), off).date === date) {
    try {
      const params = airline ? { dep_iata: airport, airline_iata: airline } : { dep_iata: airport };
      const sched = await cached(`sched:${airport}:${airline}`, LIVE_TTL_MS, stats, () =>
        airlabs('schedules', params, apiKey, stats));
      const byFlight = new Map(sched.map(s => [s.flight_iata, s]));
      for (const f of flights) {
        const s = byFlight.get(f.flight);
        // Skip yesterday's late flight with the same number (e.g. a 22:00 that left at 00:15).
        if (!s || (s.dep_time && s.dep_time.slice(0, 10) !== date)) continue;
        f.live = {
          status: s.status || null,
          delayed: s.dep_delayed ?? s.delayed ?? null,
          gate: s.dep_gate || null,
          estimated: (s.dep_estimated || '').slice(11, 16) || null,
          actual: (s.dep_actual || '').slice(11, 16) || null,
        };
      }
      live = true;
    } catch (e) {
      if (e.status === 401) throw e;
    }
  }
  res.json({
    provider: 'AirLabs',
    flights,
    live,
    truncated: stats.truncated,
    freeCap: !complete && rows.length === 50,
    staleSkipped: stale,
    reachedDest,
    stats: { calls: stats.calls, cached: stats.cached },
  });
}));


// Arrivals board: same sources as departures (AeroDataBox first, else AirLabs patterns).
app.get('/api/arrivals', wrap(async (req, res) => {
  const airport = airportCode(req.query.airport, 'Airport');
  const airline = airlineCode(req.query.airline);
  const date = isoDate(req.query.date);
  const after = HHMM.test(req.query.after || '') ? req.query.after : '';
  const before = HHMM.test(req.query.before || '') ? req.query.before : '';

  const adbKey = keys.get('adb');
  if (adbKey) {
    const stats = { calls: 0, cached: 0, adb: 0 };
    const flights = await cached(`adbarr:${airport}:${airline}:${date}:${after}:${before}`, 5 * 60e3, stats,
      () => adb.arrivals({ airport, date, after, before, airline, key: adbKey }, stats));
    const g = await addGates(flights, airport, airline, date, 'arr', req, stats);
    return res.json({ provider: 'AeroDataBox', flights: g.flights, gateInfo: g.gateInfo, live: true, truncated: false, stats });
  }

  const apiKey = apiKeyFrom(req);
  const stats = { calls: 0, cached: 0, truncated: false };
  const { rows, complete } = await getRoutes({ arr_iata: airport, airline_iata: airline }, apiKey, stats);
  if (!complete) stats.truncated = true;
  const { flights, stale } = arrivalsForDay(rows, airport, date, airline, num(req.query.maxAgeDays, 60, 0, 3650));

  // On the current local day, layer in live status from the schedules API.
  let live = false;
  if (flights.length && flights[0].arrAbs && Math.abs(flights[0].arrAbs - Date.now()) < 36 * 3600e3) {
    try {
      const params = airline ? { arr_iata: airport, airline_iata: airline } : { arr_iata: airport };
      const sched = await cached(`schedarr:${airport}:${airline}`, LIVE_TTL_MS, stats, () =>
        airlabs('schedules', params, apiKey, stats));
      const byFlight = new Map(sched.map(x => [x.flight_iata, x]));
      for (const f of flights) {
        const x = byFlight.get(f.flight);
        if (!x || (x.arr_time && x.arr_time.slice(0, 10) !== date)) continue;
        f.live = {
          status: x.status || null,
          delayed: x.arr_delayed ?? x.delayed ?? null,
          gate: x.arr_gate || null,
          baggage: x.arr_baggage || null,
          estimated: (x.arr_estimated || '').slice(11, 16) || null,
          actual: (x.arr_actual || '').slice(11, 16) || null,
        };
      }
      live = true;
    } catch (e) {
      if (e.status === 401) throw e;
    }
  }
  res.json({
    provider: 'AirLabs', flights, live, truncated: stats.truncated,
    freeCap: !complete && rows.length === 50, staleSkipped: stale,
    stats: { calls: stats.calls, cached: stats.cached },
  });
}));

/* ---------- starting prices (Travelpayouts) ---------- */
app.get('/api/fares', wrap(async (req, res) => {
  const token = keys.get('tp');
  if (!token) throw new HttpError("Prices aren't set up yet. The admin can add a Travelpayouts token in Settings.", 503);
  const from = airportCode(req.query.from, 'From');
  const to = airportCode(req.query.to, 'To');
  const date = isoDate(req.query.date);
  const ret = req.query.ret ? isoDate(req.query.ret) : '';
  const stats = { calls: 0, cached: 0 };
  const result = await cached(`fares2:${from}:${to}:${date}:${ret}`, 3 * 3600e3, stats,
    () => fares.prices({ from, to, date, ret, token }));
  res.json({ ...result, fromCache: stats.cached > 0 });
}));

/* ---------- airports: nearby alternatives and names ---------- */
app.get('/api/nearby', (req, res) => {
  const code = String(req.query.code || '').toUpperCase();
  const radius = num(req.query.miles, 150, 25, 400);
  res.json({ airport: places.info(code), nearby: places.nearby(code, radius, 4) });
});

// Airline logos (free logo sources), cached here so phones load them fast.
const logos = new Map();
app.get('/api/logo/:code', wrap(async (req, res) => {
  const code = String(req.params.code || '').toUpperCase();
  if (!/^[A-Z0-9]{2}$/.test(code)) throw new HttpError('Bad airline code.', 400);
  let hit = logos.get(code);
  if (!hit || (!hit.body && Date.now() - hit.t > 6 * 3600e3)) {
    hit = { t: Date.now(), body: null };
    // Square tail-style marks (e.g. Delta's widget) first, then other free logo sources.
    for (const url of [
      `https://www.gstatic.com/flights/airline_logos/70px/${code}.png`,
      `https://images.kiwi.com/airlines/64/${code}.png`,
      `https://pics.avs.io/120/120/${code}@2x.png`,
    ]) {
      try {
        const r = await fetch(url, { signal: AbortSignal.timeout(6000) });
        const type = r.headers.get('content-type') || '';
        if (r.ok && type.startsWith('image/')) { hit = { t: Date.now(), body: Buffer.from(await r.arrayBuffer()), type }; break; }
      } catch {}
    }
    if (logos.size > 400) logos.clear();
    logos.set(code, hit);
  }
  if (!hit.body) return res.status(404).set('Cache-Control', 'public, max-age=3600').end();
  res.set({ 'Content-Type': hit.type, 'Cache-Control': 'public, max-age=2592000, immutable' }).send(hit.body);
}));

// Type-ahead lists. Airports come from lib/airports.json; airlines from Travelpayouts'
// free data file (no token), saved for 30 days, so typing never costs API requests.
// Explore: trending city guides (Wikivoyage, every 2 weeks) and the yearly top cities, with photos.
app.get('/api/explore', wrap(async (req, res) => {
  res.set('Cache-Control', 'private, max-age=3600').json(await explore.get());
}));
app.get('/api/airports/list', (req, res) => {
  res.set('Cache-Control', 'private, max-age=86400').json({ airports: places.list() });
});
let airlineList = null;
app.get('/api/airlines/list', wrap(async (req, res) => {
  if (!airlineList) airlineList = (await store.get('airlines:v1')) || null;
  if (!airlineList) {
    try {
      const r = await fetch('https://api.travelpayouts.com/data/en/airlines.json', { signal: AbortSignal.timeout(10000) });
      const raw = r.ok ? await r.json() : [];
      const list = (Array.isArray(raw) ? raw : [])
        .map(a => [String(a.code || '').toUpperCase(), String(a.name || a.name_translations?.en || '').trim()])
        .filter(([c, n]) => /^[A-Z0-9]{2}$/.test(c) && n);
      if (list.length > 100) {
        airlineList = list;
        await store.set('airlines:v1', list, 30 * 86400);
      }
    } catch {}
  }
  res.set('Cache-Control', 'private, max-age=86400').json({ airlines: airlineList || [] });
}));

app.get('/api/airport', (req, res) => {
  const codes = String(req.query.codes || '').toUpperCase().split(',').filter(c => /^[A-Z]{3}$/.test(c)).slice(0, 20);
  res.json(Object.fromEntries(codes.map(c => [c, places.info(c)])));
});

/* ---------- weather risk at connection airports (free, no key) ---------- */
function riskFrom(now, fc) {
  const reasons = [];
  let level = 0;
  const wx = `${now?.wx || ''}`;
  if (/TS/.test(wx) || /Thunder/i.test(fc?.condition || '')) { level = 2; reasons.push('thunderstorms'); }
  if (/SN|FZ|PL/.test(wx) || /snow|freezing/i.test(fc?.condition || '')) { level = Math.max(level, 2); reasons.push('snow or ice'); }
  if (now?.category === 'LIFR' || now?.category === 'IFR') { level = Math.max(level, now.category === 'LIFR' ? 2 : 1); reasons.push('low clouds or poor visibility'); }
  const gust = Math.max(now?.gustKt || 0, fc?.gustKt || 0);
  if (gust >= 35) { level = Math.max(level, 2); reasons.push(`gusts to ${gust} kt`); }
  else if (gust >= 25) { level = Math.max(level, 1); reasons.push(`gusts to ${gust} kt`); }
  if (fc?.precipChance >= 70 && level === 0) { level = 1; reasons.push(`${fc.precipChance}% chance of rain`); }
  return { level, reasons: [...new Set(reasons)] };
}

app.get('/api/wxrisk', wrap(async (req, res) => {
  const items = String(req.query.at || '').split(',').map(x => x.split('@')).filter(x => /^[A-Z0-9]{4}$/.test(x[0])).slice(0, 12);
  const icaos = [...new Set(items.map(x => x[0]))];
  const obs = await cached(`metar:${icaos.sort().join(',')}`, 10 * 60e3, noStats(), () => weather.metars(icaos)).catch(() => ({}));
  const out = {};
  await Promise.all(items.map(async ([icao, ms]) => {
    const now = obs[icao] || null;
    const t = Number(ms);
    let fc = null;
    if (now && Number.isFinite(t) && t - Date.now() > 2 * 3600e3) {
      fc = await cached(`fc:${icao}:${Math.round(t / 3600e3)}`, 30 * 60e3, noStats(),
        () => weather.forecastAt(now.lat, now.lon, t)).catch(() => null);
    }
    out[`${icao}@${ms}`] = { ...riskFrom(Number.isFinite(t) && t - Date.now() > 6 * 3600e3 ? null : now, fc), category: now?.category || null };
  }));
  res.json(out);
}));

// Where can I go today? Every nonstop destination from an airport on a day, ranked by the best
// standby estimate among its flights (then more flights). Uses the weekly route list (cached).
// AeroDataBox gives plane names ("Embraer 175"); the standby estimate sizes planes by code.
function planeCode(name) {
  const s = String(name || '');
  if (!s || /^[A-Z0-9]{3,4}$/.test(s)) return s || null;
  if (/embraer|erj|crj|canadair|dash|de havilland|atr|saab|beech|e1[79]\d|e-?jet/i.test(s)) return 'E75';
  if (/a3[3-8]\d|\b7(4|6|7|8)\d\b/i.test(s)) return 'B77'; // A330/A350/A380, 747/767/777/787 (not 757)
  return 'A320';
}

// Where "Where can I go?" gets its flights, best first:
// 1. AeroDataBox's dated list for that exact day (every flight, any airport, any date; ~2 lookups,
//    then saved), 2. the airport's own website (free, today only, a few airports, lib/airportsites.js),
// 3. AirLabs' weekly route list (free plan stops at 50 rows, so big airports come up short).
async function anywhereFlights(from, date, airline, req, stats) {
  const tz = places.info(from)?.tz;
  let today = date;
  try { if (tz) today = airportSites.localParts(Date.now(), tz).date; } catch {}
  const notes = [];
  const adbKey = keys.get('adb');
  if (adbKey && await quota.available('adb')) {
    try {
      const ttl = date === today ? 30 * 60e3 : 6 * 3600e3;
      const list = await cached(`adbaw:${from}:${airline}:${date}`, ttl, stats,
        () => adb.departures({ airport: from, date, after: '', before: '', airline, key: adbKey }, stats));
      const flights = list.filter(f => f.depDate === date && f.live?.status !== 'cancelled' && (airline || !f.codeshare))
        .map(f => ({ ...f, aircraft: planeCode(f.aircraft) }));
      if (flights.length) { quota.clearBlocked(); return { flights, complete: true, source: { kind: 'dated', name: 'the airline schedule for that day' } }; }
    } catch (e) {
      if (e.status === 401) notes.push('AeroDataBox key not accepted');
      else notes.push(e.message);
    }
  }
  if (date === today && tz && airportSites.supports(from)) {
    try {
      const site = await cached(`site:${from}`, 20 * 60e3, stats, () => airportSites.departures(from, tz));
      const flights = airportSites.pick(site.flights, airline).filter(f => !f.cancelled);
      if (flights.length) {
        quota.clearBlocked();
        return { flights, complete: true, source: { kind: 'site', name: site.name, site: site.site, until: site.until } };
      }
    } catch (e) { notes.push(`${from} airport website: ${e.message}`); }
  }
  const apiKey = apiKeyFrom(req);
  const { rows, complete } = await getRoutes({ dep_iata: from, airline_iata: airline }, apiKey, stats);
  const { flights } = departuresForDay(rows, from, date, airline, 60);
  return { flights, complete, source: { kind: 'weekly', name: 'the weekly route list' }, notes };
}

app.get('/api/anywhere', wrap(async (req, res) => {
  const from = String(req.query.from || '').toUpperCase();
  const date = String(req.query.date || '');
  const airline = /^[A-Z0-9]{2}$/.test(String(req.query.airline || '').toUpperCase()) ? String(req.query.airline).toUpperCase() : '';
  if (!/^[A-Z]{3}$/.test(from) || !realDay(date)) throw new HttpError('Pick an airport and a date.');
  const stats = { calls: 0, cached: 0, adb: 0, truncated: false };
  const { flights, complete, source } = await anywhereFlights(from, date, airline, req, stats);
  const now = Date.now();
  const byDest = new Map();
  for (const f of flights) {
    if (!/^[A-Z]{3}$/.test(f.arr || '') || f.arr === from) continue;
    if (f.depAbs && f.depAbs < now + 45 * 60e3) continue; // gone, or too soon to make
    if (!byDest.has(f.arr)) byDest.set(f.arr, []);
    byDest.get(f.arr).push(f);
  }
  for (const list of byDest.values()) list.sort((a, b) => (a.depAbs || 0) - (b.depAbs || 0) || String(a.depTime).localeCompare(String(b.depTime)));
  const out = [];
  for (const [arr, list] of byDest) {
    const ranked = list.map(f => ({ f, o: odds.legOdds({ depDate: date, depTime: f.depTime, aircraft: f.aircraft }, { freq: list.length }) }))
      .sort((a, b) => a.o.score - b.o.score);
    const best = ranked[0];
    const ap = places.info(arr) || {};
    out.push({
      code: arr, city: ap.city || arr, country: ap.country || '', count: list.length,
      first: list[0].depTime, last: list[list.length - 1].depTime,
      best: { flight: best.f.flight, depTime: best.f.depTime, arrTime: best.f.arrTime, duration: best.f.duration, aircraft: best.f.aircraft, level: best.o.level, score: best.o.score, reasons: best.o.reasons.slice(0, 3) },
    });
  }
  out.sort((a, b) => a.best.score - b.best.score || b.count - a.count);
  res.json({ from, date, airline, destinations: out.slice(0, 80), total: out.length, truncated: !complete, source, stats });
}));

// Cost estimate tables (Delta non-rev taxes, ZED fares + taxes): everyone reads, the admin edits.
app.get('/api/cost-tables', wrap(async (req, res) => res.json(await costs.get())));
app.put('/api/admin/cost-tables', wrap(async (req, res) => {
  try { res.json(req.body?.reset ? await costs.reset() : await costs.set(req.body || {})); }
  catch (e) { throw new HttpError(e.message, e.status || 400); }
}));

// A real Delta non-rev quote someone typed in (one flight from abroad into the US): improves the
// estimate for that airport for everyone. Typed by hand; Waypoint never reads the employee travel site.
const quoteTimes = new Map();
app.post('/api/cost-quote', wrap(async (req, res) => {
  const from = String(req.body?.from || '').toUpperCase(), to = String(req.body?.to || '').toUpperCase();
  const US = new Set(['US', 'PR', 'VI', 'GU', 'AS', 'MP']);
  const a = places.info(from), b = places.info(to);
  if (!a || !b || US.has(a.country) || !US.has(b.country)) throw new HttpError('Real prices can be saved for one flight from outside the US into the US.', 400);
  const id = req.auth.user.id;
  const recent = (quoteTimes.get(id) || []).filter(x => Date.now() - x < 86400e3);
  if (recent.length >= 20) throw new HttpError("You've saved a lot of prices today. Try again tomorrow.", 429);
  quoteTimes.set(id, [...recent, Date.now()]);
  try { res.json(await costs.quote(from, req.body?.total, a.country)); }
  catch (e) { throw new HttpError(e.message, e.status || 400); }
}));

// Weather where each flight on Home lands, at its arrival time (Open-Meteo, free, no key).
// at=MSP@1791600000000,ATL@...; up to 16; each airport-hour saved an hour for everyone.
app.get('/api/trip-weather', wrap(async (req, res) => {
  const items = String(req.query.at || '').split(',').map(x => x.split('@')).filter(x => /^[A-Z]{3}$/.test(x[0]) && Number(x[1])).slice(0, 16);
  const out = {};
  await Promise.all(items.map(async ([code, ms]) => {
    const ap = places.info(code);
    const t = Math.round(Number(ms) / 3600e3) * 3600e3;
    if (!ap || ap.lat == null) return;
    const fc = await cached(`fcap:${code}:${t}`, 60 * 60e3, noStats(), () => weather.forecastAt(ap.lat, ap.lon, t)).catch(() => null);
    if (!fc) return;
    const storm = /thunder/i.test(fc.condition || '') || (fc.precipChance >= 70 && (fc.gustKt || 0) >= 30) || /heavy snow|freezing/i.test(fc.condition || '');
    out[`${code}@${ms}`] = { tempF: fc.tempF, condition: fc.condition, precipChance: fc.precipChance, gustKt: fc.gustKt, storm };
  }));
  res.json(out);
}));

/* ---------- share a plan with family (read-only) ---------- */
const shares = new Map();
const SHARE_TTL = 30 * 86400;
// The newest 300 in memory; Upstash keeps them all (30 days).
function keepShare(id, entry) {
  shares.delete(id);
  shares.set(id, entry);
  while (shares.size > 300) shares.delete(shares.keys().next().value);
}
// The options of a trip someone shares or sends: only options with a list of flights (one without left the family's
// page blank), each flight an object; `flights` can ask for each flight's number, airports and date too.
const isObj = x => x && typeof x === 'object' && !Array.isArray(x);
const fullSeg = x => isObj(x) && ['flight', 'dep', 'arr', 'date'].every(k => typeof x[k] === 'string' && x[k].trim());
function tripOptions(list, { max = 20, perOption = 12, flights = isObj } = {}) {
  return (Array.isArray(list) ? list : [])
    .filter(o => isObj(o) && Array.isArray(o.segments))
    .map(o => ({ ...o, segments: o.segments.filter(flights).slice(0, perOption) }))
    .filter(o => o.segments.length)
    .slice(0, max);
}
app.post('/api/share', wrap(async (req, res) => {
  const plan = req.body?.plan;
  const options = tripOptions(plan?.options);
  if (!options.length) throw new HttpError('Nothing to share.');
  let id = String(req.body.id || '');
  const editKey = String(req.body.editKey || '');
  if (id) {
    const existing = shares.get(id) || await store.need('share:' + id);
    if (!existing || existing.editKey !== editKey) id = '';
  }
  const newId = id || crypto.randomBytes(6).toString('base64url');
  const key = editKey && id ? editKey : crypto.randomBytes(12).toString('base64url');
  // Hotel / car / paid flights saved on the trip in the iPhone app (plans[].stays), so family see the whole
  // itinerary: only the fields worth showing, nothing else from the trip.
  const str = (v, n) => String(v ?? '').slice(0, n);
  const stays = (Array.isArray(plan.stays) ? plan.stays : []).slice(0, 30)
    .filter(x => x && ['hotel', 'car', 'flight'].includes(x.kind))
    .map(x => ({
      kind: x.kind, name: str(x.name, 120), link: /^https:\/\//.test(x.link || '') ? str(x.link, 600) : '',
      price: Number.isFinite(Number(x.price)) && x.price !== null && x.price !== '' ? Number(x.price) : null,
      from: str(x.from, 10), to: str(x.to, 10), status: ['idea', 'chosen', 'booked'].includes(x.status) ? x.status : 'idea',
      ref: str(x.ref, 40), cancelBy: str(x.cancelBy, 10), note: str(x.note, 300), address: str(x.address, 200),
    }));
  const entry = { plan: { title: typeof plan.title === 'string' ? plan.title.slice(0, 120) : '', options, stays }, editKey: key, updated: Date.now() };
  keepShare(newId, entry);
  await store.set('share:' + newId, entry, SHARE_TTL);
  res.json({ id: newId, editKey: key, persistent: store.enabled });
}));

app.get('/api/share/:id', wrap(async (req, res) => {
  const id = String(req.params.id || '');
  const entry = shares.get(id) || await store.need('share:' + id);
  if (!entry) throw new HttpError('This shared trip has expired or was not found.', 404);
  res.json({ plan: entry.plan, updated: entry.updated, liveAvailable: Boolean(keys.get('airlabs')) });
}));


/* ---------- phone alerts ---------- */
const ALERT_SECRET = (process.env.ALERT_SECRET || '').trim();

const ALERT_CACHE_MS = Number(process.env.ALERT_CACHE_MS) || 4 * 60e3; // shorter than the 10-minute schedule

app.use(['/api/push', '/api/watch', '/api/alerts', '/api/requests'], (req, res, next) => { alerts.setSubject(req.get('host')); next(); });

app.get('/api/push/key', wrap(async (req, res) => {
  const k = await alerts.vapid();
  res.json({
    publicKey: k.publicKey,
    persistent: alerts.persistent(),
    ready: Boolean(ALERT_SECRET && (keys.get('airlabs') || keys.get('adb'))),
  });
}));

app.post('/api/watch', wrap(async (req, res) => {
  const { id, subscription, plan, app: fromApp } = req.body || {};
  // The iPhone app has no browser subscription: its alerts go to the bell, which sends an Apple push.
  const uid = req.auth?.user?.id;
  if (!plan?.options || (!subscription?.endpoint && !(fromApp && uid))) throw new HttpError('Missing subscription or plan.');
  res.json({ id: await alerts.upsert({ id, subscription: subscription?.endpoint ? subscription : null, plan, user: uid }) });
}));

// Signing out on a browser: before the session ends, that browser stops getting this person's notifications
// (flight alerts and Requests). Called by the website's Sign out; the browser's subscription itself stays.
app.post('/api/push/forget', wrap(async (req, res) => {
  const uid = req.auth?.user?.id;
  const endpoint = typeof req.body?.endpoint === 'string' ? req.body.endpoint.slice(0, 1000) : '';
  if (!uid) throw new HttpError('Please sign in.', 401);
  if (!/^https:\/\//.test(endpoint)) throw new HttpError('Missing subscription.');
  const [watches] = await Promise.all([alerts.forgetEndpoint(uid, endpoint), requests.forgetEndpoint(uid, endpoint)]);
  res.json({ ok: true, watches });
}));

app.delete('/api/watch/:id', wrap(async (req, res) => {
  await alerts.remove(String(req.params.id));
  res.json({ ok: true });
}));

// Trip planner (Ask Waypoint): asks for missing details, then suggests places with itineraries.
// Claude when the admin saved a key (limited per person, since it costs money), else the built-in guide.
const planUses = new Map();
app.post('/api/trip-plan', wrap(async (req, res) => {
  const b = req.body || {};
  const who = req.auth?.user?.id || clientIp(req);
  const hour = Math.floor(Date.now() / 3600e3);
  const u = planUses.get(who);
  const used = u && u.hour === hour ? u.n : 0;
  if (used >= 15) throw new HttpError('That’s a lot of trip ideas for one hour. Try again a bit later.', 429);
  // Monthly Claude credits (lib/credits.js): out of credits → the free built-in guide.
  const uid = req.auth?.user?.id;
  const admin = Boolean(req.auth?.admin);
  // Credits that can't be read right now: the free guide answers, rather than an error (or an uncounted Claude plan).
  const hasKey = Boolean(uid && keys.get('claude'));
  const before = hasKey ? await credits.status(uid, admin).catch(() => null) : null;
  const out = await tripPlanner.plan({
    text: String(b.text || '').slice(0, 800), answers: b.answers && typeof b.answers === 'object' ? b.answers : {},
    home: /^[A-Z]{3}$/.test(String(b.home || '')) ? b.home : '', skip: Boolean(b.skip),
    claude: !hasKey || Boolean(before && (before.unlimited || before.left > 0)),
    claudeNote: !before ? "Waypoint couldn't check your Claude credits just now, so these come from Waypoint's built-in guide." : `You've used all ${before?.limit ?? 0} of your${admin ? ' admin' : ''} Claude credits this month, so these come from Waypoint's built-in guide. Credits refill on ${fmtResets(before?.resets)}.`,
  });
  if (!out.ask) planUses.set(who, { hour, n: used + 1 });
  const { usage, ...rest } = out;
  if (out.source === 'claude' && uid) {
    const spent = credits.cost(usage);
    // The plan is written: show it even if the credits can't be saved this moment.
    try {
      await credits.spend(uid, spent);
      rest.credits = { spent, ...await credits.status(uid, admin) };
    } catch (e) { console.error('credits:', e.message); }
  } else if (before) rest.credits = { spent: 0, ...before };
  res.json(rest);
}));

const fmtResets = d => (d ? new Date(`${d}T12:00:00Z`).toLocaleDateString('en-US', { month: 'long', day: 'numeric', timeZone: 'UTC' }) : 'the 1st');
app.get('/api/credits', wrap(async (req, res) => {
  res.json({ claude: Boolean(keys.get('claude')), ...await credits.status(req.auth.user.id, Boolean(req.auth.admin)) });
}));

// Live price (Google Flights via SerpApi), only when someone taps "Check live price".
// One search per route and day, shared for 45 minutes; counts toward the serpapi monthly limit.
app.get('/api/live-price', wrap(async (req, res) => {
  const key = keys.get('serpapi');
  if (!key) throw new HttpError("Live prices aren't set up yet. The admin can add a SerpApi key in Settings.", 503);
  const dep = String(req.query.dep || '').toUpperCase(), arr = String(req.query.arr || '').toUpperCase();
  const date = String(req.query.date || '');
  const flights = String(req.query.flights || '').split(',').map(f => f.trim().toUpperCase()).filter(f => /^[A-Z0-9]{2}\d{1,4}[A-Z]?$/.test(f)).slice(0, 4);
  if (!/^[A-Z]{3}$/.test(dep) || !/^[A-Z]{3}$/.test(arr) || !realDay(date)) throw new HttpError('Missing route or date.');
  const days = (Date.parse(date + 'T12:00:00Z') - Date.now()) / 86400e3;
  if (days < -1) throw new HttpError("That flight has already gone, so there's no price to check.");
  if (days > 330) throw new HttpError('Prices are only available up to about 11 months ahead.');
  try { res.json(await livePrice.price({ dep, arr, date, flights }, key, cached)); }
  catch (e) { throw e instanceof HttpError || e.quota ? e : new HttpError(e.message, e.status || 502); }
}));

// Travel companions: send a trip to another member (it lands in their bell; one tap adds it to
// their Home), and tell everyone on a trip "got on" / "didn't get on". Shared trips are kept 60 days.
const companionHits = new Map();
const sharedTrips = new Map(); // memory copy (Upstash is the lasting one)
const companionLimit = id => {
  const now = Date.now();
  const recent = (companionHits.get(id) || []).filter(t => now - t < 3600e3);
  if (recent.length >= 30) throw new HttpError('That\'s a lot of messages for one hour. Try again later.', 429);
  companionHits.set(id, [...recent, now]);
};
app.post('/api/companions/send', wrap(async (req, res) => {
  const me = req.auth.user;
  companionLimit(me.id);
  const plan = req.body?.plan;
  // Each flight needs its number, airports and date: the other person adds the trip to their Home as it is.
  const options = tripOptions(plan?.options, { max: 6, perOption: 4, flights: fullSeg });
  if (!options.length) throw new HttpError('Nothing to send.');
  const to = await accounts.findByEmail(req.body?.email);
  if (!to) throw new HttpError("No Waypoint account uses that email. Ask them for the personal email they sign in with.", 404);
  if (to.id === me.id) throw new HttpError("That's you.");
  // A trip's key is "first airport|last airport|first date": without one the website drops the trip.
  const segs = options[0].segments;
  const madeKey = `${segs[0].dep}|${segs[segs.length - 1].arr}|${segs[0].date}`;
  const clean = { key: (typeof plan.key === 'string' && plan.key.trim() ? plan.key : madeKey).slice(0, 60), title: String(plan.title || 'A trip').slice(0, 80),
    options: options.map(o => ({ segments: o.segments.map(({ watch, ...s }) => s) })) };
  const id = crypto.randomBytes(9).toString('base64url');
  const rec = { from: { id: me.id, name: me.name }, to: to.id, plan: clean, at: Date.now() };
  sharedTrips.set(id, rec);
  await store.set('tr:' + id, rec, 60 * 86400).catch(() => {});
  await inbox.add(to.id, { title: `${me.name} shared a trip with you`, body: `${clean.title}. Tap to add it to your Home.`, url: `/?trip=${id}` }, 'trip');
  res.json({ ok: true, to });
}));
app.get('/api/companions/trip/:id', wrap(async (req, res) => {
  const tid = String(req.params.id).slice(0, 20);
  const t = sharedTrips.get(tid) || await store.need('tr:' + tid);
  if (!t || (t.to !== req.auth.user.id && t.from.id !== req.auth.user.id)) throw new HttpError('This shared trip has expired.', 404);
  res.json({ from: t.from, plan: t.plan });
}));
app.post('/api/companions/notify', wrap(async (req, res) => {
  const me = req.auth.user;
  companionLimit(me.id);
  const what = req.body?.what === 'missed' ? 'missed' : 'on';
  const flight = String(req.body?.flight || '').slice(0, 8);
  // `to` must be a list of account ids; anything else (a string, an object) used to crash this with a server error.
  const to = Array.isArray(req.body?.to) ? req.body.to : [];
  const ids = await accounts.activeIds([...new Set(to.map(String))].filter(id => id !== me.id).slice(0, 10));
  const title = what === 'on' ? `${me.name} got on ${flight}` : `${me.name} didn't get on ${flight}`;
  const body = what === 'on' ? 'They cleared the standby list.' : 'They are looking at the next options.';
  await Promise.all(ids.map(id => inbox.add(id, { title, body, url: '/?tab=plan' }, 'trip')));
  res.json({ sent: ids.length });
}));

// Sync: trips, My flights, My map and saved itineraries follow the account to every device.
app.get('/api/sync', wrap(async (req, res) => {
  const have = {};
  for (const part of String(req.query.have || '').split(',')) {
    const [k, v] = part.split(':');
    if (sync.LISTS.includes(k)) have[k] = Number(v) || 0;
  }
  res.json({ lists: await sync.get(req.auth.user.id, have), now: Date.now() });
}));
app.put('/api/sync/:list', express.json({ limit: '600kb' }), wrap(async (req, res) => {
  // base: the save this device had before its change (lib/sync.js); a newer one from another device → 409 with it.
  try {
    const out = await sync.put(req.auth.user.id, String(req.params.list), req.body?.v, req.body?.base == null ? undefined : Number(req.body.base));
    res.status(out.conflict ? 409 : 200).json(out.conflict ? { ...out, error: 'This list just changed on another device. Try again.' } : out);
  }
  catch (e) { throw new HttpError(e.message, e.status || 400); }
}));

// The notification bell: list, mark read (one or 'all'), delete (one or 'all').
app.get('/api/inbox', wrap(async (req, res) => res.json(await inbox.list(req.auth.user.id))));
app.post('/api/inbox/read', wrap(async (req, res) => {
  await inbox.markRead(req.auth.user.id, String(req.body?.id || 'all'));
  res.json(await inbox.list(req.auth.user.id));
}));
app.delete('/api/inbox/:id', wrap(async (req, res) => {
  await inbox.remove(req.auth.user.id, String(req.params.id));
  res.json(await inbox.list(req.auth.user.id));
}));

app.post('/api/push/test', wrap(async (req, res) => {
  const sub = req.body?.subscription;
  if (!sub?.endpoint) throw new HttpError('Missing subscription.');
  const r = await alerts.send(sub, { title: 'Waypoint alerts are on', body: "You'll hear about delays, gate changes and cancellations.", url: '/' });
  res.json(r);
}));

/* ---------- load requests, open to everyone ---------- */
const clientIp = req => String(req.get('x-forwarded-for') || req.ip || '').split(',')[0].trim();
const member = async req => req.auth.user;
// Push to people; forget phones whose registration has expired.
const pushAll = list => Promise.all((list || []).map(async n => {
  if (!n.subscription?.endpoint) return; // the iPhone app: Apple push goes out from the bell instead
  const level = calm.level(null, (await prefs.peek(n.member)).alerts); // silent in their quiet hours
  const r = await alerts.send(n.subscription, await prefs.apply(n.member, n.payload), level);
  if (r.gone) await requests.dropSub(n.member);
})).catch(() => {});
// When a flight's notifications should leave the bell: 2 hours after it lands. Landing comes from the
// real arrival time when known, else departure (local time at the airport) plus flying time by distance.
function localToUtc(date, time, tz) {
  const guess = Date.parse(`${date}T${time || '12:00'}:00Z`);
  if (!tz || !Number.isFinite(guess)) return guess;
  try {
    const parts = Object.fromEntries(new Intl.DateTimeFormat('en-US', { timeZone: tz, hourCycle: 'h23',
      year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit' })
      .formatToParts(new Date(guess)).map(p => [p.type, p.value]));
    const shown = Date.parse(`${parts.year}-${parts.month}-${parts.day}T${parts.hour}:${parts.minute}:00Z`);
    return guess - (shown - guess);
  } catch { return guess; }
}
function flightEndsAt(f) {
  if (!f) return null;
  if (f.arrAbs) return f.arrAbs + 2 * 3600e3;
  const a = places.info(f.dep), b = places.info(f.arr);
  const dep = f.depAbs || localToUtc(f.date, f.time, a?.tz);
  if (!Number.isFinite(dep)) return null;
  let mins = 6 * 60;
  if (a?.lat != null && b?.lat != null) {
    const r = Math.PI / 180;
    const h = Math.sin((b.lat - a.lat) * r / 2) ** 2 + Math.cos(a.lat * r) * Math.cos(b.lat * r) * Math.sin((b.lon - a.lon) * r / 2) ** 2;
    const miles = 3958.8 * 2 * Math.asin(Math.sqrt(h));
    mins = Math.round(miles / 8 + 30); // about 480 mph plus taxi and climb
  }
  return dep + (mins + 120) * 60e3;
}
// File notifications in each person's bell (whether or not their phone gets a push).
const fileAll = (list, flight) => {
  const expires = flightEndsAt(flight);
  return Promise.all((list || []).map(n => inbox.add(n.member, n.payload, n.kind, expires, { ring: n.ring !== false }))).catch(() => {});
};
// The finder is open to anyone, so cap searches per address to protect the AirLabs quota.
const searches = new Map();
function searchLimit(req) {
  const ip = clientIp(req);
  const now = Date.now();
  const recent = (searches.get(ip) || []).filter(t => now - t < 3600e3);
  if (recent.length >= 40) throw new HttpError('Too many flight searches. Try again in a bit.', 429);
  searches.set(ip, [...recent, now]);
}
// Old private groups held loads; clear them out once.
store.dropMatching('grp:*').catch(() => {});

// Requests must be for real flights. People find them here (by number or by
// route, from the cached AirLabs schedule) and each result is signed, so
// asking about it needs no second lookup.
let signKey = null;
async function flightSig(f) {
  if (!signKey) signKey = (await store.need('signkey')) || null;
  if (!signKey) {
    signKey = crypto.randomBytes(32).toString('hex');
    await store.set('signkey', signKey, 10 * 365 * 86400);
  }
  return crypto.createHmac('sha256', signKey)
    .update([f.flight, f.date, f.dep, f.arr, f.time].map(v => String(v || '')).join('|'))
    .digest('base64url').slice(0, 22);
}
const sigMatches = (a, b) => typeof a === 'string' && a.length === b.length && crypto.timingSafeEqual(Buffer.from(a), Buffer.from(b));
const GROUP_MAX_AGE_DAYS = 60;

// Every leg of a flight number scheduled on a local date (also matches codeshare numbers).
async function scheduledFlights(flight, date, apiKey, stats) {
  const { rows } = await getRoutes({ flight_iata: flight }, apiKey, stats);
  const day0 = dayStart(date);
  const seen = new Set();
  const out = [];
  for (const r of rows) {
    const l = normalizeRoute(r);
    if (!l || seen.has(l.id) || (l.flight !== flight && !l.alsoSoldAs.includes(flight))) continue;
    if (!operatesOn(l, day0) || isStale(l, GROUP_MAX_AGE_DAYS)) continue;
    seen.add(l.id);
    const inst = instanceOn(l, day0);
    out.push({
      flight, airline: flight.slice(0, 2), dep: l.dep, arr: l.arr, date, time: hhmm(l.depMin),
      arrTime: localParts(inst.arrAbs, l.arrOff).time, aircraft: l.aircraft || null, depAbs: inst.depAbs,
      operatedBy: l.flight !== flight ? l.flight : null,
    });
  }
  return out.sort((a, b) => a.depAbs - b.depAbs);
}
const requestFlightNo = v => {
  const f = String(v || '').toUpperCase().replace(/\s+/g, '');
  if (!/^[A-Z0-9]{2}\d{1,4}[A-Z]?$/.test(f)) throw new HttpError('Enter a flight number like DL1234.');
  return f;
};

app.get('/api/requests/flights', wrap(async (req, res) => {
  await member(req);
  searchLimit(req);
  const apiKey = apiKeyFrom(req);
  const stats = { calls: 0, cached: 0, truncated: false };
  const date = isoDate(req.query.date);
  let flights;
  let message = null;
  if (req.query.flight) {
    const flight = requestFlightNo(req.query.flight);
    flights = await scheduledFlights(flight, date, apiKey, stats);
    if (!flights.length) message = `${flight} isn't on the schedule that day. Check the number and date, or search by route.`;
  } else {
    const from = airportCode(req.query.from, 'From');
    const to = airportCode(req.query.to, 'To');
    if (from === to) throw new HttpError('From and To need to be different airports.');
    const airline = airlineCode(req.query.airline);
    const nonstop = async al => {
      const { rows } = await getRoutes({ dep_iata: from, arr_iata: to, airline_iata: al }, apiKey, stats);
      return departuresForDay(rows, from, date, al, GROUP_MAX_AGE_DAYS).flights.filter(f => f.arr === to);
    };
    let list = airline ? await nonstop(airline) : [];
    if (!list.length) {
      list = await nonstop('');
      if (airline && list.length) message = `No ${airline} nonstops on this route that day, so other airlines are shown.`;
    }
    flights = list.map(f => ({
      flight: f.flight, airline: f.airline, dep: from, arr: to, date, time: f.depTime, arrTime: f.arrTime,
      aircraft: f.aircraft || null, depAbs: f.depAbs, operatedBy: f.codeshareOf || null,
    }));
    if (!flights.length) message = `No nonstop flights found from ${from} to ${to} that day.`;
  }
  const before = flights.length;
  flights = flights.filter(f => !f.depAbs || f.depAbs > Date.now() - 30 * 60e3);
  if (before && !flights.length) message = 'Those flights have already left.';
  for (const f of flights) f.sig = await flightSig(f);
  res.json({ flights, message });
}));

app.get('/api/requests', wrap(async (req, res) => {
  res.json({ ...await requests.list(await member(req), Boolean(req.auth.admin)), persistent: requests.persistent() });
}));
// A flight someone wants to ask or share loads about, checked against the schedule.
async function verifiedFlight(req, b) {
  const claimed = {
    flight: requestFlightNo(b.flight), date: isoDate(b.date),
    dep: String(b.dep || '').toUpperCase(), arr: String(b.arr || '').toUpperCase(), time: String(b.time || ''),
  };
  if (b.sig && sigMatches(b.sig, await flightSig(claimed))) return claimed;
  // Not from the flight finder (e.g. a saved plan): check the schedule.
  searchLimit(req);
  const found = await scheduledFlights(claimed.flight, claimed.date, apiKeyFrom(req), { calls: 0, cached: 0, truncated: false });
  const f = found.find(x => (!claimed.dep || x.dep === claimed.dep) && (!claimed.arr || x.arr === claimed.arr));
  if (!f) {
    throw new HttpError(`${claimed.flight}${claimed.dep ? ` from ${claimed.dep}` : ''} isn't on the schedule that day. Find it with Search flights on the Requests tab.`);
  }
  return f;
}

app.post('/api/requests', wrap(async (req, res) => {
  const me = await member(req);
  const b = req.body || {};
  const f = await verifiedFlight(req, b);
  const out = await requests.ask(me, { ...f, airline: b.airline || f.airline || f.flight.slice(0, 2) }, b.note);
  await Promise.all([pushAll(out.notify), fileAll(out.inbox, out.request)]);
  res.json({ request: out.request, existed: Boolean(out.existed) });
}));
// Every plan of a trip at once: one request per flight, one notification for all of them. A flight that isn't on the
// schedule (or has left) doesn't hold up the rest.
app.post('/api/requests/batch', wrap(async (req, res) => {
  const me = await member(req);
  const list = Array.isArray(req.body?.flights) ? req.body.flights.slice(0, 8) : [];
  if (!list.length) throw new HttpError('Choose at least one flight.');
  const good = [], failed = [];
  for (const b of list) {
    const flight = String(b?.flight || '').slice(0, 8);
    if (Number(b?.depAbs) && Number(b.depAbs) < Date.now() - 30 * 60e3) { failed.push({ flight, message: `${flight} has already left.` }); continue; }
    try {
      const f = await verifiedFlight(req, b || {});
      good.push({ ...f, airline: b.airline || f.airline || f.flight.slice(0, 2) });
    } catch (e) {
      if (!(e instanceof HttpError) || !e.status || e.status >= 429) throw e;
      failed.push({ flight, message: e.message });
    }
  }
  if (!good.length) throw new HttpError(failed[0].message);
  const out = await requests.askMany(me, good, req.body?.note);
  if (!out.added && !out.existed) throw new HttpError(out.refused[0].why);
  // The bell keeps it until the last of these flights is over.
  const last = out.requests.reduce((a, b) => ((flightEndsAt(b) || 0) > (flightEndsAt(a) || 0) ? b : a));
  await Promise.all([pushAll(out.notify), fileAll(out.inbox, last)]);
  res.json({ added: out.added, existed: out.existed, failed: [...failed, ...out.refused.map(x => ({ flight: x.flight, message: x.why }))], requests: out.requests });
}));
app.post('/api/requests/loads', wrap(async (req, res) => {
  const me = await member(req);
  const b = req.body || {};
  const f = await verifiedFlight(req, b);
  const out = await requests.shareLoads(me, { ...f, airline: b.airline || f.airline || f.flight.slice(0, 2) }, b);
  await Promise.all([pushAll(out.notify), fileAll(out.inbox, out.request)]);
  res.json({ request: out.request });
}));
app.post('/api/requests/:id/answers', wrap(async (req, res) => {
  const out = await requests.answer(await member(req), String(req.params.id), req.body || {});
  await Promise.all([pushAll(out.notify), fileAll(out.inbox, out.request)]);
  res.json({ request: out.request });
}));
app.delete('/api/requests/:id/answers/:aid', wrap(async (req, res) => {
  res.json(await requests.removeAnswer(await member(req), String(req.params.id), String(req.params.aid), Boolean(req.auth.admin)));
}));
app.delete('/api/requests/:id', wrap(async (req, res) => {
  res.json(await requests.remove(await member(req), String(req.params.id), Boolean(req.auth.admin)));
}));
app.post('/api/requests/push', wrap(async (req, res) => {
  const mode = ['off', 'answers', 'all'].includes(req.body?.mode) ? req.body.mode : 'off';
  res.json(await requests.setPush(await member(req), req.body?.subscription || null, mode, req.body?.app === true));
}));

// Called every 10 minutes by a free scheduler such as cron-job.org.
let sweptSeen = '';
app.get('/api/alerts/run', wrap(async (req, res) => {
  if (!ALERT_SECRET || req.query.secret !== ALERT_SECRET) throw new HttpError('Not allowed.', 403);
  const serverAirLabs = keys.get('airlabs');
  const serverAdb = keys.get('adb');
  const result = await alerts.run(async f => {
    let st = null;
    if (serverAirLabs) {
      const lv = await cached(`alertflight:${f.flight}`, ALERT_CACHE_MS, noStats(),
        () => airlabsData('flight', { flight_iata: f.flight }, serverAirLabs, { calls: 0 })).catch(() => null);
      if (lv && lv.dep_iata === f.dep && (!lv.arr_iata || !f.arr || lv.arr_iata === f.arr)
        && String(lv.dep_time || '').slice(0, 10) === f.date) {
        st = {
          status: lv.status || null,
          delay: Number(lv.dep_delayed ?? lv.delayed ?? 0) || 0,
          est: (lv.dep_estimated || '').slice(11, 16) || null,
          gate: lv.dep_gate || null,
          cancelled: lv.status === 'cancelled',
          baggage: lv.arr_baggage || null,
          reg: lv.reg_number || null,
          plane: planes.plane(f.flight.slice(0, 2), 'AirLabs', lv.aircraft_icao || lv.model),
        };
      }
    }
    if (!st && serverAdb) {
      const legs = await cached(`adbflight:${f.flight}:${f.date}`, 10 * 60e3, noStats(),
        () => adb.flightOnDate(f.flight, f.date, serverAdb, { adb: 0 })).catch(() => []);
      const m = legs.find(x => x.dep === f.dep && (!x.arr || !f.arr || x.arr === f.arr));
      if (m) {
        const delay = m.revisedDep && m.schedDep ? Math.max(0, (Number(m.revisedDep.slice(0, 2)) * 60 + Number(m.revisedDep.slice(3))) - (Number(m.schedDep.slice(0, 2)) * 60 + Number(m.schedDep.slice(3)))) : 0;
        const s = String(m.status || '').toLowerCase();
        st = {
          status: s.startsWith('cancel') ? 'cancelled' : s === 'departed' || s === 'enroute' ? 'active' : s === 'arrived' ? 'landed' : 'scheduled',
          delay, est: m.revisedDep, gate: m.depGate, cancelled: s.startsWith('cancel'), baggage: m.baggage, reg: m.reg,
          plane: planes.plane(f.flight.slice(0, 2), 'AeroDataBox', m.aircraft),
        };
      }
    }
    // Last backup: FlightAware (its free allowance is kept for lookups, so it's tried after the others).
    const serverFa = keys.get('flightaware');
    if (!st && serverFa && await quota.available('fa')) {
      const list = await cached(`fa:${f.flight}`, ALERT_CACHE_MS, noStats(), () => flightAware.flights(f.flight, serverFa)).catch(() => []);
      const lv = list.find(x => x.dep_iata === f.dep && (!x.arr_iata || !f.arr || x.arr_iata === f.arr) && String(x.dep_time || '').slice(0, 10) === f.date);
      if (lv) {
        st = {
          status: lv.status, delay: lv.dep_delayed || 0, est: (lv.dep_estimated || '').slice(11, 16) || null,
          gate: lv.dep_gate, cancelled: lv.status === 'cancelled', baggage: lv.arr_baggage, reg: lv.reg_number,
          plane: planes.plane(f.flight.slice(0, 2), 'FlightAware', lv.aircraft_icao || lv.model),
        };
      }
    }
    // A smaller or bigger plane than the airline first planned (lib/planes.js).
    if (st && st.plane) {
      const swap = await planes.note(f.flight, f.date, f.dep, st.plane).catch(() => null);
      if (swap) st.swap = { key: `${swap.from.type}>${swap.to.type}`, src: st.plane.src, text: planes.swapText(swap.from, swap.to) };
    }
    let inboundAt = null;
    // Late incoming plane, checked at most every 30 minutes per aircraft.
    if (st && st.reg && serverAdb && f.depAbs) {
      const legs = await cached(`adbreg:${st.reg}:${f.date}`, 30 * 60e3, noStats(),
        () => adb.flightsByReg(st.reg, f.date, serverAdb, { adb: 0 })).catch(() => []);
      const inbound = legs.filter(x => x.arr === f.dep && Number.isFinite(x.arrUtc) && x.arrUtc <= f.depAbs)
        .sort((a, b) => b.arrUtc - a.arrUtc)[0];
      if (inbound && Number.isFinite(inbound.arrRevisedUtc)) {
        st.inboundLate = Math.round((inbound.arrRevisedUtc - inbound.arrUtc) / 60000);
      }
      if (inbound) inboundAt = { from: inbound.dep, status: inbound.status, arrive: Number.isFinite(inbound.arrRevisedUtc) ? inbound.arrRevisedUtc : inbound.arrUtc };
    }
    // Why it's late: the plane, or the FAA's own list (one free request for everybody, lib/faa.js).
    if (st && f.depAbs && !['active', 'en-route', 'landed'].includes(String(st.status || ''))) {
      const depAbs = f.depAbs + (Number(st.delay) || 0) * 60e3;
      const map = why.soonInUS(f.dep, f.arr, depAbs) ? await faa.read() : {};
      const w = why.explain({ dep: f.dep, arr: f.arr, schedDepAbs: f.depAbs, depAbs, delay: st.delay, cancelled: st.cancelled, inbound: inboundAt, wide: wideBody(st.plane?.type), map });
      if (w) st.why = { text: w.text, late: w.late, kind: w.kind, hold: w.hold };
    }
    return st;
  }, (userId, payload, f, note) => inbox.add(userId, payload, 'alert', flightEndsAt(f), note),
  (userId, f) => seen.forFlight(userId, f.flight, f.date, f.dep));
  // Once a day: seat numbers whose flight is over are deleted (lib/seen.js).
  const day = new Date().toISOString().slice(0, 10);
  if (sweptSeen !== day) {
    sweptSeen = day;
    accounts.allIds().then(ids => seen.sweep(ids)).catch(() => { sweptSeen = ''; });
  }
  // Fare watches: about once a day each, a few per run (live prices, shared cache, serpapi limit).
  const serp = keys.get('serpapi');
  if (serp) {
    result.fares = await fareWatch.run(
      w => livePrice.price(w, serp, cached).then(r => r.price ?? (w.flights.length ? null : r.cheapest)),
      async (uid, w, price, before) => {
        const payload = {
          title: `Price drop: ${w.flights.join(' + ') || `${w.dep}-${w.arr}`} now $${price}`,
          body: `${w.dep} to ${w.arr} on ${dayText(w.date)}${before != null ? `, down from $${before}` : ''}${w.target && price <= w.target ? ' (at or under your target)' : ''}.`,
          url: '/?tab=plan', tag: `fare-${w.id}`,
        };
        const level = await inbox.add(uid, payload, 'fare');
        if (w.sub && level !== 'off') await alerts.send(w.sub, await prefs.apply(uid, payload), level).catch(() => {});
      },
    ).catch(e => ({ error: e.message }));
  }
  // Live Activities in the iPhone app: push status changes to the Lock Screen and Dynamic Island.
  if (serverAirLabs && apns.ready()) {
    result.liveActivities = await apns.updateActivities(async a => {
      const lv = await cached(`alertflight:${a.flight}`, ALERT_CACHE_MS, noStats(),
        () => airlabsData('flight', { flight_iata: a.flight }, serverAirLabs, { calls: 0 })).catch(() => null);
      if (!lv || lv.dep_iata !== a.dep || String(lv.dep_time || '').slice(0, 10) !== a.date) return null;
      const st = liveActivityState(lv);
      // The latest loads someone shared for this flight (the same Requests feed the person sees in the app).
      const loads = await requests.latestLoads(a.flight, a.date).catch(() => null);
      if (loads) st.loads = requests.loadsText(loads);
      return st;
    }, async (a, st) => {
      // The seat line before take-off: what this person saw themselves (lib/seen.js), else the shared loads.
      if (['enroute', 'landed', 'cancelled'].includes(st.phase)) return {};
      const seats = seen.pick(await seen.forFlight(a.uid, a.flight, a.date, a.dep), await requests.latestLoads(a.flight, a.date).catch(() => null));
      return seats ? { seats } : {};
    }).catch(e => ({ error: e.message }));
  }
  res.json(result);
}));

// The Live Activity's content (ios/Shared/FlightAttributes.swift ContentState) from an AirLabs flight.
function liveActivityState(lv) {
  const utc = s => (s ? Date.parse(String(s).replace(' ', 'T') + 'Z') : 0);
  const hm = s => String(s || '').slice(11, 16);
  const delay = Math.max(0, Number(lv.dep_delayed ?? lv.delayed ?? 0) || 0);
  const raw = String(lv.status || 'scheduled');
  const phase = raw === 'cancelled' ? 'cancelled' : raw === 'landed' ? 'landed' : raw === 'active' || raw === 'en-route' ? 'enroute' : delay >= 15 ? 'delayed' : 'scheduled';
  const statusText = { cancelled: 'Cancelled', landed: 'Landed', enroute: 'In the air', delayed: `Delayed ${span(delay)}`, scheduled: 'On time' }[phase];
  return {
    phase, statusText, delayMin: delay,
    depTime: hm(lv.dep_actual || lv.dep_estimated || lv.dep_time), arrTime: hm(lv.arr_actual || lv.arr_estimated || lv.arr_time),
    depGate: lv.dep_gate || null, arrGate: lv.arr_gate || null, baggage: lv.arr_baggage || null,
    depAbs: utc(lv.dep_actual_utc || lv.dep_estimated_utc || lv.dep_time_utc), arrAbs: utc(lv.arr_actual_utc || lv.arr_estimated_utc || lv.arr_time_utc),
    // Extra details. Height and speed are rounded so a small change isn't pushed as news.
    depTerminal: lv.dep_terminal ? String(lv.dep_terminal) : null, arrTerminal: lv.arr_terminal ? String(lv.arr_terminal) : null,
    depSched: hm(lv.dep_time) || null, arrSched: hm(lv.arr_time) || null,
    arrDelayMin: Math.max(0, arrDelayOf(lv) || 0),
    aircraft: lv.model || lv.aircraft_icao || null, tail: lv.reg_number || null,
    altFt: phase === 'enroute' && lv.alt != null ? Math.round(lv.alt * 3.28084 / 1000) * 1000 : null,
    speedMph: phase === 'enroute' && lv.speed != null ? Math.round(lv.speed / 1.609344 / 10) * 10 : null,
    ...boardingFor(lv, phase),
  };
}

// Boarding usually starts 30-50 minutes before departure by plane size (an estimate; the same rule as boardingLead
// in ios/Shared/FlightAttributes.swift), plus Waypoint's standby estimate for the scheduled time.
function boardingLead(aircraft) {
  const a = String(aircraft || '').toUpperCase();
  if (['A33', 'A34', 'A35', 'A38', 'B74', 'B76', 'B77', 'B78', '747', '767', '777', '787'].some(x => a.includes(x))) return 50;
  if (['CRJ', 'CR7', 'CR9', 'E14', 'E17', 'E19', 'E29', 'E75', 'E7W', 'EMB', 'ERJ', 'DH8', 'DHC', 'DASH', 'AT4', 'AT7', 'ATR', 'Q400'].some(x => a.includes(x))) return 30;
  return 40;
}
function boardingFor(lv, phase) {
  if (phase === 'enroute' || phase === 'landed' || phase === 'cancelled') return {};
  const lead = boardingLead(lv.aircraft_icao || lv.model);
  const dep = String(lv.dep_actual || lv.dep_estimated || lv.dep_time || '').slice(11, 16);
  const depUtc = Date.parse(String(lv.dep_actual_utc || lv.dep_estimated_utc || lv.dep_time_utc || '').replace(' ', 'T') + 'Z');
  const out = {};
  if (/^\d{2}:\d{2}$/.test(dep)) {
    const m = ((Number(dep.slice(0, 2)) * 60 + Number(dep.slice(3, 5)) - lead) % 1440 + 1440) % 1440;
    out.boardTime = `${String(Math.floor(m / 60)).padStart(2, '0')}:${String(m % 60).padStart(2, '0')}`;
  }
  if (Number.isFinite(depUtc)) out.boardAbs = depUtc - lead * 60000;
  try {
    const o = odds.legOdds({ depDate: String(lv.dep_time || '').slice(0, 10), depTime: String(lv.dep_time || '').slice(11, 16), aircraft: lv.aircraft_icao });
    if (o?.level) out.standby = o.level[0].toUpperCase() + o.level.slice(1);
  } catch {}
  return out;
}

// iPhone app: its push token (banners for bell notifications) and Live Activities to keep updated.
app.post('/api/apns/register', wrap(async (req, res) => res.json(await apns.register(signedInUser(req), req.body?.token, req.body?.env))));
app.post('/api/apns/test', wrap(async (req, res) => res.json(await apns.test(signedInUser(req)))));
app.delete('/api/apns/register/:token', wrap(async (req, res) => { await apns.unregister(signedInUser(req), req.params.token); res.json({ ok: true }); }));
app.post('/api/apns/activity', wrap(async (req, res) => res.json(await apns.trackActivity(signedInUser(req), req.body || {}))));
app.delete('/api/apns/activity/:token', wrap(async (req, res) => { await apns.stopActivity(signedInUser(req), req.params.token); res.json({ ok: true }); }));

// Fare watch = "Ticket price alerts" (Settings; "Alert me if it drops" after Check ticket price).
app.get('/api/farewatch', wrap(async (req, res) => res.json({ watches: await fareWatch.list(req.auth.user.id), max: fareWatch.MAX })));
app.post('/api/farewatch', wrap(async (req, res) => {
  const b = req.body || {};
  const flights = String(b.flights || '').split(',').map(f => f.trim().toUpperCase()).filter(f => /^[A-Z0-9]{2}\d{1,4}[A-Z]?$/.test(f));
  try {
    res.json({ watches: await fareWatch.add(req.auth.user.id, { dep: String(b.dep || '').toUpperCase(), arr: String(b.arr || '').toUpperCase(), date: String(b.date || ''), flights, last: b.last, target: b.target, subscription: b.subscription }) });
  } catch (e) { throw new HttpError(e.message, e.status || 400); }
}));
app.delete('/api/farewatch/:id', wrap(async (req, res) => res.json({ watches: await fareWatch.remove(req.auth.user.id, String(req.params.id)) })));

/* ---------- flight details ---------- */

function cabinFor(airline, type) {
  const code = cabins.aliases?.[airline] || airline;
  const al = cabins.airlines?.[code];
  const t = al?.types?.[type];
  if (!t) return null;
  const classes = al.classes.filter(c => c in t).map(c => ({ name: c, seats: t[c] }));
  const total = classes.every(c => c.seats != null) ? classes.reduce((n, c) => n + c.seats, 0) : null;
  return { classes, total, checked: Boolean(t.checked), note: t.note || null };
}

const localPart = s => (s ? { date: s.slice(0, 10), time: s.slice(11, 16) } : null);
const wideBody = type => /^(A3[3-5]|A38|B7[4-8])/.test(type || '') && !/^B75/.test(type || '');
// An airport's offset from UTC in minutes from a live record's local and UTC times ("2026-12-15 10:15").
const utcOffsetOf = (local, utc) => (local && utc ? utcOffset(String(local).slice(11, 16), String(utc).slice(11, 16)) : null);
// Minutes late at landing. Some records carry an estimated landing time but no arr_delayed (AeroDataBox through
// adbToLive, sometimes AirLabs): work it out from the estimate, so "In the air · 70m late" still shows.
function arrDelayOf(lv) {
  if (!lv) return null;
  if (lv.arr_delayed != null && Number.isFinite(Number(lv.arr_delayed))) return Number(lv.arr_delayed);
  const t = v => (v ? Date.parse(String(v).replace(' ', 'T') + 'Z') : NaN);
  const est = t(lv.arr_estimated_utc), sched = t(lv.arr_time_utc);
  return Number.isFinite(est) && Number.isFinite(sched) ? Math.max(0, Math.round((est - sched) / 60000)) : null;
}
const noStats = () => ({ calls: 0, cached: 0 });

async function safe(promise) {
  try { return await promise; } catch { return null; }
}

// An AeroDataBox leg in the shape of an AirLabs live record (used when the other services can't answer).
function adbToLive(m, flight) {
  const tz = code => places.info(code)?.tz;
  const at = (date, t) => (date && t ? `${date} ${t}` : null);
  const utcText = ms => (Number.isFinite(ms) ? new Date(ms).toISOString().slice(0, 16).replace('T', ' ') : null);
  const depDate = m.schedDepDate;
  const arrLocal = Number.isFinite(m.arrUtc) ? flightAware.local(new Date(m.arrUtc).toISOString(), tz(m.arr)) : null;
  const s = String(m.status || '').toLowerCase();
  const mm = t => (t ? Number(t.slice(0, 2)) * 60 + Number(t.slice(3, 5)) : null);
  const delay = m.revisedDep && m.schedDep ? Math.max(0, mm(m.revisedDep) - mm(m.schedDep)) : 0;
  return {
    flight_iata: flight, airline_iata: flight.slice(0, 2), dep_iata: m.dep, arr_iata: m.arr,
    dep_time: at(depDate, m.schedDep), dep_time_utc: utcText(m.depUtc),
    dep_estimated: m.revisedDep && m.revisedDep !== m.schedDep ? at(depDate, m.revisedDep) : null,
    dep_estimated_utc: m.revisedDep && m.revisedDep !== m.schedDep && Number.isFinite(m.depUtc) ? utcText(m.depUtc + delay * 60e3) : null,
    arr_time: arrLocal, arr_time_utc: utcText(m.arrUtc),
    arr_estimated: Number.isFinite(m.arrRevisedUtc) && m.arrRevisedUtc !== m.arrUtc ? flightAware.local(new Date(m.arrRevisedUtc).toISOString(), tz(m.arr)) : null,
    arr_estimated_utc: Number.isFinite(m.arrRevisedUtc) && m.arrRevisedUtc !== m.arrUtc ? utcText(m.arrRevisedUtc) : null,
    dep_delayed: delay, dep_gate: m.depGate, dep_terminal: m.depTerminal, arr_gate: m.arrGate, arr_terminal: m.arrTerminal,
    arr_baggage: m.baggage, reg_number: m.reg, model: m.aircraft,
    status: s.startsWith('cancel') ? 'cancelled' : s === 'arrived' || s === 'landed' ? 'landed' : s === 'departed' || s === 'enroute' ? 'active' : 'scheduled',
    _source: 'AeroDataBox',
  };
}

const utcMs = t => (t && Number.isFinite(Date.parse(String(t).replace(' ', 'T') + 'Z')) ? Date.parse(String(t).replace(' ', 'T') + 'Z') : null);

// How long the flight takes: what the timetable planned (gate to gate, plus FlightAware's planned wheels-up to
// wheels-down when it has one), the latest expectation while it's on its way, and what actually happened once
// it's down. Built only from data already fetched for /api/flight, so it costs no extra lookups.
function airTimeFor(e) {
  const w = e.wheels || {};
  const span = (a, b) => (Number.isFinite(a) && Number.isFinite(b) && b > a && b - a < 30 * 3600e3 ? Math.round((b - a) / 60000) : null);
  const at = (ms, code) => (Number.isFinite(ms) ? flightAware.local(new Date(ms).toISOString(), places.info(code)?.tz)?.slice(11, 16) || null : null);
  const landed = e.status === 'landed' || Number.isFinite(w.actOn) || Number.isFinite(w.gateIn);
  const up = w.actOff ?? null, down = w.actOn ?? null;
  const out = w.gateOut ?? null, inn = w.gateIn ?? null;
  const r = {
    planned: span(e.schedDepAbs, e.schedArrAbs), // gate to gate, from the timetable
    plannedAir: span(w.schedOff, w.schedOn), // wheels up → wheels down, when FlightAware plans one
    plannedFrom: at(e.schedDepAbs, e.dep), plannedTo: at(e.schedArrAbs, e.arr),
    up: at(up, e.dep), down: at(down, e.arr), out: at(out, e.dep), in: at(inn, e.arr),
    air: span(up, down), gate: span(out, inn),
    landed,
  };
  if (!landed && e.status !== 'cancelled') {
    // Expected: latest wheels-up/down estimate if there is one, else gate estimate to the latest landing time.
    const from = up ?? out ?? w.estOff ?? e.actDepAbs ?? e.depAbs;
    const to = w.estOn ?? e.arrAbs;
    r.expected = span(from, to);
    r.expectedKind = Number.isFinite(up ?? w.estOff) && Number.isFinite(w.estOn) ? 'air' : 'gate';
    if (Number.isFinite(up) || Number.isFinite(out)) r.sinceMs = up ?? out; // in the air (or rolling) since
    r.sinceKind = Number.isFinite(up) ? 'air' : 'gate';
  }
  return r;
}

// Live status for a flight number on a local date, from the first service that can answer:
// FlightAware (if its key is set) → AirLabs → AeroDataBox. Returns AirLabs-shaped records (one per leg).
// Last landing time worked out from a plane's position, per flight (see liveRecords).
const etaMemo = new Map();
setInterval(() => { for (const [k, v] of etaMemo) if (Date.now() - v.at > 14 * 3600e3) etaMemo.delete(k); }, 3600e3).unref();

const liveOnDay = date => r => r && r.dep_iata && String(r.dep_time || '').slice(0, 10) === date;

// The newest live report of this flight that a lookup or the 10-minute alert check saved in the last maxAge, or null.
// What it doesn't know (one service has the gate, another the plane) comes from the other copies just as recent.
async function savedLive(flight, date, maxAge) {
  const onDate = liveOnDay(date);
  const saved = [];
  for (const k of [`alertflight:${flight}`, `flight:${flight}`]) {
    const h = await peekCached(k, maxAge);
    const lv = h && h.v && !Array.isArray(h.v) && h.v.dep_iata ? h.v : null;
    if (onDate(lv)) saved.push({ t: h.t, recs: [lv] });
  }
  const faSaved = await peekCached(`fa:${flight}`, maxAge);
  if (faSaved && Array.isArray(faSaved.v)) { const hits = faSaved.v.filter(onDate); if (hits.length) saved.push({ t: faSaved.t, recs: hits }); }
  const adbSaved = await peekCached(`adbflight:${flight}:${date}`, maxAge);
  if (adbSaved && Array.isArray(adbSaved.v)) {
    const recs = adbSaved.v.filter(m => m.dep && m.schedDepDate === date).map(m => adbToLive(m, flight));
    if (recs.length) saved.push({ t: adbSaved.t, recs });
  }
  if (!saved.length) return null;
  saved.sort((a, b) => b.t - a.t);
  const others = saved.slice(1).flatMap(s => s.recs);
  const recs = saved[0].recs.map(r => {
    const out = { ...r };
    for (const o of others) {
      if (o.dep_iata !== r.dep_iata || (o.arr_iata && r.arr_iata && o.arr_iata !== r.arr_iata)) continue;
      for (const k of ['dep_gate', 'dep_terminal', 'arr_gate', 'arr_terminal', 'arr_baggage', 'reg_number', 'aircraft_icao']) {
        if (out[k] == null || out[k] === '') { if (o[k] != null && o[k] !== '') out[k] = o[k]; }
      }
    }
    return out;
  });
  return { t: saved[0].t, recs };
}

// soft: a screen that's open asks again by itself (&bg=1), nobody tapped. A copy up to 10 minutes old will do then: the
// alert check has usually just made one, so a phone left open at the gate for hours costs next to nothing.
const SOFT_AGE = 10.5 * 60e3;
async function liveRecords(flight, date, stats, soft = false) {
  const onDate = liveOnDay(date);
  if (soft) {
    const near = await savedLive(flight, date, SOFT_AGE);
    if (near) return { records: near.recs, other: null };
  }
  const fa = keys.get('flightaware');
  if (fa && await quota.available('fa')) {
    try {
      const list = await cached(`fa:${flight}`, 2 * 60e3, stats, () => flightAware.flights(flight, fa));
      const hits = list.filter(onDate);
      if (hits.length) return { records: hits, other: null };
    } catch (e) { if (e.status === 401) stats.faError = e.message; }
  }
  const al = keys.get('airlabs');
  let other = null;
  if (al && await quota.available('airlabs')) {
    const raw = await cached(`flight:${flight}`, 60e3, stats, () => airlabsData('flight', { flight_iata: flight }, al, stats))
      .catch(e => { if (e.status === 401) throw e; return null; });
    const lv = raw && !Array.isArray(raw) && raw.dep_iata ? raw : null;
    if (onDate(lv)) return { records: [lv], other: null };
    other = lv;
  }
  const adbKey = keys.get('adb');
  if (adbKey && await quota.available('adb')) {
    const legs = await cached(`adbflight:${flight}:${date}`, 10 * 60e3, noStats(), () => adb.flightOnDate(flight, date, adbKey, { adb: 0 }))
      .catch(() => []);
    const recs = legs.filter(m => m.dep && m.schedDepDate === date).map(m => adbToLive(m, flight));
    if (recs.length) return { records: recs, other };
  }
  // Nothing new could be asked for (lookups paused or no answer): use the newest copy the flight-alert check or an
  // earlier lookup saved in the last 45 minutes, so gates and delays still show. No extra requests.
  const saved = await savedLive(flight, date, 45 * 60e3);
  if (saved) {
    stats.savedLive = saved.t;
    return { records: saved.recs, other };
  }
  return { records: [], other };
}

app.get('/api/flight', wrap(async (req, res) => {
  const apiKey = keys.get('airlabs');
  const stats = { calls: 0, cached: 0, truncated: false };
  const flight = String(req.query.flight || '').toUpperCase().replace(/\s+/g, '');
  if (!/^[A-Z0-9]{2}\d{1,4}[A-Z]?$/.test(flight)) {
    throw new HttpError('Enter an airline and flight number, like Delta 1234.');
  }
  const date = isoDate(req.query.date);
  const day0 = dayStart(date);
  const soft = req.query.bg === '1'; // asked by a screen that's open, not by a tap (see liveRecords)

  if (!apiKey && !keys.get('flightaware') && !keys.get('adb')) {
    throw new HttpError("Flight data isn't set up yet. The admin needs to add a flight data key in Settings.", 503);
  }
  // The weekly schedule (AirLabs) is a nice-to-have here: if its limit is used up, live records alone will do.
  const [{ rows }, liveSet] = await Promise.all([
    apiKey ? getRoutes({ flight_iata: flight }, apiKey, stats).catch(e => { if (e.quota) return { rows: [] }; throw e; }) : { rows: [] },
    liveRecords(flight, date, stats, soft),
  ]);
  const lives = liveSet.records;
  // Another service answered, so the person doesn't need to hear that AirLabs is used up.
  if (lives.length) quota.clearBlocked();
  const live = lives[0] || liveSet.other || null;

  const seen = new Set();
  const legs = [];
  for (const r of rows) {
    const l = normalizeRoute(r);
    if (!l || l.flight !== flight || seen.has(l.id)) continue;
    seen.add(l.id);
    legs.push(l);
  }
  legs.sort((a, b) => (a.depMin - a.depOff) - (b.depMin - b.depOff));
  const runDays = [...new Set(legs.flatMap(l => (l.days.length ? l.days : DAYS)))];
  const onDay = legs.filter(l => operatesOn(l, day0));
  const liveOnDate = lives[0] || null;

  if (!onDay.length && !liveOnDate) {
    const msg = legs.length
      ? `${flight} isn't scheduled on that date. It runs on: ${DAYS.filter(d => runDays.includes(d)).join(', ')}.`
      : `No schedule found for ${flight}. Check the airline and flight number.`;
    return res.json({ flight, date, legs: [], message: msg, stats });
  }

  // Build one entry per leg; fall back to the live records alone if needed.
  const base = onDay.length ? onDay.map(l => [l, null]) : lives.map(x => [null, x]);
  const entries = base.map(([l, own]) => {
    // Live data belongs to one flight; match both airports so a same-number
    // flight later in the day doesn't inherit its gate or status.
    const lv = own || lives.find(x => x.dep_iata === l.dep && (!x.arr_iata || x.arr_iata === l.arr)) || null;
    const inst = l ? instanceOn(l, day0) : null;
    const schedDep = l ? localParts(inst.depAbs, l.depOff) : localPart(lv.dep_time);
    const schedArr = l ? localParts(inst.arrAbs, l.arrOff) : localPart(lv.arr_time);
    const depAbs = lv?.dep_estimated_utc ? Date.parse(lv.dep_estimated_utc.replace(' ', 'T') + 'Z')
      : lv?.dep_time_utc ? Date.parse(lv.dep_time_utc.replace(' ', 'T') + 'Z') : inst?.depAbs;
    const arrAbs = lv?.arr_estimated_utc ? Date.parse(lv.arr_estimated_utc.replace(' ', 'T') + 'Z')
      : lv?.arr_time_utc ? Date.parse(lv.arr_time_utc.replace(' ', 'T') + 'Z') : inst?.arrAbs;
    const type = lv?.aircraft_icao || l?.aircraft || null;
    const airline = l?.airline || lv?.airline_iata || flight.slice(0, 2);
    return {
      airline,
      dep: l?.dep || lv.dep_iata,
      arr: l?.arr || lv.arr_iata,
      depIcao: l?.depIcao || lv?.dep_icao || null,
      arrIcao: l?.arrIcao || lv?.arr_icao || null,
      depAbs,
      arrAbs,
      duration: l?.duration || lv?.duration || null,
      status: lv?.status || null,
      live: Boolean(lv),
      liveSource: lv ? (lv._source || 'AirLabs') : null,
      schedArrAbs: lv?.arr_time_utc ? Date.parse(lv.arr_time_utc.replace(' ', 'T') + 'Z') : inst?.arrAbs ?? null,
      schedDepAbs: lv?.dep_time_utc ? Date.parse(lv.dep_time_utc.replace(' ', 'T') + 'Z') : inst?.depAbs ?? null,
      // Each airport's offset from UTC in minutes (the same one its local times above use), for the time
      // difference on the flight screen ("Paris is 6 hours ahead").
      depOff: l ? l.depOff : utcOffsetOf(lv?.dep_time, lv?.dep_time_utc),
      arrOff: l ? l.arrOff : utcOffsetOf(lv?.arr_time, lv?.arr_time_utc),
      actDepAbs: lv?.dep_actual_utc ? Date.parse(lv.dep_actual_utc.replace(' ', 'T') + 'Z') : null,
      flightIcao: lv?.flight_icao || null,
      // Runway times (wheels up / down) and gate times when a service reports them; see airTimeFor().
      wheels: {
        schedOff: utcMs(lv?.off_sched_utc), estOff: utcMs(lv?.off_est_utc), actOff: utcMs(lv?.off_act_utc),
        schedOn: utcMs(lv?.on_sched_utc), estOn: utcMs(lv?.on_est_utc), actOn: utcMs(lv?.on_act_utc),
        gateOut: utcMs(lv?.out_act_utc) ?? (lv?._source === 'FlightAware' ? null : utcMs(lv?.dep_actual_utc)),
        gateIn: utcMs(lv?.in_act_utc) ?? (lv?._source === 'FlightAware' ? null : utcMs(lv?.arr_actual_utc)),
      },
      times: {
        schedDep, schedArr,
        estDep: localPart(lv?.dep_estimated), actDep: localPart(lv?.dep_actual),
        estArr: localPart(lv?.arr_estimated), actArr: localPart(lv?.arr_actual),
        depDelay: lv?.dep_delayed ?? lv?.delayed ?? null,
        arrDelay: arrDelayOf(lv),
      },
      gates: {
        depTerminal: lv?.dep_terminal || l?.depTerminal || null,
        depGate: lv?.dep_gate || null,
        arrTerminal: lv?.arr_terminal || l?.arrTerminal || null,
        arrGate: lv?.arr_gate || null,
        baggage: lv?.arr_baggage || null,
      },
      position: lv && lv.lat != null ? {
        lat: lv.lat, lng: lv.lng, altFt: lv.alt != null ? Math.round(lv.alt * 3.28084) : null,
        speedKt: lv.speed != null ? Math.round(lv.speed / 1.852) : null,
        heading: lv.dir ?? null, percent: lv.percent ?? null, etaMin: lv.eta ?? null,
      } : null,
      aircraft: {
        type,
        name: cabins.aircraftNames?.[type] || lv?.model || null,
        reg: lv?.reg_number || null,
        manufacturer: lv?.manufacturer || null,
        built: lv?.built || null,
        age: lv?.age ?? null,
        engine: lv?.engine || null,
        engineCount: lv?.engine_count || null,
      },
      cabin: cabinFor(airline, type),
      livePlane: lv ? planes.plane(airline, lv._source || 'AirLabs', lv.aircraft_icao || lv.model) : null,
      codeshareOf: l?.codeshareOf || lv?.cs_flight_iata || null,
      scheduleUpdated: l?.updated ? new Date(l.updated).toISOString().slice(0, 10) : null,
    };
  });

  // Cross-check against the airline's dated schedule when an AeroDataBox key is set.
  const adbKey = keys.get('adb');
  let adbCheck = null;
  if (adbKey) {
    try {
      const st = { adb: 0 };
      const actual = await cached(`adbflight:${flight}:${date}`, (soft ? 20 : 10) * 60e3, noStats(),
        () => adb.flightOnDate(flight, date, adbKey, st));
      adbCheck = { found: actual.length > 0 };
      for (const e of entries) {
        const m = actual.find(x => x.dep === e.dep && (!x.arr || x.arr === e.arr)) || null;
        e.airlineSchedule = m;
        if (m) {
          if (!e.aircraft.reg && m.reg) e.aircraft.reg = m.reg;
          if (!e.livePlane) e.livePlane = planes.plane(e.airline, 'AeroDataBox', m.aircraft);
          e.gates.depGate = e.gates.depGate || m.depGate;
          e.gates.depTerminal = e.gates.depTerminal || m.depTerminal;
          e.gates.arrGate = e.gates.arrGate || m.arrGate;
          e.gates.baggage = e.gates.baggage || m.baggage;
          if (e.wheels.actOff == null && Number.isFinite(m.depRunwayUtc)) e.wheels.actOff = m.depRunwayUtc;
          if (e.wheels.actOn == null && Number.isFinite(m.arrRunwayUtc)) e.wheels.actOn = m.arrRunwayUtc;
        }
      }
      // Where's my plane: the aircraft's previous flight into our departure airport.
      for (const e of entries) {
        const reg = e.aircraft.reg;
        if (!reg || !e.depAbs) continue;
        try {
          const legs = await cached(`adbreg:${reg}:${date}`, (soft ? 20 : 10) * 60e3, noStats(),
            () => adb.flightsByReg(reg, date, adbKey, { adb: 0 }));
          const inbound = legs
            .filter(x => x.arr === e.dep && Number.isFinite(x.arrUtc) && x.arrUtc <= e.depAbs)
            .sort((a, b) => b.arrUtc - a.arrUtc)[0];
          if (!inbound) continue;
          const arrive = Number.isFinite(inbound.arrRevisedUtc) ? inbound.arrRevisedUtc : inbound.arrUtc;
          const turn = (wideBody(e.aircraft.type) ? 75 : 40) * 60000;
          const late = Math.round((arrive + turn - e.depAbs) / 60000);
          e.inbound = {
            flight: inbound.number, from: inbound.dep, status: inbound.status, arrive,
            schedArr: inbound.schedArr, expectedArr: inbound.revisedArr || inbound.schedArr,
            lateBy: Number.isFinite(inbound.arrRevisedUtc) ? Math.round((inbound.arrRevisedUtc - inbound.arrUtc) / 60000) : 0,
            likelyDelay: late > 5 ? late : 0,
          };
        } catch {}
      }
      // Flights AeroDataBox knows about that AirLabs didn't list.
      adbCheck.extra = actual.filter(x => !entries.some(e => e.dep === x.dep));
    } catch (e) {
      adbCheck = { error: e.message };
    }
  }

  // In the air with no position from the flight data: ask OpenSky (free) where the plane is.
  await Promise.all(entries.map(async e => {
    if (e.position || ['landed', 'cancelled'].includes(e.status) || !e.depAbs || !e.arrAbs) return;
    if (Date.now() < e.depAbs || Date.now() > e.arrAbs + 3600e3) return;
    const a = places.info(e.dep), b = places.info(e.arr);
    if (!a || !b) return;
    const pos = await safe(cached(`osky:${flight}:${e.dep}`, 2 * 60e3, noStats(), () => openSky.position({
      flight, icaoFlight: e.flightIcao, from: { lat: a.lat, lon: a.lon }, to: { lat: b.lat, lon: b.lon }, depAbs: e.depAbs, arrAbs: e.arrAbs,
    })));
    if (pos && !pos.onGround) e.position = pos;
  }));

  // Landing time from where the plane is now. Most flight data just carries the departure delay over to the
  // arrival (left 37 min late → lands 37 min late), but long flights often make time up with tailwinds; the
  // plane's own screen counts down from its position and speed. So work it out the same way: while cruising,
  // miles left ÷ ground speed, plus about 20 minutes to descend, land and taxi to the gate; once it's coming
  // down (under 150 nm or below 15,000 ft), the remaining track with a little allowance for the approach
  // pattern, at least a minute per 1,500 ft still to lose, plus about 8 minutes to land and taxi.
  // FlightAware's estimate already does this, so it's kept.
  // Each answer is remembered (etapos:, 14 h), so when the plane later flies out of receiver range over an
  // ocean, the last position-based landing time is used instead of the timetable plus the departure delay.
  const nmTo = (p, b) => {
    const toRad = d => (d * Math.PI) / 180;
    const dLat = toRad(b.lat - p.lat), dLon = toRad(b.lon - p.lng);
    const h = Math.sin(dLat / 2) ** 2 + Math.cos(toRad(p.lat)) * Math.cos(toRad(b.lat)) * Math.sin(dLon / 2) ** 2;
    return 3440.065 * 2 * Math.asin(Math.sqrt(h));
  };
  const setEta = (e, eta, from) => {
    const b = places.info(e.arr);
    const local = b && flightAware.local(new Date(eta).toISOString(), b.tz);
    if (!local) return false;
    e.arrAbs = eta;
    e.times.estArr = { date: local.slice(0, 10), time: local.slice(11, 16) };
    e.times.arrDelay = Math.max(0, Math.round((eta - e.schedArrAbs) / 60000));
    if (e.position) e.position.etaMin = Math.round((eta - Date.now()) / 60000);
    e.etaFrom = from;
    return true;
  };
  const etaKey = e => `etapos:${flight}:${e.dep}:${e.schedDepAbs || date}`;
  for (const e of entries) {
    const p = e.position;
    if (!p || p.onGround || e.liveSource === 'FlightAware' || e.status === 'landed' || e.status === 'cancelled' || !e.schedArrAbs) continue;
    if (!(p.speedKt > 80) || p.lat == null || p.lng == null) continue;
    const b = places.info(e.arr);
    if (!b) continue;
    const nm = nmTo(p, b);
    let eta;
    if (nm >= 150 && p.speedKt > 250 && p.altFt > 15000) {
      eta = Date.now() + (nm / p.speedKt) * 3600e3 + 20 * 60e3;
    } else if (nm < 250) {
      const flyMin = Math.max((nm * 1.25 / Math.max(160, Math.min(p.speedKt, 320))) * 60, (p.altFt || 0) / 1500);
      eta = Date.now() + (flyMin + 8) * 60e3;
    } else continue; // climbing or slowed far from the airport: too early to say
    // Only trust it when it's in a sensible range of what was planned.
    if (eta < e.schedArrAbs - 120 * 60e3 || eta > e.schedArrAbs + 4 * 3600e3) continue;
    if (!setEta(e, eta, 'position')) continue;
    const memo = { eta, at: Date.now() };
    etaMemo.set(etaKey(e), memo);
    store.set(etaKey(e), memo, 14 * 3600).catch(() => {});
  }
  // No position now, but one was seen earlier on this flight: keep that landing time (out over an ocean the
  // plane usually holds its speed, so it's still a far better guess than the timetable).
  await Promise.all(entries.map(async e => {
    if (e.etaFrom || e.liveSource === 'FlightAware' || !e.schedArrAbs) return;
    if (!['active', 'en-route', 'started'].includes(String(e.status || '').toLowerCase())) return;
    const k = etaKey(e);
    const m = etaMemo.get(k) || await store.get(k).catch(() => undefined);
    if (!m || !(m.eta > Date.now() - 10 * 60e3) || Date.now() - m.at > 12 * 3600e3) return;
    setEta(e, Math.max(m.eta, Date.now() + 5 * 60e3), 'position');
  }));
  // No position (over an ocean nobody's receivers reach): use the airline schedule service's own predicted or
  // revised landing time when it has one, rather than the departure delay carried over.
  for (const e of entries) {
    if (e.etaFrom || e.liveSource === 'FlightAware' || !e.schedArrAbs) continue;
    if (!['active', 'en-route', 'started'].includes(String(e.status || '').toLowerCase())) continue;
    const m = e.airlineSchedule;
    const t = Number.isFinite(m?.arrPredictedUtc) ? m.arrPredictedUtc : m?.arrRevisedUtc;
    if (!Number.isFinite(t) || t < Date.now() || t < e.schedArrAbs - 90 * 60e3 || t > e.schedArrAbs + 6 * 3600e3) continue;
    if (Math.abs(t - e.arrAbs) < 5 * 60e3) continue;
    const local = flightAware.local(new Date(t).toISOString(), places.info(e.arr)?.tz);
    if (!local) continue;
    e.arrAbs = t;
    e.times.estArr = { date: local.slice(0, 10), time: local.slice(11, 16) };
    e.times.arrDelay = Math.max(0, Math.round((t - e.schedArrAbs) / 60000));
    e.etaFrom = 'schedule';
  }
  // Over an ocean with no position, some services push the landing time later than the departure delay alone
  // explains (DL88 left 17 min late and was shown landing 58 min late, while it actually landed early). Without
  // better information, a flight that's in the air lands no later than its real take-off time plus the planned
  // flying time, so cap the estimate there.
  for (const e of entries) {
    if (e.etaFrom === 'position' || e.liveSource === 'FlightAware' || !e.actDepAbs || !e.schedDepAbs || !e.schedArrAbs) continue;
    if (!['active', 'en-route', 'started'].includes(String(e.status || '').toLowerCase())) continue;
    const cap = e.actDepAbs + (e.schedArrAbs - e.schedDepAbs);
    if (!(e.arrAbs > cap + 10 * 60e3) || cap < Date.now()) continue;
    const local = flightAware.local(new Date(cap).toISOString(), places.info(e.arr)?.tz);
    if (!local) continue;
    e.arrAbs = cap;
    e.times.estArr = { date: local.slice(0, 10), time: local.slice(11, 16) };
    e.times.arrDelay = Math.max(0, Math.round((cap - e.schedArrAbs) / 60000));
    e.etaFrom = 'departure';
  }

  for (const e of entries) { e.airTime = airTimeFor(e); delete e.wheels; }

  // The FAA's list of delays (one free copy for everybody), only when one of these flights leaves soon.
  const delays = entries.some(e => e.depAbs && why.soonInUS(e.dep, e.arr, e.depAbs)) ? faa.read().catch(() => ({})) : {};

  // Weather: one METAR request for every airport, then forecasts per airport.
  const icaos = entries.flatMap(e => [e.depIcao, e.arrIcao]);
  const obs = await safe(cached(`metar:${[...new Set(icaos)].sort().join(',')}`, 10 * 60e3, noStats(),
    () => weather.metars(icaos))) || {};
  await Promise.all(entries.map(async e => {
    const d = obs[e.depIcao] || null;
    const a = obs[e.arrIcao] || null;
    const fc = (o, abs) => (o ? safe(cached(`fc:${o.station}:${Math.round(abs / 3600e3)}`, 30 * 60e3, noStats(),
      () => weather.forecastAt(o.lat, o.lon, abs))) : null);
    const [df, af] = await Promise.all([fc(d, e.depAbs), fc(a, e.arrAbs)]);
    e.weather = { dep: { now: d, forecast: df }, arr: { now: a, forecast: af } };
    e.airportNames = { dep: d?.name || null, arr: a?.name || null };
  }));

  // Why it's late (or probably will be), and whether the airline changed the plane for a bigger or smaller one.
  const faaMap = await delays;
  for (const e of entries) {
    const st = String(e.status || '').toLowerCase();
    if (!['active', 'en-route', 'started', 'landed'].includes(st)) {
      e.why = why.explain({
        dep: e.dep, arr: e.arr, schedDepAbs: e.schedDepAbs, depAbs: e.depAbs, delay: Number(e.times.depDelay) || 0, cancelled: st === 'cancelled',
        inbound: e.inbound || null, wide: wideBody(e.aircraft.type), map: faaMap, weather: e.weather,
      });
    }
    e.swap = e.livePlane ? await planes.note(flight, date, e.dep, e.livePlane).catch(() => null) : null;
    delete e.livePlane;
  }

  res.json({
    flight,
    date,
    runDays: DAYS.filter(d => runDays.includes(d)),
    legs: entries,
    adbCheck,
    liveNote: live && !liveOnDate ? `Live status is available for the ${live.dep_time?.slice(0, 10)} departure.`
      : stats.savedLive ? `New lookups are paused, so this shows the last status Waypoint checked, ${Math.max(1, Math.round((Date.now() - stats.savedLive) / 60000))} min ago.` : null,
    stats: { calls: stats.calls, cached: stats.cached },
  });
}));

app.get('/api/admin/check-key', wrap(async (req, res) => {
  const apiKey = apiKeyFrom(req);
  const rows = await airlabs('airlines', { iata_code: 'DL' }, apiKey, { calls: 0 });
  res.json({ ok: true, sample: rows[0]?.name || null });
}));

app.delete('/api/admin/cache', wrap(async (req, res) => {
  const n = cache.size;
  cache.clear();
  const shared = await store.clear().catch(() => 0);
  res.json({ cleared: n + shared });
}));

// Flight-data limits: everyone sees whether lookups are paused and their lookups today;
// the admin also sees each service's use and sets the limits.
app.get('/api/quota', wrap(async (req, res) => {
  res.json(await quota.status(req.auth?.user?.id, Boolean(req.auth?.admin)));
}));
app.post('/api/admin/quota/reset', wrap(async (req, res) => {
  try { await quota.reset(String(req.body?.service || '')); } catch (e) { throw new HttpError(e.message, e.status || 400); }
  res.json(await quota.status(req.auth.user.id, true));
}));
app.put('/api/admin/quota', wrap(async (req, res) => {
  const b = req.body || {};
  try { await quota.setSettings({ airlabs: b.airlabs, adb: b.adb, fa: b.fa, serpapi: b.serpapi, daily: b.daily }); } catch (e) { throw new HttpError(e.message); }
  res.json(await quota.status(req.auth.user.id, true));
}));

// This month's request counts for the server's keys (admin screen).
app.get('/api/admin/usage', wrap(async (req, res) => {
  const al = keys.get('airlabs');
  const ad = keys.get('adb');
  res.json({
    month: store.month(),
    airlabs: await store.usage('airlabs', al),
    adb: await store.usage('adb', ad),
    sharedCache: store.enabled,
  });
}));

// Calendar reminder (.ics). iPhone offers to add it to Calendar.
// Calendar text: \ ; , escaped, any line break (also a lone \r) written as \n, other control characters dropped.
const icsText = s => String(s || '').replace(/[\\;,]/g, m => '\\' + m).replace(/\r\n|\r|\n/g, '\\n').replace(/[\x00-\x08\x0b-\x1f\x7f]/g, '');
const icsTime = ms => new Date(ms).toISOString().replace(/[-:]/g, '').replace(/\.\d{3}/, '');
// The calendar standard keeps lines to 75 bytes: longer ones go on after a line break and a space, never mid-character.
function icsFold(line) {
  const out = [];
  let cur = '', bytes = 0;
  for (const ch of line) {
    const b = Buffer.byteLength(ch);
    if (bytes + b > (out.length ? 74 : 75)) { out.push(cur); cur = ''; bytes = 0; }
    cur += ch; bytes += b;
  }
  out.push(cur);
  return out.join('\r\n ');
}
app.get('/api/ics', (req, res) => {
  const start = Date.parse(String(req.query.start || ''));
  // Within ten years either way (a date at the end of JavaScript's range broke the file and the page).
  if (!Number.isFinite(start) || Math.abs(start - Date.now()) > 3650 * 864e5) return res.status(400).send('Missing start time');
  const minutes = num(req.query.minutes, 15, 5, 600);
  const title = String(req.query.title || 'Waypoint reminder').slice(0, 200);
  const notes = String(req.query.notes || '').slice(0, 2000);
  const body = [
    'BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//Waypoint//EN', 'BEGIN:VEVENT',
    `UID:${start}-${Math.random().toString(36).slice(2)}@waypoint`,
    `DTSTAMP:${icsTime(Date.now())}`,
    `DTSTART:${icsTime(start)}`,
    `DTEND:${icsTime(start + minutes * 60000)}`,
    `SUMMARY:${icsText(title)}`,
    `DESCRIPTION:${icsText(notes)}`,
    'BEGIN:VALARM', 'ACTION:DISPLAY', `DESCRIPTION:${icsText(title)}`, 'TRIGGER:PT0M', 'END:VALARM',
    'END:VEVENT', 'END:VCALENDAR',
  ].map(icsFold).join('\r\n') + '\r\n';
  res.setHeader('Content-Type', 'text/calendar; charset=utf-8');
  res.setHeader('Content-Disposition', 'inline; filename="waypoint-reminder.ics"');
  res.send(body);
});

// Claude connector (MCP). Enabled when MCP_SECRET is set.
const mcpOn = require('./lib/mcp').mount(app, { port: PORT, internalToken: INTERNAL_TOKEN });

// A body that isn't JSON, or is too big, stops before any route: answer in JSON like every other error, without
// Express's HTML page and a stack trace in the log for each one.
app.use((err, req, res, next) => {
  if (res.headersSent) return next(err);
  if (err?.type === 'entity.parse.failed') return res.status(400).json({ error: "That request couldn't be read. Try again." });
  if (err?.type === 'entity.too.large') return res.status(413).json({ error: "That's too much to send at once." });
  if (err?.store) return res.status(503).json({ error: err.message });
  return next(err);
});

app.listen(PORT, '0.0.0.0', () => {
  if (mcpOn) console.log('Claude connector ready at /mcp/<MCP_SECRET>');
  console.log(`Waypoint is running on http://localhost:${PORT}`);
});

// Render stops the old server on each deploy: write this minute's feature counts first.
process.once('SIGTERM', () => {
  beta.flush().catch(() => {}).finally(() => process.exit(0));
  setTimeout(() => process.exit(0), 4000).unref();
});
