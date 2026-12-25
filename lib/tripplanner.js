'use strict';
/*
 * Trip planner for Ask Waypoint. Reads what someone wants (from a sentence, then a few quick
 * questions for anything missing), then suggests destinations with a day-by-day itinerary.
 *
 * With a Claude API key saved by the admin (keys 'claude'), Claude writes the suggestions.
 * Without one, or if Claude fails, the built-in guide (lib/destinations.js) is scored against
 * the wishes: typical weather that month, rainy season, busy season, cost, food and interests.
 */
const Anthropic = require('@anthropic-ai/sdk');
const places = require('./places');
const keys = require('./keys');
const DEST = require('./destinations');

const MONTHS = ['january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', 'december'];
const MONTH_SHORT = MONTHS.map(m => m.slice(0, 3));
const has = (t, words) => words.some(w => new RegExp(`\\b${w}\\b`, 'i').test(t));

// What they don't want: "not hot", "not too hot", "no beach", "I hate the sun", "don't want anywhere too hot",
// "not somewhere sunny".
const NOT_WARM = /\b(?:not|no|never|hate|hates|avoid|without|(?:do|does|did)?n['’]?t\s+(?:want|like|need))\s+(?:(?:too|very|that|so|the|a|any|it|much|anywhere|anyplace|somewhere|someplace|places?|where|it['’]?s|to|be|is)\s+)*(hot|warm|sunny|sun|heat|beach|beaches|tropical)\b/g;

// What the person asked for, from their words. Answers to the quick questions override.
function parsePrefs(text = '', answers = {}, now = new Date()) {
  const t0 = String(text).toLowerCase();
  // Words they said no to don't count as wishes: "not hot" is mild weather, "no beach" isn't a beach trip.
  const said = [...t0.matchAll(NOT_WARM)].map(m => m[1]);
  const t = t0.replace(NOT_WARM, ' ');
  const p = {};
  if (has(t, ['sunny', 'sun', 'warm', 'hot', 'beach', 'beaches', 'tropical', 'heat'])) p.weather = 'warm';
  else if (has(t, ['mild', 'pleasant', 'spring-like'])) p.weather = 'mild';
  else if (has(t, ['cold', 'snow', 'ski', 'skiing', 'winter wonderland', 'northern lights'])) p.weather = 'cold';
  else if (said.some(w => !/beach/.test(w))) p.weather = 'mild';
  // "A beach, but not too hot": warm places are out, so mild.
  if (p.weather === 'warm' && said.some(w => !/beach/.test(w))) p.weather = 'mild';
  if (/(n['’]?t|not|less|without)\s+(too\s+|that\s+|very\s+|as\s+)?(busy|crowded|touristy|packed)/.test(t)) p.crowds = 'quiet';
  if (has(t, ['quiet', 'quieter', 'calm', 'calmer', 'no crowds', 'avoid crowds', 'less crowded', 'uncrowded', 'off season', 'off-season', 'relaxing', 'peaceful'])) p.crowds = 'quiet';
  // "Crowds are OK", "don't mind crowds", "busy is fine": the quick question's other answer.
  if (/\bcrowds?\s+(?:are\s+|is\s+)?(?:ok|okay|fine)\b|\b(?:don['’]?t|do not)\s+mind\s+(?:the\s+)?crowds\b|\bbusy\s+(?:is\s+)?(?:ok|okay|fine)\b/.test(t)) p.crowds = 'any';
  if (has(t, ['cheap', 'budget', 'affordable', 'inexpensive', 'low cost'])) p.budget = 1;
  if (has(t, ['mid-range', 'moderate', 'reasonable'])) p.budget = 2;
  if (has(t, ['luxury', 'splurge', 'fancy', 'high end', 'high-end'])) p.budget = 4;
  // "$$" on its own, like the quick question's choices ($ to $$$$).
  const signs = t.match(/(?:^|[\s,(])(\${1,4})(?=$|[\s,.)!])/);
  if (signs) p.budget = signs[1].length;
  const money = t.match(/\$\s?(\d[\d,]*)(k)?/);
  if (money) {
    const n = Number(money[1].replace(/,/g, '')) * (money[2] ? 1000 : 1);
    p.budget = n < 800 ? 1 : n < 2000 ? 2 : n < 4000 ? 3 : 4;
  }
  const interests = [];
  if (has(t, ['food', 'foodie', 'eat', 'eating', 'restaurants', 'cuisine', 'culinary'])) interests.push('food');
  if (has(t, ['beach', 'beaches', 'ocean', 'swim', 'snorkel', 'island', 'islands'])) interests.push('beach');
  if (has(t, ['culture', 'history', 'museum', 'museums', 'architecture', 'art'])) interests.push('culture');
  if (has(t, ['nature', 'hike', 'hiking', 'outdoors', 'mountains', 'adventure', 'wildlife'])) interests.push('nature');
  if (has(t, ['nightlife', 'party', 'bars', 'clubs', 'music'])) interests.push('nightlife');
  if (has(t, ['wine', 'vineyards'])) interests.push('wine');
  if (has(t, ['shopping', 'shop'])) interests.push('shopping');
  if (has(t, ['romantic', 'honeymoon', 'romance', 'anniversary'])) interests.push('romance');
  if (has(t, ['kids', 'family'])) interests.push('family');
  if (interests.length) p.interests = interests;
  if (has(t, ['europe', 'european'])) p.region = 'europe';
  else if (has(t, ['asia', 'asian', 'japan', 'thailand'])) p.region = 'asia';
  else if (has(t, ['caribbean', 'mexico', 'islands'])) p.region = 'caribbean';
  else if (has(t, ['domestic', 'stateside', 'in the us', 'within the us', 'usa', 'u.s.', 'no passport'])) p.region = 'us';
  else if (has(t, ['south america', 'latin america', 'central america'])) p.region = 'latam';
  else if (has(t, ['anywhere', 'international', 'abroad', 'overseas'])) p.region = 'any';
  // "may" is mostly the verb ("I may want a beach"): only "in May", "early May", "May 12" and the like are the month.
  const isMay = /\b(in|for|early|late|mid|this|next|of|during|by|until|around)[\s-]+may\b|\bmay\s+\d|^\s*may\s*$/.test(t);
  const mi = MONTHS.findIndex((m, i) => (m === 'may' ? isMay : has(t, [m, MONTH_SHORT[i]])));
  if (mi >= 0) p.month = mi;
  else if (has(t, ['next month'])) p.month = (now.getMonth() + 1) % 12;
  else if (has(t, ['this time of year', 'now', 'right now', 'soon', 'this month'])) p.month = now.getMonth();
  const days = t.match(/(?<![\d,.$])(\d{1,2})\s*(?:-|to)?\s*(?:\d{1,2}\s*)?(day|days|night|nights)\b/);
  if (days) p.days = Math.min(21, Math.max(2, Number(days[1])));
  else if (has(t, ['long weekend'])) p.days = 4;
  else if (has(t, ['weekend'])) p.days = 3;
  else if (has(t, ['two weeks', '2 weeks'])) p.days = 14;
  else if (has(t, ['a week', 'one week', '1 week', 'week long', 'week-long'])) p.days = 7;
  // Quick-question answers win.
  for (const [k, v] of Object.entries(answers || {})) {
    if (v === '' || v == null) continue;
    if (k === 'interests') p.interests = [...new Set([...(p.interests || []), ...[].concat(v)])];
    else p[k] = v;
  }
  return p;
}

// The few things worth asking when missing (in order). Interests and region are optional.
const QUESTIONS = [
  { key: 'weather', question: 'What weather are you after?', options: [['warm', 'Sunny and warm'], ['mild', 'Mild'], ['cold', 'Cold or snowy'], ['any', "Doesn't matter"]] },
  { key: 'budget', question: "What's your budget like?", options: [[1, '$ Budget'], [2, '$$ Mid-range'], [3, '$$$ Comfortable'], [4, '$$$$ Splurge']] },
  { key: 'days', question: 'How long is the trip?', options: [[3, 'Weekend'], [5, '4–5 days'], [7, 'A week'], [14, 'Two weeks']] },
  { key: 'crowds', question: 'Busy places OK, or somewhere quieter?', options: [['quiet', 'Quieter, please'], ['any', "Crowds don't bother me"]] },
  { key: 'region', question: 'Anywhere in particular?', options: [['any', 'Anywhere'], ['us', 'Within the US'], ['caribbean', 'Caribbean & Mexico'], ['europe', 'Europe'], ['asia', 'Asia'], ['latam', 'South & Central America']] },
];
const nextQuestion = p => QUESTIONS.find(q => p[q.key] == null) || null;

const fmtCost = n => '$'.repeat(Math.max(1, Math.min(4, n || 2)));
const tempWord = f => (f >= 88 ? 'hot' : f >= 78 ? 'warm' : f >= 65 ? 'mild' : f >= 50 ? 'cool' : 'cold');

// Day-by-day plan from a place's ideas.
function itinerary(d, days) {
  const n = Math.max(2, Math.min(21, days || 5));
  const ideas = d.ideas;
  // Each idea once (two a day) before anything repeats; keep their capitals (names, places).
  const rest = ideas.slice(1);
  let k = 0;
  const next = () => (k < rest.length ? rest[k++] : null);
  const out = [{ day: 1, title: 'Arrive', plan: `Land at ${d.code}, check in and settle in. Evening: ${ideas[0]}.` }];
  for (let i = 2; i < n; i++) {
    const a = next(), b = next();
    if (!a) out.push({ day: i, title: 'Free day', plan: 'Explore at your own pace: a neighborhood you liked, a market, or a day trip. Good day to rest.' });
    else out.push({ day: i, title: a, plan: b ? `${a}. Later: ${b}.` : `${a}. Rest of the day free.` });
  }
  out.push({ day: n, title: 'Fly home', plan: `Easy last morning near your hotel, then head to ${d.code}. Fly standby early in the day so there are later flights as backups.` });
  return out;
}

function guidePlan(p, home) {
  const m = p.month ?? new Date().getMonth();
  const scored = DEST.filter(d => d.code !== home)
    .filter(d => !p.region || p.region === 'any' || d.region === p.region || (p.region === 'us' && d.code === 'SJU'))
    .map(d => {
      const hi = d.hi[m];
      const wet = d.wet.includes(m + 1);
      const busy = d.busy.includes(m + 1);
      let s = 0;
      const why = [];
      // Out of the wished-for band, the further away the lower, so when nothing fits the closest really comes first
      // (warm in Europe in January put 34°F Prague first).
      if (p.weather === 'warm') { s += hi >= 80 ? 4.5 : hi >= 75 ? 2 : hi >= 68 ? -0.5 : -4 - (68 - hi) * 0.15; }
      // Mild = what the card calls mild (tempWord 65–77°F); from 82°F the card says "warm", which is what they didn't want.
      else if (p.weather === 'mild') { s += hi >= 65 && hi <= 77 ? 3.5 : hi >= 60 && hi <= 81 ? 1 : hi >= 82 ? -6 - (hi - 82) * 0.15 : hi < 50 ? -3 - (50 - hi) * 0.15 : 0; }
      else if (p.weather === 'cold') { s += hi < 45 ? 3 : hi < 58 ? 1 : -3 - (hi - 58) * 0.15; }
      if (wet) s -= p.weather === 'warm' ? 3 : 1.5;
      if (p.crowds === 'quiet') s += busy ? -3 : 1.5;
      if (p.budget) s += d.cost <= p.budget ? 1 : -2 * (d.cost - p.budget);
      const wantsFood = (p.interests || []).includes('food');
      s += (d.food - 3) * (wantsFood ? 1.6 : 0.4);
      for (const i of p.interests || []) if (d.tags.includes(i)) s += 2;
      why.push(`about ${hi}°F (${tempWord(hi)}) in ${MONTHS[m][0].toUpperCase() + MONTHS[m].slice(1)}${wet ? ', but it’s the rainy season' : ''}`);
      why.push(busy ? 'peak season, so busier and pricier' : 'not peak season, so quieter');
      if (wantsFood && d.food >= 4) why.push('great food');
      return { d, s, why, hi, wet, busy };
    })
    .sort((a, b) => b.s - a.s)
    .slice(0, 3);
  return scored.map(({ d, why, hi, wet, busy }) => ({
    city: d.city, country: d.country, airport: d.code,
    why: `${d.blurb} ${why[0][0].toUpperCase() + why[0].slice(1)}; ${why.slice(1).join('; ')}.`,
    weather: `${hi}°F highs, ${tempWord(hi)}${wet ? ', rainy season' : ''}`,
    crowds: busy ? 'Busy (peak season)' : 'Quieter (off-peak)',
    food: d.food >= 5 ? 'Excellent' : d.food >= 4 ? 'Very good' : 'Good',
    cost: fmtCost(d.cost),
    standbyTip: busy ? 'Peak season: fly early on a Tuesday or Wednesday and have a backup flight.' : 'Off-peak: standby is usually easier, especially midweek mornings.',
    days: itinerary(d, p.days),
  }));
}

/* ---------- Claude ---------- */
const PICK = {
  type: 'object', additionalProperties: false,
  required: ['city', 'country', 'airport', 'why', 'weather', 'crowds', 'food', 'cost', 'standbyTip', 'days'],
  properties: {
    city: { type: 'string' }, country: { type: 'string', description: 'ISO 3166 two-letter code' },
    airport: { type: 'string', description: 'Main IATA airport code' },
    why: { type: 'string' }, weather: { type: 'string' }, crowds: { type: 'string' }, food: { type: 'string' },
    cost: { type: 'string', description: 'One of $, $$, $$$, $$$$' }, standbyTip: { type: 'string' },
    days: { type: 'array', items: { type: 'object', additionalProperties: false, required: ['day', 'title', 'plan'],
      properties: { day: { type: 'integer' }, title: { type: 'string' }, plan: { type: 'string' } } } },
  },
};
const SCHEMA = { type: 'object', additionalProperties: false, required: ['summary', 'picks'],
  properties: { summary: { type: 'string' }, picks: { type: 'array', items: PICK } } };

const SYSTEM = `You plan leisure trips for airline employees who fly standby (non-revenue). Suggest exactly 3 destinations that fit the traveler's wishes, each with a day-by-day itinerary for the trip length.
Be practical: typical weather for the month, whether it's peak season, rough cost level, and food. Prefer places with several daily flights from the home airport (better standby odds) and mention one standby tip per place (e.g. fly early, midweek, backups).
Write in plain, friendly language for someone reading on a phone. Keep "why" to 2–3 sentences and each day's plan to 1–2 sentences.`;

async function claudePlan(text, p, home) {
  const key = keys.get('claude');
  if (!key) return null;
  const client = new Anthropic({ apiKey: key, timeout: 90 * 1000, maxRetries: 1 });
  const m = p.month ?? new Date().getMonth();
  const wishes = [
    text && `In their words: "${String(text).slice(0, 600)}"`,
    `Month: ${MONTHS[m]}`, `Trip length: ${p.days || 5} days`, `Home airport: ${home || 'unknown'}`,
    p.weather && `Weather: ${p.weather}`, p.crowds && `Crowds: ${p.crowds === 'quiet' ? 'prefer quieter places' : "don't mind crowds"}`,
    p.budget && `Budget: ${fmtCost(p.budget)} (1–4 scale)`, p.region && p.region !== 'any' && `Region: ${p.region}`,
    p.interests?.length && `Interests: ${p.interests.join(', ')}`,
  ].filter(Boolean).join('\n');
  const res = await client.beta.messages.create({
    model: 'claude-opus-5-5',
    max_tokens: 16000,
    betas: ['server-side-fallback-2026-07-01'],
    fallbacks: 'default',
    output_config: { effort: 'medium', format: { type: 'json_schema', schema: SCHEMA } },
    system: SYSTEM,
    messages: [{ role: 'user', content: `Plan a trip.\n${wishes}` }],
  });
  if (res.stop_reason === 'refusal' || res.stop_reason === 'max_tokens') return null;
  const block = res.content.find(b => b.type === 'text');
  if (!block) return null;
  const out = JSON.parse(block.text);
  const picks = (out.picks || []).slice(0, 3).map(x => ({
    ...x,
    airport: places.info(String(x.airport || '').toUpperCase()) ? String(x.airport).toUpperCase() : '',
    country: String(x.country || '').toUpperCase().slice(0, 2),
    days: (x.days || []).slice(0, 21),
  }));
  return picks.length ? { summary: out.summary || '', picks, usage: res.usage } : null;
}

// Returns { ask } while a key detail is missing, else { picks, summary, source, prefs }.
// claude: false skips Claude (e.g. the person used up this month's credits); claudeNote says why.
async function plan({ text = '', answers = {}, home = '', skip = false, claude = true, claudeNote = null }) {
  const p = parsePrefs(text, answers);
  if (p.month == null) p.month = new Date().getMonth();
  const q = skip ? null : nextQuestion(p);
  if (q) return { ask: q, prefs: p };
  let source = 'guide', summary = '', picks = null, note = null, usage = null;
  if (keys.get('claude') && !claude) note = claudeNote;
  else if (keys.get('claude')) {
    try {
      const r = await claudePlan(text, p, home);
      if (r) { source = 'claude'; summary = r.summary; picks = r.picks; usage = r.usage; }
    } catch (e) {
      const why = e.status === 401 ? 'the Claude key was rejected; the admin can check it in Settings'
        : e.status === 429 ? 'Claude is busy right now' : e.status ? `error ${e.status}` : 'it took too long';
      note = `Claude wasn't available (${why}), so these come from Waypoint's built-in guide.`;
    }
  }
  let fit = null;
  if (!picks) {
    picks = guidePlan(p, home);
    // Asked for mild in the Caribbean in August: say nothing in the guide fits, rather than call these a fit.
    const feels = { warm: ['warm', 'hot'], mild: ['mild'], cold: ['cold', 'cool'] }[p.weather];
    if (feels && picks.length && !picks.some(x => feels.includes((String(x.weather).match(/highs, (\w+)/) || [])[1]))) {
      const where = { europe: ' in Europe', asia: ' in Asia', caribbean: ' in the Caribbean and Mexico', us: ' in the US', latam: ' in South and Central America' }[p.region] || '';
      const month = MONTHS[p.month][0].toUpperCase() + MONTHS[p.month].slice(1);
      fit = `Nothing in Waypoint’s travel guide${where} is ${p.weather} in ${month}, so here are the closest matches:`;
    }
  }
  return { source, summary, picks, prefs: p, note, usage, fit };
}

module.exports = { plan, parsePrefs, QUESTIONS, guidePlan };
