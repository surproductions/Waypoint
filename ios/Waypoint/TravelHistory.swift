import Foundation

/// Reads the travel history people download from their employee travel site (Flights → My flights → Import your travel
/// history). The download is a web page saved as .xls (an HTML table: pass rider number, name, flight, departure date,
/// origin/destination…); a CSV or tab-separated copy works too, and so does the travel history page printed and saved as
/// a PDF (its table is rebuilt from where each word sits: pdfTable). Same rules as the website's parseTravelHistory /
/// historyGroups / pdfHistoryTable in app.jsx: keep the two in step. Everything happens on the iPhone; only each flight's
/// number, date and route are ever saved (never names, pass rider or ticket numbers).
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
    static let noFlightsMessage = "No flights found in that file. Choose the travel history download (the Excel file) or the travel history page saved as a PDF."
    static let pdfOpenMessage = "Couldn't open that PDF. Save your travel history as a PDF again and choose the new file."
    static let pdfNoTextMessage = "This PDF has no text Waypoint can read (it may be a photo or a scan). Choose the Excel download instead, or save the travel history page as a PDF again."

    // MARK: reading a file

    /// Reads a file chosen in the Files picker (call it off the main thread). FilePicker's copy needs no security scope;
    /// asking for one does no harm and still covers a file opened in place.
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
        if isPDF(data) {
            guard let glyphs = pdfGlyphs(data) else { return .failure(Problem(pdfOpenMessage)) }
            let found = pieces(from: glyphs)
            if found.pieces.isEmpty { return .failure(Problem(pdfNoTextMessage)) }
            guard let table = pdfTable(found.pieces, em: found.em), let parsed = parse(tables: [table], airline: airline) else {
                return .failure(Problem(noFlightsMessage))
            }
            return .success(File(name: name, rows: parsed.rows, bad: parsed.bad))
        }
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
        return parse(tables: html ? htmlTables(text) : csvTables(text), airline: airline)
    }

    /// The same from tables already split into rows of cell texts (a file's tables, or the one rebuilt from a PDF).
    static func parse(tables: [[[String]]], airline: String) -> (rows: [Row], bad: Int)? {
        for rows in tables {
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

    // MARK: places for My map

    /// The places imported flights add to My map: every airport flown from or to, except the home airport and airports
    /// where the person only changed planes (flew in and on to somewhere else the same day: travel histories have dates
    /// but no times). Flying in and straight back to where they came from still counts as a visit. Each person in the
    /// file is looked at on their own. Oldest first. Same rules as the website's historyPlaces: keep the two in step.
    static func places(_ rows: [Row], home: String) -> [String] {
        var seen = Set<String>()
        var byWho: [String: [Row]] = [:]
        for r in rows { byWho[r.who, default: []].append(r) }
        for legs in byWho.values {
            // "date|code" → where they flew in from and out to that day
            var from: [String: Set<String>] = [:]
            var to: [String: Set<String>] = [:]
            var codeOf: [String: String] = [:]
            for r in legs {
                let a = "\(r.date)|\(r.arr)", d = "\(r.date)|\(r.dep)"
                from[a, default: []].insert(r.dep); codeOf[a] = r.arr
                to[d, default: []].insert(r.arr); codeOf[d] = r.dep
            }
            for (k, code) in codeOf {
                let f = from[k] ?? [], t = to[k] ?? []
                let back = f.count == 1 && t.count == 1 && f == t
                if f.isEmpty || t.isEmpty || back { seen.insert(code) }
            }
        }
        var first: [String: String] = [:]
        for r in rows {
            for c in [r.dep, r.arr] where first[c].map({ r.date < $0 }) ?? true { first[c] = r.date }
        }
        return seen.filter { $0 != home }.sorted { a, b in
            let fa = first[a] ?? "", fb = first[b] ?? ""
            return fa != fb ? fa < fb : a < b
        }
    }

    /// "Boston, London, Paris and 31 more": the first three new places by city (two airports in one city named once).
    /// Same words as the website's placesLine.
    static func placesLine(_ codes: [String], city: (String) -> String?) -> String {
        var shown: [String] = []
        var covered = 0
        for c in codes {
            let name = city(c).flatMap { $0.isEmpty ? nil : $0 } ?? c
            if shown.contains(name) { covered += 1 }
            else if shown.count < 3 { shown.append(name); covered += 1 }
        }
        let more = codes.count - covered
        if more > 0 { return "\(shown.joined(separator: ", ")) and \(more) more" }
        if shown.count > 1, let last = shown.last { return "\(shown.dropLast().joined(separator: ", ")) and \(last)" }
        return shown.first ?? ""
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

    // MARK: the travel history printed as a PDF

    /// One character on a PDF's page and its box in page space (y growing up the page), in the order the page lists
    /// its text (TravelHistoryPDF.swift reads them with PDFKit).
    struct Glyph {
        let page: Int
        let text: String
        let minX: Double
        let minY: Double
        let maxX: Double
        let maxY: Double
    }

    /// A word of a PDF's text and where it sits: left and right edges, y growing down the page (the line it sits on)
    /// and its text size.
    struct Piece {
        var page: Int
        var x0: Double
        var x1: Double
        var y: Double
        var size: Double
        var str: String
    }

    /// "%PDF-" near the start of the file.
    static func isPDF(_ data: Data) -> Bool {
        let b = [UInt8](data.prefix(1028))
        guard b.count >= 5 else { return false }
        for i in 0..<min(b.count - 4, 1024) where b[i] == 0x25 && b[i + 1] == 0x50 && b[i + 2] == 0x44 && b[i + 3] == 0x46 && b[i + 4] == 0x2D {
            return true
        }
        return false
    }

    /// The words on a PDF's pages, from its characters: a word ends at a space or a line break, and where the next
    /// character isn't right beside it (on a page whose text has no spaces, any gap wider than about a third of a
    /// space ends a word). Also the text size used for spacing rules, measured from how far apart neighbouring digits
    /// sit (a digit is about 0.6 of the text size wide in most fonts), so it holds whether the boxes PDFKit gives hug
    /// each character's ink or span its whole line; nil with too few digits.
    static func pieces(from glyphs: [Glyph]) -> (pieces: [Piece], em: Double?) {
        func boxed(_ g: Glyph) -> Bool {
            g.minX.isFinite && g.minY.isFinite && g.maxX.isFinite && g.maxY.isFinite && g.maxX > g.minX && g.maxY > g.minY
        }
        func space(_ g: Glyph) -> Bool { g.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        func digit(_ g: Glyph) -> Bool {
            g.text.unicodeScalars.count == 1 && g.text.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
        }
        var steps: [Double] = []
        for (a, b) in zip(glyphs, glyphs.dropFirst()) where a.page == b.page && digit(a) && digit(b) && boxed(a) && boxed(b) {
            let h = max(a.maxY - a.minY, b.maxY - b.minY)
            let d = (b.minX + b.maxX) / 2 - (a.minX + a.maxX) / 2
            if abs(b.minY - a.minY) <= 0.25 * h && d > 0 && d <= 1.5 * h { steps.append(d) }
        }
        let em: Double? = steps.count >= 3 ? steps.sorted()[steps.count / 2] / 0.6 : nil
        var spaces: [Int: Int] = [:], letters: [Int: Int] = [:]
        for g in glyphs {
            if g.text == " " || g.text == "\u{00A0}" { spaces[g.page, default: 0] += 1 } else if !space(g) { letters[g.page, default: 0] += 1 }
        }
        func widestGap(_ page: Int) -> Double { (spaces[page] ?? 0) * 20 >= (letters[page] ?? 0) ? 0.6 : 0.25 }

        var out: [Piece] = []
        var boxes: [Glyph] = []
        var text = ""
        func flush() {
            defer { boxes = []; text = "" }
            guard let first = boxes.first else { return }
            let bottoms = boxes.map(\.minY).sorted()
            let heights = boxes.map { $0.maxY - $0.minY }.sorted()
            out.append(Piece(page: first.page, x0: boxes.map(\.minX).min() ?? first.minX, x1: boxes.map(\.maxX).max() ?? first.maxX,
                             y: -bottoms[bottoms.count / 2], size: heights[heights.count / 2], str: text))
        }
        for g in glyphs {
            if space(g) { flush(); continue }
            // A character without a box (rare) keeps its letter in the word it's in.
            guard boxed(g) else { if !boxes.isEmpty { text += g.text }; continue }
            if let a = boxes.last {
                let unit = em ?? max(a.maxY - a.minY, g.maxY - g.minY)
                if a.page != g.page || abs(g.minY - a.minY) > 0.6 * unit || g.minX - a.maxX > widestGap(g.page) * unit
                    || g.minX < a.minX - 0.1 * unit {
                    flush()
                }
            }
            boxes.append(g)
            text += g.text
        }
        flush()
        return (out, em)
    }

    private final class Line {
        let page: Int
        let y: Double
        var size: Double
        var parts: [Piece]
        var text = ""
        init(_ p: Piece) { page = p.page; y = p.y; size = p.size; parts = [p] }
    }

    /// Rebuilds the table from a PDF's words: rows of cell texts, headings first, or nil. The website's pdfHistoryTable
    /// in app.jsx, step for step (keep the two in step). Each flight has one date, so each line with a date is one row.
    /// Cells too long for their column wrap onto lines of their own: those lines join the row they belong to, which
    /// depends on how the rows line up their cells (middle: the extra lines sit evenly above and below the date's line;
    /// top: below it; bottom: above it). Columns are where the rows' text sits on enough lines (so a name with spaces
    /// stays one cell, and headings that nearly touch still find their own column); headings that wrap are joined.
    /// `em`: the text size for spacing rules (nil: each line's own size).
    static func pdfTable(_ input: [Piece], em em0: Double?) -> [[String]]? {
        func mid(_ a: [Double]) -> Double { let s = a.sorted(); return s.isEmpty ? 0 : s[s.count / 2] }
        func hasDigit(_ s: String) -> Bool { s.unicodeScalars.contains { $0.value >= 48 && $0.value <= 57 } }
        func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }
        let pieces = input.filter { $0.x0.isFinite && $0.x1.isFinite && $0.y.isFinite && $0.size.isFinite && !$0.str.isEmpty }
        var lines: [Line] = []
        for p in pieces.sorted(by: { a, b in a.page != b.page ? a.page < b.page : a.y != b.y ? a.y < b.y : a.x0 < b.x0 }) {
            if let l = lines.last, l.page == p.page, abs(p.y - l.y) <= 0.35 * (em0 ?? max(p.size, l.size)) {
                l.parts.append(p)
            } else {
                lines.append(Line(p))
            }
        }
        for l in lines {
            l.parts.sort { $0.x0 < $1.x0 }
            l.text = l.parts.map(\.str).joined(separator: " ")
            l.size = mid(l.parts.map(\.size))
        }
        func hasDate(_ l: Line) -> Bool { l.text.split(whereSeparator: \.isWhitespace).contains { dateOf(String($0)) != nil } }
        func words(_ l: Line) -> [String] { l.text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init) }

        func tableAt(_ a: Int) -> [[String]]? {
            let anchor = lines[a]
            let em = em0 ?? anchor.size
            guard let firstDated = lines[(a + 1)...].first(where: hasDate) else { return nil }
            // The headings: the line with "Flight" and the lines next to it without digits (headings that wrap). A
            // line below it belongs to the headings only when it keeps their line spacing (the gap down to the first
            // row is always wider) and sits nearer them than the first flight; else it's part of that flight.
            var head = [anchor]
            var first = a, last = a
            var i = a - 1
            while i >= 0, lines[i].page == anchor.page, lines[first].y - lines[i].y <= 1.6 * em, !hasDigit(lines[i].text) {
                head.append(lines[i]); first = i; i -= 1
            }
            let above = head.map(\.y).sorted()
            let step0 = above.count > 1 ? (zip(above.dropFirst(), above).map { $0 - $1 }.min() ?? 0) : 0
            let down = step0 >= 0.8 * em ? 1.07 * step0 : 1.6 * em
            i = a + 1
            while i < lines.count, lines[i].page == anchor.page, lines[i].y - lines[last].y <= down, !hasDigit(lines[i].text),
                  firstDated.page != anchor.page || lines[i].y - lines[last].y <= firstDated.y - lines[i].y {
                head.append(lines[i]); last = i; i += 1
            }
            guard head.contains(where: { matches($0.text, #"(?i)\bdate\b"#) }) else { return nil }
            // The rows: lines with a date in the flights' text size (a page's own header and footer are smaller).
            // Headings repeated on a later page are skipped.
            let headWords = Set(head.flatMap(words))
            let body = lines[(last + 1)...].filter { l in !words(l).allSatisfy { headWords.contains($0) } }
            let datedBody = body.filter(hasDate)
            if datedBody.isEmpty { return nil }
            let size = mid(datedBody.map(\.size))
            func near(_ l: Line) -> Bool { abs(l.size - size) <= 0.15 * size }
            let rows = datedBody.filter(near)
            let rowIDs = Set(rows.map(ObjectIdentifier.init))
            let E = em0 ?? size
            // Lines of wrapped cells: in the same size, one line apart from a row's line or from another such line
            // (the spacing of lines inside a cell, measured on headings that wrap). Anything further off, like a
            // button or a note under the table, is not part of a row.
            let hy = head.map(\.y).sorted()
            let lh = zip(hy.dropFirst(), hy).map { $0 - $1 }.filter { $0 >= 0.9 * E && $0 <= 1.7 * E }.min() ?? 1.3 * E
            let loose = body.filter { !rowIDs.contains(ObjectIdentifier($0)) && near($0) }
            var frags: [Line] = []
            var fragIDs = Set<ObjectIdentifier>()
            var edge = rows
            var depth = 0
            while depth < 3 && !edge.isEmpty {
                let from = edge
                edge = loose.filter { l in
                    !fragIDs.contains(ObjectIdentifier(l)) && from.contains { e in e.page == l.page && abs(e.y - l.y) <= 1.07 * lh }
                }
                frags.append(contentsOf: edge)
                fragIDs.formUnion(edge.map(ObjectIdentifier.init))
                depth += 1
            }

            // Columns: the stretches across the page that the rows' text covers on enough lines. Gaps narrower than a
            // little over a space (inside a name) don't split a column; the room between columns is wider.
            let all = rows + frags
            let xs = all.flatMap { l in l.parts.flatMap { [$0.x0, $0.x1] } }
            guard let lo = xs.min(), let hi = xs.max() else { return nil }
            let step = 0.5
            let count = ((hi - lo) / step).rounded(.up) + 1
            guard count > 0, count < 40000 else { return nil }
            let n = Int(count)
            var cover = [Int](repeating: 0, count: n)
            for l in all {
                var mark = [Bool](repeating: false, count: n)
                for p in l.parts {
                    let s = max(0, Int(((p.x0 - lo) / step).rounded(.down)))
                    let e = min(n - 1, Int(((p.x1 - lo) / step).rounded(.up)))
                    if s <= e { for k in s...e { mark[k] = true } }
                }
                for k in 0..<n where mark[k] { cover[k] += 1 }
            }
            let need = rows.count < 4 ? 1 : max(2, Int((Double(rows.count) * 0.15).rounded(.up)))
            var bands: [(x0: Double, x1: Double)] = []
            for k in 0..<n where cover[k] >= need {
                let x = lo + Double(k) * step
                if let b = bands.last, x - b.x1 <= 0.6 * E { bands[bands.count - 1].x1 = x } else { bands.append((x0: x, x1: x)) }
            }
            if bands.count < 3 { return nil }
            func over(_ p: Piece, _ b: (x0: Double, x1: Double)) -> Double { min(p.x1, b.x1) - max(p.x0, b.x0) }
            func dist(_ p: Piece, _ b: (x0: Double, x1: Double)) -> Double { max(b.x0 - p.x1, p.x0 - b.x1, 0) }
            // The column a piece overlaps most, else the nearest one (headings: only one close by).
            func bandOf(_ p: Piece, reach: Double = .infinity) -> Int {
                var best = -1
                var most = 0.0
                for (k, b) in bands.enumerated() { let o = over(p, b); if o > most { most = o; best = k } }
                if best < 0 {
                    for (k, b) in bands.enumerated() where dist(p, b) <= reach && (best < 0 || dist(p, b) < dist(p, bands[best])) { best = k }
                }
                return best
            }
            // A piece over two or more columns (text that runs on) is split into its words, placed by their share of
            // its letters.
            func split(_ p: Piece) -> [Piece] {
                guard p.str.trimmingCharacters(in: .whitespacesAndNewlines).contains(where: \.isWhitespace),
                      bands.filter({ over(p, $0) > 0 }).count >= 2,
                      let re = try? NSRegularExpression(pattern: #"\S+"#) else { return [p] }
                let ns = p.str as NSString
                let per = (p.x1 - p.x0) / Double(ns.length)
                return re.matches(in: p.str, range: NSRange(location: 0, length: ns.length)).map { m in
                    var w = p
                    w.str = ns.substring(with: m.range)
                    w.x0 = p.x0 + Double(m.range.location) * per
                    w.x1 = p.x0 + Double(m.range.location + m.range.length) * per
                    return w
                }
            }

            // How the rows line up their cells: wrapped lines mirrored around the date's line mean middle; otherwise
            // they hang below it (top) or sit above it (bottom).
            func nearest(_ f: Line) -> Line? {
                var b: Line?
                for r in rows where r.page == f.page {
                    if let c = b, abs(r.y - f.y) >= abs(c.y - f.y) { continue }
                    b = r
                }
                return b
            }
            var align = "middle"
            if !frags.isEmpty {
                let mirrored = frags.filter { f in
                    guard let r = nearest(f) else { return false }
                    let d = f.y - r.y
                    return frags.contains { g in g !== f && g.page == f.page && abs(g.y - r.y + d) <= 0.12 * E }
                }.count
                if mirrored * 2 < frags.count {
                    let up = frags.filter { f in nearest(f).map { f.y < $0.y } ?? false }.count
                    align = up * 2 > frags.count ? "bottom" : "top"
                }
            }
            var own: [ObjectIdentifier: [Line]] = [:]
            for r in rows { own[ObjectIdentifier(r)] = [r] }
            for f in frags {
                let same = rows.filter { $0.page == f.page }
                let prev = same.last { $0.y <= f.y }
                let next = same.first { $0.y >= f.y }
                let r: Line?
                switch align {
                case "top": r = prev
                case "bottom": r = next
                default:
                    if let p = prev, let q = next { r = f.y - p.y <= q.y - f.y ? p : q } else { r = prev ?? next }
                }
                if let r, abs(r.y - f.y) <= 3.3 * lh { own[ObjectIdentifier(r)]?.append(f) }
            }

            var heads = [[String]](repeating: [], count: bands.count)
            for l in head.sorted(by: { $0.y < $1.y }) {
                for w in l.parts.flatMap(split) {
                    let k = bandOf(w, reach: 0.5 * E)
                    if k >= 0 { heads[k].append(w.str) }
                }
            }
            let cells = rows.map { r -> [[String]] in
                var c = [[String]](repeating: [], count: bands.count)
                for l in (own[ObjectIdentifier(r)] ?? [r]).sorted(by: { $0.y < $1.y }) {
                    for w in l.parts.flatMap(split) {
                        let k = bandOf(w)
                        if k >= 0 { c[k].append(w.str) }
                    }
                }
                return c
            }
            // A word broken after a hyphen ("MONTGOMERY-" / "WORTHINGTON") is joined back without a space.
            func join(_ list: [String]) -> String {
                clean(list.joined(separator: " ")).replacingOccurrences(of: #"(\S)- (?=\S)"#, with: "$1-", options: .regularExpression)
            }
            return [heads.map(join)] + cells.map { $0.map(join) }
        }

        for a in lines.indices where matches(lines[a].text, #"(?i)\bflight\b"#) {
            if let t = tableAt(a) { return t }
        }
        return nil
    }
}
