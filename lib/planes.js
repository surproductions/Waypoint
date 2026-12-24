'use strict';
/*
 * Which plane flies a flight, about how many seats it has, and whether the airline changed it. A smaller plane is the
 * quickest way for open seats to disappear (a 737-900 has about 180 seats, an A319 about 132), so a swap is worth an
 * alert. Only what the live services say about that dated flight counts: the weekly timetable's plane is often wrong,
 * and two services can name one plane differently, so a flight's plane is only ever compared with what the same
 * service said before. Remembered until two days after the flight (Upstash plane:<flight>:<date>:<dep>).
 */
const store = require('./store');
const cabins = require('./cabins.json');

// Typical seats where lib/cabins.json has no full layout for the airline: always shown as "about".
const TYPICAL = {
  A319: 128, A19N: 130, A320: 150, A20N: 156, A321: 190, A21N: 194, A332: 235, A333: 285, A338: 260, A339: 281, A359: 305, A35K: 350, A388: 500,
  B712: 110, B737: 135, B738: 165, B739: 179, B38M: 170, B39M: 178, B3XM: 190, B752: 190, B753: 234, B763: 215, B764: 238,
  B772: 280, B77L: 285, B773: 350, B77W: 345, B788: 245, B789: 285, B78X: 315, B744: 370, B748: 365,
  BCS1: 109, BCS3: 135, E145: 50, E170: 69, E75L: 76, E75S: 76, E190: 99, E195: 118, E290: 105, E295: 140, CRJ2: 50, CRJ7: 69, CRJ9: 76, CRJX: 100,
  DH8D: 76, AT72: 70, AT76: 70, AT75: 70,
};
const NAMES = {
  A19N: 'Airbus A319neo', A338: 'Airbus A330-800neo', A388: 'Airbus A380', B737: 'Boeing 737-700', B773: 'Boeing 777-300', B77L: 'Boeing 777-200LR',
  B744: 'Boeing 747-400', B748: 'Boeing 747-8', E195: 'Embraer 195', E295: 'Embraer E195-E2', CRJ2: 'Bombardier CRJ200', CRJX: 'Bombardier CRJ1000',
  DH8D: 'Dash 8-400', AT72: 'ATR 72', AT75: 'ATR 72', AT76: 'ATR 72', ...cabins.aircraftNames,
};
// Services write planes as codes ("B739") or as names ("Boeing 737-900", "Airbus A321 NEO"): one code for both.
const FROM_NAME = [
  [/717/, 'B712'], [/737[ -]*max[ -]*10/i, 'B3XM'], [/737[ -]*max[ -]*9/i, 'B39M'], [/737[ -]*max/i, 'B38M'], [/737[ -]*9/, 'B739'], [/737[ -]*8/, 'B738'], [/737[ -]*7/, 'B737'],
  [/757[ -]*3/, 'B753'], [/757/, 'B752'], [/767[ -]*4/, 'B764'], [/767/, 'B763'], [/777[ -]*300[ -]*er/i, 'B77W'], [/777[ -]*3/, 'B773'], [/777[ -]*200[ -]*lr/i, 'B77L'], [/777/, 'B772'],
  [/787[ -]*10/, 'B78X'], [/787[ -]*9/, 'B789'], [/787/, 'B788'], [/747[ -]*8/, 'B748'], [/747/, 'B744'],
  [/a?220[ -]*1|cs100/i, 'BCS1'], [/a?220|cs300/i, 'BCS3'],
  [/a319.*neo/i, 'A19N'], [/a319/i, 'A319'], [/a320.*neo/i, 'A20N'], [/a320/i, 'A320'], [/a321.*(neo|lr)/i, 'A21N'], [/a321/i, 'A321'],
  [/a330.*(neo|[ -]900)/i, 'A339'], [/a330[ -]*8/i, 'A338'], [/a330[ -]*3/i, 'A333'], [/a330/i, 'A332'], [/a350[ -]*10/i, 'A35K'], [/a350/i, 'A359'], [/a380/i, 'A388'],
  [/(e|embraer|erj)[ -]*195.*e2/i, 'E295'], [/(e|embraer|erj)[ -]*190.*e2/i, 'E290'], [/(e|embraer|erj)[ -]*195/i, 'E195'], [/(e|embraer|erj)[ -]*190/i, 'E190'],
  [/(e|embraer|erj)[ -]*175/i, 'E75L'], [/(e|embraer|erj)[ -]*170/i, 'E170'], [/(e|embraer|erj)[ -]*14[05]/i, 'E145'],
  [/crj[ -]*(1000|10|x)/i, 'CRJX'], [/crj[ -]*9|regional jet[ -]*9/i, 'CRJ9'], [/crj[ -]*7|regional jet[ -]*7/i, 'CRJ7'], [/crj[ -]*[12]/i, 'CRJ2'], [/dash[ -]*8|q400|dhc/i, 'DH8D'], [/atr[ -]*7/i, 'AT76'],
];
function codeOf(plane) {
  const s = String(plane || '').trim();
  if (/^[A-Z][A-Z0-9]{2,3}$/.test(s)) return s;
  return (FROM_NAME.find(([re]) => re.test(s)) || [])[1] || null;
}
const nameOf = code => NAMES[code] || null;
// Seats of the airline's own layout when every cabin's count is known, else the usual count for that plane.
function seatsOf(airline, code) {
  const t = cabins.airlines?.[cabins.aliases?.[airline] || airline]?.types?.[code];
  const known = t && Object.entries(t).filter(([k]) => cabins.airlines[cabins.aliases?.[airline] || airline].classes.includes(k)).map(([, v]) => v);
  if (known && known.length && known.every(v => typeof v === 'number')) return known.reduce((a, b) => a + b, 0);
  return TYPICAL[code] || null;
}
// A swap worth telling: at least 10 seats and 7% different (an A320 for an A320neo isn't).
const differs = (a, b) => Boolean(a && b) && Math.abs(a - b) >= 10 && Math.abs(a - b) / Math.max(a, b) >= 0.07;
// "The plane" as one record: { src, type, name, seats }, or null when the service didn't say.
function plane(airline, src, given) {
  const type = codeOf(given);
  return type && nameOf(type) ? { src, type, name: nameOf(type), seats: seatsOf(airline, type) } : null;
}
const an = name => (/^[AEIOU]/i.test(name) ? 'an' : 'a');
// "Smaller plane: an Airbus A319 with about 132 seats, not a Boeing 737-900ER with about 180"
function swapText(from, to) {
  return `${to.seats < from.seats ? 'Smaller' : 'Bigger'} plane: ${an(to.name)} ${to.name} with about ${to.seats} seats, not ${an(from.name)} ${from.name} with about ${from.seats}`;
}

const memo = new Map(); // key -> { exp, v: { first: { [src]: plane }, now: { [src]: plane }, swap } }
const DAY = 864e5;
// Remembers the plane a service gives for this flight; → { from, to } once it has changed for one with clearly more or
// fewer seats (and stays so until it changes back), else null.
async function note(flight, date, dep, p) {
  if (!p || !p.seats) return null;
  const key = `plane:${flight}:${date}:${dep}`;
  const now = Date.now();
  if (memo.size > 400) for (const [k, m] of memo) if (m.exp < now) memo.delete(k);
  let m = memo.get(key);
  if (!m || m.exp < now) {
    // A failed read isn't "no plane yet": saving today's plane as the first one would hide a swap for good.
    let v;
    try { v = await store.need(key); } catch { return null; }
    m = { exp: now + 6 * 3600e3, v: v || {} };
    memo.set(key, m);
  }
  const first = m.v[p.src];
  if (!first) {
    m.v = { ...m.v, [p.src]: { type: p.type, name: p.name, seats: p.seats } };
    const ttl = Math.ceil((Math.max(now, Date.parse(`${date}T12:00:00Z`)) + 2 * DAY - now) / 1000);
    await store.set(key, m.v, ttl).catch(() => {});
    return null;
  }
  return first.type !== p.type && differs(first.seats, p.seats) ? { from: first, to: { type: p.type, name: p.name, seats: p.seats } } : null;
}

module.exports = { codeOf, nameOf, seatsOf, plane, differs, swapText, note };
