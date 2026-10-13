'use strict';
/*
 * Where a plane is right now, from the OpenSky Network (free, no key, non-commercial use; anonymous users get
 * a few hundred requests a day). Only used when no other service gave a position: we guess where the flight
 * should be from its times, ask OpenSky for planes in a small box around that spot (the cheapest kind of
 * request) and pick ours by its radio callsign (e.g. DAL1234). No gates, schedules or delays here.
 */
const { ICAO } = require('./flightaware');

const rad = d => (d * Math.PI) / 180;
const deg = r => (r * 180) / Math.PI;

// The point a fraction f of the way along the great circle from a to b.
function along(a, b, f) {
  const [la1, lo1, la2, lo2] = [rad(a.lat), rad(a.lon), rad(b.lat), rad(b.lon)];
  const d = 2 * Math.asin(Math.sqrt(Math.sin((la2 - la1) / 2) ** 2 + Math.cos(la1) * Math.cos(la2) * Math.sin((lo2 - lo1) / 2) ** 2));
  if (!d) return { lat: a.lat, lon: a.lon };
  const A = Math.sin((1 - f) * d) / Math.sin(d), B = Math.sin(f * d) / Math.sin(d);
  const x = A * Math.cos(la1) * Math.cos(lo1) + B * Math.cos(la2) * Math.cos(lo2);
  const y = A * Math.cos(la1) * Math.sin(lo1) + B * Math.cos(la2) * Math.sin(lo2);
  const z = A * Math.sin(la1) + B * Math.sin(la2);
  return { lat: deg(Math.atan2(z, Math.sqrt(x * x + y * y))), lon: deg(Math.atan2(y, x)) };
}

function callsign(flight, icaoFlight) {
  if (icaoFlight) return icaoFlight.toUpperCase();
  const m = String(flight).match(/^([A-Z0-9]{2})(\d{1,4}[A-Z]?)$/);
  return m && ICAO[m[1]] ? ICAO[m[1]] + m[2] : null;
}

/**
 * { flight, icaoFlight, from: {lat, lon}, to: {lat, lon}, depAbs, arrAbs } → position or null.
 * The box is 6° on each side (about 400 miles), wide enough for a flight running late.
 */
async function position({ flight, icaoFlight, from, to, depAbs, arrAbs }) {
  const cs = callsign(flight, icaoFlight);
  if (!cs || !from || !to || !depAbs || !arrAbs) return null;
  const now = Date.now();
  if (now < depAbs || now > arrAbs + 3600e3) return null;
  const guess = along(from, to, Math.min(1, Math.max(0, (now - depAbs) / (arrAbs - depAbs))));
  const box = { lamin: guess.lat - 3, lamax: guess.lat + 3, lomin: guess.lon - 3, lomax: guess.lon + 3 };
  const qs = new URLSearchParams(Object.fromEntries(Object.entries(box).map(([k, v]) => [k, v.toFixed(2)])));
  let d;
  try {
    const res = await fetch(`https://opensky-network.org/api/states/all?${qs}`, { signal: AbortSignal.timeout(8000) });
    if (!res.ok) return null;
    d = await res.json();
  } catch { return null; }
  // State vector: [icao24, callsign, country, timePos, lastContact, lon, lat, baroAlt(m), onGround, velocity(m/s), track, vRate, ...]
  const s = (d?.states || []).find(x => String(x[1] || '').trim().toUpperCase() === cs);
  if (!s || s[6] == null || s[5] == null) return null;
  const total = arrAbs - depAbs;
  return {
    lat: s[6], lng: s[5],
    altFt: s[7] != null ? Math.round(s[7] * 3.28084) : null,
    speedKt: s[9] != null ? Math.round(s[9] * 1.94384) : null,
    heading: s[10] ?? null,
    onGround: Boolean(s[8]),
    percent: total > 0 ? Math.round(Math.min(100, Math.max(0, ((now - depAbs) / total) * 100))) : null,
    etaMin: null,
    source: 'OpenSky',
  };
}

module.exports = { position, callsign };
