'use strict';
/*
 * Help articles (Nov 2026): one list for the website's Help screen, the iPhone app's Help and (public: true) the
 * short help on the landing page. Served by GET /api/help (no sign-in needed; ?public=1 gives the landing page's).
 * Write for a non-developer on a phone. Never write "TravelNet": it's the "employee travel site".
 * body: paragraphs separated by a blank line; lines starting with "- " are a list; **bold** for button names.
 * go: [label, link] buttons that open a screen (links like a notification's: /?tab=routes, /?survey=1 …).
 * related: ids of other articles. web: true = only about the website (the iPhone app leaves it out).
 */

const SECTIONS = [
  ['start', 'Getting started'],
  ['home', 'Home and your trips'],
  ['flights', 'Flights'],
  ['routes', 'Routes, estimates and costs'],
  ['loads', 'Shared loads and requests'],
  ['alerts', 'Alerts and notifications'],
  ['map', 'Map, Explore and My flights'],
  ['ask', 'Ask Waypoint and the trip planner'],
  ['account', 'Account, settings and privacy'],
  ['app', 'iPhone app and Apple Watch'],
  ['help', 'Getting help'],
];

const A = (id, section, title, keywords, body, extra = {}) => ({ id, section, title, keywords, body: body.trim(), ...extra });

const ARTICLES = [
  /* ---------- getting started ---------- */
  A('what-is-waypoint', 'start', 'What is Waypoint?', 'about standby nonrev non-rev employee travel overview purpose', `
Waypoint helps airline employees and their families plan standby (non-rev) travel.

- Plan each travel day with a first choice and backups, so Plan B is one tap away.
- See live status, gates, delays and bag belts for your flights, and get phone alerts when something changes.
- Find routes and connections, with a standby estimate for each flight.
- Ask the group about loads, and share what you see on your airline's employee travel site.

Waypoint never signs in to your airline's systems. It only opens your employee travel site for you and copies the flight number, so checking loads and listing stay with your airline.`,
  { public: true, related: ['joining', 'getting-around'] }),

  A('joining', 'start', 'Joining and signing in', 'sign in sign up join account invite code email code login password join tour intro welcome', `
Waypoint is invite-only. To make an account you need a one-time **invite code** from the admin (8 letters, like ABCD-EFGH, good for 30 days). An invite link fills the code in for you.

- Sign up with a **personal email** (Gmail, iCloud, Outlook…), so you keep your account if you change jobs. Work email addresses can't be used to sign in.
- Each time you sign in, Waypoint emails you a 6-digit code. It works for 15 minutes. No passwords.
- On the website you can also turn on **Face ID / Touch ID** sign-in (Settings → Your account).

In the **iPhone app**, the first screens are a short tour: swipe through it or tap **Skip**. To join, tap **I have an invite code**: the app checks the code first, then asks your name and personal email and sends your 6-digit code. Already a member? Tap **Sign in** (or **I already have an account** on any page of the tour).

Didn't get a code? Check spam or junk, wait a minute, then tap Send code again.`,
  { public: true, related: ['face-id', 'change-email', 'contact-support'] }),

  A('getting-around', 'start', 'Finding your way around', 'tabs navigation menu layout where is bottom bar profile', `
The bar at the bottom has five tabs:

- **Home**: your trips, with live status for each flight.
- **Routes**: find flights and connections, places you can fly nonstop, shared loads and non-rev cost estimates.
- **Flights**: look up any flight, airport departures and arrivals boards, and My flights (your logbook).
- **Map**: places you've been, plus Explore for trip ideas.
- **Requests**: ask the group for loads and share loads you saw.

At the top: your **profile picture** (appearance, home airport, all settings, help), **Ask Waypoint** (the chat bubble) and the **bell** (your notifications).

From 24 hours before your next flight until it lands, a small bar above the tabs shows that flight with a countdown: tap it to open the flight. While you scroll down a page, the tabs step out of the way, and they come back when you scroll up.`,
  { related: ['what-is-waypoint', 'bell', 'ask-waypoint'] }),

  A('home-screen', 'start', 'Add Waypoint to your Home Screen (iPhone website)', 'home screen install app icon pwa safari add to home web app', `
On iPhone, Waypoint works best from its own Home Screen icon: it opens full screen, and it can send you notifications (iPhone only allows website notifications from the Home Screen).

In Safari (iOS 26 and later):
- Tap the **menu** button in the address bar, then **Share**.
- Tap **Add to Home Screen** (under View More if you don't see it), keep **Open as Web App** on, then **Add**.

Then open Waypoint from the new icon. You can see these steps again in Settings → Add to Home Screen → **Show me how**. The iPhone app is another option: see "The iPhone app".`,
  { web: true, go: [['Show me how', '/?tab=settings']], related: ['phone-alerts', 'iphone-app'] }),

  A('offline', 'start', 'Using Waypoint with a weak signal', 'offline no signal airplane mode saved copy cache wifi', `
Waypoint keeps a copy of what you've looked at on your phone. With no signal it opens from that copy and says so at the top.

- Flights and searches you've opened show their saved copy at once ("Saved 5 min ago · updating…"), then the fresh one when it arrives.
- Your trips, My flights and My map are kept on the phone and synced to your account when you're back online.
- The iPhone app opens straight to your trips with no signal too, and says when they may be out of date.`,
  { related: ['lookup-limits', 'live-status'] }),

  /* ---------- home ---------- */
  A('trips-backups', 'home', 'Trips, first choices and backups', 'trip plan backup first choice option plan b reorder move up remove delete', `
A trip is one travel day from one place to another. Each trip holds **options**: your first choice and any backups (other flights, or connections, that get you there).

- Add another flight for the same day and route and it becomes a backup on that trip.
- Each flight shows when it leaves and your standby chances on the right: the seats you saw, the loads someone shared, or Waypoint's guess (see "The row of seats").
- **Tap a flight** for a quick look: gate, boarding time, your chances, **Check loads** and **Flight details**.
- **Press and hold a flight** to make it the first choice, move it up or down, open its details, say **I flew this**, or **Remove** it.
- Under each trip: **Check loads** (your employee travel site, with the flight number copied), **Details** (the flight's screen) and **•••**: Share with family, Save as PDF, Estimate non-rev cost, the checklist and companions, Update every flight now, and removing flights or the whole trip. On the website, Hotel & car and phone alerts are in **•••** too; in the iPhone app, Hotel & car is a card under the trip.

Trips further ahead fold into one line: tap one to open it. Flights leave Home by themselves 2 hours after they land. Tap **I flew this** first to keep them in My flights.`,
  { go: [['Open Home', '/?tab=plan']], related: ['add-flight', 'plan-b', 'move-options', 'my-flights'] }),

  A('add-flight', 'home', 'Adding a flight to your trips', 'add flight plus new trip quick add save home trips', `
There are a few ways:

- On Home, tap **Add flight**. On the website you type the flight number and the date there; in the iPhone app it opens Flights.
- Look a flight up in **Flights** and tap **Add to trips**. It says "In your trips" once it's there.
- In **Routes**, tap **+** on a result to add the whole trip (all its flights) as one option. In the iPhone app the + turns into a tick once it's on Home.
- Ask Waypoint, for example "next flights ATL to LAX after 5pm", then add one from the answer.

The first flight you add for a day becomes the first choice; later ones become backups.`,
  { go: [['Open Home', '/?tab=plan']], related: ['trips-backups', 'flight-lookup', 'routes-search'] }),

  A('live-status', 'home', 'Live status on Home', 'live status delay update refresh gate times red green late early leaves in countdown pull down gate changed was moved board clock local time voiceover', `
Flights around today update by themselves while Home is open: from 6 hours before departure until 2 hours after landing, about every 5 minutes, and right away when you come back to Waypoint.

- Times in **red** are later than planned; **green** means on time or early. The planned time shows crossed out underneath.
- Cards show the gate, "Leaves in 42m", and after take-off the arrival gate and bag belt when they're known.
- When a gate changes, the new gate shows **was B12** next to it with the old gate crossed out. Your phone remembers gates for two days. In the iPhone app, a gate that changes while you're looking at it also gives three quick taps, like a departures board flipping.
- **Pull down** at the top of Home to check the flights around now straight away, or use More → **Update every flight now** on a trip.

The black board at the top of Home says what to do next for your trip (see "Your standby day on Home"). In its top corner, a small clock shows the local time at the airport you leave from (once you're in the air, where you land), like the clock on an airport's departures board. It's left out when the line is too full, for example on a small phone.

With VoiceOver, the board reads as one piece: the flight, the cities, what comes next, the gate and the times.`,
  { related: ['travel-day', 'status-words', 'why-late', 'phone-alerts', 'time-difference'] }),

  A('plan-b', 'home', 'The Plan B box', 'plan b cancelled delay missed connection backup alternative', `
When something goes wrong with a first choice, a Plan B box appears on the trip: the flight is cancelled, it's 30 or more minutes late, a connection would be missed, or it's short of seats. When you or someone in the group saw the loads, those numbers decide; when nobody has, a Heavy estimate does.

Tap it to see backups to your final airport, then add one to the trip.`,
  { related: ['trips-backups', 'estimates'] }),

  A('travel-day', 'home', 'Your standby day on Home', 'travel day today board now next what to do boards boarding doors close countdown gate got on didn\'t get on plan b late cancelled backup this week later recently flown', `
The black board at the top of Home follows your trip and says what comes next, with the gate, the times and your backup underneath.

- **Days ahead**: your chances so far, and when to check loads.
- **The day you fly**: when to **be there by**.
- **Close to the flight**: **Boards in 35 min**, then **Doors close in 18 min**. Stay near the gate: standby names are called last.
- **Late or cancelled**: the new time, why it's late, and whether a backup now leaves first.
- **It has left**: **Did you get on?** Tap **Got on** and the board follows your flight to its gate and bag belt. Tap **Didn't get on** and it goes straight to your next plan.
- **No plans left**: the next flight that isn't in your trip yet. Tap **Add as Plan C** (or the next letter), or **Other flights** to see more.

Tapped the wrong one? Press and hold the flight in your trip and choose **Undo**. These taps stay on your phone.

Boarding times are estimates: 30 to 50 minutes before departure, depending on the size of the plane, and doors close about 15 minutes before. Airlines don't publish them.

In the iPhone app you can also tap a gate or a flight number on a flight's screen to copy it. The app groups your trips into **This week** and **Later**, and trips you've flown fold under **Recently flown** until they leave Home.`,
  { go: [['Open Home', '/?tab=plan']], related: ['chances-today', 'airport-time', 'why-late', 'backup-alerts'] }),

  A('chances-today', 'home', 'Every chance left today', 'chances left today line day drag handle slider how many flights left last flight tonight miss later', `
On the day you fly, a line under Home's board shows every nonstop your airline still has to where you're going. Your own plans carry their letters (A, B, C); the other flights are dots.

- **Drag the round handle** to a later time to see what's left if you get to the gate then. Everything behind it is gone.
- **Tap a flight** on the line to open it.
- Below it you read how many chances are left and which one is the last. When only one is left, it says when the first flight leaves tomorrow.

The flights come from the airline's schedule. They're looked up once and kept for a few hours. Connections only count when they're in your trip: search **Routes** for more ways to get there.

The line steps aside once you're on a flight or on your way.`,
  { go: [['Open Home', '/?tab=plan']], related: ['travel-day', 'trips-backups', 'routes-search'] }),

  A('airport-time', 'home', 'When to be at the airport, and when to leave', 'when to be at the airport be there by leave by drive traffic apple maps time to leave home car location early hours before', `
On the day you fly, Home's board says when to be at the airport: **2 hours** before your flight leaves, **3** when you're going abroad. To change it, open Settings → Defaults on the website, or Settings → Travel in the iPhone app, and choose **Be at the airport**. It's saved with your account.

**When to leave (iPhone app).** Tap **When should I leave?** on the board, or turn on **Tell me when to leave** in Settings → Travel. iPhone asks if Waypoint may use your location. Apple Maps then works out the drive, and the board says **Leave by 4:05 PM**.

- The drive follows the traffic while Home is open.
- With phone alerts on, you get one notification 15 minutes before it's time.
- Your location only goes to Apple Maps, for the drive. Waypoint doesn't keep it and doesn't send it to its server.

You can turn it off again in the same place.`,
  { go: [['Open Settings', '/?tab=settings']], related: ['travel-day', 'privacy', 'settings-overview'] }),

  A('at-the-airport', 'home', 'At the airport: keep the gate on screen', 'at the airport gate screen stays on awake keep on screen big countdown backup waiting', `
Within 3 hours of your flight, Home's board has **At the airport? Keep this on screen**. It opens one large screen to leave open while you wait:

- The gate in big letters (it flips when it changes, and says what it was).
- What to do now: boards in, doors close in, leaves in, with the time and status.
- The seats you saw, and **If you don't get on**: your next plan with its time and gate.
- **Check loads**, **Got on** and **Didn't get on**. After **Didn't get on** it moves on to your next plan by itself.

Your screen stays on while it's open and you're waiting; once the flight has left, it can sleep again. It closes by itself when nothing is left to wait for today.`,
  { go: [['Open Home', '/?tab=plan']], related: ['travel-day', 'chances-today', 'check-loads'] }),

  A('landed', 'home', 'After you land (iPhone app)', 'landed land arrived welcome home local time weather bags belt baggage touchdown', `
For an hour after your flight lands, Home in the iPhone app shows a welcome card: **Welcome home**, or **Welcome to** the city you flew to.

- The local time there.
- The weather where you landed.
- Your bag belt, or the arrival gate when no belt is posted yet.

Tap **✕** to close it. It follows the flight you marked **Got on**, or your first choice. When a flight on Home lands, the phone also gives a soft double tap: main wheels, then nose wheel.`,
  { go: [['Open Home', '/?tab=plan']], related: ['travel-day', 'live-status'] }),

  A('undo', 'home', 'Undo after removing something', 'undo remove delete removed back restore mistake trip flight option', `
Removing a trip, a plan or a flight still asks first. Once it's gone, **Undo** shows at the bottom of the screen for a few seconds: tap it to put it back as it was, in the same place. With VoiceOver on, it waits longer.`,
  { related: ['trips-backups', 'move-options'] }),

  A('move-options', 'home', 'Moving and removing flights (iPhone app)', 'swipe left right remove delete plan a first choice reorder move drag hold arrows', `
In the iPhone app, each flight in a trip is a row you can move:

- **Swipe right** on a backup to make it **Plan A** (your first choice).
- **Swipe left** to **Remove** it. Waypoint always asks first.
- **Press and hold**, then drag a row up or down to make it Plan A, B or C. Hold and let go without moving for the flight's menu.
- Tap the trip's cities (for example "Atlanta to Los Angeles") to see every plan in full, with up and down arrows.

On the website, press and hold a flight card (or tap **•••**) for the same choices.`,
  { go: [['Open Home', '/?tab=plan']], related: ['trips-backups', 'travel-day'] }),

  A('tonight', 'home', 'If tonight doesn\'t work out (iPhone app)', 'overnight tomorrow stuck stranded last flight hotel airport tonight plan c misconnect', `
On a travel day, after 3 PM, when your trip's last flights are leaving soon, Home in the iPhone app shows **If tonight doesn't work out**:

- Tomorrow's first flights on the same route, with their standby estimates. Tap **Add as Plan C** (or the next letter) to keep one as a backup on this trip.
- **Hotels near the airport tonight**, which opens a hotel search for that airport.

Nothing is booked or added until you tap.`,
  { related: ['plan-b', 'hotel-car', 'move-options'] }),

  A('get-home', 'home', 'Get me home (iPhone app)', 'get me home return back home flight back stranded away', `
After you land somewhere that isn't your home airport, the third button under Home's board in the iPhone app changes to **Get me home**. It opens Routes from where you are to your home airport, with the best standby chances first and up to one stop.

It shows for 4 days after you land, unless your next flight on Home already leaves from there. Set your home airport in Settings.`,
  { related: ['routes-search', 'estimates', 'commutes'] }),

  A('commutes', 'home', 'Commutes (iPhone app)', 'commute commuter route often regular base work days crash pad', `
Fly the same route again and again, for example to work? Save it as a **commute** in the iPhone app:

- In **Routes**, search the route, then scroll to the end of the results and tap **Save … as a commute**.
- Or open **Settings → Commutes → Add a commute**.

Pick the days you fly it and, if you like, a **Leaving after** time. Home then shows the next nonstop flights for your next commute day, each with its standby estimate. Tap **Every flight** to see them all in Routes.

Commutes don't add anything to your trips. They're saved on your account (up to 6).`,
  { related: ['get-home', 'routes-search', 'estimates'] }),

  A('packing', 'home', 'Packing tips and carry-on (iPhone app)', 'packing pack weather coat umbrella sunscreen carry on checked bag luggage connection', `
In the iPhone app, a trip's **••• → Checklist, companions and alerts** has **Pack for it**: the forecast where you land, plus tips such as a warm coat, a light layer, sunscreen or an umbrella. Tap **Add** to put one on the trip's checklist.

For trips in the next 3 days, Home may also suggest **carry-on only**: when you have backups (a checked bag goes on one flight, and you might get on another), or when a connection is under an hour. Tap **Got it** to hide it.`,
  { related: ['checklist', 'trips-backups'] }),

  A('family-link', 'home', 'Sharing a trip with family', 'share family link send trip read only follow', `
On a trip, tap **••• → Share with family** to send a family link. Anyone with the link can follow that trip (flights, live status, gates, and the hotel or car you chose) without signing in. They can't change anything.

The link stays up to date when you change the trip. It also has **Save as PDF**.`,
  { related: ['trip-pdf', 'companions'] }),

  A('companions', 'home', 'Travel companions', 'companion travel together partner friend got on didnt get on notify', `
Traveling with someone who also uses Waypoint? On the trip, open **••• → Checklist and travel companions** (in the iPhone app: **Checklist, companions and alerts**) and add them by their Waypoint email. They get the trip in their bell and can add it to their Home.

During the trip, either of you can tap **Got on** or **Didn't get on**, and the other one gets a notification.`,
  { related: ['family-link', 'checklist'] }),

  A('checklist', 'home', 'Trip checklist', 'checklist packing passport reminder calendar to do', `
Each trip has a checklist under **••• → Checklist and travel companions** (in the iPhone app: **Checklist, companions and alerts**): the usual things to sort out before a standby trip, plus your own items. Ticked items stay ticked on all your devices.

You can also add a calendar reminder from there.`,
  { related: ['companions'] }),

  A('hotel-car', 'home', 'Hotel, rental car and paid flights', 'hotel car rental stay expedia booking paid ticket backup price', `
Plan where you'll stay, a rental car, or a paid ticket in case standby doesn't work out: in the iPhone app use the **Hotel & car** card under the trip; on the website, the trip's **••• → Hotel & car**.

- Search links open Expedia, Google Hotels, Kayak or Google Flights with your trip's place and dates filled in.
- Found one you like? **Save an option** with its link, total price, dates and notes. On the website you type or paste these; the iPhone app can save them from the page itself.
- Mark one **Chosen** or **Booked** (with the booking reference and free-cancellation date).

Waypoint doesn't book or cancel anything: do that on the booking site.`,
  { related: ['trip-pdf', 'live-price'] }),

  A('trip-pdf', 'home', 'Saving a trip as a PDF', 'pdf print save document itinerary paper', `
On a trip, tap **••• → Save as PDF**. You get a clean printout with every option's flights, times and gates as last seen, connections, your hotel and car, and the checklist.

On iPhone, choose **Save to Files** or share it from the print screen. The family link has the same button.`,
  { related: ['family-link', 'hotel-car'] }),

  /* ---------- flights ---------- */
  A('flight-lookup', 'flights', 'Looking up a flight', 'flight number lookup status search find flight details gate terminal', `
In **Flights**, type the flight number, like DL1234 (the number alone uses your usual airline), pick the day and tap the arrow. Flights you looked up today stay in a list under the box, so they're one tap away.

The flight screen shows the status, times (planned and expected), terminals, gates, bag belt, the route on a map with the plane, the aircraft and its seats, weather, flight time, a standby estimate, Priority Pass lounges and "Where's my plane" when it's known.

The main buttons: **Check loads** (opens your employee travel site and copies the flight number) and **Add to trips**. Then **Alert me**, **Remind me**, **Seat map** and **Ask others**; in the iPhone app also **Lock Screen**, with the rest under **More**.`,
  { go: [['Open Flights', '/?tab=flight']], related: ['status-words', 'check-loads', 'seat-map'] }),

  A('status-words', 'flights', 'What the status words and colors mean', 'status scheduled on time delayed departed in the air landed arrived cancelled diverted colors red-eye redeye overnight moon next day +1', `
- **Scheduled**: no live information yet.
- **On time**: live information says it's leaving as planned.
- **Delayed 25 min**: leaving later than planned.
- **Departed**: left the gate in the last few minutes.
- **In the air**: flying (it may say "12m early" when it's landing early).
- **Landed**, then **Arrived** about 10 minutes later.
- **Cancelled** or **Diverted**.

Live times are red when later than planned and green when on time or early.

A small moon marks a flight that flies through the night: **Red-eye** when it leaves late in the evening (9 PM to 3 AM) and lands in the morning, **Overnight** for a longer one that leaves earlier, like an evening flight to Europe. **+1** after a time means it lands the next day.`,
  { related: ['live-status', 'flight-time'] }),

  A('why-late', 'flights', 'Why a flight is late, and plane changes', 'why late delay reason incoming plane inbound weather faa ground stop holding aircraft change swap smaller bigger plane seats', `
When Waypoint can tell why a flight is late, it says so on Home, on the flight's screen and in the alert:

- **Its plane is still coming from Boston and lands at 7:05 PM.** The plane that flies yours is late itself.
- **The FAA is holding flights to New York until 6:30 PM because of thunderstorms.** From the FAA's public list of airport delays, so for airports in the US.
- **There are low clouds in Atlanta right now.** From the airport's own weather report.

Sometimes it says **A delay is likely** before the airline changes the time: the plane can't be there in time, or the airport is holding flights. When no reason shows, Waypoint doesn't know it. It never makes one up.

**A smaller plane now: about 132 seats instead of 180.** The airline changed the plane, so there may be fewer seats for standby. Check loads again when you see it. The numbers are the usual seats on each type of plane.`,
  { related: ['status-words', 'travel-day', 'backup-alerts', 'check-loads'] }),

  A('time-difference', 'flights', 'Time differences, day and night', 'time difference time zone hours ahead behind local time jet lag lands day before date line sun moon sunrise sunset daylight dark night map shade', `
When you fly to another time zone, the flight screen says so under the route, and so does the dark card that opens when you tap a flight on Home:

- **Los Angeles is 3 hours behind**, or **Paris is 6 hours ahead**.
- **Lands Wed 8:05 AM** when it lands on a later day.
- **You land the day before you left** when you cross the date line going east, for example Tokyo to Honolulu.

Nothing shows when you land the same day in the same time zone.

A small sun, sunrise, sunset or moon by the landing time on the flight screen tells you whether it will be light or dark where you land. On the flight's map, a soft shade shows where on earth it's night: at take-off before the flight leaves, right now while it flies, and at landing once it's down.`,
  { go: [['Open Flights', '/?tab=flight']], related: ['flight-lookup', 'status-words', 'live-status'] }),

  A('boards', 'flights', 'Departures and arrivals boards', 'departures arrivals board airport list flights leaving gate', `
In **Flights**, switch to **Departures** or **Arrivals**, then choose the airport, the airline (or any) and the day.

Each row shows the time (red or green when it changed), the status, terminal and gate, and a standby estimate. On today's board, flights that left a while ago fold under **Show earlier flights**. Tap a row to open the flight.`,
  { go: [['Open Flights', '/?tab=flight']], related: ['flight-lookup', 'estimates'] }),

  A('flight-time', 'flights', 'Flight time: wheels up to wheels down', 'flight time duration air time wheels up taxi actual planned', `
On the flight screen, **Flight time** compares:

- **Scheduled**: gate to gate, from the timetable.
- **Planned in the air**: take-off to landing.
- **Expected now**: while the flight hasn't landed.
- **Actual**: wheels up to wheels down once it's done (or gate to gate when that's all that's known).

The timetable includes taxiing, so it's usually longer than the time in the air.`,
  { related: ['status-words'] }),

  A('seat-map', 'flights', 'Seat maps', 'seat map seats open seats cabin', `
**Seat map** opens the airline's own site for a future flight (Delta's flight search, which has a Seats link on each flight; Google Flights for other airlines).

Open seats on a seat map are not loads: seats can be blocked, held or not yet assigned. Use your employee travel site for real loads.`,
  { related: ['check-loads', 'shared-loads'] }),

  A('live-price', 'flights', 'Ticket prices and ticket price alerts', 'price fare cost ticket google flights cheap alert drop watch watches paid', `
Tap **Check ticket price** on a route result or a flight (in the app: **More → Check the ticket price**) to see what a regular paid ticket costs today on Google Flights for that flight. This is not your non-rev cost (see Non-rev cost estimates). It also shows the cheapest option that day, and whether prices are low or high.

Thinking of buying a ticket if standby looks bad? Under a price, **Alert me if it drops** watches it for you: Waypoint checks it about once a day and sends you a notification when it drops by $10 or more. You can watch up to 5 at a time; each one ends after its flight's day. See or stop them in **Settings → Notifications → Ticket price alerts**.`,
  { related: ['hotel-car', 'cost-estimates'] }),

  /* ---------- routes ---------- */
  A('routes-search', 'routes', 'Finding routes and connections', 'routes search connection nonstop stops itinerary from to round trip leaving after arriving by nearby', `
In **Routes**, enter From and To, the date, and how many stops you'll accept (**Nonstop**, **1**, **2** or **3+**), then **Search flights**.

- **More options** has **Round trip** (adds the way back), **nearby airports** (also searches airports close to where you're going), **Leaving after**, **Arriving by** (a date and time, since overnight flights land the next day), the airline and the order of the results.
- Each result is one line: when it leaves and lands, its flights, your chances, and how many more leave after it that day. **Best chance** marks the one to try first.
- **Tap a line** for the rest: the plane, each flight and connection, a ticket price when there is one, **Check loads** and the flight's own screen. Tap **+** to add it to your trips.
- After a search the form folds to one line ("ATL to LAX"): tap **Edit** to change it.
- Your last searches are listed under **Recent**: tap one to search it again.

Connection settings (shortest connection, longest layover, mixing airlines) are in Settings → Connections.`,
  { go: [['Open Routes', '/?tab=routes']], related: ['anywhere', 'estimates', 'add-flight'] }),

  A('anywhere', 'routes', 'Where can I go?', 'anywhere destinations nonstop explore where can i go list', `
**Routes → Anywhere** lists the places you can fly nonstop from an airport on a day, ranked by the best standby estimate. Flights leaving within 45 minutes are skipped.

Tap a place to search that route.`,
  { go: [['Open Routes', '/?tab=routes']], related: ['routes-search', 'explore'] }),

  A('estimates', 'routes', 'Standby estimates (Light, Moderate, Heavy)', 'estimate odds chance light moderate heavy standby likely full', `
Standby estimates are educated guesses, not loads. They come from the day of the week, the season and holidays, the time of day, the size of the plane and how fares look.

- **Light** (one bar): a good chance.
- **Moderate** (two bars): possible; have backups.
- **Heavy** (three bars): likely full; plan around it.

The bars are striped because they're a guess. As soon as you type in what you saw, or someone shares loads, a row of real seats takes their place (see "The row of seats").

Want to know how well they work for you? After your flight leaves, Home's board asks **Did you get on?** You can also press and hold the flight in your trip and choose **Got on** or **Didn't get on**. Home's **Estimate check** then shows how often the estimates were right. Those taps stay on your phone.

In the iPhone app, **Got on** flips a boarding pass to CLEARED, and **Didn't get on** shows your next backup straight away: when it leaves, its gate, its standby estimate and **Check loads**.`,
  { related: ['seat-line', 'what-you-saw', 'check-loads', 'plan-b'] }),

  A('standby-chart', 'routes', 'How full the day looks (iPhone app)', 'chart graph standby chances over the day hour best time to fly best chance sort full', `
After a search in **Routes**, the iPhone app shows a small chart, **How full the day looks**, when there are at least 3 results at two or more different times: one column for each hour flights leave, showing that hour's best standby estimate. Shorter is better.

- Short green column: **Light** (a good chance).
- Middle amber column: **Moderate**.
- Tall red column: **Heavy** (likely full).

Touch a column to see its flights. In the list below it, **Best chance** marks the one to try first. To list the best chances first, set **Sort by** to **Best chance**.

Like every estimate, the chart is a guess from the season, the day, the time and the plane, not loads.`,
  { go: [['Open Routes', '/?tab=routes']], related: ['estimates', 'routes-search'] }),

  A('cost-estimates', 'routes', 'Non-rev cost estimates', 'cost taxes fees zed price how much non rev charge', `
**Routes → Non-rev cost** estimates what a standby trip on your employee pass costs (taxes and fees, not a ticket price):

- On Delta, non-rev travel only pays taxes on flights coming back into the US (US arrival fees plus what the airport you leave from adds).
- On other airlines it uses ZED fares: a price by distance at the Low, Medium or High level, plus taxes.

It works for one way, round trip or several flights. All amounts are US dollar estimates. **Know the real price?** On a Delta flight into the US you can enter what you really paid, and Waypoint uses it for everyone's estimates from that airport.`,
  { go: [['Open Routes', '/?tab=routes']], related: ['live-price'] }),

  /* ---------- loads ---------- */
  A('seat-line', 'loads', 'The row of seats: will I get on?', 'seats row line chance good tight unlikely spare short ahead of you colors stripes guess pale old numbers get on', `
On Home and on a flight's screen, Waypoint draws your chances as a row of seats:

- **Gray** seats go to the people ahead of you.
- **Blue** seats are yours, one for each of you.
- **Outlined** seats are left over.
- **Red dashed** seats past the line are people without a seat, starting from the back of the list.

The words say the same: **Good chance**, **Tight** or **Unlikely**, and how many seats are to spare or short.

Where the numbers come from, best first:

- What **you** typed in after checking your employee travel site.
- What someone in the group **shared**, when that's more than an hour newer than yours.
- If nobody has looked, **striped bars**: Waypoint's guess (Light, Moderate or Heavy), not real numbers.

Numbers get old quickly, more so on the day you fly. The row says how old they are ("4 min ago") and turns pale, and **Check loads** turns blue when it's time to look again. When you get on, tap **Got on**: your seats turn green and stay with the trip.`,
  { go: [['Open Home', '/?tab=plan']], related: ['what-you-saw', 'two-sites', 'estimates', 'shared-loads'] }),

  A('what-you-saw', 'loads', '"What did you see?"', 'what did you see enter numbers open seats people ahead of you how many private only me save clear loads type', `
After you tap **Check loads** and come back to Waypoint, it asks once what you saw:

- **Open seats**: the main number for the flight. It can be below zero when more tickets were sold than there are seats.
- **People ahead of you**: how many are above you on the standby list.
- **How many you are**: everyone in your group who needs a seat.

Tap **Save** and every screen uses your numbers instead of the guess. The next time, the question opens with your last numbers filled in, so you only change what moved. Tap **Not now** if you didn't look.

You can also open it yourself: on the flight's screen, tap **Enter what you saw** (or **Change what you saw**).

**Only you can see these numbers.** They follow your account to your other devices, they're never shared with the group, and they're deleted the day after the flight. To help others too, use **Share yours** on the flight's screen.`,
  { related: ['seat-line', 'check-loads', 'share-loads', 'two-sites'] }),

  A('two-sites', 'loads', 'Why two sites show different numbers', 'different numbers seats app employee travel site disagree wrong minus negative oversold confirmed open seats which one trust standby list', `
Look at the same flight in two places and one may say 12 open seats, the other -3. Both can be right, because they count different things.

- **A seat map, or the airline's own app**, shows seats nobody has picked yet. People who bought a ticket but haven't picked a seat still get one, so fewer seats are really free.
- **The main number on your employee travel site** counts everyone with a ticket, whether they picked a seat or not. That's why it can go below zero. Use this one.
- **The standby list** in an app can mix employees with paying passengers waiting for a seat. What counts is how many are ahead of you.

The numbers also move:

- More than a day ahead they change a lot, so don't decide on them yet.
- Some people only list once they're at the airport, so the list often grows in the last hours.
- A few people with tickets don't show up, so a flight that looks slightly oversold can still have room.

So look the day before, again about 3 hours before, and once more just before boarding. Waypoint reminds you each time (see "Backup alerts and reminders").`,
  { related: ['check-loads', 'what-you-saw', 'seat-line', 'backup-alerts'] }),

  A('shared-loads', 'loads', 'Shared loads', 'loads shared seats open standby list chance colors green yellow red', `
Shared loads are numbers people typed in from their airline's employee travel site: open seats in each cabin and how many people are listed for standby. Waypoint never reads them from the airline itself.

- **Green** means plenty of room (5 or more seats after the standby list), **yellow** is tight, **red** is oversold.
- See them on a flight's screen, or in **Routes → Shared loads**, sorted by best chance.
- Requests and loads are deleted the day after the flight.`,
  { go: [['Shared loads', '/?tab=routes']], related: ['ask-loads', 'share-loads', 'estimates'] }),

  A('ask-loads', 'loads', 'Asking the group for loads', 'ask request loads question flight group help', `
In **Requests**, tap **Ask for loads on a flight**, then find the flight by its number or a nonstop route. You can also tap **Ask others** on a flight.

When someone answers, you get a notification and the answer shows on the request with a chance color. You can have up to 10 open requests. You can delete your request while nobody has answered it yet.`,
  { go: [['Open Requests', '/?tab=requests']], related: ['share-loads', 'request-notifications'] }),

  A('share-loads', 'loads', 'Sharing loads you saw', 'share loads answer request help others numbers seats', `
Checked a flight on your employee travel site? Share it so others can see:

- Answer someone's request in **Requests**, or
- On a flight's screen, tap **Share yours** (**Share loads** in the iPhone app).

Type what you see (each cabin's open seats and the standby list); leave a box empty if it isn't shown. You can delete your own answers.`,
  { go: [['Open Requests', '/?tab=requests']], related: ['ask-loads', 'what-you-saw'] }),

  A('check-loads', 'loads', 'Checking loads on your employee travel site', 'check loads employee travel site staff travel listing open site copy flight number', `
**Check loads** copies the flight number and opens your airline's employee travel site, where you can see loads and list. Search the route and date there, and paste the flight number if it asks for one. When you come back, Waypoint asks what you saw, so it can show your real chances.

Waypoint uses Delta's site unless you choose another: Settings → **Employee travel site** (useful if you work for another airline).`,
  { go: [['Settings', '/?tab=settings']], related: ['what-you-saw', 'two-sites', 'settings-overview'] }),

  A('listing', 'loads', 'I\'m listing on this flight', 'listing list count others travelers how many standby same flight im listing', `
On a flight you'll try standby on, tap **I'm listing on DL1234** (on the flight's screen, on the website or in the iPhone app). You then see how many other Waypoint travelers are listing on it too.

- Others see a **count only**, never who.
- Tap it again to stop. It goes away when the flight leaves.
- This isn't the airline's standby list: list on your employee travel site as usual.`,
  { related: ['check-loads', 'shared-loads'] }),

  A('request-notifications', 'loads', 'Notifications for requests', 'notify me requests answers new requests notifications off all', `
In **Requests**, **Notify me** chooses which notifications you get:

- **Off**: none.
- **Answers to mine**: when someone answers your requests.
- **Every request**: answers, plus every new request from the group.

Answers to your requests always show in the bell either way.`,
  { go: [['Open Requests', '/?tab=requests']], related: ['bell', 'phone-alerts'] }),

  /* ---------- alerts ---------- */
  A('phone-alerts', 'alerts', 'Notifications for your flights', 'alerts notifications delay gate change cancellation push connection tight quiet hours silent sound mute night choose which kinds turn off', `
Every flight on Home gets alerts by itself: delays (with the reason, when Waypoint knows it), gate changes, cancellations, a change to a smaller or bigger plane, and connections that get tight or will be missed.

- **iPhone app**: allow notifications when the app asks (profile picture → Notifications).
- **Website on iPhone**: open Waypoint from its Home Screen icon and allow notifications when asked (iPhone only allows them there).
- For a flight that isn't on Home, open it and tap **Alert me**.

**Choose what you hear about** in **profile picture → Notifications** in the iPhone app, or **Settings → Notifications** on the website: delays, gates and cancellations; when to switch to a backup; took off and landed; reminders to check loads; travel companions; ticket price drops; news from Waypoint. The choice is saved on your account, so it counts on every device. What you switch off still goes in the bell, already read.

**Quiet hours** (same place): notifications arrive without a sound between the times you pick, by your phone's clock. A cancelled flight, news about a flight that leaves within 4 hours, and the last call to check loads still ring. Took off and landed never make a sound.

To stop them for every flight, turn off **Alerts for every flight on Home** there. Waypoint checks each flight every 30 minutes until 3 hours before departure, then every 10 minutes.`,
  { related: ['backup-alerts', 'why-late', 'notification-trouble', 'bell'] }),

  A('backup-alerts', 'alerts', 'Backup alerts and reminders', 'switch plan b backup alert last call check loads look again reminder day before 3 hours 45 minutes cancelled late missed connection', `
Your trips also get these, as part of the notifications for your flights:

- **Switch to Plan B?**: when your first choice is cancelled, a connection will be missed, or it's so late that a backup now leaves first. The alert names the backup, when it leaves and the gate. It only comes before your first choice leaves.
- **Look again**: a reminder to check loads the day before your first choice leaves, about 3 hours before, and about 45 minutes before (the **last call**), with your backup. It says what you saw last time. If you looked a few minutes ago, the last call is skipped. Tapping it opens the flight; in the iPhone app it opens your employee travel site with the flight number copied.

Don't want these reminders? Turn them off in **Settings → Notifications** on the website, or **profile picture → Notifications** in the iPhone app.`,
  { related: ['phone-alerts', 'trips-backups', 'check-loads'] }),

  A('bell', 'alerts', 'The bell (your notifications)', 'bell inbox notifications unread badge clear red number app icon home screen count', `
The bell at the top keeps everything Waypoint sent you: flight alerts, answers to your requests, new requests (if you chose Notify me → Every request), price drops, replies from support and notices from the admin.

- A red number shows how many are new. Tap one to open what it's about.
- The same red number shows on Waypoint's icon on your Home Screen, in the iPhone app and on the website added to your Home Screen. To turn it off: in the iPhone app, profile picture → Notifications → **Number on the app icon**; on the website, Settings → Notifications.
- To delete one, tap ✕ (website) or press and hold it (iPhone app). **Clear all** and **Mark all as read** are at the top (in the iPhone app, under **•••**).
- Flight notifications clear 2 hours after the flight lands; others after 30 days.`,
  { related: ['phone-alerts', 'request-notifications'] }),

  A('notification-trouble', 'alerts', 'Not getting notifications?', 'notifications not working no alerts test focus do not disturb blocked permission', `
- **Website**: Settings → Notifications → **Send test notification** checks everything and sends one. On iPhone, Waypoint has to be opened from its Home Screen icon.
- **iPhone app**: profile picture → Notifications → **Send a test notification**.
- Check that a **Focus** or Do Not Disturb isn't hiding them.
- If you said no before: iPhone Settings → Notifications → Waypoint → Allow Notifications.

Still stuck? Contact support from Help.`,
  { go: [['Settings', '/?tab=settings']], related: ['phone-alerts', 'contact-support'] }),

  /* ---------- map ---------- */
  A('my-map', 'map', 'My map', 'map places visited countries pin travel map home airport farthest', `
**Map** shows the places you've been. Add an airport or city with **Add to map**, or import your travel history in **My flights**: the places you flew to are added for you.

- Your home airport is the gold dot, with lines to each place.
- The numbers at the top count your places and countries, and your farthest trip from home.
- Under **Your places**, each country's cities fit on one line; tap **+N more** to see the rest.
- In the iPhone app, tap a place to see it on the map, or press and hold it to remove it. On the website, tap it to remove it.`,
  { go: [['Open Map', '/?tab=map']], related: ['explore', 'my-flights'] }),

  A('explore', 'map', 'Explore trip ideas', 'explore trending cities countries ideas inspiration top cities', `
**Map → Explore** (in the iPhone app: the **•••** at the top of Map → **Explore trending places**) shows trending cities and countries: the travel guides people are reading most right now. A link below opens the most visited cities of 2025.

Open a place for photos and a short description, **Find flights** from your home airport, or **I've been here** to add it to your map.`,
  { go: [['Open Map', '/?tab=map']], related: ['my-map', 'trip-planner', 'anywhere'] }),

  A('my-flights', 'map', 'My flights (your logbook)', 'logbook flown flights history i flew this year in review aircraft tail miles', `
**Flights → My flights** keeps the flights you've taken.

- **Import your travel history** adds every flight from your employee travel site's download (or its printout saved as a PDF) at once, and puts the places you flew to on My map.
- Tap **I flew this** on a flight, or add one by hand.
- See them by **Places** (country and city), **Flights** (newest first) or **Aircraft** (each plane type and tail number).
- **Year** sums up your miles, hours, airports, countries, your longest flight and favorite plane, and can be shared as a picture.`,
  { go: [['Open My flights', '/?tab=flight&fmode=log']], related: ['import-history', 'my-map', 'trips-backups'] }),

  A('import-history', 'map', 'Import your travel history', 'import travel history download excel spreadsheet file csv pdf print printout past flights flown names pass riders logbook all my flights map places', `
Add every flight you've taken at once, from the travel history on your employee travel site.

- On your employee travel site, open your travel history and download it (the Excel file). Or print it and save it as a PDF: on iPhone, in the print screen tap the **Share** button, then **Save to Files**.
- In Waypoint, open **Flights → My flights**, tap **Import your travel history**, then **Choose the file**.
- Under **Whose flights?**, tick one or more names, or **Everyone**. Each name shows how many flights it has.
- Check the short list, then tap the button to add them.

Flights still to come are left out, and flights already in My flights aren't added twice. A flight two people took together counts once.

The places you flew to go on **My map** too, if they aren't on it yet. Your home airport isn't added, and neither are airports where you only changed planes (you flew in and on to somewhere else the same day). Imported your flights before this? Choose the file again: Waypoint offers to add just the places.

Changed your mind? Tap **Undo** right after: it takes out the flights and places it just added.

Your miles, places, planes and **Year** then count them. The file is read on your phone and isn't uploaded: Waypoint keeps only each flight's number, date and route, never names, pass rider or ticket numbers.

If Waypoint says the file was saved again as a spreadsheet, download it again and choose it without opening it first, or save it as CSV. A PDF needs real text in it: a photo or a scan of the page can't be read, so save the page as a PDF again from the travel site.`,
  { go: [['Open My flights', '/?tab=flight&fmode=log']], related: ['my-flights', 'my-map'] }),

  /* ---------- ask ---------- */
  A('ask-waypoint', 'ask', 'Ask Waypoint', 'ask waypoint chat assistant question help bubble talk', `
Tap the **chat bubble** at the top to ask questions in your own words, for example:

- "next flights ATL to LAX after 5pm" (add "1 stop" to include connections)
- "status of DL88"
- "loads on DL1234"
- "how do I add a backup?"

It remembers the last flight you talked about ("is that flight on time?"). Ask Waypoint looks things up with Waypoint's own data; only the trip planner can use AI.

In the iPhone app the chat opens over the page: close it with ✕ or by dragging it down.`,
  { related: ['trip-planner', 'flight-lookup'] }),

  A('trip-planner', 'ask', 'The trip planner', 'trip planner plan a trip vacation ideas itinerary sunny ai claude credits', `
Ask Waypoint can plan a trip: try "plan a trip somewhere sunny in March for 5 days under $1500". It asks only about what you didn't say (weather, crowds, budget, interests, when, how long), then suggests 3 places with a day-by-day plan.

- **Save itinerary** keeps it in Map → Saved trips (in the iPhone app: Map → **•••** → Saved trips); **Flights** searches from your home airport.
- When the admin has set it up, Claude (AI) writes the plans using your monthly credits (Settings → Claude credits). Otherwise, or when they run out, Waypoint uses its built-in travel guide.`,
  { related: ['ask-waypoint', 'explore'] }),

  /* ---------- account ---------- */
  A('settings-overview', 'account', 'Settings', 'settings preferences appearance dark mode light time format 24 hour home airport airline', `
Open Settings from your **profile picture → All settings**. At the top there's a search box and a short list (Appearance, Theme, Notifications, Travel preferences, Time format, Employee travel site, Help and Privacy): tap a row to jump to it. Further down:

- **Your account**: your name, sign-in email, Face ID sign-in (website) and your devices.
- **Appearance**: System, Light or Dark, the **theme** (Classic, Colorful, Midnight or Sand) and the 12- or 24-hour clock (also used in notifications).
- **Home airport** and **Usual airline**: filled in when you search, and saved on your account. With them, **Be at the airport**: how long before your flight Home tells you to be there.
- **Employee travel site**, **Notifications** (phone alerts and **Ticket price alerts**), **Claude credits** and **Connections** (how route searches build connections). The iPhone app also has **Commutes**.

In the iPhone app, **More settings** at the end opens the website's Settings for the rest, like changing your sign-in email.`,
  { go: [['Open Settings', '/?tab=settings']], related: ['themes', 'devices', 'check-loads'] }),

  A('themes', 'account', 'Themes: Classic, Colorful, Midnight and Sand', 'theme themes colorful colourful color colour icons midnight sand classic look palette tabs dock dark light', `
Waypoint comes in four themes. Pick one in **Settings → Appearance → Theme**, or in the menu under your **profile picture**:

- **Classic**: calm greys and one blue.
- **Colorful**: every Settings icon on its own colored tile (like your iPhone's Settings), each tab at the bottom in its own color, and colored icons on Home's shortcuts and the flight screen.
- **Midnight**: navy and cool blues.
- **Sand**: warm and soft, like paper.

Each theme has a light and a dark look, so it follows **System, Light or Dark** above it. Buttons stay blue, and on time, delayed and cancelled keep their colors in every theme, so they always mean the same thing.

The theme is kept on each phone or computer, like Appearance. In the iPhone app, changing it in the app or on the website's Settings inside the app changes both.`,
  { go: [['Choose a theme', '/?tab=settings']], related: ['settings-overview'] }),

  A('face-id', 'account', 'Face ID and Touch ID sign-in', 'face id touch id passkey biometric sign in faster', `
On the website you can sign in with a glance instead of an email code: Settings → Your account → **Turn on Face ID**. After that, use **Sign in with Face ID** on the sign-in screen.

Your face or fingerprint never leaves your device; Waypoint only keeps a key that's useless to anyone else. Email codes always keep working too.`,
  { related: ['joining', 'devices'] }),

  A('change-email', 'account', 'Changing your sign-in email', 'change email address new email sign in email', `
Settings → Your account → **Change sign-in email** (in the iPhone app: Settings → **More settings** → Your account). Type the new (personal) address, then the code sent to it. From then on, sign in with the new address.`,
  { related: ['joining'] }),

  A('devices', 'account', 'Your devices and signing out', 'devices sign out logout signed in phones lost phone', `
Settings → **Your devices** (on the website, under Your account) lists every phone and browser signed in to your account (up to 10). Sign out any one you don't use any more, or **Sign out all other devices**.

To sign out where you are: profile picture → **Sign out**.`,
  { related: ['settings-overview'] }),

  A('lookup-limits', 'account', 'Flight lookups and limits', 'limit lookups paused quota daily used up saved results', `
Live flight information costs Waypoint money, so there are limits:

- Each person has a number of **live lookups a day** (Settings shows how many are left and when they renew). After that, saved results still show until tomorrow.
- Waypoint also has a **monthly allowance** for everyone. If it runs out, live lookups pause until the 1st and a note at the top says so; backups like Google Flights may still answer.

Flights on Home, saved results and everything else keep working.`,
  { related: ['offline', 'live-status'] }),

  A('privacy', 'account', 'Your data and privacy', 'privacy data stored delete personal information security', `
- Your trips, My flights, My map and saved itineraries are kept with your account, so they're on all your devices.
- Shared loads and requests are deleted the day after the flight. Waypoint never keeps a history of loads.
- Your Got on / Didn't get on taps stay on your phone.
- Waypoint never signs in to your airline's systems; it only opens your employee travel site.
- The iPhone app uses your location only if you ask it when to leave for the airport. It goes to Apple Maps for the drive; Waypoint doesn't keep it or send it to its server.
- Feature counts (which features get used) and survey answers are kept without names.
- Messages to support and feedback include your name and email, so the admin can answer.

To delete your account, contact support.`,
  { public: true, related: ['contact-support', 'devices'] }),

  /* ---------- app ---------- */
  A('iphone-app', 'app', 'The iPhone app', 'iphone app native ios download live activity lock screen dynamic island', `
The Waypoint iPhone app uses the same account and the same trips as the website. On top of everything the website does, it has:

- **Live Activities**: tap **Lock Screen** on a flight to follow it on your Lock Screen and in the Dynamic Island.
- Native notifications, maps and haptics.
- Travel-day extras: **when to leave** for the airport, **commutes**, **Get me home**, a plan for the night if standby doesn't work out, and a chart of standby chances over the day in Routes.
- The **Apple Watch** app.
- A **Next flight** widget for your Home Screen and Lock Screen.
- An app icon that follows your Home Screen's look: dark when you choose Dark icons, and tinted with your colour when you choose Tinted.

Changes you make in one place show up in the other.`,
  { public: true, related: ['watch', 'live-activity', 'widget', 'travel-day', 'commutes'] }),

  A('widget', 'app', 'The Next flight widget (iPhone app)', 'widget home screen lock screen next flight countdown boarding gate add widget', `
The **Next flight** widget shows your next first choice in the colours of Home's black board: the flight, where it goes, when boarding should start, the gate and a countdown. Once a flight lands, the widget moves on to the next one by itself.

- **Home Screen**: touch and hold an empty spot, tap **Edit** → **Add Widget**, find **Waypoint** and pick the small or medium size.
- **Lock Screen**: touch and hold the Lock Screen, tap **Customize** → **Lock Screen**, tap the space under the clock and pick Waypoint.

Tap the widget to open that flight in the app. It updates whenever Home in the app has news, so open the app now and then on a travel day.

If it says this copy of Waypoint can't share flights with widgets yet, your copy of the app was installed in a way that keeps it from passing flights to its widgets. It will start working with a version of the app signed through Apple's developer program.`,
  { related: ['iphone-app', 'live-activity', 'watch'] }),

  A('live-activity', 'app', 'Live Activities on the Lock Screen', 'live activity lock screen dynamic island track follow flight', `
In the iPhone app your next flight goes on the Lock Screen and in the Dynamic Island **by itself**, from 3 hours before it leaves until it lands: when it boards, the gate, the seats you saw (or Waypoint's guess), the countdown and, in the air, height and speed.

- When you open Waypoint up to 2 days before, iPhone keeps it ready and shows it at that moment, even with Waypoint closed. Until Waypoint has looked the flight up, it says **Planned times**.
- Not in the middle of the night: if 3 hours before falls in your quiet hours, it shows up when they end (at the latest 90 minutes before).
- It shows once per flight: swipe it away and it doesn't come back. After **Didn't get on** it moves to your next plan.
- For any other flight: open it and tap **Lock Screen**. On the flight screen the button says when one is planned (**Starts 3:45 PM**); tapping it starts it now.
- If it says **As of 2:10 PM**, nothing newer has reached it: open Waypoint for the latest. It updates each time you open Waypoint and now and then in between.

Turn it off: profile picture → Notifications → **On the Lock Screen by itself**. If nothing appears at all: iPhone Settings → Waypoint → Live Activities.`,
  { related: ['iphone-app', 'watch'] }),

  A('siri', 'app', 'Siri, Shortcuts and Control Center (iPhone app)', 'siri will i get on shortcuts action button control center spotlight search voice ask', `
Ask Siri **"Will I get on with Waypoint?"**: it answers from your next flight: the seats you saw (or that someone shared), else Waypoint's guess, with the time and gate. Also **"Waypoint next flight"**.

- **Shortcuts**: the same questions, plus **Check loads** (opens your employee travel site with the flight number copied) and **Put my flight on the Lock Screen**. To ask with just "Will I get on?", make a shortcut with that name.
- **Control Center and the Action button**: add **Next flight** or **Check loads** (Control Center → edit → Add a Control → Waypoint; Settings → Action Button → Controls).
- **Search**: your coming flights show up when you search on your iPhone (swipe down on the Home Screen), for example "DL1234".

The answers come from what Waypoint last saw on Home, so open it now and then on a travel day. They aren't loads: those are only on your employee travel site.`,
  { related: ['iphone-app', 'live-activity', 'check-loads'] }),

  A('larger-text', 'app', 'Larger text and stronger contrast', 'text size larger bigger font accessibility contrast increase read easier voiceover', `
Waypoint follows your iPhone's settings:

- **Larger text**: iPhone Settings → Display & Brightness → Text Size (or Accessibility → Display & Text Size → Larger Text). Waypoint's text grows with it, up to about a third larger, so screens keep their shape.
- **Increase Contrast** (Accessibility → Display & Text Size): grey words get darker, and lines and card edges show.
- **VoiceOver** reads the board as one sentence, the day's chart hour by hour, and the line of today's chances lets you swipe up or down through them.

The website does the same in Safari.`,
  { related: ['themes', 'iphone-app'] }),

  A('watch', 'app', 'Apple Watch', 'apple watch watchos wrist smart stack', `
The Watch app shows your trips and the flights around now (status, times, gates, countdown, bag belt). It signs in through your iPhone: open the iPhone app once after signing in.

Live Activities also appear in the Watch's Smart Stack. Adding and removing flights happens on the phone.`,
  { related: ['iphone-app', 'live-activity'] }),

  /* ---------- help ---------- */
  A('contact-support', 'help', 'Contacting support', 'support contact help message admin question problem email reply', `
Need a hand? Open **Help → Contact support** and write your message. The admin answers right in Waypoint: you get a notification, and the conversation stays under Help → Contact support.

Not signed in? Use the contact form at the bottom of Waypoint's home page and include your email; the answer is emailed to you.`,
  { public: true, go: [['Contact support', '/?tab=help&support=new']], related: ['feedback-beta', 'notification-trouble'] }),

  A('feedback-beta', 'help', 'Feedback and the beta', 'feedback beta bug idea survey report problem suggestion', `
Waypoint is in beta, so your feedback shapes it. Send a quick note from your **profile picture → Send feedback** (or tap **BETA** at the top when it shows): something wrong, an idea, or something you like.

When the survey is open, a card on Home asks six quick questions. Answers are anonymous.

For questions that need an answer, use **Contact support** instead.`,
  { related: ['contact-support'] }),

  A('is-it-free', 'help', 'Does Waypoint cost anything?', 'free cost price subscription pay money', `
Waypoint is free during the beta. Some features use paid services behind the scenes (live flight data, Google Flights prices, the AI trip planner), which is why they have daily or monthly limits.`,
  { public: true, related: ['lookup-limits'] }),

  A('which-airlines', 'help', 'Which airlines does Waypoint work with?', 'airlines other airline united american southwest delta employees', `
Flight status, routes, boards and alerts work for flights on most airlines. Some standby features are tuned for Delta (for example cost estimates and the default employee travel site).

Work for another airline? Set your own **employee travel site** in Settings, and the Check loads buttons open it instead.`,
  { public: true, related: ['check-loads', 'cost-estimates'] }),
];

// Public ones only for the landing page (people who aren't signed in).
function list({ publicOnly = false } = {}) {
  const articles = publicOnly ? ARTICLES.filter(a => a.public) : ARTICLES;
  const used = new Set(articles.map(a => a.section));
  return {
    sections: SECTIONS.filter(([id]) => used.has(id)).map(([id, title]) => ({ id, title })),
    articles: articles.map(a => ({
      id: a.id, section: a.section, title: a.title, keywords: a.keywords, body: a.body,
      public: Boolean(a.public), web: Boolean(a.web), go: publicOnly ? [] : (a.go || []),
      related: (a.related || []).filter(r => articles.some(x => x.id === r)),
    })),
  };
}

module.exports = { list, ARTICLES, SECTIONS };
