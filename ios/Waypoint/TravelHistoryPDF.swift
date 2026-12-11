import Foundation
import PDFKit

extension TravelHistory {
    /// Every character on a PDF's pages (up to 60) with its box, in the order PDFKit lists each page's text; nil when
    /// PDFKit can't open the file or it's locked with a password. Only the text and where it sits are read: nothing
    /// is drawn. TravelHistory.pieces(from:) and pdfTable rebuild the travel history table from them.
    static func pdfGlyphs(_ data: Data) -> [Glyph]? {
        guard let doc = PDFDocument(data: data) else { return nil }
        if doc.isLocked && !doc.unlock(withPassword: "") { return nil }
        var out: [Glyph] = []
        for n in 0..<min(doc.pageCount, 60) {
            guard let page = doc.page(at: n), let text = page.string else { continue }
            let ns = text as NSString
            var i = 0
            while i < ns.length {
                let r = ns.rangeOfComposedCharacterSequence(at: i)
                let b = page.characterBounds(at: i)
                out.append(Glyph(page: n + 1, text: ns.substring(with: r),
                                 minX: Double(b.minX), minY: Double(b.minY), maxX: Double(b.maxX), maxY: Double(b.maxY)))
                i = max(i + 1, NSMaxRange(r))
            }
        }
        return out
    }
}
