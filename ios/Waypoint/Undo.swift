import SwiftUI
import UIKit

/// The small bar at the bottom of the screen (the website's toast): "Removed DL1234 from your trips. Undo", or a line
/// of news without a button. Waypoint still asks before it removes anything; this is for the moment after. It goes by
/// itself after a few seconds, waits while a finger rests on it, and stays much longer with VoiceOver.
@MainActor
@Observable
final class Toast {
    static let shared = Toast()

    struct Note: Identifiable {
        let id = UUID()
        let text: String
        /// Puts it back, and gives the words to show then.
        var undo: (() async throws -> String)? = nil
    }
    private(set) var note: Note?
    private(set) var busy = false
    /// The screens that can show it, in the order they opened: the tabs (0) and a sheet over them (1). A sheet covers
    /// the tabs' bar, so only the one on top shows it; when that sheet closes, the tabs take over.
    private(set) var hosts: [(id: UUID, level: Int)] = []
    @ObservationIgnored private var timer: Task<Void, Never>?

    var top: UUID? {
        let highest = hosts.map(\.level).max()
        return hosts.last { $0.level == highest }?.id
    }
    fileprivate func join(_ id: UUID, _ level: Int) {
        hosts.removeAll { $0.id == id }
        hosts.append((id, level))
    }
    fileprivate func leave(_ id: UUID) { hosts.removeAll { $0.id == id } }

    func show(_ text: String, undo: (() async throws -> String)? = nil) {
        note = Note(text: text, undo: undo)
        wait()
        UIAccessibility.post(notification: .announcement, argument: undo == nil ? text : "\(text) Undo is at the bottom of the screen.")
    }

    func hold(_ on: Bool) { if on { timer?.cancel() } else { wait() } }

    private func wait() {
        timer?.cancel()
        let slow = UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
        let time: Double = slow ? 40 : note?.undo == nil ? 5 : 7
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(time))
            if !Task.isCancelled, self?.busy == false { self?.note = nil }
        }
    }

    fileprivate func tapUndo() async {
        guard let undo = note?.undo, !busy else { return }
        timer?.cancel()
        busy = true
        defer { busy = false }
        do {
            let back = try await undo()
            Usage.track("undo")
            Haptic.success()
            show(back)
        } catch {
            // It can be tried again: what was taken out is still remembered here.
            show("Couldn't put it back. \(error.localizedDescription)", undo: undo)
        }
    }

    /// Signed out: nothing of this person's to put back.
    func forget() { timer?.cancel(); note = nil }
}

// MARK: - Taking something out of a synced list

extension Notification.Name {
    /// Undo put something back into a synced list, object = its name ("plans", "flown", "visited", "itineraries"): the
    /// screens that show that list read it again.
    static let wpRestored = Notification.Name("wpRestored")
}

extension Toast {
    typealias Item = [String: Any]

    /// "Removed DL1234 from My flights. Undo". was, left: the list before and after (SyncEdit.take).
    func removed(_ text: String, back: String, _ list: String, was: [Item], left: [Item], id: @escaping (Item) -> String) {
        guard left.count < was.count else { return } // another device had already removed it
        show(text) {
            try await SyncEdit.change(list) { $0 = PutBack.list($0, was: was, left: left, id: id) }
            NotificationCenter.default.post(name: .wpRestored, object: list)
            return back
        }
    }

    /// The same for trips on Home: whole ones, or plans taken out of a trip that stayed.
    func removedTrips(_ text: String, back: String, was: [Item], left: [Item]) {
        guard !NSArray(array: was).isEqual(to: left) else { return }
        show(text) {
            try await SyncEdit.change("plans") { $0 = PutBack.trips($0, was: was, left: left) }
            NotificationCenter.default.post(name: .wpRestored, object: "plans")
            return back
        }
    }
}

// MARK: - The bar

private struct ToastHost: ViewModifier {
    let level: Int
    let room: CGFloat
    @State private var id = UUID()
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        let toast = Toast.shared
        let note = toast.top == id ? toast.note : nil
        content
            .overlay(alignment: .bottom) {
                ZStack(alignment: .bottom) {
                    if let note {
                        ToastBar(note: note).id(note.id)
                            .transition(still ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: 440)
                .padding(.horizontal, 16).padding(.bottom, room)
                .animation(still ? .easeOut(duration: 0.15) : .wpSpring, value: note?.id)
            }
            .onAppear { toast.join(id, level) }
            .onDisappear { toast.leave(id) }
    }
}

extension View {
    /// Shows Toast's bar at the bottom. level: 0 the tabs, 1 a sheet over them. room: how far above the bottom edge.
    func toastHost(_ level: Int, room: CGFloat = 12) -> some View { modifier(ToastHost(level: level, room: room)) }
}

private struct ToastBar: View {
    let note: Toast.Note
    @GestureState private var held = false

    var body: some View {
        let toast = Toast.shared
        HStack(spacing: 8) {
            Text(note.text).font(.subheadline).foregroundStyle(Theme.card)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
            if note.undo != nil {
                Button { Task { await toast.tapUndo() } } label: {
                    // The word keeps its room while it's being put back, so the bar doesn't change size.
                    Text("Undo").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.card).opacity(toast.busy ? 0 : 1)
                        .overlay { if toast.busy { ProgressView().tint(Theme.card) } }
                        .padding(.horizontal, 16).frame(minHeight: 44)
                        .background(Theme.card.opacity(0.14), in: .rect(cornerRadius: 13))
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle(scale: 0.96))
                .disabled(toast.busy)
            }
        }
        .padding(.leading, 16).padding(.trailing, note.undo == nil ? 16 : 6).padding(.vertical, 5)
        .frame(minHeight: 48)
        .background(Theme.tileABottom, in: .rect(cornerRadius: 18, style: .continuous))
        // Its edge shows on the black screens too.
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.1)))
        .shadow(color: .black.opacity(0.28), radius: 14, y: 8)
        .simultaneousGesture(DragGesture(minimumDistance: 0).updating($held) { _, h, _ in h = true })
        .onChange(of: held) { _, h in toast.hold(h) }
        .accessibilityElement(children: .contain)
    }
}
