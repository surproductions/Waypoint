import SwiftUI

/// Requests tab, native: the shared loads feed (GET /api/requests) that everyone signed in sees. Ask for loads on
/// a flight (found through /api/requests/flights so it's a real, scheduled flight), share what you see on your
/// employee travel site for someone else's request, and choose which requests notify you. People type the loads
/// in; Waypoint never reads the travel site. Everything here is deleted the day after the flight.
struct RequestsView: View {
    @State private var feed: RqFeed?
    @State private var show = Show.all
    @State private var error: String?
    @State private var asking = false
    @State private var answering: RqItem?
    @State private var removing: Removal?
    @State private var path: [FlightRef] = []
    @State private var sent = 0
    enum Show: String, CaseIterable { case all = "All flights", mine = "My requests" }

    struct Removal: Identifiable {
        let id = UUID()
        let title: String
        let request: String
        let answer: String?
    }

    private var shown: [RqItem] {
        let list = feed?.requests ?? []
        return show == .all ? list : list.filter(\.mine)
    }

    var body: some View {
        NavigationStack(path: $path) {
            HeroScreen {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Requests").font(.wp(30, weight: .semibold))
                        Text("Ask for loads and share what you see").font(.subheadline).foregroundStyle(Theme.ink2)
                    }
                    Spacer()
                    AskButton()
                }
                .padding(.top, 8)
            } content: {
                VStack(alignment: .leading, spacing: 16) {
                    Button { asking = true } label: {
                        Label("Ask for loads on a flight", systemImage: "plus").font(.headline)
                            .frame(maxWidth: .infinity).frame(height: 32)
                    }
                    .buttonStyle(.wpProminent)

                    WPSegmented(selection: $show, items: Show.allCases.map { ($0, $0.rawValue) }, animation: nil)

                    if let error { Text(error).font(.subheadline).foregroundStyle(Theme.bad) }

                    if feed != nil && shown.isEmpty {
                        EmptyState(icon: "bubble.left.and.bubble.right",
                                   title: show == .mine ? "You haven't asked yet" : "No open requests",
                                   text: show == .mine ? "Ask above, and Waypoint travelers who can see the loads answer here."
                                       : "When someone asks for loads, it shows here. Ask above about a flight you're listing for.")
                            .transition(.opacity)
                    }
                    ForEach(shown) { r in
                        RequestCard(item: r,
                                    share: { answering = r },
                                    open: { path.append(FlightRef(flight: r.flight, date: r.date, dep: r.dep)) },
                                    remove: { removing = Removal(title: "Delete your request for \(r.flight)?", request: r.id, answer: nil) },
                                    removeAnswer: { a in removing = Removal(title: "Delete the loads you shared?", request: r.id, answer: a.id) })
                    }

                    if let f = feed {
                        NotifyPicker(mode: f.notifyNow) { mode in Task { await setNotify(mode) } }
                    }
                    Text("Loads are typed in by people from their employee travel site. Requests and answers are deleted the day after the flight.")
                        .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
                }
            }
            // Pull down for the plane, like Home (not the system spinner).
            .pullToRefresh { await load() }
            // Asked from a trip on Home (AskLoads.swift): it's in the list at once.
            .onReceive(NotificationCenter.default.publisher(for: .wpAsked)) { _ in Task { await load() } }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: FlightRef.self) { FlightDetailView(ref: $0) }
            .task {
                await load()
                // Keep it current while the tab is open, like the website (once a minute).
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60))
                    await load()
                }
            }
            .sheet(isPresented: $asking) { AskSheet { await load(); sent += 1 } }
            .sheet(item: $answering) { r in AnswerSheet(item: r) { await load(); sent += 1 } }
            .wpActions(item: $removing, title: { $0.title }) { x in
                [WPAction("Delete", icon: "trash", destructive: true) { Task { await remove(x) } }]
            }
            .sensoryFeedback(.success, trigger: sent)
        }
    }

    private func load() async {
        do {
            let f: RqFeed = try await API.shared.get("api/requests")
            withAnimation(.wpSpring) { feed = f }
            error = nil
        } catch { if feed == nil { self.error = error.localizedDescription } }
    }

    private func remove(_ x: Removal) async {
        do {
            let path = x.answer.map { "api/requests/\(x.request)/answers/\($0)" } ?? "api/requests/\(x.request)"
            let _: Empty = try await API.shared.send(path, method: "DELETE")
            await load()
        } catch { self.error = error.localizedDescription }
    }

    private func setNotify(_ mode: String) async {
        do {
            let _: Empty = try await API.shared.send("api/requests/push", body: ["mode": mode, "app": true])
            await load()
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - one request

private struct RequestCard: View {
    let item: RqItem
    let share: () -> Void
    let open: () -> Void
    let remove: () -> Void
    let removeAnswer: (RqAnswer) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                AirlineLogo(code: item.airline ?? String(item.flight.prefix(2)), size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(item.flight) · \(item.dep) → \(item.arr)").font(.headline)
                    Text([Day.label(item.date), item.time.map { Clock.show($0) }].compactMap { $0 }.joined(separator: ", "))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if let c = item.answers.last?.chance {
                    Text(c.label).font(.caption.weight(.bold))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(c.color.opacity(0.16), in: .capsule).foregroundStyle(c.color)
                }
            }
            Text(item.shared ? "Loads shared by \(item.mine ? "you" : item.byName)" : "Asked by \(item.mine ? "you" : item.byName)")
                .font(.footnote).foregroundStyle(.secondary)
            if let n = item.note { Text(n).font(.subheadline) }

            if item.answers.isEmpty {
                Text("No loads shared yet.").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(item.answers) { a in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        ForEach(Array(a.seatChips.enumerated()), id: \.offset) { _, chip in
                            VStack(spacing: 0) {
                                Text(chip.value).font(.headline.monospacedDigit())
                                Text(chip.label).font(.caption2).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10).frame(minWidth: 54).padding(.vertical, 6)
                            .background(Theme.background, in: .rect(cornerRadius: 10))
                        }
                    }
                    if let c = a.chance { Text(c.detail).font(.caption).foregroundStyle(c.color) }
                    if let n = a.note { Text(n).font(.subheadline) }
                    HStack {
                        Text("\(a.mine ? "You" : a.byName)\(a.at.map { ", \(Clock.ago($0))" } ?? "")").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if a.canRemove {
                            Button(role: .destructive) { removeAnswer(a) } label: { Image(systemName: "trash") }
                                .font(.caption).buttonStyle(.borderless)
                        }
                    }
                }
                .padding(.top, 4)
            }

            HStack(spacing: 8) {
                Button(action: share) { Label("Share loads", systemImage: "square.and.pencil").frame(maxWidth: .infinity) }
                    .buttonStyle(.wpProminent)
                Button(action: open) { Label("Flight", systemImage: "airplane").frame(maxWidth: .infinity) }
                    .buttonStyle(.wp)
                if item.canRemove {
                    Button(role: .destructive, action: remove) { Image(systemName: "trash") }
                        .buttonStyle(.wp)
                        .accessibilityLabel("Delete request")
                }
            }
            .font(.subheadline.weight(.semibold))
        }
        .padding(16)
        .background(Theme.card, in: .rect(cornerRadius: 20))
        .shadow(color: Theme.shadow, radius: 10, y: 4)
    }

}

private struct NotifyPicker: View {
    let mode: String
    let set: (String) -> Void

    var body: some View {
        Panel(title: "Notify me") {
            WPSegmented(selection: Binding(get: { mode }, set: set), items: [("off", "Off"), ("answers", "Answers to mine"), ("all", "Every request")])
            Text(mode == "all" ? "You hear about every new request and every answer to yours."
                 : mode == "answers" ? "You hear when someone shares loads for a flight you asked about."
                 : "No notifications from Requests. Answers still show in the bell.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

// MARK: - ask for loads

private struct AskSheet: View {
    let done: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var byRoute = false
    /// The usual airline (Settings), like the website's form; Delta when none is set.
    @State private var airline = UserDefaults.standard.string(forKey: "wp.homeAirline").flatMap { $0.count == 2 ? $0 : nil } ?? "DL"
    @State private var number = ""
    @State private var from = ""
    @State private var to = ""
    @State private var date = Date()
    @State private var found: [RqFlight] = []
    @State private var picked: RqFlight?
    @State private var note = ""
    @State private var message: String?
    @State private var busy = false
    @AppStorage("wp.homeAirport") private var homeCode = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    WPSegmented(selection: $byRoute, items: [(false, "Flight number"), (true, "Route")], animation: nil)
                    if byRoute {
                        HStack {
                            TextField("From", text: $from).textInputAutocapitalization(.characters).autocorrectionDisabled()
                            Image(systemName: "arrow.right").foregroundStyle(.secondary)
                            TextField("To", text: $to).textInputAutocapitalization(.characters).autocorrectionDisabled()
                        }
                    } else {
                        HStack {
                            TextField("DL", text: $airline).textInputAutocapitalization(.characters).autocorrectionDisabled().frame(width: 56)
                            TextField("Flight number", text: $number).keyboardType(.numberPad)
                        }
                    }
                    WPDateBox(title: "Date", date: $date, range: WPDateBox.upcoming)
                    Button { Task { await find() } } label: {
                        if busy && picked == nil { ProgressView() } else { Text("Find the flight") }
                    }
                    .disabled(busy || !canFind)
                }
                if !found.isEmpty {
                    Section("Pick the flight") {
                        ForEach(found) { f in
                            Button { picked = f } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text("\(f.flight) · \(f.dep) → \(f.arr)").font(.headline)
                                        Text([f.time.map { "Leaves \(Clock.show($0))" }, f.operatedBy.map { "flown by \($0)" }].compactMap { $0 }.joined(separator: " · "))
                                            .font(.subheadline).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if picked?.id == f.id { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }
                if picked != nil {
                    Section {
                        TextField("Note (optional), e.g. two of us, any cabin", text: $note, axis: .vertical)
                    } footer: {
                        Text("Everyone signed in to Waypoint can see your request and share the loads they see.")
                    }
                }
                if let message { Section { Text(message).foregroundStyle(Theme.warn) } }
            }
            .wpForm()
            .scrollDismissesKeyboard(.interactively)
            .keyboardDone()
            .navigationTitle("Ask for loads")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }.sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .confirmationAction) {
                    Button("Ask") { Task { await ask() } }.disabled(busy || picked == nil)
                }.sharedBackgroundVisibility(.hidden)
            }
            .onAppear { if from.isEmpty { from = homeCode } }
        }
    }

    private var canFind: Bool {
        byRoute ? (from.count == 3 && to.count == 3) : (airline.count == 2 && !number.isEmpty)
    }

    private func find() async {
        busy = true; message = nil; picked = nil; found = []
        defer { busy = false }
        var q = ["date": Day.iso.string(from: date)]
        if byRoute { q["from"] = from.uppercased(); q["to"] = to.uppercased() }
        else { q["flight"] = (airline + number).uppercased().filter { $0.isLetter || $0.isNumber } }
        do {
            let r: RqFlights = try await API.shared.get("api/requests/flights", q)
            found = r.flights
            message = r.message
            if found.count == 1 { picked = found.first }
        } catch { message = error.localizedDescription }
    }

    private func ask() async {
        guard let f = picked else { return }
        busy = true; defer { busy = false }
        var body = f.raw
        if !note.trimmingCharacters(in: .whitespaces).isEmpty { body["note"] = note }
        do {
            let _: Empty = try await API.shared.send("api/requests", body: body)
            Usage.track("loads:ask")
            await done()
            dismiss()
        } catch { message = error.localizedDescription }
    }
}

// MARK: - share loads for a request

private struct AnswerSheet: View {
    let item: RqItem
    let done: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var first = ""
    @State private var comfort = ""
    @State private var main = ""
    @State private var standby = ""
    @State private var note = ""
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    field("First / Delta One", $first); field("Comfort+ / Premium", $comfort)
                    field("Main", $main); field("Standby list", $standby)
                    TextField("Note (optional)", text: $note)
                } header: {
                    Text("\(item.flight) · \(item.dep) → \(item.arr) · \(Day.label(item.date))")
                } footer: {
                    Text("Open seats as your employee travel site shows them. Leave a box empty if it isn't shown.")
                }
                if let message { Text(message).foregroundStyle(Theme.bad) }
            }
            .wpForm()
            .scrollDismissesKeyboard(.interactively)
            .keyboardDone()
            .navigationTitle("Share loads")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }.sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .confirmationAction) {
                    Button("Share") { Task { await send() } }
                        .disabled(busy || [first, comfort, main, standby, note].allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty })
                }.sharedBackgroundVisibility(.hidden)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Theme.background)
    }

    private func field(_ label: String, _ v: Binding<String>) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField("–", text: v).keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 70)
        }
    }

    private func send() async {
        busy = true; defer { busy = false }
        var body: [String: Any] = [:]
        for (k, v) in [("first", first), ("comfort", comfort), ("main", main), ("standby", standby)] {
            if let n = Int(v.trimmingCharacters(in: .whitespaces)) { body[k] = n }
        }
        if !note.isEmpty { body["note"] = note }
        do {
            let _: Empty = try await API.shared.send("api/requests/\(item.id)/answers", body: body)
            Usage.track("loads:answer")
            await done()
            dismiss()
        } catch { message = error.localizedDescription }
    }
}

// MARK: - models

struct RqFeed: Decodable {
    let notify: String
    /// "Notify me" was picked. Until then the app rings for answers: they go in the bell, and what's in the bell comes as a
    /// notification.
    let chosen: Bool
    let requests: [RqItem]
    var notifyNow: String { chosen ? notify : "answers" }
    enum CodingKeys: String, CodingKey { case notify, chosen, requests }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        notify = c.str(.notify) ?? "off"
        chosen = (try? c.decode(Bool.self, forKey: .chosen)) ?? true
        requests = ((try? c.decode([Lossy<RqItem>].self, forKey: .requests)) ?? []).compactMap(\.value)
    }
}

struct RqItem: Decodable, Identifiable {
    let id, flight, dep, arr, date, byName: String
    let airline, time, note: String?
    let mine, shared, canRemove: Bool
    let answers: [RqAnswer]
    enum CodingKeys: String, CodingKey { case id, flight, dep, arr, date, byName, airline, time, note, mine, shared, canRemove, answers }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = c.str(.id), let f = c.str(.flight) else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "request")) }
        self.id = id; flight = f
        dep = c.str(.dep) ?? ""; arr = c.str(.arr) ?? ""; date = c.str(.date) ?? ""; byName = c.str(.byName) ?? "Someone"
        airline = c.str(.airline); time = c.str(.time); note = c.str(.note)
        mine = c.bool(.mine); shared = c.bool(.shared); canRemove = c.bool(.canRemove)
        answers = ((try? c.decode([Lossy<RqAnswer>].self, forKey: .answers)) ?? []).compactMap(\.value)
    }
}

struct RqAnswer: Decodable, Identifiable {
    let id, byName: String
    let first, comfort, main, standby: Int?
    let note: String?
    let at: Double?
    let mine, canRemove: Bool
    enum CodingKeys: String, CodingKey { case id, byName, first, comfort, main, standby, note, at, mine, canRemove }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.str(.id) ?? UUID().uuidString; byName = c.str(.byName) ?? "Someone"
        first = c.num(.first).map { Int($0) }; comfort = c.num(.comfort).map { Int($0) }
        main = c.num(.main).map { Int($0) }; standby = c.num(.standby).map { Int($0) }
        note = c.str(.note); at = c.num(.at); mine = c.bool(.mine); canRemove = c.bool(.canRemove)
    }

    var seatChips: [(label: String, value: String)] {
        let all: [(String, Int?)] = [("First", first), ("Comfort+", comfort), ("Main", main), ("Standby", standby)]
        return all.compactMap { pair in pair.1.map { (label: pair.0, value: String($0)) } }
    }

    /// Green / yellow / red from open seats against the standby list (like the website).
    var chance: (label: String, detail: String, color: Color)? {
        let cabins = [first, comfort, main].compactMap { $0 }
        guard !cabins.isEmpty else { return nil }
        let seats = cabins.reduce(0, +)
        let spare = seats - (standby ?? 0)
        let detail = standby != nil
            ? (spare >= 0 ? "\(spare) more open seat\(spare == 1 ? "" : "s") than people on standby" : "\(-spare) more on standby than open seats")
            : "\(seats) open seat\(seats == 1 ? "" : "s"), standby list not given"
        if seats == 0 || spare < 0 { return ("Unlikely", detail, Theme.bad) }
        if spare >= 5 { return ("Good chance", detail, Theme.ok) }
        return ("Tight", detail, Theme.warn)
    }
}

/// A flight from /api/requests/flights. raw keeps every field (including the server's signature) to send back.
struct RqFlight: Identifiable {
    let raw: [String: Any]
    var flight: String { raw["flight"] as? String ?? "" }
    var dep: String { raw["dep"] as? String ?? "" }
    var arr: String { raw["arr"] as? String ?? "" }
    var time: String? { raw["time"] as? String }
    var operatedBy: String? { raw["operatedBy"] as? String }
    var id: String { "\(flight)|\(dep)|\(arr)|\(time ?? "")" }
}

struct RqFlights: Decodable {
    let flights: [RqFlight]
    let message: String?
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        message = c.str(AnyKey("message"))
        let list = (try? c.decode([AnyJSON].self, forKey: AnyKey("flights"))) ?? []
        flights = list.compactMap { ($0.value as? [String: Any]).map(RqFlight.init) }
    }
}

struct AnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

/// Any JSON value, kept as plain Swift values (for fields the app sends back unchanged).
struct AnyJSON: Decodable {
    let value: Any
    init(from decoder: Decoder) throws {
        if let c = try? decoder.container(keyedBy: AnyKey.self) {
            var d: [String: Any] = [:]
            for k in c.allKeys { d[k.stringValue] = (try? c.decode(AnyJSON.self, forKey: k))?.value ?? NSNull() }
            value = d
        } else if var a = try? decoder.unkeyedContainer() {
            var list: [Any] = []
            while !a.isAtEnd { list.append((try? a.decode(AnyJSON.self))?.value ?? NSNull()) }
            value = list
        } else {
            let s = try decoder.singleValueContainer()
            if s.decodeNil() { value = NSNull() }
            else if let b = try? s.decode(Bool.self) { value = b }
            else if let n = try? s.decode(Double.self) { value = n }
            else if let t = try? s.decode(String.self) { value = t }
            else { value = NSNull() }
        }
    }
}
