import ActivityKit
import SwiftUI
import WidgetKit

@main
struct WaypointWidgets: WidgetBundle {
    var body: some Widget {
        FlightLiveActivity()
    }
}

/// The flight on the Lock Screen and in the Dynamic Island.
struct FlightLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FlightAttributes.self) { context in
            LockScreenView(attrs: context.attributes, state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let s = context.state, a = context.attributes
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.dep).font(.title2.weight(.bold))
                        Text(s.depTime).font(.subheadline).foregroundStyle(s.isLate ? .orange : .secondary)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(a.arr).font(.title2.weight(.bold))
                        Text(s.arrTime).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(a.flight).font(.headline)
                        Text(s.statusText).font(.caption.weight(.semibold)).foregroundStyle(tone(s))
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        Progress(state: s)
                        HStack {
                            if let g = s.depGate { Label("Gate \(g)", systemImage: "door.left.hand.open") }
                            Spacer()
                            if let b = s.baggage { Label("Belt \(b)", systemImage: "suitcase.rolling") }
                            else if let g = s.arrGate { Label("Arrives gate \(g)", systemImage: "airplane.arrival") }
                        }
                        .font(.caption.weight(.semibold))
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
    }

    private func compactRight(_ s: FlightAttributes.ContentState) -> String {
        if s.isBad { return "Cancelled" }
        if s.inAir || s.phase == "landed" { return s.arrTime }
        if let g = s.depGate { return g }
        return s.depTime
    }
}

private func tone(_ s: FlightAttributes.ContentState) -> Color {
    if s.isBad { return .red }
    if s.phase == "landed" { return .green }
    if s.isLate { return .orange }
    if s.inAir { return .cyan }
    return .green
}

private struct LockScreenView: View {
    let attrs: FlightAttributes
    let state: FlightAttributes.ContentState

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Image(systemName: "airplane").font(.headline)
                Text(attrs.flight).font(.headline)
                Spacer()
                Text(state.statusText)
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(tone(state).opacity(0.25), in: .capsule)
                    .foregroundStyle(tone(state))
            }
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(attrs.dep).font(.system(size: 30, weight: .bold, design: .rounded))
                    Text(state.depTime).font(.subheadline.weight(.semibold)).foregroundStyle(state.isLate ? .orange : .white.opacity(0.8))
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {
                    Text(attrs.arr).font(.system(size: 30, weight: .bold, design: .rounded))
                    Text(state.arrTime).font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.8))
                }
            }
            Progress(state: state)
            HStack {
                if let g = state.depGate { Text("Gate \(g)") }
                Spacer()
                if let b = state.baggage { Text("Bags: belt \(b)") }
                else if let d = state.depDate, !state.inAir, state.phase != "landed", d > Date() {
                    Text("Leaves ") + Text(d, style: .relative)
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white.opacity(0.85))
        }
        .padding(16)
        .foregroundStyle(.white)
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
