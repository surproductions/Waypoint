import SwiftUI
import UIKit

/// Moving and removing trip options on Home (Dec 2026, the user asked for it):
/// - swipe a row to the left to show Remove (it still asks first), to the right to make a backup Plan A,
/// - press and hold a row, then drag it up or down to make it Plan A, B, C… (hold and let go = the option menu),
/// - in the whole-trip sheet, arrows on each plan move it up or down.

/// Which flights on which days. The same flight can be Plan A today and Plan C tomorrow (the overnight plan), so the
/// flight numbers alone don't tell two options apart.
enum OptionSig {
    static func of(_ o: TripOption) -> String { o.segments.map { "\($0.flight)@\($0.date)" }.joined(separator: ">") }
    /// Only the flights the app shows (Segment.complete), so an option with an odd flight in it can still be found to
    /// move or remove.
    static func of(raw o: [String: Any]) -> String {
        ((o["segments"] as? [Any]) ?? []).compactMap { $0 as? [String: Any] }
            .filter { s in ["flight", "dep", "arr", "date"].allSatisfy { !((s[$0] as? String) ?? "").isEmpty } }
            .map { "\($0["flight"] as? String ?? "")@\($0["date"] as? String ?? "")" }
            .joined(separator: ">")
    }
    /// A Routes result as it would be once added (Itin.homeSegments' date is each flight's departure date).
    static func of(_ it: Itin) -> String { it.legs.map { "\($0.flight)@\($0.depDate)" }.joined(separator: ">") }
}

extension TripOption {
    /// You marked one of its flights "Didn't get on".
    var missed: Bool { segments.contains { Marks.get($0) == "off" } }
}

extension Plan {
    /// The option you're on, as far as Home knows: the one marked Got on, else the first one you didn't mark "Didn't get on".
    var taken: TripOption? {
        options.first { $0.segments.contains { Marks.get($0) == "on" } } ?? options.first { !$0.missed }
    }

    /// A stable id per option (OptionSig, plus "#2"… for repeats), so a row keeps its identity when it moves.
    var optionIDs: [String] {
        var seen: [String: Int] = [:]
        return options.map { o in
            let s = OptionSig.of(o)
            let n = seen[s, default: 0]
            seen[s] = n + 1
            return n == 0 ? s : "\(s)#\(n)"
        }
    }
}

enum OptionOrder {
    /// Puts the trip's options in this order (OptionSig ids) in the synced Home list (raw JSON, other fields kept);
    /// options the app doesn't know stay, after these.
    static func reorder(_ key: String, _ ids: [String]) async throws {
        let sigs = ids.map { id in id.firstIndex(of: "#").map { String(id[..<$0]) } ?? id }
        try await SyncEdit.trip(key) { p in
            var rest = (p["options"] as? [[String: Any]]) ?? []
            var out: [[String: Any]] = []
            for s in sigs {
                if let i = rest.firstIndex(where: { OptionSig.of(raw: $0) == s }) { out.append(rest.remove(at: i)) }
            }
            p["options"] = out + rest
            return true
        }
    }

    /// Moves option `i` to place `j` (Plan A = 0).
    static func move(_ plan: Plan, from i: Int, to j: Int) async throws {
        var ids = plan.optionIDs
        guard ids.indices.contains(i) else { return }
        let id = ids.remove(at: i)
        ids.insert(id, at: max(0, min(j, ids.count)))
        try await reorder(plan.key, ids)
    }
}

/// A horizontal pan that only starts when the finger moves sideways, so the page still scrolls up and down.
struct SidewaysPan: UIGestureRecognizerRepresentable {
    let changed: (CGFloat) -> Void
    let ended: (CGFloat, CGFloat) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return true }
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y) * 1.3
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let g = UIPanGestureRecognizer()
        g.delegate = context.coordinator
        return g
    }

    func handleUIGestureRecognizerAction(_ g: UIPanGestureRecognizer, context: Context) {
        let x = g.translation(in: g.view).x
        switch g.state {
        case .changed: changed(x)
        case .ended, .cancelled, .failed: ended(x, g.velocity(in: g.view).x)
        default: break
        }
    }
}

/// Press and hold, then (optionally) drag. Reports the vertical distance moved since the hold began.
struct HoldDrag: UIGestureRecognizerRepresentable {
    let began: () -> Void
    let changed: (CGFloat) -> Void
    let ended: (CGFloat) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let g = UILongPressGestureRecognizer()
        g.minimumPressDuration = 0.4
        return g
    }

    func handleUIGestureRecognizerAction(_ g: UILongPressGestureRecognizer, context: Context) {
        let y = g.location(in: nil).y
        switch g.state {
        case .began:
            context.coordinator.startY = y
            began()
        case .changed: changed(y - context.coordinator.startY)
        case .ended, .cancelled, .failed: ended(y - context.coordinator.startY)
        default: break
        }
    }

    final class Start { var startY: CGFloat = 0 }
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Start { Start() }
}

/// One option row on Home: swipe left for Remove, swipe right to make it Plan A, hold and drag to reorder. The
/// parent owns the drag so the other rows can make room while one is carried.
struct MovableOptionRow<Content: View>: View {
    let index: Int
    let count: Int
    @Binding var openRow: Int?
    @Binding var drag: OptionDrag?
    @Binding var rowHeight: CGFloat
    /// A backup (not Plan A already): swiping right shows "Plan A".
    var canLead = false
    var onLead: () -> Void = {}
    let onTap: () -> Void
    let onMenu: () -> Void
    let onRemove: () -> Void
    let onDrop: (Int) -> Void
    @ViewBuilder let content: () -> Content

    @State private var dx: CGFloat = 0
    @State private var rest: CGFloat = 0 // where the row settled: 0, -reveal (Remove) or +reveal (Plan A)
    private let reveal: CGFloat = 92

    var body: some View {
        let carried = drag?.from == index
        content()
            .background(Theme.card)
            // The row's own shape moves with it, so the revealed button underneath gets the tap.
            .contentShape(.rect)
            .offset(x: dx)
            .onTapGesture {
                if openRow != nil { withAnimation(.wpSpring) { openRow = nil } } else { onTap() }
            }
            .gesture(SidewaysPan(changed: { x in
                guard drag == nil else { return }
                let v = rest + x
                dx = v > 0 && !canLead ? v / 4 : v // a little rubber band where there's nothing to show
            }, ended: { _, vx in
                guard drag == nil else { return }
                withAnimation(.wpSpring) {
                    if dx < -reveal * 2.2 || (vx < -900 && dx < -40) {
                        // A long, fast swipe left goes straight to "Are you sure?".
                        settle(0); openRow = nil
                        onRemove()
                    } else if canLead && (dx > reveal * 2.2 || (vx > 900 && dx > 40)) {
                        // A long, fast swipe right makes it Plan A at once (nothing is lost, so no question).
                        settle(0); openRow = nil
                        onLead()
                    } else if dx < -reveal / 2 {
                        settle(-reveal); openRow = index
                    } else if canLead && dx > reveal / 2 {
                        settle(reveal); openRow = index
                    } else {
                        settle(0); if openRow == index { openRow = nil }
                    }
                }
            }))
            .gesture(HoldDrag(began: {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                withAnimation(.wpSpring) { openRow = nil; settle(0); drag = OptionDrag(from: index, dy: 0) }
            }, changed: { dy in
                guard count > 1 else { return }
                let old = drag?.target(count: count, row: rowHeight)
                drag?.dy = dy
                if let new = drag?.target(count: count, row: rowHeight), new != old { UISelectionFeedbackGenerator().selectionChanged() }
            }, ended: { dy in
                guard let d = drag else { return }
                let to = d.target(count: count, row: rowHeight)
                if abs(dy) < 8 || to == index {
                    withAnimation(.wpSpring) { drag = nil }
                    if abs(dy) < 8 { onMenu() }
                } else {
                    withAnimation(.wpSpring) { drag?.dy = CGFloat(to - index) * rowHeight }
                    onDrop(to)
                }
            }))
            .background { underlay }
            .clipped()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in if index == 0, h > 20 { rowHeight = h } }
            .onChange(of: openRow) { _, v in if v != index, dx != 0 || rest != 0 { withAnimation(.wpSpring) { settle(0) } } }
            .offset(y: drag?.offset(for: index, count: count, row: rowHeight) ?? 0)
            .scaleEffect(carried ? 1.02 : 1)
            .shadow(color: .black.opacity(carried ? 0.18 : 0), radius: 12, y: 6)
            .zIndex(carried ? 1 : 0)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onTap() }
            .accessibilityAction(named: "More choices") { onMenu() }
            .accessibilityAction(named: "Remove") { onRemove() }
            .accessibilityAction(named: "Make Plan A") { if canLead { onLead() } }
    }

    /// The buttons under the row: blue Plan A on the left (backups only), red Remove on the right.
    private var underlay: some View {
        HStack(spacing: 0) {
            if canLead {
                Button { close(); onLead() } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "arrow.up.to.line").font(.wp(16, weight: .semibold))
                        Text("Plan A").font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(width: max(reveal, dx)).frame(maxHeight: .infinity)
                    .background(Color.accentColor)
                }
                .buttonStyle(.plain)
                .opacity(dx > 0 ? 1 : 0)
                .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            Button { close(); onRemove() } label: {
                VStack(spacing: 3) {
                    Image(systemName: "trash.fill").font(.wp(16, weight: .semibold))
                    Text("Remove").font(.caption.weight(.semibold))
                }
                .foregroundStyle(.white)
                .frame(width: max(reveal, -dx)).frame(maxHeight: .infinity)
                .background(Theme.bad)
            }
            .buttonStyle(.plain)
            .opacity(dx < 0 ? 1 : 0)
            .accessibilityHidden(true)
        }
    }

    private func settle(_ v: CGFloat) { dx = v; rest = v }
    private func close() { withAnimation(.wpSpring) { settle(0); openRow = nil } }
}

/// The row being carried and how far it has moved.
struct OptionDrag: Equatable {
    var from: Int
    var dy: CGFloat

    func target(count: Int, row: CGFloat) -> Int {
        max(0, min(count - 1, from + Int((dy / max(row, 1)).rounded())))
    }

    /// The carried row follows the finger; the rows it passes slide one place the other way.
    func offset(for i: Int, count: Int, row: CGFloat) -> CGFloat {
        if i == from { return dy }
        let t = target(count: count, row: row)
        if from < t, i > from, i <= t { return -row }
        if from > t, i < from, i >= t { return row }
        return 0
    }
}
