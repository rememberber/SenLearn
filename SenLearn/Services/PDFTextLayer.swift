import CoreGraphics
import Foundation
import NaturalLanguage
import PDFKit

/// PDFKit selection bounds are in original page units. Use exactly the same drawing
/// transform as the page image, rather than guessing character widths or interpreting
/// characterBounds(at:) across PDFKit's synthesized newline characters.
enum PDFTextLayer {
    static func drawingGeometry(_ reference: CGPDFPage) -> (width: CGFloat, height: CGFloat, transform: CGAffineTransform)? {
        let crop = reference.getBoxRect(.cropBox)
        guard crop.width.isFinite, crop.height.isFinite, crop.minX.isFinite, crop.minY.isFinite,
              crop.width > 0, crop.height > 0, crop.width < 100_000, crop.height < 100_000 else { return nil }
        let rotated = abs(reference.rotationAngle % 180) == 90
        let width = rotated ? crop.height : crop.width
        let height = rotated ? crop.width : crop.height
        return (width, height, reference.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: width, height: height), rotate: 0, preserveAspectRatio: true))
    }

    /// All-or-nothing geometry validation: an unreliable text layer falls back to image OCR.
    /// PDFKit's native line sequence is retained for reading order (including columns).
    static func recognize(_ page: PDFPage) throws -> [RecognizedLine]? {
        guard let reference = page.pageRef, let geometry = drawingGeometry(reference),
              !hasExternalObjects(reference), let text = page.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let source = text as NSString
        guard source.length <= 12_000, source.length == page.numberOfCharacters,
              !text.contains("\u{FFFD}"), !text.unicodeScalars.contains(where: { $0.value == 0 }) else { return nil }
        guard let whole = page.selection(for: NSRange(location: 0, length: source.length)),
              whole.string == text else { return nil }
        let sourceLines = whole.selectionsByLine()
        guard !sourceLines.isEmpty, sourceLines.count <= 500 else { return nil }
        var cursor = 0
        var lines: [RecognizedLine] = []
        for selection in sourceLines {
            try Task.checkCancellation()
            guard let raw = selection.string,
                  !raw.isEmpty,
                  let lineBox = normalized(selection.bounds(for: page), geometry: geometry) else { return nil }
            let found = source.range(of: raw, options: [.literal], range: NSRange(location: cursor, length: source.length-cursor))
            guard found.location != NSNotFound else { return nil }
            if found.location > cursor {
                let gap = source.substring(with: NSRange(location: cursor, length: found.location-cursor))
                guard gap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            }
            cursor = NSMaxRange(found)
            let tokenizer = NLTokenizer(unit: .word)
            tokenizer.string = raw
            var words: [RecognizedWord] = []
            var valid = true
            tokenizer.enumerateTokens(in: raw.startIndex..<raw.endIndex) { range, _ in
                let local = NSRange(range, in: raw)
                let global = NSRange(location: found.location + local.location, length: local.length)
                let word = String(raw[range])
                guard let chosen = page.selection(for: global), chosen.string == word,
                      let box = normalized(chosen.bounds(for: page), geometry: geometry),
                      contains(line: lineBox.cgRect, word: box.cgRect) else { valid = false; return false }
                words.append(RecognizedWord(text: word, bounds: box))
                if words.count > 300 { valid = false; return false }
                return true
            }
            // Punctuation-only lines may be read aloud, but a textual line must have real token hit targets.
            let needsWord = raw.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
            guard valid, !needsWord || !words.isEmpty else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { lines.append(RecognizedLine(text: trimmed, bounds: lineBox, words: words)) }
        }
        if cursor < source.length {
            let remaining = source.substring(from: cursor)
            guard remaining.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        }
        guard !lines.isEmpty, lines.contains(where: { !$0.words.isEmpty }) else { return nil }
        guard lines.reduce(0, { $0 + $1.words.count }) <= 1_200 else { return nil }
        if let columns = TextRecognizer.columnOrder(lines) { return columns }
        if TextRecognizer.hasPossibleColumns(lines) { return nil }
        return lines
    }

    /// A page with image/Form XObjects may contain visible text not represented in
    /// the searchable layer. Treat any external object conservatively as a mixed
    /// page and use Vision over the actual rendered image. Resources can be inherited.
    private static func hasExternalObjects(_ page: CGPDFPage) -> Bool {
        var current = page.dictionary
        for _ in 0..<32 {
            guard let dictionary = current else { return false }
            var resources: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources {
                var objects: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects,
                   CGPDFDictionaryGetCount(objects) > 0 { return true }
                return false
            }
            var parent: CGPDFDictionaryRef?
            if !CGPDFDictionaryGetDictionary(dictionary, "Parent", &parent) { return false }
            current = parent
        }
        return true
    }

    /// Geometry alone can describe invisible text. Require real contrast inside every
    /// token hit box of the actual image; flat/invisible/clipped layers fall back to OCR.
    /// This is a conservative visibility guard, not a claim that arbitrary hidden OCR
    /// over a scanned image matches every visible glyph.
    static func visibleInk(_ lines: [RecognizedLine], in image: CGImage) -> Bool {
        let words = lines.flatMap(\.words)
        guard !words.isEmpty else { return false }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        for word in words {
            if Task.isCancelled { return false }
            let box = word.bounds.cgRect
            let rect = CGRect(x: box.minX*w,y: box.minY*h,width: box.width*w,height: box.height*h).integral
            guard rect.width >= 3, rect.height >= 3, let crop = image.cropping(to: rect) else { return false }
            var bytes = [UInt8](repeating: 0, count: 24*24)
            let valid = bytes.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: 24, height: 24,
                    bitsPerComponent: 8, bytesPerRow: 24, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                context.interpolationQuality = .medium
                context.draw(crop, in: CGRect(x:0,y:0,width:24,height:24))
                return true
            }
            guard valid, let low = bytes.min(), let high = bytes.max(), Int(high)-Int(low) >= 38 else { return false }
            let threshold = (Int(high)+Int(low))/2
            let dark = bytes.filter { Int($0)<threshold }.count
            guard dark >= 5, dark <= bytes.count-5 else { return false }
        }
        return true
    }

    private static func normalized(_ original: CGRect, geometry: (width: CGFloat, height: CGFloat, transform: CGAffineTransform)) -> NormalizedRect? {
        let r = original.applying(geometry.transform).standardized
        guard r.minX.isFinite, r.minY.isFinite, r.width.isFinite, r.height.isFinite, r.width > 0, r.height > 0 else { return nil }
        let crop = CGRect(x: 0, y: 0, width: geometry.width, height: geometry.height)
        // A slightly rounded glyph bound is acceptable; clipped text is not.
        let clipped = r.intersection(crop)
        guard !clipped.isNull, clipped.width >= r.width * 0.98, clipped.height >= r.height * 0.98 else { return nil }
        return NormalizedRect(x: clipped.minX / geometry.width, y: 1 - clipped.maxY / geometry.height,
                              width: clipped.width / geometry.width, height: clipped.height / geometry.height)
    }
    private static func contains(line: CGRect, word: CGRect) -> Bool {
        let outer = line.insetBy(dx: -0.002, dy: -0.002)
        return outer.contains(word)
    }
}
