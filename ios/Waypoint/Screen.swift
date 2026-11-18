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

/// The look shared with the website: a blue area on top, the content on a rounded sheet over it.
struct HeroScreen<Hero: View, Content: View>: View {
    @ViewBuilder let hero: () -> Hero
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                hero()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 52)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LinearGradient(colors: [Theme.heroA, Theme.heroB], startPoint: .top, endPoint: .bottom))
                content()
                    .padding(.horizontal, 16).padding(.top, 20).padding(.bottom, 24)
                    .frame(maxWidth: .infinity, minHeight: 560, alignment: .top)
                    .background(Theme.background, in: UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30))
                    .padding(.top, -30)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        // Blue behind the top (so pulling down shows more blue), the page color behind the rest.
        .background {
            VStack(spacing: 0) {
                Theme.heroA.frame(height: 420)
                Theme.background
            }
            .ignoresSafeArea()
        }
        .containerBackground(Theme.background, for: .navigation)
        .toolbarBackground(.hidden, for: .navigationBar)
    }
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

/// Ask Waypoint, in the same spot as on the website (the chat bubble at the top of each screen). It opens the
/// website's Ask Waypoint (the same rule-based helper and trip planner) in a sheet.
struct AskButton: View {
    var onBlue = true
    @EnvironmentObject private var app: AppState
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            Image(systemName: "ellipsis.bubble")
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(onBlue ? Color.white : Color.accentColor)
                .frame(width: 42, height: 42)
                .background(onBlue ? Color.white.opacity(0.14) : Color.accentColor.opacity(0.12), in: .circle)
        }
        .buttonStyle(PressStyle(scale: 0.9))
        .accessibilityLabel("Ask Waypoint")
        .sheet(isPresented: $open) {
            NavigationStack {
                WebTab(page: "plan", title: "Ask Waypoint", query: ["ask": "1"])
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { open = false }.foregroundStyle(.white) } }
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

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(items, id: \.id) { item in
                    Button {
                        guard item.id != selected else { return }
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(.wpSpring) { pick(item.id) }
                    } label: {
                        Text(item.label).font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14).frame(height: 36)
                            .foregroundStyle(item.id == selected ? Color.white : Color.primary)
                            .background {
                                // One blue pill that slides to the chosen item.
                                if item.id == selected {
                                    Capsule().fill(Color.accentColor).matchedGeometryEffect(id: "pill", in: pill)
                                }
                            }
                            .contentShape(.capsule)
                    }
                    .buttonStyle(PressStyle(scale: 0.95))
                }
            }
            .animation(.wpSpring, value: selected)
            .padding(4)
            .background(Theme.card, in: .capsule)
            .shadow(color: Theme.shadow, radius: 10, y: 4)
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
