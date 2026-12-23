'use strict';
/*
 * Why a flight is late (or probably will be), in plain words, from things Waypoint already knows: where the plane that
 * flies it is now, the FAA's list of delays (lib/faa.js) and the weather at both airports. Nothing extra is looked up
 * for one flight. The strongest reason comes first; the FAA and the plane are facts, the weather is only offered as
 * what's going on there, since nobody says it's the cause.
 * Times are "HH:MM" at the airport the flight leaves from: the website, the app and notifications write them the
 * person's way (tm, Clock.show, prefs.clockText).
 */
const faa = require('./faa');
const places = require('./places');

const cityOf = code => places.info(code)?.city || code;
const airportName = code => {
  const a = places.info(code);
  if (!a) return code;
  // Cities with several airports: "New York (LGA)".
  return ['NYC', 'LGA', 'JFK', 'EWR', 'ORD', 'MDW', 'DCA', 'IAD', 'BWI', 'DAL', 'DFW', 'HOU', 'IAH', 'LHR', 'LGW', 'CDG', 'ORY'].includes(code) ? `${a.city} (${code})` : a.city || code;
};
function clockAt(ms, code) {
  const tz = places.info(code)?.tz;
  if (!tz || !Number.isFinite(ms)) return null;
  try { return new Intl.DateTimeFormat('en-GB', { timeZone: tz, hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }).format(new Date(ms)); } catch { return null; }
}
const inUS = code => ['US', 'PR', 'VI', 'GU'].includes(places.info(code)?.country);
const range = d => (d.min && d.max && d.max > d.min ? `${d.min} to ${d.max} min` : d.max || d.min ? `${d.max || d.min} min` : '');
const cause = w => (w ? ` because of ${w}` : '');

// The FAA's reasons for this flight. A ground stop or delay program at the arrival airport holds planes where they are.
function fromFaa(map, dep, arr, at) {
  const out = [];
  const a = map[arr] || {}, d = map[dep] || {};
  const closed = (x, code) => {
    for (const c of x.closed || []) {
      const until = faa.closedUntil(c, at);
      if (until) return { kind: 'closed', hold: true, text: `${airportName(code)}'s airport is closed until ${clockAt(until, dep) || 'later'}.` };
    }
    return null;
  };
  const shut = closed(d, dep) || closed(a, arr);
  if (shut) out.push(shut);
  if (a.stop) {
    const until = a.stop.until && a.stop.until > Date.now() ? clockAt(a.stop.until, dep) : null;
    out.push({ kind: 'stop', hold: true, text: `The FAA is holding flights to ${airportName(arr)}${until ? ` until ${until}` : ''}${cause(a.stop.why)}.` });
  }
  if (a.hold && (a.hold.avg || 0) >= 15) out.push({ kind: 'program', text: `The FAA is spacing out flights to ${airportName(arr)}${cause(a.hold.why)}: ${a.hold.avg} min late on average.` });
  if (d.dep && (d.dep.max || d.dep.min || 0) >= 15) out.push({ kind: 'departures', text: `Flights are leaving ${airportName(dep)} ${range(d.dep)} late${cause(d.dep.why)}.` });
  if (a.arr && (a.arr.max || a.arr.min || 0) >= 15) out.push({ kind: 'arrivals', text: `Flights are landing in ${airportName(arr)} ${range(a.arr)} late${cause(a.arr.why)}.` });
  return out;
}

// The plane that flies it: still on its way, not even off yet, or in late. arrive = when it gets to the gate (ms).
function fromPlane(inbound, dep, schedDepAbs, wide) {
  if (!inbound || !Number.isFinite(inbound.arrive) || !inbound.from) return null;
  const turn = (wide ? 75 : 40) * 60e3;
  const ready = inbound.arrive + turn;
  if (!(ready > schedDepAbs + 5 * 60e3)) return null;
  const at = clockAt(inbound.arrive, dep);
  const from = cityOf(inbound.from);
  const s = String(inbound.status || '').toLowerCase().replace(/\s+/g, '');
  if (s.startsWith('cancel') || !at) return null;
  if (s === 'arrived' || s === 'landed') return { kind: 'plane', text: `Its plane came in late from ${from}, at ${at}.` };
  if (['enroute', 'departed', 'approaching', 'active'].includes(s)) return { kind: 'plane', text: `Its plane is still coming from ${from} and lands at ${at}.` };
  return { kind: 'plane', text: `Its plane hasn't left ${from} yet. It should land at ${at}.` };
}

// What the weather is doing at an airport now, when it's the kind that slows flights.
function rough(w) {
  if (!w) return '';
  const wx = String(w.wx || '');
  if (/TS/.test(wx)) return 'thunderstorms';
  if (/FZ/.test(wx)) return 'freezing rain';
  if (/SN|PL/.test(wx)) return 'snow';
  if (/FG/.test(wx)) return 'fog';
  if (w.category === 'LIFR' || w.category === 'IFR') return 'low clouds';
  if ((w.gustKt || w.windKt || 0) >= 35) return 'strong wind';
  return '';
}
function fromWeather(weather, dep, arr) {
  const d = rough(weather?.dep), a = rough(weather?.arr);
  const there = (what, code) => `There ${/s$/.test(what) ? 'are' : 'is'} ${what} in ${cityOf(code)} right now.`;
  if (d) return { kind: 'weather', text: there(d, dep) };
  if (a) return { kind: 'weather', text: there(a, arr) };
  return null;
}

/*
 * → { late, text, reasons } or null. late: the airline already says so (15+ min, or cancelled); without that it's a
 * heads-up, given only for what makes a delay likely: a plane that can't be there in time, a stop, a program, a
 * closure, or departures running late at this airport.
 */
function explain({ dep, arr, schedDepAbs, depAbs, delay = 0, cancelled = false, inbound = null, wide = false, map = {}, weather = null }) {
  const now = Date.now();
  const late = cancelled || delay >= 15;
  const leaves = depAbs || schedDepAbs;
  if (!schedDepAbs || (!cancelled && leaves < now - 45 * 60e3) || leaves > now + 14 * 3600e3) return null;
  const p = cancelled ? null : fromPlane(inbound, dep, schedDepAbs, wide);
  const f = fromFaa(map, dep, arr, leaves).filter(r => late || r.kind !== 'arrivals');
  const reasons = [...f.filter(r => r.hold), ...(p ? [p] : []), ...f.filter(r => !r.hold)];
  if (late && !reasons.length) { const w = fromWeather(weather, dep, arr); if (w) reasons.push(w); }
  if (!reasons.length) return null;
  const top = reasons.slice(0, 2);
  return { late, text: `${late ? '' : 'A delay is likely. '}${top[0].text}`, more: top[1] ? top[1].text : null, kind: top[0].kind, hold: Boolean(top[0].hold) };
}
// Does anything on the FAA's list matter to this flight? (US airports only, and only when it leaves soon.)
const soonInUS = (dep, arr, depAbs) => (inUS(dep) || inUS(arr)) && depAbs > Date.now() - 45 * 60e3 && depAbs < Date.now() + 8 * 3600e3;

module.exports = { explain, soonInUS, clockAt, _test: { fromFaa, fromPlane, fromWeather } };
