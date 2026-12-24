import CoreLocation
import MapKit
import SwiftUI
import UserNotifications

/// "Leave by 4:05 PM" (Dec 2026, phase 2 of the design plan): the drive to the airport from where you are, by Apple Maps,
/// plus the time you like to have there ("Be at the airport" in Settings). Only for people who ask for it: the button on
/// Home's board or the switch in Settings, and that tap is when iPhone asks about your location. The location goes to
/// Apple Maps for the drive and nowhere else. It isn't sent to Waypoint's server and isn't kept, and it's only read while
/// the app is open. One notification 15 minutes before it's time, set on the iPhone itself.
@MainActor @Observable
final class LeaveBy: NSObject, CLLocationManagerDelegate {
    static let shared = LeaveBy()
    static let key = "wp.leaveBy"

    /// The flight you still have to drive to.
    struct Trip: Hashable {
        let flight: String
        let date: String
        let airport: String
        /// When you like to be there, and when it leaves (ms since 1970).
        let there: Double
        let dep: Double
        /// "6:45 PM", as the board shows it.
        let leaves: String
        /// The airport's minutes east of UTC.
        let offset: Int
    }

    private struct Drive: Equatable { let airport: String; let minutes: Int }

    /// You asked for it (the board's button or the switch in Settings).
    private(set) var on = UserDefaults.standard.bool(forKey: LeaveBy.key)
    private var status = CLAuthorizationStatus.notDetermined
    private var drive: Drive?
    /// Right after a tap the board says what comes of it: still looking, or why there's no drive. Later looks stay quiet.
    private var asked = false
    /// How many looks are on their way (one that was cut short can't end the state of the one after it).
    private var looks = 0
    private(set) var note: String?

    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var waiting: [CheckedContinuation<CLLocation?, Never>] = []
    @ObservationIgnored private var round = 0
    @ObservationIgnored private var lookedAt = Date.distantPast
    @ObservationIgnored private var terminals: [String: MKMapItem] = [:]

    override init() {
        super.init()
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        status = manager.authorizationStatus
        // "Allow Once" has run out: it's off again until the next tap.
        if status == .notDetermined { on = false }
        manager.delegate = self
    }

    private var allowed: Bool { status == .authorizedWhenInUse || status == .authorizedAlways }
    /// Location is turned off for Waypoint in iPhone's Settings.
    var denied: Bool { status == .denied || status == .restricted }
    /// Asked for, and iPhone allows it.
    var ready: Bool { on && allowed }
    /// The board's button for it, until the drive is known. nil when iPhone has already said no.
    var button: (title: String, busy: Bool)? {
        if denied { return nil }
        if !ready { return ("When should I leave?", false) }
        if asked, looks > 0 { return ("Checking the drive…", true) }
        return again ? ("Try again", false) : nil
    }
    private var again = false

    /// The drive to this airport in minutes, while it's worth something (a look from the last three hours).
    func minutes(to airport: String) -> Int? {
        guard ready || Self.staged, let d = drive, d.airport == airport, Date().timeIntervalSince(lookedAt) < 3 * 3600 else { return nil }
        return d.minutes
    }

    // MARK: on and off

    /// From a tap only: the first time, iPhone asks about the location.
    func turnOn() {
        guard !denied else { return }
        if ready { tries += 1 } else { Usage.track("airport:leave") }
        asked = true
        say(nil)
        set(true)
        guard status == .notDetermined else { return }
        manager.requestWhenInUseAuthorization()
        // iPhone's question makes the app wait behind it. No question (a copy of the app that isn't allowed to ask)?
        Task {
            try? await Task.sleep(for: .seconds(2))
            if status == .notDetermined, UIApplication.shared.applicationState == .active {
                set(false)
                say("iPhone didn't ask about your location, so Waypoint can't tell how long the drive is.")
            }
        }
    }
    /// Goes up with each "Try again", so the board looks again at once.
    private(set) var tries = 0

    private func say(_ s: String?, again: Bool = false) {
        withAnimation(.wpSpring) {
            if note != s { note = s }
            if self.again != again { self.again = again }
        }
    }

    func turnOff() {
        set(false)
        drive = nil
        asked = false
        say(nil)
        Task { await remind(nil, 0) }
    }

    /// Signing out: nothing of this person stays.
    func forget() {
        drive = nil
        asked = false
        say(nil)
        Task { await remind(nil, 0) }
    }

    private func set(_ v: Bool) {
        if on != v { on = v }
        UserDefaults.standard.set(v, forKey: Self.key)
    }

    // MARK: looking

    /// The board calls this for the flight it follows: a look now, then every 5 minutes in the last hours (half-hourly
    /// before that) while the board is on screen. nil = nothing to drive to.
    func follow(_ t: Trip?) async {
        guard !Self.staged else { return }
        guard let t, ready else { await remind(nil, 0); return }
        while !Task.isCancelled {
            await look(t)
            let left = t.there - Date().timeIntervalSince1970 * 1000
            try? await Task.sleep(for: .seconds(left < 4 * 3600e3 ? 300 : 1800))
        }
    }

    private func look(_ t: Trip) async {
        looks += 1
        defer { looks -= 1 }
        guard let a = await Airports.shared.get(t.airport) else { failed("Couldn't look up \(t.airport). Check your connection."); return }
        let here = await position()
        guard !Task.isCancelled else { return }
        guard let here else { failed("Couldn't find out where you are."); return }
        let far = here.distance(from: CLLocation(latitude: a.coordinate.latitude, longitude: a.coordinate.longitude))
        // Already there, or not on the way there by car (another city).
        guard far > 2500, far < 400_000 else {
            if drive != nil { withAnimation(.wpSpring) { drive = nil } }
            if asked { say(far > 2500 ? "\(t.airport) is too far away to drive to from here." : "You're at \(t.airport) already.") }
            await remind(nil, 0)
            return
        }
        let m = await minutes(from: here, to: a, by: t.there)
        guard !Task.isCancelled else { return }
        guard let m else { failed("Apple Maps couldn't work out the drive."); return }
        lookedAt = Date()
        asked = false
        say(nil)
        let new = Drive(airport: t.airport, minutes: m)
        if new != drive { withAnimation(.wpSpring) { drive = new } }
        await remind(t, m)
    }

    private func failed(_ why: String) { if asked, !Task.isCancelled { say(why, again: true) } }

    /// The drive in minutes: the usual traffic for getting there then, or what's on the road now once it's close.
    private func minutes(from here: CLLocation, to a: Airport, by there: Double) async -> Int? {
        let goal = await terminal(a)
        func ask(_ arrival: Date?) async -> Int? {
            let q = MKDirections.Request()
            q.source = MKMapItem(location: here, address: nil)
            q.destination = goal
            q.transportType = .automobile
            if let arrival { q.arrivalDate = arrival }
            guard let r = try? await MKDirections(request: q).calculateETA() else { return nil }
            return max(1, Int((r.expectedTravelTime / 60).rounded(.up)))
        }
        let then = Date(timeIntervalSince1970: there / 1000)
        if then.timeIntervalSinceNow > 2 * 3600, let m = await ask(then) { return m }
        return await ask(nil)
    }

    /// The airport as Apple Maps knows it, so the drive ends at its terminal; the middle of the airfield when it isn't
    /// found. Big airports have several (cargo, private flights): the one named most like the airport.
    private func terminal(_ a: Airport) async -> MKMapItem {
        if let t = terminals[a.code] { return t }
        let q = MKLocalPointsOfInterestRequest(center: a.coordinate, radius: 4000)
        q.pointOfInterestFilter = MKPointOfInterestFilter(including: [.airport])
        let found = (try? await MKLocalSearch(request: q).start())?.mapItems ?? []
        let names = Self.words("\(a.name) \(a.city)")
        let best = found.map { (item: $0, hits: Self.words($0.name ?? "").intersection(names).count) }.filter { $0.hits > 0 }.max { $0.hits < $1.hits }
        guard let best else { return MKMapItem(location: CLLocation(latitude: a.coordinate.latitude, longitude: a.coordinate.longitude), address: nil) }
        terminals[a.code] = best.item
        return best.item
    }
    private static func words(_ s: String) -> Set<String> {
        Set(s.lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count > 2 && !["airport", "international", "intl", "regional", "the"].contains($0) })
    }

    // MARK: where you are

    /// One position, then nothing more. A recent one is good enough; nothing after 20 seconds means no answer.
    private func position() async -> CLLocation? {
        if let l = manager.location, l.timestamp.timeIntervalSinceNow > -180, l.horizontalAccuracy >= 0 { return l }
        return await withCheckedContinuation { c in
            waiting.append(c)
            guard waiting.count == 1 else { return }
            round += 1
            let mine = round
            manager.requestLocation()
            Task {
                try? await Task.sleep(for: .seconds(20))
                if mine == round { found(nil) }
            }
        }
    }

    private func found(_ l: CLLocation?) {
        round += 1
        let all = waiting
        waiting = []
        for c in all { c.resume(returning: l) }
    }

    private func changed(_ s: CLAuthorizationStatus) {
        if status != s { withAnimation(.wpSpring) { status = s } }
        // "Don't Allow": the switch goes back, and the board stops offering it.
        if denied, on { set(false) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let s = manager.authorizationStatus
        MainActor.assumeIsolated { changed(s) }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let l = locations.last
        MainActor.assumeIsolated { found(l) }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated { found(nil) }
    }

    // MARK: the notification

    private static let note = "leave", noteFor = "wp.leaveFor"

    /// "Leave by 4:05 PM for DL789", 15 minutes before that: set again when the drive or the flight changes, taken back
    /// when there's nothing to drive to any more.
    private func remind(_ t: Trip?, _ minutes: Int) async {
        let center = UNUserNotificationCenter.current(), d = UserDefaults.standard
        let s = await center.notificationSettings().authorizationStatus
        guard let t, s == .authorized || s == .provisional || s == .ephemeral, TripAlerts.on, Notifications.shared.wanted else {
            center.removePendingNotificationRequests(withIdentifiers: [Self.note])
            d.removeObject(forKey: Self.noteFor)
            return
        }
        let go = DayRules.goAt(there: t.there, drive: minutes)
        let wait = (go - 15 * 60000) / 1000 - Date().timeIntervalSince1970
        // That moment has come: the board says it now.
        guard wait > 30 else { center.removePendingNotificationRequests(withIdentifiers: [Self.note]); return }
        let sig = "\(t.flight)|\(t.date)|\(Int(go / 60000))|\(minutes)"
        if d.string(forKey: Self.noteFor) == sig, await center.pendingNotificationRequests().contains(where: { $0.identifier == Self.note }) { return }
        let c = UNMutableNotificationContent()
        c.title = "Leave by \(Clock.show(DayRules.clock(go, t.offset))) for \(t.flight)"
        c.body = "About \(DayRules.span(Double(minutes) * 60000)) by car to \(t.airport). \(t.flight) leaves at \(t.leaves). Open Waypoint for the traffic now."
        c.sound = .default
        // Asked for, and about the next quarter of an hour: quiet hours don't hold it back.
        c.interruptionLevel = .timeSensitive
        c.threadIdentifier = "\(t.flight)|\(t.date)"
        c.userInfo = ["url": "/?tab=plan"]
        try? await center.add(UNNotificationRequest(identifier: Self.note, content: c, trigger: UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)))
        d.set(sig, forKey: Self.noteFor)
    }

    /// Home's trips as they are now: the notification goes when its flight has left them.
    func keep(_ flights: Set<String>) {
        guard let sig = UserDefaults.standard.string(forKey: Self.noteFor) else { return }
        let f = sig.split(separator: "|").prefix(2).joined(separator: "|")
        if !flights.contains(f) { Task { await remind(nil, 0) } }
    }

    // MARK: screenshots

    #if DEBUG
    private static var staged = false
    /// A drive for the made-up trips (Demo.swift): no location, no Apple Maps.
    func stage(_ minutes: Int, to airport: String) {
        Self.staged = true
        lookedAt = Date()
        drive = Drive(airport: airport, minutes: minutes)
    }
    #else
    private static let staged = false
    #endif
}

/// Settings → Travel: when you like to be at the airport, and whether Waypoint works out when to leave.
struct AirportTimeRows: View {
    @AppStorage(DayBoard.leadKey) private var lead = 0

    var body: some View {
        let leave = LeaveBy.shared
        VStack(alignment: .leading, spacing: 12) {
            WPPicker(title: "Be at the airport", selection: Binding(get: { lead }, set: choose),
                     items: [(0, "Automatic")] + DayRules.leads.map { ($0.minutes, $0.label) })
            Text(lead == 0 ? "2 hours before it leaves, 3 when you're going abroad. On the day you fly, Home tells you when to be there."
                 : "On the day you fly, Home tells you when to be there.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            RowDivider()
            ToggleRow(icon: "car", title: "Tell me when to leave",
                      detail: "Apple Maps works out the drive from where you are. Waypoint doesn't keep your location.",
                      isOn: Binding(get: { leave.on }, set: { $0 ? leave.turnOn() : leave.turnOff() }))
                .disabled(leave.denied)
            if leave.denied {
                Text("Location is turned off for Waypoint on this iPhone.").font(.footnote).foregroundStyle(.secondary)
                Button {
                    if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                } label: { Text("Open iPhone Settings").frame(maxWidth: .infinity) }
                    .buttonStyle(.wp)
            }
        }
    }

    /// Kept on the account too, so the website says the same.
    private func choose(_ v: Int) {
        guard v != lead else { return }
        lead = v
        Usage.track("airport:lead")
        Task { let _: Empty? = try? await API.shared.send("api/prefs", method: "PUT", body: ["airportLead": v == 0 ? NSNull() : v]) }
    }
}
