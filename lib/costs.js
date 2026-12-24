'use strict';
/*
 * Cost estimate tables (Routes → Cost, "Estimate cost" on Home trips). All amounts in US dollars.
 * The admin can edit every number in Settings → Cost tables (Upstash cfg:costs); these defaults are
 * rough starting figures (Oct 2026) from public sources and must be checked once a year:
 * - us: the US taxes and fees on international and domestic flights.
 * - countries: taxes and fees for leaving each country (economy, premium); GB adds Air Passenger Duty
 *   by distance band. Anything not listed uses `other`.
 * - zed: ZED fares by mileage zone (1-9) and level (Low/Medium/High), economy; business = economy ×
 *   businessFactor. The default chart is a SAMPLE until the admin types in the real one (sample: true).
 * - levels: which ZED level each partner airline is (from the employee travel site, typed in by hand).
 */
const store = require('./store');

const KEY = 'cfg:costs';
const DEFAULTS = {
  updated: '2026-10',
  us: { arrival: 23.40, departure: 23.40, customs: 7.39, immigration: 7.00, aphis: 3.93, sept11: 5.60, segment: 5.30, excisePct: 7.5 },
  // UK APD 2026-27 (gov.uk), at about $1.34 per £: reduced £15/£102/£106, standard £32/£244/£253. Bands by
  // distance from London to the destination country's capital: up to 2,000 / 2,001-5,500 / over 5,500 miles;
  // the US is always Band B.
  apd: { econ: [20, 137, 142], prem: [43, 327, 339] },
  countries: {
    GB: [45, 45], IE: [15, 15], FR: [55, 150], DE: [85, 85], NL: [35, 35], IT: [35, 35], ES: [25, 25], PT: [20, 20],
    GR: [25, 25], CH: [40, 40], BE: [30, 30], AT: [30, 30], DK: [20, 20], SE: [30, 30], NO: [20, 20], IS: [25, 25],
    CA: [35, 35], MX: [65, 65], JP: [27, 27], KR: [20, 20], CN: [15, 15], IN: [25, 25], AU: [50, 50], NZ: [25, 25],
    BR: [40, 40], AR: [50, 50], CO: [45, 45], PE: [35, 35], CL: [35, 35], CR: [29, 29], DO: [20, 20], JM: [35, 35],
    BS: [30, 30], AW: [40, 40], ZA: [40, 40], AE: [39, 39], IL: [30, 30], TR: [20, 20],
  },
  other: [40, 40],
  // Delta non-rev: what leaving each airport adds on a flight into the US, in economy, from real quotes on
  // the employee travel site (quote total minus the US arrival fees). Every airport is different (JNB-ATL
  // $41.72 = US fees only; CDG-ATL $117.31 = $75.59 for leaving Paris). Airports not listed use the
  // country table (leaveFees on) as a rough guess. People add their own quotes via quote().
  delta: { leaveFees: true },
  deltaAirports: { JNB: 0, CDG: 75.59, YYC: 41.87 },
  // Researched (Oct 2026) economy amounts for leaving an airport on a flight to the US, in USD, used when
  // nobody has saved a real quote. Government taxes are from official sources; airport charges are often
  // unpublished, so those parts are estimates. [amount, how it was worked out]
  airportFees: {
    // Canada: airport improvement fee + sales tax, plus the transborder security charge C$16.89, at ~0.711
    // US$ per C$ (these exact steps reproduce the real YYC quote).
    YYZ: [44.15, 'Toronto: C$40 airport fee + 13% HST, C$16.89 security charge'],
    YOW: [44.15, 'Ottawa: C$40 airport fee + 13% HST, C$16.89 security charge'],
    YUL: [44.71, 'Montreal: C$40 airport fee + GST/QST, C$16.89 security charge'],
    YVR: [30.67, 'Vancouver: C$25 airport fee + 5% GST, C$16.89 security charge'],
    YEG: [38.14, 'Edmonton: C$35 airport fee + 5% GST, C$16.89 security charge'],
    YWG: [40.38, 'Winnipeg: C$38 airport fee + 5% GST, C$16.89 security charge'],
    YHZ: [40.38, 'Halifax: C$35 airport fee + 14% HST, C$16.89 security charge'],
    // UK: Air Passenger Duty Band B £102 + the airport's own passenger charge (estimated).
    LHR: [177, 'London Heathrow: £102 Air Passenger Duty + about £30 Heathrow charge'],
    LGW: [155, 'London Gatwick: £102 Air Passenger Duty + about £13 airport charge'],
    MAN: [155, 'Manchester: £102 Air Passenger Duty + about £13 airport charge'],
    EDI: [155, 'Edinburgh: £102 Air Passenger Duty + about £13 airport charge'],
    // Europe: national flight tax + airport passenger and security charges (estimated).
    AMS: [75, 'Amsterdam: €30.25 Dutch flight tax + about €35 Schiphol charges'],
    FRA: [110, 'Frankfurt: €59.43 German flight tax (from July 2026) + about €35 airport and security charges'],
    MUC: [105, 'Munich: €59.43 German flight tax (from July 2026) + about €31 airport and security charges'],
    // Japan: ¥3,000 departure tax (from July 2026) + the airport's international facility charges.
    NRT: [38, 'Tokyo Narita: ¥3,000 departure tax + about ¥2,700 airport charges'],
    HND: [40, 'Tokyo Haneda: ¥3,000 departure tax + about ¥3,000 airport charges'],
    ICN: [20, 'Seoul Incheon: departure tax, poverty levy and airport charge, about ₩28,000'],
    // Mexico: airport use fee (TUA) for international departures.
    MEX: [58.09, 'Mexico City: $58.09 international airport fee (official 2026 rate)'],
    CUN: [40, 'Cancún: international airport fee, about $40 (last confirmed $33.50 in 2023)'],
  },
  // The $23.40 US arrival tax isn't charged from Canada or Mexico within 225 miles of the US border (that
  // zone pays the domestic ticket tax instead, 0 on a free non-rev ticket). A real YYC-MSP breakdown had
  // only customs, immigration and APHIS on the US side. Canada counts as in the zone except `except`;
  // Mexico only for the border airports in `airports`.
  zone: {
    countries: ['CA'],
    except: ['YEG', 'YYT', 'YXY', 'YZF', 'YFB', 'YQX', 'YDF', 'YMM', 'YXJ', 'YQU', 'YXS', 'YVQ'],
    airports: ['TIJ', 'MXL', 'CJS', 'HMO', 'MTY', 'NLD', 'REX', 'CUU', 'SLW', 'PDS', 'MAM'],
  },
  zed: {
    sample: true,
    // [Low, Medium, High] economy, zones 1-9. Calibrated (Oct 2026) on real myIDTravel fares: Etihad
    // JFK-AUH zone 8 = 410 AED ≈ $112 and Saudia AUH-RUH zone 2 = $29, both Low. Medium ≈ Low × 1.8 and
    // High ≈ Low × 3.2 are guesses until real Medium/High fares are seen; replace with a real chart.
    zones: [[22, 40, 70], [29, 52, 93], [40, 72, 128], [55, 99, 176], [70, 126, 224], [85, 153, 272], [100, 180, 320], [112, 202, 358], [126, 227, 403]],
    businessFactor: 2.2,
    fee: 2.5, // myIDTravel's own fee per flight (10 AED / $1.90 seen)
    defaultLevel: 'L',
  },
  levels: { EY: 'L', SV: 'L' },
};

let saved = null;
const { ready, sure } = store.config(KEY, v => { saved = v || null; });
const merge = (a, b) => {
  if (!b || typeof b !== 'object' || Array.isArray(b)) return b === undefined ? a : b;
  const out = { ...a };
  for (const k of Object.keys(b)) out[k] = merge(a?.[k], b[k]);
  return out;
};
// Always start from a fresh copy of the defaults, so editing never changes them.
const fresh = () => JSON.parse(JSON.stringify(DEFAULTS));
// Lists the admin saves whole (one entry per airport, country or airline): once saved, the saved list is the list,
// so an entry they deleted doesn't come back from the defaults.
const WHOLE = ['countries', 'airportFees', 'deltaAirports', 'levels'];
const current = () => {
  const mine = JSON.parse(JSON.stringify(saved || {}));
  const out = merge(fresh(), mine);
  for (const k of WHOLE) if (mine[k] && typeof mine[k] === 'object' && !Array.isArray(mine[k])) out[k] = mine[k];
  return out;
};
async function get() { await ready; return current(); }

// patch: any part of the tables; numbers are checked, then saved as the admin's copy.
async function set(patch) {
  await sure();
  const num = (v, max = 100000) => { const n = Number(v); if (!Number.isFinite(n) || n < 0 || n > max) throw Object.assign(new Error('Amounts must be numbers of 0 or more.'), { status: 400 }); return Math.round(n * 100) / 100; };
  const next = current();
  if (patch.us) for (const k of Object.keys(DEFAULTS.us)) if (patch.us[k] !== undefined) next.us[k] = num(patch.us[k]);
  if (patch.apd) for (const c of ['econ', 'prem']) if (Array.isArray(patch.apd[c])) next.apd[c] = patch.apd[c].slice(0, 3).map(v => num(v));
  if (patch.countries && typeof patch.countries === 'object') {
    next.countries = {};
    for (const [cc, v] of Object.entries(patch.countries)) if (/^[A-Z]{2}$/.test(cc) && Array.isArray(v)) next.countries[cc] = [num(v[0]), num(v[1] ?? v[0])];
  }
  if (patch.delta && typeof patch.delta.leaveFees === 'boolean') next.delta.leaveFees = patch.delta.leaveFees;
  if (patch.airportFees && typeof patch.airportFees === 'object') {
    const prev = next.airportFees || {};
    next.airportFees = {};
    for (const [code, v] of Object.entries(patch.airportFees)) if (/^[A-Z]{3}$/.test(code)) next.airportFees[code] = [num(Array.isArray(v) ? v[0] : v, 1000), (Array.isArray(v) && v[1]) || prev[code]?.[1] || ''];
  }
  if (patch.deltaAirports && typeof patch.deltaAirports === 'object') {
    next.deltaAirports = {};
    for (const [code, v] of Object.entries(patch.deltaAirports)) if (/^[A-Z]{3}$/.test(code)) next.deltaAirports[code] = num(v, 1000);
  }
  if (Array.isArray(patch.other)) next.other = [num(patch.other[0]), num(patch.other[1] ?? patch.other[0])];
  if (patch.zed) {
    if (Array.isArray(patch.zed.zones) && patch.zed.zones.length < 9) throw Object.assign(new Error('The ZED chart needs all 9 zones, one line each: Low Medium High.'), { status: 400 });
    if (Array.isArray(patch.zed.zones)) { next.zed.zones = patch.zed.zones.slice(0, 9).map(z => [num(z[0]), num(z[1]), num(z[2])]); next.zed.sample = false; }
    if (patch.zed.businessFactor !== undefined) next.zed.businessFactor = num(patch.zed.businessFactor, 10);
    if (patch.zed.fee !== undefined) next.zed.fee = num(patch.zed.fee, 100);
    if (['L', 'M', 'H'].includes(patch.zed.defaultLevel)) next.zed.defaultLevel = patch.zed.defaultLevel;
  }
  if (patch.levels && typeof patch.levels === 'object') {
    next.levels = {};
    for (const [al, lv] of Object.entries(patch.levels)) if (/^[A-Z0-9]{2}$/.test(al) && ['L', 'M', 'H'].includes(lv)) next.levels[al] = lv;
  }
  next.updated = new Date().toISOString().slice(0, 7);
  saved = next;
  await store.set(KEY, saved, 10 * 365 * 86400);
  return get();
}

// A real Delta non-rev quote for one flight from `from` (outside the US) into the US: the total minus the
// US arrival fees is what leaving that airport costs. Anyone signed in can add one; the newest wins.
// Canada/Mexico airports near the border: no US arrival tax (see zone above).
const inZone = (t, code, country) => !t.zone.except.includes(code) && (t.zone.countries.includes(country) || t.zone.airports.includes(code));

async function quote(from, total, country) {
  await sure();
  const t = await get();
  const n = Number(total);
  const usFees = (inZone(t, from, country) ? 0 : t.us.arrival) + t.us.customs + t.us.immigration + t.us.aphis;
  const leave = Math.round((n - usFees) * 100) / 100;
  if (!Number.isFinite(n) || leave < -0.5 || leave > 800) throw Object.assign(new Error("That amount doesn't look right for one flight into the US. Check the total and try again."), { status: 400 });
  const next = current();
  next.deltaAirports = { ...next.deltaAirports, [from]: Math.max(0, leave) };
  saved = next;
  await store.set(KEY, saved, 10 * 365 * 86400);
  return { from, leave: Math.max(0, leave), tables: await get() };
}

async function reset() { await sure(); saved = null; await store.del(KEY).catch(() => {}); return get(); }

module.exports = { get, set, reset, quote, inZone, DEFAULTS };
