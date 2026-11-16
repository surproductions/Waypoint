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
