'use strict';
/* Standby estimate shared with the Claude connector. Same rules as the app. */
const addDays = (iso, n) => {
  const d = new Date(iso + 'T12:00:00Z');
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
};
const todayISO = () => new Date().toISOString().slice(0, 10);
/*
 * Combines what non-rev guides consistently say: midweek and the first flights
 * of the day are easier; summer, spring break, late December and holiday
 * weekends are hardest; small regional jets and routes with few flights leave
 * fewer chances; high fares usually mean full planes.
 */
const MONTH_BASE = [50, 35, 70, 55, 50, 75, 80, 70, 35, 50, 50, 50];
const DOW_ADJ = { 0: 12, 1: 6, 2: -12, 3: -10, 4: 4, 5: 10, 6: -6 }; // Sun..Sat
const DOW_NAME = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];

const ymd = (y, m, d) => new Date(Date.UTC(y, m, d));
const nthWeekday = (y, m, dow, n) => {
  const first = ymd(y, m, 1);
  return ymd(y, m, 1 + ((7 + dow - first.getUTCDay()) % 7) + (n - 1) * 7);
};
const lastWeekday = (y, m, dow) => {
  const last = ymd(y, m + 1, 0);
  return ymd(y, m, last.getUTCDate() - ((7 + last.getUTCDay() - dow) % 7));
};
function easter(y) {
  const a = y % 19, b = Math.floor(y / 100), c = y % 100, d = Math.floor(b / 4), e = b % 4;
  const f = Math.floor((b + 8) / 25), g = Math.floor((b - f + 1) / 3), h = (19 * a + b - d - g + 15) % 30;
  const i = Math.floor(c / 4), k = c % 4, l = (32 + 2 * e + 2 * i - h - k) % 7, m = Math.floor((a + 11 * h + 22 * l) / 451);
  const month = Math.floor((h + l - 7 * m + 114) / 31) - 1, day = ((h + l - 7 * m + 114) % 31) + 1;
  return ymd(y, month, day);
}
const shift = (d, n) => new Date(d.getTime() + n * 86400000);

// [start, end, name, weight] windows for a year, US holidays and peaks.
const holidayCache = {};
function holidays(y) {
  if (holidayCache[y]) return holidayCache[y];
  const thanks = nthWeekday(y, 10, 4, 4);
  const mem = lastWeekday(y, 4, 1);
  const labor = nthWeekday(y, 8, 1, 1);
  const pres = nthWeekday(y, 1, 1, 3);
  const mlk = nthWeekday(y, 0, 1, 3);
  const eas = easter(y);
  const jul4 = ymd(y, 6, 4);
  const list = [
    [ymd(y, 0, 1), ymd(y, 0, 4), 'New Year return', 22],
    [shift(mlk, -3), mlk, 'MLK weekend', 10],
    [shift(pres, -3), pres, "Presidents' Day weekend", 14],
    [shift(eas, -3), shift(eas, 1), 'Easter weekend', 16],
    [shift(mem, -4), shift(mem, 1), 'Memorial Day weekend', 20],
    [shift(jul4, -3), shift(jul4, 3), 'July 4th', 18],
    [shift(labor, -4), shift(labor, 1), 'Labor Day weekend', 18],
    [shift(thanks, -2), shift(thanks, -1), 'Thanksgiving rush', 28],
    [thanks, thanks, 'Thanksgiving Day', 0],
    [shift(thanks, 1), shift(thanks, 4), 'Thanksgiving return', 26],
    [ymd(y, 11, 18), ymd(y, 11, 31), 'Christmas and New Year', 24],
  ];
  holidayCache[y] = list;
  return list;
}
function holidayFor(iso) {
  const d = new Date(iso + 'T00:00:00Z');
  return holidays(d.getUTCFullYear()).find(([a, b]) => d >= a && d <= b) || null;
}

function aircraftSize(code) {
  if (!code) return null;
  if (/^(A3[3-9]|A35|A38|B7[4-8]|B77|B78|A34|B76|IL9)/.test(code)) return 'wide';
  if (/^(CRJ|CR[279]|E1[3-9]|E7|E75|E17|E14|E45|DH8|AT[4-7]|SF3|B19|J31|E29|BCS1)/.test(code)) return 'regional';
  return 'mainline';
}

// Date-only part of the score, with reasons (used for "better days").
function dateScore(iso) {
  const d = new Date(iso + 'T12:00:00Z');
  const m = d.getUTCMonth();
  let score = MONTH_BASE[m];
  const reasons = [];
  if (m === 11) { score = d.getUTCDate() <= 15 ? 35 : 75; }
  if (score <= 40) reasons.push({ good: true, text: m === 11 ? 'early December is quiet' : 'a quiet month' });
  if (score >= 70) reasons.push({ good: false, text: m === 11 ? 'holiday season' : 'a busy month' });
  const dow = d.getUTCDay();
  score += DOW_ADJ[dow];
  if (DOW_ADJ[dow] <= -6) reasons.push({ good: true, text: `${DOW_NAME[dow]}s are lighter` });
  if (DOW_ADJ[dow] >= 10) reasons.push({ good: false, text: `${DOW_NAME[dow]}s are busy` });
  const h = holidayFor(iso);
  if (h) {
    score += h[3];
    reasons.push(h[3] > 0 ? { good: false, text: h[2] } : { good: true, text: `${h[2]} itself is quiet` });
  }
  return { score, reasons };
}

const level = s => (s < 40 ? 'light' : s <= 65 ? 'moderate' : 'heavy');
const LEVEL_LABEL = { light: 'Light', moderate: 'Moderate', heavy: 'Heavy' };

// Full estimate for one flight. ctx: { freq, fareRatio }
function legOdds(leg, ctx = {}) {
  const base = dateScore(leg.depDate || leg.date);
  let score = base.score;
  const reasons = [...base.reasons];
  const hour = Number((leg.depTime || leg.time || '12:00').slice(0, 2)) + Number((leg.depTime || leg.time || '12:00').slice(3, 5)) / 60;
  if (hour < 7.5) { score -= 10; reasons.push({ good: true, text: 'early flight' }); }
  else if (hour >= 15 && hour < 19) { score += 5; reasons.push({ good: false, text: 'evening rush' }); }
  else if (hour >= 21) { score -= 4; }
  const size = aircraftSize(leg.aircraft);
  if (size === 'wide') { score -= 6; reasons.push({ good: true, text: 'big plane' }); }
  if (size === 'regional') { score += 8; reasons.push({ good: false, text: 'small regional jet' }); }
  if (ctx.freq != null) {
    if (ctx.freq >= 10) { score -= 8; reasons.push({ good: true, text: `${ctx.freq} flights that day` }); }
    else if (ctx.freq <= 2) { score += 8; reasons.push({ good: false, text: ctx.freq === 1 ? 'only flight that day' : 'only 2 flights that day' }); }
  }
  if (ctx.fareRatio != null) {
    if (ctx.fareRatio >= 2) { score += 12; reasons.push({ good: false, text: 'fares are high (usually a full plane)' }); }
    else if (ctx.fareRatio >= 1.5) { score += 6; reasons.push({ good: false, text: 'fares above the cheapest' }); }
    else if (ctx.fareRatio <= 1.1) { score -= 5; reasons.push({ good: true, text: 'cheap fare (usually space)' }); }
  }
  return { score, level: level(score), reasons };
}

// Nearby dates with better odds, from the date part alone (no requests).
function betterDays(iso, span = 3) {
  const here = dateScore(iso).score;
  const out = [];
  for (let n = -span; n <= span; n++) {
    if (!n) continue;
    const d = addDays(iso, n);
    if (d < todayISO()) continue;
    const s = dateScore(d).score;
    if (s <= here - 10) out.push({ date: d, score: s, level: level(s) });
  }
  return out.sort((a, b) => a.score - b.score).slice(0, 3);
}

module.exports = { legOdds, dateScore, betterDays, level, LEVEL_LABEL, holidayFor };
