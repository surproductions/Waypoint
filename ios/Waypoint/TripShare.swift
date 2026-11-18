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

    private static func place(_ code: String, _ cities: [String: String]) -> String {
        if let c = cities[code], !c.isEmpty { return "<b>\(esc(code))</b> \(esc(c))" }
        return "<b>\(esc(code))</b>"
    }

    private static func legRows(_ segs: [Segment], cities: [String: String]) -> String {
        var out = ""
        for (i, s) in segs.enumerated() {
            let airline = s.airline.flatMap(AirlineNames.name) ?? AirlineNames.name(String(s.flight.prefix(2))) ?? ""
            out += "<tr><td class=d>\(esc(Day.pretty(s.date)))</td>"
            out += "<td class=f><b>\(esc(s.flight))</b><br><span class=m>\(esc(airline))</span></td>"
            out += "<td><span class=t>\(esc(s.time.map { Clock.show($0) } ?? "—"))</span><br>\(place(s.dep, cities))</td>"
            out += "<td class=a>&rarr;<br><span class=m>\(esc(span(s.depAbs, s.arrAbs)))</span></td>"
            out += "<td><span class=t>\(esc(s.arrTime.map { Clock.show($0) } ?? "—"))</span><br>\(place(s.arr, cities))</td></tr>"
            if i + 1 < segs.count, let a = s.arrAbs, let d = segs[i + 1].depAbs, d > a {
                let m = Int(((d - a) / 60000).rounded())
                let c = cities[s.arr].map { "\($0) (\(s.arr))" } ?? s.arr
                out += "<tr class=c><td></td><td colspan=4>Connection in \(esc(c)): <b>\(m >= 60 ? "\(m / 60)h \(String(format: "%02d", m % 60))m" : "\(m)m")</b>\(m < 45 ? " &middot; tight" : "")</td></tr>"
            }
        }
        return out
    }

    private static func optionBlock(_ o: TripOption, index: Int, count: Int, cities: [String: String]) -> String {
        let segs = o.segments
        let stops = segs.count > 1 ? "\(segs.count - 1) stop\(segs.count > 2 ? "s" : "")" : "nonstop"
        let total = span(segs.first?.depAbs, segs.last?.arrAbs)
        let head = count > 1 ? "Plan \(letter(index)) &middot; \(index == 0 ? "first choice" : "backup")" : "Flights"
        let sub = "\(esc(segs.first?.dep ?? "")) &rarr; \(esc(segs.last?.arr ?? "")) &middot; \(stops)\(total.isEmpty ? "" : " &middot; \(total) in all")"
        return "<h3>\(head) <span class=s>\(sub)</span></h3><table class=\(index == 0 ? "main" : "opt")>" + legRows(segs, cities: cities) + "</table>"
    }

    private static func stayDates(_ s: Stay) -> String {
        if s.kind == .flight || s.from == s.to { return Day.pretty(s.from) }
        let nights = s.kind == .hotel && s.nights > 0 ? " · \(s.nights) night\(s.nights == 1 ? "" : "s")" : ""
        return "\(s.kind.startLabel) \(Day.pretty(s.from)) · \(s.kind.endLabel) \(Day.pretty(s.to))\(nights)"
    }

    private static func stayBlock(_ s: Stay) -> String {
        let kind = s.kind == .hotel ? "Hotel" : s.kind == .car ? "Rental car" : "Paid flight"
        let tag = s.status == .booked ? " <span class='tag ok'>BOOKED</span>" : s.status == .chosen ? " <span class=tag>CHOSEN</span>" : ""
        let price = s.price.map { "<td class=p>\(money($0))</td>" } ?? "<td></td>"
        var lines = ["<div class=n>\(esc(s.name.isEmpty ? kind : s.name))</div>", "<div>\(esc(stayDates(s)))</div>"]
        if !s.address.isEmpty { lines.append("<div>\(esc(s.address))</div>") }
        if !s.ref.isEmpty { lines.append("<div>Booking reference: <b>\(esc(s.ref))</b></div>") }
        if !s.cancelBy.isEmpty { lines.append("<div>Free cancellation until \(esc(Day.pretty(s.cancelBy)))</div>") }
        if !s.note.isEmpty { lines.append("<div class=m>\(esc(s.note))</div>") }
        if s.link.hasPrefix("https://") { lines.append("<div class=l>\(esc(s.link))</div>") }
        return "<table class=card><tr><td class=k>\(kind.uppercased())\(tag)</td>\(price)</tr><tr><td colspan=2>" + lines.joined() + "</td></tr></table>"
    }

    static func html(title: String, plan: Plan, stays: [Stay], cities: [String: String] = [:]) -> String {
        let first = plan.options.first?.segments ?? []
        let a = first.first, z = first.last
        let picked = stays.filter { $0.status != .idea }.sorted { $0.from < $1.from }
        let ideas = stays.filter { $0.status == .idea }.sorted { ($0.price ?? .infinity) < ($1.price ?? .infinity) }
        let total = picked.compactMap(\.price).reduce(0, +)
        let hotel = picked.first { $0.kind == .hotel }, car = picked.first { $0.kind == .car }
        let backups = plan.options.count - 1
        let made = Date().formatted(date: .abbreviated, time: .shortened)
        let cityA = a.flatMap { cities[$0.dep] } ?? a?.dep ?? "", cityZ = z.flatMap { cities[$0.arr] } ?? z?.arr ?? ""

        var body = "<table class=top><tr><td><div class=h1>\(esc(a?.dep ?? "")) &rarr; \(esc(z?.arr ?? ""))</div>"
        body += "<div class=m>\(esc(cityA)) to \(esc(cityZ)) &middot; \(esc(a.map { Day.pretty($0.date) } ?? ""))</div></td>"
        body += "<td class=brand>Waypoint<br><span class=m>Standby trip plan &middot; \(esc(made))</span></td></tr></table>"
        func cell(_ label: String, _ big: String, _ small: String) -> String {
            "<td class=sum><span class=lab>\(label)</span><br><b>\(esc(big))</b><br><span class=m>\(esc(small))</span></td>"
        }
        body += "<table class=sums><tr>"
        body += cell("FIRST CHOICE", first.map(\.flight).joined(separator: " + "), a.map { "\($0.time.map { Clock.show($0) } ?? "") from \($0.dep)" } ?? "")
        body += cell("BACKUPS", backups > 0 ? "\(backups)" : "None", backups == 1 ? "other way to get there" : backups > 1 ? "other ways to get there" : "add some on Home")
        body += cell("STAY", hotel?.name ?? "—", car?.name ?? "No car chosen")
        body += cell("BOOKED / CHOSEN", total > 0 ? money(total) : "—", "\(picked.count) item\(picked.count == 1 ? "" : "s")")
        body += "</tr></table>"

        body += "<h2>Flights</h2>"
        body += plan.options.enumerated().map { optionBlock($0.element, index: $0.offset, count: plan.options.count, cities: cities) }.joined()
        if !picked.isEmpty { body += "<h2>Hotel, car and paid flights</h2>" + picked.map(stayBlock).joined() }
        if !ideas.isEmpty { body += "<h2>Other options compared</h2>" + ideas.map(stayBlock).joined() }
        body += "<p class=foot>Times are local to each airport. Standby travel can change at short notice: check live status and your employee travel site before you go.</p>"

        let css = """
        body{font-family:-apple-system,Helvetica,sans-serif;font-size:10.5pt;color:#111}
        table{width:100%;border-collapse:collapse}
        .top td{vertical-align:bottom;border-bottom:3px solid #1F55C4;padding-bottom:8px}
        .h1{font-size:24pt;font-weight:bold}.brand{text-align:right;color:#1F55C4;font-weight:bold;font-size:12pt}
        .sums{margin:10px 0 4px;border-collapse:separate;border-spacing:6px}
        td.sum{background:#F1F4FA;border-radius:6px;padding:7px 9px;vertical-align:top;width:25%}
        .lab{font-size:7.5pt;color:#555;letter-spacing:.04em}
        h2{font-size:13pt;margin:16px 0 4px;border-bottom:1px solid #ccc;padding-bottom:3px}
        h3{font-size:9.5pt;color:#1F55C4;margin:10px 0 3px}.s{color:#555;font-weight:normal}
        table.main{background:#F7F9FD}
        td{padding:6px 5px;border-bottom:1px solid #e6e6e6;vertical-align:top}
        td.d{width:70px;color:#555}td.f{width:120px}td.a{width:56px;text-align:center;color:#1F55C4}
        .t{font-size:12pt;font-weight:bold}
        tr.c td{font-size:8.5pt;color:#555;padding-top:2px;padding-bottom:2px}
        .m{color:#555;font-size:8.5pt}.l{color:#1F55C4;font-size:7.5pt;word-break:break-all}
        table.card{border:1px solid #ddd;margin:6px 0;page-break-inside:avoid}
        table.card td{border:0;padding:5px 9px}
        td.k{font-size:8pt;color:#666;font-weight:bold}td.p{text-align:right;font-weight:bold;font-size:11pt}
        .n{font-size:11.5pt;font-weight:bold;margin-bottom:2px}
        .tag{background:#E7EFFF;color:#1F55C4;padding:0 4px}.tag.ok{background:#E3F6E8;color:#1A7F37}
        .foot{margin-top:16px;padding-top:6px;border-top:1px solid #ccc;color:#666;font-size:8pt}
        """
        return "<html><head><meta charset=utf-8><style>\(css)</style></head><body>\(body)</body></html>"
    }
}
