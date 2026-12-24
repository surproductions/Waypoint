import SwiftUI
import UIKit
import CoreHaptics

// Little touches (Dec 2026, the user asked for small details that make the app feel finished): haptics you can
// recognise, gate history and the red-eye tag. All from what the app already has: no extra flight lookups.

// MARK: - Haptics you can recognise

extension Haptic {
    /// A flight on Home has landed: a firm bump for the main wheels, a softer one for the nose wheel a moment later,
    /// and a short roll-out that fades. A light tap on phones without Core Haptics.
    @MainActor static func touchdown() {
        HapticPlayer.shared.play(fallback: .light, events: [
            HapticPlayer.tap(0, intensity: 0.7, sharpness: 0.25),
            HapticPlayer.rumble(0.03, intensity: 0.22, duration: 0.14),
            HapticPlayer.tap(0.36, intensity: 0.45, sharpness: 0.35),
            HapticPlayer.rumble(0.39, intensity: 0.16, duration: 0.34),
        ])
    }

    /// A gate changed while it was on screen: three quick, crisp ticks, like flaps turning on a departures board.
    /// At most once every 2 seconds, so a gate shown in several places at once ticks only once.
    @MainActor static func flaps() {
        let now = Date()
        guard now.timeIntervalSince(lastFlaps) > 2 else { return }
        lastFlaps = now
        HapticPlayer.shared.play(fallback: .rigid, events: (0..<3).map { i in
            HapticPlayer.tap(0.06 * Double(i), intensity: Float(0.5 - 0.06 * Double(i)), sharpness: 0.85)
        })
    }

    @MainActor private static var lastFlaps = Date.distantPast
}

/// Plays short Core Haptics patterns (the landing, the flaps). One engine, started when first needed; iPhone stops it
/// when the app goes to the background or it sits unused, and it starts again on the next play.
@MainActor
private final class HapticPlayer {
    static let shared = HapticPlayer()
    private var engine: CHHapticEngine?
    private let supported = CHHapticEngine.capabilitiesForHardware().supportsHaptics

    static func tap(_ at: TimeInterval, intensity: Float, sharpness: Float) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticTransient, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
        ], relativeTime: at)
    }

    /// A low, dull rumble that dies away (the tyres on the runway).
    static func rumble(_ at: TimeInterval, intensity: Float, duration: TimeInterval) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticContinuous, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.06),
            CHHapticEventParameter(parameterID: .sustained, value: 0),
            CHHapticEventParameter(parameterID: .decayTime, value: Float(duration)),
        ], relativeTime: at, duration: duration)
    }

    func play(fallback: UIImpactFeedbackGenerator.FeedbackStyle, events: [CHHapticEvent]) {
        guard supported else { UIImpactFeedbackGenerator(style: fallback).impactOccurred(); return }
        do {
            let engine = try self.engine ?? makeEngine()
            try engine.start()
            let player = try engine.makePlayer(with: CHHapticPattern(events: events, parameters: []))
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            UIImpactFeedbackGenerator(style: fallback).impactOccurred()
        }
    }

    private func makeEngine() throws -> CHHapticEngine {
        let e = try CHHapticEngine()
        e.playsHapticsOnly = true
        e.isAutoShutdownEnabled = true
        // iPhone can reset the engine (another app took the haptics, a call came in): start it again.
        e.resetHandler = { [weak e] in try? e?.start() }
        engine = e
        return e
    }
}

extension View {
    /// The flaps tick when a gate shown here changes while it's on screen (not when it first appears).
    @MainActor func gateTick(_ gate: String?) -> some View {
        onChange(of: GateMemory.clean(gate)) { old, new in
            guard let old, let new, !GateMemory.same(old, new) else { return }
            Haptic.flaps()
        }
    }
}

// MARK: - Gate history

/// The last gate this iPhone saw for each flight (Dec 2026), so a gate that changed shows the old one crossed out under
/// the new one ("was B12") for the rest of the day. On the phone only (UserDefaults wp.gates); a flight not seen for two
/// days is forgotten. The website keeps the same in its own storage (gateWas in app.jsx).
enum GateMemory {
    private static let key = "wp.gates"
    private struct Seen: Codable { var gate: String; var was: String?; var at: Double }
    @MainActor private static var memo: [String: Seen]?

    /// "Gate b 12 " → "B12"; nothing for an empty or "TBD" gate.
    static func clean(_ g: String?) -> String? {
        guard var s = g?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !s.isEmpty else { return nil }
        if s.hasPrefix("GATE ") { s = String(s.dropFirst(5)) }
        s = s.replacingOccurrences(of: " ", with: "")
        return s.isEmpty || ["TBD", "-", "—", "N/A"].contains(s) ? nil : s
    }

    /// The same gate written two ways ("12" from one source, "B12" from another) isn't a change.
    static func same(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let (short, long) = a.count < b.count ? (a, b) : (b, a)
        return !short.isEmpty && long.hasSuffix(short) && long.dropLast(short.count).allSatisfy(\.isLetter)
    }

    /// Remembers this flight's gate at this airport and gives the one before it if it changed (nil otherwise). The
    /// airport is part of the key, so a flight number that stops on the way can't show a false change. Safe to call
    /// while a view is drawn: it writes only when something changed.
    @MainActor static func was(_ gate: String?, flight: String, date: String, airport: String, side: String = "dep") -> String? {
        guard let g = clean(gate), !flight.isEmpty else { return nil }
        let id = "\(flight)|\(date)|\(airport)|\(side)"
        var all = load()
        let now = Date().timeIntervalSince1970
        if var s = all[id] {
            if same(s.gate, g) {
                // Keep the fuller spelling; refresh the date twice a day so a flight days away isn't forgotten.
                guard g.count > s.gate.count || now - s.at > 12 * 3600 else { return s.was }
                if g.count > s.gate.count { s.gate = g }
                s.at = now
            } else {
                s.was = s.gate; s.gate = g; s.at = now
            }
            all[id] = s
        } else {
            all[id] = Seen(gate: g, was: nil, at: now)
        }
        save(all.filter { now - $0.value.at < 2 * 86400 })
        return all[id]?.was
    }

    @MainActor private static func load() -> [String: Seen] {
        if let memo { return memo }
        let all = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([String: Seen].self, from: $0) } ?? [:]
        memo = all
        return all
    }

    @MainActor private static func save(_ all: [String: Seen]) {
        memo = all
        if let d = try? JSONEncoder().encode(all) { UserDefaults.standard.set(d, forKey: key) }
    }

    /// For tests and the screenshot demo: pretend this gate was seen before.
    @MainActor static func seed(_ gate: String, flight: String, date: String, airport: String, side: String = "dep") {
        var all = load()
        all["\(flight)|\(date)|\(airport)|\(side)"] = Seen(gate: gate, was: nil, at: Date().timeIntervalSince1970)
        save(all)
    }

    /// Signing out forgets them with everything else on the phone.
    @MainActor static func clear() { memo = [:]; UserDefaults.standard.removeObject(forKey: key) }
}

/// "was B12", with the old gate crossed out, under a gate that changed today.
struct GateWas: View {
    let was: String?
    var dim: Color = .secondary
    var font: Font = .caption2.weight(.medium)

    var body: some View {
        if let was {
            Text("was \(Text(was).strikethrough())")
                .font(font).foregroundStyle(dim)
                .lineLimit(1).fixedSize()
                .accessibilityLabel("Gate changed from \(was)")
        }
    }
}

// MARK: - Red-eye and overnight flights

/// A flight that flies through the night (Dec 2026): "Red-eye" when it leaves late (9 PM to 3 AM) and lands in the
/// morning, "Overnight" for a longer one that leaves earlier and lands the next morning (the evening flights to
/// Europe). Worked out from the local "HH:mm" times and the days between them; the website's nightKind is the same.
enum NightFlight {
    static func minutes(_ t: String?) -> Int? {
        guard let t else { return nil }
        let p = t.prefix(5).split(separator: ":").compactMap { Int($0) }
        guard p.count == 2, (0..<24).contains(p[0]), (0..<60).contains(p[1]) else { return nil }
        return p[0] * 60 + p[1]
    }

    /// - plus: days between the departure date and the local arrival date (the "+1").
    /// - minutes: how long it takes in all, when known.
    static func kind(dep: String?, arr: String?, plus: Int, minutes total: Double?) -> String? {
        guard let d = minutes(dep), let a = minutes(arr), a >= 4 * 60, a < 12 * 60 else { return nil }
        let overnight = plus >= 1 || (plus == 0 && d < 3 * 60 && a > d)
        guard overnight else { return nil }
        let long = (total.map { $0 > 8 * 60 } ?? false) || plus >= 2
        return !long && (d >= 21 * 60 || d < 3 * 60) ? "Red-eye" : "Overnight"
    }
}

/// The small moon tag for a red-eye or overnight flight.
struct NightTag: View {
    let kind: String
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "moon.stars").font(.system(size: 10, weight: .semibold))
            Text(kind).font(.caption2.weight(.semibold))
        }
        .foregroundStyle(tint)
        .lineLimit(1).fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind == "Red-eye" ? "Red-eye flight" : "Overnight flight")
    }
}

extension Day {
    private static let utcISO: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Days since 1 January 1970 for a "yyyy-MM-dd" date.
    static func number(_ s: String) -> Int? {
        utcISO.date(from: s).map { Int(($0.timeIntervalSince1970 / 86400).rounded()) }
    }
}

extension Segment {
    /// The arrival's local date as a day number (see Day.number), worked out without a lookup: the arrival's local
    /// "HH:mm" minus its time in UTC is the airport's offset from UTC (rounded to 15 minutes, and read as -11 to +13
    /// hours), and that offset gives the local date. Nil without both times.
    var arrivalDay: Int? {
        guard let arrAbs, let off = arrivalOffset else { return nil }
        return Int(((arrAbs + Double(off) * 60000) / 86_400_000).rounded(.down))
    }

    /// The arrival airport's offset from UTC in minutes (see arrivalDay). Also gives the local time there now (the
    /// welcome card) without knowing the airport's time zone.
    var arrivalOffset: Int? {
        guard let arrAbs, let a = NightFlight.minutes(arrTime) else { return nil }
        let utcMin = ((Int((arrAbs / 60000).rounded(.down)) % 1440) + 1440) % 1440
        var off = Int((Double(a - utcMin) / 15).rounded()) * 15
        while off > 780 { off -= 1440 }
        while off <= -660 { off += 1440 }
        return off
    }

    /// The departure airport's offset from UTC in minutes, from the saved date, time and moment (exact, with the date).
    var departureOffset: Int? { TimeZoneNote.offset(date: date, time: time, abs: depAbs) }

    /// "Lands Wed 7:25 AM · Paris is 6 hours ahead", "You land the day before you left", or nil.
    func zoneNote(arrCity: String?) -> [String]? {
        guard let a = arrivalDay, let d = Day.number(date) else { return nil }
        return TimeZoneNote.parts(depOffset: departureOffset, arrOffset: arrivalOffset, days: a - d, arrTime: arrTime,
                                  arrDay: arrAbs.map { Date(timeIntervalSince1970: $0 / 1000) }, arrCity: arrCity)
    }

    /// Days between the departure date and the local arrival date (the "+1").
    var plusDays: Int {
        guard let a = arrivalDay, let d = Day.number(date) else { return 0 }
        return max(0, a - d)
    }

    var night: String? {
        NightFlight.kind(dep: time, arr: arrTime, plus: plusDays,
                         minutes: depAbs.flatMap { d in arrAbs.map { ($0 - d) / 60000 } })
    }
}

extension TripOption {
    /// A red-eye or overnight trip: from the first flight's departure to the last one's arrival.
    var night: String? {
        guard let f = segments.first, let l = segments.last else { return nil }
        let plus = l.arrivalDay.flatMap { a in Day.number(f.date).map { max(0, a - $0) } } ?? 0
        return NightFlight.kind(dep: f.time, arr: l.arrTime, plus: plus,
                                minutes: f.depAbs.flatMap { d in l.arrAbs.map { ($0 - d) / 60000 } })
    }
}
