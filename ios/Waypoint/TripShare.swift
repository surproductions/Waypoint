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
    @MainActor
    static func make(title: String, plan: Plan, stays: [Stay]) throws -> URL {
        let formatter = UIMarkupTextPrintFormatter(markupText: html(title: title, plan: plan, stays: stays))
        let renderer = UIPrintPageRenderer()
        renderer.addPrintFormatter(formatter, startingAtPageAt: 0)
        let paper = CGRect(x: 0, y: 0, width: 612, height: 792)
        renderer.setValue(NSValue(cgRect: paper), forKey: "paperRect")
        renderer.setValue(NSValue(cgRect: paper.insetBy(dx: 36, dy: 36)), forKey: "printableRect")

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

    // MARK: the page

    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func letter(_ i: Int) -> String { String(UnicodeScalar(UInt8(65 + min(i, 25)))) }

    private static func flightRow(_ s: Segment) -> String {
        let airline = s.airline.flatMap(AirlineNames.name) ?? AirlineNames.name(String(s.flight.prefix(2))) ?? ""
        let times = [s.time, s.arrTime].compactMap { $0 }.filter { !$0.isEmpty }.map { Clock.show($0) }.joined(separator: " → ")
        let what = airline.isEmpty ? s.flight : "\(s.flight) · \(airline)"
        return "<tr><td class=d>\(esc(Day.pretty(s.date)))</td><td><b>\(esc(s.dep)) → \(esc(s.arr))</b><br><span class=m>\(esc(what))</span></td><td class=t>\(esc(times))</td></tr>"
    }

    private static func optionBlock(_ o: TripOption, index: Int, count: Int) -> String {
        let head = count > 1 ? "<h3>Plan \(letter(index))\(index == 0 ? " · first choice" : " · backup")</h3>" : ""
        return head + "<table>" + o.segments.map(flightRow).joined() + "</table>"
    }

    private static func stayDates(_ s: Stay) -> String {
        if s.kind == .flight { return Day.pretty(s.from) }
        let nights = s.kind == .hotel && s.nights > 0 ? " · \(s.nights) night\(s.nights == 1 ? "" : "s")" : ""
        return "\(s.kind.startLabel) \(Day.pretty(s.from)) · \(s.kind.endLabel) \(Day.pretty(s.to))\(nights)"
    }

    private static func stayBlock(_ s: Stay) -> String {
        let kind = s.kind == .hotel ? "Hotel" : s.kind == .car ? "Rental car" : "Paid flight"
        let tag = s.status == .booked ? "<span class='tag ok'>Booked</span>" : s.status == .chosen ? "<span class=tag>Chosen</span>" : ""
        let name = esc(s.name.isEmpty ? "Unnamed" : s.name)
        var when = esc(stayDates(s))
        if let p = s.priceText { when += " · <b>" + esc(p) + "</b>" }
        var lines = ["<div class=k>\(kind) \(tag)</div>", "<div class=n>\(name)</div>", "<div>\(when)</div>"]
        if !s.address.isEmpty { lines.append("<div>\(esc(s.address))</div>") }
        if !s.ref.isEmpty { lines.append("<div>Reference: <b>\(esc(s.ref))</b></div>") }
        if !s.cancelBy.isEmpty { lines.append("<div>Free cancellation until \(esc(Day.pretty(s.cancelBy)))</div>") }
        if !s.note.isEmpty { lines.append("<div class=m>\(esc(s.note))</div>") }
        if s.link.hasPrefix("https://") { lines.append("<div class=l>\(esc(s.link))</div>") }
        return "<div class=card>" + lines.joined() + "</div>"
    }

    static func html(title: String, plan: Plan, stays: [Stay]) -> String {
        let picked = stays.filter { $0.status != .idea }.sorted { $0.from < $1.from }
        let ideas = stays.filter { $0.status == .idea }.sorted { ($0.price ?? .infinity) < ($1.price ?? .infinity) }
        var body = "<h1>\(esc(title))</h1><div class=m>Made with Waypoint on \(esc(Date().formatted(date: .abbreviated, time: .shortened))). Standby plans can change; check the live status before you go.</div>"
        body += "<h2>Flights</h2>"
        body += plan.options.enumerated().map { optionBlock($0.element, index: $0.offset, count: plan.options.count) }.joined()
        if !picked.isEmpty {
            body += "<h2>Hotel, car and paid flights</h2>" + picked.map(stayBlock).joined()
        }
        if !ideas.isEmpty {
            body += "<h2>Other options we looked at</h2>" + ideas.map(stayBlock).joined()
        }
        let css = """
        body{font-family:-apple-system,Helvetica,sans-serif;font-size:12pt;color:#111}
        h1{font-size:22pt;margin:0 0 4px}h2{font-size:15pt;margin:20px 0 6px;border-bottom:1px solid #ccc;padding-bottom:3px}
        h3{font-size:11pt;color:#1f5fd6;margin:12px 0 4px;text-transform:uppercase}
        table{width:100%;border-collapse:collapse}td{padding:6px 4px;border-bottom:1px solid #eee;vertical-align:top}
        td.d{width:90px;color:#555}td.t{text-align:right;white-space:nowrap}
        .m{color:#666;font-size:10pt}.card{border:1px solid #ddd;border-radius:8px;padding:8px 10px;margin:8px 0;page-break-inside:avoid}
        .k{font-size:9pt;color:#666;text-transform:uppercase;font-weight:bold}.n{font-size:13pt;font-weight:bold;margin:2px 0}
        .tag{background:#e7efff;color:#1f5fd6;border-radius:4px;padding:1px 5px;font-size:8pt}.tag.ok{background:#e3f6e8;color:#1a7f37}
        .l{font-size:8pt;color:#1f5fd6;word-break:break-all}
        """
        return "<html><head><meta charset=utf-8><style>\(css)</style></head><body>\(body)</body></html>"
    }
}
