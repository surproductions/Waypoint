'use strict';
/*
 * The FAA's public list of delays at US airports (nasstatus.faa.gov, free, no key): ground stops, ground delay
 * programs, departure and arrival delays, closures. It says why flights wait before the airline does.
 * One copy serves everyone: asked at most every 5 minutes, and only when somebody's flight leaves soon (server.js).
 * Nothing about people or their flights is sent. When the FAA doesn't answer, the last copy counts for 30 minutes,
 * then nothing is said. Read by its section names and <ARPT> codes, so a renamed wrapper around them does no harm.
 */
const FEED = 'https://nasstatus.faa.gov/api/airport-status-information';
const FRESH = 5 * 60e3, OLD = 30 * 60e3, AGAIN = 60e3;

let copy = { at: 0, map: {} };
let tried = 0;
let busy = null;

const plain = s => String(s || '').replace(/<!\[CDATA\[|\]\]>/g, '').replace(/<[^>]*>/g, ' ')
  .replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#39;|&apos;/g, "'").replace(/&amp;/g, '&').replace(/\s+/g, ' ').trim();
const tag = (s, name) => plain((new RegExp(`<${name}\\b[^>]*>([\\s\\S]*?)</${name}\\s*>`, 'i').exec(s) || [])[1]);
// "1 hour and 4 minutes" → 64
function minutes(text) {
  const h = /(\d+)\s*h/i.exec(text), m = /(\d+)\s*m/i.exec(text);
  return h || m ? (h ? Number(h[1]) * 60 : 0) + (m ? Number(m[1]) : 0) : null;
}
// The FAA's shorthand ("WX:Low Ceilings", "VOL:Multi-taxi", "TM Initiatives:MIT:VOL") in everyday words, to follow
// "because of"; '' when it says nothing useful.
const WORDS = [
  [/thunder|tstm|convective/i, 'thunderstorms'], [/hurricane|tropical/i, 'a tropical storm'], [/ceil/i, 'low clouds'],
  [/fog/i, 'fog'], [/visib|low vis/i, 'low visibility'], [/snow/i, 'snow'], [/\bic(e|ing)\b|deic|freez/i, 'ice'], [/wind/i, 'strong wind'],
  [/rain/i, 'rain'], [/staff/i, 'too few air traffic controllers'], [/equip|outage|radar|\bcomm/i, 'an equipment problem'],
  [/rwy|runway|construct|airfield/i, 'runway work'], [/secur/i, 'a security matter'], [/\bvol|demand|multi-?taxi|traffic/i, 'heavy traffic'],
  [/\bwx\b|weather/i, 'the weather'],
];
const because = text => (WORDS.find(([re]) => re.test(text)) || [])[1] || '';

// "4:00 pm CDT" → the next moment it is that time there (ms), or null.
const ZONES = { EST: -300, EDT: -240, CST: -360, CDT: -300, MST: -420, MDT: -360, PST: -480, PDT: -420, AKST: -540, AKDT: -480, HST: -600, AST: -240, ADT: -180, UTC: 0, GMT: 0, Z: 0 };
function clockMs(text, now) {
  const m = /(\d{1,2}):?(\d{2})\s*(am|pm)?\s*([A-Z]{1,4})\b/i.exec(text || '');
  const zone = m && ZONES[m[4].toUpperCase()];
  if (!m || zone === undefined) return null;
  const h = m[3] ? (Number(m[1]) % 12) + (/pm/i.test(m[3]) ? 12 : 0) : Number(m[1]);
  const day = 864e5, there = now + zone * 60e3;
  let at = Math.floor(there / day) * day + (h * 60 + Number(m[2])) * 60e3 - zone * 60e3;
  if (at < now - 2 * 3600e3) at += day;
  return at;
}
// A closure notice counts only when the whole airport is closed: "!LAX … AD AP CLSD TO NON SKED TRANSIENT GA ACFT" is
// about private planes. 2612220700-2612241415 = from–to in UTC; "DLY 0700-1415" = only between those hours each day.
function closure(text) {
  if (!/\bAP CLSD\b/i.test(text) || /\bCLSD\s+(TO|EXC|FOR)\b/i.test(text)) return null;
  const when = v => Date.UTC(2000 + Number(v.slice(0, 2)), Number(v.slice(2, 4)) - 1, Number(v.slice(4, 6)), Number(v.slice(6, 8)), Number(v.slice(8, 10)));
  const span = /(\d{10})-(\d{10})/.exec(text);
  if (!span) return null;
  const daily = /\bDLY\s+(\d{4})-(\d{4})\b/i.exec(text);
  const mins = v => Number(v.slice(0, 2)) * 60 + Number(v.slice(2));
  return { from: when(span[1]), to: when(span[2]), daily: daily ? [mins(daily[1]), mins(daily[2])] : null };
}
// Is the airport closed at that moment, and until when? → ms or null.
function closedUntil(c, at) {
  if (!c || at < c.from || at >= c.to) return null;
  if (!c.daily) return c.to;
  const [a, b] = c.daily, day = 864e5, min = Math.floor((at % day) / 60e3), midnight = Math.floor(at / day) * day;
  if (a <= b ? min >= a && min < b : min >= a || min < b) return Math.min(c.to, midnight + b * 60e3 + (a > b && min >= a ? day : 0));
  return null;
}

// The feed → { LGA: { stop: { why, until }, hold: { why, avg, max }, dep: { why, min, max, trend }, arr: {…}, closed: […] } }
function parse(xml, now = Date.now()) {
  const map = {};
  for (const part of String(xml || '').split(/<Delay_type\b/i).slice(1)) {
    const name = tag(part, 'Name').toLowerCase();
    for (const piece of part.split(/<ARPT\b/i).slice(1)) {
      const it = '<ARPT' + piece;
      const code = tag(it, 'ARPT').toUpperCase();
      if (!/^[A-Z]{3}$/.test(code)) continue;
      const a = map[code] || (map[code] = {});
      const text = tag(it, 'Reason'), why = because(text);
      if (name.includes('stop')) a.stop = { why, until: clockMs(tag(it, 'End_Time'), now) };
      else if (name.includes('clos')) { const c = closure(text); if (c) (a.closed = a.closed || []).push(c); }
      else if (name.includes('ground delay')) a.hold = { why, avg: minutes(tag(it, 'Avg')), max: minutes(tag(it, 'Max')) };
      else if (name.includes('arrival')) {
        for (const d of it.split(/<Arrival_Departure\b(?!_)/i).slice(1)) {
          const kind = /Type\s*=\s*["']?\s*arr/i.test(d.slice(0, 80)) ? 'arr' : 'dep';
          a[kind] = { why, min: minutes(tag(d, 'Min')), max: minutes(tag(d, 'Max')), trend: tag(d, 'Trend').toLowerCase() };
        }
      }
    }
  }
  return map;
}

async function read() {
  const now = Date.now();
  if (now - copy.at >= FRESH && now - tried >= AGAIN && !busy) {
    tried = now;
    busy = (async () => {
      const r = await fetch(FEED, { headers: { 'User-Agent': 'Waypoint flight app' }, signal: AbortSignal.timeout(6000) });
      if (!r.ok) throw new Error(`HTTP ${r.status}`);
      const xml = await r.text();
      if (!/AIRPORT_STATUS_INFORMATION/i.test(xml)) throw new Error('not the delay list');
      copy = { at: Date.now(), map: parse(xml) };
    })().catch(e => { console.warn('FAA delay list:', e.message); }).finally(() => { busy = null; });
  }
  if (busy) await busy;
  return Date.now() - copy.at < OLD ? copy.map : {};
}

module.exports = { read, parse, closedUntil, because, _test: { minutes, clockMs, closure } };
