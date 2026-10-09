'use strict';
/*
 * Explore: places worth a trip, with photos and a short description.
 *
 * Lists:
 * - "Trending cities" and "Trending countries": the guides people read most on Wikivoyage
 *   (the free travel guide from the Wikipedia family) over the last 14 days. Rebuilt every
 *   2 weeks from Wikimedia's public pageview statistics. Travel interest, not visitor counts;
 *   nobody publishes current visitor numbers (they come out yearly).
 * - "Top cities" (a link under the lists): Euromonitor International's Top 100 City Destinations Index 2025
 *   (published Dec 2025), the best-known yearly ranking. Change TOP_CITIES when a new
 *   edition comes out.
 * Photos and descriptions come from Wikipedia's page summaries (free, no key, CC BY-SA).
 * Everything is saved for 14 days in the shared cache, so this costs ~35 requests to
 * Wikimedia every 2 weeks and none to the flight APIs.
 */
const store = require('./store');
const places = require('./places');

const UA = 'Waypoint/1.0 (standby travel planner; contact via site admin)';
const TTL_MS = 14 * 86400e3;
const KEY = 'explore:v2';

const TOP_CITIES = {
  source: 'Euromonitor International, Top 100 City Destinations Index 2025',
  sourceUrl: 'https://www.hospitalitynet.org/news/4130066.html',
  note: 'Ranks cities on tourism performance and appeal. For international arrivals alone, Bangkok was No. 1 in 2025 (about 30 million trips).',
  list: [
    { title: 'Paris', code: 'CDG' },
    { title: 'Madrid', code: 'MAD' },
    { title: 'Tokyo', code: 'HND' },
    { title: 'Rome', code: 'FCO' },
    { title: 'Milan', code: 'MXP' },
    { title: 'New York City', code: 'JFK' },
    { title: 'Amsterdam', code: 'AMS' },
    { title: 'Barcelona', code: 'BCN' },
    { title: 'Singapore', code: 'SIN' },
    { title: 'Seoul', code: 'ICN' },
  ],
};

// Wikivoyage titles that don't match the airport list's city name.
const ALIASES = {
  'new york city': 'New York', 'washington, d.c.': 'Washington', 'mexico city': 'Mexico City',
  'hong kong': 'Hong Kong', 'ho chi minh city': 'Ho Chi Minh City',
};
// Big airports first, so a city maps to its main airport.
let cityIndex = null;
function cityToAirport(name) {
  if (!cityIndex) {
    cityIndex = new Map();
    for (const row of places.list()) {
      const [code, city, , country, routes, lat, lon] = row;
      const k = String(city || '').toLowerCase();
      if (!k || routes < 25) continue;
      if (!cityIndex.has(k)) cityIndex.set(k, { code, city, country, lat, lon });
    }
  }
  const k = name.toLowerCase();
  return cityIndex.get(k) || (ALIASES[k] && cityIndex.get(ALIASES[k].toLowerCase())) || null;
}

// Country pages: Wikivoyage title → ISO code, with each country's busiest airport.
const COUNTRY_ALIASES = {
  'united states of america': 'US', 'usa': 'US', 'turkey': 'TR', 'czech republic': 'CZ', 'ivory coast': 'CI',
  'myanmar': 'MM', 'democratic republic of the congo': 'CD', 'republic of the congo': 'CG', 'east timor': 'TL',
  'swaziland': 'SZ', 'macedonia': 'MK', 'the bahamas': 'BS', 'the gambia': 'GM', 'vatican city': 'VA',
};
let countryIndex = null;
function countryOf(title) {
  if (!countryIndex) {
    countryIndex = { byName: new Map(), main: new Map() };
    const names = new Intl.DisplayNames(['en'], { type: 'region' });
    for (const row of places.list()) {
      const [code, , , cc, routes] = row;
      if (!cc) continue;
      if (!countryIndex.main.has(cc) || routes > countryIndex.main.get(cc).routes) countryIndex.main.set(cc, { code, routes });
      try { countryIndex.byName.set(names.of(cc).toLowerCase(), cc); } catch {}
    }
  }
  const k = title.toLowerCase();
  const cc = countryIndex.byName.get(k) || COUNTRY_ALIASES[k];
  const main = cc && countryIndex.main.get(cc);
  return main ? { cc, code: main.code } : null;
}

const get = async (url, ms = 10000) => {
  const r = await fetch(url, { headers: { 'User-Agent': UA, Accept: 'application/json' }, signal: AbortSignal.timeout(ms) });
  if (!r.ok) throw new Error(`HTTP ${r.status}`);
  return r.json();
};

// Wikipedia summary: description, short text, photo. "Portland (Oregon)" → "Portland, Oregon".
async function summary(title) {
  const t = title.replace(/ \(([^)]+)\)$/, ', $1');
  try {
    const d = await get(`https://en.wikipedia.org/api/rest_v1/page/summary/${encodeURIComponent(t.replace(/ /g, '_'))}`);
    return {
      description: d.description || '',
      extract: d.extract || '',
      // A phone-sized copy (960px wide) instead of the original, which can be several MB.
      image: d.thumbnail?.source && (d.originalimage?.width || 0) > 960 ? d.thumbnail.source.replace(/\/\d+px-/, '/960px-')
        : d.originalimage?.source || d.thumbnail?.source || null,
      thumb: d.thumbnail?.source || null,
      wikipedia: d.content_urls?.mobile?.page || d.content_urls?.desktop?.page || null,
    };
  } catch {
    return { description: '', extract: '', image: null, thumb: null, wikipedia: null };
  }
}

const ymd = d => [d.getUTCFullYear(), String(d.getUTCMonth() + 1).padStart(2, '0'), String(d.getUTCDate()).padStart(2, '0')];

// Most-read Wikivoyage city guides over the last 14 days (that match a served airport).
async function trending() {
  const totals = new Map();
  let days = 0;
  for (let i = 1; i <= 14; i++) {
    const [y, m, d] = ymd(new Date(Date.now() - i * 86400e3));
    try {
      const data = await get(`https://wikimedia.org/api/rest_v1/metrics/pageviews/top/en.wikivoyage/all-access/${y}/${m}/${d}`);
      days++;
      for (const a of data.items?.[0]?.articles || []) {
        const title = a.article.replace(/_/g, ' ');
        if (/[:/]/.test(title) || title === 'Main Page') continue;
        totals.set(title, (totals.get(title) || 0) + a.views);
      }
    } catch {}
  }
  if (!days) throw new Error('Wikivoyage statistics are unavailable right now.');
  const cities = [], countries = [];
  for (const [title, views] of [...totals.entries()].sort((a, b) => b[1] - a[1])) {
    const c = countryOf(title);
    if (c) {
      if (countries.length < 10 && !countries.some(x => x.country === c.cc)) countries.push({ title, code: c.code, country: c.cc, views, kind: 'country' });
      continue;
    }
    const ap = cityToAirport(title.replace(/ \([^)]+\)$/, ''));
    if (ap && cities.length < 10 && !cities.some(x => x.code === ap.code)) cities.push({ title, code: ap.code, views, kind: 'city' });
    if (cities.length === 10 && countries.length === 10) break;
  }
  return { cities, countries, days };
}

async function enrich(list) {
  const res = [];
  for (const item of list) {
    const ap = places.info(item.code) || {};
    const s = await summary(item.title);
    res.push({
      ...item,
      name: item.title.replace(/ \([^)]+\)$/, ''),
      city: ap.city || item.title, country: item.country || ap.country || '', lat: ap.lat ?? null, lon: ap.lon ?? null,
      airportCity: ap.city || '',
      ...s,
      wikivoyage: `https://en.m.wikivoyage.org/wiki/${encodeURIComponent(item.title.replace(/ /g, '_'))}`,
    });
  }
  return res;
}

let building = null;
async function build() {
  const now = Date.now();
  let trend = null, trendError = null;
  try { trend = await trending(); } catch (e) { trendError = e.message; }
  const [cityList, countryList, topList] = await Promise.all([
    trend ? enrich(trend.cities) : [],
    trend ? enrich(trend.countries) : [],
    enrich(TOP_CITIES.list),
  ]);
  const src = { days: trend?.days || 0, error: trendError, sourceUrl: 'https://en.wikivoyage.org' };
  return {
    updated: now, next: now + TTL_MS,
    trending: { list: cityList, ...src, source: 'Wikivoyage, most-read city guides over the last 14 days' },
    countries: { list: countryList, ...src, source: 'Wikivoyage, most-read country guides over the last 14 days' },
    top: { list: topList, source: TOP_CITIES.source, sourceUrl: TOP_CITIES.sourceUrl, note: TOP_CITIES.note },
  };
}

// Saved for 14 days; rebuilt in the background when older (the old copy is shown meanwhile).
let mem = null;
async function get14() {
  const saved = (await store.get(KEY).catch(() => null)) || mem;
  const fresh = saved && Date.now() - saved.updated < TTL_MS && !(saved.trending?.error && Date.now() - saved.updated > 86400e3);
  if (fresh) return saved;
  if (!building) {
    building = build().then(async d => {
      // Keep the last good trending list if Wikimedia failed this time.
      if (!d.trending.list.length && saved?.trending?.list?.length) d.trending = { ...saved.trending, error: d.trending.error };
      if (!d.countries.list.length && saved?.countries?.list?.length) d.countries = { ...saved.countries, error: d.countries.error };
      await store.set(KEY, d, Math.round(TTL_MS / 1000) * 2).catch(() => {});
      mem = d;
      return d;
    }).finally(() => { building = null; });
  }
  return saved || building;
}

module.exports = { get: get14, TOP_CITIES, _build: build };
