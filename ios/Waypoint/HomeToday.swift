import SwiftUI
import UIKit

// Home on travel day and for regular routes (Dec 2026, the user asked for these): the board's "now" part,
// commutes, a plan for the night if standby doesn't work out, the carry-on tip and packing tips from the weather.

// MARK: - The board's "now" part

/// Under the next-departure board from 12 hours before the next first-choice flight until it leaves: the boarding
/// countdown, the gate (tap to copy), the newest shared loads and when the backup leaves. Live status only in the
/// live window, through the same 5-minute FlightCache; loads from the shared feed (one fetch a minute at most).
struct NowStrip: View {
    let seg: Segment
    let backup: Segment?
    /// Live gates by "flight|date", handed up to the board for VoiceOver's sentence.
    @Binding var gates: [String: String]
    /// The live report, kept with its flight: when the next flight changes, the last one's gate and countdown never
    /// show for the new one (they did when the new one wasn't in its live window yet).
    @State private var live: KeyedLeg?
    @State private var loads: String?
    private let amber = Color(red: 0.94, green: 0.69, blue: 0.35)
    private var leg: Leg? { live?.of(seg) }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { ctx in
            let now = ctx.date.timeIntervalSince1970 * 1000
            let dep = leg?.depAbs ?? seg.depAbs ?? now
            let board = dep - Double(boardingLead(leg?.aircraft?.type ?? leg?.aircraft?.name)) * 60000
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    line("clock", countdown(now: now, board: board, dep: dep), tint: now >= board - 15 * 60000 ? amber : Theme.boardInk)
                    Spacer(minLength: 6)
                    gate
                }
                line("bubble.left.and.bubble.right", loads ?? "No loads shared for \(seg.flight) yet", tint: loads == nil ? Theme.boardDim : Theme.boardInk)
                if let b = backup {
                    line("arrow.triangle.branch", "Backup \(b.flight)" + (b.time.map { " leaves \(Clock.show($0))" } ?? ""), tint: Theme.boardDim)
                }
            }
        }
        .task(id: seg) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .wpLiveRefreshed)) { _ in Task { await load() } }
        // A newer report for this flight came in (Home's rows look again every 5 minutes): follow it, no lookup here.
        .onReceive(NotificationCenter.default.publisher(for: .wpFlightCached)) { n in
            guard (n.object as? String) == "\(seg.flight)|\(seg.date)" else { return }
            Task {
                if let k = await FlightCache.live(seg, lookup: false), k != live { live = k }
                publishGate()
            }
        }
    }

    private func line(_ icon: String, _ text: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold)).frame(width: 18)
            // Two lines rather than "…": the countdown and the loads line are never cut off.
            // Even-width digits: the countdown ticks without the words after it shifting.
            Text(text).font(.system(size: 14.5, weight: .medium)).monospacedDigit().lineLimit(2).minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(tint)
    }

    @ViewBuilder private var gate: some View {
        if let g = leg?.gates?.depGate {
            HStack(spacing: 8) {
                // The gate it had before, crossed out, beside the new one.
                GateWas(was: GateMemory.was(g, flight: seg.flight, date: seg.date, airport: seg.dep), dim: Theme.boardDim)
                HStack(spacing: 6) {
                    Text("GATE").font(.system(size: 10.5, weight: .semibold)).tracking(1.2).foregroundStyle(Theme.boardDim)
                        // Never "GAT / E" on a narrow phone (iPhone SE screenshots): the countdown beside it wraps instead.
                        .lineLimit(1).fixedSize()
                    FlapText(g).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.boardInk)
                }
                .padding(.horizontal, 10).frame(height: 30)
                .background(Color.white.opacity(0.08), in: .rect(cornerRadius: 8))
                .copyOnTap(g)
                .accessibilityLabel("Gate \(g)")
                .gateTick(g)
            }
        } else {
            Text(seg.inLiveWindow ? "Gate not posted yet" : "Gate later")
                .font(.system(size: 13)).foregroundStyle(Theme.boardDim)
        }
    }

    private func countdown(now: Double, board: Double, dep: Double) -> String {
        let doors = dep - 15 * 60000
        if now < board { return "Boarding in \(fmtDuration((board - now) / 60000))" }
        if now < doors { return "Boarding now · doors close in \(fmtDuration((doors - now) / 60000))" }
        if now < dep { return "Doors closing · leaves in \(fmtDuration((dep - now) / 60000))" }
        return "Leaving now"
    }

    /// The gate, handed up to the board for VoiceOver's sentence.
    private func publishGate() {
        let key = "\(seg.flight)|\(seg.date)"
        if gates[key] != leg?.gates?.depGate { gates[key] = leg?.gates?.depGate }
    }

    private func load() async {
        let k = await FlightCache.live(seg)
        if k != live { live = k }
        publishGate()
        if let r = await LoadsFeed.shared.request(flight: seg.flight, date: seg.date, dep: seg.dep), let a = r.answers.last {
            let seats = [a.first, a.comfort, a.main].compactMap { $0 }
            if !seats.isEmpty {
                var s = "\(seats.reduce(0, +)) open" + (a.standby.map { " · \($0) on standby" } ?? "")
                if let at = a.at { s += " · \(ago(at))" }
                loads = s
            }
        }
    }

    private func ago(_ ms: Double) -> String {
        let m = Int((Date().timeIntervalSince1970 * 1000 - ms) / 60000)
        return m < 1 ? "just now" : m < 60 ? "\(m) min ago" : "\(m / 60)h ago"
    }
}

// MARK: - Commutes

/// A route someone flies again and again (Dec 2026): saved on the account (prefs commutes, so the website and other
/// devices have it too). Home shows the next few nonstop flights on its days without adding them as trips.
struct Commute: Identifiable, Hashable, Decodable {
    var id: String
    var from: String
    var to: String
    var days: [Int] // 0 = Sunday
    var after: String // "HH:MM" or ""
    var label: String

    init(from: String, to: String, days: [Int], after: String = "", label: String = "") {
        id = "c" + String(Int(Date().timeIntervalSince1970 * 1000), radix: 36)
        self.from = from; self.to = to; self.days = days; self.after = after; self.label = label
    }

    enum CodingKeys: String, CodingKey { case id, from, to, days, after, label }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.str(.id) ?? UUID().uuidString
        from = c.str(.from) ?? ""
        to = c.str(.to) ?? ""
        days = (try? c.decode([Int].self, forKey: .days)) ?? [0, 1, 2, 3, 4, 5, 6]
        after = c.str(.after) ?? ""
        label = c.str(.label) ?? ""
    }

    var json: [String: Any] { ["id": id, "from": from, "to": to, "days": days, "after": after, "label": label] }

    /// "Weekdays · after 7:00 AM"
    var daysText: String {
        let names = Calendar.current.shortWeekdaySymbols
        let set = Set(days)
        let d: String
        if set.count == 7 { d = "Every day" }
        else if set == [1, 2, 3, 4, 5] { d = "Weekdays" }
        else if set == [0, 6] { d = "Weekends" }
        else { d = days.sorted().compactMap { names.indices.contains($0) ? names[$0] : nil }.joined(separator: ", ") }
        return after.isEmpty ? d : "\(d) · after \(Clock.show(after))"
    }

    /// The next day this commute runs (today until 9 PM), within a week.
    var next: (iso: String, label: String)? {
        let cal = Calendar.current
        let now = Date()
        for k in 0..<8 {
            guard let d = cal.date(byAdding: .day, value: k, to: now) else { continue }
            guard days.contains(cal.component(.weekday, from: d) - 1) else { continue }
            if k == 0 && cal.component(.hour, from: now) >= 21 { continue }
            return (Day.iso.string(from: d), k == 0 ? "Today" : k == 1 ? "Tomorrow" : d.formatted(.dateTime.weekday(.wide)))
        }
        return nil
    }
}

/// The account's commutes (GET / PUT /api/prefs).
@MainActor
final class Commutes: ObservableObject {
    static let shared = Commutes()
    @Published private(set) var list: [Commute] = []
    private var at: Date?
    private struct Reply: Decodable { let commutes: [Lossy<Commute>]? }

    func load(force: Bool = false) async {
        if !force, let at, Date().timeIntervalSince(at) < 300 { return }
        guard let r: Reply = try? await API.shared.get("api/prefs") else { return }
        // Only a real change is published: Routes and Home watch this list, and the same list again would redraw them.
        let next = (r.commutes ?? []).compactMap(\.value)
        if next != list { list = next }
        at = Date()
    }

    /// Signed out: the next person to sign in here never sees (or saves) this person's commutes.
    func forget() { list = []; at = nil }

    /// Changes the account's own newest list. The one shown may be old, or not loaded yet (no signal for a moment),
    /// and saving that would delete the commutes it's missing.
    private func change(_ edit: (inout [Commute]) throws -> Void) async throws {
        let now: Reply = try await API.shared.get("api/prefs")
        var next = (now.commutes ?? []).compactMap(\.value)
        try edit(&next)
        let r: Reply = try await API.shared.send("api/prefs", method: "PUT", body: ["commutes": next.map(\.json)])
        list = (r.commutes ?? []).compactMap(\.value)
        at = Date()
    }

    /// Adds or changes one; returns an error message, or nil when it's saved.
    func upsert(_ c: Commute) async -> String? {
        do {
            try await change { next in
                if let i = next.firstIndex(where: { $0.id == c.id }) { next[i] = c } else {
                    guard next.count < 6 else { throw APIError(message: "You can save up to 6 commutes.") }
                    next.append(c)
                }
            }
            Usage.track("commute:save")
            return nil
        } catch { return error.localizedDescription }
    }

    func remove(_ id: String) async -> String? {
        do { try await change { $0.removeAll { $0.id == id } }; return nil } catch { return error.localizedDescription }
    }

    func matching(from: String, to: String) -> Commute? { list.first { $0.from == from && $0.to == to } }
}

/// Half an hour of memory for commute lookups, so Home doesn't search again on every visit.
private enum CommuteCache {
    static var store: [String: (at: Date, legs: [ItinLeg])] = [:]
}

/// A commute on Home: the next three nonstop flights on its next day, with the standby estimate. Tap one for the
/// flight screen; "Every flight" opens Routes for that day.
struct CommuteCard: View {
    let commute: Commute
    let open: (FlightRef) -> Void
    @EnvironmentObject private var app: AppState
    @ObservedObject private var store = Commutes.shared
    @State private var legs: [ItinLeg] = []
    @State private var state = "loading"
    @State private var message: String?
    @State private var cities: [String: String] = [:]
    @State private var editing = false
    @State private var removing = false

    var body: some View {
        let day = commute.next
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("COMMUTE" + (commute.label.isEmpty ? "" : " · \(commute.label.uppercased())"))
                        .font(.system(size: 11, weight: .bold)).tracking(1.2).foregroundStyle(Color.accentColor)
                    TripHeading(from: cities[commute.from] ?? commute.from, to: cities[commute.to] ?? commute.to, codes: "", size: 19)
                    Text(day.map { "\($0.label) · next nonstop flights" } ?? commute.daysText)
                        .font(.subheadline).foregroundStyle(Theme.ink2)
                }
                Spacer(minLength: 6)
                WPMenu("\(commute.from) → \(commute.to)", actions: {
                    [WPAction("Edit days and time", icon: "calendar") { editing = true },
                     WPAction("Remove this commute", icon: "trash", destructive: true) { removing = true }]
                }) {
                    MoreDots()
                }
                .accessibilityLabel("More for this commute")
            }
            switch state {
            case "loading":
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 8)
            case "ok":
                VStack(spacing: 0) {
                    ForEach(Array(legs.enumerated()), id: \.offset) { i, l in
                        if i > 0 { Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, 40) }
                        row(l)
                    }
                }
            default:
                Text(message ?? (day == nil ? "No commute day in the next week." : "No more nonstop flights \(day?.label == "Today" ? "today" : "that day")."))
                    .font(.subheadline).foregroundStyle(Theme.ink2)
            }
            if let day {
                Button {
                    Usage.track("commute:open")
                    app.openRoute = ["from": commute.from, "to": commute.to, "date": day.iso, "stops": "1"]
                    app.tab = .routes
                } label: {
                    Text("Every flight \(day.label == "Today" ? "today" : day.label == "Tomorrow" ? "tomorrow" : "on \(day.label)")")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.wp)
            }
        }
        .padding(16)
        .background(Theme.card, in: .rect(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.cardLine))
        .shadow(color: Theme.shadow, radius: 8, y: 3)
        .task(id: "\(commute.id)|\(day?.iso ?? "")|\(commute.after)") { await load() }
        .task(id: commute.id) {
            for c in [commute.from, commute.to] {
                if let a = await Airports.shared.get(c), !a.city.isEmpty { cities[c] = a.city }
            }
        }
        .sheet(isPresented: $editing) { CommuteEditor(start: commute, isNew: false) { await store.upsert($0) } }
        .wpActions("Remove the \(commute.from) → \(commute.to) commute?", message: "Your trips stay as they are.", isPresented: $removing) {
            [WPAction("Remove", icon: "trash", destructive: true) { Task { _ = await store.remove(commute.id) } }]
        }
    }

    private func row(_ l: ItinLeg) -> some View {
        Button { open(FlightRef(flight: l.flight, date: l.depDate, dep: l.dep)) } label: {
            HStack(spacing: 12) {
                AirlineLogo(code: l.airline ?? String(l.flight.prefix(2)), size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(l.flight).font(.system(size: 16, weight: .semibold))
                    Text("\(Clock.show(l.depTime)) → \(Clock.show(l.arrTime))").font(.subheadline).foregroundStyle(Theme.ink2)
                }
                Spacer(minLength: 6)
                if let o = Odds.estimate(date: l.depDate, time: l.depTime, aircraft: l.aircraft) {
                    Text(o.level.rawValue).font(.caption.weight(.bold))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(o.color.opacity(0.15), in: .capsule).foregroundStyle(o.color)
                }
                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }

    private func load() async {
        guard let day = commute.next else { state = "none"; return }
        let key = "\(commute.from)|\(commute.to)|\(day.iso)|\(commute.after)"
        let now = Date().timeIntervalSince1970 * 1000
        func upcoming(_ list: [ItinLeg]) -> [ItinLeg] { Array(list.filter { ($0.depAbs ?? .infinity) > now }.prefix(3)) }
        if let hit = CommuteCache.store[key], Date().timeIntervalSince(hit.at) < 1800 {
            legs = upcoming(hit.legs)
            state = legs.isEmpty ? "none" : "ok"
            return
        }
        var q: [String: String] = ["from": commute.from, "to": commute.to, "date": day.iso, "maxStops": "0",
                                   "hideDeparted": day.iso == Day.today ? "1" : "0"]
        let airline = UserDefaults.standard.string(forKey: "wp.homeAirline") ?? ""
        if airline.count == 2 { q["airline"] = airline }
        if !commute.after.isEmpty { q["after"] = commute.after }
        do {
            let r: SearchReply = try await API.shared.get("api/search", q)
            let all = r.itineraries.filter { $0.legs.count == 1 }.compactMap(\.legs.first)
                .sorted { ($0.depAbs ?? 0) < ($1.depAbs ?? 0) }
            CommuteCache.store[key] = (Date(), Array(all.prefix(8)))
            legs = upcoming(all)
            state = legs.isEmpty ? "none" : "ok"
            message = nil
        } catch {
            state = "error"
            message = error.localizedDescription
        }
    }
}

/// Save or change a commute: the route, its days, and "leaving after".
struct CommuteEditor: View {
    let isNew: Bool
    let save: (Commute) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var c: Commute
    @State private var useAfter: Bool
    @State private var after: Date
    @State private var busy = false
    @State private var error: String?

    init(start: Commute, isNew: Bool, save: @escaping (Commute) async -> String?) {
        self.isNew = isNew
        self.save = save
        _c = State(initialValue: start)
        _useAfter = State(initialValue: !start.after.isEmpty)
        let p = start.after.split(separator: ":").compactMap { Int($0) }
        _after = State(initialValue: Calendar.current.date(bySettingHour: p.first ?? 7, minute: p.count > 1 ? p[1] : 0, second: 0, of: Date()) ?? Date())
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Panel(title: "Route") {
                        HStack(alignment: .bottom, spacing: 8) {
                            box("From", text: $c.from)
                            Button {
                                let f = c.from
                                c.from = c.to
                                c.to = f
                            } label: {
                                Image(systemName: "arrow.left.arrow.right").font(.subheadline.weight(.semibold)).frame(width: 32, height: 50)
                            }
                            .buttonStyle(.plain).foregroundStyle(Color.accentColor)
                            .accessibilityLabel("Swap From and To")
                            box("To", text: $c.to)
                        }
                        TextField("Name (optional), like Work", text: $c.label).fieldBox()
                    }
                    Panel(title: "Days") {
                        HStack(spacing: 6) {
                            ForEach(0..<7, id: \.self) { d in
                                let on = c.days.contains(d)
                                Button {
                                    if on { c.days.removeAll { $0 == d } } else { c.days = (c.days + [d]).sorted() }
                                } label: {
                                    Text(String(Calendar.current.veryShortWeekdaySymbols[d]))
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity).frame(height: 40)
                                        .foregroundStyle(on ? Color.white : Color.primary)
                                        .background(on ? Color.accentColor : Theme.sunken, in: .rect(cornerRadius: 10))
                                }
                                .buttonStyle(PressStyle(scale: 0.94))
                                .accessibilityLabel(Calendar.current.weekdaySymbols[d])
                                .accessibilityAddTraits(on ? .isSelected : [])
                            }
                        }
                        Toggle("Leaving after", isOn: $useAfter.animation(.wpSpring))
                        if useAfter { DatePicker("Time", selection: $after, displayedComponents: .hourAndMinute) }
                        Text("On these days Home shows the next three nonstop flights with the standby estimate. Nothing is added to your trips.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let error { Text(error).font(.footnote).foregroundStyle(Theme.bad) }
                }
                .padding(16)
            }
            .screen()
            .navigationTitle(isNew ? "Save as a commute" : "Edit commute")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }.sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "Saving…" : "Save") { Task { await commit() } }.fontWeight(.semibold).disabled(busy)
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
    }

    private func box(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            TextField(label == "From" ? "ATL" : "LGA", text: Binding(get: { text.wrappedValue }, set: {
                text.wrappedValue = String($0.uppercased().filter(\.isLetter).prefix(3))
            }))
            .textInputAutocapitalization(.characters).autocorrectionDisabled()
            .font(.title3.weight(.semibold)).fieldBox()
        }
    }

    private func commit() async {
        var x = c
        x.from = x.from.uppercased(); x.to = x.to.uppercased()
        guard x.from.count == 3, x.to.count == 3, x.from != x.to else { error = "Enter two different 3-letter airport codes."; return }
        guard !x.days.isEmpty else { error = "Pick at least one day."; return }
        let f = DateFormatter(); f.dateFormat = "HH:mm"; f.locale = Locale(identifier: "en_US_POSIX")
        x.after = useAfter ? f.string(from: after) : ""
        x.label = String(x.label.trimmingCharacters(in: .whitespaces).prefix(30))
        busy = true
        let e = await save(x)
        busy = false
        if let e { error = e } else { Haptic.success(); dismiss() }
    }
}

/// Settings → Commutes: add, change or remove them.
struct CommutesPanel: View {
    @ObservedObject private var store = Commutes.shared
    @AppStorage("wp.homeAirport") private var home = ""
    @State private var editing: Commute?
    @State private var adding = false
    @State private var removing: Commute?

    var body: some View {
        Panel(title: "Commutes") {
            if store.list.isEmpty {
                Text("Fly the same route often? Save it as a commute (here, or under a Routes search) and Home shows the next flights on your days.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(store.list) { c in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(c.from) → \(c.to)" + (c.label.isEmpty ? "" : " · \(c.label)")).font(.headline)
                        Text(c.daysText).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Edit") { editing = c }.buttonStyle(.wp)
                    Button { removing = c } label: { Image(systemName: "trash") }.buttonStyle(.wp)
                        .accessibilityLabel("Remove \(c.from) to \(c.to)")
                }
            }
            Button { adding = true } label: { Label("Add a commute", systemImage: "plus").frame(maxWidth: .infinity) }.buttonStyle(.wp)
        }
        .task { await store.load() }
        .sheet(item: $editing) { c in CommuteEditor(start: c, isNew: false) { await store.upsert($0) } }
        .sheet(isPresented: $adding) {
            CommuteEditor(start: Commute(from: home.uppercased(), to: "", days: [1, 2, 3, 4, 5]), isNew: true) { await store.upsert($0) }
        }
        .wpActions(item: $removing, title: { "Remove the \($0.from) → \($0.to) commute?" }) { c in
            [WPAction("Remove", icon: "trash", destructive: true) { Task { _ = await store.remove(c.id) } }]
        }
    }
}

// MARK: - If tonight doesn't work out

extension Itin {
    /// The flights as Home's synced segments (the same fields the website saves).
    var homeSegments: [[String: Any]] {
        legs.map { l in
            var s: [String: Any] = ["flight": l.flight, "airline": l.airline ?? String(l.flight.prefix(2)), "dep": l.dep, "arr": l.arr,
                                    "date": l.depDate, "time": l.depTime, "arrTime": l.arrTime]
            if let v = l.depAbs { s["depAbs"] = v }
            if let v = l.arrAbs { s["arrAbs"] = v }
            if let d = l.arrDate { s["arrDate"] = d }
            if let a = l.aircraft { s["aircraft"] = a }
            return s
        }
    }
}

/// On travel day from 3 PM, while something is still to leave: tomorrow's first flights on the same route (looked up
/// only when opened), "Add as Plan C" puts one under the trip's backups, and hotels near the airport.
struct OvernightCard: View {
    let plan: Plan
    let changed: () async -> Void
    @State private var open = false
    @State private var busy = false
    @State private var list: [Itin] = []
    @State private var message: String?
    @State private var added: Set<String> = []
    @State private var airportName = ""

    static func shows(_ plan: Plan) -> Bool {
        guard plan.firstDate == Day.today, Calendar.current.component(.hour, from: Date()) >= 15 else { return false }
        let now = Date().timeIntervalSince1970 * 1000
        return plan.options.compactMap { $0.segments.first?.depAbs }.contains { $0 > now - 2 * 3600e3 }
    }

    private var from: String { plan.options.first?.segments.first?.dep ?? "" }
    private var to: String { plan.options.first?.segments.last?.arr ?? "" }
    // The calendar's next day: 24 hours on from late evening skipped a day when the clocks went forward.
    private var tomorrow: String { Day.iso.string(from: Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date().addingTimeInterval(86400)) }
    private var nextLetter: String { String(UnicodeScalar(UInt8(65 + min(plan.options.count, 25)))) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                let opening = !open
                withAnimation(.wpSpring) { open = opening }
                if opening && list.isEmpty && !busy { Task { await load() } }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "moon.stars.fill").font(.system(size: 16)).foregroundStyle(Color.accentColor)
                        .frame(width: 34, height: 34).background(Color.accentColor.opacity(0.12), in: .circle)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("If tonight doesn't work out").font(.system(size: 16, weight: .semibold))
                        Text("Tomorrow's first flights, and a hotel near \(from)").font(.subheadline).foregroundStyle(Theme.ink2)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.down").font(.footnote.weight(.bold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            if open {
                VStack(alignment: .leading, spacing: 10) {
                    if busy { ProgressView().frame(maxWidth: .infinity) }
                    ForEach(list) { it in row(it) }
                    if let message { Text(message).font(.footnote).foregroundStyle(Theme.ink2) }
                    Button { openHotels() } label: {
                        Label("Hotels near \(from) tonight", systemImage: "bed.double.fill").font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.wp)
                    Text("Adding a flight keeps your other plans. Hotels open on Expedia.").font(.caption).foregroundStyle(.secondary)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(14)
        .background(Theme.card, in: .rect(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.cardLine))
        .shadow(color: Theme.shadow, radius: 8, y: 3)
        .task(id: from) { airportName = await Airports.shared.get(from)?.name ?? "" }
    }

    private func row(_ it: Itin) -> some View {
        let first = it.legs.first, last = it.legs.last
        let done = added.contains(it.id)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(it.legs.map(\.flight).joined(separator: " + ")).font(.system(size: 15.5, weight: .semibold))
                Text("\(first.map { Clock.show($0.depTime) } ?? "") → \(last.map { Clock.show($0.arrTime) } ?? "") · \(it.stops == 0 ? "Nonstop" : "\(it.stops) stop\(it.stops == 1 ? "" : "s")")")
                    .font(.subheadline).foregroundStyle(Theme.ink2)
            }
            Spacer(minLength: 6)
            Button(done ? "Added" : "Add as Plan \(nextLetter)") { Task { await add(it) } }
                .buttonStyle(.wp).disabled(done || busy)
        }
    }

    private func load() async {
        busy = true; message = nil
        defer { busy = false }
        Usage.track("home:overnight")
        var q = ["from": from, "to": to, "date": tomorrow, "maxStops": "1", "hideDeparted": "0"]
        if let a = plan.options.first?.segments.first?.airlineCode, a.count == 2 { q["airline"] = a }
        do {
            let r: SearchReply = try await API.shared.get("api/search", q)
            list = Array(r.itineraries.sorted { ($0.legs.first?.depAbs ?? 0) < ($1.legs.first?.depAbs ?? 0) }.prefix(3))
            if list.isEmpty { message = "No flights found tomorrow from \(from) to \(to)." }
        } catch { message = error.localizedDescription }
    }

    private func add(_ it: Itin) async {
        let segs = it.homeSegments
        do {
            try await SyncEdit.trip(plan.key) { p in
                var o = (p["options"] as? [[String: Any]]) ?? []
                o.append(["segments": segs])
                p["options"] = o
                return true
            }
            added.insert(it.id)
            Haptic.success()
            await changed()
        } catch { message = error.localizedDescription }
    }

    private func openHotels() {
        var c = URLComponents(string: "https://www.expedia.com/Hotel-Search")!
        c.queryItems = [
            .init(name: "destination", value: airportName.isEmpty ? "\(from) airport" : "\(airportName) (\(from))"),
            .init(name: "startDate", value: Day.today),
            .init(name: "endDate", value: tomorrow),
            .init(name: "adults", value: "1"),
        ]
        if let u = c.url { UIApplication.shared.open(u) }
    }
}

// MARK: - Carry-on only

/// Carry-on only: a checked bag goes on the flight it was tagged for, and with backups (or a short connection) you may
/// end up on another one. A quiet tip under trips in the next 3 days, until "Got it" (kept on this iPhone).
struct BagCheckNote: View {
    let plan: Plan
    @State private var dismissed = false
    private static let key = "wp.bagTipSeen"

    /// Why, and what "Got it" hides: a short connection is about this trip only; the backups tip, once for all trips.
    private var reason: (key: String, text: String)? {
        let segs = plan.options.first?.segments ?? []
        for (a, b) in zip(segs, segs.dropFirst()) {
            if let land = a.arrAbs, let leave = b.depAbs, (leave - land) / 60000 < 60 {
                return ("conn:\(plan.key)", "Your connection in \(a.arr) is \(max(0, Int((leave - land) / 60000))) min. A checked bag could miss it, and standby could put you on another flight than your bag.")
            }
        }
        if plan.options.count > 1 {
            return ("backups", "With backups, carry-on only is safer: a checked bag goes on one flight, and you might get on another.")
        }
        return nil
    }

    private var soon: Bool {
        let cut = Day.iso.string(from: Date().addingTimeInterval(3 * 86400))
        return plan.firstDate <= cut && plan.lastDate >= Day.today
    }

    var body: some View {
        if soon, !dismissed, let why = reason, !(UserDefaults.standard.stringArray(forKey: Self.key) ?? []).contains(why.key) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "suitcase.fill").font(.system(size: 15)).foregroundStyle(Theme.ink2)
                    .frame(width: 32, height: 32).background(Theme.sunken, in: .circle)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Carry-on only?").font(.subheadline.weight(.semibold))
                    Text(why.text).font(.footnote).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                    Button("Got it") {
                        var seen = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
                        seen.append(why.key)
                        UserDefaults.standard.set(Array(seen.suffix(60)), forKey: Self.key)
                        withAnimation(.wpSpring) { dismissed = true }
                    }
                    .font(.footnote.weight(.semibold)).padding(.top, 2)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(Theme.card, in: .rect(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.cardLine))
            .transition(.opacity)
        }
    }
}

// MARK: - Packing tips from the weather

enum Packing {
    /// Short checklist items (80 letters at most, like the website's) from the forecast where the trip lands.
    /// (Carry-on only is already in the checklist and the tip on Home, so it isn't repeated here.)
    static func tips(_ w: TripWx) -> [String] {
        var out: [String] = []
        if let t = w.tempF {
            if t < 35 { out.append("Warm coat, hat and gloves (\(Int(t))°F when you land)") }
            else if t < 55 { out.append("A warm layer or jacket (\(Int(t))°F when you land)") }
            else if t >= 85 { out.append("Sunscreen, sunglasses and light clothes (\(Int(t))°F when you land)") }
        }
        if w.storm { out.append("Storms possible: charge your phone and keep your backups handy") }
        else if let p = w.precipChance, p >= 40 { out.append("Umbrella or rain jacket (\(Int(p))% chance of rain)") }
        return out
    }

    /// "When you land in DEN: 41°F, light snow, 60% chance of rain"
    static func line(_ w: TripWx, at code: String) -> String {
        var parts: [String] = []
        if let t = w.tempF { parts.append("\(Int(t))°F") }
        if let c = w.condition, !c.isEmpty { parts.append(c.lowercased()) }
        if let p = w.precipChance, p >= 40 { parts.append("\(Int(p))% chance of rain") }
        return "When you land in \(code): " + (parts.isEmpty ? "no forecast details" : parts.joined(separator: ", "))
    }
}
