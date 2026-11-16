'use strict';
/*
 * Live flight status from FlightAware AeroAPI (key 'flightaware' / FLIGHTAWARE_API_KEY). The Personal plan
 * includes about $5 of free use a month (a flight lookup is about half a cent, so roughly 1,000 lookups);
 * counted against quota service 'fa' in lib/quota.js. One request per flight number returns its recent and
 * upcoming flights (about 2 days ahead); each is turned into the same shape as an AirLabs /flight record so
 * server.js can use either one.
 */
const quota = require('./quota');

const BASE = 'https://aeroapi.flightaware.com/aeroapi';
// FlightAware prefers ICAO flight idents (DAL1234 rather than DL1234).
const ICAO = {
  DL: 'DAL', AA: 'AAL', UA: 'UAL', WN: 'SWA', AS: 'ASA', B6: 'JBU', NK: 'NKS', F9: 'FFT', HA: 'HAL', G4: 'AAY',
  SY: 'SCX', '9E': 'EDV', OO: 'SKW', YX: 'RPA', MQ: 'ENY', OH: 'JIA', QX: 'QXE', ZW: 'AWI', G7: 'GJS', PT: 'SWQ',
  AF: 'AFR', KL: 'KLM', VS: 'VIR', BA: 'BAW', LH: 'DLH', AM: 'AMX', KE: 'KAL', WS: 'WJA', AC: 'ACA', EK: 'UAE',
  QR: 'QTR', EY: 'ETD', SV: 'SVA', LA: 'LAN', IB: 'IBE', AZ: 'ITY', LX: 'SWR', OS: 'AUA', SK: 'SAS', AY: 'FIN',
  EI: 'EIN', TK: 'THY', NH: 'ANA', JL: 'JAL', CX: 'CPA', SQ: 'SIA', QF: 'QFA', NZ: 'ANZ', VA: 'VOZ', CM: 'CMP',
  AV: 'AVA', Y4: 'VOI', VB: 'VIV', WA: 'KLC', HV: 'TRA', U2: 'EZY', FR: 'RYR', DY: 'NOZ', TP: 'TAP', LO: 'LOT',
};
const icaoIdent = flight => {
  const m = String(flight).match(/^([A-Z0-9]{2})(\d{1,4}[A-Z]?)$/);
  return m && ICAO[m[1]] ? ICAO[m[1]] + m[2] : flight;
};

// "2026-10-13T11:25:00Z" in an airport's time zone → "2026-10-13 07:25" (AirLabs style).
function local(iso, tz) {
  if (!iso) return null;
  const t = Date.parse(iso);
  if (!Number.isFinite(t)) return null;
  try {
    const p = Object.fromEntries(new Intl.DateTimeFormat('en-CA', {
      timeZone: tz || 'UTC', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
    }).formatToParts(new Date(t)).map(x => [x.type, x.value]));
    return `${p.year}-${p.month}-${p.day} ${p.hour}:${p.minute}`;
  } catch { return null; }
}
const utc = iso => (iso && Number.isFinite(Date.parse(iso)) ? new Date(iso).toISOString().slice(0, 16).replace('T', ' ') : null);
const mins = s => (Number.isFinite(Number(s)) ? Math.max(0, Math.round(Number(s) / 60)) : 0);

// One FlightAware flight → an AirLabs-like live record.
function toLive(f) {
  const o = f.origin || {}, d = f.destination || {};
  const dep = f.scheduled_out || f.scheduled_off, arr = f.scheduled_in || f.scheduled_on;
  const depEst = f.estimated_out || f.estimated_off, arrEst = f.estimated_in || f.estimated_on;
  const depAct = f.actual_out || f.actual_off, arrAct = f.actual_in || f.actual_on;
  const status = f.cancelled ? 'cancelled' : arrAct ? 'landed' : depAct ? 'active' : 'scheduled';
  return {
    flight_iata: f.ident_iata || null, flight_icao: f.ident_icao || null, airline_iata: f.operator_iata || null,
    cs_flight_iata: null, codeshares: f.codeshares_iata || [],
    dep_iata: o.code_iata || null, arr_iata: d.code_iata || null, dep_icao: o.code_icao || null, arr_icao: d.code_icao || null,
    dep_time: local(dep, o.timezone), dep_time_utc: utc(dep),
    dep_estimated: depEst && depEst !== dep ? local(depEst, o.timezone) : null, dep_estimated_utc: depEst && depEst !== dep ? utc(depEst) : null,
    dep_actual: local(depAct, o.timezone), dep_actual_utc: utc(depAct),
    arr_time: local(arr, d.timezone), arr_time_utc: utc(arr),
    arr_estimated: arrEst && arrEst !== arr ? local(arrEst, d.timezone) : null, arr_estimated_utc: arrEst && arrEst !== arr ? utc(arrEst) : null,
    arr_actual: local(arrAct, d.timezone), arr_actual_utc: utc(arrAct),
    dep_delayed: mins(f.departure_delay), arr_delayed: mins(f.arrival_delay),
    dep_gate: f.gate_origin || null, dep_terminal: f.terminal_origin || null,
    arr_gate: f.gate_destination || null, arr_terminal: f.terminal_destination || null, arr_baggage: f.baggage_claim || null,
    aircraft_icao: f.aircraft_type || null, reg_number: f.registration || null,
    percent: Number.isFinite(f.progress_percent) ? f.progress_percent : null,
    // Wheels up / wheels down (runway), apart from the gate times above.
    off_sched_utc: utc(f.scheduled_off), off_est_utc: utc(f.estimated_off), off_act_utc: utc(f.actual_off),
    on_sched_utc: utc(f.scheduled_on), on_est_utc: utc(f.estimated_on), on_act_utc: utc(f.actual_on),
    out_act_utc: utc(f.actual_out), in_act_utc: utc(f.actual_in),
    diverted: Boolean(f.diverted), status, _source: 'FlightAware',
  };
}

// Every flight with this number FlightAware knows about (recent days and about 2 days ahead).
async function flights(flight, apiKey) {
  await quota.gate('fa', apiKey);
  let res;
  try {
    res = await fetch(`${BASE}/flights/${encodeURIComponent(icaoIdent(flight))}?ident_type=designator`, {
      headers: { 'x-apikey': apiKey, accept: 'application/json' }, signal: AbortSignal.timeout(15000),
    });
  } catch {
    throw Object.assign(new Error("Couldn't reach FlightAware."), { status: 502 });
  }
  if (res.status === 429) throw quota.providerFull('fa');
  if (res.status === 401 || res.status === 403) throw Object.assign(new Error('FlightAware: the key was not accepted.'), { status: 401 });
  if (res.status === 404 || res.status === 400) return [];
  if (!res.ok) throw Object.assign(new Error(`FlightAware returned HTTP ${res.status}.`), { status: 502 });
  const d = await res.json().catch(() => ({}));
  return (Array.isArray(d.flights) ? d.flights : [])
    .filter(f => f.ident_iata === flight || (f.codeshares_iata || []).includes(flight))
    .map(toLive);
}

module.exports = { flights, toLive, local, ICAO, icaoIdent };
