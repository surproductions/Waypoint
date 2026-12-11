import Foundation

/// Reads the travel history people download from their employee travel site (Flights → My flights → Import your travel
/// history). The download is a web page saved as .xls (an HTML table: pass rider number, name, flight, departure date,
/// origin/destination…); a CSV or tab-separated copy works too. Same rules as the website's parseTravelHistory /
/// historyGroups in app.jsx: keep the two in step. Everything happens on the iPhone; only each flight's number, date and
/// route are ever saved (never names, pass rider or ticket numbers).
enum TravelHistory {
    struct Row: Hashable {
        /// The pass rider number when the file has one (it tells two people with the same name apart), else the name.
        let who: String
        let name: String
        let airline: String
        let flight: String
        /// yyyy-MM-dd
        let date: String
        let dep: String
        let arr: String
        /// The same key My flights uses (flight|date|dep), so a flight is never saved twice.
        var key: String { "\(flight)|\(date)|\(dep)" }
    }

    /// One person in the file and their flights.
    struct Group: Identifiable, Hashable {
        let who: String
        let name: String
        /// The name, plus the pass rider number's ending when two people share a name.
        let label: String
        let rows: [Row]
        var id: String { who }
    }

    struct File {
        let name: String
        let rows: [Row]
        /// Lines that looked like flights but couldn't be read.
        let bad: Int
    }

    struct Problem: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    static let resavedMessage = "This file was saved again as a spreadsheet, which Waypoint can't read. Download your travel history again and choose that file without opening it first, or save it as CSV."
    static let noFlightsMessage = "No flights found in that file. Choose the travel history download (the Excel file) from your employee travel site."

    // MARK: reading a file

    /// Reads a file chosen in the Files picker (call it off the main thread).
    static func load(_ url: URL, airline: String) -> Result<File, Problem> {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            return .failure(Problem("Couldn't open that file. Try choosing it again."))
        }
        return read(data, name: url.lastPathComponent, airline: airline)
    }

    static func read(_ data: Data, name: String, airline: String) -> Result<File, Problem> {
        if data.count > 8_000_000 { return .failure(Problem("That file is too big to be a travel history download.")) }
        guard let text = decode(data) else { return .failure(Problem(resavedMessage)) }
        guard let parsed = parse(text, airline: airline) else { return .failure(Problem(noFlightsMessage)) }
        return .success(File(name: name, rows: parsed.rows, bad: parsed.bad))
    }

    /// The file as text, or nil for a real spreadsheet (a file opened and saved again in Excel is a zip or a binary
    /// file, which can't be read here). UTF-16 with a byte-order mark (Excel's "Unicode Text"), else UTF-8, else Latin-1.
    static func decode(_ data: Data) -> String? {
        let head = [UInt8](data.prefix(4))
        if head.starts(with: [0x50, 0x4B]) || head.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) { return nil }
        var t: String
        if head.starts(with: [0xFF, 0xFE]) {
            t = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) ?? ""
        } else if head.starts(with: [0xFE, 0xFF]) {
            t = String(data: data.dropFirst(2), encoding: .utf16BigEndian) ?? ""
        } else {
            t = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        }
        if t.hasPrefix("\u{FEFF}") { t.removeFirst() }
        // Binary leftovers: four empty or unreadable characters in a row near the start.
        var run = 0
        for u in t.unicodeScalars.prefix(4000) {
            if u.value == 0 || u.value == 0xFFFD { run += 1; if run >= 4 { return nil } } else { run = 0 }
        }
        return t
    }

    // MARK: finding the flights

    /// Every flight in the first table that looks like a travel history, and how many lines couldn't be read;
    /// nil when no table does. `airline` is used for flight numbers without one ("1190" → "DL1190").
    static func parse(_ text: String, airline: String) -> (rows: [Row], bad: Int)? {
        let html = text.range(of: #"(?i)<t[dh][\s>]"#, options: .regularExpression) != nil
        for rows in (html ? htmlTables(text) : csvTables(text)) {
            guard let hi = rows.firstIndex(where: { r in
                r.contains { $0.range(of: "flight", options: .caseInsensitive) != nil }
                    && r.contains { $0.range(of: "date", options: .caseInsensitive) != nil }
            }) else { continue }
            let head = rows[hi].map { $0.lowercased() }
            func col(_ pattern: String) -> Int {
                head.firstIndex { $0.range(of: pattern, options: .regularExpression) != nil } ?? -1
            }
            let dateCol = col(#"depart.*date|flight date|travel date"#)
            let rider = col(#"rider|pass ?(#|no|number)"#)
            let name = col(#"^name$|passenger|travel+er|^name\b"#)
            let flight = col(#"^flight\b(?!.*date)"#)
            let date = dateCol >= 0 ? dateCol : col(#"^(?!.*issue).*date"#)
            let route = col(#"origin.*dest|route|city ?pair|^o ?/ ?d$"#)
            let from = col(#"^(origin|from)$"#)
            let to = col(#"^(destination|to)$"#)
            let carrier = col(#"airline|carrier"#)
            if flight < 0 || date < 0 || (route < 0 && (from < 0 || to < 0)) { continue }

            var out: [Row] = []
            var bad = 0
            for r in rows[(hi + 1)...] {
                if r.allSatisfy({ $0.isEmpty }) { continue }
                func cell(_ i: Int) -> String { i >= 0 && i < r.count ? r[i] : "" }
                let c = cell(carrier).uppercased()
                let al = carrier >= 0 && c.range(of: #"^([A-Z]{2}|[A-Z][0-9]|[0-9][A-Z])$"#, options: .regularExpression) != nil
                    ? c : airline
                let way = route >= 0 ? routeOf(cell(route)) : routeOf("\(cell(from))/\(cell(to))")
                guard let fl = flightOf(cell(flight), airline: al), let day = dateOf(cell(date)), let rt = way else {
                    bad += 1
                    continue
                }
                let nm = cell(name), rd = cell(rider)
                out.append(Row(who: !rd.isEmpty ? rd : !nm.isEmpty ? nm : "all",
                               name: !nm.isEmpty ? nm : !rd.isEmpty ? rd : "Everyone in the file",
                               airline: fl.airline, flight: fl.flight, date: day, dep: rt.dep, arr: rt.arr))
            }
            if !out.isEmpty { return (out, bad) }
        }
        return nil
    }

    /// The people in the file, most flights first; two with the same name get their pass rider number's ending added.
    static func groups(_ rows: [Row]) -> [Group] {
        var order: [String] = []
        var names: [String: String] = [:]
        var byWho: [String: [Row]] = [:]
        for r in rows {
            if byWho[r.who] == nil { order.append(r.who); names[r.who] = r.name; byWho[r.who] = [] }
            byWho[r.who]?.append(r)
        }
        let list = order.map { (who: $0, name: names[$0] ?? $0, rows: byWho[$0] ?? []) }
        return list.map { g in
            let twins = list.filter { $0.name == g.name }.count > 1
            return Group(who: g.who, name: g.name, label: twins ? "\(g.name) (\(String(g.who.suffix(2))))" : g.name, rows: g.rows)
        }
        .sorted { a, b in
            a.rows.count != b.rows.count ? a.rows.count > b.rows.count : a.label.localizedCompare(b.label) == .orderedAscending
        }
    }

    /// Who is ticked at first: pass rider 00 is usually the employee, else whoever has the most flights.
    static func firstPick(_ groups: [Group]) -> String? {
        let me = groups.filter { $0.who != $0.name && $0.who.range(of: #"-?00$"#, options: .regularExpression) != nil }
        return (me.count == 1 ? me.first : groups.first)?.who
    }

    // MARK: cells

    /// Spaces, tabs and line breaks squeezed to one space, trimmed.
    static func clean(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private static let months = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]

    /// "11/26/26", "11/26/2026", "2026-11-26" or "26NOV26" → "2026-11-26"
    static func dateOf(_ s: String) -> String? {
        let v = clean(s).uppercased()
        var y = 0, mo = 0, d = 0
        if let m = captures(v, #"^([0-9]{1,2})[/.-]([0-9]{1,2})[/.-]([0-9]{2}|[0-9]{4})$"#) {
            mo = Int(m[1]) ?? 0; d = Int(m[2]) ?? 0; y = Int(m[3]) ?? 0
        } else if let m = captures(v, #"^([0-9]{4})-([0-9]{1,2})-([0-9]{1,2})"#) {
            y = Int(m[1]) ?? 0; mo = Int(m[2]) ?? 0; d = Int(m[3]) ?? 0
        } else if let m = captures(v, #"^([0-9]{1,2})[ -]?([A-Z]{3})[A-Z]*[ -]?([0-9]{2}|[0-9]{4})$"#) {
            d = Int(m[1]) ?? 0; mo = (months.firstIndex(of: m[2]) ?? -1) + 1; y = Int(m[3]) ?? 0
        } else {
            return nil
        }
        if y < 100 { y += 2000 }
        guard (1...12).contains(mo), d >= 1, d <= daysIn(mo, y) else { return nil }
        return "\(pad(y, 4))-\(pad(mo, 2))-\(pad(d, 2))"
    }

    /// "1190", "0088", "DL 1190" or "9E3924" → ("DL", "DL1190")
    static func flightOf(_ s: String, airline: String) -> (airline: String, flight: String)? {
        let v = String(clean(s).uppercased().filter { !$0.isWhitespace })
        guard let m = captures(v, #"^([A-Z]{2}|[A-Z][0-9]|[0-9][A-Z])?0*([0-9]{1,4})[A-Z]?$"#),
              let n = Int(m[2]), n > 0 else { return nil }
        let al = m[1].isEmpty ? airline : m[1]
        return (al, "\(al)\(n)")
    }

    /// "ATL/LAX", "ATL-LAX", "ATL LAX" → ("ATL", "LAX")
    static func routeOf(_ s: String) -> (dep: String, arr: String)? {
        let v = clean(s).uppercased()
        guard let m = captures(v, #"^([A-Z]{3})\s*(?:[/\-–>→]|TO)?\s*([A-Z]{3})$"#) else { return nil }
        return (m[1], m[2])
    }

    private static func daysIn(_ month: Int, _ year: Int) -> Int {
        let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
        return [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
    }

    private static func pad(_ n: Int, _ width: Int) -> String {
        let s = String(n)
        return String(repeating: "0", count: max(0, width - s.count)) + s
    }

    /// The whole match and each group ("" for a group that took no part), or nil when it doesn't match.
    private static func captures(_ s: String, _ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i -> String in
            let r = m.range(at: i)
            guard r.location != NSNotFound, let rr = Range(r, in: s) else { return "" }
            return String(s[rr])
        }
    }

    // MARK: tables

    private final class Table {
        var rows: [[String]] = []
        var row: [String]?
        var cell: String?
        func closeCell() {
            guard let c = cell else { return }
            if row == nil { row = [] }
            row?.append(TravelHistory.clean(c))
            cell = nil
        }
        func closeRow() {
            closeCell()
            if let r = row { rows.append(r); row = nil }
        }
    }

    /// Every table in a web page as rows of cell texts, like the website's DOMParser version: tables in the order they
    /// start, each with only its own rows, and a cell's text includes any table inside it. Scripts, styles and
    /// comments are dropped; nothing in the page runs or loads.
    static func htmlTables(_ page: String) -> [[[String]]] {
        var s = page
        for p in [#"(?is)<script\b.*?</script\s*>"#, #"(?is)<style\b.*?</style\s*>"#, #"(?s)<!--.*?-->"#] {
            s = s.replacingOccurrences(of: p, with: "", options: .regularExpression)
        }
        guard let re = try? NSRegularExpression(pattern: #"<\s*(/?)\s*(table|tr|td|th)\b[^>]*>"#, options: .caseInsensitive) else { return [] }
        let ns = s as NSString
        var tables: [Table] = []
        var open: [Table] = []
        var at = 0
        // Text only counts inside a cell (of this table or of one around it); other tags in it are dropped.
        func text(upTo end: Int) {
            guard end > at, open.contains(where: { $0.cell != nil }) else { return }
            let raw = ns.substring(with: NSRange(location: at, length: end - at))
            let plain = entities(raw.contains("<") ? raw.replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression) : raw)
            for t in open where t.cell != nil { t.cell? += plain }
        }
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            text(upTo: m.range.location)
            at = m.range.location + m.range.length
            let closing = ns.substring(with: m.range(at: 1)) == "/"
            switch (ns.substring(with: m.range(at: 2)).lowercased(), closing) {
            case ("table", false):
                let t = Table(); tables.append(t); open.append(t)
            case ("table", true):
                open.popLast()?.closeRow()
            case ("tr", false):
                if let t = open.last { t.closeRow(); t.row = [] }
            case ("tr", true):
                open.last?.closeRow()
            case (_, false):
                if let t = open.last { t.closeCell(); if t.row == nil { t.row = [] }; t.cell = "" }
            default:
                open.last?.closeCell()
            }
        }
        text(upTo: ns.length)
        while let t = open.popLast() { t.closeRow() }
        return tables.map(\.rows)
    }

    /// &amp; &lt; &gt; &quot; &apos; &nbsp; and numbered characters.
    static func entities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "&", let semi = s[i...].prefix(12).firstIndex(of: ";") {
                let name = String(s[s.index(after: i)..<semi])
                if let ch = entity(name) { out.append(ch); i = s.index(after: semi); continue }
            }
            out.append(s[i])
            i = s.index(after: i)
        }
        return out
    }

    private static func entity(_ name: String) -> Character? {
        switch name.lowercased() {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos", "#39": return "'"
        case "nbsp": return " "
        default:
            let n = name.lowercased()
            if n.hasPrefix("#x"), let v = UInt32(n.dropFirst(2), radix: 16), let u = Unicode.Scalar(v) { return Character(u) }
            if n.hasPrefix("#"), let v = UInt32(n.dropFirst()), let u = Unicode.Scalar(v) { return Character(u) }
            return nil
        }
    }

    /// A CSV, semicolon or tab-separated file as one table (the separator is the one the header line uses most).
    static func csvTables(_ text: String) -> [[[String]]] {
        var t = text
        if t.hasPrefix("\u{FEFF}") { t.removeFirst() }
        let lines = t.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let head = lines.first { $0.range(of: "flight", options: .caseInsensitive) != nil } ?? lines.first ?? ""
        func n(_ ch: Character) -> Int { head.filter { $0 == ch }.count + 1 }
        let sep: Character = n("\t") > n(",") && n("\t") > n(";") ? "\t" : n(";") > n(",") ? ";" : ","
        return [lines.map { line -> [String] in
            var out: [String] = []
            var cur = ""
            var quoted = false
            let chars = Array(line)
            var i = 0
            while i < chars.count {
                let ch = chars[i]
                if quoted {
                    if ch == "\"" && i + 1 < chars.count && chars[i + 1] == "\"" { cur.append("\""); i += 1 }
                    else if ch == "\"" { quoted = false }
                    else { cur.append(ch) }
                } else if ch == "\"" {
                    quoted = true
                } else if ch == sep {
                    out.append(clean(cur)); cur = ""
                } else {
                    cur.append(ch)
                }
                i += 1
            }
            out.append(clean(cur))
            return out
        }]
    }
}
