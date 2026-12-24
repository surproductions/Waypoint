import SwiftUI
import MapKit

/// Map tab, native with Apple Maps: places you've been (the synced 'visited' list, shared with the
/// website), the home airport as a gold dot with thin lines to each place, tap a dot for its city,
/// stats (places, countries, farthest from home), add by airport code. Explore and Saved trips are the
/// website's pages (WebTab with mapview=explore|trips).
struct MyMapView: View {
    @AppStorage("wp.homeAirport") private var homeCode = ""
    @State private var visited: [[String: Any]] = []
    @State private var places: [Place] = []
    @State private var home: Airport?
    @State private var loaded = false
    @State private var adding = ""
    @State private var note: String?
    @State private var selected: String?
    @State private var editingHome = false
    /// The ⋯ menu's pages (pushed on this screen's navigation stack).
    enum MapPage: Hashable { case explore, saved }
    @State private var mapPage: MapPage?
    @State private var homeDraft = ""
    @State private var camera: MapCameraPosition = .automatic
    @State private var removing: Place?

    struct Place: Identifiable, Hashable {
        let code, city, country: String
        let coordinate: CLLocationCoordinate2D
        var id: String { code }
        static func == (a: Place, b: Place) -> Bool { a.code == b.code }
        func hash(into h: inout Hasher) { h.combine(code) }
    }

    private let gold = Color(red: 1, green: 0.79, blue: 0.30)

    var body: some View {
        NavigationStack {
            // The same header as Routes, Flights and Requests: title, a grey line, the Ask bubble (and ⋯) on the right.
            HeroScreen {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("My map").font(.system(size: 30, weight: .semibold))
                        Text("Places you've been").font(.subheadline).foregroundStyle(Theme.ink2)
                    }
                    Spacer()
                    HStack(spacing: 2) {
                        AskButton()
                        HeaderMore(title: "Map") {[
                            WPAction("Explore trending places", icon: "sparkles") { mapPage = .explore },
                            WPAction("Saved trips", icon: "bookmark") { mapPage = .saved },
                        ]}
                    }
                }
                .padding(.top, 8)
            } content: {
                // A place tapped in "Your places" (further down) brings the page back up to the map (show).
                ScrollViewReader { proxy in
                    VStack(alignment: .leading, spacing: 16) {
                        map.id("map")
                        if let sel = selectedPlace {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(sel.city).font(.headline)
                                    Text("\(sel.code) · \(countryName(sel.country))\(milesText(sel))").font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Button { selected = nil } label: {
                                    CloseCircle()
                                }
                                .accessibilityLabel("Close")
                            }
                            .padding(.horizontal, 16).padding(.vertical, 14)
                            .background(Theme.card, in: .rect(cornerRadius: 18))
                        }
                        stats
                        addBox
                        if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
                        list { show($0, proxy) }
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .keyboardDone()
            .task { await load() }
            // Pull down for the plane, like Home (not the system spinner).
            .pullToRefresh { await load() }
            .onReceive(NotificationCenter.default.publisher(for: .wpRestored)) { n in if n.object as? String == "visited" { Task { await load() } } }
            .onChange(of: homeCode) { _, _ in Task { await loadHome() } }
            .navigationDestination(item: $mapPage) { page in
                switch page {
                case .explore: ExploreNativeView()
                case .saved: SavedTripsView()
                }
            }
            .wpActions(item: $removing, title: { "Remove \($0.city) (\($0.code)) from your map?" }) { p in
                [WPAction("Remove", icon: "trash", destructive: true) { Task { await remove(p.code) } }]
            }
            .sheet(isPresented: $editingHome) {
                WPPromptSheet(title: "Home airport", message: "The airport you usually fly from. Lines on the map start there.",
                              placeholder: "ATL", text: $homeDraft) { Task { await saveHome() } }
            }
        }
    }

    // MARK: map

    private var map: some View {
        Map(position: $camera, selection: $selected) {
            if let home {
                ForEach(places) { p in
                    MapPolyline(coordinates: [home.coordinate, p.coordinate], contourStyle: .geodesic)
                        .stroke(gold.opacity(0.55), lineWidth: 1.2)
                }
                Annotation(home.code, coordinate: home.coordinate) {
                    Circle().fill(gold).frame(width: 14, height: 14).overlay(Circle().stroke(.white, lineWidth: 2.5))
                }
                .tag(home.code)
            }
            ForEach(places) { p in
                // Centred on the place (not sitting on it), so the dot doesn't jump up when it grows.
                Annotation(p.code, coordinate: p.coordinate, anchor: .center) {
                    // The place being shown is bigger, with a soft ring, so it stands out from places nearby.
                    ZStack {
                        if p.code == selected { Circle().fill(Color.accentColor.opacity(0.22)).frame(width: 34, height: 34) }
                        Circle().fill(Color.accentColor)
                            .frame(width: p.code == selected ? 16 : 11, height: p.code == selected ? 16 : 11)
                            .overlay(Circle().stroke(.white, lineWidth: p.code == selected ? 2.5 : 2))
                    }
                    .animation(.wpSpring, value: selected)
                }
                .tag(p.code)
            }
        }
        .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
        .frame(height: 380)
        .clipShape(.rect(cornerRadius: 24))
    }

    // MARK: stats, add, list

    private var countries: [String] { Array(Set(places.map(\.country).filter { !$0.isEmpty })) }

    private var stats: some View {
        HStack(spacing: 10) {
            stat("\(places.count)", "Places")
            stat("\(countries.count)", "Countries")
            if let home, let far = places.max(by: { miles(home.coordinate, $0.coordinate) < miles(home.coordinate, $1.coordinate) }) {
                // The city when it fits ("Farthest: Lima"), else its airport code ("Farthest: JNB"): never cut off.
                stat("\(Int(miles(home.coordinate, far.coordinate)).formatted()) mi", "Farthest: \(far.city)", short: "Farthest: \(far.code)")
            } else {
                Button { homeDraft = homeCode; editingHome = true } label: { stat(homeCode.isEmpty ? "Set" : homeCode, "Home airport") }
                    .buttonStyle(.plain)
            }
        }
    }

    /// One stat tile, with room between the words and its edges. `short` replaces the line when it wouldn't fit.
    private func stat(_ big: String, _ small: String, short: String? = nil) -> some View {
        VStack(spacing: 2) {
            Text(big).font(.title3.weight(.bold)).lineLimit(1).minimumScaleFactor(0.7)
            ViewThatFits(in: .horizontal) {
                Text(small).fixedSize()
                if let short { Text(short).fixedSize() }
                Text(short ?? small).lineLimit(1).minimumScaleFactor(0.8)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12).padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(Theme.card, in: .rect(cornerRadius: 18))
    }

    private var addBox: some View {
        Panel(title: "Add a place you've been") {
            HStack(spacing: 10) {
                TextField("Airport code, like LHR", text: $adding)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .padding(.horizontal, 14).frame(height: 50)
                    .background(Theme.background, in: .rect(cornerRadius: 14))
                    .submitLabel(.done)
                    .onSubmit { Task { await add() } }
                Button { Task { await add() } } label: { Text("Add").frame(height: 30) }
                    .buttonStyle(.wpProminent)
                    .disabled(adding.trimmingCharacters(in: .whitespaces).count != 3)
            }
            HStack {
                Text("Home airport: \(homeCode.isEmpty ? "not set" : homeCode)").font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button("Change") { homeDraft = homeCode; editingHome = true }.font(.footnote)
            }
        }
    }

    /// A place tapped in "Your places", far below the map: back up to the map first, then fly there once it's in
    /// view (so the move is seen) and mark it; the card under the map names it.
    private func show(_ p: Place, _ proxy: ScrollViewProxy) {
        selected = p.code
        withAnimation(.wpSpring) { proxy.scrollTo("map", anchor: .center) }
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            withAnimation(.easeInOut(duration: 0.8)) {
                camera = .region(MKCoordinateRegion(center: p.coordinate, latitudinalMeters: 900_000, longitudinalMeters: 900_000))
            }
        }
    }

    @ViewBuilder private func list(show: @escaping (Place) -> Void) -> some View {
        if loaded && places.isEmpty {
            EmptyState(icon: "map", title: "No places yet",
                       text: "Type the code of an airport you've flown to in the box above and tap Add. It shows on your map with a line from home.")
        }
        // One card for all places (like the website): each country's cities take one line, "+N more" shows the rest.
        if !places.isEmpty {
            Panel(title: "Your places") {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(sortedCountries, id: \.self) { cc in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text(flag(cc))
                                Text(countryName(cc)).font(.headline)
                                Spacer()
                                Text("\(places.filter { $0.country == cc }.count)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                            }
                            PlaceChips(places: places.filter { $0.country == cc }.sorted { $0.city < $1.city },
                                       onSelect: show,
                                       onRemove: { p in removing = p })
                        }
                    }
                    Text("Tap a place to see it on the map. Press and hold one to remove it.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// "US" → 🇺🇸 (regional indicator letters).
    private func flag(_ cc: String) -> String {
        guard cc.count == 2 else { return "" }
        var out = ""
        for u in cc.uppercased().unicodeScalars {
            if let f = UnicodeScalar(127397 + u.value) { out.unicodeScalars.append(f) }
        }
        return out
    }

    // MARK: data (synced list 'visited': [{code, city, name, country, lat, lon, added}])

    /// Runs each time the tab opens. Only a real change redraws the map (Dec 2026, from the user's screen recording:
    /// rebuilding the same places and home a moment after the tab opened froze the page for a few frames, often just
    /// as it started to scroll).
    private func load() async {
        if let raw = try? await API.shared.json("api/sync", ["have": ""]) as? [String: Any],
           let lists = raw["lists"] as? [String: Any],
           let v = (lists["visited"] as? [String: Any])?["v"] as? [[String: Any]],
           !(v as NSArray).isEqual(to: visited) {
            visited = v
        }
        if homeCode.isEmpty { await guessHome() }
        await loadHome()
        rebuild()
        if !loaded { loaded = true }
    }

    private func rebuild() {
        let next: [Place] = visited.compactMap { d in
            guard let code = d["code"] as? String, let lat = (d["lat"] as? NSNumber)?.doubleValue,
                  let lon = (d["lon"] as? NSNumber)?.doubleValue else { return nil }
            return Place(code: code, city: (d["city"] as? String) ?? code, country: (d["country"] as? String) ?? "",
                         coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon))
        }
        // Place compares by code alone; a corrected city or position still counts as a change here.
        func sig(_ ps: [Place]) -> [String] {
            ps.map { "\($0.code)|\($0.city)|\($0.country)|\($0.coordinate.latitude),\($0.coordinate.longitude)" }
        }
        if sig(next) != sig(places) { places = next }
    }

    private func loadHome() async {
        let h = homeCode.isEmpty ? nil : await Airports.shared.get(homeCode)
        if h != home { home = h }
    }

    /// No home airport yet: use where most trips on Home start.
    private func guessHome() async {
        guard let r: SyncReply = try? await API.shared.get("api/sync", ["have": ""]) else { return }
        let starts = r.plans.compactMap { $0.options.first?.segments.first?.dep }
        if let top = Dictionary(grouping: starts, by: { $0 }).max(by: { $0.value.count < $1.value.count })?.key { homeCode = top }
    }

    private func saveHome() async {
        let c = homeDraft.uppercased().filter(\.isLetter)
        guard c.count == 3, await Airports.shared.get(c) != nil else { note = "Couldn't find that airport code."; return }
        homeCode = c
    }

    private func add() async {
        let c = adding.uppercased().filter(\.isLetter)
        guard c.count == 3 else { return }
        guard let a = await Airports.shared.get(c) else { note = "Couldn't find \(c). Check the code."; return }
        if places.contains(where: { $0.code == c }) { note = "\(a.city) (\(c)) is already on your map."; adding = ""; return }
        let place: [String: Any] = ["code": c, "city": a.city, "name": a.name, "country": a.country,
                                    "lat": a.coordinate.latitude, "lon": a.coordinate.longitude, "added": Date().timeIntervalSince1970 * 1000]
        guard await edit({ list in if !list.contains(where: { ($0["code"] as? String) == c }) { list.append(place) } }) else { return }
        adding = ""
        note = "Added \(a.city) (\(c))."
        Usage.track("map:add")
        Haptic.success()
    }

    private func remove(_ code: String) async {
        if selected == code { selected = nil }
        let city = places.first { $0.code == code }?.city ?? code
        var was: [[String: Any]] = []
        guard await edit({ list in was = list; list.removeAll { ($0["code"] as? String) == code } }) else { return }
        note = nil
        Haptic.removed()
        Toast.shared.removed("Removed \(city) from your map.", back: "\(city) is back on your map.", "visited", was: was, left: visited) { $0["code"] as? String ?? "" }
    }

    /// Changes the list on the page at once and in the account's newest copy (SyncEdit.change); when that can't be
    /// saved, the page goes back to what it was and says why.
    private func edit(_ change: @escaping (inout [[String: Any]]) -> Void) async -> Bool {
        let before = visited
        change(&visited)
        rebuild()
        do {
            let v = try await SyncEdit.change("visited", change)
            if !NSArray(array: v).isEqual(to: visited) { visited = v }
            rebuild()
            return true
        } catch {
            visited = before
            rebuild()
            note = error.localizedDescription
            return false
        }
    }

    // MARK: helpers

    private var selectedPlace: Place? {
        guard let selected else { return nil }
        if let p = places.first(where: { $0.code == selected }) { return p }
        if let h = home, h.code == selected { return Place(code: h.code, city: h.city, country: h.country, coordinate: h.coordinate) }
        return nil
    }

    /// Countries with the most places first, then by name.
    private var sortedCountries: [String] {
        let counts = Dictionary(grouping: places, by: \.country).mapValues(\.count)
        return countries.sorted { a, b in
            let na = counts[a] ?? 0, nb = counts[b] ?? 0
            if na != nb { return na > nb }
            return countryName(a) < countryName(b)
        }
    }

    private func miles(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude).distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude)) / 1609.344
    }

    private func milesText(_ p: Place) -> String {
        guard let home, home.code != p.code else { return "" }
        return " · \(Int(miles(home.coordinate, p.coordinate)).formatted()) mi from \(home.code)"
    }

    private func countryName(_ cc: String) -> String {
        Locale.current.localizedString(forRegionCode: cc) ?? cc
    }
}

/// A country's places on one line: as many chips as fit, then "+N more" (tap for all of them, "Show less" folds
/// back). Every chip is measured in a hidden copy first, so the line is worked out before it's shown.
private struct PlaceChips: View {
    let places: [MyMapView.Place]
    let onSelect: (MyMapView.Place) -> Void
    let onRemove: (MyMapView.Place) -> Void
    @State private var open = false
    @State private var widths: [String: CGFloat] = [:]
    @State private var moreWidth: CGFloat = 0
    @State private var room: CGFloat = 0
    private let gap: CGFloat = 8

    private var measured: Bool { room > 0 && moreWidth > 0 && places.allSatisfy { widths[$0.code] != nil } }

    /// How many chips fit on the line with room left for "+N more" (all of them when they fit by themselves).
    private var fit: Int {
        guard measured else { return places.count }
        let all = places.reduce(CGFloat(0)) { $0 + (widths[$1.code] ?? 0) } + gap * CGFloat(max(0, places.count - 1))
        if all <= room + 0.5 { return places.count }
        var used: CGFloat = 0
        var k = 0
        for p in places {
            let next = used + (k > 0 ? gap : 0) + (widths[p.code] ?? 0)
            if next + gap + moreWidth > room + 0.5 { break }
            used = next
            k += 1
        }
        return max(1, k)
    }

    var body: some View {
        let k = fit
        Group {
            if !measured {
                // Until the chips are measured: one line, cut at the edge (so nothing jumps).
                HStack(spacing: gap) { ForEach(places) { p in chip(p).fixedSize() } }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipped()
            } else if open || k >= places.count {
                FlowLayout(spacing: gap) {
                    ForEach(places) { p in chip(p) }
                    if open && k < places.count { moreButton("Show less") }
                }
            } else {
                HStack(spacing: gap) {
                    ForEach(places.prefix(k)) { p in chip(p).fixedSize() }
                    moreButton("+\(places.count - k) more").fixedSize()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { proxy in proxy.size.width } action: { w in room = w }
        .background(alignment: .topLeading) {
            // The hidden copy that measures every chip and the widest "+N more".
            HStack(spacing: gap) {
                ForEach(places) { p in
                    label(p).fixedSize()
                        .onGeometryChange(for: CGFloat.self) { proxy in proxy.size.width } action: { w in widths[p.code] = w }
                }
                moreLabel("+\(places.count) more").fixedSize()
                    .onGeometryChange(for: CGFloat.self) { proxy in proxy.size.width } action: { w in moreWidth = w }
            }
            .fixedSize()
            .hidden()
            .accessibilityHidden(true)
        }
    }

    private func label(_ p: MyMapView.Place) -> some View {
        HStack(spacing: 5) {
            Text(p.city).font(.subheadline)
            Text(p.code).font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor)
        }
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(Color.secondary.opacity(0.12), in: .capsule)
    }

    private func chip(_ p: MyMapView.Place) -> some View {
        label(p)
            .foregroundStyle(.primary)
            .wpTapHold("\(p.city) (\(p.code))", tap: { onSelect(p) }) {[
                WPAction("Show on the map", icon: "map") { onSelect(p) },
                WPAction("Remove from my map", icon: "trash", destructive: true) { onRemove(p) },
            ]}
            .accessibilityLabel("\(p.city), \(p.code)")
            .accessibilityHint("Shows it on the map. Press and hold to remove it.")
    }

    private func moreLabel(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(Color.accentColor.opacity(0.12), in: .capsule)
    }

    private func moreButton(_ text: String) -> some View {
        Button { withAnimation(.wpSpring) { open.toggle() } } label: { moreLabel(text) }
            .buttonStyle(PressStyle())
    }
}
