import SwiftUI
import WebKit

// Hotel & car for a trip (the "middle option"): search Expedia inside the app, save the options you like
// (name, link, price), compare them, choose one (it's linked to that trip's flights), then add the booking
// reference and cancel-by date once booked. Kept on the trip itself (plans[].stays in the synced Home
// list), so it follows the person to the website and other phones. "Save this option" reads the open page on
// the phone (title, og:title, schema.org name/address/price, the visible total and terms, any selected text).
// When a page reads like a finished booking (a confirmation or itinerary number), the browser offers to save
// it as Booked with that number; nothing is saved without a tap and nothing is sent anywhere else. Sign-ins
// to Expedia and Booking.com stay in the app's own browser storage on this iPhone (WKWebsiteDataStore.default).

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

/// What the trip's bookings add up to: booked (bought) ones by kind, plus chosen ones not booked yet.
struct StayTotals {
    let parts: [(kind: Stay.Kind, amount: Double)]
    let paid: Double
    let chosen: Double
    let unpriced: Int
    init(_ stays: [Stay]) {
        let booked = stays.filter { $0.status == .booked }
        parts = Stay.Kind.allCases.compactMap { k in
            let v = booked.filter { $0.kind == k }.compactMap(\.price).reduce(0, +)
            return v > 0 ? (k, v) : nil
        }
        paid = booked.compactMap(\.price).reduce(0, +)
        chosen = stays.filter { $0.status == .chosen }.compactMap(\.price).reduce(0, +)
        unpriced = booked.filter { $0.price == nil }.count
    }
    var isEmpty: Bool { paid == 0 && chosen == 0 }
    static func money(_ v: Double) -> String { "$" + Int(v.rounded()).formatted() }
    static func name(_ k: Stay.Kind) -> String { k == .hotel ? "Hotel" : k == .car ? "Rental car" : "Flights" }
}

/// "Paid so far": the booked hotel, car and flights with their total.
struct StayTotalCard: View {
    let totals: StayTotals
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Paid so far").font(.wp(14, weight: .medium)).foregroundStyle(Theme.ink2)
                Spacer()
                Text(StayTotals.money(totals.paid)).font(.wp(22, weight: .bold)).monospacedDigit().rollingNumber(totals.paid)
            }
            if totals.parts.count > 1 || (totals.parts.count == 1 && totals.chosen > 0) {
                ForEach(totals.parts, id: \.kind) { p in
                    HStack {
                        Label(StayTotals.name(p.kind), systemImage: p.kind.icon).font(.subheadline).foregroundStyle(Theme.ink2)
                        Spacer()
                        Text(StayTotals.money(p.amount)).font(.subheadline.weight(.semibold)).monospacedDigit()
                    }
                }
            } else if let p = totals.parts.first {
                Text(StayTotals.name(p.kind)).font(.caption).foregroundStyle(Theme.ink2)
            }
            if totals.chosen > 0 {
                Text("Plus \(StayTotals.money(totals.chosen)) chosen but not booked yet: \(StayTotals.money(totals.paid + totals.chosen)) in all.")
                    .font(.caption).foregroundStyle(Theme.ink2)
            }
            if totals.unpriced > 0 {
                Text("\(totals.unpriced) booking\(totals.unpriced == 1 ? " has" : "s have") no price yet. Edit it to add the total.")
                    .font(.caption).foregroundStyle(Theme.ink2)
            }
        }
        .padding(12)
        .background(Theme.sunken, in: .rect(cornerRadius: 14))
    }
}

/// Reads and writes one trip in the synced Home list, keeping every field the app doesn't know about.
enum HomeSync {
    static func plans() async throws -> [[String: Any]] {
        let raw = try await API.shared.json("api/sync", ["have": ""]) as? [String: Any]
        return SyncEdit.items(raw, "plans") ?? []
    }

    static func stays(_ key: String) async throws -> [Stay] {
        let p = try await plans().first { ($0["key"] as? String) == key }
        return ((p?["stays"] as? [[String: Any]]) ?? []).compactMap(Stay.init)
    }

    static func saveStays(_ key: String, _ stays: [Stay]) async throws {
        var trip: [String: Any] = [:]
        try await SyncEdit.trip(key) { p in p["stays"] = stays.map(\.dict); trip = p; return true }
        Usage.track("home:stay-saved")
        // Already shared with family: keep their link up to date.
        if trip["share"] is [String: Any] { _ = try? await postShare(trip) }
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
        guard let trip = try await plans().first(where: { ($0["key"] as? String) == key }) else {
            throw APIError(message: "This trip isn't on Home anymore.")
        }
        let r = try await postShare(trip)
        Usage.track("home:share")
        let old = trip["share"] as? [String: Any]
        if old?["id"] as? String != r.id || old?["editKey"] as? String != r.editKey {
            try await SyncEdit.trip(key) { p in p["share"] = ["id": r.id, "editKey": r.editKey]; return true }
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
            let totals = StayTotals(stays)
            if !totals.isEmpty { StayTotalCard(totals: totals) }
            Button { open = true } label: {
                Label(stays.isEmpty ? "Hotel, car & paid flights" : "Hotel, car & flights (\(stays.count) saved)", systemImage: "bed.double")
                    .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).frame(height: 26)
            }
            .buttonStyle(.wp)
        }
        .padding(14)
        .background(Theme.card, in: .rect(cornerRadius: 20))
        .task(id: plan.key) { stays = (try? await HomeSync.stays(plan.key)) ?? [] }
        // A deleted option put back after the sheet was closed.
        .onReceive(NotificationCenter.default.publisher(for: .wpRestored)) { n in
            guard n.object as? String == "plans", !open else { return }
            Task { if let v = try? await HomeSync.stays(plan.key) { stays = v } }
        }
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
    /// The next trip on Home that leaves from where this one lands (the way back): its day ends the hotel
    /// and car dates, its time sets the car's drop-off.
    @State private var back: (date: String, time: String?)?
    /// The hotel / car dates worked out from the trip (landing day to the way back), put back when Flight is left.
    @State private var stayDates: (from: Date, to: Date)?
    @State private var browsing: URL?
    @State private var signOutAsk = false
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
                    WPSegmented(selection: $kind, items: [(Stay.Kind.hotel, "Hotel"), (.car, "Rental car"), (.flight, "Flight")], animation: nil)

                    Panel(title: kind == .hotel ? "Find a hotel" : kind == .car ? "Find a rental car" : "Find a paid flight") {
                        WPDateBox(title: kind.startLabel, date: $from)
                        if kind != .flight {
                            WPDateBox(title: kind.endLabel, date: $to, range: WPDateBox.from(from))
                        }
                        Button { browsing = expediaURL() } label: {
                            Label(kind == .flight ? "Search Expedia: \(departure?.dep ?? "") to \(arrival?.arr ?? "")" : "Search Expedia near \(arrival?.arr ?? "your destination")",
                                  systemImage: "magnifyingglass")
                                .frame(maxWidth: .infinity).frame(height: 28)
                        }
                        .buttonStyle(.wpProminent)
                        if kind == .hotel {
                            Button { browsing = bookingURL() } label: {
                                Label("Search Booking.com", systemImage: "building.2").frame(maxWidth: .infinity).frame(height: 26)
                            }
                            .buttonStyle(.wp)
                        }
                        if kind == .flight {
                            Button { browsing = googleFlightsURL() } label: {
                                Label("Compare on Google Flights", systemImage: "airplane").frame(maxWidth: .infinity).frame(height: 26)
                            }
                            .buttonStyle(.wp)
                        }
                        Text(kind == .flight
                             ? "For a paid ticket (a confirmed backup, or when standby looks too tight). It opens inside Waypoint; tap **Save this option** on a fare you like."
                             : "It opens inside Waypoint with your dates\(back != nil ? " (until your flight back)" : "") filled in. Tap **Save this option** on a \(kind.noun) you like; once you book, Waypoint offers to save the booking and its confirmation number.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button { saving = Stay(kind: kind, name: "", link: "", price: nil, from: Day.iso.string(from: from), to: Day.iso.string(from: to)) } label: {
                            Label("Add one by hand", systemImage: "square.and.pencil")
                        }
                        .font(.subheadline)
                    }

                    if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                    if !StayTotals(stays).isEmpty { StayTotalCard(totals: StayTotals(stays)) }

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

                    VStack(alignment: .leading, spacing: 6) {
                        Text("You stay signed in to Expedia and Booking.com inside Waypoint. That sign-in is kept on this iPhone only.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("Sign out of booking sites") { signOutAsk = true }.font(.footnote.weight(.semibold))
                    }
                    .padding(.top, 8)
                }
                .padding(16)
            }
            .screen()
            .navigationTitle("Hotel, car & flights")
            .onAppear { Usage.track("home:stays") }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }.sharedBackgroundVisibility(.hidden) }
            .task { await load() }
            // A paid flight goes on the trip's first day, a hotel or car from the landing day (the website's rule).
            .onChange(of: kind) { was, now in
                if now == .flight, let d = departure.flatMap({ Day.iso.date(from: $0.date) }) { from = d }
                else if was == .flight, let s = stayDates { from = s.from; to = s.to }
            }
            .onReceive(NotificationCenter.default.publisher(for: .wpRestored)) { n in if n.object as? String == "plans" { Task { await load() } } }
            .toastHost(1)
            .fullScreenCover(item: Binding(get: { browsing.map { BrowserTarget(url: $0) } }, set: { browsing = $0?.url })) { t in
                InAppBrowser(start: t.url) { clip in
                    browsing = nil
                    saving = stay(from: clip)
                }
            }
            .wpActions("Sign out of booking sites?", message: "Your saved options and bookings stay on the trip.", isPresented: $signOutAsk) {
                [WPAction("Sign out", icon: "rectangle.portrait.and.arrow.right", destructive: true) {
                    Task { await BookingSites.signOut(); message = "Signed out of Expedia and Booking.com on this iPhone." }
                }]
            }
            .sheet(item: $saving) { s in
                StayEditor(stay: s, isNew: true) { saved in Task { await upsert(saved, note: "Saved \(saved.name).") } }
            }
            .sheet(item: $editing) { s in
                StayEditor(stay: s, isNew: false) { saved in Task { await upsert(saved, note: "Updated \(saved.name).") } }
            }
            .wpActions(item: $deleting, title: { "Delete \($0.name.isEmpty ? "this option" : $0.name)?" },
                       message: { $0.status == .booked ? "This only removes it from Waypoint. To cancel the booking itself, open it and cancel on Expedia first." : "It's removed from this trip." }) { s in
                [WPAction("Delete", icon: "trash", destructive: true) { Task { await remove(s) } }]
            }
        }
    }

    private var cheapestId: String? { shown.filter { $0.price != nil }.min { $0.price! < $1.price! }?.id }
    private func rank(_ s: Stay.Status) -> Int { s == .booked ? 0 : s == .chosen ? 1 : 2 }

    private func load() async {
        stays = (try? await HomeSync.stays(plan.key)) ?? []
        // Dates from the trip: arrive on the last flight's day, 3 nights by default (a paid flight: the
        // trip's own day).
        if let a = arrivalDay, let d = Day.iso.date(from: a) {
            from = d; to = d.addingTimeInterval(Double(UserDefaults.standard.object(forKey: "wp.s.nights") as? Int ?? 3) * 86400)
        }
        if let a = arrival { city = (await Airports.shared.get(a.arr))?.city ?? a.arr }
        if let a = arrival, let raw = try? await HomeSync.plans() {
            // Earliest other trip leaving from this trip's last airport on or after the day it lands.
            var best: (date: String, time: String?)?
            for p in raw where (p["key"] as? String) != plan.key {
                guard let opt = (p["options"] as? [[String: Any]])?.first,
                      let seg = (opt["segments"] as? [[String: Any]])?.first,
                      (seg["dep"] as? String) == a.arr, let d = seg["date"] as? String, d >= (arrivalDay ?? a.date) else { continue }
                if best == nil || d < best!.date { best = (d, seg["time"] as? String) }
            }
            if let best, let d = Day.iso.date(from: best.date), d > from {
                back = best
                to = d
            }
        }
        stayDates = (from, to)
        if kind == .flight, let d = departure.flatMap({ Day.iso.date(from: $0.date) }) { from = d }
    }

    /// The day the trip's last flight lands, where it lands ("yyyy-MM-dd"): a red-eye leaving at 11 PM lands the next
    /// day, so the hotel and the car start then (they started the day before, Dec 2026). From the landing time, like the
    /// "+1" on flight cards (Segment.arrivalDay); else the flight's own date.
    private var arrivalDay: String? {
        guard let a = arrival else { return nil }
        guard let n = a.arrivalDay else { return a.date }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date(timeIntervalSince1970: Double(n) * 86400))
    }

    /// "HH:MM" plus minutes, rounded to the half hour (up, or down for a negative shift) → Expedia's "1030AM", and the
    /// days that moves it: landing at 11:30 PM picks up at 12:30 AM the next day, a 1 AM flight back drops off at 11 PM
    /// the day before (both were squeezed into the same day).
    private func carTime(_ hhmm: String?, shift: Int, fallback: String = "1000AM") -> (time: String, days: Int) {
        guard let t = hhmm, t.count >= 5, let h = Int(t.prefix(2)), let m = Int(t.dropFirst(3).prefix(2)) else { return (fallback, 0) }
        var mins = h * 60 + m + shift
        mins = shift >= 0 ? Int((Double(mins) / 30).rounded(.up)) * 30 : Int((Double(mins) / 30).rounded(.down)) * 30
        let days = Int((Double(mins) / 1440).rounded(.down))
        mins -= days * 1440
        let hh = mins / 60, mm = mins % 60
        return (String(format: "%02d%02d%@", hh % 12 == 0 ? 12 : hh % 12, mm, hh < 12 ? "AM" : "PM"), days)
    }

    /// Booking.com hotel search for the trip's city and dates.
    private func bookingURL() -> URL? {
        var c = URLComponents(string: "https://www.booking.com/searchresults.html")!
        c.queryItems = [
            .init(name: "ss", value: city.isEmpty ? (arrival?.arr ?? "") : city),
            .init(name: "checkin", value: Day.iso.string(from: from)),
            .init(name: "checkout", value: Day.iso.string(from: to)),
            .init(name: "group_adults", value: "1"), .init(name: "no_rooms", value: "1"), .init(name: "group_children", value: "0"),
        ]
        return c.url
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
        let pick = carTime(arrival?.arrTime, shift: 45), drop = carTime(back?.time, shift: -120)
        var c = URLComponents(string: "https://www.expedia.com/carsearch")!
        c.queryItems = [
            .init(name: "locn", value: code), .init(name: "loc2", value: code),
            // Pick up about 45 minutes after landing; drop off 2 hours before the flight back.
            .init(name: "date1", value: us.string(from: from.addingTimeInterval(Double(pick.days) * 86400))),
            .init(name: "date2", value: us.string(from: to.addingTimeInterval(Double(drop.days) * 86400))),
            .init(name: "time1", value: pick.time), .init(name: "time2", value: drop.time),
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
        // A finished booking: its confirmation number and the dates it shows.
        if let r = clip.ref { s.ref = r }
        if clip.confirmed { s.status = .booked }
        if let a = clip.start { s.from = a }
        if let b = clip.end, b >= s.from { s.to = b }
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
        if kind == .hotel, let n = clip.pageName { return PageClip.tidy(n) }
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
        let was = stays.map(\.dict), rest = stays.filter { $0.id != s.id }
        guard await save(rest) else { return }
        message = nil
        Haptic.removed()
        let left = rest.map(\.dict), key = plan.key
        Toast.shared.show("Deleted \(s.name.isEmpty ? "the option" : s.name).") {
            let now = try await HomeSync.stays(key).map(\.dict)
            try await HomeSync.saveStays(key, PutBack.list(now, was: was, left: left) { $0["id"] as? String ?? "" }.compactMap { Stay($0) })
            NotificationCenter.default.post(name: .wpRestored, object: "plans")
            return "\(s.name.isEmpty ? "That option" : s.name) is back."
        }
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
                if !stay.link.isEmpty { Button("Open", action: open).buttonStyle(.wp) }
                if stay.status == .idea { Button("Choose", action: choose).buttonStyle(.wpProminent) }
                Button(stay.status == .booked ? "Edit booking" : "Edit", action: edit).buttonStyle(.wp)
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
                    WPDateBox(title: stay.kind.startLabel, date: $fromDate)
                    if stay.kind != .flight {
                        WPDateBox(title: stay.kind.endLabel, date: $toDate, range: WPDateBox.from(fromDate))
                    }
                    TextField(stay.kind == .flight ? "Notes (fare type, bags, refundable…)" : "Notes (area, breakfast, free cancellation…)", text: $stay.note, axis: .vertical)
                } footer: {
                    Text("Type the total price shown on the booking site so you can compare options.")
                }
                Section("Booking") {
                    WPPicker(title: "Status", selection: $stay.status,
                             items: [(Stay.Status.idea, "Just an option"), (.chosen, "Chosen for this trip"), (.booked, "Booked (paid)")])
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    if stay.status == .booked {
                        TextField(stay.kind == .flight ? "Confirmation code / ticket number" : "Booking reference / itinerary number", text: $stay.ref)
                            .textInputAutocapitalization(.characters)
                        Toggle(stay.kind == .flight ? "Refundable until" : "Free cancellation until", isOn: $hasCancel)
                        if hasCancel { WPDateBox(title: "Cancel by", date: $cancelDate) }
                        Link(destination: URL(string: "https://www.expedia.com/trips")!) {
                            Label("Manage or cancel on Expedia", systemImage: "arrow.up.right")
                        }
                        if stay.kind == .flight, let u = URL(string: stay.link), !stay.link.isEmpty {
                            Link(destination: u) { Label("Open the booking page", systemImage: "arrow.up.right") }
                        }
                    }
                }
            }
            .wpForm()
            .navigationTitle(isNew ? "Save option" : "Edit")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .keyboardDone()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }.sharedBackgroundVisibility(.hidden)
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
                }.sharedBackgroundVisibility(.hidden)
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

/// Sign-ins to booking sites live in the app's own browser storage (cookies and site data) on this iPhone.
enum BookingSites {
    static let domains = ["expedia", "booking.com", "bstatic", "hotels.com", "kayak", "google"]
    @MainActor
    static func signOut() async {
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: types)
        let mine = records.filter { r in domains.contains { r.displayName.localizedCaseInsensitiveContains($0) } }
        await store.removeData(ofTypes: types, for: mine)
    }
    /// "www.expedia.com" → "Expedia".
    static func name(_ host: String?) -> String {
        let h = (host ?? "").lowercased()
        if h.contains("expedia") { return "Expedia" }
        if h.contains("booking.com") { return "Booking.com" }
        if h.contains("google") { return "Google" }
        if h.contains("kayak") { return "Kayak" }
        return h.replacingOccurrences(of: "www.", with: "")
    }
}

/// A full-screen browser inside Waypoint for Expedia, Booking.com and other booking sites: it keeps you
/// signed in, has Back/Forward and "Save this option", and offers to save a booking once one is made.
struct InAppBrowser: View {
    let start: URL
    let save: (PageClip) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var page = BrowserModel()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { dismiss() } label: {
                    CloseCircle()
                }
                .accessibilityLabel("Close")
                Spacer(minLength: 0)
                VStack(spacing: 1) {
                    HStack(spacing: 4) {
                        Image(systemName: "lock.fill").font(.wp(10, weight: .semibold)).foregroundStyle(.secondary)
                        Text(BookingSites.name(page.url?.host ?? start.host)).font(.subheadline.weight(.semibold))
                    }
                    Text(page.title.isEmpty ? "Loading…" : PageClip.tidy(page.title)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: 240)
                Spacer(minLength: 0)
                Button { page.web?.reload() } label: {
                    Image(systemName: "arrow.clockwise").font(.wp(15, weight: .semibold)).frame(width: 36, height: 36)
                        .background(Theme.sunken, in: Circle())
                }
                .accessibilityLabel("Reload")
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Theme.card)
            ProgressView(value: page.progress).progressViewStyle(.linear).tint(Color.accentColor)
                .opacity(page.progress > 0 && page.progress < 1 ? 1 : 0).frame(height: 2)

            ZStack(alignment: .top) {
                BrowserView(model: page, start: start)
                if let found = page.booking {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.seal.fill").font(.title2).foregroundStyle(Theme.ok)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Booking found").font(.subheadline.weight(.bold))
                            Text(found.ref.map { "Confirmation \($0)" } ?? "Save it to this trip").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Button("Save") { Haptic.success(); save(found) }
                            .font(.subheadline.weight(.bold)).buttonStyle(.wpProminent).tint(Color.accentColor)
                        Button { page.booking = nil } label: { CloseCircle() }
                            .accessibilityLabel("Not now")
                    }
                    .padding(12)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
                    .padding(12)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.wpSpring, value: page.booking?.ref)

            HStack(spacing: 18) {
                Button { page.web?.goBack() } label: { Image(systemName: "chevron.backward").font(.wp(18, weight: .semibold)) }
                    .disabled(!page.canGoBack)
                Button { page.web?.goForward() } label: { Image(systemName: "chevron.forward").font(.wp(18, weight: .semibold)) }
                    .disabled(!page.canGoForward)
                Spacer()
                Button {
                    Task { if let c = await page.clip() { save(c) } }
                } label: {
                    Label("Save this option", systemImage: "bookmark.fill").font(.subheadline.weight(.bold))
                        .padding(.horizontal, 16).frame(height: 42)
                        .background(Color.accentColor, in: Capsule()).foregroundStyle(.white)
                }
                .disabled(page.url == nil)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 4)
            .background(Theme.card)
        }
        .background(Theme.card.ignoresSafeArea())
    }
}

@MainActor
final class BrowserModel: NSObject, ObservableObject, WKNavigationDelegate {
    @Published var title = ""
    @Published var url: URL?
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var progress: Double = 0
    /// A page that reads like a finished booking (confirmation number shown): offered once per number.
    @Published var booking: PageClip?
    private var offered: Set<String> = []
    private var watch: NSKeyValueObservation?
    weak var web: WKWebView? {
        didSet { watch = web?.observe(\.estimatedProgress) { [weak self] w, _ in Task { @MainActor in self?.progress = w.estimatedProgress } } }
    }
    /// Name, address and description seen on earlier pages (the hotel's own page), so the reserve page,
    /// which often leaves them out, still gets them. Only for this browsing session; nothing is sent anywhere.
    private var memory: [String: Any] = [:]

    private func read(_ w: WKWebView) async -> [String: Any] {
        let raw = try? await w.evaluateJavaScript(PageClip.script) as? String
        return raw.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
    }

    private func remember(_ d: [String: Any]) {
        // A page showing exactly one address is about one place: keep its name and address.
        if (d["addrCount"] as? NSNumber)?.intValue == 1 {
            for k in ["nearAddress", "nearName", "pageName"] { if let v = d[k] as? String, !v.isEmpty { memory[k] = v } }
        }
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
            let d = await read(w)
            remember(d)
            // A confirmation page: offer to save it as booked (the person still taps Save).
            if (d["confirmed"] as? Bool) == true, let ref = d["ref"] as? String, !ref.isEmpty, !offered.contains(ref) {
                offered.insert(ref)
                var full = d
                for (k, v) in memory where ((full[k] as? String) ?? "").isEmpty { full[k] = v }
                if let u = w.url { booking = PageClip(full, url: u, fallbackTitle: w.title ?? title) }
            }
        }
    }
    func webView(_ w: WKWebView, didCommit navigation: WKNavigation!) { sync(w) }
}

private struct BrowserView: UIViewRepresentable {
    let model: BrowserModel
    let start: URL

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Persistent storage, so Expedia / Booking.com sign-ins last between visits (this iPhone only),
        // and Safari's name in the user agent so sites serve their normal mobile pages.
        config.websiteDataStore = .default()
        config.applicationNameForUserAgent = "Version/26.0 Mobile/15E148 Safari/604.1"
        let web = WKWebView(frame: .zero, configuration: config)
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
    let ref: String?        // confirmation / itinerary number on a booking page
    let confirmed: Bool     // the page says the booking is done
    let start: String?      // check-in / pick-up date shown on the page (yyyy-MM-dd)
    let end: String?        // check-out / drop-off date
    let pageName: String?   // the hotel's name as the page shows it (near its address, or its title element)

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
        let near = (d["nearAddress"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if address.isEmpty && !near.isEmpty { address = near }
        if address.isEmpty && !pickup.isEmpty { address = pickup }
        let pn = ((d["pageName"] as? String) ?? (d["nearName"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let pn2 = (d["nearName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // The element named as the hotel's title wins; else the line above the address.
        pageName = [pn, pn2].first { !$0.isEmpty && !Self.isGeneric($0) }
        let r = (d["ref"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        ref = r.isEmpty ? nil : r
        confirmed = (d["confirmed"] as? Bool) == true && !r.isEmpty
        start = Self.cancelDate(d["start"] as? String ?? "")
        end = Self.cancelDate(d["end"] as? String ?? "")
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

    /// "$1,234.56 total" → 1234.56: the biggest dollar amount (when several are selected, that's the total). A number
    /// without $ or USD counts only when it's all there is ("412.37", a price a page publishes without its sign):
    /// selected text with a date or a room number in it read "Jan 11, 2027" as $2,027 (Dec 2026).
    static func money(_ text: String) -> Double? {
        guard !text.isEmpty else { return nil }
        let num = #"(\d{1,3}(?:,\d{3})+|\d+)(?:\.(\d{1,2}))?"#
        let ns = text as NSString
        func amounts(_ pattern: String) -> [Double] {
            guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
            return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m -> Double? in
                let whole = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: ",", with: "")
                let cents = m.range(at: 2).location == NSNotFound ? "" : "." + ns.substring(with: m.range(at: 2))
                return Double(whole + cents)
            }.filter { $0 > 0 && $0 < 100_000 }
        }
        let marked = amounts(#"(?:US\$|\$|USD)\s?"# + num) + amounts(num + #"\s?(?:USD|dollars)\b"#)
        return marked.max() ?? amounts(#"^\s*"# + num + #"\s*$"#).first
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
      var seen = [];
      var mCode, reCode = /\b([A-Z0-9]{2}) ?(\d{1,4})\b/g;
      while ((mCode = reCode.exec(text))) { if (CODES.test(mCode[1]) && /[A-Z]/.test(mCode[1])) seen.push({ at: mCode.index, f: mCode[1] + mCode[2] }); }
      var reName = /\b(Delta|American|United|Southwest|Alaska|JetBlue|Spirit|Frontier|Hawaiian|Air France|KLM|Virgin Atlantic|British Airways|Lufthansa|Aeromexico|Korean Air|WestJet|Air Canada|Emirates|Qatar Airways|Etihad|LATAM|Sun Country|Allegiant)(?: Air ?Lines| Airlines| Airways)?(?: flight)? (\d{1,4})\b/g, mName;
      while ((mName = reName.exec(text))) {
        seen.push({ at: mName.index, f: AIR[mName[1].toLowerCase()] + mName[2] });
        if (!out.airline) out.airline = mName[1];
      }
      // In the page's order, so a connection's first flight comes first ("Delta 1234" then "DL 56"), each once.
      var fl = [];
      seen.sort(function (a, b) { return a.at - b.at; }).forEach(function (x) { if (fl.length < 4 && fl.indexOf(x.f) < 0) fl.push(x.f); });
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
      // A finished booking: the confirmation / itinerary number and the dates it shows. The number is capitals and
      // digits ("7301 2245 8899", "HX8K2P"): words after the label ("Reservation for 2 days", "Reservation details for 2
      // guests" on a checkout page) aren't one (Dec 2026).
      var refLabel = /\b(?:itinerary|confirmation|booking|reservation|record locator)\s*(?:number|no\.?|code|id|#)?\s*(?:is)?\s*[:#]?\s*/gi;
      var refCode = /^[A-Z0-9][A-Z0-9 .\-]{4,22}[A-Z0-9]/;
      function refOf(s) {
        var c = s ? s.match(refCode) : null;
        if (!c || /\$/.test(s)) return null;
        var v = c[0].replace(/\s+[A-Z]$/, '');
        return /\d/.test(v) && v.replace(/[^A-Z0-9]/g, '').length >= 5 ? v.slice(0, 24) : null;
      }
      for (var r = 0; r < lines.length && !out.ref; r++) {
        var lm; refLabel.lastIndex = 0;
        while (!out.ref && (lm = refLabel.exec(lines[r]))) out.ref = refOf(lines[r].slice(refLabel.lastIndex));
        if (!out.ref && /^(itinerary|confirmation|booking|reservation)\s*(number|no\.?|code|id|#)\s*:?$/i.test(lines[r])) out.ref = refOf(lines[r + 1]);
      }
      // Done, in so many words: "is confirmed", "you're all set", "thanks for booking", "we've sent your confirmation".
      // A checkout page's "Confirmation email will be sent to you" isn't (it read as booked before paying).
      out.confirmed = !!out.ref && /(\b(booking|reservation|trip|stay|rental|car|flight|itinerary)\b[^\n.]{0,30}\b(is|has been|was) (now )?confirmed|\b(booking|reservation) confirmed|you['’]?re all set|your (trip|booking|reservation|stay|car|flight) is (booked|confirmed)|thanks?(,| for| you)[^\n]{0,40}\bbook(ed|ing)\b|booking complete|(sent|emailed) (you )?(a |your )?confirmation|confirmation (email )?(has been|was) sent)/i.test(text.slice(0, 20000));
      var MON = /\b(jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\.? \d{1,2}(?:, \d{4})?/i;
      function dateAfter(re) {
        for (var k = 0; k < lines.length; k++) {
          if (!re.test(lines[k])) continue;
          for (var j = k; j < Math.min(lines.length, k + 3); j++) { var md = lines[j].match(MON); if (md) return md[0]; }
        }
        return null;
      }
      // The hotel as the page shows it: an address line ("5101 W Century Blvd, Inglewood, CA 90304") and the
      // name just above it (Expedia's checkout and hotel pages publish no structured data for either).
      var ADDR = /^\d{1,6}[A-Za-z]?\s+[^,]{2,60},\s*[^,]{2,40},\s*([A-Z]{2}\s*\d{5}(-\d{4})?|[A-Za-z .]{2,30}\s+[A-Z0-9]{3,4}\s?[A-Z0-9]{0,4}|[A-Za-z .]{3,30})(,\s*[A-Za-z .]{2,40})?$/;
      var addrAt = [];
      for (var ai = 0; ai < lines.length; ai++) if (ADDR.test(lines[ai]) && !/\$/.test(lines[ai])) addrAt.push(ai);
      out.addrCount = addrAt.length;
      if (addrAt.length) {
        var at = addrAt[0];
        out.nearAddress = lines[at];
        for (var ni = at - 1; ni >= Math.max(0, at - 4); ni--) {
          var cand = lines[ni];
          if (cand.length < 4 || cand.length > 120 || /^\d+(\.\d)?\s*(\/\s*10)?$/.test(cand) || /\$|reviews?|rating|out of|^\d+\s*\/\s*\d+$|^(photos?|gallery|share|save)$/i.test(cand)) continue;
          out.nearName = cand; break;
        }
      }
      var titled = document.querySelector('[data-stid="content-hotel-title"] h1, [data-stid="content-hotel-title"], h1[data-stid], [data-testid="property-name"], #hp_hotel_name, h2.pp-header__title');
      if (titled && titled.innerText) out.pageName = titled.innerText.trim().split('\n')[0].slice(0, 120);
      out.start = dateAfter(/^(check-?in|pick-?up)\b/i);
      out.end = dateAfter(/^(check-?out|drop-?off)\b/i);
      return JSON.stringify(out);
    })()
    """#
}
