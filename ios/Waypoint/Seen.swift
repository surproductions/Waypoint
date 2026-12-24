import Observation
import SwiftUI
import UIKit

// "What did you see?" (Dec 2026): after Check loads, Waypoint asks once for the numbers you saw on your own employee
// travel site: open seats, people ahead of you, how many you are. You type them; nothing is read from that site. They
// stay yours: on this iPhone and on your account (GET/POST /api/seen, lib/seen.js), never in shared trips, Requests or
// the estimate, and gone the day after the flight. The website does the same (app.jsx "the seats you saw").

/// The flight a seat line is about: the few facts a trip's flight, a looked-up leg and a route result have in common.
struct SeatFlight: Codable, Hashable, Identifiable {
    let flight, date, dep, arr: String
    /// The timetable's departure, for the estimate and the question's top line.
    var time: String?
    var aircraft: String?
    /// The live departure once there's a report.
    var depAbs: Double?

    var id: String { "\(flight)|\(date)|\(dep)" }
    var left: Bool { depAbs.map { $0 <= Date().timeIntervalSince1970 * 1000 } ?? false }
    var odds: Odds? { Odds.estimate(date: date, time: time, aircraft: aircraft) }
    var guess: SeatGuess { SeatGuess(word: odds?.level.rawValue) }
    /// A real flight number, day and airport: numbers can be kept for it.
    var valid: Bool {
        id.range(of: #"^[A-Z0-9]{2}\d{1,4}[A-Z]?\|\d{4}-\d{2}-\d{2}\|[A-Z]{3}$"#, options: .regularExpression) != nil
    }
}

extension Segment {
    /// For the seat line: the live departure and the plane once there's a report, else what the trip has.
    func seat(_ leg: Leg? = nil) -> SeatFlight {
        SeatFlight(flight: flight, date: date, dep: dep, arr: arr, time: time, aircraft: leg?.aircraft?.type ?? aircraft,
                   depAbs: leg?.depAbs ?? depAbs)
    }
}

extension Leg {
    func seat(_ ref: FlightRef) -> SeatFlight {
        SeatFlight(flight: ref.flight, date: times?.schedDep?.date ?? ref.date, dep: dep, arr: arr, time: depScheduled ?? depShown,
                   aircraft: aircraft?.type, depAbs: depAbs)
    }
}

extension SeatNumbers {
    /// The newest loads someone shared for a flight, as one number of open seats and the standby list.
    init?(_ r: LoadRequest) {
        guard let a = r.answers.last else { return nil }
        let cabins = [a.first, a.comfort, a.main].compactMap { $0 }
        guard !cabins.isEmpty else { return nil }
        self.init(open: cabins.reduce(0, +), ahead: a.standby, party: 0, at: a.at ?? 0, mine: false, by: a.mine ? "you" : a.byName)
    }
}

/// The numbers everyone's screens read: yours (typed after Check loads) and the newest ones people shared.
@MainActor @Observable
final class Seen {
    static let shared = Seen()

    /// One flight's look, as it's kept here and on the account. gone = cleared by you, so an older copy on another
    /// device doesn't bring the numbers back.
    struct Record: Codable, Equatable {
        var open: Int?
        var ahead: Int?
        var party: Int?
        var at: Double
        var gone: Bool?
        var was: SeatNumbers.Was?
    }

    private(set) var map: [String: Record] = [:]
    /// Loads people shared (LoadsFeed hands each new list over), by flight, day and airport.
    private(set) var loads: [String: SeatNumbers] = [:]
    /// How many you were last time: the question starts with it.
    private(set) var party = 1
    /// "What did you see?" is open for this flight.
    var question: SeatFlight?
    /// Who can show the question: Home's tabs, and the sheets with a Check loads button. The one on top does.
    var hosts: [SeenHostID] = []

    /// Saved here but not on the account yet (no signal).
    @ObservationIgnored private var unsent: Set<String> = []
    @ObservationIgnored private var readAt = 0.0
    @ObservationIgnored private var busy = false

    private struct Saved: Codable { var map: [String: Record]; var unsent: [String] }
    private struct Reply: Decodable { let seen: [String: Record] }
    private struct Ask: Codable { let flight: SeatFlight; let at: Double }
    private static let key = "wp.seen", partyKey = "wp.party", askKey = "wp.seenAsk"
    private static var now: Double { (Date().timeIntervalSince1970 * 1000).rounded() }

    private init() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: Self.key), let s = try? JSONDecoder().decode(Saved.self, from: data) {
            map = s.map.filter { !Self.over($0.key) }
            unsent = Set(s.unsent).intersection(map.keys)
        }
        party = max(1, min(9, d.integer(forKey: Self.partyKey)))
    }

    /// The day after the flight has passed (UTC, with room for evening flights in the US): like lib/seen.js expiresFor.
    private static func over(_ key: String) -> Bool {
        let parts = key.split(separator: "|")
        guard parts.count > 1 else { return true }
        let ymd = parts[1].split(separator: "-").compactMap { Int($0) }
        guard ymd.count == 3 else { return true }
        var c = DateComponents()
        c.year = ymd[0]; c.month = ymd[1]; c.day = ymd[2]; c.timeZone = .gmt
        guard let day = Calendar(identifier: .gregorian).date(from: c) else { return true }
        return day.timeIntervalSince1970 * 1000 + (2 * 24 + 8) * 3600e3 <= now
    }

    // MARK: reading

    /// The numbers that count for a flight: what you saw, unless loads someone shared are more than an hour newer.
    func numbers(_ f: SeatFlight) -> SeatNumbers? { SeatNumbers.pick(mine: mine(f.id), shared: loads[f.id]) }

    func mine(_ id: String) -> SeatNumbers? {
        guard let r = map[id], r.gone != true, let open = r.open, let ahead = r.ahead else { return nil }
        return SeatNumbers(open: open, ahead: ahead, party: r.party ?? 1, at: r.at, mine: true, by: nil, was: r.was)
    }

    /// Are the numbers for a flight missing or old? Then Check loads is the blue button.
    func needsLook(_ f: SeatFlight) -> Bool { SeatNumbers.needsLook(numbers(f), depAbs: f.depAbs) }

    /// Loads people shared, from the Requests feed. Only a real change redraws anything.
    func take(_ list: [LoadRequest]) {
        var out: [String: SeatNumbers] = [:]
        for r in list { if let n = SeatNumbers(r) { out["\(r.flight)|\(r.date)|\(r.dep)"] = n } }
        if out != loads { loads = out }
    }

    // MARK: writing

    func keep(_ f: SeatFlight, open: Int, ahead: Int, party: Int) {
        guard f.valid else { return }
        let at = Self.now, old = map[f.id]
        // The look before this one, so the row can show that you moved up. Changed again within 3 minutes = a typo fixed.
        var was: SeatNumbers.Was?
        if let old, old.gone != true, let o = old.open, let a = old.ahead {
            was = at - old.at > 3 * 60000 ? SeatNumbers.Was(open: o, ahead: a, at: old.at) : old.was
        }
        self.party = party
        UserDefaults.standard.set(party, forKey: Self.partyKey)
        put(f, Record(open: open, ahead: ahead, party: party, at: at, gone: nil, was: was))
    }

    func clear(_ f: SeatFlight) { put(f, Record(at: Self.now, gone: true)) }

    private func put(_ f: SeatFlight, _ r: Record) {
        map[f.id] = r
        unsent.insert(f.id)
        persist()
        Task { await sync(force: true) }
        // The Lock Screen shows the new numbers straight away.
        Task { await LiveActivities.shared.showSeats(f) }
    }

    private func persist() {
        let live = map.filter { !Self.over($0.key) }
        if live.count != map.count { map = live }
        unsent.formIntersection(map.keys)
        if let data = try? JSONEncoder().encode(Saved(map: map, unsent: Array(unsent))) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    /// Sends what the account doesn't have yet, else reads it (another device may have newer numbers), once a minute at
    /// most.
    func sync(force: Bool = false) async {
        guard !busy, let who = AppState.shared.user?.id,
              force || !unsent.isEmpty || Self.now - readAt > 60000 else { return }
        busy = true
        let sending = map.filter { unsent.contains($0.key) }
        var refused = false
        var reply: Reply?
        do {
            if sending.isEmpty {
                reply = try await API.shared.get("api/seen")
            } else {
                var set: [String: Any] = [:]
                for (k, v) in sending {
                    set[k] = v.gone == true ? ["gone": true, "at": Int(v.at)]
                        : ["open": v.open ?? 0, "ahead": v.ahead ?? 0, "party": v.party ?? 1, "at": Int(v.at)]
                }
                reply = try await API.shared.send("api/seen", body: ["set": set])
            }
        } catch {
            // Refused for good (not a flight the account can keep): it stays on this iPhone and isn't sent again.
            refused = (error as? APIError)?.status == 400
        }
        busy = false
        guard AppState.shared.user?.id == who else { return }
        if refused { unsent.subtract(sending.keys); persist(); return }
        guard let reply else { return }
        readAt = Self.now
        // Changed again while it was on its way: still to send.
        unsent = unsent.filter { k in sending[k].map { map[k]?.at != $0.at } ?? true }
        var next = reply.seen
        for k in unsent { next[k] = map[k] }
        if next != map { map = next }
        persist()
        // Typed while this was on its way (a read, or a send of older numbers): sent now, not at the next screen.
        if !unsent.isEmpty { await sync(force: true) }
    }

    /// What a screen with seat lines asks for when it opens: the newest shared loads and your own numbers (both kept
    /// for a minute; no flight lookups).
    func refresh() async {
        _ = await LoadsFeed.shared.list()
        await sync()
    }

    /// Signing out, or someone else signing in on this iPhone.
    func forget() {
        map = [:]; loads = [:]; unsent = []; readAt = 0; party = 1; question = nil
        for k in Self.keys { UserDefaults.standard.removeObject(forKey: k) }
    }
    static let keys = [key, partyKey, askKey]

    // MARK: the question

    /// Check loads was tapped: ask once when you come back.
    func willAsk(_ f: SeatFlight) {
        guard f.valid, !f.left, let data = try? JSONEncoder().encode(Ask(flight: f, at: Self.now)) else { return }
        UserDefaults.standard.set(data, forKey: Self.askKey)
    }

    /// Back in Waypoint: ask, unless it was hours ago or the flight has left.
    func cameBack() {
        guard let data = UserDefaults.standard.data(forKey: Self.askKey) else { return }
        guard let ask = try? JSONDecoder().decode(Ask.self, from: data) else {
            UserDefaults.standard.removeObject(forKey: Self.askKey)
            return
        }
        let gone = Self.now - ask.at
        guard gone > 2500 else { return } // the app was only stepping aside for the travel site
        UserDefaults.standard.removeObject(forKey: Self.askKey)
        guard gone < 3 * 3600e3, ask.flight.depAbs.map({ Self.now < $0 + 30 * 60000 }) ?? true else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            question = ask.flight
        }
    }
}

// MARK: - The seat line's colours on the app's cards, and the views that follow the numbers

extension SeatInk {
    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        func c(_ v: UInt32) -> UIColor {
            UIColor(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? c(dark) : c(light) })
    }
    /// On a card or the page (the website's --sl-* colours). Computed: the greys follow the chosen theme.
    static var page: SeatInk {
        SeatInk(ahead: pair(0x8A8E96, 0x7C808A), you: pair(0x2D5BE3, 0x7F9CF7), spare: pair(0x8A8E96, 0x7C808A),
                dim: Theme.ink2, ink: .primary, none: Theme.sunken,
                ok: pair(0x1F7345, 0x6FD39A), mid: pair(0x8F5A00, 0xF2B85C), bad: pair(0xB93423, 0xFF7A70))
    }
}

/// The seat line for a flight, redrawn by itself when you type new numbers or someone shares some.
struct SeatAnswer: View {
    let flight: SeatFlight
    var got = false
    /// On the black board.
    var board = false
    /// Without the answer in words: the board's big line already gives it.
    var plain = false
    /// The row fills in the first time it's on screen.
    var play = true

    var body: some View {
        let seen = Seen.shared
        SeatLine(seats: seen.numbers(flight), guess: flight.guess, ink: board ? .board : .page, plain: plain, got: got, party: seen.party,
                 depAbs: flight.depAbs, play: play ? flight.id : nil, tick: { Haptic.select() })
    }
}

/// The same as a small pill in a list; nothing without real numbers (the caller shows the estimate then).
struct SeatPillFor: View {
    let flight: SeatFlight
    var time = true

    var body: some View {
        if let n = Seen.shared.numbers(flight) { SeatPill(seats: n, ink: .page, depAbs: flight.depAbs, time: time) }
    }
}

/// Waypoint's estimate in a list: the striped bars and the level.
struct EstTag: View {
    /// "Light", "Moderate" or "Heavy".
    let word: String
    /// In the results, where it's the main thing on the line.
    let large: Bool
    @ScaledMetric(relativeTo: .footnote) private var size: CGFloat = 13

    init(word: String, large: Bool = false) { self.word = word; self.large = large }
    init(odds: Odds) { self.init(word: odds.level.rawValue) }

    var body: some View {
        let g = SeatGuess(word: word)
        HStack(spacing: 6) {
            EstBars(guess: g, ink: .page, size: CGSize(width: 11, height: 7))
            Text(g.rawValue).font(.system(size: large ? size + 1.5 : size, weight: .semibold)).foregroundStyle(SeatInk.page.tone(g.tone))
        }
        .lineLimit(1).fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Standby estimate \(g.rawValue)")
    }
}

/// Real numbers when there are some for this flight, else the estimate: the one tag every list uses.
struct SeatTag: View {
    let flight: SeatFlight
    var time = true

    var body: some View {
        if let n = Seen.shared.numbers(flight) { SeatPill(seats: n, ink: .page, depAbs: flight.depAbs, time: time) }
        else if let o = flight.odds { EstTag(odds: o) }
    }
}

/// "Check loads": the blue button while there are no numbers for the flight or they're old; once they're fresh (or you
/// got on) it steps back to grey.
struct CheckLoadsButton: View {
    let flight: SeatFlight
    var height: CGFloat = 46
    /// On the black board of the flight sheets.
    var board = false
    /// The main button of a page (the flight screen): larger words and corners.
    var big = false
    let action: () -> Void

    var body: some View {
        // Numbers get old while you look at them.
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            let main = Seen.shared.needsLook(flight) && Marks.get(flight) != "on"
            let shape = RoundedRectangle(cornerRadius: board || big ? 12 : 10, style: .continuous)
            Button(action: action) {
                Label("Check loads", systemImage: "arrow.up.right")
                    .font(board || big ? .headline : .subheadline.weight(.semibold))
                    .foregroundStyle(main ? Color.white : board ? Theme.boardInk : Color.primary)
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity).frame(height: height)
                    .background(main ? (board ? Self.boardBlue : Color.accentColor) : board ? Color.white.opacity(0.1) : Color.clear, in: shape)
                    .overlay(shape.strokeBorder(main || board ? Color.clear : Theme.line))
                    .contentShape(shape)
            }
            .buttonStyle(PressStyle(scale: 0.97))
        }
    }

    /// The website's button blue: white words on it read well on black too.
    static let boardBlue = SeatInk.rgb(0x2D5BE3)
}

// MARK: - The question

struct SeenHostID: Hashable { let id: UUID; let level: Int }

/// Lets a screen show the question. A sheet can't open from under another one, so each sheet with a Check loads button
/// hosts it too, and only the one on top shows it.
private struct SeenHost: ViewModifier {
    let level: Int
    @State private var id = UUID()

    func body(content: Content) -> some View {
        let seen = Seen.shared
        let highest = seen.hosts.map(\.level).max()
        let top = seen.hosts.last { $0.level == highest }?.id == id
        let shown = top ? seen.question : nil
        content
            .onAppear {
                seen.hosts.removeAll { $0.id == id }
                seen.hosts.append(SeenHostID(id: id, level: level))
            }
            .onDisappear { seen.hosts.removeAll { $0.id == id } }
            .sheet(item: Binding(get: { shown }, set: { if $0 == nil, top { seen.question = nil } })) { f in
                SeenSheet(flight: f)
            }
    }
}

extension View {
    /// level: 0 the tabs, 1 a sheet over them, 2 a sheet over that.
    func seenHost(_ level: Int) -> some View { modifier(SeenHost(level: level)) }
}

/// "What did you see for DL1234?" Opens by itself once when you come back from Check loads, with your last numbers
/// filled in, so you only change what moved. The row on the board follows as you change them.
struct SeenSheet: View {
    let flight: SeatFlight
    @Environment(\.dismiss) private var dismiss
    @State private var open: Int?
    @State private var ahead: Int?
    @State private var party: Int?
    @FocusState private var focus: SeenField?
    @State private var height: CGFloat = 0
    private let saved: Bool

    init(flight: SeatFlight) {
        self.flight = flight
        let mine = Seen.shared.mine(flight.id)
        saved = mine != nil
        _open = State(initialValue: mine?.open)
        _ahead = State(initialValue: mine?.ahead)
        _party = State(initialValue: mine?.party ?? Seen.shared.party)
    }

    private var numbers: SeatNumbers? {
        guard let open, let ahead, let party else { return nil }
        return SeatNumbers(open: open, ahead: ahead, party: party, at: Date().timeIntervalSince1970 * 1000, mine: true)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: -18) {
                board
                form
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        // As tall as what it says; iOS adds the room at the bottom of the screen itself.
        .presentationDetents([.height(height > 0 ? height : 520)])
        .presentationBackground(Theme.card)
        .presentationCornerRadius(28)
        .presentationDragIndicator(.hidden)
        // Tapping a number selects it, so typing replaces it.
        .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { n in
            guard let box = n.object as? UITextField else { return }
            DispatchQueue.main.async { box.selectAll(nil) }
        }
    }

    private var board: some View {
        VStack(alignment: .leading, spacing: 16) {
            Capsule().fill(Color.white.opacity(0.22)).frame(width: 36, height: 5).frame(maxWidth: .infinity)
                .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    Text("\(flight.flight), \(flight.dep) to \(flight.arr)")
                    Spacer(minLength: 0)
                    Text(when)
                }
                .lineLimit(1)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(flight.flight), \(flight.dep) to \(flight.arr)")
                    Text(when)
                }
            }
            .font(.subheadline).monospacedDigit()
            .foregroundStyle(SeatInk.board.dim)
            // About as tall with the guess as with the numbers, so the form stays where it is while you type.
            VStack(alignment: .leading, spacing: 8) {
                SeatLine(seats: numbers, guess: flight.guess, ink: .board, depAbs: flight.depAbs, stamp: .none)
                if numbers == nil {
                    Text("Fill in the numbers for your real chance.").font(.subheadline).foregroundStyle(SeatInk.board.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(minHeight: 92, alignment: .topLeading)
        }
        .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 36)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.board)
        .environment(\.colorScheme, .dark)
    }

    private var when: String { [Day.label(flight.date), flight.time.map { Clock.show($0) }].compactMap { $0 }.joined(separator: ", ") }

    private var form: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("What did you see for \(flight.flight)?")
                .font(.wp(19, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 8)
            SeenStep(title: "Open seats", hint: (open ?? 0) < 0 ? "Oversold by \(-(open ?? 0))" : nil, value: $open, range: -99...500,
                     field: .open, focus: $focus)
            SeenStep(title: "People ahead of you", value: $ahead, range: 0...300, field: .ahead, focus: $focus)
            SeenStep(title: "How many you are", value: $party, range: 1...9, field: .party, focus: $focus)
            Text("Only you can see this, and it's deleted the day after the flight.")
                .font(.footnote).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
            if saved {
                Button("Clear my numbers") {
                    Seen.shared.clear(flight)
                    Haptic.removed()
                    dismiss()
                }
                .font(.footnote.weight(.semibold)).foregroundStyle(Color.accentColor)
                .frame(minHeight: 36)
                .buttonStyle(.plain)
            }
            HStack(spacing: 10) {
                Button { dismiss() } label: { Text("Not now").frame(maxWidth: .infinity) }.buttonStyle(.wp)
                Button(action: save) { Text("Save").frame(maxWidth: .infinity) }.buttonStyle(.wpProminent).disabled(numbers == nil)
            }
            .padding(.top, 16)
        }
        .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20, style: .continuous))
    }

    private func save() {
        guard let n = numbers else { return }
        Usage.track("seen:save")
        Seen.shared.keep(flight, open: n.open, ahead: n.ahead ?? 0, party: n.party)
        Haptic.success()
        dismiss()
    }
}

enum SeenField: Hashable { case open, ahead, party }

/// One number of the question: − 11 +. Press and hold keeps counting; tap the number to type it.
private struct SeenStep: View {
    let title: String
    var hint: String? = nil
    @Binding var value: Int?
    let range: ClosedRange<Int>
    let field: SeenField
    let focus: FocusState<SeenField?>.Binding

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout).fixedSize(horizontal: false, vertical: true)
                if let hint { Text(hint).font(.footnote).foregroundStyle(SeatInk.page.bad) }
            }
            Spacer(minLength: 10)
            tile("minus", "one less", enabled: value.map { $0 > range.lowerBound } ?? true) { step(-1) }
            TextField("–", text: words)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.center)
                .font(.wp(20, weight: .semibold)).monospacedDigit()
                .focused(focus, equals: field)
                .accessibilityLabel(title)
                .frame(width: 54, height: 46)
                .overlay(alignment: .bottom) {
                    if focus.wrappedValue == field { Rectangle().fill(Color.accentColor).frame(height: 2).padding(.horizontal, 6) }
                }
            tile("plus", "one more", enabled: value.map { $0 < range.upperBound } ?? true) { step(1) }
        }
        .padding(.top, 10)
    }

    /// What's typed, as a number inside the range; an emptied box is "not filled in".
    private var words: Binding<String> {
        Binding(get: { value.map(String.init) ?? "" }, set: { t in
            let below = t.hasPrefix("-") || t.hasPrefix("−")
            guard let n = Int(t.filter(\.isNumber).prefix(3)) else { value = nil; return }
            value = min(range.upperBound, max(range.lowerBound, below ? -n : n))
        })
    }

    private func step(_ d: Int) {
        let from = value ?? (d > 0 ? 0 : 1) // an empty box starts at 1 with +, at 0 with −
        let next = min(range.upperBound, max(range.lowerBound, from + d))
        guard next != value else { return }
        value = next
        Haptic.select()
    }

    private func tile(_ icon: String, _ says: String, enabled: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: icon).font(.wp(16, weight: .semibold))
                .foregroundStyle(enabled ? Color.accentColor : Theme.ink2.opacity(0.4))
                .frame(width: 46, height: 46)
                .background(Theme.sunken, in: .rect(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(PressStyle(scale: 0.94))
        .buttonRepeatBehavior(.enabled)
        .disabled(!enabled)
        .accessibilityLabel("\(title): \(says)")
    }
}
