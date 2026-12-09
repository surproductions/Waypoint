import SwiftUI
import UIKit

/// Moving and removing trip options on Home (Dec 2026, the user asked for it):
/// - swipe a row to the left to show Remove (it still asks first),
/// - press and hold a row, then drag it up or down to make it Plan A, B, C… (hold and let go = the option menu),
/// - in the whole-trip sheet, arrows on each plan move it up or down.

enum OptionOrder {
    /// Moves the option with these flights to position `to` in the synced Home list (raw JSON, other fields kept).
    static func move(_ key: String, flights: [String], to j: Int) async throws {
        try await SyncEdit.trip(key) { p in
            var o = (p["options"] as? [[String: Any]]) ?? []
            guard let i = o.firstIndex(where: { (($0["segments"] as? [[String: Any]]) ?? []).map { $0["flight"] as? String ?? "" } == flights }) else { return true }
            let item = o.remove(at: i)
            o.insert(item, at: max(0, min(j, o.count)))
            p["options"] = o
            return true
        }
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

/// One option row on Home with swipe-to-remove and hold-to-drag. The parent owns the drag so the other rows can
/// make room while one is carried.
struct MovableOptionRow<Content: View>: View {
    let index: Int
    let count: Int
    @Binding var openRow: Int?
    @Binding var drag: OptionDrag?
    @Binding var rowHeight: CGFloat
    let onTap: () -> Void
    let onMenu: () -> Void
    let onRemove: () -> Void
    let onDrop: (Int) -> Void
    @ViewBuilder let content: () -> Content

    @State private var dx: CGFloat = 0
    private let reveal: CGFloat = 92

    var body: some View {
        let carried = drag?.from == index
        ZStack(alignment: .trailing) {
            // The red Remove button sits under the row and shows as the row slides left.
            if dx < 0 || openRow == index {
                Button {
                    close()
                    onRemove()
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "trash.fill").font(.system(size: 16, weight: .semibold))
                        Text("Remove").font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(width: max(reveal, -dx)).frame(maxHeight: .infinity)
                    .background(Theme.bad)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove this option")
            }
            content()
                .background(Theme.card)
                .offset(x: dx)
                .contentShape(.rect)
                .onTapGesture {
                    if openRow != nil { withAnimation(.wpSpring) { openRow = nil } } else { onTap() }
                }
                .gesture(SidewaysPan(changed: { x in
                    guard drag == nil else { return }
                    let base: CGFloat = openRow == index ? -reveal : 0
                    let v = base + x
                    dx = v > 0 ? v / 4 : v // a little rubber band to the right
                }, ended: { x, vx in
                    guard drag == nil else { return }
                    withAnimation(.wpSpring) {
                        if dx < -reveal * 2.2 || (vx < -900 && dx < -40) {
                            // A long, fast swipe goes straight to "Are you sure?".
                            dx = 0; openRow = nil
                            onRemove()
                        } else if dx < -reveal / 2 {
                            dx = -reveal; openRow = index
                        } else {
                            dx = 0; if openRow == index { openRow = nil }
                        }
                    }
                }))
                .gesture(HoldDrag(began: {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    withAnimation(.wpSpring) { openRow = nil; dx = 0; drag = OptionDrag(from: index, dy: 0) }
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
        }
        .clipped()
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in if index == 0, h > 20 { rowHeight = h } }
        .onChange(of: openRow) { _, v in if v != index, dx != 0 { withAnimation(.wpSpring) { dx = 0 } } }
        .offset(y: drag?.offset(for: index, count: count, row: rowHeight) ?? 0)
        .scaleEffect(carried ? 1.02 : 1)
        .shadow(color: .black.opacity(carried ? 0.18 : 0), radius: 12, y: 6)
        .zIndex(carried ? 1 : 0)
        .accessibilityAction(named: "Remove") { onRemove() }
    }

    private func close() { withAnimation(.wpSpring) { dx = 0; openRow = nil } }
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
