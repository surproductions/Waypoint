import SwiftUI
import WebKit

// Hotel & car for a trip (the "middle option"): search Expedia inside the app, save the options you like
// (name, link, price), compare them, choose one (it's linked to that trip's flights), then add the booking
// reference and cancel-by date once booked. Kept on the trip itself (plans[].stays in the synced Home
// list), so it follows the person to the website and other phones. Waypoint never reads Expedia's pages:
// prices and references are typed in by the person.

struct Stay: Identifiable, Hashable {
    enum Kind: String, CaseIterable { case hotel, car }
    enum Status: String { case idea, chosen, booked }

    var id: String
    var kind: Kind
    var name: String
    var link: String
    var price: Double?
    var note: String
    var from: String      // check-in / pick-up date (yyyy-MM-dd)
    var to: String        // check-out / drop-off date
    var status: Status
    var ref: String       // booking reference
    var cancelBy: String  // free cancellation until (yyyy-MM-dd), optional
    var added: Double

    init(kind: Kind, name: String, link: String, price: Double?, from: String, to: String) {
        id = UUID().uuidString; self.kind = kind; self.name = name; self.link = link; self.price = price
        note = ""; self.from = from; self.to = to; status = .idea; ref = ""; cancelBy = ""
        added = Date().timeIntervalSince1970 * 1000
    }

    init?(_ d: [String: Any]) {
        guard let id = d["id"] as? String, let k = Kind(rawValue: d["kind"] as? String ?? "") else { return nil }
        self.id = id; kind = k
        name = d["name"] as? String ?? ""; link = d["link"] as? String ?? ""
        price = (d["price"] as? NSNumber)?.doubleValue
        note = d["note"] as? String ?? ""; from = d["from"] as? String ?? ""; to = d["to"] as? String ?? ""
        status = Status(rawValue: d["status"] as? String ?? "") ?? .idea
        ref = d["ref"] as? String ?? ""; cancelBy = d["cancelBy"] as? String ?? ""
        added = (d["added"] as? NSNumber)?.doubleValue ?? 0
    }

    var dict: [String: Any] {
        var d: [String: Any] = ["id": id, "kind": kind.rawValue, "name": name, "link": link, "note": note,
                                "from": from, "to": to, "status": status.rawValue, "ref": ref, "cancelBy": cancelBy, "added": added]
        if let price { d["price"] = price }
        return d
    }

    var priceText: String? { price.map { "$\(Int($0.rounded()).formatted())" } }
    var nights: Int {
        guard let a = Day.iso.date(from: from), let b = Day.iso.date(from: to) else { return 0 }
        return max(0, Int((b.timeIntervalSince(a) / 86400).rounded()))
    }
}

/// Reads and writes one trip in the synced Home list, keeping every field the app doesn't know about.
enum HomeSync {
    static func plans() async throws -> [[String: Any]] {
        let raw = try await API.shared.json("api/sync", ["have": ""]) as? [String: Any]
        return (((raw?["lists"] as? [String: Any])?["plans"] as? [String: Any])?["v"] as? [[String: Any]]) ?? []
    }

    static func stays(_ key: String) async throws -> [Stay] {
        let p = try await plans().first { ($0["key"] as? String) == key }
        return ((p?["stays"] as? [[String: Any]]) ?? []).compactMap(Stay.init)
    }

    static func saveStays(_ key: String, _ stays: [Stay]) async throws {
        var all = try await plans()
        guard let i = all.firstIndex(where: { ($0["key"] as? String) == key }) else {
            throw APIError(message: "This trip isn't on Home anymore.")
        }
        all[i]["stays"] = stays.map(\.dict)
        let _: Empty = try await API.shared.send("api/sync/plans", method: "PUT", body: ["v": all])
    }
}

/// On each trip: what's chosen or booked, and the way into planning hotel & car.
struct TripStays: View {
    let plan: Plan
    @State private var stays: [Stay] = []
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(stays.filter { $0.status != .idea }) { s in
                HStack(spacing: 10) {
                    Image(systemName: s.kind == .hotel ? "bed.double.fill" : "car.fill").foregroundStyle(Color.accentColor).frame(width: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(summary(s)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Text(s.status == .booked ? "Booked" : "Chosen").font(.caption.weight(.bold))
                        .foregroundStyle(s.status == .booked ? Theme.ok : Theme.warn)
                }
            }
            Button { open = true } label: {
                Label(stays.isEmpty ? "Plan hotel & car" : "Hotel & car (\(stays.count) saved)", systemImage: "bed.double")
                    .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).frame(height: 26)
            }
            .buttonStyle(.glass)
        }
        .padding(14)
        .background(Theme.card, in: .rect(cornerRadius: 20))
        .task(id: plan.key) { stays = (try? await HomeSync.stays(plan.key)) ?? [] }
        .sheet(isPresented: $open, onDismiss: { Task { stays = (try? await HomeSync.stays(plan.key)) ?? [] } }) {
            StaysSheet(plan: plan)
        }
    }

    private func summary(_ s: Stay) -> String {
        var parts = ["\(Day.pretty(s.from)) – \(Day.pretty(s.to))"]
        if let p = s.priceText { parts.append(p) }
        if !s.ref.isEmpty { parts.append("Ref \(s.ref)") }
        return parts.joined(separator: " · ")
    }
}

/// Hotel / Car: search Expedia in the app, saved options to compare, choose one, booking details.
struct StaysSheet: View {
    let plan: Plan
    @Environment(\.dismiss) private var dismiss
    @State private var kind: Stay.Kind = .hotel
    @State private var stays: [Stay] = []
    @State private var from = Date()
    @State private var to = Date().addingTimeInterval(3 * 86400)
    @State private var city = ""
    @State private var browsing: URL?
    @State private var saving: Stay?
    @State private var editing: Stay?
    @State private var deleting: Stay?
    @State private var message: String?

    private var arrival: Segment? { plan.options.first?.segments.last }
    private var shown: [Stay] {
        stays.filter { $0.kind == kind }.sorted {
            if $0.status != $1.status { return rank($0.status) < rank($1.status) }
            return ($0.price ?? .infinity) < ($1.price ?? .infinity)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("", selection: $kind) {
                        Text("Hotel").tag(Stay.Kind.hotel); Text("Rental car").tag(Stay.Kind.car)
                    }
                    .pickerStyle(.segmented)

                    Panel(title: kind == .hotel ? "Find a hotel" : "Find a rental car") {
                        DatePicker(kind == .hotel ? "Check in" : "Pick up", selection: $from, displayedComponents: .date)
                        DatePicker(kind == .hotel ? "Check out" : "Drop off", selection: $to, in: from..., displayedComponents: .date)
                        Button { browsing = expediaURL() } label: {
                            Label("Search Expedia near \(arrival?.arr ?? "your destination")", systemImage: "magnifyingglass")
                                .frame(maxWidth: .infinity).frame(height: 28)
                        }
                        .buttonStyle(.glassProminent)
                        Text("Expedia opens inside Waypoint. On a \(kind == .hotel ? "hotel" : "car") you like, tap **Save this option** to keep it here and compare.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button { saving = Stay(kind: kind, name: "", link: "", price: nil, from: Day.iso.string(from: from), to: Day.iso.string(from: to)) } label: {
                            Label("Add one by hand", systemImage: "square.and.pencil")
                        }
                        .font(.subheadline)
                    }

                    if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }

                    if shown.isEmpty {
                        Text("No \(kind == .hotel ? "hotels" : "cars") saved yet.").font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Text(shown.count > 1 ? "SAVED · CHEAPEST FIRST" : "SAVED").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                    }
                    ForEach(shown) { s in StayRow(stay: s, cheapest: s.id == cheapestId,
                                                   open: { if let u = URL(string: s.link) { browsing = u } },
                                                   choose: { Task { await choose(s) } },
                                                   edit: { editing = s },
                                                   delete: { deleting = s }) }
                }
                .padding(16)
            }
            .screen()
            .navigationTitle("Hotel & car")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { await load() }
            .sheet(item: Binding(get: { browsing.map { BrowserTarget(url: $0) } }, set: { browsing = $0?.url })) { t in
                InAppBrowser(start: t.url) { title, url in
                    browsing = nil
                    saving = Stay(kind: kind, name: cleanTitle(title), link: url.absoluteString, price: nil,
                                  from: Day.iso.string(from: from), to: Day.iso.string(from: to))
                }
            }
            .sheet(item: $saving) { s in
                StayEditor(stay: s, isNew: true) { saved in Task { await upsert(saved, note: "Saved \(saved.name).") } }
            }
            .sheet(item: $editing) { s in
                StayEditor(stay: s, isNew: false) { saved in Task { await upsert(saved, note: "Updated \(saved.name).") } }
            }
            .confirmationDialog(deleting.map { "Delete \($0.name.isEmpty ? "this option" : $0.name)?" } ?? "",
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { s in
                Button("Delete", role: .destructive) { Task { await remove(s) } }
                Button("Cancel", role: .cancel) {}
            } message: { s in
                Text(s.status == .booked ? "This only removes it from Waypoint. To cancel the booking itself, open it and cancel on Expedia first." : "It's removed from this trip.")
            }
        }
    }

    private var cheapestId: String? { shown.filter { $0.price != nil }.min { $0.price! < $1.price! }?.id }
    private func rank(_ s: Stay.Status) -> Int { s == .booked ? 0 : s == .chosen ? 1 : 2 }

    private func load() async {
        stays = (try? await HomeSync.stays(plan.key)) ?? []
        // Dates from the trip: arrive on the last flight's day, 3 nights by default.
        if let a = arrival, let d = Day.iso.date(from: a.date) {
            from = d; to = d.addingTimeInterval(3 * 86400)
        }
        if let a = arrival { city = (await Airports.shared.get(a.arr))?.city ?? a.arr }
    }

    /// Expedia search links with the trip's place and dates filled in.
    private func expediaURL() -> URL? {
        let code = arrival?.arr ?? ""
        if kind == .hotel {
            var c = URLComponents(string: "https://www.expedia.com/Hotel-Search")!
            c.queryItems = [
                .init(name: "destination", value: city.isEmpty ? code : "\(city) (\(code))"),
                .init(name: "startDate", value: Day.iso.string(from: from)),
                .init(name: "endDate", value: Day.iso.string(from: to)),
                .init(name: "adults", value: "1"),
            ]
            return c.url
        }
        let us = DateFormatter(); us.locale = Locale(identifier: "en_US_POSIX"); us.dateFormat = "MM/dd/yyyy"
        var c = URLComponents(string: "https://www.expedia.com/carsearch")!
        c.queryItems = [
            .init(name: "locn", value: code), .init(name: "loc2", value: code),
            .init(name: "date1", value: us.string(from: from)), .init(name: "date2", value: us.string(from: to)),
            .init(name: "time1", value: "1000AM"), .init(name: "time2", value: "1000AM"),
        ]
        return c.url
    }

    private func cleanTitle(_ t: String) -> String {
        // "Hotel Name | Expedia" → "Hotel Name"
        let first = t.components(separatedBy: " | ").first ?? t
        return first.replacingOccurrences(of: " - Expedia", with: "").trimmingCharacters(in: .whitespaces)
    }

    private func save(_ list: [Stay]) async -> Bool {
        do { try await HomeSync.saveStays(plan.key, list); stays = list; return true }
        catch { message = error.localizedDescription; return false }
    }

    private func upsert(_ s: Stay, note: String) async {
        var list = stays
        if let i = list.firstIndex(where: { $0.id == s.id }) { list[i] = s } else { list.append(s) }
        if await save(list) { message = note }
    }

    /// One chosen hotel (and one car) per trip: it's the one linked to the flights.
    private func choose(_ s: Stay) async {
        var list = stays.map { x -> Stay in
            var y = x
            if y.kind == s.kind && y.status == .chosen { y.status = .idea }
            return y
        }
        if let i = list.firstIndex(where: { $0.id == s.id }), list[i].status != .booked { list[i].status = .chosen }
        if await save(list) { message = "\(s.name) is the \(s.kind == .hotel ? "hotel" : "car") for this trip." }
    }

    private func remove(_ s: Stay) async {
        if await save(stays.filter { $0.id != s.id }) { message = "Deleted." }
    }
}

private struct BrowserTarget: Identifiable { let url: URL; var id: String { url.absoluteString } }

private struct StayRow: View {
    let stay: Stay
    let cheapest: Bool
    let open: () -> Void
    let choose: () -> Void
    let edit: () -> Void
    let delete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(stay.name.isEmpty ? "Unnamed" : stay.name).font(.headline)
                    Text("\(Day.pretty(stay.from)) – \(Day.pretty(stay.to))\(stay.kind == .hotel && stay.nights > 0 ? " · \(stay.nights) night\(stay.nights == 1 ? "" : "s")" : "")")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text(stay.priceText ?? "No price").font(.headline).foregroundStyle(cheapest ? Theme.ok : .primary)
                    if cheapest { Text("Cheapest").font(.caption2.weight(.bold)).foregroundStyle(Theme.ok) }
                    else if let p = stay.price, stay.kind == .hotel, stay.nights > 0 {
                        Text("$\(Int((p / Double(stay.nights)).rounded())) a night").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            if stay.status == .booked {
                Label("Booked\(stay.ref.isEmpty ? "" : " · Ref \(stay.ref)")\(stay.cancelBy.isEmpty ? "" : " · Free cancel until \(Day.pretty(stay.cancelBy))")",
                      systemImage: "checkmark.seal.fill").font(.caption.weight(.semibold)).foregroundStyle(Theme.ok)
            } else if stay.status == .chosen {
                Label("Chosen for this trip", systemImage: "star.fill").font(.caption.weight(.semibold)).foregroundStyle(Theme.warn)
            }
            if !stay.note.isEmpty { Text(stay.note).font(.footnote).foregroundStyle(.secondary) }
            HStack(spacing: 8) {
                if !stay.link.isEmpty { Button("Open", action: open).buttonStyle(.glass) }
                if stay.status == .idea { Button("Choose", action: choose).buttonStyle(.glassProminent) }
                Button(stay.status == .booked ? "Edit booking" : "Edit", action: edit).buttonStyle(.glass)
                Spacer()
                Button(role: .destructive, action: delete) { Image(systemName: "trash") }.buttonStyle(.borderless)
            }
            .font(.subheadline)
        }
        .padding(16)
        .background(Theme.card, in: .rect(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(stay.status == .idea ? .clear : (stay.status == .booked ? Theme.ok : Theme.warn).opacity(0.6), lineWidth: 1.5))
    }
}

/// Save or edit an option: name, link, total price, dates, and once booked the reference and cancel-by date.
private struct StayEditor: View {
    @State var stay: Stay
    let isNew: Bool
    let done: (Stay) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var priceText = ""
    @State private var fromDate = Date()
    @State private var toDate = Date()
    @State private var cancelDate = Date()
    @State private var hasCancel = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(stay.kind == .hotel ? "Hotel name" : "Rental company and car", text: $stay.name)
                    TextField("Link (Expedia page)", text: $stay.link).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    HStack {
                        Text("Total price $")
                        TextField("0", text: $priceText).keyboardType(.decimalPad)
                    }
                    DatePicker(stay.kind == .hotel ? "Check in" : "Pick up", selection: $fromDate, displayedComponents: .date)
                    DatePicker(stay.kind == .hotel ? "Check out" : "Drop off", selection: $toDate, in: fromDate..., displayedComponents: .date)
                    TextField("Notes (area, breakfast, free cancellation…)", text: $stay.note, axis: .vertical)
                } footer: {
                    Text("Type the total price shown on Expedia so you can compare options.")
                }
                Section("Booking") {
                    Picker("Status", selection: $stay.status) {
                        Text("Just an option").tag(Stay.Status.idea)
                        Text("Chosen for this trip").tag(Stay.Status.chosen)
                        Text("Booked").tag(Stay.Status.booked)
                    }
                    if stay.status == .booked {
                        TextField("Booking reference / itinerary number", text: $stay.ref).textInputAutocapitalization(.characters)
                        Toggle("Free cancellation until", isOn: $hasCancel)
                        if hasCancel { DatePicker("Cancel by", selection: $cancelDate, displayedComponents: .date) }
                        Link(destination: URL(string: "https://www.expedia.com/trips")!) {
                            Label("Manage or cancel on Expedia", systemImage: "arrow.up.right.square")
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "Save option" : "Edit")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .keyboardDone()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var s = stay
                        s.name = s.name.trimmingCharacters(in: .whitespaces)
                        s.price = Double(priceText.replacingOccurrences(of: ",", with: ""))
                        s.from = Day.iso.string(from: fromDate)
                        s.to = Day.iso.string(from: toDate)
                        s.cancelBy = s.status == .booked && hasCancel ? Day.iso.string(from: cancelDate) : ""
                        done(s); dismiss()
                    }
                    .disabled(stay.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                priceText = stay.price.map { String(Int($0.rounded())) } ?? ""
                fromDate = Day.iso.date(from: stay.from) ?? Date()
                toDate = Day.iso.date(from: stay.to) ?? fromDate.addingTimeInterval(86400)
                if let c = Day.iso.date(from: stay.cancelBy) { cancelDate = c; hasCancel = true } else { cancelDate = fromDate }
            }
        }
    }
}

/// A browser inside Waypoint (Expedia and other booking sites) with Back/Forward and "Save this option".
struct InAppBrowser: View {
    let start: URL
    let save: (String, URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var page = BrowserModel()

    var body: some View {
        NavigationStack {
            BrowserView(model: page, start: start)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(page.title.isEmpty ? "Loading…" : page.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button { page.web?.goBack() } label: { Image(systemName: "chevron.backward") }.disabled(!page.canGoBack)
                        Button { page.web?.goForward() } label: { Image(systemName: "chevron.forward") }.disabled(!page.canGoForward)
                        Spacer()
                        Button {
                            if let u = page.url { save(page.title, u) }
                        } label: { Label("Save this option", systemImage: "bookmark.fill").labelStyle(.titleAndIcon) }
                        .buttonStyle(.glassProminent)
                        .disabled(page.url == nil)
                    }
                }
        }
    }
}

@MainActor
final class BrowserModel: NSObject, ObservableObject, WKNavigationDelegate {
    @Published var title = ""
    @Published var url: URL?
    @Published var canGoBack = false
    @Published var canGoForward = false
    weak var web: WKWebView?

    private func sync(_ w: WKWebView) {
        title = w.title ?? ""; url = w.url; canGoBack = w.canGoBack; canGoForward = w.canGoForward
    }
    func webView(_ w: WKWebView, didFinish navigation: WKNavigation!) { sync(w) }
    func webView(_ w: WKWebView, didCommit navigation: WKNavigation!) { sync(w) }
}

private struct BrowserView: UIViewRepresentable {
    let model: BrowserModel
    let start: URL

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        web.navigationDelegate = model
        web.allowsBackForwardNavigationGestures = true
        model.web = web
        web.load(URLRequest(url: start))
        return web
    }
    func updateUIView(_ web: WKWebView, context: Context) {}
}
