'use strict';
/*
 * Departures read from an airport's own website. A free backup for "Where can I go?" when the
 * dated departures list (AeroDataBox) can't answer.
 *
 * Airport websites only list flights still to leave today (Detroit: the next 12 hours), so this
 * is never used for another date. Every airport site is built differently, so each one here has
 * its own small reader; when a site changes its page the reader returns nothing and the caller
 * falls back to the weekly route list.
 *
 * Only airports that hand out their flight list openly are here. Airports that put a bot check
 * in front of their site (ATL, LAX, SEA, DEN, BOS when checked in Nov 2026) are left out on
 * purpose: never work around those. The caller caches each airport for 20 minutes.
 */

const UA = 'Mozilla/5.0 (compatible; Waypoint/1.0; personal flight planner)';
const sleep = ms => new Promise(r => setTimeout(r, ms));
const pad = n => String(n).padStart(2, '0');

async function get(url, { json = false, timeout = 25000 } = {}) {
  const res = await fetch(url, {
    headers: { 'User-Agent': UA, Accept: json ? 'application/json' : 'text/html' },
    signal: AbortSignal.timeout(timeout),
  });
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  return json ? res.json() : res.text();
}

// Local date and time at an airport for an absolute time.
function localParts(ms, tz) {
  const p = Object.fromEntries(new Intl.DateTimeFormat('en-US', {
    timeZone: tz, hourCycle: 'h23', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit',
  }).formatToParts(new Date(ms)).map(x => [x.type, x.value]));
  return { date: `${p.year}-${p.month}-${p.day}`, time: `${p.hour}:${p.minute}` };
}

// Absolute time of a local date + time at an airport.
function localToAbs(date, time, tz) {
  const guess = Date.parse(`${date}T${time}:00Z`);
  if (!Number.isFinite(guess)) return null;
  const at = ms => { const l = localParts(ms, tz); return Date.parse(`${l.date}T${l.time}:00Z`); };
  let abs = guess - (at(guess) - guess);
  abs -= at(abs) - guess; // second pass for the hours around a clock change
  return abs;
}

const toMin = t => Number(t.slice(0, 2)) * 60 + Number(t.slice(3, 5));

function flight(o) {
  return {
    flight: o.flight, airline: o.flight.slice(0, 2), arr: o.arr,
    depTime: o.depTime, depMin: toMin(o.depTime), depAbs: o.depAbs, depDate: o.depDate,
    arrTime: null, duration: null, aircraft: o.aircraft || null,
    depTerminal: o.depTerminal || null, gate: o.gate || null,
    cancelled: Boolean(o.cancelled), codeshare: Boolean(o.codeshare), operatedBy: o.operatedBy || null,
  };
}

/* ---------- Minneapolis-St. Paul (mspairport.com): a plain table, 100 rows a page ---------- */

const MONTHS = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
const ENTITIES = { amp: '&', quot: '"', apos: "'", nbsp: ' ', mdash: '—', ndash: '–', lt: '<', gt: '>' };
const text = html => html.replace(/<[^>]+>/g, ' ')
  .replace(/&#(\d+);/g, (_, n) => String.fromCharCode(Number(n)))
  .replace(/&([a-z]+);/g, (m, n) => ENTITIES[n] ?? m)
  .replace(/\s+/g, ' ').trim();

// "Nov 15 — 3:30 p.m." (also "noon", "midnight", "3 p.m.") → { date, time }
function mspWhen(s, today) {
  const d = /([A-Za-z]{3})[a-z]*\.?\s+(\d{1,2})/.exec(s);
  if (!d) return null;
  const month = MONTHS.indexOf(d[1].toLowerCase());
  if (month < 0) return null;
  let year = Number(today.slice(0, 4));
  const thisMonth = Number(today.slice(5, 7)) - 1;
  if (thisMonth === 11 && month === 0) year++;
  if (thisMonth === 0 && month === 11) year--;
  let h; let m = 0;
  if (/noon/i.test(s)) h = 12;
  else if (/midnight/i.test(s)) h = 0;
  else {
    const t = /(\d{1,2})(?::(\d{2}))?\s*([ap])\.?\s*m/i.exec(s.slice(d.index + d[0].length));
    if (!t) return null;
    h = Number(t[1]) % 12 + (t[3].toLowerCase() === 'p' ? 12 : 0);
    m = Number(t[2] || 0);
  }
  return { date: `${year}-${pad(month + 1)}-${pad(Number(d[2]))}`, time: `${pad(h)}:${pad(m)}` };
}

function parseMsp(html, today, tz) {
  const out = [];
  let rows = 0;
  for (const tr of html.match(/<tr[\s>][\s\S]*?<\/tr>/g) || []) {
    const cells = (tr.match(/<td[\s>][\s\S]*?<\/td>/g) || []).map(text);
    if (cells.length < 4) continue;
    rows++;
    const when = mspWhen(cells[0], today);
    const arr = /\(([A-Z]{3})\)\s*$/.exec(cells[1]);
    const num = /([A-Z][A-Z0-9]|[0-9][A-Z])\s?(\d{1,4})\s*$/.exec(cells[2]);
    if (!when || !arr || !num) continue;
    const term = /^T(\d)(.*)$/.exec(cells[4] || '');
    out.push(flight({
      flight: num[1] + num[2], arr: arr[1], depTime: when.time, depDate: when.date,
      depAbs: localToAbs(when.date, when.time, tz),
      cancelled: /cancel/i.test(cells[3]),
      depTerminal: term ? term[1] : null, gate: term && term[2] ? term[2] : null,
    }));
  }
  return { flights: out, rows };
}

async function msp({ today, tz }) {
  const all = [];
  for (let page = 0; page < 10; page++) {
    if (page) await sleep(400);
    const html = await get(`https://www.mspairport.com/flights-and-airlines/flights?flight_type=departure&page=${page}`);
    const { flights, rows } = parseMsp(html, today, tz);
    all.push(...flights);
    if (rows < 100) break;
  }
  return { flights: all, until: null };
}

/* ---------- Detroit (metroairport.com): a list for the next 12 hours ---------- */

// Detroit lists Delta Connection flights under the regional airline's code with Delta's number
// (9E4929 is DL4929); other airlines' regional flights already carry the main airline's code.
const DTW_DELTA_REGIONAL = new Set(['9E', 'OO', 'YX', 'CP', 'EV', 'EM']);
// Airlines that fly their own planes there, in the order used to pick the real flight out of a
// group of codeshare rows (the hub airline first). The list has no codeshare marker of its own.
const DTW_OPERATORS = ['DL', 'AA', 'UA', 'WN', 'NK', 'F9', 'B6', 'AS', 'SY', 'G4', 'AC', 'MX', 'XP', 'LH', 'AF', 'KL', 'AM', 'WS', 'RJ', 'TK', 'FI'];

function parseDtw(list, tz) {
  const rows = [];
  for (const r of Array.isArray(list) ? list : []) {
    if (r.FlightType !== 'Departure') continue;
    const when = String(r.EstimatedDateTime || '');
    const code = String(r.AirLineCode || '').toUpperCase();
    const num = String(r.FlightNumber || '').trim();
    const arr = String(r.ArrivalAirportCode || '').toUpperCase();
    if (!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}/.test(when) || when.startsWith('0001') || !/^[A-Z0-9]{2}$/.test(code)
      || !/^\d{1,4}$/.test(num) || !/^[A-Z]{3}$/.test(arr)) continue;
    const regional = DTW_DELTA_REGIONAL.has(code);
    const date = when.slice(0, 10);
    const time = when.slice(11, 16);
    rows.push(flight({
      flight: (regional ? 'DL' : code) + num, arr, depTime: time, depDate: date, depAbs: localToAbs(date, time, tz),
      cancelled: /cancel/i.test(r.PublicStatus || ''), gate: String(r.Gate || '').trim() || null,
      operatedBy: regional ? code + num : null,
    }));
  }
  // Group rows that are one plane: same destination and gate within 3 hours (codeshare rows keep
  // the scheduled time while the real flight shows its new time), or the same minute with no gate.
  rows.sort((a, b) => a.depAbs - b.depAbs);
  const groups = [];
  const open = new Map();
  for (const f of rows) {
    const key = f.gate ? `${f.arr}|${f.gate}` : `${f.arr}||${f.depAbs}`;
    let g = open.get(key);
    if (!g || f.depAbs - g[0].depAbs > 3 * 3600e3) { g = []; open.set(key, g); groups.push(g); }
    g.push(f);
  }
  const rank = f => { const i = DTW_OPERATORS.indexOf(f.airline); return i < 0 ? 99 : i; };
  for (const g of groups) {
    if (g.length < 2) continue;
    const real = [...g].sort((a, b) => rank(a) - rank(b))[0];
    // No airline that flies there itself in the group: the real flight has already left the list.
    for (const f of g) if (f !== real || rank(real) === 99) f.codeshare = true;
    if (rank(real) !== 99) for (const f of g) if (f !== real && !f.operatedBy) f.operatedBy = real.flight;
  }
  const seen = new Set();
  return rows.filter(f => { const k = `${f.flight}|${f.depDate}`; if (seen.has(k)) return false; seen.add(k); return true; });
}

async function dtw({ tz, now }) {
  const list = await get('https://proxy.metroairport.com/FlightStatusProxy.ashx?method=Departure&pastHours=1&futureHours=12', { json: true });
  return { flights: parseDtw(list, tz), until: now + 12 * 3600e3 };
}

/* ---------- San Francisco (flysfo.com): one big list for today ---------- */

function parseSfo(body) {
  const out = [];
  for (const r of Array.isArray(body?.data) ? body.data : []) {
    if (r.flight_kind !== 'Departure' || (r.flight_nature && r.flight_nature !== 'PAX')) continue;
    const code = String(r.airline?.iata_code || '').toUpperCase();
    const num = String(r.flight_number || '').trim();
    const arr = String(r.airport?.iata_code || '').toUpperCase();
    const when = String(r.scheduled_aod_time || '');
    const abs = Date.parse(when);
    if (!/^[A-Z0-9]{2}$/.test(code) || !/^\d{1,4}$/.test(num) || !/^[A-Z]{3}$/.test(arr) || !Number.isFinite(abs)) continue;
    const orig = r.original_flight;
    out.push(flight({
      flight: code + num, arr, depTime: when.slice(11, 16), depDate: when.slice(0, 10), depAbs: abs,
      aircraft: r.aircraft_transport_type?.icao_code || null,
      cancelled: /cancel/i.test(r.remark || ''),
      depTerminal: r.terminal?.terminal_code || null, gate: r.gate?.gate_number || null,
      codeshare: Boolean(r.is_code_share),
      operatedBy: orig?.airline?.iata_code && orig.flight_number ? `${orig.airline.iata_code}${orig.flight_number}` : null,
    }));
  }
  return out;
}

async function sfo() {
  const body = await get('https://www.flysfo.com/flysfo/api/flight-status', { json: true, timeout: 45000 });
  return { flights: parseSfo(body), until: null };
}

/* ---------- shared ---------- */

const SITES = {
  MSP: { name: 'Minneapolis-St. Paul Airport', site: 'mspairport.com', load: msp },
  DTW: { name: 'Detroit Metro Airport', site: 'metroairport.com', load: dtw },
  SFO: { name: 'San Francisco Airport', site: 'flysfo.com', load: sfo },
};

const supports = airport => Boolean(SITES[airport]);
const list = () => Object.keys(SITES);

/**
 * Today's remaining departures from one airport's own website.
 * → { airport, name, site, date, flights, until, at } where `until` is the local "HH:MM" the
 * site's list stops at when that is before the end of the day (else null).
 * Throws when the airport isn't supported or its page can't be read.
 */
async function departures(airport, tz) {
  const s = SITES[airport];
  if (!s) throw new Error('No website reader for this airport.');
  const now = Date.now();
  const today = localParts(now, tz).date;
  const r = await s.load({ today, tz, now });
  const seen = new Set();
  const flights = r.flights
    .filter(f => f.depDate === today && Number.isFinite(f.depAbs))
    .filter(f => { const k = `${f.flight}|${f.depTime}|${f.arr}`; if (seen.has(k)) return false; seen.add(k); return true; })
    .sort((a, b) => a.depAbs - b.depAbs || a.flight.localeCompare(b.flight));
  if (!flights.length) throw new Error(`${s.name}'s website listed no flights.`);
  const end = r.until ? localParts(r.until, tz) : null;
  return { airport, name: s.name, site: s.site, date: today, flights, until: end && end.date === today ? end.time : null, at: now };
}

// One airline: its own flight numbers. Any airline: each plane once (no codeshare rows).
const pick = (flights, airline) => flights.filter(f => (airline ? f.airline === airline : !f.codeshare));

module.exports = { supports, list, departures, pick, localParts, _test: { parseMsp, parseDtw, parseSfo, mspWhen, localToAbs } };
