# Waypoint: notes for Claude Code

Waypoint is a mobile-first web app for planning standby (non-rev) airline travel,
built for a Delta employee and used by about 3 people. It runs on Render's free
plan, deploys automatically from this GitHub repo, and is used mostly from an
iPhone (often saved to the Home Screen).

## Rules
- Never scrape, automate or log in to Delta TravelNet/DeltaNet. Waypoint only links
  to TravelNet and copies flight details.
- Sign-in is required (lib/accounts.js), email codes only (no passwords): accounts belong to a
  personal email. New accounts need a one-time invite code only the admin makes (Settings → Invite
  codes, AdminInvites; GET/POST /api/admin/invites, DELETE /api/admin/invites/:code; Upstash au:inv,
  8 letters shown ABCD-EFGH, 30 days, max 50 unused; Copy code copies just the code; Share sends a link /?invite=CODE
  that fills it in).
  POST /api/auth/start {email, invite} → { needsInvite } for a new address without one (no email sent);
  the code is checked at start and used up at verify (released if the account can't be made).
  POST /api/auth/invite {invite} → { ok, code } checks a code on its own (the iPhone app's Join step, before it asks
  for a name or email): nothing is sent or used up; 400 bad format, 403 unknown/used or accounts full, 503 no mail
  set up; shares start's 10 tries an hour per IP (inv:<ip>).
  Addresses the admin approved need no code. The work-email confirmation step was dropped (Oct 2026:
  airline mail filters held the codes); /api/auth/work/* stay but the app no longer uses them, and
  accounts that confirmed one keep user.work { hash, domain }. Work-domain addresses (the "Who can
  join" domains) still can't start new accounts or sign anyone in. An older account still on a work email must move to a
  personal one: signing in with it gives { needsPersonal, ticket } (no session) → /api/auth/move/start
  and /move/verify; already signed-in ones get PersonalEmailGate (Root, user.usesWorkEmail) using
  /api/auth/email/start and /verify. The old address becomes their confirmed work email (hash only).
  Settings → Your account → Change sign-in email (personal addresses only);
  Face ID / Touch ID sign-in = passkeys (@simplewebauthn/server; browser side by hand in app.jsx:
  createPasskey, signInWithPasskey). Only the public key, id, counter and device name are stored on
  the account (user.passkeys, max 10); challenges live 5 min (au:ch:r:<id>, au:ch:a:<cid>). rpID/origin
  come from the request host (or PASSKEY_ORIGIN), so a new domain means adding passkeys again. Offered
  once after an email sign-in (localStorage wp.pkOffer), "Sign in with Face ID" on the sign-in screen,
  Settings → Your account → PasskeyPanel. Email codes always still work; the admin uses the password;
  the admin signs in with ADMIN_PASSWORD and can revoke, restore and delete accounts.
  Public without sign-in: /api/version, /api/auth/*, /api/push/key, /api/alerts/run,
  /api/ics, /api/logo/:code, /api/help (public articles only when not signed in), /api/support/public (rate
  limited), family links (/api/share/:id, plus /api/flight for flights in that plan).
- Load requests (lib/requests.js) are one feed shared by every signed-in account
  (the user chose this over private groups). People
  type what they saw in TravelNet; requests plus answers are deleted the day after the
  flight. Never keep load history, use it for estimates, or expose it via MCP.
  Standby "odds" are heuristics (lib/odds.js and the copy in public/app.jsx), not loads.
  The Plan tab's "Estimate check" compares them with the user's own Got on / Didn't get on
  taps, kept in the phone's localStorage (marks) only; never send or share it.
- Only the admin manages API keys (lib/keys.js): keys saved on the admin screen (Upstash
  cfg:keys) override the Render variables; keys sent from phones are ignored, and usage,
  check-key and clear-cache are under /api/admin. The Claude connector's internal API
  calls pass the sign-in gate with a per-process X-Internal token.
- Bump the version in BOTH server.js (VERSION) and public/app.jsx (APP_VERSION) on
  every change; Settings shows both so the user can confirm a deploy went live.
  Format: 2026-10-03.N (increment N).
- API quotas are tight (AirLabs free 1,000 requests/month; AeroDataBox free 600
  units/month). Cache everything; avoid new per-result API calls.
- Write user-facing text in plain language for a non-developer on a phone.
- The user's TravelNet link is https://travelnet.delta.com/user. TravelNet's search
  form has separate boxes (route, date, Standby, One Way), so hand off route and
  date, and copy only the flight number.
- User-facing text never says "TravelNet": call it the "employee travel site" (Settings →
  Employee travel site, settings.loadsUrl; blank means Delta's, TRAVELNET_DEFAULT), so
  employees of other airlines can use their own. Code names like openTravelNet stay.

## Architecture
- server.js: Express API + static files. No build step for deploys; the front end is React 18 UMD written in
  public/app.jsx. lib/appjs.js compiles it once at server start (@babel/core + preset-react, compact) and serves
  GET /app.js (gzip, ETag, no-cache); index.html loads /app.js, so phones no longer download Babel (2.8 MB) or
  compile in the browser. If compiling fails, /app.js loads Babel standalone and app.jsx the old way.
  The last error handler (before app.listen) answers broken JSON with 400 and too-large bodies with 413, both as
  plain JSON { error } in everyday words (no stack traces in the log or the reply).
  sw.js caches /app.js (wp-shell-v2).
- Splash and sign-in: the splash is plain HTML/CSS in public/index.html (the iPhone app has its own, see "App splash"; shows before
  Babel compiles); the app calls window.hideSplash() when ready. Sign-in (SignIn in
  app.jsx) has no visible admin link: tapping the logo 7 times within 4 seconds opens
  admin sign-in. App icons: public/icon.svg, icon-512.png, apple-touch-icon.png (the iOS workflow makes the app
  and watch icons from icon-512.png). Logo (Dec 2026) = the "chart star": the waypoint symbol from flight charts, a
  four-point star with curved sides and a round even-odd cut-out, #F2F3F5 on #111318 (the dock's black); MARK_PATH in
  app.jsx, the splash in index.html and WaypointMark in Components.swift draw the same shape.
  The sign-in hero is DepartureBoard: a split-flap departures board (Flap/FlapText tiles riffle
  through letters into BOARD_CITIES; rows go STANDBY amber → BOARDING blue → CLEARED + seat green, one
  step every 1.6 s; live clock). Plain DOM/CSS, pauses when hidden, still with reduced motion.
  Headline "Your seat is out there" (no full stop) (Replaced an earlier globe that looked too much like Soar.)
- Landing page (Landing in app.jsx, styles.css "Landing page"; Nov 2026, format like harkcard.com): shown by Root to
  anyone not signed in, before SignIn, except in the iPhone app, when running from the Home Screen (standalone) or on
  an ?invite= link. "Sign in" sets sessionStorage wp.entered → SignIn; SignIn's "What is Waypoint?" link goes back.
  Logo: WaypointMark (mark alone) and AppIcon (mark on its navy rounded square) both use MARK_SHAPES, the exact
  shapes of public/icon.svg; so does the splash in index.html. Keep them in step if the icon changes. The phone's
  arc plane is placed by script along the curve (t 0.16–0.84, only while "In the air"); CSS offset-path glitched on
  iPhone Safari and parked the plane on the end dot.
  Appearance switch in its top bar (Auto / Light / Dark, useLandingTheme): writes settings.theme (the app's own
  Appearance setting) and calls applyTheme; .landing.light swaps the --l-* palette, the hero and closing panel stay
  blue with white text, the phone mock-up stays dark. Hero = LandingSky (SVG arcs, planes via animateMotion, stars) + LandingPhone, a
  looping "film" in a phone frame (LAND_STEPS every 3.2 s: plan → shared loads → gate change → in the air → landed;
  drawn in code, no video file). Then a rotating-words line, three feature sections with mock cards, three points,
  a tile grid, a final call to action and a footer disclaimer. Sections fade in on scroll (useReveal, .rv). Only
  show things Waypoint really does; never "TravelNet". Sizes via clamp(); breakpoints 760 / 1000 / 1800px.
- Look (Dec 2026, "premium neutral", from the user's mock-up; last block of styles.css "Premium neutral look"): no blue
  top any more. Page #F5F5F3 (dark #0B0C0F), white cards (dark #141519, outlined) with a soft shadow, ink #14161B,
  one blue for actions (--airway #2D5BE3 / dark #6D8EF5), 10px buttons, white inputs with a thin line and a blue focus
  ring, segmented = grey track + white segment. The header (.hero, still the element name) sits on the page colour:
  avatar, Ask and bell in ink, then a big title + grey line (greeting is sr-only). Home's HomeHero = "Today" + the black
  next-departure board (.nd-card: label + status, big codes with time · city, cells Flight/Gate/Boards/Departs, in the
  air Flight/Arrives/Lands/Lands in) + Add flight / Find routes / Tips chips. Splash, sign-in and landing hero use the
  board black #111318; theme-color #F5F5F3 / #0B0C0F. The iPhone app matches: Theme (WaypointApp.swift: card, sunken,
  line, ink2, board…; heroA/heroB = the page colour), LaunchBackground/AccentColor assets, HeroScreen without the blue
  area or rounded sheet, HomeHero = "Today" + the board + chip shortcuts, neutral sign-in background.
  Home trips (website PlanTab .trip-panel, app TripSection + TripOptionRow): one panel per trip = "Atlanta to Los Angeles" +
  "Today · First choice and N backups" (tap → first flight), one row per option (A dark / B, C grey badge, flights · time,
  3-step estimate meter + Light/Moderate/Heavy, live status dot; tap opens it, hold = option menu), then Check loads /
  Share / ••• (Update every flight, Cost, Hotel & car, Checklist, PDF, alerts, Delete). Heading "Trips" + Edit (select).
  Mock-up round 2 (Dec 2026): on Home, trips after the first fold to one line (.trip-compact / app CompactTrip: date
  tile, cities, flight · time · N options, "N days"; tap unfolds). Tapping a trip row opens a dark flight sheet
  (FlightPeek / app FlightPeekSheet in HomePremium.swift: codes + arc, Gate / Boards / Standby, Check loads, Flight
  details) instead of the Flights tab. Once the flight has left (not cancelled) the sheet is about landing: Arrives
  (arrival gate) / Lands / Lands in, then Arrived / Bags (belt) / Landed, and one full-width "Flight details" button
  (no Check loads: standby is over). The cells are equal columns while they fit, else "~10:20 PM" gets the room it
  needs (.pk-cells minmax(max-content, 1fr)). Flights = one search box ("Flight number, like DL1234"; digits alone use the
  usual airline; the hint is the longest of "Flight number, like DL1234" / "Flight, like DL1234" / "Like DL1234" that
  fits the box: website useFittingHint, app queryHint, since it was cut off mid-word on smaller iPhones) + a date chip, and a "Looked up today" list kept on the phone (wp.recentFlights; app RecentFlights,
  UserDefaults wp.lookedUp). Routes = From/To (city name shown in the box), Date + Stops (Nonstop/1/2/3+), the rest
  under "More options", "Search flights", and "Recent" (wp.recentRoutes, last 5, tap searches again; app RecentRoutes).
  Routes' subtitle is "Every way from <home city>". Settings opens with a grouped list (SettingsIndex / app index():
  search that hides non-matching panels, profile card, Appearance / Notifications / Travel preferences / Time format,
  Employee travel site / Flight lookups today, Help and feedback / Privacy, red Sign out, version); rows jump to
  the panels below (a name that doesn't fit, like "Travel preferences" on a narrow phone, wraps instead of "…"). Settings rows look the same everywhere (Dec 2026, the user's recording of mismatched colours): a
  thin grey outline icon on a soft grey 30 pt tile (#EFEFEC / dark #1D1F25, icon #5F636C / #A0A4AD, the user's mock-up),
  the line between rows starting at the words, red only for Sign out. App: RowIcon, RowDivider, CardRow (title, detail
  line, value, danger) and ToggleRow in Screen.swift for the index, every panel and the profile menu; outline SF Symbols,
  never .fill (that's Classic; the other themes colour these tiles, see Themes). Website: ROW_ICON + RowIcon (.si-ic) in SettingsIndex and ProfileMenu's links. The app's dock carries the flight bar too (DockFlightBar, AppState.nextSeg published by Home;
  24 h before the next first-choice flight until it lands, on every tab except Home).
  App clean-up (Dec 2026, from the user's screenshots): Home's content is a plain VStack (not Lazy); the dock and flight
  bar hide while the keyboard is up (MainView keyboardUp), and tuck away while scrolling down, back on scrolling up or
  near the top (dockFollowsScroll in Screen.swift → environment dock = DockModel.set(away:) → DockLayer). dockFollowsScroll
  also leaves room for the dock at the end of the page (safeAreaPadding of environment dockRoom from MainView: 66, 124
  with the flight bar, 0 with the keyboard up; kept while the dock is away, so the end never jumps and the dock never
  covers the last card; a safeAreaInset on the TabView doesn't reach the pages inside the tabs), and ignores scrolling
  past the end (a fast flick's overshoot and spring-back is not a scroll up, so it doesn't bring the dock back).
  Every page shown above the dock needs it: HeroScreen has it (all tab pages, My map), and so do the flight
  screen, Map → Explore and Saved trips; put .dockFollowsScroll() on the ScrollView of any new pushed page (sheets and
  covers don't need it; one that reuses HeroScreen, like Settings, adds .awayFromDock()). Leaving a page (push or back) brings the dock back (onDisappear), HeroScreen paints the page colour under the clock so scrolled titles don't hit the status bar. The
  flight screen's card ends with two main buttons side by side, "Check loads" (filled blue) and "Add to trips" (blue
  tint + edge, "In your trips" with a tick once added; the app's name for adding a flight to Home, also Routes' round +
  on each result and its hold menu), then one row of chips (FlightExtras: Lock Screen, Alert me, Remind me, More menu = I flew this, seat
  map, Check live price). InboxView is Waypoint-styled: title
  + "N new", New / Earlier cards, an icon per kind (gate, delay, landed, cancelled, answer, news…), short times, hold
  to delete (InboxItem.kind).
  The app's tab bar is the Departure dock too (Dock + TabBarHider in HomeView.swift; system tab bar hidden, DockModel
  hidden while the profile menu is open); ModeSwitch is a full-width grey track with a sliding white segment. The notes below describe the older blue look it replaced.
  The dock and the switch's white segment are drawn with UIKit (Dec 2026, the user's second recording): SwiftUI works
  out its animations on the main thread, so while a new tab or mode built its page (1–3 frames) the tile and the
  segment froze, then jumped. Dock = UIViewRepresentable around DockView: icons and names are UIKit views, the light
  tile is one view that glides (UIView.animate spring 0.42 s, bounce 0.16), and a dark copy of the icons and names is
  masked by a shape that moves with the tile, so whatever the tile covers turns dark at once (the old SwiftUI tile, a
  matchedGeometryEffect inside `if on`, cross-faded two tiles and looked grey and muddy mid-glide). ModeSwitch's
  segment slides as GlidePill (GlidePillView, spring 0.28 s, bounce 0.1), placed on each label's measured frame. Core Animation
  runs these on iOS's render server, so they keep moving while the page is built. While the switch rests, though, its
  segment is drawn by SwiftUI (a RoundedRectangle on the same spot) and GlidePill is hidden: a UIKit view doesn't follow
  SwiftUI's insertion transitions (.move / .opacity), so in the profile menu's drop-in the segments sat in their final
  places while the words slid down to them (Dec 2026, the user's recording). A tap (or a `selected` change) shows GlidePill
  where SwiftUI's segment is and hides SwiftUI's (`gliding`, no SwiftUI animation); when the slide lands, SwiftUI's
  comes back and GlidePill hides 0.1 s later, so no frame is left without one. Don't put another UIViewRepresentable
  inside something that appears with a SwiftUI transition (an animated .offset, like DockLayer's, is fine). On a tap both set up the slide,
  then one run-loop turn later (DispatchQueue.main.async) call CATransaction.flush(), which hands the slide to the
  render server at once, and only then change the tab or mode: committed in the same frame as the new page, the slide
  would wait for the page to be built. Keep that order. DockLayer keeps the
  dock built and slides it away (offset + opacity) instead of removing it, so it isn't rebuilt each time it comes back.
  Smoothness (Dec 2026, from the user's screen recording of stutters; keep these when adding to the app):
  - The tab lives in TabState (app.tabs, its own environment object), not AppState: a @Published tab on AppState
    redrew Home, Routes, Flights, every Ask button… on each switch (the dock froze ~85 ms). Read and set it as app.tab
    (a computed property); only MainView watches TabState.
  - Whether the dock steps aside (away while scrolling down, hidden under the profile menu) is DockModel (HomeView.swift),
    handed down as the environment value \.dock (the same object every time, so pages reading it don't redraw) and
    watched only by DockLayer. Don't put fast-changing state on AppState, and don't pass closures down the environment
    (a new closure on each render redraws every page that reads it).
  - dockFollowsScroll keeps where a scroll direction began in a class box, not @State (a write on every scroll step
    redrew the page).
  - Loads that run each time a page appears (Home's trips, weather, bell, beta flags; My map's places and home; Commutes)
    write only real changes: the same data assigned again redrew the whole page just as the tab came back.
  - Dock taps tick through Haptic.select() (one prepared generator), not a new UISelectionFeedbackGenerator per tap.
  - My flights (Flights → My flights) remembers its list and airports for the session (FlownMemory in NativeModes.swift,
    cleared on sign-out), so coming back to it shows the list at once instead of an empty page that fills a moment later.
  - 120 Hz (the user asked, Dec 2026): project.yml sets CADisableMinimumFrameDurationOnPhone, without which iPhone holds
    the app's own animations (SwiftUI springs, the dock, switches) at 60 Hz; scrolling was 120 Hz either way. No
    animation may run nonstop: it keeps the screen at its fastest rate and drains the battery (the dock flight bar's
    ring used to drain over each whole 15-second tick; now it eases for 0.6 s and rests). TimelineView(.animation) only
    for short moments (the "Updating" pill).
- Design pass (Dec 2026, the user asked for design improvements; website, end of styles.css "Design pass"): standby
  estimates look the same everywhere: OddsTag compact = a pill in Home's meter colours (Light green, Moderate amber,
  Heavy red; Moderate was blue), full (Routes results, flight screen) = EstMeter + the level, the reasons on a grey line
  below (was a blue box). Request counts, data sources and "add a key" tips are for the admin only (window.__wpAdmin,
  set in App: Stats, the boards' AeroDataBox/gates line, the 50-row and partial-results boxes; everyone else gets
  "Some departures may be missing"). Routes result cards show the date only when it isn't the day searched (day prop),
  a single flight's length once (in the time line), and no "Schedule data from …" once the dated check confirmed the
  flight (leg.verified). The Plan B box names the backup by its letter ("Plan B is below"). Home has no Estimate check
  card until a flight is marked (like the app). Landing: in light mode the top bar is dark while over the dark hero
  (.land-nav.over-hero, one IntersectionObserver on #top, no scroll listener). Flight screen: Check ticket price spans
  its card (.price-panel), the airline name sits under the flight number, sections inside a card are split by a thin
  line (.sub, was a 2px ink rule). Boards wrap the flight line between parts (DotLine: "DL100 · Boeing 737-900").
  Close buttons (.pm-close) are grey; the sign-in board is board black with neutral grey tiles, headings and lines (.board/.flap; the app's DepartureBoard the same; were navy). The dock's flight bar picks the longest wording that fits each line (useFitText:
  "Boarding now · Gate B10" → "Boarding · Gate B10" → "Boarding now"; "DL789 · ATL → LAX" → "DL789 · LAX") instead
  of cutting it with "…" when the bar sits beside the folded dock.
- Older look (Nov 2026, based on a banking-app reference the user sent): every screen starts with a blue area
  (.hero, gradient --hero-a → --hero-b, full width, also the theme-color) and the content sits on a rounded
  sheet over it (main.stage). Light mode: #F3F5F8 page, white borderless cards with a soft shadow (--shadow,
  --card-line transparent), royal blue --airway #1F55C4. Dark mode: deep navy (#070C1A background, #111A2E
  cards, outlined, no shadow), --airway #4DA3FF. Pill buttons and segmented switches, 14px-radius boxes with a
  blue focus ring. Colors are CSS variables in styles.css; the newest look is the last block of the file.
  Settings → Appearance (system/light/dark, default system) sets data-theme on <html>
  via window.applyTheme in index.html, applied before first paint (later changes fade via html.theming).
- Safari's bars on iPhone (iOS 26+): the page background (html/body) never changes with scrolling (Nov 2026, after a
  screen recording): it is the page colour (--paper; --sheet on sign-in; blue only behind the splash). The blue .hero
  draws itself under the clock (body:has(.hero) padding-top 0, hero pads the safe area) and .hero::before keeps the
  pull-down bounce blue, so the background only shows under Safari's bottom bar, where it must match the page.
  The old html.at-top switch (scroll listener + :has() colour rules) flashed a blue band at the bottom whenever a page
  was at the top and made scrolling stutter (every flip restyled the page): don't bring it back, and don't add fixed
  edge strips (.edge-bottom drew a black bar, .edge-top a white line). Pages fill the screen exactly (.app
  min-height 100svh, never dvh and no extra height: dvh changes as Safari's bar moves and made scrolling jump, and the
  old extra 80px made short pages bounce back on every flick); .stage and .auth-sheet carry a box-shadow below for the bounce. Full-screen views
  (.fl-sheet, .assist) are fixed layers, so Safari may darken the bars there.
- Boxes are soft, not outlined (second pass, the user found dark boxes with borders "boxed"): cards have no
  outline in either mode (--card-line transparent); typed boxes, chips, quiet buttons and the segmented switch
  are a tint of the card (--field = 6% ink on the card, --field-line a faint edge), 16px radius. Check boxes
  are a round tick inside a pill (.check; blue fill + white tick and a blue pill edge when on).
- Motion (end of styles.css): --spring / --ease curves; tab panes (.pane) fade up when shown (fill "backwards", never
  "both": a transform left on .pane traps position:fixed sheets inside the tab — it did with AircraftSheet, ExploreSheet); cards rise one
  after another (animation fill "backwards" so a pressed card can still shrink); buttons and cards shrink
  slightly when pressed; sheets slide up with a grab handle; menus, toast and the tab bar spring in; the
  status dot of a flight in the air pulses. prefers-reduced-motion turns all of it off.
- Icons: one solid, rounded style (ICON map + <Icon name>, even-odd cut-outs) for the tab bar
  (home, routes, flights, map, requests) and header (info, ask, bell, plus). Exception: the bell and the Ask Waypoint chat bubble are thin outlines
  in X's plain style (Dec 2026, the user found X's icons "more subtle and clean"; our own shapes, not X's): a rounded
  bubble with a short tail and no dots, and a bell with straight flared sides, a flat base and a small clapper; stroke
  1.6 on a 24 grid, 24px in the header (.hero .icon-btn svg). The iPhone app draws the same shapes (HeaderGlyph in
  Screen.swift); keep the two in step. Inside buttons and text use
  <InlineIcon name> (same icons, currentColor, .inline-icon), never colored emoji (no 🔔 ✈ ⏰ 👍).
- Boxes: every input/select is 50px tall (styles.css end) so side-by-side boxes line up; labels in
  .row/.pair stay on one line (their grey hint lines wrap; a label too long to share a row gets its own: Settings →
  Connections uses .row.single); buttons beside a box match it. CodeField keeps the last good code when
  a typo isn't found and says so ("X" not found, so LHR is still picked).
- Time format: Settings → Appearance → Time format (settings.clock '12' default | '24'). Data stays "HH:MM";
  tm(v) in app.jsx formats for display ("13:05" → "1:05 PM", keeps a trailing " UTC"), fmt12 = tm. App sets
  window.__wp24 and html.clock-12 while rendering; in 12-hour mode the struck scheduled time sits under the live
  time (.clock-12 .fl-time s). Wrap any new time you show in tm(). tmSmall(v) = tm() with a smaller AM/PM (.ap, 0.56em)
  for big times in tight rows (the departures board's time column, TimeLine); never on small text (13px makes AM/PM
  unreadable). Lines of parts that may not fit ("DL100 + DL200 · 7:00 AM", folded trips, the board's "8:45 PM · Los
  Angeles") use DotLine({ parts, right }): it wraps between parts, never with "…" and never inside a time, and no line
  starts (or, right-aligned, ends) with a dot (each part carries its dot; .dotline clips the one at a line's edge).
  The board's codes stay level when one side wraps (.nd-route align-items start, .nd-line as tall as the codes).
  Narrow phones (max-width 370px block at the end of styles.css: 360px Android; every iPhone is 375+): switch labels
  wrap to two lines, the departures board tightens its gaps and 12-hour time column, the flight sheet's cells drop to
  17px. Check with a 12-hour clock: "10:15 AM" is the widest time. The choice is saved on the account:
  lib/prefs.js (Upstash pf:<id> { clock }, GET/PUT /api/prefs); the website PUTs on a tap and adopts the server
  value on open. Notifications follow it: prefs.apply(uid, payload) rewrites "HH:MM" in title/body (inbox.add,
  watch pushes in alerts.run, pushAll, fare pushes) and in Live Activity depTime/arrTime/alert (apns); unset = 12.
  iPhone app: Shared/Clock.swift (Clock.show / Clock.short, UserDefaults wp.clock), profile menu → Time format
  (PUT /api/prefs, .wpClock → window.__wpSetClock in web pages; ClockWatch in Clock.swift redraws only the views that
  show a time: Clock.is24 reads an @Observable counter that UserDefaults changes bump, so no .id(clock) rebuild, which
  shut the profile menu, reopened Settings and blanked Home), read from
  /api/prefs at sign-in and from the site's wp message; the watch gets it in WatchLink's context (clockText).
  Home airport and usual airline are saved on the account too (Dec 2026, prefs pf:<id> { homeAirport, homeAirline },
  same PUT /api/prefs): the website adopts the account's values on open (pushes its own when the account has none) and
  PUTs when Settings/the profile menu change them (prefsReady/sentPrefs in App); the app adopts them at sign-in
  (AppState, also pushes its own if missing) and PUTs from SettingsView (airport after it's checked, airline at 2
  letters or cleared). Routes (website useOnChange; app RoutesView/BoardView/others .onChange of the AppStorage) follow
  a change at once.
  Also in prefs (Dec 2026): lastCall (false = no last-call alert; website Settings → Phone alerts checkbox, app
  Notifications toggle) and commutes (cleanCommutes: max 6 × { id, from, to, days 0–6 with Sunday 0, after HH:MM or "",
  label ≤30 }; only the app shows them so far).
- Sign-in: focusing a box adds html.auth-typing (room under the form)
  and scrolls the box to ~38% of the visible screen (visualViewport), so the keyboard never covers it.
- Saved first: flight lookups (Flights tab, FlightSheet) show the phone's last copy at once via peekCached (up to
  12 h) with SavedNote "Saved N min ago · updating…", then the fresh result; if updating fails the saved copy stays
  with a note. Routes searches (one way, no nearby airports) do the same when the phone's copy is older than its TTL.
  The full-screen flight view's actions are .fl-actions.compact: Check loads on your travel site + quick-acts (Ask
  others, Add to Home, Seat map, Remind me). Size scale at the end of styles.css: primary 52px/17px, secondary 46px/
  16px, chip 38px/15px, cards 22px corners; a .sheet form's submit .primary is sticky at the bottom.
  iPhone app: Haptic.success() / Haptic.removed() (Screen.swift) on add to Home, share loads, save/delete a stay, add
  a place, remove a trip.
- Motion (app.jsx transition(update, from, to), styles.css "motion"): View Transitions where supported and not
  Reduce Motion. The tapped element (lastTap, a capture click listener) gets view-transition-name wp-card and grows
  into the .fl-sheet (openFlight/closeFlight, shrinks back on close) or into main.stage (Home card → Flights tab).
  Tabs switch instantly (a whole-page cross-fade made the bars flash on iPhone; root view-transition animation off). <Tick v> slides a time in when its value changes (Home cards, flight hero);
  pills fade colors; cards scale slightly when pressed.
- Confirmations: never window.confirm. askConfirm(message, { ok, danger }) → Promise<boolean> shows ConfirmHost
  (mounted next to the app root): a bottom sheet with Cancel and a button named for the action (Delete, Remove,
  Sign out… guessed from the message by confirmVerb, red when destructive); text after the first "? " is shown as
  smaller detail; backdrop tap / Escape cancels. Any new "Are you sure?" must use it.
- Escape (computer or iPad keyboard) closes only the layer on top: useEscape(onClose, open) puts the layer on a stack
  (escapeStack) and one keydown listener calls the top one, so a confirmation over a sheet closes just the
  confirmation. Every sheet, menu, panel and host uses it (ConfirmHost, ActionsHost, FlightSheet, FlightPeek,
  ProfileMenu, NotificationPanel, Assistant, QuickAdd, TripSheet, TripStaysSheet, AircraftSheet, ExploreSheet,
  BetaSheetShell, HomeScreenGuide); add it to any new one. CodeField's Escape while typing only cancels the typing.
- Type: the phone's system font (San Francisco on iPhone) for both --text and --display; no web
  fonts. Sizes are calm, Soar-like: primary buttons 17px, secondary 16px, panel titles ~18px.
- Haptic taps (haptic() in app.jsx): Android only (navigator.vibrate, canVibrate). iPhones can't (the
  hidden-switch trick was blocked from iOS 26.5; the user is on iOS 27), so the Settings → Appearance →
  Haptic taps switch and "Test haptic tap" are hidden there. One capture-phase click listener ticks for
  HAPTIC_TARGETS (tab bar, segmented switches, chips, header icon buttons, add-plan buttons, checkboxes,
  [data-haptic]); settings.haptics (default on) → window.__wpHaptics.
- Phone alerts: every flight on Home gets them automatically (settings.autoAlerts, default on; Settings →
  Phone alerts switch). Once notifications are allowed, an App effect keeps one /api/watch per trip in
  step with Home (watchSig: trips and their flights), saves plan.watch, and deletes watches for trips
  that left Home. iPhone only asks permission from a tap, so adding a flight (addToPlan) asks once;
  trips without a watch show "Turn on phone alerts". To save AirLabs requests, alerts.run checks a flight
  every 30 min while it's more than 3h before departure or cruising with 1h+ to go (lastCheck, per flight; both
  counted from the times plus the last known delay), else every 10 min, until an hour after it really lands (endOf).
  Flights not on Home: "🔔 Alert me about this
  flight" on a Flights lookup (flightAlerts screen key, its own one-option watch); hidden for flights
  already on Home.
- Tab bar = the Departure dock (Dock in app.jsx, styles.css "Departure dock", Dec 2026): a dark floating dock in the
  departures board's colours (#111318, always dark), full width up to 440px. The active tab sits on a light tile
  (.dock-tile, rendered inside the active button) that glides to the next tab while the other icons glide too (FLIP:
  rects measured on tap, else after each switch); its name flips in letter by letter (flapText, split-flap like the
  sign-in board). Requests shows a red count of unread bell items that link to ?tab=requests. From 24 h before the next
  first-choice flight (nextFlightOf, shared with HomeHero) until it lands, a flight bar (.dock-live) rides above the
  dock: flight, route, "Boards ~time" (departure minus boardingLead: 50 wide-bodies / 30 regional / 40) or "Lands",
  gate, a countdown ring; on Home only once the blue top has scrolled away. Tapping it grows into the Flights tab
  (transition). Scrolling down folds the dock to one round button with the bar beside it (.folded; only when the bar
  shows), scrolling up or near the top unfolds; the scroll listener only flips state on the dock, never on html.
  .app bottom padding and the toast move up while the bar shows. Keep the class tabbar on the nav (haptics, in-app).
- Header = the blue area (.hero): profile icon top left (ProfileMenu opens from the left), a greeting
  ("Good morning, <first name>"), then Ask Waypoint chat and the notification bell. On Home (HomeHero) it adds
  the next flight (first choices only: big DEP ✈ ARR, flight · day · time, "Leaves in 3h 18m" with a small ring,
  using Home's live delay via PlanTab onStatus; tap opens the flight) and three round shortcuts: Add flight
  (QuickAdd: airline + flight number + date → add straight to Home, or go to Routes), Find routes, Tips.
  Other tabs show the page name and one line about it (TABS label/title; hidden in the iPhone app).
  The Settings screen keeps a "‹ Back" button since it isn't in the tab bar.
- Notification bell (useInbox, NotificationPanel; server lib/inbox.js, GET /api/inbox, POST
  /api/inbox/read {id|'all'}, DELETE /api/inbox/:id|all): every notification Waypoint sends, per
  account in Upstash nt:<accountId> (newest 60, 30 days), whether or not a phone push went out:
  answers to your requests (always), new requests (if Notify me = all), flight alerts for watched
  trips (watches now store the account id), the admin's notices (kind 'news') and, for the admin, feedback. Red badge = unread; tapping one marks it read and opens
  it (goUrl: ?tab=requests or ?flight=&date=); ✕ deletes one, "Clear all" (confirm) and "Mark all as
  read". Polled once a minute while the app is visible. Notifications about a flight carry expires =
  2 hours after it lands (flightEndsAt in server.js: real arrAbs for watched-trip alerts, else the
  departure in the airport's time zone plus flying time by distance at ~480 mph + 30 min; never less than 2 hours
  from when it's sent) and leave the bell then, like flights on Home; others keep 30 days.
- Ask Waypoint (Assistant, chat-bubble icon in the header on every screen): a rule-based helper,
  no AI and no key. It matches words to: next/last flights on a route after/before a time
  (apiCached /api/search, nonstop unless "1 stop"), a flight's status (apiCached /api/flight),
  shared loads (the Requests feed via refreshLoads/loadsFor, nothing else), or a HELP topic
  (answerHelp: first keyword weighs most; "trips" also finds "trip"; a keyword with a space is a phrase, like
  "my flights" or "home screen". Never use a common word such as "my", "where" or "go" as a keyword: "my" made
  "where is my profile" answer about My flights). It remembers the last flight ("that flight", "the second one").
  The chat lives in App state for the session only.
- Trip planner (Ask Waypoint: "plan a trip…", "where should I go", "somewhere sunny…"; server
  lib/tripplanner.js, POST /api/trip-plan, max 15 plans per person per hour): parsePrefs reads weather,
  crowds (incl. "isn't too busy"), budget ($ amounts), interests, region, month, days from the words;
  QUESTIONS asks only what's missing (chips, or "Skip the questions"). With the admin's Claude key
  (keys 'claude' / ANTHROPIC_API_KEY, @anthropic-ai/sdk) Claude writes 3 picks via structured output
  (claude-opus-5-5, effort medium, server-side fallbacks "default"); on no key or any error it scores
  the built-in guide lib/destinations.js (typical highs by month, wet and busy months, cost, food,
  ideas → day-by-day itinerary, each idea once then free days) and says why it fell back.
  Claude credits (lib/credits.js, GET /api/credits, PUT /api/admin/credits): each person gets a monthly
  allowance (admin setting cfg:credits, else CLAUDE_MONTHLY_CREDITS, default 50; 1 credit = 1 cent from
  Claude's token usage at $4/$20 per M); spent in cr:<id>:<YYYY-MM>, refilled on the 1st (UTC). Out of
  credits → the built-in guide with a note. Each Claude plan says what it used and what's left; Settings →
  Claude credits shows the total. Under API keys the admin sets everyone's allowance and their own
  separate limit (cfg:credits.admin; blank = no limit), which only the admin can see or change.
  TripIdea cards: day-by-day plan, Save itinerary (screen key 'itineraries', on the phone), Flights
  home → airport. Saved ones live in Map → Saved trips.
- Home (tab id 'plan', the old Plan tab) is the first tab and opens on every app open ('tab' is in
  ROUTE_KEYS). Saved flights show as PlanFlightCard, laid out like the flight screen's FlightHero
  (logo, status pill, big codes, arc, live times red/green with the scheduled time struck through,
  gates). Flights from 6h before departure to 2h after landing update by themselves while Home is
  open (on open, then every 5 min) through apiCached's 5-minute phone cache; Refresh live status
  fetches every flight in a trip fresh. Tapping a card opens it in the Flights tab (flightRequest,
  same cache), so another flight is one lookup away.
  Home remembers the last live status per flight on the phone (localStorage wp.homeStatus, segKey → the liveFor
  result with `at`, kept a day, only flights still on Home; not for family links), so opening the site shows
  the last delay at once instead of the timetable. Coming back to the page (visibilitychange/pageshow/focus, 45 s apart) checks at once instead of waiting for the
  5-minute timer, and a trip's flights are fetched in parallel. Refresh live status uses apiFresh, which also replaces the
  phone's 5-minute copy so the background check can't bring back an older one; a quiet check that fails or
  finds nothing keeps what was shown.
  Home layout (Nov 2026, the user found it cluttered): each trip's heading is a blue date tile (.trip-date, month
  + day) beside the route in large type (.trip-title "LAX → ASE", from the first option's first/last airports;
  under it Today/Tomorrow/weekday and the backup count). "First choice / Backup N" labels show only when a trip
  has backups. A card's foot holds only gates and landing weather (its date shows only when it differs from the
  trip's). Under each option: Loads, I flew this, Edit (reveals Move up/down, Remove). Under each trip one row of
  small chips: Refresh, Share, Cost, More; More folds out the checklist, companions, Turn on phone alerts,
  Delete trip and the notes. Keep new trip controls inside More, not as extra rows. Styles: last block of styles.css.
  "Where can I go?" results are kept 30 min on the phone; a saved one says so with "Check again" (apiFresh), and
  a new APP_VERSION drops every saved lookup except /api/flight once (wp.httpVer).
  Each option row is Loads + a ••• button; it and press-and-hold on a card (Hold / useLongPress, right-click
  on desktop; a hold needs 600 ms, no scroll in the 700 ms before the finger lands or while it's down (lastScrollAt,
  a capture scroll listener) and under 6 px of drift, so stopping or starting a scroll never opens it) open optionMenu via askActions: I flew this, Open flight details, Move up / Make first choice /
  Move down, Remove. The trip's chips are Share with family, Cost, More ••• (Update every flight now, Checklist
  and travel companions, Turn on phone alerts, Delete trip). askActions(title, [{label, danger, run}]) is the
  bottom choices sheet (ActionsHost next to ConfirmHost). The blue top shows "Next trip" by date when no flight
  has saved times.
  A saved "in the air" report long past its landing time is stale (the check that would say "landed" never came, e.g.
  while lookups were paused): flightStatus shows Arrived 45 min after arrAbs and landedAt treats it as landed 3 h
  after, so the card still leaves Home (same rule in the app's FlightStatus.of and the watch).
  Removing a flight or trip asks first (askConfirm); "Select flights to delete" picks options
  (or whole trips, or Select all) and deletes them after one confirm. Options leave Home by
  themselves 2 hours after their last flight lands (live landing time when known; a flight with
  no live report gets one cached check first, or waits 8 hours). The gate on a card is labelled
  "Departs <airport>". Cards add a plan-next line ("Leaves in 42m · gate 44" within 4 h, "Lands 7:18 AM · in 8h
  26m" in the air, "Landed · bags at belt 7"); after take-off the foot shows Arrives terminal/gate/belt (liveFor keeps
  arrGate, arrTerminal, baggage, schedArrAbs). Trip headers say In the air / Landed / Today / Tomorrow by the real
  departure time on the phone's clock. Pull down at the top of Home (pull state, touch listeners in PlanTab) fetches
  fresh status for flights in the live window only. optionTrouble (Plan B) uses the landing delay once a flight has
  left. flightStatus takes schedArrAbs: in the air it says "· Nm early" (green) when landing 10+ min early.
  Flight lookup actions: one primary "Check loads" button, then .quick-actions (Add to Home, Alert me, I flew this,
  Seat map) as small icon buttons.
- Settings is not in the tab bar (Home, Routes, Flights, Requests). The profile icon top right
  (Avatar: first letter of the name on settings.avatarColor, else a colour picked from the account id)
  opens ProfileMenu: icon colour, Appearance, home airport/usual airline, All settings (the
  'settings' tab as its own screen with Back to the previous tab) and Sign out (confirms).
- My flights (Flights tab, f.mode 'log', FlightLog): a logbook of flights taken, kept on the phone
  only (screen key 'flown', not reset). Saved via "✈ I flew this" on a Flights lookup (uses that
  lookup's legs, no extra call), "I flew this" on Home (apiCached /api/flight, keeps aircraft + tail),
  or added by hand (lookup by airline/number/date, else From/To + optional aircraft and tail).
  Views: Places (country, then cities with their flights), Flights (newest first), Aircraft
  (grouped by type; AircraftSheet shows details, seats and each tail number with its flights).
  Import your travel history (Dec 2026, the user asked; website HistoryImport + NamePicker in app.jsx, app
  HistoryImportPanel in NativeModes.swift + TravelHistory.swift, same rules, keep them in step): the travel history the
  person downloads from their employee travel site themselves (an HTML table saved as .xls: Pass Rider #, Name, Boarding
  Priority, Flight "1190"/"0088" with no airline, Departure Date MM/DD/YY, Origin/Destination "ATL/BUF", ticket numbers),
  or a CSV / tab file (UTF-16 with a byte-order mark too), is read on the phone only (website DOMParser, inert; the app
  reads the tables itself): never uploaded, never fetched from the site. parseTravelHistory takes the first table with a
  header row (a "flight" cell and a "date" cell) and finds columns by name; numbers without an airline get the usual
  airline, else DL. "Whose flights?" = a dropdown of the names (grouped by pass rider number, else name; two people with
  the same name get the number's last 2 digits; the single rider ending -00 is ticked first, else the most flights),
  Everyone, and a count per name; it opens in place and pushes the preview down (a floating list let text show through
  its rounded corners). Saved entries hold only flight, airline, date, dep, arr (+ empty times/aircraft), never names,
  rider or ticket numbers; future dates are left out, a flight already in My flights (flightId) or shared by two people
  is added once; a 380 KB guard keeps the list under sync's 400 KB; Undo takes out just those. A file Excel saved again
  (zip/binary) gets "download it again … or save it as CSV". Count log:import; Help import-history. Links
  ?tab=flight&fmode=log open My flights (website goUrl; app AppState.flightMode → FlightsView).
  The import also puts the places flown to on My map (Dec 2026, the user asked; 'visited' list): every airport in the
  ticked names' past flights (also ones already in My flights, so choosing the file again fills in the map: then the
  panel offers "Add N places to My map" alone), except the home airport and airports where that person only changed
  planes (flew in and on to somewhere else the same date; histories have no times; in and straight back to where they
  came from counts as a visit; a red-eye connection on the next date still counts). Each person on their own; oldest
  first; only places with a position. "It also puts N places on My map: Boston, London, Paris and 3 more." Undo takes
  out the flights and places it added. Website historyPlaces / placesLine / mapPlaces + editSynced (changes a synced
  list from another screen: saved and synced like a local change, and wp-sync-apply makes open screens follow); app
  TravelHistory.places / placesLine (checked equal to the website's on 3,000 random histories) and HistoryImportPanel
  prepare (reads My map with SyncEdit and the file's airports) / add / undo.
  The app picks the file with FilePicker (FilePicker.swift), which hands over a copy (UIDocumentPickerViewController
  asCopy: true, deleted once read), not SwiftUI's .fileImporter (Dec 2026, the user's report: tapping a file did nothing,
  as in their gym app). .fileImporter opens a file in place, which needs a File Provider bookmark made for the app's
  identity; the user's sideloaded install (signed with a tool, or run inside LiveContainer) has a signature that doesn't
  match the bundle id, so the picker handed nothing back. A copy needs no bookmark.
  The travel history page printed and saved as a PDF works too (Dec 2026, the user's Safari printout: Verdana 8.5 pt,
  one line per flight, headings that wrap, an empty Issue Date column). Website: pdf.js 3.11.174 (its last plain-script
  build) from cdnjs, loaded only when a PDF is chosen (loadPdfJs); its worker script is loaded on the page too, so
  pdf.js runs on the page thread (no worker from another site); getTextContent only, nothing drawn, no fonts or
  scripts run. App: PDFKit in TravelHistoryPDF.swift (each character's box from page.string + characterBounds), words
  and the text size in TravelHistory.pieces(from:) (size = median distance between neighbouring digits ÷ 0.6, so it
  holds for boxes that hug the ink or the line; a page whose text has no spaces splits words at smaller gaps).
  Both rebuild the table the same way (website pdfHistoryTable, app TravelHistory.pdfTable: step for step, keep them
  in step; checked equal on the same pieces): lines by y; the anchor line has "flight", headings chain up and down
  without digits (down only at the headings' own line step and nearer them than the first flight); rows = lines with
  a date in the median size (±15%, so the browser's own header and footer drop out); wrapped cells = same-size lines
  within 1.07 line steps of a row (up to 3 steps, so a note under the table stays out); columns = 0.5 pt bins covered
  on enough lines (15% of rows, at least 2), merged across gaps up to 0.6 em; middle/top/bottom alignment from how
  the wrapped lines sit around the date's line decides which row they join; a word broken after a hyphen is joined
  back. Messages: PDF reader didn't load (website), couldn't open the PDF, no text (a photo or scan), no flights.
- Map tab (id 'map', PlacesTab): places you've been, added by hand (CodeField airport/city + Add to
  map), by Explore's "I've been here", or by a travel history import (see My flights), kept on the phone and synced
  (screen key 'visited', not reset). PlacesWorldMap uses the same
  NASA/OSM tiles as FlightMap; the home airport is a gold dot with thin lines to each place; code
  labels hide when they'd overlap (declutter on zoom); tap a dot for its city. Stats: places,
  countries, farthest from home. No API calls (coordinates come from /api/airports/list).
  Your places: each country's cities take one line (OneLineChips: a hidden copy measures every chip, so as many
  as fit plus "+N more"; tap for all, "Show less" folds back; re-fits on resize). The app's MyMapView does the
  same (PlaceChips + FlowLayout in Components.swift): one "Your places" card, flag + country + count, tap a city to
  show it on the map (the page scrolls back up to the map first, then the map flies there; the shown place's dot is
  bigger with a soft ring, ScrollViewReader + map.id("map") in MyMapView.show), press and hold to remove it (asks first).
- Explore (Map tab → Explore, ExploreView; server lib/explore.js, GET /api/explore): "Trending cities"
  and "Trending countries" = the most-read Wikivoyage city/country guides over the last 14 days
  (Wikimedia pageviews top endpoint, one request per day; cities matched to served airports, countries
  via Intl names + COUNTRY_ALIASES, flown into their busiest airport). Nobody publishes current
  visitor numbers, so this measures travel interest. A link under the lists opens "Top cities of
  2025" = Euromonitor's Top 100 City Destinations Index (TOP_CITIES; update each December).
  Photos and text from Wikipedia page summaries (960px thumbnails, CC BY-SA, credited). Saved 14
  days in Upstash (explore:v2), rebuilt in the background: ~35 Wikimedia requests every 2 weeks,
  no flight API calls. Cards open ExploreSheet: Find flights from home (openExplore → Routes; hidden
  for your own country) and "I've been here" (adds to My map).
- Routes and Flights start clean on every app open and on sign-in/out (resetRouteSearch
  clears the r.*, lb.filter, f.* (not f.mode), d.* and a.* screen keys, so every date is today): home airport, today, nonstop only, no results; Shared
  loads filters go back to From = home airport, any day, best chance. Exception: a reload
  within 20 minutes of opening the employee travel site (lastLoads.at) keeps the search.
- Flight UI: AirlineLogo (from /api/logo/:code?v=2, a server cache of gstatic/kiwi/avs logos,
  square marks first; falls back to a code badge), TimeLine rows, FlightHero/FlightProgress/FlightMap at the top of
  LegDetail (Flight tab, and FlightSheet opened by tapping a flight in Plan, Routes results,
  Departures or Shared loads). The map is Leaflet loaded on demand from cdnjs, aiming for
  an Apple Maps look without MapKit: NASA GIBS BlueMarble_ShadedRelief_Bathymetry daytime
  imagery (free, no key, native zoom 8) in both themes, falling back after 3 tile errors to
  OpenStreetMap; big-city labels from /api/airports/list (rows carry lat/lon); the plane
  sits on the route (live position, else by time; nudged off the end dots); routes across the Pacific keep their
  longitudes continuous (179, 188… not -172) and dots, plane and city names use near(lon), so the map shows one
  arc over the ocean; My map splits such lines at the date line (splitAtDateLine); credits are
  behind a small "i" button (keep it; NASA/OSM ask for attribution); no extra
  API calls beyond /api/flight (cached 5 min on the phone).
- Countdowns, progress and pills redraw from the phone's clock via useLiveClock() (one shared 15 s timer + an immediate
  redraw on visibilitychange/pageshow/focus; no API calls). Use it in any new component that shows a countdown.
- Flight status pills (flightStatus/StatusPill in app.jsx): Cancelled, Diverted, Delayed Nm,
  On time (live, within 3h), Scheduled, Departed (first 15 min), In the air, Landed, Arrived
  (10+ min after landing); shown top right on the flight card, Flight info, Plan cards and
  Departures/Arrivals rows. Progress bar and arc plane follow time (or live percent) and
  update every minute.
  Live times (timeTone) are red when later than scheduled, green when on time or early, plain
  when there's no live time; the scheduled time shows struck through beneath.
- "See the seat map" (seatMapUrl in app.jsx, seatMapURL in FlightViews.swift; future flights only): a link out,
  nothing is read. Delta → delta.com/flightsearch/search?action=findFlights&tripType=ONE_WAY&originCity&
  destinationCity&departureDate=MM/DD/YYYY… (the format Delta's own deals page uses; results have a Seats link
  per flight); other airlines → Google Flights for the route and day. A hint says open seats on a map are
  not loads. Seat counts from maps are never typed into or mixed with the shared loads.
- Flight time (FlightTime, after Flight info on the flight screen; server airTimeFor() → legs[].airTime, no extra calls):
  Scheduled (gate to gate, timetable), Planned in the air (FlightAware scheduled_off→on), Expected now (while not
  landed: latest wheels/gate estimate to the latest landing time), Actual: wheels up → wheels down (FlightAware
  actual_off/on, else AeroDataBox runwayTime) or left → arrived (gate/actual times) when no runway times; "In the air
  for Xh so far"; the difference is compared like with like (air vs planned air, else vs the timetable, with a hint
  that the timetable includes taxiing). The entry's raw `wheels` is dropped from the response after building it.
- PlaneCard (between Flight info and the map) shows the aircraft prominently: name, type,
  tail, age, engines and the cabin seat counts (replaces the old Aircraft/Cabins sections).
- Shared loads: FlightLoads (Loads sheet, flight screen) and Routes → Shared loads
  (LoadsBoard: filters, best-chance sort) read the Requests feed via useLoadsFeed (one
  fetch a minute at most). POST /api/requests/loads shares loads without a request.
  Chance colors come from open seats minus the standby list (green ≥5, yellow 0–4, red <0).
  LoadsBoard's "Waiting for loads" choice (f.waiting) is shaped like Sort by beside it (small label, then a 50px
  box, .check.box-check "Show them"), so the two boxes line up instead of a two-line check pill.
- "I'm listing on this flight" (Dec 2026; lib/listing.js, GET /api/listing?f=FL|DATE,… → { "FL|DATE": { mine, others } },
  POST /api/listing { flight, date, on, depAbs }, 60 changes an hour each): a count of other Waypoint users listing on a
  flight, never who. Upstash ls:<flight>:<date> = { ids (sha256 of account + flight + date, so nobody can be followed
  across flights), exp = departure + 2 h }. No loads, no history. Website ListingBar under a flight's quick actions
  (Flights lookup and the flight sheet); app ListingChip (Listing.swift: flight screen, FlightPeekSheet). Future flights only.
- lib/engine.js: routes (AirLabs weekly patterns), codeshare dedupe onto the
  operating flight (regional carriers shown under their mainline brand via
  REGIONAL_BRANDS), connection search up to 3 stops with Pareto pruning.
- Routes → "Leaving after" (r.after, HH:MM, blank = any; cleared with the other r.* keys): sent as after= to
  /api/search for the outbound only → opts.afterMin; the engine skips first flights whose local departure
  minute (leg.depMin) is earlier, before the per-stop result caps, and the Google backup results are filtered
  the same way. No extra API calls (the airport route lists are the same cached ones). "Arriving by"
  (r.arriveBy, a date and time, since overnight flights land the next day) → arriveBy=YYYY-MM-DDTHH:MM →
  opts.arriveBy: trips whose last flight lands later (local date + time at the To airport) are dropped, also
  before the caps and in the Google backup. Both apply to the outbound only.
- lib/verify.js: corrects first flights against AeroDataBox's dated schedule
  (AirLabs patterns go stale across seasons, e.g. DL2235 07:25 vs 08:05).
  AirLabs also keeps a flight's old season next to the new one (DL2957 ATL-YYZ at 08:05 and 08:55): engine
  currentLegs/supersededIds drop the older-updated pattern of the same flight + route when they share a day (both
  dated; else both kept), in routes, departures and arrivals. When the schedule check didn't run (no AeroDataBox key,
  its lookups paused, or it failed) /api/search adds unchecked + uncheckedNote, shown above the results on the website
  and in the app.
- Airport and airline boxes use CodeField (type-ahead): lists from /api/airports/list
  (lib/airports.json) and /api/airlines/list (Travelpayouts free data file, saved 30 days,
  merged with the curated AIRLINES list), cached on the phone a week. Only real codes are
  accepted: pick a suggestion, type the code, or a city/name that clearly matches.
- Flights tab (id 'flight') has a Flight / Departures / Arrivals switch (f.mode); the old
  Departures tab is gone from the bar. DeparturesTab takes dir 'dep' | 'arr' (state keys d.*
  / a.*). /api/arrivals mirrors /api/departures: AeroDataBox arrivals board, else AirLabs
  routes by arr_iata via engine.arrivalsForDay (flights can leave the day before).
- Departures/Arrivals board rows: sorted by local date + time; flights from an earlier date (last
  night's late departures that AeroDataBox returns in today's window) are dropped, and the server only
  attaches AirLabs live status whose dep_time/arr_time date matches. On today, flights that left more
  than 15 min ago fold under "Show N earlier flights". boardStatus gives the pill: green on time /
  early / departed on time, amber 15–59 min late, red cancelled / diverted / 60+ late, blue in the
  air, grey scheduled. The time column shows the revised time (timeTone colour) over the struck
  scheduled time; under the pill one line holds Term, Gate (TBD for today's upcoming flights) and the
  standby estimate. "UTC" shows only when arrUtc === true. AeroDataBox often lacks gates, so for
  today's board addGates() in server.js fills them from AirLabs schedules (one request per airport and
  direction, cached 10 min; only same-date rows).
- lib/aerodatabox.js: RapidAPI, 1 req/sec queue; departures and arrivals boards by 12h windows,
  flight by number/date, flights by tail number (where's my plane).
- lib/store.js: optional Upstash Redis shared cache (gzip), usage counters.
- Offline (public/sw.js): Waypoint's own files network-first with the saved copy as fallback, cdnjs
  React/Babel and /api/logo cache-first (wp-shell-v1); other /api never cached by the worker. Root keeps
  the last /api/auth/me in localStorage wp.me and opens the app from it with no signal; apiCached falls
  back to any old copy when the network fails ({stale}); OfflineBanner says so.
- Home extras: weather where each flight lands (useTripWeather → GET /api/trip-weather?at=IATA@ms,…,
  Open-Meteo, cached an hour; storms flagged); Plan B box (optionTrouble: cancelled, 30+ late, missed
  connection, or Heavy) → backups view to the final airport; TripChecklist (plan.checklist {done, custom},
  synced with the trip; calendar via reminderUrl); Companions (POST /api/companions/send by member email →
  their bell, tr:<id> 60 days, ?trip=<id> opens openSharedTrip; plan.companions [{id,name}];
  /api/companions/notify "got on / didn't get on", 30 per hour). alerts.run also pushes tight/missed
  connections (next flight in the same option; spare < 40 min; once per level).
  Backup cascade (alerts.js cascade, Dec 2026): before Plan A's first flight leaves, if Plan A is cancelled, a connection
  will be missed, or it is 15+ min late so a later backup now leaves first, one "Switch to Plan B?" alert names the
  backup (time, gate, "in N min"); once per reason + backup (w.last.__cascade), only statuses the run already has.
  Last call (alerts.js lastCall): 30–55 min before Plan A leaves, once per flight (w.last.__lastCall), "Last call: check
  loads for DL1234" + the backup; url /?flight=&date=&loads=1 (website: a toast pointing to Check loads; app AppState.open
  opens the flight, then TravelSite.open with the number copied). Skipped when prefs lastCall === false.
- Fare watch (lib/farewatch.js, fw:all; GET/POST/DELETE /api/farewatch): "Alert me if it drops" under a
  live price; max 5 per person; alerts.run checks ~15 due watches per run, each about once a day, via
  livePrice (serpapi limit applies); drop of $10+ or target reached → bell + that phone's push. Called "Ticket price
  alerts" everywhere (Dec 2026, the user asked what "Ticket price watches" meant): for when you might buy a regular
  ticket instead of flying standby; each one ends after its flight's day (alerts.run drops past dates). Website:
  PriceWatches panel right under Phone alerts (explains itself; Remove asks first); app: Settings → Notifications →
  Ticket price alerts (PriceWatchesView: "What this is", the list, a trash button that asks first). No screen sets a
  target price, so the help never promises one.
- Routes → Anywhere (AnywhereView; GET /api/anywhere?from&date&airline): nonstop destinations, ranked by the
  best lib/odds estimate (freq-aware), flights within 45 min skipped; tapping one fills Routes and searches
  (autoSearch). Counts as a lookup. Flights come from anywhereFlights() in server.js, best first (Nov 2026; the
  weekly list alone missed most of LAX): 1. AeroDataBox's dated departures for that exact day (adbaw:<from>:
  <airline>:<date>, 30 min for today, 6 h for later days; ~2 units per new airport+day; airline set → its own
  numbers incl. codeshares, else operating flights only; plane names sized by planeCode()), 2. the airport's own
  website, today only (lib/airportsites.js, site:<from> 20 min), 3. AirLabs' weekly route list. The response's
  source { kind dated|site|weekly } drives a hint under the list.
- lib/airportsites.js: readers for airports that publish their departures openly: MSP (mspairport.com table,
  100 rows a page), DTW (proxy.metroairport.com JSON, next 12 h only, so `until`; Delta Connection rows come as
  9E/OO… + Delta's number → DL, codeshare rows grouped by destination + gate), SFO (flysfo.com/flysfo/api/
  flight-status, ~16 MB JSON with codeshare flags and aircraft). ATL, LAX, SEA, DEN and BOS sit behind bot
  checks (Nov 2026): never work around those; add an airport only if its list is open. A site that changes its
  page just returns nothing and Anywhere falls back to the weekly list.
- Routes → Cost (CostView, estimateCost; lib/costs.js tables via GET /api/cost-tables, admin PUT
  /api/admin/cost-tables {…|reset}, Upstash cfg:costs; Settings → Cost tables): Delta non-rev = taxes only
  on flights coming back INTO the US: US arrival/customs/immigration/APHIS + what leaving that airport adds, which
  differs by airport: deltaAirports (economy, from real quotes: JNB 0, CDG 75.59, YYC 41.87), else airportFees (researched Oct
  2026: [USD, how worked out] for ~20 airports: Canada AIF+tax+ATSC, UK APD Band B + charge, AMS/FRA/MUC, NRT/HND,
  ICN, MEX, CUN; shown with a note), else the country table + UK APD (US always Band B) as a rough guess
  (delta.leaveFees); Sept 11 fee if connecting on domestically. No $23.40
  arrival tax from t.zone (Canada except far-north/Edmonton/Newfoundland, plus Mexican border airports: the
  225-mile zone pays domestic ticket tax instead; seen on a real YYC-MSP breakdown). RealQuote ("Know the real
  price?", one Delta flight into the US) → POST /api/cost-quote {from,to,total} (signed in, 20/day each):
  total − US fees saved as deltaAirports[from] for everyone; typed by hand, never read from the travel site; ZED = per flight a fare from the zone (miles via
  codeMiles: 450/750/1600/3200/4080/5000/6100/7100/∞) × Low/Medium/High level (levels table by airline,
  else zed.defaultLevel, changeable per flight) × businessFactor, plus that flight's taxes. One way, round trip
  (outbound legs reversed) or multi-city. Home trips' "Estimate cost" prefills it (costRequest). All USD
  estimates; the default ZED chart (zed.sample) is calibrated on real myIDTravel quotes (Etihad JFK-AUH zone 8
  Low 410 AED ≈ $112, Saudia AUH-RUH zone 2 Low $29; Medium/High guessed) until the admin saves all 9 zones.
  Unlisted airlines use zed.defaultLevel (L); every ZED flight adds zed.fee (myIDTravel fee, ~$2.50).
- My flights → Year (YearInReview): miles (codeMiles from the airport list), hours, airports, countries,
  longest, busiest month, favorite plane; "Share as a picture" draws a 1080×1350 canvas → navigator.share.
- Admin Settings → Usage (AdminDashboard; GET /api/admin/dashboard): people today/week/month, devices,
  each service's use with a month-end projection, top searched routes (st:routes:<YYYY-MM>, counts only),
  and people at 80%+ of daily lookups or Claude credits.
- Beta tools (Nov 2026; lib/beta.js, Beta.swift in the app). The admin's switches (Settings → Beta, AdminBeta; cfg:beta
  {on, survey}, GET/PUT /api/admin/beta): on = a BETA label under the greeting in the blue top (BetaMenu: Send feedback,
  the survey, the welcome again) and a one-time welcome (BetaWelcome, localStorage wp.betaWelcome; it goes first and the
  Home Screen guide waits for the next open; not inside the iPhone app's web pages); survey = the survey is open (a card
  on Home, "Later" hides it 3 days, wp.surveyLater). GET /api/beta {on, survey {open, answered}, questions, kinds}.
  Send feedback (FeedbackSheet; profile menu, Settings → Feedback, BETA, ?feedback=1): POST /api/feedback {kind
  bug|idea|like|other, text 3–2000, page, version, device, src} → fb:all (newest 200, 10 a day each) + the admin's bell
  (kind 'feedback', url /?tab=settings&beta=feedback scrolls to #admin-beta); the admin sees name and email (Reply by
  email = mailto), Mark as read, Delete. Survey (SurveySheet, ?survey=1; GET/POST /api/survey): often, miss (up to 3),
  nps 0–10, pay, missing, other; one answer per person kept by a salted hash (sv:responses), shown to the admin
  without names or times (text answers sorted, not by time). Keys/words in lib/beta.js QUESTIONS, mirrored in
  Beta.swift SurveyChoices. Feature counts: track(name) in app.jsx / Usage.track in the app queue names (only those in
  lib/beta.js FEATURES, never what was searched) and send them 15 s after the first, or when the page/app goes to the
  background (sendBeacon; a page that is closing drops sends while the service worker controls it, so don't rely on
  unload), POST /api/usage {events, src web|app} → fu:<YYYY-MM> {uses, app uses, people as salted hashes}, written once
  a minute (and on SIGTERM). Tabs count after 1.5 s on screen. Admin "What people use" (this/last month, unused list).
- Help (Nov 2026; lib/help.js, GET /api/help): ~50 articles in 11 sections, one source for the website, the iPhone app
  and (public: true, 7 of them) the landing page. Body = paragraphs, "- " lists, **bold**; go: [[label, link]] opens a
  screen (links like notifications'); related: ids; web: true = website-only (the app hides it). Keep them accurate when
  features change, plain language, never "TravelNet". Website: hidden tab 'help' (TABS; ProfileMenu → Help & support,
  Settings → Help and feedback, Home's tips, Ask Waypoint's "Search Help for this", links ?tab=help, ?support=<id|new>);
  HelpTab = search (searchHelp: title > keywords > section > text, every word must match, plural s dropped), sections,
  article view (HelpText), one back button (a step back inside Help, else the last tab). Counts: tab:help, help:search,
  help:article (names only).
- Support messages (lib/support.js, sp:all newest 300, 60 messages each): people write from Help → Contact support
  (SupportPanel; GET/POST /api/support, POST /api/support/:id, /:id/read; 8 new a day, 40 messages a day); the admin's
  bell gets kind 'support' (url /?tab=settings&support=<id> → AdminSupport opens it; one note per unread conversation).
  AdminSupport (Settings, admin): To answer / Answered / Done / All, bubbles, Send answer, Mark as done / Reopen,
  Delete, Email instead. An answer → their bell ('support', url /?support=<id>) + Apple push (inbox) + web push
  (webPushTo in server.js, also used by broadcasts). Not signed in: PublicHelp (landing page section #help with the
  public questions + contact form; the landing nav and footer "Help"; SignIn "Need help signing in?" goes there, or
  shows it inline when there's no landing page) → POST /api/support/public {name, email, text, website = honeypot}
  (3 an hour and 6 a day per IP, 40 a day in all); the admin's answer is emailed (accounts.sendMail via Resend/Brevo,
  noteEmailed marks it). Deleting an account deletes its conversations.
- Send a notification (admin, Settings → AdminBroadcast; POST /api/admin/broadcast {title ≤80, body ≤280, link, to
  'all' | 'me' | [account ids]}): to everyone or chosen people (search + tick), "Send a test to me", askConfirm first,
  25 a day. Each person gets a bell item (kind 'news', ★; also Apple push via inbox.onAdd) plus web push to every
  browser subscription found in rq:subs (requests.pushSubs) and watches (alerts.subsByUser). link is a key of
  NOTICE_LINKS in server.js (home, routes, flights, map, requests, settings, survey, feedback, none); the website's goUrl
  and the app's AppState.open handle all of them. Log: bc:log (newest 30), shown under the form.
- Sync (lib/sync.js; GET /api/sync?have=list:at,..., PUT /api/sync/:list {v}, 400 KB per list, own
  600 KB body limit): trips on Home ('plans'), My flights ('flown'), My map ('visited') and saved
  itineraries ('itineraries') are kept per account in Upstash sy:<accountId>:<list> = { v, at } as
  well as on the phone. Client engine above usePersisted (syncStart/syncPull/syncDirty/syncPush,
  localStorage wp.sync { owner, ver, sent, seen }): a changed list is sent ~1.5 s later; others
  are pulled on app open, return to the front, 'online' and every 3 min. Both sides changed → merge
  by id (plans key, flown flight|date|dep, visited code, itineraries id; this device wins). plans[].watch
  (phone alerts) is per device: never sent, kept locally. A different account signing in on the phone
  clears the previous owner's lists first. Deleting an account purges its lists.
- lib/quota.js: flight-data limits. Every /api request runs in an AsyncLocalStorage context
  (middleware after sign-in); airlabsData and the AeroDataBox request hook call quota.gate() before
  each upstream call (it counts the request, replacing store.countRequest there). Monthly limit per
  service (cfg:quota airlabs/adb, defaults 1000/600, 0 = none): at 100% live lookups pause until the
  1st (QuotaError 429; cached results still served), and a provider's own "quota exceeded" reply does
  the same. The admin's bell (inbox 'admin') gets notes at 70/90/100% (qw:<service>:<month>, once each).
  Daily live lookups per person (cfg:quota.daily, default 30, 0 = off; lk:<id>:<date>): GET /api/search,
  /flight, /departures, /arrivals, /requests/flights that made an upstream call count one; past the
  limit only cached results (QuotaError otherwise); the admin and alerts.run aren't limited. Responses
  a limit cut short carry quotaNotice; api() turns it (and the 429 error) into a 'wp-quota' event →
  toast, and apiCached doesn't keep them. Counts are per key (store.usageKey); the in-memory count remembers which key (k) so a new key
  starts at 0 at once. "Reset count" per service (POST /api/admin/quota/reset {service}, quota.reset →
  store.resetUsage) sets this month's count for the current key to 0 and allows the 70/90/100% notes again.
  /api/quota also returns resets { month (1st, UTC), day (next UTC midnight) }; Settings shows live counts (useLiveJSON polls
  /api/quota every 20 s and /api/credits every 30 s while visible, no flight lookups) with renewsText() countdowns.
  QuotaBanner (top of main) shows "paused" to everyone and the
  admin's 70%+ warning; GET /api/quota, PUT /api/admin/quota; Settings → Flight data limits (admin;
  replaces "Requests this month") or "Flight lookups today" (everyone else).
- Home Screen guide (HomeScreenGuide): opens once (localStorage wp.a2hs) on a phone browser that isn't
  running from the Home Screen; iPhone steps: Safari 26+ (iOS 26/27, by the UA's Version/NN since the iOS
  number is frozen) menu button ≡ in the address bar → Share → Add to Home Screen (View More) → Open as Web App
  → Add; older Safari Share → Add to Home Screen → Add; Chrome on iPhone: Share at the top), Android uses beforeinstallprompt. Settings → Add to Home Screen ("Show me how",
  'wp-a2hs' event) reopens it.
- lib/alerts.js + public/sw.js: Web Push alerts. cron-job.org calls
  /api/alerts/run?secret=ALERT_SECRET every 10 min. VAPID keys live in Upstash;
  the VAPID subject is the site's https address (Apple rejects placeholders).
- lib/accounts.js: email-code sign-in (Resend or Brevo), HttpOnly cookie wp_session
  (180 days; admin 12 hours). Upstash keys: au:users (all accounts), au:rules (allowed
  domains + approved emails), au:s:<sha> sessions, au:c:<sha> pending codes. Revoking
  ends every session and removes the person's requests and answers.
  Limits (au:limits, admin Settings → Limits, PUT /api/admin/limits; defaults MAX_ACCOUNTS 100,
  MAX_SESSIONS 200): most active accounts (revoked don't count) and most devices signed in across
  everyone (the admin never counts). Checked before a code is emailed and again on verify. When devices
  are full, a person already signed in elsewhere swaps out their oldest device; someone with none waits.
  Each account lists its sessions as { h, exp } (old plain hashes are looked up once), max 10 per person;
  sign-out removes the entry; the admin can "Sign out everywhere" per account.
  Your devices (Settings → Your account, DeviceList; GET /api/auth/devices, DELETE /api/auth/devices/:id|others):
  each person sees their signed-in devices (name from the user-agent, e.g. "iPhone · Safari", sign-in date,
  "This device") and can sign out any other one, or all others.
- lib/requests.js: load requests (Requests tab) tied to accounts; the feed is one
  Upstash key (rq:feed), push subscriptions rq:subs (off / answers / all). Limits: 10
  open requests per person, 40 flight searches per IP per hour.
  Deleting: people can delete only their own answers, and their own request only while
  nobody else has answered it; the admin can delete anything (canRemove flags in the feed).
  Requests must be real flights: /api/requests/flights finds them (by number or nonstop
  route, cached AirLabs routes) and HMAC-signs each result; unsigned asks (e.g. from a
  saved plan) are checked against the schedule by flight number before saving.
- lib/mcp.js: Claude connector at /mcp/MCP_SECRET (stateless Streamable HTTP).
- Backups when a service runs out (Oct 2026): live status in /api/flight comes from liveRecords(): FlightAware
  AeroAPI first (lib/flightaware.js, key 'flightaware' / FLIGHTAWARE_API_KEY, Personal plan ≈ $5 free a month ≈
  1,000 lookups, quota service 'fa' default 300 (FlightAware has no spending cap of its own, so this is the safety limit; Flight data limits lists every service for the admin, noKey ones too, and PUT /api/admin/quota takes airlabs/adb/fa/serpapi/daily); GET /flights/<ICAO ident>, cached 2 min as fa:<flight>, mapped
  by toLive() to an AirLabs-shaped record with _source) → AirLabs /flight → AeroDataBox flightOnDate (adbToLive).
  The AirLabs weekly schedule there is optional (a quota error just means rows = []). When nothing new can be asked (lookups paused) liveRecords
  falls back to peekCached: the newest saved alertflight:/flight:/fa:/adbflight: copy from the last 45 min (the 10-minute
  alert check keeps fetching watched flights), no extra calls; liveNote says how old it is (website and app). In the air with no
  position: lib/opensky.js (free, no key) asks OpenSky for a 6°×6° box around where the plane should be and
  matches the ICAO callsign (cached 2 min, osky:). alerts.run tries AirLabs → AeroDataBox → FlightAware (last, to
  keep its allowance for lookups). Route search: when AirLabs has no key or hit its monthly limit (quota.available,
  quota.hitMonthly), googleRoutes() → livePrice.routes(): the same SerpApi Google Flights search as live prices
  (cache live2:<from>:<to>:<date>, 45 min) turned into itineraries (source 'google', price, operatedBy,
  aircraftName; times made absolute with each airport's tz) plus GOOGLE_NOTE; quota.clearBlocked() drops the
  "paused" notice when a backup answered. /api/quota adds backups (names still working while something is
  paused); QuotaBanner then says which backup is used. The flight screen says "Live status from FlightAware" /
  "Plane position from the OpenSky Network" (liveSource, position.source). While cruising (alt > 15,000 ft, speed > 250 kt, 150+ nm out) and the
  source isn't FlightAware, /api/flight sets the landing time from position: nm left ÷ ground speed + 20 min
  (descent, landing, taxi), accepted if within 90 min early / 4 h late of schedule (etaFrom 'position';
  times.estArr, arrDelay, arrAbs, position.etaMin). Coming down (under 150 nm or below 15,000 ft, within 250 nm): track × 1.25 at
  160–320 kt, at least 1 min per 1,500 ft, + 8 min. Each position ETA is remembered (etaMemo + Upstash etapos:<flight>:<dep>:<schedDepAbs>,
  14 h) and reused when a later look has no position (oceanic), before the schedule/departure fallbacks. Otherwise providers just carry the departure delay over to
  the arrival. times.arrDelay and the Live Activity's arrDelayMin come from arrDelayOf(lv) in server.js: arr_delayed,
  else arr_estimated_utc − arr_time_utc (AirLabs-shaped records often have no arr_delayed; without this, Home showed
  "In the air" with no "· 70m late"). Client: live depAbs/arrAbs already include delays (HomeHero, PlanFlightCard add the delay only
  to saved schedule times). With no position (oceanic), an airborne flight takes AeroDataBox's predictedTime, else
  revisedTime, for the arrival when it differs 5+ min (etaFrom 'schedule'). Then, unless FlightAware or position
  gave it, an airborne flight's landing is capped at actual take-off + planned flying time (schedArr − schedDep;
  etaFrom 'departure'): free sources sometimes show oceanic flights much later than their departure delay. Never read Google's pages directly.
- lib/fares.js: Travelpayouts Aviasales Data API (cached prices, a guide only).
- lib/liveprice.js: live prices = Google Flights via SerpApi (key 'serpapi' / SERPAPI_KEY; free plan 250
  searches a month). GET /api/live-price?dep&arr&date&flights=DL1,DL2 → { price (this flight, exact or
  codeshare match), cheapest, cheapestNonstop, insights {level, typical}, link, at }. Only on a tap
  ("Check live price": LivePrice in ItinCard (compact) and LegDetail; hidden without a key). One
  search per route + day, cached 45 min for everyone (cached(): memory + Upstash), 15 min on the
  phone. Counts toward quota service 'serpapi' (default 250/month) and the daily lookups per person.
- lib/places.js + lib/airports.json: served airports (built from Travelpayouts data)
  for nearby airports and city names. public/lounges.json: US Priority Pass list
  (Upgraded Points, Sep 25 2026); US Amex/Venture X PP excludes non-lounge "experiences".
- lib/weather.js: NOAA METAR + Open-Meteo (free, no key). lib/cabins.json: Delta
  cabin layouts by aircraft type (checked: true = confirmed source).

## iPhone app (ios/)
- Native SwiftUI app, iOS 26+, same server and accounts (README in ios/). XcodeGen project.yml (bundle id
  app.waypoint.standby + .widgets extension + .watchkitapp Apple Watch app); GitHub Actions .github/workflows/ios.yml builds it on macos-26
  and uploads Waypoint-unsigned.ipa, also published as a plain download: release ios-latest (main) or
  ios-preview (other branches) .../releases/download/<tag>/Waypoint-unsigned.ipa (unsigned until the
  Apple Developer account exists). Can't be built
  in this Linux container: push the branch and read the Actions run. One build per branch at a time (concurrency
  group: a newer run cancels an older one). When GitHub has no Apple-chip Mac free (the job fails after ~15 min with
  "not acquired by Runner … capacity constraints"), run the workflow by hand on an Intel Mac (same macOS 26 and
  Xcode 26): gh api -X POST repos/surproductions/Waypoint/actions/workflows/ios.yml/dispatches -f ref=<branch>
  -f 'inputs[runner]=macos-26-intel'.
  Screenshots without a phone: a push whose commit message has [shots] runs ios-shots.yml instead of ios.yml (a
  Debug simulator build, then each -wpShot screen on an iPhone 17-class simulator and an iPhone SE, plus a video of the
  tour; [intel] in the message uses the Intel Mac); the pictures go to the prerelease ios-shots (iPhone-17-Pro-tour1.png
  …) and the run's artifact. ios.yml skips [shots] pushes, so finish with a commit without it to build the .ipa. Each
  macOS run costs about $1 of GitHub time. `gh release download` is refused here (it uses GraphQL): list the files
  with gh api repos/surproductions/Waypoint/releases/tags/ios-shots (assets[].id, .name) and fetch each with
  gh api -H "Accept: application/octet-stream" repos/surproductions/Waypoint/releases/assets/<id>. The tour video
  (-wpShot auto) shows every page; the stills of tour1…tour4 check that the pager opens on the page it was given.
  The signed-in app has made-up screens too (Demo.swift, DEBUG only): -wpShot demo-home | demo-details | demo-welcome |
  demo-cleared | demo-missed | demo-flight | demo-widget (DemoWidgetGallery: the widget's faces drawn on a page, since a
  simulator can't photograph a Home Screen widget). AppState.check signs in as a made-up person (no session check) and
  API.data(for:) answers every request from Demo.reply (trips around the present moment: ATL → LAX in ~2 h with gate
  B12 → B14 and two backups, two red-eyes home, a BOS → ATL that landed 25 min ago for demo-welcome); nothing is sent.
  Demo.stage opens the moment 4 s in (the CLEARED pass, kept open; the Next up sheet; the flight screen).
- App splash (Dec 2026, the user asked for one; Splash.swift): iPhone's own launch screen (project.yml UILaunchScreen:
  colour SplashBackground #111318 in both modes, picture LaunchMark = the chart star, 84 pt @1x/2x/3x PNGs made from
  the website splash's SVG, centred in the full screen) and then SplashCurtain (UIViewRepresentable → SplashView, over
  everything in RootView) with the same star at the same spot, so there's no jump. The star gives a quarter turn every
  1.4 s (it looks the same every 90°; Core Animation keyframes, 6 s at most) while WAYPOINT rises in under it (the
  website splash's word, timing and colours), "Taking longer than usual…" after 6 s. It lifts (fade + the star grows,
  UIKit, so it stays smooth while the first screen builds) once the sign-in check is done: at once for the sign-in
  screen, and when signed in once Home's first trips are in (HomeView.markLoaded posts .wpHomeReady), 2 s at most;
  never before 0.8 s. If the star or the splash colours change, remake LaunchMark and keep SplashView in step.
- App intro (Dec 2026, the user asked for "a good intro screen … quick tutorial and option to sign up with invite
  code with cool animations"; Intro.swift + SignInView.swift): signed out, the app opens on IntroTour, five paged
  screens (paging ScrollView + .scrollPosition; stars with parallax, a soft light and the dots read TourScroll, an
  @Observable that only they read, so the pages aren't redrawn during a swipe): 1 welcome (the split-flap
  DepartureBoard; 7 taps on the mark = admin sign-in), 2 Plan A/B/C (a trip card plays: A cancelled → "Switch to Plan
  B?" → swipe right → B is Plan A), 3 shared loads (a request gets an answer, numbers count up), 4 Lock Screen (a Live
  Activity: boarding countdown, gate B12 → B14), 5 "Ready when you are" (arcs fly out from home; I have an invite code
  / Sign in, the other way round once wp.hadAccount). Each page's film plays once when shown (.film(active, times)),
  resets when left and shows its last frame with Reduce Motion; nothing loops (the board moves 15 rows, 24 s, then
  rests until the page is shown again). wp.introSeen (last page reached or
  signed in) opens on page 5 next time: a pager opened on a later page showed the first page under the last page's
  buttons (.scrollPosition alone doesn't move a pager that isn't laid out yet), so it also has defaultScrollAnchor
  (for: .initialOffset) and, once it has a size, a scrollTo without animation if it still isn't there. Skip, and
  Help = SignInHelp (invitation only, no passwords, never logs in to the employee travel site, PublicHelpSection).
  Always dark, like the splash and the website's sign-in board, in the app's look (Dec 2026, the user asked that it
  match the current theme): IntroInk = the board black and Theme's dark colours (sunken #1D1F25, edge #24262C);
  kickers grey (#8E929A), one soft white light that drifts across as the pages are swiped (no colour per page;
  colour is for status and actions), buttons like WPButtonStyle (12-point corners, 52 tall; filled #2D5BE3 for white
  words; the quiet one = grey tile, thin edge, blue words), text boxes and code tiles the grey tile with a thin edge
  and a blue ring while typing, a graphite Lock Screen in the page 4 film. The board's row is 8 + 3 points in from
  its edges with 8-point gaps and a pill that never wraps (it was 22 points too wide, so "BOARDING" broke into
  "BOARDIN" / "G"). Dynamic Type capped at accessibility2 on the tour, each film scaled to fit
  (StageFit; hidden when there's no room). AuthFlowView = the steps with a StepBar and back chevron: Join = invite
  (CodeTiles, 8 with a dash; checked by POST /api/auth/invite before anything else; pasted text and invite= links
  are cleaned) → name → personal email → 6-digit code; Sign in = email → code (+ name when the server says
  needsName); needsInvite on Sign in switches to Join at the invite step with a note. Wrong codes shake red, the 6th
  digit verifies, Send again after 30 s. A new account ends on ClearedMoment (a boarding pass flips STANDBY →
  CLEARED, "You're cleared", Let's go). DEBUG builds take -wpShot <tour0…tour4 | auto | join | join-typing | join-ok
  | join-bad | join-name | join-email | join-code | signin | cleared> (AppState.check skips the session check), which
  .github/workflows/ios-shots.yml photographs (see "iPhone app").
- Native screens mirror the website's look and data (Components.swift: Pill, GateChip, RouteArc with
  PlaneShape, FlightCard = FlightHero/PlanFlightCard, WaypointMark, Panel; FlightKit.swift: FlightStatus =
  flightStatus, timeColor = timeTone, Odds = legOdds incl. holidays, LoadsFeed, Lounges, TripWx, inbox).
  SignInView (the intro tour + AuthFlowView, see "App intro"), HomeView (trips from GET /api/sync as PlanFlightCards, live status only in the live window
  via FlightCache 5 min, weather via /api/trip-weather, bell = InboxView on /api/inbox), FlightsView /
  FlightDetailView (/api/flight: MapKit FlightMap with geodesic line and the plane always shown, card with
  gates/bags, Lock Screen + Add to Home + employee travel site, shared loads + ShareLoadsSheet → POST
  /api/requests/loads, flight info, plane + cabin seats, standby estimate, where's my plane, in flight,
  weather, Priority Pass lounges from /lounges.json; "Add to Home" edits the synced plans list as raw JSON
  so unknown fields survive), LiveActivities (ActivityKit; WaypointWidgets draws the Lock
  Screen + Dynamic Island; push token → POST /api/apns/activity), Notifications (categories WP_FLIGHT /
  WP_GENERAL, token → POST /api/apns/register, tap opens userInfo.url via AppState.open). Liquid Glass via
  the system TabView (tabBarMinimizeBehavior) and .glassEffect / .glass buttons.
- The native screens use the website's Nov 2026 look: HeroScreen (Screen.swift) = blue gradient area
  (Theme.heroA/heroB) with the content on a rounded sheet; Home's HomeHero has the greeting, next flight
  (first choices; live times once Home has a report, see "Fourth debugging round") with a "Leaves in / Lands in"
  countdown and three round shortcuts (Add
  flight → Flights tab, Find routes, Requests); Flights has a short blue title area. Cards get Theme.shadow in
  light mode; PressStyle (shrink on press) and riseIn (staggered entrance) give the motion. Home hides the
  system top bar: the profile circle (menu), greeting and bell are plain translucent circles on the blue
  (no glass capsules). Avatar uses the website's color (the site posts avatarColor with theme/homeAirport →
  wp.avatarColor; else the same id hash and palette as defaultAvatarColor). WebTab paints Theme.heroA behind
  the status bar and its (transparent) top bar, with a white title, and .in-app .hero starts flat at --hero-a,
  so the top is one color; Settings opens as a full-screen cover (a sheet showed a third, dimmed blue above). My map and the
  flight detail screen keep their own layouts; the system Liquid Glass tab bar stays.
- App parity with the website (Nov 2026): WaypointMark draws the app icon's exact shapes; FlightDetailView has the
  Flight time panel (Leg.airTime, same rules as the website's FlightTime); PlanFlightCard re-checks live status when
  the app comes back to the front (scenePhase) and redraws every 15 s; SettingsView's "Live counts" re-read
  /api/quota and /api/credits every 20 s with "Renews in…" countdowns; the intro tour (Intro.swift) stands in for
  the landing page. Not in the app: the landing page itself (the app opens on the intro) and
  the iPad/desktop layouts (website only).
- Live Activity content (ios/Shared/FlightAttributes.swift ContentState; the app fills it in Leg.activityState,
  the server in liveActivityState, same key names): status, live + crossed-out scheduled times, delay,
  terminals, gates, bag belt, aircraft, tail, height and speed in the air (rounded to 1,000 ft / 10 mph so
  small changes aren't pushed), countdown to leaving/landing; app only: inbound plane and landing weather.
  Every added key is optional. The widget also has a .small layout (supplementalActivityFamilies) for the
  Apple Watch Smart Stack.
  Boarding and standby (Nov 2026, the user asked for it like Delta's own Live Activity): boardTime / boardAbs = an
  estimate (airlines don't publish boarding openly): departure minus boardingLead (50 min wide-bodies, 30 regional
  jets, else 40; same rule in Shared/FlightAttributes.swift and server.js boardingFor), standby = Waypoint's estimate
  level, loads = the newest shared loads ("16 open · 6 on standby"; app LiveActivities.loadsLine from LoadsFeed, server
  requests.loadsLine). Before take-off the Lock Screen and Dynamic Island show Tiles (BOARDS ~ time / BOARDING Now,
  GATE, STANDBY or terminal or doors) and the countdown goes Boarding in → Boarding now · doors close in (15 min before
  departure) → Doors closing · leaves in; the arrival side moves under the tiles. prefs.apply also rewrites boardTime.
- Apple Watch app (ios/WaypointWatch, bundle app.waypoint.standby.watchkitapp, watchOS 26, embedded in the
  iPhone app under Waypoint.app/Watch; the workflow checks it's there): no sign-in screen. The iPhone's
  WatchLink (WatchConnectivity updateApplicationContext) hands over { token = wp_session cookie, server, name }
  on sign-in and each time the app comes to the front, and an empty token on sign-out. WatchStore then reads
  GET /api/sync (trips, kept on the watch for offline) and GET /api/flight for flights in the live window
  (6 h before to 2 h after landing, stretched by the last report's landing; the last report per flight is kept on
  the watch, wp.live; 5-minute memory, max 8, counts toward the person's daily lookups like the phone).
  Screens: trip list (first choice + backups, status pill, time, gate) and a flight screen (progress, times,
  countdown, terminals, gates, belt, plane, height/speed, Refresh). Its own small JSON models; from
  the app it takes only Shared/Seats.swift, Clock.swift and Odds.swift (project.yml), so those three may not use UIKit,
  ActivityKit or Theme. Read-only: adding and deleting stay on the phone.
- Routes tab is native: RoutesView (From/To with swap, date, Nonstop/1/2 stops → GET /api/search; Google
  backup note when source 'google'; ItinRow: flights, Clock times, length, stops/via, Odds for the first flight,
  operated by, price; tap opens the first flight; a round + top right on each result (AddToTripsButton, like the
  website's .plus-btn: blue with a white +, a spinner while saving, then a pale circle with a blue tick "In your
  trips") adds the whole trip as one option (raw JSON via HomeSync.plans; success haptic, error haptic + red line on
  failure; no note above the results, it would push the list down under the finger); hold for Add to trips (hidden
  once added) or each flight. Ticks: OptionSig.of(Itin) against every option on Home, one read of the synced plans
  after each search and when Routes appears again (back from Home or a flight screen), no flight lookups. ⋯ menu
  opens the website's Routes (Anywhere, Shared loads, Cost) in a WebTab.
- Requests tab is native: RequestsView (GET /api/requests every minute while open, pull to refresh; All / My
  requests; RequestCard with seat chips and the chance pill per answer, Share loads → AnswerSheet → POST
  /api/requests/:id/answers, Flight, delete own request/answer with confirmation; AskSheet finds the flight by number
  or nonstop route via /api/requests/flights and POSTs the returned flight unchanged (it carries the server's sig);
  Notify me → POST /api/requests/push {mode, app: true}; the choices read Off / Answers to mine / Every request on the
  website and in the app). AnyJSON/AnyKey keep raw JSON for fields sent back.
- Map tab is native: MyMapView (MapKit; synced 'visited' list read/written as raw JSON via /api/sync, home
  airport gold dot + geodesic lines, tap a dot, stats, add by code; home airport from wp.homeAirport, else
  the most common first departure on Home). Its ⋯ menu opens the website's Explore / Saved trips (WebTab
  query mapview=explore|trips; in the app the site hides "My map" and opens on Explore).
- Appearance: the site posts { theme, homeAirport } to window.webkit.messageHandlers.wp (App effect in
  app.jsx) → UserDefaults wp.theme / wp.homeAirport; RootView applies wp.theme to the signed-in app
  (preferredColorScheme). The profile menu's Appearance picker sets it and posts .wpTheme → each WebPage
  runs window.__wpSetTheme(t) (set in app.jsx when IN_APP).
- Web inside the app: WebTab (WKWebView, cookies copied from the app, UA "WaypointApp/") for Routes,
  Requests, Settings, Explore; the site sets html.in-app (IN_APP in app.jsx): hides its tab bar, no Home Screen
  guide, opens ?tab=routes|map|settings|plan. Other sites open in Safari; alert/confirm/prompt are native.
- Hotel & car (Stays.swift, the "middle option": no booking API, nothing read in the background):
  TripStays under each trip on Home → StaysSheet: Hotel / Rental car / Flight (a paid ticket: Expedia
  Flights-Search one-way prefilled from the trip's first dep to last arr, plus Google Flights; one date), dates from the trip's arrival (3
  nights), "Search Expedia" opens InAppBrowser (WKWebView, Back/Forward, "Save this option" runs PageClip.script on
  the open page: og:title/title, schema.org JSON-LD name/address/price/provider and the text the person selected;
  a selected $ amount wins over the page's price; PageClip.tidy strips "| Expedia", "(2026 prices)" etc.;
  generic flight titles become "Flight ATL → LHR"; a tip bar says to select the price first; the script also reads
  the visible page: h1, the labelled "Total"/"Pay now"/"Total due" amount (price order: selection > total > JSON-LD),
  up to 4 detail lines (room/bed, "or similar" car, fare class, times, breakfast/mileage, refund terms) → note, and
  "Free cancellation until …" → cancelBy (PageClip.cancelDate). BrowserModel remembers name/address/details from
  earlier pages that describe exactly one listing (JSON-LD count == 1, read 1.5 s after each load) and fills the
  reserve page's gaps with them; isGeneric() skips step titles like "Secure booking"/"Review and book"/"Booking options".
  Totals also from "Estimated total", "Pay at pick-up", "Lowest total price" (Google Flights), "Trip total", else a
  "$… one way/round trip/Book with" line. Flights: flight numbers from "DL 1234" (known codes) or "Delta 1234" →
  name "DL 1234 + DL 56 · ATL → LHR", plus times, stops and fare class in the note. Cars: rental company (Hertz,
  Avis…) + the "… or similar" line as the name, car class in the note, the Pick-up place as the address) with Expedia Hotel-Search / carsearch links prefilled; StayEditor: name, link, total price
  (typed), dates, notes, status idea/chosen/booked, booking reference, free-cancel-until date, "Manage or
  cancel on Expedia" (expedia.com/trips). Options list cheapest first; Choose = the one hotel / car linked
  to the trip's flights. Saved on the trip as plans[].stays [{id, kind, name, link, price, note, from, to,
  status, ref, cancelBy, address, added}] (kind hotel|car|flight) in the synced Home list (HomeSync keeps other fields). Delete asks first.
- Booking browser (Dec 2026, InAppBrowser in Stays.swift): a full-screen cover that looks like an app (close, site name
  with a lock, reload, progress line; Back / Forward / "Save this option" at the bottom). WKWebsiteDataStore.default()
  keeps Expedia / Booking.com sign-ins on this iPhone; the UA adds Safari's "Version/26.0 Mobile/15E148 Safari/604.1".
  "Sign out of booking sites" (BookingSites.signOut) under the saved options clears their site data. PageClip.script
  also reads a confirmation/itinerary number (ref), confirmed (thank-you / "booking confirmed" wording + a ref) and the
  Check-in/Pick-up and Check-out/Drop-off dates; a confirmed page shows a "Booking found" card (once per number), and
  Save fills the editor as Booked with that number and those dates; nothing is saved without a tap. Hotels also search
  Booking.com (searchresults.html ss/checkin/checkout). Dates: if another Home trip leaves from this trip's last airport
  on or after it lands (the way back), its day ends the hotel/car dates; car pick-up = landing + 45 min, drop-off = that
  flight − 2 h (half hours, Expedia "1030AM"). Gmail is not connected (see the chat of Dec 8: restricted Google scope).
- Round 3 (Dec 2026, from the user's screenshots): Home trip panels = Check loads (straight to the employee travel site,
  flight number copied: TravelSite.open / openTravelNet, the first trip flight not yet left) + Details (Waypoint's flight
  screen) + ••• (Share with family moved in there; the website's menu also has "Loads and standby for these flights" =
  the old loads sheet). FlightPeekSheet has Check loads (site) + Details. App: tapping a trip's heading (city names + arrow) opens TripAllSheet (HomeView.swift) with every option (Plan A first choice, backups) as full PlanFlightCards and Check loads per option. Moving and removing (Dec 2026, HomeMove.swift): swipe an option row left
  → red Remove (a long fast swipe goes straight to the confirmation; still asks first); press and hold then drag a row
  up/down to make it Plan A/B/C (other rows make room, haptic ticks; hold and let go = the option menu), saved with
  OptionOrder.move (raw JSON); TripAllSheet has up/down arrows per plan. UIKit recognizers (SidewaysPan only starts on
  sideways movement, HoldDrag = long press) so Home still scrolls. TripHeading = codes small in blue + the two cities in
  bold with a plane between (trip panel and TripAllSheet). App only: Trips header "Details" / "Compact"
  (wp.tripsExpanded) opens every trip with each flight as its full PlanFlightCard. The hero board says "Nothing else
  leaving soon" when trips exist but no first choice is still to fly. No Liquid Glass in the app: WPButtonStyle
  (.wp quiet grey tile / .wpProminent filled blue, Screen.swift) replaces .glass/.glassProminent/.bordered, WPSegmented
  (ModeSwitch for any value) replaces segmented Pickers, and every ToolbarItem has .sharedBackgroundVisibility(.hidden).
  PageClip.script also finds the hotel by its address line ("5101 W Century Blvd, Inglewood, CA 90304": nearAddress,
  addrCount) and the name just above it (nearName), or a title element (pageName: Expedia content-hotel-title,
  Booking.com hp_hotel_name / pp-header__title); hotels prefer JSON-LD name, then pageName; pages with one address are
  remembered for the checkout page. The PDF header h1 sets its own light colour (UIMarkupTextPrintFormatter didn't
  inherit it).
- Round 4 (Dec 2026, "add all the changes you proposed"), app unless noted:
  Motion (Motion.swift): FlapText (split-flap letters for gates and times: board cells, GateChip, NowStrip), copyOnTap
  ("Copied" bubble + haptic on gates and flight numbers), rollingNumber (numericText on costs and totals), pulseRing (a
  green pulse + light haptic when a flight on Home lands, once per flight: LandedMoments, UserDefaults wp.landedSeen),
  GlidingArc (Components.swift: the plane glides along the arc), the dock flight bar's ring moves smoothly and turns amber
  15 min before boarding, rows animate out when removed (stable ids). Pull to refresh = .pullToRefresh { } (environment
  pullRefresh read by HeroScreen; a small plane flies along a line, then an "Updating" pill), not .refreshable (InboxView
  keeps .refreshable). Home's refresh fetches fresh status for the live-window flights (max 10, in parallel) and posts
  Notification.Name.wpLiveRefreshed so PlanFlightCard / TripOptionRow / NowStrip re-read FlightCache. EmptyState(icon,
  title, text, action, secondary) for empty Home, Requests, My map, My flights: one next step.
  Home (HomeView): the board's travel-day strip (NowStrip) became the board that follows your day (see "Standby day,
  phase 2"). Trips are grouped This week (first date within
  7 days) / commute cards / Later / Recently flown (every flight landed 1 h+ ago, folded). "Get me home": the board's third
  chip when the last first choice landed (UserDefaults wp.lastLanded "CODE|ms", set on load) away from wp.homeAirport
  within 4 days and the next flight isn't from there → Routes to home, Best chance, up to 1 stop.
  Options have stable identities: OptionSig (HomeMove.swift) = "FLIGHT@DATE>FLIGHT@DATE…" (the same flight on two dates
  differs: Plan C for tomorrow), Plan.optionIDs adds #n for repeats; OptionOrder.reorder(key, ids) saves an order,
  OptionOrder.move uses it. TripSection keeps an optimistic order while saving. Swipe right on a backup = make it Plan A
  (MovableOptionRow canLead/onLead); swipe left = Remove (asks).
  HomeToday.swift: Commute + Commutes (GET/PUT /api/prefs commutes, 5-min reload), CommuteCard (next 3 nonstops for the
  commute's next day: maxStops 0, wp.homeAirline, after, hideDeparted today; 30-min memory; "Every flight …" → Routes),
  CommuteEditor, CommutesPanel (Settings → Commutes), Routes' "Save ATL → LAX as a commute" (a full-width row after the results,
  saying what it does; "… is one of your commutes" + its days once saved); OvernightCard (trip day after 3 PM,
  last flights leaving within 2 h: tomorrow's flights, "Add as Plan X" appends an option, "Hotels near CODE tonight" →
  Expedia); BagCheckNote ("Carry-on only?" for trips within 3 days with backups or a connection under 60 min; "Got it" →
  wp.bagTipSeen: "backups" once for all trips, "conn:<trip>" per trip); Packing (tips from /api/trip-weather at the
  landing time: coat < 35°F, layer < 55°F, sun ≥ 85°F, storms, rain ≥ 40%) in TripMoreSheet's "Pack for it", Add → a
  custom checklist item. Itin.homeSegments = the website's segment fields.
  StandbyDay.swift: StandbyRank (0 Light / 1 Moderate / 2 Heavy, the result's hardest flight) and StandbyDayChart above Routes
  results (Swift Charts, 3+ results at 2+ hours): one bar per departure hour at its best estimate, height rank + 1
  (Dec 2026: taller = fuller, like the striped bars everywhere else; titled "How full the day looks"), y axis
  labelled Light / Moderate / Heavy, touch a column (chartXSelection) for its flights. Fills were checked with the dataviz
  validator (the app's status colours fail colour-blind separation as chart fills): light #17794D / #D9A21B / #BE3A1E,
  dark #2C9061 / #C69434 / #D2402E; pills keep Theme.ok/warn/bad. Routes' Sort by has "Best chance" (rank, then time);
  takeRoute also reads date, stops (0–3 = up to N) and sort.
  Feature counts added to lib/beta.js: listing:set, commute:save, commute:open, home:gethome, home:overnight, home:planA,
  pack:add. Help articles: travel-day, move-options, tonight, get-home, commutes, packing, standby-chart, listing,
  backup-alerts (titles say "(iPhone app)" when the website doesn't have it).
- No system menus in the app (Dec 2026, from the user's screenshots: iOS 26 draws Menu, contextMenu,
  confirmationDialog, alert, Stepper, Toggle and .searchable in Liquid Glass). WPControls.swift: WPAction (+ .divider,
  .header) and WPActionSheet (a bottom sheet on Theme.card, grouped rows, Cancel; presentationBackground removes the
  glass), .wpActions(title, message, isPresented:) / .wpActions(item:) for every "Are you sure?", WPMenu for ⋯ buttons,
  .wpTapHold(tap:) for tap + press-and-hold rows (trip option rows, route results, inbox, My map chips), WPPicker
  (short lists), WPToggleStyle (set on the root in WaypointApp), WPStepper, WPSearchField (Help), WPPromptSheet (one text
  box), WPDateBox (a day: "Today" / "Tomorrow" / "Wed, Dec 23", its own calendar sheet; styles row, box, chip). Use
  these, never the system ones. Only time-of-day pickers are still the system's. Files: FilePicker.pick (a copy of the
  file), never .fileImporter, which hands nothing back in the user's sideloaded install (see the import note).
  Costs say which kind they are: Routes → "Non-rev cost" (Non-rev cost estimate, "Your non-rev cost · taxes and fees, not
  a ticket price"; one labelled segmented switch per choice: Flying on / Trip / Cabin / ZED level; a round swap button
  between each flight's From and To) on the website and in the app; Google Flights prices are "Paid ticket price" / "Check ticket price" / "Ticket price alerts".
- Same thing, same look (Dec 2026, from the user's My map screenshot; app): shared controls in Screen.swift, use them
  rather than drawing a new one: HeaderIcon (plain icon at the top of a screen or sheet, 40 pt, regular weight, no
  circle), AskButton (HeaderGlyph(.ask); no variants), the bell = HeaderGlyph(.bell) (both hand-drawn thin outlines, the
  website's ICON.ask / ICON.bell shapes), HeaderMore (⋯ at the top
  = WPMenu + HeaderIcon), MoreDots (⋯ in a card or row: grey capsule 36×30), CloseCircle (✕: grey circle 36; also on cards like My map's place and "Booking found"). Every tab
  header is HeroScreen with title + grey line + AskButton on the right (My map adds HeaderMore). Icon words: notifications
  "bell" (bell.fill only on the notification prompt's picture), shared loads "bubble.left.and.bubble.right", Share with family
  "person.2.fill", Check loads and any outside website "arrow.up.right", remove "trash", move "arrow.up" / "arrow.down",
  Make first choice / Plan A "arrow.up.to.line", paid ticket price "ticket", non-rev cost "dollarsign.circle".
  Room inside bubbles: at least 8 pt between text and the edge of its chip, pill, tile or button (12 for tiles and full
  buttons). When words may not fit, pick shorter words (ViewThatFits: My map's "Farthest: Johannesburg" → "Farthest: JNB",
  Home's chips "Find routes" / "Get me home" → "Routes" / "Get home") or wrap to two lines (NowStrip; Home's option
  rows put the time under "DL100 + DL200", folded trips put "N options" under the flight · time, both ViewThatFits;
  the Departures board's time column scales down), not "…" or a squeezed edge; the survey's 0–10 scale is a 6-column grid.
  No lone button pushed to one side (Dec 2026, the user's Routes screenshot): a button alone in a card or under a list
  spans the full width (commute card's "Every flight today", "Add a commute", "Hotels near … tonight", Plan B's "Find
  other flights", Help's links as rows with the arrow on the right); two buttons share the row at equal widths, or sit
  one above the other when their words don't fit (ViewThatFits: the paid ticket price's Open Google Flights / Alert me
  if it drops). A header with a trailing action (title left, button right) is fine.
  A row of chips under a card spans the card's full width, both edges lined up with it (Dec 2026, the user's empty
  Home screenshot): FillRow in Screen.swift (equal widths when every chip's words fit; else a chip that needs more keeps
  its words' width and the rest share what's left; the chips stretch with .frame(maxWidth: .infinity)). Used by Home's
  Add flight / Find routes / Requests (or Get me home) under the board, which go one above the other with very large
  text; the website's .hero-act does the same with flex: 1 1 0 and min-width: max-content (a chip that wraps alone
  spans the row).
- Little touches, phase 1 (Dec 2026, the user asked for "little touches … attention to detail"; app + website):
  Times never split: Clock.show and the website's tm() put a narrow no-break space (U+202F, Clock.gap) before AM/PM, so
  "10:15 AM" can't wrap between the number and AM; prefs.clockText (notifications) does the same; Clock.short strips
  either space. Steady digits: countdowns and live times use monospaced digits (app .monospacedDigit(); website
  tabular-nums on .plan-next, .pk-cells, .nd-card, .dock-ring, .fl-hero), so a ticking "Leaves in 42m" never nudges
  what follows. Flip tiles with a seam: .flapSeam() (Motion.swift) draws a hairline across the middle of Home's A/B/C
  option tiles, which are two-tone halves (Theme.tileATop …), like a split-flap card. Only on a tile with its own
  background, never on bare words or numbers: across letters alone it reads as a strikethrough (Dec 2026 screenshots:
  the board's FLIGHT / BOARDS cells and "CLEARED" looked crossed out beside the really crossed-out "was B12"), so
  FlapText has no seam; its letters still turn over when they change.
  Haptics (Touches.swift, Core Haptics with a plain fallback): Haptic.touchdown() when a flight on Home lands (main
  wheels, then nose wheel), Haptic.flaps() = three quick ticks when a shown gate changes (.gateTick(gate), 2 s apart at
  most). Got on / Didn't get on (OptionMenu, Moments.swift): Got on → HomeMoments.cleared → ClearedPass (a dark boarding
  pass flips STANDBY → CLEARED, closes itself after 2.6 s or on a tap); Didn't get on → NextUpSheet (the next option
  whose first flight hasn't left: countdown, gate, standby, Check loads / Details; none left → Find other flights).
  Welcome card (Moments.swift Welcome/WelcomeCard, on Home): for 60 min after landing (the option marked Got on, else
  Plan A; landed by the live leg, or by the clock without one), "Welcome home" / "Welcome to <city>", the local time
  there (Segment.arrivalOffset: arrival "HH:mm" against arrAbs, no time-zone lookup), the weather, Belt or Gate; ✕ hides
  it (wp.welcomed). Gate history: GateMemory (UserDefaults wp.gates) / website gateWas (localStorage wp.gates), same
  rules: key flight|date|airport|side, two days, "12" and "B12" count as the same gate; a change shows GateWas "was B12"
  crossed out (board cells, NowStrip, peek sheet, Home cards, the flight screen); cleared on sign-out. Red-eye and
  overnight: NightFlight.kind / website nightKind (keep in step): lands 4:00–11:59 AM after flying through the night
  (+1, or leaving after midnight) → "Red-eye" when it leaves 9 PM–3 AM and takes 8 h or less (+1 only), else
  "Overnight"; NightTag (a moon) on flight cards, route results and Home's trip rows (it wraps under the estimate when
  both don't fit), a moon and "+1" by the arrival time on the boards. "+1" without a saved arrival date comes from
  arrAbs + arrTime (Segment.arrivalDay / website arrDayNum). Phase 2 is the next bullet.
- Little touches, phase 2 (Dec 2026; app + website, keep the two in step):
  Time difference: /api/flight legs carry depOff / arrOff (each airport's minutes east of UTC: the engine leg's, else
  utcOffsetOf on the live record's local and UTC times). engine.utcOffset folds into (-660, 780] (was (-720, 840]):
  only clock times are known, so -10 and +14 look alike, and the old window made Honolulu departures after 2 PM +14
  and Auckland mornings -11 (absolute times a day off). Under the route on the flight screen (website FlightHero,
  app FlightCard zone:) and in the peek sheet (FlightPeek / FlightPeekSheet, from the saved segment: departure offset
  from date + time + depAbs, arrival offset from arrTime + arrAbs): "Lands Wed 8:05 AM · Paris is 6 hours ahead",
  "Los Angeles is 3 hours behind", "You land the day before you left"; nothing when same day and zone. Website
  utcOffsetAt / arrOffsetOf / hoursText / zoneParts / ZoneNote (DotLine), app TimeZoneNote + ZoneNoteLine
  (DayNight.swift). Day and night: sunAt (NOAA's short formulas) → daylight (sun 4°+ up = day, below -6° = night,
  else sunrise/sunset by the hour angle) → DayGlyph (sun, sunrise, sunset, moon; spoken "Lands after dark"…) by the
  landing time on the flight screen; nightRing = the dark cap around the point opposite the sun (closed at ±85° over
  a pole) drawn three times (sunset, -6°, -12°; black 13%) on the flight map at the plane's moment (departure before
  take-off, now while flying, landing after): website Leaflet polygons with copies at ±360° (after near()), app
  MapPolygon pieces clipped to ±180 (Sun.pieces). Website sunAt/daylight/nightRing and app Sun are the same steps.
  Board clock: the local time at the departure airport (arrival once in the air) in the board's top line, the minute
  flipping when it changes: website BoardClock (useMinuteClock, its own timer to the minute, stops while hidden;
  airportTime: Intl with the airport's tz from /api/airport, else the offset) inside BoardTop, which shows it only
  when label + clock + status fit on one line (a hidden copy in .nd-probe is measured); app BoardClock
  (TimelineView(.everyMinute), the zone from Airports.timeZone = GET /api/airport?codes=X → tz, kept in UserDefaults
  wp.tz; ViewThatFits drops it). The app's board lost its old "● Scheduled" text (a sky dot marks IN THE AIR).
  VoiceOver: the board is one sentence (website aria-label via spokenFlight/spokenStatus, "Delayed 25 minutes"; app
  spoken(_:leg:) + spokenStatus, same words): "Next departure today: Delta Air Lines 1234, Atlanta to Los Angeles,
  leaves 11:35 PM, boards about 10:55 PM, gate B14, On time." In the air it says "In the air" once ("…, lands 7:05 AM
  the next day, 25 minutes late"); cancelled: "Cancelled: Delta Air Lines 1234, Atlanta to Los Angeles"; "1 hour",
  "1 minute".
  App icon: AppIcon-dark.png (the star on transparent) and AppIcon-tinted.png (white star on black, grayscale) in
  AppIcon.appiconset with luminosity appearances; AppIcon.png is still made by the workflow.
  Next flight widget (iPhone app; NextFlight.swift in Shared, NextFlightWidget.swift in WaypointWidgets): Home writes
  the next 6 first choices not landed (NextFlights.save, only when changed: flight, cities, times, live depAbs/arrAbs,
  gate, boardLead) on each change and after a refresh (.wpLiveRefreshed); the widget's timeline has entries at boards,
  departs and lands + 1 min for two days, so it moves to the next flight by itself. Faces (NextFlightFace, board
  black): small, medium, Lock Screen rectangular / inline / circular; tap = app.waypoint.standby://open?flight=&date=
  (CFBundleURLTypes in project.yml → .onOpenURL → AppState.open). Storage: the App Group group.app.waypoint.standby
  (entitlements in project.yml for the app and the widget), else a shared keychain group (<team>.app.waypoint.shared,
  probed at first use), else the widget says "This copy of Waypoint can't share flights with widgets yet": the CI
  build is unsigned (CODE_SIGNING_ALLOWED=NO), so a sideloaded install may only work once it's signed with the
  Apple Developer account (ios/README.md). Cleared on sign-out.
  Number on the app icon = unread bell items: prefs badge (on unless false; app Notifications → "Number on the app
  icon", website Settings → Phone alerts checkbox where the Badging API exists). Server: inbox.add's hook passes the
  unread count and apns.notify sets aps.badge (0 when off); inbox.markRead/remove call onRead → apns.badge, a silent
  badge-only push (priority 5) when the number changed; GET /api/inbox adds badge. App AppBadge (Notifications.swift):
  setBadgeCount from Home's once-a-minute bell check and after the bell closes, adopts the account's setting from
  /api/inbox and /api/prefs, 0 on sign-out. Website: an App effect sets navigator.setAppBadge (not IN_APP), and sw.js
  sets it on each push from GET /api/inbox 1.5 s later; signing out and a session that ended (wp-signed-out) call
  clearAppBadge() in Root (App, which owns the effect, is gone by then, and sw.js can't read the bell signed out).
- Themes (Dec 2026, the user asked for "different themes for the app especially a more colorful version where there are
  colored icons like in the settings and tabs"; app + website, keep the colours in step): Classic (the premium neutral
  look, default), Colorful (Classic's pages; each Settings icon a white symbol on its own coloured tile like iPhone's
  Settings, each dock tab its own colour: Home blue, Routes green, Flights orange, Map teal, Requests purple, bright on
  the board and a deeper tile with white words when chosen, checked at 5:1+; coloured icons on Home's shortcuts, the
  flight screen's chips and menu choices), Midnight (navy pages, cards, board and dock, blue icons) and Sand (warm paper,
  brown icons, warm black board and dock). Each has light and dark; buttons stay blue (AccentColor) and status colours
  (Theme.ok/warn/bad) never change. Kept per device like Appearance, not on the account. App: Themes.swift = Look (wp.look
  in UserDefaults), LookWatch (@Observable, like ClockWatch: a view that reads Look.current, or any Theme colour, redraws
  when it changes; never .id() rebuilds), Palette (every Theme colour is now a computed var from Look.current.palette, so
  read them where they're drawn, never in a static let or a stored property), DockStyle (DockView.wear(look), the tile
  takes each tab's colour as it glides), IconPaint (symbol → filled white symbol + tile colour; tint(symbol) for
  coloured icons outside tiles, nil outside Colorful), IconTile (RowIcon draws it), ThemePicker (Settings → Appearance →
  Theme: a small picture of each theme). Settings index "Theme" row, the profile menu's THEME switch; GlidePill takes
  the segment colour; WebTab copies wp.look into the site's settings.look, follows .wpLook (window.__wpSetLook and the
  web view's background) and takes { look } back from the site. Website: settings.look → html[data-look] (applyLook in
  index.html before the first paint, also the theme-color metas per look, now restored to media queries on System);
  styles.css "Themes" (last block): variable sets per look for :root and .look-scope[data-look] (the picker's small
  pictures), .si-ic[data-ic] tiles (RowIcon adds data-ic; ROW_ICON.palette), dock button[data-tab] colours, svg[data-icon]
  (Icon / InlineIcon add data-icon) on .hero-act and .quick-act; ThemePicker + LOOKS/lookOf/lookName in app.jsx, the
  profile menu's Theme chips (.theme-pick.looks). Feature counts theme:classic|colorful|midnight|sand; Help "themes".
  Screenshots: any demo shot takes a theme and "dark" after its name (demo-home-colorful, demo-themes-midnight-dark);
  demo-settings, demo-themes (Settings scrolled to the picker) and demo-profile (the profile menu) are staged in Demo.
- Paid so far (Dec 2026): what a trip's booked stays (status booked = bought) add up to, by kind (Hotel / Rental car /
  Flights), plus chosen-not-booked as "Plus $N chosen … in all" and a note for bookings without a price. Website
  stayTotals + StayTotal (TripStaysSheet, SharedStays, printTrip's .pt-paid table and the "Paid so far" summary cell);
  app StayTotals + StayTotalCard (Stays.swift: TripStays card on Home, StaysSheet) and TripPDF (.paid table, summary cell).
- Trip PDF (Dec 2026, printTrip on the website and TripPDF.html in the app, same design): dark #111318 header band
  ("Trip itinerary", big DEP → ARR, cities and dates, WAYPOINT + made-at), a 4-column summary with thin dividers, a card
  per plan (first choice outlined in ink, badge "Plan A · First choice") with boarding-pass rows (flight/airline/date,
  big times + code + city, duration over a dashed line, +1 for next day, connection rows), Reservations cards (kind
  badge, Booked/Chosen chip, total, name, address, a grey key-value strip with dates, nights and the confirmation
  number in monospace), other options as a small table, checklist in two columns, footer. The website forces white
  paper with inline styles while printing.
- Website Hotel & car (Nov 2026): Home trip chip "Hotel & car · N" → TripStaysSheet (a portal on document.body, since
  .pane's transform animation traps fixed layers): Hotel / Rental car / Paid flight, dates from the trip (arrival + 3
  nights), search links (staySearchLinks: Expedia Hotel-Search / carsearch / Flights-Search, Google Hotels, Kayak cars,
  Google Flights), "Save an option" → StayEditor (link, name, total, status, dates, address, reference, free-cancel
  date, notes; a pasted Expedia hotel link fills the name via nameFromLink, nothing is fetched). Same plans[].stays
  fields as the app, so both edit one list; Choose keeps one chosen per kind; delete asks first.
- Trip printout (website): printTrip(plan, status) builds a self-contained page in #print-root (classes prefixed pt-
  so app styles can't leak in) and prints only that (html.printing-trip): header + 4-box summary, each plan's flights
  with cities, live times/gates Home last saw, connections, stays (booked/chosen, then other options), checklist,
  footer. Home trip More → Save as PDF, and the family link's Save as PDF. The app's TripPDF uses the same layout with
  tables (UIMarkupTextPrintFormatter), city names looked up before calling make(cities:).
- Wide screens (end of styles.css): 760px+ wider single column, sheets as centred dialogs; 1000px+ .trips-grid,
  .itin-grid, .req-grid two columns, LegDetail's .leg-cols (leg-a: loads, price, info, flight time; leg-b: plane,
  map, details) side by side, .settings-cols in two CSS columns, search forms capped at 760px.
- Family sharing (TripShare.swift + TripSection ⋯ menu): "Share with family" = HomeSync.shareTrip → POST /api/share
  with the raw plan (reuses plans[].share {id, editKey}, saved back on the trip) → share sheet with /?share=<id>;
  saveStays re-posts a shared trip so the link stays current. /api/share keeps only safe stay fields (kind, name,
  https link, price, dates, status, ref, cancelBy, note, address); the website's SharedView shows them (SharedStays:
  booked/chosen cards, other options folded) and has "Save as PDF" (window.print; @media print in styles.css);
  sharedSig includes stays. "Save as PDF" in the app = TripPDF (HTML → UIMarkupTextPrintFormatter →
  UIPrintPageRenderer, US Letter, multi-page) → share sheet (Save to Files, Mail, Print).
- Deleting in the app always asks first (confirmationDialog): Home trips/options (TripSection ⋯ menu or
  long-press a card → removes the option, or the trip, from the synced plans list as raw JSON), My map
  places, bell notifications (one or Clear all), Sign out.
- Settings in the app is native: SettingsView (sheet from the profile menu's All settings): name (POST
  /api/auth/name), email, Appearance + Time format, home airport (checked against the airport list), usual airline,
  employee travel site (UserDefaults wp.homeAirport / wp.homeAirline / wp.loadsUrl; blank = Delta's), Notifications
  sheet, lookups today (/api/quota) and Claude credits (/api/credits), Your devices (GET/DELETE /api/auth/devices),
  "More settings" → the website's Settings in a WebTab, Sign out. WebTab injects a document-start script copying
  theme, clock, homeAirport, homeAirline, loadsUrl from UserDefaults into the site's waypoint.settings.v1; the site
  posts homeAirline and loadsUrl back with theme/homeAirport/clock.
- Beta tools in the app (Beta.swift): Beta.shared (GET /api/beta on Home and on return to the front), a BETA capsule
  under Home's greeting (Menu: Send feedback, survey, welcome again), BetaWelcome once (wp.betaWelcome, after iPhone's
  notification question), FeedbackSheet (profile menu, Settings → Feedback; version "app 1.0 (1)", device "iPhone ·
  iOS 26.1 · 393×852"), SurveySheet + SurveyCard on Home; AppState.betaSheet / showSettings open them from links
  (?survey=1, ?feedback=1, ?tab=settings, a moment after the bell closes). Usage.track names (src 'app', incl.
  activity:start) via UsageQueue, flushed 15 s after the first or when the app goes to the background.
- Help in the app (Help.swift): HelpStore (GET /api/help, hourly, drops web: true), HelpView (sheet: .searchable, the
  same search rules, sections, HelpArticleView with go buttons the app can open and related, Contact support),
  SupportListView / SupportThreadView (bubbles, reply bar, 30 s refresh, marks read) / SupportComposeView; opened from
  the profile menu (Help & support), Settings → Help and feedback (the admin also gets "Support messages (admin)" =
  the website's panel in a WebTab), and links via AppState.helpOpen (?support=<id|new|list>, ?tab=help). Signed out:
  PublicHelpSection (public questions + contact form → /api/support/public) in SignInHelp (the intro's Help and
  AuthFlowView's "Need help?").
- App look = the website's, not stock iOS (Nov 2026): SettingsView is HeroScreen + Panels (ModeSwitch pill switches
  for Appearance / Time format, fieldBox() inputs, CardRow rows); Home's profile picture opens ProfileSheet (not a
  system Menu). AskButton (chat bubble, Screen.swift) sits in every tab's blue top like the website and opens the
  website's Ask Waypoint in a sheet (AskChat, ?ask=1; no title bar or Done of its own, since the chat's header has the
  title and ✕; 14 pt on top clears the grab handle). No pull-to-refresh in the Ask sheet (pullReloads: false):
  a pull reloaded the address the site had rewritten, which is Home (Dec 2026, the user's screenshot); the sheet closes
  with its own drag or the chat's ✕. Other WebTabs reload their own first address when pulled (load(page:)), never
  web.reload(). The website's chat list has overscroll-behavior: contain. Routes and Flights start with the website's switches
  (ModeSwitch: Routes / Anywhere / Cost / Shared loads; Flight / Departures / Arrivals / My flights). Every mode is
  native and opens in place under the switch, no pushed web page (NativeModes.swift: BoardView = /api/departures|arrivals
  with time chips, after/before, filter, "Show N earlier", boardStatus pills, gates, standby tag; MyFlightsView = the
  synced 'flown' list as raw JSON, stats, Flights / Places / Aircraft, add by flight lookup (flownFromLeg fields), remove
  asks first; AnywhereView = /api/anywhere, a tap fills Routes and searches; SharedLoadsView = LoadsFeed, From / day /
  waiting filters, best chance first; CostView = a port of estimateCost on /api/cost-tables + "Know the real price?" →
  /api/cost-quote). Keep them in step with the website's versions. Native Routes has every option of the website's form: Round trip, Also try airports near
  (/api/nearby, 2 extra searches, destination chips), Departing, Leaving after (after=HH:MM), Arriving by (arriveBy=), Stops
  chips 0/1/2/3+ (multi-pick with counts, maxStops = highest), Airline (default wp.homeAirline), Sort by (earliest,
  shortest, fewest stops); verify=1. The website's goUrl still handles ask=1, fmode= and rmode= (event wp-rmode).
  Ask Waypoint stays the website's chat in a sheet, but inside it (ASK_SHEET, askInApp in app.jsx) the ✕, "open this
  flight", screen links, Help and "Find flights" post { closeAsk, open } to the app (wpCloseAsk): the sheet closes and
  AppState.open shows the native screen (routes with from/to → AppState.openRoute, RoutesView searches).
- App parity, round 2 (Nov 2026, HomeExtras.swift; the user asked that nothing on the website be missing from the app):
  Home: under each option Loads + OptionMenu (I flew this → Flown.add into the synced 'flown' list, Estimate check marks
  Got on / Didn't get on in UserDefaults wp.marks only, Open flight details, Make first choice / Move up / Move down,
  Remove), PlanBBox (optionTrouble on the first choice: cancelled, 30+ late, missed connection → "Find other flights"),
  the trip menu adds Estimate cost (AppState.costRequest → Routes Cost prefilled), "Checklist, companions and alerts"
  (TripMoreSheet: CHECK_DEFAULTS + own items in plans[].checklist with Calendar links to /api/ics, companions via
  /api/companions/send|notify into plans[].companions, the alerts switch), Update every flight now; "Select" next to
  Your trips (SelectDeleteSheet: options or whole trips, Select all, one confirmation); EstimateCheck summary; ?trip=<id>
  → SharedTripSheet (GET /api/companions/trip/:id, Add to my Home). Phone alerts: TripAlerts.sync keeps one /api/watch
  per Home trip with { app: true } and no browser subscription (wp.appWatches key → {id, sig}; wp.autoAlerts, only when
  notifications are allowed); alerts.run sends those through the bell (inbox → Apple push) and skips web push; a `told`
  set stops a second bell note when the website and the app watch the same trip. Flight screen: FlightExtras = I flew
  this, Alert me (one-flight app watch, wp.flightAlerts), Remind me (/api/ics 3 h before), Check live price +
  "Alert me if it drops" (/api/farewatch). Settings: phone alerts switch, Ticket price alerts (PriceWatchesView), Connections
  (SearchSettingsPanel, wp.s.* → SearchPrefs.params on every /api/search: saver, minConnect, maxLayover, connect,
  maxAgeDays, hideDeparted, verify, maxHours, breadth) and Hotel nights (wp.s.nights, Hotel & car dates). Departures:
  By time / By destination. My flights: Year (in review + share text) and add by hand (From/To, aircraft, tail). Map ⋯:
  native ExploreNativeView (/api/explore, sheet with Find flights → Routes, I've been here → 'visited') and
  SavedTripsView (synced 'itineraries'); no WebTab left there. Still web inside the app: Ask Waypoint (sheet) and
  Settings → More settings (Face ID/passkeys can't work in the app, admin tools).
- App feel (Nov 2026, from the user's screenshots): tab order Home, Routes, Flights, Map, Requests (like the website).
  Chip rows inside panels wrap (FlowLayout) instead of scrolling off the edge. Motion: one spring (Animation.wpSpring,
  response 0.42, damping 0.86) for most things. Switches are quicker (Dec 2026, the user found the first taps after opening
  the app slow): ModeSwitch keeps its own `shown`, so the white segment (GlidePill, a UIKit view while it slides; see the
  dock note above) slides at once and a tick plays from one prepared generator (Haptic.select / warmUp); pick() runs one run-loop turn
  later without an animation, and the page under the switch uses .swapIn().id(mode): it swaps at once (transition
  .identity), like iPhone's own segmented controls. The earlier fade-up from nothing blinked the space under the switch
  empty for a few frames (Dec 2026, the user's screen recording), and a cross-fade showed two pages at once. WPSegmented
  applies its value with wpQuick (rolling numbers) unless given animation: nil, which every switch that swaps a list or
  a form uses (Requests' All flights / My requests and Flight number / Route, a flight's legs, Hotel & car's kind). ModeSwitch(height:, fit:): fit = FitSegments layout (each segment as wide as its words need,
  spare room shared evenly), used by Routes' Stops (Nonstop / 1 / 2 / 3+, height 44 beside the 50 pt Date box); Date and
  Stops sit side by side when both fit (ViewThatFits, the date box as wide as its date), else one above the other. The profile menu drops down
  from the top (ProfileDrop, see "Fluid menus and tab switches"; dim backdrop or swipe up closes; tab bar hidden while open).
- Notifications in the app: NotificationPrompt shows once after sign-in (wp.notifyAsked) before iPhone's
  own question; profile picture → Notifications (NotificationSettingsView): on/off for this iPhone (off =
  DELETE /api/apns/register/<token>, wp.notify), "Send a test notification" (POST /api/apns/test when
  APNs is set up, else a local notification), Open iPhone Settings when blocked. Requests → Notify me in
  the app posts { app: true } (requests.setPush keeps the choice without a browser subscription; pushAll
  skips null subscriptions, Apple push goes out from the bell). Website-only settings are hidden when
  IN_APP: Add to Home Screen, Phone alerts (replaced by a pointer to the app's Notifications), Face ID
  (passkeys don't work in the app's web view).
- App with no signal (Dec 2026, third debugging round): AppState remembers the signed-in account (UserDefaults wp.me,
  JSON { id, email, name }, like the website's wp.me) and opens on it at once, then checks /api/auth/me; { user: null }
  ends it here (endLocally: wp.me, HomeCache, the watch, Live Activities, FlownMemory), a failed check keeps it, and
  the same user again doesn't run signedIn's work twice. Before, a launch with no signal or a sleeping server showed
  the intro and Sign in. HomeCache (HomeView.swift) keeps the last GET /api/sync reply per account in Application
  Support/home-cache (file protection until first unlock): Home shows it first, then the server's copy; deleted on
  sign-out. "No connection right now. These are your trips as last saved on this iPhone." only when the server wasn't
  reached (APIError status 0; a reply the app can't read is status 200). Other fixes that round: the Departures board
  grouped "day|HH" with a split that dropped empty parts and could crash (now omittingEmptySubsequences: false, and an
  empty date counts as missing, like the website's ||); dragging or swiping a trip option checks the row is still
  where it was (a sync landing mid-gesture moved the wrong one); Requests and My map pull down for the plane
  (.pullToRefresh) like Home (sheets, the bell and pushed pages keep .refreshable; Routes → Shared loads has no pull:
  PullToRefresh changes structure when its action is nil, so turning it on per mode would rebuild the whole page and
  the switch mid-slide, and the list re-reads the feed each time that mode opens); Requests → Ask uses the usual
  airline. Server: /api/companions/notify and the admin's "Who can join" lists accept only real lists (a string `to`
  crashed it with a 500); wrap() answers a slip in the code itself (TypeError, ReferenceError, RangeError,
  SyntaxError) with "Something went wrong on Waypoint's side. Try again in a moment." instead of the program's own
  words, and logs a deliberate 5xx HttpError ("not set up") as one line (method, path, message), not a stack trace.
  Website: Routes and Settings name no data services to people (the timetable, not AirLabs; the AeroDataBox line,
  the schedule check's reason and request counts are for the admin only); "Time corrected from the airline's
  schedule (was 7:25 AM)"; "Couldn't check N connecting airports, so some trips may be missing."
- Fourth debugging round (Dec 2026, app): Home's board, the dock's flight bar and which flight is next follow the live
  report, like the website's nextFlightOf (they went by the timetable: a delayed flight still at the gate read IN THE
  AIR from its scheduled time, and dropped off the board, the bar and the widget at its scheduled landing while still
  flying). Live depAbs/arrAbs include the delay; IN THE AIR once the live departure has passed; a cancelled one says
  CANCELLED (red dot, no clock, no travel-day strip; the bar says "Cancelled"); the times shown and "Boards ~" come
  from the live departure and the plane (boardingLead). The board redraws every 15 s (TimelineView) so it turns over
  on time. HomeView.liveEnds (FlightRef.id → live arrAbs of first choices, peeked from FlightCache)
  feeds nextFlight / widgetSegments (landsAt); the once-a-minute loop also moves app.nextSeg on once a flight lands.
  On the other tabs MainView keeps the bar until the live landing too (liveEnd, peeked when app.nextSeg changes or a
  report comes in) and a sleeping task (barTimes → barClock) brings the bar in 24 h before departure and takes it
  away at landing, even when nothing else redraws the tabs. KeyedLeg + FlightCache.live(seg, lookup:)
  (HomePremium.swift): a live report kept with the flight it belongs to, so the board, NowStrip and DockFlightBar
  never show the previous flight's gate or countdown after the next flight changes (they did when the new one wasn't
  in its live window yet). It looks up only in the live window; outside it it gives the session's last report, so a
  flight's last state stays instead of going back to the timetable (the window itself now stretches with a long
  delay, see the fifth round). FlightCache shares a lookup already on its way
  (pending tasks: Home's row, board, strip and bar all asked for the same flight at once) and posts .wpFlightCached
  ("FLIGHT|DATE") when a report comes in: the board, strip, bar, liveEnds and the widget re-read the cache (no
  lookups of their own; Home's rows still look every 5 minutes). Also: the "Got on" pass closed early no longer flips
  and taps afterwards (the cancelled task stops); signing out also forgets wp.lastLanded (else someone else signing in
  on that iPhone got the previous person's "Get me home"). Website: sign-out clears the icon number; the board's
  sentence says "In the air" once.
- Fifth debugging round (Dec 2026; server, website, app, watch), mostly long delays. The live window (6 h before
  departure to 2 h after landing) now ends 2 h after the later of the timetable's landing and the one the flight's last
  live report gave: website PlanTab isLiveWindow (Home's saved status); app Segment.inLiveWindow + LiveLandings
  (Models.swift: "FLIGHT|DATE|DEP" → live arrAbs, noted by FlightCache for live legs, nil when cancelled, UserDefaults
  wp.liveLand for a day, cleared on sign-out; Home's Recently flown waits for it too); watch WatchStore.wanted (its last
  report per flight is now kept on the watch, wp.live, two days, so it survives the watch app closing). A flight
  delayed past its timetable landing stopped updating everywhere, so "Landed", the arrival gate and the belt never
  came. Server lib/alerts.js the same way: endOf(f, st) = timetable landing + the last status's delay (lateBy) + 1 h
  (3 h more while "active" with no delay) decides when a flight stops being checked and when a watch is done (watches
  were deleted mid-flight); due() adds the delay to its 3-hour and cruising windows; notes are delivered with the
  flight shifted by its delay (shifted / at, for the bell's expires), and inbox.add keeps a note about a flight at
  least 2 h from when it's sent (a late "Landed" left the bell at once). Connections are judged against the next
  flight's own report (two flights an hour late each read as a missed connection): alerts.run reads every due flight
  first, then compares (spare = next's live departure − this one's live landing); the website's optionTrouble and the
  trip's "connection will be missed" line (liveOfSeg / segLandsAt / segLeavesAt) and the app's PlanBBox (looks the
  next flight up in its live window) likewise. alerts changes(): gate "12" vs "B12" (another provider answering) is no
  change (sameGate, like GateMemory). Watch: its flight screen added the delay to live times that already include it
  (a 40-minute delay counted 80 in "Leaves in"). App: AppState.open survives a link naming something twice
  (Dictionary(uniqueKeysWithValues:) crashed; anything can open app.waypoint.standby://); Day.iso follows the iPhone
  into a new time zone (NSSystemTimeZoneDidChange / significant time change; "today" stayed the zone the app opened
  in). The overnight card's "tomorrow" and the website's "Tomorrow" label use the calendar's next day (24 hours on
  skipped a day the night the clocks change).
- Fluid menus and tab switches (Dec 2026, the user's recording: "too abrupt … more fluid but still fast"; app, Fluid.swift;
  ideas from Apple's "Designing Fluid Interfaces", the Family wallet and Google's fade through):
  Tabs: PageSlide, called from TabState.tab's willSet (every switch, dock or link): a picture of the old page
  (snapshotView) covers the tab view until the new page is on screen, laid out and clear of the clock (2.5 s at most), then fades out
  (0.1 s) while drifting away and the new page fades in after it (0.07 s wait + 0.18 s) from 40 pt on the side of the tab
  tapped (spring 0.38 s, no bounce). All of it goes in one transaction with no start times (sent separately, the old page
  faded out over an unfinished new one, its title under the clock). The tab view's own cross-fade (iOS 18+) ran underneath
  and showed both titles at once and lay over the picture (hence its zPosition): endFade() ends that fade and keeps the old page out of sight for 0.6 s (never UIView.setAnimationsEnabled(false),
  which reaches the whole app). Still open (seen in the film of .221, cause not known): Routes → Requests' first opening
  while a Routes box has focus and the keyboard is coming up shows the system's fade, with the title under the clock for
  about half a second, and the next switch flashes; the 2.5 s wait didn't fix it. The dock is hidden while the keyboard
  is up, so it takes a link or the demo's quick switches (what set it off was Routes focusing To by itself when the home
  airport filled in From; since .222 only typing in From moves on to To). Core Animation only,
  added on top of the page's layer (its own frame, opacity and transform never change); skipped under a sheet or in the
  background; Reduce Motion = only the fade. TabBarHider hands over the UITabBarController.
  Profile menu: ProfileDrop, always built (1.5 s after Home opens, or on the first tap) and only moved, never inserted
  with a transition: a solid panel unrolls from the top (DropCurtain, one Animatable value p), the profile picture
  travels from the header (AvatarSpot, a box) to its place in the menu and back, the rows settle in; it follows a finger
  dragging it up and keeps its speed when let go. No opacity on the panel (see-through words lay over Home's). Its rows
  open the next sheet after 180 ms, while it rolls up.
  Ask Waypoint and the bell: iOS's own zoom (sheetSource / growsFrom): the sheet grows out of the icon and closes back
  into it (from an empty spot behind the icon, else iOS blows the icon up). AskWeb keeps one web view for the session (made 3 s after Home opens, nothing loaded before the first tap, so
  no lookups are spent; loaded afresh after 30 min, another account or a changed setting; forgotten on sign-out), and
  AskChat covers it with the chat's outline until the site posts { askReady: true } (Assistant, ASK_SHEET; 4 s after
  loading otherwise; "Try again" with no connection). html.ask-sheet (index.html) hides the site's splash there. Keep the
  cover's title in step with .assist-head. The bell opens with Home's last list (InboxMemory).
  To check motion: -wpShot demo-motion, filmed by ios-shots.yml (…-motion.mp4).
- Sixth debugging round (Dec 2026; server, website, app), mostly saved data that could be lost:
  A failed Upstash read used to count as "nothing saved", and the next save wrote that empty list over the real one
  (accounts, bell, prefs, price alerts, support, watches, keys…). Rule: lib/store.js `get` is only for things that can
  be fetched again; anything people or the admin saved is read with `need(key)` (one retry, then StoreError 503 "can't
  reach its saved data right now"), `recall(mem, memKey, key, fallback)` for lists also kept in memory, or
  `config(key, apply)` → { ready, sure } for settings (await sure() before saving). Sending notifications may fall back
  (prefs.peek). The website's Root.check keeps the saved account when /api/auth/me answers with an error, like no signal.
  Sync: PUT /api/sync/:list takes { v, base } (base = the `at` the change started from); a newer save in between → 409
  { v, at }. Website: syncTake/syncMerge combine item by item against wp.sync base (a mark per item: added, changed or
  deleted on one side stays that way, changed on both = this device), saves and reads one at a time (syncQueue). App:
  SyncEdit.change(list) { edit } is the only way to change a synced list: reads the newest copy, edits, saves with base,
  starts over on 409. Never save a list a screen is showing (My flights, My map and Saved trips did). Commutes are
  changed on a fresh /api/prefs too. No base (older app copies) = newest wins, as before.
  Signing out in the app first takes this iPhone off the person's notifications and Live Activities (after the session
  ends the server can't tell whose it is); an iPhone belongs to the last account that registered it (Upstash apo:<token>).
  Someone else signing in clears what's kept only on the device (app wp.owner / forgetOtherOwner, website
  forgetOtherOwner). Revoking or deleting an account stops its phone-alert watches; deleting also clears its bell.
  A watch that couldn't be deleted is kept and tried again. Trip planner: "I may want…" is no longer the month of May,
  "$1500 7 days" is 7 days, and it answers from the built-in guide when Claude credits can't be read.
- Design plan (Dec 2026, the user: "Go ahead with the phases"; page "Waypoint design plan"): small fixes + phase 1 = .224,
  phase 2 = .225, phase 3 = .226. Left out on purpose: see-through glass, predicted loads, confetti / streaks / points,
  a longer tutorial, actions that only work by swiping.
- Seat line, phase 1 (Dec 2026; server, website, app, widgets, watch): one answer to "will I get on?" everywhere.
  Numbers: after Check loads Waypoint asks once "What did you see?" (open seats, people ahead of you, how many you are),
  typed by the person, nothing read from any site. Kept on the device (wp.seen, wp.party) and the account: lib/seen.js,
  Upstash sn:<id> { "DL1234|2026-12-23|ATL": { open, ahead, party, at, was } | { gone: true, at } }, GET/POST /api/seen
  { set } → { seen, now } (at = whole number; 400 = refused for good, the device keeps it and stops sending). Theirs
  alone: never in shared trips, family links, Requests, the estimate, MCP or a log; deleted the day after the flight
  (sweep once a day from alerts.run), on sign-out from the device, with the account. `was` = the look before (3+ min).
  Which numbers count (same rule three times, keep in step): what they saw, unless loads someone shared are more than an
  hour newer: lib/seen.js pick, app.jsx seatsFor, SeatNumbers.pick. Neither → Waypoint's guess.
  Drawing (app.jsx SeatLine / SeatMini / SeatPill / EstBars + styles.css "the seat line"; app Shared/Seats.swift same
  names; colours handed in as SeatInk.board or .page): people ahead grey, you blue, spare outlined, past a red line the
  ones without a seat; numbers someone saw are solid, a guess is always striped (1 bar Light, 2 Moderate, 3 Heavy: more
  bars = fuller). Answer: 5+ to spare "Good chance", 0–4 "Tight", short "Unlikely". Age: old after 30 min in the last
  3 h, 3 h on the last day, 12 h before; the row pales at half of that, and Check loads (CheckLoads /
  CheckLoadsButton) is the blue button only while there are no numbers or old ones (grey once fresh, or after Got on).
  Got on → the seat turns green. The row fills in once per look (.sl-row.fill, SeatPlays), slides forward when fewer are
  ahead than last time.
  App pieces: Seen.swift (Seen.shared: numbers(f), mine(id), take / keep / clear, sync, willAsk → cameBack → question;
  SeenSheet; .seenHost(level) must be on every sheet / cover that has Check loads, the top one shows the question).
  Places: Home's board and trip rows, flight sheet, flight screen (StandbyPanel), Routes results and boards (SeatTag /
  EstTag / SeatPill), Lock Screen + Dynamic Island (ContentState.seats / got; Shared/LockScreenCard.swift, 160 pt at
  most), widget (NextFlight.seats / est / got), watch.
  Reminders to look again: the day before (9 AM–9 PM at the airport), 3 h and 30–55 min before a first choice; server
  alerts.js LOOKS + lastCall (skipped when they just looked: fresh), and in the app LookAgain (Reminders.swift) plans the
  same ones as local notifications when Apple push can't reach the phone (POST /api/apns/register → ready;
  Notifications.pushed). Same words and moments, keep in step; prefs lastCall turns all three off.
- Small fixes with phase 1: lengths of time are written one way: "24 min", "2h", "2h 1m" (lib/span.js, fmtDur,
  Clock.span), days "Today / Tomorrow / Wed, Dec 23" (dayLabel, Day.label; in a sentence onDay, Day.on), "4 min ago"
  (ago, Clock.ago). A guess says "~" nowhere: "Boards 7:40 PM". After a search the Routes form folds to one line with
  Edit (.rt-fold, RoutesView foldedForm). Loads say "Checking for loads" and "Couldn't check" (refreshLoads failed),
  never "nobody shared" when the check failed. "Add to trips" / "In your trips" everywhere. ModeSwitch has one text
  size. Board labels 13 px / pt in sentence case. DateBox / WPDateBox for every day. A trip row whose first flight has
  left shows "Next: DL200, 1:51 PM, gate …" and that flight's status; optionTrouble / PlanTrouble skip landed flights.
  Small iPhones: RouteRow (Components.swift: the arc gives way before the cities do), DropRoom (Fluid.swift: the
  profile menu scrolls and tightens under 830 pt), NotificationPrompt as tall as its words.
  Help: seat-line, what-you-saw, two-sites. Shared/Odds.swift = the estimate (moved from FlightKit; app, widget, watch).
  Countdowns that tick in widgets, the Lock Screen and the watch: Ticking.left(date) (Seats.swift).
  Demo shots: demo-seen, demo-routes, demo-requests, demo-prompt, demo-lock (every Lock Screen state with its height);
  ios-shots.yml by hand takes shots / small (names) and films (false = no videos).
- Standby day, phase 2 (Dec 2026, .225; server, website, app): Home's board says what to do next, one thing at a time.
  Rules (website tripNow / followed / nextFlightOf / chancesOf / boardOf in app.jsx; app DayRules.swift, the same steps and
  the same words, keep them in step): the trip and plan that count now follow Got on / Didn't get on (marks, on the phone
  only, not even counted as a feature use), cancellations and the live times. Moments (kind): early ("Heavy, for now",
  over 28 h ahead), before ("Check loads today"), go ("Be there by 4:45 PM" / "Leave by 4:05 PM"), late ("Now 7:30 PM",
  why, and whether a backup now leaves first), next (Plan B after A), gate ("Boards in 35 min" → "Doors close in 18 min" →
  "Leaves in 9 min"), ask ("Did you get on?" once it left), air ("Lands 8:45 PM", missed connection → Find other flights),
  over (no plans left: the next flight not in the trip, Add as Plan C / Other flights). Boarding is one rule everywhere:
  boardingLead (50 wide-body / 30 regional / 40 min before), doors LAST_IN / lastIn 15 min before. The board is the
  website's HomeHero and the app's DayBoard.swift (DayBoard decides, DayCardView draws a DayCard; TimelineView 15 s).
  Every chance left today (DayLine, drawing by DayLineLayout): the airline's nonstops that day plus the trip's plans on a
  line with a handle to drag ("4 chances left today … the last one is DL2101"). One /api/search per route and day
  (maxStops 0), kept 3 h on the phone (useDayFlights / DayFlights: memory + Caches/day-flights), also used for the next
  flight after the last plan and tomorrow's first. Hidden once you're on, asked, or on your way.
  Results are one line each (website ResultList / ItinCard; app ResultList.swift, rules in ResultRules.swift): times,
  flights, the answer (seats seen, else the guess of the hardest flight), "2 more after it" / "Last one today"; "Best
  chance" marks the best one still to leave; a tap opens the rest in place (count routes:result). ServerHas (Models.swift)
  = which services the server has keys for (/api/auth/me keys), so no price button without one; LivePrice (HomeExtras).
  DayRules.swift, ResultRules.swift, Shared/Odds, Seats and Clock use Foundation only, so they compile on Linux (swiftc):
  after a change, run both sides on thousands of made-up days / searches and compare the words. Keep SwiftUI out of them.
  Why it's late: lib/why.js explain() → legs[].why { late, text, more, kind, hold } on /api/flight, in alerts and on the
  board, from the incoming plane, lib/faa.js (nasstatus.faa.gov, free, one copy for everyone, asked at most every 5 min and
  only for flights in the next 14 h) and the airports' weather; "A delay is likely." before the airline says so. Times
  inside are "19:05" and go through tm / DayRules.times / prefs.clockText. No reason known = nothing said.
  Plane swap: lib/planes.js (Upstash plane:<flight>:<date>:<dep>; a service is only compared with itself) → legs[].swap
  { from, to: { type, name, seats } }: "A smaller plane now: about 132 seats instead of 180", also an alert.
  Be at the airport: prefs airportLead (45–180 min, null = 2 h, 3 h going abroad); website Settings → Defaults, app Settings →
  Travel (AirportTimeRows, wp.airportLead). When to leave (app only, LeaveBy.swift): only after a tap ("When should I
  leave?" on the board, "Tell me when to leave" in Settings) does iPhone ask for the location (when in use); MKDirections by
  car to Apple Maps' own point for the airport, every 5 min in the last 4 h while the board shows, else 30; the location
  goes nowhere else and isn't kept; one local notification 15 min before (id "leave"). Counts airport:lead, airport:leave.
  Help: travel-day (rewritten), chances-today, airport-time, why-late. Demo shots: demo-go, demo-late, demo-why,
  demo-result, demo-stop, demo-travel, demo-boards1…4 (every moment, three to a picture). Demo.ready writes tmp/shot-ready
  when a screen is as it should be, and ios-shots.yml waits for that file instead of a fixed time.
- Everywhere you look, phase 3 (Dec 2026, .226; server, website, app, widgets; keep the pairs in step):
  Calmer alerts: lib/calm.js (website) and Calm.swift (the app's own reminders) are the same rules: four levels (urgent =
  time-sensitive: leaves within the hour and something changed, or cancelled within 4 h; normal; silent = passive: took
  off, landed, most things in quiet hours; off = only in the bell, already read). prefs.alerts = { off: [flight, moves,
  backup, trip, fare, news], quiet: { from, to }, tz }; the app's settings are NotificationSettings.swift (one place:
  profile picture → Notifications); the website's Settings → Notifications. Words say "Notifications", not "Phone alerts".
  Soft lookups: a screen left open asks again by itself with &bg=1 (website, app FlightCache.reply(soft:)); the server
  answers those from savedLive copies up to 10.5 min old (SOFT_AGE), so a phone open at the gate costs next to nothing.
  First pages: Flights opens on your own flights and what leaves home next (app FirstPages.swift FlightsStart, KeptLists
  from HomeCache), Routes on "Your routes" (usualRoutes in app.jsx = RouteRules.swift: trips and the way back, recent
  searches, commutes, flown twice+); no lookups. Undo: removing still asks first, then a bar offers Undo for a few seconds
  (longer with VoiceOver; website toast, app Toast in Undo.swift; putBack / putBackTrips = RouteRules.swift's Undo, back
  in its old place in the list as it is by then). Ask for loads on every plan of a trip at once (AskAllSheet, app
  AskLoads.swift; loads:askAll).
  At the airport: within 3 h of the flight (kinds go/late/next/gate), Home's board offers "At the airport? Keep this on
  screen" → website AirportView, app AirportScreen (AirportView.swift, a fullScreenCover of DayBoard with onClose): the
  gate huge (FlapText, was-gate), what to do now, seats, "If you don't get on" = DayRules.fallback, Check loads / Got on /
  Didn't get on; the screen stays awake (isIdleTimerDisabled, website useStayAwake = Wake Lock) until the flight leaves;
  closes itself when there's nothing left today. ClearedOver(airport:) shows the Got on pass over it. home:airport.
  Lock Screen by itself (app LiveActivities.keep, from Home's planReminders and its 60 s loop): the next first choice
  starts 3 h before (now if Waypoint is open then), else iOS 26's scheduled Activity.request(…start:) up to 48 h
  ahead (moved out of quiet hours, at the latest 90 min before; Planned in wp.lockPlanned), once per flight
  (wp.lockStarted, negative = started by itself); content = live state or ahead(s) ("Planned times"); staleDate 45 min →
  "As of 2:10 PM" / "May be out of date" (ContentState asOf, ahead; LockScreenCard note). Switch: Notifications → "On the
  Lock Screen by itself" (wp.autoLock). Updates: on each open, FlightCache reports (followCache) and BackgroundRefresh.swift
  (BGAppRefreshTask app.waypoint.standby.refresh, fetch background mode; soft lookups). Server apns.updateActivities resends
  unchanged content after 28 min so asOf moves. Flight screen chip: "Tracking" / "Starts 3:45 PM" / "Lock Screen".
  activity:auto.
  Siri and friends (app; Shared/OpenIntents.swift, Waypoint/Siri.swift): WillIGetOnIntent and NextFlightIntent answer
  from NextFlights.mine() (the app's own copy of the widget's list, wp.nextApp, so it works without the App Group; no
  lookups; SiriWords); OpenNextFlightIntent / CheckLoadsIntent / TrackNextFlightIntent open the app (IntentInbox →
  RootView.openIntent → AppState.open with &loads=1 / &track=1). WaypointShortcuts (phrases need the app's name), Control
  Center / Action button = NextFlightControl, CheckLoadsControl in the widget bundle; Spotlight = FlightSearch (Core
  Spotlight, from Home's widget list, cleared on sign-out). Siri never says loads are real: only seats the person saw or
  someone shared, else the guess.
  Easy to read: app Font.wp(size, weight:) (Screen.swift) replaces fixed .system(size:) outside the intro/sign-in/splash:
  grows with Larger Text up to 1.35×, shrinks to 0.88×; BoardButton and AirportScreen use @ScaledMetric. Increase Contrast:
  Palette (Themes.swift strong()) moves ink2 50%, lines 35% and the board's greys toward the ink and shows card edges in
  light mode; website prefers-contrast: more in styles.css and index.html fitText (.big-text). Demo shots take "-big" and
  "-contrast" after the name (ios-shots.yml sets the simulator's text size and contrast). Help: at-the-airport, undo,
  siri, larger-text; live-activity and phone-alerts rewritten.
- Seventh debugging round (Dec 2026, .227; server, website, app): signing out stops this device's notifications for
  good. Website: forgetThisBrowser (Root's signOut, before /api/auth/signout) sends the browser's push endpoint to POST
  /api/push/forget {endpoint} (signed in; alerts.forgetEndpoint deletes that person's watches on it, requests.forgetEndpoint
  takes it off Notify me; 2 s at most). App: a sign-out with no signal is finished later (SignOutLater in WaypointApp.swift,
  UserDefaults wp.signOutLater { session, push }: on the next open with a connection it deletes the iPhone's push token
  and ends the session with its own cookie header on a cookieless URLSession; kept only while there's no connection).
  Someone else signing in also forgets the previous person's home airport and usual airline (website and app; the
  account's own come from /api/prefs). Cost tables: countries, airportFees, deltaAirports and levels are saved whole
  (lib/costs.js WHOLE/current()), so an entry the admin deleted stays deleted (it was merged back from the defaults).
  Arrives on the board and the flight sheet: gate, else "Terminal X", else the airport code (never "—"; DayRules and
  boardOf in step). Every Form/List sheet in the app uses .wpForm() (Screen.swift: page colour, no system grey or glass);
  the feedback sheet's kind is a WPPicker. "Add as Plan X" on the overnight card can't add the same flight twice.
  lib/planes.js reads its memory with store.need (a failed read saved today's plane as the first one and hid a swap).
  Website: one screen-awake lock at a time (useStayAwake); quiet-hours From and To both save when changed quickly
  (NoticeSettings keeps the newest settings in a ref). App: a Lock Screen card started now ends one still scheduled for
  later first (it showed twice); a background refresh is marked finished once and books the next one first; numbers
  typed while a read was on its way are sent at once (Seen.sync); Siri says when you land once you're on and gone, and
  boarding in the departure airport's time; a Siri / Control Center request waits for the sign-in check at a cold start
  (onChange of app.user) and expires after 10 minutes (IntentInbox "what|time").
- Eighth debugging round (Dec 2026, .228; server, website, app, watch), mostly things not tested before:
  Dates: realDay() in server.js (a day that exists on the calendar: 2026-02-30 is refused) for isoDate, /api/anywhere and
  /api/live-price; lib/listing.js and lib/farewatch.js refuse impossible days, price alerts also days before yesterday
  ("That flight has already gone."), the Claude connector says "Not a real date on the calendar". Calendar files
  (/api/ics): text escaped (also CR), lines folded at 75 bytes (icsFold), CRLF endings, starts over 10 years away
  refused, notes 2,000 characters at most. Family links: keepShare keeps 300 copies at most, titles cleaned;
  tripOptions(list, { max, perOption, flights }) in server.js cleans the options of /api/share and
  /api/companions/send (fullSeg: flight, dep, arr and date as text; nothing left → "Nothing to send."), and a trip sent
  to a companion without a key gets one from its flights ("ATL|LAX|2026-12-26").
  One odd item no longer empties a synced list (the worst bug of the round): the app read a list with one null or number
  in it as empty, and its next save wrote that over every trip, flight, place or itinerary. App: SyncEdit.items(raw,
  name) / SyncEdit.tidy(name, v) (HomeExtras.swift; objects only, and for plans each trip's options → segments, stays,
  companions and checklist.custom too) wherever a synced list is read (Home, Hotel & car, My map, My flights, Saved
  trips, option order); Segment.complete (flight, dep, arr, date as text) and a trip key are required, like the website's
  syncClean (checked equal on the same odd lists); SyncReply.plans drops trips with no options; OptionSig.of(raw:) skips
  incomplete flights so every option can still be moved or removed. Website: syncClean also tidies a trip's stays,
  companions and checklist items (a null stay stopped the Hotel & car sheet), and Oops (an error boundary) shows
  "Something went wrong on this page … Your trips are still saved" with Reload instead of a blank page. Server: PUT
  /api/sync/:list keeps only object entries. Watch: wList / wText (WatchStore.swift) skip odd items the same way.
  Hotel & car: the dates start the day the last flight lands there (a red-eye that leaves at 11 PM lands the next day:
  website tripEnds via arrDayNum, app StaysSheet.arrivalDay via Segment.arrivalDay), and the way back is looked for from
  that day; the car's pick-up / drop-off past midnight moves the date too (carTime returns the days: landing 11:30 PM
  → 12:30 AM the next day, a 1 AM flight back → 11 PM the day before; they were squeezed into the same day); a paid
  flight goes on the trip's first day when Flight is picked (both sides). Save this option (PageClip): a price needs $,
  US$, USD or "dollars" (a bare number only when it's all that was selected; "Jan 11, 2027" was read as $2,027); a
  booking number is capitals and digits with at least one digit ("details for 2 guests" was one); "Booking found" needs
  past-tense wording (booking is confirmed, you're all set, thanks for booking…), not a checkout page's "confirm";
  flight numbers in the order the page shows them.
  Invite codes: pasting the whole invite message or the link into the website's invite box works (inviteFrom, onPaste;
  the box's 12 letters cut it to "YOU'RE INVIT"), the same steps as the app's cleanInvite: invite= (percent-decoded),
  else a word like ABCD-EFGH, else 8 of the code letters (no I, L, O, 0 or 1, so WAYPOINT isn't one; codes without a
  number were missed), words split at spaces and , ; : ( ) " ' . ! ? < > (checked equal on 20 pastes).
  Trip planner (lib/tripplanner.js): quiet / not crowded / $ words, "mild" = 65–77°F, weather scored by how far off it
  is, and when nothing in the guide matches the weather asked, `fit` says so ("…so here are the closest matches").
  Ask Waypoint: everyday three-letter words aren't airport codes (EVERYDAY3), city nicknames (PLACE_NICKNAMES), codes
  only as whole words, the last " to " splits a route, more help topics and how-to words. Help search: a title that
  holds the question's words ranks first (website helpTitleBonus = app HelpStore.titleBonus, checked equal on 47
  questions); the phone-alerts article explains the kinds and quiet hours. Landing page: the phone's banner (.lp-note)
  is solid, sits above the title with Reduce Motion, and the title (.lp-route) fades while the banner is down.
  Smaller: a commute whose next day is a week away says "Next Wednesday"; My flights → Year opens on a year that has
  flights (app; the website ignores dates without a real year).
  .229: SyncEdit.items / tidy / objects are `nonisolated` (SyncEdit is @MainActor; HomeSync.plans isn't, and calling
  them from it failed the iPhone build). The Linux checks only parse Swift, so they can't see actor rules: a plain
  helper on a @MainActor type that other code calls must be marked nonisolated (or the caller must await it).
- Server lib/apns.js (APNS_KEY .p8 text, APNS_KEY_ID, APNS_TEAM_ID, APNS_BUNDLE_ID; no-op without them):
  inbox.onAdd hook sends every bell notification to the person's iPhones (ap:<id>, max 10, sandbox or
  production); alerts.run calls updateActivities (la:all; liveActivityState in server.js from the cached
  AirLabs alertflight record; only changes pushed, alert on gate change / +15 min / cancel / landed, end on
  landed or cancelled; skipped more than 6 h before departure). FlightAttributes.ContentState keys must
  match liveActivityState.

## Render environment variables
AIRLABS_API_KEY, AERODATABOX_KEY, TRAVELPAYOUTS_TOKEN, UPSTASH_REDIS_REST_URL,
UPSTASH_REDIS_REST_TOKEN, ALERT_SECRET, MCP_SECRET, ADMIN_PASSWORD, MAIL_FROM and
RESEND_API_KEY or BREVO_API_KEY (sign-in codes). Optional: ANTHROPIC_API_KEY (trip planner), SERPAPI_KEY (live prices + Google route backup), FLIGHTAWARE_API_KEY (live status), CLAUDE_MONTHLY_CREDITS, MAX_ACCOUNTS, MAX_SESSIONS, PASSKEY_ORIGIN, ALLOWED_EMAIL_DOMAINS, VAPID_PUBLIC_KEY,
VAPID_PRIVATE_KEY, VAPID_SUBJECT, APNS_KEY, APNS_KEY_ID, APNS_TEAM_ID, APNS_BUNDLE_ID, MAX_PAGES, ROUTES_PAGE_LIMIT, ALERT_CACHE_MS.
The admin can also save AirLabs/AeroDataBox/Travelpayouts/SerpApi/FlightAware/Claude keys in Settings (server-wide).

## Known limits
- AirLabs free keys return at most 50 rows per request with no further pages, so
  big-airport boards need AeroDataBox (the app warns when capped).
- No free hotel/car price APIs remain; Waypoint links out (Booking.com, Kayak, ID90).
- Live Activities, MapKit and real Liquid Glass exist only in the iPhone app (ios/), not the website.

## Testing
No test suite. Check syntax with `node --check`, compile JSX with Babel
(@babel/preset-react, classic runtime) to catch errors, and test endpoints by
running the server with a fetch stub (node -r stub.js server.js) that fakes
AirLabs/AeroDataBox responses.
