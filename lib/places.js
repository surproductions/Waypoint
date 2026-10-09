'use strict';
/* Airports with airline service (built from Travelpayouts' free data files). */
const raw = require('./airports.json');

const airports = new Map(Object.entries(raw.airports).map(([code, a]) => [code, {
  code, name: a[0], city: a[1], country: a[2], lat: a[3], lon: a[4], tz: a[5], routes: a[6],
}]));

function miles(a, b) {
  const R = 3958.8;
  const toRad = d => (d * Math.PI) / 180;
  const dLat = toRad(b.lat - a.lat);
  const dLon = toRad(b.lon - a.lon);
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(toRad(a.lat)) * Math.cos(toRad(b.lat)) * Math.sin(dLon / 2) ** 2;
  return 2 * R * Math.asin(Math.sqrt(h));
}

const info = code => airports.get(code) || null;

// Other airports with airline service within `radius` miles, closest first.
function nearby(code, radius = 150, limit = 4) {
  const me = airports.get(code);
  if (!me) return [];
  const out = [];
  for (const a of airports.values()) {
    if (a.code === code || a.country !== me.country || (a.routes || 0) < 4) continue;
    const d = miles(me, a);
    if (d <= radius) out.push({ ...a, miles: Math.round(d) });
  }
  return out.sort((x, y) => x.miles - y.miles).slice(0, limit);
}

// Every served airport, busiest first, for type-ahead and map labels: [code, city, name, country, routes, lat, lon].
let compact = null;
function list() {
  if (!compact) {
    compact = [...airports.values()]
      .sort((a, b) => (b.routes || 0) - (a.routes || 0))
      .map(a => [a.code, a.city || '', a.name || '', a.country || '', a.routes || 0,
        Math.round(a.lat * 100) / 100, Math.round(a.lon * 100) / 100]);
  }
  return compact;
}

module.exports = { info, nearby, list };
