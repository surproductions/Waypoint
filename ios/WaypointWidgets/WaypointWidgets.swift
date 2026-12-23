import ActivityKit
import SwiftUI
import WidgetKit

@main
struct WaypointWidgets: WidgetBundle {
    var body: some Widget {
        FlightLiveActivity()
        NextFlightWidget()
    }
}

/// The flight on the Lock Screen, in the Dynamic Island and (the small layout) in the Apple Watch's
/// Smart Stack.
struct FlightLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FlightAttributes.self) { context in
            ActivityRoot(attrs: context.attributes, state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.7))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let s = context.state, a = context.attributes
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(a.dep).font(.title2.weight(.bold))
                        TimeText(best: s.depTime, sched: s.depSched, late: s.isLate, dim: .secondary)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(a.arr).font(.title2.weight(.bold))
                        TimeText(best: s.arrTime, sched: s.arrSched, late: s.arrLate, dim: .secondary)
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 1) {
                        Text(a.flight).font(.headline)
                        Text(s.statusText).font(.caption.weight(.semibold)).foregroundStyle(tone(s))
                        Countdown(state: s).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if s.waiting {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text(s.depGate.map { "Gate \($0)" } ?? "Gate not shown yet")
                                Spacer(minLength: 6)
                                if s.boardingStage == "soon", let b = s.boardTime { Text("Boards \(b)") }
                                else if let d = s.doorsDate, s.boardingStage == "boarding" { Text("Doors close \(Clock.at(d.timeIntervalSince1970 * 1000))") }
                            }
                            .font(.subheadline.weight(.semibold)).lineLimit(1)
                            SeatStrip(state: s, tall: false)
                        }
                        .padding(.top, 4)
                    } else {
                        VStack(spacing: 6) {
                            Progress(state: s)
                            Facts(state: s).font(.caption.weight(.semibold))
                            if let extra = s.extraLine ?? s.aircraft {
                                Text(extra).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
            } compactLeading: {
                HStack(spacing: 4) {
                    Image(systemName: "airplane").foregroundStyle(tone(s))
                    Text(a.flight).font(.caption.weight(.bold))
                }
            } compactTrailing: {
                Text(compactRight(s)).font(.caption.weight(.semibold)).foregroundStyle(tone(s))
            } minimal: {
                Image(systemName: "airplane").foregroundStyle(tone(s))
            }
            .keylineTint(tone(s))
        }
        .supplementalActivityFamilies([.small])
    }

    private func compactRight(_ s: FlightAttributes.ContentState) -> String {
        if s.isBad { return "Cancelled" }
        if s.inAir || s.phase == "landed" { return Clock.short(s.arrTime) }
        if let g = s.depGate { return g }
        if s.boardingStage == "soon", let b = s.boardTime { return Clock.short(b) }
        return Clock.short(s.depTime)
    }
}

/// The board's own status colours (SeatInk.board), so the Lock Screen reads like the app.
private func tone(_ s: FlightAttributes.ContentState) -> Color {
    let ink = SeatInk.board
    if s.isBad { return ink.bad }
    if s.phase == "landed" { return ink.ok }
    if s.isLate { return ink.mid }
    if s.inAir { return NextFlightFace.sky }
    return ink.ok
}

/// Lock Screen on the iPhone, the small layout on the watch.
private struct ActivityRoot: View {
    @Environment(\.activityFamily) private var family
    let attrs: FlightAttributes
    let state: FlightAttributes.ContentState

    var body: some View {
        if family == .small {
            SmallView(attrs: attrs, state: state)
        } else {
            LockScreenView(attrs: attrs, state: state)
        }
    }
}

private struct LockScreenView: View {
    let attrs: FlightAttributes
    let state: FlightAttributes.ContentState

    var body: some View {
        Group {
            if state.waiting { waiting } else { flying }
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .foregroundStyle(.white)
    }

    /// Before take-off (Dec 2026): when it boards, the gate, and the same row of seats as in the app. Four lines, so it
    /// stays inside the 160 points iPhone allows.
    private var waiting: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text("\(attrs.flight), \(attrs.dep) to \(attrs.arr)")
                Spacer(minLength: 6)
                Text("\(state.depTime), \(lowered(state.statusText))").foregroundStyle(tone(state))
            }
            .font(.system(size: 14, weight: .semibold)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.75)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Countdown(state: state)
                Spacer(minLength: 6)
                if let g = state.depGate { Text("Gate \(g)").lineLimit(1).fixedSize() }
            }
            .font(.system(size: 20, weight: .semibold))
            SeatStrip(state: state, tall: true)
        }
    }

    private func lowered(_ s: String) -> String { s.prefix(1).lowercased() + s.dropFirst() }

    private var flying: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "airplane").font(.subheadline.weight(.bold))
                Text(attrs.flight).font(.headline)
                if let plane = state.aircraft {
                    Text(plane).font(.caption).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                }
                Spacer(minLength: 6)
                Text(state.statusText)
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(tone(state).opacity(0.25), in: .capsule)
                    .foregroundStyle(tone(state))
                    .lineLimit(1)
            }
            HStack(spacing: 10) {
                Text(attrs.dep).font(.system(size: 28, weight: .bold, design: .rounded))
                Progress(state: state)
                Text(attrs.arr).font(.system(size: 28, weight: .bold, design: .rounded))
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                TimeText(best: state.depTime, sched: state.depSched, late: state.isLate, dim: .white.opacity(0.9))
                Spacer(minLength: 4)
                Countdown(state: state).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
                Spacer(minLength: 4)
                TimeText(best: state.arrTime, sched: state.arrSched, late: state.arrLate, dim: .white.opacity(0.9))
            }
            Facts(state: state).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
            if let extra = state.extraLine {
                Text(extra).font(.caption2).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
            }
        }
    }
}

/// The seat line in two short rows: the seats, then the answer and when they were seen. Without numbers, Waypoint's
/// guess in stripes. What's shown here doesn't redraw by itself, so it says when ("at 5:12 PM"), never "4 min ago".
private struct SeatStrip: View {
    let state: FlightAttributes.ContentState
    let tall: Bool

    var body: some View {
        let ink = SeatInk.board
        VStack(alignment: .leading, spacing: tall ? 7 : 5) {
            if state.got == true {
                SeatRow(seats: .got(state.seats, party: 1), ink: ink, mini: !tall, on: true)
                line(ink.ok, "You got on", nil, nil)
            } else if let n = state.seats {
                let old = n.age(depAbs: state.depAbs), c = n.chance
                SeatRow(seats: n, ink: ink, mini: !tall).opacity(old == 2 ? 0.45 : old == 1 ? 0.72 : 1)
                line(ink.tone(c.tone), c.word, n.answer, "at \(Clock.at(n.at))")
            } else {
                let g = SeatGuess(word: state.standby)
                EstBars(guess: g, ink: ink, size: tall ? CGSize(width: 48, height: 12) : CGSize(width: 24, height: 9))
                line(ink.tone(g.tone), g.rawValue, "Waypoint's guess", nil)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SeatLine.spoken(state.seats, guess: SeatGuess(word: state.standby), got: state.got == true))
    }

    private func line(_ color: Color, _ word: String, _ rest: String?, _ at: String?) -> some View {
        HStack(spacing: 7) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(word).fontWeight(.semibold).foregroundStyle(color)
            if let rest { Text(rest) }
            Spacer(minLength: 4)
            if let at { Text(at).foregroundStyle(SeatInk.board.dim) }
        }
        .font(.system(size: tall ? 15 : 14)).monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.75)
    }
}

/// Apple Watch Smart Stack: the essentials only.
private struct SmallView: View {
    let attrs: FlightAttributes
    let state: FlightAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(attrs.flight).font(.caption.weight(.bold))
                Spacer(minLength: 4)
                // Nothing wrong with the flight: whether you'd get on says more than "On time".
                if state.waiting, !state.isLate, let c = state.seats?.chance, state.got != true {
                    Text(c.short).font(.caption2.weight(.bold)).foregroundStyle(SeatInk.board.tone(c.tone)).lineLimit(1)
                } else {
                    Text(state.statusText).font(.caption2.weight(.bold)).foregroundStyle(tone(state)).lineLimit(1)
                }
            }
            HStack(spacing: 6) {
                Text(attrs.dep).font(.headline)
                Progress(state: state)
                Text(attrs.arr).font(.headline)
            }
            HStack(spacing: 4) {
                Text(Clock.short(state.depTime)).foregroundStyle(state.isLate ? .orange : .primary)
                Spacer(minLength: 2)
                if let g = state.depGate, !state.inAir, !state.done { Text("Gate \(g)") }
                else if let b = state.boardTime, state.boardingStage == "soon" { Text("Boards \(Clock.short(b))") }
                else if let b = state.baggage { Text("Belt \(b)") }
                Spacer(minLength: 2)
                Text(Clock.short(state.arrTime)).foregroundStyle(state.arrLate ? .orange : .primary)
            }
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }
}

/// The live time, with the scheduled one crossed out beside it when they differ.
private struct TimeText: View {
    let best: String
    let sched: String?
    let late: Bool
    let dim: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(best).font(.subheadline.weight(.semibold)).foregroundStyle(late ? Color.orange : dim)
            if let sched, sched != best {
                Text(sched).font(.caption2).strikethrough().foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
    }
}

/// "Boards in 1h 5m" before departure, "Lands in 2h 1m" in the air; counts down by itself (Ticking).
private struct Countdown: View {
    let state: FlightAttributes.ContentState

    var body: some View {
        Group {
            if state.done {
                EmptyView()
            } else if state.boardingStage == "soon", let b = state.boardDate {
                Text("Boards in \(Ticking.left(b))")
            } else if state.boardingStage == "boarding", let c = state.doorsDate {
                Text("Doors close in \(Ticking.left(c))")
            } else if state.boardingStage == "closing", let d = state.depDate {
                Text("Doors closing, leaves in \(Ticking.left(d))")
            } else if state.inAir, let a = state.arrDate, a > Date() {
                Text("Lands in \(Ticking.left(a))")
            } else if !state.inAir, let d = state.depDate, d > Date() {
                Text("Leaves in \(Ticking.left(d))")
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        // Even-width digits, so the Lock Screen countdown doesn't wobble as it ticks.
        .monospacedDigit()
    }
}

/// Terminal and gate on the left (height and speed in the air); arrival terminal, gate and belt on the right.
private struct Facts: View {
    let state: FlightAttributes.ContentState

    var body: some View {
        HStack(spacing: 6) {
            if let l = state.leftFacts { Text(l) }
            Spacer(minLength: 4)
            if let r = state.rightFacts { Text(r) }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

/// Moves by itself between departure and arrival (no updates needed for the bar).
private struct Progress: View {
    let state: FlightAttributes.ContentState
    var body: some View {
        if state.phase == "landed" {
            ProgressView(value: 1).tint(.green)
        } else if let d = state.depDate, let a = state.arrDate, a > d, state.inAir || Date() >= d {
            ProgressView(timerInterval: d...a, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                .tint(tone(state))
        } else {
            ProgressView(value: 0).tint(tone(state))
        }
    }
}
