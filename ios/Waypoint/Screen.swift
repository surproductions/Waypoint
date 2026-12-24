import SwiftUI
import UIKit

extension View {
    /// The app's navy (or light) background behind the whole screen, including while it's loading, plus
    /// the keyboard can always be closed: drag the page, tap Done above the keyboard.
    func screen() -> some View {
        self
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.background.ignoresSafeArea())
            .containerBackground(Theme.background, for: .navigation)
    }

    /// A Done button above the keyboard (number pads have no return key), with an optional main action.
    func keyboardDone(_ actionTitle: String? = nil, action: (() -> Void)? = nil) -> some View {
        toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Button("Done") { hideKeyboard() }
                Spacer()
                if let actionTitle, let action {
                    Button(actionTitle) { hideKeyboard(); action() }.fontWeight(.semibold)
                }
            }
        }
    }
}

func hideKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

/// The look shared with the website: a header on the page colour (title, grey line), then the content.
struct HeroScreen<Hero: View, Content: View>: View {
    @ViewBuilder let hero: () -> Hero
    @ViewBuilder let content: () -> Content
    /// Set with .pullToRefresh: pull down for the plane (Motion.swift) instead of the system spinner.
    @Environment(\.pullRefresh) private var pull

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                hero()
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                content()
                    .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 24)
                    .frame(maxWidth: .infinity, minHeight: 560, alignment: .top)
            }
        }
        .modifier(PullToRefresh(action: pull))
        .scrollDismissesKeyboard(.interactively)
        .dockFollowsScroll()
        // A page-coloured strip under the clock, so scrolled content never runs into the status bar.
        .safeAreaInset(edge: .top, spacing: 0) {
            Color.clear.frame(height: 0).background(Theme.background)
        }
        // The page colour everywhere (the website's premium neutral look: no blue area on top).
        .background { Theme.background.ignoresSafeArea() }
        .containerBackground(Theme.background, for: .navigation)
        .toolbarBackground(.hidden, for: .navigationBar)
    }
}

/// The dock's state (DockModel): scrolling down tucks the dock and flight bar away so the whole page shows; scrolling
/// up (or reaching the top) brings them back; Home hides it while the profile menu is open. MainView hands it down
/// (always the same object, so pages reading it don't redraw); screens outside the tabs get none.
struct DockKey: EnvironmentKey { static let defaultValue: DockModel? = nil }
/// Room at the end of a page for the dock (and the flight bar above it), set by MainView. A safeAreaInset on the
/// TabView doesn't reach the pages inside the tabs, so each page's ScrollView adds it itself (dockFollowsScroll).
struct DockRoomKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }
extension EnvironmentValues {
    var dock: DockModel? {
        get { self[DockKey.self] }
        set { self[DockKey.self] = newValue }
    }
    var dockRoom: CGFloat {
        get { self[DockRoomKey.self] }
        set { self[DockRoomKey.self] = newValue }
    }
}

private struct DockFollowsScroll: ViewModifier {
    @Environment(\.dock) private var dock
    @Environment(\.dockRoom) private var room
    /// Where the current scroll direction began. A plain box, not @State: it changes on almost every scroll step and
    /// nothing on screen shows it, so writing it mustn't redraw the page.
    @State private var turnBox = Turn()
    private final class Turn { var y: CGFloat = 0 }
    private var turn: CGFloat {
        get { turnBox.y }
        nonmutating set { turnBox.y = newValue }
    }
    private func report(_ away: Bool) { dock?.set(away: away) }

    /// How far down the page is (0 at the top) and the farthest it can go.
    private struct Spot: Equatable { var y: CGFloat; var end: CGFloat }

    func body(content: Content) -> some View {
        content
            // Room under the last card for the dock, kept while the dock is tucked away, so the end of a page never
            // jumps and the dock never covers it when it comes back.
            .safeAreaPadding(.bottom, room)
            .onScrollGeometryChange(for: Spot.self) { g in
                Spot(y: g.contentOffset.y + g.contentInsets.top,
                     end: max(0, g.contentSize.height + g.contentInsets.top + g.contentInsets.bottom - g.containerSize.height))
            } action: { old, new in
                let y = new.y
                if y < 30 { report(false); turn = y; return }
                // Past the end: a fast flick overshoots and springs back. That isn't the person scrolling up, so it
                // doesn't bring the dock back (or count toward it).
                if y > new.end + 1 || old.y > old.end + 1 { return }
                if y > old.y {
                    if turn > y { turn = old.y } // changed direction: start counting again
                    if y - turn > 24 { report(true) }
                } else if y < old.y {
                    if turn < y { turn = old.y }
                    if turn - y > 24 { report(false) }
                }
            }
            // Opening another page, or going back, always brings the dock back (the next page starts at its top).
            .onDisappear { report(false) }
    }
}

extension View {
    /// Put this on the ScrollView of every page shown above the dock (HeroScreen already has it): it hides the dock
    /// while scrolling down and leaves room for it at the end. Sheets and full-screen covers don't need it: they
    /// cover the dock. One that reuses HeroScreen adds .awayFromDock().
    func dockFollowsScroll() -> some View { modifier(DockFollowsScroll()) }

    /// For a sheet or cover that reuses a page layout (HeroScreen): it covers the dock, so no room for it at the end
    /// and no hiding it from in here.
    func awayFromDock() -> some View { environment(\.dockRoom, 0).environment(\.dock, nil) }
}

/// Buttons and cards shrink a little while pressed, then spring back.
struct PressStyle: ButtonStyle {
    var scale: CGFloat = 0.94
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.spring(duration: 0.25, bounce: 0.4), value: configuration.isPressed)
    }
}

/// Fades and slides a view in once, a moment after the one before it.
struct RiseIn: ViewModifier {
    let order: Int
    @State private var shown = false
    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 14)
            .onAppear {
                withAnimation(.spring(duration: 0.5, bounce: 0.2).delay(Double(order) * 0.06)) { shown = true }
            }
    }
}

extension View {
    func riseIn(_ order: Int = 0) -> some View { modifier(RiseIn(order: order)) }
}

/// A light tap you can feel when something is saved or removed (iPhone's own feedback).
enum Haptic {
    @MainActor static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    @MainActor static func removed() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    /// The tick for switches (ModeSwitch, Stops). One generator, kept ready: a new one per tap made the first taps
    /// after opening the app wait for the haptic engine.
    @MainActor private static let selector = UISelectionFeedbackGenerator()
    @MainActor static func select() { selector.selectionChanged(); selector.prepare() }
    @MainActor static func warmUp() { selector.prepare() }
}

/// The plain icons at the top of a screen (Ask Waypoint, the bell, ⋯): one size, weight and colour on every screen
/// and sheet, so the same thing always looks the same. No tinted circle behind them.
struct HeaderIcon: View {
    let systemName: String
    var size: CGFloat = 19

    init(_ systemName: String, size: CGFloat = 19) { self.systemName = systemName; self.size = size }

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size, weight: .regular))
            .foregroundStyle(.primary)
            .frame(width: 40, height: 40)
            .contentShape(.rect)
    }
}

/// The two thin outlines at the top of each screen, drawn by hand in X's plain style (Dec 2026, the user found X's
/// bell "more subtle and clean"): Ask Waypoint's rounded chat bubble with a short tail and no dots, and the bell with
/// straight flared sides, a flat base and a small clapper. The website's ICON.ask and ICON.bell are the same shapes on
/// the same 24-point grid, with the same 1.6 line. Same 40-point tap area as HeaderIcon.
struct HeaderGlyph: View {
    enum Kind { case ask, bell }
    let kind: Kind

    init(_ kind: Kind) { self.kind = kind }

    var body: some View {
        HeaderGlyphShape(kind: kind)
            .stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            .foregroundStyle(.primary)
            .frame(width: 24, height: 24)
            .frame(width: 40, height: 40)
            .contentShape(.rect)
    }
}

private struct HeaderGlyphShape: Shape {
    let kind: HeaderGlyph.Kind

    func path(in r: CGRect) -> Path {
        let s = min(r.width, r.height) / 24
        let ox = r.midX - 12 * s, oy = r.midY - 12 * s
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
        var path = Path()
        switch kind {
        case .ask:
            path.move(to: p(14.5, 16.75))
            path.addLine(to: p(13.3, 16.75))
            path.addLine(to: p(9.95, 19.88))
            path.addQuadCurve(to: p(9.5, 19.65), control: p(9.5, 20.3))
            path.addLine(to: p(9.5, 16.75))
            path.addCurve(to: p(3, 10.25), control1: p(5.91, 16.75), control2: p(3, 13.84))
            path.addCurve(to: p(9.5, 3.75), control1: p(3, 6.66), control2: p(5.91, 3.75))
            path.addLine(to: p(14.5, 3.75))
            path.addCurve(to: p(21, 10.25), control1: p(18.09, 3.75), control2: p(21, 6.66))
            path.addCurve(to: p(14.5, 16.75), control1: p(21, 13.84), control2: p(18.09, 16.75))
            path.closeSubpath()
        case .bell:
            path.move(to: p(4.25, 17.65))
            path.addLine(to: p(5.75, 10.15))
            path.addCurve(to: p(12, 3.9), control1: p(6.44, 6.72), control2: p(8.72, 3.9))
            path.addCurve(to: p(18.25, 10.15), control1: p(15.28, 3.9), control2: p(17.56, 6.72))
            path.addLine(to: p(19.75, 17.65))
            path.closeSubpath()
            path.move(to: p(9.5, 17.65))
            path.addCurve(to: p(12, 20.15), control1: p(9.5, 19.031), control2: p(10.619, 20.15))
            path.addCurve(to: p(14.5, 17.65), control1: p(13.381, 20.15), control2: p(14.5, 19.031))
        }
        return path
    }
}

/// ✕ that closes a sheet, a page or a card: one look everywhere.
struct CloseCircle: View {
    var body: some View {
        Image(systemName: "xmark").font(.wp(14, weight: .bold)).foregroundStyle(.primary)
            .frame(width: 36, height: 36).background(Theme.sunken, in: Circle())
            .contentShape(Circle())
    }
}

/// ⋯ inside a card or row (a plan, a commute, a flight in My flights): one look everywhere.
struct MoreDots: View {
    var body: some View {
        Image(systemName: "ellipsis").font(.wp(14, weight: .bold)).foregroundStyle(.primary)
            .frame(width: 36, height: 30).background(Theme.sunken, in: .capsule)
            .contentShape(.rect)
    }
}

/// ⋯ at the top of a screen or sheet: the same HeaderIcon on every screen.
struct HeaderMore: View {
    var title: String? = nil
    let actions: () -> [WPAction]
    var body: some View {
        WPMenu(title, actions: actions) { HeaderIcon("ellipsis", size: 18) }
            .buttonStyle(PressStyle(scale: 0.9))
            .accessibilityLabel("More")
    }
}

/// Ask Waypoint, in the same spot as on the website (the chat bubble at the top of each screen). It opens the
/// website's Ask Waypoint (the same rule-based helper and trip planner) in a sheet. Every screen uses this one
/// button, so the bubble looks the same everywhere.
struct AskButton: View {
    @EnvironmentObject private var app: AppState
    @State private var open = false
    @Namespace private var space

    var body: some View {
        Button { show() } label: {
            HeaderGlyph(.ask)
        }
        .buttonStyle(PressStyle(scale: 0.9))
        .sheetSource("ask", in: space)
        .accessibilityLabel("Ask Waypoint")
        .sheet(isPresented: $open) {
            // The chat has its own title, line and ✕ (which closes this sheet), so no second title bar or Done here;
            // a little room on top keeps its title clear of the grab handle.
            AskChat { open = false }
                .safeAreaPadding(.top, 14)
                .background(Theme.background.ignoresSafeArea())
                .presentationDragIndicator(.visible)
                .growsFrom("ask", in: space)
        }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: Demo.motion)) { n in
            if n.object as? String == "ask" { show() }
            if n.object as? String == "ask-close" { open = false }
        }
        #endif
        // The chat's own ✕, or a flight / screen tapped in it: close the sheet and open the app's native screen.
        .onReceive(NotificationCenter.default.publisher(for: .wpCloseAsk)) { n in
            guard open else { return }
            open = false
            if let link = n.userInfo?["open"] as? String, !link.isEmpty {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    app.open(link)
                }
            }
        }
    }

    private func show() {
        AskWeb.shared.prepare(reload: app.webReload)
        open = true
    }
}

/// A row of pill choices, like the website's segmented switches (Flight / Departures / Arrivals / My flights …).
struct ModeSwitch: View {
    let items: [(id: String, label: String)]
    let selected: String
    /// Segment height: 36, or 44 beside a 50 pt box (Routes' Stops beside Date).
    var height: CGFloat = 36
    /// Equal segments (false), or each as wide as its words need with the spare room shared out (true: labels of
    /// very different lengths, like Nonstop / 1 / 2 / 3+).
    var fit = false
    let pick: (String) -> Void
    /// Where the white segment is. It moves the moment a choice is tapped, in its own quick slide, so it never waits
    /// for the page under the switch.
    @State private var shown: String
    /// Where each segment sits in the switch, measured once laid out (FitSegments makes them uneven).
    @State private var spots: [String: CGRect] = [:]
    /// The UIKit copy of the white segment that does a tap's slide (GlidePill).
    @State private var link = PillLink()
    /// That slide is on its way: the SwiftUI segment steps aside until it has landed.
    @State private var gliding = false
    /// The room between the track's edges, once laid out.
    @State private var room: CGFloat = 0
    /// Grows with the iPhone's text size, like every other word.
    @ScaledMetric(relativeTo: .subheadline) private var largest: CGFloat = 15

    /// One text size for the whole switch: the largest at which every label fits, in equal segments or else in ones as
    /// wide as their words (Dec 2026: each label used to shrink by itself, so "Routes" stood beside a smaller "Non-rev
    /// cost").
    private var face: (size: CGFloat, even: Bool) {
        guard room > 0, !items.isEmpty else { return (largest, !fit) }
        var size = largest
        while true {
            let words = items.map { Self.width($0.label, size) + 16 }
            if !fit, (words.max() ?? 0) * CGFloat(words.count) <= room { return (size, true) }
            if words.reduce(0, +) <= room || size <= 11 { return (size, false) }
            size = max(11, size - 0.5)
        }
    }
    private static var measured: [String: CGFloat] = [:]
    private static func width(_ s: String, _ size: CGFloat) -> CGFloat {
        let key = "\(size)|\(s)"
        if let w = measured[key] { return w }
        let w = ceil((s as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: .semibold)]).width)
        measured[key] = w
        return w
    }

    init(items: [(id: String, label: String)], selected: String, height: CGFloat = 36, fit: Bool = false,
         pick: @escaping (String) -> Void) {
        self.items = items
        self.selected = selected
        self.height = height
        self.fit = fit
        self.pick = pick
        _shown = State(initialValue: selected)
    }

    /// The website's segmented switch (Dec 2026 look): the full width of the panels under it, a grey track, and one
    /// white segment that slides to the chosen item.
    ///
    /// The white segment is drawn twice. While the switch rests it is SwiftUI's, so it moves with whatever carries the
    /// switch: the profile menu dropping in, a card rising in (Dec 2026, the user's recording: a UIKit view doesn't
    /// follow SwiftUI's transitions, so the segments sat in their final places while the words slid down to them). A
    /// tap's slide is UIKit's (GlidePill), a Core Animation one run by iPhone's render server, so it keeps moving while
    /// the page under the switch is built (a SwiftUI slide stood still for 2–3 frames then); once it lands, SwiftUI's
    /// segment takes over again on the same spot.
    var body: some View {
        let face = self.face
        let layout = face.even ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(FitSegments())
        let at = items.firstIndex { $0.id == shown } ?? 0
        layout {
            ForEach(items, id: \.id) { item in
                Button {
                    guard item.id != shown else { return }
                    Haptic.select()
                    slide(to: item.id)
                    let id = item.id
                    DispatchQueue.main.async {
                        // The slide goes to the render server first (flush), so it runs while the page under the
                        // switch is being built; committed together with that page, it waited for it.
                        CATransaction.flush()
                        pick(id)
                    }
                } label: {
                    Text(item.label).font(.system(size: face.size, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity).frame(height: height)
                        .foregroundStyle(item.id == shown ? Color.primary : Theme.ink2)
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle(scale: 0.96))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("wp.modeswitch")) } action: { spots[item.id] = $0 }
            }
        }
        .coordinateSpace(.named("wp.modeswitch"))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 }
        .background {
            ZStack {
                GlidePill(link: link, spot: spots[shown], index: at, count: items.count, color: Theme.segmentUI) {
                    gliding = false
                }
                GeometryReader { g in
                    let w = g.size.width / CGFloat(max(items.count, 1))
                    let r = spots[shown] ?? CGRect(x: w * CGFloat(at), y: 0, width: w, height: g.size.height)
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Theme.segment)
                        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX, y: r.midY)
                        .opacity(gliding ? 0 : 1)
                        // Measured for the first time: straight to its spot, even inside the menu's drop-in.
                        .animation(nil, value: spots[shown] == nil)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .padding(3)
        .background(Theme.sunken, in: .rect(cornerRadius: 10))
        .frame(maxWidth: .infinity)
        // The screen changed it (a link, "Find flights" from Anywhere…): slide there too.
        .onChange(of: selected) { _, s in
            if s != shown { slide(to: s) }
        }
        .onAppear { Haptic.warmUp() }
    }

    /// Moves the white segment to item id: the UIKit copy shows up where SwiftUI's segment rests and slides there
    /// (SwiftUI's steps aside meanwhile). Without a slide (Reduce Motion, not on screen) SwiftUI's just moves.
    private func slide(to id: String) {
        let i = items.firstIndex { $0.id == id } ?? 0
        let sliding = link.view?.glide(spot: spots[id], index: i, count: items.count) ?? false
        // No SwiftUI animation for the swap, even when the screen changed `selected` inside one: SwiftUI's segment
        // would fade and slide along beside the UIKit one.
        var t = Transaction(animation: nil)
        t.disablesAnimations = true
        withTransaction(t) {
            gliding = sliding
            shown = id
        }
    }
}

/// The switch's white segment for a tap's slide, in UIKit: a Core Animation spring keeps running while the main
/// thread is busy building the page under the switch. Hidden while the switch rests (SwiftUI draws it then).
private struct GlidePill: UIViewRepresentable {
    let link: PillLink
    /// Where the chosen segment sits, once measured (else an equal share of the width).
    let spot: CGRect?
    let index: Int
    let count: Int
    /// The segment's colour in the chosen theme.
    let color: UIColor
    /// The slide has landed: SwiftUI's segment takes over again.
    let landed: () -> Void
    func makeUIView(context: Context) -> GlidePillView {
        let v = GlidePillView()
        link.view = v
        v.landed = landed
        v.paint(color)
        return v
    }
    func updateUIView(_ v: GlidePillView, context: Context) {
        link.view = v
        v.landed = landed
        v.paint(color)
        v.follow(spot: spot, index: index, count: count)
    }
}

/// ModeSwitch's handle on its white segment (kept in @State, so it's the same box on every redraw).
final class PillLink {
    weak var view: GlidePillView?
}

final class GlidePillView: UIView {
    private let pill = UIView()
    private var spot: CGRect?
    private var index = 0
    private var count = 1
    /// The segment the pill was last put on (nil before the first time).
    private var placedIndex: Int?
    private var laidOut = CGSize.zero
    /// Counts slides, so only the latest one hands back to SwiftUI when it lands.
    private var run = 0
    /// Called when a slide has landed.
    var landed: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        pill.backgroundColor = Theme.segmentUI
        pill.layer.cornerRadius = 8
        pill.layer.cornerCurve = .continuous
        pill.layer.shadowColor = UIColor.black.cgColor
        pill.layer.shadowOpacity = 0.08
        pill.layer.shadowRadius = 2
        pill.layer.shadowOffset = CGSize(width: 0, height: 1)
        pill.isHidden = true
        addSubview(pill)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The segment's colour in the chosen theme (a theme change hands over a new one).
    func paint(_ color: UIColor) {
        if pill.backgroundColor != color { pill.backgroundColor = color }
    }

    /// Where SwiftUI's segment rests: the hidden pill waits on the same spot, so a tap's slide starts from there.
    /// Changes nothing when a slide is already on its way to it.
    func follow(spot s: CGRect?, index i: Int, count n: Int) {
        if placedIndex == i, s == spot, max(n, 1) == count { return }
        spot = s
        index = i
        count = max(n, 1)
        place()
    }

    /// A tap: shows the pill where SwiftUI's segment rests, slides it to item i and calls `landed` once there. false
    /// when there's nothing to slide (not on screen or laid out yet, Reduce Motion): then SwiftUI's segment just moves.
    func glide(spot s: CGRect?, index i: Int, count n: Int) -> Bool {
        let can = placedIndex != nil && placedIndex != i && window != nil && bounds.width > 0
            && !UIAccessibility.isReduceMotionEnabled
        spot = s
        index = i
        count = max(n, 1)
        run += 1
        guard can else {
            pill.isHidden = true
            place()
            return false
        }
        let mine = run
        pill.isHidden = false
        UIView.animate(springDuration: 0.28, bounce: 0.1, initialSpringVelocity: 0, delay: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction], animations: { self.place() }) { [weak self] _ in
            guard let self, self.run == mine else { return }
            self.landed()
            // SwiftUI's segment is back on this spot from the next frame; this one steps aside a moment later, so no
            // frame is ever left without a segment.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self, self.run == mine else { return }
                self.pill.isHidden = true
            }
        }
        return true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Only when the size changes, so a layout pass during a slide doesn't cut it short.
        if bounds.size != laidOut {
            laidOut = bounds.size
            place()
        }
    }

    private func place() {
        guard bounds.width > 0 else { return }
        let w = bounds.width / CGFloat(count)
        let r = spot ?? CGRect(x: w * CGFloat(index), y: 0, width: w, height: bounds.height)
        pill.bounds = CGRect(origin: .zero, size: r.size)
        pill.center = CGPoint(x: r.midX, y: r.midY)
        placedIndex = index
    }
}

/// Segments side by side, each at least as wide as its label needs (words + their padding), with the spare room
/// shared out evenly; only when even that doesn't fit do they all shrink in proportion. A long label ("Nonstop")
/// can't squeeze the short ones ("1", "2", "3+") down to nothing, as flexible frames in an HStack did.
struct FitSegments: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let ideal = sizes.reduce(0) { $0 + $1.width }
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? ideal
        return CGSize(width: width, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let ideals = subviews.map { $0.sizeThatFits(.unspecified).width }
        let total = ideals.reduce(0, +)
        let spare = bounds.width - total
        var x = bounds.minX
        for (i, view) in subviews.enumerated() {
            let w = spare >= 0 ? ideals[i] + spare / CGFloat(subviews.count) : bounds.width * ideals[i] / max(total, 1)
            view.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                       proposal: ProposedViewSize(width: w, height: bounds.height))
            x += w
        }
    }
}

/// A row of buttons that spans the whole width, so its edges line up with the card above it (Dec 2026, the user:
/// Home's shortcuts stopped short of the board's right edge). Equal widths when every button's words fit in an equal
/// share; otherwise a button that needs more keeps the width its words need and the others share what's left evenly
/// (the website does the same with flex: 1 1 0 and min-width: max-content). Its ideal width is the buttons' own widths
/// plus the gaps, so a ViewThatFits around it can still switch to shorter words when even those don't fit.
/// The buttons must stretch to the width they're given (.frame(maxWidth: .infinity) inside their background).
struct FillRow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let ideal = sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(subviews.count - 1, 0))
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? ideal
        return CGSize(width: width, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let ideals = subviews.map { $0.sizeThatFits(.unspecified).width }
        let room = max(bounds.width - spacing * CGFloat(subviews.count - 1), 0)
        let total = ideals.reduce(0, +)
        var widths = ideals
        if total > room {
            // Even the words don't fit (very large text): every button shrinks in proportion.
            widths = ideals.map { room * $0 / max(total, 1) }
        } else {
            // Equal shares; a button whose words need more keeps that, and the rest share what's left.
            var open = Array(ideals.indices)
            var left = room
            while !open.isEmpty {
                let share = left / CGFloat(open.count)
                let wide = open.filter { ideals[$0] > share }
                if wide.isEmpty {
                    for i in open { widths[i] = share }
                    break
                }
                for i in wide { widths[i] = ideals[i]; left -= ideals[i] }
                open.removeAll { wide.contains($0) }
            }
        }
        var x = bounds.minX
        for (i, view) in subviews.enumerated() {
            view.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                       proposal: ProposedViewSize(width: widths[i], height: bounds.height))
            x += widths[i] + spacing
        }
    }
}

/// Waypoint's own buttons, used everywhere instead of the system's Liquid Glass (Dec 2026, the user asked for the
/// app's look): filled blue for the main action, a quiet grey tile with a thin edge for the rest.
struct WPButtonStyle: ButtonStyle {
    var prominent = false
    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, prominent: prominent)
    }
    private struct Face: View {
        let configuration: Configuration
        let prominent: Bool
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(prominent ? Color.white : Color.accentColor)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .frame(minHeight: 42)
                .background(prominent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Theme.sunken),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(prominent ? Color.clear : Theme.line))
                .opacity(enabled ? (configuration.isPressed ? 0.85 : 1) : 0.45)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.wpSpring, value: configuration.isPressed)
        }
    }
}
extension ButtonStyle where Self == WPButtonStyle {
    static var wp: WPButtonStyle { WPButtonStyle() }
    static var wpProminent: WPButtonStyle { WPButtonStyle(prominent: true) }
}

/// ModeSwitch for any value (replaces the system's segmented Picker).
struct WPSegmented<T: Hashable>: View {
    @Binding var selection: T
    let items: [(T, String)]
    /// How what depends on it changes: a short fade by default (the cost estimate's numbers roll). nil where it swaps a
    /// list or a form (Requests' All flights / My requests, a flight's legs): that changes at once, so two lists never
    /// show faded over each other.
    var animation: Animation? = .wpQuick
    var body: some View {
        ModeSwitch(items: items.enumerated().map { (id: String($0.offset), label: $0.element.1) },
                   selected: String(items.firstIndex { $0.0 == selection } ?? 0)) { id in
            if let i = Int(id), items.indices.contains(i) { withAnimation(animation) { selection = items[i].0 } }
        }
    }
}

/// The icon at the start of a settings row (Settings' list and panels, the profile menu): in Classic a thin grey
/// outline symbol on a soft grey tile, like the user's Settings mock-up (Dec 2026: the list had coloured iPhone-style
/// tiles and the rows below it blue ones, so the same row looked different from screen to screen); Midnight and Sand
/// tint it; Colorful (the user asked for coloured icons like iPhone's Settings) gives each a white symbol on a tile of
/// its own colour, the same colour on every screen (IconPaint). Pass outline symbols, never .fill ones: Colorful picks
/// the filled ones itself. Sign out is red in every theme.
struct RowIcon: View {
    let symbol: String
    var danger = false
    static let size: CGFloat = 30
    /// Tile plus the gap after it: where a row's text starts, and where the line between rows starts.
    static let textInset: CGFloat = size + 14

    /// In the chosen theme (IconTile, Themes.swift): Colorful puts a white symbol on a tile of its own colour.
    var body: some View {
        IconTile(symbol: symbol, danger: danger, look: Look.current, size: Self.size)
            .accessibilityHidden(true)
    }
}

/// The line between settings rows: starts where the rows' text starts, like iPhone's own lists.
struct RowDivider: View {
    var body: some View {
        Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, RowIcon.textInset)
    }
}

/// A tappable row inside a card (Settings, the profile menu): icon tile, title (and an optional line under it), value,
/// chevron. danger = red (Sign out).
struct CardRow: View {
    let icon: String
    let title: String
    var detail: String? = nil
    var value: String? = nil
    var danger = false
    var chevron = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                RowIcon(symbol: icon, danger: danger)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.wp(16.5)).foregroundStyle(danger ? Theme.bad : Color.primary)
                    if let detail { Text(detail).font(.footnote).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 8)
                if let value { Text(value).font(.wp(16)).foregroundStyle(Theme.ink2).lineLimit(1) }
                if chevron { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// A switch row lined up with CardRow: icon tile, words, then the switch.
struct ToggleRow: View {
    let icon: String
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            RowIcon(symbol: icon)
            Toggle(isOn: $isOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.wp(16.5))
                    if let detail { Text(detail).font(.footnote).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true) }
                }
            }
        }
        .frame(minHeight: 44)
    }
}

/// A rounded input box like the website's (50 pt tall, a tint of the card).
extension View {
    func fieldBox() -> some View {
        padding(.horizontal, 14).frame(minHeight: 50)
            .background(Color.secondary.opacity(0.1), in: .rect(cornerRadius: 16))
    }
}

extension Animation {
    /// The app's one spring: quick, smooth and without a wobble (the website's --spring).
    static let wpSpring = Animation.spring(response: 0.42, dampingFraction: 0.86)
    /// Switches (the sliding white segment, Stops): quicker than wpSpring, still no wobble.
    static let wpSnappy = Animation.spring(response: 0.28, dampingFraction: 0.9)
    /// What changes under a switch: a short fade.
    static let wpQuick = Animation.easeOut(duration: 0.18)
}

/// The page under a switch changes at once, like iPhone's own segmented controls: the white segment slides, the page
/// just swaps (Dec 2026, from the user's screen recording: the old page went at once and the new one faded up from
/// nothing, so the space under the switch blinked empty for a few frames). No cross-fade either, even when the change
/// comes inside an animation. Use as .swapIn().id(mode): the id has to come after it.
private struct SwapIn: ViewModifier {
    func body(content: Content) -> some View { content.transition(.identity) }
}

extension View {
    func swapIn() -> some View { modifier(SwapIn()) }
}

// MARK: - Text that grows with the iPhone's setting

extension Font {
    /// A size that follows Settings → Display & Text Size → Larger Text (Dec 2026), up to 35% larger than drawn (the
    /// website's cap), so the screens keep their shape; smaller settings shrink it a little. For the designed sizes
    /// that used to be fixed (.system(size:)).
    static func wp(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: TextScale.scaled(size), weight: weight, design: design)
    }
}

enum TextScale {
    static func scaled(_ size: CGFloat) -> CGFloat {
        let s = UIFontMetrics.default.scaledValue(for: size) / size
        return (size * min(1.35, max(0.88, s))).rounded(.toNearestOrAwayFromZero)
    }
}

extension View {
    /// A Form or List in the app's colours: the page colour behind the rows and a solid sheet (no grey system
    /// background or Liquid Glass behind it).
    func wpForm() -> some View {
        scrollContentBackground(.hidden)
            .background(Theme.background)
            .presentationBackground(Theme.background)
    }
}
