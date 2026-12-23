import SwiftUI

// One line per result (Dec 2026, phase 2 of the design plan, the website's ResultList and ItinCard): when it leaves and
// lands, its flights and how long they take; at the end the answer to "will I get on?" and how many leave after it. The
// best chance is marked. Tap a line for the rest, right there: the plane or every flight and connection, why, the price,
// Check loads and the flight's own screen. The words and the order come from ResultRules.swift.

/// The results of one search in one card, with "12 ways" and the day at a glance above it.
/// Equatable: typing in the search form redraws the page, not these lines (stamp changes with every answer).
struct ResultList: View, Equatable {
    let all: [Itin]
    /// A new number for every answer.
    let stamp: Int
    let stops: Set<Int>
    let dest: String
    let sort: String
    let fares: Fares?
    /// The day and the airport searched.
    let day: String
    let to: String
    /// The way back has its own heading and no chart.
    var back = false
    /// Results already in your trips, and the ones being added right now (OptionSig).
    let inTrips: Set<String>
    let adding: Set<String>
    let onAdd: (Itin) -> Void
    let onOpen: (ItinLeg) -> Void

    @State private var openID = ""
    @State private var shown = ResultRules.page
    /// "KMSP@1766…" → "storms, low clouds": the weather where you change planes, asked for when a line is opened.
    @State private var weather: [String: String] = [:]
    @State private var narrow = false

    nonisolated static func == (a: ResultList, b: ResultList) -> Bool {
        a.stamp == b.stamp && a.stops == b.stops && a.dest == b.dest && a.sort == b.sort && (a.fares == nil) == (b.fares == nil)
            && a.day == b.day && a.to == b.to && a.inTrips == b.inTrips && a.adding == b.adding
    }

    var body: some View {
        // "Left" and the best of what's still to leave change with the clock.
        TimelineView(.periodic(from: .now, by: 60)) { ctx in
            let seen = Seen.shared
            let rows = ResultRules.rows(all, stops: stops, dest: dest, sort: sort, fares: fares, shown: shown,
                                        now: ctx.date.timeIntervalSince1970 * 1000) { seen.numbers($0.seat) }
            VStack(alignment: .leading, spacing: 16) {
                if !back, StandbyDayChart.worthShowing(rows) { StandbyDayChart(rows: rows) }
                heading(rows.count)
                lines(rows, now: ctx.date.timeIntervalSince1970 * 1000)
                if rows.count > shown {
                    let more = min(ResultRules.page, rows.count - shown)
                    Button { withAnimation(.wpSpring) { shown += ResultRules.page } } label: {
                        Text("Show \(more) more of \(rows.count - shown)").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.wp)
                }
            }
        }
        .onChange(of: stamp) { _, _ in openID = ""; shown = ResultRules.page }
        .task(id: openID) { await lookAtWeather() }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: Demo.openResult)) { n in openID = n.object as? String ?? "" }
        #endif
    }

    private func heading(_ n: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(back ? "The way back, \(n) way\(n == 1 ? "" : "s")" : "\(n) way\(n == 1 ? "" : "s")").font(.system(size: 18, weight: .semibold))
            if !back {
                Text(sort == "chance" ? "Best chance first: seats someone saw, then Waypoint's guess." : "Tap one for the rest, + to add it to your trips.")
                    .font(.footnote).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 4)
    }

    private func lines(_ rows: [ResultRow], now: Double) -> some View {
        // Logos only tell something when the answer mixes airlines.
        let logos = Set(rows.flatMap { $0.it.legs.map(\.airlineCode) }).count > 1
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.prefix(shown).enumerated()), id: \.element.id) { i, r in
                if i > 0 { Rectangle().fill(Theme.line).frame(height: 1) }
                let sig = OptionSig.of(r.it)
                ResultLine(r: r, open: openID == r.id, day: day, to: to, today: day == Day.today, now: now, logos: logos, narrow: narrow,
                           added: inTrips.contains(sig), busy: adding.contains(sig), weather: weather,
                           toggle: { toggle(r.id) }, onAdd: { onAdd(r.it) }, onOpen: onOpen)
            }
        }
        .padding(.horizontal, 16)
        .background(Theme.card, in: .rect(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.cardLine))
        .shadow(color: Theme.shadow, radius: 10, y: 4)
        .onGeometryChange(for: Bool.self) { $0.size.width < 350 } action: { narrow = $0 }
    }

    private func toggle(_ id: String) {
        Haptic.select()
        if openID != id { Usage.track("routes:result") }
        withAnimation(.wpSpring) { openID = openID == id ? "" : id }
    }

    /// The weather around the landing where you change planes: only for the line that's open (free, no flight lookups).
    private func lookAtWeather() async {
        guard let it = all.first(where: { $0.id == openID }), it.legs.count > 1 else { return }
        let ask = it.legs.dropLast().compactMap(ResultLine.weatherKey).filter { weather[$0] == nil }
        guard !ask.isEmpty else { return }
        struct Risk: Decodable { let level: Double?; let reasons: [String]? }
        guard let r: [String: Risk] = try? await API.shared.get("api/wxrisk", ["at": ask.joined(separator: ",")]) else { return }
        withAnimation(.wpSpring) {
            for k in ask { weather[k] = (r[k]?.level ?? 0) > 0 ? (r[k]?.reasons ?? []).joined(separator: ", ") : "" }
        }
    }
}

/// One way to get there.
private struct ResultLine: View {
    let r: ResultRow
    let open: Bool
    let day, to: String
    let today: Bool
    let now: Double
    let logos: Bool
    /// A narrow iPhone: slightly smaller times, less room between things.
    let narrow: Bool
    let added, busy: Bool
    let weather: [String: String]
    let toggle: () -> Void
    let onAdd: () -> Void
    let onOpen: (ItinLeg) -> Void
    @State private var note: String?
    @ScaledMetric(relativeTo: .body) private var timeSize: CGFloat = 18
    @ScaledMetric(relativeTo: .subheadline) private var factSize: CGFloat = 15
    @ScaledMetric(relativeTo: .subheadline) private var subSize: CGFloat = 14.5
    @ScaledMetric(relativeTo: .footnote) private var tagSize: CGFloat = 13

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: narrow ? 8 : 12) {
                line
                    .contentShape(.rect)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(ResultRules.spoken(r, day: day, to: to, today: today))
                    .accessibilityValue(open ? "Expanded" : "Collapsed")
                    .wpTapHold(r.it.legs.map(\.flight).joined(separator: " + "), tap: toggle) {
                        var a: [WPAction] = added ? [] : [WPAction("Add to trips", icon: "plus", run: onAdd)]
                        a += r.it.legs.map { l in WPAction("Open \(l.flight)", icon: "airplane") { onOpen(l) } }
                        return a
                    }
                AddToTripsButton(inTrips: added, busy: busy, name: r.it.legs.first?.flight ?? "", action: onAdd)
            }
            if open { more.padding(.bottom, 16).transition(.opacity) }
        }
        .monospacedDigit()
        .clipped()
    }

    // MARK: the line

    private var line: some View {
        VStack(alignment: .leading, spacing: 3) {
            if r.best {
                Text("Best chance").font(.system(size: tagSize, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .background(CheckLoadsButton.boardBlue, in: .rect(cornerRadius: 7))
                    .padding(.bottom, 4)
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: narrow ? 4 : 5) { leaves; lands }
                    Spacer(minLength: narrow ? 8 : 12)
                    answer
                }
                // A long time and a long answer: the landing goes under the departure, never cut off.
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    VStack(alignment: .leading, spacing: 1) { leaves; lands }
                    Spacer(minLength: narrow ? 8 : 12)
                    answer
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: narrow ? 8 : 12) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if logos {
                        ForEach(airlines, id: \.self) { a in
                            AirlineLogo(code: a, size: 18).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 4 }
                        }
                    }
                    Text(ResultRules.line(r, day: day, to: to)).font(.system(size: subSize)).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if !r.left { Text(ResultRules.after(r, today: today)).font(.system(size: subSize - 0.5)).fixedSize() }
            }
            .foregroundStyle(Theme.ink2)
            if let night = r.night { NightTag(kind: night).padding(.top, 1) }
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var leaves: some View {
        Text(Clock.show(r.it.legs.first?.depTime ?? ""))
            .font(.system(size: narrow ? timeSize - 1 : timeSize, weight: .semibold))
            .foregroundStyle(r.left ? Theme.ink2 : Color.primary).fixedSize()
    }

    private var lands: some View {
        let last = r.it.legs.last, size = narrow ? factSize - 1 : factSize
        return HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text("to \(Clock.show(last?.arrTime ?? ""))\(last?.arrUtc == true ? " UTC" : "")").font(.system(size: size))
            if r.plusDays > 0 { Text("+\(r.plusDays)").font(.system(size: size * 0.72, weight: .semibold)).baselineOffset(size * 0.35) }
        }
        .foregroundStyle(Theme.ink2).fixedSize()
    }

    @ViewBuilder private var answer: some View {
        if r.left { Text("Left").font(.system(size: subSize)).foregroundStyle(Theme.ink2) }
        else { ChanceTag(seats: r.seats[r.hardest], odds: r.odds[r.hardest], depAbs: r.it.legs[r.hardest].depAbs) }
    }

    private var airlines: [String] {
        var out: [String] = []
        for a in r.it.legs.map(\.airlineCode) where !out.contains(a) { out.append(a) }
        return Array(out.prefix(3))
    }

    // MARK: the rest, once it's open

    @ViewBuilder private var more: some View {
        let first = r.it.legs[0]
        VStack(alignment: .leading, spacing: 8) {
            if r.one {
                let facts = ResultRules.facts(first, airline: AirlineNames.name(first.airlineCode))
                if !facts.isEmpty { words(facts.map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }.joined(separator: " · ")) }
                if let n = ResultRules.note(first, now: now) { words(n, warn: true) }
            } else {
                flights
            }
            if let why = ResultRules.why(r) { words(why) }
            if let p = r.price { words(p.text) }
            LivePrice(dep: first.dep, arr: r.it.legs.last?.arr ?? first.arr, date: first.depDate, flights: r.it.legs.map(\.flight))
            HStack(spacing: 10) {
                if !r.left {
                    CheckLoadsButton(flight: first.seat) {
                        TravelSite.open(first.seat)
                        withAnimation(.wpSpring) { note = TravelSite.note(first.seat) }
                    }
                }
                Button { onOpen(first) } label: {
                    Text("Flight details").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        .lineLimit(1).minimumScaleFactor(0.85).padding(.horizontal, 12)
                        .frame(maxWidth: .infinity).frame(height: 46)
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle(scale: 0.97))
            }
            .padding(.top, 6)
            if let note { Text(note).font(.footnote).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func words(_ s: String, warn: Bool = false) -> some View {
        Text(s).font(.system(size: factSize)).foregroundStyle(warn ? SeatInk.page.mid : Theme.ink2).lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// A trip with connections: every flight with its own answer (tap opens it), and each change of planes between them.
    private var flights: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(r.it.legs.enumerated()), id: \.offset) { i, l in
                Button { onOpen(l) } label: { flight(l, i) }
                    .buttonStyle(PressStyle(scale: 0.98))
                    .accessibilityHint("Opens the flight")
                if let n = ResultRules.note(l, now: now) { words(n, warn: true).padding(.bottom, 6) }
                if let c = ResultRules.change(r.it, after: i, weather: Self.weatherKey(l).flatMap { weather[$0] } ?? "") {
                    Text(c.text).font(.system(size: subSize)).foregroundStyle(c.warn ? SeatInk.page.mid : Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 12).padding(.vertical, 2)
                        .overlay(alignment: .leading) { Capsule().fill(c.warn ? SeatInk.page.mid : Theme.line).frame(width: 2) }
                }
            }
        }
    }

    private func flight(_ l: ItinLeg, _ i: Int) -> some View {
        let number = Text(l.flight).font(.system(size: factSize, weight: .semibold)).foregroundStyle(Color.accentColor)
        let days = r.it.legs.first.flatMap { f in l.arrDate.map { DayRules.days(from: f.depDate, to: $0) } } ?? 0
        let times = HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text("\(l.dep) \(Clock.show(l.depTime)) to \(l.arr) \(Clock.show(l.arrTime))\(l.arrUtc ? " UTC" : "")").font(.system(size: factSize))
            if days > 0 { Text("+\(days)").font(.system(size: factSize * 0.72, weight: .semibold)).baselineOffset(factSize * 0.35) }
        }
        .foregroundStyle(Theme.ink2)
        let tag = ChanceTag(seats: r.seats[i], odds: r.odds[i], depAbs: l.depAbs)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 10) { number.fixedSize(); times.fixedSize(); Spacer(minLength: 0); tag }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 10) { number.fixedSize(); Spacer(minLength: 0); tag }
                times
            }
        }
        .padding(.vertical, 9)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    nonisolated static func weatherKey(_ l: ItinLeg) -> String? {
        guard let a = l.arrIcao, let t = l.arrAbs else { return nil }
        return "\(a)@\(Int((t / 3600e3).rounded()) * 3_600_000)"
    }
}

/// A flight's answer at the end of a result line: seats someone saw, else Waypoint's guess in stripes.
private struct ChanceTag: View {
    let seats: SeatNumbers?
    let odds: Odds
    let depAbs: Double?

    var body: some View {
        if let seats { SeatPill(seats: seats, ink: .page, depAbs: depAbs, time: false, large: true) }
        else { EstTag(word: odds.level.rawValue, large: true) }
    }
}

/// The round + on a result (the website's .plus-btn): pale blue with a blue +, a spinner while it saves, then only the
/// tick once the trip is on Home. The circle is 38 pt; the touch area 46.
private struct AddToTripsButton: View {
    let inTrips: Bool
    let busy: Bool
    let name: String
    let action: () -> Void

    var body: some View {
        Button { if !inTrips && !busy { action() } } label: {
            ZStack {
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: inTrips ? "checkmark" : "plus")
                        .font(.system(size: 16, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .foregroundStyle(Color.accentColor)
            .frame(width: 38, height: 38)
            .background(Color.accentColor.opacity(inTrips ? 0 : 0.11), in: .circle)
            .padding(4)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(scale: inTrips ? 1 : 0.88))
        .padding(-4)
        .accessibilityLabel(inTrips ? "\(name) is in your trips" : "Add \(name) to trips")
    }
}
