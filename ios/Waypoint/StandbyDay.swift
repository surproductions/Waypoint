import SwiftUI
import Charts
import UIKit

// "How full the day looks" (Dec 2026): above Routes results, one column per departure hour with the best standby
// estimate among the ways leaving in that hour. Taller = fuller (Heavy), like the striped bars everywhere else, so the
// level reads from the height and the axis words, not from colour alone. Waypoint's estimate (season, day, time, plane size), never
// loads. Nothing is fetched: it's drawn from the results already on screen.

enum StandbyRank {
    /// The estimate the result shows (its first flight): Light 0, Moderate 1, Heavy 2 (unknown counts as Moderate).
    static func of(_ it: Itin) -> Int {
        guard let l = it.legs.first, let o = Odds.estimate(date: l.depDate, time: l.depTime, aircraft: l.aircraft) else { return 1 }
        switch o.level { case .light: return 0; case .moderate: return 1; case .heavy: return 2 }
    }
    static let names = ["Light", "Moderate", "Heavy"]
}

struct StandbyDayChart: View {
    let list: [Itin]
    @State private var picked: Int?

    /// Column fills, checked for colour-blind separation and contrast on the card in both modes (the pills' text
    /// colours are darker; a chart fill needs a lighter amber to stay apart from the red).
    private static let fills: [Color] = [
        dyn(0x17794D, 0x2C9061), // Light
        dyn(0xD9A21B, 0xC69434), // Moderate
        dyn(0xBE3A1E, 0xD2402E), // Heavy
    ]
    private static func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
        func c(_ v: UInt32) -> UIColor {
            UIColor(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? c(dark) : c(light) })
    }

    struct Hour: Identifiable {
        let hour: Int
        let rank: Int // the best (lowest) among the ways leaving in this hour
        let ways: [Itin]
        var id: Int { hour }
        var height: Int { rank + 1 } // Light 1, Moderate 2, Heavy 3
    }

    private var hours: [Hour] {
        var by: [Int: [Itin]] = [:]
        for it in list {
            guard let t = it.legs.first?.depTime, let h = Int(t.prefix(2)), (0..<24).contains(h) else { continue }
            by[h, default: []].append(it)
        }
        return by.keys.sorted().map { h in
            let ways = by[h]!.sorted { $0.legs.first?.depTime ?? "" < $1.legs.first?.depTime ?? "" }
            return Hour(hour: h, rank: ways.map(StandbyRank.of).min() ?? 1, ways: ways)
        }
    }

    /// Shown when the results cover at least two different hours.
    static func worthShowing(_ list: [Itin]) -> Bool {
        list.count >= 3 && Set(list.compactMap { $0.legs.first.flatMap { Int($0.depTime.prefix(2)) } }).count >= 2
    }

    var body: some View {
        let hs = hours
        let lo = max(0, (hs.first?.hour ?? 6) - 1), hi = min(24, (hs.last?.hour ?? 22) + 2)
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("How full the day looks").font(.system(size: 16, weight: .semibold))
                Text("Shorter is better. Waypoint's estimate by departure hour, not loads.").font(.footnote).foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Chart(hs) { h in
                BarMark(x: .value("Hour", h.hour), y: .value("How full", h.height), width: .fixed(10))
                    .foregroundStyle(Self.fills[h.rank])
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 4))
                    .opacity(picked == nil || picked == h.hour ? 1 : 0.35)
                    .accessibilityLabel(Self.hourText(h.hour))
                    .accessibilityValue("\(StandbyRank.names[h.rank]), \(h.ways.count) way\(h.ways.count == 1 ? "" : "s")")
            }
            .chartXScale(domain: lo...hi)
            .chartYScale(domain: 0...3)
            .chartXAxis {
                AxisMarks(values: Array(stride(from: (lo + 2) / 3 * 3, through: hi, by: 3))) { v in
                    AxisValueLabel { if let h = v.as(Int.self) { Text(Self.hourText(h % 24)) } }
                        .foregroundStyle(Theme.ink2)
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: [1, 2, 3]) { v in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Theme.line)
                    AxisValueLabel {
                        if let n = v.as(Int.self), (1...3).contains(n) { Text(StandbyRank.names[n - 1]) }
                    }
                    .foregroundStyle(Theme.ink2)
                }
            }
            .chartXSelection(value: $picked)
            .frame(height: 132)
            .animation(.wpSpring, value: picked)
            Text(caption(hs)).font(.footnote).foregroundStyle(Theme.ink2)
                .contentTransition(.opacity).animation(.wpSpring, value: picked)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(Theme.card, in: .rect(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.cardLine))
        .shadow(color: Theme.shadow, radius: 8, y: 3)
        .onChange(of: picked) { _, v in if v != nil { UISelectionFeedbackGenerator().selectionChanged() } }
    }

    /// Touching a column names its flights; otherwise the best hours.
    private func caption(_ hs: [Hour]) -> String {
        if let p = picked, let h = hs.min(by: { abs($0.hour - p) < abs($1.hour - p) }), abs(h.hour - p) <= 1 {
            let names = h.ways.prefix(3).map { it in
                "\(it.legs.map(\.flight).joined(separator: " + ")) at \(Clock.show(it.legs.first?.depTime ?? ""))"
            }
            return "\(Self.hourText(h.hour)): \(names.joined(separator: ", "))\(h.ways.count > 3 ? " and \(h.ways.count - 3) more" : ""). Best \(StandbyRank.names[h.rank])."
        }
        guard let best = hs.map(\.rank).min() else { return "" }
        let top = hs.filter { $0.rank == best }.map { Self.hourText($0.hour) }
        let when = top.count > 4 ? "\(top.prefix(4).joined(separator: ", ")) and more" : top.joined(separator: ", ")
        return "\(StandbyRank.names[best]) is the best here: \(when). Touch a column for its flights."
    }

    /// "7 AM" / "19:00", following the time format.
    static func hourText(_ h: Int) -> String {
        if Clock.is24 { return String(format: "%02d:00", h) }
        return "\(h % 12 == 0 ? 12 : h % 12)\(Clock.gap)\(h < 12 ? "AM" : "PM")"
    }
}
