import Foundation
import Observation

/// Time format: 12-hour ("1:05 PM", the default) or 24-hour ("13:05"). Chosen in the profile menu here or in
/// the website's Settings → Appearance → Time format, and saved on the account (GET/PUT /api/prefs) so the
/// website, this app, the watch and notifications all agree. Flight data itself is always "HH:mm".
enum Clock {
    static let key = "wp.clock"
    /// Read fresh each time. Inside a SwiftUI view the read also marks that view as one that shows a time
    /// (ClockWatch), so it's redrawn when the format changes.
    static var is24: Bool {
        ClockWatch.shared.touch()
        return UserDefaults.standard.string(forKey: key) == "24"
    }

    /// The space between a time and AM/PM: narrow and unbreakable, like iPhone's own clock, so "10:15 AM" is never
    /// split over two lines (Dec 2026).
    static let gap = "\u{202F}"

    /// "13:05" → "1:05 PM" unless 24-hour is chosen. Anything that isn't "HH:mm" comes back unchanged.
    static func show(_ t: String) -> String {
        if is24 { return t }
        let p = t.split(separator: ":")
        guard p.count == 2, p[0].count <= 2, p[1].count == 2, let h = Int(p[0]), let m = Int(p[1]),
              (0..<24).contains(h), (0..<60).contains(m) else { return t }
        let h12 = h % 12 == 0 ? 12 : h % 12
        return "\(h12):\(String(p[1]))\(gap)\(h < 12 ? "AM" : "PM")"
    }

    /// A length of time, written one way everywhere (Dec 2026): "25 min", "1h", "1h 5m". The website's fmtDur and the
    /// server's lib/span.js do the same.
    static func span(_ minutes: Double) -> String {
        guard minutes.isFinite else { return "" }
        let t = max(0, Int(minutes.rounded())), h = t / 60, m = t % 60
        if h == 0 { return "\(m) min" }
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }
    static func span(_ minutes: Int) -> String { span(Double(minutes)) }

    /// How long ago (ms since 1970): "just now", "4 min ago", "2h ago", then the day.
    static func ago(_ ms: Double, now: Date = Date()) -> String {
        let m = Int(((now.timeIntervalSince1970 * 1000 - ms) / 60000).rounded())
        if m < 1 { return "just now" }
        if m < 60 { return "\(m) min ago" }
        if m < 1440 { return "\(Int((Double(m) / 60).rounded()))h ago" }
        return Date(timeIntervalSince1970: ms / 1000).formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }

    /// The time of day at a moment, on this iPhone's own clock: "5:12 PM" or "17:12". For what doesn't redraw by
    /// itself (the Lock Screen), where "4 min ago" would soon be wrong.
    static func at(_ ms: Double) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: ms / 1000))
        return show(String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0))
    }

    /// "1:05 PM" → "1:05", for tight spots like the Dynamic Island. Takes either space (times from the server's
    /// Live Activity updates use a plain one).
    static func short(_ t: String) -> String {
        var s = t
        for sp in [" ", gap, "\u{00A0}"] { for ap in ["AM", "PM"] { s = s.replacingOccurrences(of: sp + ap, with: "") } }
        return s
    }
}

/// Redraws the views that show a time when the time format changes, and only those (Dec 2026). The whole app used to
/// be rebuilt instead (.id(clock) on MainView), which snapped the profile menu shut, closed and reopened Settings and
/// blanked Home while it fetched the trips again.
///
/// Clock.is24 reads `version`, and SwiftUI's Observation records that read for the view whose body is being drawn,
/// however deep the call (a model's time text, a helper), so that view is redrawn when `version` changes. Every
/// writer of the format (the profile menu, Settings, the account's prefs at sign-in, the website inside the app)
/// goes through UserDefaults, which is watched here.
@Observable
final class ClockWatch {
    static let shared = ClockWatch()
    private(set) var version = 0
    @ObservationIgnored private var seen = UserDefaults.standard.string(forKey: Clock.key)
    @ObservationIgnored private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in self?.check() }
    }

    /// Views are drawn on the main thread; a read anywhere else (a Live Activity's text) needs no tracking.
    func touch() {
        if Thread.isMainThread { _ = version }
    }

    private func check() {
        let now = UserDefaults.standard.string(forKey: Clock.key)
        guard now != seen else { return }
        seen = now
        version += 1
    }
}
