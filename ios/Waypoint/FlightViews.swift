import SwiftUI
import MapKit

/// Flights tab: look up a flight by number and date (same /api/flight as the website).
struct FlightsView: View {
    @EnvironmentObject private var app: AppState
    @State private var path: [FlightRef] = []
    @State private var number = ""
    @State private var date = Date()
    @AppStorage("wp.recentFlights") private var recentRaw = ""

    private var recent: [String] { recentRaw.split(separator: ",").map(String.init) }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Look up a flight").font(.title3.weight(.bold))
                        TextField("Flight, like DL1234", text: $number)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .font(.title3.weight(.semibold))
                            .padding(.horizontal, 16).frame(height: 52)
                            .background(Theme.background, in: .rect(cornerRadius: 14))
                            .onSubmit(lookUp)
                        DatePicker("Date", selection: $date, displayedComponents: .date)
                        Button(action: lookUp) { Text("Look up").font(.headline).frame(maxWidth: .infinity) }
                            .buttonStyle(.glassProminent).controlSize(.large)
                            .disabled(cleaned.count < 3)
                    }
                    .padding(18)
                    .background(Theme.card, in: .rect(cornerRadius: 24))

                    if !recent.isEmpty {
                        Text("RECENT").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                        ForEach(recent, id: \.self) { f in
                            Button { number = f; lookUp() } label: {
                                HStack { AirlineLogo(code: String(f.prefix(2)), size: 28); Text(f).font(.headline); Spacer(); Image(systemName: "chevron.right").foregroundStyle(.tertiary) }
                                    .padding(14).background(Theme.card, in: .rect(cornerRadius: 16))
                            }.buttonStyle(.plain)
                        }
                    }
                }
                .padding(16)
            }
            .background(Theme.background)
            .navigationTitle("Flights")
            .navigationDestination(for: FlightRef.self) { FlightDetailView(ref: $0) }
            .onChange(of: app.openFlight) { _, ref in
                if let ref { path = [ref]; app.openFlight = nil }
            }
            .onAppear { if let ref = app.openFlight { path = [ref]; app.openFlight = nil } }
        }
    }

    private var cleaned: String { number.uppercased().filter { $0.isLetter || $0.isNumber } }

    private func lookUp() {
        let f = cleaned
        guard f.count >= 3 else { return }
        recentRaw = ([f] + recent.filter { $0 != f }).prefix(8).joined(separator: ",")
        path.append(FlightRef(flight: f, date: Day.iso.string(from: date)))
    }
}

/// One flight: MapKit map with the route and the plane, live times, gates, the aircraft, and the
/// Lock Screen Live Activity switch.
struct FlightDetailView: View {
    let ref: FlightRef
    @StateObject private var live = LiveActivities.shared
    @State private var reply: FlightReply?
    @State private var legIndex = 0
    @State private var error: String?
    @State private var note: String?
    @State private var tracking = false
    @State private var depAirport: Airport?
    @State private var arrAirport: Airport?

    private var legs: [Leg] { reply?.allLegs ?? [] }
    private var leg: Leg? { legs.indices.contains(legIndex) ? legs[legIndex] : nil }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let error { Text(error).foregroundStyle(Theme.bad).padding() }
                if reply == nil && error == nil { ProgressView().padding(.top, 80) }
                if let msg = reply?.message, legs.isEmpty { Text(msg).foregroundStyle(.secondary).padding() }
                if let leg {
                    if legs.count > 1 {
                        Picker("Leg", selection: $legIndex) {
                            ForEach(legs.indices, id: \.self) { i in Text("\(legs[i].dep) → \(legs[i].arr)").tag(i) }
                        }.pickerStyle(.segmented)
                    }
                    if let d = depAirport, let a = arrAirport {
                        FlightMap(leg: leg, dep: d, arr: a)
                            .frame(height: 300)
                            .clipShape(.rect(cornerRadius: 24))
                    }
                    hero(leg)
                    actions(leg)
                    details(leg)
                    if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .padding(16)
        }
        .background(Theme.background)
        .navigationTitle(ref.flight)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load(fresh: true) }
        .task { await load(fresh: false) }
        .onChange(of: legIndex) { _, _ in Task { await loadAirports() } }
    }

    private func load(fresh: Bool) async {
        do {
            let r = try await FlightCache.shared.reply(ref, fresh: fresh)
            reply = r
            error = nil
            if let dep = ref.dep, let i = r.allLegs.firstIndex(where: { $0.dep == dep }) { legIndex = i }
            await loadAirports()
            tracking = live.isTracking(ref)
            if let leg { await live.update(leg, ref: ref) }
        } catch { self.error = error.localizedDescription }
    }

    private func loadAirports() async {
        guard let leg else { return }
        depAirport = await Airports.shared.get(leg.dep)
        arrAirport = await Airports.shared.get(leg.arr)
    }

    // MARK: pieces

    private func hero(_ leg: Leg) -> some View {
        VStack(spacing: 16) {
            HStack {
                AirlineLogo(code: leg.airline.isEmpty ? String(ref.flight.prefix(2)) : leg.airline, size: 40)
                VStack(alignment: .leading) {
                    Text(ref.flight).font(.title3.weight(.bold))
                    Text(Day.pretty(ref.date)).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                StatusPill(phase: leg.phase, text: leg.statusText)
            }
            HStack(alignment: .top) {
                end(code: leg.dep, city: depAirport?.city, time: leg.depShown, scheduled: leg.depScheduled, late: leg.delayMin >= 5)
                Spacer()
                Image(systemName: "airplane").font(.title2).foregroundStyle(Color.accentColor).padding(.top, 14)
                Spacer()
                end(code: leg.arr, city: arrAirport?.city, time: leg.arrShown, scheduled: leg.arrScheduled,
                    late: (leg.times?.arrDelay ?? 0) >= 5, trailing: true)
            }
            ProgressView(value: leg.progress).tint(Theme.color(for: leg.phase == "scheduled" ? "enroute" : leg.phase))
        }
        .padding(18)
        .background(Theme.card, in: .rect(cornerRadius: 24))
    }

    private func end(code: String, city: String?, time: String, scheduled: String?, late: Bool, trailing: Bool = false) -> some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 2) {
            Text(code).font(.system(size: 40, weight: .bold, design: .rounded))
            if let city { Text(city).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            Text(time).font(.title3.weight(.semibold)).foregroundStyle(scheduled != nil && scheduled != time ? (late ? Theme.bad : Theme.ok) : .primary)
            if let scheduled, scheduled != time { Text(scheduled).font(.caption).strikethrough().foregroundStyle(.secondary) }
        }
    }

    private func actions(_ leg: Leg) -> some View {
        HStack(spacing: 12) {
            Button {
                Task {
                    if tracking { await live.stop(ref); tracking = false; note = nil }
                    else {
                        do { try live.start(leg, ref: ref); tracking = true; note = "Tracking on your Lock Screen and Dynamic Island." }
                        catch { note = error.localizedDescription }
                    }
                }
            } label: {
                Label(tracking ? "Stop tracking" : "Track on Lock Screen", systemImage: tracking ? "xmark.circle" : "iphone.badge.play")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            Button { Task { await addToHome(leg) } } label: {
                Label("Add to Home", systemImage: "plus").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
        }
        .controlSize(.large)
    }

    private func details(_ leg: Leg) -> some View {
        VStack(spacing: 0) {
            row("Departs", [leg.gates?.depTerminal.map { "Terminal \($0)" }, leg.gates?.depGate.map { "Gate \($0)" }])
            row("Arrives", [leg.gates?.arrTerminal.map { "Terminal \($0)" }, leg.gates?.arrGate.map { "Gate \($0)" }])
            row("Bags", [leg.gates?.baggage.map { "Belt \($0)" }])
            row("Plane", [leg.aircraft?.name ?? leg.aircraft?.type, leg.aircraft?.reg])
            if let p = leg.position {
                row("Now", [p.altFt.map { "\(Int($0).formatted()) ft" }, p.speedKt.map { "\(Int($0)) kt" }])
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 6)
        .background(Theme.card, in: .rect(cornerRadius: 24))
    }

    @ViewBuilder private func row(_ label: String, _ parts: [String?]) -> some View {
        let text = parts.compactMap { $0 }.joined(separator: " · ")
        if !text.isEmpty {
            HStack {
                Text(label).foregroundStyle(.secondary)
                Spacer()
                Text(text).fontWeight(.semibold).multilineTextAlignment(.trailing)
            }
            .padding(.vertical, 12)
        }
    }

    /// Adds this flight as a new trip (or option) on Home, through the same synced list the website uses.
    private func addToHome(_ leg: Leg) async {
        do {
            let raw = try await API.shared.json("api/sync", ["have": ""]) as? [String: Any]
            let lists = raw?["lists"] as? [String: Any]
            var plans = ((lists?["plans"] as? [String: Any])?["v"] as? [[String: Any]]) ?? []
            var seg: [String: Any] = ["flight": ref.flight, "airline": leg.airline, "dep": leg.dep, "arr": leg.arr, "date": ref.date]
            if let t = leg.depScheduled { seg["time"] = t }
            if let t = leg.arrScheduled { seg["arrTime"] = t }
            if let v = leg.depAbs { seg["depAbs"] = v }
            if let v = leg.arrAbs { seg["arrAbs"] = v }
            if let d = leg.times?.schedArr?.date { seg["arrDate"] = d }
            if let a = leg.aircraft?.type { seg["aircraft"] = a }
            let key = "\(leg.dep)|\(leg.arr)|\(ref.date)"
            if let i = plans.firstIndex(where: { ($0["key"] as? String) == key }) {
                var options = plans[i]["options"] as? [[String: Any]] ?? []
                let exists = options.contains { (($0["segments"] as? [[String: Any]]) ?? []).map { $0["flight"] as? String ?? "" } == [ref.flight] }
                if exists { note = "\(ref.flight) is already on Home."; return }
                options.append(["segments": [seg]])
                plans[i]["options"] = options
            } else {
                plans.append(["key": key, "title": "\(leg.dep) to \(leg.arr), \(Day.pretty(ref.date))", "options": [["segments": [seg]]]])
                plans.sort { (($0["key"] as? String) ?? "").suffix(10) < (($1["key"] as? String) ?? "").suffix(10) }
            }
            let _: Empty = try await API.shared.send("api/sync/plans", method: "PUT", body: ["v": plans])
            note = "Added \(ref.flight) to Home."
        } catch { note = error.localizedDescription }
    }
}

/// Apple Maps: the great-circle route, both airports, and the plane (live position, else by the clock).
struct FlightMap: View {
    let leg: Leg
    let dep: Airport
    let arr: Airport

    var body: some View {
        Map(initialPosition: .rect(region)) {
            MapPolyline(coordinates: [dep.coordinate, arr.coordinate], contourStyle: .geodesic)
                .stroke(Color.accentColor.opacity(0.9), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [2, 7]))
            Annotation(dep.code, coordinate: dep.coordinate) { dot }
            Annotation(arr.code, coordinate: arr.coordinate) { dot }
            if let plane = planeSpot {
                Annotation("", coordinate: plane, anchor: .center) {
                    Image(systemName: "airplane")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(radius: 3)
                        .rotationEffect(.degrees(heading - 90))
                }
            }
        }
        .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
        .mapControlVisibility(.hidden)
    }

    private var dot: some View {
        Circle().fill(Color.accentColor).frame(width: 12, height: 12).overlay(Circle().stroke(.white, lineWidth: 2.5))
    }

    private var region: MKMapRect {
        let a = MKMapPoint(dep.coordinate), b = MKMapPoint(arr.coordinate)
        let r = MKMapRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        let padX = max(r.width * 0.25, 200_000), padY = max(r.height * 0.35, 200_000)
        return r.insetBy(dx: -padX, dy: -padY)
    }

    private var planeSpot: CLLocationCoordinate2D? {
        if let p = leg.position { return CLLocationCoordinate2D(latitude: p.lat, longitude: p.lng) }
        let f = leg.progress
        guard leg.phase == "enroute", f > 0, f < 1 else { return nil }
        return Geo.along(dep.coordinate, arr.coordinate, f)
    }

    private var heading: Double {
        if let h = leg.position?.heading { return h }
        let here = planeSpot ?? dep.coordinate
        return Geo.bearing(here, arr.coordinate)
    }
}

enum Geo {
    private static func rad(_ d: Double) -> Double { d * .pi / 180 }
    private static func deg(_ r: Double) -> Double { r * 180 / .pi }

    /// The point a fraction f of the way along the great circle from a to b.
    static func along(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D, _ f: Double) -> CLLocationCoordinate2D {
        let φ1 = rad(a.latitude), λ1 = rad(a.longitude), φ2 = rad(b.latitude), λ2 = rad(b.longitude)
        let d = 2 * asin(sqrt(pow(sin((φ2 - φ1) / 2), 2) + cos(φ1) * cos(φ2) * pow(sin((λ2 - λ1) / 2), 2)))
        guard d > 0 else { return a }
        let A = sin((1 - f) * d) / sin(d), B = sin(f * d) / sin(d)
        let x = A * cos(φ1) * cos(λ1) + B * cos(φ2) * cos(λ2)
        let y = A * cos(φ1) * sin(λ1) + B * cos(φ2) * sin(λ2)
        let z = A * sin(φ1) + B * sin(φ2)
        return CLLocationCoordinate2D(latitude: deg(atan2(z, sqrt(x * x + y * y))), longitude: deg(atan2(y, x)))
    }

    static func bearing(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let φ1 = rad(a.latitude), φ2 = rad(b.latitude), Δλ = rad(b.longitude - a.longitude)
        let y = sin(Δλ) * cos(φ2)
        let x = cos(φ1) * sin(φ2) - sin(φ1) * cos(φ2) * cos(Δλ)
        return (deg(atan2(y, x)) + 360).truncatingRemainder(dividingBy: 360)
    }
}
