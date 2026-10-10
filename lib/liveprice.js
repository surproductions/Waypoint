'use strict';
/*
 * Live prices: what Google Flights shows right now, via SerpApi (engine=google_flights).
 * Only fetched when someone taps "Check live price"; one search covers every flight on that
 * route and day, saved 45 minutes for everyone (memory, then Upstash). Counted against the
 * 'serpapi' monthly limit in lib/quota.js (free plan: 250 searches a month).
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
    .filter(o => Number.isFinite(o.price))
    .map(o => ({ nums: (o.flights || []).map(f => norm(f.flight_number)), price: o.price, stops: Math.max(0, (o.flights || []).length - 1) }));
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
  const r = await cached(`live:${dep}:${arr}:${date}`, TTL_MS, { calls: 0, cached: 0 }, () => search(dep, arr, date, apiKey));
  const want = flights.map(norm).join('>');
  const exact = want ? r.options.find(o => o.nums.join('>') === want) : null;
  // Same flight sold under another number (codeshare) shows up as one of the legs' numbers.
  const near = exact ? null : r.options.find(o => o.nums.length === flights.length && flights.every(f => o.nums.includes(norm(f))));
  const min = list => (list.length ? Math.min(...list.map(o => o.price)) : null);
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

module.exports = { price };
