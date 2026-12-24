import SwiftUI

// Pieces that look like the website's: status pill with a dot, gate chips, the route arc with the
// small plane, the big flight card (FlightHero / PlanFlightCard), the Waypoint mark.

struct Pill: View {
    let status: FlightStatus
    var small = false
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(status.color).frame(width: small ? 7 : 8, height: small ? 7 : 8)
            Text(status.label).font(small ? .footnote.weight(.semibold) : .subheadline.weight(.semibold))
        }
        .padding(.horizontal, small ? 10 : 12).padding(.vertical, small ? 4 : 6)
        .foregroundStyle(status.color)
        .background(status.color.opacity(0.16), in: .capsule)
    }
}

struct GateChip: View {
    let value: String?
    var strong = false
    var body: some View {
        FlapText(value ?? "TBD")
            .font(.subheadline.weight(.bold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(value == nil ? Color.secondary : strong ? Color.accentColor : Color.primary)
            .background((strong ? Color.accentColor : Color.secondary).opacity(value == nil ? 0.08 : 0.15), in: .rect(cornerRadius: 7))
    }
}

/// The curved route: solid behind the plane, dashed ahead of it, with the plane on the curve. Animatable, so the
/// plane glides along the curve instead of jumping (GlidingArc).
struct RouteArc: View, Animatable {
    var progress: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { ctx, size in
            let sx = size.width / 160, sy = size.height / 54
            func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * sx, y: y * sy) }
            let p0 = (8.0, 46.0), p1 = (80.0, -6.0), p2 = (152.0, 46.0)
            let t = min(0.9, max(0.14, progress))
            func lerp(_ a: (Double, Double), _ b: (Double, Double), _ k: Double) -> (Double, Double) {
                (a.0 + (b.0 - a.0) * k, a.1 + (b.1 - a.1) * k)
            }
            let a = lerp(p0, p1, t), b = lerp(p1, p2, t), m = lerp(a, b, t)
            var done = Path(); done.move(to: pt(p0.0, p0.1)); done.addQuadCurve(to: pt(m.0, m.1), control: pt(a.0, a.1))
            var ahead = Path(); ahead.move(to: pt(m.0, m.1)); ahead.addQuadCurve(to: pt(p2.0, p2.1), control: pt(b.0, b.1))
            let tint = GraphicsContext.Shading.color(.accentColor)
            ctx.stroke(done, with: tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            ctx.stroke(ahead, with: .color(.accentColor.opacity(0.7)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [5, 6]))
            for p in [p0, p2] {
                ctx.fill(Path(ellipseIn: CGRect(x: p.0 * sx - 5, y: p.1 * sy - 5, width: 10, height: 10)), with: tint)
            }
            // The plane, pointing along the curve.
            let angle = atan2((b.1 - a.1) * sy, (b.0 - a.0) * sx)
            var plane = ctx
            plane.translateBy(x: m.0 * sx, y: m.1 * sy)
            plane.rotate(by: .radians(angle + .pi / 2))
            plane.fill(PlaneShape().path(in: CGRect(x: -11, y: -11, width: 22, height: 22)), with: .color(.primary))
        }
        .frame(height: 54)
        .accessibilityHidden(true)
    }
}

/// The arc with its plane gliding to where the flight is: from the start when the card first shows, then smoothly
/// on every update (a live position, or the clock every 15 seconds).
struct GlidingArc: View {
    let progress: Double
    @State private var shown: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RouteArc(progress: shown)
            .onAppear {
                if reduceMotion { shown = progress } else { withAnimation(.easeOut(duration: 1.1).delay(0.15)) { shown = progress } }
            }
            .onChange(of: progress) { _, p in
                if reduceMotion { shown = p } else { withAnimation(.easeInOut(duration: 1.2)) { shown = p } }
            }
    }
}

/// The website's plane glyph (top view, nose up), scaled into any square.
struct PlaneShape: Shape {
    func path(in r: CGRect) -> Path {
        // Original path in a -11...11 box (website PLANE_PATH).
        let pts: [(Double, Double)] = [
            (0, -9), (2, -6.8), (2, -1.8), (11, 3.4), (11, 6), (2, 3.4), (2, 8.6), (5, 10.7), (5, 12.8),
            (0, 11.6), (-5, 12.8), (-5, 10.7), (-2, 8.6), (-2, 3.4), (-11, 6), (-11, 3.4), (-2, -1.8), (-2, -6.8),
        ]
        let s = min(r.width, r.height) / 24
        var p = Path()
        for (i, q) in pts.enumerated() {
            let c = CGPoint(x: r.midX + q.0 * s, y: r.midY + q.1 * s)
            if i == 0 { p.move(to: c) } else { p.addLine(to: c) }
        }
        p.closeSubpath()
        return p
    }
}

/// One end of the route: big code, time (red/green with the scheduled one struck through), city.
struct RouteEnd: View {
    let code: String
    let city: String?
    let best: String?
    let sched: String?
    let delay: Double?
    var plus = 0
    var trailing = false
    /// Daylight or dark where it lands, at that moment (a small sun, sunrise, sunset or moon by the time).
    var light: Sun.Light? = nil

    var body: some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 2) {
            Text(code).font(.system(size: 34, weight: .bold, design: .rounded))
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let light { DayGlyph(light: light).font(.footnote.weight(.semibold)).foregroundStyle(.secondary) }
                FlapText((best ?? sched).map { Clock.show($0) } ?? "—")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(timeColor(best: best, sched: sched, delay: delay))
                if plus > 0 { Text("+\(plus)").font(.caption2.weight(.bold)).foregroundStyle(.secondary).fixedSize() }
            }
            if let best, let sched, best != sched {
                Text(Clock.show(sched)).font(.caption).strikethrough().foregroundStyle(.secondary)
            }
            if let city, !city.isEmpty {
                Text(city).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    .multilineTextAlignment(trailing ? .trailing : .leading)
            }
        }
    }
}

/// A route's two ends with the arc between them. The ends get the room their words need and the arc what is left, 56 to
/// 110 points wide (Dec 2026: it was always 110, so on a small iPhone the card was wider than the screen and pushed the
/// whole page out past its margins).
private struct RouteRow: Layout {
    var gap: CGFloat = 6
    var narrow: CGFloat = 56
    var wide: CGFloat = 110

    private func widths(_ total: CGFloat, _ v: Subviews) -> [CGFloat] {
        guard v.count == 3 else { return [] }
        let tight = ProposedViewSize(width: 0, height: nil)
        let room = max(0, total - gap * 2)
        // The least each end needs (its time on one line), and what it would like (its city on one line too).
        let least = (v[0].sizeThatFits(tight).width, v[2].sizeThatFits(tight).width)
        let like = max(v[0].sizeThatFits(.unspecified).width, v[2].sizeThatFits(.unspecified).width)
        let middle = min(wide, max(narrow, v[1].sizeThatFits(tight).width, room - like * 2))
        let rest = max(0, room - middle)
        var left = rest / 2
        if least.0 > left { left = least.0 } else if least.1 > rest - left { left = rest - least.1 }
        left = max(0, min(rest, left))
        return [left, middle, rest - left]
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews.reduce(gap * 2) { $0 + $1.sizeThatFits(.unspecified).width }
        let total = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? ideal
        let heights = zip(subviews, widths(total, subviews)).map { v, w in v.sizeThatFits(ProposedViewSize(width: w, height: nil)).height }
        return CGSize(width: total, height: heights.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let w = widths(bounds.width, subviews)
        guard w.count == 3 else { return }
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.minY), anchor: .topLeading, proposal: ProposedViewSize(width: w[0], height: nil))
        subviews[1].place(at: CGPoint(x: bounds.minX + w[0] + gap + w[1] / 2, y: bounds.minY), anchor: .top,
                          proposal: ProposedViewSize(width: w[1], height: nil))
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.minY), anchor: .topTrailing, proposal: ProposedViewSize(width: w[2], height: nil))
    }
}

/// The flight card from the website (FlightHero / PlanFlightCard).
struct FlightCard<Footer: View>: View {
    let flight: String
    let airline: String
    let dep: String
    let arr: String
    let depCity: String?
    let arrCity: String?
    let depBest: String?
    let depSched: String?
    let depDelay: Double?
    let arrBest: String?
    let arrSched: String?
    let arrDelay: Double?
    let plus: Int
    let minutes: Double?
    let progress: Double
    let status: FlightStatus
    /// The flight screen adds daylight at landing and the time difference ("Paris is 6 hours ahead").
    var light: Sun.Light? = nil
    var zone: [String]? = nil
    @ViewBuilder let footer: () -> Footer

    @ViewBuilder private var heading: some View {
        Text(flight).font(.headline).copyOnTap(flight)
        if let name = AirlineNames.name(airline) {
            Text(name).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                AirlineLogo(code: airline, size: 32)
                // The airline beside the number, or under it when the status needs the room ("Delayed 1h 5m").
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) { heading }
                    VStack(alignment: .leading, spacing: 1) { heading }
                }
                .layoutPriority(1)
                Spacer(minLength: 6)
                Pill(status: status, small: true).fixedSize()
            }
            RouteRow {
                RouteEnd(code: dep, city: depCity, best: depBest, sched: depSched, delay: depDelay)
                VStack(spacing: 2) {
                    GlidingArc(progress: progress).frame(maxWidth: .infinity)
                    if let minutes, minutes > 0 {
                        Text(fmtDuration(minutes)).font(.caption).foregroundStyle(.secondary)
                    }
                    // Red-eye or overnight, from the timetable's times (a delay doesn't make a flight a red-eye).
                    if let night = NightFlight.kind(dep: depSched ?? depBest, arr: arrSched ?? arrBest, plus: plus, minutes: minutes) {
                        NightTag(kind: night).padding(.top, 2)
                    }
                }
                .padding(.top, 2)
                RouteEnd(code: arr, city: arrCity, best: arrBest, sched: arrSched, delay: arrDelay, plus: plus, trailing: true, light: light)
            }
            if let zone { ZoneNoteLine(parts: zone) }
            footer()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: .rect(cornerRadius: 24))
        .shadow(color: Theme.shadow, radius: 14, y: 6)
    }
}

/// Why a flight is late (or probably will be) and what changed about its plane, in words, until it leaves (the website's
/// LateWhy; the words come from the server, lib/why.js and lib/planes.js).
struct LateWhyNote: View {
    let why: LateWhy?
    let swap: PlaneSwap?
    /// On the black flight sheet.
    var board = false

    @ViewBuilder var body: some View {
        if why != nil || swap != nil {
            VStack(alignment: .leading, spacing: 8) {
                if let why {
                    line("info.circle", DayRules.times([why.text, why.more].compactMap { $0 }.joined(separator: " ")))
                }
                if let swap { line("airplane", swap.line) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func line(_ symbol: String, _ words: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: symbol).font(.subheadline).foregroundStyle(board ? Theme.boardDim : Theme.ink2).accessibilityHidden(true)
            Text(words).font(.subheadline).foregroundStyle(board ? Theme.boardInk : Color.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

enum AirlineNames {
    private static let names = [
        "DL": "Delta", "AA": "American", "UA": "United", "WN": "Southwest", "AS": "Alaska", "B6": "JetBlue",
        "NK": "Spirit", "F9": "Frontier", "HA": "Hawaiian", "AF": "Air France", "KL": "KLM", "VS": "Virgin Atlantic",
        "BA": "British Airways", "LH": "Lufthansa", "AM": "Aeromexico", "KE": "Korean Air", "WS": "WestJet",
        "AC": "Air Canada", "EK": "Emirates", "QR": "Qatar", "EY": "Etihad", "SV": "Saudia", "LA": "LATAM",
        "9E": "Endeavor", "OO": "SkyWest", "YX": "Republic", "MQ": "Envoy", "OH": "PSA",
    ]
    static func name(_ code: String) -> String? { names[code] }
}

/// The Waypoint compass-star mark.
struct WaypointMark: View {
    var size: CGFloat = 34
    var body: some View {
        // The same shape as the app icon (public/icon.svg, a 512 grid): the "chart star", a four-point star with
        // curved sides and a round cut-out in the middle (even-odd, so the background shows through).
        // Drawn from the icon's 68…444 window, like the website's WaypointMark.
        Canvas { ctx, s in
            let k = s.width / 376
            func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: (x - 68) * k, y: (y - 68) * k) }
            var star = Path()
            star.move(to: p(256, 92))
            star.addQuadCurve(to: p(420, 256), control: p(272, 240))
            star.addQuadCurve(to: p(256, 420), control: p(272, 272))
            star.addQuadCurve(to: p(92, 256), control: p(240, 272))
            star.addQuadCurve(to: p(256, 92), control: p(240, 240))
            star.closeSubpath()
            star.addEllipse(in: CGRect(x: (236 - 68) * k, y: (236 - 68) * k, width: 40 * k, height: 40 * k))
            ctx.fill(star, with: .color(Color(red: 0.95, green: 0.95, blue: 0.96)), style: FillStyle(eoFill: true))
        }
        .frame(width: size, height: size)
    }
}

/// A section card with a small grey heading, like the website's panels.
struct Panel<Content: View>: View {
    var title: String?
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title { Text(title.uppercased()).font(.caption.weight(.bold)).foregroundStyle(.secondary) }
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: .rect(cornerRadius: 24))
        .shadow(color: Theme.shadow, radius: 14, y: 6)
    }
}

/// "Label ........ value" rows.
struct KVRow: View {
    let label: String
    let value: String?
    var body: some View {
        if let value, !value.isEmpty {
            HStack(alignment: .firstTextBaseline) {
                Text(label).foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Text(value).fontWeight(.semibold).multilineTextAlignment(.trailing)
            }
            .font(.subheadline)
        }
    }
}

struct SeatChip: View {
    let count: Int?
    let label: String
    var tint: Color = .primary
    /// In a FillRow: as wide as its share of the card (four tiles at their own width didn't fit an iPhone SE).
    var fill = false
    var body: some View {
        VStack(spacing: 1) {
            Text(count.map(String.init) ?? "?").font(.title3.weight(.bold)).foregroundStyle(tint)
            Text(label).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.8)
        .frame(minWidth: fill ? 0 : 64, maxWidth: fill ? .infinity : nil).padding(.vertical, 8).padding(.horizontal, fill ? 8 : 10)
        .background(Color.secondary.opacity(0.12), in: .rect(cornerRadius: 12))
    }
}

/// Lays its views out left to right and starts a new line when one is full (rows of chips).
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { x = 0; y += line + spacing; line = 0 }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: widest, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX { x = bounds.minX; y += line + spacing; line = 0 }
            view.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

