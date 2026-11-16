import Foundation

/// Time format: 12-hour ("1:05 PM", the default) or 24-hour ("13:05"). Chosen in the profile menu here or in
/// the website's Settings → Appearance → Time format, and saved on the account (GET/PUT /api/prefs) so the
/// website, this app, the watch and notifications all agree. Flight data itself is always "HH:mm".
enum Clock {
    static let key = "wp.clock"
    static var is24: Bool { UserDefaults.standard.string(forKey: key) == "24" }

    /// "13:05" → "1:05 PM" unless 24-hour is chosen. Anything that isn't "HH:mm" comes back unchanged.
    static func show(_ t: String) -> String {
        if is24 { return t }
        let p = t.split(separator: ":")
        guard p.count == 2, p[0].count <= 2, p[1].count == 2, let h = Int(p[0]), let m = Int(p[1]),
              (0..<24).contains(h), (0..<60).contains(m) else { return t }
        let h12 = h % 12 == 0 ? 12 : h % 12
        return "\(h12):\(String(p[1])) \(h < 12 ? "AM" : "PM")"
    }

    /// "1:05 PM" → "1:05", for tight spots like the Dynamic Island.
    static func short(_ t: String) -> String {
        t.replacingOccurrences(of: " AM", with: "").replacingOccurrences(of: " PM", with: "")
    }
}
