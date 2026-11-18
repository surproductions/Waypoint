import SwiftUI
import WebKit

// Hotel & car for a trip (the "middle option"): search Expedia inside the app, save the options you like
// (name, link, price), compare them, choose one (it's linked to that trip's flights), then add the booking
// reference and cancel-by date once booked. Kept on the trip itself (plans[].stays in the synced Home
// list), so it follows the person to the website and other phones. "Save this option" only reads what the
// page itself publishes for sharing (its title, og:title and schema.org name/address/price) plus any text
// the person selected, all on the phone; nothing is scraped in the background, and booking references
// are typed in by the person.

struct Stay: Identifiable, Hashable {
    enum Kind: String, CaseIterable {
        case hotel, car, flight
        var noun: String { self == .hotel ? "hotel" : self == .car ? "car" : "flight" }
        var icon: String { self == .hotel ? "bed.double.fill" : self == .car ? "car.fill" : "airplane" }
        var startLabel: String { self == .hotel ? "Check in" : self == .car ? "Pick up" : "Departs" }
        var endLabel: String { self == .hotel ? "Check out" : "Drop off" }
    }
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
    var address: String   // hotel address or car pick-up desk, optional
    var added: Double

    init(kind: Kind, name: String, link: String, price: Double?, from: String, to: String) {
        id = UUID().uuidString; self.kind = kind; self.name = name; self.link = link; self.price = price
        note = ""; self.from = from; self.to = to; status = .idea; ref = ""; cancelBy = ""; address = ""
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
        address = d["address"] as? String ?? ""
        added = (d["added"] as? NSNumber)?.doubleValue ?? 0
    }

    var dict: [String: Any] {
        var d: [String: Any] = ["id": id, "kind": kind.rawValue, "name": name, "link": link, "note": note,
                                "from": from, "to": to, "status": status.rawValue, "ref": ref, "cancelBy": cancelBy, "address": address, "added": added]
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
        Usage.track("home:stay-saved")
        // Already shared with family: keep their link up to date.
        if all[i]["share"] is [String: Any] { _ = try? await postShare(all[i]) }
    }

    private struct ShareReply: Decodable { let id: String; let editKey: String }

    private static func postShare(_ plan: [String: Any]) async throws -> ShareReply {
        let share = plan["share"] as? [String: Any]
        var body: [String: Any] = ["plan": plan]
        if let id = share?["id"] as? String { body["id"] = id }
        if let key = share?["editKey"] as? String { body["editKey"] = key }
        return try await API.shared.send("api/share", body: body)
    }

    /// "Share with family": a read-only link to the trip (flights, hotel, car), the same link the website
    /// makes. Made once, then kept up to date; the id is saved on the trip so every device reuses it.
    static func shareTrip(_ key: String) async throws -> URL {
        var all = try await plans()
        guard let i = all.firstIndex(where: { ($0["key"] as? String) == key }) else {
            throw APIError(message: "This trip isn't on Home anymore.")
        }
        let r = try await postShare(all[i])
        Usage.track("home:share")
        let old = all[i]["share"] as? [String: Any]
        if old?["id"] as? String != r.id || old?["editKey"] as? String != r.editKey {
            all[i]["share"] = ["id": r.id, "editKey": r.editKey]
            let _: Empty = try await API.shared.send("api/sync/plans", method: "PUT", body: ["v": all])
        }
        var c = URLComponents(url: Config.server, resolvingAgainstBaseURL: false)!
        c.path = "/"
        c.queryItems = [.init(name: "share", value: r.id)]
        return c.url!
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
                    Image(systemName: s.kind.icon).foregroundStyle(Color.accentColor).frame(width: 22)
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
                Label(stays.isEmpty ? "Hotel, car & paid flights" : "Hotel, car & flights (\(stays.count) saved)", systemImage: "bed.double")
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
        var parts = [s.kind == .flight ? Day.pretty(s.from) : "\(Day.pretty(s.from)) – \(Day.pretty(s.to))"]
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
    private var departure: Segment? { plan.options.first?.segments.first }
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
                        Text("Hotel").tag(Stay.Kind.hotel); Text("Rental car").tag(Stay.Kind.car); Text("Flight").tag(Stay.Kind.flight)
                    }
                    .pickerStyle(.segmented)

                    Panel(title: kind == .hotel ? "Find a hotel" : kind == .car ? "Find a rental car" : "Find a paid flight") {
                        DatePicker(kind.startLabel, selection: $from, displayedComponents: .date)
                        if kind != .flight {
                            DatePicker(kind.endLabel, selection: $to, in: from..., displayedComponents: .date)
                        }
                        Button { browsing = expediaURL() } label: {
                            Label(kind == .flight ? "Search Expedia: \(departure?.dep ?? "") to \(arrival?.arr ?? "")" : "Search Expedia near \(arrival?.arr ?? "your destination")",
                                  systemImage: "magnifyingglass")
                                .frame(maxWidth: .infinity).frame(height: 28)
                        }
                        .buttonStyle(.glassProminent)
                        if kind == .flight {
                            Button { browsing = googleFlightsURL() } label: {
                                Label("Compare on Google Flights", systemImage: "airplane").frame(maxWidth: .infinity).frame(height: 26)
                            }
                            .buttonStyle(.glass)
                        }
                        Text(kind == .flight
                             ? "For a paid ticket (a confirmed backup, or when standby looks too tight). It opens inside Waypoint; tap **Save this option** on a fare you like."
                             : "Expedia opens inside Waypoint. On a \(kind.noun) you like, tap **Save this option** to keep it here and compare.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button { saving = Stay(kind: kind, name: "", link: "", price: nil, from: Day.iso.string(from: from), to: Day.iso.string(from: to)) } label: {
                            Label("Add one by hand", systemImage: "square.and.pencil")
                        }
                        .font(.subheadline)
                    }

                    if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }

                    if shown.isEmpty {
                        Text("No \(kind.noun)s saved yet.").font(.subheadline).foregroundStyle(.secondary)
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
            .navigationTitle("Hotel, car & flights")
            .onAppear { Usage.track("home:stays") }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { await load() }
            .sheet(item: Binding(get: { browsing.map { BrowserTarget(url: $0) } }, set: { browsing = $0?.url })) { t in
                InAppBrowser(start: t.url) { clip in
                    browsing = nil
                    saving = stay(from: clip)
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
        // Dates from the trip: arrive on the last flight's day, 3 nights by default (a paid flight: the
        // trip's own day).
        if let a = arrival, let d = Day.iso.date(from: a.date) {
            from = d; to = d.addingTimeInterval(Double(UserDefaults.standard.object(forKey: "wp.s.nights") as? Int ?? 3) * 86400)
        }
        if let a = arrival { city = (await Airports.shared.get(a.arr))?.city ?? a.arr }
    }

    /// Expedia search links with the trip's place and dates filled in.
    private func expediaURL() -> URL? {
        let code = arrival?.arr ?? ""
        if kind == .flight {
            let us = DateFormatter(); us.locale = Locale(identifier: "en_US_POSIX"); us.dateFormat = "MM/dd/yyyy"
            var c = URLComponents(string: "https://www.expedia.com/Flights-Search")!
            c.queryItems = [
                .init(name: "trip", value: "oneway"),
                .init(name: "leg1", value: "from:\(departure?.dep ?? ""),to:\(code),departure:\(us.string(from: from))TANYT"),
                .init(name: "passengers", value: "adults:1"),
                .init(name: "mode", value: "search"),
            ]
            return c.url
        }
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

    private func googleFlightsURL() -> URL? {
        let q = "Flights from \(departure?.dep ?? "") to \(arrival?.arr ?? "") on \(Day.iso.string(from: from)) one way"
        var c = URLComponents(string: "https://www.google.com/travel/flights")!
        c.queryItems = [.init(name: "q", value: q)]
        return c.url
    }

    /// A new option from the page that was open: a tidy name, the price the person selected (or the one
    /// the page publishes), and the hotel's address.
    private func stay(from clip: PageClip) -> Stay {
        var s = Stay(kind: kind, name: niceName(clip), link: clip.url.absoluteString, price: clip.price,
                     from: Day.iso.string(from: from), to: Day.iso.string(from: to))
        s.address = clip.address
        s.note = clip.details
        if let c = clip.cancelBy { s.cancelBy = c }
        return s
    }

    private func niceName(_ clip: PageClip) -> String {
        let route = "\(departure?.dep ?? "") → \(arrival?.arr ?? "")"
        if kind == .flight {
            // Search pages only say "Flights" or "Expedia"; name it after the trip instead.
            // Best: the flight numbers on the page ("DL 1234 + DL 56 · ATL → LHR").
            if !clip.flights.isEmpty {
                let nums = clip.flights.prefix(3).map { "\($0.prefix(2)) \($0.dropFirst(2))" }.joined(separator: " + ")
                return "\(nums) · \(route)"
            }
            let n = PageClip.tidy(clip.name ?? clip.title)
            let generic = n.isEmpty || PageClip.isGeneric(n)
            if generic { return clip.airline.map { "Flight \(route) · \($0)" } ?? "Flight \(route)" }
            return n
        }
        if let n = clip.name, !n.isEmpty { return PageClip.tidy(n) }
        // Checkout pages are titled "Secure booking", "Review and book"… so try the page heading, then the title.
        for candidate in [clip.heading ?? "", clip.title] {
            let t = PageClip.tidy(candidate)
            if !t.isEmpty && !PageClip.isGeneric(t) { return t }
        }
        // A car's checkout names the car ("Nissan Versa or similar") rather than titling the page with it.
        if kind == .car {
            let car = clip.details.components(separatedBy: " · ").first(where: { $0.localizedCaseInsensitiveContains("or similar") })
            switch (clip.vendor, car) {
            case let (v?, c?): return "\(v) · \(c)"
            case let (nil, c?): return c
            case let (v?, nil): return "\(v) rental car at \(arrival?.arr ?? "")"
            default: break
            }
        }
        return kind == .hotel ? "Hotel near \(arrival?.arr ?? "")" : "Rental car at \(arrival?.arr ?? "")"
    }

    private func save(_ list: [Stay]) async -> Bool {
        do { try await HomeSync.saveStays(plan.key, list); stays = list; return true }
        catch { message = error.localizedDescription; return false }
    }

    private func upsert(_ s: Stay, note: String) async {
        var list = stays
        if let i = list.firstIndex(where: { $0.id == s.id }) { list[i] = s } else { list.append(s) }
        if await save(list) { message = note; Haptic.success() }
    }

    /// One chosen hotel (and one car) per trip: it's the one linked to the flights.
    private func choose(_ s: Stay) async {
        var list = stays.map { x -> Stay in
            var y = x
            if y.kind == s.kind && y.status == .chosen { y.status = .idea }
            return y
        }
        if let i = list.firstIndex(where: { $0.id == s.id }), list[i].status != .booked { list[i].status = .chosen }
        if await save(list) { message = "\(s.name) is the \(s.kind.noun) for this trip." }
    }

    private func remove(_ s: Stay) async {
        if await save(stays.filter { $0.id != s.id }) { message = "Deleted."; Haptic.removed() }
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
                    Text(stay.kind == .flight ? Day.pretty(stay.from) : "\(Day.pretty(stay.from)) – \(Day.pretty(stay.to))\(stay.kind == .hotel && stay.nights > 0 ? " · \(stay.nights) night\(stay.nights == 1 ? "" : "s")" : "")")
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
            if !stay.address.isEmpty { Label(stay.address, systemImage: "mappin.and.ellipse").font(.footnote).foregroundStyle(.secondary) }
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
                    TextField(stay.kind == .hotel ? "Hotel name" : stay.kind == .car ? "Rental company and car" : "Airline, flight and times (e.g. DL 1234 7:05am)", text: $stay.name)
                    TextField("Link (booking page)", text: $stay.link).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    if stay.kind != .flight {
                        TextField(stay.kind == .hotel ? "Address" : "Pick-up location", text: $stay.address, axis: .vertical)
                    }
                    HStack {
                        Text("Total price $")
                        TextField("0", text: $priceText).keyboardType(.decimalPad)
                    }
                    DatePicker(stay.kind.startLabel, selection: $fromDate, displayedComponents: .date)
                    if stay.kind != .flight {
                        DatePicker(stay.kind.endLabel, selection: $toDate, in: fromDate..., displayedComponents: .date)
                    }
                    TextField(stay.kind == .flight ? "Notes (fare type, bags, refundable…)" : "Notes (area, breakfast, free cancellation…)", text: $stay.note, axis: .vertical)
                } footer: {
                    Text("Type the total price shown on the booking site so you can compare options.")
                }
                Section("Booking") {
                    Picker("Status", selection: $stay.status) {
                        Text("Just an option").tag(Stay.Status.idea)
                        Text("Chosen for this trip").tag(Stay.Status.chosen)
                        Text("Booked").tag(Stay.Status.booked)
                    }
                    if stay.status == .booked {
                        TextField(stay.kind == .flight ? "Confirmation code / ticket number" : "Booking reference / itinerary number", text: $stay.ref)
                            .textInputAutocapitalization(.characters)
                        Toggle(stay.kind == .flight ? "Refundable until" : "Free cancellation until", isOn: $hasCancel)
                        if hasCancel { DatePicker("Cancel by", selection: $cancelDate, displayedComponents: .date) }
                        Link(destination: URL(string: "https://www.expedia.com/trips")!) {
                            Label("Manage or cancel on Expedia", systemImage: "arrow.up.right.square")
                        }
                        if stay.kind == .flight, let u = URL(string: stay.link), !stay.link.isEmpty {
                            Link(destination: u) { Label("Open the booking page", systemImage: "arrow.up.right.square") }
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
                        s.to = Day.iso.string(from: s.kind == .flight ? fromDate : toDate)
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
    let save: (PageClip) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var page = BrowserModel()

    var body: some View {
        NavigationStack {
            BrowserView(model: page, start: start)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(page.title.isEmpty ? "Loading…" : page.title)
                .navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .top, spacing: 0) {
                    Text("Tip: select the total price on the page, then tap Save this option.")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                        .background(.bar)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button { page.web?.goBack() } label: { Image(systemName: "chevron.backward") }.disabled(!page.canGoBack)
                        Button { page.web?.goForward() } label: { Image(systemName: "chevron.forward") }.disabled(!page.canGoForward)
                        Spacer()
                        Button {
                            Task { if let c = await page.clip() { save(c) } }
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
    /// Name, address and description seen on earlier pages (the hotel's own page), so the reserve page,
    /// which often leaves them out, still gets them. Only for this browsing session; nothing is sent anywhere.
    private var memory: [String: Any] = [:]

    private func read(_ w: WKWebView) async -> [String: Any] {
        let raw = try? await w.evaluateJavaScript(PageClip.script) as? String
        return raw.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
    }

    private func remember(_ d: [String: Any]) {
        // Only a page about one hotel or car (not a list of search results) is worth remembering.
        guard (d["count"] as? NSNumber)?.intValue == 1 else { return }
        for k in ["name", "address", "airline", "vendor"] {
            if let v = d[k] as? String, !v.isEmpty { memory[k] = v }
        }
        if let v = d["details"] as? String, !v.isEmpty { memory["details"] = v }
        if let v = d["cancel"] as? String, !v.isEmpty { memory["cancel"] = v }
    }

    /// What "Save this option" keeps from the open page (see PageClip), filled in from earlier pages.
    func clip() async -> PageClip? {
        guard let w = web, let u = w.url ?? url else { return nil }
        var d = await read(w)
        for (k, v) in memory where ((d[k] as? String) ?? "").isEmpty { d[k] = v }
        return PageClip(d, url: u, fallbackTitle: w.title ?? title)
    }

    private func sync(_ w: WKWebView) {
        title = w.title ?? ""; url = w.url; canGoBack = w.canGoBack; canGoForward = w.canGoForward
    }
    func webView(_ w: WKWebView, didFinish navigation: WKNavigation!) {
        sync(w)
        Task {
            // Give pages that draw themselves a moment, then note what this one says.
            try? await Task.sleep(for: .seconds(1.5))
            remember(await read(w))
        }
    }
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

/// Details for a saved option, read from the open page when the person taps Save: only what the page
/// publishes for link previews and search engines (title, og:title, schema.org JSON-LD) and the text the
/// person selected. Everything is optional; the editor lets them fix it before saving.
struct PageClip {
    let url: URL
    let title: String
    let name: String?
    var address: String
    let price: Double?
    let airline: String?
    let heading: String?
    let details: String
    let cancelBy: String?
    let flights: [String]   // flight numbers seen on the page (DL1234)
    let vendor: String?     // rental company

    init(_ d: [String: Any], url: URL, fallbackTitle: String) {
        self.url = url
        let og = (d["og"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        title = og.isEmpty ? (d["title"] as? String ?? fallbackTitle) : og
        let n = (d["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        name = n.isEmpty ? nil : n
        address = (d["address"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // A price the person selected wins, then the page's "Total", then the price it publishes.
        price = Self.money(d["selection"] as? String ?? "") ?? (d["total"] as? NSNumber)?.doubleValue
            ?? (d["price"] as? NSNumber)?.doubleValue ?? Self.money(d["price"] as? String ?? "")
        let a = (d["airline"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        airline = a.isEmpty ? nil : a
        let h = (d["h1"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        heading = h.isEmpty ? nil : h
        details = (d["details"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        cancelBy = Self.cancelDate(d["cancel"] as? String ?? "")
        flights = (d["flights"] as? [String]) ?? []
        let v = (d["vendor"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        vendor = v.isEmpty ? nil : v
        // A car's pick-up place goes where a hotel's address would.
        let pickup = (d["pickup"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if address.isEmpty && !pickup.isEmpty { address = pickup }
    }

    /// "Mon, Oct 20 at 11:59pm" / "October 20, 2026" → "2026-10-20" (the next such date when no year is shown).
    static func cancelDate(_ text: String) -> String? {
        var t = text.components(separatedBy: " at ").first ?? text
        t = t.replacingOccurrences(of: #"^[A-Za-z]{3,9},\s*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " .,;")).trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["MMM d, yyyy", "MMMM d, yyyy", "MMM d yyyy", "MMMM d yyyy", "M/d/yyyy", "MMM d", "MMMM d"] {
            f.dateFormat = format
            guard let d = f.date(from: t) else { continue }
            var date = d
            if !format.contains("y") {
                let cal = Calendar(identifier: .gregorian)
                var c = cal.dateComponents([.month, .day], from: d)
                c.year = cal.component(.year, from: Date())
                guard var withYear = cal.date(from: c) else { continue }
                if withYear < Date().addingTimeInterval(-86400) { withYear = cal.date(byAdding: .year, value: 1, to: withYear) ?? withYear }
                date = withYear
            }
            return Day.iso.string(from: date)
        }
        return nil
    }

    /// "$1,234.56 total" → 1234.56 (the biggest amount when several are selected, i.e. the total).
    static func money(_ text: String) -> Double? {
        guard !text.isEmpty, let re = try? NSRegularExpression(pattern: #"(?:US\$|\$|USD\s?)?\s?(\d{1,3}(?:,\d{3})+|\d+)(?:\.(\d{1,2}))?"#) else { return nil }
        let ns = text as NSString
        let values = re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m -> Double? in
            let whole = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: ",", with: "")
            let cents = m.range(at: 2).location == NSNotFound ? "" : "." + ns.substring(with: m.range(at: 2))
            return Double(whole + cents)
        }.filter { $0 > 0 && $0 < 100_000 }
        return values.max()
    }

    /// Page titles that name the step, not the hotel / car / flight.
    static func isGeneric(_ t: String) -> Bool {
        t.range(of: #"(?i)^(flights?|hotels?|hotel search|car rentals?|rental cars?|expedia|google flights|google|search|results|book|booking options|select (your )?(departing|returning|flight)|choose|secure (booking|checkout)|checkout|check out|payment|review|review and book|complete your booking|trip details|your trip|confirm|almost done)\b"#,
                options: .regularExpression) != nil
    }

    /// "Hotel Name, Miami (2026 prices) | Expedia" → "Hotel Name, Miami".
    static func tidy(_ t: String) -> String {
        var s = t
        for sep in [" | ", " – ", " - ", " — "] {
            if let r = s.range(of: sep, options: .backwards),
               s[r.upperBound...].range(of: #"(?i)expedia|hotels\.com|booking|kayak|google|priceline|orbitz|travelocity|deals?|prices?|reviews?"#, options: .regularExpression) != nil {
                s = String(s[..<r.lowerBound])
            }
        }
        s = s.replacingOccurrences(of: #"\s*\((?:[^)]*(?:\d{4}|price|deal|review|updated)[^)]*)\)"#, with: "", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"(?i)^(book|cheap|compare)\s+"#, with: "", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Runs in the open page; returns JSON text.
    static let script = #"""
    (function () {
      var out = { title: document.title || '', selection: String(window.getSelection ? window.getSelection() : '').slice(0, 300) };
      var og = document.querySelector('meta[property="og:title"]');
      if (og) out.og = og.getAttribute('content') || '';
      var want = /^(Hotel|LodgingBusiness|Resort|Motel|Hostel|Product|Offer|AutoRental|Flight|Car)$/;
      function addr(a) {
        if (!a) return '';
        if (typeof a === 'string') return a;
        return [a.streetAddress, a.addressLocality, a.addressRegion, a.postalCode].filter(Boolean).join(', ');
      }
      function price(o) {
        if (!o) return null;
        if (Array.isArray(o)) o = o[0];
        return o.price || o.lowPrice || (o.priceSpecification && o.priceSpecification.price) || null;
      }
      function visit(x) {
        if (!x || typeof x !== 'object') return;
        if (Array.isArray(x)) { x.forEach(visit); return; }
        if (x['@graph']) visit(x['@graph']);
        var t = [].concat(x['@type'] || []).join(' ');
        if (t.split(' ').some(function (k) { return want.test(k); })) {
          if (x.name) out.count = (out.count || 0) + 1;
          if (!out.name && x.name) out.name = String(x.name);
          if (!out.address && x.address) out.address = addr(x.address);
          if (out.price == null) { var p = price(x.offers) || x.price; if (p != null) out.price = p; }
          if (!out.airline && x.provider && x.provider.name) out.airline = String(x.provider.name);
        }
      }
      document.querySelectorAll('script[type="application/ld+json"]').forEach(function (s) {
        try { visit(JSON.parse(s.textContent)); } catch (e) {}
      });
      // What the page shows (the reserve page often has no structured data): its heading, the total,
      // and a few lines that describe the room, car or fare and its cancellation terms.
      var h1 = document.querySelector('h1');
      if (h1) out.h1 = (h1.innerText || '').trim().slice(0, 120);
      var text = ((document.body && document.body.innerText) || '').slice(0, 60000);
      var lines = text.split('\n').map(function (s) { return s.replace(/\s+/g, ' ').trim(); }).filter(function (s) { return s && s.length < 160; });
      var money = /(?:US\$|\$)\s?(\d{1,3}(?:,\d{3})+|\d+)(?:\.(\d{2}))?/;
      function amt(s) { var m = s.match(money); return m ? parseFloat(m[1].replace(/,/g, '') + (m[2] ? '.' + m[2] : '')) : null; }
      var totals = [];
      for (var i = 0; i < lines.length; i++) {
        var L = lines[i];
        if (/^(trip total|total|total due( today| at pick-?up)?|total price|amount due|due today|pay now|pay at pick-?up|price total|total cost|estimated total|lowest total price|total for \d+ travell?ers?|flight total)\b/i.test(L) && !/per (night|day)|avg|average/i.test(L)) {
          for (var j = i; j < Math.min(lines.length, i + 3); j++) { var a = amt(lines[j]); if (a) { totals.push(a); break; } }
        }
      }
      if (totals.length) out.total = Math.max.apply(null, totals);
      else {
        // Google Flights / Expedia flight pages: "$289 one way", "$512 round trip", "Book with Delta $289".
        for (var q = 0; q < lines.length && out.total == null; q++) {
          if (/\b(one way|round trip|roundtrip|book with)\b/i.test(lines[q]) && amt(lines[q])) out.total = amt(lines[q]);
        }
      }
      // Flight numbers: "DL 1234", "Delta 1234", "Delta Air Lines 1234".
      var AIR = { delta: 'DL', american: 'AA', united: 'UA', southwest: 'WN', alaska: 'AS', jetblue: 'B6', spirit: 'NK', frontier: 'F9',
        hawaiian: 'HA', 'air france': 'AF', klm: 'KL', 'virgin atlantic': 'VS', 'british airways': 'BA', lufthansa: 'LH', aeromexico: 'AM',
        'korean air': 'KE', westjet: 'WS', 'air canada': 'AC', emirates: 'EK', 'qatar airways': 'QR', etihad: 'EY', latam: 'LA', 'sun country': 'SY', allegiant: 'G4' };
      var CODES = /^(DL|AA|UA|WN|AS|B6|NK|F9|HA|AF|KL|VS|BA|LH|AM|KE|WS|AC|EK|QR|EY|LA|SY|G4|9E|OO|YX|MQ|OH|QX|IB|AZ|LX|TK|NH|JL|CX|SQ|QF|VA|CM|AV|SV)$/;
      var fl = [];
      var mCode, reCode = /\b([A-Z0-9]{2}) ?(\d{1,4})\b/g;
      while ((mCode = reCode.exec(text)) && fl.length < 4) { if (CODES.test(mCode[1]) && /[A-Z]/.test(mCode[1])) { var f1 = mCode[1] + mCode[2]; if (fl.indexOf(f1) < 0) fl.push(f1); } }
      var reName = /\b(Delta|American|United|Southwest|Alaska|JetBlue|Spirit|Frontier|Hawaiian|Air France|KLM|Virgin Atlantic|British Airways|Lufthansa|Aeromexico|Korean Air|WestJet|Air Canada|Emirates|Qatar Airways|Etihad|LATAM|Sun Country|Allegiant)(?: Air ?Lines| Airlines| Airways)?(?: flight)? (\d{1,4})\b/g, mName;
      while ((mName = reName.exec(text)) && fl.length < 4) {
        var f2 = AIR[mName[1].toLowerCase()] + mName[2];
        if (fl.indexOf(f2) < 0) fl.push(f2);
        if (!out.airline) out.airline = mName[1];
      }
      if (fl.length) out.flights = fl;
      // Rental company and pick-up place.
      var vendor = text.match(/\b(Hertz|Avis|Enterprise|Budget|National|Alamo|Sixt|Thrifty|Dollar|Fox Rent A Car|Payless|Advantage|Europcar|Zipcar|Turo)\b/);
      if (vendor) out.vendor = vendor[1];
      for (var pu = 0; pu < lines.length; pu++) {
        var mp = lines[pu].match(/^pick-?up(?: location)?\s*[:\-–]?\s*(.*)$/i);
        if (!mp) continue;
        var place = mp[1] || lines[pu + 1] || '';
        if (place && !/\d{1,2}:\d{2}|^(mon|tue|wed|thu|fri|sat|sun)/i.test(place)) { out.pickup = place.slice(0, 120); break; }
      }
      var picks = [];
      function pick(re, max) {
        for (var k = 0; k < lines.length; k++) {
          var s = lines[k];
          if (s.length > (max || 80) || /\$/.test(s) || picks.indexOf(s) >= 0) continue;
          if (re.test(s)) { picks.push(s); return; }
        }
      }
      pick(/\b(room|suite|studio|king|queen|double|twin|bunk)\b/i);
      pick(/\bor similar\b/i);
      pick(/^(economy|compact|mid-?size|intermediate|standard|full-?size|premium|luxury|suv|minivan|convertible|pickup truck)( (car|suv|van|elite|special))?$/i);
      pick(/\b(economy|compact|mid-?size|intermediate|standard|full-?size|premium|luxury|suv|minivan|convertible)\b.*\b(car|suv|van)\b/i);
      pick(/\b(basic economy|main cabin|comfort\+?|premium select|delta one|first class|business class|economy class|premium economy)\b/i);
      pick(/\b\d{1,2}:\d{2}\s?(am|pm)\b.*\b\d{1,2}:\d{2}\s?(am|pm)\b/i, 100);
      pick(/^(nonstop|\d stops?)\b/i, 60);
      pick(/\b(breakfast included|free breakfast|all inclusive|unlimited mileage)\b/i);
      pick(/\b(free cancell?ation|fully refundable|non-?refundable|partially refundable)\b/i, 100);
      out.details = picks.slice(0, 4).join(' · ');
      var c = text.match(/(?:free cancell?ation|fully refundable|cancel for free)\s+(?:until|before|by)\s+([^\n.(]{4,40})/i);
      if (c) out.cancel = c[1].trim();
      return JSON.stringify(out);
    })()
    """#
}
