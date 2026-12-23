import Foundation
import SwiftUI

// The seat line (Dec 2026): one answer to "will I get on?", the same on Home, the flight screen, the Lock Screen, the
// widget and the watch. A row of seats: people ahead of you in grey, you in blue, seats to spare as outlines, and past a
// red line the people without a seat. Numbers someone really saw are solid; Waypoint's guess is always striped.
// The website draws the same with the same rules (app.jsx "the seats you saw", styles.css "the seat line"): keep them in
// step. In Shared, and also part of the watch app (project.yml), so nothing here may use UIKit, ActivityKit or the
// app's Theme: the colours are handed in (SeatInk).

// MARK: - The numbers

/// The seats seen for a flight: typed in by you after Check loads (Seen.swift), or loads someone shared (Requests).
struct SeatNumbers: Codable, Hashable {
    /// Open seats; below zero when the flight is oversold.
    var open: Int
    /// People ahead of you, or the whole standby list for shared loads (nil: not given).
    var ahead: Int?
    /// How many you are (0 for someone else's numbers).
    var party: Int
    /// When they were seen, ms since 1970.
    var at: Double
    /// You typed them in yourself.
    var mine: Bool
    /// Who shared them ("you" for loads you shared in Requests).
    var by: String? = nil
    /// Your look before this one, so the row can show that you moved up.
    var was: Was? = nil

    struct Was: Codable, Hashable { var open: Int; var ahead: Int; var at: Double }

    /// Which numbers count for a flight: what you saw yourself, unless loads someone shared are more than an hour newer
    /// (the same rule as lib/seen.js pick and the website's seatsFor).
    static func pick(mine: SeatNumbers?, shared: SeatNumbers?) -> SeatNumbers? {
        guard let mine else { return shared }
        if let shared, shared.at > mine.at + 3_600_000 { return shared }
        return mine
    }

    /// Loads move fastest just before departure, so numbers count as old after 30 minutes in the last 3 hours, 3 hours
    /// on the last day, 12 hours before that. 0 = fresh, 1 = getting old (the row turns paler), 2 = old.
    func age(depAbs: Double?, now: Date = Date()) -> Int {
        let t = now.timeIntervalSince1970 * 1000, hour = 3_600_000.0
        var left = 24 * hour
        if let d = depAbs, d > 0 { left = d - t }
        let limit = left <= 3 * hour ? hour / 2 : left <= 24 * hour ? 3 * hour : 12 * hour
        return t - at > limit ? 2 : t - at > limit / 2 ? 1 : 0
    }

    /// No numbers yet, or old ones: Check loads is the blue button then, and steps back to grey once they're fresh.
    static func needsLook(_ n: SeatNumbers?, depAbs: Double?, now: Date = Date()) -> Bool {
        guard let n else { return true }
        return n.age(depAbs: depAbs, now: now) == 2
    }

    static func seats(_ n: Int) -> String { "\(n) seat\(n == 1 ? "" : "s")" }

    /// The answer: the open seats against the people ahead and you.
    var chance: SeatChance {
        guard let ahead else {
            // Shared open seats without the standby list: no answer, only the number.
            return open > 0 ? SeatChance(tone: .plain, word: "\(open) open", text: "standby list not given", short: "\(open) open")
                : SeatChance(tone: .bad, word: "Unlikely", text: "no open seats", short: "No open seats")
        }
        let spare = open - ahead - party
        if spare < 0 { return SeatChance(tone: .bad, word: "Unlikely", text: "\(Self.seats(-spare)) short", short: "\(-spare) short") }
        if party == 0 && open <= 0 { return SeatChance(tone: .bad, word: "Unlikely", text: "no open seats", short: "No open seats") }
        if spare > 4 { return SeatChance(tone: .ok, word: "Good chance", text: "\(spare) seats to spare", short: "\(spare) to spare") }
        if spare > 0 { return SeatChance(tone: .mid, word: "Tight", text: "\(Self.seats(spare)) to spare", short: "\(spare) to spare") }
        if party == 0 { return SeatChance(tone: .mid, word: "Tight", text: "no seats to spare", short: "0 to spare") }
        return party > 1 ? SeatChance(tone: .mid, word: "Tight", text: "the last seats", short: "Last seats")
            : SeatChance(tone: .mid, word: "Tight", text: "the last seat", short: "Last seat")
    }

    /// The second half of the answer line: "6 seats to spare", or "oversold by 3".
    var answer: String { open < 0 ? "oversold by \(-open)" : chance.text }

    /// People without a seat, and seats left over, for the words under the row.
    var without: Int { ahead.map { max(0, $0 + party - max(0, open)) } ?? 0 }
    var spare: Int { ahead.map { max(0, open - $0 - party) } ?? max(0, open) }

    /// For VoiceOver: "Good chance, 6 seats to spare, 11 open seats, 4 people ahead of you, seen 4 min ago".
    func spoken(now: Date = Date()) -> String {
        let c = chance
        var parts = ["\(c.word), \(c.text)", "\(max(0, open)) open seat\(open == 1 ? "" : "s")"]
        if let a = ahead { parts.append(mine ? "\(a) \(a == 1 ? "person" : "people") ahead of you" : "\(a) on standby") }
        parts.append("seen \(Clock.ago(at, now: now))")
        return parts.joined(separator: ", ")
    }

    /// Your seat once you got on, drawn in green: the numbers you last saw, else just you.
    static func got(_ n: SeatNumbers?, party: Int) -> SeatNumbers {
        if let n, n.mine { return n }
        return SeatNumbers(open: 0, ahead: 0, party: max(1, party), at: 0, mine: true)
    }
}

/// What a tone means, in Waypoint's status colours.
enum SeatTone: Hashable { case ok, mid, bad, plain }

struct SeatChance: Hashable {
    let tone: SeatTone
    /// "Good chance", "Tight", "Unlikely".
    let word: String
    /// "6 seats to spare": beside the word on a line of its own.
    let text: String
    /// "6 to spare": at the end of a row.
    let short: String
}

/// Waypoint's own guess when there are no numbers: one bar for Light, two for Moderate, three for Heavy (a fuller plane
/// fills more), always striped.
enum SeatGuess: String, Codable, Hashable {
    case light = "Light", moderate = "Moderate", heavy = "Heavy"
    var bars: Int { self == .light ? 1 : self == .heavy ? 3 : 2 }
    var tone: SeatTone { self == .light ? .ok : self == .heavy ? .bad : .mid }

    /// From an estimate's word ("Light"…); Moderate when it isn't one of the three.
    init(word: String?) { self = SeatGuess(rawValue: word ?? "") ?? .moderate }
}

/// The row, front to back: people ahead with a seat, you, seats to spare; past the red line, people without a seat. At
/// most `most` places are drawn: the bigger groups shrink first and say "+8"; you are always drawn.
struct SeatGroups: Hashable {
    var ahead = 0, you = 0, spare = 0, aheadOut = 0, youOut = 0
    var moreAhead = 0, moreSpare = 0, moreOut = 0

    var count: Int {
        ahead + you + spare + aheadOut + youOut + (moreAhead > 0 ? 1 : 0) + (moreSpare > 0 ? 1 : 0) + (moreOut > 0 ? 1 : 0)
    }

    init(open: Int, ahead people: Int, party: Int, most: Int) {
        let seats = max(0, open)
        ahead = min(people, seats)
        you = min(party, seats - ahead)
        spare = seats - ahead - you
        aheadOut = people - ahead
        youOut = party - you
        while count > most {
            let sizes = [ahead, spare, aheadOut], cutSoFar = [moreAhead, moreSpare, moreOut]
            let k = sizes.firstIndex(of: sizes.max() ?? 0) ?? 0
            let cut = cutSoFar[k] > 0 ? 1 : 2 // the first "+N" takes a place itself
            if sizes[k] <= 1 || sizes[k] - cut < 1 { break }
            switch k {
            case 0: ahead -= cut; moreAhead += cut
            case 1: spare -= cut; moreSpare += cut
            default: aheadOut -= cut; moreOut += cut
            }
        }
    }
}

// MARK: - Colours

/// The seat line's colours on one kind of surface: the black board (always dark) here, the app's cards in Seen.swift.
struct SeatInk {
    let ahead: Color
    let you: Color
    let spare: Color
    let dim: Color
    let ink: Color
    let none: Color
    let ok: Color
    let mid: Color
    let bad: Color

    func tone(_ t: SeatTone) -> Color {
        switch t {
        case .ok: return ok
        case .mid: return mid
        case .bad: return bad
        case .plain: return ink
        }
    }

    static func rgb(_ v: UInt32) -> Color {
        Color(red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
    }

    static let board = SeatInk(ahead: rgb(0x878B95), you: rgb(0x7F9CF7), spare: rgb(0x7C808A), dim: rgb(0xA3A7B0),
                               ink: rgb(0xF2F3F5), none: Color.white.opacity(0.09),
                               ok: rgb(0x6FD39A), mid: rgb(0xF2B85C), bad: rgb(0xFF8A80))
}

// MARK: - The drawing

/// One seat from the front, on a 22 × 24 grid: the back (a rounded square) and the arms around it.
struct SeatShape: Shape {
    var filled = false
    /// Someone without a seat.
    var dashed = false
    var line: CGFloat = 1.7

    func path(in r: CGRect) -> Path {
        let s = min(r.width / 22, r.height / 24)
        guard s > 0 else { return Path() }
        let ox = r.midX - 11 * s, oy = r.maxY - 24 * s
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
        let dash: [CGFloat] = dashed ? [3.2 * s, 2.2 * s] : []
        let half = line / 2
        var out = Path()
        if filled {
            // One solid shape as big as the outline's outer edge (a fill plus an outline over it can cancel each other
            // out where they overlap).
            out.addPath(Path(roundedRect: CGRect(x: ox + (5 - half) * s, y: oy + (1.2 - half) * s, width: (12 + line) * s,
                                                 height: (13.6 + line) * s), cornerRadius: (3.4 + half) * s))
        } else {
            let back = Path(roundedRect: CGRect(x: ox + 5 * s, y: oy + 1.2 * s, width: 12 * s, height: 13.6 * s), cornerRadius: 3.4 * s)
            out.addPath(back.strokedPath(StrokeStyle(lineWidth: line * s, dash: dash)))
        }
        var arms = Path()
        arms.move(to: p(1.5, 9.5))
        arms.addLine(to: p(1.5, 16.8))
        arms.addArc(tangent1End: p(1.5, 21.8), tangent2End: p(6.5, 21.8), radius: 5 * s)
        arms.addLine(to: p(15.5, 21.8))
        arms.addArc(tangent1End: p(20.5, 21.8), tangent2End: p(20.5, 16.8), radius: 5 * s)
        arms.addLine(to: p(20.5, 9.5))
        out.addPath(arms.strokedPath(StrokeStyle(lineWidth: 2.5 * s, lineCap: .round, dash: dash)))
        return out
    }
}

/// How much of a seat's place a piece of the row takes: 1 a seat, 0 one that has folded away, below zero something with
/// its own width ("+8", the red line).
private struct SeatWeight: LayoutValueKey { static let defaultValue: CGFloat = -1 }

/// Seats side by side, each up to `widest` and narrower when the row has more of them than fit.
private struct SeatLayout: Layout {
    var gap: CGFloat
    var widest: CGFloat
    var height: CGFloat

    private func parts(_ subviews: Subviews) -> (own: CGFloat, seats: CGFloat, gaps: CGFloat) {
        var own: CGFloat = 0, seats: CGFloat = 0, places: CGFloat = 0
        for v in subviews {
            let w = v[SeatWeight.self]
            if w < 0 { own += v.sizeThatFits(ProposedViewSize(width: nil, height: height)).width; places += 1 } else { seats += w; places += w }
        }
        return (own, seats, max(0, places - 1) * gap)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let p = parts(subviews)
        let ideal = p.own + p.gaps + p.seats * widest
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? ideal
        return CGSize(width: min(width, ideal), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let p = parts(subviews)
        let each = p.seats > 0 ? min(widest, max(0, (bounds.width - p.own - p.gaps) / p.seats)) : 0
        var x = bounds.minX
        for v in subviews {
            let w = v[SeatWeight.self]
            if w < 0 {
                let size = v.sizeThatFits(ProposedViewSize(width: nil, height: height))
                v.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: size.width, height: height))
                x += size.width + gap
            } else {
                v.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading, proposal: ProposedViewSize(width: each * w, height: height))
                x += (each + gap) * w
            }
        }
    }
}

/// The rows already filled in once since the app opened (flight + when it was seen): each plays its little arrival once.
enum SeatPlays { static var done: Set<String> = [] }

/// The row of seats. With `play`, its first time on screen it fills seat by seat; when fewer people are ahead of you
/// than last time, it starts as it was and slides: the ones who left fold away and you move forward.
struct SeatRow: View {
    let seats: SeatNumbers
    let ink: SeatInk
    /// The small row at the end of a line.
    var mini = false
    /// You got on: your seat in green.
    var on = false
    var most: Int? = nil
    /// Set by the app only: widgets, the Lock Screen and the watch show the row as it is.
    var play: String? = nil
    /// Called as the filling reaches you (one light tick).
    var tick: (() -> Void)? = nil

    @State private var shown: Bool
    @State private var gone: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    init(seats: SeatNumbers, ink: SeatInk, mini: Bool = false, on: Bool = false, most: Int? = nil, play: String? = nil,
         tick: (() -> Void)? = nil) {
        self.seats = seats
        self.ink = ink
        self.mini = mini
        self.on = on
        self.most = most
        self.play = play
        self.tick = tick
        let fresh = play.map { !SeatPlays.done.contains($0) } ?? false
        _shown = State(initialValue: !fresh)
        _gone = State(initialValue: !fresh)
    }

    private enum Kind { case left, ahead, you, spare, out, youOut, more(Int), door }
    private struct Item: Identifiable { let id: Int; let kind: Kind }

    private var groups: SeatGroups {
        let a = seats.ahead ?? 0
        return SeatGroups(open: on ? max(seats.open, a + seats.party) : seats.open, ahead: a, party: seats.party, most: most ?? (mini ? 12 : 14))
    }

    /// How many people have left the list since your last look (at most 4 are drawn leaving).
    private var leavers: Int {
        guard play != nil, !on, let was = seats.was, let a = seats.ahead else { return 0 }
        return min(4, max(0, was.ahead - a))
    }

    private func items(_ g: SeatGroups) -> [Item] {
        var kinds: [Kind] = Array(repeating: .left, count: leavers)
        if g.moreAhead > 0 { kinds.append(.more(g.moreAhead)) }
        kinds += Array(repeating: .ahead, count: g.ahead)
        kinds += Array(repeating: .you, count: g.you)
        kinds += Array(repeating: .spare, count: g.spare)
        if g.moreSpare > 0 { kinds.append(.more(g.moreSpare)) }
        if g.aheadOut > 0 || g.youOut > 0 { kinds.append(.door) }
        if g.moreOut > 0 { kinds.append(.more(g.moreOut)) }
        kinds += Array(repeating: .out, count: g.aheadOut)
        kinds += Array(repeating: .youOut, count: g.youOut)
        return kinds.enumerated().map { Item(id: $0.offset, kind: $0.element) }
    }

    var body: some View {
        let g = groups
        let moved = leavers > 0
        SeatLayout(gap: mini ? 2 : g.count > 13 ? 3.5 : 5, widest: mini ? 11 : 24, height: mini ? 14 : 26) {
            ForEach(items(g)) { it in
                piece(it.kind)
                    // Filling in: each seat rises into place a moment after the one before it.
                    .scaleEffect(shown || moved ? 1 : 0.8)
                    .offset(y: shown || moved ? 0 : 6)
                    .opacity(shown || moved ? 1 : 0)
                    .animation(still ? nil : Animation.timingCurve(0.2, 1.5, 0.4, 1, duration: 0.36).delay(0.25 + Double(it.id) * 0.045), value: shown)
                    .opacity(isLeft(it.kind) && gone ? 0 : 1)
                    .layoutValue(key: SeatWeight.self, value: weight(it.kind))
            }
        }
        .frame(height: mini ? 14 : 26)
        .accessibilityHidden(true)
        .onAppear { start(g, moved: moved) }
    }

    private func isLeft(_ k: Kind) -> Bool { if case .left = k { return true } else { return false } }

    private func weight(_ k: Kind) -> CGFloat {
        switch k {
        case .more, .door: return -1
        case .left: return gone ? 0 : 1
        default: return 1
        }
    }

    @ViewBuilder private func piece(_ k: Kind) -> some View {
        switch k {
        case .more(let n):
            Text("+\(n)").font(.system(size: mini ? 11 : 13, weight: .semibold)).monospacedDigit().foregroundStyle(ink.dim).fixedSize()
        case .door:
            RoundedRectangle(cornerRadius: 1).fill(ink.bad).frame(width: 2).padding(.horizontal, mini ? 1 : 2)
        case .left, .ahead:
            SeatShape(filled: true, line: mini ? 2 : 1.7).fill(ink.ahead)
        case .you:
            SeatShape(filled: true, line: mini ? 2 : 1.7).fill(on ? ink.ok : ink.you)
        case .spare:
            SeatShape(line: mini ? 2 : 1.7).fill(ink.spare)
        case .out, .youOut:
            SeatShape(dashed: true, line: mini ? 2 : 1.7).fill(ink.bad)
        }
    }

    private func start(_ g: SeatGroups, moved: Bool) {
        guard let play, !(shown && gone) else { return }
        // Another copy of this row played it already, or Reduce Motion: straight to how it ends.
        guard !SeatPlays.done.contains(play), !still else {
            SeatPlays.done.insert(play)
            var t = Transaction(animation: nil)
            t.disablesAnimations = true
            withTransaction(t) { shown = true; gone = true }
            return
        }
        SeatPlays.done.insert(play)
        if moved {
            shown = true
            withAnimation(.timingCurve(0.3, 0.7, 0.2, 1, duration: 0.9).delay(0.7)) { gone = true }
            return
        }
        gone = true
        shown = true
        if seats.party > 0, let tick {
            let wait = 0.25 + Double(g.ahead + (g.moreAhead > 0 ? 1 : 0)) * 0.045
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { tick() }
        }
    }
}

/// A countdown that ticks by itself in widgets and on the Lock Screen, written like the rest of Waypoint: "2h 1m".
enum Ticking {
    static func left(_ d: Date) -> Text {
        Text(.dateRange(endingAt: d), format: .components(style: .narrow, fields: [.day, .hour, .minute]))
    }
}

/// Diagonal bands: how every guess is filled.
struct Stripes: Shape {
    var band: CGFloat = 2

    func path(in r: CGRect) -> Path {
        let w = band * 1.4142, step = w * 2
        var out = Path()
        var x = r.minX - r.height
        while x < r.maxX {
            out.move(to: CGPoint(x: x, y: r.maxY))
            out.addLine(to: CGPoint(x: x + r.height, y: r.minY))
            out.addLine(to: CGPoint(x: x + r.height + w, y: r.minY))
            out.addLine(to: CGPoint(x: x + w, y: r.maxY))
            out.closeSubpath()
            x += step
        }
        return out
    }
}

/// Waypoint's guess as bars.
struct EstBars: View {
    let guess: SeatGuess
    let ink: SeatInk
    var size = CGSize(width: 24, height: 9)
    /// The large ones on a board or the flight screen.
    static let big = CGSize(width: 56, height: 14)

    var body: some View {
        HStack(spacing: size.height > 10 ? 4 : 3) {
            ForEach(0..<3, id: \.self) { k in
                bar(filled: k < guess.bars).frame(width: size.width, height: size.height)
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func bar(filled: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: size.height > 10 ? 4 : 3, style: .continuous)
        let color = ink.tone(guess.tone)
        if filled {
            Stripes(band: size.height > 10 ? 3 : 2).fill(color)
                .clipShape(shape)
                .overlay(shape.strokeBorder(color, lineWidth: 1.4))
        } else {
            shape.fill(ink.none)
        }
    }
}

/// Words side by side that go on to a new line when they don't fit (never cut with "…").
struct WrapRow: Layout {
    var spacing: CGFloat = 14
    var line: CGFloat = 4

    private struct Line { let range: Range<Int>; let size: CGSize }

    private func rows(_ width: CGFloat, _ subviews: Subviews) -> [Line] {
        var out: [Line] = []
        var start = 0, w: CGFloat = 0, h: CGFloat = 0
        for (i, v) in subviews.enumerated() {
            let s = v.sizeThatFits(.unspecified)
            if i > start, w + spacing + s.width > width + 0.5 {
                out.append(Line(range: start..<i, size: CGSize(width: w, height: h)))
                start = i; w = 0; h = 0
            }
            w += (i > start ? spacing : 0) + s.width
            h = max(h, s.height)
        }
        if start < subviews.count { out.append(Line(range: start..<subviews.count, size: CGSize(width: w, height: h))) }
        return out
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let r = rows(proposal.width ?? .infinity, subviews)
        let height = r.reduce(CGFloat(0)) { $0 + $1.size.height } + line * CGFloat(max(0, r.count - 1))
        return CGSize(width: r.map { $0.size.width }.max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for r in rows(bounds.width, subviews) {
            var x = bounds.minX
            for i in r.range {
                let s = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y + (r.size.height - s.height) / 2), anchor: .topLeading, proposal: ProposedViewSize(s))
                x += s.width + spacing
            }
            y += r.size.height + line
        }
    }
}

/// The seat line: the row, what each colour means, and the answer. Without numbers, Waypoint's guess in stripes.
struct SeatLine: View {
    /// How old the numbers are: "4 min ago" (redrawn by itself), "at 5:12 PM" (the Lock Screen), or nothing.
    enum Stamp { case ago, clock, none }

    let seats: SeatNumbers?
    let guess: SeatGuess
    let ink: SeatInk
    /// Without the answer in words (Home's board): its big line already says "Good chance" or "Heavy".
    var plain = false
    /// You got on: your seat in green.
    var got = false
    /// How many you are, for that seat when there are no numbers.
    var party = 1
    var depAbs: Double? = nil
    var stamp: Stamp = .ago
    /// Places in the row (fewer on the watch).
    var most: Int? = nil
    /// The flight ("DL1234|2026-12-23|ATL"): the row plays its arrival once per flight and look.
    var play: String? = nil
    var tick: (() -> Void)? = nil
    /// The words follow the iPhone's text size; the drawing doesn't.
    @ScaledMetric(relativeTo: .subheadline) private var keySize: CGFloat = 14
    @ScaledMetric(relativeTo: .title3) private var answerSize: CGFloat = 20
    @ScaledMetric(relativeTo: .subheadline) private var plainSize: CGFloat = 15

    var body: some View {
        Group {
            if stamp == .ago, !got, seats != nil {
                TimelineView(.periodic(from: .now, by: 30)) { ctx in content(ctx.date) }
            } else {
                content(Date())
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spoken(seats, guess: guess, got: got))
    }

    static func spoken(_ seats: SeatNumbers?, guess: SeatGuess, got: Bool, now: Date = Date()) -> String {
        if got { return "You got on" }
        return seats?.spoken(now: now) ?? "Standby estimate \(guess.rawValue)"
    }

    @ViewBuilder private func content(_ now: Date) -> some View {
        if got {
            VStack(alignment: .leading, spacing: 12) {
                SeatRow(seats: .got(seats, party: party), ink: ink, on: true, most: most, play: play.map { "\($0)|on" }, tick: tick)
                answer(.ok, "You got on", nil)
            }
            .id("on")
        } else if let n = seats {
            let old = stamp == .none ? 0 : n.age(depAbs: depAbs, now: now)
            VStack(alignment: .leading, spacing: 0) {
                SeatRow(seats: n, ink: ink, most: most, play: play.map { "\($0)|\(Int(n.at))" }, tick: tick)
                    .id(play == nil ? 0 : n.at)
                    .opacity(old == 2 ? 0.42 : old == 1 ? 0.72 : 1)
                WrapRow(spacing: 14, line: 4) {
                    if let a = n.ahead { key(ink.ahead, filled: true, "\(a) \(n.mine ? "ahead" : "on standby")") }
                    if n.party > 0 { key(ink.you, filled: true, n.party == 1 ? "You" : "\(n.party) of you") }
                    if n.ahead != nil {
                        if n.without > 0 { key(ink.bad, filled: false, dashed: true, "\(n.without) without a seat") }
                        else { key(ink.spare, filled: false, "\(n.spare) spare") }
                    }
                    if let s = stampText(n, now) { Text(s).font(.system(size: keySize)).foregroundStyle(ink.dim) }
                }
                .monospacedDigit()
                .padding(.top, 10)
                if !plain {
                    answer(n.chance.tone, n.chance.word, n.answer).opacity(old == 2 ? 0.72 : 1).padding(.top, 12)
                } else if n.ahead == nil || n.open < 0 {
                    // Only open seats (or an overbooked flight): the drawing alone doesn't say it all.
                    Text(n.answer).font(.system(size: plainSize, weight: .medium)).monospacedDigit().foregroundStyle(ink.dim)
                        .fixedSize(horizontal: false, vertical: true).opacity(old == 2 ? 0.72 : 1).padding(.top, 10)
                }
            }
        } else if plain {
            WrapRow(spacing: 14, line: 6) {
                EstBars(guess: guess, ink: ink, size: EstBars.big)
                Text("Waypoint's guess").font(.system(size: plainSize, weight: .medium)).foregroundStyle(ink.dim)
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                EstBars(guess: guess, ink: ink, size: EstBars.big)
                answer(guess.tone, guess.rawValue, "Waypoint's guess")
            }
        }
    }

    private func stampText(_ n: SeatNumbers, _ now: Date) -> String? {
        switch stamp {
        case .none: return nil
        case .ago: return n.mine ? Clock.ago(n.at, now: now) : "shared \(Clock.ago(n.at, now: now))"
        case .clock: return n.mine ? "at \(Clock.at(n.at))" : "shared at \(Clock.at(n.at))"
        }
    }

    private func key(_ c: Color, filled: Bool, dashed: Bool = false, _ words: String) -> some View {
        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(c, style: StrokeStyle(lineWidth: 1.6, dash: dashed ? [2.4, 1.8] : []))
                .background(filled ? c : .clear, in: .rect(cornerRadius: 3, style: .continuous))
                .frame(width: 10, height: 10)
            Text(words).font(.system(size: keySize)).foregroundStyle(ink.dim).fixedSize()
        }
    }

    private func answer(_ tone: SeatTone, _ word: String, _ rest: String?) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                answerWord(tone, word)
                if let rest { Text(rest).font(.system(size: answerSize, weight: .medium)).foregroundStyle(ink.ink) }
            }
            .lineLimit(1)
            VStack(alignment: .leading, spacing: 2) {
                answerWord(tone, word)
                if let rest { Text(rest).font(.system(size: answerSize, weight: .medium)).foregroundStyle(ink.ink) }
            }
        }
        .monospacedDigit()
    }

    private func answerWord(_ tone: SeatTone, _ word: String) -> some View {
        HStack(alignment: .center, spacing: 8) {
            if tone != .plain { Circle().fill(ink.tone(tone)).frame(width: 10, height: 10) }
            Text(word).font(.system(size: answerSize, weight: .semibold)).foregroundStyle(ink.tone(tone))
        }
    }
}

/// The same at the end of a row (Home's options): a small row of seats, "6 to spare", "4 min ago"; or the guess.
struct SeatMini: View {
    let seats: SeatNumbers?
    let guess: SeatGuess
    let ink: SeatInk
    var got = false
    var party = 1
    var depAbs: Double? = nil
    /// Places in the small row (fewer on narrow iPhones).
    var most = 12
    /// Shown under the row instead of "You got on" (the flight's status once it's on its way).
    var status: (text: String, color: Color)? = nil
    var now = Date()
    @ScaledMetric(relativeTo: .subheadline) private var wordSize: CGFloat = 15
    @ScaledMetric(relativeTo: .footnote) private var ageSize: CGFloat = 14

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if got {
                SeatRow(seats: .got(seats, party: party), ink: ink, mini: true, on: true, most: most)
                word(status?.text ?? "You got on", status?.color ?? ink.ok)
            } else if let n = seats {
                let old = n.age(depAbs: depAbs, now: now), c = n.chance
                SeatRow(seats: n, ink: ink, mini: true, most: most).opacity(old == 2 ? 0.42 : old == 1 ? 0.72 : 1)
                word(c.short, ink.tone(c.tone), dot: c.tone != .plain).opacity(old == 2 ? 0.72 : 1)
                Text(Clock.ago(n.at, now: now)).font(.system(size: ageSize)).foregroundStyle(ink.dim)
            } else {
                EstBars(guess: guess, ink: ink)
                word(guess.rawValue, ink.tone(guess.tone))
                Text("Estimate").font(.system(size: ageSize)).foregroundStyle(ink.dim)
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(got ? "You got on" : SeatLine.spoken(seats, guess: guess, got: false, now: now))
    }

    private func word(_ s: String, _ c: Color, dot: Bool = true) -> some View {
        HStack(spacing: 6) {
            if dot { Circle().fill(c).frame(width: 8, height: 8) }
            Text(s).font(.system(size: wordSize, weight: .semibold)).foregroundStyle(c)
        }
    }
}

/// The same as one small pill in a list (route results, the Departures board): "6 to spare · 4 min ago".
struct SeatPill: View {
    let seats: SeatNumbers
    let ink: SeatInk
    var depAbs: Double? = nil
    var time = true
    /// In the results, where it's the main thing on the line.
    var large = false
    @ScaledMetric(relativeTo: .footnote) private var base: CGFloat = 13.5

    var body: some View {
        let c = seats.chance, old = seats.age(depAbs: depAbs), size = large ? base + 1 : base
        HStack(spacing: 6) {
            if c.tone != .plain { Circle().fill(ink.tone(c.tone)).frame(width: 8, height: 8) }
            Text(c.short).font(.system(size: size, weight: .semibold)).foregroundStyle(ink.tone(c.tone)).opacity(old == 2 ? 0.72 : 1)
            if time { Text(Clock.ago(seats.at)).font(.system(size: size - 0.5, weight: .medium)).foregroundStyle(ink.dim) }
        }
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(seats.spoken())
    }
}
