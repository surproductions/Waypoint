const { useState, useMemo, useEffect } = React;
const APP_VERSION = '2026-10-03.9';

/* ---------- settings storage ---------- */
const STORE_KEY = 'waypoint.settings.v1';
const DEFAULTS = {
  apiKey: '',
  adbKey: '',
  minConnect: 45,
  maxLayover: 12,
  maxHours: 48,
  breadth: 12,
  homeAirport: 'ATL',
  homeAirline: 'DL',
  connect: 'any',
  hideDeparted: true,
  maxAgeDays: 60,
  verifyRoutes: true,
  loadsUrl: '',
  v: 2,
};
function loadSettings() {
  try {
    const saved = JSON.parse(localStorage.getItem(STORE_KEY) || '{}');
    // v2: "Any airlines" became the default for connections.
    if ((saved.v || 1) < 2) { saved.connect = 'any'; saved.v = 2; }
    return { ...DEFAULTS, ...saved };
  } catch {
    return { ...DEFAULTS };
  }
}
function saveSettings(s) {
  try { localStorage.setItem(STORE_KEY, JSON.stringify(s)); } catch {}
}

/* ---------- remembered screen state ----------
 * Each tab keeps its form and results in localStorage, so switching to
 * Delta's tool and back (even if iOS reloads the page) lands you where you were.
 */
const STATE_KEY = 'waypoint.screen.';
function usePersisted(key, initial) {
  const [value, setValue] = useState(() => {
    try {
      const raw = localStorage.getItem(STATE_KEY + key);
      if (raw == null) return typeof initial === 'function' ? initial() : initial;
      const v = JSON.parse(raw);
      // Never come back to a spinner; a search in flight is lost on reload.
      return v && v.status === 'loading' ? { status: 'idle' } : v;
    } catch {
      return typeof initial === 'function' ? initial() : initial;
    }
  });
  useEffect(() => {
    try { localStorage.setItem(STATE_KEY + key, JSON.stringify(value)); } catch {}
  }, [key, value]);
  return [value, setValue];
}

// Runs an effect when a value changes, but not on first render.
function useOnChange(fn, deps) {
  const first = React.useRef(true);
  useEffect(() => {
    if (first.current) { first.current = false; return; }
    fn();
  }, deps);
}

/* ---------- Delta loads shortcut ---------- */
const legKey = (flight, date) => `leg-${flight}-${date}`;
function LoadsButton({ flight, date, onLoads, compact }) {
  return (
    <button type="button" className={compact ? 'loads-btn compact' : 'loads-btn'}
      onClick={ev => { ev.stopPropagation(); onLoads(); }}
      aria-label={`Check loads for ${flight} in Delta's tool`}>
      Loads
    </button>
  );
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

async function api(path, params, apiKey, method = 'GET', extraHeaders = {}) {
  const qs = new URLSearchParams(
    Object.entries(params || {}).filter(([, v]) => v !== '' && v != null)
  ).toString();
  const res = await fetch(`${path}${qs ? '?' + qs : ''}`, {
    method,
    headers: { ...(apiKey ? { 'X-AirLabs-Key': apiKey } : {}), ...extraHeaders },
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
  const [otherMode, setOther] = useState(false);
  const other = otherMode || (Boolean(value) && !AIRLINE_NAMES[value]);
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

function ItinCard({ it, onOpenFlight, onLoads, lastLoads }) {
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
              <li className="leg" id={legKey(l.flight, l.depDate)}>
                <div className="leg-route">
                  <b>{l.dep}</b> {l.depTime}
                  <span className="to">to</span>
                  <b>{l.arr}</b> {l.arrTime}{l.arrUtc && ' UTC'}
                  {plus > 0 && <sup>+{plus}</sup>}
                </div>
                <div className="leg-meta">
                  <button type="button" className="flight-link" onClick={() => onOpenFlight(l.flight, l.depDate)}>
                    {AIRLINE_NAMES[l.airline] ? `${airlineName(l.airline)} ` : ''}{l.flight}
                  </button>
                  <LoadsButton flight={l.flight} date={l.depDate} compact
                    onLoads={() => onLoads({ flight: l.flight, date: l.depDate, dep: l.dep, arr: l.arr, time: l.depTime })} />
                  {lastLoads && lastLoads.flight === l.flight && lastLoads.date === l.depDate && (
                    <span className="ok-text">Loads checked</span>
                  )}
                  <span>{fmtDur(l.duration)}</span>
                  {l.aircraft && <span>{l.aircraft}</span>}
                  {l.depTerminal && <span>Terminal {l.depTerminal}</span>}
                  {l.codeshareOf && <span>Operated as {l.codeshareOf}</span>}
                  {l.alsoSoldAs?.length > 0 && <span>Also sold as {l.alsoSoldAs.slice(0, 3).join(', ')}</span>}
                  {l.verified === 'corrected' && (
                    <span className="warn-text">Time corrected from airline schedule (AirLabs had {l.airlabsDep})</span>
                  )}
                  {l.verified === 'match' && <span className="ok-text">On airline schedule</span>}
                  {l.updated && Date.now() - Date.parse(l.updated) > 30 * 86400000 && (
                    <span className="warn-text">Schedule data from {fmtDay(l.updated)}</span>
                  )}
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

function ResultList({ data, stops, sort, query, onOpenFlight, onLoads, lastLoads }) {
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
      {data.verify && !data.verify.error && (
        <p className="meta-line ok-text">
          Checked against the airline's schedule for this date
          {data.verify.corrected ? `, corrected ${data.verify.corrected} time${data.verify.corrected === 1 ? '' : 's'}` : ''}
          {data.verify.removed ? `, removed ${data.verify.removed} trip${data.verify.removed === 1 ? '' : 's'} with flights that don't operate that day` : ''}.
        </p>
      )}
      {data.verify?.error && (
        <p className="meta-line warn-text">Couldn't check the airline's schedule: {data.verify.error}</p>
      )}
      {data.staleSkipped > 0 && (
        <p className="meta-line">
          Hid {data.staleSkipped} flight{data.staleSkipped === 1 ? '' : 's'} whose schedule AirLabs hasn't updated
          in {query.maxAgeDays}+ days. These are often retimed or discontinued. Change this in Settings.
        </p>
      )}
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
          {list.slice(0, shown).map(it => <ItinCard key={it.id} it={it} onOpenFlight={onOpenFlight} onLoads={onLoads} lastLoads={lastLoads} />)}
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

function RoutesTab({ settings, onOpenFlight, onLoads, lastLoads }) {
  const [from, setFrom] = usePersisted('r.from', settings.homeAirport || '');
  const [to, setTo] = usePersisted('r.to', '');
  const [depart, setDepart] = usePersisted('r.depart', todayISO());
  const [roundTrip, setRoundTrip] = usePersisted('r.round', false);
  const [ret, setRet] = usePersisted('r.ret', todayISO(7));
  const [stops, setStops] = usePersisted('r.stops', [0, 1]);
  const [airline, setAirline] = usePersisted('r.airline', settings.homeAirline || '');
  const [sort, setSort] = usePersisted('r.sort', 'depart');
  // Follow the defaults when they change in Settings.
  useOnChange(() => setAirline(settings.homeAirline || ''), [settings.homeAirline]);
  useOnChange(() => { if (settings.homeAirport) setFrom(settings.homeAirport); }, [settings.homeAirport]);
  const [state, setState] = usePersisted('r.state', { status: 'idle' });
  const [direction, setDirection] = usePersisted('r.dir', 'out');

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
    const adbHeader = settings.adbKey ? { 'X-ADB-Key': settings.adbKey } : {};
    const common = {
      maxStops,
      maxHours: settings.maxHours,
      minConnect: settings.minConnect,
      maxLayover: settings.maxLayover,
      breadth: settings.breadth,
      airline,
      connect: settings.connect,
      hideDeparted: settings.hideDeparted ? '1' : '0',
      maxAgeDays: settings.maxAgeDays,
      verify: settings.verifyRoutes ? '1' : '0',
    };
    setState({
      status: 'loading',
      message: maxStops >= 2
        ? 'Searching connections. Multi-stop searches can take up to a minute the first time; repeats come from cache.'
        : 'Searching routes…',
    });
    try {
      const [out, back] = await Promise.all([
        api('/api/search', { ...common, from, to, date: depart }, settings.apiKey, 'GET', adbHeader),
        roundTrip ? api('/api/search', { ...common, from: to, to: from, date: ret }, settings.apiKey, 'GET', adbHeader) : null,
      ]);
      setDirection('out');
      setState({ status: 'done', out, back, query: { from, to, depart, ret, roundTrip, maxHours: settings.maxHours, maxAgeDays: settings.maxAgeDays } });
    } catch (err) {
      setState({ status: 'error', message: err.message });
    }
  }

  const q = state.query;
  const current = state.status === 'done' ? (direction === 'out' ? state.out : state.back) : null;
  const currentQuery = q && (direction === 'out'
    ? { from: q.from, to: q.to, date: q.depart, maxHours: q.maxHours, maxAgeDays: q.maxAgeDays }
    : { from: q.to, to: q.from, date: q.ret, maxHours: q.maxHours, maxAgeDays: q.maxAgeDays });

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
          <p className="hint">
            3+ searches up to 3 connections, {settings.maxHours} hours max.{' '}
            {settings.connect === 'airline' ? 'Connections stay on one airline.'
              : settings.connect === 'alliance' ? 'Connections stay within one alliance and its partners.'
              : 'Connections can mix any airlines.'}
          </p>
        </div>

        <div className="row">
          <AirlinePicker label="Airline" value={airline} onChange={setAirline} />
          <label className="field">
            <span>Sort by</span>
            <select value={sort} onChange={e => setSort(e.target.value)}>
              <option value="depart">Earliest departure</option>
              <option value="duration">Shortest trip</option>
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
          <ResultList key={direction + current.stats?.ms} data={current} stops={stops} sort={sort} query={currentQuery} onOpenFlight={onOpenFlight} onLoads={onLoads} lastLoads={lastLoads} />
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

const TIME_WINDOWS = [
  ['All day', '', ''],
  ['Morning', '05:00', '11:59'],
  ['Afternoon', '12:00', '16:59'],
  ['Evening', '17:00', '20:59'],
  ['Night', '21:00', '04:59'],
];

function DeparturesTab({ settings, onOpenFlight, onLoads, lastLoads }) {
  const [airport, setAirport] = usePersisted('d.airport', settings.homeAirport || 'ATL');
  const [airline, setAirline] = usePersisted('d.airline', settings.homeAirline || 'DL');
  const [date, setDate] = usePersisted('d.date', todayISO());
  const [filter, setFilter] = usePersisted('d.filter', '');
  const [after, setAfter] = usePersisted('d.after', '');
  const [before, setBefore] = usePersisted('d.before', '');
  const [state, setState] = usePersisted('d.state', { status: 'idle' });

  async function load(e) {
    e.preventDefault();
    if (airport.length !== 3) {
      setState({ status: 'error', message: 'Enter a 3-letter airport code, like ATL.' });
      return;
    }
    setState({ status: 'loading' });
    try {
      const data = await api('/api/departures', { airport, airline, date, after, before, maxAgeDays: settings.maxAgeDays }, settings.apiKey, 'GET',
        settings.adbKey ? { 'X-ADB-Key': settings.adbKey } : {});
      setState({ status: 'done', data, query: { airport, airline, date, after, before } });
    } catch (err) {
      setState({ status: 'error', message: err.message });
    }
  }

  const groups = useMemo(() => {
    if (state.status !== 'done') return [];
    const f = filter.trim().toUpperCase();
    const { after: a, before: b } = state.query;
    const inWindow = t => {
      if (!t || (!a && !b)) return true;
      if (a && b && b < a) return t >= a || t <= b; // overnight window
      return (!a || t >= a) && (!b || t <= b);
    };
    const rows = state.data.flights.filter(x =>
      inWindow(x.depTime) &&
      (!f || x.arr.includes(f) || x.flight.replace(/\s/g, '').includes(f.replace(/\s/g, ''))));
    const map = new Map();
    rows.forEach(r => {
      const h = r.depTime.slice(0, 2);
      if (!map.has(h)) map.set(h, []);
      map.get(h).push(r);
    });
    return [...map.entries()];
  }, [state, filter]);

  const total = state.status === 'done' ? state.data.flights.length : 0;
  const shownCount = groups.reduce((n, [, rows]) => n + rows.length, 0);
  const setWindow = (a, b) => { setAfter(a); setBefore(b); };
  const isWindow = (a, b) => after === a && before === b;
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
        <div className="block">
          <span className="lbl" id="time-label">Departure time</span>
          <div className="chips" role="group" aria-labelledby="time-label">
            {TIME_WINDOWS.map(([label, a, b]) => (
              <button type="button" key={label} className="chip" aria-pressed={isWindow(a, b)}
                onClick={() => setWindow(a, b)}>{label}</button>
            ))}
          </div>
        </div>
        <div className="row">
          <label className="field">
            <span>Leaving after</span>
            <input type="time" value={after} onChange={e => setAfter(e.target.value)} />
          </label>
          <label className="field">
            <span>Leaving before</span>
            <input type="time" value={before} onChange={e => setBefore(e.target.value)} />
          </label>
        </div>
        <p className="hint">
          {settings.adbKey
            ? 'Times are local to the airport. Each 12 hours of the window uses one AeroDataBox request.'
            : 'Times are local to the airport.'}
        </p>
        <button className="primary" type="submit"
          disabled={state.status === 'loading' || (!settings.apiKey && !settings.adbKey)}>
          {state.status === 'loading' ? 'Loading…' : 'Show departures'}
        </button>
      </form>

      {state.status === 'loading' && <Loading text="Loading the departure schedule…" />}
      {state.status === 'error' && <div className="error" role="alert">{state.message}</div>}

      {state.status === 'done' && (
        <section aria-live="polite">
          <div className="results-head">
            <h2>{q.airline ? airlineName(q.airline) : 'All airlines'} from {q.airport}</h2>
            <span className="meta-line">
              {fmtDay(q.date)}{(q.after || q.before) && `, ${q.after || '00:00'} to ${q.before || '23:59'}`}
            </span>
          </div>
          <p className="meta-line">
            Tap a flight for details. {total} scheduled departure{total === 1 ? '' : 's'}
            {state.data.live ? ', with live status for today' : ''}
          </p>
          {state.data.provider === 'AeroDataBox' ? (
            <p className="meta-line">
              From AeroDataBox: {state.data.stats.adb || 0} new request{state.data.stats.adb === 1 ? '' : 's'}
              {state.data.stats.cached ? ', from cache' : ''}
            </p>
          ) : (
            <Stats stats={state.data.stats} />
          )}
          {state.data.staleSkipped > 0 && (
            <p className="meta-line">
              Hid {state.data.staleSkipped} flight{state.data.staleSkipped === 1 ? '' : 's'} with outdated AirLabs
              schedules (not updated in {settings.maxAgeDays}+ days).
            </p>
          )}
          {state.data.freeCap && (
            <div className="error" role="alert">
              AirLabs' free plan only returns 50 flights per search, so this list is incomplete.
              Add a free AeroDataBox key in Settings to see every departure.
            </div>
          )}
          {state.data.truncated && !state.data.freeCap && (
            <div className="error" role="alert">
              AirLabs stopped sending results partway through
              {state.data.reachedDest ? ` (destinations up to ${state.data.reachedDest})` : ''}, so some
              flights are missing. Add an AeroDataBox key in Settings to see every departure.
            </div>
          )}
          {total > 0 && (
            <div className="panel filters">
              <label className="field">
                <span>Filter by destination or flight</span>
                <input value={filter} autoCapitalize="characters" autoCorrect="off" spellCheck="false"
                  placeholder="e.g. LAX or DL1234" onChange={e => setFilter(e.target.value)} />
              </label>
              <p className="hint">
                Showing {shownCount} of {total}.{' '}
                {filter && (
                  <button type="button" className="link" onClick={() => setFilter('')}>Clear filter</button>
                )}
              </p>
            </div>
          )}
          {total > 0 && shownCount === 0 && (
            <div className="empty">No departures match these filters.</div>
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
                  <div className="dep-item" key={f.flight + f.depTime} id={legKey(f.flight, q.date)}>
                  <button type="button" className="dep-row"
                    onClick={() => onOpenFlight(f.flight, q.date)}>
                    <div className="dep-time">{f.depTime}</div>
                    <div>
                      <div className="dep-dest">{f.arr}</div>
                      <div className="dep-sub">
                        {f.flight}
                        {!q.airline && AIRLINE_NAMES[f.airline] && ` ${airlineName(f.airline)}`}
                        {f.aircraft && `, ${f.aircraft}`}
                        {f.live?.gate && `, gate ${f.live.gate}`}
                        {!f.live?.gate && f.depTerminal && `, terminal ${f.depTerminal}`}
                        {f.codeshareOf && `, operated as ${f.codeshareOf}`}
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
                  </button>
                  <div className="dep-loads">
                    <LoadsButton flight={f.flight} date={q.date}
                      onLoads={() => onLoads({ flight: f.flight, date: q.date, dep: q.airport, arr: f.arr, time: f.depTime })} />
                    {lastLoads && lastLoads.flight === f.flight && lastLoads.date === q.date && (
                      <span className="ok-text">Checked</span>
                    )}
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

/* ---------- flight details ---------- */
const STATUS = {
  scheduled: 'Scheduled', active: 'In the air', 'en-route': 'In the air', landed: 'Landed',
  cancelled: 'Cancelled', diverted: 'Diverted', incident: 'Incident',
};
const CAT_HINT = {
  VFR: 'Good visibility',
  MVFR: 'Somewhat reduced visibility or low clouds',
  IFR: 'Low clouds or poor visibility',
  LIFR: 'Very low clouds or very poor visibility',
};

function fmtWind(dir, kt, gust, variable) {
  if (kt == null) return null;
  if (kt === 0) return 'Calm';
  const from = variable ? 'Variable' : dir != null ? `${pad(dir).padStart(3, '0')}°` : '';
  return `${from} at ${kt} kt${gust ? `, gusts ${gust}` : ''}`.trim();
}
function fmtClouds(clouds) {
  if (!clouds || !clouds.length) return null;
  return clouds.map(c => (c.base != null ? `${c.cover} ${c.base.toLocaleString()} ft` : c.cover)).join(', ');
}
const fmtTime = p => (p ? p.time : null);

function KV({ rows }) {
  const shown = rows.filter(([, v]) => v != null && v !== '');
  if (!shown.length) return null;
  return (
    <dl className="kv">
      {shown.map(([k, v]) => (
        <React.Fragment key={k}><dt>{k}</dt><dd>{v}</dd></React.Fragment>
      ))}
    </dl>
  );
}

function WeatherBlock({ title, w, when }) {
  const now = w?.now;
  const fc = w?.forecast;
  return (
    <div className="wx">
      <h4>{title}</h4>
      {!now && !fc && <p className="meta-line">No weather report available for this airport.</p>}
      {now && (
        <>
          <p className="wx-now">
            {now.category && <span className={`cat cat-${now.category}`}>{now.category}</span>}
            {now.tempF != null && <span className="wx-temp">{now.tempF}°F</span>}
          </p>
          {now.category && <p className="meta-line">{CAT_HINT[now.category]}</p>}
          <KV rows={[
            ['Wind', fmtWind(now.windDir, now.windKt, now.gustKt, now.windVariable)],
            ['Visibility', now.visibility != null ? `${now.visibility} mi` : null],
            ['Clouds', fmtClouds(now.clouds)],
            ['Weather', now.wx],
            ['Observed', now.time ? new Date(now.time).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' }) : null],
          ]} />
          {now.raw && (
            <details>
              <summary>Raw METAR</summary>
              <code className="raw">{now.raw}</code>
            </details>
          )}
        </>
      )}
      {fc && (
        <div className="wx-fc">
          <p className="lbl">Forecast at {when}</p>
          <KV rows={[
            ['Conditions', fc.condition],
            ['Temperature', fc.tempF != null ? `${fc.tempF}°F` : null],
            ['Wind', fmtWind(fc.windDir, fc.windKt, fc.gustKt)],
            ['Chance of rain', fc.precipChance != null ? `${fc.precipChance}%` : null],
          ]} />
        </div>
      )}
    </div>
  );
}

function ScheduleCheck({ e }) {
  const a = e.airlineSchedule;
  if (!a) {
    return (
      <div className="error" role="alert">
        The airline's schedule doesn't show this {e.dep} to {e.arr} leg on this date.
      </div>
    );
  }
  const ours = e.times.schedDep?.time;
  if (a.schedDep && ours && a.schedDep !== ours) {
    return (
      <div className="error" role="alert">
        Airline schedule for this date: departs {a.schedDep}, arrives {a.schedArr || '?'}.
        AirLabs shows {ours}, which is out of date.
      </div>
    );
  }
  return <p className="meta-line ok-text">Matches the airline's schedule for this date.</p>;
}

function LegDetail({ e, checked }) {
  const t = e.times;
  const depBest = t.actDep || t.estDep;
  const arrBest = t.actArr || t.estArr;
  const statusLabel = e.status ? STATUS[e.status] || e.status : null;
  const cab = e.cabin;
  const ac = e.aircraft;
  return (
    <article className="panel detail">
      <div className="route-hero">
        <div>
          <div className="hero-code">{e.dep}</div>
          <div className="meta-line">{e.airportNames?.dep || ''}</div>
        </div>
        <div className="hero-mid">
          {e.duration && <span>{fmtDur(e.duration)}</span>}
          <span className="hero-line" aria-hidden="true" />
          {statusLabel && <span className={`status-pill s-${e.status}`}>{statusLabel}</span>}
        </div>
        <div className="hero-right">
          <div className="hero-code">{e.arr}</div>
          <div className="meta-line">{e.airportNames?.arr || ''}</div>
        </div>
      </div>

      {checked && <ScheduleCheck e={e} />}

      <table className="times">
        <thead>
          <tr><th scope="col"><span className="sr">Event</span></th><th scope="col">Scheduled</th><th scope="col">{t.actDep || t.actArr ? 'Actual' : 'Estimated'}</th></tr>
        </thead>
        <tbody>
          <tr>
            <th scope="row">Departs</th>
            <td>{fmtTime(t.schedDep)}</td>
            <td>{fmtTime(depBest) || '—'}{t.depDelay ? <span className="warn-text"> +{t.depDelay}m</span> : null}</td>
          </tr>
          <tr>
            <th scope="row">Arrives</th>
            <td>{fmtTime(t.schedArr)}{t.schedDep && t.schedArr && dayDiff(t.schedDep.date, t.schedArr.date) > 0 && <sup>+{dayDiff(t.schedDep.date, t.schedArr.date)}</sup>}</td>
            <td>{fmtTime(arrBest) || '—'}{t.arrDelay ? <span className="warn-text"> +{t.arrDelay}m</span> : null}</td>
          </tr>
        </tbody>
      </table>
      <p className="meta-line">Times are local to each airport.{!e.live && ' Live times, gates and status appear close to departure.'}</p>

      <KV rows={[
        ['Departure terminal', e.gates.depTerminal],
        ['Departure gate', e.gates.depGate],
        ['Arrival terminal', e.gates.arrTerminal],
        ['Arrival gate', e.gates.arrGate],
        ['Baggage claim', e.gates.baggage],
        ['Operated as', e.codeshareOf],
        ['Schedule data updated', e.scheduleUpdated ? fmtDay(e.scheduleUpdated) : null],
      ]} />

      {e.position && (
        <section className="sub">
          <h3>In flight</h3>
          {e.position.percent != null && (
            <div className="progress" role="progressbar" aria-valuenow={e.position.percent} aria-valuemin="0" aria-valuemax="100">
              <span style={{ width: `${Math.min(100, Math.max(0, e.position.percent))}%` }} />
            </div>
          )}
          <KV rows={[
            ['Altitude', e.position.altFt != null ? `${e.position.altFt.toLocaleString()} ft` : null],
            ['Ground speed', e.position.speedKt != null ? `${e.position.speedKt} kt` : null],
            ['Heading', e.position.heading != null ? `${Math.round(e.position.heading)}°` : null],
            ['Time to arrival', e.position.etaMin != null ? fmtDur(e.position.etaMin) : null],
          ]} />
        </section>
      )}

      <section className="sub">
        <h3>Aircraft</h3>
        {!ac.type && <p className="meta-line">Aircraft type isn't listed for this flight yet.</p>}
        <KV rows={[
          ['Type', ac.type ? `${ac.name || ac.type}${ac.name ? ` (${ac.type})` : ''}` : null],
          ['Tail number', ac.reg],
          ['Built', ac.built ? `${ac.built}${ac.age != null ? `, ${ac.age} years old` : ''}` : null],
          ['Engines', ac.engine ? `${ac.engineCount ? ac.engineCount + ' × ' : ''}${ac.engine}` : null],
        ]} />
      </section>

      <section className="sub">
        <h3>Cabins and seats</h3>
        {cab ? (
          <>
            <ul className="cabins">
              {cab.classes.map(c => (
                <li key={c.name}>
                  <span>{c.name}</span>
                  <span className="seats">{c.seats != null ? c.seats : '?'}</span>
                </li>
              ))}
              {cab.total != null && <li className="total"><span>Total</span><span className="seats">{cab.total}</span></li>}
            </ul>
            <p className="meta-line">
              {cab.checked ? 'Confirmed layout for this aircraft type.' : 'Typical layout for this aircraft type.'}
              {' '}The exact plane on the day can differ.{cab.note ? ` ${cab.note}` : ''}
            </p>
          </>
        ) : (
          <p className="meta-line">
            No cabin layout saved for {ac.type ? `this airline's ${ac.name || ac.type}` : 'this flight'}.
            Layouts live in lib/cabins.json, where you can add more.
          </p>
        )}
      </section>

      <section className="sub">
        <h3>Weather</h3>
        <div className="wx-grid">
          <WeatherBlock title={e.dep} w={e.weather?.dep} when="departure" />
          <WeatherBlock title={e.arr} w={e.weather?.arr} when="arrival" />
        </div>
      </section>
    </article>
  );
}

function FlightTab({ settings, request, onLoads }) {
  const [airline, setAirline] = usePersisted('f.airline', settings.homeAirline || 'DL');
  const [number, setNumber] = usePersisted('f.number', '');
  const [date, setDate] = usePersisted('f.date', todayISO());
  const [state, setState] = usePersisted('f.state', { status: 'idle' });

  async function load(al, num, d) {
    if (!al || !num) {
      setState({ status: 'error', message: 'Choose an airline and enter a flight number.' });
      return;
    }
    setState({ status: 'loading' });
    try {
      const data = await api('/api/flight', { flight: al + num, date: d }, settings.apiKey, 'GET',
        settings.adbKey ? { 'X-ADB-Key': settings.adbKey } : {});
      setState({ status: 'done', data });
    } catch (err) {
      setState({ status: 'error', message: err.message });
    }
  }

  useEffect(() => {
    if (!request) return;
    const m = /^([A-Z0-9]{2})(\d{1,4}[A-Z]?)$/.exec(request.flight || '');
    if (!m) return;
    setAirline(m[1]);
    setNumber(m[2]);
    setDate(request.date);
    load(m[1], m[2], request.date);
  }, [request]);

  const d = state.data;
  return (
    <>
      <form className="panel" onSubmit={e => { e.preventDefault(); load(airline, number, date); }}>
        <div className="row">
          <AirlinePicker label="Airline" value={airline} onChange={setAirline} emptyLabel="Choose an airline" />
          <label className="field">
            <span>Flight number</span>
            <input className="code-input" value={number} inputMode="numeric" maxLength={5}
              autoCorrect="off" spellCheck="false" placeholder="1234"
              onChange={e => setNumber(upper(e.target.value))} />
          </label>
        </div>
        <div className="row single">
          <label className="field">
            <span>Date</span>
            <input type="date" value={date} onChange={e => setDate(e.target.value)} />
          </label>
        </div>
        <button className="primary" type="submit" disabled={state.status === 'loading' || !settings.apiKey}>
          {state.status === 'loading' ? 'Loading…' : 'Show flight'}
        </button>
      </form>

      {state.status === 'loading' && <Loading text="Loading flight, aircraft and weather…" />}
      {state.status === 'error' && <div className="error" role="alert">{state.message}</div>}

      {state.status === 'done' && (
        <section aria-live="polite">
          <div className="results-head">
            <h2>{airlineName(d.flight.slice(0, 2))} {d.flight}</h2>
            <span className="meta-line">{fmtDay(d.date)}</span>
          </div>
          {d.legs.length > 0 && (
            <button type="button" className="primary loads-primary"
              onClick={() => onLoads({ flight: d.flight, date: d.date, dep: d.legs[0].dep,
                arr: d.legs[d.legs.length - 1].arr, time: d.legs[0].times.schedDep?.time })}>
              Check loads in Delta's tool
            </button>
          )}
          {d.message && <div className="empty">{d.message}</div>}
          {d.liveNote && <p className="meta-line">{d.liveNote}</p>}
          {d.adbCheck?.found === false && (
            <div className="error" role="alert">
              The airline's schedule has no {d.flight} on {fmtDay(d.date)}. It probably doesn't operate that day,
              and AirLabs' schedule is out of date.
            </div>
          )}
          {d.adbCheck?.error && <p className="meta-line">Couldn't check the airline's schedule: {d.adbCheck.error}</p>}
          {d.legs.map((e, i) => <LegDetail key={i} e={e} checked={d.adbCheck?.found === true} />)}
          {d.runDays?.length > 0 && d.legs.length > 0 && (
            <p className="meta-line">Scheduled on: {d.runDays.map(x => x[0].toUpperCase() + x.slice(1)).join(', ')}</p>
          )}
          <Stats stats={d.stats} />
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
  const [serverVersion, setServerVersion] = useState('');
  useEffect(() => {
    fetch('/api/version').then(r => r.json()).then(d => setServerVersion(d.version)).catch(() => setServerVersion('unknown'));
  }, []);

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
        <h2>AeroDataBox key (for Departures)</h2>
        <p>
          Optional, but needed to see every departure at a busy airport. AirLabs' free plan stops at 50 flights.
          To get a free key, sign up at rapidapi.com, open the AeroDataBox API, subscribe to the free Basic plan,
          and copy your X-RapidAPI-Key here.
        </p>
        <input type="password" value={settings.adbKey} autoCapitalize="off" autoCorrect="off"
          spellCheck="false" placeholder="Paste your RapidAPI key" aria-label="AeroDataBox RapidAPI key"
          onChange={e => update({ adbKey: e.target.value.trim() })} />
        <p className="hint">The free plan includes 600 units a month. A full day at one airport is two requests.</p>
      </section>

      <section className="panel">
        <h2>Delta loads shortcut</h2>
        <p>
          Paste the address of the Delta employee travel page you use to check loads. Open it in Safari,
          tap the address bar, and copy. The Loads buttons copy the flight details and open this page, so you
          just paste. Waypoint never sees your login or the loads.
        </p>
        <input type="url" value={settings.loadsUrl} autoCapitalize="off" autoCorrect="off" spellCheck="false"
          placeholder="https://…" aria-label="Delta travel tool address"
          onChange={e => update({ loadsUrl: e.target.value.trim() })} />
        <p className="hint">
          If the page accepts flight details in its address, you can include {'{flight}'}, {'{number}'},
          {' '}{'{date}'}, {'{from}'} or {'{to}'} and Waypoint fills them in.
        </p>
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
        <div className="row single">
          <label className="field">
            <span>Connecting between airlines</span>
            <select value={settings.connect} onChange={e => update({ connect: e.target.value })}>
              <option value="airline">Same airline only</option>
              <option value="alliance">Same alliance and partners</option>
              <option value="any">Any airlines</option>
            </select>
            <span className="hint">Same airline counts regional partners, like Delta Connection on Delta.</span>
          </label>
        </div>
        <div className="row single">
          <NumberField label="Hide schedules not updated in (days)" min={0} max={3650} value={settings.maxAgeDays}
            hint="AirLabs schedules that haven't been refreshed recently are often flights the airline has retimed or dropped. 0 shows everything."
            onChange={v => update({ maxAgeDays: v })} />
        </div>
        <label className="check">
          <input type="checkbox" checked={settings.hideDeparted}
            onChange={e => update({ hideDeparted: e.target.checked })} />
          Hide flights that have already left when searching today
        </label>
        <label className="check">
          <input type="checkbox" checked={settings.verifyRoutes}
            onChange={e => update({ verifyRoutes: e.target.checked })} />
          Check route results against the airline's schedule (uses your AeroDataBox key, about 2 requests per new airport and date)
        </label>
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
      <p className="meta-line">
        App version {APP_VERSION}, server version {serverVersion || 'checking…'}
        {serverVersion && serverVersion !== APP_VERSION && ' (reload the page to update)'}
      </p>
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
    id: 'flight', label: 'Flight', title: 'Flight details, aircraft and weather',
    icon: <path d="M12 2.5c.8 0 1.4.7 1.4 1.5v5.2l7.1 4.1v2l-7.1-2.1v4.6l2.1 1.5v1.7L12 20.2 8.5 21v-1.7l2.1-1.5v-4.6l-7.1 2.1v-2l7.1-4.1V4c0-.8.6-1.5 1.4-1.5Z" />,
  },
  {
    id: 'settings', label: 'Settings', title: 'API key and preferences',
    icon: <path d="M4 6h10M18 6h2M4 12h4M12 12h8M4 18h12M20 18h0M16 4v4M10 10v4M18 16v4" />,
  },
];

function App() {
  const [settings, setSettings] = useState(loadSettings);
  const [tab, setTab] = usePersisted('tab', () => (loadSettings().apiKey ? 'routes' : 'settings'));
  const [lastLoads, setLastLoads] = usePersisted('lastLoads', null);
  const [toast, setToast] = useState('');

  useEffect(() => {
    if (!toast) return;
    const t = setTimeout(() => setToast(''), 5000);
    return () => clearTimeout(t);
  }, [toast]);

  // Coming back from Delta's tool: scroll to the flight you were checking.
  useEffect(() => {
    const back = () => {
      if (document.visibilityState !== 'visible' || !lastLoads) return;
      if (Date.now() - lastLoads.at > 60 * 60 * 1000) return;
      setTimeout(() => {
        const el = [...document.querySelectorAll(`[id="${legKey(lastLoads.flight, lastLoads.date)}"]`)]
          .find(n => n.offsetParent !== null);
        if (el) el.scrollIntoView({ block: 'center' });
      }, 150);
    };
    back();
    document.addEventListener('visibilitychange', back);
    return () => document.removeEventListener('visibilitychange', back);
  }, [lastLoads, tab]);

  const openLoads = ({ flight, date, dep, arr, time }) => {
    if (!settings.loadsUrl) {
      setTab('settings');
      setToast("Add your Delta travel tool's address under Delta loads shortcut first.");
      return;
    }
    const number = flight.replace(/^[A-Z0-9]{2}/, '');
    const details = `${flight} ${dep || ''}-${arr || ''} ${fmtDay(date)}${time ? ' ' + time : ''}`.replace(/\s+/g, ' ').trim();
    const url = settings.loadsUrl
      .replace(/\{flight\}/g, encodeURIComponent(flight))
      .replace(/\{number\}/g, encodeURIComponent(number))
      .replace(/\{date\}/g, encodeURIComponent(date))
      .replace(/\{from\}/g, encodeURIComponent(dep || ''))
      .replace(/\{to\}/g, encodeURIComponent(arr || ''));
    // Copy first, then open, both inside the tap so iOS allows them.
    try { navigator.clipboard?.writeText(details); } catch {}
    window.open(url, '_blank', 'noopener');
    setLastLoads({ flight, date, at: Date.now() });
    setToast(`Copied "${details}". Paste it into Delta's tool.`);
  };
  const update = patch => setSettings(s => {
    const next = { ...s, ...patch };
    saveSettings(next);
    return next;
  });
  const active = TABS.find(t => t.id === tab);
  const [flightRequest, setFlightRequest] = useState(null);
  const openFlight = (flight, date) => {
    setFlightRequest({ flight, date, n: Date.now() });
    setTab('flight');
    window.scrollTo(0, 0);
  };

  return (
    <div className="app">
      <header className="top">
        <h1>Waypoint</h1>
        <p>{active.title}</p>
      </header>
      <main>
        {!settings.apiKey && !settings.adbKey && tab !== 'settings' && (
          <div className="notice">
            Add your AirLabs API key in <button className="link" onClick={() => setTab('settings')}>Settings</button> to start searching.
          </div>
        )}
        <div hidden={tab !== 'routes'}><RoutesTab settings={settings} onOpenFlight={openFlight} onLoads={openLoads} lastLoads={lastLoads} /></div>
        <div hidden={tab !== 'departures'}><DeparturesTab settings={settings} onOpenFlight={openFlight} onLoads={openLoads} lastLoads={lastLoads} /></div>
        <div hidden={tab !== 'flight'}><FlightTab settings={settings} request={flightRequest} onLoads={openLoads} /></div>
        <div hidden={tab !== 'settings'}><SettingsTab settings={settings} update={update} /></div>
      </main>
      {toast && <div className="toast" role="status">{toast}</div>}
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
