import Foundation

/// Waypoint's standby estimate: a guess from the season, the day, holidays, the time and the plane's size (a copy of the
/// website's legOdds and lib/odds.js), never real loads. In Shared because the watch app shows it too (project.yml).
struct Odds {
    enum Level: String { case light = "Light", moderate = "Moderate", heavy = "Heavy" }
    let score: Int
    let level: Level
    let reasons: [(good: Bool, text: String)]

    private static let monthBase = [50, 35, 70, 55, 50, 75, 80, 70, 35, 50, 50, 50]
    private static let dowAdj = [12, 6, -12, -10, 4, 10, -6] // Sun..Sat
    private static let dowName = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private static func ymd(_ y: Int, _ m: Int, _ d: Int) -> Date {
        utc.date(from: DateComponents(year: y, month: m + 1, day: d))!
    }
    private static func shift(_ d: Date, _ n: Int) -> Date { utc.date(byAdding: .day, value: n, to: d)! }
    /// nth weekday (0 = Sunday) of month m (0-based).
    private static func nth(_ y: Int, _ m: Int, _ wd: Int, _ n: Int) -> Date {
        let first = ymd(y, m, 1)
        let w = utc.component(.weekday, from: first) - 1
        return shift(first, (wd - w + 7) % 7 + (n - 1) * 7)
    }
    private static func last(_ y: Int, _ m: Int, _ wd: Int) -> Date {
        let end = shift(ymd(y, m + 1, 1), -1)
        let w = utc.component(.weekday, from: end) - 1
        return shift(end, -((w - wd + 7) % 7))
    }
    private static func easter(_ y: Int) -> Date {
        let a = y % 19, b = y / 100, c = y % 100, d = b / 4, e = b % 4, f = (b + 8) / 25, g = (b - f + 1) / 3
        let h = (19 * a + b - d - g + 15) % 30, i = c / 4, k = c % 4, l = (32 + 2 * e + 2 * i - h - k) % 7
        let m = (a + 11 * h + 22 * l) / 451
        let month = (h + l - 7 * m + 114) / 31, day = (h + l - 7 * m + 114) % 31 + 1
        return ymd(y, month - 1, day)
    }
    private static func holidays(_ y: Int) -> [(Date, Date, String, Int)] {
        let thanks = nth(y, 10, 4, 4), mem = last(y, 4, 1), labor = nth(y, 8, 1, 1)
        let pres = nth(y, 1, 1, 3), mlk = nth(y, 0, 1, 3), eas = easter(y), jul4 = ymd(y, 6, 4)
        return [
            (ymd(y, 0, 1), ymd(y, 0, 4), "New Year return", 22),
            (shift(mlk, -3), mlk, "MLK weekend", 10),
            (shift(pres, -3), pres, "Presidents' Day weekend", 14),
            (shift(eas, -3), shift(eas, 1), "Easter weekend", 16),
            (shift(mem, -4), shift(mem, 1), "Memorial Day weekend", 20),
            (shift(jul4, -3), shift(jul4, 3), "July 4th", 18),
            (shift(labor, -4), shift(labor, 1), "Labor Day weekend", 18),
            (shift(thanks, -2), shift(thanks, -1), "Thanksgiving rush", 28),
            (thanks, thanks, "Thanksgiving Day", 0),
            (shift(thanks, 1), shift(thanks, 4), "Thanksgiving return", 26),
            (ymd(y, 11, 18), ymd(y, 11, 31), "Christmas and New Year", 24),
        ]
    }

    enum Size { case wide, regional, mainline }
    /// A big plane, a small regional jet or something in between, from its type code ("B77W", "CRJ9"); nil when it isn't known.
    static func size(_ aircraft: String?) -> Size? {
        guard let a = aircraft, !a.isEmpty else { return nil }
        if a.range(of: #"^(A3[3-9]|A35|A38|B7[4-8]|B77|B78|A34|B76|IL9)"#, options: .regularExpression) != nil { return .wide }
        if a.range(of: #"^(CRJ|CR[279]|E1[3-9]|E7|E75|E17|E14|E45|DH8|AT[4-7]|SF3|B19|J31|E29|BCS1)"#, options: .regularExpression) != nil { return .regional }
        return .mainline
    }

    /// freq: nonstops on this route that day, when the whole list is known. fareRatio: this flight's ticket price against
    /// the cheapest that day.
    static func estimate(date iso: String, time: String?, aircraft: String?, freq: Int? = nil, fareRatio: Double? = nil) -> Odds? {
        let ymdParts = iso.split(separator: "-").compactMap { Int($0) }
        guard ymdParts.count == 3, (1...12).contains(ymdParts[1]), (1...31).contains(ymdParts[2]) else { return nil }
        let y = ymdParts[0], m = ymdParts[1] - 1, day = ymdParts[2]
        let utcDay = ymd(y, m, day)
        let dow = utc.component(.weekday, from: utcDay) - 1
        var score = monthBase[m]
        var reasons: [(Bool, String)] = []
        if m == 11 { score = day <= 15 ? 35 : 75 }
        if score <= 40 { reasons.append((true, m == 11 ? "early December is quiet" : "a quiet month")) }
        if score >= 70 { reasons.append((false, m == 11 ? "holiday season" : "a busy month")) }
        score += dowAdj[dow]
        if dowAdj[dow] <= -6 { reasons.append((true, "\(dowName[dow])s are lighter")) }
        if dowAdj[dow] >= 10 { reasons.append((false, "\(dowName[dow])s are busy")) }
        if let h = holidays(y).first(where: { utcDay >= $0.0 && utcDay <= $0.1 }) {
            score += h.3
            reasons.append(h.3 > 0 ? (false, h.2) : (true, "\(h.2) itself is quiet"))
        }
        let clock = (time ?? "12:00").split(separator: ":").compactMap { Int($0.prefix(2)) }
        let hour = clock.count >= 2 ? Double(clock[0]) + Double(clock[1]) / 60 : 12
        if hour < 7.5 { score -= 10; reasons.append((true, "early flight")) }
        else if hour >= 15 && hour < 19 { score += 5; reasons.append((false, "evening rush")) }
        else if hour >= 21 { score -= 4 }
        switch size(aircraft) {
        case .wide?: score -= 6; reasons.append((true, "big plane"))
        case .regional?: score += 8; reasons.append((false, "small regional jet"))
        default: break
        }
        if let n = freq {
            if n >= 10 { score -= 8; reasons.append((true, "\(n) flights that day")) }
            else if n <= 2 { score += 8; reasons.append((false, n == 1 ? "only flight that day" : "only 2 flights that day")) }
        }
        if let f = fareRatio {
            if f >= 2 { score += 12; reasons.append((false, "fares are high (usually a full plane)")) }
            else if f >= 1.5 { score += 6; reasons.append((false, "fares above the cheapest")) }
            else if f <= 1.1 { score -= 5; reasons.append((true, "cheap fare (usually space)")) }
        }
        let level: Level = score < 40 ? .light : score <= 65 ? .moderate : .heavy
        return Odds(score: score, level: level, reasons: reasons.map { (good: $0.0, text: $0.1) })
    }
}
