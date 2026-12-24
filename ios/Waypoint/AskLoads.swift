import SwiftUI

/// One question for every plan of a trip (the website's AskAllSheet): a switch per flight that's still to leave, off
/// for the ones somebody already asked about or shared loads for, and one note for all of them.
struct AskLoadsSheet: View {
    let plan: Plan
    @Environment(\.dismiss) private var dismiss
    @State private var feed: [LoadRequest] = []
    /// What was tapped; the rest follow what's already known.
    @State private var picked: [String: Bool] = [:]
    @State private var note = ""
    @State private var cities: [String: String] = [:]
    @State private var busy = false
    @State private var error: String?
    @State private var height: CGFloat = 0

    /// The most flights in one go (the server's limit too).
    static let most = 8

    struct Row: Identifiable {
        let s: Segment
        let letter: String
        var id: String { s.ref.id }
    }

    /// The trip's flights still to leave, each once, with the letter of the first plan they're in.
    static func rows(_ plan: Plan, now: Double = Date().timeIntervalSince1970 * 1000) -> [Row] {
        var seen = Set<String>()
        return plan.options.enumerated().flatMap { i, o in o.segments.map { Row(s: $0, letter: DayRules.letter(i)) } }.filter { r in
            let leaves = r.s.depAbs ?? Day.iso.date(from: r.s.date).map { ($0.timeIntervalSince1970 + 86340) * 1000 } ?? 0
            return leaves > now && seen.insert(r.id).inserted
        }
    }

    private func request(_ s: Segment) -> LoadRequest? { feed.first { $0.flight == s.flight && $0.date == s.date && $0.dep == s.dep } }

    /// What's known about a flight's loads already, if anything.
    private func told(_ s: Segment) -> String? {
        guard let r = request(s) else { return nil }
        if let at = r.answers.compactMap(\.at).max() { return "Loads shared \(Clock.ago(at))" }
        return r.mine ? "You already asked" : "Someone already asked"
    }
    private func isOn(_ r: Row) -> Bool { picked[r.id] ?? (told(r.s) == nil) }

    var body: some View {
        let rows = Self.rows(plan)
        let chosen = rows.filter(isOn)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Capsule().fill(Theme.ink2.opacity(0.35)).frame(width: 36, height: 5).frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
                Text("Ask for loads").font(.title3.weight(.semibold)).padding(.top, 16)
                    .accessibilityAddTraits(.isHeader)
                Text("Everyone on Waypoint sees this, and whoever looks them up can answer.")
                    .font(.subheadline).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                        if i > 0 { Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, 40) }
                        Toggle(isOn: Binding(get: { isOn(r) }, set: { picked[r.id] = $0 })) {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                if plan.options.count > 1 { PlanLetter(letter: r.letter) }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text([r.s.flight, Day.label(r.s.date), r.s.time.map { Clock.show($0) }].compactMap { $0 }.joined(separator: ", "))
                                        .font(.body.weight(.semibold)).monospacedDigit()
                                    Text("\(cities[r.s.dep] ?? r.s.dep) to \(cities[r.s.arr] ?? r.s.arr)").font(.subheadline).foregroundStyle(Theme.ink2)
                                    if let t = told(r.s) { Text(t).font(.subheadline).foregroundStyle(Theme.ink2) }
                                }
                                .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.vertical, 12)
                    }
                }
                .padding(.top, 8)
                Text("Anything to add? (optional)").font(.caption.weight(.semibold)).foregroundStyle(Theme.ink2).padding(.top, 10)
                TextField("Two of us, any cabin", text: $note)
                    .submitLabel(.done).fieldBox().padding(.top, 6)
                    .onChange(of: note) { _, v in if v.count > 200 { note = String(v.prefix(200)) } }
                if let error {
                    Text(error).font(.subheadline).foregroundStyle(Theme.bad).fixedSize(horizontal: false, vertical: true).padding(.top, 10)
                }
                if chosen.count > Self.most {
                    Text("Pick \(Self.most) at most.").font(.subheadline).foregroundStyle(Theme.ink2).padding(.top, 10)
                }
                HStack(spacing: 10) {
                    Button { dismiss() } label: { Text("Not now").frame(maxWidth: .infinity) }.buttonStyle(.wp)
                    Button { Task { await ask(chosen.map(\.s)) } } label: {
                        Group { if busy { ProgressView().tint(.white) } else { Text(chosen.count > 1 ? "Ask for \(chosen.count) flights" : "Ask") } }
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.wpProminent)
                    .disabled(busy || chosen.isEmpty || chosen.count > Self.most)
                }
                .padding(.top, 18)
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 14)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        // As tall as what it says; iOS adds the room at the bottom of the screen itself.
        .presentationDetents([.height(height > 0 ? height : 480)])
        .presentationBackground(Theme.card)
        .presentationCornerRadius(28)
        .presentationDragIndicator(.hidden)
        .task {
            feed = await LoadsFeed.shared.list()
            for c in Set(rows.flatMap { [$0.s.dep, $0.s.arr] }) {
                if let a = await Airports.shared.get(c), !a.city.isEmpty { cities[c] = a.city }
            }
        }
    }

    private struct Reply: Decodable {
        struct Failed: Decodable { let flight, message: String }
        let added, existed: Int
        let failed: [Failed]?
        let requests: [Lossy<LoadRequest>]?
    }

    private func ask(_ flights: [Segment]) async {
        busy = true; error = nil
        defer { busy = false }
        Usage.track("loads:askAll")
        let body: [String: Any] = [
            "note": note.trimmingCharacters(in: .whitespacesAndNewlines),
            "flights": flights.map { s -> [String: Any] in
                var f: [String: Any] = ["flight": s.flight, "airline": s.airlineCode, "dep": s.dep, "arr": s.arr, "date": s.date]
                if let t = s.time { f["time"] = t }
                if let d = s.depAbs { f["depAbs"] = d }
                return f
            },
        ]
        do {
            let r: Reply = try await API.shared.send("api/requests/batch", body: body)
            Haptic.success()
            Toast.shared.show(Self.words(r))
            _ = await LoadsFeed.shared.list(fresh: true)
            NotificationCenter.default.post(name: .wpAsked, object: nil)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }

    /// "Asked for loads on 4 flights. Answers show in Requests."
    private static func words(_ r: Reply) -> String {
        let n = r.added + r.existed
        let one = r.requests?.compactMap(\.value).first?.flight ?? "this flight"
        let first = r.added > 0 ? "Asked for loads on \(n > 1 ? "\(n) flights" : one). Answers show in Requests."
            : "Someone already asked about \(n > 1 ? "these" : one). See Requests."
        return ([first] + (r.failed ?? []).map { $0.message.contains($0.flight) ? $0.message : "\($0.flight): \($0.message)" }).joined(separator: " ")
    }
}

extension Notification.Name {
    /// Loads were just asked for from a trip: the Requests tab reads its list again.
    static let wpAsked = Notification.Name("wpAsked")
}

/// A plan's letter as a small split-flap tile, Home's rows' own (A is the dark one).
struct PlanLetter: View {
    let letter: String
    var body: some View {
        let main = letter == "A"
        Text(letter)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(main ? Theme.background : Theme.ink2)
            .frame(width: 28, height: 28)
            .background {
                VStack(spacing: 0) {
                    main ? Theme.tileATop : Theme.tileTop
                    main ? Theme.tileABottom : Theme.tileBottom
                }
            }
            .flapSeam()
            .clipShape(.rect(cornerRadius: 7))
            .accessibilityLabel("Plan \(letter)")
    }
}
