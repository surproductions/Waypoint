'use strict';
/*
 * Starting prices from Travelpayouts (Aviasales Data API, free affiliate token).
 * These are prices other people found in recent searches, cached by
 * Aviasales, so treat them as a guide rather than a live quote.
 */
async function prices({ from, to, date, ret, token }) {
  const qs = new URLSearchParams({
    origin: from,
    destination: to,
    departure_at: date,
    sorting: 'price',
    direct: 'false',
    currency: 'usd',
    limit: '100',
    page: '1',
    one_way: ret ? 'false' : 'true',
  });
  if (ret) qs.set('return_at', ret);
  const res = await fetch(`https://api.travelpayouts.com/aviasales/v3/prices_for_dates?${qs}`, {
    headers: { 'X-Access-Token': token, 'Accept-Encoding': 'gzip, deflate' },
    signal: AbortSignal.timeout(15000),
  });
  let data = null;
  try { data = await res.json(); } catch {}
  if (!res.ok || !data || data.success === false) {
    const msg = data?.error || data?.message || `HTTP ${res.status}`;
    const err = new Error(`Travelpayouts: ${msg}`);
    err.status = res.status === 401 || res.status === 403 ? 401 : 502;
    throw err;
  }
  const list = (Array.isArray(data.data) ? data.data : []).map(t => ({
    price: Math.round(Number(t.price)),
    airline: t.airline || null,
    flight: t.airline && t.flight_number ? `${t.airline}${t.flight_number}` : null,
    departAt: t.departure_at || null,
    returnAt: t.return_at || null,
    stops: t.transfers ?? null,
    returnStops: t.return_transfers ?? null,
  })).filter(t => Number.isFinite(t.price) && t.price > 0);
  list.sort((a, b) => a.price - b.price);
  const byAirline = {};
  const byAirlineStops = {};
  for (const t of list) {
    if (!t.airline) continue;
    if (!(t.airline in byAirline)) byAirline[t.airline] = t.price;
    const k = `${t.airline}|${t.stops ?? ''}`;
    if (!(k in byAirlineStops)) byAirlineStops[k] = t.price;
  }
  // Exact fares by first flight number (cheapest per flight).
  const byFlight = {};
  for (const t of list) if (t.flight && !(t.flight in byFlight)) byFlight[t.flight] = { price: t.price, stops: t.stops };
  return {
    roundTrip: Boolean(ret),
    cheapest: list[0] || null,
    cheapestNonstop: list.find(t => t.stops === 0 && (!ret || t.returnStops === 0)) || null,
    byAirline,
    byAirlineStops,
    byFlight,
    list: list.slice(0, 15),
  };
}

module.exports = { prices };
