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
