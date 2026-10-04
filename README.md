# Waypoint: flight routes and airline departures (AirLabs)

A Node.js + React web app you open in Safari on your iPhone.

- **Routes**: from/to airports, departing date, optional return date, and stop
  filters (nonstop, 1, 2, 3+). Finds connections up to 48 hours total trip time,
  with minimum connection and maximum layover rules. Optional airline filter.
- **Departures**: every departure for one airline (or all airlines) from any
  airport on any date. On today's date it adds live status, delays and gates.
- **Flight**: details for one flight on any date: status, times, delays, gates,
  baggage claim, live position, aircraft type, tail number and age, cabin layout
  with seat counts (Delta One, Premium Select, First, Delta Comfort, Main), and
  weather at both airports. Tap any flight number in Routes or Departures to
  open it here.
- **Settings**: your AirLabs API key (stored only in your browser), connection
  rules, home airport/airline defaults, and a cache reset.

## Why there's a server
Your iPhone runs the page; a small Node server talks to AirLabs. It caches route
data for 12 hours so repeat searches don't burn your AirLabs request quota, and
it does the connection math so your phone doesn't have to.

## Option A: host it free and use it anywhere (recommended)
1. Put this folder in a GitHub repo.
2. On https://render.com create a **Web Service** from the repo.
   Build command: `npm install`   Start command: `npm start`
3. Open the Render URL in Safari on your iPhone, tap Share, then
   **Add to Home Screen**. It launches full screen like an app.
4. Open Settings in the app and paste your AirLabs key.

(Replit, Railway or Fly.io work the same way. Free Render services sleep when
idle, so the first load after a while can take ~30 seconds.)

## Option B: run on your computer, use from your iPhone at home
```
npm install
npm start
```
Then on your iPhone (same Wi-Fi) open `http://<your-computer's-IP>:3000`.

Optional: set `AIRLABS_API_KEY` as an environment variable on the server so you
don't need to enter it on each device.

## How the data works (worth knowing)
- Route searches and the departures board use the AirLabs **Routes database**:
  each airline's weekly schedule (times plus days of week). The app projects it
  onto your chosen date. It is not a date-specific timetable, so seasonal
  schedule changes or one-off cancellations may not show for future dates.
- Today's departures also merge AirLabs **live schedules** for status.
- 2+ stop searches check the busiest connecting airports at each end (setting:
  "Connecting airports to check"). Raising it finds more options but uses more
  API requests the first time. Adding an airline filter makes searches faster
  and more complete.
- If your plan rejects large page sizes the server automatically falls back.
  `MAX_PAGES` and `ROUTES_PAGE_LIMIT` environment variables tune paging.

## Flight details data
- Status, gates, tail number and position come from AirLabs and only exist
  close to departure (roughly the same day). For later dates you get the
  schedule, aircraft type, cabin layout and forecast.
- Weather is free with no key: current airport conditions from NOAA
  (aviationweather.gov, including VFR/IFR) and forecasts from Open-Meteo
  (up to about 15 days ahead).
- Seat counts come from `lib/cabins.json`, because no free API provides cabin
  layouts. Delta's fleet is filled in; entries marked `"checked": true` were
  confirmed against recent published sources, others are typical layouts.
  Airlines often run more than one layout per aircraft type, so the exact plane
  can differ. Edit the file on GitHub to correct or add airlines (use the
  2-letter airline code and 4-character ICAO aircraft type, e.g. "A359").

## Departures board and the AirLabs free plan
AirLabs free keys return at most 50 results per search, which isn't enough
for a busy airport's departures. Add a free AeroDataBox key in Settings
(rapidapi.com, AeroDataBox API, Basic plan) and the Departures tab uses it
instead: it returns every flight in the chosen time window. Each 12 hours of
window is one request; the free plan includes 600 units a month. You can also
set it on the server as the `AERODATABOX_KEY` environment variable.

## Shared cache (recommended, free)
Render's free plan sleeps after about 15 minutes idle and forgets its memory,
so saved lookups are lost. Upstash Redis keeps them:
1. Sign up at upstash.com and create a Redis database (free plan; pick a
   region near your Render service).
2. On the database page, find the REST API section and copy
   UPSTASH_REDIS_REST_URL and UPSTASH_REDIS_REST_TOKEN.
3. In Render, open your service, then Environment, add both variables with
   those names, and save. Render redeploys automatically.
Settings then shows "Shared cache is on".

## Saving requests
- Route data is kept for 7 days and shared by everyone using the site.
- Each phone also keeps recent results, so repeating a search is free.
- Settings shows this month's requests per key, and a Save requests mode
  limits searches to 1 stop and skips schedule checks.
- Each person can use their own free keys to multiply the monthly allowance.

## Travel-day features
- Loads opens a trip card: what to type into TravelNet for each flight, a
  checklist, your own Good/Tight/Unlikely rating (kept only on your phone),
  calendar reminders, backup flights, and Google Flights fares.
- Plan keeps your first choice and backups for each trip in order, with live
  status, times and gates on demand.

## Prices (free Travelpayouts token)
Sign up at travelpayouts.com, join the Aviasales program, and copy your API
token (Tools → API). Paste it in Settings, or set TRAVELPAYOUTS_TOKEN on Render.
Routes then show a starting price, one way or round trip. Prices come from
recent Aviasales searches, so they can be a day or two old.

## Built-in data (no requests used)
- lib/airports.json: airports with airline service, for nearby-airport search
  and city names (from Travelpayouts' free data files).
- public/lounges.json: US Priority Pass lounges, from Upgraded Points' guide
  updated Sep 25, 2026. Edit it on GitHub to correct or add lounges.

## Other features
- If I miss it: each trip shows how many later options remain that day.
- Nearby airports: optionally search airports within 150 miles of the
  destination too.
- By destination: on Departures, see every destination with flight counts and
  tap one to search it.
- Connection weather: layovers are flagged for storms, snow, low visibility
  or strong gusts (NOAA and Open-Meteo, free).
- Trip card: hotels and car rentals at the destination (Booking.com and Kayak,
  cheapest first), a check for flights home, and lounges on long layovers.
- Delay rescue: in Plan, a late flight that breaks the next connection is
  flagged with other ways onward.
- Family link: share a plan read-only. Needs the shared cache to keep working
  after the server sleeps; set AIRLABS_API_KEY (and optionally
  AERODATABOX_KEY) on Render for live status in the family view.

## Phone alerts (one-time setup)
Alerts tell you about delays, gate changes, cancellations, departures,
landings and late incoming planes for flights in your Plan.
1. Shared cache must be on (Upstash, above). It stores the alert keys and
   your watched flights, which would otherwise be lost when the server sleeps.
2. In Render → Environment add:
   - AIRLABS_API_KEY: your AirLabs key (used for checks; about 1 request per
     watched flight every 10 minutes, only from 8 hours before departure)
   - ALERT_SECRET: any long random word you make up
   - AERODATABOX_KEY (optional): adds late-incoming-plane warnings
3. At cron-job.org (free), create a job that opens
   https://YOUR-APP.onrender.com/api/alerts/run?secret=YOUR_ALERT_SECRET
   every 10 minutes. This also keeps the server awake.
4. On iPhone, add Waypoint to the Home Screen (Share → Add to Home Screen),
   open it from there, then tap Phone alerts on a plan and allow notifications.

## Standby estimate
Each trip shows Light, Moderate or Heavy, worked out from the month, day of
week, US holidays, time of day, plane size, flights per day and (with a
Travelpayouts token) fare levels. It is an estimate, not load data. Results
also suggest nearby dates that usually have more room.

## Claude connector
Lets Claude (web, desktop and phone apps) use Waypoint's data directly.
1. In Render → Environment add MCP_SECRET (a long random word you make up),
   plus the data keys the connector uses: AIRLABS_API_KEY, and optionally
   AERODATABOX_KEY and TRAVELPAYOUTS_TOKEN.
2. In Claude: Customize → Connectors → + → Add custom connector.
   Name: Waypoint. URL: https://YOUR-APP.onrender.com/mcp/YOUR_MCP_SECRET
3. In a chat, make sure Waypoint is enabled in the connectors menu, then ask
   things like "Best ways from ATL to Kalispell Friday after 3pm with backups".
Tools: search_routes, airport_departures, flight_details, standby_outlook,
airport_info, trip_links. Keep the URL private (it contains your secret). To
change it, update MCP_SECRET and re-add the connector. The cron-job.org ping
from the alerts setup keeps the server awake so Claude doesn't time out.
