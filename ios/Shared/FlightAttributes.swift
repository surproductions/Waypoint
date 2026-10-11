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
}
