'use strict';
/*
 * AeroDataBox (via RapidAPI) airport departures board. Unlike the AirLabs
 * free plan, it returns every flight in a time window of up to 12 hours.
 * Free plan: 1 request per second, so calls are queued.
 */

const HOST = 'aerodatabox.p.rapidapi.com';
const WINDOW_MIN = 12 * 60 - 1; // max range per call on the free plan

let queue = Promise.resolve();
let requestHook = null;
let fullHook = null;
const onRequest = fn => { requestHook = fn; }; // may throw to stop a request (quota)
const onFull = fn => { fullHook = fn; }; // returns the error to throw when the monthly quota is used up
const sleep = ms => new Promise(r => setTimeout(r, ms));

class AdbError extends Error {
  constructor(message, status) {
    super(message);
    this.status = status;
  }
}

function request(path, key, stats) {
  const run = async () => {
    stats.adb = (stats.adb || 0) + 1;
    if (requestHook) await requestHook(key);
    let res;
    try {
      res = await fetch(`https://${HOST}${path}`, {
        headers: { 'X-RapidAPI-Key': key, 'X-RapidAPI-Host': HOST },
        signal: AbortSignal.timeout(20000),
      });
    } catch {
      throw new AdbError("The server couldn't reach AeroDataBox.", 502);
    }
    if (res.status === 204) return null; // no flights in this window
    const text = await res.text();
    let data = null;
    try { data = text ? JSON.parse(text) : null; } catch {}
    if (!res.ok) {
      const msg = data?.message || data?.error || text.slice(0, 200) || `HTTP ${res.status}`;
      if (res.status === 429 && /quota/i.test(msg) && fullHook) throw fullHook();
      const status = res.status === 401 || res.status === 403 ? 401 : res.status === 429 ? 429 : 502;
      throw new AdbError(`AeroDataBox: ${msg}`, status);
    }
    return data;
  };
  const p = queue.then(run, run);
  queue = p.then(() => sleep(1100), () => sleep(1100));
  return p;
}

const pad = n => String(n).padStart(2, '0');
function fmtLocal(ms) {
  const d = new Date(ms);
  return `${d.getUTCFullYear()}-${pad(d.getUTCMonth() + 1)}-${pad(d.getUTCDate())}T${pad(d.getUTCHours())}:${pad(d.getUTCMinutes())}`;
}

// Split [after, before] on `date` into windows of at most 12 hours.
// Times are airport-local; "before" earlier than "after" means overnight.
function windows(date, after, before) {
  const [y, m, d] = date.split('-').map(Number);
  const base = Date.UTC(y, m - 1, d);
  const toMin = t => Number(t.slice(0, 2)) * 60 + Number(t.slice(3, 5));
  let start = base + toMin(after || '00:00') * 60000;
  let end = base + toMin(before || '23:59') * 60000;
  if (end <= start) end += 86400000;
  const out = [];
  while (start < end) {
    const stop = Math.min(start + WINDOW_MIN * 60000, end);
    out.push([fmtLocal(start), fmtLocal(stop)]);
    start = stop + 60000;
  }
  return out;
}

const parseUtc = s => (s ? Date.parse(String(s).replace(' ', 'T')) : NaN);
const hm = s => (s ? String(s).slice(11, 16) : null);

function mapStatus(s) {
  const v = String(s || '').toLowerCase();
  if (v.startsWith('cancel')) return 'cancelled';
  if (v === 'departed' || v === 'enroute' || v === 'approaching') return 'active';
  if (v === 'arrived') return 'landed';
  if (v === 'diverted') return 'diverted';
  return 'scheduled';
}

function toFlight(f, date) {
  const dep = f.departure || f.movement || {};
  const arr = f.arrival || {};
  const flight = String(f.number || '').replace(/\s+/g, '').toUpperCase();
  const depLocal = dep.scheduledTime?.local || dep.scheduledTimeLocal || null;
  const arrLocal = arr.scheduledTime?.local || arr.scheduledTimeLocal || null;
  const depUtc = parseUtc(dep.scheduledTime?.utc || dep.scheduledTimeUtc);
  const arrUtc = parseUtc(arr.scheduledTime?.utc || arr.scheduledTimeUtc);
  const revised = dep.revisedTime?.local || dep.runwayTime?.local || null;
  const revisedUtc = parseUtc(dep.revisedTime?.utc || dep.runwayTime?.utc);
  const status = mapStatus(f.status);
  const delayed = Number.isFinite(revisedUtc) && Number.isFinite(depUtc)
    ? Math.round((revisedUtc - depUtc) / 60000) : null;
  const dest = arr.airport || (f.departure ? null : f.movement?.airport) || {};
  const depTime = hm(depLocal);
  return {
    flight,
    airline: f.airline?.iata || flight.slice(0, 2),
    airlineName: f.airline?.name || null,
    arr: dest.iata || dest.icao || '???',
    arrName: dest.municipalityName || dest.name || null,
    depTime,
    depMin: depTime ? Number(depTime.slice(0, 2)) * 60 + Number(depTime.slice(3, 5)) : 0,
    depUtc,
    depAbs: depUtc,
    depDate: depLocal ? depLocal.slice(0, 10) : date,
    arrTime: hm(arrLocal),
    arrUtc,
    arrDate: arrLocal ? arrLocal.slice(0, 10) : null,
    arrDays: arrLocal && depLocal
      ? Math.round((Date.parse(arrLocal.slice(0, 10)) - Date.parse(depLocal.slice(0, 10))) / 86400000) : 0,
    duration: Number.isFinite(arrUtc) && Number.isFinite(depUtc) ? Math.round((arrUtc - depUtc) / 60000) : null,
    aircraft: f.aircraft?.model || null,
    reg: f.aircraft?.reg || null,
    depTerminal: dep.terminal || null,
    codeshare: f.codeshareStatus === 'IsCodeshared',
    live: {
      status,
      delayed: delayed && delayed > 0 ? delayed : null,
      gate: dep.gate || null,
      estimated: status === 'scheduled' && revised ? hm(revised) : null,
      actual: status !== 'scheduled' && status !== 'cancelled' && revised ? hm(revised) : null,
    },
  };
}

/**
 * Departures for one airport over a local time window.
 * airline: optional IATA code; matches the airline's own numbers, including
 * its codeshares on partner flights.
 */
async function departures({ airport, date, after, before, airline, key }, stats) {
  const wins = windows(date, after, before);
  const all = [];
  for (const [from, to] of wins) {
    const qs = new URLSearchParams({
      direction: 'Departure',
      withLeg: 'true',
      withCancelled: 'true',
      withCodeshared: airline ? 'true' : 'false',
      withCargo: 'false',
      withPrivate: 'false',
      withLocation: 'false',
    });
    const data = await request(`/flights/airports/iata/${airport}/${from}/${to}?${qs}`, key, stats);
    const list = data?.departures || [];
    for (const f of list) {
      if (f.isCargo) continue;
      all.push(toFlight(f, date));
    }
  }
  const seen = new Set();
  return all
    .filter(f => f.flight && (!airline || f.flight.startsWith(airline)))
    .filter(f => {
      const k = `${f.flight}|${f.depDate}|${f.depTime}`;
      if (seen.has(k)) return false;
      seen.add(k);
      return true;
    })
    .sort((a, b) => (a.depUtc || 0) - (b.depUtc || 0) || a.flight.localeCompare(b.flight));
}

/**
 * The airline's actual schedule for one flight number on one local date.
 * Returns [] when the flight doesn't operate that day.
 */
// One arriving flight: the airport's own movement is the arrival; the other end is the origin.
function toArrival(f, date) {
  const arr = f.arrival || f.movement || {};
  const dep = f.departure || {};
  const origin = dep.airport || (f.arrival ? {} : f.movement?.airport) || {};
  const flight = String(f.number || '').replace(/\s+/g, '').toUpperCase();
  const arrLocal = arr.scheduledTime?.local || arr.scheduledTimeLocal || null;
  const depLocal = dep.scheduledTime?.local || dep.scheduledTimeLocal || null;
  const arrUtc = parseUtc(arr.scheduledTime?.utc || arr.scheduledTimeUtc);
  const depUtc = parseUtc(dep.scheduledTime?.utc || dep.scheduledTimeUtc);
  const revised = arr.revisedTime?.local || arr.predictedTime?.local || arr.runwayTime?.local || null;
  const revisedUtc = parseUtc(arr.revisedTime?.utc || arr.predictedTime?.utc || arr.runwayTime?.utc);
  const status = mapStatus(f.status);
  const delayed = Number.isFinite(revisedUtc) && Number.isFinite(arrUtc) ? Math.round((revisedUtc - arrUtc) / 60000) : null;
  const arrTime = hm(arrLocal);
  return {
    flight,
    airline: f.airline?.iata || flight.slice(0, 2),
    airlineName: f.airline?.name || null,
    dep: origin.iata || origin.icao || '???',
    depName: origin.municipalityName || origin.name || null,
    depTime: hm(depLocal),
    depDate: depLocal ? depLocal.slice(0, 10) : null,
    depAbs: depUtc,
    arrTime,
    arrMin: arrTime ? Number(arrTime.slice(0, 2)) * 60 + Number(arrTime.slice(3, 5)) : 0,
    arrAbs: arrUtc,
    arrDate: arrLocal ? arrLocal.slice(0, 10) : date,
    depDays: depLocal && arrLocal
      ? Math.round((Date.parse(arrLocal.slice(0, 10)) - Date.parse(depLocal.slice(0, 10))) / 86400000) : 0,
    duration: Number.isFinite(arrUtc) && Number.isFinite(depUtc) ? Math.round((arrUtc - depUtc) / 60000) : null,
    aircraft: f.aircraft?.model || null,
    reg: f.aircraft?.reg || null,
    arrTerminal: arr.terminal || null,
    codeshare: f.codeshareStatus === 'IsCodeshared',
    live: {
      status,
      delayed: delayed && delayed > 0 ? delayed : null,
      gate: arr.gate || null,
      baggage: arr.baggageBelt || null,
      estimated: status !== 'landed' && revised ? hm(revised) : null,
      actual: status === 'landed' && revised ? hm(revised) : null,
    },
  };
}

/** Arrivals at one airport over a local time window (times are arrival times there). */
async function arrivals({ airport, date, after, before, airline, key }, stats) {
  const all = [];
  for (const [from, to] of windows(date, after, before)) {
    const qs = new URLSearchParams({
      direction: 'Arrival', withLeg: 'true', withCancelled: 'true',
      withCodeshared: airline ? 'true' : 'false', withCargo: 'false', withPrivate: 'false', withLocation: 'false',
    });
    const data = await request(`/flights/airports/iata/${airport}/${from}/${to}?${qs}`, key, stats);
    for (const f of data?.arrivals || []) {
      if (!f.isCargo) all.push(toArrival(f, date));
    }
  }
  const seen = new Set();
  return all
    .filter(f => f.flight && (!airline || f.flight.startsWith(airline)))
    .filter(f => {
      const k = `${f.flight}|${f.arrDate}|${f.arrTime}`;
      if (seen.has(k)) return false;
      seen.add(k);
      return true;
    })
    .sort((a, b) => (a.arrAbs || 0) - (b.arrAbs || 0) || a.flight.localeCompare(b.flight));
}

function mapLeg(f) {
  const d = f.departure || {};
  const a = f.arrival || {};
  return {
    number: String(f.number || '').replace(/\s+/g, ''),
    dep: d.airport?.iata || null,
    arr: a.airport?.iata || null,
    schedDep: hm(d.scheduledTime?.local),
    schedDepDate: d.scheduledTime?.local ? d.scheduledTime.local.slice(0, 10) : null,
    schedArr: hm(a.scheduledTime?.local),
    revisedDep: hm(d.revisedTime?.local),
    revisedArr: hm(a.revisedTime?.local),
    depUtc: parseUtc(d.scheduledTime?.utc),
    arrUtc: parseUtc(a.scheduledTime?.utc),
    arrRevisedUtc: parseUtc(a.revisedTime?.utc || a.predictedTime?.utc || a.runwayTime?.utc),
    arrPredictedUtc: parseUtc(a.predictedTime?.utc),
    depRunwayUtc: parseUtc(d.runwayTime?.utc), // wheels up
    arrRunwayUtc: parseUtc(a.runwayTime?.utc), // wheels down
    depRevisedUtc: parseUtc(d.revisedTime?.utc),
    status: f.status || null,
    aircraft: f.aircraft?.model || null,
    reg: f.aircraft?.reg || null,
    depTerminal: d.terminal || null,
    depGate: d.gate || null,
    arrTerminal: a.terminal || null,
    arrGate: a.gate || null,
    baggage: a.baggageBelt || null,
  };
}

/**
 * The airline's actual schedule for one flight number on one local date.
 * Returns [] when the flight doesn't operate that day.
 */
async function flightOnDate(number, date, key, stats) {
  const data = await request(
    `/flights/number/${encodeURIComponent(number)}/${date}?withAircraftImage=false&withLocation=false`,
    key, stats);
  return (Array.isArray(data) ? data : []).map(mapLeg);
}

// Every flight one aircraft (tail number) flies on a local date.
async function flightsByReg(reg, date, key, stats) {
  const data = await request(
    `/flights/reg/${encodeURIComponent(reg)}/${date}?withAircraftImage=false&withLocation=false`,
    key, stats);
  return (Array.isArray(data) ? data : []).map(mapLeg);
}

module.exports = { departures, arrivals, windows, flightOnDate, flightsByReg, onRequest, onFull };
