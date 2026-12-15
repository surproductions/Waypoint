'use strict';
/*
 * Connection engine. Works on AirLabs "routes" records, which describe a
 * weekly pattern: local + UTC departure/arrival times, duration and the
 * days of the week a flight operates. From that we build real dated
 * instances for the chosen date and chain them into itineraries.
 */

const DAY_MS = 86400000;
const DAYS = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];
const MAX_FRONTIER = 40000;      // partial itineraries kept per stop level
const MAX_PER_STOP_COUNT = 150;  // results returned per stop count
const MAX_TARGETED = 40;         // exact-pair lookups per side

const asResult = r => (Array.isArray(r) ? { rows: r, complete: true } : r);

/*
 * The same physical flight appears once per airline that sells it. A record
 * sold by one airline but flown by another carries the operating flight in
 * cs_flight_iata / cs_airline_iata. Collapse every record onto the operating
 * flight and remember the other numbers it's sold under.
 */
// Regional carriers and the mainline airlines they fly for. A regional flight is
// shown under its mainline number (DL5xxx flown by Endeavor), never under a
// foreign codeshare like Qatar's; if no mainline number is listed, the
// operating flight itself is shown.
const REGIONAL_BRANDS = {
  '9E': ['DL'], OO: ['DL', 'UA', 'AA', 'AS'], YX: ['DL', 'UA', 'AA'], MQ: ['AA'], OH: ['AA'],
  PT: ['AA'], YV: ['UA'], QX: ['AS'], ZW: ['UA', 'AA'], C5: ['UA'], G7: ['UA'], EV: ['UA', 'DL'],
  CP: ['AA', 'DL', 'UA'], AX: ['UA', 'AA'], EM: ['DL'], KS: ['AS'], '9K': ['AA', 'UA'],
};
const REGIONAL = new Set(Object.keys(REGIONAL_BRANDS));

function dedupeRows(rows) {
  const groups = new Map();
  for (const r of rows) {
    if (!r || !r.dep_iata || !r.arr_iata) continue;
    const opFlight = r.cs_flight_iata || r.flight_iata || r.flight_icao;
    if (!opFlight) continue;
    const k = `${opFlight}|${r.dep_iata}|${r.arr_iata}|${r.dep_time}`;
    if (!groups.has(k)) groups.set(k, { opFlight, opAirline: r.cs_airline_iata || r.airline_iata, rows: [] });
    groups.get(k).rows.push(r);
  }
  const out = [];
  for (const g of groups.values()) {
    // Prefer the operating airline's own record for times and aircraft.
    const own = g.rows.find(r => r.flight_iata === g.opFlight && !r.cs_flight_iata) || g.rows[0];
    const marketing = [...new Set(g.rows.map(r => r.flight_iata).filter(f => f && f !== g.opFlight))];
    const carriers = [...new Set([g.opAirline, ...g.rows.map(r => r.airline_iata)].filter(Boolean))];
    // Regional carriers fly under a mainline brand (DL3800 flown by SkyWest):
    // show the mainline number and note who operates it.
    const brands = REGIONAL_BRANDS[g.opAirline] || [];
    const brand = brands.length ? marketing.find(f => brands.includes(f.slice(0, 2))) : null;
    out.push({
      ...own,
      _flight: brand || g.opFlight,
      _airline: brand ? brand.slice(0, 2) : g.opAirline,
      _operatedBy: brand ? g.opFlight : null,
      _also: brand ? marketing.filter(f => f !== brand) : marketing,
      _carriers: carriers,
    });
  }
  return out;
}

/*
 * Which airlines can sensibly connect. Regional carriers (SkyWest, Republic,
 * Endeavor...) are matched through the mainline codes they fly under.
 */
const ALLIANCES = {
  skyteam: ['DL', 'AF', 'KL', 'KE', 'AM', 'VS', 'AR', 'CI', 'MU', 'GA', 'KQ', 'ME', 'RO', 'SV',
    'SK', 'UX', 'VN', 'MF', '9E', 'LA', 'WS'], // LA, WS: Delta partners
  star: ['UA', 'AC', 'LH', 'LX', 'OS', 'SN', 'NH', 'SQ', 'TK', 'TP', 'NZ', 'CM', 'AV', 'LO', 'OZ',
    'ET', 'SA', 'MS', 'A3', 'OU', 'CA', 'AI', 'TG', 'BR', 'ZH', 'EN'],
  oneworld: ['AA', 'BA', 'IB', 'QR', 'QF', 'CX', 'JL', 'AS', 'AY', 'MH', 'RJ', 'UL', 'AT', 'FJ',
    'WY', 'HA', 'QX', 'MQ', 'OH', 'PT'],
};
const ALLIANCE_OF = {};
for (const [name, codes] of Object.entries(ALLIANCES)) for (const c of codes) ALLIANCE_OF[c] = name;

// AirLabs entries that haven't been refreshed recently are often flights the
// airline has retimed or dropped.
const isStale = (leg, maxAgeDays) =>
  maxAgeDays > 0 && leg.updated != null && Date.now() - leg.updated > maxAgeDays * 86400000;

function canConnect(a, b, mode) {
  if (mode === 'any') return true;
  if (a.carriers.some(c => b.carriers.includes(c))) return true;
  if (mode !== 'alliance') return false;
  const al = new Set(a.carriers.map(c => ALLIANCE_OF[c]).filter(Boolean));
  return b.carriers.some(c => al.has(ALLIANCE_OF[c]));
}

function toMin(t) {
  const m = /(\d{1,2}):(\d{2})/.exec(t || '');
  return m ? Number(m[1]) * 60 + Number(m[2]) : null;
}

function hhmm(min) {
  const m = ((min % 1440) + 1440) % 1440;
  return `${String(Math.floor(m / 60)).padStart(2, '0')}:${String(m % 60).padStart(2, '0')}`;
}

// An airport's offset from UTC in minutes, from a local and a UTC clock time ("16:00", "02:00"). Only the times of
// day are known, so -10 and +14 look alike: the window (-660, 780] picks Hawaii (-10) and New Zealand's summer +13
// (Dec 2026: the old window (-720, 840] made Honolulu departures after 2 PM +14 and Auckland mornings -11, a day off
// in absolute time). Only Kiritimati (+14) and American Samoa (-11) come out wrong, as in the app and website.
function utcOffset(local, utc) {
  const a = toMin(local);
  const b = toMin(utc);
  if (a == null || b == null) return null;
  let d = a - b;
  while (d > 780) d -= 1440;
  while (d <= -660) d += 1440;
  return d;
}

const firstOf = v => (Array.isArray(v) ? (v[0] ?? null) : (v ?? null));

function normalizeRoute(r) {
  if (!r || !r.dep_iata || !r.arr_iata) return null;
  const depMin = toMin(r.dep_time);
  const depOff = utcOffset(r.dep_time, r.dep_time_utc);
  let duration = Number(r.duration) || null;
  if (!duration) {
    const a = toMin(r.arr_time_utc);
    const b = toMin(r.dep_time_utc);
    if (a != null && b != null) duration = (((a - b) % 1440) + 1440) % 1440 || null;
  }
  if (depMin == null || depOff == null || !duration) return null;
  const flight = r._flight || r.flight_iata || r.flight_icao || `${r.airline_iata || ''}${r.flight_number || ''}`;
  return {
    id: `${flight}|${r.dep_iata}|${r.arr_iata}|${r.dep_time}`,
    flight,
    airline: r._airline || r.airline_iata || r.airline_icao || '',
    dep: r.dep_iata,
    arr: r.arr_iata,
    depIcao: r.dep_icao || null,
    arrIcao: r.arr_icao || null,
    depMin,
    depOff,
    arrOff: utcOffset(r.arr_time, r.arr_time_utc),
    duration,
    days: Array.isArray(r.days) ? r.days.map(d => String(d).slice(0, 3).toLowerCase()) : [],
    aircraft: r.aircraft_icao || null,
    depTerminal: firstOf(r.dep_terminals ?? r.dep_terminal),
    arrTerminal: firstOf(r.arr_terminals ?? r.arr_terminal),
    codeshareOf: r._flight ? (r._operatedBy || null) : (r.cs_flight_iata || null),
    updated: r.updated ? Date.parse(r.updated) || null : null,
    alsoSoldAs: r._also || [],
    carriers: r._carriers || [r.airline_iata, r.cs_airline_iata].filter(Boolean),
  };
}

/*
 * AirLabs keeps a flight's old timetable next to its new one after a season change (DL2957 ATL-YYZ: 08:05 in the
 * summer, 08:55 now), and both look valid on a weekly pattern. A flight number can only leave once a day on one
 * route, so when two patterns of the same flight share a day, the more recently updated one wins.
 */
function supersededIds(legs) {
  const groups = new Map();
  for (const l of legs) {
    const k = `${l.flight}|${l.dep}|${l.arr}`;
    if (!groups.has(k)) groups.set(k, []);
    groups.get(k).push(l);
  }
  const drop = new Set();
  const share = (a, b) => !a.days.length || !b.days.length || a.days.some(d => b.days.includes(d));
  for (const list of groups.values()) {
    if (list.length < 2) continue;
    for (const a of list) {
      for (const b of list) {
        if (a === b || a.id === b.id || !share(a, b)) continue;
        // a is older than b: drop a. Without dates on both, keep both (can't tell which is current).
        if (a.updated != null && b.updated != null && a.updated < b.updated) drop.add(a.id);
      }
    }
  }
  return drop;
}

/** Normalized legs from raw rows, without old timetables of the same flight. */
function currentLegs(rows) {
  const legs = dedupeRows(rows).map(normalizeRoute).filter(Boolean);
  const drop = supersededIds(legs);
  return drop.size ? legs.filter(l => !drop.has(l.id)) : legs;
}

function dayStart(iso) {
  const [y, m, d] = iso.split('-').map(Number);
  return Date.UTC(y, m - 1, d);
}

const dayDiff = (a, b) => Math.round((dayStart(b) - dayStart(a)) / DAY_MS);

// A route with no day list is treated as daily.
function operatesOn(leg, localDay) {
  return !leg.days.length || leg.days.includes(DAYS[new Date(localDay).getUTCDay()]);
}

function instanceOn(leg, localDay) {
  const depAbs = localDay + (leg.depMin - leg.depOff) * 60000;
  return { depAbs, arrAbs: depAbs + leg.duration * 60000 };
}

// Earliest operating instance departing within [earliest, latest].
function nextInstance(leg, earliest, latest) {
  let day = Math.floor((earliest + leg.depOff * 60000) / DAY_MS) * DAY_MS;
  for (let i = 0; i < 4; i++, day += DAY_MS) {
    if (!operatesOn(leg, day)) continue;
    const inst = instanceOn(leg, day);
    if (inst.depAbs < earliest) continue;
    return inst.depAbs <= latest ? inst : null;
  }
  return null;
}

function localParts(abs, off) {
  const iso = new Date(abs + (off ?? 0) * 60000).toISOString();
  return { date: iso.slice(0, 10), time: iso.slice(11, 16), utc: off == null };
}

function topAirports(rows, field, exclude, n) {
  const counts = new Map();
  for (const r of rows) {
    const a = r[field];
    if (!a || exclude.includes(a)) continue;
    counts.set(a, (counts.get(a) || 0) + 1);
  }
  return [...counts.entries()].sort((x, y) => y[1] - x[1]).slice(0, n).map(([a]) => a);
}

async function mapLimit(items, limit, fn) {
  let i = 0;
  const workers = Array.from({ length: Math.min(limit, items.length) }, async () => {
    while (i < items.length) {
      const idx = i++;
      await fn(items[idx]);
    }
  });
  await Promise.all(workers);
}

function formatItinerary(steps) {
  const legs = steps.map(({ leg, depAbs, arrAbs }) => {
    const d = localParts(depAbs, leg.depOff);
    const a = localParts(arrAbs, leg.arrOff);
    return {
      flight: leg.flight,
      airline: leg.airline,
      dep: leg.dep,
      arr: leg.arr,
      depIcao: leg.depIcao,
      arrIcao: leg.arrIcao,
      depDate: d.date,
      depTime: d.time,
      arrDate: a.date,
      arrTime: a.time,
      arrUtc: a.utc,
      depAbs,
      arrAbs,
      duration: leg.duration,
      aircraft: leg.aircraft,
      depTerminal: leg.depTerminal,
      arrTerminal: leg.arrTerminal,
      codeshareOf: leg.codeshareOf,
      alsoSoldAs: leg.alsoSoldAs,
      updated: leg.updated ? new Date(leg.updated).toISOString().slice(0, 10) : null,
    };
  });
  const layovers = steps.slice(1).map((s, i) => ({
    airport: s.leg.dep,
    minutes: Math.round((s.depAbs - steps[i].arrAbs) / 60000),
  }));
  const last = steps[steps.length - 1];
  return {
    id: steps.map(s => `${s.leg.flight}@${s.depAbs}`).join('-'),
    stops: steps.length - 1,
    totalMin: Math.round((last.arrAbs - steps[0].depAbs) / 60000),
    depAbs: steps[0].depAbs,
    airports: [steps[0].leg.dep, ...steps.map(s => s.leg.arr)],
    legs,
    layovers,
  };
}

/**
 * opts: { from, to, date, maxStops (0-3), maxHours, minConnect (min),
 *         maxLayover (h), breadth (hubs to explore), airline }
 * fetchRoutes(params) -> Promise<rows | { rows, complete }>
 */
async function findItineraries(opts, fetchRoutes) {
  const { from, to, date, maxStops, maxHours, minConnect, maxLayover, breadth, airline } = opts;
  const connect = opts.connect || 'any';
  const maxAgeDays = opts.maxAgeDays || 0;
  const notBefore = opts.notBefore || 0;
  const afterMin = opts.afterMin || 0; // first flight leaves at or after this local time of day
  const base = airline ? { airline_iata: airline } : {};
  const warnings = [];
  let truncated = false;
  const raw = [];

  const fetchR = async p => asResult(await fetchRoutes({ ...base, ...p }));
  const tryFetch = async p => {
    try {
      const r = await fetchR(p);
      raw.push(...r.rows);
      if (!r.complete) truncated = true;
      return r;
    } catch (e) {
      if (e.status === 401) throw e;
      warnings.push(`Skipped ${p.dep_iata || ''}-${p.arr_iata || ''}: ${e.message}`);
      return { rows: [], complete: false };
    }
  };

  // Nonstops: always ask for the exact pair so a big airport never hides them.
  raw.push(...(await fetchR({ dep_iata: from, arr_iata: to })).rows);

  if (maxStops >= 1) {
    // Start from the destination side; it is usually the smaller list.
    const inb = await fetchR({ arr_iata: to });
    raw.push(...inb.rows);
    let out = null;
    if (maxStops >= 2 || !inb.complete) {
      out = await fetchR({ dep_iata: from });
      raw.push(...out.rows);
    }
    // Fill first and last legs with exact-pair lookups whenever a full list
    // was too long to download completely.
    const jobs = [];
    if (!out || !out.complete) {
      for (const h of topAirports(inb.rows, 'dep_iata', [from, to], MAX_TARGETED)) jobs.push({ dep_iata: from, arr_iata: h });
    }
    if (!inb.complete && out) {
      for (const h of topAirports(out.rows, 'arr_iata', [from, to], MAX_TARGETED)) jobs.push({ dep_iata: h, arr_iata: to });
    }
    if (maxStops >= 2) {
      // Middle legs: expand from the busiest connecting airports on each end.
      const h1 = topAirports(out.rows, 'arr_iata', [from, to], breadth);
      const h2 = maxStops >= 3 ? topAirports(inb.rows, 'dep_iata', [from, to], breadth) : [];
      jobs.push(...h1.map(a => ({ dep_iata: a })), ...h2.map(a => ({ arr_iata: a })));
    }
    await mapLimit(jobs, 4, tryFetch);
  }

  const legs = new Map();
  const staleIds = new Set();
  for (const l of currentLegs(raw)) {
    if (isStale(l, maxAgeDays)) { staleIds.add(l.id); continue; }
    legs.set(l.id, l);
  }

  const byDep = new Map();
  for (const l of legs.values()) {
    if (!byDep.has(l.dep)) byDep.set(l.dep, []);
    byDep.get(l.dep).push(l);
  }

  // reach[k]: airports that can get to the destination in at most k flights.
  const reach = [new Set([to])];
  for (let k = 1; k <= maxStops; k++) {
    const s = new Set(reach[k - 1]);
    for (const l of legs.values()) if (reach[k - 1].has(l.arr)) s.add(l.dep);
    reach.push(s);
  }

  const day0 = dayStart(date);
  const maxTotal = maxHours * 3600000;
  const minConn = minConnect * 60000;
  const maxLay = maxLayover * 3600000;
  const results = [];

  // Pareto labels per airport: drop a partial trip if another one started
  // no earlier, got here no later, and used no more flights.
  const labels = new Map();
  const dominated = (ap, s, a, d) => (labels.get(ap) || []).some(x => x.s >= s && x.a <= a && x.d <= d);
  const addLabel = (ap, label) => {
    if (!labels.has(ap)) labels.set(ap, []);
    labels.get(ap).push(label);
  };

  let frontier = [];
  for (const l of byDep.get(from) || []) {
    if (!reach[maxStops].has(l.arr) || !operatesOn(l, day0)) continue;
    const inst = instanceOn(l, day0);
    if (inst.depAbs < notBefore || l.depMin < afterMin || inst.arrAbs - inst.depAbs > maxTotal) continue;
    const step = { leg: l, ...inst };
    if (l.arr === to) results.push([step]);
    else if (maxStops > 0) frontier.push({ steps: [step], visited: new Set([from, l.arr]) });
  }

  for (let depth = 1; depth <= maxStops && frontier.length; depth++) {
    const remaining = maxStops + 1 - depth; // flights still allowed
    frontier.sort((p, q) => {
      const ep = p.steps[p.steps.length - 1].arrAbs - p.steps[0].depAbs;
      const eq = q.steps[q.steps.length - 1].arrAbs - q.steps[0].depAbs;
      return ep - eq;
    });
    if (frontier.length > MAX_FRONTIER) {
      frontier = frontier.slice(0, MAX_FRONTIER);
      truncated = true;
    }
    const next = [];
    for (const p of frontier) {
      const last = p.steps[p.steps.length - 1];
      const start = p.steps[0].depAbs;
      const ap = last.leg.arr;
      if (dominated(ap, start, last.arrAbs, depth)) continue;
      addLabel(ap, { s: start, a: last.arrAbs, d: depth });
      for (const l of byDep.get(ap) || []) {
        if (p.visited.has(l.arr) || !reach[remaining - 1].has(l.arr)) continue;
        if (!canConnect(last.leg, l, connect)) continue;
        const inst = nextInstance(l, last.arrAbs + minConn, Math.min(last.arrAbs + maxLay, start + maxTotal));
        if (!inst || inst.arrAbs - start > maxTotal) continue;
        const steps = [...p.steps, { leg: l, ...inst }];
        if (l.arr === to) results.push(steps);
        else if (remaining > 1) next.push({ steps, visited: new Set([...p.visited, l.arr]) });
      }
    }
    frontier = next;
  }

  const byStops = new Map();
  // "Arriving by": the last flight lands at or before this local date and time at the To airport
  // ("YYYY-MM-DDTHH:MM"). Checked before the per-stop caps so earlier arrivals aren't cut off.
  const arriveBy = opts.arriveBy || '';
  for (const steps of results) {
    const it = formatItinerary(steps);
    if (arriveBy) {
      const last = it.legs[it.legs.length - 1];
      if (!last.arrUtc && last.arrDate && last.arrTime && `${last.arrDate}T${last.arrTime}` > arriveBy) continue;
    }
    if (!byStops.has(it.stops)) byStops.set(it.stops, []);
    byStops.get(it.stops).push(it);
  }
  const itineraries = [];
  for (const list of byStops.values()) {
    list.sort((a, b) => a.totalMin - b.totalMin || a.depAbs - b.depAbs);
    if (list.length > MAX_PER_STOP_COUNT) truncated = true;
    itineraries.push(...list.slice(0, MAX_PER_STOP_COUNT));
  }
  itineraries.sort((a, b) => a.totalMin - b.totalMin || a.depAbs - b.depAbs);
  return { itineraries, warnings, truncated, staleSkipped: staleIds.size };
}

function departuresForDay(rows, airport, date, airline = '', maxAgeDays = 0) {
  const day0 = dayStart(date);
  const seen = new Set();
  const out = [];
  let stale = 0;
  for (const l of currentLegs(rows)) {
    if (l.dep !== airport || seen.has(l.id) || !operatesOn(l, day0)) continue;
    seen.add(l.id);
    if (isStale(l, maxAgeDays)) { stale++; continue; }
    const inst = instanceOn(l, day0);
    const a = localParts(inst.arrAbs, l.arrOff);
    // Viewing one airline: show its own flight number, note who flies it.
    const sold = airline && l.airline !== airline ? l.alsoSoldAs.find(f => f.startsWith(airline)) : null;
    out.push({
      flight: sold || l.flight,
      airline: sold ? airline : l.airline,
      arr: l.arr,
      depMin: l.depMin,
      depOff: l.depOff,
      depTime: hhmm(l.depMin),
      depAbs: inst.depAbs,
      arrTime: a.time,
      arrDays: dayDiff(date, a.date),
      arrUtc: a.utc,
      duration: l.duration,
      aircraft: l.aircraft,
      depTerminal: l.depTerminal,
      codeshareOf: sold ? l.flight : null,
      alsoSoldAs: l.alsoSoldAs.filter(f => f !== sold),
    });
  }
  out.sort((x, y) => x.depMin - y.depMin || x.flight.localeCompare(y.flight));
  return { flights: out, stale };
}

/**
 * Flights arriving at `airport` on local `date` (they may have left the day before).
 */
function arrivalsForDay(rows, airport, date, airline = '', maxAgeDays = 0) {
  const seen = new Set();
  const out = [];
  let stale = 0;
  for (const l of currentLegs(rows)) {
    if (l.arr !== airport || seen.has(l.id)) continue;
    if (isStale(l, maxAgeDays)) { seen.add(l.id); stale++; continue; }
    for (const back of [0, 1]) {
      const day0 = dayStart(date) - back * DAY_MS;
      if (!operatesOn(l, day0)) continue;
      const inst = instanceOn(l, day0);
      const a = localParts(inst.arrAbs, l.arrOff);
      if (a.date !== date) continue;
      seen.add(l.id);
      const d = localParts(inst.depAbs, l.depOff);
      const sold = airline && l.airline !== airline ? l.alsoSoldAs.find(f => f.startsWith(airline)) : null;
      out.push({
        flight: sold || l.flight,
        airline: sold ? airline : l.airline,
        dep: l.dep,
        depTime: d.time,
        depDate: d.date,
        depAbs: inst.depAbs,
        arrTime: a.time,
        arrMin: Number(a.time.slice(0, 2)) * 60 + Number(a.time.slice(3, 5)),
        arrAbs: inst.arrAbs,
        arrUtc: a.utc,
        depDays: dayDiff(d.date, date),
        duration: l.duration,
        aircraft: l.aircraft,
        arrTerminal: l.arrTerminal,
        codeshareOf: sold ? l.flight : null,
        alsoSoldAs: l.alsoSoldAs.filter(f => f !== sold),
      });
      break;
    }
  }
  out.sort((x, y) => x.arrMin - y.arrMin || x.flight.localeCompare(y.flight));
  return { flights: out, stale };
}

module.exports = {
  findItineraries, departuresForDay, arrivalsForDay, localParts, dayStart, dayDiff,
  normalizeRoute, operatesOn, instanceOn, hhmm, isStale, DAYS, utcOffset,
};
