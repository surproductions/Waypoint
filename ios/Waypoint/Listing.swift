import SwiftUI

/// "I'm listing on this flight" (Dec 2026): tap it on a flight you'll try standby on, and you see how many other
/// Waypoint travelers are listing too (a count only, never who; lib/listing.js keeps hashed ids until the flight
/// leaves). Nothing about loads is kept. Shown until the flight leaves.
struct ListingChip: View {
    let flight: String
    let date: String
    let depAbs: Double?
    var dark = false
    @State private var mine = false
    @State private var others = 0
    @State private var loaded = false
    @State private var busy = false
    @State private var error: String?

    private struct Count: Decodable { let mine: Bool?; let others: Int? }

    private var key: String { "\(flight)|\(date)" }
    private var future: Bool { (depAbs ?? .infinity) > Date().timeIntervalSince1970 * 1000 }
    private var ink: Color { dark ? Theme.boardInk : Color.primary }
    private var dim: Color { dark ? Theme.boardDim : Theme.ink2 }

    var body: some View {
        if future {
            VStack(alignment: .leading, spacing: 6) {
                Button { Task { await toggle() } } label: {
                    HStack(spacing: 10) {
                        Image(systemName: mine ? "checkmark.circle.fill" : "person.crop.circle.badge.plus")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(mine ? (dark ? Color(red: 0.36, green: 0.82, blue: 0.56) : Theme.ok) : Color.accentColor)
                            .contentTransition(.symbolEffect(.replace))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(mine ? "You're listing on \(flight)" : "I'm listing on \(flight)")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(ink)
                            Text(countLine).font(.caption).foregroundStyle(dim)
                                .contentTransition(.numericText(value: Double(others)))
                        }
                        Spacer(minLength: 6)
                        if busy { ProgressView().tint(dim) }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(dark ? Color.white.opacity(0.08) : Theme.sunken, in: .rect(cornerRadius: 12))
                    .contentShape(.rect)
                }
                .buttonStyle(PressStyle(scale: 0.98))
                .disabled(busy || !loaded)
                .accessibilityLabel(mine ? "You're listing on \(flight). \(countLine). Tap to stop." : "I'm listing on \(flight). \(countLine)")
                if let error { Text(error).font(.caption).foregroundStyle(dark ? Color(red: 1, green: 0.49, blue: 0.4) : Theme.bad) }
            }
            .task(id: key) { await load() }
            .animation(.wpSpring, value: others)
        }
    }

    private var countLine: String {
        if !loaded { return "Counting…" }
        if others == 0 { return mine ? "No one else on Waypoint yet. Others see a count, never who." : "Tell other Waypoint travelers (a count, never who)" }
        return "\(others) other Waypoint traveler\(others == 1 ? " is" : "s are") listing"
    }

    private func load() async {
        if let r: [String: Count] = try? await API.shared.get("api/listing", ["f": key]), let c = r[key] {
            mine = c.mine ?? false
            others = c.others ?? 0
        }
        loaded = true
    }

    private func toggle() async {
        busy = true; error = nil
        defer { busy = false }
        var body: [String: Any] = ["flight": flight, "date": date, "on": !mine]
        if let depAbs { body["depAbs"] = depAbs }
        do {
            let c: Count = try await API.shared.send("api/listing", body: body)
            withAnimation(.wpSpring) {
                mine = c.mine ?? !mine
                others = c.others ?? others
            }
            if mine { Haptic.success() }
            Usage.track("listing:set")
        } catch { self.error = error.localizedDescription }
    }
}
