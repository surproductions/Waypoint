import ActivityKit
import SwiftUI
import WidgetKit

@main
struct WaypointWidgets: WidgetBundle {
    var body: some Widget {
        FlightLiveActivity()
        NextFlightWidget()
        NextFlightControl()
        CheckLoadsControl()
    }
}

/// Control Center and the Action button: open the next flight, or check its loads (Dec 2026).
struct NextFlightControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.waypoint.standby.control.next") {
            ControlWidgetButton(action: OpenNextFlightIntent()) {
                Label("Next flight", systemImage: "airplane.departure")
            }
        }
        .displayName("Next flight")
        .description("Opens Waypoint on your next flight.")
    }
}

struct CheckLoadsControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.waypoint.standby.control.loads") {
            ControlWidgetButton(action: CheckLoadsIntent()) {
                Label("Check loads", systemImage: "person.2")
            }
        }
        .displayName("Check loads")
        .description("Opens your next flight and your employee travel site, with the flight number copied.")
    }
}

/// The flight on the Lock Screen, in the Dynamic Island and (the small layout) in the Apple Watch's
/// Smart Stack.
struct FlightLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FlightAttributes.self) { context in
            ActivityRoot(attrs: context.attributes, state: context.state, stale: context.isStale)
                .activityBackgroundTint(Color.black.opacity(0.7))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let s = context.state, a = context.attributes
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(a.dep).font(.title2.weight(.bold))
                        ActivityTime(best: s.depTime, sched: s.depSched, late: s.isLate, dim: .secondary)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(a.arr).font(.title2.weight(.bold))
                        ActivityTime(best: s.arrTime, sched: s.arrSched, late: s.arrLate, dim: .secondary)
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 1) {
                        Text(a.flight).font(.headline)
                        Text(s.statusText).font(.caption.weight(.semibold)).foregroundStyle(activityTone(s))
                        ActivityCountdown(state: s).font(.caption2).foregroundStyle(.secondary)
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
                            ActivitySeats(state: s, tall: false)
                        }
                        .padding(.top, 4)
                    } else {
                        VStack(spacing: 6) {
                            ActivityBar(state: s)
                            ActivityFacts(state: s).font(.caption.weight(.semibold))
                            if let extra = s.extraLine ?? s.aircraft {
                                Text(extra).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
            } compactLeading: {
                HStack(spacing: 4) {
                    Image(systemName: "airplane").foregroundStyle(activityTone(s))
                    Text(a.flight).font(.caption.weight(.bold))
                }
            } compactTrailing: {
                Text(compactRight(s)).font(.caption.weight(.semibold)).foregroundStyle(activityTone(s))
            } minimal: {
                Image(systemName: "airplane").foregroundStyle(activityTone(s))
            }
            .keylineTint(activityTone(s))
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

/// Lock Screen on the iPhone, the small layout on the watch.
private struct ActivityRoot: View {
    @Environment(\.activityFamily) private var family
    let attrs: FlightAttributes
    let state: FlightAttributes.ContentState
    var stale = false

    var body: some View {
        if family == .small {
            ActivitySmall(attrs: attrs, state: state)
        } else {
            LockScreenCard(attrs: attrs, state: state, stale: stale)
        }
    }
}
