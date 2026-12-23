import SwiftUI
import UIKit

// Fluid moves (Dec 2026, the user's recording: the menus at the top and the tab switches felt abrupt). Three ideas from
// well-made apps: a menu grows out of the button that opened it and goes back into it (Apple's "Designing Fluid
// Interfaces", iOS 26's own sheets), a tab switch moves a little toward the tab you tapped (the Family wallet), and
// the old page fades out before the new one fades in, so two pages of words never lie on top of each other (Google's
// "fade through"). All of them are quick, and can be stopped or turned back halfway.

// MARK: - Tab switches

/// The page change behind a tap on the dock: a picture of the page you leave fades out while drifting away, and the new
/// page comes in from the side of the tab you tapped.
///
/// Core Animation only, never SwiftUI: SwiftUI's animations stand still while a new page is being built (the dock's
/// earlier stutter). The picture covers the page until the new one is really on screen, then both moves run on
/// iPhone's render server. The new page's own frame, opacity and transform are never changed (the animations are
/// added on top and remove themselves), so nothing can be left halfway.
@MainActor
enum PageSlide {
    /// The tab view's controller (TabBarHider hands it over).
    static weak var tabs: UITabBarController?
    private static weak var cover: UIView?
    /// The page just left, kept out of sight while the new one comes in.
    private static weak var hidden: UIView?
    /// Counts switches, so only the latest one runs on.
    private static var run = 0

    /// Called just before the tab changes, while the old page is still on screen (TabState).
    static func leaving(_ from: AppTab, for to: AppTab) {
        run += 1
        cover?.removeFromSuperview()
        hidden?.layer.removeAnimation(forKey: "wp.hide")
        guard from != to, let c = tabs, let old = c.selectedViewController, let page = old.viewIfLoaded,
              let window = c.view.window, UIApplication.shared.applicationState == .active,
              // Under a sheet nobody sees the switch.
              window.rootViewController?.presentedViewController == nil,
              let picture = page.snapshotView(afterScreenUpdates: false) else { return }
        // What shows between the two pages: the theme's page colour.
        c.view.backgroundColor = Look.current.palette.pageUI
        picture.frame = page.convert(page.bounds, to: c.view)
        picture.isUserInteractionEnabled = false
        picture.accessibilityElementsHidden = true
        c.view.addSubview(picture)
        // Above whatever the tab view adds for its own fade while the new page is being built: that lay on top of the
        // picture, so the new page showed, vanished and came in again.
        picture.layer.zPosition = 1
        cover = picture
        let order = DockView.items.map(\.tab)
        let forward = (order.firstIndex(of: to) ?? 0) > (order.firstIndex(of: from) ?? 0)
        wait(run, c, old, picture, forward ? 1 : -1, until: CACurrentMediaTime() + 2.5, seen: nil)
    }

    /// Until the new page is on screen (a page opened for the first time takes a few frames to build) and knows where
    /// the clock is: a page shown before that sat with its title under it for a moment. By the clock, not by a number of
    /// looks: after half a second of those it gave up on a slow first opening (the keyboard was still coming up), and
    /// the tab view's own fade played over a page that wasn't in place. `seen` = when the new page was first there.
    private static func wait(_ mine: Int, _ c: UITabBarController, _ old: UIViewController, _ picture: UIView,
                             _ side: CGFloat, until: Double, seen: Double?) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.008) {
            guard mine == run else { return picture.removeFromSuperview() }
            let page = c.selectedViewController.flatMap { $0 === old ? nil : $0.viewIfLoaded }
            // The tab view's own fade ends at once: the new page only learns its safe area when it's over.
            let now = CACurrentMediaTime()
            var seen = seen
            if let page, page.window != nil {
                endFade(page, old.viewIfLoaded, picture)
                if seen == nil { seen = now; page.setNeedsLayout(); c.view.setNeedsLayout() }
            }
            if let page, let window = page.window, let s = seen,
               page.safeAreaInsets.top >= window.safeAreaInsets.top || now - s > 0.3 {
                // The heavy part (laying the page out) now, under the picture; the moves one turn later.
                c.view.bringSubviewToFront(picture)
                c.view.layoutIfNeeded()
                DispatchQueue.main.async {
                    guard mine == run else { return picture.removeFromSuperview() }
                    play(page, old.viewIfLoaded, picture, side)
                }
            } else if now < until {
                wait(mine, c, old, picture, side, until: until, seen: seen)
            } else {
                picture.removeFromSuperview()
            }
        }
    }

    /// Everything goes to the screen together, at the end of this run-loop turn. Setting the opacity first opens the
    /// turn's own transaction, so the one below is part of it: on its own it would be sent at once, and the old page
    /// faded out over a new one that wasn't finished or moving yet. For the same reason no start times here: each
    /// animation starts when it reaches the screen, and the new page's short wait is part of its fade.
    private static func play(_ page: UIView, _ old: UIView?, _ picture: UIView, _ side: CGFloat) {
        let still = UIAccessibility.isReduceMotionEnabled
        let far: CGFloat = still ? 0 : 40 * side
        // iPhone's tab view cross-fades its pages by itself (iOS 18 and later), so both titles showed through each
        // other: its fade goes straight to its end, and the old page stays out of sight. Only these two pages are
        // touched; never switch animations off for the whole app here (UIView.setAnimationsEnabled).
        endFade(page, old, picture)
        if let old, !page.isDescendant(of: old) {
            let hide = CABasicAnimation(keyPath: "opacity")
            hide.fromValue = 0
            hide.toValue = 0
            hide.duration = 0.6
            old.layer.add(hide, forKey: "wp.hide")
            hidden = old
        }
        picture.layer.opacity = 0
        CATransaction.begin()
        CATransaction.setCompletionBlock { picture.removeFromSuperview() }
        defer { CATransaction.commit() }

        // The old page: out first, drifting away from the tab you tapped.
        picture.layer.add(fade(1, 0, 0.1), forKey: "wp.out")
        if !still {
            let drift = CABasicAnimation(keyPath: "transform.translation.x")
            drift.fromValue = 0
            drift.toValue = -far * 0.4
            drift.duration = 0.12
            drift.timingFunction = CAMediaTimingFunction(name: .easeOut)
            smooth(drift)
            picture.layer.add(drift, forKey: "wp.drift")
        }

        // The new page: in once the old words are nearly gone, gliding to its place (a spring without a bounce).
        let into = CAKeyframeAnimation(keyPath: "opacity")
        into.values = [0, 0, 1]
        into.keyTimes = [0, 0.28, 1]
        into.duration = 0.25
        into.timingFunctions = [CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeOut)]
        smooth(into)
        page.layer.add(into, forKey: "wp.in")
        if !still {
            let glide = CASpringAnimation(perceptualDuration: 0.38, bounce: 0)
            glide.keyPath = "transform.translation.x"
            glide.fromValue = far
            glide.toValue = 0
            glide.duration = glide.settlingDuration
            smooth(glide)
            page.layer.add(glide, forKey: "wp.glide")
        }
    }

    /// The tab view's own fade, straight to its end.
    private static func endFade(_ page: UIView, _ old: UIView?, _ picture: UIView) {
        for start in [page, old] {
            var v = start
            while let x = v, x !== picture.superview {
                x.layer.animationKeys()?.filter { $0.hasPrefix("opacity") }.forEach { x.layer.removeAnimation(forKey: $0) }
                v = x.superview
            }
        }
    }

    private static func fade(_ from: Float, _ to: Float, _ seconds: Double) -> CABasicAnimation {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = from
        a.toValue = to
        a.duration = seconds
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        smooth(a)
        return a
    }

    /// As fast as the screen goes (120 Hz).
    private static func smooth(_ a: CAAnimation) {
        a.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
    }
}

// MARK: - The profile menu

/// Where Home's profile picture sits on the screen. A plain box, not @State: it changes with every scroll step and
/// nothing on Home shows it.
final class AvatarSpot { var rect: CGRect = .zero }

/// The room the profile menu has when it drops down.
struct DropRoom {
    /// The height of the status bar: the menu starts just under the clock.
    var top: CGFloat = 0
    /// A short screen (iPhone SE, mini): the rows sit closer together.
    var compact = false
}

/// The profile menu: a solid panel that unrolls from the top of the screen while the profile picture travels from the
/// header to its place in the menu, growing on the way; closing plays it back. It can be caught at any moment: drag it
/// up and it follows the finger, let go and it carries on at that speed.
///
/// The menu is always built (from a moment after Home opens) and only moved. As a view inserted by a transition it was
/// see-through on the way (its words lay over Home's) and the switches' white segments ran behind their labels.
struct ProfileDrop<Menu: View>: View {
    @Binding var open: Bool
    let user: User?
    let start: AvatarSpot
    /// The menu, given the room it has and a way to say where its own profile picture goes.
    @ViewBuilder let menu: (DropRoom, @escaping (CGRect) -> Void) -> Menu

    /// How far the panel is open: 0 closed, 1 open (a finger can take it anywhere between).
    @State private var p: CGFloat = 0
    @State private var height: CGFloat = 0
    @State private var spot: CGRect = .zero
    @GestureState private var dragging = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        GeometryReader { geo in
            let top = geo.safeAreaInsets.top
            let full = geo.size.height + top + geo.safeAreaInsets.bottom
            // A strip of Home stays in sight under the panel (tapping it closes the menu).
            let most = full - 28
            // Taller than that (very large text): the menu scrolls inside the panel, and only a tap beside it closes it.
            let tall = height > most
            DropCurtain(p: p, height: min(height, most), from: start.rect == .zero ? spot : start.rect, to: spot, still: still,
                        user: user, tapOutside: { open = false },
                        menu: page(DropRoom(top: top, compact: full < 830), most: most, tall: tall)
                            .coordinateSpace(.named(ProfileSheet.space)))
                .simultaneousGesture(drag, including: tall ? .subviews : .all)
                .allowsHitTesting(open)
                .accessibilityHidden(!open)
                .accessibilityAddTraits(open ? .isModal : [])
                .accessibilityAction(.escape) { open = false }
        }
        .onChange(of: open, initial: true) { _, o in move(o) }
        // The system took the finger away (a call, a notification pulled down): carry on opening.
        .onChange(of: dragging) { _, d in if !d, open, p != 1 { move(true) } }
    }

    /// The menu at its own height, or in a scrolling window as tall as there is room for.
    @ViewBuilder private func page(_ room: DropRoom, most: CGFloat, tall: Bool) -> some View {
        let rows = menu(room) { if $0 != spot { spot = $0 } }
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        if tall {
            ScrollView { rows }.scrollIndicators(.hidden).frame(height: most)
        } else {
            rows
        }
    }

    private func move(_ o: Bool) {
        let a: Animation = still ? .easeOut(duration: 0.2)
            : o ? .spring(response: 0.42, dampingFraction: 0.88) : .spring(response: 0.34, dampingFraction: 1)
        withAnimation(a) { p = o ? 1 : 0 }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($dragging) { _, d, _ in d = true }
            .onChanged { v in
                guard open, height > 0 else { return }
                let y = v.translation.height
                // Up: with the finger. Down: it gives a little, like the end of a page.
                var t = Transaction()
                t.tracksVelocity = true
                withTransaction(t) { p = 1 + (y < 0 ? y : 40 * (1 - 1 / (y / 120 + 1))) / height }
            }
            .onEnded { v in
                guard open else { return }
                if v.predictedEndTranslation.height < -height * 0.3 { open = false } else { move(true) }
            }
    }
}

/// One frame of the profile menu, `p` of the way open.
private struct DropCurtain<Menu: View>: View, Animatable {
    var p: CGFloat
    let height: CGFloat
    /// The profile picture in Home's header, and its place in the open menu (both from the screen's top left).
    let from: CGRect
    let to: CGRect
    /// Reduce Motion: the panel fades in where it belongs.
    let still: Bool
    let user: User?
    let tapOutside: () -> Void
    let menu: Menu

    var animatableData: CGFloat {
        get { p }
        set { p = newValue }
    }

    var body: some View {
        let on = min(max(p, 0), 1)
        let shown = still ? height : max(0, height * p)
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: 32, bottomTrailingRadius: 32, style: .continuous)
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.4 * on)
                .contentShape(.rect)
                .onTapGesture(perform: tapOutside)
            shape.fill(Theme.background)
                .frame(height: shown)
                .shadow(color: .black.opacity(0.3 * on), radius: 24, y: 12)
            // The rows settle from a little higher and come up once there is a panel to stand on.
            menu
                .offset(y: still ? 0 : -44 * (1 - on))
                .opacity(still ? 1 : min(max((p - 0.15) / 0.5, 0), 1))
                .frame(height: shown, alignment: .top)
                .clipShape(shape)
            if to != .zero {
                let k = still ? 1 : p
                let x = from.midX + (to.midX - from.midX) * k, y = from.midY + (to.midY - from.midY) * k
                Avatar(user: user, size: to.width)
                    .scaleEffect(max(0.1, (from.width + (to.width - from.width) * k) / to.width))
                    .offset(x: x - to.width / 2, y: y - to.width / 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
        .opacity(p <= 0.001 ? 0 : still ? on : 1)
    }
}

// MARK: - Sheets that grow out of a button

extension View {
    /// The button a sheet comes out of: iOS grows the sheet from it and closes it back into it. The spot that grows is
    /// an empty one behind the button: iOS enlarges what it grows from, and the icon itself was blown up to fill the
    /// screen for a moment.
    func sheetSource(_ id: String, in space: Namespace.ID) -> some View {
        background {
            Color.clear.matchedTransitionSource(id: id, in: space) {
                $0.background(Theme.background).clipShape(.rect(cornerRadius: 20))
            }
        }
    }

    /// On the sheet's content: it grows out of the button marked with the same id.
    func growsFrom(_ id: String, in space: Namespace.ID) -> some View {
        navigationTransition(.zoom(sourceID: id, in: space))
    }
}
