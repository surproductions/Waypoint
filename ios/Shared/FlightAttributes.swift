import ActivityKit
import Foundation

/// A flight on the Lock Screen and in the Dynamic Island. The server (lib/apns.js, liveActivityState in
/// server.js) sends ContentState as JSON with these exact keys, so keep both sides in step.
struct FlightAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var phase: String          // scheduled, delayed, enroute, landed, cancelled
        var statusText: String     // "On time", "Delayed 25m", "In the air", ...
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
        var inbound: String?       // "Plane coming from MSP, 20m late" (set by the app only)
        var arrWeather: String?    // "54°F, light rain" where it lands (set by the app only)
    }

    var flight: String
    var airline: String
    var dep: String
    var arr: String
    var date: String
}

extension FlightAttributes.ContentState {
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
    /// One more line when there's something worth knowing.
    var extraLine: String? {
        if phase == "scheduled" || phase == "delayed", let i = inbound { return i }
        if !done, let w = arrWeather { return "Landing weather: \(w)" }
        if let t = tail { return "Plane \(t)" }
        return nil
    }
}
