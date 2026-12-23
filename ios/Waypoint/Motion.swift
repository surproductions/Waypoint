import SwiftUI
import UIKit

// Quiet motion (Dec 2026, the user asked for subtle animations that keep the clean look): split-flap letters for
// gates, times and plan letters; a "Copied" bubble; Home's pull-to-refresh plane; the landed pulse; rolling
// totals; one empty-state card. Reduce Motion turns the movement into plain fades.

// MARK: - Split-flap text

/// Text whose letters turn over like a departures board when it changes (a new gate, a new time, Plan B
/// becoming Plan A). The first time it shows it simply appears. Use it for short values only.
struct FlapText: View {
    let text: String
    init(_ text: String) { self.text = text }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(text.enumerated()), id: \.offset) { i, ch in
                ZStack {
                    // Every digit the same width, so a time or gate that changes never shifts the letters after it.
                    Text(String(ch)).monospacedDigit()
                        .lineLimit(1)
                        .id(ch)
                        .transition(reduceMotion ? .opacity : .flap)
                }
                .animation(reduceMotion ? Animation.easeOut(duration: 0.2)
                           : Animation.spring(response: 0.38, dampingFraction: 0.8).delay(Double(i) * 0.035), value: ch)
            }
        }
        .fixedSize()
        // From "not known" to a gate: the whole word at once ("—14" while only the first letter turned).
        .id(text == "—")
        .transition(.identity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// The split across a split-flap card (Dec 2026): a hairline gap through the middle, where the top flap meets the bottom
/// one, and the lower half a shade dimmer (on light letters over the black board, dimmer reads as darker). A mask, so it
/// suits any background: the card or board behind shows through the gap. The middle of the line box is the middle of
/// capitals and digits in the system font, so the gap crosses them where a real flap folds.
/// Only on a tile with its own background (Home's A/B/C plan tiles), where the gap runs across the whole card. Never on
/// bare words or numbers: across letters alone it reads as a strikethrough, as if the time or flight were crossed out
/// (Dec 2026 screenshots: the board's FLIGHT / BOARDS cells and "CLEARED" looked struck through, right beside the
/// really crossed-out "was B12").
private struct FlapSeam: ViewModifier {
    let lower: Double
    @Environment(\.displayScale) private var scale

    func body(content: Content) -> some View {
        content.mask {
            VStack(spacing: max(0.5, 2 / scale)) {
                Rectangle()
                Rectangle().opacity(lower)
            }
        }
    }
}

extension View {
    /// See FlapSeam. `lower` < 1 dims the bottom half too.
    func flapSeam(lower: Double = 1) -> some View { modifier(FlapSeam(lower: lower)) }
}

private struct FlapTurn: ViewModifier {
    let angle: Double
    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0), anchor: .center, perspective: 0.6)
            .opacity(abs(angle) > 80 ? 0 : 1)
    }
}

extension AnyTransition {
    /// One split-flap card turning over: the old letter folds away while the new one drops in.
    static var flap: AnyTransition {
        .asymmetric(insertion: .modifier(active: FlapTurn(angle: -90), identity: FlapTurn(angle: 0)),
                    removal: .modifier(active: FlapTurn(angle: 90), identity: FlapTurn(angle: 0)))
    }
}

// MARK: - Tap to copy

/// Tap to copy a gate or a flight number: a light tap you can feel and a small "Copied" bubble above it.
private struct CopyOnTap: ViewModifier {
    let text: String?
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .contentShape(.rect)
            .onTapGesture { copy() }
            .overlay(alignment: .top) {
                if shown {
                    Text("Copied")
                        .font(.caption.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Color(white: 0.13).opacity(0.94), in: .capsule)
                        .fixedSize()
                        .offset(y: -30)
                        .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .bottom)))
                        .allowsHitTesting(false)
                }
            }
            .accessibilityAction(named: "Copy") { copy() }
    }

    private func copy() {
        guard let text, !text.isEmpty else { return }
        UIPasteboard.general.string = text
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.wpSpring) { shown = true }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.3))
            withAnimation(.easeOut(duration: 0.25)) { shown = false }
        }
    }
}

extension View {
    /// Tap copies `text` (a gate, a flight number) with a "Copied" bubble.
    func copyOnTap(_ text: String?) -> some View { modifier(CopyOnTap(text: text)) }

    /// A number that rolls to its new value (totals, prices) instead of jumping.
    func rollingNumber(_ value: Double) -> some View {
        contentTransition(.numericText(value: value)).animation(.wpSpring, value: value)
    }

    /// A ring that grows out of a status dot once each time `trigger` changes (the landed moment).
    func pulseRing(_ trigger: Int, color: Color) -> some View {
        overlay {
            Circle().stroke(color, lineWidth: 2)
                .phaseAnimator([0, 1, 2], trigger: trigger) { ring, phase in
                    ring.scaleEffect(phase == 2 ? 3.4 : 1).opacity(phase == 1 ? 0.9 : 0)
                } animation: { phase -> Animation? in
                    phase == 2 ? Animation.easeOut(duration: 1.15) : nil
                }
                .allowsHitTesting(false)
        }
    }
}

/// The landed moment plays once per flight on this iPhone (a green pulse and a light tap), not on every open.
enum LandedMoments {
    private static let key = "wp.landedSeen"
    /// True the first time it's asked for this flight.
    static func first(_ id: String) -> Bool {
        var seen = UserDefaults.standard.stringArray(forKey: key) ?? []
        guard !seen.contains(id) else { return false }
        seen.append(id)
        UserDefaults.standard.set(Array(seen.suffix(40)), forKey: key)
        return true
    }
}

// MARK: - Pull to refresh with a plane

extension Notification.Name {
    /// Fresh live status was just fetched (pull to refresh, "Update every flight now"): cards re-read the 5-minute cache.
    static let wpLiveRefreshed = Notification.Name("wpLiveRefreshed")
    /// A flight's live report just came in (FlightCache), object = "FLIGHT|DATE": Home's board, which flight is next and
    /// the dock's flight bar follow a delay at once.
    static let wpFlightCached = Notification.Name("wpFlightCached")
}

struct PullRefreshKey: EnvironmentKey { static let defaultValue: (() async -> Void)? = nil }
extension EnvironmentValues {
    var pullRefresh: (() async -> Void)? {
        get { self[PullRefreshKey.self] }
        set { self[PullRefreshKey.self] = newValue }
    }
}

extension View {
    /// Pull down to update, with Waypoint's plane instead of the system spinner (HeroScreen reads it).
    func pullToRefresh(_ action: @escaping () async -> Void) -> some View { environment(\.pullRefresh, action) }
}

/// Pull the page down and a small plane slides along a dashed line in the gap; past the end it takes off (a light
/// tap) and an "Updating" pill shows until the update is done. Only the pull itself redraws this, not the page.
struct PullToRefresh: ViewModifier {
    let action: (() async -> Void)?
    @State private var pulled: CGFloat = 0
    @State private var refreshing = false
    @State private var armed = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let trigger: CGFloat = 84

    @ViewBuilder func body(content: Content) -> some View {
        if let action {
            content
                .onScrollGeometryChange(for: CGFloat.self) { g in -(g.contentOffset.y + g.contentInsets.top) } action: { _, v in
                    let p = max(0, min(160, v))
                    if p != pulled && (p > 0 || pulled > 0) { pulled = p }
                    if v < 6 { armed = true }
                    guard v > trigger, armed, !refreshing else { return }
                    armed = false
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.wpSpring) { refreshing = true }
                    Task { @MainActor in
                        await action()
                        try? await Task.sleep(for: .milliseconds(300))
                        withAnimation(.easeOut(duration: 0.3)) { refreshing = false }
                    }
                }
                .overlay(alignment: .top) {
                    ZStack(alignment: .top) {
                        if pulled > 2 && !refreshing {
                            PullPlane(progress: min(1, pulled / trigger)).frame(height: pulled)
                        }
                        if refreshing {
                            UpdatingPill(still: reduceMotion)
                                .padding(.top, 8)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .allowsHitTesting(false)
                }
        } else {
            content
        }
    }
}

/// The plane in the pulled-down gap: it moves along the dashed line as you pull, and turns blue at the end.
private struct PullPlane: View {
    let progress: Double

    var body: some View {
        GeometryReader { g in
            let w = min(g.size.width - 80, 220)
            let x0 = (g.size.width - w) / 2
            let y = g.size.height / 2
            ZStack(alignment: .topLeading) {
                Path { p in
                    p.move(to: CGPoint(x: x0, y: y))
                    p.addLine(to: CGPoint(x: x0 + w, y: y))
                }
                .stroke(Theme.line, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [4, 6]))
                Circle().fill(Theme.ink2.opacity(0.5)).frame(width: 6, height: 6).position(x: x0, y: y)
                Image(systemName: "airplane")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(progress >= 1 ? Color.accentColor : Theme.ink2)
                    .rotationEffect(.degrees(-14 * progress))
                    .position(x: x0 + w * (0.06 + 0.88 * progress), y: y - 5 * progress)
            }
        }
        .opacity(min(1, progress * 1.8))
        .accessibilityHidden(true)
    }
}

/// "Updating", with the plane flying along a short line until the update is done.
private struct UpdatingPill: View {
    let still: Bool

    var body: some View {
        HStack(spacing: 8) {
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line).frame(width: 36, height: 2)
                if still {
                    Image(systemName: "airplane").font(.system(size: 11, weight: .bold))
                } else {
                    TimelineView(.animation) { t in
                        let x = t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2
                        Image(systemName: "airplane").font(.system(size: 11, weight: .bold))
                            .offset(x: -8 + x * 40)
                            .opacity(x < 0.15 ? x / 0.15 : x > 0.85 ? (1 - x) / 0.15 : 1)
                    }
                }
            }
            .frame(width: 36, height: 14)
            .clipped()
            Text("Updating").font(.footnote.weight(.semibold))
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 14).frame(height: 32)
        .background(Theme.card, in: .capsule)
        .overlay(Capsule().strokeBorder(Theme.line))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Updating")
    }
}

// MARK: - Empty states

/// An empty screen with one clear next step: an icon, a short title, one line and one main button
/// (and at most one quiet link).
struct EmptyState: View {
    let icon: String
    let title: String
    let text: String
    var action: String? = nil
    var run: () -> Void = {}
    var secondary: String? = nil
    var runSecondary: () -> Void = {}

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 24, weight: .semibold)).foregroundStyle(Color.accentColor)
                .frame(width: 58, height: 58).background(Color.accentColor.opacity(0.12), in: .circle)
            Text(title).font(.system(size: 20, weight: .semibold)).multilineTextAlignment(.center)
            Text(text).font(.subheadline).foregroundStyle(Theme.ink2).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let action {
                Button(action: run) {
                    Text(action).font(.headline).foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity).frame(height: 50)
                        .background(Color.accentColor, in: .rect(cornerRadius: 12))
                }
                .buttonStyle(PressStyle(scale: 0.97))
                .padding(.top, 4)
            }
            if let secondary {
                Button(secondary, action: runSecondary).font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 26)
        .frame(maxWidth: .infinity)
        .background(Theme.card, in: .rect(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Theme.cardLine))
        .shadow(color: Theme.shadow, radius: 10, y: 4)
    }
}
