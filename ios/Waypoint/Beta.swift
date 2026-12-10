import SwiftUI
import UIKit

/// Beta tools, the same as the website's (server: lib/beta.js). The admin's switches decide whether the BETA label and
/// a one-time welcome show, and whether the survey is open. Everyone can send feedback (it lands in the admin's bell).
@MainActor
final class Beta: ObservableObject {
    static let shared = Beta()
    static let welcomeKey = "wp.betaWelcome"     // the welcome was shown on this iPhone
    static let surveyLaterKey = "wp.surveyLater" // "Later" on the survey card (hidden for 3 days)

    @Published var on = false
    @Published var surveyOpen = false
    @Published var answered = false
    private var lastLoad = Date.distantPast

    /// GET /api/beta, at most every 10 minutes unless forced (on open and when the app comes back to the front).
    func load(force: Bool = false) async {
        guard force || Date().timeIntervalSince(lastLoad) > 600 else { return }
        lastLoad = Date()
        struct Reply: Decodable {
            struct Survey: Decodable { let open: Bool; let answered: Bool }
            let on: Bool
            let survey: Survey
        }
        if let r: Reply = try? await API.shared.get("api/beta") {
            // Only real changes: each @Published write redraws Home, and this runs every time Home appears.
            if on != r.on { on = r.on }
            if surveyOpen != r.survey.open { surveyOpen = r.survey.open }
            if answered != r.survey.answered { answered = r.survey.answered }
        }
    }

    /// "app 1.0 (1)": sent with feedback, so the admin knows which build it came from.
    static var appVersion: String {
        let i = Bundle.main.infoDictionary
        return "app \(i?["CFBundleShortVersionString"] as? String ?? "?") (\(i?["CFBundleVersion"] as? String ?? "?"))"
    }

    /// "iPhone · iOS 26.1 · 393×852": the kind of device, never anything that identifies it.
    static var device: String {
        let d = UIDevice.current
        let size = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.bounds.size
        let parts: [String?] = [d.model, "iOS \(d.systemVersion)", size.map { "\(Int($0.width))×\(Int($0.height))" }]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }
}

/// The sheets the beta tools open (from the BETA label, a notification's link or the welcome check).
enum BetaSheet: String, Identifiable {
    case feedback, survey, welcome
    var id: String { rawValue }
}

/// Which features get used, so the admin knows what to improve: only the feature's name (e.g. "routes:search"),
/// never what was searched; the server counts people with a hash, not a name. Names are sent together 15 seconds
/// after the first one, or when the app goes to the background.
enum Usage {
    nonisolated static func track(_ name: String) {
        Task { @MainActor in UsageQueue.shared.add(name) }
    }
    nonisolated static func flush() {
        Task { @MainActor in UsageQueue.shared.flush() }
    }
}

@MainActor
final class UsageQueue {
    static let shared = UsageQueue()
    private var names: [String] = []
    private var timer: Task<Void, Never>?
    private var lastOpen = Date.distantPast

    func add(_ name: String) {
        guard AppState.shared.user != nil, names.count < 60 else { return }
        names.append(name)
        if timer == nil {
            timer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(15))
                if !Task.isCancelled { self?.flush() }
            }
        }
    }

    /// "Opened Waypoint": once per return to the front, at most every 10 minutes.
    func opened() {
        guard AppState.shared.user != nil, Date().timeIntervalSince(lastOpen) > 600 else { return }
        lastOpen = Date()
        add("app:open")
    }

    func flush() {
        timer?.cancel()
        timer = nil
        guard !names.isEmpty else { return }
        let events = names
        names = []
        Task.detached {
            // The server answers 204 (nothing to read), so the reply is ignored.
            let _: Empty? = try? await API.shared.send("api/usage", body: ["events": events, "src": "app"])
        }
    }
}

/// One answer to pick (the server's key and the words shown).
struct Choice: Identifiable {
    let id: String
    let label: String
    init(_ id: String, _ label: String) { self.id = id; self.label = label }
}

/// The survey's choices, the same keys and words as the server's (lib/beta.js QUESTIONS).
enum SurveyChoices {
    static let often = [Choice("daily", "Most days"), Choice("few", "A few times a week"), Choice("weekly", "About once a week"), Choice("less", "Less than that")]
    static let miss = [
        Choice("backups", "Backups (Plan A, B, C)"), Choice("status", "Live flight status"), Choice("alerts", "Phone alerts"),
        Choice("loads", "Shared loads"), Choice("estimates", "Standby estimates"), Choice("family", "Family link"),
        Choice("stays", "Hotel & car"), Choice("cost", "Cost estimates"), Choice("log", "My flights"),
        Choice("anywhere", "Where can I go?"), Choice("app", "iPhone app and Watch"), Choice("pdf", "Trip PDF"),
    ]
    static let pay = [Choice("no", "I wouldn't pay"), Choice("2.99", "$2.99 a month"), Choice("4.99", "$4.99 a month"),
                      Choice("7.99", "$7.99 a month"), Choice("yearly", "I'd rather pay yearly")]
    static let kinds = [Choice("bug", "Something is wrong"), Choice("idea", "Idea"), Choice("like", "Something I like"), Choice("other", "Other")]
}

/// Send feedback: what kind, a message, and (shown) the app version and iPhone model. Goes to the admin's bell.
struct FeedbackSheet: View {
    var page: String = "Home"
    @Environment(\.dismiss) private var dismiss
    @AppStorage("wp.fbDraft") private var text = ""
    @State private var kind = "bug"
    @State private var busy = false
    @State private var sent = false
    @State private var error: String?

    private var question: String {
        ["bug": "What went wrong? What did you tap, and what did you expect?", "idea": "What would you like Waypoint to do?",
         "like": "What works well for you?"][kind] ?? "Your message"
    }
    private var ready: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3 }

    var body: some View {
        NavigationStack {
            Group {
                if sent { done } else { form }
            }
            .navigationTitle("Send feedback")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(sent ? "Done" : "Cancel") { dismiss() } }.sharedBackgroundVisibility(.hidden)
                if !sent {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(busy ? "Sending…" : "Send") { Task { await send() } }.disabled(busy || !ready)
                    }.sharedBackgroundVisibility(.hidden)
                }
            }
        }
    }

    private var form: some View {
        Form {
            Section("What kind?") {
                Picker("What kind?", selection: $kind) {
                    ForEach(SurveyChoices.kinds) { c in Text(c.label).tag(c.id) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Section {
                TextField(question, text: $text, axis: .vertical).lineLimit(5...14)
            } header: { Text("Your message") } footer: {
                Text("Sent with the screen you were on (\(page)), the app version (\(Beta.appVersion)) and your iPhone model (\(Beta.device)), so problems are easier to find. Your name and email go with it so the admin can reply.")
            }
            if let error { Section { Text(error).foregroundStyle(Theme.bad) } }
            Section {
                Button { Task { await send() } } label: {
                    Text(busy ? "Sending…" : "Send").font(.headline).frame(maxWidth: .infinity)
                }
                .disabled(busy || !ready)
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var done: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 60)).foregroundStyle(Theme.ok)
                .symbolEffect(.bounce, value: sent)
            Text("Thank you!").font(.title2.weight(.bold))
            Text("Your message went to the admin. If you asked a question, they'll reply by email.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("Send another") { withAnimation { sent = false } }.buttonStyle(.wp)
                Button("Done") { dismiss() }.buttonStyle(.wpProminent)
            }
            .padding(.top, 8)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func send() async {
        guard ready, !busy else { return }
        busy = true; error = nil
        defer { busy = false }
        do {
            let _: Empty = try await API.shared.send("api/feedback", body: [
                "kind": kind, "text": text, "page": page, "version": Beta.appVersion, "device": Beta.device, "src": "app",
            ])
            text = ""
            withAnimation(.wpSpring) { sent = true }
            Haptic.success()
        } catch { self.error = error.localizedDescription }
    }
}

/// The end-of-beta survey: six questions, any may be skipped. Kept without names on the server.
struct SurveySheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var beta = Beta.shared
    @State private var often: String?
    @State private var miss: [String] = []
    @State private var pay: String?
    @State private var nps: Int?
    @State private var missing = ""
    @State private var other = ""
    @State private var phase = "loading" // loading, open, closed, sent, error
    @State private var answeredBefore = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case "loading": ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                case "closed": message("The survey is closed for now.", "Thank you for helping out!")
                case "sent": sentView
                case "error": message("Couldn't load the survey.", error ?? "Check your connection and try again.")
                default: form
                }
            }
            .navigationTitle("Help shape Waypoint")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(phase == "sent" ? "Done" : "Close") { dismiss() } }.sharedBackgroundVisibility(.hidden)
                if phase == "open" {
                    ToolbarItem(placement: .confirmationAction) { Button(busy ? "Sending…" : "Send") { Task { await send() } }.disabled(busy) }.sharedBackgroundVisibility(.hidden)
                }
            }
        }
        .task { await load() }
    }

    private var form: some View {
        Form {
            Section {
                Text(answeredBefore ? "You answered already. Change anything and send again to update your answers."
                     : "Six quick questions, about two minutes. Skip any you like.")
                Text("Anonymous: the admin sees the answers without names.").font(.footnote).foregroundStyle(.secondary)
            }
            Section("1. How often do you use Waypoint?") {
                ForEach(SurveyChoices.often) { c in
                    choice(c.label, on: often == c.id) { often = often == c.id ? nil : c.id }
                }
            }
            Section {
                ForEach(SurveyChoices.miss) { c in
                    choice(c.label, on: miss.contains(c.id), multi: true, disabled: !miss.contains(c.id) && miss.count >= 3) {
                        if miss.contains(c.id) { miss.removeAll { $0 == c.id } } else if miss.count < 3 { miss.append(c.id) }
                    }
                }
            } header: { Text("2. Which would you miss most if it went away?") } footer: { Text("Pick up to three.") }
            Section {
                // Two rows (0–5, 6–10), so each number has room inside its box.
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
                    ForEach(0...10, id: \.self) { n in
                        Button { nps = nps == n ? nil : n } label: {
                            Text("\(n)").font(.subheadline.weight(.bold)).monospacedDigit()
                                .frame(maxWidth: .infinity, minHeight: 40)
                                .background(nps == n ? Color.accentColor : Color.secondary.opacity(0.12), in: .rect(cornerRadius: 9))
                                .foregroundStyle(nps == n ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(n) out of 10")
                        .accessibilityAddTraits(nps == n ? AccessibilityTraits.isSelected : AccessibilityTraits())
                    }
                }
                .listRowInsets(EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10))
            } header: { Text("3. How likely are you to recommend Waypoint to a coworker?") } footer: {
                HStack { Text("0 = not likely"); Spacer(); Text("10 = very likely") }
            }
            Section {
                ForEach(SurveyChoices.pay) { c in
                    choice(c.label, on: pay == c.id) { pay = pay == c.id ? nil : c.id }
                }
            } header: { Text("4. Would you pay for Waypoint?") } footer: { Text("Just asking: it stays free during the beta.") }
            Section("5. What's missing, or what bugs you?") {
                TextField("Optional", text: $missing, axis: .vertical).lineLimit(2...8)
            }
            Section("6. Anything else?") {
                TextField("Optional", text: $other, axis: .vertical).lineLimit(2...8)
            }
            if let error { Section { Text(error).foregroundStyle(Theme.bad) } }
            Section {
                Button { Task { await send() } } label: {
                    Text(busy ? "Sending…" : answeredBefore ? "Update my answers" : "Send answers").font(.headline).frame(maxWidth: .infinity)
                }
                .disabled(busy)
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func choice(_ label: String, on: Bool, multi: Bool = false, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(label).foregroundStyle(disabled ? Color.secondary : Color.primary)
                Spacer()
                if multi {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Color.accentColor : Color.secondary)
                } else if on {
                    Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(.rect)
        }
        .disabled(disabled)
        .accessibilityAddTraits(on ? AccessibilityTraits.isSelected : AccessibilityTraits())
    }

    private var sentView: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 60)).foregroundStyle(Theme.ok)
            Text("Thanks, that really helps.").font(.title2.weight(.bold))
            Text("Your answers are in. You can change them any time while the survey is open.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("Done") { dismiss() }.buttonStyle(.wpProminent).padding(.top, 8)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func message(_ title: String, _ sub: String) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.headline)
            Text(sub).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func load() async {
        struct Mine: Decodable { let often: String?; let miss: [String]?; let pay: String?; let nps: Int?; let missing: String?; let other: String? }
        struct Reply: Decodable { let open: Bool; let answered: Bool; let mine: Mine? }
        do {
            let r: Reply = try await API.shared.get("api/survey")
            if let m = r.mine {
                often = m.often; miss = m.miss ?? []; pay = m.pay; nps = m.nps
                missing = m.missing ?? ""; other = m.other ?? ""
            }
            answeredBefore = r.answered
            phase = r.open ? "open" : "closed"
        } catch {
            self.error = error.localizedDescription
            phase = "error"
        }
    }

    private func send() async {
        guard !busy else { return }
        busy = true; error = nil
        defer { busy = false }
        var a: [String: Any] = ["miss": miss, "missing": missing, "other": other]
        if let often { a["often"] = often }
        if let pay { a["pay"] = pay }
        if let nps { a["nps"] = nps }
        do {
            let _: Empty = try await API.shared.send("api/survey", body: ["answers": a, "src": "app"])
            beta.answered = true
            withAnimation(.wpSpring) { phase = "sent" }
            Haptic.success()
        } catch { self.error = error.localizedDescription }
    }
}

/// Shown once to testers when the admin turns the beta on (and again from the BETA label).
struct BetaWelcome: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss

    private var first: String {
        let f = (app.user?.name ?? "").split(separator: " ").first.map(String.init) ?? ""
        return f.contains("@") ? "" : f
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 8) {
                    WaypointMark(size: 40)
                        .padding(9)
                        .background(LinearGradient(colors: [Color(red: 0.09, green: 0.19, blue: 0.37), Color(red: 0.02, green: 0.04, blue: 0.09)],
                                                   startPoint: .top, endPoint: .bottom), in: .rect(cornerRadius: 14))
                    Text(first.isEmpty ? "Welcome to the beta" : "Welcome to the beta, \(first)")
                        .font(.title2.weight(.bold)).multilineTextAlignment(.center)
                    Text("Thanks for trying Waypoint early. A few things to get you going:")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                VStack(alignment: .leading, spacing: 16) {
                    step("plus", "Add your next flight", "Tap Add flight on Home, or add one from Flights or Routes. Put backups in the same trip, so Plan B is one tap away.")
                    step("bell", "Alerts and your Lock Screen", "Flights on Home send delay and gate alerts. On a flight's screen, tap Lock Screen to follow it live there and on your Watch.")
                    step("bubble.left.and.bubble.right", "Share loads", "In Requests, ask the group about a flight, or share what you saw on your employee travel site.")
                    step("text.bubble", "Tell us what you think", "Tap BETA under the greeting on Home, or your profile picture → Send feedback.")
                }
                Text("Some things will break; that's what the beta is for. To learn what to improve, Waypoint counts which features get used (like \"searched routes\"), never what you searched or who did it.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button { dismiss() } label: { Text("Let's go").font(.headline).frame(maxWidth: .infinity).frame(height: 30) }
                    .buttonStyle(.wpProminent)
            }
            .padding(24)
        }
        .onDisappear { UserDefaults.standard.set(true, forKey: Beta.welcomeKey) }
    }

    private func step(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 40, height: 40)
                .background(Color.accentColor.opacity(0.12), in: .rect(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Home: "Help shape Waypoint" while the survey is open and you haven't answered (Later hides it for 3 days).
struct SurveyCard: View {
    let onOpen: () -> Void
    let onLater: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Help shape Waypoint").font(.headline)
            Text("Six quick questions, about two minutes. Anonymous.").font(.subheadline).opacity(0.88)
            HStack(spacing: 16) {
                Spacer()
                Button("Later", action: onLater).font(.subheadline).foregroundStyle(.white.opacity(0.9))
                Button(action: onOpen) {
                    Text("Take the survey").font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16).frame(height: 40)
                        .background(.white, in: .capsule)
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(PressStyle())
            }
            .padding(.top, 4)
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [Color.accentColor, Color(red: 0.49, green: 0.36, blue: 0.98)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing), in: .rect(cornerRadius: 22))
        .shadow(color: Theme.shadow, radius: 14, y: 6)
    }
}
