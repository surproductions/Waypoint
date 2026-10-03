'use strict';
const express = require('express');
const path = require('path');
const { findItineraries, departuresForDay, localParts } = require('./lib/engine');

const app = express();
const PORT = Number(process.env.PORT) || 3000;
const BASE = 'https://airlabs.co/api/v9';
const ROUTES_TTL_MS = 12 * 60 * 60 * 1000; // route patterns barely change
const LIVE_TTL_MS = 2 * 60 * 1000;
const MAX_PAGES = Number(process.env.MAX_PAGES) || 25;
let pageLimit = Number(process.env.ROUTES_PAGE_LIMIT) || 500;

const cache = new Map();
const inflight = new Map();

app.use(express.static(path.join(__dirname, 'public')));

class HttpError extends Error {
  constructor(message, status = 400) {
    super(message);
    this.status = status;
  }
}

const wrap = fn => (req, res) =>
  fn(req, res).catch(err => {
    const status = err.status || 500;
    if (status >= 500) console.error(err);
    res.status(status).json({ error: err.message || 'The server hit an unexpected error.' });
  });

function apiKeyFrom(req) {
  const key = (req.get('x-airlabs-key') || process.env.AIRLABS_API_KEY || '').trim();
  if (!key) throw new HttpError('Add your AirLabs API key in Settings first.', 401);
  return key;
}

async function airlabs(endpoint, params, apiKey, stats) {
  const qs = new URLSearchParams({ ...params, api_key: apiKey });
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
    throw new HttpError(`AirLabs: ${msg}`, /key|auth|token/i.test(msg) ? 401 : 502);
  }
  if (!res.ok) throw new HttpError(`AirLabs returned HTTP ${res.status}.`, 502);
  return Array.isArray(data.response) ? data.response : [];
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
  const p = loader()
    .then(v => {
      cache.set(key, { t: Date.now(), v });
      return v;
    })
    .finally(() => inflight.delete(key));
  inflight.set(key, p);
  return p;
}

async function routesPage(params, offset, apiKey, stats) {
  const q = pageLimit ? { ...params, limit: pageLimit, offset } : { ...params, offset };
  try {
    return await airlabs('routes', q, apiKey, stats);
  } catch (e) {
    // Some plans reject large page sizes; fall back to the plan default.
    if (pageLimit && /limit/i.test(e.message)) {
      pageLimit = 0;
      return airlabs('routes', { ...params, offset }, apiKey, stats);
    }
    throw e;
  }
}

function getRoutes(params, apiKey, stats) {
  const clean = Object.fromEntries(Object.entries(params).filter(([, v]) => v));
  const key = 'routes:' + JSON.stringify(clean, Object.keys(clean).sort());
  return cached(key, ROUTES_TTL_MS, stats, async () => {
    const all = [];
    let pageSize = null;
    let offset = 0;
    let complete = false;
    for (let page = 0; page < MAX_PAGES; page++) {
      const rows = await routesPage(clean, offset, apiKey, stats);
      all.push(...rows);
      if (pageSize === null) pageSize = rows.length;
      if (rows.length === 0 || rows.length < pageSize || pageSize < 50) {
        complete = true;
        break;
      }
      offset += rows.length;
    }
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
function isoDate(v) {
  const s = String(v || '');
  if (!/^\d{4}-\d{2}-\d{2}$/.test(s) || Number.isNaN(Date.parse(s))) throw new HttpError('Pick a valid date.');
  return s;
}
function num(v, def, min, max) {
  const n = Number(v);
  return Number.isFinite(n) && v !== '' ? Math.min(max, Math.max(min, Math.round(n))) : def;
}

app.get('/api/search', wrap(async (req, res) => {
  const apiKey = apiKeyFrom(req);
  const stats = { calls: 0, cached: 0, truncated: false };
  const from = airportCode(req.query.from, 'From');
  const to = airportCode(req.query.to, 'To');
  if (from === to) throw new HttpError('From and To need to be different airports.');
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
  };
  const started = Date.now();
  const result = await findItineraries(opts, p => getRoutes(p, apiKey, stats));
  res.json({
    ...result,
    truncated: result.truncated || stats.truncated,
    stats: { calls: stats.calls, cached: stats.cached, ms: Date.now() - started },
  });
}));

app.get('/api/departures', wrap(async (req, res) => {
  const apiKey = apiKeyFrom(req);
  const stats = { calls: 0, cached: 0, truncated: false };
  const airport = airportCode(req.query.airport, 'Airport');
  const airline = airlineCode(req.query.airline);
  const date = isoDate(req.query.date);

  const { rows, complete } = await getRoutes({ dep_iata: airport, airline_iata: airline }, apiKey, stats);
  if (!complete) stats.truncated = true;
  const flights = departuresForDay(rows, airport, date);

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
        if (!s) continue;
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
  res.json({ flights, live, truncated: stats.truncated, stats: { calls: stats.calls, cached: stats.cached } });
}));

app.get('/api/check-key', wrap(async (req, res) => {
  const apiKey = apiKeyFrom(req);
  const rows = await airlabs('airlines', { iata_code: 'DL' }, apiKey, { calls: 0 });
  res.json({ ok: true, sample: rows[0]?.name || null });
}));

app.delete('/api/cache', (req, res) => {
  const n = cache.size;
  cache.clear();
  res.json({ cleared: n });
});

app.listen(PORT, '0.0.0.0', () => {
  console.log(`Waypoint is running on http://localhost:${PORT}`);
});
