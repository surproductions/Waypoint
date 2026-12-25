'use strict';
/*
 * Waypoint connector for Claude (Model Context Protocol, Streamable HTTP).
 * Add it in Claude under Settings → Connectors → Add custom connector with
 * the URL https://YOUR-APP.onrender.com/mcp/YOUR_MCP_SECRET
 *
 * Tools call Waypoint's own API on this server, using the API keys set as
 * Render environment variables, so Claude gets the same checked data as the
 * app: schedules corrected against the airline's dated schedule, standby
 * estimates, live status, lounges and prices.
 */
const { McpServer } = require('@modelcontextprotocol/sdk/server/mcp.js');
const { StreamableHTTPServerTransport } = require('@modelcontextprotocol/sdk/server/streamableHttp.js');
const { z } = require('zod');
const keys = require('./keys');
const path = require('path');
const odds = require('./odds');
const places = require('./places');

const lounges = require(path.join(__dirname, '..', 'public', 'lounges.json'));
const dayName = require('./day');
const today = () => new Date().toISOString().slice(0, 10);
const fmtDur = require('./span');
const json = obj => ({ content: [{ type: 'text', text: JSON.stringify(obj, (k, v) => (v === null ? undefined : v), 1) }] });
const fail = msg => ({ content: [{ type: 'text', text: msg }], isError: true });
const READ = { readOnlyHint: true, openWorldHint: true };

const IATA = z.string().trim().length(3).transform(s => s.toUpperCase()).describe('3-letter IATA airport code, e.g. ATL');
// A real day: JavaScript would read 2026-02-30 as March 2 and answer for the wrong day.
const DATE = z.string().trim().regex(/^\d{4}-\d{2}-\d{2}$/, 'Use YYYY-MM-DD')
  .refine(s => !Number.isNaN(Date.parse(s)) && new Date(s + 'T00:00:00Z').toISOString().slice(0, 10) === s, 'Not a real date on the calendar')
  .describe('Local date, YYYY-MM-DD');
const AIRLINE = z.string().trim().length(2).transform(s => s.toUpperCase()).describe('2-character IATA airline code, e.g. DL');

function makeInternal(port, token) {
  return async (p, params = {}) => {
    const qs = new URLSearchParams(Object.entries(params).filter(([, v]) => v !== '' && v != null));
    const res = await fetch(`http://127.0.0.1:${port}${p}?${qs}`, { headers: { 'X-Internal': token || '' } });
    const d = await res.json().catch(() => ({}));
    if (!res.ok) throw new Error(d.error || `HTTP ${res.status}`);
    return d;
  };
}

// Turn one search result into a compact, decision-ready list.
function summarize(data, fares, wx, limit) {
  const its = data.itineraries || [];
  const freq = (dep, arr) => new Set(its.filter(o => o.stops === 0 && o.legs[0].dep === dep && o.legs[0].arr === arr)
    .map(o => o.legs[0].flight)).size || null;
  return its.slice(0, limit).map(it => {
    const first = it.legs[0];
    const exact = fares?.byFlight?.[first.flight];
    const price = exact ? { usd: exact.price, exact: true }
      : fares?.byAirlineStops?.[`${first.airline}|${it.stops}`] ? { usd: fares.byAirlineStops[`${first.airline}|${it.stops}`], exact: false } : null;
    const ratio = exact && fares?.cheapest?.price ? exact.price / fares.cheapest.price : null;
    const legOdds = it.legs.map((l, i) => odds.legOdds(l, { freq: freq(l.dep, l.arr), fareRatio: i === 0 ? ratio : null }));
    const worst = legOdds.reduce((a, b) => (b.score > a.score ? b : a));
    const later = its.filter(o => (o.dest || '') === (it.dest || '') && o.depAbs > it.depAbs).length;
    return {
      to: it.legs[it.legs.length - 1].arr,
      departs: `${first.depDate} ${first.depTime}`,
      arrives: `${it.legs[it.legs.length - 1].arrDate} ${it.legs[it.legs.length - 1].arrTime}`,
      total: fmtDur(it.totalMin),
      stops: it.stops,
      flights: it.legs.map(l => ({
        flight: l.flight,
        route: `${l.dep} ${l.depTime} → ${l.arr} ${l.arrTime}`,
        aircraft: l.aircraft || undefined,
        operatedAs: l.codeshareOf || undefined,
        scheduleCheck: l.verified === 'corrected' ? `corrected from ${l.airlabsDep}` : l.verified === 'match' ? 'matches airline schedule' : undefined,
      })),
      connections: it.layovers.map((c, i) => {
        const leg = it.legs[i];
        const r = wx && leg.arrIcao ? wx[`${leg.arrIcao}@${Math.round(leg.arrAbs / 3600e3) * 3600e3}`] : null;
        return { airport: c.airport, time: fmtDur(c.minutes), weather: r && r.level > 0 ? r.reasons.join(', ') : undefined };
      }),
      standby: { estimate: odds.LEVEL_LABEL[worst.level], why: worst.reasons.map(r => r.text) },
      laterOptionsSameDay: later,
      price,
    };
  });
}

function buildServer({ internal }) {
  const server = new McpServer(
    { name: 'waypoint', version: '1.0.0' },
    {
      instructions: [
        'Waypoint helps an airline employee plan standby (non-rev) travel.',
        'Use these tools for flight schedules and status instead of web search: route results are checked',
        "against the airline's dated schedule. Standby estimates are heuristics from season, day, time, plane",
        'size and fares, not real loads; real loads are only in the airline\'s own employee travel site.',
        'For standby, favor early flights, more later options the same day, Light estimates and short',
        'connections with spare time, and always suggest backups. Times are local to each airport.',
      ].join(' '),
    },
  );

  server.registerTool('search_routes', {
    title: 'Search routes',
    description: 'Find nonstop and connecting flights between two airports on a date (optionally round trip), '
      + 'with standby estimates, later same-day options, connection weather and starting prices. '
      + "Results are checked against the airline's actual schedule for that date when possible.",
    inputSchema: {
      from: IATA, to: IATA, date: DATE,
      return_date: DATE.optional().describe('Return date for a round trip'),
      max_stops: z.number().int().min(0).max(3).default(1).describe('0 = nonstop only; 2+ uses more API requests'),
      airline: AIRLINE.optional().describe('Only flights sold by this airline, e.g. DL'),
      connections: z.enum(['any', 'alliance', 'airline']).default('any').describe('Which airlines may be mixed on connecting trips'),
      depart_after: z.string().regex(/^\d{2}:\d{2}$/).optional().describe('Local HH:MM'),
      depart_before: z.string().regex(/^\d{2}:\d{2}$/).optional().describe('Local HH:MM'),
      include_nearby: z.boolean().default(false).describe('Also search up to 2 airports near the destination'),
      limit: z.number().int().min(1).max(30).default(12),
    },
    annotations: READ,
  }, async a => {
    try {
      const base = {
        maxStops: a.max_stops, airline: a.airline || '', connect: a.connections, maxHours: 48,
        minConnect: 45, maxLayover: 12, breadth: 12, maxAgeDays: 60, verify: '1',
      };
      const run = async (from, to, date) => {
        const d = await internal('/api/search', { ...base, from, to, date, hideDeparted: date === today() ? '1' : '0' });
        d.itineraries = d.itineraries.map(it => ({ ...it, dest: to })).filter(it => {
          const t = it.legs[0].depTime;
          return (!a.depart_after || t >= a.depart_after) && (!a.depart_before || t <= a.depart_before);
        });
        return d;
      };
      const dests = [a.to];
      if (a.include_nearby) places.nearby(a.to, 150, 2).forEach(n => dests.push(n.code));
      const outs = await Promise.all(dests.map(d => run(a.from, d, a.date).catch(e => ({ error: e.message, itineraries: [] }))));
      const merged = { itineraries: outs.flatMap(o => o.itineraries).sort((x, y) => x.depAbs - y.depAbs) };
      const back = a.return_date ? await run(a.to, a.from, a.return_date).catch(e => ({ error: e.message, itineraries: [] })) : null;
      let fares = null;
      if (keys.get('tp')) {
        fares = await internal('/api/fares', { from: a.from, to: a.to, date: a.date, ret: a.return_date || '' }).catch(() => null);
      }
      const layovers = merged.itineraries.slice(0, a.limit).flatMap(it => it.legs.slice(0, -1))
        .filter(l => l.arrIcao && l.arrAbs).map(l => `${l.arrIcao}@${Math.round(l.arrAbs / 3600e3) * 3600e3}`);
      const wx = layovers.length ? await internal('/api/wxrisk', { at: [...new Set(layovers)].join(',') }).catch(() => null) : null;
      const outlook = odds.dateScore(a.date);
      return json({
        outbound: {
          route: `${a.from} → ${dests.join('/')}`, date: `${dayName(a.date)} (${a.date})`,
          found: merged.itineraries.length,
          dayOutlook: { estimate: odds.LEVEL_LABEL[odds.level(outlook.score)], why: outlook.reasons.map(r => r.text) },
          easierNearbyDates: odds.betterDays(a.date).map(b => `${dayName(b.date)} (${odds.LEVEL_LABEL[b.level]})`),
          options: summarize(merged, a.return_date ? null : fares, wx, a.limit),
          errors: outs.filter(o => o.error).map(o => o.error),
        },
        return: back ? {
          route: `${a.to} → ${a.from}`, date: `${dayName(a.return_date)} (${a.return_date})`,
          found: back.itineraries.length, options: summarize(back, null, null, a.limit), error: back.error,
        } : undefined,
        prices: fares && fares.cheapest ? {
          note: 'Starting prices from recent Aviasales searches; may be a day or two old.',
          type: fares.roundTrip ? 'round trip' : 'one way',
          cheapest: fares.cheapest.price, cheapestNonstop: fares.cheapestNonstop?.price, byAirline: fares.byAirline,
        } : undefined,
        links: {
          googleFlights: `https://www.google.com/travel/flights?q=${encodeURIComponent(`Flights from ${a.from} to ${a.to} on ${a.date} one way`)}`,
          travelNet: 'https://travelnet.delta.com/user',
        },
      });
    } catch (e) {
      return fail(`Search failed: ${e.message}`);
    }
  });

  server.registerTool('airport_departures', {
    title: 'Airport departures',
    description: 'All departures from an airport on a date, optionally one airline and a local time window, '
      + 'with live status on the current day and a count of flights per destination.',
    inputSchema: {
      airport: IATA, date: DATE, airline: AIRLINE.optional(),
      after: z.string().regex(/^\d{2}:\d{2}$/).optional(), before: z.string().regex(/^\d{2}:\d{2}$/).optional(),
      destination: IATA.optional().describe('Only flights to this airport'),
    },
    annotations: READ,
  }, async a => {
    try {
      const d = await internal('/api/departures', {
        airport: a.airport, date: a.date, airline: a.airline || '', after: a.after || '', before: a.before || '', maxAgeDays: 60,
      });
      let flights = d.flights;
      if (a.destination) flights = flights.filter(f => f.arr === a.destination);
      const byDest = {};
      flights.forEach(f => { byDest[f.arr] = (byDest[f.arr] || 0) + 1; });
      return json({
        airport: a.airport, date: a.date, source: d.provider,
        warning: d.freeCap ? 'Incomplete: the AirLabs free plan returned only 50 flights. Set AERODATABOX_KEY for full boards.' : undefined,
        total: flights.length,
        flightsPerDestination: Object.fromEntries(Object.entries(byDest).sort((x, y) => y[1] - x[1])),
        flights: flights.slice(0, 150).map(f => ({
          time: f.depTime, flight: f.flight, to: f.arr, arrives: f.arrTime, aircraft: f.aircraft || undefined,
          status: f.live?.status && f.live.status !== 'scheduled' ? f.live.status : undefined,
          delayMin: f.live?.delayed || undefined, gate: f.live?.gate || undefined,
          standby: odds.LEVEL_LABEL[odds.legOdds({ depDate: a.date, depTime: f.depTime, aircraft: f.aircraft }, { freq: byDest[f.arr] }).level],
        })),
        truncated: flights.length > 150 || undefined,
      });
    } catch (e) {
      return fail(`Departures failed: ${e.message}`);
    }
  });

  server.registerTool('flight_details', {
    title: 'Flight details',
    description: 'One flight on a date: schedule check, live status, gates, delay, aircraft and tail, typical cabin '
      + "layout and seats, where the incoming plane is, weather at both airports, and Priority Pass lounges.",
    inputSchema: {
      flight: z.string().trim().regex(/^[A-Za-z0-9]{2}\s?\d{1,4}[A-Za-z]?$/).describe('Flight number, e.g. DL2235'),
      date: DATE,
    },
    annotations: READ,
  }, async a => {
    try {
      const d = await internal('/api/flight', { flight: a.flight.replace(/\s+/g, '').toUpperCase(), date: a.date });
      if (!d.legs?.length) return json({ flight: d.flight, date: a.date, message: d.message });
      return json({
        flight: d.flight, date: a.date,
        airlineScheduleCheck: d.adbCheck ? (d.adbCheck.found === false ? 'NOT on the airline schedule for this date' : d.adbCheck.error || 'checked') : 'not checked (no AeroDataBox key)',
        runsOn: d.runDays,
        legs: d.legs.map(e => ({
          route: `${e.dep} → ${e.arr}`,
          airlineSchedule: e.airlineSchedule ? `${e.airlineSchedule.schedDep} → ${e.airlineSchedule.schedArr}` : undefined,
          weeklyPatternSchedule: `${e.times.schedDep?.time} → ${e.times.schedArr?.time}`,
          scheduleNote: e.airlineSchedule && e.airlineSchedule.schedDep !== e.times.schedDep?.time
            ? "The weekly pattern is out of date; use airlineSchedule (the airline's schedule for this date)." : undefined,
          status: e.status || 'scheduled',
          estimated: e.times.estDep?.time || undefined, actual: e.times.actDep?.time || undefined,
          delayMin: e.times.depDelay || undefined,
          gates: e.gates,
          aircraft: e.aircraft,
          cabin: e.cabin ? { seats: Object.fromEntries(e.cabin.classes.map(c => [c.name, c.seats])), total: e.cabin.total, note: e.cabin.checked ? 'confirmed layout for this type' : 'typical layout; can vary by plane' } : undefined,
          incomingPlane: e.inbound || undefined,
          inFlight: e.position || undefined,
          standby: (() => {
            const o = odds.legOdds({ depDate: e.times.schedDep?.date || a.date, depTime: e.airlineSchedule?.schedDep || e.times.schedDep?.time, aircraft: e.aircraft.type });
            return { estimate: odds.LEVEL_LABEL[o.level], why: o.reasons.map(r => r.text) };
          })(),
          weather: {
            [e.dep]: e.weather?.dep?.now ? { category: e.weather.dep.now.category, tempF: e.weather.dep.now.tempF, windKt: e.weather.dep.now.windKt, wx: e.weather.dep.now.wx, forecastAtDeparture: e.weather.dep.forecast } : undefined,
            [e.arr]: e.weather?.arr?.now ? { category: e.weather.arr.now.category, tempF: e.weather.arr.now.tempF, windKt: e.weather.arr.now.windKt, wx: e.weather.arr.now.wx, forecastAtArrival: e.weather.arr.forecast } : undefined,
          },
          lounges: { [e.dep]: loungeList(e.dep), [e.arr]: loungeList(e.arr) },
        })),
      });
    } catch (e) {
      return fail(`Flight lookup failed: ${e.message}`);
    }
  });

  function loungeList(code) {
    const list = lounges.airports[code];
    if (!list) return 'No Priority Pass lounges listed for this airport (the list covers US locations).';
    return list.map(l => `${l.name} — ${l.where}${l.hours ? `, ${l.hours}` : ''}${l.note ? ` (${l.note})` : ''}${l.type !== 'lounge' ? ' [not a lounge; not included with Amex/Venture X Priority Pass]' : ''}`);
  }

  server.registerTool('standby_outlook', {
    title: 'Standby outlook for dates',
    description: 'How busy a date usually is for standby travel (season, day of week, US holidays), with easier nearby dates. '
      + 'An estimate, not load data.',
    inputSchema: { date: DATE, span_days: z.number().int().min(1).max(14).default(3) },
    annotations: { readOnlyHint: true },
  }, async a => {
    const s = odds.dateScore(a.date);
    return json({
      date: `${dayName(a.date)} (${a.date})`,
      estimate: odds.LEVEL_LABEL[odds.level(s.score)],
      why: s.reasons.map(r => r.text),
      easierNearby: odds.betterDays(a.date, a.span_days).map(b => `${dayName(b.date)} (${odds.LEVEL_LABEL[b.level]})`),
    });
  });

  server.registerTool('airport_info', {
    title: 'Airport info, nearby airports and lounges',
    description: 'Airport name and city, other airports with airline service nearby, and Priority Pass lounges.',
    inputSchema: { airport: IATA, nearby_miles: z.number().int().min(25).max(400).default(150) },
    annotations: { readOnlyHint: true },
  }, async a => {
    const info = places.info(a.airport);
    if (!info) return fail(`Unknown airport ${a.airport}.`);
    return json({
      airport: `${info.name}, ${info.city}`, timeZone: info.tz,
      nearby: places.nearby(a.airport, a.nearby_miles, 4).map(n => `${n.code} ${n.city} (${n.miles} mi)`),
      priorityPassLounges: loungeList(a.airport),
    });
  });

  server.registerTool('trip_links', {
    title: 'Booking and ground links',
    description: 'Links for a destination: hotels and car rental sorted cheapest first, ID90 Travel, rides from the airport, '
      + 'Google Flights fares and the airline\'s employee travel site for loads.',
    inputSchema: { from: IATA.optional(), to: IATA, arrive_date: DATE, nights: z.number().int().min(1).max(30).default(2) },
    annotations: { readOnlyHint: true },
  }, async a => {
    const ap = places.info(a.to);
    const d = new Date(a.arrive_date + 'T12:00:00Z');
    d.setUTCDate(d.getUTCDate() + a.nights);
    const out = d.toISOString().slice(0, 10);
    return json({
      hotelsCheapestFirst: `https://www.booking.com/searchresults.html?${new URLSearchParams({ ss: ap?.city || a.to, checkin: a.arrive_date, checkout: out, group_adults: '1', order: 'price' })}`,
      carsCheapestFirst: `https://www.kayak.com/cars/${a.to}/${a.arrive_date}/${out}?sort=price_a`,
      id90Travel: 'https://www.id90travel.com/',
      uber: ap ? `https://m.uber.com/ul/?${new URLSearchParams({ action: 'setPickup', 'pickup[latitude]': ap.lat, 'pickup[longitude]': ap.lon, 'pickup[nickname]': `${a.to} airport` })}` : undefined,
      googleFlights: a.from ? `https://www.google.com/travel/flights?q=${encodeURIComponent(`Flights from ${a.from} to ${a.to} on ${a.arrive_date}`)}` : undefined,
      travelNet: 'https://travelnet.delta.com/user',
    });
  });

  return server;
}

function mount(app, { port, internalToken }) {
  const secret = (process.env.MCP_SECRET || '').trim();
  const internal = makeInternal(port, internalToken);
  app.all('/mcp/:secret', async (req, res) => {
    if (!secret || req.params.secret !== secret) return res.status(404).json({ error: 'Not found' });
    if (req.method !== 'POST') {
      return res.status(405).json({ jsonrpc: '2.0', error: { code: -32000, message: 'Method not allowed' }, id: null });
    }
    try {
      // Stateless: a fresh server and transport per request.
      const server = buildServer({ internal });
      const transport = new StreamableHTTPServerTransport({ sessionIdGenerator: undefined, enableJsonResponse: true });
      res.on('close', () => { transport.close(); server.close(); });
      await server.connect(transport);
      await transport.handleRequest(req, res, req.body);
    } catch (e) {
      console.error('MCP error', e);
      if (!res.headersSent) res.status(500).json({ jsonrpc: '2.0', error: { code: -32603, message: 'Internal error' }, id: null });
    }
  });
  return Boolean(secret);
}

module.exports = { mount };
