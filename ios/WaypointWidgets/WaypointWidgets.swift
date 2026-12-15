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
                .activityBackgroundTint(Color.black.opacity(0.55))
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
                    VStack(spacing: 6) {
                        Progress(state: s)
                        if Tiles.shows(s) { Tiles(state: s) } else { Facts(state: s).font(.caption.weight(.semibold)) }
                        if let extra = s.extraLine ?? s.aircraft {
                            Text(extra).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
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

private func tone(_ s: FlightAttributes.ContentState) -> Color {
    if s.isBad { return .red }
    if s.phase == "landed" { return .green }
    if s.isLate { return .orange }
    if s.inAir { return .cyan }
    return .green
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
            if Tiles.shows(state) {
                Tiles(state: state)
                if let r = state.rightFacts {
                    Text("Arrives \(r)").font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
            } else {
                Facts(state: state).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
            }
            if let extra = state.extraLine {
                Text(extra).font(.caption2).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .foregroundStyle(.white)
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
                Text(state.statusText).font(.caption2.weight(.bold)).foregroundStyle(tone(state)).lineLimit(1)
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

/// "Leaves in 2 hr" before departure, "Lands in 1 hr" in the air; counts down by itself.
private struct Countdown: View {
    let state: FlightAttributes.ContentState

    var body: some View {
        Group {
            if state.done {
                EmptyView()
            } else if state.boardingStage == "soon", let b = state.boardDate {
                Text("Boarding in \(b, style: .relative)")
            } else if state.boardingStage == "boarding", let c = state.doorsDate {
                Text("Boarding now · doors close in \(c, style: .relative)")
            } else if state.boardingStage == "closing", let d = state.depDate {
                Text("Doors closing · leaves in \(d, style: .relative)")
            } else if state.inAir, let a = state.arrDate, a > Date() {
                Text("Lands in \(a, style: .relative)")
            } else if !state.inAir, let d = state.depDate, d > Date() {
                Text("Leaves in \(d, style: .relative)")
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .multilineTextAlignment(.center)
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

/// Before take-off, the facts you look for at the airport, in boxes like the airline's own Live Activity:
/// boarding time (an estimate), gate, and Waypoint's standby estimate (or the terminal).
private struct Tiles: View {
    let state: FlightAttributes.ContentState

    static func shows(_ s: FlightAttributes.ContentState) -> Bool {
        !s.inAir && !s.done && (s.boardTime != nil || s.depGate != nil)
    }

    var body: some View {
        HStack(spacing: 6) {
            tile(state.boardingStage == "soon" || state.boardingStage == nil ? "BOARDS ~" : "BOARDING",
                 state.boardingStage == "soon" || state.boardingStage == nil ? (state.boardTime.map { Clock.short($0) } ?? "—") : "Now",
                 highlight: state.boardingStage == "boarding")
            tile("GATE", state.depGate ?? "TBD", highlight: state.depGate != nil)
            if let sb = state.standby {
                tile("STANDBY", sb, color: sb == "Light" ? Color.green : sb == "Heavy" ? Color.red : Color.orange)
            } else if let t = state.depTerminal {
                tile("TERMINAL", t)
            } else if let d = state.doorsDate {
                tile("DOORS", d.formatted(date: .omitted, time: .shortened))
            }
        }
    }

    private func tile(_ label: String, _ value: String, highlight: Bool = false, color: Color? = nil) -> some View {
        VStack(spacing: 1) {
            Text(label).font(.system(size: 9, weight: .bold)).tracking(0.5).opacity(0.65)
            Text(value).font(.system(size: 17, weight: .bold, design: .rounded))
                .foregroundStyle(color ?? (highlight ? Color.cyan : Color.white))
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(.white.opacity(0.12), in: .rect(cornerRadius: 10))
    }
}
