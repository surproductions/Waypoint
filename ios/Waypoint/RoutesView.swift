import SwiftUI

/// Routes tab, native: from / to / date / stops → the same /api/search as the website (AirLabs routes checked
/// against the airline's dated schedule, or Google Flights when AirLabs is used up). Tap a result for the
/// flight; its round + adds the whole trip to your trips on Home (press and hold for the same and each flight).
/// The switch on top opens the other Routes views (Anywhere, Cost, Shared loads) right here, natively
/// (NativeModes.swift).
struct RoutesView: View {
    @EnvironmentObject private var app: AppState
    @AppStorage("wp.homeAirport") private var homeCode = ""
    @AppStorage("wp.routes.to") private var lastTo = ""
    @State private var from = ""
    @State private var to = ""
    @State private var date = Date()
    @State private var stops: Set<Int> = [0] // like the website's stop chips: 0, 1, 2, 3 (= 3+)
    @AppStorage("wp.homeAirline") private var homeAirline = ""
    @State private var airline = ""
    @State private var sort = "depart"
    @State private var nearbyOn = false
    @State private var destFilter = ""
    @State private var outs: [Itin] = [] // the outbound results, with nearby airports' ones added
    @State private var path: [FlightRef] = []
    @State private var reply: SearchReply?
    @State private var busy = false
    @State private var error: String?
    @State private var note: String?
    @State private var added = 0
    @State private var addFailed = 0
    /// Results already in your trips on Home (OptionSig "FLIGHT@DATE>…", read after each search and on coming back
    /// to Routes), and the ones being added right now.
    @State private var inTrips: Set<String> = []
    @State private var adding: Set<String> = []
    @State private var mode = "routes"
    @State private var costLegs: [[String: String]]?
    // The website's extra search options.
    @State private var roundTrip = false
    @State private var returnDate = Date().addingTimeInterval(86400)
    @State private var useAfter = false
    @State private var after = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var useArrive = false
    @State private var arriveBy = Date().addingTimeInterval(86400)
    @State private var back: SearchReply?
    @State private var moreOpen = false
    @State private var cityNames: [String: String] = [:]
    // The last search, for "Save as a commute".
    @State private var searchedFrom = ""
    @State private var searchedTo = ""
    @State private var commuteDraft: Commute?
    /// What the results below answer. The form then folds to one line ("ATL to LAX", "Tomorrow, nonstop", Edit), so the
    /// flights come first; it opens again on Edit, on an error, and when what it says no longer matches them.
    @State private var asked: Asked?
    @State private var editing = false
    private struct Asked: Equatable { let from, to, date: String; let roundTrip: Bool }
    private var folded: Bool {
        !editing && asked == Asked(from: clean(from), to: clean(to), date: Day.iso.string(from: date), roundTrip: roundTrip)
    }
    @ObservedObject private var commutes = Commutes.shared
    @FocusState private var focus: Field?
    enum Field { case from, to }
    private var homeCity: String { cityNames[homeCode.uppercased()] ?? "" }

    var body: some View {
        NavigationStack(path: $path) {
            HeroScreen {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Routes").font(.system(size: 30, weight: .semibold))
                        Text(homeCity.isEmpty ? "Find routes and connections" : "Every way from \(homeCity)").font(.subheadline).foregroundStyle(Theme.ink2)
                    }
                    Spacer()
                    AskButton()
                }
                .padding(.top, 8)
                .task(id: homeCode) {
                    let c = homeCode.uppercased()
                    if c.count == 3, cityNames[c] == nil, let a = await Airports.shared.get(c), !a.city.isEmpty { cityNames[c] = a.city }
                }
            } content: {
                VStack(alignment: .leading, spacing: 16) {
                    // Same switch as the website; every view opens right here, under it.
                    ModeSwitch(items: [("routes", "Routes"), ("anywhere", "Anywhere"), ("cost", "Non-rev cost"), ("loads", "Shared loads")],
                               selected: mode) { m in mode = m }
                    VStack(alignment: .leading, spacing: 16) {
                    switch mode {
                    case "anywhere":
                        AnywhereView { f, t, d in
                            from = f; to = t; date = d; stops = [0]; roundTrip = false
                            mode = "routes"
                            Task { await search() }
                        }
                    case "cost": CostView(request: costLegs)
                    case "loads": SharedLoadsView { path.append($0) }
                    default:
                        if folded { foldedForm.transition(.opacity) } else { form.transition(.opacity) }
                        recentList
                        if let note { Text(note).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4) }
                        if let error { Text(error).font(.subheadline).foregroundStyle(Theme.bad).padding(.horizontal, 4) }
                        results
                        backResults
                        if !outs.isEmpty { commuteRow }
                    }
                    }
                    // The page swaps at once while the white segment slides: no fade, no empty moment.
                    .swapIn()
                    .id(mode)
                }
            }
            .keyboardDone(mode == "routes" ? "Search" : nil) { Task { await search() } }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: FlightRef.self) { FlightDetailView(ref: $0) }
            .sensoryFeedback(.success, trigger: added)
            .sensoryFeedback(.error, trigger: addFailed)
            .onAppear {
                if from.isEmpty { from = homeCode }
                if to.isEmpty { to = lastTo }
                if airline.isEmpty && reply == nil { airline = homeAirline }
                takeRoute(app.openRoute)
                // Back from Home or a flight screen (trips may have been added or removed there): keep the ticks true.
                if !outs.isEmpty { Task { await loadInTrips() } }
            }
            .onChange(of: app.openRoute) { _, r in takeRoute(r) }
            // Follow Settings: a new home airport fills From, a new usual airline fills Airline.
            .onChange(of: homeCode) { _, c in if c.count == 3 { from = c.uppercased() } }
            .onChange(of: homeAirline) { _, a in airline = a.uppercased() }
            .onChange(of: app.costRequest) { _, r in takeCost(r) }
            .task { takeCost(app.costRequest) }
            .task { await commutes.load() }
            .sheet(item: $commuteDraft) { c in
                CommuteEditor(start: c, isNew: !commutes.list.contains { $0.id == c.id }) { await commutes.upsert($0) }
            }
        }
    }

    private func takeCost(_ r: [[String: String]]?) {
        guard let r, !r.isEmpty else { return }
        app.costRequest = nil
        costLegs = r; path = []
        mode = "cost"
    }

    /// A route handed over by Ask Waypoint ("Find flights"), Home ("Get me home", a commute, Plan B): fill it in and
    /// search. Optional keys: date (YYYY-MM-DD, today or later), stops (most stops, 0–3), sort (depart, duration,
    /// stops, chance).
    private func takeRoute(_ r: [String: String]?) {
        guard let r, let t = r["to"] else { return }
        app.openRoute = nil
        if let f = r["from"], f.count == 3 { from = f } else if from.isEmpty { from = homeCode }
        to = t; roundTrip = false; mode = "routes"; path = []
        let today = Calendar.current.startOfDay(for: Date())
        if let d = r["date"].flatMap({ Day.iso.date(from: $0) }), d >= today { date = d } else { date = Date() }
        stops = Set(0...max(0, min(3, Int(r["stops"] ?? "") ?? 0)))
        if let so = r["sort"], ["depart", "duration", "stops", "chance"].contains(so) { sort = so }
        Task { await search() }
    }

    // MARK: form

    private var dateField: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Date").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            WPDateBox(title: "Date", date: $date, style: .box)
        }
    }

    /// The same switch as everywhere else (sliding white segment), sized so "Nonstop" never squeezes "1", "2", "3+".
    private var stopsField: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Stops").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ModeSwitch(items: [("0", "Nonstop"), ("1", "1"), ("2", "2"), ("3", "3+")],
                       selected: String(stops.max() ?? 0), height: 44, fit: true) { v in
                withAnimation(.wpSnappy) { stops = Set(0...(Int(v) ?? 0)) }
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// After a search: one line that says what was asked. Tap it to change anything.
    private var foldedForm: some View {
        Button { withAnimation(.wpSpring) { editing = true } } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(clean(from)) to \(clean(to))").font(.system(size: 17, weight: .semibold))
                    Text(foldWords).font(.system(size: 14.5)).foregroundStyle(Theme.ink2).monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if busy { ProgressView() }
                else { Text("Edit").font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.accentColor) }
            }
            .padding(.horizontal, 16).padding(.vertical, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: .rect(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.cardLine))
            .shadow(color: Theme.shadow, radius: 8, y: 3)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(scale: 0.985))
        .disabled(busy)
        .accessibilityHint("Opens the search form")
    }

    /// "Tomorrow, nonstop, after 7:00 AM": what was asked beyond the route, the website's words.
    private var foldWords: String {
        let most = stops.max() ?? 0
        var w = [Day.label(Day.iso.string(from: date))]
        if roundTrip { w.append("back \(Self.dayWord(returnDate))") }
        w.append(most == 0 ? "nonstop" : "up to \(most == 3 ? "3+" : String(most)) stop\(most == 1 ? "" : "s")")
        if useAfter { w.append("after \(Clock.show(Self.hm.string(from: after)))") }
        if useArrive { w.append("there by \(Self.dayWord(arriveBy)), \(Clock.show(Self.hm.string(from: arriveBy)))") }
        if nearbyOn { w.append("airports nearby too") }
        if airline != homeAirline.uppercased() { w.append(airline.isEmpty ? "any airline" : AirlineNames.name(airline) ?? airline) }
        return w.joined(separator: ", ")
    }
    /// "today", "tomorrow" or "Wed, Dec 30".
    private static func dayWord(_ d: Date) -> String {
        let s = Day.iso.string(from: d)
        return s == Day.today ? "today" : s == Day.tomorrow ? "tomorrow" : Day.pretty(s)
    }
    private static let hm: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// The website's Dec 2026 form: From / To, Date and Stops up front, everything else under More options.
    private var form: some View {
        Panel {
            HStack(spacing: 8) {
                codeBox("From", text: $from, field: .from)
                Button {
                    let f = from
                    from = to
                    to = f
                } label: {
                    Image(systemName: "arrow.left.arrow.right").font(.subheadline.weight(.semibold))
                        .frame(width: 32, height: 50)
                }
                .buttonStyle(.plain).foregroundStyle(Color.accentColor)
                .accessibilityLabel("Swap From and To")
                .padding(.top, 18)
                codeBox("To", text: $to, field: .to)
            }
            // Date and Stops side by side when both fit (the date box as wide as its date, Stops gets the rest), else
            // one above the other (a narrow phone, bigger text): every Stops choice always shows its words.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom, spacing: 10) {
                    dateField.fixedSize(horizontal: true, vertical: false)
                    stopsField
                }
                VStack(alignment: .leading, spacing: 12) {
                    dateField
                    stopsField
                }
            }
            DisclosureGroup(isExpanded: $moreOpen.animation(.wpSpring)) {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Round trip", isOn: $roundTrip.animation(.wpSpring))
                    if roundTrip { WPDateBox(title: "Coming back", date: $returnDate, range: WPDateBox.from(date)) }
                    Toggle("Also try airports near \(to.count == 3 ? to : "the destination")", isOn: $nearbyOn)
                    Toggle("Leaving after", isOn: $useAfter.animation(.wpSpring))
                    if useAfter { DatePicker("Time", selection: $after, displayedComponents: .hourAndMinute) }
                    Toggle("Arriving by", isOn: $useArrive.animation(.wpSpring))
                    if useArrive {
                        WPDateBox(title: "Day", date: $arriveBy, range: WPDateBox.from(date))
                        DatePicker("Time", selection: $arriveBy, displayedComponents: .hourAndMinute)
                    }
                    HStack(alignment: .bottom, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Airline (blank = any)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            TextField("DL", text: $airline)
                                .textInputAutocapitalization(.characters).autocorrectionDisabled()
                                .font(.body.weight(.semibold))
                                .onChange(of: airline) { _, v in
                                    let c = String(v.uppercased().filter { $0.isLetter || $0.isNumber }.prefix(2))
                                    if c != v { airline = c }
                                }
                                .padding(.horizontal, 14).frame(height: 46)
                                .background(Theme.card, in: .rect(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line))
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Sort by").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            WPPicker(title: "Sort by", selection: $sort,
                                     items: [("depart", "Earliest"), ("duration", "Shortest"), ("stops", "Fewest stops"), ("chance", "Best chance")], compact: true)
                        }
                    }
                    Text("\(SearchPrefs.saver ? "Saving requests: searches stop at 1 stop. " : "")3+ searches up to 3 connections, \(SearchPrefs.int("maxHours", 48)) hours max. \(SearchPrefs.connect == "airline" ? "Connections stay on one airline." : SearchPrefs.connect == "alliance" ? "Connections stay within one alliance and its partners." : "Connections can mix any airlines.") Change this in Settings → Connections.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(.top, 10)
            } label: {
                Text("More options").font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor)
            }
            .tint(Color.accentColor)
            Button { Task { await search() } } label: {
                Group { if busy { ProgressView().tint(.white) } else { Text("Search flights").font(.headline) } }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 50)
                    .background(Color.accentColor, in: .rect(cornerRadius: 12))
            }
            .buttonStyle(PressStyle(scale: 0.97))
            .disabled(busy || clean(from).count != 3 || clean(to).count != 3)
            .opacity(busy || clean(from).count != 3 || clean(to).count != 3 ? 0.5 : 1)
        }
    }

    /// Recent searches on this iPhone (the mock-up's "Recent"); tap one to search it again.
    @ViewBuilder private var recentList: some View {
        let list = RecentRoutes.load()
        if reply == nil && !busy && !list.isEmpty {
            Text("Recent").font(.system(size: 22, weight: .semibold)).padding(.top, 6)
            VStack(spacing: 0) {
                ForEach(Array(list.enumerated()), id: \.element.key) { i, r in
                    if i > 0 { Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, 50) }
                    Button {
                        from = r.from; to = r.to; stops = Set(0...max(0, min(3, r.stops)))
                        if r.date >= Day.today, let d = Day.iso.date(from: r.date) { date = d } else { date = Date() }
                        Task { await search() }
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "clock").font(.system(size: 18)).foregroundStyle(.tertiary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(cityNames[r.from] ?? r.from) to \(cityNames[r.to] ?? r.to)").font(.system(size: 16.5, weight: .semibold)).lineLimit(1)
                                Text("\(r.stops == 0 ? "Nonstop" : "Up to \(r.stops == 3 ? "3+" : String(r.stops)) stop\(r.stops == 1 ? "" : "s")") · \(Day.label(max(r.date, Day.today)))")
                                    .font(.subheadline).foregroundStyle(Theme.ink2)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 13)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .background(Theme.card, in: .rect(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.cardLine))
            .shadow(color: Theme.shadow, radius: 8, y: 3)
            .task(id: list.map(\.key).joined()) {
                for c in Set(list.flatMap { [$0.from, $0.to] }) where cityNames[c] == nil {
                    if let a = await Airports.shared.get(c), !a.city.isEmpty { cityNames[c] = a.city }
                }
            }
        }
    }

    private func codeBox(_ label: String, text: Binding<String>, field: Field) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            TextField(label == "From" ? "ATL" : "LAX", text: text)
                .textInputAutocapitalization(.characters).autocorrectionDisabled()
                .font(.title3.weight(.semibold))
                .focused($focus, equals: field)
                .submitLabel(field == .from ? .next : .search)
                .onSubmit { if field == .from { focus = .to } else { Task { await search() } } }
                .onChange(of: text.wrappedValue) { _, v in
                    let c = clean(v)
                    if c != v { text.wrappedValue = c }
                    // Only while typing in From: the home airport filled in on opening brought the keyboard up by itself.
                    if focus == .from, c.count == 3 && field == .from && clean(to).count < 3 { focus = .to }
                }
                .padding(.horizontal, 14).frame(height: 50)
                .overlay(alignment: .trailing) {
                    let c = clean(text.wrappedValue)
                    if c.count == 3, let city = cityNames[c] {
                        Text(city).font(.subheadline).foregroundStyle(Theme.ink2).lineLimit(1).padding(.trailing, 12)
                            .padding(.leading, 64).allowsHitTesting(false)
                    }
                }
                .background(Theme.card, in: .rect(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(focus == field ? Color.accentColor : Theme.line, lineWidth: focus == field ? 1.5 : 1))
                .task(id: clean(text.wrappedValue)) {
                    let c = clean(text.wrappedValue)
                    if c.count == 3, cityNames[c] == nil, let a = await Airports.shared.get(c), !a.city.isEmpty { cityNames[c] = a.city }
                }
        }
    }

    private func clean(_ s: String) -> String { String(s.uppercased().filter(\.isLetter).prefix(3)) }

    // MARK: results

    @ViewBuilder private var results: some View {
        if let r = reply {
            let list = shown(outs, dest: destFilter)
            if r.source == "google", let w = r.warnings.first {
                Text(w).font(.footnote).foregroundStyle(Theme.warn).padding(.horizontal, 4)
            }
            if let u = r.uncheckedNote {
                Label(u, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Theme.warn).padding(.horizontal, 4)
            }
            let dests = Array(Set(outs.compactMap(\.dest))).sorted()
            if dests.count > 1 {
                FlowLayout(spacing: 6) {
                    Group {
                        ForEach([""] + dests, id: \.self) { c in
                            Button { destFilter = c } label: {
                                Text(c.isEmpty ? "All" : c).font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 14).frame(height: 36)
                                    .foregroundStyle(destFilter == c ? Color.white : Color.primary)
                                    .background(destFilter == c ? Color.accentColor : Color.secondary.opacity(0.1), in: .capsule)
                            }
                            .buttonStyle(PressStyle(scale: 0.95))
                        }
                    }
                }
            }
            if list.isEmpty {
                Text("No flights found for that day with these stops. Try allowing more stops, another airline, or another day.")
                    .font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 4)
            } else {
                if StandbyDayChart.worthShowing(list) { StandbyDayChart(list: list) }
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(list.count) way\(list.count == 1 ? "" : "s")").font(.system(size: 18, weight: .semibold))
                    Text("Tap one for details, + to add it to your trips.").font(.footnote).foregroundStyle(Theme.ink2)
                }
                .padding(.horizontal, 4)
                if sort == "chance" {
                    Text("Best chance first: Waypoint's standby estimate for the first flight (season, day, time and plane size), not real loads.")
                        .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
                }
                ForEach(list) { it in resultRow(it) }
            }
        }
    }

    /// Save the route searched as a commute (Home then shows its next nonstops on the days chosen), or change it.
    /// A full-width row after the results that says what it does (Dec 2026: the lone button beside the form looked
    /// like it was floating).
    @ViewBuilder private var commuteRow: some View {
        if searchedFrom.count == 3, searchedTo.count == 3 {
            let saved = commutes.matching(from: searchedFrom, to: searchedTo)
            Button {
                commuteDraft = saved ?? Commute(from: searchedFrom, to: searchedTo, days: [1, 2, 3, 4, 5])
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: saved == nil ? "star" : "star.fill")
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.accentColor)
                        .frame(width: 36, height: 36).background(Color.accentColor.opacity(0.12), in: .rect(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(saved == nil ? "Save \(searchedFrom) → \(searchedTo) as a commute" : "\(searchedFrom) → \(searchedTo) is one of your commutes")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        Text(saved.map { "\($0.daysText) · tap to change" } ?? "Home then shows its next nonstops on the days you pick")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 16).padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.card, in: .rect(cornerRadius: 20))
                .shadow(color: Theme.shadow, radius: 10, y: 4)
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle(scale: 0.98))
            .padding(.top, 4)
        }
    }

    /// Round trip: the flights back, under the ones out.
    @ViewBuilder private var backResults: some View {
        if let b = back {
            Text(b.itineraries.isEmpty ? "No flights back that day" : "The way back, \(b.itineraries.count) way\(b.itineraries.count == 1 ? "" : "s")")
                .font(.system(size: 18, weight: .semibold)).padding(.horizontal, 4).padding(.top, 8)
            ForEach(shown(b.itineraries, dest: "")) { it in resultRow(it) }
        }
    }

    /// A result: tap for its first flight, + adds it to your trips on Home (a tick once it's there), press and
    /// hold for the same and each of its flights.
    private func resultRow(_ it: Itin) -> some View {
        let s = OptionSig.of(it), on = inTrips.contains(s)
        return ItinRow(it: it, inTrips: on, adding: adding.contains(s), onAdd: { Task { await addToHome(it) } })
            .wpTapHold(it.legs.map(\.flight).joined(separator: " + "), tap: { open(it) }) {
                var a: [WPAction] = on ? [] : [WPAction("Add to trips", icon: "plus") { Task { await addToHome(it) } }]
                a += it.legs.map { l in
                    WPAction("Open \(l.flight)", icon: "airplane") { path.append(FlightRef(flight: l.flight, date: l.depDate, dep: l.dep)) }
                }
                return a
            }
    }

    /// The chosen stops, destination and sort (the website's ResultList).
    private func shown(_ list: [Itin], dest: String) -> [Itin] {
        let f = list.filter { stops.contains(min($0.stops, 3)) && (dest.isEmpty || $0.dest == dest) }
        switch sort {
        case "stops": return f.sorted { ($0.stops, $0.totalMin) < ($1.stops, $1.totalMin) }
        case "chance":
            return f.sorted { (StandbyRank.of($0), $0.legs.first?.depAbs ?? 0) < (StandbyRank.of($1), $1.legs.first?.depAbs ?? 0) }
        case "duration": return f.sorted { $0.totalMin < $1.totalMin }
        default: return f.sorted { ($0.legs.first?.depAbs ?? 0) < ($1.legs.first?.depAbs ?? 0) }
        }
    }

    private var stopCounts: [Int: Int]? {
        guard reply != nil else { return nil }
        var c = [0: 0, 1: 0, 2: 0, 3: 0]
        for it in outs where destFilter.isEmpty || it.dest == destFilter { c[min(it.stops, 3), default: 0] += 1 }
        return c
    }

    private func open(_ it: Itin) {
        guard let l = it.legs.first else { return }
        path.append(FlightRef(flight: l.flight, date: l.depDate, dep: l.dep))
    }

    // MARK: data

    private func search() async {
        let f = clean(from), t = clean(to)
        guard f.count == 3, t.count == 3, f != t else { error = "Enter two different 3-letter airport codes."; return }
        Usage.track("routes:search")
        focus = nil
        busy = true; error = nil; note = nil
        defer { busy = false }
        lastTo = t
        searchedFrom = f; searchedTo = t
        let iso = Day.iso.string(from: date)
        RecentRoutes.save(from: f, to: t, stops: stops.max() ?? 0, date: iso)
        let maxStops = String(SearchPrefs.saver ? min(stops.max() ?? 0, 1) : (stops.max() ?? 0))
        var common = SearchPrefs.params
        common["maxStops"] = maxStops
        if airline.count == 2 { common["airline"] = airline }
        var q = common.merging(["from": f, "to": t, "date": iso]) { a, _ in a }
        if !Calendar.current.isDateInToday(date) { q["hideDeparted"] = "0" }
        if useAfter { q["after"] = Self.hm.string(from: after) }
        if useArrive { q["arriveBy"] = "\(Day.iso.string(from: arriveBy))T\(Self.hm.string(from: arriveBy))" }
        let ask = Asked(from: f, to: t, date: iso, roundTrip: roundTrip)
        do {
            let r: SearchReply = try await API.shared.get("api/search", q)
            var all = r.itineraries.map { $0.tagged(t) }
            // "Also try airports near …": up to 2 nearby airports, searched the same way.
            if nearbyOn {
                struct Near: Decodable { struct A: Decodable { let code: String }; let nearby: [A]? }
                let nb: Near? = try? await API.shared.get("api/nearby", ["code": t, "miles": "150"])
                for a in (nb?.nearby ?? []).map(\.code).filter({ $0 != f && $0 != t }).prefix(2) {
                    var qa = q; qa["to"] = a
                    if let ra: SearchReply = try? await API.shared.get("api/search", qa) { all += ra.itineraries.map { $0.tagged(a) } }
                }
            }
            withAnimation(.wpSpring) { reply = r; outs = all; destFilter = ""; asked = ask; editing = false }
            Task { await loadInTrips() }
            if let n = r.quotaNotice { note = n }
            back = nil
            if roundTrip {
                let b: SearchReply = try await API.shared.get("api/search", common.merging(["from": t, "to": f, "date": Day.iso.string(from: returnDate)]) { a, _ in a })
                withAnimation(.wpSpring) { back = b }
            }
        } catch {
            withAnimation(.wpSpring) { editing = true }
            self.error = error.localizedDescription
        }
    }

    /// Which results are already in your trips on Home (an option with the same flights on the same days, in any
    /// trip), so their + shows a tick. One read of the synced list, no flight lookups.
    private func loadInTrips() async {
        let gen = added
        guard let plans = try? await HomeSync.plans() else { return }
        var s = Set<String>()
        for p in plans { for o in (p["options"] as? [[String: Any]]) ?? [] { s.insert(OptionSig.of(raw: o)) } }
        // A trip added while this read was on its way may be missing from it: keep the ticks shown since.
        if added != gen { s.formUnion(inTrips) }
        if s != inTrips { withAnimation(.wpSpring) { inTrips = s } }
    }

    /// The whole trip (all its flights) as one option on Home, in the synced list the website uses. The result's +
    /// turns into a tick, with a success tap; no note above the results (it would push the list down under the finger).
    private func addToHome(_ it: Itin) async {
        guard let first = it.legs.first, let last = it.legs.last else { return }
        let s = OptionSig.of(it)
        guard !adding.contains(s) else { return }
        adding.insert(s)
        defer { adding.remove(s) }
        let flights = it.legs.map(\.flight)
        do {
            let segs = it.homeSegments
            let key = "\(first.dep)|\(last.arr)|\(first.depDate)"
            var there = false
            try await SyncEdit.change("plans") { plans in
                // Already there (added on the website, from a flight screen or a moment ago): just show the tick.
                there = plans.contains { (($0["options"] as? [[String: Any]]) ?? []).contains { OptionSig.of(raw: $0) == s } }
                if there { return }
                if let i = plans.firstIndex(where: { ($0["key"] as? String) == key }) {
                    var options = plans[i]["options"] as? [[String: Any]] ?? []
                    options.append(["segments": segs])
                    plans[i]["options"] = options
                } else {
                    plans.append(["key": key, "title": "\(first.dep) to \(last.arr), \(Day.pretty(first.depDate))", "options": [["segments": segs]]])
                }
            }
            withAnimation(.wpSpring) { _ = inTrips.insert(s) }
            if there { return }
            Usage.track("home:add")
            added += 1
        } catch {
            self.error = "Couldn't add \(flights.joined(separator: " + ")) to your trips: \(error.localizedDescription)"
            addFailed += 1
        }
    }
}

// MARK: - search results

struct SearchReply: Decodable {
    let itineraries: [Itin]
    let warnings: [String]
    let source: String?
    let quotaNotice: String?
    let uncheckedNote: String?
    enum CodingKeys: String, CodingKey { case itineraries, warnings, source, quotaNotice, uncheckedNote }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itineraries = ((try? c.decode([Lossy<Itin>].self, forKey: .itineraries)) ?? []).compactMap(\.value)
        warnings = (try? c.decode([String].self, forKey: .warnings)) ?? []
        source = c.str(.source)
        quotaNotice = c.str(.quotaNotice)
        uncheckedNote = c.str(.uncheckedNote)
    }
}

struct Itin: Decodable, Identifiable {
    let id: String
    let stops: Int
    let totalMin: Int
    let legs: [ItinLeg]
    let price: Double?
    var dest: String? = nil // which To airport it was searched for (nearby airports)
    func tagged(_ d: String) -> Itin { var c = self; c.dest = d; return c }
    enum CodingKeys: String, CodingKey { case id, stops, totalMin, legs, price }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        legs = ((try? c.decode([Lossy<ItinLeg>].self, forKey: .legs)) ?? []).compactMap(\.value)
        id = c.str(.id) ?? legs.map(\.flight).joined(separator: "-")
        stops = Int(c.num(.stops) ?? Double(max(0, legs.count - 1)))
        totalMin = Int(c.num(.totalMin) ?? 0)
        price = c.num(.price)
    }
}

struct ItinLeg: Decodable {
    let flight, dep, arr, depDate, depTime, arrTime: String
    let airline, arrDate, aircraft, aircraftName, operatedBy: String?
    let depAbs, arrAbs: Double?
    enum CodingKeys: String, CodingKey { case flight, dep, arr, depDate, depTime, arrTime, airline, arrDate, aircraft, aircraftName, operatedBy, depAbs, arrAbs }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let f = c.str(.flight), let d = c.str(.dep), let a = c.str(.arr), let dd = c.str(.depDate) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "leg"))
        }
        flight = f; dep = d; arr = a; depDate = dd
        depTime = c.str(.depTime) ?? ""; arrTime = c.str(.arrTime) ?? ""
        airline = c.str(.airline); arrDate = c.str(.arrDate); aircraft = c.str(.aircraft)
        aircraftName = c.str(.aircraftName); operatedBy = c.str(.operatedBy)
        depAbs = c.num(.depAbs); arrAbs = c.num(.arrAbs)
    }
}

/// One way to get there: times, flights, stops, length, the standby estimate for the first flight and the round +
/// that adds it to your trips on Home.
private struct ItinRow: View {
    let it: Itin
    var inTrips = false
    var adding = false
    var onAdd: (() -> Void)? = nil

    var body: some View {
        let first = it.legs.first, last = it.legs.last
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                AirlineLogo(code: first?.airline ?? String(first?.flight.prefix(2) ?? ""), size: 30)
                // Two lines rather than "…" when three flights and the + don't fit on one.
                Text(it.legs.map(\.flight).joined(separator: " + ")).font(.headline).lineLimit(2)
                Spacer()
                // Seats someone saw on the first flight, else Waypoint's guess for it.
                if let first { SeatTag(flight: first.seat, time: false) }
                if let onAdd { AddToTripsButton(inTrips: inTrips, busy: adding, action: onAdd) }
            }
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(first.map { Clock.show($0.depTime) } ?? "").font(.title3.weight(.bold))
                    Text(first?.dep ?? "").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(spacing: 2) {
                    Text(Clock.span(it.totalMin)).font(.subheadline.weight(.semibold))
                    Text(stopsText).font(.caption).foregroundStyle(it.stops == 0 ? Theme.ok : .secondary)
                    if let night = NightFlight.kind(dep: first?.depTime, arr: last?.arrTime, plus: plusDays, minutes: Double(it.totalMin)) {
                        NightTag(kind: night).padding(.top, 1)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(last.map { Clock.show($0.arrTime) } ?? "").font(.title3.weight(.bold))
                        if plusDays > 0 { Text("+\(plusDays)").font(.caption2.weight(.bold)).foregroundStyle(.secondary) }
                    }
                    Text(last?.arr ?? "").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if let extra = extraLine {
                Text(extra).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(16)
        .background(Theme.card, in: .rect(cornerRadius: 20))
        .shadow(color: Theme.shadow, radius: 10, y: 4)
        .foregroundStyle(.primary)
    }

    private var stopsText: String {
        if it.stops == 0 { return "Nonstop" }
        let via = it.legs.dropLast().map(\.arr).joined(separator: ", ")
        return "\(it.stops) stop\(it.stops == 1 ? "" : "s") · \(via)"
    }
    private var plusDays: Int {
        guard let a = it.legs.first?.depDate, let b = it.legs.last?.arrDate,
              let x = Day.iso.date(from: a), let y = Day.iso.date(from: b) else { return 0 }
        return max(0, Int((y.timeIntervalSince(x) / 86400).rounded()))
    }
    private var extraLine: String? {
        var parts: [String] = []
        if let op = it.legs.compactMap(\.operatedBy).first { parts.append("Operated by \(op)") }
        if let p = it.price { parts.append("paid ticket from $\(Int(p.rounded()))") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// The round + on a result (the website's .plus-btn): a filled blue circle with a white +, a spinner while it saves,
/// then a pale blue circle with a blue tick once the trip is on Home. The circle is 34 pt; the touch area 44.
private struct AddToTripsButton: View {
    let inTrips: Bool
    let busy: Bool
    let action: () -> Void

    var body: some View {
        // Never disabled: a disabled button would pass the tap on to the card and open the flight instead.
        Button { if !inTrips && !busy { action() } } label: {
            ZStack {
                if busy {
                    ProgressView().controlSize(.small).tint(.white)
                } else {
                    Image(systemName: inTrips ? "checkmark" : "plus")
                        .font(.system(size: 15, weight: .bold))
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .foregroundStyle(inTrips ? Color.accentColor : Color.white)
            .frame(width: 34, height: 34)
            .background(inTrips ? Color.accentColor.opacity(0.14) : Color.accentColor, in: .circle)
            .padding(5)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(scale: inTrips ? 1 : 0.88))
        .padding(-5)
        .accessibilityLabel(inTrips ? "In your trips" : "Add to trips")
        .accessibilityHint(inTrips ? "" : "Adds these flights to your trips on Home")
    }
}
