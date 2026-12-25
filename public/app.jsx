const { useState, useMemo, useEffect } = React;
const APP_VERSION = '2026-10-03.228';
const MarksContext = React.createContext({});

/* ---------- settings storage ---------- */
const STORE_KEY = 'waypoint.settings.v1';
const DEFAULTS = {
  minConnect: 45,
  maxLayover: 12,
  maxHours: 48,
  breadth: 12,
  homeAirport: 'ATL',
  homeAirline: 'DL',
  connect: 'any',
  hideDeparted: true,
  maxAgeDays: 60,
  verifyRoutes: true,
  loadsUrl: '',
  saver: false,
  nights: 2,
  theme: 'system',
  v: 2,
};
function loadSettings() {
  try {
    const saved = JSON.parse(localStorage.getItem(STORE_KEY) || '{}');
    // v2: "Any airlines" became the default for connections.
    if ((saved.v || 1) < 2) { saved.connect = 'any'; saved.v = 2; }
    // API keys now live on the server (admin only); forget any saved on this phone.
    if (saved.apiKey || saved.adbKey || saved.tpToken) {
      delete saved.apiKey; delete saved.adbKey; delete saved.tpToken;
      try { localStorage.setItem(STORE_KEY, JSON.stringify(saved)); } catch {}
    }
    return { ...DEFAULTS, ...saved };
  } catch {
    return { ...DEFAULTS };
  }
}
function saveSettings(s) {
  try { localStorage.setItem(STORE_KEY, JSON.stringify(s)); } catch {}
}

/* ---------- remembered screen state ----------
 * Each tab keeps its form and results in localStorage, so switching to
 * Delta's tool and back (even if iOS reloads the page) lands you where you were.
 */
const STATE_KEY = 'waypoint.screen.';
// Home is the first screen; Routes and Shared loads start clean (home airport, today, nonstop, no results) each time the app
// opens and on sign-in or sign-out, except when the phone reloads it just after you
// opened your employee travel site to check loads.
const ROUTE_KEYS = ['r.mode', 'r.from', 'r.to', 'r.depart', 'r.after', 'r.arriveBy', 'r.round', 'r.ret', 'r.stops', 'r.airline',
  // The app opens on Home.
  'tab',
  'r.state', 'r.dir', 'r.nearby', 'r.destFilter', 'lb.filter', 'aw.from', 'aw.date', 'aw.airline',
  // Flights tab: flight lookup, departures and arrivals all start fresh on today.
  'f.airline', 'f.number', 'f.date', 'f.state',
  ...['d.', 'a.'].flatMap(p => ['airport', 'airline', 'date', 'filter', 'after', 'before', 'state'].map(k => p + k))];
function resetRouteSearch() {
  try { ROUTE_KEYS.forEach(k => localStorage.removeItem(STATE_KEY + k)); } catch {}
}
try {
  const last = JSON.parse(localStorage.getItem(STATE_KEY + 'lastLoads') || 'null');
  if (!last || !last.at || Date.now() - last.at > 20 * 60e3) resetRouteSearch();
} catch { resetRouteSearch(); }
/* ---------- sync: the lists people keep follow their account ----------
 * Trips on Home, My flights, My map and saved itineraries are saved on the phone (as before) and
 * to the account (server lib/sync.js, one entry per list), so another phone or a computer gets
 * them after signing in. A list changed here is sent ~1.5 s later; other devices pick up changes
 * when the app opens, comes back to the front, or every 3 minutes. If both sides changed, the
 * lists are merged item by item against the last copy both had (wp.sync base: a short mark per item): something
 * added, changed or deleted on one side stays that way; changed on both, this device wins. A save says which copy it
 * started from, and the server answers 409 with the newer one when another device saved in between. Phone alerts stay per device (plans[].watch is
 * never sent). If a different account signs in on this phone, the previous person's lists are
 * cleared here first. wp.sync = { owner, ver, sent, seen, base }.
 */
const SYNC_LISTS = ['plans', 'flown', 'visited', 'itineraries'];
const SYNC_META = 'wp.sync';
const syncIdOf = {
  plans: p => p.key, flown: f => `${f.flight}|${f.date}|${f.dep}`, visited: v => v.code, itineraries: t => t.id,
};
const syncState = { user: null, applying: new Set(), mounted: {}, timers: {}, busy: false };
// A synced list as the screens expect it, whatever another device or an older version saved: items that are objects
// with an id; trips with at least one option, each with flights that have a flight number, airports and a date as text.
// (One option without a list of flights blanked the whole page.) Both the website and the app always write those.
function syncClean(k, v) {
  if (!Array.isArray(v)) return [];
  const obj = x => x && typeof x === 'object' && !Array.isArray(x);
  const text = (x, fields) => fields.every(f => typeof x[f] === 'string' && x[f]);
  const need = { plans: ['key'], flown: ['flight', 'date', 'dep', 'arr'], visited: ['code'], itineraries: ['id'] }[k] || [];
  const items = v.filter(x => obj(x) && text(x, need));
  if (k !== 'plans') return items;
  const seg = s => obj(s) && text(s, ['flight', 'dep', 'arr', 'date']);
  // A trip's own lists (stays, companions, checklist items) keep only entries, like the app's SyncEdit.tidy: one null
  // in them stopped the Hotel & car sheet.
  const entries = a => (a == null ? a : !Array.isArray(a) ? [] : a.every(obj) ? a : a.filter(obj));
  return items.map(p => {
    const options = (Array.isArray(p.options) ? p.options : [])
      .filter(o => obj(o) && Array.isArray(o.segments))
      .map(o => (o.segments.every(seg) ? o : { ...o, segments: o.segments.filter(seg) }))
      .filter(o => o.segments.length);
    let q = Array.isArray(p.options) && options.length === p.options.length && options.every((o, i) => o === p.options[i]) ? p : { ...p, options };
    for (const k of ['stays', 'companions']) { const v = entries(q[k]); if (v !== q[k]) q = { ...q, [k]: v }; }
    if (obj(q.checklist)) { const v = entries(q.checklist.custom); if (v !== q.checklist.custom) q = { ...q, checklist: { ...q.checklist, custom: v } }; }
    return q;
  }).filter(p => p.options.length);
}
const syncMeta = () => { try { return JSON.parse(localStorage.getItem(SYNC_META)) || {}; } catch { return {}; } };
const syncSave = m => { try { localStorage.setItem(SYNC_META, JSON.stringify(m)); } catch {} };
const syncRead = k => { try { return syncClean(k, JSON.parse(localStorage.getItem(STATE_KEY + k))); } catch { return []; } };
function syncApply(k, v) {
  try { localStorage.setItem(STATE_KEY + k, JSON.stringify(v)); } catch {}
  if (syncState.mounted[k]) syncState.applying.add(k);
  window.dispatchEvent(new CustomEvent('wp-sync-apply', { detail: { key: k, v } }));
}
// Phone alerts belong to this device: keep ours, never take another device's.
const keepWatch = (incoming, local) => incoming.map(p => ({ ...p, watch: local.find(l => l.key === p.key)?.watch || null }));
const syncOut = (k, v) => (k === 'plans' ? v.map(({ watch, ...p }) => p) : v);
// A short mark of one item, to tell whether it changed since the last sync.
function syncMark(x) {
  const s = JSON.stringify(x);
  let h = 5381;
  for (let i = 0; i < s.length; i++) h = ((h * 33) ^ s.charCodeAt(i)) >>> 0;
  return s.length.toString(36) + h.toString(36);
}
const syncBase = (k, v) => Object.fromEntries(syncOut(k, v).map(x => [syncIdOf[k](x), syncMark(x)]));
// base: the marks of the last copy this device and the account shared (missing for a phone's first sync).
function syncMerge(k, server, local, base) {
  const id = syncIdOf[k];
  if (base) {
    const now = syncBase(k, local);
    const had = i => Object.prototype.hasOwnProperty.call(base, i);
    // Deleted here since then: gone. Not touched here: take the account's copy (or its deletion).
    server = server.filter(x => id(x) in now || !had(id(x)));
    local = local.filter(x => now[id(x)] !== base[id(x)]);
  }
  const mine = new Map(local.map(x => [id(x), x]));
  // A trip's hotel / car / paid-flight list (plans[].stays): keep the server's when this device's copy of the
  // trip doesn't have one (older copies made before the list existed).
  const out = server.map(x => {
    const l = mine.get(id(x));
    if (!l) return x;
    return k === 'plans' && x.stays && !l.stays ? { ...l, stays: x.stays } : l;
  });
  for (const x of local) if (!server.some(y => id(y) === id(x))) out.push(x);
  return out;
}
// Another device's newer list, combined with what's on this one.
function syncTake(k, srv, combine) {
  srv = { ...srv, v: syncClean(k, srv.v) };
  const n = syncMeta();
  const local = syncRead(k);
  const v = combine ? syncMerge(k, srv.v, local, (n.base || {})[k]) : srv.v;
  n.seen = { ...(n.seen || {}), [k]: srv.at };
  n.base = { ...(n.base || {}), [k]: syncBase(k, srv.v) };
  syncApply(k, k === 'plans' ? keepWatch(v, local) : v);
  syncSave(n);
}
// One at a time: a second save or a look at the account while one is still on its way would compare with a list that's
// about to change (something added and deleted again within those seconds came back).
const syncQueue = fn => { syncState.last = (syncState.last || Promise.resolve()).then(fn, fn); return syncState.last; };
// Never wait on a request that hangs (a sleeping server takes up to a minute to wake).
const syncTimeout = () => (window.AbortSignal && AbortSignal.timeout ? { signal: AbortSignal.timeout(90e3) } : {});
const syncPush = k => syncQueue(() => syncSend(k));
async function syncSend(k, tries = 0) {
  if (!syncState.user) return;
  const m = syncMeta();
  const ver = (m.ver || {})[k] || 0;
  const user = syncState.user;
  const v = syncOut(k, syncRead(k));
  try {
    const r = await fetch(`/api/sync/${k}`, { ...syncTimeout(), method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ v, base: (m.seen || {})[k] || 0 }) });
    if (syncState.user !== user) return;
    if (r.status === 409 && tries < 3) {
      syncTake(k, await r.json(), true);
      await syncSend(k, tries + 1);
      return;
    }
    if (!r.ok) return;
    const { at } = await r.json();
    const n = syncMeta();
    n.sent = { ...(n.sent || {}), [k]: Math.max(ver, (n.sent || {})[k] || 0) };
    n.seen = { ...(n.seen || {}), [k]: at };
    n.base = { ...(n.base || {}), [k]: syncBase(k, v) };
    syncSave(n);
  } catch {}
}
function syncDirty(k) {
  if (syncState.applying.has(k)) { syncState.applying.delete(k); return; }
  const m = syncMeta();
  m.ver = { ...(m.ver || {}), [k]: ((m.ver || {})[k] || 0) + 1 };
  syncSave(m);
  clearTimeout(syncState.timers[k]);
  syncState.timers[k] = setTimeout(() => syncPush(k), 1500);
}
async function syncPull(first = false) {
  if (!syncState.user || syncState.busy || document.hidden) return;
  syncState.busy = true;
  await syncQueue(() => syncFetch(first));
  syncState.busy = false;
}
async function syncFetch(first) {
  const user = syncState.user;
  if (!user) return;
  try {
    const m = syncMeta();
    const have = SYNC_LISTS.map(k => `${k}:${(m.seen || {})[k] || 0}`).join(',');
    const r = await fetch(`/api/sync?have=${encodeURIComponent(have)}`, syncTimeout());
    if (!r.ok) return;
    const { lists } = await r.json();
    if (syncState.user !== user) return;
    for (const k of SYNC_LISTS) {
      const n = syncMeta();
      const local = syncRead(k);
      const changed = ((n.ver || {})[k] || 0) > ((n.sent || {})[k] || 0);
      const neverSynced = !(n.seen || {})[k];
      const srv = lists[k];
      if (srv) {
        const combine = changed || (neverSynced && local.length > 0);
        syncTake(k, srv, combine);
        if (combine) syncPush(k);
      } else if (changed || (first && neverSynced && local.length)) {
        syncPush(k);
      }
    }
  } catch {}
}
// Someone else's marks, one-flight alerts and "looked up" lists, before the app reads them (kept on the device only).
function forgetOtherOwner(accountId) {
  const { owner } = syncMeta();
  if (!owner || owner === accountId) return;
  try {
    for (const k of ['marks', 'flightAlerts']) localStorage.removeItem(STATE_KEY + k);
    for (const k of ['wp.recentFlights', 'wp.recentRoutes', 'wp.homeStatus']) localStorage.removeItem(k);
    // Home airport and usual airline belong to the account: the previous person's were saved onto a new account
    // that had none yet. This account's own come from /api/prefs.
    const s = JSON.parse(localStorage.getItem(STORE_KEY) || '{}');
    if ('homeAirport' in s || 'homeAirline' in s) {
      delete s.homeAirport; delete s.homeAirline;
      localStorage.setItem(STORE_KEY, JSON.stringify(s));
    }
  } catch {}
  forgetSeen();
}
function syncStart(accountId) {
  const m = syncMeta();
  if (m.owner && m.owner !== accountId) {
    for (const k of SYNC_LISTS) syncApply(k, []);
    syncSave({ owner: accountId });
  } else if (!m.owner) syncSave({ ...m, owner: accountId });
  syncState.user = accountId;
  syncPull(true);
}
// Changes a synced list from a screen that doesn't show it (importing a travel history in My flights puts places on My
// map): saved like a change made on that screen, so it reaches the account, and any screen showing the list follows.
function editSynced(k, fn) {
  const next = fn(syncRead(k));
  try { localStorage.setItem(STATE_KEY + k, JSON.stringify(next)); } catch {}
  window.dispatchEvent(new CustomEvent('wp-sync-apply', { detail: { key: k, v: next } }));
  syncDirty(k);
  return next;
}

function usePersisted(key, initial) {
  const [value, setValue] = useState(() => {
    try {
      const raw = localStorage.getItem(STATE_KEY + key);
      if (raw == null) return typeof initial === 'function' ? initial() : initial;
      const v = JSON.parse(raw);
      if (SYNC_LISTS.includes(key)) return syncClean(key, v);
      // Never come back to a spinner; a search in flight is lost on reload.
      return v && v.status === 'loading' ? { status: 'idle' } : v;
    } catch {
      return typeof initial === 'function' ? initial() : initial;
    }
  });
  const firstSave = React.useRef(true);
  useEffect(() => {
    try { localStorage.setItem(STATE_KEY + key, JSON.stringify(value)); } catch {}
    if (firstSave.current) { firstSave.current = false; return; }
    if (SYNC_LISTS.includes(key)) syncDirty(key);
  }, [key, value]);
  // Synced lists: take updates that arrive from other devices.
  useEffect(() => {
    if (!SYNC_LISTS.includes(key)) return undefined;
    syncState.mounted[key] = (syncState.mounted[key] || 0) + 1;
    const on = e => { if (e.detail.key === key) setValue(e.detail.v); };
    window.addEventListener('wp-sync-apply', on);
    return () => { syncState.mounted[key]--; window.removeEventListener('wp-sync-apply', on); };
  }, [key]);
  return [value, setValue];
}

/* ---------- Undo (Dec 2026) ----------
 * Taking something out of a list still asks first. After that "Removed DL1234. Undo" stays for a few seconds (Toast), and
 * Undo puts back exactly that, at its old place, into the list as it is by then: whatever changed in between stays.
 * was = the list before, left = what stayed, now = the list at the moment of the tap. The iPhone app: Undo.swift. */
function putBack(now, was, left, id) {
  const out = now.slice();
  const count = (list, k) => list.filter(y => id(y) === k).length;
  was.forEach((x, i) => {
    const k = id(x), stayed = count(left, k);
    // Still there (maybe changed: a trip that lost one plan), or already put back.
    if (left.includes(x) || stayed >= count(was, k) || count(out, k) > stayed) return;
    out.splice(Math.min(i, out.length), 0, x);
  });
  return out;
}
const optSig = o => o.segments.map(s => `${s.flight}|${s.date}`).join('>');
// Trips: whole ones (their phone alerts are set up again), and plans taken out of a trip that stayed.
function putBackTrips(now, was, left) {
  const gone = was.filter(p => !left.some(q => q.key === p.key));
  const back = putBack(now, was.map(p => (gone.includes(p) ? { ...p, watch: null } : p)), left, p => p.key);
  return back.map(p => {
    const a = was.find(q => q.key === p.key), b = left.find(q => q.key === p.key);
    return a && b && a.options !== b.options ? { ...p, options: putBack(p.options, a.options, b.options, optSig) } : p;
  });
}

// Runs an effect when a value changes, but not on first render.
function useOnChange(fn, deps) {
  const first = React.useRef(true);
  useEffect(() => {
    if (first.current) { first.current = false; return; }
    fn();
  }, deps);
}

/* ---------- Delta loads shortcut ---------- */
const legKey = (flight, date) => `leg-${flight}-${date}`;
function LoadsButton({ flight, date, onLoads, compact }) {
  return (
    <button type="button" className={compact ? 'loads-btn compact' : 'loads-btn'}
      onClick={ev => { ev.stopPropagation(); onLoads(); }}
      aria-label={`Check loads for ${flight}`}>
      Loads
    </button>
  );
}

/* ---------- helpers ---------- */
const pad = n => String(n).padStart(2, '0');
function todayISO(plusDays = 0) {
  const d = new Date();
  d.setDate(d.getDate() + plusDays);
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
}
// Lengths of time are written one way everywhere (Dec 2026): "24 min", "2h", "2h 1m" (the app's Clock.span and the
// server's span() do the same), clock times by tm() ("7:40 PM") and days by dayLabel().
function fmtDur(min) {
  const t = Math.max(0, Math.round(min) || 0);
  const h = Math.floor(t / 60);
  const m = t % 60;
  return h ? (m ? `${h}h ${m}m` : `${h}h`) : `${m} min`;
}
function fmtDay(iso) {
  return new Date(iso + 'T12:00:00Z').toLocaleDateString('en-US', {
    weekday: 'short', month: 'short', day: 'numeric', timeZone: 'UTC',
  });
}
// A day the way people say it: "Today", "Tomorrow", else "Wed, Dec 23". onDay() is the same inside a sentence:
// "today", "tomorrow", "on Wed, Dec 23". Saved or copied text (trip names, the PDF, what goes to another site) keeps
// fmtDay, since "today" is wrong a day later.
function dayLabel(iso) {
  return iso === todayISO() ? 'Today' : iso === todayISO(1) ? 'Tomorrow' : fmtDay(iso);
}
const onDay = iso => (iso === todayISO() ? 'today' : iso === todayISO(1) ? 'tomorrow' : `on ${fmtDay(iso)}`);
// A date box that says the day the way the rest of Waypoint does ("Today", "Wed, Dec 23") over the phone's own date
// picker: the box is there but see-through, so a tap opens iPhone's calendar. On a computer the box itself shows while
// it has the keyboard (styles.css .date-box), so a date can still be typed. must: never empty. time: a day and a time.
function DateBox({ value, onChange, must, time, empty = 'Pick a date', ...rest }) {
  const text = !value ? empty : time ? `${dayLabel(value.slice(0, 10))}, ${tm(value.slice(11, 16))}` : dayLabel(value);
  return (
    <span className={`date-box${value ? '' : ' empty'}`}>
      <span aria-hidden="true">{text}</span>
      <input type={time ? 'datetime-local' : 'date'} value={value || ''} onChange={e => { if (e.target.value || !must) onChange(e.target.value); }}
        onClick={e => { try { e.currentTarget.showPicker(); } catch {} }} {...rest} />
    </span>
  );
}
function dayDiff(a, b) {
  return Math.round((Date.parse(b + 'T00:00:00Z') - Date.parse(a + 'T00:00:00Z')) / 86400000);
}
const upper = v => v.toUpperCase().replace(/[^A-Z0-9]/g, '');
const stopsLabel = n => (n === 0 ? 'Nonstop' : `${n} stop${n > 1 ? 's' : ''}`);

async function api(path, params, apiKey, method = 'GET', extraHeaders = {}) {
  const qs = new URLSearchParams(
    Object.entries(params || {}).filter(([, v]) => v !== '' && v != null)
  ).toString();
  const res = await fetch(`${path}${qs ? '?' + qs : ''}`, {
    method,
    headers: { ...(apiKey ? { 'X-AirLabs-Key': apiKey } : {}), ...extraHeaders },
  });
  let data = {};
  try { data = await res.json(); } catch {}
  if (!res.ok) {
    if (res.status === 429 && /flight lookups|flight data/i.test(data.error || '')) quotaEvent(data.error);
    throw new Error(data.error || `Request failed (HTTP ${res.status}).`);
  }
  if (data && data.quotaNotice) quotaEvent(data.quotaNotice);
  return data;
}
// A flight-data limit stopped a live lookup: the app shows why (toast) and refreshes the banner.
function quotaEvent(msg) {
  try { window.dispatchEvent(new CustomEvent('wp-quota', { detail: msg })); } catch {}
}

/* ---------- feature counts (beta) ---------- */
// Which features get used, so the admin knows what to improve (Settings → Beta). Only the feature's name is
// sent (e.g. 'routes:search'), never what was searched; the server counts people with a hash, not a name.
// Names are queued and sent together 15 seconds after the first one, or as soon as the page goes to the
// background (sends from a page that is closing are often dropped, so they don't wait for that).
const usageQ = [];
let usageT = null;
let usageOn = false; // only inside the signed-in app (App sets it), never on the landing page or a family link
function flushUsage() {
  clearTimeout(usageT); usageT = null;
  if (!usageQ.length) return;
  const body = JSON.stringify({ events: usageQ.splice(0, usageQ.length), src: IN_APP ? 'app' : 'web' });
  // sendBeacon still goes out while the page is closing (a normal request is often dropped then). The plain
  // fetch is the fallback: a refused count must never count as being signed out.
  try { if (navigator.sendBeacon && navigator.sendBeacon('/api/usage', new Blob([body], { type: 'application/json' }))) return; } catch {}
  try { (window.__wpFetch || window.fetch)('/api/usage', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body, keepalive: true }).catch(() => {}); } catch {}
}
function track(name) {
  if (!usageOn || usageQ.length >= 60) return;
  usageQ.push(name);
  if (!usageT) usageT = setTimeout(flushUsage, 15e3);
}
document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'hidden') flushUsage(); });
window.addEventListener('pagehide', flushUsage);

/* ---------- airlines ---------- */
const AIRLINES = [
  { group: 'US airlines', list: [
    ['DL', 'Delta Air Lines'], ['AA', 'American Airlines'], ['UA', 'United Airlines'],
    ['WN', 'Southwest Airlines'], ['AS', 'Alaska Airlines'], ['B6', 'JetBlue'],
    ['NK', 'Spirit Airlines'], ['F9', 'Frontier Airlines'], ['G4', 'Allegiant Air'],
    ['MX', 'Breeze Airways'], ['SY', 'Sun Country Airlines'], ['HA', 'Hawaiian Airlines'],
  ] },
  { group: 'US regional (operating carriers)', list: [
    ['9E', 'Endeavor Air'], ['OO', 'SkyWest Airlines'], ['YX', 'Republic Airways'],
    ['MQ', 'Envoy Air'], ['OH', 'PSA Airlines'], ['PT', 'Piedmont Airlines'],
    ['YV', 'Mesa Airlines'], ['QX', 'Horizon Air'], ['ZW', 'Air Wisconsin'],
    ['C5', 'CommuteAir'], ['G7', 'GoJet Airlines'],
  ] },
  { group: 'Canada and Latin America', list: [
    ['AC', 'Air Canada'], ['WS', 'WestJet'], ['AM', 'Aeromexico'], ['Y4', 'Volaris'],
    ['VB', 'Viva Aerobus'], ['CM', 'Copa Airlines'], ['AV', 'Avianca'], ['LA', 'LATAM Airlines'],
  ] },
  { group: 'Europe', list: [
    ['EI', 'Aer Lingus'], ['AF', 'Air France'], ['OS', 'Austrian Airlines'],
    ['BA', 'British Airways'], ['SN', 'Brussels Airlines'], ['U2', 'easyJet'],
    ['AY', 'Finnair'], ['IB', 'Iberia'], ['FI', 'Icelandair'], ['AZ', 'ITA Airways'],
    ['KL', 'KLM'], ['LH', 'Lufthansa'], ['FR', 'Ryanair'], ['SK', 'SAS'],
    ['LX', 'Swiss'], ['TP', 'TAP Air Portugal'], ['TK', 'Turkish Airlines'],
    ['VS', 'Virgin Atlantic'],
  ] },
  { group: 'Middle East, Asia and Pacific', list: [
    ['NZ', 'Air New Zealand'], ['NH', 'ANA'], ['CX', 'Cathay Pacific'], ['EK', 'Emirates'],
    ['EY', 'Etihad Airways'], ['JL', 'Japan Airlines'], ['KE', 'Korean Air'],
    ['QF', 'Qantas'], ['QR', 'Qatar Airways'], ['SQ', 'Singapore Airlines'],
  ] },
];
const AIRLINE_NAMES = Object.fromEntries(AIRLINES.flatMap(g => g.list));
const airlineName = code => AIRLINE_NAMES[code] || code;

/* ---------- airport and airline type-ahead ----------
 * Lists load once (and stay on the phone a week), so typing is instant and free.
 * A field only accepts a real code: pick a suggestion, type the code, or type a
 * city or name that clearly matches; anything else is rejected.
 */
const PLACES_KEY = 'waypoint.places.v3';
const places = { airports: null, airportBy: new Map(), airlines: null, airlineBy: new Map(), p: null, subs: new Set() };
function setPlaces(d) {
  if (d.airports?.length) {
    places.airports = d.airports;
    places.airportBy = new Map(d.airports.map(a => [a[0], a]));
  }
  const curated = AIRLINES.flatMap(g => g.list);
  const extra = (d.airlines || []).filter(([c]) => !AIRLINE_NAMES[c]);
  places.airlines = [...curated.map(([c, n]) => [c, n, 1]), ...extra.map(([c, n]) => [c, n, 0])];
  places.airlineBy = new Map(places.airlines.map(a => [a[0], a]));
  places.subs.forEach(f => f(n => n + 1));
}
function loadPlaces() {
  if (places.p) return places.p;
  try {
    const hit = JSON.parse(localStorage.getItem(PLACES_KEY) || 'null');
    // Older saved lists had no map coordinates (lat/lon at row[5], row[6]); fetch a fresh one.
    if (hit && Date.now() - hit.t < 7 * 86400e3 && hit.airports?.length && hit.airports[0][5] != null) { setPlaces(hit); places.p = Promise.resolve(); return places.p; }
  } catch {}
  try { localStorage.removeItem('waypoint.places.v2'); } catch {}
  places.p = Promise.all([
    // ?v= skips any copy the phone's browser saved before coordinates were added.
    fetch('/api/airports/list?v=3', { cache: 'no-cache' }).then(r => (r.ok ? r.json() : {})).catch(() => ({})),
    fetch('/api/airlines/list').then(r => (r.ok ? r.json() : {})).catch(() => ({})),
  ]).then(([a, l]) => {
    const d = { t: Date.now(), airports: a.airports || [], airlines: l.airlines || [] };
    setPlaces(d);
    if (d.airports.length) { try { localStorage.setItem(PLACES_KEY, JSON.stringify(d)); } catch {} }
    else places.p = null; // try again next time
  });
  return places.p;
}
function usePlaces() {
  const [, force] = useState(0);
  useEffect(() => { places.subs.add(force); loadPlaces(); return () => places.subs.delete(force); }, []);
  return places;
}
const norm = v => String(v || '').toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '');
// Best matches: exact code, code prefix, city/name prefix, word prefix, then anywhere; busiest first.
function searchPlaces(kind, q, limit = 8) {
  const list = kind === 'airport' ? places.airports : places.airlines;
  if (!list || !q.trim()) return [];
  const Q = q.trim().toUpperCase();
  const t = norm(q.trim());
  const out = [];
  for (const row of list) {
    const code = row[0];
    const text = kind === 'airport' ? `${norm(row[1])} ${norm(row[2])}` : norm(row[1]);
    let score = code === Q ? 0 : code.startsWith(Q) ? 1
      : (kind === 'airport' ? norm(row[1]).startsWith(t) : text.startsWith(t)) ? 2
      : text.split(/[\s\-/(),.']+/).some(w => w.startsWith(t)) ? 3
      : text.includes(t) && t.length >= 3 ? 4 : -1;
    if (score < 0) continue;
    out.push([score, kind === 'airport' ? -row[4] : -row[2], row]);
  }
  out.sort((a, b) => a[0] - b[0] || a[1] - b[1]);
  return out.slice(0, limit).map(x => x[2]);
}
const placeLabel = (kind, code) => {
  const row = kind === 'airport' ? places.airportBy.get(code) : places.airlineBy.get(code);
  if (!row) return kind === 'airline' && AIRLINE_NAMES[code] ? airlineName(code) : '';
  return kind === 'airport' ? `${row[1]}${row[3] && row[3] !== 'US' ? `, ${row[3]}` : ''}` : row[1];
};
const isRealCode = (kind, code) => {
  if (kind === 'airport') return places.airports ? places.airportBy.has(code) : /^[A-Z]{3}$/.test(code);
  return places.airlineBy.size ? places.airlineBy.has(code) : /^[A-Z0-9]{2}$/.test(code);
};

function CodeField({ kind, label, value, onChange, placeholder, allowEmpty, big = true, emptyLabel }) {
  usePlaces();
  const inputRef = React.useRef(null);
  const [text, setText] = useState(null); // null = not editing
  const [box, setBox] = useState(null);
  const [error, setError] = useState('');
  const [active, setActive] = useState(0);
  const editing = text != null;
  const suggestions = editing ? searchPlaces(kind, text) : [];
  const codeLen = kind === 'airport' ? 3 : 2;
  // The list hangs right under the box and scrolls with the page (iPhone moves
  // fixed-position things around when the keyboard opens). It spans the screen
  // width minus 12px each side, whichever column the box is in.
  const place = () => {
    const input = inputRef.current;
    const field = input?.closest('.code-field');
    if (!field) return;
    const r = input.getBoundingClientRect();
    const f = field.getBoundingClientRect();
    const vv = window.visualViewport;
    const vw = document.documentElement.clientWidth;
    const bottom = vv ? vv.offsetTop + vv.height : window.innerHeight;
    const width = Math.min(vw - 24, 616);
    const left = Math.max(12, (vw - width) / 2) - f.left;
    setBox({ top: r.bottom - f.top + 6, left, width, maxHeight: Math.max(160, bottom - r.bottom - 16) });
  };
  // Bring the box near the top so the list has room above the iPhone keyboard.
  const lift = () => {
    const r = inputRef.current?.getBoundingClientRect();
    if (r && r.top > window.innerHeight * 0.3) window.scrollBy(0, r.top - 90);
  };
  useEffect(() => {
    if (!editing) return undefined;
    const on = () => place();
    window.addEventListener('scroll', on, true);
    window.addEventListener('resize', on);
    window.visualViewport?.addEventListener('resize', on);
    return () => {
      window.removeEventListener('scroll', on, true); window.removeEventListener('resize', on);
      window.visualViewport?.removeEventListener('resize', on);
    };
  }, [editing]);
  // On iPhone, tapping a suggestion can close the keyboard (blur) before the tap lands.
  // The pending "finish what was typed" step must not then undo the pick.
  const blurTimer = React.useRef(null);
  const textRef = React.useRef(null);
  textRef.current = text;
  const choose = code => {
    clearTimeout(blurTimer.current);
    textRef.current = null;
    onChange(code);
    setText(null);
    setError('');
    inputRef.current?.blur();
  };
  const finish = () => {
    const typed = textRef.current;
    if (typed == null) return;
    const raw = typed.trim();
    const Q = raw.toUpperCase();
    if (!raw) {
      if (allowEmpty) onChange('');
      setText(null);
      return;
    }
    if (Q.length === codeLen && isRealCode(kind, Q)) return choose(Q);
    const top = searchPlaces(kind, raw, 2);
    // Typed a full city or name that clearly points at one place: fill it in.
    if (top.length && raw.length >= 3 && (top.length === 1 || norm(kind === 'airport' ? top[0][1] : top[0][1]).startsWith(norm(raw)))) {
      return choose(top[0][0]);
    }
    // Say what's still selected, so "LHR" with a "not found" note isn't confusing.
    setError(value ? `"${raw.slice(0, 8)}" not found, so ${value} is still picked.`
      : `"${raw.slice(0, 8)}" not found. Pick from the list.`);
    setText(null);
  };
  // A new value (picked, swapped, reset) clears an old note.
  useEffect(() => { setError(''); }, [value]);
  const shown = editing ? text : value;
  const name = !editing && value ? placeLabel(kind, value) : '';
  return (
    <div className="field code-field">
      <label className="field">
        <span>{label}</span>
        <input ref={inputRef} className={big ? 'code-input' : ''} value={shown || ''} placeholder={placeholder || emptyLabel || ''}
          autoCapitalize="characters" autoCorrect="off" spellCheck="false" autoComplete="off" enterKeyHint="done"
          role="combobox" aria-expanded={suggestions.length > 0} aria-autocomplete="list"
          onFocus={e => { setText(value || ''); setError(''); setActive(0); lift(); place(); e.target.select(); setTimeout(place, 60); }}
          onChange={e => {
            const v = e.target.value;
            setText(v); setActive(0); place();
            const Q = v.trim().toUpperCase();
            if (Q.length === codeLen && isRealCode(kind, Q)) onChange(Q);
            else if (!v.trim() && allowEmpty) onChange('');
          }}
          onKeyDown={e => {
            if (e.key === 'ArrowDown') { e.preventDefault(); setActive(i => Math.min(i + 1, suggestions.length - 1)); }
            else if (e.key === 'ArrowUp') { e.preventDefault(); setActive(i => Math.max(i - 1, 0)); }
            else if (e.key === 'Enter' && editing) {
              e.preventDefault();
              if (suggestions[active] && text.trim()) choose(suggestions[active][0]); else finish();
            } else if (e.key === 'Escape') { if (text !== null) e.preventDefault(); setText(null); e.target.blur(); }
          }}
          onBlur={() => { clearTimeout(blurTimer.current); blurTimer.current = setTimeout(finish, 250); }} />
      </label>
      {/* Always keep this line so boxes side by side stay the same height. */}
      {error
        ? <span className="code-name code-error" role="alert" title={error}>{error}</span>
        : <span className="code-name">{name || (!editing && !value && emptyLabel) || '\u00a0'}</span>}
      {editing && suggestions.length > 0 && box && (
        <ul className="suggest" role="listbox" style={{ top: box.top, left: box.left, width: box.width, maxHeight: box.maxHeight }}>
          {suggestions.map((row, i) => (
            <li key={row[0]} role="option" aria-selected={i === active}>
              <button type="button" onMouseDown={e => e.preventDefault()} onPointerDown={() => clearTimeout(blurTimer.current)}
                onClick={() => choose(row[0])}>
                {kind === 'airline' ? <AirlineLogo code={row[0]} size={26} /> : <b className="sg-code">{row[0]}</b>}
                <span className="sg-text">
                  <span className="sg-main">{kind === 'airport' ? `${row[1]}${row[3] && row[3] !== 'US' ? `, ${row[3]}` : ''}` : row[1]}</span>
                  <span className="sg-sub">{kind === 'airport' ? row[2] : row[0]}</span>
                </span>
              </button>
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}

function AirlinePicker({ label, value, onChange, emptyLabel = 'Any airline' }) {
  return <CodeField kind="airline" label={label} value={value} onChange={onChange} allowEmpty
    placeholder={emptyLabel === 'None' ? 'None' : 'Any'} emptyLabel={emptyLabel} />;
}

/* Results saved on this phone, so repeating a search costs no requests. */
const HTTP_CACHE = 'waypoint.http.';
// A new version can change what a lookup returns, so results saved by an older one are dropped once
// (flight lookups stay: they're what Home shows with no signal).
try {
  if (localStorage.getItem('wp.httpVer') !== APP_VERSION) {
    Object.keys(localStorage).filter(k => k.startsWith(HTTP_CACHE) && !k.startsWith(`${HTTP_CACHE}/api/flight?`)).forEach(k => localStorage.removeItem(k));
    localStorage.setItem('wp.httpVer', APP_VERSION);
  }
} catch {}
function pruneHttpCache(keep = 25) {
  try {
    const items = Object.keys(localStorage).filter(k => k.startsWith(HTTP_CACHE))
      .map(k => { try { return [k, JSON.parse(localStorage.getItem(k)).t || 0]; } catch { return [k, 0]; } })
      .sort((a, b) => b[1] - a[1]);
    items.slice(keep).forEach(([k]) => localStorage.removeItem(k));
  } catch {}
}
// soft: a screen that's open asks again by itself, nobody tapped. The server may answer from a copy a few minutes old then.
async function apiCached(path, params, settings, ttlMs, soft) {
  const clean = Object.entries(params || {}).filter(([, v]) => v !== '' && v != null);
  const id = `${HTTP_CACHE}${path}?${new URLSearchParams(clean)}${settings.hasAdb ? '&adb' : ''}`;
  let hit = null;
  try {
    hit = JSON.parse(localStorage.getItem(id) || 'null');
    if (hit && Date.now() - hit.t < ttlMs) return { ...hit.v, fromPhone: true };
  } catch {}
  let v;
  try { v = await api(path, soft ? { ...params, bg: '1' } : params); } catch (e) {
    // No signal: show the last copy this phone saw, however old, marked as saved.
    if (hit && (!navigator.onLine || /fetch|network|load failed/i.test(e.message))) return { ...hit.v, fromPhone: true, stale: hit.t };
    throw e;
  }
  if (v && v.quotaNotice) return v; // partial (limit reached): don't keep it
  try {
    localStorage.setItem(id, JSON.stringify({ t: Date.now(), v }));
    pruneHttpCache();
  } catch {
    pruneHttpCache(5);
  }
  return v;
}
// A fresh lookup that also replaces the phone's saved copy, so a later apiCached can't hand back an older one.
// The phone's last saved copy of a lookup (any age up to maxAge), to show at once while a fresh one loads.
function peekCached(path, params, settings, maxAge = 12 * 3600e3) {
  const clean = Object.entries(params || {}).filter(([, v]) => v !== '' && v != null);
  try {
    const hit = JSON.parse(localStorage.getItem(`${HTTP_CACHE}${path}?${new URLSearchParams(clean)}${settings.hasAdb ? '&adb' : ''}`) || 'null');
    return hit && Date.now() - hit.t < maxAge ? hit : null;
  } catch { return null; }
}
// "Saved 12 min ago · updating…" over a result shown from the phone while the fresh one loads.
const SavedNote = ({ at }) => (at ? <p className="saved-note"><span className="pull-spin" aria-hidden="true" /> Saved {ago(at)} · updating…</p> : null);

async function apiFresh(path, params, settings) {
  const v = await api(path, params);
  if (v && v.quotaNotice) return v;
  const clean = Object.entries(params || {}).filter(([, x]) => x !== '' && x != null);
  try {
    localStorage.setItem(`${HTTP_CACHE}${path}?${new URLSearchParams(clean)}${settings.hasAdb ? '&adb' : ''}`, JSON.stringify({ t: Date.now(), v }));
    pruneHttpCache();
  } catch { pruneHttpCache(5); }
  return v;
}

// Home remembers the last live status it saw for each flight (on this phone, a day at most), so opening
// the site shows it at once instead of the timetable times until the next check comes back.
const HOME_STATUS = 'wp.homeStatus';
function loadHomeStatus() {
  try {
    const all = JSON.parse(localStorage.getItem(HOME_STATUS) || '{}');
    const out = {};
    for (const [k, v] of Object.entries(all)) if (v && v.at && Date.now() - v.at < 24 * 3600e3) out[k] = v;
    return out;
  } catch { return {}; }
}
function saveHomeStatus(status, keep) {
  try {
    const out = {};
    for (const [k, v] of Object.entries(status)) if (keep.has(k) && v && !v.error && !v.missing) out[k] = v;
    localStorage.setItem(HOME_STATUS, JSON.stringify(out));
  } catch {}
}

// Gate history (Dec 2026): each flight's gate is remembered on this phone (wp.gates, two days), so when it changes the
// new gate shows "was B12" with the old one crossed out. Same rules as the app's GateMemory (Touches.swift).
const GATES_KEY = 'wp.gates';
let gatesMemo = null;
function cleanGate(g) {
  let s = String(g || '').trim().toUpperCase();
  if (s.startsWith('GATE ')) s = s.slice(5);
  s = s.replace(/\s+/g, '');
  return !s || ['TBD', '-', '—', 'N/A'].includes(s) ? '' : s;
}
// The same gate written two ways ("12" from one source, "B12" from another) isn't a change.
function sameGate(a, b) {
  if (a === b) return true;
  const [short, long] = a.length < b.length ? [a, b] : [b, a];
  return !!short && long.endsWith(short) && /^\p{L}*$/u.test(long.slice(0, long.length - short.length));
}
// Remembers this flight's gate at this airport and gives the one before it if it changed ('' otherwise). The airport
// is part of the key, so a flight number that stops on the way can't show a false change. Safe to call while
// drawing: it writes only when something changed (or twice a day, so a flight days away isn't forgotten).
function gateWas(gate, flight, date, airport, side = 'dep') {
  const g = cleanGate(gate);
  if (!g || !flight) return '';
  const id = `${flight}|${date || ''}|${airport || ''}|${side}`;
  if (!gatesMemo) {
    try { gatesMemo = JSON.parse(localStorage.getItem(GATES_KEY) || '{}') || {}; } catch { gatesMemo = {}; }
  }
  const all = gatesMemo;
  const now = Date.now();
  const s = all[id];
  if (s && sameGate(s.gate, g)) {
    if (!(g.length > s.gate.length || now - s.at > 12 * 3600e3)) return s.was || '';
    all[id] = { ...s, gate: g.length > s.gate.length ? g : s.gate, at: now };
  } else {
    all[id] = s ? { gate: g, was: s.gate, at: now } : { gate: g, at: now };
  }
  for (const k of Object.keys(all)) if (!(now - (all[k] && all[k].at) < 2 * 86400e3)) delete all[k];
  try { localStorage.setItem(GATES_KEY, JSON.stringify(all)); } catch {}
  return (all[id] && all[id].was) || '';
}
function forgetGates() {
  gatesMemo = {};
  try { localStorage.removeItem(GATES_KEY); } catch {}
}
// A gate chip with "was B12" under it when the gate changed (the flight screen and Home's cards).
function GateStack({ was, children }) {
  if (!was) return children;
  return <span className="gate-stack">{children}<GateWas was={was} /></span>;
}
// "was B12" under or beside a gate that changed.
function GateWas({ was }) {
  if (!was) return null;
  return (
    <small className="gate-was">
      <span className="sr-only">Gate changed from {was}</span>
      <span aria-hidden="true">was <s>{was}</s></span>
    </small>
  );
}

// Red-eye and overnight flights (Dec 2026): "Red-eye" when it leaves late (9 PM to 3 AM) and lands in the morning,
// "Overnight" for a longer one that leaves earlier and lands the next morning (the evening flights to Europe).
// From the local "HH:MM" times, the days between them (the "+1") and the whole length in minutes when known.
// Same as the app's NightFlight.kind (Touches.swift).
function hhmmMin(t) {
  const m = /^(\d{1,2}):(\d{2})/.exec(String(t || ''));
  if (!m || +m[1] > 23 || +m[2] > 59) return null;
  return +m[1] * 60 + +m[2];
}
function nightKind(dep, arr, plus, total) {
  const d = hhmmMin(dep);
  const a = hhmmMin(arr);
  if (d == null || a == null || a < 4 * 60 || a >= 12 * 60) return '';
  const overnight = plus >= 1 || (plus === 0 && d < 3 * 60 && a > d);
  if (!overnight) return '';
  const long = (total != null && total > 8 * 60) || plus >= 2;
  return !long && (d >= 21 * 60 || d < 3 * 60) ? 'Red-eye' : 'Overnight';
}
// The arrival's local date as a day number, without a time-zone lookup: the arrival's local "HH:MM" minus its time in
// UTC is the airport's offset (rounded to 15 minutes, read as -11 to +13 hours). The app's Segment.arrivalDay.
function arrOffsetOf(s) {
  const a = hhmmMin(s.arrTime);
  if (!s.arrAbs || a == null) return null;
  const utcMin = ((Math.floor(s.arrAbs / 60000) % 1440) + 1440) % 1440;
  let off = Math.round((a - utcMin) / 15) * 15;
  while (off > 780) off -= 1440;
  while (off <= -660) off += 1440;
  return off;
}
function arrDayNum(s) {
  if (s.arrDate) return Math.round(Date.parse(`${s.arrDate}T00:00:00Z`) / 864e5);
  const off = arrOffsetOf(s);
  return off == null ? null : Math.floor((s.arrAbs + off * 60000) / 864e5);
}
// Days from the first flight's date to the last one's local arrival (the "+1"), and the trip's night kind.
function segsPlus(segs) {
  const f = segs[0];
  const l = segs[segs.length - 1];
  const a = l ? arrDayNum(l) : null;
  if (!f || !f.date || a == null) return 0;
  return Math.max(0, a - Math.round(Date.parse(`${f.date}T00:00:00Z`) / 864e5));
}
function segsNight(segs) {
  const f = segs[0];
  const l = segs[segs.length - 1];
  if (!f || !l) return '';
  return nightKind(f.time, l.arrTime, segsPlus(segs), f.depAbs && l.arrAbs ? (l.arrAbs - f.depAbs) / 60000 : null);
}
const MoonGlyph = () => (
  <svg className="moon-glyph" viewBox="0 0 24 24" aria-hidden="true">
    <path d="M15.2 3.3A8.8 8.8 0 1 0 20.7 15.2 7 7 0 0 1 15.2 3.3Z" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinejoin="round" />
  </svg>
);
function NightTag({ kind }) {
  if (!kind) return null;
  return (
    <span className="night-tag">
      <MoonGlyph />
      <span className="sr-only">{kind === 'Red-eye' ? 'Red-eye flight' : 'Overnight flight'}</span>
      <span aria-hidden="true">{kind}</span>
    </span>
  );
}

// Day and night (Dec 2026, little touches phase 2; the app's Sun in DayNight.swift does the same steps): where the
// sun is overhead at a moment (NOAA's short formulas, within a fraction of a degree), the light where a flight lands
// and the dark side of the earth on the flight map. No API calls.
const DEG = Math.PI / 180;
function sunAt(ms) {
  const d = ms / 86400000 - 10957.5; // days since noon UTC on 1 January 2000
  const g = (357.529 + 0.98560028 * d) * DEG;
  const q = 280.459 + 0.98564736 * d;
  const L = (q + 1.915 * Math.sin(g) + 0.020 * Math.sin(2 * g)) * DEG;
  const e = (23.439 - 0.00000036 * d) * DEG;
  const ra = Math.atan2(Math.cos(e) * Math.sin(L), Math.cos(L)) / DEG;
  const dec = Math.asin(Math.sin(e) * Math.sin(L)) / DEG;
  const gmst = 280.46061837 + 360.98564736629 * d;
  return { dec, lon: ((((ra - gmst) % 360) + 540) % 360) - 180 };
}
// 'day', 'sunrise', 'sunset' or 'night' at a place and moment (sun 4° up or more = day; below -6° = night).
function daylight(lat, lon, ms) {
  if (lat == null || lon == null || !ms) return null;
  const s = sunAt(ms);
  const h = Math.asin(Math.sin(lat * DEG) * Math.sin(s.dec * DEG) + Math.cos(lat * DEG) * Math.cos(s.dec * DEG) * Math.cos((lon - s.lon) * DEG)) / DEG;
  if (h >= 4) return 'day';
  if (h < -6) return 'night';
  const ha = ((((lon - s.lon) % 360) + 540) % 360) - 180; // above 0: the sun has passed overhead (evening)
  return ha > 0 ? 'sunset' : 'sunrise';
}
// Where the sun is lower than `below` degrees: a ring of [lat, lon] around the point opposite the sun, longitudes
// without jumps, closed along the map's top or bottom edge (±85°) when it covers a pole.
function nightRing(ms, below = 0, steps = 240) {
  const s = sunAt(ms);
  const latC = -s.dec;
  const lonC = s.lon + 180;
  let rad = 90 + below;
  const toN = 90 - latC;
  const toS = 90 + latC;
  if (Math.abs(toN - rad) < 0.4) rad = toN + (rad >= toN ? 0.4 : -0.4);
  if (Math.abs(toS - rad) < 0.4) rad = toS + (rad >= toS ? 0.4 : -0.4);
  const p1 = latC * DEG;
  const l1 = lonC * DEG;
  const dd = rad * DEG;
  const pts = [];
  for (let i = 0; i <= steps; i++) {
    const b = (i / steps) * 2 * Math.PI;
    const p2 = Math.asin(Math.sin(p1) * Math.cos(dd) + Math.cos(p1) * Math.sin(dd) * Math.cos(b));
    const l2 = l1 + Math.atan2(Math.sin(b) * Math.sin(dd) * Math.cos(p1), Math.cos(dd) - Math.sin(p1) * Math.sin(p2));
    pts.push([p2 / DEG, l2 / DEG]);
  }
  for (let i = 1; i < pts.length; i++) {
    while (pts[i][1] - pts[i - 1][1] > 180) pts[i][1] -= 360;
    while (pts[i][1] - pts[i - 1][1] < -180) pts[i][1] += 360;
  }
  const out = pts.map(([a, o]) => [Math.max(-85, Math.min(85, a)), o]);
  if (toN < rad || toS < rad) {
    const edge = toN < rad ? 85 : -85;
    out.push([edge, out[out.length - 1][1]], [edge, out[0][1]]);
  }
  return out;
}
const LIGHT_WORDS = { day: 'Lands in daylight', sunrise: 'Lands around sunrise', sunset: 'Lands around sunset', night: 'Lands after dark' };
function DayGlyph({ light }) {
  if (!light) return null;
  const horizon = <path d="M3 19h18M7.5 19a4.5 4.5 0 0 1 9 0M12 9.5v1.7M5.6 13.2l1.2 1.2M18.4 13.2l-1.2 1.2" />;
  const shape = {
    day: <><circle cx="12" cy="12" r="4" /><path d="M12 2.8v2M12 19.2v2M2.8 12h2M19.2 12h2M5.5 5.5l1.4 1.4M17.1 17.1l1.4 1.4M5.5 18.5l1.4-1.4M17.1 6.9l1.4-1.4" /></>,
    sunrise: <>{horizon}<path d="M9.8 5.2 12 3l2.2 2.2" /></>,
    sunset: <>{horizon}<path d="M9.8 3.8 12 6l2.2-2.2" /></>,
    night: <path d="M15.2 3.3A8.8 8.8 0 1 0 20.7 15.2 7 7 0 0 1 15.2 3.3Z" />,
  }[light];
  return (
    <svg className="day-glyph" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round"
      role="img" aria-label={LIGHT_WORDS[light]}><title>{LIGHT_WORDS[light]}</title>{shape}</svg>
  );
}
// The time difference on a flight (Dec 2026): each airport's offset from UTC, worked out from a local time and the
// same moment (no time-zone lookup), in the app's words (TimeZoneNote in DayNight.swift): "Lands Wed 7:25 AM ·
// Paris is 6 hours ahead", "Los Angeles is 3 hours behind", "You land the day before you left". Nothing when it
// lands the same day in the same time zone.
function utcOffsetAt(date, time, abs) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(date || ''));
  const t = /^(\d{1,2}):(\d{2})/.exec(String(time || ''));
  if (!m || !t || !abs) return null;
  const off = Math.round((Date.UTC(+m[1], +m[2] - 1, +m[3], +t[1], +t[2]) - abs) / 60000 / 15) * 15;
  return off > 14 * 60 || off < -12 * 60 ? null : off;
}
function hoursText(min) {
  const a = Math.abs(min);
  const h = Math.floor(a / 60);
  const m = a % 60;
  if (!m) return `${h} hour${h === 1 ? '' : 's'}`;
  if (!h) return `${m} minutes`;
  if (m === 30) return `${h}½ hours`;
  return `${h}h ${m}m`;
}
function zoneParts({ depOff, arrOff, days, arrTime, arrAbs, arrCity }) {
  if (depOff == null || arrOff == null) return null;
  const diff = arrOff - depOff;
  const out = [];
  if (days < 0) out.push('You land the day before you left');
  else if (days > 0 && arrTime) {
    const wd = arrAbs ? `${['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'][new Date(arrAbs + arrOff * 60000).getUTCDay()]} ` : '';
    out.push(`Lands ${wd}${tm(arrTime)}`);
  }
  if (diff) out.push(`${arrCity || 'It'} is ${hoursText(diff)} ${diff > 0 ? 'ahead' : 'behind'}`);
  return out.length ? out : null;
}
// A saved flight on Home: offsets from its timetable times (departure date + time; arrival time against arrAbs).
function segZoneParts(seg, arrCity) {
  const a = arrDayNum(seg);
  if (a == null || !seg.date) return null;
  return zoneParts({
    depOff: utcOffsetAt(seg.date, seg.time, seg.depAbs), arrOff: arrOffsetOf(seg), arrTime: seg.arrTime, arrAbs: seg.arrAbs,
    days: a - Math.round(Date.parse(`${seg.date}T00:00:00Z`) / 864e5), arrCity,
  });
}
function ZoneNote({ parts }) {
  if (!parts) return null;
  return (
    <p className="zone-note">
      <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" aria-hidden="true">
        <circle cx="12" cy="12" r="8.6" /><path d="M12 7.4V12l3 1.9" />
      </svg>
      <DotLine parts={parts} />
    </p>
  );
}

/* ---------- small pieces ---------- */
function Loading({ text }) {
  return (
    <div className="loading" role="status">
      <div className="bar" />
      {text}
    </div>
  );
}

// Request counts are for the admin (who watches the monthly limits); everyone else only hears about trimmed results.
function Stats({ stats, truncated, fromPhone }) {
  if (!stats) return null;
  if (!window.__wpAdmin) {
    return truncated ? <p className="meta-line warn-text">Some results were left out to keep this quick. Pick an airline to see them all.</p> : null;
  }
  if (fromPhone) return <p className="meta-line">Saved on this phone, no requests used.</p>;
  return (
    <p className="meta-line">
      {stats.calls} new AirLabs request{stats.calls === 1 ? '' : 's'}, {stats.cached} from cache
      {truncated && <span className="warn-text"> (results trimmed to stay fast; narrow by airline for a complete list)</span>}
    </p>
  );
}

/* ---------- routes ---------- */
const STOP_OPTIONS = [
  { v: 0, label: 'Nonstop' },
  { v: 1, label: '1 stop' },
  { v: 2, label: '2 stops' },
  { v: 3, label: '3+ stops' },
];
const PAGE = 40;

/* One line per result (Dec 2026, phase 2): when it leaves and lands, its flights and how long they take; at the end the
   answer to "will I get on?" and how many are left after it. The best chance is marked. Tap a line for the rest, right
   there: every flight, the connections, why, the price, Check loads. The app's ItinRow draws the same. */
// A flight's place in line for "Best chance": numbers someone saw beat Waypoint's guess, then the guess's score. Lower is better.
function chanceRank(seats, odds) {
  if (seats && seats.ahead != null) {
    const spare = seats.open - seats.ahead - Math.max(1, seats.party || 1);
    return spare >= 5 ? -Math.min(spare, 90) / 100 : spare >= 0 ? 1.5 - spare / 10 : 4 + Math.min(-spare, 90) / 100;
  }
  return ({ light: 1, moderate: 2, heavy: 3 })[odds.level] + Math.max(0, Math.min(200, odds.score)) / 1000;
}
function ItinCard({ it, open, onToggle, best, left, seats, odds, onOpenFlight, onLoads, later, today, price, risk, showDest, logos, onAddPlan, added, settings, day }) {
  const marks = React.useContext(MarksContext);
  const first = it.legs[0];
  const last = it.legs[it.legs.length - 1];
  const one = it.legs.length === 1;
  const plus = dayDiff(first.depDate, last.arrDate);
  const night = !last.arrUtc && nightKind(first.depTime, last.arrTime, plus, it.totalMin);
  const size = one && aircraftSize(first.aircraft);
  const segs = it.legs.map((x, k) => ({ ...toSeg(x), est: odds.legs[k].level }));
  // The flight of the trip that's hardest to get on answers for all of it.
  const ranks = it.legs.map((l, k) => chanceRank(seats[k], odds.legs[k]));
  const weak = ranks.indexOf(Math.max(...ranks));
  const facts = l => [AIRLINE_NAMES[l.airline] && airlineName(l.airline), l.aircraftName || l.aircraft, l.depTerminal && `Terminal ${l.depTerminal}`,
    l.codeshareOf && `Operated as ${l.codeshareOf}`, l.operatedBy && `Operated by ${l.operatedBy}`, l.alsoSoldAs?.length > 0 && `Also sold as ${l.alsoSoldAs.slice(0, 3).join(', ')}`];
  const notes = l => (
    <>
      {l.verified === 'corrected' && <p className="rs-note warn-text">The airline's schedule says {tm(l.depTime)} (its weekly timetable said {tm(l.airlabsDep)}).</p>}
      {l.updated && !l.verified && Date.now() - Date.parse(l.updated) > 30 * 86400000 && <p className="rs-note warn-text">These times were last updated {fmtDay(l.updated)}.</p>}
    </>
  );
  const answer = (s, o) => (s ? <SeatPill seg={first} seats={s} time={false} /> : <OddsTag odds={o} compact />);
  const after = later === 0 ? (today ? 'Last one today' : 'Last one that day') : `${later} more after it`;
  const where = one ? [size === 'wide' ? 'big\u00a0plane' : size === 'regional' ? 'small\u00a0plane' : ''] : [`${stopsLabel(it.stops)} in ${it.airports.slice(1, -1).join(' and ')}`.replace(/ /g, '\u00a0')];
  const line = [first.depDate !== day && dayLabel(first.depDate), it.legs.map(l => l.flight).join(' + '), showDest && `to\u00a0${showDest}`, fmtDur(it.totalMin).replace(/ /g, '\u00a0'), ...where].filter(Boolean).join(', ');
  const why = odds.legs[weak].reasons.map(r => r.text).join(', ');
  return (
    <li className={`rs${open ? ' open' : ''}${left ? ' left' : ''}`} id={legKey(first.flight, first.depDate)}>
      <div className="rs-line">
        <button type="button" className="rs-row" aria-expanded={open} onClick={onToggle}
          aria-label={[best && 'Best chance', `${tm(first.depTime)} to ${tm(last.arrTime)}${plus > 0 ? ` ${plus === 1 ? 'the next day' : `${plus} days later`}` : ''}`, line.replace(/\b(\d+)h\b/, (x, n) => `${n} hour${n === '1' ? '' : 's'}`).replace(/\b(\d+)m\b/, (x, n) => `${n} minute${n === '1' ? '' : 's'}`),
            left ? 'already left' : seatSpoken(seats[weak], odds.legs[weak].level), !left && after].filter(Boolean).join(', ')}>
          {best && <em className="rs-best">Best chance</em>}
          <span className="rs-l">
            <span className="rs-time"><b>{tm(first.depTime)}</b> <span>to {tm(last.arrTime)}{last.arrUtc ? ' UTC' : ''}{plus > 0 && <sup>+{plus}</sup>}</span></span>
            <span className="rs-ans">{left ? <i>Left</i> : answer(seats[weak], odds.legs[weak])}</span>
          </span>
          <span className="rs-l">
            <span className="rs-sub">{logos && [...new Set(it.legs.map(l => l.airline))].slice(0, 3).map(a => <AirlineLogo key={a} code={a} size={18} />)}{line}</span>
            <span className="rs-after">{left ? '' : after}</span>
          </span>
          {night && <NightTag kind={night} />}
        </button>
        {onAddPlan && (
          <button type="button" className={added ? 'plus-btn added' : 'plus-btn'} disabled={added}
            aria-label={added ? `${first.flight} is in your trips` : `Add ${first.flight} to trips`} title={added ? 'In your trips' : 'Add to trips'} onClick={() => onAddPlan({ segments: segs })}>
            {added ? '✓' : '+'}
          </button>
        )}
      </div>
      {open && (
        <div className="rs-more">
          {one ? (
            <>
              <p className="rs-facts"><DotLine parts={facts(first)} /></p>
              {notes(first)}
            </>
          ) : (
            <ol className="rs-legs">
              {it.legs.map((l, i) => {
                const lay = it.layovers[i];
                const nextLeg = it.legs[i + 1];
                const overnight = nextLeg && nextLeg.depDate !== l.arrDate;
                const wx = lay && risk && risk(l.arrIcao, l.arrAbs);
                const warn = lay && [lay.minutes < 60 && 'tight', overnight ? 'overnight' : lay.minutes >= 360 && 'long', wx && wx.level > 0 && wx.reasons.join(', ')].filter(Boolean).join(', ');
                return (
                  <React.Fragment key={i}>
                    <li id={i ? legKey(l.flight, l.depDate) : undefined}>
                      <button type="button" className="rs-leg" onClick={() => onOpenFlight(l.flight, l.depDate, toSeg(l))} aria-label={`${l.flight}, ${l.dep} to ${l.arr}. Opens the flight.`}>
                        <b>{l.flight}</b>
                        <span>{l.dep} {tm(l.depTime)} to {l.arr} {tm(l.arrTime)}{l.arrUtc && ' UTC'}{dayDiff(first.depDate, l.arrDate) > 0 && <sup>+{dayDiff(first.depDate, l.arrDate)}</sup>}</span>
                        <span className="rs-ans">{answer(seats[i], odds.legs[i])}</span>
                      </button>
                      {notes(l)}
                    </li>
                    {lay && <li className={`rs-lay${warn ? ' warn' : ''}`}>{fmtDur(lay.minutes)} to change planes in {lay.airport}{warn ? ` (${warn})` : ''}</li>}
                  </React.Fragment>
                );
              })}
            </ol>
          )}
          {seats[weak] ? null : why && <p className="rs-facts">Waypoint's guess: {why}.</p>}
          {price && <p className="rs-facts">{price.now ? 'Ticket price' : price.exact ? 'Recent ticket price' : 'Tickets from'} ${price.price}{price.rt ? ' round trip' : ''}</p>}
          {settings?.hasLive && <LivePrice compact dep={first.dep} arr={last.arr} date={first.depDate} flights={it.legs.map(l => l.flight)} settings={settings} />}
          <div className="actions fill">
            <CheckLoads seg={segs[0]} />
            <button type="button" className="secondary" data-haptic onClick={() => (one ? onOpenFlight(first.flight, first.depDate, toSeg(first)) : onLoads({ segments: segs, focus: 0 }))}>Flight details</button>
          </div>
          <RatingTag mark={marks[segKey(segs[0])]} />
        </div>
      )}
    </li>
  );
}

function ResultList({ data, stops, sort, query, onOpenFlight, onLoads, destFilter, fares, onAddPlan, inPlan, settings }) {
  const feed = useLoadsFeed();
  const seen = useSeen();
  useLiveClock();
  const [shown, setShown] = useState(PAGE);
  const [openId, setOpenId] = useState(''); // the line that's unfolded
  const filtered = useMemo(() => data.itineraries.filter(it =>
    stops.includes(Math.min(it.stops, 3)) && (!destFilter || it.dest === destFilter)), [data, stops, destFilter]);
  // "2 more after it": later flights in this list to the same airport.
  const laterCount = it => filtered.filter(o => o.dest === it.dest && o.depAbs > it.depAbs).length;
  // Exact fare for this first flight if known, otherwise the airline's
  // starting price for this number of stops (or any stops).
  const priceFor = it => {
    if (it.price != null) return { price: Math.round(it.price), now: true }; // Google answered the search: today's price
    if (!fares || fares.error) return null;
    const first = it.legs[0];
    const numbers = [first.flight, ...(first.alsoSoldAs || [])];
    for (const n of numbers) {
      const hit = fares.byFlight?.[n];
      if (hit && (hit.stops == null || hit.stops === it.stops)) return { price: hit.price, exact: true, rt: fares.roundTrip };
    }
    const airlines = [...new Set(numbers.map(n => n.slice(0, 2)))];
    for (const a of airlines) {
      const p = fares.byAirlineStops?.[`${a}|${it.stops}`];
      if (p) return { price: p, exact: false, rt: fares.roundTrip };
    }
    for (const a of airlines) {
      const p = fares.byAirline?.[a];
      if (p) return { price: p, exact: false, rt: fares.roundTrip, anyStops: true };
    }
    return null;
  };
  // Standby odds: heaviest flight in the trip decides.
  const freq = (dep, arr) => new Set(data.itineraries.filter(o => o.stops === 0 && o.legs[0].dep === dep && o.legs[0].arr === arr)
    .map(o => o.legs[0].flight)).size || null;
  const oddsFor = it => {
    const price = priceFor(it);
    const ratio = price?.exact && fares?.cheapest?.price ? price.price / fares.cheapest.price : null;
    const per = it.legs.map((l, i) => legOdds(l, { freq: freq(l.dep, l.arr), fareRatio: i === 0 ? ratio : null }));
    const worst = per.reduce((a, b) => (b.score > a.score ? b : a));
    return { trip: worst, legs: per };
  };
  // Every line with its answer (numbers someone saw, else the guess) and its place for "Best chance".
  const rows = useMemo(() => {
    const all = filtered.map(it => {
      const odds = oddsFor(it);
      const seats = it.legs.map(l => seatsFor(toSeg(l), seen, feed));
      return { it, odds, seats, rank: Math.max(...it.legs.map((l, k) => chanceRank(seats[k] && seatAge(seats[k].at, l.depAbs) < 2 ? seats[k] : null, odds.legs[k]))) };
    });
    const by = { depart: (a, b) => a.it.depAbs - b.it.depAbs, stops: (a, b) => a.it.stops - b.it.stops || a.it.totalMin - b.it.totalMin,
      duration: (a, b) => a.it.totalMin - b.it.totalMin, best: (a, b) => (a.it.depAbs <= Date.now()) - (b.it.depAbs <= Date.now()) || a.rank - b.rank || a.it.depAbs - b.it.depAbs };
    return all.sort(by[sort] || by.duration);
  }, [filtered, sort, fares, seen, feed]);
  const list = rows.map(r => r.it);
  const risk = useConnectionWeather(list.slice(0, shown));
  const now = Date.now();
  // The best of what's still to leave (a tie goes to the earlier one: more flights after it).
  const open = rows.slice(0, shown).filter(r => r.it.depAbs > now);
  const best = open.length > 1 ? open.reduce((a, b) => (b.rank < a.rank || (b.rank === a.rank && b.it.depAbs < a.it.depAbs) ? b : a)).it.id : '';
  const logos = new Set(list.flatMap(it => it.legs.map(l => l.airline))).size > 1;

  return (
    <>
      {data.source !== 'google' && <Stats stats={data.stats} truncated={data.truncated} fromPhone={data.fromPhone} />}
      {data.verify && !data.verify.error && (
        <p className="meta-line ok-text">
          Checked against the airline's schedule for this date
          {data.verify.corrected ? `, corrected ${data.verify.corrected} time${data.verify.corrected === 1 ? '' : 's'}` : ''}
          {data.verify.removed ? `, removed ${data.verify.removed} trip${data.verify.removed === 1 ? '' : 's'} with flights that don't operate that day` : ''}.
        </p>
      )}
      {data.unchecked && data.uncheckedNote && !data.verify?.error && (
        <p className="meta-line warn-text">{data.uncheckedNote}</p>
      )}
      {data.verify?.error && (
        <p className="meta-line warn-text">
          {data.uncheckedNote || "Couldn't check the airline's schedule for this date right now."}
          {window.__wpAdmin && !data.uncheckedNote ? ` (${data.verify.error})` : ''}
        </p>
      )}
      {data.staleSkipped > 0 && (
        <p className="meta-line">
          Hid {data.staleSkipped} flight{data.staleSkipped === 1 ? '' : 's'} whose timetable hasn't been updated
          in {query.maxAgeDays}+ days. These often change times or stop flying. Change this in Settings.
        </p>
      )}
      {data.source === 'google' ? (
        <p className="meta-line warn-text">
          {data.warnings?.[0]}{data.googleLink && <> <a href={data.googleLink} target="_blank" rel="noopener">Open in Google Flights</a></>}
        </p>
      ) : data.warnings?.length > 0 && (
        <p className="meta-line warn-text">
          Couldn't check {data.warnings.length} connecting airport{data.warnings.length === 1 ? '' : 's'}, so some trips may be missing.
        </p>
      )}
      {list.length === 0 ? (
        <div className="empty">
          No itineraries from {query.from} to {query.to} matched these stops within {query.maxHours} hours.
          Try adding more stops, raising the max layover in Settings, or removing the airline filter.
        </div>
      ) : (
        <>
          <ol className="rs-list">
          {rows.slice(0, shown).map(({ it, odds, seats }) => (
            <ItinCard key={it.id} it={it} open={openId === it.id} onToggle={() => { if (openId !== it.id) track('routes:result'); setOpenId(openId === it.id ? '' : it.id); }}
              best={best === it.id} left={it.depAbs <= now} seats={seats} odds={odds} logos={logos} onOpenFlight={onOpenFlight} onLoads={onLoads}
              onAddPlan={onAddPlan} added={inPlan ? inPlan(it.legs.map(toSeg)) : false}
              later={laterCount(it)} today={query.date === todayISO()} price={priceFor(it)} risk={risk}
              showDest={query.to !== it.dest ? it.dest : null} day={query.date} settings={settings} />
          ))}
          </ol>
          {shown < list.length && (
            <button className="secondary more" onClick={() => setShown(s => s + PAGE)}>
              Show {Math.min(PAGE, list.length - shown)} more of {list.length - shown}
            </button>
          )}
        </>
      )}
    </>
  );
}

/* ---------- cost estimate: Delta non-rev taxes, ZED fares + taxes ----------
 * Delta non-rev: only the flights that come back INTO the US are charged (US arrival taxes and
 * fees, plus what leaving that airport adds: from a real quote (t.deltaAirports) when someone saved
 * one, else the country table as a rough guess, plus the Sept 11 fee if you connect on inside the US).
 * ZED: every flight has a ZED fare (mileage zone 1-9 × the airline's Low/Medium/High level) plus
 * that flight's taxes. Tables come from /api/cost-tables (admin-editable); all estimates.
 */
const US_LIKE = new Set(['US', 'PR', 'VI', 'GU', 'AS', 'MP']);
const ZONE_TOP = [450, 750, 1600, 3200, 4080, 5000, 6100, 7100, Infinity];
const zoneOf = mi => ZONE_TOP.findIndex(t => mi <= t) + 1;
const money = n => `$${(Math.round(n * 100) / 100).toFixed(2).replace(/\.00$/, '')}`;
const LEVEL_NAME = { L: 'Low', M: 'Medium', H: 'High' };
function estimateCost(legs, mode, cabin, t) {
  const prem = cabin === 'business' ? 1 : 0;
  const cc = code => places.airportBy.get(code)?.[3] || '';
  const leaveFees = (from, mi, to) => {
    const c = cc(from), items = [];
    const row = t.countries[c] || t.other;
    if (row[prem]) items.push([`Taxes and fees for leaving ${countryName(c) || from}`, row[prem]]);
    // APD bands go by the destination country; the US is always Band B.
    if (c === 'GB') items.push(['UK Air Passenger Duty', t.apd[prem ? 'prem' : 'econ'][US_LIKE.has(cc(to)) ? 1 : mi <= 2000 ? 0 : mi <= 5500 ? 1 : 2]]);
    return items;
  };
  // Near-border Canada/Mexico airports (t.zone) don't pay the US arrival tax; they pay the domestic ticket
  // tax instead (nothing on a free non-rev ticket).
  const nearBorder = from => !!t.zone && !t.zone.except.includes(from) && (t.zone.countries.includes(cc(from)) || t.zone.airports.includes(from));
  const arrivalUS = from => [...(nearBorder(from) ? [] : [['US arrival tax', t.us.arrival]]), ['US customs fee', t.us.customs], ['US immigration fee', t.us.immigration], ['US agriculture (APHIS) fee', t.us.aphis]];
  let sept11Used = 0;
  const out = legs.map((leg, i) => {
    const fromUS = US_LIKE.has(cc(leg.from)), toUS = US_LIKE.has(cc(leg.to));
    const mi = codeMiles(leg.from, leg.to);
    const zone = mi ? zoneOf(mi) : null;
    const items = [];
    let fare = 0, level = null;
    const sept11 = () => { if (sept11Used < 2) { items.push(['September 11 security fee', t.us.sept11]); sept11Used++; } };
    if (mode === 'delta') {
      if (!fromUS && toUS) {
        // Best first: a real quote someone saved, then researched figures, then the country as a rough guess.
        const known = t.deltaAirports?.[leg.from], researched = t.airportFees?.[leg.from];
        if (known != null && !prem) { if (known) items.push([`Taxes and fees for leaving ${leg.from} (from a real quote)`, known]); }
        else if (researched && !prem) items.push([`Taxes and fees for leaving ${leg.from} (researched estimate)`, researched[0], researched[1]]);
        else if (t.delta?.leaveFees) items.push(...leaveFees(leg.from, mi, leg.to).map(([k, v]) => [`${k} (rough guess)`, v]));
        items.push(...arrivalUS(leg.from));
        const next = legs[i + 1];
        if (next && US_LIKE.has(cc(next.from)) && US_LIKE.has(cc(next.to))) sept11();
      }
    } else {
      level = leg.level || t.levels[leg.airline] || t.zed.defaultLevel || 'L';
      if (zone) fare = t.zed.zones[zone - 1][{ L: 0, M: 1, H: 2 }[level]] * (prem ? t.zed.businessFactor : 1);
      if (t.zed.fee) items.push(['myIDTravel booking fee', t.zed.fee]);
      if (fromUS && toUS) { items.push([`US ticket tax (${t.us.excisePct}%)`, fare * t.us.excisePct / 100], ['US flight segment fee', t.us.segment]); sept11(); }
      else if (fromUS) { items.push(['US departure tax', t.us.departure]); sept11(); }
      else if (toUS) {
        items.push(...leaveFees(leg.from, mi, leg.to), ...arrivalUS(leg.from));
        if (nearBorder(leg.from) && fare) items.push([`US ticket tax (${t.us.excisePct}%)`, fare * t.us.excisePct / 100], ['US flight segment fee', t.us.segment]);
      }
      else items.push(...leaveFees(leg.from, mi, leg.to));
    }
    const taxes = items.reduce((a, [, v]) => a + v, 0);
    return { ...leg, mi, zone, level, fare, items, taxes, total: fare + taxes, free: mode === 'delta' && !items.length };
  });
  return { legs: out, fares: out.reduce((a, l) => a + l.fare, 0), taxes: out.reduce((a, l) => a + l.taxes, 0), total: out.reduce((a, l) => a + l.total, 0) };
}

function CostView({ settings, request }) {
  usePlaces();
  useEffect(() => { track('routes:cost'); }, []);
  const [t, setT] = useState(null);
  const [mode, setMode] = useState('delta');
  const [trip, setTrip] = useState('round');
  const [cabin, setCabin] = useState('economy');
  const blank = () => ({ from: settings.homeAirport || '', to: '', airline: '', level: '' });
  const [legs, setLegs] = useState([blank()]);
  useEffect(() => { fetch('/api/cost-tables').then(r => r.json()).then(setT).catch(() => {}); }, []);
  useEffect(() => {
    if (!request) return;
    setLegs(request.legs.map(l => ({ ...blank(), ...l })));
    setTrip(request.legs.length > 1 ? 'multi' : 'oneway');
    setMode(request.legs.every(l => !l.airline || l.airline === 'DL') ? 'delta' : 'zed');
  }, [request]);
  const setLeg = (i, patch) => setLegs(ls => ls.map((l, k) => (k === i ? { ...l, ...patch } : l)));
  const all = trip === 'round' ? [...legs, ...legs.slice().reverse().map(l => ({ ...l, from: l.to, to: l.from }))] : legs;
  const ready = all.length && all.every(l => l.from.length === 3 && l.to.length === 3 && l.from !== l.to);
  const est = t && ready && places.airports ? estimateCost(all, mode, cabin, t) : null;
  return (
    <>
      <section className="panel">
        <h2>Non-rev cost estimate</h2>
        <p className="meta-line">What flying standby on your employee pass costs you: taxes and fees (plus the ZED fare on other airlines). It isn't the price of a paid ticket.</p>
        {[['Flying on', mode, setMode, [['delta', 'Delta non-rev'], ['zed', 'ZED (other airline)']]],
          ['Trip', trip, setTrip, [['oneway', 'One way'], ['round', 'Round trip'], ['multi', 'Multi-city']]],
          ['Cabin', cabin, setCabin, [['economy', 'Economy'], ['business', 'Business']]]].map(([label, val, set, opts]) => (
          <div key={label} className="cost-choice">
            <span className="lbl">{label}</span>
            <div className="segmented" role="tablist">
              {opts.map(([v, l]) => <button key={v} type="button" role="tab" aria-selected={val === v} onClick={() => set(v)}>{l}</button>)}
            </div>
            {label === 'Flying on' && <p className="meta-line">{mode === 'delta' ? 'Delta non-rev: you pay taxes only on the flights coming back into the US.' : 'ZED on another airline: a pass fare for each flight plus its taxes.'}</p>}
          </div>
        ))}
        {legs.map((l, i) => (
          <div key={i} className="cost-leg">
            <div className="cost-leg-head">
              <span className="lbl">{trip === 'multi' ? `Flight ${i + 1}` : i === 0 ? (trip === 'round' ? 'Going' : 'Flight') : `Connection ${i}`}</span>
              {legs.length > 1 && <button type="button" className="link" onClick={() => setLegs(ls => ls.filter((_, k) => k !== i))}>Remove</button>}
            </div>
            <div className="pair cost-pair">
              <CodeField kind="airport" label="From" value={l.from} onChange={v => setLeg(i, { from: v })} placeholder="ATL" />
              <button type="button" className="swap" aria-label="Swap From and To" onClick={() => setLeg(i, { from: l.to, to: l.from })}>
                <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
                  <path d="M7 4 3 8l4 4" /><path d="M3 8h14" /><path d="m17 20 4-4-4-4" /><path d="M21 16H7" />
                </svg>
              </button>
              <CodeField kind="airport" label="To" value={l.to} onChange={v => { setLeg(i, { to: v }); if (legs[i + 1] && !legs[i + 1].from) setLeg(i + 1, { from: v }); }} placeholder="LHR" />
            </div>
            {mode === 'zed' && (
              <div className="row">
                <AirlinePicker label="Airline" value={l.airline} emptyLabel="Choose" onChange={v => setLeg(i, { airline: v, level: '' })} />
                <div className="field"><span>ZED level</span>
                  <div className="chips tight">
                    {['L', 'M', 'H'].map(v => {
                      const cur = l.level || (t?.levels[l.airline]) || t?.zed.defaultLevel || 'L';
                      return <button key={v} type="button" className="chip" aria-pressed={cur === v} onClick={() => setLeg(i, { level: v })}>{LEVEL_NAME[v]}</button>;
                    })}
                  </div>
                </div>
              </div>
            )}
          </div>
        ))}
        <button type="button" className="link" onClick={() => setLegs(ls => [...ls, { ...blank(), from: ls[ls.length - 1]?.to || '' }])}>
          + {trip === 'multi' ? 'Add a flight' : 'Add a connection'}
        </button>
        {trip === 'round' && <p className="hint">The return is the same flights in reverse.</p>}
      </section>
      {est && (
        <section className="panel cost-result">
          <div className="cost-total"><span>Your non-rev cost<small>Taxes and fees{mode === 'zed' ? ' plus ZED fares' : ''}, not a ticket price</small></span><b>{money(est.total)}</b></div>
          {mode === 'zed' && <p className="meta-line">ZED fares {money(est.fares)} + taxes and fees {money(est.taxes)}</p>}
          {est.legs.map((l, i) => (
            <details key={i} className="cost-line" open={est.legs.length <= 2}>
              <summary>
                <span><b>{l.from} → {l.to}</b> <small>{l.mi ? `${l.mi.toLocaleString()} mi` : ''}{mode === 'zed' && l.zone ? ` · Zone ${l.zone} · ZED ${LEVEL_NAME[l.level]}` : ''}</small></span>
                <b>{l.free ? 'No charge' : money(l.total)}</b>
              </summary>
              <ul>
                {mode === 'zed' && <li><span>ZED fare{cabin === 'business' ? ' (business)' : ''}</span><span>{money(l.fare)}</span></li>}
                {l.items.map(([k, v, note], j) => <li key={j}><span>{k}{note && <small className="cost-note">{note}</small>}</span><span>{money(v)}</span></li>)}
                {l.free && <li className="meta-line">Delta non-rev: no taxes on this flight.</li>}
              </ul>
            </details>
          ))}
          {mode === 'delta' && est.legs.length === 1 && est.legs[0].items.length > 0 && (
            <RealQuote leg={est.legs[0]} known={t.deltaAirports?.[est.legs[0].from]} onSaved={setT} />
          )}
          {mode === 'zed' && t.zed.sample && <div className="notice">ZED fares are estimated from real myIDTravel prices (Low fares match well; Medium and High are rougher). Each airline charges in its own currency, so the dollar amount can differ a little.</div>}
          <p className="hint">An estimate in US dollars from Waypoint's cost tables (updated {t.updated}). The real amount is on your employee travel site when you list or pay. Airlines can add their own service charges.</p>
        </section>
      )}
      {!t && <Loading text="Loading cost tables…" />}
    </>
  );
}

// "Got the real price?": one Delta flight into the US, total typed from the employee travel site's fare
// quote. Saves what leaving that airport costs, for everyone's estimates.
function RealQuote({ leg, known, onSaved }) {
  const [open, setOpen] = useState(false);
  const [total, setTotal] = useState('');
  const [msg, setMsg] = useState('');
  const save = async () => {
    setMsg('');
    try {
      const d = await postJSON('/api/cost-quote', { from: leg.from, to: leg.to, total });
      onSaved(d.tables); setOpen(false); setTotal('');
      setMsg(`Thanks. Leaving ${leg.from} now adds ${money(d.leave)} for everyone's estimates.`);
    } catch (e) { setMsg(e.message); }
  };
  return (
    <div className="real-quote">
      {!open && <button type="button" className="link" onClick={() => setOpen(true)}>{known != null ? `Price changed? Enter the real total for ${leg.from} → ${leg.to}` : `Know the real price? Enter it to fix ${leg.from} for everyone`}</button>}
      {open && (
        <div className="row">
          <label className="field"><span>Grand total on the employee travel site (USD)</span>
            <input type="number" inputMode="decimal" step="0.01" placeholder="117.31" value={total} onChange={e => setTotal(e.target.value)} />
          </label>
          <button type="button" className="secondary" disabled={!total} onClick={save}>Save</button>
        </div>
      )}
      {open && <p className="hint">One flight, economy, just you. Waypoint takes off the US fees and keeps the rest as what leaving {leg.from} costs.</p>}
      {msg && <p className="meta-line">{msg}</p>}
    </div>
  );
}

// Admin: edit the cost tables (US fees, leaving-country fees, UK APD, the ZED chart, airline levels).
function AdminCostTables() {
  const [t, setT] = useState(null);
  const [msg, setMsg] = useState('');
  const [txt, setTxt] = useState({});
  useEffect(() => { fetch('/api/cost-tables').then(r => r.json()).then(d => { setT(d); fill(d); }).catch(() => {}); }, []);
  const fill = d => setTxt({
    countries: Object.entries(d.countries).map(([c, [e, p]]) => `${c} ${e} ${p}`).join('\n'),
    levels: Object.entries(d.levels).map(([a, l]) => `${a} ${l}`).join('\n'),
    zones: d.zed.zones.map(z => z.join(' ')).join('\n'),
    deltaAirports: Object.entries(d.deltaAirports || {}).map(([c, v]) => `${c} ${v}`).join('\n'),
    airportFees: Object.entries(d.airportFees || {}).map(([c, [v]]) => `${c} ${v}`).join('\n'),
  });
  if (!t) return null;
  const save = async patch => {
    setMsg('');
    try { const d = await postJSON('/api/admin/cost-tables', patch, 'PUT'); setT(d); fill(d); setMsg('Saved.'); } catch (e) { setMsg(e.message); }
  };
  const lines = s => String(s || '').split('\n').map(x => x.trim().split(/[\s,]+/)).filter(x => x[0]);
  const US_LABELS = { arrival: 'US arrival tax', departure: 'US departure tax', customs: 'Customs fee', immigration: 'Immigration fee', aphis: 'APHIS fee', sept11: 'Sept 11 fee', segment: 'Segment fee (domestic)', excisePct: 'Ticket tax % (domestic)' };
  return (
    <section className="panel">
      <h2>Cost tables</h2>
      <p>Numbers behind Routes → Cost. All in US dollars and only estimates; check them against what you actually pay, about once a year. Last changed {t.updated}.</p>
      <span className="lbl">US taxes and fees</span>
      <div className="cost-grid">
        {Object.keys(US_LABELS).map(k => (
          <label key={k} className="field"><span>{US_LABELS[k]}</span>
            <input type="number" inputMode="decimal" step="0.01" defaultValue={t.us[k]} onBlur={e => e.target.value !== String(t.us[k]) && save({ us: { [k]: e.target.value } })} />
          </label>
        ))}
      </div>
      <label className="check">
        <input type="checkbox" defaultChecked={!!t.delta?.leaveFees} onChange={e => save({ delta: { leaveFees: e.target.checked } })} />
        <span>Delta non-rev: for airports with no real quote yet, guess from the country table below</span>
      </label>
      <label className="field block"><span>Delta non-rev, leaving an airport (economy, from real quotes): code and amount, one per line, e.g. "CDG 75.59"</span>
        <textarea rows={4} value={txt.deltaAirports} onChange={e => setTxt({ ...txt, deltaAirports: e.target.value })} />
      </label>
      <label className="field block"><span>Researched amounts for leaving an airport (used until someone saves a real price): code and amount</span>
        <textarea rows={6} value={txt.airportFees} onChange={e => setTxt({ ...txt, airportFees: e.target.value })} />
      </label>
      <label className="field block"><span>Taxes and fees for leaving a country: code, economy, business (one per line, e.g. "FR 55 150")</span>
        <textarea rows={6} value={txt.countries} onChange={e => setTxt({ ...txt, countries: e.target.value })} />
      </label>
      <label className="field block"><span>Any other country (economy, business)</span>
        <input type="text" defaultValue={t.other.join(' ')} onBlur={e => save({ other: e.target.value.split(/[\s,]+/) })} />
      </label>
      <label className="field block"><span>ZED chart, economy: one line per zone 1–9, "Low Medium High"{t.zed.sample ? ' (sample, replace with yours)' : ''}</span>
        <textarea rows={9} value={txt.zones} onChange={e => setTxt({ ...txt, zones: e.target.value })} />
      </label>
      <label className="field block"><span>Business costs this many times economy</span>
        <input type="number" inputMode="decimal" step="0.1" defaultValue={t.zed.businessFactor} onBlur={e => save({ zed: { businessFactor: e.target.value } })} />
      </label>
      <div className="cost-grid">
        <label className="field"><span>myIDTravel fee per flight</span>
          <input type="number" inputMode="decimal" step="0.01" defaultValue={t.zed.fee} onBlur={e => save({ zed: { fee: e.target.value } })} />
        </label>
        <label className="field"><span>Level for airlines not listed</span>
          <select defaultValue={t.zed.defaultLevel || 'L'} onChange={e => save({ zed: { defaultLevel: e.target.value } })}>
            <option value="L">Low</option><option value="M">Medium</option><option value="H">High</option>
          </select>
        </label>
      </div>
      <label className="field block"><span>ZED level by airline: code and L, M or H (one per line, e.g. "AF H")</span>
        <textarea rows={5} value={txt.levels} onChange={e => setTxt({ ...txt, levels: e.target.value })} placeholder={'AF H\nKL M\nVS M'} />
      </label>
      <div className="actions">
        <button type="button" className="secondary" onClick={() => save({
          countries: Object.fromEntries(lines(txt.countries).map(([c, e, p]) => [c.toUpperCase(), [e, p ?? e]])),
          levels: Object.fromEntries(lines(txt.levels).map(([a, l]) => [a.toUpperCase(), String(l || '').toUpperCase()[0]])),
          zed: { zones: lines(txt.zones).slice(0, 9) },
          deltaAirports: Object.fromEntries(lines(txt.deltaAirports).map(([c, v]) => [c.toUpperCase(), v ?? 0])),
          airportFees: Object.fromEntries(lines(txt.airportFees).map(([c, v]) => [c.toUpperCase(), v ?? 0])),
        })}>Save tables</button>
        <button type="button" className="link" onClick={async () => (await askConfirm('Put every cost table back to Waypoint’s starting figures?')) && save({ reset: true })}>Reset to defaults</button>
      </div>
      {msg && <p className="meta-line">{msg}</p>}
    </section>
  );
}

// Where can I go today? Every nonstop from an airport on a day, best standby estimate first.
function AnywhereView({ settings, onPick }) {
  const [from, setFrom] = usePersisted('aw.from', settings.homeAirport || '');
  const [date, setDate] = usePersisted('aw.date', todayISO());
  const [airline, setAirline] = usePersisted('aw.airline', settings.homeAirline || '');
  const [state, setState] = useState({ status: 'idle' });
  const go = async (e, fresh) => {
    e?.preventDefault();
    if (from.length !== 3) { setState({ status: 'error', error: 'Pick the airport you leave from.' }); return; }
    setState({ status: 'loading' });
    track('routes:anywhere');
    try {
      const q = { from, date, airline };
      setState({ status: 'done', d: fresh === true ? await apiFresh('/api/anywhere', q, settings) : await apiCached('/api/anywhere', q, settings, 30 * 60e3) });
    }
    catch (err) { setState({ status: 'error', error: err.message }); }
  };
  const d = state.d;
  return (
    <>
      <form className="panel" onSubmit={go}>
        <h2>Where can I go?</h2>
        <p className="meta-line">Every nonstop from your airport that day, the best standby chances first.</p>
        <div className="row">
          <CodeField kind="airport" label="From" value={from} onChange={setFrom} placeholder="ATL" />
          <AirlinePicker label="Airline" value={airline} emptyLabel="Any" onChange={setAirline} />
        </div>
        <label className="field block"><span>Day</span>
          <DateBox must value={date} min={todayISO()} onChange={setDate} />
        </label>
        <button type="submit" className="primary" disabled={state.status === 'loading'}>{state.status === 'loading' ? 'Looking…' : 'Show destinations'}</button>
      </form>
      {state.status === 'error' && <div className="error">{state.error}</div>}
      {d && (
        <section className="anywhere">
          <p className="meta-line">{d.total} nonstop destination{d.total === 1 ? '' : 's'} from {d.from} {onDay(d.date)}{d.airline ? ` on ${airlineName(d.airline)}` : ''}{d.truncated ? ' (the free flight data shows only part of a big airport)' : ''}. Tap one to see its flights.</p>
          {d.fromPhone && <p className="hint">Saved on this phone from a search in the last 30 minutes. <button type="button" className="link" onClick={() => go(null, true)}>Check again</button></p>}
          {d.source?.kind === 'site' && <p className="hint">From the {d.source.name} website{d.source.until ? `, which only lists flights until ${d.source.until}` : ''}. Times are the latest the airport shows.</p>}
          {d.source?.kind === 'weekly' && <p className="hint">From the weekly route list, so a flight that changed for this day may be missing or off by a few minutes.</p>}
          <ul className="aw-list">
            {d.destinations.map(x => (
              <li key={x.code}>
                <button type="button" className="aw-row" onClick={() => onPick({ from: d.from, to: x.code, date: d.date })}>
                  <span className="aw-code">{x.code}</span>
                  <span className="aw-main">
                    <b>{x.city}{x.country && x.country !== 'US' ? <small> · {x.country}</small> : null}</b>
                    <span className="meta-line">{x.count} flight{x.count === 1 ? '' : 's'} · {tm(x.first)}{x.count > 1 ? `–${tm(x.last)}` : ''} · best: {x.best.flight} at {tm(x.best.depTime)}</span>
                  </span>
                  <OddsTag odds={{ level: x.best.level, reasons: x.best.reasons }} compact />
                </button>
              </li>
            ))}
          </ul>
          <p className="hint">Standby estimates are guesses from the day, time, plane size and number of flights, not real loads. Check your employee travel site before you go.</p>
        </section>
      )}
    </>
  );
}

// Recent route searches on this phone (Routes' "Recent" list), newest first, 6 at most.
const RECENT_ROUTES = 'wp.recentRoutes';
function loadRecentRoutes() {
  try { return (JSON.parse(localStorage.getItem(RECENT_ROUTES) || '[]') || []).filter(r => r && r.from && r.to).slice(0, 6); } catch (e) { return []; }
}
function saveRecentRoute(item) {
  const list = [item, ...loadRecentRoutes().filter(r => !(r.from === item.from && r.to === item.to))].slice(0, 6);
  try { localStorage.setItem(RECENT_ROUTES, JSON.stringify(list)); } catch (e) {}
  return list;
}
// Routes opens with the ones you use (Dec 2026): trips on Home and their way back, what you searched for lately, commutes
// (made in the iPhone app) and what you fly often. Nothing is looked up until one is tapped. Each { from, to, date, stops, why }.
// The iPhone app's UsualRoutes (RouteRules.swift) is this step for step; keep the two in step.
function usualRoutes({ plans, recent, commutes, flown, today, now }) {
  const out = [];
  const add = (from, to, date, stops, why) => {
    if (!from || !to || from === to || out.some(r => r.from === from && r.to === to)) return;
    out.push({ from, to, date: date > today ? date : today, stops, why });
  };
  // A trip counts by its first plan that's still to leave.
  const ahead = s => s && (s.depAbs ? s.depAbs > now : s.date >= today);
  const trips = plans.map(p => (p.options.find(o => ahead(o.segments[0])) || { segments: [] }).segments)
    .filter(s => s.length).map(s => ({ a: s[0], b: s[s.length - 1], n: s.length }))
    .sort((x, y) => (x.a.date < y.a.date ? -1 : x.a.date > y.a.date ? 1 : 0));
  for (const t of trips.slice(0, 3)) {
    add(t.a.dep, t.b.arr, t.a.date, Math.min(t.n - 1, 3), 'trip');
    // The way back, unless a trip already leaves from there.
    if (!plans.some(p => p.options.some(o => o.segments[0] && o.segments[0].dep === t.b.arr))) add(t.b.arr, t.a.dep, t.b.arrDate || t.b.date, Math.min(t.n - 1, 3), 'back');
  }
  for (const r of recent.slice(0, 4)) add(r.from, r.to, r.depart, r.stops || 0, 'recent');
  for (const c of commutes) add(c.from, c.to, nextOn(c.days, today), 0, 'commute');
  const often = new Map();
  for (const f of flown) if (f.dep && f.arr) { const k = `${f.dep}|${f.arr}`; often.set(k, (often.get(k) || 0) + 1); }
  for (const [k, n] of [...often.entries()].filter(([, n]) => n > 1).sort((a, b) => b[1] - a[1] || (a[0] < b[0] ? -1 : 1))) add(k.slice(0, 3), k.slice(4), today, 0, `flown${n}`);
  return out.slice(0, 6);
}
// The first of these weekdays (0 = Sunday) from today on; no days = today.
function nextOn(days, today) {
  if (!days || !days.length) return today;
  for (let i = 0; i < 7; i++) {
    const d = new Date(`${today}T12:00:00Z`);
    d.setUTCDate(d.getUTCDate() + i);
    if (days.includes(d.getUTCDay())) return d.toISOString().slice(0, 10);
  }
  return today;
}
const usualWhy = why => (why === 'trip' ? 'On Home' : why === 'back' ? 'The way back' : why === 'commute' ? 'Your commute'
  : why.startsWith('flown') ? `Flown ${why.slice(5)} times` : 'Searched lately');
function UsualRoutes({ list, onPick }) {
  const ap = useAirports(list.flatMap(r => [r.from, r.to]));
  const city = c => (ap[c] && ap[c].city) || c;
  return (
    <section className="recent-routes">
      <h2 className="sec-title">Your routes</h2>
      <ul className="list-panel">
        {list.map(r => (
          <li key={r.from + r.to}>
            <button type="button" className="lp-row" onClick={() => onPick(r)}>
              <span className="lp-main">
                <b>{city(r.from)} to {city(r.to)}</b>
                <small>{[usualWhy(r.why), dayLabel(r.date), r.stops ? `up to ${r.stops === 3 ? '3+' : r.stops} stop${r.stops === 1 ? '' : 's'}` : 'nonstop'].join(', ')}</small>
              </span>
              <svg className="lp-chev" viewBox="0 0 24 24" aria-hidden="true"><path d="M9 6l6 6-6 6" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round" /></svg>
            </button>
          </li>
        ))}
      </ul>
    </section>
  );
}

function RoutesTab({ settings, plans, flown, onOpenFlight, onLoads, request, onAddPlan, inPlan, onPrefillRequest, costRequest }) {
  const [mode, setMode] = usePersisted('r.mode', 'routes');
  // A link (the iPhone app's Routes switch) can pick Anywhere, Cost or Shared loads.
  useEffect(() => {
    const h = e => setMode(e.detail);
    window.addEventListener('wp-rmode', h);
    return () => window.removeEventListener('wp-rmode', h);
  }, []);
  const [from, setFrom] = usePersisted('r.from', settings.homeAirport || '');
  const [to, setTo] = usePersisted('r.to', '');
  const [depart, setDepart] = usePersisted('r.depart', todayISO());
  const [after, setAfter] = usePersisted('r.after', ''); // "Leaving after" HH:MM, blank = any time
  const [arriveBy, setArriveBy] = usePersisted('r.arriveBy', ''); // "Arriving by" YYYY-MM-DDTHH:MM, blank = any
  const [roundTrip, setRoundTrip] = usePersisted('r.round', false);
  const [ret, setRet] = usePersisted('r.ret', todayISO(7));
  const [stops, setStops] = usePersisted('r.stops', [0]);
  const [moreOpen, setMoreOpen] = useState(false);
  const [recentRoutes, setRecentRoutes] = useState(loadRecentRoutes);
  const usual = useMemo(() => usualRoutes({ plans, recent: recentRoutes, commutes: settings.commutes || [], flown, today: todayISO(), now: Date.now() }),
    [plans, recentRoutes, settings.commutes, flown]);
  const [airline, setAirline] = usePersisted('r.airline', settings.homeAirline || '');
  const [sort, setSort] = usePersisted('r.sort', 'depart');
  // Follow the defaults when they change in Settings.
  useOnChange(() => setAirline(settings.homeAirline || ''), [settings.homeAirline]);
  useOnChange(() => { if (settings.homeAirport) setFrom(settings.homeAirport); }, [settings.homeAirport]);
  const [state, setState] = usePersisted('r.state', { status: 'idle' });
  // A reload in the middle of an update: the saved results are what's shown, so drop the "updating…" note.
  useEffect(() => { if (state.savedAt || state.failed) setState(st => ({ ...st, savedAt: null, failed: null })); }, []);
  const [direction, setDirection] = usePersisted('r.dir', 'out');
  const [nearbyOn, setNearbyOn] = usePersisted('r.nearby', false);
  useOnChange(() => {
    if (!request) return;
    setFrom(request.from); setTo(request.to); setDepart(request.date); setRoundTrip(false);
    // From Home's board ("Find other flights"): search at once, with a stop if need be.
    if (request.auto) { setMode('routes'); setStops([0, 1]); setAfter(''); setArriveBy(''); setAutoSearch(Date.now()); }
  }, [request]);
  const [destFilter, setDestFilter] = usePersisted('r.destFilter', '');
  useOnChange(() => { if (costRequest) setMode('cost'); }, [costRequest]);
  // After a search the form folds to one line ("ATL to LAX", "Wed, Dec 23, nonstop", Edit), so the flights come first.
  // It opens again on Edit, on an error, and when what it says no longer matches the flights below.
  const [editing, setEditing] = useState(false);
  const asked = state.query;
  const folded = !editing && (state.status === 'done' || state.status === 'loading') && Boolean(asked)
    && asked.from === from && asked.to === to && asked.depart === depart && asked.roundTrip === roundTrip;
  // Picked a destination in Anywhere: run the search once the form has the new values.
  const [autoSearch, setAutoSearch] = useState(0);
  useEffect(() => { if (autoSearch) { search({ preventDefault() {} }); window.scrollTo(0, 0); } }, [autoSearch]);

  const toggleStop = v =>
    setStops(s => (s.includes(v) ? (s.length > 1 ? s.filter(x => x !== v) : s) : [...s, v].sort()));

  const counts = useMemo(() => {
    const d = state.status === 'done' ? (direction === 'out' ? state.out : state.back) : null;
    if (!d) return null;
    const c = [0, 0, 0, 0];
    d.itineraries.forEach(it => c[Math.min(it.stops, 3)]++);
    return c;
  }, [state, direction]);

  async function search(e) {
    e.preventDefault();
    setEditing(false);
    if (from.length !== 3 || to.length !== 3) {
      setState({ status: 'error', message: 'Enter 3-letter airport codes for From and To, like ATL and LHR.' });
      return;
    }
    track('routes:search');
    setRecentRoutes(saveRecentRoute({ from, to, depart, stops: Math.max(...stops), at: Date.now() }));
    if (roundTrip && ret < depart) {
      setState({ status: 'error', message: 'The return date needs to be on or after the departure date.' });
      return;
    }
    const maxStops = settings.saver ? Math.min(1, Math.max(...stops)) : Math.max(...stops);
    const ttl = depart === todayISO() ? 30 * 60e3 : 6 * 3600e3;
    const common = {
      maxStops,
      maxHours: settings.maxHours,
      minConnect: settings.minConnect,
      maxLayover: settings.maxLayover,
      breadth: settings.breadth,
      airline,
      connect: settings.connect,
      hideDeparted: settings.hideDeparted ? '1' : '0',
      maxAgeDays: settings.maxAgeDays,
      verify: settings.verifyRoutes && !settings.saver ? '1' : '0',
    };
    // Only the outbound search is limited by "Leaving after"; the return shows the whole day.
    const leave = { ...(/^\d{2}:\d{2}$/.test(after) ? { after } : {}), ...(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}/.test(arriveBy) ? { arriveBy: arriveBy.slice(0, 16) } : {}) };
    // Searched this before on this phone: show those results at once while the fresh ones load.
    const savedOut = !roundTrip && !nearbyOn ? peekCached('/api/search', { ...common, ...leave, from, to, date: depart }, settings) : null;
    if (savedOut && Date.now() - savedOut.t >= ttl) {
      setState({
        status: 'done', out: { ...savedOut.v, itineraries: savedOut.v.itineraries.map(it => ({ ...it, dest: to })) }, back: null, alts: [],
        savedAt: savedOut.t,
        query: { from, to, depart, ret, roundTrip, maxHours: settings.maxHours, maxAgeDays: settings.maxAgeDays },
      });
    } else setState({
      status: 'loading',
      query: { from, to, depart, ret, roundTrip, maxHours: settings.maxHours, maxAgeDays: settings.maxAgeDays },
      message: maxStops >= 2
        ? 'Searching connections. Multi-stop searches can take up to a minute the first time; repeats are quicker.'
        : 'Searching routes…',
    });
    try {
      // Nearby destination airports, searched alongside the main one.
      let alts = [];
      if (nearbyOn) {
        try {
          const nb = await fetch(`/api/nearby?code=${to}&miles=${settings.nearbyMiles || 150}`).then(r => r.json());
          alts = (nb.nearby || []).slice(0, 2).map(a => a.code).filter(c => c !== from);
        } catch {}
      }
      const tag = (d, dest) => ({ ...d, itineraries: d.itineraries.map(it => ({ ...it, dest })) });
      const merge = list => list.filter(Boolean).reduce((acc, d) => ({
        ...acc,
        itineraries: [...acc.itineraries, ...d.itineraries],
        stats: { calls: (acc.stats?.calls || 0) + (d.stats?.calls || 0), cached: (acc.stats?.cached || 0) + (d.stats?.cached || 0) },
        fromPhone: acc.fromPhone && d.fromPhone,
      }));
      const [out, back, ...altRes] = await Promise.all([
        apiCached('/api/search', { ...common, ...leave, from, to, date: depart }, settings, ttl).then(d => tag(d, to)),
        roundTrip ? apiCached('/api/search', { ...common, from: to, to: from, date: ret }, settings, 6 * 3600e3).then(d => tag(d, from)) : null,
        ...alts.map(a => apiCached('/api/search', { ...common, ...leave, from, to: a, date: depart }, settings, ttl).then(d => tag(d, a)).catch(() => null)),
      ]);
      setDirection('out');
      setDestFilter('');
      setState({
        status: 'done', out: merge([out, ...altRes]), back, alts,
        query: { from, to, depart, ret, roundTrip, maxHours: settings.maxHours, maxAgeDays: settings.maxAgeDays },
      });
      // Starting prices load afterwards so results show right away.
      if (settings.hasFares) {
        const params = { from, to, date: depart, ...(roundTrip ? { ret } : {}) };
        api('/api/fares', params)
          .then(f => setState(st => (st.status === 'done' ? { ...st, fares: f } : st)))
          .catch(err => setState(st => (st.status === 'done' ? { ...st, fares: { error: err.message } } : st)));
      }
    } catch (err) {
      if (savedOut) setState(st => ({ ...st, savedAt: null, failed: err.message }));
      else setState({ status: 'error', message: err.message });
    }
  }

  const q = state.query;
  const current = state.status === 'done' ? (direction === 'out' ? state.out : state.back) : null;
  const currentQuery = q && (direction === 'out'
    ? { from: q.from, to: q.to, date: q.depart, maxHours: q.maxHours, maxAgeDays: q.maxAgeDays }
    : { from: q.to, to: q.from, date: q.ret, maxHours: q.maxHours, maxAgeDays: q.maxAgeDays });

  return (
    <>
      <div className="segmented mode-switch" role="tablist">
        <button type="button" role="tab" aria-selected={mode === 'routes'} onClick={() => setMode('routes')}>Routes</button>
        <button type="button" role="tab" aria-selected={mode === 'anywhere'} onClick={() => setMode('anywhere')}>Anywhere</button>
        <button type="button" role="tab" aria-selected={mode === 'cost'} onClick={() => setMode('cost')}>Non-rev cost</button>
        <button type="button" role="tab" aria-selected={mode === 'loads'} onClick={() => setMode('loads')}>Shared loads</button>
      </div>
      {mode === 'cost' ? <CostView settings={settings} request={costRequest} />
      : mode === 'anywhere' ? <AnywhereView settings={settings} onPick={p => { setFrom(p.from); setTo(p.to); setDepart(p.date); setRoundTrip(false); setStops([0]); setMode('routes'); setAutoSearch(Date.now()); }} />
      : mode === 'loads' ? <LoadsBoard settings={settings} onPrefillRequest={onPrefillRequest} /> : <>
      {folded && (
        <button type="button" className="rt-fold" aria-expanded="false" data-haptic onClick={() => setEditing(true)}>
          <span>
            <b>{from} to {to}</b>
            <small>{[dayLabel(depart), roundTrip && `back ${onDay(ret).replace(/^on /, '')}`, Math.max(...stops) ? `up to ${Math.max(...stops) === 3 ? '3+ stops' : stopsLabel(Math.max(...stops))}` : 'nonstop',
              after && `after ${tm(after)}`, arriveBy && `there by ${onDay(arriveBy.slice(0, 10)).replace(/^on /, '')}, ${tm(arriveBy.slice(11, 16))}`,
              nearbyOn && 'airports nearby too', airline !== (settings.homeAirline || '') && (airline ? airlineName(airline) : 'any airline')].filter(Boolean).join(', ')}</small>
          </span>
          <i>Edit</i>
        </button>
      )}
      <form className="panel" onSubmit={search} hidden={folded}>
        <div className="pair">
          <CodeField kind="airport" label="From" value={from} onChange={setFrom} placeholder="ATL" />
          <button type="button" className="swap" aria-label="Swap From and To"
            onClick={() => { setFrom(to); setTo(from); }}>
            <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
              <path d="M7 4 3 8l4 4" /><path d="M3 8h14" /><path d="m17 20 4-4-4-4" /><path d="M21 16H7" />
            </svg>
          </button>
          <CodeField kind="airport" label="To" value={to} onChange={setTo} placeholder="LHR" />
        </div>

        <div className="row rt-when">
          <label className="field">
            <span>Date</span>
            <DateBox must value={depart} onChange={setDepart} />
          </label>
          <div className="field">
            <span id="stops-label">Stops</span>
            <div className="segmented rt-stops" role="radiogroup" aria-labelledby="stops-label">
              {[[0, 'Nonstop'], [1, '1'], [2, '2'], [3, '3+']].map(([v, l]) => (
                <button type="button" key={v} role="radio" aria-selected={Math.max(...stops) === v} aria-checked={Math.max(...stops) === v}
                  onClick={() => setStops(Array.from({ length: v + 1 }, (_, i) => i))}>{l}</button>
              ))}
            </div>
          </div>
        </div>
        <details className="rt-more" open={moreOpen} onToggle={e => setMoreOpen(e.currentTarget.open)}>
          <summary>More options{(roundTrip || nearbyOn || after || arriveBy || sort !== 'depart') ? ' · some on' : ''}</summary>
        <label className="check">
          <input type="checkbox" checked={roundTrip} onChange={e => setRoundTrip(e.target.checked)} />
          Round trip
        </label>
        <label className="check">
          <input type="checkbox" checked={nearbyOn} onChange={e => setNearbyOn(e.target.checked)} />
          Also try airports near {to || 'the destination'}
        </label>

        <div className="row single">
          <label className="field">
            <span>Leaving after</span>
            <input type="time" value={after} onChange={e => setAfter(e.target.value)} aria-describedby="after-hint" />
          </label>
        </div>
        <p className="hint" id="after-hint">
          {after ? <>Only flights leaving {from || 'the first airport'} at {new Date(`2000-01-01T${after}:00`).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit', hour12: !window.__wp24 })} or later. <button type="button" className="link" onClick={() => setAfter('')}>Any time</button></>
            : 'Leave the time empty to see the whole day.'}
        </p>
        <div className="row single">
          <label className="field">
            <span>Arriving by</span>
            <DateBox time empty="Any time" value={arriveBy} min={`${depart}T00:00`} onChange={setArriveBy} aria-describedby="by-hint" />
          </label>
        </div>
        <p className="hint" id="by-hint">
          {arriveBy ? <>Only trips that land{to ? ` in ${to}` : ''} by {new Date(arriveBy).toLocaleString([], { weekday: 'short', month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit', hour12: !window.__wp24 })}, local time there. <button type="button" className="link" onClick={() => setArriveBy('')}>Any time</button></>
            : 'Leave it empty for any arrival time. Overnight flights land the next day, so pick the date too.'}
        </p>
        {roundTrip && (
          <div className="row single">
            <label className="field">
              <span>Returning</span>
              <DateBox must value={ret} min={depart} onChange={setRet} />
            </label>
          </div>
        )}

        <div className="block">
          <p className="hint">
            {settings.saver ? 'Saving requests: searches stop at 1 stop and skip schedule checks. ' : ''}
            3+ searches up to 3 connections, {settings.maxHours} hours max.{' '}
            {settings.connect === 'airline' ? 'Connections stay on one airline.'
              : settings.connect === 'alliance' ? 'Connections stay within one alliance and its partners.'
              : 'Connections can mix any airlines.'}
          </p>
        </div>

        <div className="row">
          <AirlinePicker label="Airline" value={airline} onChange={setAirline} />
          <label className="field">
            <span>Sort by</span>
            <select value={sort} onChange={e => setSort(e.target.value)}>
              <option value="depart">Earliest</option>
              <option value="best">Best chance</option>
              <option value="duration">Shortest</option>
              <option value="stops">Fewest stops</option>
            </select>
          </label>
        </div>
        </details>

        <button className="primary" type="submit" disabled={state.status === 'loading' || !settings.hasAirLabs}>
          {state.status === 'loading' ? 'Searching…' : 'Search flights'}
        </button>
      </form>
      {state.status !== 'done' && state.status !== 'loading' && usual.length > 0 && (
        <UsualRoutes list={usual} onPick={r => {
          setFrom(r.from); setTo(r.to); setDepart(r.date);
          setStops(Array.from({ length: (r.stops || 0) + 1 }, (_, i) => i)); setRoundTrip(false); setAutoSearch(Date.now());
        }} />
      )}

      {state.status === 'loading' && <Loading text={state.message} />}
      {state.status === 'error' && <div className="error" role="alert">{state.message}</div>}

      {state.status === 'done' && (
        <section aria-live="polite">
          {state.failed ? <p className="saved-note warn-text">Showing results this phone saved earlier. Couldn't update: {state.failed}</p>
            : <SavedNote at={state.savedAt} />}
          {q.roundTrip && (
            <div className="segmented" role="tablist">
              <button role="tab" aria-selected={direction === 'out'} onClick={() => setDirection('out')}>
                {q.from} to {q.to}, {dayLabel(q.depart)}
              </button>
              <button role="tab" aria-selected={direction === 'back'} onClick={() => setDirection('back')}>
                {q.to} to {q.from}, {dayLabel(q.ret)}
              </button>
            </div>
          )}
          {/* The folded form, or the switch between the way there and back, says it already. */}
          <div className={folded || q.roundTrip ? 'sr-only' : 'results-head'}>
            <h2>{currentQuery.from} to {currentQuery.to}</h2>
            <span className="meta-line">{dayLabel(currentQuery.date)}</span>
          </div>
          <FareBanner fares={state.fares} settings={settings} />
          {(() => {
            const better = betterDays(currentQuery.date);
            const here = dateScore(currentQuery.date);
            if (!better.length) return null;
            return (
              <p className="meta-line better">
                {dayLabel(currentQuery.date)} looks {LEVEL_LABEL[level(here.score)].toLowerCase()} for standby
                {here.reasons.filter(r => !r.good).length ? ` (${here.reasons.filter(r => !r.good).map(r => r.text).join(', ')})` : ''}.
                {' '}Easier nearby: {better.map((b, i) => (
                  <React.Fragment key={b.date}>
                    {i ? ', ' : ''}
                    <button type="button" className="link" onClick={() => { setDepart(b.date); setAutoSearch(Date.now()); }}>{dayLabel(b.date)}</button>
                  </React.Fragment>
                ))}.
              </p>
            );
          })()}
          {direction === 'out' && state.alts?.length > 0 && (
            <div className="chips" role="group" aria-label="Destination airport">
              {['', q.to, ...state.alts].map(c => (
                <button type="button" key={c || 'all'} className="chip" aria-pressed={destFilter === c}
                  onClick={() => setDestFilter(c)}>
                  {c ? `${c} ${current.itineraries.filter(i => i.dest === c).length}` : 'All airports'}
                </button>
              ))}
            </div>
          )}
          <ResultList settings={settings} key={direction + current.stats?.ms} data={current} stops={stops} sort={sort} query={currentQuery} onOpenFlight={onOpenFlight} onLoads={onLoads}
            destFilter={direction === 'out' ? destFilter : ''} fares={direction === 'out' ? state.fares : null}
            onAddPlan={onAddPlan} inPlan={inPlan} />
        </section>
      )}
      </>}
    </>
  );
}

/* ---------- airline departures ---------- */
function statusText(live, arriving) {
  if (!live) return null;
  if (live.status === 'cancelled') return { text: 'Cancelled', cls: 'warn-text' };
  if (live.actual) return { text: `${arriving ? 'Landed' : 'Departed'} ${tm(live.actual)}`, cls: 'ok-text' };
  if (live.delayed) return { text: `Delayed ${fmtDur(live.delayed)}${live.estimated ? `, est. ${tm(live.estimated)}` : ''}`, cls: 'warn-text' };
  if (live.status === 'active') return { text: 'In the air', cls: 'ok-text' };
  if (live.status === 'landed') return { text: 'Landed', cls: 'ok-text' };
  return { text: 'On time', cls: 'ok-text' };
}

// One status for a board row, with colours: green on time / early / departed on time,
// amber a little late, red cancelled, diverted or an hour+ late, blue in the air, grey scheduled.
function boardStatus(f, arriving) {
  const lv = f.live || {};
  const s = String(lv.status || '').toLowerCase();
  const d = lv.delayed || 0;
  const late = d >= 60 ? 'bad' : d >= 15 ? 'warn' : 'ok';
  if (s.startsWith('cancel')) return { label: 'Cancelled', tone: 'bad' };
  if (s === 'diverted') return { label: 'Diverted', tone: 'bad' };
  if (lv.actual) {
    const word = arriving ? 'Landed' : 'Departed';
    return d >= 15 ? { label: `${word} ${tm(lv.actual)} · ${fmtDur(d)} late`, tone: late } : { label: `${word} ${tm(lv.actual)}`, tone: 'ok' };
  }
  if (s === 'landed') return { label: 'Landed', tone: 'ok' };
  if (s === 'active') return d >= 15 ? { label: `In the air · ${fmtDur(d)} late`, tone: late } : { label: 'In the air', tone: 'info' };
  const sched = arriving ? f.arrTime : f.depTime;
  if (lv.estimated && sched) {
    const m = v => Number(v.slice(0, 2)) * 60 + Number(v.slice(3, 5));
    let diff = m(lv.estimated) - m(sched);
    if (diff < -720) diff += 1440;
    if (diff > 720) diff -= 1440;
    if (diff >= 15) return { label: `Delayed ${fmtDur(diff)}`, tone: diff >= 60 ? 'bad' : 'warn' };
    if (diff <= -5) return { label: `${fmtDur(-diff)} early`, tone: 'ok' };
  }
  if (d >= 15) return { label: `Delayed ${fmtDur(d)}`, tone: late };
  const abs = arriving ? f.arrAbs : f.depAbs;
  if (abs && abs - Date.now() < 3 * 3600e3) return { label: 'On time', tone: 'ok' };
  return { label: 'Scheduled', tone: 'muted' };
}

const TIME_WINDOWS = [
  ['All day', '', ''],
  ['Morning', '05:00', '11:59'],
  ['Afternoon', '12:00', '16:59'],
  ['Evening', '17:00', '20:59'],
  ['Night', '21:00', '04:59'],
];

// Departures (dir 'dep') or arrivals (dir 'arr') at one airport, same layout.
// ask { dir, n }: open with today's board at the home airport, straight away.
function DeparturesTab({ settings, onOpenFlight, onLoads, onExplore, ask, dir = 'dep' }) {
  const arriving = dir === 'arr';
  const P = arriving ? 'a.' : 'd.';
  const word = arriving ? 'arrival' : 'departure';
  const timeOf = x => (arriving ? x.arrTime : x.depTime);
  const otherOf = x => (arriving ? x.dep : x.arr);
  const marks = React.useContext(MarksContext);
  const seen = useSeen();
  const feed = useLoadsFeed();
  const [airport, setAirport] = usePersisted(P + 'airport', settings.homeAirport || 'ATL');
  const [airline, setAirline] = usePersisted(P + 'airline', settings.homeAirline || 'DL');
  const [date, setDate] = usePersisted(P + 'date', todayISO());
  const [filter, setFilter] = usePersisted(P + 'filter', '');
  const [after, setAfter] = usePersisted(P + 'after', '');
  const [before, setBefore] = usePersisted(P + 'before', '');
  const [state, setState] = usePersisted(P + 'state', { status: 'idle' });
  const [view, setView] = usePersisted(P + 'view', 'time');
  const [showEarlier, setShowEarlier] = useState(false);

  async function load(e, want) {
    if (e) e.preventDefault();
    const q = want || { airport, airline, date, after, before };
    if (q.airport.length !== 3) {
      setState({ status: 'error', message: 'Enter a 3-letter airport code, like ATL.' });
      return;
    }
    setState({ status: 'loading' });
    track(arriving ? 'board:arr' : 'board:dep');
    try {
      const data = await apiCached(arriving ? '/api/arrivals' : '/api/departures', { ...q, maxAgeDays: settings.maxAgeDays }, settings, 10 * 60e3);
      setState({ status: 'done', data, query: q });
      setShowEarlier(false);
    } catch (err) {
      setState({ status: 'error', message: err.message });
    }
  }
  useOnChange(() => {
    if (!ask || ask.dir !== dir || !settings.homeAirport) return;
    const q = { airport: settings.homeAirport, airline: settings.homeAirline || '', date: todayISO(), after: '', before: '' };
    setAirport(q.airport); setAirline(q.airline); setDate(q.date); setAfter(''); setBefore(''); setFilter('');
    load(null, q);
  }, [ask]);

  const groups = useMemo(() => {
    if (state.status !== 'done') return [];
    const f = filter.trim().toUpperCase();
    const { after: a, before: b } = state.query;
    const inWindow = t => {
      if (!t || (!a && !b)) return true;
      if (a && b && b < a) return t >= a || t <= b; // overnight window
      return (!a || t >= a) && (!b || t <= b);
    };
    const dayOf = x => (arriving ? x.arrDate : x.depDate) || q0.date;
    const q0 = state.query;
    const seenKey = new Set();
    const rows = state.data.flights
      // Last night's late flights (e.g. a 22:00 that left at 00:15) belong to yesterday's board.
      .filter(x => dayOf(x) >= q0.date)
      .filter(x => { const k = `${x.flight}|${dayOf(x)}|${timeOf(x)}`; if (seenKey.has(k)) return false; seenKey.add(k); return true; })
      .filter(x => timeOf(x) && inWindow(timeOf(x)) &&
        (!f || otherOf(x).includes(f) || x.flight.replace(/\s/g, '').includes(f.replace(/\s/g, ''))))
      .sort((x, y) => (dayOf(x) + timeOf(x)).localeCompare(dayOf(y) + timeOf(y)) || x.flight.localeCompare(y.flight));
    const map = new Map();
    rows.forEach(r => {
      const k = `${dayOf(r)}|${timeOf(r).slice(0, 2)}`;
      if (!map.has(k)) map.set(k, []);
      map.get(k).push(r);
    });
    return [...map.entries()];
  }, [state, filter]);

  // Today: start from now. Flights that already left (more than 15 minutes ago) fold away.
  const whenOf = x => {
    const abs = arriving ? x.arrAbs : x.depAbs;
    const d = (x.live && x.live.delayed) || 0;
    return abs ? abs + d * 60000 : null;
  };
  const isPast = x => {
    const t = whenOf(x);
    return t != null && t < Date.now() - 15 * 60e3;
  };
  const allRows = groups.flatMap(([, r]) => r);
  const pastCount = allRows.filter(isPast).length;
  const hidePast = !showEarlier && pastCount > 0 && pastCount < allRows.length;
  const shownGroups = hidePast
    ? groups.map(([k, r]) => [k, r.filter(x => !isPast(x))]).filter(([, r]) => r.length)
    : groups;

  const total = state.status === 'done' ? state.data.flights.length : 0;
  const shownCount = shownGroups.reduce((n, [, rows]) => n + rows.length, 0);
  const setWindow = (a, b) => { setAfter(a); setBefore(b); };
  const isWindow = (a, b) => after === a && before === b;
  const q = state.query;

  return (
    <>
      <form className="panel" onSubmit={load}>
        <div className="row">
          <CodeField kind="airport" label="Airport" value={airport} onChange={setAirport} placeholder="ATL" />
          <AirlinePicker label="Airline" value={airline} onChange={setAirline} emptyLabel="All airlines" />
        </div>
        <div className="row single">
          <label className="field">
            <span>Date</span>
            <DateBox must value={date} onChange={setDate} />
          </label>
        </div>
        <div className="block">
          <span className="lbl" id={`time-label-${dir}`}>{arriving ? 'Arrival time' : 'Departure time'}</span>
          <div className="chips" role="group" aria-labelledby={`time-label-${dir}`}>
            {TIME_WINDOWS.map(([label, a, b]) => (
              <button type="button" key={label} className="chip" aria-pressed={isWindow(a, b)}
                onClick={() => setWindow(a, b)}>{label}</button>
            ))}
          </div>
        </div>
        <div className="row">
          <label className="field">
            <span>{arriving ? 'Arriving after' : 'Leaving after'}</span>
            <input type="time" value={after} onChange={e => setAfter(e.target.value)} />
          </label>
          <label className="field">
            <span>{arriving ? 'Arriving before' : 'Leaving before'}</span>
            <input type="time" value={before} onChange={e => setBefore(e.target.value)} />
          </label>
        </div>
        <p className="hint">
          {settings.hasAdb && window.__wpAdmin
            ? 'Times are local to the airport. Each 12 hours of the window uses one AeroDataBox request.'
            : 'Times are local to the airport.'}
        </p>
        <button className="primary" type="submit"
          disabled={state.status === 'loading' || (!settings.hasAirLabs && !settings.hasAdb)}>
          {state.status === 'loading' ? 'Loading…' : arriving ? 'Show arrivals' : 'Show departures'}
        </button>
      </form>

      {state.status === 'loading' && <Loading text={`Loading the ${word} schedule…`} />}
      {state.status === 'error' && <div className="error" role="alert">{state.message}</div>}

      {state.status === 'done' && (
        <section aria-live="polite">
          <div className="results-head">
            <h2>{q.airline ? airlineName(q.airline) : 'All airlines'} {arriving ? 'into' : 'from'} {q.airport}</h2>
            <span className="meta-line">
              {dayLabel(q.date)}{(q.after || q.before) && `, ${tm(q.after || '00:00')} to ${tm(q.before || '23:59')}`}
            </span>
          </div>
          <p className="meta-line">
            Tap a flight for details. {total} scheduled {word}{total === 1 ? '' : 's'}
            {state.data.live ? ', with live status for today' : ''}
          </p>
          {!window.__wpAdmin ? null : state.data.provider === 'AeroDataBox' ? (
            <p className="meta-line">
              {state.data.fromPhone ? 'Saved on this phone, no requests used' : <>From AeroDataBox: {state.data.stats.adb || 0} new request{state.data.stats.adb === 1 ? '' : 's'}</>}
              {state.data.stats.cached ? ', from cache' : ''}
              {(() => {
                // Where gates came from, so "Gate TBD" everywhere can be told apart from a problem.
                const g = state.data.gateInfo;
                if (!g || g.notToday) return null;
                if (g.error) return `. Gates: couldn't check AirLabs (${g.error}).`;
                if (g.rows == null) return g.had ? `. Gates for ${g.had} flights.` : null;
                return `. Gates: ${g.had + g.added} of ${state.data.flights.length} flights (AirLabs had ${g.withGate} gates in ${g.rows} rows).`;
              })()}
            </p>
          ) : (
            <Stats stats={state.data.stats} fromPhone={state.data.fromPhone} />
          )}
          {state.data.staleSkipped > 0 && (
            <p className="meta-line">
              Hid {state.data.staleSkipped} flight{state.data.staleSkipped === 1 ? '' : 's'} whose timetable
              hasn't been updated in {settings.maxAgeDays}+ days.
            </p>
          )}
          {(state.data.freeCap || state.data.truncated) && !window.__wpAdmin && (
            <div className="error" role="alert">Some {word}s may be missing from this list.</div>
          )}
          {state.data.freeCap && window.__wpAdmin && (
            <div className="error" role="alert">
              AirLabs' free plan only returns 50 flights per search, so this list is incomplete.
              Add a free AeroDataBox key in Settings to see every {word}.
            </div>
          )}
          {state.data.truncated && !state.data.freeCap && window.__wpAdmin && (
            <div className="error" role="alert">
              AirLabs stopped sending results partway through
              {state.data.reachedDest ? ` (destinations up to ${state.data.reachedDest})` : ''}, so some
              flights are missing. Add an AeroDataBox key in Settings to see every {word}.
            </div>
          )}
          {total > 0 && (
            <div className="panel filters">
              <label className="field">
                <span>Filter by {arriving ? 'origin' : 'destination'} or flight</span>
                <input value={filter} autoCapitalize="characters" autoCorrect="off" spellCheck="false"
                  placeholder="e.g. LAX or DL1234" onChange={e => setFilter(e.target.value)} />
              </label>
              <p className="hint">
                Showing {shownCount} of {total}.{' '}
                {filter && (
                  <button type="button" className="link" onClick={() => setFilter('')}>Clear filter</button>
                )}
              </p>
            </div>
          )}
          {total > 0 && !arriving && (
            <div className="segmented" role="tablist">
              <button role="tab" aria-selected={view === 'time'} onClick={() => setView('time')}>By time</button>
              <button role="tab" aria-selected={view === 'dest'} onClick={() => setView('dest')}>By destination</button>
            </div>
          )}
          {(view === 'time' || arriving) && pastCount > 0 && pastCount < allRows.length && (
            <button type="button" className="ex-yearly earlier-btn" onClick={() => setShowEarlier(v => !v)}>
              <span>{showEarlier
                ? `Hide the ${pastCount} flight${pastCount === 1 ? '' : 's'} that already ${arriving ? 'landed' : 'left'}`
                : `Show ${pastCount} earlier flight${pastCount === 1 ? '' : 's'} (already ${arriving ? 'landed' : 'left'})`}</span>
              <span className="seg-chev" aria-hidden="true">{showEarlier ? '⌃' : '⌄'}</span>
            </button>
          )}
          {view === 'dest' && total > 0 && !arriving && (
            <Destinations flights={groups.flatMap(([, r]) => r)} from={q.airport} date={q.date} onExplore={onExplore} />
          )}
          {total > 0 && shownCount === 0 && (
            <div className="empty">No {word}s match these filters.</div>
          )}
          {total === 0 && (
            <div className="empty">
              No {q.airline ? airlineName(q.airline) + ' ' : ''}{word}s {arriving ? 'into' : 'from'} {q.airport} are scheduled {onDay(q.date)}. Check the airport code, or choose All airlines to see every carrier.
            </div>
          )}
          {(view === 'time' || arriving) && shownGroups.map(([key, rows]) => (
            <div key={key}>
              <h3 className="hour">
                {key.split('|')[0] !== q.date && <small>{dayLabel(key.split('|')[0])} </small>}{tm(`${key.split('|')[1]}:00`)}
              </h3>
              {rows.map(f => {
                const st = statusText(f.live, arriving);
                // The flight as a trip segment: arrivals left their origin, maybe the day before.
                const seg = arriving
                  ? { flight: f.flight, airline: f.airline, dep: f.dep, arr: q.airport, date: f.depDate || q.date, time: f.depTime,
                    arrTime: f.arrTime, depAbs: f.depAbs, arrAbs: f.arrAbs, aircraft: f.aircraft }
                  : { flight: f.flight, airline: f.airline, dep: q.airport, arr: f.arr, date: q.date, time: f.depTime,
                    arrTime: f.arrTime, depAbs: f.depAbs, aircraft: f.aircraft };
                return (
                  <div className="dep-item" key={f.flight + timeOf(f)} id={legKey(f.flight, seg.date)}>
                  <button type="button" className="dep-row"
                    onClick={() => onOpenFlight(f.flight, seg.date, seg)}>
                    {(() => {
                      const best = f.live && (f.live.actual || f.live.estimated);
                      const tone = timeTone(best, timeOf(f), f.live && f.live.delayed != null ? f.live.delayed : null);
                      return (
                        <div className="dep-time">
                          {best && best !== timeOf(f) ? (
                            <><span className={tone}>{tmSmall(best)}</span><s className="was">{tm(timeOf(f))}</s></>
                          ) : <span className={best ? tone : ''}>{tmSmall(timeOf(f))}</span>}
                        </div>
                      );
                    })()}
                    <div>
                      <div className="dep-dest"><AirlineLogo code={f.airline} size={22} /> {arriving && <span className="dep-from">from</span>}{otherOf(f)}</div>
                      {/* Wraps between parts (a plane name moves down whole), never inside "Boeing 737-900". */}
                      <div className="dep-sub">
                        <DotLine parts={[
                          `${f.flight}${!q.airline && AIRLINE_NAMES[f.airline] ? ` ${airlineName(f.airline)}` : ''}`,
                          f.aircraft,
                          f.codeshareOf && `Operated as ${f.codeshareOf}`,
                          f.alsoSoldAs?.length > 0 && `Also ${f.alsoSoldAs.slice(0, 2).join(', ')}`,
                        ]} />
                      </div>
                      {f.live && <div className="dep-status"><StatusPill small st={boardStatus(f, arriving)} /></div>}
                      {/* One line: terminal, gate (TBD until it's posted, for today) and the standby estimate. */}
                      <div className="dep-tags">
                        {(() => {
                          const gate = f.live && f.live.gate;
                          const term = arriving ? f.arrTerminal : f.depTerminal;
                          const today = q.date === todayISO() && !isPast(f) && !String(f.live?.status || '').startsWith('cancel');
                          return (
                            <>
                              {term && <span className="gate-chip small"><i>Term</i> {term}</span>}
                              {gate ? <span className="gate-chip gate small"><i>Gate</i> {gate}</span>
                                : today && <span className="gate-chip gate tbd small"><i>Gate</i> TBD</span>}
                            </>
                          );
                        })()}
                        {seatsFor(seg, seen, feed) ? <SeatPill seg={seg} seats={seatsFor(seg, seen, feed)} time={false} /> : f.depTime && (
                          <OddsTag odds={legOdds({ depDate: seg.date, depTime: f.depTime, aircraft: f.aircraft },
                            { freq: state.data.flights.filter(x => otherOf(x) === otherOf(f)).length })} compact />
                        )}
                        {arriving && f.live?.baggage && <span className="gate-chip small"><i>Bags</i> {f.live.baggage}</span>}
                      </div>
                    </div>
                    <div className="dep-right">
                      {arriving ? (
                        <div className="arrive">
                          {f.depTime ? <><small>left </small>{tm(f.depTime)}</> : '—'}{f.depDays > 0 && <sup>−{f.depDays}</sup>}
                        </div>
                      ) : (
                        <div className="arrive">
                          {tm(f.arrTime)}{f.arrUtc === true && ' UTC'}{f.arrDays > 0 && <sup>+{f.arrDays}</sup>}
                        </div>
                      )}
                      {f.duration ? fmtDur(f.duration) : ''}
                    </div>
                  </button>
                  <div className="dep-loads">
                    <LoadsButton flight={f.flight} date={seg.date} onLoads={() => onLoads({ segments: [seg] })} />
                    {marks[`${f.flight}|${seg.date}`]?.checked && <span className="ok-text">Checked</span>}
                    <RatingTag mark={marks[`${f.flight}|${seg.date}`]} />
                  </div>
                  </div>
                );
              })}
            </div>
          ))}
        </section>
      )}
    </>
  );
}

/* ---------- flight details ---------- */
const STATUS = {
  scheduled: 'Scheduled', active: 'In the air', 'en-route': 'In the air', landed: 'Landed',
  cancelled: 'Cancelled', diverted: 'Diverted', incident: 'Incident',
};
const CAT_HINT = {
  VFR: 'Good visibility',
  MVFR: 'Somewhat reduced visibility or low clouds',
  IFR: 'Low clouds or poor visibility',
  LIFR: 'Very low clouds or very poor visibility',
};

function fmtWind(dir, kt, gust, variable) {
  if (kt == null) return null;
  if (kt === 0) return 'Calm';
  const from = variable ? 'Variable' : dir != null ? `${pad(dir).padStart(3, '0')}°` : '';
  return `${from} at ${kt} kt${gust ? `, gusts ${gust}` : ''}`.trim();
}
function fmtClouds(clouds) {
  if (!clouds || !clouds.length) return null;
  return clouds.map(c => (c.base != null ? `${c.cover} ${c.base.toLocaleString()} ft` : c.cover)).join(', ');
}
const fmtTime = p => (p ? p.time : null);
// Clock style (Settings → Appearance → Time format): "13:05" → "1:05 PM" unless 24-hour is chosen.
// Times stay "HH:MM" everywhere in the data; this is only for showing them.
// Waypoint's own "Are you sure?" box, used instead of the browser's (which looks different on every phone and
// shows the site's address). askConfirm(message, { ok, danger }) → Promise<boolean>. The button says what will
// happen ("Delete", "Remove", "Sign out"), red when it can't be undone; tapping outside or Cancel says no.
let confirmHost = null;
function askConfirm(message, opts = {}) {
  if (!confirmHost) return Promise.resolve(window.confirm(message));
  return new Promise(resolve => confirmHost({ message, ...opts, resolve }));
}
const confirmVerb = m => {
  const v = (String(m).match(/^(Delete|Remove|Sign out|Sign \S+ out|Revoke|Clear|Reset|Put every)/) || [])[1] || '';
  if (/^Sign/.test(v)) return { ok: 'Sign out', danger: true };
  if (v === 'Put every') return { ok: 'Reset', danger: true };
  return v ? { ok: v, danger: v !== 'Reset' } : { ok: 'OK', danger: false };
};
// Escape (a keyboard on a computer or iPad) closes only the sheet, menu or question on top: a confirmation
// over a sheet closes just the confirmation. Every layer that can be closed calls useEscape(onClose, open).
const escapeStack = [];
window.addEventListener('keydown', e => {
  if (e.key !== 'Escape' || e.defaultPrevented || !escapeStack.length) return;
  const top = escapeStack[escapeStack.length - 1];
  if (top.current) { e.preventDefault(); top.current(); }
});
// The same layers take the focus: VoiceOver and keyboards move into the sheet that opened (unless it already put the
// cursor in one of its boxes), and back to the button that opened it when it closes.
const TYPED_IN = /^(INPUT|TEXTAREA|SELECT)$/;
function useLayerFocus(open) {
  useEffect(() => {
    if (!open) return undefined;
    const from = document.activeElement;
    const t = setTimeout(() => {
      const all = document.querySelectorAll('[role="dialog"]:not([data-seen]), [role="alertdialog"]:not([data-seen])');
      const d = all[all.length - 1];
      if (!d) return;
      d.setAttribute('data-seen', '');
      if (d.contains(document.activeElement)) return;
      d.tabIndex = -1;
      d.focus({ preventScroll: true });
    }, 60);
    return () => {
      clearTimeout(t);
      const now = document.activeElement;
      if (from && from !== document.body && from.isConnected && !TYPED_IN.test(from.tagName) && (!now || now === document.body)) from.focus({ preventScroll: true });
      // The button that asked can go with what it deleted: then the sheet underneath, not the top of the page.
      setTimeout(() => {
        if (document.activeElement && document.activeElement !== document.body) return;
        const under = [...document.querySelectorAll('[role="dialog"]')].pop();
        if (under) { under.tabIndex = -1; under.focus({ preventScroll: true }); }
      }, 300);
    };
  }, [open]);
}
function useEscape(onClose, open = true) {
  const ref = React.useRef(onClose);
  ref.current = onClose;
  useLayerFocus(open);
  useEffect(() => {
    if (!open) return undefined;
    escapeStack.push(ref);
    return () => { const i = escapeStack.lastIndexOf(ref); if (i >= 0) escapeStack.splice(i, 1); };
  }, [open]);
}

// A short list of choices that slides up from the bottom (Waypoint's own, like iPhone's action sheets).
// askActions(title, [{ label, danger, run }]) runs the one picked; tapping outside or Cancel does nothing.
let actionsHost = null;
function askActions(title, actions) {
  const list = actions.filter(Boolean);
  if (!actionsHost || !list.length) return;
  actionsHost({ title, actions: list });
}
function ActionsHost() {
  const [q, setQ] = useState(null);
  useEffect(() => { actionsHost = x => setQ(x); return () => { actionsHost = null; }; }, []);
  useEscape(() => setQ(null), Boolean(q));
  if (!q) return null;
  return (
    <div className="ask-backdrop" onClick={() => setQ(null)}>
      <div className="ask-box ask-menu" role="dialog" aria-modal="true" aria-label={q.title} onClick={e => e.stopPropagation()}>
        {q.title && <p className="ask-menu-title">{q.title}</p>}
        {q.actions.map((a, i) => (
          <button type="button" key={i} className={a.danger ? 'ask-item danger' : 'ask-item'} disabled={a.disabled} data-haptic
            onClick={() => { setQ(null); a.run && a.run(); }}>{a.label}</button>
        ))}
        <button type="button" className="ask-cancel ask-item-cancel" onClick={() => setQ(null)}>Cancel</button>
      </div>
    </div>
  );
}
// Press and hold (about half a second) on touch screens, or right-click with a mouse.
function Hold({ onHold, className, children }) {
  const h = useLongPress(() => onHold && onHold());
  return <div className={className} {...(onHold ? h : {})}>{children}</div>;
}
// Countdowns ("Lands in 1h 15m", "Leaves in 42m", progress bars, status pills) work from the times already on
// the phone, so keeping them current costs no lookups. One shared clock redraws every component that shows
// one: every 15 seconds, and straight away when the page comes back (a phone pauses timers in the background,
// which used to leave the old countdown up for up to a minute).
const clockSubs = new Set();
let clockTimer = null;
function clockPing() { clockSubs.forEach(f => f(Date.now())); }
function clockBack() { if (document.visibilityState === 'visible') clockPing(); }
function useLiveClock() {
  const [, set] = useState(0);
  useEffect(() => {
    clockSubs.add(set);
    if (!clockTimer) {
      clockTimer = setInterval(clockPing, 15000);
      document.addEventListener('visibilitychange', clockBack);
      window.addEventListener('pageshow', clockBack);
      window.addEventListener('focus', clockBack);
    }
    return () => {
      clockSubs.delete(set);
      if (!clockSubs.size) {
        clearInterval(clockTimer); clockTimer = null;
        document.removeEventListener('visibilitychange', clockBack);
        window.removeEventListener('pageshow', clockBack);
        window.removeEventListener('focus', clockBack);
      }
    };
  }, []);
}

// Press-and-hold. On a phone it has to tell a hold apart from scrolling: a finger that lands to stop the page
// gliding, or that drifts a little as the page starts to move, must never open the menu. So a hold only
// counts when the page hasn't scrolled for a moment before the finger landed, the finger stays within a few
// pixels, nothing scrolls while it's down, and it lasts 600 ms.
let lastScrollAt = 0;
if (typeof document !== 'undefined') {
  document.addEventListener('scroll', () => { lastScrollAt = Date.now(); }, { capture: true, passive: true });
}
function useLongPress(cb) {
  const t = React.useRef(null);
  const fired = React.useRef(false);
  const at = React.useRef(null);
  const cancel = () => { clearTimeout(t.current); t.current = null; at.current = null; };
  const start = e => {
    fired.current = false;
    cancel();
    if (e.touches && e.touches.length > 1) return;
    const now = Date.now();
    if (now - lastScrollAt < 700) return; // this touch is stopping a scroll, not a hold
    const p = e.touches ? e.touches[0] : e;
    at.current = { x: p.clientX, y: p.clientY, since: now };
    t.current = setTimeout(() => {
      const a = at.current;
      cancel();
      if (!a || lastScrollAt >= a.since) return; // the page moved while the finger was down
      fired.current = true; haptic(); cb();
    }, 600);
  };
  return {
    onTouchStart: start,
    onTouchMove: e => {
      const p = e.touches[0], a = at.current;
      if (a && (Math.abs(p.clientX - a.x) > 6 || Math.abs(p.clientY - a.y) > 6)) cancel();
    },
    onTouchEnd: cancel,
    onTouchCancel: cancel,
    onContextMenu: e => {
      e.preventDefault();
      // Phones that also send this on a hold: the timer above already decided.
      if (e.nativeEvent?.pointerType === 'touch' || at.current || fired.current || Date.now() - lastScrollAt < 700) return;
      cancel(); fired.current = true; cb();
    },
    // Swallow the tap that ends a long press so it doesn't also open the flight.
    onClickCapture: e => { if (fired.current) { e.stopPropagation(); e.preventDefault(); fired.current = false; } },
  };
}

/* ---------- the short message above the dock ----------
 * toast: words, or { text, undo, back }: then an Undo button too, a little longer on screen, and it waits while a finger,
 * the pointer or the keyboard is on it. On the page itself (a portal), so it also shows over an open sheet; the box
 * around it is always there, since a screen reader only speaks what changes inside one it already knows. */
function Toast({ toast, onDone }) {
  const [held, setHeld] = useState(false);
  const { text, undo, back } = toast && typeof toast === 'object' ? toast : { text: toast };
  useEffect(() => { setHeld(false); }, [toast]);
  useEffect(() => {
    if (!text || held) return undefined;
    const t = setTimeout(() => onDone(''), undo ? 7000 : 5000);
    return () => clearTimeout(t);
  }, [toast, held]);
  const hold = undo ? { onPointerEnter: () => setHeld(true), onPointerLeave: () => setHeld(false), onFocus: () => setHeld(true), onBlur: () => setHeld(false) } : {};
  return ReactDOM.createPortal(
    <div role="status">
      {text && (
        <div className={undo ? 'toast has-undo' : 'toast'} {...hold}>
          <span>{text}</span>
          {undo && <button type="button" data-haptic onClick={() => { track('undo'); undo(); onDone(back || ''); }}>Undo</button>}
        </div>
      )}
    </div>,
    document.body,
  );
}

function ConfirmHost() {
  const [q, setQ] = useState(null);
  const okRef = React.useRef(null);
  useEffect(() => { confirmHost = x => setQ(x); return () => { confirmHost = null; }; }, []);
  useEffect(() => { if (q) okRef.current?.focus(); }, [q]);
  const done = v => { if (q) q.resolve(v); setQ(null); };
  useEscape(() => done(false), Boolean(q));
  if (!q) return null;
  const guess = confirmVerb(q.message);
  const ok = q.ok || guess.ok;
  const danger = q.danger ?? guess.danger;
  // A question mark ends the question; anything after it is the explanation, shown smaller.
  const cut = q.message.indexOf('? ');
  const title = cut > 0 ? q.message.slice(0, cut + 1) : q.message;
  const detail = cut > 0 ? q.message.slice(cut + 2) : '';
  return (
    <div className="ask-backdrop" onClick={() => done(false)}>
      <div className="ask-box" role="alertdialog" aria-modal="true" aria-labelledby="ask-title" onClick={e => e.stopPropagation()}>
        <p id="ask-title" className="ask-title">{title}</p>
        {detail && <p className="ask-detail">{detail}</p>}
        <div className="ask-actions">
          <button type="button" className="ask-cancel" onClick={() => done(false)}>Cancel</button>
          <button type="button" ref={okRef} className={danger ? 'ask-ok danger' : 'ask-ok'} data-haptic onClick={() => done(true)}>{ok}</button>
        </div>
      </div>
    </div>
  );
}

// A time that slides in when it changes (a delay, a new estimate), like a departures board.
// Nothing moves the first time it's drawn, and nothing moves with Reduce Motion (CSS).
function Tick({ v, className }) {
  const prev = React.useRef(v);
  const changed = prev.current !== v;
  useEffect(() => { prev.current = v; });
  return <span key={v} className={`${className || ''}${changed ? ' tick-in' : ''}`}>{v}</span>;
}
// The space before AM/PM is narrow and unbreakable (U+202F, like iPhone's own clock), so "10:15 AM" never splits
// over two lines (Dec 2026).
const tm = v => {
  if (!v || window.__wp24 || typeof v !== 'string') return v;
  return v.replace(/^(\d{1,2}):(\d{2})(?=$|\s)/, (_, h, m) => `${Number(h) % 12 || 12}:${m}\u202f${Number(h) < 12 ? 'AM' : 'PM'}`);
};
// tm() with a smaller AM/PM (.ap) in 12-hour mode, for big times in tight rows (the departures board's time column,
// TimeLine), so "10:15 AM" fits instead of running into what's beside it.
const tmSmall = v => {
  const s = tm(v);
  const m = typeof s === 'string' && s.match(/^(\d{1,2}:\d{2})[ \u202f](AM|PM)(.*)$/);
  return m ? <>{m[1]}<small className="ap">{m[2]}</small>{m[3]}</> : s;
};
// "DL100 + DL200 · 7:00 AM": parts split by middle dots. When the line is too narrow it wraps between parts (never
// with "…" and never inside a time), and no line starts (or, with right, ends) with a dot: each part carries its
// dot, and the dot at a line's edge sits in a 1em margin that .dotline clips.
function DotLine({ parts, right }) {
  const shown = parts.filter(p => p != null && p !== '' && p !== false);
  return <span className={`dotline${right ? ' right' : ''}`}><span>{shown.map((p, i) => <span key={i}>{p}</span>)}</span></span>;
}

function KV({ rows }) {
  const shown = rows.filter(([, v]) => v != null && v !== '');
  if (!shown.length) return null;
  return (
    <dl className="kv">
      {shown.map(([k, v]) => (
        <React.Fragment key={k}><dt>{k}</dt><dd>{v}</dd></React.Fragment>
      ))}
    </dl>
  );
}

function WeatherBlock({ title, w, when }) {
  const now = w?.now;
  const fc = w?.forecast;
  return (
    <div className="wx">
      <h4>{title}</h4>
      {!now && !fc && <p className="meta-line">No weather report available for this airport.</p>}
      {now && (
        <>
          <p className="wx-now">
            {now.category && <span className={`cat cat-${now.category}`}>{now.category}</span>}
            {now.tempF != null && <span className="wx-temp">{now.tempF}°F</span>}
          </p>
          {now.category && <p className="meta-line">{CAT_HINT[now.category]}</p>}
          <KV rows={[
            ['Wind', fmtWind(now.windDir, now.windKt, now.gustKt, now.windVariable)],
            ['Visibility', now.visibility != null ? `${now.visibility} mi` : null],
            ['Clouds', fmtClouds(now.clouds)],
            ['Weather', now.wx],
            ['Observed', now.time ? new Date(now.time).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit', hour12: !window.__wp24 }) : null],
          ]} />
          {now.raw && (
            <details>
              <summary>Raw METAR</summary>
              <code className="raw">{now.raw}</code>
            </details>
          )}
        </>
      )}
      {fc && (
        <div className="wx-fc">
          <p className="lbl">Forecast at {when}</p>
          <KV rows={[
            ['Conditions', fc.condition],
            ['Temperature', fc.tempF != null ? `${fc.tempF}°F` : null],
            ['Wind', fmtWind(fc.windDir, fc.windKt, fc.gustKt)],
            ['Chance of rain', fc.precipChance != null ? `${fc.precipChance}%` : null],
          ]} />
        </div>
      )}
    </div>
  );
}

function ScheduleCheck({ e }) {
  const a = e.airlineSchedule;
  if (!a) {
    return (
      <div className="error" role="alert">
        The airline's schedule doesn't show this {e.dep} to {e.arr} leg on this date.
      </div>
    );
  }
  const ours = e.times.schedDep?.time;
  if (a.schedDep && ours && a.schedDep !== ours) {
    return (
      <div className="error" role="alert">
        Airline schedule for this date: departs {tm(a.schedDep)}, arrives {tm(a.schedArr) || '?'}.
        Waypoint's timetable shows {tm(ours)}, which is out of date.
      </div>
    );
  }
  return <p className="meta-line ok-text">Matches the airline's schedule for this date.</p>;
}

/* ---------- airline logos, time lines, flight card and map ---------- */
const logoFailed = new Set();
function AirlineLogo({ code, size = 28 }) {
  const c = String(code || '').toUpperCase();
  const [bad, setBad] = useState(() => !/^[A-Z0-9]{2}$/.test(c) || logoFailed.has(c));
  if (bad) {
    const hue = [...(c || '?')].reduce((h, ch) => (h * 31 + ch.charCodeAt(0)) % 360, 7);
    return (
      <span className="al-logo al-fallback" aria-hidden="true"
        style={{ width: size, height: size, fontSize: Math.round(size * 0.4), background: `hsl(${hue} 45% 40%)` }}>{c || '?'}</span>
    );
  }
  return (
    <img className="al-logo" src={`/api/logo/${c}?v=2`} width={size} height={size} alt="" loading="lazy"
      onError={() => { logoFailed.add(c); setBad(true); }} />
  );
}

// "06:00 ATL ——— 1h 34m ——— 08:16 JFK"
function TimeLine({ depTime, dep, arrTime, arr, mid, plus }) {
  return (
    <div className="tl">
      <div className="tl-end"><b>{tmSmall(depTime) || '—'}</b><span>{dep}</span></div>
      <div className="tl-mid"><i /><span>{mid}</span><i /></div>
      <div className="tl-end tl-r"><b>{tmSmall(arrTime) || '—'}{plus > 0 && <sup>+{plus}</sup>}</b><span>{arr}</span></div>
    </div>
  );
}

const fmtSpan = min => (min >= 2880 ? `${Math.round(min / 1440)} days` : fmtDur(Math.max(0, Math.round(min))));
function flightClock(e, now = Date.now()) {
  const dep = e.depAbs;
  const arr = e.arrAbs;
  const mins = ms => (ms - now) / 60000;
  return {
    dep: dep && now < dep ? `Departs in ${fmtSpan(mins(dep))}` : e.status === 'scheduled' && !e.live ? 'Scheduled' : 'Departed',
    arr: arr && now < arr ? `Arrives in ${fmtSpan(mins(arr))}` : arr ? (e.status === 'landed' || now > arr ? 'Arrived' : '') : '',
    progress: dep && arr && arr > dep ? Math.min(1, Math.max(0, (now - dep) / (arr - dep))) : 0,
  };
}

// One plain status for a flight, from the airline's status, delays and the clock.
// tone: ok (green), warn (amber), bad (red), info (blue), muted (grey).
function flightStatus({ status, depAbs, arrAbs, depDelay, arrDelay, live, schedArrAbs }, now = Date.now()) {
  const s = String(status || '').toLowerCase();
  const mins = ms => Math.round(ms / 60000);
  if (s.startsWith('cancel')) return { label: 'Cancelled', tone: 'bad' };
  if (s === 'diverted') return { label: 'Diverted', tone: 'bad' };
  if (s === 'incident') return { label: 'Incident', tone: 'bad' };
  if (s === 'landed') {
    return arrAbs && now - arrAbs > 10 * 60e3 ? { label: 'Arrived', tone: 'ok' } : { label: 'Landed', tone: 'ok' };
  }
  // An "in the air" report that's long past its landing time is out of date (the last check happened mid-flight,
  // e.g. when lookups were paused): by now it has landed.
  const stale = (s === 'active' || s === 'en-route' || s === 'started') && arrAbs && now > arrAbs + 45 * 60e3;
  if (stale) return { label: 'Arrived', tone: 'muted' };
  if (s === 'active' || s === 'en-route' || s === 'started') {
    if (depAbs && now - depAbs < 15 * 60e3) return { label: 'Departed', tone: 'info' };
    // Once it's flying, what matters is the landing: say late or early by the arrival, not the departure.
    if (arrDelay >= 15) return { label: `In the air · ${fmtDur(arrDelay)} late`, tone: 'warn' };
    const early = schedArrAbs && arrAbs ? mins(schedArrAbs - arrAbs) : 0;
    if (early >= 10) return { label: `In the air · ${fmtDur(early)} early`, tone: 'ok' };
    return { label: 'In the air', tone: 'info' };
  }
  if (depDelay >= 15 && (!depAbs || now < depAbs + 60 * 60e3)) return { label: `Delayed ${fmtDur(depDelay)}`, tone: 'warn' };
  if (depAbs && now < depAbs) {
    if (live && depAbs - now < 3 * 3600e3) return { label: 'On time', tone: 'ok' };
    return { label: 'Scheduled', tone: 'muted' };
  }
  // No live report, but by the clock it should be flying or done.
  if (arrAbs && now > arrAbs) return { label: 'Arrived', tone: 'muted' };
  if (depAbs && now > depAbs) return { label: 'In the air', tone: 'muted' };
  return { label: 'Scheduled', tone: 'muted' };
}
const statusOfLeg = e => flightStatus({
  status: e.status, depAbs: e.depAbs, arrAbs: e.arrAbs, depDelay: e.times?.depDelay, arrDelay: e.times?.arrDelay, live: e.live,
  schedArrAbs: e.schedArrAbs,
});
function StatusPill({ st, small }) {
  if (!st) return null;
  return <span className={`st-pill t-${st.tone}${small ? ' small' : ''}`}><i aria-hidden="true" />{st.label}</span>;
}

// Red when a live/actual time is later than scheduled, green when on time or early.
// No live time yet: no colour.
function timeTone(best, sched, delay) {
  if (!best) return '';
  let diff = delay;
  if (diff == null && sched) {
    const m = v => Number(v.slice(0, 2)) * 60 + Number(v.slice(3, 5));
    diff = m(best) - m(sched);
    if (diff < -720) diff += 1440;
    if (diff > 720) diff -= 1440;
  }
  if (diff == null) return '';
  return diff > 0 ? 'time-late' : 'time-ok';
}

// The route arc: solid behind the plane, dashed ahead of it.
function RouteArc({ progress }) {
  const P0 = [8, 46], P1 = [80, -6], P2 = [152, 46];
  const t = Math.min(0.9, Math.max(0.14, progress));
  const lerp = (a, b, k) => [a[0] + (b[0] - a[0]) * k, a[1] + (b[1] - a[1]) * k];
  const A = lerp(P0, P1, t), B = lerp(P1, P2, t), M = lerp(A, B, t);
  const ang = (Math.atan2(B[1] - A[1], B[0] - A[0]) * 180) / Math.PI + 90;
  return (
    <svg viewBox="0 0 160 54" className="fl-arc-svg" aria-hidden="true">
      <path d={`M${P0} Q${A} ${M}`} fill="none" stroke="currentColor" strokeWidth="2.5" strokeLinecap="round" />
      <path d={`M${M} Q${B} ${P2}`} fill="none" stroke="currentColor" strokeWidth="2.5" strokeDasharray="5 6" strokeLinecap="round" opacity=".7" />
      <circle cx={P0[0]} cy={P0[1]} r="5" fill="currentColor" /><circle cx={P2[0]} cy={P2[1]} r="5" fill="currentColor" />
      <g transform={`translate(${M[0]} ${M[1]}) rotate(${ang})`}>
        <path d="M0-9c1.2 0 2 1 2 2.2v5l9 5.2v2.6L2 3.4v5.2l3 2.1v2.1L0 11.6l-5 1.2v-2.1l3-2.1V3.4L-11 6v-2.6l9-5.2v-5C-2-8-1.2-9 0-9Z" className="fl-plane" />
      </g>
    </svg>
  );
}

function FlightHero({ e, flight, children }) {
  const ap = useAirports([e.dep, e.arr]);
  useLiveClock();
  const t = e.times;
  const depBest = fmtTime(t.actDep || t.estDep);
  const arrBest = fmtTime(t.actArr || t.estArr);
  const depSched = e.airlineSchedule?.schedDep || fmtTime(t.schedDep);
  const arrSched = e.airlineSchedule?.schedArr || fmtTime(t.schedArr);
  const statusLabel = e.status ? STATUS[e.status] || e.status : null;
  const clock = flightClock(e);
  const plus = t.schedDep && t.schedArr ? dayDiff(t.schedDep.date, t.schedArr.date) : 0;
  const day = e.date || (t.schedDep && t.schedDep.date) || '';
  const city = c => ap[c]?.city || e.airportNames?.[c === e.dep ? 'dep' : 'arr'] || '';
  const gate = (v, isGate) => <span className={`gate-chip${isGate ? ' gate' : ''}${v ? '' : ' tbd'}`}>{v || 'TBD'}</span>;
  // Daylight or dark where it lands, at that moment, and the time difference (the app's flight screen does the same).
  const light = daylight(ap[e.arr]?.lat, ap[e.arr]?.lon, e.arrAbs);
  const dA = t.schedArr || t.estArr;
  const dD = (t.schedDep || t.estDep)?.date;
  const zone = zoneParts({
    depOff: e.depOff, arrOff: e.arrOff, days: dA?.date && dD ? dayDiff(dD, dA.date) : 0,
    arrTime: arrBest || arrSched, arrAbs: e.arrAbs, arrCity: city(e.arr) || e.arr,
  });
  return (
    <section className="panel fl-hero">
      <div className="fl-top">
        <AirlineLogo code={e.airline} size={30} />
        <span className="fl-no">{flight}{AIRLINE_NAMES[e.airline] ? <small> {airlineName(e.airline)}</small> : null}</span>
        <StatusPill st={statusOfLeg(e)} />
      </div>
      <div className="fl-route">
        <div>
          <div className="fl-code">{e.dep}</div>
          <div className="fl-time"><Tick className={timeTone(depBest, depSched, t.depDelay)} v={tm(depBest || depSched) || '—'} />{depBest && depSched && depBest !== depSched && <s>{tm(depSched)}</s>}</div>
          <div className="fl-city">{city(e.dep)}</div>
        </div>
        <div className="fl-arc">
          <RouteArc progress={clock.progress} />
          {e.duration && <span>{fmtDur(e.duration)}</span>}
          <NightTag kind={nightKind(depSched, arrSched, plus, e.duration)} />
        </div>
        <div className="fl-r">
          <div className="fl-code">{e.arr}</div>
          <div className="fl-time"><DayGlyph light={light} /><Tick className={timeTone(arrBest, arrSched, t.arrDelay)} v={tm(arrBest || arrSched) || '—'} />{plus > 0 && <sup>+{plus}</sup>}{arrBest && arrSched && arrBest !== arrSched && <s>{tm(arrSched)}</s>}</div>
          <div className="fl-city">{city(e.arr)}</div>
        </div>
      </div>
      <ZoneNote parts={zone} />
      <div className="fl-gates">
        <div><span className="lbl">Departs</span> Terminal {gate(e.gates.depTerminal)} Gate{' '}
          <GateStack was={gateWas(e.gates.depGate, flight, day, e.dep, 'dep')}>{gate(e.gates.depGate, true)}</GateStack></div>
        <div><span className="lbl">Arrives</span> Terminal {gate(e.gates.arrTerminal)} Gate{' '}
          <GateStack was={gateWas(e.gates.arrGate, flight, day, e.arr, 'arr')}>{gate(e.gates.arrGate, true)}</GateStack>
          {e.gates.baggage && <> Bags {gate(e.gates.baggage, true)}</>}</div>
      </div>
      {!(e.times.actDep || (e.depAbs && e.depAbs <= Date.now())) && <LateWhy why={e.why} swap={e.swap} />}
      {children}
    </section>
  );
}

// Why a flight is late (or probably will be) and what changed about its plane, in words (server lib/why.js, lib/planes.js).
function LateWhy({ why, swap }) {
  const plane = swapLine(swap);
  if (!why && !plane) return null;
  return (
    <div className="late-why">
      {why && <p><InlineIcon name="info" /><span>{tmIn(why.text)}{why.more ? ` ${tmIn(why.more)}` : ''}</span></p>}
      {plane && <p><InlineIcon name="flights" /><span>{plane}</span></p>}
    </div>
  );
}

function FlightProgress({ e }) {
  const t = e.times;
  useLiveClock();
  const clock = flightClock(e);
  const pct = e.position?.percent != null ? e.position.percent : clock.progress * 100;
  const day = t.schedDep?.date;
  return (
    <section className="panel fl-info">
      <div className="fl-info-head">
        <h2>Flight info {day && <small>{dayLabel(day)}</small>}</h2>
        <StatusPill st={statusOfLeg(e)} small />
      </div>
      <div className="meta-line">{e.duration ? `${fmtDur(e.duration)} flight time` : 'Flight time not listed'}</div>
      <div className="fl-big">
        {(() => {
          const dSched = e.airlineSchedule?.schedDep || fmtTime(t.schedDep);
          const aSched = e.airlineSchedule?.schedArr || fmtTime(t.schedArr);
          const dBest = fmtTime(t.actDep || t.estDep);
          const aBest = fmtTime(t.actArr || t.estArr);
          return (
            <>
              <div>
                <b className={timeTone(dBest, dSched, t.depDelay)}>{tm(dBest || dSched) || '—'}</b>
                {dBest && dSched && dBest !== dSched && <s className="was">{tm(dSched)}</s>}
                <span>{clock.dep}</span>
              </div>
              <div className="fl-r">
                <b className={timeTone(aBest, aSched, t.arrDelay)}>{tm(aBest || aSched) || '—'}</b>
                {aBest && aSched && aBest !== aSched && <s className="was">{tm(aSched)}</s>}
                <span>{clock.arr}</span>
              </div>
            </>
          );
        })()}
      </div>
      <div className="progress" role="progressbar" aria-valuenow={Math.round(pct)} aria-valuemin="0" aria-valuemax="100">
        <span style={{ width: `${Math.min(100, Math.max(0, pct))}%` }} />
      </div>
      {(t.depDelay > 0 || t.arrDelay > 0) && (
        <p className="warn-text">Running late{t.depDelay ? `: leaving ${fmtDur(t.depDelay)} behind schedule` : ''}{t.arrDelay ? `, arriving ${fmtDur(t.arrDelay)} late` : ''}.</p>
      )}
      <p className="hint">Times are local to each airport.{!e.live && ' Live times, gates and status appear close to departure.'}</p>
    </section>
  );
}

// Map: Leaflet (loaded only when needed) with CARTO tiles that match the theme.
let leafletP = null;
function loadLeaflet() {
  if (window.L) return Promise.resolve(window.L);
  if (!leafletP) {
    // Wait for both the script and its stylesheet: drawing before the CSS applies
    // leaves tiles misplaced (one stray tile on a grey box).
    const load = (el, attach) => new Promise((resolve, reject) => {
      el.onload = resolve;
      el.onerror = () => reject(new Error('Map unavailable'));
      attach(el);
    });
    const css = Object.assign(document.createElement('link'), { rel: 'stylesheet', href: 'https://cdnjs.cloudflare.com/ajax/libs/leaflet/1.9.4/leaflet.css' });
    const js = Object.assign(document.createElement('script'), { src: 'https://cdnjs.cloudflare.com/ajax/libs/leaflet/1.9.4/leaflet.js' });
    leafletP = Promise.all([load(css, el => document.head.appendChild(el)), load(js, el => document.head.appendChild(el))])
      .then(() => window.L)
      .catch(err => { leafletP = null; throw err; });
  }
  return leafletP;
}
const isDarkTheme = () => {
  const t = document.documentElement.dataset.theme;
  return t === 'dark' || (t !== 'light' && window.matchMedia('(prefers-color-scheme: dark)').matches);
};
// Great-circle points between two [lat, lon] pairs, so long routes curve like real tracks.
function greatCircle([la1, lo1], [la2, lo2], n = 64) {
  const r = Math.PI / 180;
  const p1 = [Math.cos(la1 * r) * Math.cos(lo1 * r), Math.cos(la1 * r) * Math.sin(lo1 * r), Math.sin(la1 * r)];
  const p2 = [Math.cos(la2 * r) * Math.cos(lo2 * r), Math.cos(la2 * r) * Math.sin(lo2 * r), Math.sin(la2 * r)];
  const d = Math.acos(Math.min(1, p1[0] * p2[0] + p1[1] * p2[1] + p1[2] * p2[2]));
  if (!d) return [[la1, lo1], [la2, lo2]];
  const out = [];
  for (let i = 0; i <= n; i++) {
    const f = i / n, a = Math.sin((1 - f) * d) / Math.sin(d), b = Math.sin(f * d) / Math.sin(d);
    const x = a * p1[0] + b * p2[0], y = a * p1[1] + b * p2[1], z = a * p1[2] + b * p2[2];
    out.push([Math.atan2(z, Math.hypot(x, y)) / r, Math.atan2(y, x) / r]);
  }
  return out;
}
// A world map shows each place once, so a line that crosses the date line is drawn in two pieces
// (one to each edge) instead of a streak straight across the whole map.
const splitAtDateLine = pts => {
  const parts = [[]];
  pts.forEach((p, i) => {
    if (i && Math.abs(p[1] - pts[i - 1][1]) > 180) parts.push([]);
    parts[parts.length - 1].push(p);
  });
  return parts;
};
const bearing = ([la1, lo1], [la2, lo2]) => {
  const r = Math.PI / 180;
  const y = Math.sin((lo2 - lo1) * r) * Math.cos(la2 * r);
  const x = Math.cos(la1 * r) * Math.sin(la2 * r) - Math.sin(la1 * r) * Math.cos(la2 * r) * Math.cos((lo2 - lo1) * r);
  return (Math.atan2(y, x) / r + 360) % 360;
};

// Apple Maps-like look without MapKit: NASA's daytime Blue Marble imagery (green and
// brown land, deep-blue oceans with depth; free, no key) in both light and dark mode,
// with city names along the route. Falls back to OpenStreetMap if NASA doesn't load.
const NASA_DAY = ['default', '2004-08-01'].map(t =>
  `https://gibs.earthdata.nasa.gov/wmts/epsg3857/best/BlueMarble_ShadedRelief_Bathymetry/default/${t}/GoogleMapsCompatible_Level8/{z}/{y}/{x}.jpeg`);
const PLANE_PATH = 'M0-9c1.2 0 2 1 2 2.2v5l9 5.2v2.6L2 3.4v5.2l3 2.1v2.1L0 11.6l-5 1.2v-2.1l3-2.1V3.4L-11 6v-2.6l9-5.2v-5C-2-8-1.2-9 0-9Z';

function FlightMap({ e }) {
  const ref = React.useRef(null);
  const ap = useAirports([e.dep, e.arr]);
  usePlaces();
  const A = ap[e.dep];
  const B = ap[e.arr];
  const [failed, setFailed] = useState(false);
  const [credit, setCredit] = useState('');
  const [showCredit, setShowCredit] = useState(false);
  const live = e.position && e.position.lat != null ? [e.position.lat, e.position.lng, e.position.heading] : null;
  useEffect(() => {
    if (!A || !B || !ref.current) return undefined;
    let map = null;
    let alive = true;
    let watch = null;
    loadLeaflet().then(L => {
      if (!alive || !ref.current) return;
      map = L.map(ref.current, { zoomControl: false, scrollWheelZoom: false, attributionControl: false, maxZoom: 8 });
      // Try NASA imagery; after a few failed tiles move to the next source.
      const sources = [
        ...NASA_DAY.map(url => ({ url, opts: { maxNativeZoom: 8, maxZoom: 8 }, credit: 'Imagery: NASA Blue Marble (NASA Earth Observatory / GIBS)' })),
        { url: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png', opts: { maxZoom: 8 }, credit: '© OpenStreetMap contributors', osm: true },
      ];
      const use = n => {
        const src = sources[n];
        const layer = L.tileLayer(src.url, src.opts);
        let fails = 0;
        layer.on('tileerror', () => {
          if (++fails === 3 && map && n + 1 < sources.length) { map.removeLayer(layer); use(n + 1); }
        });
        ref.current?.classList.toggle('map-dark', Boolean(src.osm) && isDarkTheme());
        setCredit(src.credit);
        layer.addTo(map).bringToBack();
      };
      use(0);

      // Across the Pacific the line must not jump to the other side of the map: keep each point's longitude
      // next to the one before it (so 170, 179, 188… instead of 170, 179, -172), and draw everything else
      // (airport dots, plane, city names) on that same side.
      const pts = greatCircle([A.lat, A.lon], [B.lat, B.lon]);
      for (let i = 1; i < pts.length; i++) {
        while (pts[i][1] - pts[i - 1][1] > 180) pts[i][1] -= 360;
        while (pts[i][1] - pts[i - 1][1] < -180) pts[i][1] += 360;
      }
      const midLon = (pts[0][1] + pts[pts.length - 1][1]) / 2;
      const near = lon => { let x = lon; while (x - midLon > 180) x -= 360; while (x - midLon < -180) x += 360; return x; };
      // The dark side of the earth (Dec 2026): three soft steps (sunset, then 6° and 12° below the horizon) at the
      // plane's moment: when it leaves before take-off, now while it flies, when it landed afterwards (like the app).
      // Drawn first so the route sits on top, with copies a world to each side for routes across the date line.
      const nowMs = Date.now();
      const at = e.depAbs && nowMs < e.depAbs ? e.depAbs : e.arrAbs && nowMs > e.arrAbs ? e.arrAbs : nowMs;
      const shift = near(sunAt(at).lon + 180) - (sunAt(at).lon + 180);
      for (const below of [-0.833, -6, -12]) {
        const ring = nightRing(at, below);
        for (const k of [-360, 0, 360]) {
          L.polygon(ring.map(([la, lo]) => [la, lo + shift + k]), { stroke: false, fillColor: '#000', fillOpacity: 0.13, interactive: false }).addTo(map);
        }
      }
      const prog = e.position?.percent != null ? Math.min(1, Math.max(0, e.position.percent / 100)) : flightClock(e).progress;
      const k = Math.round(prog * (pts.length - 1));
      // Flown part solid, the rest dashed; a soft glow underneath like Apple's route lines.
      L.polyline(pts, { color: '#ffffff', weight: 7, opacity: 0.18 }).addTo(map);
      if (k > 0) L.polyline(pts.slice(0, k + 1), { color: '#5AB2FF', weight: 3.5, opacity: 1 }).addTo(map);
      if (k < pts.length - 1) L.polyline(pts.slice(k), { color: '#CFE6FF', weight: 3, opacity: 0.95, dashArray: '2 8', lineCap: 'round' }).addTo(map);
      [A, B].forEach(p => L.circleMarker([p.lat, near(p.lon)], { radius: 7, color: '#ffffff', weight: 3, fillColor: '#2F8CFF', fillOpacity: 1 })
        .addTo(map).bindTooltip(p.code, { permanent: true, direction: 'top', offset: [0, -9], className: 'map-label' }));

      // The plane is always on the route: at the start before departure, moving along it
      // in the air (live position when the airline reports one), at the end once landed.
      // Nudge it a little along the line at either end so it doesn't hide the airport dot.
      const kp = Math.min(pts.length - 4, Math.max(3, k));
      const pos = live ? [live[0], near(live[1])] : pts[kp];
      const head = live && live[2] != null ? live[2]
        : bearing(pts[kp - 1], pts[kp + 1]);
      L.marker(pos, {
        interactive: false, zIndexOffset: 1000,
        icon: L.divIcon({
          className: 'map-plane', iconSize: [36, 36], iconAnchor: [18, 18],
          html: `<svg viewBox="-13 -13 26 26" width="36" height="36" style="transform:rotate(${head}deg)"><path d="${PLANE_PATH}"/></svg>`,
        }),
      }).addTo(map);

      const bounds = L.latLngBounds(pts);
      let cityLayer = null;
      // A few big-city names near the route, spaced out, like Apple Maps at this zoom.
      const labelCities = () => {
        if (cityLayer) map.removeLayer(cityLayer);
        cityLayer = L.layerGroup().addTo(map);
        if (!places.airports) return;
        const view = map.getBounds();
        // Airport dots and their code boxes above them are taken.
        const used = [A, B].flatMap(p => {
          const d = map.latLngToContainerPoint([p.lat, near(p.lon)]);
          return [d, { x: d.x, y: d.y - 28 }, { x: d.x - 40, y: d.y - 28 }, { x: d.x - 40, y: d.y }];
        });
        const seen = new Set([A.city, B.city].filter(Boolean));
        let n = 0;
        for (const row of places.airports) {
          if (n >= 7) break;
          const [, city, , , routes, lat, lon0] = row;
          const lon = lon0 == null ? lon0 : near(lon0);
          if (lat == null || !city || seen.has(city) || routes < 40 || !view.contains([lat, lon])) continue;
          const pt = map.latLngToContainerPoint([lat, lon]);
          const size = map.getSize();
          const width = city.length * 8 + 16;
          // Keep the whole label inside the map and away from other labels.
          if (pt.x < 6 || pt.x + width > size.x - 6 || pt.y < 14 || pt.y > size.y - 30) continue;
          if (used.some(u => Math.abs(u.x - pt.x) < 90 && Math.abs(u.y - pt.y) < 26)) continue;
          used.push(pt);
          seen.add(city);
          n++;
          L.marker([lat, lon], {
            interactive: false,
            icon: L.divIcon({ className: 'map-city', iconSize: null, iconAnchor: [4, 4], html: `<i></i><span>${city.replace(/[<>&]/g, '')}</span>` }),
          }).addTo(cityLayer);
        }
      };
      const fit = () => { map.invalidateSize(); map.fitBounds(bounds, { padding: [40, 40], maxZoom: 7 }); labelCities(); };
      fit();
      // The map may start hidden (another tab) or change size; redraw whenever its box changes.
      if (window.ResizeObserver) {
        let last = '';
        watch = new ResizeObserver(([entry]) => {
          const { width, height } = entry.contentRect;
          const key = `${Math.round(width)}x${Math.round(height)}`;
          if (width && height && key !== last) { last = key; fit(); }
        });
        watch.observe(ref.current);
      } else {
        setTimeout(fit, 300);
      }
    }).catch(() => setFailed(true));
    return () => { alive = false; if (watch) watch.disconnect(); if (map) map.remove(); };
  }, [A && A.code, B && B.code, live && live.join(','), Boolean(places.airports)]);
  if (failed || (A === null || B === null)) return null;
  return (
    <section className="panel fl-map-card">
      <div ref={ref} className="fl-map" role="img" aria-label={`Map of the route from ${e.dep} to ${e.arr}`} />
      {credit && (
        <button type="button" className={showCredit ? 'map-credit open' : 'map-credit'} onClick={() => setShowCredit(!showCredit)}
          aria-label="Map credits">{showCredit ? credit : 'i'}</button>
      )}
    </section>
  );
}

/* ---------- My flights (logbook) ----------
 * Flights you've been on, saved on the phone and synced to the account ('flown'): from a Flights lookup, from Home
 * ("I flew this"), or added by hand. Each keeps the aircraft and tail number when known.
 */
const flownId = f => `${f.flight}|${f.date}|${f.dep}`;
// One saved flight from a /api/flight leg (aircraft and tail come with it).
function flownFromLeg(flight, date, e) {
  const t = e.times || {};
  const ac = e.aircraft || {};
  return {
    flight, airline: e.airline || flight.slice(0, 2), date: t.schedDep?.date || date,
    dep: e.dep, arr: e.arr,
    time: e.airlineSchedule?.schedDep || t.schedDep?.time || '', arrTime: e.airlineSchedule?.schedArr || t.schedArr?.time || '',
    duration: e.duration || null,
    aircraft: { type: ac.type || '', name: ac.name || '', reg: ac.reg || '', age: ac.age ?? null, built: ac.built || null,
      engine: ac.engine || '', engineCount: ac.engineCount || null, manufacturer: ac.manufacturer || '' },
    cabin: e.cabin || null,
    added: Date.now(),
  };
}
const flownFromSeg = s => ({
  flight: s.flight, airline: s.airline || s.flight.slice(0, 2), date: s.date, dep: s.dep, arr: s.arr,
  time: s.time || '', arrTime: s.arrTime || '',
  duration: s.depAbs && s.arrAbs ? Math.round((s.arrAbs - s.depAbs) / 60000) : null,
  aircraft: { type: s.aircraft || '', name: '', reg: '' }, cabin: null, added: Date.now(),
});
const aircraftLabel = a => (a && (a.name || a.type)) || 'Aircraft not listed';
const airportOf = code => {
  const r = places.airportBy.get(code);
  return r ? { city: r[1] || code, country: r[3] || '', lat: r[5], lon: r[6] } : { city: code, country: '', lat: null, lon: null };
};
const flightMiles = f => {
  const a = airportOf(f.dep), b = airportOf(f.arr);
  return a.lat != null && b.lat != null ? milesBetween(a, b) : 0;
};

/* ---------- Import travel history (Flights → My flights) ----------
 * The employee travel site's travel history download is an HTML table saved as .xls (columns like Pass Rider #, Name,
 * Boarding Priority, Flight, Departure Date, Origin/Destination, Original Ticket #); a CSV with the same columns works
 * too. The file is read on the phone and never sent anywhere. Only each flight's number, date and route go into My
 * flights: never names, pass rider or ticket numbers, or boarding priority. Columns are found by their headings, so a
 * different order still works; flight numbers without an airline get the usual airline.
 */
const histCell = s => String(s == null ? '' : s).replace(/\s+/g, ' ').trim();
const HIST_MONTHS = ['JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC'];
// "11/26/26", "11/26/2026", "2026-11-26" or "26NOV26" → "2026-11-26"
function histDate(s) {
  const v = histCell(s).toUpperCase();
  let y, mo, d, m;
  if ((m = v.match(/^(\d{1,2})[/.-](\d{1,2})[/.-](\d{2}|\d{4})$/))) { mo = +m[1]; d = +m[2]; y = +m[3]; }
  else if ((m = v.match(/^(\d{4})-(\d{1,2})-(\d{1,2})/))) { y = +m[1]; mo = +m[2]; d = +m[3]; }
  else if ((m = v.match(/^(\d{1,2})[ -]?([A-Z]{3})[A-Z]*[ -]?(\d{2}|\d{4})$/))) { d = +m[1]; mo = HIST_MONTHS.indexOf(m[2]) + 1; y = +m[3]; }
  else return null;
  if (y < 100) y += 2000;
  const t = new Date(Date.UTC(y, mo - 1, d));
  if (!mo || t.getUTCFullYear() !== y || t.getUTCMonth() !== mo - 1 || t.getUTCDate() !== d) return null;
  return t.toISOString().slice(0, 10);
}
// "1190", "0088", "DL 1190" or "9E3924" → { airline, flight: "DL1190" }
function histFlight(s, airline) {
  const m = histCell(s).toUpperCase().replace(/\s+/g, '').match(/^([A-Z]{2}|[A-Z]\d|\d[A-Z])?0*(\d{1,4})[A-Z]?$/);
  if (!m || !+m[2]) return null;
  const al = m[1] || airline;
  return { airline: al, flight: `${al}${+m[2]}` };
}
// "ATL/LAX", "ATL-LAX", "ATL LAX" → ['ATL', 'LAX']
const histRoute = s => {
  const m = histCell(s).toUpperCase().match(/^([A-Z]{3})\s*(?:[/\-–>→]|TO)?\s*([A-Z]{3})$/);
  return m ? [m[1], m[2]] : null;
};
// Every table in the file as rows of cell texts: HTML tables (the .xls download) or CSV / tab-separated text.
function histTables(text) {
  if (/<t[dh][\s>]/i.test(text)) {
    // DOMParser builds an inert document: its scripts don't run and nothing is loaded.
    const doc = new DOMParser().parseFromString(text, 'text/html');
    return [...doc.querySelectorAll('table')].map(t => [...t.querySelectorAll('tr')]
      .filter(tr => tr.closest('table') === t)
      .map(tr => [...tr.children].filter(c => c.tagName === 'TD' || c.tagName === 'TH').map(c => histCell(c.textContent))));
  }
  const lines = text.replace(/^﻿/, '').split(/\r?\n/).filter(l => l.trim());
  const head = lines.find(l => /flight/i.test(l)) || lines[0] || '';
  const n = ch => head.split(ch).length;
  const sep = n('\t') > n(',') && n('\t') > n(';') ? '\t' : n(';') > n(',') ? ';' : ',';
  return [lines.map(l => {
    const out = []; let cur = '', q = false;
    for (let i = 0; i < l.length; i++) {
      const ch = l[i];
      if (q) { if (ch === '"' && l[i + 1] === '"') { cur += '"'; i++; } else if (ch === '"') q = false; else cur += ch; }
      else if (ch === '"') q = true;
      else if (ch === sep) { out.push(histCell(cur)); cur = ''; }
      else cur += ch;
    }
    out.push(histCell(cur));
    return out;
  })];
}
// → { rows: [{ who, name, airline, flight, date, dep, arr }], bad } or null when no table looks like travel history.
// who = the pass rider number when there is one (it tells two people with the same name apart), else the name.
function parseTravelHistory(text, airline = 'DL') {
  return historyFromTables(histTables(text), airline);
}
// The same from tables already split into rows of cell texts (a file's tables, or the one rebuilt from a PDF).
function historyFromTables(tables, airline = 'DL') {
  for (const rows of tables) {
    const hi = rows.findIndex(r => r.some(c => /flight/i.test(c)) && r.some(c => /date/i.test(c)));
    if (hi < 0) continue;
    const head = rows[hi].map(c => c.toLowerCase());
    const col = re => head.findIndex(h => re.test(h));
    const dateCol = col(/depart.*date|flight date|travel date/);
    const ci = {
      rider: col(/rider|pass ?(#|no|number)/), name: col(/^name$|passenger|travel+er|^name\b/),
      flight: col(/^flight\b(?!.*date)/), date: dateCol >= 0 ? dateCol : col(/^(?!.*issue).*date/),
      route: col(/origin.*dest|route|city ?pair|^o ?\/ ?d$/), from: col(/^(origin|from)$/), to: col(/^(destination|to)$/),
      carrier: col(/airline|carrier/),
    };
    if (ci.flight < 0 || ci.date < 0 || (ci.route < 0 && (ci.from < 0 || ci.to < 0))) continue;
    const out = []; let bad = 0;
    rows.slice(hi + 1).forEach(r => {
      if (r.every(c => !c)) return;
      const al = ci.carrier >= 0 && /^([A-Z]{2}|[A-Z]\d|\d[A-Z])$/i.test(r[ci.carrier] || '') ? r[ci.carrier].toUpperCase() : airline;
      const fl = histFlight(r[ci.flight], al);
      const date = histDate(r[ci.date]);
      const rt = ci.route >= 0 ? histRoute(r[ci.route]) : histRoute(`${r[ci.from] || ''}/${r[ci.to] || ''}`);
      if (!fl || !date || !rt) { bad++; return; }
      const name = (ci.name >= 0 && r[ci.name]) || '';
      const rider = (ci.rider >= 0 && r[ci.rider]) || '';
      out.push({ who: rider || name || 'all', name: name || rider || 'Everyone in the file', ...fl, date, dep: rt[0], arr: rt[1] });
    });
    if (out.length) return { rows: out, bad };
  }
  return null;
}

/* The travel history printed and saved as a PDF (the travel site's "Print" page) works too. pdf.js 3.11.174 (its last
 * plain-script build) comes from cdnjs only when a PDF is chosen; its worker script is loaded on the page as well, so
 * pdf.js reads the file right here instead of in a worker from another site. Only the text and where each piece of it
 * sits are used: nothing is drawn, and the PDF's fonts and scripts never run. The app does the same with PDFKit
 * (TravelHistory.swift pdfTable): keep the two in step. */
let pdfjsP = null;
function loadPdfJs() {
  const base = 'https://cdnjs.cloudflare.com/ajax/libs/pdf.js/3.11.174/';
  if (!pdfjsP) {
    const add = src => new Promise((resolve, reject) => {
      const s = Object.assign(document.createElement('script'), { src, async: false });
      s.onload = resolve;
      s.onerror = () => reject(new Error('pdf.js'));
      document.head.appendChild(s);
    });
    pdfjsP = Promise.all([add(`${base}pdf.min.js`), add(`${base}pdf.worker.min.js`)])
      .then(() => {
        if (!window.pdfjsLib || !window.pdfjsWorker) throw new Error('pdf.js');
        window.pdfjsLib.GlobalWorkerOptions.workerSrc = `${base}pdf.worker.min.js`;
        return window.pdfjsLib;
      })
      .catch(err => { pdfjsP = null; throw err; });
  }
  return pdfjsP;
}
const isPdfFile = b => {
  for (let i = 0; i < Math.min(b.length - 4, 1024); i++) {
    if (b[i] === 0x25 && b[i + 1] === 0x50 && b[i + 2] === 0x44 && b[i + 3] === 0x46 && b[i + 4] === 0x2D) return true; // %PDF-
  }
  return false;
};
// A PDF's text as pieces with their places: { page, x0, x1, y (growing down the page), size, str }.
async function pdfPieces(bytes) {
  const lib = await loadPdfJs();
  const doc = await lib.getDocument({ data: bytes, isEvalSupported: false, disableFontFace: true, useSystemFonts: false,
    disableAutoFetch: true, disableStream: true, enableXfa: false }).promise;
  const out = [];
  try {
    for (let n = 1; n <= Math.min(doc.numPages, 60); n++) {
      const { items } = await (await doc.getPage(n)).getTextContent();
      items.forEach(it => {
        if (!it.str || !it.str.trim() || !it.transform) return;
        const [, , c, d, e, f] = it.transform;
        out.push({ page: n, x0: e, x1: e + Math.abs(it.width || 0), y: -f, size: Math.hypot(c, d) || Math.abs(it.height) || 10, str: it.str });
      });
    }
  } finally { doc.destroy(); }
  return out;
}
// Rebuilds the table from a PDF's text. Each flight has one date, so each line with a date is one row of the table.
// Cells too long for their column wrap onto lines of their own: those lines join the row they belong to, which
// depends on how the rows line up their cells (middle: the extra lines sit evenly above and below the date's line;
// top: below it; bottom: above it). Columns are where the rows' text sits on enough lines (so a name with spaces
// stays one cell, and headings that nearly touch still find their own column); headings that wrap are joined.
// → rows of cell texts, headings first, or null. em: the text size for spacing rules (the app measures it from the
// digits; here each piece knows its own size).
function pdfHistoryTable(pieces, em0) {
  const mid = a => { const s = [...a].sort((x, y) => x - y); return s.length ? s[s.length >> 1] : 0; };
  const lines = [];
  pieces.slice().sort((a, b) => a.page - b.page || a.y - b.y || a.x0 - b.x0).forEach(p => {
    const l = lines[lines.length - 1];
    if (l && l.page === p.page && Math.abs(p.y - l.y) <= 0.35 * (em0 || Math.max(p.size, l.size))) l.parts.push(p);
    else lines.push({ page: p.page, y: p.y, size: p.size, parts: [p] });
  });
  lines.forEach(l => {
    l.parts.sort((a, b) => a.x0 - b.x0);
    l.text = l.parts.map(p => p.str).join(' ');
    l.size = mid(l.parts.map(p => p.size));
  });
  const hasDate = l => l.text.split(/\s+/).some(w => histDate(w));
  const words = l => l.text.toLowerCase().split(/\s+/);

  const tableAt = a => {
    const anchor = lines[a];
    const em = em0 || anchor.size;
    const dated = lines.slice(a + 1).filter(hasDate);
    if (!dated.length) return null;
    // The headings: the line with "Flight" and the lines next to it without digits (headings that wrap). A line
    // below it belongs to the headings only when it keeps their line spacing (the gap down to the first row is
    // always wider) and sits nearer them than the first flight; else it's part of that flight (a cell that wrapped).
    const head = [anchor];
    let first = a, last = a;
    for (let i = a - 1; i >= 0 && lines[i].page === anchor.page && lines[first].y - lines[i].y <= 1.6 * em
      && !/\d/.test(lines[i].text); i--) { head.push(lines[i]); first = i; }
    const above = head.map(l => l.y).sort((p, q) => p - q);
    const step0 = above.length > 1 ? Math.min(...above.slice(1).map((y, i) => y - above[i])) : 0;
    const down = step0 >= 0.8 * em ? 1.07 * step0 : 1.6 * em;
    for (let i = a + 1; i < lines.length && lines[i].page === anchor.page && lines[i].y - lines[last].y <= down
      && !/\d/.test(lines[i].text) && (dated[0].page !== anchor.page || lines[i].y - lines[last].y <= dated[0].y - lines[i].y); i++) {
      head.push(lines[i]); last = i;
    }
    if (!head.some(l => /\bdate\b/i.test(l.text))) return null;
    // The rows: lines with a date in the flights' text size (a page's own header and footer are smaller). Headings
    // repeated on a later page are skipped.
    const headWords = new Set(head.flatMap(words));
    const body = lines.slice(last + 1).filter(l => !words(l).every(w => headWords.has(w)));
    const datedBody = body.filter(hasDate);
    if (!datedBody.length) return null;
    const size = mid(datedBody.map(l => l.size));
    const near = l => Math.abs(l.size - size) <= 0.15 * size;
    const rows = datedBody.filter(near);
    const E = em0 || size;
    // Lines of wrapped cells: in the same size, one line apart from a row's line or from another such line (the
    // spacing of lines inside a cell, measured on headings that wrap). Anything further off, like a button or a note
    // under the table, is not part of a row.
    const hy = head.map(l => l.y).sort((p, q) => p - q);
    const hgaps = hy.slice(1).map((y, i) => y - hy[i]).filter(g => g >= 0.9 * E && g <= 1.7 * E);
    const lh = hgaps.length ? Math.min(...hgaps) : 1.3 * E;
    const loose = body.filter(l => !rows.includes(l) && near(l));
    const frags = [];
    for (let depth = 0, edge = rows; depth < 3 && edge.length; depth++) {
      edge = loose.filter(l => !frags.includes(l) && edge.some(e => e.page === l.page && Math.abs(e.y - l.y) <= 1.07 * lh));
      frags.push(...edge);
    }

    // Columns: the stretches across the page that the rows' text covers on enough lines. Gaps narrower than a little
    // over a space (inside a name) don't split a column; the room between columns is wider.
    const all = [...rows, ...frags];
    const xs = all.flatMap(l => l.parts.flatMap(p => [p.x0, p.x1]));
    const lo = Math.min(...xs), step = 0.5, n = Math.ceil((Math.max(...xs) - lo) / step) + 1;
    if (!(n > 0 && n < 40000)) return null;
    const cover = new Uint16Array(n);
    all.forEach(l => {
      const mark = new Uint8Array(n);
      l.parts.forEach(p => {
        for (let i = Math.max(0, Math.floor((p.x0 - lo) / step)), e = Math.min(n - 1, Math.ceil((p.x1 - lo) / step)); i <= e; i++) mark[i] = 1;
      });
      mark.forEach((m, i) => { cover[i] += m; });
    });
    const need = rows.length < 4 ? 1 : Math.max(2, Math.ceil(rows.length * 0.15));
    const bands = [];
    cover.forEach((c, i) => {
      if (c < need) return;
      const x = lo + i * step, b = bands[bands.length - 1];
      if (b && x - b.x1 <= 0.6 * E) b.x1 = x; else bands.push({ x0: x, x1: x });
    });
    if (bands.length < 3) return null;
    const over = (p, b) => Math.min(p.x1, b.x1) - Math.max(p.x0, b.x0);
    const dist = (p, b) => Math.max(b.x0 - p.x1, p.x0 - b.x1, 0);
    // The column a piece overlaps most, else the nearest one (headings: only one close by).
    const bandOf = (p, reach = Infinity) => {
      let best = -1, most = 0;
      bands.forEach((b, i) => { const o = over(p, b); if (o > most) { most = o; best = i; } });
      if (best < 0) bands.forEach((b, i) => { if (dist(p, b) <= reach && (best < 0 || dist(p, b) < dist(p, bands[best]))) best = i; });
      return best;
    };
    // A piece over two or more columns (text that runs on) is split into its words, placed by their share of its letters.
    const split = p => {
      if (!/\s/.test(p.str.trim()) || bands.filter(b => over(p, b) > 0).length < 2) return [p];
      const per = (p.x1 - p.x0) / p.str.length, out = [];
      p.str.replace(/\S+/g, (w, at) => { out.push({ ...p, str: w, x0: p.x0 + at * per, x1: p.x0 + (at + w.length) * per }); return w; });
      return out;
    };

    // How the rows line up their cells: wrapped lines mirrored around the date's line mean middle; otherwise they
    // hang below it (top) or sit above it (bottom).
    const nearest = f => rows.reduce((b, r) => (r.page === f.page && (!b || Math.abs(r.y - f.y) < Math.abs(b.y - f.y)) ? r : b), null);
    let align = 'middle';
    if (frags.length) {
      const mirrored = frags.filter(f => {
        const r = nearest(f), d = f.y - r.y;
        return frags.some(g => g !== f && g.page === f.page && Math.abs(g.y - r.y + d) <= 0.12 * E);
      }).length;
      if (mirrored * 2 < frags.length) align = frags.filter(f => f.y < nearest(f).y).length * 2 > frags.length ? 'bottom' : 'top';
    }
    const own = new Map(rows.map(r => [r, [r]]));
    frags.forEach(f => {
      const same = rows.filter(r => r.page === f.page);
      const prev = same.filter(r => r.y <= f.y).pop(), next = same.find(r => r.y >= f.y);
      const r = align === 'top' ? prev : align === 'bottom' ? next
        : !prev || !next ? prev || next : f.y - prev.y <= next.y - f.y ? prev : next;
      if (r && Math.abs(r.y - f.y) <= 3.3 * lh) own.get(r).push(f);
    });

    const heads = bands.map(() => []);
    head.sort((p, q) => p.y - q.y).forEach(l => l.parts.flatMap(split).forEach(w => {
      const i = bandOf(w, 0.5 * E);
      if (i >= 0) heads[i].push(w.str);
    }));
    const cells = rows.map(r => {
      const c = bands.map(() => []);
      own.get(r).sort((p, q) => p.y - q.y).forEach(l => l.parts.flatMap(split).forEach(w => {
        const i = bandOf(w);
        if (i >= 0) c[i].push(w.str);
      }));
      return c;
    });
    // A word broken after a hyphen ("MONTGOMERY-" / "WORTHINGTON") is joined back without a space.
    const join = list => histCell(list.join(' ')).replace(/(\S)- (?=\S)/g, '$1-');
    return [heads.map(join), ...cells.map(c => c.map(join))];
  };
  for (let a = 0; a < lines.length; a++) {
    if (!/\bflight\b/i.test(lines[a].text)) continue;
    const t = tableAt(a);
    if (t) return t;
  }
  return null;
}
// The people in an imported file, most flights first; two with the same name get their pass rider ending added.
function historyGroups(rows) {
  const m = new Map();
  rows.forEach(r => { if (!m.has(r.who)) m.set(r.who, { who: r.who, name: r.name, rows: [] }); m.get(r.who).rows.push(r); });
  const list = [...m.values()];
  return list.map(g => ({ ...g, label: list.filter(x => x.name === g.name).length > 1 ? `${g.name} (${g.who.slice(-2)})` : g.name }))
    .sort((a, b) => b.rows.length - a.rows.length || a.label.localeCompare(b.label));
}
// The places imported flights add to My map: every airport flown from or to, except the home airport and airports where
// the person only changed planes (flew in and on to somewhere else the same day: travel histories have dates but no
// times). Flying in and straight back to where they came from still counts as a visit. Each person in the file is
// looked at on their own. Oldest first. Keep in step with TravelHistory.places in the app.
function historyPlaces(rows, home) {
  const seen = new Set();
  const byWho = new Map();
  rows.forEach(r => { if (!byWho.has(r.who)) byWho.set(r.who, []); byWho.get(r.who).push(r); });
  byWho.forEach(legs => {
    const days = new Map(); // "date|code" → where they flew in from and out to that day
    const at = (date, code) => {
      const k = `${date}|${code}`;
      if (!days.has(k)) days.set(k, { code, from: new Set(), to: new Set() });
      return days.get(k);
    };
    legs.forEach(r => { at(r.date, r.arr).from.add(r.dep); at(r.date, r.dep).to.add(r.arr); });
    days.forEach(({ code, from, to }) => {
      const back = from.size === 1 && to.size === 1 && from.has([...to][0]);
      if (!from.size || !to.size || back) seen.add(code);
    });
  });
  const first = new Map();
  rows.forEach(r => [r.dep, r.arr].forEach(c => { if (!first.has(c) || r.date < first.get(c)) first.set(c, r.date); }));
  return [...seen].filter(c => c !== home)
    .sort((a, b) => (first.get(a) < first.get(b) ? -1 : first.get(a) > first.get(b) ? 1 : a < b ? -1 : a > b ? 1 : 0));
}
// What My map keeps for a place, from the airport list (null when the list doesn't have it, or has no position).
function mapPlace(code) {
  const r = places.airportBy.get(code);
  return r && r[5] != null ? { code, city: r[1], name: r[2], country: r[3], lat: r[5], lon: r[6] } : null;
}
// My map entries for these codes: from the airport list, else (list not loaded) asked of the server 20 at a time.
async function mapPlaces(codes) {
  await loadPlaces();
  if (places.airports && places.airports.length) return codes.map(mapPlace).filter(Boolean);
  const out = [];
  for (let i = 0; i < codes.length; i += 20) {
    const part = codes.slice(i, i + 20);
    try {
      const info = await fetch(`/api/airport?codes=${part.join(',')}`).then(r => r.json());
      part.forEach(code => {
        const a = info[code];
        if (a && a.lat != null) out.push({ code, city: a.city || a.name || code, name: a.name || '', country: a.country || '', lat: a.lat, lon: a.lon });
      });
    } catch {}
  }
  return out;
}
// "Boston, London, Paris and 31 more": the first three new places by city (two airports in one city named once).
function placesLine(codes) {
  const shown = []; let covered = 0;
  codes.forEach(c => {
    const city = places.airportBy.get(c)?.[1] || c;
    if (shown.includes(city)) covered++;
    else if (shown.length < 3) { shown.push(city); covered++; }
  });
  const more = codes.length - covered;
  if (more > 0) return `${shown.join(', ')} and ${more} more`;
  return shown.length > 1 ? `${shown.slice(0, -1).join(', ')} and ${shown[shown.length - 1]}` : shown[0] || '';
}

// "Whose flights?": a dropdown of the names in the file, each with a tick box and its number of flights.
function NamePicker({ groups, picked, onChange }) {
  const [open, setOpen] = useState(false);
  const ref = React.useRef(null);
  const listRef = React.useRef(null);
  useEscape(() => setOpen(false), open);
  useEffect(() => {
    if (!open) return undefined;
    // The list opens in place (it pushes the preview down, nothing floats over it) and comes fully into view, clear of
    // the dock. A tap elsewhere folds it after that tap has done its job (bubble phase, so "Add" still adds).
    requestAnimationFrame(() => listRef.current && listRef.current.scrollIntoView({ block: 'nearest',
      behavior: window.matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth' }));
    const away = e => { if (ref.current && !ref.current.contains(e.target)) setOpen(false); };
    document.addEventListener('click', away);
    return () => document.removeEventListener('click', away);
  }, [open]);
  const chosen = groups.filter(g => picked.has(g.who));
  const all = groups.length > 1 && chosen.length === groups.length;
  const summary = !chosen.length ? 'Choose one or more names' : all ? `Everyone (${groups.length} people)`
    : chosen.length === 1 ? chosen[0].label : `${chosen[0].label} + ${chosen.length - 1} more`;
  const toggle = who => { const s = new Set(picked); if (s.has(who)) s.delete(who); else s.add(who); onChange(s); };
  const total = groups.reduce((n, g) => n + g.rows.length, 0);
  return (
    <div className="name-pick" ref={ref}>
      <button type="button" className="np-box" aria-haspopup="listbox" aria-expanded={open} onClick={() => setOpen(o => !o)}>
        <span>{summary}</span>
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 9l6 6 6-6" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round" /></svg>
      </button>
      {open && (
        <ul className="np-list" ref={listRef} role="listbox" aria-multiselectable="true" aria-label="Names in the file">
          {groups.length > 1 && (
            <li role="option" aria-selected={all}>
              <label className="np-row np-all">
                <input type="checkbox" checked={all} onChange={() => onChange(all ? new Set() : new Set(groups.map(g => g.who)))} />
                <span>Everyone</span><small>{total} flight{total === 1 ? '' : 's'}</small>
              </label>
            </li>
          )}
          {groups.map(g => (
            <li key={g.who} role="option" aria-selected={picked.has(g.who)}>
              <label className="np-row">
                <input type="checkbox" checked={picked.has(g.who)} onChange={() => toggle(g.who)} />
                <span>{g.label}</span><small>{g.rows.length} flight{g.rows.length === 1 ? '' : 's'}</small>
              </label>
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}

function HistoryImport({ settings, flown, setFlown, onToast, onClose }) {
  usePlaces();
  const [file, setFile] = useState(null);
  const [picked, setPicked] = useState(() => new Set());
  const [error, setError] = useState('');
  const [done, setDone] = useState(null);
  const [busy, setBusy] = useState(false);
  const [saving, setSaving] = useState(false);
  // My map is read when drawing (below): draw again when it changes (another device, or the Map tab).
  const [, mapChanged] = useState(0);
  useEffect(() => {
    const on = e => { if (e.detail.key === 'visited') mapChanged(n => n + 1); };
    window.addEventListener('wp-sync-apply', on);
    return () => window.removeEventListener('wp-sync-apply', on);
  }, []);
  const groups = useMemo(() => (file ? historyGroups(file.rows) : []), [file]);
  const read = async e => {
    const f = e.target.files && e.target.files[0];
    e.target.value = '';
    if (!f) return;
    setError(''); setDone(null); setBusy(true);
    try {
      if (f.size > 8e6) throw new Error("That file is too big to be a travel history download.");
      const bytes = new Uint8Array(await f.arrayBuffer());
      const airline = settings.homeAirline || 'DL';
      let r;
      if (isPdfFile(bytes)) {
        let pieces;
        try { pieces = await pdfPieces(bytes); } catch (err) {
          throw new Error(err && err.message === 'pdf.js' ? 'Couldn\'t load the PDF reader. Check your connection and try again.'
            : 'Couldn\'t open that PDF. Save your travel history as a PDF again and choose the new file.');
        }
        if (!pieces.length) {
          throw new Error('This PDF has no text Waypoint can read (it may be a photo or a scan). Choose the Excel download instead, or save the travel history page as a PDF again.');
        }
        const t = pdfHistoryTable(pieces);
        r = t && historyFromTables([t], airline);
      } else {
        // Excel's "Unicode Text" is UTF-16 with a byte-order mark; everything else is read as UTF-8.
        const text = new TextDecoder(bytes[0] === 0xFF && bytes[1] === 0xFE ? 'utf-16le'
          : bytes[0] === 0xFE && bytes[1] === 0xFF ? 'utf-16be' : 'utf-8').decode(bytes);
        // A file opened and saved again in Excel is a real spreadsheet (zip or binary), which can't be read here.
        if (text.startsWith('PK') || /[\u0000�]{4}/.test(text.slice(0, 4000))) {
          throw new Error('This file was saved again as a spreadsheet, which Waypoint can\'t read. Download your travel history again and choose that file without opening it first, or save it as CSV.');
        }
        r = parseTravelHistory(text, airline);
      }
      if (!r) throw new Error('No flights found in that file. Choose the travel history download (the Excel file) or the travel history page saved as a PDF.');
      const g = historyGroups(r.rows);
      // Pass rider 00 is usually the employee, so they're ticked first; else whoever has the most flights.
      const me = g.filter(x => /-?00$/.test(x.who) && x.who !== x.name);
      setFile({ name: f.name, ...r });
      setPicked(new Set([(me.length === 1 ? me[0] : g[0]).who]));
    } catch (err) {
      setFile(null);
      setError(err.message || 'Couldn\'t read that file.');
    } finally {
      setBusy(false);
    }
  };

  const today = todayISO();
  const have = new Set(flown.map(flownId));
  const fresh = []; const ids = new Set(); const already = new Set(); const past = []; let upcoming = 0;
  (file ? file.rows : []).filter(r => picked.has(r.who)).forEach(r => {
    const e = { flight: r.flight, airline: r.airline, date: r.date, dep: r.dep, arr: r.arr, time: '', arrTime: '', duration: null,
      aircraft: { type: '', name: '', reg: '' }, cabin: null };
    const id = flownId(e);
    if (r.date > today) { upcoming++; return; }
    past.push(r);
    if (have.has(id)) already.add(id);
    else if (!ids.has(id)) { ids.add(id); fresh.push(e); } // the same flight for two people: once
  });
  fresh.sort((a, b) => b.date.localeCompare(a.date));
  // The places these flights add to My map: from every flight taken in the file (also those already in My flights),
  // so importing the same file again fills in the map. Only places the airport list can put on the map count.
  const onMap = new Set(syncRead('visited').map(v => v.code));
  const listReady = !!(places.airports && places.airports.length);
  const newPlaces = historyPlaces(past, (settings.homeAirport || '').toUpperCase())
    .filter(c => !onMap.has(c) && (!listReady || mapPlace(c)));
  const placesCount = n => `${n} place${n === 1 ? '' : 's'}`;
  const add = async () => {
    const now = Date.now();
    const list = fresh.map(e => ({ ...e, added: now }));
    // Synced lists stop at 400 KB (lib/sync.js): keep well under it so My flights keeps syncing.
    if (list.length && JSON.stringify(flown).length + JSON.stringify(list).length > 380 * 1024) {
      setError('That\'s more flights than My flights can keep on your account. Choose fewer names, or remove some old flights first.');
      return;
    }
    setSaving(true);
    const ps = newPlaces.length ? (await mapPlaces(newPlaces)).map(p => ({ ...p, added: now })) : [];
    setSaving(false);
    if (list.length) {
      setFlown(l => { const h = new Set(l.map(flownId)); return [...l, ...list.filter(e => !h.has(flownId(e)))]; });
      track('log:import');
    }
    let put = [];
    if (ps.length) {
      editSynced('visited', l => { const h = new Set(l.map(v => v.code)); put = ps.filter(p => !h.has(p.code)); return [...l, ...put]; });
    }
    if (!list.length && !put.length) return;
    setDone({ ids: list.map(flownId), count: list.length, places: put.map(p => p.code) });
    const flights = `${list.length} flight${list.length === 1 ? '' : 's'} to My flights`;
    onToast(`Added ${list.length && put.length ? `${flights} and ${placesCount(put.length)} to My map`
      : list.length ? flights : `${placesCount(put.length)} to My map`}.`);
  };
  const undo = () => {
    const out = new Set(done.ids), gone = new Set(done.places);
    if (out.size) setFlown(l => l.filter(f => !out.has(flownId(f))));
    if (gone.size) editSynced('visited', l => l.filter(v => !gone.has(v.code)));
    const flights = `${done.count} imported flight${done.count === 1 ? '' : 's'}`;
    onToast(done.count && gone.size ? `Took the ${flights} and ${placesCount(gone.size)} out again.`
      : done.count ? `Took the ${flights} out again.` : `Took the ${placesCount(gone.size)} off My map again.`);
    setDone(null);
  };
  const first = fresh[fresh.length - 1], last = fresh[0];
  // With the year: a travel history can span several.
  const day = iso => new Date(`${iso}T12:00:00Z`).toLocaleDateString('en-US', { month: 'short', day: 'numeric', year: 'numeric', timeZone: 'UTC' });

  return (
    <section className="panel hist-import">
      <div className="sheet-head">
        <h2>Import travel history</h2>
        <button type="button" className="link" onClick={onClose}>Close</button>
      </div>
      <p className="meta-line">
        On your employee travel site, open your travel history and download it (the Excel file), or print it and save
        it as a PDF. Then choose that file here and pick whose flights to add.
      </p>
      <label className={`secondary file-pick${busy ? ' busy' : ''}`} aria-busy={busy}>
        <input type="file" disabled={busy} onChange={read}
          accept=".xls,.xlsx,.htm,.html,.csv,.txt,.pdf,text/html,text/csv,application/vnd.ms-excel,application/pdf" />
        {busy ? 'Reading the file…' : file ? 'Choose a different file' : 'Choose the file'}
      </label>
      {file && <p className="meta-line hist-file">{file.name} · {file.rows.length} flight{file.rows.length === 1 ? '' : 's'}{file.bad ? ` · ${file.bad} line${file.bad === 1 ? '' : 's'} couldn't be read` : ''}</p>}
      {error && <p className="meta-line warn-text">{error}</p>}
      {file && !done && (
        <>
          <div className="field hist-who">
            <span>Whose flights?</span>
            <NamePicker groups={groups} picked={picked} onChange={setPicked} />
          </div>
          {fresh.length > 0 ? (
            <>
              <p className="meta-line">
                {fresh.length} flight{fresh.length === 1 ? '' : 's'}
                {first && last && first.date !== last.date ? `, ${day(first.date)} to ${day(last.date)}` : first ? `, ${day(first.date)}` : ''}
                {already.size ? ` · ${already.size} already in My flights` : ''}
                {upcoming ? ` · ${upcoming} upcoming left out` : ''}
              </p>
              <ul className="hist-list">
                {fresh.slice(0, 5).map(e => (
                  <li key={flownId(e)}><b>{e.flight}</b><span>{e.dep} → {e.arr}</span><small>{day(e.date)}</small></li>
                ))}
                {fresh.length > 5 && <li className="hist-more">and {fresh.length - 5} more</li>}
              </ul>
              {newPlaces.length > 0 && (
                <p className="meta-line">It also puts {placesCount(newPlaces.length)} on My map: {placesLine(newPlaces)}.</p>
              )}
              <button type="button" className="primary" onClick={add} disabled={saving}>
                {saving ? 'Adding…' : `Add ${fresh.length} flight${fresh.length === 1 ? '' : 's'} to My flights`}
              </button>
            </>
          ) : (
            <>
              <p className="meta-line">
                {!picked.size ? 'Choose at least one name.'
                  : already.size ? 'All of these flights are already in My flights.' : 'Nothing to add for these names yet.'}
                {upcoming ? ` ${upcoming} upcoming flight${upcoming === 1 ? ' was' : 's were'} left out.` : ''}
              </p>
              {newPlaces.length > 0 && (
                <>
                  <p className="meta-line">
                    {newPlaces.length === 1 ? 'One place' : `${newPlaces.length} places`} from them {newPlaces.length === 1 ? 'isn\'t' : 'aren\'t'} on
                    My map yet: {placesLine(newPlaces)}.
                  </p>
                  <button type="button" className="primary" onClick={add} disabled={saving}>
                    {saving ? 'Adding…' : `Add ${placesCount(newPlaces.length)} to My map`}
                  </button>
                </>
              )}
            </>
          )}
        </>
      )}
      {done && (
        <div className="hist-done">
          {done.count > 0 ? (
            <p>
              <b>Added {done.count} flight{done.count === 1 ? '' : 's'}.</b> Your miles, places and planes now count them
              {done.places.length ? `, and ${placesCount(done.places.length)} ${done.places.length === 1 ? 'is' : 'are'} new on My map.` : '.'}
            </p>
          ) : (
            <p><b>Added {placesCount(done.places.length)} to My map.</b></p>
          )}
          <div className="actions">
            <button type="button" className="secondary" onClick={undo}>Undo</button>
            <button type="button" className="secondary" onClick={() => { setDone(null); }}>Other names</button>
          </div>
        </div>
      )}
      <p className="hint">
        The file is read on this phone and isn't uploaded. Only each flight's number, date and route are saved: no names,
        pass rider or ticket numbers.
      </p>
    </section>
  );
}

function AircraftSheet({ group, onClose }) {
  useEscape(onClose);
  const first = group.flights[0];
  const a = first.aircraft || {};
  const cab = group.flights.map(f => f.cabin).find(Boolean);
  const tails = [...new Set(group.flights.map(f => f.aircraft?.reg).filter(Boolean))];
  const noTail = group.flights.filter(f => !f.aircraft?.reg);
  const facts = [a.name && a.type ? a.type : null, a.manufacturer || null,
    a.engine ? `${a.engineCount ? a.engineCount + ' × ' : ''}${a.engine}` : null].filter(Boolean);
  return (
    <div className="profile-layer" onClick={onClose}>
      <div className="profile-menu ac-sheet" role="dialog" aria-label={group.label} onClick={e => e.stopPropagation()}>
        <div className="pm-head">
          <div className="pm-who">
            <span>You've flown it {group.flights.length} time{group.flights.length === 1 ? '' : 's'}</span>
            <b className="ac-name">{group.label}</b>
          </div>
          <button type="button" className="pm-close" aria-label="Close" onClick={onClose}>✕</button>
        </div>
        {facts.length > 0 && <p className="plane-facts">{facts.join(' · ')}</p>}
        {cab && (
          <div className="seat-chips plane-seats">
            {cab.classes.map(c => <span key={c.name} className="seat"><b>{c.seats != null ? c.seats : '?'}</b>{c.name}</span>)}
            {cab.total != null && <span className="seat total"><b>{cab.total}</b>Seats</span>}
          </div>
        )}
        <div className="pm-section">
          <span className="lbl">Tail numbers</span>
          {tails.length === 0 && <p className="meta-line">No tail numbers saved yet. They're saved when the airline reports the plane, usually on the day of the flight.</p>}
          {tails.map(reg => {
            const list = group.flights.filter(f => f.aircraft?.reg === reg);
            const ac = list[0].aircraft;
            return (
              <div key={reg} className="tail-card">
                <div className="tail-top">
                  <b className="tail-reg">{reg}</b>
                  <span className="meta-line">
                    {[ac.age != null ? `${ac.age} years old` : ac.built ? `Built ${ac.built}` : null, `${list.length} flight${list.length === 1 ? '' : 's'}`].filter(Boolean).join(' · ')}
                  </span>
                </div>
                {list.map(f => (
                  <div key={flownId(f)} className="tail-flight">
                    <AirlineLogo code={f.airline} size={20} /> <b>{f.flight}</b> {f.dep} → {f.arr} <span className="meta-line">{fmtDay(f.date)}</span>
                  </div>
                ))}
              </div>
            );
          })}
          {noTail.length > 0 && tails.length > 0 && (
            <p className="meta-line">{noTail.length} more flight{noTail.length === 1 ? '' : 's'} on this type without a tail number.</p>
          )}
        </div>
      </div>
    </div>
  );
}

// Year in review (My flights → Year): worked out on the phone from the logbook, no requests.
const MI = 3958.8;
function codeMiles(a, b) {
  const A = places.airportBy.get(a), B = places.airportBy.get(b);
  if (!A || !B || A[5] == null || B[5] == null) return 0;
  const r = d => d * Math.PI / 180;
  const h = Math.sin(r(B[5] - A[5]) / 2) ** 2 + Math.cos(r(A[5])) * Math.cos(r(B[5])) * Math.sin(r(B[6] - A[6]) / 2) ** 2;
  return Math.round(2 * MI * Math.asin(Math.sqrt(h)));
}
function yearStats(flown, year) {
  const list = flown.filter(f => String(f.date).startsWith(String(year)));
  if (!list.length) return null;
  const miles = list.map(f => codeMiles(f.dep, f.arr));
  const total = miles.reduce((a, b) => a + b, 0);
  const minutes = list.reduce((a, f, i) => a + (f.duration || Math.round(miles[i] / 480 * 60 + 30)), 0);
  const airports = new Set(list.flatMap(f => [f.dep, f.arr]));
  const countries = new Set([...airports].map(c => places.airportBy.get(c)?.[3]).filter(Boolean));
  const count = arr => { const m = new Map(); arr.filter(Boolean).forEach(x => m.set(x, (m.get(x) || 0) + 1)); return [...m].sort((a, b) => b[1] - a[1]); };
  const longest = list.map((f, i) => ({ f, mi: miles[i] })).sort((a, b) => b.mi - a.mi)[0];
  const months = count(list.map(f => f.date.slice(5, 7)));
  const planes = count(list.map(f => f.aircraft?.name || f.aircraft?.type));
  const places2 = count(list.map(f => f.arr));
  return {
    year, flights: list.length, miles: total, hours: Math.round(minutes / 60), airports: airports.size, countries: [...countries],
    longest, busiest: months[0], plane: planes[0], top: places2[0], aroundEarth: total / 24901,
  };
}
const MONTH_NAMES = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

function YearInReview({ flown, onToast }) {
  const years = [...new Set(flown.map(f => String(f.date).slice(0, 4)).filter(y => /^\d{4}$/.test(y)))].sort().reverse();
  const [year, setYear] = useState(years[0] || String(new Date().getFullYear()));
  const st = yearStats(flown, year);
  const city = c => places.airportBy.get(c)?.[1] || c;
  const share = async () => {
    if (!st) return;
    const c = document.createElement('canvas'); c.width = 1080; c.height = 1350;
    const x = c.getContext('2d');
    const g = x.createLinearGradient(0, 0, 0, 1350); g.addColorStop(0, '#10204A'); g.addColorStop(1, '#03060F');
    x.fillStyle = g; x.fillRect(0, 0, 1080, 1350);
    const font = (w, px) => `${w} ${px}px -apple-system, BlinkMacSystemFont, system-ui, sans-serif`;
    x.fillStyle = '#FFC94D'; x.font = font(700, 34); x.fillText('WAYPOINT · YEAR IN REVIEW', 80, 130);
    x.fillStyle = '#fff'; x.font = font(800, 150); x.fillText(String(st.year), 80, 300);
    const rows = [
      [st.flights.toLocaleString(), `flight${st.flights === 1 ? '' : 's'}`],
      [st.miles.toLocaleString(), 'miles flown'],
      [`${st.hours}`, 'hours in the air'],
      [`${st.airports}`, `airports · ${st.countries.length} countr${st.countries.length === 1 ? 'y' : 'ies'}`],
    ];
    rows.forEach(([big, small], i) => {
      x.fillStyle = '#4DA3FF'; x.font = font(800, 96); x.fillText(big, 80, 460 + i * 170);
      x.fillStyle = '#C9D4EA'; x.font = font(500, 40); x.fillText(small, 80, 515 + i * 170);
    });
    x.fillStyle = '#8E9AB3'; x.font = font(500, 36);
    if (st.longest) x.fillText(`Longest: ${st.longest.f.dep} → ${st.longest.f.arr}, ${st.longest.mi.toLocaleString()} mi`, 80, 1200);
    if (st.aroundEarth >= 0.1) x.fillText(`That's ${st.aroundEarth.toFixed(1)}× around the Earth`, 80, 1260);
    const blob = await new Promise(r => c.toBlob(r, 'image/png'));
    const file = new File([blob], `waypoint-${st.year}.png`, { type: 'image/png' });
    try {
      if (navigator.canShare?.({ files: [file] })) await navigator.share({ files: [file], title: `My ${st.year} in flights` });
      else { const a = document.createElement('a'); a.href = URL.createObjectURL(blob); a.download = file.name; a.click(); onToast('Saved the picture.'); }
    } catch {}
  };
  return (
    <section className="panel yir">
      <div className="yir-head">
        <h2>Year in review</h2>
        {years.length > 1 && (
          <select value={year} onChange={e => setYear(e.target.value)} aria-label="Year">
            {years.map(y => <option key={y} value={y}>{y}</option>)}
          </select>
        )}
      </div>
      {!st ? <p className="meta-line">No flights logged in {year} yet.</p> : (
        <>
          <div className="yir-grid">
            <div><b>{st.flights}</b><span>flight{st.flights === 1 ? '' : 's'}</span></div>
            <div><b>{st.miles.toLocaleString()}</b><span>miles</span></div>
            <div><b>{st.hours}</b><span>hours in the air</span></div>
            <div><b>{st.airports}</b><span>airports</span></div>
            <div><b>{st.countries.length}</b><span>countr{st.countries.length === 1 ? 'y' : 'ies'}</span></div>
            <div><b>{st.aroundEarth.toFixed(1)}×</b><span>around the Earth</span></div>
          </div>
          <ul className="yir-facts">
            {st.longest?.mi > 0 && <li>Longest flight: <b>{city(st.longest.f.dep)} → {city(st.longest.f.arr)}</b>, {st.longest.mi.toLocaleString()} miles ({st.longest.f.flight})</li>}
            {st.busiest && <li>Busiest month: <b>{MONTH_NAMES[Number(st.busiest[0]) - 1]}</b> ({st.busiest[1]} flight{st.busiest[1] === 1 ? '' : 's'})</li>}
            {st.top && st.top[1] > 1 && <li>Most visited: <b>{city(st.top[0])}</b> ({st.top[1]} times)</li>}
            {st.plane && <li>Favorite plane: <b>{st.plane[0]}</b> ({st.plane[1]} flight{st.plane[1] === 1 ? '' : 's'})</li>}
            {st.countries.length > 0 && <li>Countries: {st.countries.map(cc => `${flagOf(cc)} ${countryName(cc)}`).join(', ')}</li>}
          </ul>
          <div className="actions"><button type="button" className="secondary" onClick={share}>Share as a picture</button></div>
        </>
      )}
    </section>
  );
}

function FlightLog({ settings, flown, setFlown, onToast }) {
  usePlaces();
  const [view, setView] = usePersisted('log.view', 'places');
  const [openAc, setOpenAc] = useState(null);
  const [adding, setAdding] = useState(false);
  const [importing, setImporting] = useState(false);
  const [q, setQ] = useState({ airline: settings.homeAirline || 'DL', number: '', date: todayISO() });
  const [found, setFound] = useState({ status: 'idle' });
  const [manual, setManual] = useState(null);
  const sorted = flown.slice().sort((a, b) => (b.date + b.time).localeCompare(a.date + a.time));
  const has = f => flown.some(x => flownId(x) === flownId(f));
  const save = f => {
    if (has(f)) { onToast(`${f.flight} on ${fmtDay(f.date)} is already in My flights.`); return; }
    track('log:add');
    setFlown(list => [...list, f]);
    onToast(`Saved ${f.flight} ${f.dep}→${f.arr} to My flights.`);
  };
  const remove = async f => {
    if (!await askConfirm(`Remove ${f.flight} ${f.dep}→${f.arr} on ${fmtDay(f.date)} from My flights?`)) return;
    const left = flown.filter(x => flownId(x) !== flownId(f));
    setFlown(list => list.filter(x => flownId(x) !== flownId(f)));
    onToast({ text: `Removed ${f.flight} from My flights.`, back: `${f.flight} is back in My flights.`, undo: () => setFlown(list => putBack(list, flown, left, flownId)) });
  };
  const find = async e => {
    e.preventDefault();
    if (!q.airline || !q.number) return;
    setFound({ status: 'loading' });
    try {
      const d = await apiCached('/api/flight', { flight: q.airline + q.number, date: q.date }, settings, 24 * 3600e3);
      setFound(d.legs?.length ? { status: 'done', d } : { status: 'none' });
    } catch (err) {
      setFound({ status: 'none', error: err.message });
    }
  };

  // Places: country, then cities, counting every flight that touched them.
  const visits = new Map();
  sorted.forEach(f => [f.dep, f.arr].forEach(code => {
    const ap = airportOf(code);
    const cc = ap.country || '??';
    if (!visits.has(cc)) visits.set(cc, new Map());
    const cities = visits.get(cc);
    const key = `${ap.city}|${code}`;
    if (!cities.has(key)) cities.set(key, { city: ap.city, code, flights: [] });
    if (!cities.get(key).flights.includes(f)) cities.get(key).flights.push(f);
  }));
  const countryList = [...visits.entries()].map(([cc, cities]) => ({
    cc, cities: [...cities.values()].sort((a, b) => b.flights.length - a.flights.length || a.city.localeCompare(b.city)),
    flights: new Set([...cities.values()].flatMap(c => c.flights)).size,
  })).sort((a, b) => b.flights - a.flights || countryName(a.cc).localeCompare(countryName(b.cc)));

  const acGroups = [...sorted.reduce((m, f) => {
    const label = aircraftLabel(f.aircraft);
    if (!m.has(label)) m.set(label, { label, flights: [] });
    m.get(label).flights.push(f);
    return m;
  }, new Map()).values()].sort((a, b) => b.flights.length - a.flights.length || a.label.localeCompare(b.label));

  const miles = sorted.reduce((n, f) => n + flightMiles(f), 0);
  const flightRow = f => (
    <div key={flownId(f)} className="log-flight">
      <AirlineLogo code={f.airline} size={28} />
      <div className="log-flight-main">
        <div><b>{f.flight}</b> <span className="log-route">{f.dep} → {f.arr}</span></div>
        <div className="meta-line">
          {[fmtDay(f.date), tm(f.time) || null, aircraftLabel(f.aircraft) !== 'Aircraft not listed' ? aircraftLabel(f.aircraft) : null, f.aircraft?.reg || null].filter(Boolean).join(' · ')}
        </div>
      </div>
      <button type="button" className="link" onClick={() => remove(f)} aria-label={`Remove ${f.flight}`}>Remove</button>
    </div>
  );

  return (
    <>
      <div className="places-stats">
        <div><b>{flown.length}</b><span>flight{flown.length === 1 ? '' : 's'}</span></div>
        <div><b>{countryList.filter(c => c.cc !== '??').length}</b><span>countries</span></div>
        <div><b>{miles ? miles.toLocaleString() : '—'}</b><span>miles flown</span></div>
      </div>

      {importing ? (
        <HistoryImport settings={settings} flown={flown} setFlown={setFlown} onToast={onToast} onClose={() => setImporting(false)} />
      ) : !adding && (
        <button type="button" className="secondary add-plan" onClick={() => setImporting(true)}>Import your travel history</button>
      )}
      {!adding ? (
        <button type="button" className="secondary add-plan" onClick={() => { setImporting(false); setAdding(true); }}>+ Add a flight you took</button>
      ) : (
        <section className="panel">
          <div className="sheet-head">
            <h2>Add a flight you took</h2>
            <button type="button" className="link" onClick={() => { setAdding(false); setFound({ status: 'idle' }); setManual(null); }}>Close</button>
          </div>
          {!manual ? (
            <form onSubmit={find}>
              <div className="row">
                <AirlinePicker label="Airline" value={q.airline} onChange={v => setQ({ ...q, airline: v })} emptyLabel="Choose an airline" />
                <label className="field">
                  <span>Flight number</span>
                  <input className="code-input" value={q.number} inputMode="numeric" maxLength={5} placeholder="1234"
                    onChange={e => setQ({ ...q, number: upper(e.target.value) })} />
                </label>
              </div>
              <div className="row single">
                <label className="field"><span>Date</span>
                  <DateBox must value={q.date} max={todayISO()} onChange={date => setQ({ ...q, date })} /></label>
              </div>
              <button className="primary" type="submit" disabled={found.status === 'loading' || !q.number}>
                {found.status === 'loading' ? 'Finding…' : 'Find flight'}
              </button>
              {found.status === 'done' && found.d.legs.map(e => {
                const f = flownFromLeg(found.d.flight, found.d.date, e);
                return (
                  <div key={e.dep} className="log-found">
                    <div>
                      <b>{f.flight}</b> {f.dep} → {f.arr} <span className="meta-line">{tm(f.time)}{f.arrTime ? `–${tm(f.arrTime)}` : ''}</span>
                      <div className="meta-line">{[aircraftLabel(f.aircraft), f.aircraft.reg].filter(Boolean).join(' · ')}</div>
                    </div>
                    <button type="button" className="primary" disabled={has(f)} onClick={() => save(f)}>{has(f) ? '✓ Saved' : 'Save'}</button>
                  </div>
                );
              })}
              {found.status === 'none' && (
                <p className="meta-line warn-text">
                  {found.error ? `Couldn't find it: ${found.error}` : "Couldn't find that flight on that date."} You can add it by hand instead.
                </p>
              )}
              <button type="button" className="link" onClick={() => setManual({ from: '', to: '', type: '', reg: '' })}>Add it by hand instead</button>
            </form>
          ) : (
            <div>
              <div className="row">
                <CodeField kind="airport" label="From" value={manual.from} onChange={v => setManual({ ...manual, from: v })} />
                <CodeField kind="airport" label="To" value={manual.to} onChange={v => setManual({ ...manual, to: v })} />
              </div>
              <div className="row">
                <label className="field"><span>Aircraft (optional)</span>
                  <input value={manual.type} placeholder="Airbus A321" onChange={e => setManual({ ...manual, type: e.target.value })} /></label>
                <label className="field"><span>Tail number (optional)</span>
                  <input value={manual.reg} placeholder="N123DN" autoCapitalize="characters" onChange={e => setManual({ ...manual, reg: e.target.value.toUpperCase() })} /></label>
              </div>
              <p className="meta-line">Flight {q.airline}{q.number || '—'} {onDay(q.date)}.</p>
              <div className="actions">
                <button type="button" className="primary" disabled={!manual.from || !manual.to || !q.airline || !q.number}
                  onClick={() => {
                    save({ flight: q.airline + q.number, airline: q.airline, date: q.date, dep: manual.from, arr: manual.to, time: '', arrTime: '',
                      duration: null, aircraft: { name: manual.type.trim(), type: '', reg: manual.reg.trim() }, cabin: null, added: Date.now() });
                    setManual(null);
                  }}>Save flight</button>
                <button type="button" className="link" onClick={() => setManual(null)}>Back to search</button>
              </div>
            </div>
          )}
        </section>
      )}

      {flown.length === 0 ? (
        <div className="empty">
          No flights yet. Import your travel history or add a flight above, or tap "I flew this" on a flight you looked
          up or on Home.
        </div>
      ) : (
        <>
          <div className="segmented mode-switch" role="tablist">
            {[['places', 'Places'], ['flights', 'Flights'], ['aircraft', 'Aircraft'], ['year', 'Year']].map(([v, l]) => (
              <button type="button" key={v} role="tab" aria-selected={view === v} onClick={() => setView(v)}>{l}</button>
            ))}
          </div>
          {view === 'places' && countryList.map(c => (
            <section key={c.cc} className="panel log-country">
              <div className="places-country"><span className="flag" aria-hidden="true">{flagOf(c.cc)}</span>
                {c.cc === '??' ? 'Other' : countryName(c.cc)}<small>{c.flights} flight{c.flights === 1 ? '' : 's'}</small></div>
              {c.cities.map(city => (
                <details key={city.code} className="log-city">
                  <summary><span>{city.city} <b>{city.code}</b></span><small>{city.flights.length}</small></summary>
                  {city.flights.map(flightRow)}
                </details>
              ))}
            </section>
          ))}
          {view === 'flights' && <section className="panel">{sorted.map(flightRow)}</section>}
          {view === 'year' && <YearInReview flown={flown} onToast={onToast} />}
          {view === 'aircraft' && (
            <div className="ac-grid">
              {acGroups.map(g => {
                const tails = new Set(g.flights.map(f => f.aircraft?.reg).filter(Boolean)).size;
                return (
                  <button type="button" key={g.label} className="panel ac-card" onClick={() => setOpenAc(g)}>
                    <span className="ac-count">{g.flights.length}×</span>
                    <b>{g.label}</b>
                    <span className="meta-line">{tails ? `${tails} tail number${tails === 1 ? '' : 's'}` : 'No tail numbers yet'}</span>
                    <span className="seg-chev" aria-hidden="true">›</span>
                  </button>
                );
              })}
            </div>
          )}
          <p className="hint">My flights are saved on your account, so they show on all your devices.</p>
        </>
      )}
      {openAc && <AircraftSheet group={openAc} onClose={() => setOpenAc(null)} />}
    </>
  );
}

/* ---------- Map: places you've been ----------
 * You add places by hand (an airport or city); kept on the phone and synced to the account ('visited').
 * Same NASA imagery as the flight map, falling back to OpenStreetMap.
 */
const countryName = cc => {
  try { return new Intl.DisplayNames(['en'], { type: 'region' }).of(cc) || cc; } catch { return cc; }
};
const flagOf = cc => (/^[A-Z]{2}$/.test(cc || '') ? String.fromCodePoint(...[...cc].map(c => 0x1F1A5 + c.charCodeAt(0))) : '');
const milesBetween = (a, b) => {
  const r = Math.PI / 180;
  const h = Math.sin((b.lat - a.lat) * r / 2) ** 2 + Math.cos(a.lat * r) * Math.cos(b.lat * r) * Math.sin((b.lon - a.lon) * r / 2) ** 2;
  return Math.round(3958.8 * 2 * Math.asin(Math.sqrt(h)));
};

function PlacesWorldMap({ visited, home }) {
  const ref = React.useRef(null);
  const [failed, setFailed] = useState(false);
  const [credit, setCredit] = useState('');
  const [showCredit, setShowCredit] = useState(false);
  const key = visited.map(v => v.code).join(',') + '|' + (home ? home.code : '');
  useEffect(() => {
    if (!ref.current) return undefined;
    let map = null, watch = null, alive = true;
    loadLeaflet().then(L => {
      if (!alive || !ref.current) return;
      map = L.map(ref.current, { zoomControl: true, scrollWheelZoom: false, attributionControl: false, maxZoom: 8, minZoom: 0, zoomSnap: 0.25, worldCopyJump: true });
      map.zoomControl.setPosition('topright');
      const sources = [
        ...NASA_DAY.map(url => ({ url, opts: { maxNativeZoom: 8, maxZoom: 8 }, credit: 'Imagery: NASA Blue Marble (NASA Earth Observatory / GIBS)' })),
        { url: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png', opts: { maxZoom: 8 }, credit: '© OpenStreetMap contributors', osm: true },
      ];
      const use = n => {
        const src = sources[n];
        const layer = L.tileLayer(src.url, src.opts);
        let fails = 0;
        layer.on('tileerror', () => { if (++fails === 3 && map && n + 1 < sources.length) { map.removeLayer(layer); use(n + 1); } });
        ref.current?.classList.toggle('map-dark', Boolean(src.osm) && isDarkTheme());
        setCredit(src.credit);
        layer.addTo(map).bringToBack();
      };
      use(0);
      // Thin lines from your home airport to each place, like a travel map.
      if (home) {
        visited.filter(v => v.code !== home.code).forEach(v => {
          L.polyline(splitAtDateLine(greatCircle([home.lat, home.lon], [v.lat, v.lon], 48)), { color: '#CFE6FF', weight: 1.5, opacity: 0.55, interactive: false }).addTo(map);
        });
      }
      // Every place gets a code label; labels that would cover another are hidden until you
      // zoom in far enough to separate them (tap a dot to see its name any time).
      const marks = [];
      if (home) {
        const m = L.circleMarker([home.lat, home.lon], { radius: 7, color: '#ffffff', weight: 3, fillColor: '#F5C542', fillOpacity: 1 })
          .addTo(map).bindTooltip(home.code, { permanent: true, direction: 'top', offset: [0, -9], className: 'map-label' });
        marks.push({ m, w: 46 });
      }
      visited.filter(v => !home || v.code !== home.code).forEach(v => {
        const m = L.circleMarker([v.lat, v.lon], { radius: 6, color: '#ffffff', weight: 2.5, fillColor: '#2F8CFF', fillOpacity: 1 })
          .addTo(map).bindTooltip(v.code, { permanent: true, direction: 'top', offset: [0, -8], className: 'map-label' })
          .bindPopup(`<b>${v.city.replace(/[<>&]/g, '')}</b><br>${v.code} · ${countryName(v.country)}`, { closeButton: false, className: 'map-pop' });
        marks.push({ m, w: 46 });
      });
      const declutter = () => {
        const taken = [];
        marks.forEach(({ m, w }) => {
          const pt = map.latLngToContainerPoint(m.getLatLng());
          const box = { x1: pt.x - w / 2, x2: pt.x + w / 2, y1: pt.y - 40, y2: pt.y - 8 };
          const clash = taken.some(b => box.x1 < b.x2 + 4 && box.x2 > b.x1 - 4 && box.y1 < b.y2 + 2 && box.y2 > b.y1 - 2);
          if (clash) m.closeTooltip(); else { m.openTooltip(); taken.push(box); }
        });
      };
      map.on('zoomend moveend', declutter);
      const pts = [...visited, ...(home ? [home] : [])].map(v => [v.lat, v.lon]);
      const fit = () => {
        map.invalidateSize();
        if (pts.length > 1) map.fitBounds(L.latLngBounds(pts), { padding: [44, 28], maxZoom: 5 });
        else if (pts.length === 1) map.setView(pts[0], 4);
        else map.setView([25, -40], 0.5);
      };
      fit();
      declutter();
      if (window.ResizeObserver) {
        let last = '';
        watch = new ResizeObserver(([entry]) => {
          const { width, height } = entry.contentRect;
          const k = `${Math.round(width)}x${Math.round(height)}`;
          if (width && height && k !== last) { last = k; fit(); }
        });
        watch.observe(ref.current);
      }
    }).catch(() => setFailed(true));
    return () => { alive = false; if (watch) watch.disconnect(); if (map) map.remove(); };
  }, [key]);
  if (failed) return <div className="notice">The map couldn't load. Check your connection and try again.</div>;
  return (
    <section className="panel fl-map-card places-map-card">
      <div ref={ref} className="fl-map places-map" role="img" aria-label={`Map of ${visited.length} places you've been`} />
      {credit && (
        <button type="button" className={showCredit ? 'map-credit open' : 'map-credit'} onClick={() => setShowCredit(!showCredit)}
          aria-label="Map credits">{showCredit ? credit : 'i'}</button>
      )}
    </section>
  );
}

/* ---------- Explore: trending and top cities, with photos (server: lib/explore.js) ---------- */
function ExploreSheet({ p, settings, onClose, onFlights, onAddPlace, onMap }) {
  useEscape(onClose);
  const home = settings.homeAirport;
  return (
    <div className="profile-layer" onClick={onClose}>
      <div className="profile-menu ex-sheet" role="dialog" aria-label={p.name} onClick={e => e.stopPropagation()}>
        {p.image && <div className="ex-hero" style={{ backgroundImage: `url("${p.image}")` }} role="img" aria-label={`Photo of ${p.name}`} />}
        <button type="button" className="pm-close ex-close" aria-label="Close" onClick={onClose}>✕</button>
        <div className="ex-body">
          <div className="ex-rank">#{p.rank}</div>
          <h2>{p.name} <span className="flag" aria-hidden="true">{flagOf(p.country)}</span></h2>
          <p className="meta-line">{[p.description, p.country && !String(p.description).includes(countryName(p.country)) ? countryName(p.country) : null].filter(Boolean).join(' · ')}</p>
          {p.extract && <p className="ex-text">{p.extract}</p>}
          <div className="ex-actions">
            {home && home !== p.code && !(p.kind === 'country' && places.airportBy.get(home)?.[3] === p.country) && (
              <button type="button" className="primary" onClick={() => onFlights(p)}>
                Find flights {home} → {p.code}{p.kind === 'country' && p.airportCity ? ` (${p.airportCity})` : ''}
              </button>
            )}
            <button type="button" className={onMap(p) ? 'secondary add-plan added' : 'secondary add-plan'} disabled={onMap(p)} onClick={() => onAddPlace(p)}>
              {onMap(p) ? '✓ On your map' : "+ I've been here"}
            </button>
          </div>
          <div className="ex-links">
            {p.wikivoyage && <a href={p.wikivoyage} target="_blank" rel="noopener">Travel guide (Wikivoyage) ›</a>}
            {p.wikipedia && <a href={p.wikipedia} target="_blank" rel="noopener">More on Wikipedia ›</a>}
          </div>
          <p className="hint">Photo and text from Wikipedia (CC BY-SA). {p.kind === 'country' ? `Busiest airport: ${p.code}${p.airportCity ? ` (${p.airportCity})` : ''}` : `Main airport: ${p.code}`}.</p>
        </div>
      </div>
    </div>
  );
}

function ExploreView({ settings, visited, onAddPlace, onFlights }) {
  const [list, setList] = usePersisted('ex.list2', 'trending');
  const [st, setSt] = useState({ status: 'loading' });
  const [open, setOpen] = useState(null);
  useEffect(() => { track('map:explore'); }, []);
  useEffect(() => {
    let alive = true;
    fetch('/api/explore').then(r => (r.ok ? r.json() : Promise.reject(new Error('Explore is unavailable right now.'))))
      .then(d => alive && setSt({ status: 'done', d }))
      .catch(e => alive && setSt({ status: 'error', message: e.message }));
    return () => { alive = false; };
  }, []);
  if (st.status === 'loading') return <Loading text="Loading places to explore…" />;
  if (st.status === 'error') return <div className="error">{st.message}</div>;
  const d = st.d;
  const sec = (list === 'top' ? d.top : list === 'countries' ? d.countries : d.trending) || { list: [] };
  const items = (sec.list || []).map((p, i) => ({
    ...p, rank: i + 1,
    // Country pages show the everyday name ("United States", not "United States of America").
    name: p.kind === 'country' && p.country ? countryName(p.country) : p.name,
  }));
  const onMap = p => visited.some(v => v.code === p.code);
  const nextDay = d.next ? fmtDay(new Date(d.next).toISOString().slice(0, 10)) : null;
  return (
    <>
      {list === 'top' ? (
        <div className="ex-topbar">
          <button type="button" className="back-btn" onClick={() => setList('trending')}>‹ Trending</button>
          <b>Top cities of 2025</b>
        </div>
      ) : (
        <div className="segmented mode-switch" role="tablist">
          <button type="button" role="tab" aria-selected={list === 'trending'} onClick={() => setList('trending')}>Trending cities</button>
          <button type="button" role="tab" aria-selected={list === 'countries'} onClick={() => setList('countries')}>Trending countries</button>
        </div>
      )}
      <p className="meta-line ex-source">
        {list === 'top'
          ? <>From <a href={sec.sourceUrl} target="_blank" rel="noopener">{sec.source}</a>, based on 2025 visitor numbers. {sec.note} The 2026 list comes out around December.</>
          : <>Where travelers are looking right now: the {list === 'countries' ? 'country' : 'city'} guides read most on{' '}
            <a href={sec.sourceUrl} target="_blank" rel="noopener">Wikivoyage</a> over the last 2 weeks. Updated every 2 weeks{nextDay ? `; next update around ${nextDay}` : ''}.</>}
      </p>
      {items.length === 0 && (
        <div className="empty">{sec.error ? `This list isn't available yet: ${sec.error}` : 'Nothing here yet. Check back soon.'}</div>
      )}
      <div className="ex-list">
        {items.map(p => (
          <button type="button" key={p.code + p.rank} className={`ex-card${p.rank <= 3 ? ' podium' : ''}`} onClick={() => setOpen(p)}>
            <span className="ex-img" style={p.thumb || p.image ? { backgroundImage: `url("${p.thumb || p.image}")` } : undefined}>
              <span className="ex-num">{p.rank}</span>
            </span>
            <span className="ex-info">
              <b>{p.name} <span className="flag" aria-hidden="true">{flagOf(p.country)}</span></b>
              <span className="meta-line">{p.description || (p.country ? countryName(p.country) : '')}</span>
              <span className="ex-tags">
                <span className="ex-code">{p.kind === 'country' ? `Fly into ${p.code}` : p.code}</span>
                {onMap(p) && <span className="ok-text">✓ Been there</span>}
              </span>
            </span>
            <span className="seg-chev" aria-hidden="true">›</span>
          </button>
        ))}
      </div>
      {list !== 'top' && d.top?.list?.length > 0 && (
        <button type="button" className="ex-yearly" onClick={() => setList('top')}>
          <span><b>Top cities of 2025</b><span className="meta-line">The yearly ranking by visitor numbers (Euromonitor)</span></span>
          <span className="seg-chev" aria-hidden="true">›</span>
        </button>
      )}
      <p className="hint">Photos and descriptions from Wikipedia. Tap a place for details and flights from your home airport.</p>
      {open && (
        <ExploreSheet p={open} settings={settings} onClose={() => setOpen(null)} onMap={onMap}
          onAddPlace={p => onAddPlace(p.code)} onFlights={p => { setOpen(null); onFlights(p); }} />
      )}
    </>
  );
}

// Chips that take one line: as many as fit, then "+N more" (tap for all of them, "Show less" to fold back).
// A hidden copy of every chip measures their widths, so the line is worked out before it's drawn (no jump).
function OneLineChips({ sig, children }) {
  const items = React.Children.toArray(children);
  const n = items.length;
  const box = React.useRef(null);
  const meter = React.useRef(null);
  const [open, setOpen] = useState(false);
  const [fit, setFit] = useState(n);
  React.useLayoutEffect(() => {
    const measure = () => {
      const b = box.current, m = meter.current;
      if (!b || !m) return;
      const room = b.clientWidth;
      const gap = parseFloat(getComputedStyle(b).columnGap) || 8;
      const ws = [...m.children].map(c => c.getBoundingClientRect().width);
      const more = ws.pop(); // the last one is a "+N more" sample
      const all = ws.reduce((a, w) => a + w, 0) + gap * Math.max(0, ws.length - 1);
      if (all <= room + 0.5) { setFit(ws.length); return; }
      let used = 0, k = 0;
      for (const w of ws) {
        const next = used + (k ? gap : 0) + w;
        if (next + gap + more > room + 0.5) break;
        used = next; k++;
      }
      setFit(Math.max(1, k));
    };
    measure();
    if (typeof ResizeObserver === 'undefined') return undefined;
    const ro = new ResizeObserver(() => measure());
    ro.observe(box.current);
    return () => ro.disconnect();
  }, [sig, n]);
  const folded = !open && fit < n;
  return (
    <div className="one-line">
      <div className={`chips${folded ? ' one-line-row' : ''}`} ref={box}>
        {folded ? items.slice(0, fit) : items}
        {folded && <button type="button" className="chip more-chip" aria-expanded="false" onClick={() => setOpen(true)}>+{n - fit} more</button>}
        {open && fit < n && <button type="button" className="chip more-chip" aria-expanded="true" onClick={() => setOpen(false)}>Show less</button>}
      </div>
      <div className="chips one-line-meter" ref={meter} aria-hidden="true">
        {items}
        <span className="chip more-chip">+{n} more</span>
      </div>
    </div>
  );
}

function PlacesTab({ settings, active, onExplore, savedTrips = [], onRemoveTrip, onPlan }) {
  const { toast } = React.useContext(LoadsCtx);
  usePlaces();
  const [visited, setVisited] = usePersisted('visited', []);
  const [view, setView] = usePersisted('map.view', 'mine');
  const [adding, setAdding] = useState('');
  const [note, setNote] = useState('');
  const row = code => places.airportBy.get(code);
  const toPlace = code => {
    const r = row(code);
    return r && r[5] != null ? { code, city: r[1], name: r[2], country: r[3], lat: r[5], lon: r[6] } : null;
  };
  const homeRow = settings.homeAirport ? toPlace(settings.homeAirport) : null;
  const add = async code => {
    if (!code) return;
    track('map:add');
    let p = toPlace(code);
    if (!p) {
      // Not in the saved list (or the list has no coordinates): ask the server for this one.
      try {
        const info = (await fetch(`/api/airport?codes=${code}`).then(r => r.json()))[code];
        if (info && info.lat != null) p = { code, city: info.city || info.name || code, name: info.name || '', country: info.country || '', lat: info.lat, lon: info.lon };
      } catch {}
    }
    if (!p) { setNote(`Couldn't find ${code} on the map. Check your connection and try again.`); return; }
    if (visited.some(v => v.code === code)) { setNote(`${p.city} (${code}) is already on your map.`); setAdding(''); return; }
    setVisited(vs => [...vs, { ...p, added: Date.now() }]);
    setNote(`Added ${p.city} (${code}).`);
    setAdding('');
  };
  const remove = async v => {
    if (!await askConfirm(`Remove ${v.city} (${v.code}) from your map?`)) return;
    const left = visited.filter(x => x.code !== v.code);
    setVisited(vs => vs.filter(x => x.code !== v.code));
    toast({ text: `Removed ${v.city} from your map.`, back: `${v.city} is back on your map.`, undo: () => setVisited(vs => putBack(vs, visited, left, x => x.code)) });
  };
  const countries = [...new Set(visited.map(v => v.country).filter(Boolean))];
  const farthest = homeRow && visited.length
    ? visited.reduce((best, v) => { const m = milesBetween(homeRow, v); return m > best.m ? { v, m } : best; }, { v: null, m: 0 })
    : null;
  const groups = countries
    .map(cc => ({ cc, list: visited.filter(v => v.country === cc).sort((a, b) => a.city.localeCompare(b.city)) }))
    .sort((a, b) => b.list.length - a.list.length || countryName(a.cc).localeCompare(countryName(b.cc)));
  const viewSwitch = (
    <div className="segmented mode-switch" role="tablist">
      {!IN_APP && <button type="button" role="tab" aria-selected={view === 'mine'} onClick={() => setView('mine')}>My map</button>}
      <button type="button" role="tab" aria-selected={view === 'explore'} onClick={() => setView('explore')}>Explore</button>
      <button type="button" role="tab" aria-selected={view === 'trips'} onClick={() => setView('trips')}>Saved trips</button>
    </div>
  );
  if (view === 'trips') {
    return (
      <>
        {viewSwitch}
        {savedTrips.length === 0 ? (
          <section className="panel home-empty">
            <h2>No saved trips yet</h2>
            <p className="meta-line">Ask Waypoint can plan a trip for you: say something like "somewhere sunny and not too busy with good food" and save the itinerary you like.</p>
            <div className="home-go"><button type="button" className="primary" onClick={onPlan}>Plan a trip</button></div>
          </section>
        ) : (
          <>
            <button type="button" className="secondary add-plan" onClick={onPlan}>+ Plan another trip</button>
            <div className="plan-picks saved-trips">
              {savedTrips.map(t => (
                <TripIdea key={t.id} pick={t} home={settings.homeAirport}
                  onFlights={code => onExplore({ from: settings.homeAirport, to: code, date: todayISO() })}
                  onRemove={() => onRemoveTrip(t.id)} />
              ))}
            </div>
            <p className="hint">Saved on your account. Typical weather and seasons, not a forecast.</p>
          </>
        )}
      </>
    );
  }
  if (view === 'explore') {
    return (
      <>
        {viewSwitch}
        {active && <ExploreView settings={settings} visited={visited} onAddPlace={add}
          onFlights={p => onExplore({ from: settings.homeAirport, to: p.code, date: todayISO() })} />}
      </>
    );
  }
  return (
    <>
      {viewSwitch}
      <div className="places-stats">
        <div><b>{visited.length}</b><span>place{visited.length === 1 ? '' : 's'}</span></div>
        <div><b>{countries.length}</b><span>countr{countries.length === 1 ? 'y' : 'ies'}</span></div>
        <div><b>{farthest && farthest.v ? `${farthest.m.toLocaleString()}` : '—'}</b><span>{farthest && farthest.v ? `mi to ${farthest.v.code}, farthest` : 'farthest from home'}</span></div>
      </div>
      {active && <PlacesWorldMap visited={visited} home={homeRow} />}
      <section className="panel">
        <h2>Add a place</h2>
        <p className="meta-line">Type an airport code or a city, then pick it from the list.</p>
        <div className="place-add">
          <CodeField kind="airport" label="Airport or city" value={adding} placeholder="" allowEmpty
            onChange={v => { setAdding(v); setNote(''); }} />
          <button type="button" className="primary" disabled={!adding} onClick={() => add(adding)}>Add to map</button>
        </div>
        {note && <p className="meta-line" role="status">{note}</p>}
      </section>
      {visited.length === 0 ? (
        <div className="empty">No places yet. Add the airports or cities you've been to and they'll show on the map.</div>
      ) : (
        <section className="panel">
          <h2>Your places</h2>
          {groups.map(g => (
            <div key={g.cc} className="places-group">
              <div className="places-country"><span className="flag" aria-hidden="true">{flagOf(g.cc)}</span>{countryName(g.cc)}<small>{g.list.length}</small></div>
              <OneLineChips sig={g.list.map(v => v.code).join(',')}>
                {g.list.map(v => (
                  <button type="button" key={v.code} className="chip place-chip" onClick={() => remove(v)} aria-label={`Remove ${v.city}`}>
                    {v.city} <b>{v.code}</b> <span aria-hidden="true">✕</span>
                  </button>
                ))}
              </OneLineChips>
            </div>
          ))}
          <p className="hint">Tap a place to remove it. Your places are saved on your account, so they show on all your devices.</p>
        </section>
      )}
    </>
  );
}

// Plane details, prominent like Soar: the aircraft name big, then tail number, age and seats.
function PlaneCard({ e }) {
  const ac = e.aircraft || {};
  const cab = e.cabin;
  const name = ac.name || ac.type;
  const facts = [
    ac.name && ac.type ? ac.type : null,
    ac.reg ? `Tail ${ac.reg}` : null,
    ac.age != null ? `${ac.age} years old` : ac.built ? `Built ${ac.built}` : null,
    ac.engine ? `${ac.engineCount ? ac.engineCount + ' × ' : ''}${ac.engine}` : null,
  ].filter(Boolean);
  return (
    <section className="panel plane-card">
      <h2>Plane details</h2>
      {name ? (
        <>
          <div className="plane-name">{name}</div>
          {facts.length > 0 && <div className="plane-facts">{facts.join(' · ')}</div>}
        </>
      ) : (
        <p className="meta-line">The aircraft type isn't listed for this flight yet.</p>
      )}
      {cab && (
        <>
          <div className="seat-chips plane-seats">
            {cab.classes.map(c => (
              <span key={c.name} className="seat"><b>{c.seats != null ? c.seats : '?'}</b>{c.name}</span>
            ))}
            {cab.total != null && <span className="seat total"><b>{cab.total}</b>Seats</span>}
          </div>
          <p className="hint">
            {cab.checked ? 'Confirmed layout for this aircraft type.' : 'Typical layout for this aircraft type.'}
            {' '}The exact plane on the day can differ.{cab.note ? ` ${cab.note}` : ''}
          </p>
        </>
      )}
    </section>
  );
}

// Flight time: what the timetable planned, what's expected now, and what it actually took, so they can be
// compared. "In the air" means wheels up to wheels down (runway times); when a service only reports when the
// plane left and arrived, that's shown instead and labelled so. All from the flight lookup already made.
function FlightTime({ e }) {
  useLiveClock();
  const a = e.airTime;
  if (!a || (!a.planned && !a.expected && !a.air && !a.gate)) return null;
  const range = (x, y) => (x && y ? `${tm(x)} → ${tm(y)}` : '');
  const actual = a.air != null ? { min: a.air, what: 'wheels up to wheels down', from: range(a.up, a.down) }
    : a.gate != null ? { min: a.gate, what: 'left to arrived', from: range(a.out, a.in) } : null;
  // Compare like with like: wheels-to-wheels against FlightAware's planned air time when there is one,
  // otherwise against the timetable (which also counts taxiing, so flights in the air often "beat" it).
  const base = actual && a.air != null && a.plannedAir ? a.plannedAir : a.planned;
  const diff = actual && base ? actual.min - base : a.expected != null && a.planned ? a.expected - a.planned : null;
  const tone = diff == null || Math.abs(diff) < 1 ? '' : diff > 0 ? 'late' : 'early';
  const since = a.sinceMs ? Math.max(0, Math.round((Date.now() - a.sinceMs) / 60000)) : null;
  const row = (label, min, sub, tone) => (
    <div className="ft-row">
      <span className="ft-lbl">{label}</span>
      <span className={`ft-val${tone ? ` ${tone}` : ''}`}>{min != null ? fmtDur(min) : '—'}</span>
      {sub && <span className="ft-sub">{sub}</span>}
    </div>
  );
  return (
    <section className="panel ft">
      <h2>Flight time</h2>
      {row('Scheduled', a.planned, [range(a.plannedFrom, a.plannedTo), 'gate to gate'].filter(Boolean).join(' · '))}
      {a.plannedAir != null && row('Planned in the air', a.plannedAir, 'wheels up to wheels down')}
      {!a.landed && a.expected != null && row('Expected now', a.expected,
        a.expectedKind === 'air' ? 'wheels up to wheels down, latest estimate' : 'from the latest times', tone)}
      {actual && row('Actual', actual.min, [actual.from, actual.what].filter(Boolean).join(' · '), tone)}
      {!a.landed && since != null && (
        <p className="meta-line">{a.sinceKind === 'air' ? `In the air for ${fmtDur(since)} so far (wheels up ${tm(a.up)})` : `On its way for ${fmtDur(since)} so far (left ${tm(a.out)})`}</p>
      )}
      {diff != null && Math.abs(diff) >= 1 && (
        <p className={`ft-diff ${diff > 0 ? 'late' : 'early'}`}>
          {actual ? (diff > 0 ? `Took ${fmtDur(diff)} longer` : `${fmtDur(-diff)} quicker`) : (diff > 0 ? `Expected ${fmtDur(diff)} longer` : `Expected ${fmtDur(-diff)} quicker`)}
          {' than '}{base === a.plannedAir && actual ? 'planned in the air' : 'scheduled'}
        </p>
      )}
      {actual && a.air == null && a.landed && <p className="hint">No runway times for this flight, so this is from when it left to when it arrived.</p>}
      {actual && a.air != null && base === a.planned && <p className="hint">The schedule counts taxiing too, so time in the air is usually shorter.</p>}
    </section>
  );
}

function LegDetail({ e, checked, flight, actions, settings }) {
  const t = e.times;
  const depBest = t.actDep || t.estDep;
  const arrBest = t.actArr || t.estArr;
  const statusLabel = e.status ? STATUS[e.status] || e.status : null;
  const cab = e.cabin;
  const ac = e.aircraft;
  return (
    <>
    <FlightHero e={e} flight={flight || ''}>{actions}</FlightHero>
    <div className="leg-cols"><div className="leg-a">
    {flight && (
      <section className="panel standby">
        {(() => {
          const seg = {
            flight, date: e.times.schedDep?.date, dep: e.dep, arr: e.arr, airline: e.airline,
            time: e.airlineSchedule?.schedDep || e.times.schedDep?.time, depAbs: e.depAbs, aircraft: e.aircraft?.type,
          };
          return <><StandbyPanel seg={seg} /><FlightLoads seg={seg} /></>;
        })()}
      </section>
    )}
    {flight && settings?.hasLive && (
      <section className="panel price-panel">
        <LivePrice dep={e.dep} arr={e.arr} date={e.times.schedDep?.date} flights={[flight]} settings={settings} />
      </section>
    )}
    <FlightProgress e={e} />
    <FlightTime e={e} />
    </div><div className="leg-b">
    <PlaneCard e={e} />
    <FlightMap e={e} />
    <article className="panel detail">
      {checked && <ScheduleCheck e={e} />}

      <KV rows={[
        ['Operated as', e.codeshareOf],
        ['Schedule data updated', e.scheduleUpdated ? fmtDay(e.scheduleUpdated) : null],
      ]} />

      {e.inbound && (
        <section className="sub">
          <h3>Where's my plane</h3>
          <p className={e.inbound.likelyDelay ? 'warn-text' : 'ok-text'}>
            {e.aircraft.reg} is coming in as {e.inbound.flight} from {e.inbound.from}, expected at {e.dep} at {tm(e.inbound.expectedArr)}
            {e.inbound.lateBy > 5 ? ` (${fmtDur(e.inbound.lateBy)} late)` : ''}.
            {e.inbound.likelyDelay
              ? ` That likely delays this flight by about ${e.inbound.likelyDelay} minutes.`
              : ' That leaves enough time to turn the plane around.'}
          </p>
          <p className="hint">The most common cause of delays is a late incoming plane. This uses the airline's schedule for that aircraft.</p>
        </section>
      )}

      {e.position && (
        <section className="sub">
          <h3>In flight</h3>
          <KV rows={[
            ['Altitude', e.position.altFt != null ? `${e.position.altFt.toLocaleString()} ft` : null],
            ['Ground speed', e.position.speedKt != null ? `${e.position.speedKt} kt` : null],
            ['Heading', e.position.heading != null ? `${Math.round(e.position.heading)}°` : null],
            ['Time to arrival', e.position.etaMin != null ? fmtDur(e.position.etaMin) : null],
          ]} />
        </section>
      )}

      <section className="sub">
        <h3>Priority Pass lounges</h3>
        <LoungeList code={e.dep} title={`${e.dep} (departure)`} />
        <LoungeList code={e.arr} title={`${e.arr} (arrival)`} />
      </section>

      <section className="sub">
        <h3>Weather</h3>
        <div className="wx-grid">
          <WeatherBlock title={e.dep} w={e.weather?.dep} when="departure" />
          <WeatherBlock title={e.arr} w={e.weather?.arr} when="arrival" />
        </div>
      </section>
    </article>
    </div></div>
    </>
  );
}

// Plan segments from a /api/flight answer (one per leg).
const segsFromFlight = d => d.legs.map(e => ({
  flight: d.flight, airline: e.airline, dep: e.dep, arr: e.arr,
  date: e.times.schedDep?.date || d.date, time: e.airlineSchedule?.schedDep || e.times.schedDep?.time,
  arrTime: e.airlineSchedule?.schedArr || e.times.schedArr?.time, depAbs: e.depAbs, arrAbs: e.arrAbs,
  arrDate: e.times.schedArr?.date, aircraft: e.aircraft?.type,
}));

// Home's + button: look up a flight by number and add it straight to Home.
function QuickAdd({ settings, onAdd, inPlan, onClose, onRoutes }) {
  useEscape(onClose);
  const [q, setQ] = useState({ airline: settings.homeAirline || 'DL', number: '', date: todayISO() });
  const [st, setSt] = useState({ status: 'idle' });
  const numRef = React.useRef(null);
  useEffect(() => { setTimeout(() => numRef.current?.focus(), 250); }, []);
  const find = async e => {
    e.preventDefault();
    if (!q.airline || !q.number) return;
    setSt({ status: 'loading' });
    try {
      const d = await apiCached('/api/flight', { flight: q.airline + q.number, date: q.date }, settings, 5 * 60e3);
      setSt(d.legs?.length ? { status: 'done', d } : { status: 'error', message: d.message || `No ${q.airline}${q.number} found ${onDay(q.date)}.` });
    } catch (err) {
      setSt({ status: 'error', message: err.message });
    }
  };
  return (
    <div className="profile-layer" onClick={onClose}>
      <div className="profile-menu quick-add" role="dialog" aria-label="Add a flight to your trips" onClick={e => e.stopPropagation()}>
        <div className="pm-head">
          <b className="qa-title">Add a flight</b>
          <button type="button" className="pm-close" aria-label="Close" onClick={onClose}>✕</button>
        </div>
        <form onSubmit={find}>
          <div className="row">
            <AirlinePicker label="Airline" value={q.airline} onChange={v => setQ({ ...q, airline: v })} emptyLabel="Choose an airline" />
            <label className="field">
              <span>Flight number</span>
              <input ref={numRef} className="code-input" value={q.number} inputMode="numeric" maxLength={5} placeholder="1234"
                onChange={e => setQ({ ...q, number: upper(e.target.value) })} />
            </label>
          </div>
          <div className="row single">
            <label className="field"><span>Date</span>
              <DateBox must value={q.date} onChange={date => setQ({ ...q, date })} /></label>
          </div>
          <button className="primary" type="submit" disabled={st.status === 'loading' || !q.number || (!settings.hasAirLabs && !settings.hasAdb)}>
            {st.status === 'loading' ? 'Finding…' : 'Find flight'}
          </button>
        </form>
        {st.status === 'error' && <p className="meta-line warn-text">{st.message}</p>}
        {st.status === 'done' && (() => {
          const segs = segsFromFlight(st.d);
          const added = inPlan(segs);
          return (
            <div className="log-found qa-found">
              <div>
                <AirlineLogo code={segs[0].airline || st.d.flight.slice(0, 2)} size={26} />
                <div>
                  <b>{st.d.flight}</b> {segs[0].dep} → {segs[segs.length - 1].arr}
                  <div className="meta-line">{dayLabel(segs[0].date)}{segs[0].time ? ` · ${tm(segs[0].time)}` : ''}{segs[segs.length - 1].arrTime ? `–${tm(segs[segs.length - 1].arrTime)}` : ''}</div>
                </div>
              </div>
              <button type="button" className="primary" disabled={added} onClick={() => { onAdd({ segments: segs }); onClose(); }}>
                {added ? 'In your trips' : 'Add to trips'}
              </button>
            </div>
          );
        })()}
        <div className="pm-links">
          <button type="button" onClick={() => { onClose(); onRoutes(); }}>
            <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" aria-hidden="true"><path d="M5 19c3-9 11-5 14-14M5 19a2 2 0 1 0 0-.01M19 5a2 2 0 1 0 0-.01" /></svg>
            Don't know the flight? Search routes<span className="seg-chev" aria-hidden="true">›</span>
          </button>
        </div>
      </div>
    </div>
  );
}

// Flights looked up on this phone today (and later dates looked up today), newest first, 8 at most.
const RECENT_FLIGHTS = 'wp.recentFlights';
function loadRecentFlights() {
  try {
    const t = todayISO();
    return (JSON.parse(localStorage.getItem(RECENT_FLIGHTS) || '[]') || []).filter(r => r && r.flight && (r.date >= t || new Date(r.at).toDateString() === new Date().toDateString())).slice(0, 8);
  } catch (e) { return []; }
}
function saveRecentFlight(item) {
  const list = [item, ...loadRecentFlights().filter(r => !(r.flight === item.flight && r.date === item.date))].slice(0, 8);
  try { localStorage.setItem(RECENT_FLIGHTS, JSON.stringify(list)); } catch (e) {}
  return list;
}

// The longest hint that fits its box: a search box beside a date chip is narrow on smaller iPhones, and
// "Flight number, like DL12" cut off mid-word (Dec 2026). Re-measured when the box changes size.
function useFittingHint(ref, hints) {
  const [hint, setHint] = useState(hints[0]);
  useEffect(() => {
    const el = ref.current;
    if (!el || !window.ResizeObserver) return undefined;
    const ctx = document.createElement('canvas').getContext('2d');
    const fit = () => {
      const cs = getComputedStyle(el);
      ctx.font = `${cs.fontWeight} ${cs.fontSize} ${cs.fontFamily}`;
      const room = el.clientWidth - 4;
      setHint(hints.find(h => ctx.measureText(h).width <= room) || hints[hints.length - 1]);
    };
    const ro = new ResizeObserver(fit);
    ro.observe(el);
    fit();
    return () => ro.disconnect();
  }, []);
  return hint;
}

// useFittingHint for text that changes: the longest of `options` that fits the element on one line, measured again
// when its width or the options change. For fixed-height lines (the dock's flight bar) that must not wrap or "…".
function useFitText(ref, options) {
  const key = options.join('\n');
  const [pick, setPick] = useState(options[0]);
  useEffect(() => {
    const el = ref.current;
    if (!el || !window.ResizeObserver) { setPick(options[0]); return undefined; }
    const ctx = document.createElement('canvas').getContext('2d');
    const fit = () => {
      const cs = getComputedStyle(el);
      ctx.font = `${cs.fontWeight} ${cs.fontSize} ${cs.fontFamily}`;
      const room = el.clientWidth - 2;
      setPick(options.find(h => ctx.measureText(h).width <= room) || options[options.length - 1]);
    };
    const ro = new ResizeObserver(fit);
    ro.observe(el);
    fit();
    return () => ro.disconnect();
  }, [key]);
  return pick;
}

// Flights opens with your own flights and what leaves from home next (Dec 2026), not an empty page. No lookups here: your
// flights show what Home last heard, and the departures are this phone's copy of the board, with its time, when it has
// one from today; else one tap opens the board.
function flightsAhead(plans, status, now) {
  const seen = new Set();
  return plans.flatMap(p => p.options.flatMap(o => o.segments)).filter(s => !seen.has(segKey(s)) && seen.add(segKey(s)))
    .map(s => {
      const live = liveOfSeg(status, s);
      const dep = segLeavesAt(s, live) || Date.parse(`${s.date}T23:59:00Z`);
      return { s, live, dep, lands: segLandsAt(s, live) || dep + 864e5 };
    })
    .filter(x => x.lands > now).sort((a, b) => a.dep - b.dep).slice(0, 5);
}
function FlightsStart({ plans, status, settings, onOpen, onBoard }) {
  useLiveClock();
  const now = Date.now();
  const mine = flightsAhead(plans, status, now);
  const home = settings.homeAirport;
  const airline = settings.homeAirline || '';
  // The board DeparturesTab saved on this phone for the same airport, airline and day (any time of day).
  const saved = home ? peekCached('/api/departures', { airport: home, airline, date: todayISO(), after: '', before: '', maxAgeDays: settings.maxAgeDays }, settings) : null;
  const next = saved ? (saved.v.flights || []).map(x => ({ x, at: (x.depAbs || 0) + ((x.live && x.live.delayed) || 0) * 60e3 }))
    .filter(y => y.at > now && !/cancel/i.test(String((y.x.live && y.x.live.status) || ''))).sort((a, b) => a.at - b.at).slice(0, 4) : [];
  const ap = useAirports([home, ...mine.flatMap(({ s }) => [s.dep, s.arr]), ...next.map(y => y.x.arr)].filter(Boolean));
  const city = c => (ap[c] && ap[c].city) || c;
  return (
    <>
      {mine.length > 0 && (
        <section className="recent-flights">
          <h2 className="sec-title">Your flights</h2>
          <ul className="list-panel">
            {mine.map(({ s, live }) => {
              const st = live ? flightStatus({ status: live.status, depAbs: live.depAbs || s.depAbs, arrAbs: live.arrAbs || s.arrAbs, depDelay: live.delay, arrDelay: live.arrDelay, live: true, schedArrAbs: live.schedArrAbs })
                : flightStatus({ depAbs: s.depAbs, arrAbs: s.arrAbs });
              const said = /^(Scheduled|On time)$/.test(st.label) ? '' : st.label;
              return (
                <li key={segKey(s)}>
                  <button type="button" className="lp-row" onClick={() => onOpen(s)}>
                    <AirlineLogo code={s.flight.slice(0, 2)} size={30} />
                    <span className="lp-main">
                      <b>{s.flight}, {city(s.dep)} to {city(s.arr)}</b>
                      <small>{[dayLabel(s.date), tm((live && live.est) || s.time), live && live.gate && `gate\u00a0${live.gate}`].filter(Boolean).join(', ')}</small>
                      {said && <span className={`tp-status t-${st.tone}`}>{said}</span>}
                    </span>
                  </button>
                </li>
              );
            })}
          </ul>
        </section>
      )}
      {home && (
        <section className="recent-flights">
          <h2 className="sec-title">{next.length ? `Leaving ${city(home)} next` : `At ${city(home)}`}</h2>
          {next.length > 0 && (
            <>
              <ul className="list-panel">
                {next.map(({ x }) => (
                  <li key={x.flight + x.depTime}>
                    <button type="button" className="lp-row" onClick={() => onOpen({ flight: x.flight.replace(/\s/g, ''), date: x.depDate || todayISO() })}>
                      <span className="lp-time">{tm((x.live && (x.live.actual || x.live.estimated)) || x.depTime)}</span>
                      <span className="lp-main">
                        <b>{city(x.arr)}</b>
                        <small>{[x.flight, x.live && x.live.gate && `gate\u00a0${x.live.gate}`].filter(Boolean).join(', ')}</small>
                      </span>
                      <svg className="lp-chev" viewBox="0 0 24 24" aria-hidden="true"><path d="M9 6l6 6-6 6" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round" /></svg>
                    </button>
                  </li>
                ))}
              </ul>
              <p className="hint">As this phone saw it {ago(saved.t)}.</p>
            </>
          )}
          <div className="actions fill">
            <button type="button" className="secondary" data-haptic onClick={() => onBoard('dep')}>{next.length ? 'All departures' : 'Departures'}</button>
            <button type="button" className="secondary" data-haptic onClick={() => onBoard('arr')}>Arrivals</button>
          </div>
        </section>
      )}
    </>
  );
}

function FlightTab({ settings, plans, homeStatus, onBoard, request, onLoads, onTravelSite, onAddPlan, inPlan, onFlew, isFlown, hasAlerts, onFlightAlerts }) {
  const [airline, setAirline] = usePersisted('f.airline', settings.homeAirline || 'DL');
  const [number, setNumber] = usePersisted('f.number', '');
  const [date, setDate] = usePersisted('f.date', todayISO());
  const [state, setState] = usePersisted('f.state', { status: 'idle' });
  const [query, setQuery] = useState(() => (number ? `${airline}${number}` : ''));
  const [recent, setRecent] = useState(loadRecentFlights);
  const queryRef = React.useRef(null);
  const queryHint = useFittingHint(queryRef, ['Flight number, like DL1234', 'Flight, like DL1234', 'Like DL1234']);
  // "Looked up today": each finished lookup is remembered on this phone (flight, route, time, gate, status).
  useEffect(() => {
    if (state.status !== 'done' || !state.data || !state.data.legs || !state.data.legs.length) return;
    const d0 = state.data, e = d0.legs[0], last = d0.legs[d0.legs.length - 1], st = statusOfLeg(e);
    const item = { flight: d0.flight, date: d0.date, dep: e.dep, arr: last.arr, time: e.airlineSchedule?.schedDep || e.times?.schedDep?.time,
      gate: e.gates?.depGate || '', label: st.label, tone: st.tone, at: Date.now() };
    setRecent(saveRecentFlight(item));
  }, [state.data]);
  const resultsRef = React.useRef(null);
  const [scrollTo, setScrollTo] = useState(0);
  // After a lookup, slide the page up so the flight card shows in full under the form.
  useEffect(() => {
    if (!scrollTo || state.status !== 'done') return;
    // Scroll the window by hand (iPhone ignores scroll-margin in some versions), then once
    // more after the card's pictures and map settle, in case the page grew above it.
    const go = smooth => {
      const el = resultsRef.current;
      if (!el || el.offsetParent === null) return;
      const top = el.getBoundingClientRect().top + window.scrollY - 12;
      if (Math.abs(window.scrollY - top) > 4) window.scrollTo({ top, behavior: smooth ? 'smooth' : 'auto' });
    };
    const t1 = setTimeout(() => go(true), 60);
    const t2 = setTimeout(() => go(false), 700);
    return () => { clearTimeout(t1); clearTimeout(t2); };
  }, [scrollTo, state.status]);

  async function load(al, num, d, cached) {
    if (!al || !num) {
      setState({ status: 'error', message: 'Choose an airline and enter a flight number.' });
      return;
    }
    // Seen this flight before on this phone: show that at once, then the fresh copy when it arrives.
    const saved = peekCached('/api/flight', { flight: al + num, date: d }, settings);
    if (!cached) track('flight:lookup');
    setState(saved ? { status: 'done', data: saved.v, savedAt: saved.t } : { status: 'loading' });
    if (saved) setScrollTo(Date.now());
    try {
      // Opened from Home: reuse the phone's 5-minute copy so it costs nothing extra.
      const data = cached ? await apiCached('/api/flight', { flight: al + num, date: d }, settings, 5 * 60e3)
        : await apiFresh('/api/flight', { flight: al + num, date: d }, settings);
      setState({ status: 'done', data });
      if (!saved) setScrollTo(Date.now());
    } catch (err) {
      if (saved) setState({ status: 'done', data: saved.v, savedAt: saved.t, failed: err.message });
      else setState({ status: 'error', message: err.message });
    }
  }

  useEffect(() => {
    if (!request) return;
    const m = /^([A-Z0-9]{2})(\d{1,4}[A-Z]?)$/.exec(request.flight || '');
    if (!m) return;
    setAirline(m[1]);
    setNumber(m[2]);
    setDate(request.date);
    setQuery(m[1] + m[2]);
    load(m[1], m[2], request.date, true);
  }, [request]);

  const d = state.data;
  return (
    <>
      {/* One search box (Dec 2026, the user's mock-up): "DL1234", or just "1234" for your usual airline. */}
      <form className="flight-search" onSubmit={e => {
        e.preventDefault();
        const m = /^([A-Z0-9]{2})?\s*(\d{1,4}[A-Z]?)$/.exec(upper(query).replace(/\s+/g, ''));
        if (!m) { setState({ status: 'error', message: 'Type a flight number like DL1234.' }); return; }
        const al = m[1] && /[A-Z]/.test(m[1]) ? m[1] : airline || settings.homeAirline || 'DL';
        const num = m[1] && !/[A-Z]/.test(m[1]) ? m[1] + m[2] : m[2];
        setAirline(al); setNumber(num);
        load(al, num, date);
      }}>
        <label className="fs-box">
          <svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="11" cy="11" r="6.5" fill="none" stroke="currentColor" strokeWidth="2" /><path d="M16 16l4.5 4.5" stroke="currentColor" strokeWidth="2" strokeLinecap="round" /></svg>
          <input ref={queryRef} value={query} onChange={e => setQuery(e.target.value)} placeholder={queryHint} aria-label="Flight number"
            autoCorrect="off" autoCapitalize="characters" spellCheck="false" enterKeyHint="search" />
          <label className="fs-date">
            <span aria-hidden="true">{dayLabel(date).replace(/^\w+, /, '')}</span>
            <input type="date" value={date} aria-label="Date" onClick={e => { try { e.currentTarget.showPicker(); } catch {} }} onChange={e => setDate(e.target.value || todayISO())} />
          </label>
          <button className="fs-go" type="submit" aria-label="Show flight" disabled={state.status === 'loading' || !settings.hasAirLabs}>
            {state.status === 'loading' ? <span className="spinner" aria-hidden="true" />
              : <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5 12h13M13 6l6 6-6 6" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round" /></svg>}
          </button>
        </label>
      </form>
      {state.status !== 'done' && state.status !== 'loading' && (
        <FlightsStart plans={plans} status={homeStatus} settings={settings} onBoard={onBoard} onOpen={s => {
          const m = /^([A-Z0-9]{2})(\d{1,4}[A-Z]?)$/.exec(s.flight);
          if (!m) return;
          setAirline(m[1]); setNumber(m[2]); setDate(s.date); setQuery(s.flight);
          load(m[1], m[2], s.date, true);
        }} />
      )}
      {state.status !== 'done' && state.status !== 'loading' && recent.length > 0 && (
        <section className="recent-flights">
          <h2 className="sec-title">Looked up today</h2>
          <ul className="list-panel">
            {recent.map(r => (
              <li key={r.flight + r.date}>
                <button type="button" className="lp-row" onClick={() => {
                  const m = /^([A-Z0-9]{2})(\d{1,4}[A-Z]?)$/.exec(r.flight);
                  if (!m) return;
                  setAirline(m[1]); setNumber(m[2]); setDate(r.date); setQuery(r.flight);
                  load(m[1], m[2], r.date, true);
                }}>
                  <AirlineLogo code={r.flight.slice(0, 2)} size={30} />
                  <span className="lp-main">
                    <b>{r.flight}{r.dep ? ` · ${r.dep} → ${r.arr}` : ''}</b>
                    <small>{[r.date !== todayISO() ? dayLabel(r.date) : '', r.time && tm(r.time), r.gate && `Gate ${r.gate}`].filter(Boolean).join(' · ')}</small>
                  </span>
                  {r.label && <span className={`tp-status t-${r.tone}`}>{r.label}</span>}
                </button>
              </li>
            ))}
          </ul>
        </section>
      )}

      {state.status === 'loading' && <Loading text="Loading flight, aircraft and weather…" />}
      {state.status === 'error' && <div className="error" role="alert">{state.message}</div>}

      {state.status === 'done' && (
        <section aria-live="polite" ref={resultsRef} className="flight-results">
          <div className="results-head">
            <h2>{airlineName(d.flight.slice(0, 2))} {d.flight}</h2>
            <span className="meta-line">{dayLabel(d.date)}</span>
          </div>
          {state.failed ? <p className="saved-note warn-text">Showing what this phone saved {ago(state.savedAt)}. Couldn't update: {state.failed}</p>
            : <SavedNote at={state.savedAt} />}
          {d.legs.length > 0 && (() => {
            const segs = segsFromFlight(d);
            const added = inPlan ? inPlan(segs) : false;
            return (
              <div className="flight-actions">
                {(() => {
                  const s = segs.find(x => !x.depAbs || x.depAbs > Date.now());
                  return s ? <CheckLoads seg={s} className="loads-primary" onClick={() => onTravelSite(s)} /> : null;
                })()}
                {/* The other actions in one row of small buttons, so the flight itself is on screen right away. */}
                <div className="quick-actions">
                {onAddPlan && (
                  <button type="button" className={added ? 'quick-act added' : 'quick-act'} disabled={added}
                    onClick={() => onAddPlan({ segments: segs })}>
                    <InlineIcon name={added ? 'check' : 'plus'} /><span>{added ? 'In your trips' : 'Add to trips'}</span>
                  </button>
                )}
                {(!segs[0].depAbs || segs[0].depAbs > Date.now() - 6 * 3600e3) && (
                  <button type="button" className="quick-act" onClick={() => onLoads({ segments: segs, view: 'backups' })}>
                    <InlineIcon name="routes" /><span>Backups</span>
                  </button>
                )}
                {onFlightAlerts && (() => {
                  const on = hasAlerts(segs);
                  const ended = segs[segs.length - 1].arrAbs && segs[segs.length - 1].arrAbs < Date.now();
                  // Flights on Home already get alerts automatically.
                  if ((added && !on) || (ended && !on)) return null;
                  return (
                    <button type="button" className={on ? 'quick-act added' : 'quick-act'} aria-pressed={on}
                      onClick={() => onFlightAlerts(segs, !on)} title={on ? 'Alerts on. Tap to stop.' : 'Alert me about this flight'}>
                      <InlineIcon name="bell" /><span>{on ? 'Alerts on' : 'Alert me'}</span>
                    </button>
                  );
                })()}
                {onFlew && (() => {
                  const done = isFlown(segs);
                  return (
                    <button type="button" className={done ? 'quick-act added' : 'quick-act'} disabled={done}
                      onClick={() => onFlew(segs, d.legs)}>
                      <InlineIcon name={done ? 'check' : 'flights'} /><span>{done ? 'Flown' : 'I flew this'}</span>
                    </button>
                  );
                })()}
                {segs.length === 1 && (!segs[0].depAbs || segs[0].depAbs > Date.now()) && (
                  <a className="quick-act" href={seatMapUrl(segs[0])} target="_blank" rel="noopener"
                    title={`${seatMapLabel(segs[0])}. ${seatMapHint(segs[0])}`}>
                    <InlineIcon name="map" /><span>Seat map</span>
                  </a>
                )}
                </div>
                <ListingBar flight={d.flight} date={d.date} depAbs={segs[0].depAbs} />
              </div>
            );
          })()}
          {d.message && <div className="empty">{d.message}</div>}
          {d.liveNote && <p className="meta-line">{d.liveNote}</p>}
          {(() => {
            const from = [...new Set(d.legs.map(e => e.liveSource).filter(x => x && x !== 'AirLabs'))];
            const pos = d.legs.some(e => e.position?.source === 'OpenSky');
            if (!from.length && !pos) return null;
            return (
              <p className="meta-line">
                {from.length > 0 && `Live status from ${from.join(' and ')}.`}{from.length > 0 && pos && ' '}
                {pos && 'Plane position from the OpenSky Network.'}
              </p>
            );
          })()}
          {d.adbCheck?.found === false && (
            <div className="error" role="alert">
              The airline's schedule has no {d.flight} {onDay(d.date)}. It probably doesn't operate that day,
              and Waypoint's timetable is out of date.
            </div>
          )}
          {d.adbCheck?.error && (
            <p className="meta-line">
              Couldn't check the airline's schedule for this date right now.{window.__wpAdmin ? ` (${d.adbCheck.error})` : ''}
            </p>
          )}
          {d.legs.map((e, i) => <LegDetail key={i} e={e} flight={d.flight} checked={d.adbCheck?.found === true} settings={settings} />)}
          {d.runDays?.length > 0 && d.legs.length > 0 && (
            <p className="meta-line">Scheduled on: {d.runDays.map(x => x[0].toUpperCase() + x.slice(1)).join(', ')}</p>
          )}
          <Stats stats={d.stats} />
        </section>
      )}
    </>
  );
}

/* ---------- standby odds estimate (no load data; a heuristic) ----------
 * Combines what non-rev guides consistently say: midweek and the first flights
 * of the day are easier; summer, spring break, late December and holiday
 * weekends are hardest; small regional jets and routes with few flights leave
 * fewer chances; high fares usually mean full planes.
 */
const MONTH_BASE = [50, 35, 70, 55, 50, 75, 80, 70, 35, 50, 50, 50];
const DOW_ADJ = { 0: 12, 1: 6, 2: -12, 3: -10, 4: 4, 5: 10, 6: -6 }; // Sun..Sat
const DOW_NAME = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];

const ymd = (y, m, d) => new Date(Date.UTC(y, m, d));
const nthWeekday = (y, m, dow, n) => {
  const first = ymd(y, m, 1);
  return ymd(y, m, 1 + ((7 + dow - first.getUTCDay()) % 7) + (n - 1) * 7);
};
const lastWeekday = (y, m, dow) => {
  const last = ymd(y, m + 1, 0);
  return ymd(y, m, last.getUTCDate() - ((7 + last.getUTCDay() - dow) % 7));
};
function easter(y) {
  const a = y % 19, b = Math.floor(y / 100), c = y % 100, d = Math.floor(b / 4), e = b % 4;
  const f = Math.floor((b + 8) / 25), g = Math.floor((b - f + 1) / 3), h = (19 * a + b - d - g + 15) % 30;
  const i = Math.floor(c / 4), k = c % 4, l = (32 + 2 * e + 2 * i - h - k) % 7, m = Math.floor((a + 11 * h + 22 * l) / 451);
  const month = Math.floor((h + l - 7 * m + 114) / 31) - 1, day = ((h + l - 7 * m + 114) % 31) + 1;
  return ymd(y, month, day);
}
const shift = (d, n) => new Date(d.getTime() + n * 86400000);

// [start, end, name, weight] windows for a year, US holidays and peaks.
const holidayCache = {};
function holidays(y) {
  if (holidayCache[y]) return holidayCache[y];
  const thanks = nthWeekday(y, 10, 4, 4);
  const mem = lastWeekday(y, 4, 1);
  const labor = nthWeekday(y, 8, 1, 1);
  const pres = nthWeekday(y, 1, 1, 3);
  const mlk = nthWeekday(y, 0, 1, 3);
  const eas = easter(y);
  const jul4 = ymd(y, 6, 4);
  const list = [
    [ymd(y, 0, 1), ymd(y, 0, 4), 'New Year return', 22],
    [shift(mlk, -3), mlk, 'MLK weekend', 10],
    [shift(pres, -3), pres, "Presidents' Day weekend", 14],
    [shift(eas, -3), shift(eas, 1), 'Easter weekend', 16],
    [shift(mem, -4), shift(mem, 1), 'Memorial Day weekend', 20],
    [shift(jul4, -3), shift(jul4, 3), 'July 4th', 18],
    [shift(labor, -4), shift(labor, 1), 'Labor Day weekend', 18],
    [shift(thanks, -2), shift(thanks, -1), 'Thanksgiving rush', 28],
    [thanks, thanks, 'Thanksgiving Day', 0],
    [shift(thanks, 1), shift(thanks, 4), 'Thanksgiving return', 26],
    [ymd(y, 11, 18), ymd(y, 11, 31), 'Christmas and New Year', 24],
  ];
  holidayCache[y] = list;
  return list;
}
function holidayFor(iso) {
  const d = new Date(iso + 'T00:00:00Z');
  return holidays(d.getUTCFullYear()).find(([a, b]) => d >= a && d <= b) || null;
}

function aircraftSize(code) {
  if (!code) return null;
  if (/^(A3[3-9]|A35|A38|B7[4-8]|B77|B78|A34|B76|IL9)/.test(code)) return 'wide';
  if (/^(CRJ|CR[279]|E1[3-9]|E7|E75|E17|E14|E45|DH8|AT[4-7]|SF3|B19|J31|E29|BCS1)/.test(code)) return 'regional';
  return 'mainline';
}

// Date-only part of the score, with reasons (used for "better days").
function dateScore(iso) {
  const d = new Date(iso + 'T12:00:00Z');
  const m = d.getUTCMonth();
  let score = MONTH_BASE[m];
  const reasons = [];
  if (m === 11) { score = d.getUTCDate() <= 15 ? 35 : 75; }
  if (score <= 40) reasons.push({ good: true, text: m === 11 ? 'early December is quiet' : 'a quiet month' });
  if (score >= 70) reasons.push({ good: false, text: m === 11 ? 'holiday season' : 'a busy month' });
  const dow = d.getUTCDay();
  score += DOW_ADJ[dow];
  if (DOW_ADJ[dow] <= -6) reasons.push({ good: true, text: `${DOW_NAME[dow]}s are lighter` });
  if (DOW_ADJ[dow] >= 10) reasons.push({ good: false, text: `${DOW_NAME[dow]}s are busy` });
  const h = holidayFor(iso);
  if (h) {
    score += h[3];
    reasons.push(h[3] > 0 ? { good: false, text: h[2] } : { good: true, text: `${h[2]} itself is quiet` });
  }
  return { score, reasons };
}

const level = s => (s < 40 ? 'light' : s <= 65 ? 'moderate' : 'heavy');
const LEVEL_LABEL = { light: 'Light', moderate: 'Moderate', heavy: 'Heavy' };

// Full estimate for one flight. ctx: { freq, fareRatio }
function legOdds(leg, ctx = {}) {
  const base = dateScore(leg.depDate || leg.date);
  let score = base.score;
  const reasons = [...base.reasons];
  const hour = Number((leg.depTime || leg.time || '12:00').slice(0, 2)) + Number((leg.depTime || leg.time || '12:00').slice(3, 5)) / 60;
  if (hour < 7.5) { score -= 10; reasons.push({ good: true, text: 'early flight' }); }
  else if (hour >= 15 && hour < 19) { score += 5; reasons.push({ good: false, text: 'evening rush' }); }
  else if (hour >= 21) { score -= 4; }
  const size = aircraftSize(leg.aircraft);
  if (size === 'wide') { score -= 6; reasons.push({ good: true, text: 'big plane' }); }
  if (size === 'regional') { score += 8; reasons.push({ good: false, text: 'small regional jet' }); }
  if (ctx.freq != null) {
    if (ctx.freq >= 10) { score -= 8; reasons.push({ good: true, text: `${ctx.freq} flights that day` }); }
    else if (ctx.freq <= 2) { score += 8; reasons.push({ good: false, text: ctx.freq === 1 ? 'only flight that day' : 'only 2 flights that day' }); }
  }
  if (ctx.fareRatio != null) {
    if (ctx.fareRatio >= 2) { score += 12; reasons.push({ good: false, text: 'fares are high (usually a full plane)' }); }
    else if (ctx.fareRatio >= 1.5) { score += 6; reasons.push({ good: false, text: 'fares above the cheapest' }); }
    else if (ctx.fareRatio <= 1.1) { score -= 5; reasons.push({ good: true, text: 'cheap fare (usually space)' }); }
  }
  return { score, level: level(score), reasons };
}

// Waypoint's guess, always drawn in stripes (EstBars, with the seat line below): one bar for Light, two for Moderate,
// three for Heavy, in Home's colours. compact: bars and the word on one line (boards, lists). Otherwise the reasons
// on a grey line below.
function OddsTag({ odds, compact, prefix }) {
  if (!odds) return null;
  const why = odds.reasons.slice(0, compact ? 2 : 4).map(r => r.text).join(', ');
  if (compact) {
    return (
      <span className={`odds est sc-${EST_TONE[odds.level]}`} title={`Estimate${why ? `: ${why}` : ''}`}>
        <EstBars level={odds.level} />{prefix && <i className="odds-pre">{prefix} </i>}{LEVEL_LABEL[odds.level]}
      </span>
    );
  }
  return (
    <span className={`odds-full lv-${odds.level}`}>
      <span className="odds-level"><EstBars level={odds.level} />{prefix && <i className="odds-pre">{prefix} </i>}{LEVEL_LABEL[odds.level]}</span>
      {why && <span className="odds-why">{why[0].toUpperCase() + why.slice(1)}</span>}
    </span>
  );
}

// Nearby dates with better odds, from the date part alone (no requests).
function betterDays(iso, span = 3) {
  const here = dateScore(iso).score;
  const out = [];
  for (let n = -span; n <= span; n++) {
    if (!n) continue;
    const d = addDays(iso, n);
    if (d < todayISO()) continue;
    const s = dateScore(d).score;
    if (s <= here - 10) out.push({ date: d, score: s, level: level(s) });
  }
  return out.sort((a, b) => a.score - b.score).slice(0, 3);
}

/* ---------- lounges (built-in Priority Pass list) ---------- */
let loungesPromise = null;
function useLounges() {
  const [data, setData] = useState(null);
  useEffect(() => {
    loungesPromise = loungesPromise || fetch('/lounges.json').then(r => r.json()).catch(() => ({ airports: {} }));
    let alive = true;
    loungesPromise.then(d => alive && setData(d));
    return () => { alive = false; };
  }, []);
  return data;
}

function LoungeList({ code, title }) {
  const data = useLounges();
  if (!data) return null;
  const list = data.airports?.[code];
  const lounges = (list || []).filter(l => l.type === 'lounge');
  const extras = (list || []).filter(l => l.type !== 'lounge');
  return (
    <div className="lounges">
      <h4>{title || code}</h4>
      {!list && (
        <p className="meta-line">
          No Priority Pass lounges listed here. The built-in list covers US airports; check the Priority Pass app elsewhere.
        </p>
      )}
      {list && !lounges.length && <p className="meta-line">No Priority Pass lounges, only the extras below.</p>}
      {lounges.map((l, i) => (
        <div key={i} className="lounge">
          <b>{l.name}</b>
          <div className="meta-line">{l.where}{l.hours ? `. ${l.hours}` : ''}</div>
          {l.note && <div className="meta-line warn-text">{l.note}</div>}
        </div>
      ))}
      {extras.length > 0 && (
        <details>
          <summary>{extras.length} spa, suite or game room option{extras.length === 1 ? '' : 's'}</summary>
          <p className="hint">Not lounges. US Amex and Capital One Venture X Priority Pass memberships don't include these.</p>
          {extras.map((l, i) => <div key={i} className="meta-line">{l.name}: {l.where}</div>)}
        </details>
      )}
    </div>
  );
}

/* ---------- airport names (free, built in on the server) ---------- */
const airportCache = {};
function useAirports(codes) {
  const key = [...new Set(codes.filter(Boolean))].sort().join(',');
  const [, force] = useState(0);
  useEffect(() => {
    const missing = key.split(',').filter(c => c && !(c in airportCache));
    if (!missing.length) return;
    fetch(`/api/airport?codes=${missing.join(',')}`).then(r => r.json()).then(d => {
      Object.assign(airportCache, d);
      force(n => n + 1);
    }).catch(() => {});
  }, [key]);
  return airportCache;
}

/* ---------- hotels and cars at the destination ---------- */
const addDays = (iso, n) => {
  const d = new Date(iso + 'T12:00:00Z');
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
};
function hotelsUrl(airport, checkin, checkout) {
  const where = airport?.city ? `${airport.city}` : airport?.name || '';
  const q = new URLSearchParams({ ss: where, checkin, checkout, group_adults: '1', no_rooms: '1', order: 'price' });
  return `https://www.booking.com/searchresults.html?${q}`;
}
function carsUrl(code, pickup, dropoff) {
  return `https://www.kayak.com/cars/${code}/${pickup}/${dropoff}?sort=price_a`;
}

function StayAndCar({ code, arriveDate, nights }) {
  const ap = useAirports([code])[code];
  const out = addDays(arriveDate, nights);
  const name = `${code} airport`;
  const ll = ap ? `${ap.lat},${ap.lon}` : '';
  const uber = ap ? `https://m.uber.com/ul/?${new URLSearchParams({
    action: 'setPickup', 'pickup[latitude]': ap.lat, 'pickup[longitude]': ap.lon, 'pickup[nickname]': name,
  })}` : null;
  const lyft = ap ? `https://lyft.com/ride?${new URLSearchParams({
    id: 'lyft', 'pickup[latitude]': ap.lat, 'pickup[longitude]': ap.lon,
  })}` : null;
  return (
    <div className="stay">
      <h4>At {ap?.city || code}</h4>
      <p className="meta-line">{fmtDay(arriveDate)} to {fmtDay(out)}. Booking.com and Kayak open cheapest first; ID90 Travel has airline-employee rates.</p>
      <div className="actions">
        <a className="secondary as-link" href={hotelsUrl(ap, arriveDate, out)} target="_blank" rel="noopener">Hotels</a>
        <a className="secondary as-link" href={carsUrl(code, arriveDate, out)} target="_blank" rel="noopener">Car rental</a>
        <a className="secondary as-link" href="https://www.id90travel.com/" target="_blank" rel="noopener">ID90 Travel</a>
      </div>
      {ap && (
        <>
          <p className="meta-line">Getting away from the airport</p>
          <div className="actions">
            <a className="secondary as-link" href={uber} target="_blank" rel="noopener">Uber</a>
            <a className="secondary as-link" href={lyft} target="_blank" rel="noopener">Lyft</a>
            <a className="secondary as-link" href={`https://maps.apple.com/?q=${encodeURIComponent(ap.name)}&ll=${ll}`} target="_blank" rel="noopener">Maps</a>
          </div>
        </>
      )}
    </div>
  );
}

/* ---------- make it home ---------- */
function HomeCheck({ trip, settings }) {
  const segs = trip.segments;
  const home = segs[0].dep;
  const away = segs[segs.length - 1].arr;
  const [date, setDate] = useState(addDays(segs[0].date, Math.max(1, settings.nights || 2)));
  const [state, setState] = useState({ status: 'idle' });
  async function check() {
    setState({ status: 'loading' });
    try {
      const d = await apiCached('/api/search', {
        from: away, to: home, date, maxStops: settings.saver ? 0 : 1, maxHours: settings.maxHours,
        minConnect: settings.minConnect, maxLayover: settings.maxLayover, breadth: settings.breadth,
        connect: settings.connect, maxAgeDays: settings.maxAgeDays, verify: settings.saver ? '0' : '1',
      }, settings, 6 * 3600e3);
      const its = d.itineraries;
      const last = its.reduce((m, it) => (it.depAbs > (m?.depAbs || 0) ? it : m), null);
      setState({ status: 'done', total: its.length, nonstop: its.filter(i => i.stops === 0).length, last });
    } catch (e) {
      setState({ status: 'error', message: e.message });
    }
  }
  return (
    <div className="homecheck">
      <h4>Make it home</h4>
      <div className="row">
        <label className="field">
          <span>Coming back</span>
          <DateBox must value={date} min={segs[0].date} onChange={v => { setDate(v); setState({ status: 'idle' }); }} />
        </label>
        <button type="button" className="secondary" onClick={check} disabled={state.status === 'loading'}>
          {state.status === 'loading' ? 'Checking…' : `Check ${away} to ${home}`}
        </button>
      </div>
      {state.status === 'error' && <p className="meta-line warn-text">{state.message}</p>}
      {state.status === 'done' && (
        <p className={state.total < 3 ? 'meta-line warn-text' : 'meta-line ok-text'}>
          {state.total ? `${state.total} ways home ${onDay(date)}, ${state.nonstop} nonstop. Last one leaves ${tm(state.last.legs[0].depTime)}.`
            : `No ways home found ${onDay(date)} within 1 stop.`}
          {state.total > 0 && state.total < 3 && ' Few options; consider a backup day.'}
        </p>
      )}
    </div>
  );
}

/* ---------- live price (Google Flights via SerpApi), only on a tap ---------- */
const PRICE_LEVEL = { low: 'Prices are low for this route right now', typical: 'Prices are typical for this route right now', high: 'Prices are high right now, so the flight may be busy' };
function LivePrice({ dep, arr, date, flights, settings, compact }) {
  const [st, setSt] = useState({ status: 'idle' });
  if (!settings?.hasLive || !dep || !arr || !date) return null;
  const check = async () => {
    setSt({ status: 'loading' });
    track('price:live');
    try { setSt({ status: 'done', d: await apiCached('/api/live-price', { dep, arr, date, flights: flights.join(',') }, settings, 15 * 60e3) }); }
    catch (e) { setSt({ status: 'error', error: e.message }); }
  };
  if (st.status === 'idle' || st.status === 'loading') {
    return (
      <button type="button" className={compact ? 'link live-btn' : 'secondary live-btn'} disabled={st.status === 'loading'} onClick={check} data-haptic>
        {st.status === 'loading' ? 'Checking Google Flights…' : 'Check ticket price'}
      </button>
    );
  }
  if (st.status === 'error') return <p className="meta-line warn-text">{st.error} <button type="button" className="link" onClick={check}>Try again</button></p>;
  const d = st.d;
  const mins = Math.max(0, Math.round((Date.now() - d.at) / 60000));
  return (
    <div className={compact ? 'live-price compact' : 'live-price'}>
      {d.price != null
        ? <p><span className="lbl">Paid ticket price</span><br /><span className="live-big">${d.price}</span> one way for {flights.length > 1 ? 'these flights' : flights[0]}, right now</p>
        : <p>{d.count ? `${flights.join(' + ')} isn't listed on Google Flights for this day.` : 'Google Flights has no prices for this route and day.'}
            {d.cheapest != null ? ` Cheapest on the route: $${d.cheapest}.` : ''}</p>}
      {d.price != null && d.cheapest != null && d.cheapest < d.price && (
        <p className="meta-line">Cheapest on this route: ${d.cheapest}{d.cheapestNonstop != null && d.cheapestNonstop !== d.cheapest ? ` · nonstop from $${d.cheapestNonstop}` : ''}</p>
      )}
      {d.insights?.level && <p className="meta-line">{PRICE_LEVEL[d.insights.level] || ''}{d.insights.typical ? ` (usually $${d.insights.typical[0]}–${d.insights.typical[1]})` : ''}.</p>}
      <p className="hint">What a regular ticket costs on Google Flights{mins ? `, ${mins} min ago` : ''}, not your non-rev cost. Economy, one adult; the price at booking can differ.
        {d.link && <> <a href={d.link} target="_blank" rel="noopener">Open in Google Flights</a></>}</p>
      <FareWatchButton dep={dep} arr={arr} date={date} flights={flights} price={d.price ?? d.cheapest} />
    </div>
  );
}

// "Alert me if it drops": a fare watch checked about once a day (bell + this phone's notifications).
function FareWatchButton({ dep, arr, date, flights, price }) {
  const [st, setSt] = useState('');
  if (price == null) return null;
  const go = async () => {
    setSt('saving');
    let subscription = null;
    try { const reg = await navigator.serviceWorker?.ready; subscription = await reg?.pushManager?.getSubscription(); } catch {}
    try {
      await postJSON('/api/farewatch', { dep, arr, date, flights: flights.join(','), last: price, subscription: subscription ? subscription.toJSON() : null });
      setSt('done');
    } catch (e) { setSt(e.message); }
  };
  if (st === 'done') return <p className="meta-line ok-text">Watching this price. Waypoint checks about once a day and tells you if it drops. Manage in Settings → Ticket price alerts.</p>;
  return (
    <>
      <button type="button" className="link" disabled={st === 'saving'} onClick={go} data-haptic><InlineIcon name="bell" />Alert me if it drops</button>
      {st && st !== 'saving' && <p className="meta-line warn-text">{st}</p>}
    </>
  );
}

// Settings → Ticket price alerts (the fare watch): what you're watching, the last price seen, and remove.
function PriceWatches({ settings }) {
  const [list, setList] = useState(null);
  const [msg, setMsg] = useState('');
  useEffect(() => { if (settings.hasLive) fetch('/api/farewatch').then(r => r.json()).then(d => setList(d.watches || [])).catch(() => {}); }, []);
  const stop = async w => {
    if (!await askConfirm(`Stop watching ${w.dep} → ${w.arr}? You won't hear about price drops for this ticket any more.`, { ok: 'Stop watching', danger: true })) return;
    try { setList((await postJSON(`/api/farewatch/${w.id}`, null, 'DELETE')).watches || []); setMsg(''); }
    catch (e) { setMsg(e.message || 'Couldn’t stop that alert. Try again.'); }
  };
  if (!settings.hasLive || !list) return null;
  return (
    <section className="panel">
      <h2>Ticket price alerts</h2>
      <p className="hint">For when you might buy a regular ticket instead of flying standby, like when the loads look full. Waypoint checks that ticket&rsquo;s price on Google Flights about once a day and tells you when it drops by $10 or more.</p>
      {list.length === 0 ? <p className="meta-line">None yet. After "Check ticket price" on a flight, tap "Alert me if it drops".</p> : (
        <ul className="device-list">
          {list.map(w => (
            <li key={w.id}>
              <div>
                <b>{w.flights.join(' + ') || 'Any flight'} · {w.dep} → {w.arr}</b>
                <div className="meta-line">{dayLabel(w.date)}{w.last != null ? ` · last $${w.last}` : ''}{w.low != null && w.low !== w.last ? ` · lowest $${w.low}` : ''}</div>
              </div>
              <button type="button" className="link" onClick={() => stop(w)}>Remove</button>
            </li>
          ))}
        </ul>
      )}
      {msg && <p className="meta-line warn-text">{msg}</p>}
      <p className="hint">Up to 5 at a time; each one ends after its flight&rsquo;s day.</p>
    </section>
  );
}

/* ---------- starting prices ---------- */
function FareBanner({ fares, settings }) {
  if (!fares) return null;
  if (fares.error) return <p className="meta-line warn-text">Prices unavailable: {fares.error}</p>;
  if (!fares.cheapest) return <p className="meta-line">No recent prices found for this route and date.</p>;
  const al = settings.homeAirline && fares.byAirline?.[settings.homeAirline];
  return (
    <div className="fares">
      <span className="fare-big"><small>from</small> ${fares.cheapest.price}</span>
      <span>
        {fares.roundTrip ? 'round trip' : 'one way'}, lowest recent price; yours could be higher
        {fares.cheapest.airline ? ` (${airlineName(fares.cheapest.airline)}${fares.cheapest.stops ? `, ${stopsLabel(fares.cheapest.stops).toLowerCase()}` : ', nonstop'})` : ''}
        {fares.cheapestNonstop && fares.cheapestNonstop !== fares.cheapest ? `. Nonstop from $${fares.cheapestNonstop.price}` : ''}
        {al ? `. ${airlineName(settings.homeAirline)} from $${al}` : ''}.
      </span>
      <span className="hint">
        From recent searches on Aviasales, so prices can be a day or two old. On each trip, a plain price is a recent
        fare for that flight; "from" is the airline's starting price for that number of stops.
        {fares.roundTrip ? ' Round-trip prices cover both directions.' : ''}
      </span>
    </div>
  );
}

/* ---------- connection weather ---------- */
function useConnectionWeather(itineraries) {
  const items = [];
  for (const it of itineraries.slice(0, 40)) {
    it.legs.slice(0, -1).forEach(l => { if (l.arrIcao && l.arrAbs) items.push(`${l.arrIcao}@${Math.round(l.arrAbs / 3600e3) * 3600e3}`); });
  }
  const key = [...new Set(items)].sort().join(',');
  const [risk, setRisk] = useState({});
  useEffect(() => {
    if (!key) return;
    let alive = true;
    fetch(`/api/wxrisk?at=${encodeURIComponent(key)}`).then(r => r.json()).then(d => alive && setRisk(d)).catch(() => {});
    return () => { alive = false; };
  }, [key]);
  return (icao, ms) => (icao && ms ? risk[`${icao}@${Math.round(ms / 3600e3) * 3600e3}`] : null);
}


/* ---------- explore: departures grouped by destination ---------- */
function Destinations({ flights, from, date, onExplore }) {
  const byDest = new Map();
  for (const f of flights) {
    if (!byDest.has(f.arr)) byDest.set(f.arr, []);
    byDest.get(f.arr).push(f);
  }
  const rows = [...byDest.entries()].sort((a, b) => b[1].length - a[1].length || a[0].localeCompare(b[0]));
  const names = useAirports(rows.map(([c]) => c));
  return (
    <>
      <p className="meta-line">{rows.length} destinations. More flights a day means more chances on standby. Tap one to search routes.</p>
      <ul className="dests">
        {rows.map(([code, list]) => {
          const times = list.map(f => f.depTime).sort();
          return (
            <li key={code}>
              <button type="button" onClick={() => onExplore({ from, to: code, date })}>
                <span className="dep-dest">{code}</span>
                <span className="dest-city">{names[code]?.city || ''}</span>
                <span className="dest-count">{list.length} flight{list.length === 1 ? '' : 's'}</span>
                <span className="meta-line">{tm(times[0])}{times.length > 1 ? ` to ${tm(times[times.length - 1])}` : ''}</span>
              </button>
            </li>
          );
        })}
      </ul>
    </>
  );
}

/* ---------- trips: TravelNet card, checklist, backups, fares, reminders ---------- */
const TRAVELNET_DEFAULT = 'https://travelnet.delta.com/user';
const segKey = s => `${s.flight}|${s.date}`;
// How it looked, picked by hand before the seat numbers replaced it (Dec 2026); still shown where someone picked one.
const RATING_LABEL = { good: 'Good', tight: 'Tight', unlikely: 'Unlikely' };

const toSeg = l => ({
  flight: l.flight, airline: l.airline, dep: l.dep, arr: l.arr,
  date: l.depDate, time: l.depTime, arrTime: l.arrTime, depAbs: l.depAbs, arrAbs: l.arrAbs,
  arrDate: l.arrDate, aircraft: l.aircraft,
});

function tripTitle(t) {
  const s = t.segments;
  return `${s[0].dep} to ${s[s.length - 1].arr}, ${fmtDay(s[0].date)}`;
}

function googleFlightsUrl(from, to, date) {
  const q = `Flights from ${from} to ${to} on ${date} one way`;
  return `https://www.google.com/travel/flights?q=${encodeURIComponent(q)}`;
}

// "See the seat map": the airline's own public flight search for this route and day, opened in the
// browser (Waypoint never reads it). Delta's results have a Seats link next to each flight; the link
// format is the one Delta's own deals page uses. Other airlines go to Google Flights to pick the flight.
function seatMapUrl(seg) {
  const airline = seg.airline || String(seg.flight || '').slice(0, 2);
  if (airline === 'DL' && /^\d{4}-\d{2}-\d{2}$/.test(seg.date || '')) {
    const [y, m, d] = seg.date.split('-');
    return 'https://www.delta.com/flightsearch/search?action=findFlights&datesFlexible=false&tripType=ONE_WAY&awardTravel=false&priceSchedule=price'
      + `&originCity=${seg.dep}&destinationCity=${seg.arr}&departureDate=${m}/${d}/${y}&departureTime=AT&paxCount=1`
      + '&searchByCabin=true&cabinFareClass=MAIN&deltaOnlySearch=false&deltaOnly=&Go=Find+Flights';
  }
  return googleFlightsUrl(seg.dep, seg.arr, seg.date);
}
const seatMapLabel = seg => ((seg.airline || String(seg.flight || '').slice(0, 2)) === 'DL' ? "See the seat map on Delta's site" : 'Find the seat map (Google Flights)');
const seatMapHint = seg => ((seg.airline || String(seg.flight || '').slice(0, 2)) === 'DL'
  ? `On Delta's results, tap Seats next to ${seg.flight}.` : `Pick ${seg.flight}, then view seats on the airline's site.`)
  + ' Open seats on a map are not loads: many booked passengers get their seat at the gate.';

function reminderUrl(seg, hoursBefore, what) {
  const start = new Date(seg.depAbs - hoursBefore * 3600e3).toISOString();
  const title = `${what}: ${seg.flight} ${seg.dep}-${seg.arr} ${tm(seg.time) || ''}`.trim();
  const notes = `${seg.flight} departs ${seg.dep} ${fmtDay(seg.date)} ${tm(seg.time) || ''} for ${seg.arr}. Open Waypoint or your employee travel site.`;
  return `/api/ics?${new URLSearchParams({ start, title, notes, minutes: '15' })}`;
}

/* Estimate check: did you get on? Kept in this phone's storage only (never sent
 * anywhere, never shared), so the estimate can be judged against real trips. */
const OUTCOMES = [['on', 'Got on'], ['off', "Didn't get on"]];
const segEstimate = seg => seg.est || legOdds({ depDate: seg.date, depTime: seg.time, aircraft: seg.aircraft }).level;

function EstimateCheck({ marks }) {
  const logged = Object.entries(marks).filter(([, m]) => m.outcome && m.est)
    .map(([k, m]) => ({ ...m, flight: k.split('|')[0], date: k.split('|')[1] }))
    .sort((a, b) => (a.date < b.date ? 1 : -1));
  const rows = ['light', 'moderate', 'heavy'].map(lv => {
    const all = logged.filter(m => m.est === lv);
    return { lv, n: all.length, on: all.filter(m => m.outcome === 'on').length };
  });
  const routes = {};
  logged.forEach(m => {
    if (!m.route) return;
    const r = routes[m.route] || (routes[m.route] = { n: 0, on: 0 });
    r.n++;
    if (m.outcome === 'on') r.on++;
  });
  const busy = Object.entries(routes).filter(([, r]) => r.n >= 2).sort((a, b) => b[1].n - a[1].n).slice(0, 5);
  // Nothing logged yet: no card (like the app). How it works is in Help, and Got on / Didn't get on sit in the
  // loads sheet itself, where people find them.
  if (!logged.length) return null;
  return (
    <section className="panel">
      <h2>Estimate check</h2>
      <>
          <dl className="kv">
            {rows.map(r => (
              <React.Fragment key={r.lv}>
                <dt><span className={`odds odds-${r.lv}`}>{LEVEL_LABEL[r.lv]}</span></dt>
                <dd>{r.n ? `Got on ${r.on} of ${r.n}` : 'None logged yet'}</dd>
              </React.Fragment>
            ))}
          </dl>
          {busy.length > 0 && (
            <>
              <p className="meta-line">Routes you fly most</p>
              <dl className="kv">
                {busy.map(([route, r]) => (
                  <React.Fragment key={route}>
                    <dt>{route}</dt><dd>Got on {r.on} of {r.n}</dd>
                  </React.Fragment>
                ))}
              </dl>
            </>
          )}
          <p className="hint">
            {logged.length < 15 ? `${logged.length} flight${logged.length === 1 ? '' : 's'} logged. ` : ''}
            The estimate is working if Light flights mostly get you on and Heavy ones often don't.
            It takes about 10 flights in each group before this means much. Kept on this phone only.
          </p>
      </>
    </section>
  );
}

function RatingTag({ mark }) {
  if (!mark?.rating) return null;
  return <span className={`rating r-${mark.rating}`}>{RATING_LABEL[mark.rating]}</span>;
}

// Check loads opens the employee travel site with the flight number copied. It's the blue button while the numbers for
// this flight are missing or old, and steps back to grey once they're fresh.
function CheckLoads({ seg, onClick, className = '', label = 'Check loads' }) {
  const { checkLoads } = React.useContext(LoadsCtx);
  const on = React.useContext(MarksContext)[segKey(seg)]?.outcome === 'on'; // got on: nothing left to check
  const seats = seatsFor(seg, useSeen(), useLoadsFeed());
  useLiveClock();
  return (
    <button type="button" className={`${!on && needsLook(seats, seg.depAbs) ? 'primary' : 'secondary'} ck-loads ${className}`} data-haptic
      onClick={onClick || (() => checkLoads(seg))}>{label}</button>
  );
}

function SegmentCard({ seg, index, total, focused, mark, onMark, onOpenTravelNet, onStaffTraveler, homeAirline, onAskLoads }) {
  const reminders = seg.depAbs && seg.depAbs - Date.now() > 3600e3;
  return (
    <li className={focused ? 'seg focused' : 'seg'}>
      <div className="seg-head">
        <label className="check seg-check">
          <input type="checkbox" checked={Boolean(mark?.checked)}
            onChange={e => onMark({ checked: e.target.checked })} />
          {total > 1 ? `Flight ${index + 1} of ${total}` : 'Checked loads'}
        </label>
        <RatingTag mark={mark} />
      </div>
      <dl className="kv tn">
        <dt>From</dt><dd>{seg.dep}</dd>
        <dt>To</dt><dd>{seg.arr}</dd>
        <dt>Date</dt><dd>{fmtDay(seg.date)}</dd>
        <dt>Search</dt><dd>Standby, One Way</dd>
        <dt>Look for</dt><dd><b>{seg.flight}</b>{seg.time ? ` at ${tm(seg.time)}` : ''}</dd>
      </dl>
      <CheckLoads seg={seg} className="seg-open" onClick={() => onOpenTravelNet(seg)} />
      <p className="hint">Opens your employee travel site with {seg.flight} copied. In its results, use Safari's Find on Page and paste to jump to the flight.</p>
      <div className="seg-standby"><StandbyPanel seg={{ ...seg, est: mark?.est || seg.est }} /></div>
      <FlightLoads seg={seg} />
      {seg.airline && homeAirline && seg.airline !== homeAirline && (
        <button type="button" className="secondary seg-st" onClick={() => onStaffTraveler(seg)}>
          Other airline: request loads in StaffTraveler
        </button>
      )}
      {(!seg.depAbs || seg.depAbs - Date.now() < 12 * 3600e3) && (
        <div className="chips" role="group" aria-label="After the flight">
          {OUTCOMES.map(([v, label]) => (
            <button type="button" key={v} className="chip" aria-pressed={mark?.outcome === v}
              onClick={() => onMark(mark?.outcome === v
                ? { outcome: null, est: null }
                : { outcome: v, est: mark?.est || segEstimate(seg), route: `${seg.dep}-${seg.arr}` })}>{label}</button>
          ))}
        </div>
      )}
      {reminders && (
        <div className="seg-rem">
          <span className="lbl">Remind me</span>
          <a className="chip-link" href={reminderUrl(seg, 24, 'Check loads')}>Check loads 24h before</a>
          <a className="chip-link" href={reminderUrl(seg, 3, 'Check loads')}>3h before</a>
        </div>
      )}
    </li>
  );
}

function BackupList({ trip, settings, onAddPlan, plans }) {
  const segs = trip.segments;
  const from = segs[0].dep;
  const to = segs[segs.length - 1].arr;
  const date = segs[0].date;
  const [state, setState] = useState({ status: 'loading' });
  useEffect(() => {
    let alive = true;
    apiCached('/api/search', {
      from, to, date,
      maxStops: settings.saver ? 0 : 1,
      maxHours: settings.maxHours, minConnect: settings.minConnect, maxLayover: settings.maxLayover,
      breadth: settings.breadth, connect: settings.connect, maxAgeDays: settings.maxAgeDays,
      hideDeparted: '1', verify: settings.saver ? '0' : (settings.verifyRoutes ? '1' : '0'),
    }, settings, 6 * 3600e3)
      .then(d => alive && setState({ status: 'done', data: d }))
      .catch(e => alive && setState({ status: 'error', message: e.message }));
    return () => { alive = false; };
  }, [from, to, date]);

  if (state.status === 'loading') return <Loading text="Finding backup flights…" />;
  if (state.status === 'error') return <div className="error">{state.message}</div>;
  const mine = segs.map(s => s.flight).join('>');
  const list = state.data.itineraries
    .filter(it => it.legs.map(l => l.flight).join('>') !== mine)
    .filter(it => !segs[0].depAbs || it.depAbs >= segs[0].depAbs - 30 * 60e3)
    .sort((a, b) => a.depAbs - b.depAbs)
    .slice(0, 12);
  if (!list.length) return <p className="meta-line">No other options later that day.</p>;
  const planned = new Set((plans.find(p => p.key === `${from}|${to}|${date}`)?.options || [])
    .map(o => o.segments.map(s => s.flight).join('>')));
  return (
    <ul className="backups">
      {list.map(it => {
        const key = it.legs.map(l => l.flight).join('>');
        return (
          <li key={it.id}>
            <div>
              <b>{tm(it.legs[0].depTime)}</b> to {tm(it.legs[it.legs.length - 1].arrTime)}
              <span className="meta-line"> {stopsLabel(it.stops)}{it.stops ? ` via ${it.airports.slice(1, -1).join(', ')}` : ''}</span>
              <div className="meta-line">{it.legs.map(l => l.flight).join(' + ')}, {fmtDur(it.totalMin)}</div>
            </div>
            <button type="button" className="loads-btn" disabled={planned.has(key)}
              onClick={() => onAddPlan({ segments: it.legs.map(toSeg) })}>
              {planned.has(key) ? 'In your trips' : 'Add to trips'}
            </button>
          </li>
        );
      })}
    </ul>
  );
}

function TripSheet({ trip, settings, marks, setMark, plans, onAddPlan, onOpenTravelNet, onStaffTraveler, onAskLoads, onClose }) {
  useEscape(onClose);
  const [view, setView] = useState(trip.view || 'check');
  const segs = trip.segments;
  const from = segs[0].dep;
  const to = segs[segs.length - 1].arr;
  const inPlan = plans.some(p => p.options.some(o =>
    o.segments.map(s => s.flight).join('>') === segs.map(s => s.flight).join('>') && p.key.endsWith(segs[0].date)));
  return (
    <div className="sheet-wrap" role="dialog" aria-modal="true" aria-label="Check this trip">
      <div className="sheet">
        <div className="sheet-head">
          <h2>{tripTitle(trip)}</h2>
          <button type="button" className="link" onClick={onClose}>Done</button>
        </div>
        <div className="segmented" role="tablist">
          <button role="tab" aria-selected={view === 'check'} onClick={() => setView('check')}>Check loads</button>
          <button role="tab" aria-selected={view === 'backups'} onClick={() => setView('backups')}>Backups</button>
          <button role="tab" aria-selected={view === 'trip'} onClick={() => setView('trip')}>Trip</button>
        </div>
        {view === 'check' && (
          <>
            {segs.length > 1 && (
              <p className="meta-line">Airline travel sites usually check one flight at a time. Check each one, then tick it off.</p>
            )}
            <ol className="segs">
              {segs.map((s, i) => (
                <SegmentCard key={segKey(s)} seg={s} index={i} total={segs.length} focused={trip.focus === i}
                  mark={marks[segKey(s)]} onMark={patch => setMark(segKey(s), patch)}
                  onOpenTravelNet={onOpenTravelNet} onStaffTraveler={onStaffTraveler} homeAirline={settings.homeAirline}
                  onAskLoads={onAskLoads} />
              ))}
            </ol>
            <div className="actions">
              <button type="button" className="secondary" disabled={inPlan} onClick={() => onAddPlan(trip)}>
                {inPlan ? 'In your trips' : 'Add to trips'}
              </button>
              <a className="secondary as-link" href={googleFlightsUrl(from, to, segs[0].date)} target="_blank" rel="noopener">
                Fares on Google Flights
              </a>
            </div>
          </>
        )}
        {view === 'backups' && (
          <BackupList trip={trip} settings={settings} plans={plans} onAddPlan={onAddPlan} />
        )}
        {view === 'trip' && (
          <div className="trip-extras">
            <StayAndCar code={to} arriveDate={segs[segs.length - 1].arrDate || segs[segs.length - 1].date}
              nights={settings.nights || 2} />
            <HomeCheck trip={trip} settings={settings} />
            {segs.slice(0, -1).map((s, i) => {
              const next = segs[i + 1];
              const mins = s.arrAbs && next.depAbs ? Math.round((next.depAbs - s.arrAbs) / 60000) : null;
              if (mins != null && mins < 60) return null;
              return <LoungeList key={s.arr + i} code={s.arr}
                title={`Lounges in ${s.arr}${mins ? ` (${fmtDur(mins)} connection)` : ''}`} />;
            })}
            <LoungeList code={from} title={`Lounges in ${from} before you leave`} />
          </div>
        )}
      </div>
    </div>
  );
}

/* ---------- one flight, full screen (opened from Plan) ---------- */
function FlightSheet({ seg: given, settings, onClose, onOpenTravelNet, onAskLoads, onAddPlan, inPlan }) {
  const [state, setState] = useState({ status: 'loading' });
  useEffect(() => {
    let alive = true;
    const saved = peekCached('/api/flight', { flight: given.flight, date: given.date }, settings);
    if (saved) setState({ status: 'done', d: saved.v, savedAt: saved.t });
    apiCached('/api/flight', { flight: given.flight, date: given.date }, settings, 5 * 60e3)
      .then(d => alive && setState({ status: 'done', d }))
      .catch(err => alive && setState(saved ? { status: 'done', d: saved.v } : { status: 'error', error: err.message }));
    return () => { alive = false; };
  }, [given.flight, given.date]);
  useEscape(onClose);
  useEffect(() => {
    document.body.style.overflow = 'hidden';
    return () => { document.body.style.overflow = ''; };
  }, []);
  const d = state.d;
  const e = d && (d.legs.find(x => x.dep === given.dep) || d.legs[0]);
  // Fill in what the screen was opened with from the flight data.
  const seg = e ? {
    ...given, dep: e.dep, arr: e.arr, airline: given.airline || e.airline,
    time: given.time || e.airlineSchedule?.schedDep || e.times.schedDep?.time,
    arrTime: given.arrTime || e.airlineSchedule?.schedArr || e.times.schedArr?.time,
    depAbs: given.depAbs || e.depAbs, arrAbs: given.arrAbs || e.arrAbs,
    arrDate: given.arrDate || e.times.schedArr?.date, aircraft: given.aircraft || e.aircraft?.type,
  } : given;
  const share = async () => {
    const text = `${seg.flight} ${seg.dep} to ${seg.arr}, ${fmtDay(seg.date)}${seg.time ? ` at ${tm(seg.time)}` : ''}`;
    try {
      if (navigator.share) await navigator.share({ title: seg.flight, text });
      else { await navigator.clipboard?.writeText(text); }
    } catch {}
  };
  const future = !seg.depAbs || seg.depAbs > Date.now();
  const added = inPlan ? inPlan([seg]) : false;
  // One main action (check loads), the rest as a row of small icon buttons.
  const actions = (
    <div className="fl-actions compact">
      {future && <CheckLoads seg={seg} className="loads-primary" onClick={() => onOpenTravelNet(seg)} />}
      <div className="quick-actions">
        {future && <button type="button" className="quick-act" onClick={() => onAskLoads(seg)}><InlineIcon name="requests" /><span>Ask others</span></button>}
        {onAddPlan && (
          <button type="button" className={added ? 'quick-act added' : 'quick-act'} disabled={added} onClick={() => onAddPlan({ segments: [seg] })}>
            <InlineIcon name={added ? 'check' : 'plus'} /><span>{added ? 'In your trips' : 'Add to trips'}</span>
          </button>
        )}
        {future && <a className="quick-act" href={seatMapUrl(seg)} target="_blank" rel="noopener" title={seatMapHint(seg)}><InlineIcon name="map" /><span>Seat map</span></a>}
        {seg.depAbs && seg.depAbs - Date.now() > 3600e3 && (
          <a className="quick-act" href={reminderUrl(seg, 3, 'Check loads')}><InlineIcon name="clock" /><span>Remind me</span></a>
        )}
      </div>
      {future && <ListingBar flight={seg.flight} date={seg.date} depAbs={seg.depAbs} />}
    </div>
  );
  return (
    <div className="fl-sheet" role="dialog" aria-modal="true" aria-label={`Flight ${seg.flight}`}>
      <div className="fl-sheet-inner">
        <div className="fl-bar">
          <button type="button" className="round-btn" onClick={onClose} aria-label="Close">
            <svg viewBox="0 0 24 24" width="22" height="22" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round"><path d="M6 6l12 12M18 6L6 18" /></svg>
          </button>
          <button type="button" className="round-btn" onClick={share} aria-label="Share">
            <svg viewBox="0 0 24 24" width="22" height="22" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round"><path d="M12 3v12M7 8l5-5 5 5M5 13v6a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2v-6" /></svg>
          </button>
        </div>
        {state.status === 'loading' && <Loading text={`Loading ${seg.flight}…`} />}
        {state.status === 'error' && <div className="error">{state.error}</div>}
        <SavedNote at={state.savedAt} />
        {d && !e && <div className="empty">{d.message || `${seg.flight} isn't on the schedule for that date.`}</div>}
        {e && <LegDetail e={e} flight={d.flight} checked={d.adbCheck?.found === true} actions={actions} settings={settings} />}
      </div>
    </div>
  );
}

/* "I'm listing on this flight" (lib/listing.js, same as the iPhone app's ListingChip): tap it on a flight you'll try
   standby on and see how many other Waypoint travelers are listing too. A count only, never who; it's gone once the
   flight leaves, and nothing about loads is kept. */
function ListingBar({ flight, date, depAbs }) {
  const key = `${flight}|${date}`;
  const [s, setS] = useState({ loaded: false, mine: false, others: 0 });
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState('');
  useEffect(() => {
    let alive = true;
    setS({ loaded: false, mine: false, others: 0 }); setErr('');
    api('/api/listing', { f: key })
      .then(r => alive && setS({ loaded: true, mine: !!r[key]?.mine, others: r[key]?.others || 0 }))
      .catch(() => alive && setS(x => ({ ...x, loaded: true })));
    return () => { alive = false; };
  }, [key]);
  if (!flight || !date || (depAbs && depAbs < Date.now())) return null;
  const toggle = async () => {
    setBusy(true); setErr('');
    try {
      const r = await postJSON('/api/listing', { flight, date, on: !s.mine, ...(depAbs ? { depAbs } : {}) });
      setS({ loaded: true, mine: !!r.mine, others: r.others || 0 });
      track('listing:set');
    } catch (e) { setErr(e.message); }
    setBusy(false);
  };
  const line = !s.loaded ? 'Counting…'
    : s.others === 0 ? (s.mine ? 'No one else on Waypoint yet. Others see a count, never who.' : 'Tell other Waypoint travelers (a count, never who)')
    : `${s.others} other Waypoint traveler${s.others === 1 ? ' is' : 's are'} listing`;
  return (
    <>
      <button type="button" className={`listing-bar${s.mine ? ' on' : ''}`} onClick={toggle} disabled={busy || !s.loaded}
        aria-pressed={s.mine} data-haptic>
        <InlineIcon name={s.mine ? 'check' : 'person'} />
        <span className="lb-text"><b>{s.mine ? `You're listing on ${flight}` : `I'm listing on ${flight}`}</b><small>{line}</small></span>
        {busy && <span className="spinner" aria-hidden="true" />}
      </button>
      {err && <p className="meta-line warn-text" role="alert">{err}</p>}
    </>
  );
}

/* ---------- standby plan ---------- */
// A saved flight on Home, laid out like the flight screen's top card.
// st is the live status from "Refresh live status" (or undefined before that).
function PlanFlightCard({ s, st, mark, onOpen, picked, wx, tripDate }) {
  const ap = useAirports([s.dep, s.arr]);
  useLiveClock();
  const live = st && !st.error && !st.missing ? st : null;
  const airline = s.airline || s.flight.slice(0, 2);
  const depSched = (live && live.sched) || s.time;
  const arrSched = (live && live.arrSched) || s.arrTime;
  const depBest = live && live.est;
  const arrBest = live && live.arrEst;
  const delay = (live && live.delay) || 0;
  const now = Date.now();
  const depAbs = (live && live.depAbs) || s.depAbs;
  const arrAbs = (live && live.arrAbs) || s.arrAbs;
  // Live times from the server already include the delay; saved schedule times need it added.
  const dep = live && live.depAbs ? live.depAbs : depAbs ? depAbs + delay * 60000 : null;
  const arr = live && live.arrAbs ? live.arrAbs : arrAbs ? arrAbs + ((live && live.arrDelay) ?? delay) * 60000 : null;
  const mins = (live && live.duration) || (depAbs && arrAbs ? Math.round((arrAbs - depAbs) / 60000) : 0);
  const progress = dep && arr && arr > dep ? Math.min(1, Math.max(0, (now - dep) / (arr - dep))) : 0;
  const plus = segsPlus([s]);
  const st2 = live ? flightStatus({ status: live.status, depAbs, arrAbs, depDelay: live.delay, arrDelay: live.arrDelay, live: true, schedArrAbs: live.schedArrAbs })
    : flightStatus({ depAbs, arrAbs });
  const city = c => ap[c]?.city || '';
  const gate = (v, isGate) => <span className={`gate-chip${isGate ? ' gate' : ''}${v ? '' : ' tbd'}`}>{v || 'TBD'}</span>;
  const timeCell = (best, sched, d, extra) => (
    <div className="fl-time">
      <Tick className={timeTone(best, sched, d)} v={tm(best || sched) || '—'} />{extra}
      {best && sched && best !== sched && <s>{tm(sched)}</s>}
    </div>
  );
  return (
    <button type="button" className={`panel fl-hero plan-card${picked ? ' picked' : ''}`} disabled={!onOpen} onClick={onOpen}>
      <span className="fl-top">
        <AirlineLogo code={airline} size={30} />
        <span className="fl-no">{s.flight}{AIRLINE_NAMES[airline] ? <small> {airlineName(airline)}</small> : null}</span>
        <StatusPill st={st2} small />
      </span>
      {(() => {
        // One plain line about what happens next, like a departures board for just this flight.
        if (!dep || !arr || /cancel/i.test(String(live?.status || ''))) return null;
        const left = ms => fmtDur(Math.max(1, Math.round(ms / 60000)));
        const landedNow = /landed|arrived/i.test(String(live?.status || '')) || now >= arr;
        let text = null;
        if (landedNow) {
          if (now - arr > 3 * 3600e3) return null;
          text = live?.baggage ? `Landed · bags at belt ${live.baggage}` : live?.arrGate ? `Landed · gate ${live.arrGate}` : null;
        } else if (now >= dep) {
          text = `Lands ${tm(arrBest || arrSched) || ''} · in ${left(arr - now)}`;
        } else if (dep - now < 4 * 3600e3) {
          text = `Leaves in ${left(dep - now)}${live?.gate ? ` · gate ${live.gate}` : ''}`;
        }
        return text ? <span className="plan-next">{text}</span> : null;
      })()}
      <span className="fl-route">
        <span>
          <span className="fl-code">{s.dep}</span>
          {timeCell(depBest, depSched, live?.delay)}
          <span className="fl-city">{city(s.dep)}</span>
        </span>
        <span className="fl-arc">
          <RouteArc progress={progress} />
          {mins > 0 ? <span>{fmtDur(mins)}</span> : null}
          <NightTag kind={nightKind(depSched, arrSched, plus, mins || null)} />
        </span>
        <span className="fl-r">
          <span className="fl-code">{s.arr}</span>
          {timeCell(arrBest, arrSched, live?.arrDelay, plus > 0 ? <sup>+{plus}</sup> : null)}
          <span className="fl-city">{city(s.arr)}</span>
        </span>
      </span>
      {(() => {
        const showDate = s.date !== tripDate;
        // After take-off the departure gate no longer matters: show where it arrives and the bag belt.
        const arriving = live && now >= dep && (live.arrGate || live.arrTerminal || live.baggage);
        const gates = arriving || (live && (live.gate || live.terminal));
        if (!showDate && !gates && !wx && !mark) return null;
        return (
          <span className="plan-card-foot">
            {showDate && <span className="plan-date">{dayLabel(s.date)}</span>}
            <RatingTag mark={mark} />
            {arriving ? (
              <span className="plan-gates">
                <span className="plan-gates-label">Arrives</span>
                {live.arrTerminal && <>Terminal {gate(live.arrTerminal)}</>}
                {live.arrGate && <>Gate <GateStack was={gateWas(live.arrGate, s.flight, s.date, s.arr, 'arr')}>{gate(live.arrGate, true)}</GateStack></>}
                {live.baggage && <>Belt {gate(live.baggage)}</>}
              </span>
            ) : gates ? (
              <span className="plan-gates">
                {live.terminal && <>Terminal {gate(live.terminal)}</>}
                Gate <GateStack was={gateWas(live.gate, s.flight, s.date, s.dep)}>{gate(live.gate, true)}</GateStack>
              </span>
            ) : null}
            {wx && (
              <span className={wx.storm ? 'plan-wx warn-text' : 'plan-wx'}>
                {wx.storm ? 'Storms possible in ' : ''}{s.arr}{wx.tempF != null ? ` ${wx.tempF}°F` : ''}{wx.condition ? `, ${wx.condition.toLowerCase()}` : ''}
                {wx.precipChance >= 40 ? ` (${wx.precipChance}% rain)` : ''}
              </span>
            )}
          </span>
        );
      })()}
      {st && (st.error || st.missing) && (
        <span className="meta-line warn-text">
          {st.error ? `Couldn't update: ${st.error}` : 'Not on the airline schedule for this date'}
        </span>
      )}
    </button>
  );
}

// Forecast where each flight on Home lands, at its landing time (free; saved an hour on the phone).
function useTripWeather(plans, status, settings) {
  const items = [];
  for (const p of plans) for (const o of p.options) for (const s of o.segments) {
    const live = status[segKey(s)];
    const arrAbs = (live && !live.error && live.arrAbs) || s.arrAbs;
    if (arrAbs && arrAbs > Date.now() - 3600e3 && arrAbs < Date.now() + 15 * 86400e3) items.push(`${s.arr}@${Math.round(arrAbs / 3600e3) * 3600e3}`);
  }
  const key = [...new Set(items)].sort().slice(0, 16).join(',');
  const [wx, setWx] = useState({});
  useEffect(() => {
    if (!key || !navigator.onLine) return undefined;
    let alive = true;
    apiCached('/api/trip-weather', { at: key }, settings, 60 * 60e3).then(d => alive && setWx(d)).catch(() => {});
    return () => { alive = false; };
  }, [key]);
  return s => {
    const live = status[segKey(s)];
    const arrAbs = (live && !live.error && live.arrAbs) || s.arrAbs;
    return arrAbs ? wx[`${s.arr}@${Math.round(arrAbs / 3600e3) * 3600e3}`] || null : null;
  };
}

// Day-of checklist on each trip: tick things off (saved with the trip, so it syncs), add any item
// to the calendar at its time, add your own. Passport only shows for trips abroad.
const CHECK_DEFAULTS = [
  { id: 'list', text: 'List for the flight on your employee travel site', hours: 24 },
  { id: 'checkin', text: 'Check in', hours: 24 },
  { id: 'dress', text: 'Check the dress code and pack light (carry-on only is easier on standby)', hours: 18 },
  { id: 'docs', text: 'Passport and any visa or entry forms', hours: 48, abroad: true },
  { id: 'loads', text: 'Check loads again and pick your backups', hours: 4 },
  { id: 'leave', text: 'Leave for the airport', hours: 2.5 },
];
function TripChecklist({ plan, onChange }) {
  const [open, setOpen] = useState(false);
  const [text, setText] = useState('');
  const first = plan.options[0]?.segments[0];
  const last = plan.options[0]?.segments.slice(-1)[0];
  const ap = useAirports([first?.dep, last?.arr]);
  if (!first) return null;
  const abroad = ap[first.dep]?.country && ap[last.arr]?.country && ap[first.dep].country !== ap[last.arr].country;
  const items = [...CHECK_DEFAULTS.filter(i => !i.abroad || abroad), ...(plan.checklist?.custom || [])];
  const done = plan.checklist?.done || {};
  const count = items.filter(i => done[i.id]).length;
  const set = patch => onChange({ ...plan, checklist: { done, custom: plan.checklist?.custom || [], ...patch } });
  const when = h => (first.depAbs ? new Date(first.depAbs - h * 3600e3) : null);
  const fmtWhen = d => d && d.toLocaleString([], { weekday: 'short', hour: 'numeric', minute: '2-digit', hour12: !window.__wp24 });
  return (
    <div className="checklist">
      <button type="button" className="link" onClick={() => setOpen(o => !o)}>
        Checklist ({count} of {items.length} done) {open ? '⌃' : '⌄'}
      </button>
      {open && (
        <>
          <ul>
            {items.map(i => {
              const at = i.hours != null ? when(i.hours) : null;
              return (
                <li key={i.id} className={done[i.id] ? 'done' : ''}>
                  <label className="check">
                    <input type="checkbox" checked={Boolean(done[i.id])} onChange={e => set({ done: { ...done, [i.id]: e.target.checked } })} />
                    <span>{i.text}{at ? <small> · {fmtWhen(at)}</small> : null}</span>
                  </label>
                  <span className="cl-actions">
                    {at && at > Date.now() && first.depAbs && (
                      <a className="link" href={reminderUrl(first, i.hours, i.text)}><InlineIcon name="clock" />Calendar</a>
                    )}
                    {i.custom && <button type="button" className="link" onClick={() => set({ custom: plan.checklist.custom.filter(x => x.id !== i.id) })}>Remove</button>}
                  </span>
                </li>
              );
            })}
          </ul>
          <form className="row cl-add" onSubmit={e => {
            e.preventDefault();
            if (!text.trim()) return;
            set({ custom: [...(plan.checklist?.custom || []), { id: 'c' + Date.now().toString(36), text: text.trim().slice(0, 80), custom: true }] });
            setText('');
          }}>
            <input type="text" value={text} onChange={e => setText(e.target.value)} placeholder="Add your own (e.g. book the hotel)" aria-label="New checklist item" />
            <button type="submit" className="secondary" disabled={!text.trim()}>Add</button>
          </form>
        </>
      )}
    </div>
  );
}

// Travel companions on a trip: send it to another member, see who's on it, and tell them how it went.
function Companions({ plan, onChange }) {
  const [open, setOpen] = useState(false);
  const [email, setEmail] = useState('');
  const [msg, setMsg] = useState('');
  const [busy, setBusy] = useState(false);
  const list = plan.companions || [];
  const send = async e => {
    e.preventDefault(); setBusy(true); setMsg('');
    try {
      const d = await postJSON('/api/companions/send', { email, plan });
      onChange({ ...plan, companions: [...list.filter(c => c.id !== d.to.id), d.to] });
      setMsg(`Sent to ${d.to.name}. It's in their notifications.`); setEmail(''); setOpen(false);
    } catch (err) { setMsg(err.message); }
    setBusy(false);
  };
  const tell = async what => {
    const flight = plan.options[0]?.segments[0]?.flight || '';
    const pick = window.prompt(what === 'on' ? 'Which flight did you get on?' : "Which flight didn't you get on?", flight);
    if (pick == null) return;
    try { const d = await postJSON('/api/companions/notify', { to: list.map(c => c.id), what, flight: pick.trim().toUpperCase() }); setMsg(`Told ${d.sent} companion${d.sent === 1 ? '' : 's'}.`); }
    catch (err) { setMsg(err.message); }
  };
  return (
    <div className="companions">
      {list.length > 0 && (
        <div className="comp-row">
          <span className="meta-line">Traveling with {list.map(c => c.name).join(', ')}</span>
          <span className="comp-tell">
            <button type="button" className="loads-btn compact" data-haptic onClick={() => tell('on')}>I got on</button>
            <button type="button" className="link" onClick={() => tell('missed')}>Didn't get on</button>
          </span>
        </div>
      )}
      {!open ? <button type="button" className="link" onClick={() => setOpen(true)}>{list.length ? 'Add another companion' : 'Send to a travel companion'}</button> : (
        <form className="row cl-add" onSubmit={send}>
          <input type="email" required value={email} onChange={e => setEmail(e.target.value)} placeholder="Their Waypoint email" autoCapitalize="off" autoCorrect="off" spellCheck="false" aria-label="Companion's email" />
          <button type="submit" className="secondary" disabled={busy || !email.trim()}>{busy ? 'Sending…' : 'Send'}</button>
        </form>
      )}
      {msg && <p className="meta-line">{msg}</p>}
    </div>
  );
}

/* Home's saved live report for a flight (null when there is none, or the lookup failed), and when it lands and
   leaves by that report. A connection is judged against the next flight's own report: it is often late too (same
   storm, same airport), and its timetable time called two flights an hour late each a missed connection. */
function liveOfSeg(status, s) { const st = status[segKey(s)]; return st && !st.error && !st.missing ? st : null; }
function isFlying(live) { return Boolean(live) && /active|en-route|started|landed|arrived/i.test(String(live.status || '')); }
function segLandsAt(s, live) {
  // Once it has left, what counts is when it lands (late departures often make the time up in the air).
  if (live && live.arrAbs) return live.arrAbs;
  return s.arrAbs ? s.arrAbs + ((live && (isFlying(live) ? live.arrDelay : live.delay)) || 0) * 60000 : null;
}
function segLeavesAt(s, live) {
  if (live && live.depAbs) return live.depAbs;
  return s.depAbs ? s.depAbs + ((live && live.delay) || 0) * 60000 : null;
}

// Plan B: is this option in trouble? Cancelled, 30+ min late, a missed/tight connection, fewer seats than you need
// (when someone saw them), or a Heavy estimate (when nobody has).
function optionTrouble(o, status, settings, seatsOf) {
  for (let k = 0; k < o.segments.length; k++) {
    const s = o.segments[k];
    const live = liveOfSeg(status, s);
    if (live && (live.status === 'cancelled' || live.cancelled)) return { why: `${s.flight} is cancelled`, from: k };
    const next = o.segments[k + 1];
    const flying = isFlying(live);
    const landsAt = segLandsAt(s, live);
    const leavesAt = next && segLeavesAt(next, liveOfSeg(status, next));
    if (live && next && landsAt && leavesAt) {
      const spare = (leavesAt - landsAt) / 60000;
      if (spare < 0) return { why: `the connection in ${s.arr} will likely be missed`, from: k + 1, at: s.arr };
    }
    if (live && /landed|arrived/i.test(String(live.status || ''))) continue; // down already: how late it was no longer matters
    const late = flying ? (live.arrDelay || 0) : (live && live.delay) || 0;
    if (late >= 30) return { why: flying ? `${s.flight} is landing ${fmtDur(late)} late` : `${s.flight} is ${fmtDur(late)} late`, from: k };
  }
  for (const s of o.segments) {
    if (!s.depAbs || s.depAbs <= Date.now()) continue;
    const seats = seatsOf ? seatsOf(s) : null;
    if (seats) {
      const c = seatChance(seats);
      if (c.tone === 'bad') return { why: `${s.flight} ${/short$/.test(c.text) ? 'is' : 'has'} ${c.text}`, from: o.segments.indexOf(s), soft: true };
    } else if ((s.est || '').toLowerCase() === 'heavy') return { why: `${s.flight} looks Heavy for standby`, from: o.segments.indexOf(s), soft: true };
  }
  return null;
}

/* A flight from Home in a dark sheet (Dec 2026, the user's mock-up): status, codes and times, gate, boarding and the
   standby estimate, with Check loads and the full flight screen one tap away. Uses Home's saved live status only. */
function FlightPeek({ seg, st, onClose, onLoads, onDetails, seats, on }) {
  useLiveClock();
  const ap = useAirports([seg.dep, seg.arr]);
  useEscape(onClose);
  const live = st && !st.error && !st.missing ? st : null;
  const now = Date.now();
  const depAbs = (live && live.depAbs) || seg.depAbs;
  const arrAbs = (live && live.arrAbs) || seg.arrAbs;
  const st2 = live ? flightStatus({ status: live.status, depAbs, arrAbs, depDelay: live.delay, arrDelay: live.arrDelay, live: true, schedArrAbs: live.schedArrAbs })
    : flightStatus({ depAbs, arrAbs });
  const lead = boardingLead(seg);
  const depTime = (live && live.est) || seg.time;
  const arrTime = (live && live.arrEst) || seg.arrTime;
  const boards = hhmmPlus(depTime, -lead);
  const boardAt = depAbs ? depAbs - lead * 60000 : null;
  const flying = depAbs && now >= depAbs && !(arrAbs && now >= arrAbs);
  // Once the flight has left, boarding and loads are behind it: show where and when it lands instead (like the
  // board on Home) and make Flight details the main button.
  const cancelled = /cancel/i.test(String((live && live.status) || ''));
  const left = !!depAbs && now >= depAbs && !cancelled;
  const landed = left && /^(Landed|Arrived)/.test(st2.label);
  const arrGate = live && live.arrGate;
  const belt = live && live.baggage;
  const plane = (live && (live.aircraftName || live.aircraft)) || seg.aircraftName || seg.aircraft || '';
  // In the air the pill and the cells below say it already ("Lands in 2h 23m"), so only the plane.
  const sub = [plane, flying ? '' : boardAt && boardAt > now ? `Boards in ${fmtDur(Math.max(1, Math.round((boardAt - now) / 60000)))}` : boardAt && depAbs > now ? 'Boarding now' : ''].filter(Boolean).join(' · ');
  const airline = seg.airline || seg.flight.slice(0, 2);
  const plus = segsPlus([seg]);
  const night = segsNight([seg]);
  return ReactDOM.createPortal(
    <div className="sheet-wrap" role="dialog" aria-modal="true" aria-label={`Flight ${seg.flight}`} onClick={e => { if (e.target === e.currentTarget) onClose(); }}>
      <div className="sheet peek">
        <div className="pk-top">
          <AirlineLogo code={airline} size={34} />
          <span className="pk-no"><b>{seg.flight}</b>{sub && <small>{sub}</small>}</span>
          <span className={`tp-status t-${st2.tone}`}>{st2.label}</span>
        </div>
        <div className="pk-route">
          <span className="pk-end"><b>{seg.dep}</b><small>{tm(depTime) || ''}</small></span>
          <svg className="pk-arc" viewBox="0 0 200 50" preserveAspectRatio="none" aria-hidden="true">
            <path d="M8 42 Q100 -14 192 42" fill="none" stroke="currentColor" strokeWidth="1.6" strokeDasharray="4 5" />
            <circle cx="8" cy="42" r="4.5" className="pk-a" /><circle cx="192" cy="42" r="4.5" className="pk-b" />
          </svg>
          <span className="pk-end right"><b>{seg.arr}</b>
            <small>{night && <MoonGlyph />}{tm(arrTime) || ''}{plus > 0 && <sup>+{plus}</sup>}</small></span>
        </div>
        <div className="pk-cities"><span>{(ap[seg.dep] && ap[seg.dep].city) || ''}</span><span>{(ap[seg.arr] && ap[seg.arr].city) || ''}</span></div>
        {/* The time difference: "Los Angeles is 3 hours behind", "Lands Wed 7:25 AM · Paris is 6 hours ahead". */}
        <ZoneNote parts={segZoneParts(seg, (ap[seg.arr] && ap[seg.arr].city) || seg.arr)} />
        {!left && live && <LateWhy why={live.why} swap={live.swap} />}
        {(on || !(left || cancelled)) && <SeatLine seg={seg} seats={seats} on={on} depAbs={depAbs} board />}
        <div className="nd-cells pk-cells">
          {left ? (
            <>
              <span><i>{landed ? 'Arrived' : 'Arrives'}</i><b>{arrGate ? `Gate ${arrGate}` : live && live.arrTerminal ? `Terminal ${live.arrTerminal}` : seg.arr}</b>
                <GateWas was={gateWas(arrGate, seg.flight, seg.date, seg.arr, 'arr')} /></span>
              {landed ? <span><i>Bags</i><b>{belt ? `Belt ${belt}` : '—'}</b></span>
                : <span><i>Lands</i><b>{tm(arrTime) || '—'}</b></span>}
              {landed ? <span><i>Landed</i><b>{tm(arrTime) || '—'}</b></span>
                : <span><i>Lands in</i><b>{arrAbs ? untilText(arrAbs - now).replace(/^in /, '') : '—'}</b></span>}
            </>
          ) : (
            <>
              <span><i>Gate</i><b>{(live && live.gate) || '—'}</b>
                <GateWas was={gateWas(live && live.gate, seg.flight, seg.date, seg.dep)} /></span>
              <span><i>Boards</i><b>{boards || '—'}</b></span>
              <span><i>Departs</i><b>{cancelled || !depAbs ? '—' : depAbs - now < 48 * 3600e3 ? untilText(depAbs - now).replace(/^in /, '') : dayLabel(seg.date)}</b></span>
            </>
          )}
        </div>
        {left ? (
          onDetails && <button type="button" className="primary pk-loads" data-haptic onClick={onDetails}>Flight details</button>
        ) : (
          <>
            {onLoads && <CheckLoads seg={{ ...seg, depAbs }} className="pk-loads" onClick={onLoads} />}
            {onDetails && <button type="button" className="pk-more" onClick={onDetails}>Open full flight details</button>}
          </>
        )}
      </div>
    </div>,
    document.body,
  );
}

function PlanTab({ settings, plans, setPlans, marks, onMark, onToast, onLoads, onTravelSite, onShare, onAlerts, pushInfo, readOnly, shareId, onOpenFlight, onGo, active = true, onFlew, isFlown, onEnableAlerts, onCost, onStatus }) {
  const [status, setStatus] = useState(() => (shareId ? {} : loadHomeStatus()));
  useEffect(() => { if (onStatus) onStatus(status); }, [status]);
  const [peek, setPeek] = useState(null);
  // What you saw, or what someone shared, for each flight; a family link shows Waypoint's guess only.
  const seen = useSeen();
  const feed = useLoadsFeed(!readOnly);
  const seatsOf = s => (readOnly ? null : seatsFor(s, seen, feed));
  useLiveClock();
  const [openTrips, setOpenTrips] = useState(() => new Set());
  const tripAirports = useAirports(plans.flatMap(p => p.options.flatMap(o => o.segments.flatMap(s => [s.dep, s.arr]))));
  const cityOf = c => (tripAirports[c] && tripAirports[c].city) || c;
  useEffect(() => {
    if (shareId || !plans.length) return; // trips not loaded yet: keep what's saved
    saveHomeStatus(status, new Set(plans.flatMap(p => p.options.flatMap(o => o.segments.map(segKey)))));
  }, [status, plans]);
  const [busy, setBusy] = useState('');
  const [staysFor, setStaysFor] = useState(''); // trip whose hotel/car sheet is open
  const [askFor, setAskFor] = useState(''); // trip whose "Ask for loads" sheet is open
  const { ask: askOne } = React.useContext(LoadsCtx);

  const move = (pi, oi, d) => setPlans(ps => ps.map((p, i) => {
    if (i !== pi) return p;
    const o = [...p.options];
    const j = oi + d;
    if (j < 0 || j >= o.length) return p;
    [o[oi], o[j]] = [o[j], o[oi]];
    return { ...p, options: o };
  }));
  const optId = (p, o) => `${p.key}|${o.segments.map(segKey).join('>')}`;
  const flightsIn = o => o.segments.map(x => x.flight).join(' + ');
  // Out of the list, with a few seconds to change your mind. The list as it is after the question, since it may have
  // changed while that was open (an update from another device).
  const nowPlans = React.useRef(plans);
  nowPlans.current = plans;
  const takeOut = (fn, text, back) => {
    const was = nowPlans.current;
    const left = fn(was);
    setPlans(fn);
    if (onToast) onToast({ text, back, undo: () => setPlans(ps => putBackTrips(ps, was, left)) });
  };
  const removeOption = async (pi, oi) => {
    const o = plans[pi].options[oi];
    if (!await askConfirm(`Remove ${flightsIn(o)} from your trips?`)) return;
    takeOut(ps => ps
      .map(p => (p.key === plans[pi].key ? { ...p, options: p.options.filter(x => x !== o) } : p))
      .filter(p => p.options.length), `Removed ${flightsIn(o)} from your trips.`, `${flightsIn(o)} ${o.segments.length > 1 ? 'are' : 'is'} back.`);
  };
  const removePlan = async pi => {
    const { key, title, options: { length: n } } = plans[pi];
    if (!await askConfirm(`Delete the whole trip "${title}"${n > 1 ? ` and its ${n} flight options` : ''}?`)) return;
    takeOut(ps => ps.filter(p => p.key !== key), `Deleted ${title}.`, `${title} is back.`);
  };

  // Select several flights (or everything) and delete them at once.
  const [selecting, setSelecting] = useState(false);
  const [picked, setPicked] = useState(() => new Set());
  const allIds = plans.flatMap(p => p.options.map(o => optId(p, o)));
  const toggle = ids => setPicked(prev => {
    const next = new Set(prev);
    const on = ids.every(id => next.has(id));
    ids.forEach(id => (on ? next.delete(id) : next.add(id)));
    return next;
  });
  const stopSelecting = () => { setSelecting(false); setPicked(new Set()); };
  const deletePicked = async () => {
    const n = allIds.filter(id => picked.has(id)).length;
    if (!n) return;
    const everything = n === allIds.length;
    if (!await askConfirm(everything ? `Delete all ${n} flight option${n === 1 ? '' : 's'} from your trips?`
      : `Delete ${n} selected flight option${n === 1 ? '' : 's'}?`)) return;
    takeOut(ps => ps.map(p => ({ ...p, options: p.options.filter(o => !picked.has(optId(p, o))) })).filter(p => p.options.length),
      `Deleted ${n} flight option${n === 1 ? '' : 's'}.`, `${n === 1 ? 'It is' : 'They are'} back.`);
    stopSelecting();
  };

  // Live status for one flight, read the same way as the flight screen (actual, then expected time).
  async function liveFor(s, fresh, soft) {
    try {
      const d = shareId
        ? await api('/api/flight', { flight: s.flight, date: s.date, ...(soft ? { bg: '1' } : {}) }, '', 'GET', { 'X-Share-Id': shareId })
        : fresh ? await apiFresh('/api/flight', { flight: s.flight, date: s.date }, settings)
          : await apiCached('/api/flight', { flight: s.flight, date: s.date }, settings, 5 * 60e3, soft);
      if (d.adbCheck?.found === false) return { missing: true };
      const e = d.legs.find(x => x.dep === s.dep) || d.legs[0];
      if (!e) return { missing: true };
      const t = e.times || {};
      return {
        status: e.status, live: e.live, gate: e.gates?.depGate, terminal: e.gates?.depTerminal,
        est: t.actDep?.time || t.estDep?.time || e.airlineSchedule?.revisedDep || null,
        sched: e.airlineSchedule?.schedDep || t.schedDep?.time,
        delay: t.depDelay,
        arrEst: t.actArr?.time || t.estArr?.time || e.airlineSchedule?.revisedArr || null,
        arrSched: e.airlineSchedule?.schedArr || t.schedArr?.time,
        arrDelay: t.arrDelay,
        depAbs: e.depAbs, arrAbs: e.arrAbs, duration: e.duration, schedArrAbs: e.schedArrAbs,
        arrGate: e.gates?.arrGate, arrTerminal: e.gates?.arrTerminal, baggage: e.gates?.baggage,
        why: e.why || null, swap: e.swap || null,
        at: Date.now(),
      };
    } catch (err) {
      return { error: err.message };
    }
  }

  async function refresh(plan, fresh = true, soft = false) {
    if (fresh) { setBusy(plan.key); track('home:refresh'); }
    const segs = plan.options.flatMap(o => o.segments)
      .filter(s => fresh || isLiveWindow(s));
    // All flights at once (one after another made the last ones wait for every lookup before them).
    const seen = new Set();
    await Promise.all(segs.map(async s => {
      const k = segKey(s);
      if (seen.has(k)) return;
      seen.add(k);
      const v = await liveFor(s, fresh, soft);
      if (!fresh && (v.error || v.missing)) return; // quiet background update: keep what we had
      setStatus(prev => ({ ...prev, [k]: v }));
    }));
    if (fresh) setBusy('');
  }

  // Flights around now (from 6 hours before departure until 2 hours after landing) update
  // by themselves when Home is open: once on opening, then every 5 minutes, reusing the
  // phone's 5-minute cache so it costs no more than opening the flight. Landing = the later of the
  // timetable's and the one Home's last report gave: a flight delayed past its timetable landing
  // stopped updating, so "Landed", the arrival gate and the bag belt never came.
  const isLiveWindow = s => {
    const now = Date.now();
    if (!s.depAbs || !s.arrAbs) return false;
    const v = liveOfSeg(status, s);
    const lands = Math.max(s.arrAbs, (v && !/cancel/i.test(String(v.status || '')) && v.arrAbs) || 0);
    return now > s.depAbs - 6 * 3600e3 && now < lands + 2 * 3600e3;
  };
  const liveKey = plans.flatMap(p => p.options.flatMap(o => o.segments)).filter(isLiveWindow).map(segKey).join(',');
  useEffect(() => {
    if (!active || !liveKey || (!settings.hasAirLabs && !settings.hasAdb && !shareId)) return undefined;
    let last = 0;
    const run = soft => { last = Date.now(); plans.forEach(p => refresh(p, false, soft)); };
    run(false);
    // By the timer: the alert check's copy will do (a page left open for hours, like At the airport, costs almost nothing).
    const id = setInterval(() => run(true), 5 * 60e3);
    // Coming back to the page (switching back to Safari, unlocking the phone, or the Home Screen app
    // waking up): check straight away rather than waiting for the 5-minute timer, which a phone pauses
    // while the page is in the background.
    const back = () => { if (document.visibilityState === 'visible' && Date.now() - last > 45e3) run(false); };
    document.addEventListener('visibilitychange', back);
    window.addEventListener('pageshow', back);
    window.addEventListener('focus', back);
    return () => {
      clearInterval(id);
      document.removeEventListener('visibilitychange', back);
      window.removeEventListener('pageshow', back);
      window.removeEventListener('focus', back);
    };
  }, [active, liveKey]);

  // Pull down at the top of Home to refresh: fresh live status for the flights around now (the ones
  // that can change), so it never spends lookups on next month's trips.
  const [pull, setPull] = useState(0); // 0..1 while pulling, 2 while refreshing
  const pullRef = React.useRef({ y: null, d: 0 });
  useEffect(() => {
    if (!active || readOnly || !liveKey) return undefined;
    const start = e => { pullRef.current = { y: window.scrollY <= 0 && !document.querySelector('.fl-sheet, .assist') ? e.touches[0].clientY : null, d: 0 }; };
    const move = e => {
      const p = pullRef.current;
      if (p.y == null) return;
      p.d = Math.max(0, e.touches[0].clientY - p.y);
      if (window.scrollY > 0) { p.y = null; setPull(0); return; }
      setPull(v => (v === 2 ? 2 : Math.min(1, p.d / 90)));
    };
    const end = async () => {
      const p = pullRef.current;
      pullRef.current = { y: null, d: 0 };
      if (p.d < 90) { setPull(v => (v === 2 ? 2 : 0)); return; }
      setPull(2);
      haptic();
      const segs = plans.flatMap(pl => pl.options.flatMap(o => o.segments)).filter(isLiveWindow);
      const seen = new Set();
      await Promise.all(segs.filter(x => !seen.has(segKey(x)) && seen.add(segKey(x))).map(async x => {
        const v = await liveFor(x, true);
        setStatus(prev => ({ ...prev, [segKey(x)]: v }));
      }));
      setPull(0);
    };
    window.addEventListener('touchstart', start, { passive: true });
    window.addEventListener('touchmove', move, { passive: true });
    window.addEventListener('touchend', end);
    return () => { window.removeEventListener('touchstart', start); window.removeEventListener('touchmove', move); window.removeEventListener('touchend', end); };
  }, [active, readOnly, liveKey, plans]);

  // Flights leave Home by themselves 2 hours after they land (the last flight of an option,
  // using the live landing time when there is one). A flight still in the air stays.
  const landedAt = s => {
    const v = status[segKey(s)];
    const live = v && !v.error && !v.missing ? v : null;
    // Still flying by its last report: wait, unless that report is long past its own landing time (the update
    // that would have said "landed" never came, e.g. while lookups were paused).
    if (live && ['active', 'en-route', 'started'].includes(String(live.status || '').toLowerCase())) {
      const due = live.arrAbs || s.arrAbs;
      if (!due || Date.now() < due + 3 * 3600e3) return Infinity;
      return due;
    }
    if (live && live.arrAbs) return Math.max(live.arrAbs, s.arrAbs || 0);
    if (s.arrAbs) return s.arrAbs + ((live && live.arrDelay) || 0) * 60000;
    // Older saved flights without times: the end of the day after the flight.
    return Date.parse(`${s.arrDate || s.date}T00:00:00Z`) + 2 * 86400e3;
  };
  // Without a live report, wait for one check (it may have been delayed), or 8 hours.
  const hasLive = s => { const v = status[segKey(s)]; return Boolean(v && !v.error); };
  const isDone = o => {
    const last = o.segments[o.segments.length - 1];
    const t = landedAt(last);
    if (Date.now() < t + 2 * 3600e3) return false;
    return hasLive(last) || !last.arrAbs || Date.now() > t + 8 * 3600e3;
  };
  const checked = React.useRef(new Set());
  const [, tickPrune] = useState(0);
  useEffect(() => {
    if (readOnly) return undefined;
    const id = setInterval(() => tickPrune(n => n + 1), 5 * 60e3);
    return () => clearInterval(id);
  }, [readOnly]);
  useEffect(() => {
    if (readOnly) return;
    // Landed more than 2 hours ago by the timetable but no live report yet: check once.
    if (settings.hasAirLabs || settings.hasAdb) {
      plans.forEach(p => p.options.forEach(o => {
        const last = o.segments[o.segments.length - 1];
        const k = segKey(last);
        if (hasLive(last) || checked.current.has(k) || !last.arrAbs) return;
        if (Date.now() < last.arrAbs + 2 * 3600e3 || Date.now() > last.arrAbs + 8 * 3600e3) return;
        checked.current.add(k);
        liveFor(last, false).then(v => setStatus(prev => ({ ...prev, [k]: v })));
      }));
    }
    if (!plans.some(p => p.options.some(isDone))) return;
    setPlans(ps => ps.map(p => ({ ...p, options: p.options.filter(o => !isDone(o)) })).filter(p => p.options.length));
  });

  const check = !readOnly && <EstimateCheck marks={marks} />;
  // The trip Home's board is about: the board already says what's wrong and what to do, so no Plan B box on its rows.
  const boardTrip = readOnly ? '' : (followed(plans, status, marks) || { plan: {} }).plan.key;
  // The flight Check loads and Details are about: the one that counts now, else the first plan still to leave.
  const nextOf = p => {
    const now = Date.now();
    const r = tripNow(p, status, marks, now);
    if (r && !r.over && r.x.dep > now) return r.x.s;
    const firsts = p.options.map(o => o.segments[0]).filter(Boolean);
    const open = firsts.filter(x => outcomeOf(marks, x) !== 'off' && !liveSeg(x, status).cancelled);
    return open.find(x => (liveSeg(x, status).dep || Infinity) > now) || (r && !r.over && r.x.s) || firsts[0];
  };
  // What's folded away: one trip's extras (checklist, companions, alerts, delete) and one option's edit links.
  const [more, setMore] = useState('');
  const [editing, setEditing] = useState('');
  const tripWhen = p => {
    const r = readOnly ? null : tripNow(p, status, marks, Date.now());
    const passed = r && r.passed.length > 0; // the first choice is cancelled, or you didn't get on it
    const o = passed && !r.over ? r.segs.map(x => x.s) : p.options[0]?.segments;
    const f = o?.[0];
    const l = o?.slice(-1)[0];
    if (!f || !/^\d{4}-\d{2}-\d{2}$/.test(f.date || '')) return null;
    const d = new Date(`${f.date}T12:00:00Z`);
    const part = o => d.toLocaleDateString(undefined, { timeZone: 'UTC', ...o });
    const today = new Date(); const iso = x => `${x.getFullYear()}-${String(x.getMonth() + 1).padStart(2, '0')}-${String(x.getDate()).padStart(2, '0')}`;
    const tomorrow = new Date(today.getFullYear(), today.getMonth(), today.getDate() + 1); // the calendar's next day (24 hours on missed it the night the clocks change)
    // "Today"/"Tomorrow" from when the flight really leaves on this phone's clock (a Hong Kong morning
    // departure is still this evening in Los Angeles), and "In the air" while it's flying.
    const lv = s2 => { const v = status[segKey(s2)]; return v && !v.error && !v.missing ? v : null; };
    const depAt = (lv(f) && lv(f).depAbs) || f.depAbs;
    const arrAt = (lv(l) && lv(l).arrAbs) || l.arrAbs;
    const now = Date.now();
    const landed = /landed|arrived/i.test(String((lv(l) && lv(l).status) || ''));
    const local = depAt ? iso(new Date(depAt)) : f.date;
    const label = passed && (r.over || !r.on) ? (local === iso(today) || (r.over && now >= depAt) ? 'Today' : local === iso(tomorrow) ? 'Tomorrow' : fmtDay(f.date))
      : depAt && arrAt && now >= depAt && now < arrAt && !landed ? 'In the air'
      : arrAt && (landed || now >= arrAt) ? 'Landed'
      : local === iso(today) ? 'Today' : local === iso(tomorrow) ? 'Tomorrow' : fmtDay(f.date);
    return {
      date: f.date, dep: f.dep, arr: l.arr, month: part({ month: 'short' }), day: part({ day: 'numeric' }),
      weekday: label,
      full: part({ weekday: 'long', month: 'long', day: 'numeric' }),
      plan: !passed ? '' : r.over ? 'No plans left' : r.on ? `On Plan ${String.fromCharCode(65 + r.i)}` : `Plan ${String.fromCharCode(65 + r.i)} is next`,
    };
  };
  // Everything else for one flight option, from its ••• button or by pressing and holding its card.
  const optionMenu = (pi, oi, o) => {
    const p = plans[pi];
    // Got on / Didn't get on for the flight of this option that leaves next (from 12 hours before) or left last.
    // Kept in this phone's storage only; your seat turns green in the row.
    const s = o.segments.filter(x => !x.depAbs || x.depAbs - Date.now() < 12 * 3600e3).pop();
    const was = s && marks[segKey(s)] && marks[segKey(s)].outcome;
    const mark = v => () => {
      onMark(segKey(s), was === v ? { outcome: null, est: null }
        : { outcome: v, est: (marks[segKey(s)] && marks[segKey(s)].est) || estLevel(s), route: `${s.dep}-${s.arr}` });
      if (was !== v && onToast) onToast(v === 'on' ? `You got on ${s.flight}.` : `Noted: you didn't get on ${s.flight}.`);
    };
    askActions(flightsIn(o), [
      onMark && s && { label: was === 'on' ? 'Undo "Got on"' : `Got on ${s.flight}`, run: mark('on') },
      onMark && s && was !== 'on' && { label: was === 'off' ? 'Undo "Didn\u2019t get on"' : `Didn't get on ${s.flight}`, run: mark('off') },
      onFlew && !isFlown(o.segments) && { label: 'I flew this', run: () => onFlew(o.segments) },
      { label: 'Open flight details', run: () => onOpenFlight && onOpenFlight(o.segments[0]) },
      p.options.length > 1 && oi > 0 && { label: oi === 1 ? 'Make this the first choice' : 'Move up', run: () => move(pi, oi, -1) },
      p.options.length > 1 && oi < p.options.length - 1 && { label: 'Move down', run: () => move(pi, oi, 1) },
      { label: p.options.length > 1 ? 'Remove this option' : 'Remove from your trips', danger: true, run: () => removeOption(pi, oi) },
    ]);
  };
  if (!plans.length) {
    return (
      <>
        <section className="panel home-empty">
          <h2>No trips yet</h2>
          <p className="meta-line">
            Find a flight and tap + to add it here. Your trips show your first choice and backups for each travel day,
            with live times and gates.
          </p>
          {onGo && (
            <div className="home-go">
              <button type="button" className="primary" onClick={() => onGo('routes')}>Find routes</button>
              <button type="button" className="secondary" onClick={() => onGo('flight')}>Look up a flight</button>
            </div>
          )}
        </section>
        {check}
      </>
    );
  }
  return (
    <>
      {readOnly && <p className="meta-line">Flights around today update by themselves every few minutes.</p>}
      {pull > 0 && (
        <div className={`pull-hint${pull === 2 ? ' busy' : pull >= 1 ? ' ready' : ''}`} role="status"
          style={pull < 2 ? { opacity: pull, transform: `translateY(${Math.round(pull * 8)}px)` } : undefined}>
          <span className="pull-spin" style={pull < 2 ? { transform: `rotate(${Math.round(pull * 270)}deg)` } : undefined} />
          {pull === 2 ? 'Updating live times…' : pull >= 1 ? 'Let go to update' : 'Pull to update'}
        </div>
      )}
      {!readOnly && (
        <div className={`select-bar${selecting ? ' on' : ''}`}>
          {!selecting ? (
            <>
              <b className="sec-title">Trips</b>
              <button type="button" className="link" onClick={() => setSelecting(true)}>Edit</button>
            </>
          ) : (
            <>
              <button type="button" className="link" onClick={() => setPicked(picked.size === allIds.length ? new Set() : new Set(allIds))}>
                {picked.size === allIds.length ? 'Clear all' : 'Select all'}
              </button>
              <button type="button" className="danger-btn" disabled={!picked.size} onClick={deletePicked}>
                {picked.size === allIds.length ? 'Delete all' : `Delete${picked.size ? ` (${picked.size})` : ''}`}
              </button>
              <button type="button" className="link" onClick={stopSelecting}>Done</button>
            </>
          )}
        </div>
      )}
      <div className="trips-grid">
      {plans.map((p, pi) => { const w = tripWhen(p); const backups = p.options.length - 1; return (
        <section className="plan-trip" key={p.key}>
          {pi > 0 && !selecting && !openTrips.has(p.key) && w ? (() => {
            // Later trips fold to one line (the mock-up); tap to open the full panel.
            const f = p.options[0].segments[0];
            const days = Math.round((Date.parse(`${w.date}T12:00:00Z`) - Date.parse(`${todayISO()}T12:00:00Z`)) / 864e5);
            return (
              <button type="button" className="trip-compact" onClick={() => setOpenTrips(x => new Set([...x, p.key]))}
                aria-label={`${p.title}, ${w.weekday}. Show its flights.`}>
                <span className="tc-date"><small>{w.month}</small><b>{w.day}</b></span>
                <span className="tc-main">
                  <b>{cityOf(w.dep)} to {cityOf(w.arr)}</b>
                  <small><DotLine parts={[f.flight, f.time && tm(f.time), `${p.options.length} option${p.options.length === 1 ? '' : 's'}`]} /></small>
                </span>
                <span className="tc-when">{days <= 0 ? w.weekday : days === 1 ? 'Tomorrow' : `${days} days`}</span>
              </button>
            );
          })() : <>
          {/* One panel per trip (Dec 2026, the user's mock-up): the route in words, one row per option (A, B, C:
              flight · time, the standby estimate meter, live status), then Check loads, Share, •••. Tap a row to
              open the flight; press and hold (or •••) for its menu. */}
          <div className="trip-panel">
            <div className="tp-head">
              {selecting && (
                <input type="checkbox" className="pick-box" aria-label={`Select ${p.title}`} checked={p.options.every(o => picked.has(optId(p, o)))}
                  onChange={() => toggle(p.options.map(o => optId(p, o)))} />
              )}
              <button type="button" className="tp-title" disabled={selecting}
                onClick={() => p.options[0] && setPeek({ seg: p.options[0].segments[0], segs: p.options[0].segments })}>
                <h2 aria-label={p.title}>{w ? `${cityOf(w.dep)} to ${cityOf(w.arr)}` : p.title}</h2>
                <p><DotLine parts={[w && w.weekday, w && w.plan ? w.plan : backups > 0 ? `First choice and ${backups} backup${backups === 1 ? '' : 's'}` : 'First choice only']} /></p>
                {!selecting && <svg className="tp-chev" viewBox="0 0 24 24" aria-hidden="true"><path d="M9 6l6 6-6 6" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round" /></svg>}
              </button>
            </div>
            <ol className="tp-rows">
              {p.options.map((o, oi) => {
                const f = o.segments[0];
                const lv = status[segKey(f)];
                const live = lv && !lv.error && !lv.missing ? lv : null;
                const last = o.segments[o.segments.length - 1];
                // The status is the flight's that counts at this moment: the first one that hasn't landed. The seats are
                // the next one's still to leave (the second one's once the first is in the air). Got on turns its row
                // green and stays with the trip.
                const now = Date.now();
                const cur = o.segments.find(x => (segLandsAt(x, liveOfSeg(status, x)) || Infinity) > now) || last;
                const curLive = liveOfSeg(status, cur);
                const st2 = curLive ? flightStatus({ status: curLive.status, depAbs: curLive.depAbs || cur.depAbs, arrAbs: curLive.arrAbs || cur.arrAbs,
                  depDelay: curLive.delay, arrDelay: curLive.arrDelay, live: true, schedArrAbs: curLive.schedArrAbs })
                  : flightStatus({ depAbs: cur.depAbs, arrAbs: cur.arrAbs });
                const ahead = o.segments.find(x => !((segLeavesAt(x, liveOfSeg(status, x)) || Infinity) <= now));
                const seat = ahead || last;
                const gone = (segLeavesAt(f, live) || Infinity) <= now && !(live && /cancel/i.test(String(live.status || '')));
                const got = o.segments.slice().reverse().find(x => marks[segKey(x)] && marks[segKey(x)].outcome === 'on');
                const on = Boolean(got) && (got === seat || !ahead);
                const seats = seatsOf(seat);
                const day = f.date !== (p.options[0].segments[0] || {}).date ? onDay(f.date).replace(/^on /, '') : '';
                const time = (live && live.est) || f.time;
                const gate = live && live.gate && !gone ? `gate\u00a0${live.gate}` : '';
                const stopsN = o.segments.length - 1;
                // The status only when it says something: late, cancelled, in the air. A quiet row is on time.
                const news = !/^(Scheduled|On time)$/.test(st2.label) ? <span className={`tp-status t-${st2.tone}`}>{st2.label}</span> : null;
                // On the way: which flight the seats at the end of the row are about.
                const missed = o.segments.some(x => outcomeOf(marks, x) === 'off');
                const nextLive = gone && ahead ? liveOfSeg(status, ahead) : null;
                const nextUp = gone && ahead && !missed ? [`Next: ${ahead.flight}`, tm((nextLive && nextLive.est) || ahead.time),
                  nextLive && nextLive.gate && `gate\u00a0${nextLive.gate}`].filter(Boolean).join(', ') : '';
                const flown = onFlew && isFlown(o.segments);
                const isPicked = selecting && picked.has(optId(p, o));
                return (
                  <li key={o.segments.map(segKey).join('>')}>
                    <Hold className="tp-hold" onHold={readOnly || selecting ? null : () => optionMenu(pi, oi, o)}>
                      <button type="button" className={`tp-row${isPicked ? ' picked' : ''}${missed ? ' missed' : ''}`}
                        onClick={selecting ? () => toggle([optId(p, o)]) : () => setPeek({ seg: f, segs: o.segments })}
                        aria-label={[`${oi === 0 ? 'First choice' : `Backup ${oi}`}: ${flightsIn(o)}`, time && `leaves ${tm(time)}`, day, gate,
                          missed ? "you didn't get on" : spokenStatus(st2.label), nextUp, !missed && (!gone || ahead || on) ? seatSpoken(seats, estLevel(seat), on) : ''].filter(Boolean).join(', ')}>
                        {selecting ? <span className={`tp-tick${isPicked ? ' on' : ''}`} aria-hidden="true" />
                          : <span className={`tp-idx${oi === 0 ? ' first' : ''}`}>{String.fromCharCode(65 + oi)}</span>}
                        <span className="tp-main">
                          <b>{tm(time) || o.segments.map(x => x.flight).join(' + ')}{f.time && time !== f.time && !gone && <s>{tm(f.time)}</s>}</b>
                          <span className="tp-sub">{[time && o.segments.map(x => x.flight).join(' + '), stopsN > 0 && `${stopsN}\u00a0stop${stopsN > 1 ? 's' : ''}`, day, gate, flown && 'flown'].filter(Boolean).join(', ')}</span>
                          {nextUp && <span className="tp-sub tp-next">{nextUp}</span>}
                          {(ahead || !gone) && !missed && news}
                          <NightTag kind={segsNight(o.segments)} />
                        </span>
                        {missed ? <span className="tp-status t-muted">Didn't get on</span> : gone && !ahead && !on ? news
                          : <SeatMini seg={seat} seats={seats} on={on} depAbs={segLeavesAt(seat, liveOfSeg(status, seat))} note={on && !ahead ? news : null} />}
                      </button>
                    </Hold>
                    {o.segments.map(s => {
                      // Delay rescue: does a late flight break the next connection? By when it really lands (its
                      // report's landing time, not the timetable plus the departure delay) and when the next one
                      // really leaves (late too, often).
                      const st = liveOfSeg(status, s);
                      const k = o.segments.indexOf(s);
                      const next = o.segments[k + 1];
                      if (!st || !next || !((st.delay || 0) > 0 || (st.arrDelay || 0) > 0)) return null;
                      const lands = segLandsAt(s, st), leaves = segLeavesAt(next, liveOfSeg(status, next));
                      if (!lands || !leaves) return null;
                      const spare = (leaves - lands) / 60000;
                      if (spare >= (settings.minConnect || 45)) return null;
                      const rest = o.segments.slice(k + 1);
                      return (
                        <div className="rescue" key={segKey(s)}>
                          <span className="warn-text">
                            {spare < 0 ? 'Connection will be missed' : `Only ${Math.round(spare)} minutes to connect`} in {s.arr}.
                          </span>
                          {!readOnly && (
                            <button type="button" className="loads-btn compact"
                              onClick={() => onLoads({ segments: [{ ...rest[0], dep: s.arr }, ...rest.slice(1)], view: 'backups' })}>
                              Other ways from {s.arr}
                            </button>
                          )}
                        </div>
                      );
                    })}
                    {!readOnly && !selecting && p.key !== boardTrip && (() => {
                      if (p.options.some(x => x.segments.some(y => marks[segKey(y)] && marks[segKey(y)].outcome === 'on'))) return null;
                      const t = optionTrouble(o, status, settings, seatsOf);
                      if (!t) return null;
                      const rest = o.segments.slice(t.from);
                      const segs = t.at ? [{ ...rest[0], dep: t.at }, ...rest.slice(1)] : rest;
                      const hasBackup = oi < p.options.length - 1;
                      return (
                        <div className={t.soft ? 'plan-b soft' : 'plan-b'}>
                          <b>Plan B</b>
                          <span>{t.why[0].toUpperCase() + t.why.slice(1)}.{hasBackup ? ` Plan ${String.fromCharCode(66 + oi)} is below, or see` : ' See'} the next ways to {last.arr}.</span>
                          <button type="button" className="loads-btn compact" data-haptic onClick={() => onLoads({ segments: segs, view: 'backups' })}>
                            Next flights to {last.arr}
                          </button>
                        </div>
                      );
                    })()}
                  </li>
                );
              })}
            </ol>
            {(() => {
              const next = p.options.filter(o => !o.segments.some(x => outcomeOf(marks, x) === 'off')).map(o => o.segments.find(x => !((segLeavesAt(x, liveOfSeg(status, x)) || Infinity) <= Date.now()))).filter(Boolean);
              const real = next.filter(s => seatsOf(s)).length;
              if (!real || real === next.length) return null;
              return <p className="sl-legend" aria-hidden="true"><span><i className="real" />Seats someone saw</span><span><i className="guess" />Waypoint's guess</span></p>;
            })()}
            {!selecting && (
              <div className="tp-actions">
                {readOnly ? (
                  <button type="button" className="secondary" disabled={busy === p.key} onClick={() => refresh(p)}>
                    {busy === p.key ? 'Updating…' : 'Refresh'}
                  </button>
                ) : (
                  <>
                    {/* Check loads goes straight to the employee travel site (flight number copied); Details shows
                        Waypoint's own flight screen with everything else. */}
                    {(() => {
                      const r = tripNow(p, status, marks, Date.now());
                      if (r && r.over) return <button type="button" className="secondary ck-loads" data-haptic onClick={() => onLoads({ segments: p.options[0].segments, view: 'backups' })}>Find other flights</button>;
                      const s = nextOf(p);
                      return <CheckLoads seg={s} onClick={() => onTravelSite(s)} />;
                    })()}
                    <button type="button" className="secondary" onClick={() => {
                      const s = nextOf(p);
                      if (onOpenFlight && s) onOpenFlight(s); else onLoads({ segments: p.options[0].segments });
                    }}>Details</button>
                    <button type="button" className="secondary tp-more" aria-label={`More for the ${w ? `${w.dep} to ${w.arr}` : ''} trip`}
                      onClick={() => askActions(p.title, [
                        { label: p.share ? 'Copy family link' : 'Share with family', run: () => onShare(p) },
                        askable(p).length > 0 && { label: askable(p).length > 1 ? 'Ask for loads on every plan' : 'Ask for loads',
                          run: () => (askable(p).length > 1 ? setAskFor(p.key) : askOne(askable(p)[0].s)) },
                        { label: 'Loads and standby for these flights', run: () => onLoads({ segments: p.options[0].segments }) },
                        { label: busy === p.key ? 'Updating…' : 'Update every flight now', run: () => refresh(p) },
                        onCost && { label: 'Estimate non-rev cost', run: () => onCost(p) },
                        { label: `Hotel & car${(p.stays || []).length ? ` · ${p.stays.length}` : ''}`, run: () => setStaysFor(p.key) },
                        { label: more === p.key ? 'Hide checklist and companions' : 'Checklist and travel companions', run: () => setMore(more === p.key ? '' : p.key) },
                        { label: 'Save as PDF', run: () => printTrip(p, status) },
                        !p.watch && onEnableAlerts && { label: 'Turn on phone alerts', run: onEnableAlerts },
                        { label: 'Delete trip', danger: true, run: () => removePlan(pi) },
                      ])}>•••</button>
                  </>
                )}
              </div>
            )}
          </div>
          </>}
          {askFor === p.key && <AskAllSheet plan={p} onClose={() => setAskFor('')} />}
          {staysFor === p.key && (
            <TripStaysSheet plan={p} onClose={() => setStaysFor('')}
              onChange={np => setPlans(ps => ps.map(x => (x.key === p.key ? np : x)))}
              onUndo={fn => setPlans(ps => ps.map(x => (x.key === p.key ? fn(x) : x)))} />
          )}
          {!readOnly && !selecting && more === p.key && (
            <div className="trip-more">
              <TripChecklist plan={p} onChange={np => setPlans(ps => ps.map(x => (x.key === p.key ? np : x)))} />
              <Companions plan={p} onChange={np => setPlans(ps => ps.map(x => (x.key === p.key ? np : x)))} />
              <p className="hint">
                "Update every flight now" (in More) checks every flight in this trip, about one lookup per flight; pulling down at the top of Home updates just the flights around now.
                {p.share ? ' The family link updates when you change this plan.' : ''}
                {p.watch ? ' Notifications are on for every flight in this trip: delays, gate changes and cancellations.' : ''}
                {pushInfo && !pushInfo.ready ? ' Notifications need a one-time server setup (see the README).' : ''}
              </p>
            </div>
          )}
        </section>
      ); })}
      </div>
      {peek && (
        <FlightPeek seg={peek.seg} st={status[segKey(peek.seg)]} onClose={() => setPeek(null)} seats={seatsOf(peek.seg)}
          on={Boolean(marks[segKey(peek.seg)] && marks[segKey(peek.seg)].outcome === 'on')}
          onLoads={readOnly || !onTravelSite ? null : () => { const sg = peek.seg; setPeek(null); onTravelSite(sg); }}
          onDetails={onOpenFlight ? () => { const sg = peek.seg; setPeek(null); onOpenFlight(sg); } : null} />
      )}
      {check}
    </>
  );
}


/* ---------- load requests, open to everyone using Waypoint ----------
 * Anyone asks for loads on a real flight; whoever checks their travel site answers with
 * open seats and the standby count. The server deletes requests and answers
 * the day after the flight.
 */
const ago = ms => {
  const m = Math.round((Date.now() - ms) / 60000);
  const d = new Date(ms); // the day on this phone's calendar (in UTC, a late evening would already be the next day)
  return m < 1 ? 'just now' : m < 60 ? `${m} min ago` : m < 1440 ? `${Math.round(m / 60)}h ago` : fmtDay(`${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`);
};

async function reqApi(settings, method, path, body, extraHeaders = {}) {
  const res = await fetch(`/api/requests${path}`, {
    method,
    headers: { 'Content-Type': 'application/json', ...extraHeaders },
    body: body ? JSON.stringify(body) : undefined,
  });
  const d = await res.json().catch(() => ({}));
  if (!res.ok) throw Object.assign(new Error(d.error || `The server answered ${res.status}`), { status: res.status });
  return d;
}

// Delete loads you shared (the server only allows your own; the admin can remove any).
async function deleteAnswer(r, a, toast) {
  if (!await askConfirm(a.mine ? 'Delete the loads you shared?' : `Delete ${a.byName}'s loads? (admin)`)) return false;
  try {
    await postJSON(`/api/requests/${r.id}/answers/${a.id}`, null, 'DELETE');
    await refreshLoads(true);
    toast && toast('Loads deleted.');
    return true;
  } catch (e) {
    toast && toast(`Couldn't delete: ${e.message}`);
    return false;
  }
}

function AnswerLine({ a, onDelete }) {
  const parts = [
    a.first != null && `First ${a.first}`, a.comfort != null && `Comfort+ ${a.comfort}`,
    a.main != null && `Main ${a.main}`, a.standby != null && `${a.standby} on standby`,
  ].filter(Boolean);
  return (
    <li className="answer">
      <div>{parts.length ? <b>{parts.join(' · ')}</b> : null}{a.note && <span>{parts.length ? ' · ' : ''}{a.note}</span>}</div>
      <div className="meta-line">
        {a.mine ? 'You' : a.byName}, {ago(a.at)}
        {a.canRemove && onDelete && <> · <button type="button" className="link" onClick={onDelete}>Delete</button></>}
      </div>
    </li>
  );
}

function AnswerForm({ onSend }) {
  const [v, setV] = useState({ first: '', comfort: '', main: '', standby: '', note: '' });
  const [busy, setBusy] = useState(false);
  const num = (k, label) => (
    <label className="field">
      <span>{label}</span>
      <input type="number" inputMode="numeric" min="0" max="500" value={v[k]} onChange={e => setV({ ...v, [k]: e.target.value })} />
    </label>
  );
  return (
    <form className="answer-form" onSubmit={async e => {
      e.preventDefault();
      setBusy(true);
      const ok = await onSend(v);
      setBusy(false);
      if (ok) setV({ first: '', comfort: '', main: '', standby: '', note: '' });
    }}>
      <p className="hint">Open seats in each cabin, from your airline's travel site. Leave a box empty if you didn't see it.</p>
      <div className="row four">
        {num('first', 'First')}
        {num('comfort', 'Comfort+')}
        {num('main', 'Main')}
        {num('standby', 'Standby list')}
      </div>
      <label className="field">
        <span>Note (optional)</span>
        <input type="text" maxLength={200} value={v.note} placeholder="e.g. 3 positive space ahead" onChange={e => setV({ ...v, note: e.target.value })} />
      </label>
      <div className="actions"><button type="submit" className="primary" disabled={busy}>{busy ? 'Sending…' : 'Send loads'}</button></div>
    </form>
  );
}

function RequestCard({ r, settings, onOpenTravelNet, onChanged, onToast }) {
  const [answering, setAnswering] = useState(false);
  const seg = { flight: r.flight, airline: r.airline, dep: r.dep, arr: r.arr, date: r.date, time: r.time };
  const send = async v => {
    track('loads:answer');
    try {
      await reqApi(settings, 'POST', `/${r.id}/answers`, v);
      setAnswering(false);
      onChanged();
      onToast(`Thanks! ${r.mine ? 'Saved' : `${r.byName} will see your loads`}.`);
      return true;
    } catch (e) {
      onToast(`Couldn't send: ${e.message}`);
      return false;
    }
  };
  const removeIt = async () => {
    if (!await askConfirm(r.mine ? 'Remove your request?' : 'Remove this request? (admin)')) return;
    try { await reqApi(settings, 'DELETE', `/${r.id}`); onChanged(); } catch (e) { onToast(`Couldn't remove: ${e.message}`); }
  };
  return (
    <section className="panel request">
      <div className="sheet-head">
        <h2 className="req-title"><AirlineLogo code={r.airline || r.flight.slice(0, 2)} size={26} /> {r.flight} {r.dep} to {r.arr}</h2>
        {r.answers.length > 0 ? <span className="tag ok">{r.answers.length} answer{r.answers.length === 1 ? '' : 's'}</span>
          : <span className="tag warn">Waiting</span>}
      </div>
      <p className="meta-line">
        {dayLabel(r.date)}{r.time ? ` at ${tm(r.time)}` : ''}. Asked by {r.mine ? 'you' : r.byName}, {ago(r.created)}.
      </p>
      {r.note && <p className="request-note">{r.note}</p>}
      {r.answers.length > 0 && (
        <ul className="answers">
          {r.answers.slice().reverse().map(a => (
            <AnswerLine key={a.id} a={a} onDelete={async () => { if (await deleteAnswer(r, a, onToast)) onChanged(); }} />
          ))}
        </ul>
      )}
      <div className="actions fill">
        <button type="button" className="secondary" onClick={() => onOpenTravelNet(seg)}>Check loads</button>
        <button type="button" className={answering ? 'secondary' : 'primary'} onClick={() => setAnswering(!answering)}>
          {answering ? 'Cancel' : 'Answer'}
        </button>
        {r.canRemove && <button type="button" className="link" onClick={removeIt}>{r.mine ? 'Remove' : 'Remove (admin)'}</button>}
      </div>
      {answering && <AnswerForm onSend={send} />}
    </section>
  );
}

function AskForm({ settings, onAsk, prefill }) {
  const [mode, setMode] = useState('route');
  const [q, setQ] = useState({ from: settings.homeAirport || '', to: '', flight: '', date: todayISO() });
  const formRef = React.useRef(null);
  useEffect(() => {
    if (!prefill) return;
    setMode('route');
    setQ(v => ({ ...v, from: prefill.from || v.from, to: prefill.to || '', date: prefill.date || v.date }));
    setTimeout(() => formRef.current?.scrollIntoView({ behavior: 'smooth', block: 'start' }), 200);
  }, [prefill]);
  const [found, setFound] = useState({ status: 'idle' });
  const [pick, setPick] = useState(null);
  const [note, setNote] = useState('');
  const up = k => e => setQ({ ...q, [k]: e.target.value.toUpperCase() });
  const search = async e => {
    e.preventDefault();
    setPick(null);
    setFound({ status: 'loading' });
    const params = mode === 'flight'
      ? { flight: /^\d/.test(q.flight.trim()) ? `${settings.homeAirline || 'DL'}${q.flight.trim()}` : q.flight, date: q.date }
      : { from: q.from, to: q.to, date: q.date, airline: settings.homeAirline || '' };
    try {
      const d = await reqApi(settings, 'GET', `/flights?${new URLSearchParams(params)}`, null,
        {});
      setFound({ status: 'done', ...d });
      if (d.flights.length === 1) setPick(d.flights[0]);
    } catch (err) {
      setFound({ status: 'error', error: err.message });
    }
  };
  const ask = async () => {
    if (await onAsk({ ...pick, note })) {
      setPick(null); setNote(''); setFound({ status: 'idle' });
    }
  };
  return (
    <section className="panel" ref={formRef}>
      <h2>Ask for loads</h2>
      <p>Find the flight, pick it, then ask. Only flights on the airline schedule can be requested.</p>
      <div className="segmented" role="tablist">
        <button type="button" role="tab" aria-selected={mode === 'route'} onClick={() => setMode('route')}>By route</button>
        <button type="button" role="tab" aria-selected={mode === 'flight'} onClick={() => setMode('flight')}>By flight number</button>
      </div>
      <form onSubmit={search}>
        <div className="row">
          {mode === 'route' ? (
            <>
              <CodeField kind="airport" label="From" value={q.from} onChange={v => setQ(x => ({ ...x, from: v }))} placeholder="ATL" big={false} />
              <CodeField kind="airport" label="To" value={q.to} onChange={v => setQ(x => ({ ...x, to: v }))} placeholder="LAX" big={false} />
            </>
          ) : (
            <label className="field"><span>Flight</span>
              <input type="text" required value={q.flight} onChange={up('flight')} placeholder="DL1234" autoCapitalize="characters" autoCorrect="off" /></label>
          )}
          <label className={mode === 'route' ? 'field span-all' : 'field'}><span>Date</span>
            <DateBox must value={q.date} min={todayISO()} onChange={date => setQ({ ...q, date })} /></label>
        </div>
        <div className="actions">
          <button type="submit" className={pick ? 'secondary wide' : 'primary wide'} disabled={found.status === 'loading'}>
            {found.status === 'loading' ? 'Searching…' : 'Search flights'}
          </button>
        </div>
      </form>
      {found.status === 'error' && <p className="warn-text">{found.error}</p>}
      {found.status === 'done' && (
        <>
          {found.message && <p className="meta-line">{found.message}</p>}
          {found.flights.length > 0 && (
            <ul className="pick-list">
              {found.flights.map(f => (
                <li key={f.flight + f.dep + f.time}>
                  <button type="button" className="pick" aria-pressed={pick?.sig === f.sig} onClick={() => setPick(f)}>
                    <span className="pick-top"><AirlineLogo code={f.airline} size={22} /><b>{f.flight}</b></span>
                    <TimeLine depTime={f.time} dep={f.dep} arrTime={f.arrTime} arr={f.arr}
                      mid={f.depAbs && f.arrAbs ? fmtDur(Math.round((f.arrAbs - f.depAbs) / 60000)) : ''} />
                    <span className="meta-line">
                      {dayLabel(f.date)}{f.aircraft ? ` · ${f.aircraft}` : ''}{f.operatedBy ? ` · flown as ${f.operatedBy}` : ''}
                    </span>
                  </button>
                </li>
              ))}
            </ul>
          )}
        </>
      )}
      {pick && (
        <>
          <label className="field"><span>Note for {pick.flight} (optional)</span>
            <input type="text" maxLength={200} value={note} onChange={e => setNote(e.target.value)} placeholder="e.g. 2 of us, need it by noon" /></label>
          <div className="actions">
            <button type="button" className="primary" onClick={ask}>Ask for loads on {pick.flight}</button>
          </div>
        </>
      )}
    </section>
  );
}

function NameForm({ initial, onSave, button }) {
  const [name, setName] = useState(initial || '');
  const [busy, setBusy] = useState(false);
  return (
    <form className="row" onSubmit={async e => { e.preventDefault(); setBusy(true); await onSave(name.trim()); setBusy(false); }}>
      <label className="field"><span>Your name</span>
        <input type="text" required maxLength={30} value={name} onChange={e => setName(e.target.value)} placeholder="e.g. Sam" /></label>
      <div className="field"><span>&nbsp;</span>
        <button type="submit" className="primary" disabled={busy || !name.trim()}>{button}</button></div>
    </form>
  );
}

const NOTIFY_LABEL = { off: 'Off', answers: 'Answers to my requests', all: 'Answers and every new request' };

function RequestsTab({ settings, account, onRenamed, active, onOpenTravelNet, onAsk, onToast, onPush, refreshKey, prefill }) {
  const [state, setState] = useState({ status: 'idle' });
  const [renaming, setRenaming] = useState(false);
  const load = () => {
    reqApi(settings, 'GET', '')
      .then(d => { setState({ status: 'done', data: d }); loadsFeed.data = d.requests; loadsFeed.t = Date.now(); loadsFeed.subs.forEach(f => f(n => n + 1)); })
      .catch(e => setState(s => ({ ...s, status: s.data ? 'done' : 'error', error: e.message })));
  };
  useEffect(() => {
    if (!active) return;
    load();
    const t = setInterval(() => document.visibilityState === 'visible' && load(), 60000);
    const back = () => document.visibilityState === 'visible' && load();
    document.addEventListener('visibilitychange', back);
    return () => { clearInterval(t); document.removeEventListener('visibilitychange', back); };
  }, [active, refreshKey]);

  const rename = async name => {
    try {
      await renameAccount(name);
      onRenamed(name);
      setRenaming(false);
      load();
    } catch (e) { onToast(e.message); }
  };

  if (state.status === 'error') {
    return <div className="empty">{state.error} <button className="link" onClick={load}>Try again</button></div>;
  }
  if (!state.data) return <Loading text="Loading requests…" />;
  const d = state.data;
  const ask = async v => { const ok = await onAsk(v); if (ok) load(); return ok; };
  return (
    <>
      <AskForm settings={settings} onAsk={ask} prefill={prefill} />
      {renaming ? (
        <section className="panel"><NameForm initial={account.name} onSave={rename} button="Save" /></section>
      ) : (
        <p className="meta-line">
          Posting as {account.name}. <button type="button" className="link" onClick={() => setRenaming(true)}>Change name</button>
        </p>
      )}
      <div className="notify-row">
        <span className="lbl" id="notify-label">Notify me</span>
        <div className="segmented" role="radiogroup" aria-labelledby="notify-label">
          {[['off', 'Off'], ['answers', 'Answers to mine'], ['all', 'Every request']].map(([m, l]) => (
            <button type="button" key={m} role="radio" aria-selected={d.notify === m} aria-checked={d.notify === m} title={NOTIFY_LABEL[m]}
              onClick={async () => { await onPush(m); load(); }}>{l}</button>
          ))}
        </div>
        <p className="hint">{d.notify === 'all' ? 'Answers to your requests and every new request.' : d.notify === 'answers' ? 'Only answers to your own requests.' : 'No notifications about requests.'}</p>
      </div>
      {!d.persistent && <div className="notice">The shared cache is off, so requests disappear when the server sleeps.</div>}
      <h2 className="req-head">Open requests{d.requests.length ? ` (${d.requests.length})` : ''}</h2>
      {d.requests.length === 0 && <div className="empty">No open requests. Ask above, or on any flight's own screen.</div>}
      <div className="req-grid">
      {d.requests.map(r => (
        <RequestCard key={r.id} r={r} settings={settings} onOpenTravelNet={onOpenTravelNet} onChanged={load} onToast={onToast} />
      ))}
      </div>
      <p className="hint">Everyone signed in to Waypoint can see requests and answers. They're deleted the day after the flight.</p>
    </>
  );
}

/* ---------- ask for loads on every plan at once (Dec 2026) ----------
 * Trip ••• → Ask for loads on every plan: the trip's flights that are still to leave, ticked unless someone already
 * shared loads for them or asked. One question with one notification (POST /api/requests/batch), not one per flight. */
const ASK_MAX = 8;
const askable = plan => {
  const seen = new Set();
  return plan.options.flatMap((o, i) => o.segments.map(s => ({ s, letter: String.fromCharCode(65 + i) })))
    .filter(({ s }) => (s.depAbs || Date.parse(`${s.date}T23:59:00Z`)) > Date.now() && !seen.has(seatKey(s)) && seen.add(seatKey(s)));
};
function AskAllSheet({ plan, onClose }) {
  useEscape(onClose);
  const { askMany } = React.useContext(LoadsCtx);
  const feed = useLoadsFeed();
  const all = askable(plan);
  const ap = useAirports(all.flatMap(({ s }) => [s.dep, s.arr]));
  const city = c => (ap[c] && ap[c].city) || c;
  const [picked, setPicked] = useState({}); // what was tapped; the rest follow the feed
  const [note, setNote] = useState('');
  const [st, setSt] = useState({});
  const known = ({ s }) => {
    const r = loadsFor(feed, s);
    const a = r && latestAnswer(r);
    return a ? `Loads shared ${ago(a.at)}` : r ? (r.mine ? 'You already asked' : 'Someone already asked') : '';
  };
  const on = x => (seatKey(x.s) in picked ? picked[seatKey(x.s)] : !known(x));
  const chosen = all.filter(on);
  const send = async e => {
    e.preventDefault();
    setSt({ busy: true });
    try { await askMany(chosen.map(x => x.s), note); onClose(); } catch (err) { setSt({ error: err.message }); }
  };
  return ReactDOM.createPortal(
    <div className="ask-backdrop" onClick={onClose}>
      <form className="ask-box ask-all" role="dialog" aria-modal="true" aria-labelledby="ask-all-title" onClick={e => e.stopPropagation()} onSubmit={send}>
        <h2 id="ask-all-title" className="ask-title">Ask for loads</h2>
        <p className="ask-detail">Everyone on Waypoint sees this, and whoever looks them up can answer.</p>
        <ul className="sw-list">
          {all.map(x => {
            const told = known(x);
            return (
              <li key={seatKey(x.s)}>
                <label className="sw-row">
                  <span className="tp-idx" aria-label={`Plan ${x.letter}`}>{x.letter}</span>
                  <span className="sw-main">
                    <b>{x.s.flight}, {[dayLabel(x.s.date), x.s.time && tm(x.s.time)].filter(Boolean).join(', ')}</b>
                    <small>{city(x.s.dep)} to {city(x.s.arr)}{told && <><br />{told}</>}</small>
                  </span>
                  <input type="checkbox" data-haptic checked={on(x)} onChange={e => setPicked({ ...picked, [seatKey(x.s)]: e.target.checked })} />
                </label>
              </li>
            );
          })}
        </ul>
        <label className="field">
          <span>Anything to add? (optional)</span>
          <input value={note} maxLength={200} onChange={e => setNote(e.target.value)} placeholder="Two of us, any cabin" />
        </label>
        {st.error && <div className="error" role="alert">{st.error}</div>}
        {chosen.length > ASK_MAX && <p className="hint">Pick {ASK_MAX} at most.</p>}
        <div className="ask-actions">
          <button type="button" className="ask-cancel" onClick={onClose}>Not now</button>
          <button type="submit" className="ask-ok" data-haptic disabled={!chosen.length || chosen.length > ASK_MAX || st.busy}>
            {st.busy ? 'Asking…' : chosen.length > 1 ? `Ask for ${chosen.length} flights` : 'Ask'}
          </button>
        </div>
      </form>
    </div>,
    document.body,
  );
}

/* ---------- the seats you saw: one answer to "will I get on?" (Dec 2026) ----------
 * After Check loads, Waypoint asks "What did you see?": open seats, people ahead of you, how many you are. People type
 * the numbers from their own employee travel site; nothing is read from it. They stay theirs: on this phone
 * (localStorage wp.seen) and on their account (GET/POST /api/seen, lib/seen.js), never in shared trips, family links,
 * Requests or the estimate, and gone the day after the flight.
 * seatsFor() decides which numbers count for a flight everywhere: what you saw, unless loads someone shared are more
 * than an hour newer (the same rule as lib/seen.js pick and the app's SeatNumbers.pick). With neither, Waypoint's
 * guess, always drawn in stripes; numbers someone really saw are always solid.
 */
const SEEN_KEY = 'wp.seen';
const SEEN_FLIGHT = /^[A-Z0-9]{2}\d{1,4}[A-Z]?\|\d{4}-\d{2}-\d{2}\|[A-Z]{3}$/;
const seatKey = s => `${s.flight}|${s.date}|${s.dep}`;
// on: signed in (App), so numbers may be sent; unsent: keys saved here that the account doesn't have yet (no signal).
const seenStore = { map: {}, unsent: [], t: 0, p: null, on: false, subs: new Set() };
try {
  const s = JSON.parse(localStorage.getItem(SEEN_KEY) || 'null');
  if (s && s.map) { seenStore.map = s.map; seenStore.unsent = Array.isArray(s.unsent) ? s.unsent : []; }
} catch {}
const seenOver = (k, now = Date.now()) => !(Date.parse(`${k.split('|')[1]}T00:00:00Z`) + 2 * 864e5 + 8 * 3600e3 > now); // like lib/seen.js expiresFor
function seenChanged() {
  const map = {};
  for (const [k, v] of Object.entries(seenStore.map)) if (v && !seenOver(k)) map[k] = v;
  seenStore.map = map;
  seenStore.unsent = seenStore.unsent.filter(k => map[k]);
  lsSet(SEEN_KEY, JSON.stringify({ map, unsent: seenStore.unsent }));
  seenStore.subs.forEach(f => f(n => n + 1));
}
function useSeen() {
  const [, force] = useState(0);
  useEffect(() => { seenStore.subs.add(force); return () => seenStore.subs.delete(force); }, []);
  return seenStore.map;
}
// Sends what the account doesn't have yet, else reads it (another device may have newer numbers), once a minute at most.
function syncSeen(force) {
  if (!seenStore.on) return Promise.resolve();
  if (seenStore.p) return seenStore.p;
  if (!force && !seenStore.unsent.length && Date.now() - seenStore.t < 60e3) return Promise.resolve();
  const set = {};
  for (const k of seenStore.unsent) {
    const v = seenStore.map[k];
    if (v) set[k] = v.gone ? { gone: true, at: v.at } : { open: v.open, ahead: v.ahead, party: v.party, at: v.at };
  }
  const sending = Object.keys(set);
  seenStore.p = fetch('/api/seen', sending.length
    ? { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ set }) } : undefined)
    .then(async r => {
      // Refused for good (not a flight number the account can keep): stay on this phone, don't send again.
      if (r.status === 400) { seenStore.unsent = seenStore.unsent.filter(k => !(k in set)); seenChanged(); return; }
      if (!r.ok) return;
      const d = await r.json();
      if (!d || !d.seen) return;
      seenStore.t = Date.now();
      // Changed again while it was on its way: still unsent.
      seenStore.unsent = seenStore.unsent.filter(k => !(k in set) || (seenStore.map[k] && seenStore.map[k].at !== set[k].at));
      const next = { ...d.seen };
      for (const k of seenStore.unsent) next[k] = seenStore.map[k];
      seenStore.map = next;
      seenChanged();
    })
    .catch(() => {})
    .finally(() => { seenStore.p = null; if (sending.length && seenStore.unsent.some(k => !(k in set))) syncSeen(true); });
  return seenStore.p;
}
function keepSeen(seg, v) {
  const k = seatKey(seg);
  if (!SEEN_FLIGHT.test(k)) return;
  const old = seenStore.map[k];
  const at = Date.now();
  // The look before this one, so the row can show that you moved up. Changed again within 3 minutes = a typo fixed.
  const was = !old || old.gone || v.gone ? null : at - old.at > 3 * 60e3 ? { open: old.open, ahead: old.ahead, at: old.at } : old.was || null;
  seenStore.map = { ...seenStore.map, [k]: { ...v, at, ...(was ? { was } : {}) } };
  seenStore.unsent = [...new Set([...seenStore.unsent, k])];
  if (v.party) lsSet('wp.party', String(v.party));
  seenChanged();
  syncSeen(true);
}
// Signing out, or someone else signing in on this phone.
function forgetSeen() {
  seenStore.map = {}; seenStore.unsent = []; seenStore.t = 0;
  for (const k of [SEEN_KEY, 'wp.party', 'wp.seenAsk']) lsSet(k, null);
  seenStore.subs.forEach(f => f(n => n + 1));
}

// Loads someone shared for this flight, as one number of open seats and the standby list (like lib/requests.js latestLoads).
function sharedSeats(r) {
  const a = latestAnswer(r);
  if (!a) return null;
  const cab = [a.first, a.comfort, a.main].filter(v => v != null && v !== '' && Number.isFinite(Number(v))).map(Number);
  if (!cab.length) return null;
  return { open: cab.reduce((x, y) => x + y, 0), ahead: a.standby != null && a.standby !== '' ? Number(a.standby) : null, party: 0, at: a.at, mine: false, by: a.mine ? 'you' : a.byName };
}
function seatsFor(seg, map, feed) {
  if (!seg) return null;
  const v = map && map[seatKey(seg)];
  const mine = v && !v.gone ? v : null;
  const shared = sharedSeats(loadsFor(feed, seg));
  if (mine && !(shared && shared.at > mine.at + 3600e3)) return { ...mine, mine: true };
  return shared;
}
/* How old numbers may get before they count as old: loads move fastest just before departure. 0 = fresh, 1 = getting
   old (the row turns paler), 2 = old (pale, and Check loads turns blue again). */
function seatAge(at, depAbs, now = Date.now()) {
  const left = depAbs ? depAbs - now : 24 * 3600e3;
  const limit = left <= 3 * 3600e3 ? 30 * 60e3 : left <= 24 * 3600e3 ? 3 * 3600e3 : 12 * 3600e3;
  return now - at > limit ? 2 : now - at > limit / 2 ? 1 : 0;
}
const manySeats = n => `${n} seat${n === 1 ? '' : 's'}`;
// The answer in words. people ahead + you against the open seats; text for a line of its own, short for a row.
function seatChance({ open, ahead, party }) {
  if (ahead == null) { // someone shared open seats but not the standby list: no answer, only the number
    return open > 0 ? { tone: '', word: `${open} open`, text: 'standby list not given', short: `${open} open` }
      : { tone: 'bad', word: 'Unlikely', text: 'no open seats', short: 'No open seats' };
  }
  const spare = open - ahead - party;
  if (spare < 0) return { tone: 'bad', word: 'Unlikely', text: `${manySeats(-spare)} short`, short: `${-spare} short` };
  if (!party && open <= 0) return { tone: 'bad', word: 'Unlikely', text: 'no open seats', short: 'No open seats' };
  if (spare > 4) return { tone: 'ok', word: 'Good chance', text: `${spare} seats to spare`, short: `${spare} to spare` };
  if (spare) return { tone: 'mid', word: 'Tight', text: `${manySeats(spare)} to spare`, short: `${spare} to spare` };
  const last = !party ? 'no seats to spare' : party > 1 ? 'the last seats' : 'the last seat';
  return { tone: 'mid', word: 'Tight', text: last, short: !party ? '0 to spare' : last.slice(4, 5).toUpperCase() + last.slice(5) };
}
// The row, front to back: people ahead with a seat, you, seats to spare; past the red line, people without a seat.
// At most `max` are drawn: the bigger groups shrink first and say "+8"; you are always drawn.
function seatGroups({ open, ahead, party }, max) {
  const seats = Math.max(0, open), a = ahead || 0, u = party || 0;
  const g = { a: Math.min(a, seats), u: 0, f: 0, ax: 0, ux: 0 };
  g.u = Math.min(u, seats - g.a);
  g.f = seats - g.a - g.u;
  g.ax = a - g.a;
  g.ux = u - g.u;
  const more = { a: 0, f: 0, ax: 0 };
  const total = () => g.a + g.u + g.f + g.ax + g.ux + ['a', 'f', 'ax'].filter(k => more[k]).length;
  while (total() > max) {
    const k = ['a', 'f', 'ax'].sort((x, y) => g[y] - g[x])[0];
    if (g[k] <= 1) break;
    const cut = more[k] ? 1 : 2; // the first "+N" takes a place itself
    if (g[k] - cut < 1) break;
    g[k] -= cut; more[k] += cut;
  }
  return { g, more, n: total() };
}
const SEAT_SHAPE = <><rect x="5" y="1.2" width="12" height="13.6" rx="3.4" /><path className="arm" d="M1.5 9.5v7.3a5 5 0 0 0 5 5h9a5 5 0 0 0 5-5V9.5" /></>;
const seatShown = new Set(); // rows already filled in once since the page opened (flight + when it was seen)
function SeatRow({ seats, mini, on, playKey }) {
  const { open, ahead, party, was } = seats;
  const { g, more, n } = seatGroups(on ? { open: Math.max(open, (ahead || 0) + party), ahead, party } : seats, mini ? (window.innerWidth < 380 ? 9 : 12) : 14);
  // First time these numbers are on screen: the row fills seat by seat. When fewer people are ahead than last time, it
  // starts as it was and slides: the ones who left fold away and you move forward.
  const fresh = React.useRef(null);
  if (fresh.current === null) fresh.current = Boolean(playKey) && !mini && !seatShown.has(playKey);
  const left = fresh.current && !on && was && ahead != null ? Math.min(4, Math.max(0, was.ahead - ahead)) : 0;
  useEffect(() => {
    if (!fresh.current) return undefined;
    seatShown.add(playKey);
    if (left || !party) return undefined;
    const t = setTimeout(haptic, 250 + (g.a + (more.a ? 1 : 0)) * 45); // one light tick as it reaches you
    return () => clearTimeout(t);
  }, []);
  let i = 0;
  const out = [];
  const draw = (count, cls) => { for (let k = 0; k < count; k++) out.push(<svg key={i} viewBox="0 0 22 24" preserveAspectRatio="xMidYMax meet" className={cls} style={{ '--i': i++ }}>{SEAT_SHAPE}</svg>); };
  const plus = count => { if (count) out.push(<span key={i} className="sl-more" style={{ '--i': i++ }}>+{count}</span>); };
  draw(left, 'a go');
  plus(more.a); draw(g.a, 'a'); draw(g.u, on ? 'u on' : 'u'); draw(g.f, 'f'); plus(more.f);
  if (g.ax || g.ux) out.push(<b key="door" className="sl-door" />);
  plus(more.ax); draw(g.ax, 'a x'); draw(g.ux, 'u x');
  return (
    <span className={`sl-row${mini ? ' mini' : ''}${fresh.current ? (left ? ' moved' : ' fill') : ''}`} aria-hidden="true"
      style={{ '--g': mini ? '2px' : n > 13 ? '3.5px' : '5px' }}>{out}</span>
  );
}
const EST_TONE = { light: 'ok', moderate: 'mid', heavy: 'bad' };
// Waypoint's guess: one striped bar for Light, two for Moderate, three for Heavy (a fuller plane fills more).
function EstBars({ level, big }) {
  const n = level === 'light' ? 1 : level === 'heavy' ? 3 : 2;
  return <span className={`est-bars sc-${EST_TONE[level] || 'mid'}${big ? ' big' : ''}`} aria-hidden="true">{[0, 1, 2].map(k => <i key={k} className={k < n ? 'on' : ''} />)}</span>;
}
const estLevel = seg => { const v = String(segEstimate(seg) || '').toLowerCase(); return EST_TONE[v] ? v : 'moderate'; };
// What the numbers (or the guess) say, for VoiceOver: "Good chance, 6 seats to spare, 4 people ahead of you, seen 4 min ago".
function seatSpoken(seats, level, on) {
  if (on) return 'you got on';
  if (!seats) return level ? `standby estimate ${level}` : '';
  const c = seatChance(seats);
  const who = seats.ahead == null ? '' : seats.mine ? `${seats.ahead} ${seats.ahead === 1 ? 'person' : 'people'} ahead of you` : `${seats.ahead} on standby`;
  return [`${c.word}, ${c.text}`, `${Math.max(0, seats.open)} open seat${seats.open === 1 ? '' : 's'}`, who, `seen ${ago(seats.at)}`].filter(Boolean).join(', ');
}
// The seat line: the row, what each colour means, and the answer. Without numbers, the guess in stripes.
// plain: the answer itself is already said above it (the board's big line), so only the row and the details.
function SeatLine({ seg, seats, on, depAbs, board, live, plain }) {
  const level = estLevel(seg);
  const cls = `sl${board ? ' sl-board' : ''}${plain ? ' plain' : ''}`;
  if (on) {
    const s = seats && seats.mine ? seats : { open: 0, ahead: 0, party: Number(lsGet('wp.party')) || 1 };
    return (
      <span className={cls}>
        <SeatRow seats={s} on playKey={`${seatKey(seg)}|on`} />
        <span className="sl-ans"><b className="sc-ok">You got on</b></span>
      </span>
    );
  }
  if (!seats) {
    return (
      <span className={cls}>
        <EstBars level={level} big />
        <span className="sl-ans">{!plain && <b className={`sc-${EST_TONE[level]}`}>{LEVEL_LABEL[level]}</b>}<i>Waypoint's guess</i></span>
      </span>
    );
  }
  const age = live ? 0 : seatAge(seats.at, depAbs || seg.depAbs);
  const c = seatChance(seats);
  const short = seats.ahead == null ? 0 : Math.max(0, seats.ahead + seats.party - Math.max(0, seats.open));
  const spare = seats.ahead == null ? Math.max(0, seats.open) : Math.max(0, seats.open - seats.ahead - seats.party);
  return (
    <span className={`${cls} age-${age}`}>
      <SeatRow key={live ? 'live' : seats.at} seats={seats} playKey={live ? '' : `${seatKey(seg)}|${seats.at}`} />
      <span className="sl-key">
        {seats.ahead != null && <span className="a">{seats.ahead} {seats.mine ? 'ahead' : 'on standby'}</span>}
        {seats.party > 0 && <span className="u">{seats.party === 1 ? 'You' : `${seats.party} of you`}</span>}
        {seats.ahead != null && (short > 0 ? <span className="x">{short} without a seat</span> : <span className="f">{spare} spare</span>)}
        {!live && <small>{seats.mine ? ago(seats.at) : `shared ${ago(seats.at)}`}</small>}
      </span>
      {(!plain || seats.ahead == null || seats.open < 0) && <span className="sl-ans">{!plain && <b className={c.tone ? `sc-${c.tone}` : ''}>{c.word}</b>}<i>{seats.open < 0 ? `oversold by ${-seats.open}` : c.text}</i></span>}
    </span>
  );
}
// The same at the end of a row (Home's options): a small row of seats, "6 to spare", "4 min ago"; or the guess.
function SeatMini({ seg, seats, on, depAbs, note }) {
  if (on) {
    const s = seats && seats.mine ? seats : { open: 0, ahead: 0, party: Number(lsGet('wp.party')) || 1 };
    return <span className="sl-mini"><SeatRow seats={s} mini on />{note || <b className="sc-ok">You got on</b>}</span>;
  }
  if (!seats) {
    const level = estLevel(seg);
    return <span className="sl-mini"><EstBars level={level} /><b>{LEVEL_LABEL[level]}</b><small>Estimate</small></span>;
  }
  const c = seatChance(seats);
  return (
    <span className={`sl-mini age-${seatAge(seats.at, depAbs || seg.depAbs)}`}>
      <SeatRow seats={seats} mini /><b className={c.tone ? `sc-${c.tone}` : ''}>{c.short}</b><small>{ago(seats.at)}</small>
    </span>
  );
}
// The same as one small pill (route results, the Departures board): "6 to spare · 4 min ago".
function SeatPill({ seg, seats, time = true }) {
  const c = seatChance(seats);
  return (
    <span className={`sl-pill${c.tone ? ` sc-${c.tone}` : ''} age-${seatAge(seats.at, seg.depAbs)}`} title={`${c.word}, ${c.text}`}>
      {c.short}{time && <small>{ago(seats.at)}</small>}
    </span>
  );
}

// Are the numbers for a flight missing or old? Then Check loads is the blue button; once they're fresh it steps back to grey.
const needsLook = (seats, depAbs) => !seats || seatAge(seats.at, depAbs) === 2;
// Standby on a flight's own screen: the seat line (or Waypoint's guess with its reasons), who saw it and when, a way to
// type what you saw, then what other Waypoint travelers shared.
function StandbyPanel({ seg }) {
  const { enterSeen } = React.useContext(LoadsCtx);
  const marks = React.useContext(MarksContext);
  const seats = seatsFor(seg, useSeen(), useLoadsFeed());
  useLiveClock();
  const on = marks[segKey(seg)]?.outcome === 'on';
  const left = Boolean(seg.depAbs) && seg.depAbs <= Date.now();
  const odds = legOdds({ depDate: seg.date, depTime: seg.time, aircraft: seg.aircraft });
  const why = odds.reasons.slice(0, 4).map(r => r.text).join(', ');
  return (
    <>
      <h2>Standby</h2>
      {(on || !left) && <SeatLine seg={{ ...seg, est: seg.est || odds.level }} seats={seats} on={on} depAbs={seg.depAbs} />}
      {on ? null : left ? <p className="meta-line">This flight has left, so standby is over.</p> : (
        <>
          <p className="meta-line">
            {!seats ? <>{why ? `${why[0].toUpperCase()}${why.slice(1)}. ` : ''}A guess from the day, season, time and plane size, not real loads. Those are only on your employee travel site.</>
              : seats.mine ? `You saw this ${ago(seats.at)}.${needsLook(seats, seg.depAbs) ? ' It may have changed, so check again.' : ''} Only you can see it.`
                : `${seats.by === 'you' ? 'You' : seats.by} shared this ${ago(seats.at)}.${needsLook(seats, seg.depAbs) ? ' It may have changed.' : ''}`}
          </p>
          <button type="button" className="secondary seen-btn" data-haptic onClick={() => enterSeen(seg)}>
            {seats && seats.mine ? 'Change what you saw' : 'Enter what you saw'}
          </button>
        </>
      )}
    </>
  );
}

// "What did you see for DL1234?" Opens by itself once when you come back from Check loads, with your last numbers
// filled in, so you only change what moved. The row above the numbers follows as you change them.
function SeenStep({ label, hint, value, min, max, onChange }) {
  const hold = React.useRef({ t: null, ran: false });
  const now = React.useRef(value);
  now.current = value;
  const step = d => {
    const v = now.current == null ? (d > 0 ? 1 : 0) : now.current + d;
    const next = Math.min(max, Math.max(min, v));
    if (next === now.current) return false;
    now.current = next; onChange(next); haptic();
    return true;
  };
  const stop = () => { clearTimeout(hold.current.t); hold.current.t = null; };
  useEffect(() => stop, []);
  // Press and hold keeps counting, faster after a second.
  const down = d => {
    stop(); hold.current.ran = false;
    const began = Date.now();
    const again = () => { hold.current.ran = true; if (step(d)) hold.current.t = setTimeout(again, Date.now() - began > 1500 ? 45 : 110); };
    hold.current.t = setTimeout(again, 420);
  };
  const btn = (d, name, path) => (
    <button type="button" aria-label={`${label}: ${name}`} disabled={d < 0 ? value != null && value <= min : value != null && value >= max}
      onPointerDown={() => down(d)} onPointerUp={stop} onPointerLeave={stop} onPointerCancel={stop} onContextMenu={e => e.preventDefault()}
      onClick={() => { if (hold.current.ran) { hold.current.ran = false; return; } step(d); }}>
      <svg viewBox="0 0 18 18" aria-hidden="true"><path d={path} /></svg>
    </button>
  );
  return (
    <div className="seen-step">
      <span className="seen-name">{label}{hint && <small>{hint}</small>}</span>
      {btn(-1, 'one less', 'M3 9h12')}
      {/* Tap the number to type it (a full flight is quicker typed than counted). */}
      <input inputMode="numeric" value={value == null ? '' : String(value)} placeholder="–" aria-label={label} maxLength={3} enterKeyHint="done"
        onFocus={e => { const el = e.target; setTimeout(() => { try { el.select(); } catch {} }, 0); }}
        onKeyDown={e => { if (e.key === 'Enter') { e.preventDefault(); e.target.blur(); } }}
        onChange={e => {
          const t = e.target.value.replace(/[−–]/g, '-').replace(/(?!^)-|[^\d-]/g, '');
          if (t === '' || t === '-') { onChange(null); return; }
          onChange(Math.min(max, Math.max(min, parseInt(t, 10))));
        }} />
      {btn(1, 'one more', 'M3 9h12M9 3v12')}
    </div>
  );
}
function SeenSheet({ seg, onClose, toast }) {
  useEscape(onClose);
  const map = useSeen();
  const saved = map[seatKey(seg)];
  const start = saved && !saved.gone ? saved : null;
  const [v, setV] = useState(() => ({ open: start ? start.open : null, ahead: start ? start.ahead : null, party: (start && start.party) || Number(lsGet('wp.party')) || 1 }));
  const ready = v.open != null && v.ahead != null && v.party != null;
  const set = k => n => setV(x => ({ ...x, [k]: n }));
  const save = e => {
    e.preventDefault();
    if (!ready) return;
    track('seen:save');
    keepSeen(seg, { open: v.open, ahead: v.ahead, party: v.party });
    const c = seatChance(v);
    onClose();
    toast(`${c.word}: ${v.open < 0 ? `oversold by ${-v.open}` : c.text}. Only you can see your numbers.`);
  };
  return ReactDOM.createPortal(
    <div className="ask-backdrop seen-wrap" onClick={onClose}>
      <form className="ask-box seen-sheet" role="dialog" aria-modal="true" aria-labelledby="seen-title" onClick={e => e.stopPropagation()} onSubmit={save}>
        <div className="seen-board">
          <span className="seen-top"><span>{seg.flight}, {seg.dep} to {seg.arr}</span><span>{[dayLabel(seg.date), seg.time && tm(seg.time)].filter(Boolean).join(', ')}</span></span>
          {/* About as tall with the guess as with the numbers, so the form stays where it is while you type. */}
          <div className="seen-now">
            <SeatLine seg={seg} seats={ready ? { ...v, at: Date.now(), mine: true } : null} live board />
            {!ready && <p>Fill in the numbers for your real chance.</p>}
          </div>
        </div>
        <p id="seen-title" className="ask-title">What did you see for {seg.flight}?</p>
        <SeenStep label="Open seats" hint={v.open < 0 ? `Oversold by ${-v.open}` : null} value={v.open} min={-99} max={500} onChange={set('open')} />
        <SeenStep label="People ahead of you" value={v.ahead} min={0} max={300} onChange={set('ahead')} />
        <SeenStep label="How many you are" value={v.party} min={1} max={9} onChange={set('party')} />
        <p className="hint">Only you can see this, and it's deleted the day after the flight.
          {start && <> <button type="button" className="link" onClick={() => { keepSeen(seg, { gone: true }); onClose(); toast(`Cleared your numbers for ${seg.flight}.`); }}>Clear my numbers</button></>}</p>
        <div className="ask-actions">
          <button type="button" className="ask-cancel" onClick={onClose}>Not now</button>
          <button type="submit" className="ask-ok" data-haptic disabled={!ready}>Save</button>
        </div>
      </form>
    </div>,
    document.body,
  );
}

/* ---------- shared loads (from the Requests feed) ----------
 * Everyone signed in sees the same feed; it's fetched once a minute at most and
 * shared by every screen. Loads are what people typed from their travel site.
 */
const LoadsCtx = React.createContext({ ask: () => {}, askMany: () => {}, toast: () => {}, openRequests: () => {}, openFlight: () => {}, addToPlan: () => {}, checkLoads: () => {}, enterSeen: () => {} });
const loadsFeed = { t: 0, data: null, p: null, failed: false, subs: new Set() };
function refreshLoads(force) {
  if (!force && loadsFeed.p) return loadsFeed.p;
  if (!force && loadsFeed.data && Date.now() - loadsFeed.t < 60e3) return Promise.resolve(loadsFeed.data);
  loadsFeed.p = fetch('/api/requests').then(r => (r.ok ? r.json() : null)).catch(() => null).then(d => {
    if (d) { loadsFeed.data = d.requests; loadsFeed.t = Date.now(); }
    loadsFeed.failed = !d; // "Couldn't check" instead of "nobody has shared loads"
    loadsFeed.subs.forEach(f => f(n => n + 1));
    return loadsFeed.data;
  }).finally(() => { loadsFeed.p = null; });
  return loadsFeed.p;
}
// on: false on a family link (nobody is signed in there, and it shows no loads).
function useLoadsFeed(on = true) {
  const [, force] = useState(0);
  useEffect(() => {
    if (!on) return undefined;
    loadsFeed.subs.add(force);
    refreshLoads();
    return () => loadsFeed.subs.delete(force);
  }, [on]);
  return on ? loadsFeed.data : null;
}
const loadsFor = (feed, seg) => (feed || []).find(r => r.flight === seg.flight && r.date === seg.date && (!seg.dep || r.dep === seg.dep)) || null;

// Green / yellow / red from open seats against the standby list.
function loadChance(a) {
  const cab = [a.first, a.comfort, a.main].filter(v => v != null);
  if (!cab.length) return null;
  const seats = cab.reduce((x, y) => x + y, 0);
  const spare = seats - (a.standby || 0);
  const level = seats === 0 || spare < 0 ? 'bad' : spare >= 5 ? 'good' : 'tight';
  const label = { good: 'Good chance', tight: 'Tight', bad: 'Unlikely' }[level];
  const detail = a.standby != null
    ? (spare >= 0 ? `${spare} more open seat${spare === 1 ? '' : 's'} than people on standby` : `${-spare} more on standby than open seats`)
    : `${seats} open seat${seats === 1 ? '' : 's'}, standby list not given`;
  return { seats, spare, level, label, detail, rank: { good: 0, tight: 1, bad: 2 }[level] };
}
function ChanceBadge({ a, compact }) {
  const c = a && loadChance(a);
  if (!c) return null;
  return <span className={`chance c-${c.level}`} title={c.detail}><i aria-hidden="true" />{c.label}</span>;
}
function SeatChips({ a }) {
  const cells = [['First', a.first], ['Comfort+', a.comfort], ['Main', a.main], ['Standby', a.standby]].filter(([, v]) => v != null);
  if (!cells.length) return null;
  return (
    <div className="seat-chips">
      {cells.map(([k, v]) => <span key={k} className={k === 'Standby' ? 'seat sb' : 'seat'}><b>{v}</b>{k}</span>)}
    </div>
  );
}
const latestAnswer = r => (r && r.answers.length ? r.answers[r.answers.length - 1] : null);

function ShareLoadsForm({ seg, onDone }) {
  const { toast } = React.useContext(LoadsCtx);
  const send = async v => {
    track('loads:answer');
    try {
      await postJSON('/api/requests/loads', {
        flight: seg.flight, date: seg.date, dep: seg.dep, arr: seg.arr, time: seg.time, airline: seg.airline, sig: seg.sig, ...v,
      });
      await refreshLoads(true);
      toast(`Thanks! Your loads for ${seg.flight} are shared.`);
      onDone && onDone();
      return true;
    } catch (e) {
      toast(`Couldn't share: ${e.message}`);
      return false;
    }
  };
  return <AnswerForm onSend={send} />;
}

// "Shared loads" for one flight: the latest numbers, or a quick way to ask.
function FlightLoads({ seg, compact }) {
  const feed = useLoadsFeed();
  const { ask, openRequests, toast } = React.useContext(LoadsCtx);
  const [sharing, setSharing] = useState(false);
  const r = loadsFor(feed, seg);
  const a = latestAnswer(r);
  const future = !seg.depAbs || seg.depAbs > Date.now() - 3600e3;
  return (
    <div className={compact ? 'fl-loads compact' : 'fl-loads'}>
      <div className="fl-loads-head">
        <span className="lbl">Shared loads</span>
        {a && <ChanceBadge a={a} />}
      </div>
      {feed == null && (loadsFeed.failed
        ? <p className="meta-line">Couldn't check. <button type="button" className="link" onClick={() => { loadsFeed.failed = false; refreshLoads(true); }}>Try again</button></p>
        : <p className="meta-line">Checking for loads…</p>)}
      {feed != null && a && (
        <>
          <SeatChips a={a} />
          {a.note && <p className="request-note">{a.note}</p>}
          <p className="meta-line">
            From {a.mine ? 'you' : a.byName}, {ago(a.at)}{r.answers.length > 1 ? ` · ${r.answers.length - 1} earlier` : ''}
            {loadChance(a) ? `. ${loadChance(a).detail}.` : ''}
            {a.canRemove && <> <button type="button" className="link" onClick={() => deleteAnswer(r, a, toast)}>Delete</button></>}
          </p>
        </>
      )}
      {feed != null && !a && (
        <p className="meta-line">
          {r ? `${r.mine ? 'You' : r.byName} asked for loads ${ago(r.created)}; no answers yet.` : `Nobody has shared loads for ${seg.flight} yet.`}
        </p>
      )}
      <div className="actions fill">
        {feed != null && !r && future && (
          <button type="button" className="secondary" onClick={() => ask(seg)}>Ask others</button>
        )}
        {r && !a && <button type="button" className="secondary" onClick={() => openRequests()}>See request</button>}
        {future && (
          <button type="button" className="secondary" onClick={() => setSharing(!sharing)}>
            {sharing ? 'Cancel' : a ? 'Share newer loads' : 'Share yours'}
          </button>
        )}
      </div>
      {sharing && <ShareLoadsForm seg={seg} onDone={() => setSharing(false)} />}
    </div>
  );
}

// Routes → Shared loads: every flight with loads, best chances first.
function LoadsBoard({ settings, onPrefillRequest }) {
  const feed = useLoadsFeed();
  useEffect(() => { track('routes:loads'); }, []);
  const { openFlight, addToPlan, toast } = React.useContext(LoadsCtx);
  const [f, setF] = usePersisted('lb.filter', { from: settings.homeAirport || '', to: '', day: 'all', date: '', sort: 'best', waiting: false });
  const [sharing, setSharing] = useState('');
  useEffect(() => { refreshLoads(true); }, []);
  const up = patch => setF({ ...f, ...patch });
  const today = todayISO();
  const tomorrow = todayISO(1);
  const rows = (feed || [])
    .filter(r => (!f.from || r.dep === f.from) && (!f.to || r.arr === f.to))
    .filter(r => f.day === 'all' || r.date === (f.day === 'today' ? today : f.day === 'tomorrow' ? tomorrow : f.date))
    .filter(r => f.waiting || r.answers.length)
    .map(r => ({ r, a: latestAnswer(r), c: latestAnswer(r) && loadChance(latestAnswer(r)) }));
  const when = r => r.date + (r.time || '99:99');
  rows.sort((x, y) => {
    if (f.sort === 'soon') return when(x.r).localeCompare(when(y.r));
    if (f.sort === 'recent') return (y.a?.at || y.r.created) - (x.a?.at || x.r.created);
    const rx = x.c ? x.c.rank : 3, ry = y.c ? y.c.rank : 3;
    return rx - ry || (y.c?.spare ?? -99) - (x.c?.spare ?? -99) || when(x.r).localeCompare(when(y.r));
  });
  const upper = v => v.toUpperCase().replace(/[^A-Z]/g, '').slice(0, 3);
  return (
    <>
      <section className="panel">
        <h2>Shared loads</h2>
        <p>Loads people posted from their airline's employee travel site. Best chances first.</p>
        <div className="row">
          <CodeField kind="airport" label="From" value={f.from} onChange={v => up({ from: v })} placeholder="Any" allowEmpty />
          <CodeField kind="airport" label="To" value={f.to} onChange={v => up({ to: v })} placeholder="Any" allowEmpty />
        </div>
        <div className="chips" role="group" aria-label="Day">
          {[['all', 'Any day'], ['today', 'Today'], ['tomorrow', 'Tomorrow']].map(([v, l]) => (
            <button type="button" key={v} className="chip" aria-pressed={f.day === v} onClick={() => up({ day: v })}>{l}</button>
          ))}
          <label className={f.day === 'date' ? 'chip date-chip on' : 'chip date-chip'}>
            <span>{f.day === 'date' && f.date ? dayLabel(f.date) : 'Pick a date'}</span>
            <input type="date" min={today} value={f.date || ''} aria-label="Pick a date"
              onChange={e => up(e.target.value ? { day: 'date', date: e.target.value } : { day: 'all', date: '' })} />
          </label>
        </div>
        <div className="row">
          <label className="field"><span>Sort by</span>
            <select value={f.sort} onChange={e => up({ sort: e.target.value })}>
              <option value="best">Best chance</option>
              <option value="soon">Leaving soonest</option>
              <option value="recent">Newest loads</option>
            </select></label>
          {/* Same shape as Sort by (small label, then a 50px box), so the two line up. */}
          <div className="field">
            <span id="lb-waiting">Waiting for loads</span>
            <label className="check box-check"><input type="checkbox" checked={f.waiting} aria-describedby="lb-waiting"
              aria-label="Include flights waiting for loads" onChange={e => up({ waiting: e.target.checked })} />
              Show them</label>
          </div>
        </div>
      </section>
      {feed == null && (loadsFeed.failed
        ? <div className="empty">Couldn't check for shared loads. <button type="button" className="link" onClick={() => { loadsFeed.failed = false; refreshLoads(true); }}>Try again</button></div>
        : <Loading text="Checking for shared loads…" />)}
      {feed != null && rows.length === 0 && (
        <div className="empty">
          No shared loads{f.from || f.to ? ` for ${f.from || 'any airport'} to ${f.to || 'anywhere'}` : ''}{f.day === 'date' ? ` ${onDay(f.date)}` : f.day !== 'all' ? ` ${f.day}` : ''}.
          <div className="actions center">
            <button type="button" className="primary" onClick={() => onPrefillRequest({ from: f.from, to: f.to, date: f.day === 'tomorrow' ? tomorrow : f.day === 'date' ? f.date : today })}>
              Ask for loads{f.from && f.to ? ` ${f.from} to ${f.to}` : ''}
            </button>
          </div>
        </div>
      )}
      {rows.map(({ r, a, c }) => {
        const seg = { flight: r.flight, airline: r.airline, dep: r.dep, arr: r.arr, date: r.date, time: r.time };
        const stale = a && Date.now() - a.at > 6 * 3600e3;
        return (
          <article key={r.id} className={`panel load-card${c ? ` lc-${c.level}` : ''}`}>
            <div className="itin-top">
              <div className="itin-airlines"><AirlineLogo code={r.airline || r.flight.slice(0, 2)} size={28} /><b>{r.flight}</b></div>
              {a ? <ChanceBadge a={a} /> : <span className="tag">Waiting for loads</span>}
            </div>
            <div className="load-route"><b>{tm(r.time) || '—'}</b> {r.dep} <span aria-hidden="true">→</span> {r.arr}<span className="meta-line"> {dayLabel(r.date)}</span></div>
            {a ? (
              <>
                <SeatChips a={a} />
                <p className={stale ? 'meta-line warn-text' : 'meta-line'}>
                  {a.mine ? 'You' : a.byName}, {ago(a.at)}{stale ? ' (may be out of date)' : ''}{c ? `. ${c.detail}.` : ''}
                </p>
              </>
            ) : <p className="meta-line">Asked by {r.mine ? 'you' : r.byName}, {ago(r.created)}.</p>}
            <div className="actions">
              <button type="button" className="secondary" onClick={() => openFlight(r.flight, r.date, seg)}>Flight details</button>
              <button type="button" className="secondary" onClick={() => addToPlan({ segments: [seg] })}>Add to trips</button>
              <button type="button" className="link" onClick={() => setSharing(sharing === r.id ? '' : r.id)}>
                {sharing === r.id ? 'Cancel' : a ? 'Update' : 'Answer'}
              </button>
              {a && a.canRemove && <button type="button" className="link" onClick={() => deleteAnswer(r, a, toast)}>Delete</button>}
            </div>
            {sharing === r.id && <ShareLoadsForm seg={seg} onDone={() => setSharing('')} />}
          </article>
        );
      })}
    </>
  );
}

/* ---------- sign-in and accounts ----------
 * Only people with a verified airline email (or one the admin approved) can use
 * Waypoint. The session is an HttpOnly cookie, so pages just call the API.
 */
async function postJSON(path, body, method = 'POST') {
  const res = await fetch(path, { method, headers: { 'Content-Type': 'application/json' }, body: body ? JSON.stringify(body) : undefined });
  const d = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(d.error || `The server answered ${res.status}`);
  return d;
}
const renameAccount = name => postJSON('/api/auth/name', { name });

// Any API call that finds the session gone sends the app back to sign-in.
if (!window.__wpFetch) {
  window.__wpFetch = window.fetch.bind(window);
  window.fetch = async (input, init) => {
    const res = await window.__wpFetch(input, init);
    const url = typeof input === 'string' ? input : input?.url || '';
    if (res.status === 401 && /^\/api\/(?!auth\/)/.test(url.replace(location.origin, ''))) {
      res.clone().json().then(d => d.signin && window.dispatchEvent(new Event('wp-signed-out'))).catch(() => {});
    }
    return res;
  };
}

// The Waypoint mark, drawn with exactly the shapes of the app icon (public/icon.svg): the "chart star", the
// waypoint symbol from flight charts, with a round cut-out in the middle (even-odd, so the background shows
// through). WaypointMark is the mark alone (for dark or blue backgrounds); AppIcon is the whole icon with its
// near-black rounded square, as it looks on a phone's Home Screen and in notifications.
const MARK_PATH = 'M256 92 Q272 240 420 256 Q272 272 256 420 Q240 272 92 256 Q240 240 256 92Z M236 256 a20 20 0 1 0 40 0 a20 20 0 1 0 -40 0Z';
const MARK_SHAPES = <path d={MARK_PATH} fill="#F2F3F5" fillRule="evenodd" />;
function WaypointMark({ size = 56 }) {
  return <svg viewBox="68 68 376 376" width={size} height={size} aria-hidden="true">{MARK_SHAPES}</svg>;
}
function AppIcon({ size = 30 }) {
  return (
    <svg className="app-icon" viewBox="0 0 512 512" width={size} height={size} aria-hidden="true" style={{ borderRadius: '23%' }}>
      <rect width="512" height="512" fill="#111318" />
      {MARK_SHAPES}
    </svg>
  );
}

// A route drawn like a chart airway: two fixes, a dashed great-circle arc, a plane on it.
/* ---------- sign-in: a split-flap departures board ----------
 * The welcome picture is an airport board for standby travel: letters clatter into new cities,
 * and each row goes STANDBY (amber) → BOARDING (blue) → CLEARED with a seat (green), then a new
 * flight flips in. A live clock sits in the corner. Plain DOM + CSS (Flap tiles); a still board
 * when the phone asks for reduced motion; pauses while the page is hidden.
 */
const BOARD_CITIES = ['LONDON', 'PARIS', 'TOKYO', 'ROME', 'ATHENS', 'LISBON', 'SEOUL', 'HONOLULU', 'CANCUN', 'SYDNEY',
  'AMSTERDAM', 'BARCELONA', 'DUBLIN', 'REYKJAVIK', 'NAPLES', 'NICE', 'CAPE TOWN', 'LIMA', 'SAN JUAN', 'MADRID',
  'MUNICH', 'ZURICH', 'OSLO', 'SANTIAGO', 'ARUBA', 'NASSAU', 'BOGOTA', 'COPENHAGN', 'ISTANBUL', 'VENICE'];
const BOARD_TIMES = ['07:15', '09:40', '12:05', '15:30', '18:50'];
const FLAP_CHARS = ' ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
const boardStill = () => Boolean(window.matchMedia?.('(prefers-reduced-motion: reduce)').matches);

// One tile. When its letter changes it riffles through a few others first, like a real board.
function Flap({ ch, delay = 0 }) {
  const [shown, setShown] = useState(ch);
  const [n, setN] = useState(0);
  useEffect(() => {
    if (shown === ch) return undefined;
    if (boardStill()) { setShown(ch); return undefined; }
    let steps = 3 + Math.floor(Math.random() * 4), t;
    const tick = () => {
      steps--;
      setShown(steps <= 0 ? ch : FLAP_CHARS[1 + Math.floor(Math.random() * (FLAP_CHARS.length - 1))]);
      setN(x => x + 1);
      if (steps > 0) t = setTimeout(tick, 70);
    };
    t = setTimeout(tick, delay);
    return () => clearTimeout(t);
  }, [ch]);
  return <span className="flap"><span key={n} className="flap-ch">{shown === ' ' ? ' ' : shown}</span></span>;
}
const FlapText = ({ text, len, stagger = 35 }) => (
  <span className="flap-word">{text.padEnd(len).slice(0, len).split('').map((c, i) => <Flap key={i} ch={c} delay={i * stagger} />)}</span>
);

function DepartureBoard() {
  const pick = used => { let c; do c = BOARD_CITIES[Math.floor(Math.random() * BOARD_CITIES.length)]; while (used.includes(c)); return c; };
  const flight = () => `DL${String(100 + Math.floor(Math.random() * 2800))}`;
  const seat = () => `${8 + Math.floor(Math.random() * 30)}${'ABCDEF'[Math.floor(Math.random() * 6)]}`;
  const [rows, setRows] = useState(() => {
    const used = [];
    return BOARD_TIMES.map((time, i) => { const city = pick(used); used.push(city); return { time, city, flight: flight(), status: ['CLEARED', 'BOARDING', 'STANDBY', 'STANDBY', 'STANDBY'][i], seat: seat() }; });
  });
  const [now, setNow] = useState(new Date());
  useEffect(() => {
    const clock = setInterval(() => setNow(new Date()), 1000);
    if (boardStill()) return () => clearInterval(clock);
    // Every 1.6 s move one row along: STANDBY → BOARDING → CLEARED → a new flight.
    let i = 0;
    const step = setInterval(() => {
      if (document.hidden) return;
      setRows(rs => {
        const r = i++ % rs.length;
        return rs.map((row, k) => {
          if (k !== r) return row;
          if (row.status === 'STANDBY') return { ...row, status: 'BOARDING' };
          if (row.status === 'BOARDING') return { ...row, status: 'CLEARED', seat: seat() };
          return { ...row, city: pick(rs.map(x => x.city)), flight: flight(), status: 'STANDBY' };
        });
      });
    }, 1600);
    return () => { clearInterval(clock); clearInterval(step); };
  }, []);
  const hh = String(now.getHours()).padStart(2, '0'), mm = String(now.getMinutes()).padStart(2, '0');
  return (
    <div className="board" aria-hidden="true">
      <div className="board-head">
        <span className="board-title"><InlineIcon name="flights" />Departures</span>
        <span className="board-clock">{hh}<i className={now.getSeconds() % 2 ? 'off' : ''}>:</i>{mm}</span>
      </div>
      <div className="board-cols"><span>Time</span><span>Destination</span><span>Status</span></div>
      {rows.map((r, i) => (
        <div className={`board-row r${i}`} key={r.time}>
          <span className="board-time"><FlapText text={r.time.slice(0, 2)} len={2} stagger={20} /><i>:</i><FlapText text={r.time.slice(3)} len={2} stagger={20} /></span>
          <span className="board-dest">
            <FlapText text={r.city} len={9} />
            <small>{r.flight}</small>
          </span>
          <span className={`board-status s-${r.status.toLowerCase()}`}>
            <b>{r.status === 'CLEARED' ? 'Cleared' : r.status === 'BOARDING' ? 'Boarding' : 'Standby'}</b>
            {r.status === 'CLEARED' && <small>Seat {r.seat}</small>}
          </span>
        </div>
      ))}
    </div>
  );
}

/* ---------- haptic taps (Android only) ----------
 * The web vibration API. iPhone Safari has none, and the old hidden-switch trick was blocked in
 * iOS 26.5, so iPhones get no haptics and don't see the setting. Settings → Appearance → Haptic
 * taps turns it off (window.__wpHaptics).
 */
// Only where the browser can vibrate (Android). iPhones block haptics for websites (iOS 26.5+),
// so the Settings switch is hidden there too.
const canVibrate = typeof navigator !== 'undefined' && typeof navigator.vibrate === 'function';
function haptic() {
  if (window.__wpHaptics === false || !canVibrate) return false;
  try { return navigator.vibrate(10); } catch { return false; }
}
// One light tick for the taps that matter: tabs, switches, chips, header buttons, add/delete and
// anything marked data-haptic. Listens once for the whole app.
const HAPTIC_TARGETS = '.tabbar button, .segmented button, .chip, .icon-btn, .plus-btn, .add-plan, .theme-pick button, .check input, [data-haptic]';
document.addEventListener('click', e => {
  if (e.target.closest?.(HAPTIC_TARGETS)) haptic();
}, true);

/* ---------- Face ID / Touch ID sign-in (passkeys) ---------- */
const pkSupported = () => typeof window.PublicKeyCredential === 'function' && Boolean(navigator.credentials?.create);
const bioName = () => (/iPhone|iPod/.test(navigator.userAgent) ? 'Face ID'
  : /iPad|Macintosh/.test(navigator.userAgent) ? 'Touch ID or Face ID' : 'a passkey');
const fromB64u = s => Uint8Array.from(atob(String(s).replace(/-/g, '+').replace(/_/g, '/') + '==='.slice((String(s).length + 3) % 4)), c => c.charCodeAt(0)).buffer;
const toB64u = buf => btoa(String.fromCharCode(...new Uint8Array(buf))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
const deviceLabel = () => {
  const u = navigator.userAgent;
  return /iPhone/.test(u) ? 'iPhone' : /iPad/.test(u) ? 'iPad' : /Macintosh/.test(u) ? 'Mac' : /Android/.test(u) ? 'Android phone' : /Windows/.test(u) ? 'Windows PC' : 'This device';
};
const pkCancelled = e => e?.name === 'NotAllowedError' || e?.name === 'AbortError';
// This device has a Face ID sign-in for Waypoint: show that button first on the sign-in screen.
const PK_HAS = 'wp.hasPasskey';
const markPasskey = () => { try { localStorage.setItem(PK_HAS, '1'); } catch {} };
const hasPasskeyHere = () => { try { return Boolean(localStorage.getItem(PK_HAS)); } catch { return false; } };
async function createPasskey() {
  const o = await postJSON('/api/auth/passkey/register/options', {});
  const cred = await navigator.credentials.create({ publicKey: {
    ...o, challenge: fromB64u(o.challenge), user: { ...o.user, id: fromB64u(o.user.id) },
    excludeCredentials: (o.excludeCredentials || []).map(c => ({ ...c, id: fromB64u(c.id) })),
  } });
  const r = cred.response;
  markPasskey();
  return postJSON('/api/auth/passkey/register', { name: deviceLabel(), response: {
    id: cred.id, rawId: toB64u(cred.rawId), type: cred.type, authenticatorAttachment: cred.authenticatorAttachment || undefined,
    clientExtensionResults: cred.getClientExtensionResults?.() || {},
    response: { clientDataJSON: toB64u(r.clientDataJSON), attestationObject: toB64u(r.attestationObject), transports: r.getTransports?.() || [] },
  } });
}
async function signInWithPasskey() {
  const o = await postJSON('/api/auth/passkey/login/options', {});
  const cred = await navigator.credentials.get({ publicKey: {
    ...o, challenge: fromB64u(o.challenge), allowCredentials: (o.allowCredentials || []).map(c => ({ ...c, id: fromB64u(c.id) })),
  } });
  const r = cred.response;
  return postJSON('/api/auth/passkey/login', { cid: o.cid, response: {
    id: cred.id, rawId: toB64u(cred.rawId), type: cred.type, authenticatorAttachment: cred.authenticatorAttachment || undefined,
    clientExtensionResults: cred.getClientExtensionResults?.() || {},
    response: { clientDataJSON: toB64u(r.clientDataJSON), authenticatorData: toB64u(r.authenticatorData),
      signature: toB64u(r.signature), userHandle: r.userHandle ? toB64u(r.userHandle) : undefined },
  } });
}

// A simple Face ID-style mark (corners and a smile) in the button's color.
const FaceIdGlyph = () => (
  <svg className="inline-icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" aria-hidden="true">
    <path d="M3 8V5.5A2.5 2.5 0 0 1 5.5 3H8M16 3h2.5A2.5 2.5 0 0 1 21 5.5V8M21 16v2.5a2.5 2.5 0 0 1-2.5 2.5H16M8 21H5.5A2.5 2.5 0 0 1 3 18.5V16M9 9v1.5M15 9v1.5M12 9v4h-1M9 16c1.7 1.4 4.3 1.4 6 0" />
  </svg>
);

// An invite code from whatever was pasted: the code itself, the invite link (…/?invite=ABCD-EFGH) or the whole invite
// message, shown as ABCD-EFGH (the app's SignInView.cleanInvite, same steps).
function inviteFrom(raw) {
  let s = String(raw || '');
  const m = s.match(/invite=([^\s&#]*)/i);
  if (m) { s = m[1]; try { s = decodeURIComponent(s); } catch {} }
  else if (s.length > 9) {
    const words = s.split(/[\s,;:()"'.!?<>]+/).filter(Boolean);
    const code = words.find(w => /^[a-z0-9]{4}-[a-z0-9]{4}$/i.test(w)) || words.find(w => /^[ABCDEFGHJKMNPQRSTUVWXYZ2-9]{8}$/.test(w));
    if (code) s = code;
  }
  const c = s.toUpperCase().replace(/[^A-Z0-9]/g, '').slice(0, 8);
  return c.length > 4 ? `${c.slice(0, 4)}-${c.slice(4)}` : c;
}
function SignIn({ setup, onSignedIn, onAbout, onHelp }) {
  const [step, setStep] = useState('email');
  const [email, setEmail] = useState(() => { try { return localStorage.getItem('waypoint.email') || ''; } catch { return ''; } });
  const [code, setCode] = useState('');
  const [name, setName] = useState('');
  const [needsName, setNeedsName] = useState(false);
  const [password, setPassword] = useState('');
  const [ticket, setTicket] = useState('');
  const [work, setWork] = useState('');
  // Invite code for new accounts; an invite link (?invite=ABCD-EFGH) fills it in. A paste goes through inviteFrom, so the
  // whole invite message or the link works too (the box's 12 letters cut a pasted message to "YOU'RE INVIT").
  const [invite, setInvite] = useState(() => { try { return new URLSearchParams(location.search).get('invite') || ''; } catch { return ''; } });
  const [signedIn, setSignedIn] = useState(null); // after an email sign-in: offer Face ID before going in
  const finish = d => {
    let skip = false;
    try { skip = Boolean(localStorage.getItem('wp.pkOffer')); } catch {}
    if (pkSupported() && !skip) { setSignedIn(d); setStep('offer'); } else onSignedIn(d);
  };
  const faceIn = async () => {
    setBusy(true); setMsg('');
    try { const d = await signInWithPasskey(); markPasskey(); onSignedIn(d); } catch (e) { if (!pkCancelled(e)) setMsg(e.message); }
    setBusy(false);
  };
  const turnOn = async () => {
    setBusy(true); setMsg('');
    try { await createPasskey(); onSignedIn(signedIn); } catch (e) { setMsg(pkCancelled(e) ? '' : e.message); setBusy(false); }
  };
  const notNow = () => { try { localStorage.setItem('wp.pkOffer', String(Date.now())); } catch {} onSignedIn(signedIn); };
  const [msg, setMsg] = useState('');
  const [busy, setBusy] = useState(false);
  // Admin sign-in has no visible link: tap the logo 7 times within 4 seconds.
  const taps = React.useRef([]);
  const secretTap = () => {
    const now = Date.now();
    taps.current = [...taps.current.filter(t => now - t < 4000), now];
    if (taps.current.length >= 7) { taps.current = []; setMsg(''); setStep('admin'); }
  };
  const run = fn => async e => {
    e.preventDefault();
    setBusy(true); setMsg('');
    try { await fn(); } catch (err) { setMsg(err.message); }
    setBusy(false);
  };
  const sendCode = run(async () => {
    const d = await postJSON('/api/auth/start', { email, invite: step === 'invite' || invite ? invite : undefined });
    if (d.needsInvite) { setStep('invite'); return; }
    try { localStorage.setItem('waypoint.email', email.trim().toLowerCase()); } catch {}
    setNeedsName(d.needsName);
    setCode('');
    setStep('code');
  });
  const checkCode = run(async () => {
    const d = await postJSON('/api/auth/verify', { email, code, name, invite });
    if (d.needsPersonal) { setTicket(d.ticket); setCode(''); setWork(email); setEmail(''); setStep('move'); return; }
    finish(d);
  });
  const sendMove = run(async () => { await postJSON('/api/auth/move/start', { ticket, email }); setCode(''); setStep('movecode'); });
  const checkMove = run(async () => {
    const d = await postJSON('/api/auth/move/verify', { ticket, code });
    try { localStorage.setItem('waypoint.email', d.user.email); } catch {}
    finish(d);
  });
  const adminIn = run(async () => onSignedIn(await postJSON('/api/auth/admin', { password })));
  const titles = {
    email: ['Welcome', 'Use your personal email (like Gmail or iCloud). We’ll send a 6-digit code.'],
    code: ['Check your email', null],
    invite: ['Enter your invite code', 'Waypoint is invite-only. Enter the code the admin gave you (like ABCD-EFGH). You only need it once.'],
    move: ['Switch to your personal email', 'Work emails are only used to confirm you work for an airline, not to sign in. Enter your personal email (like Gmail or iCloud) and you’ll sign in with that from now on. Everything in your account stays the same.'],
    movecode: ['Check your personal email', null],
    offer: [`Sign in with ${bioName()} next time?`, `Skip the email code: Waypoint can use ${bioName()} on this ${deviceLabel()} instead. Your face or fingerprint never leaves your phone, and email codes still work.`],
    admin: ['Admin', 'Enter the admin password.'],
  };
  const [title, sub] = titles[step];
  return (
    <div className="auth">
      <div className="auth-hero">
        <div className="auth-brand">
          <button type="button" className="auth-mark" onClick={secretTap} aria-label="Waypoint">
            <WaypointMark size={34} />
          </button>
          <h1 className="auth-word">WAYPOINT</h1>
        </div>
        <DepartureBoard />
        <p className="auth-headline">Your seat is out there</p>
        <p className="auth-tag">Plan trips, track flights, share loads with crew.</p>
      </div>
      <div className="auth-sheet">
        <h2>{title}</h2>
        {sub && <p className="auth-sub">{sub}</p>}
        {step === 'email' && pkSupported() && hasPasskeyHere() && (
          <button type="button" className="auth-btn auth-face" disabled={busy} onClick={faceIn}>
            <FaceIdGlyph /> Sign in with {bioName()}
          </button>
        )}
        {step === 'email' && pkSupported() && hasPasskeyHere() && <p className="auth-or"><span>or use email</span></p>}
        {step === 'email' && (
          <form onSubmit={sendCode}>
            {!setup?.mail && <div className="notice">Email sign-in isn't set up on the server yet.</div>}
            <input className="auth-input" type="email" required autoComplete="email" autoCapitalize="off" autoCorrect="off"
              spellCheck="false" value={email} onChange={e => setEmail(e.target.value)} placeholder="you@gmail.com" aria-label="Personal email" />
            <button type="submit" className="auth-btn" disabled={busy || !email.trim()}>{busy ? 'Sending…' : 'Continue'}</button>
            {pkSupported() && !hasPasskeyHere() && (
              <button type="button" className="auth-btn auth-btn-alt" disabled={busy} onClick={faceIn}><FaceIdGlyph /> Sign in with {bioName()}</button>
            )}
          </form>
        )}
        {step === 'offer' && (
          <form onSubmit={e => { e.preventDefault(); turnOn(); }}>
            <button type="submit" className="auth-btn" disabled={busy}>{busy ? 'Setting up…' : `Turn on ${bioName()}`}</button>
            <button type="button" className="auth-link" disabled={busy} onClick={notNow}>Not now</button>
          </form>
        )}
        {step === 'code' && (
          <form onSubmit={checkCode}>
            <p className="auth-sub">We sent a code to <b>{email}</b>. It works for 15 minutes. Check junk if you don't see it.</p>
            <input className="auth-input auth-code" type="text" inputMode="numeric" autoComplete="one-time-code" required maxLength={6}
              value={code} onChange={e => setCode(e.target.value.replace(/\D/g, ''))} placeholder="••••••" aria-label="6-digit code" autoFocus />
            {needsName && (
              <input className="auth-input" type="text" required maxLength={30} value={name} onChange={e => setName(e.target.value)}
                placeholder="Your name (shown on requests)" aria-label="Your name" />
            )}
            <button type="submit" className="auth-btn" disabled={busy || code.length !== 6 || (needsName && !name.trim())}>
              {busy ? 'Checking…' : 'Sign in'}
            </button>
            <button type="button" className="auth-link" onClick={() => { setStep('email'); setMsg(''); }}>Use a different email</button>
          </form>
        )}
        {step === 'invite' && (
          <form onSubmit={sendCode}>
            <input className="auth-input auth-invite" type="text" required autoComplete="off" autoCapitalize="characters" autoCorrect="off"
              spellCheck="false" maxLength={12} value={invite} onChange={e => setInvite(e.target.value.toUpperCase())}
              onPaste={e => { const t = e.clipboardData?.getData('text'); if (t) { e.preventDefault(); setInvite(inviteFrom(t)); } }} placeholder="ABCD-EFGH" aria-label="Invite code" autoFocus />
            <button type="submit" className="auth-btn" disabled={busy || invite.replace(/[^A-Z0-9]/gi, '').length < 8}>{busy ? 'Sending…' : 'Continue'}</button>
            <button type="button" className="auth-link" onClick={() => { setStep('email'); setMsg(''); }}>Use a different email</button>
            <p className="auth-foot">Already have an account? Use the email you signed up with and you won't need a code.</p>
          </form>
        )}
        {step === 'move' && (
          <form onSubmit={sendMove}>
            <input className="auth-input" type="email" required autoComplete="email" autoCapitalize="off" autoCorrect="off"
              spellCheck="false" value={email} onChange={e => setEmail(e.target.value)} placeholder="you@gmail.com" aria-label="Personal email" autoFocus />
            <button type="submit" className="auth-btn" disabled={busy || !email.trim()}>{busy ? 'Sending…' : 'Send code'}</button>
            <p className="auth-foot">Your work email ({work}) stays on file as confirmed, so you won't need it again.</p>
          </form>
        )}
        {step === 'movecode' && (
          <form onSubmit={checkMove}>
            <p className="auth-sub">We sent a code to <b>{email}</b>. It works for 15 minutes. Check junk if you don't see it.</p>
            <input className="auth-input auth-code" type="text" inputMode="numeric" autoComplete="one-time-code" required maxLength={6}
              value={code} onChange={e => setCode(e.target.value.replace(/\D/g, ''))} placeholder="••••••" aria-label="6-digit code" autoFocus />
            <button type="submit" className="auth-btn" disabled={busy || code.length !== 6}>{busy ? 'Checking…' : 'Finish'}</button>
            <button type="button" className="auth-link" onClick={() => { setStep('move'); setMsg(''); }}>Use a different email</button>
          </form>
        )}
        {step === 'admin' && (
          <form onSubmit={adminIn}>
            <input className="auth-input" type="password" required autoComplete="current-password" value={password}
              onChange={e => setPassword(e.target.value)} placeholder="Password" aria-label="Admin password" autoFocus />
            <button type="submit" className="auth-btn" disabled={busy || !password}>{busy ? 'Checking…' : 'Sign in'}</button>
            <button type="button" className="auth-link" onClick={() => { setStep('email'); setMsg(''); setPassword(''); }}>Back</button>
          </form>
        )}
        {msg && <p className="auth-error" role="alert">{msg}</p>}
        {step === 'email' && <p className="auth-foot">For airline employees and their families. New here? You'll need an invite code from the admin.</p>}
        {step === 'email' && onAbout && <p className="auth-foot"><button type="button" className="link" onClick={onAbout}>What is Waypoint?</button></p>}
        {onHelp ? <p className="auth-foot"><button type="button" className="link" onClick={onHelp}>Need help signing in?</button></p>
          : <SignInHelp />}
      </div>
    </div>
  );
}

/* ---------- profile icon (top right) ---------- */
const AVATAR_COLORS = ['#2F7DF6', '#7C5CFA', '#E5487A', '#F0663A', '#E8A317', '#2FAE6B', '#14A3B8', '#5B6B8C'];
// Same person, same color: picked from their account id until they choose one.
function defaultAvatarColor(account) {
  const id = String(account?.id || account?.email || account?.name || 'x');
  let h = 0;
  for (const ch of id) h = (h * 31 + ch.charCodeAt(0)) >>> 0;
  return AVATAR_COLORS[h % AVATAR_COLORS.length];
}
const avatarColor = (settings, account) => settings.avatarColor || defaultAvatarColor(account);
const initialOf = account => (String(account?.name || account?.email || '?').trim()[0] || '?').toUpperCase();

function Avatar({ account, settings, size = 38 }) {
  return (
    <span className="avatar" aria-hidden="true"
      style={{ width: size, height: size, fontSize: Math.round(size * 0.46), background: avatarColor(settings, account) }}>
      {initialOf(account)}
    </span>
  );
}

function AvatarColors({ account, settings, update }) {
  const current = avatarColor(settings, account);
  return (
    <div className="avatar-colors" role="group" aria-label="Profile icon color">
      {AVATAR_COLORS.map(c => (
        <button type="button" key={c} className="swatch" style={{ background: c }} aria-label={`Color ${c}`}
          aria-pressed={current === c} onClick={() => update({ avatarColor: c })} />
      ))}
    </div>
  );
}

// Tap the profile icon: quick options, plus a way into the full Settings screen.
function ProfileMenu({ account, admin, settings, update, onSettings, onFeedback, onHelp, onSignOut, onClose }) {
  useEscape(onClose);
  return (
    <div className="profile-layer" onClick={onClose}>
      <div className="profile-menu pm-left" role="dialog" aria-label="Your profile" onClick={e => e.stopPropagation()}>
        <div className="pm-head">
          <Avatar account={account} settings={settings} size={52} />
          <div className="pm-who">
            <b>{account.name}</b>
            <span>{admin ? 'Admin' : account.email}</span>
          </div>
          <button type="button" className="pm-close" aria-label="Close" onClick={onClose}>✕</button>
        </div>

        <div className="pm-section">
          <span className="lbl">Icon color</span>
          <AvatarColors account={account} settings={settings} update={update} />
        </div>

        <div className="pm-section">
          <span className="lbl">Appearance</span>
          <div className="theme-pick" role="group" aria-label="Appearance">
            {[['system', 'System'], ['light', 'Light'], ['dark', 'Dark']].map(([v, label]) => (
              <button type="button" key={v} className="chip" aria-pressed={(settings.theme || 'system') === v}
                onClick={() => update({ theme: v })}>{label}</button>
            ))}
          </div>
        </div>

        <div className="pm-section">
          <span className="lbl">Theme</span>
          <div className="theme-pick looks" role="group" aria-label="Theme">
            {LOOKS.map(([v, label]) => (
              <button type="button" key={v} className="chip" aria-pressed={lookOf(settings.look) === v}
                onClick={() => { update({ look: v }); track(`theme:${v}`); }}>{label}</button>
            ))}
          </div>
        </div>

        <div className="pm-section">
          <span className="lbl">Your defaults</span>
          <div className="row">
            <CodeField kind="airport" label="Home airport" value={settings.homeAirport} onChange={v => update({ homeAirport: v })} placeholder="ATL" />
            <AirlinePicker label="Usual airline" value={settings.homeAirline} emptyLabel="None" onChange={v => update({ homeAirline: v })} />
          </div>
        </div>

        <div className="pm-links">
          {/* The same rows as Settings (RowIcon tiles): only Sign out is coloured, except in Colorful. */}
          <button type="button" onClick={onSettings}>
            <RowIcon name="sliders" />
            All settings<span className="seg-chev" aria-hidden="true">›</span>
          </button>
          {onHelp && (
            <button type="button" onClick={onHelp}>
              <RowIcon name="help" />
              Help & support<span className="seg-chev" aria-hidden="true">›</span>
            </button>
          )}
          {onFeedback && (
            <button type="button" onClick={onFeedback}>
              <RowIcon name="feedback" />
              Send feedback<span className="seg-chev" aria-hidden="true">›</span>
            </button>
          )}
          <button type="button" className="pm-signout" onClick={async () => { if (await askConfirm('Sign out of Waypoint?', { ok: 'Sign out', danger: true })) onSignOut(); }}>
            <RowIcon name="signout" danger />
            Sign out
          </button>
        </div>
      </div>
    </div>
  );
}

// Settings → Face ID sign-in: the passkeys on this account (one per phone/computer, or synced by iCloud).
function PasskeyPanel() {
  const [list, setList] = useState(null);
  const [msg, setMsg] = useState('');
  const [busy, setBusy] = useState(false);
  useEffect(() => { fetch('/api/auth/passkeys').then(r => r.json()).then(d => setList(d.passkeys || [])).catch(() => setList([])); }, []);
  const add = async () => {
    setBusy(true); setMsg('');
    try { const d = await createPasskey(); setList(d.passkeys); setMsg(`${bioName()} sign-in is on for this ${deviceLabel()}.`); }
    catch (e) { if (!pkCancelled(e)) setMsg(/excluded|already/i.test(e.message || e.name) || e.name === 'InvalidStateError' ? 'This device is already set up.' : e.message); }
    setBusy(false);
  };
  const remove = async k => {
    if (!await askConfirm(`Remove ${bioName()} sign-in for ${k.name}? You can still sign in with an email code.`)) return;
    try { const d = await postJSON(`/api/auth/passkeys/${encodeURIComponent(k.id)}`, null, 'DELETE'); setList(d.passkeys); } catch (e) { setMsg(e.message); }
  };
  if (!list) return null;
  const fmt = t => new Date(t).toLocaleDateString(undefined, { month: 'short', day: 'numeric', year: 'numeric' });
  return (
    <div className="devices">
      <span className="lbl">{bioName() === 'a passkey' ? 'Passkey sign-in' : `${bioName()} sign-in`}</span>
      {list.length > 0 && (
        <ul className="device-list">
          {list.map(k => (
            <li key={k.id}>
              <div>
                <b>{k.name}</b>{k.synced && <span className="tag">Synced</span>}
                <div className="meta-line">Added {fmt(k.at)}{k.used ? ` · last used ${fmt(k.used)}` : ''}</div>
              </div>
              <button type="button" className="link" onClick={() => remove(k)}>Remove</button>
            </li>
          ))}
        </ul>
      )}
      {pkSupported()
        ? <button type="button" className="secondary" disabled={busy} onClick={add}>{busy ? 'Setting up…' : `Turn on ${bioName()} for this ${deviceLabel()}`}</button>
        : <p className="hint">This browser can't use Face ID or Touch ID sign-in.</p>}
      <p className="hint">Sign in with a glance instead of an email code. Your face or fingerprint never leaves your device; Waypoint only keeps a public key that's useless to anyone else. "Synced" ones also work on your other Apple devices through iCloud Keychain.</p>
      {msg && <p className="meta-line">{msg}</p>}
    </div>
  );
}

// Change the sign-in email (verified by a code). Older accounts made with a work email are nudged
// to switch to a personal one; their work address then counts as their confirmed work email.
function ChangeEmail({ account, onChanged }) {
  const [open, setOpen] = useState(false);
  const [email, setEmail] = useState('');
  const [code, setCode] = useState('');
  const [sent, setSent] = useState(false);
  const [msg, setMsg] = useState('');
  const [busy, setBusy] = useState(false);
  const go = fn => async e => { e.preventDefault(); setBusy(true); setMsg(''); try { await fn(); } catch (err) { setMsg(err.message); } setBusy(false); };
  const send = go(async () => { await postJSON('/api/auth/email/start', { email }); setSent(true); setCode(''); });
  const check = go(async () => {
    const d = await postJSON('/api/auth/email/verify', { code });
    try { localStorage.setItem('waypoint.email', d.user.email); } catch {}
    onChanged && onChanged(null, d.user);
    setOpen(false); setSent(false); setEmail(''); setMsg(`Done. Sign in with ${d.user.email} from now on.`);
  });
  return (
    <div className="change-email">
      {account.workDomain && <p className="meta-line">Work email confirmed ({account.workDomain}).</p>}
      {!open ? (
        <button type="button" className="secondary" onClick={() => setOpen(true)}>Change sign-in email</button>
      ) : !sent ? (
        <form className="row" onSubmit={send}>
          <input type="email" required value={email} onChange={e => setEmail(e.target.value)} placeholder="you@gmail.com" autoCapitalize="off" autoCorrect="off" spellCheck="false" aria-label="New personal email" />
          <button type="submit" className="secondary" disabled={busy || !email.trim()}>{busy ? 'Sending…' : 'Send code'}</button>
        </form>
      ) : (
        <form className="row" onSubmit={check}>
          <input type="text" inputMode="numeric" autoComplete="one-time-code" maxLength={6} required value={code}
            onChange={e => setCode(e.target.value.replace(/\D/g, ''))} placeholder="6-digit code" aria-label="Code from the email" />
          <button type="submit" className="secondary" disabled={busy || code.length !== 6}>{busy ? 'Checking…' : 'Confirm'}</button>
        </form>
      )}
      {open && <button type="button" className="link" onClick={() => { setOpen(false); setSent(false); setMsg(''); }}>Cancel</button>}
      {sent && <p className="hint">We sent a code to {email}.</p>}
      {msg && <p className="meta-line">{msg}</p>}
    </div>
  );
}

// Your devices: every phone or browser signed in to this account; sign any other one out.
function DeviceList() {
  const [list, setList] = useState(null);
  const [msg, setMsg] = useState('');
  useEffect(() => { fetch('/api/auth/devices').then(r => r.json()).then(d => setList(d.devices || [])).catch(() => setList([])); }, []);
  const remove = async (id, label) => {
    if (!await askConfirm(id === 'others' ? 'Sign out all your other devices? You stay signed in here.' : `Sign out ${label}?`)) return;
    try {
      const d = await postJSON(`/api/auth/devices/${encodeURIComponent(id)}`, null, 'DELETE');
      setList(d.devices); setMsg(d.ended ? `Signed out ${d.ended} device${d.ended === 1 ? '' : 's'}.` : 'Nothing to sign out.');
    } catch (e) { setMsg(e.message); }
  };
  if (!list) return null;
  const others = list.filter(d => !d.current).length;
  return (
    <div className="devices">
      <span className="lbl">Your devices ({list.length})</span>
      <ul className="device-list">
        {list.map(d => (
          <li key={d.id}>
            <div>
              <b>{d.name}</b>{d.current && <span className="tag">This device</span>}
              <div className="meta-line">{d.at ? `Signed in ${new Date(d.at).toLocaleDateString(undefined, { month: 'short', day: 'numeric', year: 'numeric' })}` : 'Signed in earlier'}</div>
            </div>
            {!d.current && <button type="button" className="link" onClick={() => remove(d.id, d.name)}>Sign out</button>}
          </li>
        ))}
      </ul>
      {others > 1 && <button type="button" className="secondary" onClick={() => remove('others')}>Sign out all other devices</button>}
      <p className="hint">Each phone or browser you sign in on counts as one device (up to 10). Sign out ones you don't use any more.</p>
      {msg && <p className="meta-line">{msg}</p>}
    </div>
  );
}

function AccountPanel({ account, admin, onRenamed, onSignOut, settings, update }) {
  const [renaming, setRenaming] = useState(false);
  const [msg, setMsg] = useState('');
  return (
    <section className="panel">
      <h2>Your account</h2>
      <div className="acct-row">
        {settings && <Avatar account={account} settings={settings} size={48} />}
        <p>Signed in as <b>{account.name}</b>{admin ? ' (admin)' : <> with {account.email}</>}.</p>
      </div>
      {settings && update && (
        <>
          <span className="lbl">Profile icon color</span>
          <AvatarColors account={account} settings={settings} update={update} />
        </>
      )}
      {renaming && <NameForm initial={account.name} button="Save" onSave={async n => {
        try { await renameAccount(n); onRenamed(n); setRenaming(false); } catch (e) { setMsg(e.message); }
      }} />}
      <div className="actions">
        {!renaming && !admin && <button type="button" className="secondary" onClick={() => setRenaming(true)}>Change name</button>}
        <button type="button" className="secondary" onClick={onSignOut}>Sign out</button>
      </div>
      {msg && <p className="warn-text">{msg}</p>}
      {!admin && <ChangeEmail account={account} onChanged={onRenamed} />}
      {!admin && !IN_APP && <PasskeyPanel />}
      <DeviceList />
    </section>
  );
}

function ListEditor({ label, items, placeholder, onSave }) {
  const [v, setV] = useState('');
  return (
    <div className="list-editor">
      <span className="lbl">{label}</span>
      <div className="chips">
        {items.length === 0 && <span className="meta-line">None</span>}
        {items.map(x => (
          <button type="button" key={x} className="chip" title="Remove" onClick={async () => (await askConfirm(`Remove ${x}?`)) && onSave(items.filter(y => y !== x))}>{x} ✕</button>
        ))}
      </div>
      <form className="row" onSubmit={e => { e.preventDefault(); if (v.trim()) { onSave([...items, v.trim().toLowerCase()]); setV(''); } }}>
        <input type="text" value={v} onChange={e => setV(e.target.value)} placeholder={placeholder} autoCapitalize="off" autoCorrect="off" spellCheck="false" aria-label={label} />
        <button type="submit" className="secondary">Add</button>
      </form>
    </div>
  );
}

const KEY_INFO = [
  ['airlabs', 'AirLabs (routes and flight times)', 'Needed for searches. Get a key from your airlabs.co dashboard. Free plan: 1,000 requests a month.'],
  ['adb', 'AeroDataBox (departure boards, schedule checks)', 'Optional. rapidapi.com → AeroDataBox → free Basic plan → copy the X-RapidAPI-Key. 600 units a month.'],
  ['tp', 'Travelpayouts (prices)', 'Optional. travelpayouts.com → Aviasales program → Tools → API → copy the token.'],
  ['flightaware', 'FlightAware (live flight status)', 'Optional. flightaware.com/aeroapi → sign up for the Personal plan (about $5 of free use a month, roughly 1,000 flight lookups; set a monthly spending limit so it never charges) → API keys → copy the key. Used first for live status, gates and delays; AirLabs and AeroDataBox take over when it runs out. Plane positions in the air come from the OpenSky Network, free with no key.'],
  ['serpapi', 'SerpApi (Google Flights)', 'Optional. serpapi.com → sign up (free plan: 250 searches a month) → Dashboard → copy your API key. Turns on "Check ticket price" (Google Flights prices), and route searches use Google Flights when AirLabs runs out for the month. Each new route and day uses one search; repeats within 45 minutes are free. Set its monthly limit in Flight data limits.'],
  ['claude', 'Claude (trip planner)', 'Optional. console.anthropic.com → API keys → create a key. With it, Ask Waypoint plans trips with Claude; without it, it uses the built-in guide. Each plan costs a few cents.'],
];

function AdminKeys({ onSaved }) {
  const [info, setInfo] = useState(null);
  const [draft, setDraft] = useState({});
  const [msg, setMsg] = useState('');
  const load = () => fetch('/api/admin/keys').then(r => r.json()).then(setInfo).catch(e => setMsg(e.message));
  useEffect(() => { load(); }, []);
  const save = async patch => {
    setMsg('');
    try {
      const d = await postJSON('/api/admin/keys', patch, 'PUT');
      setInfo(i => ({ ...i, keys: d.keys }));
      setDraft({});
      onSaved && onSaved(d.keys);
      setMsg('Saved. Everyone now uses these keys.');
    } catch (e) { setMsg(e.message); }
  };
  const test = async () => {
    setMsg('Testing AirLabs…');
    try { await api('/api/admin/check-key', {}); setMsg('AirLabs accepted the key.'); } catch (e) { setMsg(e.message); }
  };
  if (!info) return <section className="panel"><h2>API keys</h2><p className="meta-line">{msg || 'Loading…'}</p></section>;
  return (
    <section className="panel">
      <h2>API keys</h2>
      <p>Only you can see or change these. Everyone's searches use them, so nobody else needs a key.</p>
      {!info.persistent && <div className="notice">The shared cache is off, so keys saved here are lost when the server sleeps. Keys set on Render still work.</div>}
      {KEY_INFO.map(([k, label, help]) => {
        const cur = info.keys[k];
        return (
          <div key={k} className="key-block">
            <span className="lbl">{label}</span>
            <p className="meta-line">
              {cur.set ? `Set, ending in ${cur.last4} (${cur.source === 'app' ? 'saved here' : 'from Render'})` : 'Not set'}
            </p>
            <div className="key-row">
              <input type="password" value={draft[k] || ''} autoCapitalize="off" autoCorrect="off" spellCheck="false"
                placeholder={cur.set ? 'Paste a new key to replace it' : 'Paste the key'} aria-label={label}
                onChange={e => setDraft({ ...draft, [k]: e.target.value.trim() })} />
              <button type="button" className="secondary" disabled={!draft[k]} onClick={() => save({ [k]: draft[k] })}>Save</button>
            </div>
            {cur.source === 'app' && (
              <button type="button" className="link" onClick={async () => (await askConfirm('Remove the key saved here? The Render key (if any) is used instead.')) && save({ [k]: '' })}>
                Remove saved key
              </button>
            )}
            <p className="hint">{help}</p>
          </div>
        );
      })}
      {info.keys.claude?.set && <AdminCredits />}
      <div className="actions">
        <button type="button" className="secondary" disabled={!info.keys.airlabs.set} onClick={test}>Test AirLabs key</button>
      </div>
      {msg && <p className="meta-line">{msg}</p>}
    </section>
  );
}

// Admin: the most active accounts and signed-in devices Waypoint allows.
function AdminLimits({ limits, onSaved }) {
  const [users, setUsers] = useState(String(limits.maxUsers));
  const [sessions, setSessions] = useState(String(limits.maxSessions));
  const [msg, setMsg] = useState('');
  useEffect(() => { setUsers(String(limits.maxUsers)); setSessions(String(limits.maxSessions)); }, [limits.maxUsers, limits.maxSessions]);
  const save = async patch => {
    setMsg('');
    try { await postJSON('/api/admin/limits', patch, 'PUT'); setMsg('Saved.'); onSaved(); } catch (e) { setMsg(e.message); }
  };
  const bar = (n, max) => (
    <div className="credit-bar" aria-hidden="true"><span style={{ width: `${Math.min(100, Math.round(n / Math.max(1, max) * 100))}%`, background: n >= max ? 'var(--bad)' : undefined }} /></div>
  );
  return (
    <section className="panel">
      <h2>Limits</h2>
      <p>Only you can see or change these, and you never count toward them. Lowering a limit doesn't remove anyone; it only stops new sign-ups or sign-ins until there's room.</p>
      <div className="key-block">
        <span className="lbl">Accounts</span>
        {bar(limits.users, limits.maxUsers)}
        <p className="meta-line"><b>{limits.users} of {limits.maxUsers}</b> active accounts{limits.users >= limits.maxUsers ? ': full, new people can\u2019t sign up' : ''}</p>
        <div className="key-row">
          <input type="number" inputMode="numeric" min="1" max="100000" value={users} onChange={e => setUsers(e.target.value)} aria-label="Most accounts" />
          <button type="button" className="secondary" disabled={!users || users === String(limits.maxUsers)} onClick={() => save({ maxUsers: Number(users) })}>Save</button>
        </div>
        <p className="hint">Revoked accounts don't count. Deleting one frees a spot.</p>
      </div>
      <div className="key-block">
        <span className="lbl">Devices signed in</span>
        {bar(limits.sessions, limits.maxSessions)}
        <p className="meta-line"><b>{limits.sessions} of {limits.maxSessions}</b> devices signed in{limits.sessions >= limits.maxSessions ? ': full' : ''}</p>
        <div className="key-row">
          <input type="number" inputMode="numeric" min="1" max="100000" value={sessions} onChange={e => setSessions(e.target.value)} aria-label="Most devices signed in" />
          <button type="button" className="secondary" disabled={!sessions || sessions === String(limits.maxSessions)} onClick={() => save({ maxSessions: Number(sessions) })}>Save</button>
        </div>
        <p className="hint">One phone or browser = one device. When it's full, someone signing in on a new device signs out their oldest one; someone with no device signed in has to wait. Each person can have up to 10 devices and can sign their own out in Settings → Your account. Signing out frees a spot; a device that's never signed out counts for 180 days.</p>
      </div>
      {msg && <p className="meta-line">{msg}</p>}
    </section>
  );
}

// Admin: who's using Waypoint, how fast the flight data allowance is going, top routes, and who's
// close to their limits.
function AdminDashboard({ active }) {
  const [d, setD] = useState(null);
  useEffect(() => { if (active) fetch('/api/admin/dashboard').then(r => r.json()).then(setD).catch(() => {}); }, [active]);
  if (!d || !d.people) return null;
  const pace = s => {
    if (!s.limit) return `${s.used.toLocaleString()} used (no limit set)`;
    const projected = Math.round(s.used / Math.max(1, d.dayOfMonth) * d.daysInMonth);
    return `${s.used.toLocaleString()} of ${s.limit.toLocaleString()} · on pace for ~${projected.toLocaleString()} this month${projected > s.limit ? ' (over the limit)' : ''}`;
  };
  return (
    <section className="panel dash">
      <h2>Usage</h2>
      <div className="yir-grid">
        <div><b>{d.people.today}</b><span>people today</span></div>
        <div><b>{d.people.week}</b><span>this week</span></div>
        <div><b>{d.people.total}<small>/{d.people.max}</small></b><span>accounts</span></div>
      </div>
      <span className="lbl">Flight data this month</span>
      <ul className="dash-list">
        {d.services.map(s => {
          const projected = s.limit ? Math.round(s.used / Math.max(1, d.dayOfMonth) * d.daysInMonth) : 0;
          return <li key={s.id} className={s.limit && projected > s.limit ? 'warn-text' : ''}><b>{s.name}</b> {pace(s)}</li>;
        })}
      </ul>
      {d.topRoutes.length > 0 && (
        <>
          <span className="lbl">Most-searched routes this month</span>
          <ol className="dash-list">{d.topRoutes.map(r => <li key={r.route}><b>{r.route.replace('-', ' → ')}</b> · {r.n} search{r.n === 1 ? '' : 'es'}</li>)}</ol>
        </>
      )}
      <span className="lbl">Close to their limits</span>
      {d.near.length ? <ul className="dash-list">{d.near.map(n => <li key={n.name}><b>{n.name}</b>: {n.flags.join(', ')}</li>)}</ul>
        : <p className="meta-line">Nobody right now.</p>}
      <p className="hint">{d.devices} devices signed in. "On pace" assumes the rest of the month goes like the days so far, which helps you decide when to upgrade a plan.</p>
    </section>
  );
}

// Invite codes: each lets one new person make an account, once, within 30 days.
function AdminInvites({ active, onChanged }) {
  const [list, setList] = useState(null);
  const [note, setNote] = useState('');
  const [msg, setMsg] = useState('');
  const [showUsed, setShowUsed] = useState(false);
  useEffect(() => { if (active) fetch('/api/admin/invites').then(r => r.json()).then(d => setList(d.invites || [])).catch(() => setList([])); }, [active]);
  const link = c => `${location.origin}/?invite=${c}`;
  const make = async e => {
    e.preventDefault(); setMsg('');
    try { const d = await postJSON('/api/admin/invites', { note }); setList(d.invites); setNote(''); setMsg(`New code ${d.invites[0].code}. Share it below.`); } catch (err) { setMsg(err.message); }
  };
  const share = async i => {
    const text = `You're invited to Waypoint. Open ${link(i.code)} and sign up with your personal email. Your invite code is ${i.code} (works once, for 30 days).`;
    try {
      if (navigator.share) await navigator.share({ title: 'Waypoint invite', text });
      else { await navigator.clipboard.writeText(text); setMsg('Invite copied. Paste it in a text or email.'); }
    } catch {}
  };
  const copy = async i => {
    try { await navigator.clipboard.writeText(i.code); setMsg(`Copied ${i.code}.`); }
    catch { window.prompt('Copy this invite code:', i.code); }
  };
  const remove = async i => {
    if (!await askConfirm(`Delete invite ${i.code}? Nobody will be able to use it.`)) return;
    try { const d = await postJSON(`/api/admin/invites/${i.code}`, null, 'DELETE'); setList(d.invites); } catch (err) { setMsg(err.message); }
  };
  if (!list) return null;
  const open = list.filter(i => !i.usedAt && !i.expired), used = list.filter(i => i.usedAt);
  return (
    <section className="panel">
      <h2>Invite codes</h2>
      <p>Each code lets one new person make an account, once, within 30 days. Share it by text or email; people who already have an account don't need one.</p>
      <form className="row" onSubmit={make}>
        <label className="field"><span>Who it's for (optional)</span>
          <input type="text" maxLength={40} value={note} onChange={e => setNote(e.target.value)} placeholder="e.g. Sam" />
        </label>
        <button type="submit" className="secondary">New code</button>
      </form>
      {open.length > 0 && (
        <ul className="accounts">
          {open.map(i => (
            <li key={i.code}>
              <div><b className="invite-code">{i.code}</b>{i.note ? ` · ${i.note}` : ''}</div>
              <div className="meta-line">Made {ago(i.created)} · works until {new Date(i.expires).toLocaleDateString()}</div>
              <div className="actions">
                <button type="button" className="secondary" onClick={() => copy(i)}>Copy code</button>
                <button type="button" className="secondary" onClick={() => share(i)}>Share</button>
                <button type="button" className="link" onClick={() => remove(i)}>Delete</button>
              </div>
            </li>
          ))}
        </ul>
      )}
      {!open.length && <p className="meta-line">No unused codes.</p>}
      {used.length > 0 && <button type="button" className="link" onClick={() => setShowUsed(v => !v)}>{showUsed ? 'Hide' : 'Show'} used codes ({used.length})</button>}
      {showUsed && (
        <ul className="accounts">
          {used.map(i => <li key={i.code} className="meta-line">{i.code}{i.note ? ` (${i.note})` : ''}: used by {i.usedName || 'someone'} {ago(i.usedAt)}</li>)}
        </ul>
      )}
      {msg && <p className="meta-line">{msg}</p>}
    </section>
  );
}

function AdminPanel({ active }) {
  const [state, setState] = useState({ status: 'loading' });
  const [msg, setMsg] = useState('');
  const [filter, setFilter] = useState('');
  const load = () => fetch('/api/admin/users').then(r => r.json().then(d => (r.ok ? d : Promise.reject(new Error(d.error)))))
    .then(d => setState({ status: 'done', ...d })).catch(e => setState({ status: 'error', error: e.message }));
  useEffect(() => { if (active) load(); }, [active]);
  const act = async (fn, done) => {
    setMsg('');
    try { await fn(); setMsg(done); load(); } catch (e) { setMsg(e.message); }
  };
  const saveRules = rules => act(() => postJSON('/api/admin/rules', rules, 'PUT'), 'Saved.');
  if (state.status === 'loading') return <Loading text="Loading accounts…" />;
  if (state.status === 'error') return <div className="error">{state.error}</div>;
  const users = state.users.filter(u => !filter || `${u.name} ${u.email}`.toLowerCase().includes(filter.toLowerCase()));
  const when = ms => (ms ? ago(ms) : 'never');
  return (
    <>
      <section className="panel">
        <h2>Accounts ({state.users.length})</h2>
        {!state.setup.mail && <div className="notice">Email codes aren't set up yet, so nobody else can sign in. Add RESEND_API_KEY (or BREVO_API_KEY) and MAIL_FROM on Render.</div>}
        {!state.setup.persistent && <div className="notice">The shared cache is off, so accounts are lost when the server sleeps.</div>}
        <input type="search" value={filter} onChange={e => setFilter(e.target.value)} placeholder="Search name or email" aria-label="Search accounts" />
        <ul className="accounts">
          {users.map(u => (
            <li key={u.id} className={u.status === 'revoked' ? 'revoked' : ''}>
              <div><b>{u.name}</b> {u.status === 'revoked' && <span className="tag warn">Revoked</span>}</div>
              <div className="meta-line">{u.email}{u.workDomain ? ` · work email confirmed (${u.workDomain})` : ''}{u.passkeys ? ` · Face ID on (${u.passkeys})` : ''}</div>
              <div className="meta-line">Joined {when(u.created)}, last used {when(u.lastSeen)}{u.status !== 'revoked' ? ` · ${u.devices || 0} device${u.devices === 1 ? '' : 's'} signed in` : ''}</div>
              <div className="actions">
                {u.status === 'revoked'
                  ? <button type="button" className="secondary" onClick={() => act(() => postJSON(`/api/admin/users/${u.id}/restore`), `${u.name} can sign in again.`)}>Restore</button>
                  : <button type="button" className="secondary" onClick={async () => (await askConfirm(`Revoke ${u.name}? They're signed out everywhere, can't sign back in, and their requests and answers are removed.`))
                      && act(() => postJSON(`/api/admin/users/${u.id}/revoke`), `${u.name} was revoked.`)}>Revoke</button>}
                {u.status !== 'revoked' && u.devices > 0 && (
                  <button type="button" className="link" onClick={async () => (await askConfirm(`Sign ${u.name} out on all ${u.devices} device${u.devices === 1 ? '' : 's'}? They can sign back in.`))
                    && act(() => postJSON(`/api/admin/users/${u.id}/signout`), `${u.name} was signed out everywhere.`)}>Sign out everywhere</button>
                )}
                <button type="button" className="link" onClick={async () => (await askConfirm(`Delete ${u.name}'s account? They could sign up again if their email is still eligible.`))
                  && act(() => postJSON(`/api/admin/users/${u.id}`, null, 'DELETE'), 'Account deleted.')}>Delete</button>
              </div>
            </li>
          ))}
          {users.length === 0 && <li className="meta-line">No accounts{filter ? ' match' : ' yet'}.</li>}
        </ul>
        {msg && <p className="meta-line">{msg}</p>}
      </section>
      <AdminInvites active={active} onChanged={load} />
      {state.limits && <AdminLimits limits={state.limits} onSaved={load} />}
      <section className="panel">
        <h2>Who can join</h2>
        <p>New people join with a personal email and a one-time invite code (above). Approved emails can join without a code. Work emails at these domains can't be used to make an account.</p>
        <ListEditor label="Approved emails (no invite needed)" items={state.rules.emails} placeholder="name@gmail.com"
          onSave={emails => saveRules({ ...state.rules, emails })} />
        <ListEditor label="Work email domains (not allowed for sign-up)" items={state.rules.domains} placeholder="e.g. delta.com"
          onSave={domains => saveRules({ ...state.rules, domains })} />
      </section>
    </>
  );
}

/* ---------- hotel, rental car and paid flights on a trip (website) ---------- */
// The same list the iPhone app keeps on the trip (plans[].stays, synced): search Expedia or Google with the
// trip's place and dates filled in, then save the options you're weighing (name, link, total, dates, notes).
// Nothing is read from those sites: the website can't look inside another site's page, so the details are
// typed or pasted (a pasted Expedia hotel link fills in the hotel's name from the link itself).
const isoAdd = (iso, days) => { const d = new Date(`${iso}T12:00:00Z`); d.setUTCDate(d.getUTCDate() + days); return d.toISOString().slice(0, 10); };
const usDate = iso => (iso ? `${iso.slice(5, 7)}/${iso.slice(8, 10)}/${iso.slice(0, 4)}` : '');
function tripEnds(plan) {
  const segs = plan.options[0]?.segments || [];
  const first = segs[0], last = segs[segs.length - 1];
  // The day it lands there (a red-eye leaving at 11 PM lands the next day): the saved landing date, else worked out from
  // the landing time (arrDayNum), else its departure date.
  const n = last ? arrDayNum(last) : null;
  const arrDate = last && (last.arrDate || (n != null && Number.isFinite(n) ? new Date(n * 864e5).toISOString().slice(0, 10) : last.date));
  return first && last ? { dep: first.dep, arr: last.arr, date: first.date, arrDate } : null;
}
function staySearchLinks(kind, ends, from, to, city) {
  if (!ends) return [];
  const q = (o) => new URLSearchParams(o).toString();
  if (kind === 'hotel') return [
    ['Search Expedia', `https://www.expedia.com/Hotel-Search?${q({ destination: city ? `${city} (${ends.arr})` : ends.arr, startDate: from, endDate: to, adults: '1' })}`],
    ['Booking.com', `https://www.booking.com/searchresults.html?${q({ ss: city || ends.arr, checkin: from, checkout: to, group_adults: '1', no_rooms: '1', group_children: '0' })}`],
    ['Google Hotels', `https://www.google.com/travel/search?${q({ q: `hotels in ${city || ends.arr}`, checkin: from, checkout: to })}`],
  ];
  if (kind === 'car') return [
    ['Search Expedia', `https://www.expedia.com/carsearch?${q({ locn: ends.arr, loc2: ends.arr, date1: usDate(from), date2: usDate(to), time1: '1000AM', time2: '1000AM' })}`],
    ['Kayak cars', `https://www.kayak.com/cars/${ends.arr}/${from}/${to}`],
  ];
  return [
    ['Search Expedia', `https://www.expedia.com/Flights-Search?${q({ trip: 'oneway', leg1: `from:${ends.dep},to:${ends.arr},departure:${usDate(from)}TANYT`, passengers: 'adults:1', mode: 'search' })}`],
    ['Google Flights', `https://www.google.com/travel/flights?${q({ q: `Flights from ${ends.dep} to ${ends.arr} on ${from} one way` })}`],
  ];
}
// "https://www.expedia.com/Paris-Hotels-Hotel-Le-Six.h1234.Hotel-Information" → "Hotel Le Six"
function nameFromLink(link) {
  try {
    const u = new URL(link);
    const m = u.pathname.match(/\/(?:[^/]*?-Hotels-)?([^/]+?)\.h\d+\.Hotel-Information/i);
    if (m) return decodeURIComponent(m[1]).replace(/-/g, ' ').trim();
  } catch {}
  return '';
}
const STAY_STATUS = { idea: 'Idea', chosen: 'Chosen', booked: 'Booked' };

// onUndo(fn): changes the trip as it is by then (Undo can be tapped after the sheet has closed).
function TripStaysSheet({ plan, onChange, onUndo, onClose }) {
  useEscape(onClose);
  const { toast } = React.useContext(LoadsCtx);
  const ends = tripEnds(plan);
  const stays = plan.stays || [];
  const ap = useAirports(ends ? [ends.arr] : []);
  const city = ends ? ap[ends.arr]?.city || '' : '';
  const [kind, setKind] = useState('hotel');
  const start = ends ? (kind === 'flight' ? ends.date : ends.arrDate) : todayISO();
  const [from, setFrom] = useState(start);
  const [to, setTo] = useState(isoAdd(start, 3));
  useEffect(() => { setFrom(start); setTo(kind === 'flight' ? start : isoAdd(start, 3)); }, [kind]);
  const [edit, setEdit] = useState(null); // the option being added or changed
  useEffect(() => { track('home:stays'); }, []);
  const save = list => onChange({ ...plan, stays: list });
  const blank = () => ({ id: (crypto.randomUUID && crypto.randomUUID()) || String(Date.now()), kind, name: '', link: '', price: null, note: '',
    from, to: kind === 'flight' ? from : to, status: 'idea', ref: '', cancelBy: '', address: '', added: Date.now() });
  const put = st => { track('home:stay-saved'); save(stays.some(x => x.id === st.id) ? stays.map(x => (x.id === st.id ? st : x)) : [...stays, st]); setEdit(null); };
  const remove = async st => {
    if (!await askConfirm(`Delete ${st.name || 'this option'}? ${st.status === 'booked' ? 'This only removes it from Waypoint. To cancel the booking itself, cancel it on the booking site first.' : 'It is removed from this trip.'}`, { ok: 'Delete', danger: true })) return;
    const left = stays.filter(x => x.id !== st.id);
    save(left);
    const name = st.name || 'That option';
    toast({ text: `Deleted ${st.name || 'the option'}.`, back: `${name} is back.`, undo: () => onUndo(cur => ({ ...cur, stays: putBack(cur.stays || [], stays, left, x => x.id) })) });
  };
  // The one hotel (or car) linked to the trip: choosing one puts the others of that kind back to ideas.
  const choose = st => save(stays.map(x => (x.id === st.id ? { ...x, status: x.status === 'booked' ? 'booked' : 'chosen' }
    : x.kind === st.kind && x.status === 'chosen' ? { ...x, status: 'idea' } : x)));
  const rank = x => (x.status === 'booked' ? 0 : x.status === 'chosen' ? 1 : 2);
  const shown = [...stays].sort((a, b) => rank(a) - rank(b) || (a.price ?? 1e9) - (b.price ?? 1e9));
  const cheapest = shown.filter(x => x.status === 'idea' && x.price != null).sort((a, b) => a.price - b.price)[0]?.id;
  const nights = (a, b) => Math.max(0, Math.round((Date.parse(b) - Date.parse(a)) / 86400e3));
  // Drawn on the page itself (a portal), so the tab's slide-in animation can't trap it inside the tab.
  return ReactDOM.createPortal(
    <div className="sheet-wrap" role="dialog" aria-modal="true" aria-label="Hotel, car and flights" onClick={e => { if (e.target === e.currentTarget) onClose(); }}>
      <div className="sheet stays-sheet">
        <div className="sheet-head">
          <h2>Hotel, car and flights</h2>
          <button type="button" className="link" onClick={onClose}>Done</button>
        </div>
        {edit ? <StayEditor st={edit} onSave={put} onCancel={() => setEdit(null)} /> : (
          <>
            <div className="segmented" role="tablist">
              {[['hotel', 'Hotel'], ['car', 'Rental car'], ['flight', 'Paid flight']].map(([k, l]) => (
                <button key={k} role="tab" aria-selected={kind === k} onClick={() => setKind(k)}>{l}</button>
              ))}
            </div>
            <div className="pair">
              <label className="field"><span>{kind === 'hotel' ? 'Check in' : kind === 'car' ? 'Pick up' : 'Date'}</span>
                <DateBox must value={from} onChange={setFrom} /></label>
              {kind !== 'flight' && <label className="field"><span>{kind === 'hotel' ? 'Check out' : 'Drop off'}</span>
                <DateBox must value={to} min={from} onChange={setTo} /></label>}
            </div>
            <p className="meta-line">{kind === 'flight' ? `${ends?.dep || ''} → ${ends?.arr || ''}, a paid ticket in case standby doesn't work out.`
              : `${city || ends?.arr || ''}${kind === 'hotel' && nights(from, to) ? ` · ${nights(from, to)} night${nights(from, to) === 1 ? '' : 's'}` : ''}`}</p>
            <div className="stay-links">
              {staySearchLinks(kind, ends, from, to, city).map(([l, href], i) => (
                <a key={l} className={i ? 'secondary' : 'primary'} href={href} target="_blank" rel="noopener">{l}</a>
              ))}
            </div>
            <button type="button" className="secondary wide" onClick={() => setEdit(blank())}><InlineIcon name="plus" /> Save an option</button>
            <p className="hint">Found one you like? Copy its link and total price, then Save an option. The website can't read other sites' pages, so type or paste the details; the iPhone app can save them from the page itself.</p>
            {shown.length > 0 && <h3 className="stays-h">Saved on this trip</h3>}
            <StayTotal stays={stays} />
            {shown.map(st => (
              <div key={st.id} className={`stay-row${st.status !== 'idea' ? ' picked' : ''}`}>
                <div className="stay-head">
                  <span className="lbl">{STAY_KIND[st.kind]}</span>
                  {st.status !== 'idea' && <span className={st.status === 'booked' ? 'tag ok' : 'tag'}>{STAY_STATUS[st.status]}</span>}
                  {st.id === cheapest && <span className="tag">Cheapest</span>}
                  {st.price != null && <b className="stay-price">${Math.round(st.price).toLocaleString()}</b>}
                </div>
                <b className="stay-name">{st.name || STAY_KIND[st.kind]}</b>
                <div className="meta-line">{st.kind === 'flight' || st.from === st.to ? fmtDay(st.from) : `${fmtDay(st.from)} – ${fmtDay(st.to)}`}
                  {st.kind === 'hotel' && nights(st.from, st.to) ? ` · ${nights(st.from, st.to)} night${nights(st.from, st.to) === 1 ? '' : 's'}` : ''}</div>
                {st.address && <div className="meta-line">{st.address}</div>}
                {st.ref && <div className="meta-line">Reference <b>{st.ref}</b></div>}
                {st.cancelBy && <div className="meta-line">Free cancellation until {fmtDay(st.cancelBy)}</div>}
                {st.note && <p className="request-note">{st.note}</p>}
                <div className="stay-acts">
                  {st.link && <a className="chip" href={st.link} target="_blank" rel="noopener">Open</a>}
                  {st.status === 'idea' && <button type="button" className="chip" onClick={() => choose(st)}>Choose</button>}
                  {st.status !== 'booked' && <button type="button" className="chip" onClick={() => setEdit({ ...st, status: 'booked' })}>Booked it</button>}
                  <button type="button" className="chip" onClick={() => setEdit(st)}>Edit</button>
                  <button type="button" className="chip danger-chip" onClick={() => remove(st)}>Delete</button>
                </div>
              </div>
            ))}
          </>
        )}
      </div>
    </div>,
    document.body,
  );
}

function StayEditor({ st, onSave, onCancel }) {
  const [v, setV] = useState({ ...st, price: st.price == null ? '' : String(st.price) });
  const set = patch => setV(x => ({ ...x, ...patch }));
  const submit = e => {
    e.preventDefault();
    const price = Number(String(v.price).replace(/[^0-9.]/g, ''));
    onSave({ ...v, name: v.name.trim(), link: /^https:\/\//i.test(v.link.trim()) ? v.link.trim() : '', price: v.price !== '' && Number.isFinite(price) ? price : null,
      to: v.kind === 'flight' ? v.from : v.to });
  };
  const k = v.kind;
  return (
    <form className="stay-editor" onSubmit={submit}>
      <label className="field"><span>Link (paste from the booking site)</span>
        <input type="url" inputMode="url" value={v.link} placeholder="https://…" onChange={e => {
          const link = e.target.value;
          set({ link, ...(!v.name && nameFromLink(link) ? { name: nameFromLink(link) } : {}) });
        }} /></label>
      <label className="field"><span>Name</span>
        <input value={v.name} placeholder={k === 'hotel' ? 'Hotel name' : k === 'car' ? 'Hertz · Toyota Corolla or similar' : 'DL 1234 · ATL → LHR'} onChange={e => set({ name: e.target.value })} /></label>
      <div className="pair">
        <label className="field"><span>Total price (USD)</span>
          <input inputMode="decimal" value={v.price} placeholder="$" onChange={e => set({ price: e.target.value })} /></label>
        <label className="field"><span>Status</span>
          <select value={v.status} onChange={e => set({ status: e.target.value })}>
            <option value="idea">Idea</option><option value="chosen">Chosen</option><option value="booked">Booked</option>
          </select></label>
      </div>
      <div className="pair">
        <label className="field"><span>{k === 'hotel' ? 'Check in' : k === 'car' ? 'Pick up' : 'Date'}</span>
          <DateBox value={v.from} onChange={from => set({ from })} /></label>
        {k !== 'flight' && <label className="field"><span>{k === 'hotel' ? 'Check out' : 'Drop off'}</span>
          <DateBox value={v.to} min={v.from} onChange={to => set({ to })} /></label>}
      </div>
      {k !== 'flight' && <label className="field"><span>{k === 'hotel' ? 'Address' : 'Pick-up desk'}</span>
        <input value={v.address} onChange={e => set({ address: e.target.value })} /></label>}
      {v.status === 'booked' && (
        <div className="pair">
          <label className="field"><span>Booking reference</span><input value={v.ref} onChange={e => set({ ref: e.target.value })} /></label>
          <label className="field"><span>Free cancellation until</span><DateBox value={v.cancelBy} onChange={cancelBy => set({ cancelBy })} /></label>
        </div>
      )}
      <label className="field"><span>Notes</span>
        <textarea rows="3" value={v.note} placeholder={k === 'hotel' ? 'Room, breakfast, refund rules…' : k === 'car' ? 'Car size, mileage, insurance…' : 'Fare class, bags, times…'} onChange={e => set({ note: e.target.value })} /></label>
      <div className="actions">
        <button type="button" className="secondary" onClick={onCancel}>Cancel</button>
        <button type="submit" className="primary">Save</button>
      </div>
    </form>
  );
}

/* ---------- trip printout (Save as PDF) ---------- */
// A clean, self-contained printout of a trip: built as its own small page inside #print-root, and only that
// is printed (everything else on screen is hidden for the print), so it looks the same from Home, a family
// link, an iPhone or a desktop. Uses only what's already on the phone: the trip, its hotel/car/flights,
// the checklist and the last live status Home saw.
const escHtml = v => String(v ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
async function printTrip(plan, status = {}) {
  track('home:pdf');
  const segsAll = plan.options.flatMap(o => o.segments);
  const codes = [...new Set(segsAll.flatMap(x => [x.dep, x.arr]))];
  const missing = codes.filter(c => !(c in airportCache));
  if (missing.length) {
    try { Object.assign(airportCache, await fetch(`/api/airport?codes=${missing.join(',')}`).then(r => r.json())); } catch {}
  }
  const ap = c => airportCache[c] || {};
  const city = c => ap(c).city || '';
  const place = c => (city(c) ? `${city(c)} (${c})` : c);
  const e = escHtml;
  const first = plan.options[0]?.segments || [];
  const a = first[0], z = first[first.length - 1];
  const dur = (x, y) => (x && y && y > x ? fmtDur(Math.round((y - x) / 60000)) : '');
  const money = n => `$${Math.round(n).toLocaleString()}`;
  const nights = (f, t) => Math.max(0, Math.round((Date.parse(t) - Date.parse(f)) / 86400e3));
  const where = (t, g) => [t && `Terminal ${t}`, g && `Gate ${g}`].filter(Boolean).join(' · ');
  const legRow = (x, i, segs) => {
    const st = status[segKey(x)];
    const live = st && !st.error && !st.missing ? st : null;
    const depLive = live?.est && live.est !== x.time ? live.est : null;
    const arrLive = live?.arrEst && live.arrEst !== x.arrTime ? live.arrEst : null;
    const next = segs[i + 1];
    const conn = next && x.arrAbs && next.depAbs ? Math.round((next.depAbs - x.arrAbs) / 60000) : null;
    const depWhere = live && where(live.terminal, live.gate), arrWhere = live && where(live.arrTerminal, live.arrGate);
    return `
      <tr>
        <td class="pt-fl"><b>${e(x.flight)}</b><span>${e(airlineName(x.airline || x.flight.slice(0, 2)))}</span><span>${e(fmtDay(x.date))}${x.aircraft ? ` · ${e(x.aircraft)}` : ''}</span></td>
        <td class="pt-pt"><b>${e(tm(depLive || x.time) || '—')}${depLive ? `<s>${e(tm(x.time))}</s>` : ''}</b><span><strong>${e(x.dep)}</strong> ${e(city(x.dep))}</span>${depWhere ? `<em>${e(depWhere)}</em>` : ''}</td>
        <td class="pt-mid">${e(dur(x.depAbs, x.arrAbs))}<div class="pt-line"></div></td>
        <td class="pt-pt pt-r"><b>${e(tm(arrLive || x.arrTime) || '—')}${arrLive ? `<s>${e(tm(x.arrTime))}</s>` : ''}${x.arrDate && x.arrDate !== x.date ? '<sup>+1</sup>' : ''}</b><span><strong>${e(x.arr)}</strong> ${e(city(x.arr))}</span>${arrWhere ? `<em>${e(arrWhere)}</em>` : ''}</td>
      </tr>
      ${conn != null ? `<tr class="pt-conn"><td colspan="4">Connection in ${e(place(x.arr))} · <b>${e(fmtDur(Math.max(0, conn)))}</b>${conn < 45 ? ' · <span class="pt-tight">tight</span>' : ''}</td></tr>` : ''}`;
  };
  const option = (o, i) => {
    const s = o.segments, f = s[0], l = s[s.length - 1];
    const stops = s.length > 1 ? `${s.length - 1} stop${s.length > 2 ? 's' : ''}` : 'Nonstop';
    const total = f?.depAbs && l?.arrAbs ? dur(f.depAbs, l.arrAbs) : '';
    const label = plan.options.length > 1 ? `Plan ${String.fromCharCode(65 + i)} · ${i === 0 ? 'First choice' : 'Backup'}` : 'Your flights';
    return `
    <div class="pt-card${i === 0 ? ' pt-first' : ''}">
      <table class="pt-head"><tr><td><span class="pt-badge${i === 0 ? '' : ' pt-soft'}">${e(label)}</span></td>
        <td class="pt-meta">${e(f?.dep)} → ${e(l?.arr)} · ${stops}${total ? ` · ${e(total)}` : ''}</td></tr></table>
      <table class="pt-leg">${s.map((x, k) => legRow(x, k, s)).join('')}</table>
    </div>`;
  };
  const stays = plan.stays || [];
  const picked = stays.filter(x => x.status !== 'idea').sort((p, q) => String(p.from).localeCompare(String(q.from)));
  const ideas = stays.filter(x => x.status === 'idea').sort((p, q) => (p.price ?? 1e9) - (q.price ?? 1e9));
  const kv = (label, value, cls = '') => `<td><span class="pt-lab">${e(label)}</span><span class="pt-v${cls}">${value}</span></td>`;
  const stayCard = x => {
    const n = nights(x.from, x.to);
    const cells = x.kind === 'flight' || x.from === x.to
      ? [kv('Date', e(fmtDay(x.from)))]
      : [kv(x.kind === 'hotel' ? 'Check in' : 'Pick up', e(fmtDay(x.from))), kv(x.kind === 'hotel' ? 'Check out' : 'Drop off', e(fmtDay(x.to))),
         n ? kv(x.kind === 'hotel' ? 'Nights' : 'Days', String(n)) : ''];
    cells.push(kv('Confirmation', x.ref ? e(x.ref) : 'Not added yet', x.ref ? ' pt-ref' : ' pt-none'));
    return `
    <div class="pt-card">
      <table class="pt-head"><tr><td><span class="pt-badge pt-soft">${e(STAY_KIND[x.kind] || '')}</span>${x.status !== 'idea' ? ` <span class="pt-st pt-${x.status}">${e(STAY_STATUS[x.status])}</span>` : ''}</td>
        <td class="pt-meta">${x.price != null ? `<b class="pt-price">${e(money(x.price))}</b> total` : ''}</td></tr></table>
      <div class="pt-name">${e(x.name || STAY_KIND[x.kind])}</div>
      ${x.address ? `<div class="pt-addr">${e(x.address)}</div>` : ''}
      <table class="pt-kv"><tr>${cells.join('')}</tr></table>
      ${x.cancelBy || x.note ? `<div class="pt-note">${x.cancelBy ? `<b>Free cancellation until ${e(fmtDay(x.cancelBy))}</b>${x.note ? ' · ' : ''}` : ''}${e(x.note || '')}</div>` : ''}
      ${/^https:\/\//.test(x.link || '') ? `<div class="pt-link">${e(x.link.length > 110 ? x.link.slice(0, 110) + '…' : x.link)}</div>` : ''}
    </div>`;
  };
  const done = plan.checklist?.done || {};
  const abroad = a && z && ap(a.dep).country && ap(z.arr).country && ap(a.dep).country !== ap(z.arr).country;
  const checks = [...CHECK_DEFAULTS.filter(i => !i.abroad || abroad), ...(plan.checklist?.custom || [])];
  const half = Math.ceil(checks.length / 2);
  const checkCol = list => list.map(i => `<div class="pt-chk"><span class="pt-box${done[i.id] ? ' pt-on' : ''}">${done[i.id] ? '✓' : ''}</span>${e(i.text)}</div>`).join('');
  const paid = stayTotals(stays);
  const chosen = k => picked.find(x => x.kind === k);
  const made = new Date().toLocaleString([], { month: 'short', day: 'numeric', year: 'numeric', hour: 'numeric', minute: '2-digit', hour12: !window.__wp24 });
  const html = `
  <style>
    #print-root { font: 10pt/1.4 -apple-system, "Helvetica Neue", Helvetica, Arial, sans-serif; color: #14161B; -webkit-print-color-adjust: exact; print-color-adjust: exact; }
    #print-root * { box-sizing: border-box; }
    #print-root h1, #print-root h2, #print-root p { margin: 0; border: 0; background: none; color: inherit; font-family: inherit; text-decoration: none; }
    #print-root table { width: 100%; border-collapse: collapse; }
    #print-root td { padding: 0; border: 0; vertical-align: top; }
    #print-root .pt-band { background: #111318; color: #F2F3F5; border-radius: 14px; padding: 18px 22px 16px; }
    #print-root .pt-band td { vertical-align: bottom; }
    #print-root .pt-eyebrow { font-size: 7.5pt; letter-spacing: .18em; text-transform: uppercase; color: #9A9EA8; font-weight: 600; }
    #print-root .pt-band h1 { color: #F2F3F5 !important; font-size: 30pt; font-weight: 800; letter-spacing: -.02em; line-height: 1.1; margin-top: 6px; }
    #print-root .pt-band h1 i { font-style: normal; color: #6D8EF5; margin: 0 4px; }
    #print-root .pt-sub { color: #C9CCD3; font-size: 10.5pt; margin-top: 3px; }
    #print-root .pt-made { text-align: right; color: #9A9EA8; font-size: 8pt; }
    #print-root .pt-made b { display: block; color: #F2F3F5; font-size: 10pt; letter-spacing: .24em; margin-bottom: 2px; }
    #print-root .pt-sum { margin: 14px 0 2px; }
    #print-root .pt-sum td { width: 25%; padding: 2px 12px; border-left: 1px solid #E3E4E8; }
    #print-root .pt-sum td:first-child { border-left: 0; padding-left: 2px; }
    #print-root .pt-lab { display: block; font-size: 6.8pt; letter-spacing: .14em; text-transform: uppercase; color: #8A8F99; font-weight: 700; }
    #print-root .pt-sum b { display: block; font-size: 11.5pt; margin-top: 2px; }
    #print-root .pt-sum small { display: block; color: #6B707A; font-size: 8.5pt; }
    #print-root h2.pt-h { font-size: 7.5pt; letter-spacing: .16em; text-transform: uppercase; color: #8A8F99; font-weight: 700; margin: 20px 0 8px; padding-bottom: 5px; border-bottom: 1px solid #E3E4E8; break-after: avoid; page-break-after: avoid; }
    #print-root .pt-card { border: 1px solid #E3E4E8; border-radius: 12px; padding: 11px 14px; margin: 0 0 10px; break-inside: avoid; page-break-inside: avoid; }
    #print-root .pt-card.pt-first { border: 1.5px solid #14161B; }
    #print-root .pt-head { margin-bottom: 6px; }
    #print-root .pt-head td { vertical-align: middle; }
    #print-root .pt-badge { display: inline-block; background: #14161B; color: #fff; border-radius: 6px; padding: 2px 8px; font-size: 7pt; font-weight: 700; letter-spacing: .1em; text-transform: uppercase; }
    #print-root .pt-badge.pt-soft { background: #EEF0F3; color: #3A3F48; }
    #print-root .pt-st { display: inline-block; border-radius: 6px; padding: 2px 8px; font-size: 7pt; font-weight: 700; letter-spacing: .1em; text-transform: uppercase; background: #E8EEFD; color: #2D5BE3; }
    #print-root .pt-st.pt-booked { background: #E3F4E8; color: #1A7F37; }
    #print-root .pt-meta { text-align: right; color: #6B707A; font-size: 8.5pt; }
    #print-root .pt-price { color: #14161B; font-size: 13pt; }
    #print-root .pt-leg td { padding: 8px 0; border-top: 1px solid #EEF0F3; vertical-align: middle; }
    #print-root .pt-leg tr:first-child td { border-top: 0; }
    #print-root .pt-fl { width: 24%; }
    #print-root .pt-fl b { display: block; font-size: 11pt; }
    #print-root .pt-fl span, #print-root .pt-pt em { display: block; color: #6B707A; font-size: 8pt; font-style: normal; }
    #print-root .pt-pt { width: 27%; }
    #print-root .pt-pt.pt-r { text-align: right; }
    #print-root .pt-pt b { display: block; font-size: 17pt; font-weight: 800; letter-spacing: -.01em; line-height: 1.15; }
    #print-root .pt-pt b s { color: #9A9EA8; font-size: 8pt; font-weight: 400; margin-left: 5px; }
    #print-root .pt-pt b sup { font-size: 7pt; color: #B4261A; margin-left: 2px; }
    #print-root .pt-pt span { display: block; font-size: 9pt; color: #3A3F48; }
    #print-root .pt-mid { text-align: center; color: #8A8F99; font-size: 8pt; padding: 0 10px; }
    #print-root .pt-line { border-top: 1.5px dashed #C9CCD3; margin-top: 4px; }
    #print-root .pt-leg tr.pt-conn td { padding: 5px 0; color: #6B707A; font-size: 8.5pt; text-align: center; border-top: 1px dashed #D6D8DD; }
    #print-root .pt-conn b { color: #14161B; }
    #print-root .pt-tight { color: #B4261A; font-weight: 700; }
    #print-root .pt-name { font-size: 13pt; font-weight: 700; }
    #print-root .pt-addr { color: #6B707A; font-size: 9pt; margin-top: 1px; }
    #print-root .pt-kv { margin-top: 8px; background: #F6F7F9; border-radius: 8px; }
    #print-root .pt-kv td { padding: 7px 10px; }
    #print-root .pt-v { display: block; font-weight: 600; font-size: 10pt; margin-top: 1px; }
    #print-root .pt-v.pt-ref { font-family: ui-monospace, Menlo, monospace; font-size: 10.5pt; letter-spacing: .04em; }
    #print-root .pt-v.pt-none { color: #9A9EA8; font-weight: 400; }
    #print-root .pt-note { color: #3A3F48; font-size: 8.5pt; margin-top: 7px; }
    #print-root .pt-note b { color: #1A7F37; }
    #print-root .pt-link { color: #2D5BE3; font-size: 7.5pt; margin-top: 4px; word-break: break-all; }
    #print-root .pt-ideas th { text-align: left; font-size: 6.8pt; letter-spacing: .14em; text-transform: uppercase; color: #8A8F99; padding: 0 8px 5px 0; }
    #print-root .pt-ideas td { padding: 6px 8px 6px 0; border-top: 1px solid #EEF0F3; font-size: 9pt; }
    #print-root .pt-ideas .pt-r { text-align: right; padding-right: 0; font-weight: 700; }
    #print-root .pt-paid { margin-top: 10px; border: 1px solid #E3E4E8; border-radius: 10px; border-collapse: separate; border-spacing: 0; overflow: hidden; }
    #print-root .pt-paid td { padding: 7px 12px; border-top: 1px solid #EEF0F3; }
    #print-root .pt-paid tr:first-child td { border-top: 0; }
    #print-root .pt-paid .pt-r { text-align: right; font-weight: 600; }
    #print-root .pt-paid .pt-tot td { font-weight: 700; font-size: 11.5pt; background: #F6F7F9; }
    #print-root .pt-paid .pt-more td { color: #6B707A; }
    #print-root .pt-chk { padding: 3px 0; font-size: 9.5pt; break-inside: avoid; }
    #print-root .pt-box { display: inline-block; width: 12px; height: 12px; border: 1.3px solid #8A8F99; border-radius: 3px; margin-right: 8px; vertical-align: -2px; text-align: center; font-size: 8pt; line-height: 10px; color: #fff; }
    #print-root .pt-box.pt-on { background: #14161B; border-color: #14161B; }
    #print-root .pt-notes { font-size: 9.5pt; white-space: pre-wrap; }
    #print-root .pt-foot { margin-top: 20px; padding-top: 8px; border-top: 1px solid #E3E4E8; color: #8A8F99; font-size: 7.5pt; }
    #print-root .pt-foot td:last-child { text-align: right; letter-spacing: .24em; font-weight: 700; color: #14161B; white-space: nowrap; padding-left: 16px; }
  </style>
  <div class="pt-band"><table><tr>
    <td><div class="pt-eyebrow">Trip itinerary</div>
      <h1>${e(a?.dep || '')}<i>→</i>${e(z?.arr || '')}</h1>
      <div class="pt-sub">${e(city(a?.dep) || a?.dep)} to ${e(city(z?.arr) || z?.arr)} · ${e(a ? fmtDay(a.date) : '')}${z?.arrDate && z.arrDate !== a?.date ? ` – ${e(fmtDay(z.arrDate))}` : ''}</div></td>
    <td class="pt-made"><b>WAYPOINT</b>Made ${e(made)}</td>
  </tr></table></div>
  <table class="pt-sum"><tr>
    <td><span class="pt-lab">First choice</span><b>${e(first.map(x => x.flight).join(' + ') || '—')}</b><small>${a ? `${e(tm(a.time) || '')} from ${e(a.dep)}` : ''}</small></td>
    <td><span class="pt-lab">Backups</span><b>${plan.options.length - 1 || 'None'}</b><small>${plan.options.length === 2 ? 'other way there' : plan.options.length > 2 ? 'other ways there' : 'none saved'}</small></td>
    <td><span class="pt-lab">Stay</span><b>${e(chosen('hotel')?.name || '—')}</b><small>${chosen('car') ? e(chosen('car').name) : 'No car'}</small></td>
    <td><span class="pt-lab">Paid so far</span><b>${paid.paid ? e(money(paid.paid)) : '—'}</b><small>${paid.chosen ? `+ ${e(money(paid.chosen))} chosen` : `${picked.filter(x => x.status === 'booked').length} booked`}</small></td>
  </tr></table>
  <h2 class="pt-h">Flights</h2>
  ${plan.options.map(option).join('')}
  ${picked.length ? `<h2 class="pt-h">Reservations</h2>${picked.map(stayCard).join('')}` : ''}
  ${paid.empty ? '' : `<table class="pt-paid">${paid.parts.map(([k, v]) => `<tr><td>${e(STAY_TOTAL_NAME[k])}</td><td class="pt-r">${e(money(v))}</td></tr>`).join('')}<tr class="pt-tot"><td>Paid so far</td><td class="pt-r">${e(money(paid.paid))}</td></tr>${paid.chosen ? `<tr class="pt-more"><td>Chosen, not booked yet</td><td class="pt-r">${e(money(paid.chosen))}</td></tr><tr class="pt-tot"><td>All together</td><td class="pt-r">${e(money(paid.paid + paid.chosen))}</td></tr>` : ''}</table>`}
  ${ideas.length ? `<h2 class="pt-h">Other options compared</h2><table class="pt-ideas"><tr><th>Type</th><th>Option</th><th>Dates</th><th class="pt-r">Price</th></tr>${ideas.map(x => `<tr><td>${e(STAY_KIND[x.kind] || '')}</td><td><b>${e(x.name || '—')}</b></td><td>${e(x.from === x.to || x.kind === 'flight' ? fmtDay(x.from) : `${fmtDay(x.from)} – ${fmtDay(x.to)}`)}</td><td class="pt-r">${x.price != null ? e(money(x.price)) : '—'}</td></tr>`).join('')}</table>` : ''}
  ${checks.length ? `<h2 class="pt-h">Checklist</h2><table><tr><td style="width:50%">${checkCol(checks.slice(0, half))}</td><td>${checkCol(checks.slice(half))}</td></tr></table>` : ''}
  ${plan.notes ? `<h2 class="pt-h">Notes</h2><p class="pt-notes">${e(plan.notes)}</p>` : ''}
  <table class="pt-foot"><tr><td>Times are local to each airport. Standby travel can change at short notice: check live status and your employee travel site before you go. Live times and gates are as Waypoint last saw them when this was made.</td><td>WAYPOINT</td></tr></table>`;
  let root = document.getElementById('print-root');
  if (!root) { root = document.createElement('div'); root.id = 'print-root'; document.body.appendChild(root); }
  root.innerHTML = html;
  const H = document.documentElement;
  H.classList.add('printing-trip');
  // The page colour is set by several strong rules; paper is always white.
  H.style.setProperty('background', '#fff', 'important'); document.body.style.setProperty('background', '#fff', 'important');
  const done2 = () => { H.classList.remove('printing-trip'); H.style.removeProperty('background'); document.body.style.removeProperty('background'); root.innerHTML = ''; window.removeEventListener('afterprint', done2); };
  window.addEventListener('afterprint', done2);
  const title = document.title;
  document.title = `Waypoint ${a?.dep || ''}-${z?.arr || ''} ${a?.date || ''}`.trim(); // the PDF's file name
  setTimeout(() => { window.print(); document.title = title; }, 60);
}

/* ---------- family view of a shared plan ---------- */
// Hotel, rental car and paid flights saved on the trip in the iPhone app: booked and chosen ones first,
// other options people were comparing after.
const STAY_KIND = { hotel: 'Hotel', car: 'Rental car', flight: 'Paid flight' };
// What the trip's bookings add up to: booked (bought) ones by kind, plus chosen ones not booked yet.
const STAY_TOTAL_NAME = { hotel: 'Hotel', car: 'Rental car', flight: 'Flights' };
function stayTotals(stays) {
  const booked = (stays || []).filter(s => s.status === 'booked');
  const sum = l => l.reduce((n, s) => n + (Number(s.price) || 0), 0);
  const parts = ['hotel', 'car', 'flight'].map(k => [k, sum(booked.filter(s => s.kind === k))]).filter(([, v]) => v > 0);
  const paid = sum(booked), chosen = sum((stays || []).filter(s => s.status === 'chosen'));
  return { parts, paid, chosen, unpriced: booked.filter(s => s.price == null).length, empty: !paid && !chosen };
}
function StayTotal({ stays }) {
  const t = stayTotals(stays);
  if (t.empty) return null;
  const money = n => `$${Math.round(n).toLocaleString()}`;
  return (
    <div className="stay-total">
      <div className="stay-total-head"><span className="lbl">Paid so far</span><b>{money(t.paid)}</b></div>
      {(t.parts.length > 1 || (t.parts.length === 1 && t.chosen > 0)) ? t.parts.map(([k, v]) => (
        <div key={k} className="stay-total-row"><span>{STAY_TOTAL_NAME[k]}</span><b>{money(v)}</b></div>
      )) : t.parts.length === 1 && <div className="meta-line">{STAY_TOTAL_NAME[t.parts[0][0]]}</div>}
      {t.chosen > 0 && <div className="meta-line">Plus {money(t.chosen)} chosen but not booked yet: {money(t.paid + t.chosen)} in all.</div>}
      {t.unpriced > 0 && <div className="meta-line">{t.unpriced} booking{t.unpriced === 1 ? ' has' : 's have'} no price yet. Edit it to add the total.</div>}
    </div>
  );
}
function SharedStays({ stays }) {
  if (!stays.length) return null;
  const money = n => `$${Math.round(n).toLocaleString()}`;
  const when = s => (s.kind === 'flight' || s.from === s.to ? fmtDay(s.from) : `${fmtDay(s.from)} – ${fmtDay(s.to)}`);
  const main = stays.filter(s => s.status !== 'idea');
  const ideas = stays.filter(s => s.status === 'idea').sort((a, b) => (a.price ?? 1e9) - (b.price ?? 1e9));
  const card = s => (
    <div className="stay-card" key={`${s.kind}${s.name}${s.from}`}>
      <div className="stay-head">
        <span className="lbl">{STAY_KIND[s.kind]}</span>
        {s.status !== 'idea' && <span className={s.status === 'booked' ? 'tag ok' : 'tag'}>{s.status === 'booked' ? 'Booked' : 'Chosen'}</span>}
      </div>
      <b>{s.name || STAY_KIND[s.kind]}</b>
      <div className="meta-line">{when(s)}{s.price != null ? ` · ${money(s.price)}` : ''}</div>
      {s.address && <div className="meta-line">{s.address}</div>}
      {s.ref && <div className="meta-line">Booking reference: <b>{s.ref}</b></div>}
      {s.cancelBy && <div className="meta-line">Free cancellation until {fmtDay(s.cancelBy)}</div>}
      {s.note && <p className="request-note">{s.note}</p>}
      {s.link && <a className="link no-print" href={s.link} target="_blank" rel="noopener">Open booking page</a>}
    </div>
  );
  return (
    <section className="panel shared-stays">
      <h2>Hotel, car and flights</h2>
      {main.length ? main.map(card) : <p className="meta-line">Nothing chosen or booked yet.</p>}
      <StayTotal stays={stays} />
      {ideas.length > 0 && (
        <details>
          <summary>Other options being compared ({ideas.length})</summary>
          {ideas.map(card)}
        </details>
      )}
    </section>
  );
}

function SharedView({ id }) {
  const [state, setState] = useState({ status: 'loading' });
  useEffect(() => { window.hideSplash?.(); }, []);
  useEffect(() => {
    fetch(`/api/share/${encodeURIComponent(id)}`).then(async r => {
      const d = await r.json();
      if (!r.ok) throw new Error(d.error || 'Not found');
      setState({ status: 'done', data: d });
    }).catch(e => setState({ status: 'error', message: e.message }));
  }, [id]);
  const plans = state.data ? [{ key: id, title: state.data.plan.title, options: state.data.plan.options }] : [];
  return (
    <div className="app">
      <header className="hero"><div className="hero-title"><h1>Waypoint</h1><p>Shared trip</p></div></header>
      <main className="stage">
        {state.status === 'loading' && <Loading text="Loading trip…" />}
        {state.status === 'error' && <div className="error">{state.message}</div>}
        {state.status === 'done' && (
          <>
            <p className="meta-line">Updated {new Date(state.data.updated).toLocaleString()}. Plan A is the first choice; B and C are backups.</p>
            <div className="actions no-print">
              <button type="button" className="secondary" onClick={() => printTrip({ ...state.data.plan, key: id })}>Save as PDF</button>
            </div>
            <p className="hint no-print">Save as PDF opens the print screen: choose Save to Files (iPhone: pinch out on the preview, then Share → Save to Files) to keep a copy offline.</p>
            <PlanTab settings={{ minConnect: 45 }} plans={plans} setPlans={() => {}} marks={{}} onLoads={() => {}} readOnly shareId={id} />
            <SharedStays stays={state.data.plan.stays || []} />
            {!state.data.liveAvailable && <p className="hint">Live status isn't set up for shared links on this server.</p>}
          </>
        )}
      </main>
    </div>
  );
}

/* ---------- settings ---------- */
function NumberField({ label, value, min, max, hint, onChange }) {
  return (
    <label className="field">
      <span>{label}</span>
      <input type="number" inputMode="numeric" min={min} max={max} value={value}
        onChange={e => onChange(e.target.value === '' ? '' : Number(e.target.value))}
        onBlur={e => {
          const n = Number(e.target.value);
          onChange(Number.isFinite(n) && e.target.value !== '' ? Math.min(max, Math.max(min, Math.round(n))) : min);
        }} />
      {hint && <span className="hint">{hint}</span>}
    </label>
  );
}

// "This plan used 9 Claude credits. 41 of 50 left this month (more on November 1)."
const fmtRefill = d => (d ? new Date(`${d}T12:00:00Z`).toLocaleDateString('en-US', { month: 'long', day: 'numeric', timeZone: 'UTC' }) : 'the 1st');
function creditLine(c) {
  if (!c) return '';
  const used = c.spent ? `This plan used ${c.spent} Claude credit${c.spent === 1 ? '' : 's'}. ` : '';
  if (c.unlimited) return c.spent ? `${used}(No monthly limit set for the admin.)` : '';
  if (!c.spent) return '';
  return `${used}${c.left} of ${c.limit} left this month${c.left ? '' : ', so the next plans use the built-in guide'} (more on ${fmtRefill(c.resets)}).`;
}

// Live counts on the Settings screen: re-read every 20 seconds while it's open and visible, and straight away
// when the page comes back. These read Waypoint's own counters only; they never use a flight-data lookup.
function useLiveJSON(url, active, every = 20000) {
  const [d, setD] = useState(null);
  const load = React.useCallback(() => fetch(url).then(r => (r.ok ? r.json() : null)).then(v => { if (v) setD(v); }).catch(() => {}), [url]);
  useEffect(() => {
    if (!active) return undefined;
    load();
    const id = setInterval(() => { if (document.visibilityState === 'visible') load(); }, every);
    const back = () => { if (document.visibilityState === 'visible') load(); };
    document.addEventListener('visibilitychange', back);
    return () => { clearInterval(id); document.removeEventListener('visibilitychange', back); };
  }, [active, load]);
  return [d, setD, load];
}
// "renews in 5h 12m · 4:00 PM" / "renews in 14 days · Dec 1", counting down on the phone's clock.
function renewsText(ms) {
  if (!Number.isFinite(ms)) return '';
  const left = Math.max(0, ms - Date.now());
  const min = Math.ceil(left / 60000);
  const span = fmtSpan(min);
  const d = new Date(ms);
  const when = left < 20 * 3600e3
    ? d.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit', hour12: !window.__wp24 })
    : d.toLocaleDateString([], { weekday: left < 6 * 86400e3 ? 'short' : undefined, month: 'short', day: 'numeric' }) + ', ' + d.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit', hour12: !window.__wp24 });
  return `renews in ${span} (${when})`;
}

function ClaudeCredits({ active }) {
  const [c] = useLiveJSON('/api/credits', active, 30000);
  useLiveClock();
  if (!c || !c.claude) return null;
  const pct = c.unlimited || !c.limit ? 0 : Math.min(100, Math.round(c.used / c.limit * 100));
  return (
    <section className="panel">
      <h2>Claude credits</h2>
      <p>Ask Waypoint can plan trips with Claude. Each plan uses a few credits (1 credit is about 1 cent). When they run out, trip ideas come from Waypoint's built-in guide until they refill.</p>
      {c.unlimited ? <p className="meta-line">Admin: no limit set (change it under API keys). Used {c.used} credits in {c.plans} plan{c.plans === 1 ? '' : 's'} this month.</p> : (
        <>
          <div className="credit-bar" aria-hidden="true"><span style={{ width: `${pct}%` }} /></div>
          <p className="meta-line">{c.admin ? 'Your admin limit: ' : ''}<b>{c.left} of {c.limit}</b> left this month · {c.plans} plan{c.plans === 1 ? '' : 's'} so far · {renewsText(Date.parse(c.resets + 'T00:00:00Z'))}</p>
        </>
      )}
    </section>
  );
}

function AdminCredits() {
  const [n, setN] = useState('');
  const [mine, setMine] = useState('');
  const [msg, setMsg] = useState('');
  useEffect(() => {
    fetch('/api/admin/keys').then(r => r.json()).then(d => {
      setN(String(d.credits?.monthly ?? ''));
      setMine(d.credits?.admin == null ? '' : String(d.credits.admin));
    }).catch(() => {});
  }, []);
  const save = async (patch, done) => {
    try {
      const d = await postJSON('/api/admin/credits', patch, 'PUT');
      setN(String(d.monthly)); setMine(d.admin == null ? '' : String(d.admin));
      setMsg(done(d));
    } catch (e) { setMsg(e.message); }
  };
  return (
    <div className="key-block">
      <span className="lbl">Claude credits per person, each month</span>
      <div className="key-row">
        <input type="number" inputMode="numeric" min="0" max="100000" value={n} onChange={e => setN(e.target.value)} aria-label="Claude credits per person each month" />
        <button type="button" className="secondary" disabled={n === ''}
          onClick={() => save({ monthly: Number(n) }, d => `Saved. Everyone gets ${d.monthly} credits a month.`)}>Save</button>
      </div>
      <p className="hint">1 credit = 1 cent of Claude cost; a plan usually uses 8–15. 50 credits ≈ 4–6 plans, so 100 people cost at most about $50 a month. 0 turns Claude off for everyone else.</p>
      <span className="lbl">Your own limit (admin), each month</span>
      <div className="key-row">
        <input type="number" inputMode="numeric" min="0" max="100000" value={mine} placeholder="No limit" onChange={e => setMine(e.target.value)} aria-label="Admin Claude credits each month" />
        <button type="button" className="secondary"
          onClick={() => save({ admin: mine === '' ? '' : Number(mine) }, d => (d.admin == null ? 'Saved. You have no limit.' : `Saved. Your limit is ${d.admin} credits a month.`))}>Save</button>
      </div>
      <p className="hint">Only you can see or change this. Leave it blank for no limit.</p>
      {msg && <p className="meta-line">{msg}</p>}
    </div>
  );
}

// Flight data limits: the admin sees each service's monthly use and sets the limits
// (monthly per service, daily live lookups per person); everyone else sees their lookups today.
function FlightDataLimits({ admin, active, usage }) {
  const [q, setQ] = useLiveJSON('/api/quota', active);
  const [draft, setDraft] = useState({});
  const [msg, setMsg] = useState('');
  useLiveClock();
  if (!q) return null;
  if (!admin) {
    if (!q.daily) return null;
    return (
      <section className="panel">
        <h2>Flight lookups today</h2>
        <div className="credit-bar" aria-hidden="true"><span style={{ width: `${Math.min(100, Math.round(q.daily.used / Math.max(1, q.daily.limit) * 100))}%` }} /></div>
        <p className="meta-line live-count"><span className="live-dot" aria-hidden="true" /><b>{Math.max(0, q.daily.limit - q.daily.used)} of {q.daily.limit}</b> live lookups left today · {renewsText(q.resets?.day)}</p>
        <p className="hint">Searches, flight status and departure boards that need fresh data use one each. Results someone already looked up recently are free. This count updates by itself.</p>
      </section>
    );
  }
  const val = k => (draft[k] ?? String(q.settings[k]));
  const save = async () => {
    setMsg('');
    try {
      const body = Object.fromEntries(Object.entries(draft).map(([k, v]) => [k, Number(v)]));
      const d = await postJSON('/api/admin/quota', body, 'PUT');
      setQ(d); setDraft({}); setMsg('Saved.');
    } catch (e) { setMsg(e.message); }
  };
  const changed = Object.keys(draft).some(k => draft[k] !== String(q.settings[k]));
  return (
    <section className="panel">
      <h2>Flight data limits</h2>
      <p className="meta-line live-count"><span className="live-dot" aria-hidden="true" />Live: updates every 20 seconds while this screen is open.{q.daily ? ` Everyone else's daily lookups ${renewsText(q.resets?.day)}.` : ''}</p>
      <p>Live lookups pause when a service reaches its monthly limit, until the 1st; saved results keep working. Your bell gets a note at 70%, 90% and 100%. Set each limit to your plan's size, or 0 for no limit.</p>
      {(q.services || []).map(sv => {
        const pct = sv.limit ? Math.min(100, Math.round(sv.used / sv.limit * 100)) : 0;
        return (
          <div className="key-block" key={sv.id}>
            <span className="lbl">{sv.name} this month</span>
            {sv.limit > 0 && <div className="credit-bar" aria-hidden="true"><span style={{ width: `${pct}%`, background: pct >= 90 ? 'var(--bad)' : pct >= 70 ? 'var(--warn)' : undefined }} /></div>}
            {sv.noKey
              ? <p className="meta-line">No key added yet. Limit when it's added: {sv.limit ? sv.limit.toLocaleString() : 'none'}</p>
              : <p className="meta-line live-count"><span className="live-dot" aria-hidden="true" />{sv.limit
                ? <><b>{Math.max(0, sv.limit - sv.used).toLocaleString()} left</b> of {sv.limit.toLocaleString()} ({sv.used.toLocaleString()} used, {pct}%){sv.used >= sv.limit ? ': paused' : ''} · {renewsText(q.resets?.month)}</>
                : <><b>{sv.used.toLocaleString()}</b> used (no limit set) · count {renewsText(q.resets?.month)}</>}</p>}
            {sv.id === 'fa' && <p className="hint">FlightAware has no spending limit of its own, so this is the safety limit: Waypoint stops using it here and switches to the other services until the 1st. Keep it under $5 of lookups (its free amount each month): $4.50 ÷ the price of one "flights by ident" lookup on FlightAware's fee list.</p>}
            <div className="key-row">
              <input type="number" inputMode="numeric" min="0" value={val(sv.id)} aria-label={`${sv.name} monthly limit`}
                onChange={e => setDraft({ ...draft, [sv.id]: e.target.value })} />
              <button type="button" className="secondary" disabled={!sv.used} onClick={async () => {
                if (!await askConfirm(`Reset ${sv.name}'s count for this month to 0? Do this when the key's allowance really is fresh (a new key is counted separately anyway). If the real allowance is used up, the service will refuse lookups even after a reset.`)) return;
                setMsg('');
                try { setQ(await postJSON('/api/admin/quota/reset', { service: sv.id })); setMsg(`${sv.name} count reset to 0.`); } catch (e) { setMsg(e.message); }
              }}>Reset count</button>
            </div>
          </div>
        );
      })}
      {!(q.services || []).length && <p className="meta-line">No flight data keys are set yet.</p>}
      <div className="key-block">
        <span className="lbl">Live lookups per person, each day</span>
        <div className="key-row">
          <input type="number" inputMode="numeric" min="0" value={val('daily')} aria-label="Live lookups per person each day"
            onChange={e => setDraft({ ...draft, daily: e.target.value })} />
        </div>
        <p className="hint">A search, flight status or departure board that needs fresh data uses one; results already saved are free. Past the limit, that person sees saved results only until tomorrow. You have no daily limit. 0 turns it off.</p>
      </div>
      <div className="actions"><button type="button" className="secondary" disabled={!changed} onClick={save}>Save limits</button></div>
      {msg && <p className="meta-line">{msg}</p>}
      <p className="hint">
        These are Waypoint's own counts; they restart on the 1st (UTC). A provider's own plan may renew on a different day (often the day you signed up), so check its dashboard if the two disagree.
        Counted for each key separately: saving a new key in API keys starts its count at 0.{usage?.sharedCache === false ? ' Counts restart when the server restarts.' : ''} AeroDataBox counts some requests
        as more than one unit, so if you're unsure set its limit a bit under your plan's units and check your RapidAPI dashboard.
      </p>
    </section>
  );
}

// No signal: say so once at the top; saved trips, My flights and the map still work.
function OfflineBanner() {
  const [off, setOff] = useState(!navigator.onLine);
  useEffect(() => {
    const on = () => setOff(false), offf = () => setOff(true);
    window.addEventListener('online', on); window.addEventListener('offline', offf);
    return () => { window.removeEventListener('online', on); window.removeEventListener('offline', offf); };
  }, []);
  if (!off) return null;
  return <div className="notice offline-note" role="status">You're offline. Your trips, gates and My flights are saved on this phone; live times update when you're back online.</div>;
}

// Shown at the top of every tab: paused flight data (everyone), or the admin's 70%+ warning.
function QuotaBanner({ admin, onSettings }) {
  const [q, setQ] = useState(null);
  const [hide, setHide] = useState('');
  useEffect(() => {
    let alive = true;
    const load = () => fetch('/api/quota').then(r => r.json()).then(d => { if (alive) setQ(d); }).catch(() => {});
    load();
    const t = setInterval(load, 10 * 60e3);
    window.addEventListener('wp-quota', load);
    return () => { alive = false; clearInterval(t); window.removeEventListener('wp-quota', load); };
  }, []);
  if (!q) return null;
  let text = '', tone = 'notice';
  if (q.paused?.length && q.backups?.length) {
    text = `${q.paused.join(' and ')} ${q.paused.length > 1 ? 'are' : 'is'} used up until ${q.refill}, so Waypoint is using ${q.backups.join(' and ')} instead. A few details (like gates on route searches) may be missing.`;
  } else if (q.paused?.length) {
    text = `Live flight lookups are paused until ${q.refill}: this month's flight data is used up. Saved results, your flights on Home and everything else still work.`;
    tone = 'notice bad';
  } else if (admin) {
    const hot = (q.services || []).filter(s => s.limit && s.used >= s.limit * 0.7);
    if (hot.length) text = hot.map(s => `${s.name}: ${Math.round(s.used / s.limit * 100)}% of this month's limit used.`).join(' ');
  }
  if (!text || hide === text) return null;
  return (
    <div className={tone} role="status">
      {text}{' '}
      <span className="banner-links">
        {admin && <button type="button" className="link" onClick={onSettings}>Flight data limits</button>}
        <button type="button" className="link" onClick={() => setHide(text)}>Hide</button>
      </span>
    </div>
  );
}

// First open in Safari on iPhone (not from the Home Screen): how to add Waypoint as an app.
const A2HS_KEY = 'wp.a2hs';
// Inside the iPhone app (ios/: a WKWebView that adds "WaypointApp/" to its user agent) the native app
// has its own tab bar, maps, alerts and Live Activities, so the web tab bar and Home Screen guide hide.
const IN_APP = typeof navigator !== 'undefined' && /WaypointApp\//.test(navigator.userAgent);
// Ask Waypoint opened from the iPhone app (?ask=1 in its chat sheet): closing it, or going to a screen or flight,
// closes the app's sheet and opens the app's own native screen instead of the website's.
const ASK_SHEET = IN_APP && typeof location !== 'undefined' && new URLSearchParams(location.search).has('ask');
function askInApp(url) {
  if (!ASK_SHEET) return false;
  try { window.webkit?.messageHandlers?.wp?.postMessage({ closeAsk: true, open: url || '' }); return true; } catch { return false; }
}
if (IN_APP) {
  document.documentElement.classList.add('in-app');
  try {
    const mv = new URLSearchParams(location.search).get('mapview');
    const cur = JSON.parse(localStorage.getItem(STATE_KEY + 'map.view') || 'null');
    if (mv === 'explore' || mv === 'trips') localStorage.setItem(STATE_KEY + 'map.view', JSON.stringify(mv));
    else if (!cur || cur === 'mine') localStorage.setItem(STATE_KEY + 'map.view', JSON.stringify('explore'));
  } catch {}
}
const isStandalone = () => IN_APP || window.navigator.standalone === true || Boolean(window.matchMedia?.('(display-mode: standalone)').matches);
const isIOS = () => /iPhone|iPad|iPod/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
function HomeScreenGuide({ open, onClose }) {
  const [android, setAndroid] = useState(null);
  useEscape(onClose, open);
  useEffect(() => {
    const h = e => { e.preventDefault(); setAndroid(e); };
    window.addEventListener('beforeinstallprompt', h);
    return () => window.removeEventListener('beforeinstallprompt', h);
  }, []);
  if (!open) return null;
  const ios = isIOS();
  const chrome = /CriOS/.test(navigator.userAgent);
  // Safari 26 and later (iOS 26/27) hide Share behind the menu button in the address bar. The UA's iOS
  // number is frozen, so go by Safari's own version; unknown counts as new.
  const safariVer = Number((/Version\/(\d+)/.exec(navigator.userAgent) || [])[1]) || 99;
  const newSafari = !chrome && safariVer >= 26;
  const shareIco = <span className="a2hs-ico" aria-hidden="true"><svg viewBox="0 0 24 24" width="18" height="18"><path fill="currentColor" d="M12 2.5l4.2 4.2-1.4 1.4L13 6.3V15h-2V6.3L9.2 8.1 7.8 6.7 12 2.5zM5 10h3v2H6v8h12v-8h-2v-2h3a1 1 0 011 1v10a1 1 0 01-1 1H5a1 1 0 01-1-1V11a1 1 0 011-1z"/></svg></span>;
  const menuIco = <span className="a2hs-ico" aria-hidden="true"><svg viewBox="0 0 24 24" width="18" height="18"><path fill="currentColor" d="M4 6h16v2H4zM4 11h16v2H4zM4 16h16v2H4z"/></svg></span>;
  return (
    <div className="sheet-wrap" role="dialog" aria-modal="true" aria-label="Add Waypoint to your Home Screen" onClick={e => e.target === e.currentTarget && onClose()}>
      <div className="sheet a2hs">
        <div className="sheet-head">
          <h2>Add Waypoint to your Home Screen</h2>
          <button type="button" className="link" onClick={onClose}>Close</button>
        </div>
        <p>It opens full screen like an app, with its own icon, and it's needed for phone alerts on iPhone.</p>
        {isStandalone() ? <p className="meta-line">You're already using Waypoint from your Home Screen.</p> : ios && newSafari ? (
          <ol className="a2hs-steps">
            <li><span className="a2hs-n">1</span><span>Tap the <b>menu button</b> {menuIco} at the left of the address bar at the bottom of Safari (on some layouts it's <b>•••</b> at the right). If you don't see the bar, scroll up a little.</span></li>
            <li><span className="a2hs-n">2</span><span>Tap <b>Share</b> {shareIco}.</span></li>
            <li><span className="a2hs-n">3</span><span>Tap <b>Add to Home Screen</b> <span className="a2hs-ico" aria-hidden="true">⊞</span>. If you don't see it, tap <b>View More</b> or scroll down the list.</span></li>
            <li><span className="a2hs-n">4</span><span>Leave <b>Open as Web App</b> turned on, then tap <b>Add</b>.</span></li>
            <li><span className="a2hs-n">5</span><span>Open Waypoint from the new icon on your Home Screen. You'll stay signed in.</span></li>
          </ol>
        ) : ios ? (
          <ol className="a2hs-steps">
            <li><span className="a2hs-n">1</span><span>Tap the <b>Share</b> button {chrome ? 'at the top right, next to the address' : 'at the bottom of Safari'} {shareIco} (a square with an arrow pointing up). {chrome ? '' : 'If you don’t see the bar, scroll up a little or tap the bottom of the screen.'}</span></li>
            <li><span className="a2hs-n">2</span><span>Scroll down the list and tap <b>Add to Home Screen</b> <span className="a2hs-ico" aria-hidden="true">⊞</span>. If it's not there, tap <b>Edit Actions</b> at the bottom to add it.</span></li>
            <li><span className="a2hs-n">3</span><span>Turn on <b>Open as Web App</b> if you see it, then tap <b>Add</b> at the top right.</span></li>
            <li><span className="a2hs-n">4</span><span>Open Waypoint from the new icon on your Home Screen. You'll stay signed in.</span></li>
          </ol>
        ) : android ? (
          <div className="actions">
            <button type="button" onClick={async () => { android.prompt(); try { await android.userChoice; } catch {} setAndroid(null); onClose(); }}>Install Waypoint</button>
          </div>
        ) : (
          <ol className="a2hs-steps">
            <li><span className="a2hs-n">1</span><span>Open the browser menu (⋮ or the Share button).</span></li>
            <li><span className="a2hs-n">2</span><span>Tap <b>Add to Home Screen</b> or <b>Install app</b>.</span></li>
          </ol>
        )}
        <p className="hint">You can open this guide again any time from Settings → Add to Home Screen.</p>
      </div>
    </div>
  );
}

/* ---------- Help: articles to search (lib/help.js), and support conversations (lib/support.js) ---------- */
let helpCache = null;
// The articles, fetched once per open (the landing page asks for the short public list).
function useHelp(publicOnly = false) {
  const [d, setD] = useState(() => (!publicOnly && helpCache) || null);
  useEffect(() => {
    if (!publicOnly && helpCache) return;
    fetch(`/api/help${publicOnly ? '?public=1' : ''}`).then(r => r.json())
      .then(x => { if (!publicOnly) helpCache = x; setD(x); })
      .catch(() => setD({ sections: [], articles: [], error: true }));
  }, []);
  return d;
}
const helpNorm = s => String(s || '').toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '').replace(/\*\*/g, '');
const HELP_STOP = new Set(['the', 'a', 'an', 'to', 'of', 'and', 'or', 'in', 'on', 'for', 'is', 'it', 'my', 'i', 'how', 'do', 'does', 'can',
  'what', 'where', 'why', 'when', 'with', 'you', 'your', 'me', 'at', 'be', 'are', 'there', 'get', 'use', 'from', 'this', 'that']);
// Words in the title count most, then the keywords, the section and the text. Every word has to match somewhere;
// when no article has them all, the ones matching some come back instead. "alerts" also finds "alert".
// A question that is an article's title finds it first. "my flights", "get me home" and "at the airport" lose their
// small words above, so "my flights" put My flights fifth. Same rule in the app (HelpStore.titleBonus).
const helpPhrase = s => helpNorm(s).replace(/[^a-z0-9]+/g, ' ').trim();
function helpTitleBonus(title, words, phrase) {
  const t = helpPhrase(String(title).replace(/\([^)]*\)/g, ' '));
  if (t.split(' ').filter(w => w.length > 1 && !HELP_STOP.has(w)).join(' ') === words.join(' ')) return 15;
  if (!phrase.includes(' ') || !` ${t} `.includes(` ${phrase} `)) return 0;
  return t === phrase || t.startsWith(`${phrase} `) ? 12 : 6;
}
function searchHelp(help, q) {
  const words = helpNorm(q).split(/[^a-z0-9]+/).filter(w => w.length > 1 && !HELP_STOP.has(w));
  if (!help || !words.length) return [];
  const phrase = helpPhrase(q);
  const secTitle = Object.fromEntries(help.sections.map(s => [s.id, helpNorm(s.title)]));
  const scored = help.articles.map(a => {
    const fields = [[helpNorm(a.title), 8, 5], [helpNorm(a.keywords), 5, 3], [secTitle[a.section] || '', 2, 2], [helpNorm(a.body), 2, 1]];
    let score = 0, hits = 0;
    for (const w of words) {
      const forms = w.length > 3 && w.endsWith('s') ? [w, w.slice(0, -1)] : [w];
      let s = 0;
      for (const [text, start, inside] of fields) {
        if (forms.some(f => new RegExp(`(^|[^a-z0-9])${f}`).test(text))) s += start;
        else if (forms.some(f => text.includes(f))) s += inside;
      }
      if (s) hits++;
      score += s;
    }
    if (score) score += helpTitleBonus(a.title, words, phrase);
    return { a, score, all: hits === words.length };
  }).filter(x => x.score > 0);
  const full = scored.filter(x => x.all);
  return (full.length ? full : scored).sort((x, y) => y.score - x.score).slice(0, 25).map(x => x.a);
}
// A short bit of the text around the first word searched for.
function helpSnippet(body, q) {
  const plain = String(body).replace(/\*\*/g, '').replace(/^- /gm, '').replace(/\s+/g, ' ').trim();
  const words = helpNorm(q).split(/[^a-z0-9]+/).filter(w => w.length > 2 && !HELP_STOP.has(w));
  const low = helpNorm(plain);
  const at = words.map(w => low.indexOf(w)).filter(i => i >= 0).sort((x, y) => x - y)[0];
  if (at == null) return plain.slice(0, 130) + (plain.length > 130 ? '…' : '');
  const from = Math.max(0, at - 50);
  return `${from ? '…' : ''}${plain.slice(from, from + 140)}${from + 140 < plain.length ? '…' : ''}`;
}
// Article text: paragraphs, "- " lists and **bold**.
function HelpText({ text }) {
  const inline = s => s.split(/\*\*(.+?)\*\*/g).map((part, i) => (i % 2 ? <b key={i}>{part}</b> : part));
  const out = [];
  String(text).split(/\n\s*\n/).forEach((block, bi) => {
    let list = null;
    block.split('\n').forEach((line, li) => {
      if (/^- /.test(line)) {
        if (!list) { list = []; out.push(<ul key={`${bi}-${li}`}>{list}</ul>); }
        list.push(<li key={li}>{inline(line.slice(2))}</li>);
      } else if (line.trim()) {
        list = null;
        out.push(<p key={`${bi}-${li}`}>{inline(line)}</p>);
      }
    });
  });
  return <div className="help-text">{out}</div>;
}

const SUPPORT_STATUS = { open: 'Waiting for an answer', answered: 'Answered', done: 'Done' };
const msgTime = at => {
  const d = new Date(at);
  const same = d.toDateString() === new Date().toDateString();
  return `${same ? 'Today' : d.toLocaleDateString(undefined, { month: 'short', day: 'numeric' })}, ${tm(`${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`)}`;
};
// One conversation as message bubbles: theirs on one side, Waypoint support on the other.
function SupportMessages({ messages, mine = 'user', names }) {
  const end = React.useRef(null);
  useEffect(() => { end.current?.scrollIntoView({ block: 'nearest' }); }, [messages.length]);
  return (
    <div className="sp-msgs">
      {messages.map((m, i) => (
        <div key={i} className={`sp-msg ${m.from === mine ? 'me' : 'them'}`}>
          <small>{names[m.from]} · {msgTime(m.at)}{m.emailed === true ? ' · emailed' : m.emailed === false ? ' · email not sent' : ''}</small>
          <p>{m.text}</p>
        </div>
      ))}
      <div ref={end} />
    </div>
  );
}
function ReplyBox({ placeholder, button, onSend, autoFocus }) {
  const [text, setText] = useState('');
  const [st, setSt] = useState({ busy: false, error: '' });
  const send = async e => {
    e.preventDefault();
    if (!text.trim()) return;
    setSt({ busy: true, error: '' });
    try { await onSend(text); setText(''); setSt({ busy: false, error: '' }); }
    catch (err) { setSt({ busy: false, error: err.message }); }
  };
  return (
    <form className="sp-reply" onSubmit={send}>
      <textarea rows={3} maxLength={2000} value={text} placeholder={placeholder} autoFocus={autoFocus} onChange={e => setText(e.target.value)} />
      {st.error && <p className="warn-text" role="alert">{st.error}</p>}
      <button type="submit" className="primary" disabled={st.busy || !text.trim()}>{st.busy ? 'Sending…' : button}</button>
    </form>
  );
}

// Contact support: your conversations with the admin, a new message, and each conversation's messages.
function SupportPanel({ open, setOpen, page }) {
  const [threads, setThreads] = useState(null);
  const load = () => fetch('/api/support').then(r => (r.ok ? r.json() : null)).then(d => d && setThreads(d.threads)).catch(() => setThreads(t => t || []));
  useEffect(() => {
    load();
    // An answer can arrive while this is open.
    const t = setInterval(() => document.visibilityState === 'visible' && load(), 30e3);
    return () => clearInterval(t);
  }, []);
  const thread = threads && open && open !== 'new' ? threads.find(t => t.id === open) : null;
  useEffect(() => {
    if (thread && thread.unread) postJSON(`/api/support/${thread.id}/read`).then(() => setThreads(ts => ts.map(t => (t.id === thread.id ? { ...t, unread: false } : t)))).catch(() => {});
  }, [thread?.id, thread?.unread]);
  const names = { user: 'You', admin: 'Waypoint support' };
  if (open === 'new') {
    return (
      <section className="panel sp-panel">
        <h2>New message</h2>
        <p className="meta-line">Ask anything, or tell us what went wrong. The admin answers here, and you get a notification.</p>
        <ReplyBox placeholder="What do you need help with?" button="Send" autoFocus onSend={async text => {
          const d = await postJSON('/api/support', { text, page, version: APP_VERSION, device: deviceInfo(), src: IN_APP ? 'app' : 'web' });
          setThreads(d.threads);
          setOpen(d.thread.id);
        }} />
        <p className="hint">Sent with your name and email, the app version and your device type, so the admin can answer and find problems.</p>
      </section>
    );
  }
  if (thread) {
    return (
      <section className="panel sp-panel">
        <div className="sp-head"><h2>Support</h2><span className={`sp-status s-${thread.status}`}>{SUPPORT_STATUS[thread.status]}</span></div>
        <SupportMessages messages={thread.messages} names={names} />
        <ReplyBox placeholder="Write a reply…" button="Send" onSend={async text => {
          const d = await postJSON(`/api/support/${thread.id}`, { text });
          setThreads(ts => [d.thread, ...ts.filter(t => t.id !== d.thread.id)]);
        }} />
      </section>
    );
  }
  return (
    <section className="panel sp-panel" id="support">
      <h2>Contact support</h2>
      <p>Questions, problems or something you can't find? Write to the admin; the answer comes back here and in your bell.</p>
      <button type="button" className="primary" onClick={() => setOpen('new')}>New message</button>
      {threads == null ? <Loading text="Loading your messages…" /> : threads.length > 0 && (
        <ul className="sp-list">
          {threads.map(t => (
            <li key={t.id}>
              <button type="button" className={`sp-row${t.unread ? ' unread' : ''}`} onClick={() => setOpen(t.id)}>
                <span className="sp-row-main">
                  <b>{t.messages[0].text.slice(0, 60)}{t.messages[0].text.length > 60 ? '…' : ''}</b>
                  <small>{SUPPORT_STATUS[t.status]} · {timeAgo(t.updated)}{t.unread ? ' · New answer' : ''}</small>
                </span>
                <span className="seg-chev" aria-hidden="true">›</span>
              </button>
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}

// The Help screen: search, every article by section, and Contact support.
function HelpTab({ active, request, onGo, onBack }) {
  const help = useHelp();
  const [q, setQ] = useState('');
  const [article, setArticle] = useState(null);
  const [support, setSupport] = useState(null); // conversation id, 'new', or null for the list
  const [showSupport, setShowSupport] = useState(false);
  // Opened from a link: a support answer ('/?support=<id>'), a new message, or an article.
  useEffect(() => {
    if (!request) return;
    if (request.support) { setShowSupport(true); setSupport(request.support === 'list' ? null : request.support); setArticle(null); }
    else if (request.article) { setArticle(request.article); setShowSupport(false); }
    else if (request.q) { setQ(request.q); setArticle(null); setShowSupport(false); }
    window.scrollTo(0, 0);
  }, [request?.n]);
  const results = useMemo(() => searchHelp(help, q), [help, q]);
  // Counted once someone stops typing (only that a search happened, never the words).
  useEffect(() => {
    if (q.trim().length < 3) return undefined;
    const t = setTimeout(() => track('help:search'), 1500);
    return () => clearTimeout(t);
  }, [q]);
  const byId = id => help?.articles.find(a => a.id === id);
  const open = id => { setArticle(id); setQ(''); window.scrollTo(0, 0); track('help:article'); };
  // One back button: a step back inside Help (an article or support → the list), else back to the last tab.
  const bar = (fn, label = 'All help') => (
    <div className="settings-bar">
      <button type="button" className="back-btn" onClick={fn}>‹ {label}</button>
    </div>
  );
  if (!help) return <>{bar(onBack, 'Back')}<Loading text="Loading help…" /></>;
  if (showSupport) {
    return (
      <>
        {support ? bar(() => { setSupport(null); window.scrollTo(0, 0); }, 'Messages')
          : bar(() => { setShowSupport(false); window.scrollTo(0, 0); })}
        <SupportPanel open={support} setOpen={setSupport} page="Help" />
      </>
    );
  }
  const a = article && byId(article);
  if (a) {
    const section = help.sections.find(s => s.id === a.section);
    return (
      <>
        {bar(() => { setArticle(null); window.scrollTo(0, 0); })}
        <article className="panel help-article">
          <span className="lbl">{section?.title}</span>
          <h2>{a.title}</h2>
          <HelpText text={a.body} />
          {a.go.length > 0 && (
            <div className="help-go">
              {a.go.map(([label, link]) => <button type="button" key={link} className="secondary" onClick={() => onGo(link)}>{label} ›</button>)}
            </div>
          )}
          {a.related.length > 0 && (
            <>
              <span className="lbl help-rel-h">Related</span>
              <ul className="help-list">
                {a.related.map(id => byId(id)).filter(Boolean).map(r => (
                  <li key={r.id}><button type="button" onClick={() => open(r.id)}>{r.title}<span className="seg-chev" aria-hidden="true">›</span></button></li>
                ))}
              </ul>
            </>
          )}
        </article>
        <div className="help-more">
          <span>Still stuck?</span>
          <button type="button" className="link" onClick={() => { setShowSupport(true); setSupport('new'); }}>Contact support</button>
        </div>
      </>
    );
  }
  return (
    <>
      {bar(onBack, 'Back')}
      <div className="help-search">
        <input type="search" value={q} onChange={e => setQ(e.target.value)} placeholder="Search help"
          aria-label="Search help" enterKeyHint="search" />
      </div>
      {q.trim() ? (
        <section className="panel">
          <h2>{results.length ? `${results.length} result${results.length === 1 ? '' : 's'}` : 'Nothing found'}</h2>
          {results.length === 0 && <p className="meta-line">Try other words, or ask the admin: Contact support is below.</p>}
          <ul className="help-list results">
            {results.map(r => (
              <li key={r.id}>
                <button type="button" onClick={() => open(r.id)}>
                  <span><b>{r.title}</b><small>{helpSnippet(r.body, q)}</small></span>
                  <span className="seg-chev" aria-hidden="true">›</span>
                </button>
              </li>
            ))}
          </ul>
        </section>
      ) : (
        <>
          <section className="panel help-contact">
            <div>
              <h2>Contact support</h2>
              <p>Can't find it here? Write to the admin and get an answer in Waypoint.</p>
            </div>
            <button type="button" className="secondary" onClick={() => { setShowSupport(true); setSupport(null); }}>Messages ›</button>
          </section>
          {help.sections.map(s => (
            <section className="panel help-section" key={s.id}>
              <h2>{s.title}</h2>
              <ul className="help-list">
                {help.articles.filter(x => x.section === s.id).map(x => (
                  <li key={x.id}><button type="button" onClick={() => open(x.id)}>{x.title}<span className="seg-chev" aria-hidden="true">›</span></button></li>
                ))}
              </ul>
            </section>
          ))}
        </>
      )}
    </>
  );
}

/* ---------- admin: support messages ---------- */
function AdminSupport({ active, focus }) {
  const [d, setD] = useState(null);
  const [filter, setFilter] = useState('todo');
  const [openId, setOpenId] = useState(null);
  const [msg, setMsg] = useState('');
  const load = () => fetch('/api/admin/support').then(r => r.json()).then(x => { if (x.threads) setD(x); }).catch(() => {});
  useEffect(() => { if (active) load(); }, [active]);
  // Opened from the bell: that conversation, open.
  useEffect(() => { if (focus?.id) { setOpenId(focus.id); setFilter('all'); load(); } }, [focus?.n]);
  const act = async (path, method = 'POST', body) => {
    setMsg('');
    try { const r = await postJSON(path, body, method); setD(x => ({ ...x, threads: r.threads })); if (r.note) setMsg(r.note); return r; }
    catch (e) { setMsg(e.message); throw e; }
  };
  const t = d?.threads.find(x => x.id === openId);
  useEffect(() => { if (t && t.adminUnread) act(`/api/admin/support/${t.id}/read`).catch(() => {}); }, [t?.id, t?.adminUnread]);
  if (!d) return <section className="panel" id="admin-support"><h2>Support messages</h2><Loading text="Loading…" /></section>;
  const todo = d.threads.filter(x => x.status === 'open');
  const shown = d.threads.filter(x => (filter === 'todo' ? x.status === 'open' : filter === 'answered' ? x.status === 'answered' : filter === 'done' ? x.status === 'done' : true));
  const who = x => x.name || x.email || 'Someone';
  const names = t ? { user: who(t), admin: 'You' } : {};
  return (
    <section className="panel" id="admin-support">
      <h2>Support messages{todo.length ? ` · ${todo.length} to answer` : ''}</h2>
      {!d.mail && <div className="notice">Email isn't set up, so people who wrote without signing in can't get your answers.</div>}
      {t ? (
        <div className="sp-admin-thread">
          <button type="button" className="link sp-back" onClick={() => setOpenId(null)}>‹ All messages</button>
          <div className="sp-head">
            <h3>{who(t)}</h3>
            <span className={`sp-status s-${t.status}`}>{SUPPORT_STATUS[t.status]}</span>
          </div>
          <p className="meta-line">{[t.signedIn ? t.email : `Not signed in · ${t.email}`, t.src === 'app' ? 'iPhone app' : t.src === 'landing' ? 'home page form' : 'website',
            t.page && `on ${t.page}`, t.version && `version ${t.version}`, t.device].filter(Boolean).join(' · ')}</p>
          <SupportMessages messages={t.messages} mine="admin" names={names} />
          <ReplyBox placeholder={t.signedIn ? 'Your answer (they get it in Waypoint)…' : `Your answer (emailed to ${t.email})…`} button="Send answer"
            onSend={text => act(`/api/admin/support/${t.id}`, 'POST', { text })} />
          <div className="stay-acts">
            {t.email && <a className="chip" href={`mailto:${t.email}?subject=${encodeURIComponent('Your message to Waypoint')}`}>Email instead</a>}
            <button type="button" className="chip" onClick={() => act(`/api/admin/support/${t.id}/done`, 'POST', { done: t.status !== 'done' }).catch(() => {})}>
              {t.status === 'done' ? 'Reopen' : 'Mark as done'}</button>
            <button type="button" className="chip danger-chip" onClick={async () => {
              if (await askConfirm(`Delete this conversation with ${who(t)}?`, { ok: 'Delete', danger: true })) { await act(`/api/admin/support/${t.id}`, 'DELETE').catch(() => {}); setOpenId(null); }
            }}>Delete</button>
          </div>
        </div>
      ) : (
        <>
          <div className="segmented sp-filter" role="tablist">
            {[['todo', `To answer${todo.length ? ` (${todo.length})` : ''}`], ['answered', 'Answered'], ['done', 'Done'], ['all', 'All']].map(([k, l]) => (
              <button type="button" key={k} role="tab" aria-selected={filter === k} onClick={() => setFilter(k)}>{l}</button>
            ))}
          </div>
          {shown.length === 0 ? <p className="meta-line">{filter === 'todo' ? 'Nothing waiting for an answer.' : 'None.'}</p> : (
            <ul className="sp-list">
              {shown.map(x => {
                const last = x.messages[x.messages.length - 1];
                return (
                  <li key={x.id}>
                    <button type="button" className={`sp-row${x.adminUnread ? ' unread' : ''}`} onClick={() => setOpenId(x.id)}>
                      <span className="sp-row-main">
                        <b>{who(x)}{!x.signedIn && <span className="tag">Not signed in</span>}</b>
                        <small>{last.from === 'admin' ? 'You: ' : ''}{last.text.slice(0, 90)}{last.text.length > 90 ? '…' : ''}</small>
                        <small>{SUPPORT_STATUS[x.status]} · {timeAgo(x.updated)}</small>
                      </span>
                      <span className="seg-chev" aria-hidden="true">›</span>
                    </button>
                  </li>
                );
              })}
            </ul>
          )}
        </>
      )}
      {msg && <p className="warn-text">{msg}</p>}
      <p className="hint">People write from Help → Contact support, or from the form on the home page without signing in (those answers are emailed).</p>
    </section>
  );
}

/* ---------- beta: label, welcome, feedback and survey (server: lib/beta.js) ---------- */
// The admin's switches (Settings → Beta): the BETA label and one-time welcome, and whether the survey is open.
// Checked on open and again when Waypoint comes back to the front (at most every 10 minutes).
function useBeta() {
  const [b, setB] = useState(null);
  const at = React.useRef(0);
  const load = () => { at.current = Date.now(); return fetch('/api/beta').then(r => (r.ok ? r.json() : null)).then(d => d && setB(d)).catch(() => {}); };
  useEffect(() => {
    load();
    const back = () => { if (document.visibilityState === 'visible' && Date.now() - at.current > 10 * 60e3) load(); };
    document.addEventListener('visibilitychange', back);
    return () => document.removeEventListener('visibilitychange', back);
  }, []);
  return {
    loaded: Boolean(b), on: Boolean(b?.on), survey: b?.survey || { open: false, answered: false }, questions: b?.questions || null,
    reload: load, markAnswered: () => setB(x => (x ? { ...x, survey: { ...x.survey, answered: true } } : x)),
  };
}
const BETA_WELCOME = 'wp.betaWelcome';
const SURVEY_LATER = 'wp.surveyLater';
const lsGet = k => { try { return localStorage.getItem(k); } catch { return null; } };
const lsSet = (k, v) => { try { if (v == null) localStorage.removeItem(k); else localStorage.setItem(k, v); } catch {} };
// "iPhone · Safari 26 · Home Screen · 393×852": what kind of device sent feedback (helps find layout problems).
function deviceInfo() {
  const u = navigator.userAgent;
  const browser = IN_APP ? 'iPhone app' : /Edg\//.test(u) ? 'Edge' : /CriOS|Chrome\//.test(u) ? 'Chrome' : /FxiOS|Firefox\//.test(u) ? 'Firefox' : /Safari\//.test(u) ? 'Safari' : 'Browser';
  const ver = browser === 'Safari' ? (u.match(/Version\/(\d+)/) || [])[1] : '';
  return [deviceLabel(), ver ? `${browser} ${ver}` : browser, !IN_APP && isStandalone() ? 'Home Screen' : '', `${screen.width}×${screen.height}`]
    .filter(Boolean).join(' · ');
}
// Sheets drawn on the page itself (portals), so a tab's slide-in animation can't trap them.
function BetaSheetShell({ label, className = '', onClose, children }) {
  useEscape(onClose);
  return ReactDOM.createPortal(
    <div className="sheet-wrap" role="dialog" aria-modal="true" aria-label={label} onClick={e => { if (e.target === e.currentTarget) onClose(); }}>
      <div className={`sheet beta-sheet ${className}`}>{children}</div>
    </div>,
    document.body,
  );
}

const FEEDBACK_KINDS = [['bug', 'Something is wrong'], ['idea', 'Idea'], ['like', 'Something I like'], ['other', 'Other']];
const FEEDBACK_ASK = {
  bug: ['What went wrong?', 'What did you tap, what happened, and what did you expect?'],
  idea: ['What would you like Waypoint to do?', 'An idea, a missing feature, something that could be easier…'],
  like: ['What works well for you?', 'Knowing what to keep is just as useful.'],
  other: ['Your message', 'Anything at all.'],
};
// Send feedback: goes to the admin's bell and Settings → Beta, with the screen, app version and device type.
function FeedbackSheet({ page, onClose }) {
  const [kind, setKind] = useState('bug');
  const [text, setText] = useState(() => lsGet('wp.fbDraft') || '');
  const [st, setSt] = useState({ status: 'idle' });
  useEffect(() => { lsSet('wp.fbDraft', text || null); }, [text]);
  const send = async e => {
    e.preventDefault();
    setSt({ status: 'sending' });
    try {
      await postJSON('/api/feedback', { kind, text, page, version: APP_VERSION, device: deviceInfo(), src: IN_APP ? 'app' : 'web' });
      lsSet('wp.fbDraft', null);
      setText('');
      setSt({ status: 'sent' });
    } catch (err) { setSt({ status: 'error', error: err.message }); }
  };
  const [q, ph] = FEEDBACK_ASK[kind];
  return (
    <BetaSheetShell label="Send feedback" onClose={onClose}>
      <div className="sheet-head">
        <h2>Send feedback</h2>
        <button type="button" className="link" onClick={onClose}>{st.status === 'sent' ? 'Done' : 'Cancel'}</button>
      </div>
      {st.status === 'sent' ? (
        <div className="beta-done">
          <span className="beta-tick"><InlineIcon name="check" /></span>
          <b>Thank you!</b>
          <p>Your message went to the admin. If you asked a question, they'll reply by email.</p>
          <div className="beta-done-acts">
            <button type="button" className="secondary" onClick={() => setSt({ status: 'idle' })}>Send another</button>
            <button type="button" className="primary" onClick={onClose}>Done</button>
          </div>
        </div>
      ) : (
        <form className="beta-form" onSubmit={send}>
          <div className="chips" role="group" aria-label="What kind of feedback">
            {FEEDBACK_KINDS.map(([k, l]) => (
              <button type="button" key={k} className="chip" aria-pressed={kind === k} onClick={() => setKind(k)}>{l}</button>
            ))}
          </div>
          <label className="field"><span>{q}</span>
            <textarea rows={6} maxLength={2000} value={text} placeholder={ph} onChange={e => setText(e.target.value)} />
          </label>
          <p className="hint">Sent with {page ? `the screen you were on (${page}), ` : ''}the app version ({APP_VERSION}) and your device type ({deviceInfo()}), so problems are easier to find. Your name and email go with it so the admin can reply.</p>
          {st.status === 'error' && <p className="warn-text" role="alert">{st.error}</p>}
          <button type="submit" className="primary wide" disabled={st.status === 'sending' || text.trim().length < 3}>
            {st.status === 'sending' ? 'Sending…' : 'Send'}
          </button>
        </form>
      )}
    </BetaSheetShell>
  );
}

// The end-of-beta survey: six questions, any of them may be skipped. Answers are kept without names.
function SurveySheet({ onClose, onDone }) {
  const [a, setA] = useState({ often: null, miss: [], pay: null, nps: null, missing: '', other: '' });
  const [st, setSt] = useState({ status: 'loading' });
  useEffect(() => {
    fetch('/api/survey').then(r => r.json()).then(d => {
      if (d.mine) setA(x => ({ ...x, ...d.mine, miss: d.mine.miss || [] }));
      setSt({ status: d.open ? 'idle' : 'closed', answered: d.answered, q: d.questions });
    }).catch(() => setSt({ status: 'error', error: "Couldn't load the survey. Check your connection and try again." }));
  }, []);
  const set = patch => setA(x => ({ ...x, ...patch }));
  const q = st.q || {};
  const toggleMiss = k => set({ miss: a.miss.includes(k) ? a.miss.filter(x => x !== k) : a.miss.length >= 3 ? a.miss : [...a.miss, k] });
  const submit = async e => {
    e.preventDefault();
    setSt(s => ({ ...s, status: 'sending', error: '' }));
    try {
      await postJSON('/api/survey', { answers: a, src: IN_APP ? 'app' : 'web' });
      setSt(s => ({ ...s, status: 'sent' }));
      onDone && onDone();
    } catch (err) { setSt(s => ({ ...s, status: 'idle', error: err.message })); }
  };
  const one = (field, opts) => (
    <div className="chips" role="radiogroup">
      {Object.entries(opts || {}).map(([k, l]) => (
        <button type="button" key={k} className="chip" role="radio" aria-checked={a[field] === k} aria-pressed={a[field] === k}
          onClick={() => set({ [field]: a[field] === k ? null : k })}>{l}</button>
      ))}
    </div>
  );
  return (
    <BetaSheetShell label="Waypoint survey" className="survey-sheet" onClose={onClose}>
      <div className="sheet-head">
        <h2>Help shape Waypoint</h2>
        <button type="button" className="link" onClick={onClose}>{st.status === 'sent' ? 'Done' : 'Close'}</button>
      </div>
      {st.status === 'loading' && <Loading text="Loading the survey…" />}
      {st.status === 'error' && <p className="warn-text">{st.error}</p>}
      {st.status === 'closed' && <p>The survey is closed for now. Thank you for helping out!</p>}
      {st.status === 'sent' && (
        <div className="beta-done">
          <span className="beta-tick"><InlineIcon name="check" /></span>
          <b>Thanks, that really helps.</b>
          <p>Your answers are in. You can change them any time while the survey is open.</p>
          <div className="beta-done-acts"><button type="button" className="primary" onClick={onClose}>Done</button></div>
        </div>
      )}
      {(st.status === 'idle' || st.status === 'sending') && (
        <form className="beta-form survey-form" onSubmit={submit}>
          <p className="meta-line">{st.answered ? 'You answered already. Change anything and send again to update your answers.'
            : 'Six quick questions, about two minutes. Skip any you like.'} Anonymous: the admin sees the answers without names.</p>
          <fieldset><legend>1. How often do you use Waypoint?</legend>{one('often', q.often)}</fieldset>
          <fieldset><legend>2. Which would you miss most if it went away?</legend>
            <span className="hint">Pick up to three.</span>
            <div className="chips">
              {Object.entries(q.miss || {}).map(([k, l]) => (
                <button type="button" key={k} className="chip" aria-pressed={a.miss.includes(k)}
                  disabled={!a.miss.includes(k) && a.miss.length >= 3} onClick={() => toggleMiss(k)}>{l}</button>
              ))}
            </div>
          </fieldset>
          <fieldset><legend>3. How likely are you to recommend Waypoint to a coworker?</legend>
            <div className="nps" role="radiogroup" aria-label="0 is not at all likely, 10 is very likely">
              {Array.from({ length: 11 }, (_, n) => (
                <button type="button" key={n} role="radio" aria-checked={a.nps === n} aria-pressed={a.nps === n}
                  onClick={() => set({ nps: a.nps === n ? null : n })}>{n}</button>
              ))}
            </div>
            <div className="nps-ends"><span>Not likely</span><span>Very likely</span></div>
          </fieldset>
          <fieldset><legend>4. Would you pay for Waypoint?</legend>
            <span className="hint">Just asking: it stays free during the beta.</span>
            {one('pay', q.pay)}
          </fieldset>
          <label className="field"><span>5. What's missing, or what bugs you?</span>
            <textarea rows={3} maxLength={1000} value={a.missing} onChange={e => set({ missing: e.target.value })} placeholder="Optional" />
          </label>
          <label className="field"><span>6. Anything else?</span>
            <textarea rows={3} maxLength={1000} value={a.other} onChange={e => set({ other: e.target.value })} placeholder="Optional" />
          </label>
          {st.error && <p className="warn-text" role="alert">{st.error}</p>}
          <button type="submit" className="primary wide" disabled={st.status === 'sending'}>
            {st.status === 'sending' ? 'Sending…' : st.answered ? 'Update my answers' : 'Send answers'}
          </button>
        </form>
      )}
    </BetaSheetShell>
  );
}

// Shown once to testers when the admin turns the beta on (and from the BETA label any time).
function BetaWelcome({ name, onClose, onA2hs }) {
  const first = String(name || '').trim().split(/\s+/)[0];
  const needsHome = !IN_APP && isIOS() && !isStandalone();
  const steps = [
    ['plus', 'Add your next flight', 'Tap Add flight on Home. Put backups in the same trip, so Plan B is one tap away.'],
    ['bell', 'Get alerts', needsHome ? 'On iPhone, add Waypoint to your Home Screen first; then it can send delay and gate alerts.'
      : 'Allow notifications when Waypoint asks, for delays, gate changes and answers to your requests.'],
    ['requests', 'Share loads', 'Ask the group about a flight, or share what you saw on your employee travel site.'],
    ['ask', 'Tell us what you think', 'Tap BETA under the greeting at the top, or your profile picture → Send feedback.'],
  ];
  return (
    <BetaSheetShell label="Welcome to the Waypoint beta" className="welcome-sheet" onClose={onClose}>
      <div className="welcome-top">
        <AppIcon size={64} />
        <h2>Welcome to the beta{first && !first.includes('@') ? `, ${first}` : ''}</h2>
        <p>Thanks for trying Waypoint early. A few things to get you going:</p>
      </div>
      <ol className="welcome-steps">
        {steps.map(([icon, t, d]) => (
          <li key={t}><i><Icon name={icon} /></i><span><b>{t}</b><small>{d}</small></span></li>
        ))}
      </ol>
      <p className="hint">Some things will break; that's what the beta is for. To learn what to improve, Waypoint counts which features get used (like "searched routes"), never what you searched or who did it.</p>
      {needsHome && <button type="button" className="secondary wide" onClick={onA2hs}>Show me how to add it to my Home Screen</button>}
      <button type="button" className="primary wide" onClick={onClose}>Let's go</button>
    </BetaSheetShell>
  );
}

// Tap the BETA label: feedback, the survey (while it's open) and the welcome again.
function BetaMenu({ beta, onClose, onFeedback, onSurvey, onWelcome }) {
  const row = (icon, title, sub, fn) => (
    <button type="button" className="beta-row" onClick={fn}>
      <i><Icon name={icon} /></i><span><b>{title}</b><small>{sub}</small></span><span className="seg-chev" aria-hidden="true">›</span>
    </button>
  );
  return (
    <BetaSheetShell label="Waypoint beta" onClose={onClose}>
      <div className="sheet-head">
        <h2>Waypoint beta</h2>
        <button type="button" className="link" onClick={onClose}>Done</button>
      </div>
      <p className="beta-lead">You're one of the first people using Waypoint. When something breaks or could be better, say so: it all gets read.</p>
      <div className="beta-rows">
        {row('ask', 'Send feedback', 'A problem, an idea, or something you like', onFeedback)}
        {beta.survey.open && row('check', beta.survey.answered ? 'Change your survey answers' : 'Take the survey', 'Six questions, about two minutes', onSurvey)}
        {row('info', 'Show the welcome again', 'Tips for getting started', onWelcome)}
      </div>
      <p className="hint">Waypoint counts which features get used (like "searched routes"), never what you searched or who did it.</p>
    </BetaSheetShell>
  );
}

/* ---------- admin: beta switches, feedback, what people use, survey results ---------- */
const FB_KIND_LABEL = { bug: 'Problem', idea: 'Idea', like: 'Thumbs up', other: 'Other' };
const thisMonth = () => new Date().toISOString().slice(0, 7);
const lastMonth = () => { const t = new Date(); return new Date(Date.UTC(t.getUTCFullYear(), t.getUTCMonth() - 1, 1)).toISOString().slice(0, 7); };
const monthName = m => new Date(`${m}-15T12:00:00Z`).toLocaleDateString(undefined, { month: 'long', timeZone: 'UTC' });
function Bars({ rows, total }) {
  const max = Math.max(1, ...rows.map(r => r.n));
  return (
    <ul className="bars">
      {rows.map(r => (
        <li key={r.key}>
          <span className="bars-l">{r.label}</span>
          <span className="bars-n">{r.n}{total ? <small> · {Math.round((r.n / total) * 100)}%</small> : null}</span>
          <span className="bars-t"><span style={{ width: `${Math.round((r.n / max) * 100)}%` }} /></span>
        </li>
      ))}
    </ul>
  );
}
function AdminBeta({ active }) {
  const [d, setD] = useState(null);
  const [month, setMonth] = useState(thisMonth());
  const [msg, setMsg] = useState('');
  const [allFb, setAllFb] = useState(false);
  const load = (m = month) => fetch(`/api/admin/beta?month=${m}`).then(r => r.json()).then(x => { if (x.settings) setD(x); }).catch(() => {});
  useEffect(() => { if (active) load(); }, [active]);
  const flip = async patch => {
    setMsg('');
    try { const r = await postJSON('/api/admin/beta', { ...d.settings, ...patch }, 'PUT'); setD(x => ({ ...x, settings: r.settings })); }
    catch (e) { setMsg(e.message); }
  };
  const fbAct = async (path, method) => {
    try { const r = await postJSON(path, null, method); setD(x => ({ ...x, feedback: r.feedback })); } catch (e) { setMsg(e.message); }
  };
  if (!d) return <section className="panel" id="admin-beta"><h2>Beta</h2><Loading text="Loading…" /></section>;
  const fb = d.feedback || [];
  const unread = fb.filter(f => !f.read).length;
  const shownFb = allFb ? fb : fb.slice(0, 8);
  const sv = d.survey || {};
  const feat = d.features || { rows: [], unused: [] };
  const mailto = f => `mailto:${f.email}?subject=${encodeURIComponent('Your Waypoint feedback')}&body=${encodeURIComponent(`\n\n— You wrote (${new Date(f.at).toLocaleDateString()}):\n${f.text}`)}`;
  return (
    <>
      <section className="panel" id="admin-beta">
        <h2>Beta</h2>
        <label className="check">
          <input type="checkbox" checked={d.settings.on} onChange={e => flip({ on: e.target.checked })} />
          <span>Show the BETA label, and a one-time welcome for testers</span>
        </label>
        <label className="check">
          <input type="checkbox" checked={d.settings.survey} onChange={e => flip({ survey: e.target.checked })} />
          <span>Survey open (a card on Home asks people to answer it)</span>
        </label>
        <p className="hint">Tip: when you open the survey, send everyone a notification that opens it (Send a notification → Opens: The survey).</p>
        <div className="fb-head">
          <span className="lbl">Feedback{unread ? ` · ${unread} new` : ''}</span>
          {fb.length > 0 && (
            <span className="fb-head-acts">
              {unread > 0 && <button type="button" className="link" onClick={() => fbAct('/api/admin/feedback/all/read', 'POST')}>Mark all as read</button>}
              <button type="button" className="link danger-link" onClick={async () => {
                if (await askConfirm(`Delete all ${fb.length} feedback message${fb.length === 1 ? '' : 's'}?`, { ok: 'Delete all', danger: true })) fbAct('/api/admin/feedback/all', 'DELETE');
              }}>Delete all</button>
            </span>
          )}
        </div>
        {fb.length === 0 && <p className="meta-line">No feedback yet. People send it from their profile picture → Send feedback, or the BETA label.</p>}
        <ul className="fb-list">
          {shownFb.map(f => (
            <li key={f.id} className={f.read ? 'read' : 'unread'}>
              <div className="fb-top">
                <span className={`tag fb-${f.kind}`}>{FB_KIND_LABEL[f.kind] || 'Other'}</span>
                <b>{f.name || 'Someone'}</b>
              </div>
              <p className="fb-text">{f.text}</p>
              <div className="meta-line">{[ago(f.at), f.page && `on ${f.page}`, f.src === 'app' ? 'iPhone app' : 'website', f.version && `version ${f.version}`, f.device].filter(Boolean).join(' · ')}</div>
              <div className="stay-acts">
                {f.email && <a className="chip" href={mailto(f)}>Reply by email</a>}
                {!f.read && <button type="button" className="chip" onClick={() => fbAct(`/api/admin/feedback/${f.id}/read`, 'POST')}>Mark as read</button>}
                <button type="button" className="chip danger-chip" onClick={async () => {
                  if (await askConfirm(`Delete this message from ${f.name || 'someone'}?`, { ok: 'Delete', danger: true })) fbAct(`/api/admin/feedback/${f.id}`, 'DELETE');
                }}>Delete</button>
              </div>
            </li>
          ))}
        </ul>
        {fb.length > 8 && <button type="button" className="link" onClick={() => setAllFb(v => !v)}>{allFb ? 'Show fewer' : `Show all ${fb.length}`}</button>}
        {msg && <p className="warn-text">{msg}</p>}
      </section>

      <section className="panel">
        <h2>What people use</h2>
        <div className="segmented" role="tablist">
          {[thisMonth(), lastMonth()].map(m => (
            <button type="button" key={m} role="tab" aria-selected={month === m} onClick={() => { setMonth(m); load(m); }}>{monthName(m)}</button>
          ))}
        </div>
        {feat.rows.length === 0 ? <p className="meta-line">Nothing counted for {monthName(month)} yet.</p> : (
          <table className="use-table">
            <thead><tr><th>Feature</th><th>People</th><th>Uses</th></tr></thead>
            <tbody>
              {feat.rows.map(r => (
                <tr key={r.name}>
                  <td>{r.label}{r.app > 0 && <small>{r.app === r.uses ? 'all in the app' : `${Math.round((r.app / r.uses) * 100)}% in the app`}</small>}</td>
                  <td>{r.people}</td><td>{r.uses}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
        {feat.rows.length > 0 && feat.unused?.length > 0 && <p className="meta-line"><b>Not used in {monthName(month)}:</b> {feat.unused.join(', ')}.</p>}
        <p className="hint">Counted without names: People is how many different accounts used it, Uses how many times in all. Nothing about what was searched or looked up is kept. Counts reach the server about 15 seconds after something is used.</p>
      </section>

      <section className="panel">
        <h2>Survey results</h2>
        {!sv.answers ? <p className="meta-line">{d.settings.survey ? 'No answers yet.' : 'The survey is closed. Turn it on above when you want answers.'}</p> : (
          <>
            <div className="yir-grid">
              <div><b>{sv.answers}</b><span>{sv.answers === 1 ? 'answer' : 'answers'}</span></div>
              <div><b>{sv.nps ? sv.nps.average : '–'}</b><span>would recommend (of 10)</span></div>
              <div><b>{sv.nps ? (sv.nps.score > 0 ? `+${sv.nps.score}` : sv.nps.score) : '–'}</b><span>recommend score</span></div>
            </div>
            <span className="lbl">How often they use it</span>
            <Bars rows={sv.often || []} total={sv.answers} />
            <span className="lbl">What they'd miss most</span>
            <Bars rows={(sv.miss || []).filter(r => r.n)} total={sv.answers} />
            <span className="lbl">Would they pay?</span>
            <Bars rows={sv.pay || []} total={sv.answers} />
            {(sv.texts || []).length > 0 && (
              <>
                <span className="lbl">In their words</span>
                <ul className="sv-texts">
                  {sv.texts.map((t, i) => <li key={i}><small>{t.q}</small><p>{t.text}</p></li>)}
                </ul>
              </>
            )}
          </>
        )}
        <p className="hint">Anonymous: answers are kept without names. Recommend score = the share who picked 9–10 minus the share who picked 0–6 (−100 to +100; above 0 is good, above 30 is great).</p>
      </section>
    </>
  );
}

// Admin: send a notification to everyone or to chosen people. It lands in their bell and goes out as a phone
// notification (the iPhone app through Apple push, the website where notifications are allowed).
const NOTICE_OPENS = [['none', 'Just open Waypoint'], ['home', 'Home'], ['routes', 'Routes'], ['flights', 'Flights'], ['map', 'Map'],
  ['requests', 'Requests'], ['settings', 'Settings'], ['survey', 'The survey'], ['feedback', 'Send feedback']];
function AdminBroadcast({ active }) {
  const [title, setTitle] = useState('');
  const [body, setBody] = useState('');
  const [link, setLink] = useState('none');
  const [to, setTo] = useState('all');
  const [picked, setPicked] = useState([]);
  const [users, setUsers] = useState(null);
  const [filter, setFilter] = useState('');
  const [log, setLog] = useState([]);
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState({ text: '', ok: false });
  useEffect(() => {
    if (!active) return;
    fetch('/api/admin/users').then(r => r.json()).then(d => setUsers((d.users || []).filter(u => u.status !== 'revoked'))).catch(() => setUsers([]));
    fetch('/api/admin/beta').then(r => r.json()).then(d => setLog(d.broadcasts || [])).catch(() => {});
  }, [active]);
  const list = (users || []).filter(u => !filter || `${u.name} ${u.email}`.toLowerCase().includes(filter.toLowerCase()));
  const count = to === 'all' ? (users || []).length : picked.length;
  const ready = title.trim() && body.trim() && count > 0;
  const who = n => (to === 'all' ? `everyone (${n} ${n === 1 ? 'person' : 'people'})` : `${n} ${n === 1 ? 'person' : 'people'}`);
  const send = async test => {
    if (!title.trim() || !body.trim()) { setMsg({ text: 'Add a title and a message first.' }); return; }
    if (!test && !await askConfirm(`Send "${title.trim()}" to ${who(count)}? It shows in their bell and as a phone notification. It can't be taken back.`, { ok: 'Send' })) return;
    setBusy(true); setMsg({ text: '' });
    try {
      const d = await postJSON('/api/admin/broadcast', { title, body, link, to: test ? 'me' : to === 'all' ? 'all' : picked });
      setLog(d.broadcasts || []);
      if (test) setMsg({ text: 'Test sent: check your bell.', ok: true });
      else {
        setMsg({ text: `Sent to ${d.people} ${d.people === 1 ? 'person' : 'people'}.${d.pushed ? ` ${d.pushed} website notification${d.pushed === 1 ? '' : 's'} went out` : ''}${d.pushed ? '; ' : ' '}iPhone app users get it through the app.`, ok: true });
        setTitle(''); setBody('');
      }
    } catch (e) { setMsg({ text: e.message }); }
    setBusy(false);
  };
  const toggle = id => setPicked(p => (p.includes(id) ? p.filter(x => x !== id) : [...p, id]));
  return (
    <section className="panel bc-panel">
      <h2>Send a notification</h2>
      <p>Goes to people's bell, and as a phone notification where they've allowed them. Use it for news, a fix, or to ask for the survey.</p>
      <label className="field"><span>Title <small className="count">{title.length}/80</small></span>
        <input type="text" maxLength={80} value={title} onChange={e => setTitle(e.target.value)} placeholder="e.g. New: Hotel & car on the website" />
      </label>
      <label className="field"><span>Message <small className="count">{body.length}/280</small></span>
        <textarea rows={3} maxLength={280} value={body} onChange={e => setBody(e.target.value)} placeholder="Keep it short: it has to fit on a Lock Screen." />
      </label>
      <label className="field"><span>Tapping it opens</span>
        <select value={link} onChange={e => setLink(e.target.value)}>
          {NOTICE_OPENS.map(([k, l]) => <option key={k} value={k}>{l}</option>)}
        </select>
      </label>
      <span className="lbl">Send to</span>
      <div className="segmented" role="tablist">
        <button type="button" role="tab" aria-selected={to === 'all'} onClick={() => setTo('all')}>Everyone{users ? ` (${users.length})` : ''}</button>
        <button type="button" role="tab" aria-selected={to === 'pick'} onClick={() => setTo('pick')}>Choose people{picked.length ? ` (${picked.length})` : ''}</button>
      </div>
      {to === 'pick' && (
        <div className="bc-pick">
          <input type="search" value={filter} onChange={e => setFilter(e.target.value)} placeholder="Search name or email" aria-label="Search people" />
          <div className="bc-pick-acts">
            <button type="button" className="link" onClick={() => setPicked(p => [...new Set([...p, ...list.map(u => u.id)])])}>Select {filter ? 'these' : 'all'}</button>
            {picked.length > 0 && <button type="button" className="link" onClick={() => setPicked([])}>Clear</button>}
          </div>
          <ul className="bc-people">
            {list.map(u => (
              <li key={u.id}>
                <label className="check">
                  <input type="checkbox" checked={picked.includes(u.id)} onChange={() => toggle(u.id)} />
                  <span><b>{u.name}</b><small>{u.email}{u.lastSeen ? ` · used ${ago(u.lastSeen)}` : ''}</small></span>
                </label>
              </li>
            ))}
            {users && list.length === 0 && <li className="meta-line">Nobody {filter ? 'matches' : 'yet'}.</li>}
            {!users && <li className="meta-line">Loading people…</li>}
          </ul>
        </div>
      )}
      <span className="lbl">Preview</span>
      <div className="bc-preview" aria-hidden="true">
        <AppIcon size={38} />
        <div><b>{title.trim() || 'Title'}</b><span>{body.trim() || 'Your message'}</span></div>
        <small>now</small>
      </div>
      <div className="actions bc-acts">
        <button type="button" className="secondary" disabled={busy} onClick={() => send(true)}>Send a test to me</button>
        <button type="button" className="primary" disabled={busy || !ready} onClick={() => send(false)}>
          {busy ? 'Sending…' : `Send to ${to === 'all' ? 'everyone' : `${count} ${count === 1 ? 'person' : 'people'}`}`}
        </button>
      </div>
      {msg.text && <p className={msg.ok ? 'meta-line' : 'warn-text'} role="status">{msg.text}</p>}
      {log.length > 0 && (
        <>
          <span className="lbl">Sent before</span>
          <ul className="bc-log">
            {log.slice(0, 8).map(b => (
              <li key={b.id}>
                <b>{b.title}</b>
                <small>{ago(b.at)} · {b.to === 'all' ? 'everyone' : `${b.people} ${b.people === 1 ? 'person' : 'people'}`}{b.link && b.link !== 'none' ? ` · opens ${(NOTICE_OPENS.find(([k]) => k === b.link) || [0, b.link])[1]}` : ''}</small>
              </li>
            ))}
          </ul>
        </>
      )}
      <p className="hint">Up to 25 a day. People can always clear them from their bell.</p>
    </section>
  );
}

/* Settings starts with a short grouped list (Dec 2026, the user's mock-up): search, your account, then rows that jump
   to the full panels below (Appearance, alerts, travel preferences, time format, travel site, lookups, help). */
// Settings rows and the profile menu (Dec 2026, the user's mock-up): thin grey outline icons on soft grey tiles (.si-ic),
// the same as the iPhone app's RowIcon (Screen.swift). Red (danger) only for Sign out. Stroke 1.6 on a 24 grid.
// Themes (Dec 2026, the user asked for "different themes … especially a more colorful version where there are colored
// icons like in the settings and tabs"): settings.look → html[data-look] (window.applyLook in index.html; styles.css
// "Themes"). The iPhone app has the same four (Themes.swift) and they pass the choice to each other inside the app.
const LOOKS = [
  ['classic', 'Classic', 'Calm greys and one blue'],
  ['colorful', 'Colorful', 'A color for every icon and tab'],
  ['midnight', 'Midnight', 'Navy and cool blues'],
  ['sand', 'Sand', 'Warm and soft, like paper'],
];
const lookOf = v => (LOOKS.some(l => l[0] === v) ? v : 'classic');
const lookName = v => LOOKS.find(l => l[0] === lookOf(v))[1];
// Settings → Appearance → Theme: a small picture of each theme (a card with two Settings rows and the dock, drawn in
// that theme's colours by .look-scope), its name and what it's like.
function ThemePicker({ value, onPick }) {
  const chosen = lookOf(value);
  return (
    <div className="look-grid" role="radiogroup" aria-labelledby="look-label">
      {LOOKS.map(([id, name, blurb]) => (
        <button type="button" key={id} className="look-card" role="radio" aria-checked={chosen === id} data-haptic
          aria-label={`${name} theme: ${blurb}`} onClick={() => chosen !== id && onPick(id)}>
          <span className="look-mini look-scope" data-look={id} aria-hidden="true">
            <span className="look-sheet">
              <span className="look-row"><i className="look-ic" /><span className="look-bars"><i /><i /></span></span>
              <span className="look-line" />
              <span className="look-row"><i className="look-ic" /><span className="look-bars"><i /><i /></span></span>
            </span>
            <span className="look-dock"><i className="look-tile" /><i className="look-dot" /><i className="look-dot" /><i className="look-dot" /><i className="look-dot" /></span>
          </span>
          <span className="look-name">
            <b>{name}</b>
            <span className="look-check" aria-hidden="true">
              {chosen === id && <svg viewBox="0 0 24 24"><path d="M6.5 12.5l3.8 3.8 7.2-8" fill="none" stroke="currentColor" strokeWidth="2.6" strokeLinecap="round" strokeLinejoin="round" /></svg>}
            </span>
          </span>
          <small>{blurb}</small>
        </button>
      ))}
    </div>
  );
}

const ROW_ICON = {
  moon: <path d="M19.6 14.6A8.2 8.2 0 0 1 9.4 4.4a8.2 8.2 0 1 0 10.2 10.2Z" />,
  bell: <><path d="M4.25 17.65 5.75 10.15C6.44 6.72 8.72 3.9 12 3.9C15.28 3.9 17.56 6.72 18.25 10.15L19.75 17.65Z" /><path d="M9.5 17.65C9.5 19.031 10.619 20.15 12 20.15C13.381 20.15 14.5 19.031 14.5 17.65" /></>,
  plane: <path d="M20.8 12c0-.85-.75-1.45-1.6-1.45h-4.5L10.5 3.6H8.7l2.1 6.95H6.4L4.75 8.5H3.2l1.05 3.5-1.05 3.5h1.55l1.65-2.05h4.4L8.7 20.4h1.8l4.2-6.95h4.5c.85 0 1.6-.6 1.6-1.45Z" />,
  clock: <><circle cx="12" cy="12" r="8.6" /><path d="M12 7.4V12l3 1.9" /></>,
  globe: <><circle cx="12" cy="12" r="8.6" /><path d="M3.4 12h17.2M12 3.4c2.2 2.4 3.3 5.3 3.3 8.6s-1.1 6.2-3.3 8.6c-2.2-2.4-3.3-5.3-3.3-8.6s1.1-6.2 3.3-8.6Z" /></>,
  chart: <><rect x="4" y="12.5" width="4" height="7.5" rx="1" /><rect x="10" y="8" width="4" height="12" rx="1" /><rect x="16" y="4" width="4" height="16" rx="1" /></>,
  help: <><circle cx="12" cy="12" r="8.6" /><path d="M9.6 9.6a2.5 2.5 0 0 1 4.8 1c0 1.7-2.4 2.1-2.4 3.4M12 16.9h.01" /></>,
  shield: <path d="M12 3.3 18.8 6v5.3c0 4.2-2.8 7.7-6.8 9.2-4-1.5-6.8-5-6.8-9.2V6L12 3.3Z" />,
  sliders: <path d="M4 6h10M18 6h2M4 12h4M12 12h8M4 18h12M20 18h0M16 4v4M10 10v4M18 16v4" />,
  feedback: <><path d="M12 3.8c4.7 0 8.4 3.1 8.4 7s-3.7 7-8.4 7c-.9 0-1.8-.1-2.6-.35L5.6 19.6c-.4.2-.8-.1-.7-.55l.6-2.9C4.3 14.9 3.6 13 3.6 10.8c0-3.9 3.7-7 8.4-7Z" /><path d="M8.6 9.4h6.8M8.6 12.4h4.4" /></>,
  signout: <path d="M10 5H5v14h5M15 8l4 4-4 4M19 12H9" />,
  palette: <><path d="M12 3.5c-4.9 0-8.6 3.6-8.6 8.3 0 4.6 3.7 8.7 8.3 8.7 1.3 0 2.1-.8 2.1-1.9 0-.5-.2-.9-.5-1.3-.3-.4-.5-.8-.5-1.3 0-1 .8-1.9 1.9-1.9h2.2c2.6 0 4.6-2 4.6-4.5 0-4-4.3-6.1-9.5-6.1Z" /><circle cx="7.7" cy="12.2" r="1.15" /><circle cx="8.9" cy="8" r="1.15" /><circle cx="13" cy="6.9" r="1.15" /><circle cx="17.2" cy="8.6" r="1.15" /></>,
};
// In the chosen theme (styles.css "Themes"): Colorful gives each icon a white symbol on a tile of its own colour,
// picked by data-ic, like the iPhone app's IconPaint.
function RowIcon({ name, danger }) {
  return (
    <span className={danger ? 'si-ic danger' : 'si-ic'} data-ic={name} aria-hidden="true">
      <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round">{ROW_ICON[name]}</svg>
    </span>
  );
}

function SettingsIndex({ settings, account, active, onSignOut, onHelp }) {
  const [q, setQ] = useState('');
  const [quota] = useLiveJSON('/api/quota', active);
  // Search: hide the panels below whose words don't match.
  useEffect(() => {
    const words = q.trim().toLowerCase().split(/\s+/).filter(Boolean);
    document.querySelectorAll('.settings-cols > *').forEach(el => {
      const text = el.textContent.toLowerCase();
      el.toggleAttribute('data-filtered', words.length > 0 && !words.every(w => text.includes(w)));
    });
    document.querySelector('.settings-index')?.toggleAttribute('data-searching', words.length > 0);
  }, [q]);
  const jump = heading => {
    const h = [...document.querySelectorAll('.settings-cols h2')].find(x => x.textContent.trim().toLowerCase().startsWith(heading.toLowerCase()));
    if (!h) return;
    const el = h.closest('section') || h;
    window.scrollTo({ top: el.getBoundingClientRect().top + window.scrollY - 16, behavior: motionOK() ? 'smooth' : 'auto' });
    el.classList.remove('flash'); void el.offsetWidth; el.classList.add('flash');
  };
  const chev = <svg className="lp-chev" viewBox="0 0 24 24" aria-hidden="true"><path d="M9 6l6 6-6 6" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round" /></svg>;
  const row = (icon, label, value, go) => (
    <li key={label}>
      <button type="button" className="lp-row si-row" onClick={go}>
        <RowIcon name={icon} />
        <span className="lp-main"><b>{label}</b></span>
        {value && <span className="si-val">{value}</span>}
        {chev}
      </button>
    </li>
  );
  const theme = settings.theme === 'light' ? 'Light' : settings.theme === 'dark' ? 'Dark' : 'Automatic';
  const travel = [settings.homeAirport, settings.homeAirline && airlineName(settings.homeAirline).replace(/ (Air Lines|Airlines|Airways|Air)$/, '')].filter(Boolean).join(' · ');
  const lookups = quota && quota.daily ? `${quota.daily.used} of ${quota.daily.limit}` : '';
  return (
    <div className="settings-index">
      <label className="fs-box si-search">
        <svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="11" cy="11" r="6.5" fill="none" stroke="currentColor" strokeWidth="2" /><path d="M16 16l4.5 4.5" stroke="currentColor" strokeWidth="2" strokeLinecap="round" /></svg>
        <input type="search" value={q} onChange={e => setQ(e.target.value)} placeholder="Search settings" aria-label="Search settings" />
      </label>
      <div className="si-groups">
        <button type="button" className="si-profile" onClick={() => jump('Your account')}>
          <Avatar account={account} settings={settings} />
          <span className="lp-main"><b>{account?.name || account?.email || 'Your account'}</b><small>Account, sign-in and devices</small></span>
          {chev}
        </button>
        <ul className="list-panel">
          {row('moon', 'Appearance', theme, () => jump('Appearance'))}
          {row('palette', 'Theme', lookName(settings.look), () => jump('Appearance'))}
          {row('bell', 'Notifications', settings.autoAlerts === false ? 'Off' : 'On', () => jump('Notifications'))}
          {row('plane', 'Travel preferences', travel, () => jump('Defaults'))}
          {row('clock', 'Time format', settings.clock === '24' ? '24-hour' : '12-hour', () => jump('Appearance'))}
        </ul>
        <ul className="list-panel">
          {row('globe', 'Employee travel site', settings.loadsUrl ? 'Your own' : 'Default', () => jump('Employee travel site'))}
          {lookups && row('chart', 'Flight lookups today', lookups, () => jump('Flight'))}
        </ul>
        <ul className="list-panel">
          {row('help', 'Help and feedback', '', () => jump('Help and feedback'))}
          {row('shield', 'Privacy', '', () => onHelp && onHelp({ article: 'privacy' }))}
        </ul>
        <button type="button" className="si-signout" onClick={onSignOut}>Sign out</button>
        <p className="si-version">Waypoint {APP_VERSION}</p>
      </div>
      <h2 className="sec-title si-all">All settings</h2>
    </div>
  );
}

/* ---------- which notifications arrive, and quiet hours (Dec 2026) ----------
 * One switch for each kind, the same ones as the iPhone app (Calm.swift). They're saved on the account (PUT /api/prefs:
 * alerts, lastCall, badge), so they count on every device, and lib/calm.js decides how loudly each one arrives. What is
 * switched off still goes in the bell, already read. */
const NOTICE_KINDS = [
  ['flight', 'Delays, gates and cancellations', 'And when the airline puts a smaller or bigger plane on it.'],
  ['backup', 'When to switch to a backup', 'Your first choice is cancelled or too late, or a connection gets tight.'],
  ['moves', 'Took off and landed', 'These always come without a sound.'],
  ['look', 'Reminders to check loads', 'The day before, 3 hours before and about 45 minutes before your first choice leaves. Not when you just looked.'],
  ['trip', 'Travel companions', 'Someone shares a trip with you, or tells you they got on.'],
  ['fare', 'Ticket price drops', 'For the prices you watch.'],
  ['news', 'News from Waypoint', ''],
];
const QUIET_HOURS = { from: '22:00', to: '07:00' };
const MY_TZ = (() => { try { return Intl.DateTimeFormat().resolvedOptions().timeZone || ''; } catch { return ''; } })();
const ON_A_PHONE = /iPhone|iPod|Android.+Mobile/.test(navigator.userAgent);

function SwitchRow({ title, hint, on, onChange }) {
  return (
    <label className="sw-row">
      <span className="sw-main"><b>{title}</b>{hint && <small>{hint}</small>}</span>
      <input type="checkbox" role="switch" className="sw" data-haptic checked={on} onChange={e => onChange(e.target.checked)} />
    </label>
  );
}
// A time that is saved a moment after the last change: iPhone's wheel changes it at every step.
function QuietTime({ label, value, onChange }) {
  const [draft, setDraft] = useState(value);
  useEffect(() => { setDraft(value); }, [value]);
  useEffect(() => {
    if (!draft || draft === value) return undefined;
    const t = setTimeout(() => onChange(draft), 700);
    return () => clearTimeout(t);
  }, [draft]);
  return <label className="field"><span>{label}</span><input type="time" value={draft} onChange={e => setDraft(e.target.value)} /></label>;
}

function NoticeSettings({ settings, update, onTestAlerts, onGo }) {
  const [tested, setTested] = useState('');
  const [failed, setFailed] = useState('');
  const alerts = settings.alerts || {};
  const off = alerts.off || [];
  const quiet = alerts.quiet || null;
  // The newest settings for the quiet-hours boxes: each saves 0.7 s after its last change, and a save that started from
  // the settings of that moment put back a From changed just before it.
  const latest = React.useRef(alerts);
  latest.current = alerts;
  // On this phone at once, then on the account; taken back when that didn't work.
  const save = (patch, body = patch) => {
    const before = Object.fromEntries(Object.keys(patch).map(k => [k, settings[k]]));
    setFailed('');
    update(patch);
    postJSON('/api/prefs', body, 'PUT').catch(e => { update(before); setFailed(`That wasn't saved. ${e.message}`); });
  };
  const saveAlerts = next => { latest.current = next; save({ alerts: next }, { alerts: { off: next.off || [], quiet: next.quiet || null, tz: MY_TZ || undefined } }); };
  const isOn = kind => (kind === 'look' ? settings.lastCall !== false : !off.includes(kind));
  const set = (kind, v) => (kind === 'look' ? save({ lastCall: v }) : saveAlerts({ ...alerts, off: v ? off.filter(k => k !== kind) : [...off, kind] }));
  const setQuiet = q => {
    if (q && q.from === q.to) { setFailed('Quiet hours need two different times.'); return; }
    saveAlerts({ ...latest.current, quiet: q });
  };
  const setQuietTime = (end, v) => { const now = latest.current.quiet; if (now) setQuiet({ ...now, [end]: v }); };
  return (
    <section className="panel notices">
      <h2>Notifications</h2>
      <ul className="sw-list">
        <li><SwitchRow title="Alerts for every flight on Home" hint="For another flight, look it up in Flights and tap Alert me."
          on={settings.autoAlerts !== false} onChange={v => update({ autoAlerts: v })} /></li>
      </ul>
      <h3 id="sw-kinds">What you hear about</h3>
      <ul className="sw-list" aria-labelledby="sw-kinds">
        {NOTICE_KINDS.map(([kind, title, hint]) => (
          <li key={kind}><SwitchRow title={title} hint={hint} on={isOn(kind)} onChange={v => set(kind, v)} /></li>
        ))}
        <li>
          <button type="button" className="sw-row" onClick={() => {
            onGo('/?tab=requests');
            setTimeout(() => document.querySelector('.notify-row')?.scrollIntoView({ block: 'center', behavior: motionOK() ? 'smooth' : 'auto' }), 350);
          }}>
            <span className="sw-main"><b>Load requests</b><small>Choose under Notify me in Requests.</small></span>
            <svg className="lp-chev" viewBox="0 0 24 24" aria-hidden="true"><path d="M9 6l6 6-6 6" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round" /></svg>
          </button>
        </li>
      </ul>
      <h3 id="sw-how">How they arrive</h3>
      <ul className="sw-list" aria-labelledby="sw-how">
        <li><SwitchRow title="Quiet hours" hint={quiet
          ? `No sound from ${tm(quiet.from)} to ${tm(quiet.to)}. A cancelled flight and news about a flight that leaves within 4 hours still ring.`
          : 'Hours when notifications arrive without a sound.'}
          on={Boolean(quiet)} onChange={v => setQuiet(v ? QUIET_HOURS : null)} /></li>
      </ul>
      {quiet && (
        <div className="row">
          <QuietTime label="From" value={quiet.from} onChange={v => setQuietTime('from', v)} />
          <QuietTime label="To" value={quiet.to} onChange={v => setQuietTime('to', v)} />
        </div>
      )}
      {'setAppBadge' in navigator && (
        <ul className="sw-list more" aria-labelledby="sw-how">
          <li><SwitchRow title="Number on the app icon" hint="How many notifications you haven't read, when Waypoint is on your Home Screen."
            on={settings.badge !== false} onChange={v => save({ badge: v })} /></li>
        </ul>
      )}
      <p className="meta-line" role="status">{failed}</p>
      <p className="hint">What you switch off still goes in the bell. The test checks this phone, your permission and the server, then sends one.</p>
      <div className="actions fill">
        <button type="button" className="secondary" disabled={tested === 'Checking…'}
          onClick={async () => { setTested('Checking…'); setTested(await onTestAlerts()); }}>
          Send a test notification
        </button>
      </div>
      {tested && <p className="meta-line">{tested}</p>}
    </section>
  );
}

function SettingsTab({ settings, update, active, onTestAlerts, account, admin, onRenamed, onSignOut, onKeysChanged, beta, onFeedback, onSurvey, onHelp, onGo, supportFocus }) {
  const [cacheMsg, setCacheMsg] = useState('');
  const [serverVersion, setServerVersion] = useState('');
  const [usage, setUsage] = useState(null);
  useEffect(() => {
    if (!admin || !active) return;
    api('/api/admin/usage', {}).then(setUsage).catch(() => setUsage({ airlabs: null, adb: null, sharedCache: false }));
  }, [admin, active]);
  useEffect(() => {
    fetch('/api/version').then(r => r.json()).then(d => setServerVersion(d.version)).catch(() => setServerVersion('unknown'));
  }, []);

  async function clearCache() {
    try {
      const r = await api('/api/admin/cache', {}, '', 'DELETE');
      setCacheMsg(`Cleared ${r.cleared} saved lookup${r.cleared === 1 ? '' : 's'}.`);
    } catch (err) {
      setCacheMsg(err.message);
    }
  }

  return (
    <>
    <SettingsIndex settings={settings} account={account} active={active} onSignOut={onSignOut} onHelp={onHelp} />
    <div className="settings-cols">
      <AccountPanel account={account} admin={admin} onRenamed={onRenamed} onSignOut={onSignOut} settings={settings} update={update} />

      <section className="panel">
        <h2>Appearance</h2>
        <p>System follows your phone's light or dark setting.</p>
        <div className="segmented" role="radiogroup" aria-label="Appearance">
          {[['system', 'System'], ['light', 'Light'], ['dark', 'Dark']].map(([v, label]) => (
            <button type="button" key={v} role="radio" aria-selected={(settings.theme || 'system') === v} aria-checked={(settings.theme || 'system') === v}
              onClick={() => update({ theme: v })}>{label}</button>
          ))}
        </div>
        <span className="lbl" id="look-label" style={{ marginTop: 14, display: 'block' }}>Theme</span>
        <p className="hint" style={{ margin: '2px 0 0' }}>Each theme has a light and a dark look.</p>
        <ThemePicker value={settings.look} onPick={v => { update({ look: v }); track(`theme:${v}`); }} />
        <span className="lbl" id="clock-label" style={{ marginTop: 14, display: 'block' }}>Time format</span>
        <div className="segmented" role="radiogroup" aria-labelledby="clock-label">
          {[['12', '12-hour · 1:05\u202fPM'], ['24', '24-hour · 13:05']].map(([v, label]) => (
            <button type="button" key={v} role="radio" aria-selected={(settings.clock || '12') === v} aria-checked={(settings.clock || '12') === v}
              onClick={() => { update({ clock: v }); postJSON('/api/prefs', { clock: v }, 'PUT').catch(() => {}); }}>{label}</button>
          ))}
        </div>
        {canVibrate && (
          <>
            <label className="check">
              <input type="checkbox" checked={settings.haptics !== false} onChange={e => update({ haptics: e.target.checked })} />
              <span>Haptic taps (a light tick when you tap tabs, switches and buttons)</span>
            </label>
            {settings.haptics !== false && (
              <div className="actions"><button type="button" className="secondary" onClick={() => haptic()}>Test haptic tap</button></div>
            )}
          </>
        )}
      </section>
      {!IN_APP && <section className="panel">
        <h2>Add to Home Screen</h2>
        <p>{isStandalone() ? 'You\u2019re using Waypoint from your Home Screen.' : 'Use Waypoint like an app: full screen, its own icon, and phone alerts on iPhone.'}</p>
        <div className="actions"><button type="button" className="secondary" onClick={() => window.dispatchEvent(new Event('wp-a2hs'))}>Show me how</button></div>
      </section>}

      <section className="panel">
        <h2>Help and feedback</h2>
        <p>How everything in Waypoint works, with search. Can't find it? Contact support and the admin answers in Waypoint.</p>
        <div className="actions">
          <button type="button" className="secondary" onClick={() => onHelp()}>Open Help</button>
          <button type="button" className="secondary" onClick={() => onHelp({ support: 'new' })}>Contact support</button>
          <button type="button" className="secondary" onClick={onFeedback}>Send feedback</button>
          {beta?.survey.open && <button type="button" className="secondary" onClick={onSurvey}>{beta.survey.answered ? 'Change survey answers' : 'Take the survey'}</button>}
        </div>
      </section>

      {admin && <AdminDashboard active={active} />}
      {admin && <AdminSupport active={active} focus={supportFocus} />}
      {admin && <AdminBroadcast active={active} />}
      {admin && <AdminBeta active={active} />}
      {admin && <AdminCostTables />}
      {admin && <AdminPanel active={active} />}

      {admin && <AdminKeys onSaved={onKeysChanged} />}

      <ClaudeCredits active={active} />

      <section className="panel">
        <h2>Hotels</h2>
        <div className="row">
          <NumberField label="Hotel nights to check" min={1} max={14} value={settings.nights}
            onChange={v => update({ nights: v })} />
        </div>
      </section>

      <section className="panel">
        <h2>Employee travel site</h2>
        <p>The site your airline uses for staff travel, where you check loads and list for flights. The Check loads buttons open it. Leave blank to use Delta's.</p>
        <input type="url" value={settings.loadsUrl} autoCapitalize="off" autoCorrect="off" spellCheck="false"
          placeholder={TRAVELNET_DEFAULT} aria-label="Employee travel site address"
          onChange={e => update({ loadsUrl: e.target.value.trim() })} />
      </section>

      {IN_APP ? (
        <section className="panel">
          <h2>Notifications</h2>
          <p>In the iPhone app, notifications are set in the app itself: tap your profile picture on Home → Notifications to turn them on or off and send a test.</p>
        </section>
      ) : <NoticeSettings settings={settings} update={update} onTestAlerts={onTestAlerts} onGo={onGo} />}
      {/* Right under Notifications, where the Settings list's row lands (the app has it under Notifications too). */}
      <PriceWatches settings={settings} />

      <FlightDataLimits admin={admin} active={active} usage={usage} />

      <section className="panel">
        <h2>Connections</h2>
        <p>Used by route searches.</p>
        <label className="check">
          <input type="checkbox" checked={settings.saver} onChange={e => update({ saver: e.target.checked })} />
          Save requests: limit searches to 1 stop and skip schedule checks
        </label>
        {/* One field per row: two side by side cut "Minimum connection (min)" short on a 393px phone. */}
        <div className="row single">
          <NumberField label="Minimum connection (min)" min={15} max={360} value={settings.minConnect}
            onChange={v => update({ minConnect: v })} />
          <NumberField label="Maximum layover (hours)" min={1} max={36} value={settings.maxLayover}
            onChange={v => update({ maxLayover: v })} />
        </div>
        <div className="row single">
          <label className="field">
            <span>Connecting between airlines</span>
            <select value={settings.connect} onChange={e => update({ connect: e.target.value })}>
              <option value="airline">Same airline only</option>
              <option value="alliance">Same alliance and partners</option>
              <option value="any">Any airlines</option>
            </select>
            <span className="hint">Same airline counts regional partners, like Delta Connection on Delta.</span>
          </label>
        </div>
        <div className="row single">
          <NumberField label="Hide schedules not updated in (days)" min={0} max={3650} value={settings.maxAgeDays}
            hint="Timetables that haven't been refreshed recently are often flights the airline has retimed or dropped. 0 shows everything."
            onChange={v => update({ maxAgeDays: v })} />
        </div>
        <label className="check">
          <input type="checkbox" checked={settings.hideDeparted}
            onChange={e => update({ hideDeparted: e.target.checked })} />
          Hide flights that have already left when searching today
        </label>
        <label className="check">
          <input type="checkbox" checked={settings.verifyRoutes}
            onChange={e => update({ verifyRoutes: e.target.checked })} />
          {admin ? "Check route results against the airline's schedule (uses the AeroDataBox key, about 2 requests per new airport and date)"
            : "Check route results against the airline's schedule for that date"}
        </label>
        <div className="row single">
          <NumberField label="Max total trip (hours)" min={1} max={48} value={settings.maxHours}
            onChange={v => update({ maxHours: v })} />
          <NumberField label="Connecting airports to check" min={2} max={40} value={settings.breadth}
            hint="For 2+ stops. Higher finds more options but takes longer and uses more of the month's flight data."
            onChange={v => update({ breadth: v })} />
        </div>
      </section>

      <section className="panel">
        <h2>Defaults</h2>
        <p>Pre-filled when the app opens.</p>
        <div className="row">
          <CodeField kind="airport" label="Home airport" value={settings.homeAirport} onChange={v => update({ homeAirport: v })} placeholder="ATL" />
          <AirlinePicker label="Usual airline" value={settings.homeAirline} emptyLabel="None"
            onChange={v => update({ homeAirline: v })} />
        </div>
        <div className="row single">
          <label className="field">
            <span>Be at the airport</span>
            <select value={settings.airportLead || ''} onChange={e => {
              const v = Number(e.target.value) || 0;
              track('airport:lead');
              update({ airportLead: v });
              postJSON('/api/prefs', { airportLead: v || null }, 'PUT').catch(() => {});
            }}>
              <option value="">Automatic</option>
              {LEADS.map(([v, l]) => <option key={v} value={v}>{l}</option>)}
            </select>
          </label>
        </div>
        <p className="hint">{settings.airportLead ? '' : "2 hours before it leaves, 3 when you're going abroad. "}On the day you fly, Home tells you when to be there.</p>
      </section>

      {admin && (
        <section className="panel">
          <h2>Saved lookups</h2>
          <p>Flight data is cached on the server to save the AirLabs quota. Clearing it makes everyone's next searches use new requests.</p>
          <div className="actions">
            <button type="button" className="secondary" onClick={clearCache}>Clear cache</button>
            {cacheMsg && <span className="meta-line">{cacheMsg}</span>}
          </div>
        </section>
      )}
      <p className="meta-line">
        App version {APP_VERSION}, server version {serverVersion || 'checking…'}
        {serverVersion && serverVersion !== APP_VERSION && ' (reload the page to update)'}
      </p>
    </div>
    </>
  );
}

/* ---------- trip ideas (planner results and saved trips) ---------- */
function TripIdea({ pick, home, saved, onSave, onFlights, onRemove, open: startOpen }) {
  const [open, setOpen] = useState(Boolean(startOpen));
  return (
    <div className="trip-idea">
      <button type="button" className="ti-head" onClick={() => setOpen(v => !v)} aria-expanded={open}>
        <span className="ti-title">
          <b>{pick.city} <span className="flag" aria-hidden="true">{flagOf(pick.country)}</span></b>
          <span className="meta-line">{[pick.airport, pick.cost, pick.weather].filter(Boolean).join(' · ')}</span>
        </span>
        <span className="seg-chev" aria-hidden="true">{open ? '⌃' : '⌄'}</span>
      </button>
      <p className="ti-why">{pick.why}</p>
      <div className="ti-tags">
        {pick.crowds && <span className="ti-tag">{pick.crowds}</span>}
        {pick.food && <span className="ti-tag">Food: {pick.food}</span>}
      </div>
      {open && (
        <>
          <ol className="ti-days">
            {pick.days.map(d => (
              <li key={d.day}><b>Day {d.day}: {d.title}</b><span>{d.plan}</span></li>
            ))}
          </ol>
          {pick.standbyTip && <p className="ti-tip"><InlineIcon name="flights" /> {pick.standbyTip}</p>}
        </>
      )}
      <div className="ti-actions">
        {!open && <button type="button" className="link" onClick={() => setOpen(true)}>Day-by-day plan</button>}
        {onSave && <button type="button" className={saved ? 'link ok-text' : 'link'} disabled={saved} onClick={onSave}>{saved ? '✓ Saved' : 'Save itinerary'}</button>}
        {onFlights && pick.airport && home && home !== pick.airport && (
          <button type="button" className="link" onClick={() => onFlights(pick.airport)}>Flights {home} → {pick.airport}</button>
        )}
        {onRemove && <button type="button" className="link danger-link" onClick={onRemove}>Delete</button>}
      </div>
    </div>
  );
}

/* ---------- Ask Waypoint: a helper that answers from the app's own data (no AI) ----------
 * It understands a few kinds of questions by their words: how to use the app, the next
 * flights on a route after a time, a flight's status, and shared loads for a flight.
 * It remembers the last flight it talked about, so "any loads for that flight?" works.
 * Flight answers use the same cached searches as the rest of the app; loads come from the
 * Requests feed (what people typed in), never from anywhere else.
 */
const HELP = [
  { k: ['add', 'home', 'save', 'plan', 'trip'], a: 'To add a flight to your trips: tap Add flight at the top of Home and enter the flight number, tap + on a result in Routes, or tap Add to trips on a flight you looked up in Flights. A second flight for the same day and route becomes a backup.', tab: 'plan' },
  { k: ['delete', 'remove', 'clear', 'deleting', 'removing', 'cancel', 'trip'], a: 'On Home, press and hold a flight and tap Remove, or open the trip\u2019s ••• and tap Delete trip. To remove several at once, tap Edit next to Trips, pick them (or Select all) and tap Delete. Flights also leave Home by themselves 2 hours after they land.' },
  { k: ['ask', 'request', 'loads', 'someone'], a: 'To ask for loads: open the Requests tab and use "Ask for loads" at the top. Find the flight by route or number, pick it, then ask. Anyone signed in can answer with what they see on their employee travel site.', tab: 'requests' },
  { k: ['share', 'answer', 'post', 'loads', 'give'], a: 'To share loads: tap "Share loads you saw" on a request in the Requests tab, or on a flight\'s loads. Shared loads are deleted the day after the flight.', tab: 'requests' },
  { k: ['shared', 'board', 'best', 'chance', 'green', 'yellow', 'red'], a: 'Routes → Shared loads lists every flight people have shared loads for. Green means 5+ more open seats than people on standby, yellow 0–4, red more people than seats.', tab: 'routes' },
  { k: ['route', 'routes', 'search', 'connection', 'connections', 'stop', 'stops'], a: 'Use the Routes tab: pick From, To and a date, choose Nonstop or 1–3+ stops, then Search flights. More options has round trip, nearby airports, Leaving after and Arriving by. Tap a result for full details or + to add it to your trips.', tab: 'routes' },
  { k: ['status', 'gate', 'delay', 'delayed', 'track', 'flight', 'number'], a: 'Open the Flights tab, type the flight number (like DL1034; the number alone uses your usual airline), pick the day and tap the arrow for live times, gates, the plane and a map. You can also ask me, e.g. "status of DL1034".', tab: 'flight' },
  { k: ['departures', 'arrivals', 'board', 'airport'], a: 'Flights → Departures or Arrivals shows an airport\'s board for a day. Filter by airline and time.', tab: 'flight' },
  { k: ['my flights', 'logbook', 'flew', 'flown', 'history', 'tail', 'aircraft'], a: 'Flights → My flights is your logbook. Import your travel history from your employee travel site, tap "I flew this" on Home or on a looked-up flight, or "+ Add a flight you took". Views: Places, Flights, Aircraft (with tail numbers) and Year.', tab: 'flight' },
  { k: ['import', 'travel history', 'spreadsheet', 'excel', 'past flights', 'pdf', 'printout'], a: 'To add every flight you\u2019ve taken at once: download your travel history (the Excel file) from your employee travel site, or print it and save it as a PDF. Then open Flights → My flights → Import your travel history, choose the file, tick whose flights to add (or Everyone) and tap Add. The places you flew to go on My map too. The file stays on your phone; only each flight\u2019s number, date and route are saved.', tab: 'flight' },
  { k: ['map', 'places', 'visited', 'been', 'countries'], a: 'The Map tab shows places you\'ve been. Type an airport or city, pick it, then tap "Add to map". Importing your travel history in My flights adds the places you flew to.', tab: 'map' },
  { k: ['appearance', 'settings', 'profile', 'dark', 'light', 'mode', 'theme', 'color', 'icon', 'sign', 'out'], a: 'Tap your profile picture at the top left for icon color, Appearance (System, Light, Dark), your home airport and airline, All settings, Help, and Sign out.' },
  { k: ['home', 'airport', 'default', 'airline', 'usual'], a: 'Set your home airport and usual airline from your profile picture (top left) → Your defaults. Routes and Flights start from them, and they\u2019re saved on your account.' },
  { k: ['offline', 'signal', 'internet', 'wifi'], a: 'Waypoint works without signal: your trips, gates, My flights and the map are saved on the phone and open offline. Live times update when you are back online.' },
  { k: ['plan', 'b', 'backup', 'cancelled', 'misconnect'], a: 'When a flight on Home is cancelled, 30+ minutes late, will miss its connection or looks Heavy, a Plan B box appears on the trip with the next flights to your destination. Notifications also warn you about tight connections.' },
  { k: ['checklist', 'list', 'reminder', 'remind'], a: 'Each trip on Home has a checklist (the trip\u2019s ••• → Checklist and travel companions): list for the flight, check in, dress code, passport for trips abroad, leave for the airport. Tick them off, add any to your calendar, or add your own.' },
  { k: ['companion', 'companions', 'together', 'friend', 'family'], a: 'Open the trip\u2019s ••• → Checklist and travel companions, tap "Send to a travel companion" and enter their Waypoint email. It lands in their bell and one tap adds it to their Home. Then "I got on" or "Didn\u2019t get on" tells everyone on the trip.' },
  { k: ['price', 'fare', 'watch', 'drop', 'cheap', 'ticket', 'paid'], a: 'Tap "Check ticket price" on a flight for today\u2019s Google Flights price for a paid ticket, then "Alert me if it drops" to watch it. Waypoint checks about once a day. Manage them in Settings → Ticket price alerts.' },
  { k: ['anywhere', 'destinations', 'spontaneous', 'where can i go', 'where can i fly'], a: 'Routes → Anywhere shows every nonstop from your airport on a day, the best standby chances first. Tap a city to see its flights.' },
  { k: ['tax', 'taxes', 'zed', 'cost', 'fees', 'how much', 'non rev'], a: 'Routes → Non-rev cost estimates what you pay to fly on your pass: Delta non-rev (taxes only on flights coming back into the US) or ZED on another airline (a fare per flight by distance zone and the airline\u2019s Low/Medium/High level, plus taxes). One way, round trip or multi-city. On Home, a trip\u2019s ••• → Estimate non-rev cost fills it in.' },
  { k: ['year', 'review', 'stats', 'miles'], a: 'Flights → My flights → Year shows your year in flights: miles, hours, airports, countries, your longest flight and favorite plane. Share it as a picture.' },
  { k: ['home screen', 'screen', 'install', 'homescreen', 'icon', 'add'], a: 'To use Waypoint like an app on iPhone: in Safari tap the menu button in the address bar, then Share, then Add to Home Screen (under View More if you don\u2019t see it), keep Open as Web App on and tap Add. Open it from the new icon. Settings → Add to Home Screen shows the steps.' },
  { k: ['lookups', 'limit', 'paused', 'quota', 'lookup'], a: 'Flight data is shared by everyone and has a monthly allowance. Each person gets a number of live lookups a day (searches, status, boards that need fresh data); results someone looked up recently are free. If the month\u2019s data runs out, live lookups pause until the 1st, but saved results and Home keep working. Settings shows your lookups left today.' },
  { k: ['face', 'faceid', 'touch', 'passkey', 'biometric'], a: 'Sign in with Face ID: open your profile icon → All settings → Your account → Turn on Face ID. After that, tap "Sign in with Face ID" on the sign-in screen instead of waiting for an email code. Your face never leaves your phone; email codes still work.' },
  { k: ['credits', 'claude', 'credit'], a: 'When the admin has turned on Claude, trip plans from Ask Waypoint use a few Claude credits each (1 credit is about 1 cent). Everyone (the admin too, if they set a limit) gets a monthly allowance; each plan tells you how many it used and how many are left, and Settings → Claude credits shows the total. When they run out, trip ideas come from the free built-in guide until the 1st of next month.' },
  { k: ['alerts', 'notifications', 'notify', 'push'], a: 'Notifications are on automatically for every flight on Home (delays, gate changes, cancellations). Far from departure they’re checked every 30 minutes, then every 10 in the last 3 hours. For another flight, look it up in Flights and tap Alert me. For requests, choose Notify me in the Requests tab. On iPhone, add Waypoint to your Home Screen first.' },
  { k: ['family', 'share', 'link'], a: 'On Home, open a trip\u2019s ••• and tap Share with family to copy a link that shows your flights and live times without signing in.' },
  { k: ['estimate', 'odds', 'standby', 'light', 'moderate', 'heavy'], a: 'Standby estimates (Light, Moderate, Heavy) are guesses from the day, time, season and plane size, not real loads. Real loads are only on your employee travel site, or shared by others in Requests.' },
  { k: ['travel', 'site', 'employee', 'check', 'loads'], a: 'Tap Check loads on a trip or a flight: Waypoint copies the flight number and opens your employee travel site, where you search the route and date. When you come back it asks what you saw (open seats, people ahead of you) and shows whether you\u2019d get on. Only you can see your numbers. Change which site opens in All settings → Employee travel site.' },
  { k: ['plan', 'trip', 'itinerary', 'vacation', 'ideas', 'saved'], a: 'Ask me to plan a trip, like "plan a trip somewhere sunny and not too busy with good food under $1500". I ask a few quick questions, suggest three places with a day-by-day plan, and you can save the one you like. Saved trips are in Map → Saved trips.', tab: 'map' },
  { k: ['red eye', 'redeye', 'overnight', 'moon'], a: 'A red-eye leaves between 9 PM and 3 AM and lands the next morning after up to 8 hours in the air. Longer flights through the night are marked Overnight. Both get a small moon on flight cards, results and Home.' },
  { k: ['time format', 'clock', '24 hour', '12 hour', 'military time'], a: 'Times show as 1:05 PM or 13:05: change it in your profile picture → All settings → Appearance → Time format. It\u2019s saved on your account, and notifications follow it.', tab: 'settings' },
  { k: ['leave for the airport', 'be at the airport', 'get to the airport', 'how early', 'airport time', 'leave for', 'arrive at the airport'], a: 'On travel day Home\u2019s board says when to be at the airport ("Be there by 4:45 PM"): 2 hours before the flight, 3 going abroad. Change it in All settings → Defaults → Be at the airport. In the iPhone app, "When should I leave?" adds the drive there.' },
  { k: ['late', 'why is', 'reason', 'holding'], a: 'When Waypoint knows why a flight is late, Home\u2019s board, the flight\u2019s screen and its notifications say so: the plane coming in late, a delay program at the airport, or the weather. If no reason is known, it says nothing rather than guess.' },
  { k: ['got on', 'cleared', 'didn t get on', 'did not get on', 'bumped', 'made it'], a: 'Tell Home how it went: after a flight leaves, the board asks "Did you get on?". Tap Got on or Didn\u2019t get on, and Home follows the plan you\u2019re on (or shows the next one). Those taps stay on your phone.' },
  { k: ['seat map', 'seats', 'seat', 'open seats'], a: 'Open seats and the standby list are on your employee travel site: tap Check loads, then tell Waypoint what you saw. "See the seat map" on a future flight shows the airline\u2019s paid seat map, which isn\u2019t loads.' },
  { k: ['weather', 'rain', 'snow', 'storm', 'storms', 'forecast'], a: 'Home shows the weather where each flight lands, and a flight\u2019s screen (Flights tab) has the weather at both airports. Storms are flagged.' },
  { k: ['help', 'support', 'contact', 'question'], a: 'Help has answers about every part of Waypoint, and you can write to support from there: profile picture → Help & support.', tab: 'help' },
  { k: ['what are loads', 'loads mean', 'what is a load', 'load factor'], a: 'Loads are how full a flight is: open seats in each cabin and how many people are listed for standby. Only your employee travel site has them. Waypoint\u2019s Light, Moderate and Heavy are estimates, and Requests has loads other people shared.' },
  { k: ['price', 'fare', 'fares', 'cost'], a: 'Prices on Routes are recent fares from Aviasales and say "from" because yours could be higher. They\'re a guide only.' },
];
// Short words that look like airline codes ("at 6", "on 5"); only count them typed as DL1234.
const NOT_AIRLINE = new Set(['AT', 'ON', 'IN', 'TO', 'IS', 'IT', 'OR', 'AN', 'AS', 'AM', 'PM', 'BY', 'OF', 'MY', 'UP', 'NO', 'SO', 'DO', 'GO', 'BE', 'HE', 'WE', 'ME', 'US', 'IF']);
const MONTHS = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
const WEEKDAYS = ['sunday', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday'];

function parseDate(t) {
  const s = t.toLowerCase();
  if (/\btomorrow\b/.test(s)) return todayISO(1);
  if (/\btoday\b|\btonight\b/.test(s)) return todayISO();
  const wd = WEEKDAYS.findIndex(w => new RegExp(`\\b${w}\\b`).test(s));
  if (wd >= 0) { const diff = (wd - new Date().getDay() + 7) % 7; return todayISO(diff); }
  let m = s.match(/\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+(\d{1,2})\b/);
  let mon, day;
  if (m) { mon = MONTHS.indexOf(m[1]) + 1; day = Number(m[2]); }
  else if ((m = s.match(/\b(\d{1,2})\/(\d{1,2})\b/))) { mon = Number(m[1]); day = Number(m[2]); }
  if (!mon || !day || day > 31) return null;
  const now = new Date();
  let y = now.getFullYear();
  const iso = `${y}-${pad(mon)}-${pad(day)}`;
  if (iso < todayISO(-1)) y += 1;
  return `${y}-${pad(mon)}-${pad(day)}`;
}
// "after 6:17 am", "before 5pm", "after 18:30"
function parseTime(t) {
  const m = t.toLowerCase().match(/\b(after|before|from|past|around|at)\s+(\d{1,2})(?::?(\d{2}))?\s*(a\.?m\.?|p\.?m\.?)?/);
  if (!m) return null;
  let h = Number(m[2]);
  const min = Number(m[3] || 0);
  const ap = (m[4] || '').replace(/\./g, '');
  if (ap === 'pm' && h < 12) h += 12;
  if (ap === 'am' && h === 12) h = 0;
  if (h > 23 || min > 59) return null;
  return { dir: m[1] === 'before' ? 'before' : 'after', hm: `${pad(h)}:${pad(min)}` };
}
const fmt12 = hm => tm(hm) || '';
function parseFlight(t) {
  const m = t.match(/\b([A-Za-z]{2}|[A-Za-z]\d|\d[A-Za-z])\s?(\d{1,4})\b/g) || [];
  for (const x of m) {
    const mm = x.match(/^([A-Za-z0-9]{2})(\s?)(\d{1,4})$/);
    if (!mm) continue;
    const al = mm[1].toUpperCase();
    // "at 6" or "on 12": a word, not a flight. "AT 6" or "at6" is still taken as a flight.
    if (NOT_AIRLINE.has(al) && (mm[2] || mm[1] !== al)) continue;
    if (places.airlineBy.has(al) || AIRLINE_NAMES[al]) return al + mm[3];
  }
  return null;
}
// Airports by code ("ATL") or city ("atlanta", "new york") after "from"/"to", or "ATL to JFK".
const EVERYDAY3 = new Set('get add day can bus eat dad kid sit run the and for you all any out one two now see use say ask try way off new old big bag car pay buy fly job mom put set has had was are not but yes let got her him his its our own too why who how may did end few far fun hot low top win air'.split(' '));
// What people call a city instead of its name.
const PLACE_NICKNAMES = { la: 'LAX', sf: 'SFO', 'san fran': 'SFO', nyc: 'JFK', 'new york city': 'JFK', dc: 'DCA', 'washington dc': 'DCA', philly: 'PHL', nola: 'MSY', 'twin cities': 'MSP' };
const wordsOf = v => norm(v).replace(/[\s\-/(),.'’]+/g, ' ').trim();
function airportFrom(text) {
  const raw = text.trim().replace(/[?.!,]+$/, '').replace(/\s+airport$/i, '').replace(/^the\s+/i, '');
  if (!raw) return null;
  const Q = raw.toUpperCase();
  if (/^[A-Z]{3}$/.test(Q) && places.airportBy.has(Q) && !EVERYDAY3.has(raw)) return Q;
  const t = wordsOf(raw);
  if (PLACE_NICKNAMES[t] && places.airportBy.has(PLACE_NICKNAMES[t])) return PLACE_NICKNAMES[t];
  // In a sentence the words must be whole words of the city or airport name: "to vegas" is Las Vegas and "to salt
  // lake" Salt Lake City, but "going to rain" isn't Rainbow Lake (the boxes' type-ahead matches the start of a name).
  // With two words or more the last may be cut short ("salt lake c").
  const fits = name => {
    const n = ` ${wordsOf(name)} `;
    return n.includes(` ${t} `) || (t.includes(' ') && n.includes(` ${t}`));
  };
  const top = searchPlaces('airport', raw, 40).filter(r => fits(r[1]) || fits(r[2]));
  return top.length ? top[0][0] : null;
}
function parseRoute(t, home) {
  const stop = '(?=\\s+(?:to|after|before|on|at|around|tomorrow|today|tonight|this|next|in|with|nonstop|direct|for|by|leaving|departing|monday|tuesday|wednesday|thursday|friday|saturday|sunday|jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)\\b|[?.!,]|$)';
  let m = t.match(new RegExp(`\\bfrom\\s+(.+?)\\s+to\\s+(.+?)${stop}`, 'i'));
  if (m) return { from: airportFrom(m[1]), to: airportFrom(m[2]) };
  m = t.match(/\b([A-Za-z]{3})\s*(?:to|-|→|>)\s*([A-Za-z]{3})\b/);
  // "get to dad" is two airport codes too: an everyday word counts only typed in capitals.
  if (m && !(EVERYDAY3.has(m[1]) || EVERYDAY3.has(m[2]))) {
    const a = m[1].toUpperCase(), b = m[2].toUpperCase();
    if (places.airportBy.has(a) && places.airportBy.has(b)) return { from: a, to: b };
  }
  // "I want to go to Rome": try each "to …" from the last one back.
  if (home) {
    for (const x of [...t.matchAll(/\bto\s+/gi)].reverse()) {
      m = t.slice(x.index + x[0].length).match(new RegExp(`^(.+?)${stop}`, 'i'));
      const to = m && airportFrom(m[1]);
      if (to && to !== home) return { from: home, to };
    }
  }
  return null;
}
const hasWord = (t, words) => words.some(w => new RegExp(`\\b${w}\\b`, 'i').test(t));

function answerHelp(t) {
  const words = t.toLowerCase().replace(/[^a-z\s]/g, ' ').split(/\s+/).filter(Boolean);
  // "trips" finds "trip"; a keyword with a space ("home screen") must appear as that phrase.
  const stems = words.map(w => (w.length > 3 && w.endsWith('s') && !w.endsWith('ss') ? w.slice(0, -1) : w));
  const text = ` ${words.join(' ')} `;
  const has = k => (k.includes(' ') ? text.includes(` ${k} `) : words.includes(k) || stems.includes(k));
  let best = null, score = 0;
  HELP.forEach(h => {
    // The first word of each topic is its main one ("delete", "map") and counts most.
    const s = h.k.reduce((n, k, i) => n + (has(k) ? (i === 0 ? 3 : 1) : 0), 0);
    if (s > score) { score = s; best = h; }
  });
  return score ? best : null;
}

const ASSIST_START = [
  'Plan a trip somewhere sunny, not too busy, with good food',
  'When is the next flight from ATL to JFK after 6:17 am?',
  'Status of DL1034',
  'Any loads for that flight?',
  'How do I ask for loads?',
];

function Assistant({ settings, onClose, onGo, onOpenFlight, onAddPlan, inPlan, onAsk, chat, setChat, savedTrips = [], onSaveTrip, onFindFlights, onHelp }) {
  usePlaces();
  useEscape(onClose);
  const [text, setText] = useState('');
  const [busy, setBusy] = useState(false);
  const listRef = React.useRef(null);
  // In the iPhone app's sheet: the chat is drawn, so the app lifts its outline off it (AskChat in WebTab.swift).
  useEffect(() => {
    if (!ASK_SHEET) return;
    const t = setTimeout(() => { try { window.webkit?.messageHandlers?.wp?.postMessage({ askReady: true }); } catch {} }, 60);
    return () => clearTimeout(t);
  }, []);
  const ctx = React.useRef(chat.ctx || {});
  useEffect(() => { listRef.current?.scrollTo({ top: listRef.current.scrollHeight, behavior: 'smooth' }); }, [chat.msgs.length, busy]);
  const say = (msg) => setChat(c => ({ ...c, msgs: [...c.msgs, msg], ctx: { ...ctx.current } }));
  const remember = seg => { ctx.current.flight = seg; };
  const canSearch = settings.hasAirLabs || settings.hasAdb;

  async function nextFlights(t, route) {
    const date = parseDate(t) || ctx.current.date || todayISO();
    const when = parseTime(t);
    const stops = /\b(1|one)\s*stop|connect/i.test(t) ? 1 : 0;
    const airline = (() => {
      const m = t.match(/\bon\s+([a-z ]+?)(?:\s+(?:after|before|from|tomorrow|today)|[?.!]|$)/i);
      if (!m) return '';
      const hit = searchPlaces('airline', m[1].trim(), 1);
      return hit.length ? hit[0][0] : '';
    })();
    if (!canSearch) return say({ from: 'bot', text: "Flight searches aren't set up yet. The admin needs to add the flight data key." });
    const d = await apiCached('/api/search', {
      from: route.from, to: route.to, date, maxStops: stops, airline,
      maxHours: settings.maxHours, minConnect: settings.minConnect, maxLayover: settings.maxLayover,
      breadth: settings.breadth, connect: settings.connect, maxAgeDays: settings.maxAgeDays,
      hideDeparted: '0', verify: settings.verifyRoutes && !settings.saver ? '1' : '0',
    }, settings, 6 * 3600e3);
    let list = d.itineraries.slice().sort((a, b) => a.depAbs - b.depAbs);
    const isToday = date === todayISO();
    const cutoff = when ? when.hm : null;
    const first = it => it.legs[0];
    if (cutoff && when.dir === 'after') list = list.filter(it => first(it).depTime > cutoff);
    else if (cutoff && when.dir === 'before') list = list.filter(it => first(it).depTime < cutoff).reverse();
    else if (isToday && !hasWord(t, ['first', 'earliest', 'all'])) list = list.filter(it => !it.depAbs || it.depAbs > Date.now());
    const last = hasWord(t, ['last', 'latest']);
    if (last) list = list.slice(-3).reverse();
    const shown = list.slice(0, 4);
    ctx.current.date = date;
    const kind = stops ? 'flights (up to 1 stop)' : 'nonstop flights';
    const whenTxt = cutoff ? ` ${when.dir} ${fmt12(cutoff)}` : isToday && !last ? ' still to leave' : '';
    if (!shown.length) {
      const all = d.itineraries.slice().sort((a, b) => a.depAbs - b.depAbs);
      const lastOne = all[all.length - 1];
      return say({
        from: 'bot',
        text: `I couldn't find ${kind} from ${route.from} to ${route.to}${whenTxt} ${onDay(date)}.` +
          (lastOne ? ` The last one that day leaves at ${fmt12(first(lastOne).depTime)} (${lastOne.legs.map(l => l.flight).join(' + ')}).` : '') +
          (stops ? '' : ' Try "with 1 stop", or another day.'),
      });
    }
    const segsList = shown.map(it => it.legs.map(toSeg));
    remember(segsList[0][0]);
    ctx.current.list = segsList;
    say({
      from: 'bot',
      text: `${last ? 'Last' : 'Next'} ${kind} from ${route.from} to ${route.to}${whenTxt} ${onDay(date)}:`,
      trips: segsList,
      foot: 'Times are local. Ask "any loads for that flight?" about the first one, or tap a flight.',
    });
  }

  async function flightStatus2(seg) {
    if (!canSearch) return say({ from: 'bot', text: "Flight lookups aren't set up yet. The admin needs to add the flight data key." });
    const d = await apiCached('/api/flight', { flight: seg.flight, date: seg.date }, settings, 5 * 60e3);
    const e = d.legs?.find(x => !seg.dep || x.dep === seg.dep) || d.legs?.[0];
    if (!e) return say({ from: 'bot', text: d.message || `I couldn't find ${seg.flight} ${onDay(seg.date)}.` });
    const s = { ...segsFromFlight(d).find(x => x.dep === e.dep), date: seg.date };
    remember(s);
    const st = statusOfLeg(e);
    const t = e.times || {};
    const dep = fmtTime(t.actDep || t.estDep) || e.airlineSchedule?.schedDep || fmtTime(t.schedDep);
    const arr = fmtTime(t.actArr || t.estArr) || e.airlineSchedule?.schedArr || fmtTime(t.schedArr);
    const g = e.gates || {};
    const bits = [
      `${st.label}.`,
      dep ? `${t.actDep ? 'Left' : 'Leaves'} ${e.dep} at ${fmt12(dep)}${g.depGate ? ` from gate ${g.depGate}` : ''}${g.depTerminal ? ` (terminal ${g.depTerminal})` : ''}.` : '',
      arr ? `${t.actArr ? 'Arrived' : 'Arrives'} ${e.arr} at ${fmt12(arr)}${g.arrGate ? `, gate ${g.arrGate}` : ''}.` : '',
      e.aircraft?.name || e.aircraft?.type ? `Plane: ${e.aircraft.name || e.aircraft.type}${e.aircraft.reg ? ` (${e.aircraft.reg})` : ''}.` : '',
    ].filter(Boolean);
    say({ from: 'bot', text: `${seg.flight} ${e.dep} → ${e.arr}, ${dayLabel(seg.date)}: ${bits.join(' ')}`, trips: [[s]] });
  }

  async function loadsAnswer(seg) {
    const feed = (await refreshLoads(true)) || [];
    const r = loadsFor(feed, seg) || (!seg.date ? feed.find(x => x.flight === seg.flight) : null);
    const day = seg.date ? ` ${onDay(seg.date)}` : '';
    if (!r || !r.answers.length) {
      return say({
        from: 'bot',
        text: r ? `${seg.flight}${day} has a request for loads, but nobody has answered yet.`
          : `Nobody has shared loads for ${seg.flight}${day} yet.`,
        ask: r ? null : seg,
        foot: 'Loads come only from what people share in Requests. Your employee travel site has the real numbers.',
      });
    }
    const a = r.answers[r.answers.length - 1];
    const ch = loadChance(a);
    const parts = [a.first != null && `First ${a.first}`, a.comfort != null && `Comfort+ ${a.comfort}`, a.main != null && `Main ${a.main}`,
      a.standby != null && `${a.standby} on standby`].filter(Boolean).join(' · ');
    say({
      from: 'bot',
      text: `Latest shared loads for ${r.flight} ${r.dep} → ${r.arr}, ${dayLabel(r.date)}: ${parts || 'a note only'}${a.note ? ` ("${a.note}")` : ''}. ` +
        `${ch ? `${ch.label}: ${ch.detail}. ` : ''}Shared by ${a.byName}, ${ago(a.at)}.` +
        (r.answers.length > 1 ? ` ${r.answers.length} answers in total; see the Requests tab.` : ''),
      tone: ch?.level,
    });
  }

  /* ---- trip planner: a few quick questions, then ideas with itineraries ---- */
  async function runPlanner(extra = {}) {
    const pl = ctx.current.planner;
    track('ask:trip');
    const d = await fetch('/api/trip-plan', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ text: pl.text, answers: pl.answers, home: settings.homeAirport || '', ...extra }),
    }).then(async r => { const j = await r.json(); if (!r.ok) throw new Error(j.error || 'Trip planner unavailable'); return j; });
    if (d.ask) {
      // Asked the same thing again after a typed answer: take "doesn't matter" and move on.
      if (pl.asked === d.ask.key && pl.typed) { pl.answers[d.ask.key] = d.ask.options[d.ask.options.length - 1][0]; pl.typed = false; return runPlanner(extra); }
      pl.asked = d.ask.key; pl.typed = false;
      return say({ from: 'bot', text: d.ask.question, planAsk: d.ask });
    }
    ctx.current.planner = null;
    say({
      from: 'bot',
      text: d.source === 'claude' ? (d.summary || 'Here are three ideas, planned with Claude:') : (d.fit || 'Here are three ideas that fit, from Waypoint’s travel guide:'),
      plan: { picks: d.picks, source: d.source, prefs: d.prefs },
      foot: [d.note || (d.source === 'claude' ? 'Planned by Claude. Check details before you go.'
        : 'Typical weather and seasons, not a forecast. Tap a place for its day-by-day plan.'), creditLine(d.credits)].filter(Boolean).join(' '),
    });
  }
  async function answerPlan(key, value, label) {
    const pl = ctx.current.planner;
    if (!pl || busy) return;
    setChat(c => ({ ...c, msgs: [...c.msgs, { from: 'me', text: label }] }));
    setBusy(true);
    try {
      if (key === '__skip') await runPlanner({ skip: true });
      else { pl.answers[key] = value; await runPlanner(); }
    } catch (err) { say({ from: 'bot', text: `Something went wrong: ${err.message}` }); }
    setBusy(false);
  }

  async function reply(t) {
    const lower = t.toLowerCase();
    // In the middle of planning: a typed reply answers the last question.
    if (ctx.current.planner && !/^(stop|cancel|never ?mind)\b/.test(lower)) {
      ctx.current.planner.text += ` ${t}`;
      ctx.current.planner.typed = true;
      return runPlanner();
    }
    if (ctx.current.planner) { ctx.current.planner = null; return say({ from: 'bot', text: 'OK, stopped planning. Ask me anything else.' }); }
    if (/\b(plan (a |my |me a )?(trip|vacation|getaway|holiday)|trip ideas?|where should (i|we) (go|travel|fly)|somewhere (with|that|warm|sunny|cheap|quiet|to)|recommend (a |some )?(place|destination|trip)|vacation ideas?|getaway|holiday ideas?)\b/.test(lower)) {
      ctx.current.planner = { text: t, answers: {} };
      return runPlanner();
    }
    const flightNo = parseFlight(t);
    const route = parseRoute(t, settings.homeAirport);
    const date = parseDate(t);
    const pick = lower.match(/\b(?:the\s+)?(first|second|third|1st|2nd|3rd|#?[1-4])\b(?:\s+one)?/);
    const fromList = () => {
      if (!ctx.current.list || !pick) return null;
      const i = { first: 0, '1st': 0, second: 1, '2nd': 1, third: 2, '3rd': 2 }[pick[1]] ?? Number(pick[1].replace('#', '')) - 1;
      return ctx.current.list[i]?.[0] || null;
    };
    const refersBack = /\b(that|this|it|same)\b/.test(lower) || pick;
    const target = flightNo ? { flight: flightNo, airline: flightNo.slice(0, 2), date: date || ctx.current.flight?.date || todayISO() }
      : (refersBack && (fromList() || ctx.current.flight)) || null;

    if (/^(hi|hello|hey|yo|good (morning|afternoon|evening))\b/.test(lower)) {
      return say({ from: 'bot', text: 'Hi! Ask me about flights, loads, or how to use Waypoint.', chips: ASSIST_START });
    }
    if (/\b(thanks|thank you|thx|ty)\b/.test(lower)) return say({ from: 'bot', text: 'Anytime. Safe travels!' });

    const wantsLoads = hasWord(lower, ['loads', 'load', 'seats', 'open seats', 'standby list', 'nonrev', 'non-rev', 'space']) && !hasWord(lower, ['how do i', 'how to', 'how can']);
    const wantsStatus = hasWord(lower, ['status', 'on time', 'delayed', 'delay', 'late', 'gate', 'where is', 'landed', 'departed', 'cancelled', 'canceled', 'tail', 'plane']);
    const wantsFlights = route && (hasWord(lower, ['next', 'flights', 'flight', 'first', 'last', 'latest', 'earliest', 'after', 'before', 'when', 'what', 'any', 'nonstop', 'direct']) || true);
    const howTo = /\b(how|where|what is|what's|what are|what does|what do|mean|means|meaning|can i|do i|help|explain)\b/.test(lower);

    if (wantsLoads && !howTo) {
      if (!target) return say({ from: 'bot', text: 'Which flight? Say a flight number, like "loads for DL1034 tomorrow", or ask me for flights on a route first.' });
      if (!target.dep && ctx.current.flight && ctx.current.flight.flight === target.flight) Object.assign(target, { dep: ctx.current.flight.dep, arr: ctx.current.flight.arr, time: ctx.current.flight.time });
      remember({ ...ctx.current.flight, ...target });
      return loadsAnswer(target);
    }
    if (wantsStatus && target && !howTo) return flightStatus2(target);
    if (route && route.from && route.to && !howTo) return nextFlights(t, route);
    if (route && (!route.from || !route.to)) return say({ from: 'bot', text: "I couldn't tell which airports you mean. Try codes, like \"next flight from ATL to JFK after 6 pm\"." });
    if (flightNo && !howTo) return flightStatus2(target);
    const h = answerHelp(t);
    if (h) return say({ from: 'bot', text: h.a, go: h.tab, help: t });
    return say({
      from: 'bot',
      text: "I'm not sure about that one. I can find flights on a route, check a flight's status, look up shared loads, or explain how to use the app. Try one of these, or search Help:",
      chips: ASSIST_START, help: t,
    });
  }

  async function send(q) {
    const t = (q ?? text).trim();
    if (!t || busy) return;
    track('ask:chat');
    setText('');
    setChat(c => ({ ...c, msgs: [...c.msgs, { from: 'me', text: t }] }));
    setBusy(true);
    try { await reply(t); } catch (err) { say({ from: 'bot', text: `Something went wrong: ${err.message}` }); }
    setBusy(false);
  }

  const tripRow = (segs, i) => {
    const s = segs[0], l = segs[segs.length - 1];
    const added = inPlan(segs);
    return (
      <div key={i} className="as-trip">
        <button type="button" className="as-trip-main" onClick={() => { remember(s); onOpenFlight(s); }}>
          <AirlineLogo code={s.airline || s.flight.slice(0, 2)} size={26} />
          <span>
            <b>{fmt12(s.time)}</b> → {fmt12(l.arrTime)}{l.arrDate && l.arrDate !== s.date ? ' +1' : ''}
            <span className="meta-line">{segs.map(x => x.flight).join(' + ')} · {s.dep} → {l.arr}{segs.length > 1 ? ` · ${segs.length - 1} stop` : ''}</span>
          </span>
        </button>
        <button type="button" className={added ? 'plus-btn added' : 'plus-btn'} disabled={added} aria-label={added ? 'In your trips' : 'Add to trips'}
          onClick={() => onAddPlan({ segments: segs })}>{added ? '✓' : '+'}</button>
      </div>
    );
  };

  return (
    <div className="assist" role="dialog" aria-label="Ask Waypoint">
      <div className="assist-head">
        <b>Ask Waypoint</b>
        <span className="meta-line">Answers from Waypoint's flight data and shared loads</span>
        <button type="button" className="pm-close" aria-label="Close" onClick={onClose}>✕</button>
      </div>
      <div className="assist-list" ref={listRef}>
        {chat.msgs.map((m, i) => (
          <div key={i} className={`as-msg ${m.from === 'me' ? 'me' : 'bot'}${m.tone ? ` tone-${m.tone}` : ''}`}>
            <div className="as-bubble">
              <p>{m.text}</p>
              {m.trips && <div className="as-trips">{m.trips.map(tripRow)}</div>}
              {m.ask && (m.ask.dep ? (
                <button type="button" className="loads-btn" onClick={() => onAsk(m.ask)}>Ask for loads on {m.ask.flight}</button>
              ) : (
                <button type="button" className="link" onClick={() => onGo('requests')}>Ask for loads in Requests ›</button>
              ))}
              {m.go && <button type="button" className="link" onClick={() => { onGo(m.go); }}>Take me there ›</button>}
              {m.help && onHelp && <button type="button" className="link" onClick={() => onHelp(m.help)}>Search Help for this ›</button>}
              {m.foot && <p className="as-foot">{m.foot}</p>}
            </div>
            {m.chips && (
              <div className="as-chips">
                {m.chips.map(c => <button type="button" key={c} className="chip" onClick={() => send(c)}>{c}</button>)}
              </div>
            )}
            {m.planAsk && i === chat.msgs.length - 1 && (
              <div className="as-chips">
                {m.planAsk.options.map(([v, l]) => (
                  <button type="button" key={String(v)} className="chip" onClick={() => answerPlan(m.planAsk.key, v, l)}>{l}</button>
                ))}
                <button type="button" className="chip chip-quiet" onClick={() => answerPlan('__skip', null, 'Skip the questions')}>Skip the questions</button>
              </div>
            )}
            {m.plan && (
              <div className="plan-picks">
                {m.plan.picks.map((pk, k) => (
                  <TripIdea key={k} pick={pk} home={settings.homeAirport} saved={savedTrips.some(x => x.city === pk.city && x.days.length === pk.days.length)}
                    onSave={() => onSaveTrip(pk, m.plan)} onFlights={onFindFlights} />
                ))}
              </div>
            )}
          </div>
        ))}
        {busy && <div className="as-msg bot"><div className="as-bubble as-typing"><i /><i /><i /></div></div>}
      </div>
      <form className="assist-input" onSubmit={e => { e.preventDefault(); send(); }}>
        <input value={text} onChange={e => setText(e.target.value)} placeholder="Ask about a flight, loads or the app"
          enterKeyHint="send" autoComplete="off" />
        <button type="submit" className="send-btn" disabled={!text.trim() || busy} aria-label="Send">
          <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M12 19V5M5 12l7-7 7 7" /></svg>
        </button>
      </form>
    </div>
  );
}

/* ---------- notification bell ---------- */
const timeAgo = at => {
  const m = Math.max(0, Math.round((Date.now() - at) / 60000));
  if (m < 1) return 'just now';
  if (m < 60) return `${m} min ago`;
  const h = Math.round(m / 60);
  if (h < 24) return `${h}h ago`;
  const d = Math.round(h / 24);
  return d === 1 ? 'yesterday' : `${d} days ago`;
};
const NOTE_ICON = { answer: '✈︎', request: '?', alert: '!', news: '★', feedback: '✎', support: '✉︎' };

// Unread count for the badge: checked on open, every minute while visible, and on return.
function useInbox() {
  const [data, setData] = useState({ items: [], unread: 0 });
  const load = () => fetch('/api/inbox').then(r => (r.ok ? r.json() : null)).then(d => d && setData(d)).catch(() => {});
  useEffect(() => {
    load();
    const t = setInterval(() => document.visibilityState === 'visible' && load(), 60000);
    const back = () => document.visibilityState === 'visible' && load();
    document.addEventListener('visibilitychange', back);
    return () => { clearInterval(t); document.removeEventListener('visibilitychange', back); };
  }, []);
  const act = (method, path, body) => fetch(path, {
    method, headers: { 'Content-Type': 'application/json' }, body: body ? JSON.stringify(body) : undefined,
  }).then(r => (r.ok ? r.json() : null)).then(d => d && setData(d)).catch(() => {});
  return {
    ...data, reload: load,
    read: id => act('POST', '/api/inbox/read', { id }),
    remove: id => act('DELETE', `/api/inbox/${encodeURIComponent(id)}`),
  };
}

function NotificationPanel({ inbox, onClose, onGo }) {
  useEscape(onClose);
  const { items, unread } = inbox;
  return (
    <div className="profile-layer" onClick={onClose}>
      <div className="profile-menu notes-menu" role="dialog" aria-label="Notifications" onClick={e => e.stopPropagation()}>
        <div className="pm-head">
          <b className="qa-title">Notifications</b>
          <button type="button" className="pm-close" aria-label="Close" onClick={onClose}>✕</button>
        </div>
        {items.length > 0 && (
          <div className="notes-actions">
            <button type="button" className="link" disabled={!unread} onClick={() => inbox.read('all')}>Mark all as read</button>
            <button type="button" className="link danger-link"
              onClick={async () => { if (await askConfirm(`Clear all ${items.length} notification${items.length === 1 ? '' : 's'}?`, { ok: 'Clear all', danger: true })) inbox.remove('all'); }}>
              Clear all
            </button>
          </div>
        )}
        {items.length === 0 ? (
          <div className="notes-empty">
            <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.6" aria-hidden="true"><path d="M6 16V11a6 6 0 1 1 12 0v5l1.5 2h-15L6 16Zm4 4h4" /></svg>
            <p>No notifications. Answers to your load requests and alerts for trips you watch show up here.</p>
          </div>
        ) : (
          <ul className="notes-list">
            {items.map(n => (
              <li key={n.id} className={n.read ? 'read' : 'unread'}>
                <button type="button" className="note-main" onClick={() => { if (!n.read) inbox.read(n.id); onGo(n.url); }}>
                  <span className={`note-ico k-${n.kind}`} aria-hidden="true">{NOTE_ICON[n.kind] || '•'}</span>
                  <span className="note-text">
                    <b>{n.title}</b>
                    {n.body && <span>{n.body}</span>}
                    <small>{timeAgo(n.at)}{!n.read && ' · New'}</small>
                  </span>
                </button>
                <button type="button" className="note-x" aria-label="Delete notification" onClick={() => inbox.remove(n.id)}>✕</button>
              </li>
            ))}
          </ul>
        )}
        <p className="hint">Flight notifications clear 2 hours after the flight lands; others after 30 days. Flights on Home get phone alerts automatically; requests use Notify me in Requests.</p>
      </div>
    </div>
  );
}

// Solid, rounded icons (one style everywhere: tab bar and header). Cut-outs use even-odd fills,
// so they read on any background.
const ICON = {
  home: <path d="M10.9 3.6a1.8 1.8 0 0 1 2.2 0l7.2 5.7c.45.36.7.9.7 1.47V19a2.2 2.2 0 0 1-2.2 2.2h-3.3V16a2.5 2.5 0 0 0-5 0v5.2H5.2A2.2 2.2 0 0 1 3 19v-8.23c0-.57.26-1.11.7-1.47l7.2-5.7Z" />,
  routes: (
    <>
      <path d="M6.6 16.6c2.6-6.4 8.2-3.6 10.8-9.2" fill="none" stroke="currentColor" strokeWidth="3.2" strokeLinecap="round" />
      <path fillRule="evenodd" d="M5.5 14.9a3.4 3.4 0 1 1 0 6.8 3.4 3.4 0 0 1 0-6.8Zm0 2a1.4 1.4 0 1 0 0 2.8 1.4 1.4 0 0 0 0-2.8ZM18.5 2.3a3.4 3.4 0 1 1 0 6.8 3.4 3.4 0 0 1 0-6.8Zm0 2a1.4 1.4 0 1 0 0 2.8 1.4 1.4 0 0 0 0-2.8Z" />
    </>
  ),
  flights: <path d="M12 2.3c.9 0 1.6.75 1.6 1.65v5.1l6.9 4.05c.3.18.5.5.5.85v1.05c0 .5-.48.85-.96.71L13.6 13.9v4.3l1.95 1.4c.2.15.3.37.3.6v.75c0 .4-.38.68-.76.58L12 20.7l-3.1.83a.6.6 0 0 1-.75-.58v-.75c0-.23.1-.45.3-.6l1.95-1.4v-4.3l-6.44 1.81A.75.75 0 0 1 3 15V13.95c0-.35.2-.67.5-.85l6.9-4.05v-5.1c0-.9.7-1.65 1.6-1.65Z" />,
  map: (
    <>
      <path d="M3 6.4c0-.42.26-.8.66-.95L8 3.8v15.7l-3.64 1.42A1 1 0 0 1 3 19.98Z" />
      <path d="M9.6 3.85 14.4 5.8v15.35l-4.8-1.9Z" />
      <path d="M16 5.85l3.64-1.42A1 1 0 0 1 21 5.37v12.25c0 .42-.26.8-.66.95L16 20.2Z" />
    </>
  ),
  requests: <path fillRule="evenodd" d="M5.2 3.8h13.6A2.2 2.2 0 0 1 21 6v8.9a2.2 2.2 0 0 1-2.2 2.2h-7.6l-4.6 3.6a.9.9 0 0 1-1.45-.71V17.1h-.03A2.2 2.2 0 0 1 3 14.9V6a2.2 2.2 0 0 1 2.2-2.2ZM8 9.2a1.35 1.35 0 1 0 0 2.7 1.35 1.35 0 0 0 0-2.7Zm4 0a1.35 1.35 0 1 0 0 2.7 1.35 1.35 0 0 0 0-2.7Zm4 0a1.35 1.35 0 1 0 0 2.7 1.35 1.35 0 0 0 0-2.7Z" />,
  settings: <path fillRule="evenodd" d="M10.6 2.5h2.8l.5 2.6a7.4 7.4 0 0 1 1.9 1.1l2.5-.9 1.4 2.4-2 1.7a7.6 7.6 0 0 1 0 2.2l2 1.7-1.4 2.4-2.5-.9a7.4 7.4 0 0 1-1.9 1.1l-.5 2.6h-2.8l-.5-2.6a7.4 7.4 0 0 1-1.9-1.1l-2.5.9-1.4-2.4 2-1.7a7.6 7.6 0 0 1 0-2.2l-2-1.7 1.4-2.4 2.5.9a7.4 7.4 0 0 1 1.9-1.1Zm1.4 6.6a2.9 2.9 0 1 0 0 5.8 2.9 2.9 0 0 0 0-5.8Z" transform="translate(0 1)" />,
  info: <path fillRule="evenodd" d="M12 2.5a9.5 9.5 0 1 1 0 19 9.5 9.5 0 0 1 0-19Zm-1.1 8.3v6.4h2.2v-6.4Zm1.1-4.3a1.35 1.35 0 1 0 0 2.7 1.35 1.35 0 0 0 0-2.7Z" />,
  // The header's two thin outlines, in X's plain style (Dec 2026, the user: X's bell is "more subtle and clean"): a
  // rounded chat bubble with a short tail and no dots, and a bell with straight flared sides, a flat base and a small
  // clapper. The iPhone app draws the same shapes (HeaderGlyph in Screen.swift).
  ask: (
    <path fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round"
      d="M14.5 16.75H13.3L9.95 19.88Q9.5 20.3 9.5 19.65V16.75C5.91 16.75 3 13.84 3 10.25C3 6.66 5.91 3.75 9.5 3.75H14.5C18.09 3.75 21 6.66 21 10.25C21 13.84 18.09 16.75 14.5 16.75Z" />
  ),
  bell: (
    <g fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round">
      <path d="M4.25 17.65 5.75 10.15C6.44 6.72 8.72 3.9 12 3.9C15.28 3.9 17.56 6.72 18.25 10.15L19.75 17.65Z" />
      <path d="M9.5 17.65C9.5 19.031 10.619 20.15 12 20.15C13.381 20.15 14.5 19.031 14.5 17.65" />
    </g>
  ),
  plus: <path d="M12 4.5v15M4.5 12h15" fill="none" stroke="currentColor" strokeWidth="2.6" strokeLinecap="round" />,
  clock: <path fillRule="evenodd" d="M12 2.5a9.5 9.5 0 1 1 0 19 9.5 9.5 0 0 1 0-19Zm-1.1 4.6v5.6l4.3 2.6 1.1-1.85-3.2-1.9V7.1Z" />,
  person: <path d="M12 3.2a4.2 4.2 0 1 1 0 8.4 4.2 4.2 0 0 1 0-8.4ZM3.8 19.4c0-3.5 3.7-6.1 8.2-6.1s8.2 2.6 8.2 6.1c0 .75-.6 1.4-1.35 1.4H5.15c-.75 0-1.35-.65-1.35-1.4Z" />,
  check: <path d="M5 12.5l4.5 4.5L19 7.5" fill="none" stroke="currentColor" strokeWidth="2.8" strokeLinecap="round" strokeLinejoin="round" />,
};
const Icon = ({ name }) => <svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true" data-icon={name}>{ICON[name]}</svg>;
// The same solid icons inside buttons and text, in the text's own color (instead of colored emoji).
const InlineIcon = ({ name }) => <svg className="inline-icon" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true" data-icon={name}>{ICON[name]}</svg>;

/* ---------- shell ---------- */
const TABS = [
  {
    id: 'plan', label: 'Home', title: 'Your trips',
    icon: ICON.home,
  },
  {
    id: 'routes', label: 'Routes', title: 'Find routes and connections',
    icon: ICON.routes,
  },
  {
    id: 'departures', hidden: true, label: 'Departures', title: 'Airline departures by airport',
    icon: <path d="M3 20h18M4 14l3.5 1.5L17 11c1.5-.6 3 .2 3 1s-1 1.4-2 1.8L8 18l-4-4Zm6-5L7 5l2-.5 5 3.5" />,
  },
  {
    id: 'flight', label: 'Flights', title: 'Status, gates and boards',
    icon: ICON.flights,
  },
  {
    id: 'map', label: 'Map', title: "Places you've been",
    icon: ICON.map,
  },
  {
    id: 'requests', label: 'Requests', title: 'Ask for and share loads',
    icon: ICON.requests,
  },
  {
    id: 'settings', hidden: true, label: 'Settings', title: 'Account and preferences',
    icon: ICON.settings,
  },
  {
    id: 'help', hidden: true, label: 'Help', title: 'How Waypoint works, and support',
    icon: ICON.info,
  },
];

// Blue area at the top of every screen. On Home it shows the next flight (first choices only,
// with the live delay when Home has one) and three round shortcuts.
const greeting = name => {
  const h = new Date().getHours();
  const part = h < 5 ? 'Good evening' : h < 12 ? 'Good morning' : h < 18 ? 'Good afternoon' : 'Good evening';
  const first = String(name || '').trim().split(/\s+/)[0];
  return first && !first.includes('@') ? `${part}, ${first}` : `${part}!`;
};
const untilText = ms => {
  const min = Math.max(0, Math.round(ms / 60000));
  if (min < 1) return 'now';
  if (min < 48 * 60) return `in ${fmtDur(min)}`;
  return `in ${Math.round(min / 1440)} days`;
};
// Smooth moves between screens (Safari 18+, Chrome): the tapped card grows into the flight screen and
// shrinks back into it on close; tabs cross-fade. Older browsers and Reduce Motion just switch.
let lastTap = null;
document.addEventListener('click', e => {
  const el = e.target && e.target.closest && e.target.closest('.plan-card, .itin, .dep-row, .seg-card, .load-card, .panel, li, button');
  if (el) lastTap = el;
}, true);
const motionOK = () => Boolean(document.startViewTransition) && !window.matchMedia('(prefers-reduced-motion: reduce)').matches;
// to: what the card grows into when it isn't the flight screen (e.g. the page area for the Flights tab).
function transition(update, from, to) {
  if (!motionOK()) { update(); return; }
  const el = from && from.isConnected ? from : null;
  if (el) el.style.viewTransitionName = 'wp-card';
  document.documentElement.classList.add('vt');
  let target = null;
  const t = document.startViewTransition(() => {
    if (el) el.style.viewTransitionName = '';
    ReactDOM.flushSync(update);
    target = el && to ? document.querySelector(to) : null;
    if (target) target.style.viewTransitionName = 'wp-card';
  });
  t.finished.finally(() => { if (target) target.style.viewTransitionName = ''; document.documentElement.classList.remove('vt'); });
}
/* ---------- the board follows your day (Dec 2026, phase 2 of the design plan) ----------
 * One big line answers what matters at this moment, instead of the same four facts all week: days before, the chance
 * ("Moderate, for now"); on the day, when to be at the airport; at the gate, when it boards and the doors close; when
 * it's late, why and what to do; after "Didn't get on" or a cancellation, the next chance; in the air, the landing.
 *   tripNow   which flight of a trip counts now (plans in order; one you didn't get on or that's cancelled is passed)
 *   followed  which trip the board is about
 *   boardOf   what the board says about it
 * The iPhone app has the same rules in DayBoard.swift (same names): keep the two in step.
 */
const outcomeOf = (marks, s) => (marks && marks[segKey(s)] && marks[segKey(s)].outcome) || null;
// One flight as it stands. The server's live times already include the delay; only saved timetable times need it added.
function liveSeg(s, status) {
  const live = status ? liveOfSeg(status, s) : null;
  const delay = (live && live.delay) || 0;
  const time = (live && live.est) || s.time || '';
  // No clock time at all: nothing to say about when, so it counts as a flight without saved times.
  const dep = time ? (live && live.depAbs) || (s.depAbs ? s.depAbs + delay * 60000 : null) : null;
  const arr = (live && live.arrAbs) || (s.depAbs ? (s.arrAbs || s.depAbs) + ((live && live.arrDelay) ?? delay) * 60000 : null);
  return { s, dep, arr, live, time, cancelled: /cancel/i.test(String((live && live.status) || '')) };
}
function tripNow(plan, status, marks, now) {
  const opts = plan.options.map((o, i) => ({ i, segs: o.segments.map(s => liveSeg(s, status)) }))
    .filter(o => o.segs.length && o.segs.every(x => x.dep));
  const read = o => {
    // Not left yet, and a flight of it (this one or a later one) is cancelled: the whole plan is off the table.
    const dead = o.segs[0].dep > now && outcomeOf(marks, o.segs[0].s) !== 'off' && o.segs.find(x => x.cancelled);
    if (dead) return { stop: 'cancelled', x: dead, k: 0 };
    for (let k = 0; k < o.segs.length; k++) {
      const x = o.segs[k];
      if (outcomeOf(marks, x.s) === 'off') return { stop: 'off', x, k };
      if (x.cancelled) return { stop: 'cancelled', x, k };
      if (x.arr > now) return { x, k };
    }
    return { x: o.segs[o.segs.length - 1], k: o.segs.length - 1, done: true };
  };
  const got = opts.find(o => o.segs.some(x => outcomeOf(marks, x.s) === 'on'));
  const passed = [];
  for (const o of got ? [got] : opts) {
    const r = read(o);
    const here = { plan, opts, passed, i: o.i, segs: o.segs, x: r.x, k: r.k };
    if (r.stop) {
      passed.push({ i: o.i, segs: o.segs, x: r.x, why: r.stop });
      // On the way already: the trip's other plans start at the first airport, so they're no help from here.
      if (r.k > 0) return { ...here, x: null, over: true, stuck: r.x.s.dep };
      continue;
    }
    // Left before the one you were waiting for: you weren't on it.
    const last = passed[passed.length - 1];
    if (last && r.x.dep <= now && o.segs[0].dep < last.segs[0].dep) continue;
    const on = outcomeOf(marks, r.x.s) === 'on';
    if (r.done) {
      // Down already, and nobody said whether you were on it: worth asking only while another plan is still to leave.
      const more = !got && opts.some(q => q.i !== o.i && !passed.some(p => p.i === q.i) && !q.segs.some(x => x.cancelled)
        && q.segs[0].dep > now && q.segs[0].dep - r.x.arr < 24 * 3600e3);
      return more ? { ...here, ask: true, landed: true } : null;
    }
    return { ...here, on, ask: !on && r.x.dep <= now };
  }
  return passed.length ? { plan, opts, passed, over: true } : null;
}
function followed(plans, status, marks, now = Date.now()) {
  const all = plans.map(p => tripNow(p, status, marks, now)).filter(Boolean)
    .map(r => ({ ...r, when: r.over ? r.passed[r.passed.length - 1].x.dep : r.x.dep }))
    .filter(r => !r.over || now < r.when + 12 * 3600e3) // nothing left of that trip: only news for half a day
    .sort((a, b) => a.when - b.when);
  const first = all[0];
  if (first && first.over && first.when <= now) return all.find(r => !r.over && r.when - now < 18 * 3600e3) || first;
  return first || null;
}
// The flight that counts now, for the dock's flight bar.
function nextFlightOf(plans, status, marks, now = Date.now()) {
  const r = followed(plans, status, marks, now);
  return r && !r.over && !r.landed ? r.x : null;
}

/* Every flight that could still take you there today: the trip's own plans from this airport (A, B, C) and the
   airline's other nonstops. One route search a day per route, kept for 3 hours on the phone and shared by everyone on
   the server; the same call the Routes tab makes. next: tomorrow's nonstops; loading and failed: only the trip's own. */
function useDayFlights(q, settings) {
  const key = q ? [q.from, q.to, q.date, q.airline].join('|') : '';
  const [got, setGot] = useState({ key: '' });
  const usable = Boolean(key) && settings.hasAirLabs;
  useEffect(() => {
    if (!usable) return undefined;
    let alive = true;
    const ask = (date, verify, ttl) => apiCached('/api/search', { from: q.from, to: q.to, date, airline: q.airline, maxStops: 0,
      maxAgeDays: settings.maxAgeDays, verify }, settings, ttl).then(d => d.itineraries.filter(it => it.legs.length === 1));
    const checked = settings.verifyRoutes && !settings.saver ? '1' : '0'; // against the day's real schedule, like Routes
    Promise.all([ask(q.date, checked, 3 * 3600e3).catch(() => null), ask(addDays(q.date, 1), '0', 12 * 3600e3).catch(() => null)])
      .then(([list, next]) => alive && setGot({ key, list, next }));
    return () => { alive = false; };
  }, [usable && key]);
  if (!key) return null;
  // No nonstops at all (a route that always needs a connection): only the trip's own plans count, like a failed look.
  return got.key === key ? { list: got.list || [], next: got.next || [], failed: !((got.list || []).length || (got.next || []).length) } : { list: [], next: [], loading: usable, failed: !usable };
}
// → [{ id, flight, time, dep, letter, segs, gone }], earliest first. gone: left | off | cancelled.
function chancesOf(r, day, marks, now, from) {
  const mine = r.stuck ? [] : r.opts.filter(o => o.segs[0].s.dep === from).map(o => {
    const f = o.segs[0];
    const gone = o.segs.some(x => x.cancelled) ? 'cancelled' : outcomeOf(marks, f.s) === 'off' ? 'off' : f.dep <= now ? 'left' : null;
    return { id: o.segs.map(x => segKey(x.s)).join('>'), flight: o.segs.map(x => x.s.flight).join(' + '), time: f.time, dep: f.dep, date: f.s.date,
      letter: String.fromCharCode(65 + o.i), segs: o.segs.map(x => x.s), gone };
  });
  const have = new Set(r.opts.flatMap(o => o.segs.map(x => segKey(x.s))));
  const rest = ((day && day.list) || []).map(it => it.legs[0]).filter(l => l.dep === from && !have.has(`${l.flight}|${l.depDate}`))
    .map(l => ({ id: `${l.flight}|${l.depDate}`, flight: l.flight, time: l.depTime, dep: l.depAbs, date: l.depDate, segs: [toSeg(l)], gone: l.depAbs <= now ? 'left' : null }));
  return [...mine, ...rest].sort((a, b) => a.dep - b.dep);
}
const LAST_IN = 15 * 60e3; // the doors close about 15 minutes before it leaves
// The first flight after that moment that isn't in the trip: later today, else tomorrow's first.
function nextChance(chances, day, after) {
  const today = chances.find(c => !c.letter && !c.gone && c.dep > after);
  if (today) return today;
  const l = day && day.next.map(it => it.legs[0]).filter(x => x.depAbs > after).sort((a, b) => a.depAbs - b.depAbs)[0];
  return l ? { id: `${l.flight}|${l.depDate}`, flight: l.flight, time: l.depTime, dep: l.depAbs, date: l.depDate, segs: [toSeg(l)], tomorrow: true } : null;
}
// The plan you'd fall back on: the next one of the trip after this flight, else one before it that hasn't left yet.
function fallback(r, now) {
  if (r.over || r.k > 0) return null;
  const from = r.segs[0].s.dep;
  const list = r.opts.filter(o => o.i !== r.i && !r.passed.some(p => p.i === o.i) && !o.segs.some(x => x.cancelled) && o.segs[0].dep > now && o.segs[0].s.dep === from)
    .sort((a, b) => a.segs[0].dep - b.segs[0].dep);
  const o = list.find(q => q.segs[0].dep > r.x.dep) || list[0];
  return o ? { letter: String.fromCharCode(65 + o.i), flight: o.segs[0].s.flight, x: o.segs[0], i: o.i } : null;
}

// Clock times and days at an airport, from its minutes east of UTC.
const clockHM = (ms, off) => { const t = (((Math.floor(ms / 60000) + off) % 1440) + 1440) % 1440; return `${pad(Math.floor(t / 60))}:${pad(t % 60)}`; };
const dateAt = (ms, off) => new Date(ms + off * 60000).toISOString().slice(0, 10);
const weekdayOf = iso => new Date(`${iso}T12:00:00Z`).toLocaleDateString('en-US', { weekday: 'short', timeZone: 'UTC' });
// Reasons and alerts from the server say "19:05": written the way this phone reads times.
const tmIn = text => (typeof text === 'string' ? text.replace(/\b(?:[01]\d|2[0-3]):[0-5]\d\b/g, v => tm(v)) : text);
// "Clear, 64°" for the board's weather cell.
function wxShort(w) {
  if (!w) return '';
  const c = String(w.condition || '');
  const what = w.storm || /thunder/i.test(c) ? 'Storms' : /freezing/i.test(c) ? 'Ice' : /snow|sleet/i.test(c) ? 'Snow' : /rain|drizzle|shower/i.test(c) ? 'Rain'
    : /fog|mist|haze/i.test(c) ? 'Fog' : /overcast|cloud/i.test(c) ? 'Cloudy' : /clear|sun|fair/i.test(c) ? 'Clear' : '';
  return [what, w.tempF != null && `${Math.round(w.tempF)}°`].filter(Boolean).join(', ');
}
// How long before departure you like to be at the airport (Settings), or 2 hours, 3 when going abroad.
const LEADS = [[45, '45 minutes before'], [60, '1 hour before'], [90, '1½ hours before'], [120, '2 hours before'], [150, '2½ hours before'], [180, '3 hours before']];
const leadFor = (settings, abroad) => Number(settings.airportLead) || (abroad ? 180 : 120);
// "A smaller plane now: about 132 seats instead of 180 (it was a Boeing 737-900ER)."
function swapLine(sw) {
  if (!sw || !sw.from || !sw.to) return '';
  return `${sw.to.seats < sw.from.seats ? 'A smaller plane' : 'A bigger plane'} now: about ${sw.to.seats} seats instead of ${sw.from.seats} (it was ${/^[AEIOU8]/i.test(sw.from.name) ? 'an' : 'a'} ${sw.from.name}).`;
}

/* What the board says. c: { now, lead, seats, level, city(code), wx, day, chances } → { kind, seg, label, status { text, tone },
   big, tail (the part that counts down), text, cells [[label, value, was]], line (true, 'plain' = without the answer the
   big line gives), ask, add, find, track }. */
function boardOf(r, c) {
  const { now, seats, level, city, day } = c;
  const lost = r.passed[r.passed.length - 1] || null;
  const x = r.over ? lost.x : r.x;
  const s = x.s;
  const live = x.live;
  const segs = r.segs || lost.segs;
  const end = segs[segs.length - 1].s.arr;
  const letter = String.fromCharCode(65 + (r.over ? lost.i : r.i));
  const off = utcOffsetAt(s.date, s.time, s.depAbs);
  const at = ms => (off == null ? '' : tm(clockHM(ms, off)));
  const span = ms => fmtDur(Math.max(1, Math.round(ms / 60000))).replace(/ /g, '\u00a0'); // "5h 49m" stays together
  const base = { seg: s, label: `${s.flight}, ${s.dep} to ${s.arr}` };
  const why = p => (p.why === 'cancelled' ? `${p.x.s.flight} is cancelled.` : `You didn't get on ${p.x.s.flight}.`);

  if (r.over) {
    // The next one from now. Cancelled well ahead: the one nearest after its time that day, else the last before it.
    const far = lost.why === 'cancelled' && !r.stuck && lost.x.dep - now > 12 * 3600e3;
    const open = c.chances.filter(q => !q.letter && !q.gone);
    const n = (far && (open.find(q => q.dep > lost.x.dep) || open[open.length - 1])) || nextChance(c.chances, day, now + LAST_IN);
    const to = city(end) || end;
    const head = { ...base, kind: 'over', status: lost.why === 'cancelled' ? { text: 'Cancelled', tone: 'bad' } : { text: r.plan.options.length > 1 ? `Plan\u00a0${letter}` : 'Not this one', tone: 'muted' }, cells: [] };
    // Where "Other flights" looks: that day, or from 7 PM on the day of the next flight (nothing much is left tonight).
    const here = off == null ? s.date : dateAt(now, off);
    const evening = here > s.date || (here === s.date && off != null && clockHM(now, off) >= '19:00');
    const find = { from: r.stuck || segs[0].s.dep, to: end, date: evening && n && n.date > s.date ? n.date : here > s.date ? here : s.date };
    if (!n) return { ...head, big: 'No plans left', text: `${why(lost)} ${day && day.loading ? 'Looking for the next flight…' : `Look for another way to ${to}.`}`, find };
    const tomorrow = off != null && dateAt(n.dep, off) !== s.date;
    return {
      ...head, seg: n.segs[0], label: `${n.flight}, ${find.from} to ${end}`, status: { text: 'Not in your trip', tone: 'muted' },
      big: `Next: ${tm(n.time)}${tomorrow ? (off != null && dateAt(now, off) === s.date ? ' tomorrow' : `, ${weekdayOf(n.date)}`) : ''}`,
      text: tomorrow ? `${why(lost)} ${day && !day.failed && !day.loading ? `There are no more ${c.airline ? `${c.airline} ` : ''}nonstops to ${to} ${dateAt(now, off) === s.date ? 'today' : 'that day'}.` : `${n.flight} is the first one after it.`}`
        : `${why(lost)} ${n.flight} ${n.dep - now < 24 * 3600e3 ? `leaves in ${span(n.dep - now)}` : 'flies that day too'}. It isn't in your trip yet.`,
      add: { flight: n.flight, segs: n.segs, letter: String.fromCharCode(65 + r.plan.options.length) }, find,
    };
  }

  const nx = segs[r.k + 1];
  const st = flightStatus({ status: live && live.status, depAbs: x.dep, arrAbs: x.arr, depDelay: live && live.delay, arrDelay: live && live.arrDelay,
    live: live && live.live, schedArrAbs: live && live.schedArrAbs }, now);
  const lands = hhmmPlus((live && live.arrEst) || s.arrTime, 0);
  const back = fallback(r, now);
  const later = nextChance(c.chances, day, x.dep);
  const backCell = back ? [`Plan\u00a0${back.letter}`, tm(back.x.time)] : later ? [later.tomorrow ? 'Tomorrow' : 'Next flight', tm(later.time)] : ['Backups', 'None yet'];

  if (x.dep <= now) { // it has left
    const arrGate = live && live.arrGate;
    const arrives = ['Arrives', arrGate ? `Gate ${arrGate}` : live && live.arrTerminal ? `Terminal ${live.arrTerminal}` : s.arr, gateWas(arrGate, s.flight, s.date, s.arr, 'arr')];
    const news = String(st.label || '').replace(/^In the air(?: · )?/, '');
    const status = { text: news ? news[0].toUpperCase() + news.slice(1) : live ? 'On time' : 'In the air', tone: !news && live ? 'ok' : st.tone };
    if (r.ask) {
      const sure = live && isFlying(live);
      return {
        ...base, kind: 'ask', status, ask: true, big: 'Did you get on?',
        text: r.landed ? `${s.flight} landed${lands ? ` at ${lands}` : ''}.`
          : `${s.flight} ${sure ? 'left' : 'was due to leave'} at ${tm(x.time)}${lands ? ` and lands at ${lands}` : ''}.`,
        cells: r.landed ? [] : [arrives, ['Lands in', span(x.arr - now)], backCell],
      };
    }
    const nl = nx && nx.live;
    const spare = nx ? Math.round((nx.dep - x.arr) / 60000) : 0;
    const onward = !nx ? '' : nx.cancelled ? ` ${nx.s.flight} is cancelled.` : spare < 0 ? ` You'd miss ${nx.s.flight} at ${tm(nx.time)}.`
      : ` Then ${nx.s.flight} at ${tm(nx.time)}${nl && nl.gate ? ` from gate ${nl.gate}` : ''}${spare < 40 ? `, only ${spare}\u00a0min to change planes` : ''}.`;
    return {
      ...base, kind: 'air', status, big: lands ? `Lands ${lands}` : 'In the air', plus: segsPlus([s]),
      text: `In ${span(x.arr - now)}${arrGate ? `, at gate ${arrGate}` : ''}.${onward}`,
      find: nx && (nx.cancelled || spare < 0) ? { from: nx.s.dep, to: end, date: nx.s.date } : null,
      cells: [['Left', tm(x.time)], arrives, nx ? ['Next flight', tm(nx.time)] : ['Bags', live && live.baggage ? `Belt ${live.baggage}` : '—']],
      track: Math.min(1, Math.max(0, (now - x.dep) / Math.max(1, x.arr - x.dep))),
    };
  }

  const gate = live && live.gate;
  const gateCell = gate || !(live && live.terminal) ? ['Gate', gate || '—', gateWas(gate, s.flight, s.date, s.dep)] : ['Terminal', live.terminal];
  const boardAt = x.dep - boardingLead(s) * 60000;
  const boards = ['Boards', hhmmPlus(x.time, -boardingLead(s)) || '—'];
  // From the timetable's time even when it's running late: a delay can get shorter again.
  const thereAt = Math.min(x.dep, s.depAbs || x.dep) - c.lead * 60000;
  const there = ['Be there by', at(thereAt) || hhmmPlus(x.time, -c.lead)];
  const late = live && live.delay >= 15 ? live.delay : 0;
  const reason = live && live.why ? tmIn(live.why.text) : '';
  const say = seats ? seatChance(seats) : null;
  const travelDay = x.dep - now <= 10 * 3600e3 || (off != null && dateAt(now, off) === s.date);
  const spares = r.opts.filter(o => o.i !== r.i && !r.passed.some(p => p.i === o.i) && !o.segs.some(q => q.cancelled) && o.segs[0].dep > now).length;
  const backups = ['Backups', spares ? `${spares} saved` : 'None yet'];
  const seen = ['Seen', seats ? ago(seats.at).replace(/^just/, 'Just') : 'Not yet'];
  const wx = wxShort(c.wx);
  const wxCell = wx ? [`In ${city(end) || end}`, wx] : ['Lands', hhmmPlus((segs[segs.length - 1].live && segs[segs.length - 1].live.arrEst) || segs[segs.length - 1].s.arrTime, 0) || '—'];
  const dead = lost && lost.why === 'cancelled' ? `${lost.x.s.flight} is cancelled, so Plan\u00a0${letter} counts now. ` : '';

  if (!travelDay) {
    const days = off == null ? 0 : Math.round((Date.parse(`${s.date}T12:00:00Z`) - Date.parse(`${dateAt(now, off)}T12:00:00Z`)) / 864e5);
    const leaves = tm(x.time);
    const status = { text: days === 1 ? `Tomorrow, ${leaves}` : days < 7 ? `${weekdayOf(s.date)} ${leaves}` : `${fmtDay(s.date).replace(/^\w+, /, '')}, ${leaves}`, tone: 'plain' };
    if (r.on) return { ...base, kind: 'early', status, big: "You're on", text: 'Your seat is set for this one.', line: true, cells: [there, boards, wxCell] };
    if (x.dep - now > 28 * 3600e3) {
      // The day before at about the same hour, when the first reminder comes too (9 AM to 9 PM).
      const h = Math.min(20, Math.max(9, off == null ? 12 : Number(clockHM(x.dep, off).slice(0, 2))));
      const before = addDays(s.date, -1);
      const today = off != null && dateAt(now, off) === before;
      return {
        ...base, kind: 'early', status, line: 'plain', big: `${say ? say.word : LEVEL_LABEL[level]}, for now`,
        text: `${dead}${say ? 'The numbers move a lot until the day before, so look again then.' : 'Too early for real numbers. They move a lot until the day before.'}`,
        cells: [backups, ['Check loads', `${today ? 'Today' : weekdayOf(before)} ${window.__wp24 ? `${pad(h)}:00` : `${h % 12 || 12}\u202f${h < 12 ? 'AM' : 'PM'}`}`], wxCell],
      };
    }
    return {
      ...base, kind: 'before', status, line: say ? 'plain' : true, big: say ? `${say.word} so far` : 'Check loads today',
      text: `${dead}${say ? 'Loads still move a lot on the day, so look again before you go.' : 'From now on the numbers mean something. Look again before you go.'}`,
      cells: [backups, there, wxCell],
    };
  }

  const planWord = r.passed.length ? `Plan\u00a0${letter}, ` : '';
  // A plan for another day (tonight's are gone): "tomorrow" or "Fri".
  const onDay = off == null || dateAt(now, off) === s.date ? '' : dateAt(now + 864e5, off) === s.date ? 'tomorrow' : weekdayOf(s.date);
  const soon = live && live.live && x.dep - now < 3 * 3600e3;
  const status = late ? { text: `${planWord}${fmtDur(late)} late`, tone: 'warn' }
    : { text: planWord ? `${planWord}${onDay || (soon ? 'on time' : tm(x.time))}` : `${tm(x.time)}${soon ? ', on time' : ''}`, tone: soon ? 'ok' : 'plain' };
  const swap = live && live.swap && live.swap.to.seats < live.swap.from.seats ? ` A smaller plane now, about ${live.swap.to.seats} seats.` : '';

  if (late && now < boardAt) {
    let advice = '';
    if (nx && segLandsAt(s, live)) {
      const spare = Math.round((nx.dep - x.arr) / 60000);
      if (spare < 0) advice = `You'd miss ${nx.s.flight} in ${city(nx.s.dep) || nx.s.dep}${back ? `, so look at Plan\u00a0${back.letter}` : ''}.`;
      else if (spare < 40) advice = `That leaves ${spare} min to change planes in ${city(nx.s.dep) || nx.s.dep}.`;
    }
    if (!advice && !r.on) {
      // A flight that was due after this one and now leaves before it.
      const first = c.chances.filter(q => q.id !== segs.map(y => segKey(y.s)).join('>') && !q.gone && q.dep > now + LAST_IN && q.dep < x.dep && q.dep >= (s.depAbs || 0))[0];
      if (first) advice = `${first.letter ? `Plan\u00a0${first.letter}, ${first.flight},` : first.flight} now leaves first, at ${tm(first.time)}. Check its loads.`;
      else if (back && back.x.dep > x.dep) advice = `You leave before Plan\u00a0${back.letter} either way, so stay with this one.`;
    }
    return {
      ...base, kind: 'late', status, line: true, big: `Now ${tm(x.time)}`,
      text: [reason, advice].filter(Boolean).join(' ') || (s.time ? `It was due to leave at ${tm(s.time)}.` : 'It leaves later than planned.'),
      cells: [r.k === 0 && now < thereAt && !r.on ? there : gateCell, boards, backCell],
    };
  }
  const near = gate ? `Be near ${gate} by then.` : "The gate isn't posted yet.";
  const miss = nx && (nx.cancelled ? ` ${nx.s.flight} in ${city(nx.s.dep) || nx.s.dep} is cancelled.` : segLandsAt(s, live) && nx.dep < x.arr ? ` You'd miss ${nx.s.flight} in ${city(nx.s.dep) || nx.s.dep}.` : '') || '';
  const names = 'Standby names are called last.';
  if (now >= boardAt) {
    const closing = now >= x.dep - LAST_IN;
    return {
      ...base, kind: 'gate', status, line: true, ask: !r.on, big: closing ? 'Leaves in' : 'Doors close in', tail: span((closing ? x.dep : x.dep - LAST_IN) - now),
      text: r.on ? `You're on. Boarding now${gate ? ` at ${gate}` : ''}.${miss}`
        : closing ? `The doors are closing.${back ? ` If you don't get on, Plan\u00a0${back.letter} is ${back.flight} at ${tm(back.x.time)}.` : later ? ` If you don't get on, the next one is ${later.flight} at ${tm(later.time)}${later.tomorrow ? ' tomorrow' : ''}.` : ''}`
          : `Stay near ${gate || 'the gate'}. ${names}`,
      cells: r.on ? [gateCell, ['Leaves', tm(x.time)], wxCell] : [gateCell, seen, backCell],
    };
  }
  if (r.passed.length && r.k === 0) {
    return {
      ...base, kind: 'next', status, line: true, big: `Next: ${tm(x.time)}${onDay === 'tomorrow' ? ' tomorrow' : onDay && `, ${onDay}`}`,
      text: `${lost.why === 'cancelled' ? `${lost.x.s.flight} is cancelled. ` : ''}${s.flight} leaves in ${span(x.dep - now)}${gate ? ` from gate ${gate}` : ''}.${reason ? ` ${reason}` : ''}`,
      cells: [now < thereAt && lost.x.dep > now ? there : gateCell, boards, back ? [`Plan\u00a0${back.letter}`, tm(back.x.time)] : later ? [later.tomorrow ? 'Tomorrow' : 'After that', tm(later.time)] : ['Backups', 'None yet']],
    };
  }
  if (r.k === 0 && now < thereAt) {
    return {
      ...base, kind: 'go', status, line: true, big: `Be there by ${there[1]}`,
      text: `${r.on ? "You're on this one. " : ''}That's ${hoursText(c.lead)} before it leaves.${reason ? ` ${reason}` : swap}`,
      cells: [gateCell, boards, r.on ? wxCell : seen],
    };
  }
  return {
    ...base, kind: 'gate', status, line: true, big: 'Boards in', tail: span(boardAt - now),
    text: `${r.k > 0 && gate ? `From gate ${gate} in ${city(s.dep) || s.dep}.` : near}${r.on ? " You're on this one." : reason ? ` ${reason}` : ` ${names}${swap}`}`,
    cells: [gateCell, boards, r.on ? wxCell : backCell],
  };
}

// Routes' subtitle: "Every way from Atlanta" (your home airport's city).
function HomeCityLine({ code }) {
  const ap = useAirports([code]);
  return <>Every way from {(ap[code] && ap[code].city) || code}</>;
}

// The board clock (Dec 2026, little touches phase 2; the app's BoardClock): the local time where the next flight
// leaves from (where it lands once it's in the air), like the clock on a departures board. Its own timer flips the
// minute right when it changes, and stops while the page is in the background.
function useMinuteClock() {
  const [, force] = useState(0);
  useEffect(() => {
    let t = null;
    const arm = () => {
      clearTimeout(t);
      if (document.visibilityState === 'visible') t = setTimeout(() => { force(n => n + 1); arm(); }, 60000 - (Date.now() % 60000) + 50);
    };
    const back = () => { force(n => n + 1); arm(); };
    arm();
    document.addEventListener('visibilitychange', back);
    return () => { clearTimeout(t); document.removeEventListener('visibilitychange', back); };
  }, []);
}
function airportTime(now, zone, offset) {
  if (zone) {
    try {
      const p = new Intl.DateTimeFormat('en-US', { timeZone: zone, hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }).formatToParts(new Date(now));
      const h = p.find(x => x.type === 'hour')?.value;
      const m = p.find(x => x.type === 'minute')?.value;
      if (h && m) return tm(`${h === '24' ? '00' : h.padStart(2, '0')}:${m}`);
    } catch {}
  }
  if (offset == null) return '';
  const t = (((Math.floor(now / 60000) + offset) % 1440) + 1440) % 1440;
  return tm(`${String(Math.floor(t / 60)).padStart(2, '0')}:${String(t % 60).padStart(2, '0')}`);
}
function BoardClock({ code, zone, offset }) {
  useMinuteClock();
  const t = airportTime(Date.now(), zone, offset);
  if (!t) return null;
  return <span className="nd-clock" aria-label={`Local time at ${code}: ${t}`}><i>{code}</i><Tick v={t} /></span>;
}
// The board's top line: the label, then the clock and the status on the right; the clock only when all three fit on
// one line (a hidden copy measures them), so it never pushes the status or the label onto a second line.
function BoardTop({ label, clock, status }) {
  const rowRef = React.useRef(null);
  const probeRef = React.useRef(null);
  const [fits, setFits] = useState(false);
  const check = () => {
    const row = rowRef.current;
    const probe = probeRef.current;
    if (row && probe) setFits(probe.offsetWidth <= row.clientWidth);
  };
  React.useLayoutEffect(check);
  useEffect(() => {
    if (!window.ResizeObserver || !rowRef.current) return undefined;
    const ro = new ResizeObserver(check);
    ro.observe(rowRef.current);
    return () => ro.disconnect();
  }, []);
  return (
    <span className="nd-top" ref={rowRef}>
      <span className="nd-label">{label}</span>
      {clock && fits && clock}
      {status}
      {clock && (
        <span className="nd-probe-box" aria-hidden="true">
          <span className="nd-probe" ref={probeRef}><span className="nd-label">{label}</span>{clock}{status}</span>
        </span>
      )}
    </span>
  );
}
// Signing out (or the session ending) takes the unread number off Waypoint's Home Screen icon: the badge effect
// lives in App, which is gone by then, and the service worker can't read the bell without a session.
// Signing out: this browser stops getting the person's flight alerts and Requests notifications. Asked while the
// session still works (afterwards the server can't tell whose they were); at most 2 seconds, so Sign out never waits long.
async function forgetThisBrowser() {
  try {
    const reg = await navigator.serviceWorker?.getRegistration?.();
    const sub = await reg?.pushManager?.getSubscription?.();
    if (!sub?.endpoint) return;
    await Promise.race([
      fetch('/api/push/forget', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ endpoint: sub.endpoint }) }),
      new Promise(r => setTimeout(r, 2000)),
    ]);
  } catch {}
}
function clearAppBadge() {
  if (IN_APP || !('clearAppBadge' in navigator)) return;
  try { Promise.resolve(navigator.clearAppBadge()).catch(() => {}); } catch {}
}
// What VoiceOver reads for the board: "Delta Air Lines 789, Atlanta to Los Angeles. 45 minutes late. Now 7:30 PM. …",
// the same sentences as the app's board.
const spokenStatus = label => String(label || '').replace(/(\d+)h\b/g, (_, n) => `${n} hour${n === '1' ? '' : 's'}`)
  .replace(/(\d+)\s?m(?:in)?\b/g, (_, n) => `${n} minute${n === '1' ? '' : 's'}`).replace(/ · /g, ', '); // \s: "35 min" often has a space that doesn't break
function spokenFlight(s) {
  const code = s.airline || String(s.flight || '').slice(0, 2);
  const num = String(s.flight || '').startsWith(code) ? s.flight.slice(code.length) : s.flight;
  return AIRLINE_NAMES[code] ? `${airlineName(code)} ${num}` : s.flight;
}

function HomeHero({ plans, status, marks, settings, onOpen, onAdd, onRoutes, onTips, tipsOpen, onMark, onAddBackup, onFind }) {
  useLiveClock();
  const seen = useSeen();
  const feed = useLoadsFeed();
  const now = Date.now();
  const r = followed(plans, status, marks, now);
  const lost = r && r.passed[r.passed.length - 1];
  const x = r && (r.over ? lost.x : r.x);
  const segs = r ? r.segs || lost.segs : [];
  const s = x && x.s;
  const from = s && (r.stuck || segs[0].s.dep);
  const end = s && segs[segs.length - 1].s.arr;
  const ap = useAirports(segs.flatMap(y => [y.s.dep, y.s.arr]));
  const city = c => (ap[c] && (ap[c].city || ap[c].name)) || '';
  const goal = segs.length ? segs[segs.length - 1].s : null; // the flight that gets you there
  const wxFor = useTripWeather(goal ? [{ options: [{ segments: [goal] }] }] : [], status, settings);
  const off = s ? utcOffsetAt(s.date, s.time, s.depAbs) : null;
  const travelDay = Boolean(s) && off != null && dateAt(now, off) === s.date;
  // The other flights of the day: on the day itself while you're still waiting for one, or when nothing is left.
  const code = s ? s.airline || String(s.flight).slice(0, 2) : '';
  const day = useDayFlights(s && (r.over || (travelDay && !r.on && r.k === 0 && x.dep > now)) ? { from, to: end, date: s.date, airline: code } : null, settings);
  const today = new Date().toLocaleDateString('en-US', { weekday: 'long', month: 'long', day: 'numeric' });
  const sub = `${today}${plans.length ? ` · ${plans.length} trip${plans.length === 1 ? '' : 's'}` : ''}`;
  const [airport, setAirport] = useState(false); // the "At the airport" screen is open
  let board = null;
  let line = null;
  let view = null;
  if (r) {
    const seats = seatsFor(s, seen, feed);
    const chances = chancesOf(r, day, marks, now, from);
    const abroad = Boolean(ap[s.dep]?.country && ap[s.arr]?.country && ap[s.dep].country !== ap[s.arr].country);
    const airline = AIRLINE_NAMES[code] ? airlineName(code).replace(/ (Air Lines|Airlines|Airways|Air)$/, '') : '';
    const b = boardOf(r, { now, lead: leadFor(settings, abroad), seats, level: estLevel(s), city, wx: wxFor(goal), day, chances, airline });
    const flying = b.kind === 'air';
    const where = flying ? s.arr : s.dep;
    const zone = flying ? arrOffsetOf(s) : off;
    const clock = ap[where]?.tz || zone != null ? <BoardClock code={where} zone={ap[where]?.tz} offset={zone} /> : null;
    const spoken = [`${spokenFlight(b.seg)}, ${city(b.seg.dep) || b.seg.dep} to ${city(b.seg.arr) || b.seg.arr}`, spokenStatus(b.status.text), `${b.big}${b.tail ? ` ${spokenStatus(b.tail)}` : ''}`,
      b.text, ...b.cells.filter(([, v]) => v && v !== '—').map(([k, v]) => `${k} ${spokenStatus(v)}`), b.line ? seatSpoken(seats, estLevel(s), r.on) : ''].filter(Boolean).map(t => t.replace(/[.?]$/, '')).join('. ');
    const answer = v => () => {
      onMark(segKey(s), { outcome: v, est: (marks[segKey(s)] && marks[segKey(s)].est) || estLevel(s), route: `${s.dep}-${s.arr}` }, s);
      window.scrollTo({ top: 0, behavior: 'smooth' });
    };
    board = (
      <div className={`nd-card nd-day k-${b.kind}`}>
        <button type="button" className="nd-main" onClick={() => onOpen(b.seg)} aria-label={`${spoken}. Opens the flight.`}>
          <BoardTop label={b.label} clock={clock} status={<span className={`nd-status t-${b.status.tone}`}>{b.status.text}</span>} />
          <span className="nd-say" key={`${b.kind}|${segKey(s)}`}>
            <b className="nd-big">{b.big}{b.tail && <> <Tick v={b.tail} /></>}{b.plus > 0 && <sup>+{b.plus}</sup>}</b>
            {b.text && <span className="nd-text">{b.text}</span>}
          </span>
          {b.track != null && (
            <span className="nd-track" aria-hidden="true" style={{ '--at': `${Math.round(b.track * 1000) / 10}%` }}>
              <i>{s.dep}</i><span><svg viewBox="0 0 24 24" fill="currentColor">{ICON.flights}</svg></span><i>{s.arr}</i>
            </span>
          )}
          {b.line && <SeatLine seg={s} seats={seats} on={r.on} depAbs={x.dep} board plain={b.line === 'plain'} />}
          {b.cells.length > 0 && (
            <span className="nd-cells">
              {b.cells.map(([k, v, was]) => <span key={k}><i>{k}</i><b>{v}</b>{was ? <GateWas was={was} /> : null}</span>)}
            </span>
          )}
        </button>
        {b.ask && (
          <div className="nd-acts">
            <button type="button" className="go" data-haptic onClick={answer('on')}>Got on</button>
            <button type="button" data-haptic onClick={answer('off')}>Didn't get on</button>
          </div>
        )}
        {(b.add || b.find) && (
          <div className="nd-acts">
            {b.add && <button type="button" className="go" data-haptic onClick={() => onAddBackup(r.plan.key, b.add.segs, b.add.letter)}>Add as Plan {b.add.letter}</button>}
            <button type="button" className={b.add ? '' : 'go'} data-haptic onClick={() => onFind(b.find)}>{b.add ? 'Other flights' : 'Find other flights'}</button>
          </div>
        )}
        {['go', 'late', 'next', 'gate'].includes(b.kind) && x.dep - now < AIRPORT_FROM && (
          <button type="button" className="nd-air" data-haptic onClick={() => setAirport(true)}>
            <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M9 4H4v5M15 4h5v5M9 20H4v-5M15 20h5v-5" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" /></svg>
            At the airport? Keep this on screen
          </button>
        )}
      </div>
    );
    if (airport) view = (
      <AirportView b={b} s={s} x={x} on={r.on} seats={seats} clock={clock} city={city} back={r.over ? null : fallback(r, now)}
        onClose={() => setAirport(false)} onAnswer={answer}
        onOpen={q => { setAirport(false); onOpen(q); }}
        onAddBackup={() => onAddBackup(r.plan.key, b.add.segs, b.add.letter)}
        onFind={() => { setAirport(false); onFind(b.find); }} />
    );
    // Every chance left today: while you wait for one (not once you're on, or already on your way).
    const more = chances.filter(q => !q.gone).length;
    if (travelDay && day && !flying && !r.on && !r.ask && !(r.k > 0) && more > (day.failed ? 1 : 0)) {
      line = <DayLine key={`${from}${end}${s.date}`} chances={chances} day={day} now={now} off={off} airline={airline} onOpen={onOpen} />;
    }
  } else if (plans.length) {
    // Trips whose flights have no saved times: still show the next one by date.
    const up = plans.map(p => p.options[0]?.segments[0]).filter(q => q && !q.depAbs && q.date >= todayISO()).sort((a, b) => a.date.localeCompare(b.date))[0];
    board = up ? (
      <div className="nd-card nd-day">
        <button type="button" className="nd-main" onClick={() => onOpen(up)}>
          <BoardTop label={`${up.flight}, ${up.dep} to ${up.arr}`} status={<span className="nd-status t-plain">{dayLabel(up.date)}</span>} />
          <span className="nd-say"><b className="nd-big">{up.time ? `Leaves ${tm(up.time)}` : 'Your next flight'}</b><span className="nd-text">Tap for its times and gate.</span></span>
        </button>
      </div>
    ) : (
      <div className="nd-card nd-day empty">
        <span className="nd-say"><b className="nd-big">Nothing else today</b><span className="nd-text">Your next flight shows up here.</span></span>
      </div>
    );
  }
  if (!board) board = (
    <div className="nd-card nd-day empty">
      <span className="nd-say"><b className="nd-big">No trips yet</b><span className="nd-text">Add a flight and it shows up here.</span></span>
    </div>
  );
  return (
    <div className="hero-body">
      <div className="hero-title"><h1>Today</h1><p>{sub}</p></div>
      {board}
      {view}
      {line}
      <div className="hero-actions">
        <button type="button" className="hero-act main" data-haptic onClick={onAdd}><Icon name="plus" />Add flight</button>
        <button type="button" className="hero-act" data-haptic onClick={onRoutes}><Icon name="routes" />Find routes</button>
        <button type="button" className="hero-act" data-haptic aria-expanded={tipsOpen} onClick={onTips}><Icon name="info" />Tips</button>
      </div>
    </div>
  );
}

/* ---------- At the airport (Dec 2026) ----------
 * One screen to leave open at the gate: the gate in very large type, the board's countdown and words (boardOf, the same
 * as Home), the seats, the plan after this one, and Got on / Didn't get on. After "Didn't get on" it goes on to the next
 * plan by itself. The phone stays awake while it's open (Screen Wake Lock; asked for again after switching back).
 * Opened from Home's board in the last 3 hours before a flight leaves. The iPhone app: AirportView.swift. */
const AIRPORT_FROM = 3 * 3600e3;
function useStayAwake(on = true) {
  useEffect(() => {
    if (!on || !('wakeLock' in navigator)) return undefined;
    let lock = null, asking = false, over = false;
    // One lock at a time: a second one taken while the first still held was never let go, and kept the screen on.
    const ask = () => {
      if (over || asking || (lock && !lock.released) || document.visibilityState !== 'visible') return;
      asking = true;
      navigator.wakeLock.request('screen').then(l => { if (over) l.release().catch(() => {}); else lock = l; }).catch(() => {}).finally(() => { asking = false; });
    };
    ask();
    document.addEventListener('visibilitychange', ask);
    return () => { over = true; document.removeEventListener('visibilitychange', ask); if (lock) lock.release().catch(() => {}); };
  }, [on]);
}
function AirportView({ b, s, x, on, seats, clock, back, city, onClose, onAnswer, onOpen, onAddBackup, onFind }) {
  useEscape(onClose);
  useEffect(() => { track('home:airport'); }, []);
  const { checkLoads } = React.useContext(LoadsCtx);
  const live = x.live || {};
  const flying = b.kind === 'air' || (b.kind === 'ask' && x.dep <= Date.now());
  // Awake only while you wait; another day (or nothing left to wait for) closes it.
  useStayAwake(!flying);
  const away = b.kind === 'early' || b.kind === 'before';
  useEffect(() => { if (away) onClose(); }, [away]);
  const gate = flying ? live.arrGate : live.gate;
  const terminal = flying ? live.arrTerminal : live.terminal;
  const was = gateWas(gate, s.flight, s.date, flying ? s.arr : s.dep, flying ? 'arr' : undefined);
  return ReactDOM.createPortal(
    <div className="air-view" role="dialog" aria-modal="true" aria-labelledby="air-title">
      <div className="air-in">
        <header className="air-top">
          <button type="button" className="air-x" aria-label="Close" onClick={onClose}>
            <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 6l12 12M18 6 6 18" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" /></svg>
          </button>
          <h2 id="air-title">{b.seg.flight} to {city(b.seg.arr) || b.seg.arr}</h2>
          <span>{clock}</span>
        </header>
        {b.kind !== 'over' && (
          <button type="button" className="air-gate" onClick={() => onOpen(s)} aria-label={`${gate ? `Gate ${gate}` : terminal ? `Terminal ${terminal}, no gate yet` : 'No gate yet'}. Opens the flight.`}>
            <i>{gate ? (flying ? 'Arrives at gate' : 'Gate') : terminal ? (flying ? 'Arrives at terminal' : 'Terminal') : 'Gate'}</i>
            <b className={gate || terminal ? '' : 'none'}>{gate || terminal || 'Not posted yet'}</b>
            {was ? <GateWas was={was} /> : null}
          </button>
        )}
        <div className="air-say" role="status">
          <b>{b.big}{b.tail && <> <Tick v={b.tail} /></>}{b.plus > 0 && <sup>+{b.plus}</sup>}</b>
          {b.text && <p>{b.text}</p>}
          <span className={`nd-status t-${b.status.tone}`}>{b.status.text}</span>
        </div>
        {b.line && <div className="air-seats"><SeatLine seg={s} seats={seats} on={on} depAbs={x.dep} board plain={b.line === 'plain'} /></div>}
        <div className="air-foot">
          {back && !on && !flying && (
            <button type="button" className="air-next" onClick={() => onOpen(back.x.s)}>
              <span className="tp-idx">{back.letter}</span>
              <span><small>If you don't get on</small><b>{back.flight}, {tm(back.x.time)}{back.x.live && back.x.live.gate ? `, gate\u00a0${back.x.live.gate}` : ''}</b></span>
              <svg className="lp-chev" viewBox="0 0 24 24" aria-hidden="true"><path d="M9 6l6 6-6 6" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round" /></svg>
            </button>
          )}
          {b.kind === 'over' ? (
            <div className="nd-acts">
              {b.add && <button type="button" className="go" data-haptic onClick={onAddBackup}>Add as Plan {b.add.letter}</button>}
              <button type="button" className={b.add ? '' : 'go'} data-haptic onClick={onFind}>{b.add ? 'Other flights' : 'Find other flights'}</button>
            </div>
          ) : b.kind === 'air' ? null : on ? null : (
            <>
              {!flying && <CheckLoads seg={s} onClick={() => checkLoads(s)} />}
              <div className="nd-acts">
                <button type="button" className={b.ask ? 'go' : ''} data-haptic onClick={onAnswer('on')}>Got on</button>
                <button type="button" data-haptic onClick={onAnswer('off')}>Didn't get on</button>
              </div>
            </>
          )}
          <p className="air-note">{'wakeLock' in navigator && !flying && b.kind !== 'over' ? 'Your screen stays on while this is open.' : ''}</p>
        </div>
      </div>
    </div>,
    document.body,
  );
}

/* Every chance left today (Dec 2026): the day's flights on a line, the ones in your trip with their letter. The handle
   is when you're at the gate: now, until you drag it. Behind it the flights are gone; what's ahead is what's left.
   A real slider (range input), so it also works from the keyboard and with VoiceOver. */
function DayLine({ chances, day, now, off, airline, onOpen }) {
  const box = React.useRef(null);
  const [w, setW] = useState(0);
  const [pick, setPick] = useState(null); // the time picked by dragging (ms), null = now
  const used = React.useRef(false);
  React.useLayoutEffect(() => {
    const measure = () => box.current && setW(box.current.clientWidth);
    measure();
    if (!window.ResizeObserver || !box.current) return undefined;
    const ro = new ResizeObserver(measure);
    ro.observe(box.current);
    return () => ro.disconnect();
  }, []);
  // Gone: only your own plans, and only the last few hours of them.
  const items = chances.filter(c => (c.gone ? c.letter && c.dep > now - 4 * 3600e3 : true));
  const t = pick == null || pick < now ? now : pick;
  const R = 22; // half the handle's touch area: its middle travels this far from both ends
  const first = Math.min(now, ...items.map(c => c.dep));
  const last = Math.max(now + 3600e3, ...items.map(c => c.dep));
  // Room for half a label at both ends, so the first and last flight's words fit on the card.
  const inset = Math.min(0.2, Math.max(0, 32 - R) / Math.max(1, w - 2 * R));
  const wide = (last - first) / (1 - 2 * inset);
  const min = first - inset * wide;
  const max = last + inset * wide;
  const xOf = ms => R + ((ms - min) / (max - min)) * (w - 2 * R);
  const spots = items.map(c => xOf(c.dep));
  const room = i => (items[i].letter && items[i - 1].letter ? 22 : items[i].letter || items[i - 1].letter ? 17 : 11);
  const tight = Math.min(1, (w - 24) / Math.max(1, items.slice(1).reduce((a, c, i) => a + room(i + 1), 0))); // a very busy route
  for (let i = 1; i < spots.length; i++) spots[i] = Math.max(spots[i], spots[i - 1] + room(i) * tight);
  for (let i = spots.length - 1, lim = w - 10; i >= 0; lim = spots[i] - (i ? room(i) * tight : 0), i--) spots[i] = Math.min(spots[i], lim);
  const spotOf = c => spots[items.indexOf(c)];
  const isGone = c => c.gone || c.dep - LAST_IN <= t;
  const left = items.filter(c => !isGone(c));
  const n = left.length;
  // Words for the flights that matter most (yours, then the last one); the rest are dots where there's no room.
  const words = useMemo(() => {
    const end = items.filter(c => !c.gone).slice(-1)[0];
    const rank = c => (c.letter && !c.gone ? 0 : c === end ? 1 : c.letter ? 2 : 3);
    const placed = [];
    for (const c of [...items].sort((a, b) => rank(a) - rank(b) || a.dep - b.dep)) if (placed.every(p => Math.abs(spotOf(p) - spotOf(c)) >= 68)) placed.push(c);
    return new Set(placed.map(c => c.id));
  }, [w, items.map(c => `${c.id}${c.dep}${c.gone}`).join(), Math.floor(now / 300e3)]);
  const at = off == null ? '' : tm(clockHM(t, off));
  const end = left[n - 1];
  const morning = day.next.map(it => it.legs[0]).sort((a, b) => a.depAbs - b.depAbs)[0];
  const today = day.failed ? 'in this trip' : 'today'; // couldn't look up the day's other flights: only what's in the trip
  const title = n > 1 ? `${n} chances left ${today}` : n ? `1 chance left ${today}` : 'Nothing left today';
  const text = n > 1 ? `At the gate at ${at}. The last one is ${end.flight} at ${tm(end.time)}.`
    : n ? (morning ? `Miss ${end.flight} at ${tm(end.time)} and the next flight is ${tm(morning.depTime)} tomorrow.` : `At the gate at ${at}. The last one is ${end.flight} at ${tm(end.time)}.`)
      : morning ? `The next ${airline ? `${airline} ` : ''}nonstop is ${morning.flight} at ${tm(morning.depTime)} tomorrow.` : 'Look at tomorrow, or at another way there.';
  const was = React.useRef(n);
  useEffect(() => { if (pick != null && was.current !== n) haptic(); was.current = n; }, [n]);
  if (!items.length) return null;
  return (
    <section className="day-line" aria-label="Chances left today">
      <div className="dl-box" ref={box} style={{ '--at': `${Math.round(xOf(t) * 10) / 10}px` }}>
        {w > 0 && items.map(c => (
          <React.Fragment key={c.id}>
            {words.has(c.id) && (
              <button type="button" className={`dl-word${isGone(c) ? ' gone' : ''}`} style={{ left: Math.min(w - 30, Math.max(30, spotOf(c))) }} onClick={() => onOpen(c.segs[0])}
                aria-label={`${c.letter ? `Plan ${c.letter}, ` : ''}${c.flight} at ${tm(c.time)}${c.gone === 'cancelled' ? ', cancelled' : isGone(c) ? ', gone by then' : ''}. Opens the flight.`}>
                <b>{tm(c.time)}</b><small>{c.flight.split(' + ')[0]}</small>
              </button>
            )}
            <i className={`dl-dot${c.letter ? ' mine' : ''}${isGone(c) ? ' gone' : ''}`} style={{ left: spotOf(c) }} aria-hidden="true">{c.letter || ''}</i>
          </React.Fragment>
        ))}
        <span className="dl-track" aria-hidden="true" />
        <input type="range" className="dl-range" min={Math.round(min / 60000)} max={Math.round(max / 60000)} step="5" value={Math.round(t / 60000)}
          aria-label="When you're at the gate" aria-valuetext={`${at}. ${title}`} onChange={e => { const v = Number(e.target.value) * 60000; if (!used.current) { used.current = true; track('home:dayline'); } setPick(v <= now + 150e3 ? null : v); }} />
      </div>
      <div className="dl-say">
        <b>{day.loading ? 'Your chances today' : title}</b>
        {pick != null && pick > now && <button type="button" className="link" onClick={() => setPick(null)}>Back to now</button>}
        <p>{day.loading ? 'Looking for the day\'s other flights…' : text}</p>
      </div>
    </section>
  );
}

/* ---------- Departure dock: the tab bar (Dec 2026) ----------
   A dark floating dock in the colours of the departures board. The tab you're on sits on a light tile that
   glides to the next tab (the other icons glide too), and its name flips in letter by letter like a split-flap
   board. From 24 h before your next flight until it lands, a slim flight bar rides above the dock (on Home only
   once the blue top with the same flight has scrolled away); scrolling down folds the dock to one round button
   with the flight bar beside it, scrolling up brings it back. Tapping the bar grows it into the flight screen. */
const FLAP_LETTERS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
function flapText(el, text) {
  if (!el || !motionOK()) return;
  clearInterval(el._flap);
  const w = el.getBoundingClientRect().width;
  el.style.width = `${w}px`;
  let f = 0;
  const end = 3 + text.length * 1.2;
  el._flap = setInterval(() => {
    f += 1;
    el.textContent = [...text].map((c, i) => (f > 3 + i * 1.2 || c === ' ' ? c : FLAP_LETTERS[(Math.random() * 26) | 0])).join('');
    if (f > end) { clearInterval(el._flap); el.textContent = text; el.style.width = ''; }
  }, 36);
}
function boardingLead(s) {
  // Codes ("B763") and names ("Boeing 767-300"): the same words as boardingLead in server.js and the app.
  const t = String((s && (s.aircraft || s.aircraftName || s.plane)) || '').toUpperCase();
  if (['A33', 'A34', 'A35', 'A38', 'B74', 'B76', 'B77', 'B78', '747', '767', '777', '787'].some(x => t.includes(x))) return 50;
  if (['CRJ', 'CR7', 'CR9', 'E14', 'E17', 'E19', 'E29', 'E75', 'E7W', 'EMB', 'ERJ', 'DH8', 'DHC', 'DASH', 'AT4', 'AT7', 'ATR', 'Q400'].some(x => t.includes(x))) return 30;
  return 40;
}
function shortUntil(ms) {
  const m = Math.max(0, Math.round(ms / 60000));
  if (m < 60) return `${m}m`;
  const h = Math.floor(m / 60);
  return h < 10 && m % 60 ? `${h}h\n${m % 60}m` : `${h}h`; // two short lines: the ring is too small for "2h 1m" in one
}
// "HH:MM" (airport time) moved by some minutes, for display.
function hhmmPlus(v, mins) {
  const m = /^(\d{1,2}):(\d{2})/.exec(String(v || ''));
  if (!m) return '';
  const t = (((+m[1] * 60 + +m[2] + mins) % 1440) + 1440) % 1440;
  return tm(`${String(Math.floor(t / 60)).padStart(2, '0')}:${String(t % 60).padStart(2, '0')}`);
}
function Dock({ tabs, tab, onTab, plans, status, marks, onOpenNext, badge }) {
  useLiveClock();
  const navRef = React.useRef(null);
  const liveTextRef = React.useRef(null);
  const liveTitleRef = React.useRef(null);
  const tileRef = React.useRef(null);
  const rects = React.useRef(null); // where each tab and the tile were last time
  const [folded, setFolded] = useState(false);
  const [pastHero, setPastHero] = useState(false);
  const now = Date.now();
  const next = nextFlightOf(plans, status, marks, now);
  const soon = next && !next.cancelled && next.dep - now < 24 * 3600e3;
  const flying = soon && next.dep <= now;
  const showLive = Boolean(soon) && (tab !== 'plan' || pastHero);
  const canFold = showLive;

  // Remember where everything is, so the next tab switch can glide from there (FLIP).
  const measure = () => {
    const nav = navRef.current;
    if (!nav) return null;
    const out = {};
    nav.querySelectorAll('button[data-tab]').forEach(b => { out[b.dataset.tab] = b.getBoundingClientRect(); });
    if (tileRef.current) out.$tile = tileRef.current.getBoundingClientRect();
    return out;
  };
  React.useLayoutEffect(() => {
    const before = rects.current;
    const nav = navRef.current;
    if (before && nav && motionOK()) {
      nav.querySelectorAll('button[data-tab]').forEach(b => {
        const was = before[b.dataset.tab];
        if (!was) return;
        const dx = was.left - b.getBoundingClientRect().left;
        if (Math.abs(dx) < 1) return;
        const icon = b.querySelector('svg');
        icon.style.transition = 'none';
        icon.style.transform = `translateX(${dx}px)`;
        requestAnimationFrame(() => { icon.style.transition = ''; icon.style.transform = ''; });
      });
      const tile = tileRef.current;
      if (tile && before.$tile) {
        const host = tile.parentElement.getBoundingClientRect();
        const dx = before.$tile.left - host.left;
        tile.style.transition = 'none';
        tile.style.transform = `translateX(${dx}px)`;
        tile.style.width = `${before.$tile.width}px`;
        requestAnimationFrame(() => requestAnimationFrame(() => {
          tile.style.transition = ''; tile.style.transform = ''; tile.style.width = '';
        }));
      }
      const label = nav.querySelector('button[aria-current="page"] .dock-label');
      if (label) flapText(label, label.textContent);
    }
    // Measure once things have settled (after the glide), and again on resize.
    const t = setTimeout(() => { rects.current = measure(); }, 520);
    rects.current = rects.current || measure();
    return () => clearTimeout(t);
  }, [tab]);
  useEffect(() => {
    const again = () => { rects.current = measure(); };
    window.addEventListener('resize', again);
    return () => window.removeEventListener('resize', again);
  }, []);
  useEffect(() => { const t = setTimeout(() => { rects.current = measure(); }, 520); return () => clearTimeout(t); }, [folded, showLive]);

  // Fold while scrolling down, unfold when scrolling up or near the top. Only flips a class on the dock
  // itself (a few times per scroll), so the page never restyles while scrolling.
  useEffect(() => {
    let lastY = window.scrollY;
    let ticking = false;
    const read = () => {
      ticking = false;
      const y = window.scrollY;
      const hero = document.querySelector('.hero');
      const heroEnd = hero ? hero.offsetHeight - 40 : 260;
      setPastHero(y > heroEnd);
      if (y < 80) setFolded(false);
      else if (y > lastY + 6) setFolded(true);
      else if (y < lastY - 10) setFolded(false);
      lastY = y;
    };
    const onScroll = () => { if (!ticking) { ticking = true; requestAnimationFrame(read); } };
    window.addEventListener('scroll', onScroll, { passive: true });
    read();
    return () => window.removeEventListener('scroll', onScroll);
  }, []);
  useEffect(() => { setFolded(false); }, [tab]);

  const isFolded = folded && canFold;
  const live = next && next.live;
  const boardAbs = next && next.dep - boardingLead(next.s) * 60000;
  // Times are the airports' own (like everywhere else in Waypoint), not the phone's.
  const lands = next && hhmmPlus((live && live.arrEst) || next.s.arrTime, 0);
  const boards = next && hhmmPlus(next.time, -boardingLead(next.s));
  const gate = live && live.gate ? `Gate ${live.gate}` : '';
  const join = a => a.filter(Boolean).join(' · ');
  // Longest first: the bar shows the longest that fits on one line (useFitText), never "…".
  const line2s = !soon ? [''] : flying
    ? (() => {
      const after = live && live.baggage ? `belt ${live.baggage}` : live && live.arrGate ? `gate ${live.arrGate}` : '';
      return lands ? [join([`Lands ${lands}`, after]), `Lands ${lands}`] : [after ? `In the air · ${after}` : 'In the air', 'In the air'];
    })()
    : now < boardAbs
      ? (boards ? [join([`Boards ${boards}`, gate]), join([boards, gate]), `Boards ${boards}`] : [gate || `Leaves ${untilText(next.dep - now)}`])
      : [join(['Boarding now', gate]), join(['Boarding', gate]), 'Boarding now'];
  const line2 = line2s[0];
  const line2Fit = useFitText(liveTextRef, line2s);
  const line1Fit = useFitText(liveTitleRef, soon ? [`${next.s.flight} · ${next.s.dep} → ${next.s.arr}`, `${next.s.flight} · ${next.s.arr}`] : ['']);
  const ring = !soon ? 0 : flying
    ? (now - next.dep) / Math.max(1, next.arr - next.dep)
    : 1 - Math.min(1, (next.dep - now) / (24 * 3600e3));
  return (
    <div className={`dock-wrap${isFolded ? ' folded' : ''}${showLive ? ' has-live' : ''}`}>
      <button type="button" className="dock-live" aria-hidden={!showLive} tabIndex={showLive ? 0 : -1}
        aria-label={soon ? `${flying ? 'In the air' : 'Next flight'} ${next.s.flight}, ${next.s.dep} to ${next.s.arr}. ${line2}. Open it.` : undefined}
        onClick={() => soon && onOpenNext(next.s)}>
        {soon && (<>
          <span className="dock-pulse" aria-hidden="true" />
          <AirlineLogo code={String(next.s.flight).slice(0, 2)} size={30} />
          <span className="dock-live-text">
            <b ref={liveTitleRef}>{line1Fit}</b>
            <small ref={liveTextRef}>{line2Fit}</small>
          </span>
          <span className="dock-ring" aria-hidden="true">
            <svg viewBox="0 0 36 36"><circle cx="18" cy="18" r="15" /><circle cx="18" cy="18" r="15" pathLength="100" style={{ strokeDasharray: `${Math.max(2, Math.round(ring * 100))} 100` }} /></svg>
            <i>{flying ? shortUntil(next.arr - now) : shortUntil(next.dep - now)}</i>
          </span>
          <span className="dock-live-bar" aria-hidden="true"><i style={{ width: `${Math.round(ring * 100)}%` }} /></span>
        </>)}
      </button>
      <nav className="tabbar dock" aria-label="Sections" ref={navRef}>
        {tabs.map(t => {
          const on = tab === t.id;
          return (
            <button key={t.id} data-tab={t.id} aria-label={t.label} aria-current={on ? 'page' : undefined}
              onClick={() => { if (on && isFolded) setFolded(false); if (!on) rects.current = measure(); onTab(t.id); }}>
              {on && <span className="dock-tile" ref={tileRef} aria-hidden="true" />}
              <svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true">{t.icon}</svg>
              {on && <span className="dock-label">{t.label}</span>}
              {t.id === 'requests' && badge > 0 && <span className="dock-badge">{badge > 9 ? '9+' : badge}</span>}
            </button>
          );
        })}
      </nav>
    </div>
  );
}

function App({ account: initialAccount, admin, keys: initialKeys, onSignOut }) {
  const [account, setAccount] = useState(() => { forgetOtherOwner(initialAccount.id); return initialAccount; });
  const [serverKeys, setServerKeys] = useState(initialKeys || {});
  const onKeysChanged = k => setServerKeys({ airlabs: k.airlabs.set, adb: k.adb.set, tp: k.tp.set, claude: k.claude?.set, serpapi: k.serpapi?.set });
  const onRenamed = (name, user) => setAccount(a => (user ? { ...a, ...user } : { ...a, name }));
  const [stored, setSettings] = useState(loadSettings);
  // Keys live on the server (the admin manages them); the app only needs to know which exist.
  const settings = useMemo(() => ({
    ...stored, hasAirLabs: Boolean(serverKeys.airlabs), hasAdb: Boolean(serverKeys.adb), hasFares: Boolean(serverKeys.tp), hasLive: Boolean(serverKeys.serpapi),
  }), [stored, serverKeys]);
  const [tab, setTab] = usePersisted('tab', 'plan');
  const [lastLoads, setLastLoads] = usePersisted('lastLoads', null);
  const [flightMode, setFlightMode] = usePersisted('f.mode', 'flight');
  // Departures moved inside the Flight tab.
  useEffect(() => { if (tab === 'departures') { setTab('flight'); setFlightMode('dep'); } }, [tab]);
  const [toast, setToast] = useState('');
  window.__wp24 = settings.clock === '24'; // set while rendering, so every screen below draws with it
  window.__wpAdmin = !!admin; // request counts and data-source notes are for the admin only
  document.documentElement.classList.toggle('clock-12', !window.__wp24);
  useEffect(() => { window.__wpHaptics = settings.haptics !== false; }, [settings.haptics]);
  // Sync trips, My flights, My map and itineraries with the account (see syncStart).
  useEffect(() => {
    syncStart(account.id);
    const again = () => { if (!document.hidden) syncPull(); };
    document.addEventListener('visibilitychange', again);
    window.addEventListener('online', again);
    const t = setInterval(again, 3 * 60e3);
    return () => { syncState.user = null; document.removeEventListener('visibilitychange', again); window.removeEventListener('online', again); clearInterval(t); };
  }, [account.id]);
  // The seats you saw follow the account too (sent when they change, read when Waypoint opens or comes back).
  useEffect(() => {
    seenStore.on = true;
    syncSeen(true);
    const again = () => { if (document.visibilityState === 'visible') { syncSeen(); if (loadsFeed.data || loadsFeed.failed) refreshLoads(); } };
    document.addEventListener('visibilitychange', again);
    window.addEventListener('online', again);
    const t = setInterval(again, 5 * 60e3);
    return () => { seenStore.on = false; document.removeEventListener('visibilitychange', again); window.removeEventListener('online', again); clearInterval(t); };
  }, [account.id]);
  // "What did you see?": asked once when you come back from Check loads, never by itself later. The phone may have
  // closed the page meanwhile, so what to ask about is kept in its storage (wp.seenAsk, three hours at most).
  const [seenFor, setSeenFor] = useState(null);
  useEffect(() => {
    let t = null;
    const ask = () => {
      if (document.visibilityState !== 'visible') return;
      let p = null;
      try { p = JSON.parse(lsGet('wp.seenAsk') || 'null'); } catch {}
      if (!p || Date.now() - p.at < 2500) return; // the travel site is only just opening
      lsSet('wp.seenAsk', null);
      if (Date.now() - p.at > 3 * 3600e3 || (p.depAbs && p.depAbs < Date.now() - 30 * 60e3)) return;
      clearTimeout(t);
      t = setTimeout(() => setSeenFor(p), 350);
    };
    ask();
    document.addEventListener('visibilitychange', ask);
    window.addEventListener('focus', ask);
    window.addEventListener('pageshow', ask);
    return () => {
      clearTimeout(t);
      document.removeEventListener('visibilitychange', ask);
      window.removeEventListener('focus', ask);
      window.removeEventListener('pageshow', ask);
    };
  }, []);
  // Flight-data limit notices: say why results are only saved ones (at most once a minute per message).
  const lastQuota = React.useRef({ msg: '', t: 0 });
  useEffect(() => {
    const h = e => {
      const msg = e.detail || '';
      if (msg && (msg !== lastQuota.current.msg || Date.now() - lastQuota.current.t > 60e3)) { setToast(msg); lastQuota.current = { msg, t: Date.now() }; }
    };
    window.addEventListener('wp-quota', h);
    return () => window.removeEventListener('wp-quota', h);
  }, []);
  // Beta (the admin's switches): the BETA label, a one-time welcome, feedback and the survey.
  const beta = useBeta();
  const [feedbackOpen, setFeedbackOpen] = useState(false);
  const [surveyOpen, setSurveyOpen] = useState(false);
  const [betaMenu, setBetaMenu] = useState(false);
  const [welcomeAgain, setWelcomeAgain] = useState(false);
  const [welcomeSeen, setWelcomeSeen] = useState(() => Boolean(lsGet(BETA_WELCOME)));
  const [surveyLater, setSurveyLater] = useState(() => Number(lsGet(SURVEY_LATER)) || 0);
  // Feature counts: on while signed in; one "opened Waypoint" per open, and each tab as it's shown.
  useEffect(() => { usageOn = true; track('app:open'); return () => { flushUsage(); usageOn = false; }; }, []);
  // A tab counts once it has been on screen for a moment (a link that opens another screen flashes Home first).
  useEffect(() => {
    if (tab === 'departures') return;
    const t = setTimeout(() => track(`tab:${tab}`), 1500);
    return () => clearTimeout(t);
  }, [tab]);
  // Home Screen guide: shown once on the first open in a phone browser; Settings can reopen it.
  const [a2hs, setA2hs] = useState(false);
  // The beta welcome comes first on a tester's first open (it has its own Home Screen button), so the guide
  // waits for the beta switches and skips this open when the welcome is due; it shows on the next one.
  const welcomeDue = React.useRef(null);
  welcomeDue.current = beta.loaded ? (beta.on && !welcomeSeen && !IN_APP) : null;
  useEffect(() => {
    const open = () => setA2hs(true);
    window.addEventListener('wp-a2hs', open);
    let seen = true;
    try { seen = Boolean(localStorage.getItem(A2HS_KEY)); } catch {}
    const phone = /iPhone|iPod|Android.+Mobile/.test(navigator.userAgent);
    let tries = 0, t = null;
    const tryOpen = () => {
      if (welcomeDue.current === null && tries++ < 8) { t = setTimeout(tryOpen, 500); return; }
      if (!welcomeDue.current) open();
    };
    if (!seen && phone && !isStandalone()) t = setTimeout(tryOpen, 1500);
    return () => { window.removeEventListener('wp-a2hs', open); if (t) clearTimeout(t); };
  }, []);
  const showWelcome = welcomeAgain || (beta.loaded && beta.on && !welcomeSeen && !IN_APP && !a2hs);
  const closeWelcome = () => { setWelcomeAgain(false); setWelcomeSeen(true); lsSet(BETA_WELCOME, String(Date.now())); };
  const showSurveyCard = beta.survey.open && !beta.survey.answered && Date.now() - surveyLater > 3 * 86400e3;
  const closeA2hs = () => { setA2hs(false); try { localStorage.setItem(A2HS_KEY, String(Date.now())); } catch {} };
  const [profileOpen, setProfileOpen] = useState(false);
  const [homeInfo, setHomeInfo] = useState(false);
  const [homeStatus, setHomeStatus] = useState({});
  const [boardAsk, setBoardAsk] = useState(null); // { dir, n }: Flights' first page asked for today's board at home
  const [quickAdd, setQuickAdd] = useState(false);
  const [assistOpen, setAssistOpen] = useState(false);
  const [notesOpen, setNotesOpen] = useState(false);
  const notes = useInbox();
  // The red number of unread notifications on Waypoint's Home Screen icon (Settings → Notifications; saved on the
  // account too, so the service worker sets it when a push arrives). The iPhone app keeps its own.
  useEffect(() => {
    if (IN_APP || !('setAppBadge' in navigator)) return;
    const n = stored.badge !== false ? notes.unread || 0 : 0;
    Promise.resolve(n ? navigator.setAppBadge(n) : navigator.clearAppBadge()).catch(() => {});
  }, [notes.unread, stored.badge]);
  // Open what a notification points at: '/?tab=requests' or '/?flight=DL123&date=2026-10-09'.
  const goUrl = url => {
    let qs;
    try { qs = new URL(url || '/', location.origin).searchParams; } catch { return; }
    if (qs.get('ask')) { setAssistOpen(true); return; }
    if (['dep', 'arr', 'log', 'flight'].includes(qs.get('fmode'))) { setFlightMode(qs.get('fmode')); setTab('flight'); return; }
    if (['routes', 'anywhere', 'cost', 'loads'].includes(qs.get('rmode'))) { try { localStorage.setItem(STATE_KEY + 'r.mode', JSON.stringify(qs.get('rmode'))); } catch {} window.dispatchEvent(new CustomEvent('wp-rmode', { detail: qs.get('rmode') })); setTab('routes'); return; }
    if (qs.get('survey')) { setSurveyOpen(true); return; }
    if (qs.get('feedback')) { setFeedbackOpen(true); return; }
    if (qs.get('tab') === 'requests') { setTab('requests'); setRequestsKey(Date.now()); }
    else if (qs.get('tab') === 'settings') {
      openSettings();
      // Feedback someone sent (the admin's bell): straight to Settings → Beta.
      if (qs.get('beta')) { setTimeout(() => document.getElementById('admin-beta')?.scrollIntoView({ block: 'start', behavior: 'smooth' }), 400); return; }
      // Someone wrote to support (the admin's bell): that conversation, open.
      if (qs.get('support')) {
        setSupportFocus({ id: qs.get('support'), n: Date.now() });
        setTimeout(() => document.getElementById('admin-support')?.scrollIntoView({ block: 'start', behavior: 'smooth' }), 400);
        return;
      }
    }
    else if (qs.get('tab') === 'help' || qs.get('support')) { openHelp({ support: qs.get('support') || undefined, article: qs.get('article') || undefined }); return; }
    else if (qs.get('trip')) openSharedTrip(qs.get('trip'));
    else if (['plan', 'routes', 'map'].includes(qs.get('tab'))) setTab(qs.get('tab'));
    else if (qs.get('tab') === 'flight') { setFlightMode('flight'); setTab('flight'); }
    else if (qs.get('flight') && qs.get('date')) {
      setFlightRequest({ flight: qs.get('flight'), date: qs.get('date'), n: Date.now() });
      setTab('flight'); setFlightMode('flight');
      // A reminder to check loads: a browser can't open the travel site by itself, so point at the button.
      if (qs.get('loads') === '1') setToast(`Tap Check loads to open your employee travel site for ${qs.get('flight')}.`);
    }
    window.scrollTo(0, 0);
  };
  const [assistChat, setAssistChat] = useState({
    msgs: [{ from: 'bot', text: "Hi! I can find flights on a route, check a flight's status, look up shared loads, or explain how to use Waypoint.", chips: ASSIST_START }],
    ctx: {},
  });
  // Settings opens from the profile icon as its own screen; Back returns to the tab you were on.
  const backTab = React.useRef('plan');
  const openSettings = () => { if (tab !== 'settings') backTab.current = tab; setTab('settings'); window.scrollTo(0, 0); };
  // Help opens from the profile menu, Settings, Home's tips or a link; Back returns to the tab you were on.
  const [helpRequest, setHelpRequest] = useState(null);
  const [supportFocus, setSupportFocus] = useState(null);
  const openHelp = (req = {}) => {
    if (tab !== 'help' && tab !== 'settings') backTab.current = tab;
    setTab('help'); setHelpRequest({ ...req, n: Date.now() }); window.scrollTo(0, 0);
  };

  // Coming back from Delta's tool: scroll to the flight you were checking.
  useEffect(() => {
    const back = () => {
      if (document.visibilityState !== 'visible' || !lastLoads) return;
      if (Date.now() - lastLoads.at > 60 * 60 * 1000) return;
      setTimeout(() => {
        const el = [...document.querySelectorAll(`[id="${legKey(lastLoads.flight, lastLoads.date)}"]`)]
          .find(n => n.offsetParent !== null);
        if (el) el.scrollIntoView({ block: 'center' });
      }, 150);
    };
    back();
    document.addEventListener('visibilitychange', back);
    return () => document.removeEventListener('visibilitychange', back);
  }, [lastLoads, tab]);

  const [marks, setMarks] = usePersisted('marks', {});
  const [plans, setPlans] = usePersisted('plans', []);
  const [flown, setFlown] = usePersisted('flown', []);
  // Trip ideas saved from Ask Waypoint's planner (synced to the account; shown in Map → Saved trips).
  const [savedTrips, setSavedTrips] = usePersisted('itineraries', []);
  const saveTrip = (pick, plan) => {
    setSavedTrips(list => [{ ...pick, id: Date.now().toString(36), saved: Date.now(), month: plan?.prefs?.month ?? null, source: plan?.source || 'guide' }, ...list].slice(0, 30));
    setToast(`Saved your ${pick.city} itinerary (Map → Saved trips).`);
  };
  const isFlown = segs => segs.every(s => flown.some(f => f.flight === s.flight && f.date === s.date && f.dep === s.dep));
  // Save flights to My flights; reuses the phone's copy of the flight so the aircraft and tail come along.
  const logFlights = async (segs, legs) => {
    track('log:add');
    const out = [];
    for (const s of segs) {
      let f = null;
      const e = legs ? legs.find(x => x.dep === s.dep) : null;
      if (e) f = flownFromLeg(s.flight, s.date, e);
      else {
        try {
          const d = await apiCached('/api/flight', { flight: s.flight, date: s.date }, settings, 6 * 3600e3);
          const leg = d.legs?.find(x => x.dep === s.dep);
          if (leg) f = flownFromLeg(s.flight, s.date, leg);
        } catch {}
      }
      out.push({ ...(f || flownFromSeg(s)), date: s.date, dep: s.dep, arr: s.arr });
    }
    setFlown(list => [...list, ...out.filter(f => !list.some(x => flownId(x) === flownId(f)))]);
    setToast(`Saved ${out.map(f => f.flight).join(' + ')} to My flights (Flights → My flights).`);
  };
  const [sheet, setSheet] = usePersisted('sheet', null);
  const setMark = (key, patch) => setMarks(m => ({ ...m, [key]: { ...(m[key] || {}), ...patch } }));

  const openTrip = trip => setSheet(trip);
  const [pushInfo, setPushInfo] = useState(null);
  const [requestsKey, setRequestsKey] = useState(0);
  const [flightSheet, setFlightSheet] = useState(null);
  useEffect(() => {
    if ('serviceWorker' in navigator) navigator.serviceWorker.register('/sw.js').catch(() => {});
    fetch('/api/push/key').then(r => r.json()).then(setPushInfo).catch(() => {});
    // Opened from a notification: show that flight.
    const qs = new URLSearchParams(location.search);
    if (qs.get('tab') === 'requests') {
      setTab('requests');
      setRequestsKey(Date.now());
      history.replaceState(null, '', '/');
    }
    if (qs.get('flight') && qs.get('date')) {
      setFlightRequest({ flight: qs.get('flight'), date: qs.get('date'), n: Date.now() });
      setTab('flight'); setFlightMode('flight');
      if (qs.get('loads') === '1') setToast(`Tap Check loads to open your employee travel site for ${qs.get('flight')}.`);
      history.replaceState(null, '', '/');
    }
    if (qs.get('trip')) { openSharedTrip(qs.get('trip')); history.replaceState(null, '', '/'); }
    // The iPhone app opens each of its web tabs straight on that page; notices the admin sends open a screen
    // (or the survey, or Send feedback) the same way.
    if (['routes', 'map', 'settings', 'plan', 'flight', 'help'].includes(qs.get('tab')) || qs.get('survey') || qs.get('feedback') || qs.get('support') || qs.get('ask') || qs.get('fmode') || qs.get('rmode')) {
      goUrl(location.href);
      history.replaceState(null, '', '/');
    }
  }, []);
  // A trip a companion sent: show who and what, then add it to Home with them as a companion.
  async function openSharedTrip(id) {
    setTab('plan');
    try {
      const d = await api(`/api/companions/trip/${encodeURIComponent(id)}`);
      if (d.from.id === account.id) return;
      if (!await askConfirm(`${d.from.name} shared "${d.plan.title}" with you. Add it to your trips? You'll be able to tell each other when you get on.`, { ok: 'Add to trips' })) return;
      const who = { id: d.from.id, name: d.from.name };
      setPlans(ps => {
        const have = ps.find(p => p.key === d.plan.key);
        if (have) return ps.map(p => (p.key === d.plan.key ? { ...p, companions: [...(p.companions || []).filter(c => c.id !== who.id), who] } : p));
        return [...ps, { ...d.plan, companions: [who] }].sort((a, b) => a.key.slice(-10).localeCompare(b.key.slice(-10)));
      });
      setToast(`Added "${d.plan.title}" to your trips.`);
    } catch (e) { setToast(e.message); }
  }

  const b64ToBytes = b64 => {
    const pad = '='.repeat((4 - (b64.length % 4)) % 4);
    const raw = atob((b64 + pad).replace(/-/g, '+').replace(/_/g, '/'));
    return Uint8Array.from(raw, c => c.charCodeAt(0));
  };
  const currentSubscription = async () => {
    const reg = await navigator.serviceWorker.ready;
    return reg.pushManager.getSubscription();
  };
  // Subscribe this phone, replacing a registration made with an older key
  // (Apple refuses pushes for those).
  const ensureSubscription = async () => {
    const info = await fetch('/api/push/key').then(r => r.json());
    const reg = await navigator.serviceWorker.ready;
    const want = b64ToBytes(info.publicKey);
    let sub = await reg.pushManager.getSubscription();
    if (sub) {
      const have = sub.options?.applicationServerKey ? new Uint8Array(sub.options.applicationServerKey) : null;
      if (!have || have.length !== want.length || have.some((b, i) => b !== want[i])) {
        await sub.unsubscribe().catch(() => {});
        sub = null;
      }
    }
    if (!sub) sub = await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: want });
    setPushInfo(info);
    return { info, sub };
  };
  const sendTest = async sub => {
    const r = await fetch('/api/push/test', {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ subscription: sub.toJSON() }),
    }).then(x => x.json()).catch(e => ({ ok: false, detail: e.message }));
    if (r.ok) return { ok: true };
    const why = r.status === 403 ? "Apple's push service refused the server's credentials"
      : r.status === 404 || r.status === 410 ? 'this phone\'s registration expired; try again'
      : r.status === 400 ? 'the push request was malformed' : 'the push service did not accept it';
    return { ok: false, message: `${why}${r.status ? ` (${r.status}${r.detail ? `: ${r.detail}` : ''})` : r.detail ? ` (${r.detail})` : ''}.` };
  };
  // Settings: check everything and send a test.
  const testAlerts = async () => {
    const standalone = window.navigator.standalone === true || window.matchMedia?.('(display-mode: standalone)').matches;
    if (!('serviceWorker' in navigator) || !('PushManager' in window) || !('Notification' in window)) {
      return standalone ? 'This iPhone version does not support web notifications (needs iOS 16.4 or later).'
        : 'Open Waypoint from its Home Screen icon. iPhone only allows notifications there.';
    }
    if (Notification.permission === 'denied') return 'Notifications are blocked. Turn them on in iPhone Settings → Notifications → Waypoint.';
    const permission = Notification.permission === 'granted' ? 'granted' : await Notification.requestPermission();
    if (permission !== 'granted') return 'Notifications were not allowed.';
    try {
      const { info, sub } = await ensureSubscription();
      if (!info.ready) return 'Your phone is ready, but the server is missing ALERT_SECRET or AIRLABS_API_KEY.';
      // Refresh any watched plans with the current registration.
      plans.filter(p => p.watch).forEach(p => fetch('/api/watch', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ id: p.watch.id, subscription: sub.toJSON(), plan: p }),
      }).catch(() => {}));
      Object.entries(flightAlerts).forEach(([k, w]) => {
        const segs = plans.flatMap(p => p.options).find(o => alertKey(o.segments) === k)?.segments;
        if (segs) fetch('/api/watch', { method: 'POST', headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ id: w.id, subscription: sub.toJSON(), plan: { title: segs.map(x => x.flight).join(' + '), options: [{ segments: segs }] } }) }).catch(() => {});
      });
      const t = await sendTest(sub);
      return t.ok ? 'Test sent. It should appear within a few seconds. If not, check Focus or Do Not Disturb.'
        : `Test failed: ${t.message}`;
    } catch (e) {
      return `Couldn't set up notifications: ${e.message}`;
    }
  };

  const toggleAlerts = async (plan, on) => {
    try {
      if (!on) {
        if (plan.watch) await fetch(`/api/watch/${plan.watch.id}`, { method: 'DELETE' });
        setPlans(ps => ps.map(p => (p.key === plan.key ? { ...p, watch: null } : p)));
        setToast('Notifications stopped for this plan.');
        return;
      }
      if (!('serviceWorker' in navigator) || !('PushManager' in window) || !('Notification' in window)) {
        setToast('To get alerts on iPhone, add Waypoint to your Home Screen (Share → Add to Home Screen) and open it from there.');
        return;
      }
      const permission = await Notification.requestPermission();
      if (permission !== 'granted') {
        setToast('Notifications are off. Turn them on in iPhone Settings → Notifications → Waypoint.');
        return;
      }
      const { info, sub } = await ensureSubscription();
      const res = await fetch('/api/watch', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ id: plan.watch?.id, subscription: sub.toJSON(), plan }),
      });
      const d = await res.json();
      if (!res.ok) throw new Error(d.error || 'Could not turn on alerts');
      setPlans(ps => ps.map(p => (p.key === plan.key ? { ...p, watch: { id: d.id } } : p)));
      track('alerts:on');
      const t = await sendTest(sub);
      setToast(!info.ready ? 'Alerts are saved, but the server still needs its one-time alert setup (see the README).'
        : t.ok ? 'Notifications on. A test notification is on its way.' : `Alerts saved, but the test failed: ${t.message}`);
    } catch (e) {
      setToast(`Couldn't turn on alerts: ${e.message}`);
    }
  };
  // Per-flight phone alerts: switched on by hand for one flight (or one connecting option), on Home
  // or on any looked-up flight. Adding flights to a trip never turns alerts on by itself.
  const [flightAlerts, setFlightAlerts] = usePersisted('flightAlerts', {});
  const alertKey = segs => segs.map(segKey).join('>');
  const hasAlerts = segs => Boolean(flightAlerts[alertKey(segs)]);
  useEffect(() => {
    // Forget alerts for flights that landed long ago (the server drops them by itself).
    const now = Date.now();
    const keep = Object.fromEntries(Object.entries(flightAlerts).filter(([, w]) => !w.until || w.until > now));
    if (Object.keys(keep).length !== Object.keys(flightAlerts).length) setFlightAlerts(keep);
  }, []);
  const toggleFlightAlerts = async (segs, on) => {
    const k = alertKey(segs);
    const name = segs.map(x => x.flight).join(' + ');
    try {
      if (!on) {
        const w = flightAlerts[k];
        if (w) await fetch(`/api/watch/${w.id}`, { method: 'DELETE' }).catch(() => {});
        setFlightAlerts(m => { const n = { ...m }; delete n[k]; return n; });
        setToast(`Alerts off for ${name}.`);
        return;
      }
      if (!('serviceWorker' in navigator) || !('PushManager' in window) || !('Notification' in window)) {
        setToast('To get alerts on iPhone, add Waypoint to your Home Screen (Share → Add to Home Screen) and open it from there.');
        return;
      }
      const permission = await Notification.requestPermission();
      if (permission !== 'granted') { setToast('Notifications are off. Turn them on in iPhone Settings → Notifications → Waypoint.'); return; }
      const { info, sub } = await ensureSubscription();
      const last = segs[segs.length - 1];
      const plan = { title: `${name} ${segs[0].dep}→${last.arr}`, options: [{ segments: segs }] };
      const res = await fetch('/api/watch', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ id: flightAlerts[k]?.id, subscription: sub.toJSON(), plan }),
      });
      const d = await res.json();
      if (!res.ok) throw new Error(d.error || 'Could not turn on alerts');
      const until = (last.arrAbs || (segs[0].depAbs ? segs[0].depAbs + 12 * 3600e3 : Date.parse(`${segs[0].date}T23:59:00Z`) + 86400e3)) + 3 * 3600e3;
      setFlightAlerts(m => ({ ...m, [k]: { id: d.id, until } }));
      track('alerts:on');
      setToast(!info.ready ? 'Alerts are saved, but the server still needs its one-time alert setup.'
        : `Alerts on for ${name}: delays, gate changes and cancellations.`);
    } catch (e) {
      setToast(`Couldn't turn on alerts: ${e.message}`);
    }
  };

  // Every flight on Home gets phone alerts automatically (one watch per trip, kept in step as
  // flights are added, moved or removed). Needs notifications allowed on this phone; the
  // Settings switch "Alerts for flights on Home" turns it off.
  const autoAlerts = settings.autoAlerts !== false;
  const pushOk = typeof window !== 'undefined' && 'serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window;
  const watchSig = JSON.stringify(plans.map(p => [p.key, p.options.map(o => o.segments.map(segKey))]));
  const syncedWatches = React.useRef(plans.filter(p => p.watch).map(p => p.watch.id));
  const [notifyAsked, setNotifyAsked] = useState(0);
  useEffect(() => {
    if (!pushOk || Notification.permission !== 'granted') return;
    let alive = true;
    (async () => {
      const sub = await currentSubscription().catch(() => null) || (autoAlerts ? (await ensureSubscription().catch(() => ({}))).sub : null);
      if (!alive || !sub) return;
      const ids = {};
      for (const p of plans) {
        if (!autoAlerts) { if (p.watch) fetch(`/api/watch/${p.watch.id}`, { method: 'DELETE' }).catch(() => {}); continue; }
        try {
          const r = await fetch('/api/watch', {
            method: 'POST', headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ id: p.watch?.id, subscription: sub.toJSON(), plan: p }),
          }).then(x => x.json());
          if (r.id) ids[p.key] = r.id;
        } catch {}
      }
      if (!alive) return;
      // Trips removed from Home: stop their alerts.
      const keep = new Set(Object.values(ids));
      (syncedWatches.current || []).filter(id => !keep.has(id)).forEach(id => fetch(`/api/watch/${id}`, { method: 'DELETE' }).catch(() => {}));
      syncedWatches.current = [...keep];
      setPlans(ps => (ps.some(p => (ids[p.key] || null) !== (p.watch?.id || null))
        ? ps.map(p => ({ ...p, watch: ids[p.key] ? { id: ids[p.key] } : null })) : ps));
    })();
    return () => { alive = false; };
  }, [watchSig, autoAlerts, notifyAsked]);
  // Ask once, from a tap (iPhone only allows the question then): adding a flight to Home.
  const askForAlerts = async () => {
    if (!pushOk || !autoAlerts || Notification.permission !== 'default') return;
    try {
      const p = await Notification.requestPermission();
      if (p === 'granted') { track('alerts:on'); await ensureSubscription().catch(() => {}); setNotifyAsked(n => n + 1); }
    } catch {}
  };

  // Load requests: ask for loads, and opt this phone in or out of request notifications.
  const askLoads = async seg => {
    track('loads:ask');
    try {
      const d = await reqApi(settings, 'POST', '', {
        flight: seg.flight, airline: seg.airline, dep: seg.dep, arr: seg.arr, date: seg.date, time: seg.time,
        note: seg.note, sig: seg.sig,
      });
      setToast(d.existed ? `Someone already asked about ${seg.flight}. See the Requests tab.` : `Asked for loads on ${seg.flight}. Answers show in the Requests tab.`);
      setRequestsKey(Date.now());
      return true;
    } catch (e) {
      setToast(`Couldn't ask: ${e.message}`);
      return false;
    }
  };
  const requestPush = async mode => {
    try {
      let subscription = null;
      if (IN_APP) {
        // The iPhone app sends its own notifications (Apple push from the bell).
        await reqApi(settings, 'POST', '/push', { subscription: null, mode, app: true });
        setToast(mode === 'all' ? "You'll get a notification for new requests and for answers to yours."
          : mode === 'answers' ? "You'll get a notification when someone answers your requests." : 'Request notifications are off.');
        return;
      }
      if (mode !== 'off') {
        if (!('serviceWorker' in navigator) || !('PushManager' in window) || !('Notification' in window)) {
          setToast('To get notifications on iPhone, add Waypoint to your Home Screen (Share → Add to Home Screen) and open it from there.');
          return;
        }
        if (await Notification.requestPermission() !== 'granted') {
          setToast('Notifications are off. Turn them on in iPhone Settings → Notifications → Waypoint.');
          return;
        }
        subscription = (await ensureSubscription()).sub.toJSON();
      }
      await reqApi(settings, 'POST', '/push', { subscription, mode });
      setToast(mode === 'all' ? "You'll get a notification for new requests and for answers to yours."
        : mode === 'answers' ? "You'll get a notification when someone answers your requests." : 'Request notifications are off.');
    } catch (e) {
      setToast(`Couldn't change notifications: ${e.message}`);
    }
  };

  const openStaffTraveler = seg => {
    const details = `${seg.flight} ${seg.dep}-${seg.arr} ${fmtDay(seg.date)}${seg.time ? ' ' + tm(seg.time) : ''}`;
    try { navigator.clipboard?.writeText(details); } catch {}
    window.open('https://stafftraveler.com/', '_blank', 'noopener');
    setToast(`Copied "${details}" for your StaffTraveler request.`);
  };
  const [routesRequest, setRoutesRequest] = useState(null);
  const openExplore = ({ from, to, date }) => {
    setRoutesRequest({ from, to, date, n: Date.now() });
    setTab('routes');
    window.scrollTo(0, 0);
    setToast(`Set up ${from} to ${to}. Tap Search routes.`);
  };

  // From Home's board when a trip has nothing left: other ways there, searched at once.
  const findFlights = ({ from, to, date }) => {
    setRoutesRequest({ from, to, date: date < todayISO() ? todayISO() : date, n: Date.now(), auto: true });
    setTab('routes');
    window.scrollTo(0, 0);
  };
  // "Add DL2310 as Plan C": the flight joins that trip, also when it leaves the next day.
  const addBackup = (key, segs, letter) => {
    track('home:backup');
    const id = segs.map(segKey).join('>');
    setPlans(ps => ps.map(p => (p.key !== key || p.options.some(o => o.segments.map(segKey).join('>') === id) ? p : { ...p, options: [...p.options, { segments: segs }] })));
    setToast(`${segs.map(s => s.flight).join(' + ')} is now Plan ${letter}.`);
  };

  // Family links: create once, then keep them in step with plan changes.
  const shareNow = async plan => {
    track('home:share');
    try {
      const res = await fetch('/api/share', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ plan, id: plan.share?.id, editKey: plan.share?.editKey }),
      });
      const d = await res.json();
      if (!res.ok) throw new Error(d.error || 'Share failed');
      setPlans(ps => ps.map(p => (p.key === plan.key ? { ...p, share: { id: d.id, editKey: d.editKey } } : p)));
      const link = `${location.origin}/?share=${d.id}`;
      try { await navigator.clipboard?.writeText(link); } catch {}
      setToast(d.persistent ? 'Family link copied. Paste it into a text.'
        : 'Family link copied. Turn on the shared cache so it keeps working after the server sleeps.');
    } catch (e) {
      setToast(`Couldn't share: ${e.message}`);
    }
  };
  const sharedSig = JSON.stringify(plans.filter(p => p.share).map(p => [p.key, p.options, p.stays || null]));
  useOnChange(() => {
    plans.filter(p => p.share).forEach(p => {
      fetch('/api/share', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ plan: p, id: p.share.id, editKey: p.share.editKey }),
      }).catch(() => {});
    });
  }, [sharedSig]);

  const addToPlan = trip => {
    track('home:add');
    askForAlerts();
    const segs = trip.segments;
    const key = `${segs[0].dep}|${segs[segs.length - 1].arr}|${segs[0].date}`;
    const id = segs.map(s => s.flight).join('>');
    setPlans(ps => {
      const existing = ps.find(p => p.key === key);
      if (existing) {
        if (existing.options.some(o => o.segments.map(s => s.flight).join('>') === id)) return ps;
        return ps.map(p => (p.key === key ? { ...p, options: [...p.options, { segments: segs }] } : p));
      }
      return [...ps, { key, title: tripTitle(trip), options: [{ segments: segs }] }]
        .sort((a, b) => a.key.slice(-10).localeCompare(b.key.slice(-10)));
    });
    setToast(`Added to your trips: ${tripTitle(trip)}.`);
  };

  const openTravelNet = seg => {
    track('loads:check');
    try { navigator.clipboard?.writeText(seg.flight); } catch {}
    window.open(settings.loadsUrl || TRAVELNET_DEFAULT, '_blank', 'noopener');
    setLastLoads({ flight: seg.flight, date: seg.date, at: Date.now() });
    if (SEEN_FLIGHT.test(seatKey(seg)) && !(seg.depAbs && seg.depAbs < Date.now())) {
      lsSet('wp.seenAsk', JSON.stringify({ flight: seg.flight, date: seg.date, dep: seg.dep, arr: seg.arr, time: seg.time, airline: seg.airline, aircraft: seg.aircraft, est: seg.est, depAbs: seg.depAbs, at: Date.now() }));
    }
    setToast(`Copied ${seg.flight}. Search ${seg.dep} to ${seg.arr}, ${fmtDay(seg.date)} on your travel site.`);
  };
  useEffect(() => { window.applyTheme?.(stored.theme || 'system'); }, [stored.theme]);
  useEffect(() => { window.applyLook?.(lookOf(stored.look)); }, [stored.look]);
  const update = patch => setSettings(s => {
    const next = { ...s, ...patch };
    saveSettings(next);
    return next;
  });
  // iPhone app: tell it the Appearance and home airport (its own screens follow them), and let its
  // Appearance menu change ours.
  useEffect(() => {
    try { window.webkit?.messageHandlers?.wp?.postMessage({ theme: stored.theme || 'system', look: lookOf(stored.look), homeAirport: stored.homeAirport || '', homeAirline: stored.homeAirline || '', loadsUrl: stored.loadsUrl || '', avatarColor: avatarColor(stored, account), clock: stored.clock || '12' }); } catch {}
  }, [stored.theme, stored.look, stored.homeAirport, stored.homeAirline, stored.loadsUrl, stored.avatarColor, stored.clock, account?.id]);
  useEffect(() => {
    if (!IN_APP) return;
    window.__wpSetTheme = t => update({ theme: t });
    window.__wpSetClock = c => update({ clock: c === '24' ? '24' : '12' });
    window.__wpSetLook = l => update({ look: lookOf(l) });
  }, []);
  // Time format is saved on the account (it also decides how notifications are written), so pick up a
  // change made on another device or in the iPhone app.
  useEffect(() => {
    if (!account?.id) return;
    prefsReady.current = false;
    fetch('/api/prefs').then(r => (r.ok ? r.json() : null)).then(p => {
      if (!p) return;
      const patch = {};
      if (['12', '24'].includes(p.clock)) patch.clock = p.clock;
      // Home airport and usual airline follow the account (set here, on another device or in the app).
      if (typeof p.homeAirport === 'string') patch.homeAirport = p.homeAirport;
      if (typeof p.homeAirline === 'string') patch.homeAirline = p.homeAirline;
      // The reminders to check loads are on unless turned off (here or in the iPhone app).
      if (typeof p.lastCall === 'boolean') patch.lastCall = p.lastCall;
      // So is the number on the app icon.
      if (typeof p.badge === 'boolean') patch.badge = p.badge;
      // How long before a flight they like to be at the airport.
      patch.airportLead = p.airportLead || 0;
      // Commutes are made in the iPhone app; Routes lists them under Your routes.
      patch.commutes = Array.isArray(p.commutes) ? p.commutes : [];
      // Which notifications arrive, and quiet hours. Those go by the clock of the phone, so a phone in a new time zone says so.
      patch.alerts = p.alerts || null;
      if (p.alerts?.quiet && ON_A_PHONE && !IN_APP && MY_TZ && p.alerts.tz !== MY_TZ) postJSON('/api/prefs', { alerts: { tz: MY_TZ } }, 'PUT').catch(() => {});
      const missing = {};
      if (p.homeAirport === undefined && stored.homeAirport) missing.homeAirport = stored.homeAirport;
      if (p.homeAirline === undefined && stored.homeAirline !== undefined) missing.homeAirline = stored.homeAirline || '';
      sentPrefs.current = { homeAirport: patch.homeAirport ?? stored.homeAirport, homeAirline: patch.homeAirline ?? stored.homeAirline };
      if (Object.keys(patch).length) update(patch);
      if (Object.keys(missing).length) postJSON('/api/prefs', missing, 'PUT').catch(() => {});
      prefsReady.current = true;
    }).catch(() => {});
  }, [account?.id]);
  // Changing them in Settings (or the profile menu) saves them on the account too.
  const prefsReady = React.useRef(false);
  const sentPrefs = React.useRef({});
  useEffect(() => {
    if (!account?.id || !prefsReady.current) return;
    const now = { homeAirport: stored.homeAirport || '', homeAirline: stored.homeAirline || '' };
    const was = sentPrefs.current;
    if (now.homeAirport === (was.homeAirport || '') && now.homeAirline === (was.homeAirline || '')) return;
    if (now.homeAirport && now.homeAirport.length !== 3) return;
    sentPrefs.current = now;
    postJSON('/api/prefs', now, 'PUT').catch(() => {});
  }, [stored.homeAirport, stored.homeAirline, account?.id]);
  const active = TABS.find(t => t.id === tab);
  const [flightRequest, setFlightRequest] = useState(null);
  // Flights open in the full-screen flight view; the Flight tab stays for typed lookups.
  const sheetFrom = React.useRef(null);
  const openFlight = (flight, date, seg = {}) => {
    track('flight:open');
    const from = lastTap && lastTap.isConnected && !lastTap.closest('.fl-sheet') ? lastTap : null;
    sheetFrom.current = from;
    transition(() => setFlightSheet({ ...seg, flight, date }), from);
  };
  const closeFlight = () => {
    if (!motionOK()) { setFlightSheet(null); return; }
    const back = sheetFrom.current;
    document.documentElement.classList.add('vt');
    const t = document.startViewTransition(() => {
      ReactDOM.flushSync(() => setFlightSheet(null));
      if (back && back.isConnected) back.style.viewTransitionName = 'wp-card';
    });
    t.finished.finally(() => { if (back) back.style.viewTransitionName = ''; document.documentElement.classList.remove('vt'); });
  };
  const [requestPrefill, setRequestPrefill] = useState(null);
  const [costRequest, setCostRequest] = useState(null);
  const prefillRequest = p => { setRequestPrefill({ ...p, n: Date.now() }); setTab('requests'); window.scrollTo(0, 0); };
  const inPlan = segs => {
    const id = segs.map(s => s.flight).join('>');
    return plans.some(p => p.key.endsWith(segs[0].date) && p.options.some(o => o.segments.map(s => s.flight).join('>') === id));
  };
  // Every plan of a trip in one question (AskAllSheet shows what went wrong when nothing was asked).
  const askLoadsMany = async (segs, note) => {
    track('loads:askAll');
    const d = await reqApi(settings, 'POST', '/batch', { note,
      flights: segs.map(s => ({ flight: s.flight, airline: s.airline, dep: s.dep, arr: s.arr, date: s.date, time: s.time, depAbs: s.depAbs, sig: s.sig })) });
    const n = d.added + d.existed;
    setToast([d.added ? `Asked for loads on ${n > 1 ? `${n} flights` : d.requests[0].flight}. Answers show in Requests.`
      : `Someone already asked about ${n > 1 ? 'these' : d.requests[0].flight}. See Requests.`,
      ...d.failed.map(f => (f.message.includes(f.flight) ? f.message : `${f.flight}: ${f.message}`))].join(' '));
    setRequestsKey(Date.now());
    refreshLoads(true);
  };
  const loadsActions = {
    ask: seg => askLoads(seg).then(() => refreshLoads(true)),
    askMany: askLoadsMany,
    toast: setToast,
    openRequests: () => { setTab('requests'); setRequestsKey(Date.now()); window.scrollTo(0, 0); },
    openFlight,
    addToPlan: trip => addToPlan(trip),
    checkLoads: seg => openTravelNet(seg),
    enterSeen: seg => setSeenFor(seg),
  };

  return (
    <div className="app">
      {/* Blue area: profile and greeting, Ask and the bell; Home adds the next flight and shortcuts. */}
      <header className={`hero${tab === 'plan' ? ' hero-home' : ''}`}>
        <div className="hero-bar">
          <button type="button" className="avatar-btn" aria-label="Your profile and settings" aria-expanded={profileOpen}
            onClick={() => setProfileOpen(true)}>
            <Avatar account={account} settings={settings} />
          </button>
          <span className="hero-hello">
            <span className="sr-only">{greeting(account.name)}</span>
            {beta.on && <button type="button" className="beta-pill" aria-label="Waypoint beta: send feedback or take the survey" onClick={() => setBetaMenu(true)}>Beta</button>}
          </span>
          <button type="button" className="icon-btn" aria-label="Ask Waypoint" onClick={() => setAssistOpen(true)}>
            <Icon name="ask" />
          </button>
          <button type="button" className="icon-btn bell-btn" aria-label={`Notifications${notes.unread ? `, ${notes.unread} unread` : ''}`}
            onClick={() => { setNotesOpen(true); notes.reload(); }}>
            <Icon name="bell" />
            {notes.unread > 0 && <span className="badge">{notes.unread > 99 ? '99+' : notes.unread}</span>}
          </button>
        </div>
        {tab === 'plan' ? (
          <HomeHero plans={plans} status={homeStatus} marks={marks} settings={settings} tipsOpen={homeInfo}
            onMark={(key, patch, seg) => { setMark(key, patch); setToast(patch.outcome === 'on' ? `You got on ${seg.flight}.` : `Noted: you didn't get on ${seg.flight}.`); }}
            onAddBackup={addBackup} onFind={findFlights}
            onOpen={seg => transition(() => { setFlightRequest({ flight: seg.flight, date: seg.date, n: Date.now() }); setFlightMode('flight'); setTab('flight'); window.scrollTo(0, 0); }, lastTap, 'main.stage')}
            onAdd={() => setQuickAdd(true)} onRoutes={() => { setTab('routes'); window.scrollTo(0, 0); }}
            onTips={() => setHomeInfo(v => !v)} />
        ) : active && (
          <div className="hero-title" key={tab}>
            <h1>{active.label}</h1>
            <p>{tab === 'routes' && settings.homeAirport ? <HomeCityLine code={settings.homeAirport} /> : active.title}</p>
          </div>
        )}
      </header>
      {notesOpen && <NotificationPanel inbox={notes} onClose={() => setNotesOpen(false)}
        onGo={url => { setNotesOpen(false); goUrl(url); }} />}
      {assistOpen && (
        <Assistant settings={settings} chat={assistChat} setChat={setAssistChat}
          onClose={() => { if (askInApp(null)) return; setAssistOpen(false); }}
          onGo={t => { if (askInApp(`/?tab=${t}`)) return; setAssistOpen(false); if (t === 'flight') setFlightMode('flight'); setTab(t); window.scrollTo(0, 0); }}
          onOpenFlight={seg => { if (askInApp(`/?flight=${encodeURIComponent(seg.flight)}&date=${seg.date}`)) return; openFlight(seg.flight, seg.date, seg); }}
          onAddPlan={addToPlan} inPlan={inPlan}
          onAsk={seg => askLoads(seg).then(() => refreshLoads(true))}
          savedTrips={savedTrips} onSaveTrip={saveTrip}
          onFindFlights={code => { if (askInApp(`/?tab=routes&from=${settings.homeAirport || ''}&to=${code}`)) return; setAssistOpen(false); openExplore({ from: settings.homeAirport, to: code, date: todayISO() }); }}
          onHelp={q => { if (askInApp('/?tab=help')) return; setAssistOpen(false); openHelp({ q }); }} />
      )}
      {quickAdd && (
        <QuickAdd settings={settings} onAdd={addToPlan} inPlan={inPlan} onClose={() => setQuickAdd(false)}
          onRoutes={() => { setTab('routes'); window.scrollTo(0, 0); }} />
      )}
      {profileOpen && (
        <ProfileMenu account={account} admin={admin} settings={settings} update={update}
          onSettings={() => { setProfileOpen(false); openSettings(); }}
          onFeedback={() => { setProfileOpen(false); setFeedbackOpen(true); }}
          onHelp={() => { setProfileOpen(false); openHelp(); }}
          onSignOut={onSignOut} onClose={() => setProfileOpen(false)} />
      )}
      {betaMenu && (
        <BetaMenu beta={beta} onClose={() => setBetaMenu(false)}
          onFeedback={() => { setBetaMenu(false); setFeedbackOpen(true); }}
          onSurvey={() => { setBetaMenu(false); setSurveyOpen(true); }}
          onWelcome={() => { setBetaMenu(false); setWelcomeAgain(true); }} />
      )}
      {feedbackOpen && <FeedbackSheet page={active?.label || ''} onClose={() => setFeedbackOpen(false)} />}
      {surveyOpen && <SurveySheet onClose={() => setSurveyOpen(false)} onDone={beta.markAnswered} />}
      {showWelcome && !feedbackOpen && !surveyOpen && (
        <BetaWelcome name={account.name} onClose={closeWelcome}
          onA2hs={() => { closeWelcome(); setA2hs(true); }} />
      )}
      <LoadsCtx.Provider value={loadsActions}>
      <MarksContext.Provider value={marks}>
      <main className="stage">
        {tab === 'plan' && homeInfo && (
          <div className="home-info" role="note">
            <p>Your trips for upcoming travel days, with a first choice and backups.</p>
            <ul>
              <li>Flights around today update by themselves every few minutes.</li>
              <li>Tap a flight for full details, or Add flight to add one by flight number.</li>
              <li>Flights leave Home by themselves 2 hours after they land. Tap "I flew this" to keep them in My flights.</li>
            </ul>
            <div className="home-info-acts">
              <button type="button" className="link" onClick={() => setHomeInfo(false)}>Got it</button>
              <button type="button" className="link" onClick={() => { setHomeInfo(false); openHelp(); }}>All help and support ›</button>
            </div>
          </div>
        )}
        <OfflineBanner />
        <QuotaBanner admin={admin} onSettings={openSettings} />
        {tab === 'plan' && showSurveyCard && (
          <div className="survey-card" role="note">
            <div className="survey-card-text">
              <b>Help shape Waypoint</b>
              <span>Six quick questions, about two minutes. Anonymous.</span>
            </div>
            <div className="survey-card-acts">
              <button type="button" className="link" onClick={() => { const t = Date.now(); setSurveyLater(t); lsSet(SURVEY_LATER, String(t)); }}>Later</button>
              <button type="button" className="primary" onClick={() => setSurveyOpen(true)}>Take the survey</button>
            </div>
          </div>
        )}
        {!settings.hasAirLabs && !settings.hasAdb && tab !== 'settings' && tab !== 'requests' && tab !== 'map' && (
          <div className="notice">
            {admin ? <>Add the AirLabs key in <button className="link" onClick={openSettings}>Settings</button> to turn on searches.</>
              : "Flight searches aren't set up yet. The admin needs to add the flight data key."}
          </div>
        )}
        <div className="pane" hidden={tab !== 'routes'}><RoutesTab settings={settings} plans={plans} flown={flown} onOpenFlight={openFlight} onLoads={openTrip} request={routesRequest} costRequest={costRequest}
          onAddPlan={addToPlan} inPlan={inPlan} onPrefillRequest={prefillRequest} /></div>

        <div className="pane" hidden={tab !== 'flight'}>
          <div className="segmented mode-switch three" role="tablist">
            {[['flight', 'Flight'], ['dep', 'Departures'], ['arr', 'Arrivals'], ['log', 'My flights']].map(([v, l]) => (
              <button type="button" key={v} role="tab" aria-selected={flightMode === v} onClick={() => setFlightMode(v)}>{l}</button>
            ))}
          </div>
          <div className="pane" hidden={flightMode !== 'flight'}><FlightTab settings={settings} plans={plans} homeStatus={homeStatus} request={flightRequest}
            onBoard={dir => { setFlightMode(dir); setBoardAsk({ dir, n: Date.now() }); window.scrollTo(0, 0); }} onLoads={openTrip} onTravelSite={openTravelNet} onAddPlan={addToPlan} inPlan={inPlan}
            onFlew={logFlights} isFlown={isFlown} hasAlerts={hasAlerts} onFlightAlerts={toggleFlightAlerts} /></div>
          <div className="pane" hidden={flightMode !== 'log'}><FlightLog settings={settings} flown={flown} setFlown={setFlown} onToast={setToast} /></div>
          <div className="pane" hidden={flightMode !== 'dep'}><DeparturesTab dir="dep" ask={boardAsk} settings={settings} onOpenFlight={openFlight} onLoads={openTrip} onExplore={openExplore} /></div>
          <div className="pane" hidden={flightMode !== 'arr'}><DeparturesTab dir="arr" ask={boardAsk} settings={settings} onOpenFlight={openFlight} onLoads={openTrip} onExplore={openExplore} /></div>
        </div>
        <div className="pane" hidden={tab !== 'plan'}>
          <PlanTab settings={settings} plans={plans} setPlans={setPlans} marks={marks} onMark={setMark} onToast={setToast} onLoads={openTrip} onTravelSite={openTravelNet} onShare={shareNow}
            onCost={p => { setCostRequest({ legs: p.options[0].segments.map(x => ({ from: x.dep, to: x.arr, airline: x.airline || x.flight.slice(0, 2) })), n: Date.now() }); setTab('routes'); window.scrollTo(0, 0); }}
            active={tab === 'plan'} onFlew={logFlights} isFlown={isFlown} onStatus={setHomeStatus}
            onEnableAlerts={settings.autoAlerts === false ? null : async () => {
              if (!pushOk) { setToast('To get alerts on iPhone, add Waypoint to your Home Screen (Share → Add to Home Screen) and open it from there.'); return; }
              if (Notification.permission === 'denied') { setToast('Notifications are blocked. Turn them on in iPhone Settings → Notifications → Waypoint.'); return; }
              await askForAlerts();
              if (Notification.permission === 'granted') { setNotifyAsked(n => n + 1); setToast('Notifications are on for every flight on Home.'); }
            }}
            onOpenFlight={seg => transition(() => { setFlightRequest({ flight: seg.flight, date: seg.date, n: Date.now() }); setFlightMode('flight'); setTab('flight'); window.scrollTo(0, 0); }, lastTap, 'main.stage')}
            onGo={t => { setTab(t); if (t === 'flight') setFlightMode('flight'); window.scrollTo(0, 0); }}
            onAlerts={toggleAlerts} pushInfo={pushInfo} />
        </div>
        <div className="pane" hidden={tab !== 'map'}><PlacesTab settings={settings} active={tab === 'map'} onExplore={openExplore}
          savedTrips={savedTrips} onRemoveTrip={async id => {
            if (!await askConfirm('Delete this saved itinerary?', { ok: 'Delete', danger: true })) return;
            const city = (savedTrips.find(x => x.id === id) || {}).city || 'saved';
            const left = savedTrips.filter(x => x.id !== id);
            setSavedTrips(l => l.filter(x => x.id !== id));
            setToast({ text: `Deleted your ${city} itinerary.`, back: `Your ${city} itinerary is back.`, undo: () => setSavedTrips(l => putBack(l, savedTrips, left, x => x.id)) });
          }}
          onPlan={() => { setAssistOpen(true); }} /></div>
        <div className="pane" hidden={tab !== 'requests'}>
          <RequestsTab settings={settings} account={account} onRenamed={onRenamed} active={tab === 'requests'} onOpenTravelNet={openTravelNet} onAsk={askLoads}
            onToast={setToast} onPush={requestPush} refreshKey={requestsKey} prefill={requestPrefill} />
        </div>
        <div className="pane" hidden={tab !== 'settings'}>
          <div className="settings-bar">
            <button type="button" className="back-btn" onClick={() => { setTab(backTab.current || 'plan'); window.scrollTo(0, 0); }}>‹ Back</button>
          </div>
          <SettingsTab settings={settings} update={update} active={tab === 'settings'} onTestAlerts={testAlerts}
          account={account} admin={admin} onRenamed={onRenamed} onSignOut={onSignOut} onKeysChanged={onKeysChanged}
          beta={beta} onFeedback={() => setFeedbackOpen(true)} onSurvey={() => setSurveyOpen(true)}
          onHelp={openHelp} onGo={goUrl} supportFocus={supportFocus} /></div>
        <div className="pane" hidden={tab !== 'help'}>
          <HelpTab active={tab === 'help'} request={helpRequest} onGo={goUrl}
            onBack={() => { setTab(backTab.current || 'plan'); window.scrollTo(0, 0); }} /></div>
      </main>
      {sheet && (
        <TripSheet trip={sheet} settings={settings} marks={marks} setMark={setMark} plans={plans}
          onAddPlan={addToPlan} onOpenTravelNet={openTravelNet} onStaffTraveler={openStaffTraveler} onAskLoads={askLoads}
          onClose={() => setSheet(null)} />
      )}
      {flightSheet && (
        <FlightSheet seg={flightSheet} settings={settings} onClose={closeFlight}
          onOpenTravelNet={openTravelNet} onAskLoads={askLoads} onAddPlan={addToPlan} inPlan={inPlan} />
      )}
      </MarksContext.Provider>
      {seenFor && <SeenSheet key={seatKey(seenFor)} seg={seenFor} onClose={() => setSeenFor(null)} toast={setToast} />}
      <Toast toast={toast} onDone={setToast} />
      <HomeScreenGuide open={a2hs} onClose={closeA2hs} />
      </LoadsCtx.Provider>
      <Dock tabs={TABS.filter(t => !t.hidden)} tab={tab} onTab={setTab} plans={plans} status={homeStatus} marks={marks}
        badge={notes.items.filter(n => !n.read && /tab=requests/.test(n.url || '')).length}
        onOpenNext={seg => transition(() => { setFlightRequest({ flight: seg.flight, date: seg.date, n: Date.now() }); setFlightMode('flight'); setTab('flight'); window.scrollTo(0, 0); }, lastTap, 'main.stage')} />
    </div>
  );
}

// Signed in on an older account that still uses a work email: switch to a personal email before going on.
function PersonalEmailGate({ account, onDone, onSignOut }) {
  const [email, setEmail] = useState('');
  const [code, setCode] = useState('');
  const [sent, setSent] = useState(false);
  const [msg, setMsg] = useState('');
  const [busy, setBusy] = useState(false);
  useEffect(() => { window.hideSplash?.(); }, []);
  const go = fn => async e => { e.preventDefault(); setBusy(true); setMsg(''); try { await fn(); } catch (err) { setMsg(err.message); } setBusy(false); };
  const send = go(async () => { await postJSON('/api/auth/email/start', { email }); setSent(true); setCode(''); });
  const check = go(async () => {
    const d = await postJSON('/api/auth/email/verify', { code });
    try { localStorage.setItem('waypoint.email', d.user.email); } catch {}
    onDone();
  });
  return (
    <div className="auth">
      <div className="auth-hero">
        <span className="auth-mark"><WaypointMark size={52} /></span>
        <h1 className="auth-word">WAYPOINT</h1>
      </div>
      <div className="auth-sheet">
        <h2>Switch to your personal email</h2>
        <p className="auth-sub">Hi {account.name}. Waypoint accounts now use a personal email (like Gmail or iCloud), so you keep yours if you change jobs. Your work email ({account.email}) stays on file as confirmed. Everything else stays the same.</p>
        {!sent ? (
          <form onSubmit={send}>
            <input className="auth-input" type="email" required autoComplete="email" autoCapitalize="off" autoCorrect="off" spellCheck="false"
              value={email} onChange={e => setEmail(e.target.value)} placeholder="you@gmail.com" aria-label="Personal email" />
            <button type="submit" className="auth-btn" disabled={busy || !email.trim()}>{busy ? 'Sending…' : 'Send code'}</button>
          </form>
        ) : (
          <form onSubmit={check}>
            <p className="auth-sub">We sent a code to <b>{email}</b>. Check junk if you don't see it.</p>
            <input className="auth-input auth-code" type="text" inputMode="numeric" autoComplete="one-time-code" required maxLength={6}
              value={code} onChange={e => setCode(e.target.value.replace(/\D/g, ''))} placeholder="••••••" aria-label="6-digit code" autoFocus />
            <button type="submit" className="auth-btn" disabled={busy || code.length !== 6}>{busy ? 'Checking…' : 'Finish'}</button>
            <button type="button" className="auth-link" onClick={() => { setSent(false); setMsg(''); }}>Use a different email</button>
          </form>
        )}
        {msg && <p className="auth-error" role="alert">{msg}</p>}
        <button type="button" className="auth-link" onClick={onSignOut}>Sign out</button>
      </div>
    </div>
  );
}

// After signing in (or any switch between sign-in and the app) start at the very top: the iPhone
// keyboard on the sign-in screen leaves the page scrolled, which hid the header under the status bar.
function scrollTopNow() {
  const top = () => { window.scrollTo(0, 0); document.documentElement.scrollTop = 0; document.body.scrollTop = 0; };
  top(); requestAnimationFrame(top); setTimeout(top, 300);
}

/* ---------- landing page (before sign-in) ---------- */
// What people see before signing in: a looping animated "film" of a standby day in a phone frame, then what
// Waypoint does. Everything is drawn in code (no video file, no images), so it's sharp at any size and loads
// at once. Only things Waypoint really does are shown. Layout: phone → tablet → desktop → ultra-wide (styles.css
// "landing"). Reduce Motion shows it still.
const LAND_STEPS = [
  { pill: ['Standby', 'amber'], line: 'Leaves in 2h 10m · Plan A of 3', note: ['Plan ready', 'DL2235 first, two backups behind it'], cap: 'Plan your first choice and your backups' },
  { pill: ['Good chance', 'green'], line: 'Main: 14 open · 6 on the list', note: ['Maya shared loads', 'DL2235: 14 open seats, 6 standby'], cap: 'Colleagues share what they see' },
  { pill: ['On time', 'green'], line: 'Leaves in 42m · gate B12', note: ['Gate changed', 'DL2235 now leaves from B12'], cap: 'Your phone hears about changes first' },
  { pill: ['In the air', 'blue'], line: 'Lands 10:02 AM · 10 min early', note: ['Wheels up', 'On the way to Los Angeles'], cap: 'Follow it live, gate to gate' },
  { pill: ['Landed', 'green'], line: 'Landed · bags at belt 7', note: ['Landed in Los Angeles', 'Bags at belt 7'], cap: 'Landed. On to the next one' },
];
function useReveal() {
  // Sections fade up as they scroll into view.
  useEffect(() => {
    const els = [...document.querySelectorAll('.landing .rv')];
    if (!('IntersectionObserver' in window)) { els.forEach(e => e.classList.add('in')); return undefined; }
    const io = new IntersectionObserver(list => list.forEach(x => { if (x.isIntersecting) { x.target.classList.add('in'); io.unobserve(x.target); } }), { threshold: 0.18 });
    els.forEach(e => io.observe(e));
    return () => io.disconnect();
  }, []);
}
function LandingPhone() {
  const still = typeof matchMedia !== 'undefined' && matchMedia('(prefers-reduced-motion: reduce)').matches;
  const [i, setI] = useState(still ? 3 : 0);
  useEffect(() => {
    if (still) return undefined;
    const id = setInterval(() => { if (document.visibilityState === 'visible') setI(n => (n + 1) % LAND_STEPS.length); }, 3200);
    return () => clearInterval(id);
  }, []);
  const st = LAND_STEPS[i];
  // The plane rides the arc only while the flight is in the air: its place and heading are worked out here
  // along the curve (kept clear of the two end dots) and set straight on the SVG, which every browser draws
  // the same way. Before take-off and after landing there's no plane on the arc.
  const planeRef = React.useRef(null);
  useEffect(() => {
    const g = planeRef.current;
    if (!g) return undefined;
    const put = t => {
      const u = 1 - t;
      const x = u * u * 8 + 2 * u * t * 60 + t * t * 112, y = u * u * 36 + 2 * u * t * -8 + t * t * 36;
      const dx = 2 * u * 52 + 2 * t * 52, dy = 2 * u * -44 + 2 * t * 44;
      g.setAttribute('transform', `translate(${x.toFixed(2)} ${y.toFixed(2)}) rotate(${(Math.atan2(dy, dx) * 180 / Math.PI + 90).toFixed(1)}) scale(.62)`);
    };
    if (i !== 3) { g.style.opacity = 0; return undefined; }
    g.style.opacity = 1;
    if (still) { put(0.5); return undefined; }
    let raf, t0;
    const step = now => {
      t0 = t0 || now;
      const k = Math.min(1, (now - t0) / 3000);
      put(0.16 + 0.68 * (k * k * (3 - 2 * k))); // ease in and out, from just past ATL to just short of LAX
      if (k < 1) raf = requestAnimationFrame(step);
    };
    raf = requestAnimationFrame(step);
    return () => cancelAnimationFrame(raf);
  }, [i]);
  return (
    <div className="lp-wrap" aria-hidden="true">
      <div className="lp-phone">
        <div className="lp-island" />
        <div className="lp-screen">
          <div key={`n${i}`} className="lp-note"><AppIcon size={30} /><span><b>{st.note[0]}</b>{st.note[1]}</span></div>
          <div className="lp-hello">Good morning, Sam</div>
          <div key={`r${i}`} className="lp-route">ATL <span>✈︎</span> LAX</div>
          <div className="lp-card">
            <div className="lp-card-top"><span className="lp-badge">DL</span><b>DL2235</b><span key={`p${i}`} className={`lp-pill ${st.pill[1]}`}>{st.pill[0]}</span></div>
            <div key={`l${i}`} className="lp-line">{st.line}</div>
            <div className="lp-ends">
              <div><b>ATL</b><span>8:05 AM</span></div>
              <svg viewBox="0 0 120 44" className="lp-arc">
                <path d="M8 36 Q60 -8 112 36" fill="none" stroke="currentColor" strokeWidth="2.4" strokeLinecap="round" />
                <circle cx="8" cy="36" r="4" /><circle cx="112" cy="36" r="4" />
                <g ref={planeRef} className="lp-plane" style={{ opacity: 0 }}>
                  <path d="M0-9c1.2 0 2 1 2 2.2v5l9 5.2v2.6L2 3.4v5.2l3 2.1v2.1L0 11.6l-5 1.2v-2.1l3-2.1V3.4L-11 6v-2.6l9-5.2v-5C-2-8-1.2-9 0-9Z" />
                </g>
              </svg>
              <div className="r"><b>LAX</b><span>10:12 AM</span></div>
            </div>
          </div>
          <div className="lp-backups">
            <div><i>B</i> DL1500 + DL1900 <em>Light</em></div>
            <div><i>C</i> DL2301 <em className="mod">Moderate</em></div>
          </div>
        </div>
      </div>
      <div className="lp-cap"><span key={`c${i}`}>{st.cap}</span>
        <div className="lp-dots">{LAND_STEPS.map((_, k) => <i key={k} className={k === i ? 'on' : ''} />)}</div>
      </div>
    </div>
  );
}
function LandingSky() {
  // Slow route arcs with planes crossing: the moving backdrop behind the hero.
  const arcs = ['M-40 420 Q420 60 1040 300', 'M120 560 Q620 180 1260 420', 'M-80 240 Q520 -40 1180 160', 'M300 620 Q760 320 1300 560'];
  return (
    <svg className="land-sky" viewBox="0 0 1200 640" preserveAspectRatio="xMidYMid slice" aria-hidden="true">
      {Array.from({ length: 46 }, (_, k) => <circle key={k} className="land-star" cx={(k * 211) % 1200} cy={(k * 97) % 640} r={k % 5 === 0 ? 1.6 : 1} style={{ animationDelay: `${(k % 7) * 0.6}s` }} />)}
      {arcs.map((d, k) => (
        <g key={k}>
          <path id={`land-arc-${k}`} d={d} className="land-arc" style={{ animationDelay: `${k * 0.5}s` }} />
          <circle r="3.2" className="land-dot">
            <animateMotion dur={`${14 + k * 4}s`} begin={`${k * 2.5}s`} repeatCount="indefinite"><mpath href={`#land-arc-${k}`} /></animateMotion>
          </circle>
        </g>
      ))}
    </svg>
  );
}
// The landing page's look: Auto (follow the phone or computer), Light or Dark. It's the same Appearance setting
// the app uses (settings.theme), so the choice carries on after signing in.
function useLandingTheme() {
  const read = () => { try { return JSON.parse(localStorage.getItem(STORE_KEY) || '{}').theme || 'system'; } catch { return 'system'; } };
  const [theme, setTheme] = useState(read);
  const [sysDark, setSysDark] = useState(() => typeof matchMedia !== 'undefined' && matchMedia('(prefers-color-scheme: dark)').matches);
  useEffect(() => {
    const mq = matchMedia('(prefers-color-scheme: dark)');
    const on = e => setSysDark(e.matches);
    mq.addEventListener ? mq.addEventListener('change', on) : mq.addListener(on);
    return () => (mq.removeEventListener ? mq.removeEventListener('change', on) : mq.removeListener(on));
  }, []);
  const pick = t => {
    setTheme(t);
    try { localStorage.setItem(STORE_KEY, JSON.stringify({ ...JSON.parse(localStorage.getItem(STORE_KEY) || '{}'), theme: t })); } catch {}
    window.applyTheme?.(t);
  };
  return { theme, pick, dark: theme === 'dark' || (theme !== 'light' && sysDark) };
}
const LAND_THEMES = [
  ['system', 'Match this device', <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round"><rect x="3.5" y="4.5" width="17" height="11.5" rx="2" /><path d="M9 20h6M12 16v4" /></svg>],
  ['light', 'Light', <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round"><circle cx="12" cy="12" r="4" /><path d="M12 2.5v2.2M12 19.3v2.2M2.5 12h2.2M19.3 12h2.2M5.3 5.3l1.6 1.6M17.1 17.1l1.6 1.6M5.3 18.7l1.6-1.6M17.1 6.9l1.6-1.6" /></svg>],
  ['dark', 'Dark', <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round"><path d="M20 14.2A8 8 0 0 1 9.8 4a8 8 0 1 0 10.2 10.2Z" /></svg>],
];
// The sign-in screen's help when there's no landing page to go to (opened from the Home Screen).
function SignInHelp() {
  const [open, setOpen] = useState(false);
  return (
    <>
      <p className="auth-foot"><button type="button" className="link" aria-expanded={open} onClick={() => setOpen(v => !v)}>{open ? 'Hide help' : 'Need help signing in?'}</button></p>
      {open && <div className="auth-help"><PublicHelp heading={false} /></div>}
    </>
  );
}

// Help for people who aren't signed in (the landing page, and the sign-in screen when Waypoint runs from the Home
// Screen): the common questions, and a message to support with an email address for the answer.
function PublicHelp({ heading = true }) {
  const help = useHelp(true);
  const [open, setOpen] = useState(null);
  const blank = { name: '', email: '', text: '', website: '' };
  const [f, setF] = useState(blank);
  const [st, setSt] = useState({ status: 'idle' });
  const set = patch => setF(x => ({ ...x, ...patch }));
  const send = async e => {
    e.preventDefault();
    setSt({ status: 'sending' });
    try {
      await postJSON('/api/support/public', { ...f, src: 'landing' });
      setSt({ status: 'sent', to: f.email });
      setF(blank);
    } catch (err) { setSt({ status: 'error', error: err.message }); }
  };
  return (
    <div className="ph">
      <div className="ph-faq">
        {heading && <><p className="ph-eyebrow">Help</p><h2>Questions?</h2></>}
        {!help ? <p className="ph-fine">Loading…</p> : help.articles.map(a => (
          <div className={`ph-q${open === a.id ? ' open' : ''}`} key={a.id}>
            <button type="button" aria-expanded={open === a.id} onClick={() => setOpen(open === a.id ? null : a.id)}>
              <span>{a.title}</span><i aria-hidden="true">+</i>
            </button>
            {open === a.id && <div className="ph-a"><HelpText text={a.body} /></div>}
          </div>
        ))}
      </div>
      <form className="ph-contact" onSubmit={send} id="contact">
        <h3>Contact us</h3>
        {st.status === 'sent' ? (
          <div className="ph-sent" role="status">
            <b>Thanks, your message is in.</b>
            <p>We'll answer by email at {st.to}. Check your spam folder if you don't see it.</p>
            <button type="button" className="ph-link" onClick={() => setSt({ status: 'idle' })}>Send another message</button>
          </div>
        ) : (
          <>
            <p>Can't find the answer? Write to us and we'll reply by email.</p>
            <input type="text" value={f.name} onChange={e => set({ name: e.target.value })} placeholder="Your name" aria-label="Your name" maxLength={60} autoComplete="name" />
            <input type="email" value={f.email} onChange={e => set({ email: e.target.value })} placeholder="Your email" aria-label="Your email" maxLength={120}
              autoComplete="email" autoCapitalize="off" autoCorrect="off" spellCheck="false" required />
            <textarea rows={4} value={f.text} onChange={e => set({ text: e.target.value })} placeholder="How can we help?" aria-label="Your message" maxLength={2000} required />
            {/* Left empty by people; simple bots fill it in. */}
            <input className="ph-hp" type="text" name="website" tabIndex={-1} autoComplete="off" aria-hidden="true" value={f.website} onChange={e => set({ website: e.target.value })} />
            {st.status === 'error' && <p className="ph-error" role="alert">{st.error}</p>}
            <button type="submit" className="ph-send" disabled={st.status === 'sending' || f.text.trim().length < 3 || !f.email.trim()}>
              {st.status === 'sending' ? 'Sending…' : 'Send message'}</button>
            <p className="ph-fine">Your email is only used to answer you.</p>
          </>
        )}
      </form>
    </div>
  );
}
const scrollToHelp = () => setTimeout(() => document.getElementById('help')?.scrollIntoView({ behavior: 'smooth', block: 'start' }), 60);

function Landing({ onSignIn }) {
  const look = useLandingTheme();
  useEffect(() => { window.hideSplash?.(); }, []);
  useReveal();
  const words = ['finds your backups', 'watches your flight', 'shares the loads', 'keeps family posted'];
  // In light mode the top bar is dark while it sits over the dark hero (a white bar there read as a grey band) and
  // turns light once the hero has scrolled away. One observer on the hero; no scroll listener.
  const [overHero, setOverHero] = useState(true);
  useEffect(() => {
    const hero = document.getElementById('top');
    if (!hero || typeof IntersectionObserver === 'undefined') return;
    const io = new IntersectionObserver(([e]) => setOverHero(e.isIntersecting), { rootMargin: '-64px 0px 0px 0px' });
    io.observe(hero);
    return () => io.disconnect();
  }, []);
  return (
    <div className={`landing${look.dark ? '' : ' light'}`}>
      <header className={overHero ? 'land-nav over-hero' : 'land-nav'}>
        <a className="land-brand" href="#top" aria-label="Waypoint"><AppIcon size={34} /><span>WAYPOINT</span></a>
        <div className="land-nav-r">
          <button type="button" className="land-help-link" onClick={scrollToHelp} aria-label="Help" title="Help">
            <svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="12" r="9" fill="none" stroke="currentColor" strokeWidth="1.9" /><path d="M9.6 9.4a2.5 2.5 0 0 1 4.8.9c0 1.7-2.4 2.1-2.4 3.6" fill="none" stroke="currentColor" strokeWidth="1.9" strokeLinecap="round" /><circle cx="12" cy="17" r="1.15" fill="currentColor" /></svg>
          </button>
          <div className="land-theme" role="group" aria-label="Appearance">
            {LAND_THEMES.map(([id, label, icon]) => (
              <button type="button" key={id} aria-pressed={look.theme === id} aria-label={label} title={label} onClick={() => look.pick(id)}>{icon}</button>
            ))}
          </div>
          <button type="button" className="land-btn small" onClick={onSignIn}>Sign in</button>
        </div>
      </header>

      <section className="land-hero" id="top">
        <LandingSky />
        <div className="land-hero-in">
          <div className="land-copy">
            <p className="land-eyebrow">For airline employees · Invitation only</p>
            <h1>Your seat is out there</h1>
            <p className="land-lead">Waypoint plans your standby day: the flight you want, the backups behind it, and live updates from the gate to the belt.</p>
            <div className="land-cta">
              <button type="button" className="land-btn" onClick={onSignIn}>Sign in</button>
              <button type="button" className="land-btn ghost" onClick={onSignIn}>I have an invite code</button>
            </div>
            <p className="land-fine">No passwords. Sign in with a code sent to your email, or Face ID.</p>
          </div>
          <LandingPhone />
        </div>
      </section>

      <section className="land-ticker rv">
        <h2>The standby planner that <span className="land-words"><span>{[...words, words[0]].map((w, k) => <b key={k}>{w}</b>)}</span></span></h2>
      </section>

      <section className="land-feature rv">
        <div className="land-text">
          <p className="land-eyebrow">Plan A, B and C</p>
          <h2>Never stand at the gate without a next move.</h2>
          <p>Search any route, nonstop or with connections, and line up backups for the same day. Each flight gets a standby estimate from the day, the season, the time and the size of the plane.</p>
          <p className="land-fine">Estimates are a guide, not seat counts. Real loads stay on your airline's employee travel site, one tap away.</p>
        </div>
        <div className="land-art">
          <div className="la-card la-plan">
            {[['A', 'DL2235', 'ATL → LAX · nonstop', '8:05 AM', 'Moderate', 'mod'], ['B', 'DL1500 + DL1900', 'via MSP · 50m connection', '7:00 AM', 'Light', ''], ['C', 'DL2301', 'ATL → LAX · nonstop', '11:40 AM', 'Light', '']].map(([l, f, sub, t, o, c], k) => (
              <div className="la-row" key={l} style={{ transitionDelay: `${k * 0.12}s` }}>
                <i>{l}</i><div><b>{f}</b><span>{sub}</span></div><div className="r"><b>{t}</b><em className={c}>{o}</em></div>
              </div>
            ))}
          </div>
        </div>
      </section>

      <section className="land-feature flip rv">
        <div className="land-text">
          <p className="land-eyebrow">Live, gate to gate</p>
          <h2>Know before the gate agent says it.</h2>
          <p>Delays, gate changes, the plane coming in to fly your flight, wheels up, the real landing time and which belt your bag is on. Flights on your Home screen update by themselves and your phone gets an alert when something changes.</p>
        </div>
        <div className="land-art">
          <div className="la-stack">
            {[['Gate changed', 'DL2235 now leaves from B12', 'now'], ['Running late', 'DL1900 leaves 25 min behind schedule', '12m'], ['Tight connection', '35 minutes in MSP: here are your backups', '31m']].map(([t, b, w], k) => (
              <div className="la-alert" key={t} style={{ transitionDelay: `${k * 0.14}s` }}>
                <AppIcon size={30} /><div><b>{t}</b><span>{b}</span></div><small>{w}</small>
              </div>
            ))}
          </div>
        </div>
      </section>

      <section className="land-feature rv">
        <div className="land-text">
          <p className="land-eyebrow">Shared loads</p>
          <h2>Ask the people who can see it.</h2>
          <p>Can't check a flight yourself? Ask. Another member looks it up on their own travel site and shares the open seats and the standby list. Requests and answers are deleted the day after the flight.</p>
        </div>
        <div className="land-art">
          <div className="la-card la-chat">
            <div className="la-q"><b>DL88 · HKG → LAX · tomorrow</b><span>Anyone able to check loads?</span></div>
            <div className="la-a"><span>Delta One <b>3</b></span><span>Premium <b>8</b></span><span>Main <b>41</b></span><span>Standby <b>12</b></span><em>Good chance</em></div>
            <div className="la-by">Shared by a member · 4 min ago</div>
          </div>
        </div>
      </section>

      <section className="land-points rv">
        <div><h3>Invitation only</h3><p>A small group of airline employees. New accounts need an invite code.</p></div>
        <div><h3>No passwords</h3><p>A 6-digit code to your personal email, or Face ID once you're set up.</p></div>
        <div><h3>Hands off your airline's site</h3><p>Waypoint never logs in to your employee travel site. It only links to it.</p></div>
      </section>

      <section className="land-grid rv">
        <h2>And the rest of the trip</h2>
        <div className="land-tiles">
          {[['Family link', 'One link shows your flights and live times. No sign-in needed for them.'],
            ['Hotel and car', 'Search with your dates filled in, then keep the options and what you booked on the trip.'],
            ['Trip PDF', 'A clean printout of every plan, hotel and booking reference.'],
            ['Where can I go?', 'Every nonstop from your airport today, best standby chances first.'],
            ['Non-rev cost estimates', 'Taxes and fees on your own airline, ZED fares on others.'],
            ['My flights', 'A logbook of where you have been: miles, aircraft and a map.'],
            ['Flight time', 'Wheels up to wheels down, compared with what was planned.'],
            ['Works offline', 'Your trips and gates stay on your phone with no signal.']].map(([t, b], k) => (
            <div className="land-tile" key={t} style={{ transitionDelay: `${(k % 4) * 0.07}s` }}><h3>{t}</h3><p>{b}</p></div>
          ))}
        </div>
      </section>

      <section className="land-end rv">
        <LandingSky />
        <div>
          <h2>Got an invite?</h2>
          <p>Sign in with your personal email and enter your code once.</p>
          <button type="button" className="land-btn" onClick={onSignIn}>Sign in to Waypoint</button>
        </div>
      </section>

      <section className="land-help rv" id="help">
        <PublicHelp />
      </section>

      <footer className="land-foot">
        <span><AppIcon size={22} /> Waypoint</span>
        <p>Standby estimates are estimates, not load data. Waypoint is an independent tool and isn't affiliated with any airline.</p>
        <p><button type="button" className="land-help-link" onClick={scrollToHelp}>Help and contact</button></p>
      </footer>
    </div>
  );
}

function Root() {
  const [me, setMe] = useState({ status: 'loading' });
  // The landing page comes first for someone who isn't signed in, except inside the iPhone app, when Waypoint
  // runs from the Home Screen, or on an invite link (those go straight to sign-in).
  const landingOk = !IN_APP && !(typeof matchMedia !== 'undefined' && matchMedia('(display-mode: standalone)').matches) && !navigator.standalone;
  const [entered, setEntered] = useState(() => {
    try { return Boolean(sessionStorage.getItem('wp.entered')) || new URLSearchParams(location.search).has('invite'); } catch { return false; }
  });
  const showLanding = landingOk && !entered;
  const screen = me.user ? (me.user.usesWorkEmail && !me.admin ? 'gate' : 'app') : 'signin';
  useEffect(() => { if (me.status === 'done') scrollTopNow(); }, [screen, me.status]);
  // Offline: open with the last signed-in account this phone saw (saved trips are on the phone).
  // A server that can't tell right now (an error answer) isn't "signed out": the saved account opens, as with no signal.
  const check = () => fetch('/api/auth/me').then(r => { if (!r.ok) throw new Error('unavailable'); return r.json(); })
    .then(d => {
      try { if (d.user) localStorage.setItem('wp.me', JSON.stringify(d)); else localStorage.removeItem('wp.me'); } catch {}
      setMe({ status: 'done', ...d });
    }).catch(() => {
      let saved = null;
      try { saved = JSON.parse(localStorage.getItem('wp.me') || 'null'); } catch {}
      setMe(saved?.user ? { status: 'done', ...saved, offline: true } : { status: 'offline' });
    });
  useEffect(() => {
    check();
    const out = () => { clearAppBadge(); setMe(m => (m.user ? { ...m, user: null, admin: false } : m)); };
    window.addEventListener('wp-signed-out', out);
    return () => window.removeEventListener('wp-signed-out', out);
  }, []);
  const signOut = async () => {
    await forgetThisBrowser();
    await fetch('/api/auth/signout', { method: 'POST' }).catch(() => {});
    try { localStorage.removeItem('wp.me'); } catch {}
    forgetGates();
    forgetSeen();
    resetRouteSearch();
    clearAppBadge();
    setMe(m => ({ ...m, user: null, admin: false }));
  };
  useEffect(() => { if (me.status !== 'loading') window.hideSplash?.(); }, [me.status]);
  if (me.status === 'loading') return null;
  if (me.status === 'offline') {
    return <div className="app"><main><div className="empty">Can't reach Waypoint. Check your connection. <button className="link" onClick={check}>Try again</button></div></main></div>;
  }
  if (!me.user && showLanding) return <Landing onSignIn={() => { try { sessionStorage.setItem('wp.entered', '1'); } catch {} setEntered(true); scrollTopNow(); }} />;
  if (!me.user) return <SignIn setup={me.setup} onAbout={landingOk ? () => { try { sessionStorage.removeItem('wp.entered'); } catch {} setEntered(false); scrollTopNow(); } : null}
    onHelp={landingOk ? () => { try { sessionStorage.removeItem('wp.entered'); } catch {} setEntered(false); setTimeout(scrollToHelp, 250); } : null}
    onSignedIn={() => { document.activeElement?.blur?.(); resetRouteSearch(); check(); }} />;
  if (me.user.usesWorkEmail && !me.admin) return <PersonalEmailGate account={me.user} onDone={check} onSignOut={signOut} />;
  return <App key={me.user.id} account={me.user} admin={me.admin} keys={me.keys} onSignOut={signOut} />;
}

const shareId = new URLSearchParams(location.search).get('share');
// The last safety net: a slip while drawing a screen shows a way back instead of a blank page.
class Oops extends React.Component {
  constructor(props) { super(props); this.state = { failed: false }; }
  static getDerivedStateFromError() { return { failed: true }; }
  componentDidCatch(err) { console.error(err); window.hideSplash?.(); }
  render() {
    if (!this.state.failed) return this.props.children;
    return (
      <div className="app">
        <main className="stage">
          <section className="panel" role="alert">
            <h2>Something went wrong on this page</h2>
            <p className="meta-line">{this.props.shared ? 'Reload to try again.' : 'Your trips are still saved. Reload to try again.'}</p>
            <div className="actions"><button type="button" className="primary" onClick={() => window.location.reload()}>Reload</button></div>
          </section>
        </main>
      </div>
    );
  }
}

ReactDOM.createRoot(document.getElementById('root')).render(<><Oops shared={Boolean(shareId)}>{shareId ? <SharedView id={shareId} /> : <Root />}</Oops><ConfirmHost /><ActionsHost /></>);
