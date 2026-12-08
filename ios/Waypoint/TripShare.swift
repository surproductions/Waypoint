import SwiftUI
import UIKit

// A trip on Home, ready to hand to family: "Share with family" sends the website's read-only link (flights
// with live status, plus the hotel, car and paid flights saved on the trip), and "Save as PDF" makes a
// printable itinerary they can keep offline.

/// iPhone's share sheet (Messages, Mail, Save to Files, Print…).
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

/// What the share sheet is showing.
struct ShareItems: Identifiable {
    let id = UUID()
    let items: [Any]
}

enum TripPDF {
    /// A multi-page US Letter PDF of the trip, saved in the temporary folder so it can be shared or saved.
    /// `cities` maps airport codes to city names (looked up before calling, so this stays synchronous).
    @MainActor
    static func make(title: String, plan: Plan, stays: [Stay], cities: [String: String] = [:]) throws -> URL {
        Usage.track("home:pdf")
        let formatter = UIMarkupTextPrintFormatter(markupText: html(title: title, plan: plan, stays: stays, cities: cities))
        let renderer = UIPrintPageRenderer()
        renderer.addPrintFormatter(formatter, startingAtPageAt: 0)
        let paper = CGRect(x: 0, y: 0, width: 612, height: 792)
        renderer.setValue(NSValue(cgRect: paper), forKey: "paperRect")
        renderer.setValue(NSValue(cgRect: paper.insetBy(dx: 40, dy: 40)), forKey: "printableRect")

        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, paper, [kCGPDFContextTitle as String: title, kCGPDFContextCreator as String: "Waypoint"])
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: renderer.numberOfPages))
        for i in 0..<renderer.numberOfPages {
            UIGraphicsBeginPDFPage()
            renderer.drawPage(at: i, in: UIGraphicsGetPDFContextBounds())
        }
        UIGraphicsEndPDFContext()

        let safe = title.replacingOccurrences(of: #"[^A-Za-z0-9 ]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Waypoint \(safe.isEmpty ? "trip" : safe).pdf")
        try? FileManager.default.removeItem(at: url)
        try data.write(to: url, options: .atomic)
        return url
    }

    // MARK: the page (same layout as the website's printout: summary, flights by plan, stays, checklist note)

    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func letter(_ i: Int) -> String { String(UnicodeScalar(UInt8(65 + min(i, 25)))) }

    private static func span(_ a: Double?, _ b: Double?) -> String {
        guard let a, let b, b > a else { return "" }
        let m = Int(((b - a) / 60000).rounded())
        return m >= 60 ? "\(m / 60)h \(String(format: "%02d", m % 60))m" : "\(m)m"
    }

    private static func money(_ v: Double) -> String { "$" + Int(v.rounded()).formatted() }

    // The same layout as the website's printout (printTrip): a dark header band, a summary strip, one card
    // per plan with boarding-pass rows, reservation cards with the confirmation number, then the rest.
    private static func legRows(_ segs: [Segment], cities: [String: String]) -> String {
        var out = ""
        for (i, s) in segs.enumerated() {
            let airline = s.airline.flatMap(AirlineNames.name) ?? AirlineNames.name(String(s.flight.prefix(2))) ?? ""
            let nextDay = (s.time ?? "") > (s.arrTime ?? "~") && s.arrTime != nil
            out += "<tr><td class=fl><b>\(esc(s.flight))</b><span>\(esc(airline))</span><span>\(esc(Day.pretty(s.date)))</span></td>"
            out += "<td class=pt><b>\(esc(s.time.map { Clock.show($0) } ?? "—"))</b><span><strong>\(esc(s.dep))</strong> \(esc(cities[s.dep] ?? ""))</span></td>"
            out += "<td class=mid>\(esc(span(s.depAbs, s.arrAbs)))<div class=line></div></td>"
            out += "<td class='pt r'><b>\(esc(s.arrTime.map { Clock.show($0) } ?? "—"))\(nextDay ? "<sup>+1</sup>" : "")</b><span><strong>\(esc(s.arr))</strong> \(esc(cities[s.arr] ?? ""))</span></td></tr>"
            if i + 1 < segs.count, let a = s.arrAbs, let d = segs[i + 1].depAbs, d > a {
                let m = Int(((d - a) / 60000).rounded())
                let c = cities[s.arr].map { "\($0) (\(s.arr))" } ?? s.arr
                out += "<tr class=conn><td colspan=4>Connection in \(esc(c)) &middot; <b>\(m >= 60 ? "\(m / 60)h \(String(format: "%02d", m % 60))m" : "\(m)m")</b>\(m < 45 ? " &middot; <span class=tight>tight</span>" : "")</td></tr>"
            }
        }
        return out
    }

    private static func optionBlock(_ o: TripOption, index: Int, count: Int, cities: [String: String]) -> String {
        let segs = o.segments
        let stops = segs.count > 1 ? "\(segs.count - 1) stop\(segs.count > 2 ? "s" : "")" : "Nonstop"
        let total = span(segs.first?.depAbs, segs.last?.arrAbs)
        let label = count > 1 ? "Plan \(letter(index)) &middot; \(index == 0 ? "First choice" : "Backup")" : "Your flights"
        let meta = "\(esc(segs.first?.dep ?? "")) &rarr; \(esc(segs.last?.arr ?? "")) &middot; \(stops)\(total.isEmpty ? "" : " &middot; \(total)")"
        return "<div class='card\(index == 0 ? " first" : "")'><table class=head><tr><td><span class='badge\(index == 0 ? "" : " soft")'>\(label)</span></td><td class=meta>\(meta)</td></tr></table>"
            + "<table class=leg>" + legRows(segs, cities: cities) + "</table></div>"
    }

    private static func kv(_ label: String, _ value: String, _ cls: String = "") -> String {
        "<td><span class=lab>\(label)</span><span class='v\(cls)'>\(value)</span></td>"
    }

    private static func kindName(_ k: Stay.Kind) -> String { k == .hotel ? "Hotel" : k == .car ? "Rental car" : "Paid flight" }

    private static func stayBlock(_ s: Stay) -> String {
        var cells: [String] = []
        if s.kind == .flight || s.from == s.to {
            cells.append(kv("Date", esc(Day.pretty(s.from))))
        } else {
            cells.append(kv(s.kind.startLabel, esc(Day.pretty(s.from))))
            cells.append(kv(s.kind.endLabel, esc(Day.pretty(s.to))))
            if s.nights > 0 { cells.append(kv(s.kind == .hotel ? "Nights" : "Days", "\(s.nights)")) }
        }
        cells.append(s.ref.isEmpty ? kv("Confirmation", "Not added yet", " none") : kv("Confirmation", esc(s.ref), " ref"))
        let tag = s.status == .booked ? " <span class='st booked'>Booked</span>" : s.status == .chosen ? " <span class=st>Chosen</span>" : ""
        var out = "<div class=card><table class=head><tr><td><span class='badge soft'>\(kindName(s.kind))</span>\(tag)</td>"
        out += "<td class=meta>\(s.price.map { "<b class=price>\(money($0))</b> total" } ?? "")</td></tr></table>"
        out += "<div class=name>\(esc(s.name.isEmpty ? kindName(s.kind) : s.name))</div>"
        if !s.address.isEmpty { out += "<div class=addr>\(esc(s.address))</div>" }
        out += "<table class=kv><tr>\(cells.joined())</tr></table>"
        if !s.cancelBy.isEmpty || !s.note.isEmpty {
            out += "<div class=note>\(s.cancelBy.isEmpty ? "" : "<b>Free cancellation until \(esc(Day.pretty(s.cancelBy)))</b>\(s.note.isEmpty ? "" : " &middot; ")")\(esc(s.note))</div>"
        }
        if s.link.hasPrefix("https://") { out += "<div class=link>\(esc(s.link.count > 110 ? String(s.link.prefix(110)) + "…" : s.link))</div>" }
        return out + "</div>"
    }

    static func html(title: String, plan: Plan, stays: [Stay], cities: [String: String] = [:]) -> String {
        let first = plan.options.first?.segments ?? []
        let a = first.first, z = first.last
        let picked = stays.filter { $0.status != .idea }.sorted { $0.from < $1.from }
        let ideas = stays.filter { $0.status == .idea }.sorted { ($0.price ?? .infinity) < ($1.price ?? .infinity) }
        let hotel = picked.first { $0.kind == .hotel }, car = picked.first { $0.kind == .car }
        let backups = plan.options.count - 1
        let made = Date().formatted(date: .abbreviated, time: .shortened)
        let cityA = a.flatMap { cities[$0.dep] } ?? a?.dep ?? "", cityZ = z.flatMap { cities[$0.arr] } ?? z?.arr ?? ""
        let lastDay = z.map { Day.pretty($0.date) } ?? ""
        let firstDay = a.map { Day.pretty($0.date) } ?? ""

        var body = "<div class=band><table><tr><td><div class=eyebrow>Trip itinerary</div>"
        body += "<h1>\(esc(a?.dep ?? ""))<i>&rarr;</i>\(esc(z?.arr ?? ""))</h1>"
        body += "<div class=sub>\(esc(cityA)) to \(esc(cityZ)) &middot; \(esc(firstDay))\(lastDay != firstDay ? " &ndash; \(esc(lastDay))" : "")</div></td>"
        body += "<td class=made><b>WAYPOINT</b>Made \(esc(made))</td></tr></table></div>"
        func cell(_ label: String, _ big: String, _ small: String) -> String {
            "<td><span class=lab>\(label)</span><b>\(esc(big))</b><small>\(esc(small))</small></td>"
        }
        body += "<table class=sum><tr>"
        body += cell("First choice", first.map(\.flight).joined(separator: " + "), a.map { "\($0.time.map { Clock.show($0) } ?? "") from \($0.dep)" } ?? "")
        body += cell("Backups", backups > 0 ? "\(backups)" : "None", backups == 1 ? "other way there" : backups > 1 ? "other ways there" : "none saved")
        body += cell("Stay", hotel?.name ?? "—", car?.name ?? "No car")
        let paidTotals = StayTotals(stays)
        body += cell("Paid so far", paidTotals.paid > 0 ? money(paidTotals.paid) : "—",
                     paidTotals.chosen > 0 ? "+ \(money(paidTotals.chosen)) chosen" : "\(picked.filter { $0.status == .booked }.count) booked")
        body += "</tr></table>"

        body += "<h2>Flights</h2>"
        body += plan.options.enumerated().map { optionBlock($0.element, index: $0.offset, count: plan.options.count, cities: cities) }.joined()
        if !picked.isEmpty { body += "<h2>Reservations</h2>" + picked.map(stayBlock).joined() }
        let totals = StayTotals(stays)
        if !totals.isEmpty {
            body += "<table class=paid>"
            for p in totals.parts { body += "<tr><td>\(StayTotals.name(p.kind))</td><td class=r>\(money(p.amount))</td></tr>" }
            body += "<tr class=tot><td>Paid so far</td><td class=r>\(money(totals.paid))</td></tr>"
            if totals.chosen > 0 { body += "<tr class=more><td>Chosen, not booked yet</td><td class=r>\(money(totals.chosen))</td></tr><tr class=tot><td>All together</td><td class=r>\(money(totals.paid + totals.chosen))</td></tr>" }
            body += "</table>"
        }
        if !ideas.isEmpty {
            body += "<h2>Other options compared</h2><table class=ideas><tr><th>Type</th><th>Option</th><th>Dates</th><th class=r>Price</th></tr>"
            for s in ideas {
                let dates = s.kind == .flight || s.from == s.to ? Day.pretty(s.from) : "\(Day.pretty(s.from)) – \(Day.pretty(s.to))"
                body += "<tr><td>\(kindName(s.kind))</td><td><b>\(esc(s.name.isEmpty ? "—" : s.name))</b></td><td>\(esc(dates))</td><td class=r>\(s.price.map(money) ?? "—")</td></tr>"
            }
            body += "</table>"
        }
        body += "<table class=foot><tr><td>Times are local to each airport. Standby travel can change at short notice: check live status and your employee travel site before you go.</td><td class=brand>WAYPOINT</td></tr></table>"

        let css = """
        body{font-family:-apple-system,Helvetica,sans-serif;font-size:10pt;line-height:1.4;color:#14161B;margin:0}
        table{width:100%;border-collapse:collapse}td{padding:0;vertical-align:top}
        h1,h2{margin:0}
        .paid{margin-top:10px;border:1px solid #E3E4E8;border-radius:10px}.paid td{padding:7px 12px;border-top:1px solid #EEF0F3}
        .paid tr:first-child td{border-top:0}.paid .r{text-align:right;font-weight:600}
        .paid .tot td{font-weight:700;font-size:11.5pt;background:#F6F7F9}.paid .more td{color:#6B707A}
        .band,.band td{background:#111318;color:#F2F3F5}.band{border-radius:14px;padding:18px 22px 16px}
        .band td{vertical-align:bottom}
        .eyebrow{font-size:7.5pt;letter-spacing:.18em;text-transform:uppercase;color:#9A9EA8;font-weight:600}
        h1{font-size:30pt;font-weight:800;letter-spacing:-.02em;line-height:1.1;margin-top:6px;color:#F2F3F5}
        h1 i{font-style:normal;color:#6D8EF5;margin:0 4px}
        .sub{color:#C9CCD3;font-size:10.5pt;margin-top:3px}
        .made{text-align:right;color:#9A9EA8;font-size:8pt}
        .made b{display:block;color:#F2F3F5;font-size:10pt;letter-spacing:.24em;margin-bottom:2px}
        .sum{margin:14px 0 2px}
        .sum td{width:25%;padding:2px 12px;border-left:1px solid #E3E4E8}
        .sum td:first-child{border-left:0;padding-left:2px}
        .lab{display:block;font-size:6.8pt;letter-spacing:.14em;text-transform:uppercase;color:#8A8F99;font-weight:700}
        .sum b{display:block;font-size:11.5pt;margin-top:2px}.sum small{display:block;color:#6B707A;font-size:8.5pt}
        h2{font-size:7.5pt;letter-spacing:.16em;text-transform:uppercase;color:#8A8F99;font-weight:700;margin:20px 0 8px;padding-bottom:5px;border-bottom:1px solid #E3E4E8;page-break-after:avoid}
        .card{border:1px solid #E3E4E8;border-radius:12px;padding:11px 14px;margin:0 0 10px;page-break-inside:avoid}
        .card.first{border:1.5px solid #14161B}
        .head{margin-bottom:6px}.head td{vertical-align:middle}
        .badge,.st{display:inline-block;border-radius:6px;padding:2px 8px;font-size:7pt;font-weight:700;letter-spacing:.1em;text-transform:uppercase;background:#14161B;color:#fff}
        .badge.soft{background:#EEF0F3;color:#3A3F48}
        .st{background:#E8EEFD;color:#2D5BE3}.st.booked{background:#E3F4E8;color:#1A7F37}
        .meta{text-align:right;color:#6B707A;font-size:8.5pt}.price{color:#14161B;font-size:13pt}
        .leg td{padding:8px 0;border-top:1px solid #EEF0F3;vertical-align:middle}
        .leg tr:first-child td{border-top:0}
        .fl{width:24%}.fl b{display:block;font-size:11pt}.fl span{display:block;color:#6B707A;font-size:8pt}
        .pt{width:27%}.pt.r{text-align:right}
        .pt b{display:block;font-size:17pt;font-weight:800;line-height:1.15}
        .pt sup{font-size:7pt;color:#B4261A;margin-left:2px}
        .pt span{display:block;font-size:9pt;color:#3A3F48}
        .mid{text-align:center;color:#8A8F99;font-size:8pt;padding:0 10px}
        .line{border-top:1.5px dashed #C9CCD3;margin-top:4px}
        .leg tr.conn td{padding:5px 0;color:#6B707A;font-size:8.5pt;text-align:center;border-top:1px dashed #D6D8DD}
        .conn b{color:#14161B}.tight{color:#B4261A;font-weight:700}
        .name{font-size:13pt;font-weight:700}.addr{color:#6B707A;font-size:9pt;margin-top:1px}
        .kv{margin-top:8px;background:#F6F7F9;border-radius:8px}.kv td{padding:7px 10px}
        .v{display:block;font-weight:600;font-size:10pt;margin-top:1px}
        .v.ref{font-family:Menlo,monospace;font-size:10.5pt;letter-spacing:.04em}.v.none{color:#9A9EA8;font-weight:400}
        .note{color:#3A3F48;font-size:8.5pt;margin-top:7px}.note b{color:#1A7F37}
        .link{color:#2D5BE3;font-size:7.5pt;margin-top:4px;word-break:break-all}
        .ideas th{text-align:left;font-size:6.8pt;letter-spacing:.14em;text-transform:uppercase;color:#8A8F99;padding:0 8px 5px 0}
        .ideas td{padding:6px 8px 6px 0;border-top:1px solid #EEF0F3;font-size:9pt}
        .ideas .r{text-align:right;padding-right:0;font-weight:700}
        .foot{margin-top:20px;border-top:1px solid #E3E4E8;color:#8A8F99;font-size:7.5pt}
        .foot td{padding-top:8px}.foot .brand{text-align:right;letter-spacing:.24em;font-weight:700;color:#14161B;white-space:nowrap;padding-left:16px}
        """
        return "<html><head><meta charset=utf-8><style>\(css)</style></head><body>\(body)</body></html>"
    }
}
