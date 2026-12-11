import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The Files picker for importing a file. It hands over a copy of the file chosen, never the file itself (Dec 2026,
/// the user's report: tapping a file in the picker did nothing, as it had in another app of theirs). SwiftUI's
/// .fileImporter opens a file in place, which needs a File Provider bookmark that iPhone makes for the app's identity.
/// An app put on the iPhone with a signing tool, or run inside another app such as LiveContainer, has a signature that
/// doesn't match its bundle id, so that bookmark can't be used and the picker hands nothing back. A copy (asCopy: true)
/// lands in the app's own tmp folder and needs no bookmark, so it works however the app was installed; the picker also
/// downloads an iCloud file first. Use this for every file import, never .fileImporter.
@MainActor
enum FilePicker {
    /// The picker's delegate, kept until the picker reports back (UIKit holds its delegate weakly).
    private static var helper: Helper?

    /// Shows the picker over whatever is on screen. `picked` gets the copy (read it, then `discard` it), or nil when the
    /// picker is closed without a choice.
    static func pick(_ types: [UTType], picked: @escaping (URL?) -> Void) {
        guard let top = topController(), !(top is UIDocumentPickerViewController) else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        let h = Helper { url in
            helper = nil
            picked(url)
        }
        helper = h
        picker.delegate = h
        top.present(picker, animated: true)
    }

    /// Deletes a copy the picker made once it has been read. Only ever a file in the app's own tmp folder, so the
    /// person's original file is never touched.
    nonisolated static func discard(_ url: URL) {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).resolvingSymlinksInPath().path
        guard url.isFileURL, url.resolvingSymlinksInPath().path.hasPrefix(tmp) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func topController() -> UIViewController? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        var top = (windows.first { $0.isKeyWindow } ?? windows.first)?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    @MainActor
    private final class Helper: NSObject, UIDocumentPickerDelegate {
        let done: (URL?) -> Void
        init(_ done: @escaping (URL?) -> Void) { self.done = done }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { done(urls.first) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { done(nil) }
    }
}
