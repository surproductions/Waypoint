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

/// Scrolling down tucks the dock and flight bar away so the whole page shows; scrolling up (or reaching the top)
/// brings them back. MainView sets the action; screens outside the tabs get a no-op.
struct DockScrollKey: EnvironmentKey { static let defaultValue: (Bool) -> Void = { _ in } }
extension EnvironmentValues {
    var dockScroll: (Bool) -> Void {
        get { self[DockScrollKey.self] }
        set { self[DockScrollKey.self] = newValue }
    }
}

private struct DockFollowsScroll: ViewModifier {
    @Environment(\.dockScroll) private var report
    @State private var turn: CGFloat = 0 // where the current scroll direction began

    func body(content: Content) -> some View {
        content.onScrollGeometryChange(for: CGFloat.self) { g in g.contentOffset.y + g.contentInsets.top } action: { old, y in
            if y < 30 { report(false); turn = y; return }
            if y > old {
                if turn > y { turn = old } // changed direction: start counting again
                if y - turn > 24 { report(true) }
            } else if y < old {
                if turn < y { turn = old }
                if turn - y > 24 { report(false) }
            }
        }
    }
}

extension View {
    func dockFollowsScroll() -> some View { modifier(DockFollowsScroll()) }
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

/// ✕ that closes a sheet, a page or a card: one look everywhere.
struct CloseCircle: View {
    var body: some View {
        Image(systemName: "xmark").font(.system(size: 14, weight: .bold)).foregroundStyle(.primary)
            .frame(width: 36, height: 36).background(Theme.sunken, in: Circle())
            .contentShape(Circle())
    }
}

/// ⋯ inside a card or row (a plan, a commute, a flight in My flights): one look everywhere.
struct MoreDots: View {
    var body: some View {
        Image(systemName: "ellipsis").font(.system(size: 14, weight: .bold)).foregroundStyle(.primary)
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

    var body: some View {
        Button { open = true } label: {
            HeaderIcon("ellipsis.bubble", size: 18)
        }
        .buttonStyle(PressStyle(scale: 0.9))
        .accessibilityLabel("Ask Waypoint")
        .sheet(isPresented: $open) {
            NavigationStack {
                WebTab(page: "plan", title: "Ask Waypoint", query: ["ask": "1"])
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { open = false } }.sharedBackgroundVisibility(.hidden) }
            }
            .presentationDragIndicator(.visible)
        }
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
}

/// A row of pill choices, like the website's segmented switches (Flight / Departures / Arrivals / My flights …).
struct ModeSwitch: View {
    let items: [(id: String, label: String)]
    let selected: String
    let pick: (String) -> Void
    @Namespace private var pill

    /// The website's segmented switch (Dec 2026 look): the full width of the panels under it, a grey track, and one
    /// white segment that slides to the chosen item.
    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.id) { item in
                Button {
                    guard item.id != selected else { return }
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.wpSpring) { pick(item.id) }
                } label: {
                    Text(item.label).font(.subheadline.weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity).frame(height: 36)
                        .foregroundStyle(item.id == selected ? Color.primary : Theme.ink2)
                        .background {
                            if item.id == selected {
                                RoundedRectangle(cornerRadius: 8).fill(Theme.segment)
                                    .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                                    .matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle(scale: 0.96))
            }
        }
        .animation(.wpSpring, value: selected)
        .padding(3)
        .background(Theme.sunken, in: .rect(cornerRadius: 10))
        .frame(maxWidth: .infinity)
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
    var body: some View {
        ModeSwitch(items: items.enumerated().map { (id: String($0.offset), label: $0.element.1) },
                   selected: String(items.firstIndex { $0.0 == selection } ?? 0)) { id in
            if let i = Int(id), items.indices.contains(i) { selection = items[i].0 }
        }
    }
}

/// A tappable row inside a card (Settings, the profile sheet): icon, title, optional value, chevron.
struct CardRow: View {
    let icon: String
    let title: String
    var value: String? = nil
    var tint: Color = .accentColor
    var chevron = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(tint)
                    .frame(width: 32, height: 32).background(tint.opacity(0.12), in: .rect(cornerRadius: 10))
                Text(title).foregroundStyle(tint == Theme.bad ? Theme.bad : Color.primary)
                Spacer()
                if let value { Text(value).foregroundStyle(.secondary).lineLimit(1) }
                if chevron { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
            }
            .padding(.vertical, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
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
}

extension AnyTransition {
    /// Content that changes under a switch: fades and rises in, fades out.
    static let wpSwap = AnyTransition.asymmetric(
        insertion: .opacity.combined(with: .offset(y: 14)).combined(with: .scale(scale: 0.98, anchor: .top)),
        removal: .opacity)
}
