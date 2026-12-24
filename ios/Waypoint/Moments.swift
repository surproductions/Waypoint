import SwiftUI

// Moments on Home (Dec 2026, the user asked for little touches): what happens after "Got on" / "Didn't get on" in an
// option's menu, and the welcome card after landing. Nothing here asks for more flight data than Home already does.

/// What Home is showing right now after an estimate-check tap. Observed only by MomentsHost, so setting it redraws
/// nothing else.
@Observable @MainActor
final class HomeMoments {
    static let shared = HomeMoments()
    struct Missed: Identifiable {
        let id = UUID()
        let plan: Plan
        let index: Int
        let seg: Segment
    }
    /// "Got on": the boarding pass that flips to CLEARED.
    var cleared: Segment?
    /// "Didn't get on": the next backup, straight away.
    var missed: Missed?
    /// The At the airport screen is open: it shows the CLEARED pass itself, over the cover.
    var airport = false
}

/// Sits over Home: the CLEARED pass (with the dock out of the way) and the "Next up" sheet.
struct MomentsHost: View {
    let onOpen: (FlightRef) -> Void
    @Environment(\.dock) private var dock

    var body: some View {
        @Bindable var m = HomeMoments.shared
        ClearedOver(airport: false)
        .onChange(of: m.cleared) { _, s in dock?.set(hidden: s != nil) }
        .sheet(item: $m.missed) { x in NextUpSheet(missed: x, onOpen: onOpen) }
    }
}

/// The CLEARED pass over whatever is on top: Home, or the At the airport screen while it's open (only one shows it).
struct ClearedOver: View {
    let airport: Bool

    var body: some View {
        let m = HomeMoments.shared
        ZStack {
            if m.airport == airport, let s = m.cleared {
                Color.black.opacity(0.5).ignoresSafeArea()
                    .onTapGesture { HomeMoments.shared.cleared = nil }
                    .transition(.opacity)
                ClearedPass(seg: s) { HomeMoments.shared.cleared = nil }
                    .padding(.horizontal, 24)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .animation(.wpSpring, value: m.cleared)
    }
}

// MARK: - Got on: the boarding pass flips to CLEARED

private struct ClearedPass: View {
    let seg: Segment
    let onDone: () -> Void
    @State private var cleared = false
    @State private var depCity = ""
    @State private var arrCity = ""
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    HStack(spacing: 6) {
                        WaypointMark(size: 16)
                        Text("WAYPOINT").font(.system(size: 12, weight: .bold)).kerning(2.4).foregroundStyle(IntroInk.ink)
                    }
                    Spacer()
                    Text("Boarding pass").font(.system(size: 13, weight: .medium)).foregroundStyle(IntroInk.dim)
                }
                HStack(alignment: .bottom) {
                    end("From", seg.dep, depCity)
                    Spacer(minLength: 8)
                    Image(systemName: "airplane").font(.system(size: 15, weight: .semibold)).foregroundStyle(IntroInk.faint)
                        .padding(.bottom, 22)
                    Spacer(minLength: 8)
                    end("To", seg.arr, arrCity, trailing: true)
                }
            }
            .padding(20)
            Rectangle().fill(.clear).frame(height: 1)
                .overlay { Line().stroke(Color.white.opacity(0.16), style: StrokeStyle(lineWidth: 1.5, dash: [5, 5])) }
                .padding(.horizontal, 20)
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Status").font(.system(size: 13, weight: .medium)).foregroundStyle(IntroInk.dim)
                    HStack(spacing: 8) {
                        Circle().fill(cleared ? IntroInk.ok : IntroInk.gold).frame(width: 8, height: 8)
                            .pulseRing(cleared ? 1 : 0, color: IntroInk.ok)
                        FlapText(cleared ? "CLEARED" : "STANDBY")
                            .font(.system(size: 22, weight: .bold, design: .monospaced))
                            .foregroundStyle(cleared ? IntroInk.ok : IntroInk.gold)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 5) {
                    Text("Flight").font(.system(size: 13, weight: .medium)).foregroundStyle(IntroInk.dim)
                    Text(seg.flight).font(.system(size: 20, weight: .bold, design: .monospaced)).foregroundStyle(IntroInk.ink)
                }
            }
            .padding(20)
            Text("You're on. Have a good flight.")
                .font(.subheadline.weight(.medium)).foregroundStyle(IntroInk.dim)
                .padding(.horizontal, 20).padding(.bottom, 20)
                .opacity(cleared ? 1 : 0)
        }
        .frame(maxWidth: 360)
        .background(IntroInk.card, in: .rect(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).stroke(cleared ? IntroInk.ok.opacity(0.45) : Color.white.opacity(0.1), lineWidth: 1))
        .shadow(color: cleared ? IntroInk.ok.opacity(0.22) : .black.opacity(0.4), radius: 30, y: 16)
        .environment(\.colorScheme, .dark)
        .contentShape(.rect)
        .onTapGesture(perform: onDone)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Cleared on \(seg.flight), \(seg.dep) to \(seg.arr). Have a good flight.")
        .accessibilityAddTraits(.isButton)
        .task {
            depCity = await Airports.shared.get(seg.dep)?.city ?? ""
            arrCity = await Airports.shared.get(seg.arr)?.city ?? ""
        }
        .task {
            // Closed with a tap before it flipped: no flip, no haptic, nothing more (a cancelled sleep returns at once).
            if !still { try? await Task.sleep(for: .milliseconds(650)) }
            guard !Task.isCancelled else { return }
            withAnimation(.wpSpring) { cleared = true }
            Haptic.success()
            try? await Task.sleep(for: .seconds(2.6))
            guard !Task.isCancelled else { return }
            #if DEBUG
            if Demo.active { return } // the screenshot (-wpShot demo-cleared) keeps it open
            #endif
            onDone()
        }
    }

    private func end(_ label: String, _ code: String, _ city: String, trailing: Bool = false) -> some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 3) {
            Text(label).font(.system(size: 13, weight: .medium)).foregroundStyle(IntroInk.dim)
            Text(code).font(.system(size: 30, weight: .bold, design: .monospaced)).foregroundStyle(IntroInk.ink)
            Text(city.isEmpty ? " " : city).font(.caption).foregroundStyle(IntroInk.dim).lineLimit(1)
        }
    }
}

/// A straight line across the middle of its frame (the dashed tear line on the pass).
private struct Line: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.midY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
        return p
    }
}

// MARK: - Didn't get on: the next backup at once

private struct NextUpSheet: View {
    let missed: HomeMoments.Missed
    let onOpen: (FlightRef) -> Void
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var leg: Leg?
    /// The sheet is as tall as what it says (a fixed height left a gap under it, and cut it off with very large text).
    @State private var contentHeight: CGFloat = 0

    /// The next option after the one missed whose first flight hasn't left yet.
    private var next: (index: Int, seg: Segment)? {
        let now = Date().timeIntervalSince1970 * 1000
        let opts = missed.plan.options
        guard missed.index + 1 < opts.count else { return nil }
        for i in (missed.index + 1)..<opts.count {
            if let s = opts[i].segments.first, (s.depAbs ?? .infinity) > now - 10 * 60000, s.flight != missed.seg.flight {
                return (i, s)
            }
        }
        return nil
    }

    var body: some View {
        let n = next
        ScrollView {
            content(n)
                .padding(.horizontal, 22).padding(.top, 26).padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.height(contentHeight > 0 ? contentHeight : (n == nil ? 260 : 400))])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.card)
        .seenHost(1)
        .task(id: n?.seg) {
            guard let s = n?.seg, s.inLiveWindow else { return }
            leg = try? await FlightCache.shared.leg(s.ref)
        }
    }

    @ViewBuilder private func content(_ n: (index: Int, seg: Segment)?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Didn't get on \(missed.seg.flight)").font(.subheadline).foregroundStyle(Theme.ink2)
            if let n {
                Text("Next up: Plan \(String(UnicodeScalar(UInt8(65 + min(n.index, 25)))))").font(.title2.weight(.bold))
                board(n.seg)
                HStack(spacing: 10) {
                    CheckLoadsButton(flight: n.seg.seat(leg), height: 44) { TravelSite.open(n.seg.seat(leg)) }
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onOpen(n.seg.ref) }
                    } label: {
                        Text("Details").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                            .frame(maxWidth: .infinity).frame(height: 44)
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
                    }
                    .buttonStyle(PressStyle(scale: 0.97))
                }
                Text("Check loads copies \(n.seg.flight) and opens your employee travel site.")
                    .font(.footnote).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
            } else {
                let from = missed.seg.dep, to = missed.plan.options.first?.segments.last?.arr ?? missed.seg.arr
                Text("That was your last option").font(.title2.weight(.bold))
                Text("There are no more backups on this trip. Look for other flights from \(from) to \(to).")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    dismiss()
                    app.openRoute = ["from": from, "to": to]
                    app.tab = .routes
                } label: {
                    Label("Find other flights \(from) → \(to)", systemImage: "magnifyingglass").frame(maxWidth: .infinity)
                }
                .buttonStyle(.wpProminent)
            }
        }
    }

    /// The backup on the black board: when it leaves (with the countdown), its gate, and will you get on.
    private func board(_ s: Segment) -> some View {
        TimelineView(.periodic(from: .now, by: 15)) { ctx in
            let now = ctx.date.timeIntervalSince1970 * 1000
            let depAbs = leg?.depAbs ?? s.depAbs
            let time = leg?.depBest ?? leg?.depScheduled ?? s.time
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("\(s.flight) · \(s.dep) → \(s.arr)").font(.headline)
                    Spacer(minLength: 6)
                    if let d = depAbs, d > now {
                        Text("in \(untilShort(d, now: ctx.date))").font(.subheadline.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(Theme.boardDim)
                    }
                }
                SeatAnswer(flight: s.seat(leg), board: true)
                Rectangle().fill(Theme.boardLine).frame(height: 1)
                HStack(alignment: .top, spacing: 8) {
                    cell("Leaves", time.map { Clock.show($0) } ?? "—")
                    cell("Gate", leg?.gates?.depGate ?? "—",
                         was: GateMemory.was(leg?.gates?.depGate, flight: s.flight, date: s.date, airport: s.dep))
                }
            }
            .foregroundStyle(Theme.boardInk)
            .padding(18)
            .background(Theme.board, in: .rect(cornerRadius: 18))
        }
    }

    private func cell(_ k: String, _ v: String, was: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(k).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.boardDim).lineLimit(1)
            FlapText(v).font(.system(size: 18, weight: .semibold))
            GateWas(was: was, dim: Theme.boardDim)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Welcome card after landing

/// A flight on Home that landed within the hour (Dec 2026): the one you marked "Got on" in its trip, else the first
/// choice. Live status (the same 5-minute FlightCache) gives the real landing time and the bag belt.
struct Welcome: Equatable {
    let seg: Segment
    let leg: Leg?
    let landedAt: Double

    static let hiddenKey = "wp.welcomed"

    static func find(_ plans: [Plan]) async -> Welcome? {
        let now = Date().timeIntervalSince1970 * 1000
        let hidden = (UserDefaults.standard.string(forKey: hiddenKey) ?? "").split(separator: ",").map(String.init)
        var best: Welcome?
        for p in plans {
            guard let s = p.taken?.segments.last, let sched = s.arrAbs,
                  now > sched - 45 * 60000, now < sched + 5 * 3600e3,
                  !hidden.contains("\(s.flight)|\(s.date)") else { continue }
            let leg = s.inLiveWindow ? try? await FlightCache.shared.leg(s.ref) : nil
            let landed: Double?
            if let leg {
                let st = (leg.status ?? "").lowercased()
                if st.hasPrefix("cancel") || st == "diverted" { landed = nil }
                else if leg.phase == "landed" { landed = min(now, leg.arrAbs ?? sched) }
                else { landed = nil }
            } else {
                landed = now > sched ? sched : nil
            }
            guard let at = landed, now - at < 3600e3 else { continue }
            if best == nil || at > best!.landedAt { best = Welcome(seg: s, leg: leg, landedAt: at) }
        }
        return best
    }

    static func hide(_ s: Segment) {
        var ids = (UserDefaults.standard.string(forKey: hiddenKey) ?? "").split(separator: ",").map(String.init)
        ids.append("\(s.flight)|\(s.date)")
        UserDefaults.standard.set(ids.suffix(12).joined(separator: ","), forKey: hiddenKey)
    }
}

/// "Welcome to Los Angeles" on the black board: the local time there, the weather Home already has for the landing,
/// and the bag belt (or the arrival gate). "Welcome home" at your home airport. ✕ puts it away for that flight.
struct WelcomeCard: View {
    let welcome: Welcome
    let weather: TripWx?
    let home: String
    let onClose: () -> Void
    @State private var city = ""

    private var seg: Segment { welcome.seg }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let athome = !home.isEmpty && seg.arr == home.uppercased()
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Arrived · \(seg.flight)").font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Theme.boardDim)
                        Text(athome ? "Welcome home" : "Welcome to \(city.isEmpty ? seg.arr : city)")
                            .font(.system(size: 24, weight: .semibold)).tracking(-0.3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button(action: onClose) {
                        Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.boardDim)
                            .frame(width: 32, height: 32).background(Color.white.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(PressStyle(scale: 0.9))
                    .accessibilityLabel("Put this away")
                }
                Rectangle().fill(Theme.boardLine).frame(height: 1).padding(.top, 14)
                HStack(alignment: .top, spacing: 0) {
                    cell("Local time", localTime(ctx.date) ?? "—")
                    cell("Weather", weather?.tempF.map { "\(Int($0.rounded()))°F" } ?? "—", sub: weather?.condition)
                    if let belt = welcome.leg?.gates?.baggage {
                        cell("Bags", "Belt \(belt)")
                    } else {
                        cell("Gate", welcome.leg?.gates?.arrGate ?? "—")
                    }
                }
                .padding(.top, 12)
            }
            .foregroundStyle(Theme.boardInk)
            .padding(.horizontal, 18).padding(.vertical, 16)
            .background(Theme.board, in: .rect(cornerRadius: 18))
            .shadow(color: .black.opacity(0.12), radius: 12, y: 6)
        }
        .task(id: seg) { city = await Airports.shared.get(seg.arr)?.city ?? "" }
    }

    /// The time now where the flight landed: the arrival's offset from UTC (Segment.arrivalOffset), no lookup.
    private func localTime(_ now: Date) -> String? {
        guard let off = seg.arrivalOffset else { return nil }
        let m = ((Int((now.timeIntervalSince1970 / 60).rounded(.down)) + off) % 1440 + 1440) % 1440
        return Clock.show(String(format: "%02d:%02d", m / 60, m % 60))
    }

    private func cell(_ k: String, _ v: String, sub: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(k).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.boardDim).lineLimit(1)
            FlapText(v).font(.system(size: 17, weight: .semibold))
            if let sub, !sub.isEmpty {
                Text(sub).font(.caption).foregroundStyle(Theme.boardDim).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
