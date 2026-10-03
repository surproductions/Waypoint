'use strict';
/*
 * Free weather sources, no API key needed:
 *  - NOAA aviationweather.gov: METAR (the current airport observation pilots use)
 *  - Open-Meteo: hourly forecast up to 16 days ahead
 */

const WMO = {
  0: 'Clear', 1: 'Mostly clear', 2: 'Partly cloudy', 3: 'Overcast',
  45: 'Fog', 48: 'Freezing fog',
  51: 'Light drizzle', 53: 'Drizzle', 55: 'Heavy drizzle', 56: 'Freezing drizzle', 57: 'Freezing drizzle',
  61: 'Light rain', 63: 'Rain', 65: 'Heavy rain', 66: 'Freezing rain', 67: 'Freezing rain',
  71: 'Light snow', 73: 'Snow', 75: 'Heavy snow', 77: 'Snow grains',
  80: 'Rain showers', 81: 'Rain showers', 82: 'Heavy rain showers',
  85: 'Snow showers', 86: 'Heavy snow showers',
  95: 'Thunderstorms', 96: 'Thunderstorms with hail', 99: 'Thunderstorms with hail',
};

const CLOUD = { SKC: 'Clear', CLR: 'Clear', FEW: 'Few', SCT: 'Scattered', BKN: 'Broken', OVC: 'Overcast', VV: 'Obscured' };

const cToF = c => (c == null ? null : Math.round(c * 9 / 5 + 32));

async function getJson(url) {
  const res = await fetch(url, {
    headers: { 'User-Agent': 'Waypoint flight app' },
    signal: AbortSignal.timeout(10000),
  });
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  const text = await res.text();
  return text ? JSON.parse(text) : null;
}

// Returns { ICAO: summary } for the stations that reported.
async function metars(icaos) {
  const ids = [...new Set(icaos.filter(Boolean))];
  if (!ids.length) return {};
  const data = await getJson(`https://aviationweather.gov/api/data/metar?ids=${ids.join(',')}&format=json`);
  const out = {};
  for (const m of Array.isArray(data) ? data : []) {
    if (out[m.icaoId]) continue; // newest first
    out[m.icaoId] = {
      station: m.icaoId,
      name: m.name || null,
      lat: m.lat,
      lon: m.lon,
      time: m.reportTime || null,
      category: m.fltCat || null,
      tempF: cToF(m.temp),
      dewF: cToF(m.dewp),
      windDir: typeof m.wdir === 'number' ? m.wdir : null,
      windVariable: m.wdir === 'VRB',
      windKt: m.wspd ?? null,
      gustKt: m.wgst ?? null,
      visibility: m.visib ?? null,
      clouds: (m.clouds || []).map(c => ({ cover: CLOUD[c.cover] || c.cover, base: c.base ?? null })),
      wx: m.wxString || null,
      raw: m.rawOb || null,
    };
  }
  return out;
}

// Hourly forecast nearest to absMs (UTC ms), or null if outside the window.
async function forecastAt(lat, lon, absMs) {
  if (lat == null || lon == null || !absMs) return null;
  const now = Date.now();
  if (absMs < now - 6 * 3600e3 || absMs > now + 15.5 * 86400e3) return null;
  const day = new Date(absMs).toISOString().slice(0, 10);
  const url = 'https://api.open-meteo.com/v1/forecast'
    + `?latitude=${lat}&longitude=${lon}`
    + '&hourly=temperature_2m,precipitation_probability,weather_code,wind_speed_10m,wind_gusts_10m,wind_direction_10m,visibility,cloud_cover'
    + '&temperature_unit=fahrenheit&wind_speed_unit=kn&timezone=GMT'
    + `&start_date=${day}&end_date=${day}`;
  const data = await getJson(url);
  const h = data && data.hourly;
  if (!h || !h.time || !h.time.length) return null;
  let best = 0;
  let bestDiff = Infinity;
  h.time.forEach((t, i) => {
    const diff = Math.abs(Date.parse(t + 'Z') - absMs);
    if (diff < bestDiff) { bestDiff = diff; best = i; }
  });
  const vis = h.visibility?.[best];
  return {
    time: h.time[best] + 'Z',
    tempF: h.temperature_2m?.[best] != null ? Math.round(h.temperature_2m[best]) : null,
    condition: WMO[h.weather_code?.[best]] || null,
    precipChance: h.precipitation_probability?.[best] ?? null,
    windKt: h.wind_speed_10m?.[best] != null ? Math.round(h.wind_speed_10m[best]) : null,
    gustKt: h.wind_gusts_10m?.[best] != null ? Math.round(h.wind_gusts_10m[best]) : null,
    windDir: h.wind_direction_10m?.[best] ?? null,
    cloudCover: h.cloud_cover?.[best] ?? null,
    visibilityMi: vis != null ? Math.round((vis / 1609.34) * 10) / 10 : null,
  };
}

module.exports = { metars, forecastAt };
