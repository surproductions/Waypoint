import ActivityKit
import Foundation

/// A flight on the Lock Screen and in the Dynamic Island. The server (lib/apns.js, liveActivityState in
/// server.js) sends ContentState as JSON with these exact keys, so keep both sides in step.
struct FlightAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var phase: String          // scheduled, delayed, enroute, landed, cancelled
        var statusText: String     // "On time", "Delayed 25 min", "In the air", ...
        var delayMin: Int
        var depTime: String        // local "HH:mm" (best known: actual, estimated, else scheduled)
        var arrTime: String
        var depGate: String?
        var arrGate: String?
        var baggage: String?
        var depAbs: Double         // ms since 1970 (0 when unknown)
        var arrAbs: Double
        // Extra details (all optional, so older server messages still read fine).
        var depTerminal: String?
        var arrTerminal: String?
        var depSched: String?      // scheduled local times, crossed out when the live time differs
        var arrSched: String?
        var arrDelayMin: Int?
        var aircraft: String?      // "Airbus A350-900" or the type code
        var tail: String?
        var altFt: Int?            // while in the air
        var speedMph: Int?
        var inbound: String?       // "Plane coming from MSP, 20 min late" (set by the app only)
        var arrWeather: String?    // "54°F, light rain" where it lands (set by the app only)
        // Boarding (an estimate: airlines don't publish it openly) and standby help.
        var boardTime: String?     // local time boarding usually starts, e.g. "7:20 AM"
        var boardAbs: Double?      // the same as ms since 1970
        var standby: String?       // Waypoint's standby estimate: "Light", "Moderate", "Heavy"
        var loads: String?         // latest shared loads: "16 open · 6 on standby" (older copies of the app show it)
        // The seat line before take-off: what you saw on your employee travel site, else the newest loads someone
        // shared (lib/seen.js pick), and whether you marked it Got on (set by the app only).
        var seats: SeatNumbers?
        var got: Bool?
        // How old it is (Dec 2026): when this was looked up (ms since 1970), and whether it was made ahead of time from
        // the timetable (a Lock Screen card that starts by itself before the app has a live report).
        var asOf: Double?
        var ahead: Bool?
    }

    var flight: String
    var airline: String
    var dep: String
    var arr: String
    var date: String
}

/// Minutes before departure that boarding usually starts: big jets earlier, regional jets later
/// (the same rule as boardingLead in server.js).
func boardingLead(_ aircraft: String?) -> Int {
    let a = (aircraft ?? "").uppercased()
    let wide = ["A33", "A34", "A35", "A38", "B74", "B76", "B77", "B78", "747", "767", "777", "787"]
    let regional = ["CRJ", "CR7", "CR9", "E14", "E17", "E19", "E29", "E75", "E7W", "EMB", "ERJ", "DH8", "DHC", "DASH", "AT4", "AT7", "ATR", "Q400"]
    if wide.contains(where: { a.contains($0) }) { return 50 }
    if regional.contains(where: { a.contains($0) }) { return 30 }
    return 40
}

extension FlightAttributes.ContentState {
    var boardDate: Date? { (boardAbs ?? 0) > 0 ? Date(timeIntervalSince1970: boardAbs! / 1000) : nil }
    /// Doors usually close 15 minutes before departure.
    var doorsDate: Date? { depDate.map { $0.addingTimeInterval(-15 * 60) } }
    /// Before take-off: still to board, boarding now, or doors about to close.
    var boardingStage: String? {
        guard !inAir, !done, let d = depDate else { return nil }
        let now = Date()
        if let b = boardDate, now < b { return "soon" }
        if now < d.addingTimeInterval(-15 * 60) { return "boarding" }
        if now < d { return "closing" }
        return nil
    }
    var depDate: Date? { depAbs > 0 ? Date(timeIntervalSince1970: depAbs / 1000) : nil }
    var arrDate: Date? { arrAbs > 0 ? Date(timeIntervalSince1970: arrAbs / 1000) : nil }
    var inAir: Bool { phase == "enroute" }
    var isBad: Bool { phase == "cancelled" }
    var isLate: Bool { phase == "delayed" || delayMin >= 15 }
    var arrLate: Bool { (arrDelayMin ?? 0) >= 15 }
    var done: Bool { phase == "landed" || phase == "cancelled" }
    /// The departure side: terminal and gate, or height and speed once it's flying.
    var leftFacts: String? {
        if inAir {
            let parts = [altFt.map { "\($0.formatted()) ft" }, speedMph.map { "\($0) mph" }].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
        let parts = [depTerminal.map { "Terminal \($0)" }, depGate.map { "Gate \($0)" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    /// The arrival side: terminal, gate and the bag belt as they become known.
    var rightFacts: String? {
        let parts = [arrTerminal.map { "Terminal \($0)" }, arrGate.map { "Gate \($0)" }, baggage.map { "Belt \($0)" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.suffix(2).joined(separator: " · ")
    }
    /// Still to leave: the seat line, the gate and the boarding countdown are what matters.
    var waiting: Bool { !inAir && !done }
    /// One more line when there's something worth knowing.
    var extraLine: String? {
        if phase == "scheduled" || phase == "delayed", let i = inbound { return i }
        if !done, let w = arrWeather { return "Landing weather: \(w)" }
        if let t = tail { return "Plane \(t)" }
        return nil
    }
}
