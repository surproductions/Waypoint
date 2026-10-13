'use strict';
/*
 * API keys for flight data and prices. Only the admin manages them: keys saved
 * from the admin screen (kept in Upstash) win over the Render environment
 * variables, and keys sent from phones are ignored.
 */
const store = require('./store');

const ENV = { airlabs: 'AIRLABS_API_KEY', adb: 'AERODATABOX_KEY', tp: 'TRAVELPAYOUTS_TOKEN', claude: 'ANTHROPIC_API_KEY', serpapi: 'SERPAPI_KEY', flightaware: 'FLIGHTAWARE_API_KEY' };
const KEY = 'cfg:keys';
let saved = {};
const ready = store.get(KEY).then(v => { saved = v || {}; }).catch(() => {});

const get = name => String(saved[name] || process.env[ENV[name]] || '').trim();

async function set(patch) {
  await ready;
  const next = { ...saved };
  for (const name of Object.keys(ENV)) {
    if (patch[name] === undefined) continue;
    const v = String(patch[name] || '').trim();
    if (v) next[name] = v.slice(0, 200);
    else delete next[name];
  }
  saved = next;
  await store.set(KEY, saved, 10 * 365 * 86400);
  return summary();
}

// What the admin screen shows: never the whole key.
const summary = () => Object.fromEntries(Object.keys(ENV).map(n => {
  const v = get(n);
  return [n, { set: Boolean(v), source: saved[n] ? 'app' : v ? 'render' : 'none', last4: v ? v.slice(-4) : '' }];
}));
const available = () => ({ airlabs: Boolean(get('airlabs')), adb: Boolean(get('adb')), tp: Boolean(get('tp')), claude: Boolean(get('claude')), serpapi: Boolean(get('serpapi')), flightaware: Boolean(get('flightaware')) });

module.exports = { get, set, summary, available, ready, persistent: () => store.enabled };
