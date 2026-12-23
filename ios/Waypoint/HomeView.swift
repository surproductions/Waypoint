import SwiftUI
import UIKit

/// The tabs, switched by the Departure dock (the website's dark tab bar) instead of the system tab bar. Every tab is native; the website's extra pages (Settings,
/// Explore, Anywhere / Shared loads / Cost) open inside the app as WebTab.
///
/// Kept light on purpose (Dec 2026, from the user's screen recording of stutters): it watches the tab (TabState, not
/// AppState, so a switch doesn't redraw every page), and whether the dock steps aside (scrolling, the profile menu)
/// lives in DockModel, watched only by DockLayer, so that redraws the dock and nothing else.
struct MainView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var tabs: TabState
    @State private var askNotifications = false
    /// The dock and flight bar step aside while the keyboard is up, so they never sit on top of a search box.
    @State private var keyboardUp = false
    /// Tucked away while scrolling down (dockFollowsScroll in Screen.swift), back when scrolling up. Held, not
    /// watched, here: only DockLayer redraws when it changes.
    @State private var dock = DockModel()
    /// The bar's flight's live landing time, from the flight cache (Dec 2026, round 4; no lookups of its own): a delayed
    /// flight keeps its bar until it really lands (it went at the timetable's landing). Key: FlightRef.id.
    @State private var liveEnd: [String: Double] = [:]
    /// Bumped when the bar should come (24 h before departure) or go (landing), so it does even when nothing else
    /// redraws the tabs.
    @State private var barClock = 0

    /// When the bar's flight lands: live when known, else the timetable's.
    private var barEnd: Double? {
        guard let s = app.nextSeg, let dep = s.depAbs else { return nil }
        return liveEnd[s.ref.id] ?? s.arrAbs ?? dep
    }

    /// When the bar comes and goes.
    private var barTimes: [Double]? {
        guard let dep = app.nextSeg?.depAbs, let end = barEnd else { return nil }
        return [dep - 24 * 3600 * 1000, end]
    }

    /// The flight bar shows from 24 h before Home's next first-choice flight until it lands, on every tab but Home.
    private var barSeg: Segment? {
        _ = barClock // read here, so a bump redraws the tabs' frame
        guard tabs.tab != .home, let s = app.nextSeg, let dep = s.depAbs, let end = barEnd else { return nil }
        let now = Date().timeIntervalSince1970 * 1000
        return dep - now < 24 * 3600 * 1000 && end > now ? s : nil
    }

    /// Reads the bar's flight's landing time from the last report this session (only a change is written).
    private func readLiveEnd() async {
        var ends: [String: Double] = [:]
        if let s = app.nextSeg, let a = await FlightCache.shared.peek(s.ref)?.arrAbs { ends[s.ref.id] = a }
        if ends != liveEnd { liveEnd = ends }
    }

    var body: some View {
        TabView(selection: $tabs.tab) {
            Tab("Home", systemImage: "house.fill", value: AppTab.home) { HomeView().toolbar(.hidden, for: .tabBar) }
            Tab("Routes", systemImage: "point.topleft.down.to.point.bottomright.curvepath.fill", value: AppTab.routes) {
                RoutesView().toolbar(.hidden, for: .tabBar)
            }
            Tab("Flights", systemImage: "airplane", value: AppTab.flights) { FlightsView().toolbar(.hidden, for: .tabBar) }
            Tab("Map", systemImage: "map.fill", value: AppTab.map) { MyMapView().toolbar(.hidden, for: .tabBar) }
            Tab("Requests", systemImage: "bubble.left.and.bubble.right.fill", value: AppTab.requests) {
                RequestsView().toolbar(.hidden, for: .tabBar)
            }
        }
        // The Departure dock (the website's tab bar) instead of the system one: room for it at the end of every page
        // (dockRoom, added by each page's ScrollView: a safeAreaInset here doesn't reach the pages inside the tabs),
        // the dock itself stays at the bottom (the keyboard covers it rather than pushing it up).
        .background(TabBarHider())
        // The same object every time, so pages reading it don't redraw when this view does.
        .environment(\.dock, dock)
        .environment(\.dockRoom, keyboardUp ? 0 : barSeg == nil ? 66 : 124)
        .overlay(alignment: .bottom) {
            DockLayer(dock: dock, tab: $tabs.tab, bar: barSeg, hidden: keyboardUp) { s in
                app.openFlight = s.ref
                tabs.tab = .flights
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            withAnimation(.easeOut(duration: 0.2)) { keyboardUp = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(.wpSpring) { keyboardUp = false }
        }
        .sheet(isPresented: $askNotifications) { NotificationPrompt() }
        // A new tab starts with the dock showing. Feature counts: the tab that's showing (named like the website's tabs).
        .onChange(of: tabs.tab, initial: true) { _, t in
            dock.set(away: false)
            let name: [AppTab: String] = [.home: "plan", .flights: "flight", .routes: "routes", .map: "map", .requests: "requests"]
            if let n = name[t] { Usage.track("tab:\(n)") }
        }
        .onAppear { UsageQueue.shared.opened() }
        // "What did you see?" after Check loads (Seen.swift), over whichever tab is showing.
        .seenHost(0)
        // The bar's flight's live landing time: read when the flight changes and whenever a report for it comes in
        // (Home's rows, the bar's own first look). No lookups here.
        .task(id: app.nextSeg) { await readLiveEnd() }
        .onReceive(NotificationCenter.default.publisher(for: .wpFlightCached)) { n in
            guard let s = app.nextSeg, (n.object as? String) == "\(s.flight)|\(s.date)" else { return }
            Task { await readLiveEnd() }
        }
        // Brings the bar in 24 h before departure and takes it away at landing (one sleep to the next of the two).
        .task(id: barTimes) {
            while !Task.isCancelled, let t = barTimes {
                let now = Date().timeIntervalSince1970 * 1000
                guard let next = t.filter({ $0 > now }).min() else { return }
                try? await Task.sleep(for: .milliseconds(Int(next - now) + 500))
                guard !Task.isCancelled else { return }
                barClock += 1
            }
        }
        .task {
            // First open after signing in: explain notifications, then iPhone asks (once).
            let asked = UserDefaults.standard.bool(forKey: Notifications.askedKey)
            if !asked, await Notifications.shared.status() == .notDetermined {
                try? await Task.sleep(for: .seconds(1))
                askNotifications = true
            }
        }
    }
}

/// Whether the dock steps aside. Its own object, handed down as the environment's dock and watched only by
/// DockLayer: these used to be MainView state and AppState.hideDock, and every change redrew the tabs and every page
/// watching AppState (a hitch when the profile menu closed, and while scrolling).
@MainActor
final class DockModel: ObservableObject {
    /// Tucked away while scrolling down a page (dockFollowsScroll).
    @Published private(set) var away = false
    /// Hidden while Home's profile menu is open.
    @Published private(set) var hidden = false
    func set(away a: Bool) {
        guard a != away else { return }
        withAnimation(.wpSpring) { away = a }
    }
    func set(hidden h: Bool) {
        guard h != hidden else { return }
        withAnimation(.wpSpring) { hidden = h }
    }
}

/// The dock and the flight bar above it, at the bottom of every tab.
private struct DockLayer: View {
    @ObservedObject var dock: DockModel
    @Binding var tab: AppTab
    let bar: Segment?
    /// The keyboard is up.
    let hidden: Bool
    let openBar: (Segment) -> Void

    var body: some View {
        let away = hidden || dock.hidden || dock.away
        VStack(spacing: 8) {
            if let s = bar {
                DockFlightBar(seg: s) { openBar(s) }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            Dock(tab: $tab, active: !away, look: Look.current)
                .frame(height: 62).frame(maxWidth: 440)
                .padding(.horizontal, 12).padding(.bottom, 2)
        }
        // The flight bar comes and goes with the tab (it doesn't show on Home); the tab itself now switches without
        // an animation, so the bar brings its own.
        .animation(.wpSpring, value: bar != nil)
        // Always built and slid below the screen's edge when it steps aside: a dock made afresh each time it came back
        // cost a frame as the profile menu closed.
        .offset(y: away ? 220 : 0)
        .opacity(away ? 0 : 1)
        .allowsHitTesting(!away)
        .accessibilityHidden(away)
        .ignoresSafeArea(.keyboard)
    }
}

/// The website's Departure dock: a dark floating bar; the tab you're on sits on a light tile with its name, and
/// the tile glides to the next tab.
///
/// Drawn by UIKit (DockView) so the glide is a Core Animation one, run by iPhone's render server (Dec 2026, from the
/// user's screen recording): a SwiftUI animation stood still for 2–3 frames while the next tab's page was being set
/// up, so the tile waited before it moved. Now the tile moves the moment you tap, and the page swaps on the next turn
/// of the run loop.
struct Dock: UIViewRepresentable {
    @Binding var tab: AppTab
    /// false while the dock is tucked away (scrolling, the profile menu, the keyboard): no taps then.
    var active = true
    /// The chosen theme: the dock's colours (Colorful gives every tab its own).
    var look: Look = .classic

    final class Coordinator {
        var tab: Binding<AppTab>?
        /// The tab just tapped, until the page has switched to it (the dock doesn't slide back meanwhile).
        var pending: AppTab?
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> DockView {
        let v = DockView(selected: DockView.items.firstIndex { $0.tab == tab } ?? 0, look: look)
        let c = context.coordinator
        v.onPick = { t in
            c.pending = t
            // The dock's slide is already set up; the page follows on the next turn of the run loop.
            DispatchQueue.main.async {
                // Hand the slide to the render server now (flush), before the page is built: committed together with
                // the new page, it waited for it.
                CATransaction.flush()
                guard let b = c.tab else { c.pending = nil; return }
                if b.wrappedValue != t { b.wrappedValue = t }
                // Done, unless another tab was tapped meanwhile (that one is still on its way).
                if c.pending == t { c.pending = nil }
            }
        }
        return v
    }

    func updateUIView(_ v: DockView, context: Context) {
        let c = context.coordinator
        c.tab = $tab
        v.isUserInteractionEnabled = active
        v.wear(look)
        if let p = c.pending {
            guard p == tab else { return }
            c.pending = nil
        }
        // A switch from somewhere else (the flight bar, a link): slide there too.
        v.select(DockView.items.firstIndex { $0.tab == tab } ?? 0, animated: true)
    }
}

/// The dock itself: the dark board, the grey icons, the light tile, and on top the dark icons and names, seen only
/// through the tile (a mask that moves with it), so whatever the tile passes over turns dark at once and nothing
/// fades through grey on the way. The colours are the theme's (DockStyle, Themes.swift): in Colorful every tab has
/// its own, bright on the board and a deeper tile with white words when chosen, and the tile changes colour as it
/// glides.
final class DockView: UIView {
    struct Item { let tab: AppTab; let label: String; let icon: String }
    static let items: [Item] = [
        Item(tab: .home, label: "Home", icon: "house.fill"),
        Item(tab: .routes, label: "Routes", icon: "point.topleft.down.to.point.bottomright.curvepath.fill"),
        Item(tab: .flights, label: "Flights", icon: "airplane"),
        Item(tab: .map, label: "Map", icon: "map.fill"),
        Item(tab: .requests, label: "Requests", icon: "bubble.left.and.bubble.right.fill"),
    ]
    var onPick: (AppTab) -> Void = { _ in }
    private(set) var selected: Int

    private let board = UIView()
    private let tile = UIView()
    private let ink = UIView()
    private let seeThrough = UIView()
    private var dims: [UIImageView] = []
    private var darks: [UIImageView] = []
    private var names: [UILabel] = []
    private var pressed: Int?
    private var laidOut = CGSize.zero
    private lazy var axItems: [DockItemElement] = Self.items.indices.map { i in
        let e = DockItemElement(accessibilityContainer: self)
        e.accessibilityLabel = Self.items[i].label
        e.activate = { [weak self] in self?.choose(i) }
        return e
    }

    private static let pad: CGFloat = 6
    private static let gap: CGFloat = 2
    private static let side: CGFloat = 16
    private static let between: CGFloat = 7

    /// The theme the dock is wearing, and its colours.
    private var look: Look
    private var style: DockStyle

    init(selected: Int, look: Look) {
        self.selected = selected
        self.look = look
        style = look.palette.dock
        super.init(frame: .zero)
        isMultipleTouchEnabled = false
        // The board's shadow follows its rounded shape (shadowPath, set in layoutSubviews), so it costs nothing per frame.
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 16
        layer.shadowOffset = CGSize(width: 0, height: 8)
        board.backgroundColor = style.board
        board.layer.cornerRadius = 22
        board.layer.cornerCurve = .continuous
        board.layer.borderWidth = 1
        board.layer.borderColor = UIColor(white: 1, alpha: 0.06).cgColor
        board.isUserInteractionEnabled = false
        addSubview(board)
        let symbol = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        let font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .semibold), maximumPointSize: 20)
        for (i, item) in Self.items.enumerated() {
            let image = UIImage(systemName: item.icon, withConfiguration: symbol)
            let dim = UIImageView(image: image)
            dim.tintColor = style.dim[i]
            dims.append(dim)
            addSubview(dim)
            let dark = UIImageView(image: image)
            dark.tintColor = style.ink[i]
            darks.append(dark)
            let name = UILabel()
            name.text = item.label
            name.font = font
            name.adjustsFontForContentSizeCategory = true
            name.textColor = style.ink[i]
            name.lineBreakMode = .byTruncatingTail
            names.append(name)
        }
        tile.backgroundColor = style.tile[selected]
        tile.layer.cornerRadius = 16
        tile.layer.cornerCurve = .continuous
        tile.isUserInteractionEnabled = false
        addSubview(tile)
        ink.isUserInteractionEnabled = false
        darks.forEach { ink.addSubview($0) }
        names.forEach { ink.addSubview($0) }
        for (i, name) in names.enumerated() { name.alpha = i == selected ? 1 : 0 }
        seeThrough.backgroundColor = .black
        seeThrough.layer.cornerRadius = 16
        seeThrough.layer.cornerCurve = .continuous
        ink.mask = seeThrough
        addSubview(ink)
        NotificationCenter.default.addObserver(self, selector: #selector(textSizeChanged),
                                               name: UIContentSizeCategory.didChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Puts on a theme's colours (a short cross-fade, like the rest of the app).
    func wear(_ new: Look) {
        guard new != look else { return }
        look = new
        style = new.palette.dock
        let paint = {
            self.board.backgroundColor = self.style.board
            for i in Self.items.indices {
                self.dims[i].tintColor = self.style.dim[i]
                self.darks[i].tintColor = self.style.ink[i]
                self.names[i].textColor = self.style.ink[i]
            }
            self.tile.backgroundColor = self.style.tile[self.selected]
        }
        guard window != nil, !UIAccessibility.isReduceMotionEnabled else { return paint() }
        UIView.transition(with: self, duration: 0.3, options: [.transitionCrossDissolve, .allowUserInteraction,
                                                               .beginFromCurrentState], animations: paint)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { Haptic.warmUp() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        board.frame = bounds
        ink.frame = bounds
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 22).cgPath
        // Only when the size changes: SwiftUI lays this view out again now and then, and placing everything again
        // then would cut a slide short.
        if bounds.size != laidOut {
            laidOut = bounds.size
            place()
        }
    }

    @objc private func textSizeChanged() {
        // After the names have taken their new size.
        DispatchQueue.main.async { self.place() }
    }

    /// Moves the tile to item i: the tile, the icons and the names glide (a spring, in Core Animation); the old name
    /// fades out quickly and the new one is revealed as the tile arrives.
    func select(_ i: Int, animated: Bool) {
        guard i != selected, Self.items.indices.contains(i) else { return }
        let old = selected
        selected = i
        guard animated, window != nil, bounds.width > 0, !UIAccessibility.isReduceMotionEnabled else {
            for (n, name) in names.enumerated() { name.alpha = n == i ? 1 : 0 }
            tile.backgroundColor = style.tile[i]
            place()
            return
        }
        UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut],
                       animations: { self.names[old].alpha = 0 }, completion: nil)
        UIView.animate(withDuration: 0.22, delay: 0.04, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut],
                       animations: { self.names[i].alpha = 1 }, completion: nil)
        UIView.animate(springDuration: 0.42, bounce: 0.16, initialSpringVelocity: 0, delay: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction], animations: {
            self.place()
            // Colorful: the tile takes on the colour of the tab it glides to.
            self.tile.backgroundColor = self.style.tile[i]
        }, completion: nil)
    }

    /// Where each item sits when `sel` is chosen: the chosen one as wide as its icon and name, the others sharing
    /// the rest evenly.
    private func spots(for sel: Int) -> [CGRect] {
        let area = bounds.insetBy(dx: Self.pad, dy: Self.pad)
        let n = Self.items.count
        guard area.width > 0, Self.items.indices.contains(sel) else { return Array(repeating: .zero, count: n) }
        let icon = dims[sel].image?.size.width ?? 20
        let want = min(Self.side * 2 + icon + Self.between + names[sel].intrinsicContentSize.width, area.width * 0.5)
        let rest = max(0, (area.width - want - Self.gap * CGFloat(n - 1)) / CGFloat(n - 1))
        var x = area.minX
        return (0..<n).map { i in
            let w = i == sel ? want : rest
            defer { x += w + Self.gap }
            return CGRect(x: x, y: area.minY, width: w, height: area.height)
        }
    }

    /// Puts everything where it belongs for `selected` (inside an animation block, everything glides there).
    private func place() {
        guard bounds.width > 0 else { return }
        let spots = spots(for: selected)
        for i in Self.items.indices {
            let r = spots[i]
            let icon = dims[i].image?.size ?? CGSize(width: 20, height: 20)
            let room = max(0, r.width - Self.side * 2 - icon.width - Self.between)
            let name = CGSize(width: min(names[i].intrinsicContentSize.width, i == selected ? room : .greatestFiniteMagnitude),
                              height: names[i].intrinsicContentSize.height)
            let x = i == selected ? r.midX - (icon.width + Self.between + name.width) / 2 + icon.width / 2 : r.midX
            let center = CGPoint(x: x, y: r.midY)
            for v in [dims[i], darks[i]] {
                v.bounds = CGRect(origin: .zero, size: icon)
                v.center = center
            }
            names[i].bounds = CGRect(origin: .zero, size: name)
            names[i].center = CGPoint(x: x + icon.width / 2 + Self.between + name.width / 2, y: r.midY)
        }
        let t = spots[selected]
        for v in [tile, seeThrough] {
            v.bounds = CGRect(origin: .zero, size: t.size)
            v.center = CGPoint(x: t.midX, y: t.midY)
        }
    }

    // MARK: Taps (a press shrinks the icon a little, like the other buttons; letting go on the same item picks it)

    private func item(at p: CGPoint) -> Int? {
        guard bounds.insetBy(dx: -8, dy: -16).contains(p) else { return nil }
        let spots = spots(for: selected)
        return spots.firstIndex { p.x < $0.maxX + Self.gap / 2 } ?? spots.indices.last
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let p = touches.first?.location(in: self), let i = item(at: p) else { return }
        pressed = i
        squeeze(i, 0.92)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let i = pressed, let p = touches.first?.location(in: self), item(at: p) != i else { return }
        squeeze(i, 1)
        pressed = nil
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let i = pressed else { return }
        squeeze(i, 1)
        pressed = nil
        if let p = touches.first?.location(in: self), item(at: p) == i { choose(i) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let i = pressed { squeeze(i, 1) }
        pressed = nil
    }

    private func squeeze(_ i: Int, _ scale: CGFloat) {
        UIView.animate(springDuration: 0.25, bounce: 0.4, initialSpringVelocity: 0, delay: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction], animations: {
            let t = scale == 1 ? CGAffineTransform.identity : CGAffineTransform(scaleX: scale, y: scale)
            self.dims[i].transform = t
            self.darks[i].transform = t
            self.names[i].transform = t
        }, completion: nil)
    }

    private func choose(_ i: Int) {
        guard i != selected else { return }
        Haptic.select()
        select(i, animated: true)
        onPick(Self.items[i].tab)
    }

    // MARK: VoiceOver: five buttons, the chosen one marked selected.

    override var accessibilityElements: [Any]? {
        get {
            let spots = spots(for: selected)
            for (i, e) in axItems.enumerated() {
                e.accessibilityTraits = i == selected ? [.button, .selected] : .button
                e.accessibilityFrameInContainerSpace = spots[i]
            }
            return axItems
        }
        set {}
    }
}

final class DockItemElement: UIAccessibilityElement {
    var activate: () -> Void = {}
    override func accessibilityActivate() -> Bool { activate(); return true }
}

/// Hides the system tab bar (the dock replaces it); checked again on every layout, since iPhone can bring it back.
private struct TabBarHider: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { HiderView() }
    func updateUIView(_ v: UIView, context: Context) { (v as? HiderView)?.hide() }
    final class HiderView: UIView {
        override func didMoveToWindow() { super.didMoveToWindow(); hide(); DispatchQueue.main.async { self.hide() } }
        override func layoutSubviews() { super.layoutSubviews(); hide() }
        func hide() {
            guard let root = window?.rootViewController else { return }
            func walk(_ vc: UIViewController) {
                if let t = vc as? UITabBarController {
                    PageSlide.tabs = t
                    if !t.tabBar.isHidden { t.tabBar.isHidden = true }
                }
                vc.children.forEach(walk)
            }
            walk(root)
        }
    }
}

struct HomeView: View {
    @EnvironmentObject private var app: AppState
    /// The dock hides while the profile menu is open.
    @Environment(\.dock) private var dock
    @State private var openTrips: Set<String> = []
    @AppStorage("wp.tripsExpanded") private var tripsExpanded = false
    @State private var plans: [Plan] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var showBell = false
    @State private var unread = 0
    @State private var weather: [String: TripWx] = [:]
    @AppStorage("wp.theme") private var theme = "system"
    @AppStorage(Clock.key) private var clock = "12"
    @State private var showNotifications = false
    @State private var confirmSignOut = false
    @State private var showProfile = false
    /// The profile menu is built a moment after Home opens (or on the first tap), then only moved (ProfileDrop).
    @State private var profileBuilt = false
    @State private var avatarSpot = AvatarSpot()
    @Namespace private var headerSpace
    @State private var path: [FlightRef] = []
    @State private var selecting = false
    @State private var showFlown = false
    @ObservedObject private var beta = Beta.shared
    @ObservedObject private var commutes = Commutes.shared
    @AppStorage("wp.homeAirport") private var homeAirport = ""
    /// The newest first choice that landed ("ATL|<ms>"), kept on this iPhone for "Get me home" (landed trips leave Home).
    @AppStorage("wp.lastLanded") private var lastLanded = ""
    @AppStorage(Beta.welcomeKey) private var welcomeSeen = false
    @AppStorage(Beta.surveyLaterKey) private var surveyLater: Double = 0
    @AppStorage(Notifications.askedKey) private var notifyAsked = false
    /// The welcome card: a flight on Home that landed within the hour.
    @State private var welcome: Welcome?
    /// When first choices in their live window really land, from the flight cache (Dec 2026, round 4; no lookups of
    /// its own): a delayed flight stays the next one, on the board, the dock's bar and the widget, until it lands,
    /// like the website's nextFlightOf. Key: FlightRef.id.
    @State private var liveEnds: [String: Double] = [:]

    /// The survey card: open, not answered, and "Later" was more than 3 days ago.
    private var showSurveyCard: Bool {
        beta.surveyOpen && !beta.answered && Date().timeIntervalSince1970 - surveyLater > 3 * 86400
    }

    private var upcoming: [Plan] {
        let cutoff = Day.iso.string(from: Date().addingTimeInterval(-86400))
        return plans.filter { $0.lastDate >= cutoff }.sorted { $0.firstDate < $1.firstDate }
    }

    /// When a first choice lands: its live landing time when Home has one, else the timetable's.
    private func landsAt(_ s: Segment) -> Double? { liveEnds[s.ref.id] ?? s.arrAbs }

    /// Reads the live landing times of first choices that were looked up this session (only changes are written).
    /// Not only in the live window: a flight delayed past it keeps its last report's landing time.
    private func readLiveEnds() async {
        var ends: [String: Double] = [:]
        for s in upcoming.compactMap({ $0.options.first }).flatMap(\.segments) {
            if let a = await FlightCache.shared.peek(s.ref)?.arrAbs { ends[s.ref.id] = a }
        }
        if ends != liveEnds { liveEnds = ends }
    }

    /// First choices still to land, soonest first (six at most): the next-flight widget's list.
    private var widgetSegments: [Segment] {
        let now = Date().timeIntervalSince1970 * 1000
        return Array(upcoming.compactMap { $0.options.first }.flatMap(\.segments)
            .filter { s in s.depAbs.map { (landsAt(s) ?? $0 + 3 * 3_600_000) > now } ?? false }
            .sorted { ($0.depAbs ?? 0) < ($1.depAbs ?? 0) }
            .prefix(6))
    }

    private var widgetKey: String {
        widgetSegments.map { s in
            // The seats seen (or Got on) are on the widget too: new numbers write it again.
            let n = Seen.shared.numbers(s.seat())
            let seen = n.map { "\($0.open)/\($0.ahead ?? -1)/\($0.party)/\(Int($0.at))" } ?? ""
            return "\(s.flight)|\(s.date)|\(s.dep)|\(s.time ?? "")|\(seen)|\(Marks.get(s) ?? "")"
        }
        .joined(separator: ",") + (Clock.is24 ? "|24" : "|12")
    }

    /// Hands Home's next first choices to the widget (NextFlights only reloads it when something changed).
    private func writeWidget() async {
        guard loaded else { return }
        var list: [NextFlight] = []
        for s in widgetSegments {
            guard let dep = s.depAbs else { continue }
            let leg = await FlightCache.shared.peek(s.ref)
            let depCity = await Airports.shared.get(s.dep)?.city
            let arrCity = await Airports.shared.get(s.arr)?.city
            var f = NextFlight(flight: s.flight, dep: s.dep, arr: s.arr, depCity: depCity, arrCity: arrCity, date: s.date,
                               depTime: leg?.depBest ?? s.time, arrTime: leg?.arrBest ?? s.arrTime,
                               depAbs: leg?.depAbs ?? dep, arrAbs: leg?.arrAbs ?? s.arrAbs, gate: leg?.gates?.depGate,
                               boardLead: boardingLead(leg?.aircraft?.type ?? leg?.aircraft?.name ?? s.aircraft))
            let seat = s.seat(leg)
            f.seats = Seen.shared.numbers(seat)
            f.est = seat.guess.rawValue
            f.got = Marks.get(s) == "on" ? true : nil
            list.append(f)
        }
        NextFlights.save(list, is24: Clock.is24)
    }

    /// What the reminders to check loads depend on: the plans of each trip, your last look, Got on, the time format.
    private var remindKey: String {
        upcoming.map { p in
            let first = p.options.first?.segments.first
            let looked = first.flatMap { Seen.shared.mine($0.seat().id) }.map { String(Int($0.at)) } ?? ""
            let mark = first.flatMap { s in Marks.get(s) } ?? ""
            let flights = p.options.compactMap(\.segments.first).map { "\($0.flight)|\($0.date)|\($0.time ?? "")" }
            return flights.joined(separator: ">") + "|" + looked + "|" + mark
        }
        .joined(separator: ",") + (Clock.is24 ? "|24" : "|12") + (loaded ? "|loaded" : "")
    }

    /// Hands the first choices still to leave to LookAgain, which sets the reminders on this iPhone. Live times and gates
    /// come from lookups Home already made.
    private func planReminders() async {
        guard loaded else { return }
        let now = Date().timeIntervalSince1970 * 1000
        var list: [LookAgain.Flight] = []
        for p in upcoming {
            guard let s = p.options.first?.segments.first, let dep = s.depAbs, Marks.get(s) == nil else { continue }
            let leg = await FlightCache.shared.peek(s.ref)
            let at = leg?.depAbs ?? dep
            guard at > now, leg?.phase != "cancelled" else { continue }
            var backups: [LookAgain.Backup] = []
            for b in p.options.dropFirst().compactMap(\.segments.first) {
                guard let d = b.depAbs else { continue }
                let l = await FlightCache.shared.peek(b.ref)
                if l?.phase == "cancelled" { continue }
                backups.append(LookAgain.Backup(flight: b.flight, time: l?.depBest ?? b.time, depAbs: l?.depAbs ?? d))
            }
            list.append(LookAgain.Flight(flight: s.flight, date: s.date, dep: s.dep, arr: s.arr, time: leg?.depBest ?? s.time, depAbs: at,
                                         offset: TimeZoneNote.offset(date: s.date, time: s.time, abs: dep), gate: leg?.gates?.depGate,
                                         lookedAt: Seen.shared.mine(s.seat().id)?.at, backups: backups))
        }
        await LookAgain.plan(list)
    }

    /// The next flight among first choices (still to leave, or in the air), for the board.
    private var nextFlight: Segment? {
        let now = Date().timeIntervalSince1970 * 1000
        return upcoming.compactMap { $0.options.first }.flatMap(\.segments)
            .filter { s in s.depAbs.map { (landsAt(s) ?? $0) > now } ?? false }
            .min { ($0.depAbs ?? 0) < ($1.depAbs ?? 0) }
    }

    /// This week (leaving in the next 7 days), Later, and Recently flown (every flight in the trip landed over an hour ago).
    private var groups: (week: [Plan], later: [Plan], flown: [Plan]) {
        let now = Date().timeIntervalSince1970 * 1000
        let weekEnd = Day.iso.string(from: Date().addingTimeInterval(7 * 86400))
        var week: [Plan] = [], later: [Plan] = [], flown: [Plan] = []
        for p in upcoming {
            if Self.flown(p, now: now) { flown.append(p) } else if p.firstDate < weekEnd { week.append(p) } else { later.append(p) }
        }
        return (week, later, flown.reversed())
    }

    static func flown(_ p: Plan, now: Double) -> Bool {
        let segs = p.options.flatMap(\.segments)
        return !segs.isEmpty && segs.allSatisfy { s in
            // By the later of the timetable's landing and the last live report's: a long delay stays in This week.
            if let a = s.arrAbs ?? s.depAbs.map({ $0 + 3 * 3600e3 }) { return max(a, LiveLandings.shared.get(s.ref.id) ?? 0) + 3600e3 < now }
            return s.date < Day.today
        }
    }

    /// Where you flew to, if it isn't home: the last first choice that landed in the past 4 days, unless a flight
    /// from there is already planned. Home's third chip becomes "Get me home".
    private var awayAt: String? {
        let home = homeAirport.uppercased()
        let p = lastLanded.split(separator: "|")
        guard home.count == 3, p.count == 2, let at = Double(p[1]) else { return nil }
        let code = String(p[0]), now = Date().timeIntervalSince1970 * 1000
        guard code != home, now > at, now - at < 4 * 86400e3 else { return nil }
        if let n = nextFlight, n.dep == code { return nil }
        return code
    }

    /// The landing weather Home already fetched for this flight (same key as the trip cards).
    private func weatherAt(_ s: Segment) -> TripWx? {
        guard let a = s.arrAbs else { return nil }
        return weather["\(s.arr)@\(Int((a / 3600e3).rounded() * 3600e3))"]
    }

    /// The backup named under the board: the first backup of the next flight's trip that hasn't left yet.
    private func backupFor(_ s: Segment?) -> Segment? {
        guard let s, let p = upcoming.first(where: { $0.options.first?.segments.contains(s) == true }) else { return nil }
        let now = Date().timeIntervalSince1970 * 1000
        return p.options.dropFirst().compactMap(\.segments.first).first { ($0.depAbs ?? 0) > now }
    }

    /// Profile circle (menu), greeting and the bell, drawn on the blue itself as plain circles.
    private var topRow: some View {
        HStack(spacing: 10) {
            Button { openProfile() } label: {
                Avatar(user: app.user, size: 38)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { avatarSpot.rect = $0 }
            }
            .buttonStyle(PressStyle(scale: 0.9))
            .accessibilityLabel("Your profile and settings")
            // The BETA label sits under the greeting (like the website), so a name is never cut short for it.
            VStack(alignment: .leading, spacing: 3) {
                // The greeting is read out by VoiceOver only; the screen's title is "Today" (the website's look).
                Text(HomeHero.greeting(app.user?.name)).font(.caption).lineLimit(1).frame(width: 1, height: 1).opacity(0)
                    .accessibilityHidden(false)
                if beta.on {
                    WPMenu("Waypoint beta", actions: {
                        var a = [WPAction("Send feedback", icon: "text.bubble") { app.betaSheet = .feedback }]
                        if beta.surveyOpen {
                            a.append(WPAction(beta.answered ? "Change your survey answers" : "Take the survey", icon: "checklist") { app.betaSheet = .survey })
                        }
                        a.append(WPAction("Show the welcome again", icon: "info.circle") { app.betaSheet = .welcome })
                        return a
                    }) {
                        Text("BETA").font(.system(size: 10, weight: .bold)).tracking(0.9).foregroundStyle(Theme.ink2)
                            .padding(.horizontal, 8).frame(height: 18)
                            .background(Theme.sunken, in: .capsule)
                    }
                    .accessibilityLabel("Waypoint beta: send feedback or take the survey")
                }
            }
            Spacer(minLength: 8)
            AskButton()
            Button { showBell = true } label: {
                HeaderGlyph(.bell)
                    .overlay(alignment: .topTrailing) {
                        if unread > 0 {
                            Text("\(min(unread, 99))").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
                                .background(Theme.bad, in: .capsule).offset(x: 3, y: -3)
                        }
                    }
            }
            .buttonStyle(PressStyle(scale: 0.9))
            .sheetSource("bell", in: headerSpace)
            .accessibilityLabel(unread > 0 ? "Notifications, \(unread) unread" : "Notifications")
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            HeroScreen {
                VStack(spacing: 0) {
                    topRow
                    let g = groups
                    HomeHero(next: nextFlight, loaded: loaded, trips: g.week.count + g.later.count,
                             backup: backupFor(nextFlight), awayAt: awayAt,
                             onAdd: { app.tab = .flights }, onRoutes: { app.tab = .routes }, onRequests: { app.tab = .requests },
                             onGetHome: { if let a = awayAt { getHome(a) } })
                }
            } content: {
                // A plain VStack (a few trips at most): the lazy one measured trips before their hotel and total cards
                // loaded, so the page stopped short and the last card stayed under the dock.
                VStack(alignment: .leading, spacing: 22) {
                    if let error { Text(error).font(.subheadline).foregroundStyle(Theme.bad) }
                    if showSurveyCard {
                        SurveyCard(onOpen: { app.betaSheet = .survey },
                                   onLater: { withAnimation(.wpSpring) { surveyLater = Date().timeIntervalSince1970 } })
                            .riseIn()
                    }
                    if !loaded {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
                    } else {
                        if let w = welcome {
                            WelcomeCard(welcome: w, weather: weatherAt(w.seg), home: homeAirport) {
                                Welcome.hide(w.seg)
                                withAnimation(.wpSpring) { welcome = nil }
                            }
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                        let g = groups
                        if g.week.isEmpty && g.later.isEmpty {
                            EmptyState(icon: "airplane.departure", title: g.flown.isEmpty ? "No trips yet" : "No trips coming up",
                                       text: "Find a flight and add it to your trips. It shows up here with live times, gates and your backups.",
                                       action: "Find a flight", run: { app.tab = .routes },
                                       secondary: "Or look up a flight number", runSecondary: { app.tab = .flights })
                                .riseIn()
                        }
                        if !g.week.isEmpty {
                            tripsHeader("This week", tools: true)
                            tripList(g.week, start: 0)
                        }
                        // Commutes: the next flights on routes flown again and again (not trips; nothing is added).
                        ForEach(commutes.list) { c in CommuteCard(commute: c) { path.append($0) }.riseIn(1) }
                        if !g.later.isEmpty {
                            tripsHeader("Later", tools: g.week.isEmpty)
                            tripList(g.later, start: g.week.count)
                        }
                        if !g.flown.isEmpty {
                            flownHeader(g.flown.count, tools: g.week.isEmpty && g.later.isEmpty)
                            if showFlown { tripList(g.flown, start: 1) }
                        }
                        EstimateCheck()
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            // Pull down: a little plane flies along the line, then fresh live status (HeroScreen's PullToRefresh).
            .pullToRefresh { await refresh() }
            .task { await load() }
            .task { await commutes.load() }
            // The welcome card after landing: checked when the trips change and once a minute while Home is open. The
            // board moves on to the following flight once the shown one lands, even if nothing else redraws Home.
            .task(id: plans) {
                while !Task.isCancelled {
                    await readLiveEnds()
                    let w = await Welcome.find(upcoming)
                    if w != welcome { withAnimation(.wpSpring) { welcome = w } }
                    let n = nextFlight
                    if app.nextSeg != n { app.nextSeg = n }
                    try? await Task.sleep(for: .seconds(60))
                }
            }
            .task {
                // The bell, checked once a minute while Home is showing (like the website), and the numbers behind the
                // seat lines: loads people shared, and what you saw (maybe typed on another device).
                while !Task.isCancelled {
                    Task { await Seen.shared.refresh() }
                    if let r: InboxReply = try? await API.shared.get("api/inbox") {
                        InboxMemory.items = r.list
                        if (r.unread ?? 0) != unread { unread = r.unread ?? 0 }
                        AppBadge.show(r.unread ?? 0, badge: r.badge)
                    }
                    try? await Task.sleep(for: .seconds(60))
                }
            }
            .navigationDestination(for: FlightRef.self) { FlightDetailView(ref: $0) }
            .sheet(isPresented: $app.showSettings) { SettingsView().awayFromDock() }
            // The profile menu unrolls from the top, the profile picture travelling with it (ProfileDrop, Fluid.swift).
            .overlay {
                if profileBuilt {
                    ProfileDrop(open: $showProfile, user: app.user, start: avatarSpot) { room, place in
                        ProfileSheet(onNotifications: { closeProfile(); after { showNotifications = true } },
                                     onSignOut: { closeProfile(); after { confirmSignOut = true } },
                                     onClose: { closeProfile() }, placeAvatar: place, room: room)
                    }
                }
            }
            .task {
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                profileBuilt = true
                // Ask Waypoint's web view too (made, nothing loaded), so its first opening doesn't hitch.
                try? await Task.sleep(for: .seconds(1.5))
                if !Task.isCancelled { AskWeb.shared.warmUp() }
            }
            .toolbar(.hidden, for: .tabBar)
            // "Got on" / "Didn't get on" answer back: the CLEARED pass and the next backup (Moments.swift).
            .overlay { MomentsHost { ref in path.append(ref) } }
            .onChange(of: showProfile) { _, v in dock?.set(hidden: v) }
            #if DEBUG
            .onReceive(NotificationCenter.default.publisher(for: Demo.openProfile)) { _ in
                openProfile()
            }
            // The demo video of the menus (demo-motion).
            .onReceive(NotificationCenter.default.publisher(for: Demo.motion)) { n in
                switch n.object as? String {
                case "profile": openProfile()
                case "profile-close": closeProfile()
                case "bell": showBell = true
                case "bell-close": showBell = false
                default: break
                }
            }
            #endif
            .onChange(of: nextFlight, initial: true) { _, s in if app.nextSeg != s { app.nextSeg = s } }
            // The next-flight widget follows Home's first choices (and the time format); live times and the gate come
            // from lookups Home already made, never a new one.
            .task(id: widgetKey) { await writeWidget() }
            .task(id: remindKey) { await planReminders() }
            .onReceive(NotificationCenter.default.publisher(for: .wpLiveRefreshed)) { _ in Task { await writeWidget(); await planReminders() } }
            // A live report came in (a delay, a gate): which flight is next, and the widget, follow it.
            .onReceive(NotificationCenter.default.publisher(for: .wpFlightCached)) { _ in
                Task {
                    await readLiveEnds()
                    await writeWidget()
                    await planReminders()
                }
            }
            .sheet(item: $app.helpOpen) { start in HelpView(start: start) }
            .sheet(item: $app.betaSheet) { s in
                switch s {
                case .feedback: FeedbackSheet(page: "Home")
                case .survey: SurveySheet()
                case .welcome: BetaWelcome().presentationDetents([.large])
                }
            }
            .task { await beta.load(force: true) }
            // A tester's first open with the beta on: the welcome, once, after iPhone's notification question.
            .task(id: "\(beta.on)-\(notifyAsked)-\(welcomeSeen)") {
                guard beta.on, !welcomeSeen else { return }
                if !notifyAsked, await Notifications.shared.status() == .notDetermined { return }
                try? await Task.sleep(for: .seconds(0.8))
                if !Task.isCancelled, app.betaSheet == nil, app.helpOpen == nil, !app.showSettings, !showBell, !showNotifications { app.betaSheet = .welcome }
            }
            .sheet(isPresented: $showNotifications) { NotificationSettingsView() }
            .sheet(isPresented: $selecting) { SelectDeleteSheet(plans: upcoming) { await load() } }
            .sheet(item: $app.tripInvite) { t in SharedTripSheet(id: t.id).onDisappear { Task { await load() } } }
            .wpActions("Sign out of Waypoint on this iPhone?", isPresented: $confirmSignOut) {
                [WPAction("Sign out", icon: "rectangle.portrait.and.arrow.right", destructive: true) { Task { await app.signOut() } }]
            }
            .sheet(isPresented: $showBell, onDismiss: { Task { if let r: InboxReply = try? await API.shared.get("api/inbox") { unread = r.unread ?? 0; AppBadge.show(r.unread ?? 0, badge: r.badge) } } }) {
                InboxView().growsFrom("bell", in: headerSpace)
            }
        }
    }

    private func openProfile() {
        profileBuilt = true
        showProfile = true
    }
    private func closeProfile() { showProfile = false }

    private func tripsHeader(_ title: String, tools: Bool) -> some View {
        HStack {
            Text(title).font(.system(size: 22, weight: .semibold))
            Spacer()
            if tools {
                // Details: every trip open, with each flight's full card, on one page.
                Button(tripsExpanded ? "Compact" : "Details") { withAnimation(.wpSpring) { tripsExpanded.toggle() } }
                    .font(.subheadline.weight(.semibold)).padding(.trailing, 14)
                Button("Edit") { selecting = true }.font(.subheadline.weight(.semibold))
            }
        }
    }

    /// The first trip on Home is open; the others fold to one line (the mock-up) until tapped.
    @ViewBuilder private func tripList(_ list: [Plan], start: Int) -> some View {
        ForEach(Array(list.enumerated()), id: \.element.id) { k, plan in
            let i = start + k
            if i > 0 && !openTrips.contains(plan.key) && !tripsExpanded {
                CompactTrip(plan: plan) { withAnimation(.wpSpring) { _ = openTrips.insert(plan.key) } }.riseIn(min(i, 5))
            } else {
                TripSection(plan: plan, weather: weather, open: { path.append($0) }, changed: { await load() }, expanded: tripsExpanded)
                    .riseIn(min(i, 5))
            }
        }
    }

    /// "Recently flown" stays folded until tapped.
    private func flownHeader(_ n: Int, tools: Bool) -> some View {
        HStack(spacing: 8) {
            Button { withAnimation(.wpSpring) { showFlown.toggle() } } label: {
                HStack(spacing: 8) {
                    Text("Recently flown").font(.system(size: 22, weight: .semibold))
                    Text("\(n)").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink2)
                        .padding(.horizontal, 8).frame(height: 22).background(Theme.sunken, in: .capsule)
                    Image(systemName: "chevron.down").font(.footnote.weight(.bold)).foregroundStyle(Theme.ink2)
                        .rotationEffect(.degrees(showFlown ? 180 : 0))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain).foregroundStyle(.primary)
            .accessibilityLabel(showFlown ? "Hide recently flown trips" : "Show \(n) recently flown trip\(n == 1 ? "" : "s")")
            Spacer()
            if tools { Button("Edit") { selecting = true }.font(.subheadline.weight(.semibold)) }
        }
    }

    /// Routes from where you are to your home airport today, best standby chance first.
    private func getHome(_ from: String) {
        Usage.track("home:gethome")
        app.openRoute = ["from": from, "to": homeAirport.uppercased(), "sort": "chance", "stops": "1"]
        app.tab = .routes
    }

    /// Remembers the newest first choice that has landed (for "Get me home").
    private func rememberLanded() {
        let now = Date().timeIntervalSince1970 * 1000
        guard let s = plans.compactMap({ $0.options.first?.segments.last }).filter({ ($0.arrAbs ?? .infinity) < now })
            .max(by: { ($0.arrAbs ?? 0) < ($1.arrAbs ?? 0) }), let a = s.arrAbs else { return }
        let old = Double(lastLanded.split(separator: "|").last ?? "") ?? 0
        if a > old { lastLanded = "\(s.arr)|\(Int(a))" }
    }

    /// Pull down: fresh live status for flights in the live window only (like the website), then everything else.
    private func refresh() async {
        var seen = Set<String>()
        let live = upcoming.flatMap(\.options).flatMap(\.segments).filter { $0.inLiveWindow && seen.insert($0.ref.id).inserted }
        await withTaskGroup(of: Void.self) { g in
            for s in live.prefix(10) { g.addTask { _ = try? await FlightCache.shared.reply(s.ref, fresh: true) } }
        }
        if !live.isEmpty { NotificationCenter.default.post(name: .wpLiveRefreshed, object: nil) }
        await commutes.load(force: true)
        await load()
    }

    /// Open something as the profile menu rolls up (it isn't a sheet, so there's no need to wait until it's gone).
    private func after(_ f: @escaping () -> Void) {
        Task { try? await Task.sleep(for: .milliseconds(180)); f() }
    }

    /// Runs each time Home appears. Only a real change is written back (Dec 2026, the user's screen recording): the
    /// same trips assigned again redrew all of Home just as the tab came back, a visible hitch.
    private func load() async {
        // The trips last seen on this iPhone first (HomeCache), so Home opens with them at once, and still has them
        // with no signal (on a plane); the server's copy replaces them a moment later.
        if plans.isEmpty, let uid = app.user?.id, let data = HomeCache.load(for: uid),
           let r = try? JSONDecoder().decode(SyncReply.self, from: data), !r.plans.isEmpty {
            plans = r.plans
            markLoaded()
        }
        do {
            let data = try await API.shared.getData("api/sync", ["have": ""])
            let r: SyncReply
            do { r = try JSONDecoder().decode(SyncReply.self, from: data) } catch {
                // A reply did come (status 200), so this isn't the "no connection" case below.
                throw APIError(message: "Waypoint sent something the app didn't understand. Try again, or update the app.", status: 200)
            }
            if let uid = app.user?.id { HomeCache.save(data, for: uid) }
            let next = r.plans
            // Animated, so a removed trip or option closes up instead of vanishing.
            if next != plans { withAnimation(.wpSpring) { plans = next } }
            if error != nil { error = nil }
            rememberLanded()
            await loadWeather()
            Task { await TripAlerts.sync(upcoming) }
        } catch {
            // No connection with trips on screen (kept on the phone): say they may be out of date. A reply from the
            // server (status set) keeps its own words.
            let offline = ((error as? APIError)?.status ?? 0) == 0
            let e = !plans.isEmpty && offline ? "No connection right now. These are your trips as last saved on this iPhone."
                : error.localizedDescription
            if self.error != e { self.error = e }
        }
        markLoaded()
    }

    /// The first trips are in (or couldn't be had): the spinner goes, and the app's splash may lift onto Home.
    private func markLoaded() {
        guard !loaded else { return }
        loaded = true
        NotificationCenter.default.post(name: .wpHomeReady, object: nil)
    }

    /// Forecast where each flight lands, at its landing time (one request, cached an hour by the server).
    private func loadWeather() async {
        let now = Date().timeIntervalSince1970 * 1000
        let keys = Set(upcoming.flatMap(\.options).flatMap(\.segments).compactMap { s -> String? in
            guard let a = s.arrAbs, a > now - 3600e3, a < now + 15 * 86400e3 else { return nil }
            return "\(s.arr)@\(Int((a / 3600e3).rounded() * 3600e3))"
        })
        guard !keys.isEmpty else { return }
        let at = keys.sorted().prefix(16).joined(separator: ",")
        if let wx: [String: Lossy<TripWx>] = try? await API.shared.get("api/trip-weather", ["at": at]) {
            let next = wx.compactMapValues(\.value)
            if next != weather { weather = next }
        }
    }
}

/// Home's header (Dec 2026, the website's premium look): "Today" with the date, the black next-departure board
/// (in the dock's colours) and three shortcut chips.
private struct HomeHero: View {
    let next: Segment?
    let loaded: Bool
    var trips = 0
    /// The next flight's first backup still to leave (named under the board on travel day).
    var backup: Segment? = nil
    /// Where you flew to when it isn't home: the third chip becomes "Get me home".
    var awayAt: String? = nil
    let onAdd: () -> Void
    let onRoutes: () -> Void
    let onRequests: () -> Void
    var onGetHome: () -> Void = {}
    /// The board's airports: time zones for its clock, city names for VoiceOver (looked up once, no flight lookups).
    @State private var zones: [String: TimeZone] = [:]
    @State private var cities: [String: String] = [:]
    /// The next flight's live report, from the 5-minute FlightCache Home's rows keep fresh (Dec 2026, round 4): a delay
    /// moves the board's times, and it reads IN THE AIR only once the flight has really left. It went by the
    /// timetable, so a delayed flight still at the gate read IN THE AIR (the website already used the live times).
    @State private var live: KeyedLeg?

    static func greeting(_ name: String?) -> String {
        let h = Calendar.current.component(.hour, from: Date())
        let part = h < 5 ? "Good evening" : h < 12 ? "Good morning" : h < 18 ? "Good afternoon" : "Good evening"
        let first = (name ?? "").split(separator: " ").first.map(String.init) ?? ""
        return first.isEmpty || first.contains("@") ? "\(part)!" : "\(part), \(first)"
    }

    private var subtitle: String {
        let f = DateFormatter(); f.dateFormat = "EEEE, MMMM d"
        let d = f.string(from: Date())
        return trips > 0 ? "\(d) · \(trips) trip\(trips == 1 ? "" : "s")" : d
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Today").font(.system(size: 30, weight: .semibold)).tracking(-0.6)
                Text(subtitle).font(.subheadline).foregroundStyle(Theme.ink2)
            }
            .padding(.top, 12)
            Group {
                if let s = next {
                    let leg = live?.of(s)
                    NavigationLink(value: s.ref) {
                        // Redrawn every 15 seconds, so it turns to IN THE AIR when the flight leaves, not whenever
                        // something else happens to redraw Home.
                        TimelineView(.periodic(from: .now, by: 15)) { ctx in board(s, leg: leg, now: ctx.date) }
                    }
                    .buttonStyle(PressStyle(scale: 0.98))
                    // VoiceOver reads the board as one sentence instead of its pieces one by one ("ATL", "11:35 PM"…).
                    .accessibilityLabel(spoken(s, leg: leg))
                    .accessibilityHint("Opens the flight")
                    .task(id: "\(s.dep)>\(s.arr)") { await lookUp(s) }
                    .task(id: s) {
                        let k = await FlightCache.live(s)
                        if k != live { live = k }
                    }
                    // A newer report for this flight (Home's rows look again every 5 minutes): follow it, no lookup here.
                    .onReceive(NotificationCenter.default.publisher(for: .wpFlightCached)) { n in
                        guard (n.object as? String) == "\(s.flight)|\(s.date)" else { return }
                        Task { if let k = await FlightCache.live(s, lookup: false), k != live { live = k } }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Your trips").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.boardDim)
                        // With trips on Home but no first choice still to fly (it landed; backups wait), say so.
                        Text(!loaded ? "Loading…" : trips > 0 ? "Nothing else leaving soon" : "No trips yet").font(.system(size: 22, weight: .semibold))
                        Text(trips > 0 ? "Your first choice has flown. Backups are in your trips below." : "Add a flight and it shows up here.")
                            .font(.subheadline).foregroundStyle(Theme.boardDim)
                    }
                    .foregroundStyle(Theme.boardInk)
                    .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.board, in: .rect(cornerRadius: 18))
                }
            }
            .padding(.top, 18)
            .riseIn()
            // Full names when they fit; on narrower phones shorter ones ("Routes", "Get home"), so no word is cut off
            // and every chip keeps its room inside. The row spans the full width, its edges lined up with the board
            // above (FillRow, Dec 2026, the user's screenshot). With very large text the chips go one above the other.
            ViewThatFits(in: .horizontal) {
                shortcuts(short: false)
                shortcuts(short: true)
                shortcuts(short: true, stacked: true)
            }
            .padding(.top, 14)
            .riseIn(1)
        }
    }

    private func shortcuts(short: Bool, stacked: Bool = false) -> some View {
        let row = stacked ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(FillRow(spacing: 8))
        return row {
            HeroAction(title: "Add flight", icon: "plus", main: true, action: onAdd)
            HeroAction(title: short ? "Routes" : "Find routes", icon: "point.topleft.down.to.point.bottomright.curvepath.fill", action: onRoutes)
            if let away = awayAt {
                HeroAction(title: short ? "Get home" : "Get me home", icon: "house.fill", action: onGetHome)
                    .accessibilityHint("Today's flights from \(away) to your home airport, best standby chance first")
                    .transition(.opacity)
            } else {
                HeroAction(title: "Requests", icon: "bubble.left.and.bubble.right.fill", action: onRequests)
            }
        }
    }

    private func board(_ s: Segment, leg: Leg?, now: Date) -> some View {
        // Live times when there's a report (they include a delay, like the website's board), else the timetable's.
        let ms = now.timeIntervalSince1970 * 1000
        let depAbs = leg?.depAbs ?? s.depAbs, arrAbs = leg?.arrAbs ?? s.arrAbs
        let cancelled = (leg?.status ?? "").lowercased().hasPrefix("cancel")
        let flying = !cancelled && (depAbs.map { $0 <= ms } ?? false)
        let depTime = leg?.depBest ?? s.time
        let arrTime = leg?.arrBest ?? s.arrTime
        // Travel day: from 12 hours before it leaves, the board adds the boarding countdown and the backup.
        let soon = !flying && !cancelled && (depAbs.map { $0 - ms < 12 * 3600e3 } ?? false)
        // Boarding in the airport's own time: the departure "HH:MM" minus the usual lead for the plane (like the website).
        let boards = depTime.flatMap { boardsTime($0, boardingLead(leg?.aircraft?.type ?? leg?.aircraft?.name ?? s.aircraft)) }
        let label = cancelled ? "Cancelled" : flying ? "In the air" : s.date == Day.today ? "Next departure" : "Next departure · \(Day.label(s.date))"
        let dot: Color? = cancelled ? SeatInk.board.bad : flying ? NextFlightFace.sky : nil
        // The local time in the corner, like an airport's departures board: where it leaves, or once it's in the air,
        // where it lands. It gives way to the label when both don't fit (a far-off date on a small iPhone).
        let clockAt = flying ? s.arr : s.dep
        let clockZone = zones[clockAt]
        let clockOffset = flying ? s.arrivalOffset : s.departureOffset
        let labelOnly = HStack(spacing: 0) { boardLabel(label, dot: dot); Spacer(minLength: 0) }
        let got = Marks.get(s) == "on"
        let gates = leg?.gates
        let arrives: String = gates?.arrGate.map { "Gate \($0)" } ?? gates?.baggage.map { "Belt \($0)" } ?? "—"
        let landsIn: String = arrAbs.flatMap { $0 > ms ? untilShort($0, now: now) : nil } ?? "—"
        let departs: String = cancelled ? "—" : depAbs.map { untilShort($0, now: now) } ?? "—"
        return VStack(alignment: .leading, spacing: 0) {
            if !cancelled, clockZone != nil || clockOffset != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        boardLabel(label, dot: dot)
                        Spacer(minLength: 12)
                        BoardClock(code: clockAt, zone: clockZone, offset: clockOffset)
                    }
                    labelOnly
                }
            } else {
                labelOnly
            }
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(s.dep).font(.system(size: 38, weight: .semibold)).monospacedDigit()
                    FlapText(depTime.map { Clock.show($0) } ?? " ").font(.system(size: 14)).foregroundStyle(Theme.boardDim)
                }
                Spacer(minLength: 4)
                Image(systemName: "airplane").font(.system(size: 16, weight: .semibold))
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(s.arr).font(.system(size: 38, weight: .semibold)).monospacedDigit()
                    // A moon for a red-eye, and "+1" when it lands the next day.
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        if let night = s.night {
                            Image(systemName: "moon.stars").font(.system(size: 11, weight: .semibold)).accessibilityLabel(night)
                        }
                        FlapText(arrTime.map { Clock.show($0) } ?? " ")
                        if s.plusDays > 0 { Text("+\(s.plusDays)").font(.caption2.weight(.bold)) }
                    }
                    .font(.system(size: 14)).foregroundStyle(Theme.boardDim)
                }
            }
            .padding(.vertical, 14)
            // Will I get on? The seats you or someone else saw, else Waypoint's guess in stripes; your seat in green
            // once you got on.
            if got || (!flying && !cancelled) {
                SeatAnswer(flight: s.seat(leg), got: got, board: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4).padding(.bottom, 18)
            }
            Rectangle().fill(Theme.boardLine).frame(height: 1)
            HStack(alignment: .top, spacing: 8) {
                cell("Flight", s.flight)
                if flying {
                    cell("Arrives", arrives)
                    cell("Lands", arrTime.map { Clock.show($0) } ?? "—")
                    cell("Lands in", landsIn)
                } else {
                    // Tap the gate to copy it; the one it had before is crossed out under it.
                    cell("Gate", gates?.depGate ?? "—", was: GateMemory.was(gates?.depGate, flight: s.flight, date: s.date, airport: s.dep))
                        .copyOnTap(gates?.depGate).gateTick(gates?.depGate)
                    cell("Boards", cancelled ? "—" : boards ?? "—")
                    cell("Departs", departs)
                }
            }
            .padding(.top, 12)
            if soon {
                Rectangle().fill(Theme.boardLine).frame(height: 1).padding(.top, 14)
                NowStrip(seg: s, leg: leg, backup: backup, now: now).padding(.top, 12)
            }
        }
        .foregroundStyle(Theme.boardInk)
        .padding(.horizontal, 18).padding(.vertical, 16)
        .background(Theme.board, in: .rect(cornerRadius: 18))
        .shadow(color: .black.opacity(0.14), radius: 13, y: 8)
        .contentShape(.rect)
    }

    private func cell(_ k: String, _ v: String, was: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(k).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.boardDim).lineLimit(1)
            // Split-flap: a new value riffles in letter by letter, like the departures board.
            FlapText(v).font(.system(size: 15, weight: .semibold))
            GateWas(was: was, dim: Theme.boardDim)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The board's label; in the air with a blue dot, cancelled with a red one (the status that used to sit where the
    /// clock is now).
    private func boardLabel(_ text: String, dot: Color?) -> some View {
        HStack(spacing: 7) {
            if let dot { Circle().fill(dot).frame(width: 8, height: 8) }
            Text(text).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.boardDim)
                .lineLimit(1)
        }
    }

    /// The board as one sentence for VoiceOver (Dec 2026, little touches phase 2): "Next departure today: Delta 1234,
    /// Atlanta to Los Angeles, leaves 11:35 PM, boards about 10:55 PM, gate B14, On time, Good chance, 6 seats to
    /// spare…" Live times when Home has them, like the board (the website's sentence is the same).
    private func spoken(_ s: Segment, leg: Leg?) -> String {
        let now = Date().timeIntervalSince1970 * 1000
        let depAbs = leg?.depAbs ?? s.depAbs, arrAbs = leg?.arrAbs ?? s.arrAbs
        let cancelled = (leg?.status ?? "").lowercased().hasPrefix("cancel")
        let flying = !cancelled && (depAbs.map { $0 <= now } ?? false)
        let code = s.airlineCode
        let number = s.flight.hasPrefix(code) ? String(s.flight.dropFirst(code.count)) : s.flight
        let flight = AirlineNames.name(code).map { "\($0) \(number)" } ?? s.flight
        let from = cities[s.dep] ?? s.dep, to = cities[s.arr] ?? s.arr
        let status = (leg?.status2 ?? FlightStatus.of(status: nil, depAbs: depAbs, arrAbs: arrAbs, depDelay: nil, arrDelay: nil, live: false)).label
        var parts: [String] = []
        if cancelled {
            parts.append("Cancelled: \(flight), \(from) to \(to)")
        } else if flying {
            parts.append("In the air: \(flight), \(from) to \(to)")
            if let a = leg?.arrBest ?? s.arrTime { parts.append("lands \(Clock.show(a))" + (s.plusDays > 0 ? " the next day" : "")) }
            // "25 minutes late", never "In the air" a second time.
            var rest = status
            if rest.hasPrefix("In the air") { rest = String(rest.dropFirst("In the air".count)) }
            if rest.hasPrefix(" · ") { rest = String(rest.dropFirst(3)) }
            if !rest.isEmpty { parts.append(Self.spokenStatus(rest)) }
        } else {
            parts.append("Next departure \(Day.on(s.date)): \(flight), \(from) to \(to)")
            let t = leg?.depBest ?? s.time
            if let t { parts.append("leaves \(Clock.show(t))") }
            if let t, let b = boardsTime(t, boardingLead(leg?.aircraft?.type ?? leg?.aircraft?.name ?? s.aircraft)) { parts.append("boards about \(b)") }
            if let g = leg?.gates?.depGate { parts.append("gate \(g)") }
            parts.append(Self.spokenStatus(status))
            let seat = s.seat(leg)
            parts.append(SeatLine.spoken(Seen.shared.numbers(seat), guess: seat.guess, got: Marks.get(s) == "on"))
        }
        return parts.joined(separator: ", ") + "."
    }

    /// "Delayed 25 min" → "Delayed 25 minutes", "1h 5m late" → "1 hour 5 minutes late" (the website's spokenStatus).
    static func spokenStatus(_ label: String) -> String {
        label.replacingOccurrences(of: "(\\d+)h\\b", with: "$1 hours", options: .regularExpression)
            .replacingOccurrences(of: "(\\d+) ?m(?:in)?\\b", with: "$1 minutes", options: .regularExpression)
            .replacingOccurrences(of: "\\b1 hours", with: "1 hour", options: .regularExpression)
            .replacingOccurrences(of: "\\b1 minutes", with: "1 minute", options: .regularExpression)
            .replacingOccurrences(of: " · ", with: ", ")
    }

    /// Time zones (the clock) and city names (VoiceOver) of the board's two airports: only changes are written.
    private func lookUp(_ s: Segment) async {
        var z = zones, c = cities
        for code in [s.dep, s.arr] {
            if z[code] == nil, let tz = await Airports.shared.timeZone(code) { z[code] = tz }
            if c[code] == nil, let a = await Airports.shared.get(code), !a.city.isEmpty { c[code] = a.city }
        }
        if z != zones { zones = z }
        if c != cities { cities = c }
    }
}

/// The local time at an airport in the corner of Home's board (Dec 2026, little touches phase 2), like the clock on
/// an airport's departures board: "ATL 9:41 PM". The minute turns over like the board's letters, once a minute, and
/// only while the board is on screen (TimelineView). The airport's time zone when known, else its offset at the flight.
private struct BoardClock: View {
    let code: String
    let zone: TimeZone?
    let offset: Int?

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            let t = Self.time(ctx.date, zone: zone, offset: offset)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(code).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.boardDim)
                FlapText(t).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.boardInk)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Local time at \(code): \(t)")
        }
    }

    static func time(_ d: Date, zone: TimeZone?, offset: Int?) -> String {
        let off = zone.map { $0.secondsFromGMT(for: d) / 60 } ?? offset ?? 0
        let m = ((Int((d.timeIntervalSince1970 / 60).rounded(.down)) + off) % 1440 + 1440) % 1440
        return Clock.show(String(format: "%02d:%02d", m / 60, m % 60))
    }
}

/// A shortcut chip under the board (the website's .hero-act): blue for the main one, white with a line otherwise.
/// It stretches to the width its row gives it (FillRow), words in the middle; its ideal width is still the words'
/// plus 10 pt each side, which is what the row and ViewThatFits measure.
private struct HeroAction: View {
    let title: String
    let icon: String
    var main = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                    // Colorful: the icon in its own colour (IconPaint), the words stay ink.
                    .foregroundStyle(main ? Color.white : IconPaint.tint(icon) ?? Color.primary)
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(main ? Color.white : Color.primary)
            // 10 pt each side is what the row measures; the row then shares out the rest, so on most phones each chip
            // ends up roomier. 12 left the three short chips a point too wide for an iPhone SE, which stacked them.
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity).frame(height: 38)
            .background(main ? Color.accentColor : Theme.card, in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(main ? Color.clear : Theme.line))
            .shadow(color: Theme.shadow, radius: 6, y: 2)
        }
        .buttonStyle(PressStyle(scale: 0.95))
    }
}

/// The profile circle. Its color matches the website: the one picked in Settings (the site tells the app,
/// wp.avatarColor), else the same pick-by-account-id the site uses.
struct Avatar: View {
    let user: User?
    var size: CGFloat = 30
    @AppStorage("wp.avatarColor") private var picked = ""

    private static let palette = ["#2F7DF6", "#7C5CFA", "#E5487A", "#F0663A", "#E8A317", "#2FAE6B", "#14A3B8", "#5B6B8C"]

    private static func color(hex: String) -> Color? {
        guard hex.hasPrefix("#"), hex.count == 7, let v = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return Color(red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
    }

    private var color: Color {
        if let c = Avatar.color(hex: picked) { return c }
        let id = user?.id ?? user?.email ?? user?.name ?? "x"
        var h: UInt32 = 0
        for u in id.utf16 { h = h &* 31 &+ UInt32(u) }
        return Avatar.color(hex: Avatar.palette[Int(h % UInt32(Avatar.palette.count))]) ?? .blue
    }

    var body: some View {
        let letter = String((user?.name ?? user?.email ?? "?").prefix(1)).uppercased()
        Text(letter)
            .font(.system(size: size * 0.46, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color, in: .circle)
    }
}

/// One trip on Home: its options (Plan A, B, C), each flight as the website's flight card.
private struct TripSection: View {
    let plan: Plan
    let weather: [String: TripWx]
    let open: (FlightRef) -> Void
    let changed: () async -> Void
    var expanded = false
    @EnvironmentObject private var app: AppState
    @State private var copied: Segment?
    /// What the live reports say is wrong with Plan A (the Plan B box under the trip).
    @State private var trouble: PlanTrouble?
    @State private var showAll = false
    @State private var tools = false
    @State private var pending: Pending?
    @State private var error: String?
    @State private var sharing: ShareItems?
    @State private var busy = false

    /// What the person asked to delete, waiting for "Are you sure?".
    struct Pending: Identifiable {
        let id = UUID()
        let title: String
        let option: Int? // nil = the whole trip
    }

    @State private var cities: [String: String] = [:]
    @State private var peek: PeekItem?
    struct PeekItem: Identifiable { let id = UUID(); let seg: Segment }
    // Swipe to remove and hold-and-drag to reorder (HomeMove.swift).
    @State private var openRow: Int?
    @State private var drag: OptionDrag?
    @State private var rowHeight: CGFloat = 64
    @State private var menuFor: MenuItem?
    struct MenuItem: Identifiable { let id = UUID(); let index: Int }
    /// The new order shown at once after a drop or a swipe to Plan A, while it's saved (then the saved list takes over).
    @State private var order: [String]?

    /// One row: where it shows (A, B, C…) and which option of the saved trip it is.
    struct RowItem: Identifiable {
        let id: String
        let shown: Int
        let planIndex: Int
        let option: TripOption
    }

    private var rowItems: [RowItem] {
        let ids = plan.optionIDs
        var idx = Array(plan.options.indices)
        if let order, order.count == ids.count, Set(order) == Set(ids) { idx = order.compactMap { ids.firstIndex(of: $0) } }
        return idx.enumerated().map { RowItem(id: ids[$0.element], shown: $0.offset, planIndex: $0.element, option: plan.options[$0.element]) }
    }

    /// The trip as one panel (Dec 2026, the user's mock-up): the route in words and how many backups, then one row
    /// per option (A, B, C: flight · time, the standby estimate meter, live status), then Check loads, Share, •••.
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 0) {
                // The heading opens the whole trip: every option (first choice and backups) with each flight.
                Button { showAll = true } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            TripHeading(from: fromCity, to: toCity, codes: codes, size: 21)
                            Text(subtitle).font(.subheadline).foregroundStyle(Theme.ink2)
                        }
                        Spacer(minLength: 6)
                        Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold)).foregroundStyle(.primary)
                            .frame(width: 32, height: 32).background(Theme.sunken, in: Circle())
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 14)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                // Rows keep their identity by flights and days, so a move slides them and a removed one closes up.
                ForEach(rowItems) { r in
                    let i = r.shown, option = r.option
                    if expanded {
                        Rectangle().fill(Theme.line).frame(height: 1).padding(.horizontal, 16)
                        // Details view: every flight as its full card (times, gates, status, landing weather).
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 10) {
                                PlanTitle(index: i, count: plan.options.count, option: option)
                                Spacer(minLength: 0)
                                WPMenu(label(option), actions: { optionActions(r.planIndex) }) {
                                    MoreDots()
                                }
                                .accessibilityLabel("More for \(label(option))")
                            }
                            ForEach(Array(option.segments.enumerated()), id: \.offset) { _, s in
                                Button { open(s.ref) } label: { PlanFlightCard(seg: s, weather: weatherFor(s)) }
                                    .buttonStyle(PressStyle(scale: 0.98))
                            }
                        }
                        .padding(12)
                    } else {
                        MovableOptionRow(index: i, count: plan.options.count, openRow: $openRow, drag: $drag, rowHeight: $rowHeight,
                                         canLead: i > 0, onLead: { promote(r) },
                                         onTap: { if let s = option.segments.first { peek = PeekItem(seg: s) } },
                                         onMenu: { menuFor = MenuItem(index: r.planIndex) },
                                         onRemove: { pending = Pending(title: "Remove \(label(option)) from Home?", option: r.planIndex) },
                                         onDrop: { to in drop(r, to: to) }) {
                            VStack(spacing: 0) {
                                Rectangle().fill(Theme.line).frame(height: 1).padding(.horizontal, 16)
                                TripOptionRow(option: option, index: i, tripDate: plan.firstDate)
                            }
                        }
                        .transition(.opacity)
                    }
                }
                Rectangle().fill(Theme.line).frame(height: 1).padding(.horizontal, 16)
                // Solid seats are numbers someone saw, stripes are Waypoint's guess: said once, only when a trip has both.
                if mixed { SeatLegend().padding(.horizontal, 16).padding(.top, 12) }
                HStack(spacing: 8) {
                    // Check loads goes straight to the employee travel site (flight number copied); Details opens
                    // Waypoint's own flight screen with everything else.
                    if let s = TravelSite.next(in: plan) {
                        CheckLoadsButton(flight: s.seat(), height: 44) { TravelSite.open(s); copied = s }
                    }
                    Button { if let s = TravelSite.next(in: plan) { open(s.ref) } } label: {
                        Text("Details").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                            .padding(.horizontal, 18).frame(height: 44)
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
                    }
                    .buttonStyle(PressStyle(scale: 0.95))
                    tripMenu
                }
                .padding(14)
                if let copied {
                    Text(TravelSite.note(copied))
                        .font(.footnote).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16).padding(.bottom, 12)
                }
            }
            .wpActions(item: $menuFor, title: { m in plan.options.indices.contains(m.index) ? label(plan.options[m.index]) : nil }) { m in
                plan.options.indices.contains(m.index) ? optionActions(m.index) : []
            }
            .background(Theme.card, in: .rect(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.cardLine))
            .shadow(color: Theme.shadow, radius: 8, y: 3)
            if let error { Text(error).font(.footnote).foregroundStyle(Theme.bad) }
            PlanBBox(plan: plan, trouble: trouble)
            if OvernightCard.shows(plan) { OvernightCard(plan: plan, changed: changed) }
            BagCheckNote(plan: plan)
            TripStays(plan: plan)
        }
        .task(id: plan.options.first) { await checkTrouble(look: true) }
        // A newer report for one of Plan A's flights (Home's rows look every 5 minutes).
        .onReceive(NotificationCenter.default.publisher(for: .wpFlightCached)) { n in
            guard let id = n.object as? String,
                  plan.options.first?.segments.contains(where: { "\($0.flight)|\($0.date)" == id }) == true else { return }
            Task { await checkTrouble(look: false) }
        }
        .task(id: plan.key) {
            for c in Set(plan.options.flatMap { $0.segments.flatMap { [$0.dep, $0.arr] } }) {
                if let a = await Airports.shared.get(c), !a.city.isEmpty { cities[c] = a.city }
            }
        }
        .wpActions(item: $pending, title: { $0.title }) { p in
            [WPAction(p.option == nil ? "Delete trip" : "Remove", icon: "trash", destructive: true) { Task { await remove(p) } }]
        }
        .sheet(item: $sharing) { s in ActivityView(items: s.items).presentationDetents([.medium, .large]) }
        .sheet(isPresented: $tools) { TripMoreSheet(plan: plan, changed: changed) }
        .sheet(isPresented: $showAll) {
            TripAllSheet(plan: plan, from: fromCity, to: toCity, codes: codes, subtitle: subtitle, weather: weatherFor,
                         move: { i, to in await moveOption(i, to: to) }) { ref in
                showAll = false
                Task { try? await Task.sleep(for: .milliseconds(350)); open(ref) }
            }
        }
        .sheet(item: $peek) { p in
            FlightPeekSheet(seg: p.seg) {
                peek = nil
                Task { try? await Task.sleep(for: .milliseconds(350)); open(p.seg.ref) }
            }
        }
    }

    private func checkTrouble(look: Bool) async {
        guard let first = plan.options.first else { return }
        let t = await PlanTrouble.live(first, look: look)
        if t != trouble { withAnimation(.wpSpring) { trouble = t } }
    }

    /// Press-and-hold menu for one option row (the same choices as its ••• menu).
    private func optionActions(_ i: Int) -> [WPAction] {
        let option = plan.options[i]
        return OptionMenu(plan: plan, index: i, changed: changed,
                          onRemove: { pending = Pending(title: "Remove \(label(option)) from Home?", option: i) }, onOpen: open).actions
    }

    private var tripMenu: some View {
        WPMenu(cityHeading, actions: {
            var a: [WPAction] = [
                WPAction("Share with family", icon: "person.2.fill") { Task { await shareLink() } },
                WPAction("Save as PDF", icon: "doc.richtext") { Task { await sharePDF() } },
                WPAction("Estimate non-rev cost", icon: "dollarsign.circle") { estimateCost() },
                WPAction("Checklist, companions and alerts", icon: "checklist") { tools = true },
                WPAction("Update every flight now", icon: "arrow.clockwise") { Task { await refreshAll() } },
                .divider,
            ]
            for (i, o) in plan.options.enumerated() {
                a.append(WPAction("Remove \(label(o))", icon: "trash", destructive: true) {
                    pending = Pending(title: "Remove \(label(o))\(plan.options.count > 1 ? " (Plan \(letter(i)))" : "") from Home?", option: i)
                })
            }
            if plan.options.count > 1 {
                a.append(WPAction("Delete whole trip", icon: "trash", destructive: true) {
                    pending = Pending(title: "Delete the whole \(heading) trip from Home?", option: nil)
                })
            }
            return a
        }) {
            Group {
                if busy { ProgressView() } else { Image(systemName: "ellipsis").font(.system(size: 15, weight: .bold)) }
            }
            .foregroundStyle(.primary)
            .frame(width: 48, height: 44)
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
        }
        .disabled(busy)
        .accessibilityLabel("More for this trip")
    }

    private var fromCity: String { plan.options.first?.segments.first.map { cities[$0.dep] ?? $0.dep } ?? (plan.title ?? "Trip") }
    private var toCity: String { plan.options.first?.segments.last.map { cities[$0.arr] ?? $0.arr } ?? "" }
    private var codes: String {
        guard let segs = plan.options.first?.segments, let a = segs.first, let b = segs.last else { return "" }
        return "\(a.dep) → \(b.arr)"
    }

    /// Makes option `i` Plan A, B, C… (the arrows in the whole-trip sheet).
    private func moveOption(_ i: Int, to j: Int) async {
        guard plan.options.indices.contains(i), i != j else { return }
        do {
            try await OptionOrder.move(plan, from: i, to: j)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            if j == 0 { Usage.track("home:planA") }
            error = nil
            await changed()
        } catch { self.error = "Couldn't move it: \(error.localizedDescription)" }
    }

    /// A row carried to place `j`: once it has snapped there, the new order shows straight away (every row is
    /// already where it lands, so nothing jumps), then it's saved.
    private func drop(_ r: RowItem, to j: Int) {
        Task {
            try? await Task.sleep(for: .milliseconds(320))
            var ids = rowItems.map(\.id)
            guard ids.indices.contains(r.shown), ids[r.shown] == r.id else { drag = nil; return }
            ids.remove(at: r.shown)
            ids.insert(r.id, at: max(0, min(j, ids.count)))
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { order = ids; drag = nil }
            if j == 0 { Usage.track("home:planA") }
            await persist(ids)
        }
    }

    /// Swipe right on a backup: it becomes Plan A and the others move down one (the letters flip over).
    private func promote(_ r: RowItem) {
        var ids = rowItems.map(\.id)
        // The list may have changed under the finger (a sync landed): only a row that's still there moves.
        guard r.shown > 0, ids.indices.contains(r.shown), ids[r.shown] == r.id else { return }
        ids.remove(at: r.shown)
        ids.insert(r.id, at: 0)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.wpSpring) { order = ids; openRow = nil }
        Usage.track("home:planA")
        Task { await persist(ids) }
    }

    private func persist(_ ids: [String]) async {
        do {
            try await OptionOrder.reorder(plan.key, ids)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            error = nil
            await changed()
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { order = nil }
        } catch {
            self.error = "Couldn't move it: \(error.localizedDescription)"
            withAnimation(.wpSpring) { order = nil }
        }
    }

    private var cityHeading: String {
        guard let segs = plan.options.first?.segments, let a = segs.first, let b = segs.last else { return plan.title ?? "Trip" }
        return "\(cities[a.dep] ?? a.dep) to \(cities[b.arr] ?? b.arr)"
    }

    /// Some of the trip's next flights have numbers someone saw and some only a guess.
    private var mixed: Bool {
        let now = Date().timeIntervalSince1970 * 1000
        let next = plan.options.compactMap { o in o.segments.first { ($0.depAbs ?? .infinity) > now } }
        let real = next.filter { Seen.shared.numbers($0.seat()) != nil }.count
        return real > 0 && real < next.count
    }

    private var subtitle: String {
        let n = plan.options.count - 1
        return "\(Day.label(plan.firstDate)) · " + (n == 0 ? "First choice only" : "First choice and \(n) backup\(n == 1 ? "" : "s")")
    }

    /// Routes → Cost, filled with this trip's first choice (the website's Cost chip).
    private func estimateCost() {
        let legs = (plan.options.first?.segments ?? []).map { ["from": $0.dep, "to": $0.arr, "airline": $0.airlineCode] }
        app.costRequest = legs
        app.tab = .routes
    }

    /// Fresh live status for every flight in the trip (the website's "Update every flight now").
    private func refreshAll() async {
        busy = true; defer { busy = false }
        for s in plan.options.flatMap(\.segments) where s.inLiveWindow { _ = try? await FlightCache.shared.reply(s.ref, fresh: true) }
        NotificationCenter.default.post(name: .wpLiveRefreshed, object: nil)
        await changed()
    }

    /// The family link (same as the website's): anyone with it sees the flights, hotel and car, read-only.
    private func shareLink() async {
        busy = true; defer { busy = false }
        do {
            let url = try await HomeSync.shareTrip(plan.key)
            error = nil
            sharing = ShareItems(items: ["Our trip \(heading) on Waypoint (flights, hotel and car; it updates when plans change):", url])
        } catch { self.error = "Couldn't make the family link: \(error.localizedDescription)" }
    }

    /// A PDF of the trip to keep offline (Save to Files, Mail, Print…).
    private func sharePDF() async {
        busy = true; defer { busy = false }
        do {
            let stays = (try? await HomeSync.stays(plan.key)) ?? []
            var cities: [String: String] = [:]
            for code in Set(plan.options.flatMap { $0.segments.flatMap { [$0.dep, $0.arr] } }) {
                if let a = await Airports.shared.get(code) { cities[code] = a.city }
            }
            let url = try TripPDF.make(title: "Trip: \(heading)", plan: plan, stays: stays, cities: cities)
            error = nil
            sharing = ShareItems(items: [url])
        } catch { self.error = "Couldn't make the PDF: \(error.localizedDescription)" }
    }

    private func label(_ o: TripOption) -> String { o.segments.map(\.flight).joined(separator: " + ") }
    private func letter(_ i: Int) -> String { String(UnicodeScalar(UInt8(65 + min(i, 25)))) }

    /// Changes the synced Home list (the same one the website uses), keeping fields the app doesn't know.
    private func remove(_ p: Pending) async {
        do {
            try await SyncEdit.change("plans") { plans in
                guard let i = plans.firstIndex(where: { ($0["key"] as? String) == plan.key }) else { return }
                if let o = p.option, plan.options.indices.contains(o) {
                    // Only this option (its flights on its days): the same flight on another day stays.
                    let sig = OptionSig.of(plan.options[o])
                    var options = plans[i]["options"] as? [[String: Any]] ?? []
                    if let k = options.firstIndex(where: { OptionSig.of(raw: $0) == sig }) { options.remove(at: k) }
                    if options.isEmpty { plans.remove(at: i) } else { plans[i]["options"] = options }
                } else {
                    plans.remove(at: i)
                }
            }
            error = nil
            Haptic.removed()
            await changed()
        } catch { self.error = error.localizedDescription }
    }

    private var heading: String {
        guard let segs = plan.options.first?.segments, let a = segs.first, let b = segs.last else { return plan.title ?? "Trip" }
        return "\(a.dep) to \(b.arr)"
    }

    private func weatherFor(_ s: Segment) -> TripWx? {
        guard let a = s.arrAbs else { return nil }
        return weather["\(s.arr)@\(Int((a / 3600e3).rounded() * 3600e3))"]
    }
}

/// "Plan A · First choice" and what's known about its seats, above a plan's full cards.
private struct PlanTitle: View {
    let index: Int
    let count: Int
    let option: TripOption

    var body: some View {
        let letter = String(UnicodeScalar(UInt8(65 + min(index, 25))))
        VStack(alignment: .leading, spacing: 5) {
            Text(count > 1 ? "Plan \(letter) · \(index == 0 ? "First choice" : "Backup")" : "Your flights")
                .font(.system(size: 15, weight: .semibold))
            if let s = option.segments.first(where: { !$0.seat().left }) { SeatTag(flight: s.seat()) }
        }
    }
}

/// What solid and striped mean, under a trip that shows both.
struct SeatLegend: View {
    var body: some View {
        WrapRow(spacing: 18, line: 6) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(SeatInk.page.you).frame(width: 24, height: 9)
                Text("Seats someone saw").fixedSize()
            }
            HStack(spacing: 8) {
                Stripes(band: 1.6).fill(Theme.ink2)
                    .clipShape(.rect(cornerRadius: 3, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(Theme.ink2, lineWidth: 1.4))
                    .frame(width: 24, height: 9)
                Text("Waypoint's guess").fixedSize()
            }
        }
        .font(.system(size: 13.5)).foregroundStyle(Theme.ink2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)
    }
}

/// One option in a trip panel, like the website's row (Dec 2026, the design plan's Phase 1): when it leaves in large,
/// its flights in grey, the status only when it says something (late, cancelled, in the air: a quiet row is on time),
/// and at the end the answer: the seats someone saw, or Waypoint's guess in stripes. Got on turns your seat green.
/// Live status only in the live window and for one flight at a time: the one you're waiting for or sitting in.
private struct TripOptionRow: View {
    let option: TripOption
    let index: Int
    /// The trip's day: a row says its own only when it differs.
    let tripDate: String
    /// The last report of each of its flights (FlightRef.id).
    @State private var legs: [String: Leg] = [:]
    @State private var pulse = 0
    /// Fewer places in the small row of seats on narrower iPhones.
    @State private var narrow = false
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .body) private var timeSize: CGFloat = 17
    @ScaledMetric(relativeTo: .subheadline) private var subSize: CGFloat = 14.5

    var body: some View {
        // Countdowns, ages and "has it left" follow the clock.
        TimelineView(.periodic(from: .now, by: 15)) { ctx in row(ctx.date) }
            .onGeometryChange(for: Bool.self) { $0.size.width < 350 } action: { narrow = $0 }
            // Tap, swipe and hold are handled by MovableOptionRow around it.
            .task(id: option.segments) {
                await look()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(300))
                    guard !Task.isCancelled else { return }
                    await look()
                }
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                Task { await look() }
            }
            // Pulled down or "Update every flight now": show what was just fetched.
            .onReceive(NotificationCenter.default.publisher(for: .wpLiveRefreshed)) { _ in Task { await look() } }
            // Something else on this screen looked one of these flights up (the board, Plan B's check): follow it.
            .onReceive(NotificationCenter.default.publisher(for: .wpFlightCached)) { n in
                guard let k = n.object as? String, option.segments.contains(where: { "\($0.flight)|\($0.date)" == k }) else { return }
                Task { await read() }
            }
            // The landed moment: one green pulse and a touchdown you can feel (main wheels, then the nose wheel), once
            // per flight on this iPhone.
            .onChange(of: landed) { old, now in
                guard let id = now.subtracting(old).first, LandedMoments.first(id) else { return }
                Haptic.touchdown()
                pulse += 1
            }
    }

    // MARK: what's known

    private func leaves(_ s: Segment) -> Double { legs[s.ref.id]?.depAbs ?? s.depAbs ?? .infinity }
    private func lands(_ s: Segment) -> Double { legs[s.ref.id]?.arrAbs ?? s.arrAbs ?? .infinity }
    private func cancelled(_ s: Segment) -> Bool { (legs[s.ref.id]?.status ?? "").lowercased().hasPrefix("cancel") }

    /// Flights this session's reports say have landed ("DL1234|2026-12-23").
    private var landed: Set<String> {
        Set(option.segments.filter { legs[$0.ref.id]?.phase == "landed" }.map { "\($0.flight)|\($0.date)" })
    }

    /// The flight that counts at this moment: the first one that hasn't landed, else the last.
    private func current(_ ms: Double) -> Segment? { option.segments.first { lands($0) > ms } ?? option.segments.last }

    /// A lookup for the flight that counts, in its live window only; the others keep what this session already knows.
    private func look() async {
        if let s = current(Date().timeIntervalSince1970 * 1000), s.inLiveWindow { _ = try? await FlightCache.shared.leg(s.ref) }
        await read()
    }

    private func read() async {
        var out: [String: Leg] = [:]
        for s in option.segments { if let l = await FlightCache.shared.peek(s.ref) { out[s.ref.id] = l } }
        if out != legs { legs = out }
    }

    // MARK: the row

    @ViewBuilder private func row(_ now: Date) -> some View {
        let ms = now.timeIntervalSince1970 * 1000
        if let first = option.segments.first, let last = option.segments.last, let at = current(ms) {
            let ahead = option.segments.first { leaves($0) > ms }
            let seat = ahead ?? last
            let gone = leaves(first) <= ms && !cancelled(first)
            let got = option.segments.last { Marks.get($0) == "on" }
            let on = got != nil && (got == seat || ahead == nil)
            let leg = legs[at.ref.id]
            let status = leg?.status2 ?? FlightStatus.of(status: nil, depAbs: at.depAbs, arrAbs: at.arrAbs, depDelay: nil, arrDelay: nil, live: false)
            let quiet = status.label == "Scheduled" || status.label == "On time"
            let over = gone && ahead == nil
            let ref = seat.seat(legs[seat.ref.id])
            HStack(alignment: .center, spacing: 12) {
                tile
                VStack(alignment: .leading, spacing: 3) {
                    time(first)
                    Text(sub(first: first, gone: gone)).font(.system(size: subSize)).monospacedDigit().foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                    // On the way: which flight the seats at the end of the row are about.
                    if gone, let next = ahead {
                        Text(nextWords(next)).font(.system(size: subSize, weight: .medium)).monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !over, !quiet { statusTag(status) }
                    if let night = option.night { NightTag(kind: night, tint: Theme.ink2) }
                }
                Spacer(minLength: 6)
                if over, !on {
                    if !quiet { statusTag(status) }
                } else {
                    SeatMini(seats: Seen.shared.numbers(ref), guess: ref.guess, ink: .page, got: on, party: Seen.shared.party,
                             depAbs: ref.depAbs, most: narrow ? 9 : 12,
                             status: over && !quiet ? (text: status.label, color: status.color) : nil, now: now)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 13)
            .contentShape(.rect)
            // One sentence for VoiceOver, like the website's row.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken(first: first, gone: gone, status: status,
                                       seats: over && !on ? nil : SeatLine.spoken(Seen.shared.numbers(ref), guess: ref.guess, got: on, now: now)))
        }
    }

    /// "First choice: DL1234, leaves 8:20 PM, gate B14, Delayed 25 minutes, Good chance, 6 seats to spare…"
    private func spoken(first: Segment, gone: Bool, status: FlightStatus, seats: String?) -> String {
        let l = legs[first.ref.id]
        var parts = ["\(index == 0 ? "First choice" : "Backup \(index)"): \(flights)"]
        if let t = l?.depBest ?? first.time { parts.append("leaves \(Clock.show(t))") }
        if first.date != tripDate { parts.append(Day.on(first.date)) }
        if !gone, let g = l?.gates?.depGate { parts.append("gate \(g)") }
        parts.append(HomeHero.spokenStatus(status.label))
        if let seats { parts.append(seats) }
        return parts.joined(separator: ", ")
    }

    /// The letter flips over when the option moves (B becomes A). A split-flap card: lighter top flap, darker bottom
    /// one, a hairline where they meet.
    private var tile: some View {
        FlapText(String(UnicodeScalar(UInt8(65 + min(index, 25)))))
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(index == 0 ? Theme.background : Theme.ink2)
            .frame(width: 28, height: 28)
            .background {
                VStack(spacing: 0) {
                    index == 0 ? Theme.tileATop : Theme.tileTop
                    index == 0 ? Theme.tileABottom : Theme.tileBottom
                }
            }
            .flapSeam()
            .clipShape(.rect(cornerRadius: 7))
    }

    /// When it leaves: the live time, with the timetable's crossed out beside it once it has moved.
    @ViewBuilder private func time(_ s: Segment) -> some View {
        let best = legs[s.ref.id]?.depBest ?? s.time
        if let best {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(Clock.show(best)).font(.system(size: timeSize, weight: .semibold))
                if let old = s.time, old != best {
                    Text(Clock.show(old)).font(.system(size: 14)).strikethrough().foregroundStyle(Theme.ink2)
                        .accessibilityLabel("was \(Clock.show(old))")
                }
            }
            .monospacedDigit().lineLimit(1)
        } else {
            Text(flights).font(.system(size: timeSize, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    private var flights: String { option.segments.map(\.flight).joined(separator: " + ") }

    /// "DL100 + DL200, 1 stop, Tomorrow, gate B12": only what's needed.
    private func sub(first: Segment, gone: Bool) -> String {
        var parts: [String] = []
        if (legs[first.ref.id]?.depBest ?? first.time) != nil { parts.append(flights) }
        let stops = option.segments.count - 1
        if stops > 0 { parts.append("\(stops)\u{00A0}stop\(stops > 1 ? "s" : "")") }
        if first.date != tripDate { parts.append(Day.label(first.date)) }
        if !gone, let g = legs[first.ref.id]?.gates?.depGate { parts.append("gate\u{00A0}\(g)") }
        return parts.joined(separator: ", ")
    }

    private func nextWords(_ s: Segment) -> String {
        let l = legs[s.ref.id]
        return ["Next: \(s.flight)", (l?.depBest ?? s.time).map { Clock.show($0) }, l?.gates?.depGate.map { "gate\u{00A0}\($0)" }]
            .compactMap { $0 }.joined(separator: ", ")
    }

    private func statusTag(_ status: FlightStatus) -> some View {
        HStack(spacing: 6) {
            Circle().fill(status.color).frame(width: 7, height: 7).pulseRing(pulse, color: Theme.ok)
            Text(status.label).font(.system(size: subSize, weight: .medium)).monospacedDigit().foregroundStyle(status.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A flight on Home, laid out like the flight screen (the website's PlanFlightCard). Live status is
/// fetched only from 6 hours before departure to 2 hours after landing (saves flight-data quota).
struct PlanFlightCard: View {
    let seg: Segment
    var weather: TripWx?
    @State private var leg: Leg?
    @State private var depCity: String?
    @State private var arrCity: String?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let depAbs = leg?.depAbs ?? seg.depAbs
        let arrAbs = leg?.arrAbs ?? seg.arrAbs
        let status = leg?.status2 ?? FlightStatus.of(status: nil, depAbs: depAbs, arrAbs: arrAbs, depDelay: nil, arrDelay: nil, live: false)
        TimelineView(.periodic(from: .now, by: 15)) { _ in
            FlightCard(
                flight: seg.flight, airline: seg.airlineCode, dep: seg.dep, arr: seg.arr,
                depCity: depCity, arrCity: arrCity,
                depBest: leg?.depBest, depSched: leg?.depScheduled ?? seg.time, depDelay: leg?.times?.depDelay,
                arrBest: leg?.arrBest, arrSched: leg?.arrScheduled ?? seg.arrTime, arrDelay: leg?.times?.arrDelay,
                plus: leg?.plusDays ?? seg.plusDays,
                minutes: leg?.duration ?? (depAbs != nil && arrAbs != nil ? (arrAbs! - depAbs!) / 60000 : nil),
                progress: leg?.progress ?? clockProgress(depAbs, arrAbs),
                status: status
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(Day.label(seg.date)).font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                        if let g = leg?.gates, g.depGate != nil || g.depTerminal != nil {
                            Text("Departs \(seg.dep)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            if let t = g.depTerminal { GateChip(value: t) }
                            GateChip(value: g.depGate, strong: true).copyOnTap(g.depGate).gateTick(g.depGate)
                            GateWas(was: GateMemory.was(g.depGate, flight: seg.flight, date: seg.date, airport: seg.dep))
                        }
                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
                    }
                    if let w = weather {
                        Text(weatherLine(w)).font(.footnote).foregroundStyle(w.storm ? Theme.warn : .secondary)
                    }
                }
            }
        }
        .task(id: seg) {
            depCity = await Airports.shared.get(seg.dep)?.city
            arrCity = await Airports.shared.get(seg.arr)?.city
            guard seg.inLiveWindow else { return }
            leg = try? await FlightCache.shared.leg(seg.ref)
            // While Home is open, live flights refresh every 5 minutes (the cache keeps it to one lookup).
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                if let l = try? await FlightCache.shared.leg(seg.ref) { leg = l }
            }
        }
        // Coming back to the app: check straight away instead of waiting out the 5-minute timer, which
        // iPhone pauses in the background (the 5-minute cache still keeps it to one lookup).
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, seg.inLiveWindow else { return }
            Task { if let l = try? await FlightCache.shared.leg(seg.ref) { leg = l } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .wpLiveRefreshed)) { _ in
            guard seg.inLiveWindow else { return }
            Task { if let l = try? await FlightCache.shared.leg(seg.ref) { leg = l } }
        }
    }

    private func clockProgress(_ d: Double?, _ a: Double?) -> Double {
        guard let d, let a, a > d else { return 0 }
        let now = Date().timeIntervalSince1970 * 1000
        return min(1, max(0, (now - d) / (a - d)))
    }

    private func weatherLine(_ w: TripWx) -> String {
        var s = "\(w.storm ? "Storms possible" : "Landing to") in \(seg.arr): "
        if let t = w.tempF { s += "\(Int(t))°F" }
        if let c = w.condition { s += ", \(c.lowercased())" }
        if let p = w.precipChance, p >= 40 { s += " (\(Int(p))% chance of rain)" }
        return s
    }
}

/// The bell's list from the last check (once a minute on Home), for this session only. Gone on sign-out.
@MainActor enum InboxMemory { static var items: [InboxItem]? }

/// The notification bell: everything Waypoint sent you (answers to requests, flight alerts...).
struct InboxView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    /// Home's last check of the bell first, so the list is there as the sheet grows; then the server's.
    @State private var items: [InboxItem] = InboxMemory.items ?? []
    @State private var loaded = InboxMemory.items != nil
    @State private var deleting: InboxItem?
    @State private var confirmClear = false

    /// Waypoint's own look (not a stock list): title on the page colour, "New" and "Earlier" cards, each row with an
    /// icon for what it's about (gate, delay, landed, answer…), a short time and a blue dot while unread.
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Notifications").font(.system(size: 30, weight: .semibold))
                            Text(subtitle).font(.subheadline).foregroundStyle(Theme.ink2)
                        }
                        Spacer()
                        if items.contains(where: { !$0.read }) {
                            Button("Mark all read") {
                                Task { let _: Empty? = try? await API.shared.send("api/inbox/read", body: ["id": "all"]); await load() }
                            }
                            .font(.subheadline.weight(.semibold))
                        }
                    }
                    if loaded && items.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "bell").font(.system(size: 30)).foregroundStyle(.tertiary)
                            Text("You're all caught up").font(.headline)
                            Text("Answers to your requests and alerts about your flights show up here.")
                                .font(.subheadline).foregroundStyle(Theme.ink2).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 40)
                    }
                    let fresh = items.filter { !$0.read }, old = items.filter(\.read)
                    if !fresh.isEmpty { section("New", fresh) }
                    if !old.isEmpty { section("Earlier", old) }
                    if !items.isEmpty {
                        Text("Press and hold one to delete it.").font(.caption).foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 30)
            }
            .background(Theme.background.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }.sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .topBarTrailing) {
                    HeaderMore(title: "Notifications") {[
                        WPAction("Mark all as read", icon: "envelope.open") {
                            Task { let _: Empty? = try? await API.shared.send("api/inbox/read", body: ["id": "all"]); await load() }
                        },
                        WPAction("Clear all", icon: "trash", destructive: true) { confirmClear = true },
                    ]}
                }.sharedBackgroundVisibility(.hidden)
            }
            .task { await load() }
            .refreshable { await load() }
            .wpActions(item: $deleting, title: { _ in "Delete this notification?" }) { n in
                [WPAction("Delete", icon: "trash", destructive: true) {
                    Task {
                        let _: Empty? = try? await API.shared.send("api/inbox/\(n.id)", method: "DELETE")
                        withAnimation(.wpSpring) { items.removeAll { $0.id == n.id } }
                    }
                }]
            }
            .wpActions("Clear all notifications?", isPresented: $confirmClear) {
                [WPAction("Clear all", icon: "trash", destructive: true) {
                    Task { let _: Empty? = try? await API.shared.send("api/inbox/all", method: "DELETE"); await load() }
                }]
            }
        }
    }

    private var subtitle: String {
        let n = items.filter { !$0.read }.count
        return n == 0 ? "Nothing new" : "\(n) new"
    }

    private func section(_ title: String, _ list: [InboxItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.caption.weight(.bold)).foregroundStyle(.secondary).padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(Array(list.enumerated()), id: \.element.id) { i, n in
                    if i > 0 { Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, 66) }
                    row(n)
                }
            }
            .background(Theme.card, in: .rect(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.cardLine))
            .shadow(color: Theme.shadow, radius: 8, y: 3)
        }
    }

    private func row(_ n: InboxItem) -> some View {
        let look = Self.look(n)
        return Group {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: look.icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(look.tint)
                    .frame(width: 38, height: 38).background(look.tint.opacity(0.14), in: .rect(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(n.title).font(.system(size: 16, weight: n.read ? .medium : .semibold)).foregroundStyle(.primary).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(Self.ago(n.at)).font(.caption).foregroundStyle(.tertiary).monospacedDigit()
                        if !n.read { Circle().fill(Color.accentColor).frame(width: 8, height: 8) }
                    }
                    if !n.body.isEmpty {
                        Text(n.body).font(.subheadline).foregroundStyle(Theme.ink2).multilineTextAlignment(.leading).lineLimit(3)
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .contentShape(.rect)
        }
        .wpTapHold(n.title, tap: {
            Task {
                let _: Empty? = try? await API.shared.send("api/inbox/read", body: ["id": n.id])
                dismiss()
                app.open(n.url)
            }
        }, actions: { [WPAction("Delete", icon: "trash", destructive: true) { deleting = n }] })
    }

    /// An icon and colour for what the notification is about, read from its kind and words.
    static func look(_ n: InboxItem) -> (icon: String, tint: Color) {
        let t = (n.title + " " + n.body).lowercased()
        if t.contains("cancel") { return ("xmark.octagon.fill", Theme.bad) }
        if t.contains("missed connection") || t.contains("tight connection") { return ("exclamationmark.triangle.fill", Theme.warn) }
        if t.contains("delay") || t.contains("late") { return ("clock.fill", Theme.warn) }
        if t.contains("gate") { return ("door.left.hand.open", Color.accentColor) }
        if t.contains("landed") || t.contains("arrived") { return ("airplane.arrival", Theme.ok) }
        if t.contains("took off") || t.contains("departed") || t.contains("in the air") { return ("airplane.departure", Color.accentColor) }
        switch n.kind {
        case "answer", "request": return ("bubble.left.and.bubble.right.fill", Color.accentColor)
        case "news": return ("star.fill", Theme.warn)
        case "support": return ("questionmark.bubble.fill", Color.accentColor)
        case "feedback": return ("text.bubble.fill", Color.accentColor)
        case "admin": return ("gauge.with.dots.needle.67percent", Theme.warn)
        default: return ("bell.fill", Color.accentColor)
        }
    }

    /// "now", "5 min", "3h", "2d".
    static func ago(_ ms: Double) -> String {
        let s = max(0, Date().timeIntervalSince1970 - ms / 1000)
        if s < 60 { return "now" }
        if s < 3600 { return "\(Int(s / 60)) min" }
        if s < 86400 { return "\(Int(s / 3600))h" }
        return "\(Int(s / 86400))d"
    }

    private func load() async {
        if let r: InboxReply = try? await API.shared.get("api/inbox") {
            items = r.list
            InboxMemory.items = r.list
        }
        loaded = true
    }
}

struct AirlineLogo: View {
    let code: String
    var size: CGFloat = 36
    var body: some View {
        AsyncImage(url: API.shared.url("api/logo/\(code)", ["v": "2"])) { phase in
            if let img = phase.image {
                img.resizable().scaledToFit()
            } else {
                Text(code).font(.caption.weight(.bold)).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .background(Color.white, in: .rect(cornerRadius: size * 0.25))
        .clipShape(.rect(cornerRadius: size * 0.25))
    }
}


/// Every option in one trip (first choice and backups), each flight as its full card, opened from the trip's heading.
/// Tap a card for the flight screen; Check loads per option goes to the employee travel site.
private struct TripAllSheet: View {
    let plan: Plan
    let from: String
    let to: String
    let codes: String
    let subtitle: String
    let weather: (Segment) -> TripWx?
    let move: (Int, Int) async -> Void
    let open: (FlightRef) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var moving = false

    /// Each plan by its flights and days, so the arrows slide it instead of redrawing the list.
    private struct Slot: Identifiable { let id: String; let index: Int; let option: TripOption }
    private var slots: [Slot] {
        zip(plan.optionIDs, plan.options).enumerated().map { Slot(id: $0.element.0, index: $0.offset, option: $0.element.1) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        TripHeading(from: from, to: to, codes: codes, size: 25, lines: 2)
                        Text(subtitle).font(.subheadline).foregroundStyle(Theme.ink2)
                    }
                    Spacer()
                    Button { dismiss() } label: {
                        CloseCircle()
                    }
                    .accessibilityLabel("Close")
                }
                ForEach(slots) { slot in
                    let i = slot.index, option = slot.option
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            PlanTitle(index: i, count: plan.options.count, option: option)
                            Spacer(minLength: 0)
                            if plan.options.count > 1 {
                                // Move this plan up or down: it becomes Plan A, B, C… by its place.
                                HStack(spacing: 0) {
                                    arrow("arrow.up", "Move Plan \(letter(i)) up", enabled: i > 0) { await move(i, i - 1) }
                                    Rectangle().fill(Theme.line).frame(width: 1, height: 18)
                                    arrow("arrow.down", "Move Plan \(letter(i)) down", enabled: i < plan.options.count - 1) { await move(i, i + 1) }
                                }
                                .background(Theme.sunken, in: .capsule)
                            }
                        }
                        ForEach(Array(option.segments.enumerated()), id: \.offset) { _, s in
                            Button { open(s.ref) } label: { PlanFlightCard(seg: s, weather: weather(s)) }
                                .buttonStyle(PressStyle(scale: 0.98))
                        }
                        if let s = option.segments.first(where: { !$0.seat().left }) ?? option.segments.first {
                            CheckLoadsButton(flight: s.seat()) { TravelSite.open(s) }
                        }
                    }
                }
                Text(plan.options.count > 1
                     ? "Use the arrows to change which flight is Plan A and which are backups. Check loads copies the flight number and opens your employee travel site. Tap a flight for all its details."
                     : "Check loads copies the flight number and opens your employee travel site. Tap a flight for all its details.")
                    .font(.footnote).foregroundStyle(Theme.ink2)
            }
            .padding(18)
        }
        .background(Theme.background.ignoresSafeArea())
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .seenHost(1)
        .animation(.wpSpring, value: plan.options.map { $0.segments.map(\.flight) })
    }

    private func letter(_ i: Int) -> String { String(UnicodeScalar(UInt8(65 + min(i, 25)))) }

    private func arrow(_ icon: String, _ label: String, enabled: Bool, run: @escaping () async -> Void) -> some View {
        Button {
            guard !moving else { return }
            moving = true
            Task { await run(); moving = false }
        } label: {
            Image(systemName: icon).font(.system(size: 13, weight: .bold))
                .frame(width: 38, height: 34)
                .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.35))
        }
        .buttonStyle(PressStyle(scale: 0.9))
        .disabled(!enabled || moving)
        .accessibilityLabel(label)
    }
}

/// A trip's heading: the two cities in bold with a plane between them, the airport codes small above.
struct TripHeading: View {
    let from: String
    let to: String
    let codes: String
    var size: CGFloat = 21
    var lines = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !codes.isEmpty {
                Text(codes).font(.system(size: 11.5, weight: .bold)).tracking(1.4).foregroundStyle(Color.accentColor)
            }
            Text("\(Text(from))  \(Text(Image(systemName: "airplane")).font(.system(size: size * 0.62, weight: .semibold)).foregroundStyle(Theme.ink2))  \(Text(to))")
                .font(.system(size: size, weight: .bold))
                .tracking(-0.3)
                .lineLimit(lines).minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(from) to \(to)")
    }
}

/// The last trips Home got from the server (GET /api/sync), kept on this iPhone: Home opens with them at once and still
/// shows them with no signal, like the website's copy in the browser. One file per account in Application Support,
/// all deleted on sign-out (AppState.endLocally), so the next person on this phone never sees them.
enum HomeCache {
    private static var dir: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("home-cache", isDirectory: true)
    }

    private static func file(_ uid: String) -> URL? {
        let safe = uid.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        guard !safe.isEmpty else { return nil }
        return dir?.appendingPathComponent("plans-\(safe).json")
    }

    static func save(_ data: Data, for uid: String) {
        guard let dir = dir, let url = file(uid) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func load(for uid: String) -> Data? {
        file(uid).flatMap { try? Data(contentsOf: $0) }
    }

    /// A flight as it's saved in one of the trips, without asking the server.
    static func segment(flight: String, date: String, for uid: String) -> Segment? {
        guard let data = load(for: uid), let r = try? JSONDecoder().decode(SyncReply.self, from: data) else { return nil }
        return r.plans.flatMap(\.options).flatMap(\.segments).first { $0.flight == flight && $0.date == date }
    }

    static func clear() {
        if let dir = dir { try? FileManager.default.removeItem(at: dir) }
    }
}
