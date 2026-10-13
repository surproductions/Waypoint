'use strict';
/*
 * Live prices: what Google Flights shows right now, via SerpApi (engine=google_flights).
 * Only fetched when someone taps "Check live price"; one search covers every flight on that
 * route and day, saved 45 minutes for everyone (memory, then Upstash). Counted against the
 * 'serpapi' monthly limit in lib/quota.js (free plan: 250 searches a month).
 * The same search is the backup for route searches (routes()) when AirLabs' monthly limit is used up:
 * Google's flights for that date become Waypoint itineraries (real dated times, no gates or terminals).
 */
const quota = require('./quota');

const TTL_MS = 45 * 60e3;
const norm = s => String(s || '').replace(/\s+/g, '').toUpperCase();

// One SerpApi search for a route and day → a small list we can keep in the cache.
async function search(dep, arr, date, apiKey) {
  await quota.gate('serpapi', apiKey);
  const qs = new URLSearchParams({
    engine: 'google_flights', departure_id: dep, arrival_id: arr, outbound_date: date,
    type: '2', currency: 'USD', hl: 'en', gl: 'us', api_key: apiKey,
  });
  let res;
  try {
    res = await fetch(`https://serpapi.com/search.json?${qs}`, { signal: AbortSignal.timeout(25000) });
  } catch {
    throw Object.assign(new Error("Couldn't reach the live price service. Try again in a minute."), { status: 502 });
  }
  const d = await res.json().catch(() => ({}));
  if (d.error) {
    if (/run out|limit|searches|plan/i.test(d.error)) throw quota.providerFull('serpapi');
    if (/no results|hasn't returned/i.test(d.error)) return { options: [], insights: null, link: null };
    throw Object.assign(new Error(`Live prices: ${d.error}`), { status: /api key|invalid/i.test(d.error) ? 401 : 502 });
  }
  const options = [...(d.best_flights || []), ...(d.other_flights || [])]
    .filter(o => Array.isArray(o.flights) && o.flights.length)
    .map(o => ({
      nums: o.flights.map(f => norm(f.flight_number)),
      price: Number.isFinite(o.price) ? o.price : null,
      stops: Math.max(0, o.flights.length - 1),
      legs: o.flights.map(f => ({
        n: norm(f.flight_number), airline: f.airline || null, plane: f.airplane || null,
        dep: f.departure_airport?.id || null, arr: f.arrival_airport?.id || null,
        dt: f.departure_airport?.time || null, at: f.arrival_airport?.time || null, dur: Number(f.duration) || null,
        op: (f.extensions || []).find(x => /^Operated by/i.test(x)) || null,
      })),
    }));
  const pi = d.price_insights || null;
  return {
    options,
    insights: pi ? { lowest: pi.lowest_price ?? null, level: pi.price_level || null, typical: pi.typical_price_range || null } : null,
    link: d.search_metadata?.google_flights_url || null,
    at: Date.now(),
  };
}

// flights: ['DL30'] or ['DL1234', 'DL56'] for a connection.
async function price({ dep, arr, date, flights }, apiKey, cached) {
  const r = await cached(`live2:${dep}:${arr}:${date}`, TTL_MS, { calls: 0, cached: 0 }, () => search(dep, arr, date, apiKey));
  const want = flights.map(norm).join('>');
  const exact = want ? r.options.find(o => o.nums.join('>') === want) : null;
  // Same flight sold under another number (codeshare) shows up as one of the legs' numbers.
  const near = exact ? null : r.options.find(o => o.nums.length === flights.length && flights.every(f => o.nums.includes(norm(f))));
  const min = list => {
    const p = list.map(o => o.price).filter(Number.isFinite);
    return p.length ? Math.min(...p) : null;
  };
  return {
    price: exact?.price ?? near?.price ?? null,
    exact: Boolean(exact || near),
    cheapest: min(r.options),
    cheapestNonstop: min(r.options.filter(o => o.stops === 0)),
    insights: r.insights,
    link: r.link,
    count: r.options.length,
    at: r.at || Date.now(),
  };
}

// "2026-10-13 07:25" at an airport → epoch ms, using the airport's time zone.
function absTime(localText, tz) {
  const m = String(localText || '').match(/^(\d{4})-(\d{2})-(\d{2})[ T](\d{1,2}):(\d{2})/);
  if (!m) return null;
  const guess = Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5]);
  const offset = at => {
    try {
      const p = Object.fromEntries(new Intl.DateTimeFormat('en-CA', {
        timeZone: tz || 'UTC', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
      }).formatToParts(new Date(at)).map(x => [x.type, x.value]));
      return Date.UTC(+p.year, +p.month - 1, +p.day, +p.hour, +p.minute) - at;
    } catch { return 0; }
  };
  const first = guess - offset(guess);
  return guess - offset(first);
}
const pad = t => { const [h, mm] = String(t).split(':'); return `${h.padStart(2, '0')}:${mm}`; };

/**
 * Backup route search: Google's flights for a route and date as Waypoint itineraries (same shape as
 * lib/engine.js formatItinerary). tzOf(code) → IANA time zone. opts: maxStops, maxHours, airline, notBefore.
 */
async function routes({ from, to, date, maxStops = 1, maxHours = 48, airline = '', notBefore = 0 }, apiKey, cached, tzOf) {
  const r = await cached(`live2:${from}:${to}:${date}`, TTL_MS, { calls: 0, cached: 0 }, () => search(from, to, date, apiKey));
  const seen = new Set();
  const out = [];
  for (const o of r.options) {
    if (o.stops > maxStops || !o.legs?.length) continue;
    if (airline && !o.legs.every(l => l.n.startsWith(airline))) continue;
    const legs = o.legs.map(l => {
      const depAbs = absTime(l.dt, tzOf(l.dep));
      const arrAbs = absTime(l.at, tzOf(l.arr)) ?? (depAbs && l.dur ? depAbs + l.dur * 60e3 : null);
      return {
        flight: l.n, airline: l.n.slice(0, 2), dep: l.dep, arr: l.arr, depIcao: null, arrIcao: null,
        depDate: String(l.dt || '').slice(0, 10), depTime: pad(String(l.dt || '').slice(11, 16)),
        arrDate: String(l.at || '').slice(0, 10), arrTime: pad(String(l.at || '').slice(11, 16)), arrUtc: false,
        depAbs, arrAbs, duration: l.dur, aircraft: null, aircraftName: l.plane,
        depTerminal: null, arrTerminal: null, codeshareOf: null, operatedBy: l.op ? l.op.replace(/^Operated by\s*/i, '') : null,
        alsoSoldAs: [], updated: null,
      };
    });
    if (legs.some(l => !l.depAbs || !l.arrAbs || !l.dep || !l.arr)) continue;
    const first = legs[0], last = legs[legs.length - 1];
    const totalMin = Math.round((last.arrAbs - first.depAbs) / 60000);
    if (first.depDate !== date || first.depAbs < notBefore || totalMin > maxHours * 60) continue;
    const id = legs.map(l => `${l.flight}@${l.depAbs}`).join('-');
    if (seen.has(id)) continue;
    seen.add(id);
    out.push({
      id, stops: legs.length - 1, totalMin, depAbs: first.depAbs,
      airports: [first.dep, ...legs.map(l => l.arr)], legs,
      layovers: legs.slice(1).map((l, i) => ({ airport: l.dep, minutes: Math.round((l.depAbs - legs[i].arrAbs) / 60000) })),
      price: o.price, source: 'google',
    });
  }
  out.sort((a, b) => a.stops - b.stops || a.depAbs - b.depAbs);
  return { itineraries: out, link: r.link };
}

module.exports = { price, routes };
