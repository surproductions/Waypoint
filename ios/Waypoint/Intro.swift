import SwiftUI
import Observation

// The intro for someone who isn't signed in (Dec 2026, the user asked for "a good intro screen … a quick tutorial and
// option to sign up with invite code with cool animations"): five pages to swipe through, each with a short film of
// what Waypoint does, drawn in code (no video files): the departures board, Plan A/B/C, shared loads, the Lock Screen,
// then Join with an invite code or Sign in (SignInView.swift). Always dark, in the board black of the splash and the
// website's sign-in. Each film plays once when its page comes into view, so nothing moves on and on; Reduce Motion
// shows each film's last frame.

// MARK: - Colours

/// The intro's own colours. Fixed (not Theme's light/dark pairs), because the intro is always dark.
enum IntroInk {
    static let black = Color(red: 0.067, green: 0.075, blue: 0.094)   // #111318, the board black
    static let deep = Color(red: 0.043, green: 0.047, blue: 0.059)    // #0B0C0F, the page in dark mode
    static let card = Color(red: 0.090, green: 0.098, blue: 0.118)    // #17191E
    static let raised = Color(red: 0.118, green: 0.129, blue: 0.157)  // #1E2128
    /// Theme.sunken and Theme.line in dark mode: the app's grey tiles (quiet buttons, boxes) and their thin edge.
    static let sunken = Color(red: 0.114, green: 0.122, blue: 0.145)  // #1D1F25
    static let edge = Color(red: 0.141, green: 0.149, blue: 0.173)    // #24262C
    static let line = Color.white.opacity(0.08)
    static let ink = Color(red: 0.949, green: 0.953, blue: 0.961)     // #F2F3F5
    static let dim = Color(red: 0.627, green: 0.643, blue: 0.678)     // #A0A4AD
    static let faint = Color(red: 0.557, green: 0.573, blue: 0.604)   // #8E929A
    static let gold = Color(red: 1, green: 0.79, blue: 0.30)
    /// Theme.ok / warn / bad / accent as they look in dark mode.
    static let ok = Color(red: 0.310, green: 0.769, blue: 0.541)      // #4FC48A
    static let warn = Color(red: 0.890, green: 0.651, blue: 0.290)    // #E3A64A
    static let bad = Color(red: 0.949, green: 0.478, blue: 0.376)     // #F27A60
    static let blue = Color(red: 0.427, green: 0.557, blue: 0.961)    // #6D8EF5
    /// Filled buttons: the light-mode blue (#2D5BE3), which keeps white words readable (5.8:1).
    static let action = Color(red: 0.176, green: 0.357, blue: 0.890)
}

// MARK: - The pages

struct IntroPage {
    let kicker: String
    let title: String
    let text: String
}

enum IntroPages {
    static let all: [IntroPage] = [
        IntroPage(kicker: "FOR AIRLINE EMPLOYEES",
                  title: "Your seat is out there",
                  text: "Waypoint plans your standby day: the flight you want, the backups behind it, and live updates from the gate to the belt."),
        IntroPage(kicker: "PLAN A, B AND C",
                  title: "Always have a Plan B",
                  text: "Line up backups for the same day, each with a standby estimate. If plans change, swipe right on a backup to make it Plan A."),
        IntroPage(kicker: "SHARED LOADS",
                  title: "Ask the people who can see it",
                  text: "Can't check a flight yourself? Ask in Requests, and another member shares the open seats and standby list they see."),
        IntroPage(kicker: "GATE TO BELT",
                  title: "Know before the gate agent says it",
                  text: "Delays, gate changes and boarding on your Lock Screen, with an alert the moment something changes."),
        IntroPage(kicker: "INVITATION ONLY",
                  title: "Ready when you are",
                  text: "Got an invite code? Joining takes a minute. Already a member? Sign in with your email. No passwords."),
    ]
    static var last: Int { all.count - 1 }
}

/// Where the pager is: 0 on the first page, 1 on the second…, in between while swiping. Read only by the stars, the
/// glow and the page dots, so the pages themselves aren't redrawn on every step of a swipe.
@Observable
final class TourScroll {
    var x: CGFloat = 0
    var width: CGFloat = 0
    /// The page the tour opened on, until the pager has been laid out.
    let start: Double

    init(start: Int) { self.start = Double(start) }

    var position: Double { width > 0 ? Double(x / width) : start }
}

private struct TourGeometry: Equatable {
    var x: CGFloat
    var width: CGFloat
}

// MARK: - The tour

struct IntroTour: View {
    @Binding private var position: Int?
    private let scroll: TourScroll
    private let hadAccount: Bool
    private let autoplay: Bool
    private let onJoin: () -> Void
    private let onSignIn: () -> Void
    private let onMark: () -> Void
    private let onHelp: () -> Void
    @AppStorage("wp.introSeen") private var seen = false
    /// The page the pager is first drawn on (the one it was opened on), kept so it doesn't change with each swipe.
    @State private var startPage: Int
    /// Whether the pager has been put on its first page yet (a box, so setting it doesn't redraw the tour).
    @State private var placed = Placed()

    private final class Placed { var done = false }

    init(position: Binding<Int?>, scroll: TourScroll, hadAccount: Bool, autoplay: Bool = false,
         onJoin: @escaping () -> Void, onSignIn: @escaping () -> Void,
         onMark: @escaping () -> Void, onHelp: @escaping () -> Void) {
        _position = position
        _startPage = State(initialValue: min(max(position.wrappedValue ?? 0, 0), IntroPages.last))
        self.scroll = scroll
        self.hadAccount = hadAccount
        self.autoplay = autoplay
        self.onJoin = onJoin
        self.onSignIn = onSignIn
        self.onMark = onMark
        self.onHelp = onHelp
    }

    private var page: Int { min(max(position ?? 0, 0), IntroPages.last) }
    private var onLast: Bool { page == IntroPages.last }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            pager
            controls
        }
        .onChange(of: position) { _, p in
            Haptic.select()
            if p == IntroPages.last, !seen { seen = true }
        }
        .task(id: autoplay) {
            // Simulator screenshots only (-wpShot auto): one page every 6 seconds.
            guard autoplay else { return }
            for i in 1...IntroPages.last {
                try? await Task.sleep(for: .seconds(6))
                guard !Task.isCancelled else { return }
                withAnimation(.wpSpring) { position = i }
            }
        }
    }

    private var topBar: some View {
        HStack {
            Button("Help", action: onHelp)
            Spacer()
            Button("Skip") { withAnimation(.wpSpring) { position = IntroPages.last } }
                .opacity(onLast ? 0 : 1)
                .disabled(onLast)
                .accessibilityHidden(onLast)
        }
        .buttonStyle(IntroLinkStyle())
        .padding(.horizontal, 10)
        .frame(height: 48)
    }

    private var pager: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(IntroPages.all.indices, id: \.self) { i in
                        IntroPageView(index: i, active: page == i, onMark: onMark)
                            .containerRelativeFrame(.horizontal)
                            .id(i)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .scrollPosition(id: $position, anchor: .center)
            // Opening on a later page (once the tour has been seen: the last one, Join or Sign in). The position alone
            // didn't move a pager that wasn't laid out yet, so it showed the first page under the last page's buttons.
            .defaultScrollAnchor(UnitPoint(x: CGFloat(startPage) / CGFloat(IntroPages.last), y: 0.5), for: .initialOffset)
            .onScrollGeometryChange(for: TourGeometry.self) { g in
                TourGeometry(x: g.contentOffset.x, width: g.containerSize.width)
            } action: { _, g in
                scroll.x = g.x
                scroll.width = g.width
                // If it still opened somewhere else: as soon as it has a size, move it to its page without a slide.
                guard !placed.done, g.width > 0 else { return }
                placed.done = true
                let target = page
                guard Int((g.x / g.width).rounded()) != target else { return }
                DispatchQueue.main.async {
                    var t = Transaction()
                    t.disablesAnimations = true
                    withTransaction(t) { proxy.scrollTo(target, anchor: .center) }
                }
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            PageDots(scroll: scroll, count: IntroPages.all.count)
                .padding(.bottom, 6)
            ZStack {
                if onLast {
                    VStack(spacing: 10) {
                        Button(hadAccount ? "Sign in" : "I have an invite code", action: hadAccount ? onSignIn : onJoin)
                            .buttonStyle(IntroButtonStyle(.primary, shine: true))
                        Button(hadAccount ? "Join with an invite code" : "Sign in", action: hadAccount ? onJoin : onSignIn)
                            .buttonStyle(IntroButtonStyle(.secondary))
                    }
                    .transition(.opacity)
                } else {
                    VStack(spacing: 10) {
                        Button("Continue") { withAnimation(.wpSpring) { position = page + 1 } }
                            .buttonStyle(IntroButtonStyle(.primary))
                        Button("I already have an account", action: onSignIn)
                            .buttonStyle(IntroButtonStyle(.plain))
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.22), value: onLast)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 10)
        .frame(maxWidth: 560)
    }
}

/// One page: its film on top, then the kicker, title and a few lines. The film and the words move at different speeds
/// as the page is swiped, so the page has some depth.
private struct IntroPageView: View {
    let index: Int
    let active: Bool
    let onMark: () -> Void

    var body: some View {
        let p = IntroPages.all[index]
        VStack(alignment: .leading, spacing: 0) {
            StageFit { stage }
                .accessibilityHidden(true)
                .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                    content
                        .offset(x: phase.value * 80)
                        .scaleEffect(1 - abs(phase.value) * 0.08)
                        .opacity(1 - abs(phase.value) * 0.55)
                }
            VStack(alignment: .leading, spacing: 10) {
                Text(p.kicker)
                    .font(.caption.weight(.bold)).kerning(1.5)
                    .foregroundStyle(IntroInk.faint)
                Text(p.title)
                    .font(.title.weight(.bold))
                    .foregroundStyle(IntroInk.ink)
                Text(p.text)
                    .font(.body)
                    .foregroundStyle(IntroInk.dim)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.top, 6).padding(.bottom, 12)
            .accessibilityElement(children: .combine)
            .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                content
                    .offset(x: phase.value * 28)
                    .opacity(1 - abs(phase.value) * 0.9)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    @ViewBuilder private var stage: some View {
        switch index {
        case 0: WelcomeStage(active: active, onMark: onMark)
        case 1: PlanStage(active: active)
        case 2: LoadsStage(active: active)
        case 3: LiveStage(active: active)
        default: StartStage(active: active)
        }
    }
}

/// Draws a film at its design size (360 × 380 points) and scales it into the room there is: smaller on an iPhone SE,
/// a little bigger on a Pro Max. Nothing at all when the words need nearly all the room (very large text).
private struct StageFit<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { g in
            let s = min(g.size.width / 360, g.size.height / 380, 1.15)
            if s > 0.42 {
                content()
                    .frame(width: 360, height: 380)
                    .scaleEffect(s)
                    .frame(width: g.size.width, height: g.size.height)
            }
        }
    }
}

/// The page dots. The long one slides with the finger while swiping, not only once the page has changed.
private struct PageDots: View {
    let scroll: TourScroll
    let count: Int

    var body: some View {
        let f = scroll.position
        HStack(spacing: 7) {
            ForEach(0..<count, id: \.self) { i in
                let d = max(0, 1 - abs(f - Double(i)))
                Capsule()
                    .fill(IntroInk.ink.opacity(0.22 + 0.78 * d))
                    .frame(width: 7 + 15 * d, height: 7)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Page \(min(count, max(1, Int(f.rounded()) + 1))) of \(count)")
    }
}

// MARK: - Backdrop

/// Behind the tour and the sign-in steps: the board black, a soft white light that drifts across as the pages are
/// swiped, and a field of stars that drifts more slowly than the pages.
struct IntroBackdrop: View {
    private let scroll: TourScroll

    init(scroll: TourScroll) { self.scroll = scroll }

    var body: some View {
        ZStack {
            LinearGradient(colors: [IntroInk.black, IntroInk.deep], startPoint: .top, endPoint: .bottom)
            PageGlow(scroll: scroll)
            ParallaxStars(scroll: scroll)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct PageGlow: View {
    let scroll: TourScroll

    var body: some View {
        // From a little left of the middle on the first page to a little right of it on the last.
        let last = Double(max(1, IntroPages.all.count - 1))
        let t = min(1, max(0, scroll.position / last))
        RadialGradient(colors: [Color.white.opacity(0.075), Color.white.opacity(0)],
                       center: UnitPoint(x: 0.3 + 0.4 * t, y: 0.27), startRadius: 0, endRadius: 400)
    }
}

private struct ParallaxStars: View {
    let scroll: TourScroll

    var body: some View {
        GeometryReader { g in
            StarCanvas()
                .frame(width: g.size.width * 1.9, height: g.size.height)
                .offset(x: -max(0, scroll.x) * 0.16)
        }
    }
}

/// The same stars every time (a seeded list), thicker toward the top of the screen. Drawn once; only moved after that.
private struct StarCanvas: View {
    var body: some View {
        Canvas { ctx, size in
            var rng = SeededRandom(seed: 0x5EED)
            let n = Int(size.width * size.height / 4200)
            for _ in 0..<n {
                let x = rng.next() * size.width
                let y = pow(rng.next(), 1.35) * size.height
                let r = 0.35 + rng.next() * 0.95
                let a = (0.08 + rng.next() * 0.42) * (1 - 0.6 * y / max(size.height, 1))
                ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                         with: .color(.white.opacity(Double(a))))
            }
        }
    }
}

private struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }

    /// 0 ..< 1
    mutating func next() -> CGFloat {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat(Double(state >> 11) / 9007199254740992.0)
    }
}

// MARK: - Buttons

/// The intro's buttons, shaped like the app's (WPButtonStyle): primary = filled blue, secondary = the app's grey tile
/// with blue words, plain = words only. All 52 points tall (the website's main buttons), so swapping one kind for
/// another never moves anything.
struct IntroButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, plain }
    let kind: Kind
    var shine = false

    init(_ kind: Kind, shine: Bool = false) {
        self.kind = kind
        self.shine = shine
    }

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, kind: kind, shine: shine)
    }

    private struct Face: View {
        let configuration: Configuration
        let kind: Kind
        let shine: Bool
        @Environment(\.isEnabled) private var enabled

        private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 12, style: .continuous) }

        var body: some View {
            configuration.label
                .font(.headline)
                .multilineTextAlignment(.center)
                .foregroundStyle(kind == .primary ? Color.white : kind == .secondary ? IntroInk.blue : IntroInk.dim)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background {
                    switch kind {
                    case .primary: shape.fill(IntroInk.action)
                    case .secondary: shape.fill(IntroInk.sunken).overlay(shape.strokeBorder(IntroInk.edge))
                    case .plain: Color.clear
                    }
                }
                .overlay {
                    if shine && kind == .primary { ShineOnce().clipShape(shape) }
                }
                .contentShape(shape)
                .opacity(enabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.wpSpring, value: configuration.isPressed)
        }
    }
}

/// Words-only links at the top of the tour (Help, Skip).
private struct IntroLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(IntroInk.dim)
            .padding(.horizontal, 10)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// A soft light that crosses the button once, a moment after it appears.
private struct ShineOnce: View {
    @State private var x: CGFloat = -1
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        GeometryReader { g in
            LinearGradient(colors: [.white.opacity(0), .white.opacity(0.32), .white.opacity(0)],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: g.size.width * 0.35, height: g.size.height)
                .offset(x: x * g.size.width)
        }
        .allowsHitTesting(false)
        .onAppear {
            guard !still else { return }
            withAnimation(.easeInOut(duration: 1.0).delay(0.7)) { x = 1.1 }
        }
    }
}

extension View {
    /// A text box on the dark intro, like the app's in dark mode: the grey tile with a thin edge, 52 points tall (as
    /// tall as the buttons), a blue ring while typing.
    func introField(focused: Bool) -> some View {
        self
            .font(.body)
            .foregroundStyle(IntroInk.ink)
            .tint(IntroInk.blue)
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
            .background(IntroInk.sunken, in: .rect(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(focused ? IntroInk.blue : IntroInk.edge, lineWidth: focused ? 1.5 : 1))
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}

// MARK: - The films

/// A page's short film: `step` goes 1, 2, 3… at the given times (milliseconds after the page comes into view), once.
/// Leaving the page winds it back to 0 a moment later, out of sight, so coming back plays it again; coming back
/// half-way through carries on from there. Reduce Motion shows the last step at once.
private struct Film: ViewModifier {
    let active: Bool
    let times: [Int]
    @Binding var step: Int
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        content.task(id: active) {
            if !active {
                try? await Task.sleep(for: .milliseconds(650))
                guard !Task.isCancelled, step != 0 else { return }
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { step = 0 }
                return
            }
            if still {
                step = times.count
                return
            }
            var at = step > 0 ? times[min(step, times.count) - 1] : 0
            while step < times.count {
                let next = times[step]
                try? await Task.sleep(for: .milliseconds(max(0, next - at)))
                guard !Task.isCancelled else { return }
                at = next
                withAnimation(.wpSpring) { step += 1 }
            }
        }
    }
}

private extension View {
    func film(_ active: Bool, _ times: [Int], step: Binding<Int>) -> some View {
        modifier(Film(active: active, times: times, step: step))
    }
}

/// The app icon in small: the star on its black rounded square.
private struct AppIconMark: View {
    var size: CGFloat = 34

    var body: some View {
        WaypointMark(size: size * 0.64)
            .frame(width: size, height: size)
            .background(IntroInk.black, in: .rect(cornerRadius: size * 0.225, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous).strokeBorder(Color.white.opacity(0.10)))
    }
}

/// A notification as it drops in on iPhone: app icon, "Waypoint · now", a title and a line.
private struct MockNotice: View {
    var icon: String? = nil
    var tint: Color = IntroInk.ink
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AppIconMark(size: 34)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("Waypoint").font(.system(size: 12, weight: .semibold)).foregroundStyle(IntroInk.dim)
                    Spacer(minLength: 4)
                    Text("now").font(.system(size: 12)).foregroundStyle(IntroInk.faint)
                }
                HStack(spacing: 5) {
                    if let icon {
                        Image(systemName: icon).font(.system(size: 12, weight: .bold)).foregroundStyle(tint)
                    }
                    Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(IntroInk.ink)
                }
                Text(text).font(.system(size: 13)).foregroundStyle(IntroInk.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(IntroInk.raised, in: .rect(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.07)))
        .shadow(color: .black.opacity(0.35), radius: 14, y: 8)
    }
}

/// Waypoint's standby estimate as three short bars: Light = three green, Moderate = two amber, Heavy = one red
/// (the same meter as Home's trip rows).
private struct Meter: View {
    /// 0 Light, 1 Moderate, 2 Heavy.
    let level: Int
    let filled: Bool
    var delay: Double = 0

    var body: some View {
        let on = 3 - level
        let color = level == 0 ? IntroInk.ok : level == 1 ? IntroInk.warn : IntroInk.bad
        HStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { k in
                Capsule()
                    .fill(filled && k < on ? color : Color.white.opacity(0.12))
                    .frame(width: 14, height: 4)
                    .animation(.easeOut(duration: 0.25).delay(delay + Double(k) * 0.07), value: filled)
            }
        }
    }
}

/// A number that counts up to its value (the seats in a shared answer).
private struct CountUp: View, Animatable {
    var value: Double
    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View {
        Text("\(Int(value.rounded()))")
    }
}

// MARK: Page 1: the departures board

private struct WelcomeStage: View {
    let active: Bool
    let onMark: () -> Void
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(spacing: 14) {
            // Tap 7 times within 4 seconds: the admin's sign-in.
            Button(action: onMark) {
                HStack(spacing: 7) {
                    WaypointMark(size: 30)
                    Text("WAYPOINT").font(.system(size: 19, weight: .bold)).kerning(4.2).foregroundStyle(IntroInk.ink)
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            DepartureBoard(running: active)
                .frame(width: 384)
                .scaleEffect(0.92)
                .frame(width: 360, height: 300)
                .scaleEffect(shown ? 1 : 0.95)
                .opacity(shown ? 1 : 0)
                .offset(y: shown ? 0 : 16)
        }
        .onAppear {
            if still { shown = true } else { withAnimation(.spring(duration: 0.7, bounce: 0.18).delay(0.3)) { shown = true } }
        }
    }
}

// MARK: Page 2: Plan A, B and C

private struct PlanStage: View {
    let active: Bool
    @State private var step = 0

    private struct Option: Identifiable, Equatable {
        let id: String
        let flight: String
        let time: String
        /// 0 Light, 1 Moderate, 2 Heavy.
        let level: Int
        /// Where it starts in the list (for the staggered entrance).
        let order: Int
    }

    private static let a = Option(id: "a", flight: "DL 2235", time: "07:25", level: 2, order: 0)
    private static let b = Option(id: "b", flight: "DL 1532", time: "09:40", level: 1, order: 1)
    private static let c = Option(id: "c", flight: "DL 900", time: "12:05", level: 0, order: 2)

    /// 1 the trip, 2 the estimates, 3 Plan A is cancelled, 4 the alert, 5 a finger on Plan B, 6 it swipes right,
    /// 7 Plan B is Plan A.
    private static let times = [150, 800, 1800, 2500, 3600, 4000, 4700]

    private var options: [Option] { step >= 7 ? [Self.b, Self.c, Self.a] : [Self.a, Self.b, Self.c] }

    var body: some View {
        VStack(spacing: 10) {
            if step >= 4 {
                notice.transition(.move(edge: .top).combined(with: .opacity))
            }
            card
            Text("Estimates are a guide, not seat counts.")
                .font(.system(size: 11)).foregroundStyle(IntroInk.faint)
                .opacity(step >= 2 ? 1 : 0)
        }
        .film(active, Self.times, step: $step)
    }

    private var notice: some View {
        let done = step >= 7
        return ZStack {
            if done {
                MockNotice(icon: "checkmark.circle.fill", tint: IntroInk.ok, title: "DL 1532 is your Plan A now",
                           text: "It leaves \(Clock.show("09:40")) from gate B12. Your other flights moved down.")
                    .transition(.opacity)
            } else {
                MockNotice(icon: "arrow.triangle.branch", tint: IntroInk.warn, title: "Switch to Plan B?",
                           text: "DL 2235 is cancelled. DL 1532 leaves \(Clock.show("09:40")) from gate B12.")
                    .transition(.opacity)
            }
        }
        .frame(width: 330)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text("ATL")
                    Image(systemName: "airplane").font(.system(size: 9, weight: .bold))
                    Text("LAX")
                }
                .font(.system(size: 12, weight: .bold)).foregroundStyle(IntroInk.blue)
                Text("Atlanta to Los Angeles").font(.system(size: 19, weight: .bold)).foregroundStyle(IntroInk.ink)
                Text("Today · First choice and 2 backups").font(.system(size: 13)).foregroundStyle(IntroInk.dim)
            }
            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 10)
            ForEach(Array(options.enumerated()), id: \.element.id) { i, o in
                VStack(spacing: 0) {
                    Rectangle().fill(IntroInk.line).frame(height: 1).padding(.leading, 16)
                    row(o, place: i)
                }
                .opacity(step >= 1 ? 1 : 0)
                .offset(y: step >= 1 ? 0 : 12)
                .animation(.wpSpring.delay(0.12 + Double(o.order) * 0.08), value: step >= 1)
            }
        }
        .frame(width: 330, alignment: .leading)
        .background(IntroInk.card, in: .rect(cornerRadius: 22, style: .continuous))
        .clipShape(.rect(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(IntroInk.line))
        .scaleEffect(step >= 1 ? 1 : 0.96)
        .opacity(step >= 1 ? 1 : 0)
    }

    private func row(_ o: Option, place i: Int) -> some View {
        let cancelled = o.id == "a" && step >= 3
        let lead = i == 0
        let swiped = o.id == "b" && step == 6
        return HStack(spacing: 12) {
            FlapText(["A", "B", "C"][min(i, 2)])
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(lead ? IntroInk.black : IntroInk.ink)
                .frame(width: 28, height: 28)
                .background(lead ? IntroInk.ink : IntroInk.raised, in: .rect(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 5) {
                Text("\(o.flight) · \(Clock.show(o.time))")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(cancelled ? IntroInk.dim : IntroInk.ink)
                HStack(spacing: 6) {
                    Meter(level: o.level, filled: step >= 2, delay: Double(o.order) * 0.12)
                    Text(["Light", "Moderate", "Heavy"][o.level])
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(IntroInk.dim)
                }
            }
            Spacer(minLength: 6)
            HStack(spacing: 5) {
                Circle().fill(cancelled ? IntroInk.bad : IntroInk.ok).frame(width: 7, height: 7)
                FlapText(cancelled ? "Cancelled" : "On time")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(cancelled ? IntroInk.bad : IntroInk.ok)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .background(IntroInk.card)
        .offset(x: swiped ? 84 : 0)
        // Under the row (it stays put while the row slides): the blue Plan A button a swipe to the right shows, as on Home.
        .background(alignment: .leading) {
            VStack(spacing: 3) {
                Image(systemName: "arrow.up.to.line").font(.system(size: 15, weight: .semibold))
                Text("Plan A").font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(.white)
            .frame(width: 84)
            .frame(maxHeight: .infinity)
            .background(IntroInk.action)
            .opacity(swiped ? 1 : 0)
        }
        .overlay(alignment: .leading) {
            if o.id == "b" {
                // A finger: rests on the row, then swipes it to the right.
                Circle()
                    .fill(Color.white.opacity(0.25))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.65), lineWidth: 1.5))
                    .frame(width: 34, height: 34)
                    .offset(x: step >= 6 ? 196 : 112)
                    .opacity(step == 5 || step == 6 ? 1 : 0)
                    .scaleEffect(step == 5 || step == 6 ? 1 : 1.35)
            }
        }
    }
}

// MARK: Page 3: shared loads

private struct LoadsStage: View {
    let active: Bool
    @State private var step = 0

    /// 1 the request, 2 Maya's answer arrives, 3 the loads open in the card, 4 the chance.
    private static let times = [150, 1300, 2000, 2700]

    var body: some View {
        VStack(spacing: 12) {
            if step >= 2 {
                MockNotice(title: "Maya shared loads", text: "DL 88: 14 open in Main, 6 on standby.")
                    .frame(width: 330)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            card
        }
        .film(active, Self.times, step: $step)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "airplane")
                    .font(.system(size: 13, weight: .bold)).foregroundStyle(IntroInk.ink)
                    .frame(width: 30, height: 30)
                    .background(IntroInk.raised, in: .circle)
                VStack(alignment: .leading, spacing: 1) {
                    Text("DL 88").font(.system(size: 16, weight: .semibold)).foregroundStyle(IntroInk.ink)
                    Text("HKG → LAX · Tomorrow · \(Clock.show("23:45"))").font(.system(size: 13)).foregroundStyle(IntroInk.dim)
                }
                Spacer(minLength: 4)
                if step >= 4 {
                    Text("Good chance")
                        .font(.system(size: 11, weight: .bold))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .foregroundStyle(IntroInk.ok)
                        .background(IntroInk.ok.opacity(0.16), in: .capsule)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            Text("Asked by you").font(.system(size: 12)).foregroundStyle(IntroInk.faint)
            Text("Anyone able to check loads?").font(.system(size: 14)).foregroundStyle(IntroInk.ink)
            if step >= 3 {
                Answer().transition(.opacity.combined(with: .move(edge: .top)))
            } else {
                Text("No loads shared yet.").font(.system(size: 13)).foregroundStyle(IntroInk.dim)
            }
            HStack(spacing: 8) {
                Label("Share loads", systemImage: "square.and.pencil")
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .background(IntroInk.action, in: .rect(cornerRadius: 10, style: .continuous))
                Label("Flight", systemImage: "airplane")
                    .foregroundStyle(IntroInk.blue)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .background(IntroInk.sunken, in: .rect(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(IntroInk.edge))
            }
            .font(.system(size: 13, weight: .semibold))
            .padding(.top, 2)
        }
        .padding(16)
        .frame(width: 330, alignment: .leading)
        .background(IntroInk.card, in: .rect(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(IntroInk.line))
        .scaleEffect(step >= 1 ? 1 : 0.96)
        .opacity(step >= 1 ? 1 : 0)
    }

    /// The shared loads: the seat counts count up as they arrive.
    private struct Answer: View {
        @State private var shown = false
        @Environment(\.accessibilityReduceMotion) private var still

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    seat(14, "Main")
                    seat(6, "Standby")
                }
                Text("8 more open seats than people on standby").font(.system(size: 12)).foregroundStyle(IntroInk.ok)
                Text("Maya · just now").font(.system(size: 12)).foregroundStyle(IntroInk.faint)
            }
            .onAppear {
                if still { shown = true } else { withAnimation(.easeOut(duration: 0.8).delay(0.1)) { shown = true } }
            }
        }

        private func seat(_ n: Int, _ label: String) -> some View {
            VStack(spacing: 0) {
                CountUp(value: shown ? Double(n) : 0)
                    .font(.system(size: 17, weight: .semibold).monospacedDigit())
                    .foregroundStyle(IntroInk.ink)
                Text(label).font(.system(size: 11)).foregroundStyle(IntroInk.dim)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(minWidth: 60)
            .background(IntroInk.black, in: .rect(cornerRadius: 10, style: .continuous))
        }
    }
}

// MARK: Page 4: the Lock Screen

private struct LiveStage: View {
    let active: Bool
    @State private var step = 0

    /// 1 the Lock Screen, 2 the Live Activity, 3 the gate changes, 4 boarding.
    private static let times = [100, 650, 2300, 3700]

    private var dateLine: String {
        Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.200, green: 0.212, blue: 0.239), Color(red: 0.102, green: 0.110, blue: 0.129),
                                    IntroInk.deep],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Color.white.opacity(0.16), .clear], center: UnitPoint(x: 0.8, y: 0.05),
                           startRadius: 0, endRadius: 260)
            VStack(spacing: 0) {
                Capsule().fill(.black).frame(width: 96, height: 28).padding(.top, 10)
                Text(dateLine)
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
                    .padding(.top, 14)
                Text(Clock.is24 ? "08:42" : "8:42")
                    .font(.system(size: 60, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.92))
                Spacer(minLength: 0)
                VStack(spacing: 8) {
                    if step >= 2 {
                        activity.transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if step >= 3 {
                        MockNotice(title: "Gate change", text: "DL 1532 now leaves from gate B14.")
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 14)
            }
        }
        .frame(width: 330, height: 380)
        .clipShape(.rect(cornerRadius: 40, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 40, style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 1.5))
        .scaleEffect(step >= 1 ? 1 : 0.96)
        .opacity(step >= 1 ? 1 : 0)
        .film(active, Self.times, step: $step)
    }

    /// Waypoint's Live Activity: flight, status, the boarding / gate / standby tiles and the countdown.
    private var activity: some View {
        let boarding = step >= 4
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                AppIconMark(size: 22)
                Text("DL 1532").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                Text("ATL → LAX").font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.65))
                Spacer(minLength: 4)
                HStack(spacing: 5) {
                    Circle().fill(boarding ? IntroInk.blue : IntroInk.ok).frame(width: 6, height: 6)
                    FlapText(boarding ? "Boarding" : "On time")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(boarding ? IntroInk.blue : IntroInk.ok)
                }
            }
            HStack(spacing: 6) {
                tile("BOARDS", "~" + Clock.show("09:00"))
                tile("GATE", step >= 3 ? "B14" : "B12", highlight: step == 3)
                tile("STANDBY", "Light", tint: IntroInk.ok)
            }
            ZStack(alignment: .leading) {
                if boarding {
                    Text("Boarding now · doors close in 25 min").foregroundStyle(IntroInk.blue).transition(.opacity)
                } else {
                    Text("Boarding in 18 min").foregroundStyle(.white.opacity(0.85)).transition(.opacity)
                }
            }
            .font(.system(size: 13, weight: .semibold))
        }
        .padding(14)
        .background(Color.black.opacity(0.5), in: .rect(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
    }

    private func tile(_ label: String, _ value: String, tint: Color = .white, highlight: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 9, weight: .bold)).kerning(0.8).foregroundStyle(.white.opacity(0.55))
            FlapText(value)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(highlight ? IntroInk.warn : tint)
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(highlight ? IntroInk.warn.opacity(0.18) : Color.white.opacity(0.08),
                    in: .rect(cornerRadius: 10, style: .continuous))
    }
}

// MARK: Page 5: ready when you are

private struct StartStage: View {
    let active: Bool
    @State private var t: Double = 0
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack {
            DotGlobe()
            ArcFlights(t: t)
        }
        .frame(width: 360, height: 340)
        .task(id: active) {
            if !active {
                try? await Task.sleep(for: .milliseconds(650))
                guard !Task.isCancelled, t != 0 else { return }
                var tr = Transaction()
                tr.disablesAnimations = true
                withTransaction(tr) { t = 0 }
                return
            }
            if still {
                t = 1
                return
            }
            guard t < 1 else { return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 3.0)) { t = 1 }
        }
    }
}

/// A globe of small dots, brighter in the middle. Drawn once.
private struct DotGlobe: View {
    var body: some View {
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let r = min(size.width, size.height) * 0.46
            let step: CGFloat = 11
            var y = c.y - r
            while y <= c.y + r {
                var x = c.x - r
                while x <= c.x + r {
                    let d = hypot(x - c.x, y - c.y) / r
                    if d < 1 {
                        let k = sqrt(1 - d * d)
                        let s = 0.6 + 1.0 * k
                        ctx.fill(Path(ellipseIn: CGRect(x: x - s / 2, y: y - s / 2, width: s, height: s)),
                                 with: .color(.white.opacity(Double(0.05 + 0.16 * k))))
                    }
                    x += step
                }
                y += step
            }
        }
    }
}

/// Flights going out from home (the gold dot) to four places, drawn one after another, each with its plane, and then
/// still. `t` runs from 0 to 1 once.
private struct ArcFlights: View, Animatable {
    var t: Double
    var animatableData: Double {
        get { t }
        set { t = newValue }
    }

    private static let home = CGPoint(x: 118, y: 206)
    private static let places: [(code: String, at: CGPoint, start: Double)] = [
        ("LAX", CGPoint(x: 46, y: 150), 0.0),
        ("LHR", CGPoint(x: 248, y: 96), 0.15),
        ("FCO", CGPoint(x: 300, y: 168), 0.30),
        ("CUN", CGPoint(x: 182, y: 276), 0.45),
    ]

    var body: some View {
        Canvas { ctx, size in
            let k = min(size.width / 360, size.height / 340)
            func pt(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * k, y: p.y * k) }
            let home = pt(Self.home)
            for place in Self.places {
                let raw = (t - place.start) / 0.55
                let u = min(1, max(0, raw))
                guard u > 0 else { continue }
                let end = pt(place.at)
                let dist = hypot(end.x - home.x, end.y - home.y)
                let control = CGPoint(x: (home.x + end.x) / 2, y: (home.y + end.y) / 2 - dist * 0.38)
                // The part flown so far: the curve cut at u (de Casteljau), so the line ends right at the plane.
                func lerp(_ a: CGPoint, _ b: CGPoint, _ f: Double) -> CGPoint {
                    CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
                }
                let a = lerp(home, control, u), b = lerp(control, end, u), head = lerp(a, b, u)
                var flown = Path()
                flown.move(to: home)
                flown.addQuadCurve(to: head, control: a)
                ctx.stroke(flown, with: .color(IntroInk.ink.opacity(0.55)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                if u < 1 {
                    var plane = ctx
                    plane.translateBy(x: head.x, y: head.y)
                    plane.rotate(by: .radians(atan2(b.y - a.y, b.x - a.x) + .pi / 2))
                    plane.fill(PlaneShape().path(in: CGRect(x: -8, y: -8, width: 16, height: 16)), with: .color(IntroInk.ink))
                }
                // The place: a dot and its code, as the plane arrives.
                let arrive = min(1, max(0, (raw - 0.85) / 0.15))
                if arrive > 0 {
                    let r = 3.5 * arrive
                    ctx.fill(Path(ellipseIn: CGRect(x: end.x - r, y: end.y - r, width: r * 2, height: r * 2)),
                             with: .color(IntroInk.ink))
                    var label = ctx
                    label.opacity = arrive
                    label.draw(Text(place.code).font(.system(size: 12, weight: .bold)).foregroundStyle(IntroInk.ink),
                               at: CGPoint(x: end.x, y: end.y - 9), anchor: .bottom)
                }
            }
            // Home: a gold dot with a soft halo.
            ctx.fill(Path(ellipseIn: CGRect(x: home.x - 13, y: home.y - 13, width: 26, height: 26)),
                     with: .color(IntroInk.gold.opacity(0.18)))
            ctx.fill(Path(ellipseIn: CGRect(x: home.x - 5, y: home.y - 5, width: 10, height: 10)),
                     with: .color(IntroInk.gold))
        }
    }
}
