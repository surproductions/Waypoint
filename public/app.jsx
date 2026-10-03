const { useState, useMemo } = React;

/* ---------- settings storage ---------- */
const STORE_KEY = 'waypoint.settings.v1';
const DEFAULTS = {
  apiKey: '',
  minConnect: 45,
  maxLayover: 12,
  maxHours: 48,
  breadth: 12,
  homeAirport: 'ATL',
  homeAirline: 'DL',
};
function loadSettings() {
  try {
    return { ...DEFAULTS, ...JSON.parse(localStorage.getItem(STORE_KEY) || '{}') };
  } catch {
    return { ...DEFAULTS };
  }
}
function saveSettings(s) {
  try { localStorage.setItem(STORE_KEY, JSON.stringify(s)); } catch {}
}

/* ---------- helpers ---------- */
const pad = n => String(n).padStart(2, '0');
function todayISO(plusDays = 0) {
  const d = new Date();
  d.setDate(d.getDate() + plusDays);
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
}
function fmtDur(min) {
  const h = Math.floor(min / 60);
  const m = min % 60;
  return h ? `${h}h ${pad(m)}m` : `${m}m`;
}
function fmtDay(iso) {
  return new Date(iso + 'T12:00:00Z').toLocaleDateString('en-US', {
    weekday: 'short', month: 'short', day: 'numeric', timeZone: 'UTC',
  });
}
function dayDiff(a, b) {
  return Math.round((Date.parse(b + 'T00:00:00Z') - Date.parse(a + 'T00:00:00Z')) / 86400000);
}
const upper = v => v.toUpperCase().replace(/[^A-Z0-9]/g, '');
const stopsLabel = n => (n === 0 ? 'Nonstop' : `${n} stop${n > 1 ? 's' : ''}`);

async function api(path, params, apiKey, method = 'GET') {
  const qs = new URLSearchParams(
    Object.entries(params || {}).filter(([, v]) => v !== '' && v != null)
  ).toString();
  const res = await fetch(`${path}${qs ? '?' + qs : ''}`, {
    method,
    headers: apiKey ? { 'X-AirLabs-Key': apiKey } : {},
  });
  let data = {};
  try { data = await res.json(); } catch {}
  if (!res.ok) throw new Error(data.error || `Request failed (HTTP ${res.status}).`);
  return data;
}

/* ---------- airlines ---------- */
const AIRLINES = [
  { group: 'US airlines', list: [
    ['DL', 'Delta Air Lines'], ['AA', 'American Airlines'], ['UA', 'United Airlines'],
    ['WN', 'Southwest Airlines'], ['AS', 'Alaska Airlines'], ['B6', 'JetBlue'],
    ['NK', 'Spirit Airlines'], ['F9', 'Frontier Airlines'], ['G4', 'Allegiant Air'],
    ['MX', 'Breeze Airways'], ['SY', 'Sun Country Airlines'], ['HA', 'Hawaiian Airlines'],
  ] },
  { group: 'US regional (operating carriers)', list: [
    ['9E', 'Endeavor Air'], ['OO', 'SkyWest Airlines'], ['YX', 'Republic Airways'],
    ['MQ', 'Envoy Air'], ['OH', 'PSA Airlines'], ['PT', 'Piedmont Airlines'],
    ['YV', 'Mesa Airlines'], ['QX', 'Horizon Air'], ['ZW', 'Air Wisconsin'],
    ['C5', 'CommuteAir'], ['G7', 'GoJet Airlines'],
  ] },
  { group: 'Canada and Latin America', list: [
    ['AC', 'Air Canada'], ['WS', 'WestJet'], ['AM', 'Aeromexico'], ['Y4', 'Volaris'],
    ['VB', 'Viva Aerobus'], ['CM', 'Copa Airlines'], ['AV', 'Avianca'], ['LA', 'LATAM Airlines'],
  ] },
  { group: 'Europe', list: [
    ['EI', 'Aer Lingus'], ['AF', 'Air France'], ['OS', 'Austrian Airlines'],
    ['BA', 'British Airways'], ['SN', 'Brussels Airlines'], ['U2', 'easyJet'],
    ['AY', 'Finnair'], ['IB', 'Iberia'], ['FI', 'Icelandair'], ['AZ', 'ITA Airways'],
    ['KL', 'KLM'], ['LH', 'Lufthansa'], ['FR', 'Ryanair'], ['SK', 'SAS'],
    ['LX', 'Swiss'], ['TP', 'TAP Air Portugal'], ['TK', 'Turkish Airlines'],
    ['VS', 'Virgin Atlantic'],
  ] },
  { group: 'Middle East, Asia and Pacific', list: [
    ['NZ', 'Air New Zealand'], ['NH', 'ANA'], ['CX', 'Cathay Pacific'], ['EK', 'Emirates'],
    ['EY', 'Etihad Airways'], ['JL', 'Japan Airlines'], ['KE', 'Korean Air'],
    ['QF', 'Qantas'], ['QR', 'Qatar Airways'], ['SQ', 'Singapore Airlines'],
  ] },
];
const AIRLINE_NAMES = Object.fromEntries(AIRLINES.flatMap(g => g.list));
const airlineName = code => AIRLINE_NAMES[code] || code;

function AirlinePicker({ label, value, onChange, emptyLabel = 'Any airline' }) {
  const [other, setOther] = useState(Boolean(value) && !AIRLINE_NAMES[value]);
  return (
    <div className="field">
      <label className="field">
        <span>{label}</span>
        <select value={other ? '__other' : value}
          onChange={e => {
            const v = e.target.value;
            if (v === '__other') { setOther(true); onChange(''); }
            else { setOther(false); onChange(v); }
          }}>
          <option value="">{emptyLabel}</option>
          {AIRLINES.map(g => (
            <optgroup key={g.group} label={g.group}>
              {g.list.map(([code, name]) => <option key={code} value={code}>{name}</option>)}
            </optgroup>
          ))}
          <option value="__other">Other airline (enter code)…</option>
        </select>
      </label>
      {other && (
        <input value={value} maxLength={2} autoCapitalize="characters" autoCorrect="off"
          spellCheck="false" placeholder="2-letter code, e.g. WN" aria-label={`${label} code`}
          style={{ marginTop: 6 }} onChange={e => onChange(upper(e.target.value))} />
      )}
    </div>
  );
}

/* ---------- small pieces ---------- */
function Loading({ text }) {
  return (
    <div className="loading" role="status">
      <div className="bar" />
      {text}
    </div>
  );
}

function Stats({ stats, truncated }) {
  if (!stats) return null;
  return (
    <p className="meta-line">
      {stats.calls} new AirLabs request{stats.calls === 1 ? '' : 's'}, {stats.cached} from cache
      {truncated && <span className="warn-text"> (results trimmed to stay fast; narrow by airline for a complete list)</span>}
    </p>
  );
}

/* ---------- routes ---------- */
const STOP_OPTIONS = [
  { v: 0, label: 'Nonstop' },
  { v: 1, label: '1 stop' },
  { v: 2, label: '2 stops' },
  { v: 3, label: '3+ stops' },
];
const PAGE = 40;

function ItinCard({ it }) {
  const first = it.legs[0];
  const last = it.legs[it.legs.length - 1];
  const totalDays = dayDiff(first.depDate, last.arrDate);
  return (
    <article className="itin">
      <div className="itin-head">
        <div className="itin-total">{fmtDur(it.totalMin)}</div>
        <div className="itin-stops">
          {stopsLabel(it.stops)}
          {it.stops > 0 && ` via ${it.airports.slice(1, -1).join(', ')}`}
        </div>
      </div>
      <div className="itin-span">
        Leaves {fmtDay(first.depDate)} {first.depTime}, arrives {fmtDay(last.arrDate)} {last.arrTime}
        {last.arrUtc && ' UTC'}
        {totalDays > 0 && <sup>+{totalDays}</sup>}
      </div>
      <ol className="airway">
        {it.legs.map((l, i) => {
          const plus = dayDiff(first.depDate, l.arrDate);
          const lay = it.layovers[i];
          const nextLeg = it.legs[i + 1];
          const overnight = nextLeg && nextLeg.depDate !== l.arrDate;
          return (
            <React.Fragment key={i}>
              <li className="leg">
                <div className="leg-route">
                  <b>{l.dep}</b> {l.depTime}
                  <span className="to">to</span>
                  <b>{l.arr}</b> {l.arrTime}{l.arrUtc && ' UTC'}
                  {plus > 0 && <sup>+{plus}</sup>}
                </div>
                <div className="leg-meta">
                  <span className="flight">{AIRLINE_NAMES[l.airline] ? `${airlineName(l.airline)} ` : ''}{l.flight}</span>
                  <span>{fmtDur(l.duration)}</span>
                  {l.aircraft && <span>{l.aircraft}</span>}
                  {l.depTerminal && <span>Terminal {l.depTerminal}</span>}
                  {l.codeshareOf && <span>Codeshare of {l.codeshareOf}</span>}
                  {l.alsoSoldAs?.length > 0 && <span>Also sold as {l.alsoSoldAs.slice(0, 3).join(', ')}</span>}
                </div>
              </li>
              {lay && (
                <li className="layover">
                  {fmtDur(lay.minutes)} connection in {lay.airport}
                  {lay.minutes < 60 && <span className="tag warn">Tight</span>}
                  {overnight && <span className="tag">Overnight</span>}
                  {!overnight && lay.minutes >= 360 && <span className="tag">Long</span>}
                </li>
              )}
            </React.Fragment>
          );
        })}
        <li className="dest"><b>{last.arr}</b></li>
      </ol>
    </article>
  );
}

function ResultList({ data, stops, sort, query }) {
  const [shown, setShown] = useState(PAGE);
  const list = useMemo(() => {
    const filtered = data.itineraries.filter(it =>
      stops.includes(Math.min(it.stops, 3)));
    const sorted = [...filtered];
    if (sort === 'depart') sorted.sort((a, b) => a.depAbs - b.depAbs);
    else if (sort === 'stops') sorted.sort((a, b) => a.stops - b.stops || a.totalMin - b.totalMin);
    else sorted.sort((a, b) => a.totalMin - b.totalMin);
    return sorted;
  }, [data, stops, sort]);

  return (
    <>
      <Stats stats={data.stats} truncated={data.truncated} />
      {data.warnings?.length > 0 && (
        <p className="meta-line warn-text">{data.warnings.length} connecting airport lookup(s) failed and were skipped.</p>
      )}
      {list.length === 0 ? (
        <div className="empty">
          No itineraries from {query.from} to {query.to} matched these stops within {query.maxHours} hours.
          Try adding more stops, raising the max layover in Settings, or removing the airline filter.
        </div>
      ) : (
        <>
          {list.slice(0, shown).map(it => <ItinCard key={it.id} it={it} />)}
          {shown < list.length && (
            <button className="secondary more" onClick={() => setShown(s => s + PAGE)}>
              Show {Math.min(PAGE, list.length - shown)} more of {list.length - shown}
            </button>
          )}
        </>
      )}
    </>
  );
}

function RoutesTab({ settings }) {
  const [from, setFrom] = useState(settings.homeAirport || '');
  const [to, setTo] = useState('');
  const [depart, setDepart] = useState(todayISO());
  const [roundTrip, setRoundTrip] = useState(false);
  const [ret, setRet] = useState(todayISO(7));
  const [stops, setStops] = useState([0, 1]);
  const [airline, setAirline] = useState('');
  const [sort, setSort] = useState('duration');
  const [state, setState] = useState({ status: 'idle' });
  const [direction, setDirection] = useState('out');

  const toggleStop = v =>
    setStops(s => (s.includes(v) ? (s.length > 1 ? s.filter(x => x !== v) : s) : [...s, v].sort()));

  const counts = useMemo(() => {
    const d = state.status === 'done' ? (direction === 'out' ? state.out : state.back) : null;
    if (!d) return null;
    const c = [0, 0, 0, 0];
    d.itineraries.forEach(it => c[Math.min(it.stops, 3)]++);
    return c;
  }, [state, direction]);

  async function search(e) {
    e.preventDefault();
    if (from.length !== 3 || to.length !== 3) {
      setState({ status: 'error', message: 'Enter 3-letter airport codes for From and To, like ATL and LHR.' });
      return;
    }
    if (roundTrip && ret < depart) {
      setState({ status: 'error', message: 'The return date needs to be on or after the departure date.' });
      return;
    }
    const maxStops = Math.max(...stops);
    const common = {
      maxStops,
      maxHours: settings.maxHours,
      minConnect: settings.minConnect,
      maxLayover: settings.maxLayover,
      breadth: settings.breadth,
      airline,
    };
    setState({
      status: 'loading',
      message: maxStops >= 2
        ? 'Searching connections. Multi-stop searches can take up to a minute the first time; repeats come from cache.'
        : 'Searching routes…',
    });
    try {
      const [out, back] = await Promise.all([
        api('/api/search', { ...common, from, to, date: depart }, settings.apiKey),
        roundTrip ? api('/api/search', { ...common, from: to, to: from, date: ret }, settings.apiKey) : null,
      ]);
      setDirection('out');
      setState({ status: 'done', out, back, query: { from, to, depart, ret, roundTrip, maxHours: settings.maxHours } });
    } catch (err) {
      setState({ status: 'error', message: err.message });
    }
  }

  const q = state.query;
  const current = state.status === 'done' ? (direction === 'out' ? state.out : state.back) : null;
  const currentQuery = q && (direction === 'out'
    ? { from: q.from, to: q.to, date: q.depart, maxHours: q.maxHours }
    : { from: q.to, to: q.from, date: q.ret, maxHours: q.maxHours });

  return (
    <>
      <form className="panel" onSubmit={search}>
        <div className="pair">
          <label className="field">
            <span>From</span>
            <input className="code-input" value={from} maxLength={3} autoCapitalize="characters"
              autoCorrect="off" spellCheck="false" placeholder="ATL"
              onChange={e => setFrom(upper(e.target.value))} />
          </label>
          <button type="button" className="swap" aria-label="Swap From and To"
            onClick={() => { setFrom(to); setTo(from); }}>
            <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
              <path d="M7 4 3 8l4 4" /><path d="M3 8h14" /><path d="m17 20 4-4-4-4" /><path d="M21 16H7" />
            </svg>
          </button>
          <label className="field">
            <span>To</span>
            <input className="code-input" value={to} maxLength={3} autoCapitalize="characters"
              autoCorrect="off" spellCheck="false" placeholder="LHR"
              onChange={e => setTo(upper(e.target.value))} />
          </label>
        </div>

        <label className="check">
          <input type="checkbox" checked={roundTrip} onChange={e => setRoundTrip(e.target.checked)} />
          Round trip
        </label>

        <div className={roundTrip ? 'row' : 'row single'}>
          <label className="field">
            <span>Departing</span>
            <input type="date" value={depart} onChange={e => setDepart(e.target.value)} />
          </label>
          {roundTrip && (
            <label className="field">
              <span>Returning</span>
              <input type="date" value={ret} min={depart} onChange={e => setRet(e.target.value)} />
            </label>
          )}
        </div>

        <div className="block">
          <span className="lbl" id="stops-label">Stops</span>
          <div className="chips" role="group" aria-labelledby="stops-label">
            {STOP_OPTIONS.map(o => (
              <button type="button" key={o.v} className="chip" aria-pressed={stops.includes(o.v)}
                onClick={() => toggleStop(o.v)}>
                {o.label}
                {counts && <span className="count">{counts[o.v]}</span>}
              </button>
            ))}
          </div>
          <p className="hint">3+ searches up to 3 connections. Total trip time is capped at {settings.maxHours} hours.</p>
        </div>

        <div className="row">
          <AirlinePicker label="Airline" value={airline} onChange={setAirline} />
          <label className="field">
            <span>Sort by</span>
            <select value={sort} onChange={e => setSort(e.target.value)}>
              <option value="duration">Shortest trip</option>
              <option value="depart">Earliest departure</option>
              <option value="stops">Fewest stops</option>
            </select>
          </label>
        </div>

        <button className="primary" type="submit" disabled={state.status === 'loading' || !settings.apiKey}>
          {state.status === 'loading' ? 'Searching…' : 'Search routes'}
        </button>
      </form>

      {state.status === 'loading' && <Loading text={state.message} />}
      {state.status === 'error' && <div className="error" role="alert">{state.message}</div>}

      {state.status === 'done' && (
        <section aria-live="polite">
          {q.roundTrip && (
            <div className="segmented" role="tablist">
              <button role="tab" aria-selected={direction === 'out'} onClick={() => setDirection('out')}>
                {q.from} to {q.to}, {fmtDay(q.depart)}
              </button>
              <button role="tab" aria-selected={direction === 'back'} onClick={() => setDirection('back')}>
                {q.to} to {q.from}, {fmtDay(q.ret)}
              </button>
            </div>
          )}
          <div className="results-head">
            <h2>{currentQuery.from} to {currentQuery.to}</h2>
            <span className="meta-line">{fmtDay(currentQuery.date)}</span>
          </div>
          <ResultList key={direction + current.stats?.ms} data={current} stops={stops} sort={sort} query={currentQuery} />
        </section>
      )}
    </>
  );
}

/* ---------- airline departures ---------- */
function statusText(live) {
  if (!live) return null;
  if (live.status === 'cancelled') return { text: 'Cancelled', cls: 'warn-text' };
  if (live.actual) return { text: `Departed ${live.actual}`, cls: 'ok-text' };
  if (live.delayed) return { text: `Delayed ${live.delayed}m${live.estimated ? `, est. ${live.estimated}` : ''}`, cls: 'warn-text' };
  if (live.status === 'active') return { text: 'In the air', cls: 'ok-text' };
  if (live.status === 'landed') return { text: 'Landed', cls: 'ok-text' };
  return { text: 'On time', cls: 'ok-text' };
}

function DeparturesTab({ settings }) {
  const [airport, setAirport] = useState(settings.homeAirport || 'ATL');
  const [airline, setAirline] = useState(settings.homeAirline || 'DL');
  const [date, setDate] = useState(todayISO());
  const [filter, setFilter] = useState('');
  const [state, setState] = useState({ status: 'idle' });

  async function load(e) {
    e.preventDefault();
    if (airport.length !== 3) {
      setState({ status: 'error', message: 'Enter a 3-letter airport code, like ATL.' });
      return;
    }
    setState({ status: 'loading' });
    try {
      const data = await api('/api/departures', { airport, airline, date }, settings.apiKey);
      setState({ status: 'done', data, query: { airport, airline, date } });
    } catch (err) {
      setState({ status: 'error', message: err.message });
    }
  }

  const groups = useMemo(() => {
    if (state.status !== 'done') return [];
    const f = filter.trim().toUpperCase();
    const rows = state.data.flights.filter(x =>
      !f || x.arr.includes(f) || x.flight.replace(/\s/g, '').includes(f.replace(/\s/g, '')));
    const map = new Map();
    rows.forEach(r => {
      const h = r.depTime.slice(0, 2);
      if (!map.has(h)) map.set(h, []);
      map.get(h).push(r);
    });
    return [...map.entries()];
  }, [state, filter]);

  const total = state.status === 'done' ? state.data.flights.length : 0;
  const q = state.query;

  return (
    <>
      <form className="panel" onSubmit={load}>
        <div className="row">
          <label className="field">
            <span>Airport</span>
            <input className="code-input" value={airport} maxLength={3} autoCapitalize="characters"
              autoCorrect="off" spellCheck="false" placeholder="ATL"
              onChange={e => setAirport(upper(e.target.value))} />
          </label>
          <AirlinePicker label="Airline" value={airline} onChange={setAirline} emptyLabel="All airlines" />
        </div>
        <div className="row single">
          <label className="field">
            <span>Date</span>
            <input type="date" value={date} onChange={e => setDate(e.target.value)} />
          </label>
        </div>
        <p className="hint">Choose All airlines to see every carrier. At busy airports that uses more AirLabs requests.</p>
        <button className="primary" type="submit" disabled={state.status === 'loading' || !settings.apiKey}>
          {state.status === 'loading' ? 'Loading…' : 'Show departures'}
        </button>
      </form>

      {state.status === 'loading' && <Loading text="Loading the departure schedule…" />}
      {state.status === 'error' && <div className="error" role="alert">{state.message}</div>}

      {state.status === 'done' && (
        <section aria-live="polite">
          <div className="results-head">
            <h2>{q.airline ? airlineName(q.airline) : 'All airlines'} from {q.airport}</h2>
            <span className="meta-line">{fmtDay(q.date)}</span>
          </div>
          <p className="meta-line">
            {total} scheduled departure{total === 1 ? '' : 's'}
            {state.data.live ? ', with live status for today' : ''}
          </p>
          <Stats stats={state.data.stats} truncated={state.data.truncated} />
          {total > 0 && (
            <label className="field" style={{ marginBottom: 6 }}>
              <span>Filter by destination or flight</span>
              <input value={filter} autoCapitalize="characters" autoCorrect="off" spellCheck="false"
                placeholder="e.g. LAX or DL1234" onChange={e => setFilter(e.target.value)} />
            </label>
          )}
          {total === 0 && (
            <div className="empty">
              No {q.airline ? airlineName(q.airline) + ' ' : ''}departures from {q.airport} are scheduled on {fmtDay(q.date)}. Check the airport code, or choose All airlines to see every carrier.
            </div>
          )}
          {groups.map(([hour, rows]) => (
            <div key={hour}>
              <h3 className="hour">{hour}:00</h3>
              {rows.map(f => {
                const st = statusText(f.live);
                return (
                  <div className="dep-row" key={f.flight + f.depTime}>
                    <div className="dep-time">{f.depTime}</div>
                    <div>
                      <div className="dep-dest">{f.arr}</div>
                      <div className="dep-sub">
                        {f.flight}
                        {!q.airline && AIRLINE_NAMES[f.airline] && ` ${airlineName(f.airline)}`}
                        {f.aircraft && `, ${f.aircraft}`}
                        {f.live?.gate && `, gate ${f.live.gate}`}
                        {!f.live?.gate && f.depTerminal && `, terminal ${f.depTerminal}`}
                        {f.codeshareOf && `, codeshare of ${f.codeshareOf}`}
                        {f.alsoSoldAs?.length > 0 && `, also ${f.alsoSoldAs.slice(0, 2).join(', ')}`}
                      </div>
                      {st && <div className={`status ${st.cls}`}>{st.text}</div>}
                    </div>
                    <div className="dep-right">
                      <div className="arrive">
                        {f.arrTime}{f.arrUtc && ' UTC'}{f.arrDays > 0 && <sup>+{f.arrDays}</sup>}
                      </div>
                      {fmtDur(f.duration)}
                    </div>
                  </div>
                );
              })}
            </div>
          ))}
        </section>
      )}
    </>
  );
}

/* ---------- settings ---------- */
function NumberField({ label, value, min, max, hint, onChange }) {
  return (
    <label className="field">
      <span>{label}</span>
      <input type="number" inputMode="numeric" min={min} max={max} value={value}
        onChange={e => onChange(e.target.value === '' ? '' : Number(e.target.value))}
        onBlur={e => {
          const n = Number(e.target.value);
          onChange(Number.isFinite(n) && e.target.value !== '' ? Math.min(max, Math.max(min, Math.round(n))) : min);
        }} />
      {hint && <span className="hint">{hint}</span>}
    </label>
  );
}

function SettingsTab({ settings, update }) {
  const [reveal, setReveal] = useState(false);
  const [check, setCheck] = useState(null);
  const [cacheMsg, setCacheMsg] = useState('');

  async function testKey() {
    setCheck({ status: 'loading' });
    try {
      await api('/api/check-key', {}, settings.apiKey);
      setCheck({ status: 'ok', text: 'Key works. AirLabs accepted it.' });
    } catch (err) {
      setCheck({ status: 'error', text: err.message });
    }
  }
  async function clearCache() {
    try {
      const r = await api('/api/cache', {}, '', 'DELETE');
      setCacheMsg(`Cleared ${r.cleared} saved lookup${r.cleared === 1 ? '' : 's'}.`);
    } catch (err) {
      setCacheMsg(err.message);
    }
  }

  return (
    <>
      <section className="panel">
        <h2>AirLabs API key</h2>
        <p>Saved only in this browser on this device. Get a key from your airlabs.co account dashboard.</p>
        <div className="key-row">
          <input type={reveal ? 'text' : 'password'} value={settings.apiKey} autoCapitalize="off"
            autoCorrect="off" spellCheck="false" placeholder="Paste your API key"
            aria-label="AirLabs API key"
            onChange={e => { update({ apiKey: e.target.value.trim() }); setCheck(null); }} />
          <button type="button" className="secondary" onClick={() => setReveal(r => !r)}>
            {reveal ? 'Hide' : 'Show'}
          </button>
        </div>
        <div className="actions">
          <button type="button" className="secondary" disabled={!settings.apiKey || check?.status === 'loading'} onClick={testKey}>
            {check?.status === 'loading' ? 'Testing…' : 'Test key'}
          </button>
          {check?.text && <span className={check.status === 'ok' ? 'ok-text' : 'warn-text'}>{check.text}</span>}
        </div>
      </section>

      <section className="panel">
        <h2>Connections</h2>
        <p>Used by route searches.</p>
        <div className="row">
          <NumberField label="Minimum connection (min)" min={15} max={360} value={settings.minConnect}
            onChange={v => update({ minConnect: v })} />
          <NumberField label="Maximum layover (hours)" min={1} max={36} value={settings.maxLayover}
            onChange={v => update({ maxLayover: v })} />
        </div>
        <div className="row">
          <NumberField label="Max total trip (hours)" min={1} max={48} value={settings.maxHours}
            onChange={v => update({ maxHours: v })} />
          <NumberField label="Connecting airports to check" min={2} max={40} value={settings.breadth}
            hint="For 2+ stops. Higher finds more options but uses more API requests."
            onChange={v => update({ breadth: v })} />
        </div>
      </section>

      <section className="panel">
        <h2>Defaults</h2>
        <p>Pre-filled when the app opens.</p>
        <div className="row">
          <label className="field">
            <span>Home airport</span>
            <input className="code-input" value={settings.homeAirport} maxLength={3}
              autoCapitalize="characters" autoCorrect="off" spellCheck="false"
              onChange={e => update({ homeAirport: upper(e.target.value) })} />
          </label>
          <AirlinePicker label="Usual airline" value={settings.homeAirline} emptyLabel="None"
            onChange={v => update({ homeAirline: v })} />
        </div>
      </section>

      <section className="panel">
        <h2>Saved lookups</h2>
        <p>Route data is cached on the server for 12 hours to save your AirLabs quota.</p>
        <div className="actions">
          <button type="button" className="secondary" onClick={clearCache}>Clear cache</button>
          {cacheMsg && <span className="meta-line">{cacheMsg}</span>}
        </div>
      </section>
    </>
  );
}

/* ---------- shell ---------- */
const TABS = [
  {
    id: 'routes', label: 'Routes', title: 'Find routes and connections',
    icon: <path d="M5 19c3-9 11-5 14-14M5 19a2 2 0 1 0 0-.01M19 5a2 2 0 1 0 0-.01" />,
  },
  {
    id: 'departures', label: 'Departures', title: 'Airline departures by airport',
    icon: <path d="M3 20h18M4 14l3.5 1.5L17 11c1.5-.6 3 .2 3 1s-1 1.4-2 1.8L8 18l-4-4Zm6-5L7 5l2-.5 5 3.5" />,
  },
  {
    id: 'settings', label: 'Settings', title: 'API key and preferences',
    icon: <path d="M4 6h10M18 6h2M4 12h4M12 12h8M4 18h12M20 18h0M16 4v4M10 10v4M18 16v4" />,
  },
];

function App() {
  const [settings, setSettings] = useState(loadSettings);
  const [tab, setTab] = useState(() => (loadSettings().apiKey ? 'routes' : 'settings'));
  const update = patch => setSettings(s => {
    const next = { ...s, ...patch };
    saveSettings(next);
    return next;
  });
  const active = TABS.find(t => t.id === tab);

  return (
    <div className="app">
      <header className="top">
        <h1>Waypoint</h1>
        <p>{active.title}</p>
      </header>
      <main>
        {!settings.apiKey && tab !== 'settings' && (
          <div className="notice">
            Add your AirLabs API key in <button className="link" onClick={() => setTab('settings')}>Settings</button> to start searching.
          </div>
        )}
        <div hidden={tab !== 'routes'}><RoutesTab settings={settings} /></div>
        <div hidden={tab !== 'departures'}><DeparturesTab settings={settings} /></div>
        <div hidden={tab !== 'settings'}><SettingsTab settings={settings} update={update} /></div>
      </main>
      <nav className="tabbar" aria-label="Sections">
        {TABS.map(t => (
          <button key={t.id} aria-current={tab === t.id ? 'page' : undefined} onClick={() => setTab(t.id)}>
            <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
              {t.icon}
            </svg>
            {t.label}
          </button>
        ))}
      </nav>
    </div>
  );
}

ReactDOM.createRoot(document.getElementById('root')).render(<App />);
