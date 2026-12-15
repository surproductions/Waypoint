import Foundation
import Security
import SwiftUI
import WidgetKit

/// One flight for the next-flight widget (Dec 2026, little touches phase 2). The app writes Home's next first choices
/// for the widget whenever they change (NextFlights.save); the widget reads them and moves on to the following flight
/// by itself once one lands, so it stays right without the app running. A copy of the app whose signing carries
/// neither the App Group nor a shared keychain group can't share with its widgets: the widget then says so.
struct NextFlight: Codable, Hashable, Identifiable {
    var flight: String
    var dep: String
    var arr: String
    var depCity: String?
    var arrCity: String?
    var date: String
    var depTime: String?
    var arrTime: String?
    /// Departure and landing, ms since 1970 (live times when Home had them).
    var depAbs: Double
    var arrAbs: Double?
    var gate: String?
    /// Minutes before departure that boarding usually starts (the board's boardingLead).
    var boardLead: Int?
    var id: String { "\(flight)|\(date)|\(dep)" }

    var departs: Date { Date(timeIntervalSince1970: depAbs / 1000) }
    var lands: Date { Date(timeIntervalSince1970: (arrAbs ?? depAbs + 3 * 3_600_000) / 1000) }
    var boards: Date { departs.addingTimeInterval(-Double(boardLead ?? 40) * 60) }

    static let sample = NextFlight(flight: "DL1234", dep: "ATL", arr: "LAX", depCity: "Atlanta", arrCity: "Los Angeles",
                                   date: "2026-12-15", depTime: "10:15", arrTime: "11:50",
                                   depAbs: Date().addingTimeInterval(7500).timeIntervalSince1970 * 1000,
                                   arrAbs: Date().addingTimeInterval(7500 + 5 * 3600 + 35 * 60).timeIntervalSince1970 * 1000,
                                   gate: "B14", boardLead: 40)
}

enum NextFlights {
    static let group = "group.app.waypoint.standby"
    static let kind = "WaypointNextFlight"
    private static let key = "wp.next"

    /// What the app hands over: the flights and the time format chosen in Waypoint.
    private struct Saved: Codable, Equatable { var flights: [NextFlight]; var clock: String }

    /// The App Group's settings, or nil when this copy of the app has no App Group (it needs the app's own signing).
    private static var groupDefaults: UserDefaults? {
        guard FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil else { return nil }
        return UserDefaults(suiteName: group)
    }

    /// The app keeps the widget's list in step; only a real change reloads the widget (iOS limits reloads).
    static func save(_ list: [NextFlight], is24: Bool) {
        let saved = Saved(flights: list, clock: is24 ? "24" : "12")
        guard let data = try? JSONEncoder().encode(saved), read() != data else { return }
        if let d = groupDefaults { d.set(data, forKey: key) } else if !SharedKeychain.write(data) { return }
        WidgetCenter.shared.reloadTimelines(ofKind: kind)
    }

    /// Signed out: the widget forgets the flights.
    static func clear() {
        guard read() != nil else { return }
        groupDefaults?.removeObject(forKey: key)
        SharedKeychain.delete()
        WidgetCenter.shared.reloadTimelines(ofKind: kind)
    }

    private static func read() -> Data? {
        if let d = groupDefaults { return d.data(forKey: key) }
        return SharedKeychain.read()
    }

    enum State { case cantShare, notYet, flights([NextFlight]) }

    /// What the widget shows: can't share, the app hasn't written yet, or the saved flights (maybe none).
    static func load() -> (state: State, is24: Bool) {
        guard groupDefaults != nil || SharedKeychain.available else { return (.cantShare, false) }
        guard let data = read(), let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return (.notYet, false) }
        return (.flights(saved.flights.sorted { $0.depAbs < $1.depAbs }), saved.clock == "24")
    }
}

/// The second way to hand flights to the widget, for copies of the app signed without the App Group (installed with a
/// signing tool): a keychain item in a group named after the signing team, which works when the signing gives the app
/// and its widgets every keychain group of the team (as some tools' signing does). Readable after the first unlock, so
/// the Lock Screen widget can show it. Holds only what the widget shows (flight, airports, times, gate).
enum SharedKeychain {
    private static let service = "app.waypoint.standby.next"
    private static let account = "next"

    /// "TEAMID.app.waypoint.shared", from the team part of where a keychain item lands by default; nil without one.
    private static let accessGroup: String? = {
        let probe: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "app.waypoint.standby.probe",
                                    kSecAttrAccount as String: "probe",
                                    kSecReturnAttributes as String: true]
        var found: CFTypeRef?
        var status = SecItemCopyMatching(probe as CFDictionary, &found)
        if status == errSecItemNotFound {
            var add = probe
            add[kSecValueData as String] = Data()
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(add as CFDictionary, &found)
        }
        guard status == errSecSuccess, let attrs = found as? [String: Any],
              let group = attrs[kSecAttrAccessGroup as String] as? String,
              let team = group.split(separator: ".").first, !team.isEmpty else { return nil }
        return "\(team).app.waypoint.shared"
    }()

    private static func query() -> [String: Any]? {
        guard let accessGroup else { return nil }
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                kSecAttrAccount as String: account, kSecAttrAccessGroup as String: accessGroup]
    }

    /// Whether this copy may use the shared group at all: a small test item goes in (or is there already).
    static let available: Bool = {
        guard var q = query() else { return false }
        q[kSecAttrAccount as String] = "probe"
        q[kSecValueData as String] = Data()
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(q as CFDictionary, nil)
        return status == errSecSuccess || status == errSecDuplicateItem
    }()

    static func read() -> Data? {
        guard var q = query() else { return nil }
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    @discardableResult static func write(_ data: Data) -> Bool {
        guard let q = query() else { return false }
        let update: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(q as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(add as CFDictionary, nil)
        }
        return status == errSecSuccess
    }

    static func delete() {
        guard let q = query() else { return }
        SecItemDelete(q as CFDictionary)
    }
}

/// The widget's faces in the black departures-board style (Home's board). In Shared so the app's test screens can
/// show them too (the simulator can't put a widget on a Home Screen for a screenshot).
struct NextFlightFace: View {
    enum Size { case small, medium, rectangular, inline, circular }
    let size: Size
    let now: Date
    let state: NextFlights.State
    let is24: Bool

    static let board = Color(red: 0.067, green: 0.075, blue: 0.094)
    static let ink = Color(red: 0.949, green: 0.953, blue: 0.961)
    static let dim = Color(red: 0.557, green: 0.573, blue: 0.604)
    static let line = Color(red: 0.149, green: 0.161, blue: 0.192)
    static let amber = Color(red: 0.941, green: 0.694, blue: 0.353)
    static let sky = Color(red: 0.561, green: 0.69, blue: 1)

    private var flight: NextFlight? {
        if case .flights(let list) = state { return list.first { $0.lands > now } }
        return nil
    }

    private enum Phase { case waiting, boarding, flying }
    private func phase(_ f: NextFlight) -> Phase {
        now >= f.departs ? .flying : now >= f.boards ? .boarding : .waiting
    }

    /// "10:15 AM" or "10:15" (the time format chosen in Waypoint), never split before AM/PM.
    private func clock(_ t: String?) -> String {
        guard let t else { return "—" }
        let p = t.split(separator: ":")
        guard !is24, p.count == 2, let h = Int(p[0]), let m = Int(p[1]), (0..<24).contains(h), (0..<60).contains(m) else { return t }
        return "\(h % 12 == 0 ? 12 : h % 12):\(String(format: "%02d", m))\u{202F}\(h < 12 ? "AM" : "PM")"
    }

    private func label(_ f: NextFlight) -> String {
        switch phase(f) {
        case .flying: return "IN THE AIR"
        case .boarding: return "BOARDING"
        case .waiting:
            let cal = Calendar.current
            if cal.isDate(f.departs, inSameDayAs: now) { return "NEXT DEPARTURE" }
            if let t = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(f.departs, inSameDayAs: t) { return "TOMORROW" }
            return f.departs.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()).uppercased()
        }
    }

    var body: some View {
        switch size {
        case .small: small
        case .medium: medium
        case .rectangular: rectangular
        case .inline: inline
        case .circular: circular
        }
    }

    // MARK: Home Screen

    private var small: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let f = flight {
                Text(label(f)).font(.system(size: 10.5, weight: .semibold)).tracking(1.1)
                    .foregroundStyle(phase(f) == .boarding ? Self.amber : phase(f) == .flying ? Self.sky : Self.dim)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                HStack(alignment: .center, spacing: 5) {
                    Text(f.dep)
                    Image(systemName: "airplane").font(.system(size: 11, weight: .semibold)).foregroundStyle(Self.dim)
                    Text(f.arr)
                }
                .font(.system(size: 25, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                Text(phase(f) == .flying ? "Lands \(clock(f.arrTime))" : "\(clock(f.depTime)) · \(f.flight)")
                    .font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(Self.dim).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 6)
                Rectangle().fill(Self.line).frame(height: 1)
                HStack(alignment: .top) {
                    cell(phase(f) == .flying ? "FLIGHT" : "GATE", phase(f) == .flying ? f.flight : (f.gate ?? "—"))
                    Spacer(minLength: 6)
                    countdown(f, trailing: true)
                }
                .padding(.top, 8)
            } else {
                emptySmall
            }
        }
        .foregroundStyle(Self.ink)
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var medium: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let f = flight {
                HStack {
                    Text(label(f)).font(.system(size: 10.5, weight: .semibold)).tracking(1.2)
                        .foregroundStyle(phase(f) == .boarding ? Self.amber : phase(f) == .flying ? Self.sky : Self.dim)
                    Spacer()
                    Text(f.flight).font(.system(size: 12, weight: .semibold)).foregroundStyle(Self.dim)
                }
                Spacer(minLength: 4)
                HStack(alignment: .center, spacing: 8) {
                    end(f.dep, clock(f.depTime), f.depCity, trailing: false)
                    Spacer(minLength: 4)
                    Image(systemName: "airplane").font(.system(size: 14, weight: .semibold)).foregroundStyle(Self.dim)
                    Spacer(minLength: 4)
                    end(f.arr, clock(f.arrTime), f.arrCity, trailing: true)
                }
                Spacer(minLength: 6)
                Rectangle().fill(Self.line).frame(height: 1)
                HStack(alignment: .top, spacing: 0) {
                    cell("GATE", f.gate ?? "—").frame(maxWidth: .infinity, alignment: .leading)
                    if phase(f) == .flying {
                        cell("LANDS", clock(f.arrTime)).frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        cell("BOARDS", "~\(boardsText(f))").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    countdown(f, trailing: false).frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.top, 8)
            } else {
                emptySmall
            }
        }
        .foregroundStyle(Self.ink)
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func end(_ code: String, _ time: String, _ city: String?, trailing: Bool) -> some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 1) {
            Text(code).font(.system(size: 30, weight: .semibold))
            Text(time).font(.system(size: 12.5, weight: .medium)).monospacedDigit().foregroundStyle(Self.dim)
            if let city { Text(city).font(.system(size: 11.5)).foregroundStyle(Self.dim).lineLimit(1) }
        }
        .lineLimit(1).minimumScaleFactor(0.75)
    }

    /// Boarding time in the airport's own time: the timetable time minus the usual lead.
    private func boardsText(_ f: NextFlight) -> String {
        guard let t = f.depTime else { return "—" }
        let p = t.split(separator: ":").compactMap { Int($0) }
        guard p.count == 2 else { return "—" }
        let m = ((p[0] * 60 + p[1] - (f.boardLead ?? 40)) % 1440 + 1440) % 1440
        return clock(String(format: "%02d:%02d", m / 60, m % 60))
    }

    private func cell(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(k).font(.system(size: 9.5, weight: .semibold)).tracking(1).foregroundStyle(Self.dim)
            Text(v).font(.system(size: 14, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    private func countdown(_ f: NextFlight, trailing: Bool) -> some View {
        let flying = phase(f) == .flying
        return VStack(alignment: trailing ? .trailing : .leading, spacing: 3) {
            Text(flying ? "LANDS IN" : "LEAVES IN").font(.system(size: 9.5, weight: .semibold)).tracking(1).foregroundStyle(Self.dim)
            Text(flying ? f.lands : f.departs, style: .relative)
                .font(.system(size: 14, weight: .semibold)).monospacedDigit()
                .multilineTextAlignment(trailing ? .trailing : .leading)
                .lineLimit(1).minimumScaleFactor(0.6)
        }
    }

    private var emptyText: (String, String) {
        switch state {
        case .cantShare: return ("WAYPOINT", "This copy of Waypoint can't share flights with widgets yet.")
        case .notYet: return ("WAYPOINT", "Open Waypoint once to show your next flight here.")
        case .flights: return ("NO FLIGHTS COMING UP", "Add a flight in Waypoint and it shows up here.")
        }
    }

    private var emptySmall: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(emptyText.0).font(.system(size: 10.5, weight: .semibold)).tracking(1.1).foregroundStyle(Self.dim)
            Spacer(minLength: 0)
            Image(systemName: "airplane").font(.system(size: 20, weight: .semibold)).foregroundStyle(Self.dim)
            Text(emptyText.1).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Lock Screen

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let f = flight {
                HStack(spacing: 4) {
                    Image(systemName: "airplane")
                    Text("\(f.flight) \(f.dep)–\(f.arr)").lineLimit(1).minimumScaleFactor(0.8)
                }
                .font(.headline)
                // The longest wording that fits on one line, never "Gate B…" (Dec 2026, the widget screenshots).
                if phase(f) == .flying {
                    Text("Lands \(clock(f.arrTime))").lineLimit(1).minimumScaleFactor(0.8)
                } else if let gate = f.gate {
                    ViewThatFits(in: .horizontal) {
                        Text("Leaves \(clock(f.depTime)) · Gate \(gate)")
                        Text("\(clock(f.depTime)) · Gate \(gate)")
                        Text("Leaves \(clock(f.depTime))").lineLimit(1).minimumScaleFactor(0.8)
                    }
                } else {
                    Text("Leaves \(clock(f.depTime))").lineLimit(1).minimumScaleFactor(0.8)
                }
                Text(phase(f) == .flying ? f.lands : f.departs, style: .relative).lineLimit(1)
            } else {
                Text("Waypoint").font(.headline)
                Text(emptyText.1).lineLimit(2)
            }
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var inline: some View {
        Group {
            if let f = flight {
                Label(phase(f) == .flying ? "\(f.flight) lands \(clock(f.arrTime))"
                      : "\(f.flight) \(clock(f.depTime))\(f.gate.map { " · \($0)" } ?? "")", systemImage: "airplane")
            } else {
                Label("No flights coming up", systemImage: "airplane")
            }
        }
    }

    private var circular: some View {
        VStack(spacing: 1) {
            Image(systemName: "airplane").font(.system(size: 12, weight: .semibold))
            if let f = flight {
                let t = phase(f) == .flying ? f.arrTime : f.depTime
                Text(clock(t).replacingOccurrences(of: "\u{202F}AM", with: "").replacingOccurrences(of: "\u{202F}PM", with: ""))
                    .font(.system(size: 14, weight: .semibold)).monospacedDigit().minimumScaleFactor(0.6)
                Text(phase(f) == .flying ? f.arr : f.dep).font(.system(size: 10, weight: .medium))
            } else {
                Text("—").font(.system(size: 14, weight: .semibold))
            }
        }
    }
}
