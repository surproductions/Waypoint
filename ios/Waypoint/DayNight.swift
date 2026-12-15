import CoreLocation
import Foundation
import SwiftUI

/// Day and night (Dec 2026, little touches phase 2): where the sun is at a moment, whether a place is in daylight, at
/// sunrise or sunset, or in the dark, and the dark side of the earth as rings for the flight map. The same steps as
/// the website's sunAt / daylight / nightRing in app.jsx (keep them in step). Low-precision solar formulas, good to a
/// few hundredths of a degree, so sunrise and sunset come out within a minute or two. Nothing is fetched.
enum Sun {
    private static let r = Double.pi / 180

    /// Where the sun is overhead at a moment: declination and longitude, in degrees.
    static func at(_ date: Date) -> (dec: Double, lon: Double) {
        let d = date.timeIntervalSince1970 / 86400 - 10957.5 // days since 2000-01-01 12:00 UTC
        let g = (357.529 + 0.98560028 * d) * r
        let q = 280.459 + 0.98564736 * d
        let l = (q + 1.915 * sin(g) + 0.020 * sin(2 * g)) * r
        let e = (23.439 - 0.00000036 * d) * r
        let ra = atan2(cos(e) * sin(l), cos(l)) / r
        let dec = asin(sin(e) * sin(l)) / r
        let gmst = 280.46061837 + 360.98564736629 * d
        return (dec, wrap(ra - gmst))
    }

    /// A longitude brought into -180…180.
    static func wrap(_ lon: Double) -> Double {
        let x = (lon + 180).truncatingRemainder(dividingBy: 360)
        return (x < 0 ? x + 360 : x) - 180
    }

    /// How high the sun is above the horizon at a place and moment, in degrees.
    static func height(_ c: CLLocationCoordinate2D, at date: Date) -> Double {
        let s = at(date)
        let lat = c.latitude * r
        return asin(sin(lat) * sin(s.dec * r) + cos(lat) * cos(s.dec * r) * cos((c.longitude - s.lon) * r)) / r
    }

    enum Light: String { case day, sunrise, sunset, night }

    /// Daylight from 4° up, night once the sun is 6° down (the end of evening twilight), sunrise or sunset between.
    static func light(_ c: CLLocationCoordinate2D, at date: Date) -> Light {
        let h = height(c, at: date)
        if h >= 4 { return .day }
        if h < -6 { return .night }
        return wrap(c.longitude - at(date).lon) > 0 ? .sunset : .sunrise
    }

    /// The dark side where the sun is lower than `below` degrees: a ring of points around the spot opposite the sun,
    /// closed along the top or bottom of the map when it covers a pole. Longitudes run on without jumps (they may go
    /// past ±180); see pieces(_:) for the map.
    static func nightRing(at date: Date, below: Double, steps: Int = 240) -> [CLLocationCoordinate2D] {
        let s = at(date)
        let latC = -s.dec, lonC = s.lon + 180
        var rad = 90 + below
        let toN = 90 - latC, toS = 90 + latC
        // A pole right on the edge makes the ring's longitudes spin; nudge the edge off it.
        if abs(toN - rad) < 0.4 { rad = toN + (rad >= toN ? 0.4 : -0.4) }
        if abs(toS - rad) < 0.4 { rad = toS + (rad >= toS ? 0.4 : -0.4) }
        let p1 = latC * r, l1 = lonC * r, dd = rad * r
        var pts: [(lat: Double, lon: Double)] = []
        for i in 0...steps {
            let b = Double(i) / Double(steps) * 2 * .pi
            let p2 = asin(sin(p1) * cos(dd) + cos(p1) * sin(dd) * cos(b))
            let l2 = l1 + atan2(sin(b) * sin(dd) * cos(p1), cos(dd) - sin(p1) * sin(p2))
            var lon = l2 / r
            if let last = pts.last {
                while lon - last.lon > 180 { lon -= 360 }
                while lon - last.lon < -180 { lon += 360 }
            }
            pts.append((max(-85, min(85, p2 / r)), lon))
        }
        let north = toN < rad, south = toS < rad
        if north || south, let first = pts.first, let last = pts.last {
            let edge: Double = north ? 85 : -85
            pts.append((edge, last.lon))
            pts.append((edge, first.lon))
        }
        return pts.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
    }

    /// A ring cut into pieces that each stay within -180…180 (MapKit draws a shape that runs past them the wrong way
    /// round): the ring is shifted by whole turns and clipped to the map's width each time.
    static func pieces(_ ring: [CLLocationCoordinate2D]) -> [[CLLocationCoordinate2D]] {
        var out: [[CLLocationCoordinate2D]] = []
        for shift in stride(from: -720.0, through: 720.0, by: 360) {
            let moved = ring.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude + shift) }
            let clipped = clip(clip(moved, keep: { $0.longitude >= -180 }, at: -180), keep: { $0.longitude <= 180 }, at: 180)
            if clipped.count >= 3 { out.append(clipped) }
        }
        return out
    }

    /// One side of a polygon clip (Sutherland–Hodgman) against the meridian `at`.
    private static func clip(_ poly: [CLLocationCoordinate2D], keep: (CLLocationCoordinate2D) -> Bool, at lon: Double) -> [CLLocationCoordinate2D] {
        guard let lastPoint = poly.last else { return [] }
        var out: [CLLocationCoordinate2D] = []
        var prev = lastPoint
        for cur in poly {
            let inCur = keep(cur), inPrev = keep(prev)
            if inCur != inPrev {
                let t = (lon - prev.longitude) / (cur.longitude - prev.longitude)
                out.append(CLLocationCoordinate2D(latitude: prev.latitude + t * (cur.latitude - prev.latitude), longitude: lon))
            }
            if inCur { out.append(cur) }
            prev = cur
        }
        return out
    }
}

/// The time difference between where a flight leaves and where it lands, from times the flight data already has
/// (Dec 2026): "Lands Wed 7:25 AM · Paris is 6 hours ahead", "Los Angeles is 3 hours behind", or across the
/// Pacific westward "You land the day before you left". The website's zoneParts does the same; keep them in step.
enum TimeZoneNote {
    /// Minutes east of UTC at an airport, from a local date + "HH:mm" there and the same moment in ms since 1970
    /// (rounded to 15 minutes; nil when it can't be worked out).
    static func offset(date: String?, time: String?, abs: Double?) -> Int? {
        guard let date, let time, let abs else { return nil }
        let d = date.split(separator: "-").compactMap { Int($0) }
        let t = time.prefix(5).split(separator: ":").compactMap { Int($0) }
        guard d.count == 3, t.count == 2 else { return nil }
        var c = DateComponents()
        c.year = d[0]; c.month = d[1]; c.day = d[2]; c.hour = t[0]; c.minute = t[1]
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        guard let asUTC = cal.date(from: c) else { return nil }
        let off = Int(((asUTC.timeIntervalSince1970 * 1000 - abs) / 60000 / 15).rounded()) * 15
        return off > 14 * 60 || off < -12 * 60 ? nil : off
    }

    /// "3 hours", "1 hour", "5½ hours", "5 h 45 min", "30 minutes".
    static func hours(_ minutes: Int) -> String {
        let a = abs(minutes), h = a / 60, m = a % 60
        if m == 0 { return "\(h) hour\(h == 1 ? "" : "s")" }
        if h == 0 { return "\(m) minutes" }
        if m == 30 { return "\(h)½ hours" }
        return "\(h) h \(m) min"
    }

    /// The parts of the note, or nil when nothing changes (same time zone, same day).
    /// days: the local landing date minus the departure date.
    static func parts(depOffset: Int?, arrOffset: Int?, days: Int, arrTime: String?, arrDay: Date?, arrCity: String?) -> [String]? {
        guard let depOffset, let arrOffset else { return nil }
        let diff = arrOffset - depOffset
        var out: [String] = []
        if days < 0 {
            out.append("You land the day before you left")
        } else if days > 0, let arrTime {
            let wd = arrDay.map { d -> String in
                var cal = Calendar(identifier: .gregorian)
                cal.timeZone = TimeZone(secondsFromGMT: arrOffset * 60) ?? .gmt
                let f = DateFormatter()
                f.calendar = cal; f.timeZone = cal.timeZone; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "EEE"
                return f.string(from: d) + " "
            } ?? ""
            out.append("Lands \(wd)\(Clock.show(arrTime))")
        }
        if diff != 0 {
            let place = (arrCity?.isEmpty == false ? arrCity : nil) ?? "It"
            out.append("\(place) is \(hours(diff)) \(diff > 0 ? "ahead" : "behind")")
        }
        return out.isEmpty ? nil : out
    }
}

/// A small sun, sunrise, sunset or moon by a landing time: daylight or dark where the plane lands, at that moment.
struct DayGlyph: View {
    let light: Sun.Light
    var body: some View {
        Image(systemName: Self.symbol(light))
            .symbolRenderingMode(.hierarchical)
            .accessibilityLabel(Self.words(light))
    }
    static func symbol(_ l: Sun.Light) -> String {
        switch l {
        case .day: return "sun.max"
        case .sunrise: return "sunrise"
        case .sunset: return "sunset"
        case .night: return "moon"
        }
    }
    static func words(_ l: Sun.Light) -> String {
        switch l {
        case .day: return "Lands in daylight"
        case .sunrise: return "Lands around sunrise"
        case .sunset: return "Lands around sunset"
        case .night: return "Lands after dark"
        }
    }
}

/// The time-difference line on the flight screen and the peek sheet: a clock and the parts, wrapping between parts.
struct ZoneNoteLine: View {
    let parts: [String]
    var tint: Color = .secondary
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "clock").font(.caption.weight(.semibold))
            Text(parts.joined(separator: " · ")).fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
        .foregroundStyle(tint)
        .accessibilityElement(children: .combine)
    }
}
