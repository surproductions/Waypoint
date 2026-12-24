import Foundation

// Two small sets of rules that the website has too (public/app.jsx): which routes the first page of Routes shows, and
// what Undo puts back. The same steps, so keep them in step. Foundation only: they compile on Linux, where both sides
// are run on the same made-up trips and lists and compared.

// MARK: - "Your routes" (the website's usualRoutes)

/// The routes you're likely to look for, most likely first: your trips and the way back from them, what you searched
/// lately, your commutes, and what you've flown more than once. All of it is on the iPhone already: no lookups.
enum UsualRoutes {
    struct Seg {
        let dep, arr, date: String
        /// The local date it lands, when it isn't the day it leaves.
        var arrDate: String? = nil
        var depAbs: Double? = nil
    }
    struct Recent { let from, to, date: String; let stops: Int }
    struct Commute { let from, to: String; let days: [Int] }

    struct Route: Hashable, Identifiable {
        let from, to, date: String
        /// The most stops: 0 to 3 (3 = 3+).
        let stops: Int
        let why: String
        var id: String { "\(from)-\(to)" }

        /// Why it's in the list.
        var words: String {
            switch why {
            case "trip": return "On Home"
            case "back": return "The way back"
            case "commute": return "Your commute"
            case "recent": return "Searched lately"
            default: return "Flown \(why.dropFirst(5)) times"
            }
        }
    }

    /// plans: each trip's plans, each plan's flights. now in ms; today and every date as "2026-12-24".
    static func list(plans: [[[Seg]]], recent: [Recent], commutes: [Commute], flown: [(from: String, to: String)],
                     today: String, now: Double) -> [Route] {
        var out: [Route] = []
        func add(_ from: String, _ to: String, _ date: String, _ stops: Int, _ why: String) {
            guard !from.isEmpty, !to.isEmpty, from != to, !out.contains(where: { $0.from == from && $0.to == to }) else { return }
            out.append(Route(from: from, to: to, date: max(date, today), stops: stops, why: why))
        }
        // A trip counts by its first plan that's still to leave.
        func ahead(_ s: Seg?) -> Bool {
            guard let s else { return false }
            return s.depAbs.map { $0 > now } ?? (s.date >= today)
        }
        let trips = plans.compactMap { p in p.first { ahead($0.first) } }.filter { !$0.isEmpty }
            .enumerated().sorted { ($0.element[0].date, $0.offset) < ($1.element[0].date, $1.offset) }.map(\.element)
        for t in trips.prefix(3) {
            guard let a = t.first, let b = t.last else { continue }
            add(a.dep, b.arr, a.date, min(t.count - 1, 3), "trip")
            // The way back, unless a trip already leaves from there.
            if !plans.contains(where: { $0.contains { $0.first?.dep == b.arr } }) { add(b.arr, a.dep, b.arrDate ?? b.date, min(t.count - 1, 3), "back") }
        }
        for r in recent.prefix(4) { add(r.from, r.to, r.date, r.stops, "recent") }
        for c in commutes { add(c.from, c.to, next(c.days, today: today), 0, "commute") }
        var often: [String: Int] = [:]
        for f in flown where !f.from.isEmpty && !f.to.isEmpty { often["\(f.from)|\(f.to)", default: 0] += 1 }
        for (k, n) in often.filter({ $0.value > 1 }).sorted(by: { ($1.value, $0.key) < ($0.value, $1.key) }) {
            let p = k.split(separator: "|").map(String.init)
            if p.count == 2 { add(p[0], p[1], today, 0, "flown\(n)") }
        }
        return Array(out.prefix(6))
    }

    /// The next of these weekdays (0 = Sunday), today included.
    static func next(_ days: [Int], today: String) -> String {
        guard !days.isEmpty, let d = iso.date(from: today) else { return today }
        for i in 0..<7 {
            let x = d.addingTimeInterval(Double(i) * 86400)
            if days.contains(utc.component(.weekday, from: x) - 1) { return iso.string(from: x) }
        }
        return today
    }

    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return c
    }()
    private static let iso: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}

// MARK: - Undo (the website's putBack and putBackTrips)

/// Puts back exactly what was taken out, at its old place, into the list as it is by then: whatever changed in between
/// stays. was = the list before, left = what stayed, now = the list at the moment of the tap.
enum PutBack {
    typealias Item = [String: Any]

    static func list(_ now: [Item], was: [Item], left: [Item], id: (Item) -> String) -> [Item] {
        var out = now
        let ids = was.map(id), stay = left.map(id)
        // Which ones went: walk both lists (taking out never changes the order of the rest).
        var gone: [Int] = [], j = 0
        for i in ids.indices { if j < stay.count, stay[j] == ids[i] { j += 1 } else { gone.append(i) } }
        for i in gone {
            let k = ids[i], stayed = stay.filter { $0 == k }.count
            // Already put back, here or on another device.
            guard out.filter({ id($0) == k }).count <= stayed else { continue }
            out.insert(was[i], at: min(i, out.count))
        }
        return out
    }

    /// Trips on Home: whole ones, and plans taken out of a trip that stayed.
    static func trips(_ now: [Item], was: [Item], left: [Item]) -> [Item] {
        // A whole trip's phone alerts are set up again (its old watch was deleted with it).
        let stayed = Set(left.map(key))
        let before = was.map { p -> Item in
            guard !stayed.contains(key(p)) else { return p }
            var q = p
            q["watch"] = nil
            return q
        }
        return list(now, was: before, left: left, id: key).map { p in
            guard let a = was.first(where: { key($0) == key(p) }), let b = left.first(where: { key($0) == key(p) }) else { return p }
            var q = p
            q["options"] = list(options(p), was: options(a), left: options(b), id: plan)
            return q
        }
    }

    static func key(_ p: Item) -> String { p["key"] as? String ?? "" }
    private static func options(_ p: Item) -> [Item] { p["options"] as? [Item] ?? [] }
    /// A plan is its flights on their days.
    private static func plan(_ o: Item) -> String {
        (o["segments"] as? [Item] ?? []).map { "\($0["flight"] as? String ?? "")|\($0["date"] as? String ?? "")" }.joined(separator: ">")
    }
}
