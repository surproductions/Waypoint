import SwiftUI
import UIKit
import UserNotifications

/// The website's remaining Home, flight and Map tools, native: option actions (I flew this, Got on, Move up,
/// Make first choice), checklist, travel companions, Plan B, cost estimate, phone alerts for trips on Home,
/// "Alert me" / "Remind me" / live price on a flight, a trip a companion sent, Explore and Saved trips.

// MARK: - Editing the synced lists (raw JSON, so fields the app doesn't know survive)

/// Every change goes through `change`: it reads the account's newest copy, edits that and saves it, and starts over when
/// another device saved in between (the server answers 409). Never save a list a screen is showing: one that hadn't
/// loaded (no signal for a moment) saved a single new flight over a whole logbook, and an older one undid what was
/// just changed on the website (Dec 2026).
@MainActor
enum SyncEdit {
    static func list(_ name: String) async throws -> [[String: Any]] { try await read(name).v }

    private static func read(_ name: String) async throws -> (v: [[String: Any]], at: Double) {
        let raw = try await API.shared.json("api/sync", ["have": ""]) as? [String: Any]
        guard let lists = raw?["lists"] as? [String: Any] else {
            throw APIError(message: "Waypoint sent something the app didn't understand. Try again.")
        }
        let entry = lists[name] as? [String: Any]
        return (tidy(name, entry?["v"]), (entry?["at"] as? NSNumber)?.doubleValue ?? 0)
    }

    /// The entries of a saved list, anything that isn't one left out; for trips also inside each trip (its plans, their
    /// flights, stays, companions, own checklist items). One odd item (a null, say) made `as? [[String: Any]]` fail for
    /// the whole list, so it read as empty and the next change saved over everything in it (Dec 2026).
    nonisolated static func tidy(_ name: String, _ v: Any?) -> [[String: Any]] {
        let list = objects(v) ?? []
        guard name == "plans" else { return list }
        return list.map { p in
            var p = p
            if let opts = objects(p["options"]) {
                p["options"] = opts.map { o in
                    var o = o
                    if let segs = objects(o["segments"]) { o["segments"] = segs }
                    return o
                }
            }
            for k in ["stays", "companions"] { if let l = objects(p[k]) { p[k] = l } }
            if var c = p["checklist"] as? [String: Any], let l = objects(c["custom"]) { c["custom"] = l; p["checklist"] = c }
            return p
        }
    }
    /// One list from a GET /api/sync reply, tidied; nil when the reply doesn't have it.
    nonisolated static func items(_ raw: Any?, _ name: String) -> [[String: Any]]? {
        guard let v = ((((raw as? [String: Any])?["lists"] as? [String: Any])?[name] as? [String: Any])?["v"]) as? [Any] else { return nil }
        return tidy(name, v)
    }
    private nonisolated static func objects(_ v: Any?) -> [[String: Any]]? { (v as? [Any]).map { $0.compactMap { $0 as? [String: Any] } } }

    /// Returns the list as saved. `edit` may run more than once.
    @discardableResult
    static func change(_ name: String, _ edit: (inout [[String: Any]]) throws -> Void) async throws -> [[String: Any]] {
        var tries = 0
        while true {
            let now = try await read(name)
            var v = now.v
            try edit(&v)
            if NSArray(array: v).isEqual(to: now.v) { return v }
            do {
                let _: Empty = try await API.shared.send("api/sync/\(name)", method: "PUT", body: ["v": v, "base": now.at])
                await HomeCache.put(name, v, for: AppState.uid)
                return v
            } catch let e as APIError where e.status == 409 && tries < 3 {
                tries += 1
            }
        }
    }
    /// For taking something out: the list as it was and as it is now, which is what Undo needs (Toast.removed).
    static func take(_ name: String, _ edit: (inout [[String: Any]]) throws -> Void) async throws -> (was: [[String: Any]], left: [[String: Any]]) {
        var was: [[String: Any]] = []
        let left = try await change(name) { v in was = v; try edit(&v) }
        return (was, left)
    }
    /// Change one trip on Home. Return false from `change` to delete the trip.
    static func trip(_ key: String, _ change: (inout [String: Any]) -> Bool) async throws {
        try await self.change("plans") { plans in
            guard let i = plans.firstIndex(where: { ($0["key"] as? String) == key }) else {
                throw APIError(message: "This trip isn't on Home anymore.")
            }
            var p = plans[i]
            if change(&p) { plans[i] = p } else { plans.remove(at: i) }
        }
    }
    static func rawTrip(_ key: String) async -> [String: Any]? {
        try? await list("plans").first { ($0["key"] as? String) == key }
    }
}

/// My flights entries, the same fields as the website's flownFromLeg / flownFromSeg.
enum Flown {
    static func entry(_ seg: Segment, leg: Leg?) -> [String: Any] {
        let ac = leg?.aircraft
        var e: [String: Any] = [
            "flight": seg.flight, "airline": seg.airlineCode, "date": seg.date, "dep": seg.dep, "arr": seg.arr,
            "time": leg?.airlineSchedule?.schedDep ?? seg.time ?? "", "arrTime": leg?.airlineSchedule?.schedArr ?? seg.arrTime ?? "",
            "aircraft": ["type": ac?.type ?? "", "name": ac?.name ?? "", "reg": ac?.reg ?? "", "engine": ac?.engine ?? ""],
            "added": Date().timeIntervalSince1970 * 1000,
        ]
        if let d = leg?.duration { e["duration"] = d }
        else if let a = seg.depAbs, let b = seg.arrAbs { e["duration"] = ((b - a) / 60000).rounded() }
        return e
    }
    private static func id(_ d: [String: Any]) -> String { "\(d["flight"] as? String ?? "")|\(d["date"] as? String ?? "")|\(d["dep"] as? String ?? "")" }
    /// Adds the flights not saved yet; returns how many were new.
    @discardableResult static func add(_ segs: [Segment]) async throws -> Int {
        var entries: [[String: Any]] = []
        for s in segs { entries.append(entry(s, leg: try? await FlightCache.shared.leg(s.ref))) }
        var added = 0
        try await SyncEdit.change("flown") { list in
            added = 0
            for e in entries where !list.contains(where: { id($0) == id(e) }) { list.append(e); added += 1 }
        }
        if added > 0 { Usage.track("log:add") }
        return added
    }
    static func has(_ segs: [Segment]) async -> Bool {
        guard let list = try? await SyncEdit.list("flown") else { return false }
        return segs.allSatisfy { s in list.contains { id($0) == "\(s.flight)|\(s.date)|\(s.dep)" } }
    }
}

/// Redraws the views that read a mark when one changes (like ClockWatch): Got on turns your seat green at once.
@Observable
final class MarksWatch {
    static let shared = MarksWatch()
    private var version = 0
    func touch() { if Thread.isMainThread { _ = version } }
    func bump() { version += 1 }
}

/// Estimate check: "Got on" / "Didn't get on", kept on this iPhone only (never sent), like the website's marks.
enum Marks {
    static let key = "wp.marks"
    static func all() -> [String: String] {
        MarksWatch.shared.touch()
        return (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
    }
    static func get(_ s: Segment) -> String? { all()["\(s.flight)|\(s.date)"] }
    static func get(_ f: SeatFlight) -> String? { all()["\(f.flight)|\(f.date)"] }
    static func set(_ s: Segment, _ v: String?) {
        var m = all()
        m["\(s.flight)|\(s.date)"] = v
        UserDefaults.standard.set(m, forKey: key)
        // Got on: your seat turns green, on the Lock Screen too.
        Task { @MainActor in
            MarksWatch.shared.bump()
            await LiveActivities.shared.showSeats(s.seat())
        }
    }
}

// MARK: - Phone alerts for trips on Home (the website's autoAlerts, sent as Apple pushes through the bell)

enum TripAlerts {
    private static let key = "wp.appWatches" // trip key → { id, sig }
    static var on: Bool { UserDefaults.standard.object(forKey: "wp.autoAlerts") as? Bool ?? true }

    private static func stored() -> [String: [String: String]] {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: [String: String]]) ?? [:]
    }

    /// One watch per trip, kept in step with Home; watches for trips that left Home are deleted.
    static func sync(_ plans: [Plan]) async {
        var map = stored()
        let allowed = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .authorized
        let wanted = on && allowed && UserDefaults.standard.object(forKey: "wp.notify") as? Bool != false
        let keep = Set(wanted ? plans.map(\.key) : [])
        for (k, v) in map where !keep.contains(k) {
            // Not reached: kept, and tried again next time (forgotten, it went on sending alerts for a deleted trip).
            if let id = v["id"] {
                do { let _: Empty = try await API.shared.send("api/watch/\(id)", method: "DELETE") } catch { continue }
            }
            map[k] = nil
        }
        if wanted, let raw = try? await SyncEdit.list("plans") {
            for p in raw {
                guard let k = p["key"] as? String, keep.contains(k) else { continue }
                let options = (p["options"] as? [[String: Any]]) ?? []
                let sig = options.map { (($0["segments"] as? [[String: Any]]) ?? []).map { "\($0["flight"] ?? "")@\($0["date"] ?? "")" }.joined(separator: ">") }.joined(separator: "|")
                if map[k]?["sig"] == sig { continue }
                let plan: [String: Any] = ["title": p["title"] ?? k, "options": options.map { ["segments": $0["segments"] ?? []] }]
                var body: [String: Any] = ["app": true, "plan": plan]
                if let id = map[k]?["id"] { body["id"] = id }
                struct R: Decodable { let id: String }
                if let r: R = try? await API.shared.send("api/watch", body: body) { map[k] = ["id": r.id, "sig": sig] }
            }
        }
        UserDefaults.standard.set(map, forKey: key)
    }
}

// MARK: - One option's actions (the website's ••• menu and press-and-hold)

struct OptionMenu: View {
    let plan: Plan
    let index: Int
    let changed: () async -> Void
    let onRemove: () -> Void
    let onOpen: (FlightRef) -> Void
    @State private var note: String?

    private var option: TripOption { plan.options[index] }

    var body: some View {
        WPMenu(flights.joined(separator: " + "), actions: { actions }) {
            HStack(spacing: 6) {
                Image(systemName: "ellipsis")
                Text(note ?? "More").lineLimit(1)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14).frame(height: 36)
            .background(Color.secondary.opacity(0.1), in: .capsule)
        }
        .foregroundStyle(.primary)
    }

    /// The menu's choices, also used as a row's press-and-hold menu on Home.
    var actions: [WPAction] {
        var a: [WPAction] = [WPAction("I flew this", icon: "checkmark.seal") { Task { await flew() } }]
        if let s = option.segments.first {
            a.append(WPAction("Open flight details", icon: "airplane") { onOpen(s.ref) })
        }
        if plan.options.count > 1 {
            a.append(.divider)
            if index > 0 {
                a.append(WPAction("Make first choice", icon: "arrow.up.to.line") { Task { await move(to: 0) } })
                a.append(WPAction("Move up", icon: "arrow.up") { Task { await move(to: index - 1) } })
            }
            if index < plan.options.count - 1 {
                a.append(WPAction("Move down", icon: "arrow.down") { Task { await move(to: index + 1) } })
            }
        }
        a.append(.header("Did you get on? Stays on this iPhone"))
        for s in option.segments {
            // Each answers back (Dec 2026): "Got on" flips a boarding pass to CLEARED, "Didn't get on" shows the next
            // backup at once. A tap on the wrong one is taken back with Undo (the website's words).
            let was = Marks.get(s), which = option.segments.count > 1 ? " for \(s.flight)" : ""
            if was == "on" {
                a.append(WPAction("Undo “Got on”\(which)", icon: "arrow.uturn.backward") { Marks.set(s, nil) })
                continue
            }
            a.append(WPAction("Got on \(s.flight)", icon: "checkmark.circle") {
                Marks.set(s, "on")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { HomeMoments.shared.cleared = s }
            })
            if was == "off" {
                a.append(WPAction("Undo “Didn't get on”\(which)", icon: "arrow.uturn.backward") { Marks.set(s, nil) })
                continue
            }
            a.append(WPAction("Didn't get on \(s.flight)", icon: "xmark.circle") {
                Marks.set(s, "off")
                let plan = plan, index = index
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { HomeMoments.shared.missed = .init(plan: plan, index: index, seg: s) }
            })
        }
        a.append(.divider)
        a.append(WPAction("Remove", icon: "trash", destructive: true, run: onRemove))
        return a
    }

    private var flights: [String] { option.segments.map(\.flight) }

    private func flew() async {
        do {
            let n = try await Flown.add(option.segments)
            note = n > 0 ? "Saved to My flights" : "Already in My flights"
            Haptic.success()
        } catch { note = "Couldn't save" }
    }

    private func move(to j: Int) async {
        do {
            try await OptionOrder.move(plan, from: index, to: j)
            if j == 0 { Usage.track("home:planA") }
            await changed()
        } catch { note = "Couldn't move" }
    }
}

// MARK: - Plan B (the website's optionTrouble on the first choice)

/// What's wrong with Plan A, and from where to look for another way.
struct PlanTrouble: Equatable {
    let why: String
    /// Where the next search starts: the flight's own airport, or where the connection breaks.
    let from: String
    /// Nothing went wrong yet: the numbers you saw (or Waypoint's guess) say you may not get on.
    var soft = false

    /// From the live reports. look: also ask for the flights leaving soon (kept 5 minutes); else only what's here.
    static func live(_ option: TripOption, look: Bool) async -> PlanTrouble? {
        let segs = option.segments
        var legs: [Leg?] = []
        for s in segs {
            var leg = await FlightCache.shared.peek(s.ref)
            if look, s.inLiveWindow, let l = try? await FlightCache.shared.leg(s.ref) { leg = l }
            legs.append(leg)
        }
        for (k, s) in segs.enumerated() {
            guard let leg = legs[k] else { continue }
            let st = (leg.status ?? "").lowercased()
            if st.hasPrefix("cancel") { return PlanTrouble(why: "\(s.flight) is cancelled", from: s.dep) }
            let landed = ["landed", "arrived"].contains(st)
            let flying = landed || ["active", "en-route", "started"].contains(st)
            // Against the next flight's own live departure: it is often late too (same storm, same airport), and its
            // timetable time called two flights an hour late each a missed connection.
            if k + 1 < segs.count, let lands = leg.arrAbs, let leaves = legs[k + 1]?.depAbs ?? segs[k + 1].depAbs, leaves < lands {
                return PlanTrouble(why: "the connection in \(s.arr) will likely be missed", from: s.arr)
            }
            if landed { continue }
            let late = (flying ? leg.times?.arrDelay : leg.times?.depDelay) ?? 0
            if late >= 30 {
                return PlanTrouble(why: flying ? "\(s.flight) is landing \(Clock.span(late)) late" : "\(s.flight) is \(Clock.span(late)) late", from: s.dep)
            }
        }
        return nil
    }

    /// From the seats: "DL456 is 3 seats short", "DL456 has no open seats", or "DL456 looks Heavy for standby".
    @MainActor
    static func seats(_ option: TripOption) -> PlanTrouble? {
        for s in option.segments {
            let f = s.seat()
            guard s.depAbs != nil, !f.left else { continue }
            if let n = Seen.shared.numbers(f) {
                let c = n.chance
                if c.tone == .bad { return PlanTrouble(why: "\(s.flight) \(c.text.hasSuffix("short") ? "is" : "has") \(c.text)", from: s.dep, soft: true) }
            } else if f.guess == .heavy {
                return PlanTrouble(why: "\(s.flight) looks Heavy for standby", from: s.dep, soft: true)
            }
        }
        return nil
    }
}

/// Under a trip whose first choice is in trouble: what happened, the next backup by name, and the next ways there.
/// `trouble` comes from the trip (TripSection), which keeps it up to date: a box that isn't on screen yet can't look.
struct PlanBBox: View {
    let plan: Plan
    let trouble: PlanTrouble?
    @EnvironmentObject private var app: AppState

    var body: some View {
        if !plan.options.contains(where: { $0.segments.contains { Marks.get($0) == "on" } }),
           let first = plan.options.first, let t = trouble ?? PlanTrouble.seats(first), let last = first.segments.last?.arr {
            let tint = t.soft ? Color.accentColor : Theme.warn
            VStack(alignment: .leading, spacing: 8) {
                Text("Plan B").font(.subheadline.weight(.semibold)).foregroundStyle(tint)
                Text(words(t, last)).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                Button {
                    app.openRoute = ["from": t.from, "to": last, "stops": "1", "sort": "early"]
                    app.tab = .routes
                } label: {
                    Text("Next flights to \(last)").frame(maxWidth: .infinity)
                }
                .buttonStyle(.wp)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.11), in: .rect(cornerRadius: 18))
        }
    }

    private func words(_ t: PlanTrouble, _ last: String) -> String {
        let why = t.why.prefix(1).uppercased() + t.why.dropFirst()
        let now = Date().timeIntervalSince1970 * 1000
        if let b = plan.options.enumerated().dropFirst().first(where: { ($0.element.segments.first?.depAbs ?? 0) > now }),
           let s = b.element.segments.first {
            let letter = String(UnicodeScalar(UInt8(65 + min(b.offset, 25))))
            let day = s.date == plan.options.first?.segments.first?.date ? "" : " \(Day.on(s.date))"
            return "\(why). Plan \(letter) is \(s.flight)\(s.time.map { " at \(Clock.show($0))" } ?? "")\(day), or see the next ways to \(last)."
        }
        return "\(why). See the next ways to \(last)."
    }
}

// MARK: - Checklist, companions, alerts and more (the website's More ••• fold-out)

struct TripMoreSheet: View {
    let plan: Plan
    let changed: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var done: [String: Bool] = [:]
    @State private var custom: [[String: Any]] = []
    @State private var companions: [[String: Any]] = []
    @State private var newItem = ""
    @State private var email = ""
    @State private var msg: String?
    @State private var busy = false
    @State private var abroad = false
    @State private var tellWhat: String?
    @State private var tellFlight = ""
    @State private var landWx: TripWx?
    @AppStorage("wp.autoAlerts") private var autoAlerts = true

    private static let defaults: [(id: String, text: String, hours: Double, abroad: Bool)] = [
        ("list", "List for the flight on your employee travel site", 24, false),
        ("checkin", "Check in", 24, false),
        ("dress", "Check the dress code and pack light (carry-on only is easier on standby)", 18, false),
        ("docs", "Passport and any visa or entry forms", 48, true),
        ("loads", "Check loads again and pick your backups", 4, false),
        ("leave", "Leave for the airport", 2.5, false),
    ]

    private var first: Segment? { plan.options.first?.segments.first }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Panel(title: "Checklist") {
                        let items = Self.defaults.filter { !$0.abroad || abroad }.map { (id: $0.id, text: $0.text, hours: Optional($0.hours), custom: false) }
                            + custom.map { (id: $0["id"] as? String ?? "", text: $0["text"] as? String ?? "", hours: Optional<Double>.none, custom: true) }
                        Text("\(items.filter { done[$0.id] == true }.count) of \(items.count) done").font(.footnote).foregroundStyle(.secondary)
                        ForEach(items, id: \.id) { i in
                            HStack(alignment: .top, spacing: 10) {
                                Button { done[i.id] = !(done[i.id] ?? false); Task { await saveChecklist() } } label: {
                                    Image(systemName: done[i.id] == true ? "checkmark.circle.fill" : "circle")
                                        .font(.title3).foregroundStyle(done[i.id] == true ? Color.accentColor : .secondary)
                                }
                                .buttonStyle(.plain)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(i.text).strikethrough(done[i.id] == true).foregroundStyle(done[i.id] == true ? .secondary : .primary)
                                    HStack(spacing: 12) {
                                        if let h = i.hours, let d = first?.depAbs {
                                            let when = Date(timeIntervalSince1970: d / 1000 - h * 3600)
                                            Text(when.formatted(.dateTime.weekday(.abbreviated).hour().minute())).font(.caption).foregroundStyle(.secondary)
                                            if when > Date(), let url = reminderURL(hours: h, what: i.text) {
                                                Button { UIApplication.shared.open(url) } label: { Label("Calendar", systemImage: "calendar.badge.plus") }.font(.caption)
                                            }
                                        }
                                        if i.custom {
                                            Button("Remove") { custom.removeAll { ($0["id"] as? String) == i.id }; Task { await saveChecklist() } }.font(.caption)
                                        }
                                    }
                                }
                            }
                        }
                        HStack(spacing: 8) {
                            TextField("Add your own", text: $newItem).fieldBox()
                            Button("Add") {
                                let t = newItem.trimmingCharacters(in: .whitespaces)
                                guard !t.isEmpty else { return }
                                custom.append(["id": "c" + String(Int(Date().timeIntervalSince1970 * 1000), radix: 36), "text": String(t.prefix(80)), "custom": true])
                                newItem = ""
                                Task { await saveChecklist() }
                            }
                            .buttonStyle(.wp)
                        }
                    }

                    // Pack for it: the forecast where the trip lands (one cached request), as items to add to the checklist.
                    if let w = landWx, let last = plan.options.first?.segments.last {
                        Panel(title: "Pack for it") {
                            Text(Packing.line(w, at: last.arr)).font(.footnote).foregroundStyle(.secondary)
                            let tips = Packing.tips(w)
                            if tips.isEmpty {
                                Text("Nothing extra to pack for the weather.").font(.subheadline)
                            }
                            ForEach(tips, id: \.self) { t in
                                let added = custom.contains { ($0["text"] as? String) == t }
                                HStack(spacing: 10) {
                                    Image(systemName: added ? "checkmark.circle.fill" : "sun.max")
                                        .foregroundStyle(added ? Theme.ok : Theme.ink2)
                                    Text(t).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 6)
                                    if !added { Button("Add") { addTip(t) }.buttonStyle(.wp) }
                                }
                            }
                        }
                    }

                    Panel(title: "Travel companions") {
                        if !companions.isEmpty {
                            Text("Traveling with " + companions.compactMap { $0["name"] as? String }.joined(separator: ", ")).font(.subheadline)
                            HStack(spacing: 8) {
                                Button("I got on") { tellFlight = first?.flight ?? ""; tellWhat = "on" }.buttonStyle(.wpProminent)
                                Button("Didn't get on") { tellFlight = first?.flight ?? ""; tellWhat = "missed" }.buttonStyle(.wp)
                            }
                        }
                        Text(companions.isEmpty ? "Send this trip to someone you're traveling with. It lands in their notifications and one tap adds it to their Home." : "Add another companion")
                            .font(.footnote).foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            TextField("Their Waypoint email", text: $email)
                                .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled().fieldBox()
                            Button(busy ? "Sending…" : "Send") { Task { await sendCompanion() } }
                                .buttonStyle(.wpProminent).disabled(busy || !email.contains("@"))
                        }
                    }

                    Panel(title: "Notifications") {
                        Toggle("Alerts for every flight on Home", isOn: $autoAlerts)
                            .onChange(of: autoAlerts) { _, _ in Task { await changed() } }
                        Text("Delays, gate changes, cancellations and tight connections, as notifications on this iPhone. What you hear about, and quiet hours: profile picture → Notifications.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let msg { Text(msg).font(.footnote).foregroundStyle(.secondary) }
                }
                .padding(16)
            }
            .screen()
            .navigationTitle("Trip tools")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }.sharedBackgroundVisibility(.hidden) }
            .sheet(isPresented: Binding(get: { tellWhat != nil }, set: { if !$0 { tellWhat = nil } })) {
                let w = tellWhat ?? "on"
                WPPromptSheet(title: w == "on" ? "Which flight did you get on?" : "Which flight didn't you get on?",
                              message: "Your travel companions get a note in Waypoint.", placeholder: "Flight",
                              text: $tellFlight, saveTitle: "Tell them") { Task { await tell(w) } }
            }
            .task { await load() }
        }
    }

    private func reminderURL(hours: Double, what: String) -> URL? {
        guard let s = first, let d = s.depAbs else { return nil }
        let start = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: d / 1000 - hours * 3600))
        let title = "\(what): \(s.flight) \(s.dep)-\(s.arr) \(s.time.map { Clock.show($0) } ?? "")"
        let notes = "\(s.flight) departs \(s.dep) \(Day.pretty(s.date)) \(s.time.map { Clock.show($0) } ?? "") for \(s.arr). Open Waypoint or your employee travel site."
        return API.shared.url("api/ics", ["start": start, "title": title, "notes": notes, "minutes": "15"])
    }

    private func load() async {
        if let p = await SyncEdit.rawTrip(plan.key) {
            let c = p["checklist"] as? [String: Any]
            done = (c?["done"] as? [String: Bool]) ?? [:]
            custom = (c?["custom"] as? [[String: Any]]) ?? []
            companions = (p["companions"] as? [[String: Any]]) ?? []
        }
        if let a = first?.dep, let b = plan.options.first?.segments.last?.arr,
           let x = await Airports.shared.get(a), let y = await Airports.shared.get(b) {
            abroad = !x.country.isEmpty && !y.country.isEmpty && x.country != y.country
        }
        // The forecast where the first choice lands, at its landing hour (the server caches it an hour).
        if let s = plan.options.first?.segments.last, let a = s.arrAbs {
            let now = Date().timeIntervalSince1970 * 1000
            guard a > now - 3600e3, a < now + 15 * 86400e3 else { return }
            let key = "\(s.arr)@\(Int((a / 3600e3).rounded() * 3600e3))"
            if let wx: [String: Lossy<TripWx>] = try? await API.shared.get("api/trip-weather", ["at": key]) {
                withAnimation(.wpSpring) { landWx = wx[key]?.value }
            }
        }
    }

    private func addTip(_ t: String) {
        custom.append(["id": "c" + String(Int(Date().timeIntervalSince1970 * 1000), radix: 36), "text": String(t.prefix(80)), "custom": true])
        Usage.track("pack:add")
        Haptic.success()
        Task { await saveChecklist() }
    }

    private func saveChecklist() async {
        let d = done, c = custom
        do { try await SyncEdit.trip(plan.key) { p in p["checklist"] = ["done": d, "custom": c]; return true } }
        catch { msg = error.localizedDescription }
    }

    private func sendCompanion() async {
        busy = true; msg = nil
        defer { busy = false }
        struct To: Decodable { let id: String; let name: String }
        struct R: Decodable { let to: To }
        guard let raw = await SyncEdit.rawTrip(plan.key) else { msg = "This trip isn't on Home anymore."; return }
        do {
            let r: R = try await API.shared.send("api/companions/send", body: ["email": email.trimmingCharacters(in: .whitespaces), "plan": raw])
            let entry: [String: Any] = ["id": r.to.id, "name": r.to.name]
            companions = companions.filter { ($0["id"] as? String) != r.to.id } + [entry]
            let list = companions
            try await SyncEdit.trip(plan.key) { p in p["companions"] = list; return true }
            msg = "Sent to \(r.to.name). It's in their notifications."
            email = ""
            Haptic.success()
        } catch { msg = error.localizedDescription }
    }

    private func tell(_ what: String) async {
        struct R: Decodable { let sent: Int }
        do {
            let r: R = try await API.shared.send("api/companions/notify", body: [
                "to": companions.compactMap { $0["id"] as? String }, "what": what, "flight": tellFlight.uppercased().trimmingCharacters(in: .whitespaces),
            ])
            msg = "Told \(r.sent) companion\(r.sent == 1 ? "" : "s")."
        } catch { msg = error.localizedDescription }
    }
}

// MARK: - Select flights to delete (several options or whole trips at once, one confirmation)

struct SelectDeleteSheet: View {
    let plans: [Plan]
    let changed: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var picked: Set<String> = [] // "key" (whole trip) or "key#index"
    @State private var confirm = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                ForEach(plans) { p in
                    Section {
                        row("Whole trip", p.key)
                        ForEach(Array(p.options.enumerated()), id: \.offset) { i, o in
                            row(o.segments.map(\.flight).joined(separator: " + ") + (p.options.count > 1 ? (i == 0 ? " · first choice" : " · backup") : ""), "\(p.key)#\(i)")
                                .disabled(picked.contains(p.key))
                        }
                    } header: { Text(p.title ?? p.key) }
                }
                if let error { Text(error).foregroundStyle(Theme.bad) }
            }
            .wpForm()
            .navigationTitle("Select flights to delete")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }.sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .topBarTrailing) {
                    Button(picked.count == plans.count ? "None" : "Select all") {
                        picked = picked.count == plans.count ? [] : Set(plans.map(\.key))
                    }
                }.sharedBackgroundVisibility(.hidden)
            }
            .safeAreaInset(edge: .bottom) {
                Button { confirm = true } label: {
                    Text(picked.isEmpty ? "Pick what to delete" : "Delete \(picked.count)").font(.body.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity).frame(height: 50)
                        .background(picked.isEmpty ? Color.secondary.opacity(0.4) : Theme.bad, in: .rect(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(PressStyle(scale: 0.98))
                .disabled(picked.isEmpty)
                .padding(.horizontal, 16).padding(.bottom, 8)
            }
            .wpActions("Delete what you picked from Home?", isPresented: $confirm) {
                [WPAction("Delete", icon: "trash", destructive: true) { Task { await delete() } }]
            }
        }
    }

    private func row(_ title: String, _ id: String) -> some View {
        Button {
            if picked.contains(id) { picked.remove(id) } else { picked.insert(id) }
        } label: {
            HStack {
                Image(systemName: picked.contains(id) ? "checkmark.circle.fill" : "circle").foregroundStyle(Color.accentColor)
                Text(title).foregroundStyle(.primary)
            }
        }
    }

    private func delete() async {
        do {
            let r = try await SyncEdit.take("plans") { raw in
                for p in plans {
                    guard let i = raw.firstIndex(where: { ($0["key"] as? String) == p.key }) else { continue }
                    if picked.contains(p.key) { raw.remove(at: i); continue }
                    let drop = Set(p.options.indices.filter { picked.contains("\(p.key)#\($0)") }.map { OptionSig.of(p.options[$0]) })
                    guard !drop.isEmpty else { continue }
                    var o = (raw[i]["options"] as? [[String: Any]]) ?? []
                    o.removeAll { drop.contains(OptionSig.of(raw: $0)) }
                    if o.isEmpty { raw.remove(at: i) } else { raw[i]["options"] = o }
                }
            }
            Haptic.removed()
            func options(_ list: [[String: Any]]) -> Int { list.reduce(0) { $0 + (($1["options"] as? [Any])?.count ?? 0) } }
            let n = options(r.was) - options(r.left)
            Toast.shared.removedTrips("Deleted \(n) flight option\(n == 1 ? "" : "s").", back: "\(n == 1 ? "It is" : "They are") back.", was: r.was, left: r.left)
            await changed()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - Estimate check summary (Home, only when you've marked flights; never leaves the iPhone)

struct EstimateCheck: View {
    var body: some View {
        // Read here, so it's redrawn by itself when a flight is marked (MarksWatch). It used to wait for its own
        // .onAppear, which never came while there was nothing to show.
        let marks = Marks.all()
        if !marks.isEmpty {
            let on = marks.values.filter { $0 == "on" }.count
            Panel(title: "Estimate check") {
                Text("You got on \(on) of \(marks.count) flight\(marks.count == 1 ? "" : "s") you marked. Home asks after a flight leaves, or press and hold one in your trips. Kept only on this iPhone.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - A trip a companion sent (?trip=<id>)

struct SharedTripSheet: View {
    let id: String
    @Environment(\.dismiss) private var dismiss
    @State private var from: String?
    @State private var plan: [String: Any]?
    @State private var error: String?
    @State private var added = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let error { Text(error).foregroundStyle(Theme.bad) }
                    if plan == nil && error == nil { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
                    if let plan {
                        Text("\(from ?? "Someone") shared a trip with you").font(.title3.weight(.bold))
                        Text(plan["title"] as? String ?? "A trip").font(.headline)
                        ForEach(Array(((plan["options"] as? [[String: Any]]) ?? []).enumerated()), id: \.offset) { i, o in
                            Panel(title: i == 0 ? "Plan A · First choice" : "Plan \(String(UnicodeScalar(UInt8(65 + min(i, 25)))))") {
                                ForEach(Array(((o["segments"] as? [[String: Any]]) ?? []).enumerated()), id: \.offset) { _, s in
                                    Text("\(s["flight"] as? String ?? "") · \(s["dep"] as? String ?? "") → \(s["arr"] as? String ?? "") · \(Day.label(s["date"] as? String ?? ""))\((s["time"] as? String).map { " · " + Clock.show($0) } ?? "")")
                                }
                            }
                        }
                        Button { Task { await add() } } label: {
                            Text(added ? "In your trips" : "Add to trips").font(.headline).frame(maxWidth: .infinity).frame(height: 30)
                        }
                        .buttonStyle(.wpProminent).disabled(added)
                    }
                }
                .padding(16)
            }
            .screen()
            .navigationTitle("Shared trip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }.sharedBackgroundVisibility(.hidden) }
            .task { await load() }
        }
    }

    private func load() async {
        do {
            let raw = try await API.shared.json("api/companions/trip/\(id)") as? [String: Any]
            from = (raw?["from"] as? [String: Any])?["name"] as? String
            plan = raw?["plan"] as? [String: Any]
        } catch { self.error = error.localizedDescription }
    }

    private func add() async {
        guard var p = plan else { return }
        do {
            // A trip's key is "first airport|last airport|first date" (the website sorts trips by the date at its end).
            let segs = ((p["options"] as? [[String: Any]])?.first?["segments"] as? [[String: Any]]) ?? []
            let made = [segs.first?["dep"], segs.last?["arr"], segs.first?["date"]].compactMap { $0 as? String }
            let given = (p["key"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let key = given ?? (made.count == 3 ? made.joined(separator: "|") : UUID().uuidString)
            p["key"] = key
            let trip = p
            try await SyncEdit.change("plans") { plans in
                if !plans.contains(where: { ($0["key"] as? String) == key }) { plans.append(trip) }
            }
            added = true
            Haptic.success()
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - Flight screen extras: I flew this, Alert me, Remind me, live price + price watch

struct FlightExtras: View {
    let ref: FlightRef
    let leg: Leg
    @State private var note: String?
    @State private var flown = false
    @State private var alertOn = false
    /// "Check the ticket price" was picked from the menu.
    @State private var priceAsked = false
    @AppStorage(ServerHas.livePricesKey) private var livePrices = false
    private static let alertsKey = "wp.flightAlerts" // flight|date → watch id

    private var seg: [String: Any] {
        var s: [String: Any] = ["flight": ref.flight, "airline": leg.airline, "dep": leg.dep, "arr": leg.arr, "date": ref.date]
        if let t = leg.depScheduled { s["time"] = t }
        if let v = leg.depAbs { s["depAbs"] = v }
        if let v = leg.arrAbs { s["arrAbs"] = v }
        return s
    }
    private var future: Bool { leg.depAbs.map { $0 > Date().timeIntervalSince1970 * 1000 } ?? true }
    private var k: String { "\(ref.flight)|\(ref.date)" }

    /// Lock Screen tracking, Add to Home and the seat map belong to the flight screen; it hands them in so all the
    /// small actions sit in one row of four (the rest under More) instead of a stack of wide buttons.
    var tracking = false
    /// When a card planned by itself shows up on the Lock Screen (a tap starts it now).
    var planned: Date? = nil
    var onTrack: (() -> Void)?
    var onAdd: (() -> Void)?
    var seatMap: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if let onTrack, future {
                    chip(tracking ? "Tracking" : planned.map { "Starts \(Clock.show(Self.hm.string(from: $0)))" } ?? "Lock Screen",
                         tracking ? "iphone.badge.checkmark" : "iphone.badge.play", on: tracking, onTrack)
                }
                if let onAdd { chip("Add to trips", "plus", onAdd) }
                if future {
                    chip(alertOn ? "Alerts on" : "Alert me", alertOn ? "bell.fill" : "bell", on: alertOn) { Task { await toggleAlert() } }
                    if onAdd == nil { chip("Remind me", "calendar.badge.plus") { remind() } }
                } else {
                    chip(flown ? "Flown" : "I flew this", flown ? "checkmark.seal.fill" : "checkmark.seal", on: flown) { Task { await flew() } }
                }
                WPMenu(actions: {
                    var a: [WPAction] = []
                    if future {
                        a.append(WPAction(flown ? "In My flights" : "I flew this", icon: "checkmark.seal") { Task { await flew() } })
                        if onAdd != nil { a.append(WPAction("Remind me (calendar)", icon: "calendar.badge.plus") { remind() }) }
                        if let seatMap { a.append(WPAction("See the seat map", icon: "square.grid.3x3", run: seatMap)) }
                        if livePrices { a.append(WPAction("Check the ticket price (paid fare)", icon: "ticket") { withAnimation(.wpSpring) { priceAsked = true } }) }
                    } else {
                        a.append(WPAction("Remind me (calendar)", icon: "calendar.badge.plus") { remind() })
                    }
                    return a
                }) {
                    chipFace("More", "ellipsis", on: false)
                }
                .buttonStyle(PressStyle(scale: 0.95))
            }
            if priceAsked { LivePrice(dep: leg.dep, arr: leg.arr, date: ref.date, flights: [ref.flight], asked: true).padding(.top, 2) }
            if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
        }
        .task {
            let s = Segment.make(seg)
            if let s { flown = await Flown.has([s]) }
            alertOn = (UserDefaults.standard.dictionary(forKey: Self.alertsKey) as? [String: String])?[k] != nil
        }
    }

    private static let hm: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()

    private func chipFace(_ t: String, _ icon: String, on: Bool) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon).font(.wp(17, weight: .semibold))
                // Colorful: the icon in its own colour (IconPaint), the words stay ink.
                .foregroundStyle(on ? Color.white : IconPaint.tint(icon) ?? Color.primary)
            // Two lines with large text ("Lock / Screen"), never cut off.
            Text(t).font(.caption2.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
                .minimumScaleFactor(0.85).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(on ? Color.white : Color.primary)
        .padding(.horizontal, 6).padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 56)
        .background(on ? Color.accentColor : Theme.sunken, in: .rect(cornerRadius: 12))
        .contentShape(.rect)
    }

    private func chip(_ t: String, _ icon: String, on: Bool = false, _ a: @escaping () -> Void) -> some View {
        Button(action: a) { chipFace(t, icon, on: on) }
            .buttonStyle(PressStyle(scale: 0.95))
            .accessibilityLabel(t)
    }

    private func flew() async {
        guard let s = Segment.make(seg) else { return }
        do { let n = try await Flown.add([s]); flown = true; note = n > 0 ? "Saved to My flights." : "Already in My flights."; Haptic.success() }
        catch { note = error.localizedDescription }
    }

    private func toggleAlert() async {
        var map = (UserDefaults.standard.dictionary(forKey: Self.alertsKey) as? [String: String]) ?? [:]
        if let id = map[k] {
            do { let _: Empty = try await API.shared.send("api/watch/\(id)", method: "DELETE") }
            catch { note = "Couldn't turn the alerts off. " + error.localizedDescription; return }
            map[k] = nil; alertOn = false; note = "Alerts for \(ref.flight) are off."
        } else {
            let ok = await Notifications.shared.status() == .authorized
            if !ok { note = "Turn on notifications first: profile picture → Notifications."; return }
            struct R: Decodable { let id: String }
            do {
                let r: R = try await API.shared.send("api/watch", body: ["app": true, "plan": ["title": "\(ref.flight) \(leg.dep)→\(leg.arr)", "options": [["segments": [seg]]]]])
                map[k] = r.id; alertOn = true
                note = "You'll get a notification about delays, gate changes and cancellations for \(ref.flight)."
                Haptic.success()
            } catch { note = error.localizedDescription }
        }
        UserDefaults.standard.set(map, forKey: Self.alertsKey)
    }

    private func remind() {
        guard let d = leg.depAbs else { note = "No departure time yet."; return }
        let start = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: d / 1000 - 3 * 3600))
        let t = leg.depScheduled.map { Clock.show($0) } ?? ""
        let url = API.shared.url("api/ics", ["start": start, "title": "Leave for the airport: \(ref.flight) \(leg.dep)-\(leg.arr) \(t)",
                                             "notes": "\(ref.flight) departs \(leg.dep) \(Day.pretty(ref.date)) \(t) for \(leg.arr).", "minutes": "15"])
        UIApplication.shared.open(url)
    }

}

/// "Check ticket price": what a regular ticket costs right now on Google Flights, only on a tap (one search a route and
/// day, shared by everyone for 45 minutes), and "Alert me if it drops". The website's LivePrice. Nothing when the server
/// has no key for it.
struct LivePrice: View {
    let dep, arr, date: String
    let flights: [String]
    /// The flight screen opened it from its menu: it asks straight away.
    var asked = false
    @AppStorage(ServerHas.livePricesKey) private var on = false
    @State private var price: [String: Any]?
    @State private var busy = false
    @State private var error: String?
    @State private var watching = false
    @State private var note: String?

    @ViewBuilder var body: some View {
        if on || asked {
            VStack(alignment: .leading, spacing: 10) {
                if busy {
                    HStack(spacing: 8) { ProgressView(); Text("Checking Google Flights…").font(.footnote).foregroundStyle(Theme.ink2) }
                } else if let p = price {
                    priceView(p)
                } else {
                    if let error { Text(error).font(.footnote).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true) }
                    if !asked || error != nil {
                        Button { Task { await check() } } label: {
                            Text(error == nil ? "Check ticket price" : "Try again").font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor)
                                .padding(.vertical, 6).contentShape(.rect)
                        }
                        .buttonStyle(PressStyle(scale: 0.97))
                    }
                }
                if let note { Text(note).font(.footnote).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true) }
            }
            .task { if asked, price == nil, !busy { await check() } }
        }
    }

    private func check() async {
        busy = true; error = nil
        defer { busy = false }
        do {
            var req = URLRequest(url: API.shared.url("api/live-price", ["dep": dep, "arr": arr, "date": date, "flights": flights.joined(separator: ",")]))
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, resp) = try await API.shared.session.data(for: req)
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            if (resp as? HTTPURLResponse)?.statusCode ?? 0 >= 300 { error = obj?["error"] as? String ?? "Couldn't get a price."; return }
            price = obj
            Usage.track("price:live")
        } catch { self.error = "Couldn't reach Waypoint." }
    }

    @ViewBuilder private func priceView(_ p: [String: Any]) -> some View {
        let mine = (p["price"] as? NSNumber)?.doubleValue
        let cheap = (p["cheapest"] as? NSNumber)?.doubleValue
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Paid ticket price").font(.wp(14, weight: .medium)).foregroundStyle(Theme.ink2)
                    Text(mine.map { "$\(Int($0))" } ?? "No price for \(flights.count > 1 ? "these flights" : "this flight")").font(.title3.weight(.bold))
                }
                Spacer()
                if let lvl = (p["insights"] as? [String: Any])?["level"] as? String {
                    Text("Prices are \(lvl)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            if let cheap { Text("Cheapest paid ticket that day: $\(Int(cheap))").font(.footnote).foregroundStyle(.secondary) }
            Text("What a regular ticket costs on Google Flights, not your non-rev cost.").font(.caption).foregroundStyle(.secondary)
            // Two equal buttons across the card, or one above the other when their words don't fit side by side.
            let link = (p["link"] as? String).flatMap { URL(string: $0) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons(link, last: mine ?? cheap) }
                VStack(spacing: 8) { buttons(link, last: mine ?? cheap) }
            }
            .padding(.top, 4)
        }
    }

    @ViewBuilder private func buttons(_ link: URL?, last: Double?) -> some View {
        if let link {
            Button { UIApplication.shared.open(link) } label: { Text("Open Google Flights").frame(maxWidth: .infinity) }
                .buttonStyle(.wp)
        }
        Button { Task { await watch(last) } } label: {
            Text(watching ? "Watching the price" : "Alert me if it drops").frame(maxWidth: .infinity)
        }
        .buttonStyle(.wp).disabled(watching)
    }

    private func watch(_ last: Double?) async {
        do {
            var body: [String: Any] = ["dep": dep, "arr": arr, "date": date, "flights": flights.joined(separator: ",")]
            if let last { body["last"] = last }
            let _: Empty = try await API.shared.send("api/farewatch", body: body)
            watching = true
            note = "We'll tell you if the price drops $10 or more (Settings → Notifications → Ticket price alerts)."
        } catch { note = error.localizedDescription }
    }
}

extension Segment {
    /// A segment from raw JSON (Home's list, a flight screen).
    static func make(_ d: [String: Any]) -> Segment? {
        guard let data = try? JSONSerialization.data(withJSONObject: d) else { return nil }
        return try? JSONDecoder().decode(Segment.self, from: data)
    }
}

// MARK: - Ticket price alerts (Settings)

/// Settings → Notifications → Ticket price alerts (the fare watch, /api/farewatch). For when someone might buy a regular
/// ticket instead of flying standby: Waypoint checks the ticket's Google Flights price about once a day and sends a
/// notification when it drops $10 or more. Added from a flight: More → Check the ticket price → Alert me if it drops.
struct PriceWatchesView: View {
    private struct Watch {
        let id, dep, arr, date: String
        let flights: [String]
        let last, low: Int?
        init?(_ d: [String: Any]) {
            guard let id = d["id"] as? String else { return nil }
            self.id = id
            dep = d["dep"] as? String ?? ""; arr = d["arr"] as? String ?? ""; date = d["date"] as? String ?? ""
            flights = d["flights"] as? [String] ?? []
            last = (d["last"] as? NSNumber)?.intValue; low = (d["low"] as? NSNumber)?.intValue
        }
        var title: String { "\(flights.isEmpty ? "Any flight" : flights.joined(separator: " + ")) · \(dep) → \(arr)" }
        var detail: String {
            var parts = [Day.label(date)]
            if let last { parts.append("last seen $\(last)") }
            if let low, low != last { parts.append("lowest $\(low)") }
            return parts.joined(separator: " · ")
        }
    }
    @State private var list: [Watch] = []
    @State private var limit = 5
    @State private var loaded = false
    @State private var failed = false
    @State private var removing: Watch?
    @State private var note: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Panel(title: "What this is") {
                    Text("For when you might buy a regular ticket instead of flying standby, like when the loads look full. Waypoint checks that ticket's price on Google Flights about once a day and sends you a notification when it drops by $10 or more.")
                        .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    Text("To add one, open a flight and tap More → Check the ticket price (paid fare), then Alert me if it drops. Up to \(limit) at a time; each one ends after its flight's day.")
                        .font(.footnote).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
                if !loaded {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 20)
                } else if failed {
                    Text("Couldn't load your ticket price alerts. Check your connection and try again.")
                        .font(.subheadline).foregroundStyle(Theme.ink2).padding(.horizontal, 4)
                } else if list.isEmpty {
                    EmptyState(icon: "ticket", title: "No ticket price alerts",
                               text: "You aren't watching any ticket prices right now.")
                        .frame(maxWidth: .infinity).padding(.top, 8)
                } else {
                    Panel(title: "Watching") {
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, w in
                            if i > 0 { RowDivider() }
                            HStack(spacing: 14) {
                                RowIcon(symbol: "ticket")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(w.title).font(.wp(16.5, weight: .semibold))
                                    Text(w.detail).font(.footnote).foregroundStyle(Theme.ink2)
                                }
                                Spacer(minLength: 8)
                                Button { removing = w } label: {
                                    Image(systemName: "trash").font(.wp(15)).foregroundStyle(Theme.bad)
                                        .frame(width: 36, height: 36).background(Theme.sunken, in: .circle)
                                }
                                .buttonStyle(PressStyle(scale: 0.9))
                                .accessibilityLabel("Stop the alert for \(w.title)")
                            }
                            .frame(minHeight: 44)
                        }
                    }
                }
                if let note { Text(note).font(.footnote).foregroundStyle(Theme.ink2).padding(.horizontal, 4) }
            }
            .padding(16)
        }
        .screen()
        .navigationTitle("Ticket price alerts")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .wpActions(item: $removing, title: { "Stop watching \($0.dep) → \($0.arr)?" },
                   message: { _ in "You won't hear about price drops for this ticket any more." }) { w in
            [WPAction("Stop watching", icon: "trash", destructive: true) { Task { await remove(w.id) } }]
        }
    }

    private func load() async {
        do {
            let raw = try await API.shared.json("api/farewatch") as? [String: Any]
            list = ((raw?["watches"] as? [[String: Any]]) ?? []).compactMap(Watch.init)
            if let m = (raw?["max"] as? NSNumber)?.intValue { limit = m }
            failed = false
        } catch { failed = list.isEmpty }
        loaded = true
    }

    private func remove(_ id: String) async {
        var req = URLRequest(url: API.shared.url("api/farewatch/\(id)"))
        req.httpMethod = "DELETE"
        if case let (data, resp)? = try? await API.shared.session.data(for: req), (resp as? HTTPURLResponse)?.statusCode ?? 0 < 300,
           let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            withAnimation(.wpSpring) { list = ((raw["watches"] as? [[String: Any]]) ?? []).compactMap(Watch.init) }
            note = nil
            Haptic.removed()
        } else {
            note = "Couldn't stop that alert. Check your connection and try again."
        }
    }
}

// MARK: - Map → Explore (GET /api/explore) and Saved trips (the synced 'itineraries' list)

struct ExploreNativeView: View {
    @EnvironmentObject private var app: AppState
    @AppStorage("wp.homeAirport") private var homeCode = ""
    @State private var data: [String: Any]?
    @State private var tab = "trending"
    @State private var open: [String: Any]?
    @State private var note: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ModeSwitch(items: [("trending", "Trending cities"), ("countries", "Trending countries"), ("top", "Top cities of 2025")], selected: tab) { tab = $0 }
                if data == nil { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
                let block = (data?[tab] as? [String: Any]) ?? [:]
                let list = (block["list"] as? [[String: Any]]) ?? []
                VStack(alignment: .leading, spacing: 14) {
                    if let src = block["source"] as? String { Text(src).font(.footnote).foregroundStyle(.secondary) }
                    ForEach(Array(list.enumerated()), id: \.offset) { i, p in
                        Button { open = p } label: { card(p, i + 1) }.buttonStyle(PressStyle(scale: 0.98))
                    }
                }
                .swapIn()
                .id(tab)
                if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
                Text("Nobody publishes current visitor numbers, so trending measures travel interest (most-read travel guides). Photos and text from Wikipedia (CC BY-SA).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
        }
        .dockFollowsScroll()
        .screen()
        .navigationTitle("Explore")
        .navigationBarTitleDisplayMode(.inline)
        .task { data = try? await API.shared.json("api/explore") as? [String: Any]; Usage.track("map:explore") }
        .sheet(isPresented: Binding(get: { open != nil }, set: { if !$0 { open = nil } })) {
            if let p = open { sheet(p).presentationDetents([.medium, .large]).presentationBackground(Theme.card) }
        }
    }

    private func card(_ p: [String: Any], _ n: Int) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: (p["thumb"] as? String).flatMap { URL(string: $0) }) { img in img.resizable().scaledToFill() } placeholder: { Color.secondary.opacity(0.15) }
                .frame(width: 72, height: 72).clipShape(.rect(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 3) {
                Text("\(n). \(p["name"] as? String ?? p["city"] as? String ?? "")").font(.headline)
                Text([p["country"] as? String, p["code"] as? String].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                Text(p["description"] as? String ?? "").font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: .rect(cornerRadius: 20)).shadow(color: Theme.shadow, radius: 10, y: 4)
        .foregroundStyle(.primary)
    }

    private func sheet(_ p: [String: Any]) -> some View {
        let code = p["code"] as? String ?? ""
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                AsyncImage(url: (p["image"] as? String).flatMap { URL(string: $0) }) { img in img.resizable().scaledToFill() } placeholder: { Color.secondary.opacity(0.15) }
                    .frame(height: 200).frame(maxWidth: .infinity).clipShape(.rect(cornerRadius: 18))
                Text(p["name"] as? String ?? "").font(.title2.weight(.bold))
                Text(p["extract"] as? String ?? "").font(.subheadline)
                if !code.isEmpty && code != homeCode {
                    Button {
                        open = nil
                        app.openRoute = ["from": homeCode, "to": code]; app.tab = .routes
                    } label: { Label("Find flights \(homeCode.isEmpty ? "" : homeCode + " ")→ \(code)", systemImage: "airplane").frame(maxWidth: .infinity).frame(height: 28) }
                    .buttonStyle(.wpProminent)
                }
                if !code.isEmpty {
                    Button { Task { await been(p) } } label: { Label("I've been here", systemImage: "mappin.and.ellipse").frame(maxWidth: .infinity).frame(height: 28) }
                        .buttonStyle(.wp)
                }
                if let w = (p["wikipedia"] as? String).flatMap { URL(string: $0) } {
                    Button("Read more on Wikipedia") { UIApplication.shared.open(w) }.font(.footnote)
                }
            }
            .padding(16)
        }
    }

    private func been(_ p: [String: Any]) async {
        guard let code = p["code"] as? String, let a = await Airports.shared.get(code) else { return }
        do {
            let place: [String: Any] = ["code": code, "city": a.city, "name": a.name, "country": a.country,
                                        "lat": a.coordinate.latitude, "lon": a.coordinate.longitude,
                                        "added": Date().timeIntervalSince1970 * 1000]
            try await SyncEdit.change("visited") { v in
                if !v.contains(where: { ($0["code"] as? String) == code }) { v.append(place) }
            }
            open = nil
            note = "Added \(a.city) to your map."
            Haptic.success()
        } catch { note = error.localizedDescription }
    }
}

struct SavedTripsView: View {
    @EnvironmentObject private var app: AppState
    @AppStorage("wp.homeAirport") private var homeCode = ""
    @State private var list: [[String: Any]] = []
    @State private var loaded = false
    @State private var openId: String?
    @State private var deleting: [String: Any]?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if loaded && list.isEmpty {
                    Text("No saved trips yet. Ask Waypoint to \"plan a trip\" and save the itineraries you like.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(Array(list.enumerated()), id: \.offset) { _, t in idea(t) }
            }
            .padding(16)
        }
        .dockFollowsScroll()
        .screen()
        .navigationTitle("Saved trips")
        .navigationBarTitleDisplayMode(.inline)
        .task { list = (try? await SyncEdit.list("itineraries")) ?? []; loaded = true }
        .onReceive(NotificationCenter.default.publisher(for: .wpRestored)) { n in
            guard n.object as? String == "itineraries" else { return }
            Task { if let v = try? await SyncEdit.list("itineraries") { list = v } }
        }
        .wpActions(item: $deleting, title: { _ in "Delete this saved trip?" }) { d in
            [WPAction("Delete", icon: "trash", destructive: true) {
                let id = d["id"] as? String
                let before = list
                let city = d["city"] as? String ?? "saved"
                list.removeAll { ($0["id"] as? String) == id }
                Task {
                    // Not saved (no connection): it comes back, instead of only looking deleted.
                    do {
                        let r = try await SyncEdit.take("itineraries") { l in l.removeAll { ($0["id"] as? String) == id } }
                        Toast.shared.removed("Deleted your \(city) itinerary.", back: "Your \(city) itinerary is back.", "itineraries",
                                             was: r.was, left: r.left) { $0["id"] as? String ?? "" }
                    } catch { list = before }
                }
                Haptic.removed()
            }]
        }
    }

    private func idea(_ t: [String: Any]) -> some View {
        let id = t["id"] as? String ?? ""
        let airport = t["airport"] as? String ?? ""
        let isOpen = openId == id
        return Panel {
            Text(t["city"] as? String ?? "").font(.title3.weight(.bold))
            Text([t["airport"], t["cost"], t["weather"]].compactMap { $0 as? String }.filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.footnote).foregroundStyle(.secondary)
            if let why = t["why"] as? String { Text(why).font(.subheadline) }
            if isOpen {
                ForEach(Array(((t["days"] as? [[String: Any]]) ?? []).enumerated()), id: \.offset) { _, d in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Day \((d["day"] as? NSNumber)?.intValue ?? 0): \(d["title"] as? String ?? "")").font(.subheadline.weight(.semibold))
                        Text(d["plan"] as? String ?? "").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let tip = t["standbyTip"] as? String { Label(tip, systemImage: "airplane").font(.footnote) }
            }
            HStack(spacing: 14) {
                Button(isOpen ? "Hide the plan" : "Day-by-day plan") { withAnimation(.wpSpring) { openId = isOpen ? nil : id } }
                if !airport.isEmpty && airport != homeCode {
                    Button("Flights \(homeCode) → \(airport)") { app.openRoute = ["from": homeCode, "to": airport]; app.tab = .routes }
                }
                Spacer()
                Button("Delete", role: .destructive) { deleting = t }
            }
            .font(.subheadline.weight(.semibold))
        }
    }
}
